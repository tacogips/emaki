// Bounded, implementation-independent model of the emaki_strip reducer.
//
// Values are small unbounded integers: full-width saturation, signed i64
// extremes and allocator behavior are covered by the native Odin tests and
// Strip.lean, not here. The model is a plain scan over lists and restates
// design.md; it shares no code with the Odin implementation.
//
// Encodings (matched by odin/strip/replay):
//   center: 0 Never, 1 Always, 2 OnOverflow.
//   spec: { fixed, a, b }: Fixed a pixels, or Proportion a/b.
//   ops: insert close focusStep focusCol paneStep swap cycle maxToggle
//        consume expel center overview setCam open (plus "init").
//   status: 0 Ok, 1 Duplicate_Pane (insert of an existing pane; no change).
//   ev.k: 0 Layout, 1 Focus(col, has, pane), 2 Camera(x), 3 Mode(zoom, 0 =
//         Normal), 4 Removed(pane). Events appear in increasing k.
//
// Every post-state records the op, all of its inputs (including the viewport
// of that step), a witness copy of the pre-state, the ordered events and the
// geometry at the step's viewport, so `safe` is a predicate over one state.
module strip {
  type Spec = { fixed: bool, a: int, b: int }
  type Col = { ids: List[int], act: int, spec: Spec, mx: bool }
  type St = {
    cols: List[Col],
    focus: int,
    cam: int,
    center: int,
    ov: bool,
    zoom: int,
    gap: int,
    minw: int,
  }
  type In = { pane: int, spec: Spec, step: int, idx: int, cam: int, zoom: int, center: int, right: bool, vp: int }
  type Ev = { k: int, col: int, has: bool, pane: int, x: int, zoom: int }
  type Geo = {
    widths: List[int],
    lefts: List[int],
    rights: List[int],
    total: int,
    vis: List[int],
    ext: int,
    ovpos: int,
    ovvis: List[int],
  }

  var op: str
  var inp: In
  var st: St
  var pre: St
  var evs: List[Ev]
  var geo: Geo
  var status: int

  // ----- constants and constructors -----

  pure def fx(px: int): Spec = { fixed: true, a: px, b: 0 }
  pure def pr(n: int, d: int): Spec = { fixed: false, a: n, b: d }
  pure val NI: In = { pane: 0, spec: fx(0), step: 0, idx: 0, cam: 0, zoom: 0, center: 0, right: false, vp: 0 }
  pure val NOGEO: Geo = { widths: [], lefts: [], rights: [], total: 0, vis: [], ext: 0, ovpos: 0, ovvis: [] }
  pure val evLayout: Ev = { k: 0, col: 0, has: false, pane: 0, x: 0, zoom: 0 }
  pure def evFocus(c: int, h: bool, p: int): Ev = { k: 1, col: c, has: h, pane: p, x: 0, zoom: 0 }
  pure def evCam(x: int): Ev = { k: 2, col: 0, has: false, pane: 0, x: x, zoom: 0 }
  pure def evMode(z: int): Ev = { k: 3, col: 0, has: false, pane: 0, x: 0, zoom: z }
  pure def evRemoved(p: int): Ev = { k: 4, col: 0, has: false, pane: p, x: 0, zoom: 0 }

  pure def inI(p: int, w: int, v: int): In = { ...NI, pane: p, spec: fx(w), vp: v }
  pure def vI(v: int): In = { ...NI, vp: v }

  // ----- arithmetic and list helpers -----

  pure def minI(a: int, b: int): int = if (a < b) a else b
  pure def maxI(a: int, b: int): int = if (a > b) a else b
  pure def clampI(x: int, lo: int, hi: int): int = maxI(lo, minI(x, hi))

