#+build darwin
package emaki_workspace_host

// Editable lasso for the Code and Rich panes. The portable package
// editable_lasso owns attachment identity, publication storage and settlement.
// This file projects the current rich_layout publication of the Code or Rich
// pane through lasso/layout.convert into lasso targets, forwards pointer,
// Escape and blur through the existing pane routes and paints the overlay
// inside the body clip after the content. Document panes are not attachable:
// lasso_document.odin drives their immutable document_host route instead.

import "core:math"
import el "../editable_lasso"
import "../lasso"
import ll "../lasso/layout"
import rl "../rich_layout"
import rich_editor "../rich_editor"
import sw "../strip_window"
import editor "../editor"
import "../heightmap"
import "../typography"
import "../document"
import mv "../metalview"
import window "../../vendor/gekko/window"

LASSO_HIT :: [4]f32{0.25, 0.55, 1.0, 0.25}
LASSO_STROKE :: [4]f32{0.25, 0.55, 1.0, 0.90}
LASSO_STROKE_WIDTH :: 2.0
LASSO_DOT_LIMIT :: 8192
// Regular weight of the Code layout publication.
CODE_FONT_WEIGHT :: 400

Lasso_Handle :: struct {
	key, lifetime: u64,
}

Lasso_State :: struct {
	att: el.Attachment,
	up:  bool,
	on:  bool, // overlay mode: pointer events draw strokes instead of selecting
	control: bool, // armed by the pane button, so it yields to composition
	pressed: bool, // the pane button holds the press
	result:  Lasso_Result, // last extraction of the pane sink
}

// attach_lasso binds the pane's own editable engine. The overlay is disabled
// until set_lasso_overlay enables it.
attach_lasso :: proc(ws: ^Workspace, key: u64, sink: el.Sink) -> (h: Lasso_Handle, err: Error) {
	b := box_of_key(ws, key)
	if b == nil {
		return {}, .No_Pane
	}
	if b.retiring || b.dead || b.destroyed {
		return {}, .Busy
	}
	if b.kind == .Document || !lasso_offered(b) {
		return {}, .Invalid
	}
	if b.lasso.up {
		return {}, .Busy
	}
	if el.attach(&b.lasso.att, b.allocator, sink) != .None {
		return {}, .Allocation
	}
	b.lasso.up = true
	b.lasso.on = false
	return Lasso_Handle{key, b.lasso.att.lifetime}, .None
}

lasso_box :: proc(ws: ^Workspace, h: Lasso_Handle) -> ^Pane_Box {
	b := box_of_key(ws, h.key)
	if b == nil || !b.lasso.up || b.lasso.att.lifetime != h.lifetime {
		return nil
	}
	return b
}

detach_lasso :: proc(ws: ^Workspace, h: Lasso_Handle) -> Error {
	b := lasso_box(ws, h)
	if b == nil {
		return .Stale
	}
	lasso_teardown(b)
	return .None
}

set_lasso_overlay :: proc(ws: ^Workspace, h: Lasso_Handle, on: bool) -> Error {
	b := lasso_box(ws, h)
	if b == nil {
		return .Stale
	}
	if !on && b.lasso.on {
		_ = el.blur(&b.lasso.att)
	}
	b.lasso.on = on
	if !on {b.lasso.control = false}
	return .None
}

// lasso_revoke retires the publication (suspension, metrics change).
lasso_revoke :: proc(ws: ^Workspace, h: Lasso_Handle) -> Error {
	b := lasso_box(ws, h)
	if b == nil {
		return .Stale
	}
	if el.revoke(&b.lasso.att) != .None {
		return .Limit
	}
	#partial switch b.kind {
	case .Code:
		rl.invalidate(&b.code_plan)
	case .Rich:
		rl.invalidate(&b.panel.plan)
	}
	return .None
}

// lasso_frame returns the borrowed frame only while the live editor and
// layout inputs equal the published ones. An edit hides it before redraw.
lasso_frame :: proc(ws: ^Workspace, h: Lasso_Handle) -> (f: lasso.Frame, s: el.Stamp, ok: bool) {
	b := lasso_box(ws, h)
	if b == nil || !lasso_current(b) {
		return {}, {}, false
	}
	return el.frame(&b.lasso.att, lasso_inputs(b))
}

