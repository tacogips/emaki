// Lifecycle model of odin/media_playback sessions (manual executor view).
//
// One bound Video element, one scripted source of five frames (slots 0..4, 10 Hz, 500 ms,
// estimated last slot 4), one decode worker and one pending command. Request generations
// are small integers that are never reused. Every transition records `op` and its inputs
// (`in_n`) in the post-state, so a replay feeds only operation inputs.
//
// The model abstracts time away: the replay clock is always exactly due, so no frame is
// dropped; delayed drop, wait slicing and arithmetic are covered by the Lean vectors and
// the reducer regressions.
//
// Operations:  bind, take (executor takes pending work), serve (executor completes the
// next event of the active job and delivers it), failJob (executor fails the active
// job), redeliver (duplicate completion), play, pause, seekTo, stepDir, cancel, dispose,
// join.
module lifecycle {
  type Job = {
    id: int, kind: str, start: int, playing: bool, next: int, shownAny: bool, recov: bool
  }

  type St = {
    phase: str,        // Detached Probing Idle Decoding Unavailable Disposed Destroyed
    bgen: int,         // committed binds
    rgen: int,         // issued jobs
    cur: int,          // identity allowed to publish (0 none)
    seq: int,          // next expected sequence for cur (0 without cur)
    shown: int,        // display slot (-1 none)
    lastAck: int,      // last accepted Show of the latest job (-1 none)
    outcome: str,      // none stopped failed ended (latest job)
    recovery: int,     // 0 or 1
    leases: int,       // live references (display only: the replay holds none)
    pb: str,           // rich tag: Unloaded Ready Playing Paused Ended Loading Unavailable
    resume: str,       // saved tag while Loading
    pos: int,          // rich position_slot
    lastSlot: int,
    exact: bool,
    stgt: int,         // unacknowledged step target
    stepping: bool,
    accepted: bool,    // result of the latest delivery
    pend: Job,
    active: Job,
    haveEv: bool,      // an event was delivered before (can be redelivered)
    look: str          // action chosen at the last lookahead EOF ("show:<slot>")
  }

  pure val LAST = 4
  pure val NOJOB: Job = { id: 0, kind: "", start: 0, playing: false, next: 0, shownAny: false, recov: false }

  var op: str
  var in_n: int
  var s: St

  pure def imin(a: int, b: int): int = if (a < b) a else b
  pure def tagOf(x: St): str = if (x.pb == "Loading") x.resume else x.pb
  pure def ready(x: St): bool = x.phase == "Idle" or x.phase == "Decoding"
  pure def releaseLook(n: int): str =
    if (n == 0) "release:0" else if (n == 1) "release:1" else if (n == 2) "release:2"
    else if (n == 3) "release:3" else "release:4"
  pure def newJob(x: St, kind: str, start: int, playing: bool): Job =
    { id: x.rgen + 1, kind: kind, start: start, playing: playing, next: start, shownAny: false, recov: false }

  // ---- commands (owner thread) -------------------------------------------------------

  pure def doBind(x: St): St =
    if (x.phase != "Detached") x
    else {
      ...x, phase: "Probing", bgen: x.bgen + 1, rgen: x.rgen + 1, cur: x.rgen + 1, seq: 1,
      pend: newJob(x, "probe", 0, false), lastAck: -1, outcome: "none", recovery: 0
    }

  pure def doPlay(x: St): St = {
    val t = tagOf(x)
    val p = if (x.pb == "Loading" and x.stepping) x.stgt else x.pos
    val p2 = if (t == "Ended") 0 else p
    if (not(ready(x))) x
    else {
      ...x, rgen: x.rgen + 1, cur: x.rgen + 1, seq: 1, pend: newJob(x, "play", p2, true),
      pb: "Loading", resume: "Playing", pos: p2, stepping: false, phase: "Decoding",
      lastAck: -1, outcome: "none", recovery: 0
    }
  }

