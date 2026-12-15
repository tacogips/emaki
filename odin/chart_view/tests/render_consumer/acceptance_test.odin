#+build darwin
package render_consumer

// Acceptance-matrix pixel probes (R3-H1): tooltip scroll modes, wheel priority, bridge and
// dismissal, tooltip crossing the plot and axes, narrow stacked totals, stack edge cases
// (fractional ends, off-screen peak, hidden first series, ragged extras, all-hidden versus
// empty, separate clip sentinels), long Japanese units, the compact 1500 -> 1.5K default,
// sprite cache separation on scale and theme, and partial clamped donut arcs at 2x.
//
// Every probe is independent of the painter's own geometry code: it either compares two real
// renders (travel 0 versus maximum, with and without a label, one scale against another) or
// samples exact analytic points. Each probe also asserts that the situation it targets was
// really produced (non-vacuous), for instance that the tooltip overflowed.

import "core:fmt"
import "core:testing"
import charts "../../../charts"
import cv "../.."
import ci "../../interaction"

SERIES_NAMES := [8]string{"入力", "出力", "キャッシュ", "推論", "合計時間", "ツール", "画像", "音声"}

// ---------------------------------------------------------------------------
// Helpers

series_color :: proc(i: int) -> ci.Hsla {
	return ci.Hsla{f32(i) * 0.13 + 0.05, 0.7, 0.55, 1}
}

// Replaces the data with `n_series` series and the given rows. Short and long rows are
// passed through untouched (ragged rows).
load_rows :: proc(c: ^ci.Chart, n_series: int, rows: [][]f64, label := "日") -> bool {
	series := make([]ci.Series_In, n_series, context.temp_allocator)
	for i in 0 ..< n_series {
		series[i] = {label = SERIES_NAMES[i % len(SERIES_NAMES)], color = series_color(i)}
	}
	buckets := make([]ci.Bucket_In, len(rows), context.temp_allocator)
	for r, i in rows {
		buckets[i] = {label = label, values = r}
	}
	return ci.chart_set_data(c, series, buckets) == .Ok
}

grid_rows :: proc(n, k: int, base: f64 = 100) -> [][]f64 {
	rows := make([][]f64, n, context.temp_allocator)
	for i in 0 ..< n {
		rows[i] = make([]f64, k, context.temp_allocator)
		for j in 0 ..< k {
			rows[i][j] = base + f64((i * 7 + j * 13) % 40)
		}
	}
	return rows
}

rbox :: proc(r: charts.Rect2) -> Box {
	return Box{f64(r.x), f64(r.y), f64(r.x + r.width), f64(r.y + r.height)}
}

// diff_outside with an explicit pad in device pixels (the shared helper pads by two).
diff_outside_px :: proc(a, b: Image, scale: f64, tol: int, excluded_in: []Box, pad_px: f64) -> int {
	pad := pad_px / scale
	n := 0
	for y in 0 ..< min(a.h, b.h) {
		for x in 0 ..< min(a.w, b.w) {
			lx, ly := (f64(x) + 0.5) / scale, (f64(y) + 0.5) / scale
			skip := false
			for e in excluded_in {
				if lx >= e.x0 - pad && lx < e.x1 + pad && ly >= e.y0 - pad && ly < e.y1 + pad {
					skip = true
					break
				}
			}
			if skip {
				continue
			}
			i := 4 * (y * a.w + x)
			if color_differs({int(a.px[i]), int(a.px[i + 1]), int(a.px[i + 2])}, {int(b.px[i]), int(b.px[i + 1]), int(b.px[i + 2])}, tol) {
				n += 1
			}
		}
	}
	return n
}

// Pixels of a logical box within `tol` of `want`.
count_close :: proc(img: Image, x0, y0, x1, y1, scale: f64, want: [3]int, tol: int) -> int {
	n := 0
	for y := max(int(y0 * scale), 0); y < int(y1 * scale) && y < img.h; y += 1 {
		for x := max(int(x0 * scale), 0); x < int(x1 * scale) && x < img.w; x += 1 {
			i := 4 * (y * img.w + x)
			if !color_differs({int(img.px[i]), int(img.px[i + 1]), int(img.px[i + 2])}, want, tol) {
				n += 1
			}
		}
	}
	return n
}

luma :: proc(c: [3]int) -> int {
	return (c[0] * 299 + c[1] * 587 + c[2] * 114) / 1000
}

// The most extreme luminance in a logical box: `brightest` selects maximum or minimum.
extreme_luma :: proc(img: Image, x0, y0, x1, y1, scale: f64, brightest: bool) -> int {
	best := brightest ? -1 : 256
	for y := max(int(y0 * scale), 0); y < int(y1 * scale) && y < img.h; y += 1 {
		for x := max(int(x0 * scale), 0); x < int(x1 * scale) && x < img.w; x += 1 {
			i := 4 * (y * img.w + x)
			l := luma({int(img.px[i]), int(img.px[i + 1]), int(img.px[i + 2])})
			if brightest ? l > best : l < best {
				best = l
			}
		}
	}
	return best
}

// ---------------------------------------------------------------------------
// Tooltip scroll modes, panel wheel priority, bridge and dismissal

Tip :: struct {
	bx, by, bw, bh:  f64,
	x0, iw, y0:      f64,
	rows_y, foot_y:  f64,
	bottom:          f64, // inner bottom (panel bottom minus the vertical padding)
	max_travel:      f32,
	header_h:        f64,
}

// Compare each pixel to the translucent panel over the same unhovered chart.
// A single background sample mistakes bars underneath the panel for text.
panel_ink :: proc(img, base: Image, x0, y0, x1, y1, scale: f64, bg: ci.Hsla) -> int {
	n := 0
	for y := max(int(y0*scale), 0); y < min(int(y1*scale), img.h); y += 1 {
		for x := max(int(x0*scale), 0); x < min(int(x1*scale), img.w); x += 1 {
			lx, ly := (f64(x)+0.5)/scale, (f64(y)+0.5)/scale
			want := blend8(pixel(base, lx, ly, scale), bg)
			if color_differs(pixel(img, lx, ly, scale), want, 6) {n += 1}
		}
	}
	return n
}

