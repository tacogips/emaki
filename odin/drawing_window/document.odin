#+build darwin
package emaki_drawing_window

// The document owner of one window session.
//
// One writer. A Doc keeps the original bytes, the decoded envelope (never mutated), one
// fixed-length zeroed array of live canvases deep-restored in the original order, and the
// canonical baseline bytes of the clean snapshot. Exactly one drawing_input.Controller is
// bound to &live[0] at its final address. All mutations pass through the controller. For
// encoding, a fresh borrowed Doc_View of the envelope has only its canvases slice replaced
// by the live array, so text, spans, blocks, elements, language, every other canvas, all
// titles, IDs and shape order are preserved without rich store normalization.
//
// Dirty means the current persistent bytes differ from the clean canonical snapshot. Tool,
// color, width, selection, history depth and preview are transient and never persisted.

import "base:runtime"
import "core:math"
import "core:slice"
import d "../drawing"
import g "../drawing_input"
import c "../rich_codec"
import rich "../rich"

DEMO_TITLE :: "Demo"

// Application ceilings for the first camera (drawing_view's frozen limits).
MIN_ZOOM :: 1.0 / 1024.0
MAX_ZOOM :: 256.0
MAX_ABS_PAN :: 16777216.0

Load_Error :: enum u8 {
	None,
	Invalid, // the bytes are not a decodable emaki-doc-v1 document
	No_Canvas,
	Unsupported_Camera,
	Restore, // canvas_restore refused a decoded canvas
	Lossy, // a writable session would rewrite content (reopen read-only)
	Clone_Mismatch, // the restored canvases do not re-encode like the original
	Controller,
	Too_Large,
	Allocation,
}

load_error_text :: proc(e: Load_Error) -> string {
	switch e {
	case .None:
		return "ok"
	case .Invalid:
		return "not a valid emaki-doc-v1 document"
	case .No_Canvas:
		return "the document has no canvas"
	case .Unsupported_Camera:
		return "the first canvas has an unsupported camera"
	case .Restore:
		return "the first canvas could not be restored"
	case .Lossy:
		return "saving would change content this editor does not preserve byte for byte; reopen with --read-only"
	case .Clone_Mismatch:
		return "internal error: restored canvases do not re-encode like the original"
	case .Controller:
		return "cannot bind the drawing controller"
	case .Too_Large:
		return "document too large"
	case .Allocation:
		return "out of memory"
	}
	return "unknown"
}

Doc :: struct {
	allocator:  runtime.Allocator,
	has_env:    bool, // false for the in-memory demo
	raw:        []u8, // owned: exact bytes at open or after the last verified replacement
	env:        c.Doc_Envelope,
	live:       []d.Canvas_Doc, // owned, fixed length, never resized or rebound
	live_count: int, // initialized owners, for rollback
	ctrl:       g.Controller,
	ctrl_ready: bool,
	canon:      c.Encoded, // canonical bytes of the clean baseline snapshot
	writable:   bool, // the session may ever write (lossless admission passed)
}

// ---- lossless admission ------------------------------------------------------------------

// Removes the JSON whitespace that lies outside quoted strings, tracking escapes. The caller
// owns the array and deletes it: its capacity is the source length, so a slice of it would not
// release it whole.
strip_json_ws :: proc(s: string, allocator: runtime.Allocator) -> (out: [dynamic]u8, ok: bool) {
	buf, err := make([dynamic]u8, 0, len(s), allocator)
	if err != nil {
		return nil, false
	}
	in_str := false
	esc := false
	for i in 0 ..< len(s) {
		b := s[i]
		if in_str {
			append(&buf, b)
			if esc {
				esc = false
			} else if b == '\\' {
				esc = true
			} else if b == '"' {
				in_str = false
			}
			continue
		}
		switch b {
		case ' ', '\t', '\n', '\r':
			continue
		case '"':
			in_str = true
		}
		append(&buf, b)
	}
	return buf, true
}

