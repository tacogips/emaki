#+test
package widgets

import "core:testing"

// Compare each returned visible box against independent point membership in
// the unclipped box, row clip and viewport. Coordinates are whole ticks, so
// each sampled midpoint detects even a one-tick sliver.
@(test)
build_boxes_fractional_clip_point_oracle :: proc(t: ^testing.T) {
	items := [2]Item{button(7, "same", 9), button(8, "same", 10)}
	metrics := [2]Metric{{0, 0}, {0, 0}}
	for origin_x in -2..=2 {
		for clip_x in 1022..=1026 {
			rows := [1]Row{toolbar({f64(origin_x)/64, 0}, {f64(clip_x)/64, 0, 40, 8}, items[:])}
			boxes: [2]Box
			testing.expect_value(t, build_boxes({40, 8}, 1, rows[:], metrics[:], boxes[:]), Error.None)
			for i in 0..<2 {
				left := origin_x + i*1280
				for x in 1019..=1284 {
					// Midpoints lie strictly inside an integer tick interval.
					want := x >= left && x < left+1024 && x >= clip_x && x >= 0 && x < 2560
					point := (f32(x)+0.5)/64
					got := boxes[i].visible && boxes[i].bounds.x0 <= point && point < boxes[i].bounds.x1 &&
						boxes[i].bounds.y0 <= 4 && 4 < boxes[i].bounds.y1
					testing.expect_value(t, got, want)
				}
			}
		}
	}
}

// Check caller-owned results and failure atomicity independently of staging.
@(test)
build_boxes_copy_and_validation_failure :: proc(t: ^testing.T) {
	items := [?]Item{button(7, "同じ", 9), toggle_button(8, "同じ", 10, true)}
	rows := [?]Row{toolbar({0, 0}, {24, 0, 52, 24}, items[:])}
	metrics := [?]Metric{{8, 16}, {8, 16}}
	boxes: [2]Box
	testing.expect_value(t, build_boxes({64, 64}, 2, rows[:], metrics[:], boxes[:]), Error.None)
	// First box ends exactly at the clip's lower edge. The next starts at 28.
	testing.expect(t, !boxes[0].visible && boxes[1].visible)
	testing.expect_value(t, boxes[1].bounds.x0, f32(28))
	testing.expect_value(t, boxes[1].bounds.x1, f32(52))
	testing.expect_value(t, boxes[1].id, items[1].id)
	testing.expect_value(t, boxes[1].action, items[1].action)
	testing.expect(t, boxes[1].selected && !boxes[1].disabled)
	before := boxes
	items[1].action = 99
	items[1].selected = false
	testing.expect_value(t, boxes, before)
	items[1].id = items[0].id
	testing.expect_value(t, build_boxes({64, 64}, 2, rows[:], metrics[:], boxes[:]), Error.Duplicate_ID)
	testing.expect_value(t, boxes, before)
	items[1].id = 8
	metrics[1].advance = -1
	testing.expect_value(t, build_boxes({64, 64}, 2, rows[:], metrics[:], boxes[:]), Error.Invalid_Metric)
	testing.expect_value(t, boxes, before)
}

@(test)
build_boxes_clips_without_reflow :: proc(t: ^testing.T) {
	items := [?]Item{button(1, "same", 9), disabled(toggle_button(2, "same", 10, true))}
	rows := [?]Row{toolbar({-2, 1}, {0, 0, 25, 30}, items[:])}
	metrics := [?]Metric{{8, 16}, {8, 12}}
	boxes: [2]Box
	testing.expect_value(t, build_boxes({64, 64}, 1, rows[:], metrics[:], boxes[:]), Error.None)
	testing.expect(t, boxes[0].visible && !boxes[1].visible)
	testing.expect_value(t, boxes[0].rect.left, f32(-2))
	testing.expect_value(t, boxes[0].bounds.x0, f32(0))
	testing.expect_value(t, boxes[0].bounds.x1, f32(22))
	testing.expect_value(t, boxes[1].rect.left, f32(26))
	// The second box starts beyond the clip, so it remains in the table but is hidden.
	testing.expect(t, boxes[1].disabled && boxes[1].selected)
	testing.expect_value(t, boxes[1].bounds.x0, f32(0))
}

