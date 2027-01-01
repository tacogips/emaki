#+build darwin
package emaki_drawing_window

// The native drawing editor host. One Host owns, at a fixed address for the whole blocking
// window.run, the document (Doc: original bytes, envelope, live canvases, the one
// controller), the lifecycle, the layout, the file state, the Metal painters, the two
// completion slots and the service timer. Only the main thread touches it;
// GPU completion latches write only their own atomic state.
//
// Single document authority. The controller is bound to &doc.live[0] and every mutation
// passes through `dispatch`. The host never mutates a codec view, never rebinds the
// controller and never resizes the live array.
//
// Teardown order: close hook (timer, completions, frames, painters) while Gekko still owns
// the renderer; after run controller, live canvases, envelope, file state.

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:time"
import modal_focus "../modal_focus"
import NS "core:sys/darwin/Foundation"
import d "../drawing"
import g "../drawing_input"
import v "../drawing_view"
import c "../rich_codec"
import gm "../../vendor/gekko/gpu"
import paths "../../vendor/gekko/paths"
import text "../../vendor/gekko/text"
import window "../../vendor/gekko/window"

TICK_INTERVAL :: 0.02 // seconds, only while work is pending
CLOSE_WAIT_NS :: i64(3_000_000_000)
MAX_PIXEL_AXIS :: 16384

SLOT_FREE :: u32(0)
SLOT_PENDING :: u32(1)
SLOT_OK :: u32(2)
SLOT_ERR :: u32(3)

Kind :: enum u8 {
	Demo, // in-memory demo, no file
	File, // --file FILE
	Smoke_Demo,
	Smoke_Fixture,
}

Route :: enum u8 {
	None,
	Canvas, // a left drag on the canvas (token = controller left capture)
	Pan, // Space + drag, mapped to the middle button (token = middle capture)
	Button, // a toolbar press; activates on the same enabled control at release
}

Close_Choice :: enum u8 {
	Cancel,
	Discard,
	Save,
}

Up :: enum u8 {
	Doc,
	Path_Painter,
	Text_Painter,
}
Ups :: bit_set[Up;u8]

// What a frame contained, recorded at encode time and kept with its terminal outcome.
Frame_Meta :: struct {
	seq:      u32,
	serial:   u64, // damage serial the frame covers
	dsc:      u64,
	size:     [2]f64, // logical target size
	shapes:   int,
	canvas:   bool, // the canvas frame produced a nonzero submission (visible drawing)
	preview:  bool, // the frame was prepared with a gesture preview
}

// One stable slot per encoded frame. The latch state is the only word a completion thread
// touches and it is the last access (release store).
Host_Slot :: struct {
	// lifetime: the host owns this storage at a stable address until the latch is retired,
	// after a terminal state or a definitive abandonment; a pinned host never frees it.
	latch: gm.Latch,
	used:  bool, // main thread only: a zero latch also reads Pending
	sub:   v.Submission, // the canvas frame's ticket; frame == nil for a zero ticket
	frame: v.Frame, // the canvas frame, owned by this slot
	has_canvas: bool, // the frame was prepared for the current attempt
	tb:    Toolbar_Payload, // toolbar quads and glyph sprites, owned by this slot
	inc:   u64,
	meta:  Frame_Meta,
}

Host :: struct {
	recovery: Drawing_Recovery,
	ctx:               runtime.Context,
	allocator:         runtime.Allocator,
	kind:              Kind,
	headless:          bool, // tests: no AppKit window and no Metal resources
	quiet:             bool, // tests: no stderr
	read_only:         bool,
	failed:            bool,
	leaked:            bool, // a completion never arrived: the host memory must stay allocated
	close_wait_ns:     i64, // bounded close wait; zero selects CLOSE_WAIT_NS
	diag:              [256]u8,
	diag_len:          int,
	up:                Ups,
	io_calls:          int, // file operations performed (zero in demo and smoke demo)
	// document source
	path:              string, // owned; "" without a file
	fs:                File_State,
	doc:               Doc,
	lc:                Lifecycle,
	layout:            Layout,
	tool_widths:       [CTL_COUNT]f64,
	layout_rev:        u64,
	// borrowed from the window session
	win:               ^window.Window,
	native:            window.Native,
	renderer:          ^gm.Renderer,
	metrics:           window.Metrics,
	have_metrics:      bool,
	// Metal
	pp:                paths.Painter,
	tp:                text.Painter,
	slots:             [SLOT_COUNT]Host_Slot,
	frame_errors:      int,
	frames_ok:         int,
	// input state
	route:             Route,
	token:             u64,
	pressed:           Ctl,
	pressed_rev:       u64, // layout revision at the press
	has_pressed:       bool,
	space:             bool,
	gen_seq:           u64, // document generation counter (Changed events)
	busy:              bool, // a mutation, prepare, encode or save is in progress
	nested_dropped:    int,
	// Work that arrived while `busy` was held and is applied by host_leave when it unwinds.
	pending_resize:     window.Metrics,
	has_pending_resize: bool,
	resize_coalesced:  int,
	focus_pending:     bool,
	space_up_pending:  bool,
	title_dirty:       bool,
	redraw_pending:    bool,
	draw_deferred:     bool,
	unwinding:         bool, // the outermost host_leave is applying pending work
	// close decision
	close_intent:      bool, // a close request arrived while busy or nested
	decision_pending:  bool, // an unsaved-close decision waits for the service tick
	in_decision:       bool, // the decision is being asked (suppresses nested actions)
	close_approved:    bool, // the close was decided: native windowShouldClose answers yes
	ask:               proc(h: ^Host, can_save: bool) -> Close_Choice, // nil: native alert
	// feedback
	status:            [96]u8,
	status_len:        int,
	title:             [320]u8,
	title_len:         int,
	// service timer
	timer:             window.Service_Timer, // the Host must not move until it is released
	// counters visible to tests
	display_requests:  int,
	close_requests:    int,
	defers:            int,
	smoke:             Smoke,
}

