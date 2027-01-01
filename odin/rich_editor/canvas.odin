#+build darwin
package rich_editor

// Editable canvas controls: the embedded toolbar, stamped pointer authority, wheel zoom and
// toolbar paint. Drawing operations belong to odin/drawing_input and painting of the body to
// odin/drawing_view. Contract and remaining gaps are in canvas-controls.md.

import controls "../controls"
import measure "../controls/measure"
import d "../drawing"
import di "../drawing_input"
import rich "../rich"
import rc "../rich_commands"
import rl "../rich_layout"
import rp "../rich_paint"
import gpu "../../vendor/gekko/gpu"
import gtext "../../vendor/gekko/text"
import ui "../../vendor/gekko/ui"

@(private)
BAR_HEIGHT :: 2 * CELL_HEIGHT
@(private)
CELL_HEIGHT :: controls.STANDARD_TOOL_H
@(private)
BAR_COLUMNS :: 8
@(private)
MIN_BAR_WIDTH :: 192.0
@(private)
MIN_BAR_SLOT_HEIGHT :: 64.0

// Toolbar cells in row-major order, eight per row.
@(private)
Canvas_Cell :: enum u8 {
	Select,
	Pen,
	Rect,
	Ellipse,
	Line,
	Arrow,
	Pan,
	Cyan,
	Green,
	Red,
	Thin,
	Thick,
	Undo,
	Redo,
	Zoom_Out,
	Zoom_In,
}

// One private layout of the full unclipped slot, shared by paint and hit testing. The body
// keeps the slot origin so stored points stay aligned.
@(private)
Canvas_Layout :: struct {
	body, bar: gpu.Rect,
	has_bar:   bool,
}

@(private)
canvas_layout :: proc(slot: gpu.Rect) -> Canvas_Layout {
	if slot.width < MIN_BAR_WIDTH || slot.height < MIN_BAR_SLOT_HEIGHT {
		return {body = slot}
	}
	top := slot.height - BAR_HEIGHT
	return {
		body = {slot.x, slot.y, slot.width, top},
		bar = {slot.x, slot.y + top, slot.width, BAR_HEIGHT},
		has_bar = true,
	}
}

@(private)
cell_rect :: proc(layout: Canvas_Layout, cell: Canvas_Cell) -> gpu.Rect {
	i := int(cell)
	width := layout.bar.width / BAR_COLUMNS
	return {layout.bar.x + f64(i % BAR_COLUMNS) * width, layout.bar.y + f64(i / BAR_COLUMNS) * CELL_HEIGHT, width, CELL_HEIGHT}
}

@(private)
cell_face :: proc(layout: Canvas_Layout, cell: Canvas_Cell) -> gpu.Rect {
	r := cell_rect(layout, cell)
	inset := controls.CANVAS_BUTTON_BORDER
	return {r.x+inset,r.y+inset,max(r.width-2*inset,0),max(r.height-2*inset,0)}
}

@(private)
cell_at :: proc(layout: Canvas_Layout, clip: gpu.Rect, x, y: f64) -> (Canvas_Cell, bool) {
	if !layout.has_bar {return {}, false}
	for cell in Canvas_Cell {
		if ui.area_contains(rp.rect_intersect(cell_face(layout, cell), clip), x, y) {return cell, true}
	}
	return {}, false
}

@(private)
cell_enabled :: proc(c: ^Canvas_Block, cell: Canvas_Cell) -> bool {
	undo_count, redo_count := d.history_depths(&c.doc)
	#partial switch cell {
	case .Undo: return undo_count > 0
	case .Redo: return redo_count > 0
	}
	return true
}

// The controller swatches of drawing_input, used for the chips and the active state.
@(private)
chip_color :: proc(cell: Canvas_Cell) -> (color: [4]f32, ok: bool) {
	rgb: [3]u8
	#partial switch cell {
	case .Cyan: rgb = {136, 192, 208}
	case .Green: rgb = {163, 190, 140}
	case .Red: rgb = {191, 97, 106}
	case: return {}, false
	}
	return {f32(rgb.r) / 255, f32(rgb.g) / 255, f32(rgb.b) / 255, 1}, true
}

// ---------------------------------------------------------------------------
// Authority

