// Bounded, implementation-independent model of the document_view frame
// publication, freshness and lasso delivery protocol. It is written from
// design.md, not from the Odin code.
//
// Fixture: one view bound to an Entries feed with a single entry (id 7,
// "猫"); the committed generation after the initial set_source is 1. Every
// publication carries one media target (id 42 or, for iarg = 1, 43; box
// (0,0,10,10)) and no text rows, so the frame is media only. The three source
// kinds all hold the text "猫": 0 the Entries feed, 1 a Text_Source, 2 a
// Rich_Source with one bold span (one rich mark). The query "猫" (1) has one
// hit in every source, "x" (2) none. iarg is the producer version of refresh,
// the query of search, the source kind of replace and the media selector of
// publish. pa (pending anchor) is model-internal like hw and win: the replay
// observes it only through its consequences (scroll, text, version). The viewport is (0,0,200,200). The lasso
// polygon is the square POLY = (-5,-5) (30,-5) (30,30) (-5,30); any stroke of
// the full four samples encloses media 42, so a complete attempt selects
// exactly [42].
//
// Inputs (all recorded in the post-state; unused ones are 0):
//   itr, iser   text revision and pass serial of the Live published (publish)
//   ipass       1 live absent, 2 pass absent, 3 matching pass, 4 skewed pass
//   igen        0 live carries the current generation, 1 the previous one
//   itok        0 current stroke token, 1 the previous (obsolete) token
//   ilast       release carries a final sample
//   ipr, ips    the Live probe handed to every call and to frame(); ips = 0
//               means "no live sample" and then ipr = 0
//   ipx         index into POLY of the sample the call is given
//
// State s: gen (committed generation), hw (publication high-water identity),
// win (0 closed, 1 open, 2 committed), pair (the available frame), rev (last
// combined revision), phase (0 idle, 1 drawing, 2 pending), token, ticks, npts
// (collected samples); and the observables of THIS step: evk (0 none,
// 1 emitted, 2 cancelled), evtok, evwhy (0 none, 1 escape, 2 invalid polygon,
// 3 stale layout), evmedia (copied media IDs), err (0 none, 1 obsolete,
// 2 unavailable, 3 invalid data), rout (returned revision), pf and prv (frame
// present for the probe, and its revision).
//
// hw, win, pair and npts are model-internal: the Odin API does not expose
// them, so the replay checks them only through their consequences (the next
// publish result, frame presence, delivery).
module document_view {
  type Pair = { has: bool, rev: int, tr: int, ser: int, mid: int }
  type Hw = { has: bool, tr: int, ser: int, gen: int }

  type St = {
    gen: int,
    hw: Hw,
    win: int,
    pair: Pair,
    rev: int,
    phase: int,
    token: int,
    ticks: int,
    npts: int,
    ver: int,
    src: int,
    qid: int,
    hits: int,
    rm: int,
    pa: bool,
    evk: int,
    evtok: int,
    evwhy: int,
    evmedia: List[int],
    err: int,
    rout: int,
    pf: bool,
    prv: int,
  }

  var op: str
  var itr: int
  var iser: int
  var ipass: int
  var igen: int
  var itok: int
  var ilast: int
  var ipr: int
  var ips: int
  var ipx: int
  var iarg: int
  var s: St

  pure val NOPAIR: Pair = { has: false, rev: 0, tr: 0, ser: 0, mid: 0 }
  pure val NOHW: Hw = { has: false, tr: 0, ser: 0, gen: 0 }
  pure val blank: St = {
    gen: 1, hw: NOHW, win: 0, pair: NOPAIR, rev: 0, phase: 0, token: 0, ticks: 0, npts: 0,
    ver: 0, src: 0, qid: 0, hits: 0, rm: 0, pa: false,
    evk: 0, evtok: 0, evwhy: 0, evmedia: [], err: 0, rout: 0, pf: false, prv: 0,
  }

  pure def quiet(t: St): St = { ...t, evk: 0, evtok: 0, evwhy: 0, evmedia: [], err: 0, rout: 0 }