// Hovers a column of a 6 series chart, then replaces the measured tooltip with a fixture of
// the requested scroll mode whose avail is smaller than the content so it overflows.
tooltip_scroll_setup :: proc(t: ^testing.T, f: ^Fixture, mode: charts.TooltipScrollMode, avail: f32, rows: int, base: ^Image = nil, scale: f64 = 1, dark := true) -> (tip: Tip, ok: bool) {
	cfg := ci.chart_config(&f.chart)
	cfg.min_slot_width = {value = 24, present = true}
	if !testing.expect_value(t, ci.chart_set_config(&f.chart, cfg), ci.Status.Ok) {
		return
	}
	if !testing.expect(t, load_rows(&f.chart, 6, grid_rows(rows, 6)), "load data") {
		return
	}
	ci.chart_scroll_to_start(&f.chart)
	if base != nil {
		before, rendered := render(t, f, scale, dark)
		if !rendered {return}
		base^ = before
	}
	sc, st := ci.chart_scene(&f.chart)
	if !testing.expect_value(t, st, ci.Status.Ok) || !testing.expect(t, len(sc.columns) >= 4) {
		return
	}
	col := sc.columns[2]
	x := f64(sc.plot.x + col.slot_x + col.slot_width / 2)
	y := f64(sc.plot.y + sc.plot.height * 0.9)
	_ = ci.chart_dispatch(&f.chart, ci.Move{pos = {x, y}})
	sc2, _ := ci.chart_scene(&f.chart)
	if !testing.expect(t, sc2.tooltip.active, "hover opens the tooltip") {
		return
	}
	tt := sc2.tooltip
	lh, gap := f64(ci.LINE_HEIGHT), f64(ci.TT_ROW_GAP)
	lines_sum := 0
	for r in tt.rows {
		lines_sum += max(r.lines, 1)
	}
	rows_block := f64(lines_sum) * lh + f64(len(tt.rows) - 1) * gap
	header_h := f64(max(tt.header_lines, 1)) * lh + gap
	footer_h := f64(ci.TT_DIVIDER_H) + f64(max(tt.total_lines, 1)) * lh
	pad_y := f64(ci.TT_PAD_Y)
	bh: f64
	extent: f64
	switch mode {
	case .RowsOnly:
		bh = 2 * pad_y + header_h + f64(avail) + footer_h + 6
		extent = rows_block
	case .WholePanel:
		bh = 2 * pad_y + f64(avail) + 12
		extent = header_h + rows_block + footer_h
	case .None:
		bh = f64(tt.bounds.height)
	}
	panel := charts.Rect2{tt.bounds.x, tt.bounds.y, tt.bounds.width, f32(bh)}
	ci.chart_set_fixture(&f.chart, ci.Fixture{enabled = true, anchor = tt.anchor, panel = panel, scroll_mode = mode, extent = f32(extent), avail = avail})
	if !testing.expectf(t, extent > f64(avail) + 20, "the content (%v) must overflow the window (%v)", extent, avail) {
		return
	}
	tip = Tip {
		bx         = f64(panel.x),
		by         = f64(panel.y),
		bw         = f64(panel.width),
		bh         = bh,
		x0         = f64(panel.x) + f64(ci.TT_PAD_X),
		iw         = f64(panel.width) - 2 * f64(ci.TT_PAD_X),
		y0         = f64(panel.y) + pad_y,
		header_h   = header_h,
		max_travel = f32(extent - f64(avail)),
	}
	tip.rows_y = tip.y0 + header_h
	tip.foot_y = tip.rows_y + f64(avail)
	tip.bottom = tip.by + bh - pad_y
	sc3, _ := ci.chart_scene(&f.chart)
	if !testing.expect(t, sc3.tooltip.active && sc3.tooltip.layout.scroll_mode == mode) {
		return
	}
	testing.expect_value(t, sc3.tooltip.max_travel, tip.max_travel)
	return tip, true
}

// Scrolls the panel to its maximum travel with a vertical wheel over it.
scroll_panel_to_max :: proc(t: ^testing.T, f: ^Fixture, tip: Tip) {
	pos := [2]f64{tip.bx + tip.bw / 2, tip.by + tip.bh / 2}
	_ = ci.chart_dispatch(&f.chart, ci.Wheel{pos = pos, dy = -1000})
	if ci.chart_tooltip_travel(&f.chart) == 0 {
		_ = ci.chart_dispatch(&f.chart, ci.Wheel{pos = pos, dy = 1000})
	}
	testing.expect_value(t, ci.chart_tooltip_travel(&f.chart), tip.max_travel)
}

@(test)
test_tooltip_rows_only_scroll :: proc(t: ^testing.T) {
	for dark in ([2]bool{true, false}) {
		for scale in ([2]f64{1, 2}) {
			f: Fixture
			if !fixture_init(t, &f, dark, 12) {
				return
			}
			defer fixture_destroy(&f)
			base: Image
			tip, ok := tooltip_scroll_setup(t, &f, .RowsOnly, 40, 12, &base, scale, dark)
			if !ok {
				return
			}
			a, oka := render(t, &f, scale, dark)
			if !oka {
				return
			}
			testing.expect_value(t, ci.chart_tooltip_travel(&f.chart), f32(0))
			scroll_panel_to_max(t, &f, tip)
			b, okb := render(t, &f, scale, dark)
			if !okb {
				return
			}
			px := 1.0 / scale
			lh := f64(ci.LINE_HEIGHT)
			bgp := ci.chart_theme(&f.chart).tooltip_bg
			// Pinned header and footer are identical at both travels.
			testing.expect_value(t, diff_box(a, b, tip.x0, tip.y0, tip.x0 + tip.iw, tip.rows_y - px, scale, 0), 0)
			testing.expect_value(t, diff_box(a, b, tip.x0, tip.foot_y + px, tip.x0 + tip.iw, tip.bottom, scale, 0), 0)
			// The scrolled window moves and carries ink at both ends.
			testing.expect(t, diff_box(a, b, tip.x0, tip.rows_y + px, tip.x0 + tip.iw, tip.foot_y - px, scale, 12) > 30, "rows move with the travel")
			testing.expect(t, panel_ink(a, base, tip.x0, tip.rows_y + px, tip.x0 + tip.iw, tip.foot_y - px, scale, bgp) > 20, "rows at travel 0")
			testing.expect(t, panel_ink(b, base, tip.x0, tip.rows_y + px, tip.x0 + tip.iw, tip.foot_y - px, scale, bgp) > 20, "rows at max travel")
			// The pinned header and footer carry ink (the identity above is not trivially empty).
			testing.expect(t, panel_ink(a, base, tip.x0, tip.y0, tip.x0 + tip.iw, tip.y0 + lh, scale, bgp) > 10, "header ink")
			testing.expect(t, panel_ink(a, base, tip.x0, tip.foot_y + px, tip.x0 + tip.iw, tip.bottom, scale, bgp) > 10, "footer ink")
			// No scrolled row ink bleeds into the gap between header text and the window.
			testing.expect_value(t, panel_ink(a, base, tip.x0, tip.y0 + lh + px, tip.x0 + tip.iw, tip.rows_y - px, scale, bgp), 0)
			testing.expect_value(t, panel_ink(b, base, tip.x0, tip.y0 + lh + px, tip.x0 + tip.iw, tip.rows_y - px, scale, bgp), 0)
			// The outer panel (background, border) and everything else stays fixed.
			win := Box{tip.x0, tip.rows_y, tip.x0 + tip.iw, tip.foot_y}
			testing.expect_value(t, diff_outside_px(a, b, scale, 0, []Box{win}, 1), 0)
		}
	}
}

