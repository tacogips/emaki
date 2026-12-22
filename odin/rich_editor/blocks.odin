#+build darwin
package rich_editor

// Editable Rich blocks (blocks.rs at 6937479): drawing canvases, custom elements and images
// composed into the editable panel. Video stays behind Media_Observer. Contract and
// remaining differences are in block-design.md.
//
// Authority: an attachment draws and accepts input only for elements of the live panel
// document. Every panel invalidation revokes the active gesture before another event.
// A successful load advances `document`, which is also the custom element revision.

import "base:runtime"
import "core:math"
import "core:strings"
import "core:unicode/utf8"
import codec "../rich_codec"
import rc "../rich_commands"
import rich "../rich"
import rl "../rich_layout"
import rp "../rich_paint"
import ri "../rich_images"
import d "../drawing"
import di "../drawing_input"
import dv "../drawing_view"
import eh "../element_host"
import gpu "../../vendor/gekko/gpu"
import gimg "../../vendor/gekko/images"
import paths "../../vendor/gekko/paths"
import gtext "../../vendor/gekko/text"

// Encoded bytes by exact source, asked outside paint. The bytes are borrowed for the call.
Image_Source :: struct {
	user:    rawptr,
	resolve: proc(user: rawptr, src: string) -> (encoded: []byte, ok: bool),
}

// Consumes a custom renderer's draw token immediately.
Token_Painter :: struct {
	user: rawptr,
	draw: proc(user: rawptr, enc: ^gpu.Encoder, draw: ^rp.Media_Draw, token: u64) -> bool,
}

// Every borrowed value must outlive close_blocks. A nil registry paints unsupported
// placeholders and a nil image resolver leaves images to the caller's media provider.
// `labeled` observes the exact placeholder or fallback string painted for an element.
Block_Config :: struct {
	registry:   ^eh.Registry,
	images:     Image_Source,
	tokens:     Token_Painter,
	label_user: rawptr,
	labeled:    proc(user: rawptr, id: u64, label: string),
}

@(private)
Canvas_Block :: struct {
	id:      u64,
	doc:     d.Canvas_Doc,
	control: di.Controller,
	changed: u64, // order of the first change, zero while clean
}

@(private)
Canvas_Gesture :: struct {
	canvas:                     ^Canvas_Block, // nil while idle
	element, document, capture: u64,
}

@(private)
Image_Entry :: struct {
	src:    string, // owned
	key:    u64,
	failed: bool, // retried after the next successful load
}

@(private)
Image_Slot :: struct {
	id, index: u64,
}

@(private)
Drawing_State :: enum u8 {
	Free,
	Encoding, // recorded by the encode_frame in progress
	Pinned, // owned by `owner` until that painter frame retires
}

@(private)
Drawing_Slot :: struct {
	frame:      dv.Frame,
	submission: dv.Submission,
	owner:      rp.Frame_Handle,
	state:      Drawing_State,
}

// Zero initialize and keep at a stable address from attach_blocks to close_blocks.
Blocks :: struct {
	self:      ^Blocks,
	panel:     ^Panel,
	allocator: runtime.Allocator,
	config:    Block_Config,
	document:  u64,
	host:      eh.Host,
	reported:  bool,
	error:     Error, // last failed synchronization
	canvases:  [dynamic]^Canvas_Block,
	changes:   u64,
	gesture:   Canvas_Gesture,
	images:    ri.Set,
	sources:   [dynamic]Image_Entry,
	slots:     [dynamic]Image_Slot,
	keys:      u64,
	drawings:  [dynamic]^Drawing_Slot,
	renderer:  ^gpu.Renderer, // binding of the three lazy painters
	paths:     paths.Painter,
	text:      gtext.Painter,
	pixels:    gimg.Painter,
}

@(private)
LABEL_SIZE :: 14.0
@(private)
LABEL_LINE :: 18.0
@(private)
LABEL_COLOR :: [4]f32{0.25, 0.28, 0.34, 1}
@(private)
LABEL_BYTES :: 1024

