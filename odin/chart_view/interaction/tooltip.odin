package chart_interaction

import charts "../../charts"

// build_tooltip measures and places the hover tooltip in window points before the first
// hovered frame is painted. It never retains temporary strings: formatted values go to
// the scene arena and are referenced by span. On failure tt is left inactive.
@(private)
build_tooltip :: proc(c: ^Chart, plot: charts.Rect2, cols: []charts.BarColumn, first: int, tt: ^Tooltip) -> Status {
	tt^ = {}
	if !c.hover_has || c.cap.active {
		return .Ok
	}
	hi := c.hover_index
	ci := hi - first
	if hi < 0 || hi >= c.data.bucket_count || ci < 0 || ci >= len(cols) {
		return .Ok
	}
	col := cols[ci]
	if col.slot_x + col.slot_width <= 0 || col.slot_x >= plot.width {
		return .Ok
	}

	top_y := plot.y
	if len(col.segments) > 0 {
		top_y += col.stack_top_y
	}
	anchor := charts.Rect2 {
		x      = plot.x + col.bar_x,
		y      = top_y,
		width  = max(col.bar_width, 1),
		height = max(charts.bottom(plot) - top_y, 1),
	}

	nser := c.data.series_count
	if st := ensure_len(c, &c.tt_rows, nser); st != .Ok {
		return st
	}
	if st := ensure_len(c, &c.tt_widths, nser); st != .Ok {
		return st
	}
	if st := ensure_len(c, &c.tt_lines, nser); st != .Ok {
		return st
	}
	header := chart_bucket_label(c, hi)
	header_w := measure(c, header)
	row_values := chart_row(c, hi)

	n := 0
	for i in 0 ..< nser {
		if !c.data.visible[i] {
			continue
		}
		val := 0.0
		if i < len(row_values) {
			val = charts.sanitize_non_negative(row_values[i])
		}
		if val <= 0 {
			continue
		}
		span, fst := format_to_arena(c, val)
		if fst != .Ok {
			return fst
		}
		label := chart_series_label(c, i)
		c.tt_rows[n] = Tooltip_Row {
			series    = i,
			value     = span,
			label_len = len(label),
			lines     = 1,
		}
		c.tt_widths[n] = charts.RowWidths{label = measure(c, label), value = measure(c, chart_text(c, span))}
		c.tt_lines[n] = 1
		n += 1
	}
	total_span, tst := format_to_arena(c, col.total)
	if tst != .Ok {
		return tst
	}
	total_label := chart_total_label(c)
	total_lw := measure(c, total_label)
	total_vw := measure(c, chart_text(c, total_span))

	metrics := charts.TooltipContentMetrics {
		header_width    = header_w,
		header_lines    = 1,
		row_widths      = c.tt_widths[:n],
		row_lines       = c.tt_lines[:n],
		total_row_width = charts.RowWidths{label = total_lw, value = total_vw},
		total_lines     = 1,
		line_height     = LINE_HEIGHT,
		padding_x       = TT_PAD_X,
		padding_y       = TT_PAD_Y,
		row_gap         = TT_ROW_GAP,
		swatch_and_gap  = TT_SWATCH_TOTAL,
		col_gap         = TT_COL_GAP,
		divider_height  = TT_DIVIDER_H,
		anchor_gap      = TT_ANCHOR_GAP,
	}
	margin := c.cfg.tooltip_margin
	viewport := c.viewport
	target := charts.tooltip_target_width(&metrics, viewport, margin)

	total_stacked := false
	if target.is_width_constrained {
		wrap_w := target.final_inner_width
		metrics.header_lines = u64(text_line_count(c.measurer, header, TEXT_SIZE, wrap_w))
		ell_w := measure(c, "…")
		for i in 0 ..< n {
			rw := c.tt_widths[i]
			stacked := charts.row_needs_vertical_stack(TT_SWATCH_TOTAL, TT_MIN_LABEL_W, TT_COL_GAP, rw.value, wrap_w)
			c.tt_rows[i].stacked = stacked
			lines := 1
			if stacked {
				lines += text_line_count(c.measurer, chart_text(c, c.tt_rows[i].value), TEXT_SIZE, wrap_w)
			}
			c.tt_rows[i].lines = lines
			c.tt_lines[i] = u64(lines)
			label_max := wrap_w - TT_SWATCH_TOTAL
			if !stacked {
				label_max -= TT_COL_GAP + rw.value
			}
			if rw.label > label_max {
				fit := c.measurer.fit(c.measurer.user, chart_series_label(c, c.tt_rows[i].series), TEXT_SIZE, max(label_max - ell_w, 0))
				if fit < 0 || fit > c.tt_rows[i].label_len {
					fit = 0
				}
				c.tt_rows[i].label_len = fit
				c.tt_rows[i].label_truncated = true
			}
		}
		total_stacked = charts.row_needs_vertical_stack(0, total_lw, TT_COL_GAP, total_vw, wrap_w)
		metrics.total_lines = 1
		if total_stacked {
			metrics.total_lines += u64(text_line_count(c.measurer, chart_text(c, total_span), TEXT_SIZE, wrap_w))
		}
	}

	layout := charts.compute_tooltip_layout(&metrics, anchor, plot, viewport, margin)

	header_block := f32(max(metrics.header_lines, 1)) * LINE_HEIGHT + TT_ROW_GAP
	lines_sum: u64 = 0
	for i in 0 ..< n {
		lines_sum += c.tt_lines[i]
	}
	rows_block: f32 = 0
	if n > 0 {
		rows_block = f32(lines_sum) * LINE_HEIGHT + f32(n - 1) * TT_ROW_GAP
	}
	footer_block := TT_DIVIDER_H + f32(max(metrics.total_lines, 1)) * LINE_HEIGHT

	tt.active = true
	tt.bucket = hi
	tt.anchor = anchor
	tt.layout = layout
	tt.rows = c.tt_rows[:n]
	tt.total_text = total_span
	tt.total_stacked = total_stacked
	tt.total_lines = int(metrics.total_lines)
	tt.header_lines = int(metrics.header_lines)
	tt.inner_width = target.final_inner_width if target.is_width_constrained else target.natural_width - 2 * TT_PAD_X
	tt.bounds = charts.Rect2{layout.origin.x, layout.origin.y, layout.box_size.width, layout.box_size.height}
	switch layout.scroll_mode {
	case .None:
	case .RowsOnly:
		tt.scroll_extent = rows_block
		tt.scroll_avail = layout.rows_viewport_height.value
	case .WholePanel:
		tt.scroll_extent = header_block + rows_block + footer_block
		tt.scroll_avail = layout.rows_viewport_height.value
	}
	if c.fixture.enabled {
		tt.anchor = c.fixture.anchor
		tt.bounds = c.fixture.panel
		tt.layout.scroll_mode = c.fixture.scroll_mode
		tt.scroll_extent = c.fixture.extent
		tt.scroll_avail = c.fixture.avail
	}
	if tt.layout.scroll_mode != .None {
		tt.max_travel = max(tt.scroll_extent - tt.scroll_avail, 0)
	}
	tt.travel = min(max(c.tt_travel, 0), tt.max_travel)
	return .Ok
}
