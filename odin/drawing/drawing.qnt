// Bounded, implementation-independent model of the drawing canvas
// (odin/drawing/drawing.odin, ported from crates/emaki-core/src/canvas.rs).
//
// Shapes come from a fixed kind catalog, written here by hand. The replay
// builds the real production kinds from its own catalog and compares ordered
// contents, so a wrong box on either side shows up as a state mismatch.
//
//   kind  variant   geometry                                   box (x0,y0,x1,y1)
//   0     Freehand  []                                         none
//   1     Freehand  [(2,2)]                                    (2,2,2,2)
//   2     Freehand  [(0,0),(10,5),(4,12)]                      (0,0,10,12)
//   3     Rect      (0,0)-(10,10)                              (0,0,10,10)
//   4     Ellipse   (8,2)-(2,8)  reversed corners              (2,2,8,8)
//   5     Line      (5,5)-(5,5)  degenerate                    (5,5,5,5)
//   6     Arrow     (12,3)-(6,-1)                              (6,-1,12,3)
//   7     Text      origin (1,1) w 4 h -2   inverted extents   (1,1,5,-1)
//   8     Text      origin (3,3) w 0 h 0    zero extents       (3,3,3,3)
//
// Colors: 0 default pen (136,192,208,255)/255, 1 red, 2 brown. Fills: -1 absent,
// 0 transparent black (present), 1 red, 2 half green. Widths are tenths of a
// pixel: stored width = max(width, 10). Zoom is a percentage (100 = 1.0).
// Pan values, probes and zoom percentages are chosen so that every projection
// is exact in f32 except zoom 20 (0.2), which the replay compares by tolerance.
//
// Each row records the operation, every input, the result, the full state with
// ordered snapshot stacks (top = last), probes of the current state at the
// input probe point, and witness copies of the pre-state.
module drawing {
  type Shape = { id: int, kind: int, stroke: int, fill: int, width: int }
  type Box = { has: bool, x0: int, y0: int, x1: int, y1: int }
  type Hit = { on: bool, id: int }
  type Doc = {
    shapes: List[Shape], undo_s: List[List[Shape]], redo_s: List[List[Shape]],
    next_id: int, sel_on: bool, sel_id: int,
    tool: int, color: int, width: int, cx: int, cy: int, cz: int
  }
  type Inp = {
    op: str, a_kind: int, a_fill: int, a_id: int, a_on: bool, a_val: int,
    a_pan_x: int, a_pan_y: int, a_ids: List[int], px: int, py: int
  }
  type Res = { ok: bool, err: str, rid: int }
  type Scan = { seen: Set[int], dup: int, found: bool }

  pure val M: int = 18446744073709551615
  pure val KINDS: int = 9

  pure val KB: List[Box] = List(
    { has: false, x0: 0, y0: 0, x1: 0, y1: 0 },
    { has: true, x0: 2, y0: 2, x1: 2, y1: 2 },
    { has: true, x0: 0, y0: 0, x1: 10, y1: 12 },
    { has: true, x0: 0, y0: 0, x1: 10, y1: 10 },
    { has: true, x0: 2, y0: 2, x1: 8, y1: 8 },
    { has: true, x0: 5, y0: 5, x1: 5, y1: 5 },
    { has: true, x0: 6, y0: -1, x1: 12, y1: 3 },
    { has: true, x0: 1, y0: 1, x1: 5, y1: -1 },
    { has: true, x0: 3, y0: 3, x1: 3, y1: 3 }
  )

  pure val PXS: Set[int] = Set(-2, 0, 2, 5, 10, 12)
  pure val PYS: Set[int] = Set(-1, 0, 2, 5, 8, 12)
  pure val FILLS: Set[int] = Set(-1, 0, 1, 2)
  pure val WIDTHS: Set[int] = Set(5, 10, 25, 70)
  pure val ZIN: Set[int] = Set(-100, 0, 10, 20, 50, 100, 400, 500)
  pure val ZCAM: Set[int] = Set(25, 50, 100, 200, 400, -100, 0)
  pure val PANS: Set[int] = Set(-4, 0, 2, 8)
  pure val I0: Inp = {
    op: "", a_kind: 0, a_fill: 0, a_id: 0, a_on: false, a_val: 0,
    a_pan_x: 0, a_pan_y: 0, a_ids: List(), px: 0, py: 0
  }