// attach_blocks opens the element host and builds the current canvases, images and report.
// Failure leaves the panel unattached. Source and reading panels have no editable blocks.
attach_blocks :: proc(p: ^Panel, b: ^Blocks, config: Block_Config) -> Error {
	if p == nil || !p.ready {return .Closed}
	if b == nil || b.self != nil || p.source_mode || p.reading {return .Invalid}
	if p.busy != 0 || p.blocks != nil {return .Busy}
	if !generation_ok(p) {return .Overflow}
	p.busy += 1
	defer p.busy -= 1
	b^ = {self = b, panel = p, allocator = p.allocator, config = config, document = 1}
	b.canvases.allocator = p.allocator
	b.sources.allocator = p.allocator
	b.slots.allocator = p.allocator
	b.drawings.allocator = p.allocator
	if config.registry != nil {
		host, e := eh.open(config.registry)
		if e != .None {
			b^ = {}
			return host_error(e)
		}
		b.host = host
	}
	p.blocks = b
	blocks_sync(p)
	if e := b.error; e != .None {
		blocks_teardown(p)
		return e
	}
	visual_damage(p)
	return .None
}

// close_blocks cancels any gesture and releases everything. It returns Busy while a painter
// frame that recorded a drawing has not been retired.
close_blocks :: proc(p: ^Panel) -> Error {
	if p == nil || !p.ready {return .Closed}
	if p.blocks == nil {return .None}
	if p.busy != 0 {return .Busy}
	p.busy += 1
	defer p.busy -= 1
	blocks_cancel(p)
	for s in p.blocks.drawings {
		if s.state != .Free {return .Busy}
	}
	blocks_teardown(p)
	if generation_ok(p) {visual_damage(p)}
	return .None
}

// The parent reports a painter frame after rich_paint.complete or rich_paint.abort.
// Unknown, duplicate and earlier frames change nothing.
retire_block_frame :: proc(p: ^Panel, frame: rp.Frame_Handle) {
	if p == nil || !p.ready || p.blocks == nil {return}
	for s in p.blocks.drawings {
		if s.state == .Pinned && s.owner == frame {release_drawing(s)}
	}
}

@(private)
release_drawing :: proc(s: ^Drawing_Slot) {
	if s.submission.frame != nil {
		e := dv.frame_done(s.submission)
		assert(e == .None)
		s.submission = {}
	}
	e := dv.frame_destroy(&s.frame)
	assert(e == .None)
	s.owner = {}
	s.state = .Free
}

// Called by encode_frame once the painter frame is known to be open and encoded.
@(private)
blocks_pin :: proc(p: ^Panel, frame: rp.Frame_Handle) {
	if p.blocks == nil {return}
	for s in p.blocks.drawings {
		if s.state == .Encoding {s.owner, s.state = frame, .Pinned}
	}
}

// Called after a failed encode whose painter frame was aborted.
@(private)
blocks_discard :: proc(p: ^Panel) {
	if p.blocks == nil {return}
	for s in p.blocks.drawings {
		if s.state == .Encoding {release_drawing(s)}
	}
}

@(private)
host_error :: proc(e: eh.Error) -> Error {
	#partial switch e {
	case .None: return .None
	case .Out_Of_Memory: return .Allocation
	case .Overflow: return .Overflow
	case .Busy: return .Busy
	}
	return .Invalid
}

@(private)
destroy_canvases :: proc(b: ^Blocks) {
	b.gesture = {}
	for c in b.canvases {
		di.destroy(&c.control)
		d.canvas_destroy(&c.doc)
		free(c, b.allocator)
	}
	clear(&b.canvases)
	b.changes = 0
}

@(private)
destroy_images :: proc(b: ^Blocks) {
	for entry in b.sources {delete(entry.src, b.allocator)}
	clear(&b.sources)
	clear(&b.slots)
	ri.clear(&b.images)
}

