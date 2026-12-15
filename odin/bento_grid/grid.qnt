// Bounded model of the odin/bento_grid public state machine, replayed against
// the real package by odin/bento_grid/replay.
//
// Scope. A catalog of at most CAP = 4 distinct ids, explicit logical rows,
// hidden membership, one of four metric presets, the revision, the token
// counter, and one optional drag session (pointer or keyboard) with its
// target, preview frame and ghost. Pointer samples are exact integers and the
// zone tests are integer inequalities (100*y < 22*h and so on), so the model
// is exact where the native code compares f32. Exact threshold equality is
// outside the model; native tests cover adjacent f32 values.
//
// Every post-state records the op, all of its inputs (unused inputs stay
// canonical zero or empty), the status, the changed flag and the previous
// values needed to check a step (prev). `op = "init"` is the initial state.
//
// Encodings (all numbers are integers; see replay/main.odin):
//   status: 0 Ok, 1 Invalid_Input, 2 Capacity, 3 Unknown_Id, 4 Hidden_Id,
//           5 Same_Id, 6 Stale_Revision, 7 Stale_Token, 8 Busy, 9 Idle,
//           10 Wrong_Mode, 11 No_Target, 12 Not_Hit, 13 Exhausted,
//           14 Invalid_Geometry.
//   kind: placement 0 before-row, 1 after-row, 2 left, 3 right. For keyboard
//           moves the direction Up, Down, Left, Right has the same numbers.
//   changed: for edits and commits, the committed rows or visibility changed;
//           for load and metrics, the state changed; for pointer moves, a
//           target is set after the move; otherwise false.
//   metric presets: 0 X=10 Y=20 W=208 M=100 G=8 V=6; 1 the same with W=207;
//           2 the same as 0 with a forced single column; 3 W=1 M=1 at the
//           origin (the initial default). Height of a card is
//           10 * (1 + slot % 5), where slot is its catalog position.
//   cells: committed visible cards in order; pcells: the projected frame with
//           one placeholder (ph = 1) while a target exists, otherwise [];
//           ghost: [x, y, w, h] for a pointer session, otherwise [].
module grid {
  pure val CAP: int = 4
  pure val LIMIT: int = 6

  type In = {
    id: int, anchor: int, kind: int, x: int, y: int, metric: int, rev: int, tok: int,
    cat: List[int], raw: List[List[int]], ids: List[int]
  }
  type Sess = {
    act: bool, mode: int, drag: int, tok: int, rev: int, hasT: bool, tk: int, ta: int,
    px: int, py: int, gx: int, gy: int, sw: int, sh: int
  }
  type St = {
    cat: List[int], rows: List[List[int]], hid: List[int], rev: int, issued: int,
    metric: int, s: Sess
  }
  type Res = { st: St, status: int, changed: bool }
  type Cell = { id: int, x: int, y: int, w: int, h: int, ph: int }
  type Prev = {
    cat: List[int], rows: List[List[int]], hid: List[int], rev: int, act: bool,
    tok: int, drag: int, issued: int
  }
  type Par = { x: int, y: int, w: int, mn: int, gap: int, vgap: int, single: bool }
  type Cur = { out: List[Cell], y: int }
  type Acc = { out: List[List[int]], seen: List[int], pend: List[int] }
  type Tgt = { hit: bool, k: int, a: int }

  var op: str
  var inp: In
  var status: int
  var changed: bool
  var cat: List[int]
  var rows: List[List[int]]
  var hid: List[int]
  var rev: int
  var issued: int
  var metric: int
  var sess: Sess
  var cells: List[Cell]
  var pcells: List[Cell]
  var ghost: List[int]
  var prev: Prev

  // ----- list helpers -----

  pure def maxI(a: int, b: int): int = if (a > b) a else b
  pure def has(l: List[int], x: int): bool = l.foldl(false, (a, y) => a or y == x)
  pure def occ(l: List[int], x: int): int = l.foldl(0, (n, y) => if (y == x) n + 1 else n)
  pure def dedupe(l: List[int]): List[int] = l.foldl([], (acc, x) => if (has(acc, x)) acc else acc.append(x))
  pure def idxOf(l: List[int], x: int): int =
    l.indices().fold(-1, (acc, i) => if (acc < 0 and l[i] == x) i else acc)
  pure def flat(rs: List[List[int]]): List[int] = rs.foldl([], (a, r) => a.concat(r))
  pure def strip(l: List[int], d: int): List[int] = l.select(x => x != d)
  pure def isPerm(a: List[int], b: List[int]): bool =
    length(a) == length(b) and a.foldl(true, (good, x) => good and occ(a, x) == occ(b, x))

  pure val Z: Sess = {
    act: false, mode: 0, drag: 0, tok: 0, rev: 0, hasT: false, tk: 0, ta: 0,
    px: 0, py: 0, gx: 0, gy: 0, sw: 0, sh: 0
  }
  pure val ZI: In = {
    id: 0, anchor: 0, kind: 0, x: 0, y: 0, metric: 0, rev: 0, tok: 0,
    cat: [], raw: [], ids: []
  }

  // ----- normalization (Rust algorithm: first occurrence wins, pairs) -----

  pure def accId(a: Acc, known: List[int], id: int): Acc =
    if (has(known, id) and not(has(a.seen, id)))
      (if (length(a.pend) == 1)
         { out: a.out.append(a.pend.append(id)), seen: a.seen.append(id), pend: [] }
       else
         { out: a.out, seen: a.seen.append(id), pend: [id] })
    else a

