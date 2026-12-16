#+build darwin
package terminal_view

import "base:runtime"
import "core:math"
import "core:strings"
import "../../document"
import "../../hop"
import gm "../../../vendor/gekko/gpu"
import text "../../../vendor/gekko/text"
import window "../../../vendor/gekko/window"
import term ".."

// Stats are deterministic counters used by tests (rows shaped on long scrollback,
// retirement accounting). They never influence behavior.
Stats :: struct {
	rows_shaped:      u64,
	rows_rasterized:  u64,
	row_raster_styled: u64,
	row_raster_emphasized: u64,
	row_upload_attempts: u64,
	row_raster_failures: u64,
	row_upload_failures: u64,
	sprites_made:     u64,
	sprites_retired:  u64,
	frames_encoded:   u64,
	frames_rejected:  u64,
	labels_made:      u64,
	zero_size_frames: u64,
	retire_refused:   u64,
}

// A pinned image waiting for a settled GPU before it is destroyed.
Retired :: struct {
	sprite: text.Sprite,
	label:  bool,
}

Strip_Coverage :: struct {
	scroll_x: f64,
	content: Content,
	size: [2]f64,
	pixels: [2]int,
}

Strip :: struct {
	sprite: text.Sprite,
	empty_upload: bool,
	pen_x: f64, // snapped common pen plus integral strip shift, in points
	from, to: int,
	clip: gm.Rect,
}

Row_Entry :: struct {
	row:       uint,
	prompt:    bool, // ink depends on the role even when bytes and spans stay equal
	from:      uint, // absolute offset of the row start
	src:       string, // owned display source (override-aware)
	sig:       u64, // style signature of the row
	epoch:     u64, // session clear epoch the entry was built in
	scale:     [2]f64, // scale the sprites were rasterized for
	layout:    Row_Layout,
	line:      text.Line,
	line_ok:   bool,
	pieces:    [dynamic]Piece,
	sprite:    text.Sprite,
	empty_upload: bool,
	strips:    []Strip,
	coverage:  Strip_Coverage,
	slice_scale: [2]f64, // remember a whole bitmap rejection through retries
	sprite_ok: bool,
	invalid:   bool, // retained only until its image can be pinned; never a hit
	has_blink: bool,
	mark_from: int, // display range of the IME mark, [-1,-1] when none
	mark_to:   int,
}

Label :: struct {
	sprite: text.Sprite,
	ok:     bool,
	w, h:   f64, // logical size of the badge
	asc:    f64,
	pad:    f64,
	scale:  [2]f64, // scale the image was rasterized for
}

Up :: enum u8 {
	Hop,
	Painter,
	Cache,
}

Hop_Outcome :: enum u8 {
	Refused, // the core did not grant the Hop owner
	Empty, // no target, nothing to do
	Started, // labels are showing
	Narrowed,
	Jumped,
	Cancelled,
	Error,
}

// Screen conversion supplied by the host (identity in tests). Points are logical.
Screen_Fn :: proc(user: rawptr, x, y, w, h: f64) -> (rx, ry, rw, rh: f64, ok: bool)

// Only replay builds retain callbacks. No native handle type crosses the view API.
TRACK_IMAGES :: #config(TERMINAL_TRACK_IMAGES, false)
when TRACK_IMAGES {
	Image_Observer :: struct {
		data: rawptr,
		created, retired, released: proc(data, identity: rawptr),
	}
} else {
	Image_Observer :: struct {}
}

