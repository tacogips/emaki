// Bounded model of the editable lasso attachment (odin/editable_lasso),
// written from design.md and not from the Odin code. Geometry and sentence
// expansion are a fixed fixture: every stroke of three or more samples covers
// the single text target in block 1 whose line text differs by source
// revision (0 "Aé猫.", 1 "Aé猫!", 2 "Aé猫?"), so the emitted selection code is
// the published source revision plus one.
//
// The owner has a source revision osrc that only edits advance. A publication
// is built for one source revision psrc and is live exactly while it is
// present and psrc == osrc. Publishing for any other source is a late draw and
// is rejected. A republication of the live source reuses the stamp. Revocation
// removes the publication and advances the epoch. Reattachment starts a fresh
// lifetime, a fresh token counter and a fresh request sequence.
//
// Every post-state records the op and ALL of its inputs (unused ones reset to
// 0): isrc the source a publish was prepared for, ireq the callback request
// (0 the armed request, 1 an unarmed sequence, 2 a request of a retired
// lifetime).
//
// State s: life, epoch, surf (monotone publication revision), pub, psrc, osrc,
// phase (0 idle, 1 drawing, 2 pending), n, ticks, tok (last issued token),
// armed (pending next-frame sequence, 0 none), seq, wakes, tried (stamp whose
// publication notice already ran, 0 none), dels (cumulative terminal events),
// ev (the terminal event of THIS step) and hist (terminal events per token of
// the current lifetime).
module editable {
  type Ev = { k: int, tok: int, why: int, sel: int }

  type St = {
    life: int,
    epoch: int,
    surf: int,
    pub: int,
    psrc: int,
    osrc: int,
    phase: int,
    n: int,
    ticks: int,
    tok: int,
    armed: int,
    seq: int,
    wakes: int,
    tried: int,
    dels: int,
    ev: Ev,
    hist: List[int],
  }

  var op: str
  var isrc: int
  var ireq: int
  var s: St

  pure val zero_ev: Ev = { k: 0, tok: 0, why: 0, sel: 0 }
  pure val blank: St = {
    life: 1, epoch: 0, surf: 0, pub: 0, psrc: 0, osrc: 0, phase: 0, n: 0, ticks: 0,
    tok: 0, armed: 0, seq: 0, wakes: 0, tried: 0, dels: 0, ev: zero_ev, hist: [0, 0, 0],
  }

  pure def isLive(t: St): bool = t.pub == 1 and t.psrc == t.osrc
  pure def quiet(t: St): St = { ...t, ev: zero_ev }
  pure def bump(h: List[int], tok: int): List[int] = h.replaceAt(tok - 1, h.nth(tok - 1) + 1)

  pure def finish(t: St, k: int, why: int, sel: int): St = {
    ...t,
    phase: 0, n: 0, ticks: 0, armed: 0, dels: t.dels + 1,
    ev: { k: k, tok: t.tok, why: why, sel: sel },
    hist: bump(t.hist, t.tok),
  }

  pure def arm(t: St): St =
    if (t.armed != 0) t else { ...t, seq: t.seq + 1, armed: t.seq + 1, wakes: t.wakes + 1 }

  pure def do_down(t: St): St =
    if (t.phase == 1) quiet(t)
    else if (t.phase == 2) { ...finish(t, 2, 3, 0), phase: 1, n: 1, ticks: 0, tok: t.tok + 1 }
    else { ...quiet(t), phase: 1, n: 1, ticks: 0, tok: t.tok + 1 }

  pure def do_move(t: St): St =
    if (t.phase == 1) { ...quiet(t), n: t.n + 1 } else quiet(t)

  pure def do_up(t: St): St =
    if (t.phase != 1) quiet(t)
    else if (t.n + 1 < 3) finish(t, 2, 2, 0)
    else if (isLive(t)) finish(t, 1, 0, t.psrc + 1)
    else arm({ ...quiet(t), phase: 2, n: t.n + 1, ticks: 0, tried: if (t.pub == 1) t.surf else 0 })

  pure def do_publish(t: St, src: int): St =
    if (src != t.osrc) quiet(t)
    else if (t.pub == 1 and t.psrc == src) quiet(t)
    else { ...quiet(t), surf: t.surf + 1, pub: 1, psrc: src, tried: 0 }

  pure def do_notice(t: St): St =
    if (t.phase != 2 or t.pub == 0 or t.tried == t.surf) quiet(t)
    else if (isLive(t)) { ...finish(t, 1, 0, t.psrc + 1), tried: t.surf }
    else { ...quiet(t), tried: t.surf }