  var op: str
  var a_kind: int
  var a_fill: int
  var a_id: int
  var a_on: bool
  var a_val: int
  var a_pan_x: int
  var a_pan_y: int
  var a_ids: List[int]
  var p_x: int
  var p_y: int
  var ok: bool
  var err: str
  var res_id: int
  var shapes: List[Shape]
  var undo_s: List[List[Shape]]
  var redo_s: List[List[Shape]]
  var next_id: int
  var sel_on: bool
  var sel_id: int
  var tool: int
  var color: int
  var width: int
  var cam_x: int
  var cam_y: int
  var cam_z: int
  var hit_on: bool
  var hit_id: int
  var w2s_x: int
  var w2s_y: int
  var s2w_ok: bool
  var s2w_x: int
  var s2w_y: int
  var pre_shapes: List[Shape]
  var pre_undo_s: List[List[Shape]]
  var pre_redo_s: List[List[Shape]]
  var pre_next: int
  var pre_sel_on: bool
  var pre_sel_id: int

  // ----- pure helpers -----

  pure def imax(a: int, b: int): int = if (a > b) a else b
  pure def imin(a: int, b: int): int = if (a < b) a else b

  pure def shapeContains(k: int, px: int, py: int): bool = {
    val b = KB.nth(k)
    b.has and px >= b.x0 and px <= b.x1 and py >= b.y0 and py <= b.y1
  }

  // Later shapes win: fold in z-order keeping the last containing shape.
  pure def hit_of(sh: List[Shape], px: int, py: int): Hit =
    sh.foldl({ on: false, id: 0 }, (acc, s) => if (shapeContains(s.kind, px, py)) { on: true, id: s.id } else acc)

  pure def has_id(sh: List[Shape], id: int): bool = sh.foldl(false, (a, s) => a or s.id == id)

  pure def distinct_ids(sh: List[Shape]): bool =
    sh.foldl(true, (acc, s) => acc and length(sh.select(t => t.id == s.id)) == 1)

  pure def snap_ok(sh: List[Shape], nxt: int): bool =
    distinct_ids(sh) and sh.foldl(true, (acc, s) => acc and s.id >= 0 and s.id < nxt)

  // First repeated occurrence in input order.
  pure def scan_dup(ids: List[int]): Scan =
    ids.foldl({ seen: Set(), dup: 0, found: false }, (st, i) =>
      if (st.found) st
      else if (st.seen.contains(i)) { seen: st.seen, dup: i, found: true }
      else { seen: st.seen.union(Set(i)), dup: 0, found: false })

  pure def max_id(ids: List[int]): int = ids.foldl(0, (a, i) => imax(a, i))

  pure def has_max(ids: List[int]): bool = ids.foldl(false, (a, i) => a or i == M)

  pure def restored(ids: List[int]): List[Shape] =
    range(0, length(ids)).foldl(List(), (acc, j) =>
      acc.append({ id: ids.nth(j), kind: j % KINDS, stroke: 0, fill: -1, width: 25 }))

  pure def last_of(l: List[List[Shape]]): List[Shape] = l.nth(length(l) - 1)
  pure def init_of(l: List[List[Shape]]): List[List[Shape]] = l.slice(0, length(l) - 1)

  val cur: Doc = {
    shapes: shapes, undo_s: undo_s, redo_s: redo_s, next_id: next_id,
    sel_on: sel_on, sel_id: sel_id, tool: tool, color: color, width: width,
    cx: cam_x, cy: cam_y, cz: cam_z
  }

  // ----- the single place that writes the row -----