View :: struct {
	observer: Image_Observer,
	allocator:    runtime.Allocator,
	s:            ^term.Session, // borrowed on the UI thread
	// Geometry.
	m:            window.Metrics,
	have_metrics: bool,
	scale:        [2]f64,
	row_h:        f64,
	char_w:       f64,
	font_ok:      bool,
	scroll_x:     f64,
	scroll_y:     f64,
	widest:       f64,
	first:        uint, // visible rows [first, end) of the last measurement
	end:          uint,
	// Change tracking (follow rules).
	seen_rev:     u64,
	seen_epoch:   u64,
	seen_rows:    uint,
	seen_prompt:  uint,
	seen_head:    uint,
	seen_ready:   bool,
	follow:       enum {Idle, Anchor, Bottom, Reveal},
	reveal_x:     bool, // reveal the caret column in the next draw
	// Blink.
	blink_on:     bool,
	blink_ns:     i64,
	// Pointer.
	drag:         bool,
	drag_anchor:  uint,
	// Hop.
	hop:          hop.Session,
	hop_active:   bool,
	hop_cells:    Hop_Cells,
	hop_rejected: bool,
	pending_retry: bool,
	deferrals:    int,
	hop_rev:      u64,
	hop_selection: document.Selection,
	hop_rows:     [2]uint,
	hop_scale:    [2]f64,
	hop_scroll:   [2]f64,
	hop_size:     [2]f64,
	hop_pixels:   [2]int,
	// IME projection.
	proj:         Projection,
	owner:        rawptr, // the host behind this view (native callbacks find it through the IME session)
	to_screen:    Screen_Fn,
	from_screen:  Screen_Fn,
	screen_user:  rawptr,
	// Painter and caches.
	renderer:     ^gm.Renderer,
	painter:      text.Painter,
	cache:        map[uint]^Row_Entry,
	labels:       map[string]^Label,
	retired:      [dynamic]Retired,
	retire_cap:   int, // hard cap of the retire list; 0 selects 2*MAX_RETIRED (tests lower it)
	quads:        [dynamic]gm.Quad,
	draws:        [dynamic]text.Draw,
	stats:        Stats,
	failure: Frame_Failure, // first cause for the current frame
	up:           bit_set[Up;u8],
	ready:        bool,
}

MAX_RETIRED :: 4096
MAX_LABELS :: 256
LABEL_CAP :: MAX_LABELS + 64
EVICT_MARGIN :: 8

// view_init binds the view to a session in place. The session and allocator must
// outlive the view. Never copy a live View.
view_init :: proc(v: ^View, s: ^term.Session, allocator := context.allocator) -> bool {
	ensure(!v.ready, "view already initialized")
	v^ = {}
	v.allocator = allocator
	v.s = s
	v.blink_on = true
	ok := false
	defer if !ok {
		view_destroy_partial(v)
	}
	if hop.session_init(&v.hop, hop.DEFAULT_KEYS, allocator) != .None {
		return false
	}
	v.up += {.Hop}
	// Register cleanup before the first allocation. Unacquired members are nil.
	v.up += {.Cache}
	err: runtime.Allocator_Error
	v.cache, err = make(map[uint]^Row_Entry, 64, allocator)
	if err != nil {return false}
	v.labels, err = make(map[string]^Label, 16, allocator)
	if err != nil {return false}
	v.retired, err = make([dynamic]Retired, 0, 16, allocator)
	if err != nil {return false}
	v.quads, err = make([dynamic]gm.Quad, 0, 256, allocator)
	if err != nil {return false}
	v.draws, err = make([dynamic]text.Draw, 0, 128, allocator)
	if err != nil {return false}
	v.ready = true
	ok = true
	return true
}

@(private)
view_destroy_partial :: proc(v: ^View) {
	if .Hop in v.up {
		hop.session_destroy(&v.hop)
	}
	if .Cache in v.up {
		delete(v.cache)
		delete(v.labels)
		delete(v.retired)
		delete(v.quads)
		delete(v.draws)
	}
	v^ = {}
}

// view_destroy releases everything and reports whether it did. The caller must have
// drained the GPU (every frame terminal) and detached the IME. While the IME session is
// still bound (a text callback is running) nothing is released and the view stays valid
// for a later retry; it is never zeroed under AppKit.
view_destroy :: proc(v: ^View) -> bool {
	v.pending_retry = false
	if !v.ready {
		return true
	}
	if !view_proj_destroy(v) {
		return false
	}
	view_release_all(v)
	if .Painter in v.up {
		text.painter_destroy(&v.painter)
	}
	v.up -= {.Painter}
	view_destroy_partial(v)
	return true
}