@(private)
destroy_painters :: proc(b: ^Blocks) {
	if b.renderer == nil {return}
	gtext.painter_destroy(&b.text)
	paths.painter_destroy(&b.paths)
	gimg.painter_destroy(&b.pixels)
	b.text, b.paths, b.pixels = {}, {}, {}
	b.renderer = nil
}

@(private)
blocks_teardown :: proc(p: ^Panel) {
	b := p.blocks
	if b.host.serial != 0 {
		e := eh.release(b.config.registry, b.host)
		assert(e == .None || e == .Stale || e == .Closed)
	}
	destroy_canvases(b)
	destroy_images(b)
	ri.destroy(&b.images)
	for s in b.drawings {free(s, b.allocator)}
	destroy_painters(b)
	delete(b.canvases)
	delete(b.sources)
	delete(b.slots)
	delete(b.drawings)
	p.blocks = nil
	b^ = {}
}

// A successful load replaced the document, even when the bytes are identical.
@(private)
blocks_reload :: proc(p: ^Panel) {
	b := p.blocks
	if b == nil {return}
	destroy_canvases(b)
	destroy_images(b)
	b.document += 1
	b.reported = false
}

// Revoke the active gesture. Returns whether there was one.
@(private)
blocks_cancel :: proc(p: ^Panel) -> bool {
	if p.blocks == nil || p.blocks.gesture.canvas == nil {return false}
	_ = di.dispatch(&p.blocks.gesture.canvas.control, di.Cancel{})
	p.blocks.gesture = {}
	return true
}

@(private)
canvas_block :: proc(b: ^Blocks, id: u64) -> ^Canvas_Block {
	for c in b.canvases {
		if c.id == id {return c}
	}
	return nil
}

@(private)
add_canvas :: proc(p: ^Panel, anchor: rich.Canvas) -> Error {
	b := p.blocks
	c, merr := new(Canvas_Block, b.allocator)
	if merr != nil {return .Allocation}
	c.id = anchor.canvas_id
	pool := rc.canvases(&p.cmds)
	found := false
	derr: d.Error
	for &source in pool {
		if source.id != c.id {continue}
		found = true
		derr, _ = d.canvas_restore(&c.doc, source.id, source.title, source.camera, d.shapes(&source), b.allocator)
		break
	}
	if !found {derr = d.canvas_init(&c.doc, c.id, anchor.title, b.allocator)}
	if derr == .None {derr = di.init(&c.control, &c.doc, true, b.allocator)}
	if derr != .None {
		d.canvas_destroy(&c.doc)
		free(c, b.allocator)
		return .Allocation if derr == .Out_Of_Memory else .Invalid
	}
	if _, aerr := append(&b.canvases, c); aerr != nil {
		di.destroy(&c.control)
		d.canvas_destroy(&c.doc)
		free(c, b.allocator)
		return .Allocation
	}
	return .None
}

@(private)
sync_images :: proc(p: ^Panel) -> Error {
	b := p.blocks
	if b.config.images.resolve == nil {return .None}
	ri.begin_view(&b.images)
	clear(&b.slots)
	for el in rc.elements(owner(p)) {
		image, ok := el.media.(rich.Image)
		if !ok {continue}
		at := -1
		for entry, i in b.sources {
			if entry.src == image.src {at = i; break}
		}
		if at < 0 {
			src, cerr := strings.clone(image.src, b.allocator)
			if cerr != nil {return .Allocation}
			b.keys += 1
			if _, aerr := append(&b.sources, Image_Entry{src = src, key = b.keys}); aerr != nil {
				delete(src, b.allocator)
				return .Allocation
			}
			at = len(b.sources) - 1
		}
		entry := &b.sources[at]
		index, _, _ := ri.cached(&b.images, entry.key)
		if index == 0 && !entry.failed {
			if bytes, found := b.config.images.resolve(b.config.images.user, entry.src); found {
				index, _, _ = ri.add(&b.images, bytes, entry.key)
			}
			entry.failed = index == 0
		}
		if index != 0 {
			if _, aerr := append(&b.slots, Image_Slot{el.id, index}); aerr != nil {return .Allocation}
		}
	}
	return .None
}

