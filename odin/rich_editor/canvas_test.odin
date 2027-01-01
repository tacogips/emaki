#+build darwin
#+test
package rich_editor

// Private canvas authority, interruption, retirement, the window pointer and scroll hooks and
// the replay of canvas.qnt. Coordinates are stated from the published slot: eight equal
// columns and two 22 point rows in its bottom 44 points. Public behaviour and pixels are
// covered by tests/rich_editor.

import "core:encoding/json"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import ink "../controls/inkcheck"
import NS "core:sys/darwin/Foundation"
import codec "../rich_codec"
import rp "../rich_paint"
import d "../drawing"
import di "../drawing_input"
import rf "../../vendor/gekko/gputest/frame"
import gt "../../vendor/gekko/gputest"
import window "../../vendor/gekko/window"
import gpu "../../vendor/gekko/gpu"

@(private = "file")
TWO_ANCHORS :: `{"format":"emaki-doc-v1","docFormat":"rich","language":null,"text":"￼\n￼","spans":[],"blocks":[],"elements":[{"anchor":0,"display":"block","id":1,"media":{"canvasId":5,"kind":"canvas","title":"A"},"metrics":{"ascent":200,"height":200,"width":320}},{"anchor":4,"display":"block","id":2,"media":{"canvasId":5,"kind":"canvas","title":"B"},"metrics":{"ascent":200,"height":200,"width":320}}],"canvases":[{"camera":{"panX":0,"panY":0,"zoom":1},"id":5,"shapes":[],"title":"Shared"}]}`

// The capture attachment matches the fixture metrics.
@(private = "file")
CANVAS_LOGICAL :: [2]f64{400, 500}

@(private = "file")
TALL_BOUNDS :: gpu.Rect{10, 20, 360, 460}

// Toolbar cells by row-major position, stated apart from the production enum.
@(private = "file")
AT_SELECT :: 0
@(private = "file")
AT_RECT :: 2
@(private = "file")
AT_PAN :: 6
@(private = "file")
AT_UNDO :: 12

@(private)
Canvas_Rig :: struct {
	f:      Fixture,
	blocks: Blocks,
}

@(private)
tall_viewport :: proc(scale := 1.0, focused := true) -> Viewport {
	box := TALL_BOUNDS
	return {bounds = box, clip = box, metrics = test_metrics(scale, CANVAS_LOGICAL.x, CANVAS_LOGICAL.y), focused = focused}
}

@(private)
canvas_setup :: proc(t: ^testing.T, r: ^Canvas_Rig, allocator := context.allocator) -> bool {
	if !fixture_init(t, &r.f, "", 1, true, allocator) {return false}
	if !testing.expect_value(t, configure(&r.f.p, tall_viewport(), r.f.style).err, Error.None) {return false}
	if !testing.expect_value(t, load_document(&r.f.p, TWO_ANCHORS), Error.None) {return false}
	if !testing.expect_value(t, attach_blocks(&r.f.p, &r.blocks, {}), Error.None) {return false}
	return testing.expect_value(t, layout(&r.f.p), Error.None)
}

@(private)
canvas_teardown :: proc(t: ^testing.T, r: ^Canvas_Rig) {
	testing.expect_value(t, close_blocks(&r.f.p), Error.None)
	fixture_destroy(t, &r.f)
}

@(private = "file")
begin_capture :: proc(t: ^testing.T, rig: ^Rig, work: ^rf.Frame, scale: f64) -> bool {
	pixels := [2]int{int(CANVAS_LOGICAL.x * scale), int(CANVAS_LOGICAL.y * scale)}
	return testing.expect_value(t, rf.begin(work, &rig.fixture, pixels), gt.Status.Ok)
}

// Window rectangle of the anchor with this element id.
@(private = "file")
slot_in :: proc(p: ^Panel, element: u64) -> gpu.Rect {
	_ = layout(p)
	v, ok := view(p)
	if ok {
		for raw in v.raw_media {
			if raw.id == element {
				return {TALL_BOUNDS.x + f64(raw.rect.x), TALL_BOUNDS.y + f64(raw.rect.y), f64(raw.rect.w), f64(raw.rect.h)}
			}
		}
	}
	return {-1000, -1000, 0, 0}
}

// Window point of a slot-local point.
@(private)
point_in :: proc(p: ^Panel, element: u64, x, y: f64) -> [2]f64 {
	r := slot_in(p, element)
	return {r.x + x, r.y + y}
}

// Center of a visible toolbar cell.
@(private = "file")
cell_point :: proc(p: ^Panel, element: u64, index: int) -> [2]f64 {
	r := slot_in(p, element)
	width := r.width / 8
	return {r.x + f64(index % 8) * width + width / 2, r.y + r.height - 44 + f64(index / 8) * 22 + 11}
}

