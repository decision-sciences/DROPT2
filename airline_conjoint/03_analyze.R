#!/usr/bin/env Rscript
#
# Airline conjoint: reshape Qualtrics output to long format and estimate.
#
# Usage
# -----
#   Rscript 03_analyze.R --demo
#       Simulate 300 respondents from known part-worths, then estimate.
#       Use this to see the whole pipeline and to check recovery.
#
#   Rscript 03_analyze.R --responses qualtrics_export.csv
#       Analyze real (or previously-simulated) wide-format data. Requires
#       design_long.csv in the working directory. The file must contain one
#       column per task, named T1 ... T12, holding the recoded choice
#       (1/2/3/4) or the display text ("Option A", ..., "None of these...").
#
#   Rscript 03_analyze.R --long responses_long.csv
#       Analyze data that's already in long format (e.g. a responses_long.csv
#       from a previous run). Skips the wide->long merge, so design_long.csv
#       is NOT required for this path.
#
# Model
# -----
# Conditional (multinomial) logit with an outside option. Price and seat pitch
# enter linearly so that part-worths convert straight into dollars; departure
# time and airline are effects coded. Standard errors are clustered by
# respondent. Newton-Raphson, base R only.

# base R only - no external packages required

DESIGN  <- "design_long.csv"
N_TASKS <- 12
N_ALTS  <- 3

PRICE   <- c("$250" = 250.0, "$350" = 350.0, "$450" = 450.0)
PITCH   <- c("30 in. seat pitch" = 30.0, "32 in. seat pitch" = 32.0, "34 in. seat pitch" = 34.0)
DEPART  <- c("6:00 am", "1:00 pm", "7:00 pm")   # last level is the -1 baseline
AIRLINE <- c("Delta", "United", "JetBlue")      # last level is the -1 baseline


# ----------------------------------------------------------------------
# Effects coding helper
# ----------------------------------------------------------------------
eff_code <- function(value, levels, k) {
  # 1 if value is levels[k] (1-indexed), -1 if the last level, else 0
  if (value == levels[k]) return(1.0)
  if (value == levels[length(levels)]) return(-1.0)
  return(0.0)
}


# ----------------------------------------------------------------------
# Build the alternative-level covariate matrix
# ----------------------------------------------------------------------
build_alternatives <- function() {
  # Return a long frame of 12 tasks x (3 profiles + none) with covariates.
  d <- read.csv(DESIGN, stringsAsFactors = FALSE)
  d <- d[order(d$task, d$alt), ]

  rows <- list()
  idx <- 1
  for (t in 1:N_TASKS) {
    sub <- d[d$task == t, ]
    for (i in seq_len(nrow(sub))) {
      r <- sub[i, ]
      rows[[idx]] <- data.frame(
        task      = t,
        alt       = as.integer(r$alt),
        price100  = PRICE[[r$price]] / 100.0,
        nonstop   = if (r$stops == "Nonstop") 1.0 else 0.0,
        pitch_in  = PITCH[[r$pitch]] - 32.0,
        bag_incl  = if (r$baggage == "1 bag included") 1.0 else 0.0,
        dep_6am   = eff_code(r$departure, DEPART, 1),
        dep_1pm   = eff_code(r$departure, DEPART, 2),
        air_delta = eff_code(r$airline, AIRLINE, 1),
        air_united= eff_code(r$airline, AIRLINE, 2),
        none      = 0.0
      )
      idx <- idx + 1
    }
    # the outside option: all attribute columns zero, own intercept
    rows[[idx]] <- data.frame(
      task = t, alt = 4L, price100 = 0.0, nonstop = 0.0, pitch_in = 0.0,
      bag_incl = 0.0, dep_6am = 0.0, dep_1pm = 0.0, air_delta = 0.0,
      air_united = 0.0, none = 1.0
    )
    idx <- idx + 1
  }
  do.call(rbind, rows)
}


TERMS <- c("price100", "nonstop", "pitch_in", "bag_incl",
           "dep_6am", "dep_1pm", "air_delta", "air_united", "none")

PRETTY <- c(
  price100   = "Price (per +$100)",
  nonstop    = "Nonstop (vs. 1 stop)",
  pitch_in   = "Seat pitch (per +1 inch)",
  bag_incl   = "Bag included (vs. $35 fee)",
  dep_6am    = "Departure 6:00 am",
  dep_1pm    = "Departure 1:00 pm",
  air_delta  = "Delta",
  air_united = "United",
  none       = "None-of-these constant"
)


