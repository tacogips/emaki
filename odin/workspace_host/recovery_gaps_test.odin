#+test
#+build darwin
package emaki_workspace_host

import "core:fmt"
import "core:os"
import "core:strings"
import "base:runtime"
import "core:testing"
import "core:time"

import "../composer"
import dg "../diagram"
import "../editor"
import edit "../diagram_edit"
import di "../diagram_input"
import drawing "../drawing"
import draw_input "../drawing_input"
import "../recovery"
import rh "../recovery_host"
import rc "../rich_commands"
import codec "../rich_codec"
import re "../rich_editor"
import "../strip"
import sw "../strip_window"
import win "../../vendor/gekko/window"
import graph "./diagram_pane"

RECOVERED_RICH :: `{"format":"emaki-doc-v1","docFormat":"rich","language":null,"text":"aé日","spans":[],"blocks":[],"elements":[],"canvases":[]}`
GAP_DIAGRAM :: `{"cmd":"apply_ops","ops":[{"op":"add_element","id":"start","shape":"flowchart/rect","x":40,"y":40,"w":140,"h":70,"labels":{"main":"Start"}}]}`

gap_restore_answer :: proc(user: rawptr, question: rh.Question, facts: rh.Facts) -> rh.Answer {
	count := (^int)(user)
	count^ += 1
	return .Restore
}

gap_root :: proc(t: ^testing.T) -> string {
	root := os.get_env("RAVEN_RUN_DIR", context.temp_allocator)
	if root == "" do return ""
	dir, err := os.make_directory_temp(root, "gaps-XXXXXX", context.temp_allocator)
	if !testing.expect_value(t, err, nil) do return ""
	return dir
}

gap_seed :: proc(t: ^testing.T, dir, kind, body: string, path := "") -> bool {
	store: recovery.Store
	if !testing.expect_value(t, recovery.open(&store, dir, "records"), recovery.Error.None) do return false
	defer recovery.close(&store)
	key, ok := rh.key_for_path(kind, path)
	if !testing.expect(t, ok) do return false
	ref: recovery.Ref
	return testing.expect_value(t, recovery.keep(&store, key, {committed = body, generation = 1}, &ref), recovery.Error.None)
}

gap_pump :: proc(ws: ^Workspace, wait: time.Duration = 5 * time.Second) {
	start := time.tick_now()
	for time.tick_since(start) < wait {
		workspace_recovery_tick(ws, i64(time.tick_since(ws.recovery.guard.origin)))
		recovery_apply(ws)
		pending := false
		for &p in ws.recovery.panes[:ws.recovery.count] do pending ||= p.pending.ref.len != 0
		if !pending do return
		time.sleep(10 * time.Millisecond)
	}
}

gap_record_bytes :: proc(t: ^testing.T, dir: string) -> []byte {
	entries, err := os.read_all_directory_by_path(dir, context.temp_allocator)
	if !testing.expect_value(t, err, nil) do return nil
	for entry in entries {
		if !strings.has_prefix(entry.name, "rec-") do continue
		bytes, read_err := os.read_entire_file_from_path(fmt.tprintf("%s/%s", dir, entry.name), context.temp_allocator)
		if testing.expect_value(t, read_err, nil) do return bytes
	}
	testing.expect(t, false, "recovery record missing")
	return nil
}