// Report every custom key in document order, including offscreen and unknown kinds.
@(private)
sync_report :: proc(p: ^Panel) -> Error {
	b := p.blocks
	b.reported = false
	if b.config.registry == nil {return .None}
	keys := make([dynamic]eh.Key, b.allocator)
	defer delete(keys)
	for el in rc.elements(owner(p)) {
		custom, ok := el.media.(rich.Custom)
		if !ok || len(custom.kind) == 0 {continue}
		if _, aerr := append(&keys, eh.Key{el.id, custom.kind, custom.payload}); aerr != nil {return .Allocation}
	}
	snap, serr := eh.inspect(b.config.registry, b.host)
	if serr == .None && snap.has_rev && snap.rev == b.document && snap.rows_len == len(keys) {
		same := true
		for key, i in keys {
			row, _ := eh.snapshot_row(snap, i)
			if row != key {same = false; break}
		}
		if same {
			b.reported = true
			return .None
		}
	}
	if e := eh.report(b.config.registry, b.host, b.document, keys[:]); e != .None {return host_error(e)}
	b.reported = true
	return .None
}

// Runs under the panel guard after every invalidation.
@(private)
blocks_sync :: proc(p: ^Panel) {
	b := p.blocks
	if b == nil {return}
	blocks_cancel(p)
	result: Error
	for el in rc.elements(owner(p)) {
		anchor, ok := el.media.(rich.Canvas)
		if !ok || canvas_block(b, anchor.canvas_id) != nil {continue}
		result = merge(result, add_canvas(p, anchor))
	}
	result = merge(result, sync_images(p))
	result = merge(result, sync_report(p))
	b.error = result
}

// ---------------------------------------------------------------------------
// Input

@(private)
block_request :: proc(view: rl.View, vp: Viewport, raw, published: rl.Media) -> (req: rp.Media_Request, visible: bool) {
	m := vp.metrics
	if m.width <= 0 || m.height <= 0 {return}
	origin := [2]f64{vp.bounds.x, vp.bounds.y}
	mask := rp.rect_intersect(rp.rect_intersect(vp.bounds, vp.clip), {0, 0, m.width, m.height})
	mask = rp.rect_intersect(rp.irect_to_rect(view.inputs.viewport, origin), mask)
	req = {id = raw.id, logical = {m.width, m.height}, pixels = {m.pixel_w, m.pixel_h}}
	valid: bool
	req.slot, req.clip, req.clip_px, valid, visible = rp.media_placement(raw.rect, published.rect, origin, mask, req.logical, req.pixels)
	visible &&= valid
	return
}

// The topmost visible canvas slot under the point consumes the press.
@(private)
blocks_press :: proc(p: ^Panel, x, y: f64) -> (handled, changed: bool) {
	b := p.blocks
	view := rl.view(&p.plan)
	#reverse for raw in view.raw_media {
		for published in view.media {
			if published.id != raw.id {continue}
			req, visible := block_request(view, p.vp, raw, published)
			c := req.clip
			if !visible || x < c.x || y < c.y || x >= c.x + c.width || y >= c.y + c.height {break}
			for el in rc.elements(owner(p)) {
				if el.id != raw.id {continue}
				anchor, ok := el.media.(rich.Canvas)
				if !ok {return}
				block := canvas_block(b, anchor.canvas_id)
				if block == nil {return true, false}
				blocks_cancel(p)
				bounds := di.Bounds{origin = {f32(req.slot.x), f32(req.slot.y)}, size = {f32(req.slot.width), f32(req.slot.height)}}
				_ = di.dispatch(&block.control, di.Set_Bounds{bounds = {true, bounds}})
				result := di.dispatch(&block.control, di.Down{button = .Left, position = {f32(x), f32(y)}})
				if capture := di.state(&block.control).left; capture != 0 {
					b.gesture = {block, el.id, b.document, capture}
				}
				return true, .Redraw in result.events
			}
			return
		}
	}
	return
}

