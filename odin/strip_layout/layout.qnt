// Bounded model of the odin/strip_layout kernels, replayed against the real
// package by odin/strip_layout/replay.
//
// Scope. Each step runs one public kernel on small integer inputs chosen so
// the exact result is an integer (divisible examples). The expected outputs
// are stated in the case tables below; `safe` independently checks each op's
// contract from its inputs alone (conservation, locality, bounds, precedence,
// first-minimum, presence), so a wrong table entry is caught here and a wrong
// native result is caught by the replay. General exponential spring
// integration, nonfinite handling and storage behavior are left to the native
// tests.
//
// Every post-state records the op, all of its inputs, the output list and the
// status, so `safe` is a predicate over one state. `init` has op "init".
//
// Encodings (see replay/main.odin; all numbers are integers):
//   In = { a, b: List[int], x, y, z, w: int }
//   status: 0 Ok, 1 Invalid_Strip, 2 Invalid_Input, 3 Insufficient_Capacity.
//   tier: 0 Active, 1 Overscan, 2 Offscreen.
//   stack:      a weights, x H          -> out heights
//   drag:       a weights, x k, y dy, z H -> out new weights
//   join:       a weights               -> out [mean] ([1] when empty)
//   transition: a from [x,y,w,h], b to [x,y,w,h], x elapsed ms -> out sample
//   camera:     a [pos, vel, target], x action (0 set, 1 retarget, 2 step with
//               zero time), y value    -> out [pos, vel, target, settled]
//   exit:       a widths (gap 0, Never), x V, y zoom, z overview position,
//               w clicked column -> out [E, D, start, toggle kind, toggle zoom,
//               focus kind, focus index, mode after (0 Normal), focus after,
//               camera after]
//   tiers:      a widths, x V, y interval start, z radius -> out tier per column
//   snap:       a widths, x V, y position in quarter pixels -> out [index]
//   wheel:      a [dx, dy], b [shift, lines, inverted, overview] -> [has, delta]
//   fail:       x 0 capacity one short, 1 duplicate weight keys, 2 nil strip
//               -> out [0] and the failing status
module layout {
  type In = { a: List[int], b: List[int], x: int, y: int, z: int, w: int }
  type Case = { op: str, inp: In, out: List[int], status: int }

  var op: str
  var inp: In
  var out: List[int]
  var status: int

  // ----- helpers -----

  pure def minI(a: int, b: int): int = if (a < b) a else b
  pure def maxI(a: int, b: int): int = if (a > b) a else b
  pure def absI(x: int): int = if (x < 0) 0 - x else x
  pure def sumL(l: List[int]): int = l.foldl(0, (s, x) => s + x)
  pure def leftOf(ws: List[int], i: int): int = sumL(ws.slice(0, i))

  pure val NI: In = { a: [], b: [], x: 0, y: 0, z: 0, w: 0 }

  pure def cs(o: str, a: List[int], b: List[int], x: int, y: int, z: int, w: int, res: List[int], st: int): Case =
    { op: o, inp: { a: a, b: b, x: x, y: y, z: z, w: w }, out: res, status: st }

  // ----- case tables -----

  pure val stackCases: List[Case] = [
    cs("stack", [1, 1], [], 500, 0, 0, 0, [248, 248], 0),
    cs("stack", [1, 2, 7], [], 308, 0, 0, 0, [80, 80, 140], 0),
    cs("stack", [1, 1], [], 158, 0, 0, 0, [77, 77], 0),
    cs("stack", [10, 10, 1], [], 308, 0, 0, 0, [110, 110, 80], 0),
    cs("stack", [], [], 500, 0, 0, 0, [], 0),
    cs("stack", [5], [], 500, 0, 0, 0, [500], 0),
    cs("stack", [1, 1], [], 164, 0, 0, 0, [80, 80], 0),
    cs("stack", [0, 0, 0], [], 308, 0, 0, 0, [100, 100, 100], 0),
    cs("stack", [-5, 1, 1], [], 408, 0, 0, 0, [80, 160, 160], 0)
  ]

