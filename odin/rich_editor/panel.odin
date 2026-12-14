#+build darwin
// Package rich_editor is the interactive rich-text editor panel for the Metal client.
//
// It ports the host behaviour of crates/emaki-gpui/src/kit/{rich_editor.rs, rich_editor/view.rs,
// input.rs} at commit 6937479 and adds no editing engine: every edit goes through
// odin/rich_commands, every row and hit through odin/rich_layout and every pixel through
// odin/rich_paint. One reusable Panel takes a client supplied viewport and focus. The same
// dispatch runs headless (tests, replay) and behind the Gekko window adapter (window.odin).
// See design.md and implementation.md.
//
// Ownership: see design.md "Public contract". The Panel stays at a stable address, all calls
// are serial on the owner thread and reentrant mutation is rejected with Busy.
package rich_editor

import "base:runtime"
import "core:math"
import rl "../rich_layout"
import rc "../rich_commands"
import rp "../rich_paint"
import rich "../rich"
import typography "../typography"
import metal "../../vendor/gekko/metal"
import window "../../vendor/gekko/window"
import document "../document"

Error :: enum u8 {
	None,
	Invalid,
	Closed,
	Busy,
	Overflow,
	Allocation,
	Clipboard,
	Command,
	Layout,
	Stale,
	Native,
	Paint,
	GPU,
}

Viewport :: struct {
	bounds, clip: metal.Rect,
	metrics:      window.Metrics,
	focused:      bool,
}

Style :: struct {
	font:                          typography.Text_Style_Spec,
	font_key:                      u64,
	wrap:                          bool,
	cursor:                        rl.Cursor,
	foreground, caret, composition: rp.Color,
	gutter:                        rp.Gutter,
}

Clipboard :: struct {
	user:  rawptr,
	read:  proc(user: rawptr) -> (value: string, present, ok: bool),
	write: proc(user: rawptr, value: string) -> bool,
}

Kind :: enum u8 {
	Key,
	Insert,
	Down,
	Drag,
	Up,
	Scroll,
	Select,
	Mark,
	Commit,
	Unmark,
	Cancel,
	Toggle_Style,
	Align,
	Insert_Element,
	Invalidate,
}

Event :: struct {
	kind:             Kind,
	key, text:        string,
	mods:             window.Modifiers,
	x, y, dy:         f64,
	precise:          bool,
	target, relative: rc.Optional_Range,
	style:            rc.Inline_Style,
	align:            rich.Block_Align,
	media:            rich.Media_Kind,
}

Result :: struct {
	err:                                                     Error,
	handled, changed, selection_changed, input_changed:       bool,
	request_focus, redraw, submitted:                        bool,
}

State :: struct {
	content:                             rl.Content,
	history:                             rc.History_State,
	scroll_y:                            f32,
	focused, dragging, dirty, current:   bool,
	generation:                          u64,
}

// One IME composition over a preview owner. The committed owner is never touched before the
// composition is accepted.
@(private)
Composition :: struct {
	active: bool,
	orig:   document.Range, // replaced interval in the committed document
	ins:    document.Range, // current inserted interval in the preview document
}

@(private)
Snapshot :: struct {
	valid:  bool,
	vp:     Viewport,
	style:  Style,
	scroll: f32,
}

Panel :: struct {
	allocator:     runtime.Allocator,
	ready:         bool,
	busy:          int,
	adapters:      int, // active window adapters (and their callbacks): destroy refuses while > 0
	cmds:         rc.Rich_Commands,
	preview:       rc.Rich_Commands,
	comp:          Composition,
	style:         Style,
	vp:            Viewport,
	vp_valid:      bool, // a configured, nonempty, valid viewport
	plan:          rl.Plan,
	work:          rl.Workspace,
	built:         bool,
	built_gen:     u64,
	built_vp:      Snapshot,
	scroll_y:      f32,
	reveal:        bool,
	has_pref:      bool,
	pref_col:      uint,
	focused:       bool, // effective focus
	dragging:      bool,
	dirty:         bool,
	generation:    u64,
	acked:         u64,
	input_dead:    bool,
	serial:        u64, // counts composition starts, so a replaced preview is a visible change
	text_clip:     metal.Rect, // effective half-open text clip in window points
}

// ---------------------------------------------------------------------------
// Lifetime

init :: proc(p: ^Panel, text: string, store: ^rich.Rich_Store, style: Style, allocator := context.allocator) -> Error {
	if p == nil || p.ready || allocator.procedure == nil {
		return .Invalid
	}
	if !style_ok(style) {
		return .Invalid
	}
	p^ = {}
	p.allocator = allocator
	if e := rc.init(&p.cmds, text, store, allocator); e != .None {
		p^ = {}
		return command_error(e)
	}
	if e := rl.workspace_init(&p.work, allocator); e != .None {
		rc.destroy(&p.cmds)
		p^ = {}
		return layout_error(e)
	}
	p.style = style
	p.generation = 1
	p.dirty = true
	p.ready = true
	return .None
}