  pure def flat(cols: List[Col]): List[int] = cols.foldl([], (acc, c) => acc.concat(c.ids))
  pure def countOf(l: List[int], x: int): int = length(l.select(y => y == x))
  pure def hasId(l: List[int], x: int): bool = countOf(l, x) > 0
  pure def sameBag(a: List[int], b: List[int]): bool =
    length(a) == length(b) and a.foldl(true, (ok, x) => ok and countOf(a, x) == countOf(b, x))
  pure def posOf(l: List[int], x: int): int = {
    val r = range(0, length(l)).select(j => l.nth(j) == x)
    if (length(r) == 0) 0 - 1 else r.head()
  }
  pure def colOf(cols: List[Col], p: int): int = {
    val r = range(0, length(cols)).select(i => hasId(cols.nth(i).ids, p))
    if (length(r) == 0) 0 - 1 else r.head()
  }
  pure def dropAt(l: List[int], j: int): List[int] = l.slice(0, j).concat(l.slice(j + 1, length(l)))
  pure def dropCol(l: List[Col], j: int): List[Col] = l.slice(0, j).concat(l.slice(j + 1, length(l)))

  // ----- geometry -----

  pure def resolve(sp: Spec, vp: int, minw: int): int =
    maxI(minw, if (sp.fixed) sp.a else if (sp.b == 0) vp else (vp * sp.a) / sp.b)
  pure def colW(c: Col, vp: int, minw: int): int =
    if (c.mx) maxI(minw, vp) else resolve(c.spec, vp, minw)
  pure def leftOf(s: St, i: int, vp: int): int =
    range(0, i).foldl(0, (acc, j) => acc + colW(s.cols.nth(j), vp, s.minw) + s.gap)
  pure def rightOf(s: St, i: int, vp: int): int = leftOf(s, i, vp) + colW(s.cols.nth(i), vp, s.minw)
  pure def totalW(s: St, vp: int): int = leftOf(s, length(s.cols), vp)

  pure def target(center: int, l: int, r: int, vp: int, x: int): int = {
    val w = maxI(0, r - l)
    val centered = maxI(0, l - (vp - w) / 2)
    if (w >= vp) l
    else if (center == 1) centered
    else if (center == 2) (if (l < x or r > x + vp) centered else x)
    else (if (l < x) l else if (r > x + vp) maxI(0, r - vp) else x)
  }

  pure def visIdx(s: St, vp: int, a: int, b: int): List[int] =
    if (a >= b) []
    else range(0, length(s.cols)).select(i =>
      leftOf(s, i, vp) < rightOf(s, i, vp) and leftOf(s, i, vp) < b and a < rightOf(s, i, vp))

  pure def geoOf(s: St, vp: int): Geo = {
    val n = length(s.cols)
    val ext = if (s.ov) (100 * vp) / s.zoom else 0
    val pos = minI(maxI(0, s.cam - maxI(0, ext - vp) / 2), maxI(0, totalW(s, vp) - ext))
    {
      widths: range(0, n).foldl([], (acc, i) => acc.append(colW(s.cols.nth(i), vp, s.minw))),
      lefts: range(0, n).foldl([], (acc, i) => acc.append(leftOf(s, i, vp))),
      rights: range(0, n).foldl([], (acc, i) => acc.append(rightOf(s, i, vp))),
      total: totalW(s, vp),
      vis: visIdx(s, vp, s.cam, s.cam + vp),
      ext: ext,
      ovpos: if (s.ov) pos else 0,
      ovvis: if (s.ov) visIdx(s, vp, pos, pos + ext) else [],
    }
  }

  pure def fpOf(s: St): { has: bool, pane: int } =
    if (length(s.cols) == 0) { has: false, pane: 0 }
    else { has: true, pane: s.cols.nth(s.focus).ids.nth(s.cols.nth(s.focus).act) }

  // ----- local effects (one pure function per command) -----

  pure def doInsert(s: St, p: int, sp: Spec): St = {
    val n = length(s.cols)
    val pos = if (n == 0) 0 else s.focus + 1
    val c = { ids: [p], act: 0, spec: sp, mx: false }
    { ...s, cols: s.cols.slice(0, pos).append(c).concat(s.cols.slice(pos, n)), focus: pos }
  }

