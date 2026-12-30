package editor_scene

// Gekko scene adapter for the editor engine. It alone imports the scene layer.
// The engine pointer is passed in; no UI type appears in the editor package.
//
// Frame order follows vendor/gekko/ui/scene_test.odin: begin_frame, push the
// content clip, add one focusable Ordinary target, add non-pickable
// decorations, pop the clip, then commit_frame and deliver its effects. The
// host owns the Window, allocates the ID and closes the window.
//
// Text geometry comes from a pluggable Shaper over the same shaped line:
//   hit(row, text, x)       -> row-relative byte offset
//   measure(row, text, off) -> local caret x at a scalar boundary
// Both return a success flag. Nothing here estimates x from byte or scalar
// counts. Callback text is borrowed for the call only.
//
// Selection painting uses two measured endpoints per row and so assumes a
// contiguous visual span per row; discontiguous bidirectional selections would
// need a shaped span iterator.
//
// Engine access goes through the public editor getters and setters only. Their
// checked getters assert that the engine is ready.

import "core:math"
import "../document"
import "../editor"
import "../heightmap"
import ui "../../vendor/gekko/ui"

Hit_Proc :: #type proc(user: rawptr, row: uint, text: string, x: f32) -> (offset: uint, ok: bool)
Measure_Proc :: #type proc(user: rawptr, row: uint, text: string, offset: uint) -> (x: f32, ok: bool)
// A hit for a host that wraps lines: y is measured from the top of the line.
Hit_Row_Proc :: #type proc(user: rawptr, row: uint, text: string, x, y: f32) -> (offset: uint, ok: bool)

Shaper :: struct {
	user:    rawptr,
	hit:     Hit_Proc,
	measure: Measure_Proc,
	hit_row: Hit_Row_Proc, // used instead of hit when set
}

Style :: struct {
	surface:         ui.Color, // content target fill
	selection:       ui.Color,
	caret:           ui.Color,
	caret_width:     f32,
	lf_marker_width: f32, // end marker for a selected LF
}

style_default :: proc() -> Style {
	return Style {
		surface = ui.Color{0, 0, 0, 0},
		selection = ui.Color{0.2, 0.4, 0.9, 0.35},
		caret = ui.Color{0, 0, 0, 1},
		caret_width = 1,
		lf_marker_width = 4,
	}
}

Staged :: struct {
	valid:   bool,
	content: ui.Rect,
	has_vh:  bool, // content height is usable as the viewport height
	vh:      f32,
	scroll:  f32, // proposed clamped scroll used while drawing
}

Drawn :: struct {
	valid:    bool,
	revision: u64,
	hm_rev:   u64,
	scroll:   f32,
	sel:      document.Selection,
	caret:    bool,
}

Adapter :: struct {
	id:            ui.ID,
	style:         Style,
	content:       ui.Rect, // committed content rectangle
	has_geometry:  bool,
	staged:        Staged,
	focused:       bool,
	caret_visible: bool,
	dragging:      bool,
	anchor:        uint, // fixed at Down
	redraw:        bool,
	drawn:         Drawn,
}

adapter_init :: proc(a: ^Adapter, id: ui.ID, style: Style) {
	a^ = {}
	a.id = id
	a.style = style
}

// True when the committed scene is stale: an input handler marked it, or the
// revision, scroll, selection or caret visibility changed since the last commit.
// Selection and scroll changes redraw even when the revision is unchanged.
adapter_needs_redraw :: proc(a: ^Adapter, eng: ^editor.Engine) -> bool {
	if a.redraw || !a.drawn.valid {
		return true
	}
	d := a.drawn
	changed :=
		d.revision != editor.engine_revision(eng) ||
		d.hm_rev != heightmap.revision(editor.engine_heightmap(eng)) ||
		d.scroll != editor.engine_scroll_top(eng)
	changed = changed || d.sel != editor.engine_selection(eng) || d.caret != a.caret_visible
	return changed
}

// ---------------------------------------------------------------------------
// Frame building

