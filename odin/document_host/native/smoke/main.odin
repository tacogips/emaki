#+build darwin
package main

// Finite real Gekko window smoke for document_host. `--smoke` runs unattended and exits 0 only
// when every step below was observed:
//   1. a frame built from real text shaping, rich_layout and rich_paint was committed and settled,
//   2. synthetic native mouse events (sent only to this window's view, never the system queue)
//      reach the pointer hook at the sent coordinates (0.01 point) and, through the displayed
//      rich layout, select a range in the Host,
//   3. a synthetic Cmd+C Key_Input copies into a recording sink (never the system clipboard) and
//      every edit selector, including paste, is rejected without altering the document,
//   4. a synthetic scroll matches the native deltas,
//   5. the content size grows, a distinct resize callback arrives and a settled frame is drawn at
//      the new size with the selection highlight from the final input,
//   6. the window closes natively exactly once with a settled, nonzero, error-free GPU result.
// Synthetic inputs are those for which window.synthetic_event is non-nil; a real event during
// the smoke is counted and ignored. Exit 1 on any miss, 2 on bad arguments.

import "base:intrinsics"
import "base:runtime"
import "core:mem"
import "core:fmt"
import "core:os"
import "core:sync"
import "core:thread"
import "core:time"
import NS "core:sys/darwin/Foundation"
import AK "vendor:darwin/AppKit"

import host "../.."
import native ".."
import dv "../../../document_view"
import gpu "../../../../vendor/gekko/gpu"
import text "../../../../vendor/gekko/text"
import window "../../../../vendor/gekko/window"
import rl "../../../rich_layout"

DEADLINE :: 20 * time.Second
PROCESS_DEADLINE :: 35 * time.Second
TOLERANCE :: 0.01
BODY :: "こんにちは\nHello wide text to wrap around the pane, continuing with enough extra words that the paragraph needs several wrapped rows even after the window grows wider"

Stage :: enum {
	First_Frame,
	Input,
	Resize,
	Final_Frame,
	Closing,
}

Sink :: struct {
	copies: int,
	last:   [64]u8,
	n:      int,
}

sink_write :: proc(user: rawptr, s: string) -> bool {
	k := (^Sink)(user)
	k.copies += 1
	k.n = copy(k.last[:], s)
	return true
}

Event :: struct {
	kind: window.Pointer_Kind,
	x, y: f64,
}

App :: struct {
	ctx: runtime.Context,
	win:         ^window.Window,
	stage:       Stage,
	started:     time.Time,
	failed:      bool,
	closes:      int,
	sink:        Sink,
	h:           host.Host,
	h_ready:     bool,
	surface:     native.Surface,
	s_ready:     bool,
	client:      native.Client,
	tp:          text.Painter,
	tp_ready:    bool,
	events:      [8]Event,
	n_events:    int,
	real_events: int, // native events ignored during the smoke
	scrolls:     int,
	last_scroll: window.Scroll,
	resizes:     int,
	last_resize: window.Metrics,
	frames:      int,
	rows:        int,
	input_rev:   int,
	drawn_rev:   int,
	draw_seq:    u32,
	draw_size:   [2]f64,
	highlight:   [2]u64, // UTF-16 location and length painted in the last frame
	native_callbacks: int, // installed-view selector sends observed in smoke
	direct_dispatches: int, // direct host.dispatch calls (reported separately)
	timer:       window.Service_Timer,
}

app: App
watchdog_cancel: u32

fail :: proc(msg: string) {
	fmt.eprintln("document_host smoke:", msg)
	app.failed = true
	if app.win != nil {
		window.request_close(app.win)
	}
}

near :: proc(a, b: f64) -> bool {
	return abs(a - b) <= TOLERANCE
}

h_init :: proc(w: ^window.Window, user: rawptr, nat: window.Native, renderer: ^gpu.Renderer) -> bool {
	a := (^App)(user)
	a.win = w
	a.started = time.now()
	if host.host_init(&a.h, host.Config{sink = {&a.sink, sink_write}}) != .None {
		return false
	}
	a.h_ready = true
	if host.bind(&a.h, dv.Text_Source{text = BODY}).err != .None || host.dispatch(&a.h, host.Focus(true)).err != .None {
		return false
	}
	if text.painter_init(&a.tp, renderer) != .None {
		return false
	}
	a.tp_ready = true
	if native.surface_init(&a.surface, &a.h) != .None {
		return false
	}
	a.s_ready = true
	if native.surface_attach(&a.surface, renderer, &a.tp) != .None {
		return false
	}
	if native.client_attach(&a.client, rawptr(nat.view), &a.surface) != .None {
		return false
	}
	return window.timer_start(&a.timer, 0.05, tick, a) == .None
}

