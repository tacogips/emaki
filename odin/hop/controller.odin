#+build darwin
package hop

// Reusable editor/view controller. One Controller binds a Session to one
// editor.Engine and its prepared (unwrapped) metalview.View. The host decides
// shortcuts, focus, IME, redraw scheduling and submission; it routes explicit
// starts, committed scalar input and Escape here BEFORE ordinary editing.
//
// The controller never edits text and adds no history. A fresh Jump calls
// editor.engine_set_selection once with both endpoints at the original byte.
// Staleness: engine revision, selection, view placement (scroll, content, font,
// heightmap revision, resident window) and metalview.geometry_fresh are captured
// at start (including Await_Query) and re-checked before every query, narrowing,
// label exposure, encode and jump.
//
// Ownership: the caller owns a stable, never-copied Controller. The engine, view
// and its renderer are borrowed and must outlive it; call controller_destroy
// (which detaches and drains the renderer queue) before destroying or rebinding
// either. Calls are serialized on the host thread.

import "base:runtime"
import "../document"
import "../editor"
import "../heightmap"
import mv "../metalview"
import text "../../vendor/gekko/text"
import ui "../../vendor/gekko/ui"

// Everything about the committed view that a label position depends on.
Placement :: struct {
	scroll:      f32,
	content:     ui.Rect,
	hm_revision: u64,
	font_size:   f64,
	font_gen:    u64,
	window:      mv.Window,
	// The visible clip (content within viewport and logical target) the labels
	// were positioned against. metalview.geometry_fresh ignores viewport and
	// logical, so a narrowed viewport over unchanged bounds is caught here.
	clip:        ui.Rect,
	clip_ok:     bool,
	viewport:    ui.Rect,
	logical:     [2]f64,
}

Snapshot :: struct {
	revision:  u64,
	sel:       document.Selection,
	placement: Placement,
}

// What the host should do after a call.
Outcome :: struct {
	handled:           bool, // the input was consumed (do not insert or move)
	selection_changed: bool,
	redraw:            bool, // overlay appeared, changed or was removed, or selection moved
	result:            Result,
}

@(private)
Row_Ctx :: struct {
	view:      ^mv.View,
	allocator: runtime.Allocator,
	clip:      ui.Rect,
	clip_ok:   bool,
	left:      f32, // content.left
	scroll:    f32,
	hm:        ^heightmap.Heightmap,
	top:       f32, // content.top
	dmap:      mv.Display_Map,
	map_up:    bool,
	line:      ^text.Line,
	err:       Error,
}

Controller :: struct {
	allocator:   runtime.Allocator,
	eng:         ^editor.Engine,
	view:        ^mv.View,
	s:           Session,
	snap:        Snapshot,
	ctx:         Row_Ctx,
	style:       Style,
	// overlay state, see overlay.odin
	painter:     text.Painter,
	painter_up:  bool,
	glyphs:      [dynamic]^Glyph, // sorted by key
	retired:     [dynamic]^Glyph, // replaced while frames were in flight
	quads:       [dynamic]Overlay_Quad,
	draws:       [dynamic]text.Draw,
	rects:       [dynamic]Overlay_Rect,
	key_bytes:   [dynamic]u8, // reusable UTF-8 scratch for one suffix
	cache_scale: [2]f64,
	cache_font:  u64,
	cache_size:  f64,
	cache_set:   bool,
	outstanding: int,
	ready:       bool,
}

// Binds a zero Controller. `keys` is validated like session_init. On error the
// controller is left zero and nothing is retained.
controller_init :: proc(
	c: ^Controller,
	eng: ^editor.Engine,
	view: ^mv.View,
	keys: string = DEFAULT_KEYS,
	style: Style = {},
	allocator := context.allocator,
	policy: Label_Policy = .Bounded,
) -> (
	err: Error,
) {
	if c == nil {
		return .Bad_Input
	}
	c^ = {}
	if eng == nil || !eng.ready || view == nil || !view.ready || view.eng != eng {
		return .Bad_Input
	}
	st := style
	if st == {} {
		st = style_default()
	}
	if !style_valid(st) {
		return .Bad_Config
	}
	if serr := session_init(&c.s, keys, allocator, policy); serr != .None {
		return serr
	}
	if perr := text.painter_init(&c.painter, view.renderer, allocator); perr != .None {
		session_destroy(&c.s)
		c^ = {}
		return .Allocation if perr == .Allocation else .Overlay
	}
	c.allocator = allocator
	c.eng = eng
	c.view = view
	c.style = st
	c.glyphs = make([dynamic]^Glyph, 0, 0, allocator)
	c.retired = make([dynamic]^Glyph, 0, 0, allocator)
	c.quads = make([dynamic]Overlay_Quad, 0, 0, allocator)
	c.draws = make([dynamic]text.Draw, 0, 0, allocator)
	c.rects = make([dynamic]Overlay_Rect, 0, 0, allocator)
	c.key_bytes = make([dynamic]u8, 0, 0, allocator)
	c.painter_up = true
	c.ready = true
	return .None
}

