// Bounded, implementation-independent model of the page catalog gesture
// (odin/page_catalog/gesture.odin). Written from design.md; it shares no code
// with the Odin package. odin/page_catalog/replay drives the real package.
//
// The geometry is a finite fixture with exact integer rectangles and exact
// fractions (sample = floor(10000 * (v - lo) / (hi - lo)) with the clamp
// decided by comparing before subtracting). Two frames give two different
// rectangles for the same page:
//   frame 1: width 300, height 400, scroll 0,  card 120, gap 8 (two columns)
//     page 4 [0,120]x[0,160]   page 5 [128,248]x[0,160]   page 6 [0,120]x[168,328]
//   frame 2: width 300, height 400, scroll 80, card 120, gap 0 (two columns)
//     page 4 [0,120]x[-80,80]  page 5 [120,240]x[-80,80]  page 6 [0,120]x[80,240]
// Documents: 0 revision 1 pages [4,7); 1 revision 2 pages [4,7) (a
// same-size replacement); 2 revision 3 pages [6,6) (empty); 3 is malformed
// (accepted only as an input, never installed). Page ids are absolute, so the
// base is nonzero and the last row of a three page range is partial.
//
// Points (viewport coordinates): 0 (60,40) 1 (125,40) 2 (180,40) 3 (120,40)
// 4 (500,500) outside, 5 invalid (NaN tag), 6 (60,248) 7 (60,120).
//
// Every post-state records the op (initially "init"), ALL inputs of the step
// (unused ones canonical zero), the previous owner state `pre`, the owner
// state, the outcome (kind 0 none, 1 activate, 2 lasso done, 3 cancelled,
// 4 overflow, 5 invalid; why 0 none 1 escape 2 document 3 mode 4 stale frame
// 6 storage full 8 bad document 9 bad mode 10 bad layout 11 document mismatch
// 12 bad aspect count 13 bad point) and the history of pointer terminal
// serials. Serial tags: 0 current, 1 stale (serial - 1), 2 bogus (serial + 7).
// Serial exhaustion and unbound owners are not modeled (native tests).
module gesture {
  type Pt = { x: int, y: int }
  type R = { l: int, t: int, r: int, b: int }
  type Out = { k: int, page: int, serial: int, why: int, pts: List[Pt] }
  type Own = {
    mode: int, doc: int, serial: int, active: bool, cser: int, cpage: int,
    cframe: int, crect: R, samples: List[Pt], cap: int
  }
  type In = { tag: int, pt: int, fr: int, lay: int, asp: int, doc: int, foc: int, mode: int, cap: int }

  var op: str
  var inp: In
  var own: Own
  var pre: Own
  var out: Out
  var terms: List[int]

  pure val ZR: R = { l: 0, t: 0, r: 0, b: 0 }
  pure val NI: In = { tag: 0, pt: 0, fr: 0, lay: 0, asp: 0, doc: 0, foc: 0, mode: 0, cap: 0 }
  pure val NONE: Out = { k: 0, page: 0, serial: 0, why: 0, pts: [] }

  pure def imp(a: bool, b: bool): bool = not(a) or b

  // ----- fixtures -----

  pure def lo(d: int): int = if (d == 2) 6 else 4
  pure def hi(d: int): int = if (d == 2) 6 else 7

  pure def px(p: int): int =
    if (p == 0) 60 else if (p == 1) 125 else if (p == 2) 180 else if (p == 3) 120
    else if (p == 4) 500 else if (p == 6) 60 else if (p == 7) 60 else 0
  pure def py(p: int): int =
    if (p == 0) 40 else if (p == 1) 40 else if (p == 2) 40 else if (p == 3) 40
    else if (p == 4) 500 else if (p == 6) 248 else if (p == 7) 120 else 0

  pure def rectOf(fr: int, page: int): R =
    if (fr == 1)
      (if (page == 4) { l: 0, t: 0, r: 120, b: 160 }
       else if (page == 5) { l: 128, t: 0, r: 248, b: 160 }
       else { l: 0, t: 168, r: 120, b: 328 })
    else
      (if (page == 4) { l: 0, t: -80, r: 120, b: 80 }
       else if (page == 5) { l: 120, t: -80, r: 240, b: 80 }
       else { l: 0, t: 80, r: 120, b: 240 })

