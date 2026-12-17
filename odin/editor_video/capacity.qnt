// Capacity obligation independent of the host and reconciliation planner.
// Revocation transfers a resident to draining; it does not free capacity.
module capacity {
  var live: int
  var draining: int
  var op: str
  var accepted: bool

  action init = all { live' = 0, draining' = 0, op' = "init", accepted' = false }
  action apply(a: str): bool = {
    val admit = a == "admit" and live + draining < 2
    val revoke = a == "revoke" and live > 0
    val retire = a == "retire" and draining > 0
    all {
      live' = live + (if (admit) 1 else 0) - (if (revoke) 1 else 0),
      draining' = draining + (if (revoke) 1 else 0) - (if (retire) 1 else 0),
      op' = a,
      accepted' = (admit or revoke or retire),
    }
  }
  action step = {
    nondet a = Set("admit", "revoke", "retire").oneOf()
    apply(a)
  }
  val safe = live >= 0 and draining >= 0 and live + draining <= 2
  run drainingOccupiesCapacity = init.then(apply("admit")).then(apply("admit"))
    .then(apply("revoke")).then(apply("admit"))
    .expect(live == 1 and draining == 1 and not(accepted))
    .then(apply("retire")).then(apply("admit"))
    .expect(live == 2 and draining == 0 and accepted)
}
