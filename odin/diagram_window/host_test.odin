#+build darwin
#+test
package emaki_diagram_window

// Headless callback tests: the production hooks run on a Host with no AppKit window and
// no Metal resources, driven by synthetic native event values (nil AppKit events).

import "core:strings"
import "core:testing"
import dg "../diagram"
import edit "../diagram_edit"
import input "../diagram_input"
import window "../../vendor/gekko/window"

TWO_BOXES :: `{"k":"doc","v":1,"id":"two","title":"Two","libraries":["flowchart"]}` + "\n" + `{"k":"el","id":"box","shape":"flowchart/rect","x":40,"y":40,"w":100,"h":100,"z":"a","style":{"fill":"#ff0000"}}` + "\n" + `{"k":"el","id":"other","shape":"flowchart/rect","x":200,"y":40,"w":100,"h":100,"z":"b","style":{"fill":"#0000ff"}}` + "\n"
ZOOM_BOXES :: `{"k":"doc","v":1,"id":"zoom","title":"Zoom","libraries":["flowchart"]}` + "\n" + `{"k":"el","id":"red","shape":"flowchart/rect","x":210,"y":170,"w":100,"h":80,"z":"a","style":{"fill":"#ff0000"}}` + "\n" + `{"k":"el","id":"blue","shape":"flowchart/rect","x":620,"y":395,"w":90,"h":60,"z":"b","style":{"fill":"#0000ff"}}` + "\n"

ptr :: proc(h: ^Host, kind: window.Pointer_Kind, x, y: f64, clicks := 1, mods: window.Modifiers = {}) {
	host_pointer(nil, h, window.Pointer{kind = kind, x = x, y = y, click_count = clicks, modifiers = mods})
}

press :: proc(h: ^Host, code: u16, mods: window.Modifiers = {}, chars := "", kind := window.Key_Kind.Down) -> bool {
	h.synth_chars = chars
	defer h.synth_chars = ""
	return host_key(nil, h, window.Key{kind = kind, key_code = code, modifiers = mods})
}

gen_of :: proc(h: ^Host) -> u64 {
	return edit.snapshot(&h.sess).generation
}

x_of :: proc(h: ^Host, id: string) -> f64 {
	for el in edit.snapshot(&h.sess).doc.elements {
		if el.id == id {
			return el.x
		}
	}
	return -1
}

count_of :: proc(h: ^Host) -> int {
	return len(edit.snapshot(&h.sess).doc.elements)
}

open_or_fail :: proc(t: ^testing.T, source: string, read_only := false) -> ^Host {
	h, ok := host_make_open(source, read_only)
	testing.expect(t, ok, "open")
	return h
}

expect_lc :: proc(t: ^testing.T, h: ^Host, what: string) {
	ok, why := lc_invariants(&h.lc)
	testing.expectf(t, ok, "%s: %s", what, why)
}

drag_box :: proc(h: ^Host, from_x, to_x: f64) {
	ptr(h, .Down, from_x, 90)
	ptr(h, .Drag, (from_x + to_x) / 2, 90)
	ptr(h, .Drag, to_x, 90)
	ptr(h, .Up, to_x, 90)
}

@(test)
open_binds_one_authority :: proc(t: ^testing.T) {
	h := open_or_fail(t, SMOKE_FIXTURE)
	if h == nil {return}
	defer host_free(h)
	testing.expect(t, host_single_authority(h))
	testing.expect(t, h.binding.session_epoch != 0 && h.binding.catalog_epoch != 0)
	testing.expect_value(t, h.lc.epoch, h.binding.session_epoch)
	testing.expect(t, h.ctrl.bound && h.ctrl.binding.session == &h.sess)
	testing.expect(t, h.display_requests >= 1)
	// Epochs are fresh for every owner, even at the same address.
	h2 := open_or_fail(t, SMOKE_FIXTURE)
	if h2 == nil {return}
	defer host_free(h2)
	testing.expect(t, h2.binding.session_epoch != h.binding.session_epoch)
	testing.expect(t, h2.binding.catalog_epoch != h.binding.catalog_epoch)
	expect_lc(t, h, "open")
}