  // Page hit by point p in frame fr for a three page document, -1 for a miss.
  // Written out by hand from the rectangles above (cell ownership [origin,
  // next), gutters and the dead strip miss, fitted edges are closed).
  pure def hitPage(fr: int, p: int): int =
    if (fr == 1)
      (if (p == 0) 4 else if (p == 2) 5 else if (p == 3) 4 else if (p == 6) 6 else if (p == 7) 4 else -1)
    else
      (if (p == 0) 4 else if (p == 1) 5 else if (p == 2) 5 else if (p == 3) 5 else if (p == 7) 6 else -1)

  pure def axis(v: int, a: int, b: int): int =
    if (v <= a) 0 else if (v >= b) 10000 else ((v - a) * 10000) / (b - a)

  pure def smp(r: R, p: int): Pt = { x: axis(px(p), r.l, r.r), y: axis(py(p), r.t, r.b) }

  pure def inside(r: R, p: int): bool = px(p) >= r.l and px(p) <= r.r and py(p) >= r.t and py(p) <= r.b

  pure def tagSer(o: Own, tag: int): int =
    if (tag == 0) o.serial else if (tag == 1) (if (o.serial > 0) o.serial - 1 else 0) else o.serial + 7

  pure def fresh(m: int, d: int, c: int): Own = {
    mode: m, doc: d, serial: 0, active: false, cser: 0, cpage: 0, cframe: 0,
    crect: ZR, samples: [], cap: c
  }

  pure def idle(o: Own): Own = { ...o, active: false, cser: 0, cpage: 0, cframe: 0, crect: ZR, samples: [] }

  pure def isTerm(u: Out): bool = u.serial > 0 and u.k >= 1 and u.k <= 5

  // ----- actions -----

  action emit(o: str, i: In, n: Own, u: Out): bool = all {
    op' = o,
    inp' = i,
    pre' = own,
    own' = n,
    out' = u,
    terms' = if (isTerm(u)) terms.append(u.serial) else terms,
  }

  action initAt(c: int, m: int, d: int): bool = all {
    op' = "init",
    inp' = { ...NI, cap: c, mode: m, doc: d },
    own' = fresh(m, d, c),
    pre' = fresh(m, d, c),
    out' = NONE,
    terms' = [],
  }

  action init: bool = {
    nondet c = Set(0, 1, 2, 3, 4).oneOf()
    nondet m = Set(0, 1).oneOf()
    nondet d = Set(0, 1, 2).oneOf()
    initAt(c, m, d)
  }

  action doDown(lazy: bool, d: int, fr: int, lay: int, asp: int, p: int): bool = {
    val name = if (lazy) "down_aspect" else "down"
    val i = { ...NI, doc: d, fr: fr, lay: lay, asp: asp, pt: p }
    val o0 = idle(own)
    val bad =
      if (lay == 1) 10
      else if (d != own.doc) 11
      else if (not(lazy) and asp == 1) 12
      else if (p == 5) 13
      else 0
    val page = if (own.doc == 2) -1 else hitPage(fr, p)
    val r = rectOf(fr, page)
    val s = own.serial + 1
    if (bad != 0) emit(name, i, o0, { k: 5, page: 0, serial: 0, why: bad, pts: [] })
    else if (page < 0) emit(name, i, o0, NONE)
    else if (own.mode == 1 and own.cap < 1) emit(name, i, o0, { k: 4, page: 0, serial: 0, why: 6, pts: [] })
    else emit(
      name, i,
      { ...o0, serial: s, active: true, cser: s, cpage: page, cframe: fr, crect: r,
        samples: if (own.mode == 1) [smp(r, p)] else [] },
      { k: 0, page: 0, serial: s, why: 0, pts: [] }
    )
  }

