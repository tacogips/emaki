#+test
package charts

// Independent differential, boundary and integration tests.
//
// These tests deliberately avoid sharing expectations with charts_test.odin:
// they check structural invariants against small reference computations (sums,
// linear scans, sweeps) and a few hand-checkable values whose arithmetic is
// exact in binary floating point. Status: written without a compiler or test
// run available (see tests.md). A failing assertion needs triage against the
// Rust oracle before the production code or the expectation is changed.

import "core:testing"
import "core:mem"

// ---------------------------------------------------------------------------
// Deterministic generator

Ind_Rng :: struct {
	state: u64,
}

ind_next :: proc(r: ^Ind_Rng) -> u64 {
	r.state = r.state * 6364136223846793005 + 1442695040888963407
	return r.state >> 33
}

ind_unit :: proc(r: ^Ind_Rng) -> f64 {
	return f64(ind_next(r) & 0xFFFFFF) / f64(0x1000000)
}

// ---------------------------------------------------------------------------
// Formatting

@(test)
test_ind_format_tier_boundaries :: proc(t: ^testing.T) {
	expect_fmt(t, 0, "0")
	expect_fmt(t, NAN_F64, "0")
	expect_fmt(t, INF_F64, "0")
	expect_fmt(t, -5, "0")
	expect_fmt(t, NEG_ZERO_F64, "0")
	expect_fmt(t, 1e-320, "0")
	expect_fmt(t, 0.00001, "0")
	expect_fmt(t, 0.005, "0.005")
	expect_fmt(t, 0.5, "0.5")
	expect_fmt(t, 9.995, "9.99") // binary 9.9949999...
	expect_fmt(t, 9.999, "10")
	expect_fmt(t, 12.5, "12") // tie to even, zero decimals
	expect_fmt(t, 13.5, "14")
	expect_fmt(t, 999.5, "1000") // rounded result is never promoted to a suffix tier
	expect_fmt(t, 1000, "1K")
	expect_fmt(t, 1500, "1.5K")
	expect_fmt(t, 12345, "12.3K")
	expect_fmt(t, 123456, "123K")
	expect_fmt(t, 999999, "1000K")
	expect_fmt(t, 1e6, "1M")
	expect_fmt(t, 2_500_000, "2.5M")
	expect_fmt(t, 1e9, "1B")
	expect_fmt(t, 1.5e12, "1500B")
}

@(test)
test_ind_format_destination_fit :: proc(t: ^testing.T) {
	exact: [4]u8
	got, ok := format_compact_value(1500, exact[:])
	testing.expect(t, ok)
	testing.expect_value(t, got, "1.5K")

	short: [3]u8
	got, ok = format_compact_value(1500, short[:])
	testing.expect(t, !ok)
	testing.expect_value(t, got, "")
	// No partial write on failure.
	testing.expect_value(t, short[0], u8(0))
	testing.expect_value(t, short[1], u8(0))
	testing.expect_value(t, short[2], u8(0))

	got, ok = format_compact_value(1500, nil)
	testing.expect(t, !ok)
	testing.expect_value(t, got, "")

	// Result borrows dst rather than a copy elsewhere.
	big: [16]u8
	got, ok = format_compact_value(2_500_000, big[:])
	testing.expect(t, ok)
	testing.expect(t, raw_data(got) == raw_data(big[:]))
}

@(test)
test_ind_format_max_f64_fits_320_bytes :: proc(t: ^testing.T) {
	buf: [320]u8
	max_f64 := transmute(f64)u64(0x7fefffffffffffff)
	got, ok := format_compact_value(max_f64, buf[:])
	testing.expect(t, ok)
	testing.expect(t, len(got) > 100)
	testing.expect(t, got[len(got) - 1] == 'B')
	for ch in transmute([]u8)got {
		testing.expect(t, ch >= '0' && ch <= '9' || ch == 'B')
	}
}

@(test)
test_ind_format_sweep_shape_properties :: proc(t: ^testing.T) {
	buf: [320]u8
	v := 1e-7
	for _ in 0 ..< 200 {
		got, ok := format_compact_value(v, buf[:])
		testing.expect(t, ok)
		testing.expect(t, len(got) > 0)
		has_dot := false
		for ch in transmute([]u8)got {
			testing.expect(t, ch != 'e' && ch != 'E' && ch != ' ' && ch != '-' && ch != '+')
			if ch == '.' {
				has_dot = true
			}
		}
		last := got[len(got) - 1]
		testing.expect(t, last != '.')
		if has_dot {
			// Fractional text never ends in a trailing zero (before a suffix).
			body := got
			if last == 'K' || last == 'M' || last == 'B' {
				body = got[:len(got) - 1]
			}
			testing.expect(t, body[len(body) - 1] != '0')
		}
		v *= 1.37
	}
}

// ---------------------------------------------------------------------------
// Scale

@(test)
test_ind_nice_ticks_known_values :: proc(t: ^testing.T) {
	s: Storage
	init_storage(&s, context.allocator)
	defer destroy_storage(&s)

	ind_check_ticks(t, &s, 100, 5, []f64{0, 50, 100})
	ind_check_ticks(t, &s, 7, 4, []f64{0, 5, 10})
	ind_check_ticks(t, &s, 0, 4, []f64{0, 0.5, 1})
	ind_check_ticks(t, &s, NAN_F64, 4, []f64{0, 0.5, 1})
	ind_check_ticks(t, &s, -3, 4, []f64{0, 0.5, 1})
	ind_check_ticks(t, &s, 10, 0, []f64{0, 10}) // target clamps up to 2
	ind_check_ticks(t, &s, 10, 1, []f64{0, 10})
	ind_check_ticks(t, &s, 11, 100, []f64{0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11}) // target clamps down to 12
}

// ind_check_ticks asserts the exact tick list for one scale request.
ind_check_ticks :: proc(t: ^testing.T, store: ^Storage, max_value: f64, target: u64, want: []f64, loc := #caller_location) {
	scale, status := nice_y_ticks(max_value, target, store)
	testing.expect_value(t, status, Status.Ok, loc)
	testing.expect_value(t, len(scale.ticks), len(want), loc)
	if len(scale.ticks) == len(want) {
		for i in 0 ..< len(want) {
			testing.expect_value(t, scale.ticks[i], want[i], loc)
		}
		testing.expect_value(t, scale.max, want[len(want) - 1], loc)
	}
	testing.expect_value(t, scale.min, 0.0, loc)
}

