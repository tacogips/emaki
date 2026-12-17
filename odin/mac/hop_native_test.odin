#+build darwin
#+test
package main

// Windowless native host integration for Hop, with real components: a private NSView
// subclass prepared by the production `install_class`, a real Gekko text session and
// msync synchronizer, an editor.Engine, the scene, a Metal renderer and metalview.View, and
// the production hop Controller owned by the Host. Only `interpretKeyEvents:` is overridden,
// to count Gekko interpretations. Synthetic NSEvents are sent straight to the view; nothing
// is posted, no application is activated and no window opens. File and pasteboard effects
// are off (Smoke mode), so `io_calls` stays zero.
//
// One test procedure runs both editor modes because the view class (and the saved IMP table)
// is registered once per process. Run with -define:ODIN_TEST_THREADS=1.

import "base:intrinsics"
import "base:runtime"
import "core:testing"
import AK "vendor:darwin/AppKit"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"
import "../document"
import "../editor"
import hop "../hop"
import "../metalview"
import "../vim"
import gt "../../vendor/gekko/gputest"
import rf "../../tests/render_frame"
import ui "../../vendor/gekko/ui"
import ime "../../vendor/gekko/ime"
import window "../../vendor/gekko/window"
import msync "sync"
import hr "hop_route"

@(private = "file")
H_Probe :: struct {
	interprets: int,
	recurse:    rawptr, // event re-sent from inside interpretKeyEvents: (nil: none)
	recursed:   bool,
}

@(private = "file")
h_probe: H_Probe

@(private = "file")
H_NF :: NS._NSRange{NS.UInteger(ime.NOT_FOUND), 0}

@(private = "file")
h_interpret :: proc "c" (self: rawptr, _: NS.SEL, events: rawptr) {
	context = runtime.default_context()
	h_probe.interprets += 1
	if h_probe.recurse != nil && !h_probe.recursed {
		// The input method re-enters keyDown: while the outer delivery is still running.
		h_probe.recursed = true
		intrinsics.objc_send(nil, (^NS.Object)(self), "keyDown:", h_probe.recurse)
	}
}

@(private = "file")
H_CMD :: u64(1 << 20)
@(private = "file")
H_SHIFT :: u64(1 << 17)
@(private = "file")
H_CTRL :: u64(1 << 18)
@(private = "file")
H_OPT :: u64(1 << 19)
@(private = "file")
H_CAPS :: u64(1 << 16)

@(private = "file")
h_key :: proc(view: rawptr, chars: string, code: u16, flags: u64, repeat := false) {
	cs := ns_string(chars)
	defer ns_release(cs)
	ev := AK.Event.keyEventWithType(.KeyDown, NS.Point{0, 0}, transmute(AK.EventModifierFlags)NS.UInteger(flags), 0, 0, nil, cs, cs, repeat, code)
	intrinsics.objc_send(nil, (^NS.Object)(view), "keyDown:", ev)
}

// The equivalent probe the window server sends first for Command chords.
@(private = "file")
h_equivalent :: proc(view: rawptr, chars: string, code: u16, flags: u64, repeat := false) -> bool {
	cs := ns_string(chars)
	defer ns_release(cs)
	ev := AK.Event.keyEventWithType(.KeyDown, NS.Point{0, 0}, transmute(AK.EventModifierFlags)NS.UInteger(flags), 0, 0, nil, cs, cs, repeat, code)
	return intrinsics.objc_send(bool, (^NS.Object)(view), "performKeyEquivalent:", ev)
}

@(private = "file")
h_phase :: proc(h: ^Host) -> hop.Phase {
	return hop.controller_phase(&h.hop)
}

FIXTURE_HOP_NATIVE :: "one two three\nfour five six\nseven eight nine\n"

@(private = "file")
Fixture :: struct {
	h:        ^Host,
	view:     rawptr,
	fixture:  gt.Fixture,
}

@(private = "file")
fixture_make :: proc(t: ^testing.T, cls: NS.Class, vim_on: bool, text: string = FIXTURE_HOP_NATIVE) -> (f: ^Fixture) {
	f = new(Fixture)
	raw := intrinsics.objc_send(^AK.View, (^AK.View)(cls), "alloc")
	f.view = rawptr(intrinsics.objc_send(^AK.View, raw, "initWithFrame:", NS.Rect{{0, 0}, {360, 200}}))
	h := new(Host)
	f.h = h
	h.ctx = context
	h.allocator = context.allocator
	h.mode = .Smoke // no file or pasteboard IO
	h.fs.dirfd = -1
	cfg := editor.config_default()
	cfg.vim_enabled = vim_on
	if err := editor.engine_init(&h.eng, text, cfg, h.allocator); err != .None {
		testing.fail_now(t, "engine_init failed")
	}
	ui.window_init(&h.scene, h.allocator)
	if gt.init(&f.fixture) != .Ok {
		testing.fail_now(t, "no Metal renderer")
	}
	id, valid := ui.window_allocate_id(&h.scene)
	if !valid || metalview.init(&h.view, &h.eng, &h.scene, id, gt.renderer(&f.fixture), metalview.style_default(), "", {}, h.allocator) != .None {
		testing.fail_now(t, "cannot initialize the native editing view")
	}
	h.up = Ups{.View}
	if !hop_init(h) {
		testing.fail_now(t, "hop_init failed")
	}
	msync.init(&h.sync, &h.eng, &h.sess, h, host_sync_notify, h.allocator)
	if msync.start(&h.sync, ime.Hooks{command = host_command_hook}) != .None {
		testing.fail_now(t, "msync.start failed")
	}
	if ime.attach(f.view, &h.sess) != .None {
		testing.fail_now(t, "ime.attach failed")
	}
	h.up += Ups{.Session, .Sync, .Attached}
	h.active = true
	h.view.adapter.focused = true
	h.metrics = window.Metrics{width = 360, height = 200, scale = 1, pixel_w = 360, pixel_h = 200, revision = 1}
	h.have_metrics = true
	return
}

