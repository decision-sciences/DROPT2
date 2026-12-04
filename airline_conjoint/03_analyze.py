"""
Airline conjoint: reshape Qualtrics output to long format and estimate.

Usage
-----
    python3 03_analyze.py --demo
        Simulate 300 respondents from known part-worths, then estimate.
        Use this to see the whole pipeline and to check recovery.

    python3 03_analyze.py --responses qualtrics_export.csv
        Analyze real data. The export must contain one column per task,
        named T1 ... T12, holding the recoded choice (1/2/3/4) or the
        display text ("Option A", ... , "None of these...").

Model
-----
Conditional (multinomial) logit with an outside option. Price and seat pitch
enter linearly so that part-worths convert straight into dollars; departure
time and airline are effects coded. Standard errors are clustered by
respondent. Newton-Raphson, numpy only.
"""

import argparse
import numpy as np
import pandas as pd

DESIGN = "design_long.csv"
N_TASKS = 12
N_ALTS = 3

PRICE = {"$250": 250.0, "$350": 350.0, "$450": 450.0}
PITCH = {"30 in. seat pitch": 30.0, "32 in. seat pitch": 32.0, "34 in. seat pitch": 34.0}
DEPART = ["6:00 am", "1:00 pm", "7:00 pm"]      # last level is the -1 baseline
AIRLINE = ["Delta", "United", "JetBlue"]        # last level is the -1 baseline


# ----------------------------------------------------------------------
# Build the alternative-level covariate matrix
# ----------------------------------------------------------------------
def build_alternatives():
    """Return a long frame of 12 tasks x (3 profiles + none) with covariates."""
    d = pd.read_csv(DESIGN).sort_values(["task", "alt"]).reset_index(drop=True)

    rows = []
    for t in range(1, N_TASKS + 1):
        sub = d[d["task"] == t]
        for _, r in sub.iterrows():
            rows.append({
                "task": t, "alt": int(r["alt"]),
                # price in $100s: coefficient reads as utility per $100
                "price100": PRICE[r["price"]] / 100.0,
                "nonstop": 1.0 if r["stops"] == "Nonstop" else 0.0,
                # seat pitch centered at 32 in.
                "pitch_in": PITCH[r["pitch"]] - 32.0,
                "bag_incl": 1.0 if r["baggage"] == "1 bag included" else 0.0,
                "dep_6am": _eff(r["departure"], DEPART, 0),
                "dep_1pm": _eff(r["departure"], DEPART, 1),
                "air_delta": _eff(r["airline"], AIRLINE, 0),
                "air_united": _eff(r["airline"], AIRLINE, 1),
                "none": 0.0,
            })
        # the outside option: all attribute columns zero, own intercept
        rows.append({"task": t, "alt": 4, "price100": 0.0, "nonstop": 0.0,
                     "pitch_in": 0.0, "bag_incl": 0.0, "dep_6am": 0.0,
                     "dep_1pm": 0.0, "air_delta": 0.0, "air_united": 0.0,
                     "none": 1.0})
    return pd.DataFrame(rows)


def _eff(value, levels, k):
    """Effects code: 1 if value is levels[k], -1 if the last level, else 0."""
    if value == levels[k]:
        return 1.0
    if value == levels[-1]:
        return -1.0
    return 0.0


TERMS = ["price100", "nonstop", "pitch_in", "bag_incl",
         "dep_6am", "dep_1pm", "air_delta", "air_united", "none"]

PRETTY = {
    "price100":   "Price (per +$100)",
    "nonstop":    "Nonstop (vs. 1 stop)",
    "pitch_in":   "Seat pitch (per +1 inch)",
    "bag_incl":   "Bag included (vs. $35 fee)",
    "dep_6am":    "Departure 6:00 am",
    "dep_1pm":    "Departure 1:00 pm",
    "air_delta":  "Delta",
    "air_united": "United",
    "none":       "None-of-these constant",
}


# ----------------------------------------------------------------------
# Conditional logit, Newton-Raphson
# ----------------------------------------------------------------------
def _softmax_by_group(v, gidx, n_groups):
    """Within-group softmax. gidx maps each row to its choice-set index."""
    mx = np.full(n_groups, -np.inf)
    np.maximum.at(mx, gidx, v)
    e = np.exp(v - mx[gidx])
    den = np.bincount(gidx, weights=e, minlength=n_groups)
    return e / den[gidx]


