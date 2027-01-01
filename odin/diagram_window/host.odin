#+build darwin
package emaki_diagram_window

// The native diagram editor host. One Host owns, at a fixed address for the whole
// blocking window.run, the builtin catalog, the single stable edit.Session, the input
// controller, the presenter, the file state, the Metal painters and view, the completion
// slots and the service timer. Only the main thread touches it; GPU completion latches write
// only their own atomic slot.
//
// Single document authority. input.Binding and presenter.Source designate the same
// session and catalog with the same fresh nonzero epochs. The window never borrows
// diagram_command.Session.ed. Native input mutates the session through the controller; a JSON
// command runs the command bridge on the same session and host_publish brings the controller
// in line.
//
// Teardown order: close hook (timer, completions, view, painters) while Gekko still owns
// the renderer; after run presenter, controller, session, catalog, file state, strings.

import "../key_rules"
import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:time"
import AK "vendor:darwin/AppKit"
import NS "core:sys/darwin/Foundation"
import dg "../diagram"
import catalog "../diagram_catalog"
import edit "../diagram_edit"
import codec "../diagram_io"
import input "../diagram_input"
import presenter "../diagram_presenter"
import dview "../diagram_view"
import tools "../diagram_tools"
import watch "../diagram_watch"
import gm "../../vendor/gekko/gpu"
import paths "../../vendor/gekko/paths"
import gtext "../../vendor/gekko/text"
import window "../../vendor/gekko/window"

WINDOW_WIDTH :: 960.0
WINDOW_HEIGHT :: 640.0
TICK_INTERVAL :: 0.02 // seconds, only while work is pending
WATCH_IDLE_MAX_NS :: u64(1_000_000_000) // an idle watcher still compares the libraries this often
CLOSE_WAIT_NS :: i64(3_000_000_000)
BACKGROUND :: [4]f64{0.97, 0.97, 0.98, 1}
BUILTIN_DEFAULT_SHAPE :: tools.DEFAULT_SHAPE

SLOT_FREE :: u32(0)
SLOT_PENDING :: u32(1)
SLOT_OK :: u32(2)
SLOT_ERR :: u32(3)

Mode :: enum u8 {
	Edit,
	Smoke,
	Journey,
}

Up :: enum u8 {
	Catalog,
	Session,
	Controller,
	Presenter,
	Path_Painter,
	Text_Painter,
	View,
	Watcher,
}
Ups :: bit_set[Up;u8]

// What a frame contained, recorded at encode time and kept with its terminal outcome.
Frame_Meta :: struct {
	seq:      u32,
	gen:      u64,
	catalog_epoch: u64, // catalog identity the frame was assembled against
	x:        f64, // x of the element "box" at assembly (smoke evidence)
	has_box:  bool,
	can_undo: bool,
	can_redo: bool,
	items:    int,
	drawn:    bool, // the encode produced a nonnil submission (visible drawing)
}

// One stable slot per encoded frame. The latch state is the only word a completion thread
// touches and it is the last access (release store).
Host_Slot :: struct {
	// lifetime: the host owns this storage at a stable address until the latch is retired,
	// after a terminal state or a definitive abandonment; a pinned host never frees it.
	latch: gm.Latch,
	used:  bool, // main thread only: a zero latch also reads Pending
	sub:   dview.Submission,
	inc:   u64,
	meta:  Frame_Meta,
}