@(test)
test_ind_nice_ticks_invariants_sweep :: proc(t: ^testing.T) {
	s: Storage
	init_storage(&s, context.allocator)
	defer destroy_storage(&s)

	values := [?]f64{0, 1e-300, 0.001, 0.3, 1, 7, 9.99, 10, 99, 123456, 1e9, 1e15, 1e300}
	for target in u64(0) ..= 14 {
		cap_ticks := min(max(target, 2), 12)
		for value in values {
			scale, st := nice_y_ticks(value, target, &s)
			testing.expect_value(t, st, Status.Ok)
			n := len(scale.ticks)
			testing.expect(t, n >= 2)
			testing.expect(t, u64(n) <= cap_ticks + 1)
			testing.expect_value(t, scale.ticks[0], 0.0)
			testing.expect_value(t, scale.ticks[n - 1], scale.max)
			if value > 0 {
				testing.expect(t, scale.max >= value)
			} else {
				testing.expect(t, scale.max >= 1)
			}
			for i in 1 ..< n {
				testing.expect(t, scale.ticks[i] > scale.ticks[i - 1])
			}
		}
	}
}

// ---------------------------------------------------------------------------
// Layout

@(test)
test_ind_layout_empty_and_invalid_plot :: proc(t: ^testing.T) {
	s: Storage
	init_storage(&s, context.allocator)
	defer destroy_storage(&s)
	params := default_stacked_bar_layout_params()

	valid := Rect2{10, 20, 300, 100}
	layout, st := compute_stacked_bar_layout(nil, nil, valid, params, &s)
	testing.expect_value(t, st, Status.Ok)
	testing.expect_value(t, len(layout.columns), 0)
	testing.expect_value(t, len(layout.gridlines), 3)
	testing.expect_value(t, len(layout.scale.ticks), 3)
	testing.expect_value(t, layout.plot_rect, valid)

	invalid_plots := [?]Rect2{{0, 0, 0, 100}, {0, 0, 100, -1}, {NAN_F32, 0, 10, 10}, {0, 0, INF_F32, 10}}
	row := []f64{1, 2, 3}
	rows := [][]f64{row}
	for plot in invalid_plots {
		layout, st = compute_stacked_bar_layout(rows, nil, plot, params, &s)
		testing.expect_value(t, st, Status.Ok)
		testing.expect_value(t, len(layout.columns), 0)
		testing.expect_value(t, len(layout.gridlines), 0)
		testing.expect_value(t, layout.scale.max, 1.0)
		testing.expect_value(t, bits32(layout.plot_rect.x), bits32(plot.x))
		testing.expect_value(t, bits32(layout.plot_rect.width), bits32(plot.width))
	}
}

@(test)
test_ind_layout_hand_checkable_stack :: proc(t: ^testing.T) {
	// Plot 100x100 at the origin, two buckets, no gap clamp issues:
	// slot 50, bar 50*0.72 = 36. Scale for max total 10, target 4:
	// raw 3.33, step 5, ticks 0,5,10.
	s: Storage
	init_storage(&s, context.allocator)
	defer destroy_storage(&s)
	params := default_stacked_bar_layout_params()
	rows := [][]f64{{2.5, 0, 2.5}, {10}}
	layout, st := compute_stacked_bar_layout(rows, nil, Rect2{0, 0, 100, 100}, params, &s)
	testing.expect_value(t, st, Status.Ok)
	testing.expect_value(t, layout.scale.max, 10.0)
	testing.expect_value(t, len(layout.gridlines), 3)
	testing.expect_value(t, layout.gridlines[0].y, f32(100))
	testing.expect_value(t, layout.gridlines[1].y, f32(50))
	testing.expect_value(t, layout.gridlines[2].y, f32(0))
	testing.expect_value(t, len(layout.columns), 2)

	c0 := layout.columns[0]
	testing.expect_value(t, c0.bucket_index, 0)
	testing.expect_value(t, c0.slot_x, f32(0))
	testing.expect_value(t, c0.slot_width, f32(50))
	testing.expect(t, near(c0.bar_width, 36, 1e-4))
	testing.expect(t, near(c0.bar_x, 7, 1e-4))
	testing.expect_value(t, c0.total, 5.0)
	testing.expect_value(t, len(c0.segments), 2) // the zero value is dropped
	testing.expect_value(t, c0.segments[0].series_index, 0)
	testing.expect_value(t, c0.segments[1].series_index, 2)
	testing.expect_value(t, c0.segments[0].is_topmost, false)
	testing.expect_value(t, c0.segments[1].is_topmost, true)
	testing.expect_value(t, c0.segments[0].rect.y, f32(75))
	testing.expect_value(t, c0.segments[0].rect.height, f32(25))
	testing.expect_value(t, c0.segments[1].rect.y, f32(50))
	testing.expect_value(t, c0.segments[1].rect.height, f32(25))
	testing.expect_value(t, c0.stack_top_y, f32(50))

	c1 := layout.columns[1]
	testing.expect_value(t, c1.slot_x, f32(50))
	testing.expect_value(t, c1.total, 10.0)
	testing.expect_value(t, len(c1.segments), 1)
	testing.expect_value(t, c1.segments[0].is_topmost, true)
	testing.expect_value(t, c1.segments[0].rect.y, f32(0))
	testing.expect_value(t, c1.segments[0].rect.height, f32(100))
}

@(test)
test_ind_layout_hidden_and_empty_stacks_keep_columns :: proc(t: ^testing.T) {
	s: Storage
	init_storage(&s, context.allocator)
	defer destroy_storage(&s)
	params := default_stacked_bar_layout_params()
	rows := [][]f64{{5, 5}, {0, NAN_F64}, {}, {-1, INF_F64}}
	visible := []bool{true, false} // series 1 hidden
	layout, st := compute_stacked_bar_layout(rows, visible, Rect2{0, 0, 80, 40}, params, &s)
	testing.expect_value(t, st, Status.Ok)
	testing.expect_value(t, len(layout.columns), 4)
	testing.expect_value(t, layout.columns[0].total, 5.0)
	testing.expect_value(t, len(layout.columns[0].segments), 1)
	for i in 1 ..< 4 {
		col := layout.columns[i]
		testing.expect_value(t, col.total, 0.0)
		testing.expect_value(t, len(col.segments), 0)
		testing.expect_value(t, col.stack_top_y, f32(40))
		testing.expect_value(t, col.bucket_index, i)
	}
}

