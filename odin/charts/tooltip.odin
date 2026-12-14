package charts

import "core:math"

TooltipOverflowMode :: enum u8 {
	FitsInPlot,
	FitsInViewport,
	ConstrainedToViewport,
}

TooltipScrollMode :: enum u8 {
	None,
	RowsOnly,
	WholePanel,
}

TooltipPointerAction :: enum u8 {
	KeepTooltip,
	TrackPlot,
	Dismiss,
}

RowWidths :: struct {
	label, value: f32,
}

// TooltipContentMetrics borrows row_widths and row_lines from the caller.
// Missing row_lines entries count as one line, extras are ignored.
TooltipContentMetrics :: struct {
	header_width:                             f32,
	header_lines:                             u64,
	row_widths:                               []RowWidths,
	row_lines:                                []u64,
	total_row_width:                          RowWidths,
	total_lines:                              u64,
	line_height, padding_x, padding_y, row_gap: f32,
	swatch_and_gap, col_gap, divider_height, anchor_gap: f32,
}

TooltipTargetWidth :: struct {
	natural_width, final_box_width, final_inner_width: f32,
	is_width_constrained:                              bool,
}

TooltipLayout :: struct {
	origin:               Point2,
	box_size, content_size: Size2,
	overflow_mode:        TooltipOverflowMode,
	scroll_mode:          TooltipScrollMode,
	scroll_rows:          bool,
	rows_viewport_height: OptionalF32,
}

// tooltip_target_width is pass one: unwrapped natural width and final box and
// inner widths. Linear scan over rows with constant scratch.
tooltip_target_width :: proc(metrics: ^TooltipContentMetrics, viewport_size: Size2, margin: f32) -> TooltipTargetWidth {
	padding_x := sanitize_non_negative_f32(metrics.padding_x)
	swatch_and_gap := sanitize_non_negative_f32(metrics.swatch_and_gap)
	col_gap := sanitize_non_negative_f32(metrics.col_gap)
	safe_margin := sanitize_non_negative_f32(margin)

	header_w := sanitize_non_negative_f32(metrics.header_width)
	max_row_w: f32 = 0
	for row in metrics.row_widths {
		w := swatch_and_gap + sanitize_non_negative_f32(row.label) + col_gap + sanitize_non_negative_f32(row.value)
		max_row_w = f32_max(max_row_w, w)
	}
	total_w :=
		sanitize_non_negative_f32(metrics.total_row_width.label) +
		col_gap +
		sanitize_non_negative_f32(metrics.total_row_width.value)

	natural_width := f32_max(f32_max(header_w, max_row_w), total_w) + 2.0 * padding_x
	avail_w := f32_max(sanitize_non_negative_f32(viewport_size.width) - 2.0 * safe_margin, 0)
	final_box_width := f32_min(natural_width, avail_w)
	final_inner_width := f32_max(final_box_width - 2.0 * padding_x, 1.0)
	is_width_constrained := natural_width > final_box_width

	return TooltipTargetWidth {
		natural_width = natural_width,
		final_box_width = final_box_width,
		final_inner_width = final_inner_width,
		is_width_constrained = is_width_constrained,
	}
}

row_needs_vertical_stack :: proc(swatch_and_gap, min_label_width, col_gap, value_width, final_inner_width: f32) -> bool {
	required :=
		sanitize_non_negative_f32(swatch_and_gap) +
		sanitize_non_negative_f32(min_label_width) +
		sanitize_non_negative_f32(col_gap) +
		sanitize_non_negative_f32(value_width)
	return required > sanitize_non_negative_f32(final_inner_width)
}

estimate_wrapped_lines :: proc(text_width, wrap_width: f32) -> u64 {
	if !is_finite(text_width) || text_width <= 0 || !is_finite(wrap_width) || wrap_width <= 0 {
		return 1
	}
	lines := math.ceil(text_width / wrap_width)
	if !is_finite(lines) || lines <= 1.0 {
		return 1
	}
	return float_to_u64_sat(lines)
}

@(private)
sanitize_coord :: proc(v: f32) -> f32 {
	if is_finite(v) {
		return v
	}
	return 0
}

