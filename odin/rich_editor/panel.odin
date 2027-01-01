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
import codec "../rich_codec"
import rp "../rich_paint"
import rich "../rich"
import typography "../typography"
import gpu "../../vendor/gekko/gpu"
import window "../../vendor/gekko/window"
import document "../document"
import ui "../../vendor/gekko/ui"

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
	bounds, clip: gpu.Rect,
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
	Middle_Down, Middle_Drag, Middle_Up, Middle_Cancel, Pinch,
}

Event :: struct {
	kind:             Kind,
	key, text:        string,
	mods:             window.Modifiers,
	x, y, dy, change:         f64,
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

// Media_Observer is borrowed until detach. Callbacks run synchronously under the
// panel mutation guard; view and elements are read-only borrows for that call.
// invalidated revokes geometry authority, while layout publishes a fresh view.
Media_Observer :: struct {
	closing: proc(user: rawptr),
	// Text and images need the target, so the whole draw is borrowed for the call.
	draw_video: proc(user: rawptr, enc: ^gpu.Encoder, draw: ^rp.Media_Draw, layout: u64) -> bool,
	press: proc(user: rawptr, view: rl.View, items: []rich.Rich_Element, viewport: Viewport, generation: u64, x,y: f64) -> (handled, changed: bool),
	service: proc(user: rawptr, can_publish: bool) -> (changed, reconcile: bool, err: Error),
	needs_service: proc(user: rawptr) -> bool,
	user: rawptr,
	invalidated: proc(user: rawptr, items: []rich.Rich_Element, replaced: bool),
	layout: proc(user: rawptr, view: rl.View, items: []rich.Rich_Element, viewport: Viewport, generation: u64),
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

// Resolve only from memory. The returned slice must remain valid until
// the next call or panel destruction. The UTF-8 input is borrowed for this
// call only, including the current marked-text preview.
Source_Previews :: struct {
	user: rawptr,
	resolve: proc(user: rawptr, text: string) -> []rl.Line_Preview,
}

Panel :: struct {
	source_previews: Source_Previews,
	preview_slots: []rl.Line_Preview,
	slots_current: bool,
	allocator:     runtime.Allocator,
	ready:         bool,
	busy:          int,
	adapters:      int, // active window adapters (and their callbacks): destroy refuses while > 0
	grant:         bool, // scoped synthetic-input grant of an unattended driver callback; never focus
	reading:       bool,
	source_mode:   bool, // plain source with an explicit save shortcut
	save_shortcut: bool, // opt rich documents into composition-safe Command-S and Command-Return
	media_observer: Media_Observer,
	media_encode: Media_Encode,
	media_attached: bool,
	blocks:        ^Blocks, // editable block attachment, borrowed until close_blocks
	block_attachments, block_presses: u64, // canvas authority stamps, never reused
	cmds:         rc.Rich_Commands,
	preview:       rc.Rich_Commands,
	comp:          Composition,
	style:         Style,
	vp:            Viewport,
	vp_valid:      bool, // a configured, nonempty, valid viewport
	plan:          rl.Plan,
	work:          rl.Workspace,
	built:         bool,
	edit_layouts: u64,
	retained:      bool,
	retained_observed: Observed,
	retained_vp: Snapshot,
	retained_stamp: u64,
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
	layout_gen:    u64, // changes only when layout inputs may have changed
	acked:         u64,
	input_dead:    bool,
	serial:        u64, // counts composition starts, so a replaced preview is a visible change
	text_clip:     gpu.Rect, // effective half-open text clip in window points
}

// ---------------------------------------------------------------------------
// Lifetime

// Source editors persist UTF-8 only. Suppress formatting commands that
// cannot survive a reopen, and submit on Command-S or Command-Return.
// The client owns persistence and decides how to report a failed save.
init_source :: proc(p: ^Panel, text: string, style: Style, allocator := context.allocator, previews := Source_Previews{}) -> Error {
	if e := init(p,text,nil,style,allocator); e != .None {return e}
	p.source_mode = true
	rl.workspace_raise_budget(&p.work, rl.source_budget(len(text)))
	p.source_previews = previews
	return .None
}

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
	p.layout_gen = 1
	p.dirty = true
	p.ready = true
	return .None
}

destroy :: proc(p: ^Panel) -> Error {
	if p == nil || !p.ready {
		return .None
	}
	if p.busy != 0 || p.adapters != 0 || p.media_attached || p.blocks != nil {
		return .Busy
	}
	discard_preview(p)
	rl.plan_destroy(&p.plan)
	rl.workspace_destroy(&p.work)
	rc.destroy(&p.cmds)
	p^ = {}
	return .None
}

// The observer must outlive attachment. A current layout is delivered immediately.
attach_media_observer :: proc(p: ^Panel, observer: Media_Observer) -> Error {
	if p == nil || !p.ready {return .Closed}
	if p.busy != 0 || p.media_attached {return .Busy}
	if observer.invalidated == nil || observer.layout == nil {return .Invalid}
	p.media_observer = observer
	p.media_attached = true
	p.busy += 1
	defer p.busy -= 1
	if is_current(p) {
		observer.layout(observer.user, rl.view(&p.plan), rc.elements(owner(p)), p.vp, p.built_gen)
	} else {
		observer.invalidated(observer.user, rc.elements(owner(p)), false)
	}
	return .None
}

// The guard spans both resident slots and any new admission. A service
// turn damages the visual generation at most once and never rebuilds text.
service_media :: proc(p: ^Panel, user: rawptr) -> Error {
	if p == nil || !p.ready {return .Closed}
	if p.busy != 0 {return .Busy}
	o := p.media_observer
	if !p.media_attached || o.user != user || o.service == nil {return .Invalid}
	p.busy += 1
	defer p.busy -= 1
	can_publish := generation_ok(p)
	changed, reconcile, err := o.service(user, can_publish)
	if !can_publish {return .Overflow}
	if reconcile && is_current(p) {
		o.layout(user, rl.view(&p.plan), rc.elements(owner(p)), p.vp, p.built_gen)
		changed = true
	}
	if changed {visual_damage(p)}
	return err
}

// Revisit capacity-blocked demand without forcing a fresh layout.
reconcile_media :: proc(p: ^Panel,user: rawptr) -> Error {
	if p == nil || !p.ready {return .Closed}
	if p.busy != 0 {return .Busy}
	if !p.media_attached || p.media_observer.user != user {return .Invalid}
	if !is_current(p) {return .Stale}
	p.busy += 1
	defer p.busy -= 1
	p.media_observer.layout(user,rl.view(&p.plan),rc.elements(owner(p)),p.vp,p.built_gen)
	return .None
}

detach_media_observer :: proc(p: ^Panel, user: rawptr) -> Error {
	if p == nil || !p.ready {return .Closed}
	if p.busy != 0 {return .Busy}
	if !p.media_attached || p.media_observer.user != user {return .Invalid}
	p.media_observer = {}
	p.media_attached = false
	return .None
}

// save_document snapshots the committed text and its rich store on the owner
// thread, including from a submit notification. Never silently save behind
// a live IME preview. On failure the previous encoding is still owned by dst.
// Call codec.encoded_destroy after the final use, even after the panel closes.
save_document :: proc(p: ^Panel, dst: ^codec.Encoded, allocator := context.allocator) -> Error {
	if p == nil || !p.ready {return .Closed}
	if dst == nil || allocator.procedure == nil {return .Invalid}
	if p.busy != 0 || p.comp.active {return .Busy}
	if p.input_dead {return .Native}
	p.busy += 1
	defer p.busy -= 1
	changed := p.blocks != nil && p.blocks.changes != 0
	e := blocks_to_json(p, dst, allocator) if changed else rc.to_json(&p.cmds, dst, allocator)
	#partial switch e.code {
	case .None: return .None
	case .Out_Of_Memory: return .Allocation
	case .Overflow: return .Overflow
	}
	return .Command
}