@(test)
restore_from_visible_rich :: proc(t: ^testing.T) {
	dir := gap_root(t)
	if dir == "" do return
	defer os.remove_all(dir)
	if !gap_seed(t, dir, rh.KIND_RICH, RECOVERED_RICH) do return
	record_dir := fmt.tprintf("%s/records", dir)
	before := gap_record_bytes(t, record_dir)
	asks := 0 // lifetime: the guard borrows the count until workspace destruction
	specs := [?]Pane_Spec{{kind = .Rich, title = "Rich", rich_text = "original", width = strip.proportion(1, 1)}}
	ws: Workspace
	if !testing.expect_value(t, init(&ws, {recovery = {base = dir, below = "records", ask = gap_restore_answer, user = &asks}}, specs[:]), Error.None) do return
	defer destroy(&ws)
	p := &ws.boxes[0].panel
	viewport := re.Viewport{bounds = {0, 0, 400, 300}, clip = {0, 0, 400, 300}, focused = true,
		metrics = {width = 400, height = 300, scale = 1, pixel_w = 400, pixel_h = 300, revision = 1}}
	if !testing.expect_value(t, re.configure(p, viewport, p.style).err, re.Error.None) do return
	recovery_offer_untitled(&ws)
	gap_pump(&ws)
	testing.expect_value(t, asks, 1)
	testing.expect(t, ws.recovery.guard.message != rh.DEFERRED)
	testing.expect_value(t, rc.text(&p.cmds), "aé日")
	testing.expect(t, string(before) == string(gap_record_bytes(t, record_dir)))
}

gap_press_draw :: proc(b: ^Pane_Box) {
	b.doc.camera = drawing.camera_default()
	b.doc.tool = .Pen
	_ = draw_input.dispatch(&b.ctrl, draw_input.Set_Bounds{bounds = {present = true, value = {size = {400, 300}}}})
	_ = draw_input.dispatch(&b.ctrl, draw_input.Down{position = {10, 20}})
}

gap_finish_stroke :: proc(b: ^Pane_Box) {
	_ = draw_input.dispatch(&b.ctrl, draw_input.Move{position = {60, 80}, capture = b.ctrl.counter})
	_ = draw_input.dispatch(&b.ctrl, draw_input.Up{position = {60, 80}, capture = b.ctrl.counter})
}

gap_start_label :: proc(t: ^testing.T, b: ^Pane_Box) -> bool {
	if !testing.expect(t, diagram_viewport(b)) do return false
	el := edit.snapshot(&b.graph.session).doc.elements[0]
	camera := di.controller_camera(&b.graph.ctrl)
	x, y := dg.camera_world_to_screen_f64(camera, el.x + el.w / 2, el.y + el.h / 2)
	handled, _ := graph.event(&b.graph, di.Double_Click{pos = {x, y}})
	if !testing.expect(t, handled && graph.drafting(&b.graph)) do return false
	_, _ = graph.event(&b.graph, di.Text_Input{text = "abc123"})
	return testing.expect_value(t, string(b.graph.ctrl.draft.text[:]), "Startabc123")
}

@(test)
canvas_recovery_process :: proc(t: ^testing.T) {
	root := os.get_env("RAVEN_RUN_DIR", context.temp_allocator)
	if os.get_env("EMAKI_RECOVERY_CASE", context.temp_allocator) != "gap-canvas" do return
	width := strip.proportion(1, 2)
	specs := [?]Pane_Spec{{kind = .Draw, title = "Draw", width = width},
		{kind = .Diagram, title = "Diagram", width = width, diagram_ops = GAP_DIAGRAM}}
	ws: Workspace
	if !testing.expect_value(t, init(&ws, {recovery = {base = root, below = "records"}}, specs[:]), Error.None) do return
	defer destroy(&ws)
	draw, diagram := ws.boxes[0], ws.boxes[1]
	diagram.body = {0, 0, 400, 300}
	if !gap_start_label(t, diagram) do return
	gap_press_draw(draw)
	gap_finish_stroke(draw)
	if !testing.expect_value(t, len(drawing.shapes(&draw.doc)), 4) do return
	fmt.println("RECOVERY_READY")
	start := time.tick_now()
	for time.tick_since(start) < 8 * time.Second {
		workspace_recovery_tick(&ws, i64(time.tick_since(start)))
		time.sleep(25 * time.Millisecond)
	}
	testing.expect(t, false, "the parent never killed its child")
}

