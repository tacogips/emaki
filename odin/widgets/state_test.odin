#+test
package widgets

import "core:testing"
import "core:mem"
import "core:math"

// Exhaustion rejects a replacement without disturbing the published scene.
@(test)
generation_exhaustion_preserves_scene :: proc(t: ^testing.T) {
	s: State
	testing.expect_value(t, init(&s, context.allocator), Error.None)
	defer close(&s)
	items := [?]Item{button(7, "x", 9)}
	rows := [?]Row{toolbar({0, 0}, {0, 0, 64, 64}, items[:])}
	metrics := [?]Metric{{8, 16}}
	testing.expect_value(t, stage(&s, {64, 64}, 1, rows[:], metrics[:]), Error.None)
	_, err := publish(&s)
	testing.expect_value(t, err, Error.None)
	s.generation = max(u64)
	items[0] = button(8, "replacement", 10)
	testing.expect_value(t, stage(&s, {64, 64}, 1, rows[:], metrics[:]), Error.Exhausted)
	b, ok := box(&s, 0)
	snapshot := inspect(&s)
	testing.expect(t, ok && b.id == 7 && b.action == 9 && !snapshot.staged && snapshot.generation == max(u64))
}

// Leaving the host clears hover without consuming capture; reentry can still
// complete the same gesture, whereas deactivation must cancel it.
@(test)
leave_reentry_and_deactivation :: proc(t: ^testing.T) {
	s: State
	testing.expect_value(t, init(&s, context.allocator), Error.None)
	defer close(&s)
	items := [?]Item{button(7, "x", 9)}
	rows := [?]Row{toolbar({0, 0}, {0, 0, 64, 64}, items[:])}
	metrics := [?]Metric{{8, 16}}
	testing.expect_value(t, stage(&s, {64, 64}, 1, rows[:], metrics[:]), Error.None)
	_, err := publish(&s)
	testing.expect_value(t, err, Error.None)
	_, _ = event(&s, {.Down, {12, 12}})
	r: Result
	r, err = event(&s, {.Leave, {}})
	snapshot := inspect(&s)
	testing.expect(t, err == .None && r.changed && r.effects.count == 0 && !snapshot.has_pointer && snapshot.hot == 0 && snapshot.capture == 7 && snapshot.armed == 7 && snapshot.pressed == 0)
	_, _ = event(&s, {.Move, {12, 12}})
	r, err = event(&s, {.Up, {12, 12}})
	testing.expect(t, err == .None && r.activated && r.activation.id == 7 && r.activation.action == 9)
	_, _ = event(&s, {.Down, {12, 12}})
	r, err = event(&s, {.Deactivate, {}})
	snapshot = inspect(&s)
	testing.expect(t, err == .None && r.changed && !snapshot.active && !snapshot.has_pointer && snapshot.capture == 0 && snapshot.armed == 0 && snapshot.focus == 0)
	_, _ = event(&s, {.Activate, {}})
	r, err = event(&s, {.Up, {12, 12}})
	testing.expect(t, err == .None && !r.activated && !r.changed && r.effects.count == 0)
}

