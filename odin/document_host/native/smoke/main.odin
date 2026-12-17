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

import "base:runtime"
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
import rp "../../../rich_paint"

DEADLINE :: 20 * time.Second
PROCESS_DEADLINE :: 35 * time.Second
TOLERANCE :: 0.01
BODY :: "こんにちは\nHello wide text to wrap around the pane, continuing with enough extra words that the paragraph needs several wrapped rows even after the window grows wider"
KEY_ESCAPE :: 53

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
	win:         ^window.Window,
	stage:       Stage,
	started:     time.Time,
	failed:      bool,
	closes:      int,
	sink:        Sink,
	h:           host.Host,
	h_ready:     bool,
	layout:      native.Layout,
	l_ready:     bool,
	tp:          text.Painter,
	tp_ready:    bool,
	painter:     rp.Painter,
	p_ready:     bool,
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
	pending:     bool,
	frame:       rp.Frame_Handle,
	frame_submitted: bool,
	frame_token: rp.Token,
	anchor:      int,
	timer:       ^NS.Timer,
	timer_block: ^NS.Block,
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
	if native.layout_init(&a.layout) != .None {
		return false
	}
	a.l_ready = true
	if text.painter_init(&a.tp, renderer) != .None {
		return false
	}
	a.tp_ready = true
	if rp.painter_init(&a.painter, renderer, &a.tp, context.allocator) != .None {
		return false
	}
	a.p_ready = true
	block := NS.Block_createLocalWithParam(nil, tick)
	if block == nil {
		return false
	}
	a.timer_block = block
	timer := NS.Timer.scheduledTimerWithTimeInterval_repeats_block(0.05, true, auto_cast block)
	if timer == nil {
		return false
	}
	timer->retain()
	a.timer = timer
	return true
}