// lasso_current reports whether the pane's own layout is current. A pane that
// is stale, unconfigured or mid-replacement has no authority to answer.
lasso_current :: proc(b: ^Pane_Box) -> bool {
	if b.kind == .Rich {
		_, ok := rich_editor.view(&b.panel)
		return ok
	}
	return rl.is_current(&b.code_plan, code_layout_inputs(b))
}

lasso_block_text :: proc(ws: ^Workspace, h: Lasso_Handle, s: el.Stamp, id: u64) -> (string, bool) {
	b := lasso_box(ws, h)
	if b == nil || !lasso_current(b) {
		return "", false
	}
	return el.block_text(&b.lasso.att, lasso_inputs(b), s, id)
}

lasso_wake :: proc(ws: ^Workspace, h: Lasso_Handle) -> (r: el.Request, ok: bool) {
	b := lasso_box(ws, h)
	if b == nil {
		return {}, false
	}
	return el.wake_pending(&b.lasso.att)
}

lasso_teardown :: proc(b: ^Pane_Box) {
	if b.lasso.up {
		el.detach(&b.lasso.att)
		lasso_result_destroy(b)
		b.lasso = {}
	}
}

// lasso_inputs samples every live input the projection depends on. The
// layout generation is deliberately absent: bounds, clip, extents and scale
// already change with any layout that matters and the engine revision and
// scroll cover edits, so a new frame generation alone never kills a stamp.
lasso_inputs :: proc(b: ^Pane_Box) -> el.Inputs {
	pl := b.placement
	if b.kind == .Rich {
		// layout_gen advances with every edit, selection, style and viewport
		// change the layout depends on. Scroll is compared separately.
		p := &b.panel
		tc := p.text_clip
		return el.Inputs {
			source = p.layout_gen,
			layout = p.layout_gen,
			scroll = f64(p.scroll_y),
			font = p.style.font_key,
			bounds = {b.body.x, b.body.y, b.body.w, b.body.h},
			clip = {f64(tc.x), f64(tc.y), f64(tc.width), f64(tc.height)},
			extent = {pl.logical[0], pl.logical[1]},
			pixels = {u32(max(pl.pixels[0], 0)), u32(max(pl.pixels[1], 0))},
			scale = pl.scale[0],
			wrap = p.style.wrap,
		}
	}
	// The painted engine. The projection count separates a marked preview from
	// the committed document when their revisions are equal.
	eng := code_engine(b)
	hm := editor.engine_heightmap(eng)
	return el.Inputs {
		source = editor.engine_revision(eng),
		layout = b.ime.projection,
		scroll = f64(editor.engine_scroll_top(eng)),
		heights = hm.rev,
		font = u64(transmute(u32)editor.engine_font_size(eng)),
		gutter = CODE_GUTTER,
		bounds = {b.body.x, b.body.y, b.body.w, b.body.h},
		clip = {b.body_clip.x, b.body_clip.y, b.body_clip.w, b.body_clip.h},
		extent = {pl.logical[0], pl.logical[1]},
		pixels = {u32(max(pl.pixels[0], 0)), u32(max(pl.pixels[1], 0))},
		scale = pl.scale[0],
		wrap = b.wrap.on,
	}
}

// --- pointer and key routes -------------------------------------------------

lasso_pointer :: proc(b: ^Pane_Box, ev: sw.Pointer_Event) -> (reply: sw.Reply, routed: bool) {
	lasso_yield(b)
	if !b.lasso.up || !b.lasso.on {
		return {}, false
	}
	p, ok := lasso.local_point_from_window(ev.window.x, ev.window.y, b.body.x, b.body.y)
	if !ok {
		_ = el.blur(&b.lasso.att)
		return {handled = true, damage = true, capture = .Release}, true
	}
	now := lasso_inputs(b)
	err: el.Error
	switch ev.phase {
	case .Down:
		err = el.down(&b.lasso.att, now, p)
		reply = {handled = true, damage = true, capture = .Acquire if err == .None else .None}
	case .Move:
		err = el.move(&b.lasso.att, p)
		reply = {handled = true, damage = true}
	case .Up:
		err = el.up(&b.lasso.att, now, p)
		reply = {handled = true, damage = true, capture = .Release}
	}
	if err != .None && err != .Busy {
		fail(b.ws, .Allocation)
	}
	return reply, true
}