// Quarter-tick inputs give an integer oracle for upward rounding without
// calling the production quantizer.
@(test)
row_envelope_quarter_tick_oracle :: proc(t: ^testing.T) {
	metrics: [3]Metric
	for count in 0..=3 {
		for a in 0..=4 { for b in 0..=4 { for c in 0..=4 {
			quarters := [3]int{a, b, c}
			width, height: i64
			for i in 0..<count {
				q := quarters[i]
				metrics[i] = {advance = f64(q)/256, height = f64(4-q)/256}
				width += i64((q+3)/4) + 16*64
				height = max(height, i64((4-q+3)/4))
			}
			if count > 0 {
				width += i64(count-1)*4*64
				height += 8*64
			}
			l, top, r, bottom, err := row_envelope({-1, 2}, metrics[:count])
			testing.expect_value(t, err, Error.None)
			testing.expect_value(t, l, i64(-64))
			testing.expect_value(t, top, i64(128))
			testing.expect_value(t, r, i64(-64)+width)
			testing.expect_value(t, bottom, i64(128)+height)
		} } }
	}
}

@(test)
layout_intersection_half_open :: proc(t: ^testing.T) {
	a := Tick_Bounds{-64, -32, 128, 96}
	b := Tick_Bounds{0, -64, 192, 64}
	r, visible := intersect_ticks(a, b)
	testing.expect(t, visible)
	testing.expect_value(t, r, Tick_Bounds{0, -32, 128, 64})
	for empty in ([?]Tick_Bounds{
		{128, -32, 192, 96}, {-64, 96, 128, 128},
		{200, 200, 300, 300}, {0, 0, 0, 10},
	}) {
		r, visible = intersect_ticks(a, empty)
		testing.expect(t, !visible)
		testing.expect_value(t, r, Tick_Bounds{})
	}
}

// Compare the returned box with pointwise set intersection, including
// reversed and empty inputs. This oracle does not calculate output edges.
@(test)
layout_intersection_matches_point_membership :: proc(t: ^testing.T) {
	for al in -2..=2 { for ar in -2..=2 {
		for bl in -2..=2 { for br in -2..=2 {
			for at in -1..=1 { for ab in -1..=1 {
				for bt in -1..=1 { for bb in -1..=1 {
					a := Tick_Bounds{i64(al), i64(at), i64(ar), i64(ab)}
					b := Tick_Bounds{i64(bl), i64(bt), i64(br), i64(bb)}
					r, visible := intersect_ticks(a, b)
					reverse, reverse_visible := intersect_ticks(b, a)
					testing.expect_value(t, visible, reverse_visible)
					testing.expect_value(t, r, reverse)
					if !visible { testing.expect_value(t, r, Tick_Bounds{}) }
					any := false
					for x in -2..=2 { for y in -1..=1 {
						px, py := i64(x), i64(y)
						in_a := a.left <= px && px < a.right && a.top <= py && py < a.bottom
						in_b := b.left <= px && px < b.right && b.top <= py && py < b.bottom
						in_r := visible && r.left <= px && px < r.right && r.top <= py && py < r.bottom
						testing.expect_value(t, in_r, in_a && in_b)
						any = any || (in_a && in_b)
					} }
					testing.expect_value(t, visible, any)
				} }
			} }
		} }
	} }
}

