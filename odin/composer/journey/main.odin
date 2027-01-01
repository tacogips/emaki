#+build darwin
package main

// Native composer journey. A real non-activating AppKit window is opened through the
// public Gekko window API, the production adapter is attached, and every step is driven
// through the production key path (synthetic NSEvents routed by Gekko into the adapter's
// text client) or the adapter's public stream API. After each step the completed GPU
// drawable is captured and exported with an independent state record. A separate oracle
// (tests/native_parity/run.py) judges the exported bytes; this program asserts nothing
// about pixels.
//
//   composer-journey --native-composer-journey code|rich SCRATCH

import "base:intrinsics"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"
import composer ".."
import document "../../document"
import ime "../../../vendor/gekko/ime"
import native "../native"
import gm "../../../vendor/gekko/gpu"
import ui "../../../vendor/gekko/ui"
import win "../../../vendor/gekko/window"

JOURNEY_ENABLED :: #config(EMAKI_NATIVE_JOURNEY, false)

WINDOW_W :: 640.0
WINDOW_H :: 420.0
HISTORY_H :: 260.0
WATCHDOG_NS :: i64(90_000_000_000)

// Japanese text plus a supplementary-plane character (U+20BB7).
TYPED_TEXT :: "日本語𠮷"
CHUNK_A :: "ストリーム"
CHUNK_B :: "𠮷b"

CAPTURE_RETRIES :: 5
COMMAND_FLAG :: u64(1 << 20)

// The steps after Finished assert their end state in perform from the product itself.
Step :: enum u8 { Initial, Empty, Typed, Submitted, Streamed, Finished, Newline, Modified, Marked, Committed, Discarded, Pointer, Scrolled, Done, Failed }

Journey :: struct {
	adapter:         native.Adapter, // must stay first: Gekko hands the adapter back as the user pointer
	controller:      composer.Controller,
	scene:           ui.Window,
	scratch:         string,
	mode:            composer.Mode,
	step:            Step,
	acted:           bool,
	retries:         int,
	start_ns:        i64,
	info:            win.Capture_Info,
	submitted_count: int,
	submitted_id:    u64,
	submitted_text:  string,
	stream_id:       u64,
	message:         string,
}
#assert(offset_of(Journey, adapter) == 0)

journey_observer: ^NS.Object
journey_focus_transition: bool
base_disposition: proc(user: rawptr, sequence: u32, committed: bool)
base_close: proc(w: ^win.Window, user: rawptr, nat: win.Native, reason: win.Reason)

focus_note :: proc "c" (self: ^NS.Object, sel: NS.SEL, note: ^NS.Notification) {
	journey_focus_transition = true
}

witness_install :: proc() -> bool {
	journey_focus_transition = false
	cls := ObjC.objc_allocateClassPair(intrinsics.objc_find_class("NSObject"), "EmakiComposerJourneyFocusWitness", 0)
	if cls == nil {return false}
	if !bool(ObjC.class_addMethod(cls, ObjC.sel_registerName("focusChanged:"), auto_cast focus_note, "v@:@")) {ObjC.objc_disposeClassPair(cls); return false}
	ObjC.objc_registerClassPair(cls)
	journey_observer = intrinsics.objc_send(^NS.Object, intrinsics.objc_send(^NS.Object, (^NS.Object)(cls), "alloc"), "init")
	center := intrinsics.objc_send(^NS.Object, (^NS.Object)(intrinsics.objc_find_class("NSNotificationCenter")), "defaultCenter")
	if journey_observer == nil || center == nil {return false}
	names := [2]cstring{"NSApplicationDidBecomeActiveNotification", "NSWindowDidBecomeKeyNotification"}
	for name in names {
		n := intrinsics.objc_send(^NS.Object, (^NS.Object)(intrinsics.objc_find_class("NSString")), "stringWithUTF8String:", name)
		if n == nil {witness_remove(); return false}
		intrinsics.objc_send(nil, center, "addObserver:selector:name:object:", journey_observer, ObjC.sel_registerName("focusChanged:"), n, (^NS.Object)(nil))
	}
	return true
}

