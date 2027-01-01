#+build darwin
#+test
package rich_editor_canvas_consumer

// Editable canvas controls through the public panel only: hand-authored wire bytes, real
// coordinate sequences, export and reload, and offscreen Metal readback. Cell positions, camera
// arithmetic and pixel positions are stated here from the fixture dimensions. No production
// hit, projection or toolbar helper is used.

import "core:math"
import "core:strings"
import "core:testing"
import NS "core:sys/darwin/Foundation"
import re "../../odin/rich_editor"
import codec "../../odin/rich_codec"
import rp "../../odin/rich_paint"
import d "../../odin/drawing"
import typography "../../odin/typography"
import rf "../../vendor/gekko/gputest/frame"
import gt "../../vendor/gekko/gputest"
import gpu "../../vendor/gekko/gpu"
import gtext "../../vendor/gekko/text"
import window "../../vendor/gekko/window"

PEN_WIRE :: `{"format":"emaki-doc-v1","docFormat":"rich","language":null,"text":"￼","spans":[],"blocks":[],"elements":[{"anchor":0,"display":"block","id":1,"media":{"canvasId":5,"kind":"canvas","title":"Plan"},"metrics":{"ascent":200,"height":200,"width":320}}],"canvases":[{"camera":{"panX":0,"panY":0,"zoom":1},"id":5,"shapes":[],"title":"Plan"}]}`

ALIAS_WIRE :: `{"format":"emaki-doc-v1","docFormat":"rich","language":null,"text":"￼\n￼\n￼\n￼","spans":[],"blocks":[],"elements":[{"anchor":0,"display":"block","id":1,"media":{"canvasId":5,"kind":"canvas","title":"A"},"metrics":{"ascent":200,"height":200,"width":320}},{"anchor":4,"display":"block","id":2,"media":{"canvasId":5,"kind":"canvas","title":"B"},"metrics":{"ascent":120,"height":120,"width":240}},{"anchor":8,"display":"block","id":3,"media":{"canvasId":7,"kind":"canvas","title":"Neighbor"},"metrics":{"ascent":100,"height":100,"width":200}},{"anchor":12,"display":"block","id":4,"media":{"canvasId":8,"kind":"canvas","title":"Other"},"metrics":{"ascent":100,"height":100,"width":200}}],"canvases":[{"camera":{"panX":0,"panY":0,"zoom":1},"id":5,"shapes":[{"fill":null,"id":1,"kind":{"a":{"x":0,"y":0},"b":{"x":1,"y":0},"kind":"line"},"stroke":{"a":1,"b":0,"g":0,"r":1},"strokeWidth":1}],"title":"First"},{"camera":{"panX":0,"panY":0,"zoom":1},"id":5,"shapes":[{"fill":null,"id":1,"kind":{"a":{"x":0,"y":1},"b":{"x":1,"y":1},"kind":"line"},"stroke":{"a":1,"b":0,"g":0,"r":1},"strokeWidth":1}],"title":"Second"},{"camera":{"panX":0,"panY":0,"zoom":1},"id":99,"shapes":[],"title":"Unreferenced"}]}`

// Camera pan (5,-3) zoom 2: world (25,17) is slot-local (40,40).
PIXEL_WIRE :: `{"format":"emaki-doc-v1","docFormat":"rich","language":null,"text":"￼\n￼","spans":[],"blocks":[],"elements":[{"anchor":0,"display":"block","id":1,"media":{"canvasId":5,"kind":"canvas","title":"A"},"metrics":{"ascent":200,"height":200,"width":320}},{"anchor":4,"display":"block","id":2,"media":{"canvasId":5,"kind":"canvas","title":"B"},"metrics":{"ascent":200,"height":200,"width":320}}],"canvases":[{"camera":{"panX":5,"panY":-3,"zoom":2},"id":5,"shapes":[{"fill":null,"id":1,"kind":{"a":{"x":25,"y":17},"b":{"x":85,"y":47},"kind":"rect"},"stroke":{"a":1,"b":0,"g":0,"r":1},"strokeWidth":2}],"title":"Pixels"}]}`

Session :: struct {
	p:       re.Panel,
	blocks:  re.Blocks,
	style:   re.Style,
	box:     gpu.Rect,
	clip:    gpu.Rect,
	logical: [2]f64,
	scale:   f64,
}

viewport :: proc(s: ^Session, focused := true) -> re.Viewport {
	metrics := window.Metrics {
		width = s.logical.x, height = s.logical.y, scale = s.scale,
		pixel_w = int(s.logical.x * s.scale), pixel_h = int(s.logical.y * s.scale), revision = 1,
	}
	return {bounds = s.box, clip = s.clip, metrics = metrics, focused = focused}
}

