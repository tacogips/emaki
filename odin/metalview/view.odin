#+build darwin
package metalview

// Native multiline editor view: presents one borrowed editor.Engine in a rectangle of
// a Metal target. See design.md. macOS only.
//
// Ownership
//   borrowed (must outlive the view): engine, ui.Window (a dedicated, open scene),
//     gm.Renderer, the allocator.
//   owned: editor_scene.Adapter, text.Painter, the copied font family and its font, the row cache
//     (heap Row_Entry records so each text.Line keeps a stable address), draw and
//     quad storage.
//   thread: every call is serialized on the host thread. The host owns the native
//     window, event translation, IME, timers, drawables and command submission.
//
// One source of row geometry: for every candidate row the selection endpoints, the
// caret, pointer hits and the ink all come from the same retained text.Line and the
// same source-to-display map (Row_Entry). A shaper callback rejects any row that is not
// in the table it was bound to, or whose source bytes differ from that entry.

import "base:runtime"
import "core:math"
import "core:strings"
import "../decor"
import "../document"
import "../editor"
import "../editor_scene"
import "../heightmap"
import "../vim"
import gm "../../vendor/gekko/gpu"
import text "../../vendor/gekko/text"
import ui "../../vendor/gekko/ui"
import NS "core:sys/darwin/Foundation"

GUTTER_WIDTH :: f32(40)
GUTTER_INSET :: f32(5)
MAX_SCALE :: 64.0 // text.rasterize limit per axis

// Borrowed for the duration of encode only. The callback must not retain or
// end the encoder, mutate the view, or reenter its host.
Pass_Hook :: proc(user: rawptr, enc: ^gm.Encoder, target: ^gm.Target, logical: [2]f64, pixels: [2]int) -> bool

Error :: enum u8 {
	None,
	Bad_Input, // nonfinite or invalid argument or geometry
	Not_Ready, // view, renderer or painter not initialized
	Not_Prepared, // no committed frame to encode or query
	Suspended, // zero-size target or nothing to paint; retry on resize
	Over_Budget, // candidate rows or retained bytes exceed Limits
	Line_Too_Large, // one line's bitmap or text exceeds device or library limits
	Allocation,
	Text, // text package failure; see View.last_text
	Scene, // ui frame failure; see View.last_scene
	Callback, // a shaper callback failed during the build
	Stale_Geometry, // committed geometry is not current and could not be refreshed
	Stale_Target, // target extents or scale differ from the prepared frame
	Target_Mismatch, // wrong device, format, usage or attachment
	Too_Many_Pending, // too many unfinished submissions
	Encode, // projection or GPU encoding failed; discard the command buffer
	Engine, // engine refused with an error; see View.last_engine
	Painter, // painter_init failed; see view_detail
	Syntax, // highlighter failure or malformed token; see View.syntax.last_error
}

Limits :: struct {
	max_rows:         int, // candidate rows per frame
	max_source_bytes: int, // owned source copies (rows whose display text differs)
	max_display_bytes: int, // shaped text plus source-to-display tables
	max_stop_bytes:   int, // caret-stop tables
	max_sprite_bytes: int, // uploaded text sprites (width * height * 4)
	max_label_bytes:  int, // gutter labels: text, stops and sprites
	max_pending:      int, // encoded but unfinished submissions
}

limits_default :: proc() -> Limits {
	return Limits {
		max_rows = 512,
		max_source_bytes = 4 << 20,
		max_display_bytes = 16 << 20,
		max_stop_bytes = 16 << 20,
		max_sprite_bytes = 128 << 20,
		max_label_bytes = 8 << 20,
		max_pending = 3,
	}
}

Style :: struct {
	editor:      editor_scene.Style, // surface, selection, caret, caret width, LF marker
	clear:       gm.Clear_Color, // clears the ENTIRE target in the first pass
	text:        [4]f32, // straight RGBA ink
	gutter_fill: ui.Color,
	gutter_text: [4]f32,
}

style_default :: proc() -> Style {
	return Style {
		editor = editor_scene.style_default(),
		clear = gm.Clear_Color{1, 1, 1, 1},
		text = {0, 0, 0, 1},
		gutter_fill = ui.Color{0.92, 0.92, 0.92, 1},
		gutter_text = {0.4, 0.4, 0.4, 1},
	}
}