@(private = "file")
fixture_destroy :: proc(f: ^Fixture) {
	h := f.h
	ime.detach(f.view)
	ime.session_destroy(&h.sess)
	msync.destroy(&h.sync)
	hop_destroy(h) // the controller goes before the view, scene, renderer and engine
	metalview.destroy(&h.view)
	ui.window_close(&h.scene)
	editor.engine_destroy(&h.eng)
	assert(gt.destroy(&f.fixture) == .Ok)
	(^NS.Object)(f.view)->release()
	free(h)
	free(f)
}

@(private = "file")
h_class: NS.Class

// The production-installed test view class, registered once per process (the saved IMP table
// is process global) and shared by every native Hop test.
@(private = "file")
hop_test_class :: proc(t: ^testing.T) -> NS.Class {
	if h_class != nil {
		return h_class
	}
	cls := ObjC.objc_allocateClassPair(intrinsics.objc_find_class("NSView"), "EmakiHopNativeTestView", 0)
	if cls == nil {
		testing.fail_now(t, "cannot allocate the test class")
	}
	if !install_class(cls) {
		ObjC.objc_disposeClassPair(cls)
		testing.fail_now(t, "install_class failed")
	}
	if !bool(ObjC.class_addMethod(cls, intrinsics.objc_find_selector("interpretKeyEvents:"), auto_cast h_interpret, "v@:@")) {
		testing.fail_now(t, "cannot override interpretKeyEvents:")
	}
	ObjC.objc_registerClassPair(cls)
	testing.expect(t, saved.ready && saved.key_down != nil, "the production installer published the saved table")
	h_class = cls
	return cls
}

@(test)
test_native_hop_routing_in_both_editor_modes :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()

	cls := hop_test_class(t)

	for vim_on in ([]bool{false, true}) {
		f := fixture_make(t, cls, vim_on)
		defer fixture_destroy(f)
		hop_mode_script(t, f, vim_on)
	}
}