@(private)
Canvas_Route :: enum u8 {
	Left,
	Middle,
	Cell,
}

// Everything that identifies one press. Counters never wrap within a panel lifetime.
@(private)
Canvas_Stamp :: struct {
	attachment, document, layout: u64,
	element, canvas:              u64,
	press, token:                 u64, // token is the controller capture of a drag
	route:                        Canvas_Route,
	free:                         bool,
	cell:                         Canvas_Cell, // meaningful on the Cell route
}

@(private)
Canvas_Gesture :: struct {
	active: bool,
	stamp:  Canvas_Stamp,
}

@(private)
same_stamp :: proc(a, b: Canvas_Stamp) -> bool {
	return(
		a.attachment == b.attachment &&
		a.document == b.document &&
		a.layout == b.layout &&
		a.element == b.element &&
		a.canvas == b.canvas &&
		a.press == b.press &&
		a.token == b.token &&
		a.route == b.route &&
		a.free == b.free &&
		a.cell == b.cell \
	)
}

@(private)
anchor_present :: proc(p: ^Panel, element, canvas: u64) -> bool {
	for el in rc.elements(owner(p)) {
		if el.id != element {continue}
		anchor, ok := el.media.(rich.Canvas)
		return ok && anchor.canvas_id == canvas
	}
	return false
}

// The one production guard for every continuation: the incoming stamp is the held press and
// that press still belongs to the current owner. Storage is resolved only afterwards.
@(private)
canvas_current :: proc(p: ^Panel, incoming: Canvas_Stamp) -> (^Canvas_Block, bool) {
	b := p.blocks
	if b == nil || !b.gesture.active || !same_stamp(incoming, b.gesture.stamp) {return nil, false}
	if incoming.attachment != b.attachment {return nil, false}
	if incoming.document != b.document {return nil, false}
	if incoming.layout != p.layout_gen {return nil, false}
	if (!p.focused && !incoming.free) || !anchor_present(p, incoming.element, incoming.canvas) {return nil, false}
	block := canvas_block(b, incoming.canvas)
	if block == nil {return nil, false}
	held := di.state(&block.control)
	switch incoming.route {
	case .Left:
		if held.left != incoming.token {return nil, false}
	case .Middle:
		if held.middle != incoming.token {return nil, false}
	case .Cell:
	}
	return block, true
}

// Revoke the active gesture, its preview and its pressed state. Returns whether there was one.
@(private)
blocks_cancel :: proc(p: ^Panel) -> bool {
	b := p.blocks
	if b == nil || !b.gesture.active {return false}
	if block := canvas_block(b, b.gesture.stamp.canvas); block != nil {
		_ = di.dispatch(&block.control, di.Cancel{})
	}
	b.gesture = {}
	return true
}

@(private)
gesture_live :: proc(p: ^Panel) -> bool {
	return p.blocks != nil && p.blocks.gesture.active && p.blocks.gesture.stamp.document == p.blocks.document
}

// The first change fixes the export order. Every change snapshots the camera saved with it.
@(private)
canvas_publish :: proc(b: ^Blocks, c: ^Canvas_Block) {
	b.edits += 1
	if c.changed == 0 {
		b.changes += 1
		c.changed = b.changes
	}
	c.saved = c.doc.camera
}

@(private)
drawing_error :: proc(e: d.Error) -> Error {
	#partial switch e {
	case .None: return .None
	case .Out_Of_Memory: return .Allocation
	case .Overflow, .Id_Exhausted: return .Overflow
	}
	return .Invalid
}

// ---------------------------------------------------------------------------
// Input

@(private)
canvas_placement :: proc(p: ^Panel, view: rl.View, raw: rl.Media) -> (req: rp.Media_Request, visible: bool) {
	for published in view.media {
		if published.id == raw.id {return block_request(view, p.vp, raw, published)}
	}
	return
}

// The topmost visible media slot under the point, when it is a drawing canvas.
@(private)
canvas_hit :: proc(p: ^Panel, x, y: f64) -> (req: rp.Media_Request, canvas: u64, ok: bool) {
	view := rl.view(&p.plan)
	#reverse for raw in view.raw_media {
		placed, visible := canvas_placement(p, view, raw)
		if !visible || !ui.area_contains(placed.clip, x, y) {continue}
		for el in rc.elements(owner(p)) {
			if el.id != raw.id {continue}
			anchor, is_canvas := el.media.(rich.Canvas)
			if !is_canvas {return}
			return placed, anchor.canvas_id, true
		}
		return
	}
	return
}

