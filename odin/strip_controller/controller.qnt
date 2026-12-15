// Bounded model of odin/strip_controller, replayed against the real package by
// odin/strip_controller/replay.
//
// Scope and quantization. The model is the controller seen through a fixed
// harness: at most three singleton columns of fixed width 600, gap 0, minimum
// width 1, viewport 1200, height 524, center mode Never, overscan 1, wheel
// snap to column, free pan release, default triggers (bare Right and Alt+Left),
// origin (0, 0), and a single pointer position (300, 300) over the pane under
// it. Positions are integers: every wheel delta and camera is whole, so the
// spring snaps exactly and the model is exact. Times are integer
// milliseconds. IDs are issued from 0; exhaustion at 2^64 - 1 is covered by the
// Lean theorems and a native consumer test, not by this model.
//
// Not modeled (covered natively): stacks and weights beyond the divider table,
// overview geometry beyond "all columns Active", pan motion and glide beyond
// the scripted `glide` op, measurement changes, allocation failure, malformed
// input.
//
// Two ops are scripted tables checked by independent contracts, like
// strip_layout: "divider" (a scratch controller with one two-pane stack) and
// "glide" (a scratch controller panned and released with velocity). All other
// ops are a real state machine over the hidden state `m`.
//
// Encodings (replay/main.odin reproduces them from the real controller):
//   In  = { t, x, y, z } with t the absolute host time (ms), and
//     add: -          close: x = id        key: x = code
//     wheel: x = dx (pixels), z = 1 when terminal      timer: x = serial
//     frame: -        down/up: x = button (0 Left, 1 Right, 3 other)
//     deactivate: -   divider: x = dy      glide: -
//     hdown/hup: Left press/release at (300, 10), the header strip of the
//       column under the pointer (hup is a click when the press is fresh).
//   Round 2 adds the chrome press (hdown/hup): capture is acquired exactly
//   once, released exactly once on Left release, deactivation or closing the
//   pressed pane, a stale press is refused and the overview toggle is not
//   offered while it is held. The glide script also checks the layout
//   transition clock advances during a glide.
//   key codes: 0 cmd-h  1 cmd-l  2 cmd-shift-h  3 cmd-shift-l  4 cmd-o
//              5 an unbound chord (cmd-alt-h), which passes.
//   status: 0 Ok, 3 Insufficient_Capacity, 5 Stale (the controller's enum).
//   out = [consumed, capture (0 none, 1 acquire, 2 release), replay (0/1),
//          replay target or -1, pending (0/1), token serial or -1,
//          deadline or -1, panes, focus, camera, visual position,
//          mode (0 Normal, 1 Overview), phase (0 idle, 1 pending),
//          owned up (0/1)] ++ pane IDs in strip order ++ [-9]
//          ++ net visibility changes [id, tier, ...] ascending by ID
//          (tier 0 Active, 1 Overscan, 2 Offscreen), nonempty only after
//          a frame op.
//   Times: an op's t must not be below the previous op's; after a frame op
//   the next t must be at least 3000 ms later (the frames settle in between).
module controller {
  type Tier = { id: int, t: int }

  type S = {
    ids: List[int],
    next: int,
    focus: int,
    cam: int,
    vis: int,
    mode: int,
    pend: bool,
    tok: int,
    dl: int,
    tm: int,
    dirty: bool,
    hids: List[int],
    hv: int,
    held: int,
    ld: bool,
    phase: int,
    owned: bool,
    ptarget: int,
    pmoved: bool,
    chrome: bool,
    hid: int,
    known: List[Tier]
  }

  type R = { consumed: int, capture: int, replay: int, rtarget: int, changes: List[int] }
  type Res = { s: S, r: R, st: int }
  type In = { t: int, x: int, y: int, z: int }

  var op: str
  var inp: In
  var out: List[int]
  var status: int
  var m: S

  // ----- constants -----

  pure val W: int = 600
  pure val V: int = 1200
  pure val P: int = 3
  pure val SETTLE: int = 150
  pure val FRAME_GAP: int = 3000

  pure def minI(a: int, b: int): int = if (a < b) a else b
  pure def maxI(a: int, b: int): int = if (a > b) a else b
  pure def absI(x: int): int = if (x < 0) 0 - x else x

  pure val noR: R = { consumed: 0, capture: 0, replay: 0, rtarget: -1, changes: [] }