@(private)
send :: proc(p: ^Panel, kind: Kind, pt: [2]f64) -> Result {
	_ = layout(p)
	return dispatch(p, {kind = kind, x = pt.x, y = pt.y})
}

@(private = "file")
click_cell :: proc(p: ^Panel, element: u64, index: int) -> Result {
	pt := cell_point(p, element, index)
	send(p, .Down, pt)
	return send(p, .Up, pt)
}

@(private = "file")
drag_body :: proc(p: ^Panel, element: u64, from, to: [2]f64) -> Result {
	send(p, .Down, point_in(p, element, from.x, from.y))
	send(p, .Drag, point_in(p, element, to.x, to.y))
	return send(p, .Up, point_in(p, element, to.x, to.y))
}

@(private = "file")
saved_bytes :: proc(t: ^testing.T, p: ^Panel) -> string {
	dst: codec.Encoded
	if !testing.expect_value(t, save_document(p, &dst), Error.None) {return ""}
	defer codec.encoded_destroy(&dst)
	return strings.clone(string(dst.bytes), context.temp_allocator)
}

@(private = "file")
shape_count :: proc(t: ^testing.T, p: ^Panel) -> int {
	env: codec.Doc_Envelope
	defer codec.destroy(&env)
	e := codec.decode(&env, saved_bytes(t, p))
	if !testing.expect_value(t, e.code, codec.Error.None) {return -1}
	rows := codec.view(&env).canvases
	if !testing.expect_value(t, len(rows), 1) {return -1}
	return len(d.shapes(&rows[0]))
}

@(private = "file")
previewing :: proc(b: ^Blocks) -> bool {
	_, has := di.preview(&canvas_block(b, 5).control)
	return has
}

@(test)
canvas_layout_reserves_the_bar_only_when_it_fits :: proc(t: ^testing.T) {
	full := canvas_layout({40, 32, 320, 200})
	testing.expect(t, full.has_bar)
	testing.expect_value(t, full.body, gpu.Rect{40, 32, 320, 156})
	testing.expect_value(t, cell_rect(full, .Cyan), gpu.Rect{320, 188, 40, 22})
	testing.expect_value(t, cell_rect(full, .Green), gpu.Rect{40, 210, 40, 22})
	testing.expect_value(t, canvas_layout({0, 0, 192, 64}).has_bar, true)
	for slot in ([]gpu.Rect{{3, 4, 191, 200}, {3, 4, 320, 63}}) {
		small := canvas_layout(slot)
		testing.expect(t, !small.has_bar)
		testing.expect_value(t, small.body, slot)
	}
	clip := gpu.Rect{0, 0, 400, 400}
	// Clicks must be inside the painted face, one point in from the cell.
	pen, on_pen := cell_at(full, clip, 81, 189)
	testing.expect(t, on_pen && pen == .Pen)
	first, on_first := cell_at(full, clip, 78.999, 208.999)
	testing.expect(t, on_first && first == .Select)
	_, pen_margin := cell_at(full, clip, 80, 188)
	_, first_margin := cell_at(full, clip, 79.999, 209.999)
	testing.expect(t, !pen_margin && !first_margin)
	_, right := cell_at(full, clip, 360, 200)
	_, bottom := cell_at(full, clip, 60, 232)
	_, clipped := cell_at(full, {60, 44, 100, 300}, 59, 200)
	testing.expect(t, !right && !bottom && !clipped)
}

// Each single-field difference from the held press is ignored without consuming it.
@(test)
canvas_stamp_mismatches_leave_the_held_press :: proc(t: ^testing.T) {
	r: Canvas_Rig
	if !canvas_setup(t, &r) {return}
	defer canvas_teardown(t, &r)
	p := &r.f.p
	from, to := point_in(p, 1, 20, 20), point_in(p, 1, 90, 60)
	send(p, .Down, from)
	send(p, .Drag, to)
	held := r.blocks.gesture.stamp
	testing.expect(t, gesture_live(p) && held.route == .Left && held.token != 0 && held.element == 1)
	wrong: [9]Canvas_Stamp
	for &stamp in wrong {stamp = held}
	wrong[0].attachment += 1
	wrong[1].document += 1
	wrong[2].layout += 1
	wrong[3].element = 2 // the other anchor of the same canvas
	wrong[4].canvas += 1
	wrong[5].press += 1
	wrong[6].token += 1
	wrong[7].route = .Middle
	wrong[8].cell = .Redo
	for stamp, i in wrong {
		published, changed, err := blocks_release(p, stamp, to.x, to.y)
		testing.expectf(t, !published && !changed && err == .None, "release field %d", i)
		moved, _ := blocks_drag(p, stamp, from.x, from.y)
		testing.expectf(t, !moved, "drag field %d", i)
		testing.expectf(t, gesture_live(p) && r.blocks.gesture.stamp == held && previewing(&r.blocks), "held press, field %d", i)
	}
	testing.expect(t, send(p, .Up, to).changed)
	testing.expect_value(t, shape_count(t, p), 1)
	published, _, _ := blocks_release(p, held, to.x, to.y)
	testing.expect(t, !published)
	testing.expect_value(t, shape_count(t, p), 1)
}