// A nonfinite captured release cancels exactly once and clears the pointer;
// republishing must not resurrect hover from the old coordinates.
@(test)
nonfinite_release_clears_hover_across_publication :: proc(t: ^testing.T) {
	s: State
	testing.expect_value(t, init(&s, context.allocator), Error.None)
	defer close(&s)
	items := [?]Item{button(7, "x", 9)}
	rows := [?]Row{toolbar({0, 0}, {0, 0, 64, 64}, items[:])}
	metrics := [?]Metric{{8, 16}}
	testing.expect_value(t, stage(&s, {64, 64}, 1, rows[:], metrics[:]), Error.None)
	_, _ = publish(&s)
	down, down_err := event(&s, {.Down, {12, 12}})
	delivered_down := false
	for effect in down.effects.items[:down.effects.count] {
		if effect.kind == .Down && effect.positional && effect.id == 7 {
			delivered_down = true
		}
	}
	testing.expect(t, down_err == .None && delivered_down && inspect(&s).armed == 7 && inspect(&s).armed_action == 9)
	r, err := event(&s, {.Up, {f32(math.nan_f64()), 12}})
	snapshot := inspect(&s)
	testing.expect(t, err == .None && !r.activated && r.effects.count == 1 && r.effects.items[0].kind == .Cancel && r.effects.items[0].id == 7)
	testing.expect(t, !snapshot.has_pointer && snapshot.hot == 0 && snapshot.capture == 0 && snapshot.armed == 0 && snapshot.focus == 7)
	testing.expect_value(t, stage(&s, {64, 64}, 1, rows[:], metrics[:]), Error.None)
	_, err = publish(&s)
	snapshot = inspect(&s)
	testing.expect(t, err == .None && !snapshot.has_pointer && snapshot.hot == 0 && snapshot.focus == 7)
	r, err = event(&s, {.Up, {12, 12}})
	testing.expect(t, err == .None && !r.activated && !r.changed && r.effects.count == 0)
}

@(test)
publication_swaps_only_after_success :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	s: State
	testing.expect_value(t, init(&s, mem.tracking_allocator(&track)), Error.None)
	items := [?]Item{button(1, "one", 10)}
	rows := [?]Row{toolbar({0, 0}, {0, 0, 64, 64}, items[:])}
	metrics := [?]Metric{{8, 16}}
	testing.expect_value(t, stage(&s, {64, 64}, 1, rows[:], metrics[:]), Error.None)
	testing.expect_value(t, box_count(&s), 0)
	r, err := publish(&s)
	testing.expect(t, err == .None && r.changed && r.generation == 1)
	b, ok := box(&s, 0)
	testing.expect(t, ok && b.id == 1 && b.action == 10)
	items[0] = button(2, "two", 20)
	testing.expect_value(t, stage(&s, {64, 64}, 1, rows[:], metrics[:]), Error.None)
	b, ok = box(&s, 0)
	testing.expect(t, ok && b.id == 1)
	testing.expect_value(t, discard(&s), Error.None)
	b, ok = box(&s, 0)
	testing.expect(t, ok && b.id == 1 && inspect(&s).generation == 1)
	testing.expect_value(t, stage(&s, {64, 64}, 1, rows[:], metrics[:]), Error.None)
	r, err = publish(&s)
	b, ok = box(&s, 0)
	testing.expect(t, err == .None && r.generation == 2 && ok && b.id == 2)
	_, err = close(&s)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

State_Test_Fault :: struct { backing: mem.Allocator, fail: bool, fail_at: int, attempts: int }

// Once a scene is published, a complete pointer gesture must not allocate.
@(test)
independent_gesture_does_not_allocate :: proc(t: ^testing.T) {
	fault := State_Test_Fault{backing = context.allocator}
	allocator := mem.Allocator{procedure = state_test_allocator_proc, data = &fault}
	s: State
	testing.expect_value(t, init(&s, allocator), Error.None)
	defer close(&s)
	items := [?]Item{button(7, "再生", 9)}
	rows := [?]Row{toolbar({0, 0}, {0, 0, 64, 64}, items[:])}
	metrics := [?]Metric{{8, 16}}
	testing.expect_value(t, stage(&s, {64, 64}, 1, rows[:], metrics[:]), Error.None)
	_, err := publish(&s)
	testing.expect_value(t, err, Error.None)
	fault.attempts = 0
	fault.fail = true
	_, move_err := event(&s, {.Move, {12, 12}})
	_, down_err := event(&s, {.Down, {12, 12}})
	_, drag_err := event(&s, {.Move, {25, 12}})
	_, back_err := event(&s, {.Move, {12, 12}})
	r, up_err := event(&s, {.Up, {12, 12}})
	fault.fail = false
	testing.expect(t, move_err == .None && down_err == .None && drag_err == .None && back_err == .None && up_err == .None)
	testing.expect(t, r.activated && r.activation.generation == 1 && r.activation.id == 7 && r.activation.action == 9)
	testing.expect_value(t, fault.attempts, 0)
}

