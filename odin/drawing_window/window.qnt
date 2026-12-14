// Bounded, implementation-independent model of the drawing window host's lifecycle and
// publication state (odin/drawing_window/lifecycle.odin, host.odin, draw.odin). It is the
// Quint side of Window.lean: the same vocabulary, the same two slots, the same obligations.
//
// Vocabulary: phase 0 Destroyed, 1 Live, 2 Stopping, 3 Drained. Slot state ss 0 Free,
// 1 Reserved, 2 Encoded, 3 Submitted. `gen` is the session generation, `dsc` the descriptor
// revision, `demand` the damage serial, `ack` the highest acknowledged serial, (pgen, pdsc) the
// stamp of the last successful prepare, `lim` the ceiling of every checked counter (a large
// number in production, 6 in the overflow scenarios).
//
// Content model. The first canvas holds `w` shapes and a camera `cam` (0 or 1: the zoom of the
// toolbar toggled once). A committed stroke adds one shape, pushes the old count on `undo` and
// clears `redo`; undo and redo move counts between the stacks. `bw` and `bcam` are the content
// at the saved baseline and `clean` is exactly `w == bw and cam == bcam` for an editable
// session. A read-only session may move its camera (navigation) but never its shapes, and is
// always clean. `vl` says the last resize had a drawable layout; the pointer is ignored without
// one.
//
// Each hook-level action is one call of the production hook. The host publishes one
// descriptor revision per controller or UI event, so a stroke (Down, Drag, Up), a toolbar click
// (press, release, activation) and a cancelled stroke are three revisions each, a key undo or
// redo is one. Those counts are the contract between this model and host.odin; the replay
// asserts them against the real hooks.
//
// Inputs by op (unused ones are reset to 0/false in the post-state, so a trace row names the
// whole call):
//   init (a: 0 production limit, 1 limit 6; b: editable)
//   stroke (a: 0 commit, 1 cancelled)   zoom   tool   undo   redo   busy
//   resize (b: valid)                  begin (a: seq 1..3, b: valid)
//   prepare (b: ok)                    cancel (a: slot, b: fail the host instead of retrying)
//   encode (a: slot, b: nonnil submission)       reconcile (a: committed sequence count)
//   complete (a: slot, c: incarnation, b: success)
//   close (b: explicit discard)   tick   fail   drain   timeout   teardown   save_busy
//   save (a: 0 verified, 1 conflict, 2 failed before rename, 3 uncertain)
// `ok` is the result of the production procedure: whether the action took effect.
// `pg` and `pa` are ghosts: the generation and the edit authority before the step.
module window {
  type Slot = { ss: int, inc: int, seq: int, ser: int, sub: bool }

  type S = {
    phase: int,
    gen: int,
    dsc: int,
    editable: bool,
    demand: int,
    ack: int,
    hasPrep: bool,
    pgen: int,
    pdsc: int,
    slots: List[Slot],
    nextInc: int,
    created: int,
    released: int,
    deferred: bool,
    req: bool,
    susp: bool,
    wakes: int,
    failed: bool,
    pinned: bool,
    violation: bool,
    clean: bool,
    baseline: int,
    saveOff: bool,
    saving: bool,
    lim: int,
    vl: bool,
    w: int,
    bw: int,
    cam: int,
    bcam: int,
    undo: List[int],
    redo: List[int],
    discard: bool,
    vetoes: int,
    pg: int,
    pa: bool,
  }

  type R = { s: S, ok: bool }

  var op: str
  var a: int
  var c: int
  var b: bool
  var st: S
  var ok: bool

  pure val EMPTY: Slot = { ss: 0, inc: 0, seq: 0, ser: 0, sub: false }
  pure val BIG: int = 1000000
  pure val SMALL: int = 6

  pure def opened(e: bool, l: int): S = {
    phase: 1,
    gen: 1,
    dsc: 1,
    editable: e,
    demand: 1,
    ack: 0,
    hasPrep: false,
    pgen: 0,
    pdsc: 0,
    slots: [EMPTY, EMPTY],
    nextInc: 1,
    created: 0,
    released: 0,
    deferred: false,
    req: true,
    susp: false,
    wakes: 0,
    failed: false,
    pinned: false,
    violation: false,
    clean: true,
    baseline: 1,
    saveOff: false,
    saving: false,
    lim: if (l == 0) BIG else SMALL,
    vl: true,
    w: 0,
    bw: 0,
    cam: 0,
    bcam: 0,
    undo: [],
    redo: [],
    discard: false,
    vetoes: 0,
    pg: 1,
    pa: e,
  }

  // ----- helpers mirroring lifecycle.odin -----