@(test)
row_envelope_padding_gaps_and_bounds :: proc(t: ^testing.T) {
	metrics := [?]Metric{{advance = 8, height = 16}, {advance = 3.001, height = 12}}
	l, top, r, b, err := row_envelope({-1, 0.5}, metrics[:])
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, l, i64(-64))
	testing.expect_value(t, top, i64(32))
	testing.expect_value(t, r, i64(-64 + 24*64 + 4*64 + 19*64 + 1))
	testing.expect_value(t, b, i64(32 + 24*64))
	l, top, r, b, err = row_envelope({2, 3}, nil)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, l == r && top == b)
	_, _, _, _, err = row_envelope({131072, 0}, metrics[:1])
	testing.expect_value(t, err, Error.Range)
	invalid := [?]Metric{{advance = 131072, height = 0}, {advance = -1, height = 0}}
	_, _, _, _, err = row_envelope({0, 0}, invalid[:])
	testing.expect_value(t, err, Error.Invalid_Metric)
}

@(test)
row_envelope_exact_limits_and_precedence :: proc(t: ^testing.T) {
	// One zero-sized label still contributes 16 by 8 points of padding.
	zero := [?]Metric{{advance = 0, height = 0}}
	l, top, r, b, err := row_envelope({131056, 131064}, zero[:])
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, l, i64(131056*64))
	testing.expect_value(t, top, i64(131064*64))
	testing.expect_value(t, r, i64(1 << 23))
	testing.expect_value(t, b, i64(1 << 23))
	_, _, _, _, err = row_envelope({131056 + 1.0/64, 0}, zero[:])
	testing.expect_value(t, err, Error.Range)
	_, _, _, _, err = row_envelope({0, 131064 + 1.0/64}, zero[:])
	testing.expect_value(t, err, Error.Range)

	// Empty rows at either domain boundary have no padding.
	l, top, r, b, err = row_envelope({-131072, 131072}, nil)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, l == -(1 << 23) && top == 1 << 23 && l == r && top == b)

	invalid := [?]Metric{{advance = 131072, height = 0}, {advance = 0, height = -1}}
	_, _, _, _, err = row_envelope({0, 0}, invalid[:])
	testing.expect_value(t, err, Error.Invalid_Metric)
	_, _, _, _, err = row_envelope({131073, 0}, invalid[:])
	testing.expect_value(t, err, Error.Invalid_Origin)
}

@(test)
row_envelope_order_and_maximum_height :: proc(t: ^testing.T) {
	first := [?]Metric{{advance = 1.0/128, height = 7}, {advance = 2, height = 3}, {advance = 4, height = 5}}
	reversed := [?]Metric{{advance = 4, height = 5}, {advance = 2, height = 3}, {advance = 1.0/128, height = 7}}
	l, top, r, b, err := row_envelope({-2, -3}, first[:])
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, r-l, i64(1 + (2+4+3*16+2*4)*64))
	testing.expect_value(t, b-top, i64((7+8)*64))
	l2, top2, r2, b2, err2 := row_envelope({-2, -3}, reversed[:])
	testing.expect_value(t, err2, Error.None)
	testing.expect(t, l == l2 && top == top2 && r == r2 && b == b2)
}

@(test)
layout_tick_rounding :: proc(t: ^testing.T) {
	for c in ([?]struct { value: f64, ticks: i64 }{
		{0, 0}, {0.5/64, 1}, {-0.5/64, 0}, {-1.5/64, -1},
		{131072, 1 << 23}, {-131072, -(1 << 23)},
	}) {
		got, ok := coordinate_ticks(c.value)
		testing.expect(t, ok)
		testing.expect_value(t, got, c.ticks)
	}
	_, ok := coordinate_ticks(131073)
	testing.expect(t, !ok)
	for c in ([?]struct { value: f64, ticks: i64 }{{0, 0}, {0.001, 1}, {1, 64}, {131072, 1 << 23}}) {
		got, valid := metric_ticks(c.value)
		testing.expect(t, valid)
		testing.expect_value(t, got, c.ticks)
	}
	_, ok = metric_ticks(-0.001)
	testing.expect(t, !ok)
}