@(test)
test_tooltip_whole_panel_scroll :: proc(t: ^testing.T) {
	for dark in ([2]bool{true, false}) {
		for scale in ([2]f64{1, 2}) {
			f: Fixture
			if !fixture_init(t, &f, dark, 12) {
				return
			}
			defer fixture_destroy(&f)
			base: Image
			tip, ok := tooltip_scroll_setup(t, &f, .WholePanel, 90, 12, &base, scale, dark)
			if !ok {
				return
			}
			a, oka := render(t, &f, scale, dark)
			if !oka {
				return
			}
			scroll_panel_to_max(t, &f, tip)
			b, okb := render(t, &f, scale, dark)
			if !okb {
				return
			}
			px := 1.0 / scale
			lh := f64(ci.LINE_HEIGHT)
			bgp := ci.chart_theme(&f.chart).tooltip_bg
			win_y1 := tip.y0 + 90
			// Header, rows and footer all move inside the window.
			testing.expect(t, diff_box(a, b, tip.x0, tip.y0, tip.x0 + tip.iw, win_y1 - px, scale, 12) > 60, "the whole panel content moves")
			testing.expect(t, diff_box(a, b, tip.x0, tip.y0, tip.x0 + tip.iw, tip.y0 + lh, scale, 12) > 5, "the header scrolls away")
			testing.expect(t, panel_ink(a, base, tip.x0, tip.y0, tip.x0 + tip.iw, tip.y0 + lh, scale, bgp) > 10, "header ink at travel 0")
			testing.expect(t, panel_ink(b, base, tip.x0, win_y1-lh, tip.x0+tip.iw, win_y1-px, scale, bgp) > 10, "footer at maximum travel")
			// Nothing paints in the padding strips or in the slack below the window.
			for img in ([2]Image{a, b}) {
				testing.expect_value(t, panel_ink(img, base, tip.x0, win_y1 + px, tip.x0 + tip.iw, tip.by + tip.bh - 4, scale, bgp), 0)
				testing.expect_value(t, panel_ink(img, base, tip.bx + 4, tip.by + 4, tip.x0 - px, tip.by + tip.bh - 4, scale, bgp), 0)
				testing.expect_value(t, panel_ink(img, base, tip.x0 + tip.iw + px, tip.by + 4, tip.bx + tip.bw - 4, tip.by + tip.bh - 4, scale, bgp), 0)
				testing.expect_value(t, panel_ink(img, base, tip.bx + 4, tip.by + 4, tip.bx + tip.bw - 4, tip.y0 - px, scale, bgp), 0)
			}
			// The panel chrome and everything else is fixed.
			win := Box{tip.x0, tip.y0, tip.x0 + tip.iw, win_y1}
			testing.expect_value(t, diff_outside_px(a, b, scale, 0, []Box{win}, 1), 0)
		}
	}
}

// A vertical wheel over an overflowing panel scrolls the panel, not the chart; the same wheel
// elsewhere (with shift) pans the chart. The bridge keeps the tooltip and leaving dismisses.
@(test)
test_panel_wheel_priority_bridge_and_dismissal :: proc(t: ^testing.T) {
	for scale in ([2]f64{1, 2}) {
		f: Fixture
		if !fixture_init(t, &f, true, 12) {
			return
		}
		defer fixture_destroy(&f)
		tip, ok := tooltip_scroll_setup(t, &f, .RowsOnly, 40, 40)
		if !ok {
			return
		}
		sc, _ := ci.chart_scene(&f.chart)
		if !testing.expect(t, sc.max_scroll > 0, "the chart scrolls horizontally") {
			return
		}
		off0 := ci.chart_offset(&f.chart)
		pos := [2]f64{tip.bx + tip.bw / 2, tip.by + tip.bh / 2}
		res := ci.chart_dispatch(&f.chart, ci.Wheel{pos = pos, dy = -30, shift = true})
		if ci.chart_tooltip_travel(&f.chart) == 0 {
			res = ci.chart_dispatch(&f.chart, ci.Wheel{pos = pos, dy = 30, shift = true})
		}
		testing.expect(t, res.consumed, "the panel consumes the wheel")
		testing.expect_value(t, ci.chart_offset(&f.chart), off0)
		testing.expect(t, ci.chart_tooltip_travel(&f.chart) != 0, "the panel scrolled")
		// Beyond the plot-plus-panel: the same wheel over the plot pans the chart.
		sc2, _ := ci.chart_scene(&f.chart)
		far := [2]f64{f64(sc2.plot.x + sc2.plot.width) - 4, f64(sc2.plot.y) + 4}
		if !testing.expect(t, !charts.contains(sc2.tooltip.bounds, charts.Point2{f32(far.x), f32(far.y)}), "probe point is outside the panel") {
			return
		}
		_ = ci.chart_dispatch(&f.chart, ci.Wheel{pos = far, dx = 30})
		if ci.chart_offset(&f.chart) == off0 {
			_ = ci.chart_dispatch(&f.chart, ci.Wheel{pos = far, dx = -30})
		}
		testing.expect(t, ci.chart_offset(&f.chart) != off0, "the plot wheel pans")

		// Bridge: a natural tooltip, then the corridor center keeps it, the far corner drops it.
		ci.chart_set_fixture(&f.chart, ci.Fixture{})
		_ = ci.chart_dispatch(&f.chart, ci.Leave{})
		_ = ci.chart_dispatch(&f.chart, ci.Cancel{})
		ci.chart_scroll_to_start(&f.chart)
		base, okb := render(t, &f, scale, true)
		if !okb {
			return
		}
		sc3, _ := ci.chart_scene(&f.chart)
		col := sc3.columns[1]
		hx := f64(sc3.plot.x + col.slot_x + col.slot_width / 2)
		hy := f64(sc3.plot.y + sc3.plot.height * 0.9)
		_ = ci.chart_dispatch(&f.chart, ci.Move{pos = {hx, hy}})
		hov, okh := render(t, &f, scale, true)
		sc4, _ := ci.chart_scene(&f.chart)
		if !okh || !testing.expect(t, sc4.tooltip.active) {
			return
		}
		hi, _ := ci.chart_hover(&f.chart)
		corridor := charts.tooltip_bridge_corridor(sc4.tooltip.anchor, sc4.tooltip.bounds)
		if !testing.expect(t, corridor.width > 1 && corridor.height > 1, "a bridge corridor exists") {
			return
		}
		cx := f64(corridor.x + corridor.width / 2)
		cy := f64(corridor.y + corridor.height / 2)
		_ = ci.chart_dispatch(&f.chart, ci.Move{pos = {cx, cy}})
		bridged, okr := render(t, &f, scale, true)
		if okr {
			hv, has := ci.chart_hover(&f.chart)
			testing.expect(t, has && hv == hi, "the bridge keeps the hovered bucket")
			testing.expect_value(t, diff_outside_px(hov, bridged, scale, 0, nil, 0), 0)
		}
		_ = ci.chart_dispatch(&f.chart, ci.Move{pos = {3, 3}})
		gone, okg := render(t, &f, scale, true)
		if okg {
			_, has := ci.chart_hover(&f.chart)
			testing.expect(t, !has, "moving outside dismisses the hover")
			testing.expect_value(t, diff_outside_px(base, gone, scale, 0, nil, 0), 0)
		}
	}
}