Host :: struct {
	recovery: Diagram_Recovery,
	ctx:            runtime.Context,
	allocator:      runtime.Allocator,
	mode:           Mode,
	headless:       bool, // tests: no AppKit window and no Metal resources
	quiet:          bool, // tests: no stderr
	read_only:      bool,
	failed:         bool,
	leaked:         bool, // a completion never arrived: the host memory must stay allocated
	close_wait_ns:  i64, // bounded close wait; zero selects CLOSE_WAIT_NS
	diag:           [256]u8,
	diag_len:       int,
	up:             Ups,
	io_calls:       int, // file operations performed (zero in smoke)
	// document source
	path:           string, // owned, "" for smoke
	fs:             File_State,
	disk:           string, // owned: exact bytes at open or the last verified replacement
	canon:          string, // owned: canonical JSONL of the clean baseline
	// owners
	catalog_res:    catalog.Load_Result,
	sess:           edit.Session,
	ctrl:           input.Controller,
	prs:            presenter.Presenter,
	prs2:           presenter.Presenter, // staging slot for catalog reloads (see watch.odin)
	active_slot:    u8, // which of prs and prs2 is the live presenter
	active_cat:     ^catalog.Catalog, // the catalog the session, controller and presenter use
	libs:           ^watch.Watcher, // external shape libraries, nil without --library
	reader:         watch.Reader, // tests inject a scripted reader before open
	lib_fs:         watch.Fs_Counters,
	reload:         Reload_Stats,
	last_reload:    Reload_Outcome,
	on_reloaded:    Reloaded_Hook, // LibrariesReloaded notification, cleared at stop
	menu:           Action_Menu, // the one live native action menu, released on replacement
	consumer:       ^Consumer, // the native registration of that menu and the result receiver
	recover:        bool, // only the application's Edit startup accepts the builtin baseline
	degraded:       bool, // the builtin catalog stands in for unavailable libraries
	warning:        [watch.MAX_DIAG_BYTES]u8, // library warning, cleared by a verified replacement
	warning_len:    int,
	stopping:      bool, // admission closed: no further reload work may start
	fake_clock:     bool, // tests: host_clock returns clock_value
	clock_value:    u64,
	binding:        input.Binding,
	source:         presenter.Source,
	lc:             Lifecycle,
	// borrowed from the window session
	win:            ^window.Window,
	native:         window.Native,
	renderer:       ^gm.Renderer,
	metrics:        window.Metrics,
	have_metrics:   bool,
	// Metal
	pp:             paths.Painter,
	tp:             gtext.Painter,
	view:           dview.View,
	slots:          [SLOT_COUNT]Host_Slot,
	frame_errors:   int,
	frames_ok:      int,
	// input state
	capture:        bool,
	button:         input.Mouse_Button, // the button that owns the captured gesture
	token:          u64,
	swallow:        bool, // after a double click, ignore the rest of the press
	space:          bool,
	shape_idx:      int,
	synth_chars:    string, // headless key characters (borrowed, test owned)
	close_pending:  bool, // a close requested inside the guard: AppKit runs after host_leave
	busy:           bool, // a mutation, prepare, encode or save is in progress
	nested_dropped: int, // events and draws refused or deferred because `busy` was held
	// Work that arrived while `busy` was held and is applied by host_leave when it unwinds.
	pending_resize:     window.Metrics, // newest coalesced resize sample
	has_pending_resize: bool,
	resize_coalesced:   int,
	focus_pending:      bool, // a blur arrived while busy: cancel gestures on unwind
	space_up_pending:   bool, // a Space release arrived while busy
	title_dirty:        bool, // a title update was postponed (AppKit never runs while busy)
	redraw_pending:     bool, // a draw callback was abandoned while busy: wake on unwind
	draw_deferred:      bool, // the running draw returns through window.defer_frame
	unwinding_draw:     bool, // nested input dispatch must leave the wake to the timer
	// feedback
	status:         [96]u8,
	status_len:     int,
	save_fail:      [96]u8, // separate slot: a save failure survives library reload status
	save_fail_len:  int,
	title:          [320]u8,
	title_len:      int,
	// service timer
	timer:          window.Service_Timer, // the Host must not move until it is released
	timer_parked:   bool, // the next fire was moved past the tick cadence
	watch_idle_ns:  u64, // wait before the next idle library poll
	timer_fault:    bool, // tests: the headless timer_start reports failure
	// counters visible to tests
	display_requests: int,
	close_requests:   int,
	defers:           int,
	smoke:          Smoke,
	journey:        Journey,
}

g_epoch: u64

