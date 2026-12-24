#+build darwin
package emaki_drawing_window

// The self-driving native smoke run (frozen protocol, design.md). The coordinator runs it;
// no workflow launches it.
//
// Input is driven from the service timer, outside any draw, through
// window.send_synthetic_mouse to the real view. Only matching synchronous synthetic input
// is accepted (host_pointer checks window.synthetic_event). A click is Down then Up at the
// painted cell center. For each numbered phase the next action runs only after a distinct
// successful nonempty canvas completion matched that phase's final damage serial, metrics
// and state; older completions are ignored. A monotonic 15 second watchdog is armed before
// the first display and the run fails after 96 draw attempts.
//
// Phases (demo 1-8, fixture 1-9):
//   1 initial state   2 native resize to 1040x680   3 Rect, Red, Width+
//   4 Down and Drag   5 Up (one new Rect)           6 Undo   7 Redo
//   8 Select and click   9 (fixture only) Save, clean Command-S and independent reopen
// Then a controlled close (explicit scripted discard for the demo only).

import "core:fmt"
import "core:strings"
import d "../drawing"
import g "../drawing_input"
import c "../rich_codec"
import window "../../vendor/gekko/window"

SMOKE_MAX_DRAWS :: 96
SMOKE_WATCHDOG_NS :: i64(15_000_000_000)
SMOKE_FIXTURE_PATH :: ".raven/drawing-window-smoke/fixture.json"
SMOKE_RESIZE_W :: 1040.0
SMOKE_RESIZE_H :: 680.0

// The exact fixture bytes: one UTF-8 line without a trailing newline.
SMOKE_FIXTURE :: `{"format":"emaki-doc-v1","docFormat":"rich","language":null,"text":"drawing-window-smoke-v1","spans":[],"blocks":[],"elements":[],"canvases":[{"camera":{"panX":0,"panY":0,"zoom":1},"id":1,"shapes":[],"title":"Edit"},{"camera":{"panX":2,"panY":-4,"zoom":1.5},"id":2,"shapes":[],"title":"Keep"}]}`

SMOKE_START_X :: 40.0
SMOKE_START_Y :: 48.0
SMOKE_END_X :: 160.0
SMOKE_END_Y :: 112.0
SMOKE_PICK_X :: 100.0
SMOKE_PICK_Y :: 80.0

Smoke :: struct {
	phase:          int, // 1-based current phase; 0 before begin; total + 1 once finished
	total:          int,
	start_ns:       i64,
	stable_rev:     u64,
	stable_ns:      i64,
	draws:          int,
	armed:          bool, // the current phase acted and awaits its completion
	want_serial:    u64,
	want_size:      [2]f64, // zero: any size
	want_preview:   bool,
	have_last:      bool,
	last:           Frame_Meta, // newest successful nonempty canvas completion
	verified:       int,
	abandoned:      int,
	pointer_events: int, // synthetic native pointer events seen by the hook
	sent:           int, // synthetic native pointer events sent
	closing:        bool,
	failed:         bool,
	fail_phase:     int,
	fail_msg:       [160]u8,
	fail_len:       int,
	base_count:     int,
	base_ids:       [4]u64,
	added_id:       u64,
	added_a:        d.Pt,
	added_b:        d.Pt,
	saved_ok:       bool,
}

smoke_total :: proc "contextless" (h: ^Host) -> int {
	if h.kind == .Smoke_Fixture {
		return 9
	}
	return 8
}

smoke_mode_name :: proc "contextless" (h: ^Host) -> string {
	if h.kind == .Smoke_Fixture {
		return "fixture"
	}
	return "demo"
}

smoke_begin :: proc(h: ^Host) {
	h.smoke = Smoke {
		phase    = 1,
		total    = smoke_total(h),
		start_ns = now_ns(),
	}
}

smoke_fail :: proc(h: ^Host, format: string, args: ..any) {
	s := &h.smoke
	if !s.failed {
		s.failed = true
		s.fail_phase = s.phase
		msg := fmt.tprintf(format, ..args)
		n := min(len(msg), len(s.fail_msg))
		copy(s.fail_msg[:n], msg[:n])
		s.fail_len = n
	}
	fail(h, "smoke: phase %d: %s", s.phase, string(s.fail_msg[:s.fail_len]))
}

