package lasso_layout

// Adapter tests over real rich_layout data: Visual_Row runs, Block_Ref and
// Media go through rich_layout.snapshot_to_targets, then through the adapter
// into the headless controller. No window, Metal device or live app is used.

import "base:runtime"
import "core:strings"
import "core:testing"
import lasso ".."
import rl "../../rich_layout"

ONE :: "One. Two."
JA :: "今日は。晴れ！" // 21 bytes: 今日は 0..9, 。9..12, 晴れ 12..18, ！18..21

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

fail_allocator :: proc(s: ^Fail_State) -> runtime.Allocator {
	s.backing = context.allocator
	return runtime.Allocator{fail_proc, s}
}

// Layout revision A. Line 0 is "One. Two." at document byte 0; line 1 is
// the Japanese line at document byte 10 and wraps across two rows. The
// composing run between the two English runs must not become a target.
Layout :: struct {
	runs0:  [3]rl.Geom_Run,
	runs1:  [1]rl.Geom_Run,
	runs2:  [1]rl.Geom_Run,
	rows:   [3]rl.Visual_Row,
	media:  [1]rl.Media,
	blocks: [2]rl.Block_Ref,
}

layout_a :: proc(l: ^Layout) {
	l.runs0 = {
		{bytes = rl.R{0, 4}, rect = rl.IRect{0, 0, 40, 20}},
		{bytes = rl.R{4, 5}, rect = rl.IRect{40, 0, 10, 20}, composing = true},
		{bytes = rl.R{5, 9}, rect = rl.IRect{50, 0, 40, 20}},
	}
	l.runs1 = {{bytes = rl.R{10, 22}, rect = rl.IRect{0, 30, 100, 20}}}
	l.runs2 = {{bytes = rl.R{22, 31}, rect = rl.IRect{0, 60, 60, 20}}}
	l.rows = {
		{line = 0, wrap_index = 0, bytes = rl.R{0, 9}, rect = rl.IRect{0, 0, 100, 20}, runs = l.runs0[:]},
		{line = 1, wrap_index = 0, bytes = rl.R{10, 22}, rect = rl.IRect{0, 30, 100, 20}, runs = l.runs1[:]},
		{line = 1, wrap_index = 1, bytes = rl.R{22, 31}, rect = rl.IRect{0, 60, 60, 20}, runs = l.runs2[:]},
	}
	l.media = {{id = 3, rect = rl.IRect{120, 0, 30, 30}}}
	l.blocks = {{id = 7, start = 0}, {id = 8, start = 10}}
}

@(test)
generated_targets_convert_faithfully :: proc(t: ^testing.T) {
	a := context.allocator
	l: Layout
	layout_a(&l)
	src, err := rl.snapshot_to_targets(l.rows[:], l.media[:], l.blocks[:], a)
	defer rl.free_slice(src, a)
	testing.expect_value(t, err, rl.Error.None)
	testing.expect_value(t, len(src), 5) // the composing run is skipped; media is last
	conv, cerr := convert(Frame_Source{4, src}, a)
	defer converted_destroy(&conv)
	testing.expect_value(t, cerr, lasso.Error.None)
	testing.expect_value(t, conv.frame.revision, u64(4))
	targets := conv.frame.targets
	testing.expect_value(t, len(targets), 5)
	if len(targets) != 5 {
		return
	}
	// Block-local offsets are used as produced: no second subtraction.
	testing.expect_value(t, targets[0], lasso.Target{box = {0, 0, 40, 20}, kind = .Text, id = 7, from = 0, to = 4})
	testing.expect_value(t, targets[1], lasso.Target{box = {50, 0, 90, 20}, kind = .Text, id = 7, from = 5, to = 9})
	testing.expect_value(t, targets[2], lasso.Target{box = {0, 30, 100, 50}, kind = .Text, id = 8, from = 0, to = 12})
	testing.expect_value(t, targets[3], lasso.Target{box = {0, 60, 60, 80}, kind = .Text, id = 8, from = 12, to = 21})
	testing.expect_value(t, targets[4], lasso.Target{box = {120, 0, 150, 30}, kind = .Media, id = 3})
}