# ----------------------------------------------------------------------
# Conditional logit, Newton-Raphson
# ----------------------------------------------------------------------
softmax_by_group <- function(v, gidx) {
  # Within-group softmax. gidx maps each row to its choice-set index (1..n_groups).
  mx  <- ave(v, gidx, FUN = max)
  e   <- exp(v - mx)
  den <- ave(e, gidx, FUN = sum)
  e / den
}

clogit <- function(X, y, gidx, cluster, tol = 1e-10, maxit = 100) {
  # Fit a conditional logit. y is 0/1 with exactly one 1 per group.
  k <- ncol(X)
  b <- rep(0.0, k)

  for (it in 1:maxit) {
    p <- softmax_by_group(as.numeric(X %*% b), gidx)
    g <- t(X) %*% (y - p)
    # Hessian: -sum_g X_g'(diag(p) - p p')X_g
    H  <- -t(X * p) %*% X
    Xp <- rowsum(X * p, gidx)
    H  <- H + t(Xp) %*% Xp
    step <- solve(H, g)
    b <- b - as.numeric(step)
    if (max(abs(step)) < tol) break
  }

  p  <- softmax_by_group(as.numeric(X %*% b), gidx)
  ll <- sum(y * log(pmax(p, 1e-300)))

  # naive covariance
  H  <- -t(X * p) %*% X
  Xp <- rowsum(X * p, gidx)
  H  <- H + t(Xp) %*% Xp
  V  <- solve(-H)

  # cluster-robust sandwich (clusters = respondents)
  s     <- X * (y - p)
  codes <- as.integer(factor(cluster))
  n_cl  <- max(codes)
  S     <- rowsum(s, codes)
  meat  <- t(S) %*% S
  adj   <- n_cl / max(n_cl - 1, 1)
  Vc    <- V %*% meat %*% V * adj

  n_groups <- max(gidx)
  list(b = b, se = sqrt(diag(V)), sec = sqrt(diag(Vc)), ll = ll, n_groups = n_groups)
}


# ----------------------------------------------------------------------
# Long-format assembly from wide choice data
# ----------------------------------------------------------------------
CHOICE_MAP <- c(
  "option a" = 1, "option b" = 2, "option c" = 3,
  "none of these" = 4,
  # the full QSF display text ("None of these \u2014 I would not book any
  # of them") is intentionally NOT listed here as a literal map key: on
  # non-UTF-8 locales, name-based lookup of a non-ASCII string triggers an
  # "unable to translate to native encoding" warning. It doesn't need a
  # separate entry anyway - the startsWith(key, "none") fallback below
  # already catches it (and any other "None..." variant).
  "1" = 1, "2" = 2, "3" = 3, "4" = 4
)

to_long <- function(wide, alts) {
  # wide: columns ResponseId, T1..T12 (+ optional Purpose). -> long frame.
  recs <- list()
  idx <- 1
  for (i in seq_len(nrow(wide))) {
    r <- wide[i, ]
    for (t in 1:N_TASKS) {
      col <- paste0("T", t)
      if (!(col %in% names(wide))) next
      raw <- r[[col]]
      if (is.na(raw)) next                                 # skip missing tasks
      key  <- tolower(trimws(as.character(raw)))
      pick <- unname(CHOICE_MAP[key])
      if (is.na(pick)) {
        if (startsWith(key, "none")) {
          pick <- 4
        } else {
          stop(sprintf("Unrecognized choice value '%s' in T%d", raw, t))
        }
      }
      purpose <- if ("Purpose" %in% names(wide)) r[["Purpose"]] else ""
      recs[[idx]] <- data.frame(rid = r[["ResponseId"]], task = t,
                                 chosen_alt = pick, purpose = purpose,
                                 stringsAsFactors = FALSE)
      idx <- idx + 1
    }
  }
  picks <- do.call(rbind, recs)
  long <- merge(picks, alts, by = "task", all.x = TRUE)
  long$y   <- as.numeric(long$alt == long$chosen_alt)
  long$gid <- as.integer(factor(paste(long$rid, long$task, sep = "_")))
  long[order(long$gid, long$alt), ]
}


# ----------------------------------------------------------------------
# Reporting
# ----------------------------------------------------------------------
range3 <- function(c1, c2) {
  # Utility range of a 3-level effects-coded attribute.
  parts <- c(c1, c2, -(c1 + c2))
  max(parts) - min(parts)
}