g_epoch: u64

// Fresh nonzero identity. Never wraps and never repeats within the process.
fresh_epoch :: proc() -> (u64, bool) {
	for {
		old := intrinsics.atomic_load(&g_epoch)
		if old >= max(u64) - 1 {
			return 0, false
		}
		if _, swapped := intrinsics.atomic_compare_exchange_strong(&g_epoch, old, old + 1); swapped {
			return old + 1, true
		}
	}
}

// ---- diagnostics ---------------------------------------------------------------------

diag :: proc(h: ^Host, format: string, args: ..any) {
	msg := fmt.tprintf(format, ..args)
	n := min(len(msg), len(h.diag))
	copy(h.diag[:n], msg[:n])
	h.diag_len = n
	if !h.quiet {
		fmt.eprintfln("drawing-window: %s", msg)
	}
}

diag_text :: proc(h: ^Host) -> string {
	return string(h.diag[:h.diag_len])
}

// Latches a host failure and asks for an orderly failed close. A failure never grants write
// authority and never writes.
fail :: proc(h: ^Host, format: string, args: ..any) {
	if !h.failed {
		msg := fmt.tprintf(format, ..args)
		diag(h, "%s", msg)
	}
	h.failed = true
	lc_fail(&h.lc)
	host_request_close(h)
}

set_status :: proc(h: ^Host, msg: string) {
	n := min(len(msg), len(h.status))
	// Never keep half of a multibyte scalar: back up to a lead byte boundary.
	for n < len(msg) && n > 0 && (msg[n] & 0xC0) == 0x80 {
		n -= 1
	}
	copy(h.status[:n], msg[:n])
	h.status_len = n
	update_title(h)
	// The status line is part of the picture.
	host_bump_ui(h)
}

status_text :: proc(h: ^Host) -> string {
	return string(h.status[:h.status_len])
}

// ---- window calls (nil window in headless tests: counted only) ---------------------------

host_request_display :: proc(h: ^Host) {
	h.display_requests += 1
	if h.win != nil {
		window.request_display(h.win)
	}
}

host_request_close :: proc(h: ^Host) {
	h.close_requests += 1
	h.close_approved = true
	if h.win != nil {
		window.request_close(h.win)
	}
}

host_defer_frame :: proc(h: ^Host) -> bool {
	h.defers += 1
	if h.win == nil {
		return true
	}
	if h.win.stopped {
		// A cleanly stopped window abandons the frame by itself. Gekko classifies a rejected
		// deferral before it looks at `stopped`, so reporting false here would turn a clean
		// close into a Draw_Rejected failure.
		return true
	}
	return window.defer_frame(h.win)
}

// ---- title ---------------------------------------------------------------------------

ns_string :: proc(s: string) -> ^NS.String {
	return NS.String.alloc()->initWithBytes(raw_data(s), NS.UInteger(len(s)), NS.UTF8StringEncoding)
}

base_name :: proc(path: string) -> string {
	i := strings.last_index_byte(path, '/')
	if i < 0 {
		return path
	}
	return path[i + 1:]
}

is_demo :: proc "contextless" (h: ^Host) -> bool {
	return h.kind == .Demo || h.kind == .Smoke_Demo
}

is_smoke :: proc "contextless" (h: ^Host) -> bool {
	return h.kind == .Smoke_Demo || h.kind == .Smoke_Fixture
}

