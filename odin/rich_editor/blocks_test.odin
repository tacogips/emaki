#+build darwin
#+test
package rich_editor

// Editable blocks through the real panel: layout, dispatch, encode_frame and offscreen
// readback. Coordinates, save contents and labels are stated independently of blocks.odin.

import "base:runtime"
import "core:mem"
import "core:strings"
import "core:testing"
import codec "../rich_codec"
import rc "../rich_commands"
import rich "../rich"
import rp "../rich_paint"
import d "../drawing"
import eh "../element_host"
import "../page"
import pf "../page_images/fixtures"
import rf "../../vendor/gekko/gputest/frame"
import gt "../../vendor/gekko/gputest"
import gpu "../../vendor/gekko/gpu"
import NS "core:sys/darwin/Foundation"

@(private = "file")
block_viewport :: proc(focused := true) -> Viewport {
	box := gpu.Rect{10, 20, 300, 260}
	return {bounds = box, clip = box, metrics = test_metrics(1, LOGICAL.x, LOGICAL.y), focused = focused}
}

@(private = "file")
relayout :: proc(t: ^testing.T, f: ^Fixture) -> bool {
	return testing.expect_value(t, layout(&f.p), Error.None)
}

@(private = "file")
insert :: proc(t: ^testing.T, f: ^Fixture, media: []rich.Media_Kind) -> bool {
	for item, i in media {
		if i > 0 && !testing.expect(t, dispatch(&f.p, {kind = .Insert, text = "\n"}).changed) {return false}
		if !testing.expect(t, dispatch(&f.p, {kind = .Insert_Element, media = item}).changed) {return false}
	}
	if !relayout(t, f) {return false}
	if !testing.expect_value(t, scroll_to_offset(&f.p, 0), Error.None) {return false}
	return relayout(t, f)
}

Setup_Step :: enum {None, Fixture, Configure, Attach, Insert, Relayout}

// The step that failed and its error. None means the caller now owns the panel and its blocks.
@(private = "file")
Setup_Result :: struct {
	step: Setup_Step,
	err:  Error,
}

// Test only: refuses the first allocation of one step.
@(private = "file")
Denial :: struct {
	state: ^Fail_State,
	step:  Setup_Step,
}

@(private = "file")
arm :: proc(denial: Denial, step: Setup_Step) {
	if denial.state != nil && denial.step == step {denial.state.count, denial.state.fail_at = 0, 1}
}

@(private = "file")
build_blocks :: proc(
	t: ^testing.T, f: ^Fixture, b: ^Blocks, config: Block_Config, media: []rich.Media_Kind,
	allocator := context.allocator, denial: Denial = {},
) -> (result: Setup_Result) {
	if !fixture_init(t, f, "", 1, true, allocator) {return {step = .Fixture}}
	// The panel and any attached blocks pass to the caller only on success.
	handed := false
	defer if !handed {teardown(t, f)}
	arm(denial, .Configure)
	if e := configure(&f.p, block_viewport(), f.style).err; e != .None {return {.Configure, e}}
	arm(denial, .Attach)
	if e := attach_blocks(&f.p, b, config); e != .None {return {.Attach, e}}
	arm(denial, .Insert)
	for item, i in media {
		if i > 0 {
			if r := dispatch(&f.p, {kind = .Insert, text = "\n"}); !r.changed {return {.Insert, r.err}}
		}
		if r := dispatch(&f.p, {kind = .Insert_Element, media = item}); !r.changed {return {.Insert, r.err}}
	}
	arm(denial, .Relayout)
	if e := layout(&f.p); e != .None {return {.Relayout, e}}
	if e := scroll_to_offset(&f.p, 0); e != .None {return {.Relayout, e}}
	if e := layout(&f.p); e != .None {return {.Relayout, e}}
	handed = true
	return {}
}

@(private = "file")
setup :: proc(t: ^testing.T, f: ^Fixture, b: ^Blocks, config: Block_Config, media: []rich.Media_Kind) -> bool {
	r := build_blocks(t, f, b, config, media)
	return testing.expectf(t, r.step == .None, "setup: %v failed: %v", r.step, r.err)
}

@(private = "file")
teardown :: proc(t: ^testing.T, f: ^Fixture) {
	testing.expect_value(t, close_blocks(&f.p), Error.None)
	fixture_destroy(t, f)
}

// Window rectangle of the nth laid out media slot.
@(private = "file")
slot_at :: proc(f: ^Fixture, n: int) -> gpu.Rect {
	view, ok := view(&f.p)
	if !ok || n >= len(view.raw_media) {return {}}
	r := view.raw_media[n].rect
	return {10 + f64(r.x), 20 + f64(r.y), f64(r.w), f64(r.h)}
}

@(private = "file")
press :: proc(f: ^Fixture, kind: Kind, x, y: f64) -> Result {
	return dispatch(&f.p, {kind = kind, x = x, y = y})
}

// A two point pen stroke between slot-local points.
@(private = "file")
stroke :: proc(t: ^testing.T, f: ^Fixture, slot: int, from, to: [2]f64) {
	s := slot_at(f, slot)
	press(f, .Down, s.x + from.x, s.y + from.y)
	press(f, .Drag, s.x + to.x, s.y + to.y)
	testing.expect(t, press(f, .Up, s.x + to.x, s.y + to.y).changed)
	relayout(t, f)
}

@(private = "file")
saved_json_in :: proc(f: ^Fixture, storage: runtime.Allocator) -> (string, bool) {
	dst: codec.Encoded
	if save_document(&f.p, &dst) != .None {return "", false}
	defer codec.encoded_destroy(&dst)
	return copied(string(dst.bytes), storage)
}

@(private = "file")
saved_json :: proc(t: ^testing.T, f: ^Fixture, loc := #caller_location) -> (string, bool) {
	out, ok := saved_json_in(f, context.temp_allocator)
	testing.expect(t, ok, "setup: the saved JSON was not copied", loc = loc)
	return out, ok
}

@(private = "file")
decode_saved :: proc(t: ^testing.T, f: ^Fixture, env: ^codec.Doc_Envelope) -> ([]d.Canvas_Doc, bool) {
	text, copied_ok := saved_json(t, f)
	if !copied_ok {return nil, false}
	e := codec.decode(env, text)
	if !testing.expect_value(t, e.code, codec.Error.None) {return nil, false}
	return codec.view(env).canvases, true
}

@(private = "file")
points :: proc(t: ^testing.T, canvas: ^d.Canvas_Doc, shape: int) -> []d.Pt {
	items := d.shapes(canvas)
	if !testing.expect(t, shape < len(items)) {return nil}
	path, ok := items[shape].kind.(d.Freehand)
	testing.expect(t, ok)
	return path.points
}