def clogit(X, y, gidx, cluster, tol=1e-10, maxit=100):
    """Fit a conditional logit. y is 0/1 with exactly one 1 per group."""
    n_groups = gidx.max() + 1
    k = X.shape[1]
    b = np.zeros(k)

    for _ in range(maxit):
        p = _softmax_by_group(X @ b, gidx, n_groups)
        g = X.T @ (y - p)
        # Hessian: -sum_g X_g'(diag(p) - p p')X_g
        H = -(X * p[:, None]).T @ X
        Xp = np.zeros((n_groups, k))
        np.add.at(Xp, gidx, X * p[:, None])
        H += Xp.T @ Xp
        step = np.linalg.solve(H, g)
        b -= step
        if np.max(np.abs(step)) < tol:
            break

    p = _softmax_by_group(X @ b, gidx, n_groups)
    ll = float(np.sum(y * np.log(np.clip(p, 1e-300, None))))

    # naive covariance
    H = -(X * p[:, None]).T @ X
    Xp = np.zeros((n_groups, k))
    np.add.at(Xp, gidx, X * p[:, None])
    H += Xp.T @ Xp
    V = np.linalg.inv(-H)

    # cluster-robust sandwich (clusters = respondents)
    s = X * (y - p)[:, None]
    codes = pd.factorize(cluster)[0]
    n_cl = codes.max() + 1
    S = np.zeros((n_cl, k))
    np.add.at(S, codes, s)
    meat = S.T @ S
    adj = n_cl / max(n_cl - 1, 1)
    Vc = V @ meat @ V * adj

    return b, np.sqrt(np.diag(V)), np.sqrt(np.diag(Vc)), ll, n_groups


# ----------------------------------------------------------------------
# Long-format assembly from wide choice data
# ----------------------------------------------------------------------
CHOICE_MAP = {
    "option a": 1, "option b": 2, "option c": 3,
    "none of these": 4, "none of these — i would not book any of them": 4,
    "1": 1, "2": 2, "3": 3, "4": 4,
}


def to_long(wide, alts):
    """wide: columns ResponseId, T1..T12 (+ optional Purpose). -> long frame."""
    recs = []
    for _, r in wide.iterrows():
        for t in range(1, N_TASKS + 1):
            raw = r.get(f"T{t}")
            if pd.isna(raw):
                continue                                   # skip missing tasks
            key = str(raw).strip().lower()
            pick = CHOICE_MAP.get(key)
            if pick is None:
                pick = 4 if key.startswith("none") else None
            if pick is None:
                raise ValueError(f"Unrecognized choice value {raw!r} in T{t}")
            recs.append({"rid": r["ResponseId"], "task": t, "chosen_alt": pick,
                         "purpose": r.get("Purpose", "")})
    picks = pd.DataFrame(recs)
    long = picks.merge(alts, on="task", how="left")
    long["y"] = (long["alt"] == long["chosen_alt"]).astype(float)
    long["gid"] = pd.factorize(long["rid"].astype(str) + "_" + long["task"].astype(str))[0]
    return long.sort_values(["gid", "alt"]).reset_index(drop=True)