build_title :: proc(h: ^Host, sb: ^strings.Builder) {
	name := "Demo"
	if !is_demo(h) {
		name = base_name(h.path)
	}
	strings.write_string(sb, "Drawing — ")
	strings.write_string(sb, name)
	if !h.lc.clean && !h.read_only {
		strings.write_string(sb, " •")
	}
	if h.read_only {
		strings.write_string(sb, " [read-only]")
	}
	if h.status_len > 0 {
		strings.write_string(sb, " — ")
		strings.write_string(sb, string(h.status[:h.status_len]))
	}
}

update_title :: proc(h: ^Host) {
	if h.busy {
		// setTitle: may drive AppKit synchronously (display, layout). Never while a
		// mutation, prepare, encode or save holds the host: host_leave repeats the call.
		h.title_dirty = true
		return
	}
	if h.headless || h.native.window == nil || .Doc not_in h.up {
		return
	}
	NS.scoped_autoreleasepool()
	sb := strings.builder_make(context.temp_allocator)
	build_title(h, &sb)
	title := strings.to_string(sb)
	if len(title) > len(h.title) {
		cut := len(h.title)
		for cut > 0 && (title[cut] & 0xC0) == 0x80 {
			cut -= 1
		}
		title = title[:cut]
	}
	if string(h.title[:h.title_len]) == title {
		return
	}
	copy(h.title[:len(title)], title)
	h.title_len = len(title)
	window.set_title(h.native, title)
}

// ---- document ownership ------------------------------------------------------------------

host_ctrl :: proc "contextless" (h: ^Host) -> ^g.Controller {
	return &h.doc.ctrl
}

host_canvas :: proc "contextless" (h: ^Host) -> ^d.Canvas_Doc {
	return &h.doc.live[0]
}

// Opens the in-memory demo. No file is implied and nothing is ever written.
host_open_demo :: proc(h: ^Host) -> bool {
	if e := doc_open_demo(&h.doc, !h.read_only, h.allocator); e != .None {
		diag(h, "cannot create the demo: %s", load_error_text(e))
		return false
	}
	h.up += {.Doc}
	return host_start(h, !h.read_only)
}

// Opens one existing file through retained, no-follow directory descriptors and decodes the
// first canvas. Any failure leaves no write authority and creates nothing.
host_open_path :: proc(h: ^Host, path: string) -> bool {
	data, ferr := file_open(&h.fs, path, h.allocator, !h.read_only)
	if ferr != .None {
		diag(h, "%s: %s", path, file_error_text(ferr))
		return false
	}
	h.io_calls += 1
	if h.kind == .Smoke_Fixture {
		if msg := smoke_verify_fixture(h, data); msg != "" {
			delete(data, h.allocator)
			diag(h, "%s: %s", path, msg)
			return false
		}
	}
	cloned, cerr := strings.clone(path, h.allocator)
	if cerr != nil {
		delete(data, h.allocator)
		diag(h, "out of memory")
		return false
	}
	h.path = cloned
	// Ownership of `data` moves into the document, also on failure.
	if e := doc_open_bytes(&h.doc, data, !h.read_only, h.allocator); e != .None {
		diag(h, "%s: %s", path, load_error_text(e))
		return false
	}
	h.up += {.Doc}
	return host_start(h, !h.read_only)
}

// Final binding: epoch, lifecycle, controller state and the empty layout.
host_start :: proc(h: ^Host, writable: bool) -> bool {
	epoch, eok := fresh_epoch()
	if !eok {
		diag(h, "identity counters exhausted")
		return false
	}
	if !lc_open(&h.lc, epoch, writable) {
		diag(h, "cannot start the lifecycle")
		return false
	}
	h.layout_rev = 1
	h.gen_seq = h.lc.gen
	return true
}

// The controller is the only writer: a single binding to live[0] at its final address.
host_single_authority :: proc(h: ^Host) -> bool {
	if .Doc not_in h.up || !h.doc.ctrl_ready || len(h.doc.live) == 0 {
		return false
	}
	if h.doc.ctrl.doc != &h.doc.live[0] {
		return false
	}
	return h.lc.epoch != 0
}

// Releases the owners in reverse acquisition order, once. Safe after a partial open.
host_destroy :: proc(h: ^Host) {
	if h.leaked {
		return // pending completion blocks still point into the host
	}
	host_destroy_render(h)
	if !timer_retire(h) {
		h.leaked = true // its callback is on the stack and still borrows the Host
		return
	}
	if h.lc.phase == .Live {
		lc_close(&h.lc)
	}
	_ = lc_drain(&h.lc)
	_ = lc_teardown(&h.lc)
	if .Doc in h.up {
		doc_destroy(&h.doc)
		h.up -= {.Doc}
	}
	file_state_destroy(&h.fs)
	if len(h.path) > 0 {
		delete(h.path, h.allocator)
		h.path = ""
	}
}

// ---- change observation ------------------------------------------------------------------

