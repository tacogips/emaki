#+test
package editable_lasso

import "base:runtime"
import "core:testing"
import "../lasso"

// Hand-authored fixture. "前\nAé猫. Next." has line 0 "前" (bytes 0..3), a
// terminator at 3 and line 1 "Aé猫. Next." starting at global byte 4. In
// line 1 A is [0,1), é [1,3), 猫 [3,6) and the full stop [6,7).
LINE1 :: "Aé猫. Next."

Seen :: struct {
	count:  int,
	kind:   lasso.Event_Kind,
	token:  u64,
	reason: lasso.Cancel_Reason,
	text:   [64]u8,
	n:      int,
	first:  lasso.Text_Range,
	media:  int,
	// reentrancy probe
	probe:  ^Attachment,
	probe_err: Error,
}

collect :: proc(user: rawptr, ev: ^lasso.Event) {
	s := (^Seen)(user)
	s.count += 1
	s.kind, s.token, s.reason = ev.kind, ev.token, ev.reason
	s.n = copy(s.text[:], ev.selection.text)
	if len(ev.selection.ranges) > 0 {
		s.first = ev.selection.ranges[0]
	}
	s.media = len(ev.selection.media)
	if s.probe != nil {
		s.probe_err = escape(s.probe)
	}
}

seen_text :: proc(s: ^Seen) -> string {
	return string(s.text[:s.n])
}

inputs :: proc(source: u64 = 0, pass: u64 = 1) -> Inputs {
	return Inputs {
		source = source,
		layout = 1,
		pass = pass,
		heights = 1,
		font = 1,
		gutter = 34,
		wrap = false,
		bounds = {0, 0, 400, 200},
		clip = {0, 0, 400, 200},
		extent = {400, 200},
		pixels = {800, 400},
		scale = 2,
	}
}

// 猫 sits at logical x 30..60 on the second row.
cat_targets :: proc(from, to: uint) -> [1]lasso.Target {
	return {{box = {30, 20, 60, 40}, kind = .Text, id = 1, from = from, to = to}}
}

blocks_for :: proc(line: string) -> [2]lasso.Block {
	return {{0, "前"}, {1, line}}
}

stroke :: proc(t: ^testing.T, a: ^Attachment, now: Inputs) {
	testing.expect_value(t, down(a, now, {0, 0}), Error.None)
	testing.expect_value(t, move(a, {200, 0}), Error.None)
	testing.expect_value(t, move(a, {200, 200}), Error.None)
}

setup :: proc(t: ^testing.T, a: ^Attachment, s: ^Seen, alloc := context.allocator) {
	testing.expect_value(t, attach(a, alloc, Sink{s, collect}), Error.None)
}

@(test)
unicode_selection_emits_once :: proc(t: ^testing.T) {
	a: Attachment
	s: Seen
	setup(t, &a, &s)
	defer detach(&a)
	now := inputs()
	tg := cat_targets(3, 6)
	bl := blocks_for(LINE1)
	testing.expect_value(t, publish(&a, now, now, tg[:], bl[:]), Error.None)
	stroke(t, &a, now)
	testing.expect_value(t, up(&a, now, {0, 200}), Error.None)
	testing.expect_value(t, s.count, 1)
	testing.expect_value(t, s.kind, lasso.Event_Kind.Emitted)
	testing.expect_value(t, seen_text(&s), "Aé猫.")
	testing.expect_value(t, s.first, lasso.Text_Range{1, 0, 7})
	testing.expect_value(t, phase(&a), lasso.Phase.Idle)
	_, armed := wake_pending(&a)
	testing.expect(t, !armed)
	testing.expect_value(t, a.wakes, u64(0))
}

@(test)
edit_between_down_and_up_waits_for_fresh_layout :: proc(t: ^testing.T) {
	a: Attachment
	s: Seen
	setup(t, &a, &s)
	defer detach(&a)
	now := inputs(source = 0)
	tg := cat_targets(3, 6)
	bl := blocks_for(LINE1)
	testing.expect_value(t, publish(&a, now, now, tg[:], bl[:]), Error.None)
	stroke(t, &a, now)
	edited := inputs(source = 1) // normal input edited the owner, bounds unchanged
	_, st, ok := frame(&a, edited)
	testing.expect(t, !ok)
	_, ok = block_text(&a, edited, Stamp{a.lifetime, a.epoch, a.surface}, 1)
	testing.expect(t, !ok)
	_ = st
	testing.expect_value(t, up(&a, edited, {0, 200}), Error.None)
	testing.expect_value(t, phase(&a), lasso.Phase.Pending)
	testing.expect_value(t, s.count, 0)
	req, armed := wake_pending(&a)
	testing.expect(t, armed)
	// A new matching layout with changed text publishes and settles once,
	// without spending a tick.
	tg2 := cat_targets(3, 6)
	bl2 := blocks_for("Aé猫! Next.")
	testing.expect_value(t, publish(&a, edited, edited, tg2[:], bl2[:]), Error.None)
	testing.expect_value(t, publication_changed(&a, edited), Error.None)
	testing.expect_value(t, s.count, 1)
	testing.expect_value(t, seen_text(&s), "Aé猫!")
	// The consumed request is ignored afterwards and wakes nothing.
	testing.expect_value(t, prepared_frame(&a, edited, req), Error.None)
	testing.expect_value(t, s.count, 1)
	testing.expect_value(t, a.wakes, u64(1))
	_, armed = wake_pending(&a)
	testing.expect(t, !armed)
}

