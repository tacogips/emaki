// Bounded, implementation-independent model of the chart_view interaction reducer.
//
// The model restates odin/chart_view/design.md on small integers and shares no code with
// the Odin implementation. Floating point, formatting, painting and allocation belong to
// the native tests; the viewport arithmetic is also proved in proofs/Chart.lean.
//
// Fixture geometry (window points, whole numbers, chart origin at 0,0):
//   y gutter 48, plot x in [48, 48 + w], plot y in [0, 158] (height 180, x axis 22),
//   minimum slot 40, so slots are whole numbers for the chosen bucket counts and widths.
//   Legend entry i (label "S<id>", 10 points per rune) is [45 i, 45 i + 33] x [186, 202].
//   The tooltip is a fixture: anchor [60, 80] x [20, 120], panel [100, 160] x [20, 120]
//   (bridge [80, 100] x [20, 120]). The panel scroll mode is chosen at init and fixed:
//   mode 0 no overflow (the wheel over the panel is not consumed), mode 1 RowsOnly with
//   120 points of rows in 100 (travel at most 20), mode 2 WholePanel with 135 points in
//   100 (travel at most 35). Edge pan threshold 80, click dead zone 3 points. Wheel deltas
//   are precise pixels. All comparisons are inclusive as the production rectangle tests.
//
// Intentional reduction: coordinates are whole points, so the half point edge and pin
// epsilons of production (0.5 and 1.0) appear as 0 and 1. Fractional offsets are covered
// by the native consumer tests (39.5, 40.25, 898.5, 899.5) and by the half point witness
// of proofs/Chart.lean. A resize to the same width is the identity (production ignores an
// unchanged placement and keeps pending clicks and presses).
//
// Encodings (matched by odin/chart_view/replay):
//   ops: refresh resize toggle move leave down drag up cancel wheel start latest (plus "init").
//   effs: { k, a, b }: k 0 HoverChanged(has = a, index = b), 1 LegendToggled(index = a,
//         visible = b), 2 BucketClicked(index = a), 3 EdgePan(direction = a).
//   Every post-state records the op, all of its inputs, a witness copy of the pre-state,
//   the ordered effects of the step and whether the event was consumed.
module chart {
  type Hov = { has: bool, idx: int }
  type Cap = { act: bool, last: int, down: int, latched: bool, maxd: int, click: bool, cidx: int, acc: int }
  type Press = { has: bool, idx: int }
  type Eff = { k: int, a: int, b: int }
  type In = { x: int, y: int, dx: int, dy: int, shift: bool, n: int, w: int, labels: List[int], idx: int }
  type St = {
    n: int,
    w: int,
    labels: List[int],
    vis: List[bool],
    off: int,
    pin: bool,
    hov: Hov,
    cp: Cap,
    press: Press,
    trav: int,
    mode: int,
  }
  type R = { st: St, ev: List[Eff], cons: bool }

  var op: str
  var inp: In
  var st: St
  var pre: St
  var effs: List[Eff]
  var cons: bool

  // ----- constants -----

  pure val YW = 48
  pure val PH = 158
  pure val MINSLOT = 40
  pure val THR = 80
  pure val SLOP = 3
  pure val TMAX = 20
  pure val TMAX_WHOLE = 35
  pure val NOHOV: Hov = { has: false, idx: 0 }
  pure val NOCAP: Cap = { act: false, last: 0, down: 0, latched: false, maxd: 0, click: false, cidx: 0, acc: 0 }
  pure val NOPRESS: Press = { has: false, idx: 0 }
  pure val NI: In = { x: 0, y: 0, dx: 0, dy: 0, shift: false, n: 0, w: 0, labels: [], idx: 0 }
  pure val NOEV: List[Eff] = []

  // ----- arithmetic helpers -----

  pure def minI(a: int, b: int): int = if (a < b) a else b
  pure def maxI(a: int, b: int): int = if (a > b) a else b
  pure def absI(a: int): int = if (a < 0) -a else a
  pure def clampI(x: int, lo: int, hi: int): int = maxI(lo, minI(x, hi))
  pure def count(es: List[Eff], k: int): int = length(es.select(e => e.k == k))
  pure def allTrue(k: int): List[bool] = range(0, k).foldl([], (acc, j) => acc.append(true))

