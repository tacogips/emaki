package charts

import "base:runtime"
import "core:math"

NiceScale :: struct {
	min, max, step: f64,
	ticks:          []f64, // view into Storage.ticks
}

StackedBarLayoutParams :: struct {
	target_y_ticks: u64,
	bar_gap_ratio:  f32,
	max_bar_width:  OptionalF32,
	min_bar_width:  f32,
}

GridlineLayout :: struct {
	value: f64,
	y:     f32,
}

BarSegment :: struct {
	series_index: int,
	value:        f64,
	rect:         Rect2,
	is_topmost:   bool,
}

BarColumn :: struct {
	bucket_index:                          int,
	slot_x, slot_width, bar_x, bar_width: f32,
	total:                                 f64,
	stack_top_y:                           f32,
	segments:                              []BarSegment, // view into Storage.segments
}

StackedBarLayout :: struct {
	scale:     NiceScale,
	plot_rect: Rect2,
	gridlines: []GridlineLayout,
	columns:   []BarColumn,
}

LabelAnchorAlignment :: enum u8 {
	Left,
	Center,
	Right,
}

XAxisLabelPlacement :: struct {
	bucket_index:                     int,
	center_x, left_x, max_width:      f32,
	alignment:                        LabelAnchorAlignment,
}

// Storage owns the backing arrays behind every returned view. Initialize with
// init_storage with a real allocator (a zero runtime.Allocator makes any call
// that must grow fail with Allocation_Failed), treat the fields as package managed, never copy a live owner
// and release with destroy_storage.
Storage :: struct {
	allocator: runtime.Allocator,
	ticks:     [dynamic]f64,
	gridlines: [dynamic]GridlineLayout,
	columns:   [dynamic]BarColumn,
	segments:  [dynamic]BarSegment,
	labels:    [dynamic]XAxisLabelPlacement,
}

init_storage :: proc(s: ^Storage, allocator: runtime.Allocator) {
	s^ = {}
	s.allocator = allocator
	set_array_allocator(&s.ticks, allocator)
	set_array_allocator(&s.gridlines, allocator)
	set_array_allocator(&s.columns, allocator)
	set_array_allocator(&s.segments, allocator)
	set_array_allocator(&s.labels, allocator)
}

destroy_storage :: proc(s: ^Storage) {
	delete(s.ticks)
	delete(s.gridlines)
	delete(s.columns)
	delete(s.segments)
	delete(s.labels)
	s^ = {}
}

@(private)
set_array_allocator :: proc(a: ^[dynamic]$T, allocator: runtime.Allocator) {
	(^runtime.Raw_Dynamic_Array)(a).allocator = allocator
}

// prepare sets len(arr) to n, growing capacity in one reservation. On failure
// the array is emptied (views invalidated) but stays usable. Growth through an
// array without an allocator (zero Storage, or init_storage given a zero
// runtime.Allocator) fails with Allocation_Failed instead of silently falling
// back to context.allocator.
@(private)
prepare :: proc(arr: ^[dynamic]$T, n: int) -> Status {
	if n < 0 || n > max(int) / size_of(T) {
		clear(arr)
		return .Overflow
	}
	if n > cap(arr^) {
		if (^runtime.Raw_Dynamic_Array)(arr).allocator.procedure == nil {
			clear(arr)
			return .Allocation_Failed
		}
		if err := reserve(arr, n); err != nil {
			clear(arr)
			return .Allocation_Failed
		}
	}
	if err := resize(arr, n); err != nil {
		clear(arr)
		return .Allocation_Failed
	}
	return .Ok
}

default_stacked_bar_layout_params :: proc() -> StackedBarLayoutParams {
	return StackedBarLayoutParams {
		target_y_ticks = 4,
		bar_gap_ratio = 0.28,
		max_bar_width = OptionalF32{value = 44.0, present = true},
		min_bar_width = 2.0,
	}
}

@(private)
Scale_Plan :: struct {
	max, step:  f64,
	step_count: u64,
}

@(private)
plan_scale :: proc(max_value: f64, target_ticks: u64) -> Scale_Plan {
	sanitized := sanitize_non_negative(max_value)
	effective_max: f64 = 1.0
	if sanitized > 0 {
		effective_max = sanitized
	}
	clamped_ticks := target_ticks
	if clamped_ticks < 2 {
		clamped_ticks = 2
	}
	if clamped_ticks > 12 {
		clamped_ticks = 12
	}
	intervals := f64(clamped_ticks - 1)
	raw_step := effective_max / intervals

	exponent := math.floor(c_log10(raw_step))
	magnitude: f64 = 1.0
	if is_finite(exponent) {
		m := c_pow(10.0, exponent)
		if is_finite(m) && m > 0 {
			magnitude = m
		}
	}

	normalized := raw_step / magnitude
	nice_factor: f64 = 10.0
	if normalized <= 1.0 {
		nice_factor = 1.0
	} else if normalized <= 2.0 {
		nice_factor = 2.0
	} else if normalized <= 5.0 {
		nice_factor = 5.0
	}

	step := nice_factor * magnitude
	if !is_finite(step) || step <= 0 {
		step = effective_max
	}

	step_count := float_to_u64_sat(f64_max(math.ceil(effective_max / step), 1.0))
	mx := step * f64(step_count)
	if !is_finite(mx) {
		step = effective_max
		step_count = 1
		mx = effective_max
	} else {
		for mx < effective_max {
			if step_count != max(u64) {
				step_count += 1
			}
			next_max := step * f64(step_count)
			if !is_finite(next_max) {
				mx = effective_max
				break
			}
			mx = next_max
		}
	}
	return Scale_Plan{max = mx, step = step, step_count = step_count}
}