// load_document replaces the committed document atomically. It cannot run while
// a native adapter or composition owns references to the current document.
load_document :: proc(p: ^Panel, input: string) -> Error {
	if p == nil || !p.ready {return .Closed}
	if p.busy != 0 || p.adapters != 0 || p.comp.active {return .Busy}
	if p.input_dead {return .Native}
	if !generation_ok(p) || p.blocks != nil && p.blocks.document == max(u64) {return .Overflow}
	p.busy += 1
	defer p.busy -= 1
	if e := rc.load_json(&p.cmds, input); e.code != .None {
		#partial switch e.code {
		case .Out_Of_Memory: return .Allocation
		case .Overflow: return .Overflow
		}
		return .Command
	}
	p.reveal = false
	p.dragging = false
	p.has_pref = false
	p.scroll_y = 0
	blocks_reload(p)
	bump(p, true)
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
bump :: proc(p: ^Panel, replaced := false, preserve := false) {
	if !preserve {p.retained = false}
	if p.media_attached {p.media_observer.invalidated(p.media_observer.user, rc.elements(owner(p)), replaced)}
	visual_damage(p)
	p.layout_gen += 1
	p.built = false
	rl.invalidate(&p.plan)
	blocks_sync(p)
}

// Caller must check generation_ok before causing damage.
@(private)
visual_damage :: proc(p: ^Panel) {
	p.generation += 1
	p.dirty = true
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
	return rc.document_byte_to_utf16(owner(p), max(uint))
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
	if !p.ready || !p.vp_valid || !p.built || p.built_gen != p.layout_gen {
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
	scale := p.vp.metrics.scale
	return rl.Inputs {
		doc_version = rc.revision(o),
		font_key = p.style.font_key,
		content_key = p.layout_gen,
		viewport = area,
		scroll_y = p.scroll_y,
		pixel_scale = f32(scale) if scale > 0 && scale <= f64(max(f32)) else 0,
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
	o := owner(p)
	view := rl.view(&p.plan)
	bytes := rc.document_utf16_range_to_bytes(o, units)
	lo, hi := bytes.from, bytes.to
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
			sub := rc.document_bytes_range_to_utf16(o, {sub_lo, sub_hi})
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
	return ui.area_contains(p.text_clip, x, y)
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
		return rc.document_byte_to_utf16(owner(p), bytes), true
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
			if p.source_mode && m.id > 0 && m.id <= u64(len(p.preview_slots)) {
				return p.preview_slots[m.id-1].at,true
			}
			for el in rc.elements(owner(p)) {
				if el.id == m.id {
					return el.pos, true
				}
			}
		}
	}
	return 0, false
}