  // ----- viewport -----

  pure def contentW(n: int, w: int): int = maxI(w, n * MINSLOT)
  pure def maxScroll(n: int, w: int): int = contentW(n, w) - w
  pure def resolveOff(pin: bool, x: int, m: int): int = if (pin) m else clampI(x, 0, m)
  pure def slotW(n: int, w: int): int = if (n > 0) contentW(n, w) / n else 0
  pure def firstSlot(s: St): int = if (s.n > 0) s.off / slotW(s.n, s.w) else 0
  pure def lastSlot(s: St): int =
    if (s.n > 0) (s.off + s.w + slotW(s.n, s.w) - 1) / slotW(s.n, s.w) else 0
  pure def norm(s: St): St = { ...s, off: resolveOff(s.pin, s.off, maxScroll(s.n, s.w)) }

  // Panel scroll travel limit per mode: 0 none, 1 RowsOnly, 2 WholePanel.
  pure def tmaxOf(m: int): int = if (m == 1) TMAX else if (m == 2) TMAX_WHOLE else 0

  // ----- regions -----

  pure def inPlot(s: St, x: int, y: int): bool = s.w > 0 and x >= YW and x <= YW + s.w and y >= 0 and y <= PH
  pure def inPanel(x: int, y: int): bool = x >= 100 and x <= 160 and y >= 20 and y <= 120
  pure def inKeep(x: int, y: int): bool = x >= 80 and x <= 160 and y >= 20 and y <= 120
  pure def hitIdx(s: St, x: int): int = minI((s.off + (x - YW)) / slotW(s.n, s.w), lastSlot(s) - 1)
  pure def legendHit(nl: int, x: int, y: int): int = {
    val hits = range(0, nl).select(i => x >= 45 * i and x <= 45 * i + 33 and y >= 186 and y <= 202)
    if (length(hits) > 0) hits.nth(0) else -1
  }

  // ----- hover -----

  pure def evHover(has: bool, idx: int): Eff = { k: 0, a: if (has) 1 else 0, b: idx }

  pure def setHover(s: St, has: bool, idx: int): R = {
    val same = s.hov.has == has and (not(has) or s.hov.idx == idx)
    if (same) { st: s, ev: NOEV, cons: false }
    else {
      val h2: Hov = if (has) { has: true, idx: idx } else NOHOV
      { st: { ...s, hov: h2, trav: 0 }, ev: [evHover(has, h2.idx)], cons: false }
    }
  }

  pure def revalidate(s: St): R =
    if (s.hov.has and (s.hov.idx < 0 or s.hov.idx >= s.n or s.hov.idx < firstSlot(s) or s.hov.idx >= lastSlot(s)))
      setHover(s, false, 0)
    else { st: s, ev: NOEV, cons: false }

  // ----- operations -----

  pure def reRefresh(s: St, i: In): R = {
    val same = i.labels == s.labels
    val vis2 = if (same) s.vis else allTrue(length(i.labels))
    val s1 = norm({ ...s, n: i.n, labels: i.labels, vis: vis2, cp: { ...s.cp, click: false }, press: NOPRESS })
    revalidate(s1)
  }

  pure def reResize(s: St, i: In): R =
    if (i.w == s.w) { st: s, ev: NOEV, cons: false }
    else {
      val s1 = norm({ ...s, w: i.w, cp: { ...s.cp, click: false }, press: NOPRESS })
      revalidate(s1)
    }

  pure def toggleAt(s: St, idx: int): R =
    if (idx < 0 or idx >= length(s.vis)) { st: s, ev: NOEV, cons: false }
    else {
      val v2 = not(s.vis.nth(idx))
      val s1 = { ...s, vis: s.vis.replaceAt(idx, v2), cp: { ...s.cp, click: false }, press: NOPRESS }
      val r = revalidate(s1)
      { st: r.st, ev: r.ev.append({ k: 1, a: idx, b: if (v2) 1 else 0 }), cons: false }
    }