  // The frame is available exactly for the live sample it was published for.
  pure def avail(t: St, pr: int, ps: int): bool =
    t.pair.has and ps > 0 and pr == t.pair.tr and ps == t.pair.ser

  pure def probe(t: St, pr: int, ps: int): St =
    if (avail(t, pr, ps)) { ...t, pf: true, prv: t.pair.rev } else { ...t, pf: false, prv: 0 }

  pure def emit(t: St): St =
    { ...t, phase: 0, ticks: 0, npts: 0, evk: 1, evtok: t.token, evwhy: 0, evmedia: [t.pair.mid] }

  pure def cancel(t: St, why: int): St =
    { ...t, phase: 0, ticks: 0, npts: 0, evk: 2, evtok: t.token, evwhy: why, evmedia: [] }

  // ---- transitions ----------------------------------------------------------

  pure def do_start(t: St): St = {
    val q = quiet(t)
    val old = q.phase == 2
    { ...q, token: q.token + 1, phase: 1, ticks: 0, npts: 1,
      evk: if (old) 2 else 0, evtok: if (old) q.token else 0, evwhy: if (old) 3 else 0 }
  }

  pure def do_move(t: St): St = { ...quiet(t), npts: t.npts + 1 }

  pure def do_release(t: St, lst: int, pr: int, ps: int): St = {
    val q = quiet(t)
    val total = q.npts + lst
    if (total < 3) cancel(q, 2)
    else if (avail(q, pr, ps)) emit(q)
    else { ...q, phase: 2, ticks: 0, npts: total }
  }

  pure def do_retry(t: St, tk: int, pr: int, ps: int): St = {
    val q = quiet(t)
    if (q.phase != 2 or tk == 1) q
    else if (avail(q, pr, ps)) emit(q)
    else q
  }

  pure def do_tick(t: St, tk: int, pr: int, ps: int): St = {
    val q = quiet(t)
    if (q.phase != 2 or tk == 1) q
    else if (avail(q, pr, ps)) emit(q)
    else if (q.ticks + 1 >= 2) cancel(q, 3)
    else { ...q, ticks: q.ticks + 1 }
  }

  pure def do_escape(t: St): St = {
    val q = quiet(t)
    if (q.phase == 0) q else cancel(q, 1)
  }

  // Replacement (set_source of entries 0, plain text 1 or a marked Rich_Source
  // 2) commits a new generation, retires the frame, cancels the active stroke
  // with Escape for its own token and resets the version, query, search marks
  // and pending anchor; rich marks exist exactly for a Rich_Source.
  pure def do_replace(t: St, isrc: int): St = {
    val q = quiet(t)
    val c = if (q.phase == 0) q else cancel(q, 1)
    { ...c, gen: q.gen + 1, pair: NOPAIR, win: 0, ver: 0, src: isrc, qid: 0, hits: 0,
      rm: if (isrc == 2) 1 else 0, pa: false }
  }

  // Feed refresh of the bound Entries feed at producer version v: a lower
  // version is Obsolete (err 1), the same version a no-op, a greater one
  // commits a new generation that keeps the stroke, carries the query and
  // leaves a pending anchor; a non-Entries source is Wrong_Source (err 4).
  pure def do_refresh(t: St, v: int): St = {
    val q = quiet(t)
    if (q.src != 0) { ...q, err: 4 }
    else if (v < q.ver) { ...q, err: 1 }
    else if (v == q.ver) q
    else { ...q, gen: q.gen + 1, pair: NOPAIR, win: 0, ver: v, pa: true }
  }

  // Search with query 0 = "", 1 = "猫" (one hit in every fixture source),
  // 2 = "x" (no hit). The same query is cached; a changed query advances the
  // generation even with zero hits.
  pure def do_search(t: St, iq: int): St = {
    val q = quiet(t)
    if (iq == q.qid) q
    else { ...q, gen: q.gen + 1, pair: NOPAIR, win: 0, qid: iq, hits: if (iq == 1) 1 else 0 }
  }

  // Final measure of unchanged heights at the current generation resolves a
  // pending anchor without advancing the generation or retiring the frame.
  pure def do_measure(t: St): St = { ...quiet(t), pa: false }

