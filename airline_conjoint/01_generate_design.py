"""
Generate a D-efficient choice design for the airline-ticket conjoint.

12 choice tasks x 3 airline alternatives + a "none" option.
Main-effects MNL model, effects coding, D0-efficiency (betas = 0),
optimized with a modified Fedorov profile-swap search.

Outputs:
    design_long.csv          one row per task x alternative
    design_loop_merge.csv    12 rows, one column per alt-attribute (Qualtrics)
"""

import itertools
import numpy as np
import pandas as pd

RNG = np.random.default_rng(20260826)

# ----------------------------------------------------------------------
# 1. Attributes
# ----------------------------------------------------------------------
ATTRS = {
    "price":     ["$250", "$350", "$450"],
    "stops":     ["Nonstop", "1 stop"],
    "departure": ["6:00 am", "1:00 pm", "7:00 pm"],
    "airline":   ["Delta", "United", "JetBlue"],
    "pitch":     ['30" seat pitch', '32" seat pitch', '34" seat pitch'],
    "baggage":   ["1 bag included", "$35 bag fee"],
}
NAMES = list(ATTRS)

N_TASKS = 12
N_ALTS = 3          # airline profiles per task (a "none" option is added at analysis time)

# ----------------------------------------------------------------------
# 2. Full factorial candidate set: 3*2*3*3*3*2 = 324 profiles
# ----------------------------------------------------------------------
levels = [range(len(ATTRS[a])) for a in NAMES]
CAND = np.array(list(itertools.product(*levels)))
N_CAND = len(CAND)


def effects_code(profiles):
    """Effects-code a (n, 6) integer level matrix -> (n, 10) design matrix.

    An attribute with L levels contributes L-1 columns; the final level is
    coded -1 so that part-worths sum to zero within attribute.
    """
    cols = []
    for j, name in enumerate(NAMES):
        L = len(ATTRS[name])
        block = np.zeros((len(profiles), L - 1))
        for lev in range(L - 1):
            block[:, lev] = (profiles[:, j] == lev).astype(float)
        block[profiles[:, j] == L - 1, :] = -1.0
        cols.append(block)
    return np.hstack(cols)


XCAND = effects_code(CAND)
N_PAR = XCAND.shape[1]          # 2+1+2+2+2+1 = 10


def info_matrix(design_idx):
    """Fisher information for the MNL at beta = 0.

    At beta = 0 every alternative in a task has p = 1/J, so the per-task
    contribution is X' (diag(p) - p p') X = (1/J) X'X - (1/J^2) X'11'X.
    The "none" alternative has an all-zero row in the attribute columns and
    therefore only affects J, which is constant across tasks.
    """
    J = N_ALTS + 1                       # 3 profiles + none
    M = np.zeros((N_PAR, N_PAR))
    for t in range(N_TASKS):
        X = XCAND[design_idx[t]]         # (3, 10); none-row is all zeros
        s = X.sum(axis=0, keepdims=True)
        M += X.T @ X / J - (s.T @ s) / J**2
    return M


def d_error(design_idx):
    """D-error = det(info)^(-1/k). Lower is better; inf if singular."""
    M = info_matrix(design_idx)
    sign, logdet = np.linalg.slogdet(M)
    if sign <= 0 or not np.isfinite(logdet):
        return np.inf
    return float(np.exp(-logdet / N_PAR))


def random_design():
    """Random start with no duplicate profiles inside a task."""
    return np.array([RNG.choice(N_CAND, size=N_ALTS, replace=False)
                     for _ in range(N_TASKS)])


def fedorov(design_idx, max_passes=60):
    """Greedy profile swaps: try replacing each cell with every candidate."""
    best = design_idx.copy()
    best_err = d_error(best)
    for _ in range(max_passes):
        improved = False
        for t in range(N_TASKS):
            for a in range(N_ALTS):
                current = best[t, a]
                others = set(best[t]) - {current}
                for c in range(N_CAND):
                    if c == current or c in others:
                        continue          # keep alternatives distinct
                    trial = best.copy()
                    trial[t, a] = c
                    err = d_error(trial)
                    if err < best_err - 1e-12:
                        best, best_err, improved = trial, err, True
        if not improved:
            break
    return best, best_err


# ----------------------------------------------------------------------
# 3. Multi-start search
# ----------------------------------------------------------------------
best_design, best_err = None, np.inf
for start in range(30):
    d, e = fedorov(random_design())
    if e < best_err:
        best_design, best_err = d, e

print(f"D-error (D0, effects-coded, lower is better): {best_err:.5f}")

# ----------------------------------------------------------------------
# 4. Diagnostics
# ----------------------------------------------------------------------
flat = CAND[best_design.reshape(-1)]
print("\nLevel balance (36 profiles):")
for j, name in enumerate(NAMES):
    counts = np.bincount(flat[:, j], minlength=len(ATTRS[name]))
    labels = ATTRS[name]
    print("  " + name.ljust(10) +
          "  ".join(f"{lab}={c}" for lab, c in zip(labels, counts)))

print("\nWithin-task level overlap (times an attribute repeats a level in a task):")
for j, name in enumerate(NAMES):
    overlap = sum(N_ALTS - len(set(CAND[best_design[t], j])) for t in range(N_TASKS))
    print(f"  {name.ljust(10)} {overlap}")

X = effects_code(flat)
print(f"\nDesign matrix rank: {np.linalg.matrix_rank(X)} of {N_PAR} parameters "
      f"({'identified' if np.linalg.matrix_rank(X) == N_PAR else 'NOT identified'})")

corr = np.corrcoef(X, rowvar=False)
off = corr[~np.eye(N_PAR, dtype=bool)]
print(f"Max |correlation| between coded columns: {np.abs(off).max():.3f}")

# ----------------------------------------------------------------------
# 5. Long format
# ----------------------------------------------------------------------
rows = []
for t in range(N_TASKS):
    for a in range(N_ALTS):
        prof = CAND[best_design[t, a]]
        row = {"task": t + 1, "alt": a + 1}
        row.update({name: ATTRS[name][prof[j]] for j, name in enumerate(NAMES)})
        rows.append(row)
long_df = pd.DataFrame(rows)
long_df.to_csv("design_long.csv", index=False)

# ----------------------------------------------------------------------
# 6. Qualtrics Loop & Merge format (12 rows x 18 fields)
# ----------------------------------------------------------------------
loop_rows = []
for t in range(N_TASKS):
    row = {"loop_row": t + 1}
    for a in range(N_ALTS):
        prof = CAND[best_design[t, a]]
        for j, name in enumerate(NAMES):
            row[f"A{a+1}_{name}"] = ATTRS[name][prof[j]]
    loop_rows.append(row)
loop_df = pd.DataFrame(loop_rows)
loop_df.to_csv("design_loop_merge.csv", index=False)

np.save("design_idx.npy", best_design)
print("\nWrote design_long.csv and design_loop_merge.csv")