// lasso_escape cancels an active stroke. It reports false otherwise so the
// ordinary key route runs unchanged.
lasso_escape :: proc(b: ^Pane_Box, ev: sw.Key_Event) -> bool {
	lasso_yield(b)
	if !b.lasso.up || !b.lasso.on || ev.code != window.KEY_ESCAPE || el.phase(&b.lasso.att) == .Idle {
		return false
	}
	_ = el.escape(&b.lasso.att)
	return true
}

// --- projection -------------------------------------------------------------

Lasso_Projection :: struct {
	targets: [dynamic]lasso.Target,
	blocks:  [dynamic]lasso.Block,
	clip:    [4]f64, // body-local x0, y0, x1, y1
	failed:  bool,
	inputs:  el.Inputs, // sampled before any run was measured
}

// Collect whenever attached and no live publication exists for the current
// inputs, with the overlay on or off, so a pane that was edited publishes a
// fresh layout for a pending stroke. Unchanged redraws and retries do no shaping.
lasso_wants_projection :: proc(b: ^Pane_Box) -> bool {
	if !b.lasso.up {
		return false
	}
	_, _, live := el.frame(&b.lasso.att, lasso_inputs(b))
	return !live || !lasso_current(b)
}

lasso_projection_begin :: proc(p: ^Lasso_Projection, b: ^Pane_Box, clip_x, clip_y, clip_w, clip_h: f64) {
	p.inputs = lasso_inputs(b)
	p.targets = make([dynamic]lasso.Target, 0, 64, b.allocator)
	p.blocks = make([dynamic]lasso.Block, 0, 16, b.allocator)
	p.clip = {clip_x - b.body.x, clip_y - b.body.y, clip_x - b.body.x + clip_w, clip_y - b.body.y + clip_h}
}

lasso_row :: proc(p: ^Lasso_Projection, id: uint, text: string) {
	if p.failed {
		return
	}
	if len(p.blocks) >= el.MAX_TARGETS {
		p.failed = true
		return
	}
	append(&p.blocks, lasso.Block{u64(id), text})
}

// lasso_project_rich moves panel-local targets into the body-local lasso frame
// before clipping. Block text comes from the same revision for lines with a
// visible target.
lasso_project_rich :: proc(p: ^Lasso_Projection, b: ^Pane_Box) {
	content := rich_content_bounds(b)
	bounds := b.panel.vp.bounds
	inset_points := rich_content_inset(b)
	inset, whole := floor_i32(inset_points)
	if bounds.x != content.x || bounds.y != content.y || bounds.width != content.w || bounds.height != content.h ||
	   !whole || f64(inset) != inset_points {
		p.failed = true
		return
	}
	tc := b.panel.text_clip
	x0, ok0 := ceil_i32(f64(tc.x) - b.body.x)
	y0, ok1 := ceil_i32(f64(tc.y) - b.body.y)
	x1, ok2 := floor_i32(f64(tc.x) + f64(tc.width) - b.body.x)
	y1, ok3 := floor_i32(f64(tc.y) + f64(tc.height) - b.body.y)
	if !(ok0 && ok1 && ok2 && ok3) {
		p.failed = true
		return
	}
	clip := rl.IRect{x0, y0, max(x1 - x0, 0), max(y1 - y0, 0)}
	if rl.is_empty(clip) {
		return // nothing painted, an empty projection is exact
	}
	frame, present, ferr := rich_editor.plan_frame(&b.panel, b.allocator)
	defer rl.frame_destroy(&frame)
	if ferr != .None || !present {
		p.failed = true
		return
	}
	for &target in frame.targets {
		x := i64(target.rect.x) + i64(inset)
		if x < i64(min(i32)) || x > i64(max(i32)) {
			p.failed = true
			return
		}
		target.rect.x = i32(x)
	}
	lasso_project_frame(p, b, frame, clip, lasso_rich_line)
}