// view_attach_renderer creates the sprite painter. The renderer must outlive it.
view_attach_renderer :: proc(v: ^View, r: ^gm.Renderer) -> bool {
	if .Painter in v.up {
		return false
	}
	if text.painter_init(&v.painter, r, v.allocator) != .None {
		text.painter_destroy(&v.painter)
		return false
	}
	v.renderer = r
	v.up += {.Painter}
	return view_measure(v)
}

// ---------------------------------------------------------------------------
// Font metrics

view_measure :: proc(v: ^View) -> bool {
	ln: text.Line
	if err := text.line_init(&ln, "M", FONT_FAMILY, FONT_SIZE, v.allocator); err != .None {
		v.font_ok = false
		return false
	}
	defer text.line_destroy(&ln)
	m := text.line_metrics(&ln)
	if !(m.height > 0) || !(m.advance > 0) {
		v.font_ok = false
		return false
	}
	v.row_h = math.ceil(m.height) + ROW_GAP
	v.char_w = m.advance
	v.font_ok = true
	return true
}

// ---------------------------------------------------------------------------
// Resize, scroll and follow rules

view_content :: proc(v: ^View) -> (c: Content, ok: bool) {
	if !v.have_metrics {
		return {}, false
	}
	return content_rect(v.m.width, v.m.height)
}

view_rows :: proc(v: ^View) -> uint {
	return document.document_line_count(term.session_document(v.s))
}

// A new size, scale or revision of metrics. Rejects nonfinite or oversized geometry
// and reclamps both offsets.
view_resize :: proc(v: ^View, m: window.Metrics) -> bool {
	if !finite(m.width) || !finite(m.height) || !finite(m.scale) || !(m.scale > 0) || m.width > MAX_COORD || m.height > MAX_COORD {
		return false
	}
	if m.width < 0 || m.height < 0 {
		return false
	}
	if (m.pixel_w != 0 || m.pixel_h != 0) && !pixels_ok(m.pixel_w, m.pixel_h) {
		return false
	}
	// Capture intent against the last displayed extent. Repeated zero-size
	// notifications must not overwrite the deferred action.
	if old, ok := view_content(v); ok && v.font_ok && v.seen_ready && v.follow == .Idle {
		v.follow = .Bottom if at_bottom(v.scroll_y, v.seen_rows, v.row_h, old.h) else .Anchor
	}
	old_scale := v.scale
	v.m = m
	v.have_metrics = true
	if sc, ok := text.scale_for_target(m.width, m.height, m.pixel_w, m.pixel_h); ok {
		v.scale = sc
	} else {
		v.scale = {m.scale, m.scale}
	}
	if old_scale != v.scale {
		view_retire_sprites(v, 0) // images rasterized for the old scale
	}
	view_sync(v)
	return true
}

view_clamp :: proc(v: ^View) {
	c, ok := view_content(v)
	if !ok || !v.font_ok {
		return
	}
	v.scroll_y = clamp_scroll_y(v.scroll_y, view_rows(v), v.row_h, c.h)
	v.scroll_x = clamp_scroll_x(v.scroll_x, v.widest, c.w)
	v.first, v.end = visible_range(v.scroll_y, c.h, v.row_h, view_rows(v))
}

// view_scroll applies one wheel event exactly once.
view_scroll :: proc(v: ^View, e: window.Scroll) -> bool {
	if !v.font_ok {
		return false
	}
	c, ok := view_content(v)
	if !ok {
		return false
	}
	dx, dy, dok := wheel_delta(e.dx, e.dy, e.precise, v.row_h)
	if !dok {
		return false
	}
	ny := clamp_scroll_y(v.scroll_y + dy, view_rows(v), v.row_h, c.h)
	nx := clamp_scroll_x(v.scroll_x + dx, v.widest, c.w)
	changed := ny != v.scroll_y || nx != v.scroll_x
	v.scroll_y, v.scroll_x = ny, nx
	view_clamp(v)
	if changed && v.hop_active {
		view_hop_check(v) // a changed viewport invalidates the labels
	}
	return changed
}