@(test)
save_request_is_answered :: proc(t: ^testing.T) {
	dir := gap_root(t)
	if dir == "" do return
	defer os.remove_all(dir)
	path := fmt.tprintf("%s/fixture.txt", dir)
	if !testing.expect_value(t, os.write_entire_file(path, "file text"), nil) do return
	before, err := os.stat(path, context.temp_allocator)
	if !testing.expect_value(t, err, nil) do return

	ws: Workspace
	app: sw.App
	defer drop_pointer_fixture(t, &ws, &app)
	if !canvas_fixture(t, &ws, &app, {.Code, .Draw, .Rich}) do return
	app.cfg.user = &ws
	ws.cfg.code_path = path
	code := ws.boxes[0]
	_, _ = editor.engine_insert_text(&code.eng, "edited buffer")
	save := win.Key{kind = .Down, key_code = win.KEY_S, modifiers = {.Command}}
	testing.expect(t, workspace_key(nil, &app, save))
	testing.expect_value(t, ws.save_note, ws.dec_keys[0])
	_ = workspace_key(nil, &app, {kind = .Down, key_code = win.KEY_ESCAPE})
	testing.expect_value(t, ws.save_note, u64(0))
	if !testing.expect_value(t, editor.engine_set_vim_enabled(&code.eng, true), editor.Error.None) do return
	for command in ([2]string{":w", ":wq"}) {
		for i in 0..<len(command) {
			testing.expect(t, sw.host_key(&app.host, {text = command[i:i+1]}, tick()))
		}
		testing.expect(t, workspace_key(nil, &app, {kind = .Down, key_code = win.KEY_RETURN}))
		if command == ":w" {
			testing.expect_value(t, ws.save_note, ws.dec_keys[0])
		} else {
			testing.expect(t, code_format_note(code) != "")
			testing.expect_value(t, ws.save_note, u64(0))
		}
	}

	focus_box(t, &ws, &app, 1)
	save.modifiers = {.Command, .Shift, .Caps_Lock}
	testing.expect(t, workspace_key(nil, &app, save))
	testing.expect_value(t, ws.save_note, ws.dec_keys[1])
	focus_box(t, &ws, &app, 2)
	testing.expect_value(t, ws.save_note, u64(0))
	panel := &ws.boxes[2].panel
	panel.focused = true
	if !testing.expect_value(t, re.dispatch(panel, {kind = .Mark, text = "かな"}).err, re.Error.None) do return
	testing.expect(t, workspace_key(nil, &app, save))
	testing.expect_value(t, ws.save_note, ws.dec_keys[2])
	testing.expect(t, panel.comp.active)
	_ = re.dispatch(panel, {kind = .Cancel})

	bytes, read_err := os.read_entire_file_from_path(path, context.temp_allocator)
	after, stat_err := os.stat(path, context.temp_allocator)
	testing.expect_value(t, read_err, nil)
	testing.expect_value(t, stat_err, nil)
	testing.expect_value(t, string(bytes), "file text")
	testing.expect_value(t, after.modification_time, before.modification_time)
}

gap_text_specs :: proc() -> [3]Pane_Spec {
	width := strip.proportion(1, 3)
	return {{kind = .Code, title = "Code", width = width}, {kind = .Rich, title = "Rich", width = width},
		{kind = .Stream, title = "Stream", width = width}}
}

gap_seed_text :: proc(t: ^testing.T, dir: string) -> bool {
	return gap_seed(t, dir, rh.KIND_TEXT, "restored code") &&
		gap_seed(t, dir, rh.KIND_RICH, RECOVERED_RICH) &&
		gap_seed(t, dir, rh.KIND_STREAM, "restored stream")
}

gap_insert :: proc(t: ^testing.T, ws: ^Workspace) -> bool {
	_, code_err := editor.engine_insert_text(&ws.boxes[0].eng, "eigenes")
	ws.boxes[1].panel.focused = true
	rich := re.dispatch(&ws.boxes[1].panel, {kind = .Insert, text = "eigenes"})
	stream := &ws.boxes[2].stream.controller
	composer.controller_set_focus(stream, true)
	_, stream_err := composer.controller_insert(stream, "eigenes")
	return testing.expect_value(t, code_err, editor.Error.None) &&
		testing.expect_value(t, rich.err, re.Error.None) &&
		testing.expect_value(t, stream_err, composer.Edit_Error.None)
}