  action commit(i: Inp, d: Doc, r: Res): bool = {
    val h = hit_of(d.shapes, i.px, i.py)
    all {
      op' = i.op,
      a_kind' = i.a_kind,
      a_fill' = i.a_fill,
      a_id' = i.a_id,
      a_on' = i.a_on,
      a_val' = i.a_val,
      a_pan_x' = i.a_pan_x,
      a_pan_y' = i.a_pan_y,
      a_ids' = i.a_ids,
      p_x' = i.px,
      p_y' = i.py,
      ok' = r.ok,
      err' = r.err,
      res_id' = r.rid,
      shapes' = d.shapes,
      undo_s' = d.undo_s,
      redo_s' = d.redo_s,
      next_id' = d.next_id,
      sel_on' = d.sel_on,
      sel_id' = d.sel_id,
      tool' = d.tool,
      color' = d.color,
      width' = d.width,
      cam_x' = d.cx,
      cam_y' = d.cy,
      cam_z' = d.cz,
      hit_on' = h.on,
      hit_id' = h.id,
      w2s_x' = (i.px - d.cx) * d.cz,
      w2s_y' = (i.py - d.cy) * d.cz,
      s2w_ok' = d.cz != 0,
      s2w_x' = if (d.cz == 0) 0 else i.px * 4 * 100 / d.cz + d.cx,
      s2w_y' = if (d.cz == 0) 0 else i.py * 4 * 100 / d.cz + d.cy,
      pre_shapes' = shapes,
      pre_undo_s' = undo_s,
      pre_redo_s' = redo_s,
      pre_next' = next_id,
      pre_sel_on' = sel_on,
      pre_sel_id' = sel_id,
    }
  }

  action init: bool = all {
    op' = "init",
    a_kind' = 0,
    a_fill' = 0,
    a_id' = 0,
    a_on' = false,
    a_val' = 0,
    a_pan_x' = 0,
    a_pan_y' = 0,
    a_ids' = List(),
    p_x' = 0,
    p_y' = 0,
    ok' = true,
    err' = "none",
    res_id' = 0,
    shapes' = List(),
    undo_s' = List(),
    redo_s' = List(),
    next_id' = 1,
    sel_on' = false,
    sel_id' = 0,
    tool' = 1,
    color' = 0,
    width' = 25,
    cam_x' = 0,
    cam_y' = 0,
    cam_z' = 100,
    hit_on' = false,
    hit_id' = 0,
    w2s_x' = 0,
    w2s_y' = 0,
    s2w_ok' = true,
    s2w_x' = 0,
    s2w_y' = 0,
    pre_shapes' = List(),
    pre_undo_s' = List(),
    pre_redo_s' = List(),
    pre_next' = 1,
    pre_sel_on' = false,
    pre_sel_id' = 0,
  }

  // ----- actions -----

  action add_a(k: int, f: int, px: int, py: int): bool = {
    val i = { ...I0, op: "add", a_kind: k, a_fill: f, px: px, py: py }
    val sh: Shape = { id: next_id, kind: k, stroke: color, fill: f, width: imax(width, 10) }
    if (next_id == M)
      commit(i, cur, { ok: false, err: "id_exhausted", rid: 0 })
    else
      commit(i,
        { ...cur, shapes: shapes.append(sh), undo_s: undo_s.append(shapes), redo_s: List(), next_id: next_id + 1 },
        { ok: true, err: "none", rid: next_id })
  }

  action delete_a(id: int, px: int, py: int): bool = {
    val i = { ...I0, op: "delete", a_id: id, px: px, py: py }
    if (not(has_id(shapes, id)))
      commit(i, cur, { ok: false, err: "none", rid: 0 })
    else {
      val hit_sel = sel_on and sel_id == id
      commit(i,
        { ...cur,
          shapes: shapes.select(s => s.id != id),
          undo_s: undo_s.append(shapes),
          redo_s: List(),
          sel_on: sel_on and sel_id != id,
          sel_id: if (hit_sel) 0 else sel_id },
        { ok: true, err: "none", rid: 0 })
    }
  }

  action clear_a(px: int, py: int): bool = {
    val i = { ...I0, op: "clear", px: px, py: py }
    if (length(shapes) == 0)
      commit(i, cur, { ok: false, err: "none", rid: 0 })
    else
      commit(i,
        { ...cur, shapes: List(), undo_s: undo_s.append(shapes), redo_s: List(), sel_on: false, sel_id: 0 },
        { ok: true, err: "none", rid: 0 })
  }

  action undo_a(px: int, py: int): bool = {
    val i = { ...I0, op: "undo", px: px, py: py }
    if (length(undo_s) == 0)
      commit(i, cur, { ok: false, err: "none", rid: 0 })
    else
      commit(i,
        { ...cur, shapes: last_of(undo_s), undo_s: init_of(undo_s), redo_s: redo_s.append(shapes) },
        { ok: true, err: "none", rid: 0 })
  }

