#+build darwin
package emaki_strip_window

// One draw attempt, headless: reserve a slot, take exactly one controller frame, deliver
// tier changes and child layouts, copy the hits of the displayed sample and record the
// ordered draw list (background, pane contents and borders, stack dividers, headers) into
// the reserved slot. Native encoding (encode.odin) only replays that list.
//
// Order inside one attempt (fixed): reserve slot -> frame(now) once -> consume its result ->
// tier changes (ascending ID) -> layouts of Active and Overscan rows -> hits -> draws of
// nonempty intersections. A failed frame publishes no new rows, tiers or hits.

import controls "../controls"
import "core:fmt"
import retry_gate "../draw_gate"
import ctl "../strip_controller"
import layout "../strip_layout"
import paths "../../vendor/gekko/paths"
import ui "../../vendor/gekko/ui"

BG_COLOR :: [4]f32{0.07, 0.08, 0.10, 1}
HEADER_COLOR :: [4]f32{0.15, 0.17, 0.22, 1}
HEADER_FOCUS_COLOR :: [4]f32{0.17, 0.30, 0.52, 1}
HEADER_OVERVIEW_COLOR :: [4]f32{0.34, 0.24, 0.46, 1}
HEADER_OVERVIEW_FOCUS_COLOR :: [4]f32{0.55, 0.30, 0.62, 1}
DIVIDER_COLOR :: [4]f32{0.52, 0.55, 0.63, 1}
BORDER_COLOR :: [4]f32{0.26, 0.28, 0.34, 1}
BORDER_FOCUS_COLOR :: [4]f32{0.36, 0.68, 1.0, 1}
BORDER_BLUR_COLOR :: [4]f32{0.42, 0.48, 0.58, 1}
TITLE_COLOR :: [4]f32{0.94, 0.95, 0.97, 1}
TITLE_SIZE :: 13.0
BORDER_WIDTH :: 1.0

Compose_Error :: enum u8 {
	None,
	Busy, // the text cache budget is held by in-flight slots: retry later
	Frame, // the controller refused the frame
	Chrome,
	Child, // a child's draw failed or its canvas failed
	Metrics,
}

Attempt :: enum u8 {
	Go, // slot reserved, list composed, busy held: the caller encodes and ends the attempt
	Skip, // not live: abandon quietly
	Suspend, // zero extent
	Defer, // no capacity or cache backpressure: damage retained, wake later
	Nested, // arrived while dispatching
	Failed,
}

target_of :: proc(m: Metrics_In) -> paths.Target {
	return paths.Target{logical = {m.width, m.height}, pixels = {m.pixel_w, m.pixel_h}}
}

placement_same :: proc(a, b: Placement) -> bool {
	return a.id == b.id &&
		a.column == b.column &&
		a.index == b.index &&
		a.bounds == b.bounds &&
		a.clip == b.clip &&
		a.visible == b.visible &&
		a.tier == b.tier &&
		a.focused == b.focused &&
		a.logical == b.logical &&
		a.pixels == b.pixels &&
		a.scale == b.scale
}