// Fresh nonzero identity. Never wraps and never repeats within the process.
fresh_epoch :: proc() -> (u64, bool) {
	for {
		old := intrinsics.atomic_load(&g_epoch)
		if old >= max(u64) - 1 {
			return 0, false // exhausted: the counter never advances past its last identity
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
		fmt.eprintfln("diagram-window: %s", msg)
	}
}

diag_text :: proc(h: ^Host) -> string {
	return string(h.diag[:h.diag_len])
}

// Latches a host failure and asks for an orderly failed close.
fail :: proc(h: ^Host, format: string, args: ..any) {
	if !h.failed {
		msg := fmt.tprintf(format, ..args)
		diag(h, "%s", msg)
	}
	h.failed = true
	lc_fail(&h.lc)
	host_request_close(h)
}

// Records (or with "" clears) the save failure. Reload status never touches this slot.
set_save_failure :: proc(h: ^Host, msg: string) {
	n := min(len(msg), len(h.save_fail))
	for n < len(msg) && n > 0 && (msg[n] & 0xC0) == 0x80 {
		n -= 1
	}
	copy(h.save_fail[:n], msg[:n])
	h.save_fail_len = n
	update_title(h)
}

// Records the library warning. It is kept apart from tool status and save failures.
set_library_warning :: proc(h: ^Host, msg: string) {
	n := min(len(msg), len(h.warning))
	for n < len(msg) && n > 0 && (msg[n] & 0xC0) == 0x80 {
		n -= 1
	}
	copy(h.warning[:n], msg[:n])
	h.warning_len = n
	update_title(h)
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
	if h.win != nil {
		if h.busy {
			h.close_pending = true // never call AppKit inside host_enter..host_leave
			return
		}
		window.request_close(h.win)
	}
}

host_defer_frame :: proc(h: ^Host) -> bool {
	h.defers += 1
	if h.win == nil {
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

tool_name :: proc(k: input.Tool_Kind) -> string {
	switch k {
	case .Select:
		return "select"
	case .Insert:
		return "insert"
	case .Connect_Straight:
		return "connect"
	case .Connect_Orthogonal:
		return "connect-orthogonal"
	}
	return "?"
}

// Active tool, shape, read-only, modified and error feedback, written only when it changes.
build_title :: proc(h: ^Host, sb: ^strings.Builder) {
	name := "smoke"
	if h.mode == .Edit {
		name = base_name(h.path)
	}
	strings.write_string(sb, "Diagram — ")
	strings.write_string(sb, name)
	if !h.lc.clean {
		strings.write_string(sb, " •")
	}
	if h.read_only {
		strings.write_string(sb, " [read-only]")
	}
	strings.write_string(sb, " — ")
	strings.write_string(sb, tool_name(h.ctrl.tool))
	if h.ctrl.tool == .Insert && len(h.ctrl.tool_shape) > 0 {
		strings.write_string(sb, " ")
		strings.write_string(sb, h.ctrl.tool_shape)
	}
	if h.save_fail_len > 0 {
		strings.write_string(sb, " — ")
		strings.write_string(sb, string(h.save_fail[:h.save_fail_len]))
	}
	warning := ""
	if h.warning_len > 0 {
		warning = strings.concatenate({"libraries: ", string(h.warning[:h.warning_len])}, context.temp_allocator)
		strings.write_string(sb, " — ")
		strings.write_string(sb, warning)
	}
	// A status that only repeats the start of the warning is not written twice.
	if h.status_len > 0 && !(len(warning) > 0 && strings.has_prefix(warning, string(h.status[:h.status_len]))) {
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
	if h.headless || h.native.window == nil || .Controller not_in h.up {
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

// Canonical JSONL of the live session (owned by the caller).
canonical_text :: proc(h: ^Host) -> (s: string, ok: bool) {
	sr: codec.Serialize_Result
	snap := edit.snapshot(&h.sess)
	codec.serialize_doc_jsonl(snap.doc, &sr, h.allocator)
	defer codec.serialize_result_destroy(&sr)
	if !sr.ok {
		return "", false
	}
	cl, err := strings.clone(sr.text, h.allocator)
	if err != nil {
		return "", false
	}
	return cl, true
}

// Whether the live document serializes to exactly the clean baseline. Undo back to the
// original content becomes clean even though the generation advanced.
canon_equal :: proc(h: ^Host) -> bool {
	sr: codec.Serialize_Result
	snap := edit.snapshot(&h.sess)
	codec.serialize_doc_jsonl(snap.doc, &sr, h.allocator)
	defer codec.serialize_result_destroy(&sr)
	return sr.ok && sr.text == h.canon
}

// Builds the single owner set from JSONL text: builtin catalog, parse, one session,
// controller, presenter, matching epochs and bindings. Every acquisition is recorded in
// `up` so a failure part way is unwound exactly once by host_destroy.
host_open_document :: proc(h: ^Host, source: string, label: string, libs: []string = nil) -> bool {
	if !catalog.load_builtin(&h.catalog_res, h.allocator) {
		diag(h, "cannot load the builtin shape catalog")
		return false
	}
	h.up += {.Catalog}
	h.active_cat = &h.catalog_res.catalog
	if len(libs) > 0 && !host_libs_start(h, libs) {
		return false
	}
	pr: codec.Parse_Result
	codec.parse_doc_jsonl(source, &pr, h.allocator)
	defer codec.parse_result_destroy(&pr)
	if !pr.ok {
		if h.degraded {
			// A refused recovery reports exactly what a strict open reports.
			diag(h, "%s", watch.diag_string(&h.libs.diag))
		} else {
			diag(h, "%s:%d: %s", label, pr.err.line, pr.err.message)
		}
		return false
	}
	shapes := catalog.view(h.active_cat)
	if h.libs != nil {
		// The same checks the reload runs, applied to the parsed document before any session
		// exists, so a refusal leaves nothing but the catalog and watcher to unwind.
		rep: edit.Compat_Report
		if !edit.catalog_validate_doc(&pr.doc.doc, shapes, h.allocator, &rep) {
			if h.degraded {
				diag(h, "%s", watch.diag_string(&h.libs.diag))
				return false
			}
			tx: watch.Text
			diag(h, "%s: libraries: %s", label, compat_message(&tx, rep))
			return false
		}
	}
	if st := edit.session_init(&h.sess, &pr.doc.doc, shapes, h.allocator); st != .Ok {
		diag(h, "%s: cannot create the editing session: %v", label, st)
		return false
	}
	h.up += {.Session}
	if st := input.controller_init(&h.ctrl, h.allocator); st != .Ok {
		diag(h, "cannot create the input controller: %v", st)
		return false
	}
	h.up += {.Controller}
	if st := presenter.presenter_init(&h.prs, h.allocator); st != .Ok {
		diag(h, "cannot create the presenter: %v", st)
		return false
	}
	h.up += {.Presenter}
	se, sok := fresh_epoch()
	ce, cok := fresh_epoch()
	if !sok || !cok {
		diag(h, "identity counters exhausted")
		return false
	}
	h.binding = input.Binding {
		session       = &h.sess,
		catalog       = h.active_cat,
		session_epoch = se,
		catalog_epoch = ce,
	}
	h.source = presenter.Source {
		session       = &h.sess,
		catalog       = h.active_cat,
		session_epoch = se,
		catalog_epoch = ce,
	}
	if st := input.controller_bind(&h.ctrl, h.binding); st != .Ok {
		diag(h, "cannot bind the input controller: %v", st)
		return false
	}
	input.controller_set_editable(&h.ctrl, !h.read_only)
	canon, cok2 := canonical_text(h)
	if !cok2 {
		diag(h, "%s: cannot serialize the document", label)
		return false
	}
	h.canon = canon
	if !lc_open(&h.lc, se, !h.read_only) {
		diag(h, "cannot start the lifecycle")
		return false
	}
	h.shape_idx = default_shape_index(h)
	if h.libs != nil {
		if h.degraded {
			return host_degraded_finish(h)
		}
		return host_libs_finish(h)
	}
	return true
}

// Opens one existing file through a retained parent descriptor and then the document from
// its exact bytes. The bytes stay as the disk baseline.
host_open_path :: proc(h: ^Host, path: string, libs: []string = nil) -> bool {
	data, ferr := file_open(&h.fs, path, h.allocator)
	if ferr != .None {
		diag(h, "%s: %s", path, file_error_text(ferr))
		return false
	}
	h.io_calls += 1
	h.disk = string(data)
	cloned, cerr := strings.clone(path, h.allocator)
	if cerr != nil {
		diag(h, "out of memory")
		return false
	}
	h.path = cloned
	return host_open_document(h, h.disk, path, libs)
}

shape_defs :: proc(h: ^Host) -> []dg.Shape_Def {
	return catalog.view(h.active_cat).shapes
}

default_shape_index :: proc(h: ^Host) -> int {
	return tools.default_shape(h.active_cat)
}

// The binding and source designate one session and catalog with identical epochs.
host_single_authority :: proc(h: ^Host) -> bool {
	if h.binding.session != &h.sess || h.source.session != &h.sess {
		return false
	}
	if h.binding.catalog != h.source.catalog || h.binding.catalog != h.active_cat || h.active_cat == nil {
		return false
	}
	if h.libs != nil {
		published := watch.active_catalog(h.libs)
		if h.degraded && !h.libs.has_active && published == nil {
			published = &h.catalog_res.catalog
		}
		if h.active_cat != published || h.sess.catalog != catalog.view(h.active_cat) {
			return false
		}
	} else if h.active_cat != &h.catalog_res.catalog {
		return false
	}
	if h.binding.session_epoch != h.source.session_epoch || h.binding.catalog_epoch != h.source.catalog_epoch {
		return false
	}
	return h.binding.session_epoch != 0 && h.binding.catalog_epoch != 0 && h.lc.epoch == h.binding.session_epoch
}

// Releases the owners in reverse acquisition order, once. Safe after a partial open.
host_destroy :: proc(h: ^Host) {
	if h.leaked {
		return // pending completion blocks still point into the host
	}
	host_watch_stop(h) // close admission first
	consumer_release(h) // revoke the native senders before anything they reach is freed
	action_menu_release(h)
	window.timer_invalidate(&h.timer) // then make the timer unreachable before anything it reaches is freed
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
	if .Presenter in h.up {
		presenter.presenter_destroy(&h.prs)
		presenter.presenter_destroy(&h.prs2)
		h.up -= {.Presenter}
	}
	if .Controller in h.up {
		input.controller_detach(&h.ctrl)
		input.controller_destroy(&h.ctrl)
		h.up -= {.Controller}
	}
	if .Session in h.up {
		edit.session_destroy(&h.sess)
		h.up -= {.Session}
	}
	if .Watcher in h.up {
		host_watch_destroy(h)
	}
	if .Catalog in h.up {
		catalog.load_result_destroy(&h.catalog_res)
		h.up -= {.Catalog}
	}
	file_state_destroy(&h.fs)
	if len(h.path) > 0 {
		delete(h.path, h.allocator)
		h.path = ""
	}
	if len(h.disk) > 0 {
		delete(h.disk, h.allocator)
		h.disk = ""
	}
	if len(h.canon) > 0 {
		delete(h.canon, h.allocator)
		h.canon = ""
	}
}

// ---- change observation ------------------------------------------------------------------

Probe :: struct {
	gen: u64,
	rev: u64,
	cam: dg.Diagram_Camera,
}

probe_of :: proc(h: ^Host) -> Probe {
	snap := edit.snapshot(&h.sess)
	return Probe{gen = snap.generation, rev = input.controller_revision(&h.ctrl), cam = input.controller_camera(&h.ctrl)}
}

// Compares before and after an event, even when it was rejected: synchronization with the
// session may have discarded a gesture or intersected the selection.
host_after :: proc(h: ^Host, before: Probe) {
	after := probe_of(h)
	gen_changed := after.gen != before.gen
	dsc := after.rev != before.rev || after.cam != before.cam
	if !gen_changed && !dsc {
		return
	}
	clean := h.lc.clean
	if gen_changed {
		clean = canon_equal(h)
	}
	if lc_changed(&h.lc, after.gen, dsc, clean) {
		host_request_display(h)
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
	return !h.failed && lc_live(&h.lc) && .Controller in h.up
}

// Enters a mutation, prepare, encode or save section. Returns false (and counts the refusal)
// when one is already running; the caller then drops or defers its work and never touches
// the document, the controller or the host input flags.
host_enter :: proc(h: ^Host) -> bool {
	if h.busy {
		h.nested_dropped += 1
		return false
	}
	h.busy = true
	return true
}

// Leaves the section and applies what arrived while it was held, in a fixed order: the
// newest coalesced resize, a blur (cancels gestures), a missed Space release, the postponed
// title and finally the wake for a draw that was abandoned because of the section. Each pending
// item is cleared before it is applied, so the unwind cannot recurse into itself.
host_leave :: proc(h: ^Host) {
	h.busy = false
	// A draw that returns through window.defer_frame is folded by Gekko into "waiting for a
	// fresh request" only after the hook returns: a request issued during this unwind would be
	// lost. Such work is kept as retained damage and woken by the service timer instead.
	outer := h.unwinding_draw
	h.unwinding_draw = outer || h.draw_deferred
	h.draw_deferred = false
	defer h.unwinding_draw = outer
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
	if h.title_dirty {
		h.title_dirty = false
		update_title(h)
	}
	consumer_refresh(h) // results recorded inside the section reach AppKit outside it
	if h.close_pending && h.win != nil {
		h.close_pending = false
		window.request_close(h.win)
	}
	// Only the outer leave can decide whether a retained frame is ready.
	// Focus changes can dispatch more than one controller command synchronously.
	if outer {
		return
	}
	if h.unwinding_draw {
		h.redraw_pending = false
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

// Sends one semantic event. Nested dispatch is refused. The Outcome is always released.
dispatch :: proc(h: ^Host, ev: input.Event) -> input.Status {
	if !host_accepting(h) {
		return .Not_Bound
	}
	if !host_enter(h) {
		return .Invalid_Argument
	}
	defer host_leave(h)
	before := probe_of(h)
	out: input.Outcome
	st := input.handle_event(&h.ctrl, ev, &out, h.allocator)
	published := out.doc_changed // a successful edit, undo or redo, even back to clean
	input.outcome_destroy(&out)
	host_after(h, before)
	if published {
		consumer_note(h, .Changed)
	}
	if st != .Ok && st != .Stale {
		set_status(h, input.status_string(st))
	}
	return st
}

// ---- hooks: resize and focus -------------------------------------------------------------

host_resize :: proc(w: ^window.Window, user: rawptr, m: window.Metrics) {
	h := (^Host)(user)
	if h.busy {
		// A nested resize must not change the viewport or the descriptor between prepare and
		// encode. The newest sample is coalesced and applied once, by host_leave.
		h.pending_resize = m
		h.has_pending_resize = true
		h.resize_coalesced += 1
		return
	}
	host_resize_apply(h, m)
}

host_resize_apply :: proc(h: ^Host, m: window.Metrics) {
	h.metrics = m
	h.have_metrics = true
	if !host_accepting(h) {
		return
	}
	valid := metrics_ok(m)
	if valid {
		_ = input.controller_set_viewport(&h.ctrl, {m.width, m.height})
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
	if h.busy {
		// The interrupted gesture is cancelled when the section unwinds; the host flags stay
		// in step with the controller until then.
		h.nested_dropped += 1
		h.focus_pending = true
		return
	}
	host_focus_lost(h)
}

host_focus_lost :: proc(h: ^Host) {
	if !host_accepting(h) {
		return
	}
	if h.space {
		_ = dispatch(h, input.Key_Event{cmd = .Space_Up})
		h.space = false
	}
	_ = dispatch(h, input.Key_Event{cmd = .Focus_Lost})
	h.capture = false
	h.swallow = false
}

host_release_space :: proc(h: ^Host) {
	if h.space && host_accepting(h) {
		_ = dispatch(h, input.Key_Event{cmd = .Space_Up})
		h.space = false
	}
}

// ---- hooks: pointer ----------------------------------------------------------------------

host_pointer :: proc(w: ^window.Window, user: rawptr, e: window.Pointer) {
	host_button((^Host)(user), .Left, e)
}

// One press, drag or release of either button. A press takes over from a live gesture of the
// other button; a drag or release of a button that does not own the gesture is ignored.
host_button :: proc(h: ^Host, button: input.Mouse_Button, e: window.Pointer) {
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
	if h.busy {
		// Refused before any host flag changes: capture, swallow and the token stay in step
		// with the controller's gesture, which the event never reached.
		h.nested_dropped += 1
		return
	}
	if (h.mode == .Smoke || h.mode == .Journey) && h.win != nil {
		// A self-driving run is self-driving: a stray native mouse event must not alter the canvas.
		if window.synthetic_event(h.win) == nil {
			return
		}
		if h.mode == .Smoke {h.smoke.pointer_events += 1}
	}
	pos := [2]f64{e.x, e.y}
	shift := .Shift in e.modifiers
	switch e.kind {
	case .Down:
		if h.capture { // a lost release: close the old gesture first
			_ = dispatch(h, input.Pointer_Exit{button = h.button, token = h.token})
			h.capture = false
		}
		h.swallow = false
		if button == .Left && e.click_count >= 2 {
			_ = dispatch(h, input.Double_Click{pos = pos})
			h.swallow = true
			return
		}
		st := dispatch(h, input.Pointer_Down{pos = pos, button = button, shift = shift})
		if st == .Ok {
			h.token = input.controller_token(&h.ctrl)
			h.button = button
			h.capture = true
		}
	case .Drag:
		if !h.capture || h.swallow || button != h.button {
			return
		}
		_ = dispatch(h, input.Pointer_Move{pos = pos, shift = shift, token = h.token})
	case .Up:
		if h.swallow && button == .Left {
			h.swallow = false
			return
		}
		if !h.capture || button != h.button {
			return // orphan release
		}
		h.capture = false
		if canvas_contains(pos.x, pos.y, h.metrics.width, h.metrics.height) {
			_ = dispatch(h, input.Pointer_Up{button = button, pos = pos, shift = shift, token = h.token})
		} else {
			_ = dispatch(h, input.Pointer_Exit{button = button, token = h.token})
		}
	case .Enter, .Leave, .Move:
	}
}

host_scroll :: proc(w: ^window.Window, user: rawptr, e: window.Scroll) {
	h := (^Host)(user)
	if !host_accepting(h) {
		return
	}
	if h.mode == .Smoke && h.win != nil && window.synthetic_event(h.win) == nil {
		return // the self-driving smoke run ignores native scrolling
	}
	if h.mode == .Journey {
        if !h.journey.armed || window.synthetic_event(h.win) == nil {return}
        h.journey.receipts += 1
    }
	wheel, ok := plan_scroll(e)
	if !ok {
		return
	}
	_ = dispatch(h, wheel)
}

// ---- hooks: keys -------------------------------------------------------------------------

event_chars :: proc(ev: ^AK.Event) -> string {
	if ev == nil {
		return ""
	}
	s := intrinsics.objc_send(^NS.Object, (^NS.Object)(ev), "characters")
	if s == nil {
		return ""
	}
	c := intrinsics.objc_send(cstring, s, "UTF8String")
	if c == nil {
		return ""
	}
	return string(c)
}

host_key :: proc(w: ^window.Window, user: rawptr, k: window.Key) -> bool {
	h := (^Host)(user)
	if !host_accepting(h) {
		return false
	}
	if h.mode == .Smoke && h.win != nil && window.synthetic_event(h.win) == nil {
		return false // the self-driving smoke run ignores native keys
	}
	if h.busy {
		// Not consumed and never partially applied. A missed Space release is remembered so
		// that pan mode cannot stay latched.
		h.nested_dropped += 1
		if k.kind == .Up && k.key_code == window.KEY_SPACE && h.space {
			h.space_up_pending = true
		}
		return false
	}
	if k.kind == .Down && key_rules.quit_key(k.event) {
		window.perform_close(w)
		return true
	}
	drafting := h.ctrl.draft.active
	chars := ""
	if k.kind == .Down {
		if k.event != nil && !h.headless {
			chars = event_chars(k.event)
		} else {
			chars = h.synth_chars
		}
	}
	p := plan_key(k, chars, drafting, h.space)
    if h.mode == .Journey {
        if !h.journey.armed || window.synthetic_event(h.win) == nil {return false}
        if k.kind != .Down || k.key_code != FIT_KEY_CODE || !p.consume {return false}
        h.journey.receipts += 1
    }
	return host_run_plan(h, p)
}

host_run_plan :: proc(h: ^Host, p: Key_Plan) -> bool {
	if p.kind == .None {
		return p.consume
	}
	if h.busy {
		h.nested_dropped += 1 // refused before any host flag (Space, tool, shape) changes
		return false
	}
	if p.mutating && h.read_only {
		set_status(h, "read-only")
		return true
	}
	switch p.kind {
	case .None:
	case .Command:
		if p.cmd == .Space_Down {
			h.space = true
		} else if p.cmd == .Space_Up {
			h.space = false
		}
		_ = dispatch(h, input.Key_Event{cmd = p.cmd})
	case .Text:
		_ = dispatch(h, input.Text_Input{text = p.text})
	case .Save:
		host_save(h)
	case .Tool:
		host_set_tool(h, p.tool)
	case .Cycle:
		host_cycle_shape(h, p.delta)
	}
	return p.consume
}

host_set_tool :: proc(h: ^Host, kind: input.Tool_Kind) {
	if h.busy {
		h.nested_dropped += 1
		return
	}
	if kind != .Select && h.read_only {
		set_status(h, "read-only")
		return
	}
	shape := ""
	if kind == .Insert {
		shapes := shape_defs(h)
		if len(shapes) == 0 {
			set_status(h, "no shapes")
			return
		}
		shape = shapes[h.shape_idx].id
	}
	if !host_enter(h) {
		return
	}
	before := probe_of(h)
	st := input.controller_set_tool(&h.ctrl, kind, shape)
	host_after(h, before)
	host_leave(h) // the status and title are written outside the section
	if st != .Ok {
		set_status(h, input.status_string(st))
	} else {
		set_status(h, "")
	}
}

host_cycle_shape :: proc(h: ^Host, delta: int) {
	if h.busy {
		h.nested_dropped += 1
		return
	}
	shapes := shape_defs(h)
	n := len(shapes)
	if n == 0 {
		return
	}
	h.shape_idx = tools.cycle_shape(h.shape_idx, delta, n)
	if h.ctrl.tool == .Insert {
		host_set_tool(h, .Insert)
	} else {
		set_status(h, shapes[h.shape_idx].id)
	}
}

// ---- save --------------------------------------------------------------------------------

// Explicit Cmd+S. Never called from close and never from draw.
host_save :: proc(h: ^Host) {
	diagram_recovery_retry(h)
	if !host_enter(h) {
		return
	}
	defer host_leave(h)
	switch lc_save_begin(&h.lc) {
	case .Granted:
	case .Not_Live:
		return
	case .Read_Only:
		set_status(h, "read-only: not saved")
		return
	case .Disabled:
		set_status(h, "saving disabled: reopen the file")
		return
	case .Busy:
		return
	}
	if !h.fs.has_path {
		lc_save_end(&h.lc, .Pre_Rename, h.lc.clean)
		set_save_failure(h, "no file to save")
		return
	}
	next_canon, cok := canonical_text(h)
	if !cok {
		lc_save_end(&h.lc, .Pre_Rename, h.lc.clean)
		set_save_failure(h, "cannot serialize the document")
		return
	}
	next_disk, derr := strings.clone(next_canon, h.allocator)
	if derr != nil {
		delete(next_canon, h.allocator)
		lc_save_end(&h.lc, .Pre_Rename, h.lc.clean)
		set_save_failure(h, "out of memory")
		return
	}
	h.io_calls += 1
	out := file_save(&h.fs, next_canon, h.disk)
	switch out.err {
	case .None:
		delete(h.disk, h.allocator)
		delete(h.canon, h.allocator)
		h.disk = next_disk
		h.canon = next_canon
		lc_save_end(&h.lc, .Verified, true)
		diagram_recovery_saved(h)
		set_save_failure(h, "")
		set_status(h, "saved")
	case .Post_Rename:
		delete(next_disk, h.allocator)
		delete(next_canon, h.allocator)
		lc_save_end(&h.lc, .Uncertain, canon_equal(h))
		set_save_failure(h, out.detail)
	case .External_Change, .Parent, .Unsupported_Metadata:
		delete(next_disk, h.allocator)
		delete(next_canon, h.allocator)
		lc_save_end(&h.lc, .Conflict, canon_equal(h))
		set_save_failure(h, out.detail)
	case .Usage, .Not_Found, .Symlink, .Not_Regular, .Too_Large, .Invalid_UTF8, .Incomplete, .Unstable, .Io, .Disabled, .No_Destination, .Allocation:
		delete(next_disk, h.allocator)
		delete(next_canon, h.allocator)
		lc_save_end(&h.lc, .Pre_Rename, canon_equal(h))
		set_save_failure(h, out.detail)
	}
}

// ---- time --------------------------------------------------------------------------------

now_ns :: proc() -> i64 {
	return i64(time.tick_now()._nsec)
}

sleep_short :: proc() {
	time.sleep(500 * time.Microsecond)
}

// macOS virtual key for the zero key used by Fit.
@(private) FIT_KEY_CODE :: window.KEY_0