Probe :: struct {
	cam: d.Canvas_Camera,
}

probe_of :: proc(h: ^Host) -> Probe {
	return Probe{cam = host_canvas(h).camera}
}

host_bump_ui :: proc(h: ^Host) {
	if h.lc.phase != .Live {
		return
	}
	if lc_changed(&h.lc, h.lc.gen, true, h.lc.clean) {
		host_request_display(h)
	}
	host_settle(h)
}

// Compares before and after one controller call. The generation advances on Changed;
// dirtiness is recomputed from the persistent bytes on Changed and on any camera change in
// an editable session. Redraw alone bumps the descriptor only.
host_after :: proc(h: ^Host, before: Probe, res: g.Result) {
	cam_changed := probe_of(h).cam != before.cam
	changed := .Changed in res.events
	redraw := .Redraw in res.events
	if !changed && !redraw && !cam_changed {
		return
	}
	gen_now := h.lc.gen
	if changed {
		n, ok := succ_u64(h.lc.gen, h.lc.limit)
		if !ok {
			lc_fail(&h.lc)
			host_settle(h)
			return
		}
		gen_now = n
	}
	clean_now := h.lc.clean
	clean_set := false
	if (changed || cam_changed) && h.lc.editable {
		clean_now = !host_dirty(h)
		clean_set = true
	}
	if lc_changed(&h.lc, gen_now, true, clean_now, clean_set) {
		host_request_display(h)
	}
	if changed {
		h.gen_seq = gen_now
	}
	host_settle(h)
	update_title(h)
}

// A latched failure always becomes an orderly close.
host_settle :: proc(h: ^Host) {
	if h.lc.failed && h.lc.phase == .Live {
		lc_close(&h.lc)
	}
	if h.lc.failed || h.failed {
		host_request_close(h)
	}
}

host_accepting :: proc(h: ^Host) -> bool {
	return !h.failed && lc_live(&h.lc) && .Doc in h.up && h.doc.ctrl_ready
}

// Enters a mutation, prepare, encode or save section. Returns false (and counts the
// refusal) when one is already running; the caller then drops or defers its work.
host_enter :: proc(h: ^Host) -> bool {
	if h.busy || h.in_decision {
		h.nested_dropped += 1
		return false
	}
	h.busy = true
	return true
}

// Leaves the section and applies what arrived while it was held (host_unwind).
// `draw_deferred` stays set for the whole unwind of the outermost leave, so a nested leave
// (a blur or close intent dispatched while unwinding) can never consume the wake of the
// deferred draw that is still on Gekko's stack.
host_leave :: proc(h: ^Host) {
	h.busy = false
	outer := !h.unwinding
	h.unwinding = true
	host_unwind(h, h.draw_deferred)
	if outer {
		h.draw_deferred = false
		h.unwinding = false
	}
}

// Applies pending work in a fixed order: the newest coalesced resize, a blur, a missed Space
// release, a close intent, the postponed title and finally the wake for a draw that was
// abandoned because of the section. Each pending item is cleared before it is applied, so
// the unwind cannot recurse into itself. Shared by host_leave and the end of the close
// decision, which queues the same work while the modal alert holds `in_decision`.
// While a deferred draw is still unwinding inside Gekko (`deferring`) no display request is
// issued: a request that arrived meanwhile is folded back into retained damage, which the
// service timer wakes.
host_unwind :: proc(h: ^Host, deferring: bool) {
	if h.has_pending_resize {
		m := h.pending_resize
		h.has_pending_resize = false
		host_resize_apply(h, m)
	}
	if h.focus_pending {
		h.focus_pending = false
		host_focus_lost(h)
	}
	if h.space_up_pending {
		h.space_up_pending = false
		host_release_space(h)
	}
	if h.close_intent {
		h.close_intent = false
		_ = host_close_intent(h)
	}
	if h.title_dirty {
		h.title_dirty = false
		update_title(h)
	}
	if deferring {
		if h.lc.req && lc_busy_draw(&h.lc) {
			timer_ensure(h)
		}
		return
	}
	if h.redraw_pending {
		h.redraw_pending = false
		if lc_tick(&h.lc) {
			host_request_display(h)
		}
	}
}

// Sends one controller command. Nested dispatch is refused. Returns whether it ran.
dispatch :: proc(h: ^Host, cmd: g.Command) -> (res: g.Result, ran: bool) {
	if !host_accepting(h) {
		return {}, false
	}
	if !host_enter(h) {
		return {}, false
	}
	defer host_leave(h)
	before := probe_of(h)
	res = g.dispatch(host_ctrl(h), cmd)
	host_after(h, before, res)
	if res.err != .None {
		set_status_nested(h, "input rejected")
	}
	if .Request_Focus in res.events && !h.headless && h.native.window != nil && h.native.view != nil {
		// Applied by host_leave through title_dirty-style deferral is unnecessary: makeFirstResponder
		// does not drive display.
		_ = window.focus_content(h.native)
	}
	return res, true
}