// A caller may hand the release the held storage itself, which consuming the press clears.
@(test)
canvas_release_snapshots_an_aliased_stamp :: proc(t: ^testing.T) {
	r: Canvas_Rig
	if !canvas_setup(t, &r) {return}
	defer canvas_teardown(t, &r)
	p := &r.f.p
	from, to := point_in(p, 1, 20, 20), point_in(p, 1, 90, 60)
	send(p, .Down, from)
	send(p, .Drag, to)
	published, changed, err := blocks_release(p, r.blocks.gesture.stamp, to.x, to.y)
	testing.expect(t, published && changed && err == .None)
	testing.expect(t, !gesture_live(p) && !previewing(&r.blocks))
	testing.expect_value(t, shape_count(t, p), 1)
}

// A dispatched Up ends the controller capture itself. The next press would cancel a leftover
// one and hide it, so the controller is inspected right after each Up.
@(test)
canvas_dispatched_release_ends_body_and_pan_captures :: proc(t: ^testing.T) {
	r: Canvas_Rig
	if !canvas_setup(t, &r) {return}
	defer canvas_teardown(t, &r)
	p := &r.f.p
	block := canvas_block(&r.blocks, 5)

	from, to := point_in(p, 1, 20, 20), point_in(p, 1, 90, 60)
	send(p, .Down, from)
	send(p, .Drag, to)
	testing.expect(t, di.state(&block.control).left != 0 && previewing(&r.blocks))
	testing.expect(t, send(p, .Up, to).changed)
	testing.expect(t, !gesture_live(p) && !previewing(&r.blocks))
	testing.expect_value(t, di.state(&block.control).left, 0)
	testing.expect(t, !send(p, .Up, to).changed)
	testing.expect_value(t, shape_count(t, p), 1)

	click_cell(p, 1, AT_PAN)
	drawn := strings.clone(saved_bytes(t, p))
	defer delete(drawn)
	from, to = point_in(p, 1, 100, 50), point_in(p, 1, 120, 40)
	send(p, .Down, from)
	send(p, .Drag, to)
	testing.expect(t, di.state(&block.control).middle != 0)
	up := send(p, .Up, to)
	testing.expect(t, up.handled && !up.changed && !gesture_live(p))
	testing.expect_value(t, di.state(&block.control).middle, 0)
	testing.expect_value(t, block.doc.camera, d.Canvas_Camera{-20, 10, 1})
	send(p, .Drag, point_in(p, 1, 200, 100))
	testing.expect_value(t, block.doc.camera, d.Canvas_Camera{-20, 10, 1})
	testing.expect_value(t, saved_bytes(t, p), drawn)
}

// The held stamp matches but its owner moved on without a cancel. Each owner guard is
// reached alone and must revoke instead of publishing.
@(test)
canvas_owner_guards_reject_a_matching_stale_stamp :: proc(t: ^testing.T) {
	r: Canvas_Rig
	if !canvas_setup(t, &r) {return}
	defer canvas_teardown(t, &r)
	p := &r.f.p
	clean := strings.clone(saved_bytes(t, p))
	defer delete(clean)
	for guard in 0 ..< 7 {
		from, to := point_in(p, 1, 20, 20), point_in(p, 1, 90, 60)
		send(p, .Down, from)
		send(p, .Drag, to)
		if !testing.expect(t, gesture_live(p) && previewing(&r.blocks)) {return}
		block := canvas_block(&r.blocks, 5)
		attachment, document, layout_gen := r.blocks.attachment, r.blocks.document, p.layout_gen
		switch guard {
		case 0: r.blocks.attachment += 1
		case 1: r.blocks.document += 1
		case 2: p.layout_gen += 1
		case 3: r.blocks.gesture.stamp.element = 99
		case 4: r.blocks.gesture.stamp.canvas = 99
		case 5: p.focused = false
		case 6:
			// A successor capture in the controller under the old press.
			_ = di.dispatch(&block.control, di.Cancel{})
			_ = di.dispatch(&block.control, di.Down{button = .Left, position = {f32(from.x), f32(from.y)}})
			_ = di.dispatch(&block.control, di.Move{capture = di.state(&block.control).left, position = {f32(to.x), f32(to.y)}})
		}
		stamp := r.blocks.gesture.stamp
		published, _, _ := blocks_release(p, stamp, to.x, to.y)
		testing.expectf(t, !published && !r.blocks.gesture.active, "guard %d", guard)
		r.blocks.attachment, r.blocks.document, p.layout_gen = attachment, document, layout_gen
		p.focused = true
		if guard == 4 {_ = di.dispatch(&block.control, di.Cancel{})}
		testing.expectf(t, saved_bytes(t, p) == clean, "guard %d changed the document", guard)
	}
}