  action redo_a(px: int, py: int): bool = {
    val i = { ...I0, op: "redo", px: px, py: py }
    if (length(redo_s) == 0)
      commit(i, cur, { ok: false, err: "none", rid: 0 })
    else
      commit(i,
        { ...cur, shapes: last_of(redo_s), redo_s: init_of(redo_s), undo_s: undo_s.append(shapes) },
        { ok: true, err: "none", rid: 0 })
  }

  action probe_a(px: int, py: int): bool =
    commit({ ...I0, op: "probe", px: px, py: py }, cur, { ok: true, err: "none", rid: 0 })

  action tool_a(v: int, px: int, py: int): bool =
    commit({ ...I0, op: "tool", a_val: v, px: px, py: py }, { ...cur, tool: v }, { ok: true, err: "none", rid: 0 })

  action color_a(v: int, px: int, py: int): bool =
    commit({ ...I0, op: "color", a_val: v, px: px, py: py }, { ...cur, color: v }, { ok: true, err: "none", rid: 0 })

  action width_a(v: int, px: int, py: int): bool =
    commit({ ...I0, op: "width", a_val: v, px: px, py: py }, { ...cur, width: v }, { ok: true, err: "none", rid: 0 })

  // set_zoom clamps to [20, 400] percent.
  action zoom_a(v: int, px: int, py: int): bool =
    commit({ ...I0, op: "zoom", a_val: v, px: px, py: py },
      { ...cur, cz: imax(20, imin(v, 400)) }, { ok: true, err: "none", rid: 0 })

  // Direct camera assignment: restored cameras are preserved verbatim.
  action camera_a(x: int, y: int, z: int, px: int, py: int): bool =
    commit({ ...I0, op: "camera", a_pan_x: x, a_pan_y: y, a_val: z, px: px, py: py },
      { ...cur, cx: x, cy: y, cz: z }, { ok: true, err: "none", rid: 0 })

  action select_a(on: bool, id: int, px: int, py: int): bool =
    commit({ ...I0, op: "select", a_on: on, a_id: id, px: px, py: py },
      { ...cur, sel_on: on, sel_id: if (on) id else 0 }, { ok: true, err: "none", rid: 0 })

  // Restore builds a fresh document; a rejected restore keeps the old one.
  action restore_a(ids: List[int], cx: int, cy: int, cz: int, px: int, py: int): bool = {
    val i = { ...I0, op: "restore", a_ids: ids, a_pan_x: cx, a_pan_y: cy, a_val: cz, px: px, py: py }
    val sc = scan_dup(ids)
    if (sc.found)
      commit(i, cur, { ok: false, err: "duplicate", rid: sc.dup })
    else if (has_max(ids))
      commit(i, cur, { ok: false, err: "exhausted", rid: 0 })
    else
      commit(i,
        { shapes: restored(ids), undo_s: List(), redo_s: List(),
          next_id: if (length(ids) == 0) 1 else max_id(ids) + 1,
          sel_on: false, sel_id: 0, tool: 1, color: 0, width: 25, cx: cx, cy: cy, cz: cz },
        { ok: true, err: "none", rid: 0 })
  }

  // ----- nondeterministic steps -----

  action add_any = {
    nondet k = 0.to(KINDS - 1).oneOf()
    nondet f = FILLS.oneOf()
    nondet px = PXS.oneOf()
    nondet py = PYS.oneOf()
    all { next_id < 8, add_a(k, f, px, py) }
  }

  action delete_any = {
    nondet id = 0.to(8).oneOf()
    nondet px = PXS.oneOf()
    nondet py = PYS.oneOf()
    delete_a(id, px, py)
  }

  action clear_any = {
    nondet px = PXS.oneOf()
    nondet py = PYS.oneOf()
    clear_a(px, py)
  }

  action undo_any = {
    nondet px = PXS.oneOf()
    nondet py = PYS.oneOf()
    undo_a(px, py)
  }

  action redo_any = {
    nondet px = PXS.oneOf()
    nondet py = PYS.oneOf()
    redo_a(px, py)
  }

  action probe_any = {
    nondet px = PXS.oneOf()
    nondet py = PYS.oneOf()
    probe_a(px, py)
  }