// Status text from inside a section: the title and display are written when it unwinds.
set_status_nested :: proc(h: ^Host, msg: string) {
	n := min(len(msg), len(h.status))
	copy(h.status[:n], msg[:n])
	h.status_len = n
	h.title_dirty = true
	if lc_changed(&h.lc, h.lc.gen, true, h.lc.clean) {
		host_request_display(h)
	}
}

// ---- layout and resize -------------------------------------------------------------------

// Drawable metrics: a positive finite logical size, a finite positive scale, physical axes
// 1…16384 and per-axis pixel/point ratios between 1/8 and 8 (drawing_view's frozen limits).
metrics_ok :: proc "contextless" (m: window.Metrics) -> bool {
	if !size_ok(m.width, m.height) || !finite_pos(m.scale) {
		return false
	}
	if m.pixel_w < 1 || m.pixel_w > MAX_PIXEL_AXIS || m.pixel_h < 1 || m.pixel_h > MAX_PIXEL_AXIS {
		return false
	}
	rx := f64(m.pixel_w) / m.width
	ry := f64(m.pixel_h) / m.height
	return rx >= 0.125 && rx <= 8 && ry >= 0.125 && ry <= 8
}

metrics_same :: proc "contextless" (a, b: window.Metrics) -> bool {
	return a.width == b.width && a.height == b.height && a.scale == b.scale && a.pixel_w == b.pixel_w && a.pixel_h == b.pixel_h
}

host_resize :: proc(w: ^window.Window, user: rawptr, m: window.Metrics) {
	h := (^Host)(user)
	if h.busy || h.in_decision {
		// A nested resize must not change the viewport between prepare and encode. The
		// newest sample is coalesced and applied once, by host_leave.
		h.pending_resize = m
		h.has_pending_resize = true
		h.resize_coalesced += 1
		return
	}
	host_resize_apply(h, m)
}

// Cancels an outdated press or gesture. No capture, token or pressed control survives.
host_cancel_input :: proc(h: ^Host) {
	if h.route == .Canvas || h.route == .Pan {
		_, _ = dispatch_unguarded(h, g.Cancel{})
	}
	h.route = .None
	h.token = 0
	h.has_pressed = false
}

// Controller call that does not take the busy section (used from inside one already or
// from the resize path, which only publishes state).
dispatch_unguarded :: proc(h: ^Host, cmd: g.Command) -> (res: g.Result, ran: bool) {
	if !host_accepting(h) {
		return {}, false
	}
	before := probe_of(h)
	res = g.dispatch(host_ctrl(h), cmd)
	host_after(h, before, res)
	return res, true
}

host_resize_apply :: proc(h: ^Host, m: window.Metrics) {
	if h.have_metrics && metrics_same(h.metrics, m) {
		h.metrics = m // repeated identical sample: only the revision advances
		return
	}
	h.metrics = m
	h.have_metrics = true
	if !host_accepting(h) {
		return
	}
	valid := metrics_ok(m)
	if valid {
		widths := h.tool_widths
		if widths[0] == 0 do widths = ctl_min_widths()
		h.layout = layout_compute_widths(m.width, m.height, widths)
	} else {
		h.layout = {}
	}
	rev, rok := succ_u64(h.layout_rev, max(u64))
	if !rok {
		fail(h, "layout revision exhausted")
		return
	}
	h.layout_rev = rev
	host_cancel_input(h)
	// The viewport change is published by lc_resize below as one descriptor revision, so the
	// controller's own redraw event is deliberately not observed a second time.
	if br := g.dispatch(host_ctrl(h), g.Set_Bounds{canvas_bounds(&h.layout)}); br.err != .None && valid && h.layout.canvas_valid {
		fail(h, "the controller refused the canvas bounds")
		return
	}
	if lc_resize(&h.lc, valid) {
		host_request_display(h)
	}
	host_settle(h)
}

host_focus :: proc(w: ^window.Window, user: rawptr, active: bool) {
	h := (^Host)(user)
	if active || !host_accepting(h) {
		return
	}
	if h.busy || h.in_decision {
		h.nested_dropped += 1
		h.focus_pending = true
		return
	}
	host_focus_lost(h)
}

// Focus or capture loss: cancels the gesture, clears the pressed control, the token and the
// Space state. Orphan continuations are then ignored.
host_focus_lost :: proc(h: ^Host) {
	if !host_accepting(h) {
		return
	}
	_, _ = dispatch(h, g.Focus_Lost{})
	h.route = .None
	h.token = 0
	h.has_pressed = false
	h.space = false
	host_bump_ui(h)
}

