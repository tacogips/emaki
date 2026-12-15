#+test
package emaki_strip

import "core:testing"

// Randomized differential test against the independent reference model in
// helpers_test.odin: statuses, ordered events, complete state and geometry
// are compared after every command, including extreme integers.

Rng :: struct {
	s: u64,
}

rng_next :: proc(r: ^Rng) -> u64 {
	r.s ~= r.s << 13
	r.s ~= r.s >> 7
	r.s ~= r.s << 17
	return r.s
}

pick :: proc(r: ^Rng, xs: []$T) -> T {
	return xs[rng_next(r) % u64(len(xs))]
}

PANES := [?]u64{0, 1, 2, 3, 4, 5, 6, 7, 8, 9, max(u64)}
FIXED := [?]u64{0, 1, 50, 100, 150, 600, max(u64) - 1, max(u64)}
STEPS := [?]i64{-3, -2, -1, 0, 1, 2, 3, min(i64), max(i64), min(i64) + 1, max(i64) - 1}
INDEXES := [?]u64{0, 1, 2, 3, 5, 100, max(u64)}
CAMERAS := [?]u64{0, 1, 50, 300, 1000, max(u64) - 1, max(u64)}
ZOOMS := [?]u32{0, 19, 20, 33, 45, 100, 101, 150, max(u32)}
VIEWPORTS := [?]u64{0, 1, 7, 100, 200, 250, 1200, max(u64) - 1, max(u64)}
NUMS := [?]u32{0, 1, 2, 3, 4, 5, max(u32)}
DENS := [?]u32{0, 1, 2, 3, 6, max(u32)}

gen_spec :: proc(r: ^Rng) -> Width_Spec {
	if rng_next(r) % 2 == 0 {
		return fixed_width(pick(r, FIXED[:]))
	}
	switch rng_next(r) % 3 {
	case 0:
		return proportion(1, 3)
	case 1:
		return proportion(2, 3)
	}
	return proportion(pick(r, NUMS[:]), pick(r, DENS[:]))
}

gen_command :: proc(r: ^Rng) -> Command {
	switch rng_next(r) % 14 {
	case 0:
		return cmd_insert_column_after(pick(r, PANES[:]), gen_spec(r))
	case 1:
		return cmd_close_pane(pick(r, PANES[:]))
	case 2:
		return cmd_focus_step(pick(r, STEPS[:]))
	case 3:
		return cmd_focus_column(pick(r, INDEXES[:]))
	case 4:
		return cmd_focus_pane_step(pick(r, STEPS[:]))
	case 5:
		return cmd_swap_columns(rng_next(r) % 2 == 0)
	case 6:
		return cmd_cycle_width_preset()
	case 7:
		return cmd_toggle_maximize()
	case 8:
		return cmd_consume_right_into_focused()
	case 9:
		return cmd_expel_active_from_focused()
	case 10:
		return cmd_set_center_mode(Center_Mode(rng_next(r) % 3))
	case 11:
		return cmd_toggle_overview(pick(r, ZOOMS[:]))
	case 12:
		return cmd_set_camera_x(pick(r, CAMERAS[:]))
	}
	return cmd_open_adjacent(pick(r, PANES[:]), gen_spec(r))
}

run_differential :: proc(t: ^testing.T, seeds: int, steps: int, weights_mode: int) {
	minws := [?]u64{1, 3, max(u64)}
	gaps := [?]u64{0, 8, max(u64)}
	for seed in 0 ..< seeds {
		rng := Rng{0x9E3779B97F4A7C15 + u64(seed) * 0x1000193}
		for _ in 0 ..< 5 {
			rng_next(&rng)
		}
		minw := minws[0]
		gap := gaps[seed % 2] // 0 or 8
		if weights_mode != 0 {
			minw = minws[seed % 3]
			gap = gaps[(seed / 3) % 3]
		}
		center := Center_Mode(seed % 3)
		f: Fault
		s: Strip
		new_strip(&s, &f, minw, gap, center)
		m := model_make(minw, gap, center)
		viewport := pick(&rng, VIEWPORTS[:])
		expect_matches(t, &s, &m, viewport, "init")
		for step in 0 ..< steps {
			if rng_next(&rng) % 5 == 0 {
				viewport = pick(&rng, VIEWPORTS[:])
			}
			cmd := gen_command(&rng)
			want_status, want_events := model_apply(&m, cmd, viewport)
			got := apply(&s, cmd, viewport)
			label := "step"
			testing.expectf(t, got.status == want_status, "seed %d step %d cmd %v: status %v want %v", seed, step, cmd, got.status, want_status)
			if want_status == .Ok {
				testing.expectf(
					t,
					got.count == len(want_events),
					"seed %d step %d cmd %v: events %v want %v",
					seed,
					step,
					cmd,
					got.events[:got.count],
					want_events[:],
				)
				if got.count == len(want_events) {
					for i in 0 ..< got.count {
						testing.expectf(t, got.events[i] == want_events[i], "seed %d step %d cmd %v: event %d %v want %v", seed, step, cmd, i, got.events[i], want_events[i])
					}
				}
			} else {
				testing.expect_value(t, got.count, 0)
			}
			ok := expect_matches(t, &s, &m, viewport, label)
			check_invariants(t, &s)
			if !ok {
				break
			}
		}
		model_destroy(&m)
		release(&s)
		testing.expect_value(t, f.live, 0)
	}
}

@(test)
test_differential_random :: proc(t: ^testing.T) {
	run_differential(t, 300, 48, 0)
}

@(test)
test_differential_saturating_configuration :: proc(t: ^testing.T) {
	run_differential(t, 120, 40, 1)
}
