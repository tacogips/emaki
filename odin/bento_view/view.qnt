// Bento view: routing decisions and frame retirement, modeled for replay against the real
// headless package odin/bento_view/interaction (see replay/main.odin).
//
// Two independent machines share one trace so a single ITF drives both:
//
//   Routing  the capture state machine (idle, armed, pointer drag, keyboard drag), pointer
//            and keyboard routing, visibility edits, focus repair, hover, wheel scroll and
//            its clamp, over the replay fixture below.
//   Life     the painter frame lifetime state machine (interaction/lifetime.odin), exact.
//
// Replay fixture (replay/main.odin builds it; every number here is an assumption the replay
// checks on the init row, so a wrong fixture is reported as a field diff and nothing else):
//   three panels, ids 1..3, design height 100; the toolbar is empty; force_single so the cell
//   order is the panel order; window 400 x H, margin 16, row gap 8, fixed 10-point-per-rune
//   measurer. Content height is 3 * 100 + 2 * 8 = 316, the viewport is H - 32 high, so
//   max scroll = max(316 - (H - 32), 0).
//   Panel 1 has two icon buttons: item 1 enabled, item 2 disabled. Panels 2 and 3 have only
//   the grip and hide chrome.
//
// Symbolic targets (the replay resolves each to the center of the live slot through the
// public queries, so no coordinate of the layout appears in this model):
//   0 grip 1   1 hide 1   2 enabled item of panel 1   3 disabled item of panel 1
//   4 grip 2   5 hide 2   6 grip 3                    7 hide 3
//   8 a point outside the viewport and the toolbar (no hit)
//
// Effects are listed as {k, a, b}, hover and focus changes excluded (they are compared as
// state):  1 Activated(a: item id, b: flag)  4 Hide_Panel(a: panel)
//   5 Drag_Started(a: panel, b: modality)  6 Drag_Committed(a: panel, b: modality)
//   7 Drag_Cancelled(a: panel, b: reason + 10 * modality)   modality 0 pointer, 1 keyboard.
// The `changed` flag of a commit and the resulting row arrangement belong to the grid and its
// own proofs; after a commit the model only records that order and hover are unknown.
//
// Assumptions about the grid that the replay turns into checks (not proofs): a pointer
// release over another card commits; a keyboard commit without navigation answers No_Target
// and leaves the drag cancellable; any changed visibility edit retires the grid session.
module view {

  type Eff = { k: int, a: int, b: int }
  type Rt = {
    vis: List[bool], cap: int, ckey: int, cdrag: int, foc: int, hov: int,
    ptr: bool, last: int, ordk: bool, hovk: bool, off: int, maxs: int, h: int
  }
  type Lf = {
    phase: int, closed: bool, gen: int, seq: int, acq: int, ret: int, reason: int,
    dirty: bool, stale: int, faults: int, lfail: bool
  }
  type St = { rt: Rt, lf: Lf }
  type In = {
    tg: int, p: int, vv: bool, dy: int, shift: bool,
    tgen: int, foreign: bool, seq: int, sub: int, settled: bool, failed: bool, ok: bool, drained: bool
  }
  type Out = { rt: Rt, effs: List[Eff], cons: bool }
  type LOut = { l: Lf, s: int }

  var op: str
  var inp: In
  var st: St
  var pre: St
  var effs: List[Eff]
  var cons: bool
  var stat: int

  pure val NI: In = {
    tg: 0, p: 0, vv: false, dy: 0, shift: false,
    tgen: 0, foreign: false, seq: 0, sub: 0, settled: false, failed: false, ok: false, drained: false
  }

  pure val CONTENT = 316
  pure val CHROME = 32
  pure val MAXGEN = 6

  // life phases
  pure val IDLE = 0
  pure val RESERVED = 1
  pure val PREPARED = 2
  pure val ENCODED = 3
  pure val SUBMITTED = 4
  pure val FAULTED = 5

  // ---------------------------------------------------------------------------
  // Targets

