// Partial independent model of the reviewed single-slot transition table.
// It does not model identity, resource ownership, capacity, or frame tickets.
module lifecycle {
  var state: str
  var op: str
  var debt: bool
  var accepted: bool

  action init = all { state' = "free", op' = "init", debt' = false, accepted' = false }

  pure def nextState(s: str, a: str, d: bool): str =
    if (s == "free" and a == "admit") "starting"
    else if (s == "starting" and a == "setup_ok") "live"
    else if (s == "starting" and a == "setup_failed") "failed"
    else if (s == "live" and a == "unavailable") "failed"
    else if ((s == "live" or s == "failed") and a == "revoke") "draining"
    else if (s == "failed" and a == "retry" and not(d)) "draining"
    else if (s == "draining" and a == "drained" and not(d)) "free"
    else s

  action apply(a: str, d: bool): bool = all {
    state' = nextState(state, a, d), op' = a, debt' = d,
    accepted' = nextState(state, a, d) != state,
  }
  action step = {
    nondet a = Set("admit", "setup_ok", "setup_failed", "unavailable", "revoke", "retry", "drained").oneOf()
    nondet d = Set(true, false).oneOf()
    apply(a, d)
  }
  val safe = Set("free", "starting", "live", "failed", "draining").contains(state) and
    ((op == "retry" or op == "drained") and debt implies not(accepted))

  run failureRetry = init.then(apply("admit", false)).then(apply("setup_ok", false))
    .then(apply("unavailable", false)).then(apply("retry", true))
    .expect(state == "failed" and not(accepted))
    .then(apply("retry", false)).then(apply("drained", true))
    .expect(state == "draining" and not(accepted))
    .then(apply("drained", false)).expect(state == "free" and accepted)
}