// Whether the raw source is exactly the codec's compact encoding of its own decoding, up to
// JSON whitespace outside strings. Conservative: unknown or duplicate fields, omitted
// defaults, reordered keys, alternate escapes and numeric spellings all compare unequal.
source_is_lossless :: proc(raw: []u8, reencoded: []u8, allocator: runtime.Allocator) -> bool {
	stripped, ok := strip_json_ws(string(raw), allocator)
	if !ok {
		return false
	}
	defer delete(stripped)
	return slice.equal(stripped[:], reencoded)
}

// ---- camera and canvas validation ---------------------------------------------------------

camera_supported :: proc "contextless" (cam: d.Canvas_Camera) -> bool {
	fin :: proc "contextless" (v: f32) -> bool {
		return !math.is_nan(v) && !math.is_inf(v)
	}
	return fin(cam.pan_x) && fin(cam.pan_y) && fin(cam.zoom) && f64(cam.zoom) >= MIN_ZOOM && f64(cam.zoom) <= MAX_ZOOM && abs(f64(cam.pan_x)) <= MAX_ABS_PAN && abs(f64(cam.pan_y)) <= MAX_ABS_PAN
}

// ---- construction ------------------------------------------------------------------------

doc_destroy :: proc(doc: ^Doc) {
	if doc.ctrl_ready {
		g.destroy(&doc.ctrl)
		doc.ctrl_ready = false
	}
	for i in 0 ..< doc.live_count {
		d.canvas_destroy(&doc.live[i])
	}
	doc.live_count = 0
	if len(doc.live) > 0 {
		delete(doc.live, doc.allocator)
	}
	doc.live = nil
	c.destroy(&doc.env)
	c.encoded_destroy(&doc.canon)
	if len(doc.raw) > 0 {
		delete(doc.raw, doc.allocator)
	}
	doc.raw = nil
	doc.has_env = false
}

// The demo document: canvas 1 titled Demo, identity camera, one blue line ID 1 from (16,16)
// to (96,16), empty history through canvas_restore, default Pen, Cyan and 2.5 width.
doc_open_demo :: proc(doc: ^Doc, editable: bool, allocator: runtime.Allocator) -> Load_Error {
	doc^ = {}
	doc.allocator = allocator
	live, merr := make([]d.Canvas_Doc, 1, allocator)
	if merr != nil {
		return .Allocation
	}
	doc.live = live
	blue := d.Rgba{0.0, 0.0, 1.0, 1.0}
	shapes := [1]d.Shape{{id = 1, kind = d.Line{{16, 16}, {96, 16}}, stroke = blue, stroke_width = 2.5}}
	if err, _ := d.canvas_restore(&doc.live[0], 1, DEMO_TITLE, d.camera_default(), shapes[:], allocator); err != .None {
		doc_destroy(doc)
		return .Restore
	}
	doc.live_count = 1
	return doc_finish(doc, editable)
}

// Opens a document from bytes whose ownership moves into `doc` on success or failure. A
// writable session requires lossless admission.
doc_open_bytes :: proc(doc: ^Doc, raw: []u8, writable: bool, allocator: runtime.Allocator) -> Load_Error {
	doc^ = {}
	doc.allocator = allocator
	doc.raw = raw
	if len(raw) > c.MAX_INPUT {
		doc_destroy(doc)
		return .Too_Large
	}
	if err := c.decode(&doc.env, string(raw), allocator); err.code != .None {
		doc_destroy(doc)
		if err.code == .Out_Of_Memory {
			return .Allocation
		}
		return .Invalid
	}
	doc.has_env = true
	view := c.view(&doc.env)
	if len(view.canvases) == 0 {
		doc_destroy(doc)
		return .No_Canvas
	}
	// Bind array index zero regardless of ID or media references.
	if !camera_supported(view.canvases[0].camera) {
		doc_destroy(doc)
		return .Unsupported_Camera
	}
	if writable {
		orig: c.Encoded
		defer c.encoded_destroy(&orig)
		if err := c.encode(&orig, view, allocator); err.code != .None {
			doc_destroy(doc)
			return .Lossy
		}
		if !source_is_lossless(raw, json_bytes(&orig), allocator) {
			doc_destroy(doc)
			return .Lossy
		}
	}
	live, merr := make([]d.Canvas_Doc, len(view.canvases), allocator)
	if merr != nil {
		doc_destroy(doc)
		return .Allocation
	}
	doc.live = live
	for i in 0 ..< len(view.canvases) {
		src := &view.canvases[i]
		err, _ := d.canvas_restore(&doc.live[i], src.id, src.title, src.camera, d.shapes(src), allocator)
		if err != .None {
			doc_destroy(doc)
			if err == .Out_Of_Memory {
				return .Allocation
			}
			return .Restore
		}
		doc.live_count = i + 1
	}
	return doc_finish(doc, writable)
}