gap_expect_restored_text :: proc(t: ^testing.T, ws: ^Workspace) {
	testing.expect_value(t, editor.engine_text(&ws.boxes[0].eng), "restored code")
	testing.expect_value(t, rc.text(&ws.boxes[1].panel.cmds), "aé日")
	testing.expect_value(t, composer.controller_draft(&ws.boxes[2].stream.controller), "restored stream")
}

@(test)
restore_keeps_newer_work :: proc(t: ^testing.T) {
	dir := gap_root(t)
	if dir == "" do return
	defer os.remove_all(dir)
	if !gap_seed_text(t, dir) do return
	{
		asks := 0 // lifetime: borrowed by the guard until workspace destruction
		specs := gap_text_specs()
		ws: Workspace
		if !testing.expect_value(t, init(&ws, {recovery = {base = dir, below = "records", ask = gap_restore_answer, user = &asks}}, specs[:]), Error.None) do return
		defer destroy(&ws)
		if !gap_insert(t, &ws) do return
		recovery_offer_untitled(&ws)
		gap_pump(&ws)
		testing.expect_value(t, asks, 1)
		gap_expect_restored_text(t, &ws)
		restored_code_undo, _ := editor.engine_undo(&ws.boxes[0].eng)
		restored_stream_undo, _ := composer.controller_undo(&ws.boxes[2].stream.controller)
		testing.expect(t, restored_code_undo && restored_stream_undo)
		testing.expect_value(t, editor.engine_text(&ws.boxes[0].eng), "eigenes")
		testing.expect_value(t, composer.controller_draft(&ws.boxes[2].stream.controller), "eigenes")
		// End with the restored state again. Closing must preserve the pre-Restore
		// records that the keeper stopped updating when it adopted the choices.
		_, _ = editor.engine_redo(&ws.boxes[0].eng)
		_, _ = composer.controller_redo(&ws.boxes[2].stream.controller)
	}
	store: recovery.Store
	if !testing.expect_value(t, recovery.open(&store, dir, "records"), recovery.Error.None) do return
	defer recovery.close(&store)
	for kind in ([3]string{rh.KIND_TEXT, rh.KIND_RICH, rh.KIND_STREAM}) {
		found, err := recovery.find(&store, kind, nil, recovery.RECORDS_MAX)
		defer recovery.found_destroy(&found)
		if !testing.expect_value(t, err, recovery.Error.None) do return
		if !testing.expect_value(t, len(found.records), 2) do continue
		own := 0
		for row in found.records {
			if kind == rh.KIND_RICH {
				env: codec.Doc_Envelope
				defer codec.destroy(&env)
				if !testing.expect_value(t, codec.decode(&env, row.committed).code, codec.Error.None) do return
				if codec.view(&env).text == "eigenes" do own += 1
			} else if row.committed == "eigenes" {
				own += 1
			}
		}
		testing.expect_value(t, own, 1)
	}
}

@(test)
restore_file_backed_code_after_edit :: proc(t: ^testing.T) {
	dir := gap_root(t)
	if dir == "" do return
	defer os.remove_all(dir)
	path := fmt.tprintf("%s/source.txt", dir)
	if !testing.expect_value(t, os.write_entire_file(path, "baseline"), nil) do return
	if !gap_seed(t, dir, rh.KIND_TEXT, "copy", path) do return
	asks := 0 // lifetime: borrowed by the guard until workspace destruction
	specs := [?]Pane_Spec{{kind = .Code, title = "Code", code_text = "baseline", width = strip.proportion(1, 1)}}
	ws: Workspace
	cfg := Config{code_path = path, recovery = {base = dir, below = "records", ask = gap_restore_answer, user = &asks}}
	if !testing.expect_value(t, init(&ws, cfg, specs[:]), Error.None) do return
	defer destroy(&ws)
	engine := &ws.boxes[0].eng
	_, err := editor.engine_insert_text(engine, "eigenes")
	if !testing.expect_value(t, err, editor.Error.None) do return
	before, copy_err := strings.clone(editor.engine_text(engine), context.temp_allocator)
	if !testing.expect_value(t, copy_err, nil) do return
	recovery_offer_named(&ws)
	gap_pump(&ws)
	testing.expect_value(t, editor.engine_text(engine), "copy")
	_, _ = editor.engine_undo(engine)
	testing.expect_value(t, editor.engine_text(engine), before)
	testing.expect_value(t, asks, 1)
	bytes, read_err := os.read_entire_file_from_path(path, context.temp_allocator)
	testing.expect_value(t, read_err, nil)
	testing.expect_value(t, string(bytes), "baseline")
}