@(private = "file")
hop_mode_script :: proc(t: ^testing.T, f: ^Fixture, vim_on: bool) {
	h, view := f.h, f.view
	h_probe = {}
	text0 := editor.engine_text(&h.eng)
	rev0 := editor.engine_revision(&h.eng)
	unchanged :: proc(t: ^testing.T, h: ^Host, text: string, rev: u64, what: string) {
		testing.expectf(t, editor.engine_text(&h.eng) == text && editor.engine_revision(&h.eng) == rev, "%s: no edit", what)
		testing.expectf(t, len(editor.engine_history(&h.eng).done) == 0, "%s: no history entry", what)
	}

	// ---- Command-J: Word, consumed, never Gekko, never an edit ------------------------------
	h_key(view, "j", 38, H_CMD)
	testing.expectf(t, h_phase(h) == .Choosing, "vim=%v: Command-J starts Word", vim_on)
	testing.expect_value(t, h_probe.interprets, 0)
	unchanged(t, h, text0, rev0, "start")
	testing.expect_value(t, h.hop_seg_len, 0)

	// A held start (auto-repeat) neither restarts nor leaks.
	starts := h.hop_stats.starts
	h_key(view, "j", 38, H_CMD, true)
	testing.expect_value(t, h.hop_stats.starts, starts)
	testing.expect_value(t, h_phase(h), hop.Phase.Choosing)
	testing.expect_value(t, h.hop_stats.repeats, 1)

	// Escape cancels only Hop and is not interpreted.
	sel0 := editor.engine_selection(&h.eng)
	h_key(view, "\x1b", 53, 0)
	testing.expect_value(t, h_phase(h), hop.Phase.Idle)
	testing.expect_value(t, h_probe.interprets, 0)
	testing.expect_value(t, editor.engine_selection(&h.eng), sel0)
	// The repeat of the consumed Escape is swallowed; a fresh Escape is the editor's again.
	h_key(view, "\x1b", 53, 0, true)
	testing.expect_value(t, h.hop_stats.repeats, 2)
	testing.expect_value(t, h_probe.interprets, 0)

	// ---- Line, Char, Char row-only -----------------------------------------------------------
	h_key(view, "j", 38, H_CMD | H_SHIFT)
	testing.expect_value(t, h_phase(h), hop.Phase.Choosing)
	h_key(view, "\x1b", 53, 0)
	h_key(view, "j", 38, H_CMD | H_CTRL)
	testing.expect_value(t, h_phase(h), hop.Phase.Await_Query)
	testing.expect_value(t, string(h.hop_seg[:h.hop_seg_len]), hr.PROMPT_CHAR)
	h_key(view, "e", 14, 0) // one scalar feeds once: never an insertion
	testing.expect_value(t, h_phase(h), hop.Phase.Choosing)
	testing.expect_value(t, h.hop_seg_len, 0)
	testing.expect_value(t, h_probe.interprets, 0)
	unchanged(t, h, text0, rev0, "char query")
	h_key(view, "\x1b", 53, 0)

	// Row-only: the cursor row "one two three" has no x, so the query cancels cleanly.
	h_key(view, "j", 38, H_CMD | H_CTRL | H_SHIFT)
	testing.expect_value(t, h_phase(h), hop.Phase.Await_Query)
	testing.expect_value(t, string(h.hop_seg[:h.hop_seg_len]), hr.PROMPT_ROW)
	sel0 = editor.engine_selection(&h.eng)
	h_key(view, "x", 7, 0)
	testing.expect_value(t, h_phase(h), hop.Phase.Idle)
	testing.expect_value(t, h.hop_seg_len, 0)
	testing.expect_value(t, editor.engine_selection(&h.eng), sel0)
	// Multi-scalar and dead-key input cancels and is consumed.
	h_key(view, "j", 38, H_CMD | H_CTRL)
	h_key(view, "ab", 0, 0)
	testing.expect_value(t, h_phase(h), hop.Phase.Idle)
	h_key(view, "j", 38, H_CMD | H_CTRL)
	h_key(view, "", 0, 0)
	testing.expect_value(t, h_phase(h), hop.Phase.Idle)
	testing.expect_value(t, h_probe.interprets, 0)
	unchanged(t, h, text0, rev0, "invalid input")

	// ---- both equivalents and direct keyDown work; Caps Lock is ignored -----------------------
	testing.expect(t, h_equivalent(view, "j", 38, H_CMD | H_CAPS), "the equivalent consumed the chord")
	testing.expect_value(t, h_phase(h), hop.Phase.Choosing)
	h_key(view, "\x1b", 53, 0)
	// Option makes it no chord at all: nothing starts.
	h_key(view, "j", 38, H_CMD | H_OPT)
	testing.expect_value(t, h_phase(h), hop.Phase.Idle)
	h_probe.interprets = 0 // the ordinary path (Gekko with Vim off) may have interpreted it
	// A non-Command equivalent probe never feeds a key.
	h_key(view, "j", 38, H_CMD)
	testing.expect(t, !h_equivalent(view, "e", 14, 0), "a plain equivalent is not Hop's")
	testing.expect_value(t, h_phase(h), hop.Phase.Choosing)

	// ---- another Command cancels Hop first, then runs once through the common boundary --------
	h.status_len = 0
	h_key(view, "s", 1, H_CMD)
	testing.expect_value(t, h_phase(h), hop.Phase.Idle)
	testing.expect_value(t, string(h.status[:h.status_len]), "save disabled in smoke")
	testing.expect_value(t, h.io_calls, 0)
	// An unknown Command key cancels and is swallowed: never a label or inserted text.
	h_key(view, "j", 38, H_CMD)
	h_key(view, "y", 16, H_CMD)
	testing.expect_value(t, h_phase(h), hop.Phase.Idle)
	unchanged(t, h, text0, rev0, "unknown command")

	// ---- unsolicited native text during Hop: cancelled, consumed, nothing applied ------------
	h_key(view, "j", 38, H_CMD)
	blocked := h.hop_stats.blocked
	s := ns_string("Q")
	intrinsics.objc_send(nil, (^NS.Object)(view), "insertText:replacementRange:", s, H_NF)
	ns_release(s)
	testing.expect_value(t, h_phase(h), hop.Phase.Idle)
	testing.expect_value(t, h.hop_stats.blocked, blocked + 1)
	unchanged(t, h, text0, rev0, "unsolicited insert")
	h_key(view, "j", 38, H_CMD)
	intrinsics.objc_send(nil, (^NS.Object)(view), "cancelOperation:", rawptr(nil))
	testing.expect_value(t, h_phase(h), hop.Phase.Idle)

	// ---- scroll, pointer and resize boundaries cancel before the original action ------------
	h_key(view, "j", 38, H_CMD)
	host_resize(nil, h, h.metrics)
	testing.expect_value(t, h_phase(h), hop.Phase.Idle)
	h_key(view, "j", 38, H_CMD)
	h.smoke.injecting = true // a host-issued scroll: no Gekko window is needed to filter it
	host_scroll(nil, h, window.Scroll{x = 100, y = 100, dx = 0, dy = -1, precise = true})
	h.smoke.injecting = false
	testing.expect_value(t, h_phase(h), hop.Phase.Idle)
	h_key(view, "j", 38, H_CMD)
	h.mode = .Edit // pointer filtering of synthetic events applies only to smoke runs
	host_pointer(nil, h, window.Pointer{kind = .Down, x = 100, y = 100})
	testing.expect_value(t, h_phase(h), hop.Phase.Idle)
	host_pointer(nil, h, window.Pointer{kind = .Up, x = 100, y = 100})
	h.mode = .Smoke
	h_key(view, "j", 38, H_CMD)
	host_focus(nil, h, false)
	testing.expect_value(t, h_phase(h), hop.Phase.Idle)
	h.active = true
	h.view.adapter.focused = true

	// ---- availability: unfocused, failed and nil deliveries run no Hop ------------------------
	h.view.adapter.focused = false
	h_key(view, "j", 38, H_CMD)
	testing.expect_value(t, h_phase(h), hop.Phase.Idle)
	h.view.adapter.focused = true
	h.failed = true
	h_key(view, "j", 38, H_CMD)
	testing.expect_value(t, h_phase(h), hop.Phase.Idle)
	h.failed = false
	if vim_on { // Vim off hands a nil event to the saved Gekko implementation unchanged
		intrinsics.objc_send(nil, (^NS.Object)(view), "keyDown:", rawptr(nil))
		testing.expect_value(t, h_phase(h), hop.Phase.Idle)
	}
	h.in_key = true // a nested delivery is inert
	h_key(view, "j", 38, H_CMD)
	h.in_key = false
	testing.expect_value(t, h_phase(h), hop.Phase.Idle)
	h_probe.interprets = 0 // ordinary deliveries above are the editor's own business

	// ---- a complete label jumps once and only the selection changes ---------------------------
	h_key(view, "j", 38, H_CMD)
	testing.expect_value(t, h_phase(h), hop.Phase.Choosing)
	want := h.hop.s.targets[0].byte
	depth := h.hop.s.depth
	keys := hop.DEFAULT_KEYS
	jumps := h.hop_stats.jumps
	for _ in 0 ..< depth {
		h_key(view, keys[:1], 0, 0)
	}
	testing.expect_value(t, h_phase(h), hop.Phase.Idle)
	sel := editor.engine_selection(&h.eng)
	testing.expect(t, sel.anchor == want && sel.head == want, "collapsed at the first target")
	testing.expect_value(t, h.hop_stats.jumps, jumps + 1 if want != 0 else jumps)
	testing.expect_value(t, h_probe.interprets, 0)
	unchanged(t, h, text0, rev0, "jump")
	testing.expect(t, !h.sync.dead, "the text client followed the jump")

	if !vim_on {
		// ---- a live composition refuses a start and keeps its lifecycle ------------------------
		ms := ns_string("にほん")
		intrinsics.objc_send(nil, (^NS.Object)(view), "setMarkedText:selectedRange:replacementRange:", ms, NS._NSRange{3, 0}, H_NF)
		ns_release(ms)
		testing.expect(t, msync.composing(&h.sync), "a mark is live")
		h_key(view, "j", 38, H_CMD)
		testing.expect_value(t, h_phase(h), hop.Phase.Idle)
		testing.expect(t, msync.composing(&h.sync), "the mark survived the refused start")
		intrinsics.objc_send(nil, (^NS.Object)(view), "unmarkText")
		testing.expect(t, !msync.composing(&h.sync), "unmark finished the composition")
		h_key(view, "j", 38, H_CMD)
		testing.expect_value(t, h_phase(h), hop.Phase.Choosing)
		h_key(view, "\x1b", 53, 0)
		// Idle Escape belongs to the editor again.
		before := h_probe.interprets
		h_key(view, "\x1b", 53, 0)
		testing.expect_value(t, h_probe.interprets, before + 1)
	} else {
		// ---- Vim: stable modes start, anchors and pending states refuse -------------------------
		h_key(view, "i", 34, 0)
		testing.expect_value(t, vim_mode(h), vim.Mode.Insert)
		h_key(view, "j", 38, H_CMD)
		testing.expect_value(t, h_phase(h), hop.Phase.Choosing)
		h_key(view, "\x1b", 53, 0) // Hop's Escape leaves Insert intact
		testing.expect_value(t, vim_mode(h), vim.Mode.Insert)
		testing.expect_value(t, h_phase(h), hop.Phase.Idle)
		h_key(view, "\x1b", 53, 0) // the next idle Escape follows Vim
		testing.expect_value(t, vim_mode(h), vim.Mode.Normal)
		h_key(view, "v", 9, 0)
		testing.expect_value(t, vim_mode(h), vim.Mode.Visual)
		anchor := editor.engine_selection(&h.eng)
		h_key(view, "j", 38, H_CMD)
		testing.expect_value(t, h_phase(h), hop.Phase.Idle)
		testing.expect_value(t, vim_mode(h), vim.Mode.Visual)
		testing.expect_value(t, editor.engine_selection(&h.eng), anchor)
		h_key(view, "\x1b", 53, 0)
		h_key(view, "d", 2, 0) // operator pending
		h_key(view, "j", 38, H_CMD)
		testing.expect_value(t, h_phase(h), hop.Phase.Idle)
		testing.expect_value(t, vim_mode(h), vim.Mode.Operator_Pending)
		h_key(view, "\x1b", 53, 0)
		unchanged(t, h, text0, rev0, "vim refusals")
	}
	testing.expect_value(t, h.io_calls, 0)
	testing.expect_value(t, h.hop.outstanding, 0)
}