// adapter_build opens a frame, adds this editor and, on failure, aborts the
// builder so the prior committed geometry stays in force. Follow it with
// adapter_commit. Several editors in one frame use ui.begin_frame, one
// adapter_add each, one ui.commit_frame and adapter_publish + adapter_deliver
// per editor (adapter_discard after a failed commit).
adapter_build :: proc(
	a: ^Adapter,
	eng: ^editor.Engine,
	w: ^ui.Window,
	viewport, content: ui.Rect,
	shaper: Shaper,
) -> ui.Frame_Error {
	if err := ui.begin_frame(w, viewport); err != .None {
		a.staged = {}
		return err
	}
	if err := adapter_add(a, eng, w, content, shaper); err != .None {
		ui.abort_frame(w)
		return err
	}
	return .None
}

// adapter_add pushes the content clip, adds one focusable Ordinary target,
// adds the non-pickable decorations and pops the clip, then stages the new
// content rectangle and the proposed clamped view. The Window builder must be
// open. A failing step invalidates the builder (the host aborts it); nothing is
// published until a successful commit.
adapter_add :: proc(a: ^Adapter, eng: ^editor.Engine, w: ^ui.Window, content: ui.Rect, shaper: Shaper) -> ui.Frame_Error {
	_ = editor.engine_revision(eng) // checked getter: asserts the engine is ready
	a.staged = {}
	st := Staged {
		content = content,
	}
	st.vh = editor.engine_viewport_height(eng)
	if content.height > 0 {
		st.vh = content.height
		st.has_vh = true
	}
	st.scroll = heightmap.clamp_scroll(editor.engine_heightmap(eng), editor.engine_scroll_top(eng), st.vh)

	if err := ui.push_clip(w, content); err != .None {
		return err
	}
	if err := ui.add_target(w, a.id, content, .Ordinary, true, a.style.surface); err != .None {
		return err
	}
	if err := add_decorations(a, eng, w, shaper, st); err != .None {
		return err
	}
	if err := ui.pop_clip(w); err != .None {
		return err
	}
	st.valid = true
	a.staged = st
	return .None
}

@(private)
add_decorations :: proc(a: ^Adapter, eng: ^editor.Engine, w: ^ui.Window, shaper: Shaper, st: Staged) -> ui.Frame_Error {
	if shaper.measure == nil || !(st.content.height > 0) {
		return .None
	}
	hm := editor.engine_heightmap(eng)
	doc := editor.engine_doc(eng)
	sel := editor.engine_selection(eng)
	first, last := heightmap.visible_range(hm, st.scroll, st.vh)
	lo := document.selection_from(sel)
	hi := document.selection_to(sel)
	head_row := document.document_line_at_offset(doc, sel.head)
	for row in first ..< last {
		band_top := st.content.top + (heightmap.line_top(hm, row) - st.scroll)
		band_h := heightmap.text_height(hm, row)
		if lo < hi {
			rect, ok := selection_rect(a, eng, shaper, row, lo, hi, st.content, band_top, band_h)
			if ok {
				if err := ui.add_decoration(w, rect, .Ordinary, a.style.selection); err != .None {
					return err
				}
			}
		}
		if lo == hi && a.caret_visible && row == head_row {
			rect, ok := caret_rect(a, eng, shaper, row, st.content, band_top, band_h)
			if ok {
				if err := ui.add_decoration(w, rect, .Ordinary, a.style.caret); err != .None {
					return err
				}
			}
		}
	}
	return .None
}

@(private)
selection_rect :: proc(
	a: ^Adapter,
	eng: ^editor.Engine,
	shaper: Shaper,
	row, lo, hi: uint,
	content: ui.Rect,
	band_top, band_h: f32,
) -> (
	ui.Rect,
	bool,
) {
	doc := editor.engine_doc(eng)
	r := document.document_line_range(doc, row)
	has_lf := row + 1 < document.document_line_count(doc)
	row_end := r.to + 1 if has_lf else r.to // exclusive end including the LF
	s := max(lo, r.from)
	t := min(hi, row_end)
	if s >= t {
		return {}, false
	}
	text := document.document_line_text(doc, row)
	x0, ok0 := shaper.measure(shaper.user, row, text, min(s, r.to) - r.from)
	x1, ok1 := shaper.measure(shaper.user, row, text, min(t, r.to) - r.from)
	if !ok0 || !ok1 || !finite(x0) || !finite(x1) {
		return {}, false
	}
	if x1 < x0 {
		x0, x1 = x1, x0
	}
	if t > r.to { 	// the LF is selected: narrow end marker, even on an empty row
		x1 += a.style.lf_marker_width
	}
	return clip_rect(ui.Rect{content.left + x0, band_top, x1 - x0, band_h}, content)
}