// Common tail: the clean canonical baseline, the clone check and the controller binding.
doc_finish :: proc(doc: ^Doc, writable: bool) -> Load_Error {
	if err := c.encode(&doc.canon, doc_view(doc), doc.allocator); err.code != .None {
		doc_destroy(doc)
		if err.code == .Limit_Exceeded || err.code == .Overflow {
			return .Too_Large
		}
		return .Invalid
	}
	if doc.has_env && writable {
		orig: c.Encoded
		defer c.encoded_destroy(&orig)
		if err := c.encode(&orig, c.view(&doc.env), doc.allocator); err.code != .None || !slice.equal(json_bytes(&orig), json_bytes(&doc.canon)) {
			doc_destroy(doc)
			return .Clone_Mismatch
		}
	}
	if g.init(&doc.ctrl, &doc.live[0], writable, doc.allocator) != .None {
		doc_destroy(doc)
		return .Controller
	}
	doc.ctrl_ready = true
	doc.writable = writable
	return .None
}

// A fresh borrowed view: every field of the envelope with only the canvases replaced by the
// live array. The demo has an empty rich document.
doc_view :: proc(doc: ^Doc) -> c.Doc_View {
	v: c.Doc_View
	if doc.has_env {
		v = c.view(&doc.env)
	} else {
		v.doc_format = "rich"
	}
	v.canvases = doc.live
	return v
}

// The public read-only borrow of an encoding's bytes (rich_codec.json), as a byte slice.
json_bytes :: proc(e: ^c.Encoded) -> []u8 {
	return transmute([]u8)c.json(e)
}

// The canonical bytes of the current live document (the caller destroys `out`).
doc_encode_current :: proc(doc: ^Doc, out: ^c.Encoded) -> bool {
	return c.encode(out, doc_view(doc), doc.allocator).code == .None
}

// Whether the persistent bytes differ from the clean snapshot. An encoding failure is
// conservatively dirty.
doc_dirty :: proc(doc: ^Doc) -> bool {
	cur: c.Encoded
	defer c.encoded_destroy(&cur)
	if !doc_encode_current(doc, &cur) {
		return true
	}
	return !slice.equal(json_bytes(&cur), json_bytes(&doc.canon))
}

// ---- independent verification of a proposed output -------------------------------------

float_bits_equal :: proc "contextless" (a, b: f32) -> bool {
	return transmute(u32)a == transmute(u32)b
}

rgba_bits_equal :: proc "contextless" (a, b: d.Rgba) -> bool {
	return float_bits_equal(a[0], b[0]) && float_bits_equal(a[1], b[1]) && float_bits_equal(a[2], b[2]) && float_bits_equal(a[3], b[3])
}

pt_bits_equal :: proc "contextless" (a, b: d.Pt) -> bool {
	return float_bits_equal(a.x, b.x) && float_bits_equal(a.y, b.y)
}

