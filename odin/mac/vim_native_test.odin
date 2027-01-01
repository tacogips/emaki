#+build darwin
#+test
package main

// Windowless native host integration for the opt-in Vim binding.
//
// A private NSView subclass is prepared by the production `install_class` (Gekko's adapter
// plus the mac wrappers, including the keyDown: wrapper). Only `interpretKeyEvents:` is
// overridden, to count interpretations and to play the input method with scripted protocol
// messages. Synthetic NSEvents are sent straight to the view with typed `keyDown:` messages:
// nothing is posted to the event queue, no application is activated and no window opens.
//
// One test procedure runs every scenario in order because the view class (and the saved
// IMP table) is registered once per process. Run with -define:ODIN_TEST_THREADS=1.

@(require) import "base:intrinsics"
@(require) import "base:runtime"
@(require) import "core:testing"
@(require) import AK "vendor:darwin/AppKit"
@(require) import NS "core:sys/darwin/Foundation"
@(require) import ObjC "core:sys/darwin/ObjectiveC"
@(require) import "../editor"
@(require) import "../metalview"
@(require) import gm "../../vendor/gekko/gpu"
@(require) import ui "../../vendor/gekko/ui"
@(require) import "../vim"
@(require) import ime "../../vendor/gekko/ime"
@(require) import msync "sync"