witness_remove :: proc() {
	if journey_observer == nil {return}
	center := intrinsics.objc_send(^NS.Object, (^NS.Object)(intrinsics.objc_find_class("NSNotificationCenter")), "defaultCenter")
	intrinsics.objc_send(nil, center, "removeObserver:", journey_observer)
	intrinsics.objc_send(nil, journey_observer, "release")
	journey_observer = nil
}

now_ns :: proc() -> i64 {return i64(time.tick_now()._nsec)}

fail :: proc(j: ^Journey, message: string) {
	if j.step != .Failed {
		j.message = message
		j.step = .Failed
		fmt.eprintfln("composer-journey: %s", message)
	}
	if j.adapter.window != nil {win.request_close(j.adapter.window)}
}

on_submitted :: proc(user: rawptr, event: composer.Submitted) {
	j := (^Journey)(user)
	j.submitted_count += 1
	j.submitted_id = event.id
	delete(j.submitted_text)
	j.submitted_text = strings.clone(event.text)
}

// The window must never have become active or key while the journey ran.
window_state :: proc(a: ^native.Adapter) -> (safe, visible: bool) {
	application := intrinsics.objc_send(^NS.Object, (^NS.Object)(intrinsics.objc_find_class("NSApplication")), "sharedApplication")
	nw := (^NS.Object)(a.native.window)
	if application == nil || nw == nil {return false, false}
	active := intrinsics.objc_send(bool, application, "isActive")
	key := intrinsics.objc_send(^NS.Object, application, "keyWindow") != nil || intrinsics.objc_send(bool, nw, "isKeyWindow")
	visible = intrinsics.objc_send(bool, nw, "isVisible") && (u64(intrinsics.objc_send(NS.UInteger, nw, "occlusionState")) & 2) != 0
	return !active && !key && !journey_focus_transition, visible
}

hex :: proc(s: string) -> string {
	b: strings.Builder
	strings.builder_init(&b, context.temp_allocator)
	for c in transmute([]u8)s {fmt.sbprintf(&b, "%02x", c)}
	return strings.to_string(b)
}

// Record state straight from the product, independently of what was painted.
state_record :: proc(j: ^Journey, image: win.Capture_Image) -> string {
	c := &j.controller
	b: strings.Builder
	strings.builder_init(&b, context.temp_allocator)
	responder := intrinsics.objc_send(rawptr, j.adapter.native.window, "firstResponder") == rawptr(j.adapter.native.view)
	fmt.sbprintfln(&b, "step=%v", j.step)
	fmt.sbprintfln(&b, "mode=%v", composer.controller_mode(c))
	fmt.sbprintfln(&b, "sequence=%v", image.info.sequence)
	fmt.sbprintfln(&b, "width=%v", image.info.width)
	fmt.sbprintfln(&b, "height=%v", image.info.height)
	fmt.sbprintfln(&b, "focused=%v", composer.controller_focused(c))
	fmt.sbprintfln(&b, "responder=%v", responder)
	fmt.sbprintfln(&b, "draft=%s", hex(composer.controller_draft(c)))
	fmt.sbprintfln(&b, "count=%v", composer.controller_history_count(c))
	fmt.sbprintfln(&b, "submitted=%v,%v,%s", j.submitted_count, j.submitted_id, hex(j.submitted_text))
	fmt.sbprintfln(&b, "receipts=key:%v,text:%v", j.adapter.key_receipts, j.adapter.text_receipts)
	for i in 0 ..< composer.controller_history_count(c) {
		e, ok := composer.controller_history_entry_at(c, i)
		if !ok {continue}
		fmt.sbprintfln(&b, "entry=%v,%v,%v,%s", e.id, int(e.role), int(e.streaming), hex(e.content))
	}
	return strings.to_string(b)
}