@(test)
malformed_jsonl_reports_the_line :: proc(t: ^testing.T) {
	h, h_err := host_make(false)
	assert(h_err == nil)
	defer host_free(h)
	bad := `{"k":"doc","v":1,"id":"d","title":"t","libraries":["flowchart"]}` + "\n" + `{"k":"el",` + "\n"
	testing.expect(t, !host_open_document(h, bad, "x.jsonl"))
	testing.expect(t, strings.contains(diag_text(h), "x.jsonl:2"), diag_text(h))
	testing.expect(t, .Session not_in h.up && .Controller not_in h.up)
}

@(test)
valid_open_survives_freeing_the_parse_buffers :: proc(t: ^testing.T) {
	// The source string is released right after opening; the session owns its copy.
	buf, err := strings.clone(SMOKE_FIXTURE)
	testing.expect(t, err == nil)
	h, h_err := host_make(false)
	assert(h_err == nil)
	defer host_free(h)
	testing.expect(t, host_open_document(h, buf, "x"))
	delete(buf)
	testing.expect_value(t, x_of(h, "box"), 40.0)
	testing.expect_value(t, len(edit.snapshot(&h.sess).doc.elements[0].id), 3)
}

@(test)
move_undo_redo_through_the_hooks :: proc(t: ^testing.T) {
	h := open_or_fail(t, SMOKE_FIXTURE)
	if h == nil {return}
	defer host_free(h)
	session := &h.sess
	epoch := h.binding.session_epoch
	gen0 := gen_of(h)
	req0 := h.display_requests
	ptr(h, .Down, 90, 90)
	ptr(h, .Drag, 150, 90)
	ptr(h, .Drag, 210, 90)
	testing.expect_value(t, x_of(h, "box"), 40.0) // preview only
	testing.expect(t, h.display_requests > req0, "the preview invalidates")
	ptr(h, .Up, 210, 90)
	testing.expect_value(t, x_of(h, "box"), 160.0)
	testing.expect(t, gen_of(h) > gen0)
	testing.expect_value(t, h.lc.gen, gen_of(h))
	testing.expect(t, !h.lc.clean)
	expect_lc(t, h, "after move")
	testing.expect(t, press(h, window.KEY_Z, {.Command}))
	testing.expect_value(t, x_of(h, "box"), 40.0)
	testing.expect(t, h.lc.clean, "undo back to the original content is clean though the generation advanced")
	testing.expect(t, press(h, window.KEY_Z, {.Command, .Shift}))
	testing.expect_value(t, x_of(h, "box"), 160.0)
	testing.expect(t, !h.lc.clean)
	// One stable session, identical epochs, through edit, history and presentation.
	testing.expect(t, session == &h.sess && h.binding.session == session)
	testing.expect_value(t, h.binding.session_epoch, epoch)
	testing.expect(t, host_single_authority(h))
	expect_lc(t, h, "after redo")
}

@(test)
outside_release_and_orphan_events :: proc(t: ^testing.T) {
	h := open_or_fail(t, SMOKE_FIXTURE)
	if h == nil {return}
	defer host_free(h)
	gen0 := gen_of(h)
	ptr(h, .Up, 90, 90) // orphan release
	testing.expect_value(t, gen_of(h), gen0)
	ptr(h, .Drag, 100, 100) // drag without press
	testing.expect_value(t, gen_of(h), gen0)
	ptr(h, .Down, 90, 90)
	ptr(h, .Drag, 210, 90)
	ptr(h, .Up, -20, -20) // outside the canvas: Pointer_Exit, no commit
	testing.expect_value(t, x_of(h, "box"), 40.0)
	testing.expect_value(t, gen_of(h), gen0)
	testing.expect(t, !h.capture)
	// Stale tokens never touch a newer gesture.
	ptr(h, .Down, 90, 90)
	st := dispatch(h, input.Pointer_Move{pos = {150, 90}, token = h.token + 99})
	testing.expect_value(t, st, input.Status.Stale)
	ptr(h, .Up, 90, 90)
	expect_lc(t, h, "outside")
}