// code_layout_inputs samples the live layout of the displayed Code engine. The
// viewport is the unclipped body-local text band, so a partly panned pane keeps
// the horizontal origin that code_draw paints at.
code_layout_inputs :: proc(b: ^Pane_Box) -> rl.Inputs {
	eng := code_engine(b)
	mark, marked := editor.engine_composition(eng)
	gutter := i32(CODE_GUTTER)
	return rl.Inputs {
		doc_version = editor.engine_revision(eng),
		fold_version = editor.engine_heightmap(eng).rev,
		font_key = u64(transmute(u32)editor.engine_font_size(eng)),
		content_key = b.ime.projection,
		viewport = {gutter, 0, max(i32(math.floor(b.body.w)) - gutter, 0), max(i32(math.floor(b.body.h)), 0)},
		scroll_y = editor.engine_scroll_top(eng),
		wrap = b.wrap.on,
		wrap_width = i32(code_wrap_width(b)),
		marked = rl.Opt_Range{present = marked, value = {mark.from, mark.to}},
		selection = editor.engine_selection(eng),
	}
}

// lasso_project_code publishes the displayed Code engine through the pane's own
// plan when it is stale, then projects that publication.
lasso_project_code :: proc(p: ^Lasso_Projection, b: ^Pane_Box) {
	live := code_layout_inputs(b)
	if live.viewport.w <= 0 || live.viewport.h <= 0 {
		return // nothing painted, an empty projection is exact
	}
	if !b.code_work_ready {
		if rl.workspace_init(&b.code_work, b.allocator) != .None {
			p.failed = true
			return
		}
		b.code_work_ready = true
	}
	if !rl.is_current(&b.code_plan, live) {
		eng := code_engine(b)
		data := rl.Content {
			text      = editor.engine_text(eng),
			selection = live.selection,
			revision  = live.doc_version,
			marked    = live.marked,
		}
		options := rl.Options {
			inputs = live,
			font = typography.Text_Style_Spec{size = editor.engine_font_size(eng), weight = CODE_FONT_WEIGHT, line_height = heightmap.line_height(editor.engine_heightmap(eng))},
			foreground = rl.Color(CODE_TEXT),
		}
		if rl.build(&b.code_plan, &b.code_work, data, options) != .None {
			rl.invalidate(&b.code_plan)
			p.failed = true
			return
		}
	}
	frame, present, ferr := rl.plan_frame(&b.code_plan, live, b.allocator)
	defer rl.frame_destroy(&frame)
	x0, ok0 := ceil_i32(p.clip[0])
	y0, ok1 := ceil_i32(p.clip[1])
	x1, ok2 := floor_i32(p.clip[2])
	y1, ok3 := floor_i32(p.clip[3])
	if ferr != .None || !present || !(ok0 && ok1 && ok2 && ok3) {
		p.failed = true
		return
	}
	clip := rl.IRect{x0, y0, max(x1 - x0, 0), max(y1 - y0, 0)}
	if !b.wrap.on {
		lasso_project_frame(p, b, frame, clip, lasso_code_line)
		return
	}
	// The plan stays the publication stamp. The targets follow the drawn rows.
	targets, ok := lasso_wrapped_targets(b)
	if !ok {
		p.failed = true
		return
	}
	defer delete(targets, b.allocator)
	lasso_project_frame(p, b, rl.Frame{revision = frame.revision, targets = targets}, clip, lasso_code_line)
}