  pure def panelOf(t: int): int = if (t <= 3) 1 else if (t <= 5) 2 else if (t <= 7) 3 else 0
  pure def isGrip(t: int): bool = t == 0 or t == 4 or t == 6
  pure def isHide(t: int): bool = t == 1 or t == 5 or t == 7
  pure def focusable(t: int): bool = t != 3 and t != 8
  pure def visT(vis: List[bool], t: int): bool = t == 8 or vis[panelOf(t) - 1]
  pure def hovT(t: int): int = if (focusable(t)) t else -1
  pure def maxOf(h: int, count: int): int = {
    val overflow = CONTENT - (3 - count) * 108 - (h - CHROME)
    if (overflow > 0) overflow else 0
  }
  pure def clamp(x: int, hi: int): int = if (x < 0) 0 else if (x > hi) hi else x
  pure def modOf(cap: int): int = if (cap == 3) 1 else 0

  pure def order(vis: List[bool]): List[int] =
    List(0, 1, 2, 4, 5, 6, 7).select(t => vis[panelOf(t) - 1])

  pure def idxOf(l: List[int], x: int): int =
    l.indices().filter(i => l[i] == x).fold(-1, (a, b) => b)

  pure def firstOr(l: List[int]): int = if (l.length() == 0) -1 else l[0]

  // Focus repair after an edit: the surviving focus stays; else the next surviving key of the
  // old order, then the previous one, then the first enabled key, then none.
  pure def repair(oldv: List[bool], newv: List[bool], foc: int): int = {
    val oo = order(oldv)
    val nn = order(newv)
    if (foc == -1 or nn.indices().exists(j => nn[j] == foc)) foc
    else {
      val pos = idxOf(oo, foc)
      val after = oo.indices().filter(i => i > pos and nn.indices().exists(j => nn[j] == oo[i]))
      val before = oo.indices().filter(i => i < pos and nn.indices().exists(j => nn[j] == oo[i]))
      if (after.size() > 0) oo[after.fold(1000, (a, b) => if (b < a) b else a)]
      else if (before.size() > 0) oo[before.fold(-1, (a, b) => if (b > a) b else a)]
      else firstOr(nn)
    }
  }

  // ---------------------------------------------------------------------------
  // Routing transitions (pure)

  pure def mk(r: Rt, e: List[Eff], c: bool): Out = { rt: r, effs: e, cons: c }

  pure def endCap(r: Rt): Rt = { ...r, cap: 0, ckey: -1, cdrag: 0 }

  pure def fireEffs(t: int): List[Eff] =
    if (isHide(t)) List({ k: 4, a: panelOf(t), b: 0 })
    else List({ k: 1, a: 1, b: 1 })

  // cancel_capture(reason): a drag reports its cancellation, an armed press just ends.
  pure def cancelEffs(r: Rt, reason: int): List[Eff] =
    if (r.cap >= 2) List({ k: 7, a: r.cdrag, b: reason + 10 * modOf(r.cap) }) else List()

  pure def rtMove(r: Rt, t: int): Out = {
    val r1 = { ...r, ptr: true, last: t }
    if (r.cap == 3) mk(r1, List(), false)
    else mk({ ...endCap(r1), hov: hovT(t), hovk: true }, cancelEffs(r, 2), false)
  }

  pure def rtLeave(r: Rt): Out = mk({ ...r, ptr: false, last: 8, hov: -1, hovk: true }, List(), false)

  pure def rtDown(r: Rt, t: int): Out = {
    val r1 = { ...r, ptr: true, last: t }
    if (r.cap != 0) mk(r1, List(), r.cap != 3)
    else if (t == 8) mk(r1, List(), false)
    else if (t == 3) mk(r1, List(), true)
    else if (isGrip(t)) mk({ ...r1, foc: t, cap: 2, ckey: t, cdrag: panelOf(t) }, List({ k: 5, a: panelOf(t), b: 0 }), true)
    else mk({ ...r1, foc: t, cap: 1, ckey: t, cdrag: 0 }, List(), true)
  }

  pure def rtDrag(r: Rt, t: int): Out = mk({ ...r, ptr: true, last: t }, List(), r.cap == 1 or r.cap == 2)

  pure def rtUp(r: Rt, t: int): Out = {
    val r1 = { ...r, ptr: true, last: t }
    if (r.cap == 1) {
      val fired = r.ckey == t and t != 8
      mk({ ...endCap(r1), hov: hovT(t), hovk: true }, if (fired) fireEffs(t) else List(), true)
    } else if (r.cap == 2) {
      if (t == 8) mk({ ...endCap(r1), hov: -1, hovk: true }, cancelEffs(r, 2), true)
      else mk({ ...endCap(r1), ordk: false, hovk: false }, List({ k: 6, a: r.cdrag, b: 0 }), true)
    } else mk(r1, List(), false)
  }