@(test)
restore_waits_for_the_disk :: proc(t: ^testing.T) {
	dir := gap_root(t)
	if dir == "" do return
	defer os.remove_all(dir)
	if !gap_seed_text(t, dir) do return
	asks := 0 // lifetime: borrowed by the guard until workspace destruction
	specs := gap_text_specs()
	ws: Workspace
	if !testing.expect_value(t, init(&ws, {recovery = {base = dir, below = "records", ask = gap_restore_answer, user = &asks}}, specs[:]), Error.None) do return
	defer destroy(&ws)
	if !gap_insert(t, &ws) do return
	guard := &ws.recovery.guard
	guard.keeper.fault = .No_Space
	recovery_offer_untitled(&ws)
	start := time.tick_now()
	for time.tick_since(start) < 5 * time.Second {
		workspace_recovery_tick(&ws, i64(time.tick_since(guard.origin)))
		recovery_apply(&ws)
		all_failed := true
		for p in ws.recovery.panes[:ws.recovery.count] {
			status, err := recovery.owner_status(&guard.keeper, p.id)
			all_failed &&= status == .Failed && err == .Full
		}
		if all_failed do break
		time.sleep(10 * time.Millisecond)
	}
	message, _ := rh.note(guard)
	testing.expect(t, strings.contains(message, recovery.error_text(.Full)), message)
	testing.expect_value(t, rc.text(&ws.boxes[1].panel.cmds), "eigenes")
	testing.expect(t, !ws.ime_pending_detach)
	_, type_err := editor.engine_insert_text(&ws.boxes[0].eng, " more")
	testing.expect_value(t, type_err, editor.Error.None)
	testing.expect_value(t, editor.engine_text(&ws.boxes[0].eng), "eigenes more")
	guard.keeper.fault = .None
	gap_pump(&ws)
	gap_expect_restored_text(t, &ws)
	testing.expect_value(t, asks, 1)
}

gap_all_specs :: proc() -> [5]Pane_Spec {
	text := gap_text_specs()
	width := strip.proportion(1, 3)
	return {text[0], text[1], text[2], {kind = .Draw, title = "Draw", width = width},
		{kind = .Diagram, title = "Diagram", width = width, diagram_ops = GAP_DIAGRAM}}
}

gap_seed_canvases :: proc(t: ^testing.T, dir: string) -> bool {
	specs := gap_all_specs()
	ws: Workspace
	if !testing.expect_value(t, init(&ws, {}, specs[:]), Error.None) do return false
	defer destroy(&ws)
	draw, diagram := ws.boxes[3], ws.boxes[4]
	diagram.body = {0, 0, 400, 300}
	if !gap_start_label(t, diagram) do return false
	gap_press_draw(draw)
	gap_finish_stroke(draw)
	for index in 3..=4 {
		pane := Recovery_Pane{ws = &ws, index = index}
		snapshot: recovery.Snapshot
		if !testing.expect_value(t, workspace_capture(&pane, &snapshot, context.allocator), recovery.Capture.Ready) do return false
		defer recovery.snapshot_destroy(&snapshot, context.allocator)
		body, ok := snapshot.encode(snapshot.data, context.allocator)
		if !testing.expect(t, ok) do return false
		defer delete(body)
		kind := rh.KIND_DRAWING if index == 3 else rh.KIND_DIAGRAM
		if !gap_seed(t, dir, kind, body) do return false
	}
	return true
}