  pure def doClose(s: St, p: int): St = {
    val ci = colOf(s.cols, p)
    if (ci < 0) s
    else {
      val c = s.cols.nth(ci)
      val j = posOf(c.ids, p)
      if (length(c.ids) == 1) {
        val nc = dropCol(s.cols, ci)
        val f = minI(if (ci < s.focus) s.focus - 1 else s.focus, length(nc) - 1)
        { ...s, cols: nc, focus: if (length(nc) == 0) 0 else f }
      } else {
        val nids = dropAt(c.ids, j)
        val a = minI(c.act - (if (j < c.act) 1 else 0), length(nids) - 1)
        { ...s, cols: s.cols.replaceAt(ci, { ...c, ids: nids, act: a }) }
      }
    }
  }

  pure def doFocusStep(s: St, d: int): St =
    if (length(s.cols) == 0) s else { ...s, focus: clampI(s.focus + d, 0, length(s.cols) - 1) }

  pure def doFocusCol(s: St, i: int): St =
    if (length(s.cols) == 0) s else { ...s, focus: minI(i, length(s.cols) - 1) }

  pure def doPaneStep(s: St, d: int): St =
    if (length(s.cols) == 0) s
    else {
      val c = s.cols.nth(s.focus)
      { ...s, cols: s.cols.replaceAt(s.focus, { ...c, act: clampI(c.act + d, 0, length(c.ids) - 1) }) }
    }

  pure def doSwap(s: St, right: bool): St = {
    val n = length(s.cols)
    val o = if (right) s.focus + 1 else s.focus - 1
    if (n == 0 or o < 0 or o >= n) s
    else {
      ...s,
      cols: s.cols.replaceAt(s.focus, s.cols.nth(o)).replaceAt(o, s.cols.nth(s.focus)),
      focus: o,
    }
  }

  pure def nextSpec(sp: Spec): Spec =
    if (not(sp.fixed) and sp.b != 0 and sp.a * 3 == sp.b) pr(1, 2)
    else if (not(sp.fixed) and sp.b != 0 and sp.a * 2 == sp.b) pr(2, 3)
    else if (not(sp.fixed) and sp.b != 0 and sp.a * 3 == sp.b * 2) pr(1, 1)
    else pr(1, 3)

  pure def doCycle(s: St): St =
    if (length(s.cols) == 0) s
    else {
      val c = s.cols.nth(s.focus)
      { ...s, cols: s.cols.replaceAt(s.focus, { ...c, spec: nextSpec(c.spec), mx: false }) }
    }

  pure def doMax(s: St): St =
    if (length(s.cols) == 0) s
    else {
      val c = s.cols.nth(s.focus)
      { ...s, cols: s.cols.replaceAt(s.focus, { ...c, mx: not(c.mx) }) }
    }

  pure def doConsume(s: St): St = {
    val n = length(s.cols)
    if (n == 0 or s.focus + 1 >= n) s
    else {
      val dest = s.cols.nth(s.focus)
      val donor = s.cols.nth(s.focus + 1)
      val joinedId = donor.ids.head()
      val rest = donor.ids.tail()
      val withDest = s.cols.replaceAt(s.focus, { ...dest, ids: dest.ids.append(joinedId), act: length(dest.ids) })
      if (length(rest) == 0) { ...s, cols: dropCol(withDest, s.focus + 1) }
      else {
        val a = minI(donor.act - (if (0 < donor.act) 1 else 0), length(rest) - 1)
        { ...s, cols: withDest.replaceAt(s.focus + 1, { ...donor, ids: rest, act: a }) }
      }
    }
  }