@(test)
nonfinite_and_out_of_range_pointers_are_ignored :: proc(t: ^testing.T) {
	h := open_or_fail(t, SMOKE_FIXTURE)
	if h == nil {return}
	defer host_free(h)
	zero := f64(0)
	nan := zero / zero
	before := h.ctrl.overlay_rev
	ptr(h, .Down, nan, 5)
	ptr(h, .Down, 1.0e12, 5)
	testing.expect(t, !h.capture)
	testing.expect_value(t, h.ctrl.overlay_rev, before)
	host_scroll(nil, h, window.Scroll{x = nan, y = 0, dy = 1})
	testing.expect_value(t, h.ctrl.overlay_rev, before)
}

@(test)
read_only_preserves_document_history_and_disk :: proc(t: ^testing.T) {
	h := open_or_fail(t, SMOKE_FIXTURE, true)
	if h == nil {return}
	defer host_free(h)
	gen0 := gen_of(h)
	drag_box(h, 90, 210)
	testing.expect_value(t, x_of(h, "box"), 40.0)
	testing.expect(t, press(h, window.KEY_A, {.Command}))
	testing.expect(t, press(h, window.KEY_DELETE)) // delete is consumed and refused
	testing.expect(t, press(h, window.KEY_Z, {.Command}))
	testing.expect(t, press(h, window.KEY_Z, {.Command, .Shift}))
	testing.expect(t, press(h, window.KEY_H))
	testing.expect(t, press(h, window.KEY_V))
	testing.expect(t, press(h, window.KEY_2))
	testing.expect(t, press(h, window.KEY_3))
	testing.expect(t, press(h, window.KEY_4))
	testing.expect(t, press(h, window.KEY_RIGHT_BRACKET))
	testing.expect_value(t, h.ctrl.tool, input.Tool_Kind.Select)
	testing.expect(t, press(h, window.KEY_S, {.Command}))
	testing.expect_value(t, gen_of(h), gen0)
	testing.expect_value(t, count_of(h), 1)
	testing.expect_value(t, h.io_calls, 0)
	testing.expect_value(t, h.lc.baseline, u64(1))
	hi := edit.history_info(&h.sess, false)
	testing.expect(t, !hi.can_undo && !hi.can_redo)
	// Navigation stays available.
	testing.expect(t, press(h, window.KEY_EQUAL, {.Shift}))
	testing.expect(t, press(h, window.KEY_1))
	expect_lc(t, h, "read-only")
}