@(private = "file")
vim_mode :: proc(h: ^Host) -> vim.Mode {
	snap, _ := editor.engine_vim_snapshot(&h.eng)
	return snap.mode
}

// ---- round 2 -------------------------------------------------------------------------------

// Fails exactly the next allocation when armed and forwards everything else (frees included)
// to the allocator it wraps, so tracking allocators keep seeing every block.
@(private = "file")
Fail_Once :: struct {
	armed:  bool,
	failed: int,
	inner:  runtime.Allocator,
}

@(private = "file")
fail_once_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, align: int,
	old: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	runtime.Allocator_Error,
) {
	f := (^Fail_Once)(data)
	if f.armed {
		#partial switch mode {
		case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
			f.armed = false
			f.failed += 1
			return nil, .Out_Of_Memory
		}
	}
	return f.inner.procedure(f.inner.data, mode, size, align, old, old_size, loc)
}

@(private = "file")
Responder :: proc "c" (self: rawptr, _: NS.SEL, _: rawptr)

@(private = "file")
no_block :: proc(slot: ^Frame_Slot) -> ^NS.Block {
	return nil
}

@(private = "file")
settle :: proc(h: ^Host, want_pending: int) {
	start := now_ns()
	for h.pending_frames > want_pending && now_ns() - start < 2_000_000_000 {
		drain_slots(h)
		sleep_short()
	}
}

// A checked conversion failure on a potential shortcut fails closed: the delivery is consumed
// (never interpreted, never a label or text) and an active session is cancelled.
@(test)
test_native_hop_conversion_failure_fails_closed :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	cls := hop_test_class(t)
	for vim_on in ([]bool{false, true}) {
		f := fixture_make(t, cls, vim_on)
		defer fixture_destroy(f)
		h, view := f.h, f.view
		h_probe = {}
		text0 := editor.engine_text(&h.eng)
		rev0 := editor.engine_revision(&h.eng)
		fo := Fail_Once {
			inner = h.allocator,
		}
		real := h.allocator
		h.allocator = runtime.Allocator {
			procedure = fail_once_proc,
			data      = &fo,
		}
		defer h.allocator = real

		// Idle Command key: consumed, not interpreted, nothing started.
		fo.armed = true
		h_key(view, "q", 12, H_CMD)
		testing.expect_value(t, fo.failed, 1)
		testing.expect_value(t, h.hop_stats.conv_failures, 1)
		testing.expect_value(t, h_probe.interprets, 0)
		testing.expect_value(t, h_phase(h), hop.Phase.Idle)

		// Active session through the equivalent: cancelled, and the equivalent is consumed.
		h_key(view, "j", 38, H_CMD)
		testing.expect_value(t, h_phase(h), hop.Phase.Choosing)
		fo.armed = true
		testing.expect(t, h_equivalent(view, "y", 16, H_CMD), "a failed shortcut conversion is consumed")
		testing.expect_value(t, h.hop_stats.conv_failures, 2)
		testing.expect_value(t, h_phase(h), hop.Phase.Idle)

		// Active session through direct keyDown.
		h_key(view, "j", 38, H_CMD)
		fo.armed = true
		h_key(view, "y", 16, H_CMD)
		testing.expect_value(t, h.hop_stats.conv_failures, 3)
		testing.expect_value(t, h_phase(h), hop.Phase.Idle)
		testing.expect_value(t, h_probe.interprets, 0)
		testing.expect_value(t, fo.failed, 3)
		testing.expect(t, editor.engine_text(&h.eng) == text0 && editor.engine_revision(&h.eng) == rev0, "no edit")

		// A failure without Command is not a shortcut: an active session still feeds the typed
		// scalar, and the next idle press belongs to the editor again.
		h_key(view, "j", 38, H_CMD)
		fo.armed = true
		h_key(view, "e", 14, 0)
		testing.expect_value(t, h.hop_stats.conv_failures, 3)
		testing.expect_value(t, h_probe.interprets, 0)
		h.allocator = real
		h_key(view, "\x1b", 53, 0)
		testing.expect_value(t, h.io_calls, 0)
	}
}