// The source buffer is overwritten after the load: nothing may borrow it.
open :: proc(t: ^testing.T, s: ^Session, wire: string, box, clip: gpu.Rect, logical: [2]f64, scale := 1.0) -> bool {
	font, status := typography.named_font("Helvetica")
	if !testing.expect_value(t, status, typography.Status.Ok) {return false}
	s.style = {
		font = {size = 16, weight = 400, line_height = 20, family = font}, font_key = 1, wrap = true,
		cursor = .Bar, foreground = {0, 0, 0, 1}, caret = {0, 0, 0, 1}, composition = {0.2, 0.2, 0.9, 1},
	}
	s.box, s.clip, s.logical, s.scale = box, clip, logical, scale
	if !testing.expect_value(t, re.init(&s.p, "", nil, s.style), re.Error.None) {return false}
	if !testing.expect_value(t, re.configure(&s.p, viewport(s), s.style).err, re.Error.None) {return false}
	source := strings.clone(wire)
	defer delete(source)
	if !testing.expect_value(t, re.load_document(&s.p, source), re.Error.None) {return false}
	for i in 0 ..< len(source) {raw_data(source)[i] = 'x'}
	if !testing.expect_value(t, re.attach_blocks(&s.p, &s.blocks, {}), re.Error.None) {return false}
	return testing.expect_value(t, re.layout(&s.p), re.Error.None)
}

shut :: proc(t: ^testing.T, s: ^Session) {
	testing.expect_value(t, re.close_blocks(&s.p), re.Error.None)
	testing.expect_value(t, re.destroy(&s.p), re.Error.None)
}

slot_of :: proc(s: ^Session, element: u64) -> gpu.Rect {
	_ = re.layout(&s.p)
	v, ok := re.view(&s.p)
	if ok {
		for raw in v.raw_media {
			if raw.id == element {
				return {s.box.x + f64(raw.rect.x), s.box.y + f64(raw.rect.y), f64(raw.rect.w), f64(raw.rect.h)}
			}
		}
	}
	return {-1000, -1000, 0, 0}
}

// A slot-local point of the anchor.
local :: proc(s: ^Session, element: u64, x, y: f64) -> [2]f64 {
	r := slot_of(s, element)
	return {r.x + x, r.y + y}
}

// Eight equal columns and two 22 point rows in the bottom 44 points of the slot.
cell :: proc(s: ^Session, element: u64, index: int) -> [2]f64 {
	r := slot_of(s, element)
	width := r.width / 8
	return {r.x + f64(index % 8) * width + width / 2, r.y + r.height - 44 + f64(index / 8) * 22 + 11}
}

SELECT :: 0
PEN :: 1
RECT :: 2
ELLIPSE :: 3
LINE :: 4
ARROW :: 5
PAN :: 6
CYAN :: 7
GREEN :: 8
RED :: 9
THIN :: 10
THICK :: 11
UNDO :: 12
REDO :: 13
ZOOM_OUT :: 14
ZOOM_IN :: 15

send :: proc(s: ^Session, kind: re.Kind, pt: [2]f64) -> re.Result {
	_ = re.layout(&s.p)
	return re.dispatch(&s.p, {kind = kind, x = pt.x, y = pt.y})
}

click :: proc(s: ^Session, element: u64, index: int) -> re.Result {
	pt := cell(s, element, index)
	send(s, .Down, pt)
	return send(s, .Up, pt)
}

// Press one cell and release over another.
slide :: proc(s: ^Session, from_element: u64, from: int, to_element: u64, to: int) -> re.Result {
	start, end := cell(s, from_element, from), cell(s, to_element, to)
	send(s, .Down, start)
	return send(s, .Up, end)
}

drag :: proc(s: ^Session, element: u64, from, to: [2]f64) -> re.Result {
	start, end := local(s, element, from.x, from.y), local(s, element, to.x, to.y)
	send(s, .Down, start)
	send(s, .Drag, end)
	return send(s, .Up, end)
}

wheel :: proc(s: ^Session, element: u64, dy: f64, precise := false, mods: window.Modifiers = {}) -> re.Result {
	pt := local(s, element, 100, 40)
	return re.dispatch(&s.p, {kind = .Scroll, x = pt.x, y = pt.y, dy = dy, precise = precise, mods = mods})
}

export_bytes :: proc(t: ^testing.T, s: ^Session) -> string {
	dst: codec.Encoded
	if !testing.expect_value(t, re.save_document(&s.p, &dst), re.Error.None) {return ""}
	defer codec.encoded_destroy(&dst)
	return strings.clone(string(dst.bytes), context.temp_allocator)
}

decoded :: proc(t: ^testing.T, s: ^Session, env: ^codec.Doc_Envelope) -> []d.Canvas_Doc {
	e := codec.decode(env, export_bytes(t, s))
	if !testing.expect_value(t, e.code, codec.Error.None) {return nil}
	return codec.view(env).canvases
}

// The first canvas row's shape count, its last shape and its camera. Points are copied out.
Latest :: struct {
	count:  int,
	shape:  d.Shape,
	camera: d.Canvas_Camera,
}

latest :: proc(t: ^testing.T, s: ^Session) -> (out: Latest) {
	env: codec.Doc_Envelope
	defer codec.destroy(&env)
	rows := decoded(t, s, &env)
	if !testing.expect(t, len(rows) > 0) {return}
	items := d.shapes(&rows[0])
	out.count, out.camera = len(items), rows[0].camera
	if len(items) == 0 {return}
	out.shape = items[len(items) - 1]
	if path, ok := out.shape.kind.(d.Freehand); ok {
		points := make([]d.Pt, len(path.points), context.temp_allocator)
		copy(points, path.points)
		out.shape.kind = d.Freehand{points}
	}
	return
}