  pure val m0: S = {
    ids: [], next: 0, focus: 0, cam: 0, vis: 0, mode: 0, pend: false, tok: 0, dl: 0, tm: 0,
    dirty: true, hids: [], hv: 0, held: 0, ld: false, phase: 0, owned: false, ptarget: -1,
    pmoved: false, chrome: false, hid: -1, known: []
  }

  pure def mkIn(t: int, x: int, y: int, z: int): In = { t: t, x: x, y: y, z: z }

  // ----- geometry of the harness -----

  pure def maxCamOf(n: int): int = if (W * n > V) W * n - V else 0

  // The Never rule of strip.target_camera_x for a span narrower than the viewport.
  pure def target(n: int, focus: int, cam: int): int =
    if (n == 0) 0
    else {
      val left = W * focus
      val right = left + W
      if (left < cam) left
      else if (right > cam + V) right - V
      else cam
    }

  pure def indexOf(ids: List[int], id: int): int =
    range(0, length(ids)).foldl(-1, (acc, j) => if (acc < 0 and ids[j] == id) j else acc)

  pure def insertAt(ids: List[int], pos: int, id: int): List[int] =
    ids.slice(0, pos).append(id).concat(ids.slice(pos, length(ids)))

  pure def removeAt(ids: List[int], j: int): List[int] =
    ids.slice(0, j).concat(ids.slice(j + 1, length(ids)))

  pure def swapAt(ids: List[int], a: int, b: int): List[int] =
    ids.replaceAt(a, ids[b]).replaceAt(b, ids[a])

  // Doubled distance between column i's center and the viewport center.
  pure def dist(i: int, pos: int): int = absI(2 * (W * i + W / 2) - (2 * pos + V))

  // First nearest column: the first index wins ties.
  pure def snapIdx(n: int, pos: int): int =
    range(0, n).foldl(0, (b, i) => if (dist(i, pos) < dist(b, pos)) i else b)

  // Tier of column i at visual position vis (Normal) or in Overview (every
  // column of the harness lies inside the overview extent).
  pure def tierOf(s: S, i: int): int =
    if (s.mode == 1) 0
    else {
      val n = length(s.ids)
      val a0 = s.vis / W
      val a1 = minI(n - 1, (s.vis + V - 1) / W)
      if (a0 > a1) 2
      else if (i >= a0 and i <= a1) 0
      else if (i < a0 and a0 - i <= 1) 1
      else if (i > a1 and i - a1 <= 1) 1
      else 2
    }

  pure def frameKnown(s: S): List[Tier] =
    range(0, length(s.ids)).foldl([], (acc, i) => acc.append({ id: s.ids[i], t: tierOf(s, i) }))

  pure def lookupTier(known: List[Tier], id: int): int =
    known.foldl(-1, (a, e) => if (e.id == id) e.t else a)

  // Net visibility changes versus the notified tiers, ascending by ID.
  pure def changesOf(s: S, known: List[Tier]): List[int] =
    range(0, s.next).foldl([], (acc, id) => {
      val j = indexOf(s.ids, id)
      if (j < 0) acc
      else {
        val tn = tierOf(s, j)
        if (tn != lookupTier(known, id)) acc.append(id).append(tn) else acc
      }
    })

  // ----- reducer-visible commit -----

  // One committed command: the new order, focus and mode; the camera follows
  // the Never rule unless the command is the overview toggle; a pending wheel
  // burst is retired; hits go stale and a held press is marked moved exactly
  // when the reducer would have emitted an event.
  pure def edit(s: S, ids2: List[int], focus2: int, mode2: int, recenter: bool): S = {
    val n2 = length(ids2)
    val cam2 = if (n2 == 0) 0 else if (recenter) target(n2, focus2, s.cam) else s.cam
    val evt = ids2 != s.ids or focus2 != s.focus or cam2 != s.cam or mode2 != s.mode
    { ...s, ids: ids2, focus: focus2, cam: cam2, mode: mode2, pend: false,
      dirty: s.dirty or evt, pmoved: s.pmoved or evt }
  }

  // Wheel settlement at visual position pos: Focus_Column(snap target).
  pure def commitVis(s: S, pos: int): S = {
    val n = length(s.ids)
    val f2 = if (n == 0) s.focus else minI(snapIdx(n, pos), n - 1)
    edit({ ...s, vis: pos }, s.ids, f2, s.mode, true)
  }

  // ----- operations -----