report <- function(fit, label = "") {
  b <- fit$b; se <- fit$se; sec <- fit$sec; ll <- fit$ll; n_groups <- fit$n_groups
  price_b <- b[match("price100", TERMS)]

  bar <- paste(rep("=", 78), collapse = "")
  cat(sprintf("\n%s\n%s\n%s\n", bar, label, bar))
  ll_null <- n_groups * log(0.25)
  cat(sprintf("Choice sets: %d   LL: %s   LL(null, 1/4): %s   McFadden pseudo-R2: %.3f\n",
              n_groups, formatC(ll, format = "f", digits = 1, big.mark = ","),
              formatC(ll_null, format = "f", digits = 1, big.mark = ","),
              1 - ll / ll_null))

  cat(sprintf("\n%-30s%9s%8s%8s%8s   %10s\n", "Term", "Coef", "SE", "SE_cl", "z_cl", "WTP ($)"))
  cat(paste(rep("-", 78), collapse = ""), "\n", sep = "")
  for (i in seq_along(TERMS)) {
    term <- TERMS[i]
    z <- if (sec[i] > 0) b[i] / sec[i] else NA
    wtp <- if (term %in% c("price100", "none")) {
      ""
    } else {
      sprintf("%10.0f", -b[i] / price_b * 100)
    }
    z_str <- if (is.na(z)) "" else sprintf("%8.1f", z)
    cat(sprintf("%-30s%9.3f%8.3f%8.3f%s   %10s\n",
                PRETTY[[term]], b[i], se[i], sec[i], z_str, wtp))
  }
  cat(paste(rep("-", 78), collapse = ""), "\n", sep = "")
  cat("WTP = coef / (marginal utility of $1). Effects-coded terms are\n")
  cat("deviations from the attribute mean, so read them against each other.\n")

  # attribute importance: utility range / sum of ranges
  ranges <- c(
    "Price ($250-$450)"      = abs(price_b) * 2,
    "Stops"                  = abs(b[match("nonstop", TERMS)]),
    "Seat pitch (30-34 in.)" = abs(b[match("pitch_in", TERMS)]) * 4,
    "Checked bag"            = abs(b[match("bag_incl", TERMS)]),
    "Departure time"         = range3(b[match("dep_6am", TERMS)], b[match("dep_1pm", TERMS)]),
    "Airline"                = range3(b[match("air_delta", TERMS)], b[match("air_united", TERMS)])
  )
  total <- sum(ranges)
  cat(sprintf("\n%-44s\n", "Attribute importance (share of total utility range)"))
  ord <- order(-ranges)
  for (nm in names(ranges)[ord]) {
    v <- ranges[[nm]]
    pct <- 100 * v / total
    barlen <- as.integer(round(40 * v / total))
    cat(sprintf("  %-26s%5.1f%%  %s\n", nm, pct, paste(rep("#", barlen), collapse = "")))
  }
}


# ----------------------------------------------------------------------
# Share simulation
# ----------------------------------------------------------------------
simulate_shares <- function(b, scenarios, include_none = TRUE) {
  # scenarios: list of named lists with keys price, stops, departure, airline,
  # pitch, baggage. Returns predicted shares under the fitted MNL.
  rows <- list()
  for (s in scenarios) {
    rows[[length(rows) + 1]] <- c(
      PRICE[[s$price]] / 100.0,
      if (s$stops == "Nonstop") 1.0 else 0.0,
      PITCH[[s$pitch]] - 32.0,
      if (s$baggage == "1 bag included") 1.0 else 0.0,
      eff_code(s$departure, DEPART, 1), eff_code(s$departure, DEPART, 2),
      eff_code(s$airline, AIRLINE, 1), eff_code(s$airline, AIRLINE, 2),
      0.0
    )
  }
  if (include_none) rows[[length(rows) + 1]] <- c(rep(0.0, 8), 1.0)
  X <- do.call(rbind, rows)
  v <- as.numeric(X %*% b)
  e <- exp(v - max(v))
  p <- e / sum(e)
  labels <- sapply(scenarios, function(s) paste(s$airline, s$price, s$stops))
  if (include_none) labels <- c(labels, "None of these")
  data.frame(option = labels, share = p, stringsAsFactors = FALSE)
}

print_shares <- function(df) {
  for (i in seq_len(nrow(df))) {
    cat(sprintf("%-30s%6.1f%%\n", df$option[i], 100 * df$share[i]))
  }
}