  pure def live(s: S): bool = s.phase == 1 and not(s.failed)
  pure def mayEdit(s: S): bool = live(s) and s.editable
  pure def slotAt(s: S, i: int): Slot = s.slots.nth(i)
  pure def occupied(s: S): int = s.slots.foldl(0, (n, x) => if (x.ss != 0) n + 1 else n)
  pure def outstanding(s: S): int =
    s.slots.foldl(0, (n, x) => if ((x.ss == 2 or x.ss == 3) and x.sub) n + 1 else n)
  pure def freeSlot(s: S): int =
    if (s.slots.nth(0).ss == 0) 0 else if (s.slots.nth(1).ss == 0) 1 else -1
  pure def asInt(x: bool): int = if (x) 1 else 0
  pure def reject(s: S): R = { s: s, ok: false }
  pure def sameAsBaseline(s: S): bool = s.w == s.bw and s.cam == s.bcam

  pure def closeS(s: S): S =
    if (s.phase != 1) s else { ...s, phase: 2, req: false, deferred: false, susp: false }
  pure def failS(s: S): S = closeS({ ...s, failed: true })

  // lc_changed. `cleanNow` is the fresh comparison with the baseline; it is stored for an
  // editable session when the generation changed or `cset` says the comparison is fresh.
  // Counter exhaustion fails the host before anything is published.
  pure def changeS(s: S, genNow: int, dscBump: bool, cleanNow: bool, cset: bool): R = {
    if (s.phase != 1) reject(s)
    else if (genNow == s.gen and not(dscBump)) reject(s)
    else if (genNow != s.gen and s.gen >= s.lim) { s: failS(s), ok: false }
    else if (dscBump and s.dsc >= s.lim) { s: failS(s), ok: false }
    else if (s.demand >= s.lim) { s: failS(s), ok: false }
    else {
      val want = not(s.failed) and not(s.deferred) and not(s.susp)
      val s1 = {
        ...s,
        gen: genNow,
        clean: if ((genNow != s.gen or cset) and s.editable) cleanNow else s.clean,
        dsc: if (dscBump) s.dsc + 1 else s.dsc,
        demand: s.demand + 1,
        req: if (want) true else s.req,
      }
      { s: s1, ok: want }
    }
  }

  // A UI revision with no content change (a press highlight, a status line, a tool).
  pure def bumpS(s: S): R = changeS(s, s.gen, true, s.clean, false)

  // Chains a step after r: the second call sees r's state, `ok` is true when either took effect.
  pure def thenR(r: R, n: R): R = { s: n.s, ok: r.ok or n.ok }

  // ----- content actions -----

  // A stroke needs an editable live window with a drawable layout: pointer Down and Drag are
  // one revision each; Up commits (generation + 1) or the stroke is cancelled (one revision).
  // After a failure in between the controller is never reached again.
  pure def strokeR(s: S, k: int): R = {
    if (not(mayEdit(s)) or not(s.vl)) reject(s)
    else {
      val r1 = bumpS(s)
      val r2 = thenR(r1, bumpS(r1.s))
      if (r2.s.phase != 1) r2
      else if (k == 1) thenR(r2, bumpS(r2.s))
      else {
        val nw = r2.s.w + 1
        val s1 = { ...r2.s, undo: r2.s.undo.append(r2.s.w), redo: [], w: nw }
        thenR(r2, changeS(s1, s.gen + 1, true, nw == s1.bw and s1.cam == s1.bcam, true))
      }
    }
  }

  // A zoom click: press, release and activation. The camera is persistent, so an editable
  // session recomputes its dirty state on the activation. Navigation is allowed read-only.
  pure def zoomR(s: S): R = {
    if (not(live(s)) or not(s.vl)) reject(s)
    else {
      val r1 = bumpS(s)
      val r2 = thenR(r1, bumpS(r1.s))
      if (r2.s.phase != 1) r2
      else {
        val nc = 1 - r2.s.cam
        val s1 = { ...r2.s, cam: nc }
        thenR(r2, changeS(s1, s.gen, true, s1.w == s1.bw and nc == s1.bcam, true))
      }
    }
  }

  // A tool click: three revisions, nothing persistent (read-only shows a status line instead).
  pure def toolR(s: S): R = {
    if (not(live(s)) or not(s.vl)) reject(s)
    else {
      val r1 = bumpS(s)
      val r2 = thenR(r1, bumpS(r1.s))
      thenR(r2, bumpS(r2.s))
    }
  }