  pure def doAdd(s: S, t: int): Res = {
    val n = length(s.ids)
    if (n >= P) { s: { ...s, tm: t }, r: noR, st: 3 }
    else {
      val pos = if (n == 0) 0 else s.focus + 1
      val s1 = edit(s, insertAt(s.ids, pos, s.next), pos, s.mode, true)
      { s: { ...s1, next: s.next + 1, tm: t }, r: { ...noR, consumed: 1 }, st: 0 }
    }
  }

  pure def doClose(s: S, t: int, id: int): Res = {
    val j = indexOf(s.ids, id)
    val ids2 = if (j < 0) s.ids else removeAt(s.ids, j)
    val n2 = length(ids2)
    val f2 =
      if (n2 == 0) 0
      else if (j < 0) s.focus
      else minI(n2 - 1, if (j < s.focus) s.focus - 1 else s.focus)
    val s1 = edit(s, ids2, f2, s.mode, true)
    // Closing the pressed header's pane ends the press: its capture is released.
    val ends = s.chrome and j >= 0 and id == s.hid
    { s: { ...s1, chrome: if (ends) false else s.chrome, hid: if (ends) -1 else s.hid, tm: t },
      r: { ...noR, consumed: 1, capture: if (ends) 2 else 0 }, st: 0 }
  }

  pure def doKey(s: S, t: int, code: int): Res = {
    val n = length(s.ids)
    if (code == 5) { s: { ...s, tm: t }, r: noR, st: 0 }
    else {
      val s1 =
        if (code == 0) edit(s, s.ids, if (n == 0) s.focus else maxI(0, s.focus - 1), s.mode, true)
        else if (code == 1) edit(s, s.ids, if (n == 0) s.focus else minI(n - 1, s.focus + 1), s.mode, true)
        else if (code == 2)
          (if (n > 0 and s.focus > 0) edit(s, swapAt(s.ids, s.focus - 1, s.focus), s.focus - 1, s.mode, true)
           else edit(s, s.ids, s.focus, s.mode, true))
        else if (code == 3)
          (if (s.focus + 1 < n) edit(s, swapAt(s.ids, s.focus, s.focus + 1), s.focus + 1, s.mode, true)
           else edit(s, s.ids, s.focus, s.mode, true))
        else edit(s, s.ids, s.focus, 1 - s.mode, false)
      { s: { ...s1, tm: t }, r: { ...noR, consumed: 1 }, st: 0 }
    }
  }

  pure def doWheel(s: S, t: int, dx: int, ended: bool): Res = {
    val n = length(s.ids)
    val ign = s.ld or s.phase == 1 or s.phase == 2
    if (ign) { s: { ...s, tm: t }, r: noR, st: 0 }
    else if (s.mode == 1) { s: { ...s, tm: t }, r: { ...noR, consumed: 1 }, st: 0 }
    else if (dx == 0) {
      if (ended and s.pend) {
        val s1 = commitVis(s, s.vis)
        { s: { ...s1, tm: t }, r: { ...noR, consumed: 1 }, st: 0 }
      } else { s: { ...s, tm: t }, r: noR, st: 0 }
    } else {
      val nv = minI(maxCamOf(n), maxI(0, s.vis - dx))
      if (ended) {
        val s1 = commitVis(s, nv)
        { s: { ...s1, tm: t }, r: { ...noR, consumed: 1 }, st: 0 }
      } else {
        { s: { ...s, vis: nv, pend: true, tok: s.tok + 1, dl: t + SETTLE, tm: t },
          r: { ...noR, consumed: 1 }, st: 0 }
      }
    }
  }

  pure def doTimer(s: S, t: int, serial: int): Res =
    if (s.pend and serial == s.tok and s.mode == 0) {
      if (t < s.dl) { s: { ...s, tm: t }, r: noR, st: 0 }
      else {
        val s1 = commitVis(s, s.vis)
        { s: { ...s1, tm: t }, r: { ...noR, consumed: 1 }, st: 0 }
      }
    } else { s: { ...s, tm: t }, r: noR, st: 5 }

  pure def doFrame(s: S, t: int): Res = {
    val moved = s.pmoved or s.vis != s.cam
    // A frame is not a timer wake. While the burst is live the manual
    // position controls both drawing and hit testing.
    val painted = if (s.pend) s.vis else s.cam
    val m2 = { ...s, vis: painted, dirty: false, hids: s.ids, hv: painted, pmoved: moved, tm: t + FRAME_GAP }
    val chg = changesOf(m2, s.known)
    { s: { ...m2, known: frameKnown(m2) }, r: { ...noR, changes: chg }, st: 0 }
  }