// view_sync applies the follow rules after any core mutation, before measuring or
// drawing: reset on a clear epoch, follow appended output only from the bottom,
// preserve a scrolled reader's anchor, and reveal explicit edits and jumps.
view_sync :: proc(v: ^View) {
	s := v.s
	rev, epoch, rows := term.session_revision(s), term.session_epoch(s), view_rows(v)
	prompt := term.session_prompt_start(s)
	head := term.session_selection(s).head
	c, cok := view_content(v)
	changed := !v.seen_ready || rev != v.seen_rev || head != v.seen_head || epoch != v.seen_epoch
	if !changed && v.follow == .Idle {
		return
	}
	if !v.seen_ready {
		v.follow = .Bottom
	} else if epoch != v.seen_epoch {
		// The old transcript no longer exists, even if there is no drawable.
		view_release_rows(v)
		v.scroll_x, v.scroll_y, v.widest = 0, 0, 0
		v.follow = .Bottom
	} else if changed {
		if prompt == v.seen_prompt {
			v.follow = .Reveal
		} else if v.follow == .Idle && cok && v.font_ok {
			v.follow = .Bottom if at_bottom(v.scroll_y, v.seen_rows, v.row_h, c.h) else .Anchor
		}
	}
	v.seen_ready = true
	v.seen_rev, v.seen_epoch, v.seen_rows, v.seen_prompt, v.seen_head = rev, epoch, rows, prompt, head
	if !cok || !v.font_ok {
		v.first, v.end = 0, 0
		if v.hop_active {
			view_hop_cancel(v)
		}
		return
	}
	switch v.follow {
	case .Idle, .Anchor:
	case .Bottom:
		v.scroll_y = max_scroll_y(rows, v.row_h, c.h)
	case .Reveal:
		row := document.document_line_at_offset(term.session_document(s), head)
		v.scroll_y = reveal_row_y(v.scroll_y, row, rows, v.row_h, c.h)
		v.reveal_x = true
	}
	v.follow = .Idle
	view_clamp(v)
	if v.hop_active {
		view_hop_check(v)
	}
}

// view_tick advances the blink phase. Returns true when a redraw is needed.
view_tick :: proc(v: ^View, now_ns: i64) -> bool {
	if v.blink_ns == 0 {
		v.blink_ns = now_ns
		return false
	}
	if now_ns - v.blink_ns < 530_000_000 {
		return false
	}
	v.blink_ns = now_ns
	v.blink_on = !v.blink_on
	return view_has_blink(v)
}

view_has_blink :: proc(v: ^View) -> bool {
	for _, e in v.cache {
		if !e.invalid && e.has_blink && e.row >= v.first && e.row < v.end {
			return true
		}
	}
	return false
}

// ---------------------------------------------------------------------------
// Row sources

// The text of one row as displayed: the document row, with the live IME text replacing
// the tail while composing. `owned` tells the caller to free `src`.
view_row_source :: proc(v: ^View, row: uint) -> (src: string, from: uint, owned: bool) {
	doc := term.session_document(v.s)
	r := document.document_line_range(doc, row)
	full := document.document_text(doc)
	src = full[int(r.from):int(r.to)]
	from = r.from
	if v.proj.composing && view_proj_valid(v) && r.to >= term.session_prompt_start(v.s) && r.from <= term.session_prompt_start(v.s) {
		p := int(term.session_prompt_start(v.s) - r.from)
		joined, err := strings.concatenate({src[:p], string(v.proj.live[:])}, v.allocator)
		if err == nil {
			return joined, from, true
		}
	}
	return src, from, false
}

// view_row_source_checked is the row source used by the row cache. Unlike
// view_row_source it rejects `row >= view_rows(v)` (no clamping to the last line) and
// never substitutes document bytes when the IME concatenation fails.
@(private)
view_row_source_checked :: proc(v: ^View, row: uint) -> (src: string, from: uint, owned: bool, ok: bool) {
	if row >= view_rows(v) {
		return
	}
	doc := term.session_document(v.s)
	r := document.document_line_range(doc, row)
	full := document.document_text(doc)
	if r.from > r.to || r.to > uint(len(full)) {
		return
	}
	src = full[int(r.from):int(r.to)]
	from = r.from
	p := term.session_prompt_start(v.s)
	if v.proj.composing && view_proj_valid(v) && r.to >= p && r.from <= p {
		cut := int(p - r.from)
		joined, err := strings.concatenate({src[:cut], string(v.proj.live[:])}, v.allocator)
		if err != nil {
			reject_frame(v, .Allocation)
			return "", 0, false, false
		}
		return joined, from, true, true
	}
	return src, from, false, true
}