// One run per word of every visual row of the visible lines, from the pane's
// own layout. Block ids are line indices, as the published plan numbers them.
lasso_wrapped_targets :: proc(b: ^Pane_Box) -> (out: []rl.Target, ok: bool) {
	a := b.allocator
	eng := code_engine(b)
	doc := editor.engine_doc(eng)
	lh := f64(heightmap.line_height(editor.engine_heightmap(eng)))
	rows := make([dynamic]rl.Visual_Row, a)
	blocks := make([dynamic]rl.Block_Ref, a)
	defer {
		for r in rows {delete(r.runs, a)}
		delete(rows)
		delete(blocks)
	}
	count := document.document_line_count(doc)
	for row, i in b.rows {
		l, built := code_layout(b, row.text, row.index + 1 < count, i)
		if !built {return nil, false}
		if _, err := append(&blocks, rl.Block_Ref{u64(row.index), row.range.from}); err != nil {return nil, false}
		for v in 0 ..< code_layout_rows(l) {
			from, to := 0, len(row.text)
			if len(l.cells) > 0 {
				from = mv.source_of_display(&l.m, l.line.stops[l.breaks[v]].byte_offset)
				if v + 1 < code_layout_rows(l) {to = mv.source_of_display(&l.m, l.line.stops[l.breaks[v + 1]].byte_offset)}
			}
			if to <= from {continue}
			runs, err := rl.split_runs(row.text[from:to], row.range.from + uint(from), nil, a)
			if err != .None {return nil, false}
			geom, gerr := make([]rl.Geom_Run, len(runs), a)
			if gerr != nil {
				delete(runs, a)
				return nil, false
			}
			y := f64(row.top) + f64(v) * lh
			for run, k in runs {
				left, width, spanned := code_layout_span(l, v, int(run.from - row.range.from), int(run.to - row.range.from))
				if !spanned {width = 0}
				x0 := i32(math.floor(CODE_GUTTER + left))
				x1 := i32(math.ceil(CODE_GUTTER + left + width))
				geom[k] = {bytes = run, rect = {x0, i32(math.floor(y)), max(x1 - x0, 0), i32(math.ceil(lh))}}
			}
			delete(runs, a)
			if _, aerr := append(&rows, rl.Visual_Row{line = uint(i), runs = geom}); aerr != nil {
				delete(geom, a)
				return nil, false
			}
		}
	}
	targets, terr := rl.snapshot_to_targets(rows[:], nil, blocks[:], a)
	if terr != .None {return nil, false}
	return targets, true
}

// Lasso_Line reads one logical line of the publication `revision`.
Lasso_Line :: #type proc(b: ^Pane_Box, revision, id: u64) -> (string, bool)

lasso_rich_line :: proc(b: ^Pane_Box, revision, id: u64) -> (string, bool) {
	return rich_editor.line_text(&b.panel, revision, id)
}

lasso_code_line :: proc(b: ^Pane_Box, revision, id: u64) -> (string, bool) {
	return rl.line_text(&b.code_plan, code_layout_inputs(b), revision, id)
}

// lasso_project_frame converts one published frame, clips its boxes to `clip`
// and records the text of each line that keeps a visible target.
lasso_project_frame :: proc(p: ^Lasso_Projection, b: ^Pane_Box, frame: rl.Frame, clip: rl.IRect, line: Lasso_Line) {
	conv, cerr := ll.convert(ll.Frame_Source{frame.revision, frame.targets}, b.allocator)
	defer ll.converted_destroy(&conv)
	if cerr != .None {
		p.failed = true
		return
	}
	seen := make(map[u64]bool, 16, b.allocator)
	defer delete(seen)
	for t in conv.frame.targets {
		x0, y0 := max(t.box.x0, clip.x), max(t.box.y0, clip.y)
		x1, y1 := min(t.box.x1, clip.x + clip.w), min(t.box.y1, clip.y + clip.h)
		if x1 <= x0 || y1 <= y0 {
			continue
		}
		if len(p.targets) >= el.MAX_TARGETS {
			p.failed = true
			return
		}
		clipped := t
		clipped.box = {x0, y0, x1, y1}
		append(&p.targets, clipped)
		if t.kind != .Text || seen[t.id] {
			continue
		}
		seen[t.id] = true
		text, ok := line(b, frame.revision, t.id)
		if !ok {
			p.failed = true
			return
		}
		lasso_row(p, uint(t.id), text)
	}
}