  // Cmd-Z. Editable: the controller's undo is one generation. Read-only: a status line.
  pure def undoR(s: S): R = {
    val n = s.undo.length()
    if (not(live(s))) reject(s)
    else if (not(s.editable)) bumpS(s)
    else if (n == 0) bumpS(s) // empty toolbar history still requests redraw
    else {
      val prev = s.undo.nth(n - 1)
      val s1 = { ...s, undo: s.undo.slice(0, n - 1), redo: s.redo.append(s.w), w: prev }
      changeS(s1, s.gen + 1, true, prev == s1.bw and s1.cam == s1.bcam, true)
    }
  }

  pure def redoR(s: S): R = {
    val n = s.redo.length()
    if (not(live(s))) reject(s)
    else if (not(s.editable)) bumpS(s)
    else if (n == 0) bumpS(s) // empty toolbar history still requests redraw
    else {
      val nxt = s.redo.nth(n - 1)
      val s1 = { ...s, redo: s.redo.slice(0, n - 1), undo: s.undo.append(s.w), w: nxt }
      changeS(s1, s.gen + 1, true, nxt == s1.bw and s1.cam == s1.bcam, true)
    }
  }

  // lc_resize. The layout changes first, then both counters are checked before publishing.
  pure def resizeR(s: S, valid: bool): R = {
    if (s.phase != 1 or s.failed) reject(s)
    else if (s.dsc >= s.lim or s.demand >= s.lim) { s: failS({ ...s, vl: valid }), ok: false }
    else {
      val s1 = { ...s, vl: valid, dsc: s.dsc + 1, demand: s.demand + 1, susp: not(valid) }
      if (not(valid)) { s: { ...s1, req: false }, ok: false }
      else { s: { ...s1, req: if (s.deferred) s.req else true }, ok: not(s.deferred) }
    }
  }

  // ----- draw -----

  pure def beginR(s: S, seq: int, valid: bool): R = {
    if (s.phase != 1 or s.failed) reject(s)
    else {
      val s0 = { ...s, req: false }
      if (not(valid)) { s: { ...s0, susp: true }, ok: false }
      else {
        val s1 = { ...s0, susp: false }
        val i = freeSlot(s1)
        if (i < 0) { s: { ...s1, deferred: true }, ok: false }
        else if (s1.nextInc >= s1.lim) { s: failS(s1), ok: false }
        else {
          val slot = { ss: 1, inc: s1.nextInc, seq: seq, ser: s1.demand, sub: false }
          { s: { ...s1, slots: s1.slots.replaceAt(i, slot), nextInc: s1.nextInc + 1 }, ok: true }
        }
      }
    }
  }

  // lc_busy_draw: a draw callback found the host busy. The request is consumed, nothing is
  // reserved and the damage is retained for one wake.
  pure def busyR(s: S): R = {
    if (s.phase != 1 or s.failed) reject(s)
    else { s: { ...s, req: false, deferred: true }, ok: true }
  }

  pure def prepareR(s: S, good: bool): R =
    { s: if (good) { ...s, hasPrep: true, pgen: s.gen, pdsc: s.dsc } else s, ok: true }

  pure def cancelR(s: S, i: int, failIt: bool): R = {
    if (slotAt(s, i).ss != 1) reject(s)
    else {
      val s1 = {
        ...s,
        slots: s.slots.replaceAt(i, EMPTY),
        deferred: if (not(failIt) and s.phase == 1) true else s.deferred,
      }
      { s: if (failIt) failS(s1) else s1, ok: true }
    }
  }

  pure def encodeR(s: S, i: int, sub: bool): R = {
    val x = slotAt(s, i)
    if (x.ss != 1 or not(s.hasPrep) or s.pgen != s.gen or s.pdsc != s.dsc) reject(s)
    else {
      {
        s: {
          ...s,
          slots: s.slots.replaceAt(i, { ...x, ss: 2, sub: sub }),
          created: s.created + asInt(sub),
        },
        ok: true,
      }
    }
  }

  pure def recSlot(s: S, i: int, n: int): S = {
    val x = slotAt(s, i)
    if (x.ss != 2) s
    else if (x.seq <= n) { ...s, slots: s.slots.replaceAt(i, { ...x, ss: 3 }) }
    else {
      {
        ...s,
        released: s.released + asInt(x.sub),
        slots: s.slots.replaceAt(i, EMPTY),
        deferred: if (s.phase == 1) true else s.deferred,
      }
    }
  }

  pure def reconcileR(s: S, n: int): R = { s: recSlot(recSlot(s, 0, n), 1, n), ok: true }

  pure def completeR(s: S, i: int, inc: int, good: bool): R = {
    val x = slotAt(s, i)
    if ((x.ss != 2 and x.ss != 3) or x.inc != inc) reject(s)
    else {
      val s1 = {
        ...s,
        released: s.released + asInt(x.sub),
        ack: if (good and x.ser > s.ack) x.ser else s.ack,
        slots: s.slots.replaceAt(i, EMPTY),
      }
      { s: if (good) s1 else failS(s1), ok: true }
    }
  }

