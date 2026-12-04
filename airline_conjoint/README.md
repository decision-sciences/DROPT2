# Airline Ticket Conjoint — Qualtrics Design and Analysis

A complete choice-based conjoint: 12 choice tasks, 3 flight profiles per task plus a
"none of these" outside option, 6 attributes.

## Files

| File | What it is |
|---|---|
| `airline_conjoint.qsf` | Import straight into Qualtrics. Intro, segmentation question, 12 choice tasks as HTML tables. |
| `design_loop_merge.csv` | Same design in Loop & Merge format (12 rows × 18 fields), if you'd rather build one templated question. |
| `design_long.csv` | The design itself, one row per task × alternative. This is what you merge onto responses. |
| `01_generate_design.py` | Generates the design. Edit the `ATTRS` dict to change attributes or levels. |
| `02_build_qsf.py` | Rebuilds the `.qsf` from `design_long.csv`. |
| `03_analyze.py` | Reshapes Qualtrics output to long format and estimates the model. |
| `demo_responses_wide.csv`, `responses_long.csv` | Output of the `--demo` run, so you can see the expected shapes. |

## The design

| Attribute | Levels |
|---|---|
| Price | $250 / $350 / $450 |
| Stops | Nonstop / 1 stop |
| Departure | 6:00 am / 1:00 pm / 7:00 pm |
| Airline | Delta / United / JetBlue |
| Seat pitch | 30 in. / 32 in. / 34 in. |
| Checked bag | 1 bag included / $35 bag fee |

Full factorial is 324 profiles; the design uses 36 of them, chosen by a modified
Fedorov swap search on D₀-efficiency for the main-effects MNL.

Diagnostics from `01_generate_design.py`:

- **D-error** 0.177 (effects-coded, βs = 0)
- **Level balance** perfect for all four 3-level attributes (12 appearances each); stops 21/15, bag 18/18
- **Within-task overlap** zero for price, departure, airline, and pitch — every task shows three different levels, which is what buys precision
- **Across-attribute correlation** max |r| = 0.167, so effectively orthogonal
- **Rank** 10 of 10 — all main effects identified

The 2-level attributes must repeat a level within a task (three alternatives, two
levels), so 12 overlaps is the floor, not a flaw.

This is a single block. For real fielding, generate 4–8 blocks and assign
respondents randomly — see "Scaling up" below.

## Setting it up in Qualtrics

### Option A — import the .qsf (fastest)

1. Projects → **Create project** → **From a file** → upload `airline_conjoint.qsf`.
2. Open the survey and check the first choice task renders as a table. If your
   brand theme fights the inline CSS, adjust the styles in `02_build_qsf.py`
   (`table_html`) and rebuild.
3. In the **Choice Tasks** block: Block options → **Question randomization** →
   *Randomize the order of all questions*. Do this in the UI rather than the file —
   the QSF key for randomization varies by Qualtrics release, so it is left off.
4. Survey flow: if you add more design blocks, wrap them in a **Randomizer** set to
   present 1 of N, and add an **Embedded Data** field `block` so you know which
   version each respondent saw.
5. Survey options → turn on **Force response** (already set per question) and
   set the progress bar however you like.
6. Preview, take it once, then export to confirm the column names are `T1`…`T12`.

### Option B — Loop & Merge (one question instead of twelve)

Better if you expect to swap the design often.

1. Create one block with a single multiple-choice question. Answer choices:
   `Option A`, `Option B`, `Option C`, `None of these`.
2. Question text — an HTML table using merge fields:

   ```html
   <table style="border-collapse:collapse;">
     <tr><th></th><th>Option A</th><th>Option B</th><th>Option C</th></tr>
     <tr><td>Airline</td><td>${lm://Field/4}</td><td>${lm://Field/10}</td><td>${lm://Field/16}</td></tr>
     <tr><td>Price</td><td>${lm://Field/1}</td><td>${lm://Field/7}</td><td>${lm://Field/13}</td></tr>
     <tr><td>Stops</td><td>${lm://Field/2}</td><td>${lm://Field/8}</td><td>${lm://Field/14}</td></tr>
     <tr><td>Departure</td><td>${lm://Field/3}</td><td>${lm://Field/9}</td><td>${lm://Field/15}</td></tr>
     <tr><td>Seat pitch</td><td>${lm://Field/5}</td><td>${lm://Field/11}</td><td>${lm://Field/17}</td></tr>
     <tr><td>Checked bag</td><td>${lm://Field/6}</td><td>${lm://Field/12}</td><td>${lm://Field/18}</td></tr>
   </table>
   ```

3. Block options → **Loop & Merge** → on → paste `design_loop_merge.csv` minus its
   `loop_row` column. Field numbers follow column order:
   1–6 = Option A (price, stops, departure, airline, pitch, baggage),
   7–12 = Option B, 13–18 = Option C.
4. Randomize loop order. Qualtrics writes the loop number into the export column
   names (`1_Q1`, `2_Q1`, …), and **that number is the design row**, not the
   display position — so the design merges back correctly even with randomization.
   Rename those columns to `T1`…`T12` before running `03_analyze.py`.

### Recoding the export

Export as **CSV, numeric values, one row per respondent**. You want:

```
ResponseId, Purpose, T1, T2, ..., T12
```

where each `T*` is 1/2/3/4 (or the choice text — the script accepts both).
Drop the two Qualtrics header rows and any preview responses.

## Analyzing it

```bash
python3 03_analyze.py --demo                      # simulate 300 respondents, fit, check recovery
python3 03_analyze.py --responses my_export.csv   # real data
```

Only numpy and pandas required.

### What the script does