// encode_frame, commit, completion and block retirement, then readback.
@(private = "file")
shot :: proc(t: ^testing.T, rig: ^Rig, f: ^Fixture) -> (img: Shot, ok: bool) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	if !relayout(t, f) {return}
	capture: rf.Frame
	if !start_frame(t, rig, &capture, 1) {return}
	defer rf.release(&capture)
	frame, _, err := encode_frame(&f.p, &rig.painter, capture.cmd, capture.pass, LOGICAL, {})
	if !testing.expect_value(t, err, Error.None) {return}
	token, serr := rp.submit(&rig.painter, frame)
	if !testing.expect_value(t, serr, rp.Error.None) {return}
	status := rf.finish(&capture, true)
	testing.expect_value(t, rp.complete(&rig.painter, token), rp.Error.None)
	retire_block_frame(&f.p, frame)
	if !testing.expect_value(t, status, gt.Status.Ok) {return}
	bytes, read := rf.take_rgba(&capture.work, context.temp_allocator)
	if !testing.expect_value(t, read, gt.Status.Ok) {return}
	return {w = capture.size.x, h = capture.size.y, px = bytes}, true
}

// Stroke pixels near a slot-local point. The canvas grid is not blue enough to count.
@(private = "file")
blue_at :: proc(img: Shot, slot: gpu.Rect, x, y: f64) -> int {
	px, py := int(slot.x + x), int(slot.y + y)
	return count_where(img, {px - 2, py - 2, px + 3, py + 3}, bluish)
}

@(test)
editable_canvas_publishes_one_stroke_and_keeps_preview_private :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(t, &rig)
	f: Fixture
	b: Blocks
	if !setup(t, &f, &b, {}, {rich.Canvas{canvas_id = 7, title = "Plan"}}) {return}
	defer teardown(t, &f)
	s := slot_at(&f, 0)
	testing.expect_value(t, s.height, 200)
	blank, ok := shot(t, &rig, &f)
	if !ok {return}
	testing.expect_value(t, blue_at(blank, s, 100, 70), 0)
	before := state(&f.p)
	clean, clean_ok := saved_json(t, &f)
	if !clean_ok {return}

	down := press(&f, .Down, s.x + 50, s.y + 40)
	testing.expect(t, down.handled && !down.changed && !down.selection_changed)
	drag := press(&f, .Drag, s.x + 150, s.y + 100)
	testing.expect(t, drag.handled && drag.redraw && !drag.changed && !drag.selection_changed)
	testing.expect(t, !state(&f.p).dragging)
	held, held_ok := saved_json(t, &f)
	if !held_ok {return}
	testing.expect_value(t, held, clean)
	preview, pok := shot(t, &rig, &f)
	if !pok {return}
	testing.expect(t, blue_at(preview, s, 100, 70) > 0)

	up := press(&f, .Up, s.x + 150, s.y + 100)
	testing.expect(t, up.changed)
	testing.expect(t, state(&f.p).history == before.history)
	env: codec.Doc_Envelope
	defer codec.destroy(&env)
	canvases, decoded := decode_saved(t, &f, &env)
	if !decoded || !testing.expect_value(t, len(canvases), 1) {return}
	testing.expect_value(t, canvases[0].title, "Plan")
	testing.expect_value(t, len(d.shapes(&canvases[0])), 1)
	path := points(t, &canvases[0], 0)
	if testing.expect_value(t, len(path), 2) {
		testing.expect_value(t, path[0], d.Pt{50, 40})
		testing.expect_value(t, path[1], d.Pt{150, 100})
	}
	testing.expect(t, !press(&f, .Up, s.x + 150, s.y + 100).changed)

	saved, saved_ok := saved_json(t, &f)
	if !saved_ok {return}
	testing.expect_value(t, load_document(&f.p, saved), Error.None)
	reopened, rok := shot(t, &rig, &f)
	if !rok {return}
	testing.expect(t, blue_at(reopened, slot_at(&f, 0), 100, 70) > 0)
	again, again_ok := saved_json(t, &f)
	if !again_ok {return}
	testing.expect_value(t, again, saved)
}

@(test)
editable_canvas_anchors_share_the_first_pool_row :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(t, &rig)
	f: Fixture
	b: Blocks
	if !fixture_init(t, &f, "") {return}
	defer teardown(t, &f)
	if !testing.expect_value(t, configure(&f.p, block_viewport(), f.style).err, Error.None) {return}
	for title, i in ([]string{"First", "Second"}) {
		seed: d.Canvas_Doc
		testing.expect_value(t, d.canvas_init(&seed, 7, title), d.Error.None)
		defer d.canvas_destroy(&seed)
		_, e := d.add_shape(&seed, d.Line{{0, f32(i)}, {1, f32(i)}}, {})
		testing.expect_value(t, e, d.Error.None)
		testing.expect_value(t, rc.append_canvas(&f.p.cmds, &seed), rc.Error.None)
	}
	if !testing.expect_value(t, attach_blocks(&f.p, &b, {}), Error.None) {return}
	if !insert(t, &f, {rich.Canvas{canvas_id = 7, title = "a"}, rich.Canvas{canvas_id = 7, title = "b"}}) {return}
	first, second := slot_at(&f, 0), slot_at(&f, 1)
	testing.expect(t, second.y >= first.y + first.height)
	stroke(t, &f, 0, {20, 10}, {80, 30})
	img, ok := shot(t, &rig, &f)
	if !ok {return}
	testing.expect(t, blue_at(img, slot_at(&f, 0), 50, 20) > 0)
	testing.expect(t, blue_at(img, slot_at(&f, 1), 50, 20) > 0)
	env: codec.Doc_Envelope
	defer codec.destroy(&env)
	canvases, decoded := decode_saved(t, &f, &env)
	if !decoded || !testing.expect_value(t, len(canvases), 2) {return}
	testing.expect_value(t, canvases[0].title, "First")
	testing.expect_value(t, len(d.shapes(&canvases[0])), 2)
	testing.expect_value(t, canvases[1].title, "Second")
	testing.expect_value(t, len(d.shapes(&canvases[1])), 1)
}

@(test)
editable_canvas_missing_row_is_appended_once_and_survives_undo :: proc(t: ^testing.T) {
	f: Fixture
	b: Blocks
	if !setup(t, &f, &b, {}, {rich.Canvas{canvas_id = 9, title = "Fresh"}}) {return}
	defer teardown(t, &f)
	{
		env: codec.Doc_Envelope
		defer codec.destroy(&env)
		empty, decoded := decode_saved(t, &f, &env)
		if !decoded {return}
		testing.expect_value(t, len(empty), 0)
	}
	stroke(t, &f, 0, {10, 10}, {40, 20})
	stroke(t, &f, 0, {10, 50}, {40, 60})
	testing.expect(t, dispatch(&f.p, key("z", {.Command})).changed)
	{
		removed: codec.Doc_Envelope
		defer codec.destroy(&removed)
		empty, decoded := decode_saved(t, &f, &removed)
		if !decoded {return}
		testing.expect_value(t, len(empty), 0)
	}
	testing.expect(t, dispatch(&f.p, key("z", {.Command, .Shift})).changed)
	restored: codec.Doc_Envelope
	defer codec.destroy(&restored)
	canvases, decoded := decode_saved(t, &f, &restored)
	if !decoded || !testing.expect_value(t, len(canvases), 1) {return}
	testing.expect_value(t, canvases[0].title, "Fresh")
	testing.expect_value(t, len(d.shapes(&canvases[0])), 2)
}

