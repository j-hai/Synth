# Internal QP dispatcher used by synth() and fn.V().
#
# Solves the simplex-constrained quadratic program
#   minimize   w' H w + 2 c' w
#   subject to sum(w) = 1, 0 <= w <= 1
# with one of three backends:
#   "ipop"  -- kernlab::ipop (default; behaves identically to <= 1.1-10)
#   "cvxr"  -- CVXR + CLARABEL (Suggests CVXR >= 1.8)
#   "torch" -- Frank-Wolfe simplex LS via the torch package (Suggests torch)
#
# Returns a one-column matrix of length n with rownames == colnames(X0).

.solve_w <-
function(H, c_vec,
         quadopt   = "ipop",
         ipop_pars = list(margin = 0.0005, sigf = 5, bound = 10, maxiter = 1000),
         cvxr_pars = list(solver = "CLARABEL", eps = 1e-8, max_iter = 5000),
         torch_pars = list(max_iter = 500, tol = 1e-8,
                           device = "cpu", dtype = "float64"))
  {
    if (quadopt == "ipop") {
      return(.solve_w_ipop(H, c_vec, ipop_pars))
    } else if (quadopt == "cvxr") {
      return(.solve_w_cvxr(H, c_vec, cvxr_pars))
    } else if (quadopt == "torch") {
      return(.solve_w_torch(H, c_vec, torch_pars))
    } else if (quadopt == "LowRankQP") {
      stop("LowRankQP is no longer supported; please use quadopt = \"ipop\" instead")
    } else {
      stop(sprintf(
        "Unknown quadopt = \"%s\"; supported values are \"ipop\", \"cvxr\", \"torch\"",
        quadopt))
    }
  }

.solve_w_ipop <-
function(H, c_vec, pars)
  {
    n <- length(c_vec)
    A <- t(rep(1, n))
    sigf <- pars$sigf %||% 5
    run <- function(s, maxiter) {
      kernlab::ipop(c = c_vec, H = H, A = A, b = 1,
                    l = rep(0, n), u = rep(1, n), r = 0,
                    margin = pars$margin %||% 0.0005,
                    sigf   = s,
                    bound  = pars$bound  %||% 10,
                    maxiter = maxiter)
    }
    # More than 5 significant digits are not always attainable: close to the
    # solution ipop() can hit a singular system (an error) or stall. Step
    # down one digit at a time in that case, to no less than 5.
    while (sigf > 5) {
      res <- tryCatch(run(sigf, 100), error = function(e) NULL)
      if (!is.null(res) && kernlab::how(res) == "converged")
        return(as.matrix(kernlab::primal(res)))
      sigf <- max(5, sigf - 1)
    }
    res <- run(sigf, pars$maxiter %||% 1000)
    as.matrix(kernlab::primal(res))
  }

.solve_w_cvxr <-
function(H, c_vec, pars)
  {
    if (!requireNamespace("CVXR", quietly = TRUE)) {
      stop("CVXR is not installed. Install with: install.packages(\"CVXR\")")
    }
    n <- length(c_vec)
    w <- CVXR::Variable(n)
    obj <- CVXR::Minimize(CVXR::quad_form(w, H) + 2 * sum(c_vec * w))
    prob <- CVXR::Problem(obj, list(w >= 0, sum(w) == 1))
    # Default solver: CLARABEL, an interior-point conic solver bundled as a
    # hard Imports of CVXR (>= 1.8), so it is always available. The choice of
    # an interior-point method is deliberate: like kernlab::ipop it converges
    # to a central point of the optimal face, so its W tracks the ipop backend
    # closely. A first-order solver such as OSQP can settle on a different
    # optimal point and yield a noticeably different pre-period fit. (ECOS, the
    # former interior-point default, was dropped because ECOSolveR is no longer
    # bundled with CVXR.) CVXR (>= 1.8) takes solver-agnostic tolerance names
    # (reltol/abstol/feastol/num_iter) and maps them to each solver's native
    # options. psolve() (not solve()) is the documented entry point; CVXR
    # removed the `solve` export to avoid masking base::solve. Its return value
    # also differs by CVXR version (see below), so we read status/value
    # defensively.
    solver   <- pars$solver   %||% "CLARABEL"
    eps_val  <- pars$eps      %||% 1e-8
    iter_max <- pars$max_iter %||% 5000
    res <- do.call(CVXR::psolve,
                   list(prob, solver = solver,
                        reltol = eps_val, abstol = eps_val,
                        feastol = eps_val, num_iter = iter_max))
    # CVXR >= 1.8 changed psolve()'s return value: it now yields the optimal
    # objective value (a numeric scalar) and exposes the solution status and
    # variable values through accessors on the problem/variable. Older CVXR
    # (<= 1.0) returned a list carrying $status and a $getValue() closure.
    if (is.atomic(res)) {
      st    <- CVXR::status(prob)
      w_val <- CVXR::value(w)
    } else {
      st    <- res$status
      w_val <- res$getValue(w)
    }
    if (!(st %in% c("optimal", "optimal_inaccurate"))) {
      stop(sprintf("CVXR solver returned status: %s", st))
    }
    val <- pmax(w_val, 0)
    val <- val / sum(val)
    as.matrix(val)
  }

.solve_w_torch <-
function(H, c_vec, pars)
  {
    if (!requireNamespace("torch", quietly = TRUE)) {
      stop("torch is not installed. Install with: install.packages(\"torch\"); torch::install_torch()")
    }
    if (!torch::torch_is_installed()) {
      stop("libtorch backend not installed. Run: torch::install_torch()")
    }
    max_iter <- pars$max_iter %||% 500
    tol      <- pars$tol      %||% 1e-8
    device   <- pars$device   %||% "cpu"
    dtype    <- pars$dtype    %||% "float64"
    dt <- if (identical(dtype, "float64")) torch::torch_double() else torch::torch_float()

    H_t <- torch::torch_tensor(H,     dtype = dt, device = device)
    c_t <- torch::torch_tensor(as.numeric(c_vec), dtype = dt, device = device)
    n   <- length(c_vec)
    w   <- torch::torch_full(c(n), 1 / n, dtype = dt, device = device)

    # Frank-Wolfe with exact line search. The objective
    #   f(w) = w' H w + 2 c' w
    # is quadratic in eta along d = s - w; the closed-form minimum is
    #   eta* = clip(-d' grad / (2 d' H d), 0, 1)
    # which converges much faster than the textbook 2/(k+2) schedule.
    for (k in seq_len(max_iter)) {
      g  <- 2 * (torch::torch_matmul(H_t, w) + c_t)
      i  <- torch::torch_argmin(g)$item()
      s  <- torch::torch_zeros_like(w)
      s[i] <- 1
      gap <- ((w - s) * g)$sum()$item()
      if (gap < tol) break
      d   <- s - w
      dHd <- (torch::torch_matmul(H_t, d) * d)$sum()$item()
      eta <- if (dHd > 0) max(0, min(1, gap / (2 * dHd))) else 2 / (k + 2)
      w <- w + eta * d
    }
    w_num <- as.numeric(torch::as_array(w$to(device = "cpu")))
    w_num <- pmax(w_num, 0)
    w_num <- w_num / sum(w_num)
    as.matrix(w_num)
  }

`%||%` <- function(a, b) if (is.null(a)) b else a