  pure val dragCases: List[Case] = [
    cs("drag", [2, 2], [], 0, 100, 404, 0, [3, 1], 0),
    cs("drag", [2, 2], [], 0, 1000, 324, 0, [3, 1], 0),
    cs("drag", [2, 2], [], 0, -1000, 324, 0, [1, 3], 0),
    cs("drag", [2, 2, 2], [], 0, 100, 608, 0, [3, 1, 2], 0),
    cs("drag", [2, 2], [], 1, 50, 204, 0, [2, 2], 0),
    cs("drag", [2, 2], [], 0, 10, 163, 0, [2, 2], 0),
    cs("drag", [2, 2, 2], [], 1, -100, 608, 0, [2, 1, 3], 0),
    cs("drag", [0, 0], [], 0, 30, 204, 0, [0, 0], 0),
    // 100 + 50 clamps to 120 to leave 80 for the second pane.
    cs("drag", [5, 5], [], 0, 50, 204, 0, [6, 4], 0)
  ]

  pure val joinCases: List[Case] = [
    cs("join", [], [], 0, 0, 0, 0, [1], 0),
    cs("join", [1, 3], [], 0, 0, 0, 0, [2], 0),
    cs("join", [4, 4, 4], [], 0, 0, 0, 0, [4], 0),
    cs("join", [2, 4, 6, 8], [], 0, 0, 0, 0, [5], 0)
  ]

  pure val transitionCases: List[Case] = [
    cs("transition", [0, 24, 600, 100], [8, 24, 600, 44], 0, 0, 0, 0, [0, 24, 600, 100], 0),
    cs("transition", [0, 24, 600, 100], [8, 24, 600, 44], 90, 0, 0, 0, [7, 24, 600, 51], 0),
    cs("transition", [0, 24, 600, 100], [8, 24, 600, 44], 180, 0, 0, 0, [8, 24, 600, 44], 0),
    cs("transition", [0, 24, 600, 100], [8, 24, 600, 44], 200, 0, 0, 0, [8, 24, 600, 44], 0),
    cs("transition", [0, 24, 600, 100], [8, 24, 600, 44], -10, 0, 0, 0, [0, 24, 600, 100], 0),
    cs("transition", [7, 24, 600, 51], [0, 24, 600, 100], 0, 0, 0, 0, [7, 24, 600, 51], 0)
  ]

  pure val cameraCases: List[Case] = [
    cs("camera", [100, 50, 300], [], 0, 25, 0, 0, [25, 0, 25, 1], 0),
    cs("camera", [100, 7, 100], [], 1, 0, 0, 0, [100, 7, 0, 0], 0),
    cs("camera", [100, 3, 100], [], 2, 0, 0, 0, [100, 0, 100, 1], 0),
    cs("camera", [100, 5, 100], [], 2, 0, 0, 0, [100, 5, 100, 0], 0),
    cs("camera", [101, 0, 100], [], 2, 0, 0, 0, [101, 0, 100, 0], 0),
    cs("camera", [100, 4, 100], [], 2, 0, 0, 0, [100, 0, 100, 1], 0)
  ]

  pure val exitCases: List[Case] = [
    cs("exit", [600, 600, 600], [], 1200, 45, 0, 2, [2666, 733, 733, 11, 45, 3, 2, 0, 2, 600], 0),
    cs("exit", [600, 600, 600], [], 1200, 45, 0, 0, [2666, 733, 733, 11, 45, 3, 0, 0, 0, 0], 0),
    cs("exit", [600, 600, 600, 600, 600], [], 1200, 45, 5000, 1, [2666, 733, 1067, 11, 45, 3, 1, 0, 1, 0], 0),
    cs("exit", [600, 600, 600], [], 1200, 45, 100, 2, [2666, 733, 733, 11, 45, 3, 2, 0, 2, 600], 0)
  ]