@(test)
editable_canvas_revokes_held_gestures :: proc(t: ^testing.T) {
	f: Fixture
	b: Blocks
	if !setup(t, &f, &b, {}, {rich.Canvas{canvas_id = 3, title = "Held"}}) {return}
	defer teardown(t, &f)
	s := slot_at(&f, 0)
	clean, clean_ok := saved_json(t, &f)
	if !clean_ok {return}
	begin :: proc(t: ^testing.T, f: ^Fixture, s: gpu.Rect) {
		relayout(t, f)
		testing.expect(t, press(f, .Down, s.x + 20, s.y + 20).handled)
		press(f, .Drag, s.x + 60, s.y + 60)
		testing.expect(t, gesture_live(&f.p))
	}
	late :: proc(t: ^testing.T, f: ^Fixture, s: gpu.Rect, clean: string) -> bool {
		testing.expect(t, !gesture_live(&f.p))
		testing.expect(t, !press(f, .Up, s.x + 90, s.y + 90).changed)
		current, ok := saved_json(t, f)
		if !ok {return false}
		testing.expect_value(t, current, clean)
		return true
	}

	// Anchor removal and restoration without an intervening layout.
	begin(t, &f, s)
	testing.expect(t, dispatch(&f.p, key("z", {.Command})).changed)
	testing.expect(t, dispatch(&f.p, key("z", {.Command, .Shift})).changed)
	if !late(t, &f, s, clean) {return}

	// Identical bytes still replace the document.
	begin(t, &f, s)
	testing.expect_value(t, load_document(&f.p, clean), Error.None)
	if !late(t, &f, s, clean) {return}

	// A rejected load preserves the live gesture.
	begin(t, &f, s)
	testing.expect(t, load_document(&f.p, "{") != .None)
	testing.expect(t, gesture_live(&f.p))
	testing.expect(t, dispatch(&f.p, {kind = .Cancel}).handled)
	if !late(t, &f, s, clean) {return}

	begin(t, &f, s)
	testing.expect_value(t, configure(&f.p, block_viewport(false), f.style).err, Error.None)
	if !late(t, &f, s, clean) {return}
	testing.expect_value(t, configure(&f.p, block_viewport(), f.style).err, Error.None)

	// Modified presses and presses outside the slot never start a drawing.
	relayout(t, &f)
	dispatch(&f.p, {kind = .Down, x = s.x + 20, y = s.y + 20, mods = {.Shift}})
	testing.expect(t, !gesture_live(&f.p))
	press(&f, .Up, s.x + 20, s.y + 20)
	relayout(t, &f)
	press(&f, .Down, s.x + 20, s.y + s.height + 5)
	testing.expect(t, !gesture_live(&f.p))
}

@(private = "file")
Chart_Log :: struct {
	mounts, retires, draws, notices: int,
	rev, id, token:                  u64,
	width:                           u32,
	payload_ok:                      bool,
	labels:                          [dynamic]string,
}

@(private = "file")
chart_draw :: proc(user: rawptr, kind, payload: string, request: eh.Request) -> (eh.Result, eh.Error) {
	return {}, .Callback
}
@(private = "file")
chart_mount :: proc(user: rawptr, ctx: eh.Context, allocator: runtime.Allocator) -> (rawptr, eh.Error) {
	(^Chart_Log)(user).mounts += 1
	return user, .None
}
@(private = "file")
chart_element :: proc(user: rawptr, ctx: eh.Context, slot: rawptr, request: eh.Request) -> (eh.Result, eh.Error) {
	log := (^Chart_Log)(user)
	log.draws += 1
	log.rev, log.id, log.width = ctx.rev, ctx.key.id, request.width
	log.payload_ok = ctx.key.kind == "chart" && ctx.key.payload == "1,2,3"
	return {tag = .Token, token = 77}, .None
}
@(private = "file")
chart_retire :: proc(user, slot: rawptr) {(^Chart_Log)(user).retires += 1}
@(private = "file")
chart_document :: proc(user: rawptr, h: eh.Host, rev: u64, keys: []eh.Key) {(^Chart_Log)(user).notices += 1}

@(private = "file")
red_token :: proc(user: rawptr, enc: ^gpu.Encoder, draw: ^rp.Media_Draw, token: u64) -> bool {
	(^Chart_Log)(user).token = token
	quads := [1]gpu.Quad{{bounds = draw.slot, clip = draw.clip, rgba = {1, 0, 0, 1}}}
	gpu.emit_quads(draw.renderer, enc, draw.logical, draw.pixels, quads[:], nil)
	return true
}

@(private = "file")
log_label :: proc(user: rawptr, id: u64, label: string) {
	log := (^Chart_Log)(user)
	append(&log.labels, strings.clone(label, context.temp_allocator))
}

@(private = "file")
red :: proc(p: [4]int) -> bool {return p[0] > 240 && p[1] < 20 && p[2] < 20}
@(private = "file")
green :: proc(p: [4]int) -> bool {return p[1] > 240 && p[0] < 20 && p[2] < 20}

@(private = "file")
inside :: proc(r: gpu.Rect) -> Box {
	return {int(r.x), int(r.y), int(r.x + r.width), min(int(r.y + r.height), 280)}
}

// Which step of the custom element scenario to refuse. Zero values refuse nothing.
@(private = "file")
Element_Faults :: struct {
	shot:  int,
	saved: bool,
}

// What the scenario had released by the time it returned, before the registry and log die.
@(private = "file")
Element_Outcome :: struct {
	stopped:  bool,
	cleanups: int,
	mounts:   int,
	retires:  int,
}

@(private = "file")
custom_elements_run :: proc(t: ^testing.T, faults: Element_Faults, f: ^Fixture, b: ^Blocks, out: ^Element_Outcome) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(t, &rig)
	log: Chart_Log
	defer delete(log.labels)
	renderer := eh.Renderer {
		user = &log, draw = chart_draw, mount = chart_mount, draw_element = chart_element,
		retire = chart_retire, document = chart_document,
	}
	registry: eh.Registry
	if !testing.expect_value(t, eh.init(&registry, context.allocator), eh.Error.None) {return}
	defer testing.expect_value(t, eh.destroy(&registry), eh.Error.None)
	testing.expect_value(t, eh.register(&registry, "chart", &renderer), eh.Error.None)
	// The pane keeps these pointers until the teardown below, which runs before both locals end.
	config := Block_Config {
		registry = (^eh.Registry)(rawptr(&registry)),
		tokens = {rawptr(&log), red_token},
		label_user = rawptr(&log),
		labeled = log_label,
	}
	media := []rich.Media_Kind{rich.Custom{kind = "chart", payload = "1,2,3"}, rich.Custom{kind = "nope", payload = "x"}}
	if !setup(t, f, b, config, media) {return}
	// Armed until the explicit teardown below; runs before the registry and log are destroyed.
	released := false
	defer if !released {
		teardown(t, f)
		out.cleanups += 1
		out.mounts, out.retires = log.mounts, log.retires
	}
	img, ok := element_shot(t, &rig, f, faults, 1)
	if !ok {out.stopped = true; return}
	id := rc.elements(&f.p.cmds)[0].id
	testing.expect(t, log.mounts == 1 && log.draws == 1 && log.payload_ok && log.token == 77)
	testing.expect_value(t, log.id, id)
	testing.expect_value(t, log.rev, 1)
	testing.expect_value(t, log.width, u32(slot_at(f, 0).width))
	testing.expect(t, count_where(img, inside(slot_at(f, 0)), red) > 1000)
	testing.expect_value(t, count_where(img, inside(slot_at(f, 1)), red), 0)
	testing.expect(t, ink_in(img, inside(slot_at(f, 1))) > 0)
	if testing.expect_value(t, len(log.labels), 1) {
		testing.expect_value(t, log.labels[0], "Unsupported element: nope")
	}

	// Caret movement is not a new report. Removal and redo at one revision keep the mount.
	notices := log.notices
	dispatch(&f.p, key("left"))
	testing.expect_value(t, log.notices, notices)
	for _ in 0 ..< 3 {testing.expect(t, dispatch(&f.p, key("z", {.Command})).changed)}
	testing.expect_value(t, len(rc.elements(&f.p.cmds)), 0)
	for _ in 0 ..< 3 {testing.expect(t, dispatch(&f.p, key("z", {.Command, .Shift})).changed)}
	testing.expect_value(t, scroll_to_offset_after_layout(t, f), Error.None)
	if _, again := element_shot(t, &rig, f, faults, 2); !again {out.stopped = true; return}
	testing.expect(t, log.mounts == 1 && log.retires == 0 && log.draws == 2)

	// A successful load of the same bytes is a new revision with a new mount.
	saved, saved_ok := saved_json(t, f)
	if faults.saved {saved_ok = false}
	if !saved_ok {out.stopped = true; return}
	testing.expect_value(t, load_document(&f.p, saved), Error.None)
	testing.expect_value(t, log.retires, 1)
	if _, again := element_shot(t, &rig, f, faults, 3); !again {out.stopped = true; return}
	testing.expect(t, log.mounts == 2 && log.rev == 2)
	teardown(t, f)
	released = true
	out.cleanups += 1
	out.mounts, out.retires = log.mounts, log.retires
	testing.expect_value(t, log.retires, 2)
}

