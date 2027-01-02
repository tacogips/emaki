#+build darwin
#+test
package main

// Windowless native host integration for Hop, with real components: a private NSView
// subclass prepared by the production `install_class`, a real Gekko text session and
// msync synchronizer, an editor.Engine, the scene, a Metal renderer and metalview.View, and
// the production hop Controller owned by the Host. Only `interpretKeyEvents:` is overridden,
// to count Gekko interpretations. Synthetic NSEvents are sent straight to the view; nothing
// is posted and the fixture window is never ordered. Tests that depend on smoke mode
// to suppress file or pasteboard access run only with EMAKI_SMOKE.
//
// One test procedure runs both editor modes because the view class (and the saved IMP table)
// is registered once per process. Run with -define:ODIN_TEST_THREADS=1.

import events "../../vendor/gekko/tests/command_keys/events"
import kana "../key_rules/test_event"
import "base:intrinsics"
import "base:runtime"
import "core:unicode/utf8"
import "core:testing"
import AK "vendor:darwin/AppKit"
import NS "core:sys/darwin/Foundation"
import ObjC "core:sys/darwin/ObjectiveC"
import "../document"
import "../editor"
import hop "../hop"
import "../metalview"
import "../vim"
import vs "../vim_status"
import gt "../../vendor/gekko/gputest"
import gm "../../vendor/gekko/gpu"
import rf "../../vendor/gekko/gputest/frame"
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
H_NO_LAYOUT_KEY :: u16(0xFF)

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

// Types the complete Rust code of the nearest live target, one key event per rune.
// The code is copied first because every key mutates the session.
@(private = "file")
h_type_first_code :: proc(view: rawptr, h: ^Host) {
	code := hop.session_code(&h.hop.s, 0)
	buf: [64]u8
	n := 0
	for r in code {
		enc, w := utf8.encode_rune(r)
		copy(buf[n:], enc[:w])
		n += w
	}
	for i := 0; i < n; i += 1 {
		h_key(view, string(buf[i:i + 1]), H_NO_LAYOUT_KEY, 0)
	}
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
	window:   rawptr, // never ordered; the view is its first responder
	fixture:  gt.Fixture,
}

@(private = "file")
fixture_make :: proc(t: ^testing.T, cls: NS.Class, vim_on: bool, text: string = FIXTURE_HOP_NATIVE) -> (f: ^Fixture, ok: bool) {
	made, made_err := new(Fixture)
	if !testing.expect(t, made_err == nil && made != nil, "setup: fixture allocation") {return nil, false}
	h, h_err := new(Host)
	if !testing.expect(t, h_err == nil && h != nil, "setup: host allocation") {
		free(made)
		return nil, false
	}
	f = made
	raw := intrinsics.objc_send(^AK.View, (^AK.View)(cls), "alloc")
	f.view = rawptr(intrinsics.objc_send(^AK.View, raw, "initWithFrame:", NS.Rect{{0, 0}, {360, 200}}))
	f.window = test_window(t, f.view)
	f.h = h
	h.ctx = context
	h.allocator = context.allocator
	when EMAKI_SMOKE {h.mode = .Smoke} // no file or pasteboard IO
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
	msync.init(&h.sync, &h.eng, &h.sess, h, host_sync_notify, h.allocator, true)
	if host_start_text(h) != .None {
		testing.fail_now(t, "host_start_text failed")
	}
	if ime.attach(f.view, &h.sess) != .None {
		testing.fail_now(t, "ime.attach failed")
	}
	h.up += Ups{.Session, .Sync, .Attached}
	h.active = true
	h.view.adapter.focused = true
	h.metrics = window.Metrics{width = 360, height = 200, scale = 1, pixel_w = 360, pixel_h = 200, revision = 1}
	h.have_metrics = true
	ok = true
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
	test_window_close(f.window)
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
	h_class = cls
	return cls
}