  pure def do_invalidate(t: St): St = { ...quiet(t), pair: NOPAIR, win: 0 }

  // pass: 1 live absent, 2 pass absent, 3 match, 4 skew. gst: 1 = live from
  // the previous generation.
  // The part of publish after identity admission: the duplicate key keeps the
  // retry window, a new key retires the pair and opens it.
  pure def admit(q: St, dup: bool, tr: int, ser: int, pass: int, lgen: int, mi: int): St = {
    val base = if (dup) q else { ...q, pair: NOPAIR, hw: { has: true, tr: tr, ser: ser, gen: lgen }, win: 1 }
    if (pass == 2 or q.pa) { ...base, pair: NOPAIR, win: 0, err: 2 }
    else if (pass == 4) { ...base, err: 1 }
    else { ...base, rev: base.rev + 1, pair: { has: true, rev: base.rev + 1, tr: tr, ser: ser, mid: 42 + mi },
           win: 2, rout: base.rev + 1 }
  }

  pure def do_publish(t: St, tr: int, ser: int, pass: int, gst: int, mi: int): St = {
    val q = quiet(t)
    val lgen = q.gen - gst
    val dup = q.hw.has and ser == q.hw.ser
    if (pass == 1) { ...q, pair: NOPAIR, win: 0, err: 2 }
    else if (lgen < q.gen) { ...q, err: 1 }
    else if (q.hw.has and tr < q.hw.tr) { ...q, err: 1 }
    else if (q.hw.has and ser < q.hw.ser) { ...q, err: 1 }
    else if (q.hw.has and tr == q.hw.tr and lgen != q.hw.gen) { ...q, pair: NOPAIR, win: 0, err: 3 }
    else if (dup and (tr != q.hw.tr or lgen != q.hw.gen)) { ...q, pair: NOPAIR, win: 0, err: 3 }
    else if (dup and q.win != 1) { ...q, err: 1 }
    else admit(q, dup, tr, ser, pass, lgen, mi)
  }

  // ---- actions ----------------------------------------------------------------

  pure def probe_ok(pr: int, ps: int): bool =
    (ps == 0 and pr == 0) or (ps >= 1 and ps <= 4 and pr >= 1 and pr <= 3)

  action init: bool = all {
    op' = "init", iarg' = 0, itr' = 0, iser' = 0, ipass' = 0, igen' = 0, itok' = 0, ilast' = 0,
    ipr' = 0, ips' = 0, ipx' = 0, s' = blank,
  }

  action step_b(o: str, tr: int, ser: int, pa: int, gs: int, tk: int, la: int, pr: int, ps: int, px: int, ia: int, n: St): bool = all {
    op' = o, itr' = tr, iser' = ser, ipass' = pa, igen' = gs, itok' = tk, ilast' = la,
    ipr' = pr, ips' = ps, ipx' = px, iarg' = ia, s' = probe(n, pr, ps),
  }

  action step_a(o: str, tr: int, ser: int, pa: int, gs: int, tk: int, la: int, pr: int, ps: int, px: int, n: St): bool =
    step_b(o, tr, ser, pa, gs, tk, la, pr, ps, px, 0, n)

  action start_with(pr: int, ps: int): bool = all {
    s.token < 3,
    probe_ok(pr, ps),
    step_a("start", 0, 0, 0, 0, 0, 0, pr, ps, 0, do_start(s)),
  }

  action move_with(pr: int, ps: int): bool = all {
    s.phase == 1,
    s.npts <= 2,
    probe_ok(pr, ps),
    step_a("move", 0, 0, 0, 0, 0, 0, pr, ps, s.npts, do_move(s)),
  }

  // total 4 (three samples plus the final one) or fewer than three samples.
  action release_with(la: int, pr: int, ps: int): bool = all {
    s.phase == 1,
    la == 0 or la == 1,
    (s.npts + la < 3) or (s.npts + la == 4),
    probe_ok(pr, ps),
    step_a("release", 0, 0, 0, 0, 0, la, pr, ps, if (la == 1) s.npts else 0, do_release(s, la, pr, ps)),
  }