  pure def accRow(a: Acc, known: List[int], r: List[int]): Acc = {
    val b = r.foldl(a, (x, id) => accId(x, known, id))
    if (length(b.pend) == 1) { out: b.out.append(b.pend), seen: b.seen, pend: [] } else b
  }

  pure def accRest(a: Acc, id: int): Acc =
    if (has(a.seen, id)) a else { out: a.out.append([id]), seen: a.seen.append(id), pend: [] }

  pure def normRows(known: List[int], raw: List[List[int]]): List[List[int]] = {
    val a0: Acc = { out: [], seen: [], pend: [] }
    val a1 = raw.foldl(a0, (x, r) => accRow(x, known, r))
    known.foldl(a1, (x, id) => accRest(x, id)).out
  }

  // ----- drop projection (remove, locate the anchor after removal, splice) -----

  pure def place(k: int, d: int, s: List[int]): List[List[int]] =
    if (k == 0) [[d], s]
    else if (k == 1) [s, [d]]
    else if (k == 2) (if (length(s) < 2) [[d].concat(s)] else [[d], s])
    else (if (length(s) < 2) [s.concat([d])] else [s, [d]])

  pure def projStep(acc: List[List[int]], r: List[int], d: int, a: int, k: int): List[List[int]] = {
    val s = strip(r, d)
    if (length(s) == 0) acc
    else if (has(s, a)) acc.concat(place(k, d, s))
    else acc.append(s)
  }

  pure def project(rs: List[List[int]], d: int, a: int, k: int): List[List[int]] =
    rs.foldl([], (acc, r) => projStep(acc, r, d, a, k))

  // ----- geometry -----

  pure def par(m: int): Par =
    if (m == 0) { x: 10, y: 20, w: 208, mn: 100, gap: 8, vgap: 6, single: false }
    else if (m == 1) { x: 10, y: 20, w: 207, mn: 100, gap: 8, vgap: 6, single: false }
    else if (m == 2) { x: 10, y: 20, w: 208, mn: 100, gap: 8, vgap: 6, single: true }
    else { x: 0, y: 0, w: 1, mn: 1, gap: 0, vgap: 0, single: false }

  pure def isNarrow(p: Par): bool = p.single or not(p.w >= 2 * p.mn + p.gap)

  pure def hgt(cc: List[int], id: int): int = 10 * (1 + idxOf(cc, id) % 5)

  pure def visStep(acc: List[List[int]], r: List[int], hh: List[int]): List[List[int]] = {
    val v = r.select(x => not(has(hh, x)))
    if (length(v) == 0) acc else acc.append(v)
  }
  pure def visRows(rs: List[List[int]], hh: List[int]): List[List[int]] =
    rs.foldl([], (acc, r) => visStep(acc, r, hh))

  pure def splitStep(acc: List[List[int]], r: List[int], narrow: bool): List[List[int]] =
    if (narrow) acc.concat(r.foldl([], (a, x) => a.append([x]))) else acc.append(r)

  pure def rowH(cc: List[int], r: List[int]): int = r.foldl(0, (m, x) => maxI(m, hgt(cc, x)))

  pure def phf(id: int, ph: int): int = if (id == ph) 1 else 0

  pure def cellStep(cu: Cur, r: List[int], cc: List[int], p: Par, ph: int): Cur = {
    val h = rowH(cc, r)
    val cw = (p.w - p.gap) / 2
    if (length(r) == 1)
      { out: cu.out.append({ id: r[0], x: p.x, y: cu.y, w: p.w, h: h, ph: phf(r[0], ph) }), y: cu.y + h + p.vgap }
    else
      { out: cu.out.append({ id: r[0], x: p.x, y: cu.y, w: cw, h: h, ph: phf(r[0], ph) })
                   .append({ id: r[1], x: p.x + cw + p.gap, y: cu.y, w: cw, h: h, ph: phf(r[1], ph) }),
        y: cu.y + h + p.vgap }
  }

  pure def layoutOf(cc: List[int], rs: List[List[int]], hh: List[int], m: int, ph: int): List[Cell] = {
    val p = par(m)
    val vr = visRows(rs, hh).foldl([], (acc, r) => splitStep(acc, r, isNarrow(p)))
    val start: Cur = { out: [], y: p.y }
    vr.foldl(start, (cu, r) => cellStep(cu, r, cc, p, ph)).out
  }

  pure def frameOf(c: St): List[Cell] = layoutOf(c.cat, c.rows, c.hid, c.metric, -1)

  pure def previewOf(c: St): List[Cell] =
    if (c.s.act and c.s.hasT)
      layoutOf(c.cat, project(c.rows, c.s.drag, c.s.ta, c.s.tk), c.hid, c.metric, c.s.drag)
    else []

  pure def ghostOf(c: St): List[int] =
    if (c.s.act and c.s.mode == 0) [c.s.px - c.s.gx, c.s.py - c.s.gy, c.s.sw, c.s.sh] else []

  pure def inside(cl: Cell, x: int, y: int): bool =
    and { x >= cl.x, x < cl.x + cl.w, y >= cl.y, y < cl.y + cl.h }