// The tooltip may cover the plot, the x axis and the legend: it paints over all of them,
// inside the host clip and last.
@(test)
test_tooltip_crosses_plot_and_axes :: proc(t: ^testing.T) {
	for scale in ([2]f64{1, 2}) {
		f: Fixture
		if !fixture_init(t, &f, true, 12) {
			return
		}
		defer fixture_destroy(&f)
		cfg := ci.chart_config(&f.chart)
		cfg.height = 140
		testing.expect_value(t, ci.chart_set_config(&f.chart, cfg), ci.Status.Ok)
		_ = ci.chart_set_bounds(&f.chart, {10, 20, W - 20, 140}, {W, H})
		base, ok := render(t, &f, scale, true)
		if !ok {
			return
		}
		sc, _ := ci.chart_scene(&f.chart)
		col := sc.columns[3]
		hx := f64(sc.plot.x + col.slot_x + col.slot_width / 2)
		hy := f64(sc.plot.y + sc.plot.height * 0.5)
		plot_bottom := f64(sc.plot.y + sc.plot.height)
		leg_bottom := f64(sc.x_axis.y + sc.x_axis.height + sc.legend_height)
		_ = ci.chart_dispatch(&f.chart, ci.Move{pos = {hx, hy}})
		sc2, _ := ci.chart_scene(&f.chart)
		if !testing.expect(t, sc2.tooltip.active) {
			return
		}
		anchor := sc2.tooltip.anchor
		// A panel from above the plot bottom to below the legend strip, inside the host.
		py := plot_bottom - 30
		ph := leg_bottom - py + 6
		panel := charts.Rect2{sc2.tooltip.bounds.x, f32(py), sc2.tooltip.bounds.width, f32(ph)}
		ci.chart_set_fixture(&f.chart, ci.Fixture{enabled = true, anchor = anchor, panel = panel, scroll_mode = .None})
		img, okh := render(t, &f, scale, true)
		if !okh {
			return
		}
		sc3, _ := ci.chart_scene(&f.chart)
		if !testing.expect(t, sc3.tooltip.active && f64(sc3.tooltip.bounds.y) + f64(sc3.tooltip.bounds.height) < H) {
			return
		}
		th := ci.chart_theme(&f.chart)
		bx, by, bw, bh := f64(panel.x), f64(panel.y), f64(panel.width), f64(panel.height)
		// Corners outside the plot (below its bottom, over the x axis and the legend) are the
		// panel background composited over the unhovered image.
		for corner in ([2][2]f64{{5, bh - 5}, {bw - 5, bh - 5}}) {
			cx, cy := bx + corner.x, by + corner.y
			testing.expect(t, cy > plot_bottom, "corner is below the plot")
			want := blend8(pixel(base, cx, cy, scale), th.tooltip_bg)
			got := pixel(img, cx, cy, scale)
			testing.expectf(t, !color_differs(got, want, 6), "tooltip over the axes %v want %v", got, want)
		}
		// Nothing outside the panel changed except the hover wash of the hovered slot.
		slot := Box{f64(sc.plot.x + col.slot_x), f64(sc.plot.y), f64(sc.plot.x + col.slot_x + col.slot_width), plot_bottom}
		testing.expect_value(t, diff_outside_px(base, img, scale, 2, []Box{slot, rbox(panel)}, 1), 0)
	}
}

long_unit_format :: proc(user: rawptr, value: f64, dst: []u8) -> int {
	s := "約1234567890万円"
	if len(s) <= len(dst) {
		copy(dst, s)
	}
	return len(s)
}