smoke_note_draw :: proc(h: ^Host) {
	s := &h.smoke
	s.draws += 1
	if s.draws > SMOKE_MAX_DRAWS && !s.closing && !s.failed {
		smoke_fail(h, "more than %d draw attempts", SMOKE_MAX_DRAWS)
	}
}

// A successful completion. Only nonempty canvas frames count; older ones are ignored.
smoke_on_complete :: proc(h: ^Host, meta: Frame_Meta) {
	s := &h.smoke
	if s.failed || s.closing || !meta.canvas {
		return
	}
	s.last = meta
	s.have_last = true
	if s.armed {
		smoke_try_complete(h)
	}
}

smoke_matches :: proc(s: ^Smoke, m: Frame_Meta) -> bool {
	if !m.canvas || m.serial < s.want_serial || m.preview != s.want_preview {
		return false
	}
	if s.want_size != ([2]f64{}) && m.size != s.want_size {
		return false
	}
	return true
}

smoke_try_complete :: proc(h: ^Host) {
	s := &h.smoke
	if !s.armed || !s.have_last || !smoke_matches(s, s.last) {
		return
	}
	s.armed = false
	s.verified += 1
	s.phase += 1
}

// Records the final damage of the phase's action and waits for its completion. A frame
// that already completed after the action (it cannot, the action runs from the tick) still
// has to match.
smoke_arm :: proc(h: ^Host, size: [2]f64, preview: bool) {
	s := &h.smoke
	s.armed = true
	s.want_serial = h.lc.demand
	s.want_size = size
	s.want_preview = preview
	// An earlier completion never satisfies a later phase because its serial is older than
	// the action's damage; phase 1, which has no action, is satisfied by the initial frame
	// when that frame already completed.
	smoke_try_complete(h)
}

send :: proc(h: ^Host, kind: window.Pointer_Kind, x, y: f64) -> bool {
	h.smoke.sent += 1
	return window.send_synthetic_mouse(h.win, kind, x, y)
}

click :: proc(h: ^Host, x, y: f64) -> bool {
	return send(h, .Down, x, y) && send(h, .Up, x, y)
}

click_ctl :: proc(h: ^Host, ctl: Ctl) -> bool {
	if !h.layout.valid || !h.layout.visible[ctl] {
		return false
	}
	x, y := cell_center(h.layout.cells[ctl])
	return click(h, x, y)
}

// Logical window coordinates of a canvas-local point.
canvas_point :: proc(h: ^Host, lx, ly: f64) -> (x, y: f64) {
	return h.layout.canvas.x + lx, h.layout.canvas.y + ly
}

history :: proc(h: ^Host) -> (undo, redo: int) {
	return d.history_depths(host_canvas(h))
}

shape_count :: proc(h: ^Host) -> int {
	return len(d.shapes(host_canvas(h)))
}

pt_eq :: proc "contextless" (a, b: d.Pt) -> bool {
	return a.x == b.x && a.y == b.y
}

// ---- the phases --------------------------------------------------------------------------