// A nested, busy or unfocused delivery mutates nothing of Hop's, the consumed-key guard
// included: the auto-repeat of the consumed Escape is still swallowed afterwards.
@(test)
test_native_hop_unavailable_delivery_keeps_the_consumed_key_guard :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	cls := hop_test_class(t)
	for vim_on in ([]bool{false, true}) {
		f := fixture_make(t, cls, vim_on)
		defer fixture_destroy(f)
		h, view := f.h, f.view
		h_probe = {}
		h_key(view, "j", 38, H_CMD)
		h_key(view, "\x1b", 53, 0)
		consumed := hr.Own {
			code  = 53,
			valid = true,
		}
		testing.expect_value(t, h.hop_own, consumed)

		h.in_key = true // nested
		_ = h_equivalent(view, "x", 7, 0)
		h.in_key = false
		testing.expect_value(t, h.hop_own, consumed)
		h.in_command = true // busy
		_ = h_equivalent(view, "x", 7, 0)
		h.in_command = false
		testing.expect_value(t, h.hop_own, consumed)
		h.view.adapter.focused = false // unfocused
		_ = h_equivalent(view, "x", 7, 0)
		h.view.adapter.focused = true
		testing.expect_value(t, h.hop_own, consumed)
		// A non-Command equivalent probe that passes leaves the guard for the keyDown: that follows.
		_ = h_equivalent(view, "x", 7, 0)
		testing.expect_value(t, h.hop_own, consumed)

		repeats := h.hop_stats.repeats
		before := h_probe.interprets
		h_key(view, "\x1b", 53, 0, true)
		testing.expect_value(t, h.hop_stats.repeats, repeats + 1)
		testing.expect_value(t, h_probe.interprets, before)

		// A fresh ordinary press releases the guard.
		h_key(view, "x", 7, 0)
		testing.expect(t, !h.hop_own.valid, "a fresh ordinary key released the consumed key")
	}
}

// Held completions, abandonment, failure, block-creation failure and timeout pinning, all
// through the production slot ledger on a real Metal queue.
@(test)
test_native_hop_frame_ledger_pressure_abandon_failure_and_pinning :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	cls := hop_test_class(t)
	f := fixture_make(t, cls, false)
	defer fixture_destroy(f)
	h := f.h
	m := h.metrics

	frames: [4]rf.Frame
	for i in 0 ..< len(frames) {
		if !testing.expect_value(t, rf.begin(&frames[i], &f.fixture, {1, 1}), gt.Status.Ok) {
			for j in 0 ..< i {rf.release(&frames[j])}
			return
		}
	}
	defer {
		for &frame in frames {rf.release(&frame)}
	}

	// Two frames in flight; neither is committed, so their completions are held.
	slots: [2]^Frame_Slot
	for i in 0 ..< len(slots) {
		slots[i] = free_slot(h)
		if !testing.expect(t, slots[i] != nil, "a free slot") {
			return
		}
		testing.expect(t, register_frame(h, slots[i], {}, u32(i + 1), m, frames[i].cmd), "registered")
	}
	testing.expect(t, slots[0] != slots[1], "each frame has its own slot")
	testing.expect_value(t, h.pending_frames, 2)
	testing.expect_value(t, h.frames_encoded, 2)
	testing.expect_value(t, h.last_seq, u32(2))
	testing.expect_value(t, slots[1].meta.seq, u32(2))
	drain_slots(h)
	testing.expect_value(t, h.pending_frames, 2) // held: nothing is manufactured

	// Frame 1 completes first and only it is released.
	testing.expect_value(t, rf.finish(&frames[0]), gt.Status.Ok)
	settle(h, 1)
	testing.expect_value(t, h.pending_frames, 1)
	testing.expect_value(t, h.frames_ok, 1)
	testing.expect_value(t, h.frame_errors, 0)
	testing.expect_value(t, intrinsics.atomic_load_explicit(&slots[0].state, .Acquire), SLOT_FREE)
	testing.expect_value(t, intrinsics.atomic_load_explicit(&slots[1].state, .Acquire), SLOT_ENCODED)

	// A draw whose submission number was never reached abandons frame 2 as failed, keeps the
	// damage and releases its slot; it is not counted as a GPU error.
	h.deferred_damage = false
	drain_slots(h, 2)
	testing.expect_value(t, h.pending_frames, 0)
	testing.expect(t, h.deferred_damage, "an abandoned frame retains damage")
	testing.expect_value(t, h.frame_errors, 0)
	testing.expect_value(t, intrinsics.atomic_load_explicit(&slots[1].state, .Acquire), SLOT_FREE)
	h.deferred_damage = false

	// A GPU failure is counted and fails the host.
	fs := free_slot(h)
	testing.expect(t, register_frame(h, fs, {}, 3, m, frames[2].cmd), "registered")
	intrinsics.atomic_store_explicit(&fs.state, SLOT_ERR, .Release)
	drain_slots(h)
	testing.expect_value(t, h.frame_errors, 1)
	testing.expect(t, h.failed, "a GPU failure fails the host")
	testing.expect_value(t, h.pending_frames, 0)
	h.failed = false

	// Block creation fails: nothing is published and nothing leaks into the ledger.
	block_factory = no_block
	pend, enc, seq := h.pending_frames, h.frames_encoded, h.last_seq
	bs := free_slot(h)
	reg := register_frame(h, bs, {}, 9, m, nil)
	block_factory = real_block
	testing.expect(t, !reg, "block creation failure rejects the frame")
	testing.expect_value(t, h.pending_frames, pend)
	testing.expect_value(t, h.frames_encoded, enc)
	testing.expect_value(t, h.last_seq, seq)
	testing.expect(t, bs.meta == Frame_Meta{}, "no slot metadata published")
	testing.expect(t, bs.block == nil, "no block retained")
	testing.expect_value(t, intrinsics.atomic_load_explicit(&bs.state, .Acquire), SLOT_FREE)
	testing.expect(t, h.failed, "the failure is reported")
	h.failed = false

	// A completion that never arrives pins the host: nothing referenced by the outstanding
	// work is destroyed and no completion is manufactured.
	ts := free_slot(h)
	tcmd := frames[3].cmd
	testing.expect(t, register_frame(h, ts, {}, 11, m, tcmd), "registered")
	drain_for_close(h)
	testing.expect(t, h.leaked, "the timeout pins the host")
	testing.expect(t, h.failed, "the timeout is reported")
	testing.expect_value(t, h.pending_frames, 1)
	testing.expect_value(t, intrinsics.atomic_load_explicit(&ts.state, .Acquire), SLOT_ENCODED)
	testing.expect(t, ts.block != nil, "the callback storage is kept")
	release_render(h)
	testing.expect(t, .View in h.up, "the view is not destroyed")
	testing.expect(t, h.hop.ready, "the controller is not destroyed")
	testing.expect(t, .Hop not_in h.up, "the controller is neither used nor released again")

	// Test cleanup only: complete the frame for real, then restore ownership for the fixture.
	h.up += Ups{.Hop}
	h.leaked = false
	h.failed = false
	testing.expect_value(t, rf.finish(&frames[3]), gt.Status.Ok)
	settle(h, 0)
	testing.expect_value(t, h.pending_frames, 0)
}