  pure def tickR(s: S): R = {
    if (s.phase != 1 or s.failed or not(s.deferred) or freeSlot(s) < 0) reject(s)
    else {
      { s: { ...s, deferred: false, wakes: s.wakes + 1, req: if (s.susp) s.req else true }, ok: not(s.susp) }
    }
  }

  // ----- close, drain, teardown -----

  // lc_request_close: unsaved edits veto a plain request; an explicit discard (or a read-only
  // or clean session) closes. Nothing is ever written by a close.
  pure def closeR(s: S, discard: bool): R = {
    if (s.phase != 1 or s.failed) reject(s)
    else if (s.editable and not(s.clean) and not(discard)) { s: { ...s, vetoes: s.vetoes + 1 }, ok: false }
    else {
      val marks = discard and s.editable and not(s.clean)
      { s: closeS({ ...s, discard: s.discard or marks }), ok: true }
    }
  }
  pure def failR(s: S): R = { s: failS(s), ok: true }

  pure def drainR(s: S): R = {
    if (s.phase == 3) { s: s, ok: true }
    else if (s.phase != 2 or occupied(s) != 0 or s.pinned) reject(s)
    else { s: { ...s, phase: 3 }, ok: true }
  }

  pure def timeoutR(s: S): R =
    if (s.phase == 2 and occupied(s) != 0) { s: { ...s, pinned: true, failed: true }, ok: true }
    else { s: s, ok: true }

  pure def teardownR(s: S): R =
    if (s.phase != 3 or s.pinned or occupied(s) != 0 or outstanding(s) != 0) reject(s)
    else { s: { ...s, phase: 0 }, ok: true }

  // ----- save -----

  pure def saveAuth(s: S): bool = live(s) and s.editable and not(s.saveOff) and not(s.saving)

  // r: 0 verified, 1 conflict, 2 failed before the rename, 3 uncertain.
  pure def saveR(s: S, r: int): R = {
    if (not(saveAuth(s))) reject(s)
    // The baseline counter is checked like every other one: a verified replacement at the
    // ceiling is real (the bytes are valid and the baseline snapshot moves) but the host
    // fails instead of saturating, and the counter keeps its value.
    else if (r == 0 and s.baseline >= s.lim) { s: failS({ ...s, clean: true, bw: s.w, bcam: s.cam }), ok: true }
    else if (r == 0) { s: { ...s, baseline: s.baseline + 1, clean: true, bw: s.w, bcam: s.cam }, ok: true }
    else if (r == 3) { s: { ...s, saveOff: true, clean: sameAsBaseline(s) }, ok: true }
    else { s: { ...s, clean: sameAsBaseline(s) }, ok: true }
  }

  // A nested save is refused with Busy while the first runs; the first then fails before the
  // rename. Nothing observable changes except through the grant.
  pure def saveBusyR(s: S): R =
    if (not(saveAuth(s))) reject(s) else { s: { ...s, clean: sameAsBaseline(s) }, ok: true }

  // ----- actions -----

  action post(o: str, x: int, y: int, z: bool, r: R): bool = all {
    op' = o,
    a' = x,
    c' = y,
    b' = z,
    st' = { ...r.s, pg: st.gen, pa: mayEdit(st) },
    ok' = r.ok,
  }

  action initWith(e: bool, l: int): bool = all {
    op' = "init",
    a' = l,
    c' = 0,
    b' = e,
    st' = opened(e, l),
    ok' = true,
  }

  action init = nondet e = Set(true, false).oneOf()
    nondet l = Set(0, 0, 0, 1).oneOf()
    initWith(e, l)