smoke_step :: proc(h: ^Host) {
	s := &h.smoke
	if !h.layout.valid || !h.layout.canvas_valid {
		smoke_fail(h, "no valid layout")
		return
	}
	doc := host_canvas(h)
	switch s.phase {
	case 1:
		want_shapes := 1 if h.kind == .Smoke_Demo else 0
		cam := doc.camera
		u, r := history(h)
		if cam != d.camera_default() {
			smoke_fail(h, "initial camera is not the identity")
			return
		}
		if doc.tool != .Pen || doc.stroke_width != 2.5 {
			smoke_fail(h, "initial tool or width differs from the default")
			return
		}
		if shape_count(h) != want_shapes || u != 0 || r != 0 {
			smoke_fail(h, "initial shapes %d history (%d,%d)", shape_count(h), u, r)
			return
		}
		s.base_count = shape_count(h)
		for sh, i in d.shapes(doc) {
			if i < len(s.base_ids) {
				s.base_ids[i] = sh.id
			}
		}
		smoke_arm(h, {h.metrics.width, h.metrics.height}, false)
	case 2:
		cur := h.metrics
		if !window.resize_content_by(h.win, SMOKE_RESIZE_W - cur.width, SMOKE_RESIZE_H - cur.height) {
			smoke_fail(h, "the native content resize was rejected")
			return
		}
		// The new metrics arrive through the resize hook; the frame must be at the new size.
		smoke_arm(h, {SMOKE_RESIZE_W, SMOKE_RESIZE_H}, false)
	case 3:
		u0, r0 := history(h)
		// Phase 2 already required a completed 1040×680 frame. A tiling
		// manager can subsequently resize again. Verify the current frame.
		if s.last.size != h.layout.size || s.last.serial < h.lc.demand || !host_bounds_match(h) {
			smoke_fail(h, "metrics or bounds did not settle after the resize")
			return
		}
		if !click_ctl(h, .Rect) || !click_ctl(h, .Red) || !click_ctl(h, .Width_Plus) {
			smoke_fail(h, "a toolbar click was rejected")
			return
		}
		u, r := history(h)
		if doc.tool != .Rect || !swatch_matches(doc.active_color, .Red) || doc.stroke_width != 3.5 || u != u0 || r != r0 {
			smoke_fail(h, "tool %v width %v history (%d,%d)", doc.tool, doc.stroke_width, u, r)
			return
		}
		smoke_arm(h, {}, false)
	case 4:
		x0, y0 := canvas_point(h, SMOKE_START_X, SMOKE_START_Y)
		x1, y1 := canvas_point(h, SMOKE_END_X, SMOKE_END_Y)
		if !send(h, .Down, x0, y0) || !send(h, .Drag, x1, y1) {
			smoke_fail(h, "the drag was rejected")
			return
		}
		st := g.state(host_ctrl(h))
		pv, has := g.preview(host_ctrl(h))
		_, is_rect := pv.kind.(d.Rect)
		if h.route != .Canvas || st.left == 0 || !has || !is_rect || shape_count(h) != s.base_count {
			smoke_fail(h, "no live capture with a Rect preview")
			return
		}
		smoke_arm(h, {}, true)
	case 5:
		x1, y1 := canvas_point(h, SMOKE_END_X, SMOKE_END_Y)
		if !send(h, .Up, x1, y1) {
			smoke_fail(h, "the release was rejected")
			return
		}
		shapes := d.shapes(doc)
		u, r := history(h)
		if h.route != .None || g.state(host_ctrl(h)).left != 0 || len(shapes) != s.base_count + 1 || u != 1 || r != 0 {
			smoke_fail(h, "release did not add exactly one shape (shapes %d history (%d,%d))", len(shapes), u, r)
			return
		}
		sh := shapes[len(shapes) - 1]
		rect, ok := sh.kind.(d.Rect)
		red := swatch_rgba(.Red)
		want_id := u64(2) if h.kind == .Smoke_Demo else u64(1)
		a := d.Pt{SMOKE_START_X, SMOKE_START_Y}
		b := d.Pt{SMOKE_END_X, SMOKE_END_Y}
		if !ok || !pt_eq(rect.a, a) || !pt_eq(rect.b, b) || sh.id != want_id || sh.stroke_width != 3.5 || sh.stroke != (d.Rgba{red[0], red[1], red[2], red[3]}) || !sh.fill.present || sh.fill.value != (d.Rgba{red[0], red[1], red[2], 0.18}) {
			smoke_fail(h, "the added shape differs from the expected Rect")
			return
		}
		if _, has := g.preview(host_ctrl(h)); has {
			smoke_fail(h, "a preview survived the release")
			return
		}
		s.added_id = sh.id
		s.added_a = rect.a
		s.added_b = rect.b
		smoke_arm(h, {}, false)
	case 6:
		if !click_ctl(h, .Undo) {
			smoke_fail(h, "the Undo click was rejected")
			return
		}
		u, r := history(h)
		if !smoke_base_shapes(h) || u != 0 || r != 1 {
			smoke_fail(h, "undo did not restore the original shapes (history (%d,%d))", u, r)
			return
		}
		smoke_arm(h, {}, false)
	case 7:
		if !click_ctl(h, .Redo) {
			smoke_fail(h, "the Redo click was rejected")
			return
		}
		shapes := d.shapes(doc)
		u, r := history(h)
		if len(shapes) != s.base_count + 1 || u != 1 || r != 0 {
			smoke_fail(h, "redo did not restore the shape (history (%d,%d))", u, r)
			return
		}
		sh := shapes[len(shapes) - 1]
		rect, ok := sh.kind.(d.Rect)
		if !ok || sh.id != s.added_id || !pt_eq(rect.a, s.added_a) || !pt_eq(rect.b, s.added_b) {
			smoke_fail(h, "redo restored different geometry")
			return
		}
		smoke_arm(h, {}, false)
	case 8:
		x, y := canvas_point(h, SMOKE_PICK_X, SMOKE_PICK_Y)
		if !click_ctl(h, .Select) || !click(h, x, y) {
			smoke_fail(h, "the selection clicks were rejected")
			return
		}
		u, r := history(h)
		if !doc.selected_id.present || doc.selected_id.value != s.added_id || u != 1 || r != 0 {
			smoke_fail(h, "selection did not pick the added shape")
			return
		}
		smoke_arm(h, {}, false)
	case 9:
		if !click_ctl(h, .Save) {
			smoke_fail(h, "the Save click was rejected")
			return
		}
		if h.lc.baseline != 2 || !h.lc.clean || status_text(h) != "saved" {
			smoke_fail(h, "Save did not verify a new clean baseline (%s)", status_text(h))
			return
		}
		// Native keys are disabled in smoke mode. Feed the real shortcut plan
		// to the host and check the on-disk identity through a fresh descriptor.
		saved := h.fs.ident
		cmd_s := plan_key(window.Key{kind = .Down, key_code = window.KEY_S, modifiers = {.Command}})
		if !host_run_intent(h, cmd_s) || status_text(h) != "nothing to save" ||
		   h.lc.baseline != 2 || !h.lc.clean || h.fs.ident != saved {
			smoke_fail(h, "a clean Command-S changed the saved file or baseline")
			return
		}
		if !smoke_reopen_ok(h) {
			smoke_fail(h, "the reopened file differs from the expectation")
			return
		}
		s.saved_ok = true
		smoke_arm(h, {}, false)
	case:
	}
}