  pure def reMove(s: St, i: In): R = {
    val s0 = { ...s, cp: NOCAP, press: NOPRESS }
    if (s0.hov.has) {
      if (inKeep(i.x, i.y)) { st: s0, ev: NOEV, cons: false }
      else if (inPlot(s0, i.x, i.y) and s0.n > 0) setHover(s0, true, hitIdx(s0, i.x))
      else setHover(s0, false, 0)
    } else if (inPlot(s0, i.x, i.y) and s0.n > 0) setHover(s0, true, hitIdx(s0, i.x))
    else { st: s0, ev: NOEV, cons: false }
  }

  pure val CAPN: Cap = { ...NOCAP, act: true }

  pure def reDown(s: St, i: In): R = {
    val s0 = { ...s, cp: NOCAP, press: NOPRESS }
    val lh = legendHit(length(s0.labels), i.x, i.y)
    if (s0.hov.has and inPanel(i.x, i.y)) {
      val h = setHover({ ...s0, cp: { ...CAPN, last: i.x, down: i.x } }, false, 0)
      { st: h.st, ev: h.ev, cons: true }
    } else if (lh >= 0) { st: { ...s0, press: { has: true, idx: lh } }, ev: NOEV, cons: true }
    else if (inPlot(s0, i.x, i.y)) {
      val hit = s0.n > 0
      val cap2: Cap = { ...CAPN, last: i.x, down: i.x, click: hit, cidx: if (hit) hitIdx(s0, i.x) else 0 }
      val h = setHover({ ...s0, cp: cap2 }, false, 0)
      { st: h.st, ev: h.ev, cons: true }
    } else { st: s0, ev: NOEV, cons: false }
  }

  pure def dragStep(s: St, c1: Cap, x: int): R = {
    val m = maxScroll(s.n, s.w)
    val prev = s.off
    val delta = c1.last - x
    val nxt = clampI(prev + delta, 0, m)
    val pin2 = m - nxt <= 1
    val atL = prev <= 0 and delta < 0
    val atR = prev >= m and delta > 0
    val accL = (if (c1.acc > 0) 0 else c1.acc) + delta
    val accR = (if (c1.acc < 0) 0 else c1.acc) + delta
    val emitL = atL and accL <= -THR
    val emitR = not(atL) and atR and accR >= THR
    val acc2 = if (atL) (if (emitL) 0 else accL) else if (atR) (if (emitR) 0 else accR) else 0
    val ev = if (emitL) [{ k: 3, a: -1, b: 0 }] else if (emitR) [{ k: 3, a: 1, b: 0 }] else NOEV
    { st: { ...s, off: nxt, pin: pin2, cp: { ...c1, last: x, acc: acc2 } }, ev: ev, cons: true }
  }

  pure def reDrag(s: St, i: In): R =
    if (not(s.cp.act)) { st: s, ev: NOEV, cons: false }
    else {
      val disp = absI(i.x - s.cp.down)
      val c1 = { ...s.cp, maxd: maxI(s.cp.maxd, disp) }
      if (not(c1.latched) and disp < SLOP) { st: { ...s, cp: c1 }, ev: NOEV, cons: true }
      else dragStep(s, { ...c1, latched: true }, i.x)
    }

  pure def reUp(s: St, i: In): R =
    if (s.cp.act) {
      val md = maxI(s.cp.maxd, absI(i.x - s.cp.down))
      val ok = s.cp.click and not(s.cp.latched) and md < SLOP and inPlot(s, i.x, i.y) and s.n > 0 and hitIdx(s, i.x) == s.cp.cidx
      { st: { ...s, cp: NOCAP }, ev: if (ok) [{ k: 2, a: s.cp.cidx, b: 0 }] else NOEV, cons: true }
    } else if (s.press.has) {
      val s1 = { ...s, press: NOPRESS }
      if (legendHit(length(s.labels), i.x, i.y) == s.press.idx) {
        val t = toggleAt(s1, s.press.idx)
        { st: t.st, ev: t.ev, cons: true }
      } else { st: s1, ev: NOEV, cons: true }
    } else { st: s, ev: NOEV, cons: false }