@(test)
underflow_saturation_and_arbitrary_ids :: proc(t: ^testing.T) {
	a := context.allocator
	runs := []rl.Geom_Run {
		{bytes = rl.R{3, 5}, rect = rl.IRect{max(i32) - 5, -20, 100, 10}}, // starts before the line start
		{bytes = rl.R{12, 11}, rect = rl.IRect{-50, min(i32), 10, 5}}, // reversed offsets pass through
	}
	rows := []rl.Visual_Row{{line = 0, bytes = rl.R{3, 12}, rect = rl.IRect{0, 0, 1, 1}, runs = runs}}
	blocks := []rl.Block_Ref{{id = max(u64), start = 10}}
	src, err := rl.snapshot_to_targets(rows, nil, blocks, a)
	defer rl.free_slice(src, a)
	testing.expect_value(t, err, rl.Error.None)
	conv, cerr := convert(Frame_Source{0, src}, a)
	defer converted_destroy(&conv)
	testing.expect_value(t, cerr, lasso.Error.None)
	if len(conv.frame.targets) != 2 {
		testing.expect_value(t, len(conv.frame.targets), 2)
		return
	}
	first := conv.frame.targets[0]
	testing.expect_value(t, first.id, max(u64))
	testing.expect_value(t, first.from, uint(0)) // 3 - 10 saturates to 0
	testing.expect_value(t, first.to, uint(0))
	testing.expect_value(t, first.box.x0, max(i32) - 5)
	testing.expect_value(t, first.box.x1, max(i32)) // saturated far edge, not wrapped
	testing.expect_value(t, first.box.y1, i32(-10))
	second := conv.frame.targets[1]
	testing.expect_value(t, second.from, uint(2))
	testing.expect_value(t, second.to, uint(1)) // reversed span is preserved verbatim
	testing.expect_value(t, second.box.y0, min(i32))
	testing.expect_value(t, second.box.y1, min(i32) + 5)
}

@(test)
invalid_line_is_a_producer_error :: proc(t: ^testing.T) {
	a := context.allocator
	rows := []rl.Visual_Row{{line = 5, rect = rl.IRect{0, 0, 1, 1}}}
	blocks := []rl.Block_Ref{{id = 1, start = 0}}
	src, err := rl.snapshot_to_targets(rows, nil, blocks, a)
	testing.expect_value(t, err, rl.Error.Invalid_Data)
	testing.expect_value(t, len(src), 0)
	// An empty frame still converts without touching the allocator.
	conv, cerr := convert(Frame_Source{9, nil}, a)
	testing.expect_value(t, cerr, lasso.Error.None)
	testing.expect_value(t, len(conv.frame.targets), 0)
	testing.expect_value(t, conv.frame.revision, u64(9))
	converted_destroy(&conv)
}

