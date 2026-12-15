package chart_interaction

import charts "../../charts"

@(private)
status_of :: proc(s: charts.Status) -> Status {
	switch s {
	case .Ok:
		return .Ok
	case .Overflow:
		return .Overflow
	case .Allocation_Failed:
		return .Allocation_Failed
	}
	return .Overflow
}

@(private)
scene_invalidate :: proc(c: ^Chart) {
	c.scene = Scene {
		valid    = false,
		revision = c.scene.revision,
	}
	c.hit = {}
}

// chart_prepare recomputes the scene when anything changed. On failure no partial scene
// or hit region is published (the scene is invalid) and a later call retries from the
// unchanged committed state.
chart_prepare :: proc(c: ^Chart) -> Status {
	if c == nil || !c.ready {
		return .Bad_Argument
	}
	if !c.dirty && c.scene.valid {
		return .Ok
	}
	if st := layout_compute(c); st != .Ok {
		scene_invalidate(c)
		c.dirty = true
		return st
	}
	c.dirty = false
	return .Ok
}

// chart_current_scene returns the last published scene without preparing. It is invalid
// (Scene.valid == false, no slices) after a failed prepare until a later successful one.
chart_current_scene :: proc(c: ^Chart) -> ^Scene {
	return &c.scene
}

// chart_scene prepares and returns the scene (a view that expires on the next mutation).
chart_scene :: proc(c: ^Chart) -> (scene: ^Scene, st: Status) {
	st = chart_prepare(c)
	if st != .Ok {
		return &c.scene, st
	}
	return &c.scene, .Ok
}