  pure def bitOf(b: int): int = if (b == 0) 1 else if (b == 1) 2 else 8

  pure def doDown(s: S, t: int, b: int): Res = {
    val h2 = s.held + bitOf(b)
    if (s.dirty) { s: { ...s, owned: s.owned and b != 1, held: h2, tm: t }, r: noR, st: 5 }
    else if (b == 1) {
      val s1 = if (s.pend) commitVis(s, s.vis) else s
      val col = (W / 2 + s.hv) / W
      val tg = if (col < length(s.hids)) s.hids[col] else -1
      { s: { ...s1, held: h2, phase: 1, owned: true, ptarget: tg, pmoved: s1.vis != s1.cam, tm: t },
        r: { ...noR, consumed: 1, capture: 1 }, st: 0 }
    } else if (b == 0) { s: { ...s, held: h2, ld: true, tm: t }, r: noR, st: 0 }
    else { s: { ...s, held: h2, tm: t }, r: noR, st: 0 }
  }

  pure def doUp(s: S, t: int, b: int): Res = {
    val bit = bitOf(b)
    val has = (s.held / bit) % 2 == 1
    val h2 = if (has) s.held - bit else s.held
    if (b == 1 and s.owned) {
      val moved = s.pmoved or s.vis != s.cam
      val rep = s.phase == 1 and s.ptarget >= 0 and not(moved)
      { s: { ...s, held: h2, phase: 0, owned: false, ptarget: -1, pmoved: false, tm: t },
        r: { consumed: 1, capture: if (s.chrome or s.phase == 0) 0 else 2, replay: if (rep) 1 else 0, rtarget: if (rep) s.ptarget else -1, changes: [] },
        st: 0 }
    } else if (b == 0 and s.chrome) {
      // A Left release ends the chrome press wherever it lands (here away from
      // the header, so it is not a click) and balances its capture.
      { s: { ...s, held: h2, ld: false, chrome: false, hid: -1, tm: t }, r: { ...noR, capture: 2 }, st: 0 }
    } else {
      { s: { ...s, held: h2, ld: if (b == 0) false else s.ld, tm: t }, r: noR, st: 0 }
    }
  }

  // Left press on the header strip of the column under the pointer. Stale
  // hits refuse it; otherwise it holds capture until the Left release.
  pure def doHDown(s: S, t: int): Res = {
    val h2 = s.held + 1
    val col = (W / 2 + s.hv) / W
    if (s.dirty) { s: { ...s, held: h2, tm: t }, r: noR, st: 5 }
    else if (col < length(s.hids))
      { s: { ...s, held: h2, ld: true, chrome: true, hid: s.hids[col], tm: t },
        r: { ...noR, consumed: 1, capture: 1 }, st: 0 }
    else { s: { ...s, held: h2, ld: true, tm: t }, r: noR, st: 0 }
  }

  // Left release over the header strip. It is a click, focusing the column,
  // only when the hits are still fresh and the header is still the pressed one.
  pure def doHUp(s: S, t: int): Res =
    if (s.chrome) {
      val h2 = if (s.held % 2 == 1) s.held - 1 else s.held
      val col = (W / 2 + s.hv) / W
      val click = and { not(s.dirty), s.mode == 0, col < length(s.hids), s.hids[col] == s.hid }
      val base = { ...s, held: h2, ld: false, chrome: false, hid: -1, tm: t }
      if (click) { s: edit(base, base.ids, col, base.mode, true), r: { ...noR, consumed: 1, capture: 2 }, st: 0 }
      else { s: base, r: { ...noR, capture: 2 }, st: 0 }
    } else doUp(s, t, 0)

  pure def doDeact(s: S, t: int): Res = {
    val s1 = if (s.pend) commitVis(s, s.vis) else s
    { s: { ...s1, phase: 0, owned: s.owned, held: 0, ld: false, ptarget: -1, pmoved: false,
            chrome: false, hid: -1, tm: t },
      r: { ...noR, capture: if (s.chrome or s.phase == 1) 2 else 0 }, st: 0 }
  }

  // ----- scripted ops -----

  // Pair weights after a divider drag of dy pixels on two equal weights in a
  // 500 px stack: heights 248 + 248, first clamped to [80, 416], weights are
  // 2000 * height / 496 rounded half up (thousandths of the mean weight).
  pure def dividerOut(dy: int): List[int] = {
    val first = minI(416, maxI(80, 248 + dy))
    val w0 = (2000 * first * 2 + 496) / (2 * 496)
    [w0, 2000 - w0]
  }