  action doMove(tag: int, p: int): bool = {
    val i = { ...NI, tag: tag, pt: p }
    val c = own.cser
    if (not(own.active) or tagSer(own, tag) != c) emit("move", i, own, NONE)
    else if (p == 5) emit("move", i, idle(own), { k: 5, page: 0, serial: c, why: 13, pts: [] })
    else if (own.mode == 0) emit("move", i, own, NONE)
    else if (own.samples.length() >= own.cap) emit("move", i, idle(own), { k: 4, page: 0, serial: c, why: 6, pts: [] })
    else emit("move", i, { ...own, samples: own.samples.append(smp(own.crect, p)) }, NONE)
  }

  action doUp(tag: int, p: int, fr: int): bool = {
    val i = { ...NI, tag: tag, pt: p, fr: fr }
    val c = own.cser
    if (not(own.active) or tagSer(own, tag) != c) emit("up", i, own, NONE)
    else if (p == 5) emit("up", i, idle(own), { k: 5, page: 0, serial: c, why: 13, pts: [] })
    else if (own.mode == 0 and own.cframe != fr) emit("up", i, idle(own), { k: 3, page: 0, serial: c, why: 4, pts: [] })
    else if (own.mode == 0 and inside(own.crect, p)) emit("up", i, idle(own), { k: 1, page: own.cpage, serial: c, why: 0, pts: [] })
    else if (own.mode == 0) emit("up", i, idle(own), NONE)
    else if (own.samples.length() >= own.cap) emit("up", i, idle(own), { k: 4, page: 0, serial: c, why: 6, pts: [] })
    else emit("up", i, idle(own), { k: 2, page: own.cpage, serial: c, why: 0, pts: own.samples.append(smp(own.crect, p)) })
  }

  action doEnter(d: int, f: int): bool = {
    val i = { ...NI, doc: d, foc: f }
    val ok = d != 3 and d == own.doc and own.mode == 0 and f >= lo(d) and f < hi(d)
    if (ok) emit("enter", i, idle(own), { k: 1, page: f, serial: 0, why: 0, pts: [] })
    else emit("enter", i, own, NONE)
  }

  action doEscape: bool =
    if (own.active) emit("escape", NI, idle(own), { k: 3, page: 0, serial: own.cser, why: 1, pts: [] })
    else emit("escape", NI, own, NONE)

  action doSetDoc(d: int): bool = {
    val i = { ...NI, doc: d }
    if (d == 3) emit("set_doc", i, own, { k: 5, page: 0, serial: 0, why: 8, pts: [] })
    else if (own.active) emit("set_doc", i, { ...idle(own), doc: d }, { k: 3, page: 0, serial: own.cser, why: 2, pts: [] })
    else emit("set_doc", i, { ...own, doc: d }, NONE)
  }

  action doSetMode(m: int): bool = {
    val i = { ...NI, mode: m }
    if (m == 2) emit("set_mode", i, own, { k: 5, page: 0, serial: 0, why: 9, pts: [] })
    else if (own.active) emit("set_mode", i, { ...idle(own), mode: m }, { k: 3, page: 0, serial: own.cser, why: 3, pts: [] })
    else emit("set_mode", i, { ...own, mode: m }, NONE)
  }

  action step = {
    nondet tag = Set(0, 1, 2).oneOf()
    nondet p = Set(0, 1, 2, 3, 4, 5, 6, 7).oneOf()
    nondet fr = Set(1, 2).oneOf()
    nondet d = Set(0, 1, 2).oneOf()
    nondet d3 = Set(0, 1, 2, 3).oneOf()
    nondet f = Set(3, 4, 5, 6, 7).oneOf()
    nondet m2 = Set(0, 1, 2).oneOf()
    nondet lay = Set(0, 1).oneOf()
    nondet asp = Set(0, 1).oneOf()
    any {
      doDown(false, d, fr, lay, asp, p),
      doDown(true, d, fr, lay, 0, p),
      doDown(false, own.doc, fr, 0, 0, p),
      doDown(true, own.doc, fr, 0, 0, p),
      doMove(tag, p),
      doMove(0, p),
      doUp(tag, p, fr),
      doUp(0, p, fr),
      doEnter(d3, f),
      doEnter(own.doc, f),
      doEscape,
      doSetDoc(d3),
      doSetMode(m2),
    }
  }

  // ----- safe invariant (independent restatements over one state) -----