  action retry_with(tk: int, pr: int, ps: int): bool = all {
    tk == 0 or (tk == 1 and s.token >= 2),
    probe_ok(pr, ps),
    step_a("retry", 0, 0, 0, 0, tk, 0, pr, ps, 0, do_retry(s, tk, pr, ps)),
  }

  action tick_with(tk: int, pr: int, ps: int): bool = all {
    tk == 0 or (tk == 1 and s.token >= 2),
    probe_ok(pr, ps),
    step_a("tick", 0, 0, 0, 0, tk, 0, pr, ps, 0, do_tick(s, tk, pr, ps)),
  }

  action escape_with(pr: int, ps: int): bool = all {
    probe_ok(pr, ps),
    step_a("escape", 0, 0, 0, 0, 0, 0, pr, ps, 0, do_escape(s)),
  }

  action replace_with(isrc: int, pr: int, ps: int): bool = all {
    s.gen < 8,
    isrc >= 0, isrc <= 2,
    probe_ok(pr, ps),
    step_b("replace", 0, 0, 0, 0, 0, 0, pr, ps, 0, isrc, do_replace(s, isrc)),
  }

  action refresh_with(v: int, pr: int, ps: int): bool = all {
    s.gen < 8,
    v >= 1, v <= 2,
    probe_ok(pr, ps),
    step_b("refresh", 0, 0, 0, 0, 0, 0, pr, ps, 0, v, do_refresh(s, v)),
  }

  action search_with(iq: int, pr: int, ps: int): bool = all {
    s.gen < 8,
    iq >= 0, iq <= 2,
    probe_ok(pr, ps),
    step_b("search", 0, 0, 0, 0, 0, 0, pr, ps, 0, iq, do_search(s, iq)),
  }

  action measure_with(pr: int, ps: int): bool = all {
    probe_ok(pr, ps),
    step_a("measure", 0, 0, 0, 0, 0, 0, pr, ps, 0, do_measure(s)),
  }

  action invalidate_with(pr: int, ps: int): bool = all {
    probe_ok(pr, ps),
    step_a("invalidate", 0, 0, 0, 0, 0, 0, pr, ps, 0, do_invalidate(s)),
  }

  action probe_with(pr: int, ps: int): bool = all {
    probe_ok(pr, ps),
    step_a("probe", 0, 0, 0, 0, 0, 0, pr, ps, 0, quiet(s)),
  }

  // The probe of a publish is the published live itself.
  // mi selects the media ID of the pass: 0 publishes 42, 1 publishes 43.
  action publish_with(tr: int, ser: int, pa: int, gs: int, mi: int): bool = all {
    tr >= 1, tr <= 3, ser >= 1, ser <= 4, pa >= 1, pa <= 4,
    gs == 0 or (gs == 1 and s.gen >= 2),
    mi == 0 or mi == 1,
    step_b("publish", tr, ser, pa, gs, 0, 0, tr, ser, 0, mi, do_publish(s, tr, ser, pa, gs, mi)),
  }