  // Release with velocity: exactly one settlement camera event, the camera
  // moved toward the drag, the layout idle at the end, and a layout transition
  // started before the pan keeps its wall-clock time through the glide.
  pure val glideOut: List[int] = [1, 1, 1, 1]

  // ----- observation -----

  pure def enc(s: S, r: R): List[int] =
    [ r.consumed, r.capture, r.replay, r.rtarget,
      if (s.pend) 1 else 0, if (s.pend) s.tok else -1, if (s.pend) s.dl else -1,
      length(s.ids), s.focus, s.cam, s.vis, s.mode, s.phase, if (s.owned) 1 else 0 ]
      .concat(s.ids).append(-9).concat(r.changes)

  // ----- independent contracts -----

  pure def distinct(l: List[int]): bool =
    l.indices().forall(i => l.indices().forall(j => if (i != j) l[i] != l[j] else true))

  // The focused span lies inside the camera interval (Never rule contract).
  pure def focusVisible(s: S): bool =
    if (length(s.ids) == 0) s.cam == 0
    else and { W * s.focus >= s.cam, W * (s.focus + 1) <= s.cam + V }

  pure def ascending(c: List[int]): bool =
    range(0, length(c) / 2).indices().forall(k => if (k > 0) c[2 * k] > c[2 * (k - 1)] else true)

  // A column is Active exactly when its span intersects [vis, vis + V).
  pure def tiersOk(s: S): bool =
    if (s.mode == 1) true
    else s.ids.indices().forall(i => {
      val inter = and { W * i < s.vis + V, s.vis < W * (i + 1) }
      (tierOf(s, i) == 0) == inter
    })

  val sm: bool = op != "divider" and op != "glide"

  val safe: bool = and {
    length(m.ids) <= P,
    distinct(m.ids),
    m.ids.indices().forall(i => and { m.ids[i] >= 0, m.ids[i] < m.next }),
    m.next >= length(m.ids),
    if (length(m.ids) == 0) m.focus == 0 else and { m.focus >= 0, m.focus < length(m.ids) },
    focusVisible(m),
    m.cam >= 0,
    m.vis >= 0,
    // A pending wheel burst exists only in Normal mode with a live token.
    not(m.pend) or and { m.mode == 0, m.tok >= 1 },
    // A pending press owns its release. After deactivation the release
    // remains owed even though the physical buttons have been cleared.
    m.phase != 1 or (m.owned and (m.held / 2) % 2 == 1),
    not(m.owned and m.phase == 0) or m.ptarget == -1,
    // A chrome press holds capture only while the Left button is down in
    // Normal mode with no pan, and names the pressed header's pane.
    not(m.chrome) or and { m.ld, m.held % 2 == 1, m.phase == 0, m.mode == 0, m.hid >= 0 },
    m.chrome or m.hid == -1,
    // Observations of the state machine ops (the scripted ops have short outs).
    not(sm) or and {
      length(out) >= 15 + length(m.ids),
      out[14 + length(m.ids)] == -9,
      // Replay only for an owned click that is consumed and releases capture.
      if (out[2] == 1) and { out[0] == 1, out[1] == 2, out[3] >= 0, not(m.owned) } else out[3] == -1,
      // Acquire belongs to a claimed pan or a chrome press, never both.
      not(out[1] == 1) or and { out[0] == 1, or { and { m.owned, m.phase == 1 }, m.chrome } },
      not(out[1] == 1) or (op == "down" or op == "hdown"),
      // Releasing the chrome press balances its Acquire: no chrome state remains.
      not(op == "hup" and out[1] == 2) or not(m.chrome),
      // Failed adds, stale timers and stale downs consume nothing.
      not(op == "add" and status == 3) or out[0] == 0,
      not(op == "timer" and status == 5) or and { out[0] == 0, out[1] == 0 },
      not(op == "down" and status == 5) or and { out[0] == 0, out[1] == 0 },
      not(op == "hdown" and status == 5) or and { out[0] == 0, out[1] == 0, not(m.chrome) },
      // Visibility: ascending IDs, settled visual position, exact Active set.
      not(op == "frame") or and {
        ascending(out.slice(15 + length(m.ids), length(out))),
        m.hv == m.vis,
        m.pend or m.vis == m.cam,
        tiersOk(m),
      },
      not(op != "frame") or length(out.slice(15 + length(m.ids), length(out))) == 0,
    },
    // Scripted contracts.
    if (op == "divider") and {
      length(out) == 2,
      out[0] + out[1] == 2000,
      out[0] >= 323, out[0] <= 1677,
      if (inp.x > 0) out[0] >= 1000 else true,
      if (inp.x < 0) out[0] <= 1000 else true,
      if (inp.x == 0) out[0] == 1000 else true,
    } else true,
    if (op == "glide") out == glideOut else true,
    if (op != "divider" and op != "glide") status == 0 or status == 3 or status == 5 else status == 0,
  }