// A narrow host viewport forces a stacked total and wrapped values: the wrapped text stays
// inside the panel's padding box and nothing leaves the panel.
@(test)
test_narrow_stacked_total_wraps_inside_panel :: proc(t: ^testing.T) {
	for scale in ([2]f64{1, 2}) {
		f: Fixture
		if !fixture_init(t, &f, true, 12) {
			return
		}
		defer fixture_destroy(&f)
		ci.chart_set_formatter(&f.chart, ci.Formatter{format = long_unit_format})
		_ = ci.chart_set_bounds(&f.chart, {10, 40, W - 20, 200}, {130, H})
		base, ok := render(t, &f, scale, true)
		if !ok {
			return
		}
		sc, _ := ci.chart_scene(&f.chart)
		col := sc.columns[1]
		hx := f64(sc.plot.x + col.slot_x + col.slot_width / 2)
		hy := f64(sc.plot.y + sc.plot.height * 0.9)
		_ = ci.chart_dispatch(&f.chart, ci.Move{pos = {hx, hy}})
		img, okh := render(t, &f, scale, true)
		sc2, _ := ci.chart_scene(&f.chart)
		if !okh || !testing.expect(t, sc2.tooltip.active) {
			return
		}
		tt := sc2.tooltip
		stacked_rows := 0
		for r in tt.rows {
			if r.stacked {
				stacked_rows += 1
			}
		}
		if !testing.expect(t, tt.total_stacked && tt.total_lines >= 2 && stacked_rows > 0, "the narrow viewport stacks the total and the rows") {
			return
		}
		bx, by, bw, bh := f64(tt.bounds.x), f64(tt.bounds.y), f64(tt.bounds.width), f64(tt.bounds.height)
		x0, y0 := bx + f64(ci.TT_PAD_X), by + f64(ci.TT_PAD_Y)
		iw := bw - 2 * f64(ci.TT_PAD_X)
		px := 1.0 / scale
		bgp := ci.chart_theme(&f.chart).tooltip_bg
		testing.expect_value(t, panel_ink(img, base, bx + 4, by + 4, x0 - px, by + bh - 4, scale, bgp), 0)
		testing.expect_value(t, panel_ink(img, base, x0 + iw + px, by + 4, bx + bw - 4, by + bh - 4, scale, bgp), 0)
		testing.expect_value(t, panel_ink(img, base, bx + 4, by + 4, bx + bw - 4, y0 - px, scale, bgp), 0)
		testing.expect_value(t, panel_ink(img, base, bx + 4, by + bh - f64(ci.TT_PAD_Y) + px, bx + bw - 4, by + bh - 4, scale, bgp), 0)
		// The second total line is painted (the wrap produced real ink on its own line).
		line2_y := by + bh - f64(ci.TT_PAD_Y) - f64(ci.LINE_HEIGHT)
		testing.expect(t, panel_ink(img, base, x0, line2_y, x0 + iw, line2_y + f64(ci.LINE_HEIGHT) - px, scale, bgp) > 8, "wrapped total ink")
		slot := Box{f64(sc2.plot.x + col.slot_x), f64(sc2.plot.y), f64(sc2.plot.x + col.slot_x + col.slot_width), f64(sc2.plot.y + sc2.plot.height)}
		testing.expect_value(t, diff_outside_px(base, img, scale, 2, []Box{slot, rbox(tt.bounds)}, 1), 0)
	}
}

// ---------------------------------------------------------------------------
// Stack edge cases

// Plot gutter sentinels and flat edge color at fractional left and right ends.
@(test)
test_stack_fractional_ends :: proc(t: ^testing.T) {
	for scale in ([2]f64{1, 2}) {
		f: Fixture
		if !fixture_init(t, &f, true, 12) {
			return
		}
		defer fixture_destroy(&f)
		cfg := ci.chart_config(&f.chart)
		cfg.min_slot_width = {value = 23.3, present = true}
		_ = ci.chart_set_config(&f.chart, cfg)
		if !testing.expect(t, load_rows(&f.chart, 2, grid_rows(40, 2, 200))) {
			return
		}
		bg := rgb8(DARK_BG)
		for at_latest in ([2]bool{true, false}) {
			if at_latest {
				ci.chart_scroll_to_latest(&f.chart)
			} else {
				ci.chart_scroll_to_start(&f.chart)
			}
			img, ok := render(t, &f, scale, true)
			if !ok {
				return
			}
			sc, _ := ci.chart_scene(&f.chart)
			plot := sc.plot
			px := f64(plot.x)
			pw := f64(plot.width)
			py, ph := f64(plot.y), f64(plot.height)
			left_straddle, right_straddle := 0, 0
			for col in sc.columns {
				for seg in col.segments {
					sx, sw := f64(seg.rect.x), f64(seg.rect.width)
					if !(seg.rect.height > 6) {
						continue
					}
					cy := py + f64(seg.rect.y) + f64(seg.rect.height) / 2
					want := rgb8(ci.chart_series_color(&f.chart, seg.series_index))
					if sx < -1 && sx + sw > 3 {
						// Left end: the bar reaches the clip edge with its flat color.
						got := pixel(img, px + 0.6, cy, scale)
						testing.expectf(t, !color_differs(got, want, 3), "left clipped bar edge %v want %v", got, want)
						left_straddle += 1
					}
					if sx < pw - 3 && sx + sw > pw + 1 {
						got := pixel(img, px + pw - 0.6, cy, scale)
						testing.expectf(t, !color_differs(got, want, 3), "right clipped bar edge %v want %v", got, want)
						right_straddle += 1
					}
				}
			}
			if at_latest {
				testing.expect(t, left_straddle >= 1, "latest clips the left bar")
			} else {
				testing.expect(t, right_straddle >= 1, "start clips the right bar")
			}
			// Nothing spills into the gutter beside the plot or into the margin outside it.
			testing.expect_value(t, ink(img, px - 4, py, px - 0.5 / scale, py + ph, scale, bg), 0)
			bounds_right := f64(sc.bounds.x + sc.bounds.width)
			testing.expect_value(t, ink(img, px + pw + 0.5 / scale, py, bounds_right + 1, py + ph, scale, bg), 0)
			testing.expect_value(t, ink(img, bounds_right + 1, 0, W, H, scale, bg), 0)
		}
	}
}