@(test)
real_targets_drive_the_controller_across_revisions :: proc(t: ^testing.T) {
	a := context.allocator
	l: Layout
	layout_a(&l)
	src_a, err := rl.snapshot_to_targets(l.rows[:], l.media[:], l.blocks[:], a)
	testing.expect_value(t, err, rl.Error.None)

	// Revision B: the first line was edited ("Uno. Dos.") and scrolled to a
	// negative origin; only its second run remains visible.
	runs_b := []rl.Geom_Run{{bytes = rl.R{5, 9}, rect = rl.IRect{-30, -5, 40, 20}}}
	rows_b := []rl.Visual_Row{{line = 0, bytes = rl.R{5, 9}, rect = rl.IRect{-30, -5, 40, 20}, runs = runs_b}}
	blocks_b := []rl.Block_Ref{{id = 7, start = 0}}
	src_b, err_b := rl.snapshot_to_targets(rows_b, nil, blocks_b, a)
	testing.expect_value(t, err_b, rl.Error.None)

	c: lasso.Controller
	lasso.controller_init(&c, a)
	defer lasso.controller_destroy(&c)
	_, serr := lasso.controller_start(&c, lasso.Point{0, 0}, u64(1))
	testing.expect_value(t, serr, lasso.Error.None)
	testing.expect_value(t, lasso.controller_move(&c, lasso.Point{300, 0}), lasso.Error.None)
	testing.expect_value(t, lasso.controller_move(&c, lasso.Point{300, 300}), lasso.Error.None)

	// Snapshots own copies of the block text so the sources can be released.
	one_a := strings.clone(ONE)
	ja := strings.clone(JA)
	blocks_snap_a := []lasso.Block{{7, one_a}, {8, ja}}
	uno := strings.clone("Uno. Dos.")
	blocks_snap_b := []lasso.Block{{7, uno}}

	// Crossed revisions: frame A (rev 1) against snapshot B (rev 2) waits.
	ev, rerr := release(&c, lasso.Point{0, 300}, Frame_Source{1, src_a}, lasso.Snapshot{2, blocks_snap_b}, a)
	testing.expect_value(t, rerr, lasso.Error.None)
	testing.expect_value(t, ev.kind, lasso.Event_Kind.None)
	testing.expect_value(t, c.phase, lasso.Phase.Pending)
	// A missing frame waits too.
	ev, rerr = publish(&c, 1, nil, lasso.Snapshot{2, blocks_snap_b}, a)
	testing.expect_value(t, ev.kind, lasso.Event_Kind.None)
	testing.expect_value(t, c.ticks, u8(0))
	// A coherent newer frame and snapshot B: bytes and geometry change on
	// retry; nothing from revision A is used.
	ev, rerr = publish(&c, 1, Frame_Source{2, src_b}, lasso.Snapshot{2, blocks_snap_b}, a)
	testing.expect_value(t, rerr, lasso.Error.None)
	testing.expect_value(t, ev.kind, lasso.Event_Kind.Emitted)
	testing.expect_value(t, ev.token, u64(1))
	testing.expect_value(t, ev.selection.text, " Dos.")
	testing.expect_value(t, ev.selection.crop, lasso.Box{-30, -5, 10, 15})
	testing.expect_value(t, len(ev.selection.media), 0)

	// Release every source; the owned selection stays valid.
	rl.free_slice(src_b, a)
	delete(uno)
	testing.expect_value(t, ev.selection.text, " Dos.")
	lasso.selection_destroy(&ev.selection)

	// Revision A dispatched with matching snapshot A: both lines, joined by
	// one LF, whitespace and Japanese bytes intact, plus the media id.
	_, serr = lasso.controller_start(&c, lasso.Point{0, 0}, nil)
	_ = lasso.controller_move(&c, lasso.Point{300, 0})
	_ = lasso.controller_move(&c, lasso.Point{300, 300})
	ev, rerr = release(&c, lasso.Point{0, 300}, Frame_Source{1, src_a}, lasso.Snapshot{1, blocks_snap_a}, a)
	testing.expect_value(t, rerr, lasso.Error.None)
	testing.expect_value(t, ev.kind, lasso.Event_Kind.Emitted)
	testing.expect_value(t, ev.token, u64(2))
	testing.expect_value(t, ev.selection.text, "One. Two.\n今日は。晴れ！")
	testing.expect_value(t, len(ev.selection.ranges), 2)
	if len(ev.selection.ranges) == 2 {
		testing.expect_value(t, ev.selection.ranges[0], lasso.Text_Range{7, 0, 9})
		testing.expect_value(t, ev.selection.ranges[1], lasso.Text_Range{8, 0, 21})
	}
	testing.expect_value(t, len(ev.selection.media), 1)
	testing.expect_value(t, ev.selection.crop, lasso.Box{0, 0, 150, 80})
	rl.free_slice(src_a, a)
	delete(one_a)
	delete(ja)
	testing.expect_value(t, ev.selection.text, "One. Two.\n今日は。晴れ！")
	lasso.selection_destroy(&ev.selection)
}

@(test)
japanese_row_hit_alone_expands_inside_its_block :: proc(t: ^testing.T) {
	a := context.allocator
	l: Layout
	layout_a(&l)
	src, err := rl.snapshot_to_targets(l.rows[:], l.media[:], l.blocks[:], a)
	defer rl.free_slice(src, a)
	testing.expect_value(t, err, rl.Error.None)
	c: lasso.Controller
	lasso.controller_init(&c, a)
	defer lasso.controller_destroy(&c)
	// A thin polygon over the wrapped second row only (y 62..70).
	_, _ = lasso.controller_start(&c, lasso.Point{0, 62})
	_ = lasso.controller_move(&c, lasso.Point{50, 62})
	blocks := []lasso.Block{{7, ONE}, {8, JA}}
	ev, rerr := release(&c, lasso.Point{25, 70}, Frame_Source{3, src}, lasso.Snapshot{3, blocks}, a)
	defer lasso.selection_destroy(&ev.selection)
	testing.expect_value(t, rerr, lasso.Error.None)
	testing.expect_value(t, ev.kind, lasso.Event_Kind.Emitted)
	// The hit span is (12,21) of block 8; expansion keeps the whole 晴れ！.
	testing.expect_value(t, ev.selection.text, "晴れ！")
	testing.expect_value(t, ev.selection.ranges[0], lasso.Text_Range{8, 12, 21})
	testing.expect_value(t, len(ev.selection.media), 0)
}