// nice_y_ticks computes a 1-2-5 scale covering [0, max_value]. Ticks live in
// s.ticks and stay valid until the next nice_y_ticks or layout call.
nice_y_ticks :: proc(max_value: f64, target_ticks: u64, s: ^Storage) -> (NiceScale, Status) {
	clear(&s.ticks)
	plan := plan_scale(max_value, target_ticks)
	limit := u64(max(int)) / size_of(f64)
	if plan.step_count >= limit {
		return {}, .Overflow
	}
	n := int(plan.step_count) + 1
	if st := prepare(&s.ticks, n); st != .Ok {
		return {}, st
	}
	for i in 0 ..< n {
		value: f64
		if i == 0 {
			value = 0
		} else if i == n - 1 {
			value = plan.max
		} else {
			v := f64(i) * plan.step
			value = v == 0 ? 0 : v
		}
		s.ticks[i] = value
	}
	return NiceScale{min = 0, max = plan.max, step = plan.step, ticks = s.ticks[:]}, .Ok
}

@(private)
series_visible :: proc(visible_series: []bool, series_index: int) -> bool {
	if series_index < len(visible_series) {
		return visible_series[series_index]
	}
	return true
}

@(private)
value_to_y :: proc(value: f64, scale_max: f64, plot_rect: Rect2) -> f32 {
	ratio: f64 = 0
	if scale_max > 0 && is_finite(value) {
		ratio = clamp_f64(value / scale_max, 0, 1)
	}
	return bottom(plot_rect) - f32(ratio) * plot_rect.height
}

@(private)
clear_layout_views :: proc(s: ^Storage) {
	clear(&s.ticks)
	clear(&s.gridlines)
	clear(&s.columns)
	clear(&s.segments)
}

// compute_stacked_bar_layout builds scale, gridlines, columns and segments in
// storage. Views stay valid until the next layout or nice_y_ticks call.
compute_stacked_bar_layout :: proc(
	buckets: [][]f64,
	visible_series: []bool,
	plot_rect: Rect2,
	params: StackedBarLayoutParams,
	s: ^Storage,
) -> (
	StackedBarLayout,
	Status,
) {
	clear_layout_views(s)

	if !rect_valid(plot_rect) {
		scale, st := nice_y_ticks(0, params.target_y_ticks, s)
		if st != .Ok {
			return {}, st
		}
		return StackedBarLayout{scale = scale, plot_rect = plot_rect}, .Ok
	}

	max_visible_total: f64 = 0
	segment_total := 0
	for bucket in buckets {
		total: f64 = 0
		for raw_val, series_index in bucket {
			if series_visible(visible_series, series_index) {
				sanitized := sanitize_non_negative(raw_val)
				total += sanitized
				if sanitized > 0 {
					if segment_total == max(int) {
						clear_layout_views(s)
						return {}, .Overflow
					}
					segment_total += 1
				}
			}
		}
		if total > max_visible_total {
			max_visible_total = total
		}
	}

	scale, scale_status := nice_y_ticks(max_visible_total, params.target_y_ticks, s)
	if scale_status != .Ok {
		return {}, scale_status
	}

	if st := prepare(&s.gridlines, len(scale.ticks)); st != .Ok {
		clear_layout_views(s)
		return {}, st
	}
	for tick, i in scale.ticks {
		s.gridlines[i] = GridlineLayout {
			value = tick,
			y     = value_to_y(tick, scale.max, plot_rect),
		}
	}

	if len(buckets) == 0 {
		return StackedBarLayout{scale = scale, plot_rect = plot_rect, gridlines = s.gridlines[:]}, .Ok
	}

	if st := prepare(&s.columns, len(buckets)); st != .Ok {
		clear_layout_views(s)
		return {}, st
	}
	if st := prepare(&s.segments, segment_total); st != .Ok {
		clear_layout_views(s)
		return {}, st
	}

	slot_width := plot_rect.width / f32(len(buckets))
	gap_ratio: f32 = 0.28
	if is_finite(params.bar_gap_ratio) {
		gap_ratio = clamp_f32(params.bar_gap_ratio, 0, 0.8)
	}
	min_bar_w := sanitize_non_negative_f32(params.min_bar_width)
	bar_width := f32_max(slot_width * (1.0 - gap_ratio), min_bar_w)
	if params.max_bar_width.present {
		max_w := params.max_bar_width.value
		if is_finite(max_w) && max_w > 0 {
			bar_width = f32_min(bar_width, max_w)
		}
	}
	bar_width = f32_min(bar_width, slot_width)

	plot_bottom := bottom(plot_rect)
	used := 0
	for bucket, bucket_index in buckets {
		slot_x := plot_rect.x + f32(bucket_index) * slot_width
		bar_x := slot_x + (slot_width - bar_width) * 0.5

		cumulative: f64 = 0
		first := used
		for raw_val, series_index in bucket {
			if !series_visible(visible_series, series_index) {
				continue
			}
			value := sanitize_non_negative(raw_val)
			if value <= 0 {
				continue
			}
			y_bottom := value_to_y(cumulative, scale.max, plot_rect)
			cumulative += value
			y_top := value_to_y(cumulative, scale.max, plot_rect)
			height := f32_max(y_bottom - y_top, 0)
			s.segments[used] = BarSegment {
				series_index = series_index,
				value = value,
				rect = Rect2{x = bar_x, y = y_top, width = bar_width, height = height},
				is_topmost = false,
			}
			used += 1
		}
		stack_top_y := plot_bottom
		if used > first {
			s.segments[used - 1].is_topmost = true
			stack_top_y = top(s.segments[used - 1].rect)
		}

		s.columns[bucket_index] = BarColumn {
			bucket_index = bucket_index,
			slot_x       = slot_x,
			slot_width   = slot_width,
			bar_x        = bar_x,
			bar_width    = bar_width,
			total        = cumulative,
			stack_top_y  = stack_top_y,
			segments     = s.segments[first:used],
		}
	}

	return StackedBarLayout {
			scale = scale,
			plot_rect = plot_rect,
			gridlines = s.gridlines[:],
			columns = s.columns[:],
		},
		.Ok
}