# ----------------------------------------------------------------------
# Reporting
# ----------------------------------------------------------------------
def report(b, se, sec, ll, n_groups, label=""):
    price_b = b[TERMS.index("price100")]
    print(f"\n{'=' * 78}\n{label}\n{'=' * 78}")
    print(f"Choice sets: {n_groups}   LL: {ll:,.1f}   "
          f"LL(null, 1/4): {n_groups * np.log(0.25):,.1f}   "
          f"McFadden pseudo-R2: {1 - ll / (n_groups * np.log(0.25)):.3f}")
    print(f"\n{'Term':<30}{'Coef':>9}{'SE':>8}{'SE_cl':>8}{'z_cl':>8}   {'WTP ($)':>10}")
    print("-" * 78)
    for i, term in enumerate(TERMS):
        z = b[i] / sec[i] if sec[i] > 0 else np.nan
        if term in ("price100", "none"):
            wtp = ""
        else:
            # utility -> dollars: coef / (utility per $1) = coef / (-price_b/100)
            wtp = f"{-b[i] / price_b * 100:>10.0f}"
        print(f"{PRETTY[term]:<30}{b[i]:>9.3f}{se[i]:>8.3f}{sec[i]:>8.3f}"
              f"{z:>8.1f}   {wtp:>10}")
    print("-" * 78)
    print("WTP = coef / (marginal utility of $1). Effects-coded terms are")
    print("deviations from the attribute mean, so read them against each other.")

    # attribute importance: utility range / sum of ranges
    ranges = {
        "Price ($250-$450)": abs(price_b) * 2,
        "Stops": abs(b[TERMS.index("nonstop")]),
        "Seat pitch (30-34 in.)": abs(b[TERMS.index("pitch_in")]) * 4,
        "Checked bag": abs(b[TERMS.index("bag_incl")]),
        "Departure time": _range3(b[TERMS.index("dep_6am")], b[TERMS.index("dep_1pm")]),
        "Airline": _range3(b[TERMS.index("air_delta")], b[TERMS.index("air_united")]),
    }
    total = sum(ranges.values())
    print(f"\n{'Attribute importance (share of total utility range)':<44}")
    for k2, v in sorted(ranges.items(), key=lambda x: -x[1]):
        bar = "#" * int(round(40 * v / total))
        print(f"  {k2:<26}{100 * v / total:>5.1f}%  {bar}")


def _range3(c1, c2):
    """Utility range of a 3-level effects-coded attribute."""
    parts = np.array([c1, c2, -(c1 + c2)])
    return float(parts.max() - parts.min())


# ----------------------------------------------------------------------
# Share simulation
# ----------------------------------------------------------------------
def simulate_shares(b, scenarios, include_none=True):
    """scenarios: list of dicts with keys price, stops, departure, airline,
    pitch, baggage. Returns predicted shares under the fitted MNL."""
    rows = []
    for s in scenarios:
        rows.append([
            PRICE[s["price"]] / 100.0,
            1.0 if s["stops"] == "Nonstop" else 0.0,
            PITCH[s["pitch"]] - 32.0,
            1.0 if s["baggage"] == "1 bag included" else 0.0,
            _eff(s["departure"], DEPART, 0), _eff(s["departure"], DEPART, 1),
            _eff(s["airline"], AIRLINE, 0), _eff(s["airline"], AIRLINE, 1),
            0.0,
        ])
    if include_none:
        rows.append([0.0] * 8 + [1.0])
    X = np.array(rows)
    v = X @ b
    e = np.exp(v - v.max())
    p = e / e.sum()
    labels = [f"{s['airline']} {s['price']} {s['stops']}" for s in scenarios]
    if include_none:
        labels.append("None of these")
    return pd.DataFrame({"option": labels, "share": p})


# ----------------------------------------------------------------------
# Demo: simulate responses from known truth, then recover
# ----------------------------------------------------------------------
TRUTH = {
    "price100":   -1.10,     # ~ -0.011 utils per dollar
    "nonstop":     0.90,
    "pitch_in":    0.16,
    "bag_incl":    0.45,
    "dep_6am":    -0.30,
    "dep_1pm":     0.22,
    "air_delta":   0.15,
    "air_united": -0.05,
    "none":       -1.60,
}
# business travelers care less about price, more about time
BUSINESS_SHIFT = {"price100": 0.55, "nonstop": 0.55, "pitch_in": 0.10, "dep_6am": 0.25}


def demo(n_resp=300, seed=7):
    rng = np.random.default_rng(seed)
    alts = build_alternatives()
    A = alts.sort_values(["task", "alt"])
    Xa = A[TERMS].to_numpy()

    recs = []
    for i in range(n_resp):
        biz = rng.random() < 0.35
        b_i = np.array([TRUTH[t] + (BUSINESS_SHIFT.get(t, 0.0) if biz else 0.0)
                        for t in TERMS])
        # respondent-level heterogeneity around that mean
        b_i = b_i + rng.normal(0, np.abs(b_i) * 0.30 + 0.05)
        b_i[TERMS.index("price100")] = min(b_i[TERMS.index("price100")], -0.15)

        row = {"ResponseId": f"R{i+1:04d}",
               "Purpose": "Mostly for business" if biz else
                          "Mostly for personal or leisure travel"}
        for t in range(1, N_TASKS + 1):
            Xt = Xa[A["task"].to_numpy() == t]
            v = Xt @ b_i
            e = np.exp(v - v.max())
            row[f"T{t}"] = int(rng.choice(np.arange(1, 5), p=e / e.sum()))
        recs.append(row)

    wide = pd.DataFrame(recs)
    wide.to_csv("demo_responses_wide.csv", index=False)
    print(f"Simulated {n_resp} respondents -> demo_responses_wide.csv")
    return wide