// Selection projection, idle insertion after Hop, commands and responder actions cancelling
// Hop first, and held-save suppression, in both editor modes.
@(test)
test_native_hop_cancels_before_commands_and_projects_selection :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	cls := hop_test_class(t)
	native_range :: proc(view: rawptr) -> NS._NSRange {
		return intrinsics.objc_send(NS._NSRange, (^NS.Object)(view), "selectedRange")
	}
	for vim_on in ([]bool{false, true}) {
		f := fixture_make(t, cls, vim_on)
		defer fixture_destroy(f)
		h, view := f.h, f.view
		h_probe = {}
		text0 := editor.engine_text(&h.eng)
		rev0 := editor.engine_revision(&h.eng)

		if !vim_on {
			// The engine keeps both endpoints on cancel. AppKit sees the
			// head line only: anchor 14 is across the newline, 13 is not.
			for anchor in ([]uint{14, 13}) {
				reverse := document.Selection{anchor = anchor, head = 4}
				length := 0 if anchor == 14 else 9
				editor.engine_set_selection(&h.eng, reverse)
				testing.expect(t, after_engine_change(h, true), "resync")
				before := native_range(view)
				testing.expect(t, before.location == 4 && int(before.length) == length, "reverse range projection")
				h_key(view, "j", 38, H_CMD)
				testing.expect_value(t, h_phase(h), hop.Phase.Choosing)
				h_key(view, "\x1b", 53, 0)
				testing.expect_value(t, editor.engine_selection(&h.eng), reverse)
				after := native_range(view)
				testing.expect_value(t, after.location, before.location)
				testing.expect_value(t, after.length, before.length)
			}
			h_key(view, "j", 38, H_CMD)
			want := h.hop.s.targets[0].byte
			keys := hop.DEFAULT_KEYS
			for _ in 0 ..< h.hop.s.depth {
				h_key(view, keys[:1], 0, 0)
			}
			testing.expect_value(t, h_phase(h), hop.Phase.Idle)
			testing.expect_value(t, editor.engine_selection(&h.eng), document.Selection{anchor = want, head = want})
			r := native_range(view)
			testing.expect(t, uint(r.location) == want && r.length == 0, "the jump collapses the native range once")

			// After Hop ended, typing inserts exactly once.
			s := ns_string("Q")
			intrinsics.objc_send(nil, (^NS.Object)(view), "insertText:replacementRange:", s, H_NF)
			ns_release(s)
			testing.expect_value(t, len(editor.engine_text(&h.eng)), len(text0) + 1)
			editor.engine_set_selection(&h.eng, document.selection_cursor(0))
			testing.expect(t, after_engine_change(h, true), "resync")
		}

		// Another Command ends Hop first; nothing is interpreted and no IO happens.
		for k in ([]struct {
				c: string,
				code: u16,
			}{{"a", 0}, {"z", 6}, {"c", 8}, {"x", 7}, {"v", 9}}) {
			h_key(view, "j", 38, H_CMD)
			testing.expect_value(t, h_phase(h), hop.Phase.Choosing)
			h_key(view, k.c, k.code, H_CMD)
			testing.expectf(t, h_phase(h) == .Idle, "vim=%v command %s cancelled Hop", vim_on, k.c)
			testing.expect_value(t, h_probe.interprets, 0)
			testing.expect_value(t, h.io_calls, 0)
			editor.engine_set_selection(&h.eng, document.selection_cursor(0))
			testing.expect(t, after_engine_change(h, true), "resync")
		}
		// Shift extension of a Command arrow cancels first as well.
		h_key(view, "j", 38, H_CMD)
		h_key(view, "", 124, H_CMD | H_SHIFT)
		testing.expect_value(t, h_phase(h), hop.Phase.Idle)

		// Responder actions end Hop at the common command boundary, once.
		// The production responder entry points registered for copy:, cut:, paste:, selectAll:,
		// undo:, redo: and save:.
		actions := [?]Responder{act_copy, act_cut, act_paste, act_select_all, act_undo, act_redo, act_save}
		for act, i in actions {
			h_key(view, "j", 38, H_CMD)
			testing.expect_value(t, h_phase(h), hop.Phase.Choosing)
			act(view, nil, nil)
			testing.expectf(t, h_phase(h) == .Idle, "vim=%v responder action %d cancelled Hop", vim_on, i)
			testing.expect_value(t, h.io_calls, 0)
		}

		// A held Command-S never saves twice: the equivalent of the held key only cancels.
		h_key(view, "j", 38, H_CMD)
		h.status_len = 0
		testing.expect(t, h_equivalent(view, "s", 1, H_CMD), "S is mapped")
		testing.expect(t, h.status_len > 0, "the first press ran the mapped command once")
		h_key(view, "j", 38, H_CMD)
		h.status_len = 0
		_ = h_equivalent(view, "s", 1, H_CMD, true)
		testing.expect_value(t, h_phase(h), hop.Phase.Idle)
		testing.expect_value(t, h.status_len, 0)
		testing.expect_value(t, h.io_calls, 0)
		_ = rev0
	}
}