  pure val tiersCases: List[Case] = [
    cs("tiers", [600, 600, 600], [], 600, 0, 1, 0, [0, 1, 2], 0),
    cs("tiers", [600, 600, 600], [], 600, 600, 0, 0, [2, 0, 2], 0),
    cs("tiers", [600, 600, 600], [], 600, 300, 1, 0, [0, 0, 1], 0),
    cs("tiers", [600, 600, 600], [], 600, 0, 5, 0, [0, 1, 1], 0),
    cs("tiers", [], [], 600, 0, 1, 0, [], 0),
    cs("tiers", [600, 600, 600], [], 0, 0, 1, 0, [2, 2, 2], 0)
  ]

  pure val snapCases: List[Case] = [
    cs("snap", [600, 600, 600], [], 600, 2600, 0, 0, [1], 0),
    cs("snap", [600, 600, 600], [], 600, 1200, 0, 0, [0], 0),
    cs("snap", [600, 600, 600], [], 600, 1201, 0, 0, [1], 0),
    cs("snap", [], [], 600, 0, 0, 0, [0], 0),
    cs("snap", [3, 5], [], 4, 8, 0, 0, [1], 0),
    cs("snap", [3, 5], [], 4, 0, 0, 0, [0], 0),
    cs("snap", [600, 600, 600], [], 600, 2399, 0, 0, [1], 0)
  ]

  pure val wheelCases: List[Case] = [
    cs("wheel", [0, 1], [0, 0, 0, 0], 0, 0, 0, 0, [0, 0], 0),
    cs("wheel", [0, 1], [1, 1, 0, 0], 0, 0, 0, 0, [1, 40], 0),
    cs("wheel", [5, 3], [0, 0, 0, 0], 0, 0, 0, 0, [1, 5], 0),
    cs("wheel", [-5, 3], [0, 1, 1, 0], 0, 0, 0, 0, [1, 200], 0),
    cs("wheel", [3, 3], [1, 0, 0, 0], 0, 0, 0, 0, [1, 3], 0),
    cs("wheel", [3, 3], [0, 0, 0, 0], 0, 0, 0, 0, [0, 0], 0),
    cs("wheel", [0, 0], [1, 0, 1, 0], 0, 0, 0, 0, [1, 0], 0),
    cs("wheel", [3, 3], [0, 0, 0, 1], 0, 0, 0, 0, [1, 3], 0),
    cs("wheel", [9, 3], [0, 0, 0, 1], 0, 0, 0, 0, [1, 9], 0),
    cs("wheel", [0, 40], [0, 0, 0, 1], 0, 0, 0, 0, [1, 40], 0)
  ]

  pure val failCases: List[Case] = [
    cs("fail", [], [], 0, 0, 0, 0, [0], 3),
    cs("fail", [], [], 1, 0, 0, 0, [0], 2),
    cs("fail", [], [], 2, 0, 0, 0, [0], 1)
  ]

  pure val allCases: List[Case] =
    stackCases.concat(dragCases).concat(joinCases).concat(transitionCases).concat(cameraCases)
      .concat(exitCases).concat(tiersCases).concat(snapCases).concat(wheelCases).concat(failCases)

  // ----- per-op contracts, derived from the inputs only -----

  pure def stackOk(i: In, o: List[int]): bool = {
    val n = length(i.a)
    val avail = maxI(0, i.x - 4 * (n - 1))
    if (n == 0) o == []
    else and {
      length(o) == n,
      sumL(o) == avail,
      if (avail >= 80 * n) o.indices().forall(k => o[k] >= 80)
      else o.indices().forall(k => o[k] == avail / n),
    }
  }

  // Equal starting weights give each pane avail/n pixels. Work in units
  // of 1/n px so a fractional height cannot hide an incorrect clamp.
  pure def equalDragOk(i: In, o: List[int]): bool = {
    val n = length(i.a)
    val avail = i.z - 4 * (n - 1)
    if (i.x < 0 or i.x + 1 >= n or avail <= 80 * n or sumL(i.a) == 0) o == i.a
    else if (i.a.indices().forall(j => i.a[j] == i.a[0])) {
      val room = avail - 80 * n
      val delta = maxI(0 - room, minI(room, i.y * n))
      (o[i.x] - i.a[i.x]) * avail == delta * i.a[i.x]
    } else true
  }