  // Removing a drag preview re-hit-tests the last pointer against committed cells.
  pure def release(r: Rt): Rt =
    if (r.cap >= 2 and r.ptr) { ...endCap(r), hov: hovT(r.last), hovk: r.ordk or r.hovk }
    else endCap(r)

  pure def rtEsc(r: Rt): Out =
    if (r.cap == 0) mk(r, List(), false) else mk(release(r), cancelEffs(r, 1), true)

  pure def rtTab(r: Rt, back: bool): Out = {
    val o = order(r.vis)
    val n = o.length()
    if (r.cap >= 2) mk(r, List(), true)
    else if (n == 0) mk(r, List(), false)
    else {
      val i = idxOf(o, r.foc)
      val nx = if (i < 0) (if (back) n - 1 else 0) else if (back) (i - 1 + n) % n else (i + 1) % n
      mk({ ...r, foc: o[nx] }, List(), true)
    }
  }

  pure def rtSpace(r: Rt): Out =
    if (r.cap != 0) mk(r, List(), true)
    else if (r.foc == -1) mk(r, List(), false)
    else if (isGrip(r.foc)) mk({ ...r, cap: 3, ckey: r.foc, cdrag: panelOf(r.foc) }, List({ k: 5, a: panelOf(r.foc), b: 1 }), true)
    else mk(r, fireEffs(r.foc), true)

  pure def rtBlur(r: Rt): Out = mk({ ...endCap(r), hov: -1, hovk: true, ptr: false, last: 8 }, cancelEffs(r, 4), false)

  pure def rtCancel(r: Rt): Out = mk({ ...endCap(r), hov: -1, hovk: true, ptr: false, last: 8 }, cancelEffs(r, 8), true)

  pure def rtWheel(r: Rt, dy: int): Out =
    mk({ ...release(r), off: clamp(r.off - dy, r.maxs) }, cancelEffs(r, 5), true)

  pure def visibleCount(vis: List[bool]): int = vis.select(b => b).length()

  // A changed visibility edit: the grid retires its session, so a keyboard drag is cancelled
  // with Content_Changed; the focus is repaired against the old order.
  pure def rtVis(r: Rt, p: int, vv: bool): Out = {
    val nv = r.vis.replaceAt(p - 1, vv)
    val eff = if (r.cap == 3) List({ k: 7, a: r.cdrag, b: 7 + 10 }) else List()
    val mx = maxOf(r.h, visibleCount(nv))
    mk({ ...endCap(r), maxs: mx, off: clamp(r.off, mx), vis: nv, foc: repair(r.vis, nv, r.foc), ordk: if (vv) false else r.ordk }, eff, true)
  }

  // ---------------------------------------------------------------------------
  // Lifetime transitions (pure, exact copy of interaction/lifetime.odin)

  pure def lretire(l: Lf, why: int, redo: bool): Lf =
    { ...l, phase: IDLE, ret: l.ret + 1, reason: why, dirty: l.dirty or redo }

  pure def lfault(l: Lf): Lf = { ...l, phase: FAULTED, faults: l.faults + 1, lfail: true }

  // verify: Ok 0, Stale 1, Wrong_Owner 2, Wrong_Phase 3
  pure def lverify(l: Lf, i: In, want: int): LOut =
    if (i.foreign) { l: { ...l, stale: l.stale + 1 }, s: 2 }
    else if (l.phase == IDLE or i.tgen != l.gen) { l: { ...l, stale: l.stale + 1 }, s: 1 }
    else if (l.phase != want) { l: l, s: 3 }
    else { l: l, s: 0 }

  pure def lReserve(l: Lf): LOut =
    if (l.closed) { l: l, s: 5 }
    else if (l.phase != IDLE) { l: l, s: 4 }
    else { l: { ...l, gen: l.gen + 1, acq: l.acq + 1, phase: RESERVED }, s: 0 }

  pure def lStageFailed(l: Lf, i: In): LOut = {
    val v = lverify(l, i, RESERVED)
    if (v.s == 0) { l: lretire(v.l, 1, true), s: 0 } else v
  }