// A failed replacement must preserve the published table and generation, and
// leave the owner usable for a subsequent successful replacement.
@(test)
replacement_stage_failure_preserves_live :: proc(t: ^testing.T) {
	completed := false
	failed := 0
	for ordinal in 1..=128 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		fault := State_Test_Fault{backing = mem.tracking_allocator(&track)}
		allocator := mem.Allocator{procedure = state_test_allocator_proc, data = &fault}
		s: State
		testing.expect_value(t, init(&s, allocator), Error.None)
		items := [?]Item{button(7, "old", 9)}
		rows := [?]Row{toolbar({0, 0}, {0, 0, 128, 64}, items[:])}
		metrics := [?]Metric{{8, 16}, {8, 16}, {8, 16}, {8, 16}}
		testing.expect_value(t, stage(&s, {128, 64}, 1, rows[:], metrics[:1]), Error.None)
		_, err := publish(&s)
		testing.expect_value(t, err, Error.None)
		replacement := [?]Item{button(11, "a", 1), button(12, "b", 2), button(13, "c", 3), button(14, "d", 4)}
		rows[0] = toolbar({0, 0}, {0, 0, 128, 64}, replacement[:])
		fault.attempts = 0
		fault.fail_at = ordinal
		err = stage(&s, {128, 64}, 1, rows[:], metrics[:])
		fault.fail_at = 0
		if err == .None {
			completed = true
		} else {
			failed += 1
			testing.expect_value(t, err, Error.Allocation)
			snapshot := inspect(&s)
			old, ok := box(&s, 0)
			testing.expect(t, snapshot.initialized && !snapshot.staged && snapshot.generation == 1)
			testing.expect(t, box_count(&s) == 1 && ok && old.id == 7 && old.action == 9)
			testing.expect_value(t, staged_box_count(&s), 0)
			testing.expect_value(t, stage(&s, {128, 64}, 1, rows[:], metrics[:]), Error.None)
		}
		result, publish_err := publish(&s)
		last, ok := box(&s, 3)
		testing.expect(t, publish_err == .None && result.generation == 2 && box_count(&s) == 4 && ok && last.id == 14)
		_, close_err := close(&s)
		testing.expect_value(t, close_err, Error.None)
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
		if completed { break }
	}
	testing.expect(t, completed && failed > 0)
}

state_test_allocator_proc :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	f := (^State_Test_Fault)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		f.attempts += 1
		if f.fail || (f.fail_at > 0 && f.attempts == f.fail_at) { return nil, .Out_Of_Memory }
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

// Each fresh owner starts without retained builder capacity, so the sweep also
// reaches failures after the box allocation. A failed stage must be retryable.
@(test)
stage_allocation_failure_sweep :: proc(t: ^testing.T) {
	completed := false
	failed_ordinals := 0
	for ordinal in 1..=128 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		fault := State_Test_Fault{backing = mem.tracking_allocator(&track)}
		allocator := mem.Allocator{procedure = state_test_allocator_proc, data = &fault}
		s: State
		testing.expect_value(t, init(&s, allocator), Error.None)
		items := [?]Item{button(7, "再生", 9), disabled(button(8, "再生", 10))}
		rows := [?]Row{toolbar({0, 0}, {0, 0, 64, 64}, items[:])}
		metrics := [?]Metric{{8, 16}, {8, 16}}
		fault.attempts = 0
		fault.fail_at = ordinal
		err := stage(&s, {64, 64}, 1, rows[:], metrics[:])
		fault.fail_at = 0
		if err == .None {
			completed = true
		} else {
			failed_ordinals += 1
			testing.expect_value(t, err, Error.Allocation)
			snapshot := inspect(&s)
			testing.expect(t, snapshot.initialized && !snapshot.staged && snapshot.generation == 0)
			testing.expect_value(t, staged_box_count(&s), 0)
			testing.expect_value(t, stage(&s, {64, 64}, 1, rows[:], metrics[:]), Error.None)
		}
		testing.expect_value(t, staged_box_count(&s), 2)
		_, close_err := close(&s)
		testing.expect_value(t, close_err, Error.None)
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
		if completed { break }
	}
	testing.expect(t, completed && failed_ordinals > 1)
}

