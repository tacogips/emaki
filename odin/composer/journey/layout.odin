#+build darwin
package main

// Second window of the journey: a normal attachment with no scene, so the equal
// panes are what draws and routes. It observes 640x420, resizes to 600x301 and
// exercises focus against a responder that can refuse to resign.

import "base:intrinsics"
import "core:fmt"
import "core:strings"
import ObjC "core:sys/darwin/ObjectiveC"
import NS "core:sys/darwin/Foundation"
import composer ".."
import document "../../document"
import native "../native"
import ime "../../../vendor/gekko/ime"
import gm "../../../vendor/gekko/gpu"
import win "../../../vendor/gekko/window"

Layout_Phase :: enum u8 {Seed, Wide, Narrow, Caret, Done, Failed}

Layout_Journey :: struct {
	adapter:    native.Adapter, // must stay first
	controller: composer.Controller,
	phase:      Layout_Phase,
	requested:  bool,
	info:       win.Capture_Info,
	retries:    int,
	start_ns:   i64,
	submitted:  int,
	step:       Caret_Step,
}
#assert(offset_of(Layout_Journey, adapter) == 0)

refusing_refuses: bool
refusing_attempts: int

refusing_accepts :: proc "c" (self: ^NS.Object, sel: NS.SEL) -> bool {return true}

refusing_resign :: proc "c" (self: ^NS.Object, sel: NS.SEL) -> bool {
	refusing_attempts += 1
	return !refusing_refuses
}

refusing_new :: proc() -> ^NS.Object {
	cls := ObjC.objc_allocateClassPair(intrinsics.objc_find_class("NSView"), "EmakiComposerRefusingResponder", 0)
	if cls == nil {return nil}
	if !bool(ObjC.class_addMethod(cls, ObjC.sel_registerName("acceptsFirstResponder"), auto_cast refusing_accepts, "B@:")) ||
	   !bool(ObjC.class_addMethod(cls, ObjC.sel_registerName("resignFirstResponder"), auto_cast refusing_resign, "B@:")) {
		ObjC.objc_disposeClassPair(cls)
		return nil
	}
	ObjC.objc_registerClassPair(cls)
	return intrinsics.objc_send(^NS.Object, intrinsics.objc_send(^NS.Object, (^NS.Object)(cls), "alloc"), "init")
}

first_responder :: proc(a: ^native.Adapter) -> rawptr {
	return intrinsics.objc_send(rawptr, a.native.window, "firstResponder")
}

hand_over :: proc(a: ^native.Adapter, witness: ^NS.Object) -> bool {
	return intrinsics.objc_send(bool, a.native.window, "makeFirstResponder:", witness) && first_responder(a) == rawptr(witness)
}

// Everything a refused or blocked request must leave alone.
Kept :: struct {
	draft, preview:     string,
	selection:          document.Selection,
	marked:             bool,
	history:            uint,
	submitted:          int,
}

kept :: proc(j: ^Layout_Journey) -> Kept {
	c := &j.controller
	return {
		strings.clone(composer.controller_draft(c), context.temp_allocator),
		strings.clone(composer.controller_preview(c), context.temp_allocator),
		composer.controller_selection(c),
		composer.controller_marked(c),
		composer.controller_history_count(c),
		j.submitted,
	}
}

// Key and input method edits, commit and discard.
attempt_edits :: proc(j: ^Layout_Journey) -> bool {
	a := &j.adapter
	view := (^NS.Object)(a.native.view)
	if !win.send_synthetic_key(a.window, .Down, 0, "z") {return false}
	str := ns_string("z")
	if str == nil {return false}
	defer intrinsics.objc_send(nil, str, "release")
	nowhere := NS._NSRange{NS.UInteger(ime.NOT_FOUND), 0}
	intrinsics.objc_send(nil, view, "insertText:replacementRange:", str, nowhere)
	intrinsics.objc_send(nil, view, "setMarkedText:selectedRange:replacementRange:", str, NS._NSRange{1, 0}, nowhere)
	intrinsics.objc_send(nil, view, "unmarkText")
	intrinsics.objc_send(nil, view, "cancelOperation:", rawptr(nil))
	return true
}

// The input method rectangle of offset zero, converted back to view points from
// the top left. All zero when the adapter answers with no rectangle.
ime_rect :: proc(a: ^native.Adapter) -> (x, top, height: f64) {
	x, top, height, _ = ime_rect_at(a, 0)
	return
}

