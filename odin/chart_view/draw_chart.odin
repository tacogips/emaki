#+build darwin
#+private
package chart_view

// Paints one prepared chart scene in the required order: plot (grid, hovered slot wash,
// stacked segments, rounded tops, empty text) clipped to the plot; the axes and the wrapped
// legend clipped to their own strips; and the tooltip last, outside the plot clip but inside
// the host clip. The interaction scene already gives window coordinates for the legend,
// anchor and tooltip bounds and plot-local coordinates for the grid, ticks and segments:
// the plot origin is added exactly once and scroll is never subtracted again.

import gm "../../vendor/gekko/gpu"
import paths "../../vendor/gekko/paths"
import ci "interaction"

TT_RADIUS :: f64(8)

draw_chart :: proc(b: ^B, sc: ^ci.Scene) {
	c := b.c
	th := b.theme
	f := b.f
	plot := rect_of(sc.plot)
	plot_clip := clip_isect(plot, b.clip)
	cfg := ci.chart_config(c)

	// Gridlines (1 point), clamped into the plot.
	if cfg.show_gridlines {
		max_y := max(plot.y + plot.height - 1, plot.y)
		for g in sc.gridlines {
			y := clamp(plot.y + f64(g.y), plot.y, max_y)
			b_fill(b, plot.x, y, plot.width, 1, plot_clip, rgba_of(th.gridline))
		}
	}

	// Hovered slot wash, including the gap, over the grid and under the bars.
	if hi, has := ci.chart_hover(c); has {
		for col in sc.columns {
			if col.bucket_index == hi && col.slot_x + col.slot_width > 0 && col.slot_x < sc.plot.width {
				b_fill(b, plot.x + f64(col.slot_x), plot.y, f64(col.slot_width), plot.height, plot_clip, rgba_of(th.hover_column_bg))
				break
			}
		}
	}

	// Positive segments in source order; only the topmost ones are rounded (paths below).
	radius := f64(cfg.bar_corner_radius)
	if !(radius > 0) {
		radius = 0
	}
	clear(&f.tops)
	for col in sc.columns {
		if col.slot_x + col.slot_width <= 0 || col.slot_x >= sc.plot.width {
			continue
		}
		for seg in col.segments {
			if !(seg.rect.width > 0) || !(seg.rect.height > 0) {
				continue
			}
			rect := gm.Rect{plot.x + f64(seg.rect.x), plot.y + f64(seg.rect.y), f64(seg.rect.width), f64(seg.rect.height)}
			color := rgba_of(ci.chart_series_color(c, seg.series_index))
			if seg.is_topmost && radius > 0 {
				r := min(radius, f64(seg.rect.width) * 0.5, f64(seg.rect.height))
				b_push(b, &f.tops, Top_Rec{series = seg.series_index, rect = rect, radius = r, rgba = color})
			} else {
				b_quad(b, rect, plot_clip, color)
			}
		}
	}
	draw_tops(b, plot_clip)

	if sc.empty {
		label := ci.chart_empty_label(c)
		b_text(b, label, ci.TEXT_SIZE, rgba_of(th.axis_text), plot.x, plot.y + (plot.height - f64(ci.TEXT_SIZE)) * 0.5, plot.width, f64(ci.TEXT_SIZE), .Center, plot_clip)
	}

	// Y axis: right aligned at the supplied clamped tops, 6 points from the plot.
	yclip := clip_isect(rect_of(sc.y_axis), b.clip)
	y_room := max(sc.y_axis.width - 6, 0)
	for t in sc.ticks {
		shown := b_shown(b, ci.chart_text(c, t.text), ci.TEXT_SIZE, y_room)
		b_text(b, shown, ci.TEXT_SIZE, rgba_of(th.axis_text), f64(sc.y_axis.x), f64(sc.plot.y) + f64(t.y), f64(y_room), f64(ci.TEXT_SIZE), .Right, yclip)
	}

	// X axis: the placed labels of the visible slot centers, truncated to their width.
	xclip := clip_isect(rect_of(sc.x_axis), b.clip)
	for xl in sc.x_labels {
		shown := b_shown(b, ci.chart_bucket_label(c, xl.bucket), ci.TEXT_SIZE, xl.max_width)
		align := Align.Left
		switch xl.alignment {
		case .Left:
			align = .Left
		case .Center:
			align = .Center
		case .Right:
			align = .Right
		}
		b_text(b, shown, ci.TEXT_SIZE, rgba_of(th.axis_text), plot.x + f64(xl.left_x), f64(sc.x_axis.y) + 4, f64(xl.max_width), f64(ci.TEXT_SIZE), align, xclip)
	}

	// Legend in the actual wrapped click rectangles.
	if len(sc.legend) > 0 {
		strip := gm.Rect{f64(sc.bounds.x), f64(sc.x_axis.y + sc.x_axis.height), f64(sc.bounds.width), f64(sc.legend_height)}
		lclip := clip_isect(strip, b.clip)
		for it in sc.legend {
			op: f32 = it.visible ? 1 : 0.42
			sw_y := f64(it.rect.y) + (f64(ci.LINE_HEIGHT) - f64(ci.SWATCH)) * 0.5
			b_circle(b, f64(it.rect.x), sw_y, f64(ci.SWATCH), lclip, rgba_of(ci.chart_series_color(c, it.series), op))
		}
		for it in sc.legend {
			op: f32 = it.visible ? 1 : 0.42
			label := ci.chart_series_label(c, it.series)
			text: string
			if it.truncated {
				text = b_with_ellipsis(b, label, it.label_len)
			} else {
				text = label[:clamp(it.label_len, 0, len(label))]
			}
			col := it.visible ? th.legend_text : th.legend_muted_text
			b_text(b, text, ci.TEXT_SIZE, rgba_of(col, op), f64(it.rect.x) + f64(ci.SWATCH) + f64(ci.LEGEND_SWATCH_GAP), f64(it.rect.y), 0, f64(ci.LINE_HEIGHT), .Left, lclip)
		}
	}

	draw_tooltip(b, sc)
}