h_close :: proc(w: ^window.Window, user: rawptr, nat: window.Native, reason: window.Reason) {
	a := (^App)(user)
	a.closes += 1
	window.timer_invalidate(&a.timer)
	_ = window.timer_release(&a.timer) // refused from the tick: released after the run
	a.win = nil
	if a.stage != .Closing && reason != .Failure {
		fmt.eprintfln("document_host smoke: closed early in stage %v", a.stage)
		a.failed = true
	}
	if !native.client_detach(&a.client) {
		a.failed = true
		return
	}
	if a.s_ready {
		if a.surface.draw.sequence != 0 {
			// Gekko drains the window before close. A discarded draw has
			// no submitted sequence and must release the reservation via abort.
			if native.surface_poll_window(&a.surface, window.gpu_snapshot(w)) != .None {
				a.failed = true
			}
			if a.surface.draw.sequence != 0 {
				a.failed = true
				// Keep the Surface, text painter and Host alive if settlement
				// cannot be established. Releasing them here could retire GPU
				// resources while a submitted command still references them.
				return
			}
		}
		if native.surface_destroy(&a.surface) != .None {
			a.failed = true
			// The Surface still owns or borrows its dependencies when destroy
			// fails. Keep them alive rather than tearing them down underneath it.
			return
		}
		a.s_ready = false
	}
	if a.tp_ready {
		text.painter_destroy(&a.tp)
		a.tp_ready = false
	}
	if a.h_ready {
		host.host_destroy(&a.h)
		a.h_ready = false
	}
}

h_resize :: proc(w: ^window.Window, user: rawptr, m: window.Metrics) {
	a := (^App)(user)
	a.resizes += 1
	a.last_resize = m
	if a.s_ready && native.surface_resize(&a.surface, i32(m.width), i32(m.height), f32(m.scale)) != .None {
		fail("could not resize Surface")
	}
}

h_pointer :: proc(w: ^window.Window, user: rawptr, e: window.Pointer) {
	a := (^App)(user)
	if window.synthetic_event(w) == nil {
		a.real_events += 1
		return
	}
	if a.n_events < len(a.events) {
		a.events[a.n_events] = Event{e.kind, e.x, e.y}
		a.n_events += 1
	}
	#partial switch e.kind {
	case .Down, .Drag, .Up:
		phase := host.Pointer_Phase.Down
		if e.kind == .Drag {
			phase = .Drag
		}
		if e.kind == .Up {
			phase = .Up
		}
		result := native.surface_pointer(&a.surface, phase, e.x, e.y)
		if result.err != .None {
			fail("could not apply pointer selection through Surface")
			return
		}
	}
	a.input_rev += 1
	window.request_display(w)
}

h_scroll :: proc(w: ^window.Window, user: rawptr, e: window.Scroll) {
	a := (^App)(user)
	if window.synthetic_event(w) == nil {
		a.real_events += 1
		return
	}
	a.last_scroll = e
	a.scrolls += 1
	if native.surface_scroll(&a.surface, f32(-e.dy)) != .None {
		fail("could not forward scroll to Host")
		return
	}
	a.input_rev += 1
	window.request_display(w)
}

h_key :: proc(w: ^window.Window, user: rawptr, e: window.Key) -> bool {
	if e.kind == .Down && e.key_code == window.KEY_ESCAPE {
		window.request_close(w)
		return true
	}
	return false
}

h_focus :: proc(w: ^window.Window, user: rawptr, active: bool) {
	a := (^App)(user)
	host.dispatch(&a.h, host.Focus(active))
}

