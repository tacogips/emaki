// Bounded, implementation-independent model of the lasso controller
// (odin/lasso/controller.odin), written from design.md and not from the Odin
// code. Geometry and sentence expansion are modelled by a fixed fixture: every
// stroke of three or more samples contains the single text target, so a
// complete attempt always selects block 7.
//
// Fixture contents by revision r (frame and snapshot of revision r):
//   r = 1  block 7 "One. Two.", span (0,1)  -> selection text "One."   (sel 1)
//   r = 2  block 7 "Uno. Dos.", span (5,6)  -> selection text " Dos."  (sel 2)
// An attempt is complete exactly when a frame and a snapshot are both present
// (revision 0 means absent), their revisions are equal and the snapshot holds
// block 7 (iblk = 1). Anything else is unavailable and is retried from scratch.
//
// Every post-state records the op and ALL of its inputs (unused ones reset to
// 0). Inputs: ihas (a local sample is available), isr (optional start
// revision, 0 = none), ifr / isn (frame / snapshot revision, 0 = absent),
// iblk (snapshot contains block 7), iold (a delayed event carries the previous
// token instead of the current one).
//
// State s: phase 0 idle, 1 drawing, 2 pending; token (last issued, bounded by
// 3); n (stored samples); ticks (delivered frame ticks while pending); srev
// (start revision provenance); ev (terminal event of THIS step: k 0 none,
// 1 emitted, 2 cancelled; tok; why 0 none, 1 escape, 2 invalid polygon,
// 3 stale layout; sel the emitted content code) and hist (terminal events seen
// per token, index token-1).
module session {
  type Ev = { k: int, tok: int, why: int, sel: int }

  type St = {
    phase: int,
    token: int,
    n: int,
    ticks: int,
    srev: int,
    ev: Ev,
    hist: List[int],
  }

  var op: str
  var ihas: int
  var isr: int
  var ifr: int
  var isn: int
  var iblk: int
  var iold: int
  var s: St

  pure val zero_ev: Ev = { k: 0, tok: 0, why: 0, sel: 0 }
  pure val blank: St = { phase: 0, token: 0, n: 0, ticks: 0, srev: 0, ev: zero_ev, hist: [0, 0, 0] }

  pure def avail(fr: int, sn: int, blk: int): bool = fr > 0 and sn > 0 and fr == sn and blk == 1

  pure def bump(h: List[int], tok: int): List[int] = h.replaceAt(tok - 1, h.nth(tok - 1) + 1)

  pure def quiet(t: St): St = { ...t, ev: zero_ev }

  // Terminal transition: retire the stroke, then report the event.
  pure def finish(t: St, k: int, why: int, sel: int): St = {
    ...t,
    phase: 0, n: 0, ticks: 0, srev: 0,
    ev: { k: k, tok: t.token, why: why, sel: sel },
    hist: bump(t.hist, t.token),
  }

  pure def do_start(t: St, has: int, sr: int): St =
    if (has == 0) quiet(t)
    else if (t.phase == 2)
      { ...t, phase: 1, token: t.token + 1, n: 1, ticks: 0, srev: sr,
        ev: { k: 2, tok: t.token, why: 3, sel: 0 }, hist: bump(t.hist, t.token) }
    else
      { ...t, phase: 1, token: t.token + 1, n: 1, ticks: 0, srev: sr, ev: zero_ev }

  pure def do_move(t: St, has: int): St =
    if (t.phase == 1 and has == 1) { ...quiet(t), n: t.n + 1 } else quiet(t)

  pure def do_release(t: St, has: int, fr: int, sn: int, blk: int): St =
    if (t.phase != 1) quiet(t)
    else if (t.n + has < 3) finish(t, 2, 2, 0)
    else if (avail(fr, sn, blk)) finish(t, 1, 0, fr)
    else { ...quiet(t), phase: 2, n: t.n + has, ticks: 0 }

  pure def do_publish(t: St, old: int, fr: int, sn: int, blk: int): St =
    if (t.phase != 2 or old == 1) quiet(t)
    else if (avail(fr, sn, blk)) finish(t, 1, 0, fr)
    else quiet(t)

  pure def do_tick(t: St, old: int, fr: int, sn: int, blk: int): St =
    if (t.phase != 2 or old == 1) quiet(t)
    else if (avail(fr, sn, blk)) finish(t, 1, 0, fr)
    else if (t.ticks + 1 >= 2) finish(t, 2, 3, 0)
    else { ...quiet(t), ticks: t.ticks + 1 }