destroy :: proc(p: ^Panel) -> Error {
	if p == nil || !p.ready {
		return .None
	}
	if p.busy != 0 || p.adapters != 0 {
		return .Busy
	}
	discard_preview(p)
	rl.plan_destroy(&p.plan)
	rl.workspace_destroy(&p.work)
	rc.destroy(&p.cmds)
	p^ = {}
	return .None
}

@(private)
style_ok :: proc(s: Style) -> bool {
	f := s.font
	g := s.gutter
	// Every float must be finite: a NaN in any field would make snapshot equality false
	// forever and the layout permanently stale.
	return(
		finite32(f.size) && f.size > 0 &&
		finite32(f.line_height) && f.line_height > 0 &&
		finite32(f.weight) && finite32(f.tracking) &&
		color_ok(s.foreground) && color_ok(s.caret) && color_ok(s.composition) &&
		finite32(g.size) && finite32(g.line_height) && color_ok(g.background) && color_ok(g.foreground) \
	)
}

@(private)
color_ok :: proc(c: rp.Color) -> bool {
	return finite32(c[0]) && finite32(c[1]) && finite32(c[2]) && finite32(c[3])
}

@(private)
finite32 :: proc(v: f32) -> bool {
	return !math.is_nan(v) && !math.is_inf(v)
}

@(private)
finite64 :: proc(v: f64) -> bool {
	return !math.is_nan(v) && !math.is_inf(v)
}

@(private)
command_error :: proc(e: rc.Error) -> Error {
	#partial switch e {
	case .None:
		return .None
	case .Out_Of_Memory:
		return .Allocation
	case .Overflow, .Id_Exhausted:
		return .Overflow
	}
	return .Command
}

@(private)
layout_error :: proc(e: rl.Error) -> Error {
	#partial switch e {
	case .None:
		return .None
	case .Out_Of_Memory:
		return .Allocation
	case .Native:
		return .Native
	case .Overflow:
		return .Overflow
	}
	return .Layout
}

// ---------------------------------------------------------------------------
// The active owner: the preview while composing, the committed controller otherwise.

@(private)
owner :: proc(p: ^Panel) -> ^rc.Rich_Commands {
	return &p.preview if p.comp.active else &p.cmds
}

@(private)
discard_preview :: proc(p: ^Panel) {
	if p.comp.active {
		rc.destroy(&p.preview)
	}
	p.comp = {}
}

// bump advances the checked visual generation and marks damage. The dispatch entry rejects
// a nearly exhausted counter before any mutation, so bump itself cannot overflow.
@(private)
bump :: proc(p: ^Panel) {
	p.generation += 1
	p.dirty = true
	p.built = false
}

@(private)
generation_ok :: proc(p: ^Panel) -> bool {
	return p.generation < max(u64) - 16
}

// ---------------------------------------------------------------------------
// State and queries

state :: proc(p: ^Panel) -> State {
	if p == nil || !p.ready {
		return {}
	}
	o := owner(p)
	return State {
		content = rl.content(o),
		history = rc.history(&p.cmds),
		scroll_y = p.scroll_y,
		focused = p.focused,
		dragging = p.dragging,
		dirty = p.dirty,
		current = is_current(p),
		generation = p.generation,
	}
}

length_utf16 :: proc(p: ^Panel) -> uint {
	if p == nil || !p.ready {
		return 0
	}
	return utf16_length(rc.text(owner(p)))
}

selected_range :: proc(p: ^Panel) -> rc.UTF16_Range {
	if p == nil || !p.ready {
		return {}
	}
	return rc.selected_text_range(owner(p))
}

marked_range :: proc(p: ^Panel) -> rc.Optional_Range {
	if p == nil || !p.ready || !p.comp.active {
		return {}
	}
	return rc.marked_text_range(owner(p))
}

text_for_range :: proc(p: ^Panel, units: rc.UTF16_Range) -> (string, rc.UTF16_Range) {
	if p == nil || !p.ready {
		return "", {}
	}
	return rc.text_for_range(owner(p), units)
}

@(private)
viewport_snapshot :: proc(p: ^Panel) -> Snapshot {
	return Snapshot{valid = p.vp_valid, vp = p.vp, style = p.style, scroll = p.scroll_y}
}

@(private)
snapshot_equal :: proc(a, b: Snapshot) -> bool {
	return a.valid == b.valid && a.vp == b.vp && a.scroll == b.scroll && a.style == b.style
}

// is_current: generation, full viewport snapshot and the layout inputs all match.
@(private)
is_current :: proc(p: ^Panel) -> bool {
	if !p.ready || !p.vp_valid || !p.built || p.built_gen != p.generation {
		return false
	}
	if !snapshot_equal(p.built_vp, viewport_snapshot(p)) {
		return false
	}
	return rl.is_current(&p.plan, live_inputs(p))
}

@(private)
text_area :: proc(p: ^Panel) -> rl.IRect {
	inset: i32
	if p.style.gutter.enabled {
		inset = i32(rp.GUTTER_WIDTH)
	}
	w := i32(math.floor(p.vp.bounds.width)) - inset
	h := i32(math.floor(p.vp.bounds.height))
	return rl.IRect{inset, 0, w, h}
}