kind_bits_equal :: proc(a, b: d.Shape_Kind) -> bool {
	switch x in a {
	case nil:
		return b == nil
	case d.Freehand:
		y, ok := b.(d.Freehand)
		if !ok || len(x.points) != len(y.points) {
			return false
		}
		for i in 0 ..< len(x.points) {
			if !pt_bits_equal(x.points[i], y.points[i]) {
				return false
			}
		}
		return true
	case d.Rect:
		y, ok := b.(d.Rect)
		return ok && pt_bits_equal(x.a, y.a) && pt_bits_equal(x.b, y.b)
	case d.Ellipse:
		y, ok := b.(d.Ellipse)
		return ok && pt_bits_equal(x.a, y.a) && pt_bits_equal(x.b, y.b)
	case d.Line:
		y, ok := b.(d.Line)
		return ok && pt_bits_equal(x.a, y.a) && pt_bits_equal(x.b, y.b)
	case d.Arrow:
		y, ok := b.(d.Arrow)
		return ok && pt_bits_equal(x.a, y.a) && pt_bits_equal(x.b, y.b)
	case d.Text:
		y, ok := b.(d.Text)
		return ok && pt_bits_equal(x.origin, y.origin) && float_bits_equal(x.w, y.w) && float_bits_equal(x.h, y.h) && x.label == y.label
	}
	return false
}

// Persistent fields of two canvases, with float bits.
canvas_persistent_equal :: proc(a, b: ^d.Canvas_Doc) -> bool {
	if a.id != b.id || a.title != b.title {
		return false
	}
	if !float_bits_equal(a.camera.pan_x, b.camera.pan_x) || !float_bits_equal(a.camera.pan_y, b.camera.pan_y) || !float_bits_equal(a.camera.zoom, b.camera.zoom) {
		return false
	}
	sa, sb := d.shapes(a), d.shapes(b)
	if len(sa) != len(sb) {
		return false
	}
	for i in 0 ..< len(sa) {
		x, y := sa[i], sb[i]
		if x.id != y.id || !rgba_bits_equal(x.stroke, y.stroke) || x.fill.present != y.fill.present || !float_bits_equal(x.stroke_width, y.stroke_width) {
			return false
		}
		if x.fill.present && !rgba_bits_equal(x.fill.value, y.fill.value) {
			return false
		}
		if !kind_bits_equal(x.kind, y.kind) {
			return false
		}
	}
	return true
}

opt_bool_equal :: proc "contextless" (a, b: rich.Opt(bool)) -> bool {
	return a.present == b.present && (!a.present || a.value == b.value)
}

opt_f32_equal :: proc "contextless" (a, b: rich.Opt(f32)) -> bool {
	return a.present == b.present && (!a.present || float_bits_equal(a.value, b.value))
}

opt_rgba_equal :: proc "contextless" (a, b: rich.Opt(rich.Rgba)) -> bool {
	return a.present == b.present && (!a.present || rgba_bits_equal(a.value, b.value))
}

opt_string_equal :: proc "contextless" (a, b: rich.Opt(string)) -> bool {
	return a.present == b.present && (!a.present || a.value == b.value)
}

span_equal :: proc "contextless" (a, b: rich.Rich_Span) -> bool {
	if a.from != b.from || a.to != b.to || a.inclusive != b.inclusive {
		return false
	}
	if !opt_bool_equal(a.bold, b.bold) || !opt_bool_equal(a.italic, b.italic) || !opt_bool_equal(a.underline, b.underline) || !opt_bool_equal(a.strike, b.strike) {
		return false
	}
	return opt_f32_equal(a.font_size, b.font_size) && opt_rgba_equal(a.color, b.color) && opt_rgba_equal(a.highlight, b.highlight)
}

block_equal :: proc "contextless" (a, b: rich.Block_Entry) -> bool {
	x, y := a.layout, b.layout
	if a.line != b.line || x.align != y.align || x.heading_level != y.heading_level {
		return false
	}
	if !float_bits_equal(x.indent, y.indent) || !float_bits_equal(x.space_before, y.space_before) || !float_bits_equal(x.space_after, y.space_after) {
		return false
	}
	return opt_rgba_equal(x.background, y.background)
}