@(test)
missing_and_invalid_blocks_through_the_adapter :: proc(t: ^testing.T) {
	a := context.allocator
	l: Layout
	layout_a(&l)
	src, _ := rl.snapshot_to_targets(l.rows[:], l.media[:], l.blocks[:], a)
	defer rl.free_slice(src, a)
	c: lasso.Controller
	lasso.controller_init(&c, a)
	defer lasso.controller_destroy(&c)
	_, _ = lasso.controller_start(&c, lasso.Point{-100, -100})
	_ = lasso.controller_move(&c, lasso.Point{400, -100})
	// Block 8 is missing: unavailable, not a partial English-only result.
	only_7 := []lasso.Block{{7, ONE}}
	ev, rerr := release(&c, lasso.Point{400, 400}, Frame_Source{1, src}, lasso.Snapshot{1, only_7}, a)
	testing.expect_value(t, rerr, lasso.Error.None)
	testing.expect_value(t, ev.kind, lasso.Event_Kind.None)
	testing.expect_value(t, c.phase, lasso.Phase.Pending)
	// Invalid UTF-8 is a hard error and the stroke stays Pending.
	bad := []lasso.Block{{7, ONE}, {8, "ab\xffcd"}}
	ev, rerr = publish(&c, 1, Frame_Source{1, src}, lasso.Snapshot{1, bad}, a)
	testing.expect_value(t, rerr, lasso.Error.Invalid_Utf8)
	testing.expect_value(t, ev.kind, lasso.Event_Kind.None)
	testing.expect_value(t, c.phase, lasso.Phase.Pending)
	testing.expect_value(t, c.ticks, u8(0))
	// Duplicate block ids are invalid data.
	dup := []lasso.Block{{7, ONE}, {8, JA}, {8, JA}}
	_, rerr = publish(&c, 1, Frame_Source{1, src}, lasso.Snapshot{1, dup}, a)
	testing.expect_value(t, rerr, lasso.Error.Invalid_Data)
	// Obsolete tokens never convert or allocate.
	probe: Fail_State
	probe.fail_at = 1
	_, rerr = publish(&c, 99, Frame_Source{1, src}, lasso.Snapshot{1, dup}, fail_allocator(&probe))
	testing.expect_value(t, rerr, lasso.Error.None)
	testing.expect_value(t, probe.count, 0)
}

dispatch_with_retries :: proc(t: ^testing.T, fs: ^Fail_State, src: []rl.Target, loc := #caller_location) -> (errors: int) {
	a := fail_allocator(fs)
	c: lasso.Controller
	lasso.controller_init(&c, a)
	defer lasso.controller_destroy(&c)
	for {
		_, err := lasso.controller_start(&c, lasso.Point{0, 0})
		if err == .None {
			break
		}
		errors += 1
	}
	_ = lasso.controller_move(&c, lasso.Point{300, 0})
	_ = lasso.controller_move(&c, lasso.Point{300, 300})
	blocks := []lasso.Block{{7, ONE}, {8, JA}}
	ev: lasso.Event
	for {
		before := len(lasso.controller_points(&c))
		err: lasso.Error
		ev, err = release(&c, lasso.Point{0, 300}, Frame_Source{1, src}, lasso.Snapshot{1, blocks}, a)
		if err == .None {
			break
		}
		testing.expect_value(t, err, lasso.Error.Out_Of_Memory, loc)
		testing.expect_value(t, c.phase, lasso.Phase.Drawing, loc)
		testing.expect_value(t, len(lasso.controller_points(&c)), before, loc)
		errors += 1
	}
	testing.expect_value(t, ev.kind, lasso.Event_Kind.Emitted, loc)
	testing.expect_value(t, ev.selection.text, "One. Two.\n今日は。晴れ！", loc)
	lasso.selection_destroy(&ev.selection)
	return errors
}