@(private)
caret_rect :: proc(
	a: ^Adapter,
	eng: ^editor.Engine,
	shaper: Shaper,
	row: uint,
	content: ui.Rect,
	band_top, band_h: f32,
) -> (
	ui.Rect,
	bool,
) {
	doc := editor.engine_doc(eng)
	r := document.document_line_range(doc, row)
	off := min(editor.engine_selection(eng).head, r.to) - r.from
	x, ok := shaper.measure(shaper.user, row, document.document_line_text(doc, row), off)
	if !ok || !finite(x) {
		return {}, false
	}
	return clip_rect(ui.Rect{content.left + x, band_top, a.style.caret_width, band_h}, content)
}

// Intersection with the content rect; ok only for a positive-area result.
@(private)
clip_rect :: proc(r, bounds: ui.Rect) -> (ui.Rect, bool) {
	if !ui.rect_valid(r) || !ui.rect_valid(bounds) {
		return {}, false
	}
	out, ok := ui.area_intersect(r, bounds)
	if !ok || !ui.rect_valid(out) {return {}, false}
	return out, true
}

// adapter_commit publishes the staged frame. Geometry and the viewport height
// are applied only on success; effects (including target disappearance) are
// delivered afterwards. A failed or deferred commit keeps prior input geometry.
adapter_commit :: proc(a: ^Adapter, eng: ^editor.Engine, shaper: Shaper, w: ^ui.Window) -> ui.Frame_Error {
	_ = editor.engine_revision(eng) // checked getter: asserts the engine is ready
	fx, err := ui.commit_frame(w)
	if err != .None {
		adapter_discard(a)
		return err
	}
	adapter_publish(a, eng)
	adapter_deliver(a, eng, shaper, w, fx)
	return .None
}

// Drops staged geometry after a failed or aborted commit.
adapter_discard :: proc(a: ^Adapter) {
	a.staged = {}
}

// Publishes staged geometry and applies the viewport height. Call only after a
// successful ui.commit_frame.
adapter_publish :: proc(a: ^Adapter, eng: ^editor.Engine) {
	st := a.staged
	a.staged = {}
	if !st.valid {
		return
	}
	a.content = st.content
	a.has_geometry = true
	if st.has_vh {
		editor.engine_set_viewport_height(eng, st.vh)
	}
	a.drawn = Drawn {
		true,
		editor.engine_revision(eng),
		heightmap.revision(editor.engine_heightmap(eng)),
		editor.engine_scroll_top(eng),
		editor.engine_selection(eng),
		a.caret_visible,
	}
	a.redraw = false
}

// ---------------------------------------------------------------------------
// Input routing

@(private)
Delivery :: struct {
	a:      ^Adapter,
	eng:    ^editor.Engine,
	shaper: Shaper,
}

@(private)
delivery_sink :: proc(user: rawptr, w: ^ui.Window, fx: ui.Effect) {
	d := (^Delivery)(user)
	adapter_effect(d.a, d.eng, d.shaper, fx)
}

// Delivers effects in order; only effects naming this adapter's ID act.
adapter_deliver :: proc(a: ^Adapter, eng: ^editor.Engine, shaper: Shaper, w: ^ui.Window, fx: ui.Effects) {
	d := Delivery{a, eng, shaper}
	ui.deliver(w, fx, delivery_sink, &d)
}

adapter_pointer_down :: proc(a: ^Adapter, eng: ^editor.Engine, shaper: Shaper, w: ^ui.Window, p: ui.Point) {
	adapter_deliver(a, eng, shaper, w, ui.input_down(w, p))
}

adapter_pointer_move :: proc(a: ^Adapter, eng: ^editor.Engine, shaper: Shaper, w: ^ui.Window, p: ui.Point) {
	adapter_deliver(a, eng, shaper, w, ui.input_move(w, p))
}

adapter_pointer_up :: proc(a: ^Adapter, eng: ^editor.Engine, shaper: Shaper, w: ^ui.Window, p: ui.Point) {
	adapter_deliver(a, eng, shaper, w, ui.input_up(w, p))
}

adapter_pointer_cancel :: proc(a: ^Adapter, eng: ^editor.Engine, shaper: Shaper, w: ^ui.Window) {
	adapter_deliver(a, eng, shaper, w, ui.input_cancel(w))
}

