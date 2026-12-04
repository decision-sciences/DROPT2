# =============================================================================
# Smartphone CBC: design + Qualtrics .qsf
#   - Attributes: price, battery life, rear camera zoom, storage
#   - 4 phones per screen; 8 choice tasks + 8 ranking tasks per respondent
#   - Survey structure:
#       Intro
#       -> Version randomizer (1 of 2, even): which design set is chosen vs ranked
#            Version 1: Choice block = set A, Ranking block = set B
#            Version 2: Choice block = set B, Ranking block = set A
#          -> Section randomizer (both blocks, random order)
#               Choice block:  instructions screen, then 8 choice tasks
#               Ranking block: instructions screen, then 8 ranking tasks
#   - Sets A and B are each an efficient design block that identifies every
#     parameter on its own, so part-worths can be estimated per person per format
#   - Every phone is a borderless HTML table with no "Option 1" heading
#
# Outputs (in ./output):
#   phone_cbc.qsf       import: Projects -> Create project -> Survey -> From a file
#   design_key.csv      set x task x phone -> attribute levels   (keep!)
#   survey_key.csv      version -> which set is in which block   (keep!)
#   preview.html        both blocks of version 1 as respondents see them
# =============================================================================

library(cbcTools)
library(tidyverse)
library(jsonlite)
set.seed(2026)

# ---- Study settings ----------------------------------------------------------
n_alts <- 4   # phones per screen (a ranking of 4 = 3 ordered choices)
n_q    <- 8   # tasks per block (choice block and ranking block alike)

survey_name <- "Smartphone choice study"
intro_html  <- paste0(
  "<p>In this study you will look at groups of smartphones. ",
  "The phones differ only in the features shown; assume everything else ",
  "(brand, screen, design) is the same.</p>",
  "<p>There are two short sections. Each one starts with its own instructions.</p>")
instr_mc_html <- paste0(
  "<p><strong>Choosing a phone</strong></p>",
  "<p>On each of the next ", n_q, " screens you will see ", n_alts, " smartphones. ",
  "<strong>Pick the one phone you would most like to buy.</strong></p>")
instr_rank_html <- paste0(
  "<p><strong>Ranking phones</strong></p>",
  "<p>On each of the next ", n_q, " screens you will see ", n_alts, " smartphones. ",
  "<strong>Drag them into order</strong>, from the phone you would most like to buy ",
  "at the top to the one you would least like at the bottom.</p>")
prompt_mc   <- "Which of these phones would you choose?"
prompt_rank <- "Drag the phones into order, from the one you would most like to buy (top) to least (bottom)."

# ---- Attributes and levels ----------------------------------------------------
# Level codes must be syntactic (no $, %, spaces); display text is in level_labels.
# Price is categorical in the DESIGN so all four prices appear. (A numeric price makes the
# D-optimal search treat it as linear and keep only $399 and $1,299.) For estimation it is
# converted back to dollars, so willingness to pay is still per $.
profiles <- cbc_profiles(
  price   = c("p399", "p699", "p999", "p1299"),
  battery = c("h24", "h30", "h36"),                  # first level = reference
  zoom    = c("none", "x3", "x5"),
  storage = c("gb128", "gb256", "gb512", "tb1")
)
# No prohibitions: every combination is a phone that could exist.
# To remove one: profiles <- cbc_restrict(profiles, price == "p399" & storage == "tb1")

attr_labels <- c(price = "Price", battery = "Battery life",
                 zoom = "Rear camera zoom", storage = "Storage")
level_labels <- list(
  price   = c(p399 = "$399", p699 = "$699", p999 = "$999", p1299 = "$1,299"),
  battery = c(h24 = "24 hours", h30 = "30 hours", h36 = "36 hours"),
  zoom    = c(none = "None", x3 = "3x", x5 = "5x"),
  storage = c(gb128 = "128 GB", gb256 = "256 GB", gb512 = "512 GB", tb1 = "1 TB")
)
attrs     <- names(attr_labels)
cat_attrs <- setdiff(attrs, "price")                 # categorical in the analysis
price_value <- function(x) as.numeric(sub("^p", "", x))  # "p699" -> 699

design_priors <- NULL   # NULL = D0 (utility-neutral) design; supply cbc_priors() from a pilot to optimize