@(test)
validation_does_not_allocate :: proc(t: ^testing.T) {
	items := [?]Item{button(1, "再生", 1), disabled(button(2, "再生", 2))}
	rows := [?]Row{toolbar({0, 0}, {0, 0, 10, 10}, items[:])}
	fault := State_Test_Fault{backing = context.allocator, fail = true}
	previous := context.allocator
	context.allocator = {procedure = state_test_allocator_proc, data = &fault}
	valid := validate({10, 10}, 1, rows[:])
	items[1].id = 1
	duplicate := validate({10, 10}, 1, rows[:])
	context.allocator = previous
	testing.expect_value(t, valid, Error.None)
	testing.expect_value(t, duplicate, Error.Duplicate_ID)
	testing.expect_value(t, fault.attempts, 0)
}

@(test)
state_init_failure_retry_and_cleanup :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	fault := State_Test_Fault{backing = mem.tracking_allocator(&track), fail = true}
	allocator := mem.Allocator{procedure = state_test_allocator_proc, data = &fault}
	state: State
	testing.expect_value(t, init(&state, allocator), Error.Allocation)
	testing.expect_value(t, fault.attempts, 1)
	testing.expect(t, !inspect(&state).initialized && !inspect(&state).closed)
	testing.expect_value(t, len(track.allocation_map), 0)
	fault.fail = false
	testing.expect_value(t, init(&state, allocator), Error.None)
	testing.expect(t, inspect(&state).initialized)
	_, err := close(&state)
	testing.expect_value(t, err, Error.None)
	_, err = close(&state)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
state_lifecycle :: proc(t: ^testing.T) {
	state: State
	testing.expect_value(t, init(nil, context.allocator), Error.Not_Initialized)
	testing.expect_value(t, init(&state, {}), Error.Invalid_Allocator)
	testing.expect(t, !inspect(&state).initialized)
	result, err := close(&state)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, !result.changed && !inspect(&state).closed)
	testing.expect_value(t, init(&state, context.allocator), Error.None)
	snapshot := inspect(&state)
	testing.expect(t, snapshot.initialized && snapshot.active && !snapshot.closed)
	testing.expect_value(t, init(&state, context.allocator), Error.Already_Initialized)
	result, err = close(&state)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, result.changed && result.effects.count == 0)
	snapshot = inspect(&state)
	testing.expect(t, snapshot.closed && !snapshot.initialized && !snapshot.active)
	result, err = close(&state)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, !result.changed)
	testing.expect_value(t, init(&state, context.allocator), Error.Closed)
}

@(test)
stage_discard_and_failure_rollback :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	fault := State_Test_Fault{backing = mem.tracking_allocator(&track)}
	allocator := mem.Allocator{procedure = state_test_allocator_proc, data = &fault}
	s: State
	testing.expect_value(t, init(&s, allocator), Error.None)
	items := [?]Item{button(1, "same", 10), disabled(button(2, "same", 20))}
	rows := [?]Row{toolbar({0, 0}, {0, 0, 100, 40}, items[:])}
	metrics := [?]Metric{{4, 8}, {4, 8}}
	fault.fail = true
	testing.expect_value(t, stage(&s, {100, 40}, 1, rows[:], metrics[:]), Error.Allocation)
	testing.expect(t, !inspect(&s).staged)
	fault.fail = false
	testing.expect_value(t, stage(&s, {100, 40}, 1, rows[:], metrics[:]), Error.None)
	testing.expect(t, inspect(&s).staged)
	testing.expect_value(t, staged_box_count(&s), 2)
	b, ok := staged_box(&s, 1)
	testing.expect(t, ok && b.id == 2 && b.action == 20 && b.disabled)
	testing.expect_value(t, stage(&s, {100, 40}, 1, rows[:], metrics[:]), Error.Already_Staged)
	testing.expect_value(t, discard(&s), Error.None)
	testing.expect(t, !inspect(&s).staged && staged_box_count(&s) == 0)
	testing.expect_value(t, discard(&s), Error.Not_Staged)
	testing.expect_value(t, stage(&s, {100, 40}, 1, rows[:], metrics[:]), Error.None)
	_, err := close(&s)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