  pure def dragOk(i: In, o: List[int]): bool = and {
    equalDragOk(i, o),
    length(o) == length(i.a),
    sumL(o) == sumL(i.a),
    i.a.indices().forall(j => if (j != i.x and j != i.x + 1) o[j] == i.a[j] else true),
    o.indices().forall(j => o[j] >= 0),
  }

  pure def joinOk(i: In, o: List[int]): bool = {
    val n = length(i.a)
    if (n == 0) o == [1] else and { length(o) == 1, n * o[0] == sumL(i.a) }
  }

  pure def transOk(i: In, o: List[int]): bool = and {
    length(o) == 4,
    o.indices().forall(c => and { o[c] >= minI(i.a[c], i.b[c]), o[c] <= maxI(i.a[c], i.b[c]) }),
    if (i.x <= 0) o == i.a else true,
    if (i.x >= 180) o == i.b else true,
  }

  pure def camOk(i: In, o: List[int]): bool = and {
    length(o) == 4,
    o[3] == (if (o[0] == o[2] and absI(o[1]) < 5) 1 else 0),
    if (i.x == 0) o[0] == i.y and o[1] == 0 and o[2] == i.y
    else if (i.x == 1) o[0] == i.a[0] and o[1] == i.a[1] and o[2] == i.y
    else if (i.a[0] == i.a[2] and absI(i.a[1]) < 5) o[0] == i.a[2] and o[1] == 0 and o[2] == i.a[2]
    else o[0] == i.a[0] and o[1] == i.a[1] and o[2] == i.a[2],
  }

  pure def exitOk(i: In, o: List[int]): bool = {
    val n = length(i.a)
    val e = 100 * i.x / i.y
    val d = if (e > i.x) (e - i.x) / 2 else 0
    val s = sumL(i.a)
    val limit = if (s > e) s - e else 0
    val click = minI(i.w, n - 1)
    and {
      length(o) == 10,
      o[0] == e,
      o[1] == d,
      o[2] == minI(i.z, limit) + d,
      o[3] == 11,
      o[4] == i.y,
      o[5] == 3,
      o[6] == i.w,
      o[7] == 0,
      o[8] == click,
      if (i.a[click] <= i.x) and { o[9] <= leftOf(i.a, click), leftOf(i.a, click) + i.a[click] <= o[9] + i.x } else true,
    }
  }

  pure def activeAt(ws: List[int], v: int, st: int, i: int): bool = {
    val l = leftOf(ws, i)
    val r = l + ws[i]
    and { l < r, l < st + v, st < r, st < st + v }
  }

  pure def tiersOk(i: In, o: List[int]): bool = and {
    length(o) == length(i.a),
    o.indices().forall(k =>
      if (activeAt(i.a, i.x, i.y, k)) o[k] == 0
      else if (i.a.indices().exists(j => and { activeAt(i.a, i.x, i.y, j), absI(j - k) <= i.z })) o[k] == 1
      else o[k] == 2),
  }

  pure def dist4(ws: List[int], v: int, y: int, i: int): int =
    absI((2 * leftOf(ws, i) + ws[i]) * 4 - (2 * y + 4 * v))

  pure def snapOk(i: In, o: List[int]): bool =
    if (length(i.a) == 0) o == [0]
    else and {
      length(o) == 1,
      o[0] >= 0,
      o[0] < length(i.a),
      i.a.indices().forall(j => dist4(i.a, i.x, i.y, o[0]) <= dist4(i.a, i.x, i.y, j)),
      i.a.indices().forall(j => if (j < o[0]) dist4(i.a, i.x, i.y, j) > dist4(i.a, i.x, i.y, o[0]) else true),
    }

  pure def wheelOk(i: In, o: List[int]): bool = {
    val dx = i.a[0]
    val dy = i.a[1]
    val has = i.b[3] == 1 or absI(dx) > absI(dy) or i.b[0] == 1
    val raw = if (absI(dx) > absI(dy)) dx else dy
    val scaled = if (i.b[1] == 1) raw * 40 else raw
    val d = if (i.b[2] == 1) 0 - scaled else scaled
    if (has) o == [1, d] else o == [0, 0]
  }