# ---- Design: two balanced sets (A, B) of n_q tasks ----------------------------
des <- cbc_design(profiles, method = "modfed", n_alts = n_alts, n_q = n_q, n_blocks = 2,
                  priors = design_priors, n_resp = 300,
                  randomize_questions = FALSE, randomize_alts = FALSE)
design_key <- as.data.frame(des) |>
  distinct(blockID, qID, altID, .keep_all = TRUE) |>
  transmute(set = LETTERS[blockID], task = qID, altID, across(all_of(attrs)))

# Versions: which set goes in the choice block and which in the ranking block
survey_key <- tibble(version = 1:2, choice_set = c("A", "B"), rank_set = c("B", "A"))

# ---- Check: each set identifies every parameter on its own --------------------
set_check <- function(d) {
  d <- d |> mutate(across(all_of(attrs),       # all categorical: checks every price level too
                          \(x) factor(x, levels = names(level_labels[[cur_column()]]))))
  X <- model.matrix(reformulate(attrs), d)[, -1, drop = FALSE]
  M <- Reduce(`+`, map(split(seq_len(nrow(d)), d$task), \(i) {
    Xc <- scale(X[i, , drop = FALSE], scale = FALSE); crossprod(Xc) / length(i)
  }))
  k <- ncol(X)
  tibble(params = k, rank = qr(M)$rank,
         d_error = if (qr(M)$rank == k) det(M)^(-1 / k) else Inf,
         min_level_count = min(map_int(attrs, \(a) min(table(d[[a]])))))   # 0 = a level never shown
}
set_diag <- design_key |> group_by(set) |> group_modify(\(d, k) set_check(d)) |> ungroup()
print(set_diag)
stopifnot(all(set_diag$rank == set_diag$params), all(set_diag$min_level_count > 0))

dir.create("output", showWarnings = FALSE)
write_csv(design_key, "output/design_key.csv")
write_csv(survey_key, "output/survey_key.csv")

# ---- Phone cards: one borderless table per phone ------------------------------
cell <- "border:none !important;padding:3px 18px 3px 0;vertical-align:top;text-align:left;"
option_card <- function(row) {
  rows <- map_chr(attrs, \(a) sprintf(
    '<tr><td style="%sfont-weight:600;">%s</td><td style="%s">%s</td></tr>',
    cell, attr_labels[[a]], cell, level_labels[[a]][[as.character(row[[a]])]]))
  paste0('<table style="border-collapse:collapse;border:none !important;margin:0;">',
         paste(rows, collapse = ""), "</table>")
}

# One question per format x set x task. Export tags: MC_A3 = choice task 3 of set A;
# RK_B5 = ranking task 5 of set B (export columns RK_B5_1 .. RK_B5_4 hold each phone's rank).
tasks <- expand_grid(format = c("mc", "rank"), set = c("A", "B"), task = seq_len(n_q)) |>
  left_join(design_key, by = c("set", "task"), relationship = "many-to-many") |>
  arrange(format, set, task, altID) |>
  mutate(card = pmap_chr(pick(all_of(attrs)), \(...) option_card(list(...)))) |>
  group_by(format, set, task) |>
  summarise(cards = list(card), .groups = "drop") |>
  mutate(tag = sprintf("%s_%s%d", if_else(format == "mc", "MC", "RK"), set, task)) |>
  group_by(format, set) |>
  mutate(position = sample(n())) |>              # default on-screen order within the block
  ungroup()

# ---- QSF ------------------------------------------------------------------------
# IDs in Qualtrics's own format (prefix + 15 alphanumerics); a fixed seed keeps them stable
qid15 <- function(prefix) paste0(prefix, paste(sample(c(letters, LETTERS, 0:9), 15, replace = TRUE), collapse = ""))
set.seed(4242)
sid      <- qid15("SV_")
owner_id <- qid15("UR_")
rs_id    <- qid15("RS_")

q_common <- function(qid, tag, text) list(
  QuestionText = text, QuestionText_Unsafe = text, DataExportTag = tag,
  Configuration = list(QuestionDescriptionOption = "UseText"),
  QuestionDescription = substr(gsub("<[^>]+>", "", text), 1, 100),
  GradingData = list(), Language = list(), NextAnswerId = 1, QuestionID = qid)
q_element <- function(qid, payload) list(
  SurveyID = sid, Element = "SQ", PrimaryAttribute = qid,
  SecondaryAttribute = payload$QuestionDescription, TertiaryAttribute = NULL,
  Payload = payload)