  action strokeAct(k: int): bool = post("stroke", k, 0, false, strokeR(st, k))
  action zoomAct: bool = post("zoom", 0, 0, false, zoomR(st))
  action toolAct: bool = post("tool", 0, 0, false, toolR(st))
  action undoAct: bool = post("undo", 0, 0, false, undoR(st))
  action redoAct: bool = post("redo", 0, 0, false, redoR(st))
  action resizeAct(valid: bool): bool = post("resize", 0, 0, valid, resizeR(st, valid))
  action beginAct(seq: int, valid: bool): bool = post("begin", seq, 0, valid, beginR(st, seq, valid))
  action busyAct: bool = post("busy", 0, 0, false, busyR(st))
  action prepareAct(good: bool): bool = post("prepare", 0, 0, good, prepareR(st, good))
  action cancelAct(i: int, failIt: bool): bool = post("cancel", i, 0, failIt, cancelR(st, i, failIt))
  action encodeAct(i: int, sub: bool): bool = post("encode", i, 0, sub, encodeR(st, i, sub))
  action reconcileAct(n: int): bool = post("reconcile", n, 0, false, reconcileR(st, n))
  action completeAct(i: int, inc: int, good: bool): bool =
    post("complete", i, inc, good, completeR(st, i, inc, good))
  action tickAct: bool = post("tick", 0, 0, false, tickR(st))
  action closeAct(discard: bool): bool = post("close", 0, 0, discard, closeR(st, discard))
  action failAct: bool = post("fail", 0, 0, false, failR(st))
  action drainAct: bool = post("drain", 0, 0, false, drainR(st))
  action timeoutAct: bool = post("timeout", 0, 0, false, timeoutR(st))
  action teardownAct: bool = post("teardown", 0, 0, false, teardownR(st))
  action saveAct(r: int): bool = post("save", r, 0, false, saveR(st, r))
  action saveBusyAct: bool = post("save_busy", 0, 0, false, saveBusyR(st))

  action stroke_n = nondet k = Set(0, 0, 0, 1).oneOf()
    strokeAct(k)
  action resize_ok = resizeAct(true)
  action resize_zero = resizeAct(false)
  action begin_ok = nondet q = 1.to(3).oneOf()
    beginAct(q, true)
  // Zero extent: rare, it suspends drawing until a valid resize.
  action begin_zero = nondet q = 1.to(3).oneOf()
    beginAct(q, false)
  action prepare_ok = prepareAct(true)
  action prepare_bad = prepareAct(false)
  // Sets collapse duplicates, so weights come from separate actions listed in `step`.
  action cancel_retry = nondet i = 0.to(1).oneOf()
    cancelAct(i, false)
  action cancel_fail = nondet i = 0.to(1).oneOf()
    cancelAct(i, true)
  action encode_n = nondet i = 0.to(1).oneOf()
    nondet s = Set(true, false).oneOf()
    encodeAct(i, s)
  action reconcile_n = nondet n = 0.to(3).oneOf()
    reconcileAct(n)
  // A report for the incarnation of the slot (or a free slot, whose incarnation is 0).
  action complete_ok = nondet i = 0.to(1).oneOf()
    completeAct(i, slotAt(st, i).inc, true)
  // A failed GPU frame is sticky and closes the window: rare on purpose.
  action complete_err = nondet i = 0.to(1).oneOf()
    completeAct(i, slotAt(st, i).inc, false)
  // A report for another incarnation: always ignored.
  action stale_n = nondet i = 0.to(1).oneOf()
    nondet d = Set(1, 2, 5).oneOf()
    nondet g = Set(true, false).oneOf()
    completeAct(i, slotAt(st, i).inc + d, g)
  action save_n = nondet r = 0.to(3).oneOf()
    saveAct(r)
  action close_plain = closeAct(false)
  action close_discard = closeAct(true)

  action step = {
    if (st.phase == 0) init
    // Repeated entries are weights (a Set would collapse them). Productive actions dominate
    // so a trace stays live long enough to publish several frames, wake from retained damage
    // and cycle undo and redo; close, fail, error completions and zero extents stay rare.
    else any {
      stroke_n, stroke_n, stroke_n,
      zoomAct, zoomAct,
      toolAct,
      undoAct, undoAct,
      redoAct, redoAct,
      resize_ok, resize_ok,
      resize_zero,
      busyAct, busyAct,
      begin_ok, begin_ok, begin_ok, begin_ok,
      begin_zero,
      prepare_ok, prepare_ok, prepare_ok,
      prepare_bad,
      cancel_retry, cancel_retry,
      cancel_fail,
      encode_n, encode_n, encode_n, encode_n,
      reconcile_n, reconcile_n, reconcile_n, reconcile_n,
      complete_ok, complete_ok, complete_ok, complete_ok,
      complete_err,
      stale_n,
      tickAct, tickAct, tickAct, tickAct,
      close_plain, close_plain,
      close_discard,
      failAct,
      drainAct, drainAct,
      timeoutAct,
      teardownAct, teardownAct,
      save_n, save_n,
      saveBusyAct,
    }
  }

  // ----- invariants (independent of lifecycle.odin) -----

  pure def slotOk(s: S, x: Slot): bool =
    x.ss == 0 or (and {
      x.ss >= 1,
      x.ss <= 3,
      x.inc >= 1,
      x.inc < s.nextInc,
      x.ser <= s.demand,
      not(x.ss == 1 and x.sub),
    })