  action step = any {
    nondet pr = 0.to(3).oneOf()
    nondet ps = 0.to(4).oneOf()
    start_with(pr, ps),
    nondet pr = 0.to(3).oneOf()
    nondet ps = 0.to(4).oneOf()
    move_with(pr, ps),
    nondet la = 0.to(1).oneOf()
    nondet pr = 0.to(3).oneOf()
    nondet ps = 0.to(4).oneOf()
    release_with(la, pr, ps),
    nondet tk = 0.to(1).oneOf()
    nondet pr = 0.to(3).oneOf()
    nondet ps = 0.to(4).oneOf()
    retry_with(tk, pr, ps),
    nondet tk = 0.to(1).oneOf()
    nondet pr = 0.to(3).oneOf()
    nondet ps = 0.to(4).oneOf()
    tick_with(tk, pr, ps),
    nondet pr = 0.to(3).oneOf()
    nondet ps = 0.to(4).oneOf()
    escape_with(pr, ps),
    nondet isrc = 0.to(2).oneOf()
    nondet pr = 0.to(3).oneOf()
    nondet ps = 0.to(4).oneOf()
    replace_with(isrc, pr, ps),
    nondet v = 1.to(2).oneOf()
    nondet pr = 0.to(3).oneOf()
    nondet ps = 0.to(4).oneOf()
    refresh_with(v, pr, ps),
    nondet iq = 0.to(2).oneOf()
    nondet pr = 0.to(3).oneOf()
    nondet ps = 0.to(4).oneOf()
    search_with(iq, pr, ps),
    nondet pr = 0.to(3).oneOf()
    nondet ps = 0.to(4).oneOf()
    measure_with(pr, ps),
    nondet pr = 0.to(3).oneOf()
    nondet ps = 0.to(4).oneOf()
    invalidate_with(pr, ps),
    nondet pr = 0.to(3).oneOf()
    nondet ps = 0.to(4).oneOf()
    probe_with(pr, ps),
    nondet tr = 1.to(3).oneOf()
    nondet ser = 1.to(4).oneOf()
    nondet pa = 1.to(4).oneOf()
    nondet gs = 0.to(1).oneOf()
    nondet mi = 0.to(1).oneOf()
    publish_with(tr, ser, pa, gs, mi),
  }

  // ---- invariants (independent of the implementation) -------------------------

  val phase_ok = s.phase >= 0 and s.phase <= 2
  val idle_clean = s.phase != 0 or (s.npts == 0 and s.ticks == 0)
  val draw_ok = s.phase != 1 or (s.npts >= 1 and s.npts <= 3 and s.ticks == 0)
  val pend_ok = s.phase != 2 or (s.npts >= 3 and s.ticks >= 0 and s.ticks <= 1)
  val token_ok = s.token >= 0 and s.token <= 3
  val ev_shape =
    (s.evk == 0 and s.evwhy == 0 and s.evtok == 0 and s.evmedia == []) or
    (s.evk == 1 and s.evwhy == 0 and s.evtok >= 1 and (s.evmedia == [42] or s.evmedia == [43])) or
    (s.evk == 2 and s.evwhy >= 1 and s.evwhy <= 3 and s.evtok >= 1 and s.evmedia == [])
  // Single terminal delivery: only these calls deliver, and the terminal event
  // belongs to the retired stroke (the previous token when a start replaced a
  // Pending stroke).
  val deliverers = s.evk == 0 or op == "start" or op == "release" or op == "retry" or op == "tick" or
    op == "escape" or op == "replace"
  val tok_isolated = s.evk == 0 or (if (op == "start") s.evtok == s.token - 1 else s.evtok == s.token)
  val terminal_idle = s.evk == 0 or op == "start" or s.phase == 0
  // No stale emission: an emission needs the frame to be available for the very
  // live sample handed to the call.
  val no_stale_emit = s.evk != 1 or (s.pf and s.prv >= 1)
  val old_silent = itok == 0 or s.evk == 0
  val start_only_stale = op != "start" or s.evk == 0 or s.evwhy == 3
  // Frame, window and identity coherence.
  val win_pair = (s.win == 2) == s.pair.has
  val pair_hw = not(s.pair.has) or (s.hw.has and s.hw.tr == s.pair.tr and s.hw.ser == s.pair.ser and s.hw.gen == s.gen)
  val rev_ok = s.pair.rev <= s.rev and s.rout <= s.rev and (s.err == 0 or s.rout == 0) and
    (s.rout == 0 or s.rout == s.rev)
  val err_ok = s.err == 0 or op == "publish" or op == "refresh"
  val frame_ok = s.pf == (s.pair.has and ips > 0 and ipr == s.pair.tr and ips == s.pair.ser) and
    (if (s.pf) s.prv == s.pair.rev else s.prv == 0)
  // Emitted media come from the available pass; feed, query and source state
  // stay coherent (pending anchor only after a committed Entries refresh).
  val emit_media = s.evk != 1 or s.evmedia == [s.pair.mid]
  val feed_ok = s.ver >= 0 and s.ver <= 2 and s.src >= 0 and s.src <= 2 and (s.ver == 0 or s.src == 0) and
    s.qid >= 0 and s.qid <= 2 and s.hits == (if (s.qid == 1) 1 else 0) and
    s.rm == (if (s.src == 2) 1 else 0) and (not(s.pa) or (s.src == 0 and s.ver >= 1))
  val safe = emit_media and feed_ok and phase_ok and idle_clean and draw_ok and pend_ok and token_ok and ev_shape and deliverers and
    tok_isolated and terminal_idle and no_stale_emit and old_silent and start_only_stale and win_pair and
    pair_hw and rev_ok and err_ok and frame_ok

