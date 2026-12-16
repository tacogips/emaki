#+build darwin
package main

// Finite --smoke run. It uses fixed in-memory data, the Fake_Runner and the memory
// clipboard only: no process is created, no command from a file, argument or the
// environment is read, and the real pasteboard is never touched. Synthetic events go
// only to this application's own view (Gekko synthetic input).
//
// Stages (each advances from the 50 ms timer once the previous step is observed in a
// committed, settled frame):
//   1 first settled frame
//   2 focus, IME edit (ASCII, then a Japanese conversion through ime mark/commit)
//   3 navigation: Esc, gg, copy/select-all through the memory clipboard, i
//   4 Hop: f, labels visible, the first label's keys, a jump
//   5 resize by a known amount and a distinct resize callback
//   6 synthetic pointer drag and wheel
//   7 one explicit Return delivery -> fake runner -> completion; a duplicate delivery
//     of the same native event does nothing
//   8 final settled frame, then a native close (one close hook, settled GPU)
// Exit status 0 means every step was observed. A timeout (20 s), a missing callback, a
// failed check or a GPU error exits 1.

import "core:fmt"
import "core:strings"
import "core:time"
import "../../hop"
import "../../../vendor/gekko/ime"
import window "../../../vendor/gekko/window"
import AK "vendor:darwin/AppKit"
import tp "../process"
import tv "../view"
import term ".."

SMOKE_DEADLINE :: 20 * time.Second
PROCESS_DEADLINE :: 35 * time.Second
SMOKE_CWD :: "/smoke/project"
SMOKE_HOME :: "/smoke"
RESIZE_DW :: 120.0
RESIZE_DH :: 80.0

Smoke_Stage :: enum u8 {
	First_Frame,
	Retry,
	Pin_Retry,
	Edit,
	Navigate,
	Hop,
	Resize,
	Pointer,
	Submit,
	Await_Result,
	Final_Frame,
	Closing,
}

Smoke :: struct {
	stage:             Smoke_Stage,
	retry_ticks:       int,
	pin_wake:          bool,
	started:           time.Time,
	armed:             bool,
	failed:            bool,
	focus_from_window: bool,
	target_w:          f64,
	target_h:          f64,
	resizes_before:    int,
	resize_request:    time.Time,
	resize_match:      window.Metrics,
	resize_seq:        u32,
	resize_retries:    int,
	frames_mark:       int,
	label_code:        [8]rune,
	label_len:         int,
	label_target:      uint,
	label_retries:     int,
	label_resizes:     int,
	event_a:           int, // address identifies the synthetic Return event
	edit_text:         string,
}

smoke_respond :: proc(user: rawptr, key: tp.Key, command, cwd, path: string) -> tp.Fake_Response {
	return tp.Fake_Response{stdout = "fake output\n", stderr = "fake warning\n"}
}

smoke_fail :: proc(h: ^Host, msg: string) {
	fmt.eprintln("terminal smoke:", msg)
	h.smoke.failed = true
	if h.win != nil {
		window.request_close(h.win)
	}
}

@(private = "file")
check :: proc(h: ^Host, ok: bool, msg: string) -> bool {
	if !ok {
		smoke_fail(h, msg)
	}
	return ok
}

@(private = "file")
settled :: proc(h: ^Host) -> bool {
	snap := window.gpu_snapshot(h.win)
	return h.frames >= 1 && snap.settled && snap.submitted > 0 && h.last_seq == snap.submitted
}

// A frame drawn after `mark` frames, committed and settled.
@(private = "file")
fresh_settled :: proc(h: ^Host, mark: int) -> bool {
	return h.frames > mark && settled(h)
}

@(private = "file")
press :: proc(h: ^Host, code: u16, text: string, mods: window.Modifiers = {}) -> Disposition {
	ev := Key_Input {
		key_code  = code,
		modifiers = mods,
		chars     = text,
		typed     = text,
		timestamp = f64(h.stats.deliveries) + 1000 + f64(h.frames), // never reused for different events
		identity  = &h.smoke,
	}
	return host_key_input(h, ev)
}