when EMAKI_SMOKE {
	@(test)
	test_native_hop_routing_in_both_editor_modes :: proc(t: ^testing.T) {
		NS.scoped_autoreleasepool()

		cls := hop_test_class(t)

		for vim_on in ([]bool{false, true}) {
			f, f_ok := fixture_make(t, cls, vim_on)
			if !f_ok {return}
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
		h_key(view, "ab", H_NO_LAYOUT_KEY, 0)
		testing.expect_value(t, h_phase(h), hop.Phase.Idle)
		h_key(view, "j", 38, H_CMD | H_CTRL)
		h_key(view, "", H_NO_LAYOUT_KEY, 0)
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

		// ---- a Word miss while Choosing is one feed that ends the session, not a host cancel -----
		h_key(view, "j", 38, H_CMD)
		testing.expect_value(t, h_phase(h), hop.Phase.Choosing)
		before_stats := h.hop_stats
		before_sel := editor.engine_selection(&h.eng)
		h_key(view, "!", 18, H_SHIFT)
		testing.expect_value(t, h_phase(h), hop.Phase.Idle)
		testing.expect_value(t, h_probe.interprets, 0)
		testing.expect_value(t, h.hop_stats.feeds, before_stats.feeds + 1)
		testing.expect_value(t, h.hop_stats.cancels, before_stats.cancels)
		testing.expect_value(t, h.hop_stats.jumps, before_stats.jumps)
		testing.expect_value(t, h.hop_stats.errors, before_stats.errors)
		testing.expect_value(t, editor.engine_selection(&h.eng), before_sel)
		unchanged(t, h, text0, rev0, "word miss")

		// ---- a complete label jumps once and only the selection changes ---------------------------
		h_key(view, "j", 38, H_CMD)
		testing.expect_value(t, h_phase(h), hop.Phase.Choosing)
		want := h.hop.s.targets[0].byte
		jumps := h.hop_stats.jumps
		// The fixture has fewer than 26 words, so the first default key is the whole label.
		testing.expect_value(t, len(hop.session_code(&h.hop.s, 0)), 1)
		testing.expect_value(t, hop.session_code(&h.hop.s, 0)[0], 'a')
		h_type_first_code(view, h)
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
no_block :: proc(slot: ^Frame_Slot) -> ^NS.Block {
	return nil
}

@(private = "file")
settle_hop_fixture :: proc(h: ^Host, want_pending: int) {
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
		f, f_ok := fixture_make(t, cls, vim_on)
		if !f_ok {return}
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

		// An idle unknown shortcut with a failed conversion is consumed.
		fo.armed = true
		h_key(view, "y", 16, H_CMD)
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
		f, f_ok := fixture_make(t, cls, vim_on)
		if !f_ok {return}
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
	f, f_ok := fixture_make(t, cls, false)
	if !f_ok {return}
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
	settle_hop_fixture(h, 1)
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
	settle_hop_fixture(h, 0)
	testing.expect_value(t, h.pending_frames, 0)
}

when EMAKI_SMOKE {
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
			f, f_ok := fixture_make(t, cls, vim_on)
			if !f_ok {return}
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
				testing.expect_value(t, len(hop.session_code(&h.hop.s, 0)), 1)
				h_type_first_code(view, h)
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
			actions := [?]cstring{"copy:", "cut:", "paste:", "selectAll:", "undo:", "redo:", "save:"}
			for name, i in actions {
				h_key(view, "j", 38, H_CMD)
				testing.expect_value(t, h_phase(h), hop.Phase.Choosing)
				intrinsics.objc_send(nil, (^NS.Object)(view), "performSelector:withObject:", ObjC.sel_registerName(name), rawptr(nil))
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
}

// Unsolicited marks, unmarks and selectors, invalid input while Choosing, permission lost
// mid-session (key and draw), and a true recursive keyDown: from interpretKeyEvents:.
@(test)
test_native_hop_ime_invalid_input_permission_and_recursion :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	cls := hop_test_class(t)
	for vim_on in ([]bool{false, true}) {
		f, f_ok := fixture_make(t, cls, vim_on)
		if !f_ok {return}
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
			h_key(view, bad, H_NO_LAYOUT_KEY, 0)
			testing.expectf(t, h_phase(h) == .Idle, "%q cancelled Choosing", bad)
		}
		testing.expect_value(t, h_probe.interprets, 0)
		testing.expect(t, editor.engine_text(&h.eng) == text0, "no insertion")

		// Permission lost mid-session: a key cancels instead of feeding, and the draw-time
		// recheck removes the labels before they could be painted.
		h_key(view, "j", 38, H_CMD)
		h.have_metrics = false // a start and a feed need metrics
		feeds := h.hop_stats.feeds
		keys := hop.DEFAULT_KEYS
		h_key(view, keys[:1], H_NO_LAYOUT_KEY, 0)
		testing.expect_value(t, h_phase(h), hop.Phase.Idle)
		testing.expect_value(t, h.hop_stats.feeds, feeds)
		h.have_metrics = true
		h_key(view, "j", 38, H_CMD)
		testing.expect_value(t, h_phase(h), hop.Phase.Choosing)
		h.have_metrics = false
		cancels := h.hop_stats.cancels
		hop_present_in_draw(h)
		testing.expect_value(t, h_phase(h), hop.Phase.Idle)
		testing.expect_value(t, h.hop_stats.cancels, cancels + 1)
		h.have_metrics = true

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
	a, a_ok := fixture_make(t, cls, false)
	if !a_ok {return}
	defer fixture_destroy(a)
	b, b_ok := fixture_make(t, cls, false)
	if !b_ok {return}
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

when EMAKI_SMOKE {
	// Vim status-bar host exclusions on the windowless native fixture (Vim on):
	// pointer/scroll deliveries inside the bar never reach the editor, a drag
	// that enters the bar loses capture instead of extending the selection,
	// tracked-geometry mismatches force re-preparation, and a suspended
	// (zero-size) geometry blocks Vim key dispatch before the engine.
	@(test)
	test_native_vim_status_host_exclusions :: proc(t: ^testing.T) {
		NS.scoped_autoreleasepool()
		cls := hop_test_class(t)
		f, f_ok := fixture_make(t, cls, true, FIXTURE_HOP_NATIVE + FIXTURE_HOP_NATIVE + FIXTURE_HOP_NATIVE + FIXTURE_HOP_NATIVE)
		if !f_ok {return}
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

	// Vim status lifecycle on the windowless fixture: zero-size suspend/resume
	// without a draw, the f32-seam drag, toggling Vim off with an in-flight
	// ticket, register_frame status cancellation, and busy teardown pinning.
	@(test)
	test_native_vim_status_lifecycle :: proc(t: ^testing.T) {
		NS.scoped_autoreleasepool()
		cls := hop_test_class(t)
		f, f_ok := fixture_make(t, cls, true)
		if !f_ok {return}
		defer fixture_destroy(f)
		h := f.h
		testing.expect_value(t, refresh_geometry(h), metalview.Error.None)
		testing.expect(t, h.geometry_valid, "geometry tracked before suspend")
		saved := h.metrics
		// Zero-size resize suspends without any draw and invalidates geometry.
		host_resize(nil, h, window.Metrics{width = 0, height = 0, scale = 1, pixel_w = 0, pixel_h = 0, revision = 99})
		testing.expect(t, !h.geometry_valid, "suspension invalidates tracked geometry")
		// The view keeps its stale committed frame (stamp invalidated) but is
		// suspended: no encode, caret hook, or overlay may use it until resume.
		testing.expect(t, h.view.suspended && !metalview.geometry_fresh(&h.view, prepare_params(h.metrics)), "suspension suspends the view with an invalid stamp")
		testing.expect_value(t, refresh_geometry(h), metalview.Error.Suspended)
		// Resume without a draw: fresh metrics reprepare and Vim dispatch works.
		host_resize(nil, h, saved)
		testing.expect_value(t, refresh_geometry(h), metalview.Error.None)
		testing.expect(t, h.geometry_valid, "geometry retracked after resume")
		h_key(f.view, "i", 34, 0)
		snap, _ := editor.engine_vim_snapshot(&h.eng)
		testing.expect_value(t, snap.mode, vim.Mode.Insert)
		h_key(f.view, "\x1b", 53, 0)

		// An editor Down selects; a Drag at the exact f32-narrowed seam is in
		// the bar and cancels capture, while a point beyond the window is not
		// a bar hit and does not fail the host.
		x1, top, hh, ok1 := point_of_offset(h, 1)
		testing.expect(t, ok1, "geometry for offset 1")
		ey := f64(top + hh * 0.5)
		_, layout0, lerr0 := host_params(h, h.metrics)
		testing.expect_value(t, lerr0, metalview.Error.None)
		seam_y := f64(f32(layout0.editor.height))
		testing.expect(t, status_bar_hit(layout0, 10, seam_y), "f32 seam point is in the bar")
		testing.expect(t, !status_bar_hit(layout0, 10, layout0.logical.y + 50), "beyond-window point is not in the bar")
		h.mode = .Edit
		host_pointer(nil, h, window.Pointer{kind = .Down, x = f64(x1) + 0.25, y = ey})
		host_pointer(nil, h, window.Pointer{kind = .Drag, x = f64(x1) + 0.25, y = seam_y})
		testing.expect(t, !h.view.adapter.dragging, "seam drag cancelled capture")
		host_pointer(nil, h, window.Pointer{kind = .Drag, x = f64(x1) + 0.25, y = layout0.logical.y + 50})
		testing.expect(t, !h.failed, "beyond-window drag did not fail the host")
		h.mode = .Smoke

		// Presenter lifecycle against the fixture renderer.
		testing.expect_value(t, vs.init(&h.vim_bar, gt.renderer(&f.fixture), h.allocator), vs.Error.None)
		h.up += {.Vim_Status}
		defer {
			if .Vim_Status in h.up {
				vs.destroy(&h.vim_bar)
				h.up -= {.Vim_Status}
			}
		}
		_, layout, lerr := host_params(h, h.metrics)
		testing.expect_value(t, lerr, metalview.Error.None)
		vsnap, vpresent := editor.engine_vim_snapshot(&h.eng)
		testing.expect(t, vpresent, "snapshot present for lifecycle")
		ticket, perr := vs.prepare_bar(&h.vim_bar, 0, vsnap, vs.default_theme(), layout)
		if !testing.expectf(t, perr == .None, "prepare lifecycle ticket: %v", perr) {return}
		// Toggling Vim off does not strand the in-flight ticket: it still cancels.
		testing.expect_value(t, editor.engine_set_vim_enabled(&h.eng, false), editor.Error.None)
		testing.expect_value(t, vs.cancel(&h.vim_bar, ticket), vs.Error.None)
		testing.expect_value(t, editor.engine_set_vim_enabled(&h.eng, true), editor.Error.None)
		testing.expect_value(t, refresh_geometry(h), metalview.Error.None)

		// register_frame block failure cancels the status lease exactly once.
		_, layout, _ = host_params(h, h.metrics)
		vsnap, _ = editor.engine_vim_snapshot(&h.eng)
		ticket2, perr2 := vs.prepare_bar(&h.vim_bar, 1, vsnap, vs.default_theme(), layout)
		if !testing.expectf(t, perr2 == .None, "prepare register-failure ticket: %v", perr2) {return}
		block_factory = no_block
		bslot := free_slot(h)
		reg := register_frame(h, bslot, {}, 42, h.metrics, nil, ticket2, true, {})
		block_factory = real_block
		testing.expect(t, !reg, "block failure rejects the frame")
		cs := vs.cache_stats(&h.vim_bar)
		testing.expect(t, cs.occupied_leases == 0 && cs.reader_bits == 0, "status lease cancelled on register failure")
		h.failed = false

		// Busy teardown: release_render with a live ticket pins host and presenter.
		vsnap, _ = editor.engine_vim_snapshot(&h.eng)
		ticket3, perr3 := vs.prepare_bar(&h.vim_bar, 2, vsnap, vs.default_theme(), layout)
		if !testing.expectf(t, perr3 == .None, "prepare teardown ticket: %v", perr3) {return}
		release_render(h)
		testing.expect(t, h.failed && h.leaked, "busy status teardown fails and leaks")
		testing.expect(t, .Vim_Status in h.up && .View in h.up, "presenter and view stay pinned")
		// Test cleanup only: cancel the ticket, unpin, and destroy here so the
		// fixture teardown owns the rest (the Hop controller already went away
		// inside release_render, so its bit stays clear).
		testing.expect_value(t, vs.cancel(&h.vim_bar, ticket3), vs.Error.None)
		h.failed = false
		h.leaked = false
		testing.expect_value(t, vs.destroy(&h.vim_bar), vs.Error.None)
		h.up -= {.Vim_Status}
	}
}

// Equal-revision modal transitions (operator-pending `d`, Escape back to
// Normal) change no document bytes but must still request damage: the
// caret shape and the status pending run change at the same revision.
@(test)
test_native_vim_status_equal_revision_damage :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	cls := hop_test_class(t)
	f, f_ok := fixture_make(t, cls, true)
	if !f_ok {return}
	defer fixture_destroy(f)
	h := f.h
	testing.expect_value(t, refresh_geometry(h), metalview.Error.None)
	rev := editor.engine_revision(&h.eng)
	before := h.damage_requests
	h_key(f.view, "d", 2, 0)
	snap, _ := editor.engine_vim_snapshot(&h.eng)
	testing.expect_value(t, snap.mode, vim.Mode.Operator_Pending)
	testing.expect_value(t, editor.engine_revision(&h.eng), rev)
	testing.expectf(t, h.damage_requests > before, "operator-pending at an equal revision requested damage (%d -> %d)", before, h.damage_requests)
	before = h.damage_requests
	h_key(f.view, "\x1b", 53, 0)
	snap, _ = editor.engine_vim_snapshot(&h.eng)
	testing.expect_value(t, snap.mode, vim.Mode.Normal)
	testing.expect_value(t, editor.engine_revision(&h.eng), rev)
	testing.expectf(t, h.damage_requests > before, "escape at an equal revision requested damage (%d -> %d)", before, h.damage_requests)
}

// Caret clipping, hit boundary, and marked-underline intersection under Vim,
// plus the hook-level paths on the windowless fixture (no native window, so
// screen conversion itself is covered by the smoke; the clipping/boundary
// predicates the hooks delegate to are asserted exactly here).
@(test)
test_native_vim_status_caret_hit_and_overlay :: proc(t: ^testing.T) {
	// Half-open under Vim, inclusive legacy edges without Vim.
	c := ui.Rect{left = 40, top = 10, width = 300, height = 150}
	testing.expect(t, hit_inside_content(true, 40, 10, c), "top-left corner is inside")
	testing.expect(t, hit_inside_content(true, 339, 159, c), "last interior point is inside")
	testing.expect(t, !hit_inside_content(true, 340, 159, c), "right edge excluded under Vim")
	testing.expect(t, !hit_inside_content(true, 339, 160, c), "bottom edge excluded under Vim")
	testing.expect(t, !hit_inside_content(true, 39, 100, c), "gutter excluded under Vim")
	testing.expect(t, hit_inside_content(false, 340, 159, c), "right edge included without Vim")
	testing.expect(t, hit_inside_content(false, 339, 160, c), "bottom edge included without Vim")
	testing.expect(t, !hit_inside_content(false, 341, 159, c), "beyond right edge excluded without Vim")
	// Caret clipping: partial intersections shrink, empty ones fail.
	x, y, w, hh, ok := caret_clip(30, 5, 30, 20, c)
	testing.expect(t, ok && x == 40 && y == 10 && w == 20 && hh == 15, "caret clipped to content")
	_, _, _, _, ok = caret_clip(340, 10, 10, 20, c)
	testing.expect(t, !ok, "caret at the right edge clips to empty under Vim bounds")
	_, _, _, _, ok = caret_clip(30, 5, 5, 4, c)
	testing.expect(t, !ok, "caret wholly in the gutter clips to empty")
	_, _, _, _, ok = caret_clip(100, 200, 10, 20, c)
	testing.expect(t, !ok, "caret below the content clips to empty")

	NS.scoped_autoreleasepool()
	cls := hop_test_class(t)
	f, f_ok := fixture_make(t, cls, true)
	if !f_ok {return}
	defer fixture_destroy(f)
	h := f.h
	testing.expect_value(t, refresh_geometry(h), metalview.Error.None)
	// Live marked text in Insert: the underline is emitted while the mark
	// is inside the committed upper pane.
	h_key(f.view, "i", 34, 0)
	ms := ns_string("にほん")
	intrinsics.objc_send(nil, (^NS.Object)(f.view), "setMarkedText:selectedRange:replacementRange:", ms, NS._NSRange{3, 0}, H_NF)
	ns_release(ms)
	testing.expect(t, msync.composing(&h.sync), "mark is live")
	quads: [MAX_OVERLAY_QUADS]gm.Quad
	testing.expect_value(t, overlay_quads(h, quads[:]), 1)
	// The caret hook reaches clipping with a live mark; without a native
	// window screen conversion cannot complete, so it reports not-ok
	// rather than a bogus rectangle.
	_, _, cok := host_caret_hook(&h.sync, {}, 0, 9)
	testing.expect(t, !cok, "caret hook without a native window reports not-ok")
	// Suspension uncommits the content: the underline intersection is
	// empty and no quad (hence no preserving pass) is produced.
	saved := h.metrics
	host_resize(nil, h, window.Metrics{width = 0, height = 0, scale = 1, pixel_w = 0, pixel_h = 0, revision = 99})
	testing.expect_value(t, overlay_quads(h, quads[:]), 0)
	host_resize(nil, h, saved)
	testing.expect_value(t, refresh_geometry(h), metalview.Error.None)
	testing.expect_value(t, overlay_quads(h, quads[:]), 1)
	intrinsics.objc_send(nil, (^NS.Object)(f.view), "unmarkText")
	// Hit hook without a native view/window is a clean miss.
	off, hok := host_hit_hook(&h.sync, {}, ime.Point{50, 30})
	testing.expect(t, !hok && off == 0, "hit hook without a native window misses")
	h_key(f.view, "\x1b", 53, 0)
}

// reveal_after_edit across its call sites shares one helper: under a
// suspended refresh the edit lands (native insert through
// host_sync_notify(.Edited)) but the viewport does not scroll; under a
// failed (non-suspended) refresh the scroll is likewise skipped and a
// live Vim key is rejected before dispatch; with fresh geometry the
// reveal scrolls exactly to the caret.
@(test)
test_native_vim_status_reveal_and_failed_key :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	cls := hop_test_class(t)
	f, f_ok := fixture_make(t, cls, true)
	if !f_ok {return}
	defer fixture_destroy(f)
	h := f.h
	testing.expect_value(t, refresh_geometry(h), metalview.Error.None)
	saved := h.metrics
	// A committed frame publishes the editor-pane height into the engine
	// (scene adapter_commit); the windowless fixture never draws, so
	// establish the same viewport height the shipping host would have.
	// Without it the engine keeps its 600pt default and a 30-line insert
	// legitimately reveals nothing in the 200pt window.
	_, layout, lerr := host_params(h, h.metrics)
	testing.expect_value(t, lerr, metalview.Error.None)
	editor.engine_set_viewport_height(&h.eng, f32(layout.editor.height))
	// A tall document with the caret at its end. (Inserted newlines cannot
	// build it: the IME session is single-line and rejects commit text
	// containing a hard break, so the document is loaded whole instead.)
	tall: [dynamic]u8
	defer delete(tall)
	for _ in 0 ..< 40 {
		for c in "line\n" {append(&tall, u8(c))}
	}
	testing.expect_value(t, editor.engine_set_doc(&h.eng, string(tall[:])), editor.Error.None)
	editor.engine_set_selection(&h.eng, document.selection_cursor(uint(len(tall))))
	testing.expect(t, after_engine_change(h, false), "resync after loading the tall document")
	h_key(f.view, "i", 34, 0)
	snap, _ := editor.engine_vim_snapshot(&h.eng)
	testing.expect_value(t, snap.mode, vim.Mode.Insert)
	// Entering Insert is an engine Move, which scrolls to the caret inside
	// the engine before any host geometry exists. Reset the scroll here so
	// the suspended-insert assertion below isolates the host helper
	// (host_sync_notify -> reveal_after_edit), whose refresh is suspended.
	editor.engine_scroll_to(&h.eng, 0)
	testing.expect_value(t, editor.engine_scroll_top(&h.eng), f32(0))
	// Suspend, then insert natively: the edit happens through
	// host_sync_notify(.Edited), but reveal is skipped under suspension.
	host_resize(nil, h, window.Metrics{width = 0, height = 0, scale = 1, pixel_w = 0, pixel_h = 0, revision = 99})
	before := len(editor.engine_text(&h.eng))
	x := ns_string("x")
	intrinsics.objc_send(nil, (^NS.Object)(f.view), "insertText:replacementRange:", x, H_NF)
	ns_release(x)
	testing.expect_value(t, len(editor.engine_text(&h.eng)), before + 1)
	testing.expect_value(t, editor.engine_scroll_top(&h.eng), f32(0))
	// Resume: the same helper now reveals the caret at the document end.
	host_resize(nil, h, saved)
	testing.expect_value(t, refresh_geometry(h), metalview.Error.None)
	reveal_after_edit(h)
	testing.expectf(t, editor.engine_scroll_top(&h.eng) > 0, "reveal scrolled to the caret after resume: scroll=%v viewport=%v head=%v lines=%v", editor.engine_scroll_top(&h.eng), editor.engine_viewport_height(&h.eng), editor.engine_selection(&h.eng).head, document.document_line_count(editor.engine_doc(&h.eng)))
	// Failed (non-suspended) refresh: reveal leaves the scroll untouched.
	editor.engine_set_selection(&h.eng, document.Selection{anchor = 0, head = 0})
	scrolled := editor.engine_scroll_top(&h.eng)
	h.metrics.pixel_w = -1
	reveal_after_edit(h)
	testing.expect_value(t, editor.engine_scroll_top(&h.eng), scrolled)
	// Failed key preparation: a live Vim key is rejected before dispatch
	// (mode unchanged), not delivered against stale geometry.
	h_key(f.view, "\x1b", 53, 0)
	snap, _ = editor.engine_vim_snapshot(&h.eng)
	testing.expect_value(t, snap.mode, vim.Mode.Insert)
	// Fresh geometry restores dispatch and reveal toward the caret.
	h.metrics = saved
	testing.expect_value(t, refresh_geometry(h), metalview.Error.None)
	reveal_after_edit(h)
	testing.expect_value(t, editor.engine_scroll_top(&h.eng), f32(0))
	h_key(f.view, "\x1b", 53, 0)
	snap, _ = editor.engine_vim_snapshot(&h.eng)
	testing.expect_value(t, snap.mode, vim.Mode.Normal)
}

// Abandonment retirement: a registered status ticket whose frame was never
// committed is retired by drain_slots (not by toggle, edit or another
// slot), freeing its slot and lease exactly once.
@(test)
test_native_vim_status_abandonment_retires :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	cls := hop_test_class(t)
	f, f_ok := fixture_make(t, cls, true)
	if !f_ok {return}
	defer fixture_destroy(f)
	h := f.h
	testing.expect_value(t, refresh_geometry(h), metalview.Error.None)
	testing.expect_value(t, vs.init(&h.vim_bar, gt.renderer(&f.fixture), h.allocator), vs.Error.None)
	h.up += {.Vim_Status}
	defer {
		if .Vim_Status in h.up {
			vs.destroy(&h.vim_bar)
			h.up -= {.Vim_Status}
		}
	}
	_, layout, lerr := host_params(h, h.metrics)
	testing.expect_value(t, lerr, metalview.Error.None)
	slot := free_slot(h)
	if !testing.expect(t, slot != nil, "a free slot") {return}
	slot_index := -1
	for i in 0..<MAX_SLOTS { if slot == &h.slots[i] { slot_index = i } }
	snap, present := editor.engine_vim_snapshot(&h.eng)
	testing.expect(t, present, "snapshot present")
	ticket, perr := vs.prepare_bar(&h.vim_bar, slot_index, snap, vs.default_theme(), layout)
	if !testing.expectf(t, perr == .None, "prepare abandonment ticket: %v", perr) {return}
	// Emit on a scratch target so the ticket reaches Emitted, then register
	// it through a real render frame like host_draw does.
	color: gt.Color
	if !testing.expect_value(t, gt.make_color(&f.fixture, &color, layout.pixels, .Private), gt.Status.Ok) {return}
	defer testing.expect_value(t, gt.release_color(&color), gt.Status.Ok)
	k: gt.Command
	if !testing.expect_value(t, gt.begin(&f.fixture, &k, &color, layout.pixels), gt.Status.Ok) {return}
	enc, ost := gt.open(&k, .Clear, gm.Clear_Color{0, 0, 0, 1})
	testing.expect_value(t, ost, gt.Status.Ok)
	stats, eerr := vs.emit(&h.vim_bar, ticket, enc, gt.target(&color))
	testing.expect_value(t, eerr, vs.Error.None)
	testing.expect(t, stats.visible > 0 && stats.draws == u64(stats.count), "scratch emit drew the bar")
	testing.expect_value(t, gt.discard(&k), gt.Status.Ok)
	frame: rf.Frame
	if !testing.expect_value(t, rf.begin(&frame, &f.fixture, {1, 1}), gt.Status.Ok) {return}
	defer rf.release(&frame)
	testing.expect(t, register_frame(h, slot, {}, 77, h.metrics, frame.cmd, ticket, true, stats), "registered with status ticket")
	cs := vs.cache_stats(&h.vim_bar)
	testing.expect(t, cs.occupied_leases == 1, "registered ticket holds its lease")
	// The submission number was never reached: abandonment retires it.
	h.deferred_damage = false
	drain_slots(h, 77)
	testing.expect_value(t, intrinsics.atomic_load_explicit(&slot.state, .Acquire), SLOT_FREE)
	cs = vs.cache_stats(&h.vim_bar)
	testing.expect(t, cs.occupied_leases == 0 && cs.reader_bits == 0, "abandonment retired the status ticket")
	testing.expect_value(t, h.pending_frames, 0)
	testing.expect(t, h.deferred_damage, "abandonment retained damage")
}

// Combined editor + status-bar rendering through the production pass hook
// on a real metalview.View encode, compared against the absent-bar
// baseline (Vim off, full editor) on the same fixture: editor ink and the
// marked underline survive above the seam in both, while the bar rows
// carry border/background/badge only when present.
combined_ink_above :: proc(img: []u8, w, seam: int) -> int {
	n := 0
	for y in 10..<seam {
		for x in 0..<w {
			if !vspx_near(vspx_pixel(img, w, x, y), {0, 0, 0, 1}) {n += 1}
		}
	}
	return n
}

combined_underline_ink :: proc(img: []u8, w, seam: int) -> int {
	n := 0
	for y in 0..<seam {
		for x in 0..<w {
			if vspx_near(vspx_pixel(img, w, x, y), UNDERLINE_RGBA) {n += 1}
		}
	}
	return n
}

combined_select_first_line :: proc(t: ^testing.T, h: ^Host) {
	x1, top, hh, ok1 := point_of_offset(h, 1)
	testing.expect(t, ok1, "geometry for offset 1")
	x2, _, _, ok2 := point_of_offset(h, 5)
	testing.expect(t, ok2, "geometry for offset 5")
	ey := f64(top + hh * 0.5)
	h.mode = .Edit
	host_pointer(nil, h, window.Pointer{kind = .Down, x = f64(x1) + 0.25, y = ey})
	host_pointer(nil, h, window.Pointer{kind = .Drag, x = f64(x2) + 0.25, y = ey})
	when EMAKI_SMOKE {h.mode = .Smoke}
}

combined_render :: proc(t: ^testing.T, f: ^Fixture, ticket: vs.Ticket, with_bar: bool) -> ([]u8, vs.Emit_Stats, bool) {
	h := f.h
	size := [2]int{h.metrics.pixel_w, h.metrics.pixel_h}
	color: gt.Color
	if !testing.expect_value(t, gt.make_color(&f.fixture, &color, size, .Private), gt.Status.Ok) {return nil, {}, false}
	defer testing.expect_value(t, gt.release_color(&color), gt.Status.Ok)
	k: gt.Command
	cmd_done := false
	defer if !cmd_done { gt.discard(&k) }
	if !testing.expect_value(t, gt.begin(&f.fixture, &k, &color, size), gt.Status.Ok) {return nil, {}, false}
	pass, pst := gt.pass(&k, .Clear)
	if !testing.expect_value(t, pst, gt.Status.Ok) {return nil, {}, false}
	ctx: Status_Hook_Context
	if with_bar {
		_, layout, lerr := host_params(h, h.metrics)
		testing.expect_value(t, lerr, metalview.Error.None)
		ctx = Status_Hook_Context{presenter = &h.vim_bar, ticket = ticket, logical = layout.logical, pixels = layout.pixels}
		testing.expect_value(t, metalview.set_pass_hook(&h.view, status_hook, rawptr(&ctx)), metalview.Error.None)
	}
	tok, err := metalview.encode(&h.view, gt.handle(&k), pass, gt.target(&color))
	if with_bar {
		testing.expect_value(t, metalview.clear_pass_hook(&h.view), metalview.Error.None)
	}
	if !testing.expect_value(t, err, metalview.Error.None) {return nil, {}, false}
	if with_bar {
		testing.expect(t, ctx.called && ctx.err == .None, "status hook emitted inside the combined encode")
		testing.expect_value(t, vs.register(&h.vim_bar, ticket), vs.Error.None)
	}
	// Marked underline in its own preserving pass, as host_draw does.
	quads: [MAX_OVERLAY_QUADS]gm.Quad
	if n := overlay_quads(h, quads[:]); n > 0 {
		oenc := gm.begin_preserving(gt.handle(&k), pass, gt.target(&color))
		if testing.expect(t, oenc != nil, "overlay encoder opens") {
			gm.emit_quads(gt.renderer(&f.fixture), oenc, {h.metrics.width, h.metrics.height}, {h.metrics.pixel_w, h.metrics.pixel_h}, quads[:n], nil)
			gm.end_overlay(oenc)
		}
	}
	if !testing.expect_value(t, gt.stage_bgra(&k, size), gt.Status.Ok) {return nil, {}, false}
	if !testing.expect_value(t, gt.commit(&k), gt.Status.Ok) {return nil, {}, false}
	st := gt.wait(&k)
	for st == .Pending {st = gt.wait(&k)}
	if !testing.expect_value(t, st, gt.Status.Ok) {return nil, {}, false}
	metalview.frame_complete(&h.view, tok, true)
	if with_bar {
		testing.expect_value(t, vs.retire(&h.vim_bar, ticket), vs.Error.None)
	}
	img, tst := gt.take_bgra(&k)
	if !testing.expect_value(t, tst, gt.Status.Ok) {return nil, {}, false}
	testing.expect_value(t, gt.close(&k), gt.Status.Ok)
	cmd_done = true
	return img, ctx.stats, true
}

@(test)
test_native_vim_status_combined_pixels :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	cls := hop_test_class(t)
	f, f_ok := fixture_make(t, cls, true)
	if !f_ok {return}
	defer fixture_destroy(f)
	h := f.h
	testing.expect_value(t, refresh_geometry(h), metalview.Error.None)
	testing.expect_value(t, vs.init(&h.vim_bar, gt.renderer(&f.fixture), h.allocator), vs.Error.None)
	h.up += {.Vim_Status}
	defer {
		if .Vim_Status in h.up {
			vs.destroy(&h.vim_bar)
			h.up -= {.Vim_Status}
		}
	}
	theme := vs.default_theme()
	w := h.metrics.pixel_w
	// Absent baseline: Vim off, full-height editor, no hook.
	testing.expect_value(t, editor.engine_set_vim_enabled(&h.eng, false), editor.Error.None)
	testing.expect_value(t, refresh_geometry(h), metalview.Error.None)
	combined_select_first_line(t, h)
	base_img, _, bok := combined_render(t, f, {}, false)
	if !bok {return}
	defer delete(base_img)
	_, layout, lerr := host_params(h, h.metrics)
	testing.expect_value(t, lerr, metalview.Error.None)
	// Absent bar: the split seam is the full pixel height, not inside it.
	testing.expect(t, !layout.present && layout.seam == h.metrics.pixel_h, "baseline split has no bar")

	// Present: Vim on (fresh Normal), selection re-extended, marked text
	// in Insert, reduced editor pane, bar emitted in the same pass.
	testing.expect_value(t, editor.engine_set_vim_enabled(&h.eng, true), editor.Error.None)
	testing.expect_value(t, refresh_geometry(h), metalview.Error.None)
	combined_select_first_line(t, h)
	h_key(f.view, "i", 34, 0)
	ms := ns_string("にほん")
	intrinsics.objc_send(nil, (^NS.Object)(f.view), "setMarkedText:selectedRange:replacementRange:", ms, NS._NSRange{3, 0}, H_NF)
	ns_release(ms)
	testing.expect(t, msync.composing(&h.sync), "mark live for combined render")
	_, layout, lerr = host_params(h, h.metrics)
	testing.expect_value(t, lerr, metalview.Error.None)
	testing.expect(t, layout.present, "bar present for combined render")
	seam := layout.seam
	testing.expect(t, seam > 0 && seam < h.metrics.pixel_h, "present split seam inside target")
	snap, present := editor.engine_vim_snapshot(&h.eng)
	testing.expect(t, present, "snapshot present for combined render")
	ticket, perr := vs.prepare_bar(&h.vim_bar, 0, snap, theme, layout)
	if !testing.expectf(t, perr == .None, "prepare combined ticket: %v", perr) {return}
	img, stats, cok := combined_render(t, f, ticket, true)
	if !cok {return}
	defer delete(img)
	intrinsics.objc_send(nil, (^NS.Object)(f.view), "unmarkText")

	testing.expect(t, combined_ink_above(base_img, w, seam) > 0, "baseline editor ink above the seam")
	testing.expect(t, combined_ink_above(img, w, seam) > 0, "combined editor ink above the seam")
	testing.expect(t, combined_underline_ink(img, w, seam) > 0, "combined underline above the seam")
	// Bar rows: border at the seam, theme background at the bottom, badge
	// ink; the baseline keeps the clear color at the bottom instead.
	testing.expect_value(t, stats.seam, seam)
	testing.expect(t, stats.badge && stats.visible > 0, "combined frame emitted the badge bar")
	testing.expect(t, vspx_near(vspx_pixel(img, w, w / 2, seam), theme.border), "combined border row at the seam")
	testing.expect(t, vspx_near(vspx_pixel(img, w, w / 2, h.metrics.pixel_h - 1), theme.background), "combined background at the bottom")
	testing.expect(t, !vspx_near(vspx_pixel(base_img, w, w / 2, h.metrics.pixel_h - 1), theme.background), "baseline bottom is not the bar background")
	badge, bfound := vspx_find_run(stats, .Badge)
	testing.expect(t, bfound, "combined badge run present")
	if bfound {
		_, bink := vspx_cell_counts(img, w, badge.scissor, theme.badge_bg, theme.badge_text)
		testing.expect(t, bink > 0, "combined badge has glyph ink")
	}
	// No bleed: the row above the seam is not the border color across the bar.
	testing.expect(t, vspx_near(vspx_pixel(img, w, w / 2, seam - 1), {0, 0, 0, 1}) || !vspx_near(vspx_pixel(img, w, w / 2, seam - 1), theme.border), "no border bleed above the seam")
	h_key(f.view, "\x1b", 53, 0)
}

// The code of live rank i equals `want` rune for rune.
@(private = "file")
h_code_is :: proc(h: ^Host, i: uint, want: string) -> bool {
	got := hop.session_code(&h.hop.s, i)
	n := 0
	for r in want {
		if n >= len(got) || got[n] != r {
			return false
		}
		n += 1
	}
	return n == len(got) && n > 0
}

@(private = "file")
h_rust_start :: proc(t: ^testing.T, h: ^Host, view: rawptr) {
	editor.engine_set_selection(&h.eng, document.selection_cursor(0))
	testing.expect(t, after_engine_change(h, true), "resync")
	h_key(view, "j", 38, H_CMD)
	testing.expect_value(t, h_phase(h), hop.Phase.Choosing)
	testing.expect_value(t, hop.session_count(&h.hop.s), uint(27))
}

// Mac Rust label policy on 28 visible words with the caret at zero. The 27 targets are
// bytes 2, 4 and so on to 54. The first 25 labels are the literal default keys in order,
// then ja and js. A first a jumps at once, a plain j leaves only the last two targets and
// a miss cancels. Every branch starts fresh with Vim off and on.
@(test)
test_native_rust_labels_28_words :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	cls := hop_test_class(t)
	text := "x x x x x x x x x x x x x x x x x x x x x x x x x x x x\n"
	order := "asdghklqwertyuiopzxcvbnmf" // the independent literal, then the shared j
	testing.expect_value(t, len(order), 25)
	for vim_on in ([]bool{false, true}) {
		f, f_ok := fixture_make(t, cls, vim_on, text)
		if !f_ok {return}
		defer fixture_destroy(f)
		h, view := f.h, f.view
		h_probe = {}
		text0 := editor.engine_text(&h.eng)
		rev0 := editor.engine_revision(&h.eng)

		// Initial labels before any key.
		h_rust_start(t, h, view)
		for i in 0 ..< uint(25) {
			tgt, ok := hop.session_target(&h.hop.s, i)
			testing.expect(t, ok && tgt.byte == 2 * (i + 1), "target byte order")
			testing.expectf(t, h_code_is(h, i, order[i:i + 1]), "vim=%v rank %d label", vim_on, i)
		}
		testing.expect(t, h_code_is(h, 25, "ja"), "rank 25 is ja")
		testing.expect(t, h_code_is(h, 26, "js"), "rank 26 is js")
		// A first a is the whole label of the nearest target.
		h_key(view, "a", 0, 0)
		testing.expect_value(t, h_phase(h), hop.Phase.Idle)
		testing.expect_value(t, editor.engine_selection(&h.eng), document.Selection{anchor = 2, head = 2})

		// Plain j narrows to the last two targets with suffixes a and s.
		h_rust_start(t, h, view)
		h_key(view, "j", 38, 0)
		testing.expect_value(t, h_phase(h), hop.Phase.Choosing)
		_, used := hop.session_depth(&h.hop.s)
		testing.expect_value(t, used, uint(1))
		testing.expect_value(t, hop.session_count(&h.hop.s), uint(2))
		t0, _ := hop.session_target(&h.hop.s, 0)
		t1, _ := hop.session_target(&h.hop.s, 1)
		testing.expect_value(t, t0.byte, uint(52))
		testing.expect_value(t, t1.byte, uint(54))
		testing.expect_value(t, len(hop.session_suffix(&h.hop.s, 0)), 1)
		testing.expect_value(t, hop.session_suffix(&h.hop.s, 0)[0], 'a')
		testing.expect_value(t, hop.session_suffix(&h.hop.s, 1)[0], 's')
		h_key(view, "a", 0, 0)
		testing.expect_value(t, h_phase(h), hop.Phase.Idle)
		testing.expect_value(t, editor.engine_selection(&h.eng), document.Selection{anchor = 52, head = 52})

		h_rust_start(t, h, view)
		h_key(view, "j", 38, 0)
		h_key(view, "s", 1, 0)
		testing.expect_value(t, h_phase(h), hop.Phase.Idle)
		testing.expect_value(t, editor.engine_selection(&h.eng), document.Selection{anchor = 54, head = 54})

		// A missing suffix cancels and leaves the selection where it was.
		h_rust_start(t, h, view)
		h_key(view, "j", 38, 0)
		h_key(view, "d", 2, 0)
		testing.expect_value(t, h_phase(h), hop.Phase.Idle)
		testing.expect_value(t, editor.engine_selection(&h.eng), document.Selection{anchor = 0, head = 0})

		testing.expect(t, editor.engine_text(&h.eng) == text0 && editor.engine_revision(&h.eng) == rev0, "no edit")
		testing.expect_value(t, h_probe.interprets, 0)
	}
}