@(private)
gesture_live :: proc(p: ^Panel) -> bool {
	return p.blocks != nil && p.blocks.gesture.canvas != nil && p.blocks.gesture.document == p.blocks.document
}

@(private)
blocks_drag :: proc(p: ^Panel, x, y: f64) -> (changed: bool, err: Error) {
	g := p.blocks.gesture
	result := di.dispatch(&g.canvas.control, di.Move{capture = g.capture, position = {f32(x), f32(y)}})
	if result.err == .Out_Of_Memory {err = .Allocation}
	return .Redraw in result.events, err
}

// published reports one committed shape.
@(private)
blocks_up :: proc(p: ^Panel, x, y: f64) -> (published: bool, err: Error) {
	b := p.blocks
	g := b.gesture
	result := di.dispatch(&g.canvas.control, di.Up{button = .Left, capture = g.capture, position = {f32(x), f32(y)}})
	if result.err != .None {err = .Allocation if result.err == .Out_Of_Memory else .Invalid}
	blocks_cancel(p) // drops the capture when Up was rejected
	b.gesture = {}
	if .Changed in result.events {
		published = true
		if g.canvas.changed == 0 {
			b.changes += 1
			g.canvas.changed = b.changes
		}
	}
	return
}

// ---------------------------------------------------------------------------
// Persistence

// Current public command views with changed drawings replacing the first matching pool row.
// Missing changed drawings follow in first-change order. The command pool is never mutated.
@(private)
blocks_to_json :: proc(p: ^Panel, dst: ^codec.Encoded, allocator: runtime.Allocator) -> codec.Persist_Error {
	b := p.blocks
	oom := codec.Persist_Error{code = .Out_Of_Memory, message = codec.MSG_OOM}
	pool := rc.canvases(&p.cmds)
	rows, merr := make([dynamic]d.Canvas_Doc, 0, len(pool) + len(b.canvases), allocator)
	if merr != nil {return oom}
	defer delete(rows) // borrowed headers only
	for item in pool {
		if _, aerr := append(&rows, item); aerr != nil {return oom}
	}
	for order in 1 ..= b.changes {
		for c in b.canvases {
			if c.changed != order {continue}
			replaced := false
			for &row in rows {
				if row.id == c.id {
					row = c.doc
					replaced = true
					break
				}
			}
			if !replaced {
				if _, aerr := append(&rows, c.doc); aerr != nil {return oom}
			}
		}
	}
	elements := rc.elements(&p.cmds)
	kept := 0
	for row in rows {
		for el in elements {
			if anchor, ok := el.media.(rich.Canvas); ok && anchor.canvas_id == row.id {
				rows[kept] = row
				kept += 1
				break
			}
		}
	}
	view := codec.Doc_View {
		doc_format = "rich",
		text       = rc.text(&p.cmds),
		spans      = rc.spans(&p.cmds),
		blocks     = rc.blocks(&p.cmds),
		elements   = elements,
		canvases   = rows[:kept],
	}
	return codec.encode(dst, view, allocator)
}

// ---------------------------------------------------------------------------
// Paint

@(private)
ensure_painters :: proc(b: ^Blocks, renderer: ^gpu.Renderer) -> bool {
	if b.renderer == renderer {return true}
	for s in b.drawings {
		if s.state != .Free {return false}
	}
	destroy_painters(b)
	if gtext.painter_init(&b.text, renderer, b.allocator) != .None {return false}
	if paths.painter_init(&b.paths, renderer) != .None {
		gtext.painter_destroy(&b.text)
		b.text = {}
		return false
	}
	pixels, e := gimg.painter_create(gpu.borrow_device(renderer))
	if e != .None {
		gtext.painter_destroy(&b.text)
		paths.painter_destroy(&b.paths)
		b.text, b.paths = {}, {}
		return false
	}
	b.pixels = pixels
	b.renderer = renderer
	return true
}