// hit_test_bar_column returns the bucket under pos. Misses are non-finite
// positions, positions outside the plot and layouts without columns.
hit_test_bar_column :: proc(layout: ^StackedBarLayout, pos: Point2) -> (bucket_index: int, ok: bool) {
	if !is_finite(pos.x) || !is_finite(pos.y) || len(layout.columns) == 0 || !contains(layout.plot_rect, pos) {
		return 0, false
	}
	for col in layout.columns {
		if pos.x >= col.slot_x && pos.x < col.slot_x + col.slot_width {
			return col.bucket_index, true
		}
	}
	if pos.x <= right(layout.plot_rect) {
		return layout.columns[len(layout.columns) - 1].bucket_index, true
	}
	return 0, false
}

// compute_x_axis_labels selects non-overlapping labels in input order. The
// result lives in s.labels until the next label computation.
// Lean model: selectVisibleLabels / placeOne / canPlace (proofs/Charts.lean).
// placeOne is the per-center body (width cap, raw_left, clamp), canPlace is the
// `left_x < prev_right + gap` rejection. Theorems selectVisibleLabels_sorted,
// _non_overlapping and _in_bounds cover its exact-domain output.
compute_x_axis_labels :: proc(
	bucket_centers, label_widths: []f32,
	plot_left, plot_width, min_gap: f32,
	s: ^Storage,
) -> (
	[]XAxisLabelPlacement,
	Status,
) {
	clear(&s.labels)
	if len(bucket_centers) == 0 || !is_finite(plot_left) || !is_finite(plot_width) || plot_width <= 0 {
		return nil, .Ok
	}
	if st := prepare(&s.labels, len(bucket_centers)); st != .Ok {
		return nil, st
	}

	gap := sanitize_non_negative_f32(min_gap)
	plot_right := plot_left + plot_width
	placed := 0
	prev_right: f32 = 0
	have_prev := false

	for center_x, bucket_index in bucket_centers {
		if !is_finite(center_x) {
			continue
		}
		raw_width: f32 = 0
		if bucket_index < len(label_widths) {
			raw_width = label_widths[bucket_index]
		}
		eff_w := f32_min(sanitize_non_negative_f32(raw_width), plot_width)
		if eff_w <= 0 {
			continue
		}

		raw_left := center_x - eff_w * 0.5
		max_left := f32_max(plot_right - eff_w, plot_left)
		left_x := clamp_f32(raw_left, plot_left, max_left)
		alignment := LabelAnchorAlignment.Center
		if raw_left < plot_left {
			alignment = .Left
		} else if raw_left > max_left {
			alignment = .Right
		}

		if have_prev && left_x < prev_right + gap {
			continue
		}

		s.labels[placed] = XAxisLabelPlacement {
			bucket_index = bucket_index,
			center_x     = center_x,
			left_x       = left_x,
			max_width    = eff_w,
			alignment    = alignment,
		}
		placed += 1
		prev_right = left_x + eff_w
		have_prev = true
	}

	// Shrinking never reallocates.
	_ = resize(&s.labels, placed)
	return s.labels[:], .Ok
}