near :: proc(a, b: f32) -> bool {
	return abs(a - b) < 0.001
}

rgb :: proc(r, g, b: u8) -> d.Rgba {
	return {f32(r) / 255, f32(g) / 255, f32(b) / 255, 1}
}

// The text area is as wide as the stored 320 point metrics.
BOX :: gpu.Rect{40, 32, 320, 240}

@(test)
public_toolbar_controls_draw_and_publish_only_changes :: proc(t: ^testing.T) {
	s: Session
	if !open(t, &s, PEN_WIRE, BOX, BOX, {400, 300}) {return}
	defer shut(t, &s)
	r := slot_of(&s, 1)
	if !testing.expect_value(t, [2]f64{r.width, r.height}, [2]f64{320, 200}) {return}
	base := export_bytes(t, &s)

	// Disabled history and tool choice publish nothing.
	down := send(&s, .Down, cell(&s, 1, UNDO))
	up := send(&s, .Up, cell(&s, 1, UNDO))
	testing.expect(t, down.handled && !down.changed && !up.changed)
	chosen := click(&s, 1, RECT)
	testing.expect(t, chosen.handled && chosen.redraw && !chosen.changed && !chosen.selection_changed)
	testing.expect_value(t, export_bytes(t, &s), base)

	send(&s, .Down, local(&s, 1, 20, 20))
	moved := send(&s, .Drag, local(&s, 1, 60, 50))
	testing.expect(t, moved.redraw && !moved.changed && !moved.selection_changed)
	testing.expect_value(t, export_bytes(t, &s), base)
	testing.expect(t, send(&s, .Up, local(&s, 1, 60, 50)).changed)
	last := latest(t, &s)
	testing.expect_value(t, last.count, 1)
	rect, is_rect := last.shape.kind.(d.Rect)
	testing.expect(t, is_rect && rect.a == d.Pt{20, 20} && rect.b == d.Pt{60, 50})
	testing.expect(t, last.shape.fill.present && last.shape.fill.value.a == 0.18)
	testing.expect_value(t, last.shape.stroke, rgb(136, 192, 208))
	testing.expect_value(t, last.shape.stroke_width, 2.5)

	click(&s, 1, ELLIPSE)
	testing.expect(t, drag(&s, 1, {90, 20}, {70, 60}).changed)
	last = latest(t, &s)
	oval, is_oval := last.shape.kind.(d.Ellipse)
	testing.expect(t, is_oval && oval.a == d.Pt{90, 20} && oval.b == d.Pt{70, 60} && last.shape.fill.present)
	testing.expect(t, !drag(&s, 1, {20, 70}, {20, 90}).changed) // one dimension only
	testing.expect_value(t, latest(t, &s).count, 2)

	click(&s, 1, LINE)
	testing.expect(t, drag(&s, 1, {30, 30}, {30, 30}).changed)
	line, is_line := latest(t, &s).shape.kind.(d.Line)
	testing.expect(t, is_line && line.a == d.Pt{30, 30} && line.b == d.Pt{30, 30})
	click(&s, 1, ARROW)
	testing.expect(t, drag(&s, 1, {100, 80}, {50, 40}).changed)
	arrow, is_arrow := latest(t, &s).shape.kind.(d.Arrow)
	testing.expect(t, is_arrow && arrow.a == d.Pt{100, 80} && arrow.b == d.Pt{50, 40})

	click(&s, 1, PEN)
	send(&s, .Down, local(&s, 1, 10, 10))
	send(&s, .Drag, local(&s, 1, 20, 10))
	send(&s, .Drag, local(&s, 1, 20, 10))
	testing.expect(t, send(&s, .Up, local(&s, 1, 30, 15)).changed)
	last = latest(t, &s)
	path, is_path := last.shape.kind.(d.Freehand)
	if testing.expect(t, is_path && len(path.points) == 4) {
		for point, i in ([]d.Pt{{10, 10}, {20, 10}, {20, 10}, {30, 15}}) {testing.expect_value(t, path.points[i], point)}
	}
	send(&s, .Down, local(&s, 1, 40, 40))
	testing.expect(t, !send(&s, .Up, local(&s, 1, 40, 40)).changed) // one sample
	testing.expect_value(t, latest(t, &s).count, 5)
	// The press owns the drag outside the slot.
	testing.expect(t, drag(&s, 1, {10, 100}, {10, 250}).changed)
	path, is_path = latest(t, &s).shape.kind.(d.Freehand)
	testing.expect(t, is_path && len(path.points) > 0 && path.points[len(path.points) - 1] == d.Pt{10, 250})

	// Release must be over the pressed cell.
	testing.expect(t, !slide(&s, 1, UNDO, 1, REDO).changed)
	testing.expect_value(t, latest(t, &s).count, 6)
	testing.expect(t, click(&s, 1, UNDO).changed)
	testing.expect_value(t, latest(t, &s).count, 5)
	testing.expect(t, click(&s, 1, REDO).changed)
	testing.expect_value(t, latest(t, &s).count, 6)
	testing.expect(t, !click(&s, 1, REDO).changed)
	slide(&s, 1, LINE, 1, RECT)
	testing.expect(t, drag(&s, 1, {110, 20}, {130, 40}).changed)
	_, still_pen := latest(t, &s).shape.kind.(d.Freehand)
	testing.expect(t, still_pen)

	for choice in ([]struct {index: int, color: d.Rgba}{{GREEN, rgb(163, 190, 140)}, {RED, rgb(191, 97, 106)}, {CYAN, rgb(136, 192, 208)}}) {
		testing.expect(t, !click(&s, 1, choice.index).changed)
		testing.expect(t, drag(&s, 1, {140, 20}, {160, 40}).changed)
		testing.expect_value(t, latest(t, &s).shape.stroke, choice.color)
	}
	for _ in 0 ..< 20 {click(&s, 1, THICK)}
	testing.expect(t, drag(&s, 1, {170, 20}, {190, 40}).changed)
	testing.expect_value(t, latest(t, &s).shape.stroke_width, 20)
	for _ in 0 ..< 25 {click(&s, 1, THIN)}
	testing.expect(t, drag(&s, 1, {200, 20}, {220, 40}).changed)
	testing.expect_value(t, latest(t, &s).shape.stroke_width, 1)

	// Right and bottom slot edges are outside.
	total := latest(t, &s).count
	for miss in ([][2]f64{{320, 20}, {20, 200}}) {
		send(&s, .Down, local(&s, 1, miss.x, miss.y))
		send(&s, .Drag, local(&s, 1, miss.x, miss.y))
		testing.expect(t, !send(&s, .Up, local(&s, 1, miss.x - 5, miss.y)).changed)
	}
	testing.expect_value(t, latest(t, &s).count, total)
	testing.expect_value(t, re.state(&s.p).scroll_y, 0)
}