// A visible canvas slot consumes the press.
@(private)
blocks_press :: proc(p: ^Panel, x, y: f64, free := false) -> (handled, changed: bool, err: Error) {
	req, canvas, hit := canvas_hit(p, x, y)
	if !hit {return}
	layout := canvas_layout(req.slot)
	if free && !ui.area_contains(rp.rect_intersect(layout.body, req.clip), x, y) {return}
	handled = true
	b := p.blocks
	block := canvas_block(b, canvas)
	if block == nil {return}
	if p.block_presses == max(u64) {
		err = .Overflow
		return
	}
	stamp := Canvas_Stamp {
		attachment = b.attachment,
		document = b.document,
		layout = p.layout_gen,
		element = req.id,
		canvas = canvas,
		press = p.block_presses + 1,
		free = free,
	}
	if cell, on_cell := cell_at(layout, req.clip, x, y); on_cell {
		if !cell_enabled(block, cell) {return}
		stamp.route, stamp.cell = .Cell, cell
		p.block_presses = stamp.press
		b.gesture = {true, stamp}
		changed = true
		return
	}
	if !ui.area_contains(rp.rect_intersect(layout.body, req.clip), x, y) {return}
	body := layout.body
	bounds := di.Bounds{origin = {f32(body.x), f32(body.y)}, size = {f32(body.width), f32(body.height)}}
	set := di.dispatch(&block.control, di.Set_Bounds{bounds = {true, bounds}})
	if set.err != .None {
		err = drawing_error(set.err)
		return
	}
	middle := free || block.pan
	button := di.Button.Middle if middle else di.Button.Left
	result := di.dispatch(&block.control, di.Down{button = button, position = {f32(x), f32(y)}})
	err = drawing_error(result.err)
	held := di.state(&block.control)
	stamp.route = .Middle if middle else .Left
	stamp.token = held.middle if middle else held.left
	if stamp.token != 0 {
		p.block_presses = stamp.press
		b.gesture = {true, stamp}
	}
	changed = .Redraw in result.events
	return
}

// A continuation of a drag. A delivery that is not the held press changes nothing.
@(private)
blocks_drag :: proc(p: ^Panel, incoming: Canvas_Stamp, x, y: f64) -> (changed: bool, err: Error) {
	if p.blocks == nil || !p.blocks.gesture.active || !same_stamp(incoming, p.blocks.gesture.stamp) {return}
	block, current := canvas_current(p, incoming)
	if !current {
		changed = blocks_cancel(p)
		return
	}
	if incoming.route == .Cell {return}
	result := di.dispatch(&block.control, di.Move{capture = incoming.token, position = {f32(x), f32(y)}})
	if result.err != .None {
		err = drawing_error(result.err)
		blocks_cancel(p)
		return true, err
	}
	return .Redraw in result.events, .None
}

// The release consumes the press before any effect, so it publishes at most once.
// published reports a committed drawing change.
@(private)
blocks_release :: proc(p: ^Panel, incoming: Canvas_Stamp, x, y: f64) -> (published, changed: bool, err: Error) {
	b := p.blocks
	if b == nil || !b.gesture.active || !same_stamp(incoming, b.gesture.stamp) {return}
	block, current := canvas_current(p, incoming)
	if !current {
		changed = blocks_cancel(p)
		return
	}
	// incoming may alias the storage that consuming the press clears.
	held := incoming
	b.gesture = {}
	changed = true
	result: di.Result
	switch held.route {
	case .Left:
		result = di.dispatch(&block.control, di.Up{button = .Left, capture = held.token, position = {f32(x), f32(y)}})
	case .Middle:
		result = di.dispatch(&block.control, di.Up{button = .Middle, capture = held.token, position = {f32(x), f32(y)}})
	case .Cell:
		if !is_current(p) {return}
		req, canvas, hit := canvas_hit(p, x, y)
		if !hit || canvas != held.canvas || req.id != held.element {return}
		cell, on_cell := cell_at(canvas_layout(req.slot), req.clip, x, y)
		if !on_cell || cell != held.cell || !cell_enabled(block, cell) {return}
		result = canvas_activate(block, cell)
	}
	if result.err != .None {
		err = drawing_error(result.err)
		_ = di.dispatch(&block.control, di.Cancel{}) // drops a capture the controller kept
	}
	if .Changed in result.events {
		canvas_publish(b, block)
		published = true
	}
	return
}

