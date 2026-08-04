### DROPT R Script - Lottery Eyetracking Study ###

# Builds RankProcess.df from the real Qualtrics export.
# Output: RankProcess.df, one row per ResponseId x trial x step,
# with the timing variables the eyetracking merge needs.

library(dplyr)
library(tidyr)
library(stringr)
library(readr)


### SETUP ###

DATA_PATH <- "DROPT2 Lottery Eyetracking Study with Attributes_July 31, 2026_11.09.csv"

# Which Qualtrics field belongs to which lottery task. The survey now writes the
# two questions to separate fields (Prefer1, Prefer2), so both tasks are read.
TASK_MAP <- c(
  LotteryTask1 = "Prefer1",
  LotteryTask2 = "Prefer2"
)


### HELPERS ###

# Split recorded strings into one row per {...} entry.
split_entries <- function(data, col) {
  data %>%
    select(ResponseId, raw = all_of(col)) %>%
    filter(!is.na(raw), str_trim(raw) != "") %>%
    separate_rows(raw, sep = "\\}") %>%
    mutate(raw = str_trim(str_remove_all(raw, "[{}]"))) %>%
    filter(raw != "") %>%
    mutate(
      timing = str_trim(str_extract(raw, "^[^;]*")),
      order = str_trim(str_remove(raw, "^[^;]*;")),
      is_submit = str_detect(order, "\\*"),
      order = str_trim(str_remove(order, "\\*")),
      timing_key = str_remove_all(timing, "\\s")
    ) %>%
    select(-raw)
}

# Pull two timestamps out of a timing string. Initially recorded
# as 0 and has no drag attached to it, so -> NA.
timing_part <- function(timing, which) {
  parts <- str_split_fixed(str_remove_all(timing, "\\s"), ",", 2)
  out <- parts[, which]
  out[out == ""] <- NA_character_
  out[str_remove_all(timing, "\\s") == "0"] <- NA_character_
  suppressWarnings(as.numeric(out))
}

# Read and clean.
clean_task <- function(data, trial_label, task_suffix) {
  proc_col <- paste0("RankProcess_", task_suffix)
  all_col <- paste0("RankProcess_all_", task_suffix)

  if (!all(c(proc_col, all_col) %in% names(data))) {
    warning("Skipping ", trial_label, ": ", proc_col, " not in the export.", call. = FALSE)
    return(NULL)
  }

  proc.df <- split_entries(data, proc_col) %>%
    filter(!is_submit) %>%
    group_by(ResponseId) %>%
    mutate(step = row_number() - 1) %>%
    ungroup() %>%
    select(ResponseId, step, timing, timing_key, order)

  if (nrow(proc.df) == 0) {
    message("No data recorded for ", trial_label, " (", proc_col, ").")
    return(NULL)
  }


  all.df <- split_entries(data, all_col) %>%
    filter(!is_submit) %>%
    select(ResponseId, timing_key, order_all = order)

  out <- proc.df %>%
    left_join(all.df, by = c("ResponseId", "timing_key")) %>%
    mutate(
      trial = trial_label,
      drag_start = timing_part(timing, 1),
      drag_end = timing_part(timing, 2),
      item_moved = if_else(step == 0, NA_character_, str_trim(str_extract(order_all, "^[^,]*"))),
      item_moved = na_if(item_moved, ""),
      item.f = if_else(is.na(item_moved), NA_character_, paste0("Item_", item_moved))
    )

  out %>%
    select(trial, ResponseId, step, timing, drag_start, drag_end,
           order, order_all, item_moved, item.f)
}



# Qualtrics has two extra header rows.
data <- read_csv(DATA_PATH, col_types = cols(.default = "c"), skip_empty_rows = FALSE) %>%
  slice(3:n())

cat("Read", nrow(data), "responses from", DATA_PATH, "\n")


### RankProcess.df ###

RankProcess.df <- purrr::imap_dfr(TASK_MAP, ~ clean_task(data, .y, .x))


# Each respondent should keep the same set of items from start to finish.
item_set <- function(x) sort(str_trim(str_split(x, ",")[[1]]))

checks.df <- RankProcess.df %>%
  group_by(trial, ResponseId) %>%
  mutate(
    n_items = length(item_set(order[step == 0][1])),
    same_items = purrr::map_lgl(order, ~ identical(item_set(.x), item_set(order[step == 0][1]))),
    moved_known = is.na(item_moved) | item_moved %in% item_set(order[step == 0][1]),
    timing_ok = step == 0 | (!is.na(drag_start) & !is.na(drag_end) & drag_end >= drag_start)
  ) %>%
  ungroup()

bad.df <- checks.df %>%
  filter(!same_items | !moved_known | !timing_ok) %>%
  distinct(trial, ResponseId)

if (nrow(bad.df) > 0) {
  cat("Dropping", nrow(bad.df), "respondent-task log(s) that did not parse cleanly:\n")
  print(bad.df)
}

RankProcess.df <- checks.df %>%
  anti_join(bad.df, by = c("trial", "ResponseId")) %>%
  select(trial, ResponseId, step, timing, drag_start, drag_end,
         order, order_all, item_moved, item.f, n_items) %>%
  arrange(ResponseId, trial, step)



cat("\nRankProcess.df:", nrow(RankProcess.df), "rows\n")

RankProcess.df %>%
  group_by(trial) %>%
  summarize(
    respondents = n_distinct(ResponseId),
    drags = sum(step != 0),
    items = paste(sort(unique(n_items)), collapse = "/"),
    .groups = "drop"
  ) %>%
  print()

head(RankProcess.df, 10)