@(test)
every_adapter_allocation_failure_retries_cleanly :: proc(t: ^testing.T) {
	a := context.allocator
	l: Layout
	layout_a(&l)
	src, err := rl.snapshot_to_targets(l.rows[:], l.media[:], l.blocks[:], a)
	defer rl.free_slice(src, a)
	testing.expect_value(t, err, rl.Error.None)
	probe: Fail_State
	testing.expect_value(t, dispatch_with_retries(t, &probe, src), 0)
	testing.expect_value(t, probe.live, 0)
	testing.expect(t, probe.count >= 6) // start, convert, hit, groups, ranges, media, text
	for fail in 1 ..= probe.count {
		s: Fail_State
		s.fail_at = fail
		testing.expect_value(t, dispatch_with_retries(t, &s, src), 1)
		testing.expect_value(t, s.live, 0)
	}
}

// Builds a Pending stroke over real targets: frame rev 1 against snapshot
// rev 2 is unavailable, so release leaves the stroke waiting with ticks 0.
pend :: proc(t: ^testing.T, c: ^lasso.Controller, src: []rl.Target, blocks: []lasso.Block, a: lasso.Allocator, loc := #caller_location) {
	_, serr := lasso.controller_start(c, lasso.Point{0, 0})
	testing.expect_value(t, serr, lasso.Error.None, loc)
	_ = lasso.controller_move(c, lasso.Point{300, 0})
	_ = lasso.controller_move(c, lasso.Point{300, 300})
	ev, rerr := release(c, lasso.Point{0, 300}, Frame_Source{1, src}, lasso.Snapshot{2, blocks}, a)
	testing.expect_value(t, rerr, lasso.Error.None, loc)
	testing.expect_value(t, ev.kind, lasso.Event_Kind.None, loc)
	testing.expect_value(t, c.phase, lasso.Phase.Pending, loc)
}

@(test)
tick_budget_through_the_adapter :: proc(t: ^testing.T) {
	a := context.allocator
	l: Layout
	layout_a(&l)
	src, _ := rl.snapshot_to_targets(l.rows[:], l.media[:], l.blocks[:], a)
	defer rl.free_slice(src, a)
	blocks := []lasso.Block{{7, ONE}, {8, JA}}
	c: lasso.Controller
	lasso.controller_init(&c, a)
	defer lasso.controller_destroy(&c)

	// Tick 1 with a coherent surface emits; the stroke is consumed once.
	pend(t, &c, src, blocks, a)
	ev, err := tick(&c, 1, Frame_Source{1, src}, lasso.Snapshot{1, blocks}, a)
	testing.expect_value(t, err, lasso.Error.None)
	testing.expect_value(t, ev.kind, lasso.Event_Kind.Emitted)
	testing.expect_value(t, ev.token, u64(1))
	testing.expect_value(t, ev.selection.text, "One. Two.\n今日は。晴れ！")
	lasso.selection_destroy(&ev.selection)
	ev, err = tick(&c, 1, Frame_Source{1, src}, lasso.Snapshot{1, blocks}, a)
	testing.expect_value(t, ev.kind, lasso.Event_Kind.None) // emit once
	testing.expect_value(t, c.phase, lasso.Phase.Idle)

	// Tick 2 emits after one unavailable tick (crossed revisions).
	pend(t, &c, src, blocks, a) // token 2
	ev, err = tick(&c, 2, Frame_Source{1, src}, lasso.Snapshot{2, blocks}, a)
	testing.expect_value(t, ev.kind, lasso.Event_Kind.None)
	testing.expect_value(t, c.ticks, u8(1))
	ev, err = tick(&c, 2, Frame_Source{2, src}, lasso.Snapshot{2, blocks}, a)
	testing.expect_value(t, err, lasso.Error.None)
	testing.expect_value(t, ev.kind, lasso.Event_Kind.Emitted)
	testing.expect_value(t, ev.token, u64(2))
	lasso.selection_destroy(&ev.selection)

	// Two unavailable ticks (absent frame, then absent snapshot): one
	// Stale_Layout cancellation, then silence.
	pend(t, &c, src, blocks, a) // token 3
	ev, _ = tick(&c, 3, nil, lasso.Snapshot{1, blocks}, a)
	testing.expect_value(t, ev.kind, lasso.Event_Kind.None)
	ev, _ = tick(&c, 3, Frame_Source{1, src}, nil, a)
	testing.expect_value(t, ev.kind, lasso.Event_Kind.Cancelled)
	testing.expect_value(t, ev.reason, lasso.Cancel_Reason.Stale_Layout)
	testing.expect_value(t, ev.token, u64(3))
	ev, _ = tick(&c, 3, Frame_Source{1, src}, lasso.Snapshot{1, blocks}, a)
	testing.expect_value(t, ev.kind, lasso.Event_Kind.None)

	// A missing hit block is unavailability, so it spends the budget too.
	pend(t, &c, src, blocks, a) // token 4
	only_7 := []lasso.Block{{7, ONE}}
	ev, _ = tick(&c, 4, Frame_Source{1, src}, lasso.Snapshot{1, only_7}, a)
	testing.expect_value(t, ev.kind, lasso.Event_Kind.None)
	ev, _ = tick(&c, 4, Frame_Source{1, src}, lasso.Snapshot{1, only_7}, a)
	testing.expect_value(t, ev.reason, lasso.Cancel_Reason.Stale_Layout)
}

