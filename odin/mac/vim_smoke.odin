#+build darwin
package main

// --smoke-vim: a deterministic window run of the opt-in Vim binding. It reuses the --smoke
// machinery (in-memory fixture, no file or pasteboard IO, one 10 s deadline, one step per
// completed frame, nonactivating window) with Vim enabled and a distinct script.
//
// Keys are delivered through the real wrapped `keyDown:` of the production view class with
// synthetic NSEvents that are sent only to the view (never posted, no application
// activation). Text that Gekko would normally obtain from the keyboard layout is injected as
// native `insertText:` / `setMarkedText:` messages, so the run does not depend on the active
// input source or layout. Every step checks the engine, then waits for a newly encoded
// frame; the following step verifies that the completed frame carries the expected caret
// shape, caret quad and scroll.
//
// Steps: i (Bar), native insert, Escape (Block), d (Underline at an equal revision), Escape,
// x, u, Ctrl-r, :w (smoke refusal), :q (explicit unsupported diagnostic), G and gg (scroll),
// 2g (live pending count at an equal revision), / search and failed search (message received
// at an equal revision), Japanese marked text and commit in Insert, marked Escape deferral,
// idle Escape. Completed frames also assert the status-bar emission recorded in Frame_Meta:
// presence, seam, badge vs unboxed prompt, run scissors within the bar, draws, and the
// emitted run bytes for the badge, prompt, message and pending keys.

@(require) import "base:intrinsics"
@(require) import "core:strings"
@(require) import NS "core:sys/darwin/Foundation"
@(require) import "../editor"
@(require) import "../vim"
@(require) import vs "../vim_status"
@(require) import ime "../../vendor/gekko/ime"
@(require) import window "../../vendor/gekko/window"
@(require) import msync "sync"