  action tool_any = {
    nondet v = 0.to(5).oneOf()
    nondet px = PXS.oneOf()
    nondet py = PYS.oneOf()
    tool_a(v, px, py)
  }

  action color_any = {
    nondet v = 0.to(2).oneOf()
    nondet px = PXS.oneOf()
    nondet py = PYS.oneOf()
    color_a(v, px, py)
  }

  action width_any = {
    nondet v = WIDTHS.oneOf()
    nondet px = PXS.oneOf()
    nondet py = PYS.oneOf()
    width_a(v, px, py)
  }

  action zoom_any = {
    nondet v = ZIN.oneOf()
    nondet px = PXS.oneOf()
    nondet py = PYS.oneOf()
    zoom_a(v, px, py)
  }

  action camera_any = {
    nondet x = PANS.oneOf()
    nondet y = PANS.oneOf()
    nondet z = ZCAM.oneOf()
    nondet px = PXS.oneOf()
    nondet py = PYS.oneOf()
    camera_a(x, y, z, px, py)
  }

  action select_any = {
    nondet on = Set(true, false).oneOf()
    nondet id = 0.to(8).oneOf()
    nondet px = PXS.oneOf()
    nondet py = PYS.oneOf()
    select_a(on, id, px, py)
  }

  action step = any {
    add_any,
    delete_any,
    clear_any,
    undo_any,
    redo_any,
    probe_any,
    tool_any,
    color_any,
    width_any,
    zoom_any,
    camera_any,
    select_any,
  }

  // ----- independent invariants -----

  val same_doc: bool =
    shapes == pre_shapes and undo_s == pre_undo_s and redo_s == pre_redo_s and
    next_id == pre_next and sel_on == pre_sel_on and sel_id == pre_sel_id

  val same_lists: bool =
    shapes == pre_shapes and undo_s == pre_undo_s and redo_s == pre_redo_s and next_id == pre_next

  // Unique IDs below next in the list and in every snapshot, with canonical absence.
  val inv_ids: bool =
    snap_ok(shapes, next_id) and
    undo_s.foldl(true, (a, l) => a and snap_ok(l, next_id)) and
    redo_s.foldl(true, (a, l) => a and snap_ok(l, next_id)) and
    (not(sel_on) implies sel_id == 0) and
    (not(hit_on) implies hit_id == 0)

  // The last containing shape in z-order, computed by filtering instead of folding.
  val inv_hit: bool = {
    val hs = shapes.select(s => shapeContains(s.kind, p_x, p_y))
    if (length(hs) == 0) not(hit_on)
    else hit_on and hit_id == hs.nth(length(hs) - 1).id
  }

  val inv_projection: bool = and {
    w2s_x == (p_x - cam_x) * cam_z,
    w2s_y == (p_y - cam_y) * cam_z,
    s2w_ok == (cam_z != 0),
    cam_z == 0 implies (s2w_x == 0 and s2w_y == 0),
    cam_z != 0 implies (s2w_x == p_x * 400 / cam_z + cam_x and s2w_y == p_y * 400 / cam_z + cam_y),
  }

  val inv_init: bool =
    op == "init" implies and {
      shapes == List(), undo_s == List(), redo_s == List(), next_id == 1, not(sel_on),
      tool == 1, color == 0, width == 25, cam_x == 0, cam_y == 0, cam_z == 100, ok,
    }

  val inv_add: bool =
    op == "add" implies
      (if (ok) (and {
        err == "none",
        pre_next != M,
        length(shapes) == length(pre_shapes) + 1,
        shapes == pre_shapes.append(shapes.nth(length(shapes) - 1)),
        shapes.nth(length(shapes) - 1).id == pre_next,
        res_id == pre_next,
        next_id == pre_next + 1,
        shapes.nth(length(shapes) - 1).kind == a_kind,
        shapes.nth(length(shapes) - 1).fill == a_fill,
        shapes.nth(length(shapes) - 1).stroke == color,
        shapes.nth(length(shapes) - 1).width == imax(width, 10),
        undo_s == pre_undo_s.append(pre_shapes),
        redo_s == List(),
        sel_on == pre_sel_on and sel_id == pre_sel_id,
      }) else (and {
        err == "id_exhausted",
        pre_next == M,
        same_doc,
      }))