// Mac Rust label policy at 26 targets and from a narrowed state. With 27 words the 26
// targets are bytes 2 to 52. Rank 25 is the last key j alone, so a first j jumps at once.
// With 28 words a plain j narrows and Escape then cancels without moving the selection.
@(test)
test_native_rust_labels_26_and_escape :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	cls := hop_test_class(t)
	short := "x x x x x x x x x x x x x x x x x x x x x x x x x x x\n"
	long := "x x x x x x x x x x x x x x x x x x x x x x x x x x x x\n"
	for vim_on in ([]bool{false, true}) {
		f, f_ok := fixture_make(t, cls, vim_on, short)
		if !f_ok {return}
		h, view := f.h, f.view
		editor.engine_set_selection(&h.eng, document.selection_cursor(0))
		testing.expect(t, after_engine_change(h, true), "resync")
		h_key(view, "j", 38, H_CMD)
		testing.expect_value(t, h_phase(h), hop.Phase.Choosing)
		testing.expect_value(t, hop.session_count(&h.hop.s), uint(26))
		testing.expect(t, h_code_is(h, 25, "j"), "rank 25 is j alone")
		h_key(view, "j", 38, 0)
		testing.expect_value(t, h_phase(h), hop.Phase.Idle)
		testing.expect_value(t, editor.engine_selection(&h.eng), document.Selection{anchor = 52, head = 52})
		fixture_destroy(f)

		g, g_ok := fixture_make(t, cls, vim_on, long)
		if !g_ok {return}
		defer fixture_destroy(g)
		h2, view2 := g.h, g.view
		text0 := editor.engine_text(&h2.eng)
		rev0 := editor.engine_revision(&h2.eng)
		h_rust_start(t, h2, view2)
		h_key(view2, "j", 38, 0)
		testing.expect_value(t, hop.session_count(&h2.hop.s), uint(2))
		h_key(view2, "\x1b", 53, 0)
		testing.expect_value(t, h_phase(h2), hop.Phase.Idle)
		testing.expect_value(t, editor.engine_selection(&h2.eng), document.Selection{anchor = 0, head = 0})
		testing.expect(t, editor.engine_text(&h2.eng) == text0 && editor.engine_revision(&h2.eng) == rev0, "no edit")
	}
}