@(private)
canvas_activate :: proc(c: ^Canvas_Block, cell: Canvas_Cell) -> di.Result {
	tool: d.Draw_Tool
	switch cell {
	case .Select: tool = .Select
	case .Pen: tool = .Pen
	case .Rect: tool = .Rect
	case .Ellipse: tool = .Ellipse
	case .Line: tool = .Line
	case .Arrow: tool = .Arrow
	case .Pan:
		c.pan = !c.pan
		return {}
	case .Cyan: return di.dispatch(&c.control, di.Set_Color{.Cyan})
	case .Green: return di.dispatch(&c.control, di.Set_Color{.Green})
	case .Red: return di.dispatch(&c.control, di.Set_Color{.Red})
	case .Thin: return di.dispatch(&c.control, di.Toolbar{.Thin})
	case .Thick: return di.dispatch(&c.control, di.Toolbar{.Thick})
	case .Undo: return di.dispatch(&c.control, di.Toolbar{.Undo})
	case .Redo: return di.dispatch(&c.control, di.Toolbar{.Redo})
	case .Zoom_Out: return di.dispatch(&c.control, di.Toolbar{.Zoom_Out})
	case .Zoom_In: return di.dispatch(&c.control, di.Toolbar{.Zoom_In})
	}
	c.pan = false
	return di.dispatch(&c.control, di.Set_Tool{tool})
}

// A focused plain wheel over a visible canvas body zooms and never scrolls the editor.
@(private)
blocks_wheel :: proc(p: ^Panel, ev: Event) -> (handled, changed: bool, err: Error) {
	if p.blocks == nil || !p.focused || p.comp.active || !p.vp_valid {return}
	if ev.mods & {.Shift, .Control, .Option, .Command} != {} {return}
	if ensure_layout(p) != .None {return}
	req, canvas, hit := canvas_hit(p, ev.x, ev.y)
	if !hit || !ui.area_contains(rp.rect_intersect(canvas_layout(req.slot).body, req.clip), ev.x, ev.y) {return}
	block := canvas_block(p.blocks, canvas)
	if block == nil {return}
	handled = true
	if !finite64(ev.dy) {
		err = .Invalid
		return
	}
	if p.blocks.gesture.active || ev.dy == 0 {return}
	before := block.doc.camera.zoom
	action: di.Action = .Zoom_In if ev.dy > 0 else .Zoom_Out
	result := di.dispatch(&block.control, di.Toolbar{action})
	err = drawing_error(result.err)
	changed = block.doc.camera.zoom != before
	return
}

// ---------------------------------------------------------------------------
// Paint

@(private)
BAR_COLOR :: [4]f32{0.78, 0.80, 0.84, 1}
@(private)
CELL_COLOR :: [4]f32{0.93, 0.94, 0.96, 1}
@(private)
ACTIVE_COLOR :: [4]f32{0.62, 0.70, 0.92, 1}
@(private)
PRESSED_COLOR :: [4]f32{0.40, 0.48, 0.72, 1}
@(private)
DISABLED_COLOR :: [4]f32{0.86, 0.86, 0.86, 1}
@(private)
GLYPH_COLOR :: [4]f32{0.12, 0.14, 0.18, 1}
@(private)
GLYPH_DISABLED :: [4]f32{0.60, 0.60, 0.62, 1}
@(private)
GLYPH_SIZE :: 11.0

@(private)
cell_label := [Canvas_Cell]string {
	.Select = "Sel", .Pen = "Pen", .Rect = "Rect", .Ellipse = "Oval", .Line = "Line",
	.Arrow = "Arr", .Pan = "Pan", .Cyan = "", .Green = "", .Red = "", .Thin = "W-",
	.Thick = "W+", .Undo = "Undo", .Redo = "Redo", .Zoom_Out = "Z-", .Zoom_In = "Z+",
}