@(test)
layout_rounding_immediately_below_tie :: proc(t: ^testing.T) {
	// The predecessor of 0.5 must not be rounded up by an intermediate
	// floating-point addition of 0.5.
	got, ok := coordinate_ticks(0.49999999999999994 / 64)
	testing.expect(t, ok)
	testing.expect_value(t, got, i64(0))
}

@(test)
layout_rounding_neighbors_of_signed_ties :: proc(t: ^testing.T) {
	// Adjacent representable scaled values on either side of both ties.
	// The expected results come directly from nearest-tick, ties toward +infinity.
	for c in ([?]struct { scaled: f64, ticks: i64 }{
		{0.49999999999999994, 0}, {0.5, 1}, {0.5000000000000001, 1},
		{-0.5000000000000001, -1}, {-0.5, 0}, {-0.49999999999999994, 0},
		{-1.5000000000000002, -2}, {-1.5, -1}, {-1.4999999999999998, -1},
	}) {
		got, ok := coordinate_ticks(c.scaled / 64)
		testing.expect(t, ok)
		testing.expect_value(t, got, c.ticks)
	}
}

@(test)
layout_rect_endpoints :: proc(t: ^testing.T) {
	_, ok := tick_rect(-100, -50, 101, 51)
	testing.expect(t, ok)
	_, ok = tick_rect(2, 0, 1, 1)
	testing.expect(t, !ok)
	_, ok = tick_rect(-(1 << 23), 0, 1, 1)
	testing.expect(t, !ok)
	_, ok = tick_rect(0, 0, (1 << 23)+1, 1)
	testing.expect(t, !ok)
}

// The contract rounds coordinates to nearest tick, with ties toward +infinity,
// and rounds nonnegative metrics up so measured content is never undersized.
@(test)
layout_quantization_boundaries :: proc(t: ^testing.T) {
	for n in -128..<128 {
		base := f64(n)/64
		for delta in ([?]f64{-0.49/64, 0, 0.49/64}) {
			got, ok := coordinate_ticks(base + delta)
			testing.expect(t, ok)
			testing.expect_value(t, got, i64(n))
		}
		got, ok := coordinate_ticks(base + 0.5/64)
		testing.expect(t, ok)
		testing.expect_value(t, got, i64(n + 1))
	}
	for n in 0..<128 {
		got, ok := metric_ticks(f64(n)/64)
		testing.expect(t, ok)
		testing.expect_value(t, got, i64(n))
		got, ok = metric_ticks((f64(n)+0.25)/64)
		testing.expect(t, ok)
		testing.expect_value(t, got, i64(n+1))
	}
	_, ok := coordinate_ticks(-131072.01)
	testing.expect(t, !ok)
	_, ok = metric_ticks(131072.01)
	testing.expect(t, !ok)
}

@(test)
layout_rect_preserves_tick_coordinates :: proc(t: ^testing.T) {
	// Exercise zero-area, negative, fractional, and extreme endpoints.
	for c in ([?]struct { l, top, r, b: i64 }{
		{0, 0, 0, 0}, {-1, -65, 1, 65},
		{-(1 << 23), -(1 << 23), 0, 0},
		{0, 0, 1 << 23, 1 << 23},
		{(1 << 23)-1, -(1 << 23), 1 << 23, -(1 << 23)+1},
	}) {
		r, ok := tick_rect(c.l, c.top, c.r, c.b)
		testing.expect(t, ok)
		testing.expect_value(t, f64(r.left)*64, f64(c.l))
		testing.expect_value(t, f64(r.top)*64, f64(c.top))
		testing.expect_value(t, f64(r.left+r.width)*64, f64(c.r))
		testing.expect_value(t, f64(r.top+r.height)*64, f64(c.b))
	}
	_, ok := tick_rect(0, 2, 1, 1)
	testing.expect(t, !ok)
	_, ok = tick_rect(0, -(1 << 23), 1, 1)
	testing.expect(t, !ok)
}