// Mac Rust label policy with 52 targets on 53 words. The first 25 targets keep one key
// labels, so a first j leaves the other 27 with mixed length suffixes and a second j leaves
// the last two. A missing suffix, a mapped command and a responder action then cancel from
// the narrowed state without moving or editing anything.
// Both allocations of the shared fixture, on a first open and on a second open.
@(test)
test_native_hop_fixture_refusals_report_one_setup_failure :: proc(t: ^testing.T) {
	for skip in ([?]int{0, 1}) {
		for size in ([?]int{size_of(Fixture), size_of(Host)}) {
			expect_setup_refusal(t, "fixture_make", size, test_native_rust_labels_26_and_escape, skip)
		}
	}
}

when EMAKI_SMOKE {
	@(test)
	test_native_rust_mixed_depth_and_narrowed_cancel :: proc(t: ^testing.T) {
		NS.scoped_autoreleasepool()
		cls := hop_test_class(t)
		buf := make([]u8, 106, context.temp_allocator)
		for i in 0 ..< 53 {
			buf[2 * i] = 'x'
			buf[2 * i + 1] = ' '
		}
		// A line break after the 27th word keeps every word inside the 360 point viewport.
		buf[53] = '\n'
		buf[105] = '\n'
		text := string(buf)
		start :: proc(t: ^testing.T, h: ^Host, view: rawptr) {
			editor.engine_set_selection(&h.eng, document.selection_cursor(0))
			testing.expect(t, after_engine_change(h, true), "resync")
			h_key(view, "j", 38, H_CMD)
			testing.expect_value(t, h_phase(h), hop.Phase.Choosing)
			testing.expect_value(t, hop.session_count(&h.hop.s), uint(52))
		}
		for vim_on in ([]bool{false, true}) {
			f, f_ok := fixture_make(t, cls, vim_on, text)
			if !f_ok {return}
			defer fixture_destroy(f)
			h, view := f.h, f.view
			h_probe = {}
			text0 := editor.engine_text(&h.eng)
			rev0 := editor.engine_revision(&h.eng)
			start(t, h, view)
			h_key(view, "j", 38, 0)
			testing.expect_value(t, h_phase(h), hop.Phase.Choosing)
			_, used := hop.session_depth(&h.hop.s)
			testing.expect_value(t, used, uint(1))
			testing.expect_value(t, hop.session_count(&h.hop.s), uint(27))
			short, long := 0, 0
			for i in 0 ..< uint(27) {
				switch len(hop.session_suffix(&h.hop.s, i)) {
				case 1:
					short += 1
				case 2:
					long += 1
				}
			}
			testing.expect_value(t, short, 25)
			testing.expect_value(t, long, 2)
			h_key(view, "j", 38, 0)
			testing.expect_value(t, h_phase(h), hop.Phase.Choosing)
			_, used = hop.session_depth(&h.hop.s)
			testing.expect_value(t, used, uint(2))
			testing.expect_value(t, hop.session_count(&h.hop.s), uint(2))
			t0, _ := hop.session_target(&h.hop.s, 0)
			t1, _ := hop.session_target(&h.hop.s, 1)
			testing.expect_value(t, t0.byte, uint(102))
			testing.expect_value(t, t1.byte, uint(104))
			h_key(view, "s", 1, 0)
			testing.expect_value(t, h_phase(h), hop.Phase.Idle)
			testing.expect_value(t, editor.engine_selection(&h.eng), document.Selection{anchor = 104, head = 104})

			start(t, h, view)
			h_key(view, "j", 38, 0)
			h_key(view, "j", 38, 0)
			h_key(view, "d", 2, 0)
			testing.expect_value(t, h_phase(h), hop.Phase.Idle)
			testing.expect_value(t, editor.engine_selection(&h.eng), document.Selection{anchor = 0, head = 0})

			start(t, h, view)
			h_key(view, "j", 38, 0)
			h_key(view, "c", 8, H_CMD)
			testing.expect_value(t, h_phase(h), hop.Phase.Idle)
			testing.expect_value(t, h_probe.interprets, 0)
			testing.expect_value(t, h.io_calls, 0)

			start(t, h, view)
			h_key(view, "j", 38, 0)
			intrinsics.objc_send(nil, (^NS.Object)(view), "selectAll:", rawptr(nil))
			testing.expect_value(t, h_phase(h), hop.Phase.Idle)
			testing.expect_value(t, h.io_calls, 0)

			editor.engine_set_selection(&h.eng, document.selection_cursor(0))
			testing.expect(t, after_engine_change(h, true), "resync")
			testing.expect(t, editor.engine_text(&h.eng) == text0 && editor.engine_revision(&h.eng) == rev0, "no edit")
			testing.expect_value(t, h_probe.interprets, 0)
		}
	}
}