// Test only: stands in for a refused capture so that the caller's cleanup can be observed.
@(private = "file")
element_shot :: proc(t: ^testing.T, rig: ^Rig, f: ^Fixture, faults: Element_Faults, n: int) -> (Shot, bool) {
	if faults.shot == n {return {}, false}
	return shot(t, rig, f)
}

@(test)
editable_custom_elements_use_context_placeholders_and_retire :: proc(t: ^testing.T) {
	f: Fixture
	b: Blocks
	out: Element_Outcome
	custom_elements_run(t, {}, &f, &b, &out)
	testing.expect_value(t, out, Element_Outcome{cleanups = 1, mounts = 2, retires = 2})
}

@(test)
editable_custom_elements_release_after_any_refused_step :: proc(t: ^testing.T) {
	cases := [4]Element_Faults{{shot = 1}, {shot = 2}, {shot = 3}, {saved = true}}
	for faults in cases {
		f: Fixture
		b: Blocks
		out: Element_Outcome
		custom_elements_run(t, faults, &f, &b, &out)
		testing.expectf(t, out.stopped && out.cleanups == 1, "%v: %v", faults, out)
		testing.expectf(t, out.mounts == out.retires, "%v: %d mounts, %d retired", faults, out.mounts, out.retires)
		testing.expectf(t, !f.p.ready && b.self == nil, "%v: the panel or its blocks stayed live", faults)
	}
}

@(private = "file")
scroll_to_offset_after_layout :: proc(t: ^testing.T, f: ^Fixture) -> Error {
	if !relayout(t, f) {return .Layout}
	return scroll_to_offset(&f.p, 0)
}

@(private = "file")
Image_Log :: struct {
	png:    []byte,
	calls:  int,
	labels: [dynamic]string,
}

@(private = "file")
resolve_image :: proc(user: rawptr, src: string) -> ([]byte, bool) {
	log := (^Image_Log)(user)
	log.calls += 1
	switch src {
	case "good.png": return log.png, true
	case "broken.png": return transmute([]byte)string("not an image"), true
	}
	return nil, false
}

@(private = "file")
image_label :: proc(user: rawptr, id: u64, label: string) {
	log := (^Image_Log)(user)
	append(&log.labels, strings.clone(label, context.temp_allocator))
}

@(test)
editable_images_paint_or_fall_back_with_verbatim_alt :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(t, &rig)
	rgba := [4]byte{0, 255, 0, 255}
	log := Image_Log{png = pf.png(1, 1, 6, rgba[:])}
	defer delete(log.png)
	defer delete(log.labels)
	config := Block_Config{images = {&log, resolve_image}, label_user = &log, labeled = image_label}
	f: Fixture
	b: Blocks
	media := []rich.Media_Kind {
		rich.Image{src = "good.png", alt = "unused"},
		rich.Image{src = "broken.png", alt = "Käse 😀"},
		rich.Image{src = "missing.png", alt = ""},
	}
	if !setup(t, &f, &b, config, media) {return}
	defer teardown(t, &f)
	img, ok := shot(t, &rig, &f)
	if !ok {return}
	first := slot_at(&f, 0)
	testing.expect_value(t, pixel(img, int(first.x) + 150, int(first.y) + 100), [4]int{0, 255, 0, 255})
	testing.expect_value(t, count_where(img, inside(slot_at(&f, 1)), green), 0)
	testing.expect(t, ink_in(img, inside(slot_at(&f, 1))) > 0)
	if testing.expect_value(t, len(log.labels), 1) {
		testing.expect_value(t, log.labels[0], "Image unavailable: Käse 😀")
	}
	testing.expect_value(t, scroll_to_offset(&f.p, 1000), Error.None)
	clear(&log.labels)
	if _, again := shot(t, &rig, &f); !again {return}
	testing.expect(t, len(log.labels) > 0 && log.labels[len(log.labels) - 1] == "Image unavailable: ")
	// One resolution per source until a successful load.
	testing.expect_value(t, log.calls, 3)
}

@(private = "file")
fail_media :: proc(user: rawptr, enc: ^gpu.Encoder, req: ^rp.Media_Draw) -> bool {return false}

@(test)
editable_drawings_stay_pinned_until_retirement :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(t, &rig)
	f: Fixture
	b: Blocks
	media := []rich.Media_Kind{rich.Canvas{canvas_id = 4, title = "Pinned"}, rich.Video{src = "absent.mov"}}
	if !setup(t, &f, &b, {}, media) {return}
	defer fixture_destroy(t, &f)

	// A later provider failure discards the drawing already recorded.
	{
		capture: rf.Frame
		if !start_frame(t, &rig, &capture, 1) {return}
		defer rf.release(&capture)
		_, _, err := encode_frame(&f.p, &rig.painter, capture.cmd, capture.pass, LOGICAL, {draw = fail_media})
		testing.expect(t, err != .None)
		testing.expect_value(t, len(b.drawings), 1)
		testing.expect_value(t, b.drawings[0].state, Drawing_State.Free)
	}

	capture: rf.Frame
	if !start_frame(t, &rig, &capture, 1) {return}
	defer rf.release(&capture)
	frame, _, err := encode_frame(&f.p, &rig.painter, capture.cmd, capture.pass, LOGICAL, {})
	if !testing.expect_value(t, err, Error.None) {return}
	testing.expect_value(t, close_blocks(&f.p), Error.Busy)
	testing.expect_value(t, destroy(&f.p), Error.Busy)
	stale := frame
	stale.gen += 1
	retire_block_frame(&f.p, stale)
	testing.expect_value(t, close_blocks(&f.p), Error.Busy)
	testing.expect_value(t, rp.abort(&rig.painter, frame), rp.Error.None)
	retire_block_frame(&f.p, frame)
	retire_block_frame(&f.p, frame)
	testing.expect_value(t, close_blocks(&f.p), Error.None)
	testing.expect(t, b.self == nil && f.p.blocks == nil)
	testing.expect_value(t, close_blocks(&f.p), Error.None)
}