when EMAKI_SMOKE {
	@(private = "file")
	T_Probe :: struct {
		interprets: int,
		script:     int, // 0 nothing, 1 insert "Z" natively, 2 recurse into keyDown:
		view:       rawptr,
		event:      rawptr,
		recursed:   bool,
	}

	@(private = "file")
	t_probe: T_Probe

	@(private = "file")
	T_NF :: NS._NSRange{NS.UInteger(ime.NOT_FOUND), 0}

	@(private = "file")
	t_interpret :: proc "c" (self: rawptr, _: NS.SEL, events: rawptr) {
		context = runtime.default_context()
		t_probe.interprets += 1
		client := (^AK.TextInputClient)(self)
		switch t_probe.script {
		case 1:
			s := ns_string("Z")
			client->insertText(NS.id(s), T_NF)
			ns_release(s)
		case 2:
			if !t_probe.recursed {
				t_probe.recursed = true
				intrinsics.objc_send(nil, (^NS.Object)(self), "keyDown:", t_probe.event)
			}
		}
	}

	@(private = "file")
	t_key :: proc(view: rawptr, chars: string, code: u16, flags: u64) {
		cs := ns_string(chars)
		defer ns_release(cs)
		ev := AK.Event.keyEventWithType(.KeyDown, NS.Point{0, 0}, transmute(AK.EventModifierFlags)NS.UInteger(flags), 0, 0, nil, cs, cs, false, code)
		t_probe.event = rawptr(ev)
		intrinsics.objc_send(nil, (^NS.Object)(view), "keyDown:", ev)
	}

	@(private = "file")
	t_mode :: proc(h: ^Host) -> vim.Mode {
		snap, _ := editor.engine_vim_snapshot(&h.eng)
		return snap.mode
	}

	@(private = "file")
	vim_class: NS.Class

	@(private = "file")
	vim_test_class :: proc(t: ^testing.T) -> NS.Class {
		if vim_class != nil {
			return vim_class
		}
		cls := ObjC.objc_allocateClassPair(intrinsics.objc_find_class("NSView"), "EmakiVimNativeTestView", 0)
		if cls == nil {
			testing.fail_now(t, "cannot allocate the test class")
		}
		if !install_class(cls) {
			ObjC.objc_disposeClassPair(cls)
			testing.fail_now(t, "install_class failed")
		}
		if !bool(ObjC.class_addMethod(cls, intrinsics.objc_find_selector("interpretKeyEvents:"), auto_cast t_interpret, "v@:@")) {
			testing.fail_now(t, "cannot override interpretKeyEvents:")
		}
		ObjC.objc_registerClassPair(cls)
		vim_class = cls
		return cls
	}

	@(test)
	test_native_vim_key_ownership :: proc(t: ^testing.T) {
		NS.scoped_autoreleasepool()
		h, h_err := new(Host)
		if !testing.expect(t, h_err == nil && h != nil, "setup: host allocation") {return}
		defer free(h)

		cls := vim_test_class(t)

		raw := intrinsics.objc_send(^AK.View, (^AK.View)(cls), "alloc")
		view := rawptr(intrinsics.objc_send(^AK.View, raw, "initWithFrame:", NS.Rect{{0, 0}, {100, 20}}))
		defer (^NS.Object)(view)->release()
		test_win := test_window(t, view)
		defer test_window_close(test_win)

		h.ctx = context
		h.allocator = context.allocator
		h.mode = .Smoke // no file or pasteboard IO
		h.fs.dirfd = -1
		cfg := editor.config_default()
		cfg.vim_enabled = true
		if err := editor.engine_init(&h.eng, "abc\nabc\n", cfg, h.allocator); err != .None {
			testing.fail_now(t, "engine_init failed")
		}
		defer editor.engine_destroy(&h.eng)
		// Command-Z uses the real Metal view's edit path even with no visible window.
		ui.window_init(&h.scene, h.allocator)
		defer ui.window_close(&h.scene)
		renderer: gm.Renderer
		if msg := gm.renderer_init(&renderer); msg != "" {
		}
		defer gm.renderer_destroy(&renderer)
		id, valid := ui.window_allocate_id(&h.scene)
		if !valid || metalview.init(&h.view, &h.eng, &h.scene, id, &renderer, metalview.style_default(), "", {}, h.allocator) != .None {
			testing.fail_now(t, "cannot initialize the native editing view")
		}
		defer metalview.destroy(&h.view)
		msync.init(&h.sync, &h.eng, &h.sess, h, host_sync_notify, h.allocator, true)
		if host_start_text(h) != .None {
			testing.fail_now(t, "host_start_text failed")
		}
		if ime.attach(view, &h.sess) != .None {
			testing.fail_now(t, "ime.attach failed")
		}
		defer {
			ime.detach(view)
			ime.session_destroy(&h.sess)
			msync.destroy(&h.sync)
		}
		h.up = Ups{.View, .Session, .Sync, .Attached}
		h.active = true
		h.view.adapter.focused = true
		t_probe = {
			view = view,
		}

		// ---- Normal: i is the engine's, Gekko is not asked --------------------------------------
		testing.expect_value(t, t_mode(h), vim.Mode.Normal)
		t_key(view, "i", 34, 0)
		testing.expect_value(t, t_mode(h), vim.Mode.Insert)
		testing.expect_value(t, editor.engine_cursor_shape(&h.eng), vim.Cursor_Shape.Bar)
		testing.expect_value(t, t_probe.interprets, 0)

		// ---- Insert: the next printable key is one Gekko interpretation, one insertion ----------
		t_probe.script = 1
		t_key(view, "x", 7, 0)
		testing.expect_value(t, t_probe.interprets, 1)
		testing.expect(t, editor.engine_text(&h.eng) == "Zabc\nabc\n" && editor.engine_revision(&h.eng) == 1, "exactly one native insertion")
		t_probe.script = 0

		// ---- idle Escape and Ctrl-[ go to the engine ---------------------------------------------
		t_key(view, "\x1b", 53, 0)
		testing.expect_value(t, t_mode(h), vim.Mode.Normal)
		testing.expect_value(t, editor.engine_cursor_shape(&h.eng), vim.Cursor_Shape.Block)
		testing.expect_value(t, t_probe.interprets, 1)
		t_key(view, "i", 34, 0)
		t_key(view, "\x1b", 33, 1 << 18) // Ctrl-[ as a control byte
		testing.expect_value(t, t_mode(h), vim.Mode.Normal)
		testing.expect_value(t, t_probe.interprets, 1)

		// ---- d, then blur clears operator-pending ----------------------------------------------
		t_key(view, "d", 2, 0)
		testing.expect_value(t, editor.engine_cursor_shape(&h.eng), vim.Cursor_Shape.Underline)
		vim_blur(h)
		testing.expect_value(t, t_mode(h), vim.Mode.Normal)
		testing.expect_value(t, editor.engine_cursor_shape(&h.eng), vim.Cursor_Shape.Block)

		// ---- ownership: unknown Ctrl combinations and arrows are swallowed, never second-routed -
		rev := editor.engine_revision(&h.eng)
		t_key(view, "q", 12, 1 << 18)
		t_key(view, "", 123, 0) // left arrow
		testing.expect_value(t, t_probe.interprets, 1)
		testing.expect_value(t, editor.engine_revision(&h.eng), rev)

		// ---- Command shortcuts keep their mapping and never reach Vim or Gekko -------------------
		t_key(view, "x", 7, 0) // delete one scalar (writable)
		testing.expect(t, editor.engine_revision(&h.eng) == rev + 1, "x edited once")
		t_key(view, "z", 6, 1 << 20) // Command-Z
		testing.expect(t, editor.engine_text(&h.eng) == "Zabc\nabc\n" && editor.engine_revision(&h.eng) == rev + 2, "undo ran")
		testing.expect_value(t, t_probe.interprets, 1)
		t_key(view, "y", 16, 1 << 20) // unknown Command combination stays with AppKit
		testing.expect_value(t, t_probe.interprets, 1)

		// ---- stale native text is refused while the controller forbids text -----------------------
		before := editor.engine_revision(&h.eng)
		s := ns_string("STALE")
		intrinsics.objc_send(nil, (^NS.Object)(view), "insertText:replacementRange:", s, T_NF)
		ns_release(s)
		testing.expect_value(t, editor.engine_revision(&h.eng), before)
		testing.expect(t, h.vim_blocked > 0, "the permission gate counted the refusal")

		// ---- recursion: a keyDown: from inside the interpretation is inert ------------------------
		t_key(view, "i", 34, 0)
		t_probe.script = 2
		interp0 := t_probe.interprets
		t_key(view, "x", 7, 0)
		testing.expect_value(t, t_probe.interprets, interp0 + 1)
		t_probe.script = 0
		t_key(view, "\x1b", 53, 0)

		// ---- :w in smoke mode reports and performs no IO; :q is an explicit diagnostic ------------
		t_key(view, ":", 41, 1 << 17)
		t_key(view, "w", 13, 0)
		t_key(view, "\r", 36, 0)
		testing.expect_value(t, string(h.status[:h.status_len]), "save disabled in smoke")
		testing.expect_value(t, h.io_calls, 0)
		t_key(view, ":", 41, 1 << 17)
		t_key(view, "q", 12, 0)
		t_key(view, "\r", 36, 0)
		testing.expect_value(t, string(h.status[:h.status_len]), "unsupported command: :q")

		// ---- nil NSEvent is inert: status, capture and engine untouched (review finding 3) ---------
		nrev := editor.engine_revision(&h.eng)
		intrinsics.objc_send(nil, (^NS.Object)(view), "keyDown:", rawptr(nil))
		testing.expect_value(t, string(h.status[:h.status_len]), "unsupported command: :q")
		testing.expect_value(t, editor.engine_revision(&h.eng), nrev)
		// ---- the next ordinary key clears obsolete status even when the modal segment is unchanged -
		t_key(view, "l", 37, 0)
		testing.expect_value(t, h.status_len, 0)

		// ---- performKeyEquivalent: gating (review finding 5) ---------------------------------------
		testing.expect(t, key_equivalent_allowed(h, &h.sync), "a live focused host accepts equivalents")
		h.view.adapter.focused = false
		testing.expect(t, !key_equivalent_allowed(h, &h.sync), "an unfocused Vim editor does not")
		h.view.adapter.focused = true
		h.in_key = true
		testing.expect(t, !key_equivalent_allowed(h, &h.sync), "not inside a key delivery")
		h.in_key = false
		h.sync.in_native = true
		testing.expect(t, !key_equivalent_allowed(h, &h.sync), "not inside a native text transaction")
		h.sync.in_native = false
		h.failed = true
		testing.expect(t, !key_equivalent_allowed(h, &h.sync), "not after a host failure")
		h.failed = false

		// ---- window deactivation inside a delivery is deferred until it unwinds (finding 2) -------
		h.in_key = true
		host_focus(nil, h, false)
		testing.expect(t, h.focus_deferred && h.blur_deferred, "deactivation deferred while in_key")
		h.in_key = false
		t_key(view, "l", 37, 0) // ignored (window inactive), but the delivery unwinds and runs the cleanup
		testing.expect(t, !h.focus_deferred && !h.blur_deferred, "deferred cleanup ran once")
		h.active = true
		h.view.adapter.focused = true

		// ---- read-only: denied before the reducer, bytes and history untouched --------------------
		editor.engine_set_read_only(&h.eng, true)
		text := editor.engine_text(&h.eng)
		rev = editor.engine_revision(&h.eng)
		undo0 := len(editor.engine_history(&h.eng).done)
		redo0 := len(editor.engine_history(&h.eng).undone)
		for k in ([]string{"x", "u", "p", "o", "O", "i"}) {
			t_key(view, k, 0, 0)
		}
		t_key(view, "r", 15, 1 << 18)
		t_key(view, "z", 6, 1 << 20) // Command-Z
		t_key(view, "s", 1, 1 << 20) // Command-S
		testing.expect_value(t, editor.engine_text(&h.eng), text)
		testing.expect_value(t, editor.engine_revision(&h.eng), rev)
		testing.expect_value(t, len(editor.engine_history(&h.eng).done), undo0)
		testing.expect_value(t, len(editor.engine_history(&h.eng).undone), redo0)
		testing.expect_value(t, h.io_calls, 0)
		editor.engine_set_read_only(&h.eng, false)

		// ---- detached or unbound views are inert ---------------------------------------------------
		h.failed = true
		before = editor.engine_revision(&h.eng)
		t_key(view, "x", 7, 0)
		testing.expect_value(t, editor.engine_revision(&h.eng), before)
		h.failed = false

		// ---- unfocused: modal keys and document typing are ignored --------------------------------
		h.view.adapter.focused = false
		t_key(view, "x", 7, 0)
		testing.expect_value(t, editor.engine_revision(&h.eng), before)
		h.view.adapter.focused = true
	}
}