@(test)
test_ind_layout_random_invariants_and_hit_oracle :: proc(t: ^testing.T) {
	s: Storage
	init_storage(&s, context.allocator)
	defer destroy_storage(&s)
	rng := Ind_Rng{state = 20261215}
	params := default_stacked_bar_layout_params()
	plot := Rect2{20, 10, 400, 200}
	plot_bottom := plot.y + plot.height

	for _ in 0 ..< 60 {
		nb := 1 + int(ind_next(&rng) % 12)
		vals: [12][8]f64
		rows: [12][]f64
		flags: [8]bool
		nflags := int(ind_next(&rng) % 9)
		for k in 0 ..< 8 {
			flags[k] = ind_next(&rng) % 4 != 0
		}
		expected_max: f64 = 0
		for bi in 0 ..< nb {
			width := int(ind_next(&rng) % 9)
			for k in 0 ..< width {
				v := ind_unit(&rng) * 100
				switch ind_next(&rng) % 8 {
				case 0:
					v = 0
				case 1:
					v = -v
				case 2:
					v = NAN_F64
				case 3:
					v = INF_F64
				}
				vals[bi][k] = v
			}
			rows[bi] = vals[bi][:width]
			sum: f64 = 0
			for v, k in rows[bi] {
				if k < nflags && !flags[k] {
					continue
				}
				sum += sanitize_non_negative(v)
			}
			if sum > expected_max {
				expected_max = sum
			}
		}

		layout, st := compute_stacked_bar_layout(rows[:nb], flags[:nflags], plot, params, &s)
		testing.expect_value(t, st, Status.Ok)
		testing.expect_value(t, len(layout.columns), nb)
		testing.expect_value(t, len(layout.gridlines), len(layout.scale.ticks))
		if expected_max > 0 {
			testing.expect(t, layout.scale.max >= expected_max)
		} else {
			testing.expect_value(t, layout.scale.max, 1.0)
		}
		testing.expect(t, near(layout.gridlines[0].y, plot_bottom, 1e-3))
		testing.expect(t, near(layout.gridlines[len(layout.gridlines) - 1].y, plot.y, 1e-3))

		slot_w := plot.width / f32(nb)
		for col, bi in layout.columns {
			testing.expect_value(t, col.bucket_index, bi)
			testing.expect_value(t, col.slot_width, slot_w)
			testing.expect(t, col.bar_width <= col.slot_width)
			testing.expect(t, col.bar_width <= 44)
			testing.expect(t, col.bar_x >= col.slot_x - 1e-3)
			testing.expect(t, col.bar_x + col.bar_width <= col.slot_x + col.slot_width + 1e-3)

			// Independent expectation of the stacked entries.
			want_total: f64 = 0
			want_count := 0
			for v, k in rows[bi] {
				if k < nflags && !flags[k] {
					continue
				}
				sv := sanitize_non_negative(v)
				want_total += sv
				if sv > 0 {
					want_count += 1
				}
			}
			testing.expect_value(t, col.total, want_total)
			testing.expect_value(t, len(col.segments), want_count)

			height_sum: f32 = 0
			prev_series := -1
			for seg, si in col.segments {
				testing.expect(t, seg.series_index > prev_series)
				prev_series = seg.series_index
				testing.expect(t, seg.value > 0)
				testing.expect_value(t, seg.is_topmost, si == len(col.segments) - 1)
				testing.expect_value(t, seg.rect.x, col.bar_x)
				testing.expect_value(t, seg.rect.width, col.bar_width)
				testing.expect(t, seg.rect.height >= 0)
				testing.expect(t, seg.rect.y >= plot.y - 1e-3)
				testing.expect(t, seg.rect.y + seg.rect.height <= plot_bottom + 1e-3)
				height_sum += seg.rect.height
			}
			if want_count == 0 {
				testing.expect_value(t, col.stack_top_y, plot_bottom)
			} else {
				testing.expect_value(t, col.stack_top_y, col.segments[want_count - 1].rect.y)
				testing.expect(t, near(height_sum, plot_bottom - col.stack_top_y, 0.05))
			}

			// Hit oracle: floor division, away from float cracks.
			cx := col.slot_x + col.slot_width * 0.5
			col_idx, col_ok := hit_test_bar_column(&layout, Point2{cx, plot.y + 5})
			testing.expect(t, col_ok)
			testing.expect_value(t, col_idx, bi)
		}

		// Plot edges and outside misses.
		idx, ok := hit_test_bar_column(&layout, Point2{plot.x, plot.y})
		testing.expect(t, ok)
		testing.expect_value(t, idx, 0)
		idx, ok = hit_test_bar_column(&layout, Point2{plot.x + plot.width, plot_bottom})
		testing.expect(t, ok)
		testing.expect_value(t, idx, nb - 1)
		_, ok = hit_test_bar_column(&layout, Point2{plot.x - 0.5, plot.y + 5})
		testing.expect(t, !ok)
		_, ok = hit_test_bar_column(&layout, Point2{plot.x + 5, plot.y - 0.5})
		testing.expect(t, !ok)
		_, ok = hit_test_bar_column(&layout, Point2{NAN_F32, plot.y + 5})
		testing.expect(t, !ok)
		_, ok = hit_test_bar_column(&layout, Point2{plot.x + 5, INF_F32})
		testing.expect(t, !ok)

		// Sweep oracle: expected bucket from division, skipping points near a boundary.
		for step in 0 ..< 97 {
			px := plot.x + (f32(step) + 0.37) * (plot.width / 97)
			rel := (px - plot.x) / slot_w
			frac := rel - f32(int(rel))
			if frac < 0.01 || frac > 0.99 {
				continue
			}
			want := int(rel)
			if want > nb - 1 {
				want = nb - 1
			}
			got, got_ok := hit_test_bar_column(&layout, Point2{px, plot.y + 50})
			testing.expect(t, got_ok)
			testing.expect_value(t, got, want)
		}
	}
}

@(test)
test_ind_layout_param_boundaries :: proc(t: ^testing.T) {
	s: Storage
	init_storage(&s, context.allocator)
	defer destroy_storage(&s)
	rows := [][]f64{{1}, {1}, {1}, {1}}
	plot := Rect2{0, 0, 400, 100} // slot 100

	p := default_stacked_bar_layout_params()
	ind_run_bar(t, rows, plot, p, &s, 44) // 72 capped by max 44
	p.max_bar_width = OptionalF32{}
	ind_run_bar(t, rows, plot, p, &s, 72)
	p.bar_gap_ratio = 5 // clamps to 0.8 -> 20
	ind_run_bar(t, rows, plot, p, &s, 20)
	p.bar_gap_ratio = -1 // clamps to 0 -> 100
	ind_run_bar(t, rows, plot, p, &s, 100)
	p.bar_gap_ratio = NAN_F32 // falls back to 0.28
	ind_run_bar(t, rows, plot, p, &s, 72)
	p.bar_gap_ratio = 0.8
	p.min_bar_width = 50 // raises 20 to 50
	ind_run_bar(t, rows, plot, p, &s, 50)
	p.min_bar_width = 500 // slot caps
	ind_run_bar(t, rows, plot, p, &s, 100)
	p.min_bar_width = NAN_F32 // sanitized to 0
	ind_run_bar(t, rows, plot, p, &s, 20)
	p.max_bar_width = OptionalF32{value = NAN_F32, present = true} // ignored
	ind_run_bar(t, rows, plot, p, &s, 20)
	p.max_bar_width = OptionalF32{value = -4, present = true} // ignored
	ind_run_bar(t, rows, plot, p, &s, 20)
	p.max_bar_width = OptionalF32{value = 10, present = true}
	ind_run_bar(t, rows, plot, p, &s, 10)
}