@(test)
canvas_old_stamp_cannot_take_a_successor_with_the_same_token :: proc(t: ^testing.T) {
	r: Canvas_Rig
	if !canvas_setup(t, &r) {return}
	defer canvas_teardown(t, &r)
	p := &r.f.p
	bytes := strings.clone(saved_bytes(t, p))
	defer delete(bytes)
	send(p, .Down, point_in(p, 1, 20, 20))
	old := r.blocks.gesture.stamp
	testing.expect_value(t, load_document(p, bytes), Error.None)
	testing.expect(t, !gesture_live(p))
	send(p, .Down, point_in(p, 1, 20, 20))
	send(p, .Drag, point_in(p, 1, 80, 80))
	next := r.blocks.gesture.stamp
	testing.expect_value(t, next.token, old.token) // fresh controller, reused local token
	testing.expect(t, next.press > old.press && next.document > old.document)
	pt := point_in(p, 1, 80, 80)
	published, changed, _ := blocks_release(p, old, pt.x, pt.y)
	testing.expect(t, !published && !changed && r.blocks.gesture.stamp == next && previewing(&r.blocks))
	testing.expect(t, send(p, .Up, pt).changed)
	testing.expect_value(t, shape_count(t, p), 1)

	// Same-address reattachment advances the incarnation.
	first := next.attachment
	testing.expect_value(t, close_blocks(p), Error.None)
	testing.expect_value(t, attach_blocks(p, &r.blocks, {}), Error.None)
	testing.expect(t, r.blocks.attachment > first)
}

@(test)
canvas_exhausted_counters_reject_before_mutation :: proc(t: ^testing.T) {
	r: Canvas_Rig
	if !canvas_setup(t, &r) {return}
	defer canvas_teardown(t, &r)
	p := &r.f.p
	clean := strings.clone(saved_bytes(t, p))
	defer delete(clean)
	p.block_presses = max(u64)
	down := send(p, .Down, point_in(p, 1, 20, 20))
	testing.expect(t, down.handled && down.err == .Overflow && !gesture_live(p) && !previewing(&r.blocks))
	testing.expect_value(t, send(p, .Down, cell_point(p, 1, AT_RECT)).err, Error.Overflow)
	testing.expect_value(t, canvas_block(&r.blocks, 5).doc.tool, d.Draw_Tool.Pen)
	p.block_presses = 0

	r.blocks.document = max(u64)
	testing.expect_value(t, load_document(p, clean), Error.Overflow)
	testing.expect_value(t, r.blocks.document, max(u64))
	r.blocks.document = 1

	testing.expect_value(t, close_blocks(p), Error.None)
	p.block_attachments = max(u64)
	testing.expect_value(t, attach_blocks(p, &r.blocks, {}), Error.Overflow)
	testing.expect(t, r.blocks.self == nil && p.blocks == nil)
	p.block_attachments = 0
	testing.expect_value(t, attach_blocks(p, &r.blocks, {}), Error.None)
}

@(test)
canvas_select_takes_the_last_containing_box :: proc(t: ^testing.T) {
	r: Canvas_Rig
	if !canvas_setup(t, &r) {return}
	defer canvas_teardown(t, &r)
	p := &r.f.p
	click_cell(p, 1, AT_RECT)
	testing.expect(t, drag_body(p, 1, {20, 20}, {90, 90}).changed)
	testing.expect(t, drag_body(p, 1, {60, 60}, {130, 130}).changed)
	click_cell(p, 1, AT_SELECT)
	doc := &canvas_block(&r.blocks, 5).doc
	shapes := d.shapes(doc)
	if !testing.expect_value(t, len(shapes), 2) {return}
	before := strings.clone(saved_bytes(t, p))
	defer delete(before)
	over := send(p, .Down, point_in(p, 1, 70, 70))
	testing.expect(t, over.redraw && !over.changed && !gesture_live(p))
	testing.expect(t, doc.selected_id.present && doc.selected_id.value == shapes[1].id)
	send(p, .Down, point_in(p, 1, 30, 30))
	testing.expect(t, doc.selected_id.present && doc.selected_id.value == shapes[0].id)
	send(p, .Down, point_in(p, 1, 250, 20))
	testing.expect(t, !doc.selected_id.present)
	testing.expect_value(t, saved_bytes(t, p), before)
}

