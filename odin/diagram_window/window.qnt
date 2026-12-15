// Bounded, implementation-independent model of the window host's lifecycle and publication
// state (odin/diagram_window/lifecycle.odin, host.odin, draw.odin). It is the Quint side of
// Window.lean: the same vocabulary, the same two slots, the same obligations.
//
// Vocabulary: phase 0 Destroyed, 1 Live, 2 Stopping, 3 Drained. Slot state ss 0 Free,
// 1 Reserved, 2 Encoded, 3 Submitted. `gen` is the session generation, `dsc` the descriptor
// revision (camera, overlay, viewport, scale), `demand` the damage serial, `ack` the highest
// acknowledged serial, (pgen, pdsc) the stamp of the last successful prepare.
//
// Content model. The document is one selected element whose flip state `w` (bit 0 flip-x,
// bit 1 flip-y; 0 at open) stands for its canonical text. `edit k` toggles flip-x (k = 0) or
// flip-y (k = 1) through the real input controller (keys H and V), pushes the old state on
// `undo` and clears `redo`; undo and redo move states between the stacks. Every one of them
// advances the session generation by exactly one and the controller's overlay revision, so
// the descriptor revision advances with it (one demand step per call). `bw` is the state at
// the saved baseline and `clean` is exactly `w == bw`.
//
// Inputs by op (unused ones are reset to 0/false in the post-state, so a trace row names
// the whole call):
//   init (a: unused, b: editable)      edit (a: k, 0..1)       undo, redo, overlay
//   busy (a draw callback found the host busy)
//   resize (b: valid)                  begin (a: seq 1..3 random, 4 post-close probe, b: valid)
//   prepare (b: ok)                    cancel (a: slot, b: fail the host instead of retrying)
//   encode (a: slot, b: nonnil submission)       reconcile (a: committed sequence count)
//   complete (a: slot, c: incarnation, b: success)
//   tick, close, fail, drain, timeout, teardown, save_busy
//   save (a: 0 verified, 1 conflict, 2 failed before rename, 3 uncertain)
// `ok` is the result of the lifecycle procedure: whether the action took effect.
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
    w: int,
    bw: int,
    undo: List[int],
    redo: List[int],
    pg: int,
    pa: bool,
    pphase: int,
    pw: int,
    pundo: List[int],
    predo: List[int],
    pclean: bool,
    pbaseline: int,
  }

  type R = { s: S, ok: bool }

  var op: str
  var a: int
  var c: int
  var b: bool
  var st: S
  var ok: bool

  pure val EMPTY: Slot = { ss: 0, inc: 0, seq: 0, ser: 0, sub: false }
  pure val W0: int = 0

  pure def opened(e: bool): S = {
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
    w: W0,
    bw: W0,
    undo: [],
    redo: [],
    pg: 1,
    pa: e,
    pphase: 1,
    pw: W0,
    pundo: [],
    predo: [],
    pclean: true,
    pbaseline: 1,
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

  pure def closeS(s: S): S =
    if (s.phase != 1) s else { ...s, phase: 2, req: false, deferred: false, susp: false }
  pure def failS(s: S): S = closeS({ ...s, failed: true })

  // lc_changed: the caller already compared before and after. Returns the new state and
  // whether request_display must be called.
  pure def changeS(s: S, genNow: int, dscBump: bool, cleanNow: bool): R = {
    if (s.phase != 1) reject(s)
    else if (genNow == s.gen and not(dscBump)) reject(s)
    else {
      val want = not(s.failed) and not(s.deferred) and not(s.susp)
      val s1 = {
        ...s,
        gen: genNow,
        clean: if (genNow != s.gen) cleanNow else s.clean,
        dsc: if (dscBump) s.dsc + 1 else s.dsc,
        demand: s.demand + 1,
        req: if (want) true else s.req,
      }
      { s: s1, ok: want }
    }
  }

  // ----- content actions: authority first, then the session, then lc_changed -----

  // Toggles flip-x (k = 0) or flip-y (k = 1) of the two-bit flip state.
  pure def flipBit(w: int, k: int): int =
    if (k == 0) (if (w % 2 == 1) w - 1 else w + 1)
    else (if ((w / 2) % 2 == 1) w - 2 else w + 2)

  pure def editR(s: S, k: int): R = {
    if (not(mayEdit(s))) reject(s)
    else {
      val nw = flipBit(s.w, k)
      val s1 = { ...s, undo: s.undo.append(s.w), redo: [], w: nw }
      { s: changeS(s1, s.gen + 1, true, nw == s.bw).s, ok: true }
    }
  }

  pure def undoR(s: S): R = {
    val n = s.undo.length()
    if (not(mayEdit(s)) or n == 0) reject(s)
    else {
      val prev = s.undo.nth(n - 1)
      val s1 = { ...s, undo: s.undo.slice(0, n - 1), redo: s.redo.append(s.w), w: prev }
      { s: changeS(s1, s.gen + 1, true, prev == s.bw).s, ok: true }
    }
  }

  pure def redoR(s: S): R = {
    val n = s.redo.length()
    if (not(mayEdit(s)) or n == 0) reject(s)
    else {
      val nxt = s.redo.nth(n - 1)
      val s1 = { ...s, redo: s.redo.slice(0, n - 1), undo: s.undo.append(s.w), w: nxt }
      { s: changeS(s1, s.gen + 1, true, nxt == s.bw).s, ok: true }
    }
  }

  pure def overlayR(s: S): R = changeS(s, s.gen, true, s.clean)

  // lc_catalog_reloaded after a validated library reload (odin/diagram_window/watch.odin). Not an
  // edit: a live window, editable or read-only, advances the generation, the descriptor and the
  // damage serial by exactly one. Document content, undo/redo stacks, baseline, clean projection
  // and save state are untouched. A request is raised unless drawing is suspended or retained
  // damage already waits for its wake. A window that is not live rejects and changes nothing.
  pure def reloadR(s: S): R = {
    if (not(live(s))) reject(s)
    else {
      val raise = not(s.deferred) and not(s.susp)
      {
        s: {
          ...s,
          gen: s.gen + 1,
          dsc: s.dsc + 1,
          demand: s.demand + 1,
          req: if (raise) true else s.req,
        },
        ok: true,
      }
    }
  }

  pure def resizeR(s: S, valid: bool): R = {
    if (s.phase != 1 or s.failed) reject(s)
    else {
      val s1 = { ...s, dsc: s.dsc + 1, demand: s.demand + 1, susp: not(valid) }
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

  pure def closeR(s: S): R = { s: closeS(s), ok: true }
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
    else if (r == 0) { s: { ...s, baseline: s.baseline + 1, clean: true, bw: s.w }, ok: true }
    else if (r == 3) { s: { ...s, saveOff: true, clean: s.w == s.bw }, ok: true }
    else { s: { ...s, clean: s.w == s.bw }, ok: true }
  }

  // A nested save is refused with Busy while the first runs; the first then fails before the
  // rename. Nothing observable changes except through the grant.
  pure def saveBusyR(s: S): R =
    if (not(saveAuth(s))) reject(s) else { s: { ...s, clean: s.w == s.bw }, ok: true }

  // ----- actions -----

  action post(o: str, x: int, y: int, z: bool, r: R): bool = all {
    op' = o,
    a' = x,
    c' = y,
    b' = z,
    st' = {
      ...r.s,
      pg: st.gen,
      pa: mayEdit(st),
      pphase: st.phase,
      pw: st.w,
      pundo: st.undo,
      predo: st.redo,
      pclean: st.clean,
      pbaseline: st.baseline,
    },
    ok' = r.ok,
  }

  action initWith(e: bool): bool = all {
    op' = "init",
    a' = 0,
    c' = 0,
    b' = e,
    st' = opened(e),
    ok' = true,
  }

  action init = nondet e = Set(true, false).oneOf()
    initWith(e)

  action editAct(k: int): bool = post("edit", k, 0, false, editR(st, k))
  action undoAct: bool = post("undo", 0, 0, false, undoR(st))
  action redoAct: bool = post("redo", 0, 0, false, redoR(st))
  action overlayAct: bool = post("overlay", 0, 0, false, overlayR(st))
  action reloadAct: bool = post("reload", 0, 0, false, reloadR(st))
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
  action closeAct: bool = post("close", 0, 0, false, closeR(st))
  action failAct: bool = post("fail", 0, 0, false, failR(st))
  action drainAct: bool = post("drain", 0, 0, false, drainR(st))
  action timeoutAct: bool = post("timeout", 0, 0, false, timeoutR(st))
  action teardownAct: bool = post("teardown", 0, 0, false, teardownR(st))
  action saveAct(r: int): bool = post("save", r, 0, false, saveR(st, r))
  action saveBusyAct: bool = post("save_busy", 0, 0, false, saveBusyR(st))

  action edit_n = nondet k = 0.to(1).oneOf()
    editAct(k)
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

  action step = {
    if (st.phase == 0) init
    // Repeated entries are weights (a Set would collapse them). Productive actions dominate
    // so a trace stays live long enough to publish several frames, wake from retained damage
    // and cycle undo and redo; close, fail, error completions and zero extents stay rare.
    else any {
      edit_n, edit_n, edit_n,
      undoAct, undoAct,
      redoAct, redoAct,
      overlayAct, overlayAct,
      reloadAct, reloadAct,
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
      closeAct,
      failAct,
      drainAct, drainAct,
      timeoutAct,
      teardownAct, teardownAct,
      save_n,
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
    st.clean == (st.w == st.bw),
    st.baseline >= 1,
    st.slots.length() == 2,
    // No mutation without authority: the generation moves only when the editor was live and
    // editable, and by at most one (init resets it).
    // A library reload is the one other mover: live (editable or read-only), exactly one.
    op == "init" or st.gen == st.pg or (st.pa and st.gen == st.pg + 1) or (op == "reload" and st.gen == st.pg + 1),
    // A reload is not an edit: it takes effect only from a live prior state and never changes the
    // document, history, clean projection or saved baseline, whether it took effect or not.
    op != "reload" or (
      st.w == st.pw and st.undo == st.pundo and st.redo == st.predo and
      st.clean == st.pclean and st.baseline == st.pbaseline and
      (not(ok) or (st.pphase == 1 and st.gen == st.pg + 1)) and
      (ok or st.gen == st.pg)
    ),
    // Closing admits nothing: once not live, demand and generation never advance.
    op == "init" or st.phase == 1 or st.gen == st.pg,
    // A read-only document never leaves its baseline or its content.
    st.editable or (st.w == W0 and st.baseline == 1 and st.undo.length() == 0),
    // Saves are disabled only after an uncertain replacement, which needs an editable window.
    not(st.saveOff) or st.editable,
    not(st.saving),
  }

  // ----- witnesses: scenarios and the states they must reach -----

  // A reload in a read-only window moves generation, descriptor and demand once, keeps the
  // document, requests one display and leaves the baseline alone; a stale prepare is refused.
  // The first event after reload must not resynchronize the controller
  // a second time, even if undo has no history to consume.
  run reload_empty_undo_run =
    initWith(true).then(reloadAct).expect(safe and ok)
      .then(undoAct).expect(safe and not(ok) and st.gen == 2 and st.dsc == 2 and st.demand == 2)

  run reload_read_only_run =
    initWith(false).expect(safe)
      .then(beginAct(1, true)).expect(safe and ok)
      .then(prepareAct(true)).expect(safe)
      .then(reloadAct).expect(safe and ok and st.gen == 2 and st.dsc == 2 and st.demand == 2
        and st.w == W0 and st.baseline == 1 and st.undo.length() == 0 and st.req)
      .then(encodeAct(0, true)).expect(safe and not(ok))
      .then(editAct(0)).expect(safe and not(ok) and st.gen == 2)

  // A reload while a submitted GPU frame is in flight (slot Submitted, created > released):
  // the document and history are untouched, the frame stays outstanding and its older
  // completion acknowledges only the older serial, so the reload damage stays unacknowledged
  // and a request remains.
  run reload_pending_frame_run =
    initWith(true).expect(safe)
      .then(beginAct(1, true)).expect(safe and ok)
      .then(prepareAct(true)).expect(safe)
      .then(encodeAct(0, true)).expect(safe and ok)
      .then(reconcileAct(1)).expect(safe and st.slots.nth(0).ss == 3)
      .then(reloadAct).expect(safe and ok and occupied(st) > 0 and st.created > st.released
        and st.pphase == 1 and st.gen == 2 and st.demand == 2 and st.slots.nth(0).ss == 3)
      .then(completeAct(0, 1, true)).expect(safe and ok and st.ack == 1 and st.ack < st.demand
        and st.req and st.created == st.released)

  // A reload keeps dirty state, undo and redo of an editable window; it coalesces while damage
  // is retained and is rejected once the window stops.
  run reload_preserves_dirty_run =
    initWith(true).expect(safe)
      .then(editAct(0)).expect(safe and ok and not(st.clean) and st.gen == 2)
      .then(undoAct).expect(safe and ok and st.clean and st.gen == 3)
      .then(redoAct).expect(safe and ok and not(st.clean) and st.gen == 4)
      .then(reloadAct).expect(safe and ok and not(st.clean) and st.gen == 5
        and st.undo.length() == 1 and st.redo.length() == 0)
      .then(undoAct).expect(safe and ok and st.clean and st.gen == 6)
      .then(resizeAct(false)).expect(safe and st.susp)
      .then(reloadAct).expect(safe and ok and st.gen == 7 and st.susp)
      .then(closeAct).expect(safe and st.phase == 2)
      .then(reloadAct).expect(safe and not(ok) and st.gen == 7)

  // Busy, then edit, then the wake and a new publication.
  run busy_edit_wake_run =
    initWith(true).expect(safe)
      .then(beginAct(1, true)).expect(safe and ok)
      .then(prepareAct(true)).expect(safe)
      .then(encodeAct(0, true)).expect(safe and ok and st.created == 1)
      .then(reconcileAct(1)).expect(safe and st.slots.nth(0).ss == 3)
      .then(editAct(0)).expect(safe and ok and st.demand == 2 and st.req)
      .then(beginAct(2, true)).expect(safe and ok and st.slots.nth(1).ss == 1)
      .then(prepareAct(true)).expect(safe)
      .then(encodeAct(1, true)).expect(safe and ok and st.created == 2)
      .then(reconcileAct(2)).expect(safe and st.slots.nth(1).ss == 3)
      .then(editAct(1)).expect(safe and ok and st.demand == 3)
      .then(beginAct(3, true)).expect(safe and not(ok) and st.deferred and occupied(st) == 2)
      .then(completeAct(0, 1, true)).expect(safe and ok and st.ack == 1 and st.released == 1)
      .then(tickAct).expect(safe and ok and st.wakes == 1 and not(st.deferred) and st.req)
      .then(beginAct(3, true)).expect(safe and ok and st.slots.nth(0).ser == 3)
      .then(prepareAct(true)).expect(safe)
      .then(encodeAct(0, true)).expect(safe and ok)
      .then(reconcileAct(3)).expect(safe)
      .then(completeAct(1, 2, true)).expect(safe and ok and st.ack == 2 and st.ack < st.demand)
      .then(completeAct(0, 3, true)).expect(safe and ok and st.ack == 3 and st.created == st.released)

  // A stale completion after newer damage acknowledges only the older serial.
  run stale_completion_run =
    initWith(true).expect(safe)
      .then(beginAct(1, true)).expect(safe and ok)
      .then(prepareAct(true)).expect(safe)
      .then(encodeAct(0, true)).expect(safe and ok)
      .then(reconcileAct(1)).expect(safe)
      .then(editAct(1)).expect(safe and ok and st.demand == 2)
      .then(completeAct(0, 1, true)).expect(safe and ok and st.ack == 1 and st.ack < st.demand and st.req)
      .then(completeAct(0, 1, true)).expect(safe and not(ok))
      .then(completeAct(1, 9, true)).expect(safe and not(ok))
      .then(beginAct(2, true)).expect(safe and ok and st.slots.nth(0).ser == 2)

  // Close with pending and retained work, drain only after the completions, then destroy.
  run close_pending_deferred_run =
    initWith(true).expect(safe)
      .then(beginAct(1, true)).expect(safe and ok)
      .then(prepareAct(true)).expect(safe)
      .then(encodeAct(0, true)).expect(safe and ok)
      .then(reconcileAct(1)).expect(safe)
      .then(editAct(0)).expect(safe and ok)
      .then(beginAct(2, true)).expect(safe and ok)
      .then(prepareAct(true)).expect(safe)
      .then(encodeAct(1, true)).expect(safe and ok)
      .then(reconcileAct(2)).expect(safe)
      .then(editAct(1)).expect(safe and ok)
      .then(beginAct(3, true)).expect(safe and not(ok) and st.deferred)
      .then(closeAct).expect(safe and st.phase == 2 and not(st.deferred) and not(st.req))
      .then(editAct(0)).expect(safe and not(ok) and st.gen == 3)
      .then(beginAct(4, true)).expect(safe and not(ok))
      .then(drainAct).expect(safe and not(ok) and st.phase == 2)
      .then(teardownAct).expect(safe and not(ok) and st.phase == 2)
      .then(completeAct(0, 1, true)).expect(safe and ok)
      .then(completeAct(1, 2, true)).expect(safe and ok and st.created == st.released)
      .then(drainAct).expect(safe and ok and st.phase == 3)
      .then(teardownAct).expect(safe and ok and st.phase == 0)
      .then(initWith(false)).expect(safe and st.phase == 1 and not(st.editable))

  // Close after encode and before submit: the attempt never reached the GPU.
  run close_after_encode_run =
    initWith(true).expect(safe)
      .then(beginAct(1, true)).expect(safe and ok)
      .then(prepareAct(true)).expect(safe)
      .then(encodeAct(0, true)).expect(safe and ok and st.created == 1 and st.released == 0)
      .then(closeAct).expect(safe and st.phase == 2)
      .then(drainAct).expect(safe and not(ok))
      .then(reconcileAct(0)).expect(safe and st.released == 1 and occupied(st) == 0)
      .then(drainAct).expect(safe and ok and st.phase == 3)
      .then(teardownAct).expect(safe and ok and st.phase == 0)

  // Close while busy past the bound: the wait expires, the storage stays pinned, and a late
  // completion still retires the obligation without destroying anything.
  run close_timeout_run =
    initWith(true).expect(safe)
      .then(beginAct(1, true)).expect(safe and ok)
      .then(prepareAct(true)).expect(safe)
      .then(encodeAct(0, true)).expect(safe and ok)
      .then(reconcileAct(1)).expect(safe)
      .then(closeAct).expect(safe and st.phase == 2)
      .then(timeoutAct).expect(safe and st.pinned and st.failed)
      .then(drainAct).expect(safe and not(ok) and st.phase == 2)
      .then(completeAct(0, 1, true)).expect(safe and ok and st.created == st.released)
      .then(drainAct).expect(safe and not(ok) and st.phase == 2)

  // Read-only: no edit, no save, no baseline movement; resize and overlay still draw.
  run read_only_run =
    initWith(false).expect(safe)
      .then(editAct(0)).expect(safe and not(ok) and st.gen == 1)
      .then(saveAct(0)).expect(safe and not(ok) and st.baseline == 1)
      .then(resizeAct(true)).expect(safe and st.dsc == 2)
      .then(overlayAct).expect(safe and st.dsc == 3)

  // Edit, undo, redo and a verified save set the baseline; undo to it is clean again.
  run save_undo_run =
    initWith(true).expect(safe)
      .then(editAct(0)).expect(safe and ok and not(st.clean))
      .then(saveAct(0)).expect(safe and ok and st.clean and st.baseline == 2)
      .then(editAct(1)).expect(safe and not(st.clean))
      .then(undoAct).expect(safe and st.clean and st.gen == 4)
      .then(redoAct).expect(safe and not(st.clean))
      .then(saveAct(3)).expect(safe and st.saveOff and st.baseline == 2)
      .then(saveAct(0)).expect(safe and not(ok) and st.baseline == 2)

  // Zero extent suspends drawing; a valid resize resumes it exactly once.
  run suspend_resume_run =
    initWith(true).expect(safe)
      .then(resizeAct(false)).expect(safe and st.susp and not(st.req))
      .then(editAct(0)).expect(safe and ok and st.susp and not(st.req))
      .then(resizeAct(true)).expect(safe and not(st.susp) and st.req)

  // A draw callback finds the host busy: the display request is consumed and the damage is
  // retained (a later edit coalesces), one tick wakes it, the next draw reserves a slot for the
  // newest serial, and once the window is closing a busy draw retains nothing.
  run busy_draw_wake_run =
    initWith(true).expect(safe)
      .then(busyAct).expect(safe and ok and st.deferred and not(st.req) and st.demand == 1)
      .then(editAct(0)).expect(safe and ok and st.deferred and not(st.req) and st.demand == 2)
      .then(tickAct).expect(safe and ok and st.wakes == 1 and st.req and not(st.deferred))
      .then(beginAct(1, true)).expect(safe and ok and st.slots.nth(0).ser == 2)
      .then(closeAct).expect(safe and st.phase == 2)
      .then(busyAct).expect(safe and not(ok) and not(st.deferred))

  // A failed completion is sticky and closes the window.
  run completion_error_run =
    initWith(true).expect(safe)
      .then(beginAct(1, true)).expect(safe and ok)
      .then(prepareAct(true)).expect(safe)
      .then(encodeAct(0, true)).expect(safe and ok)
      .then(reconcileAct(1)).expect(safe)
      .then(completeAct(0, 1, false)).expect(safe and st.failed and st.phase == 2 and st.ack == 0)
      .then(drainAct).expect(safe and ok and st.phase == 3)
      .then(teardownAct).expect(safe and ok and st.phase == 0)
}
