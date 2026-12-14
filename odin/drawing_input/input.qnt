// Bounded, implementation-independent model of the drawing input controller
// (odin/drawing_input/input.odin, ported from the interaction logic of
// crates/emaki-gpui/src/kit/draw_canvas.rs at commit 6937479).
//
// One variable, `row`, holds the whole observable row: the command inputs, the
// result, the full post-state of document and controller, witnesses of the
// pre-state, and probes. The replay decodes `row` and drives production from
// `row.inp` only. Nothing in the expected state is ever fed to the code.
//
// Numbers. Positions, origins and pans are integers. Zoom is a percentage.
// Pointer commands are enabled only while the zoom is an exact projection:
// cz in {50, 100, 200, 400} reached by `rebind`, or 100 reached again through
// the exactly invertible toolbar lattice {80, 100, 120}. `zexact` tracks that.
// Positions used at zoom 200 or 400 must be multiples of 2 or 4 so that every
// projection is an integer and an exact f32. Fractions, accumulated rounding,
// extreme values, allocation failure and token exhaustion are native tests.
//
// Tools: 0 Select, 1 Pen, 2 Rect, 3 Ellipse, 4 Line, 5 Arrow. Colors are the
// swatch indices 0 cyan, 1 green, 2 red. Widths are tenths of a pixel: the
// toolbar adds -10/+10 clamped to [10, 200]; a stored width is max(width, 10).
// Shape kinds: 0 Freehand, 1 Rect, 2 Ellipse, 3 Line, 4 Arrow. A shape fill is
// -1 (absent) or the swatch index of its alpha 0.18 tint.
//
// Commands (`inp.op`): init, rebind, bounds, editable, tool, color, thin,
// thick, undo, redo, zoom_out, zoom_in, down, move, up, cancel, focus_lost.
// `rebind` replaces only the controller binding (fresh state, counter zero,
// no bounds) and sets the document camera before it; the document, history,
// tool, color and width are kept. `inp.bad` replaces the position by NaN and,
// for `bounds`, makes the size nonpositive. Tool, color values outside their
// ranges (9, 7) are invalid tags.
module input {
  type P = { x: int, y: int }
  type Shape = {
    id: int, kind: int, a: P, b: P, pts: List[P], stroke: int, fill: int, width: int
  }
  type Doc = {
    shapes: List[Shape], undo_s: List[List[Shape]], redo_s: List[List[Shape]],
    next_id: int, sel_on: bool, sel_id: int,
    tool: int, color: int, width: int, cx: int, cy: int, cz: int, zexact: bool
  }
  type Ctl = {
    editable: bool, b_on: bool, ox: int, oy: int, counter: int,
    left: int, middle: int, start: P, cur: P, path: List[P], prev: P
  }
  type Inp = { op: str, button: int, tok: int, pos: P, arg: int, on: bool, bad: bool }
  type Out = {
    changed: bool, redraw: bool, focus: bool, added_on: bool, added: int, err: str
  }
  type Res = { d: Doc, c: Ctl, o: Out }
  type Prev = { on: bool, kind: int, a: P, b: P, pts: List[P], color: int, width: int }
  type Wp = { chk: bool, ok: bool, x: int, y: int }
  type Row = {
    inp: Inp, out: Out, doc: Doc, ctl: Ctl, pre_doc: Doc, pre_ctl: Ctl, pv: Prev, wp: Wp
  }
  type Hit = { on: bool, id: int }
  type Elig = { ok: bool, kind: int }

  pure val P0: P = { x: 0, y: 0 }
  pure val PA: P = { x: 0, y: 0 }
  pure val PB: P = { x: 10, y: 5 }
  pure val PC: P = { x: 4, y: 3 }

  pure val D0: Doc = {
    shapes: List(), undo_s: List(), redo_s: List(), next_id: 1, sel_on: false, sel_id: 0,
    tool: 1, color: 0, width: 25, cx: 0, cy: 0, cz: 100, zexact: true
  }
  pure val C0: Ctl = {
    editable: true, b_on: false, ox: 0, oy: 0, counter: 0,
    left: 0, middle: 0, start: P0, cur: P0, path: List(), prev: P0
  }
  pure val O0: Out = {
    changed: false, redraw: false, focus: false, added_on: false, added: 0, err: "none"
  }
  pure val NOPREV: Prev = { on: false, kind: 0, a: P0, b: P0, pts: List(), color: 0, width: 0 }

  pure val XS: Set[int] = Set(-8, 0, 4, 8, 12, 20)
  pure val YS: Set[int] = Set(-8, 0, 4, 8, 12, 20)
  pure val TOKS: Set[int] = Set(0, 1, 2, 3, 4, 5, 6)
  pure val PANS: Set[int] = Set(-4, 0, 4)
  pure val ZS: Set[int] = Set(50, 100, 200, 400)
  pure val TOOLS: Set[int] = Set(0, 1, 2, 3, 4, 5, 9)
  pure val COLORS: Set[int] = Set(0, 1, 2, 7)

  var row: Row

  // ----- pure helpers -----

  pure def imax(a: int, b: int): int = if (a > b) a else b
  pure def imin(a: int, b: int): int = if (a < b) a else b
  pure def clampi(v: int, lo: int, hi: int): int = imax(lo, imin(v, hi))
  pure def last_of(l: List[List[Shape]]): List[Shape] = l.nth(length(l) - 1)
  pure def init_of(l: List[List[Shape]]): List[List[Shape]] = l.slice(0, length(l) - 1)
  pure def last_pt(l: List[P]): P = if (length(l) == 0) P0 else l.nth(length(l) - 1)
  pure def first_pt(l: List[P]): P = if (length(l) == 0) P0 else l.nth(0)
  pure val NOSHAPE: Shape = { id: 0, kind: 0, a: P0, b: P0, pts: List(), stroke: 0, fill: -1, width: 0 }
  pure def last_shape(l: List[Shape]): Shape = if (length(l) == 0) NOSHAPE else l.nth(length(l) - 1)

  pure def ptr_ok(d: Doc): bool =
    d.zexact and (d.cz == 50 or d.cz == 100 or d.cz == 200 or d.cz == 400)

  pure def lattice(z: int): bool = z == 80 or z == 100 or z == 120

  // screen_to_world: local / zoom + pan, exact over the enabled domain.
  pure def conv(c: Ctl, d: Doc, p: P): P =
    { x: (p.x - c.ox) * 100 / d.cz + d.cx, y: (p.y - c.oy) * 100 / d.cz + d.cy }

  pure def gesture(tool: int, s: P, e: P, path: List[P]): Elig =
    if (tool == 1) { ok: length(path) >= 2, kind: 0 }
    else if (tool == 2) { ok: s.x != e.x and s.y != e.y, kind: 1 }
    else if (tool == 3) { ok: s.x != e.x and s.y != e.y, kind: 2 }
    else if (tool == 4) { ok: true, kind: 3 }
    else if (tool == 5) { ok: true, kind: 4 }
    else { ok: false, kind: 0 }