@(test)
two_tick_timeout_cancels_once :: proc(t: ^testing.T) {
	a: Attachment
	s: Seen
	setup(t, &a, &s)
	defer detach(&a)
	now := inputs()
	tg := cat_targets(3, 6)
	bl := blocks_for(LINE1)
	testing.expect_value(t, publish(&a, now, now, tg[:], bl[:]), Error.None)
	stroke(t, &a, now)
	stale := inputs(pass = 2)
	testing.expect_value(t, up(&a, stale, {0, 200}), Error.None)
	r1, ok1 := wake_pending(&a)
	testing.expect(t, ok1)
	// Duplicate publication notice of the same stamp neither extracts nor ticks.
	testing.expect_value(t, publication_changed(&a, stale), Error.None)
	testing.expect_value(t, ticks(&a), u8(0))
	testing.expect_value(t, prepared_frame(&a, stale, r1), Error.None)
	testing.expect_value(t, ticks(&a), u8(1))
	testing.expect_value(t, s.count, 0)
	// The consumed request cannot be replayed.
	testing.expect_value(t, prepared_frame(&a, stale, r1), Error.None)
	testing.expect_value(t, ticks(&a), u8(1))
	r2, ok2 := wake_pending(&a)
	testing.expect(t, ok2)
	testing.expect(t, r2.seq != r1.seq)
	testing.expect_value(t, prepared_frame(&a, stale, r2), Error.None)
	testing.expect_value(t, s.count, 1)
	testing.expect_value(t, s.kind, lasso.Event_Kind.Cancelled)
	testing.expect_value(t, s.reason, lasso.Cancel_Reason.Stale_Layout)
	testing.expect_value(t, phase(&a), lasso.Phase.Idle)
	_, armed := wake_pending(&a)
	testing.expect(t, !armed)
	testing.expect_value(t, a.wakes, u64(2))
}

@(test)
success_on_second_tick_and_retired_callback :: proc(t: ^testing.T) {
	a: Attachment
	s: Seen
	setup(t, &a, &s)
	defer detach(&a)
	now := inputs()
	stroke(t, &a, now)
	testing.expect_value(t, up(&a, now, {0, 200}), Error.None) // nothing published
	testing.expect_value(t, phase(&a), lasso.Phase.Pending)
	r1, _ := wake_pending(&a)
	testing.expect_value(t, prepared_frame(&a, now, r1), Error.None)
	testing.expect_value(t, ticks(&a), u8(1))
	tg := cat_targets(3, 6)
	bl := blocks_for(LINE1)
	// Publication is seen by the final tick without a separate notice.
	testing.expect_value(t, publish(&a, now, now, tg[:], bl[:]), Error.None)
	r2, _ := wake_pending(&a)
	testing.expect_value(t, prepared_frame(&a, now, r2), Error.None)
	testing.expect_value(t, s.count, 1)
	testing.expect_value(t, s.kind, lasso.Event_Kind.Emitted)
	// Reattachment at the same address gets a fresh lifetime. The request
	// from the retired lifetime cannot spend a tick on the new stroke.
	old_life := a.lifetime
	detach(&a)
	setup(t, &a, &s)
	testing.expect(t, a.lifetime != old_life)
	stroke(t, &a, now)
	testing.expect_value(t, up(&a, now, {0, 200}), Error.None)
	testing.expect_value(t, prepared_frame(&a, now, Request{old_life, 1}), Error.None)
	testing.expect_value(t, ticks(&a), u8(0))
	testing.expect_value(t, phase(&a), lasso.Phase.Pending)
}