  // ----- transitions -----

  action init = all {
    op' = "init",
    inp' = mkIn(0, 0, 0, 0),
    m' = m0,
    out' = enc(m0, noR),
    status' = 0,
  }

  action emit(opn: str, i: In, r: Res): bool = all {
    op' = opn,
    inp' = i,
    m' = r.s,
    out' = enc(r.s, r.r),
    status' = r.st,
  }

  action emitFixed(opn: str, i: In, o: List[int]): bool = all {
    op' = opn,
    inp' = i,
    m' = m,
    out' = o,
    status' = 0,
  }

  action aAdd(t: int): bool = all { m.tm <= t, emit("add", mkIn(t, 0, 0, 0), doAdd(m, t)) }
  action aClose(t: int, id: int): bool = all { m.tm <= t, emit("close", mkIn(t, id, 0, 0), doClose(m, t, id)) }
  // The overview toggle is not offered while a header press is held: overview
  // header clicks (fractional geometry) are covered natively.
  action aKey(t: int, code: int): bool = all {
    m.tm <= t,
    not(m.chrome and code == 4),
    emit("key", mkIn(t, code, 0, 0), doKey(m, t, code)),
  }
  action aWheel(t: int, dx: int, ended: bool): bool = all {
    m.tm <= t,
    emit("wheel", mkIn(t, dx, 0, if (ended) 1 else 0), doWheel(m, t, dx, ended)),
  }
  action aTimer(t: int, serial: int): bool = all { m.tm <= t, emit("timer", mkIn(t, serial, 0, 0), doTimer(m, t, serial)) }
  action aFrame(t: int): bool = all { m.tm <= t, emit("frame", mkIn(t, 0, 0, 0), doFrame(m, t)) }
  action aDown(t: int, b: int): bool = all {
    m.tm <= t,
    m.held == 0,
    m.phase == 0,
    m.mode == 0,
    emit("down", mkIn(t, b, 0, 0), doDown(m, t, b)),
  }
  action aUp(t: int, b: int): bool = all { m.tm <= t, emit("up", mkIn(t, b, 0, 0), doUp(m, t, b)) }
  action aHDown(t: int): bool = all {
    m.tm <= t,
    m.held == 0,
    m.phase == 0,
    m.mode == 0,
    emit("hdown", mkIn(t, 0, 0, 0), doHDown(m, t)),
  }
  action aHUp(t: int): bool = all { m.tm <= t, emit("hup", mkIn(t, 0, 0, 0), doHUp(m, t)) }
  action aDeact(t: int): bool = all { m.tm <= t, emit("deactivate", mkIn(t, 0, 0, 0), doDeact(m, t)) }
  action aDivider(dy: int): bool = emitFixed("divider", mkIn(m.tm, dy, 0, 0), dividerOut(dy))
  action aGlide: bool = emitFixed("glide", mkIn(m.tm, 0, 0, 0), glideOut)

  action step = {
    nondet dt = oneOf(Set(0, 10, 100, 149, 150, 151, 5000))
    nondet id = oneOf(Set(0, 1, 2, 3, 7))
    nondet code = oneOf(Set(0, 1, 2, 3, 4, 5))
    nondet dx = oneOf(Set(-300, -50, 0, 50, 300))
    nondet ser = oneOf(Set(0, 1, 2, 3))
    nondet b = oneOf(Set(0, 1, 3))
    nondet ended = oneOf(Set(true, false))
    nondet dy = oneOf(Set(-10000, -124, 0, 30, 124, 10000))
    val t = m.tm + dt
    any {
      aAdd(t),
      aClose(t, id),
      aKey(t, code),
      aWheel(t, dx, ended),
      aTimer(t, ser),
      aFrame(t),
      aDown(t, b),
      aUp(t, b),
      aHDown(t),
      aHUp(t),
      aDeact(t),
      aDivider(dy),
      aGlide,
    }
  }

