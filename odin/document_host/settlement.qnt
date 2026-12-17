// One owner, one outstanding draw. An event addresses the live sequence
// or an earlier lifetime. A failed terminal command is retired exactly once.
module settlement {
  var generation: int
  var phase: str
  var released: int
  var failures: int
  var event: str
  var stale: bool
  var effect: str

  action init = all {
    generation' = 0, phase' = "idle", released' = 0, failures' = 0,
    event' = "init", stale' = false, effect' = "none",
  }

  action dispatch(op: str, old: bool): bool = {
    val begin = op == "encode" and phase == "idle"
    val abort = not(old) and op == "discard" and phase == "encoded"
    // Poll can see a committed command for the first time at its terminal barrier.
    val promote = not(old) and phase == "encoded" and op.in(Set("submitted", "pollDone", "pollFailure"))
    val retire = not(old) and (
      (phase == "submitted" and op.in(Set("complete", "failed", "pollDone", "pollFailure"))) or
      (phase == "encoded" and op.in(Set("pollDone", "pollFailure"))))
    val error = retire and op.in(Set("failed", "pollFailure"))
    all {
      event' = op, stale' = old,
      generation' = generation + (if (begin) 1 else 0),
      phase' = if (begin) "encoded" else if (abort or retire) "idle"
               else if (promote) "submitted" else phase,
      released' = released + (if (abort or retire) 1 else 0),
      failures' = failures + (if (error) 1 else 0),
      effect' = if (begin) "reserve" else if (abort) "abort" else if (error) "releaseError"
                else if (retire) "release" else if (promote) "submit" else "none",
    }
  }

  action step = {
    nondet op = Set("encode", "discard", "submitted", "complete", "failed", "pollDone", "pollFailure", "pending").oneOf()
    nondet old = Set(false, true).oneOf()
    dispatch(op, old and op != "encode")
  }

  val safe = all {
    generation == released + (if (phase == "idle") 0 else 1),
    failures <= released,
    stale implies effect == "none",
    effect.in(Set("release", "releaseError", "abort")) implies phase == "idle",
  }

  run staleAfterReuseTest = init.then(dispatch("encode", false)).then(dispatch("discard", false))
    .then(dispatch("encode", false)).then(dispatch("pollDone", true))
    .expect(safe and phase == "encoded" and generation == 2 and released == 1)
  run delayedFailureTest = init.then(dispatch("encode", false)).then(dispatch("submitted", false))
    .then(dispatch("discard", false)).then(dispatch("pending", false))
    .expect(safe and phase == "submitted" and released == 0)
    .then(dispatch("failed", false)).then(dispatch("failed", false))
    .expect(safe and failures == 1 and released == 1)
  run firstPollFailureTest = init.then(dispatch("encode", false)).then(dispatch("pollFailure", false))
    .expect(safe and effect == "releaseError" and failures == 1)
  run terminalBeforeCommitTest = init.then(dispatch("encode", false)).then(dispatch("complete", false))
    .expect(safe and phase == "encoded" and released == 0)
    .then(dispatch("pollDone", false)).expect(safe and released == 1)
}