// Starts an attempt. Metrics are rechecked at entry (pixel-only revisions included). On
// `.Go` the host stays held (busy) until host_end_attempt; every other outcome has already
// released it.
host_begin_attempt :: proc(h: ^Host, now: u64, seq: u32, m: Metrics_In) -> (a: Attempt, idx: int) {
	if !host_live(h) {
		return .Skip, -1
	}
	if h.busy {
		h.cnt.nested_dropped += 1
		_ = lc_busy_draw(&h.lc)
		return .Nested, -1
	}
	if h.failed {
		return .Failed, -1
	}
	h.busy = true
	h.stopped_short, h.culprit, h.attempt_seq = false, 0, seq
	for &rec in h.recs[:h.nrecs] {rec.drawn = false}
	host_metrics_apply(h, m)
	decision, i := lc_begin_draw(&h.lc, seq, metrics_ok(m))
	switch decision {
	case .Skip:
		host_leave(h, now)
		return .Skip, -1
	case .Fail:
		host_fail(h)
		host_leave(h, now)
		return .Failed, -1
	case .Defer:
		host_leave(h, now)
		return .Defer, -1
	case .Suspend:
		h.hits_ok = false
		host_leave(h, now)
		return .Suspend, -1
	case .Go:
	}
	if h.slots[i].live {
		slot_retire(h, i) // never expected: an unretired list in a free slot
	}
	h.slots[i].live = true
	h.slots[i].inc = h.lc.slots[i].inc
	h.slots[i].meta = Frame_Meta {
		seq = seq,
	}
	err := host_compose(h, i, now)
	if err == .None {
		lc_prepared(&h.lc, true)
		return .Go, i
	}
	h.hits_ok = false
	fatal := h.failed
	backpressure := err == .Busy && lc_occupied(&h.lc) > 1
	lc_cancel_draw(&h.lc, i, !fatal)
	slot_retire(h, i)
	if !backpressure && !h.failed {
		stage: Refusal_Stage
		why: string
		switch err {
		case .None:
		case .Busy: stage, why = .Text_Budget, "text cache Busy with no in-flight frame"
		case .Frame: stage, why = .Frame, "controller frame rejected"
		case .Metrics: stage, why = .Metrics, "invalid frame metrics"
		case .Child, .Chrome: stage, why = .Chrome, "chrome canvas rejected"
		}
		record_refusal(h, &h.gate, now, 0, stage, why)
	}
	host_leave(h, now)
	return (.Failed if h.failed else .Defer), -1
}

// Ends a successful attempt after its list was encoded. Only now, with the frame safely in
// the slot, does a controller that asked for the next animation frame get one: the demand
// is bumped and a display is requested (Gekko defers it until this draw hook returns, so the
// next frame is paced by the display cycle). A failed or abandoned attempt never reaches
// here with a live host, and an animation that settled in this very frame asks for nothing.
host_end_attempt :: proc(h: ^Host, now: u64) {
	if h.anim && host_live(h) && !h.failed && !h.stopped_short {
		host_damage(h)
	}
	host_leave(h, now)
}

// The native encode accepted the composed list. Creates the obligation (one per frame that
// retains payloads) and records the slot's incarnation.
host_encoded :: proc(h: ^Host, idx: int) -> bool {
	if idx < 0 || idx >= SLOT_COUNT {
		return false
	}
	retains := draw_list_retains(&h.slots[idx].list)
	if !lc_encoded(&h.lc, idx, retains) {
		return false
	}
	h.slots[idx].sub = retains
	h.slots[idx].inc = h.lc.slots[idx].inc
	h.slots[idx].meta.retains = retains
	retry_gate.clear(&h.gate)
	for &rec in h.recs[:h.nrecs] {
		if rec.drawn {
			retry_gate.clear(&rec.gate)
			rec.hold = false
		}
	}
	return true
}

// Encoding failed or was refused after compose: the slot never reaches the GPU.
host_encode_failed :: proc(h: ^Host, idx: int, now: u64) {
	encode_refuse(h, idx, now, .Encode, "encoder rejected the draw list")
}

@(private)
encode_refuse :: proc(h: ^Host, idx: int, now: u64, stage: Refusal_Stage, why: string) {
	lc_cancel_draw(&h.lc, idx, !h.failed)
	slot_retire(h, idx)
	h.hits_ok = false
	h.stopped_short = true
	if h.failed {return}
	if ri := find_rec(h, h.culprit); ri >= 0 {
		rec := &h.recs[ri]
		if rec.note.n == 0 {retry_gate.text_set(&rec.note, why)}
		record_refusal(h, &rec.gate, now, rec.id, stage, retry_gate.text_of(&rec.note))
		rec.hold = true
		return
	}
	record_refusal(h, &h.gate, now, 0, stage, why)
}

@(private)
List_Mark :: struct {quads, draws, pins, customs, items: int}