// Unsolicited marks, unmarks and selectors, invalid input while Choosing, permission lost
// mid-session (key and draw), and a true recursive keyDown: from interpretKeyEvents:.
@(test)
test_native_hop_ime_invalid_input_permission_and_recursion :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	cls := hop_test_class(t)
	for vim_on in ([]bool{false, true}) {
		f := fixture_make(t, cls, vim_on)
		defer fixture_destroy(f)
		h, view := f.h, f.view
		h_probe = {}
		text0 := editor.engine_text(&h.eng)
		rev0 := editor.engine_revision(&h.eng)
		sel0 := editor.engine_selection(&h.eng)

		// Unsolicited marked text, unmark and selector while Hop is active: cancel, consume,
		// apply nothing.
		h_key(view, "j", 38, H_CMD)
		blocked := h.hop_stats.blocked
		ms := ns_string("あ")
		intrinsics.objc_send(nil, (^NS.Object)(view), "setMarkedText:selectedRange:replacementRange:", ms, NS._NSRange{1, 0}, H_NF)
		ns_release(ms)
		testing.expect_value(t, h_phase(h), hop.Phase.Idle)
		testing.expect(t, !msync.composing(&h.sync), "no mark was applied")
		h_key(view, "j", 38, H_CMD)
		intrinsics.objc_send(nil, (^NS.Object)(view), "unmarkText")
		testing.expect_value(t, h_phase(h), hop.Phase.Idle)
		h_key(view, "j", 38, H_CMD)
		intrinsics.objc_send(nil, (^NS.Object)(view), "doCommandBySelector:", intrinsics.objc_find_selector("moveRight:"))
		testing.expect_value(t, h_phase(h), hop.Phase.Idle)
		testing.expect(t, h.hop_stats.blocked >= blocked + 3, "all three callbacks were refused")
		testing.expect(t, editor.engine_text(&h.eng) == text0 && editor.engine_revision(&h.eng) == rev0, "no edit")
		testing.expect_value(t, editor.engine_selection(&h.eng), sel0)

		// Invalid input while Choosing (not only while awaiting a character) cancels.
		for bad in ([]string{"ab", "", "\x01"}) {
			h_key(view, "j", 38, H_CMD)
			testing.expect_value(t, h_phase(h), hop.Phase.Choosing)
			h_key(view, bad, 0, 0)
			testing.expectf(t, h_phase(h) == .Idle, "%q cancelled Choosing", bad)
		}
		testing.expect_value(t, h_probe.interprets, 0)
		testing.expect(t, editor.engine_text(&h.eng) == text0, "no insertion")

		// Permission lost mid-session: a key cancels instead of feeding, and the draw-time
		// recheck removes the labels before they could be painted.
		h_key(view, "j", 38, H_CMD)
		h.has_pending = true
		feeds := h.hop_stats.feeds
		keys := hop.DEFAULT_KEYS
		h_key(view, keys[:1], 0, 0)
		testing.expect_value(t, h_phase(h), hop.Phase.Idle)
		testing.expect_value(t, h.hop_stats.feeds, feeds)
		h.has_pending = false
		h_key(view, "j", 38, H_CMD)
		testing.expect_value(t, h_phase(h), hop.Phase.Choosing)
		h.has_pending = true
		cancels := h.hop_stats.cancels
		hop_present_in_draw(h)
		testing.expect_value(t, h_phase(h), hop.Phase.Idle)
		testing.expect_value(t, h.hop_stats.cancels, cancels + 1)
		h.has_pending = false

		// A true recursive keyDown: from interpretKeyEvents: is inert (Vim off reaches Gekko).
		if !vim_on {
			cs := ns_string("j")
			defer ns_release(cs)
			chord := AK.Event.keyEventWithType(.KeyDown, NS.Point{0, 0}, transmute(AK.EventModifierFlags)NS.UInteger(H_CMD), 0, 0, nil, cs, cs, false, 38)
			h_probe = {}
			h_probe.recurse = rawptr(chord)
			h_key(view, "a", 0, 0)
			testing.expect(t, h_probe.recursed, "the input method re-entered keyDown:")
			testing.expect_value(t, h_phase(h), hop.Phase.Idle)
			h_probe = {}
		}
	}
}

// Two hosts never share Hop state: cancelling one leaves the other's session alone.
@(test)
test_native_hop_two_hosts_are_isolated :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	cls := hop_test_class(t)
	a := fixture_make(t, cls, false)
	defer fixture_destroy(a)
	b := fixture_make(t, cls, false)
	defer fixture_destroy(b)
	h_key(a.view, "j", 38, H_CMD)
	h_key(b.view, "j", 38, H_CMD)
	testing.expect_value(t, h_phase(a.h), hop.Phase.Choosing)
	testing.expect_value(t, h_phase(b.h), hop.Phase.Choosing)
	h_key(a.view, "\x1b", 53, 0)
	testing.expect_value(t, h_phase(a.h), hop.Phase.Idle)
	testing.expect_value(t, h_phase(b.h), hop.Phase.Choosing)
	testing.expect_value(t, b.h.hop_own, hr.Own{code = 38, valid = true}) // only its own start is recorded
	h_key(b.view, "\x1b", 53, 0)
	testing.expect_value(t, h_phase(b.h), hop.Phase.Idle)
}