@(test)
public_wheel_and_zoom_cells_clamp_without_scrolling :: proc(t: ^testing.T) {
	s: Session
	if !open(t, &s, PEN_WIRE, BOX, BOX, {400, 300}) {return}
	defer shut(t, &s)
	click(&s, 1, LINE)
	base := export_bytes(t, &s)
	zoom_after_stroke :: proc(t: ^testing.T, s: ^Session) -> f32 {
		testing.expect(t, drag(s, 1, {20, 20}, {60, 60}).changed)
		return latest(t, s).camera.zoom
	}

	zoomed := wheel(&s, 1, 1, true)
	testing.expect(t, zoomed.handled && zoomed.redraw && !zoomed.changed)
	testing.expect_value(t, export_bytes(t, &s), base) // navigation alone never exports
	testing.expect(t, near(zoom_after_stroke(t, &s), 1.2))
	line, ok := latest(t, &s).shape.kind.(d.Line)
	testing.expect(t, ok && near(line.a.x, 20 / 1.2) && near(line.b.y, 60 / 1.2))
	wheel(&s, 1, -1)
	testing.expect(t, near(zoom_after_stroke(t, &s), 1))
	wheel(&s, 1, 37) // one step whatever the magnitude
	testing.expect(t, near(zoom_after_stroke(t, &s), 1.2))

	zero := wheel(&s, 1, 0)
	testing.expect(t, zero.handled && !zero.redraw && zero.err == .None)
	testing.expect_value(t, wheel(&s, 1, math.nan_f64()).err, re.Error.Invalid)
	wheel(&s, 1, 1, false, {.Shift})
	testing.expect(t, near(zoom_after_stroke(t, &s), 1.2))
	// No zoom while a stroke is held.
	send(&s, .Down, local(&s, 1, 20, 20))
	testing.expect(t, wheel(&s, 1, 1).handled)
	testing.expect(t, send(&s, .Up, local(&s, 1, 60, 60)).changed)
	testing.expect(t, near(latest(t, &s).camera.zoom, 1.2))
	// Unfocused wheel is editor scrolling.
	testing.expect_value(t, re.configure(&s.p, viewport(&s, false), s.style).err, re.Error.None)
	_ = re.layout(&s.p)
	wheel(&s, 1, 1)
	testing.expect_value(t, re.configure(&s.p, viewport(&s), s.style).err, re.Error.None)
	testing.expect(t, near(zoom_after_stroke(t, &s), 1.2))

	for _ in 0 ..< 30 {wheel(&s, 1, 3)}
	testing.expect_value(t, zoom_after_stroke(t, &s), 4)
	for _ in 0 ..< 40 {wheel(&s, 1, -3)}
	testing.expect(t, near(zoom_after_stroke(t, &s), 0.2))
	testing.expect(t, !click(&s, 1, ZOOM_IN).changed)
	testing.expect(t, near(zoom_after_stroke(t, &s), 0.4))
	click(&s, 1, ZOOM_OUT)
	click(&s, 1, ZOOM_OUT)
	testing.expect(t, near(zoom_after_stroke(t, &s), 0.2))
	testing.expect_value(t, latest(t, &s).camera.pan_x, 0)
	testing.expect_value(t, re.state(&s.p).scroll_y, 0)
}