@(test)
label_draft_edits_commits_and_cancels :: proc(t: ^testing.T) {
	h := open_or_fail(t, SMOKE_FIXTURE)
	if h == nil {return}
	defer host_free(h)
	gen0 := gen_of(h)
	ptr(h, .Down, 90, 90, 2) // double click opens the label draft
	ptr(h, .Up, 90, 90, 2)
	testing.expect(t, h.ctrl.draft.active)
	testing.expect_value(t, gen_of(h), gen0)
	testing.expect(t, press(h, 0, {}, "a"))
	testing.expect(t, press(h, window.KEY_SPACE, {}, " "))
	testing.expect(t, press(h, 0, {}, "é日"))
	testing.expect(t, press(h, window.KEY_H, {}, "h")) // a tool shortcut is text while drafting
	testing.expect(t, press(h, window.KEY_Z, {.Command}, "z")) // undo is swallowed
	testing.expect(t, press(h, 0)) // nil event: no characters, swallowed
	testing.expect_value(t, string(h.ctrl.draft.text[:]), "a é日h")
	testing.expect(t, press(h, window.KEY_DELETE)) // removes one scalar
	testing.expect_value(t, string(h.ctrl.draft.text[:]), "a é日")
	// The overlay carries the draft.
	fr: input.Frame
	testing.expect_value(t, input.frame_build(&h.ctrl, &fr, context.allocator), input.Status.Ok)
	label, has := fr.overlay.editing_label.?
	testing.expect(t, has && label.text == "a é日")
	input.frame_destroy(&fr)
	testing.expect(t, press(h, window.KEY_RETURN))
	testing.expect(t, !h.ctrl.draft.active)
	testing.expect(t, gen_of(h) > gen0)
	found := false
	for l in edit.snapshot(&h.sess).doc.elements[0].labels {
		if l.value == "a é日" {
			found = true
		}
	}
	testing.expect(t, found, "the committed label is in the document")
	// Cancel keeps the document.
	gen1 := gen_of(h)
	ptr(h, .Down, 90, 90, 2)
	ptr(h, .Up, 90, 90, 2)
	testing.expect(t, h.ctrl.draft.active)
	testing.expect(t, press(h, 0, {}, "zzz"))
	testing.expect(t, press(h, window.KEY_ESCAPE))
	testing.expect(t, !h.ctrl.draft.active)
	testing.expect_value(t, gen_of(h), gen1)
	expect_lc(t, h, "labels")
}

@(test)
scroll_pans_zooms_and_requests_display :: proc(t: ^testing.T) {
	h := open_or_fail(t, SMOKE_FIXTURE)
	if h == nil {return}
	defer host_free(h)
	cam0 := input.controller_camera(&h.ctrl)
	req0 := h.display_requests
	host_scroll(nil, h, window.Scroll{x = 100, y = 100, dx = -20, dy = -30, precise = true})
	cam1 := input.controller_camera(&h.ctrl)
	testing.expect(t, cam1 != cam0, "a wheel scroll pans")
	testing.expect(t, h.display_requests > req0)
	host_scroll(nil, h, window.Scroll{x = 100, y = 100, dy = 3, precise = false, modifiers = {.Command}})
	cam2 := input.controller_camera(&h.ctrl)
	testing.expect(t, cam2.zoom != cam1.zoom, "Command + wheel zooms")
	testing.expect(t, press(h, window.KEY_0)) // fit
	testing.expect(t, press(h, window.KEY_MINUS))
	testing.expect(t, press(h, window.KEY_EQUAL, {.Shift}))
	expect_lc(t, h, "scroll")
}

@(test)
scroll_zoom_preserves_off_center_anchor_after_pan :: proc(t: ^testing.T) {
 h := open_or_fail(t, ZOOM_BOXES, true)
	if h == nil {return}
	defer host_free(h)
	host_scroll(nil, h, window.Scroll{x = 480, y = 320, dx = -40, dy = 20, precise = true})
	pan := input.controller_camera(&h.ctrl)
	x0, y0 := dg.camera_screen_to_world_f64(pan, 220, 230)
	testing.expect(t, pan.zoom == 10000 && pan.pan_x == 4000 && pan.pan_y == -2000, "pan matches the scripted displacement")
	testing.expect(t, abs(x0-260) < 0.05 && abs(y0-210) < 0.05, "cursor is over the red node center")
	host_scroll(nil, h, window.Scroll{x = 220, y = 230, dy = 20, precise = true, modifiers = {.Command}})
	zoom := input.controller_camera(&h.ctrl)
	testing.expect(t, zoom.zoom == 12214, "zoom matches exp(0.2) rounded to fixed point")
	x1, y1 := dg.camera_screen_to_world_f64(zoom, 220, 230)
	testing.expect(t, zoom.zoom > pan.zoom, "wheel increases scale")
	testing.expect(t, abs(x1-x0) < 0.05 && abs(y1-y0) < 0.05, "wheel keeps the cursor anchor")
	host_scroll(nil, h, window.Scroll{x = 220, y = 230, dy = -20, precise = true, modifiers = {.Command}})
	reverse := input.controller_camera(&h.ctrl)
	x2, y2 := dg.camera_screen_to_world_f64(reverse, 220, 230)
	testing.expect(t, abs(x2-x0) < 0.05 && abs(y2-y0) < 0.05, "reverse keeps the anchor")
	testing.expect(t, abs(i64(reverse.zoom)-i64(pan.zoom)) <= 2, "reverse restores scale")
	testing.expect(t, abs(reverse.pan_x-pan.pan_x) <= 5 && abs(reverse.pan_y-pan.pan_y) <= 5, "reverse restores pan")
}