  pure def doExpel(s: St): St =
    if (length(s.cols) == 0) s
    else {
      val c = s.cols.nth(s.focus)
      if (length(c.ids) < 2) s
      else {
        val p = c.ids.nth(c.act)
        val nids = dropAt(c.ids, c.act)
        val src = { ...c, ids: nids, act: minI(c.act, length(nids) - 1) }
        val fresh = { ids: [p], act: 0, spec: c.spec, mx: false }
        val cols1 = s.cols.replaceAt(s.focus, src)
        {
          ...s,
          cols: cols1.slice(0, s.focus + 1).append(fresh).concat(cols1.slice(s.focus + 1, length(cols1))),
          focus: s.focus + 1,
        }
      }
    }

  pure def doOverview(s: St, z: int): St =
    if (s.ov) { ...s, ov: false, zoom: 0 } else { ...s, ov: true, zoom: clampI(z, 20, 100) }

  pure def doSetCam(s: St, x: int, vp: int): St =
    { ...s, cam: minI(x, maxI(0, totalW(s, vp) - vp)) }

  pure def doOpen(s: St, p: int, sp: Spec): St = {
    val ci = colOf(s.cols, p)
    if (ci < 0) doInsert(s, p, sp)
    else {
      val c = s.cols.nth(ci)
      { ...s, focus: ci, cols: s.cols.replaceAt(ci, { ...c, act: posOf(c.ids, p) }) }
    }
  }

  // Camera rule: runs after every successful command except overview and
  // manual pan; an empty strip always resets to zero.
  pure def recenter(e: St, o: str, vp: int): St =
    if (length(e.cols) == 0) { ...e, cam: 0 }
    else if (o == "overview" or o == "setCam") e
    else {
      val l = leftOf(e, e.focus, vp)
      val r = rightOf(e, e.focus, vp)
      { ...e, cam: target(e.center, l, r, vp, e.cam) }
    }

  pure def reduce(s: St, o: str, i: In): St = {
    val e =
      if (o == "insert") doInsert(s, i.pane, i.spec)
      else if (o == "close") doClose(s, i.pane)
      else if (o == "focusStep") doFocusStep(s, i.step)
      else if (o == "focusCol") doFocusCol(s, i.idx)
      else if (o == "paneStep") doPaneStep(s, i.step)
      else if (o == "swap") doSwap(s, i.right)
      else if (o == "cycle") doCycle(s)
      else if (o == "maxToggle") doMax(s)
      else if (o == "consume") doConsume(s)
      else if (o == "expel") doExpel(s)
      else if (o == "center") { ...s, center: i.center }
      else if (o == "overview") doOverview(s, i.zoom)
      else if (o == "setCam") doSetCam(s, i.cam, i.vp)
      else if (o == "open") doOpen(s, i.pane, i.spec)
      else s
    recenter(e, o, i.vp)
  }

  // Events come from the committed difference only.
  pure def eventsOf(o: str, p: int, b: St, a: St): List[Ev] = {
    val fb = fpOf(b)
    val fa = fpOf(a)
    val l = if (b.cols != a.cols) [evLayout] else []
    val f = if (b.focus != a.focus or fb != fa) [evFocus(a.focus, fa.has, fa.pane)] else []
    val c = if (b.cam != a.cam) [evCam(a.cam)] else []
    val m = if (b.ov != a.ov or b.zoom != a.zoom) [evMode(a.zoom)] else []
    val r = if (o == "close" and countOf(flat(b.cols), p) > countOf(flat(a.cols), p)) [evRemoved(p)] else []
    l.concat(f).concat(c).concat(m).concat(r)
  }

  pure def rejects(s: St, o: str, i: In): bool = o == "insert" and hasId(flat(s.cols), i.pane)

  // ----- actions -----

  action initWith(g: int, m: int, c: int): bool = {
    val s0: St = { cols: [], focus: 0, cam: 0, center: c, ov: false, zoom: 0, gap: g, minw: m }
    all {
      op' = "init",
      inp' = NI,
      st' = s0,
      pre' = s0,
      evs' = [],
      geo' = geoOf(s0, 0),
      status' = 0,
    }
  }

  action init = {
    nondet g = Set(0, 3).oneOf()
    nondet m = Set(1, 2).oneOf()
    nondet c = Set(0, 1, 2).oneOf()
    initWith(g, m, c)
  }

