#+build darwin
package main

// --smoke: a self-driving check of the real window, view, text client and renderer.
// It uses an in-memory fixture and synthetic events delivered to its own view only; it
// performs no disk or pasteboard access (the file and clipboard commands are gated off in
// smoke mode and `io_calls` must stay zero). Every step waits for a frame encoded after
// the step to complete on the GPU before the next one runs, under one 10 s monotonic
// deadline for the whole run. The timer drives the phases; the final phase closes the
// window.
//
// The fixture's first line is "a😀b". Native text input goes through the real class
// methods (`setMarkedText:...`, `insertText:...`, `undo:`, `redo:`) on the view.

@(require) import "base:intrinsics"
@(require) import "core:strings"
@(require) import NS "core:sys/darwin/Foundation"
@(require) import "../editor"
@(require) import ui "../../vendor/gekko/ui"
@(require) import ime "../../vendor/gekko/ime"
@(require) import window "../../vendor/gekko/window"

when EMAKI_SMOKE {
	SMOKE_DEADLINE_NS :: i64(10_000_000_000)
	SMOKE_MARKED :: "にほん"
	SMOKE_COMMIT :: "日本"
	SMOKE_LINES :: 120

	Scroll_Seen :: struct {
		dx, dy:  f64,
		precise: bool,
		seen:    bool,
	}

	Smoke_Phase :: enum u8 {
		Idle,
		First_Frame,
		Select,
		Caret,
		Mark,
		Commit,
		Undo,
		Redo,
		Wheel,
		Synthetic_Scroll,
		Resize,
		Settle,
		Done,
	}

	Smoke :: struct {
		phase:          Smoke_Phase,
		deadline_ns:    i64,
		base_enc:       int, // frames_encoded when the last action ran
		before:         string, // owned clone of the text before undo
		pointer_events: int,
		abandoned:      int,
		deferred_seq:   u32,
		injecting:      bool,
		seen:           Scroll_Seen,
		width0:         f64,
		height0:        f64,
		rev0:           u64,
		acted:          bool,
		done:           bool,
		steps:          int,
	}

	// In-memory fixture: "a😀b" (the emoji is 4 bytes, 2 UTF-16 units) then numbered lines,
	// enough to scroll.
	smoke_fixture :: proc(allocator := context.allocator) -> (string, bool) {
		// The exact size first: one request, released with the size it was made with.
		size := len(SMOKE_FIRST)
		for i in 1 ..< SMOKE_LINES {
			digits := 1
			for n := i; n >= 10; n /= 10 {
				digits += 1
			}
			size += len(SMOKE_PREFIX) + digits + len(SMOKE_SUFFIX)
		}
		buffer, err := make([]u8, size, allocator)
		if err != nil {
			return "", false
		}
		sb := strings.builder_from_bytes(buffer)
		strings.write_string(&sb, SMOKE_FIRST)
		for i in 1 ..< SMOKE_LINES {
			strings.write_string(&sb, SMOKE_PREFIX)
			strings.write_int(&sb, i)
			strings.write_string(&sb, SMOKE_SUFFIX)
		}
		if strings.builder_len(sb) != size {
			delete(buffer, allocator)
			return "", false
		}
		return string(buffer), true
	}

	@(private = "file")
	SMOKE_FIRST :: "a😀b\n"
	@(private = "file")
	SMOKE_PREFIX :: "line "
	@(private = "file")
	SMOKE_SUFFIX :: " of the fixture\n"

	smoke_begin :: proc(h: ^Host) {
		h.smoke.deadline_ns = now_ns() + SMOKE_DEADLINE_NS
		h.smoke.phase = .First_Frame
	}

	smoke_destroy :: proc(h: ^Host) {
		if h.smoke.before != "" {
			delete(h.smoke.before, h.allocator)
			h.smoke.before = ""
		}
		vim_smoke_destroy(h)
		hop_smoke_destroy(h)
	}

	smoke_fail :: proc(h: ^Host, what: string) {
		fail(h, "smoke check failed in %v: %s", h.smoke.phase, what)
	}

	// A step may run once a frame encoded after the previous action completed and nothing
	// is in flight.
	smoke_ready :: proc(h: ^Host) -> bool {
		s := &h.smoke
		return h.frames_encoded > s.base_enc && h.pending_frames == 0 && !h.deferred_damage && h.view.committed
	}

	// Marks the action as done; the next step waits for a fresh completed frame.
	smoke_acted :: proc(h: ^Host) {
		h.smoke.base_enc = h.frames_encoded
		h.smoke.steps += 1
		request_damage(h)
	}

	smoke_next :: proc(h: ^Host, p: Smoke_Phase) {
		h.smoke.phase = p
	}

	last_completed :: proc(h: ^Host) -> (c: Completed, ok: bool) {
		if h.completed_n == 0 {
			return {}, false
		}
		return h.completed[(h.completed_n - 1) % COMPLETED_RING], true
	}

	view_obj :: proc(h: ^Host) -> ^NS.Object {
		return (^NS.Object)(h.native.view)
	}

	smoke_tick :: proc(h: ^Host) {
		s := &h.smoke
		if h.failed || s.phase == .Idle || s.phase == .Done {
			return
		}
		if now_ns() > s.deadline_ns {
			smoke_fail(h, "the 10 second deadline expired")
			return
		}
		if !smoke_ready(h) {
			return
		}
		if h.smoke_vim {
			vim_smoke_tick(h) // the --smoke-vim script replaces the phases below
			return
		}
		if h.smoke_hop {
			hop_smoke_tick(h) // the --smoke-hop script replaces the phases below
			return
		}
		view := view_obj(h)
		switch s.phase {
		case .Idle, .Done:
		case .First_Frame:
			if !h.focus_requested || !h.have_metrics {
				return
			}
			if ime.has_marked_text(&h.sess) || h.sync.dead {
				smoke_fail(h, "text client not idle at start")
				return
			}
			s.width0 = h.metrics.width
			smoke_next(h, .Select)
			smoke_acted(h) // re-evaluate after one more frame so geometry is settled

		case .Select:
			// Measured stops at the emoji boundaries (bytes 1 and 5), driven from the left
			// half of each neighbouring glyph so the hit resolves to exactly that boundary.
			x1, top, hh, ok1 := point_of_offset(h, 1)
			x5, _, _, ok5 := point_of_offset(h, 5)
			if !ok1 || !ok5 || !(x5 > x1) {
				smoke_fail(h, "no geometry for the emoji boundaries")
				return
			}
			y := f64(top + hh * 0.5)
			before := s.pointer_events
			ok := window.send_synthetic_mouse(h.win, .Down, f64(x1) + 0.25, y)
			ok = window.send_synthetic_mouse(h.win, .Drag, f64(x5) + 0.25, y) && ok
			ok = window.send_synthetic_mouse(h.win, .Up, f64(x5) + 0.25, y) && ok
			sel := editor.engine_selection(&h.eng)
			if !ok || s.pointer_events - before < 3 || sel.anchor != 1 || sel.head != 5 {
				smoke_fail(h, "synthetic drag did not select the emoji [1,5)")
				return
			}
			if h.view.adapter.dragging || ui.window_capture(&h.scene) != ui.NO_ID {
				smoke_fail(h, "pointer capture was not released after the synthetic Up")
				return
			}
			smoke_next(h, .Caret)
			smoke_acted(h)

		case .Caret:
			// The selection must be in a completed frame and metalview must really have
			// emitted a nonempty clipped selection quad for it.
			if c, ok := last_completed(h); !ok || !c.meta.sel_quad || !c.ok {
				smoke_fail(h, "the selection was not part of a completed frame")
				return
			}
			if !selection_quad_emitted(h) {
				smoke_fail(h, "metalview emitted no nonempty clipped selection quad")
				return
			}
			smoke_next(h, .Mark)
			smoke_acted(h)

		case .Mark:
			str := ns_string(SMOKE_MARKED)
			if str == nil {
				smoke_fail(h, "cannot create the marked string")
				return
			}
			intrinsics.objc_send(
				nil,
				view,
				"setMarkedText:selectedRange:replacementRange:",
				str,
				smoke_to_ns(ime.Range{3, 0}),
				smoke_to_ns(ime.MISSING),
			)
			ns_release(str)
			marked := smoke_from_ns(intrinsics.objc_send(NS._NSRange, view, "markedRange"))
			selr := smoke_from_ns(intrinsics.objc_send(NS._NSRange, view, "selectedRange"))
			has := intrinsics.objc_send(bool, view, "hasMarkedText")
			comp, present := editor.engine_composition(&h.eng)
			after := editor.engine_text(&h.eng)
			if !has || marked != (ime.Range{1, 3}) || selr != (ime.Range{4, 0}) {
				smoke_fail(h, "marked or selected range is wrong")
				return
			}
			if !strings.has_prefix(after, "a" + SMOKE_MARKED + "b\n") || !present || comp.from != 1 || comp.to != 10 {
				smoke_fail(h, "the engine does not hold the marked text [1,10)")
				return
			}
			rect := intrinsics.objc_send(
				NS.Rect,
				view,
				"firstRectForCharacterRange:actualRange:",
				smoke_to_ns(ime.Range{1, 3}),
				(^NS._NSRange)(nil),
			)
			if !(rect.size.width > 0) || !(rect.size.height > 0) || !finite64(f64(rect.origin.x)) || !finite64(f64(rect.origin.y)) {
				smoke_fail(h, "no candidate rectangle for the marked text")
				return
			}
			sub := intrinsics.objc_send(
				rawptr,
				view,
				"attributedSubstringForProposedRange:actualRange:",
				smoke_to_ns(ime.Range{1, 3}),
				(^NS._NSRange)(nil),
			)
			if sub == nil {
				smoke_fail(h, "no attributed substring for the marked text")
				return
			}
			plain := intrinsics.objc_send(^NS.String, (^NS.Object)(sub), "string")
			if plain == nil || plain->odinString() != SMOKE_MARKED {
				smoke_fail(h, "the substring for the marked range is not にほん")
				return
			}
			smoke_next(h, .Commit)
			smoke_acted(h)

		case .Commit:
			if c, ok := last_completed(h); !ok || !c.meta.marked || !c.ok {
				smoke_fail(h, "the composition was not part of a completed frame")
				return
			}
			str := ns_string(SMOKE_COMMIT)
			if str == nil {
				smoke_fail(h, "cannot create the commit string")
				return
			}
			intrinsics.objc_send(nil, view, "insertText:replacementRange:", str, smoke_to_ns(ime.MISSING))
			ns_release(str)
			after := editor.engine_text(&h.eng)
			sel := editor.engine_selection(&h.eng)
			_, present := editor.engine_composition(&h.eng)
			if ime.has_marked_text(&h.sess) || present || !strings.has_prefix(after, "a" + SMOKE_COMMIT + "b\n") || sel.anchor != 7 || sel.head != 7 {
				smoke_fail(h, "the commit did not produce a日本b with the caret at 7")
				return
			}
			s.before = strings.clone(after, h.allocator)
			smoke_next(h, .Undo)
			smoke_acted(h)

		case .Undo:
			intrinsics.objc_send(nil, view, "undo:", (^NS.Object)(nil))
			after := editor.engine_text(&h.eng)
			_, present := editor.engine_composition(&h.eng)
			if !strings.has_prefix(after, "a" + SMOKE_MARKED + "b\n") || h.sync.dead || present || ime.has_marked_text(&h.sess) {
				smoke_fail(h, "undo did not restore aにほんb in an idle session")
				return
			}
			smoke_next(h, .Redo)
			smoke_acted(h)

		case .Redo:
			intrinsics.objc_send(nil, view, "redo:", (^NS.Object)(nil))
			after := editor.engine_text(&h.eng)
			_, present := editor.engine_composition(&h.eng)
			if after != s.before || h.sync.dead || present || ime.has_marked_text(&h.sess) {
				smoke_fail(h, "redo did not restore a日本b in an idle session")
				return
			}
			smoke_next(h, .Wheel)
			smoke_acted(h)

		case .Wheel:
			c := h.view.content
			top0 := editor.engine_scroll_top(&h.eng)
			s.injecting = true
			host_scroll(h.win, h, window.Scroll{x = f64(c.left) + 50, y = f64(c.top) + 50, dx = 0, dy = -60, precise = true})
			s.injecting = false
			if !(editor.engine_scroll_top(&h.eng) > top0) {
				smoke_fail(h, "the in-content wheel did not scroll")
				return
			}
			smoke_next(h, .Synthetic_Scroll)
			smoke_acted(h)

		case .Synthetic_Scroll:
			s.seen = {}
			sent, ok := window.send_synthetic_scroll(h.win, -3, 0)
			if !ok || !s.seen.seen {
				smoke_fail(h, "the synthetic scroll event never reached the host")
				return
			}
			if s.seen.dx != sent.dx || s.seen.dy != sent.dy || s.seen.precise != sent.precise {
				smoke_fail(h, "the delivered scroll deltas differ from the created event")
				return
			}
			smoke_next(h, .Resize)
			smoke_acted(h)

		case .Resize:
			s.width0 = h.metrics.width
			s.height0 = h.metrics.height
			s.rev0 = h.metrics.revision
			if !window.resize_content_by(h.win, 40, 24) {
				smoke_fail(h, "the window refused to resize")
				return
			}
			smoke_next(h, .Settle)
			smoke_acted(h)

		case .Settle:
			if h.metrics.revision == s.rev0 || h.metrics.width == s.width0 || h.metrics.height == s.height0 {
				return // wait for the resize to publish new dimensions
			}
			if c, ok := last_completed(h); !ok || !c.ok || c.meta.width != h.metrics.width || c.meta.height != h.metrics.height || c.meta.seq < h.last_seq {
				return // the frame at the new size has not completed yet
			}
			snap := window.gpu_snapshot(h.win)
			if snap.failed != 0 {
				smoke_fail(h, "a GPU command buffer failed")
				return
			}
			if !snap.settled || snap.submitted == 0 || snap.submitted < h.last_seq {
				return
			}
			if h.frame_errors != 0 || h.io_calls != 0 || h.sync.dead {
				smoke_fail(h, "errors, IO or a dead session at the end")
				return
			}
			s.done = true
			s.phase = .Done
			window.request_close(h.win)

		}
	}

	// True when the last encoded frame's projected quads contain a selection-coloured quad whose
	// bounds intersect its clip with nonzero area (what the GPU was actually asked to draw).
	selection_quad_emitted :: proc(h: ^Host) -> bool {
		want := h.view.style.editor.selection
		for q in h.view.quads {
			if q.rgba != want {
				continue
			}
			l := max(q.bounds.x, q.clip.x)
			t := max(q.bounds.y, q.clip.y)
			r := min(q.bounds.x + q.bounds.width, q.clip.x + q.clip.width)
			b := min(q.bounds.y + q.bounds.height, q.clip.y + q.clip.height)
			if r > l && b > t {
				return true
			}
		}
		return false
	}

	smoke_to_ns :: proc(r: ime.Range) -> NS._NSRange {
		return {NS.UInteger(r.location), NS.UInteger(r.length)}
	}

	smoke_from_ns :: proc(r: NS._NSRange) -> ime.Range {
		return {uint(r.location), uint(r.length)}
	}
}