  // Resolve a point against the committed frame: classify the hit row.
  pure def pointTarget(c: St, x: int, y: int): Tgt = {
    val p = par(c.metric)
    val rc = frameOf(c).select(cl => and { x >= p.x, x < p.x + p.w, y >= cl.y, y < cl.y + cl.h })
    if (length(rc) == 0) { hit: false, k: 0, a: 0 }
    else {
      val cands = rc.select(cl => cl.id != c.s.drag)
      val n = length(cands)
      val h = rc[0].h
      val yn = y - rc[0].y
      val xn = x - p.x
      if (n == 0 or n > 2) { hit: false, k: 0, a: 0 }
      else if (100 * yn < 22 * h) { hit: true, k: 0, a: cands[0].id }
      else if (100 * yn > 78 * h) { hit: true, k: 1, a: cands[0].id }
      else if (n == 1) { hit: true, k: (if (2 * xn < p.w) 2 else 3), a: cands[0].id }
      else { hit: true, k: (if (2 * yn < h) 0 else 1), a: cands[0].id }
    }
  }

  // ----- transitions as pure functions -----

  pure def ok(c: St): Res = { st: c, status: 0, changed: false }
  pure def bad(c: St, s: int): Res = { st: c, status: s, changed: false }

  // Session precedence: idle, stale revision, stale token, wrong mode.
  pure def sessStatus(c: St, rv: int, tk: int, mode: int): int =
    if (not(c.s.act)) 9
    else if (rv != c.rev or c.s.rev != c.rev) 6
    else if (tk != c.s.tok) 7
    else if (mode != c.s.mode) 10
    else 0

  // Drop endpoints: unknown, then same, then hidden.
  pure def dropStatus(c: St, d: int, a: int): int =
    if (not(has(c.cat, d)) or not(has(c.cat, a))) 3
    else if (d == a) 5
    else if (has(c.hid, d) or has(c.hid, a)) 4
    else 0

  pure def resLoad(c: St, i: In): Res = {
    val nc = dedupe(i.cat)
    if (length(nc) > CAP) bad(c, 2)
    else {
      val h2 = nc.select(x => has(i.ids, x))
      val r2 = normRows(nc, i.raw)
      if (nc == c.cat and r2 == c.rows and h2 == c.hid) ok(c)
      else if (c.rev >= LIMIT) bad(c, 13)
      else { st: { ...c, cat: nc, rows: r2, hid: h2, rev: c.rev + 1, s: Z }, status: 0, changed: true }
    }
  }

  pure def resVis(c: St, i: In): Res =
    if (i.rev != c.rev) bad(c, 6)
    else if (not(has(c.cat, i.id))) bad(c, 3)
    else if (has(c.hid, i.id) == (i.kind == 0)) ok(c)
    else if (c.rev >= LIMIT) bad(c, 13)
    else {
      val h2 = c.cat.select(x => if (x == i.id) (i.kind == 0) else has(c.hid, x))
      { st: { ...c, hid: h2, rev: c.rev + 1, s: Z }, status: 0, changed: true }
    }

  pure def applyDrop(c: St, d: int, a: int, k: int): Res = {
    val r2 = project(c.rows, d, a, k)
    if (r2 == c.rows) ok(c)
    else if (c.rev >= LIMIT) bad(c, 13)
    else { st: { ...c, rows: r2, rev: c.rev + 1, s: Z }, status: 0, changed: true }
  }

  pure def resDrop(c: St, i: In): Res =
    if (i.rev != c.rev) bad(c, 6)
    else if (dropStatus(c, i.id, i.anchor) != 0) bad(c, dropStatus(c, i.id, i.anchor))
    else applyDrop(c, i.id, i.anchor, i.kind)

  pure def resMetrics(c: St, i: In): Res =
    if (i.rev != c.rev) bad(c, 6)
    else if (i.metric == c.metric) ok(c)
    else if (c.rev >= LIMIT) bad(c, 13)
    else { st: { ...c, metric: i.metric, rev: c.rev + 1, s: Z }, status: 0, changed: true }

  pure def resBeginPtr(c: St, i: In): Res =
    if (i.rev != c.rev) bad(c, 6)
    else if (c.s.act) bad(c, 8)
    else {
      val hit = frameOf(c).select(cl => inside(cl, i.x, i.y))
      if (length(hit) == 0) bad(c, 12)
      else if (c.issued >= LIMIT) bad(c, 13)
      else {
        val cl = hit[0]
        val s2: Sess = {
          act: true, mode: 0, drag: cl.id, tok: c.issued + 1, rev: c.rev, hasT: false, tk: 0, ta: 0,
          px: i.x, py: i.y, gx: i.x - cl.x, gy: i.y - cl.y, sw: cl.w, sh: cl.h
        }
        { st: { ...c, issued: c.issued + 1, s: s2 }, status: 0, changed: false }
      }
    }

  pure def resBeginKb(c: St, i: In): Res =
    if (i.rev != c.rev) bad(c, 6)
    else if (c.s.act) bad(c, 8)
    else if (not(has(c.cat, i.id))) bad(c, 3)
    else if (has(c.hid, i.id)) bad(c, 4)
    else if (c.issued >= LIMIT) bad(c, 13)
    else {
      val s2: Sess = {
        act: true, mode: 1, drag: i.id, tok: c.issued + 1, rev: c.rev, hasT: false, tk: 0, ta: 0,
        px: 0, py: 0, gx: 0, gy: 0, sw: 0, sh: 0
      }
      { st: { ...c, issued: c.issued + 1, s: s2 }, status: 0, changed: false }
    }