@(private)
layout_compute :: proc(c: ^Chart) -> Status {
	cfg := &c.cfg
	v := compute_viewport(c)
	n := c.data.bucket_count
	nser := c.data.series_count
	if v.content > MAX_EXTENT {
		return .Too_Large
	}

	x0, y0 := c.bounds.x, c.bounds.y
	y_axis_w := sanitize_f32(cfg.y_axis_width)
	x_axis_h := sanitize_f32(cfg.x_axis_height)
	plot_h := max(sanitize_f32(cfg.height) - x_axis_h, MIN_PLOT_H)
	plot_w := f32(v.plot_w)
	count := v.last - v.first
	working := n > 0 && v.plot_w > 0

	clear(&c.arena)

	// Rows: only the visible buckets plus one private summary row carrying the global
	// maximum so the scale never depends on hidden history.
	if st := ensure_len(c, &c.rows_view, count + 1); st != .Ok {
		return st
	}
	first_enabled := nser
	for i in 0 ..< nser {
		if c.data.visible[i] {
			first_enabled = i
			break
		}
	}
	if st := ensure_len(c, &c.summary, first_enabled + 1); st != .Ok {
		return st
	}
	for i in 0 ..< len(c.summary) {
		c.summary[i] = 0
	}
	c.summary[first_enabled] = c.data.peak
	for i in 0 ..< count {
		b := v.first + i
		c.rows_view[i] = c.data.values[c.data.row_off[b]:c.data.row_off[b + 1]]
	}
	if c.data.peak > 0 {
		c.rows_view[count] = c.summary[:]
	} else {
		c.rows_view[count] = nil
	}

	rows: [][]f64
	rect := charts.Rect2{0, 0, plot_w, plot_h}
	if working {
		rows = c.rows_view[:count + 1]
		width := f64(count + 1) * v.slot
		if width > MAX_EXTENT {
			return .Too_Large
		}
		rect.width = f32(width)
	}
	params := charts.StackedBarLayoutParams {
		target_y_ticks = cfg.target_y_ticks,
		bar_gap_ratio  = cfg.bar_gap_ratio,
		max_bar_width  = cfg.max_bar_width,
		min_bar_width  = cfg.min_bar_width,
	}
	layout, lst := charts.compute_stacked_bar_layout(rows, c.data.visible[:], rect, params, &c.storage)
	if lst != .Ok {
		return status_of(lst)
	}
	c.stats.prepares += 1
	c.stats.rows_visited += u64(count)

	// Drop the summary column and move the real slots to plot-local positions.
	cols: []charts.BarColumn
	if len(layout.columns) > 0 {
		cols = layout.columns[:count]
		for i in 0 ..< count {
			col := &cols[i]
			gi := v.first + i
			inner := col.bar_x - col.slot_x
			slot_x := f32(f64(gi) * v.slot - v.offset)
			col.bucket_index = gi
			col.slot_x = slot_x
			col.slot_width = f32(v.slot)
			col.bar_x = slot_x + inner
			for &seg in col.segments {
				seg.rect.x = col.bar_x
			}
		}
	}
	c.stats.columns += u64(len(cols))
	c.hit = charts.StackedBarLayout {
		scale     = layout.scale,
		plot_rect = charts.Rect2{0, 0, plot_w, plot_h},
		gridlines = layout.gridlines,
		columns   = cols,
	}

	// Y axis labels aligned with the gridlines.
	if st := ensure_len(c, &c.ticks_out, len(layout.gridlines)); st != .Ok {
		return st
	}
	max_top := max(plot_h - TEXT_SIZE, 0)
	for g, i in layout.gridlines {
		span, fst := format_to_arena(c, g.value)
		if fst != .Ok {
			return fst
		}
		top := g.y - TEXT_SIZE * 0.5
		top = min(max(top, 0), max_top)
		c.ticks_out[i] = Tick_Label {
			text = span,
			y    = top,
			grid = g.y,
		}
	}

	// X axis labels: measure only slot centers inside the plot.
	if st := ensure_len(c, &c.centers, count); st != .Ok {
		return st
	}
	if st := ensure_len(c, &c.widths, count); st != .Ok {
		return st
	}
	if st := ensure_len(c, &c.label_bucket, count); st != .Ok {
		return st
	}
	k := 0
	for col in cols {
		center := col.slot_x + col.slot_width * 0.5
		if center < 0 || center > plot_w {
			continue
		}
		c.centers[k] = center
		c.widths[k] = measure(c, chart_bucket_label(c, col.bucket_index))
		c.label_bucket[k] = col.bucket_index
		k += 1
	}
	placements, pst := charts.compute_x_axis_labels(c.centers[:k], c.widths[:k], 0, plot_w, cfg.x_label_min_gap, &c.storage)
	if pst != .Ok {
		return status_of(pst)
	}
	if st := ensure_len(c, &c.x_labels, len(placements)); st != .Ok {
		return st
	}
	for p, i in placements {
		c.x_labels[i] = X_Label {
			bucket    = c.label_bucket[p.bucket_index],
			left_x    = p.left_x,
			max_width = p.max_width,
			alignment = p.alignment,
		}
	}

	// Legend: wrapped flow below the axis row, clickable by actual wrapped bounds.
	legend_h: f32 = 0
	shown := 0
	if cfg.show_legend && nser > 0 {
		if st := ensure_len(c, &c.legend_items, nser); st != .Ok {
			return st
		}
		shown = nser
		chart_w := c.bounds.width
		top0 := y0 + plot_h + x_axis_h + LEGEND_PAD_TOP
		swatch_total := SWATCH + LEGEND_SWATCH_GAP
		row := 0
		lx: f32 = 0
		ell_w := measure(c, "…")
		for i in 0 ..< nser {
			label := chart_series_label(c, i)
			ew := swatch_total + measure(c, label)
			label_len := len(label)
			truncated := false
			max_entry := max(chart_w, swatch_total)
			if ew > max_entry {
				avail := max(max_entry - swatch_total - ell_w, 0)
				label_len = c.measurer.fit(c.measurer.user, label, TEXT_SIZE, avail)
				if label_len < 0 || label_len > len(label) {
					label_len = 0
				}
				truncated = true
				ew = max_entry
			}
			if lx > 0 && lx + ew > chart_w {
				lx = 0
				row += 1
			}
			c.legend_items[i] = Legend_Item {
				series    = i,
				rect      = charts.Rect2{x0 + lx, top0 + f32(row) * (LINE_HEIGHT + LEGEND_GAP_Y), ew, LINE_HEIGHT},
				label_len = label_len,
				truncated = truncated,
				visible   = c.data.visible[i],
			}
			lx += ew + LEGEND_GAP_X
		}
		legend_h = LEGEND_PAD_TOP + f32(row + 1) * LINE_HEIGHT + f32(row) * LEGEND_GAP_Y
	}

	plot := charts.Rect2{x0 + y_axis_w, y0, plot_w, plot_h}
	tt: Tooltip
	if st := build_tooltip(c, plot, cols, v.first, &tt); st != .Ok {
		return st
	}

	revision := c.scene.revision + 1
	c.scene = Scene {
		valid         = true,
		revision      = revision,
		bounds        = charts.Rect2{x0, y0, c.bounds.width, plot_h + x_axis_h + legend_h},
		plot          = plot,
		y_axis        = charts.Rect2{x0, y0, y_axis_w, plot_h},
		x_axis        = charts.Rect2{plot.x, y0 + plot_h, plot_w, x_axis_h},
		legend_height = legend_h,
		offset        = v.offset,
		max_scroll    = v.max_scroll,
		content_width = v.content,
		slot_width    = v.slot,
		first_bucket  = v.first,
		last_bucket   = v.last,
		scale_max     = layout.scale.max,
		empty         = n == 0,
		gridlines     = layout.gridlines,
		ticks         = c.ticks_out[:],
		columns       = cols,
		x_labels      = c.x_labels[:],
		legend        = c.legend_items[:shown],
		tooltip       = tt,
	}
	c.offset = v.offset
	c.tt_travel = tt.travel
	return .Ok
}

// chart_hit_test resolves a window point to a bucket through the prepared scene.
chart_hit_test :: proc(c: ^Chart, pos: [2]f64) -> (bucket: int, ok: bool) {
	if chart_prepare(c) != .Ok {
		return 0, false
	}
	p, pok := to_point(pos)
	if !pok {
		return 0, false
	}
	return hit_bucket(c, p)
}

@(private)
hit_bucket :: proc(c: ^Chart, p: charts.Point2) -> (bucket: int, ok: bool) {
	c.stats.hit_tests += 1
	local := charts.Point2{p.x - c.scene.plot.x, p.y - c.scene.plot.y}
	return charts.hit_test_bar_column(&c.hit, local)
}

@(private)
to_point :: proc(p: [2]f64) -> (charts.Point2, bool) {
	if !finite64(p.x) || !finite64(p.y) || abs(p.x) > f64(max(f32)) || abs(p.y) > f64(max(f32)) {
		return {}, false
	}
	return charts.Point2{f32(p.x), f32(p.y)}, true
}