style_valid :: proc(s: Style) -> bool {
	ok_color :: proc(c: [4]f32) -> bool {
		for x in c {
			if !(x >= 0 && x <= 1) {
				return false
			}
		}
		return true
	}
	c := s.clear
	for x in ([4]f64{c.red, c.green, c.blue, c.alpha}) {
		if !(x >= 0 && x <= 1) {
			return false
		}
	}
	e := s.editor
	return(
		ok_color(s.text) &&
		ok_color(s.gutter_text) &&
		ok_color(s.gutter_fill) &&
		ok_color(e.surface) &&
		ok_color(e.selection) &&
		ok_color(e.caret) &&
		fin(e.caret_width) &&
		e.caret_width >= 0 &&
		fin(e.lf_marker_width) &&
		e.lf_marker_width >= 0 \
	)
}

// Geometry for one frame, in target points. `logical` is the full target size and
// `pixels` its actual texture extent (scale is derived per axis from the two).
// `viewport` clips painting; `bounds` is the editor rectangle (gutter included).
Prepare_Params :: struct {
	logical:  [2]f64,
	pixels:   [2]int,
	viewport: ui.Rect,
	bounds:   ui.Rect,
}

Input_Result :: struct {
	handled:           bool, // the editor consumed the input
	selection_changed: bool,
	revision_changed:  bool, // text edit, load, undo or redo changed the document
}

Frame_Token :: struct {
	serial: u64,
	damage: u64,
}

Stats :: struct {
	shaped:         int, // rows shaped
	label_shaped:   int,
	uploaded:       int, // text sprites uploaded
	label_uploaded: int,
	styled:         int, // body sprites rasterized with color runs
	reused:         int, // rows served by the cache
	evicted:        int, // rows destroyed after a commit
	commits:        int,
	rollbacks:      int,
}

// Fault injection for tests: the Nth measure callback of a build fails.
Test_Hooks :: struct {
	fail_measure_at: int,
}

Shaper_Ctx :: struct {
	table:    []^Row_Entry,
	first:    uint,
	eng:      ^editor.Engine, // live engine
	active:   bool,
	err:      Error, // first latched failure
	text_err: text.Error,
	calls:    int,
	fail_at:  int,
}

Frame_Stamp :: struct {
	valid:       bool,
	params:      Prepare_Params,
	revision:    u64,
	hm_revision: u64,
	scroll:      f32,
	font_gen:    u64,
	style_gen:   u64,
	line_numbers: bool,
	syntax_gen:  u64, // language binding generation
	store_uid:   u64, // decoration store identity and revision (store-only changes)
	store_rev:   u64,
	comp_on:     bool, // marked-input presence and range (changes without a revision change)
	comp:        document.Range,
	shape:       vim.Cursor_Shape, // Vim caret shape; changes without a revision change
	vim_on:      bool,
}

View :: struct {
	pass_hook: Pass_Hook,
	pass_hook_user: rawptr,
	in_pass_hook: bool,
	allocator:   runtime.Allocator,
	eng:         ^editor.Engine,
	scene:       ^ui.Window,
	renderer:    ^gm.Renderer,
	id:          ui.ID,
	style:       Style,
	limits:      Limits,
	adapter:     editor_scene.Adapter,
	painter:     text.Painter,
	painter_up:  bool,
	family:      string, // owned copy; "" selects the system UI font
	font:        text.Font, // family and size resolved once; every line is shaped with it
	size:        f64,
	font_gen:    u64,
	style_gen:   u64,
	// committed frame
	rows:        [dynamic]^Row_Entry, // dense, indexed by row - win.first
	win:         Window,
	ctx:         Shaper_Ctx, // bound to `rows`
	stamp:       Frame_Stamp,
	usage:       Usage, // retained by `rows`
	scale:       [2]f64,
	logical:     [2]f64,
	pixels:      [2]int,
	root:        ui.Rect,
	content:     ui.Rect, // C
	gutter:      ui.Rect,
	committed:   bool,
	suspended:   bool,
	draws:       [dynamic]text.Draw,
	quads:       [dynamic]gm.Quad,
	merged:      [dynamic]gm.Quad, // scene quads spliced with the decoration overlay (encode)
	ov:          Overlay, // committed decoration quads (clipped, in target points)
	ov_next:     Overlay, // staged overlay, swapped at commit
	markers:     [dynamic]^Marker_Label, // committed gutter marker labels (sorted by row)
	stage_markers: [dynamic]^Marker_Label, // staged table (reused and fresh)
	fresh_markers: [dynamic]^Marker_Label, // created this attempt (destroyed on rollback)
	marker_bytes: int, // retained marker label bytes
	stage_marker_bytes: int,
	caret_quad:  gm.Rect, // the shaped Vim caret of the last encoded frame
	caret_set:   bool, // whether that frame carried a shaped caret (Vim on, caret visible)
	syntax:      Syntax, // plaintext until syntax_bind selects a language
	// staging
	stage_rows:  [dynamic]^Row_Entry,
	fresh:       [dynamic]^Row_Entry, // created this attempt (destroyed on rollback)
	restaged:    [dynamic]^Row_Entry, // reused rows with a pending sprite swap
	stage_extra: Usage,
	build_ctx:   Shaper_Ctx,
	serial:      u64, // prepare attempts, stamps rows
	// presentation
	want:        Prepare_Params,
	want_set:    bool,
	present_dirty: bool,
	damage_gen:  u64,
	frame_serial: u64,
	outstanding: int,
	drag_rev:    u64,
	// diagnostics
	last_text:   text.Error,
	last_scene:  ui.Frame_Error,
	last_engine: editor.Error,
	last_encode: string, // static literal from gm.encode_quads
	detail_buf:  [256]u8,
	detail_len:  int,
	stats:       Stats,
	hooks:       Test_Hooks,
	ready:       bool,
}