  pure def resMovePtr(c: St, i: In): Res =
    if (sessStatus(c, i.rev, i.tok, 0) != 0) bad(c, sessStatus(c, i.rev, i.tok, 0))
    else {
      val t = pointTarget(c, i.x, i.y)
      val s2 = { ...c.s, hasT: t.hit, tk: t.k, ta: t.a, px: i.x, py: i.y }
      { st: { ...c, s: s2 }, status: 0, changed: t.hit }
    }

  pure def resMoveKb(c: St, i: In): Res =
    if (sessStatus(c, i.rev, i.tok, 1) != 0) bad(c, sessStatus(c, i.rev, i.tok, 1))
    else if (dropStatus(c, c.s.drag, i.anchor) != 0) bad(c, dropStatus(c, c.s.drag, i.anchor))
    else {
      val s2 = { ...c.s, hasT: true, tk: i.kind, ta: i.anchor }
      { st: { ...c, s: s2 }, status: 0, changed: true }
    }

  // Shared commit: one projection; an unchanged result ends the session.
  pure def commitT(c: St, k: int, a: int): Res =
    if (dropStatus(c, c.s.drag, a) != 0) bad(c, dropStatus(c, c.s.drag, a))
    else {
      val r = applyDrop(c, c.s.drag, a, k)
      if (r.status == 0 and not(r.changed)) { st: { ...c, s: Z }, status: 0, changed: false } else r
    }

  pure def resCommitPtr(c: St, i: In): Res =
    if (sessStatus(c, i.rev, i.tok, 0) != 0) bad(c, sessStatus(c, i.rev, i.tok, 0))
    else {
      val t = pointTarget(c, i.x, i.y)
      if (not(t.hit)) bad(c, 11) else commitT(c, t.k, t.a)
    }

  pure def resCommitKb(c: St, i: In): Res =
    if (sessStatus(c, i.rev, i.tok, 1) != 0) bad(c, sessStatus(c, i.rev, i.tok, 1))
    else if (not(c.s.hasT)) bad(c, 11)
    else commitT(c, c.s.tk, c.s.ta)

  pure def resCancel(c: St, i: In): Res =
    if (not(c.s.act)) bad(c, 9)
    else if (i.rev != c.rev or c.s.rev != c.rev) bad(c, 6)
    else if (i.tok != c.s.tok) bad(c, 7)
    else { st: { ...c, s: Z }, status: 0, changed: false }

  // ----- actions -----

  val cur: St = { cat: cat, rows: rows, hid: hid, rev: rev, issued: issued, metric: metric, s: sess }

  action init = all {
    op' = "init",
    inp' = ZI,
    status' = 0,
    changed' = false,
    cat' = [],
    rows' = [],
    hid' = [],
    rev' = 0,
    issued' = 0,
    metric' = 3,
    sess' = Z,
    cells' = [],
    pcells' = [],
    ghost' = [],
    prev' = { cat: [], rows: [], hid: [], rev: 0, act: false, tok: 0, drag: 0, issued: 0 },
  }

  action post(name: str, i: In, r: Res): bool = all {
    op' = name,
    inp' = i,
    status' = r.status,
    changed' = r.changed,
    cat' = r.st.cat,
    rows' = r.st.rows,
    hid' = r.st.hid,
    rev' = r.st.rev,
    issued' = r.st.issued,
    metric' = r.st.metric,
    sess' = r.st.s,
    cells' = frameOf(r.st),
    pcells' = previewOf(r.st),
    ghost' = ghostOf(r.st),
    prev' = { cat: cat, rows: rows, hid: hid, rev: rev, act: sess.act, tok: sess.tok, drag: sess.drag, issued: issued },
  }

  pure def inLoad(cc: List[int], raw: List[List[int]], hh: List[int]): In = { ...ZI, cat: cc, raw: raw, ids: hh }
  pure def inVis(id: int, shown: int, rv: int): In = { ...ZI, id: id, kind: shown, rev: rv }
  pure def inDrop(id: int, a: int, k: int, rv: int): In = { ...ZI, id: id, anchor: a, kind: k, rev: rv }
  pure def inMetric(m: int, rv: int): In = { ...ZI, metric: m, rev: rv }
  pure def inBeginP(x: int, y: int, rv: int): In = { ...ZI, x: x, y: y, rev: rv }
  pure def inBeginK(id: int, rv: int): In = { ...ZI, id: id, rev: rv }
  pure def inMoveP(x: int, y: int, rv: int, tk: int): In = { ...ZI, x: x, y: y, rev: rv, tok: tk }
  pure def inMoveK(a: int, k: int, rv: int, tk: int): In = { ...ZI, anchor: a, kind: k, rev: rv, tok: tk }
  pure def inEnd(rv: int, tk: int): In = { ...ZI, rev: rv, tok: tk }