@(test)
editable_attach_unwinds_every_allocation_failure :: proc(t: ^testing.T) {
	state := Fail_State{backing = context.allocator}
	f: Fixture
	if !fixture_init(t, &f, "", 1, true, fail_allocator(&state)) {return}
	defer fixture_destroy(t, &f)
	if !testing.expect_value(t, configure(&f.p, block_viewport(), f.style).err, Error.None) {return}
	media := []rich.Media_Kind {
		rich.Canvas{canvas_id = 1, title = "One"},
		rich.Image{src = "missing.png", alt = "a"},
		rich.Custom{kind = "nope", payload = "p"},
	}
	if !insert(t, &f, media) {return}
	registry: eh.Registry
	if !testing.expect_value(t, eh.init(&registry, context.allocator), eh.Error.None) {return}
	defer testing.expect_value(t, eh.destroy(&registry), eh.Error.None)
	log: Image_Log
	config := Block_Config{registry = &registry, images = {&log, resolve_image}}
	b: Blocks
	failures := 0
	for n in 1 ..< 200 {
		state.count, state.fail_at = 0, n
		e := attach_blocks(&f.p, &b, config)
		state.fail_at = 0
		if e == .None {
			testing.expect_value(t, close_blocks(&f.p), Error.None)
			break
		}
		failures += 1
		if !testing.expect_value(t, e, Error.Allocation) {break}
		testing.expect(t, b.self == nil && f.p.blocks == nil)
	}
	testing.expect(t, failures > 3)
}

@(private = "file")
Raster_Log :: struct {
	mounts, retires: int,
	width:           u32,
}

@(private = "file")
raster_mount :: proc(user: rawptr, ctx: eh.Context, allocator: runtime.Allocator) -> (rawptr, eh.Error) {
	(^Raster_Log)(user).mounts += 1
	return user, .None
}

// An owned 100x50 raster at crop offset (20, 40), colored by the payload.
@(private = "file")
raster_element :: proc(user: rawptr, ctx: eh.Context, slot: rawptr, request: eh.Request) -> (eh.Result, eh.Error) {
	(^Raster_Log)(user).width = request.width
	bm, res := page.bitmap_init(100, 50, request.allocator)
	if res != .None {return {}, .Out_Of_Memory}
	rgba := [4]u8{255, 0, 0, 255}
	if ctx.key.payload == "green-payload" {rgba = {0, 255, 0, 255}}
	for i := 0; i < len(bm.pixels); i += 4 {copy(bm.pixels[i:i + 4], rgba[:])}
	pdf := eh.Pdf_Pixels{bitmap = bm, lo = 0, hi = 1, meta = {width = 612, height = 792}, crop = {20, 40, 120, 90}}
	return {tag = .Pdf, pdf = pdf}, .None
}

@(private = "file")
raster_retire :: proc(user, slot: rawptr) {(^Raster_Log)(user).retires += 1}

@(test)
editable_custom_pixels_follow_crop_and_replaced_payload :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(t, &rig)
	log: Raster_Log
	renderer := eh.Renderer {
		user = &log, draw = chart_draw, mount = raster_mount, draw_element = raster_element, retire = raster_retire,
	}
	registry: eh.Registry
	if !testing.expect_value(t, eh.init(&registry, context.allocator), eh.Error.None) {return}
	defer testing.expect_value(t, eh.destroy(&registry), eh.Error.None)
	testing.expect_value(t, eh.register(&registry, "raster", &renderer), eh.Error.None)
	f: Fixture
	b: Blocks
	media := []rich.Media_Kind{rich.Custom{kind = "raster", payload = "green-payload"}}
	if !setup(t, &f, &b, {registry = &registry}, media) {return}
	defer teardown(t, &f)
	img, ok := shot(t, &rig, &f)
	if !ok {return}
	s := slot_at(&f, 0)
	testing.expect_value(t, log.width, u32(s.width))
	testing.expect(t, green(pixel(img, int(s.x) + 70, int(s.y) + 65)))
	testing.expect(t, !green(pixel(img, int(s.x) + 10, int(s.y) + 20)))
	testing.expect(t, !green(pixel(img, int(s.x) + 135, int(s.y) + 65)))

	id := rc.elements(&f.p.cmds)[0].id
	text, text_ok := saved_json(t, &f)
	if !text_ok {return}
	replaced, _ := strings.replace_all(text, "green-payload", "red-payload", context.temp_allocator)
	testing.expect_value(t, load_document(&f.p, replaced), Error.None)
	testing.expect_value(t, rc.elements(&f.p.cmds)[0].id, id)
	testing.expect_value(t, log.retires, 1)
	next, nok := shot(t, &rig, &f)
	if !nok {return}
	s = slot_at(&f, 0)
	testing.expect(t, red(pixel(next, int(s.x) + 70, int(s.y) + 65)))
	testing.expect_value(t, count_where(next, inside(s), green), 0)
	testing.expect_value(t, log.mounts, 2)
}

@(test)
editable_image_source_replaced_under_one_id_drops_old_pixels :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(t, &rig)
	rgba := [4]byte{0, 255, 0, 255}
	log := Image_Log{png = pf.png(1, 1, 6, rgba[:])}
	defer delete(log.png)
	defer delete(log.labels)
	config := Block_Config{images = {&log, resolve_image}, label_user = &log, labeled = image_label}
	f: Fixture
	b: Blocks
	if !setup(t, &f, &b, config, {rich.Image{src = "good.png", alt = "swap"}}) {return}
	defer teardown(t, &f)
	img, ok := shot(t, &rig, &f)
	if !ok {return}
	testing.expect(t, count_where(img, inside(slot_at(&f, 0)), green) > 1000)
	id := rc.elements(&f.p.cmds)[0].id
	text, text_ok := saved_json(t, &f)
	if !text_ok {return}
	replaced, _ := strings.replace_all(text, "good.png", "gone.png", context.temp_allocator)
	testing.expect_value(t, load_document(&f.p, replaced), Error.None)
	testing.expect_value(t, rc.elements(&f.p.cmds)[0].id, id)
	next, nok := shot(t, &rig, &f)
	if !nok {return}
	testing.expect_value(t, count_where(next, inside(slot_at(&f, 0)), green), 0)
	if testing.expect_value(t, len(log.labels), 1) {
		testing.expect_value(t, log.labels[0], "Image unavailable: swap")
	}
}

@(private = "file")
Abort_Stage :: enum {Setup, Host, Painter, Frame, Encode, Done}

@(private = "file")
Abort_Faults :: struct {
	host, painter, frame: bool,
}