h_close :: proc(w: ^window.Window, user: rawptr, nat: window.Native, reason: window.Reason) {
	a := (^App)(user)
	a.closes += 1
	if a.timer != nil {
		a.timer->invalidate()
		a.timer->release()
		a.timer = nil
	}
	if a.timer_block != nil {
		a.timer_block->release()
		a.timer_block = nil
	}
	a.win = nil
	if a.stage != .Closing && reason != .Failure {
		fmt.eprintfln("document_host smoke: closed early in stage %v", a.stage)
		a.failed = true
	}
	if a.p_ready {
		if a.pending {
			// Gekko drains the window before close. A discarded draw has
			// no submitted sequence and must release the reservation via abort.
			if retire(a, window.gpu_snapshot(w)) != .None {
				a.failed = true
				// Keep the painter, text painter and layout alive if settlement
				// cannot be established. Releasing them here could retire GPU
				// resources while a submitted command still references them.
				return
			}
		}
		if rp.painter_destroy(&a.painter) != .None {
			a.failed = true
			// The painter still owns or borrows its dependencies when destroy
			// fails. Keep them alive rather than tearing them down underneath it.
			return
		}
		a.p_ready = false
	}
	if a.tp_ready {
		text.painter_destroy(&a.tp)
		a.tp_ready = false
	}
	if a.l_ready {
		native.layout_destroy(&a.layout)
		a.l_ready = false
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
	if a.h_ready && host.set_viewport(&a.h, f32(m.height)) != .None {
		fail("could not update Host viewport")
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
	case .Down:
		anchor, ok := native.index_at_point(&a.layout, &a.h, e.x, e.y)
		if !ok {
			fail("pointer down outside shaped layout")
			return
		}
		a.anchor = anchor
		result := host.set_selection16(&a.h, host.Range16{u64(anchor), 0}, false)
		if result.err != .None {
			fail("could not apply pointer selection")
			return
		}
	case .Drag, .Up:
		head, ok := native.index_at_point(&a.layout, &a.h, e.x, e.y)
		if !ok {
			fail("drag outside shaped layout")
			return
		}
		lo, hi := min(a.anchor, head), max(a.anchor, head)
		result := host.set_selection16(&a.h, host.Range16{u64(lo), u64(hi - lo)}, head < a.anchor)
		if result.err != .None {
			fail("could not apply drag selection")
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
	if host.scroll_by(&a.h, f32(-e.dy)) != .None {
		fail("could not forward scroll to Host")
		return
	}
	a.input_rev += 1
	window.request_display(w)
}

h_key :: proc(w: ^window.Window, user: rawptr, e: window.Key) -> bool {
	if e.kind == .Down && e.key_code == KEY_ESCAPE {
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
	if a.pending {
		return window.defer_frame(w)
	}
	// Retire shaped hit geometry when the drawable scale changes, even if
	// the logical content size stays the same.
	view, lerr := native.layout_host(&a.layout, &a.h, i32(m.width), i32(m.height), scale = f32(m.scale))
	if lerr != .None {
		fail("layout_host failed")
		return false
	}
	sel, _ := host.selection16(&a.h)
	clear := gpu.Clear_Color{0.9, 0.85, 0.7, 1}
	frame, err := native.encode_document(&a.painter, native.window_target(f), view, clear)
	if err != .None {
		fail(fmt.tprintf("encode_document: %v", err))
		return false
	}
	a.frame, a.pending = frame, true
	a.frame_submitted = false
	a.frame_token = {}
	a.frames += 1
	a.rows = len(view.rows)
	a.drawn_rev = a.input_rev
	a.draw_seq = f.sequence
	a.draw_size = logical
	a.highlight = {sel.location, sel.length}
	return true
}

// Only called after the completion barrier or drained close. The draw
// callback returns before Gekko decides whether to commit the command.
retire :: proc(a: ^App, snap: window.Gpu_Snapshot) -> rp.Error {
	// A submission counter alone is not a completion notification. Preserve
	// the reservation until Gekko reports that all window work has settled.
	if !a.pending || !snap.settled {
		return .Busy
	}
	if !a.frame_submitted && snap.submitted < a.draw_seq {
		err := rp.abort(&a.painter, a.frame)
		if err == .None {
			a.pending = false
		}
		return err
	}
	if !a.frame_submitted {
		token, err := rp.submit(&a.painter, a.frame)
		if err != .None {
			return err
		}
		a.frame_token = token
		a.frame_submitted = true
	}
	err := rp.complete(&a.painter, a.frame_token)
	if err == .None {
		a.pending = false
		a.frame_submitted = false
		a.frame_token = {}
	}
	return err
}

settled :: proc(a: ^App, snap: window.Gpu_Snapshot) -> bool {
	return a.frames >= 1 && !a.pending && snap.settled && snap.submitted > 0 && a.draw_seq == snap.submitted
}

tick :: proc "c" (user_data: rawptr, timer: ^NS.Timer) {
	context = runtime.default_context()
	a := &app
	if a.win == nil || a.stage == .Closing || a.failed {
		return
	}
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	w := a.win
	if time.since(a.started) > DEADLINE {
		fail(fmt.tprintf("timeout in stage %v (frames=%d resizes=%d)", a.stage, a.frames, a.resizes))
		return
	}
	snap := window.gpu_snapshot(w)
	if snap.failed > 0 {
		fail("GPU command buffer failed")
		return
	}
	// Once the window is settled, retire a committed frame or abort a draw
	// that Gekko discarded before submission. tick runs after draw returns.
	if a.pending && snap.settled {
		if err := retire(a, snap); err != .None {
			fail(fmt.tprintf("complete: %v", err))
			return
		}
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
	// Synthetic Key_Input, not a native key event: copy goes only to the recording sink.
	if !host.dispatch(&a.h, host.Key_Input{rune = 'c', cmd = true}).copied || a.sink.copies != 1 || string(a.sink.last[:a.sink.n]) != "こんに" {
		fail("copy did not reach the recording sink")
		return false
	}
	before, _ := host.text(&a.h)
	for kind in host.Edit_Kind {
		if host.dispatch(&a.h, kind).err != .Read_Only {
			fail(fmt.tprintf("edit %v was not rejected", kind))
			return false
		}
	}
	after, _ := host.text(&a.h)
	if after != before || after != BODY || a.sink.copies != 1 {
		fail("document or sink changed by edit attempts")
		return false
	}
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
	wd := thread.create_and_start(watchdog)
	cfg := window.Config{title = "document_host smoke", width = 320, height = 200, activate = false}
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
	res := window.run(cfg, hooks, &app)
	sync.atomic_store(&watchdog_cancel, 1)
	thread.join(wd)
	thread.destroy(wd)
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
