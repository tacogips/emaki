module host {
  // One composer. 0 idle, 1 recording, 2 uncertain, 3 submitted,
  // 4 discarded, 5 terminal OK, 6 terminal error, 7 retired.
  // stage 0 none, 1 awaiting finalize, 2 awaiting ack, 3 approved, 4 suppressed
  type State = { history: int, historySurface: int, historyLayout: int, historyDamage: int, late: int, conflict: bool, stage: int, early: int, writer: bool, debt: bool, untagged: bool, phase: int, serial: int, seq: int, submitted: int,
    layout: int, damage: int, surface: int, savedLayout: int,
    savedDamage: int, savedSurface: int, closing: bool, veto: bool,
    pinned: bool, token: bool, releases: int, creates: int, outcome: int }
  pure val initial = { history: 0, historySurface: 0, historyLayout: 0, historyDamage: 0, late: 0, conflict: false, stage: 0, early: 0, writer: false, debt: false, untagged: false, phase: 0, serial: 0, seq: 0, submitted: 0,
    layout: 1, damage: 1, surface: 1, savedLayout: 0,
    savedDamage: 0, savedSurface: 0, closing: false, veto: false,
    pinned: false, token: false, releases: 0, creates: 0, outcome: 0 }
  var pre: State
  var post: State
  var op: str
  var serial: int
  var mismatch: int
  var good: bool
  var accepted: bool
  var published: bool
  var acknowledged: bool
  var readable: bool
  // Probe the previous approved copy independently of current serial and approval.
  var historyFresh: bool
  // Probe the current key without granting read permission.
  var currentFresh: bool

  pure def active(s: State): bool = s.phase > 0 and s.phase < 7
  pure def fresh(s: State): bool = not(s.closing) and
    s.layout == s.savedLayout and s.damage == s.savedDamage and s.surface == s.savedSurface

  // A mismatch in any additional copied key component rejects the observation.
  // good carries encode, authorization, transfer, or final pass success.
  pure def applyEvent(s: State, a: str, id: int, wrong: int, ok: bool): State =
    if (a == "abortFailure" and not(active(s)) and s.stage != 1 and s.stage != 2 and not(s.closing))
      { ...s, untagged: true, closing: true, veto: true }
    else if (a == "begin" and not(active(s)) and s.stage != 1 and s.stage != 2 and not(s.closing))
      { ...s, serial: s.serial + 1, seq: s.submitted + 1, phase: 1, stage: 0, early: 0, debt: true,
        history: if (s.stage == 3) s.serial else s.history,
        historySurface: if (s.stage == 3) s.savedSurface else s.historySurface,
        historyLayout: if (s.stage == 3) s.savedLayout else s.historyLayout,
        historyDamage: if (s.stage == 3) s.savedDamage else s.historyDamage,
        creates: s.creates + 1, savedLayout: s.layout, savedDamage: s.damage,
        savedSurface: s.surface, veto: not(ok), token: false, outcome: 0 }
    else if (a == "close") { ...s, closing: true }
    else if (a == "edit" and not(s.closing))
      { ...s, layout: s.layout + 1, damage: s.damage + 1 }
    else if (a == "seek" and not(s.closing)) { ...s, damage: s.damage + 1 }
    else if (Set("resize","sameMetrics").contains(a) and not(s.closing)) { ...s, surface: s.surface + 1 }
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

  action init = all {
    pre' = initial, post' = initial, op' = "init", serial' = 0,
    mismatch' = 0, good' = true, accepted' = true, published' = false, acknowledged' = false,
    historyFresh' = false, currentFresh' = false, readable' = false
  }
  action act(a: str, id: int, wrong: int, ok: bool): bool = {
    val n = applyEvent(post, a, id, wrong, ok)
    val currentProbe = a == "read" and post.serial > 0 and id == post.serial and
      wrong == 0 and ok and fresh(post)
    all {
      pre' = post, post' = n, op' = a, serial' = id, mismatch' = wrong,
      good' = ok, accepted' = (n != post),
      published' = (post.stage == 1 and n.stage == 2),
      acknowledged' = (post.stage == 2 and n.stage == 3),
      historyFresh' = (a == "read" and post.history > 0 and id == post.history and
        wrong == 0 and ok and not(post.closing) and post.historySurface == post.surface and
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
      else if (r == 8) "sameMetrics"
      else if (r == 9) "publicFinish"
      else if (post.stage == 1) "finalize"
      else if (post.stage == 2) "ack"
      else if (post.stage == 3 and r < 60) "read"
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
    (op == "sameMetrics" and not(pre.closing)) implies
      (post.surface == pre.surface + 1 and post.damage == pre.damage and
       post.layout == pre.layout and not(fresh(post))),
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
    (not(Set("begin","edit","seek","resize","sameMetrics","close","abortFailure").contains(op)) and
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
       post.historyLayout == pre.savedLayout and post.historyDamage == pre.savedDamage),
    (op != "begin" or not(accepted) or pre.stage != 3) implies
      (post.history == pre.history and post.historySurface == pre.historySurface and
       post.historyLayout == pre.historyLayout and post.historyDamage == pre.historyDamage),
    historyFresh implies (op == "read" and not(readable) and serial == pre.history and
      pre.history != 0 and pre.historySurface == pre.surface and pre.historyDamage == pre.damage and
      pre.historyLayout == pre.layout and not(pre.closing) and good and mismatch == 0),
    currentFresh == (op == "read" and pre.serial > 0 and serial == pre.serial and
      good and mismatch == 0 and not(pre.closing) and pre.savedSurface == pre.surface and
      pre.savedLayout == pre.layout and pre.savedDamage == pre.damage),
    historyFresh implies not(currentFresh),
    readable implies currentFresh,
    (op == "read") implies (post == pre and not(accepted)),
    (published or acknowledged or readable) implies
      (serial == pre.serial and mismatch == 0 and good and pre.phase == 7 and
       pre.outcome == 5 and pre.token and not(pre.veto) and not(pre.closing) and
       pre.savedDamage == pre.damage and pre.savedLayout == pre.layout and
       pre.savedSurface == pre.surface and post.releases == pre.releases),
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
  run sameMetricsTest = init.then(act("begin",1,0,true)).then(act("authorize",1,0,true))
    .then(act("submit",1,0,true)).then(act("success",1,0,true))
    .then(act("publicFinish",1,0,true)).expect(not(accepted) and not(acknowledged))
    .then(act("settled",1,0,true)).then(act("drained",1,0,true))
    .then(act("finalize",1,0,true)).then(act("ack",1,0,true))
    .then(act("read",1,0,true)).expect(readable)
    .then(act("begin",2,0,true)).expect(post.history == 1)
    .then(act("read",1,0,true)).expect(historyFresh and not(readable))
    .then(act("authorize",2,0,true))
    .then(act("submit",2,0,true)).then(act("success",2,0,true))
    .then(act("read",1,0,true)).expect(historyFresh and post.releases == 1)
    // Probe the in-flight key independently of stage-3 read permission.
    .then(act("read",2,0,true)).expect(currentFresh and
      post.phase == 5 and post.stage == 0 and not(readable))
    .then(act("sameMetrics",2,0,true)).expect(safe and post.surface == pre.surface + 1 and
      post.damage == pre.damage and post.layout == pre.layout and post.damage == post.savedDamage and
      post.phase == pre.phase and post.releases == pre.releases and
      not(published) and not(acknowledged) and
      post.historySurface == post.savedSurface and post.historyLayout == post.layout and
      post.historyDamage == post.damage)
    .then(act("read",1,0,true)).expect(not(historyFresh) and not(readable))
    .then(act("read",2,0,true)).expect(not(currentFresh) and
      post.phase == 5 and post.stage == 0 and post.surface != post.savedSurface and not(readable))
    .then(act("settled",2,0,true)).then(act("drained",2,0,true))
    .expect(post.releases == pre.releases + 1 and post.stage == 1 and not(fresh(post)))
    .then(act("finalize",2,0,true)).expect(accepted and post.stage == 4 and not(published))
    .then(act("ack",2,0,true)).expect(not(accepted) and not(acknowledged) and
      not(published) and post.damage == pre.damage and post.releases == pre.releases)
    .then(act("drained",2,0,true)).expect(not(accepted) and post.releases == 2)
    .then(act("read",1,0,true)).expect(post.history == 1 and not(historyFresh) and not(readable))
    .then(act("read",2,0,true)).expect(not(currentFresh) and not(readable) and post.releases == 2)
    // Also invalidate a still-approved copy with no intervening begin.
    .then(act("begin",3,0,true)).then(act("authorize",3,0,true))
    .then(act("submit",3,0,true)).then(act("success",3,0,true))
    .then(act("settled",3,0,true)).then(act("drained",3,0,true))
    .then(act("finalize",3,0,true)).then(act("ack",3,0,true))
    .then(act("read",3,0,true)).expect(readable)
    .then(act("sameMetrics",3,0,true)).expect(post.stage == 3 and post.damage == pre.damage)
    .then(act("read",3,0,true)).expect(post.stage == 3 and not(currentFresh) and not(readable))
}