// Rounded tops grouped by series: one path per series, clipped to the plot. A pool
// exhaustion falls back to plain rectangles and is counted.
@(private = "file")
draw_tops :: proc(b: ^B, plot_clip: gm.Rect) {
	f := b.f
	if len(f.tops) == 0 || b.err != .Ok {
		return
	}
	cursor := -1
	for b.err == .Ok {
		next := max(int)
		for t in f.tops {
			if t.series > cursor && t.series < next {
				next = t.series
			}
		}
		if next == max(int) {
			break
		}
		cursor = next
		clear(&f.cmds)
		color: [4]f32
		for t in f.tops {
			if t.series == next {
				color = t.rgba
				r := t.radius
				rrect_append(b, t.rect.x, t.rect.y, t.rect.width, t.rect.height, r, r, 0, 0)
			}
		}
		if !b_fill_path(b, plot_clip, color) && b.err == .Ok {
			for t in f.tops {
				if t.series == next {
					b_quad(b, t.rect, plot_clip, t.rgba)
					b.p.stats.unrounded_tops += 1
				}
			}
		}
	}
}

@(private = "file")
draw_wrapped :: proc(b: ^B, text: string, x, y, wrap_w: f64, lines: int, rgba: [4]f32, clip: gm.Rect) {
	lh := f64(ci.LINE_HEIGHT)
	if lines <= 1 {
		b_text(b, text, ci.TEXT_SIZE, rgba, x, y, 0, lh, .Left, clip)
		return
	}
	m := painter_measurer(b.p)
	rest := text
	n_lines := 0
	for len(rest) > 0 && n_lines < lines {
		n := ci.text_break(m, rest, ci.TEXT_SIZE, f32(wrap_w))
		if n <= 0 || n > len(rest) {
			break
		}
		b_text(b, rest[:n], ci.TEXT_SIZE, rgba, x, y + f64(n_lines) * lh, 0, lh, .Left, clip)
		rest = rest[n:]
		n_lines += 1
	}
	if len(rest) > 0 || n_lines != lines {
		b_fail(b, .Wrap_Mismatch)
	}
}