  // ---- named directed cases (observed pre- and postconditions) -----------------
  // Stroke helper: start, three more samples (move, move, release with last).

  // Successful update, then the very same live republished is Obsolete (the
  // identity is committed), and a revision-only newer text republish rotates
  // the frame to a new combined revision.
  run updateTest = init.then(publish_with(1, 1, 3, 0, 0))
    .expect(s.err == 0 and s.rout == 1 and s.pf and s.prv == 1 and s.win == 2)
    .then(publish_with(1, 1, 3, 0, 0))
    .expect(s.err == 1 and s.rout == 0 and s.pf and s.prv == 1)
    .then(publish_with(2, 2, 3, 0, 0))
    .expect(s.err == 0 and s.rout == 2 and s.prv == 2 and not(avail(s, 1, 1)))

  // Same text revision, new serial, same inputs: a stale same-input republish
  // is accepted as a new pass with a new combined revision.
  run sameInputRepublishTest = init.then(publish_with(1, 1, 3, 0, 0)).then(publish_with(1, 2, 3, 0, 0))
    .expect(s.err == 0 and s.rout == 2 and s.pair.ser == 2 and s.hw.ser == 2)

  // Layout-only mismatch: the pass carries a different identity (skew), so it
  // is rejected as Obsolete and no frame is available; the retry of the same
  // key with a matching pass recovers.
  run layoutMismatchTest = init.then(publish_with(1, 1, 3, 0, 0)).then(publish_with(1, 2, 4, 0, 0))
    .expect(s.err == 1 and s.win == 1 and not(s.pair.has) and s.rev == 1 and not(s.pf))
    .then(publish_with(1, 2, 3, 0, 0))
    .expect(s.err == 0 and s.rout == 2 and s.pf and s.win == 2)

  // Publish recovery: a missing pass retires the pair; retrying the same key
  // with a pass publishes exactly one new revision.
  run publishRecoveryTest = init.then(publish_with(1, 1, 2, 0, 0))
    .expect(s.err == 2 and s.win == 0 and not(s.pair.has))
    .then(publish_with(1, 1, 3, 0, 0))
    .expect(s.err == 1 and not(s.pair.has))
    .then(publish_with(1, 2, 3, 0, 0))
    .expect(s.err == 0 and s.rout == 1 and s.pf)

  // Media-only pending release against stale geometry: only the text revision
  // differs between the published live and the probe. Pending, nothing emitted.
  // The stale pass carries media 42; a fresh publication with a new serial
  // carries a NEW media ID 43 and one retry emits exactly [43] once, so the
  // emission provably came from the fresh pass.
  run staleSelectionTest = init.then(publish_with(1, 1, 3, 0, 0))
    .expect(s.pair.mid == 42)
    .then(start_with(1, 1)).then(move_with(1, 1)).then(move_with(1, 1))
    .then(release_with(1, 2, 1))
    .expect(s.phase == 2 and s.evk == 0 and not(s.pf) and s.token == 1)
    .then(publish_with(2, 2, 3, 0, 1))
    .expect(s.phase == 2 and s.evk == 0 and s.pf and s.pair.mid == 43)
    .then(retry_with(0, 2, 2))
    .expect(s.evk == 1 and s.evmedia == [43] and s.evtok == 1 and s.phase == 0)
    .then(retry_with(0, 2, 2))
    .expect(s.evk == 0 and s.phase == 0)

