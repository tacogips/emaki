// Independent lifecycle model of unattended synthetic delivery, written from the
// contract in impl-plans/emaki-silent-editors/design.md and tests/silent_editor/design.md,
// not from the Odin code. The replay adapter in tests/silent_editor/replay drives the
// production decisions of odin/silent_policy with the recorded inputs below and
// compares every observable after the initial state and after each step.
//
// Every post-state records the event (op), all eleven sampled facts and the outcome:
//   fx   0 none, 1 run the driver, 2 request one display, 3 refused
//   den  0 none, 1 terminal, 2 no driver, 3 reentry, 4 duplicate, 5 wrong window,
//        6 not live, 7 not in service, 8 depth, 9 busy, 10 process, 11 exposed,
//        12 focused, 13 gpu
// phase: 0 live, 1 stopping, 2 quiesced. A witness `pre_terminal` records whether the
// state before the step was terminal so that transition properties are single-state.
module silent {
  type Facts = {
    driver: bool, right: bool, live: bool, service: bool, depthZero: bool, idle: bool,
    inert: bool, hidden: bool, unfocused: bool, gpuOk: bool, settled: bool
  }
  type Life = {
    phase: int, failed: bool, inTurn: bool, inDriver: bool, served: bool,
    retry: bool, deliveries: int, wakes: int
  }
  type Out = { l: Life, fx: int, den: int }

  val BUDGET = 5

  var op: str
  var driver: bool
  var right: bool
  var live: bool
  var service: bool
  var depthZero: bool
  var idle: bool
  var inert: bool
  var hidden: bool
  var unfocused: bool
  var gpuOk: bool
  var settled: bool
  var phase: int
  var failed: bool
  var inTurn: bool
  var inDriver: bool
  var served: bool
  var retry: bool
  var deliveries: int
  var wakes: int
  var fx: int
  var den: int
  var pre_terminal: bool

  pure val allTrue: Facts = {
    driver: true, right: true, live: true, service: true, depthZero: true, idle: true,
    inert: true, hidden: true, unfocused: true, gpuOk: true, settled: true
  }
  pure val allFalse: Facts = {
    driver: false, right: false, live: false, service: false, depthZero: false, idle: false,
    inert: false, hidden: false, unfocused: false, gpuOk: false, settled: false
  }
  pure val fresh: Life = {
    phase: 0, failed: false, inTurn: false, inDriver: false, served: false,
    retry: false, deliveries: 0, wakes: 0
  }

  pure def isTerminal(l: Life): bool = l.phase != 0 or l.failed

  pure def decideDen(l: Life, f: Facts): int =
    if (isTerminal(l)) 1
    else if (not(f.driver)) 2
    else if (l.inDriver) 3
    else if (l.served) 4
    else if (not(f.right)) 5
    else if (not(f.live)) 6
    else if (not(f.service)) 7
    else if (not(f.depthZero)) 8
    else if (not(f.idle)) 9
    else if (not(f.inert)) 10
    else if (not(f.hidden)) 11
    else if (not(f.unfocused)) 12
    else if (not(f.gpuOk)) 13
    else 0

  pure def refuse(l: Life, d: int): Out = { l: l, fx: 3, den: d }
  pure def done(l: Life, e: int): Out = { l: l, fx: e, den: 0 }

  pure def stopping(l: Life): Life =
    { ...l, phase: if (l.phase == 0) 1 else l.phase, retry: false }

  pure def deliverOut(l: Life, f: Facts): Out =
    if (isTerminal(l)) refuse(l, 1)
    else if (not(l.inTurn)) refuse(l, 7)
    else if (decideDen(l, f) != 0) refuse(l, decideDen(l, f))
    else done({ ...l, inDriver: true, served: true, deliveries: l.deliveries + 1 }, 1)

  pure def settleOut(l: Life, f: Facts): Out =
    if (l.retry and not(isTerminal(l)) and f.settled) {
      if (not(f.gpuOk)) refuse({ ...l, failed: true, phase: 1, retry: false }, 13)
      else done({ ...l, retry: false, wakes: l.wakes + 1 }, 2)
    } else done(l, 0)