  pure def lStaged(l: Lf, i: In): LOut = {
    val v = lverify(l, i, RESERVED)
    if (v.s == 0) { l: { ...v.l, phase: PREPARED }, s: 0 } else v
  }

  pure def lDiscard(l: Lf, i: In): LOut = {
    val v = lverify(l, i, PREPARED)
    if (v.s == 0) { l: lretire(v.l, 2, false), s: 0 } else v
  }

  pure def lEncAbort(l: Lf, i: In): LOut = {
    val v = lverify(l, i, PREPARED)
    if (v.s == 0) { l: lretire(v.l, 3, true), s: 0 } else v
  }

  pure def lEncoded(l: Lf, i: In): LOut =
    if (i.seq < 1) { l: l, s: 8 }
    else {
      val v = lverify(l, i, PREPARED)
      if (v.s == 0) { l: { ...v.l, phase: ENCODED, seq: i.seq }, s: 0 } else v
    }

  // Submitted handling shared by the fallthrough of Encoded.
  pure def lSettle(l: Lf, i: In): LOut =
    if (i.failed) { l: lfault(l), s: 0 }
    else if (i.settled) { l: lretire(l, 5, false), s: 0 }
    else { l: l, s: 0 }

  pure def lReconcile(l: Lf, i: In): LOut =
    if (l.phase == ENCODED) {
      if (i.sub == l.seq - 1) { l: lretire(l, 4, true), s: 0 }
      else if (i.sub != l.seq) { l: lfault(l), s: 7 }
      else lSettle({ ...l, phase: SUBMITTED }, i)
    } else if (l.phase == SUBMITTED) lSettle(l, i)
    else { l: l, s: 3 }

  pure def lComplete(l: Lf, i: In): LOut =
    if (i.foreign) { l: { ...l, stale: l.stale + 1 }, s: 2 }
    else if (l.phase == IDLE or i.tgen != l.gen) { l: { ...l, stale: l.stale + 1 }, s: 1 }
    else if (l.phase != ENCODED and l.phase != SUBMITTED) { l: l, s: 3 }
    else if (i.ok) { l: lretire(l, 5, false), s: 0 }
    else { l: lfault(l), s: 0 }

  pure def lTimeout(l: Lf): LOut =
    if (l.phase == ENCODED or l.phase == SUBMITTED) { l: lfault(l), s: 0 } else { l: l, s: 3 }

  pure def lClose(l: Lf, i: In): LOut = {
    val c = { ...l, closed: true }
    if (l.phase == RESERVED or l.phase == PREPARED) { l: lretire(c, 6, false), s: 0 }
    else if ((l.phase == ENCODED or l.phase == SUBMITTED or l.phase == FAULTED) and i.drained) { l: lretire(c, 7, false), s: 0 }
    else { l: c, s: 0 }
  }

  // ---------------------------------------------------------------------------
  // Actions

  action setR(name: str, i: In, o: Out): bool = all {
    op' = name, inp' = i, pre' = st,
    st' = { ...st, rt: o.rt }, effs' = o.effs, cons' = o.cons, stat' = 0,
  }

  action setL(name: str, i: In, o: LOut): bool = all {
    op' = name, inp' = i, pre' = st,
    st' = { ...st, lf: o.l }, effs' = List(), cons' = false, stat' = o.s,
  }

  action initH(h: int): bool = {
    val rt: Rt = {
      vis: List(true, true, true), cap: 0, ckey: -1, cdrag: 0, foc: -1, hov: -1,
      ptr: false, last: 8, ordk: true, hovk: true, off: 0, maxs: maxOf(h, 3), h: h
    }
    val lf: Lf = {
      phase: 0, closed: false, gen: 0, seq: 0, acq: 0, ret: 0, reason: 0,
      dirty: false, stale: 0, faults: 0, lfail: false
    }
    all {
      op' = "init", inp' = NI, st' = { rt: rt, lf: lf }, pre' = { rt: rt, lf: lf },
      effs' = List(), cons' = false, stat' = 0,
    }
  }

  action init: bool = {
    nondet h = oneOf(Set(600, 300, 200))
    initH(h)
  }

  // pointer ops need pointer-reachable targets: the whole content visible (max scroll 0)
  def ptrOk(t: int): bool = st.rt.maxs == 0 and visT(st.rt.vis, t)