  val inv_delete: bool =
    op == "delete" implies
      (if (ok) (and {
        has_id(pre_shapes, a_id),
        shapes == pre_shapes.select(s => s.id != a_id),
        length(shapes) == length(pre_shapes) - 1,
        undo_s == pre_undo_s.append(pre_shapes),
        redo_s == List(),
        next_id == pre_next,
        sel_on == (pre_sel_on and pre_sel_id != a_id),
        (pre_sel_on and pre_sel_id == a_id) implies not(sel_on),
        (not(pre_sel_on) or pre_sel_id != a_id) implies (sel_on == pre_sel_on and sel_id == pre_sel_id),
      }) else (and {
        not(has_id(pre_shapes, a_id)),
        same_doc,
      }))

  val inv_clear: bool =
    op == "clear" implies
      (if (ok) (and {
        length(pre_shapes) > 0,
        shapes == List(),
        undo_s == pre_undo_s.append(pre_shapes),
        redo_s == List(),
        next_id == pre_next,
        not(sel_on),
      }) else (and {
        length(pre_shapes) == 0,
        same_doc,
      }))

  val inv_undo: bool =
    op == "undo" implies
      (if (ok) (and {
        length(pre_undo_s) > 0,
        shapes == last_of(pre_undo_s),
        undo_s == init_of(pre_undo_s),
        redo_s == pre_redo_s.append(pre_shapes),
        next_id == pre_next,
        sel_on == pre_sel_on and sel_id == pre_sel_id,
      }) else (and {
        length(pre_undo_s) == 0,
        same_doc,
      }))

  val inv_redo: bool =
    op == "redo" implies
      (if (ok) (and {
        length(pre_redo_s) > 0,
        shapes == last_of(pre_redo_s),
        redo_s == init_of(pre_redo_s),
        undo_s == pre_undo_s.append(pre_shapes),
        next_id == pre_next,
        sel_on == pre_sel_on and sel_id == pre_sel_id,
      }) else (and {
        length(pre_redo_s) == 0,
        same_doc,
      }))

  // Metadata changes never create or move history and never touch the shapes.
  val inv_meta: bool =
    (op == "probe" or op == "tool" or op == "color" or op == "width" or op == "zoom" or
     op == "camera" or op == "select") implies (ok and same_lists)

  val inv_meta_values: bool = and {
    op == "tool" implies tool == a_val,
    op == "color" implies color == a_val,
    op == "width" implies width == a_val,
    op == "zoom" implies cam_z == imax(20, imin(a_val, 400)),
    op == "camera" implies (cam_x == a_pan_x and cam_y == a_pan_y and cam_z == a_val),
    op == "select" implies (sel_on == a_on and sel_id == (if (a_on) a_id else 0)),
    (op == "probe" or op == "tool" or op == "color" or op == "width" or op == "zoom" or op == "camera")
      implies (sel_on == pre_sel_on and sel_id == pre_sel_id),
  }

  val inv_restore: bool =
    op == "restore" implies
      (if (ok) (and {
        err == "none",
        not(scan_dup(a_ids).found),
        not(has_max(a_ids)),
        shapes == restored(a_ids),
        undo_s == List(),
        redo_s == List(),
        next_id == (if (length(a_ids) == 0) 1 else max_id(a_ids) + 1),
        not(sel_on),
        cam_x == a_pan_x and cam_y == a_pan_y and cam_z == a_val,
        tool == 1 and color == 0 and width == 25,
      }) else (and {
        (err == "duplicate" and scan_dup(a_ids).found and res_id == scan_dup(a_ids).dup) or
        (err == "exhausted" and not(scan_dup(a_ids).found) and has_max(a_ids)),
        same_doc,
      }))

  val safe: bool = and {
    inv_ids,
    inv_hit,
    inv_projection,
    inv_init,
    inv_add,
    inv_delete,
    inv_clear,
    inv_undo,
    inv_redo,
    inv_meta,
    inv_meta_values,
    inv_restore,
  }

  // ----- deterministic traces (replayable witnesses) -----