gap_diagram_text :: proc(b: ^Pane_Box) -> string {
	return edit.snapshot(&b.graph.session).doc.elements[0].labels[0].value
}

@(test)
restore_from_every_pane :: proc(t: ^testing.T) {
	for focus in 0..<5 {
		dir := gap_root(t)
		if dir == "" do return
		defer os.remove_all(dir)
		if !gap_seed_text(t, dir) || !gap_seed_canvases(t, dir) do return
		asks := 0 // lifetime: borrowed by the guard until workspace destruction
		specs := gap_all_specs()
		ws: Workspace
		if !testing.expect_value(t, init(&ws, {recovery = {base = dir, below = "records", ask = gap_restore_answer, user = &asks}}, specs[:]), Error.None) do return
		defer destroy(&ws)
		testing.expect_value(t, emaki_focus_for_restore(&ws, focus), Error.None)
		recovery_offer_untitled(&ws)
		gap_pump(&ws)
		gap_expect_restored_text(t, &ws)
		testing.expect_value(t, len(drawing.shapes(&ws.boxes[3].doc)), 4)
		testing.expect_value(t, gap_diagram_text(ws.boxes[4]), "Startabc123")
		testing.expect_value(t, asks, 1)
		testing.expect_value(t, ws.st.selected, ws.dec_keys[focus])
	}
}

@(private)
emaki_focus_for_restore :: proc(ws: ^Workspace, index: int) -> Error {
	for b, i in ws.boxes[:ws.nboxes] do b.focused = i == index
	return focus(ws, ws.dec_keys[index], 0)
}

@(test)
restore_waits_for_input :: proc(t: ^testing.T) {
	dir := gap_root(t)
	if dir == "" do return
	defer os.remove_all(dir)
	if !gap_seed_text(t, dir) || !gap_seed_canvases(t, dir) do return
	asks := 0 // lifetime: borrowed by the guard until workspace destruction
	specs := gap_all_specs()
	ws: Workspace
	if !testing.expect_value(t, init(&ws, {recovery = {base = dir, below = "records", ask = gap_restore_answer, user = &asks}}, specs[:]), Error.None) do return
	defer destroy(&ws)
	if !testing.expect_value(t, recovery.flush(&ws.recovery.guard.keeper, 5_000_000_000), recovery.Error.None) do return
	stream := ws.boxes[2].stream
	draw, diagram := ws.boxes[3], ws.boxes[4]
	composer.controller_set_focus(&stream.controller, true)
	testing.expect_value(t, composer.controller_set_marked(&stream.controller, "かな", {6, 6}, true, 0, 0), composer.Edit_Error.None)
	gap_press_draw(draw)
	draw.gesture.route = .Canvas
	diagram.body = {0, 0, 400, 300}
	if !gap_start_label(t, diagram) do return
	recovery_offer_untitled(&ws)
	gap_pump(&ws, 50 * time.Millisecond)
	testing.expect_value(t, ws.recovery.guard.message, rh.WAITING)
	testing.expect(t, composer.controller_marked(&stream.controller))
	testing.expect_value(t, rc.text(&ws.boxes[1].panel.cmds), "")
	testing.expect(t, !ws.ime_pending_detach)
	composer.controller_cancel_preedit(&stream.controller)

	gap_pump(&ws, 100 * time.Millisecond)
	testing.expect_value(t, rc.text(&ws.boxes[1].panel.cmds), "aé日")
	testing.expect(t, draw.ctrl.left != 0 && draw.gesture.route == .Canvas)
	testing.expect_value(t, len(drawing.shapes(&draw.doc)), 3)
	testing.expect_value(t, string(diagram.graph.ctrl.draft.text[:]), "Startabc123")
	testing.expect_value(t, gap_diagram_text(diagram), "Start")
	_ = draw_input.dispatch(&draw.ctrl, draw_input.Cancel{})
	draw.gesture = {}
	_, _ = graph.event(&diagram.graph, di.Key_Event{cmd = .Escape})

	gap_pump(&ws)
	gap_expect_restored_text(t, &ws)
	testing.expect_value(t, len(drawing.shapes(&draw.doc)), 4)
	testing.expect_value(t, gap_diagram_text(diagram), "Startabc123")
	testing.expect_value(t, asks, 1)
}