perform :: proc(j: ^Journey) -> bool {
	w := j.adapter.window
	c := &j.controller
	switch j.step {
	case .Initial:
		return true
	case .Empty:
		return win.send_synthetic_key(w, .Down, 36, "\r", COMMAND_FLAG) && j.submitted_count == 0 && composer.controller_history_count(c) == 0
	case .Typed:
		return win.send_synthetic_key(w, .Down, 0, TYPED_TEXT) && composer.controller_draft(c) == TYPED_TEXT
	case .Submitted:
		return win.send_synthetic_key(w, .Down, 36, "\r", COMMAND_FLAG) && j.submitted_count == 1 && len(composer.controller_draft(c)) == 0
	case .Streamed:
		id, err, ok := native.start_stream(&j.adapter)
		if !ok || err != .None || id == 0 || id == j.submitted_id {return false}
		j.stream_id = id
		found, err_a, ok_a := native.append_by_id(&j.adapter, id, CHUNK_A)
		if !ok_a || !found || err_a != .None {return false}
		found, err_a, ok_a = native.append_by_id(&j.adapter, id, CHUNK_B)
		return ok_a && found && err_a == .None
	case .Finished:
		found, ok := native.finish_by_id(&j.adapter, j.stream_id)
		return ok && found
	case .Newline:
		// Plain Return is a newline edit and never a submission.
		count := composer.controller_history_count(c)
		return win.send_synthetic_key(w, .Down, 0, "a") && win.send_synthetic_key(w, .Down, 36, "\r") &&
			composer.controller_draft(c) == "a\n" && j.submitted_count == 1 && composer.controller_history_count(c) == count
	case .Modified:
		// Command Return submits exactly once and an empty draft submits nothing.
		count := composer.controller_history_count(c)
		if !win.send_synthetic_key(w, .Down, 36, "\r", COMMAND_FLAG) {return false}
		if j.submitted_count != 2 || j.submitted_text != "a\n" || len(composer.controller_draft(c)) != 0 || composer.controller_history_count(c) != count + 1 {return false}
		// Command Enter submits a non-empty draft once and then an empty draft submits nothing.
		if !win.send_synthetic_key(w, .Down, 0, "b") || composer.controller_draft(c) != "b" {return false}
		if !win.send_synthetic_key(w, .Down, 76, "\r", COMMAND_FLAG) {return false}
		if j.submitted_count != 3 || j.submitted_text != "b" || len(composer.controller_draft(c)) != 0 || composer.controller_history_count(c) != count + 2 {return false}
		return win.send_synthetic_key(w, .Down, 76, "\r", COMMAND_FLAG) && j.submitted_count == 3 && composer.controller_history_count(c) == count + 2
	case .Marked:
		// Marked text is only a preview. Command Return is deferred even with a draft and insertText commits it.
		count := composer.controller_history_count(c)
		if !win.send_synthetic_key(w, .Down, 0, "d") || composer.controller_draft(c) != "d" {return false}
		if !ime_call_mark(j, "に") || !composer.controller_marked(c) || composer.controller_draft(c) != "d" || composer.controller_preview(c) != "dに" {return false}
		if !win.send_synthetic_key(w, .Down, 36, "\r", COMMAND_FLAG) || j.submitted_count != 3 || !composer.controller_marked(c) || composer.controller_draft(c) != "d" || composer.controller_history_count(c) != count {return false}
		if !ime_call_insert(j, "日") {return false}
		return !composer.controller_marked(c) && composer.controller_draft(c) == "d日" && j.submitted_count == 3 && composer.controller_history_count(c) == count
	case .Committed:
		// unmarkText commits the current composition as it stands.
		if !ime_call_mark(j, "ほ") || !composer.controller_marked(c) || composer.controller_draft(c) != "d日" {return false}
		intrinsics.objc_send(nil, (^NS.Object)(j.adapter.native.view), "unmarkText")
		return !composer.controller_marked(c) && composer.controller_draft(c) == "d日ほ"
	case .Discarded:
		// Escape and cancelOperation: both discard the composition and leave the draft.
		if !ime_call_mark(j, "z") || !composer.controller_marked(c) || !win.send_synthetic_key(w, .Down, 53, "\x1b") {return false}
		if composer.controller_marked(c) || composer.controller_draft(c) != "d日ほ" {return false}
		if !ime_call_mark(j, "q") || !composer.controller_marked(c) {return false}
		intrinsics.objc_send(nil, (^NS.Object)(j.adapter.native.view), "cancelOperation:", rawptr(nil))
		return !composer.controller_marked(c) && composer.controller_draft(c) == "d日ほ" && j.submitted_count == 3
	case .Pointer:
		a := &j.adapter
		draft := composer.controller_draft(c)
		// A press over the history never grants focus. A press over the editor grants it and places the cursor.
		composer.controller_set_focus(c, false)
		if !win.send_synthetic_mouse(w, .Down, 100, 50) || composer.controller_focused(c) {return false}
		if !win.send_synthetic_mouse(w, .Up, 100, 50) {return false}
		editor_y := HISTORY_H + native.PANE_PAD_Y + 2
		if !win.send_synthetic_mouse(w, .Down, a.editor_x, editor_y) || !composer.controller_focused(c) {return false}
		if intrinsics.objc_send(rawptr, a.native.window, "firstResponder") != rawptr(a.native.view) {return false}
		if document.selection_from(composer.controller_selection(c)) != 0 || document.selection_to(composer.controller_selection(c)) != 0 {return false}
		if !win.send_synthetic_mouse(w, .Down, 600, editor_y) {return false}
		end := uint(len(draft))
		if document.selection_from(composer.controller_selection(c)) != end || document.selection_to(composer.controller_selection(c)) != end {return false}
		// Overflow the history so the next step can scroll it.
		id, err, ok := native.start_stream(a)
		if !ok || err != .None {return false}
		for _ in 0 ..< 40 {
			found, aerr, aok := native.append_by_id(a, id, "line\n")
			if !aok || !found || aerr != .None {return false}
		}
		return true
	case .Scrolled:
		a := &j.adapter
		layout := &a.history_layout
		if native.history_content_height(layout) <= layout.history_height {return false}
		limit := native.history_content_height(layout) - layout.history_height
		// The view starts at the end. sign is the wheel direction that leaves it.
		if layout.scroll_y != limit {return false}
		at := [2]f64{100, 50}
		sign := i32(60)
		if _, ok := win.send_synthetic_scroll(w, sign, 0, &at); !ok {return false}
		if layout.scroll_y == limit {
			sign = -sign
			if _, ok := win.send_synthetic_scroll(w, sign, 0, &at); !ok {return false}
		}
		if layout.scroll_y >= limit || a.editor_scroll_y != 0 {return false}
		// The editor pane never moves the history, and the content fits its pane.
		before := layout.scroll_y
		at = {100, HISTORY_H + 40}
		if _, ok := win.send_synthetic_scroll(w, sign, 0, &at); !ok || layout.scroll_y != before || a.editor_scroll_y != 0 {return false}
		at = {100, 50}
		if _, ok := win.send_synthetic_scroll(w, sign * 1000, 0, &at); !ok || layout.scroll_y != 0 {return false}
		if _, ok := win.send_synthetic_scroll(w, -sign * 1000, 0, &at); !ok || layout.scroll_y != limit {return false}
		// A drag in the history selects and copies to a private board, and takes no focus.
		if !history_drag_copy(j) {return false}
		return a.editor_scroll_y == 0
	case .Done, .Failed:
	}
	return false
}