// Returns the stage reached. Refused stages are reported by the caller, not here.
@(private = "file")
window_abort_run :: proc(t: ^testing.T, faults: Abort_Faults, f: ^Fixture, b: ^Blocks) -> (stage: Abort_Stage) {
	NS.scoped_autoreleasepool()
	rig: Rig
	if !rig_init(t, &rig) {return .Setup}
	defer rig_destroy(t, &rig)
	if !setup(t, f, b, {}, {rich.Canvas{canvas_id = 5, title = "Window"}}) {return .Setup}
	defer teardown(t, f) // close_blocks first: a panel with blocks refuses destroy
	refusing := Fail_State{backing = context.allocator, fail_at = 1 if faults.host else 0}
	h, host_error := new(Host, fail_allocator(&refusing))
	if host_error != nil || h == nil {return .Host}
	defer free(h, fail_allocator(&refusing))
	h.panel = &f.p
	painting := Fail_State{backing = context.allocator, fail_at = 1 if faults.painter else 0}
	painter_error := rp.painter_init(&h.painter, gt.renderer(&rig.fixture), &rig.tp, fail_allocator(&painting) if faults.painter else context.allocator)
	if painter_error != .None {return .Painter}
	defer testing.expect_value(t, rp.painter_destroy(&h.painter), rp.Error.None)
	capture: rf.Frame
	if faults.frame {rig.fixture.fault.texture = 1}
	if rf.begin(&capture, &rig.fixture, {int(LOGICAL.x), int(LOGICAL.y)}) != .Ok {return .Frame}
	defer rf.release(&capture)
	frame, _, err := encode_frame(&f.p, &h.painter, capture.cmd, capture.pass, LOGICAL, {})
	if !testing.expect_value(t, err, Error.None) {return .Encode}
	testing.expect_value(t, close_blocks(&f.p), Error.Busy)
	abort_slot(h, frame)
	testing.expect(t, !h.leaked)
	testing.expect_value(t, close_blocks(&f.p), Error.None)
	return .Done
}

// The window adapter's abort path must release the drawings its frame recorded.
@(test)
editable_window_abort_retires_block_drawings :: proc(t: ^testing.T) {
	f: Fixture
	b: Blocks
	testing.expect_value(t, window_abort_run(t, {}, &f, &b), Abort_Stage.Done)
}

@(test)
editable_window_abort_releases_the_panel_after_refused_setup :: proc(t: ^testing.T) {
	cases := [3]struct {faults: Abort_Faults, stage: Abort_Stage} {
		{{painter = true}, .Painter},
		{{frame = true}, .Frame},
		{{host = true}, .Host},
	}
	for c in cases {
		f: Fixture
		b: Blocks
		testing.expect_value(t, window_abort_run(t, c.faults, &f, &b), c.stage)
		testing.expectf(t, !f.p.ready && b.self == nil, "%v: the panel or its blocks stayed live", c.stage)
	}
}

@(test)
editable_changed_drawing_save_survives_allocation_failures :: proc(t: ^testing.T) {
	f: Fixture
	b: Blocks
	if !setup(t, &f, &b, {}, {rich.Canvas{canvas_id = 6, title = "Save"}}) {return}
	defer teardown(t, &f)
	stroke(t, &f, 0, {10, 10}, {40, 20})
	expected, expected_ok := saved_json(t, &f)
	if !expected_ok {return}
	state := Fail_State{backing = context.allocator}
	failures := 0
	succeeded := false
	for n in 1 ..< 500 {
		state.count, state.fail_at = 0, n
		dst: codec.Encoded
		e := save_document(&f.p, &dst, fail_allocator(&state))
		state.fail_at = 0
		if e == .None {
			testing.expect_value(t, string(dst.bytes), expected)
			codec.encoded_destroy(&dst)
			succeeded = true
			break
		}
		failures += 1
		testing.expect_value(t, len(dst.bytes), 0)
		if !testing.expect_value(t, e, Error.Allocation) {break}
	}
	testing.expect(t, failures > 0)
	testing.expect(t, succeeded, "the sweep stopped before a success")
	final, final_ok := saved_json(t, &f)
	if !final_ok {return}
	testing.expect_value(t, final, expected)
}

// A refused insertion or relayout reports its own step and leaves nothing for the caller.
@(test)
editable_setup_unwinds_a_refused_late_step :: proc(t: ^testing.T) {
	media := []rich.Media_Kind{rich.Canvas{canvas_id = 2, title = "Late"}}
	for step in ([]Setup_Step{.Insert, .Relayout}) {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		defer mem.tracking_allocator_destroy(&track)
		state := Fail_State{backing = mem.tracking_allocator(&track)}
		f: Fixture
		b: Blocks
		r := build_blocks(t, &f, &b, {}, media, fail_allocator(&state), {&state, step})
		testing.expect_value(t, r, Setup_Result{step, .Allocation})
		testing.expectf(t, state.refused.line != 0, "%v: nothing was refused", step)
		testing.expectf(t, !f.p.ready && b.self == nil, "%v: the panel or its blocks stayed live", step)
		testing.expectf(t, len(track.allocation_map) == 0, "%v: %d allocations stayed live", step, len(track.allocation_map))
		testing.expect_value(t, len(track.bad_free_array), 0)

		state.fail_at = 0
		if !testing.expect_value(t, build_blocks(t, &f, &b, {}, media, fail_allocator(&state)), Setup_Result{}) {continue}
		teardown(t, &f)
		testing.expectf(t, len(track.allocation_map) == 0, "%v: %d allocations after the retry", step, len(track.allocation_map))
	}
}

@(test)
editable_blocks_refuse_source_panels :: proc(t: ^testing.T) {
	style, ok := test_style(t)
	if !ok {return}
	p: Panel
	if !testing.expect_value(t, init_source(&p, "", style), Error.None) {return}
	defer testing.expect_value(t, destroy(&p), Error.None)
	b: Blocks
	testing.expect_value(t, attach_blocks(&p, &b, {}), Error.Invalid)
}

// The encoding as the unindexed save produced it: a search of every row, then of every element.
@(private = "file")
reference_save :: proc(p: ^Panel, storage: runtime.Allocator) -> (out: string, ok: bool) {
	b := p.blocks
	rows := make([dynamic]d.Canvas_Doc, storage)
	if _, err := append(&rows, ..rc.canvases(&p.cmds)); err != nil {return}
	for order in 1 ..= b.changes {
		for c in b.canvases {
			if c.changed != order {continue}
			header := c.doc
			header.camera = c.saved
			replaced := false
			for &row in rows {
				if row.id == c.id {
					row = header
					replaced = true
					break
				}
			}
			if !replaced {
				if _, err := append(&rows, header); err != nil {return}
			}
		}
	}
	kept := make([dynamic]d.Canvas_Doc, storage)
	for row in rows {
		for el in rc.elements(&p.cmds) {
			if anchor, anchored := el.media.(rich.Canvas); anchored && anchor.canvas_id == row.id {
				if _, err := append(&kept, row); err != nil {return}
				break
			}
		}
	}
	view := codec.Doc_View {
		doc_format = "rich",
		text       = rc.text(&p.cmds),
		spans      = rc.spans(&p.cmds),
		blocks     = rc.blocks(&p.cmds),
		elements   = rc.elements(&p.cmds),
		canvases   = kept[:],
	}
	dst: codec.Encoded
	if codec.encode(&dst, view, storage).code != .None {return}
	defer codec.encoded_destroy(&dst)
	return copied(string(dst.bytes), storage)
}

