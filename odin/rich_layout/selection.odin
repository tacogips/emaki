#+build darwin
package rich_layout

// Logical lines are byte-disjoint after including the LF in the preceding
// line's addressable range. Text and marker rectangles exclude LF, so a
// range ending at the next line start can stop before that line. A collapsed
// head at LF stays on the preceding line, and EOF belongs to the final line
// (including a trailing empty line and the empty document).
// lifetime: doc owns the rows and measures, part owns the selected geometry,
// and w owns the marker scratch for this call.
@(private)
build_selection_part :: proc(part: ^Selection_Part, w: ^Workspace, doc: ^Plan_Data,
	placement: Selection_Placement, options: Options) -> Error {
	part.placement = placement
	m := &doc.measures
	anchor, head := placement.selection.anchor, placement.selection.head
	collapsed := anchor == head
	first := max(0, selection_line_search(m.lines[:], min(anchor, head), true, &w.audit) - 1)
	end := first + 1
	if !collapsed {
		end = selection_line_search(m.lines[:], max(anchor, head), false, &w.audit)
	}
	when ODIN_TEST && #config(RICH_LAYOUT_SELECTION_SHORT_LINES_CONTROL, false) {
		if !collapsed {end -= 1}
	}
	rows := doc.rows[:]
	begin_row := selection_row_search(rows, uint(first), &w.audit)
	end_row := selection_row_search(rows, uint(end), &w.audit)
	owner: Owner
	if collapsed {
		marker_first, marker_end := begin_row, end_row
		when ODIN_TEST && #config(RICH_LAYOUT_SELECTION_PREVIOUS_MARKERS_CONTROL, false) {
			if first > 0 {
				marker_first = selection_row_search(rows, uint(first - 1), &w.audit)
				marker_end = begin_row
			}
		}
		if err := selection_markers(w, rows[marker_first:marker_end]); err != .None {return err}
		owner = caret_owner(head, w.markers[:])
	}
	marker_index: uint
	for i in begin_row ..< end_row {
		when ODIN_TEST {w.audit.rows += 1}
		row := &rows[i]
		if err := place_selection_row(part, row, i, m, options, owner, marker_index); err != .None {return err}
		if row.block.present {marker_index += 1}
	}
	return .None
}

@(private = "file")
selection_line_search :: proc(lines: []Block_Ref, at: uint, inclusive: bool, audit: ^Work_Audit) -> int {
	lo, hi := 0, len(lines)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		when ODIN_TEST {audit.rows += 1}
		start := lines[mid].start
		if start < at || (inclusive && start == at) {lo = mid + 1} else {hi = mid}
	}
	return lo
}

@(private = "file")
selection_row_search :: proc(rows: []Row, line: uint, audit: ^Work_Audit) -> int {
	lo, hi := 0, len(rows)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		when ODIN_TEST {audit.rows += 1}
		if rows[mid].visual.line < line {lo = mid + 1} else {hi = mid}
	}
	return lo
}