host_release_space :: proc(h: ^Host) {
	h.space = false
}

// ---- facts ---------------------------------------------------------------------------------

host_can_save :: proc(h: ^Host) -> bool {
	return !is_demo(h) && h.fs.has_path && lc_may_edit(&h.lc) && !h.lc.save_off && !h.lc.saving && h.route == .None
}

host_facts :: proc(h: ^Host) -> Facts {
	doc := host_canvas(h)
	ud, rd := d.history_depths(doc)
	return Facts {
		tool = doc.tool,
		color = doc.active_color,
		width = doc.stroke_width,
		zoom = doc.camera.zoom,
		undo_depth = ud,
		redo_depth = rd,
		read_only = h.read_only,
		demo = is_demo(h),
		dirty = !h.lc.clean,
		save_ok = host_can_save(h),
		captured = h.route != .None,
	}
}

// ---- hooks: pointer ----------------------------------------------------------------------

host_pointer :: proc(w: ^window.Window, user: rawptr, e: window.Pointer) {
	h := (^Host)(user)
	if !host_accepting(h) || !h.have_metrics || !metrics_ok(h.metrics) {
		return
	}
	switch e.kind {
	case .Down, .Drag, .Up:
	case .Enter, .Leave, .Move:
		return
	}
	if !point_ok(e.x, e.y) {
		return
	}
	if h.busy || h.in_decision {
		// Refused before any host flag changes: capture and token stay in step with the
		// controller's gesture, which the event never reached.
		h.nested_dropped += 1
		return
	}
	if is_smoke(h) && h.win != nil {
		// A smoke run is self-driving: a stray native mouse event must not alter the canvas.
		if window.synthetic_event(h.win) == nil {
			return
		}
		h.smoke.pointer_events += 1
	}
	pos := d.Pt{f32(e.x), f32(e.y)}
	switch e.kind {
	case .Down:
		pointer_down(h, e.x, e.y, pos)
	case .Drag:
		pointer_drag(h, pos)
	case .Up:
		pointer_up(h, e.x, e.y, pos)
	case .Enter, .Leave, .Move:
	}
}

pointer_down :: proc(h: ^Host, x, y: f64, pos: d.Pt) {
	if h.route != .None { // a lost release: close the old gesture first
		host_cancel_input(h)
	}
	if ctl, hit := layout_hit(&h.layout, x, y); hit {
		h.route = .Button
		h.pressed = ctl
		h.pressed_rev = h.layout_rev
		h.has_pressed = true
		host_bump_ui(h)
		return
	}
	if !layout_in_canvas(&h.layout, x, y) {
		return
	}
	// A controller redraw already includes the new toolbar state on the
	// next frame. Require a separate revision only on a silent capture
	// or if a reentrant frame consumed the revision before route changed.
	before := h.lc.dsc
	if h.space {
		res, ran := dispatch(h, g.Down{.Middle, pos})
		if ran && res.err == .None {
			if tok := g.state(host_ctrl(h)).middle; tok != 0 {
				h.route = .Pan
				h.token = tok
				if h.lc.dsc == before || h.lc.prep_dsc == h.lc.dsc {host_bump_ui(h)}
			}
		}
		return
	}
	res, ran := dispatch(h, g.Down{.Left, pos})
	if ran && res.err == .None {
		if tok := g.state(host_ctrl(h)).left; tok != 0 {
			h.route = .Canvas
			h.token = tok
			if h.lc.dsc == before || h.lc.prep_dsc == h.lc.dsc {host_bump_ui(h)}
		}
	}
}

pointer_drag :: proc(h: ^Host, pos: d.Pt) {
	switch h.route {
	case .Canvas, .Pan:
		res, ran := dispatch(h, g.Move{h.token, pos})
		if ran && res.err != .None {
			host_cancel_input(h)
		}
	case .Button, .None:
	}
}

pointer_up :: proc(h: ^Host, x, y: f64, pos: d.Pt) {
	before := h.lc.dsc
	route := h.route
	token := h.token
	switch route {
	case .None:
		return // orphan release
	case .Canvas:
		h.route = .None
		h.token = 0
		res, ran := dispatch(h, g.Up{.Left, token, pos})
		if ran && res.err != .None {
			_, _ = dispatch(h, g.Cancel{})
		}
		if h.lc.dsc == before {host_bump_ui(h)}
	case .Pan:
		h.route = .None
		h.token = 0
		res, ran := dispatch(h, g.Up{.Middle, token, pos})
		if ran && res.err != .None {
			_, _ = dispatch(h, g.Cancel{})
		}
		if h.lc.dsc == before {host_bump_ui(h)}
	case .Button:
		ctl := h.pressed
		same_layout := h.pressed_rev == h.layout_rev
		h.route = .None
		h.has_pressed = false
		host_bump_ui(h)
		if !same_layout {
			return
		}
		hit, ok := layout_hit(&h.layout, x, y)
		if !ok || hit != ctl {
			return
		}
		host_activate(h, ctl)
	}
}