@(private)
list_mark :: proc(l: ^Draw_List) -> List_Mark {
	return {len(l.quads), len(l.draws), len(l.pins), len(l.customs), len(l.items)}
}

// lifetime: the slot owns the list and references until shrink or full retirement.
@(private)
slot_retire_tail :: proc(h: ^Host, i: int, mark: List_Mark, outcome: Retirement) {
	s := &h.slots[i]
	s.retiring = outcome
	defer s.retiring = .Pending
	for k in mark.customs ..< len(s.list.customs) {
		rec := s.list.customs[k]
		rec.op.retire(rec.op.user)
		if ri := find_rec_any(h, rec.owner); ri >= 0 {
			h.recs[ri].refs -= 1
			if h.recs[ri].dying && h.recs[ri].refs == 0 {
				rec_destroy_at(h, ri)
			}
		}
	}
	for e in s.list.pins[mark.pins:] {tc_unpin(&h.cache, e, i)}
}

@(private)
slot_rollback :: proc(h: ^Host, i: int, mark: List_Mark) {
	slot_retire_tail(h, i, mark, .Discard)
	l := &h.slots[i].list
	// The marks are earlier lengths, so shrinking needs no allocation.
	resize(&l.quads, mark.quads)
	resize(&l.draws, mark.draws)
	resize(&l.pins, mark.pins)
	resize(&l.customs, mark.customs)
	resize(&l.items, mark.items)
}

slot_retire :: proc(h: ^Host, i: int, outcome: Retirement = .Discard) {
	slot_retire_tail(h, i, {}, outcome)
	s := &h.slots[i]
	draw_list_clear(&s.list)
	s.live, s.sub = false, false
	s.meta, s.inc = {}, 0
}

// A completion callback drained on the main thread.
host_complete :: proc(h: ^Host, idx: int, inc: u64, ok: bool) -> Complete_Result {
	// A completion may arrive before the next submitted-count snapshot.
	early := idx >= 0 && idx < SLOT_COUNT && h.lc.slots[idx].state == .Encoded
	res := lc_complete(&h.lc, idx, inc, ok)
	if res == .Done {
		if early {
			h.cnt.commits += 1
		}
		h.cnt.completions += 1
		slot_retire(h, idx, .Success if ok else .Failure)
		if !ok {
			host_fail(h)
		}
	}
	return res
}

// Classifies attempts after the draw that encoded them has unwound. A slot Gekko never
// committed is abandoned: its obligation is retired and the damage retained.
host_reconcile :: proc(h: ^Host, submitted: u32) {
	before: [SLOT_COUNT]Slot_State
	for i in 0 ..< SLOT_COUNT {
		before[i] = h.lc.slots[i].state
	}
	_ = lc_reconcile(&h.lc, submitted)
	for i in 0 ..< SLOT_COUNT {
		if before[i] == .Encoded && h.lc.slots[i].state == .Submitted {
			h.cnt.commits += 1
		}
		if before[i] == .Encoded && h.lc.slots[i].state == .Free {
			h.cnt.abandoned += 1
		}
		if h.lc.slots[i].state == .Free && h.slots[i].live {
			slot_retire(h, i)
		}
	}
}

// ---- compose -----------------------------------------------------------------------------------

@(private = "file")
chrome_canvas :: proc(h: ^Host, i: int, clip: Rect, target: paths.Target) -> Canvas {
	return Canvas {
		list     = &h.slots[i].list,
		cache    = &h.cache,
		slot     = i,
		owner    = 0,
		viewport = host_strip_rect(h),
		clip     = clip,
		target   = target,
	}
}