@(test)
layout_validation_order_and_visible_overlap :: proc(t: ^testing.T) {
	items := [1]Item{{id = 1}}
	rows := [2]Row{
		{origin = {0, 0}, clip = {0, 0, 100, 100}, items = items[:]},
		{origin = {0, 8}, clip = {0, 0, 100, 100}, items = items[:]},
	}
	metrics := [2]Metric{{0, 0}, {0, 0}}
	testing.expect_value(t, validate_layout({100, 100}, rows[:], metrics[:]), Error.None)
	rows[1].origin[1] = 7
	testing.expect_value(t, validate_layout({100, 100}, rows[:], metrics[:]), Error.Overlap)
	rows[1].clip.left = 20
	testing.expect_value(t, validate_layout({100, 100}, rows[:], metrics[:]), Error.None)
	rows[0].origin[0] = 131072
	metrics[1].advance = -1
	testing.expect_value(t, validate_layout({100, 100}, rows[:], metrics[:]), Error.Invalid_Metric)
	testing.expect_value(t, validate_layout({100, 100}, rows[:], metrics[:1]), Error.Invalid_Count)
}

@(test)
layout_range_precedes_earlier_overlap :: proc(t: ^testing.T) {
	items := [1]Item{{id = 1}}
	rows := [3]Row{
		{origin = {0, 0}, clip = {0, 0, 100, 100}, items = items[:]},
		{origin = {0, 0}, clip = {0, 0, 100, 100}, items = items[:]},
		{origin = {131072, 0}, clip = {0, 0, 100, 100}, items = items[:]},
	}
	metrics := [3]Metric{}
	testing.expect_value(t, validate_layout({100, 100}, rows[:], metrics[:]), Error.Range)
}

// Point membership independently detects overlap for integral bounds. Each
// one-item row has a 16 by 8 point envelope when its metric is zero.
@(test)
layout_visible_overlap_point_oracle :: proc(t: ^testing.T) {
	items := [1]Item{{id = 1}}
	metrics := [2]Metric{}
	for x in -2..=3 { for y in -2..=3 {
		for clip_left in -1..=2 { for clip_right in clip_left..=3 {
			rows := [2]Row{
				{origin = {0, 0}, clip = {0, 0, 3, 3}, items = items[:]},
				{origin = {f64(x), f64(y)}, clip = {f64(clip_left), 0, f64(clip_right), 3}, items = items[:]},
			}
			overlaps := false
			for px in 0..<3 { for py in 0..<3 {
				in_first := px < 16 && py < 8
				in_second := x <= px && px < x+16 && y <= py && py < y+8 && clip_left <= px && px < clip_right
				overlaps = overlaps || (in_first && in_second)
			} }
			expected := Error.None
			if overlaps { expected = .Overlap }
			testing.expect_value(t, validate_layout({3, 3}, rows[:], metrics[:]), expected)
		} }
	} }
}

// One-tick clips distinguish a touching boundary from a one-tick overlap.
// The empty middle row also exercises metric offsets when comparing prior rows.
@(test)
layout_fractional_overlap_with_empty_row :: proc(t: ^testing.T) {
	items := [1]Item{{id = 1}}
	metrics := [2]Metric{{0, 0}, {1, 0}}
	for tick in 1022..=1026 {
		for clip_tick in 1022..=1026 {
			rows := [3]Row{
				{origin = {0, 0}, clip = {0, 0, 32, 8}, items = items[:]},
				{origin = {0, 0}, clip = {0, 0, 32, 8}},
				{origin = {f64(tick)/64, 0}, clip = {f64(clip_tick)/64, 0, 32, 8}, items = items[:]},
			}
			// First row ends at tick 1024; the second starts at the later
			// of its origin and clip edge. Both are visible within the viewport.
			expected := Error.None
			if tick < 1024 && clip_tick < 1024 { expected = .Overlap }
			testing.expect_value(t, validate_layout({32, 8}, rows[:], metrics[:]), expected)
		}
	}
}