@(private)
cell_active :: proc(c: ^Canvas_Block, cell: Canvas_Cell) -> bool {
	if color, chip := chip_color(cell); chip {return c.doc.active_color == color}
	#partial switch cell {
	case .Select: return !c.pan && c.doc.tool == .Select
	case .Pen: return !c.pan && c.doc.tool == .Pen
	case .Rect: return !c.pan && c.doc.tool == .Rect
	case .Ellipse: return !c.pan && c.doc.tool == .Ellipse
	case .Line: return !c.pan && c.doc.tool == .Line
	case .Arrow: return !c.pan && c.doc.tool == .Arrow
	case .Pan: return c.pan
	}
	return false
}

@(private)
draw_glyph :: proc(b: ^Blocks, label: string, cell, clip: gpu.Rect, color: [4]f32, enc: ^gpu.Encoder, req: ^rp.Media_Draw) -> bool {
	if len(label) == 0 || !(clip.width > 0) || !(clip.height > 0) {return true}
	scale, ok := gtext.scale_for_target(req.logical.x, req.logical.y, req.pixels.x, req.pixels.y)
	if !ok {return false}
	box := controls.Rect{cell.x, cell.y, cell.width, cell.height}
	spec := controls.Spec{pad = controls.CHROME_BUTTON_INSET}
	line: gtext.Line
	cap, shaped := measure.shape_label(&line, label, "", GLYPH_SIZE, box, spec, scale, b.allocator)
	if !shaped do return false
	if !line.ready do return true
	defer gtext.line_destroy(&line)
	bitmap: gtext.Bitmap
	if gtext.rasterize(&bitmap, &line, color, scale, b.allocator) != .None {return false}
	defer gtext.bitmap_destroy(&bitmap)
	if gtext.bitmap_empty(&bitmap) {return true}
	sprite: gtext.Sprite
	if gtext.upload(&sprite, &b.text, &bitmap) != .None {return false}
	defer gtext.sprite_destroy(&sprite) // the command buffer retains the texture
	p := controls.place(box, measure.of_bitmap(gtext.line_metrics(&line), &bitmap, cap, color[3]), spec, scale)
	draws := [1]gtext.Draw{{sprite = &sprite, baseline = p.pen, clip = clip}}
	return gtext.emit_draws(&b.text, enc, req.target, req.logical, draws[:]) == .None
}

@(private)
draw_toolbar :: proc(b: ^Blocks, c: ^Canvas_Block, layout: Canvas_Layout, enc: ^gpu.Encoder, req: ^rp.Media_Draw) -> bool {
	if !layout.has_bar {return true}
	defer gpu.reset_clip(enc, req.pixels)
	quads: [1 + 2 * len(Canvas_Cell)]gpu.Quad
	quads[0] = {bounds = layout.bar, clip = req.clip, rgba = BAR_COLOR}
	n := 1
	held := b.gesture.stamp
	for cell in Canvas_Cell {
		r := cell_rect(layout, cell)
		fill := CELL_COLOR
		if !cell_enabled(c, cell) {
			fill = DISABLED_COLOR
		} else if b.gesture.active && held.route == .Cell && held.element == req.id && held.cell == cell {
			fill = PRESSED_COLOR
		} else if cell_active(c, cell) {
			fill = ACTIVE_COLOR
		}
		quads[n] = {bounds = cell_face(layout, cell), clip = req.clip, rgba = fill}
		n += 1
		if color, chip := chip_color(cell); chip {
			inset := controls.CANVAS_SWATCH_INSET
			quads[n] = {bounds = {r.x+inset,r.y+inset,max(r.width-2*inset,0),max(r.height-2*inset,0)}, clip = req.clip, rgba = color}
			n += 1
		}
	}
	gpu.emit_quads(req.renderer, enc, req.logical, req.pixels, quads[:n], nil)
	for cell in Canvas_Cell {
		r := cell_face(layout, cell)
		color := GLYPH_COLOR if cell_enabled(c, cell) else GLYPH_DISABLED
		if !draw_glyph(b, cell_label[cell], r, rp.rect_intersect(r, req.clip), color, enc, req) {return false}
	}
	return true
}