gesture_release_and_action_change :: proc(t: ^testing.T) {
	s: State
	testing.expect_value(t, init(&s, context.allocator), Error.None)
	defer close(&s)
	items := [?]Item{button(7, "x", 9)}
	rows := [?]Row{toolbar({0, 0}, {0, 0, 64, 64}, items[:])}
	metrics := [?]Metric{{8, 16}}
	testing.expect_value(t, stage(&s, {64, 64}, 1, rows[:], metrics[:]), Error.None)
	_, _ = publish(&s)
	_, _ = event(&s, {.Down, {12, 12}})
	_, _ = event(&s, {.Move, {25, 12}})
	r, _ := event(&s, {.Up, {25, 12}})
	testing.expect(t, !r.activated && inspect(&s).armed == 0)
	_, _ = event(&s, {.Down, {12, 12}})
	_, _ = event(&s, {.Move, {25, 12}})
	_, _ = event(&s, {.Move, {12, 12}})
	r, _ = event(&s, {.Up, {12, 12}})
	testing.expect(t, r.activated && r.activation.id == 7 && r.activation.action == 9)
	delivered_up := false
	for effect in r.effects.items[:r.effects.count] {
		if effect.kind == .Up && effect.positional && effect.id == 7 {
			delivered_up = true
		}
	}
	testing.expect(t, delivered_up)
	_, _ = event(&s, {.Down, {12, 12}})
	items[0].action = 10
	testing.expect_value(t, stage(&s, {64, 64}, 1, rows[:], metrics[:]), Error.None)
	r, _ = publish(&s)
	testing.expect(t, r.follow_up.count == 1 && inspect(&s).capture == 0)
	r, _ = event(&s, {.Up, {12, 12}})
	testing.expect(t, !r.activated)
}

// Literal coordinates are derived from the contract's 8pt padding and the
// 8pt metric, not from the boxes returned by the implementation.
@(test)
independent_edge_and_stale_release_controls :: proc(t: ^testing.T) {
	s: State
	testing.expect_value(t, init(&s, context.allocator), Error.None)
	defer close(&s)
	items := [?]Item{button(7, "x", 9)}
	rows := [?]Row{toolbar({0, 0}, {0, 0, 64, 64}, items[:])}
	metrics := [?]Metric{{8, 16}}
	testing.expect_value(t, stage(&s, {64, 64}, 1, rows[:], metrics[:]), Error.None)
	_, err := publish(&s)
	testing.expect_value(t, err, Error.None)
	r: Result
	r, err = event(&s, {.Move, {24, 12}})
	testing.expect(t, err == .None && !r.changed && r.effects.count == 0 && inspect(&s).hot == 0 && !inspect(&s).pointer_intent)
	r, err = event(&s, {.Down, {12, 12}})
	testing.expect(t, err == .None && !r.activated && inspect(&s).capture == 7 && inspect(&s).armed == 7)
	r, err = event(&s, {.Up, {25, 12}})
	testing.expect(t, err == .None && !r.activated && inspect(&s).capture == 0 && inspect(&s).armed == 0)
	r, err = event(&s, {.Up, {12, 12}})
	testing.expect(t, err == .None && !r.activated && !r.changed && r.effects.count == 0)
}