// ind_run_bar checks the bar width of the first of four columns.
ind_run_bar :: proc(t: ^testing.T, rows: [][]f64, plot: Rect2, params: StackedBarLayoutParams, store: ^Storage, want_bar: f32, loc := #caller_location) {
	layout, status := compute_stacked_bar_layout(rows, nil, plot, params, store)
	testing.expect_value(t, status, Status.Ok, loc)
	testing.expect_value(t, len(layout.columns), 4, loc)
	if len(layout.columns) == 4 {
		testing.expect(t, near(layout.columns[0].bar_width, want_bar, 1e-3), loc = loc)
	}
}

// ---------------------------------------------------------------------------
// Labels

@(test)
test_ind_labels_random_postconditions :: proc(t: ^testing.T) {
	s: Storage
	init_storage(&s, context.allocator)
	defer destroy_storage(&s)
	rng := Ind_Rng{state = 99}
	plot_left: f32 = 0
	plot_width: f32 = 400
	gap: f32 = 4

	for _ in 0 ..< 80 {
		n := 1 + int(ind_next(&rng) % 20)
		centers: [20]f32
		widths: [20]f32
		for i in 0 ..< n {
			centers[i] = f32(ind_unit(&rng)) * 500 - 50
			widths[i] = f32(ind_unit(&rng)) * 60
			switch ind_next(&rng) % 10 {
			case 0:
				widths[i] = 0
			case 1:
				centers[i] = NAN_F32
			case 2:
				widths[i] = NAN_F32
			}
		}
		out, st := compute_x_axis_labels(centers[:n], widths[:n], plot_left, plot_width, gap, &s)
		testing.expect_value(t, st, Status.Ok)

		first_valid := -1
		for i in 0 ..< n {
			w := sanitize_non_negative_f32(widths[i])
			if is_finite(centers[i]) && w > 0 {
				first_valid = i
				break
			}
		}
		if first_valid < 0 {
			testing.expect_value(t, len(out), 0)
			continue
		}
		testing.expect(t, len(out) >= 1)
		testing.expect_value(t, out[0].bucket_index, first_valid)

		for p, k in out {
			testing.expect(t, p.max_width > 0 && p.max_width <= plot_width)
			testing.expect(t, p.left_x >= plot_left)
			testing.expect(t, p.left_x + p.max_width <= plot_left + plot_width + 1e-3)
			testing.expect_value(t, p.center_x, centers[p.bucket_index])
			switch p.alignment {
			case .Left:
				testing.expect_value(t, p.left_x, plot_left)
			case .Right:
				testing.expect(t, near(p.left_x + p.max_width, plot_left + plot_width, 1e-3))
			case .Center:
				testing.expect(t, near(p.left_x + p.max_width * 0.5, p.center_x, 1e-3))
			}
			if k > 0 {
				prev := out[k - 1]
				testing.expect(t, p.bucket_index > prev.bucket_index)
				testing.expect(t, p.left_x >= prev.left_x + prev.max_width + gap)
			}
		}
	}
}

@(test)
test_ind_labels_boundaries :: proc(t: ^testing.T) {
	s: Storage
	init_storage(&s, context.allocator)
	defer destroy_storage(&s)

	out, st := compute_x_axis_labels(nil, nil, 0, 100, 4, &s)
	testing.expect_value(t, st, Status.Ok)
	testing.expect_value(t, len(out), 0)

	centers := []f32{50}
	widths := []f32{10}
	out, st = compute_x_axis_labels(centers, widths, NAN_F32, 100, 4, &s)
	testing.expect_value(t, len(out), 0)
	out, st = compute_x_axis_labels(centers, widths, 0, 0, 4, &s)
	testing.expect_value(t, len(out), 0)
	out, st = compute_x_axis_labels(centers, widths, 0, -5, 4, &s)
	testing.expect_value(t, len(out), 0)
	out, st = compute_x_axis_labels(centers, widths, 0, INF_F32, 4, &s)
	testing.expect_value(t, len(out), 0)

	// Single label centered; missing widths entries count as zero width.
	two := []f32{20, 60}
	out, st = compute_x_axis_labels(two, widths, 0, 100, 4, &s)
	testing.expect_value(t, st, Status.Ok)
	testing.expect_value(t, len(out), 1)
	testing.expect_value(t, out[0].bucket_index, 0)
	testing.expect_value(t, out[0].left_x, f32(15))
	testing.expect_value(t, out[0].max_width, f32(10))
	testing.expect_value(t, out[0].alignment, LabelAnchorAlignment.Center)

	// Edge clamping and alignment.
	edge_c := []f32{0, 100}
	edge_w := []f32{20, 20}
	out, st = compute_x_axis_labels(edge_c, edge_w, 0, 100, 4, &s)
	testing.expect_value(t, len(out), 2)
	testing.expect_value(t, out[0].left_x, f32(0))
	testing.expect_value(t, out[0].alignment, LabelAnchorAlignment.Left)
	testing.expect_value(t, out[1].left_x, f32(80))
	testing.expect_value(t, out[1].alignment, LabelAnchorAlignment.Right)

	// A label wider than the plot is clamped to the plot width.
	wide_c := []f32{50}
	wide_w := []f32{500}
	out, st = compute_x_axis_labels(wide_c, wide_w, 10, 100, 0, &s)
	testing.expect_value(t, len(out), 1)
	testing.expect_value(t, out[0].max_width, f32(100))
	testing.expect_value(t, out[0].left_x, f32(10))

	// Exactly touching with gap 0 keeps both; gap 1 drops the second.
	touch_c := []f32{10, 30}
	touch_w := []f32{20, 20}
	out, st = compute_x_axis_labels(touch_c, touch_w, 0, 100, 0, &s)
	testing.expect_value(t, len(out), 2)
	out, st = compute_x_axis_labels(touch_c, touch_w, 0, 100, 1, &s)
	testing.expect_value(t, len(out), 1)
	// Negative gap behaves as zero.
	out, st = compute_x_axis_labels(touch_c, touch_w, 0, 100, -7, &s)
	testing.expect_value(t, len(out), 2)

	// Unsorted centers are processed in input order, not sorted.
	rev_c := []f32{80, 20}
	rev_w := []f32{10, 10}
	out, st = compute_x_axis_labels(rev_c, rev_w, 0, 100, 0, &s)
	// The first right edge is 85, so the later label at 15 is skipped.
	testing.expect_value(t, len(out), 1)
	testing.expect_value(t, out[0].bucket_index, 0)
	testing.expect_value(t, out[0].left_x, f32(75))
}

// ---------------------------------------------------------------------------
// Arc and thresholds