@(test)
public_export_keeps_the_camera_of_the_last_change :: proc(t: ^testing.T) {
	s: Session
	if !open(t, &s, PEN_WIRE, BOX, BOX, {400, 300}) {return}
	defer shut(t, &s)
	base := export_bytes(t, &s)

	click(&s, 1, PAN)
	testing.expect(t, !drag(&s, 1, {100, 100}, {120, 90}).changed)
	testing.expect_value(t, export_bytes(t, &s), base)
	click(&s, 1, PAN) // toggle off
	click(&s, 1, LINE)
	send(&s, .Down, local(&s, 1, 10, 10))
	send(&s, .Drag, local(&s, 1, 40, 20))
	testing.expect_value(t, export_bytes(t, &s), base) // preview is private
	testing.expect(t, re.dispatch(&s.p, {kind = .Cancel}).handled)
	testing.expect(t, !send(&s, .Up, local(&s, 1, 40, 20)).changed)
	testing.expect_value(t, export_bytes(t, &s), base)
	testing.expect(t, drag(&s, 1, {10, 10}, {40, 20}).changed)
	first := export_bytes(t, &s)
	last := latest(t, &s)
	testing.expect_value(t, last.camera, d.Canvas_Camera{-20, 10, 1})
	line, ok := last.shape.kind.(d.Line)
	testing.expect(t, ok && line.a == d.Pt{-10, 20} && line.b == d.Pt{20, 30})

	// Navigation after a change stays private until the next change.
	click(&s, 1, PAN)
	drag(&s, 1, {100, 100}, {110, 100})
	wheel(&s, 1, 1)
	click(&s, 1, GREEN)
	testing.expect_value(t, export_bytes(t, &s), first)
	click(&s, 1, LINE) // choosing a tool leaves pan mode
	testing.expect(t, drag(&s, 1, {24, 24}, {48, 48}).changed)
	last = latest(t, &s)
	testing.expect(t, near(last.camera.pan_x, -30) && near(last.camera.pan_y, 10) && near(last.camera.zoom, 1.2))
	line, ok = last.shape.kind.(d.Line)
	testing.expect(t, ok && near(line.a.x, -10) && near(line.a.y, 30) && near(line.b.x, 10) && near(line.b.y, 50))
	second := export_bytes(t, &s)

	testing.expect(t, click(&s, 1, UNDO).changed)
	testing.expect_value(t, latest(t, &s).count, 1)
	testing.expect(t, click(&s, 1, REDO).changed)
	testing.expect_value(t, export_bytes(t, &s), second)

	// Deleting the anchor drops the row. Rich undo restores the retained drawing.
	re.dispatch(&s.p, {kind = .Select, target = {present = true, value = {0, 1}}})
	testing.expect(t, re.dispatch(&s.p, {kind = .Key, key = "backspace"}).changed)
	env: codec.Doc_Envelope
	testing.expect_value(t, len(decoded(t, &s, &env)), 0)
	codec.destroy(&env)
	testing.expect(t, re.dispatch(&s.p, {kind = .Key, key = "z", mods = {.Command}}).changed)
	testing.expect_value(t, export_bytes(t, &s), second)

	// A refused save keeps the destination, a failed load keeps the document.
	dst: codec.Encoded
	testing.expect_value(t, re.save_document(&s.p, &dst), re.Error.None)
	defer codec.encoded_destroy(&dst)
	re.dispatch(&s.p, {kind = .Mark, text = "x"})
	testing.expect_value(t, re.save_document(&s.p, &dst), re.Error.Busy)
	testing.expect_value(t, string(dst.bytes), second)
	re.dispatch(&s.p, {kind = .Cancel})
	testing.expect(t, re.load_document(&s.p, "{") != .None)
	testing.expect_value(t, export_bytes(t, &s), second)

	fresh: Session
	if !open(t, &fresh, second, BOX, BOX, {400, 300}) {return}
	defer shut(t, &fresh)
	testing.expect_value(t, export_bytes(t, &fresh), second)
	testing.expect(t, drag(&fresh, 1, {10, 10}, {30, 30}).changed)
	last = latest(t, &fresh)
	_, pen := last.shape.kind.(d.Freehand)
	testing.expect(t, pen && last.count == 3)
	testing.expect_value(t, last.shape.stroke, rgb(136, 192, 208))
	testing.expect_value(t, last.shape.stroke_width, 2.5)
}