  action cmdA(o: str, i: In): bool = any {
    all {
      rejects(st, o, i),
      op' = o,
      inp' = i,
      pre' = st,
      st' = st,
      evs' = [],
      geo' = geoOf(st, i.vp),
      status' = 1,
    },
    all {
      not(rejects(st, o, i)),
      op' = o,
      inp' = i,
      pre' = st,
      st' = reduce(st, o, i),
      evs' = eventsOf(o, i.pane, st, reduce(st, o, i)),
      geo' = geoOf(reduce(st, o, i), i.vp),
      status' = 0,
    },
  }

  pure val OPS = Set(
    "insert", "close", "focusStep", "focusCol", "paneStep", "swap", "cycle",
    "maxToggle", "consume", "expel", "center", "overview", "setCam", "open"
  )
  pure val SPECS = Set(fx(100), fx(150), fx(0), pr(1, 3), pr(1, 2), pr(2, 3), pr(1, 1), pr(2, 6), pr(5, 0), pr(0, 0))

  action step = {
    nondet o = OPS.oneOf()
    nondet p = Set(0, 1, 2, 3, 4, 5).oneOf()
    nondet sp = SPECS.oneOf()
    nondet d = Set(-100, -2, -1, 0, 1, 2, 100).oneOf()
    nondet ix = Set(0, 1, 2, 3, 100).oneOf()
    nondet x = Set(0, 50, 100, 300, 1000).oneOf()
    nondet z = Set(0, 20, 45, 100, 150).oneOf()
    nondet c = Set(0, 1, 2).oneOf()
    nondet r = Set(true, false).oneOf()
    nondet v = Set(0, 1, 100, 150, 200, 300).oneOf()
    cmdA(o, { pane: p, spec: sp, step: d, idx: ix, cam: x, zoom: z, center: c, right: r, vp: v })
  }

  // ----- safe invariant (independent restatements over one state) -----

  val structOk: bool = and {
    st.cols.foldl(true, (ok, c) => ok and length(c.ids) > 0 and c.act >= 0 and c.act < length(c.ids)),
    if (length(st.cols) == 0) st.focus == 0 and st.cam == 0
    else st.focus >= 0 and st.focus < length(st.cols),
    st.minw > 0,
    st.gap >= 0,
  }

  val uniqueOk: bool = flat(st.cols).foldl(true, (ok, x) => ok and countOf(flat(st.cols), x) == 1)

  val zoomOk: bool = if (st.ov) st.zoom >= 20 and st.zoom <= 100 else st.zoom == 0

  val configOk: bool = st.gap == pre.gap and st.minw == pre.minw

  // Panes are added only by a fresh insertion and removed only by an actual close.
  val conservationOk: bool = {
    val b = flat(pre.cols)
    val a = flat(st.cols)
    if (status == 1) st == pre
    else if (op == "insert") not(hasId(b, inp.pane)) and sameBag(a, b.append(inp.pane))
    else if (op == "open") (if (hasId(b, inp.pane)) sameBag(a, b) else sameBag(a, b.append(inp.pane)))
    else if (op == "close") (if (hasId(b, inp.pane)) sameBag(a.append(inp.pane), b) else sameBag(a, b))
    else sameBag(a, b)
  }

  pure def countK(es: List[Ev], k: int): int = length(es.select(e => e.k == k))

