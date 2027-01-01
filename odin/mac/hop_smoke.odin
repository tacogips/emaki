#+build darwin
package main

// --smoke-hop: a deterministic window run of Hop in the production editor. It reuses the
// --smoke machinery (in-memory fixture, no file or pasteboard IO, one 10 s deadline, one
// step per completed frame, nonactivating window) with a distinct script. Vim stays off, so
// the run also covers the ordinary editor path.
//
// Keys reach the production view class through its real `keyDown:` with synthetic NSEvents
// sent only to the view (never posted). Pointer and wheel go through Gekko's synthetic
// mouse and scroll senders and resize through the window's own content resize. Each step
// checks the engine and controller, then waits for a newly encoded frame; the next step
// verifies that the completed frame carries the expected Hop phase, generation, label count
// and selection (frame metadata recorded at encode time).
//
// Steps: Command-J narrow and jump, Command-Shift-J then Escape, Command-Control-J prompt,
// query and Escape, Command-Control-Shift-J row-only prompt and jump, then cancellation by
// pointer, wheel and resize. The fixture bytes and revision never change.

@(require) import "core:fmt"
@(require) import "core:strings"
@(require) import "../editor"
@(require) import hop "../hop"
@(require) import window "../../vendor/gekko/window"
@(require) import hr "hop_route"