// ---- blur and the input method's composition ---------------------------------------------

@(private = "file")
Fake_Context :: struct {
	armed: bool, // inputContext answers with the fake
	view:  rawptr,
	calls, invalidations: int,
}
@(private = "file")
fake: Fake_Context
@(private = "file")
fake_object: rawptr
@(private = "file")
real_input_context: rawptr

@(private = "file")
imp_input_context :: proc "c" (self: rawptr, sel: NS.SEL) -> rawptr {
	if fake.armed {
		return fake_object
	}
	next := cast(proc "c" (rawptr, NS.SEL) -> rawptr)real_input_context
	return next(self, sel)
}

// The input method answers a discard with a late insertion.
@(private = "file")
imp_discard :: proc "c" (_: rawptr, _: NS.SEL) {
	context = runtime.default_context()
	fake.calls += 1
	send_text(fake.view, "遅")
}

@(private = "file")
imp_invalidate :: proc "c" (_: rawptr, _: NS.SEL) {fake.invalidations += 1}

@(private = "file")
send_text :: proc(view: rawptr, text: string) {
	s := ns_string(text)
	defer ns_release(s)
	intrinsics.objc_send(nil, (^NS.Object)(view), "insertText:replacementRange:", s, H_NF)
}

@(private = "file")
send_mark :: proc(view: rawptr, text: string, length: int) {
	s := ns_string(text)
	defer ns_release(s)
	intrinsics.objc_send(nil, (^NS.Object)(view), "setMarkedText:selectedRange:replacementRange:", s, NS._NSRange{NS.UInteger(length), 0}, H_NF)
}