ime_rect_at :: proc(a: ^native.Adapter, units: uint) -> (x, top, height: f64, actual: NS._NSRange) {
	view := (^NS.Object)(a.native.view)
	screen := intrinsics.objc_send(NS.Rect, view, "firstRectForCharacterRange:actualRange:", NS._NSRange{NS.UInteger(units), 0}, &actual)
	if screen.size.height == 0 {return}
	in_window := intrinsics.objc_send(NS.Rect, (^NS.Object)(a.native.window), "convertRectFromScreen:", screen)
	local := intrinsics.objc_send(NS.Rect, view, "convertRect:fromView:", in_window, (^NS.Object)(nil))
	bounds := intrinsics.objc_send(NS.Rect, view, "bounds")
	x = f64(local.origin.x - bounds.origin.x)
	top = f64(bounds.size.height - (local.origin.y - bounds.origin.y) - local.size.height)
	height = f64(local.size.height)
	return
}

focus_checks :: proc(j: ^Layout_Journey, witness: ^NS.Object, half: f64) -> bool {
	a, c := &j.adapter, &j.controller
	view := rawptr(a.native.view)
	refusing_refuses = false
	if !native.set_focus(a, true) || first_responder(a) != view {return false}
	x, top, height := ime_rect(a)
	if height <= 0 || abs(x - native.PANE_PAD) > 0.01 || abs(top - (half + native.PANE_PAD_Y)) > 0.01 {return false}

	// A stolen responder blocks edits although logical focus is still set.
	if !hand_over(a, witness) || !composer.controller_focused(c) {return false}
	if _, _, blocked := ime_rect(a); blocked != 0 {return false}
	before := kept(j)
	if !attempt_edits(j) || kept(j) != before {return false}
	if composer.controller_set_marked(c, "m", document.Selection{anchor = 1, head = 1}, false, 0, 0) != .None {return false}
	before = kept(j)
	if !before.marked || !attempt_edits(j) || kept(j) != before {return false}

	// Refused resignation rejects the programmatic and the pointer request.
	refusing_refuses = true
	attempts := refusing_attempts
	if native.set_focus(a, true) || refusing_attempts <= attempts {return false}
	if first_responder(a) != rawptr(witness) || composer.controller_focused(c) || kept(j) != before {return false}
	attempts = refusing_attempts
	if !win.send_synthetic_mouse(a.window, .Down, 100, half + 8) || refusing_attempts <= attempts {return false}
	if first_responder(a) != rawptr(witness) || composer.controller_focused(c) || kept(j) != before {return false}
	if !attempt_edits(j) || kept(j) != before {return false}

	// Programmatic grant from the witness.
	refusing_refuses = false
	if !native.set_focus(a, true) || first_responder(a) != view || !composer.controller_focused(c) {return false}
	intrinsics.objc_send(nil, (^NS.Object)(a.native.view), "cancelOperation:", rawptr(nil))
	if composer.controller_marked(c) {return false}
	before = kept(j)
	if !win.send_synthetic_key(a.window, .Down, 0, "k") || len(composer.controller_draft(c)) != len(before.draft) + 1 {return false}

	// Pointer grant from the witness places the cursor at the input origin.
	if !hand_over(a, witness) {return false}
	if !win.send_synthetic_mouse(a.window, .Down, a.editor_x, half + 8) {return false}
	if first_responder(a) != view || !composer.controller_focused(c) || composer.controller_selection(c) != document.selection_cursor(0) {return false}
	before = kept(j)
	if !win.send_synthetic_key(a.window, .Down, 0, "p") {return false}
	if composer.controller_draft(c) != strings.concatenate({"p", before.draft}, context.temp_allocator) {return false}

	// Logical blur disables input while the view stays responder.
	if !native.set_focus(a, false) || first_responder(a) != view || composer.controller_focused(c) {return false}
	before = kept(j)
	if !attempt_edits(j) || kept(j) != before {return false}
	return native.set_focus(a, true) && j.submitted == 0
}

scroll_at :: proc(j: ^Layout_Journey, pixels: i32, y: f64) -> bool {
	at := [2]f64{100, y}
	_, ok := win.send_synthetic_scroll(j.adapter.window, pixels, 0, &at)
	return ok
}