  val eventsOk: bool = {
    val fp = fpOf(st)
    val ordered =
      if (length(evs) < 2) true
      else range(1, length(evs)).foldl(true, (ok, i) => ok and evs.nth(i - 1).k < evs.nth(i).k)
    val removedNow = op == "close" and countOf(flat(pre.cols), inp.pane) > countOf(flat(st.cols), inp.pane)
    if (status == 1 or op == "init") evs == []
    else and {
      ordered,
      countK(evs, 0) == (if (pre.cols != st.cols) 1 else 0),
      countK(evs, 1) == (if (pre.focus != st.focus or fpOf(pre) != fp) 1 else 0),
      countK(evs, 2) == (if (pre.cam != st.cam) 1 else 0),
      countK(evs, 3) == (if (pre.ov != st.ov or pre.zoom != st.zoom) 1 else 0),
      countK(evs, 4) == (if (removedNow) 1 else 0),
      evs.select(e => e.k == 1).foldl(true, (ok, e) => ok and e.col == st.focus and e.has == fp.has and e.pane == fp.pane),
      evs.select(e => e.k == 2).foldl(true, (ok, e) => ok and e.x == st.cam),
      evs.select(e => e.k == 3).foldl(true, (ok, e) => ok and e.zoom == st.zoom),
      evs.select(e => e.k == 4).foldl(true, (ok, e) => ok and e.pane == inp.pane),
    }
  }

  // Automatic targets contain a fitting focused span; manual pan is capped;
  // overview toggling preserves camera, focus and layout.
  val cameraOk: bool =
    if (status == 1 or op == "init") true
    else if (op == "setCam") st.cam == minI(inp.cam, maxI(0, totalW(pre, inp.vp) - inp.vp))
    else if (op == "overview") st.cam == pre.cam and st.focus == pre.focus and st.cols == pre.cols
    else if (length(st.cols) == 0) st.cam == 0
    else {
      val l = leftOf(st, st.focus, inp.vp)
      val r = rightOf(st, st.focus, inp.vp)
      if (r - l <= inp.vp) st.cam <= l and r <= st.cam + inp.vp else st.cam == l
    }

  val statusOk: bool =
    status == 0 or (status == 1 and op == "insert" and hasId(flat(pre.cols), inp.pane))

  val safe: bool = and {
    structOk,
    uniqueOk,
    zoomOk,
    configOk,
    conservationOk,
    eventsOk,
    cameraOk,
    statusOk,
  }

  // ----- named runs -----

  run duplicateTest = initWith(0, 1, 0)
    .then(cmdA("insert", inI(1, 100, 200)))
    .then(cmdA("insert", inI(1, 50, 200)))
    .expect(status == 1 and evs == [] and length(st.cols) == 1 and st == pre)
    .then(cmdA("open", inI(1, 50, 200)))
    .expect(status == 0 and evs == [] and length(st.cols) == 1)
    .then(cmdA("insert", inI(2, 50, 200)))
    .expect(evs == [evLayout, evFocus(1, true, 2)] and st.focus == 1 and safe)

  // Consuming B from [B,C,D] with C active keeps C active (Rust selects D).
  run donorTest = initWith(0, 1, 0)
    .then(cmdA("insert", inI(1, 100, 1000)))
    .then(cmdA("insert", inI(2, 100, 1000)))
    .then(cmdA("insert", inI(3, 100, 1000)))
    .then(cmdA("focusCol", { ...vI(1000), idx: 0 }))
    .then(cmdA("consume", vI(1000)))
    .then(cmdA("consume", vI(1000)))
    .then(cmdA("paneStep", { ...vI(1000), step: -1 }))
    .then(cmdA("insert", inI(0, 100, 1000)))
    .then(cmdA("swap", { ...vI(1000), right: false }))
    .expect(
      st.cols == [
        { ids: [0], act: 0, spec: fx(100), mx: false },
        { ids: [1, 2, 3], act: 1, spec: fx(100), mx: false },
      ] and st.focus == 0
    )
    .then(cmdA("consume", vI(1000)))
    .expect(
      st.cols == [
        { ids: [0, 1], act: 1, spec: fx(100), mx: false },
        { ids: [2, 3], act: 0, spec: fx(100), mx: false },
      ] and st.focus == 0 and evs == [evLayout, evFocus(0, true, 1)] and safe
    )
    .then(cmdA("expel", vI(1000)))
    .expect(
      st.cols == [
        { ids: [0], act: 0, spec: fx(100), mx: false },
        { ids: [1], act: 0, spec: fx(100), mx: false },
        { ids: [2, 3], act: 0, spec: fx(100), mx: false },
      ] and st.focus == 1 and evs == [evLayout, evFocus(1, true, 1)] and safe
    )