@(test)
canvas_interruptions_drop_preview_and_pressed_state :: proc(t: ^testing.T) {
	r: Canvas_Rig
	if !canvas_setup(t, &r) {return}
	defer canvas_teardown(t, &r)
	p := &r.f.p
	testing.expect(t, drag_body(p, 1, {10, 10}, {40, 40}).changed)
	clean := strings.clone(saved_bytes(t, p))
	defer delete(clean)
	for cause in 0 ..< 8 {
		for toolbar in ([]bool{false, true}) {
			testing.expect_value(t, configure(p, tall_viewport(), r.f.style).err, Error.None)
			pt: [2]f64
			if toolbar {
				pt = cell_point(p, 1, AT_RECT) // a held Rect press
				send(p, .Down, pt)
			} else {
				send(p, .Down, point_in(p, 1, 20, 20))
				pt = point_in(p, 1, 90, 60)
				send(p, .Drag, pt)
			}
			if !testing.expectf(t, gesture_live(p), "cause %d armed", cause) {return}
			switch cause {
			case 0: testing.expect_value(t, configure(p, tall_viewport(1, false), r.f.style).err, Error.None)
			case 1: testing.expect_value(t, configure(p, tall_viewport(2), r.f.style).err, Error.None)
			case 2:
				// Anchor removal with a surviving alias, then restoration.
				dispatch(p, {kind = .Select, target = {present = true, value = {0, 1}}})
				testing.expect(t, dispatch(p, key("backspace")).changed)
				testing.expect(t, dispatch(p, key("z", {.Command})).changed)
			case 3: testing.expect_value(t, load_document(p, clean), Error.None)
			case 4: testing.expect(t, dispatch(p, {kind = .Cancel}).handled)
			case 5:
				// A failed load keeps the press until it is cancelled.
				testing.expect(t, load_document(p, "{") != .None)
				testing.expect(t, gesture_live(p))
				dispatch(p, {kind = .Cancel})
			case 6:
				moved := tall_viewport()
				moved.bounds.x, moved.clip.x = 11, 11
				testing.expect_value(t, configure(p, moved, r.f.style).err, Error.None)
			case 7: send(p, .Down, {5, 5}) // replacement down outside the panel
			}
			testing.expectf(t, !gesture_live(p) && !previewing(&r.blocks), "cause %d toolbar %v", cause, toolbar)
			testing.expect_value(t, configure(p, tall_viewport(), r.f.style).err, Error.None)
			testing.expectf(t, !send(p, .Up, pt).changed, "cause %d late", cause)
			testing.expectf(t, !send(p, .Up, pt).changed, "cause %d duplicate", cause)
			testing.expectf(t, canvas_block(&r.blocks, 5).doc.tool == .Pen, "cause %d activated a tool", cause)
			testing.expect_value(t, shape_count(t, p), 1)
		}
	}
	testing.expect(t, drag_body(p, 2, {10, 50}, {40, 80}).changed)
	testing.expect_value(t, shape_count(t, p), 2)
}

@(test)
canvas_failed_allocation_cancels_the_stroke :: proc(t: ^testing.T) {
	state := Fail_State{backing = context.allocator}
	r: Canvas_Rig
	if !canvas_setup(t, &r, fail_allocator(&state)) {return}
	defer canvas_teardown(t, &r)
	p := &r.f.p
	clean := strings.clone(saved_bytes(t, p))
	defer delete(clean)
	send(p, .Down, point_in(p, 1, 20, 20))
	for i in 1 ..< 8 {send(p, .Drag, point_in(p, 1, 20 + f64(i), 20))}
	pt := point_in(p, 1, 60, 60)
	state.count, state.fail_at = 0, 1
	failed := dispatch(p, {kind = .Drag, x = pt.x, y = pt.y})
	state.fail_at = 0
	testing.expect_value(t, failed.err, Error.Allocation)
	testing.expect(t, !gesture_live(p) && !previewing(&r.blocks))
	testing.expect(t, !send(p, .Up, pt).changed)
	testing.expect_value(t, saved_bytes(t, p), clean)
}