choices_of <- function(cards) setNames(map(cards, \(x) list(Display = x)), seq_along(cards))
force_val  <- list(Settings = list(ForceResponse = "ON", ForceResponseType = "ON", Type = "None"))

q_mc <- function(qid, tag, cards) q_element(qid, c(q_common(qid, tag, paste0("<p>", prompt_mc, "</p>")), list(
  QuestionType = "MC", Selector = "SAVR", SubSelector = "TX",
  Choices = choices_of(cards), ChoiceOrder = I(as.character(seq_along(cards))),
  Validation = force_val, NextChoiceId = length(cards) + 1, DefaultChoices = FALSE)))
q_rank <- function(qid, tag, cards) q_element(qid, c(q_common(qid, tag, paste0("<p>", prompt_rank, "</p>")), list(
  QuestionType = "RO", Selector = "DND", SubSelector = "TX",
  Choices = choices_of(cards), ChoiceOrder = I(as.character(seq_along(cards))),
  Validation = force_val, NextChoiceId = length(cards) + 1)))
q_text <- function(qid, tag, text) q_element(qid, c(q_common(qid, tag, text), list(
  QuestionType = "DB", Selector = "TB", Validation = list(Settings = list(Type = "None")),
  NextChoiceId = 1)))

block <- function(id, desc, qids, type = "Standard") {
  els <- head(unlist(map(qids, \(q) list(list(Type = "Question", QuestionID = q),
                                         list(Type = "Page Break"))), recursive = FALSE), -1)
  list(Type = type, SubType = "", Description = desc, ID = id, BlockElements = els,
       Options = list(BlockLocking = "false", RandomizeQuestions = "false",
                      BlockVisibility = "Expanded"))
}

# Four task blocks: Choice-A, Choice-B, Ranking-A, Ranking-B.
# Each starts with its instructions screen, then its tasks in `position` order.
qn <- 1
next_qid <- function() { qn <<- qn + 1; sprintf("QID%d", qn) }
questions <- list(q_text("QID1", "Intro", intro_html))
task_blocks <- list(); block_id <- list()
for (f in c("mc", "rank")) for (s in c("A", "B")) {
  key  <- paste0(f, "_", s)
  qi   <- next_qid()
  questions[[length(questions) + 1]] <-
    q_text(qi, sprintf("Instr_%s_%s", if (f == "mc") "MC" else "RK", s),
           if (f == "mc") instr_mc_html else instr_rank_html)
  qids <- qi
  for (i in which(tasks$format == f & tasks$set == s)[order(tasks$position[tasks$format == f & tasks$set == s])]) {
    q <- next_qid()
    questions[[length(questions) + 1]] <-
      if (f == "mc") q_mc(q, tasks$tag[i], tasks$cards[[i]]) else q_rank(q, tasks$tag[i], tasks$cards[[i]])
    qids <- c(qids, q)
  }
  block_id[[key]] <- qid15("BL_")
  task_blocks[[key]] <- block(block_id[[key]],
                              sprintf("%s tasks - set %s", if (f == "mc") "Choice" else "Ranking", s), qids)
}
bl_intro <- qid15("BL_"); bl_trash <- qid15("BL_")
blocks <- c(
  list(block(bl_intro, "Introduction", "QID1", type = "Default")),
  list(list(Type = "Trash", Description = "Trash / Unused Questions", ID = bl_trash,
            BlockElements = list())),
  unname(task_blocks))

# Flow: Intro -> randomizer(1 of 2 versions, even) -> each version = randomizer(both blocks, random order)
fl_n <- 1
next_fl <- function() { fl_n <<- fl_n + 1; sprintf("FL_%d", fl_n) }
flow_block <- function(id) list(Type = "Block", ID = id, FlowID = next_fl(), Autofill = list())
flow <- list(flow_block(bl_intro))
versions <- map(seq_len(nrow(survey_key)), \(v) {
  kids <- list(flow_block(block_id[[paste0("mc_",   survey_key$choice_set[v])]]),
               flow_block(block_id[[paste0("rank_", survey_key$rank_set[v])]]))
  list(Type = "BlockRandomizer", FlowID = next_fl(), SubSet = 2, EvenPresentation = TRUE,
       Flow = kids)                                                 # both blocks, random order
})
flow[[2]] <- list(Type = "BlockRandomizer", FlowID = next_fl(), SubSet = 1,
                  EvenPresentation = TRUE, Flow = versions)          # 1 of the 2 versions