@(test)
public_release_on_the_other_anchor_activates_nothing :: proc(t: ^testing.T) {
	s: Session
	box := gpu.Rect{10, 20, 360, 720}
	if !open(t, &s, ALIAS_WIRE, box, box, {400, 800}) {return}
	defer shut(t, &s)
	// Both anchors take the text width and keep their own heights and stored metrics.
	a, b := slot_of(&s, 1), slot_of(&s, 2)
	testing.expect_value(t, [4]f64{a.width, a.height, b.width, b.height}, [4]f64{360, 200, 360, 120})
	{
		env: codec.Doc_Envelope
		defer codec.destroy(&env)
		decoded(t, &s, &env)
		items := codec.view(&env).elements
		if !testing.expect_value(t, len(items), 4) {return}
		first, other := items[0].metrics, items[1].metrics
		testing.expect_value(t, [4]f32{first.width, first.height, other.width, other.height}, [4]f32{320, 200, 240, 120})
	}
	testing.expect(t, drag(&s, 1, {10, 10}, {40, 40}).changed)
	after := export_bytes(t, &s)

	testing.expect(t, !slide(&s, 1, UNDO, 2, UNDO).changed)
	testing.expect(t, !slide(&s, 2, UNDO, 1, UNDO).changed)
	slide(&s, 1, RECT, 2, RECT)
	testing.expect_value(t, export_bytes(t, &s), after)
	testing.expect(t, click(&s, 2, UNDO).changed) // the valid control
	{
		env: codec.Doc_Envelope
		defer codec.destroy(&env)
		rows := decoded(t, &s, &env)
		testing.expect(t, len(rows) > 0 && len(d.shapes(&rows[0])) == 1)
	}
	testing.expect(t, drag(&s, 2, {10, 10}, {40, 40}).changed)
	{
		env: codec.Doc_Envelope
		defer codec.destroy(&env)
		rows := decoded(t, &s, &env)
		if testing.expect_value(t, len(rows), 2) {
			items := d.shapes(&rows[0])
			_, pen := items[len(items) - 1].kind.(d.Freehand)
			testing.expect(t, pen && len(items) == 2) // the slid Rect cell chose nothing
		}
	}

	// Missing rows are appended once, in first-change order, after the pool.
	testing.expect(t, drag(&s, 4, {10, 10}, {40, 30}).changed)
	testing.expect(t, drag(&s, 3, {10, 10}, {40, 30}).changed)
	testing.expect(t, drag(&s, 4, {50, 10}, {70, 30}).changed)
	env: codec.Doc_Envelope
	defer codec.destroy(&env)
	rows := decoded(t, &s, &env)
	if !testing.expect_value(t, len(rows), 4) {return}
	titles := [4]string{"First", "Second", "Other", "Neighbor"}
	ids := [4]u64{5, 5, 8, 7}
	counts := [4]int{2, 1, 2, 1}
	for &row, i in rows {
		testing.expect_value(t, row.title, titles[i])
		testing.expect_value(t, row.id, ids[i])
		testing.expect_value(t, len(d.shapes(&row)), counts[i])
	}
	second := d.shapes(&rows[1])[0]
	kept, ok := second.kind.(d.Line)
	testing.expect(t, ok && kept.a == d.Pt{0, 1} && kept.b == d.Pt{1, 1})

	// Each original display size, in its own viewport.
	for size in ([]struct {element: u64, width, height: f64}{{1, 320, 200}, {2, 240, 120}}) {
		s.box.width, s.clip.width = size.width, size.width
		testing.expect_value(t, re.configure(&s.p, viewport(&s), s.style).err, re.Error.None)
		r := slot_of(&s, size.element)
		testing.expect_value(t, [2]f64{r.width, r.height}, [2]f64{size.width, size.height})
		testing.expect(t, drag(&s, size.element, {10, 10}, {40, 40}).changed)
		testing.expect(t, click(&s, size.element, UNDO).changed)
		testing.expect(t, click(&s, size.element, REDO).changed)
	}
}

// Stored metrics are 320 wide but the slot is 360 wide, so cells are 45 points. A 40 point
// column layout would put the center of Undo over Redo.
@(test)
public_toolbar_hits_follow_the_displayed_width :: proc(t: ^testing.T) {
	s: Session
	box := gpu.Rect{40, 32, 360, 240}
	if !open(t, &s, PEN_WIRE, box, box, {420, 300}) {return}
	defer shut(t, &s)
	r := slot_of(&s, 1)
	if !testing.expect_value(t, [2]f64{r.width, r.height}, [2]f64{360, 200}) {return}
	at :: proc(s: ^Session, x, y: f64) -> re.Result {
		pt := local(s, 1, x, y)
		send(s, .Down, pt)
		return send(s, .Up, pt)
	}

	testing.expect(t, drag(&s, 1, {20, 20}, {60, 50}).changed)
	first := latest(t, &s)
	testing.expect_value(t, first.count, 1)
	testing.expect(t, click(&s, 1, UNDO).changed)
	testing.expect_value(t, latest(t, &s).count, 0)
	testing.expect(t, click(&s, 1, REDO).changed)
	testing.expect_value(t, latest(t, &s).count, 1)

	// The width control beside Undo changes the next stroke and draws nothing itself.
	testing.expect(t, !click(&s, 1, THICK).changed)
	testing.expect_value(t, latest(t, &s).count, 1)
	testing.expect(t, drag(&s, 1, {80, 20}, {120, 50}).changed)
	thick := latest(t, &s)
	testing.expect_value(t, thick.count, 2)
	testing.expect(t, thick.shape.stroke_width > first.shape.stroke_width)

	// The Undo cell begins at x 180 and its painted face begins at x 181.
	testing.expect(t, !at(&s, 179.5, 189).changed)
	testing.expect(t, !at(&s, 180, 189).changed)
	testing.expect(t, at(&s, 181, 189).changed)
	testing.expect_value(t, latest(t, &s).count, 1)
	testing.expect(t, !drag(&s, 1, {40, 156}, {80, 100}).changed)
	testing.expect(t, drag(&s, 1, {40, 155.5}, {80, 155.5}).changed)
	testing.expect_value(t, latest(t, &s).count, 2)

	// Only the unclipped part of a cell can be hit.
	s.clip.width = 190
	testing.expect_value(t, re.configure(&s.p, viewport(&s), s.style).err, re.Error.None)
	testing.expect(t, !click(&s, 1, UNDO).changed)
	testing.expect_value(t, latest(t, &s).count, 2)
	testing.expect(t, at(&s, 185, 189).changed)
	testing.expect_value(t, latest(t, &s).count, 1)
}