  pure def doPause(x: St): St = {
    val t = tagOf(x)
    val np = if (t == "Playing") "Paused" else t
    if (x.phase == "Decoding")
      {
        ...x, pb: np, resume: np, pos: if (x.shown >= 0) x.shown else 0, cur: 0, seq: 0,
        pend: NOJOB, phase: "Idle", stepping: false
      }
    else if (x.phase == "Idle") { ...x, pb: np, resume: np }
    else x
  }

  pure def doSeek(x: St, t0: int): St = {
    val tg = tagOf(x)
    val np = imin(t0, x.lastSlot)
    val tag2 = if (tg == "Ended") "Paused" else tg
    if (not(ready(x))) x
    else {
      ...x, rgen: x.rgen + 1, cur: x.rgen + 1, seq: 1,
      pend: newJob(x, "seek", np, tag2 == "Playing"),
      pb: "Loading", resume: tag2, pos: np, stepping: false, phase: "Decoding",
      lastAck: -1, outcome: "none", recovery: 0
    }
  }

  pure def doStep(x: St, dir: int): St = {
    val prior = if (x.shown >= 0) x.shown else 0
    val back = if (prior > 0) prior - 1 else 0
    val fwd = if (x.exact and prior >= x.lastSlot) x.lastSlot else prior + 1
    val target = if (dir == 1) back else fwd
    val tg = tagOf(x)
    val tag2 = if (tg == "Playing" or tg == "Ended") "Paused" else tg
    if (not(ready(x))) x
    else {
      ...x, rgen: x.rgen + 1, cur: x.rgen + 1, seq: 1, pend: newJob(x, "step", target, false),
      pb: "Loading", resume: tag2, pos: prior, stgt: target, stepping: true, phase: "Decoding",
      lastAck: -1, outcome: "none", recovery: 0
    }
  }

  pure def doCancel(x: St): St =
    if (x.phase == "Probing") { ...x, phase: "Detached", cur: 0, seq: 0, pend: NOJOB }
    else if (ready(x)) doPause(x)
    else x

  pure def doDispose(x: St): St =
    if (x.phase == "Disposed" or x.phase == "Destroyed") x
    else { ...x, phase: "Disposed", cur: 0, seq: 0, pend: NOJOB, shown: -1, leases: 0 }

  // ---- executor ------------------------------------------------------------------------

  pure def doTake(x: St): St =
    if (x.active.id == 0 and x.pend.id != 0) { ...x, active: x.pend, pend: NOJOB } else x

  pure def showAt(x: St, slot: int, recov: bool): St = {
    ...x,
    pb: if (x.pb == "Loading") x.resume else x.pb,
    pos: slot, shown: slot, lastAck: slot, seq: x.seq + 1, leases: 1, stepping: false,
    accepted: true, haveEv: true,
    recovery: if (recov) 1 else x.recovery,
    active: { ...x.active, shownAny: true, next: if (recov) LAST + 1 else slot + 1, recov: recov }
  }

  pure def endEv(x: St): St = {
    ...x, pos: x.lastAck, lastSlot: x.lastAck, exact: true, pb: "Ended", resume: "Ended",
    cur: 0, seq: 0, phase: "Idle", outcome: "ended", active: NOJOB, accepted: true,
    haveEv: true, stepping: false
  }

  pure def stopEv(x: St): St = {
    ...x, cur: 0, seq: 0, phase: "Idle", outcome: "stopped", active: NOJOB, accepted: true,
    haveEv: true
  }

  pure def doServe(x: St): St = {
    val a = x.active
    if (a.id != x.cur)
      // stale worker: the event is rejected and nothing else changes
      { ...x, active: NOJOB, accepted: false, haveEv: true }
    else if (a.kind == "probe")
      {
        ...x, active: NOJOB, cur: 0, seq: 0, phase: "Idle", pb: "Ready", resume: "Ready",
        pos: 0, lastSlot: LAST, exact: false, shown: -1, leases: 0, accepted: true, haveEv: true
      }
    else if (not(a.shownAny) and a.start > LAST) showAt(x, LAST, true)
    else if (a.shownAny and not(a.playing))
      (if (a.start >= LAST) endEv(x) else stopEv(x))
    else if (a.shownAny and a.next > LAST) endEv(x)
    else showAt(x, a.next, false)
  }