// Vim status-bar host exclusions on the windowless native fixture (Vim on):
// pointer/scroll deliveries inside the bar never reach the editor, a drag
// that enters the bar loses capture instead of extending the selection,
// tracked-geometry mismatches force re-preparation, and a suspended
// (zero-size) geometry blocks Vim key dispatch before the engine.
@(test)
test_native_vim_status_host_exclusions :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	cls := hop_test_class(t)
	f := fixture_make(t, cls, true, FIXTURE_HOP_NATIVE + FIXTURE_HOP_NATIVE + FIXTURE_HOP_NATIVE + FIXTURE_HOP_NATIVE)
	defer fixture_destroy(f)
	h := f.h

	// Geometry prepares and is tracked with the Vim bar present.
	testing.expect_value(t, refresh_geometry(h), metalview.Error.None)
	testing.expect(t, h.geometry_valid && h.geometry_present, "tracked Vim geometry")
	_, layout, lerr := host_params(h, h.metrics)
	testing.expect_value(t, lerr, metalview.Error.None)
	testing.expect(t, layout.present && layout.editor.height > 0 && layout.editor.height < layout.logical.y, "split with a bar")
	bar_y := layout.editor.height + 5
	testing.expect(t, status_bar_hit(layout, 10, bar_y), "probe point is in the bar")

	sel0 := editor.engine_selection(&h.eng)
	rev0 := editor.engine_revision(&h.eng)

	// Pointer deliveries in the bar are inert (Edit mode: synthetic events pass the smoke filter).
	h.mode = .Edit
	host_pointer(nil, h, window.Pointer{kind = .Down, x = 10, y = bar_y})
	testing.expect(t, !h.view.adapter.dragging, "bar press did not capture")
	host_pointer(nil, h, window.Pointer{kind = .Drag, x = 10, y = bar_y})
	host_pointer(nil, h, window.Pointer{kind = .Up, x = 10, y = bar_y})
	h.mode = .Smoke
	testing.expect_value(t, editor.engine_selection(&h.eng), sel0)
	testing.expect_value(t, editor.engine_revision(&h.eng), rev0)

	// Scroll in the bar does not move the editor.
	scroll0 := editor.engine_scroll_top(&h.eng)
	h.smoke.injecting = true
	wheel := window.Scroll{x = f64(h.view.content.left) + 50, y = bar_y, dy = -60, precise = true}
	host_scroll(nil, h, wheel)
	testing.expect_value(t, editor.engine_scroll_top(&h.eng), scroll0)
	wheel.y = f64(h.view.content.top) + 20
	host_scroll(nil, h, wheel)
	testing.expect(t, editor.engine_scroll_top(&h.eng) > scroll0, "same delta scrolls inside the editor")
	wheel.dy = 60
	host_scroll(nil, h, wheel)
	h.smoke.injecting = false
	testing.expect_value(t, editor.engine_scroll_top(&h.eng), scroll0)
	testing.expect_value(t, refresh_geometry(h), metalview.Error.None)

	// An editor Down at a measured offset selects there (the smoke Select pattern).
	x1, top, hh, ok1 := point_of_offset(h, 1)
	testing.expect(t, ok1, "geometry for offset 1")
	x2, _, _, ok2 := point_of_offset(h, 2)
	testing.expect(t, ok2 && x2 != x1, "distinct point for drag re-entry")
	ey := f64(top + hh * 0.5)
	h.mode = .Edit
	host_pointer(nil, h, window.Pointer{kind = .Down, x = f64(x1) + 0.25, y = ey})
	h.mode = .Smoke
	testing.expect(t, h.view.adapter.dragging, "editor press acquired capture")
	sel1 := editor.engine_selection(&h.eng)
	testing.expect(t, sel1.anchor == 1 && sel1.head == 1, "editor Down selected offset 1")

	// Dragging into the bar cancels capture; the selection is not extended there.
	h.mode = .Edit
	host_pointer(nil, h, window.Pointer{kind = .Drag, x = f64(x1) + 0.25, y = bar_y})
	testing.expect(t, !h.view.adapter.dragging, "drag into the bar cancelled capture")
	testing.expect_value(t, editor.engine_selection(&h.eng), sel1)
	host_pointer(nil, h, window.Pointer{kind = .Drag, x = f64(x2) + 0.25, y = ey})
	testing.expect(t, !h.view.adapter.dragging, "drag re-entry did not restore capture")
	testing.expect_value(t, editor.engine_selection(&h.eng), sel1)
	host_pointer(nil, h, window.Pointer{kind = .Up, x = f64(x2) + 0.25, y = ey})
	h.mode = .Smoke
	testing.expect_value(t, editor.engine_selection(&h.eng), sel1)

	// A tracked-metrics mismatch (one backing pixel) forces re-preparation and retracks.
	h.metrics.pixel_w += 1
	testing.expect_value(t, refresh_geometry(h), metalview.Error.None)
	testing.expect_value(t, h.geometry_metrics.pixel_w, h.metrics.pixel_w)
	testing.expect(t, h.geometry_valid && h.geometry_present, "retracked after mismatch")
	h.metrics.pixel_w -= 1
	testing.expect_value(t, refresh_geometry(h), metalview.Error.None)

	// Zero-size (suspended) geometry blocks Vim dispatch before the engine.
	saved := h.metrics
	h.metrics = window.Metrics{width = 0, height = 0, scale = 1, pixel_w = 0, pixel_h = 0, revision = 99}
	h_key(f.view, "i", 34, 0)
	snap, _ := editor.engine_vim_snapshot(&h.eng)
	testing.expect_value(t, snap.mode, vim.Mode.Normal)
	h.metrics = saved
	testing.expect_value(t, refresh_geometry(h), metalview.Error.None)
	h_key(f.view, "i", 34, 0)
	snap, _ = editor.engine_vim_snapshot(&h.eng)
	testing.expect_value(t, snap.mode, vim.Mode.Insert)
	h_key(f.view, "\x1b", 53, 0)
}