// lifetime: text is a private clone, freed by history_drag_copy.
Private_Board :: struct {
	text:   string,
	writes: int,
}

private_write :: proc(user: rawptr, value: string) -> bool {
	b := (^Private_Board)(user)
	copied, err := strings.clone(value)
	if err != nil {return false}
	delete(b.text)
	b.text, b.writes = copied, b.writes + 1
	return true
}

// Drags across the last row of the followed history and copies it. The board is
// private: the system clipboard is not touched.
history_drag_copy :: proc(j: ^Journey) -> bool {
	a, c := &j.adapter, &j.controller
	board: Private_Board
	defer delete(board.text)
	composer.controller_set_focus(c, false)
	// The content ends with an empty line at the bottom of the pane; the row above
	// it is the last "line".
	y := a.history_layout.history_height - 1.5 * a.history_layout.row
	if !win.send_synthetic_mouse(a.window, .Down, native.PANE_PAD, y) {return false}
	if !win.send_synthetic_mouse(a.window, .Drag, 600, y) {return false}
	if !win.send_synthetic_mouse(a.window, .Up, 600, y) {return false}
	if composer.controller_focused(c) {return false}
	// The press gave the history the keys; a press in the input takes them back.
	if !a.history.active {return false}
	if !win.send_synthetic_mouse(a.window, .Down, a.editor_x, HISTORY_H + native.PANE_PAD_Y + 2) || a.history.active {return false}
	copied, err := native.history_copy(a, &board, private_write)
	return copied && err == .None && board.writes == 1 && board.text == "line"
}