@(test)
tick_hard_errors_and_oom_keep_the_budget :: proc(t: ^testing.T) {
	a := context.allocator
	l: Layout
	layout_a(&l)
	src, _ := rl.snapshot_to_targets(l.rows[:], l.media[:], l.blocks[:], a)
	defer rl.free_slice(src, a)
	blocks := []lasso.Block{{7, ONE}, {8, JA}}
	// Both the adapter and the controller allocate on the final tick.
	// Exclude setup, but retain ownership accounting for the pending stroke.
	probe: Fail_State
	tracked := fail_allocator(&probe)
	c: lasso.Controller
	lasso.controller_init(&c, tracked)
	defer lasso.controller_destroy(&c)

	// Measure the allocations of a successful final tick.
	pend(t, &c, src, blocks, a)
	_, _ = tick(&c, 1, nil, lasso.Snapshot{1, blocks}, a)
	testing.expect_value(t, c.ticks, u8(1))
	probe.count = 0
	ev, err := tick(&c, 1, Frame_Source{1, src}, lasso.Snapshot{1, blocks}, tracked)
	testing.expect_value(t, err, lasso.Error.None)
	testing.expect_value(t, ev.kind, lasso.Event_Kind.Emitted)
	lasso.selection_destroy(&ev.selection)
	testing.expect_value(t, probe.live, 0)
	total := probe.count
	testing.expect(t, total >= 2)

	for fail in 1 ..= total {
		lasso.controller_destroy(&c)
		lasso.controller_init(&c, tracked)
		pend(t, &c, src, blocks, a)
		_, _ = tick(&c, 1, nil, lasso.Snapshot{1, blocks}, a)
		pending_live := probe.live
		probe.count = 0
		probe.fail_at = fail
		ev, err = tick(&c, 1, Frame_Source{1, src}, lasso.Snapshot{1, blocks}, tracked)
		probe.fail_at = 0
		testing.expect_value(t, err, lasso.Error.Out_Of_Memory)
		testing.expect_value(t, ev.kind, lasso.Event_Kind.None)
		testing.expect_value(t, c.phase, lasso.Phase.Pending)
		testing.expect_value(t, c.ticks, u8(1))
		testing.expect_value(t, probe.live, pending_live)
		// Invalid UTF-8 is a hard error, not unavailability: no cancel.
		bad := []lasso.Block{{7, ONE}, {8, "ab\xffcd"}}
		ev, err = tick(&c, 1, Frame_Source{1, src}, lasso.Snapshot{1, bad}, a)
		testing.expect_value(t, err, lasso.Error.Invalid_Utf8)
		testing.expect_value(t, ev.kind, lasso.Event_Kind.None)
		testing.expect_value(t, c.ticks, u8(1))
		// The retry succeeds and emits once.
		ev, err = tick(&c, 1, Frame_Source{1, src}, lasso.Snapshot{1, blocks}, a)
		testing.expect_value(t, ev.kind, lasso.Event_Kind.Emitted)
		lasso.selection_destroy(&ev.selection)
		testing.expect_value(t, probe.live, 0)
	}
}