// Panning the peak off screen keeps the Y scale, the tick text and the bar heights.
@(test)
test_stack_offscreen_peak_keeps_scale :: proc(t: ^testing.T) {
	for scale in ([2]f64{1, 2}) {
		f: Fixture
		if !fixture_init(t, &f, true, 12) {
			return
		}
		defer fixture_destroy(&f)
		cfg := ci.chart_config(&f.chart)
		cfg.min_slot_width = {value = 24, present = true}
		_ = ci.chart_set_config(&f.chart, cfg)
		rows := make([][]f64, 40, context.temp_allocator)
		for i in 0 ..< 40 {
			rows[i] = make([]f64, 1, context.temp_allocator)
			rows[i][0] = i == 0 ? 1000 : 100
		}
		if !testing.expect(t, load_rows(&f.chart, 1, rows)) {
			return
		}
		ci.chart_scroll_to_start(&f.chart)
		sc0, _ := ci.chart_scene(&f.chart)
		scale0 := sc0.scale_max
		ticks0 := make([]string, len(sc0.ticks), context.temp_allocator)
		for tk, i in sc0.ticks {
			ticks0[i] = fmt.aprintf("%s", ci.chart_text(&f.chart, tk.text), allocator = context.temp_allocator)
		}
		ci.chart_scroll_to_latest(&f.chart)
		img, ok := render(t, &f, scale, true)
		if !ok {
			return
		}
		sc1, _ := ci.chart_scene(&f.chart)
		if !testing.expect(t, sc1.first_bucket > 0, "the peak bucket is off screen") {
			return
		}
		testing.expect_value(t, sc1.scale_max, scale0)
		testing.expect_value(t, len(sc1.ticks), len(ticks0))
		for tk, i in sc1.ticks {
			if i < len(ticks0) {
				testing.expect_value(t, ci.chart_text(&f.chart, tk.text), ticks0[i])
			}
		}
		// The visible bars are 100 / peak of the plot height.
		last := sc1.columns[len(sc1.columns) - 1]
		seg := last.segments[0]
		want_h := 100.0 / scale0 * f64(sc1.plot.height)
		testing.expectf(t, abs(f64(seg.rect.height) - want_h) < 2.5, "bar height %v want %v", seg.rect.height, want_h)
		// Pixels: flat color just under the top, background just above it.
		cx := f64(sc1.plot.x + seg.rect.x + seg.rect.width / 2)
		top := f64(sc1.plot.y + seg.rect.y)
		color := rgb8(ci.chart_series_color(&f.chart, seg.series_index))
		testing.expect(t, !color_differs(pixel(img, cx, top + 4, scale), color, 3), "bar body")
		testing.expect(t, color_differs(pixel(img, cx, top - 3, scale), color, 6), "above the bar")
	}
}

// A hidden first series leaves the second at the base with a square bottom; ragged extra
// values use the theme value color; all-hidden is not empty.
@(test)
test_stack_hidden_ragged_and_all_hidden :: proc(t: ^testing.T) {
	for scale in ([2]f64{1, 2}) {
		f: Fixture
		if !fixture_init(t, &f, true, 12) {
			return
		}
		defer fixture_destroy(&f)
		radius := f64(ci.chart_config(&f.chart).bar_corner_radius)
		rows := grid_rows(8, 2, 200)
		if !testing.expect(t, load_rows(&f.chart, 2, rows)) {
			return
		}
		testing.expect(t, ci.chart_set_series_visible(&f.chart, 0, false))
		img, ok := render(t, &f, scale, true)
		if !ok {
			return
		}
		sc, _ := ci.chart_scene(&f.chart)
		px, py := f64(sc.plot.x), f64(sc.plot.y)
		hidden_color := rgb8(ci.chart_series_color(&f.chart, 0))
		checked := 0
		for col in sc.columns {
			if len(col.segments) != 1 {
				continue
			}
			seg := col.segments[0]
			testing.expect_value(t, seg.series_index, 1)
			want := rgb8(ci.chart_series_color(&f.chart, 1))
			sx, sy, sw, sh := f64(seg.rect.x), f64(seg.rect.y), f64(seg.rect.width), f64(seg.rect.height)
			// At the base: the bottom edge is the plot bottom and the bottom corners are square.
			testing.expectf(t, abs(sy + sh - f64(sc.plot.height)) < 1.01, "second series sits at the base: bottom %v plot %v", sy + sh, sc.plot.height)
			// Flat interior just inside the bottom corners.
			inset := 1.6
			testing.expect(t, !color_differs(pixel(img, px + sx + inset, py + sy + sh - inset, scale), want, 3), "bottom-left interior")
			testing.expect(t, !color_differs(pixel(img, px + sx + sw - inset, py + sy + sh - inset, scale), want, 3), "bottom-right interior")
			// Square versus rounded: at the same one-device-pixel inset the bottom corner is
			// closer to the series color than the rounded top corner (the radius cuts it).
			if radius >= 3 && seg.is_topmost && sh > 12 && sw > 8 {
				d := 0.5 / scale
				bot := pixel(img, px + sx + d, py + sy + sh - d, scale)
				top := pixel(img, px + sx + d, py + sy + d, scale)
				dist :: proc(a, b: [3]int) -> int {
					return abs(a[0] - b[0]) + abs(a[1] - b[1]) + abs(a[2] - b[2])
				}
				testing.expectf(t, dist(top, want) > dist(bot, want) + 20, "bottom corner %v must be squarer than top corner %v (series %v)", bot, top, want)
			}
			checked += 1
		}
		testing.expect(t, checked > 0, "a single-segment column exists")
		testing.expect_value(t, count_close(img, px, py, px + f64(sc.plot.width), py + f64(sc.plot.height), scale, hidden_color, 3), 0)

		// Ragged: a bucket with three values on two series paints the extra in value_text.
		rag := make([][]f64, 6, context.temp_allocator)
		for i in 0 ..< 6 {
			rag[i] = make([]f64, 3, context.temp_allocator)
			rag[i][0], rag[i][1], rag[i][2] = 100, 100, 100
		}
		if !testing.expect(t, load_rows(&f.chart, 2, rag)) {
			return
		}
		_ = ci.chart_set_series_visible(&f.chart, 0, true)
		_ = ci.chart_set_series_visible(&f.chart, 1, true)
		rimg, okr := render(t, &f, scale, true)
		if okr {
			rsc, _ := ci.chart_scene(&f.chart)
			vt := rgb8(ci.chart_theme(&f.chart).value_text)
			found := 0
			for col in rsc.columns {
				for seg in col.segments {
					if seg.series_index == 2 && seg.rect.width > 4 && seg.rect.height > 4 {
						got := pixel(rimg, f64(rsc.plot.x) + f64(seg.rect.x + seg.rect.width / 2), f64(rsc.plot.y) + f64(seg.rect.y + seg.rect.height / 2), scale)
						testing.expectf(t, !color_differs(got, vt, 3), "ragged extra %v want value_text %v", got, vt)
						found += 1
					}
				}
			}
			testing.expect(t, found > 0, "the ragged extra segment is in the scene")
		}

		// All series hidden with buckets present: not empty. The empty label never paints:
		// changing it leaves the image untouched, whereas an empty chart does change.
		if !testing.expect(t, load_rows(&f.chart, 2, grid_rows(8, 2))) {
			return
		}
		_ = ci.chart_set_series_visible(&f.chart, 0, false)
		_ = ci.chart_set_series_visible(&f.chart, 1, false)
		hid1, ok1 := render(t, &f, scale, true)
		hsc, _ := ci.chart_scene(&f.chart)
		testing.expect(t, !hsc.empty, "buckets exist so the chart is not empty")
		testing.expect_value(t, len(hsc.columns[0].segments), 0)
		cfg := ci.chart_config(&f.chart)
		cfg.empty_label = "データなし"
		_ = ci.chart_set_config(&f.chart, cfg)
		hid2, ok2 := render(t, &f, scale, true)
		if ok1 && ok2 {
			testing.expect_value(t, diff_outside_px(hid1, hid2, scale, 0, nil, 0), 0)
		}
		if !testing.expect(t, load_rows(&f.chart, 2, nil)) {
			return
		}
		e2, oke2 := render(t, &f, scale, true)
		cfg.empty_label = ""
		_ = ci.chart_set_config(&f.chart, cfg)
		e1, oke1 := render(t, &f, scale, true)
		esc, _ := ci.chart_scene(&f.chart)
		testing.expect(t, esc.empty)
		if oke1 && oke2 {
			testing.expect(t, diff_outside_px(e1, e2, scale, 0, nil, 0) > 20, "an empty chart paints its label")
		}
	}
}