@(private)
live_inputs :: proc(p: ^Panel) -> rl.Inputs {
	o := owner(p)
	content := rl.content(o)
	area := text_area(p)
	return rl.Inputs {
		doc_version = rc.revision(o),
		font_key = p.style.font_key,
		content_key = p.generation,
		viewport = area,
		scroll_y = p.scroll_y,
		wrap_width = area.w,
		wrap = p.style.wrap,
		marked = content.marked,
		selection = content.selection,
	}
}

@(private)
window_origin :: proc(p: ^Panel) -> rl.Point {
	return rl.Point{f32(p.vp.bounds.x), f32(p.vp.bounds.y)}
}

// bounds_for_range reports the first visible fragment of a UTF-16 range in window points.
bounds_for_range :: proc(p: ^Panel, units: rc.UTF16_Range) -> (rl.Rect, bool) {
	r, _, ok := bounds_for_range_ex(p, units)
	return r, ok
}

// bounds_for_range_ex also reports the UTF-16 endpoint actually covered by the returned
// fragment: the end of the first visible row when the request wraps onto further rows.
@(private)
bounds_for_range_ex :: proc(p: ^Panel, units: rc.UTF16_Range) -> (rl.Rect, uint, bool) {
	if p == nil || !p.ready || !is_current(p) || units.from > units.to {
		return {}, 0, false
	}
	text := rc.text(owner(p))
	view := rl.view(&p.plan)
	lo := rc.utf16_to_byte(text, units.from)
	hi := rc.utf16_to_byte(text, units.to)
	origin := window_origin(p)
	inputs := live_inputs(p)
	if lo != hi {
		// A non-empty range is queried row by row so the reported endpoint is exactly the end
		// of the first row whose fragment is visible inside the effective clip. Rows scrolled
		// off or clipped away are skipped and never leak their endpoint.
		for row in view.rows {
			rb := row.visual.bytes
			sub_lo, sub_hi := max(lo, rb.from), min(hi, rb.to)
			if sub_lo >= sub_hi {
				continue
			}
			sub := rc.UTF16_Range{rc.byte_to_utf16(text, sub_lo), rc.byte_to_utf16(text, sub_hi)}
			r, ok := rl.ime_bounds_window(&p.plan, inputs, sub, origin)
			if !ok {
				continue
			}
			if c, cok := clip_to_text(p, r); cok {
				return c, sub.to, true
			}
		}
		if len(view.rows) != 0 {
			return {}, 0, false
		}
	}
	// A collapsed caret (or a plan without rows) is a single query.
	if r, ok := rl.ime_bounds_window(&p.plan, inputs, units, origin); ok {
		if c, cok := clip_to_text(p, r); cok {
			return c, units.to, true
		}
	}
	return {}, 0, false
}

// clip_to_text intersects a rectangle with the effective text clip. A zero-width caret is
// kept when its x lies inside the closed interval.
@(private)
clip_to_text :: proc(p: ^Panel, r: rl.Rect) -> (rl.Rect, bool) {
	c := p.text_clip
	left := max(r.x, f32(c.x))
	top := max(r.y, f32(c.y))
	right := min(r.x + r.w, f32(c.x + c.width))
	bottom := min(r.y + r.h, f32(c.y + c.height))
	if !(bottom > top) {
		return {}, false
	}
	if r.w == 0 {
		if r.x < f32(c.x) || r.x > f32(c.x + c.width) {
			return {}, false
		}
		return rl.Rect{r.x, top, 0, bottom - top}, true
	}
	if !(right > left) {
		return {}, false
	}
	return rl.Rect{left, top, right - left, bottom - top}, true
}

@(private)
inside_text_clip :: proc(p: ^Panel, x, y: f64) -> bool {
	c := p.text_clip
	return x >= c.x && x < c.x + c.width && y >= c.y && y < c.y + c.height
}

// character_index maps a window point to a UTF-16 offset: media first, then the plan.
character_index :: proc(p: ^Panel, point: rl.Point) -> (uint, bool) {
	if p == nil || !p.ready || !is_current(p) {
		return 0, false
	}
	if !inside_text_clip(p, f64(point.x), f64(point.y)) {
		return 0, false
	}
	if bytes, ok := media_hit(p, point); ok {
		return rc.byte_to_utf16(rc.text(owner(p)), bytes), true
	}
	return rl.character_index_window(&p.plan, live_inputs(p), point, window_origin(p))
}

// media_hit maps a point over a visible media slot to the byte of its U+FFFC marker.
@(private)
media_hit :: proc(p: ^Panel, point: rl.Point) -> (uint, bool) {
	view := rl.view(&p.plan)
	origin := window_origin(p)
	lx := point.x - origin.x
	ly := point.y - origin.y
	for m in view.media {
		r := m.rect
		if lx >= f32(r.x) && lx < f32(r.x + r.w) && ly >= f32(r.y) && ly < f32(r.y + r.h) {
			for el in rc.elements(owner(p)) {
				if el.id == m.id {
					return el.pos, true
				}
			}
		}
	}
	return 0, false
}