@(private)
fin :: proc(x: f32) -> bool {
	return !math.is_nan(x) && !math.is_inf(x)
}

@(private)
fin64 :: proc(x: f64) -> bool {
	return !math.is_nan(x) && !math.is_inf(x)
}

// Native text of a failed painter_init (empty otherwise). Borrowed from `v`.
view_detail :: proc(v: ^View) -> string {
	if v == nil || v.detail_len <= 0 || v.detail_len > len(v.detail_buf) {
		return ""
	}
	return string(v.detail_buf[:v.detail_len])
}

// Validates family (strict UTF-8, bounded) and size for the text package.
@(private)
font_valid :: proc(family: string, size: f64) -> Error {
	if len(family) > text.MAX_FAMILY_BYTES || !text.utf8_strict_valid(family) {
		return .Bad_Input
	}
	if !fin64(size) || !(size > 0) || size > text.MAX_FONT_SIZE {
		return .Bad_Input
	}
	return .None
}

// Binds a caller-allocated, zero `v` to its borrowed owners. `family` is copied;
// the size comes from the engine. On any error `v` is left zero, nothing is retained
// and the borrowed owners are untouched (a painter failure keeps its native text for
// view_detail).
init :: proc(
	v: ^View,
	eng: ^editor.Engine,
	scene: ^ui.Window,
	id: ui.ID,
	renderer: ^gm.Renderer,
	style: Style,
	family: string = "",
	limits: Limits = {},
	allocator := context.allocator,
) -> (
	err: Error,
) {
	if v == nil {
		return .Bad_Input
	}
	v^ = {}
	if eng == nil || !eng.ready || scene == nil || !scene.initialized || id == ui.NO_ID {
		return .Bad_Input
	}
	if !gm.ready(renderer) {
		return .Not_Ready
	}
	if !style_valid(style) {
		return .Bad_Input
	}
	lim := limits
	if lim == {} {
		lim = limits_default()
	}
	if lim.max_rows <= 0 || lim.max_pending <= 0 || lim.max_source_bytes < 0 || lim.max_display_bytes < 0 ||
	   lim.max_stop_bytes < 0 || lim.max_sprite_bytes < 0 || lim.max_label_bytes < 0 {
		return .Bad_Input
	}
	size := f64(editor.engine_font_size(eng))
	if verr := font_valid(family, size); verr != .None {
		return verr
	}
	NS.scoped_autoreleasepool()

	copied: string
	if len(family) > 0 {
		c, cerr := strings.clone(family, allocator)
		if cerr != nil {
			return .Allocation
		}
		copied = c
	}
	painter: text.Painter
	painter_up := false
	detail: [256]u8
	detail_len := 0
	defer if err != .None {
		if painter_up {
			text.painter_destroy(&painter)
		}
		if len(copied) > 0 {
			delete(copied, allocator)
		}
		keep := detail
		keep_len := detail_len
		v^ = {}
		v.detail_buf = keep
		v.detail_len = keep_len
	}
	if perr := text.painter_init(&painter, renderer, allocator); perr != .None {
		d := text.painter_detail(&painter)
		n := min(len(d), len(detail))
		copy(detail[:n], d[:n])
		detail_len = n
		return .Painter
	}
	painter_up = true
	// Last fallible step: on error the font is already empty.
	font: text.Font
	if ferr := text.font_init(&font, family, size, allocator); ferr != .None {
		return map_text_error(v, ferr)
	}

	v.allocator = allocator
	v.eng = eng
	v.scene = scene
	v.renderer = renderer
	v.id = id
	v.style = style
	v.limits = lim
	editor_scene.adapter_init(&v.adapter, id, style.editor)
	v.painter = painter
	v.painter_up = true
	v.family = copied
	v.size = size
	v.font = font
	v.rows = make([dynamic]^Row_Entry, 0, 0, allocator)
	v.stage_rows = make([dynamic]^Row_Entry, 0, 0, allocator)
	v.fresh = make([dynamic]^Row_Entry, 0, 0, allocator)
	v.restaged = make([dynamic]^Row_Entry, 0, 0, allocator)
	v.draws = make([dynamic]text.Draw, 0, 0, allocator)
	v.quads = make([dynamic]gm.Quad, 0, 0, allocator)
	v.syntax.scratch = make([dynamic]text.Color_Run, 0, 0, allocator)
	v.syntax.hit_ords = make([dynamic]uint, 0, 0, allocator)
	v.syntax.fmt_hits = make([dynamic]decor.Format_Hit, 0, 0, allocator)
	v.syntax.marks = make([dynamic]Win_Mark, 0, 0, allocator)
	v.syntax.formats = make([dynamic]Win_Format, 0, 0, allocator)
	v.syntax.row_marks = make([dynamic]Win_Mark, 0, 0, allocator)
	v.syntax.marker_blob = make([dynamic]u8, 0, 0, allocator)
	v.syntax.row_start = make([dynamic]int, 0, 0, allocator)
	v.syntax.row_idx = make([dynamic]int, 0, 0, allocator)
	v.merged = make([dynamic]gm.Quad, 0, 0, allocator)
	overlay_init(&v.ov, allocator)
	overlay_init(&v.ov_next, allocator)
	v.markers = make([dynamic]^Marker_Label, 0, 0, allocator)
	v.stage_markers = make([dynamic]^Marker_Label, 0, 0, allocator)
	v.fresh_markers = make([dynamic]^Marker_Label, 0, 0, allocator)
	v.syntax.bounds = make([dynamic]int, 0, 0, allocator)
	v.present_dirty = true
	v.ready = true
	painter_up = false // ownership moved into `v`
	return .None
}