  // Obsolete delivery: while a newer stroke is Pending with a usable frame, a
  // retry for the old token produces nothing.
  run obsoleteRetryTest = init
    .then(start_with(1, 1)).then(move_with(1, 1)).then(move_with(1, 1)).then(release_with(1, 0, 0))
    .then(start_with(0, 0)).then(move_with(0, 0)).then(move_with(0, 0)).then(release_with(1, 0, 0))
    .expect(s.phase == 2 and s.token == 2)
    .then(publish_with(1, 1, 3, 0, 0))
    .then(retry_with(1, 1, 1))
    .expect(s.evk == 0 and s.phase == 2 and s.pf and s.token == 2)
    .then(retry_with(0, 1, 1))
    .expect(s.evk == 1 and s.evtok == 2)

  // Pending release timed out: two ticks without a frame cancel Stale_Layout.
  run timeoutTest = init
    .then(start_with(0, 0)).then(move_with(0, 0)).then(move_with(0, 0)).then(release_with(1, 0, 0))
    .then(tick_with(0, 0, 0))
    .expect(s.evk == 0 and s.ticks == 1 and s.phase == 2)
    .then(tick_with(0, 0, 0))
    .expect(s.evk == 2 and s.evwhy == 3 and s.evtok == 1 and s.phase == 0)
    .then(tick_with(0, 0, 0))
    .expect(s.evk == 0)

  // Escape cancels once; a second escape is silent; a fresh stroke then
  // succeeds with a new token.
  run escapeFreshTest = init.then(publish_with(1, 1, 3, 0, 0))
    .then(start_with(1, 1)).then(escape_with(1, 1))
    .expect(s.evk == 2 and s.evwhy == 1 and s.evtok == 1 and s.phase == 0)
    .then(escape_with(1, 1))
    .expect(s.evk == 0)
    .then(start_with(1, 1)).then(move_with(1, 1)).then(move_with(1, 1)).then(release_with(1, 1, 1))
    .expect(s.evk == 1 and s.evtok == 2 and s.evmedia == [42] and s.phase == 0)

  // Replacement from Drawing and from Pending with stream search hits and a
  // pending anchor: one Escape for the old token, Idle, empty query and
  // search marks, no pending correction (version 0), the frame retired and the
  // old delivery then silent. The Pending branch continues with a marked
  // Rich_Source whose rich marks disappear on the next plain-text replacement.
  // Sources: 0 entries feed, 1 plain text, 2 marked Rich_Source.
  run replaceTest = init.then(publish_with(1, 1, 3, 0, 0))
    .then(search_with(1, 1, 1))
    .then(refresh_with(1, 1, 1))
    .expect(s.hits == 1 and s.qid == 1 and s.ver == 1 and s.pa and s.src == 0 and s.gen == 3 and not(s.pf))
    .then(start_with(1, 1))
    .expect(s.phase == 1 and s.token == 1)
    .then(replace_with(1, 1, 1))
    .expect(s.evk == 2 and s.evwhy == 1 and s.evtok == 1 and s.phase == 0 and s.gen == 4 and not(s.pf) and
      s.src == 1 and s.qid == 0 and s.hits == 0 and s.rm == 0 and s.ver == 0 and not(s.pa))
    .then(tick_with(0, 1, 1))
    .expect(s.evk == 0)
    .then(replace_with(0, 0, 0))
    .then(search_with(1, 0, 0))
    .then(refresh_with(2, 0, 0))
    .expect(s.hits == 1 and s.ver == 2 and s.pa and s.src == 0)
    .then(start_with(0, 0)).then(move_with(0, 0)).then(move_with(0, 0)).then(release_with(1, 0, 0))
    .expect(s.phase == 2 and s.token == 2)
    .then(replace_with(2, 0, 0))
    .expect(s.evk == 2 and s.evwhy == 1 and s.evtok == 2 and s.phase == 0 and s.gen == 8 and
      s.src == 2 and s.rm == 1 and s.qid == 0 and s.hits == 0 and s.ver == 0 and not(s.pa))
    .then(retry_with(0, 0, 0))
    .expect(s.evk == 0)