@(test)
canvas_close_cancels_while_frames_hold_drawings :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(t, &rig)
	r: Canvas_Rig
	if !canvas_setup(t, &r) {return}
	defer canvas_teardown(t, &r)
	p := &r.f.p
	encode :: proc(t: ^testing.T, rig: ^Rig, p: ^Panel, capture: ^rf.Frame) -> (rp.Frame_Handle, bool) {
		if !begin_capture(t, rig, capture, 1) {return {}, false}
		frame, _, err := encode_frame(p, &rig.painter, capture.cmd, capture.pass, CANVAS_LOGICAL, {})
		return frame, testing.expect_value(t, err, Error.None)
	}
	first: rf.Frame
	old, ok := encode(t, &rig, p, &first)
	if !ok {return}
	defer rf.release(&first)
	send(p, .Down, point_in(p, 1, 20, 20))
	send(p, .Drag, point_in(p, 1, 80, 80))
	testing.expect_value(t, close_blocks(p), Error.Busy)
	testing.expect(t, !gesture_live(p) && !previewing(&r.blocks))
	testing.expect_value(t, rp.abort(&rig.painter, old), rp.Error.None)
	retire_block_frame(p, old)

	// The slots are reused. The earlier handle cannot release its successor.
	second: rf.Frame
	next, again := encode(t, &rig, p, &second)
	if !again {return}
	defer rf.release(&second)
	retire_block_frame(p, old)
	testing.expect_value(t, close_blocks(p), Error.Busy)
	testing.expect_value(t, rp.abort(&rig.painter, next), rp.Error.None)
	retire_block_frame(p, next)
	for slot in r.blocks.drawings {testing.expect_value(t, slot.state, Drawing_State.Free)}
}

@(private = "file")
Client_Log :: struct {
	granted:        bool,
	changed, notes: int,
}

@(private = "file")
log_viewport :: proc(user: rawptr, metrics: window.Metrics, active: bool) -> Viewport {
	return tall_viewport(1, (^Client_Log)(user).granted)
}

@(private = "file")
log_notify :: proc(user: rawptr, r: Result) {
	log := (^Client_Log)(user)
	log.notes += 1
	if r.changed {log.changed += 1}
	if r.request_focus {log.granted = true}
}

// The production pointer and scroll hooks, offscreen, with a recording client. Physical event
// delivery is not exercised.
@(test)
canvas_window_hooks_forward_one_change :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	r: Canvas_Rig
	if !canvas_setup(t, &r) {return}
	defer canvas_teardown(t, &r)
	p := &r.f.p
	testing.expect_value(t, configure(p, tall_viewport(1, false), r.f.style).err, Error.None)
	log: Client_Log
	h := new(Host)
	defer free(h)
	h.ctx = context
	h.panel = p
	h.client = Client{user = &log, viewport = log_viewport, notify = log_notify}
	h.metrics = test_metrics(1, CANVAS_LOGICAL.x, CANVAS_LOGICAL.y)
	h.have_metrics, h.active = true, true
	pointer :: proc(h: ^Host, kind: window.Pointer_Kind, pt: [2]f64) {
		_ = layout(h.panel)
		host_pointer(nil, h, {kind = kind, x = pt.x, y = pt.y})
	}
	cell := cell_point(p, 1, AT_RECT)
	pointer(h, .Down, cell) // requests focus, then the same down is delivered once
	testing.expect(t, log.granted && p.focused && gesture_live(p))
	pointer(h, .Up, cell)
	testing.expect_value(t, canvas_block(&r.blocks, 5).doc.tool, d.Draw_Tool.Rect)
	testing.expect_value(t, log.changed, 0)
	start, end := point_in(p, 1, 20, 20), point_in(p, 1, 80, 80)
	pointer(h, .Down, start)
	pointer(h, .Drag, end)
	testing.expect_value(t, log.changed, 0)
	pointer(h, .Up, end)
	testing.expect_value(t, log.changed, 1)
	body := point_in(p, 1, 100, 100)
	host_scroll(nil, h, {x = body.x, y = body.y, dy = -1})
	testing.expect_value(t, canvas_block(&r.blocks, 5).doc.camera.zoom, f32(1) - f32(0.2))
	testing.expect_value(t, p.scroll_y, 0)
	testing.expect_value(t, log.changed, 1)
}

// ---------------------------------------------------------------------------
// canvas.qnt replay. Only the decoded op, element and route reach the implementation.

CANVAS_DIR :: #config(EMAKI_CANVAS_DIR, "")

@(private = "file")
Replay :: struct {
	r:                      Canvas_Rig,
	rig:                    ^Rig,
	late:                   Canvas_Stamp,
	frame:                  rp.Frame_Handle,
	capture:                rf.Frame,
	pending:                bool,
	pubs:                   int,
	press_base, epoch_base: u64,
}