  action opLoad(i: In): bool = post("load", i, resLoad(cur, i))
  action opVis(i: In): bool = post("vis", i, resVis(cur, i))
  action opDrop(i: In): bool = post("drop", i, resDrop(cur, i))
  action opMetrics(i: In): bool = post("metrics", i, resMetrics(cur, i))
  action opBeginP(i: In): bool = post("begin_ptr", i, resBeginPtr(cur, i))
  action opBeginK(i: In): bool = post("begin_kb", i, resBeginKb(cur, i))
  action opMoveP(i: In): bool = post("move_ptr", i, resMovePtr(cur, i))
  action opMoveK(i: In): bool = post("move_kb", i, resMoveKb(cur, i))
  action opCommitP(i: In): bool = post("commit_ptr", i, resCommitPtr(cur, i))
  action opCommitK(i: In): bool = post("commit_kb", i, resCommitKb(cur, i))
  action opCancel(i: In): bool = post("cancel", i, resCancel(cur, i))

  // ----- exploration -----

  pure val IDS: Set[int] = Set(0, 1, 2, 3, 4, 9)
  pure val XS: Set[int] = Set(15, 60, 114, 125, 160, 215, 230)
  pure val YS: Set[int] = Set(10, 22, 30, 45, 60, 72, 85, 100, 115, 130, 150, 180)

  // Dirty imports: duplicates, unknown ids (9), empty and wide rows, a missing
  // member, a repeated catalog entry, a sparse id and a catalog over CAP.
  pure val IMPORTS: List[In] = [
    inLoad([1, 2, 3], [[1], [2], [3]], []),
    inLoad([1, 2, 3], [[1, 2, 3]], []),
    inLoad([3, 1, 2, 3], [[2, 9, 2], [1]], [9, 3]),
    inLoad([1, 2, 3, 4], [[3, 1], [], [4, 4, 2]], [4]),
    inLoad([1, 2, 3], [], [2]),
    inLoad([5, 0, 1], [[0]], []),
    inLoad([1, 2, 3, 4, 5], [], []),
    inLoad([], [], [])
  ]

  action stepLoad = {
    nondet n = oneOf(IMPORTS.indices())
    opLoad(IMPORTS[n])
  }
  action stepVis = {
    nondet id = oneOf(IDS)
    nondet shown = oneOf(Set(0, 1))
    nondet rv = oneOf(Set(rev, rev + 1))
    opVis(inVis(id, shown, rv))
  }
  action stepDrop = {
    nondet d = oneOf(IDS)
    nondet a = oneOf(IDS)
    nondet k = oneOf(Set(0, 1, 2, 3))
    nondet rv = oneOf(Set(rev, rev + 1))
    opDrop(inDrop(d, a, k, rv))
  }
  action stepMetrics = {
    nondet m = oneOf(Set(0, 1, 2, 3))
    nondet rv = oneOf(Set(rev, rev + 1))
    opMetrics(inMetric(m, rv))
  }
  action stepBeginP = {
    nondet x = oneOf(XS)
    nondet y = oneOf(YS)
    opBeginP(inBeginP(x, y, rev))
  }
  action stepBeginK = {
    nondet id = oneOf(IDS)
    opBeginK(inBeginK(id, rev))
  }
  action stepMoveP = {
    nondet x = oneOf(XS)
    nondet y = oneOf(YS)
    nondet tk = oneOf(Set(sess.tok, sess.tok + 1))
    opMoveP(inMoveP(x, y, rev, tk))
  }
  action stepMoveK = {
    nondet a = oneOf(IDS)
    nondet k = oneOf(Set(0, 1, 2, 3))
    nondet tk = oneOf(Set(sess.tok, sess.tok + 1))
    opMoveK(inMoveK(a, k, rev, tk))
  }
  action stepCommitP = {
    nondet x = oneOf(XS)
    nondet y = oneOf(YS)
    nondet tk = oneOf(Set(sess.tok, sess.tok + 1))
    opCommitP(inMoveP(x, y, rev, tk))
  }
  action stepCommitK = {
    nondet tk = oneOf(Set(sess.tok, sess.tok + 1))
    opCommitK(inEnd(rev, tk))
  }
  action stepCancel = {
    nondet tk = oneOf(Set(sess.tok, sess.tok + 1))
    opCancel(inEnd(rev, tk))
  }

  action step = any {
    stepLoad, stepVis, stepDrop, stepMetrics, stepBeginP, stepBeginK,
    stepMoveP, stepMoveK, stepCommitP, stepCommitK, stepCancel,
  }

  // ----- safety, independent of the update functions above -----

  pure def rowsOk(rs: List[List[int]]): bool = rs.foldl(true, (b, r) => b and (length(r) == 1 or length(r) == 2))

  pure def disjoint(a: Cell, b: Cell): bool =
    or { a.x + a.w <= b.x, b.x + b.w <= a.x, a.y + a.h <= b.y, b.y + b.h <= a.y }

  pure def cellIds(cs: List[Cell]): List[int] = cs.foldl([], (a, cl) => a.append(cl.id))

  pure def framesOk(cs: List[Cell]): bool = and {
    cs.foldl(true, (b, cl) => b and cl.w > 0 and cl.h > 0),
    cs.indices().forall(i => cs.indices().forall(j => i == j or disjoint(cs[i], cs[j]))),
  }

  val membership: bool = and {
    length(cat) <= CAP,
    dedupe(cat) == cat,
    isPerm(flat(rows), cat),
    rowsOk(rows),
    hid.foldl(true, (b, x) => b and has(cat, x)),
    hid == cat.select(x => has(hid, x)),
  }