  pure def failEnabled(x: St): bool = {
    val a = x.active
    a.id != 0 and a.id == x.cur and (a.kind == "probe" or not(a.shownAny) or a.playing)
  }

  pure def doFail(x: St): St = {
    ...x, pb: "Unavailable", resume: "Unavailable", phase: "Unavailable", shown: -1, leases: 0,
    cur: 0, seq: 0, outcome: "failed", active: NOJOB, accepted: true, haveEv: true,
    stepping: false, pend: NOJOB
  }

  pure def doJoin(x: St): St =
    if (x.phase == "Disposed" and x.active.id == 0) { ...x, phase: "Destroyed" } else x

  // ---- actions ---------------------------------------------------------------------------

  action init = all {
    op' = "init",
    in_n' = 0,
    s' = {
      phase: "Detached", bgen: 0, rgen: 0, cur: 0, seq: 0, shown: -1, lastAck: -1,
      outcome: "none", recovery: 0, leases: 0, pb: "Unloaded", resume: "Unloaded", pos: 0,
      lastSlot: 0, exact: false, stgt: 0, stepping: false, accepted: false,
      pend: NOJOB, active: NOJOB, haveEv: false, look: ""
    }
  }

  action bind = all { s.phase != "Destroyed", op' = "bind", in_n' = 0, s' = doBind(s) }
  action take = all { s.phase != "Destroyed", op' = "take", in_n' = 0, s' = doTake(s) }
  action serve = all {
    s.active.id != 0, op' = "serve", in_n' = 0, s' = doServe(s)
  }
  // The last frame arrives late (lateness beyond one resolution step, unpinned). The reducer
  // reads once ahead, sees EOF and must keep the late frame: Show, never Release.
  action serveLate = all {
    s.active.id != 0, s.active.id == s.cur, s.active.kind != "probe", s.active.playing,
    s.active.shownAny, s.active.next == LAST,
    op' = "serveLate", in_n' = 0,
    s' = { ...showAt(s, LAST, false), look: "show:4" }
  }
  // The next frame arrives late (unpinned: a frame was already acknowledged). The reducer
  // looks ahead, sees a valid newer frame and releases the late one unseen: the newer frame
  // is shown and the late slot is never presented.
  action serveDrop = all {
    s.active.id != 0, s.active.id == s.cur, s.active.kind != "probe", s.active.playing,
    s.active.shownAny, not(s.active.recov), s.active.next < LAST,
    op' = "serveDrop", in_n' = 0,
    s' = { ...showAt(s, s.active.next + 1, false), look: releaseLook(s.active.next) }
  }
  action failJob = all { failEnabled(s), op' = "fail", in_n' = 0, s' = doFail(s) }
  action redeliver = all {
    s.haveEv, op' = "redeliver", in_n' = 0, s' = { ...s, accepted: false }
  }
  action play = all { s.phase != "Destroyed", op' = "play", in_n' = 0, s' = doPlay(s) }
  action pause = all {
    s.phase != "Destroyed", op' = "pause", in_n' = 0, s' = if (ready(s)) doPause(s) else s
  }
  action seekTo(t: int): bool = all {
    s.phase != "Destroyed", op' = "seek", in_n' = t, s' = doSeek(s, t)
  }
  action stepDir(d: int): bool = all {
    s.phase != "Destroyed", op' = "step", in_n' = d, s' = doStep(s, d)
  }
  action cancel = all { s.phase != "Destroyed", op' = "cancel", in_n' = 0, s' = doCancel(s) }
  action dispose = all { s.phase != "Destroyed", op' = "dispose", in_n' = 0, s' = doDispose(s) }
  action join = all { s.phase == "Disposed", op' = "join", in_n' = 0, s' = doJoin(s) }

  action seekAny = {
    nondet t = oneOf(0.to(4))
    seekTo(t)
  }
  action stepAny = {
    nondet d = oneOf(0.to(1))
    stepDir(d)
  }

  // Random exploration is weighted toward progress (take/serve/play) so traces reach Playing,
  // Paused and Ended; terminal actions (dispose, probe failure, cancel) are gated until a
  // request has been issued after the probe. Directed tests use the actions unrestricted.
  action step = any {
    bind, take, take, serve, serve, serve, serve, serveLate, serveDrop, serveDrop,
    all { s.active.kind != "probe", s.rgen >= 3, failJob },
    redeliver, play, play, play, pause, seekAny, stepAny,
    all { s.rgen >= 2, cancel },
    all { s.rgen >= 4, dispose }, join
  }

  // ---- invariants -------------------------------------------------------------------------

  // Only the latest issued request may publish; requests are never reused.
  val currentIsLatest = s.cur == 0 or s.cur == s.rgen
  val identitiesBounded = s.active.id <= s.rgen and s.pend.id <= s.rgen
  // A queued job is always the current one: a command supersedes older pending work.
  val pendingIsCurrent = s.pend.id == 0 or s.pend.id == s.cur
  // The sequence number exists exactly while a request may publish.
  val sequenceMatchesCurrent = (s.seq == 0) == (s.cur == 0)
  // Nothing publishes or holds a display after disposal.
  val disposedIsDetached =
    (s.phase == "Disposed" or s.phase == "Destroyed")
      implies (s.cur == 0 and s.pend.id == 0 and s.leases == 0 and s.shown == -1)
  // Ended records exactly the last acknowledged slot of its request.
  val endEqualsAcknowledged =
    (s.outcome == "ended") implies (s.exact and (s.lastAck == -1 or s.lastSlot == s.lastAck))
  // A committed failure clears the display.
  val failureClearsDisplay =
    (s.outcome == "failed" and s.phase == "Unavailable") implies (s.shown == -1 and s.pb == "Unavailable")
  // Bounded ownership: one display reference; no display, no references.
  val boundedLeases = s.leases == (if (s.shown >= 0) 1 else 0)
  // A decoding session has current work; loading only exists while it does or after disposal.
  val decodingHasCurrent = (s.phase == "Decoding") implies (s.cur != 0)
  val loadingHasWork =
    (s.pb == "Loading") implies (s.phase == "Decoding" or s.phase == "Disposed" or s.phase == "Destroyed")
  val probingIsNotLoading = (s.phase == "Probing") implies (s.pb != "Loading")
  // Accepted slots stay within the source and positions within one beyond it.
  val slotsBounded = s.shown <= LAST and s.lastAck <= LAST and s.pos <= LAST + 1
  // A recovery is performed at most once per request.
  val recoveryOnce = s.recovery == 0 or s.recovery == 1
  // Ended is never reported without the exact end knowledge.
  val endedIsExact = (s.pb == "Ended") implies s.exact

  val safe = and {
    currentIsLatest, identitiesBounded, pendingIsCurrent, sequenceMatchesCurrent,
    disposedIsDetached, endEqualsAcknowledged, failureClearsDisplay, boundedLeases,
    decodingHasCurrent, loadingHasWork, probingIsNotLoading, slotsBounded, recoveryOnce,
    endedIsExact
  }

  // ---- directed cases (names end in Test) -------------------------------------------------------

  // Bind, probe, play through five frames to the natural end.
  run playToEndTest = init.then(bind).then(take).then(serve).then(play).then(take)
    .then(serve).then(serve).then(serve).then(serve).then(serve).then(serve)

  // Pause after 0,1,2; the superseded worker is blocked; resume from 2 through 5 frames.
  run pauseResumeTest = init.then(bind).then(take).then(serve).then(play).then(take)
    .then(serve).then(serve).then(serve).then(pause).then(take).then(play)
    .then(serve).then(take).then(serve).then(serve).then(serve).then(serve)

  // Seek and both step directions, with one step superseded by another.
  run seekStepTest = init.then(bind).then(take).then(serve).then(seekTo(2)).then(take)
    .then(serve).then(serve).then(stepDir(0)).then(take).then(serve).then(serve)
    .then(stepDir(1)).then(stepDir(0)).then(take).then(serve).then(take).then(serve)

  // Ended restarts at zero, and a backward step from Ended then play before acknowledgment.
  run endedRestartTest = init.then(bind).then(take).then(serve).then(seekTo(4)).then(take)
    .then(serve).then(serve).then(play).then(take).then(serve).then(serve)
    .then(serve).then(serve).then(serve).then(serve)
  run endedStepPlayTest = init.then(bind).then(take).then(serve).then(seekTo(4)).then(take)
    .then(serve).then(serve).then(stepDir(1)).then(play).then(take).then(serve)
    .then(take).then(serve).then(serve)

  // Underestimate: pause at the last frame, step beyond it, recover by scanning from zero.
  run recoveryTest = init.then(bind).then(take).then(serve).then(play).then(take)
    .then(serve).then(serve).then(serve).then(serve).then(serve).then(pause).then(stepDir(0))
    .then(serve).then(take).then(serve).then(serve)

  // An active job that already recovered is superseded before Finish; its stale unwind is
  // served afterwards and must not restore recovery on the newer request (stale isolation).
  run recoverySupersededTest = init.then(bind).then(take).then(serve).then(play).then(take)
    .then(serve).then(serve).then(serve).then(serve).then(serve).then(pause).then(stepDir(0))
    .then(serve).then(take).then(serve).then(play).then(serve).then(take).then(serve)

  // Negative-control case: frame 4 is late, the lookahead read hits EOF, frame 4 is still shown.
  run lateEofTest = init.then(bind).then(take).then(serve).then(play).then(take)
    .then(serve).then(serve).then(serve).then(serve).then(serveLate).then(serve)

  // Play while Playing restarts the request from the position slot (view.rs), superseding the
  // blocked worker whose event is rejected.
  run playWhilePlayingTest = init.then(bind).then(take).then(serve).then(play).then(take)
    .then(serve).then(serve).then(play).then(take).then(serve).then(take)
    .then(serve).then(serve).then(serve).then(serve).then(serve)

  // Late drop: frame 2 arrives late, a valid newer frame 3 exists, so 2 is released unseen.
  run lateDropTest = init.then(bind).then(take).then(serve).then(play).then(take)
    .then(serve).then(serve).then(serveDrop).then(serve).then(serve)

  // Probe failure, play failure and a failure after the first frame.
  run probeFailureTest = init.then(bind).then(take).then(failJob).then(play).then(pause)
  run playFailureTest = init.then(bind).then(take).then(serve).then(play).then(take)
    .then(serve).then(failJob).then(bind).then(play).then(cancel)

  // Cancel retires a probe to Detached; its blocked worker is rejected; rebinding probes fresh.
  run cancelProbeTest = init.then(bind).then(take).then(cancel).then(pause).then(serve)
    .then(bind).then(take).then(serve).then(cancel)

  // Commands before the probe finishes and after unavailability do nothing.
  run notReadyTest = init.then(play).then(bind).then(play).then(pause).then(seekTo(1))
    .then(stepDir(0)).then(take).then(failJob).then(play).then(seekTo(2)).then(stepDir(1))
    .then(cancel)

  // Stale completions: a replaced request, a duplicate event and a rejected old event.
  run staleDuplicateTest = init.then(bind).then(take).then(serve).then(redeliver).then(play)
    .then(take).then(serve).then(seekTo(3)).then(redeliver).then(serve).then(take)
    .then(serve).then(redeliver)

  // Dispose during Loading and with a blocked worker; join is Busy until it unwinds.
  run disposeLoadingTest = init.then(bind).then(take).then(serve).then(play).then(take)
    .then(dispose).then(join).then(serve).then(redeliver).then(dispose)
    .then(play).then(bind).then(join)
  run disposeIdleTest = init.then(bind).then(take).then(serve).then(dispose).then(join)
}