@(private = "file")
number :: proc(row: json.Object, name: string) -> int {
	n, ok := completion_integer(row[name])
	return int(n) if ok else -1
}

@(private = "file")
press_point :: proc(p: ^Panel, element: u64, route: int) -> [2]f64 {
	return cell_point(p, element, AT_UNDO) if route == 1 else point_in(p, element, 30, 30)
}

@(private = "file")
release_point :: proc(p: ^Panel, element: u64, route: int) -> [2]f64 {
	return cell_point(p, element, AT_UNDO) if route == 1 else point_in(p, element, 60, 60)
}

@(private = "file")
replay_step :: proc(t: ^testing.T, s: ^Replay, row: json.Object) -> bool {
	p := &s.r.f.p
	op := row["op"].(string) or_return
	element := u64(number(row, "elem") + 1)
	route := number(row, "route")
	_ = layout(p)
	switch op {
	case "init":
	case "press":
		send(p, .Down, press_point(p, element, route))
	case "remember":
		s.late = s.r.blocks.gesture.stamp
	case "release":
		held := s.r.blocks.gesture.stamp
		kind := 1 if held.route == .Cell else 0
		if send(p, .Up, release_point(p, max(held.element, 1), kind)).changed {s.pubs += 1}
	case "deliver":
		kind := 1 if s.late.route == .Cell else 0
		pt := release_point(p, max(s.late.element, 1), kind)
		published, changed, err := blocks_release(p, s.late, pt.x, pt.y)
		if err != .None {return false}
		if published {
			s.pubs += 1
			bump(p)
		} else if changed {
			visual_damage(p)
		}
	case "cancel":
		dispatch(p, {kind = .Cancel})
	case "blur":
		_ = configure(p, tall_viewport(p.vp.metrics.scale, false), s.r.f.style)
	case "focus":
		_ = configure(p, tall_viewport(p.vp.metrics.scale, true), s.r.f.style)
	case "rescale":
		scale := 2.0 if p.vp.metrics.scale == 1 else 1.0
		_ = configure(p, tall_viewport(scale, p.focused), s.r.f.style)
	case "reload":
		bytes := strings.clone(saved_bytes(t, p))
		defer delete(bytes)
		if load_document(p, bytes) != .None {return false}
	case "encode":
		scale := p.vp.metrics.scale
		if !begin_capture(t, s.rig, &s.capture, scale) {return false}
		frame, _, err := encode_frame(p, &s.rig.painter, s.capture.cmd, s.capture.pass, CANVAS_LOGICAL, {})
		if err != .None {
			rf.release(&s.capture)
			return false
		}
		s.frame, s.pending = frame, true
	case "stale":
		other := s.frame
		other.gen += 1
		retire_block_frame(p, other)
	case "retire":
		if rp.abort(&s.rig.painter, s.frame) != .None {return false}
		retire_block_frame(p, s.frame)
		rf.release(&s.capture)
		s.capture, s.pending = {}, false
	case "close":
		if close_blocks(p) != .Busy {return false}
	case:
		return false
	}
	return true
}

@(private = "file")
replay_matches :: proc(t: ^testing.T, s: ^Replay, row: json.Object) -> bool {
	p := &s.r.f.p
	b := &s.r.blocks
	held := row["held"].(json.Object) or_return
	on := held["on"].(bool) or_return
	focus := row["focus"].(bool) or_return
	changed := row["changed"].(bool) or_return
	pending := row["pending"].(bool) or_return
	if on != b.gesture.active || focus != p.focused || pending != s.pending {return false}
	if on {
		stamp := b.gesture.stamp
		if u64(number(held, "press")) != stamp.press - s.press_base {return false}
		if u64(number(held, "doc")) != stamp.document {return false}
		if u64(number(held, "epoch")) != stamp.layout - s.epoch_base {return false}
		if u64(number(held, "elem") + 1) != stamp.element {return false}
		if (number(held, "route") == 1) != (stamp.route == .Cell) {return false}
	}
	block := canvas_block(b, 5)
	debt := false
	for slot in b.drawings {debt ||= slot.state != .Free}
	return(
		u64(number(row, "doc")) == b.document &&
		u64(number(row, "epoch")) == p.layout_gen - s.epoch_base &&
		u64(number(row, "issued")) == p.block_presses - s.press_base &&
		number(row, "pubs") == s.pubs &&
		changed == (block.changed != 0) &&
		number(row, "shapes") == shape_count(t, p) &&
		debt == pending \
	)
}