@(test)
restore_canvas_panes :: proc(t: ^testing.T) {
	from := os.get_env("EMAKI_GAP_CANVAS_RECORDS", context.temp_allocator)
	if from == "" do return
	specs := gap_all_specs()
	asks := 0 // lifetime: borrowed by the guard until workspace destruction
	ws: Workspace
	if !testing.expect_value(t, init(&ws, {recovery = {base = from, below = "records", ask = gap_restore_answer, user = &asks}}, specs[:]), Error.None) do return
	defer destroy(&ws)
	draw, diagram := ws.boxes[3], ws.boxes[4]
	draw.doc.tool, draw.doc.active_color, draw.doc.stroke_width = .Ellipse, {0.2, 0.3, 0.4, 1}, 7
	gap_press_draw(draw)
	_ = draw_input.dispatch(&draw.ctrl, draw_input.Cancel{})
	draw.doc.tool = .Ellipse
	before := draw.ctrl.counter
	recovery_offer_untitled(&ws)
	gap_pump(&ws)
	shapes := drawing.shapes(&draw.doc)
	if !testing.expect_value(t, len(shapes), 4) do return
	last_id := shapes[3].id
	testing.expect_value(t, draw.doc.tool, drawing.Draw_Tool.Ellipse)
	testing.expect_value(t, draw.doc.active_color, drawing.Rgba{0.2, 0.3, 0.4, 1})
	testing.expect_value(t, draw.doc.stroke_width, f32(7))
	testing.expect_value(t, draw.ctrl.counter, before)
	gap_press_draw(draw)
	gap_finish_stroke(draw)
	shapes = drawing.shapes(&draw.doc)
	if testing.expect_value(t, len(shapes), 5) do testing.expect(t, shapes[4].id > last_id)
	testing.expect(t, draw.ctrl.counter > before)
	testing.expect_value(t, gap_diagram_text(diagram), "Startabc123")
	_ = edit.undo(&diagram.graph.session)
	testing.expect_value(t, gap_diagram_text(diagram), "Start")
	testing.expect_value(t, asks, 1)
}

Gap_Allocation :: struct {
	backing: runtime.Allocator,
	count, fail: int,
}