// The elements of measure_save: n without a drawing, then one canvas block per drawing.
@(private = "file")
save_media :: proc(n, drawings: int, storage: runtime.Allocator) -> ([dynamic]rich.Media_Kind, bool) {
	media := make([dynamic]rich.Media_Kind, storage)
	for _ in 0 ..< n {
		if _, err := append(&media, rich.Custom{"k", "p"}); err != nil {return nil, false}
	}
	for i in 0 ..< drawings {
		if _, err := append(&media, rich.Canvas{canvas_id = u64(i + 1), title = "changed"}); err != nil {return nil, false}
	}
	return media, true
}

// n unreferenced pool rows, n elements without a drawing and `drawings` changed canvases, one of
// them over a pool id that appears twice and the others missing from the pool.
// Progress of one measurement. A refused snapshot is returned to the caller to report.
@(private = "file")
Save_Run :: struct {
	snapshot_refused, comparisons, sweeps: int,
}

@(private = "file")
measure_save :: proc(t: ^testing.T, n, drawings: int, saved_storage: runtime.Allocator) -> (run: Save_Run) {
	f: Fixture
	b: Blocks
	media, media_ok := save_media(n, drawings, context.temp_allocator)
	if !testing.expect(t, media_ok, "setup: the media list was not built") {return}
	if !setup(t, &f, &b, {}, media[:]) {return}
	defer teardown(t, &f)
	for i in 0 ..< n + 2 {
		id, title := pooled_row(i, n)
		if !testing.expectf(t, add_pooled(&f.p, id, title), "pool row %d was not added", i) {return}
	}
	if !testing.expect(t, pool_matches(&f.p, n), "the pool was not built") {return}
	if !testing.expect_value(t, len(b.canvases), drawings) {return}
	// First changes in the reverse of the block order.
	#reverse for c in b.canvases {
		canvas_publish(&b, c)
	}
	expected, expected_ok := reference_save(&f.p, context.temp_allocator)
	if !testing.expect(t, expected_ok, "setup: the reference encoding was not built") {return}
	total := len(rc.canvases(&f.p.cmds)) + len(rc.elements(&f.p.cmds)) + len(b.canvases)

	rc.save_work = 0
	got, got_ok := saved_json_in(&f, saved_storage)
	if !got_ok {
		run.snapshot_refused += 1
		return
	}
	work := rc.save_work
	testing.expectf(t, work <= 4 * total, "n %d, %d drawings: %d visits for %d rows, elements and canvases", n, drawings, work, total)
	testing.expectf(t, got == expected, "n %d: the encoding changed", n)
	run.comparisons += 1

	// Every refused allocation, the canvas index among them, leaves a zero or a live destination
	// and the pool alone, until the save succeeds.
	stale: codec.Encoded
	defer codec.encoded_destroy(&stale)
	if !testing.expect_value(t, codec.encode(&stale, codec.Doc_View{doc_format = "rich"}).code, codec.Error.None) {return}
	refusing := Fail_State{backing = context.allocator, fail_at = 1}
	_, kept := copied(string(stale.bytes), fail_allocator(&refusing))
	testing.expect(t, !kept, "a refused copy was reported as kept")
	old_bytes, copy_ok := copied(string(stale.bytes), context.temp_allocator)
	if !testing.expect(t, copy_ok) {return}
	for live in ([2]bool{false, true}) {
		run.sweeps += 1
		state := Fail_State{backing = context.allocator}
		refused := 0
		succeeded, index_refused := false, false
		dst: codec.Encoded
		if live {dst, stale = stale, {}}
		defer codec.encoded_destroy(&dst)
		old_data := raw_data(dst.bytes)
		for k in 1 ..< 2000 {
			state.count, state.fail_at, state.refused = 0, k, {}
			e := save_document(&f.p, &dst, fail_allocator(&state))
			state.fail_at = 0
			if e == .None {
				succeeded = true
				testing.expect_value(t, string(dst.bytes), expected)
				break
			}
			refused += 1
			index_refused ||= state.refused.procedure == "referenced_canvases"
			if !testing.expect_value(t, e, Error.Allocation) {break}
			if live {
				testing.expect(t, raw_data(dst.bytes) == old_data && string(dst.bytes) == old_bytes)
			} else {
				testing.expect(t, !dst.ready && len(dst.bytes) == 0)
			}
			testing.expect(t, pool_matches(&f.p, n), "the pool changed")
			retry: codec.Encoded
			testing.expect_value(t, save_document(&f.p, &retry, fail_allocator(&state)), Error.None)
			testing.expect_value(t, string(retry.bytes), expected)
			codec.encoded_destroy(&retry)
		}
		testing.expect(t, refused > 3)
		testing.expectf(t, succeeded, "live=%v: the sweep stopped before a success", live)
		testing.expectf(t, index_refused, "live=%v: no refusal reached the canvas index", live)
	}
	testing.expect(t, pool_matches(&f.p, n), "the pool changed")
	final, final_ok := saved_json(t, &f)
	if !final_ok {return}
	testing.expect_value(t, final, expected)
	run.comparisons += 1
	return
}

// Pool row i of measure_save: n unreferenced rows, then id 2 twice.
@(private = "file")
pooled_row :: proc(i, n: int) -> (id: u64, title: string) {
	if i < n {return u64(1000 + i), "unused"}
	return 2, "pooled-first" if i == n else "pooled-second"
}

@(private = "file")
add_pooled :: proc(p: ^Panel, id: u64, title: string) -> bool {
	cv: d.Canvas_Doc
	if d.canvas_init(&cv, id, title) != .None {return false}
	defer d.canvas_destroy(&cv)
	return rc.append_canvas(&p.cmds, &cv) == .None
}

// The whole pool in order, compared without copying it.
@(private = "file")
pool_matches :: proc(p: ^Panel, n: int) -> bool {
	rows := rc.canvases(&p.cmds)
	if len(rows) != n + 2 {return false}
	for &row, i in rows {
		id, title := pooled_row(i, n)
		if row.id != id || row.title != title {return false}
		if row.camera != (d.Canvas_Camera{0, 0, 1}) || len(d.shapes(&row)) != 0 {return false}
	}
	return true
}

@(private = "file")
copied :: proc(value: string, allocator: runtime.Allocator) -> (string, bool) {
	out, err := strings.clone(value, allocator)
	if err != nil {return "", false}
	return out, true
}

@(test)
editable_save_work_is_linear_in_rows_elements_and_canvases :: proc(t: ^testing.T) {
	for size in ([2][2]int{{24, 6}, {48, 12}}) {
		run := measure_save(t, size.x, size.y, context.temp_allocator)
		if !testing.expect(t, run.snapshot_refused == 0, "setup: the saved JSON was not copied") {return}
	}
}

// Only the measured save's copy is refused. Nothing may use the missing snapshot.
@(test)
editable_save_measurement_stops_at_a_refused_snapshot :: proc(t: ^testing.T) {
	state := Fail_State{backing = context.temp_allocator, fail_at = 1}
	testing.expect_value(t, measure_save(t, 24, 6, fail_allocator(&state)), Save_Run{snapshot_refused = 1})
	testing.expect_value(t, measure_save(t, 24, 6, context.temp_allocator), Save_Run{comparisons = 2, sweeps = 2})
}