// Releases the view's resources only. Cancels active capture while the scene and
// engine are live, drains the renderer's queue (so no unfinished submission still
// references a sprite or the pipeline), then destroys cached lines, sprites, arrays,
// the painter and the copied family. The host closes the scene and destroys the
// engine and renderer afterwards. Safe on a zero or destroyed view.
destroy :: proc(v: ^View) {
	if v != nil && v.in_pass_hook {return}
	if v == nil || !v.ready {
		if v != nil {
			v^ = {}
		}
		return
	}
	NS.scoped_autoreleasepool()
	cancel_capture(v)
	// A failed fence cannot establish that the retained rows are safe to free.
	if v.outstanding != 0 && !gm.drain(v.renderer) {return}
	v.outstanding = 0
	clear(&v.draws) // drop sprite borrows before the rows go
	rollback_stage(v)
	for e in v.rows {
		entry_destroy(e)
	}
	delete(v.rows)
	delete(v.stage_rows)
	delete(v.fresh)
	delete(v.restaged)
	delete(v.draws)
	delete(v.quads)
	delete(v.merged)
	overlay_destroy(&v.ov)
	overlay_destroy(&v.ov_next)
	for m in v.markers {
		marker_destroy(m)
	}
	delete(v.markers)
	delete(v.stage_markers)
	delete(v.fresh_markers)
	syntax_destroy(v)
	if v.painter_up {
		text.painter_destroy(&v.painter)
	}
	text.font_destroy(&v.font)
	if len(v.family) > 0 {
		delete(v.family, v.allocator)
	}
	v^ = {}
}

set_pass_hook :: proc(v: ^View, hook: Pass_Hook, user: rawptr) -> Error {
	if v == nil || !v.ready {return .Not_Ready}
	if v.in_pass_hook || hook == nil || v.pass_hook != nil {return .Bad_Input}
	v.pass_hook = hook
	v.pass_hook_user = user
	return .None
}