  pure def stepLife(l: Life, e: str, f: Facts): Out =
    if (e == "turn_begin") {
      if (isTerminal(l)) refuse(l, 1)
      else if (not(f.right)) refuse(l, 5)
      else if (l.inTurn or not(f.service)) refuse(l, 3)
      else done({ ...l, inTurn: true, served: false }, 0)
    }
    else if (e == "deliver") deliverOut(l, f)
    else if (e == "driver_return") done({ ...l, inDriver: false }, 0)
    else if (e == "turn_end") done({ ...l, inTurn: false, inDriver: false }, 0)
    else if (e == "stop") done(stopping(l), 0)
    else if (e == "fail") done({ ...stopping(l), failed: true }, 0)
    else if (e == "quiesce") done({ ...l, phase: 2, retry: false }, 0)
    else if (e == "busy_draw") done(if (isTerminal(l)) l else { ...l, retry: true }, 0)
    else if (e == "settle") settleOut(l, f)
    else if (e == "gpu_error") done({ ...stopping(l), failed: true }, 0)
    else done(l, 0)

  val life: Life = {
    phase: phase, failed: failed, inTurn: inTurn, inDriver: inDriver, served: served,
    retry: retry, deliveries: deliveries, wakes: wakes
  }

  action init = all {
    op' = "init",
    driver' = false, right' = false, live' = false, service' = false, depthZero' = false,
    idle' = false, inert' = false, hidden' = false, unfocused' = false, gpuOk' = false,
    settled' = false,
    phase' = 0, failed' = false, inTurn' = false, inDriver' = false, served' = false,
    retry' = false, deliveries' = 0, wakes' = 0, fx' = 0, den' = 0, pre_terminal' = false
  }

  action ev(e: str, f: Facts): bool = {
    val r = stepLife(life, e, f)
    all {
      deliveries < BUDGET,
      op' = e,
      driver' = f.driver, right' = f.right, live' = f.live, service' = f.service,
      depthZero' = f.depthZero, idle' = f.idle, inert' = f.inert, hidden' = f.hidden,
      unfocused' = f.unfocused, gpuOk' = f.gpuOk, settled' = f.settled,
      phase' = r.l.phase, failed' = r.l.failed, inTurn' = r.l.inTurn,
      inDriver' = r.l.inDriver, served' = r.l.served, retry' = r.l.retry,
      deliveries' = r.l.deliveries, wakes' = r.l.wakes, fx' = r.fx, den' = r.den,
      pre_terminal' = isTerminal(life)
    }
  }

  val EVENTS: Set[str] = Set(
    "turn_begin", "deliver", "driver_return", "turn_end", "stop", "fail",
    "quiesce", "busy_draw", "settle", "gpu_error"
  )

  action step = {
    nondet e = EVENTS.oneOf()
    nondet a = Set(true, false).oneOf()
    nondet b = Set(true, false).oneOf()
    nondet c = Set(true, false).oneOf()
    // Mostly-ready facts reach delivery; the single flipped fact explores each denial.
    nondet which = 0.to(10).oneOf()
    val f: Facts = {
      driver: which != 0, right: which != 1, live: which != 2, service: which != 3,
      depthZero: which != 4, idle: which != 5, inert: which != 6, hidden: which != 7,
      unfocused: which != 8, gpuOk: which != 9 or a, settled: which != 10 or b or c
    }
    ev(e, f)
  }

  // ---- invariants -----------------------------------------------------------

  // A delivery needs every sampled fact and a live, unfinished run.
  val inv_delivery_needs_facts =
    fx != 1 or (op == "deliver" and driver and right and live and service and depthZero and
      idle and inert and hidden and unfocused and gpuOk and not(pre_terminal) and inTurn and inDriver)
  // Terminal states never deliver and never keep a retry.
  val inv_terminal_suppresses = (not(pre_terminal) or fx != 1) and (not(phase != 0 or failed) or not(retry))
  // Terminal is sticky.
  val inv_terminal_sticky = not(pre_terminal) or phase != 0 or failed
  // The callback is only ever on the stack inside a turn.
  val inv_driver_in_turn = not(inDriver) or inTurn
  val inv_one_per_turn = not(inDriver) or served
  val inv_wake_only_after_settle = fx != 2 or (op == "settle" and settled and gpuOk)
  val inv_refusal_has_reason = (fx == 3) == (den != 0)
  val safe = inv_delivery_needs_facts and inv_terminal_suppresses and inv_terminal_sticky and
    inv_driver_in_turn and inv_one_per_turn and inv_wake_only_after_settle and inv_refusal_has_reason

