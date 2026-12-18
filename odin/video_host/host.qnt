module host {
  // One composer. 0 idle, 1 recording, 2 uncertain, 3 submitted,
  // 4 discarded, 5 terminal OK, 6 terminal error, 7 retired.
  type State = { phase: int, serial: int, seq: int, submitted: int,
    layout: int, damage: int, surface: int, savedLayout: int,
    savedDamage: int, savedSurface: int, closing: bool, veto: bool,
    pinned: bool, token: bool, releases: int, creates: int, outcome: int }
  pure val initial = { phase: 0, serial: 0, seq: 0, submitted: 0,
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

  pure def active(s: State): bool = s.phase > 0 and s.phase < 7
  pure def fresh(s: State): bool = not(s.closing) and
    s.layout == s.savedLayout and s.damage == s.savedDamage and s.surface == s.savedSurface

  // A mismatch in any additional copied key component rejects the observation.
  // good carries encode, authorization, transfer, or final pass success.
  pure def applyEvent(s: State, a: str, id: int, wrong: int, ok: bool): State =
    if (a == "begin" and not(active(s)) and not(s.closing))
      { ...s, serial: s.serial + 1, seq: s.submitted + 1, phase: 1,
        creates: s.creates + 1, savedLayout: s.layout, savedDamage: s.damage,
        savedSurface: s.surface, veto: not(ok), token: false, outcome: 0 }
    else if (a == "close") { ...s, closing: true }
    else if (a == "edit" and not(s.closing))
      { ...s, layout: s.layout + 1, damage: s.damage + 1 }
    else if (a == "seek" and not(s.closing)) { ...s, damage: s.damage + 1 }
    else if (a == "resize" and not(s.closing)) { ...s, surface: s.surface + 1 }
    else if (not(active(s)) or id != s.serial or wrong != 0) s
    else if (a == "authorize" and s.phase == 1 and not(s.veto))
      if (ok and fresh(s)) { ...s, phase: 2 } else { ...s, veto: true }
    else if (a == "discard" and (s.phase == 1 or s.phase == 2))
      { ...s, phase: 4, outcome: 4 }
    else if (a == "submit" and s.phase == 2)
      { ...s, phase: 3, submitted: s.seq, token: ok, veto: s.veto or not(ok) }
    else if ((a == "success" or a == "failure") and (s.phase == 2 or s.phase == 3)) {
      val transferred = if (s.phase == 2) ok else s.token
      val terminal = if (a == "success") 5 else 6
      { ...s, phase: terminal, submitted: s.seq, token: transferred,
        veto: s.veto or not(transferred), outcome: terminal }
    }
    else if (a == "fault" and s.phase >= 2) { ...s, veto: true }
    else if (a == "quarantine" and s.phase >= 4)
      { ...s, pinned: true, veto: true }
    else if (a == "drained" and s.phase >= 4 and not(s.pinned))
      { ...s, phase: 7, releases: s.releases + 1, veto: s.veto or not(ok) }
    else s

  action init = all {
    pre' = initial, post' = initial, op' = "init", serial' = 0,
    mismatch' = 0, good' = true, accepted' = true, published' = false
  }
  action act(a: str, id: int, wrong: int, ok: bool): bool = {
    val n = applyEvent(post, a, id, wrong, ok)
    all {
      pre' = post, post' = n, op' = a, serial' = id, mismatch' = wrong,
      good' = ok, accepted' = (n != post),
      published' = (n.releases > post.releases and n.outcome == 5 and
        n.token and not(n.veto) and fresh(n))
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
      else if (not(active(post))) "begin"
      else if (p == 1) (if (post.veto or r < 15) "discard" else "authorize")
      else if (r < 11) "fault"
      else if (r < 21) "pending"
      else if (p == 2 and r < 33) "discard"
      else if (p == 2 and r < 80) "submit"
      else if (p == 2 or p == 3) (if (r < 90 and r >= 80) "failure" else "success")
      else if (r < 23) "quarantine"
      else "drained"
    act(a, if (k == 9 and post.serial > 0) post.serial - 1 else post.serial,
      if (k == 8) 1 else 0, quality > 0)
  }

  val safe = and {
    post.creates == post.releases + (if (active(post)) 1 else 0),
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
    (not(Set("begin","edit","seek","resize","close").contains(op)) and
      (mismatch != 0 or serial != pre.serial)) implies (post == pre and not(published)),
    (post.releases > pre.releases) implies
      (op == "drained" and pre.phase >= 4 and pre.phase <= 6 and post.phase == 7),
    published == (op == "drained" and serial == pre.serial and mismatch == 0 and
      pre.phase == 5 and pre.token and good and not(pre.veto) and not(pre.closing) and
      pre.savedDamage == pre.damage and pre.savedLayout == pre.layout and
      pre.savedSurface == pre.surface)
  }

  run earlyTest = init.then(act("begin",1,0,true)).then(act("authorize",1,0,true))
    .then(act("success",1,0,true)).then(act("drained",1,0,true)).expect(published)
    .then(act("drained",1,0,true)).expect(not(accepted) and post.releases == 1)
  run reuseTest = init.then(act("begin",1,0,false)).then(act("discard",1,0,true))
    .then(act("pending",1,0,true)).then(act("drained",1,0,false))
    .then(act("begin",2,0,true)).then(act("authorize",2,0,true))
    .then(act("discard",1,0,true)).expect(not(accepted) and post.seq == 1)
    .then(act("submit",2,0,false)).then(act("failure",2,0,true))
    .then(act("close",2,0,true)).then(act("drained",2,0,true))
    .expect(post.releases == 2 and not(published))
  run staleTest = init.then(act("begin",1,0,true)).then(act("authorize",1,0,true))
    .then(act("submit",1,0,true)).then(act("seek",1,0,true))
    .then(act("success",1,0,true)).then(act("drained",1,0,true))
    .expect(not(published) and post.releases == 1)
  run lostTokenTest = init.then(act("begin",1,0,true)).then(act("authorize",1,0,true))
    .then(act("success",1,0,false)).then(act("drained",1,0,true))
    .expect(post.releases == 1 and not(post.token) and not(published))
  run delayedTest = init.then(act("begin",1,0,true)).then(act("authorize",1,0,true))
    .then(act("submit",1,0,true)).then(act("discard",1,0,true)).expect(not(accepted))
    .then(act("success",1,1,true)).expect(not(accepted) and post.phase == 3)
    .then(act("success",1,0,true)).then(act("pending",1,0,true))
    .then(act("fault",1,0,false)).then(act("drained",1,0,true))
    .expect(post.releases == 1 and not(published))
  run stickyTest = init.then(act("begin",1,0,true)).then(act("authorize",1,0,true))
    .then(act("fault",1,0,true)).then(act("submit",1,0,true)).expect(post.veto)
    .then(act("success",1,0,true)).then(act("drained",1,0,true))
    .expect(post.veto and not(published) and post.releases == 1)
  run quarantineTest = init.then(act("begin",1,0,true)).then(act("authorize",1,0,true))
    .then(act("submit",1,0,false)).then(act("success",1,0,true))
    .then(act("quarantine",1,0,true)).then(act("close",1,0,true))
    .then(act("drained",1,0,true)).expect(post.pinned and not(accepted) and post.releases == 0)
  run discardDebtTest = init.then(act("begin",1,0,false)).then(act("discard",1,0,true))
    .then(act("quarantine",1,0,true)).then(act("drained",1,0,true))
    .expect(post.pinned and post.phase == 4 and not(accepted) and post.releases == 0)
}