@(test)
obsolete_and_duplicate_inputs_allocate_nothing :: proc(t: ^testing.T) {
	a := context.allocator
	l: Layout
	layout_a(&l)
	src, _ := rl.snapshot_to_targets(l.rows[:], l.media[:], l.blocks[:], a)
	defer rl.free_slice(src, a)
	blocks := []lasso.Block{{7, ONE}, {8, JA}}
	c: lasso.Controller
	lasso.controller_init(&c, a)
	defer lasso.controller_destroy(&c)
	probe: Fail_State
	probe.fail_at = 1
	fa := fail_allocator(&probe)
	good := Frame_Source{1, src}
	snap := lasso.Snapshot{1, blocks}
	// Idle: every entry point is silent and allocation-free.
	ev, err := tick(&c, 0, good, snap, fa)
	testing.expect_value(t, ev.kind, lasso.Event_Kind.None)
	testing.expect_value(t, err, lasso.Error.None)
	_, err = publish(&c, 0, good, snap, fa)
	testing.expect_value(t, err, lasso.Error.None)
	_, err = release(&c, lasso.Point{1, 1}, good, snap, fa)
	testing.expect_value(t, err, lasso.Error.None)
	// Pending: a stale token on tick, then a duplicate release.
	pend(t, &c, src, blocks, a)
	_, err = tick(&c, 99, good, snap, fa)
	testing.expect_value(t, err, lasso.Error.None)
	_, err = tick(&c, 0, good, snap, fa)
	testing.expect_value(t, err, lasso.Error.None)
	_, err = release(&c, lasso.Point{5, 5}, good, snap, fa)
	testing.expect_value(t, err, lasso.Error.None)
	testing.expect_value(t, probe.count, 0)
	testing.expect_value(t, c.phase, lasso.Phase.Pending)
	testing.expect_value(t, len(lasso.controller_points(&c)), 4) // no endpoint appended
}

@(test)
unready_sources_are_not_converted :: proc(t: ^testing.T) {
	a := context.allocator
	l: Layout
	layout_a(&l)
	src, _ := rl.snapshot_to_targets(l.rows[:], l.media[:], l.blocks[:], a)
	defer rl.free_slice(src, a)
	blocks := []lasso.Block{{7, ONE}, {8, JA}}
	c: lasso.Controller
	lasso.controller_init(&c, a)
	defer lasso.controller_destroy(&c)
	pend(t, &c, src, blocks, a)
	// With fail_at=1 any conversion would fail; absent or crossed inputs
	// must instead stay silently unavailable with zero allocations.
	probe: Fail_State
	probe.fail_at = 1
	fa := fail_allocator(&probe)
	_, err := publish(&c, 1, Frame_Source{1, src}, lasso.Snapshot{2, blocks}, fa) // crossed
	testing.expect_value(t, err, lasso.Error.None)
	_, err = publish(&c, 1, Frame_Source{1, src}, nil, fa) // no snapshot
	testing.expect_value(t, err, lasso.Error.None)
	_, err = tick(&c, 1, nil, lasso.Snapshot{1, blocks}, fa) // no frame
	testing.expect_value(t, err, lasso.Error.None)
	testing.expect_value(t, probe.count, 0)
	testing.expect_value(t, c.ticks, u8(1))
	// A short polygon cancels Invalid_Polygon without converting.
	lasso.controller_destroy(&c)
	lasso.controller_init(&c, a)
	_, _ = lasso.controller_start(&c, lasso.Point{0, 0})
	ev, rerr := release(&c, nil, Frame_Source{1, src}, lasso.Snapshot{1, blocks}, fa)
	testing.expect_value(t, rerr, lasso.Error.None)
	testing.expect_value(t, ev.reason, lasso.Cancel_Reason.Invalid_Polygon)
	testing.expect_value(t, probe.count, 0)
	// A coherent pair is still converted, so it allocates and can fail.
	pend(t, &c, src, blocks, a)
	_, err = publish(&c, 2, Frame_Source{1, src}, lasso.Snapshot{1, blocks}, fa)
	testing.expect_value(t, err, lasso.Error.Out_Of_Memory)
	testing.expect_value(t, probe.count, 1)
}

@(test)
corrupt_target_kind_is_invalid_data :: proc(t: ^testing.T) {
	src := []rl.Target{{kind = rl.Segment_Kind(7), id = 1, rect = rl.IRect{0, 0, 10, 10}}}
	probe: Fail_State
	conv, err := convert(Frame_Source{1, src}, fail_allocator(&probe))
	testing.expect_value(t, err, lasso.Error.Invalid_Data)
	testing.expect_value(t, len(conv.frame.targets), 0)
	testing.expect_value(t, probe.live, 0)
}
