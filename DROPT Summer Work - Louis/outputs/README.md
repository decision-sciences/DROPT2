# DROPT Eye-Tracking Analysis Pipeline

This pipeline merges Tobii eye-tracking exports with the Qualtrics DROPT
drag-and-drop records for the "Lottery with Attributes" study. For every gaze
fixation it works out **which lottery item** the participant was looking at and
**which attribute** of that item (probability or amount).

---

## Files

| File | What it is |
|------|------------|
| `Eyetracking_Pipeline.Rmd` | The main analysis. Reads the Tobii `.tsv`, aligns it with the ranking data, and produces `combined.df`. |
| `DROPT_Cleaning.R` | Helper sourced by the notebook. Parses the Qualtrics `.csv` drag-and-drop logs into `RankProcess.df`. |
| `DROPT2 Lottery Eyetracking Study with Attributes_July 31, 2026_11.09.csv` | Qualtrics export: one row per respondent, holding the ranking-process fields. |
| `Lottery with Attributes Data export.tsv` | Tobii export: one row per gaze sample, with AOI-hit columns and event markers. |
| `Eyetracking_Pipeline.nb.html` | Rendered notebook output. |

---

## How to run

1. Put all the files above in one folder and open `Eyetracking_Pipeline.Rmd` in RStudio.
2. Make sure these packages are installed: `dplyr`, `tidyr`, `stringr`,
   `readr`, `purrr`, and `ggplot2` (used only in the exploratory section).
   ```r
   install.packages(c("dplyr","tidyr","stringr","readr","purrr","ggplot2"))
   ```
3. Click **Knit** (or **Preview**). The notebook sources `DROPT_Cleaning.R`
   on its own, so you do not need to run it separately.

The Qualtrics `.csv` filename is set once at the top of `DROPT_Cleaning.R`
(`DATA_PATH`). The Tobii `.tsv` is picked up automatically — the notebook reads
every `.tsv` in the folder.

---

## What you need to change for a new batch of data

1. **`DATA_PATH`** in `DROPT_Cleaning.R` — set it to the new Qualtrics `.csv`.
2. **The recording → ResponseId pairing** (see below).

### Recording → ResponseId pairing

**Recommended (no manual table needed).** When recording in Tobii, name each
recording with the participant's Qualtrics **ResponseId**. You can copy it from
the Qualtrics **Data & Analysis** tab → **Column chooser** → **Response ID**.
When a recording is named like a ResponseId (starts with `R_`), the pipeline
detects this and uses it directly — you don't touch any mapping table.

**Fallback (older recordings).** If a recording is named something else (e.g.
`Recording1`), add a row to `manual_map` in the `settings` chunk of the
notebook:
```r
manual_map <- tibble(
  recording  = c("Recording1", "Recording2", ...),
  ResponseId = c("R_xxx",      "R_yyy",      ...)
)
```
Confirm each pairing by task duration before trusting it: the time between a
recording's `LotteryTask1Start` and `LotteryTask2End` markers should match how
long that respondent's drags span in the Qualtrics log.

The pipeline builds `participants.df` automatically — auto-detecting `R_` names
first, then filling any remaining recordings from `manual_map`. Only recordings
that resolve to a ResponseId are analysed; anything else in the `.tsv` (e.g.
earlier test recordings) is ignored.

---

## How the pipeline works, step by step

1. **Read the Tobii data.** Every `.tsv` in the folder is read in and stacked
   with `bind_rows`. If the same recording appears in more than one file it is
   de-duplicated so it is not double-counted.

2. **Keep the recordings in scope.** The pipeline builds `participants.df` by
   auto-detecting recordings named like a ResponseId (`R_...`) and filling any
   others from `manual_map`. Only those recordings are kept. The
   `Recording timestamp` is converted from microseconds to milliseconds
   (divided by 1000).

3. **Cut each recording into trials.** The custom event markers
   `LotteryTask1Start`, `LotteryTask2Start_LotteryTask1End`, and
   `LotteryTask2End` mark the start and end of each of the two lottery
   questions. Gaze that falls outside these windows (calibration, instructions,
   the rest of the survey) is dropped.

4. **Identify the AOI columns.** Each item shows two attributes, each with its
   own AOI: `probability_AOIk` and `amount_AOIk` (k = 1..6, top to bottom on
   screen). The pipeline reads the **item number** and the **attribute** out of
   each AOI column name. The regex tolerates both `AOI1` and `AOI 1` spellings,
   since Tobii has exported the name both ways.

5. **Collapse gaze samples into events.** Consecutive samples belonging to the
   same eye-movement (same type and index) are grouped into one gaze event, with
   a start time, a duration, and — if it landed on an AOI — an item number and
   attribute.

6. **Build `eyetracking.df`.** Each event is placed on a trial timeline where
   `time_start = 0` at the trial's start marker. Columns: `ResponseId`, `trial`,
   `event`, `duration`, `AOI_fixated`, `attribute`, `time_start`, `time_end`.

7. **Bring in the ranking data.** `DROPT_Cleaning.R` produces `RankProcess.df`
   (one row per drag, with the order of items after each drag). From it we build
   `occupancy.df`: for each stable stretch **between** drags, which item sat in
   each screen position.

8. **Merge and infer `item_fixated`.** Gaze events and drag events are combined
   and sorted by time. For each fixation on an AOI, we find the stable stretch it
   overlaps the most, read the item that occupied that screen position, and
   record it as `item_fixated`. `overlap_frac` says how much of the fixation fell
   inside that stretch. Using largest-overlap (rather than requiring the fixation
   to sit entirely inside one stretch) keeps fixations that straddle a drag.

9. **Checks and exploratory summary.** The notebook prints resolution counts
   (how many fixations got an `item_fixated`), a verification table with the
   recording-time of each fixation for spot-checking against the Tobii replay,
   and simple bar/histogram summaries of time-on-trial and fixation counts.

---

## Output: `combined.df`

One row per gaze event and per drag, sorted by participant, then trial, then
time. Key columns:

| Column | Meaning |
|--------|---------|
| `ResponseId` | Participant (Qualtrics id). |
| `trial` | `LotteryTask1` or `LotteryTask2`. |
| `event` | `fixation`, `saccade`, `EyesNotFound`, or `drag`. |
| `duration` | Event length in ms. |
| `AOI_fixated` | `AOI1`..`AOI6` (screen position looked at), or `none`. |
| `attribute` | `probability` or `amount`; `NA` when no AOI was hit. |
| `time_start`, `time_end` | ms from the trial's start marker. |
| `item_fixated` | The lottery item being looked at (resolved via the ranking data). |
| `overlap_frac` | Fraction of the fixation inside the matched stable stretch. |

---

## Notes and gotchas

- **AOI column names.** Real recordings have exported the AOI names as
  `probability_AOI 1` (with a space); earlier test recordings used
  `probability_AOI1` (no space). The pipeline handles both. If a future export
  uses yet another spelling, check the regex in the `aoi-cols` chunk.
- **Participant matching.** The most reliable approach is to name each Tobii
  recording with its Qualtrics ResponseId, so the two line up automatically. If a
  recording is not named that way, its pairing is set by hand in `manual_map` and
  should be confirmed by task duration — a wrong pairing silently produces wrong
  `item_fixated` values.
- **Both lottery questions must carry data.** The survey writes the two questions
  to separate fields (`Prefer1`, `Prefer2`). If a future survey re-uses one field
  for both, the second question overwrites the first and one trial will come back
  empty.
- **AOIs must be drawn on the recording.** A recording with no AOIs will have
  empty AOI columns, and no `item_fixated`/`attribute` can be resolved for it.