  action doMove(t: int): bool = all { ptrOk(t), setR("move", { ...NI, tg: t }, rtMove(st.rt, t)) }
  action doDown(t: int): bool = all { ptrOk(t), setR("down", { ...NI, tg: t }, rtDown(st.rt, t)) }
  action doDrag(t: int): bool = all { ptrOk(t), setR("drag", { ...NI, tg: t }, rtDrag(st.rt, t)) }
  action doUp(t: int): bool = all {
    ptrOk(t),
    st.rt.cap != 2 or t == 8 or panelOf(t) != st.rt.cdrag,
    setR("up", { ...NI, tg: t }, rtUp(st.rt, t)),
  }
  action doLeave: bool = setR("leave", NI, rtLeave(st.rt))
  action doEsc: bool = setR("esc", NI, rtEsc(st.rt))
  action doTab(back: bool): bool = all {
    st.rt.maxs == 0, st.rt.ordk,
    setR("tab", { ...NI, shift: back }, rtTab(st.rt, back)),
  }
  action doSpace: bool = all { st.rt.maxs == 0, setR("space", NI, rtSpace(st.rt)) }
  action doBlur: bool = setR("blur", NI, rtBlur(st.rt))
  action doCancel: bool = setR("cancel", NI, rtCancel(st.rt))
  action doWheel(dy: int): bool = setR("wheel", { ...NI, dy: dy }, rtWheel(st.rt, dy))
  action doVis(p: int, vv: bool): bool = all {
    not(st.rt.ptr), st.rt.cap == 0 or st.rt.cap == 3, st.rt.ordk,
    st.rt.vis[p - 1] != vv,
    vv or visibleCount(st.rt.vis) >= 2,
    st.rt.cap != 3 or p != st.rt.cdrag,
    setR("vis", { ...NI, p: p, vv: vv }, rtVis(st.rt, p, vv)),
  }

  action doReserve: bool = all { st.lf.gen < MAXGEN, setL("reserve", NI, lReserve(st.lf)) }
  action doStageFailed(g: int, f: bool): bool = setL("stage_failed", { ...NI, tgen: g, foreign: f }, lStageFailed(st.lf, { ...NI, tgen: g, foreign: f }))
  action doStaged(g: int, f: bool): bool = setL("staged", { ...NI, tgen: g, foreign: f }, lStaged(st.lf, { ...NI, tgen: g, foreign: f }))
  action doDiscard(g: int, f: bool): bool = setL("discard", { ...NI, tgen: g, foreign: f }, lDiscard(st.lf, { ...NI, tgen: g, foreign: f }))
  action doEncAbort(g: int, f: bool): bool = setL("enc_abort", { ...NI, tgen: g, foreign: f }, lEncAbort(st.lf, { ...NI, tgen: g, foreign: f }))
  action doEncoded(g: int, f: bool, s: int): bool = setL("encoded", { ...NI, tgen: g, foreign: f, seq: s }, lEncoded(st.lf, { ...NI, tgen: g, foreign: f, seq: s }))
  action doReconcile(sub: int, settled: bool, failed: bool): bool = setL("reconcile", { ...NI, sub: sub, settled: settled, failed: failed }, lReconcile(st.lf, { ...NI, sub: sub, settled: settled, failed: failed }))
  action doComplete(g: int, f: bool, ok: bool): bool = setL("complete", { ...NI, tgen: g, foreign: f, ok: ok }, lComplete(st.lf, { ...NI, tgen: g, foreign: f, ok: ok }))
  action doTimeout: bool = setL("timeout", NI, lTimeout(st.lf))
  action doClose(d: bool): bool = setL("close", { ...NI, drained: d }, lClose(st.lf, { ...NI, drained: d }))

  action step: bool = {
    nondet t = oneOf(Set(0, 1, 2, 3, 4, 5, 6, 7, 8))
    nondet p = oneOf(Set(1, 2, 3))
    nondet b = oneOf(Set(true, false))
    nondet b2 = oneOf(Set(true, false))
    nondet dy = oneOf(Set(-1000, -5, 0, 5, 1000))
    nondet g = oneOf(Set(0, 1, 2, 3, 4))
    nondet s = oneOf(Set(0, 1, 2, 3))
    any {
      doMove(t), doDown(t), doDrag(t), doUp(t), doLeave, doEsc, doTab(b), doSpace, doBlur,
      doCancel, doWheel(dy), doVis(p, b),
      doReserve, doStageFailed(g, b2), doStaged(g, b2), doDiscard(g, b2), doEncAbort(g, b2),
      doEncoded(g, b2, s), doReconcile(s, b, b2), doComplete(g, b2, b), doTimeout, doClose(b),
    }
  }