host_compose :: proc(h: ^Host, i: int, now: u64) -> Compose_Error {
	m := h.metrics
	if !metrics_ok(m) {
		return .Metrics
	}
	target := target_of(m)
	frame, res := ctl.frame(&h.ctl, now)
	// Consume its events before using the sample. They describe the state this very attempt
	// draws, so they request no damage of their own (see host_apply).
	host_apply(h, &res, false)
	if frame.status != .Ok {
		h.hits_ok = false
		return .Frame
	}
	h.cnt.frames += 1
	fr := &frame
	slot := &h.slots[i]
	slot.meta.gen = h.lc.gen
	slot.meta.overview = fr.mode.kind == .Overview
	slot.meta.focus_pane = fr.focus_pane
	slot.meta.has_focus = fr.has_focus

	// 1. Tier changes in ascending ID order, once each.
	for ch in fr.layout.changes {
		ri := find_rec(h, ch.id)
		if ri < 0 {
			continue
		}
		rec := &h.recs[ri]
		rec.tier = ch.tier
		rec.has_tier = true
		h.cnt.tier_events += 1
		if rec.ops.visibility != nil {
			rec.ops.visibility(rec.id, rec.user, ch.tier)
		}
	}

	// Remounted children regain effective focus and unmounted ones lose it before any layout
	// or draw callback runs.
	host_reconcile_focus(h)

	origin := Rect{f64(fr.origin.x), f64(fr.origin.y), 0, 0}
	eff := host_effective_clip(h)
	scale := [2]f64{f64(m.pixel_w) / m.width, f64(m.pixel_h) / m.height}

	// 2. Layouts of Active and Overscan rows (placement changed only).
	for row in fr.layout.panes {
		if row.tier == .Offscreen {
			continue
		}
		ri := find_rec(h, row.id)
		if ri < 0 {
			continue
		}
		rec := &h.recs[ri]
		p := placement_of(row, origin, eff, m, scale, fr.generation, h.active)
		if !rec.has_placed || !placement_same(rec.placed, p) {
			rec.placed = p
			rec.has_placed = true
			h.cnt.layout_calls += 1
			if rec.ops.layout != nil {
				rec.ops.layout(rec.id, rec.user, p)
			}
		} else {
			rec.placed.generation = p.generation
		}
	}

	// 3. The hits of the displayed sample, in controller order.
	h.nhits = 0
	for hit in fr.hits {
		if h.nhits >= len(h.hits) {
			break
		}
		r := Rect{f64(hit.rect.x), f64(hit.rect.y), f64(hit.rect.w), f64(hit.rect.h)}
		h.hits[h.nhits] = Hit {
			id   = hit.id,
			rect = r,
			clip = rect_intersect(r, eff),
		}
		h.nhits += 1
	}
	h.hits_gen = fr.generation
	h.hits_ok = true

	// 4. Paint: background, contents and borders, then dividers and headers above.
	bg := chrome_canvas(h, i, eff, target)
	_ = canvas_fill(&bg, eff, BG_COLOR)
	if bg.failed {
		return .Child
	}
	for row in fr.layout.panes {
		if row.tier == .Offscreen {
			continue
		}
		ri := find_rec(h, row.id)
		if ri < 0 {
			continue
		}
		rec := &h.recs[ri]
		bounds := Rect{origin.x + row.display.x, origin.y + row.display.y, row.display.w, row.display.h}
		clip := rect_intersect(bounds, eff)
		if rect_empty(clip) {
			continue
		}
		cv := Canvas {
			list     = &slot.list,
			cache    = &h.cache,
			slot     = i,
			owner    = row.id,
			viewport = bounds,
			clip     = clip,
			target   = target,
		}
		mark := list_mark(&slot.list)
		if retry_gate.ready(rec.gate, now) {
			rec.note = {}
			status := Draw_Status.Ok
			if rec.ops.draw != nil {
				status = rec.ops.draw(rec.id, rec.user, rec.placed, &cv)
			}
			rec.refs += len(slot.list.customs) - mark.customs
			h.cnt.child_draws += 1
			if h.failed {return .Child}
			if status != .Ok || cv.failed {
				if cv.text_status == .Busy && lc_occupied(&h.lc) > 1 {return .Busy}
				slot_rollback(h, i, mark)
				if h.failed {return .Child}
				ri = find_rec(h, row.id)
				if ri < 0 {continue}
				rec = &h.recs[ri]
				if rec.note.n == 0 {
					if cv.text_status == .Ok {retry_gate.text_set(&rec.note, "pane draw rejected")}
					else {buffer: [64]u8; retry_gate.text_set(&rec.note, fmt.bprintf(buffer[:], "text cache %v", cv.text_status))}
				}
				record_refusal(h, &rec.gate, now, row.id, .Draw, retry_gate.text_of(&rec.note))
				cv.failed, cv.text_status = false, .Ok
			} else {
				rec.drawn = true
			}
		}
		if !rec.drawn && !paint_refusal(h, &cv, rec, mark) {return .Chrome}
		slot.meta.panes += 1
		compose_border(&cv, bounds, row.focused, h.active, fr.mode.kind == .Overview)
		if cv.failed {
			return .Child
		}
	}
	for dv in fr.layout.dividers {
		r := Rect{origin.x + dv.rect.x, origin.y + dv.rect.y, dv.rect.w, dv.rect.h}
		cv := chrome_canvas(h, i, rect_intersect(r, eff), target)
		_ = canvas_fill(&cv, r, DIVIDER_COLOR)
		if cv.failed {
			return .Child
		}
	}
	for hd in fr.layout.headers {
		r := Rect{origin.x + hd.rect.x, origin.y + hd.rect.y, hd.rect.w, hd.rect.h}
		clip := rect_intersect(r, eff)
		if rect_empty(clip) {
			continue
		}
		cv := chrome_canvas(h, i, clip, target)
		is_focus := hd.column == fr.focus_column
		color := HEADER_COLOR
		switch {
		case fr.layout.overview && is_focus:
			color = HEADER_OVERVIEW_FOCUS_COLOR
		case fr.layout.overview:
			color = HEADER_OVERVIEW_COLOR
		case is_focus:
			color = HEADER_FOCUS_COLOR
		}
		_ = canvas_fill(&cv, r, color)
		if title, tok := ctl.column_title(&h.ctl, hd.column); tok && canvas_ok(&cv) {
			title_mark := canvas_mark(&cv)
			if _, drawn := canvas_label(&cv, title, r, {align = .Start, pad = controls.EDGE}, TITLE_SIZE, TITLE_COLOR);
			   !drawn && cv.text_status == .Busy && !canvas_contended(&cv) {
				_ = canvas_rollback(&cv, title_mark) // the panes matter more than one title
			}
		}
		slot.meta.headers += 1
		if cv.failed {
			// A refusal under backpressure is retryable: in-flight slots hold the budget.
			return .Busy if cv.text_status == .Busy else .Child
		}
	}
	return .None
}