@(test)
resize_scale_change_and_zero_extent :: proc(t: ^testing.T) {
	h := open_or_fail(t, SMOKE_FIXTURE)
	if h == nil {return}
	defer host_free(h)
	dsc0 := h.lc.dsc
	m := HEADLESS_METRICS
	m.scale = 2 // scale only: same logical size
	m.pixel_w, m.pixel_h = 800, 600
	m.revision = 2
	host_resize(nil, h, m)
	testing.expect(t, h.lc.dsc > dsc0, "scale-only changes invalidate too")
	zero := m
	zero.width, zero.height = 0, 0
	zero.revision = 3
	host_resize(nil, h, zero)
	testing.expect(t, h.lc.susp)
	d, _ := lc_begin_draw(&h.lc, 1, metrics_ok(zero))
	testing.expect_value(t, d, Draw_Decision.Suspend)
	reqs := h.display_requests
	host_resize(nil, h, m)
	testing.expect(t, !h.lc.susp)
	testing.expect(t, h.display_requests > reqs, "valid metrics resume drawing")
	expect_lc(t, h, "resize")
}

@(test)
focus_loss_clears_capture_and_space :: proc(t: ^testing.T) {
	h := open_or_fail(t, SMOKE_FIXTURE)
	if h == nil {return}
	defer host_free(h)
	testing.expect(t, press(h, window.KEY_SPACE, {}, " "))
	testing.expect(t, h.space)
	ptr(h, .Down, 90, 90)
	testing.expect(t, h.capture)
	host_focus(nil, h, false)
	testing.expect(t, !h.space && !h.capture)
	gen0 := gen_of(h)
	ptr(h, .Up, 90, 90) // the release after blur is an orphan
	testing.expect_value(t, gen_of(h), gen0)
	testing.expect(t, press(h, window.KEY_SPACE, {}, "", .Up) == false, "an unmatched Space up is not consumed")
	expect_lc(t, h, "focus")
}