// Temporary storage of the save oracle is refused at every allocation, apart from the save
// under test. Each refusal is an explicit failure with no partial value, and a retry succeeds.
@(test)
editable_save_oracle_refuses_incomplete_temporary_data :: proc(t: ^testing.T) {
	n, drawings := 3, 2
	media, media_ok := save_media(n, drawings, context.temp_allocator)
	if !testing.expect(t, media_ok) {return}
	f: Fixture
	b: Blocks
	if !setup(t, &f, &b, {}, media[:]) {return}
	defer teardown(t, &f)
	#reverse for c in b.canvases {
		canvas_publish(&b, c)
	}
	expected, expected_ok := reference_save(&f.p, context.temp_allocator)
	if !testing.expect(t, expected_ok && len(expected) > 0) {return}

	Step :: enum {Media, Reference, Saved}
	for step in Step {
		state := Fail_State{backing = context.temp_allocator}
		lines: [32]i32
		distinct_lines, refused := 0, 0
		succeeded := false
		for k in 1 ..< 500 {
			state.count, state.fail_at, state.refused = 0, k, {}
			storage := fail_allocator(&state)
			got: string
			ok: bool
			count := 0
			switch step {
			case .Media:
				list: [dynamic]rich.Media_Kind
				list, ok = save_media(n, 40, storage)
				count = len(list)
			case .Reference:
				got, ok = reference_save(&f.p, storage)
				count = len(got)
			case .Saved:
				got, ok = saved_json_in(&f, storage)
				count = len(got)
			}
			if state.refused.line == 0 {
				testing.expectf(t, ok, "%v: nothing was refused but the step failed", step)
				testing.expect_value(t, count, n + 40 if step == .Media else len(expected))
				if step != .Media {testing.expect_value(t, got, expected)}
				succeeded = true
				break
			}
			refused += 1
			if !testing.expectf(t, !ok && count == 0, "%v: refusal %d gave ok=%v with %d items", step, k, ok, count) {break}
			seen := false
			for line in lines[:distinct_lines] {seen ||= line == state.refused.line}
			if !seen && distinct_lines < len(lines) {
				lines[distinct_lines] = state.refused.line
				distinct_lines += 1
			}
		}
		testing.expectf(t, succeeded && refused > 0, "%v: %d refusals, succeeded %v", step, refused, succeeded)
		// Rows, kept rows, the encoding and the final copy are separate refusal sites.
		if step == .Reference {testing.expectf(t, distinct_lines >= 4, "%d reference sites", distinct_lines)}
	}
}

@(test)
format_of_selection :: proc(t: ^testing.T) {
	f: Fixture
	testing.expect_value(t, format(&f.p), Format{})
	if !fixture_init(t, &f, "first\nsecond", 1, true) {return}
	defer fixture_destroy(t, &f)
	testing.expect_value(t, format(&f.p), Format{align = .Left})
	rc.set_selection(&f.p.cmds, {0, 5})
	testing.expect(t, edit(&f.p, {kind = .Toggle_Style, style = .Bold}).changed)
	testing.expect(t, edit(&f.p, {kind = .Toggle_Style, style = .Strike}).changed)
	testing.expect(t, edit(&f.p, {kind = .Align, align = .Center}).changed)
	testing.expect_value(t, format(&f.p), Format{styles = {.Bold, .Strike}, align = .Center})
	rc.set_selection(&f.p.cmds, {6, 12})
	testing.expect_value(t, format(&f.p), Format{align = .Left})
}

@(test)
recovery_snapshot_includes_edited_canvases :: proc(t: ^testing.T) {
	f: Fixture
	b: Blocks
	if !setup(t, &f, &b, {}, {rich.Canvas{canvas_id = 9, title = "Kept"}}) {return}
	defer teardown(t, &f)
	before, ok := saved_json(t, &f)
	if !ok {return}
	stroke(t, &f, 0, {10, 10}, {40, 20})
	saved, saved_ok := saved_json(t, &f)
	if !testing.expect(t, saved_ok && saved != before) {return}

	snap: rc.Persistence_Snapshot
	_, _, _, snapshot_err := recovery_snapshot(&f.p, &snap, context.allocator)
	if !testing.expect_value(t, snapshot_err, Error.None) {return}
	defer rc.snapshot_destroy(&snap)
	stroke(t, &f, 0, {10, 50}, {40, 60})

	out: codec.Encoded
	defer codec.encoded_destroy(&out)
	if !testing.expect_value(t, rc.snapshot_encode(&snap, &out, context.allocator).code, codec.Error.None) {return}
	testing.expect_value(t, codec.json(&out), saved)
	env: codec.Doc_Envelope
	defer codec.destroy(&env)
	if !testing.expect_value(t, codec.decode(&env, codec.json(&out)).code, codec.Error.None) {return}
	wire := codec.view(&env)
	if !testing.expect_value(t, len(wire.canvases), 1) {return}
	testing.expect_value(t, len(d.shapes(&wire.canvases[0])), 1)
}

@(test)
content_stamp_counts_content_only :: proc(t: ^testing.T) {
	f: Fixture
	blocks: Blocks
	if !setup(t, &f, &blocks, {}, {rich.Canvas{canvas_id = 9, title = "Drawing"}}) do return
	defer teardown(t, &f)
	p := &f.p
	baseline := content_stamp(p)
	vp := p.vp
	vp.focused = false
	vp.bounds.width -= 8
	testing.expect_value(t, configure(p, vp, p.style).err, Error.None)
	testing.expect_value(t, content_stamp(p), baseline)
	vp.focused = true
	testing.expect_value(t, configure(p, vp, p.style).err, Error.None)
	_ = dispatch(p, {kind = .Scroll, x = vp.bounds.x + 2, y = vp.bounds.y + 2, dy = -12, precise = true})
	_ = dispatch(p, {kind = .Invalidate})
	testing.expect_value(t, content_stamp(p), baseline)

	testing.expect(t, dispatch(p, {kind = .Insert, text = "a"}).changed)
	inserted := content_stamp(p)
	testing.expect(t, inserted != baseline)
	testing.expect(t, dispatch(p, {kind = .Key, key = "z", mods = {.Command}}).changed)
	undone := content_stamp(p)
	testing.expect(t, undone != inserted)
	testing.expect_value(t, dispatch(p, {kind = .Mark, text = "あ"}).err, Error.None)
	first_mark := content_stamp(p)
	testing.expect(t, first_mark != undone && first_mark.active)
	testing.expect_value(t, dispatch(p, {kind = .Mark, text = "い"}).err, Error.None)
	second_mark := content_stamp(p)
	testing.expect(t, second_mark != first_mark && second_mark.active)
	_ = dispatch(p, {kind = .Cancel})
	cancelled := content_stamp(p)
	testing.expect(t, cancelled != second_mark && !cancelled.active)

	// Lay out the original fixture again before hitting its live drawing.
	testing.expect_value(t, configure(p, test_viewport(1), p.style).err, Error.None)
	testing.expect_value(t, layout(p), Error.None)
	stroke(t, &f, 0, {10, 10}, {40, 20})
	first_stroke := content_stamp(p)
	testing.expect(t, first_stroke != cancelled)
	stroke(t, &f, 0, {10, 50}, {40, 60})
	testing.expect(t, content_stamp(p) != first_stroke)
}