@(test)
test_ind_donut_geometry_values :: proc(t: ^testing.T) {
	geo, ok := compute_donut_ring_geometry(Rect2{10, 20, 100, 60}, 12)
	testing.expect(t, ok)
	testing.expect_value(t, geo.center, Point2{60, 50})
	testing.expect_value(t, geo.stroke_width, f32(12))
	testing.expect_value(t, geo.radius, f32(24))

	geo, ok = compute_donut_ring_geometry(Rect2{10, 20, 100, 60}, NAN_F32)
	testing.expect(t, ok)
	testing.expect_value(t, geo.stroke_width, f32(1))
	testing.expect_value(t, geo.radius, f32(29.5))

	geo, ok = compute_donut_ring_geometry(Rect2{10, 20, 100, 60}, 0.2)
	testing.expect(t, ok)
	testing.expect_value(t, geo.stroke_width, f32(1))

	geo, ok = compute_donut_ring_geometry(Rect2{10, 20, 100, 60}, 1000)
	testing.expect(t, ok)
	testing.expect(t, near(geo.stroke_width, 28.8, 1e-4))
	testing.expect(t, near(geo.radius, 15.6, 1e-4))

	// Side below 1: the upper bound wins over the lower bound.
	geo, ok = compute_donut_ring_geometry(Rect2{0, 0, 1, 1}, 5)
	testing.expect(t, ok)
	testing.expect(t, near(geo.stroke_width, 0.48, 1e-6))
	testing.expect(t, near(geo.radius, 0.26, 1e-6))

	bad := [?]Rect2{{0, 0, 0, 10}, {0, 0, 10, 0}, {0, 0, -1, 10}, {NAN_F32, 0, 10, 10}, {0, 0, INF_F32, 10}}
	for r in bad {
		_, bad_ok := compute_donut_ring_geometry(r, 4)
		testing.expect(t, !bad_ok)
	}
}

@(test)
test_ind_arc_cubics_counts_start_and_continuity :: proc(t: ^testing.T) {
	center := Point2{100, 100}
	r: f32 = 80

	// Start at 12 o'clock is exact: sin 0 = 0, cos 0 = 1.
	arc := donut_arc_cubics(center, r, 0, 0.1)
	testing.expect_value(t, arc.count, 1)
	testing.expect_value(t, arc.segments[0].p0.x, f32(100))
	testing.expect_value(t, arc.segments[0].p0.y, f32(20))

	counts := [?]struct {
		sweep: f32,
		want:  int,
	}{{0.1, 1}, {1.5, 1}, {2.0, 2}, {3.2, 3}, {4.8, 4}, {TAU_F32, 4}, {10, 4}, {1000, 4}}
	for c in counts {
		got := donut_arc_cubics(center, r, 0.3, c.sweep)
		testing.expect_value(t, got.count, c.want)
		for i in 0 ..< got.count {
			seg := got.segments[i]
			for p in ([?]Point2{seg.p0, seg.p1}) {
				dx := p.x - center.x
				dy := p.y - center.y
				d := dx * dx + dy * dy
				testing.expect(t, near(d, r * r, 0.5))
			}
			if i + 1 < got.count {
				nxt := got.segments[i + 1]
				testing.expect(t, near(seg.p1.x, nxt.p0.x, 1e-2))
				testing.expect(t, near(seg.p1.y, nxt.p0.y, 1e-2))
			}
		}
	}

	// Full circle closes on itself.
	full := donut_arc_cubics(center, r, 0, TAU_F32)
	testing.expect(t, near(full.segments[3].p1.x, full.segments[0].p0.x, 1e-2))
	testing.expect(t, near(full.segments[3].p1.y, full.segments[0].p0.y, 1e-2))
}

@(test)
test_ind_arc_cubics_invalid_inputs_give_zero_count :: proc(t: ^testing.T) {
	c := Point2{1, 1}
	testing.expect_value(t, donut_arc_cubics(Point2{NAN_F32, 1}, 5, 0, 1).count, 0)
	testing.expect_value(t, donut_arc_cubics(Point2{1, INF_F32}, 5, 0, 1).count, 0)
	testing.expect_value(t, donut_arc_cubics(c, 0, 0, 1).count, 0)
	testing.expect_value(t, donut_arc_cubics(c, -5, 0, 1).count, 0)
	testing.expect_value(t, donut_arc_cubics(c, NAN_F32, 0, 1).count, 0)
	testing.expect_value(t, donut_arc_cubics(c, 5, INF_F32, 1).count, 0)
	testing.expect_value(t, donut_arc_cubics(c, 5, NAN_F32, 1).count, 0)
	testing.expect_value(t, donut_arc_cubics(c, 5, 0, 0).count, 0)
	testing.expect_value(t, donut_arc_cubics(c, 5, 0, -1).count, 0)
	testing.expect_value(t, donut_arc_cubics(c, 5, 0, NAN_F32).count, 0)
	testing.expect_value(t, donut_arc_cubics(c, 5, 0, INF_F32).count, 0)
}

@(test)
test_ind_progress_and_full_circle :: proc(t: ^testing.T) {
	testing.expect_value(t, progress_to_sweep_rad(0), f32(0))
	testing.expect_value(t, bits32(progress_to_sweep_rad(1)), bits32(TAU_F32))
	testing.expect_value(t, bits32(progress_to_sweep_rad(2)), bits32(TAU_F32))
	testing.expect_value(t, progress_to_sweep_rad(-1), f32(0))
	testing.expect_value(t, progress_to_sweep_rad(NAN_F32), f32(0))
	testing.expect_value(t, progress_to_sweep_rad(INF_F32), f32(0)) // +inf maps to zero first
	testing.expect_value(t, bits32(progress_to_sweep_rad(0.5)), bits32(f32(0.5) * TAU_F32))

	testing.expect(t, is_full_circle(1))
	testing.expect(t, is_full_circle(1.5))
	testing.expect(t, is_full_circle(0.99995))
	testing.expect(t, !is_full_circle(0.99))
	testing.expect(t, !is_full_circle(0))
	testing.expect(t, !is_full_circle(NAN_F32))
	testing.expect(t, !is_full_circle(INF_F32))
}

