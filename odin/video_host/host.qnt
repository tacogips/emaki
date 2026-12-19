module host {
  // One composer. 0 idle, 1 recording, 2 uncertain, 3 submitted,
  // 4 discarded, 5 terminal OK, 6 terminal error, 7 retired.
  // stage 0 none, 1 awaiting finalize, 2 awaiting ack, 3 approved, 4 suppressed
  pure val maxGeometry = 18446744073709551615
  // Seed a previously resampled window near the boundary to exercise checked u64 exhaustion.
  type State = { startupPending: bool, startupRefused: bool, metricsKnown: bool, changePending: bool, geometry: int, drawablePending: bool, viewportPending: bool, exhausted: bool, history: int, historyGeometry: int, historySurface: int, historyLayout: int, historyDamage: int, late: int, conflict: bool, stage: int, early: int, writer: bool, debt: bool, untagged: bool, phase: int, serial: int, seq: int, submitted: int,
    layout: int, damage: int, surface: int, savedLayout: int,
    savedDamage: int, savedSurface: int, savedGeometry: int, rendererCalls: int, frameCalls: int, candidateAbandons: int, awaitingFrame: bool, closing: bool, veto: bool,
    pinned: bool, token: bool, releases: int, creates: int, outcome: int }
  pure val initial = { startupPending: false, startupRefused: false, metricsKnown: true, changePending: false, geometry: maxGeometry - 2, drawablePending: false, viewportPending: false, exhausted: false, history: 0, historyGeometry: 0, historySurface: 0, historyLayout: 0, historyDamage: 0, late: 0, conflict: false, stage: 0, early: 0, writer: false, debt: false, untagged: false, phase: 0, serial: 0, seq: 0, submitted: 0,
    layout: 1, damage: 1, surface: 1, savedLayout: 0,
    savedDamage: 0, savedSurface: 0, savedGeometry: 0, rendererCalls: 0, frameCalls: 0, candidateAbandons: 0, awaitingFrame: false, closing: false, veto: false,
    pinned: false, token: false, releases: 0, creates: 0, outcome: 0 }
  var pre: State
  var post: State
  var op: str
  var serial: int
  var mismatch: int
  var good: bool
  var accepted: bool
  var startupPublished: bool
  var frameEntered: bool
  var published: bool
  var acknowledged: bool
  var readable: bool
  // Probe the previous approved copy independently of current serial and approval.
  var historyFresh: bool
  // Probe the current key without granting read permission.
  var currentFresh: bool

  pure def active(s: State): bool = s.phase > 0 and s.phase < 7
  // The probe supplies a dirty frame request to an otherwise eligible cycle.
  pure def frameCycleAdmitted(s: State): bool =
    not(s.closing) and not(s.exhausted) and not(s.startupPending) and not(s.startupRefused)
  pure def geometryReady(s: State): bool =
    not(s.exhausted) and not(s.startupPending) and not(s.startupRefused) and not(s.changePending) and
    not(s.drawablePending) and not(s.viewportPending)
  pure def fresh(s: State): bool = not(s.closing) and geometryReady(s) and
    s.layout == s.savedLayout and s.damage == s.savedDamage and s.surface == s.savedSurface and s.geometry == s.savedGeometry

  // A mismatch in any additional copied key component rejects the observation.
  // good carries encode, authorization, transfer, or final pass success.
  pure def applyEvent(s: State, a: str, id: int, wrong: int, ok: bool): State =
    if (s.startupRefused or a == "startupFrameRequest") s
    else if (a == "rendererAcquire" and frameCycleAdmitted(s) and not(s.awaitingFrame))
      { ...s, rendererCalls: s.rendererCalls + 1, awaitingFrame: ok, closing: not(ok) }
    else if (a == "frameAcquire" and frameCycleAdmitted(s) and s.awaitingFrame)
      { ...s, frameCalls: s.frameCalls + 1, awaitingFrame: false, closing: not(ok),
        candidateAbandons: s.candidateAbandons + (if (not(ok) and wrong == 0) 1 else 0) }
    else if (a == "abortFailure" and geometryReady(s) and not(active(s)) and s.stage != 1 and s.stage != 2 and not(s.closing))
      { ...s, untagged: true, closing: true, veto: true }
    else if (a == "begin" and geometryReady(s) and not(active(s)) and s.stage != 1 and s.stage != 2 and not(s.closing))
      { ...s, serial: s.serial + 1, seq: s.submitted + 1, phase: 1, stage: 0, early: 0, debt: true,
        history: if (s.stage == 3) s.serial else s.history,
        historyGeometry: if (s.stage == 3) s.savedGeometry else s.historyGeometry,
        historySurface: if (s.stage == 3) s.savedSurface else s.historySurface,
        historyLayout: if (s.stage == 3) s.savedLayout else s.historyLayout,
        historyDamage: if (s.stage == 3) s.savedDamage else s.historyDamage,
        creates: s.creates + 1, savedLayout: s.layout, savedDamage: s.damage,
        savedSurface: s.surface, savedGeometry: s.geometry, veto: not(ok), token: false, outcome: 0 }
    else if (a == "close" or (a == "drawCleanupStop" and s.phase == 1))
      { ...s, closing: true, awaitingFrame: false }
    else if (a == "edit" and not(s.closing))
      { ...s, layout: s.layout + 1, damage: s.damage + 1 }
    else if (a == "seek" and not(s.closing)) { ...s, damage: s.damage + 1 }
    else if (a == "resize" and not(s.closing)) { ...s, surface: s.surface + 1 }
    else if (a == "startupSample" and s.startupPending and not(s.metricsKnown) and
             not(s.closing) and not(s.exhausted))
      if (not(ok)) { ...s, startupPending: false, startupRefused: true, closing: true }
      else if (wrong == 0) { ...s, metricsKnown: true }
      else { ...s, startupPending: false }
    else if (a == "startupResizeReturn" and s.startupPending and s.metricsKnown and
             not(s.closing) and not(s.exhausted))
      { ...s, startupPending: false }
    else if ((a == "invalidateGeometry" or (a == "drawCleanupInvalidate" and s.phase == 1) or
              (a == "changedMetrics" and not(s.startupPending) and wrong == 0 and ok)) and
             not(s.closing) and not(s.exhausted))
      if (s.geometry == maxGeometry)
        { ...s, exhausted: true, drawablePending: true, viewportPending: true, changePending: false }
      else
        { ...s, geometry: s.geometry + 1,
          drawablePending: true, viewportPending: true, changePending: a == "changedMetrics" }
    else if (a == "publishChanged" and s.changePending and wrong == 0 and ok and not(s.closing))
      { ...s, changePending: false, metricsKnown: true }
    else if (a == "sameMetrics" and not(s.closing) and not(s.exhausted) and
             s.metricsKnown and not(s.startupPending) and not(s.changePending) and s.drawablePending and wrong == 0 and ok)
      { ...s, drawablePending: false }
    else if (a == "resample" and not(s.closing) and not(s.exhausted) and
             not(s.drawablePending) and s.viewportPending and wrong == 0 and ok)
      { ...s, viewportPending: false }
    else if (id != s.serial or wrong != 0) s
    else if (a == "finalize" and s.stage == 1)
      { ...s, stage: if (s.outcome == 5 and s.token and not(s.veto) and ok and fresh(s)) 2 else 4 }
    else if (a == "ack" and s.stage == 2)
      { ...s, stage: if (ok and fresh(s)) 3 else 4 }
    else if (not(active(s))) s
    else if (s.conflict)
      if (s.writer and Set("success","failure").contains(a))
        { ...s, writer: false, late: if (a == "success") 5 else 6 }
      else s
    else if ((a == "discard" and (s.early != 0 or s.phase == 3 or s.outcome >= 5)) or
             (a == "submit" and s.phase == 4))
      { ...s, conflict: true, veto: true, closing: true }
    else if (a == "authorize" and s.phase == 1 and not(s.veto))
      if (ok and fresh(s)) { ...s, phase: 2, writer: true } else { ...s, veto: true }
    else if (a == "discard" and (s.phase == 1 or s.phase == 2) and s.early == 0)
      { ...s, phase: 4, outcome: 4, writer: false }
    else if (a == "submit" and s.phase == 2)
      { ...s, phase: if (s.early == 0) 3 else s.early, submitted: s.seq,
        token: ok, veto: s.veto or not(ok), outcome: s.early, early: 0 }
    else if ((a == "success" or a == "failure") and s.writer) {
      val terminal = if (a == "success") 5 else 6
      if (s.phase == 2) { ...s, early: terminal, writer: false }
      else { ...s, phase: terminal, writer: false, outcome: terminal }
    }
    else if (a == "settled" and s.phase >= 4 and not(s.pinned))
      { ...s, debt: false }
    else if (a == "fault" and s.phase >= 2) { ...s, veto: true }
    else if (a == "quarantine" and s.phase >= 4)
      { ...s, pinned: true, veto: true }
    else if (a == "drained" and s.phase >= 4 and not(s.pinned) and not(s.writer) and not(s.debt))
      { ...s, phase: 7, stage: 1, releases: s.releases + 1, veto: s.veto or not(ok) }
    else s

  // The init row's serial input selects a fixture, independently of expected state.
  action initWith(mode: int): bool = {
    val s = if (mode == 1)
      { ...initial, geometry: 1, startupPending: true, metricsKnown: false,
        drawablePending: true, viewportPending: true }
      else if (mode == 2) { ...initial, geometry: 1 }
      else initial
    all {
      pre' = s, post' = s, op' = "init", serial' = mode,
      mismatch' = 0, good' = true, accepted' = true, published' = false, acknowledged' = false,
      startupPublished' = false, frameEntered' = false, historyFresh' = false, currentFresh' = false, readable' = false
    }
  }
  action init = initWith(0)
  action startupInit = initWith(1)

  action act(a: str, id: int, wrong: int, ok: bool): bool = {
    val n = applyEvent(post, a, id, wrong, ok)
    val currentProbe = a == "read" and post.serial > 0 and id == post.serial and
      wrong == 0 and ok and fresh(post)
    all {
      pre' = post, post' = n, op' = a, serial' = id, mismatch' = wrong,
      good' = ok, accepted' = (n != post),
      startupPublished' = (a == "startupSample" and post.startupPending and not(post.metricsKnown) and
        not(post.exhausted) and not(post.closing) and wrong == 0 and ok),
      frameEntered' = (a == "startupFrameRequest" and frameCycleAdmitted(post)),
      published' = (post.stage == 1 and n.stage == 2),
      acknowledged' = (post.stage == 2 and n.stage == 3),
      historyFresh' = (a == "read" and post.history > 0 and id == post.history and
        wrong == 0 and ok and not(post.closing) and geometryReady(post) and post.historySurface == post.surface and
        post.historyGeometry == post.geometry and
        post.historyLayout == post.layout and post.historyDamage == post.damage),
      currentFresh' = currentProbe,
      readable' = (currentProbe and post.stage == 3)
    }
  }
  action step = {
    // Prefer the next protocol edge. Keep rare stop and adverse inputs
    // independent of the callback key and of the transfer result.
    nondet r = 0.to(99).oneOf()
    nondet k = 0.to(9).oneOf()
    nondet quality = 0.to(9).oneOf()
    val p = post.phase
    val a = if (r == 0) "close"
      else if (r == 1) "edit"
      else if (r == 2) "seek"
      else if (r == 3) "resize"
      else if (r == 4) "discard"
      else if (r == 5) "drained"
      else if (r == 6 and not(active(post))) "abortFailure"
      else if (r == 7) "read"
      else if (r == 8) "invalidateGeometry"
      else if (r == 10 and post.drawablePending) "sameMetrics"
      else if (r == 11) "changedMetrics"
      else if (r == 13 and post.changePending) "publishChanged"
      else if (r == 12 and post.viewportPending) "resample"
      else if (r == 9) "publicFinish"
      else if (post.stage == 1) "finalize"
      else if (post.stage == 2) "ack"
      else if (post.stage == 3 and r < 60) "read"
      else if (not(active(post)) and not(geometryReady(post)) and r >= 50)
        (if (post.drawablePending) "sameMetrics" else "resample")
      else if (not(active(post))) "begin"
      else if (p == 1) (if (post.veto or r < 15) "discard" else "authorize")
      else if (r < 11) "fault"
      else if (r < 21) "pending"
      else if (p == 2 and r < 33) "discard"
      else if (p == 2 and r < 80) "submit"
      else if (p == 2 or p == 3) (if (r < 90 and r >= 80) "failure" else "success")
      else if (r < 23) "quarantine"
      else if (post.debt and r < 87) "settled"
      else "drained"
    act(a, if (k == 9 and post.serial > 0) post.serial - 1 else post.serial,
      if (k == 8) 1 else 0, quality > 0)
  }

  val safe = and {
    (pre.early != 0 and op == "discard" and serial == pre.serial and mismatch == 0)
      implies post.conflict,
    post.conflict implies (active(post) and post.veto and post.closing and
      not(published) and not(acknowledged) and not(readable)),
    (op == "publicFinish") implies (post == pre and not(acknowledged) and not(accepted)),
    post.geometry >= 1 and post.geometry <= maxGeometry and post.geometry >= pre.geometry,
    pre.exhausted implies post.exhausted,
    post.exhausted implies
      (post.geometry == maxGeometry and post.drawablePending and post.viewportPending),
    (post.startupPending or post.changePending) implies (post.drawablePending and post.viewportPending),
    geometryReady(post) implies post.metricsKnown,
    post.changePending implies (not(post.startupPending) and not(post.exhausted)),
    startupPublished == (op == "startupSample" and pre.startupPending and not(pre.metricsKnown) and
      not(pre.exhausted) and not(pre.closing) and mismatch == 0 and good),
    (op == "startupSample" and accepted) implies
      (post.startupPending == startupPublished and post.startupRefused == not(good) and
       post.drawablePending and post.viewportPending and post.metricsKnown == startupPublished and
       post.geometry == pre.geometry and post.surface == pre.surface),
    (pre.startupPending and not(pre.metricsKnown) and not(pre.exhausted) and not(pre.closing) and
     op == "startupSample" and not(good)) implies (accepted and post.startupRefused),
    post.startupRefused implies (post.closing and not(post.startupPending) and
      not(post.metricsKnown) and post.creates == 0 and post.releases == 0 and
      not(geometryReady(post)) and not(startupPublished) and not(frameEntered)),
    pre.startupRefused implies (post == pre and not(accepted)),
    (op == "startupFrameRequest") implies (post == pre and not(accepted)),
    frameEntered implies (op == "startupFrameRequest" and not(pre.startupPending) and
      not(pre.startupRefused) and not(pre.closing) and not(pre.exhausted)),
    (pre.startupPending and Set("sameMetrics", "changedMetrics", "publishChanged", "resample").contains(op))
      implies (post == pre and not(accepted)),
    (op == "startupResizeReturn" and accepted) implies
      (pre.startupPending and pre.metricsKnown and not(post.startupPending) and
       post.drawablePending and post.viewportPending and post.geometry == pre.geometry),
    (op == "publishChanged" and accepted) implies
      (pre.changePending and not(post.changePending) and post.metricsKnown and post.drawablePending and post.viewportPending),
    ((op == "invalidateGeometry" or (op == "drawCleanupInvalidate" and pre.phase == 1) or
      (op == "changedMetrics" and not(pre.startupPending) and mismatch == 0 and good)) and
     not(pre.closing) and not(pre.exhausted)) implies
      (post.drawablePending and post.viewportPending and post.damage == pre.damage and
       post.layout == pre.layout and not(fresh(post)) and
       (if (pre.geometry < maxGeometry)
         post.geometry == pre.geometry + 1 and post.surface == pre.surface
        else post.exhausted and post.surface == pre.surface)),
    (Set("sameMetrics","publishChanged","resample").contains(op)) implies
      (post.geometry == pre.geometry and post.surface == pre.surface and
       post.damage == pre.damage and post.layout == pre.layout),
    (pre.drawablePending and not(post.drawablePending)) implies
      (op == "sameMetrics" and mismatch == 0 and good and not(pre.changePending) and not(pre.startupPending) and
       not(pre.closing) and not(pre.exhausted) and post.viewportPending),
    (pre.viewportPending and not(post.viewportPending)) implies
      (op == "resample" and mismatch == 0 and good and not(pre.closing) and
       not(pre.exhausted) and not(pre.drawablePending)),
    not(geometryReady(pre)) implies
      (not(published) and not(acknowledged) and not(readable) and
       not(currentFresh) and not(historyFresh) and
       ((op == "begin" or Set("sameMetrics","changedMetrics","resample").contains(op) and
          pre.exhausted) implies (not(accepted) and post == pre))),
    post.conflict implies (post.phase == pre.phase and post.outcome == pre.outcome and
      post.token == pre.token and post.debt == pre.debt and post.early == pre.early and
      post.releases == pre.releases and post.submitted == pre.submitted),
    (post.late != 0) implies (post.conflict and post.phase == 3 and post.outcome == 0 and
      not(post.writer) and Set(5,6).contains(post.late)),
    (pre.late != 0) implies (post == pre),
    pre.conflict implies (post.conflict and post.serial == pre.serial and
      post.releases == pre.releases and post.submitted == pre.submitted and
      post.early == pre.early and post.debt == pre.debt),
    post.creates == post.releases + (if (active(post)) 1 else 0),
    post.untagged implies (post.closing and post.veto and not(active(post))),
    pre.untagged implies (post == pre and not(published)),
    post.writer == ((post.phase == 3 and post.late == 0) or (post.phase == 2 and post.early == 0)),
    (post.early != 0) implies (post.phase == 2 and post.outcome == 0 and
      post.seq == post.submitted + 1 and not(post.token) and post.debt),
    (pre.phase == 2 and Set("success","failure").contains(op)) implies
      (post.phase == 2 and post.submitted == pre.submitted and post.outcome == 0),
    (pre.early != 0 and post.phase != 2) implies
      (op == "submit" and post.outcome == pre.early and post.phase == pre.early),
    (pre.writer or pre.debt or pre.untagged or pre.early != 0) implies
      (post.releases == pre.releases and not(published)),
    (op == "drained" and (pre.writer or pre.debt)) implies (not(accepted) and post == pre),
    post.savedLayout <= post.savedDamage,
    post.layout <= post.damage,
    post.submitted >= pre.submitted,
    (post.outcome == 4) implies (post.seq == post.submitted + 1 and not(post.token)),
    (post.phase == 3 or post.outcome >= 5) implies
      (post.seq == post.submitted and (post.token or post.veto)),
    (pre.phase == 3) implies (post.phase == 3 or post.phase == 5 or post.phase == 6),
    (pre.outcome != 0 and op != "begin") implies post.outcome == pre.outcome,
    (pre.veto and op != "begin") implies post.veto,
    post.pinned implies (post.veto and post.phase >= 4 and post.phase <= 6),
    pre.pinned implies (post.pinned and post.releases == pre.releases and not(published)),
    (pre.pinned and op == "drained") implies (post == pre and not(accepted)),
    (pre.closing) implies (post.closing and post.creates == pre.creates),
    (op == "pending" or not(accepted)) implies (post == pre and not(published)),
    (not(Set("begin","edit","seek","resize","invalidateGeometry","sameMetrics","changedMetrics","publishChanged","startupSample","startupResizeReturn","resample","close","abortFailure",
      "rendererAcquire","frameAcquire","drawCleanupInvalidate","drawCleanupStop").contains(op)) and
      (mismatch != 0 or serial != pre.serial)) implies (post == pre and not(published)),
    (post.releases > pre.releases) implies
      (op == "drained" and pre.phase >= 4 and pre.phase <= 6 and post.phase == 7),
    (post.phase == 7) == (post.stage != 0),
    (pre.stage == 1 or pre.stage == 2) implies
      (post.serial == pre.serial and post.releases == pre.releases),
    (post.stage == 2 or post.stage == 3) implies
      (post.outcome == 5 and post.token and not(post.debt) and not(post.writer)),
    (post.history != 0) implies (post.history < post.serial and post.historySurface <= post.surface),
    (op == "begin" and accepted and pre.stage == 3) implies
      (post.history == pre.serial and post.historySurface == pre.savedSurface and
       post.historyGeometry == pre.savedGeometry and
       post.historyLayout == pre.savedLayout and post.historyDamage == pre.savedDamage),
    (op != "begin" or not(accepted) or pre.stage != 3) implies
      (post.history == pre.history and post.historySurface == pre.historySurface and
       post.historyGeometry == pre.historyGeometry and
       post.historyLayout == pre.historyLayout and post.historyDamage == pre.historyDamage),
    historyFresh implies (op == "read" and not(readable) and serial == pre.history and
      pre.history != 0 and pre.historySurface == pre.surface and pre.historyGeometry == pre.geometry and pre.historyDamage == pre.damage and
      pre.historyLayout == pre.layout and not(pre.closing) and geometryReady(pre) and good and mismatch == 0),
    currentFresh == (op == "read" and pre.serial > 0 and serial == pre.serial and
      good and mismatch == 0 and not(pre.closing) and geometryReady(pre) and pre.savedSurface == pre.surface and pre.savedGeometry == pre.geometry and
      pre.savedLayout == pre.layout and pre.savedDamage == pre.damage),
    historyFresh implies not(currentFresh),
    readable implies currentFresh,
    pre.closing implies (post.rendererCalls == pre.rendererCalls and post.frameCalls == pre.frameCalls and
      post.candidateAbandons == pre.candidateAbandons),
    post.rendererCalls == pre.rendererCalls + (if (op == "rendererAcquire" and accepted) 1 else 0),
    post.frameCalls == pre.frameCalls + (if (op == "frameAcquire" and accepted) 1 else 0),
    post.candidateAbandons == pre.candidateAbandons +
      (if (op == "frameAcquire" and accepted and not(good) and mismatch == 0) 1 else 0),
    (Set("rendererAcquire", "frameAcquire", "drawCleanupInvalidate", "drawCleanupStop").contains(op))
      implies (post.phase == pre.phase and post.releases == pre.releases and
        post.submitted == pre.submitted and post.damage == pre.damage and not(published) and not(acknowledged)),
    (op == "read") implies (post == pre and not(accepted)),
    (published or acknowledged or readable) implies
      (serial == pre.serial and mismatch == 0 and good and pre.phase == 7 and
       pre.outcome == 5 and pre.token and not(pre.veto) and not(pre.closing) and
       pre.savedDamage == pre.damage and pre.savedLayout == pre.layout and
       pre.savedSurface == pre.surface and pre.savedGeometry == pre.geometry and geometryReady(pre) and post.releases == pre.releases),
    published == (op == "finalize" and serial == pre.serial and mismatch == 0 and
      pre.stage == 1 and pre.outcome == 5 and pre.token and good and not(pre.veto) and fresh(pre)),
    acknowledged == (op == "ack" and serial == pre.serial and mismatch == 0 and
      pre.stage == 2 and good and fresh(pre)),
    readable == (op == "read" and serial == pre.serial and mismatch == 0 and
      pre.stage == 3 and good and fresh(pre))
  }

  run earlyTest = init.then(act("begin",1,0,true)).then(act("authorize",1,0,true))
    .then(act("success",1,0,true)).expect(post.early == 5 and post.submitted == 0)
    .then(act("drained",1,0,true)).expect(not(accepted) and not(published))
    .then(act("discard",1,1,true)).expect(not(accepted) and not(post.conflict))
    .then(act("submit",1,0,true)).then(act("settled",1,0,true)).then(act("drained",1,0,true)).expect(not(published))
    .then(act("finalize",1,0,true)).expect(published)
    .then(act("read",1,0,true)).expect(not(readable))
    .then(act("ack",1,1,true)).expect(not(acknowledged) and post.stage == 2)
    .then(act("ack",1,0,true)).expect(acknowledged)
    .then(act("read",1,0,true)).expect(readable)
    .then(act("resize",1,0,true)).then(act("read",1,0,true))
    .expect(not(readable) and post.releases == 1 and post.damage == post.savedDamage)
    .then(act("drained",1,0,true)).expect(not(accepted) and post.releases == 1)
  run conflictTest = init.then(act("begin",1,0,true)).then(act("authorize",1,0,true))
    .then(act("success",1,0,true)).then(act("drained",1,0,true))
    .then(act("discard",1,0,true)).expect(accepted and post.conflict and post.veto)
    .then(act("submit",1,0,true)).expect(not(accepted) and post.submitted == 0)
    .then(act("settled",1,0,true)).then(act("drained",1,0,true))
    .then(act("finalize",1,0,true)).expect(not(published))
    .then(act("ack",1,0,true)).expect(not(acknowledged))
    .then(act("read",1,0,true)).expect(not(readable) and post.debt and post.releases == 0)
  run approvalTest = init.then(act("begin",1,0,true)).then(act("authorize",1,0,true))
    .then(act("submit",1,0,true)).then(act("success",1,0,true))
    .then(act("settled",1,0,true)).then(act("drained",1,0,true))
    .then(act("finalize",1,0,true)).expect(published)
    .then(act("ack",1,0,false)).expect(not(acknowledged) and post.stage == 4)
    .then(act("ack",1,0,true)).expect(not(acknowledged))
    .then(act("read",1,0,true)).expect(fresh(post) and not(readable))
  run reuseTest = init.then(act("begin",1,0,false)).then(act("discard",1,0,true))
    .then(act("pending",1,0,true)).then(act("settled",1,0,true)).then(act("drained",1,0,false))
    .then(act("finalize",1,0,true)).expect(not(published))
    .then(act("begin",2,0,true)).then(act("authorize",2,0,true))
    .then(act("discard",1,0,true)).expect(not(accepted) and post.seq == 1)
    .then(act("submit",2,0,false)).then(act("failure",2,0,true))
    .then(act("close",2,0,true)).then(act("settled",2,0,true)).then(act("drained",2,0,true))
    .then(act("finalize",2,0,true))
    .expect(post.releases == 2 and not(published))
  run staleTest = init.then(act("begin",1,0,true)).then(act("authorize",1,0,true))
    .then(act("submit",1,0,true)).then(act("seek",1,0,true))
    .then(act("success",1,0,true)).then(act("settled",1,0,true)).then(act("drained",1,0,true))
    .then(act("finalize",1,0,true))
    .expect(not(published) and post.releases == 1)
  run lostTokenTest = init.then(act("begin",1,0,true)).then(act("authorize",1,0,true))
    .then(act("success",1,0,true)).then(act("submit",1,0,false)).then(act("settled",1,0,true)).then(act("drained",1,0,true))
    .then(act("finalize",1,0,true))
    .expect(post.releases == 1 and not(post.token) and not(published))
  run delayedTest = init.then(act("begin",1,0,true)).then(act("authorize",1,0,true))
    .then(act("submit",1,0,true)).then(act("discard",1,1,true)).expect(not(accepted))
    .then(act("success",1,1,true)).expect(not(accepted) and post.phase == 3)
    .then(act("success",1,0,true)).then(act("pending",1,0,true))
    .then(act("fault",1,0,false)).then(act("settled",1,0,true)).then(act("drained",1,0,true))
    .then(act("finalize",1,0,true))
    .expect(post.releases == 1 and not(published))
  run stickyTest = init.then(act("begin",1,0,true)).then(act("authorize",1,0,true))
    .then(act("fault",1,0,true)).then(act("submit",1,0,true)).expect(post.veto)
    .then(act("success",1,0,true)).then(act("settled",1,0,true)).then(act("drained",1,0,true))
    .then(act("finalize",1,0,true))
    .expect(post.veto and not(published) and post.releases == 1)
  run quarantineTest = init.then(act("begin",1,0,true)).then(act("authorize",1,0,true))
    .then(act("submit",1,0,false)).then(act("success",1,0,true))
    .then(act("quarantine",1,0,true)).then(act("close",1,0,true))
    .then(act("settled",1,0,true)).then(act("drained",1,0,true)).expect(post.pinned and not(accepted) and post.releases == 0)
  run discardDebtTest = init.then(act("begin",1,0,false)).then(act("discard",1,0,true))
    .then(act("quarantine",1,0,true)).then(act("settled",1,0,true)).then(act("drained",1,0,true))
    .expect(post.pinned and post.phase == 4 and not(accepted) and post.releases == 0)
  run prematureTest = init.then(act("begin",1,0,true)).then(act("authorize",1,0,true))
    .then(act("submit",1,0,true)).then(act("drained",1,0,true))
    .expect(post.writer and not(accepted) and post.releases == 0)
    .then(act("success",1,0,true)).then(act("pending",1,0,true))
    .then(act("drained",1,0,true)).expect(post.debt and not(accepted) and not(published))
    .then(act("settled",1,0,true)).then(act("resize",1,0,true))
    .then(act("drained",1,0,true)).expect(post.releases == 1 and not(published))
    .then(act("finalize",1,0,true)).expect(not(published))
    .then(act("begin",2,0,true)).then(act("authorize",2,0,true))
    .then(act("submit",2,0,true)).then(act("success",2,0,true))
    .then(act("settled",2,0,true)).then(act("drained",2,0,true))
    .expect(post.releases == 2 and post.stage == 1 and fresh(post))
    .then(act("resize",2,0,true)).then(act("finalize",2,0,true))
    .expect(not(published) and post.damage == post.savedDamage)
    .then(act("ack",2,0,true)).expect(not(acknowledged) and post.releases == 2)
    .then(act("begin",3,0,true)).then(act("authorize",3,0,true))
    .then(act("submit",3,0,true)).then(act("success",3,0,true))
    .then(act("settled",3,0,true)).then(act("drained",3,0,true))
    .then(act("finalize",3,0,true)).expect(published)
    .then(act("resize",3,0,true)).then(act("ack",3,0,true)).expect(not(acknowledged))
    .then(act("read",3,0,true)).expect(not(readable) and post.releases == 3)
    .then(act("invalidateGeometry",3,0,true))
    .then(act("resample",3,0,true)).expect(not(accepted) and post.drawablePending and safe)
    .then(act("changedMetrics",3,0,true)).expect(accepted and post.changePending and safe)
    .then(act("publishChanged",3,0,true)).expect(accepted and post.drawablePending and safe)
    .then(act("sameMetrics",3,0,true)).expect(accepted and post.viewportPending and safe)
    .then(act("resample",3,0,true)).expect(geometryReady(post) and safe)
  run refusedTest = init.then(act("abortFailure",0,0,false))
    .then(act("begin",1,0,true)).expect(not(accepted) and post.untagged)
    .then(act("settled",0,0,true)).then(act("drained",0,0,true))
    .expect(post.untagged and post.creates == 0 and post.releases == 0 and not(published))
  run earlyErrorTest = init.then(act("begin",1,0,true)).then(act("authorize",1,0,true))
    .then(act("failure",1,0,true)).then(act("success",1,0,true)).expect(not(accepted))
    .then(act("submit",1,0,true)).expect(post.phase == 6)
    .then(act("settled",1,0,true)).then(act("drained",1,0,true))
    .then(act("finalize",1,0,true))
    .expect(post.releases == 1 and not(published))
  run lateSuccessTest = init.then(act("begin",1,0,true)).then(act("authorize",1,0,true))
    .then(act("submit",1,0,true)).then(act("discard",1,0,true)).expect(post.conflict and post.writer)
    .then(act("success",1,0,true)).expect(post.late == 5 and not(post.writer) and safe)
    .then(act("settled",1,0,true)).then(act("drained",1,0,true))
    .expect(post.phase == 3 and post.outcome == 0 and post.debt and post.releases == 0)
  run lateErrorTest = init.then(act("begin",1,0,true)).then(act("authorize",1,0,true))
    .then(act("submit",1,0,true)).then(act("discard",1,0,true)).expect(post.conflict and post.writer)
    .then(act("failure",1,0,true)).expect(post.late == 6 and not(post.writer) and safe)
    .then(act("settled",1,0,true)).then(act("drained",1,0,true))
    .expect(post.phase == 3 and post.outcome == 0 and post.debt and post.releases == 0)
  run reverseConflictTest = init.then(act("begin",1,0,true)).then(act("authorize",1,0,true))
    .then(act("discard",1,0,true)).then(act("submit",1,0,true))
    .expect(post.conflict and post.phase == 4 and post.outcome == 4 and post.submitted == 0 and safe)
    .then(act("settled",1,0,true)).then(act("drained",1,0,true))
    .expect(post.debt and post.releases == 0)
  action retireFirstForGeometry = act("begin",1,0,true).then(act("authorize",1,0,true))
    .then(act("submit",1,0,true)).then(act("success",1,0,true))
    .then(act("publicFinish",1,0,true)).expect(not(accepted) and not(acknowledged))
    .then(act("settled",1,0,true)).then(act("drained",1,0,true))
    .then(act("finalize",1,0,true)).then(act("ack",1,0,true))
    .then(act("read",1,0,true)).expect(readable)

  action rejectStaleGeometry = act("begin",2,0,true).expect(post.history == 1)
    .then(act("read",1,0,true)).expect(historyFresh and not(readable))
    .then(act("authorize",2,0,true))
    .then(act("submit",2,0,true)).then(act("success",2,0,true))
    .then(act("read",1,0,true)).expect(historyFresh and post.releases == 1)
    // Probe the in-flight key independently of stage-3 read permission.
    .then(act("read",2,0,true)).expect(currentFresh and
      post.phase == 5 and post.stage == 0 and not(readable))
    .then(act("invalidateGeometry",2,0,true)).expect(safe and post.geometry == pre.geometry + 1 and post.surface == pre.surface and
      post.damage == pre.damage and post.layout == pre.layout and post.damage == post.savedDamage and
      post.phase == pre.phase and post.releases == pre.releases and
      not(published) and not(acknowledged) and
      post.historySurface == post.savedSurface and post.historyLayout == post.layout and
      post.historyDamage == post.damage)
    // An older acquisition cannot confirm the invalidation it raced.
    .then(act("sameMetrics",2,1,true)).expect(not(accepted) and post.drawablePending and safe)
    .then(act("sameMetrics",2,0,true)).expect(accepted and not(post.drawablePending) and post.viewportPending and safe)
    .then(act("read",1,0,true)).expect(not(historyFresh) and not(readable))
    .then(act("read",2,0,true)).expect(not(currentFresh) and
      post.phase == 5 and post.stage == 0 and post.geometry != post.savedGeometry and not(readable))
    .then(act("settled",2,0,true)).then(act("drained",2,0,true))
    .expect(post.releases == pre.releases + 1 and post.stage == 1 and not(fresh(post)))
    .then(act("finalize",2,0,true)).expect(accepted and post.stage == 4 and not(published))
    .then(act("ack",2,0,true)).expect(not(accepted) and not(acknowledged) and
      not(published) and post.damage == pre.damage and post.releases == pre.releases)
    .then(act("drained",2,0,true)).expect(not(accepted) and post.releases == 2)
    .then(act("read",1,0,true)).expect(post.history == 1 and not(historyFresh) and not(readable))
    .then(act("read",2,0,true)).expect(not(currentFresh) and not(readable) and post.releases == 2)
    .then(act("begin",3,0,true)).expect(not(accepted) and post.creates == 2 and safe)
    .then(act("resample",2,1,true)).expect(not(accepted) and post.viewportPending and safe)
    .then(act("resample",2,0,true)).expect(accepted and geometryReady(post) and safe)
    .then(act("read",1,0,true)).expect(post.history == 1 and not(historyFresh) and not(readable))
    .then(act("read",2,0,true)).expect(not(currentFresh) and not(readable) and post.releases == 2)
    // Also invalidate a still-approved copy with no intervening begin.
  action revokeApprovedGeometry = act("begin",3,0,true).then(act("authorize",3,0,true))
    .then(act("submit",3,0,true)).then(act("success",3,0,true))
    .then(act("settled",3,0,true)).then(act("drained",3,0,true))
    .then(act("finalize",3,0,true)).then(act("ack",3,0,true))
    .then(act("read",3,0,true)).expect(readable)
    .then(act("invalidateGeometry",3,0,true)).then(act("sameMetrics",3,0,true)).expect(post.stage == 3 and post.damage == pre.damage)
    .then(act("read",3,0,true)).expect(post.stage == 3 and not(currentFresh) and not(readable))
    .then(act("resample",3,0,true)).expect(geometryReady(post) and post.geometry == maxGeometry)

  action exhaustGeometry = act("begin",4,0,true).then(act("authorize",4,0,true))
    .then(act("submit",4,0,true)).then(act("success",4,0,true))
    .then(act("invalidateGeometry",4,0,true)).expect(post.exhausted and safe)
    .then(act("sameMetrics",4,0,true)).expect(not(accepted) and safe)
    .then(act("changedMetrics",4,0,true)).expect(not(accepted) and safe)
    .then(act("resample",4,0,true)).expect(not(accepted) and safe)
    .then(act("read",4,0,true)).expect(not(currentFresh) and not(readable))
    .then(act("settled",4,0,true)).then(act("drained",4,0,true)).expect(post.releases == 4 and safe)
    .then(act("finalize",4,0,true)).expect(not(published) and post.stage == 4)
    .then(act("begin",5,0,true)).expect(not(accepted) and post.creates == 4 and safe)
    .then(act("drained",4,0,true)).expect(not(accepted) and post.releases == 4 and safe)
  run sameMetricsTest = init
    .then(retireFirstForGeometry)
    .then(rejectStaleGeometry)
    .then(revokeApprovedGeometry)
    .then(exhaustGeometry)
  action requestStartupFrame = act("startupFrameRequest",0,0,true)
    .expect(safe and not(accepted) and not(frameEntered))

  run startupRaceTest = startupInit
    .then(requestStartupFrame)
    .then(act("invalidateGeometry",0,0,true))
    .then(requestStartupFrame)
    .then(act("startupSample",0,1,true))
    .expect(accepted and safe and not(startupPublished) and not(post.startupRefused) and not(geometryReady(post)))
    .then(act("startupFrameRequest",0,0,true)).expect(safe and frameEntered)
    .then(act("begin",1,0,true)).expect(not(accepted))
    .then(act("sameMetrics",0,0,true)).expect(not(accepted) and not(post.metricsKnown))
    .then(act("changedMetrics",0,0,true)).then(act("publishChanged",0,0,true))
    .then(act("sameMetrics",0,0,true)).then(act("resample",0,0,true))
    .then(act("begin",1,0,true)).expect(accepted and safe)

  run startupResizeTest = startupInit
    .then(act("startupSample",0,0,true)).expect(startupPublished and safe and not(geometryReady(post)))
    .then(requestStartupFrame)
    .then(act("invalidateGeometry",0,0,true))
    .then(requestStartupFrame)
    .then(act("sameMetrics",0,0,true)).expect(safe and not(accepted))
    .then(act("changedMetrics",0,0,true)).expect(safe and not(accepted))
    .then(act("startupResizeReturn",0,0,true)).expect(safe and accepted)
    .then(act("startupFrameRequest",0,0,true)).expect(safe and frameEntered)
    .then(act("sameMetrics",0,1,true)).expect(not(accepted))
    .then(act("resample",0,0,true)).expect(not(accepted))
    .then(act("sameMetrics",0,0,true)).then(act("resample",0,0,true))
    .then(act("begin",1,0,true)).expect(accepted and safe)

  run startupRefusalTest = startupInit
    .then(act("startupSample",0,0,false))
    .expect(safe and accepted and post.startupRefused and not(startupPublished))
    .then(act("startupSample",0,0,true)).expect(safe and not(accepted))
    .then(requestStartupFrame)
    .then(act("changedMetrics",0,0,true)).expect(safe and not(accepted))
    .then(act("publishChanged",0,0,true)).expect(safe and not(accepted))
    .then(act("sameMetrics",0,0,true)).expect(safe and not(accepted))
    .then(act("resample",0,0,true)).expect(safe and not(accepted))
    .then(act("begin",1,0,true)).expect(safe and not(accepted) and post.creates == 0)

  action discoverUnsolicitedChange = act("changedMetrics",1,0,true)
    .expect(accepted and safe and post.changePending and post.geometry == pre.geometry + 1)
    .then(act("read",1,0,true)).expect(post.stage == 3 and not(currentFresh) and not(readable))
    .then(act("invalidateGeometry",1,0,true))
    .then(act("publishChanged",1,1,true)).expect(not(accepted) and post.drawablePending)
    .then(act("changedMetrics",1,0,true)).expect(accepted and post.changePending)

  action reacquireChangedDrawable = act("publishChanged",1,0,true)
    .expect(accepted and safe and post.drawablePending and not(post.changePending))
    .then(act("resample",1,0,true)).expect(not(accepted))
    .then(act("begin",2,0,true)).expect(not(accepted))
    .then(act("invalidateGeometry",1,0,true))
    .then(act("sameMetrics",1,1,true)).expect(not(accepted))
    .then(act("sameMetrics",1,0,true))
    .then(act("begin",2,0,true)).expect(not(accepted))
    .then(act("resample",1,0,true)).expect(geometryReady(post) and safe)
    .then(act("read",1,0,true)).expect(post.stage == 3 and not(currentFresh) and not(readable))
    .then(act("begin",2,0,true)).expect(accepted and post.releases == 1 and safe)

  run unsolicitedChangeTest = initWith(2)
    .then(retireFirstForGeometry)
    .then(discoverUnsolicitedChange)
    .then(reacquireChangedDrawable)

  run changedRetirementTest = init
    .then(act("begin",1,0,true)).then(act("authorize",1,0,true))
    .then(act("submit",1,0,true)).then(act("success",1,0,true))
    .then(act("changedMetrics",1,0,true)).expect(post.changePending and safe)
    .then(act("publishChanged",1,0,true)).expect(post.drawablePending and not(geometryReady(post)))
    .then(act("settled",1,0,true)).then(act("drained",1,0,true))
    .expect(post.releases == 1 and not(published))
    .then(act("finalize",1,0,true)).expect(not(published))
    .then(act("ack",1,0,true)).expect(not(acknowledged))
    .then(act("drained",1,0,true)).expect(not(accepted) and post.releases == 1 and safe)

  action discardAfterCleanup = act("authorize",1,0,true)
    .expect(safe and post.phase == 1 and post.veto and not(post.writer))
    .then(act("submit",1,0,true)).expect(not(accepted) and post.submitted == 0)
    .then(act("discard",1,0,true)).expect(accepted and post.phase == 4)
    .then(act("settled",1,0,true)).then(act("drained",1,0,true))
    .expect(safe and post.releases == 1 and not(published))
    .then(act("finalize",1,0,true)).expect(not(published))
    .then(act("ack",1,0,true)).expect(not(acknowledged))
    .then(act("drained",1,0,true)).expect(safe and not(accepted) and post.releases == 1)

  run cleanupInvalidationTest = initWith(2).then(act("begin",1,0,true))
    .then(act("drawCleanupInvalidate",1,0,true))
    .expect(safe and post.drawablePending and post.damage == pre.damage)
    .then(discardAfterCleanup)
  run cleanupStopTest = initWith(2).then(act("begin",1,0,true))
    .then(act("drawCleanupStop",1,0,true)).expect(safe and post.closing)
    .then(discardAfterCleanup)

  run rendererStopTest = initWith(2)
    .then(act("rendererAcquire",0,0,false))
    .expect(safe and post.closing and post.rendererCalls == 1)
    .then(act("frameAcquire",0,0,true)).expect(safe and not(accepted))
    .then(act("rendererAcquire",0,0,true)).expect(safe and not(accepted) and
      post.frameCalls == 0 and post.candidateAbandons == 0 and post.creates == 0)

  action acquireRendererForFrame = act("rendererAcquire",0,0,true)
    .expect(safe and post.awaitingFrame and post.rendererCalls == 1)

  action refuseAfterFrameStop = act("frameAcquire",0,0,true).expect(safe and not(accepted))
    .then(act("rendererAcquire",0,0,true)).expect(safe and not(accepted))
    .then(act("changedMetrics",0,0,true)).expect(safe and not(accepted))
    .then(act("begin",1,0,true)).expect(safe and not(accepted) and post.creates == 0)

  run frameStopWithCandidateTest = initWith(2).then(acquireRendererForFrame)
    .then(act("frameAcquire",0,0,false))
    .expect(safe and post.closing and post.frameCalls == 1 and post.candidateAbandons == 1)
    .then(refuseAfterFrameStop)

  run frameStopWithoutCandidateTest = initWith(2).then(acquireRendererForFrame)
    .then(act("frameAcquire",0,1,false))
    .expect(safe and post.closing and post.frameCalls == 1 and post.candidateAbandons == 0)
    .then(refuseAfterFrameStop)
}
