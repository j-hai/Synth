# W given V is the solution of a convex problem, so it can be checked through
# the optimality conditions: at the minimum over the simplex, the gap
# g'w - min(g) is zero, where g is the gradient of the loss. The gap bounds
# the excess loss; it is expressed relative to the loss of equal weights.
.w_gap <- function(d, fit, v) {
  s  <- apply(cbind(d$X0, d$X1), 1, sd)
  X0 <- d$X0 / s
  x1 <- as.numeric(d$X1 / s)
  v  <- v / sum(v)
  w  <- as.numeric(fit$solution.w)
  g  <- 2 * as.numeric(t(X0) %*% (v * (X0 %*% w - x1)))
  (sum(g * w) - min(g)) / sum(v * (x1 - rowMeans(X0))^2)
}

.smoking_dp <- function(state) {
  e <- new.env()
  data("smoking", package = "Synth", envir = e)
  p <- e$smoking
  id <- names(p)[vapply(p, is.numeric, TRUE)][1]
  synth_data(p, outcome = "cigsale", treated = state, unit_col = id,
             time_col = "year", treatment_time = 1989,
             special_predictors = list(
               list("retprice", 1980:1988, "mean"),
               list("cigsale", 1988, "mean"),
               list("cigsale", 1980, "mean"),
               list("cigsale", 1975, "mean")))
}

test_that("W is optimal when V is given", {
  v <- rep(1, 4)
  worst5 <- 0
  for (state in c(3, 4, 10, 22, 34)) {
    d <- .smoking_dp(state)
    fit <- synth(d, custom.v = v)
    expect_equal(sum(fit$solution.w), 1, tolerance = 1e-6)
    expect_lt(.w_gap(d, fit, v), 1e-5)
    worst5 <- max(worst5, .w_gap(d, synth(d, custom.v = v, Sigf.ipop = 5), v))
  }
  # the former setting is not precise enough for this check
  expect_gt(worst5, 1e-4)
})

test_that("unattainable Sigf.ipop falls back instead of failing", {
  d <- .smoking_dp(3)
  for (v in list(rep(1, 4), c(1, .001, .001, .001))) {
    fit <- synth(d, custom.v = v, Sigf.ipop = 14)
    expect_equal(sum(fit$solution.w), 1, tolerance = 1e-6)
    expect_true(all(is.finite(fit$solution.w)))
  }
})

test_that("the default search over V keeps 5 digits", {
  d <- .smoking_dp(3)
  expect_identical(synth(d)$solution.w, synth(d, Sigf.ipop = 5)$solution.w)
})

test_that("path.plot draws the treated unit solid with and without Z.plot", {
  d <- .smoking_dp(3)
  fit <- synth(d, custom.v = rep(1, 4))
  solid <- dashed <- NULL
  # run path.plot() with plotting functions that record their arguments
  pp <- path.plot
  environment(pp) <- list2env(list(
    plot  = function(x, y, ...) solid <<- list(y = as.numeric(y), ...),
    lines = function(x, y, ...) dashed <<- list(y = as.numeric(y), ...),
    abline = function(...) NULL, legend = function(...) NULL),
    parent = asNamespace("Synth"))
  for (z in c(FALSE, TRUE)) {
    pp(fit, d, Z.plot = z)
    expect_equal(solid$y, as.numeric(if (z) d$Z1 else d$Y1plot))
    expect_null(solid$lty)
    expect_equal(dashed$y, as.numeric((if (z) d$Z0 else d$Y0plot) %*% fit$solution.w))
    expect_identical(dashed$lty, "dashed")
  }
})