# ----------------------------------------------------------------------
# Demo: simulate responses from known truth, then recover
# ----------------------------------------------------------------------
TRUTH <- c(
  price100   = -1.10,     # ~ -0.011 utils per dollar
  nonstop    =  0.90,
  pitch_in   =  0.16,
  bag_incl   =  0.45,
  dep_6am    = -0.30,
  dep_1pm    =  0.22,
  air_delta  =  0.15,
  air_united = -0.05,
  none       = -1.60
)
# business travelers care less about price, more about time
BUSINESS_SHIFT <- c(price100 = 0.55, nonstop = 0.55, pitch_in = 0.10, dep_6am = 0.25)
shift_for <- function(term) if (term %in% names(BUSINESS_SHIFT)) BUSINESS_SHIFT[[term]] else 0.0

demo <- function(n_resp = 300, seed = 7) {
  set.seed(seed)
  alts <- build_alternatives()
  A <- alts[order(alts$task, alts$alt), ]
  Xa <- as.matrix(A[, TERMS])

  recs <- vector("list", n_resp)
  for (i in 1:n_resp) {
    biz <- runif(1) < 0.35
    b_i <- sapply(TERMS, function(tm) TRUTH[[tm]] + (if (biz) shift_for(tm) else 0.0))
    # respondent-level heterogeneity around that mean
    b_i <- b_i + rnorm(length(b_i), mean = 0, sd = abs(b_i) * 0.30 + 0.05)
    b_i[match("price100", TERMS)] <- min(b_i[match("price100", TERMS)], -0.15)

    row <- list(ResponseId = sprintf("R%04d", i),
                Purpose = if (biz) "Mostly for business" else "Mostly for personal or leisure travel")
    for (t in 1:N_TASKS) {
      Xt <- Xa[A$task == t, , drop = FALSE]
      v <- as.numeric(Xt %*% b_i)
      e <- exp(v - max(v))
      p <- e / sum(e)
      row[[paste0("T", t)]] <- sample(1:4, size = 1, prob = p)
    }
    recs[[i]] <- as.data.frame(row, stringsAsFactors = FALSE)
  }

  wide <- do.call(rbind, recs)
  write.csv(wide, "demo_responses_wide.csv", row.names = FALSE)
  cat(sprintf("Simulated %d respondents -> demo_responses_wide.csv\n", n_resp))
  wide
}


# ----------------------------------------------------------------------
run <- function(wide) {
  if (is.character(wide)) wide <- read.csv(wide, stringsAsFactors = FALSE)
  alts <- build_alternatives()
  long <- to_long(wide, alts)
  write.csv(long, "responses_long.csv", row.names = FALSE)
  cat(sprintf("Long format: %s rows -> responses_long.csv\n",
              formatC(nrow(long), format = "d", big.mark = ",")))
  analyze_long(long)
}

# Same as run(), but starting from an already-built long-format frame -
# skips build_alternatives()/to_long() entirely, so design_long.csv is not
# needed. Used by --long for previously-simulated/reshaped data.
analyze_long <- function(long) {
  if (is.character(long)) long <- read.csv(long, stringsAsFactors = FALSE)
  X  <- as.matrix(long[, TERMS])
  y  <- long$y
  g  <- long$gid
  cl <- long$rid

  fit <- clogit(X, y, g, cl)
  report(fit, "POOLED CONDITIONAL LOGIT (all respondents)")
  b <- fit$b

  # ---- segment split ----
  if ("purpose" %in% names(long) && any(!is.na(long$purpose) & long$purpose != "")) {
    segments <- list(
      list(name = "BUSINESS travelers",
           mask = grepl("business", long$purpose, ignore.case = TRUE)),
      list(name = "LEISURE travelers",
           mask = grepl("personal|leisure", long$purpose, ignore.case = TRUE))
    )
    for (seg in segments) {
      mask <- seg$mask
      if (sum(mask) > 0 && length(unique(long$rid[mask])) > 10) {
        sfit <- clogit(X[mask, , drop = FALSE], y[mask],
                        as.integer(factor(g[mask])), cl[mask])
        report(sfit, paste("SEGMENT:", seg$name))
      }
    }
  }

  # ---- share simulation ----
  base <- list(
    list(price = "$350", stops = "1 stop",  departure = "1:00 pm",
         airline = "United", pitch = "30 in. seat pitch", baggage = "$35 bag fee"),
    list(price = "$450", stops = "Nonstop", departure = "1:00 pm",
         airline = "Delta",  pitch = "32 in. seat pitch", baggage = "1 bag included"),
    list(price = "$250", stops = "1 stop",  departure = "6:00 am",
         airline = "JetBlue", pitch = "32 in. seat pitch", baggage = "$35 bag fee")
  )
  bar <- paste(rep("=", 78), collapse = "")
  cat(sprintf("\n%s\nSHARE SIMULATION\n%s\n", bar, bar))
  cat("\nBaseline market:\n")
  print_shares(simulate_shares(b, base))

  new_scn <- base
  new_scn[[1]]$stops <- "Nonstop"          # United adds a nonstop
  cat("\nUnited converts its 1-stop to a nonstop (price unchanged):\n")
  print_shares(simulate_shares(b, new_scn))

  cat("\nPrice sensitivity for the Delta nonstop:\n")
  for (pr in c("$250", "$350", "$450")) {
    alt_scn <- base
    alt_scn[[2]]$price <- pr
    sh <- simulate_shares(b, alt_scn)
    cat(sprintf("  Delta at %s: %.1f%%\n", pr, 100 * sh$share[2]))
  }

  b
}