  val counters: bool = and {
    rev >= 0, rev <= LIMIT, issued >= 0, issued <= LIMIT,
    rev == prev.rev or rev == prev.rev + 1,
    issued == prev.issued or issued == prev.issued + 1,
  }

  val sessionOk: bool =
    if (sess.act) and {
      has(cat, sess.drag),
      not(has(hid, sess.drag)),
      sess.rev == rev,
      sess.tok >= 1,
      sess.tok <= issued,
      sess.mode == 0 or sess.mode == 1,
      if (sess.hasT) and {
        has(cat, sess.ta),
        not(has(hid, sess.ta)),
        sess.ta != sess.drag,
        sess.tk >= 0,
        sess.tk <= 3,
      } else (sess.tk == 0 and sess.ta == 0),
      if (sess.mode == 0) (sess.sw > 0 and sess.sh > 0)
      else (sess.px == 0 and sess.py == 0 and sess.gx == 0 and sess.gy == 0 and sess.sw == 0 and sess.sh == 0),
    }
    else sess == Z

  val geometryOk: bool = and {
    cellIds(cells) == flat(visRows(rows, hid)),
    framesOk(cells),
    cells.foldl(true, (b, cl) => b and cl.ph == 0),
    if (sess.act and sess.hasT) and {
      length(pcells) == length(cells),
      isPerm(cellIds(pcells), cellIds(cells)),
      framesOk(pcells),
      pcells.foldl(0, (n, cl) => n + cl.ph) == 1,
      pcells.foldl(true, (b, cl) => b and (cl.ph == 0 or cl.id == sess.drag)),
    } else pcells == [],
    if (sess.act and sess.mode == 0) ghost == [sess.px - sess.gx, sess.py - sess.gy, sess.sw, sess.sh]
    else ghost == [],
  }

  // A rejection leaves every observable equal to the previous state.
  val rejectionIdentity: bool =
    if (status != 0) and {
      cat == prev.cat,
      rows == prev.rows,
      hid == prev.hid,
      rev == prev.rev,
      issued == prev.issued,
      sess.act == prev.act,
      sess.tok == prev.tok,
      sess.drag == prev.drag,
      not(changed),
    } else true

  val stepEffects: bool = and {
    // Visibility never reorders; only load changes membership.
    if (op != "load" and op != "init") cat == prev.cat else true,
    if (op == "vis" and status == 0) rows == prev.rows else true,
    // Every published change advances the revision by one and ends sessions.
    if ((op == "load" or op == "vis" or op == "drop" or op == "metrics") and status == 0 and changed)
      (rev == prev.rev + 1 and not(sess.act))
    else true,
    if ((op == "load" or op == "vis" or op == "drop" or op == "metrics") and status == 0 and not(changed))
      (rev == prev.rev and sess.act == prev.act)
    else true,
    // Begin starts a fresh session with no target and a new token.
    if ((op == "begin_ptr" or op == "begin_kb") and status == 0)
      and { sess.act, not(sess.hasT), issued == prev.issued + 1, sess.tok == issued, not(prev.act) }
    else true,
    // Commit ends the session; the revision advances only for changed rows.
    if ((op == "commit_ptr" or op == "commit_kb") and status == 0)
      and {
        not(sess.act),
        if (changed) (rev == prev.rev + 1 and rows != prev.rows)
        else (rev == prev.rev and rows == prev.rows and hid == prev.hid),
        // Removing the dragged id leaves the order of everyone else, hidden included.
        strip(flat(rows), prev.drag) == strip(flat(prev.rows), prev.drag),
      }
    else true,
    if (op == "drop" and status == 0)
      strip(flat(rows), inp.id) == strip(flat(prev.rows), inp.id)
    else true,
    // Cancel changes no committed data.
    if (op == "cancel" and status == 0)
      and { not(sess.act), rows == prev.rows, hid == prev.hid, rev == prev.rev }
    else true,
    // Moves do not touch committed data.
    if ((op == "move_ptr" or op == "move_kb") and status == 0)
      and { rows == prev.rows, rev == prev.rev, sess.act, sess.tok == prev.tok }
    else true,
    if (op == "init") and { status == 0, rev == 0, issued == 0, cat == [], not(sess.act) } else true,
  }

  val safe: bool = and { membership, counters, sessionOk, geometryOk, rejectionIdentity, stepEffects }

  // ----- directed runs -----
  // Heights are 10, 20, 30, 40 for the catalog [1, 2, 3, 4]. At preset 0 the
  // singles occupy y = 20..30, 36..56, 62..92 and 98..138 from x = 10 to 218.

  pure val CAT4: In = inLoad([1, 2, 3, 4], [], [])