  // ----- named runs -----

  run registryTest = init
    .then(aAdd(0)).then(aAdd(0)).then(aAdd(0))
    .then(aClose(0, 1))
    .then(aClose(0, 7))
    .then(aAdd(0))
    .then(aFrame(0))
    .then(aClose(3100, 0))
    .then(aClose(3100, 3))
    .then(aClose(3100, 2))
    .then(aAdd(3100))
    .expect(safe)

  run capacityTest = init
    .then(aAdd(0)).then(aAdd(0)).then(aAdd(0))
    .then(aAdd(0)).then(aAdd(0))
    .then(aClose(0, 0))
    .then(aAdd(0))
    .then(aClose(0, 1)).then(aClose(0, 2)).then(aClose(0, 3))
    .then(aAdd(0))
    .expect(safe)

  run keysTest = init
    .then(aAdd(0)).then(aAdd(0)).then(aAdd(0))
    .then(aKey(0, 0)).then(aKey(0, 1)).then(aKey(0, 1)).then(aKey(0, 1))
    .then(aKey(0, 2)).then(aKey(0, 3)).then(aKey(0, 5))
    .then(aKey(0, 0)).then(aKey(0, 0)).then(aKey(0, 0)).then(aKey(0, 2))
    .then(aFrame(0))
    .then(aKey(3000, 4)).then(aKey(3000, 4))
    .expect(safe)

  run wheelFrameTest = init
    .then(aAdd(0)).then(aAdd(0)).then(aAdd(0)).then(aFrame(0))
    .then(aWheel(3100, 300, false)).then(aFrame(3110))
    .expect(m.pend and m.vis == 300 and m.cam == 600 and m.hv == 300 and safe)
    .then(aTimer(6200, 1)).expect(not(m.pend) and safe)

  run owedReleaseTest = init
    .then(aAdd(0)).then(aFrame(0)).then(aDown(3100, 1))
    .then(aDeact(3110)).expect(m.owned and m.phase == 0 and out[1] == 2 and safe)
    .then(aDeact(3111)).expect(m.owned and out[1] == 0 and safe)
    .then(aUp(3120, 1)).expect(out[0] == 1 and out[1] == 0 and out[2] == 0 and not(m.owned) and safe)
    .then(aUp(3130, 1)).expect(out[0] == 0 and safe)

  // An old Right release is still owed after blur, but a new Left press
  // owns capture. The old release must not end the new header interaction.
  run overlappingReleaseTest = init
    .then(aAdd(0)).then(aFrame(0)).then(aDown(3100, 1))
    .then(aDeact(3110)).then(aHDown(3120))
    .expect(m.owned and m.chrome and out[1] == 1 and safe)
    .then(aUp(3130, 1))
    .expect(not(m.owned) and m.chrome and out[0] == 1 and out[1] == 0 and safe)
    .then(aHUp(3140)).expect(not(m.chrome) and out[1] == 2 and safe)

  run wheelTest = init
    .then(aAdd(0)).then(aAdd(0)).then(aAdd(0))
    .then(aFrame(0))
    .then(aWheel(3200, 50, false))
    .then(aWheel(3300, 50, false))
    .then(aTimer(3449, 2))
    .then(aTimer(3450, 2))
    .then(aWheel(3500, -300, false))
    .then(aWheel(3510, 0, true))
    .then(aWheel(3520, 700, true))
    .then(aWheel(3530, 0, false))
    .then(aFrame(3530))
    .expect(safe)

  run staleTimerTest = init
    .then(aAdd(0)).then(aAdd(0))
    .then(aFrame(0))
    .then(aTimer(3000, 1))
    .then(aWheel(3100, 50, false))
    .then(aWheel(3200, 50, false))
    .then(aTimer(3250, 1))
    .then(aTimer(3349, 2))
    .then(aKey(3350, 0))
    .then(aTimer(3400, 2))
    .then(aWheel(3500, -50, false))
    .then(aTimer(3650, 3))
    .then(aTimer(3650, 3))
    .then(aTimer(3650, 3))
    .expect(safe)

  run overviewTest = init
    .then(aAdd(0)).then(aAdd(0))
    .then(aFrame(0))
    .then(aWheel(3100, 50, false))
    .then(aKey(3200, 4))
    .then(aWheel(3300, 300, false))
    .then(aTimer(3500, 1))
    .then(aFrame(3500))
    .then(aKey(6500, 4))
    .then(aWheel(6600, 50, false))
    .then(aFrame(6600))
    .expect(safe)

