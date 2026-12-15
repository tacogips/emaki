#+build darwin
package emaki_diagram_window

// The self-driving native smoke run on an in-memory fixture. It performs no file IO.
//
// Phases verify four completed, nonempty GPU frames, each matched by its document
// generation: the initial frame (x = 40), a pointer move through (90,90) to (210,90)
// (x = 160), undo (x = 40) and redo (x = 160), with the history flags of each. The next
// action is injected from the service tick, never from inside a draw. A bounded number of
// draw attempts and a monotonic watchdog armed before the first display fail the run.

import "core:fmt"
import "core:strings"
import edit "../diagram_edit"
import window "../../vendor/gekko/window"

SMOKE_ELEMENT :: "box"
SMOKE_MAX_DRAWS :: 32
SMOKE_WATCHDOG_NS :: i64(10_000_000_000)

SMOKE_FIXTURE :: `{"k":"doc","v":1,"id":"smoke","title":"Smoke","libraries":["flowchart"]}` + "\n" + `{"k":"el","id":"box","shape":"flowchart/rect","x":40,"y":40,"w":100,"h":100,"z":"a","style":{"fill":"#ff0000"}}` + "\n"

Smoke_Phase :: enum u8 {
	Initial, // awaiting the frame of the loaded document
	Moving, // awaiting the frame after the pointer move
	Undoing,
	Redoing,
	Waiting_Reload, // libraries only: ready marker printed, no draws, awaiting a committed reload
	Reloading, // libraries only: awaiting the first frame of the reloaded catalog
	Done,
	Failed,
}

Smoke :: struct {
	phase:              Smoke_Phase,
	start_ns:           i64,
	draws:              int,
	armed:              bool, // an action is in effect and its completion is awaited
	target_gen:         u64,
	target_epoch:       u64, // libraries only: catalog epoch the reload frame must carry
	want_x:             f64,
	want_undo:          bool,
	want_redo:          bool,
	verified:           int,
	abandoned:          int,
	pointer_events:     int, // synthetic native pointer events seen by the hooks
	libs:               bool, // started with --library paths
	base_gen:           u64, // identities recorded when the ready marker was printed
	base_session_epoch: u64,
	base_catalog_epoch: u64,
}

smoke_begin :: proc(h: ^Host) {
	h.smoke = Smoke {
		phase      = .Initial,
		start_ns   = now_ns(),
		armed      = true,
		target_gen = 1,
		want_x     = 40,
		libs       = h.libs != nil,
	}
	if h.smoke.libs {
		smoke_print_meta(h, "smoke-loaded")
	}
}

// One line of the coordinator protocol: the merged IDs in byte order and the live identities.
// Streamed straight to standard output without building the line in memory.
smoke_print_meta :: proc(h: ^Host, label: string) {
	shapes := shape_defs(h)
	fmt.printf("diagram-window: %s {{\"count\":%d,\"ids\":[", label, len(shapes))
	for i in 0 ..< len(shapes) {
		if i > 0 {fmt.print(",")}
		print_json_string(shapes[i].id)
	}
	fmt.printfln(
		"],\"generation\":%d,\"session_epoch\":%d,\"catalog_epoch\":%d}}",
		h.sess.generation,
		h.binding.session_epoch,
		h.binding.catalog_epoch,
	)
}

print_json_string :: proc(s: string) {
	sb := strings.builder_make(0, len(s) + 2, context.temp_allocator)
	write_json_string(&sb, s)
	fmt.print(strings.to_string(sb))
}

// The quoted, escaped form of `s`: quote, backslash and every control byte below 0x20.
write_json_string :: proc(sb: ^strings.Builder, s: string) {
	strings.write_byte(sb, '"')
	start := 0
	for i in 0 ..< len(s) {
		ch := s[i]
		if ch >= 0x20 && ch != '"' && ch != '\\' {continue}
		if i > start {strings.write_string(sb, s[start:i])}
		switch ch {
		case '"':
			strings.write_string(sb, "\\\"")
		case '\\':
			strings.write_string(sb, "\\\\")
		case:
			fmt.sbprintf(sb, "\\u%04x", int(ch))
		}
		start = i + 1
	}
	if start < len(s) {strings.write_string(sb, s[start:])}
	strings.write_byte(sb, '"')
}