  pure def reWheel(s: St, i: In): R =
    if (s.cp.act) { st: s, ev: NOEV, cons: false }
    else if (s.hov.has and inPanel(i.x, i.y)) {
      if (tmaxOf(s.mode) == 0 or i.dy == 0) { st: s, ev: NOEV, cons: false }
      else { st: { ...s, trav: clampI(s.trav - i.dy, 0, tmaxOf(s.mode)) }, ev: NOEV, cons: true }
    } else if (not(inPlot(s, i.x, i.y))) { st: s, ev: NOEV, cons: false }
    else {
      val m = maxScroll(s.n, s.w)
      val d = if (i.dx != 0) i.dx else if (i.shift) i.dy else 0
      if (m <= 0 or d == 0) { st: s, ev: NOEV, cons: false }
      else {
        val nxt = clampI(s.off - d, 0, m)
        val s1 = { ...s, off: nxt, pin: m - nxt <= 1 }
        if (nxt != s.off) {
          val h = setHover(s1, false, 0)
          { st: h.st, ev: h.ev, cons: true }
        } else { st: s1, ev: NOEV, cons: false }
      }
    }

  pure def reduce(s: St, o: str, i: In): R =
    if (o == "refresh") reRefresh(s, i)
    else if (o == "resize") reResize(s, i)
    else if (o == "toggle") toggleAt(s, i.idx)
    else if (o == "move") reMove(s, i)
    else if (o == "leave") setHover(s, false, 0)
    else if (o == "down") reDown(s, i)
    else if (o == "drag") reDrag(s, i)
    else if (o == "up") reUp(s, i)
    else if (o == "cancel") setHover({ ...s, cp: NOCAP, press: NOPRESS }, false, 0)
    else if (o == "wheel") reWheel(s, i)
    else if (o == "start") {
      val r = revalidate({ ...s, pin: false, off: 0 })
      { st: r.st, ev: r.ev, cons: true }
    } else {
      val r = revalidate({ ...s, pin: true, off: maxScroll(s.n, s.w) })
      { st: r.st, ev: r.ev, cons: true }
    }

  // ----- actions -----

  action initWith(n: int, w: int, labels: List[int]): bool = initMode(n, w, labels, 1)

  action initMode(n: int, w: int, labels: List[int], mode: int): bool = {
    val s0: St = norm({
      n: n, w: w, labels: labels, vis: allTrue(length(labels)), off: 0, pin: true,
      hov: NOHOV, cp: NOCAP, press: NOPRESS, trav: 0, mode: mode
    })
    all {
      op' = "init",
      inp' = NI,
      st' = s0,
      pre' = s0,
      effs' = NOEV,
      cons' = false,
    }
  }

  pure val BUCKETS = Set(0, 1, 2, 5, 10, 20, 21)
  pure val WIDTHS = Set(200, 300)
  pure val LABELSETS: Set[List[int]] = Set([], [0], [0, 1], [0, 1, 2], [1, 0, 2], [3, 4])

  action init = {
    nondet n = BUCKETS.oneOf()
    nondet w = WIDTHS.oneOf()
    nondet l = LABELSETS.oneOf()
    nondet m = Set(0, 1, 2).oneOf()
    initMode(n, w, l, m)
  }

  action cmdA(o: str, i: In): bool = {
    val r = reduce(st, o, i)
    all {
      op' = o,
      inp' = i,
      pre' = st,
      st' = norm(r.st),
      effs' = r.ev,
      cons' = r.cons,
    }
  }

  pure val OPS = Set("refresh", "resize", "toggle", "move", "leave", "down", "drag", "up", "cancel", "wheel", "start", "latest")
  pure val XS = Set(0, 47, 48, 60, 90, 100, 120, 148, 200, 248, 300, 348, 349, 400)
  pure val YS = Set(-1, 0, 50, 120, 158, 159, 190, 202, 203)
  pure val DS = Set(-300, -60, -1, 0, 1, 5, 60, 300)

