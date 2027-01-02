#+build darwin
package document_host_native

import "core:math"
import "core:unicode/utf8"
import "base:runtime"
import host ".."
import dv "../../document_view"
import lasso "../../lasso"
import mv "../../markup_view"
import rl "../../rich_layout"
import typo "../../typography"

@(private)
grid_columns :: proc(m: ^mv.View, table: int, widths, words: []f32, gap, indent, pane: f32,
	natural, shared, least: []i64) -> bool {
	t := m.tables[table]
	if t.columns == 0 {return false}
	if _, ok := mv.measure_columns(m, table, widths, gap, pane - indent, natural); !ok {return false}
	available := i64(math.floor(f64(pane) * mv.UNIT)) - mv.units(indent) - mv.units(gap) * i64(t.columns - 1)
	if _, ok := mv.measure_columns(m, table, words, gap, pane - indent, least); !ok {return false}
	// One unit covers rounding between caret pens and the native typesetter.
	for &width in least {
		if width < max(i64) {width += 1}
	}
	if !mv.share_columns(natural, available, shared, least) {return false}
	for row in m.rows[t.rows[0]:t.rows[1]] {
		cells := m.cells[row.cells[0]:row.cells[1]]
		if len(cells) == 0 || (cells[0].from > row.from && indent == 0 && row.skipped == 0) {return false}
		for cell, i in cells {
			if cell.from != cell.to && shared[row.skipped + i] == 0 {return false}
		}
	}
	return true
}

// lifetime: cursor belongs to measure_cells and advances through the row in cell order.
@(private)
longest_piece :: proc(positions: []rl.Position, text: string, from, to: uint, cursor: ^int) -> (f32, f32, f32, bool) {
	lo, start, end, longest: f32
	found := false
	for cursor^ < len(positions) {
		p := positions[cursor^]
		if p.offset > to {break}
		cursor^ += 1
		if p.secondary || p.offset < from {continue}
		if p.offset == from {
			lo, start, end = p.x, p.x, p.x
			found = true
		} else if found {
			before, _ := utf8.decode_last_rune_in_string(text[:p.offset])
			if !typo.breaking_space(before) {end = p.x}
			if typo.line_may_start(text, p.offset) {
				longest = max(longest, end - start)
				start, end = p.x, p.x
			}
		}
		if p.offset == to {return lo, p.x, max(longest, end - start), found}
	}
	return 0, 0, 0, false
}

@(private)
grid_boxes :: proc(m: ^mv.View, row: mv.Row, natural, shared: []i64, gap, indent: f32,
	allocator: runtime.Allocator) -> (boxes: [dynamic]rl.Column_Box, ok: bool) {
	out: [dynamic]rl.Column_Box
	out.allocator = allocator
	cells := m.cells[row.cells[0]:row.cells[1]]
	sep := mv.units(gap)
	x := mv.units(indent)
	for width in shared[:row.skipped] {x += width + sep}
	from := row.from
	previous_x: i64
	for cell, i in cells {
		if cell.from > from {
			w := x - previous_x
			if w <= 0 {return out, false}
			box := rl.Column_Box{bytes = {from - row.from, cell.from - row.from},
				x = f32(previous_x) / mv.UNIT, width = f32(w) / mv.UNIT}
			if _, err := append(&out, box); err != nil {return out, false}
		}
		column := row.skipped + i
		width := shared[column]
		if cell.to > cell.from {
			align := rl.Column_Box{}.align
			if column < row.aligns[1] - row.aligns[0] {
				switch m.aligns[row.aligns[0] + column] {
				case .Left: align = .Left
				case .Center: align = .Center
				case .Right: align = .Right
				}
			}
			box := rl.Column_Box{bytes = {cell.from - row.from, cell.to - row.from},
				x = f32(x) / mv.UNIT, width = f32(width) / mv.UNIT, align = align,
				wrap = width < natural[column]}
			if _, err := append(&out, box); err != nil {return out, false}
		}
		previous_x, x = x + width, x + width + sep
		from = cell.to
	}
	return out, true
}