// place_floating_tooltip: Lean model placeTooltip (proofs/Charts.lean). Prefers
// the right of anchor, flips left on overflow, then clamps each axis.
place_floating_tooltip :: proc(anchor: Rect2, tooltip_size: Size2, bounds: Rect2, margin, gap: f32) -> Point2 {
	safe_margin := sanitize_non_negative_f32(margin)
	safe_gap := sanitize_non_negative_f32(gap)
	tw := sanitize_non_negative_f32(tooltip_size.width)
	th := sanitize_non_negative_f32(tooltip_size.height)

	ax := sanitize_coord(anchor.x)
	ay := sanitize_coord(anchor.y)
	aw := sanitize_non_negative_f32(anchor.width)

	bx := sanitize_coord(bounds.x)
	by := sanitize_coord(bounds.y)
	bw := sanitize_non_negative_f32(bounds.width)
	bh := sanitize_non_negative_f32(bounds.height)

	right_x := ax + aw + safe_gap
	raw_x := right_x
	if right_x + tw > bx + bw - safe_margin {
		raw_x = ax - safe_gap - tw
	}

	min_x := bx + safe_margin
	max_x := f32_max(bx + bw - safe_margin - tw, min_x)
	min_y := by + safe_margin
	max_y := f32_max(by + bh - safe_margin - th, min_y)

	return Point2{x = clamp_f32(raw_x, min_x, max_x), y = clamp_f32(ay, min_y, max_y)}
}

// compute_tooltip_layout is pass two: post-wrap heights, overflow tier, scroll
// mode and clamped origin. Linear in the number of rows.
compute_tooltip_layout :: proc(
	metrics: ^TooltipContentMetrics,
	anchor_in_viewport, plot_in_viewport: Rect2,
	viewport_size: Size2,
	margin: f32,
) -> TooltipLayout {
	safe_margin := sanitize_non_negative_f32(margin)
	line_height := sanitize_non_negative_f32(metrics.line_height)
	padding_y := sanitize_non_negative_f32(metrics.padding_y)
	row_gap := sanitize_non_negative_f32(metrics.row_gap)
	divider_height := sanitize_non_negative_f32(metrics.divider_height)
	anchor_gap := sanitize_non_negative_f32(metrics.anchor_gap)

	width_info := tooltip_target_width(metrics, viewport_size, safe_margin)
	natural_width := width_info.natural_width

	header_lines := metrics.header_lines
	if header_lines < 1 {
		header_lines = 1
	}
	header_block_h := f32(header_lines) * line_height + row_gap
	rows_count := len(metrics.row_widths)
	rows_block_h: f32 = 0
	if rows_count != 0 {
		total_row_lines: u64 = 0 // wraps modulo 2^64 like the Rust release sum
		for i in 0 ..< rows_count {
			lines: u64 = 1
			if i < len(metrics.row_lines) {
				lines = metrics.row_lines[i]
			}
			if lines < 1 {
				lines = 1
			}
			total_row_lines += lines
		}
		rows_block_h = f32(total_row_lines) * line_height + f32(u64(rows_count) - 1) * row_gap
	}
	total_lines := metrics.total_lines
	if total_lines < 1 {
		total_lines = 1
	}
	footer_block_h := divider_height + f32(total_lines) * line_height
	measured_height := 2.0 * padding_y + header_block_h + rows_block_h + footer_block_h

	content_size := Size2{width = natural_width, height = measured_height}

	vp_w := sanitize_non_negative_f32(viewport_size.width)
	vp_h := sanitize_non_negative_f32(viewport_size.height)
	avail_w := f32_max(vp_w - 2.0 * safe_margin, 0)
	avail_h := f32_max(vp_h - 2.0 * safe_margin, 0)
	plot_inner_w := f32_max(sanitize_non_negative_f32(plot_in_viewport.width) - 2.0 * safe_margin, 0)
	plot_inner_h := f32_max(sanitize_non_negative_f32(plot_in_viewport.height) - 2.0 * safe_margin, 0)

	viewport_bounds := rect_from_size(Size2{width = vp_w, height = vp_h})

	if natural_width <= plot_inner_w && measured_height <= plot_inner_h {
		return TooltipLayout {
			origin = place_floating_tooltip(anchor_in_viewport, content_size, plot_in_viewport, safe_margin, anchor_gap),
			box_size = content_size,
			content_size = content_size,
			overflow_mode = .FitsInPlot,
			scroll_mode = .None,
		}
	}

	if natural_width <= avail_w && measured_height <= avail_h {
		return TooltipLayout {
			origin = place_floating_tooltip(anchor_in_viewport, content_size, viewport_bounds, safe_margin, anchor_gap),
			box_size = content_size,
			content_size = content_size,
			overflow_mode = .FitsInViewport,
			scroll_mode = .None,
		}
	}

	box_size := Size2 {
		width  = width_info.final_box_width,
		height = f32_min(measured_height, avail_h),
	}
	origin := place_floating_tooltip(anchor_in_viewport, box_size, viewport_bounds, safe_margin, anchor_gap)

	inner_avail_h := f32_max(box_size.height - 2.0 * padding_y, 0)
	pinned_h := header_block_h + footer_block_h
	min_rows_h: f32 = 0
	if rows_count != 0 {
		min_rows_h = line_height
	}

	scroll_mode: TooltipScrollMode
	rows_viewport_height: OptionalF32
	if measured_height <= avail_h {
		scroll_mode = .None
	} else if pinned_h + min_rows_h <= inner_avail_h {
		scroll_mode = .RowsOnly
		rows_viewport_height = OptionalF32{value = inner_avail_h - pinned_h, present = true}
	} else {
		scroll_mode = .WholePanel
		rows_viewport_height = OptionalF32{value = inner_avail_h, present = true}
	}

	return TooltipLayout {
		origin = origin,
		box_size = box_size,
		content_size = content_size,
		overflow_mode = .ConstrainedToViewport,
		scroll_mode = scroll_mode,
		scroll_rows = scroll_mode != .None,
		rows_viewport_height = rows_viewport_height,
	}
}