  pure def covered(s: S): bool =
    s.req or s.deferred or s.susp or s.slots.foldl(false, (z, x) => z or (x.ss != 0 and x.ser >= s.demand))

  val safe: bool = and {
    not(st.violation),
    st.phase >= 0,
    st.phase <= 3,
    st.created == st.released + outstanding(st),
    st.ack <= st.demand,
    st.demand >= 1,
    st.nextInc >= 1,
    // Checked counters never pass their ceiling.
    st.demand <= st.lim,
    st.dsc <= st.lim,
    st.nextInc <= st.lim,
    st.baseline <= st.lim,
    not(st.hasPrep) or (st.pgen <= st.gen and st.pdsc <= st.dsc),
    slotOk(st, st.slots.nth(0)),
    slotOk(st, st.slots.nth(1)),
    st.slots.nth(0).ss == 0 or st.slots.nth(1).ss == 0 or st.slots.nth(0).inc != st.slots.nth(1).inc,
    // Drained and Destroyed own no slot, and a drained window was never pinned.
    st.phase == 1 or st.phase == 2 or occupied(st) == 0,
    st.phase != 3 or not(st.pinned),
    st.phase != 0 or not(st.pinned),
    not(st.failed) or st.phase != 1,
    st.phase != 1 or st.ack >= st.demand or covered(st),
    // Dirty means the persistent content differs from the baseline (editable sessions); a
    // read-only session is always clean. A counter failure may leave the flag stale.
    st.failed or not(st.editable) or st.clean == sameAsBaseline(st),
    st.editable or st.clean,
    st.baseline >= 1,
    st.slots.length() == 2,
    st.cam == 0 or st.cam == 1,
    st.bcam == 0 or st.bcam == 1,
    // No mutation without authority: the generation moves only when the editor was live and
    // editable, and by at most one (init resets it).
    op == "init" or st.gen == st.pg or (st.pa and st.gen == st.pg + 1),
    // Closing admits nothing: once not live, the generation never advances.
    op == "init" or st.phase == 1 or st.gen == st.pg,
    // A read-only document never leaves its baseline or its shapes.
    st.editable or (st.w == 0 and st.baseline == 1 and st.undo.length() == 0),
    // Saves are disabled only after an uncertain replacement, which needs an editable window.
    not(st.saveOff) or st.editable,
    not(st.saving),
    // A dirty editable window is never closed without an explicit discard (or a failure).
    st.phase == 0 or st.phase == 1 or st.failed or not(st.editable) or st.clean or st.discard,
    st.vetoes >= 0,
  }

  // ----- witnesses: scenarios and the states they must reach -----

  // The first resize before any draw: one revision, one request, then a stable publication.
  run first_resize_run =
    initWith(true, 0).expect(safe)
      .then(resizeAct(true)).expect(safe and ok and st.dsc == 2 and st.demand == 2 and st.req and not(st.susp))
      .then(beginAct(1, true)).expect(safe and ok and st.slots.nth(0).ser == 2 and not(st.req))
      .then(prepareAct(true)).expect(safe)
      .then(encodeAct(0, true)).expect(safe and ok and st.created == 1)
      .then(reconcileAct(1)).expect(safe and st.slots.nth(0).ss == 3)
      .then(completeAct(0, 1, true)).expect(safe and ok and st.ack == 2 and st.ack == st.demand and st.released == 1)

  // A stroke is previewed (Down, Drag) and committed (Up); undo returns to the baseline and a
  // cancelled stroke changes nothing but the picture.
  run preview_commit_run =
    initWith(true, 0).expect(safe)
      .then(strokeAct(0)).expect(safe and ok and st.w == 1 and st.gen == 2 and st.demand == 4 and st.dsc == 4 and not(st.clean) and st.undo.length() == 1)
      .then(undoAct).expect(safe and ok and st.w == 0 and st.gen == 3 and st.clean and st.redo.length() == 1)
      .then(redoAct).expect(safe and ok and st.w == 1 and st.gen == 4 and not(st.clean))
      .then(strokeAct(1)).expect(safe and ok and st.w == 1 and st.gen == 4 and st.demand == 9)

  // Read-only navigation: the camera moves, the shapes and the baseline never do, and
  // editing, saving and a stroke are refused.
  run readonly_pan_run =
    initWith(false, 0).expect(safe)
      .then(zoomAct).expect(safe and ok and st.cam == 1 and st.clean and st.gen == 1 and st.dsc == 4)
      .then(strokeAct(0)).expect(safe and not(ok) and st.w == 0 and st.dsc == 4)
      .then(undoAct).expect(safe and ok and st.w == 0 and st.gen == 1 and st.dsc == 5)
      .then(saveAct(0)).expect(safe and not(ok) and st.baseline == 1)
      .then(zoomAct).expect(safe and ok and st.cam == 0 and st.dsc == 8)