  pure def pts_of(s: Shape): List[P] = if (s.kind == 0) s.pts else List(s.a, s.b)

  pure def box_has(s: Shape, p: P): bool = {
    val ps = pts_of(s)
    val x0 = ps.foldl(ps.nth(0).x, (m, q) => imin(m, q.x))
    val x1 = ps.foldl(ps.nth(0).x, (m, q) => imax(m, q.x))
    val y0 = ps.foldl(ps.nth(0).y, (m, q) => imin(m, q.y))
    val y1 = ps.foldl(ps.nth(0).y, (m, q) => imax(m, q.y))
    p.x >= x0 and p.x <= x1 and p.y >= y0 and p.y <= y1
  }

  // Later shapes win: fold in z-order keeping the last containing shape.
  pure def hit_of(sh: List[Shape], p: P): Hit =
    sh.foldl({ on: false, id: 0 }, (acc, s) => if (box_has(s, p)) { on: true, id: s.id } else acc)

  pure def drop_left(c: Ctl): Ctl = { ...c, left: 0, start: P0, cur: P0, path: List() }

  pure def preview_of(c: Ctl, d: Doc): Prev = {
    val g = gesture(d.tool, c.start, c.cur, c.path)
    if (c.left != 0 and g.ok)
      { on: true, kind: g.kind, a: c.start, b: c.cur,
        pts: if (g.kind == 0) c.path else List(), color: d.color, width: d.width }
    else NOPREV
  }

  pure def wprobe(c: Ctl, d: Doc, p: P): Wp = {
    val w = conv(c, d, p)
    { chk: not(c.b_on) or ptr_ok(d), ok: c.b_on,
      x: if (c.b_on and ptr_ok(d)) w.x else 0, y: if (c.b_on and ptr_ok(d)) w.y else 0 }
  }

  pure def mk(op: str, button: int, tok: int, x: int, y: int, v: int, on: bool, bad: bool): Inp =
    { op: op, button: button, tok: tok, pos: { x: x, y: y }, arg: v, on: on, bad: bad }

  pure def same(d: Doc, c: Ctl): Res = { d: d, c: c, o: O0 }
  pure def inv_res(d: Doc, c: Ctl): Res = { d: d, c: c, o: { ...O0, err: "invalid" } }
  pure def redraw_res(d: Doc, c: Ctl): Res = { d: d, c: c, o: { ...O0, redraw: true } }

  // ----- transitions -----

  pure def t_rebind(d: Doc, c: Ctl, i: Inp): Res =
    same({ ...d, cx: i.pos.x, cy: i.pos.y, cz: i.arg, zexact: true }, { ...C0, editable: i.on })

  pure def t_bounds(d: Doc, c: Ctl, i: Inp): Res =
    if (i.bad) inv_res(d, c)
    else same(d, { ...c, b_on: i.on, ox: if (i.on) i.pos.x else 0, oy: if (i.on) i.pos.y else 0 })

  pure def t_editable(d: Doc, c: Ctl, i: Inp): Res =
    if (i.on == c.editable) same(d, c)
    else redraw_res(d, { ...(if (i.on) c else drop_left(c)), editable: i.on })

  pure def t_tool(d: Doc, c: Ctl, i: Inp): Res =
    if (i.arg < 0 or i.arg > 5) inv_res(d, c)
    else if (not(c.editable)) same(d, c)
    else redraw_res({ ...d, tool: i.arg }, if (i.arg != d.tool) drop_left(c) else c)

  pure def t_color(d: Doc, c: Ctl, i: Inp): Res =
    if (i.arg < 0 or i.arg > 2) inv_res(d, c)
    else if (not(c.editable)) same(d, c)
    else redraw_res({ ...d, color: i.arg }, c)

  pure def t_width(d: Doc, c: Ctl, delta: int): Res =
    if (not(c.editable)) same(d, c)
    else redraw_res({ ...d, width: clampi(d.width + delta, 10, 200) }, c)

  pure def t_undo(d: Doc, c: Ctl): Res =
    if (not(c.editable)) same(d, c)
    else if (length(d.undo_s) == 0) redraw_res(d, drop_left(c))
    else {
      d: { ...d, shapes: last_of(d.undo_s), undo_s: init_of(d.undo_s), redo_s: d.redo_s.append(d.shapes) },
      c: drop_left(c),
      o: { ...O0, changed: true, redraw: true }
    }

  pure def t_redo(d: Doc, c: Ctl): Res =
    if (not(c.editable)) same(d, c)
    else if (length(d.redo_s) == 0) redraw_res(d, drop_left(c))
    else {
      d: { ...d, shapes: last_of(d.redo_s), redo_s: init_of(d.redo_s), undo_s: d.undo_s.append(d.shapes) },
      c: drop_left(c),
      o: { ...O0, changed: true, redraw: true }
    }

  pure def t_zoom(d: Doc, c: Ctl, delta: int): Res = {
    val nz = clampi(d.cz + delta, 20, 400)
    redraw_res({ ...d, cz: nz, zexact: d.zexact and lattice(d.cz) and lattice(nz) }, c)
  }

  pure def t_down(d: Doc, c: Ctl, i: Inp): Res =
    if (i.bad) inv_res(d, c)
    else if (i.button == 1) (
      if (c.middle != 0) same(d, c)
      else same(d, { ...c, counter: c.counter + 1, middle: c.counter + 1, prev: i.pos })
    )
    else if (not(c.editable) or c.left != 0 or not(c.b_on))
      { d: d, c: c, o: { ...O0, focus: true } }
    else {
      val w = conv(c, d, i.pos)
      val h = hit_of(d.shapes, w)
      if (d.tool == 0)
        { d: { ...d, sel_on: h.on, sel_id: h.id }, c: c, o: { ...O0, focus: true, redraw: true } }
      else
        { d: d,
          c: { ...c, counter: c.counter + 1, left: c.counter + 1, start: w, cur: w,
               path: if (d.tool == 1) List(w) else List() },
          o: { ...O0, focus: true, redraw: true } }
    }

  pure def t_move(d: Doc, c: Ctl, i: Inp): Res =
    if (i.bad) inv_res(d, c)
    else if (c.middle != 0) (
      if (i.tok == c.middle)
        redraw_res(
          { ...d, cx: d.cx - (i.pos.x - c.prev.x) * 100 / d.cz,
                  cy: d.cy - (i.pos.y - c.prev.y) * 100 / d.cz },
          { ...c, prev: i.pos })
      else same(d, c)
    )
    else if (c.left == 0 or i.tok != c.left or not(c.b_on)) same(d, c)
    else {
      val w = conv(c, d, i.pos)
      redraw_res(d, { ...c, cur: w, path: if (d.tool == 1) c.path.append(w) else c.path })
    }