// The clip is [10,20) on x; its right edge is outside even though the
// underlying button extends to x=24. A new gesture inside remains eligible.
@(test)
independent_clipped_release_boundary :: proc(t: ^testing.T) {
	s: State
	testing.expect_value(t, init(&s, context.allocator), Error.None)
	defer close(&s)
	items := [?]Item{button(7, "x", 9)}
	rows := [?]Row{toolbar({0, 0}, {10, 0, 20, 64}, items[:])}
	metrics := [?]Metric{{8, 16}}
	testing.expect_value(t, stage(&s, {64, 64}, 1, rows[:], metrics[:]), Error.None)
	_, err := publish(&s)
	testing.expect_value(t, err, Error.None)
	_, err = event(&s, {.Down, {10, 12}})
	testing.expect(t, err == .None && inspect(&s).armed == 7)
	r, release_err := event(&s, {.Up, {20, 12}})
	testing.expect(t, release_err == .None && !r.activated && inspect(&s).armed == 0)
	_, err = event(&s, {.Down, {10, 12}})
	testing.expect_value(t, err, Error.None)
	r, release_err = event(&s, {.Up, {19, 12}})
	testing.expect(t, release_err == .None && r.activated && r.activation.id == 7 && r.activation.action == 9)
}

@(test)
independent_disable_reenable_does_not_revive_arm :: proc(t: ^testing.T) {
	s: State
	testing.expect_value(t, init(&s, context.allocator), Error.None)
	defer close(&s)
	items := [?]Item{button(7, "x", 9)}
	rows := [?]Row{toolbar({0, 0}, {0, 0, 64, 64}, items[:])}
	metrics := [?]Metric{{8, 16}}
	testing.expect_value(t, stage(&s, {64, 64}, 1, rows[:], metrics[:]), Error.None)
	_, err := publish(&s)
	testing.expect_value(t, err, Error.None)
	_, err = event(&s, {.Down, {12, 12}})
	testing.expect(t, err == .None && inspect(&s).armed == 7)
	items[0] = disabled(items[0])
	testing.expect_value(t, stage(&s, {64, 64}, 1, rows[:], metrics[:]), Error.None)
	_, err = publish(&s)
	testing.expect(t, err == .None && inspect(&s).capture == 0 && inspect(&s).armed == 0 && inspect(&s).hot == 0)
	items[0] = button(7, "x", 9)
	testing.expect_value(t, stage(&s, {64, 64}, 1, rows[:], metrics[:]), Error.None)
	_, err = publish(&s)
	testing.expect(t, err == .None && inspect(&s).armed == 0)
	r: Result
	r, err = event(&s, {.Up, {12, 12}})
	testing.expect(t, err == .None && !r.activated)
	_, err = event(&s, {.Down, {12, 12}})
	testing.expect_value(t, err, Error.None)
	r, err = event(&s, {.Up, {12, 12}})
	testing.expect(t, err == .None && r.activated && r.activation.generation == 3 && r.activation.id == 7 && r.activation.action == 9)
}

// A failed replacement must preserve the old captured gesture, including its
// original action, even when staging fails after earlier allocations succeed.
@(test)
independent_failed_stage_preserves_captured_gesture :: proc(t: ^testing.T) {
	completed := false
	failures := 0
	for ordinal in 1..=128 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		fault := State_Test_Fault{backing = mem.tracking_allocator(&track)}
		allocator := mem.Allocator{procedure = state_test_allocator_proc, data = &fault}
		s: State
		testing.expect_value(t, init(&s, allocator), Error.None)
		original := [?]Item{button(7, "original", 9)}
		rows := [?]Row{toolbar({0, 0}, {0, 0, 128, 64}, original[:])}
		original_metrics := [?]Metric{{8, 16}}
		testing.expect_value(t, stage(&s, {128, 64}, 1, rows[:], original_metrics[:]), Error.None)
		_, err := publish(&s)
		testing.expect_value(t, err, Error.None)
		_, err = event(&s, {.Down, {12, 12}})
		testing.expect(t, err == .None && inspect(&s).capture == 7 && inspect(&s).armed == 7)
		replacement := [?]Item{button(7, "changed", 10), button(8, "second", 11), button(9, "third", 12), button(10, "fourth", 13)}
		metrics := [?]Metric{{8, 16}, {8, 16}, {8, 16}, {8, 16}}
		rows[0] = toolbar({0, 0}, {0, 0, 128, 64}, replacement[:])
		fault.attempts = 0
		fault.fail_at = ordinal
		err = stage(&s, {128, 64}, 1, rows[:], metrics[:])
		fault.fail_at = 0
		if err == .None {
			completed = true
			testing.expect_value(t, discard(&s), Error.None)
		} else {
			failures += 1
			testing.expect_value(t, err, Error.Allocation)
		}
		snapshot := inspect(&s)
		testing.expect(t, !snapshot.staged && snapshot.generation == 1 && snapshot.capture == 7 && snapshot.armed == 7 && snapshot.armed_action == 9 && snapshot.focus == 7 && snapshot.hot == 7 && snapshot.pressed == 7)
		r, release_err := event(&s, {.Up, {12, 12}})
		testing.expect(t, release_err == .None && r.activated && r.activation.generation == 1 && r.activation.id == 7 && r.activation.action == 9)
		r, release_err = event(&s, {.Up, {12, 12}})
		testing.expect(t, release_err == .None && !r.activated && r.effects.count == 0)
		_, err = close(&s)
		testing.expect_value(t, err, Error.None)
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
		if completed { break }
	}
	testing.expect(t, completed && failures > 0)
}