  // A dirty editable window vetoes a plain close; an explicit discard closes without writing.
  // A clean one closes at once.
  run dirty_close_run =
    initWith(true, 0).expect(safe)
      .then(strokeAct(0)).expect(safe and ok and not(st.clean))
      .then(closeAct(false)).expect(safe and not(ok) and st.phase == 1 and st.vetoes == 1)
      .then(closeAct(true)).expect(safe and ok and st.phase == 2 and st.discard)
      .then(drainAct).expect(safe and ok and st.phase == 3)
      .then(teardownAct).expect(safe and ok and st.phase == 0)
      .then(initWith(true, 0)).expect(safe and st.phase == 1)
      .then(closeAct(false)).expect(safe and ok and st.phase == 2 and not(st.discard))

  // Conflict, a failure before the rename and an uncertain replacement never move the
  // baseline; the last one disables further saves.
  run save_conflict_run =
    initWith(true, 0).expect(safe)
      .then(strokeAct(0)).expect(safe and ok and not(st.clean))
      .then(saveAct(1)).expect(safe and ok and not(st.clean) and st.baseline == 1)
      .then(saveAct(2)).expect(safe and ok and not(st.clean) and st.baseline == 1)
      .then(saveAct(3)).expect(safe and ok and st.saveOff and not(st.clean) and st.baseline == 1)
      .then(saveAct(0)).expect(safe and not(ok) and st.baseline == 1)

  // A verified save moves the baseline; the camera is persistent, so a zoom is dirty until it
  // returns, and undo or redo compare against the saved shape count.
  run save_verified_run =
    initWith(true, 0).expect(safe)
      .then(strokeAct(0)).expect(safe and ok and not(st.clean))
      .then(saveAct(0)).expect(safe and ok and st.clean and st.baseline == 2 and st.bw == 1)
      .then(zoomAct).expect(safe and ok and st.cam == 1 and not(st.clean))
      .then(zoomAct).expect(safe and ok and st.cam == 0 and st.clean)
      .then(undoAct).expect(safe and ok and st.w == 0 and not(st.clean))
      .then(redoAct).expect(safe and ok and st.w == 1 and st.clean)

  // Two busy draws retain one damage; exactly one tick wakes it.
  run two_busy_wake_run =
    initWith(true, 0).expect(safe)
      .then(busyAct).expect(safe and ok and st.deferred and not(st.req) and st.demand == 1)
      .then(busyAct).expect(safe and ok and st.deferred and not(st.req))
      .then(tickAct).expect(safe and ok and st.wakes == 1 and st.req and not(st.deferred))
      .then(tickAct).expect(safe and not(ok) and st.wakes == 1)

  // An abandoned encode retires its obligation and retains the damage; a late completion for
  // the abandoned incarnation is ignored; a later error completion is sticky and closes.
  run late_error_abandon_run =
    initWith(true, 0).expect(safe)
      .then(beginAct(1, true)).expect(safe and ok)
      .then(prepareAct(true)).expect(safe)
      .then(encodeAct(0, true)).expect(safe and ok and st.created == 1)
      .then(reconcileAct(0)).expect(safe and st.released == 1 and st.slots.nth(0).ss == 0 and st.deferred)
      .then(completeAct(0, 1, true)).expect(safe and not(ok) and st.ack == 0)
      .then(tickAct).expect(safe and ok and st.wakes == 1)
      .then(beginAct(2, true)).expect(safe and ok and st.slots.nth(0).inc == 2)
      .then(prepareAct(true)).expect(safe)
      .then(encodeAct(0, true)).expect(safe and ok and st.created == 2)
      .then(reconcileAct(2)).expect(safe and st.slots.nth(0).ss == 3)
      .then(completeAct(0, 1, true)).expect(safe and not(ok))
      .then(completeAct(0, 2, false)).expect(safe and ok and st.failed and st.phase == 2 and st.ack == 0 and st.released == 2)
      .then(drainAct).expect(safe and ok and st.phase == 3)
      .then(teardownAct).expect(safe and ok and st.phase == 0)

  // Completions arrive in the reverse order: the older serial never regresses the newer ack.
  run reverse_completion_run =
    initWith(true, 0).expect(safe)
      .then(beginAct(1, true)).expect(safe and ok)
      .then(prepareAct(true)).expect(safe)
      .then(encodeAct(0, true)).expect(safe and ok)
      .then(reconcileAct(1)).expect(safe)
      .then(strokeAct(0)).expect(safe and ok and st.demand == 4)
      .then(beginAct(2, true)).expect(safe and ok and st.slots.nth(1).ser == 4)
      .then(prepareAct(true)).expect(safe)
      .then(encodeAct(1, true)).expect(safe and ok and st.created == 2)
      .then(reconcileAct(2)).expect(safe)
      .then(completeAct(1, 2, true)).expect(safe and ok and st.ack == 4 and st.released == 1)
      .then(completeAct(0, 1, true)).expect(safe and ok and st.ack == 4 and st.released == 2 and st.created == st.released)