@(test)
multi_select_marquee_delete_insert_and_undo :: proc(t: ^testing.T) {
	h := open_or_fail(t, TWO_BOXES)
	if h == nil {return}
	defer host_free(h)
	// Marquee over both boxes.
	ptr(h, .Down, 10, 10)
	ptr(h, .Drag, 150, 100)
	ptr(h, .Drag, 330, 160)
	ptr(h, .Up, 330, 160)
	testing.expect_value(t, len(input.controller_selection(&h.ctrl)), 2)
	// Select all keeps both, a drag moves both together.
	testing.expect(t, press(h, window.KEY_A, {.Command}))
	testing.expect_value(t, len(input.controller_selection(&h.ctrl)), 2)
	ptr(h, .Down, 90, 90)
	ptr(h, .Drag, 100, 90)
	ptr(h, .Up, 100, 90)
	testing.expect_value(t, x_of(h, "box"), 50.0)
	testing.expect_value(t, x_of(h, "other"), 210.0)
	// Delete both, then undo restores them.
	testing.expect(t, press(h, window.KEY_DELETE))
	testing.expect_value(t, count_of(h), 0)
	testing.expect(t, press(h, window.KEY_Z, {.Command}))
	testing.expect_value(t, count_of(h), 2)
	// Insert with the shape tool.
	testing.expect(t, press(h, window.KEY_2))
	testing.expect_value(t, h.ctrl.tool, input.Tool_Kind.Insert)
	ptr(h, .Down, 20, 200)
	ptr(h, .Drag, 100, 260)
	ptr(h, .Up, 100, 260)
	testing.expect_value(t, count_of(h), 3)
	// Both connector tools can be selected and cycled.
	testing.expect(t, press(h, window.KEY_3))
	testing.expect_value(t, h.ctrl.tool, input.Tool_Kind.Connect_Straight)
	testing.expect(t, press(h, window.KEY_4))
	testing.expect_value(t, h.ctrl.tool, input.Tool_Kind.Connect_Orthogonal)
	testing.expect(t, press(h, window.KEY_1))
	testing.expect_value(t, h.ctrl.tool, input.Tool_Kind.Select)
	testing.expect(t, press(h, window.KEY_2))
	first, cerr := strings.clone(h.ctrl.tool_shape) // the controller frees its copy on the next switch
	testing.expect(t, cerr == nil)
	defer delete(first)
	testing.expect(t, len(first) > 0)
	testing.expect(t, press(h, window.KEY_RIGHT_BRACKET))
	testing.expect(t, h.ctrl.tool_shape != first, "brackets cycle the catalog shapes")
	testing.expect(t, press(h, window.KEY_LEFT_BRACKET))
	testing.expect_value(t, h.ctrl.tool_shape, first)
	expect_lc(t, h, "multi")
}

@(test)
resize_handle_and_flip :: proc(t: ^testing.T) {
	h := open_or_fail(t, SMOKE_FIXTURE)
	if h == nil {return}
	defer host_free(h)
	// Select, then drag the bottom-right resize handle.
	ptr(h, .Down, 90, 90)
	ptr(h, .Up, 90, 90)
	testing.expect_value(t, len(input.controller_selection(&h.ctrl)), 1)
	gen0 := gen_of(h)
	ptr(h, .Down, 140, 140)
	ptr(h, .Drag, 160, 170)
	ptr(h, .Up, 180, 190)
	el := edit.snapshot(&h.sess).doc.elements[0]
	testing.expect(t, gen_of(h) > gen0 && el.w > 100 && el.h > 100, "the corner handle resizes")
	// Flip the selection and undo it.
	gen1 := gen_of(h)
	testing.expect(t, press(h, window.KEY_H))
	testing.expect(t, gen_of(h) > gen1)
	testing.expect(t, edit.snapshot(&h.sess).doc.elements[0].flip_x)
	testing.expect(t, press(h, window.KEY_Z, {.Command}))
	testing.expect(t, !edit.snapshot(&h.sess).doc.elements[0].flip_x)
	expect_lc(t, h, "flip")
}

@(test)
nested_dispatch_is_refused_without_state_change :: proc(t: ^testing.T) {
	h := open_or_fail(t, SMOKE_FIXTURE)
	if h == nil {return}
	defer host_free(h)
	h.busy = true
	before := h.nested_dropped
	st := dispatch(h, input.Key_Event{cmd = .Select_All})
	testing.expect(t, st != .Ok)
	testing.expect_value(t, h.nested_dropped, before + 1)
	ptr(h, .Down, 90, 90) // routed through dispatch: dropped
	testing.expect(t, !h.capture)
	h.busy = false
}

@(test)
close_stops_all_admission :: proc(t: ^testing.T) {
	h := open_or_fail(t, SMOKE_FIXTURE)
	if h == nil {return}
	defer host_free(h)
	lc_close(&h.lc)
	gen0 := gen_of(h)
	drag_box(h, 90, 210)
	testing.expect(t, !press(h, window.KEY_Z, {.Command}))
	testing.expect_value(t, gen_of(h), gen0)
	host_save(h)
	testing.expect_value(t, h.io_calls, 0)
	testing.expect(t, !host_accepting(h))
}