@(private = "file")
arm_input_context :: proc(cls: NS.Class, view: rawptr) {
	if fake_object == nil {
		real_input_context = rawptr(ObjC.class_getMethodImplementation(intrinsics.objc_find_class("NSView"), ObjC.sel_registerName("inputContext")))
		ObjC.class_addMethod(cls, ObjC.sel_registerName("inputContext"), auto_cast imp_input_context, "@@:")
		fc := ObjC.objc_allocateClassPair(intrinsics.objc_find_class("NSObject"), "EmakiMacFakeInputContext", 0)
		ObjC.class_addMethod(fc, ObjC.sel_registerName("discardMarkedText"), auto_cast imp_discard, "v@:")
		ObjC.class_addMethod(fc, ObjC.sel_registerName("invalidateCharacterCoordinates"), auto_cast imp_invalidate, "v@:")
		ObjC.objc_registerClassPair(fc)
		raw := intrinsics.objc_send(rawptr, (^NS.Object)(fc), "alloc")
		fake_object = intrinsics.objc_send(rawptr, (^NS.Object)(raw), "init")
	}
	fake = {view = view}
}

// The mac editor keeps a composition as typed on blur; what the input method sends
// afterwards must not add it again.
@(test)
routed_late_text_after_blur :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	f, f_ok := fixture_make(t, hop_test_class(t), false, "abc\n")
	if !f_ok {return}
	defer fixture_destroy(f)
	send_mark(f.view, "かな", 2)
	host_focus(nil, f.h, false)
	send_text(f.view, "遅")
	testing.expect_value(t, editor.engine_text(&f.h.eng), "かなabc\n")
}

@(test)
routed_discard_reentry :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	cls := hop_test_class(t)
	f, f_ok := fixture_make(t, cls, false, "abc\n")
	if !f_ok {return}
	defer fixture_destroy(f)
	h := f.h
	h.native.view = auto_cast f.view
	defer h.native = {}
	arm_input_context(cls, f.view)
	send_mark(f.view, "かな", 2)
	h.mode = .Edit // smoke runs never touch the input context
	fake.armed = true
	host_focus(nil, h, false)
	fake.armed = false
	when EMAKI_SMOKE {h.mode = .Smoke}
	testing.expect(t, fake.calls == 1, "called once")
	testing.expect_value(t, editor.engine_text(&h.eng), "かなabc\n")
}