@(test)
test_ind_threshold_sweep_and_boundaries :: proc(t: ^testing.T) {
	stops := default_threshold_stops()
	testing.expect_value(t, stops, ThresholdStops{15, 35, 65})

	testing.expect_value(t, classify_threshold(15, stops), ThresholdLevel.Critical)
	testing.expect_value(t, classify_threshold(15.01, stops), ThresholdLevel.Warning)
	testing.expect_value(t, classify_threshold(35, stops), ThresholdLevel.Warning)
	testing.expect_value(t, classify_threshold(35.01, stops), ThresholdLevel.Caution)
	testing.expect_value(t, classify_threshold(65, stops), ThresholdLevel.Caution)
	testing.expect_value(t, classify_threshold(65.5, stops), ThresholdLevel.Healthy)
	testing.expect_value(t, classify_threshold(NAN_F32, stops), ThresholdLevel.Critical)
	testing.expect_value(t, classify_threshold(-4, stops), ThresholdLevel.Critical)
	testing.expect_value(t, classify_threshold(INF_F32, stops), ThresholdLevel.Critical) // sanitized to 0
	testing.expect_value(t, classify_threshold(1000, stops), ThresholdLevel.Healthy)

	// Monotone in percent for default and odd stop sets.
	stop_sets := [?]ThresholdStops {
		stops,
		{50, 20, 10},
		{-5, 200, 300},
		{NAN_F32, NAN_F32, NAN_F32},
		{INF_F32, 40, NAN_F32},
		{0, 0, 0},
	}
	for ss in stop_sets {
		prev := ThresholdLevel.Critical
		for i in 0 ..= 200 {
			level := classify_threshold(f32(i) * 0.5, ss)
			testing.expect(t, level >= prev)
			prev = level
		}
	}

	// Unsorted stops normalize by running maximum: 50, max(20,50), max(10,50).
	testing.expect_value(t, classify_threshold(50, ThresholdStops{50, 20, 10}), ThresholdLevel.Critical)
	testing.expect_value(t, classify_threshold(50.5, ThresholdStops{50, 20, 10}), ThresholdLevel.Healthy)
	// Stops clamp to [0, 100]; 100 is never healthy.
	testing.expect_value(t, classify_threshold(0, ThresholdStops{-5, 200, 300}), ThresholdLevel.Critical)
	testing.expect_value(t, classify_threshold(0.1, ThresholdStops{-5, 200, 300}), ThresholdLevel.Warning)
	testing.expect_value(t, classify_threshold(100, ThresholdStops{-5, 200, 300}), ThresholdLevel.Warning)
	// Non-finite stops use defaults.
	testing.expect_value(t, classify_threshold(20, ThresholdStops{NAN_F32, NAN_F32, NAN_F32}), ThresholdLevel.Warning)
}

@(test)
test_ind_effective_health_percent :: proc(t: ^testing.T) {
	testing.expect_value(t, effective_health_percent(30, false), f32(30))
	testing.expect_value(t, effective_health_percent(30, true), f32(70))
	testing.expect_value(t, effective_health_percent(150, false), f32(100))
	testing.expect_value(t, effective_health_percent(150, true), f32(0))
	testing.expect_value(t, effective_health_percent(NAN_F32, false), f32(0))
	testing.expect_value(t, effective_health_percent(NAN_F32, true), f32(100))
	testing.expect_value(t, effective_health_percent(-10, true), f32(100))
	for i in 0 ..= 100 {
		p := f32(i)
		for inv in ([?]bool{false, true}) {
			h := effective_health_percent(p, inv)
			testing.expect(t, h >= 0 && h <= 100)
		}
	}
}

// ---------------------------------------------------------------------------
// Tooltip

@(test)
test_ind_estimate_wrapped_lines :: proc(t: ^testing.T) {
	testing.expect_value(t, estimate_wrapped_lines(100, 50), u64(2))
	testing.expect_value(t, estimate_wrapped_lines(101, 50), u64(3))
	testing.expect_value(t, estimate_wrapped_lines(100, 30), u64(4))
	testing.expect_value(t, estimate_wrapped_lines(10, 50), u64(1))
	testing.expect_value(t, estimate_wrapped_lines(50, 50), u64(1))
	testing.expect_value(t, estimate_wrapped_lines(NAN_F32, 10), u64(1))
	testing.expect_value(t, estimate_wrapped_lines(10, 0), u64(1))
	testing.expect_value(t, estimate_wrapped_lines(10, -1), u64(1))
	testing.expect_value(t, estimate_wrapped_lines(-10, 5), u64(1))
	testing.expect_value(t, estimate_wrapped_lines(INF_F32, 10), u64(1))
	testing.expect_value(t, estimate_wrapped_lines(10, INF_F32), u64(1))
	testing.expect_value(t, estimate_wrapped_lines(1e30, 1), max(u64)) // saturating cast
}

@(test)
test_ind_row_needs_vertical_stack_boundary :: proc(t: ^testing.T) {
	testing.expect(t, !row_needs_vertical_stack(12, 20, 8, 30, 70)) // 70 > 70 is false
	testing.expect(t, row_needs_vertical_stack(12, 20, 8, 30, 69))
	testing.expect(t, !row_needs_vertical_stack(-5, 20, 8, 30, 58)) // negatives count as zero
	testing.expect(t, row_needs_vertical_stack(0, 0, 0, 1, 0))
	testing.expect(t, !row_needs_vertical_stack(NAN_F32, NAN_F32, NAN_F32, NAN_F32, NAN_F32))
}

@(test)
test_ind_tooltip_target_width_values :: proc(t: ^testing.T) {
	rw: [3]RowWidths
	rl: [3]u64
	m := base_metrics(rw[:], rl[:])
	// rows 12+40+8+30 = 90, header 60, total 76 -> 90 + 2*10.
	w := tooltip_target_width(&m, Size2{400, 300}, 8)
	testing.expect_value(t, w.natural_width, f32(110))
	testing.expect_value(t, w.final_box_width, f32(110))
	testing.expect_value(t, w.final_inner_width, f32(90))
	testing.expect(t, !w.is_width_constrained)

	w = tooltip_target_width(&m, Size2{100, 300}, 8)
	testing.expect_value(t, w.final_box_width, f32(84))
	testing.expect_value(t, w.final_inner_width, f32(64))
	testing.expect(t, w.is_width_constrained)

	w = tooltip_target_width(&m, Size2{10, 300}, 8)
	testing.expect_value(t, w.final_box_width, f32(0))
	testing.expect_value(t, w.final_inner_width, f32(1)) // minimum inner width
	testing.expect(t, w.is_width_constrained)

	// No rows: the header and total row drive the width.
	empty := base_metrics(nil, nil)
	w = tooltip_target_width(&empty, Size2{400, 300}, 8)
	testing.expect_value(t, w.natural_width, f32(96)) // max(60, 76) + 20

	// NaN fields are sanitized.
	nan_m := m
	nan_m.padding_x = NAN_F32
	nan_m.header_width = NAN_F32
	w = tooltip_target_width(&nan_m, Size2{NAN_F32, 300}, NAN_F32)
	testing.expect_value(t, w.natural_width, f32(90))
	testing.expect_value(t, w.final_box_width, f32(0))
}