// Long Japanese units on the Y axis stay inside the axis strip; the default compact format
// writes 1500 as 1.5K and the rendered ticks differ from the raw text.
@(test)
test_axis_clip_long_units_and_compact_default :: proc(t: ^testing.T) {
	// Direct formatter contract.
	buf: [32]u8
	df := ci.default_formatter()
	n := df.format(nil, 1500, buf[:])
	testing.expect_value(t, string(buf[:n]), "1.5K")

	for scale in ([2]f64{1, 2}) {
		f: Fixture
		if !fixture_init(t, &f, true, 12) {
			return
		}
		defer fixture_destroy(&f)
		rows := make([][]f64, 12, context.temp_allocator)
		for i in 0 ..< 12 {
			rows[i] = make([]f64, 1, context.temp_allocator)
			rows[i][0] = 1500
		}
		if !testing.expect(t, load_rows(&f.chart, 1, rows)) {
			return
		}
		sc0, _ := ci.chart_scene(&f.chart)
		k_ticks := 0
		for tk in sc0.ticks {
			if len(ci.chart_text(&f.chart, tk.text)) > 0 && ci.chart_text(&f.chart, tk.text)[len(ci.chart_text(&f.chart, tk.text)) - 1] == 'K' {
				k_ticks += 1
			}
		}
		testing.expect(t, k_ticks > 0, "default compact ticks use the K suffix")
		compact, ok := render(t, &f, scale, true)
		if !ok {
			return
		}
		bg := rgb8(DARK_BG)
		yax := rbox(sc0.y_axis)
		testing.expect(t, ink(compact, yax.x0, yax.y0, yax.x1, yax.y1, scale, bg) > 20, "compact tick ink")

		ci.chart_set_formatter(&f.chart, ci.Formatter{format = long_unit_format})
		long, okl := render(t, &f, scale, true)
		if !okl {
			return
		}
		sc1, _ := ci.chart_scene(&f.chart)
		testing.expect(t, diff_box(compact, long, yax.x0, yax.y0, yax.x1, yax.y1, scale, 12) > 40, "the long unit changes the tick sprites")
		px := f64(sc1.plot.x)
		// Own clip: nothing left of the axis strip, nothing in the 4 point strip next to the plot.
		testing.expect_value(t, ink(long, 0, f64(sc1.y_axis.y), f64(sc1.y_axis.x) - 0.5 / scale, f64(sc1.y_axis.y + sc1.y_axis.height), scale, bg), 0)
		testing.expect_value(t, ink(long, px - 4, f64(sc1.plot.y), px - 0.5 / scale, f64(sc1.plot.y + sc1.plot.height), scale, bg), 0)
		testing.expect(t, ink(long, yax.x0, yax.y0, yax.x1 - 6, yax.y1, scale, bg) > 40, "long unit ticks are drawn")
	}
}

// Long bucket and series labels stay within the x axis strip and the legend strip.
@(test)
test_axis_and_legend_own_clips :: proc(t: ^testing.T) {
	for scale in ([2]f64{1, 2}) {
		f: Fixture
		if !fixture_init(t, &f, true, 12) {
			return
		}
		defer fixture_destroy(&f)
		series := make([]ci.Series_In, 2, context.temp_allocator)
		series[0] = {label = "とても長い系列名のための凡例ラベルがここにあります", color = series_color(0)}
		series[1] = {label = "もうひとつの非常に長い凡例の名前もここにあります", color = series_color(1)}
		buckets := make([]ci.Bucket_In, 12, context.temp_allocator)
		for i in 0 ..< 12 {
			buckets[i] = {label = "とても長い日本語のバケットラベルです", values = grid_rows(1, 2)[0]}
		}
		if !testing.expect_value(t, ci.chart_set_data(&f.chart, series, buckets), ci.Status.Ok) {
			return
		}
		img, ok := render(t, &f, scale, true)
		if !ok {
			return
		}
		sc, _ := ci.chart_scene(&f.chart)
		bg := rgb8(DARK_BG)
		bx0 := f64(sc.bounds.x)
		bx1 := bx0 + f64(sc.bounds.width)
		xa := rbox(sc.x_axis)
		leg_y0 := xa.y1
		leg_y1 := leg_y0 + f64(sc.legend_height)
		testing.expect(t, ink(img, xa.x0, xa.y0, xa.x1, xa.y1, scale, bg) > 20, "x axis labels draw")
		testing.expect(t, len(sc.legend) > 0 && ink(img, bx0, leg_y0, bx1, leg_y1, scale, bg) > 20, "legend draws")
		// Horizontal own-clip: nothing beyond the chart's own columns, per strip.
		for strip in ([2][2]f64{{xa.y0, xa.y1}, {leg_y0, leg_y1}}) {
			testing.expect_value(t, ink(img, 0, strip[0], bx0 - 0.5 / scale, strip[1], scale, bg), 0)
			testing.expect_value(t, ink(img, bx1 + 0.5 / scale, strip[0], W, strip[1], scale, bg), 0)
		}
		// Vertical own-clip: nothing below the legend strip and no label ink between the
		// bottom of the plot and the top of the x axis.
		testing.expect_value(t, ink(img, 0, leg_y1 + 0.5 / scale, W, H, scale, bg), 0)
		testing.expect_value(t, ink(img, f64(sc.plot.x), f64(sc.plot.y + sc.plot.height) + 1, f64(sc.plot.x + sc.plot.width), xa.y0 - 0.5 / scale, scale, bg), 0)
	}
}