smoke_step :: proc(h: ^Host) {
	sm := &h.smoke
	if h.win == nil || sm.failed || sm.stage == .Closing {
		return
	}
	if !sm.armed {
		sm.armed = true
		sm.started = time.now()
	}
	if time.since(sm.started) > SMOKE_DEADLINE {
		snap := window.gpu_snapshot(h.win)
		smoke_fail(h, fmt.tprintf("timeout in stage %v (frames=%d resizes=%d submitted=%d finished=%d)", sm.stage, h.frames, h.resizes, snap.submitted, snap.finished))
		return
	}
	if snap := window.gpu_snapshot(h.win); snap.failed > 0 {
		smoke_fail(h, "GPU command buffer failed")
		return
	}
	s := &h.sess
	switch sm.stage {
	case .First_Frame:
		if h.frames == 0 {
			window.request_display(h.win)
		}
		if _, ok := window.current_metrics(h.win); !ok || !settled(h) {
			return
		}
		fmt.println("smoke: initial frame committed and settled")
		sm.stage = .Retry
		sm.frames_mark = h.frames
		window.request_display(h.win)

	case .Retry:
		if sm.retry_ticks < 2 || h.frames <= sm.frames_mark || !settled(h) {return}
		if !check(h, !h.view.pending_retry && h.view.deferrals == 0 && h.view.failure == .None,
		          "successful retry retained its deferral budget") {return}
		fmt.println("smoke: two zero-pin allocation deferrals recovered through the timer")
		// Simulate a backing scale change once every old owner is settled.
		sm.stage = .Pin_Retry
		sm.frames_mark = h.frames
		h.view.retire_cap = 1
		for _, label in h.view.labels {label.scale = {}}
		window.request_display(h.win)

	case .Pin_Retry:
		if h.frames <= sm.frames_mark || !settled(h) {return}
		h.view.retire_cap = 0
		if !check(h, sm.pin_wake && !h.view.pending_retry && h.view.deferrals == 0 &&
		          h.view.failure == .None, "cap-one retry missed the timer or did not reset") {return}
		fmt.println("smoke: cap-one retirement recovered after collection")
		sm.stage = .Edit

	case .Edit:
		host_focus(h, true)
		if !check(h, term.session_focused(s), "focus was not granted") {return}
		if !check(h, tv.view_proj_ensure(&h.view), "the input projection did not synchronize") {return}
		sess := tv.view_ime_session(&h.view)
		if !check(h, ime.insert_text(sess, "echo ", ime.MISSING) == .None, "ASCII commit failed") {return}
		// A Japanese conversion: provisional text first, then one commit.
		if !check(h, ime.mark_text(sess, "にほん", ime.Range{3, 0}, ime.MISSING) == .None, "mark failed") {return}
		if !check(h, term.session_owner(s) == .Composing, "composition did not take the input owner") {return}
		if !check(h, term.session_input(s) == "echo ", "the core changed during composition") {return}
		if !check(h, ime.insert_text(sess, "日本", ime.MISSING) == .None, "conversion commit failed") {return}
		host_after(h)
		if !check(h, term.session_input(s) == "echo 日本", fmt.tprintf("input is %q", term.session_input(s))) {return}
		if !check(h, term.session_owner(s) == .Ordinary, "the composition owner was not released") {return}
		sm.frames_mark = h.frames
		fmt.println("smoke: focus and Japanese IME edit applied")
		sm.stage = .Navigate

	case .Navigate:
		if !fresh_settled(h, sm.frames_mark) {
			return
		}
		if !check(h, press(h, KEY_ESCAPE, "") == .Consumed && term.session_mode(s) == .Normal, "Escape did not enter Normal") {return}
		press(h, 0, "g")
		press(h, 0, "g")
		if !check(h, term.session_selection(s).head == 0, "gg did not reach the top") {return}
		host_command(h, .Select_All)
		if !check(h, host_command(h, .Copy) || h.stats.copies == 1, "copy did not reach the clipboard") {return}
		if !check(h, h.mem.data == term.session_text(s), "the clipboard does not hold the exact plain bytes") {return}
		press(h, 0, "i")
		if !check(h, term.session_mode(s) == .Insert && term.session_selection(s).head >= term.session_prompt_start(s), "i did not snap to the input") {return}
		sm.frames_mark = h.frames
		window.request_display(h.win)
		fmt.println("smoke: navigation, select-all and copy observed")
		sm.stage = .Hop

	case .Hop:
		if !fresh_settled(h, sm.frames_mark) {
			return
		}
		press(h, KEY_ESCAPE, "")
		press(h, 0, "f")
		if !check(h, h.view.hop_active && term.session_owner(s) == .Hop, "f did not start a Hop capture") {return}
		n := tv.view_hop_count(&h.view)
		if !check(h, n > 0, "Hop produced no labels") {return}
		code := hop.session_code(&h.view.hop, 0)
		target, found := hop.session_target(&h.view.hop, 0)
		if !check(h, found && len(code) > 0 && len(code) <= len(sm.label_code), "invalid first Hop target") {return}
		sm.label_target = target.byte
		sm.label_resizes = h.resizes
		sm.label_len = len(code)
		copy(sm.label_code[:], code[:sm.label_len])
		sm.frames_mark = h.frames
		window.request_display(h.win)
		sm.stage = .Resize
		fmt.printfln("smoke: Hop is showing %d labels", n)

	case .Resize:
		if !fresh_settled(h, sm.frames_mark) {
			return // a frame with the labels must be committed first
		}
		if sm.target_w == 0 {
			// AppKit may retile the window after the label frame was submitted.
			// Never type the old suffix into a new or cancelled capture.
			v := &h.view
			changed := v.hop_size != [2]f64{v.m.width, v.m.height} || v.hop_scale != v.scale
			if changed && h.resizes > sm.label_resizes {
				if !check(h, !v.hop_active && term.session_owner(s) == .Ordinary &&
				             term.session_selection(s) == v.hop_selection && h.stats.jumps == 0,
				             "resize did not revoke the old Hop capture") {return}
				if !check(h, sm.label_retries < 3, "unstable Hop geometry") {return}
				sm.label_retries += 1
				sm.frames_mark = h.frames
				sm.stage = .Hop
				window.request_display(h.win)
				return
			}
			if !check(h, tv.view_hop_check(v), "Hop lost its presented labels") {return}
			// Finish the capture through its first label, then resize.
			for r in sm.label_code[:sm.label_len] {
				buf: [4]u8
				text := string(buf[:encode_rune(r, &buf)])
				press(h, 0, text)
			}
			if !check(h, !h.view.hop_active && term.session_owner(s) == .Ordinary && h.stats.jumps == 1 &&
			             term.session_selection(s).head == sm.label_target &&
			             term.session_selection(s).anchor == sm.label_target, "the label did not reach its target") {return}
			m, ok := window.current_metrics(h.win)
			if !check(h, ok, "no metrics") {return}
			sm.target_w, sm.target_h = m.width + RESIZE_DW, m.height + RESIZE_DH
			sm.resizes_before = h.resizes
			sm.resize_request = time.now()
			if !check(h, window.resize_content_by(h.win, RESIZE_DW, RESIZE_DH), "could not change the content size") {return}
			return
		}
		// A window manager may restore the previous bounds before this tick.
		// Require a matching resize callback and an actual settled frame of that size.
		r := sm.resize_match
		if sm.resize_seq == 0 {
			if time.since(sm.resize_request) >= 500 * time.Millisecond && sm.resize_retries < 4 {
				m, ok := window.current_metrics(h.win)
				if !check(h, ok, "lost window metrics") {return}
				sm.resize_request = time.now()
				sm.resize_retries += 1
				if abs(m.width - sm.target_w) < 0.5 && abs(m.height - sm.target_h) < 0.5 {
					window.request_display(h.win)
					return
				}
				sm.target_w, sm.target_h = m.width - 40, m.height - 30
				sm.resizes_before = h.resizes
				sm.resize_match = {}
				if !check(h, window.resize_content_by(h.win, -40, -30), "resize retry failed") {return}
			}
			return
		}
		if !settled(h) || window.gpu_snapshot(h.win).finished < sm.resize_seq {return}
		if !check(h, r.pixel_w > 0 && r.pixel_h > 0 && r.scale > 0, "resize reported nonpositive pixels") {return}
		sm.frames_mark = h.frames
		window.request_display(h.win)
		fmt.printfln("smoke: resized to %.1f x %.1f points and redrawn", r.width, r.height)
		sm.stage = .Pointer

	case .Pointer:
		if !fresh_settled(h, sm.frames_mark) {
			return
		}
		steps := [?]struct {
			kind: window.Pointer_Kind,
			x, y: f64,
		}{{.Move, 40, 80}, {.Down, 40, 80}, {.Drag, 220, 80}, {.Up, 220, 80}}
		for st in steps {
			if !check(h, window.send_synthetic_mouse(h.win, st.kind, st.x, st.y), "could not send a pointer event") {return}
		}
		if !check(h, len(term.session_selected_text(s)) > 0, "the drag selected nothing") {return}
		before := h.scrolls
		native, ok := window.send_synthetic_scroll(h.win, -37, 23)
		if !check(h, ok && h.scrolls == before + 1, "the scroll callback was not delivered once") {return}
		if !check(h, h.last_scroll.dy == native.dy && h.last_scroll.dx == native.dx, "scroll deltas differ from the native event") {return}
		press(h, KEY_ESCAPE, "")
		press(h, 0, "i")
		sm.frames_mark = h.frames
		window.request_display(h.win)
		fmt.println("smoke: pointer drag and wheel verified")
		sm.stage = .Submit

	case .Submit:
		if !fresh_settled(h, sm.frames_mark) {
			return
		}
		if !check(h, term.session_mode(s) == .Insert && term.session_input(s) == "echo 日本", "the draft was not preserved") {return}
		ev := Key_Input {
			key_code  = KEY_RETURN,
			timestamp = 5000,
			identity  = &sm.event_a,
		}
		st, minted := host_return(h, ev)
		if !check(h, st == .Dispatched && minted, "one explicit Return did not dispatch") {return}
		// The same native event delivered again authorizes nothing.
		st2, minted2 := host_return(h, ev)
		if !check(h, st2 == .Rejected_Delivery && !minted2, "a duplicate delivery was not rejected") {return}
		if !check(h, h.stats.deliveries == 1 && h.stats.dispatched == 1 && h.fake.starts == 1, "dispatch count is not one") {return}
		if !check(h, len(h.fake.calls) == 1 && h.fake.calls[0].command == "echo 日本" && h.fake.calls[0].cwd == SMOKE_CWD, "the runner saw another command or directory") {return}
		sm.stage = .Await_Result

	case .Await_Result:
		if h.stats.applied < 1 || term.session_phase(s) != .Ready {
			return
		}
		if !check(h, strings.contains(term.session_text(s), "fake output"), "the fake result was not appended") {return}
		if !check(h, h.stats.dispatched == 1 && h.runner.ctx == &h.fake, "something other than the fake runner ran") {return}
		sm.frames_mark = h.frames
		window.request_display(h.win)
		sm.stage = .Final_Frame

	case .Final_Frame:
		if !fresh_settled(h, sm.frames_mark) {
			return
		}
		fmt.println("smoke: completion reflected in a committed, settled frame; closing")
		sm.stage = .Closing // before closing the native window
		native: ^AK.Window = window.native_window(h.win)
		native->close() // windowWillClose stops the loop
	case .Closing:
	}
}

@(private = "file")
encode_rune :: proc(r: rune, buf: ^[4]u8) -> int {
	// ASCII and BMP label digits only (the Hop alphabet is ASCII).
	buf[0] = u8(r)
	return 1
}