@(test)
test_ind_place_floating_tooltip_values_and_bounds_sweep :: proc(t: ^testing.T) {
	bounds := Rect2{0, 0, 400, 300}
	size := Size2{60, 40}

	p := place_floating_tooltip(Rect2{100, 50, 10, 10}, size, bounds, 8, 8)
	testing.expect_value(t, p, Point2{118, 50})
	p = place_floating_tooltip(Rect2{350, 50, 10, 10}, size, bounds, 8, 8) // flips left
	testing.expect_value(t, p, Point2{282, 50})
	p = place_floating_tooltip(Rect2{100, 290, 10, 10}, size, bounds, 8, 8) // clamps bottom
	testing.expect_value(t, p, Point2{118, 252})
	p = place_floating_tooltip(Rect2{100, -40, 10, 10}, size, bounds, 8, 8) // clamps top
	testing.expect_value(t, p, Point2{118, 8})
	p = place_floating_tooltip(Rect2{NAN_F32, NAN_F32, NAN_F32, NAN_F32}, size, bounds, 8, 8)
	testing.expect_value(t, p, Point2{8, 8}) // sanitized origin and width give right_x equal to the margin
	_ = p

	// Tooltip that fits: result stays inside [margin, bound - margin - size].
	x := f32(-50)
	for _ in 0 ..< 72 {
		y := f32(-50)
		for _ in 0 ..< 52 {
			got := place_floating_tooltip(Rect2{x, y, 12, 12}, size, bounds, 8, 8)
			testing.expect(t, got.x >= 8 && got.x <= 332)
			testing.expect(t, got.y >= 8 && got.y <= 252)
			y += 7
		}
		x += 7
	}

	// Tooltip larger than bounds: minimum corner wins (max clamps up to min).
	huge := place_floating_tooltip(Rect2{100, 100, 10, 10}, Size2{900, 900}, bounds, 8, 8)
	testing.expect_value(t, huge, Point2{8, 8})
}

@(test)
test_ind_compute_tooltip_layout_modes :: proc(t: ^testing.T) {
	rw: [3]RowWidths
	rl: [3]u64
	m := base_metrics(rw[:], rl[:])
	// Height: 2*8 + (14+4) + (3*14 + 2*4) + (1+14) = 99. Width 110.
	anchor := Rect2{100, 50, 10, 10}

	l := compute_tooltip_layout(&m, anchor, Rect2{0, 0, 400, 300}, Size2{400, 300}, 8)
	testing.expect_value(t, l.overflow_mode, TooltipOverflowMode.FitsInPlot)
	testing.expect_value(t, l.scroll_mode, TooltipScrollMode.None)
	testing.expect_value(t, l.content_size, Size2{110, 99})
	testing.expect_value(t, l.box_size, Size2{110, 99})
	testing.expect(t, !l.scroll_rows)
	testing.expect(t, !l.rows_viewport_height.present)
	testing.expect_value(t, l.origin, Point2{118, 50})

	// Plot too small, viewport roomy.
	l = compute_tooltip_layout(&m, anchor, Rect2{0, 0, 100, 50}, Size2{400, 300}, 8)
	testing.expect_value(t, l.overflow_mode, TooltipOverflowMode.FitsInViewport)
	testing.expect_value(t, l.scroll_mode, TooltipScrollMode.None)

	// avail_h == measured: still fits the viewport.
	l = compute_tooltip_layout(&m, anchor, Rect2{}, Size2{400, 115}, 8)
	testing.expect_value(t, l.overflow_mode, TooltipOverflowMode.FitsInViewport)

	// One short: constrained, rows scroll (height 98, inner 82, pinned 33, row 14).
	l = compute_tooltip_layout(&m, anchor, Rect2{}, Size2{400, 114}, 8)
	testing.expect_value(t, l.overflow_mode, TooltipOverflowMode.ConstrainedToViewport)
	testing.expect_value(t, l.scroll_mode, TooltipScrollMode.RowsOnly)
	testing.expect(t, l.scroll_rows)
	testing.expect_value(t, l.box_size.height, f32(98))
	testing.expect(t, l.rows_viewport_height.present)
	testing.expect_value(t, l.rows_viewport_height.value, f32(49))

	// Very short viewport: pinned parts alone do not fit, whole panel scrolls.
	l = compute_tooltip_layout(&m, anchor, Rect2{0, 0, 400, 60}, Size2{400, 60}, 8)
	testing.expect_value(t, l.overflow_mode, TooltipOverflowMode.ConstrainedToViewport)
	testing.expect_value(t, l.scroll_mode, TooltipScrollMode.WholePanel)
	testing.expect_value(t, l.box_size.height, f32(44))
	testing.expect_value(t, l.rows_viewport_height.value, f32(28))

	// Width constrained: box width follows the viewport.
	l = compute_tooltip_layout(&m, anchor, Rect2{0, 0, 100, 300}, Size2{100, 300}, 8)
	testing.expect_value(t, l.overflow_mode, TooltipOverflowMode.ConstrainedToViewport)
	testing.expect_value(t, l.box_size.width, f32(84))
	testing.expect_value(t, l.content_size.width, f32(110))
}

@(test)
test_ind_compute_tooltip_layout_row_lines_edges :: proc(t: ^testing.T) {
	rw: [2]RowWidths
	rl: [2]u64
	m := base_metrics(rw[:], rl[:])
	anchor := Rect2{0, 0, 10, 10}
	vp := Size2{1000, 1000}
	plot := Rect2{0, 0, 1000, 1000}

	// Baseline height: 16 + 18 + (28 + 4) + 15 = 81.
	l := compute_tooltip_layout(&m, anchor, plot, vp, 8)
	testing.expect_value(t, l.content_size.height, f32(81))

	// Zero entries count as one line; missing entries count as one line.
	rl[0] = 0
	l = compute_tooltip_layout(&m, anchor, plot, vp, 8)
	testing.expect_value(t, l.content_size.height, f32(81))
	m.row_lines = rl[:1]
	l = compute_tooltip_layout(&m, anchor, plot, vp, 8)
	testing.expect_value(t, l.content_size.height, f32(81))

	// Extra row_lines entries are ignored.
	extra := [4]u64{3, 1, 9, 9}
	m.row_lines = extra[:]
	l = compute_tooltip_layout(&m, anchor, plot, vp, 8)
	testing.expect_value(t, l.content_size.height, f32(81 + 28)) // first row has 3 lines

	// Extra wrapped lines in header and total.
	m.row_lines = rl[:]
	rl[0] = 1
	m.header_lines = 3
	m.total_lines = 2
	l = compute_tooltip_layout(&m, anchor, plot, vp, 8)
	testing.expect_value(t, l.content_size.height, f32(81 + 28 + 14))

	// header_lines 0 behaves as 1; no rows leaves only header and footer.
	m.header_lines = 0
	m.total_lines = 0
	m.row_widths = nil
	m.row_lines = nil
	l = compute_tooltip_layout(&m, anchor, plot, vp, 8)
	testing.expect_value(t, l.content_size.height, f32(16 + 18 + 15))

	// Lines near u64 max wrap like the release Rust sum (design.md); only check no crash.
	m.row_widths = rw[:]
	big := [2]u64{max(u64), 2}
	m.row_lines = big[:]
	_ = compute_tooltip_layout(&m, anchor, plot, vp, 8)
}