// Reintroducing an identical ID after removal must not resurrect its old arm.
@(test)
independent_remove_reinsert_does_not_revive_arm :: proc(t: ^testing.T) {
	s: State
	testing.expect_value(t, init(&s, context.allocator), Error.None)
	defer close(&s)
	items := [?]Item{button(7, "same", 9)}
	rows := [?]Row{toolbar({0, 0}, {0, 0, 64, 64}, items[:])}
	metrics := [?]Metric{{8, 16}}
	testing.expect_value(t, stage(&s, {64, 64}, 1, rows[:], metrics[:]), Error.None)
	_, err := publish(&s)
	testing.expect_value(t, err, Error.None)
	_, err = event(&s, {.Down, {12, 12}})
	testing.expect(t, err == .None && inspect(&s).capture == 7 && inspect(&s).armed == 7)
	rows[0] = toolbar({0, 0}, {0, 0, 64, 64}, items[:0])
	testing.expect_value(t, stage(&s, {64, 64}, 1, rows[:], metrics[:0]), Error.None)
	_, err = publish(&s)
	testing.expect(t, err == .None && inspect(&s).capture == 0 && inspect(&s).armed == 0)
	rows[0] = toolbar({0, 0}, {0, 0, 64, 64}, items[:])
	testing.expect_value(t, stage(&s, {64, 64}, 1, rows[:], metrics[:]), Error.None)
	_, err = publish(&s)
	testing.expect_value(t, err, Error.None)
	r, release_err := event(&s, {.Up, {12, 12}})
	testing.expect(t, release_err == .None && !r.activated && r.effects.count == 0)
	_, err = event(&s, {.Down, {12, 12}})
	testing.expect_value(t, err, Error.None)
	r, release_err = event(&s, {.Up, {12, 12}})
	testing.expect(t, release_err == .None && r.activated && r.activation.generation == 3 && r.activation.id == 7 && r.activation.action == 9)
}

// Reordering preserves the arm by ID, but the release must hit its new box.
@(test)
independent_reorder_captured_target :: proc(t: ^testing.T) {
	s: State
	testing.expect_value(t, init(&s, context.allocator), Error.None)
	defer close(&s)
	items := [?]Item{button(7, "same", 9), button(8, "same", 10)}
	rows := [?]Row{toolbar({0, 0}, {0, 0, 128, 64}, items[:])}
	metrics := [?]Metric{{8, 16}, {8, 16}}
	testing.expect_value(t, stage(&s, {128, 64}, 1, rows[:], metrics[:]), Error.None)
	_, err := publish(&s)
	testing.expect_value(t, err, Error.None)
	_, err = event(&s, {.Down, {12, 12}})
	testing.expect(t, err == .None && inspect(&s).capture == 7 && inspect(&s).armed == 7)
	items[0], items[1] = items[1], items[0]
	testing.expect_value(t, stage(&s, {128, 64}, 1, rows[:], metrics[:]), Error.None)
	r, publish_err := publish(&s)
	testing.expect(t, publish_err == .None && r.effects.count == 0 && r.follow_up.count == 0 && inspect(&s).capture == 7 && inspect(&s).armed == 7 && inspect(&s).hot == 0)
	// Button two starts at x=28: 24 points width plus a 4 point gap.
	r, err = event(&s, {.Up, {40, 12}})
	testing.expect(t, err == .None && r.activated && r.activation.generation == 2 && r.activation.id == 7 && r.activation.action == 9)
	r, err = event(&s, {.Up, {40, 12}})
	testing.expect(t, err == .None && !r.activated && r.effects.count == 0)
}