// ---------------------------------------------------------------------------
// Offscreen Metal

Native :: struct {
	fixture: gt.Fixture,
	text:    gtext.Painter,
	painter: rp.Painter,
}

native_open :: proc(t: ^testing.T, n: ^Native) -> bool {
	if !testing.expect_value(t, gt.init(&n.fixture), gt.Status.Ok) {return false}
	if !testing.expect(t, gtext.painter_init(&n.text, gt.renderer(&n.fixture)) == .None) {return false}
	return testing.expect_value(t, rp.painter_init(&n.painter, gt.renderer(&n.fixture), &n.text, context.allocator), rp.Error.None)
}

native_shut :: proc(t: ^testing.T, n: ^Native) {
	testing.expect_value(t, rp.painter_destroy(&n.painter), rp.Error.None)
	gtext.painter_destroy(&n.text)
	testing.expect_value(t, gt.destroy(&n.fixture), gt.Status.Ok)
}

Image :: struct {
	w, h:  int,
	scale: f64,
	px:    []u8, // RGBA
}

shot :: proc(t: ^testing.T, n: ^Native, s: ^Session) -> (img: Image, ok: bool) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	if !testing.expect_value(t, re.layout(&s.p), re.Error.None) {return}
	capture: rf.Frame
	pixels := [2]int{int(s.logical.x * s.scale), int(s.logical.y * s.scale)}
	if !testing.expect_value(t, rf.begin(&capture, &n.fixture, pixels), gt.Status.Ok) {return}
	defer rf.release(&capture)
	frame, _, err := re.encode_frame(&s.p, &n.painter, capture.cmd, capture.pass, s.logical, {})
	if !testing.expect_value(t, err, re.Error.None) {return}
	token, serr := rp.submit(&n.painter, frame)
	if !testing.expect_value(t, serr, rp.Error.None) {return}
	status := rf.finish(&capture, true)
	testing.expect_value(t, rp.complete(&n.painter, token), rp.Error.None)
	re.retire_block_frame(&s.p, frame)
	if !testing.expect_value(t, status, gt.Status.Ok) {return}
	bytes, read := gt.take_bgra(&capture.work, context.temp_allocator)
	if !testing.expect_value(t, read, gt.Status.Ok) {return}
	for i := 0; i < len(bytes); i += 4 {bytes[i], bytes[i + 2] = bytes[i + 2], bytes[i]}
	return {w = pixels.x, h = pixels.y, scale = s.scale, px = bytes}, true
}

// The pixel holding a logical point.
sample :: proc(img: Image, x, y: f64) -> [3]int {
	o := 4 * (int(y * img.scale) * img.w + int(x * img.scale))
	return {int(img.px[o]), int(img.px[o + 1]), int(img.px[o + 2])}
}

count :: proc(img: Image, r: gpu.Rect, pred: proc(p: [3]int) -> bool) -> (n: int) {
	for y in int(r.y * img.scale) ..< int((r.y + r.height) * img.scale) {
		for x in int(r.x * img.scale) ..< int((r.x + r.width) * img.scale) {
			o := 4 * (y * img.w + x)
			if pred({int(img.px[o]), int(img.px[o + 1]), int(img.px[o + 2])}) {n += 1}
		}
	}
	return
}

is_red :: proc(p: [3]int) -> bool {return p[0] > 220 && p[1] < 60 && p[2] < 60}
is_blue :: proc(p: [3]int) -> bool {return p[2] - p[0] > 25}
is_dark :: proc(p: [3]int) -> bool {return p[0] < 150 && p[1] < 150 && p[2] < 160}
is_yellow :: proc(p: [3]int) -> bool {return p[0] > 200 && p[1] > 170 && p[0] - p[2] > 60}

close_to :: proc(p, want: [3]int) -> bool {
	return abs(p[0] - want[0]) <= 3 && abs(p[1] - want[1]) <= 3 && abs(p[2] - want[2]) <= 3
}