  pure def do_escape(t: St): St =
    if (t.phase == 0) quiet(t) else finish(t, 2, 1, 0)

  action init = all {
    op' = "init",
    ihas' = 0, isr' = 0, ifr' = 0, isn' = 0, iblk' = 0, iold' = 0,
    s' = blank,
  }

  action start_with(has: int, sr: int): bool = all {
    has == 1 or sr == 0,
    has == 0 or s.token < 3,
    op' = "start",
    ihas' = has, isr' = sr, ifr' = 0, isn' = 0, iblk' = 0, iold' = 0,
    s' = do_start(s, has, sr),
  }

  action move_with(has: int): bool = all {
    s.n < 5,
    op' = "move",
    ihas' = has, isr' = 0, ifr' = 0, isn' = 0, iblk' = 0, iold' = 0,
    s' = do_move(s, has),
  }

  action release_with(has: int, fr: int, sn: int, blk: int): bool = all {
    op' = "release",
    ihas' = has, isr' = 0, ifr' = fr, isn' = sn, iblk' = blk, iold' = 0,
    s' = do_release(s, has, fr, sn, blk),
  }

  action publish_with(old: int, fr: int, sn: int, blk: int): bool = all {
    old == 0 or s.token >= 1,
    op' = "publish",
    ihas' = 0, isr' = 0, ifr' = fr, isn' = sn, iblk' = blk, iold' = old,
    s' = do_publish(s, old, fr, sn, blk),
  }

  action tick_with(old: int, fr: int, sn: int, blk: int): bool = all {
    old == 0 or s.token >= 1,
    op' = "tick",
    ihas' = 0, isr' = 0, ifr' = fr, isn' = sn, iblk' = blk, iold' = old,
    s' = do_tick(s, old, fr, sn, blk),
  }

  action escape_with: bool = all {
    op' = "escape",
    ihas' = 0, isr' = 0, ifr' = 0, isn' = 0, iblk' = 0, iold' = 0,
    s' = do_escape(s),
  }

  action step = any {
    nondet has = 0.to(1).oneOf()
    nondet sr = 0.to(2).oneOf()
    start_with(has, sr),
    nondet mh = 0.to(1).oneOf()
    move_with(mh),
    nondet rh = 0.to(1).oneOf()
    nondet rf = 0.to(2).oneOf()
    nondet rs = 0.to(2).oneOf()
    nondet rb = 0.to(1).oneOf()
    release_with(rh, rf, rs, rb),
    nondet po = 0.to(1).oneOf()
    nondet pf = 0.to(2).oneOf()
    nondet ps = 0.to(2).oneOf()
    nondet pb = 0.to(1).oneOf()
    publish_with(po, pf, ps, pb),
    nondet tko = 0.to(1).oneOf()
    nondet tf = 0.to(2).oneOf()
    nondet ts = 0.to(2).oneOf()
    nondet tb = 0.to(1).oneOf()
    tick_with(tko, tf, ts, tb),
    escape_with,
  }

  // ---- invariants (independent of the implementation) ----------------------

  val phase_ok = s.phase >= 0 and s.phase <= 2
  val idle_clean = s.phase != 0 or (s.n == 0 and s.ticks == 0 and s.srev == 0)
  val draw_ok = s.phase != 1 or (s.n >= 1 and s.ticks == 0)
  // Only a pending stroke keeps a frozen polygon and a tick budget of 0 or 1.
  val pend_ok = s.phase != 2 or (s.n >= 3 and s.ticks >= 0 and s.ticks <= 1)
  // Terminal-event uniqueness per token: an earlier stroke ended at most
  // once (a Drawing stroke replaced by a new start ends silently), the current
  // stroke has ended exactly when the controller is idle and later tokens
  // have never ended.
  val hist_exact = s.hist.indices().forall(i =>
    if (i + 1 < s.token) (s.hist.nth(i) >= 0 and s.hist.nth(i) <= 1)
    else if (i + 1 == s.token) s.hist.nth(i) == (if (s.phase == 0) 1 else 0)
    else s.hist.nth(i) == 0)
  val ev_shape =
    (s.ev.k == 0 and s.ev.why == 0 and s.ev.sel == 0 and s.ev.tok == 0) or
    (s.ev.k == 1 and s.ev.why == 0 and s.ev.sel >= 1 and s.ev.tok >= 1) or
    (s.ev.k == 2 and s.ev.why >= 1 and s.ev.why <= 3 and s.ev.sel == 0 and s.ev.tok >= 1)
  // Revision coherence: an emission used one frame and one snapshot of the
  // same revision, which holds the block, and reports that revision's content.
  val emit_coherent = s.ev.k != 1 or (ifr > 0 and ifr == isn and iblk == 1 and s.ev.sel == ifr)
  // Token isolation: the event belongs to the stroke the call retired (the
  // previous token when a start replaced a pending stroke), and a delayed
  // event for an obsolete token produces nothing.
  val tok_isolated = s.ev.k == 0 or (if (op == "start") s.ev.tok == s.token - 1 else s.ev.tok == s.token)
  val old_silent = iold == 0 or s.ev.k == 0
  val only_pending_cancels_on_start = op != "start" or s.ev.k == 0 or s.ev.why == 3
  val safe = phase_ok and idle_clean and draw_ok and pend_ok and hist_exact and ev_shape and
    emit_coherent and tok_isolated and old_silent and only_pending_cancels_on_start