media_equal :: proc "contextless" (a, b: rich.Media_Kind) -> bool {
	switch x in a {
	case nil:
		return b == nil
	case rich.Image:
		y, ok := b.(rich.Image)
		return ok && x.src == y.src && x.alt == y.alt
	case rich.Video:
		y, ok := b.(rich.Video)
		return ok && x.src == y.src && opt_string_equal(x.poster, y.poster) && x.duration_ms == y.duration_ms && x.playing == y.playing && x.position_ms == y.position_ms
	case rich.Canvas:
		y, ok := b.(rich.Canvas)
		return ok && x.canvas_id == y.canvas_id && x.title == y.title
	case rich.Custom:
		y, ok := b.(rich.Custom)
		return ok && x.kind == y.kind && x.payload == y.payload
	}
	return false
}

element_equal :: proc "contextless" (a, b: rich.Rich_Element) -> bool {
	if a.id != b.id || a.pos != b.pos || a.display != b.display || !media_equal(a.media, b.media) {
		return false
	}
	return float_bits_equal(a.metrics.width, b.metrics.width) && float_bits_equal(a.metrics.height, b.metrics.height) && float_bits_equal(a.metrics.ascent, b.metrics.ascent)
}

// Decodes the proposed bytes into an independent scratch owner, requires a stable
// re-encoding and compares the persistent canvas fields (with float bits) and every field of
// the non-canvas spans, blocks and elements (ids, positions, media, float bits) with the
// intended view. Catches unreadable output even if encoding succeeded. The scratch owner is
// destroyed before returning; nothing is borrowed after.
verify_proposed :: proc(proposed: []u8, intended: c.Doc_View, allocator: runtime.Allocator) -> bool {
	scratch: c.Doc_Envelope
	defer c.destroy(&scratch)
	if err := c.decode(&scratch, string(proposed), allocator); err.code != .None {
		return false
	}
	v := c.view(&scratch)
	again: c.Encoded
	defer c.encoded_destroy(&again)
	if err := c.encode(&again, v, allocator); err.code != .None || !slice.equal(json_bytes(&again), proposed) {
		return false
	}
	if v.doc_format != intended.doc_format || v.text != intended.text || v.language.present != intended.language.present {
		return false
	}
	if v.language.present && v.language.value != intended.language.value {
		return false
	}
	if len(v.spans) != len(intended.spans) || len(v.blocks) != len(intended.blocks) || len(v.elements) != len(intended.elements) || len(v.canvases) != len(intended.canvases) {
		return false
	}
	for i in 0 ..< len(v.spans) {
		if !span_equal(v.spans[i], intended.spans[i]) {
			return false
		}
	}
	for i in 0 ..< len(v.blocks) {
		if !block_equal(v.blocks[i], intended.blocks[i]) {
			return false
		}
	}
	for i in 0 ..< len(v.elements) {
		if !element_equal(v.elements[i], intended.elements[i]) {
			return false
		}
	}
	for i in 0 ..< len(v.canvases) {
		if !canvas_persistent_equal(&v.canvases[i], &intended.canvases[i]) {
			return false
		}
	}
	return true
}

// Loads the restored content while retaining the original disk and clean baselines.
doc_adopt :: proc(doc: ^Doc, body: string) -> Load_Error {
	raw, err := make([]u8, len(body), doc.allocator)
	if err != nil {return .Allocation}
	copy(raw, body)
	next: Doc
	if load := doc_open_bytes(&next, raw, doc.writable, doc.allocator); load != .None {return load}
	doc.env, next.env = next.env, doc.env
	doc.has_env, next.has_env = next.has_env, doc.has_env
	doc.live, next.live = next.live, doc.live
	doc.live_count, next.live_count = next.live_count, doc.live_count
	doc.ctrl, next.ctrl = next.ctrl, doc.ctrl
	doc.ctrl_ready, next.ctrl_ready = next.ctrl_ready, doc.ctrl_ready
	doc_destroy(&next)
	return .None
}