  // Witnesses: each must be violated by some reachable state.
  val witness_no_delivery = deliveries == 0
  val witness_no_wake = wakes == 0

  // ---- named traces -----------------------------------------------------------

  run deliveryTest = init.then(ev("turn_begin", allTrue)).then(ev("deliver", allTrue))
    .expect(fx == 1 and deliveries == 1 and inDriver and inTurn)
    .then(ev("driver_return", allTrue)).then(ev("turn_end", allTrue))
    .expect(not(inDriver) and not(inTurn) and deliveries == 1)

  run duplicateTest = init.then(ev("turn_begin", allTrue)).then(ev("deliver", allTrue))
    .then(ev("driver_return", allTrue)).then(ev("deliver", allTrue))
    .expect(fx == 3 and den == 4 and deliveries == 1)

  run nestedTest = init.then(ev("turn_begin", allTrue)).then(ev("deliver", allTrue))
    .then(ev("turn_begin", allTrue))
    .expect(fx == 3 and den == 3 and deliveries == 1 and inDriver)

  run wrongWindowTest = init.then(ev("turn_begin", { ...allTrue, right: false }))
    .expect(fx == 3 and den == 5 and not(inTurn) and deliveries == 0)

  run stopInCallbackTest = init.then(ev("turn_begin", allTrue)).then(ev("deliver", allTrue))
    .then(ev("stop", allTrue)).then(ev("driver_return", allTrue)).then(ev("deliver", allTrue))
    .expect(fx == 3 and den == 1 and deliveries == 1 and phase == 1)
    .then(ev("turn_end", allTrue)).then(ev("turn_begin", allTrue))
    .expect(fx == 3 and den == 1 and not(inTurn))

  run failureDuringServiceTest = init.then(ev("turn_begin", allTrue)).then(ev("fail", allTrue))
    .then(ev("deliver", allTrue))
    .expect(fx == 3 and den == 1 and deliveries == 0 and failed)

  run quiesceTest = init.then(ev("turn_begin", allTrue)).then(ev("deliver", allTrue))
    .then(ev("quiesce", allTrue)).then(ev("driver_return", allTrue)).then(ev("deliver", allTrue))
    .expect(fx == 3 and den == 1 and phase == 2 and deliveries == 1)
    .then(ev("turn_end", allTrue)).then(ev("turn_begin", allTrue))
    .expect(fx == 3 and den == 1 and not(inTurn))

  run retryProgressTest = init.then(ev("busy_draw", allFalse)).then(ev("busy_draw", allFalse))
    .expect(retry and wakes == 0)
    .then(ev("settle", { ...allFalse, gpuOk: true }))
    .expect(retry and wakes == 0 and fx == 0)
    .then(ev("settle", { ...allFalse, gpuOk: true, settled: true }))
    .expect(not(retry) and wakes == 1 and fx == 2)
    .then(ev("settle", { ...allFalse, gpuOk: true, settled: true }))
    .expect(wakes == 1 and fx == 0)

  run retryGpuFailureTest = init.then(ev("busy_draw", allFalse))
    .then(ev("settle", { ...allFalse, settled: true }))
    .expect(failed and not(retry) and wakes == 0 and fx == 3 and den == 13)

  run retryStopTest = init.then(ev("busy_draw", allFalse)).then(ev("stop", allFalse))
    .then(ev("busy_draw", allFalse)).then(ev("settle", { ...allFalse, gpuOk: true, settled: true }))
    .expect(not(retry) and wakes == 0 and phase == 1)

  run denialsTest = init.then(ev("turn_begin", allTrue))
    .then(ev("deliver", { ...allTrue, hidden: false }))
    .expect(den == 11 and deliveries == 0)
    .then(ev("deliver", { ...allTrue, unfocused: false }))
    .expect(den == 12 and deliveries == 0)
    .then(ev("deliver", { ...allTrue, gpuOk: false }))
    .expect(den == 13 and deliveries == 0)
    .then(ev("deliver", { ...allTrue, inert: false }))
    .expect(den == 10 and deliveries == 0)
    .then(ev("deliver", allFalse))
    .expect(den == 2 and deliveries == 0)
}