@(private = "file")
placement_of :: proc(
	row: layout.Pane_Row,
	origin: Rect,
	eff: Rect,
	m: Metrics_In,
	scale: [2]f64,
	generation: u64,
	active: bool,
) -> Placement {
	bounds := Rect{origin.x + row.display.x, origin.y + row.display.y, row.display.w, row.display.h}
	clip := rect_intersect(bounds, eff)
	return Placement {
		id         = row.id,
		column     = row.column,
		index      = row.index,
		bounds     = bounds,
		clip       = clip,
		visible    = !rect_empty(clip),
		tier       = row.tier,
		focused    = row.focused && active,
		generation = generation,
		logical    = {m.width, m.height},
		pixels     = {m.pixel_w, m.pixel_h},
		scale      = scale,
	}
}

// Focused active border and inactive borders, one point wide, inside the pane bounds.
@(private = "file")
compose_border :: proc(cv: ^Canvas, b: Rect, focused, active, overview: bool) {
	color := BORDER_COLOR
	w := BORDER_WIDTH
	if focused {
		color = BORDER_FOCUS_COLOR if active else BORDER_BLUR_COLOR
		w = 2 if overview else 1.5
	}
	inner, _ := ui.area_inset(b, w)
	strips, n := ui.area_outside(b, inner)
	for s in strips[:n] {
		_ = canvas_fill(cv, s, color)
	}
}