  // Rust canvas_restore_ids: empty, [3,7], unsorted and zero IDs, duplicates,
  // maximum ID, and the last issuable ID M - 1.
  run restore_run = init
    .then(restore_a(List(), 0, 0, 100, 0, 0))
    .expect(ok and next_id == 1 and shapes == List())
    .then(add_a(2, -1, 0, 0))
    .expect(res_id == 1 and next_id == 2)
    .then(restore_a(List(3, 7), 2, -4, 50, 5, 5))
    .expect(ok and next_id == 8 and length(shapes) == 2 and undo_s == List() and cam_z == 50)
    .then(add_a(3, -1, 5, 5))
    .expect(res_id == 8 and next_id == 9)
    .then(restore_a(List(5, 0, 2), 0, 0, 100, 0, 0))
    .expect(ok and next_id == 6 and shapes.nth(1).id == 0)
    .then(restore_a(List(M, 3, 3), 0, 0, 100, 0, 0))
    .expect(not(ok) and err == "duplicate" and res_id == 3 and next_id == 6)
    .then(restore_a(List(1, 2, 2, 1), 0, 0, 100, 0, 0))
    .expect(err == "duplicate" and res_id == 2)
    .then(restore_a(List(2, 1, 1, 2), 0, 0, 100, 0, 0))
    .expect(err == "duplicate" and res_id == 1)
    .then(restore_a(List(M), 0, 0, 100, 0, 0))
    .expect(not(ok) and err == "exhausted" and next_id == 6)
    .then(restore_a(List(M - 2), 0, 0, 100, 0, 0))
    .expect(ok and next_id == M - 1)
    .then(add_a(0, -1, 0, 0))
    .expect(ok and res_id == M - 1 and next_id == M)
    .then(add_a(0, -1, 0, 0))
    .expect(not(ok) and err == "id_exhausted" and next_id == M and length(shapes) == 2)
    .then(undo_a(0, 0))
    .expect(ok and length(shapes) == 1 and next_id == M)
    .then(add_a(0, -1, 0, 0))
    .expect(not(ok) and err == "id_exhausted" and length(redo_s) == 1)
    .then(redo_a(0, 0))
    .expect(ok and length(shapes) == 2)

  // Rust hit_test_excludes_outside_bbox plus every box rule.
  run bounds_run = init
    .then(add_a(3, -1, 10, 5)).expect(hit_on and hit_id == 1)
    .then(probe_a(12, 5)).expect(not(hit_on))
    .then(probe_a(0, 0)).expect(hit_on and hit_id == 1)
    .then(probe_a(10, 10)).expect(hit_on and hit_id == 1)
    .then(probe_a(-1, 0)).expect(not(hit_on))
    .then(probe_a(0, 11)).expect(not(hit_on))
    .then(add_a(4, -1, 2, 8)).expect(hit_on and hit_id == 2)
    .then(add_a(5, -1, 5, 5)).expect(hit_on and hit_id == 3)
    .then(add_a(6, -1, 12, 3)).expect(hit_on and hit_id == 4)
    .then(probe_a(12, 4)).expect(not(hit_on))
    .then(add_a(0, -1, 12, 3)).expect(hit_on and hit_id == 4)
    .then(add_a(1, -1, 2, 2)).expect(hit_on and hit_id == 6)
    .then(add_a(2, -1, 10, 12)).expect(hit_on and hit_id == 7)
    .then(add_a(7, -1, 3, 0)).expect(hit_on and hit_id == 7)
    .then(probe_a(3, 1)).expect(hit_on and hit_id == 7)
    .then(add_a(8, -1, 3, 3)).expect(hit_on and hit_id == 9)
    .then(probe_a(4, 3)).expect(hit_on and hit_id == 7)

  // Rust canvas_add_hit_test_and_undo_redo, then overlap with a lower ID on top.
  run overlap_run = init
    .then(undo_a(0, 0)).expect(not(ok) and shapes == List())
    .then(add_a(3, -1, 5, 5)).expect(hit_on and hit_id == 1)
    .then(probe_a(20, 20)).expect(not(hit_on))
    .then(undo_a(5, 5)).expect(ok and shapes == List() and not(hit_on))
    .then(redo_a(5, 5)).expect(ok and length(shapes) == 1 and hit_id == 1)
    .then(restore_a(List(30, 20, 10, 5, 1), 0, 0, 100, 5, 5))
    .expect(ok and hit_on and hit_id == 1 and next_id == 31)
    .then(probe_a(20, 20)).expect(not(hit_on))
    .then(delete_a(1, 5, 5)).expect(ok and hit_on and hit_id == 5)
    .then(undo_a(5, 5)).expect(ok and hit_on and hit_id == 1)
    .then(redo_a(5, 5)).expect(ok and hit_on and hit_id == 5)