# ----------------------------------------------------------------------
# CLI
# ----------------------------------------------------------------------
parse_args <- function(argv) {
  a <- list(demo = FALSE, responses = NULL, long = NULL, n = 300)
  i <- 1
  while (i <= length(argv)) {
    arg <- argv[i]
    if (arg == "--demo") {
      a$demo <- TRUE
      i <- i + 1
    } else if (arg == "--responses") {
      a$responses <- argv[i + 1]
      i <- i + 2
    } else if (arg == "--long") {
      a$long <- argv[i + 1]
      i <- i + 2
    } else if (arg == "--n") {
      a$n <- as.integer(argv[i + 1])
      i <- i + 2
    } else {
      stop(sprintf("Unrecognized argument: %s", arg))
    }
  }
  a
}

main <- function() {
  argv <- commandArgs(trailingOnly = TRUE)
  a <- parse_args(argv)

  if (a$demo) {
    wide <- demo(a$n)
    b <- run(wide)
    recovery_check(b)
  } else if (!is.null(a$responses)) {
    run(read.csv(a$responses, stringsAsFactors = FALSE))
  } else if (!is.null(a$long)) {
    # Already-reshaped long-format data (e.g. a previous run's
    # responses_long.csv, or one built elsewhere). Skips the wide->long
    # merge entirely, so design_long.csv is not required for this path.
    analyze_long(read.csv(a$long, stringsAsFactors = FALSE))
  } else {
    stop("pass --demo, --responses FILE.csv, or --long FILE.csv")
  }
}

recovery_check <- function(b) {
  # Prints the demo-only sanity check comparing fitted coefficients against
  # the known TRUTH part-worths used to simulate the data.
  bar <- paste(rep("=", 78), collapse = "")
  cat(sprintf("\n%s\nRECOVERY CHECK (demo only)\n%s\n", bar, bar))
  cat(sprintf("%-30s%11s%11s\n", "Term", "True mean", "Estimated"))
  cat(paste(rep("-", 52), collapse = ""), "\n", sep = "")
  for (i in seq_along(TERMS)) {
    tm_name <- TERMS[i]
    tm <- TRUTH[[tm_name]] + 0.35 * shift_for(tm_name)
    cat(sprintf("%-30s%11.3f%11.3f\n", PRETTY[[tm_name]], tm, b[i]))
  }
  cat("\nNote: pooled MNL estimates are attenuated toward zero relative to\n")
  cat("the true individual-level means (IIA / scale confound). This is the\n")
  cat("standard motivation for mixed logit or hierarchical Bayes.\n")
}

# ----------------------------------------------------------------------
# Running from RStudio (instead of the terminal)
# ----------------------------------------------------------------------
# Source this whole file first (the "Source" button, or Cmd/Ctrl+Shift+S -
# sourcing does NOT auto-run anything). Then call one of, from the console:
#
#   b <- analyze_long("responses_long.csv")     # already-reshaped long data
#   b <- run("demo_responses_wide.csv")          # wide data + design_long.csv
#   wide <- demo(300); b <- run(wide); recovery_check(b)   # simulate + fit
#
# main()/commandArgs() below is only used for `Rscript 03_analyze.R --flag`
# from an actual terminal; interactive() is FALSE there and TRUE in an
# RStudio console, so it's the right switch (sys.nframe()==0 is NOT, since
# that's also true when this file is source()'d).
if (!interactive()) {
  main()
}

b <- analyze_long("responses_long.csv")