@(private)
grid_cells_for_line :: proc(m: ^mv.View, line: uint) -> []mv.Cell {
	lo, hi := 0, len(m.rows)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if m.rows[mid].line < line {lo = mid + 1} else {hi = mid}
	}
	if lo == len(m.rows) || m.rows[lo].line != line {return nil}
	r := m.rows[lo].cells
	return m.cells[r[0]:r[1]]
}

// lifetime: the prepare call owns scratch until the host copies the row and stops.
@(private)
make_grid_row :: proc(view: rl.View, source_cells: []mv.Cell, base: uint, y: f64) -> (host.Row, bool) {
	scratch := context.temp_allocator
	cells, ce := make([]host.Row_Cell, len(view.rows), scratch)
	if ce != nil {return {}, false}
	stops: [dynamic]host.Stop
	stops.allocator = scratch
	source_cell := 0
	for r, i in view.rows {
		start, end := base + r.visual.bytes.from, base + r.visual.bytes.to
		for source_cell < len(source_cells) && source_cells[source_cell].to <= start {source_cell += 1}
		gap := source_cell == len(source_cells) || start < source_cells[source_cell].from || end > source_cells[source_cell].to
		first := len(stops)
		for p, pi in r.positions {
			if _, e := append(&stops, host.Stop{byte = base + p.offset, x = f64(p.x),
				secondary = p.secondary, ordinal = u32(pi)}); e != nil {return {}, false}
		}
		has_start, has_end := false, false
		for stop in stops[first:] {
			has_start ||= stop.byte == start
			has_end ||= stop.byte == end
		}
		if !has_start {
			if _, e := append(&stops, host.Stop{byte = start, x = f64(r.origin_x)}); e != nil {return {}, false}
		}
		if !has_end {
			edge := f64(r.origin_x)
			if _, x, ok := rl.row_extent(view, i); ok {edge = f64(x)}
			if _, e := append(&stops, host.Stop{byte = end, x = edge, ordinal = u32(len(stops) - first)}); e != nil {
				return {}, false
			}
		}
		top := f64(rl.row_top(view, i))
		bottom := min(top + f64(r.height), f64(view.heights[0]))
		if i + 1 < len(view.rows) && view.rows[i + 1].column == r.column {
			bottom = f64(rl.row_top(view, i + 1))
		}
		cells[i] = {f64(r.column[0]), f64(r.column[1]), top, bottom - top,
			start, end, {first, len(stops)}, gap}
	}
	return {y = y, h = f64(view.heights[0]), start = base, end = base + uint(len(view.text)),
		stops = stops[:], cells = cells}, true
}

// Both publication paths emit a single navigation band for the logical row.
@(private)
grid_geometry :: proc(view: rl.View, line, base: uint, y: f64, width, height: i32) -> (dv.Layout_Row, bool) {
	bottom := y + f64(view.heights[0])
	box := lasso.Box{0, i32(math.floor(max(y, 0))), width, i32(math.ceil(min(bottom, f64(height))))}
	runs: [dynamic]dv.Run
	runs.allocator = context.temp_allocator
	for row, i in view.rows {
		column_box := box
		column_box.x0 = max(box.x0, i32(math.floor(f64(row.column[0]))))
		column_box.x1 = min(box.x1, i32(math.ceil(f64(row.column[1]))))
		for run, j in row.visual.runs {
			rect := rl.row_run_rect(view, i, j)
			if run.bytes.from < run.bytes.to {
				if !append_split_run(&runs, row, base, i32(math.floor(y + f64(rect.y))), rect.h,
					column_box, base + run.bytes.from, base + run.bytes.to) {return {}, false}
			}
		}
	}
	return {line = line, from = base, to = base + uint(len(view.text)), box = box, runs = runs[:]}, true
}