// Cancels the session, waits for the renderer queue (every submission that may
// reference a label sprite), then releases all owned storage once. Safe on a zero
// or destroyed controller. Call before destroying or rebinding the engine or view.
controller_destroy :: proc(c: ^Controller) {
	if c == nil || !c.ready {
		return
	}
	session_cancel(&c.s)
	// Preserve live glyphs if a queue fence cannot be established.
	if !overlay_drain(c) {return}
	for g in c.glyphs {
		glyph_free(g, c.allocator)
	}
	for g in c.retired {
		glyph_free(g, c.allocator)
	}
	delete(c.glyphs)
	delete(c.retired)
	delete(c.quads)
	delete(c.draws)
	delete(c.rects)
	delete(c.key_bytes)
	if c.painter_up {
		text.painter_destroy(&c.painter)
	}
	session_destroy(&c.s)
	c^ = {}
}

@(private)
usable :: proc(c: ^Controller) -> bool {
	return c != nil && c.ready && c.eng != nil && c.eng.ready && c.view != nil && c.view.ready
}

controller_phase :: proc(c: ^Controller) -> Phase {
	if !usable(c) {
		return .Idle
	}
	return session_phase(&c.s)
}

controller_active :: proc(c: ^Controller) -> bool {
	return controller_phase(c) != .Idle
}

@(private)
snapshot_now :: proc(c: ^Controller, params: mv.Prepare_Params) -> Snapshot {
	clip, clip_ok := visible_clip(c.view, params)
	return Snapshot {
		revision = editor.engine_revision(c.eng),
		sel = editor.engine_selection(c.eng),
		placement = Placement {
			scroll = editor.engine_scroll_top(c.eng),
			content = mv.committed_content(c.view),
			hm_revision = heightmap.revision(&c.eng.hm),
			font_size = mv.view_font_size(c.view),
			font_gen = c.view.font_gen,
			window = mv.resident_rows(c.view),
			clip = clip,
			clip_ok = clip_ok,
			viewport = params.viewport,
			logical = params.logical,
		},
	}
}

// True when the active session no longer matches the engine, selection,
// placement or the committed geometry for `params`.
controller_stale :: proc(c: ^Controller, params: mv.Prepare_Params) -> bool {
	if !usable(c) {
		return true
	}
	return !mv.geometry_fresh(c.view, params) || snapshot_now(c, params) != c.snap
}

@(private)
rect_intersect :: proc(a, b: ui.Rect) -> (r: ui.Rect, ok: bool) {
	x0 := max(a.left, b.left)
	y0 := max(a.top, b.top)
	x1 := min(a.left + a.width, b.left + b.width)
	y1 := min(a.top + a.height, b.top + b.height)
	if !(x1 > x0) || !(y1 > y0) {
		return {}, false
	}
	return ui.Rect{x0, y0, x1 - x0, y1 - y0}, true
}

// Visible clip: committed content (gutter excluded) within the viewport and the
// logical target.
@(private)
visible_clip :: proc(view: ^mv.View, params: mv.Prepare_Params) -> (clip: ui.Rect, ok: bool) {
	r, ok1 := rect_intersect(mv.committed_content(view), params.viewport)
	if !ok1 {
		return {}, false
	}
	return rect_intersect(r, ui.Rect{0, 0, f32(params.logical.x), f32(params.logical.y)})
}

@(private)
ctx_setup :: proc(c: ^Controller, params: mv.Prepare_Params) {
	content := mv.committed_content(c.view)
	clip, ok := visible_clip(c.view, params)
	c.ctx = Row_Ctx {
		view      = c.view,
		allocator = c.allocator,
		clip      = clip,
		clip_ok   = ok,
		left      = content.left,
		top       = content.top,
		scroll    = editor.engine_scroll_top(c.eng),
		hm        = &c.eng.hm,
	}
}

@(private)
ctx_latch :: proc(ctx: ^Row_Ctx, err: Error) {
	if ctx.err == .None {
		ctx.err = err
	}
}

// A row qualifies when its band has positive intersection with the visible clip.
// Partial rows qualify.
@(private)
ctx_begin :: proc(user: rawptr, row: uint, line_from: uint, line: string, has_lf: bool) -> bool {
	ctx := (^Row_Ctx)(user)
	if ctx.err != .None || !ctx.clip_ok {
		return false
	}
	top, h := mv.row_band(ctx.hm, ctx.top, ctx.scroll, row)
	if !ui.finite(top) || !ui.finite(h) || !(h > 0) {
		return false
	}
	if _, ok := rect_intersect(ctx.clip, ui.Rect{ctx.clip.left, top, ctx.clip.width, h}); !ok {
		return false
	}
	ln := mv.row_line(ctx.view, row)
	if ln == nil {
		return false
	}
	if derr := mv.display_map_init(&ctx.dmap, line, has_lf, ctx.allocator); derr != .None {
		if derr == .Allocation {
			ctx_latch(ctx, .Allocation)
		} else {
			ctx_latch(ctx, .Geometry)
		}
		return false
	}
	ctx.map_up = true
	ctx.line = ln
	return true
}