@(test)
routed_host_ends :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	cls := hop_test_class(t)
	for action in ([?]string{"blur", "key loss", "refused press", "click", "paste", "undo", "close", "input method"}) {
		f, ok := fixture_make(t, cls, false, "abc\n")
		if !ok {return}
		defer fixture_destroy(f)
		h := f.h
		h.native.view = auto_cast f.view
		defer h.native = {}
		arm_input_context(cls, f.view)
		fake.armed = true
		defer fake.armed = false
		send_mark(f.view, "かな", 2)
		c := (^AK.TextInputClient)(f.view)
		testing.expect(t, bool(c->hasMarkedText()))
		switch action {
		case "blur":
			h.mode = .Edit
			host_focus(nil, h, false)
		case "key loss":
			w: window.Window
			host_focus(&w, h, false)
			testing.expect(t, bool(c->hasMarkedText()) && fake.calls == 0, "key loss keeps the mark")
			send_mark(f.view, "か", 1)
			testing.expect_value(t, editor.engine_text(&h.eng), "かabc\n")
			send_mark(f.view, "かな", 2)
			window.focus_seed(&w, true, window.focus_state(&w).responder)
			host_focus(&w, h, true)
			testing.expect(t, finish_mark(h))
		case "refused press":
			budget := h.eng.history.budget
			h.eng.history.budget = 0
			h.mode = .Edit
			host_pointer(nil, h, {kind=.Down, x=100, y=100})
			testing.expect(t, bool(c->hasMarkedText()) && !h.failed && fake.calls == 0, "refused press keeps the mark")
			h.eng.history.budget = budget
			testing.expect(t, finish_mark(h))
		case "click":
			h.mode = .Edit
			host_pointer(nil, h, {kind = .Down, x = 100, y = 100})
		case "paste":
			h.test_paste = proc(allocator: runtime.Allocator) -> ([]u8, bool) {
				value, err := make([]u8, 1, allocator)
				if err != nil {return nil, false}
				value[0] = 'P'
				return value, true
			}
			intrinsics.objc_send(nil, (^NS.Object)(f.view), "paste:", rawptr(nil))
		case "undo": intrinsics.objc_send(nil, (^NS.Object)(f.view), "undo:", rawptr(nil))
		case "close": host_close(nil, h, h.native, .Requested)
		case "input method": c->doCommandBySelector(intrinsics.objc_find_selector("cancelOperation:"))
		}
		want := 0 if action == "input method" else 1
		testing.expectf(t, fake.calls == want && !bool(c->hasMarkedText()), "%s: got %d discards, expected %d and an ended mark", action, fake.calls, want)
		expected := "abc\n" if action == "undo" || action == "input method" else "かなabc\n"
		if action == "paste" {expected = "かなPabc\n"}
		testing.expect_value(t, editor.engine_text(&h.eng), expected)
		if action == "undo" {testing.expect_value(t, document.history_redo_depth(&h.eng.history), uint(0))}
		testing.expect_value(t, h.io_calls, 0)
	}
}

@(test)
follow_window_move :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	cls := hop_test_class(t)
	f, ok := fixture_make(t, cls, false, "abc\n")
	if !ok {return}
	defer fixture_destroy(f)
	h := f.h
	w: window.Window
	h.win, h.native = &w, {window = (^AK.Window)(f.window), view = auto_cast f.view}
	h.mode = .Edit
	defer {
		window.timer_invalidate(&h.timer)
		testing.expect_value(t, window.timer_release(&h.timer), window.Timer_Error.None)
		h.win, h.native = nil, {}
	}
	arm_input_context(cls, f.view)
	fake.armed = true
	defer fake.armed = false
	host_disposition(h, 1, true)
	testing.expect(t, !window.timer_active(&h.timer) && fake.invalidations == 0)
	send_mark(f.view, "かな", 2)
	host_disposition(h, 2, true)
	testing.expect(t, window.timer_active(&h.timer), "a followed mark starts the service timer")
	testing.expect_value(t, fake.invalidations, 1)
	host_tick(h)
	testing.expect(t, window.timer_active(&h.timer) && fake.invalidations == 1)
	obj := (^NS.Object)(f.window)
	frame := intrinsics.objc_send(NS.Rect, obj, "frame")
	before := h.follow.seen[0]
	intrinsics.objc_send(nil, obj, "setFrameOrigin:", NS.Point{frame.origin.x + 30, frame.origin.y + 20})
	loop := intrinsics.objc_send(^NS.Object, (^NS.Object)(intrinsics.objc_find_class("NSRunLoop")), "mainRunLoop")
	intrinsics.objc_send(nil, loop, "runUntilDate:", NS.Date_dateWithTimeIntervalSinceNow(NS.TimeInterval(TICK_INTERVAL * 4)))
	testing.expect_value(t, fake.invalidations, 2)
	testing.expect_value(t, h.follow.seen[0], ime.Rect{before.x + 30, before.y + 20, before.w, before.h})
	intrinsics.objc_send(nil, (^NS.Object)(f.view), "unmarkText")
	host_disposition(h, 3, true)
	host_tick(h)
	testing.expect(t, !window.timer_active(&h.timer) && fake.invalidations == 2)
	when EMAKI_SMOKE {
		h.mode = .Smoke
		send_mark(f.view, "か", 1)
		host_disposition(h, 4, true)
		testing.expect(t, !window.timer_active(&h.timer) && fake.invalidations == 2)
	}
}

@(test)
follow_scroll_and_edge :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	cls := hop_test_class(t)
	for vim_on in ([2]bool{false, true}) {
		f, ok := fixture_make(t, cls, vim_on, FIXTURE_HOP_NATIVE + FIXTURE_HOP_NATIVE + FIXTURE_HOP_NATIVE + FIXTURE_HOP_NATIVE + FIXTURE_HOP_NATIVE + FIXTURE_HOP_NATIVE)
		if !ok {return}
		defer fixture_destroy(f)
		h := f.h
		h.native = {window = (^AK.Window)(f.window), view = auto_cast f.view}
		h.mode = .Edit
		defer {
			window.timer_invalidate(&h.timer)
			testing.expect_value(t, window.timer_release(&h.timer), window.Timer_Error.None)
			h.native = {}
		}
		arm_input_context(cls, f.view)
		fake.armed = true
		defer fake.armed = false
		if vim_on {h_key(f.view, "i", 34, 0)}
		editor.engine_set_selection(&h.eng, document.selection_cursor(14))
		if !testing.expect(t, after_engine_change(h, true)) {return}
		send_mark(f.view, "かな", 2)
		host_disposition(h, 1, false)
		testing.expect_value(t, fake.invalidations, 0)
		host_disposition(h, 1, true)
		before := h.follow.seen[0]
		host_disposition(h, 2, true)
		testing.expect_value(t, fake.invalidations, 1)
		host_scroll(nil, h, {x = 80, y = 80, dy = -5, precise = true})
		host_disposition(h, 3, true)
		testing.expect_value(t, fake.invalidations, 2)
		testing.expect_value(t, h.follow.seen[0], ime.Rect{before.x, before.y + 5, before.w, before.h})
		host_scroll(nil, h, {x = 80, y = 80, dy = -500, precise = true})
		host_disposition(h, 4, true)
		c := (^AK.TextInputClient)(f.view)
		loc := c->markedRange().location
		actual := H_NF
		edge := c->firstRectForCharacterRange({loc, 0}, &actual)
		testing.expect(t, uint(loc) != ime.NOT_FOUND && actual.location == loc && edge.size.height == 1 && f64(edge.origin.x) == before.x)
		testing.expect_value(t, fake.invalidations, 3)
		c->unmarkText()
		host_disposition(h, 5, true)
		testing.expect(t, !h.follow.valid && fake.invalidations == 3)
	}
}

@(test)
routed_equal_reconversion :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	cls := hop_test_class(t)
	for action in ([?]string{"insert", "unmark", "transfer"}) {
		f, ok := fixture_make(t, cls, false, "a日本b\n")
		if !ok {return}
		defer fixture_destroy(f)
		h := f.h
		h.native.view = auto_cast f.view
		defer h.native = {}
		arm_input_context(cls, f.view)
		fake.armed = true
		defer fake.armed = false
		editor.engine_set_selection(&h.eng, {1, 7})
		testing.expect(t, msync.resync(&h.sync))
		c := (^AK.TextInputClient)(f.view)
		word := ns_string("日本")
		defer ns_release(word)
		c->setMarkedText(NS.id(word), {0, 2}, H_NF)
		testing.expect(t, bool(c->hasMarkedText()))
		switch action {
		case "insert": c->insertText(NS.id(word), H_NF)
		case "unmark": c->unmarkText()
		case "transfer":
			h.mode = .Edit
			host_focus(nil, h, false)
		}
		testing.expectf(t, editor.engine_selection(&h.eng) == document.selection_cursor(7), "%s: caret after reconversion", action)
		testing.expect_value(t, editor.engine_text(&h.eng), "a日本b\n")
		testing.expect_value(t, document.history_undo_depth(&h.eng.history), uint(0))
		testing.expect_value(t, document.history_redo_depth(&h.eng.history), uint(0))
		testing.expect(t, !bool(c->hasMarkedText()))
		testing.expect_value(t, fake.calls, 1 if action == "transfer" else 0)
	}
}

@(test)
kana_shortcuts :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	plain := ns_string("つ")
	if !testing.expect(t, plain != nil) {return}
	defer ns_release(plain)
	ev := events.Answers{type = events.DOWN, flags = events.COMMAND, code = 6, plain = (^NS.String)(plain), command = NS.AT("z")}
	event := events.event(&ev)
	defer events.dispose(event)
	req, _ := shortcut_request(event)
	testing.expect_value(t, req.cmd, Command.Undo)
}