// Called inside the reload guard right after a commit, before the display request. Any valid
// changed set qualifies, including same-ID geometry changes.
smoke_on_reload :: proc(h: ^Host) {
	s := &h.smoke
	if !s.libs || s.phase == .Done || s.phase == .Failed {
		return
	}
	if s.phase != .Waiting_Reload {
		smoke_fail(h, "a library reload arrived before the ready marker (%v)", s.phase)
		return
	}
	next, ok := succ_gen(s.base_gen)
	if !host_single_authority(h) || !ok || h.sess.generation != next || h.binding.catalog_epoch <= s.base_catalog_epoch || h.binding.session_epoch != s.base_session_epoch {
		smoke_fail(h, "the reload did not keep a single authority with fresh identities")
		return
	}
	s.phase = .Reloading
	s.armed = true
	s.target_gen = h.sess.generation
	s.target_epoch = h.binding.catalog_epoch
	s.want_x = 160 // the state after redo
	s.want_undo = true
	s.want_redo = false
}

@(private = "file")
succ_gen :: proc(g: u64) -> (u64, bool) {
	if g == max(u64) {return g, false}
	return g + 1, true
}

smoke_fail :: proc(h: ^Host, format: string, args: ..any) {
	if h.smoke.phase != .Failed {
		h.smoke.phase = .Failed
	}
	msg := fmt.tprintf(format, ..args)
	fail(h, "smoke: %s", msg)
}

smoke_finished :: proc(h: ^Host) -> bool {
	return h.smoke.phase == .Done
}

smoke_note_draw :: proc(h: ^Host) {
	h.smoke.draws += 1
	if h.smoke.draws > SMOKE_MAX_DRAWS && h.smoke.phase != .Done && h.smoke.phase != .Failed {
		smoke_fail(h, "more than %d draw attempts", SMOKE_MAX_DRAWS)
	}
}

// A successful completion. Frames of an older generation are ignored (they may be overlay
// frames of the gesture). The matching frame must have been drawn, not empty.
smoke_on_complete :: proc(h: ^Host, meta: Frame_Meta) {
	s := &h.smoke
	if !s.armed || s.phase == .Done || s.phase == .Failed {
		return
	}
	if meta.gen < s.target_gen {
		return
	}
	if meta.gen > s.target_gen {
		smoke_fail(h, "frame of generation %d while waiting for %d", meta.gen, s.target_gen)
		return
	}
	if s.phase == .Reloading && meta.catalog_epoch != s.target_epoch {
		smoke_fail(h, "reload frame carries catalog epoch %d, want %d", meta.catalog_epoch, s.target_epoch)
		return
	}
	if !meta.has_box || meta.x != s.want_x || meta.can_undo != s.want_undo || meta.can_redo != s.want_redo {
		smoke_fail(h, "wrong stamp in %v: x=%v undo=%v redo=%v", s.phase, meta.x, meta.can_undo, meta.can_redo)
		return
	}
	if !meta.drawn || meta.items == 0 {
		smoke_fail(h, "the %v frame drew nothing", s.phase)
		return
	}
	s.verified += 1
	s.armed = false
}

smoke_box_x :: proc(h: ^Host) -> (x: f64, gen: u64, ok: bool) {
	snap := edit.snapshot(&h.sess)
	for el in snap.doc.elements {
		if el.id == SMOKE_ELEMENT {
			return el.x, snap.generation, true
		}
	}
	return 0, snap.generation, false
}

