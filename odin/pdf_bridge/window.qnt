module window {
  var op: str
  var spent: bool
  var stopped: bool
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
    spent' = false, stopped' = false, pins' = 0, released' = 0, ack' = false, deferred' = false, wake' = false
  }
  action send(k: str): bool = {
    val superseded = k == "during" and phase == 0
    val invalid = superseded or ((k == "keys" or k == "revision") and phase == 0)
    val exhausted = invalid and spent
    val begin = k == "draw" and phase == 0
    val submit = k == "submit" and phase == 1
    val abandon = k == "abandon" and phase == 1
    val done = k == "complete" and phase != 0
    val stale = done and captured != wanted
    val tick = k == "tick"
    all {
      op' = k,
      spent' = if (done or submit) false else spent or invalid,
      stopped' = (stopped or exhausted),
      wanted' = wanted + (if (k == "request" or superseded) 1 else 0),
      captured' = if (begin) wanted else captured,
      phase' = if (begin) 1 else if (submit) 2 else if (done or abandon) 0 else phase,
      pins' = pins + (if (begin) 1 else 0),
      released' = released + (if (done or abandon) 1 else 0),
      ack' = (done and not(stale)),
      deferred' = if (exhausted) false else if (tick) phase != 0 else invalid or deferred or stale or (k == "draw" and phase != 0),
      wake' = (tick and phase == 0)
    }
  }
  action step = {
    nondet k = Set("during","keys","revision","draw","submit","complete","abandon","request","tick","late").oneOf()
    send(if (stopped) "halt" else k)
  }
  val safe = pins - released == (if (phase == 0) 0 else 1)
    and (ack implies (captured == wanted and phase == 0))
    and (wake implies phase == 0)
    and (stopped implies (spent and phase == 0 and not(wake) and not(deferred)))
  run publicationTest = init.then(send("keys"))
    .expect(safe and spent and deferred and pins == 0 and wanted == 1)
    .then(send("tick")).expect(wake)
    .then(send("draw")).then(send("submit")).then(send("complete"))
    .expect(safe and ack and not(spent) and pins == 1 and released == 1)
    .then(send("revision")).expect(deferred and spent and not(ack))
    .then(send("keys")).expect(safe and stopped and pins == 1 and wanted == 1)
  run exhaustedTest = init.then(send("during")).then(send("tick")).expect(wake and spent)
    .then(send("draw")).then(send("abandon")).then(send("during")).expect(stopped and safe)
  run resetTest = init.then(send("during")).then(send("draw")).then(send("complete"))
    .then(send("during")).expect(spent and not(stopped) and deferred)
    .then(send("draw")).then(send("submit")).expect(not(spent))
  run acquireTest = init.then(send("during")).then(send("tick"))
    .then(send("draw")).then(send("submit")).then(send("complete"))
  run staleTest = init.then(send("draw")).then(send("submit")).then(send("request"))
    .then(send("draw")).then(send("tick")).then(send("complete")).then(send("tick"))
    .then(send("draw")).then(send("late")).then(send("complete"))
  run abandonTest = init.then(send("draw")).then(send("abandon")).then(send("complete"))
    .then(send("draw")).then(send("complete")).then(send("submit"))
}