// tooltip_bridge_corridor spans the strict gap between facing edges, tested in
// order right, left, below, above. Zero if invalid, touching or overlapping.
tooltip_bridge_corridor :: proc(anchor, tooltip: Rect2) -> Rect2 {
	if !rect_valid(anchor) || !rect_valid(tooltip) {
		return Rect2{}
	}

	if left(tooltip) > right(anchor) {
		y0 := f32_min(top(anchor), top(tooltip))
		y1 := f32_max(bottom(anchor), bottom(tooltip))
		return Rect2{x = right(anchor), y = y0, width = left(tooltip) - right(anchor), height = y1 - y0}
	}

	if left(anchor) > right(tooltip) {
		y0 := f32_min(top(anchor), top(tooltip))
		y1 := f32_max(bottom(anchor), bottom(tooltip))
		return Rect2{x = right(tooltip), y = y0, width = left(anchor) - right(tooltip), height = y1 - y0}
	}

	if top(tooltip) > bottom(anchor) {
		x0 := f32_min(left(anchor), left(tooltip))
		x1 := f32_max(right(anchor), right(tooltip))
		return Rect2{x = x0, y = bottom(anchor), width = x1 - x0, height = top(tooltip) - bottom(anchor)}
	}

	if top(anchor) > bottom(tooltip) {
		x0 := f32_min(left(anchor), left(tooltip))
		x1 := f32_max(right(anchor), right(tooltip))
		return Rect2{x = x0, y = bottom(tooltip), width = x1 - x0, height = top(anchor) - bottom(tooltip)}
	}

	return Rect2{}
}

resolve_tooltip_pointer :: proc(pos: Point2, plot_bounds, anchor_bounds, tooltip_bounds: Rect2) -> TooltipPointerAction {
	if !is_finite(pos.x) || !is_finite(pos.y) {
		return .Dismiss
	}
	if contains(tooltip_bounds, pos) {
		return .KeepTooltip
	}
	if contains(tooltip_bridge_corridor(anchor_bounds, tooltip_bounds), pos) {
		return .KeepTooltip
	}
	if contains(plot_bounds, pos) {
		return .TrackPlot
	}
	return .Dismiss
}