  run pointerTest = init
    .then(opLoad(CAT4)).expect(status == 0 and changed and rev == 1)
    .then(opMetrics(inMetric(0, 1))).expect(status == 0 and rev == 2)
    // Grab card 1 at (15, 25).
    .then(opBeginP(inBeginP(15, 25, 2))).expect(status == 0 and sess.tok == 1 and ghost == [10, 20, 208, 10])
    // A finite miss keeps the drag without a target.
    .then(opMoveP(inMoveP(300, 25, 2, 1))).expect(status == 0 and not(changed) and not(sess.hasT) and pcells == [])
    // Left of card 3, right of it, before its row and after its row.
    .then(opMoveP(inMoveP(15, 85, 2, 1))).expect(status == 0 and sess.hasT and sess.tk == 2 and sess.ta == 3 and length(pcells) == 4)
    .then(opMoveP(inMoveP(200, 85, 2, 1))).expect(sess.tk == 3 and sess.ta == 3)
    .then(opMoveP(inMoveP(100, 64, 2, 1))).expect(sess.tk == 0 and sess.ta == 3)
    .then(opMoveP(inMoveP(100, 88, 2, 1))).expect(sess.tk == 1 and sess.ta == 3)
    // A release on a miss never commits the old target.
    .then(opCommitP(inMoveP(300, 25, 2, 1))).expect(status == 11 and sess.act and sess.hasT)
    // Release right of card 3: rows [2], [3, 1], [4].
    .then(opCommitP(inMoveP(200, 85, 2, 1))).expect(status == 0 and changed and rev == 3 and not(sess.act) and rows == [[2], [3, 1], [4]])
    // Same-row reorder: grab card 3 at (15, 50) and drop right of card 1.
    .then(opBeginP(inBeginP(15, 50, 3))).expect(status == 0 and sess.drag == 3 and sess.tok == 2)
    .then(opMoveP(inMoveP(200, 61, 3, 2))).expect(sess.tk == 3 and sess.ta == 1)
    .then(opCommitP(inMoveP(200, 61, 3, 2))).expect(status == 0 and changed and rev == 4 and rows == [[2], [1, 3], [4]])
    // An unchanged drop clears the session and keeps the revision.
    .then(opBeginP(inBeginP(15, 50, 4))).expect(status == 0 and sess.drag == 1 and sess.tok == 3)
    .then(opMoveP(inMoveP(60, 61, 4, 3))).expect(sess.tk == 2 and sess.ta == 3)
    .then(opCommitP(inMoveP(60, 61, 4, 3))).expect(status == 0 and not(changed) and rev == 4 and not(sess.act))
    .expect(safe)

  run keyboardTest = init
    .then(opLoad(inLoad([1, 2, 3], [], [])))
    .then(opMetrics(inMetric(0, 1)))
    .then(opBeginK(inBeginK(1, 2))).expect(status == 0 and sess.mode == 1 and sess.tok == 1 and ghost == [])
    .then(opMoveK(inMoveK(3, 3, 2, 1))).expect(status == 0 and sess.tk == 3 and sess.ta == 3 and length(pcells) == 3)
    .then(opMoveK(inMoveK(3, 2, 2, 1))).expect(sess.tk == 2)
    .then(opMoveK(inMoveK(3, 1, 2, 1))).expect(sess.tk == 1)
    .then(opMoveK(inMoveK(2, 0, 2, 1))).expect(sess.tk == 0 and sess.ta == 2)
    // Up of the next row is where card 1 already is: an unchanged commit.
    .then(opCommitK(inEnd(2, 1))).expect(status == 0 and not(changed) and rev == 2 and not(sess.act))
    .then(opBeginK(inBeginK(3, 2))).expect(status == 0 and sess.tok == 2)
    .then(opMoveK(inMoveK(1, 2, 2, 2))).expect(status == 0 and sess.tk == 2 and sess.ta == 1)
    .then(opCommitK(inEnd(2, 2))).expect(status == 0 and changed and rev == 3 and rows == [[3, 1], [2]])
    .expect(safe)

  run cancelTest = init
    .then(opLoad(CAT4))
    .then(opMetrics(inMetric(0, 1)))
    .then(opBeginP(inBeginP(15, 25, 2))).expect(sess.tok == 1)
    .then(opMoveP(inMoveP(15, 85, 2, 1))).expect(sess.hasT)
    .then(opCancel(inEnd(2, 1))).expect(status == 0 and not(sess.act) and rev == 2 and rows == [[1], [2], [3], [4]])
    .then(opCancel(inEnd(2, 1))).expect(status == 9)
    // Restarting never reuses the token, and the old one is rejected.
    .then(opBeginP(inBeginP(15, 25, 2))).expect(status == 0 and sess.tok == 2 and issued == 2)
    .then(opMoveP(inMoveP(15, 85, 2, 1))).expect(status == 7 and sess.tok == 2)
    .then(opCancel(inEnd(2, 2))).expect(status == 0 and not(sess.act))
    .expect(safe)

  run staleTest = init
    .then(opLoad(inLoad([1, 2, 3], [], [])))
    .then(opMetrics(inMetric(0, 1)))
    .then(opBeginK(inBeginK(1, 1))).expect(status == 6 and not(sess.act))
    .then(opBeginK(inBeginK(1, 2))).expect(status == 0)
    .then(opBeginK(inBeginK(2, 2))).expect(status == 8)
    .then(opMoveK(inMoveK(3, 3, 3, 1))).expect(status == 6 and sess.act)
    .then(opMoveK(inMoveK(3, 3, 2, 5))).expect(status == 7 and sess.act)
    .then(opMoveP(inMoveP(15, 25, 2, 1))).expect(status == 10 and sess.act)
    .then(opCommitP(inMoveP(15, 25, 2, 1))).expect(status == 10)
    .then(opCommitK(inEnd(2, 1))).expect(status == 11 and sess.act)
    // An external edit retires the session atomically; a no-op does not.
    .then(opVis(inVis(3, 1, 2))).expect(status == 0 and not(changed) and sess.act)
    .then(opVis(inVis(3, 0, 2))).expect(status == 0 and changed and rev == 3 and not(sess.act))
    .then(opMoveK(inMoveK(2, 3, 3, 1))).expect(status == 9)
    .then(opBeginK(inBeginK(1, 2))).expect(status == 6)
    .expect(safe)