h_draw :: proc(w: ^window.Window, user: rawptr, f: window.Frame) -> bool {
	a := (^App)(user)
	m := f.metrics
	logical := [2]f64{m.width, m.height}
	if a.surface.draw.sequence != 0 {
		return window.defer_frame(w)
	}
	// Retire shaped hit geometry when the drawable scale changes, even if
	// the logical content size stays the same.
	if native.surface_resize(&a.surface, i32(m.width), i32(m.height), f32(m.scale)) != .None {
		fail("surface_resize failed")
		return false
	}
	if _, lerr := native.surface_prepare_published(&a.surface); lerr != .None {
		fail(fmt.tprintf("surface_prepare_published failed: %v", lerr))
		return false
	}
	sel, _ := host.selection16(&a.h)
	clear := gpu.Clear_Color{0.9, 0.85, 0.7, 1}
	_, err := native.surface_encode_published(&a.surface, native.window_target(f), clear, f.sequence)
	if err != .None {
		fail(fmt.tprintf("surface_encode: %v", err))
		return false
	}
	a.frames += 1
	a.rows = 0
	for i in 0 ..< len(a.surface.layout.plans) {
		a.rows += len(rl.view(&a.surface.layout.plans[i]).rows)
	}
	a.drawn_rev = a.input_rev
	a.draw_seq = f.sequence
	a.draw_size = logical
	a.highlight = {sel.location, sel.length}
	return true
}

settled :: proc(a: ^App, snap: window.Gpu_Snapshot) -> bool {
	return a.frames >= 1 && a.surface.draw.sequence == 0 && snap.settled && snap.submitted > 0 && a.draw_seq == snap.submitted
}

tick :: proc(timer: ^window.Service_Timer, user: rawptr) {
	a := (^App)(user)
	context = a.ctx
	if a.win == nil || a.stage == .Closing || a.failed {
		return
	}
	w := a.win
	if time.since(a.started) > DEADLINE {
		fail(fmt.tprintf("timeout in stage %v (frames=%d resizes=%d)", a.stage, a.frames, a.resizes))
		return
	}
	snap := window.gpu_snapshot(w)
	if a.surface.draw.sequence != 0 {
		err := native.surface_poll_window(&a.surface, snap)
		if err != .None && err != .Busy {
			fail(fmt.tprintf("poll_window: %v", err))
			return
		}
	}
	if snap.failed > 0 {
		fail("GPU command buffer failed")
		return
	}
	switch a.stage {
	case .First_Frame:
		if a.frames == 0 {
			window.request_display(w)
		}
		if !settled(a, snap) {
			return
		}
		if a.rows < 3 {
			fail(fmt.tprintf("expected at least three shaped rows, got %d", a.rows))
			return
		}
		fmt.printfln("smoke: first frame committed and settled (%d rows)", a.rows)
		a.stage = .Input
	case .Input:
		if !send_input(a) {
			return
		}
		if !window.resize_content_by(w, 80, 40) {
			fail("could not change the content size")
			return
		}
		window.request_display(w)
		a.stage = .Resize
	case .Resize:
		if a.resizes < 2 {
			return
		}
		window.request_display(w)
		a.stage = .Final_Frame
	case .Final_Frame:
		if a.draw_size.x < a.last_resize.width - 0.5 || a.drawn_rev < a.input_rev || !settled(a, snap) {
			window.request_display(w)
			return
		}
		if a.highlight != {0, 3} {
			fail(fmt.tprintf("final frame highlighted %v, expected [0 3]", a.highlight))
			return
		}
		fmt.printfln("smoke: resized frame %.1fx%.1f settled with highlight %v; closing", a.draw_size.x, a.draw_size.y, a.highlight)
		a.stage = .Closing
		nw: ^AK.Window = window.native_window(w)
		nw->close()
	case .Closing:
	}
}