host_bounds_match :: proc(h: ^Host) -> bool {
	b := host_ctrl(h).bounds
	want := canvas_bounds(&h.layout)
	return b.present == want.present && (!b.present || b.value == want.value)
}

smoke_base_shapes :: proc(h: ^Host) -> bool {
	shapes := d.shapes(host_canvas(h))
	if len(shapes) != h.smoke.base_count {
		return false
	}
	for sh, i in shapes {
		if i < len(h.smoke.base_ids) && sh.id != h.smoke.base_ids[i] {
			return false
		}
	}
	return true
}

// Independent reopen of the saved file: a fresh no-follow open and a decode into a separate
// owner. The first canvas holds the added Rect, the second canvas is preserved.
smoke_reopen_ok :: proc(h: ^Host) -> bool {
	fs: File_State
	fs.dirfd = -1
	defer file_state_destroy(&fs)
	data, err := file_open(&fs, h.path, h.allocator, false)
	if err != .None {
		return false
	}
	defer delete(data, h.allocator)
	if fs.ident != h.fs.ident {
		return false
	}
	env: c.Doc_Envelope
	defer c.destroy(&env)
	if e := c.decode(&env, string(data), h.allocator); e.code != .None {
		return false
	}
	v := c.view(&env)
	if len(v.canvases) != 2 || v.text != "drawing-window-smoke-v1" {
		return false
	}
	first := &v.canvases[0]
	shapes := d.shapes(first)
	if first.id != 1 || first.title != "Edit" || len(shapes) != 1 {
		return false
	}
	rect, ok := shapes[0].kind.(d.Rect)
	if !ok || !pt_eq(rect.a, h.smoke.added_a) || !pt_eq(rect.b, h.smoke.added_b) {
		return false
	}
	second := &v.canvases[1]
	cam := second.camera
	return second.id == 2 && second.title == "Keep" && len(d.shapes(second)) == 0 && cam.pan_x == 2 && cam.pan_y == -4 && cam.zoom == 1.5
}

// Requests the controlled close after the last phase.
smoke_close :: proc(h: ^Host) {
	s := &h.smoke
	s.closing = true
	// The demo is dirty and temporary: an explicit scripted discard. The fixture is clean
	// after its Save and closes without a discard.
	discard := h.kind == .Smoke_Demo
	if lc_request_close(&h.lc, discard) != .Closed {
		smoke_fail(h, "the controlled close was vetoed")
		return
	}
	host_request_close(h)
}