qsf <- list(
  SurveyEntry = list(
    SurveyID = sid, SurveyName = survey_name, SurveyDescription = NULL,
    SurveyOwnerID = owner_id, SurveyBrandID = "brand", DivisionID = NULL,
    SurveyLanguage = "EN", SurveyActiveResponseSet = rs_id,
    SurveyStatus = "Inactive", SurveyStartDate = "0000-00-00 00:00:00",
    SurveyExpirationDate = "0000-00-00 00:00:00",
    SurveyCreationDate = "2026-11-09 00:00:00", CreatorID = owner_id,
    LastModified = "2026-11-09 00:00:00", LastAccessed = "0000-00-00 00:00:00",
    LastActivated = "0000-00-00 00:00:00", Deleted = NULL),
  SurveyElements = c(
    list(
      list(SurveyID = sid, Element = "BL", PrimaryAttribute = "Survey Blocks",
           SecondaryAttribute = NULL, TertiaryAttribute = NULL, Payload = blocks),
      list(SurveyID = sid, Element = "FL", PrimaryAttribute = "Survey Flow",
           SecondaryAttribute = NULL, TertiaryAttribute = NULL,
           Payload = list(Type = "Root", FlowID = "FL_1",
                          Properties = list(Count = fl_n), Flow = flow)),
      list(SurveyID = sid, Element = "SO", PrimaryAttribute = "Survey Options",
           SecondaryAttribute = NULL, TertiaryAttribute = NULL,
           Payload = list(
             BackButton = "false", SaveAndContinue = "true",
             SurveyProtection = "PublicSurvey", BallotBoxStuffingPrevention = "false",
             NoIndex = "Yes", SecureResponseFiles = "true", SurveyExpiration = "None",
             SurveyTermination = "DefaultMessage", Header = "", Footer = "",
             ProgressBarDisplay = "None", PartialData = "+1 week",
             ValidationMessage = NULL, PreviousButton = " &larr; ", NextButton = " &rarr; ",
             SurveyTitle = survey_name, SkinLibrary = "qualtrics", SkinType = "templated",
             Skin = list(brandingId = NULL, templateId = "*base", overrides = NULL),
             NewScoring = 1, EmailThankYou = "false", ThankYouEmailMessageLibrary = NULL,
             InactiveSurvey = "DefaultMessage", PartialDeletion = NULL,
             AnonymizeResponse = "No", RecaptchaV3 = "false",
             SurveyMetaDescription = survey_name, ActiveResponseSet = rs_id)),
      list(SurveyID = sid, Element = "SCO", PrimaryAttribute = "Scoring",
           SecondaryAttribute = NULL, TertiaryAttribute = NULL,
           Payload = list(ScoringCategories = list(), ScoringCategoryGroups = list(),
                          ScoringSummaryCategory = NULL, ScoringSummaryAfterQuestions = 0,
                          ScoringSummaryAfterSurvey = 0, DefaultScoringCategory = NULL,
                          AutoScoringCategory = NULL)),
      list(SurveyID = sid, Element = "STAT", PrimaryAttribute = "Survey Statistics",
           SecondaryAttribute = NULL, TertiaryAttribute = NULL,
           Payload = list(MobileCompatible = TRUE, ID = "Survey Statistics")),
      list(SurveyID = sid, Element = "RS", PrimaryAttribute = rs_id,
           SecondaryAttribute = "Default Response Set", TertiaryAttribute = NULL,
           Payload = NULL),
      list(SurveyID = sid, Element = "QC", PrimaryAttribute = "Survey Question Count",
           SecondaryAttribute = as.character(length(questions)),
           TertiaryAttribute = NULL, Payload = NULL)),
    questions))

write(toJSON(qsf, auto_unbox = TRUE, null = "null", pretty = TRUE), "output/phone_cbc.qsf")
invisible(fromJSON("output/phone_cbc.qsf", simplifyVector = FALSE))   # fail here, not in Qualtrics