  action step = {
    nondet o = OPS.oneOf()
    nondet x = XS.oneOf()
    nondet y = YS.oneOf()
    nondet dx = DS.oneOf()
    nondet dy = DS.oneOf()
    nondet sh = Set(true, false).oneOf()
    nondet n = BUCKETS.oneOf()
    nondet w = WIDTHS.oneOf()
    nondet l = LABELSETS.oneOf()
    nondet ix = Set(-1, 0, 1, 2, 3).oneOf()
    // Keep unused fields canonical, exactly as in the fixed ITF fixtures.
    val input = if (o == "wheel") { ...NI, x: x, y: y, dx: dx, dy: dy, shift: sh }
      else if (o == "move" or o == "down" or o == "drag" or o == "up") { ...NI, x: x, y: y }
      else if (o == "refresh") { ...NI, n: n, labels: l }
      else if (o == "resize") { ...NI, w: w }
      else if (o == "toggle") { ...NI, idx: ix }
      else NI
    cmdA(o, input)
  }

  // ----- invariants -----

  val boundsOk: bool = st.off >= 0 and st.off <= maxScroll(st.n, st.w)
  val pinOk: bool = not(st.pin) or st.off == maxScroll(st.n, st.w)
  val flagsOk: bool = length(st.vis) == length(st.labels)
  val exclusionOk: bool = not(st.hov.has and st.cp.act)
  val hoverOk: bool =
    not(st.hov.has) or (st.hov.idx >= 0 and st.hov.idx < st.n and st.hov.idx >= firstSlot(st) and st.hov.idx < lastSlot(st))
  val travelOk: bool = st.trav >= 0 and st.trav <= tmaxOf(st.mode) and (st.hov.has or st.trav == 0)

  // The panel mode is chosen at init and never changes.
  val modeOk: bool = st.mode >= 0 and st.mode <= 2 and st.mode == pre.mode

  // Refresh keeps the flags for identical ordered labels and resets them to visible otherwise.
  val refreshVisOk: bool =
    op != "refresh" or (if (inp.labels == pre.labels) st.vis == pre.vis else st.vis == allTrue(length(inp.labels)))
  val captureOk: bool = st.cp.act or (not(st.cp.latched) and not(st.cp.click) and st.cp.acc == 0)
  val pressOk: bool = not(st.press.has) or (st.press.idx >= 0 and st.press.idx < length(st.labels))

  // Hover effects are deduplicated: one exactly when the hover changed, none otherwise.
  val hoverEffOk: bool = count(effs, 0) == (if (pre.hov == st.hov) 0 else 1)

  // A click needs an up that ends a qualifying press (never latched) on its own bucket.
  val clickOk: bool =
    count(effs, 2) == 0 or (op == "up" and pre.cp.act and pre.cp.click and not(pre.cp.latched) and count(effs, 2) == 1)

  // A legend toggle changes exactly the flag it reports and keeps the flag count.
  val legendOk: bool = effs.foldl(true, (ok, e) =>
    ok and (e.k != 1 or (
      length(st.vis) == length(pre.vis) and e.a >= 0 and e.a < length(st.vis) and
      (if (e.a >= 0 and e.a < length(st.vis) and e.a < length(pre.vis)) st.vis.nth(e.a) != pre.vis.nth(e.a) and ((e.b == 1) == st.vis.nth(e.a)) else false)
    ))
  )

  // Edge pan: only from a drag, at the matching edge, with the accumulator reset.
  val edgeOk: bool = effs.foldl(true, (ok, e) =>
    ok and (e.k != 3 or (
      op == "drag" and st.cp.acc == 0 and
      ((e.a == -1 and pre.off == 0) or (e.a == 1 and pre.off == maxScroll(pre.n, pre.w)))
    ))
  )

  // Effects are reset every step: init and non-event ops carry only their own effects.
  val effectsOk: bool = op != "init" or length(effs) == 0

  // A consumed event never leaves a stale press and capture ends on every termination op.
  val terminationOk: bool = not(op == "cancel" or op == "move" or op == "up") or not(st.cp.act)

  val safe: bool = and {
    boundsOk,
    pinOk,
    flagsOk,
    exclusionOk,
    hoverOk,
    travelOk,
    modeOk,
    refreshVisOk,
    captureOk,
    pressOk,
    hoverEffOk,
    clickOk,
    legendOk,
    edgeOk,
    effectsOk,
    terminationOk,
  }

  // ----- named runs -----