@(test)
layout_rejects_missing_metric_storage :: proc(t: ^testing.T) {
	items := [1]Item{button(1, "a", 1)}
	rows := [1]Row{toolbar({0, 0}, {0, 0, 100, 100}, items[:])}
	metrics := transmute([]Metric)[2]uintptr{0, 1}
	testing.expect_value(t, validate_layout({100, 100}, rows[:], metrics), Error.Invalid_Count)
}

// Count/storage errors must be reported before inspecting malformed metrics
// or calculating an invalid row envelope. Empty nil storage remains valid.
@(test)
layout_metric_storage_error_precedence :: proc(t: ^testing.T) {
	items := [1]Item{button(1, "a", 1)}
	rows := [1]Row{toolbar({131072, 0}, {0, 0, 100, 100}, items[:])}
	missing := transmute([]Metric)[2]uintptr{0, 1}
	testing.expect_value(t, validate_layout({100, 100}, rows[:], missing), Error.Invalid_Count)
	bad := [1]Metric{{-1, 0}}
	testing.expect_value(t, validate_layout({100, 100}, rows[:], bad[:]), Error.Invalid_Metric)
	valid := [1]Metric{{0, 0}}
	testing.expect_value(t, validate_layout({100, 100}, rows[:], valid[:]), Error.Range)
	empty_rows: []Row
	empty_metrics: []Metric
	testing.expect_value(t, validate_layout({100, 100}, empty_rows, empty_metrics), Error.None)
}

// A non-adjacent overlap must use each prior row's own metric range. The
// middle row is clipped away but still consumes two metrics in the flat list.
@(test)
layout_nonadjacent_overlap_uses_flat_metric_offsets :: proc(t: ^testing.T) {
	one := [1]Item{{id = 1}}
	two := [2]Item{{id = 2}, {id = 3}}
	rows := [3]Row{
		{origin = {0, 0}, clip = {0, 0, 100, 100}, items = one[:]},
		{origin = {0, 30}, clip = {0, 0, 0, 0}, items = two[:]},
		{origin = {20, 0}, clip = {0, 0, 100, 100}, items = one[:]},
	}
	metrics := [4]Metric{{4, 0}, {50, 0}, {30, 0}, {0, 0}}
	// The first envelope ends at x=20, so the third only touches it.
	testing.expect_value(t, validate_layout({100, 100}, rows[:], metrics[:]), Error.None)
	rows[2].origin[0] = 20 - 1.0/64
	testing.expect_value(t, validate_layout({100, 100}, rows[:], metrics[:]), Error.Overlap)
	// Clipping off the final tick restores separation without changing metrics.
	rows[2].clip.left = 20
	testing.expect_value(t, validate_layout({100, 100}, rows[:], metrics[:]), Error.None)
}

// Reordering whole rows and their metrics must preserve the overlap result.
// The first row ends at x=20; only the third row moves across that edge.
@(test)
layout_overlap_is_independent_of_row_order :: proc(t: ^testing.T) {
	item := [1]Item{{id = 1}}
	orders := [6][3]int{{0, 1, 2}, {0, 2, 1}, {1, 0, 2}, {1, 2, 0}, {2, 0, 1}, {2, 1, 0}}
	for tick in 1279..=1281 {
		base := [3]Row{
			{origin = {0, 0}, clip = {0, 0, 100, 100}, items = item[:]},
			{origin = {0, 30}, clip = {0, 0, 100, 100}, items = item[:]},
			{origin = {f64(tick)/64, 0}, clip = {0, 0, 100, 100}, items = item[:]},
		}
		base_metrics := [3]Metric{{4, 0}, {40, 2}, {1, 0}}
		expected := Error.None
		if tick < 1280 { expected = .Overlap }
		for order in orders {
			rows: [3]Row
			metrics: [3]Metric
			for index in 0..<3 {
				rows[index] = base[order[index]]
				metrics[index] = base_metrics[order[index]]
			}
			testing.expect_value(t, validate_layout({100, 100}, rows[:], metrics[:]), expected)
		}
	}
}