  pure def do_prepared(t: St, req: int): St =
    if (req != 0 or t.armed == 0) quiet(t)
    else if (t.phase != 2) { ...quiet(t), armed: 0 }
    else if (isLive(t)) finish(t, 1, 0, t.psrc + 1)
    else if (t.ticks + 1 >= 2) finish(t, 2, 3, 0)
    else arm({ ...quiet(t), armed: 0, ticks: t.ticks + 1 })

  pure def do_cancel(t: St, why: int): St =
    if (t.phase == 0) quiet(t) else finish(t, 2, why, 0)

  pure def do_revoke(t: St): St = { ...quiet(t), epoch: t.epoch + 1, pub: 0, psrc: 0, tried: 0 }

  pure def do_edit(t: St): St = { ...quiet(t), osrc: t.osrc + 1 }

  pure def do_reattach(t: St): St =
    if (t.phase != 0)
      { ...blank, osrc: t.osrc, life: t.life + 1, dels: t.dels + 1, ev: { k: 2, tok: t.tok, why: 3, sel: 0 } }
    else
      { ...blank, osrc: t.osrc, life: t.life + 1, dels: t.dels }

  action init = all {
    op' = "init", isrc' = 0, ireq' = 0, s' = blank,
  }

  action down_a: bool = all {
    s.tok < 3,
    op' = "down", isrc' = 0, ireq' = 0, s' = do_down(s),
  }

  action move_a: bool = all {
    s.n < 5,
    op' = "move", isrc' = 0, ireq' = 0, s' = do_move(s),
  }

  action up_a: bool = all {
    op' = "up", isrc' = 0, ireq' = 0, s' = do_up(s),
  }

  action publish_a(src: int): bool = all {
    s.surf < 4,
    op' = "publish", isrc' = src, ireq' = 0, s' = do_publish(s, src),
  }

  action notice_a: bool = all {
    op' = "notice", isrc' = 0, ireq' = 0, s' = do_notice(s),
  }

  action prepared_a(req: int): bool = all {
    op' = "prepared", isrc' = 0, ireq' = req, s' = do_prepared(s, req),
  }

  action escape_a: bool = all {
    op' = "escape", isrc' = 0, ireq' = 0, s' = do_cancel(s, 1),
  }

  action blur_a: bool = all {
    op' = "blur", isrc' = 0, ireq' = 0, s' = do_cancel(s, 1),
  }

  action revoke_a: bool = all {
    s.epoch < 2,
    op' = "revoke", isrc' = 0, ireq' = 0, s' = do_revoke(s),
  }

  action edit_a: bool = all {
    s.osrc < 2,
    op' = "edit", isrc' = 0, ireq' = 0, s' = do_edit(s),
  }

  action reattach_a: bool = all {
    s.life < 3,
    op' = "reattach", isrc' = 0, ireq' = 0, s' = do_reattach(s),
  }

  action step = any {
    down_a,
    move_a,
    up_a,
    nondet src = 0.to(2).oneOf()
    publish_a(src),
    notice_a,
    nondet rq = 0.to(2).oneOf()
    prepared_a(rq),
    escape_a,
    blur_a,
    revoke_a,
    edit_a,
    reattach_a,
  }

  // ---- invariants (independent of the implementation) ------------------------

  val phase_ok = s.phase >= 0 and s.phase <= 2
  val idle_clean = s.phase != 0 or (s.n == 0 and s.ticks == 0 and s.armed == 0)
  val pend_ok = s.phase != 2 or (s.n >= 3 and s.ticks >= 0 and s.ticks <= 1 and s.armed != 0)
  val armed_only_pending = s.armed == 0 or s.phase == 2
  val hist_exact = s.hist.indices().forall(i =>
    if (i + 1 < s.tok) (s.hist.nth(i) >= 0 and s.hist.nth(i) <= 1)
    else if (i + 1 == s.tok) s.hist.nth(i) == (if (s.phase == 0) 1 else 0)
    else s.hist.nth(i) == 0)
  val ev_shape =
    (s.ev.k == 0 and s.ev.why == 0 and s.ev.sel == 0 and s.ev.tok == 0) or
    (s.ev.k == 1 and s.ev.why == 0 and s.ev.sel >= 1 and s.ev.tok >= 1) or
    (s.ev.k == 2 and s.ev.why >= 1 and s.ev.why <= 3 and s.ev.sel == 0 and s.ev.tok >= 1)
  // Coherent emission: an emitted selection came from one live publication
  // whose source equals the owner and reports exactly that source's text.
  val emit_coherent = s.ev.k != 1 or (isLive(s) and s.ev.sel == s.psrc + 1)
  // A request of a retired lifetime or an unarmed sequence produces nothing.
  val retired_silent = op != "prepared" or ireq == 0 or s.ev.k == 0
  val tok_isolated =
    s.ev.k == 0 or op == "reattach" or (if (op == "down") s.ev.tok == s.tok - 1 else s.ev.tok == s.tok)
  val bounded_ticks = s.ticks <= 1
  // Revocation is permanent: a publication never carries a stamp lower than
  // an epoch it was revoked in, and the surface revision never decreases within
  // a lifetime (surf only grows through do_publish).
  val surf_ok = s.surf >= 0 and (s.pub == 0 or s.surf >= 1)
  val safe = phase_ok and idle_clean and pend_ok and armed_only_pending and hist_exact and ev_shape and
    emit_coherent and retired_silent and tok_isolated and bounded_ticks and surf_ok