  pure def ev0(k: int, a: int, b: int): Eff = { k: k, a: a, b: b }
  pure def at(x: int, y: int): In = { ...NI, x: x, y: y }
  pure def whl(x: int, y: int, dx: int, dy: int): In = { ...NI, x: x, y: y, dx: dx, dy: dy }

  // 20 slots of 40 in a 300 wide plot: x = 500; wheel +60 gives 440; appending one slot
  // keeps 440; Latest gives 540; Start gives 0. Same labels keep the flags, new labels reset.
  run refresh_run = initWith(20, 300, [0, 1, 2])
    .expect(st.off == 500 and st.pin and maxScroll(st.n, st.w) == 500 and safe)
    .then(cmdA("wheel", whl(100, 50, 60, 0)))
    .expect(st.off == 440 and not(st.pin) and cons and effs == [] and safe)
    .then(cmdA("refresh", { ...NI, n: 21, labels: [0, 1, 2] }))
    .expect(st.off == 440 and not(st.pin) and maxScroll(st.n, st.w) == 540 and safe)
    .then(cmdA("latest", NI))
    .expect(st.off == 540 and st.pin and cons and safe)
    .then(cmdA("start", NI))
    .expect(st.off == 0 and not(st.pin) and cons and safe)
    .then(cmdA("toggle", { ...NI, idx: 1 }))
    .expect(st.vis == [true, false, true] and effs == [ev0(1, 1, 0)] and safe)
    .then(cmdA("refresh", { ...NI, n: 20, labels: [0, 1, 2] }))
    .expect(st.vis == [true, false, true] and safe)
    .then(cmdA("refresh", { ...NI, n: 20, labels: [1, 0, 2] }))
    .expect(st.vis == [true, true, true] and safe)
    .then(cmdA("toggle", { ...NI, idx: 7 }))
    .expect(effs == [] and st.vis == [true, true, true] and safe)

  // Pinned follows M on resize and refresh; unpinned clamps without changing the intent.
  run pin_run = initWith(20, 300, [0])
    .then(cmdA("resize", { ...NI, w: 200 }))
    .expect(st.off == 600 and st.pin and safe)
    .then(cmdA("wheel", whl(100, 50, 599, 0)))
    .expect(st.off == 1 and not(st.pin) and safe)
    .then(cmdA("wheel", whl(100, 50, -599, 0)))
    .expect(st.off == 600 and st.pin and safe)
    .then(cmdA("start", NI))
    .expect(st.off == 0 and not(st.pin))
    .then(cmdA("resize", { ...NI, w: 300 }))
    .expect(st.off == 0 and not(st.pin) and safe)
    .then(cmdA("refresh", { ...NI, n: 2, labels: [0] }))
    .expect(st.off == 0 and maxScroll(st.n, st.w) == 0 and safe)
    .then(cmdA("latest", NI))
    .expect(st.pin and st.off == 0 and safe)

  // Same-frame A to B transition and dedup, dismissal on leave and on a stale slot.
  run hover_run = initWith(20, 300, [0, 1])
    .then(cmdA("move", at(100, 50)))
    .expect(st.hov == { has: true, idx: 13 } and effs == [ev0(0, 1, 13)] and not(cons) and safe)
    .then(cmdA("move", at(100, 50)))
    .expect(effs == [] and safe)
    .then(cmdA("move", at(300, 50)))
    .expect(st.hov == { has: true, idx: 18 } and effs == [ev0(0, 1, 18)] and safe)
    .then(cmdA("move", at(349, 50)))
    .expect(st.hov == NOHOV and effs == [ev0(0, 0, 0)] and safe)
    .then(cmdA("move", at(300, 50)))
    .then(cmdA("leave", NI))
    .expect(st.hov == NOHOV and effs == [ev0(0, 0, 0)] and safe)
    .then(cmdA("move", at(100, 50)))
    .expect(st.hov == { has: true, idx: 13 } and safe)
    .then(cmdA("refresh", { ...NI, n: 21, labels: [0, 1] }))
    .expect(st.hov == { has: true, idx: 13 } and effs == [] and safe)
    .then(cmdA("resize", { ...NI, w: 200 }))
    .expect(st.hov == NOHOV and effs == [ev0(0, 0, 0)] and safe)
    .then(cmdA("move", at(100, 50)))
    .then(cmdA("start", NI))
    .expect(st.hov == NOHOV and effs == [ev0(0, 0, 0)] and cons and safe)