ns_string :: proc(s: string) -> ^NS.Object {
	return (^NS.Object)(NS.String.alloc()->initWithBytes(raw_data(s), NS.UInteger(len(s)), NS.UTF8StringEncoding))
}

// Call the installed text input protocol on the real view, as the system input context does.
ime_call_mark :: proc(j: ^Journey, s: string) -> bool {
	str := ns_string(s)
	if str == nil {return false}
	defer intrinsics.objc_send(nil, str, "release")
	units := intrinsics.objc_send(NS.UInteger, str, "length")
	intrinsics.objc_send(nil, (^NS.Object)(j.adapter.native.view), "setMarkedText:selectedRange:replacementRange:", str,
		NS._NSRange{units, 0}, NS._NSRange{NS.UInteger(ime.NOT_FOUND), 0})
	return true
}

ime_call_insert :: proc(j: ^Journey, s: string) -> bool {
	str := ns_string(s)
	if str == nil {return false}
	defer intrinsics.objc_send(nil, str, "release")
	intrinsics.objc_send(nil, (^NS.Object)(j.adapter.native.view), "insertText:replacementRange:", str, NS._NSRange{NS.UInteger(ime.NOT_FOUND), 0})
	return true
}

// Runs after every committed or abandoned frame, on the main thread.
tick :: proc(j: ^Journey) {
	if j.step == .Done || j.step == .Failed {return}
	a := &j.adapter
	safe, visible := window_state(a)
	if !safe {fail(j, "window activated or became key"); return}
	if now_ns() - j.start_ns > WATCHDOG_NS {fail(j, "watchdog expired"); return}
	if !j.acted {
		if !perform(j) {fail(j, fmt.tprintf("step %v rejected", j.step)); return}
		j.acted = true
		a.render.capture_info = {}
		a.render.capture_status = {}
		j.info = {}
		native.request_capture(a)
		return
	}
	if j.info.id == 0 {
		info, status := native.capture_result(a)
		if info.id == 0 {
			// A draw consumed the request without staging: retry a bounded number of times.
			if !a.render.capture_requested && status != .Ok {
				j.retries += 1
				if j.retries > CAPTURE_RETRIES {fail(j, "capture was never staged"); return}
				a.render.capture_status = {}
				native.request_capture(a)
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
		j.info = {}
		a.render.capture_info = {}
		native.request_capture(a)
		return
	}
	if status != .Ready {fail(j, "capture failed"); return}
	if !visible {win.request_display(a.window); return}
	image, taken := native.take_frame_capture(a, j.info.id)
	if taken != .Ok {fail(j, "capture take failed"); return}
	defer delete(image.bgra)
	if image.info != j.info || len(image.bgra) != image.info.width * image.info.height * 4 {fail(j, "capture metadata mismatch"); return}
	name := fmt.tprintf("%s/%v.bgra", j.scratch, j.step)
	if err := os.write_entire_file(name, image.bgra); err != nil {fail(j, "pixel export failed"); return}
	record := state_record(j, image)
	if err := os.write_entire_file_from_string(fmt.tprintf("%s/%v.txt", j.scratch, j.step), record); err != nil {fail(j, "record export failed"); return}
	j.retries = 0
	j.acted = false
	if j.step == .Scrolled {j.step = .Done; win.request_close(a.window); return}
	j.step = Step(int(j.step) + 1)
	win.request_display(a.window)
}

disposition :: proc(user: rawptr, sequence: u32, committed: bool) {
	base_disposition(user, sequence, committed)
	tick((^Journey)(user))
}

close_hook :: proc(w: ^win.Window, user: rawptr, nat: win.Native, reason: win.Reason) {
	base_close(w, user, nat, reason)
	j := (^Journey)(user)
	if !native.detach(&j.adapter) {j.message = "detach failed"; j.step = .Failed}
}

journey_init :: proc(w: ^win.Window, user: rawptr, nat: win.Native, renderer: ^gm.Renderer) -> bool {
	j := (^Journey)(user)
	if !native.attach(&j.adapter, &j.controller, w, nat, on_submitted, j) {return false}
	history, hok := ui.window_allocate_id(&j.scene)
	editor, eok := ui.window_allocate_id(&j.scene)
	if !hok || !eok {return false}
	if ui.begin_frame(&j.scene, ui.Rect{0, 0, WINDOW_W, WINDOW_H}) != .None {return false}
	if ui.add_target(&j.scene, history, ui.Rect{0, 0, WINDOW_W, HISTORY_H}, .Ordinary, true, ui.Color{}) != .None {ui.abort_frame(&j.scene); return false}
	if ui.add_target(&j.scene, editor, ui.Rect{0, HISTORY_H, WINDOW_W, WINDOW_H - HISTORY_H}, .Ordinary, true, ui.Color{}) != .None {ui.abort_frame(&j.scene); return false}
	if _, err := ui.commit_frame(&j.scene); err != .None {return false}
	if !native.configure_routing(&j.adapter, &j.scene, history, editor, 1, WINDOW_H - HISTORY_H) {return false}
	if !native.set_focus(&j.adapter, true) {return false}
	j.start_ns = now_ns()
	return true
}

run :: proc(mode: composer.Mode, scratch: string) -> int {
	j := new(Journey)
	j.scratch = scratch
	j.mode = mode
	config := composer.config_default()
	config.mode = mode
	if err := composer.controller_init(&j.controller, config); err != .None {
		fmt.eprintln("composer-journey: controller init failed")
		return 1
	}
	ui.window_init(&j.scene)
	if !witness_install() {
		fmt.eprintln("composer-journey: cannot install focus witness")
		return 1
	}
	hooks := native.routing_hooks(win.Hooks{init = journey_init})
	base_disposition = hooks.disposition
	base_close = hooks.close
	hooks.disposition = disposition
	hooks.close = close_hook
	result := win.run(win.Config{
		title = "Composer", width = WINDOW_W, height = WINDOW_H,
		nonactivating = true, capture_drawable = true,
		key_mode = .Text_Client, installer = native.install_text_client,
	}, hooks, &j.adapter)
	status := 0
	// The equal pane window runs only after the custom scene journey completed.
	if j.step == .Done && win.result_ok(result) {status = run_layout(mode)}
	witness_remove()
	if !win.result_ok(result) {
		fmt.eprintfln("composer-journey: window run failed: %v", result.failure)
		status = 1
	}
	if j.step != .Done || journey_focus_transition {
		fmt.eprintfln("composer-journey: incomplete at step %v %s", j.step, j.message)
		status = 1
	}
	if result.gpu.failed != 0 {status = 1}
	// The window is gone: the controller and scene may now be released.
	ui.window_close(&j.scene)
	composer.controller_destroy(&j.controller)
	delete(j.submitted_text)
	free(j)
	return status
}

main :: proc() {
	args := os.args
	if !JOURNEY_ENABLED || len(args) != 4 || args[1] != "--native-composer-journey" || (args[2] != "code" && args[2] != "rich") || len(args[3]) == 0 {
		fmt.eprintln("usage: composer-journey --native-composer-journey code|rich SCRATCH (build with -define:EMAKI_NATIVE_JOURNEY=true)")
		os.exit(2)
	}
	os.exit(run(.Code if args[2] == "code" else .Rich, args[3]))
}