// ---------------------------------------------------------------------------
// Hit testing

// view_hit maps a logical point to an absolute byte offset on a scalar boundary.
view_hit :: proc(v: ^View, x, y: f64) -> (off: uint, ok: bool) {
	c, cok := view_content(v)
	if !cok || !v.font_ok || !finite(x) || !finite(y) {
		return 0, false
	}
	rows := view_rows(v)
	if rows == 0 {
		return 0, false
	}
	fy := math.floor((y - c.y + v.scroll_y) / v.row_h)
	row := uint(clamp(fy, 0, f64(rows - 1)))
	e := view_row_entry(v, row)
	if e == nil || !e.line_ok {
		return 0, false
	}
	caret, err := text.hit_test(&e.line, x - c.x + v.scroll_x)
	if err != .None {
		return 0, false
	}
	local := disp_to_src(&e.layout, caret.byte_offset)
	off = e.from + uint(local)
	doc := term.session_document(v.s)
	return document.document_clamp_char_boundary(doc, off), true
}

// ---------------------------------------------------------------------------
// Pointer

Pointer_Result :: struct {
	redraw:  bool,
	handled: bool,
	button:  bool, // the Hop button was pressed
}

button_rect :: proc(width: f64) -> (x, y, w, h: f64) {
	return width - PAD - BUTTON_W, (HEADER_H - BUTTON_H) / 2, BUTTON_W, BUTTON_H
}

button_visible :: proc(width: f64) -> bool {
	return finite(width) && width >= 2 * PAD + BUTTON_W
}

BUTTON_W :: 104.0
BUTTON_H :: 22.0

// view_pointer: click focuses, drag and Shift extend a directed selection. Navigation
// never grants edit authority. Pointer input is ignored while an IME composition owns
// the stream.
view_pointer :: proc(v: ^View, e: window.Pointer) -> (res: Pointer_Result) {
	s := v.s
	if !v.have_metrics || term.session_phase(s) == .Closed {
		return
	}
	switch e.kind {
	case .Enter, .Leave, .Move:
		return
	case .Up:
		if v.drag {
			v.drag = false
			res.handled = true
		}
		return
	case .Down:
		if !finite(e.x) || !finite(e.y) {
			return
		}
		if term.session_owner(s) == .Composing || v.proj.composing || v.proj.pending_cancel {
			res.handled = true
			return
		}
		bx, by, bw, bh := button_rect(v.m.width)
		if button_visible(v.m.width) && e.x >= bx && e.x < bx + bw && e.y >= by && e.y < by + bh {
			res.handled, res.button, res.redraw = true, true, true
			return
		}
		tr := term.session_set_focus(s, true)
		if tr.changed {
			res.redraw = true
		}
		c, cok := view_content(v)
		if !cok || e.x < c.x || e.x >= c.x + c.w || e.y < c.y || e.y >= c.y + c.h {
			return
		}
		off, ok := view_hit(v, e.x, e.y)
		if !ok {
			return
		}
		sel := term.session_selection(s)
		anchor := off
		if .Shift in e.modifiers {
			anchor = sel.anchor
		}
		v.drag, v.drag_anchor = true, anchor
		view_apply_selection(v, anchor, off)
		res.handled, res.redraw = true, true
	case .Drag:
		if !v.drag || term.session_owner(s) == .Composing || v.proj.composing || v.proj.pending_cancel || !finite(e.x) || !finite(e.y) {
			return
		}
		off, ok := view_hit(v, e.x, e.y)
		if !ok {
			return
		}
		view_apply_selection(v, v.drag_anchor, off)
		res.handled, res.redraw = true, true
	}
	return
}

view_apply_selection :: proc(v: ^View, anchor, head: uint) {
	tr := term.session_select(v.s, anchor, head)
	if tr.owner_cancelled && tr.lost == .Hop {
		hop.session_cancel(&v.hop)
		v.hop_active = false
	}
}