  // ---------------------------------------------------------------------------
  // The invariant. Defined from the pre-state witness and the operation record, independently
  // of the transition functions above.

  pure def lifeSafe(l: Lf): bool = and {
    l.gen == l.acq,
    l.ret <= l.acq,
    l.acq - l.ret <= 1,
    (l.phase == IDLE) == (l.acq == l.ret),
    (l.phase == ENCODED or l.phase == SUBMITTED) implies l.seq >= 1,
    l.phase >= 0 and l.phase <= 5,
  }

  pure def routeSafe(r: Rt): bool = and {
    r.off >= 0 and r.off <= r.maxs,
    r.cap >= 0 and r.cap <= 3,
    (r.cap == 0) == (r.ckey == -1),
    (r.cap >= 2) == (r.cdrag > 0),
    r.foc == -1 or (focusable(r.foc) and visT(r.vis, r.foc)),
    r.hov == -1 or (focusable(r.hov) and (not(r.hovk) or visT(r.vis, r.hov))),
    r.cap == 0 or r.cap == 1 or r.cap == 2 or r.cap == 3,
    r.vis.length() == 3,
    visibleCount(r.vis) >= 1,
    r.maxs == maxOf(r.h, visibleCount(r.vis)),
    r.maxs > 0 implies not(r.ptr),
  }

  pure def effSafe(o: str, i: In, p: St, s: St, e: Eff): bool = and {
    // Hit targets, effects and capture agree: a commit needs a live drag and ends it,
    // a cancel likewise, a start needs idle and leaves a drag; no disabled item acts.
    e.k == 6 implies (p.rt.cap == 2 and s.rt.cap == 0 and o == "up"),
    e.k == 7 implies (p.rt.cap >= 2 and s.rt.cap == 0 and e.a == p.rt.cdrag),
    e.k == 5 implies (p.rt.cap == 0 and s.rt.cap >= 2 and e.a == s.rt.cdrag),
    e.k == 1 implies (e.a == 1 and e.b == 1),
    (e.k == 1 or e.k == 4) implies ((o == "up" and p.rt.cap == 1 and p.rt.ckey == i.tg)
      or (o == "space" and p.rt.cap == 0 and p.rt.foc != -1)),
    e.k == 4 implies (e.a >= 1 and e.a <= 3),
    e.k >= 1 and e.k <= 7 and e.k != 2 and e.k != 3,
  }

  val safe: bool = and {
    lifeSafe(st.lf),
    routeSafe(st.rt),
    effs.indices().forall(j => effSafe(op, inp, pre, st, effs[j])),
    // no commit and no start on a miss, a cancel or a blocked event
    (op == "esc" or op == "blur" or op == "cancel" or op == "wheel" or op == "vis" or op == "move")
      implies effs.indices().forall(j => effs[j].k == 7),
    op == "leave" implies effs.length() == 0,
    // lifetime: reuse, retirement and settlement witnesses
    (op == "reserve" and stat == 0) implies pre.lf.phase == IDLE,
    (st.lf.ret > pre.lf.ret) implies (pre.lf.phase != IDLE and st.lf.ret == pre.lf.ret + 1),
    (st.lf.ret > pre.lf.ret and pre.lf.phase == FAULTED) implies (op == "close" and inp.drained),
    (st.lf.ret > pre.lf.ret and op == "reconcile" and st.lf.reason == 5) implies
      (inp.settled and not(inp.failed) and (pre.lf.phase == ENCODED or pre.lf.phase == SUBMITTED)),
    (st.lf.ret > pre.lf.ret and (pre.lf.phase == ENCODED or pre.lf.phase == SUBMITTED) and op == "reconcile" and st.lf.reason == 4)
      implies (pre.lf.phase == ENCODED and inp.sub == pre.lf.seq - 1),
    st.lf.faults >= pre.lf.faults and st.lf.stale >= pre.lf.stale and st.lf.gen >= pre.lf.gen,
    (stat == 1 or stat == 2) implies (st.lf.stale == pre.lf.stale + 1 and st.lf.phase == pre.lf.phase),
    (op == "close") implies st.lf.closed,
    pre.lf.closed implies st.lf.closed,
    (pre.lf.closed and op == "reserve") implies stat == 5,
  }