// A captured ID cannot activate itself or the replacement at its old position.
@(test)
independent_reorder_release_over_replacement :: proc(t: ^testing.T) {
	s: State
	testing.expect_value(t, init(&s, context.allocator), Error.None)
	defer close(&s)
	items := [?]Item{button(7, "same", 9), button(8, "same", 10)}
	rows := [?]Row{toolbar({0, 0}, {0, 0, 128, 64}, items[:])}
	metrics := [?]Metric{{8, 16}, {8, 16}}
	testing.expect_value(t, stage(&s, {128, 64}, 1, rows[:], metrics[:]), Error.None)
	_, err := publish(&s)
	testing.expect_value(t, err, Error.None)
	_, err = event(&s, {.Down, {12, 12}})
	testing.expect(t, err == .None && inspect(&s).capture == 7 && inspect(&s).armed == 7)
	items[0], items[1] = items[1], items[0]
	testing.expect_value(t, stage(&s, {128, 64}, 1, rows[:], metrics[:]), Error.None)
	_, err = publish(&s)
	testing.expect(t, err == .None && inspect(&s).capture == 7)
	r: Result
	r, err = event(&s, {.Up, {12, 12}})
	testing.expect(t, err == .None && !r.activated && inspect(&s).capture == 0 && inspect(&s).armed == 0)
	_, err = event(&s, {.Down, {12, 12}})
	testing.expect(t, err == .None && inspect(&s).armed == 8)
	r, err = event(&s, {.Up, {12, 12}})
	testing.expect(t, err == .None && r.activated && r.activation.generation == 2 && r.activation.id == 8 && r.activation.action == 10)
}

// Staging must not consume input or alter the live captured gesture.
@(test)
independent_staged_input_and_discard_preserve_capture :: proc(t: ^testing.T) {
	s: State
	testing.expect_value(t, init(&s, context.allocator), Error.None)
	defer close(&s)
	items := [?]Item{button(7, "old", 9)}
	rows := [?]Row{toolbar({0, 0}, {0, 0, 64, 64}, items[:])}
	metrics := [?]Metric{{8, 16}}
	testing.expect_value(t, stage(&s, {64, 64}, 1, rows[:], metrics[:]), Error.None)
	_, err := publish(&s)
	testing.expect_value(t, err, Error.None)
	_, err = event(&s, {.Down, {12, 12}})
	testing.expect(t, err == .None && inspect(&s).capture == 7 && inspect(&s).armed == 7)
	items[0] = button(7, "new", 10)
	testing.expect_value(t, stage(&s, {64, 64}, 1, rows[:], metrics[:]), Error.None)
	r, busy_err := event(&s, {.Up, {12, 12}})
	testing.expect(t, busy_err == .Busy && !r.activated && r.effects.count == 0)
	snapshot := inspect(&s)
	testing.expect(t, snapshot.staged && snapshot.generation == 1 && snapshot.capture == 7 && snapshot.armed == 7 && snapshot.armed_action == 9)
	live, found := box(&s, 0)
	testing.expect(t, found && live.action == 9)
	testing.expect_value(t, discard(&s), Error.None)
	r, err = event(&s, {.Up, {12, 12}})
	testing.expect(t, err == .None && r.activated && r.activation.generation == 1 && r.activation.id == 7 && r.activation.action == 9)
	r, err = event(&s, {.Up, {12, 12}})
	testing.expect(t, err == .None && !r.activated)
}