smoke_tick :: proc(h: ^Host) {
	s := &h.smoke
	if s.failed || s.closing {
		return
	}
	if now_ns() - s.start_ns > SMOKE_WATCHDOG_NS {
		smoke_fail(h, "timeout size=%v frame=%d/%d preview=%t/%t layout=%d route=%v", s.last.size, s.last.serial, s.want_serial, s.last.preview, s.want_preview, h.layout_rev, h.route)
		return
	}
	if s.phase > s.total {
		smoke_close(h)
		return
	}
	// A window manager may tile the newly ordered window after its first
	// frame. Let that resize settle before starting synthetic input.
	// Real resizes still cancel live captures, including during smoke.
	if s.phase == 1 || (s.phase == 3 && !s.armed) {
		now := now_ns()
		if s.stable_rev != h.layout_rev {
			s.stable_rev = h.layout_rev
			s.stable_ns = now
		}
		if !h.have_metrics || now - s.stable_ns < 500_000_000 || !s.have_last || s.last.size != h.layout.size || s.last.serial < h.lc.demand {
			return
		}
	}
	if !s.armed && h.have_metrics && h.lc.phase == .Live {
		smoke_step(h)
	}
}

// A smoke run passes only if every phase was verified, the close was the requested one, the
// GPU accounting settled and nothing leaked. Returns the completed frame count.
smoke_verdict :: proc(h: ^Host, result: window.Result) -> (ok: bool, completed: u32) {
	s := &h.smoke
	ok = true
	completed = result.gpu.completed
	complain :: proc(h: ^Host, ok: ^bool, format: string, args: ..any) {
		fmt.eprintfln("drawing-window: smoke: %s", fmt.tprintf(format, ..args))
		ok^ = false
	}
	if s.failed || s.verified != s.total || s.phase != s.total + 1 {
		complain(h, &ok, "phase %d of %d failed or did not finish after %d verified phases: %s", s.phase, s.total, s.verified, string(s.fail_msg[:s.fail_len]))
	}
	if result.reason != .Requested {
		complain(h, &ok, "closed with reason %v, want Requested", result.reason)
	}
	if !window.result_ok(result) || result.gpu.submitted != result.gpu.finished || result.gpu.finished != result.gpu.completed || int(result.gpu.completed) < s.total || result.gpu.failed != 0 {
		complain(h, &ok, "GPU accounting submitted %d finished %d completed %d failed %d", result.gpu.submitted, result.gpu.finished, result.gpu.completed, result.gpu.failed)
	}
	if h.failed || h.diag_len != 0 || h.frame_errors != 0 || h.leaked {
		complain(h, &ok, "host error: %s (frame errors %d)", diag_text(h), h.frame_errors)
	}
	if lc_occupied(&h.lc) != 0 || h.lc.created != h.lc.released || h.lc.pinned {
		complain(h, &ok, "debts outstanding: occupied %d created %d released %d", lc_occupied(&h.lc), h.lc.created, h.lc.released)
	}
	if s.pointer_events != s.sent {
		complain(h, &ok, "sent %d native pointer events, the hook saw %d", s.sent, s.pointer_events)
	}
	want_io := 0 if h.kind == .Smoke_Demo else 2
	if h.io_calls != want_io {
		complain(h, &ok, "%d file operations, want %d", h.io_calls, want_io)
	}
	if h.kind == .Smoke_Fixture && !s.saved_ok {
		complain(h, &ok, "the fixture was not saved and reopened")
	}
	return
}

smoke_success_line :: proc(h: ^Host, completed: u32) -> string {
	return fmt.tprintf("drawing-window smoke ok mode=%s phases=%d completed=%d", smoke_mode_name(h), smoke_total(h), completed)
}

// ---- fixture admission ---------------------------------------------------------------------

// Before any window: the private directory (0700), the user-owned single-link regular file
// (0600) and the exact bytes. The no-follow component walk of file_open already rejected
// aliases through symbolic links.
smoke_verify_fixture :: proc(h: ^Host, data: []u8) -> string {
	if string(data) != SMOKE_FIXTURE {
		return "the fixture bytes differ from the frozen fixture"
	}
	if h.fs.dir_ident.mode & 0o7777 != 0o700 || h.fs.dir_ident.uid != sys_geteuid() {
		return "the fixture directory is not a private (0700) directory owned by the user"
	}
	id := h.fs.ident
	if id.mode & 0o7777 != 0o600 || id.nlink != 1 || id.uid != sys_geteuid() || id.mode & S_IFMT != S_IFREG {
		return "the fixture is not a user-owned single-link regular file with mode 0600"
	}
	return ""
}

smoke_fixture_path_ok :: proc(path: string) -> bool {
	return !strings.contains(path, "..") && path == SMOKE_FIXTURE_PATH
}