@(test)
missing_touched_block_retries_whole_extraction :: proc(t: ^testing.T) {
	a: Attachment
	s: Seen
	setup(t, &a, &s)
	defer detach(&a)
	now := inputs()
	tg := cat_targets(3, 6)
	only0 := [1]lasso.Block{{0, "前"}}
	testing.expect_value(t, publish(&a, now, now, tg[:], only0[:]), Error.None)
	stroke(t, &a, now)
	testing.expect_value(t, up(&a, now, {0, 200}), Error.None)
	testing.expect_value(t, phase(&a), lasso.Phase.Pending)
	bl := blocks_for(LINE1)
	testing.expect_value(t, publish(&a, now, now, tg[:], bl[:]), Error.None)
	testing.expect_value(t, publication_changed(&a, now), Error.None)
	testing.expect_value(t, s.count, 1)
	testing.expect_value(t, seen_text(&s), "Aé猫.")
}

@(test)
revocation_never_revives_a_stamp :: proc(t: ^testing.T) {
	a: Attachment
	s: Seen
	setup(t, &a, &s)
	defer detach(&a)
	now := inputs()
	tg := cat_targets(3, 6)
	bl := blocks_for(LINE1)
	testing.expect_value(t, publish(&a, now, now, tg[:], bl[:]), Error.None)
	f, st, ok := frame(&a, now)
	testing.expect(t, ok)
	testing.expect_value(t, f.revision, a.surface)
	text, tok := block_text(&a, now, st, 1)
	testing.expect(t, tok)
	testing.expect_value(t, text, LINE1)
	testing.expect_value(t, revoke(&a), Error.None)
	_, _, ok = frame(&a, now)
	testing.expect(t, !ok)
	// The same inputs come back. The old stamp is still refused.
	testing.expect_value(t, publish(&a, now, now, tg[:], bl[:]), Error.None)
	_, _, ok = frame(&a, now)
	testing.expect(t, ok)
	_, tok = block_text(&a, now, st, 1)
	testing.expect(t, !tok)
	// A late draw prepared for other inputs is rejected without storing.
	other := inputs(pass = 9)
	testing.expect_value(t, publish(&a, other, now, tg[:], bl[:]), Error.Invalid_Data)
	// Unchanged republication reuses the storage and the revision.
	before := a.surface
	testing.expect_value(t, publish(&a, now, now, tg[:], bl[:]), Error.None)
	testing.expect_value(t, a.surface, before)
}

@(test)
escape_blur_duplicate_down_and_invalid_polygon :: proc(t: ^testing.T) {
	a: Attachment
	s: Seen
	setup(t, &a, &s)
	defer detach(&a)
	now := inputs()
	testing.expect_value(t, down(&a, now, {0, 0}), Error.None)
	testing.expect_value(t, down(&a, now, {1, 1}), Error.Busy)
	testing.expect_value(t, escape(&a), Error.None)
	testing.expect_value(t, escape(&a), Error.None)
	testing.expect_value(t, s.count, 1)
	testing.expect_value(t, s.reason, lasso.Cancel_Reason.Escape)
	testing.expect_value(t, down(&a, now, {0, 0}), Error.None)
	testing.expect_value(t, up(&a, now, {5, 5}), Error.None)
	testing.expect_value(t, s.count, 2)
	testing.expect_value(t, s.reason, lasso.Cancel_Reason.Invalid_Polygon)
	testing.expect_value(t, down(&a, now, {0, 0}), Error.None)
	testing.expect_value(t, blur(&a), Error.None)
	testing.expect_value(t, s.count, 3)
	testing.expect_value(t, blur(&a), Error.None)
	testing.expect_value(t, s.count, 3)
	// Replacing a Pending stroke reports the old token once.
	stroke(t, &a, now)
	testing.expect_value(t, up(&a, now, {0, 200}), Error.None)
	testing.expect_value(t, phase(&a), lasso.Phase.Pending)
	old := token(&a)
	testing.expect_value(t, down(&a, now, {0, 0}), Error.None)
	testing.expect_value(t, s.count, 4)
	testing.expect_value(t, s.token, old)
	testing.expect_value(t, s.reason, lasso.Cancel_Reason.Stale_Layout)
	_, armed := wake_pending(&a)
	testing.expect(t, !armed)
	// Detach cancels the active stroke once.
	detach(&a)
	testing.expect_value(t, s.count, 5)
	testing.expect_value(t, escape(&a), Error.Detached)
}

@(test)
sink_cannot_reenter :: proc(t: ^testing.T) {
	a: Attachment
	s: Seen
	s.probe = &a
	setup(t, &a, &s)
	defer detach(&a)
	testing.expect_value(t, down(&a, inputs(), {0, 0}), Error.None)
	testing.expect_value(t, escape(&a), Error.None)
	testing.expect_value(t, s.probe_err, Error.Busy)
	testing.expect_value(t, s.count, 1)
}