  run history_run = init
    .then(add_a(3, -1, 0, 0))
    .then(add_a(4, 0, 0, 0))
    .then(add_a(5, 1, 0, 0))
    .then(select_a(true, 2, 0, 0))
    .then(delete_a(2, 0, 0))
    .expect(ok and not(sel_on) and length(shapes) == 2 and length(undo_s) == 4)
    .then(select_a(true, 3, 0, 0))
    .then(delete_a(2, 0, 0))
    .expect(not(ok) and sel_on and sel_id == 3 and length(undo_s) == 4)
    .then(undo_a(0, 0))
    .expect(length(shapes) == 3 and sel_on and sel_id == 3 and length(redo_s) == 1)
    .then(delete_a(99, 0, 0))
    .expect(not(ok) and length(redo_s) == 1 and length(undo_s) == 3)
    .then(redo_a(0, 0))
    .expect(ok and length(shapes) == 2 and length(undo_s) == 4)
    .then(clear_a(0, 0))
    .expect(ok and length(shapes) == 0 and not(sel_on) and length(undo_s) == 5)
    .then(clear_a(0, 0))
    .expect(not(ok) and length(undo_s) == 5)
    .then(undo_a(0, 0)).then(undo_a(0, 0)).then(undo_a(0, 0)).then(undo_a(0, 0)).then(undo_a(0, 0))
    .expect(shapes == List() and undo_s == List() and length(redo_s) == 5)
    .then(undo_a(0, 0)).expect(not(ok) and length(redo_s) == 5)
    .then(redo_a(0, 0)).then(redo_a(0, 0)).then(redo_a(0, 0)).then(redo_a(0, 0)).then(redo_a(0, 0))
    .expect(shapes == List() and redo_s == List() and length(undo_s) == 5)
    .then(redo_a(0, 0)).expect(not(ok))
    .then(undo_a(0, 0))
    .then(tool_a(3, 0, 0))
    .then(color_a(2, 0, 0))
    .then(width_a(70, 0, 0))
    .then(redo_a(0, 0))
    .expect(tool == 3 and color == 2 and width == 70 and shapes == List())
    .then(undo_a(0, 0))
    .then(add_a(3, 2, 0, 0))
    .expect(ok and res_id == 4 and next_id == 5 and redo_s == List()
      and shapes.nth(2).stroke == 2 and shapes.nth(2).width == 70 and shapes.nth(2).fill == 2)

  run camera_run = init
    .expect(cam_x == 0 and cam_y == 0 and cam_z == 100 and w2s_x == 0 and s2w_ok)
    .then(camera_a(-4, 2, 100, 10, 5))
    .expect(w2s_x == 1400 and w2s_y == 300 and s2w_x == 36 and s2w_y == 22)
    .then(camera_a(8, 0, 50, 10, 5))
    .expect(w2s_x == 100 and w2s_y == 250 and s2w_x == 88 and s2w_y == 40)
    .then(camera_a(0, 0, 400, 5, 5))
    .expect(w2s_x == 2000 and s2w_x == 5)
    .then(zoom_a(-100, 5, 5)).expect(cam_z == 20 and w2s_x == 100)
    .then(zoom_a(500, 5, 5)).expect(cam_z == 400)
    .then(zoom_a(10, 5, 5)).expect(cam_z == 20 and s2w_x == 100)
    .then(zoom_a(50, 5, 5)).expect(cam_z == 50)
    .then(zoom_a(400, 5, 5)).expect(cam_z == 400)
    .then(camera_a(0, 0, 0, 5, 5))
    .expect(cam_z == 0 and w2s_x == 0 and not(s2w_ok) and s2w_x == 0 and s2w_y == 0)
    .then(camera_a(2, 2, -100, 5, 5))
    .expect(cam_z == -100 and w2s_x == -300 and s2w_ok and s2w_x == -18)
    .then(zoom_a(0, 5, 5)).expect(cam_z == 20)
}