# ---- Preview: version 1, choice block then ranking block ----------------------
preview_task <- function(format, cards, n) {
  prompt <- if (format == "mc") prompt_mc else prompt_rank
  mark   <- if (format == "mc") "&#9675;" else "&#8801;"
  opts <- map_chr(cards, \(x) paste0(
    '<div style="display:flex;gap:12px;align-items:flex-start;border:1px solid #d0d0d0;',
    'border-radius:6px;padding:10px 14px;margin:8px 0;"><span style="font-size:18px;color:#888;">',
    mark, "</span>", x, "</div>"))
  paste0('<div style="margin:28px 0;"><div style="color:#888;font-size:12px;">Task ', n, "</div>",
         "<p><strong>", prompt, "</strong></p>", paste(opts, collapse = ""), "</div>")
}
preview_block <- function(f, s, instr) {
  b <- tasks |> filter(format == f, set == s) |> arrange(position)
  paste0('<div style="background:#f5f5f5;border-radius:6px;padding:12px 16px;margin-top:24px;">',
         instr, "</div>",
         paste(pmap_chr(list(b$format, b$cards, seq_len(nrow(b))), preview_task), collapse = ""))
}
writeLines(paste0(
  '<!DOCTYPE html><html><head><meta charset="utf-8"><title>Preview</title></head>',
  '<body style="font-family:Arial,sans-serif;max-width:560px;margin:24px auto;color:#222;">',
  "<h2>", survey_name, " &ndash; preview (version 1)</h2>", intro_html,
  "<h3 style='margin-top:32px;'>Choice block (set ", survey_key$choice_set[1], ")</h3>",
  preview_block("mc", survey_key$choice_set[1], instr_mc_html),
  "<hr><h3>Ranking block (set ", survey_key$rank_set[1], ")</h3>",
  preview_block("rank", survey_key$rank_set[1], instr_rank_html),
  "</body></html>"), "output/preview.html")

# =============================================================================
# After fielding: Qualtrics export -> long format
# Export CSV, numeric values, one row per respondent. Columns:
#   MC_<set><task>          chosen phone (1..n_alts)
#   RK_<set><task>_<k>      rank given to phone k (1 = top)
# Block order per respondent is in the randomizer display-order column (ends in _DO).
# =============================================================================
read_cbc_export <- function(path) {
  resp <- read_csv(path, show_col_types = FALSE) |> slice(-(1:2))   # drop Qualtrics header rows

  mc <- resp |>
    select(ResponseId, matches("^MC_[A-Z]\\d+$")) |>
    mutate(across(-ResponseId, as.integer)) |>
    pivot_longer(-ResponseId, names_to = c("set", "task"), names_pattern = "^MC_([A-Z])(\\d+)$",
                 values_to = "chosen") |>
    mutate(task = as.integer(task)) |>
    filter(!is.na(chosen)) |>
    left_join(design_key, by = c("set", "task"), relationship = "many-to-many") |>
    mutate(format = "mc", choice = as.integer(altID == chosen), stage = 1L) |>
    select(-chosen)

  rk <- resp |>
    select(ResponseId, matches("^RK_[A-Z]\\d+_\\d+$")) |>
    mutate(across(-ResponseId, as.integer)) |>
    pivot_longer(-ResponseId, names_to = c("set", "task", "altID"),
                 names_pattern = "^RK_([A-Z])(\\d+)_(\\d+)$", values_to = "rank") |>
    mutate(task = as.integer(task), altID = as.integer(altID), format = "rank") |>
    filter(!is.na(rank)) |>
    left_join(design_key, by = c("set", "task", "altID"))
  stopifnot(rk |> group_by(ResponseId, set, task) |>
              summarise(ok = setequal(rank, seq_len(n())), .groups = "drop") |> pull(ok) |> all())

  # Exploded ranks: rank 1 chosen from all phones, rank 2 from the rest, ...
  rk_x <- map(seq_len(n_alts - 1), \(s) rk |> filter(rank >= s) |>
                mutate(stage = s, choice = as.integer(rank == s))) |>
    list_rbind() |> select(-rank)

  long <- bind_rows(mc, rk_x) |>
    arrange(ResponseId, format, set, task, stage, altID) |>
    mutate(obsID  = consecutive_id(ResponseId, format, set, task, stage),
           respID = consecutive_id(ResponseId),
           price  = price_value(price),                # dollars, estimated as linear
           across(all_of(cat_attrs), \(x) factor(x, levels = names(level_labels[[cur_column()]]))))
  stopifnot(all(count(long, obsID, wt = choice)$n == 1))
  long
}
# long <- read_cbc_export("qualtrics_export.csv")
# Then estimate with logitr / ChoiceModelR as in the cbc-conjoint-r skill.