when EMAKI_SMOKE {
	HOP_SMOKE_LINES :: 60
	HOP_SMOKE_ROW :: "one two three four five six seven eight\n"

	HOP_FLAG_COMMAND :: u64(1 << 20)
	HOP_KC_J :: u16(38)

	Hop_Step :: enum u8 {
		Start,
		Word_Open,
		Word_Narrow,
		Word_Jump,
		Line_Open,
		Line_Escape,
		Char_Prompt,
		Char_Query,
		Char_Escape,
		Row_Prompt,
		Row_Jump,
		Pointer_Open,
		Pointer_Done,
		Wheel_Open,
		Wheel_Done,
		Resize_Open,
		Resize_Settle,
		Finish,
	}

	Hop_Smoke :: struct {
		start_revision: u64,
		placement_cancel: bool,
		placement_replays: int,
		stable_since_ns: i64,
		step:     Hop_Step,
		text:     string, // owned copy of the fixture
		rev:      u64,
		keys:     int, // events delivered through the wrapped keyDown:
		want:     hr.View, // the view the next completed frame must carry
		want_sel: uint, // exact caret byte when want_sel_ok
		sel_ok:   bool,
		sel0:     uint, // selection recorded before a cancellation
		rev0_m:   u64,
		live0:    uint, // visible Word targets after Command-J (more than 26)
		width0:   f64,
		height0:  f64,
	}

	hop_smoke_fixture :: proc(allocator := context.allocator) -> (string, bool) {
		text, err := strings.repeat(HOP_SMOKE_ROW, HOP_SMOKE_LINES, allocator)
		return text, err == nil
	}

	hop_smoke_destroy :: proc(h: ^Host) {
		if h.hsmoke.text != "" {
			delete(h.hsmoke.text, h.allocator)
			h.hsmoke.text = ""
		}
	}

	hop_smoke_fail :: proc(h: ^Host, what: string) {
		fail(h, "smoke-hop check failed in %v: %s", h.hsmoke.step, what)
	}

	hop_smoke_key :: proc(h: ^Host, chars: string, code: u16, flags: u64) -> bool {
		if !smoke_key_event(h, chars, code, flags) {
			return false
		}
		h.hsmoke.keys += 1
		return true
	}

	hop_smoke_next :: proc(h: ^Host, step: Hop_Step) {
		h.hsmoke.step = step
		smoke_acted(h)
	}

	// What the controller shows now becomes what the next completed frame must have drawn.
	hop_smoke_expect :: proc(h: ^Host) {
		v := &h.hsmoke
		v.want = hr.observe(&h.hop)
		sel := editor.engine_selection(&h.eng)
		v.sel_ok = sel.anchor == sel.head
		v.want_sel = sel.head
	}

	// The last completed frame must have been drawn with the state the previous step left.
	hop_check_frame :: proc(h: ^Host) -> bool {
		v := &h.hsmoke
		c, ok := last_completed(h)
		if !ok || !c.ok {
			hop_smoke_fail(h, "no completed frame for the previous action")
			return false
		}
		m := c.meta
		if m.hop_phase != v.want.phase {
			hop_smoke_fail(h, "the completed frame carries a different Hop phase")
			return false
		}
		if v.want.phase == .Choosing && (m.hop_live != v.want.live || m.hop_used != v.want.used || m.hop_live == 0) {
			hop_smoke_fail(h, "the completed frame carries a different label count or typed depth")
			return false
		}
		if m.hop_gen != h.hop_gen {
			hop_smoke_fail(h, "the completed frame is not of the newest Hop generation")
			return false
		}
		if v.sel_ok && (m.hop_sel[0] != v.want_sel || m.hop_sel[1] != v.want_sel) {
			hop_smoke_fail(h, "the completed frame carries a different selection")
			return false
		}
		if m.rev != v.rev {
			hop_smoke_fail(h, "Hop changed the document revision")
			return false
		}
		return true
	}

	// The document and revision must be exactly the fixture's at every step.
	hop_unchanged :: proc(h: ^Host) -> bool {
		v := &h.hsmoke
		return editor.engine_text(&h.eng) == v.text && editor.engine_revision(&h.eng) == v.rev
	}

	hop_phase_is :: proc(h: ^Host, want: hop.Phase) -> bool {
		return hop.controller_phase(&h.hop) == want
	}

	// Invalidate the frame witness even for a backing-scale change or when
	// the logical size returns to the previous value before a tick. smoke_ready
	// also requires retirement of every frame encoded after this callback.
	hop_smoke_resize :: proc(h: ^Host) {
		h.smoke.base_enc = h.frames_encoded
		if hop_active(h) {
			hop_smoke_interrupted(&h.hsmoke, hr.observe(&h.hop))
		}
	}

	// Only a real resize delivered while the expected controller is still
	// active can interrupt a chord. Never recover a focus loss, an unrelated
	// phase mismatch, or the deliberate resize at the end of the script.
	hop_smoke_interrupted :: proc(v: ^Hop_Smoke, current: hr.View) {
		if current.phase == .Idle || current != v.want || v.placement_replays != 0 {return}
		switch v.step {
		case .Word_Open, .Word_Narrow, .Line_Open, .Char_Prompt, .Char_Query,
		     .Row_Prompt, .Pointer_Open, .Wheel_Open, .Resize_Open:
			v.placement_cancel = true
		case .Start, .Word_Jump, .Line_Escape, .Char_Escape, .Row_Jump, .Pointer_Done,
		     .Wheel_Done, .Resize_Settle, .Finish:
		}
	}

	hop_smoke_resume :: proc(v: ^Hop_Smoke) -> bool {
		if !v.placement_cancel || v.placement_replays != 0 {return false}
		switch v.step {
		case .Word_Open, .Word_Narrow: v.step = .Start
		case .Line_Open:              v.step = .Word_Jump
		case .Char_Prompt, .Char_Query: v.step = .Line_Escape
		case .Row_Prompt:             v.step = .Char_Escape
		case .Pointer_Open:           v.step = .Row_Jump
		case .Wheel_Open:             v.step = .Pointer_Done
		case .Resize_Open:            v.step = .Wheel_Done
		case .Start, .Word_Jump, .Line_Escape, .Char_Escape, .Row_Jump, .Pointer_Done,
		     .Wheel_Done, .Resize_Settle, .Finish:
			return false
		}
		v.placement_cancel = false
		v.placement_replays += 1
		return true
	}

	hop_smoke_tick :: proc(h: ^Host) {
		v := &h.hsmoke
		s := &h.smoke
		if v.placement_cancel {
			// Verify the actual cancellation and a newly completed idle frame
			// before replaying the whole chord. Preserve selection and revision
			// expectations, the original deadline and all error counters.
			if !hop_phase_is(h, .Idle) || !hop_unchanged(h) {
				hop_smoke_fail(h, "window placement did not cancel Hop cleanly")
				return
			}
			c, ok := last_completed(h)
			if !ok || c.meta.seq < h.last_seq || c.meta.width != h.metrics.width || c.meta.height != h.metrics.height {
				return
			}
			v.want = {}
			if !hop_check_frame(h) {return}
			if !hop_smoke_resume(v) {
				hop_smoke_fail(h, "unexpected window placement interruption")
				return
			}
			fmt.eprintln("emaki: smoke-hop verified window placement cancellation, replaying from", v.step)
		}
		// The resize step races with the resize publication, so it checks its own frame below.
		if v.step != .Start && v.step != .Resize_Settle && !hop_check_frame(h) {
			return
		}
		if h.sync.dead || editor.engine_vim_enabled(&h.eng) {
			hop_smoke_fail(h, "the session died or Vim is unexpectedly enabled")
			return
		}
		if v.step != .Start && !hop_unchanged(h) {
			hop_smoke_fail(h, "the document changed")
			return
		}
		keys := hop.DEFAULT_KEYS
		switch v.step {
		case .Start:
			if !h.focus_requested || !h.have_metrics || !h.view.adapter.focused || !h.active {
				return
			}
			// AppKit and window managers may resize a new window after the first
			// drawable. A resize correctly cancels active Hop. Start synthetic
			// input only after the latest geometry has settled and been painted.
			now := now_ns()
			if v.stable_since_ns == 0 || v.start_revision != h.metrics.revision {
				v.start_revision = h.metrics.revision
				v.stable_since_ns = now
				return
			}
			if now - v.stable_since_ns < 250_000_000 {return}
			c, ok := last_completed(h)
			if !ok || !c.ok || c.meta.width != h.metrics.width || c.meta.height != h.metrics.height || c.meta.seq < h.last_seq {
				return
			}
			if v.placement_replays == 0 {
				text, cerr := strings.clone(editor.engine_text(&h.eng), h.allocator)
				if cerr != nil {
					hop_smoke_fail(h, "out of memory for the document baseline")
					return
				}
				v.text = text
				v.rev = editor.engine_revision(&h.eng)
			} else if !hop_unchanged(h) {
				hop_smoke_fail(h, "the document changed during window placement")
				return
			}
			if !hop_smoke_key(h, "j", HOP_KC_J, HOP_FLAG_COMMAND) {
				hop_smoke_fail(h, "cannot create the Command-J event")
				return
			}
			if !hop_phase_is(h, .Choosing) || hr.observe(&h.hop).live <= 26 {
				hop_smoke_fail(h, "Command-J did not show more than 26 labels")
				return
			}
			h.hsmoke.live0 = hr.observe(&h.hop).live
			hop_smoke_expect(h)
			hop_smoke_next(h, .Word_Open)

		case .Word_Open:
			// Rust labels give the first 25 ranks one key each. The last default key
			// is the shared prefix of every later rank, so plain j narrows without jumping.
			if !hop_smoke_key(h, "j", 0, 0) || !hop_phase_is(h, .Choosing) {
				hop_smoke_fail(h, "the shared prefix did not narrow")
				return
			}
			if o := hr.observe(&h.hop); o.used != 1 || o.live != h.hsmoke.live0 - 25 {
				hop_smoke_fail(h, "the narrowed frame has the wrong used count or label count")
				return
			}
			hop_smoke_expect(h)
			hop_smoke_next(h, .Word_Narrow)

		case .Word_Narrow:
			// The suffix a completes rank 25, the first target under the shared prefix.
			if len(h.hop.s.targets) <= 25 {
				hop_smoke_fail(h, "too few targets")
				return
			}
			want := h.hop.s.targets[25].byte
			if !hop_smoke_key(h, keys[:1], 0, 0) || !hop_phase_is(h, .Idle) {
				hop_smoke_fail(h, "the completed label did not end the session")
				return
			}
			sel := editor.engine_selection(&h.eng)
			if sel.anchor != uint(want) || sel.head != uint(want) {
				hop_smoke_fail(h, "the jump did not collapse the selection at the target byte")
				return
			}
			hop_smoke_expect(h)
			hop_smoke_next(h, .Word_Jump)

		case .Word_Jump:
			if !hop_smoke_key(h, "j", HOP_KC_J, HOP_FLAG_COMMAND | FLAG_SHIFT) || !hop_phase_is(h, .Choosing) {
				hop_smoke_fail(h, "Command-Shift-J did not show Line labels")
				return
			}
			hop_smoke_expect(h)
			hop_smoke_next(h, .Line_Open)

		case .Line_Open:
			v.sel0 = editor.engine_selection(&h.eng).head
			if !hop_smoke_key(h, "\x1b", window.KEY_ESCAPE, 0) || !hop_phase_is(h, .Idle) {
				hop_smoke_fail(h, "Escape did not cancel Hop")
				return
			}
			if editor.engine_selection(&h.eng).head != v.sel0 {
				hop_smoke_fail(h, "cancellation moved the selection")
				return
			}
			hop_smoke_expect(h)
			hop_smoke_next(h, .Line_Escape)

		case .Line_Escape:
			if !hop_smoke_key(h, "j", HOP_KC_J, HOP_FLAG_COMMAND | FLAG_CONTROL) || !hop_phase_is(h, .Await_Query) {
				hop_smoke_fail(h, "Command-Control-J did not wait for a character")
				return
			}
			if !strings.contains(string(h.title[:h.title_len]), hr.PROMPT_CHAR) {
				hop_smoke_fail(h, "the window title shows no pending character state")
				return
			}
			hop_smoke_expect(h)
			hop_smoke_next(h, .Char_Prompt)

		case .Char_Prompt:
			// 'o' occurs in several words per row: labels appear.
			if !hop_smoke_key(h, "o", 31, 0) || !hop_phase_is(h, .Choosing) || h.hop_seg_len != 0 {
				hop_smoke_fail(h, "the query did not show labels and clear the prompt")
				return
			}
			hop_smoke_expect(h)
			hop_smoke_next(h, .Char_Query)

		case .Char_Query:
			if !hop_smoke_key(h, "\x1b", window.KEY_ESCAPE, 0) || !hop_phase_is(h, .Idle) {
				hop_smoke_fail(h, "Escape did not cancel the labels")
				return
			}
			hop_smoke_expect(h)
			hop_smoke_next(h, .Char_Escape)

		case .Char_Escape:
			if !hop_smoke_key(h, "j", HOP_KC_J, HOP_FLAG_COMMAND | FLAG_CONTROL | FLAG_SHIFT) || !hop_phase_is(h, .Await_Query) {
				hop_smoke_fail(h, "Command-Control-Shift-J did not wait for a row character")
				return
			}
			if !strings.contains(string(h.title[:h.title_len]), hr.PROMPT_ROW) {
				hop_smoke_fail(h, "the window title shows no row-only prompt")
				return
			}
			hop_smoke_expect(h)
			hop_smoke_next(h, .Row_Prompt)

		case .Row_Prompt:
			// 'x' occurs once per row ("six"): an immediate jump on the cursor row.
			row0 := rowof(h, editor.engine_selection(&h.eng).head)
			if !hop_smoke_key(h, "x", 7, 0) || !hop_phase_is(h, .Idle) {
				hop_smoke_fail(h, "the unique row character did not jump")
				return
			}
			head := editor.engine_selection(&h.eng).head
			text := editor.engine_text(&h.eng)
			if int(head) >= len(text) || text[head] != 'x' || rowof(h, head) != row0 {
				hop_smoke_fail(h, "the row jump did not land on the x of the cursor row")
				return
			}
			hop_smoke_expect(h)
			hop_smoke_next(h, .Row_Jump)

		case .Row_Jump:
			if !hop_smoke_key(h, "j", HOP_KC_J, HOP_FLAG_COMMAND) || !hop_phase_is(h, .Choosing) {
				hop_smoke_fail(h, "Command-J did not show labels before the pointer")
				return
			}
			hop_smoke_expect(h)
			hop_smoke_next(h, .Pointer_Open)

		case .Pointer_Open:
			x, top, hh, ok := point_of_offset(h, 0)
			if !ok {
				hop_smoke_fail(h, "no geometry for the pointer")
				return
			}
			before := s.pointer_events
			y := f64(top + hh * 0.5)
			sent := window.send_synthetic_mouse(h.win, .Down, f64(x) + 0.25, y)
			sent = window.send_synthetic_mouse(h.win, .Up, f64(x) + 0.25, y) && sent
			if !sent || s.pointer_events - before < 2 || !hop_phase_is(h, .Idle) {
				hop_smoke_fail(h, "the pointer did not cancel Hop")
				return
			}
			hop_smoke_expect(h)
			hop_smoke_next(h, .Pointer_Done)

		case .Pointer_Done:
			if !hop_smoke_key(h, "j", HOP_KC_J, HOP_FLAG_COMMAND) || !hop_phase_is(h, .Choosing) {
				hop_smoke_fail(h, "Command-J did not show labels before the wheel")
				return
			}
			hop_smoke_expect(h)
			hop_smoke_next(h, .Wheel_Open)

		case .Wheel_Open:
			s.seen = {}
			_, sent := window.send_synthetic_scroll(h.win, -3, 0)
			if !sent || !s.seen.seen || !hop_phase_is(h, .Idle) {
				hop_smoke_fail(h, "the wheel did not cancel Hop")
				return
			}
			hop_smoke_expect(h)
			hop_smoke_next(h, .Wheel_Done)

		case .Wheel_Done:
			if !hop_smoke_key(h, "j", HOP_KC_J, HOP_FLAG_COMMAND) || !hop_phase_is(h, .Choosing) {
				hop_smoke_fail(h, "Command-J did not show labels before the resize")
				return
			}
			hop_smoke_expect(h)
			hop_smoke_next(h, .Resize_Open)

		case .Resize_Open:
			v.width0, v.height0, v.rev0_m = h.metrics.width, h.metrics.height, h.metrics.revision
			// AppKit may deliver host_resize synchronously inside resize_content_by.
			v.step = .Resize_Settle
			if !window.resize_content_by(h.win, 40, 24) {
				hop_smoke_fail(h, "the window refused to resize")
				return
			}
			smoke_acted(h)

		case .Resize_Settle:
			if h.metrics.revision == v.rev0_m || h.metrics.width == v.width0 || h.metrics.height == v.height0 {
				return // wait for the resize to publish new dimensions
			}
			if !hop_phase_is(h, .Idle) {
				hop_smoke_fail(h, "the resize did not cancel Hop")
				return
			}
			hop_smoke_expect(h)
			c, ok := last_completed(h)
			if !ok || !c.ok || c.meta.width != h.metrics.width || c.meta.height != h.metrics.height || c.meta.seq < h.last_seq || c.meta.hop_phase != .Idle {
				return // the frame at the new size has not completed yet
			}
			snap := window.gpu_snapshot(h.win)
			if snap.failed != 0 {
				hop_smoke_fail(h, "a GPU command buffer failed")
				return
			}
			if !snap.settled || snap.submitted == 0 || snap.submitted < h.last_seq {
				return
			}
			if h.frame_errors != 0 || h.io_calls != 0 || h.sync.dead {
				hop_smoke_fail(h, "errors, IO or a dead session at the end")
				return
			}
			if h.hop.outstanding != h.pending_frames {
				hop_smoke_fail(h, "controller outstanding frames differ from the host pending count")
				return
			}
			v.step = .Finish
			s.done = true
			s.phase = .Done
			window.request_close(h.win)

		case .Finish:
		}
	}

	rowof :: proc(h: ^Host, off: uint) -> uint {
		n := uint(0)
		text := editor.engine_text(&h.eng)
		for i in 0 ..< min(int(off), len(text)) {
			if text[i] == '\n' {
				n += 1
			}
		}
		return n
	}

	// The Hop script's own terminal step and counters.
	hop_smoke_verdict :: proc(h: ^Host) -> bool {
		ok := true
		st := h.hop_stats
		if h.hsmoke.step != .Finish || h.hsmoke.keys == 0 {
			fmt.eprintfln("emaki: smoke-hop script stopped at %v after %d keys", h.hsmoke.step, h.hsmoke.keys)
			ok = false
		}
		extra := h.hsmoke.placement_replays
		if extra > 1 || st.starts != 7 + extra || st.jumps != 2 || st.cancels != 5 + extra || st.errors != 0 || st.blocked != 0 {
			fmt.eprintfln(
				"emaki: smoke-hop counters: starts %d jumps %d cancels %d errors %d blocked %d",
				st.starts,
				st.jumps,
				st.cancels,
				st.errors,
				st.blocked,
			)
			ok = false
		}
		return ok
	}
}