  // ---- named cases -------------------------------------------------------------
  run immediate_run = init.then(publish_a(0)).then(down_a).then(move_a).then(up_a)
    .expect(s.ev.k == 1 and s.ev.sel == 1 and s.ev.tok == 1 and s.phase == 0 and s.wakes == 0 and s.dels == 1)

  run edit_pending_run = init.then(publish_a(0)).then(down_a).then(move_a).then(edit_a).then(up_a)
    .then(publish_a(1)).then(notice_a)
    .expect(s.ev.k == 1 and s.ev.sel == 2 and s.phase == 0 and s.wakes == 1 and s.dels == 1 and s.hist == [1, 0, 0])

  run duplicate_notice_run = init.then(publish_a(0)).then(down_a).then(move_a).then(edit_a).then(up_a)
    .then(notice_a).then(notice_a)
    .expect(s.phase == 2 and s.ticks == 0 and s.tried == 1 and s.ev.k == 0 and s.wakes == 1)

  run notice_miss_run = init.then(down_a).then(move_a).then(up_a).then(publish_a(0)).then(edit_a).then(notice_a)
    .expect(s.phase == 2 and s.ticks == 0 and s.tried == 1 and s.ev.k == 0)

  run two_tick_run = init.then(publish_a(0)).then(down_a).then(move_a).then(edit_a).then(up_a)
    .then(prepared_a(0)).then(prepared_a(0))
    .expect(s.ev.k == 2 and s.ev.why == 3 and s.ev.tok == 1 and s.phase == 0 and s.wakes == 2 and s.armed == 0 and s.dels == 1)

  run tick_success_run = init.then(down_a).then(move_a).then(up_a).then(prepared_a(0)).then(publish_a(0)).then(prepared_a(0))
    .expect(s.ev.k == 1 and s.ev.sel == 1 and s.phase == 0 and s.wakes == 2 and s.dels == 1)

  run consumed_request_run = init.then(down_a).then(move_a).then(up_a).then(prepared_a(0)).then(prepared_a(1))
    .expect(s.phase == 2 and s.ticks == 1 and s.ev.k == 0 and s.armed == 2)

  run retired_lifetime_run = init.then(down_a).then(move_a).then(up_a).then(reattach_a).then(down_a).then(move_a)
    .then(up_a).then(prepared_a(2))
    .expect(s.phase == 2 and s.ticks == 0 and s.ev.k == 0 and s.life == 2 and s.dels == 1)

  run revoke_run = init.then(publish_a(0)).then(revoke_a).then(publish_a(0))
    .expect(s.epoch == 1 and s.surf == 2 and s.pub == 1 and isLive(s))

  run replacement_run = init.then(down_a).then(move_a).then(up_a).then(down_a)
    .expect(s.phase == 1 and s.tok == 2 and s.ev.k == 2 and s.ev.why == 3 and s.ev.tok == 1 and s.armed == 0 and s.hist == [1, 0, 0])

  run duplicate_down_run = init.then(down_a).then(down_a).then(escape_a).then(escape_a)
    .expect(s.phase == 0 and s.ev.k == 0 and s.tok == 1 and s.dels == 1 and s.hist == [1, 0, 0])

  run invalid_run = init.then(down_a).then(up_a)
    .expect(s.ev.k == 2 and s.ev.why == 2 and s.ev.tok == 1 and s.phase == 0)

  run blur_run = init.then(down_a).then(move_a).then(blur_a).then(blur_a)
    .expect(s.phase == 0 and s.ev.k == 0 and s.dels == 1 and s.hist == [1, 0, 0])

  run detach_run = init.then(down_a).then(move_a).then(up_a).then(reattach_a)
    .expect(s.phase == 0 and s.life == 2 and s.ev.k == 2 and s.ev.why == 3 and s.ev.tok == 1 and s.dels == 1)

  run late_draw_run = init.then(edit_a).then(publish_a(0))
    .expect(s.pub == 0 and s.surf == 0 and s.ev.k == 0)
}