@(test)
quit_without_menu :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	f, ok := fixture_make(t, hop_test_class(t), false, "Z")
	if !ok {return}
	defer fixture_destroy(f)
	h := f.h
	edits_before := h_probe.interprets
	c := (^AK.TextInputClient)(f.view)
	peek := ns_string("かな")
	if !testing.expect(t, peek != nil) {return}
	defer ns_release(peek)
	c->setMarkedText(NS.id(peek), {0, 1}, H_NF)
	testing.expect(t, msync.composing(&h.sync))
	closes := 0
	// lifetime: the test owns the close counter, backend, and window until Quit returns.
	backend := window.Backend{
		data = &closes,
		modal_busy = proc(_: ^window.Backend, _: ^window.Window) -> bool {return false},
		close_now = proc(b: ^window.Backend, _: ^window.Window) {(^int)(b.data)^ += 1},
		display = proc(_: ^window.Backend, _: ^window.Window) {},
	}
	w := window.Window{b = &backend, ctx = context, user = h, phase = .Live, callbacks = true,
		hooks = {close_request = host_close_request}}
	h.win = &w
	defer h.win = nil
	testing.expect(t, !h_equivalent(f.view, "q", 12, H_CMD))
	testing.expect_value(t, closes, 0)
	h_key(f.view, "q", 12, H_CMD)
	testing.expect_value(t, closes, 1)
	testing.expect(t, !msync.composing(&h.sync))
	testing.expect_value(t, editor.engine_text(&h.eng), "かなZ")
	testing.expect_value(t, h_probe.interprets, edits_before)
}

@(test)
stale_return :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	for value in ([5]string{"\r", "\n", "\x03", "", "\x01"}) {
		f, ok := fixture_make(t, hop_test_class(t), false, "Z")
		if !ok {return}
		defer fixture_destroy(f)
		c := (^AK.TextInputClient)(f.view)
		mark := ns_string("かな")
		if !testing.expect(t, mark != nil) {return}
		defer ns_release(mark)
		c->setMarkedText(NS.id(mark), {0, 1}, H_NF)
		if value == "" {
			c->doCommandBySelector(intrinsics.objc_find_selector("insertNewline:"))
		} else {
			text := ns_string(value)
			if !testing.expect(t, text != nil) {return}
			defer ns_release(text)
			c->insertText(NS.id(text), H_NF)
		}
		testing.expect(t, !msync.composing(&f.h.sync))
		testing.expect_value(t, editor.engine_text(&f.h.eng), "かなZ" if value == "\x01" else "かな\nZ")
		if value != "\x01" {
			testing.expect(t, run_command(f.h, {.Undo, false}))
			testing.expect_value(t, editor.engine_text(&f.h.eng), "かなZ")
		}
		testing.expect(t, run_command(f.h, {.Undo, false}))
		testing.expect_value(t, editor.engine_text(&f.h.eng), "Z")
	}
}

@(private = "file")
kana_press :: proc(view: rawptr, code: u16, typed: string, flags: u64 = 0) {
	chars := ns_string(typed)
	assert(chars != nil)
	defer ns_release(chars)
	answers: kana.Answers
	event := kana.event(&answers, code, chars, flags)
	defer kana.dispose(event)
	intrinsics.objc_send(nil, (^NS.Object)(view), "keyDown:", event)
}

@(test)
kana_vim_commands :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	f, ok := fixture_make(t, hop_test_class(t), true, "ab cd ef\ngh ま ij\n")
	if !ok {return}
	defer fixture_destroy(f)
	h, e := f.h, &f.h.eng
	before := h_probe.interprets
	for row in ([?]struct {code: u16, typed: string, head: uint}{
		{37, "り", 1}, {4, "く", 0}, {38, "ま", 9}, {40, "の", 0}, {13, "て", 3},
		{19, "ふ", 3}, {13, "て", 9},
	}) {
		kana_press(f.view, row.code, row.typed)
		testing.expect_value(t, editor.engine_selection(e).head, row.head)
	}
	editor.engine_set_selection(e, {0, 0})
	kana_press(f.view, 7, "さ")
	testing.expect_value(t, editor.engine_text(e), "b cd ef\ngh ま ij\n")
	kana_press(f.view, 32, "な")
	testing.expect_value(t, editor.engine_text(e), "ab cd ef\ngh ま ij\n")
	kana_press(f.view, 2, "し")
	testing.expect_value(t, vim_mode(h), vim.Mode.Operator_Pending)
	kana_press(f.view, 13, "て")
	testing.expect_value(t, editor.engine_text(e), "cd ef\ngh ま ij\n")
	kana_press(f.view, 9, "ひ")
	testing.expect_value(t, vim_mode(h), vim.Mode.Visual)
	kana_press(f.view, 37, "り")
	testing.expect_value(t, editor.engine_selection(e).head, uint(1))
	h_key(f.view, "\x1b", 53, 0)

	kana_press(f.view, 44, "め")
	kana_press(f.view, 38, "ま")
	snap, _ := editor.engine_vim_snapshot(e)
	testing.expect_value(t, snap.prompt_text, "ま")
	h_key(f.view, "\x1b", 53, 0)

	editor.engine_set_selection(e, {0, 0})
	h_key(f.view, "j", 38, H_CMD)
	testing.expect(t, hop.controller_active(&h.hop))
	kana_press(f.view, 0, "ち")
	testing.expect_value(t, editor.engine_selection(e).head, uint(3))
	testing.expect(t, !hop.controller_active(&h.hop))

	kana_press(f.view, 9, "ひ", H_SHIFT)
	testing.expect_value(t, vim_mode(h), vim.Mode.Visual_Line)
	h_key(f.view, "\x1b", 53, 0)

	// The physical colon key differs between JIS and ANSI keyboards.
	h_key(f.view, ":", H_NO_LAYOUT_KEY, 0)
	kana_press(f.view, 13, "て")
	snap, _ = editor.engine_vim_snapshot(e)
	testing.expect(t, snap.has_prompt)
	testing.expect_value(t, snap.prompt_kind, vim.Prompt_Kind.Ex)
	testing.expect_value(t, snap.prompt_text, "w")
	h_key(f.view, "\x1b", 53, 0)

	h_key(f.view, "j", 38, H_CMD | H_CTRL)
	testing.expect_value(t, hop.controller_phase(&h.hop), hop.Phase.Await_Query)
	kana_press(f.view, 38, "ま")
	testing.expect_value(t, editor.engine_selection(e).head, uint(9))
	testing.expect(t, !hop.controller_active(&h.hop))
	kana_press(f.view, 34, "に")
	testing.expect_value(t, vim_mode(h), vim.Mode.Insert)
	testing.expect_value(t, h_probe.interprets, before)
	// Use a real NSEvent for the only delivery allowed through the text system.
	h_key(f.view, "ま", 38, 0)
	testing.expect_value(t, h_probe.interprets, before + 1)
}

when EMAKI_SMOKE {
	@(test)
	marked_known_chords :: proc(t: ^testing.T) {
		NS.scoped_autoreleasepool()
		f, ok := fixture_make(t, hop_test_class(t), false, "Z")
		if !ok {return}
		defer fixture_destroy(f)
		mark := ns_string("かな")
		if !testing.expect(t, mark != nil) {return}
		defer ns_release(mark)
		c := (^AK.TextInputClient)(f.view)
		for row in ([?]struct {letter: string, code: u16, extra: u64}{
			{"a", 0, 0}, {"s", 1, 0}, {"z", 6, 0}, {"z", 6, events.SHIFT}, {"x", 7, 0},
			{"c", 8, 0}, {"v", 9, 0}, {"j", 38, 0}, {"j", 38, events.SHIFT},
			{"", 123, 0}, {"", 124, 0}, {"", 125, 0}, {"", 126, 0},
			{"", 123, events.SHIFT}, {"", 124, events.SHIFT}, {"", 125, events.SHIFT}, {"", 126, events.SHIFT},
		}) {
			c->setMarkedText(NS.id(mark), {0, 1}, H_NF)
			if !testing.expect(t, msync.composing(&f.h.sync)) {return}
			before := h_probe.interprets
			h_key(f.view, row.letter, row.code, H_CMD | row.extra)
			testing.expectf(t, h_probe.interprets == before, "Command key code %d bypasses interpretation", row.code)
			c->doCommandBySelector(intrinsics.objc_find_selector("cancelOperation:"))
		}
	}
}

@(test)
select_all_keeps_mark :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	mark := ns_string("かな")
	if !testing.expect(t, mark != nil) {return}
	defer ns_release(mark)
	for entry in ([4]string{"keyDown:", "performKeyEquivalent:", "selectAll:", "doCommandBySelector:"}) {
		f, ok := fixture_make(t, hop_test_class(t), false, "Z")
		if !ok {return}
		defer fixture_destroy(f)
		c := (^AK.TextInputClient)(f.view)
		c->setMarkedText(NS.id(mark), {0, 1}, H_NF)
		if !testing.expect(t, msync.composing(&f.h.sync)) {return}
		selection := editor.engine_selection(&f.h.eng)
		switch entry {
		case "keyDown:":
			h_key(f.view, "a", 0, H_CMD)
		case "performKeyEquivalent:":
			testing.expect(t, h_equivalent(f.view, "a", 0, H_CMD))
		case "selectAll:":
			intrinsics.objc_send(nil, (^NS.Object)(f.view), "selectAll:", rawptr(nil))
		case "doCommandBySelector:":
			c->doCommandBySelector(intrinsics.objc_find_selector("selectAll:"))
		}
		testing.expectf(t, msync.composing(&f.h.sync), "%s keeps the mark", entry)
		testing.expect_value(t, editor.engine_text(&f.h.eng), "かなZ")
		testing.expect_value(t, editor.engine_selection(&f.h.eng), selection)
	}
}