  // Marked Rich_Source replacement: the rich marks disappear and no stale
  // state of the old source survives.
  run richClearTest = init.then(replace_with(2, 0, 0))
    .expect(s.src == 2 and s.rm == 1 and s.evk == 0)
    .then(search_with(1, 0, 0))
    .expect(s.hits == 1 and s.rm == 1)
    .then(refresh_with(1, 0, 0))
    .expect(s.err == 4 and s.ver == 0 and s.gen == 3)
    .then(replace_with(1, 0, 0))
    .expect(s.src == 1 and s.rm == 0 and s.hits == 0 and s.qid == 0)

  // A refresh with a lower producer version than the committed one is Obsolete
  // and changes nothing: text, version, generation, frame, scroll, stroke. The
  // same version is a no-op; a greater one commits and retires the frame.
  run obsoleteRefreshTest = init.then(refresh_with(2, 0, 0))
    .expect(s.err == 0 and s.ver == 2 and s.gen == 2 and s.pa)
    .then(publish_with(2, 1, 3, 0, 0))
    .expect(s.err == 2 and not(s.pf) and s.pa)
    .then(measure_with(0, 0))
    .expect(s.err == 0 and not(s.pa) and s.gen == 2)
    .then(publish_with(2, 2, 3, 0, 0))
    .expect(s.err == 0 and s.pf)
    .then(start_with(2, 2)).then(move_with(2, 2))
    .expect(s.phase == 1 and s.token == 1 and s.npts == 2 and s.pf and s.gen == 2)
    .then(refresh_with(1, 2, 2))
    .expect(s.err == 1 and s.ver == 2 and s.gen == 2 and s.pf and s.prv == 1 and s.phase == 1 and
      s.token == 1 and s.npts == 2 and s.evk == 0 and not(s.pa))
    .then(refresh_with(2, 2, 2))
    .expect(s.err == 0 and s.ver == 2 and s.gen == 2 and s.pf and s.phase == 1)

  // Search: a changed query advances the generation and retires the frame even
  // with zero hits, the same query is cached, clearing resets the hits.
  run searchTest = init.then(publish_with(1, 1, 3, 0, 0))
    .then(search_with(1, 1, 1))
    .expect(s.hits == 1 and s.gen == 2 and not(s.pf))
    .then(search_with(1, 1, 1))
    .expect(s.hits == 1 and s.gen == 2)
    .then(search_with(2, 0, 0))
    .expect(s.hits == 0 and s.qid == 2 and s.gen == 3)
    .then(search_with(0, 0, 0))
    .expect(s.hits == 0 and s.qid == 0 and s.gen == 4)

  // Layout identity from an older generation is Obsolete; the same text
  // revision with a different generation is Invalid_Data.
  run generationTest = init.then(publish_with(1, 1, 3, 0, 0)).then(replace_with(0, 0, 0))
    .then(publish_with(1, 2, 3, 1, 0))
    .expect(s.err == 1 and not(s.pair.has))
    .then(publish_with(1, 2, 3, 0, 0))
    .expect(s.err == 3 and not(s.pair.has))
    .then(publish_with(2, 3, 3, 0, 0))
    .expect(s.err == 0 and s.pf)

  // Invalid polygon: fewer than three samples cancel immediately.
  run invalidPolygonTest = init.then(start_with(0, 0)).then(release_with(0, 0, 0))
    .expect(s.evk == 2 and s.evwhy == 2 and s.evtok == 1 and s.phase == 0)

  // Invalidate retires the frame and closes the retry window.
  run invalidateTest = init.then(publish_with(1, 1, 3, 0, 0)).then(invalidate_with(1, 1))
    .expect(not(s.pf) and s.win == 0)
    .then(publish_with(1, 1, 3, 0, 0))
    .expect(s.err == 1 and not(s.pf))

  // Read-only probes (matching, stale and absent live) change nothing and emit nothing.
  run probeTest = init.then(publish_with(1, 1, 3, 0, 0))
    .then(probe_with(1, 1))
    .expect(s.pf and s.evk == 0 and s.err == 0)
    .then(probe_with(1, 2))
    .expect(s.evk == 0 and s.err == 0)
    .then(probe_with(0, 0))
    .expect(s.evk == 0 and s.err == 0)
}