// Real events on both sides of the shared edge. Offsets return to zero.
route_checks :: proc(j: ^Layout_Journey, half: f64) -> bool {
	a, c := &j.adapter, &j.controller
	layout := &a.history_layout
	upper, lower := half - 0.5, half + 0.5
	if !native.set_focus(a, false) {return false}
	if !win.send_synthetic_mouse(a.window, .Down, 100, upper) || composer.controller_focused(c) {return false}
	if !win.send_synthetic_mouse(a.window, .Up, 100, upper) {return false}
	if !win.send_synthetic_mouse(a.window, .Down, 100, lower) || !composer.controller_focused(c) {return false}
	// The view starts at the end. sign is the wheel direction that leaves it, so
	// -sign moves toward the end of either pane.
	history_limit := native.history_content_height(layout) - half
	if layout.scroll_y != history_limit {return false}
	sign := i32(60)
	if !scroll_at(j, sign, upper) {return false}
	if layout.scroll_y == history_limit {
		sign = -sign
		if !scroll_at(j, sign, upper) {return false}
	}
	if layout.scroll_y >= history_limit || a.editor_scroll_y != 0 {return false}
	history_y := layout.scroll_y
	if !scroll_at(j, -sign, lower) || a.editor_scroll_y <= 0 || layout.scroll_y != history_y {return false}
	for _ in 0 ..< 3 {
		if !scroll_at(j, -sign * 1000, lower) || !scroll_at(j, -sign * 1000, upper) {return false}
	}
	if abs(a.editor_scroll_y - (a.editor_content_height - (half - 2 * native.PANE_PAD_Y))) > 1e-9 {return false}
	if abs(layout.scroll_y - history_limit) > 1e-9 {return false}
	for _ in 0 ..< 3 {
		if !scroll_at(j, sign * 1000, lower) || !scroll_at(j, sign * 1000, upper) {return false}
	}
	if a.editor_scroll_y != 0 || layout.scroll_y != 0 {return false}
	// The next phase starts from a followed history again.
	return scroll_at(j, -sign * 1000, upper) && layout.scroll_y == history_limit
}

// Background rows at the empty right edge and input ink below the inset.
pane_pixels :: proc(image: win.Capture_Image, height: f64) -> bool {
	w, h := image.info.width, image.info.height
	scale := f64(h) / height
	split := h / 2
	at :: proc(frame: win.Capture_Image, x, y: int) -> []u8 {
		i := (y * frame.info.width + x) * 4
		return frame.bgra[i:i + 3]
	}
	for y in ([2]int{split - 3, split - 1}) {
		if at(image, w - 4, y)[1] >= 254 {return false}
	}
	for y in ([2]int{split, split + 2}) {
		p := at(image, w - 4, y)
		if p[0] != 255 || p[1] != 255 || p[2] != 255 {return false}
	}
	dark :: proc(frame: win.Capture_Image, top, bottom, right: int) -> bool {
		for y in top ..< bottom {
			for x in 0 ..< right {
				i := (y * frame.info.width + x) * 4
				if frame.bgra[i] < 128 && frame.bgra[i + 1] < 128 && frame.bgra[i + 2] < 128 {return true}
			}
		}
		return false
	}
	return !dark(image, split, split + int(5 * scale), w) &&
		dark(image, split + int(6 * scale), split + int(40 * scale), int(120 * scale))
}

layout_fail :: proc(j: ^Layout_Journey, message: string) {
	fmt.eprintfln("composer-journey: equal panes %v: %s", j.phase, message)
	j.phase = .Failed
	if j.adapter.window != nil {win.request_close(j.adapter.window)}
}

layout_seed :: proc(j: ^Layout_Journey) -> bool {
	a, c := &j.adapter, &j.controller
	if !native.set_focus(a, true) {return false}
	applied, err := composer.controller_insert(c, strings.repeat("AAAA\n", 30, context.temp_allocator))
	if !applied || err != .None {return false}
	id, serr, ok := native.start_stream(a)
	if !ok || serr != .None {return false}
	for _ in 0 ..< 40 {
		found, aerr, aok := native.append_by_id(a, id, "line\n")
		if !aok || !found || aerr != .None {return false}
	}
	found, accepted := native.finish_by_id(a, id)
	return found && accepted
}