  // ---------------------------------------------------------------------------
  // Directed runs. Each is replayed against production by the runner.

  // Regressions minimized from seed 12345. A later snapshot must not change hover.
  run wheelRetargetTest = initH(600)
    .then(doDown(0)).then(doDrag(4)).then(doWheel(0)).then(doEsc)
  run blurRetargetTest = initH(600)
    .then(doDown(0)).then(doBlur).then(doBlur)
  run hideClampTest = initH(300)
    .then(doWheel(-1000)).then(doVis(1, false)).then(doVis(1, true))

  run captureTest = initH(600)
    .then(doMove(0)).then(doDown(0)).then(doDrag(4)).then(doUp(4))
    .then(doDown(2)).then(doMove(8))
    .then(doDown(1)).then(doUp(1))
    .then(doDown(3)).then(doUp(3))
    .then(doDown(4)).then(doDown(0)).then(doUp(8))
    .then(doDown(2)).then(doUp(2))
    .then(doDown(5)).then(doBlur)
    .then(doDown(6)).then(doCancel)
    .then(doMove(5)).then(doLeave)

  run keyboardTest = initH(600)
    .then(doTab(false)).then(doTab(false)).then(doTab(true)).then(doSpace)
    .then(doTab(false)).then(doSpace).then(doEsc)
    .then(doTab(true)).then(doTab(false)).then(doTab(false)).then(doTab(false)).then(doSpace)
    .then(doTab(true)).then(doTab(true)).then(doSpace)
    .then(doTab(false)).then(doTab(false)).then(doTab(false)).then(doSpace).then(doBlur)

  run visibilityTest = initH(600)
    .then(doTab(false)).then(doTab(false)).then(doTab(false))
    .then(doVis(1, false)).then(doVis(2, false)).then(doVis(1, true))

  run visibilityDragTest = initH(600)
    .then(doTab(false)).then(doSpace).then(doVis(2, false)).then(doTab(false))

  run clippingTest = initH(200)
    .then(doWheel(-5)).then(doWheel(-1000)).then(doWheel(1000)).then(doWheel(0)).then(doWheel(-148))

  run clippingMidTest = initH(300)
    .then(doWheel(-30)).then(doWheel(-30)).then(doWheel(10)).then(doWheel(-1000))

  run failureTest = initH(600)
    .then(doReserve).then(doStaged(1, false)).then(doEncoded(1, false, 2))
    .then(doReconcile(5, true, false)).then(doReserve).then(doClose(false)).then(doClose(true))
    .then(doReserve)

  run failureGpuTest = initH(600)
    .then(doReserve).then(doStaged(1, false)).then(doEncoded(1, false, 1))
    .then(doReconcile(1, false, true)).then(doReconcile(1, true, false)).then(doTimeout)
    .then(doComplete(1, false, true)).then(doClose(true)).then(doReserve)

  run staleTest = initH(600)
    .then(doStaged(1, false)).then(doReserve).then(doStaged(0, false)).then(doStaged(1, true))
    .then(doEncoded(1, false, 0)).then(doStaged(1, false)).then(doEncAbort(1, true))
    .then(doEncoded(1, false, 1)).then(doDiscard(1, false)).then(doComplete(2, false, true))
    .then(doComplete(1, true, true)).then(doComplete(1, false, true)).then(doComplete(1, false, true))

  run lifetimeTest = initH(600)
    .then(doReserve).then(doReserve).then(doStaged(1, false)).then(doDiscard(1, false))
    .then(doReserve).then(doStageFailed(2, false))
    .then(doReserve).then(doStaged(3, false)).then(doEncAbort(3, false))
    .then(doReserve).then(doStaged(4, false)).then(doEncoded(4, false, 2))
    .then(doReconcile(1, false, false)).then(doReserve)
    .then(doReconcile(2, false, false)).then(doReconcile(2, true, false)).then(doReserve)
}
