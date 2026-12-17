## Coverage of the synth_inference() bands when there is no treatment effect.
##
## Outcomes follow a two-factor model with i.i.d. noise. The synthetic control
## is fitted to all pre-treatment outcomes with equal V weights. The share of
## post-treatment outcomes of the (untreated) unit inside the nominal 90% band
## should be 0.90. It is when the weights are fixed in advance (equal donor
## weights), because pre- and post-treatment gaps are then exchangeable. It is
## lower when the weights are fitted to the pre-treatment outcomes, because
## those gaps are then in-sample residuals.
##
## Run: Rscript dev/04_band_coverage.R      (about a minute)
## Output with seed 9, 300 replications (conformal, parametric):
##   8 donors, 20 pre-periods:  0.841 0.810
##  38 donors, 19 pre-periods:  0.746 0.710
##  38 donors, 40 pre-periods:  0.827 0.812
## With fixed weights:
##   8 donors, 20 pre-periods:  0.899 0.876
##  38 donors, 19 pre-periods:  0.908 0.891

library(Synth)
options(warn = -1)
set.seed(9)

coverage <- function(donors, pre, reps = 300, fixed = FALSE) {
  one <- function() {
    n <- pre + 10
    f <- matrix(rnorm(2 * n), n)
    y <- sapply(1:(donors + 1),
                function(j) 10 + c(f %*% runif(2)) + rnorm(n, 0, 0.5))
    panel <- data.frame(id = rep(1:(donors + 1), each = n),
                        t = rep(1:n, donors + 1), y = c(y))
    dp <- synth_data(panel, "y", 1, unit_col = "id", time_col = "t",
                     treatment_time = pre + 1,
                     special_predictors = lapply(1:pre, function(s) list("y", s, "mean")))
    fit <- if (fixed) {
      list(solution.w = matrix(1 / donors, donors, 1))
    } else {
      synth(dp, custom.v = rep(1, pre))
    }
    sapply(c("conformal", "parametric"), function(m) {
      s <- synth_inference(fit, dp, method = m, alpha = 0.1)
      inside <- s$treated >= s$intervals[, 1] & s$treated <= s$intervals[, 2]
      mean(inside[(pre + 1):n])
    })
  }
  rowMeans(replicate(reps, one()))
}

for (p in list(c(8, 20), c(38, 19), c(38, 40)))
  cat(sprintf("%3d donors, %d pre-periods:  %s\n", p[1], p[2],
              paste(sprintf("%.3f", coverage(p[1], p[2])), collapse = " ")))
cat("With fixed weights:\n")
for (p in list(c(8, 20), c(38, 19)))
  cat(sprintf("%3d donors, %d pre-periods:  %s\n", p[1], p[2],
              paste(sprintf("%.3f", coverage(p[1], p[2], fixed = TRUE)), collapse = " ")))