clear_pass_hook :: proc(v: ^View) -> Error {
	if v == nil || !v.ready {return .Not_Ready}
	if v.in_pass_hook || v.pass_hook == nil {return .Bad_Input}
	v.pass_hook = nil
	v.pass_hook_user = nil
	return .None
}

// Marks presentation stale (host exposure, a new drawable, a failed or lost frame).
invalidate :: proc(v: ^View) {
	if v == nil {
		return
	}
	v.present_dirty = true
	v.damage_gen += 1
}

// Validates and copies family and size, then swaps. `line_height` > 0 also sets the
// heightmap default line height (caller-owned per-row heights and blocks are kept) and
// reclamps the scroll; pass 0 to keep the spacing. Nothing changes on error. Cached
// rows keyed by the old font miss on the next prepare even if the engine revision is
// unchanged, and committed input geometry becomes stale until then. A font Core Text
// cannot make is reported here, as map_text_error maps it, not at the next prepare.
set_font :: proc(v: ^View, family: string, size: f64, line_height: f32 = 0) -> Error {
	if !usable(v) {
		return .Not_Ready
	}
	if ferr := font_valid(family, size); ferr != .None {
		return ferr
	}
	if line_height != 0 && !(fin(line_height) && line_height > 0) {
		return .Bad_Input
	}
	copied: string
	if len(family) > 0 {
		c, cerr := strings.clone(family, v.allocator)
		if cerr != nil {
			return .Allocation
		}
		copied = c
	}
	changed := copied != v.family || size != v.size
	if changed {
		// The new font first: a failure leaves the old one drawing.
		font: text.Font
		if ferr := text.font_init(&font, copied, size, v.allocator); ferr != .None {
			if len(copied) > 0 {
				delete(copied, v.allocator)
			}
			return map_text_error(v, ferr)
		}
		text.font_destroy(&v.font)
		v.font = font
		if len(v.family) > 0 {
			delete(v.family, v.allocator)
		}
		v.family = copied
		v.size = size
		v.font_gen += 1
	} else if len(copied) > 0 {
		delete(copied, v.allocator)
	}
	hm := editor.engine_heightmap_mut(v.eng)
	if line_height > 0 && heightmap.line_height(hm) != line_height {
		heightmap.set_line_height(hm, line_height)
		changed = true
	}
	// Even with an unchanged revision the scroll bound and placement may differ.
	editor.engine_scroll_to(v.eng, v.eng.scroll_top)
	if changed {
		invalidate(v)
	}
	return .None
}

// Replaces colors and marker widths. Cached sprites re-key on the next prepare.
set_style :: proc(v: ^View, style: Style) -> Error {
	if v == nil || !v.ready {
		return .Not_Ready
	}
	if !style_valid(style) {
		return .Bad_Input
	}
	v.style = style
	v.adapter.style = style.editor
	v.style_gen += 1
	invalidate(v)
	return .None
}

view_font_size :: proc(v: ^View) -> f64 {
	if v == nil {
		return 0
	}
	return v.size
}

view_family :: proc(v: ^View) -> string {
	if v == nil {
		return ""
	}
	return v.family
}

// The committed table's retained line for a document row, if resident. For
// inspection by hosts and tests; borrowed until the next prepare.
row_line :: proc(v: ^View, row: uint) -> ^text.Line {
	if e := row_entry(v, row); e != nil {
		return &e.line
	}
	return nil
}

// The committed resolved color runs of a resident row (display bytes, straight RGBA; empty
// for an uncolored row or a row that is not resident). For inspection by hosts and the
// replay runner; borrowed until the next prepare.
row_runs :: proc(v: ^View, row: uint) -> []text.Color_Run {
	if e := row_entry(v, row); e != nil {
		return e.raster.runs
	}
	return nil
}

@(private)
row_entry :: proc(v: ^View, row: uint) -> ^Row_Entry {
	if v == nil || !v.ready || !v.committed {
		return nil
	}
	slot, ok := window_lookup(v.win, row)
	if !ok || slot >= uint(len(v.rows)) {
		return nil
	}
	return v.rows[slot]
}

// The committed window of resident rows.
resident_rows :: proc(v: ^View) -> Window {
	if v == nil || !v.ready || !v.committed {
		return {}
	}
	return v.win
}

committed_content :: proc(v: ^View) -> ui.Rect {
	if v == nil || !v.ready || !v.committed {
		return {}
	}
	return v.content
}
