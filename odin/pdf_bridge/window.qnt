module window {
  var op: str
  var phase: int
  var wanted: int
  var captured: int
  var pins: int
  var released: int
  var ack: bool
  var deferred: bool
  var wake: bool
  action init = all {
    op' = "init", phase' = 0, wanted' = 1, captured' = 0,
    pins' = 0, released' = 0, ack' = false, deferred' = false, wake' = false
  }
  action send(k: str): bool = {
    val superseded = k == "during" and phase == 0
    val begin = k == "draw" and phase == 0
    val submit = k == "submit" and phase == 1
    val abandon = k == "abandon" and phase == 1
    val done = k == "complete" and phase != 0
    val stale = done and captured != wanted
    val tick = k == "tick"
    all {
      op' = k,
      wanted' = wanted + (if (k == "request" or superseded) 1 else 0),
      captured' = if (begin) wanted else captured,
      phase' = if (begin) 1 else if (submit) 2 else if (done or abandon) 0 else phase,
      pins' = pins + (if (begin) 1 else 0),
      released' = released + (if (done or abandon) 1 else 0),
      ack' = (done and not(stale)),
      deferred' = if (tick) phase != 0 else superseded or deferred or stale or (k == "draw" and phase != 0),
      wake' = (tick and phase == 0)
    }
  }
  action step = {
    nondet k = Set("during","draw","submit","complete","abandon","request","tick","late").oneOf()
    send(k)
  }
  val safe = pins - released == (if (phase == 0) 0 else 1)
    and (ack implies (captured == wanted and phase == 0))
    and (wake implies phase == 0)
  run acquireTest = init.then(send("during")).then(send("tick"))
    .then(send("draw")).then(send("submit")).then(send("complete"))
  run staleTest = init.then(send("draw")).then(send("submit")).then(send("request"))
    .then(send("draw")).then(send("tick")).then(send("complete")).then(send("tick"))
    .then(send("draw")).then(send("late")).then(send("complete"))
  run abandonTest = init.then(send("draw")).then(send("abandon")).then(send("complete"))
    .then(send("draw")).then(send("complete")).then(send("submit"))
}