  val rangeOk: bool = and {
    own.mode >= 0, own.mode <= 1, own.doc >= 0, own.doc <= 2, own.cap >= 0, own.cap <= 4,
    own.serial >= 0, own.samples.length() <= own.cap,
    out.k >= 0, out.k <= 5, out.pts.length() <= own.cap,
  }

  // An active capture is in range, belongs to the newest serial and has the
  // rectangle of its page and frame. An idle owner has no samples.
  val captureOk: bool =
    if (own.active) (and {
      own.cser >= 1,
      own.cser == own.serial,
      own.cpage >= lo(own.doc), own.cpage < hi(own.doc),
      own.cframe == 1 or own.cframe == 2,
      own.crect == rectOf(own.cframe, own.cpage),
      imp(own.mode == 0, own.samples == []),
      imp(own.mode == 1, own.samples.length() >= 1)
    }) else (and {
      own.cser == 0, own.cpage == 0, own.cframe == 0, own.crect == ZR, own.samples == []
    })

  // The capture is immutable across motion; mode, document and capacity only
  // change through their setters; serials never decrease and move by one only
  // on a successful down.
  val stableOk: bool = and {
    imp(op == "move" and pre.active and own.active,
        own.cser == pre.cser and own.crect == pre.crect and own.cpage == pre.cpage and own.cframe == pre.cframe),
    imp(op != "set_mode" and op != "init", own.mode == pre.mode),
    imp(op != "set_doc" and op != "init", own.doc == pre.doc),
    own.cap == pre.cap,
    own.serial >= pre.serial,
    imp(op != "down" and op != "down_aspect", own.serial == pre.serial),
    imp(op == "down" or op == "down_aspect", own.serial == pre.serial or own.serial == pre.serial + 1),
    imp(out.k == 0 and out.serial > 0 and (op == "down" or op == "down_aspect"),
        own.active and own.cser == out.serial and out.serial == pre.serial + 1),
    imp(op == "down" or op == "down_aspect",
        (own.serial == pre.serial + 1) == (out.k == 0 and out.serial > 0))
  }

  // Each pointer serial terminates at most once.
  val distinctOk: bool =
    terms.indices().forall(i => terms.indices().forall(j => imp(i != j, terms.nth(i) != terms.nth(j))))

  // Press, release and activation relations.
  val outcomeOk: bool = and {
    // A pointer activation only comes from the live Browse press, in its frame.
    imp(out.k == 1 and out.serial > 0,
        and { op == "up", pre.active, pre.mode == 0, out.serial == pre.cser, out.page == pre.cpage,
              pre.cframe == inp.fr, not(own.active) }),
    // Enter is independently focus gated and carries no serial.
    imp(op == "enter" and out.k == 1,
        and { out.serial == 0, inp.doc == own.doc, inp.foc == out.page, own.mode == 0,
              out.page >= lo(own.doc), out.page < hi(own.doc), not(own.active) }),
    imp(out.k == 1, op == "up" or op == "enter"),
    // Completion needs the matching down and the release sample.
    imp(out.k == 2,
        and { op == "up", pre.active, pre.mode == 1, out.serial == pre.cser, out.page == pre.cpage,
              out.pts.length() == pre.samples.length() + 1, out.pts.length() >= 2,
              out.pts.length() <= own.cap, out.pts.nth(0) == pre.samples.nth(0),
              out.pts.nth(out.pts.length() - 1) == smp(pre.crect, inp.pt), not(own.active) }),
    // Cancellations name the retired serial and leave the owner idle.
    imp(out.k == 3, and { pre.active, out.serial == pre.cser, not(own.active), out.pts == [] }),
    // Overflow publishes nothing and leaves the owner idle with no samples.
    imp(out.k == 4, and { out.pts == [], not(own.active), own.samples == [] }),
    imp(out.k == 4 and out.serial > 0, and { pre.active, out.serial == pre.cser, pre.samples.length() >= own.cap }),
    // A matching pointer result never carries a serial other than the live one.
    imp(out.serial > 0 and (op == "move" or op == "up"), and { pre.active, out.serial == pre.cser }),
    // Invalid events leave the idle owner idle; only matching points end a capture.
    imp(out.k == 5 and out.serial > 0, and { pre.active, out.why == 13, not(own.active) }),
    imp(out.k != 2, out.pts == []),
  }