floor_i32 :: proc(v: f64) -> (i32, bool) {
	f := math.floor(v)
	if math.is_nan(f) || f < -2147483648.0 || f > 2147483647.0 {
		return 0, false
	}
	return i32(f), true
}

ceil_i32 :: proc(v: f64) -> (i32, bool) {
	f := math.ceil(v)
	if math.is_nan(f) || f < -2147483648.0 || f > 2147483647.0 {
		return 0, false
	}
	return i32(f), true
}

// lasso_finish commits a projection and then offers the armed request to the
// successfully prepared frame. Projection storage is released here.
lasso_finish :: proc(b: ^Pane_Box, p: ^Lasso_Projection, collected: bool, canvas_ok: bool) {
	if !b.lasso.up {
		return
	}
	now := lasso_inputs(b)
	if collected && !p.failed && canvas_ok {
		// Start inputs come from before measurement. If anything moved while
		// drawing, publish rejects the late projection.
		if err := el.publish(&b.lasso.att, p.inputs, now, p.targets[:], p.blocks[:]); err == .None {
			_ = el.publication_changed(&b.lasso.att, now)
		}
	}
	if collected {
		delete(p.targets)
		delete(p.blocks)
		p^ = {}
	}
	if req, ok := el.wake_pending(&b.lasso.att); ok && canvas_ok {
		_ = el.prepared_frame(&b.lasso.att, now, req)
		// A miss re-arms exactly one request. Schedule exactly one frame for
		// it. The two tick bound ends the chain.
		if _, again := el.wake_pending(&b.lasso.att); again {
			sw.host_damage(&b.ws.app.host)
		}
	}
}

// --- overlay ----------------------------------------------------------------

// lasso_paint draws clipped translucent hit boxes and the open stroke after
// the content. The stroke is a run of square dots along each segment (the
// canvas has rectangle fills only). It never closes the polygon.
lasso_paint :: proc(b: ^Pane_Box, c: ^sw.Canvas) {
	if !b.lasso.up || !b.lasso.on {
		return
	}
	att := &b.lasso.att
	if lasso.controller_phase(&att.controller) == .Idle || !lasso_current(b) {
		return
	}
	saved := c.clip
	c.clip = sw.Rect{b.body_clip.x, b.body_clip.y, b.body_clip.w, b.body_clip.h}
	defer c.clip = saved
	pts := lasso.controller_points(&att.controller)
	if len(pts) >= 3 {
		if f, _, ok := el.frame(att, lasso_inputs(b)); ok {
			for t in f.targets {
				if lasso.overlaps(pts, t.box) {
					r := sw.Rect{b.body.x + f64(t.box.x0), b.body.y + f64(t.box.y0), f64(i64(t.box.x1) - i64(t.box.x0)), f64(i64(t.box.y1) - i64(t.box.y0))}
					_ = sw.canvas_fill(c, r, LASSO_HIT)
				}
			}
		}
	}
	dots := 0
	for i in 0 ..< len(pts) - 1 {
		if !lasso_segment_paint(c, b.body.x, b.body.y, pts[i], pts[i + 1], &dots) {return}
	}
}

// One stroke segment as a run of square dots. It reports false once the dot
// limit is spent.
lasso_segment_paint :: proc(c: ^sw.Canvas, x0, y0: f64, a, z: lasso.Point, dots: ^int) -> bool {
	ax, ay := f64(a.x), f64(a.y)
	bx, by := f64(z.x), f64(z.y)
	n := int(min(max(abs(bx - ax), abs(by - ay)), 4096))
	for k in 0 ..= n {
		if dots^ >= LASSO_DOT_LIMIT {
			return false
		}
		t := f64(k) / f64(max(n, 1))
		x := ax + (bx - ax) * t - LASSO_STROKE_WIDTH / 2
		y := ay + (by - ay) * t - LASSO_STROKE_WIDTH / 2
		_ = sw.canvas_fill(c, sw.Rect{x0 + x, y0 + y, LASSO_STROKE_WIDTH, LASSO_STROKE_WIDTH}, LASSO_STROKE)
		dots^ += 1
	}
	return true
}