# ----------------------------------------------------------------------
def run(wide):
    alts = build_alternatives()
    long = to_long(wide, alts)
    long.to_csv("responses_long.csv", index=False)
    print(f"Long format: {len(long):,} rows -> responses_long.csv")

    X = long[TERMS].to_numpy()
    y = long["y"].to_numpy()
    g = long["gid"].to_numpy()
    cl = long["rid"].to_numpy()

    b, se, sec, ll, ng = clogit(X, y, g, cl)
    report(b, se, sec, ll, ng, "POOLED CONDITIONAL LOGIT (all respondents)")

    # ---- segment split ----
    if "purpose" in long and long["purpose"].notna().any():
        for name, mask in [
            ("BUSINESS travelers", long["purpose"].str.contains("business", case=False, na=False)),
            ("LEISURE travelers", long["purpose"].str.contains("personal|leisure", case=False, na=False)),
        ]:
            if mask.sum() > 0 and long.loc[mask, "rid"].nunique() > 10:
                sb, sse, ssec, sll, sng = clogit(
                    X[mask.to_numpy()], y[mask.to_numpy()],
                    pd.factorize(g[mask.to_numpy()])[0], cl[mask.to_numpy()])
                report(sb, sse, ssec, sll, sng, f"SEGMENT: {name}")

    # ---- share simulation ----
    base = [
        {"price": "$350", "stops": "1 stop",  "departure": "1:00 pm",
         "airline": "United", "pitch": "30 in. seat pitch", "baggage": "$35 bag fee"},
        {"price": "$450", "stops": "Nonstop", "departure": "1:00 pm",
         "airline": "Delta",  "pitch": "32 in. seat pitch", "baggage": "1 bag included"},
        {"price": "$250", "stops": "1 stop",  "departure": "6:00 am",
         "airline": "JetBlue", "pitch": "32 in. seat pitch", "baggage": "$35 bag fee"},
    ]
    print(f"\n{'=' * 78}\nSHARE SIMULATION\n{'=' * 78}")
    print("\nBaseline market:")
    print(simulate_shares(b, base).to_string(index=False,
          formatters={"share": "{:.1%}".format}))

    new = [dict(s) for s in base]
    new[0]["stops"] = "Nonstop"          # United adds a nonstop
    print("\nUnited converts its 1-stop to a nonstop (price unchanged):")
    print(simulate_shares(b, new).to_string(index=False,
          formatters={"share": "{:.1%}".format}))

    print("\nPrice sensitivity for the Delta nonstop:")
    for p in ["$250", "$350", "$450"]:
        alt = [dict(s) for s in base]
        alt[1]["price"] = p
        sh = simulate_shares(b, alt)
        print(f"  Delta at {p}: {sh.loc[1, 'share']:.1%}")

    return b


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--demo", action="store_true")
    ap.add_argument("--responses")
    ap.add_argument("--n", type=int, default=300)
    a = ap.parse_args()

    if a.demo:
        wide = demo(a.n)
        b = run(wide)
        print(f"\n{'=' * 78}\nRECOVERY CHECK (demo only)\n{'=' * 78}")
        print(f"{'Term':<30}{'True mean':>11}{'Estimated':>11}")
        print("-" * 52)
        for i, t in enumerate(TERMS):
            tm = TRUTH[t] + 0.35 * BUSINESS_SHIFT.get(t, 0.0)
            print(f"{PRETTY[t]:<30}{tm:>11.3f}{b[i]:>11.3f}")
        print("\nNote: pooled MNL estimates are attenuated toward zero relative to")
        print("the true individual-level means (IIA / scale confound). This is the")
        print("standard motivation for mixed logit or hierarchical Bayes.")
    elif a.responses:
        run(pd.read_csv(a.responses))
    else:
        ap.error("pass --demo or --responses FILE.csv")