host_scroll :: proc(w: ^window.Window, user: rawptr, e: window.Scroll) {
	// Scrolling is not part of the contract: ignored.
}

// Activates a control once, as a click that began and ended on it. Disabled and read-only
// controls do nothing.
host_activate :: proc(h: ^Host, ctl: Ctl) {
	st := ctl_state(host_facts(h), ctl)
	if h.read_only && ctl_mutating(ctl) {
		set_status(h, "read-only")
		return
	}
	if !st.enabled {
		return
	}
	switch a in ctl_action(ctl) {
	case g.Set_Tool:
		_, _ = dispatch(h, a)
	case g.Set_Color:
		_, _ = dispatch(h, a)
	case g.Toolbar:
		_, _ = dispatch(h, a)
	case Save_Request:
		host_save(h)
	}
}

// ---- hooks: keys -------------------------------------------------------------------------

host_key :: proc(w: ^window.Window, user: rawptr, k: window.Key) -> bool {
	h := (^Host)(user)
	if !host_accepting(h) {
		return false
	}
	if is_smoke(h) && h.win != nil && window.synthetic_event(h.win) == nil {
		return false // the self-driving smoke run ignores native keys
	}
	p := plan_key(k)
	if p.intent == .None {
		return p.consume
	}
	if h.busy || h.in_decision {
		h.nested_dropped += 1
		if p.intent == .Space_Up && h.space {
			h.space_up_pending = true
		}
		if p.intent == .Close {
			h.close_intent = true
		}
		return false
	}
	return host_run_intent(h, p)
}

host_run_intent :: proc(h: ^Host, p: Key_Plan) -> bool {
	switch p.intent {
	case .None:
	case .Save:
		if h.read_only {
			set_status(h, "read-only: not saved")
		} else {
			host_save(h)
		}
	case .Undo:
		if h.read_only {
			set_status(h, "read-only")
		} else {
			host_cancel_if_captured(h)
			_, _ = dispatch(h, g.Toolbar{.Undo})
		}
	case .Redo:
		if h.read_only {
			set_status(h, "read-only")
		} else {
			host_cancel_if_captured(h)
			_, _ = dispatch(h, g.Toolbar{.Redo})
		}
	case .Cancel:
		had_press := h.has_pressed
		host_cancel_input(h)
		h.space = false
		_, _ = dispatch(h, g.Cancel{})
		if had_press {
			host_bump_ui(h) // the cancelled button press is part of the picture
		}
	case .Space_Down:
		h.space = true
	case .Space_Up:
		h.space = false
	case .Close:
		_ = host_close_intent(h)
	}
	return p.consume
}

host_cancel_if_captured :: proc(h: ^Host) {
	if h.route == .Canvas || h.route == .Pan {
		host_cancel_input(h)
	}
}

// ---- save --------------------------------------------------------------------------------