@(test)
test_ind_bridge_corridor_directions_and_pointer_actions :: proc(t: ^testing.T) {
	a := Rect2{0, 0, 10, 10}

	testing.expect_value(t, tooltip_bridge_corridor(a, Rect2{20, 0, 10, 10}), Rect2{10, 0, 10, 10}) // right
	testing.expect_value(t, tooltip_bridge_corridor(Rect2{20, 0, 10, 10}, Rect2{0, 0, 10, 10}), Rect2{10, 0, 10, 10}) // left
	testing.expect_value(t, tooltip_bridge_corridor(a, Rect2{0, 30, 10, 10}), Rect2{0, 10, 10, 20}) // below
	testing.expect_value(t, tooltip_bridge_corridor(Rect2{0, 30, 10, 10}, a), Rect2{0, 10, 10, 20}) // above
	testing.expect_value(t, tooltip_bridge_corridor(a, Rect2{10, 0, 10, 10}), Rect2{}) // touching
	testing.expect_value(t, tooltip_bridge_corridor(a, Rect2{5, 5, 10, 10}), Rect2{}) // overlapping
	testing.expect_value(t, tooltip_bridge_corridor(a, Rect2{20, 0, 0, 10}), Rect2{}) // invalid
	testing.expect_value(t, tooltip_bridge_corridor(Rect2{NAN_F32, 0, 10, 10}, a), Rect2{})
	// Diagonal: the right test wins and spans both vertical extents.
	testing.expect_value(t, tooltip_bridge_corridor(a, Rect2{20, 30, 10, 10}), Rect2{10, 0, 10, 40})

	plot := Rect2{0, 0, 200, 100}
	anchor := Rect2{50, 40, 10, 10}
	tip := Rect2{80, 40, 40, 30}
	// Corridor x 60..80, y 40..70.
	testing.expect_value(t, resolve_tooltip_pointer(Point2{70, 50}, plot, anchor, tip), TooltipPointerAction.KeepTooltip)
	testing.expect_value(t, resolve_tooltip_pointer(Point2{100, 50}, plot, anchor, tip), TooltipPointerAction.KeepTooltip)
	testing.expect_value(t, resolve_tooltip_pointer(Point2{80, 70}, plot, anchor, tip), TooltipPointerAction.KeepTooltip) // inclusive corner
	testing.expect_value(t, resolve_tooltip_pointer(Point2{60, 80}, plot, anchor, tip), TooltipPointerAction.TrackPlot)
	testing.expect_value(t, resolve_tooltip_pointer(Point2{10, 10}, plot, anchor, tip), TooltipPointerAction.TrackPlot)
	testing.expect_value(t, resolve_tooltip_pointer(Point2{200, 100}, plot, anchor, tip), TooltipPointerAction.TrackPlot)
	testing.expect_value(t, resolve_tooltip_pointer(Point2{250, 50}, plot, anchor, tip), TooltipPointerAction.Dismiss)
	testing.expect_value(t, resolve_tooltip_pointer(Point2{NAN_F32, 50}, plot, anchor, tip), TooltipPointerAction.Dismiss)
	testing.expect_value(t, resolve_tooltip_pointer(Point2{50, INF_F32}, plot, anchor, tip), TooltipPointerAction.Dismiss)
	// Invalid plot bounds never track.
	testing.expect_value(t, resolve_tooltip_pointer(Point2{10, 10}, Rect2{}, anchor, tip), TooltipPointerAction.Dismiss)
}

// ---------------------------------------------------------------------------
// Integration

@(test)
test_ind_integration_layout_hits_labels_and_tooltip :: proc(t: ^testing.T) {
	s: Storage
	init_storage(&s, context.allocator)
	defer destroy_storage(&s)

	params := default_stacked_bar_layout_params()
	plot := Rect2{40, 10, 500, 200}
	rows := [][]f64{{3, 4}, {10, 1}, {0, 0}, {5, 5}, {2, 8}}
	layout, st := compute_stacked_bar_layout(rows, nil, plot, params, &s)
	testing.expect_value(t, st, Status.Ok)
	testing.expect_value(t, len(layout.columns), 5)

	centers: [5]f32
	widths: [5]f32
	for i in 0 ..< 5 {
		col := layout.columns[i]
		centers[i] = col.bar_x + col.bar_width * 0.5
		widths[i] = 30
		idx, ok := hit_test_bar_column(&layout, Point2{centers[i], plot.y + 1})
		testing.expect(t, ok)
		testing.expect_value(t, idx, i)
	}

	total_before := layout.columns[1].total
	seg_before := layout.columns[1].segments[0].rect
	labels, lst := compute_x_axis_labels(centers[:], widths[:], plot.x, plot.width, 4, &s)
	testing.expect_value(t, lst, Status.Ok)
	// 100 px slots with 30 px labels never overlap.
	testing.expect_value(t, len(labels), 5)
	// Layout views survive a label computation (separate backing arrays).
	testing.expect_value(t, layout.columns[1].total, total_before)
	testing.expect_value(t, layout.columns[1].segments[0].rect, seg_before)

	// Tooltip for the hovered column placed relative to its stack top.
	rw: [2]RowWidths
	rl: [2]u64
	m := base_metrics(rw[:], rl[:])
	col := layout.columns[1]
	anchor := Rect2{col.bar_x, col.stack_top_y, col.bar_width, plot.y + plot.height - col.stack_top_y}
	vp := Size2{640, 320}
	tl := compute_tooltip_layout(&m, anchor, plot, vp, 8)
	testing.expect_value(t, tl.scroll_mode, TooltipScrollMode.None)
	tip := Rect2{tl.origin.x, tl.origin.y, tl.box_size.width, tl.box_size.height}
	testing.expect(t, tip.x >= 8 && tip.x + tip.width <= vp.width - 8)
	testing.expect(t, tip.y >= 8 && tip.y + tip.height <= vp.height - 8)
	// A pointer on the tooltip keeps it; one over another column inside the plot tracks.
	mid := Point2{tip.x + tip.width * 0.5, tip.y + tip.height * 0.5}
	testing.expect_value(t, resolve_tooltip_pointer(mid, plot, anchor, tip), TooltipPointerAction.KeepTooltip)
}

// ---------------------------------------------------------------------------
// Allocation

@(test)
test_ind_tracking_balanced_after_mixed_use :: proc(t: ^testing.T) {
	g: mem.Tracking_Allocator
	alloc := begin_guard(&g)
	s: Storage
	init_storage(&s, alloc)
	params := default_stacked_bar_layout_params()
	rows := [][]f64{{1, 2, 3}, {4, 5, 6}}
	plot := Rect2{0, 0, 200, 100}
	for _ in 0 ..< 20 {
		_, st := compute_stacked_bar_layout(rows, nil, plot, params, &s)
		testing.expect_value(t, st, Status.Ok)
		_, st = nice_y_ticks(1234, 6, &s)
		testing.expect_value(t, st, Status.Ok)
		c := []f32{10, 100}
		w := []f32{20, 20}
		_, st = compute_x_axis_labels(c, w, 0, 200, 2, &s)
		testing.expect_value(t, st, Status.Ok)
	}
	destroy_storage(&s)
	end_guard(t, &g)
	// Destroy is idempotent on the zeroed owner.
	destroy_storage(&s)
}