@(private)
free_drawing :: proc(b: ^Blocks) -> ^Drawing_Slot {
	for s in b.drawings {
		if s.state == .Free {return s}
	}
	s, merr := new(Drawing_Slot, b.allocator)
	if merr != nil {return nil}
	if _, aerr := append(&b.drawings, s); aerr != nil {
		free(s, b.allocator)
		return nil
	}
	return s
}

@(private)
draw_canvas :: proc(b: ^Blocks, anchor: rich.Canvas, enc: ^gpu.Encoder, req: ^rp.Media_Draw) -> bool {
	block := canvas_block(b, anchor.canvas_id)
	if block == nil {return true}
	if !ensure_painters(b, req.renderer) {return false}
	slot := free_drawing(b)
	if slot == nil {return false}
	preview, has := di.preview(&block.control)
	input := dv.Prepare_Input {
		doc      = &block.doc,
		preview  = &preview if has else nil,
		camera   = block.doc.camera,
		viewport = req.slot,
		clip     = req.clip,
		target   = {req.logical, req.pixels},
	}
	painters := dv.Painters{req.renderer, &b.paths, &b.text}
	if dv.frame_prepare(&slot.frame, painters, input, b.allocator) != .None {return false}
	slot.state = .Encoding
	submission, err := dv.frame_encode(&slot.frame, enc, req.target, input.target)
	slot.submission = submission
	return err == .None
}

@(private)
is_break :: proc(r: rune) -> bool {
	switch r {
	case '\n', '\v', '\f', '\r', 0x85, 0x2028, 0x2029:
		return true
	}
	return false
}

@(private)
draw_label_line :: proc(b: ^Blocks, str: string, top: f64, enc: ^gpu.Encoder, req: ^rp.Media_Draw) -> bool {
	if len(str) == 0 || top >= req.clip.y + req.clip.height || top + LABEL_LINE <= req.clip.y {return true}
	line: gtext.Line
	if gtext.line_init(&line, str, "", LABEL_SIZE, b.allocator) != .None {return false}
	defer gtext.line_destroy(&line)
	scale, ok := gtext.scale_for_target(req.logical.x, req.logical.y, req.pixels.x, req.pixels.y)
	if !ok {return false}
	bitmap: gtext.Bitmap
	if gtext.rasterize(&bitmap, &line, LABEL_COLOR, scale, b.allocator) != .None {return false}
	defer gtext.bitmap_destroy(&bitmap)
	if gtext.bitmap_empty(&bitmap) {return true}
	sprite: gtext.Sprite
	if gtext.upload(&sprite, &b.text, &bitmap) != .None {return false}
	defer gtext.sprite_destroy(&sprite) // the command buffer retains the texture
	baseline := gtext.baseline_y(gtext.line_metrics(&line), top, LABEL_LINE)
	draws := [1]gtext.Draw{{sprite = &sprite, baseline = {req.slot.x + 4, baseline}, clip = req.clip}}
	return gtext.emit_draws(&b.text, enc, req.target, req.logical, draws[:]) == .None
}

@(private)
draw_label :: proc(b: ^Blocks, label: string, enc: ^gpu.Encoder, req: ^rp.Media_Draw) -> bool {
	if b.config.labeled != nil {b.config.labeled(b.config.label_user, req.id, label)}
	if !ensure_painters(b, req.renderer) {return false}
	start, row := 0, 0
	for i := 0; i <= len(label); {
		r, w := rune(0), 1
		if i < len(label) {r, w = utf8.decode_rune_in_string(label[i:])}
		if i == len(label) || is_break(r) {
			end := min(i, start + LABEL_BYTES)
			for end > start && end < len(label) && !utf8.rune_start(label[end]) {end -= 1}
			str, allocated := strings.replace_all(label[start:end], "\t", " ", b.allocator)
			ok := draw_label_line(b, str, req.slot.y + f64(row) * LABEL_LINE, enc, req)
			if allocated {delete(str, b.allocator)}
			if !ok {return false}
			row += 1
			start = i + w
		}
		i += w
	}
	return true
}