  // A slot is reused with a fresh incarnation; a completion for the old one is ignored.
  run stale_reuse_run =
    initWith(true, 0).expect(safe)
      .then(beginAct(1, true)).expect(safe and ok)
      .then(prepareAct(true)).expect(safe)
      .then(encodeAct(0, true)).expect(safe and ok)
      .then(reconcileAct(1)).expect(safe)
      .then(completeAct(0, 1, true)).expect(safe and ok and st.ack == 1)
      .then(beginAct(2, true)).expect(safe and ok and st.slots.nth(0).inc == 2)
      .then(completeAct(0, 1, true)).expect(safe and not(ok) and st.slots.nth(0).ss == 1)
      .then(prepareAct(true)).expect(safe)
      .then(encodeAct(0, true)).expect(safe and ok)
      .then(reconcileAct(2)).expect(safe)
      .then(completeAct(0, 1, true)).expect(safe and not(ok) and st.slots.nth(0).ss == 3)
      .then(completeAct(0, 2, true)).expect(safe and ok and st.slots.nth(0).ss == 0)

  // Checked counters: the limit is reached by resizes, the next one fails the host before it
  // publishes anything, and nothing passes the ceiling.
  run overflow_run =
    initWith(true, 1).expect(safe and st.lim == 6)
      .then(resizeAct(true)).expect(safe and ok and st.dsc == 2)
      .then(resizeAct(true)).expect(safe and ok and st.dsc == 3)
      .then(resizeAct(true)).expect(safe and ok and st.dsc == 4)
      .then(resizeAct(true)).expect(safe and ok and st.dsc == 5)
      .then(resizeAct(true)).expect(safe and ok and st.dsc == 6 and st.demand == 6)
      .then(resizeAct(true)).expect(safe and not(ok) and st.failed and st.phase == 2 and st.dsc == 6 and st.demand == 6)
      .then(drainAct).expect(safe and ok and st.phase == 3)
      .then(teardownAct).expect(safe and ok and st.phase == 0)

  // The baseline counter is checked too: five verified replacements reach the ceiling, the
  // sixth fails the host and the counter never saturates or passes it.
  run baseline_ceiling_run =
    initWith(true, 1).expect(safe and st.lim == 6 and st.baseline == 1)
      .then(saveAct(0)).expect(safe and ok and st.baseline == 2 and st.clean)
      .then(saveAct(0)).expect(safe and ok and st.baseline == 3)
      .then(saveAct(0)).expect(safe and ok and st.baseline == 4)
      .then(saveAct(0)).expect(safe and ok and st.baseline == 5)
      .then(saveAct(0)).expect(safe and ok and st.baseline == 6 and st.phase == 1)
      .then(saveAct(0)).expect(safe and ok and st.baseline == 6 and st.failed and st.phase == 2)
      .then(drainAct).expect(safe and ok and st.phase == 3)
      .then(teardownAct).expect(safe and ok and st.phase == 0)

  // A shortcut or button save of a clean document is a host-level no-op: no save is begun, so
  // the model state (baseline, clean flag, save guard) is exactly what it was.
  run clean_save_is_not_attempted_run =
    initWith(true, 0).expect(safe and st.clean and st.baseline == 1)
      .then(zoomAct).expect(safe and ok and not(st.clean))
      .then(zoomAct).expect(safe and ok and st.clean and st.baseline == 1 and not(st.saving))

  // Close while busy past the bound: the wait expires, the storage stays pinned, and a late
  // completion still retires the obligation without destroying anything.
  run close_timeout_run =
    initWith(true, 0).expect(safe)
      .then(beginAct(1, true)).expect(safe and ok)
      .then(prepareAct(true)).expect(safe)
      .then(encodeAct(0, true)).expect(safe and ok)
      .then(reconcileAct(1)).expect(safe)
      .then(closeAct(false)).expect(safe and ok and st.phase == 2)
      .then(timeoutAct).expect(safe and st.pinned and st.failed)
      .then(drainAct).expect(safe and not(ok) and st.phase == 2)
      .then(completeAct(0, 1, true)).expect(safe and ok and st.created == st.released)
      .then(drainAct).expect(safe and not(ok) and st.phase == 2)
}