PIXEL_BOX :: gpu.Rect{40, 32, 320, 460}
PIXEL_CLIP :: gpu.Rect{60, 44, 320, 448}

// The stored rectangle spans slot-local (40,40) to (160,100) in every alias.
expect_stored_rect :: proc(t: ^testing.T, img: Image, slot: gpu.Rect) {
	testing.expect(t, is_red(sample(img, slot.x + 40, slot.y + 40)))
	testing.expect(t, is_red(sample(img, slot.x + 100, slot.y + 40)))
	testing.expect(t, is_red(sample(img, slot.x + 40, slot.y + 70)))
	testing.expect(t, is_red(sample(img, slot.x + 160, slot.y + 100)))
	testing.expect(t, !is_red(sample(img, slot.x + 100, slot.y + 70)))
}

pixels_at :: proc(t: ^testing.T, n: ^Native, scale: f64) {
	s: Session
	if !open(t, &s, PIXEL_WIRE, PIXEL_BOX, PIXEL_CLIP, {400, 520}, scale) {return}
	defer shut(t, &s)
	a, b := slot_of(&s, 1), slot_of(&s, 2)
	testing.expect_value(t, [2]f64{a.x, a.y}, [2]f64{40, 32})
	img, ok := shot(t, n, &s)
	if !ok {return}
	expect_stored_rect(t, img, a)
	expect_stored_rect(t, img, b) // the painted sibling
	testing.expect(t, is_red(sample(img, 80, 72))) // world (25,17), device pixel (120,108) at 1.5

	// Nothing outside the clip changes.
	background := [3]int{247, 247, 250}
	outside := 0
	for y in 0 ..< img.h {
		for x in 0 ..< img.w {
			if f64(x) >= 60 * scale && f64(y) >= 44 * scale {continue}
			o := 4 * (y * img.w + x)
			p := [3]int{int(img.px[o]), int(img.px[o + 1]), int(img.px[o + 2])}
			if !close_to(p, background) {outside += 1}
		}
	}
	testing.expect_value(t, outside, 0)

	// Toolbar: glyphs, the active Pen and cyan cells and the three color chips.
	bar := a.y + 156
	testing.expect(t, count(img, {a.x + 42, bar + 2, 36, 18}, is_blue) > 100)
	testing.expect_value(t, count(img, {a.x + 82, bar + 2, 36, 18}, is_blue), 0)
	testing.expect(t, count(img, {a.x + 160, bar, 40, 22}, is_dark) > 3)
	testing.expect(t, close_to(sample(img, a.x + 300, bar + 11), {136, 192, 208}))
	testing.expect(t, close_to(sample(img, a.x + 28, bar + 33), {163, 190, 140}))
	testing.expect(t, close_to(sample(img, a.x + 60, bar + 33), {191, 97, 106}))

	// Preview, committed stroke and its alias.
	stroke := gpu.Rect{110, 148, 60, 5}
	testing.expect_value(t, count(img, stroke, is_blue), 0)
	send(&s, .Down, {100, 150})
	send(&s, .Drag, {180, 150})
	preview, pok := shot(t, n, &s)
	if !pok {return}
	testing.expect(t, count(preview, stroke, is_blue) > 40)
	testing.expect(t, send(&s, .Up, {180, 150}).changed)
	committed, cok := shot(t, n, &s)
	if !cok {return}
	testing.expect(t, count(committed, stroke, is_blue) > 40)
	alias := gpu.Rect{stroke.x, stroke.y - a.y + b.y, stroke.width, stroke.height}
	testing.expect(t, count(committed, alias, is_blue) > 40)

	saved := export_bytes(t, &s)
	{
		fresh: Session
		if !open(t, &fresh, saved, PIXEL_BOX, PIXEL_CLIP, {400, 520}, scale) {return}
		defer shut(t, &fresh)
		reopened, rok := shot(t, n, &fresh)
		if !rok {return}
		expect_stored_rect(t, reopened, slot_of(&fresh, 1))
		testing.expect(t, count(reopened, stroke, is_blue) > 40)
	}

	// Selection outline, four world units above the rectangle.
	outline := gpu.Rect{130, 62, 20, 4}
	testing.expect_value(t, count(committed, outline, is_yellow), 0)
	choose := gpu.Rect{a.x + 30, bar + 11, 0, 0}
	send(&s, .Down, {choose.x, choose.y})
	send(&s, .Up, {choose.x, choose.y})
	send(&s, .Down, {140, 102})
	selected, sok := shot(t, n, &s)
	if !sok {return}
	testing.expect(t, count(selected, outline, is_yellow) > 5)

	testing.expect(t, click(&s, 1, UNDO).changed)
	undone, uok := shot(t, n, &s)
	if !uok {return}
	testing.expect_value(t, count(undone, stroke, is_blue), 0)
	testing.expect(t, is_red(sample(undone, 140, 72)))
}

@(test)
public_offscreen_pixels_at_whole_and_fractional_scale :: proc(t: ^testing.T) {
	n: Native
	if !native_open(t, &n) {return}
	defer native_shut(t, &n)
	pixels_at(t, &n, 1)
	pixels_at(t, &n, 1.5)
}