  val safe: bool = and {
    if (op == "stack") stackOk(inp, out) else true,
    if (op == "drag") dragOk(inp, out) else true,
    if (op == "join") joinOk(inp, out) else true,
    if (op == "transition") transOk(inp, out) else true,
    if (op == "camera") camOk(inp, out) else true,
    if (op == "exit") exitOk(inp, out) else true,
    if (op == "tiers") tiersOk(inp, out) else true,
    if (op == "snap") snapOk(inp, out) else true,
    if (op == "wheel") wheelOk(inp, out) else true,
    if (op == "fail") (out == [0] and status >= 1 and status <= 3) else true,
    if (op != "fail") status == 0 else true,
  }

  // ----- transitions -----

  action init = all {
    op' = "init",
    inp' = NI,
    out' = [],
    status' = 0,
  }

  action emit(c: Case): bool = all {
    op' = c.op,
    inp' = c.inp,
    out' = c.out,
    status' = c.status,
  }

  action step = {
    nondet i = oneOf(allCases.indices())
    emit(allCases[i])
  }

  // ----- named runs (reachable, with nontrivial and repeated outputs) -----

  run stackTest = init
    .then(emit(stackCases[0])).then(emit(stackCases[1])).then(emit(stackCases[2]))
    .then(emit(stackCases[3])).then(emit(stackCases[4])).then(emit(stackCases[5]))
    .then(emit(stackCases[6])).then(emit(stackCases[7])).then(emit(stackCases[8]))
    .expect(safe)

  run dragJoinTest = init
    .then(emit(dragCases[0])).then(emit(dragCases[1])).then(emit(dragCases[2]))
    .then(emit(dragCases[3])).then(emit(dragCases[4])).then(emit(dragCases[5]))
    .then(emit(dragCases[6])).then(emit(dragCases[7])).then(emit(dragCases[8]))
    .then(emit(joinCases[0])).then(emit(joinCases[1])).then(emit(joinCases[2]))
    .then(emit(joinCases[3])).then(emit(joinCases[3]))
    .expect(safe)

  run transitionTest = init
    .then(emit(transitionCases[0])).then(emit(transitionCases[1])).then(emit(transitionCases[2]))
    .then(emit(transitionCases[3])).then(emit(transitionCases[4])).then(emit(transitionCases[5]))
    .expect(safe)

  run cameraTest = init
    .then(emit(cameraCases[0])).then(emit(cameraCases[1])).then(emit(cameraCases[2]))
    .then(emit(cameraCases[3])).then(emit(cameraCases[3])).then(emit(cameraCases[4]))
    .then(emit(cameraCases[5]))
    .expect(safe)

  run overviewExitTest = init
    .then(emit(exitCases[0])).then(emit(exitCases[1])).then(emit(exitCases[2]))
    .then(emit(exitCases[3]))
    .expect(safe)

  run tiersTest = init
    .then(emit(tiersCases[0])).then(emit(tiersCases[1])).then(emit(tiersCases[2]))
    .then(emit(tiersCases[3])).then(emit(tiersCases[4])).then(emit(tiersCases[5]))
    .expect(safe)

  run snapWheelTest = init
    .then(emit(snapCases[0])).then(emit(snapCases[1])).then(emit(snapCases[2]))
    .then(emit(snapCases[3])).then(emit(snapCases[4])).then(emit(snapCases[5]))
    .then(emit(snapCases[6]))
    .then(emit(wheelCases[0])).then(emit(wheelCases[1])).then(emit(wheelCases[2]))
    .then(emit(wheelCases[3])).then(emit(wheelCases[4])).then(emit(wheelCases[5]))
    .then(emit(wheelCases[6])).then(emit(wheelCases[7])).then(emit(wheelCases[8]))
    .then(emit(wheelCases[9]))
    .expect(safe)

  run failureTest = init
    .then(emit(failCases[0])).then(emit(failCases[1])).then(emit(failCases[2]))
    .then(emit(stackCases[0]))
    .expect(safe)
}