  run hiddenTest = init
    .then(opLoad(inLoad([1, 2, 3], [[1, 2], [3]], [2])))
    .expect(status == 0 and hid == [2] and rows == [[1, 2], [3]])
    // Hidden endpoints are rejected rather than repaired.
    .then(opDrop(inDrop(2, 3, 0, 1))).expect(status == 4)
    .then(opDrop(inDrop(3, 2, 0, 1))).expect(status == 4)
    .then(opDrop(inDrop(3, 3, 0, 1))).expect(status == 5)
    .then(opDrop(inDrop(7, 3, 0, 1))).expect(status == 3)
    .then(opBeginK(inBeginK(2, 1))).expect(status == 4)
    // Hidden partner fallback: [C], [A, B] displays [C], [A].
    .then(opDrop(inDrop(3, 1, 2, 1))).expect(status == 0 and changed and rows == [[3], [1, 2]] and cellIds(cells) == [3, 1])
    .then(opVis(inVis(2, 1, 2))).expect(status == 0 and changed and hid == [] and rows == [[3], [1, 2]])
    .then(opVis(inVis(9, 1, 3))).expect(status == 3)
    .then(opVis(inVis(1, 0, 3))).then(opVis(inVis(2, 0, 4))).then(opVis(inVis(3, 0, 5)))
    .expect(status == 0 and cells == [] and rev == 6)
    .expect(safe)

  run fullTest = init
    .then(opLoad(IMPORTS[2])).expect(status == 0 and cat == [3, 1, 2] and hid == [3] and rows == [[2], [1], [3]])
    .then(opLoad(IMPORTS[2])).expect(status == 0 and not(changed) and rev == 1)
    .then(opLoad(IMPORTS[3])).expect(status == 0 and rows == [[3, 1], [4, 2]] and hid == [4])
    .then(opLoad(IMPORTS[6])).expect(status == 2 and rev == 2)
    .then(opLoad(IMPORTS[5])).expect(status == 0 and rows == [[0], [5], [1]] and cat == [5, 0, 1])
    .then(opLoad(IMPORTS[7])).expect(status == 0 and cat == [] and rows == [])
    .expect(safe)

  run resizeTest = init
    .then(opLoad(CAT4))
    .then(opMetrics(inMetric(0, 1))).expect(status == 0 and length(cells) == 4)
    .then(opBeginP(inBeginP(15, 25, 2))).expect(status == 0)
    .then(opMetrics(inMetric(0, 2))).expect(status == 0 and not(changed) and sess.act)
    .then(opMetrics(inMetric(1, 2))).expect(status == 0 and changed and rev == 3 and not(sess.act))
    .then(opMetrics(inMetric(2, 3))).expect(status == 0 and rev == 4)
    .then(opMetrics(inMetric(0, 4))).expect(status == 0 and rev == 5)
    .then(opMetrics(inMetric(0, 4))).expect(status == 6)
    .expect(safe)

  run rejectTest = init
    .then(opCancel(inEnd(0, 0))).expect(status == 9)
    .then(opCommitK(inEnd(0, 0))).expect(status == 9)
    .then(opVis(inVis(1, 0, 0))).expect(status == 3)
    .then(opLoad(inLoad([1, 2, 3], [], [])))
    .then(opDrop(inDrop(1, 1, 0, 1))).expect(status == 5)
    .then(opDrop(inDrop(1, 2, 0, 0))).expect(status == 6)
    .then(opBeginP(inBeginP(15, 25, 1))).expect(status == 12)
    .then(opMetrics(inMetric(0, 1)))
    .then(opBeginP(inBeginP(300, 25, 2))).expect(status == 12)
    .then(opBeginK(inBeginK(9, 2))).expect(status == 3)
    // Revision counter limit: LIMIT = 6 changes in total, then Exhausted.
    .then(opVis(inVis(1, 0, 2)))
    .then(opVis(inVis(1, 1, 3)))
    .then(opVis(inVis(1, 0, 4)))
    .then(opVis(inVis(1, 1, 5))).expect(rev == 6)
    .then(opVis(inVis(1, 0, 6))).expect(status == 13 and rev == 6 and hid == [])
    .then(opVis(inVis(1, 1, 6))).expect(status == 0 and not(changed))
    // Token counter limit: LIMIT tokens in total.
    .then(opBeginK(inBeginK(1, 6))).then(opCancel(inEnd(6, 1)))
    .then(opBeginK(inBeginK(1, 6))).then(opCancel(inEnd(6, 2)))
    .then(opBeginK(inBeginK(1, 6))).then(opCancel(inEnd(6, 3)))
    .then(opBeginK(inBeginK(1, 6))).then(opCancel(inEnd(6, 4)))
    .then(opBeginK(inBeginK(1, 6))).then(opCancel(inEnd(6, 5)))
    .then(opBeginK(inBeginK(1, 6))).expect(status == 0 and sess.tok == 6)
    .then(opCancel(inEnd(6, 6))).expect(status == 0)
    .then(opBeginK(inBeginK(1, 6))).expect(status == 13 and issued == 6)
    .expect(safe)
}