  // Release on the same bucket without pan clicks once; a pan, a return after a drag and
  // a different bucket do not; a legend press toggles on the same entry only.
  run click_run = initWith(20, 300, [0, 1])
    .then(cmdA("down", at(100, 50)))
    .expect(st.cp.act and st.cp.click and st.cp.cidx == 13 and cons and safe)
    .then(cmdA("drag", at(101, 50)))
    .expect(st.off == 500 and cons and safe)
    .then(cmdA("up", at(101, 50)))
    .expect(effs == [ev0(2, 13, 0)] and not(st.cp.act) and cons and safe)
    .then(cmdA("down", at(100, 50)))
    .then(cmdA("drag", at(120, 50)))
    .expect(st.cp.latched and st.off == 480 and safe)
    .then(cmdA("drag", at(100, 50)))
    .then(cmdA("up", at(100, 50)))
    .expect(effs == [] and not(st.cp.act) and safe)
    .then(cmdA("down", at(100, 50)))
    .then(cmdA("up", at(140, 50)))
    .expect(effs == [] and safe)
    .then(cmdA("down", at(10, 190)))
    .expect(st.press == { has: true, idx: 0 } and cons and safe)
    .then(cmdA("up", at(10, 190)))
    .expect(effs == [ev0(1, 0, 0)] and st.vis == [false, true] and safe)
    .then(cmdA("down", at(10, 190)))
    .then(cmdA("up", at(60, 190)))
    .expect(effs == [] and st.vis == [false, true] and safe)

  // From 0, dragging 100 to 140 to 180 emits -1 only on the second move; the right edge,
  // reversal and landing from the interior behave as specified.
  run edge_run = initWith(20, 300, [0])
    .then(cmdA("start", NI))
    .then(cmdA("down", at(100, 50)))
    .then(cmdA("drag", at(140, 50)))
    .expect(effs == [] and st.cp.acc == -40 and st.off == 0 and safe)
    .then(cmdA("drag", at(180, 50)))
    .expect(effs == [ev0(3, -1, 0)] and st.cp.acc == 0 and safe)
    .then(cmdA("drag", at(150, 50)))
    .expect(effs == [] and st.off == 30 and st.cp.acc == 0 and safe)
    .then(cmdA("up", at(150, 50)))
    .then(cmdA("latest", NI))
    .then(cmdA("down", at(100, 50)))
    .then(cmdA("drag", at(40, 50)))
    .expect(effs == [] and st.cp.acc == 60 and st.off == 500 and safe)
    .then(cmdA("drag", at(60, 50)))
    .expect(st.cp.acc == 0 and st.off == 480 and safe)
    .then(cmdA("drag", at(0, 50)))
    .expect(effs == [] and st.off == 500 and st.cp.acc == 0 and safe)
    .then(cmdA("drag", at(-100, 50)))
    .expect(effs == [ev0(3, 1, 0)] and st.cp.acc == 0 and safe)

  // Cancellation ends capture, press and hover; a stale release never clicks.
  run cancel_run = initWith(20, 300, [0, 1])
    .then(cmdA("down", at(100, 50)))
    .then(cmdA("cancel", NI))
    .expect(not(st.cp.act) and not(st.cp.click) and st.hov == NOHOV and effs == [] and safe)
    .then(cmdA("up", at(100, 50)))
    .expect(effs == [] and not(cons) and safe)
    .then(cmdA("move", at(100, 50)))
    .then(cmdA("cancel", NI))
    .expect(st.hov == NOHOV and effs == [ev0(0, 0, 0)] and safe)
    .then(cmdA("down", at(10, 190)))
    .then(cmdA("cancel", NI))
    .expect(not(st.press.has) and safe)
    .then(cmdA("up", at(10, 190)))
    .expect(effs == [] and st.vis == [true, true] and safe)
    .then(cmdA("down", at(100, 50)))
    .then(cmdA("move", at(100, 50)))
    .expect(not(st.cp.act) and st.hov.has and safe)