@(private)
draw_prefixed :: proc(b: ^Blocks, prefix, value: string, enc: ^gpu.Encoder, req: ^rp.Media_Draw) -> bool {
	label, err := strings.concatenate({prefix, value}, b.allocator)
	if err != nil {return false}
	defer delete(label, b.allocator)
	return draw_label(b, label, enc, req)
}

// Owned raster results land at their crop offset inside the full slot.
@(private)
draw_pixels :: proc(b: ^Blocks, pdf: eh.Pdf_Pixels, enc: ^gpu.Encoder, req: ^rp.Media_Draw) -> bool {
	if !ensure_painters(b, req.renderer) {return false}
	bm := pdf.bitmap
	texture, e := gimg.upload_rgba8(gpu.borrow_device(req.renderer), int(bm.width), int(bm.height), 4 * int(bm.width), bm.pixels)
	if e != .None {return false}
	defer gpu.release_texture(&texture)
	scale := [2]f64{f64(req.pixels.x) / req.logical.x, f64(req.pixels.y) / req.logical.y}
	bounds := gpu.Rect {
		req.slot.x + f64(pdf.crop.x0) / scale.x,
		req.slot.y + f64(pdf.crop.y0) / scale.y,
		f64(bm.width) / scale.x,
		f64(bm.height) / scale.y,
	}
	draws := [1]gimg.Draw{{texture = texture, bounds = bounds, clip = req.clip}}
	return gimg.emit_draws(&b.pixels, enc, req.target, req.logical, draws[:]) == .None
}

@(private)
draw_custom :: proc(b: ^Blocks, id: u64, custom: rich.Custom, enc: ^gpu.Encoder, req: ^rp.Media_Draw) -> bool {
	unsupported := eh.placeholder_label(.Missing)
	if b.config.registry == nil || len(custom.kind) == 0 {
		return draw_prefixed(b, unsupported, custom.kind, enc, req)
	}
	if !b.reported {return true}
	width := math.round(req.slot.width * f64(req.pixels.x) / req.logical.x)
	height := math.round(req.slot.height * f64(req.pixels.y) / req.logical.y)
	if width < 1 || height < 1 || width > f64(max(u16)) || height > f64(max(u16)) {return true}
	ctx := eh.Context{b.host, b.document, {id, custom.kind, custom.payload}}
	result, err := eh.render_element(b.config.registry, ctx, {width = u32(width), height = u32(height), allocator = b.allocator})
	defer eh.result_destroy(&result)
	if err == .Out_Of_Memory {return false}
	switch result.tag {
	case .Empty: // stale, hidden and cancelled work publishes nothing
	case .Placeholder:
		return draw_prefixed(b, result.label, result.kind, enc, req)
	case .Token:
		tokens := b.config.tokens
		return tokens.draw == nil || tokens.draw(tokens.user, enc, req, result.token)
	case .Pdf:
		return draw_pixels(b, result.pdf, enc, req)
	}
	return true
}

// Returns claimed = false for media this attachment leaves to the caller.
@(private)
blocks_draw :: proc(p: ^Panel, el: rich.Rich_Element, enc: ^gpu.Encoder, req: ^rp.Media_Draw) -> (claimed, ok: bool) {
	b := p.blocks
	if b == nil {return}
	switch media in el.media {
	case rich.Canvas:
		return true, draw_canvas(b, media, enc, req)
	case rich.Custom:
		return true, draw_custom(b, el.id, media, enc, req)
	case rich.Image:
		if b.config.images.resolve == nil {return}
		for slot in b.slots {
			if slot.id != el.id {continue}
			draw := req^
			draw.id = slot.index
			provider := ri.provider(&b.images)
			return true, provider.draw(provider.user, enc, &draw)
		}
		return true, draw_prefixed(b, "Image unavailable: ", media.alt, enc, req)
	case rich.Video:
	}
	return
}