when EMAKI_SMOKE {
	FLAG_SHIFT :: u64(1 << 17)
	FLAG_CONTROL :: u64(1 << 18)


	// Each name labels the state entered after the action of the previous case: the tick in
	// `.Native_Type`, for example, delivers Escape and then waits in `.Escape_Insert` for the
	// frame that Escape produced. Failure messages therefore name the step being checked.
	Vim_Step :: enum u8 {
		Start,
		Enter_Insert,
		Native_Type,
		Escape_Insert,
		Operator,
		Escape_Operator,
		Delete_Char,
		Undo,
		Redo,
		Prompt_Open_W,
		Prompt_Save,
		Prompt_Open_Q,
		Prompt_Quit,
		Goto_End,
		Pending_Count,
		Pending_Goto,
		Count_Goto,
		Search_Prompt,
		Search_Failed,
		Goto_Start,
		Insert_Japanese,
		Mark,
		Marked_Escape,
		Commit,
		Idle_Escape,
		Finish,
	}

	Vim_Smoke :: struct {
		step:       Vim_Step,
		want_shape: vim.Cursor_Shape, // shape the next completed frame must carry
		want_caret: bool, // and a shaped caret quad
		want_h:     f64, // exact caret height when > 0 (Underline)
		want_w:     f64, // exact caret width when > 0 (Bar)
		scroll_gt:  bool, // the completed frame must be scrolled down
		scroll_0:   bool, // ... or at the top
		want_status: bool, // the completed frame must carry a status-bar emission
		want_badge:  bool, // ... boxed badge mode (false: unboxed prompt)
		want_status_text: string, // exact prompt or substring of a badge-mode run
		want_run_role: vs.Run_Role, // role the expected text must appear in
		want_run_role_ok: bool, // whether want_run_role is asserted
		want_status_text2: string, // optional second expected run text
		want_run_role2: vs.Run_Role, // role for the second expectation
		want_no_pending: bool, // ... and no pending-keys run
		rev:        u64, // revision recorded by the previous step
		text:       string, // owned copy of the document recorded by the previous step
		keys:       int, // keys delivered through the wrapper
	}

	// Prompt prefixes and bodies have different truncation policies. Verify both
	// draw records in order, without treating a message or pending key as input.
	vim_smoke_prompt_matches :: proc(st: ^vs.Emit_Stats, want: string) -> bool {
		if st.badge || st.count < 2 || st.count > len(st.runs) || len(want) < 2 {return false}
		prefix, body := &st.runs[0], &st.runs[1]
		if prefix.role != .Prefix || body.role != .Body ||
		   prefix.truncated || body.truncated || prefix.replaced || body.replaced ||
		   prefix.length != 1 || body.length != len(want)-1 || body.length > len(body.bytes) {
			return false
		}
		return prefix.bytes[0] == want[0] && string(body.bytes[:body.length]) == want[1:]
	}

	vim_smoke_destroy :: proc(h: ^Host) {
		if h.vsmoke.text != "" {
			delete(h.vsmoke.text, h.allocator)
			h.vsmoke.text = ""
		}
	}

	vim_smoke_fail :: proc(h: ^Host, what: string) {
		fail(h, "smoke-vim check failed in %v: %s", h.vsmoke.step, what)
	}

	// Delivers one key to the production view class through its real keyDown: implementation.
	// Sends one synthetic keyDown: to the installed view. Counts nothing: each smoke keeps its
	// own counter (vim_smoke_key, hop_smoke_key).
	smoke_key_event :: proc(h: ^Host, chars: string, code: u16, flags: u64) -> bool {
		cs := ns_string(chars)
		if cs == nil {
			return false
		}
		defer ns_release(cs)
		cls := intrinsics.objc_find_class("NSEvent")
		ev := intrinsics.objc_send(
			^NS.Object,
			(^NS.Object)(cls),
			"keyEventWithType:location:modifierFlags:timestamp:windowNumber:context:characters:charactersIgnoringModifiers:isARepeat:keyCode:",
			NS.UInteger(10), // NSEventTypeKeyDown
			NS.Point{0, 0},
			NS.UInteger(flags),
			f64(0),
			NS.Integer(h.native.window->windowNumber()),
			rawptr(nil),
			cs,
			cs,
			bool(false),
			code,
		)
		if ev == nil {
			return false
		}
		intrinsics.objc_send(nil, view_obj(h), "keyDown:", ev)
		return true
	}

	vim_smoke_key :: proc(h: ^Host, chars: string, code: u16, flags: u64) -> bool {
		if !smoke_key_event(h, chars, code, flags) {
			return false
		}
		h.vsmoke.keys += 1
		return true
	}

	vim_smoke_text :: proc(h: ^Host, s: string) -> bool {
		str := ns_string(s)
		if str == nil {
			return false
		}
		intrinsics.objc_send(nil, view_obj(h), "insertText:replacementRange:", str, smoke_to_ns(ime.MISSING))
		ns_release(str)
		return true
	}

	vim_snapshot_mode :: proc(h: ^Host) -> (mode: vim.Mode, prompt: bool, prompt_text: string) {
		snap, present := editor.engine_vim_snapshot(&h.eng)
		if !present {
			return .Normal, false, ""
		}
		return snap.mode, snap.has_prompt, snap.prompt_text
	}

	// Expects the shape (and optionally the caret quad geometry) of the last completed frame.
	vim_check_frame :: proc(h: ^Host) -> bool {
		v := &h.vsmoke
		c, ok := last_completed(h)
		if !ok || !c.ok {
			vim_smoke_fail(h, "no completed frame for the previous action")
			return false
		}
		if c.meta.shape != v.want_shape {
			vim_smoke_fail(h, "the completed frame carries a different caret shape")
			return false
		}
		if v.want_caret {
			if !(c.meta.caret_w > 0) || !(c.meta.caret_h > 0) {
				vim_smoke_fail(h, "the completed frame has no shaped caret quad")
				return false
			}
			if v.want_h > 0 && c.meta.caret_h != v.want_h {
				vim_smoke_fail(h, "the caret is not an underline strip")
				return false
			}
			if v.want_w > 0 && c.meta.caret_w != v.want_w {
				vim_smoke_fail(h, "the caret is not a bar")
				return false
			}
		}
		if v.scroll_gt && !(c.meta.scroll > 0) {
			vim_smoke_fail(h, "the completed frame is not scrolled down")
			return false
		}
		if v.scroll_0 && c.meta.scroll != 0 {
			vim_smoke_fail(h, "the completed frame is not at the top")
			return false
		}
		if v.want_status {
			st := c.meta.status
			if !c.meta.status_present || st.draws != u64(st.count) || st.count < 0 || st.count > len(st.runs) {
				vim_smoke_fail(h, "the completed frame did not emit the status bar")
				return false
			}
			if st.visible == 0 {
				vim_smoke_fail(h, "the completed frame emitted no visible status quads")
				return false
			}
			if st.badge != v.want_badge {
				vim_smoke_fail(h, "the completed frame carries the wrong status mode (badge vs prompt)")
				return false
			}
			_, layout, lerr := host_params(h, h.metrics)
			if lerr == .None && layout.present {
				if st.seam != layout.seam {
					vim_smoke_fail(h, "the completed frame's status seam differs from the layout seam")
					return false
				}
				for i in 0..<st.count {
					sc := st.runs[i].scissor
					if int(sc[0]) < 0 || int(sc[1]) < st.seam || int(sc[2]) > layout.pixels.x || int(sc[3]) > layout.pixels.y || sc[0] > sc[2] || sc[1] > sc[3] {
						vim_smoke_fail(h, "a status run scissor escapes the bar")
						return false
					}
				}
			}
			badge_run := false
			prefix_run := false
			body_run := false
			for i in 0..<st.count {
				if st.runs[i].role == .Badge { badge_run = true }
				if st.runs[i].role == .Prefix { prefix_run = true }
				if st.runs[i].role == .Body { body_run = true }
				if v.want_no_pending && st.runs[i].role == .Pending {
					vim_smoke_fail(h, "the completed frame still carries pending keys")
					return false
				}
			}
			if v.want_badge && !badge_run {
				vim_smoke_fail(h, "badge mode emitted no badge run")
				return false
			}
			if !v.want_badge && !(prefix_run && body_run) {
				vim_smoke_fail(h, "prompt mode emitted no prefix/body runs")
				return false
			}
			if v.want_run_role_ok {
				role_found := false
				for i in 0..<st.count {
					run := &st.runs[i]
					if run.role == v.want_run_role && run.length >= 0 && run.length <= len(run.bytes) && strings.contains(string(run.bytes[:run.length]), v.want_status_text) { role_found = true }
				}
				if !role_found {
					vim_smoke_fail(h, "no emitted status run of the expected role carries the expected text")
					return false
				}
			}
			if v.want_status_text2 != "" {
				role2_found := false
				for i in 0..<st.count {
					run := &st.runs[i]
					if run.role == v.want_run_role2 && run.length >= 0 && run.length <= len(run.bytes) && strings.contains(string(run.bytes[:run.length]), v.want_status_text2) { role2_found = true }
				}
				if !role2_found {
					vim_smoke_fail(h, "no emitted status run of the expected role carries the second expected text")
					return false
				}
			}
			if !v.want_badge && v.want_status_text != "" {
				if !vim_smoke_prompt_matches(&st, v.want_status_text) {
					vim_smoke_fail(h, "the emitted prompt prefix and body differ from the typed command")
					return false
				}
			} else if !v.want_run_role_ok && v.want_status_text != "" {
				vim_smoke_fail(h, "missing status role for badge-mode expectation")
				return false
			}
		}
		v.want_caret, v.scroll_gt, v.scroll_0 = false, false, false
		v.want_h, v.want_w = 0, 0
		v.want_status, v.want_badge, v.want_no_pending = false, false, false
		v.want_status_text = ""
		v.want_run_role_ok = false
		v.want_status_text2 = ""
		return true
	}

	vim_remember :: proc(h: ^Host) {
		v := &h.vsmoke
		if v.text != "" {
			delete(v.text, h.allocator)
		}
		v.text = strings.clone(editor.engine_text(&h.eng), h.allocator)
		v.rev = editor.engine_revision(&h.eng)
	}

	vim_smoke_next :: proc(h: ^Host, step: Vim_Step) {
		h.vsmoke.step = step
		smoke_acted(h)
	}

	vim_smoke_tick :: proc(h: ^Host) {
		v := &h.vsmoke
		s := &h.smoke
		if v.step != .Start && !vim_check_frame(h) {
			return
		}
		if h.sync.dead || !editor.engine_vim_enabled(&h.eng) {
			vim_smoke_fail(h, "the session died or Vim is not enabled")
			return
		}
		switch v.step {
		case .Start:
			if !h.focus_requested || !h.have_metrics || !h.view.adapter.focused {
				return
			}
			mode, _, _ := vim_snapshot_mode(h)
			if mode != .Normal || editor.engine_cursor_shape(&h.eng) != .Block {
				vim_smoke_fail(h, "Vim must start in Normal with a block caret")
				return
			}
			v.want_shape, v.want_caret = .Block, true
			v.want_status, v.want_badge, v.want_status_text = true, true, "NORMAL"
			v.want_run_role, v.want_run_role_ok = .Badge, true
			if !vim_check_frame(h) { return }
			vim_remember(h)
			if !vim_smoke_key(h, "i", 34, 0) {
				vim_smoke_fail(h, "cannot create a key event")
				return
			}
			if m, _, _ := vim_snapshot_mode(h); m != .Insert || editor.engine_cursor_shape(&h.eng) != .Bar {
				vim_smoke_fail(h, "i did not enter Insert with a bar")
				return
			}
			v.want_shape, v.want_caret, v.want_w = .Bar, true, VIM_SMOKE_BAR
			v.want_status, v.want_badge, v.want_status_text = true, true, "INSERT"
			v.want_run_role, v.want_run_role_ok = .Badge, true
			vim_smoke_next(h, .Enter_Insert)

		case .Enter_Insert:
			// Typing is injected natively; the permission gate must admit it in Insert.
			if !vim_smoke_text(h, "Z") || !strings.has_prefix(editor.engine_text(&h.eng), "Za😀b\n") {
				vim_smoke_fail(h, "native text was not inserted in Insert mode")
				return
			}
			vim_remember(h)
			v.want_shape = .Bar
			v.want_status, v.want_badge, v.want_status_text = true, true, "INSERT"
			v.want_run_role, v.want_run_role_ok = .Badge, true
			vim_smoke_next(h, .Native_Type)

		case .Native_Type:
			if !vim_smoke_key(h, "\x1b", window.KEY_ESCAPE, 0) {
				vim_smoke_fail(h, "cannot create the Escape event")
				return
			}
			m, _, _ := vim_snapshot_mode(h)
			sel := editor.engine_selection(&h.eng)
			if m != .Normal || editor.engine_cursor_shape(&h.eng) != .Block || sel.anchor != 0 || sel.head != 0 {
				vim_smoke_fail(h, "Escape did not return to Normal with the caret on the last typed scalar")
				return
			}
			if editor.engine_revision(&h.eng) != v.rev {
				vim_smoke_fail(h, "Escape changed the document")
				return
			}
			v.want_shape, v.want_caret = .Block, true
			v.want_status, v.want_badge, v.want_status_text = true, true, "NORMAL"
			v.want_run_role, v.want_run_role_ok = .Badge, true
			vim_smoke_next(h, .Escape_Insert)

		case .Escape_Insert:
			// d at an equal revision: only the shape changes.
			rev := editor.engine_revision(&h.eng)
			if !vim_smoke_key(h, "d", 2, 0) {
				vim_smoke_fail(h, "cannot create the d event")
				return
			}
			if m, _, _ := vim_snapshot_mode(h); m != .Operator_Pending || editor.engine_cursor_shape(&h.eng) != .Underline {
				vim_smoke_fail(h, "d did not enter operator-pending with an underline")
				return
			}
			if editor.engine_revision(&h.eng) != rev {
				vim_smoke_fail(h, "d changed the revision")
				return
			}
			v.want_shape, v.want_caret, v.want_h = .Underline, true, VIM_SMOKE_UNDERLINE
			v.want_status, v.want_badge, v.want_status_text = true, true, "OP-PENDING"
			v.want_run_role, v.want_run_role_ok = .Badge, true
			v.want_status_text2, v.want_run_role2 = "d", .Pending
			vim_smoke_next(h, .Operator)

		case .Operator:
			if !vim_smoke_key(h, "\x1b", window.KEY_ESCAPE, 0) {
				vim_smoke_fail(h, "cannot create the Escape event")
				return
			}
			if m, _, _ := vim_snapshot_mode(h); m != .Normal {
				vim_smoke_fail(h, "Escape did not leave operator-pending")
				return
			}
			v.want_shape = .Block
			vim_smoke_next(h, .Escape_Operator)

		case .Escape_Operator:
			vim_remember(h)
			if !vim_smoke_key(h, "x", 7, 0) {
				vim_smoke_fail(h, "cannot create the x event")
				return
			}
			if !strings.has_prefix(editor.engine_text(&h.eng), "a😀b\n") {
				vim_smoke_fail(h, "x did not delete the typed scalar")
				return
			}
			v.want_shape = .Block
			vim_smoke_next(h, .Delete_Char)

		case .Delete_Char:
			if !vim_smoke_key(h, "u", 32, 0) || !strings.has_prefix(editor.engine_text(&h.eng), "Za😀b\n") {
				vim_smoke_fail(h, "u did not restore the deleted scalar")
				return
			}
			_, present := editor.engine_composition(&h.eng)
			if present || ime.has_marked_text(&h.sess) {
				vim_smoke_fail(h, "undo left a composition")
				return
			}
			v.want_shape = .Block
			vim_smoke_next(h, .Undo)

		case .Undo:
			if !vim_smoke_key(h, "r", window.KEY_R, FLAG_CONTROL) || !strings.has_prefix(editor.engine_text(&h.eng), "a😀b\n") {
				vim_smoke_fail(h, "Ctrl-r did not redo the deletion")
				return
			}
			v.want_shape = .Block
			vim_smoke_next(h, .Redo)

		case .Redo:
			// :w refuses in smoke without any file or pasteboard call.
			ok := vim_smoke_key(h, ":", 41, FLAG_SHIFT)
			ok = vim_smoke_key(h, "w", 13, 0) && ok
			if _, prompt, pt := vim_snapshot_mode(h); !ok || !prompt || pt != "w" {
				vim_smoke_fail(h, "the Ex prompt did not collect w")
				return
			}
			if !strings.contains(string(h.vim_seg[:h.vim_seg_len]), ":w") {
				vim_smoke_fail(h, "the prompt is not visible in the status segment")
				return
			}
			v.want_shape = .Block
			v.want_status, v.want_badge, v.want_status_text = true, false, ":w"
			vim_smoke_next(h, .Prompt_Open_W)

		case .Prompt_Open_W:
			if !vim_smoke_key(h, "\r", window.KEY_RETURN, 0) {
				vim_smoke_fail(h, "cannot create the Return event")
				return
			}
			if string(h.status[:h.status_len]) != "save disabled in smoke" || h.io_calls != 0 {
				diag(h, "smoke-vim save status=%q calls=%d", string(h.status[:h.status_len]), h.io_calls)
				vim_smoke_fail(h, ":w did not refuse in smoke")
				return
			}
			v.want_shape = .Block
			vim_smoke_next(h, .Prompt_Save)

		case .Prompt_Save:
			ok := vim_smoke_key(h, ":", 41, FLAG_SHIFT)
			ok = vim_smoke_key(h, "q", 12, 0) && ok
			ok = vim_smoke_key(h, "\r", window.KEY_RETURN, 0) && ok
			if !ok || string(h.status[:h.status_len]) != "unsupported command: :q" || h.io_calls != 0 {
				vim_smoke_fail(h, ":q did not report an explicit unsupported diagnostic")
				return
			}
			if s.phase == .Done || h.win == nil {
				vim_smoke_fail(h, ":q closed the window")
				return
			}
			v.want_shape = .Block
			vim_smoke_next(h, .Prompt_Open_Q)

		case .Prompt_Open_Q:
			if !vim_smoke_key(h, "G", 5, FLAG_SHIFT) {
				vim_smoke_fail(h, "cannot create the G event")
				return
			}
			if editor.engine_scroll_top(&h.eng) <= 0 {
				vim_smoke_fail(h, "G did not scroll the viewport")
				return
			}
			v.want_shape, v.scroll_gt = .Block, true
			v.want_status, v.want_badge, v.want_status_text = true, true, "NORMAL"
			v.want_run_role, v.want_run_role_ok = .Badge, true
			vim_smoke_next(h, .Prompt_Quit)

		case .Prompt_Quit:
			ok := vim_smoke_key(h, "g", 5, 0)
			ok = vim_smoke_key(h, "g", 5, 0) && ok
			if !ok || editor.engine_scroll_top(&h.eng) != 0 || editor.engine_selection(&h.eng).head != 0 {
				vim_smoke_fail(h, "gg did not return to the top")
				return
			}
			v.want_shape, v.scroll_0 = .Block, true
			v.want_status, v.want_badge, v.want_status_text = true, true, "NORMAL"
			v.want_run_role, v.want_run_role_ok = .Badge, true
			vim_smoke_next(h, .Goto_End)

		case .Goto_End:
			// 2g: the live count prefix must reach the bar at an equal revision.
			rev := editor.engine_revision(&h.eng)
			if !vim_smoke_key(h, "2", window.KEY_2, 0) {
				vim_smoke_fail(h, "cannot create the 2 event")
				return
			}
			snap, present := editor.engine_vim_snapshot(&h.eng)
			if !present || snap.pending != "2" || editor.engine_revision(&h.eng) != rev {
				vim_smoke_fail(h, "2 did not stage a live pending count at an equal revision")
				return
			}
			v.want_shape = .Block
			v.want_status, v.want_badge, v.want_status_text = true, true, "2"
			v.want_run_role, v.want_run_role_ok = .Pending, true
			vim_smoke_next(h, .Pending_Count)

		case .Pending_Count:
			rev := editor.engine_revision(&h.eng)
			if !vim_smoke_key(h, "g", window.KEY_G, 0) {
				vim_smoke_fail(h, "cannot create the g event")
				return
			}
			snap, present := editor.engine_vim_snapshot(&h.eng)
			if !present || snap.pending != "2g" || editor.engine_revision(&h.eng) != rev {
				vim_smoke_fail(h, "g did not extend the pending keys to 2g at an equal revision")
				return
			}
			v.want_shape = .Block
			v.want_status, v.want_badge, v.want_status_text = true, true, "2g"
			v.want_run_role, v.want_run_role_ok = .Pending, true
			vim_smoke_next(h, .Pending_Goto)

		case .Pending_Goto:
			rev := editor.engine_revision(&h.eng)
			if !vim_smoke_key(h, "g", window.KEY_G, 0) {
				vim_smoke_fail(h, "cannot create the second g event")
				return
			}
			snap, present := editor.engine_vim_snapshot(&h.eng)
			if !present || snap.pending != "" || snap.mode != .Normal || editor.engine_revision(&h.eng) != rev {
				vim_smoke_fail(h, "the second g did not complete 2g at an equal revision")
				return
			}
			v.want_shape = .Block
			v.want_status, v.want_badge, v.want_status_text, v.want_no_pending = true, true, "NORMAL", true
			v.want_run_role, v.want_run_role_ok = .Badge, true
			vim_smoke_next(h, .Count_Goto)

		case .Count_Goto:
			ok := vim_smoke_key(h, "/", window.KEY_SLASH, 0)
			for _ in 0..<4 { ok = vim_smoke_key(h, "z", window.KEY_Z, 0) && ok }
			if _, prompt, pt := vim_snapshot_mode(h); !ok || !prompt || pt != "zzzz" {
				vim_smoke_fail(h, "the search prompt did not collect zzzz")
				return
			}
			v.want_shape = .Block
			v.want_status, v.want_badge, v.want_status_text = true, false, "/zzzz"
			vim_smoke_next(h, .Search_Prompt)

		case .Search_Prompt:
			rev := editor.engine_revision(&h.eng)
			if !vim_smoke_key(h, "\r", window.KEY_RETURN, 0) {
				vim_smoke_fail(h, "cannot create the Return event")
				return
			}
			snap, present := editor.engine_vim_snapshot(&h.eng)
			if !present || snap.message != "Pattern not found: zzzz" || editor.engine_revision(&h.eng) != rev {
				vim_smoke_fail(h, "the failed search did not stage its message at an equal revision")
				return
			}
			v.want_shape = .Block
			v.want_status, v.want_badge, v.want_status_text = true, true, "Pattern not found: zzzz"
			v.want_run_role, v.want_run_role_ok = .Message, true
			vim_smoke_next(h, .Search_Failed)

		case .Search_Failed:
			if !vim_smoke_key(h, "i", 34, 0) {
				vim_smoke_fail(h, "cannot create the i event")
				return
			}
			v.want_shape = .Bar
			v.want_status, v.want_badge, v.want_status_text = true, true, "INSERT"
			v.want_run_role, v.want_run_role_ok = .Badge, true
			vim_smoke_next(h, .Goto_Start)

		case .Goto_Start:
			// Japanese composition goes through Gekko when the controller allows text.
			str := ns_string(SMOKE_MARKED)
			if str == nil {
				vim_smoke_fail(h, "cannot create the marked string")
				return
			}
			intrinsics.objc_send(
				nil,
				view_obj(h),
				"setMarkedText:selectedRange:replacementRange:",
				str,
				smoke_to_ns(ime.Range{3, 0}),
				smoke_to_ns(ime.MISSING),
			)
			ns_release(str)
			_, present := editor.engine_composition(&h.eng)
			if !present || !ime.has_marked_text(&h.sess) || !strings.has_prefix(editor.engine_text(&h.eng), SMOKE_MARKED) {
				vim_smoke_fail(h, "Japanese marked text was refused in Insert")
				return
			}
			v.want_shape = .Bar
			vim_smoke_next(h, .Insert_Japanese)

		case .Insert_Japanese:
			// A marked Escape is the input method's: Vim must stay in Insert.
			vim_smoke_key(h, "\x1b", window.KEY_ESCAPE, 0)
			if m, _, _ := vim_snapshot_mode(h); m != .Insert {
				vim_smoke_fail(h, "a marked Escape changed the Vim mode")
				return
			}
			v.want_shape = .Bar
			vim_smoke_next(h, .Mark)

		case .Mark:
			// Finish whatever the input method left, then commit natively.
			intrinsics.objc_send(nil, view_obj(h), "unmarkText")
			if ime.has_marked_text(&h.sess) {
				vim_smoke_fail(h, "the mark survived unmarkText")
				return
			}
			v.want_shape = .Bar
			vim_smoke_next(h, .Marked_Escape)

		case .Marked_Escape:
			if !vim_smoke_text(h, SMOKE_COMMIT) {
				vim_smoke_fail(h, "cannot commit the Japanese text")
				return
			}
			if !strings.contains(editor.engine_text(&h.eng), SMOKE_COMMIT) {
				vim_smoke_fail(h, "the commit was refused in Insert")
				return
			}
			v.want_shape = .Bar
			vim_smoke_next(h, .Commit)

		case .Commit:
			if !vim_smoke_key(h, "\x1b", window.KEY_ESCAPE, 0) {
				vim_smoke_fail(h, "cannot create the Escape event")
				return
			}
			m, _, _ := vim_snapshot_mode(h)
			if m != .Normal || editor.engine_cursor_shape(&h.eng) != .Block {
				vim_smoke_fail(h, "idle Escape did not return to Normal")
				return
			}
			// A stale commit must now be refused: the controller forbids text.
			before := strings.clone(editor.engine_text(&h.eng), h.allocator)
			defer delete(before, h.allocator)
			vim_smoke_text(h, "STALE")
			if editor.engine_text(&h.eng) != before || h.vim_blocked == 0 {
				vim_smoke_fail(h, "a stale native insert changed the document")
				return
			}
			v.want_shape = .Block
			v.want_status, v.want_badge, v.want_status_text = true, true, "NORMAL"
			v.want_run_role, v.want_run_role_ok = .Badge, true
			vim_smoke_next(h, .Idle_Escape)

		case .Idle_Escape:
			if h.frame_errors != 0 || h.io_calls != 0 || h.sync.dead {
				vim_smoke_fail(h, "errors, IO or a dead session at the end")
				return
			}
			snap := window.gpu_snapshot(h.win)
			if snap.failed != 0 || !snap.settled || snap.submitted == 0 {
				return // wait for the GPU to settle
			}
			// The last completed frame must carry its own recorded emission, and the
			// completed window frames must have rendered the status bar through
			// the production presenter: pages uploaded, leases retired, no readers left.
			last, lok := last_completed(h)
			if !lok || !last.meta.status_present || last.meta.status.draws != u64(last.meta.status.count) || last.meta.status.count == 0 || last.meta.status.visible == 0 || !last.meta.status.badge {
				vim_smoke_fail(h, "the last completed frame did not record a badge status emission")
				return
			}
			cs := vs.cache_stats(&h.vim_bar)
			diag(h, "smoke-vim status bar rendered: uploads=%d textures=%d cells=%d leases=%d readers=%d", cs.uploads, cs.live_textures, cs.valid_cells, cs.occupied_leases, cs.reader_bits)
			if cs.uploads == 0 || cs.live_textures == 0 || cs.valid_cells == 0 || cs.occupied_leases != 0 || cs.reader_bits != 0 {
				vim_smoke_fail(h, "completed frames did not render and retire the status bar")
				return
			}
			v.step = .Finish
			s.done = true
			s.phase = .Done
			window.request_close(h.win)

		case .Finish:
		}
	}

	VIM_SMOKE_BAR :: f64(2)
	VIM_SMOKE_UNDERLINE :: f64(2)

	_ :: msync
}