@(test)
bounds_reject_without_truncating :: proc(t: ^testing.T) {
	a: Attachment
	s: Seen
	setup(t, &a, &s)
	defer detach(&a)
	now := inputs()
	many := make([]lasso.Target, MAX_TARGETS + 1)
	defer delete(many)
	testing.expect_value(t, publish(&a, now, now, many, nil), Error.Too_Large)
	_, ok := stamp(&a)
	testing.expect(t, !ok)
	exact := many[:MAX_TARGETS]
	testing.expect_value(t, publish(&a, now, now, exact, nil), Error.None)
	testing.expect_value(t, len(a.targets), MAX_TARGETS)
}

@(test)
stroke_points_reject_at_the_limit_without_truncating :: proc(t: ^testing.T) {
	a: Attachment
	s: Seen
	setup(t, &a, &s)
	defer detach(&a)
	now := inputs()
	testing.expect_value(t, down(&a, now, {0, 0}), Error.None)
	for i in 1 ..< MAX_POINTS {
		if move(&a, {i32(i), i32(i % 7)}) != .None {
			testing.fail_now(t, "move below the limit failed")
		}
	}
	testing.expect_value(t, len(lasso.controller_points(&a.controller)), MAX_POINTS)
	testing.expect_value(t, move(&a, {-1, -1}), Error.Too_Large)
	testing.expect_value(t, up(&a, now, {-2, -2}), Error.Too_Large)
	testing.expect_value(t, len(lasso.controller_points(&a.controller)), MAX_POINTS)
	testing.expect_value(t, phase(&a), lasso.Phase.Drawing)
	testing.expect_value(t, s.count, 0)
	testing.expect_value(t, escape(&a), Error.None)
	testing.expect_value(t, s.count, 1)
	testing.expect_value(t, s.kind, lasso.Event_Kind.Cancelled)
}

@(test)
allocation_faults_leave_no_leaks :: proc(t: ^testing.T) {
	tg := cat_targets(3, 6)
	bl := blocks_for(LINE1)
	for fail_at in 1 ..= 3 {
		st := Fail_State{backing = context.allocator, fail_at = fail_at}
		alloc := runtime.Allocator{fail_proc, &st}
		a: Attachment
		s: Seen
		setup(t, &a, &s, alloc)
		now := inputs()
		testing.expect_value(t, publish(&a, now, now, tg[:], bl[:]), Error.Out_Of_Memory)
		_, ok := stamp(&a)
		testing.expect(t, !ok)
		testing.expect_value(t, st.live, 0)
		testing.expect_value(t, publish(&a, now, now, tg[:], bl[:]), Error.None)
		detach(&a)
		testing.expect_value(t, st.live, 0)
	}
}

@(test)
guard_truth_table :: proc(t: ^testing.T) {
	M :: max(u64)
	testing.expect_value(t, guard(1, 1, 1, 1, 0, 0, 0, 0, 0, 0), u64(1))
	testing.expect_value(t, guard(1, 1, 1, 1, M, M, M, M, M, M), u64(1))
	testing.expect_value(t, guard(0, 1, 1, 1, 5, 5, 5, 5, 5, 5), u64(0))
	testing.expect_value(t, guard(1, 0, 1, 1, 5, 5, 5, 5, 5, 5), u64(0))
	testing.expect_value(t, guard(1, 1, 0, 1, 5, 5, 5, 5, 5, 5), u64(0))
	testing.expect_value(t, guard(1, 1, 1, 0, 5, 5, 5, 5, 5, 5), u64(0))
	testing.expect_value(t, guard(1, 1, 1, 1, 5, 5, 5, 6, 5, 5), u64(0))
	testing.expect_value(t, guard(1, 1, 1, 1, 5, 5, 5, 5, 6, 5), u64(0))
	testing.expect_value(t, guard(1, 1, 1, 1, 5, 5, 5, 5, 5, 6), u64(0))
}

// --- counting, failing allocator --------------------------------------

Fail_State :: struct {
	backing: runtime.Allocator,
	count:   int,
	fail_at: int,
	live:    int,
}

fail_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	runtime.Allocator_Error,
) {
	s := (^Fail_State)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		s.count += 1
		if s.fail_at != 0 && s.count == s.fail_at {
			return nil, .Out_Of_Memory
		}
		if mode == .Alloc || mode == .Alloc_Non_Zeroed {
			s.live += 1
		}
	case .Free:
		s.live -= 1
	}
	return s.backing.procedure(s.backing.data, mode, size, alignment, old_memory, old_size, loc)
}