  run closeLastTest = initWith(0, 1, 0)
    .then(cmdA("insert", inI(1, 300, 100)))
    .then(cmdA("setCam", { ...vI(100), cam: 150 }))
    .expect(st.cam == 150 and evs == [evCam(150)])
    .then(cmdA("close", { ...vI(100), pane: 1 }))
    .expect(
      st.cam == 0 and length(st.cols) == 0 and st.focus == 0 and
      evs == [evLayout, evFocus(0, false, 0), evCam(0), evRemoved(1)] and safe
    )

  run overviewTest = initWith(0, 1, 0)
    .then(cmdA("insert", inI(0, 600, 1200)))
    .then(cmdA("insert", inI(1, 600, 1200)))
    .then(cmdA("insert", inI(2, 600, 1200)))
    .then(cmdA("focusCol", { ...vI(1200), idx: 0 }))
    .expect(st.cam == 0 and st.focus == 0)
    .then(cmdA("overview", { ...vI(1200), zoom: 45 }))
    .expect(st.ov and st.zoom == 45 and evs == [evMode(45)] and geo.ext == 2666 and st.cam == 0)
    .then(cmdA("overview", { ...vI(1200), zoom: 45 }))
    .expect(not(st.ov) and evs == [evMode(0)])
    .then(cmdA("focusCol", { ...vI(1200), idx: 2 }))
    .expect(st.cam == 600 and evs == [evFocus(2, true, 2), evCam(600)] and geo.vis == [1, 2] and safe)

  run resizeTest = initWith(8, 1, 0)
    .then(cmdA("insert", { ...inI(0, 0, 1), spec: pr(1, 2) }))
    .then(cmdA("insert", { ...inI(1, 0, 1), spec: pr(1, 2) }))
    .then(cmdA("insert", { ...inI(2, 0, 1), spec: pr(1, 2) }))
    .then(cmdA("insert", { ...inI(3, 0, 1), spec: pr(1, 2) }))
    .expect(st.cam == 27 and st.focus == 3)
    .then(cmdA("focusCol", { ...vI(1200), idx: 3 }))
    .expect(st.cam == 1224 and evs == [evCam(1224)] and safe)
    .then(cmdA("focusCol", { ...vI(800), idx: 3 }))
    .expect(st.cam == 1224 and evs == [] and safe)

  run eventsTest = initWith(0, 1, 0)
    .then(cmdA("insert", inI(0, 100, 100)))
    .expect(evs == [evLayout, evFocus(0, true, 0)])
    .then(cmdA("insert", inI(1, 100, 100)))
    .expect(evs == [evLayout, evFocus(1, true, 1), evCam(100)])
    .then(cmdA("close", { ...vI(100), pane: 1 }))
    .expect(evs == [evLayout, evFocus(0, true, 0), evCam(0), evRemoved(1)])
    .then(cmdA("close", { ...vI(100), pane: 9 }))
    .expect(evs == [] and status == 0)
    .then(cmdA("focusCol", { ...vI(100), idx: 0 }))
    .expect(evs == [])
    .then(cmdA("focusStep", { ...vI(100), step: 5 }))
    .expect(evs == [])
    .then(cmdA("center", { ...vI(100), center: 1 }))
    .expect(evs == [] and st.center == 1)
    .then(cmdA("cycle", vI(100)))
    .expect(evs == [evLayout] and st.cols.nth(0).spec == pr(1, 3))
    .then(cmdA("maxToggle", vI(100)))
    .expect(evs == [evLayout] and st.cols.nth(0).mx)
    .then(cmdA("overview", { ...vI(100), zoom: 45 }))
    .expect(evs == [evMode(45)])
    .then(cmdA("overview", { ...vI(100), zoom: 45 }))
    .expect(evs == [evMode(0)] and safe)
}