smoke_expect :: proc(h: ^Host, x: f64, undo, redo: bool, what: string) -> bool {
	got, gen, ok := smoke_box_x(h)
	if !ok || got != x {
		smoke_fail(h, "%s did not apply (x=%v)", what, got)
		return false
	}
	s := &h.smoke
	if gen <= s.target_gen {
		smoke_fail(h, "%s did not advance the generation", what)
		return false
	}
	s.target_gen = gen
	s.want_x = x
	s.want_undo = undo
	s.want_redo = redo
	s.armed = true
	return true
}

// Injects the next action once the previous frame was verified. Runs from the service tick.
smoke_advance :: proc(h: ^Host) {
	s := &h.smoke
	switch s.phase {
	case .Initial:
		if !window.send_synthetic_mouse(h.win, .Down, 90, 90) ||
		   !window.send_synthetic_mouse(h.win, .Drag, 210, 90) ||
		   !window.send_synthetic_mouse(h.win, .Up, 210, 90) {
			smoke_fail(h, "the synthetic pointer events were rejected")
			return
		}
		s.phase = .Moving
		_ = smoke_expect(h, 160, true, false, "move")
	case .Moving:
		s.phase = .Undoing
		_ = host_run_plan(h, command_plan(.Undo, true))
		_ = smoke_expect(h, 40, false, true, "undo")
	case .Undoing:
		s.phase = .Redoing
		_ = host_run_plan(h, command_plan(.Redo, true))
		_ = smoke_expect(h, 160, true, false, "redo")
	case .Redoing:
		if s.libs {
			// Record the identities, then tell the coordinator it may replace a file. No draw
			// is issued while waiting: the retained timer alone drives the poll.
			s.base_gen = h.sess.generation
			s.base_session_epoch = h.binding.session_epoch
			s.base_catalog_epoch = h.binding.catalog_epoch
			s.phase = .Waiting_Reload
			fmt.println("diagram-window: smoke-ready")
			return
		}
		s.phase = .Done
		host_request_close(h) // after the final completion
	case .Waiting_Reload:
	case .Reloading:
		smoke_print_meta(h, "smoke-reloaded")
		s.phase = .Done
		host_request_close(h)
	case .Done, .Failed:
	}
}

smoke_tick :: proc(h: ^Host) {
	s := &h.smoke
	if s.phase == .Done || s.phase == .Failed {
		return
	}
	if now_ns() - s.start_ns > SMOKE_WATCHDOG_NS {
		smoke_fail(h, "the 10 s watchdog expired in %v", s.phase)
		return
	}
	if !s.armed {
		smoke_advance(h)
	}
}

// A smoke run passes only if every step was verified, it closed by its own request, no file
// operation was made and every frame settled.
smoke_verdict :: proc(h: ^Host, result: window.Result) -> bool {
	ok := true
	want_verified := 4
	if h.smoke.libs {want_verified = 5}
	if h.smoke.phase != .Done || h.smoke.verified != want_verified {
		fmt.eprintfln("diagram-window: smoke did not finish (stopped in %v after %d verified frames)", h.smoke.phase, h.smoke.verified)
		ok = false
	}
	if result.reason != .Requested {
		fmt.eprintfln("diagram-window: smoke closed with reason %v", result.reason)
		ok = false
	}
	if h.io_calls != 0 || h.fs.has_path {
		fmt.eprintfln("diagram-window: smoke performed %d file operations", h.io_calls)
		ok = false
	}
	if h.smoke.pointer_events != 3 {
		fmt.eprintfln("diagram-window: smoke saw %d native pointer events, want 3", h.smoke.pointer_events)
		ok = false
	}
	if lc_occupied(&h.lc) != 0 || h.frame_errors != 0 || h.lc.created != h.lc.released {
		fmt.eprintfln("diagram-window: smoke frame accounting: occupied %d, errors %d, created %d, released %d", lc_occupied(&h.lc), h.frame_errors, h.lc.created, h.lc.released)
		ok = false
	}
	if ok {
		fmt.printfln("diagram-window: smoke passed (%d verified frames, %d draw attempts, %d abandoned)", h.smoke.verified, h.smoke.draws, h.smoke.abandoned)
	}
	return ok
}