  // ---- named cases ------------------------------------------------------------
  run immediate_run = init.then(start_with(1, 0)).then(move_with(1)).then(release_with(1, 1, 1, 1))
    .expect(s.ev.k == 1 and s.ev.sel == 1 and s.ev.tok == 1 and s.phase == 0 and s.n == 0 and s.hist == [1, 0, 0])

  run publish_retry_run = init.then(start_with(1, 1)).then(move_with(1)).then(release_with(1, 0, 0, 0))
    .then(publish_with(0, 0, 0, 0)).then(publish_with(0, 1, 1, 0)).then(publish_with(0, 1, 1, 1))
    .expect(s.ev.k == 1 and s.ev.sel == 1 and s.phase == 0 and s.hist == [1, 0, 0])

  run missing_block_run = init.then(start_with(1, 0)).then(move_with(1)).then(release_with(1, 1, 1, 0))
    .then(tick_with(0, 1, 1, 0)).then(tick_with(0, 2, 2, 1))
    .expect(s.ev.k == 1 and s.ev.sel == 2 and s.ev.tok == 1 and s.phase == 0)

  run mismatch_run = init.then(start_with(1, 0)).then(move_with(1)).then(release_with(1, 1, 2, 1))
    .then(publish_with(0, 2, 1, 1)).then(publish_with(0, 1, 0, 1)).then(publish_with(0, 2, 2, 1))
    .expect(s.ev.k == 1 and s.ev.sel == 2 and s.phase == 0)

  run last_tick_run = init.then(start_with(1, 0)).then(move_with(1)).then(release_with(1, 0, 0, 0))
    .then(tick_with(0, 0, 0, 0)).then(tick_with(0, 1, 1, 1))
    .expect(s.ev.k == 1 and s.ev.sel == 1 and s.phase == 0)

  run deadline_run = init.then(start_with(1, 0)).then(move_with(1)).then(release_with(1, 0, 0, 0))
    .then(tick_with(0, 0, 0, 0)).then(publish_with(0, 0, 0, 0))
    .then(tick_with(0, 1, 2, 1))
    .expect(s.ev.k == 2 and s.ev.why == 3 and s.ev.tok == 1 and s.phase == 0 and s.hist == [1, 0, 0])

  run escape_run = init.then(start_with(1, 0)).then(escape_with).then(start_with(1, 0)).then(move_with(1))
    .then(release_with(1, 0, 0, 0)).then(escape_with)
    .expect(s.ev.k == 2 and s.ev.why == 1 and s.ev.tok == 2 and s.phase == 0 and s.hist == [1, 1, 0])

  run replacement_run = init.then(start_with(1, 0)).then(start_with(1, 1)).then(move_with(1))
    .then(release_with(1, 0, 0, 0)).then(start_with(1, 0)).then(move_with(1))
    .then(release_with(1, 0, 0, 0)).then(tick_with(1, 1, 1, 1))
    .expect(s.phase == 2 and s.token == 3 and s.ticks == 0 and s.ev.k == 0 and s.hist == [0, 1, 0])

  run invalid_run = init.then(start_with(1, 0)).then(move_with(1)).then(release_with(0, 1, 1, 1))
    .expect(s.ev.k == 2 and s.ev.why == 2 and s.ev.tok == 1 and s.phase == 0 and s.hist == [1, 0, 0])

  run duplicate_run = init.then(start_with(1, 0)).then(move_with(1)).then(release_with(1, 1, 1, 1))
    .then(publish_with(0, 1, 1, 1)).then(tick_with(0, 1, 1, 1)).then(release_with(1, 1, 1, 1)).then(escape_with)
    .expect(s.ev.k == 0 and s.phase == 0 and s.token == 1 and s.hist == [1, 0, 0])
}