layout_tick :: proc(j: ^Layout_Journey) {
	if j.phase == .Done || j.phase == .Failed {return}
	a := &j.adapter
	safe, visible := window_state(a)
	if !safe {layout_fail(j, "window activated or became key"); return}
	if now_ns() - j.start_ns > WATCHDOG_NS {layout_fail(j, "watchdog expired"); return}
	if j.phase == .Seed {
		if !layout_seed(j) {layout_fail(j, "seed rejected"); return}
		j.phase = .Wide
		win.request_display(a.window)
		return
	}
	width, height := 640.0, 420.0
	if j.phase == .Narrow || j.phase == .Caret {width, height = 600, 301}
	metrics, published := win.current_metrics(a.window)
	if !published || metrics.width != width || metrics.height != height || !visible {win.request_display(a.window); return}
	if !j.requested {
		a.render.capture_info = {}
		a.render.capture_status = {}
		j.info = {}
		j.requested = true
		native.request_capture(a)
		return
	}
	if j.info.id == 0 {
		info, status := native.capture_result(a)
		if info.id == 0 {
			if !a.render.capture_requested && status != .Ok {
				j.retries += 1
				if j.retries > CAPTURE_RETRIES {layout_fail(j, "capture was never staged"); return}
				j.requested = false
			}
			win.request_display(a.window)
			return
		}
		j.info = info
	}
	status := native.poll_frame_capture(a, j.info.id)
	if status == .Pending {win.request_display(a.window); return}
	if status == .Stale && j.retries < CAPTURE_RETRIES {
		j.retries += 1
		j.requested = false
		win.request_display(a.window)
		return
	}
	if status != .Ready {layout_fail(j, "capture failed"); return}
	image, taken := native.take_frame_capture(a, j.info.id)
	if taken != .Ok {layout_fail(j, "capture take failed"); return}
	defer delete(image.bgra)
	// A frame staged before the resize settled is captured again.
	if image.info.width != metrics.pixel_w || image.info.height != metrics.pixel_h {
		j.requested = false
		win.request_display(a.window)
		return
	}
	if len(image.bgra) != image.info.width * image.info.height * 4 {layout_fail(j, "capture metadata mismatch"); return}
	half := height / 2
	if a.history_layout.history_height != half || a.editor_y != half + native.PANE_PAD_Y {layout_fail(j, "pane metrics"); return}
	if j.phase == .Caret {
		if !caret_verify(j, image, height) {layout_fail(j, fmt.tprintf("caret pixels %v", j.step)); return}
		j.step = Caret_Step(int(j.step) + 1)
		if j.step == .Finished {
			j.phase = .Done
			win.request_close(a.window)
			return
		}
		if !caret_prepare(j) {layout_fail(j, fmt.tprintf("caret setup %v", j.step)); return}
		j.requested = false
		j.retries = 0
		win.request_display(a.window)
		return
	}
	if !pane_pixels(image, height) {layout_fail(j, "pane pixels"); return}
	if !route_checks(j, half) {layout_fail(j, "event routing"); return}
	witness := layout_witness
	intrinsics.objc_send(nil, (^NS.Object)(a.native.view), "addSubview:", witness)
	focused := focus_checks(j, witness, half)
	refusing_refuses = false
	restored := native.set_focus(a, true)
	intrinsics.objc_send(nil, witness, "removeFromSuperview")
	if !focused || !restored {layout_fail(j, "responder checks"); return}
	j.requested = false
	j.retries = 0
	if j.phase == .Wide {
		j.phase = .Narrow
		if !win.resize_content_by(a.window, -40, -119) {layout_fail(j, "resize rejected"); return}
		win.request_display(a.window)
		return
	}
	if composer.controller_mode(&j.controller) == .Rich {
		if !rich_checks(j, half) {layout_fail(j, "rich draft queries"); return}
		j.phase = .Caret
		j.step = .Focused
		if !caret_prepare(j) {layout_fail(j, "caret setup"); return}
		win.request_display(a.window)
		return
	}
	j.phase = .Done
	win.request_close(a.window)
}

layout_witness: ^NS.Object

layout_submitted :: proc(user: rawptr, event: composer.Submitted) {
	(^Layout_Journey)(user).submitted += 1
}

layout_disposition :: proc(user: rawptr, sequence: u32, committed: bool) {
	base_disposition(user, sequence, committed)
	layout_tick((^Layout_Journey)(user))
}

layout_close :: proc(w: ^win.Window, user: rawptr, nat: win.Native, reason: win.Reason) {
	base_close(w, user, nat, reason)
	j := (^Layout_Journey)(user)
	if !native.detach(&j.adapter) {j.phase = .Failed}
}

layout_init :: proc(w: ^win.Window, user: rawptr, nat: win.Native, renderer: ^gm.Renderer) -> bool {
	j := (^Layout_Journey)(user)
	j.start_ns = now_ns()
	return native.attach(&j.adapter, &j.controller, w, nat, layout_submitted, j)
}

run_layout :: proc(mode: composer.Mode) -> int {
	j := new(Layout_Journey)
	defer free(j)
	config := composer.config_default()
	config.mode = mode
	if composer.controller_init(&j.controller, config) != .None {return 1}
	defer composer.controller_destroy(&j.controller)
	layout_witness = refusing_new()
	if layout_witness == nil {return 1}
	defer intrinsics.objc_send(nil, layout_witness, "release")
	hooks := native.routing_hooks(win.Hooks{init = layout_init})
	base_disposition = hooks.disposition
	base_close = hooks.close
	hooks.disposition = layout_disposition
	hooks.close = layout_close
	result := win.run(win.Config{
		title = "Composer panes", width = WINDOW_W, height = WINDOW_H,
		nonactivating = true, capture_drawable = true,
		key_mode = .Text_Client, installer = layout_install,
	}, hooks, &j.adapter)
	if !win.result_ok(result) || result.gpu.failed != 0 || j.phase != .Done {
		fmt.eprintfln("composer-journey: equal panes incomplete at %v %v", j.phase, result.failure)
		return 1
	}
	return 0
}