// Measured caret x for a source byte. Tabs and replacement glyphs change only the
// display; the returned stop is never converted back to a jump byte.
@(private)
ctx_anchor :: proc(user: rawptr, local: int) -> (x: f32, visible: bool) {
	ctx := (^Row_Ctx)(user)
	if ctx.line == nil {
		return 0, false
	}
	d := mv.display_of_source(&ctx.dmap, local)
	caret, cerr := text.caret_at(ctx.line, d, .Primary)
	if cerr != .None {
		ctx_latch(ctx, .Geometry)
		return 0, false
	}
	cx := f32(caret.x)
	ax := ctx.left + cx
	if !(ax >= ctx.clip.left && ax < ctx.clip.left + ctx.clip.width) {
		return 0, false
	}
	return cx, true
}

@(private)
ctx_end :: proc(user: rawptr) {
	ctx := (^Row_Ctx)(user)
	if ctx.map_up {
		mv.display_map_destroy(&ctx.dmap)
		ctx.map_up = false
	}
	ctx.line = nil
}

@(private)
make_scan :: proc(c: ^Controller, cursor_row_only: bool) -> Scan {
	win := mv.resident_rows(c.view)
	return Scan {
		head = c.snap.sel.head,
		row_from = win.first,
		row_to = win.to,
		cursor_row_only = cursor_row_only,
		filter = Filter{user = &c.ctx, begin_row = ctx_begin, anchor = ctx_anchor, end_row = ctx_end},
	}
}

@(private)
finish :: proc(c: ^Controller, res: Result, serr: Error, had_labels: bool) -> (out: Outcome, err: Error) {
	out.handled = true
	failure := serr
	if failure == .None {
		failure = c.ctx.err
	}
	if failure != .None {
		session_cancel(&c.s)
		out.redraw = had_labels
		return out, failure
	}
	out.result = res
	if res.kind == .Jump {
		if editor.engine_revision(c.eng) != c.snap.revision {
			out.result = Result {
				kind   = .Cancel,
				reason = .Stale,
			}
		} else {
			before := editor.engine_selection(c.eng)
			editor.engine_set_selection(c.eng, document.selection_cursor(res.byte))
			out.selection_changed = before != editor.engine_selection(c.eng)
		}
	}
	out.redraw = had_labels || session_phase(&c.s) == .Choosing || out.selection_changed
	return out, .None
}

// Starts Word, Line or Char hop, replacing any prior session. The view must have
// a fresh committed geometry for `params`. Char waits for its query scalar.
controller_start :: proc(
	c: ^Controller,
	kind: Kind,
	params: mv.Prepare_Params,
	cursor_row_only := false,
) -> (
	out: Outcome,
	err: Error,
) {
	if !usable(c) {
		return {}, .Not_Ready
	}
	had_labels := session_phase(&c.s) == .Choosing
	session_cancel(&c.s)
	if !mv.geometry_fresh(c.view, params) {
		return Outcome{redraw = had_labels}, .Geometry
	}
	c.snap = snapshot_now(c, params)
	ctx_setup(c, params)
	res, serr := session_start(&c.s, editor.engine_doc(c.eng), kind, make_scan(c, cursor_row_only), c.snap.revision)
	return finish(c, res, serr, had_labels)
}

// Feeds one committed scalar. Returns handled = false when no session is active so
// the host can process unrelated idle input.
controller_feed :: proc(c: ^Controller, r: rune, params: mv.Prepare_Params) -> (out: Outcome, err: Error) {
	if !usable(c) {
		return {}, .Not_Ready
	}
	if session_phase(&c.s) == .Idle {
		return {}, .None
	}
	had_labels := session_phase(&c.s) == .Choosing
	if controller_stale(c, params) {
		session_cancel(&c.s)
		return Outcome {
				handled = true,
				redraw = had_labels,
				result = Result{kind = .Cancel, reason = .Stale},
			},
			.None
	}
	ctx_setup(c, params)
	res, serr := session_feed(&c.s, editor.engine_doc(c.eng), r, c.snap.revision)
	return finish(c, res, serr, had_labels)
}

// Escape, explicit cancel, blur or host invalidation. Never moves the selection.
// Repeated calls are harmless.
controller_cancel :: proc(c: ^Controller) -> Outcome {
	if !usable(c) || session_phase(&c.s) == .Idle {
		return {}
	}
	had_labels := session_phase(&c.s) == .Choosing
	session_cancel(&c.s)
	return Outcome{handled = true, redraw = had_labels, result = Result{kind = .Cancel, reason = .Requested}}
}

// Drops a session whose snapshot no longer matches (call after edits, scroll,
// resize or reprepare). Returns whether a redraw is needed to remove labels.
controller_sync :: proc(c: ^Controller, params: mv.Prepare_Params) -> (redraw: bool) {
	if !usable(c) || session_phase(&c.s) == .Idle {
		return false
	}
	if !controller_stale(c, params) {
		return false
	}
	had_labels := session_phase(&c.s) == .Choosing
	session_cancel(&c.s)
	return had_labels
}