1. **Builds the alternative-level covariate matrix** from `design_long.csv`, adding a
   fourth row per task for the outside option (all attribute columns zero, own
   intercept). This is the step people get wrong: conjoint data must be *long* —
   one row per respondent × task × alternative — not one row per respondent.

2. **Codes the attributes.** Price enters in $100s and seat pitch in inches
   centered at 32, both linear, so part-worths divide straight into dollars.
   Departure time and airline are effects coded (last level = −1), so coefficients
   are deviations from the attribute mean and sum to zero. Stops and bag are dummies.

3. **Estimates a conditional logit** by Newton-Raphson. The log-likelihood is
   globally concave, so it converges in a handful of iterations from zero.
   Standard errors are reported both naive and **clustered by respondent** — use
   the clustered ones, since each person contributes 12 correlated choices.

4. **Reports willingness to pay** as −βₖ / (β_price / 100), and **attribute
   importance** as each attribute's utility range over the sum of ranges.

5. **Splits by travel purpose** and refits, which is the cheap way to show
   preference heterogeneity.

6. **Simulates shares** for a competitive scenario: three flights plus none,
   then the same market after United converts a 1-stop to a nonstop.

### Reading the output

From the demo run (400 simulated respondents, so these are synthetic numbers):

```
Nonstop (vs. 1 stop)      1.411    WTP  $279
Seat pitch (per +1 in.)   0.238    WTP   $47
Bag included              0.409    WTP   $81
```

The three headline claims a conjoint like this supports:

- **Willingness to pay.** "Travelers pay about $91 to avoid a connection" — the
  leisure-segment number, which is the credible one for a discretionary trip.
- **Importance ranking.** Price 42%, stops 19%, pitch 13% for leisure travelers;
  stops jump ahead of price for business travelers. Importance is design-dependent —
  widen the price range and price gains importance mechanically. Always report
  the levels alongside it.
- **Share simulation.** United's nonstop conversion takes its share from 7.7% to
  20.5%, drawing mostly from the outside option rather than from Delta.

### Diagnostics worth running before you believe any of it

- **Price monotonicity.** Refit with price as a 3-level categorical. If the $350
  part-worth doesn't sit between $250 and $450, something is wrong with the
  design, the sample, or the framing.
- **Sign checks.** Price negative, nonstop positive, bag-included positive. A
  wrong sign is usually a coding error, not a finding.
- **Straightliners.** Flag respondents who pick the same position in ≥10 of 12
  tasks, or who always pick the cheapest, and refit without them.
- **Fast completes.** Median task time under ~4 seconds means they weren't reading.
- **Holdout task.** Add a 13th task not used in estimation and check the model's
  predicted shares against the observed ones. This is the only honest external
  validity check.
- **None rate.** If nobody picks "none," your outside option isn't credible; if
  everybody does, your price range is too high.

### Heterogeneity

Pooled MNL is attenuated toward zero and imposes IIA. The demo's recovery check
shows this: true mean price coefficient −0.908, pooled estimate −0.718. Options,
in increasing order of effort:

- **Segment splits** — what the script does. Transparent, no new machinery.
- **Latent class MNL** — 2–4 classes; `flexmix` or Latent GOLD.
- **Mixed logit** — normal price coefficient risks positive draws; use a
  lognormal on −price. In R: `mlogit(..., rpar = c(price = "ln"), R = 500,
  halton = NA, panel = TRUE)`. In Python: `xlogit`.
- **Hierarchical Bayes** — the industry default, gives individual-level
  part-worths for simulation. `ChoiceModelR` or `bayesm::rhierMnlRwMixture` in R,
  or Sawtooth Lighthouse.

### Same model in R

```r
library(mlogit); library(dplyr)

long <- read.csv("responses_long.csv") |>
  mutate(chid = paste(rid, task, sep = "_"))

d <- dfidx(long, idx = list(c("chid", "rid"), "alt"), choice = "y")

m <- mlogit(y ~ price100 + nonstop + pitch_in + bag_incl +
              dep_6am + dep_1pm + air_delta + air_united + none | 0,
            data = d)
summary(m)

# WTP in dollars per unit
coef(m)[-1] / (-coef(m)["price100"] / 100)

# mixed logit with lognormal price
mx <- mlogit(formula(m), data = d, panel = TRUE,
             rpar = c(nonstop = "n", pitch_in = "n", bag_incl = "n"),
             R = 500, halton = NA, correlation = FALSE)
```

Note `y` is 0/1 in `responses_long.csv` and `alt` is 1–4, so the frame is
already in the shape `dfidx` wants.

## Scaling up

- **Sample size.** Rule of thumb for aggregate MNL: at least 500 choice
  observations per estimated parameter for stable results — 10 parameters × 500 /
  12 tasks ≈ 420 respondents. For HB, 300 respondents is workable, 500+ comfortable.
  For subgroup claims, budget that per subgroup.
- **More blocks.** In `01_generate_design.py`, raise `N_TASKS` to 48 and add a
  block column, or run the search 4 times with different seeds and stack the
  results. Then randomize block assignment in the Qualtrics flow.
- **Interactions.** Add product columns to `effects_code` before optimizing —
  a design efficient for main effects is not efficient for interactions.
- **Non-zero priors.** D₀-efficiency assumes βs = 0. If you have a pilot, switch to
  Db-efficiency using the pilot estimates; `idefix` in R does this well.
- **Labeled vs. unlabeled.** Airline is treated as just another attribute here
  (unlabeled design). If you want alternative-specific effects — "the Delta slot"
  vs. "a Delta-branded profile" — you need a labeled design and
  alternative-specific coefficients.