  pure def t_up(d: Doc, c: Ctl, i: Inp): Res =
    if (i.bad) inv_res(d, c)
    else if (i.tok == 0) same(d, c)
    else if (i.button == 1) (
      if (i.tok == c.middle) same(d, { ...c, middle: 0, prev: P0 }) else same(d, c)
    )
    else if (i.tok != c.left) same(d, c)
    else if (not(c.editable)) redraw_res(d, drop_left(c))
    else {
      val end = if (c.b_on) conv(c, d, i.pos) else c.cur
      val path2 =
        if (d.tool == 1 and length(c.path) > 0 and last_pt(c.path) != end) c.path.append(end)
        else c.path
      val g = gesture(d.tool, c.start, end, path2)
      val sh: Shape = {
        id: d.next_id, kind: g.kind,
        a: c.start, b: end, pts: if (g.kind == 0) path2 else List(),
        stroke: d.color, fill: if (g.kind == 1 or g.kind == 2) d.color else -1,
        width: imax(d.width, 10)
      }
      if (g.ok)
        { d: { ...d, shapes: d.shapes.append(sh), undo_s: d.undo_s.append(d.shapes),
                     redo_s: List(), next_id: d.next_id + 1 },
          c: drop_left(c),
          o: { changed: true, redraw: true, focus: false, added_on: true, added: d.next_id, err: "none" } }
      else redraw_res(d, drop_left(c))
    }

  pure def t_cancel(d: Doc, c: Ctl): Res =
    { d: d, c: { ...drop_left(c), middle: 0, prev: P0 },
      o: if (c.left != 0) { ...O0, redraw: true } else O0 }

  pure def apply_op(d: Doc, c: Ctl, i: Inp): Res =
    if (i.op == "rebind") t_rebind(d, c, i)
    else if (i.op == "bounds") t_bounds(d, c, i)
    else if (i.op == "editable") t_editable(d, c, i)
    else if (i.op == "tool") t_tool(d, c, i)
    else if (i.op == "color") t_color(d, c, i)
    else if (i.op == "thin") t_width(d, c, -10)
    else if (i.op == "thick") t_width(d, c, 10)
    else if (i.op == "undo") t_undo(d, c)
    else if (i.op == "redo") t_redo(d, c)
    else if (i.op == "zoom_out") t_zoom(d, c, -20)
    else if (i.op == "zoom_in") t_zoom(d, c, 20)
    else if (i.op == "down") t_down(d, c, i)
    else if (i.op == "move") t_move(d, c, i)
    else if (i.op == "up") t_up(d, c, i)
    else if (i.op == "cancel" or i.op == "focus_lost") t_cancel(d, c)
    else same(d, c)

  // ----- the single place that writes the row -----