gap_allocator :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int,
                      old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
	state := (^Gap_Allocation)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		state.count += 1
		if state.count == state.fail do return nil, .Out_Of_Memory
	}
	return state.backing.procedure(state.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

@(test)
draw_refuses_foreign_body :: proc(t: ^testing.T) {
	dir := gap_root(t)
	if dir == "" do return
	defer os.remove_all(dir)
	if !gap_seed(t, dir, rh.KIND_DRAWING, "{") do return
	record_dir := fmt.tprintf("%s/records", dir)
	before := gap_record_bytes(t, record_dir)
	asks := 0 // lifetime: borrowed by the guard until workspace destruction
	specs := gap_all_specs()
	ws: Workspace
	config := Config{recovery = {base = dir, below = "records", ask = gap_restore_answer, user = &asks}}
	if !testing.expect_value(t, init(&ws, config, specs[:]), Error.None) do return
	defer destroy(&ws)
	draw := ws.boxes[3]
	recovery_offer_untitled(&ws)
	gap_pump(&ws)
	testing.expect_value(t, asks, 1)
	testing.expect_value(t, ws.recovery.guard.message, rh.RESTORE_FAILED)
	testing.expect(t, string(before) == string(gap_record_bytes(t, record_dir)))
	snapshot: recovery.Snapshot
	if !testing.expect_value(t, draw_capture(draw, 1, &snapshot, context.allocator), recovery.Capture.Ready) do return
	defer recovery.snapshot_destroy(&snapshot, context.allocator)
	owned := (^drawing.Canvas_Doc)(snapshot.data)
	pair := [2]drawing.Canvas_Doc{}
	defer for &doc in pair do drawing.canvas_destroy(&doc)
	for &doc, i in pair {
		err, _ := drawing.canvas_restore(&doc, u64(i+1), "source", owned.camera, drawing.shapes(owned))
		if !testing.expect_value(t, err, drawing.Error.None) do return
	}
	baseline := draw_stamp(draw)
	for view in ([3]codec.Doc_View{
		{doc_format = "rich", canvases = pair[:]},
		{doc_format = "rich", canvases = pair[:1], text = "outside the canvas"},
		{doc_format = "rich", canvases = pair[:1]},
	}) {
		encoded: codec.Encoded
		defer codec.encoded_destroy(&encoded)
		if !testing.expect_value(t, codec.encode(&encoded, view).code, codec.Error.None) do return
		mark := "marked" if len(view.canvases) == 1 && view.text == "" else ""
		row := recovery.Record{committed = codec.json(&encoded), marked = mark}
		testing.expect(t, !draw_restore(draw, &row))
		testing.expect_value(t, draw_stamp(draw), baseline)
	}
	broken := recovery.Record{committed = "{"}
	testing.expect(t, !draw_restore(draw, &broken))

	body, ok := snapshot.encode(snapshot.data, context.allocator)
	if !testing.expect(t, ok) do return
	defer delete(body)
	row := recovery.Record{committed = body}
	original := draw.allocator
	fault := Gap_Allocation{backing = original}
	// lifetime: destroy the pane while the fault allocator still owns its live snapshot.
	defer {
		drawing.canvas_destroy(&draw.doc)
		draw.allocator = original
	}
	draw.allocator = {gap_allocator, &fault}
	if !testing.expect(t, draw_restore(draw, &row)) do return
	allocations := fault.count
	for fail in 1..=allocations {
		fault.count, fault.fail = 0, fail
		testing.expectf(t, !draw_restore(draw, &row), "allocation %d of %d", fail, allocations)
		testing.expect_value(t, draw_stamp(draw), baseline)
		testing.expect_value(t, len(drawing.shapes(&draw.doc)), 3)
	}
}

@(test)
movie_insertion_is_no_work :: proc(t: ^testing.T) {
	for edited in ([2]bool{false, true}) {
		dir := gap_root(t)
		if dir == "" do return
		defer os.remove_all(dir)
		specs := [?]Pane_Spec{{kind = .Rich, title = "Rich", width = strip.proportion(1, 1)}}
		ws: Workspace
		if !testing.expect_value(t, init(&ws, {video = "/fixtures/movie.mov", recovery = {base = dir, below = "records"}}, specs[:]), Error.None) do return
		defer destroy(&ws)
		b := ws.boxes[0]
		b.body = {0, 0, 400, 300}
		b.focused, b.panel.focused = true, true
		if edited do testing.expect_value(t, re.dispatch(&b.panel, {kind = .Insert, text = "eigenes"}).err, re.Error.None)
		ws.metrics = {width = 400, height = 300, scale = 1, pixel_w = 400, pixel_h = 300, revision = 1}
		ws.have_metrics = true
		pl := sw.Placement{
			focused = true, bounds = {0, 0, 400, 300}, clip = {0, 0, 400, 300},
			logical = {400, 300}, pixels = {400, 300}, scale = {1, 1},
		}
		if !testing.expect(t, rich_configure(b, pl) && b.video_inserted) do return
		if !testing.expect_value(t, recovery.flush(&ws.recovery.guard.keeper, 5_000_000_000), recovery.Error.None) do return
		status, _ := recovery.owner_status(&ws.recovery.guard.keeper, ws.recovery.panes[0].id)
		testing.expect_value(t, status, recovery.Status.Kept if edited else recovery.Status.Clean)
	}
}