// Explicit Save (Cmd-S or the button). Never called from close, draw or teardown. The
// transaction: authority, encode, independent verification, preallocated next baseline,
// guarded atomic replacement, and only then the new baseline.
host_save :: proc(h: ^Host) {
	drawing_recovery_retry(h)
	if !host_enter(h) {
		return
	}
	defer host_leave(h)
	if h.lc.clean {
		// Cmd-S and the button share one rule: a clean document is never rewritten, so the
		// file's identity, mtime and baseline stay exactly as they were.
		set_status_nested(h, "nothing to save")
		return
	}
	switch lc_save_begin(&h.lc) {
	case .Granted:
	case .Not_Live:
		return
	case .Read_Only:
		set_status_nested(h, "read-only: not saved")
		return
	case .Disabled:
		set_status_nested(h, "saving disabled: reopen the file")
		return
	case .Busy:
		return
	}
	if is_demo(h) || !h.fs.has_path || h.route != .None || !h.lc.editable {
		lc_save_end(&h.lc, .Pre_Rename, h.lc.clean)
		set_status_nested(h, "nothing to save")
		return
	}
	proposed: c.Encoded
	defer c.encoded_destroy(&proposed)
	if !doc_encode_current(&h.doc, &proposed) {
		lc_save_end(&h.lc, .Pre_Rename, h.lc.clean)
		set_status_nested(h, "cannot serialize the document")
		return
	}
	bytes := c.json(&proposed)
	if len(bytes) > MAX_FILE_BYTES || !verify_proposed(json_bytes(&proposed), doc_view(&h.doc), h.allocator) {
		lc_save_end(&h.lc, .Pre_Rename, h.lc.clean)
		set_status_nested(h, "the encoded document did not verify")
		return
	}
	// Preallocate the next baseline before touching the disk.
	next_raw, rerr := make([]u8, len(bytes), h.allocator)
	if rerr != nil {
		lc_save_end(&h.lc, .Pre_Rename, h.lc.clean)
		set_status_nested(h, "out of memory")
		return
	}
	copy(next_raw, bytes)
	next_canon: c.Encoded
	if perr := c.encode(&next_canon, doc_view(&h.doc), h.allocator); perr.code != .None {
		delete(next_raw, h.allocator)
		lc_save_end(&h.lc, .Pre_Rename, h.lc.clean)
		set_status_nested(h, "out of memory")
		return
	}
	h.io_calls += 1
	out := file_save(&h.fs, bytes, string(h.doc.raw))
	switch out.err {
	case .None:
		delete(h.doc.raw, h.allocator)
		h.doc.raw = next_raw
		c.encoded_destroy(&h.doc.canon)
		h.doc.canon = next_canon
		lc_save_end(&h.lc, .Verified, !host_dirty(h))
		drawing_recovery_saved(h)
		set_status_nested(h, "saved")
	case .Post_Rename:
		delete(next_raw, h.allocator)
		c.encoded_destroy(&next_canon)
		lc_save_end(&h.lc, .Uncertain, false)
		set_status_nested(h, out.detail)
	case .External_Change, .Parent, .Unsupported_Metadata:
		delete(next_raw, h.allocator)
		c.encoded_destroy(&next_canon)
		lc_save_end(&h.lc, .Conflict, !host_dirty(h))
		set_status_nested(h, out.detail)
	case .Usage, .Not_Found, .Symlink, .Not_Regular, .Too_Large, .Invalid_UTF8, .Incomplete, .Unstable, .Io, .Disabled, .No_Destination, .Allocation:
		delete(next_raw, h.allocator)
		c.encoded_destroy(&next_canon)
		lc_save_end(&h.lc, .Pre_Rename, !host_dirty(h))
		set_status_nested(h, out.detail)
	}
}

// ---- close decision ------------------------------------------------------------------------

// The single route for Cmd-W, Cmd-Q, the window's close button and a host request. Returns
// true when the close may proceed immediately. A dirty editable session never closes
// without an explicit choice; the choice is asked from the service tick, outside nested
// callbacks. Nothing is written by any outcome except an explicit Save.
host_close_intent :: proc(h: ^Host) -> bool {
	if h.close_approved || h.lc.phase != .Live || h.failed {
		return true
	}
	if h.busy || h.in_decision {
		h.close_intent = true
		return false
	}
	host_cancel_input(h)
	_, _ = dispatch_unguarded(h, g.Cancel{})
	switch lc_request_close(&h.lc, false) {
	case .Closed:
		host_request_close(h)
		return true
	case .Vetoed:
		h.decision_pending = true
		timer_ensure(h)
		set_status(h, "unsaved changes")
		return false
	case .Not_Live:
		return true
	}
	return false
}

// Asked from the service tick. Cancel is the default.
host_run_decision :: proc(h: ^Host) {
	if !h.decision_pending || h.busy || h.in_decision || h.lc.phase != .Live {
		return
	}
	h.decision_pending = false
	can_save := !is_demo(h) && h.fs.has_path && h.lc.editable && !h.lc.save_off
	h.in_decision = true
	choice := Close_Choice.Cancel
	if h.ask != nil {
		choice = h.ask(h, can_save)
	} else {
		choice = native_ask(h, can_save)
	}
	h.in_decision = false
	// Resize, blur, Space release and redraw that the modal alert queued are applied now,
	// whatever the choice. A close intent that arrived meanwhile is redundant: the decision
	// it asks for was just made.
	h.close_intent = false
	host_unwind(h, false)
	if h.lc.phase == .Live && h.native.window != nil && h.native.view != nil {
		_ = modal_focus.restore(h.native.window, h.native.view)
	}
	switch choice {
	case .Cancel:
		set_status(h, "")
	case .Discard:
		drawing_recovery_discard(h)
		if lc_request_close(&h.lc, true) == .Closed {
			host_request_close(h)
		}
	case .Save:
		if !can_save {
			return
		}
		gen := h.lc.gen
		host_save(h)
		// The same revision must be clean before closing.
		if h.lc.gen == gen && h.lc.clean {
			if lc_request_close(&h.lc, false) == .Closed {
				host_request_close(h)
			}
		}
	}
}

// ---- time --------------------------------------------------------------------------------

now_ns :: proc() -> i64 {
	return i64(time.tick_now()._nsec)
}

sleep_short :: proc() {
	time.sleep(500 * time.Microsecond)
}