send_input :: proc(a: ^App) -> bool {
	w := a.win
	a.n_events = 0
	steps := [4]struct {
		kind: window.Pointer_Kind,
		at:   [2]f64,
	}{{.Move, {120.25, 30.5}}, {.Down, {7.5, 10.25}}, {.Drag, {48.25, 12.5}}, {.Up, {48.25, 12.5}}}
	for s in steps {
		if !window.send_synthetic_mouse(w, s.kind, s.at.x, s.at.y) {
			fail("could not send a synthetic mouse event")
			return false
		}
	}
	if a.n_events != 4 {
		fail(fmt.tprintf("expected 4 pointer callbacks, got %d", a.n_events))
		return false
	}
	for s, i in steps {
		r := a.events[i]
		if r.kind != s.kind || !near(r.x, s.at.x) || !near(r.y, s.at.y) {
			fail(fmt.tprintf("callback %d was %v at (%v, %v), expected %v at %v", i, r.kind, r.x, r.y, s.kind, s.at))
			return false
		}
	}
	picked, _ := host.selected_text(&a.h)
	if picked != "こんに" {
		fail(fmt.tprintf("selected %q, expected こんに", picked))
		return false
	}
	// Native callbacks through the installed Darwin view selectors (never
	// the system clipboard: copy goes only to the recording sink).
	if a.client.view == nil {
		fail("no installed client view")
		return false
	}
	cv := (^NS.Object)(a.client.view)
	cmd_c := AK.Event.keyEventWithType(.KeyDown, {0, 0}, transmute(AK.EventModifierFlags)NS.UInteger(1 << 20), 0, 0, nil, NS.AT("c"), NS.AT("c"), false, 7)
	if !bool(intrinsics.objc_send(bool, cv, "performKeyEquivalent:", cmd_c)) {
		fail("performKeyEquivalent: did not consume Cmd+C")
		return false
	}
	a.native_callbacks += 1
	if a.sink.copies != 1 || string(a.sink.last[:a.sink.n]) != "こんに" {
		fail("copy did not reach the recording sink")
		return false
	}
	// attributedSubstringForProposedRange:actualRange: reads the selection.
	{
		actual := NS._NSRange{0, 0}
		sub := intrinsics.objc_send(rawptr, cv, "attributedSubstringForProposedRange:actualRange:", NS._NSRange{0, 3}, &actual)
		a.native_callbacks += 1
		if sub == nil || actual.location != 0 || actual.length != 3 {
			fail(fmt.tprintf("attributed substring missing (actual %v %v)", actual.location, actual.length))
			return false
		}
	}
	before, _ := host.text(&a.h)
	// insertText:/setMarkedText: always reject.
	xs := NS.String.alloc()->initWithBytes(raw_data(string("x")), NS.UInteger(1), NS.UTF8StringEncoding)
	intrinsics.objc_send(nil, cv, "insertText:replacementRange:", NS.id(xs), NS._NSRange{0, 0})
	a.native_callbacks += 1
	intrinsics.objc_send(nil, cv, "setMarkedText:selectedRange:replacementRange:", NS.id(xs), NS._NSRange{0, 0}, NS._NSRange{0, 0})
	a.native_callbacks += 1
	(^NS.Object)(xs)->release()
	intrinsics.objc_send(nil, cv, "cut:", rawptr(nil))
	a.native_callbacks += 1
	intrinsics.objc_send(nil, cv, "paste:", rawptr(nil))
	a.native_callbacks += 1
	// Pointer selection invalidates the published frame. Refresh it before
	// AppKit queries the new selection, using the window's allocator.
	if _, err := native.surface_prepare_published(&a.surface); err != .None {
		fail(fmt.tprintf("selection layout failed: %v", err))
		return false
	}
	// firstRectForCharacterRange: + characterIndexForPoint: live round trip.
	{
		actual := NS._NSRange{999, 0}
		rect := intrinsics.objc_send(NS.Rect, cv, "firstRectForCharacterRange:actualRange:", NS._NSRange{0, 3}, &actual)
		a.native_callbacks += 1
		if rect.size.height <= 0 || actual.location != 0 || actual.length != 3 {
			fail(fmt.tprintf("first rect missing (%v x %v, actual %v+%v)", rect.size.width, rect.size.height, actual.location, actual.length))
			return false
		}
		center := NS.Point{rect.origin.x + rect.size.width / 2, rect.origin.y + rect.size.height / 2}
		idx := intrinsics.objc_send(NS.UInteger, cv, "characterIndexForPoint:", center)
		a.native_callbacks += 1
		if u64(idx) > 3 {
			fail(fmt.tprintf("character index %v outside selection", u64(idx)))
			return false
		}
	}
	after, _ := host.text(&a.h)
	if after != before || after != BODY || a.sink.copies != 1 {
		fail("document or sink changed by edit attempts")
		return false
	}
	// Direct dispatcher edit rejection, counted separately from natives.
	for kind in host.Edit_Kind {
		a.direct_dispatches += 1
		if host.dispatch(&a.h, kind).err != .Read_Only {
			fail(fmt.tprintf("edit %v was not rejected", kind))
			return false
		}
	}
	after, _ = host.text(&a.h)
	if after != before || a.sink.copies != 1 {
		fail("document or sink changed by direct edit attempts")
		return false
	}
	fmt.printfln("smoke: native callbacks=%d direct_dispatches=%d synthetic_stimuli=5", a.native_callbacks, a.direct_dispatches)
	native_scroll, ok := window.send_synthetic_scroll(w, -37, 23)
	if !ok || a.scrolls != 1 {
		fail("scroll was not delivered once")
		return false
	}
	got := a.last_scroll
	if got.dx != native_scroll.dx || got.dy != native_scroll.dy || got.precise != native_scroll.precise {
		fail("scroll callback differs from the native event")
		return false
	}
	fmt.printfln("smoke: synthetic pointer, scroll, copy and edit rejection verified (selected %q)", picked)
	return true
}