@(private = "file")
draw_tooltip :: proc(b: ^B, sc: ^ci.Scene) {
	tt := &sc.tooltip
	if !tt.active || b.err != .Ok {
		return
	}
	c := b.c
	th := b.theme
	host := b.clip
	bx, by := f64(tt.bounds.x), f64(tt.bounds.y)
	bw, bh := f64(tt.bounds.width), f64(tt.bounds.height)
	if !(bw > 0) || !(bh > 0) {
		return
	}

	radius := min(TT_RADIUS, bw * 0.5, bh * 0.5)
	rrect_commands(b, bx, by, bw, bh, radius, radius, radius, radius)
	if !b_fill_path(b, host, rgba_of(th.tooltip_bg)) && b.err == .Ok {
		// Counted plain fill: the panel keeps its bounds, only the corners lose rounding.
		b_fill(b, bx, by, bw, bh, host, rgba_of(th.tooltip_bg))
		b.p.stats.fallback_fills += 1
	}
	if bw > 2 && bh > 2 {
		ir := max(radius - 0.5, 0)
		rrect_commands(b, bx + 0.5, by + 0.5, bw - 1, bh - 1, ir, ir, ir, ir)
		// The border has no faithful fallback: a full pool fails the frame.
		b_required(b, b_stroke_path(b, paths.stroke_style(1.0), host, rgba_of(th.tooltip_border)))
	}

	pad_x, pad_y := f64(ci.TT_PAD_X), f64(ci.TT_PAD_Y)
	lh, gap := f64(ci.LINE_HEIGHT), f64(ci.TT_ROW_GAP)
	x0 := bx + pad_x
	iw := bw - 2 * pad_x
	y0 := by + pad_y
	inner_h := bh - 2 * pad_y
	if !(iw > 0) || !(inner_h > 0) {
		return
	}
	panel_clip := clip_isect(gm.Rect{x0, y0, iw, inner_h}, host)
	travel := f64(tt.travel)

	n := len(tt.rows)
	lines_sum := 0
	for r in tt.rows {
		lines_sum += max(r.lines, 1)
	}
	rows_block: f64 = 0
	if n > 0 {
		rows_block = f64(lines_sum) * lh + f64(n - 1) * gap
	}
	header_h := f64(max(tt.header_lines, 1)) * lh + gap
	rows_y := y0 + header_h

	header_dy, rows_dy, footer_y: f64
	header_clip, rows_clip, footer_clip := panel_clip, panel_clip, panel_clip
	switch tt.layout.scroll_mode {
	case .None:
		footer_y = rows_y + rows_block
	case .RowsOnly:
		rows_dy = -travel
		rows_clip = clip_isect(gm.Rect{x0, rows_y, iw, f64(tt.scroll_avail)}, host)
		footer_y = rows_y + f64(tt.scroll_avail)
	case .WholePanel:
		header_dy = -travel
		rows_dy = -travel
		scroll_clip := clip_isect(gm.Rect{x0, y0, iw, f64(tt.scroll_avail)}, host)
		header_clip, rows_clip, footer_clip = scroll_clip, scroll_clip, scroll_clip
		footer_y = rows_y + rows_block - travel
	}

	// Swatches first (they never overlap text), then the divider, then the text.
	y := rows_y + rows_dy
	for r in tt.rows {
		lines := max(r.lines, 1)
		b_circle(b, x0, y + (lh - f64(ci.SWATCH)) * 0.5, f64(ci.SWATCH), rows_clip, rgba_of(ci.chart_series_color(c, r.series)))
		y += f64(lines) * lh + gap
	}
	b_fill(b, x0, footer_y, iw, f64(ci.TT_DIVIDER_H), footer_clip, rgba_of(th.tooltip_border))

	text_rgba := rgba_of(th.tooltip_text)
	muted_rgba := rgba_of(th.tooltip_muted_text)
	draw_wrapped(b, ci.chart_bucket_label(c, tt.bucket), x0, y0 + header_dy, f64(tt.inner_width), tt.header_lines, text_rgba, header_clip)

	y = rows_y + rows_dy
	for r in tt.rows {
		lines := max(r.lines, 1)
		label := ci.chart_series_label(c, r.series)
		shown: string
		if r.label_truncated {
			shown = b_with_ellipsis(b, label, r.label_len)
		} else {
			shown = label[:clamp(r.label_len, 0, len(label))]
		}
		b_text(b, shown, ci.TEXT_SIZE, muted_rgba, x0 + f64(ci.TT_SWATCH_TOTAL), y, 0, lh, .Left, rows_clip)
		value := ci.chart_text(c, r.value)
		if r.stacked {
			draw_wrapped(b, value, x0, y + lh, f64(tt.inner_width), lines - 1, text_rgba, rows_clip)
		} else {
			b_text(b, value, ci.TEXT_SIZE, text_rgba, x0, y, iw, lh, .Right, rows_clip)
		}
		y += f64(lines) * lh + gap
	}

	fy := footer_y + f64(ci.TT_DIVIDER_H)
	b_text(b, ci.chart_total_label(c), ci.TEXT_SIZE, text_rgba, x0, fy, 0, lh, .Left, footer_clip)
	total := ci.chart_text(c, tt.total_text)
	if tt.total_stacked {
		draw_wrapped(b, total, x0, fy + lh, f64(tt.inner_width), tt.total_lines - 1, text_rgba, footer_clip)
	} else {
		b_text(b, total, ci.TEXT_SIZE, text_rgba, x0, fy, iw, lh, .Right, footer_clip)
	}
}