  val safe: bool = and { rangeOk, captureOk, stableOk, distinctOk, outcomeOk }

  // ----- named directed runs: the witnesses replay must count -----

  // A press that hits is active with the next serial and no result.
  run activeNoneTest = initAt(2, 0, 0)
    .then(doDown(true, 0, 1, 0, 0, 0))
    .expect(out == { k: 0, page: 0, serial: 1, why: 0, pts: [] } and own.active and own.cpage == 4 and own.samples == [] and safe)

  // Browse release: the closed far edge activates, outside does not.
  run browseReleaseTest = initAt(0, 0, 0)
    .then(doDown(false, 0, 1, 0, 0, 0))
    .then(doMove(0, 4))
    .expect(out == NONE and own.active and safe)
    .then(doUp(0, 3, 1))
    .expect(out == { k: 1, page: 4, serial: 1, why: 0, pts: [] } and not(own.active) and safe)
    .then(doDown(true, 0, 1, 0, 0, 0))
    .then(doUp(0, 1, 1))
    .expect(out == NONE and not(own.active) and own.serial == 2 and safe)

  // Enter activates once, independent of any press, and retires a press.
  run enterActivateTest = initAt(0, 0, 0)
    .then(doEnter(0, 5))
    .expect(out == { k: 1, page: 5, serial: 0, why: 0, pts: [] } and safe)
    .then(doDown(true, 0, 1, 0, 0, 0))
    .then(doEnter(0, 6))
    .expect(out == { k: 1, page: 6, serial: 0, why: 0, pts: [] } and not(own.active) and safe)
    .then(doUp(0, 0, 1))
    .expect(out == NONE and safe)
    .then(doEnter(0, 7))
    .expect(out == NONE and safe)
    .then(doEnter(1, 5))
    .expect(out == NONE and safe)
    .then(doEnter(3, 5))
    .expect(out == NONE and safe)

  // Select across pages: the sample clamps to the captured rectangle and the
  // release over another page is still included.
  run lassoCrossPageTest = initAt(4, 1, 0)
    .then(doDown(true, 0, 1, 0, 0, 0))
    .expect(own.samples == [{ x: 5000, y: 2500 }] and safe)
    .then(doMove(0, 2))
    .expect(own.samples.length() == 2 and own.samples.nth(1) == { x: 10000, y: 2500 } and safe)
    .then(doUp(0, 6, 1))
    .expect(out.k == 2 and out.page == 4 and out.serial == 1 and out.pts.length() == 3
            and out.pts.nth(2) == { x: 5000, y: 10000 } and not(own.active) and safe)
    .then(doUp(0, 6, 1))
    .expect(out == NONE and safe)

  run escapeTest = initAt(0, 0, 0)
    .then(doDown(true, 0, 1, 0, 0, 0))
    .then(doEscape)
    .expect(out == { k: 3, page: 0, serial: 1, why: 1, pts: [] } and not(own.active) and safe)
    .then(doUp(0, 0, 1))
    .expect(out == NONE and safe)
    .then(doEscape)
    .expect(out == NONE and safe)

  run modeCancelTest = initAt(0, 0, 0)
    .then(doDown(true, 0, 1, 0, 0, 0))
    .then(doSetMode(1))
    .expect(out == { k: 3, page: 0, serial: 1, why: 3, pts: [] } and own.mode == 1 and not(own.active) and safe)
    .then(doSetMode(1))
    .expect(out == NONE and safe)

  // Replacing the document (even with equal size) cancels and makes the old
  // layout a mismatch.
  run documentCancelTest = initAt(0, 0, 0)
    .then(doDown(true, 0, 1, 0, 0, 0))
    .then(doSetDoc(1))
    .expect(out == { k: 3, page: 0, serial: 1, why: 2, pts: [] } and own.doc == 1 and not(own.active) and safe)
    .then(doDown(true, 0, 1, 0, 0, 0))
    .expect(out == { k: 5, page: 0, serial: 0, why: 11, pts: [] } and safe)
    .then(doDown(true, 1, 1, 0, 0, 0))
    .expect(out.serial == 2 and own.active and safe)