@(private = "file")
replay_trace :: proc(t: ^testing.T, rig: ^Rig, path: string) -> bool {
	bytes, err := os.read_entire_file(path, context.allocator)
	if !testing.expect(t, err == nil, path) {return false}
	defer delete(bytes)
	root, parse_err := json.parse(bytes, .JSON, true)
	if !testing.expect(t, parse_err == nil, path) {return false}
	defer json.destroy_value(root)
	obj := root.(json.Object) or_else nil
	rows := obj["states"].(json.Array) or_else nil
	if !testing.expect(t, len(rows) > 1, path) {return false}
	s := new(Replay)
	defer free(s)
	s.rig = rig
	if !canvas_setup(t, &s.r) {return false}
	defer {
		if s.pending {
			testing.expect_value(t, rp.abort(&rig.painter, s.frame), rp.Error.None)
			retire_block_frame(&s.r.f.p, s.frame)
			rf.release(&s.capture)
		}
		canvas_teardown(t, &s.r)
	}
	s.press_base, s.epoch_base = s.r.f.p.block_presses, s.r.f.p.layout_gen
	for item, step in rows {
		pool := NS.AutoreleasePool.alloc()->init()
		defer pool->drain()
		row := item.(json.Object) or_else nil
		op := row["op"].(string) or_else ""
		if !testing.expectf(t, (op == "init") == (step == 0) && replay_step(t, s, row) && replay_matches(t, s, row),
		    "%s step %d action %s", path, step, op) {return false}
		free_all(context.temp_allocator)
	}
	return true
}

// Five directed runs and 100 seeded traces. A missing file fails.
@(private = "file")
replay_all :: proc(t: ^testing.T, dir: string) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(t, &rig)
	for name in ([]string{"success_run", "revoke_run", "stale_recapture_run", "duplicate_run", "drain_run"}) {
		buffer: [1024]byte
		path := fmt.bprintf(buffer[:], "%s/canvas-%s.itf.json", dir, name)
		if !replay_trace(t, &rig, path) {return}
	}
	for i in 0 ..< 100 {
		buffer: [1024]byte
		path := fmt.bprintf(buffer[:], "%s/canvas-%d.itf.json", dir, i)
		if !replay_trace(t, &rig, path) {return}
	}
	fmt.println("canvas_authority_replay: replayed 105 traces")
}

@(test)
canvas_authority_replay :: proc(t: ^testing.T) {
	when CANVAS_DIR != "" {
		replay_all(t, CANVAS_DIR)
	}
}

@(test)
canvas_tool_pixels :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	rig: Rig
	if !rig_init(t,&rig) do return
	defer rig_destroy(t,&rig)
	r: Canvas_Rig
	if !canvas_setup(t,&r) do return
	defer canvas_teardown(t,&r)
	for scale in 1 ..= 2 {
		for width in ([2]f64{192,480}) {
			vp := tall_viewport(f64(scale))
			vp.bounds.width, vp.clip.width = width,width
			logical := [2]f64{520,500}
			vp.metrics = test_metrics(f64(scale),logical.x,logical.y)
			r.f.scale = f64(scale)
			if !testing.expect_value(t,configure(&r.f.p,vp,r.f.style).err,Error.None) do return
			if !testing.expect_value(t,layout(&r.f.p),Error.None) do return
			shot, ok := render_panel(t,&rig,&r.f,logical=logical)
			if !ok do return
			img := ink.Image{shot.px,shot.w,shot.h,shot.w*4,true}
			l := canvas_layout(slot_in(&r.f.p,1))
			rows: [len(Canvas_Cell)]ink.Row
			n := 0
			for cell in Canvas_Cell {
				if cell_label[cell] == "" do continue
				rect := cell_face(l,cell)
				box := ink.bounds({rect.x,rect.y,rect.width,rect.height},scale)
				if box[2] > shot.w || box[3] > shot.h do continue
				x,y := box[0], box[1]
				at := 4*(y*shot.w+x)
				back := [3]u8{shot.px[at],shot.px[at+1],shot.px[at+2]}
				color := GLYPH_DISABLED if back == ink.rgb(DISABLED_COLOR) else GLYPH_COLOR
				rows[n] = {window="rich canvas",control=cell_label[cell],scale=scale,box=box,
					found=ink.measure(img,box,back,ink.rgb(color)),pad=2*scale}
				n += 1
			}
			path: [4096]u8
			if dir := ink.picture_dir(path[:]); len(dir) > 0 {
				testing.expect(t,ink.report(dir,fmt.tprintf("rich-canvas-%d-%dx",int(width),scale),img,rows[:n]))
			}
			testing.expect(t,n > 0)
			for row in rows[:n] {
				pass, why := ink.verdict(row)
				testing.expectf(t,pass,"%s: %s %v",row.control,why,ink.rests(row))
			}
		}
	}
}