  run dividerTest = init
    .then(aDivider(124)).then(aDivider(-124)).then(aDivider(0))
    .then(aDivider(30)).then(aDivider(10000)).then(aDivider(-10000))
    .expect(safe)

  run captureTest = init
    .then(aAdd(0)).then(aAdd(0)).then(aAdd(0))
    .then(aDown(0, 1)).then(aUp(0, 1))
    .then(aFrame(0))
    .then(aDown(3100, 3)).then(aUp(3100, 3))
    .then(aDown(3200, 0)).then(aWheel(3300, 50, false)).then(aUp(3400, 0))
    .then(aWheel(3500, 50, false))
    .then(aTimer(3650, 1))
    .then(aFrame(3650))
    .then(aDown(6700, 1)).then(aKey(6710, 0)).then(aUp(6720, 0)).then(aUp(6730, 1))
    .expect(safe)

  run replayClickTest = init
    .then(aAdd(0)).then(aAdd(0)).then(aAdd(0))
    .then(aFrame(0))
    .then(aDown(3100, 1)).then(aUp(3110, 1))
    .then(aKey(3200, 0))
    .then(aFrame(3200))
    .then(aDown(6300, 1)).then(aKey(6310, 1)).then(aUp(6320, 1))
    .then(aFrame(6400))
    .then(aWheel(9500, 50, false))
    .then(aDown(9600, 1)).then(aUp(9610, 1))
    .then(aFrame(9700))
    .expect(safe)

  run glideTest = init
    .then(aGlide).then(aGlide)
    .then(aAdd(0)).then(aFrame(0)).then(aGlide)
    .expect(safe)

  run deactivateTest = init
    .then(aAdd(0)).then(aAdd(0)).then(aAdd(0))
    .then(aFrame(0))
    .then(aWheel(3100, 50, false))
    .then(aDeact(3200))
    .then(aTimer(3300, 1))
    .then(aFrame(3300))
    .then(aDown(6400, 1)).then(aDeact(6410)).then(aUp(6420, 1))
    .then(aDeact(6430))
    .expect(safe)

  run headerClickTest = init
    .then(aAdd(0)).then(aAdd(0)).then(aAdd(0)).then(aFrame(0))
    .then(aHDown(3100))
    .expect(m.chrome and out[0] == 1 and out[1] == 1 and safe)
    .then(aHUp(3110))
    .expect(not(m.chrome) and out[0] == 1 and out[1] == 2 and m.focus == 1 and safe)
    .then(aHUp(3120)).expect(out[0] == 0 and out[1] == 0 and safe)

  run chromeEndsTest = init
    .then(aAdd(0)).then(aAdd(0)).then(aAdd(0)).then(aFrame(0))
    .then(aHDown(3100)).then(aUp(3110, 0))
    .expect(not(m.chrome) and out[0] == 0 and out[1] == 2 and safe)
    .then(aHDown(3120)).then(aClose(3130, 1))
    .expect(not(m.chrome) and out[1] == 2 and m.held % 2 == 1 and safe)
    .then(aUp(3140, 0)).expect(out[1] == 0 and safe)
    .then(aFrame(3150)).then(aHDown(6200)).then(aDeact(6210))
    .expect(not(m.chrome) and out[1] == 2 and m.held == 0 and safe)
    .then(aHUp(6220)).expect(out[0] == 0 and out[1] == 0 and safe)

  run staleHeaderPressTest = init
    .then(aAdd(0)).then(aAdd(0)).then(aFrame(0))
    .then(aKey(3100, 0))
    .then(aHDown(3110))
    .expect(status == 5 and not(m.chrome) and out[0] == 0 and out[1] == 0 and safe)
    .then(aHUp(3120))
    .then(aFrame(3130))
    .then(aHDown(6200)).expect(m.chrome and safe)
    .then(aKey(6210, 1))
    .then(aHUp(6220))
    .expect(not(m.chrome) and out[0] == 0 and out[1] == 2 and safe)

  run visibilityTest = init
    .then(aAdd(0)).then(aAdd(0)).then(aAdd(0))
    .then(aFrame(0))
    .then(aFrame(3100))
    .then(aAdd(6100)).then(aFrame(6100))
    .then(aClose(9200, 0)).then(aFrame(9200))
    .then(aKey(12300, 4)).then(aFrame(12300))
    .then(aKey(15400, 4)).then(aFrame(15400))
    .expect(safe)
}