  // A relayout between press and release cancels a Browse activation.
  run frameCancelTest = initAt(0, 0, 0)
    .then(doDown(true, 0, 1, 0, 0, 0))
    .then(doUp(0, 0, 2))
    .expect(out == { k: 3, page: 0, serial: 1, why: 4, pts: [] } and not(own.active) and safe)

  // Replacement: a second press retires the first and its serial goes stale.
  run replacementStaleTest = initAt(0, 0, 0)
    .then(doDown(true, 0, 1, 0, 0, 0))
    .then(doDown(true, 0, 2, 0, 0, 2))
    .expect(own.cser == 2 and own.cpage == 5 and own.cframe == 2 and safe)
    .then(doUp(1, 0, 2))
    .expect(out == NONE and own.active and safe)
    .then(doUp(2, 0, 2))
    .expect(out == NONE and own.active and safe)
    .then(doDown(true, 0, 1, 0, 0, 0))
    .expect(out.serial == 3 and own.active and own.cser == 3 and safe)
    .then(doDown(true, 0, 1, 0, 0, 1))
    .expect(out == NONE and not(own.active) and own.serial == 3 and safe)
    .then(doUp(0, 0, 1))
    .expect(out == NONE and safe)

  run invalidTest = initAt(2, 1, 0)
    .then(doDown(true, 0, 1, 1, 0, 0))
    .expect(out == { k: 5, page: 0, serial: 0, why: 10, pts: [] } and safe)
    .then(doDown(false, 0, 1, 0, 1, 0))
    .expect(out == { k: 5, page: 0, serial: 0, why: 12, pts: [] } and safe)
    .then(doDown(true, 1, 1, 0, 0, 0))
    .expect(out == { k: 5, page: 0, serial: 0, why: 11, pts: [] } and safe)
    .then(doDown(true, 0, 1, 0, 0, 5))
    .expect(out == { k: 5, page: 0, serial: 0, why: 13, pts: [] } and safe)
    .then(doSetDoc(3))
    .expect(out == { k: 5, page: 0, serial: 0, why: 8, pts: [] } and safe)
    .then(doSetMode(2))
    .expect(out == { k: 5, page: 0, serial: 0, why: 9, pts: [] } and safe)
    .then(doDown(true, 0, 1, 0, 0, 0))
    .then(doMove(0, 5))
    .expect(out == { k: 5, page: 0, serial: 1, why: 13, pts: [] } and not(own.active) and safe)
    .then(doDown(true, 0, 1, 0, 0, 0))
    .then(doUp(0, 5, 1))
    .expect(out == { k: 5, page: 0, serial: 2, why: 13, pts: [] } and not(own.active) and safe)

  run overflowDownTest = initAt(0, 1, 0)
    .then(doDown(true, 0, 1, 0, 0, 0))
    .expect(out == { k: 4, page: 0, serial: 0, why: 6, pts: [] } and own.serial == 0 and not(own.active) and safe)

  run overflowMoveTest = initAt(1, 1, 0)
    .then(doDown(true, 0, 1, 0, 0, 0))
    .then(doMove(0, 2))
    .expect(out == { k: 4, page: 0, serial: 1, why: 6, pts: [] } and not(own.active) and safe)
    .then(doUp(0, 2, 1))
    .expect(out == NONE and safe)

  run overflowUpTest = initAt(2, 1, 0)
    .then(doDown(true, 0, 1, 0, 0, 0))
    .then(doMove(0, 2))
    .then(doUp(0, 3, 1))
    .expect(out == { k: 4, page: 0, serial: 1, why: 6, pts: [] } and not(own.active) and own.samples == [] and safe)
    .then(doUp(0, 3, 1))
    .expect(out == NONE and safe)

  // Exact fill succeeds and the Lasso_Done is complete.
  run exactFillTest = initAt(3, 1, 1)
    .then(doDown(false, 1, 2, 0, 0, 7))
    .then(doMove(0, 2))
    .then(doUp(0, 3, 2))
    .expect(out.k == 2 and out.page == 6 and out.pts.length() == 3 and safe)
}