watchdog :: proc() {
	start := time.now()
	for sync.atomic_load(&watchdog_cancel) == 0 {
		if time.since(start) > PROCESS_DEADLINE {
			fmt.eprintln("document_host smoke: process deadline exceeded")
			os.exit(1)
		}
		time.sleep(50 * time.Millisecond)
	}
}

// The smoke's deadline worker: started before the window, then cancelled and joined.
Watchdog :: struct {
	start: proc() -> ^thread.Thread,
	stop:  proc(wd: ^thread.Thread),
}

Run_Window :: proc(cfg: window.Config, hooks: window.Hooks, user: rawptr) -> window.Result

start_watchdog :: proc() -> ^thread.Thread {
	sync.atomic_store(&watchdog_cancel, 0)
	return thread.create_and_start(watchdog)
}

stop_watchdog :: proc(wd: ^thread.Thread) {
	sync.atomic_store(&watchdog_cancel, 1)
	thread.join(wd)
	thread.destroy(wd)
}

// Enters the window only under a started deadline worker and returns once that worker is
// joined. A refused worker reports that nothing ran.
run_window :: proc(dog: Watchdog, run: Run_Window, user: rawptr) -> (res: window.Result, ran: bool) {
	wd := dog.start()
	if wd == nil {return}
	cfg := window.Config {
		title = "document_host smoke", width = 320, height = 200, activate = false,
		key_mode = .Text_Client, installer = native.client_installer,
	}
	hooks := window.Hooks {
		init    = h_init,
		resize  = h_resize,
		pointer = h_pointer,
		scroll  = h_scroll,
		key     = h_key,
		focus   = h_focus,
		draw    = h_draw,
		close   = h_close,
	}
	res = run(cfg, hooks, user)
	dog.stop(wd)
	return res, true
}

main :: proc() {
	smoke := false
	for arg in os.args[1:] {
		if arg == "--smoke" {
			smoke = true
		} else {
			fmt.eprintln("usage: smoke --smoke")
			os.exit(2)
		}
	}
	if !smoke {
		fmt.eprintln("usage: smoke --smoke (finite window smoke only)")
		os.exit(2)
	}
	parent := context.allocator
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	context.allocator = mem.tracking_allocator(&track)
	app.ctx = context
	res, ran := run_window({start_watchdog, stop_watchdog}, window.run, &app)
	if !ran {
		context.allocator = parent
		mem.tracking_allocator_destroy(&track)
		fmt.eprintln("document_host smoke: could not start the watchdog")
		os.exit(1)
	}
	if window.timer_release(&app.timer) != .None { // `app` is static storage
		app.failed = true
	}
	context.allocator = parent
	leaks := len(track.allocation_map)
	bad_frees := len(track.bad_free_array)
	fmt.printfln("document_host window_smoke: leaks=%d bad_frees=%d", leaks, bad_frees)
	mem.tracking_allocator_destroy(&track)
	if leaks != 0 || bad_frees != 0 {
		app.failed = true
	}
	ok := window.result_ok(res) && !app.failed
	if res.failure != .None {
		fmt.eprintfln("document_host smoke: run failed: %v (%s)", res.failure, window.result_diag(&res))
	}
	if app.stage != .Closing {
		fmt.eprintfln("document_host smoke: ended in stage %v", app.stage)
		ok = false
	}
	if res.reason != .Native_Closed || app.closes != 1 {
		fmt.eprintfln("document_host smoke: expected one native close, got %v and %d", res.reason, app.closes)
		ok = false
	}
	if !(res.gpu.settled && res.gpu.submitted > 0 && res.gpu.completed == res.gpu.submitted) {
		fmt.eprintfln("document_host smoke: GPU not settled: %v", res.gpu)
		ok = false
	}
	if ok {
		fmt.printfln(
			"document_host window_smoke: ok frames=%d submitted=%d completed=%d resizes=%d real_events_ignored=%d",
			app.frames,
			res.gpu.submitted,
			res.gpu.completed,
			app.resizes,
			app.real_events,
		)
		return
	}
	os.exit(1)
}