// Applies one effect. Focus enables the caret. Down fixes a hit-tested anchor
// and collapses the selection. Captured Move and the final Up extend from the
// anchor, clamping outside points to the visible content. Up and Cancel end
// the drag; Cancel does not blur. Blur hides the caret and clears the drag.
// Read-only engines still select.
adapter_effect :: proc(a: ^Adapter, eng: ^editor.Engine, shaper: Shaper, fx: ui.Effect) {
	if a.id == ui.NO_ID || fx.id != a.id {
		return
	}
	#partial switch fx.kind {
	case .Focus:
		a.focused = true
		a.caret_visible = true
		a.redraw = true
	case .Blur:
		a.focused = false
		a.caret_visible = false
		a.dragging = false
		a.redraw = true
	case .Down:
		off, ok := adapter_hit(a, eng, shaper, fx.point)
		if ok {
			a.dragging = true
			a.anchor = off
			editor.engine_set_selection(eng, document.selection_cursor(off))
		}
		a.redraw = true
	case .Move, .Up:
		if a.dragging {
			off, ok := adapter_hit(a, eng, shaper, fx.point)
			if ok {
				editor.engine_set_selection(eng, document.Selection{a.anchor, off})
			}
			if fx.kind == .Up {
				a.dragging = false
			}
			a.redraw = true
		}
	case .Cancel:
		a.dragging = false
		a.redraw = true
	}
}

// Maps a window point to a scalar-boundary byte offset using the committed
// content rectangle, clamped to the visible content edges. Callback failure,
// nonfinite geometry or missing geometry gives ok = false.
adapter_hit :: proc(a: ^Adapter, eng: ^editor.Engine, shaper: Shaper, p: ui.Point) -> (offset: uint, ok: bool) {
	if !a.has_geometry || (shaper.hit == nil && shaper.hit_row == nil) || !ui.point_finite(p) {
		return 0, false
	}
	c := a.content
	if !(c.height > 0) {
		return 0, false
	}
	scroll := editor.engine_scroll_top(eng)
	lx := min(max(p.x - c.left, 0), c.width)
	ly := min(max(p.y - c.top, 0), c.height)
	y := scroll + ly
	if ly >= c.height {
		y = f32_prev(scroll + c.height) // stay inside the last visible row
	}
	if !finite(y) {
		return 0, false
	}
	doc := editor.engine_doc(eng)
	line, _ := heightmap.line_at_height(editor.engine_heightmap(eng), y) // above/below blocks map to the owning row
	r := document.document_line_range(doc, line)
	text := document.document_line_text(doc, line)
	local: uint
	hok: bool
	if shaper.hit_row != nil {
		local, hok = shaper.hit_row(shaper.user, line, text, lx, y - heightmap.line_top(editor.engine_heightmap(eng), line))
	} else {
		local, hok = shaper.hit(shaper.user, line, text, lx)
	}
	if !hok {
		return 0, false
	}
	local = min(local, uint(len(text))) // bound before adding the line start
	return document.document_clamp_char_boundary(doc, r.from + local), true
}

// Routes a host wheel point through window_pick; the winning ID scrolls with
// positive pixels downward. Gekko has no wheel effect. Returns true when this
// adapter's target won.
adapter_wheel :: proc(a: ^Adapter, eng: ^editor.Engine, w: ^ui.Window, p: ui.Point, delta_y: f32) -> bool {
	if !ui.point_finite(p) || !finite(delta_y) {
		return false
	}
	pick := ui.window_pick(w, p)
	if pick.kind != .Target || pick.id != a.id {
		return false
	}
	before := editor.engine_scroll_top(eng)
	editor.engine_scroll_by(eng, delta_y)
	if editor.engine_scroll_top(eng) != before {
		a.redraw = true
	}
	return true
}

// ---------------------------------------------------------------------------

@(private)
finite :: proc(x: f32) -> bool {
	return !math.is_nan(x) && !math.is_inf(x)
}

// Next representable f32 below a positive finite value; other inputs unchanged.
@(private)
f32_prev :: proc(x: f32) -> f32 {
	if !(x > 0) || !finite(x) {
		return x
	}
	bits := transmute(u32)x
	bits -= 1
	return transmute(f32)bits
}