  action commit(i: Inp, r: Res): bool =
    row' = {
      inp: i, out: r.o, doc: r.d, ctl: r.c, pre_doc: row.doc, pre_ctl: row.ctl,
      pv: preview_of(r.c, r.d), wp: wprobe(r.c, r.d, i.pos)
    }

  action init: bool =
    row' = {
      inp: mk("init", 0, 0, 0, 0, 0, false, false), out: O0, doc: D0, ctl: C0,
      pre_doc: D0, pre_ctl: C0, pv: NOPREV, wp: wprobe(C0, D0, P0)
    }

  action act(i: Inp): bool = commit(i, apply_op(row.doc, row.ctl, i))

  // ----- named inputs -----

  action rb(z: int, px: int, py: int, ed: bool): bool = act(mk("rebind", 0, 0, px, py, z, ed, false))
  action bnd(on: bool, ox: int, oy: int): bool = act(mk("bounds", 0, 0, ox, oy, 0, on, false))
  action ed(on: bool): bool = act(mk("editable", 0, 0, 0, 0, 0, on, false))
  action tl(v: int): bool = act(mk("tool", 0, 0, 0, 0, v, false, false))
  action col(v: int): bool = act(mk("color", 0, 0, 0, 0, v, false, false))
  action thin: bool = act(mk("thin", 0, 0, 0, 0, 0, false, false))
  action thick: bool = act(mk("thick", 0, 0, 0, 0, 0, false, false))
  action und: bool = act(mk("undo", 0, 0, 0, 0, 0, false, false))
  action red: bool = act(mk("redo", 0, 0, 0, 0, 0, false, false))
  action zout: bool = act(mk("zoom_out", 0, 0, 0, 0, 0, false, false))
  action zin: bool = act(mk("zoom_in", 0, 0, 0, 0, 0, false, false))
  action cnc: bool = act(mk("cancel", 0, 0, 0, 0, 0, false, false))
  action fl: bool = act(mk("focus_lost", 0, 0, 0, 0, 0, false, false))
  action pdn(b: int, x: int, y: int): bool =
    all { ptr_ok(row.doc), act(mk("down", b, 0, x, y, 0, false, false)) }
  action pmv(t: int, x: int, y: int): bool =
    all { ptr_ok(row.doc), act(mk("move", 0, t, x, y, 0, false, false)) }
  action pup(b: int, t: int, x: int, y: int): bool =
    all { ptr_ok(row.doc), act(mk("up", b, t, x, y, 0, false, false)) }

  // Random exploration over the same commands. `any` chooses among the enabled
  // branches, so a branch listed k times is k times as likely. The weights keep
  // pointer commands enabled (bounds present, exact zoom), reuse the live left
  // and middle tokens so gestures complete, and recover from read-only mode,
  // missing bounds and lost exactness, while stale and zero tokens, invalid
  // tags, nonfinite input, rebinding and arbitrary zoom stay reachable. The
  // measured reachability is reported by odin/drawing_input/coverage.py.
  action step: bool = {
    nondet x = XS.oneOf()
    nondet y = YS.oneOf()
    nondet t = TOKS.oneOf()
    nondet b = Set(0, 1).oneOf()
    nondet on = Set(true, false).oneOf()
    nondet bad = Set(false, true).oneOf()
    nondet tv = TOOLS.oneOf()
    nondet vt = Set(0, 1, 2, 3, 4, 5).oneOf()
    nondet cv = COLORS.oneOf()
    nondet z = ZS.oneOf()
    nondet ed0 = Set(true, false).oneOf()
    nondet pnx = PANS.oneOf()
    nondet pny = PANS.oneOf()
    val lt = row.ctl.left
    val mt = row.ctl.middle
    val pk = ptr_ok(row.doc)
    val zlat = lattice(row.doc.cz)
    // Explore real hits and misses without excluding arbitrary clicks.
    // Unit zoom has an exact integer inverse even after pan or rebinding.
    val goal = if (length(row.doc.shapes) > 0) row.doc.shapes.nth(0) else NOSHAPE
    val hasGoal = goal.id > 0 and row.doc.cz == 100 and lt == 0 and row.ctl.b_on and row.ctl.editable
    val click = mk("down", 0, 0, goal.a.x - row.doc.cx + row.ctl.ox, goal.a.y - row.doc.cy + row.ctl.oy, 0, false, false)
    if (hasGoal and on and not(row.doc.sel_on)) {
      act(if (row.doc.tool == 0) click else mk("tool", 0, 0, 0, 0, 0, false, false))
    } else any {
      // left captures, moves and releases with the live token
      all { pk, act(mk("down", 0, 0, x, y, 0, false, false)) },
      all { pk, act(mk("down", 0, 0, x, y, 0, false, false)) },
      all { pk, act(mk("down", 0, 0, x, y, 0, false, false)) },
      all { pk, act(mk("down", 0, 0, x, y, 0, false, false)) },
      all { pk, act(mk("down", 1, 0, x, y, 0, false, false)) },
      all { pk, act(mk("move", 0, lt, x, y, 0, false, false)) },
      all { pk, act(mk("move", 0, lt, x, y, 0, false, false)) },
      all { pk, act(mk("move", 0, lt, x, y, 0, false, false)) },
      all { pk, act(mk("move", 0, lt, x, y, 0, false, false)) },
      all { pk, act(mk("move", 0, mt, x, y, 0, false, false)) },
      all { pk, act(mk("move", 0, mt, x, y, 0, false, false)) },
      all { pk, act(mk("up", 0, lt, x, y, 0, false, false)) },
      all { pk, act(mk("up", 0, lt, x, y, 0, false, false)) },
      all { pk, act(mk("up", 0, lt, x, y, 0, false, false)) },
      all { pk, act(mk("up", 1, mt, x, y, 0, false, false)) },
      // stale, zero and mismatched tokens and buttons, and invalid positions
      all { pk, act(mk("move", 0, t, x, y, 0, false, false)) },
      all { pk, act(mk("up", b, t, x, y, 0, false, false)) },
      all { pk, act(mk("down", b, 0, x, y, 0, false, bad)) },
      all { pk, act(mk("move", 0, t, x, y, 0, false, bad)) },
      all { pk, act(mk("up", b, t, x, y, 0, false, bad)) },
      // layout
      act(mk("bounds", 0, 0, x, y, 0, on, bad)),
      all { not(row.ctl.b_on), act(mk("bounds", 0, 0, x, y, 0, true, false)) },
      all { not(row.ctl.b_on), act(mk("bounds", 0, 0, x, y, 0, true, false)) },
      all { not(row.ctl.b_on), act(mk("bounds", 0, 0, x, y, 0, true, false)) },
      // permission
      act(mk("editable", 0, 0, 0, 0, 0, on, false)),
      all { not(row.ctl.editable), act(mk("editable", 0, 0, 0, 0, 0, true, false)) },
      all { not(row.ctl.editable), act(mk("editable", 0, 0, 0, 0, 0, true, false)) },
      // toolbar
      act(mk("tool", 0, 0, 0, 0, tv, false, false)),
      act(mk("tool", 0, 0, 0, 0, vt, false, false)),
      act(mk("color", 0, 0, 0, 0, cv, false, false)),
      act(mk("thin", 0, 0, 0, 0, 0, false, false)),
      act(mk("thick", 0, 0, 0, 0, 0, false, false)),
      // history
      act(mk("undo", 0, 0, 0, 0, 0, false, false)),
      act(mk("undo", 0, 0, 0, 0, 0, false, false)),
      act(mk("redo", 0, 0, 0, 0, 0, false, false)),
      act(mk("redo", 0, 0, 0, 0, 0, false, false)),
      // camera: the lattice branches keep pointers enabled, the free ones do not
      all { zlat, row.doc.cz != 80, act(mk("zoom_out", 0, 0, 0, 0, 0, false, false)) },
      all { zlat, row.doc.cz != 120, act(mk("zoom_in", 0, 0, 0, 0, 0, false, false)) },
      act(mk("zoom_out", 0, 0, 0, 0, 0, false, false)),
      act(mk("zoom_in", 0, 0, 0, 0, 0, false, false)),
      // binding: rare, but always available when pointers are disabled
      act(mk("rebind", 0, 0, pnx, pny, z, ed0, false)),
      all { not(pk), act(mk("rebind", 0, 0, pnx, pny, z, true, false)) },
      all { not(pk), act(mk("rebind", 0, 0, pnx, pny, z, true, false)) },
      // cancellation
      act(mk("cancel", 0, 0, 0, 0, 0, false, false)),
      act(mk("focus_lost", 0, 0, 0, 0, 0, false, false)),
    }
  }

  // ----- invariants (checked independently of the transition code) -----

  pure def snap_ok(sh: List[Shape], nxt: int): bool =
    sh.foldl(true, (a, s) =>
      a and s.id >= 1 and s.id < nxt and length(sh.select(t => t.id == s.id)) == 1)

  // Invariant 1: capture structure and path laws.
  val inv_capture: bool = and {
    row.ctl.left != 0 implies and {
      row.ctl.editable,
      row.doc.tool != 0,
      if (row.doc.tool == 1)
        (length(row.ctl.path) >= 1 and first_pt(row.ctl.path) == row.ctl.start
          and last_pt(row.ctl.path) == row.ctl.cur)
      else length(row.ctl.path) == 0,
    },
    row.ctl.left == 0 implies
      (length(row.ctl.path) == 0 and row.ctl.start == P0 and row.ctl.cur == P0),
    row.ctl.middle == 0 implies row.ctl.prev == P0,
    (row.ctl.left != 0 and row.ctl.middle != 0) implies row.ctl.left != row.ctl.middle,
    row.ctl.left <= row.ctl.counter,
    row.ctl.middle <= row.ctl.counter,
    row.ctl.counter >= row.pre_ctl.counter or row.inp.op == "rebind",
  }

  // ID freshness in every snapshot.
  val inv_ids: bool = and {
    snap_ok(row.doc.shapes, row.doc.next_id),
    row.doc.undo_s.foldl(true, (a, l) => a and snap_ok(l, row.doc.next_id)),
    row.doc.redo_s.foldl(true, (a, l) => a and snap_ok(l, row.doc.next_id)),
    row.doc.next_id >= row.pre_doc.next_id,
  }

  // Invariant 2: a completed shape is exactly one edit.
  val inv_add: bool = {
    val n = length(row.doc.shapes)
    val ns = last_shape(row.doc.shapes)
    row.out.added_on implies and {
      row.inp.op == "up",
      row.out.changed and row.out.redraw,
      n >= 1,
      row.doc.shapes == row.pre_doc.shapes.append(ns),
      ns.id == row.out.added,
      row.out.added == row.pre_doc.next_id,
      row.doc.undo_s == row.pre_doc.undo_s.append(row.pre_doc.shapes),
      row.doc.redo_s == List(),
      row.doc.next_id == row.pre_doc.next_id + 1,
      row.doc.sel_on == row.pre_doc.sel_on and row.doc.sel_id == row.pre_doc.sel_id,
      row.pre_ctl.left != 0 and row.pre_ctl.left == row.inp.tok,
      row.ctl.left == 0,
      ns.width >= 10,
      ns.stroke == row.pre_doc.color,
      (ns.kind == 1 or ns.kind == 2) == (ns.fill == row.pre_doc.color),
    }
  }

  // Event equivalences and the zero result.
  val inv_events: bool = and {
    row.out.changed ==
      (row.out.added_on or
        ((row.inp.op == "undo" or row.inp.op == "redo") and row.out.err == "none" and
         length(row.doc.undo_s) != length(row.pre_doc.undo_s))),
    row.out.focus implies (row.inp.op == "down" and row.inp.button == 0 and row.out.err == "none"),
    row.out.added_on == (row.out.added != 0),
    (row.out.err == "none" or row.out.err == "invalid"),
    // History traversal always ends with no left capture (read-only has none).
    (row.inp.op == "undo" or row.inp.op == "redo") implies row.ctl.left == 0,
  }

  // Invariant 3: history traversal.
  val inv_history: bool = and {
    (row.inp.op == "undo" and row.pre_ctl.editable and row.out.err == "none") implies
      (if (length(row.pre_doc.undo_s) > 0) (and {
        row.doc.shapes == last_of(row.pre_doc.undo_s),
        row.doc.undo_s == init_of(row.pre_doc.undo_s),
        row.doc.redo_s == row.pre_doc.redo_s.append(row.pre_doc.shapes),
        row.doc.next_id == row.pre_doc.next_id,
        row.out.changed and row.out.redraw,
      }) else (and {
        row.doc.shapes == row.pre_doc.shapes,
        row.doc.undo_s == row.pre_doc.undo_s,
        row.doc.redo_s == row.pre_doc.redo_s,
        row.doc.next_id == row.pre_doc.next_id,
        not(row.out.changed) and row.out.redraw,
      })),
    (row.inp.op == "redo" and row.pre_ctl.editable and row.out.err == "none") implies
      (if (length(row.pre_doc.redo_s) > 0) (and {
        row.doc.shapes == last_of(row.pre_doc.redo_s),
        row.doc.redo_s == init_of(row.pre_doc.redo_s),
        row.doc.undo_s == row.pre_doc.undo_s.append(row.pre_doc.shapes),
        row.doc.next_id == row.pre_doc.next_id,
        row.out.changed and row.out.redraw,
      }) else (and {
        row.doc.shapes == row.pre_doc.shapes,
        row.doc.undo_s == row.pre_doc.undo_s,
        row.doc.redo_s == row.pre_doc.redo_s,
        row.doc.next_id == row.pre_doc.next_id,
        not(row.out.changed) and row.out.redraw,
      })),
    // Traversal keeps camera, toolbar metadata and even a stale selection.
    (row.inp.op == "undo" or row.inp.op == "redo") implies and {
      row.doc.cx == row.pre_doc.cx, row.doc.cy == row.pre_doc.cy, row.doc.cz == row.pre_doc.cz,
      row.doc.tool == row.pre_doc.tool, row.doc.color == row.pre_doc.color,
      row.doc.width == row.pre_doc.width,
      row.doc.sel_on == row.pre_doc.sel_on, row.doc.sel_id == row.pre_doc.sel_id,
    },
  }

  // Invariant 4: while read-only nothing editable can change.
  val inv_readonly: bool =
    not(row.pre_ctl.editable) implies and {
      row.doc.shapes == row.pre_doc.shapes,
      row.doc.undo_s == row.pre_doc.undo_s,
      row.doc.redo_s == row.pre_doc.redo_s,
      row.doc.next_id == row.pre_doc.next_id,
      row.doc.sel_on == row.pre_doc.sel_on and row.doc.sel_id == row.pre_doc.sel_id,
      row.doc.tool == row.pre_doc.tool,
      row.doc.color == row.pre_doc.color,
      row.doc.width == row.pre_doc.width,
      not(row.out.added_on),
    }

  // Invariant 5: an error preserves the entire pre-state and reports only err.
  val inv_error: bool =
    (row.out.err != "none") implies and {
      row.doc == row.pre_doc,
      row.ctl == row.pre_ctl,
      row.out == { ...O0, err: row.out.err },
    }

  // Panning and cancellation laws.
  val inv_pan: bool = and {
    (row.inp.op == "move" and row.pre_ctl.middle != 0 and row.inp.tok == row.pre_ctl.middle
      and row.out.err == "none") implies and {
      row.doc.cx == row.pre_doc.cx - (row.inp.pos.x - row.pre_ctl.prev.x) * 100 / row.pre_doc.cz,
      row.doc.cy == row.pre_doc.cy - (row.inp.pos.y - row.pre_ctl.prev.y) * 100 / row.pre_doc.cz,
      row.ctl.prev == row.inp.pos,
      row.ctl.middle == row.pre_ctl.middle,
      row.doc.shapes == row.pre_doc.shapes,
      row.out.redraw,
    },
    // A move never reaches the left capture while middle is active.
    (row.inp.op == "move" and row.pre_ctl.middle != 0) implies
      (row.ctl.cur == row.pre_ctl.cur and row.ctl.path == row.pre_ctl.path),
    (row.inp.op == "cancel" or row.inp.op == "focus_lost") implies and {
      row.ctl.left == 0, row.ctl.middle == 0, length(row.ctl.path) == 0,
      row.doc == row.pre_doc,
      row.out.redraw == (row.pre_ctl.left != 0),
      row.ctl.counter == row.pre_ctl.counter,
    },
  }

  // Capture routing: tokens only come from fresh downs and never from anything else.
  val inv_tokens: bool = and {
    (row.ctl.left != row.pre_ctl.left and row.ctl.left != 0) implies and {
      row.inp.op == "down", row.inp.button == 0, row.pre_ctl.left == 0,
      row.ctl.left == row.pre_ctl.counter + 1,
      row.ctl.counter == row.ctl.left,
    },
    (row.ctl.middle != row.pre_ctl.middle and row.ctl.middle != 0) implies and {
      row.inp.op == "down", row.inp.button == 1, row.pre_ctl.middle == 0,
      row.ctl.middle == row.pre_ctl.counter + 1,
      row.ctl.counter == row.ctl.middle,
    },
    // A left token is only ever dropped by one of the documented transitions.
    (row.pre_ctl.left != 0 and row.ctl.left == 0) implies
      (row.inp.op == "up" or row.inp.op == "cancel" or row.inp.op == "focus_lost" or
       row.inp.op == "undo" or row.inp.op == "redo" or row.inp.op == "editable" or
       row.inp.op == "tool" or row.inp.op == "rebind"),
  }

  // Preview agrees with the ordered path and the live style.
  val inv_preview: bool = and {
    row.pv == preview_of(row.ctl, row.doc),
    row.pv.on implies and {
      row.ctl.left != 0,
      row.pv.a == row.ctl.start,
      row.pv.b == row.ctl.cur,
      row.pv.color == row.doc.color,
      row.pv.width == row.doc.width,
      (row.doc.tool == 1) == (row.pv.kind == 0),
      row.pv.kind == 0 implies (row.pv.pts == row.ctl.path and length(row.pv.pts) >= 2),
    },
    row.ctl.left == 0 implies not(row.pv.on),
  }

  val safe: bool = and {
    inv_capture,
    inv_ids,
    inv_add,
    inv_events,
    inv_history,
    inv_readonly,
    inv_error,
    inv_pan,
    inv_tokens,
    inv_preview,
  }

  // ----- reachability witnesses of the random `step` -----
  //
  // Each `never_*` value is deliberately false in some reachable state. Running
  //   quint run odin/drawing_input/input.qnt --invariant=never_added \
  //     --max-samples=100 --max-steps=60 --seed=12345 --backend=typescript
  // must report a violation (exit 1) for every one of them; "No violation found"
  // means that the random exploration cannot reach the event and the invariants
  // that mention it are vacuous. They are not part of `safe`.
  val never_left: bool = row.ctl.left == 0
  val never_both: bool = not(row.ctl.left != 0 and row.ctl.middle != 0)
  val never_preview: bool = not(row.pv.on)
  val never_added: bool = not(row.out.added_on)
  val never_changed: bool = not(row.out.changed)
  val never_undo: bool = not(row.inp.op == "undo" and row.out.changed)
  val never_redo: bool = not(row.inp.op == "redo" and row.out.changed)
  val never_select: bool = not(row.inp.op == "down" and row.doc.tool == 0 and row.doc.sel_on)

  // ----- deterministic traces (replayable witnesses) -----

  // Rust rectangle_bounds_normalize_both_drag_directions and
  // zero_size_rect_and_ellipse_are_rejected.
  run corners_run = init
    .then(bnd(true, 0, 0))
    .then(tl(2))
    .then(pdn(0, 0, 0))
    .expect(row.ctl.left == 1 and row.ctl.path == List() and row.out.focus and row.out.redraw)
    .then(pmv(1, 10, 5))
    .expect(row.pv.on and row.pv.kind == 1 and row.pv.a == PA and row.pv.b == PB and row.ctl.cur == PB)
    .then(pup(0, 1, 10, 5))
    .expect(row.out.added_on and row.out.added == 1 and row.out.changed
      and length(row.doc.shapes) == 1 and row.doc.shapes.nth(0).kind == 1
      and row.doc.shapes.nth(0).a == PA and row.doc.shapes.nth(0).b == PB
      and row.doc.shapes.nth(0).fill == 0 and row.ctl.left == 0 and not(row.pv.on))
    .then(pdn(0, 10, 5))
    .then(pmv(2, 0, 0))
    .then(pup(0, 2, 0, 0))
    .expect(row.out.added == 2 and row.doc.shapes.nth(1).a == PB and row.doc.shapes.nth(1).b == PA)
    .then(pdn(0, 0, 0))
    .then(pup(0, 3, 0, 0))
    .expect(not(row.out.added_on) and not(row.out.changed) and row.out.redraw and length(row.doc.shapes) == 2)
    .then(pdn(0, 0, 0))
    .then(pup(0, 4, 0, 7))
    .expect(not(row.out.added_on) and length(row.doc.shapes) == 2)
    .then(pdn(0, 0, 0))
    .then(pup(0, 5, 5, 0))
    .expect(not(row.out.added_on) and length(row.doc.shapes) == 2)
    .then(tl(3))
    .then(pdn(0, 0, 0))
    .then(pup(0, 6, 10, 5))
    .expect(row.out.added == 3 and row.doc.shapes.nth(2).kind == 2 and row.doc.shapes.nth(2).fill == 0)
    .then(pdn(0, 10, 5))
    .then(pup(0, 7, 0, 0))
    .expect(row.out.added == 4 and row.doc.shapes.nth(3).a == PB and row.doc.shapes.nth(3).b == PA)
    .then(pdn(0, 0, 0))
    .then(pup(0, 8, 0, 0))
    .expect(not(row.out.added_on) and length(row.doc.shapes) == 4)
    .then(und)
    .then(und)
    .expect(length(row.doc.shapes) == 2 and length(row.doc.redo_s) == 2)
    .then(pdn(0, 0, 0))
    .then(pup(0, 9, 0, 0))
    .expect(length(row.doc.redo_s) == 2 and not(row.out.changed))

  // Rust pen_requires_two_points and pen_preserves_points_in_order.
  run pen_run = init
    .then(bnd(true, 0, 0))
    .then(pdn(0, 0, 0))
    .expect(row.ctl.left == 1 and row.ctl.path == List(PA) and not(row.pv.on))
    .then(pup(0, 1, 0, 0))
    .expect(not(row.out.added_on) and length(row.doc.shapes) == 0 and row.out.redraw and row.ctl.left == 0)
    .then(pdn(0, 0, 0))
    .then(pup(0, 2, 10, 5))
    .expect(row.out.added == 1 and row.doc.shapes.nth(0).pts == List(PA, PB) and row.doc.shapes.nth(0).kind == 0)
    .then(pdn(0, 0, 0))
    .then(pmv(3, 0, 0))
    .then(pmv(3, 0, 0))
    .expect(length(row.ctl.path) == 3 and row.pv.on)
    .then(pmv(3, 4, 3))
    .then(pmv(3, 10, 5))
    .expect(row.ctl.path == List(PA, PA, PA, PC, PB) and row.ctl.cur == PB and row.ctl.start == PA
      and row.pv.pts == row.ctl.path and row.pv.kind == 0)
    .then(pup(0, 3, 10, 5))
    .expect(row.out.added == 2 and row.doc.shapes.nth(1).pts == List(PA, PA, PA, PC, PB))
    .then(pdn(0, 0, 0))
    .then(pmv(4, 4, 3))
    .then(pup(0, 4, 10, 5))
    .expect(row.out.added == 3 and row.doc.shapes.nth(2).pts == List(PA, PC, PB)
      and not(row.pv.on) and row.ctl.path == List())

  // Rust line_and_arrow_preserve_endpoints and select_creates_no_shape.
  run tools_run = init
    .then(bnd(true, 0, 0))
    .then(tl(4))
    .then(pdn(0, 0, 0))
    .then(pup(0, 1, 10, 5))
    .expect(row.out.added == 1 and row.doc.shapes.nth(0).kind == 3
      and row.doc.shapes.nth(0).a == PA and row.doc.shapes.nth(0).b == PB)
    .then(pdn(0, 0, 0))
    .then(pup(0, 2, 0, 0))
    .expect(row.out.added == 2 and row.doc.shapes.nth(1).kind == 3 and row.doc.shapes.nth(1).b == PA)
    .then(tl(5))
    .then(pdn(0, 0, 0))
    .then(pup(0, 3, 10, 5))
    .expect(row.out.added == 3 and row.doc.shapes.nth(2).kind == 4 and row.doc.shapes.nth(2).b == PB)
    .then(pdn(0, 0, 0))
    .then(pup(0, 4, 0, 0))
    .expect(row.out.added == 4 and row.doc.shapes.nth(3).kind == 4)
    .then(tl(0))
    .then(pdn(0, 5, 3))
    .expect(row.doc.sel_on and row.doc.sel_id == 3 and row.ctl.left == 0 and row.out.focus
      and row.out.redraw and length(row.doc.shapes) == 4 and not(row.pv.on))
    .then(pdn(0, 10, 5))
    .expect(row.doc.sel_on and row.doc.sel_id == 3)
    .then(pdn(0, 0, 0))
    .expect(row.doc.sel_on and row.doc.sel_id == 4)
    .then(pdn(0, 50, 50))
    .expect(not(row.doc.sel_on) and row.doc.sel_id == 0 and row.ctl.left == 0 and row.ctl.counter == 4)
    .then(pdn(0, 0, 0))
    .then(und)
    .expect(row.doc.sel_on and row.doc.sel_id == 4 and length(row.doc.shapes) == 3)

  // Rust one_gesture_is_one_undo_and_redo.
  run history_run = init
    .then(bnd(true, 0, 0))
    .then(tl(2))
    .then(pdn(0, 0, 0))
    .then(pup(0, 1, 10, 5))
    .expect(length(row.doc.shapes) == 1 and length(row.doc.undo_s) == 1 and row.doc.next_id == 2)
    .then(und)
    .expect(row.out.changed and length(row.doc.shapes) == 0 and length(row.doc.redo_s) == 1)
    .then(und)
    .expect(not(row.out.changed) and row.out.redraw and length(row.doc.shapes) == 0)
    .then(red)
    .expect(row.out.changed and length(row.doc.shapes) == 1 and row.doc.shapes.nth(0).id == 1)
    .then(red)
    .expect(not(row.out.changed) and row.out.redraw and length(row.doc.shapes) == 1)
    .then(tl(1))
    .then(pdn(0, 0, 0))
    .then(pmv(2, 4, 3))
    .then(pmv(2, 8, 4))
    .then(pmv(2, 10, 5))
    .then(pup(0, 2, 10, 5))
    .expect(row.out.added == 2 and length(row.doc.shapes.nth(1).pts) == 4 and row.doc.next_id == 3)
    .then(und)
    .expect(length(row.doc.shapes) == 1 and length(row.doc.redo_s) == 1)
    .then(red)
    .expect(length(row.doc.shapes) == 2 and length(row.doc.shapes.nth(1).pts) == 4 and row.doc.shapes.nth(1).id == 2)
    .then(und)
    .then(tl(2))
    .then(pdn(0, 0, 0))
    .then(pup(0, 3, 10, 5))
    .expect(row.out.added == 3 and row.doc.next_id == 4 and row.doc.redo_s == List()
      and length(row.doc.undo_s) == 2 and row.doc.color == 0 and row.doc.width == 25)
    .then(red)
    .expect(not(row.out.changed) and row.out.redraw and length(row.doc.shapes) == 2)

  // Rust read_only_rejects_edits_but_accepts_pan_and_zoom.
  run readonly_run = init
    .then(bnd(true, 0, 0))
    .then(pdn(0, 0, 0))
    .then(pmv(1, 4, 3))
    .then(ed(false))
    .expect(row.ctl.left == 0 and row.out.redraw and not(row.out.changed) and row.ctl.path == List())
    .then(ed(false))
    .expect(not(row.out.redraw) and not(row.out.focus))
    .then(ed(true))
    .then(pup(0, 1, 10, 5))
    .expect(not(row.out.added_on) and length(row.doc.shapes) == 0 and row.ctl.left == 0 and not(row.out.redraw))
    .then(pdn(0, 0, 0))
    .expect(row.ctl.left == 2)
    .then(pup(0, 1, 10, 5))
    .expect(row.ctl.left == 2 and not(row.out.added_on))
    .then(ed(false))
    .then(tl(3))
    .then(col(2))
    .then(thin)
    .then(thick)
    .then(und)
    .then(red)
    .expect(row.doc.tool == 1 and row.doc.color == 0 and row.doc.width == 25 and not(row.out.redraw)
      and not(row.out.changed))
    .then(pdn(0, 0, 0))
    .expect(row.out.focus and not(row.out.redraw) and row.ctl.left == 0)
    .then(ed(true))
    .then(pdn(1, 10, 10))
    .expect(row.ctl.middle == 3 and not(row.out.redraw) and not(row.out.focus))
    .then(ed(false))
    .expect(row.ctl.middle == 3)
    .then(pmv(3, 14, 6))
    .expect(row.doc.cx == -4 and row.doc.cy == 4 and row.out.redraw)
    .then(zin)
    .expect(row.doc.cz == 120 and row.out.redraw)

  // Rust camera_round_trip_with_pan_and_zoom over integer fixtures: pan (3,-5),
  // zoom 2, local (12,-8) gives world (9,-9); origin (100,50) uses window
  // (112,42); displacement (6,-4) pans to (0,-3). The fractional (12.5,-8)
  // fixture and the round-trip error bound are native tests.
  run camera_run = init
    .then(rb(200, 3, -5, true))
    .expect(row.doc.cz == 200 and row.doc.cx == 3 and row.doc.cy == -5 and row.ctl.counter == 0)
    .then(pdn(0, 12, -8))
    .expect(row.ctl.left == 0 and row.out.focus and not(row.out.redraw))
    .then(bnd(true, 0, 0))
    .then(pdn(0, 12, -8))
    .expect(row.ctl.start == { x: 9, y: -9 } and row.wp.ok and row.wp.x == 9 and row.wp.y == -9)
    .then(cnc)
    .then(bnd(true, 100, 50))
    .then(pdn(0, 112, 42))
    .expect(row.ctl.start == { x: 9, y: -9 })
    .then(cnc)
    .then(pdn(1, 0, 0))
    .expect(row.ctl.middle == 3)
    .then(pmv(3, 6, -4))
    .expect(row.doc.cx == 0 and row.doc.cy == -3)
    .then(pup(1, 3, 6, -4))
    .expect(row.ctl.middle == 0)
    .then(tl(4))
    .then(bnd(true, 0, 0))
    .then(pdn(0, 8, 8))
    .expect(row.ctl.start == { x: 4, y: 1 } and row.ctl.left == 4)
    .then(pmv(4, 20, 20))
    .expect(row.ctl.cur == { x: 10, y: 7 })
    .then(bnd(false, 0, 0))
    .then(pmv(4, 40, 40))
    .expect(row.ctl.cur == { x: 10, y: 7 } and not(row.out.redraw))
    .then(pup(0, 4, 100, 100))
    .expect(row.out.added == 1 and row.doc.shapes.nth(0).a == { x: 4, y: 1 }
      and row.doc.shapes.nth(0).b == { x: 10, y: 7 })
    .then(bnd(true, 0, 0))
    .then(pdn(0, 8, 8))
    .then(pup(0, 5, 200, 200))
    .expect(row.out.added == 2 and row.doc.shapes.nth(1).b == { x: 100, y: 97 })
    .then(pdn(0, 8, 8))
    .then(zin)
    .then(zout)
    .expect(row.ctl.start == { x: 4, y: 1 } and row.doc.cz == 200)
    .then(rb(400, 0, 0, true))
    .then(zin)
    .expect(row.doc.cz == 400 and row.out.redraw)
    .then(rb(100, 0, 0, true))
    .then(zout)
    .then(zout)
    .then(zout)
    .then(zout)
    .expect(row.doc.cz == 20)
    .then(zout)
    .expect(row.doc.cz == 20 and row.out.redraw)

  // Toolbar: tools, swatches, widths, repeated choices, preview alpha and the
  // committed fill alpha follow the live style.
  run toolbar_run = init
    .then(tl(0))
    .expect(row.doc.tool == 0 and row.out.redraw and not(row.out.changed))
    .then(tl(1))
    .then(tl(2))
    .then(tl(3))
    .then(tl(4))
    .then(tl(5))
    .expect(row.doc.tool == 5)
    .then(tl(9))
    .expect(row.out.err == "invalid" and row.doc.tool == 5)
    .then(col(1))
    .expect(row.doc.color == 1)
    .then(col(2))
    .then(col(0))
    .then(col(0))
    .expect(row.doc.color == 0 and row.out.redraw and not(row.out.changed))
    .then(col(7))
    .expect(row.out.err == "invalid")
    .then(bnd(true, 0, 0))
    .then(tl(2))
    .then(col(2))
    .then(pdn(0, 0, 0))
    .then(pmv(1, 10, 5))
    .expect(row.pv.on and row.pv.color == 2 and row.pv.width == 25)
    .then(col(1))
    .expect(row.pv.color == 1 and row.ctl.left == 1)
    .then(thick)
    .expect(row.pv.width == 35 and row.ctl.left == 1)
    .then(pup(0, 1, 10, 5))
    .expect(row.doc.shapes.nth(0).stroke == 1 and row.doc.shapes.nth(0).fill == 1
      and row.doc.shapes.nth(0).width == 35)
    .then(thin)
    .then(thin)
    .then(thin)
    .then(thin)
    .expect(row.doc.width == 10)
    .then(thin)
    .expect(row.doc.width == 10 and row.out.redraw)
    // `reps` keeps the expression shallow: the default Rust evaluator rejects a
    // serialized expression nested deeper than 128 levels.
    .then(reps(19, _ => thick))
    .expect(row.doc.width == 200)
    .then(thick)
    .expect(row.doc.width == 200 and row.out.redraw)

  // Overlapping buttons, pan priority, stale and mismatched releases,
  // cancellation, focus loss, and drafts dropped by tool and history changes.
  run capture_run = init
    .then(bnd(true, 0, 0))
    .then(tl(4))
    .then(pdn(0, 0, 0))
    .then(pdn(1, 20, 20))
    .expect(row.ctl.left == 1 and row.ctl.middle == 2 and not(row.out.focus) and not(row.out.redraw))
    .then(pdn(1, 4, 4))
    .expect(row.ctl.middle == 2 and row.ctl.prev == { x: 20, y: 20 })
    .then(pdn(0, 8, 8))
    .expect(row.ctl.left == 1 and row.ctl.start == P0 and row.out.focus and not(row.out.redraw))
    .then(pmv(1, 10, 5))
    .expect(row.ctl.cur == P0 and not(row.out.redraw))
    .then(pmv(2, 22, 18))
    .expect(row.doc.cx == -2 and row.doc.cy == 2 and row.out.redraw)
    .then(pup(0, 1, 30, 30))
    .expect(row.out.added_on and row.doc.shapes.nth(0).b == { x: 28, y: 32 } and row.ctl.middle == 2)
    .then(pup(1, 3, 0, 0))
    .expect(row.ctl.middle == 2 and not(row.out.redraw))
    .then(pup(1, 2, 0, 0))
    .expect(row.ctl.middle == 0)
    .then(pup(1, 2, 0, 0))
    .expect(row.ctl.middle == 0 and not(row.out.redraw))
    .then(pdn(0, 0, 0))
    .expect(row.ctl.left == 3)
    .then(pmv(3, 10, 10))
    .expect(row.ctl.cur == { x: 8, y: 12 })
    .then(cnc)
    .expect(row.ctl.left == 0 and row.ctl.middle == 0 and row.out.redraw and row.doc.cx == -2)
    .then(pdn(0, 0, 0))
    .expect(row.ctl.left == 4)
    .then(pmv(3, 50, 50))
    .expect(row.ctl.cur == row.ctl.start and not(row.out.redraw))
    .then(pup(0, 3, 50, 50))
    .expect(row.ctl.left == 4 and not(row.out.added_on))
    .then(fl)
    .expect(row.ctl.left == 0 and row.out.redraw and row.ctl.path == List())
    .then(tl(1))
    .then(pdn(0, 0, 0))
    .then(tl(2))
    .expect(row.ctl.left == 0 and row.out.redraw and row.ctl.path == List())
    .then(pup(0, 5, 10, 5))
    .expect(not(row.out.added_on) and not(row.out.redraw))
    .then(tl(4))
    .then(pdn(0, 0, 0))
    .then(und)
    .expect(row.ctl.left == 0 and row.out.changed and length(row.doc.shapes) == 0)
    .then(pup(0, 6, 10, 5))
    .expect(not(row.out.added_on) and length(row.doc.shapes) == 0)

  // Middle acquired before left (design.md acquisition order): moves with the
  // left token are ignored while the pan is active, a pan moves only the camera,
  // and the left gesture resumes after the middle release.
  run order_run = init
    .then(bnd(true, 0, 0))
    .then(tl(4))
    .then(pdn(1, 20, 20))
    .expect(row.ctl.middle == 1 and row.ctl.left == 0 and not(row.out.focus) and not(row.out.redraw))
    .then(pdn(0, 4, 4))
    .expect(row.ctl.left == 2 and row.ctl.middle == 1 and row.out.focus
      and row.ctl.start == { x: 4, y: 4 })
    .then(pmv(2, 8, 8))
    .expect(row.ctl.cur == { x: 4, y: 4 } and not(row.out.redraw))
    .then(pmv(1, 24, 20))
    .expect(row.doc.cx == -4 and row.doc.cy == 0 and row.out.redraw and row.ctl.left == 2)
    .then(pup(1, 1, 24, 20))
    .expect(row.ctl.middle == 0 and row.ctl.left == 2)
    .then(pmv(2, 8, 8))
    .expect(row.ctl.cur == { x: 4, y: 8 } and row.out.redraw)
    .then(pup(0, 2, 12, 8))
    .expect(row.out.added == 1 and row.doc.shapes.nth(0).kind == 3
      and row.doc.shapes.nth(0).a == { x: 4, y: 4 } and row.doc.shapes.nth(0).b == { x: 8, y: 8 })
}