// ---------------------------------------------------------------------------
// Sprite cache separation on scale and theme

@(test)
test_sprite_cache_separates_scale_and_theme :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t, &f, true, 12) {
		return
	}
	defer fixture_destroy(&f)
	bg := rgb8(DARK_BG)
	sc, _ := ci.chart_scene(&f.chart)
	yax := rbox(sc.y_axis)
	d1, ok1 := render(t, &f, 1, true)
	if !ok1 {
		return
	}
	s1 := cv.painter_stats(&f.p)
	// The same input again: every sprite hits.
	_, ok1b := render(t, &f, 1, true)
	if !ok1b {
		return
	}
	s1b := cv.painter_stats(&f.p)
	testing.expect_value(t, s1b.sprite_misses, s1.sprite_misses)
	// The same text at 2x: new sprites, never the 1x ones scaled.
	d2, ok2 := render(t, &f, 2, true)
	if !ok2 {
		return
	}
	s2 := cv.painter_stats(&f.p)
	testing.expect(t, s2.sprite_misses > s1b.sprite_misses, "a new scale misses the sprite cache")
	testing.expect(t, ink(d1, yax.x0, yax.y0, yax.x1, yax.y1, 1, bg) > 10, "1x ticks")
	testing.expect(t, ink(d2, yax.x0, yax.y0, yax.x1, yax.y1, 2, bg) > 40, "2x ticks")
	// Dark: the axis text is brighter than the background.
	dark_max := extreme_luma(d2, yax.x0, yax.y0, yax.x1, yax.y1, 2, true)
	testing.expect(t, dark_max > luma(bg) + 60, "dark theme axis text is light")
	// The light theme at 2x: same text, new color, new sprites; the text is darker than its bg.
	ci.chart_set_theme(&f.chart, ci.theme_light())
	l2, okl := render(t, &f, 2, false)
	if !okl {
		return
	}
	s3 := cv.painter_stats(&f.p)
	testing.expect(t, s3.sprite_misses > s2.sprite_misses, "a new theme misses the sprite cache")
	lbg := rgb8(LIGHT_BG)
	light_min := extreme_luma(l2, yax.x0, yax.y0, yax.x1, yax.y1, 2, false)
	testing.expect(t, light_min < luma(lbg) - 60, "light theme axis text is dark")
	// Back to dark: the old entries are still valid (no stale light sprite is drawn).
	ci.chart_set_theme(&f.chart, ci.theme_dark())
	back, okb := render(t, &f, 2, true)
	if okb {
		testing.expect_value(t, diff_outside_px(d2, back, 2, 0, nil, 0), 0)
	}
}

// ---------------------------------------------------------------------------
// Donut: partial arcs under a clamped stroke width at 2x (and 1x)

@(test)
test_donut_partial_clamped_stroke :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t, &f, true, 0) {
		return
	}
	defer fixture_destroy(&f)
	arc, trk, bg := rgb8(DONUT_ARC), rgb8(GAUGE_TRACK), rgb8(DARK_BG)
	check :: proc(t: ^testing.T, img: Image, scale: f64, x, y: f64, want: [3]int, what: string) {
		got := pixel(img, x, y, scale)
		testing.expectf(t, !color_differs(got, want, 3), "%s at (%v, %v): %v want %v", what, x, y, got, want)
	}
	// Side 100 at (20, 20): center (70, 70). A stroke of 1000 clamps to 48: ring 2 to 50.
	for scale in ([2]f64{1, 2}) {
		for line_cap in ([3]ci.Line_Cap{.Butt, .Square, .Round}) {
			d := donut_with(0.25, 100, 1000, line_cap)
			d.value_color.a = 0 // isolate the 2 pt hole from the centered value glyph
			img, ok := render_donut(t, &f, d, scale)
			if !ok {
				continue
			}
			what := fmt.tprintf("%v at %vx", line_cap, scale)
			// Inside the swept quadrant at 45 degrees: the arc. Other quadrants: the track.
			check(t, img, scale, 87.7, 52.3, arc, fmt.tprintf("arc 45 deg, %s", what))
			check(t, img, scale, 52.3, 87.7, trk, fmt.tprintf("track bottom-left, %s", what))
			check(t, img, scale, 36, 65, trk, "left of cap")
			check(t, img, scale, 75, 104, trk, "below cap")
			extension := trk if line_cap == .Butt else arc
			check(t, img, scale, 52.3, 52.3, extension, fmt.tprintf("cap top-left, %s", what))
			check(t, img, scale, 87.7, 87.7, extension, fmt.tprintf("cap bottom-right, %s", what))
			// The clamped ring leaves a hole of radius 2 only.
			check(t, img, scale, 70.2, 70.2, bg, fmt.tprintf("tiny hole, %s", what))
			// Nothing outside the 100 point box (caps and clamped widths stay inside it).
			testing.expectf(t, ink(img, 0, 0, 19.5, H, scale, bg) == 0, "ink left of the box: %s", what)
			testing.expectf(t, ink(img, 120.5, 0, W, H, scale, bg) == 0, "ink right of the box: %s", what)
			testing.expectf(t, ink(img, 0, 0, W, 19.5, scale, bg) == 0, "ink above the box: %s", what)
			testing.expectf(t, ink(img, 0, 120.5, W, H, scale, bg) == 0, "ink below the box: %s", what)
			if line_cap == .Butt {
				// The flat cuts: noon (left is track, right is arc) and 3 o'clock.
				check(t, img, scale, 67.5, 45.5, trk, fmt.tprintf("left of noon, %s", what))
				check(t, img, scale, 73.5, 45.5, arc, fmt.tprintf("right of noon, %s", what))
				check(t, img, scale, 95.5, 66.5, arc, fmt.tprintf("above 3 o'clock, %s", what))
				check(t, img, scale, 95.5, 73.5, trk, fmt.tprintf("below 3 o'clock, %s", what))
			}
		}
	}
}