  // Panel: the bridge keeps the hover, a panel press pans and never clicks, overflow
  // wheel scrolls the panel first (clamped), elsewhere the hover dismisses.
  run tooltip_run = initWith(20, 300, [0, 1])
    .then(cmdA("move", at(200, 60)))
    .expect(st.hov == { has: true, idx: 16 } and safe)
    .then(cmdA("move", at(90, 50)))
    .expect(st.hov == { has: true, idx: 16 } and effs == [] and safe)
    .then(cmdA("move", at(120, 50)))
    .expect(st.hov == { has: true, idx: 16 } and effs == [] and safe)
    .then(cmdA("wheel", whl(120, 50, 0, -5)))
    .expect(st.trav == 5 and cons and st.off == 500 and safe)
    .then(cmdA("wheel", whl(120, 50, 0, -50)))
    .expect(st.trav == 20 and cons and safe)
    .then(cmdA("wheel", whl(120, 50, 0, 50)))
    .expect(st.trav == 0 and cons and safe)
    .then(cmdA("wheel", whl(120, 50, 0, 0)))
    .expect(not(cons) and st.off == 500 and safe)
    .then(cmdA("down", at(120, 50)))
    .expect(st.cp.act and not(st.cp.click) and st.hov == NOHOV and effs == [ev0(0, 0, 0)] and cons and safe)
    .then(cmdA("drag", at(160, 50)))
    .expect(st.cp.latched and st.off == 460 and safe)
    .then(cmdA("up", at(160, 50)))
    .expect(effs == [] and not(st.cp.act) and safe)
    .then(cmdA("move", at(300, 50)))
    .then(cmdA("move", at(300, 190)))
    .expect(st.hov == NOHOV and effs == [ev0(0, 0, 0)] and safe)

  // WholePanel overflow: the travel limit is 35 and a bucket transition resets it.
  run whole_run = initMode(20, 300, [0, 1], 2)
    .then(cmdA("move", at(200, 60)))
    .expect(st.hov == { has: true, idx: 16 } and st.mode == 2 and safe)
    .then(cmdA("wheel", whl(120, 50, 0, -50)))
    .expect(st.trav == 35 and cons and st.off == 500 and safe)
    .then(cmdA("wheel", whl(120, 50, 0, -1)))
    .expect(st.trav == 35 and cons and safe)
    .then(cmdA("wheel", whl(120, 50, 0, 100)))
    .expect(st.trav == 0 and cons and safe)
    .then(cmdA("wheel", whl(120, 50, 0, -20)))
    .expect(st.trav == 20 and cons and safe)
    .then(cmdA("move", at(300, 60)))
    .expect(st.hov == { has: true, idx: 18 } and st.trav == 0 and effs == [ev0(0, 1, 18)] and safe)

  // A panel that fits never captures the wheel, and it occludes the plot behind it.
  run none_run = initMode(20, 300, [0, 1], 0)
    .then(cmdA("move", at(200, 60)))
    .expect(st.hov == { has: true, idx: 16 } and st.mode == 0 and safe)
    .then(cmdA("wheel", whl(120, 50, 0, -10)))
    .expect(not(cons) and st.trav == 0 and st.off == 500 and safe)
    .then(cmdA("wheel", whl(120, 50, 60, 0)))
    .expect(not(cons) and st.off == 500 and st.hov.has and safe)

  // A resize to the same width changes nothing (a pending press survives); a real one
  // cancels the click of the press and the pinned viewport follows the new extent.
  run resize_run = initWith(20, 300, [0, 1])
    .then(cmdA("down", at(100, 50)))
    .expect(st.cp.act and st.cp.click and safe)
    .then(cmdA("resize", { ...NI, w: 300 }))
    .expect(st.cp.act and st.cp.click and effs == [] and not(cons) and safe)
    .then(cmdA("resize", { ...NI, w: 200 }))
    .expect(st.cp.act and not(st.cp.click) and st.off == 600 and st.pin and safe)
    .then(cmdA("up", at(100, 50)))
    .expect(effs == [] and not(st.cp.act) and cons and safe)
}
