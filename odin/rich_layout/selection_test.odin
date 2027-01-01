#+build darwin
#+test
package rich_layout

import "core:strings"
import "core:testing"
import d "../document"
import r "../rich"

@(test)
indexed_selection_matches_full_row_walk :: proc(tt: ^testing.T) {
	body :: "one two three four five six seven eight\nabc שלום def\n￼\n\nlast\n"
	elements := [?]r.Rich_Element{
		{id = 9, pos = len("one two three four five six seven eight\nabc שלום def\n"),
		 display = .Block, media = r.Image{"frame", ""}, metrics = {width = 70, height = 32}},
	}
	spans := [?]r.Rich_Span{{from = 8, to = 11, highlight = {true, {1, 1, 0, 1}}}}
	small := Content{text = body, elements = elements[:], spans = spans[:], marked = {true, {0, 3}}}
	w: Workspace
	if !testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None) {return}
	defer workspace_destroy(&w)
	p: Plan
	defer plan_destroy(&p)
	options := test_options(100)
	if !testing.expect_value(tt, build_with(&p, &w, small, options, nil, capture = true), Error.None) {return}
	edges: [len(body)+1]bool
	for row in view(&p).rows {
		for boundary in ([2]uint{row.visual.bytes.from, row.visual.bytes.to}) {
			at := int(boundary)
			for byte in max(0, at - 1) ..= min(len(body), at + 1) {edges[byte] = true}
		}
	}
	for cursor in Cursor {
		options.cursor = cursor
		for head in 0 ..= len(body) {
			small.selection = {uint(head), uint(head)}
			if !check_selection_walk(tt, &p.data, &w, small, options, len(p.data.rows) + 20) {return}
		}
		for from in 0 ..= len(body) {
			if !edges[from] {continue}
			for to in 0 ..= len(body) {
				if !edges[to] || from == to {continue}
				small.selection = d.Selection{uint(from), uint(to)}
				if !check_selection_walk(tt, &p.data, &w, small, options, len(p.data.rows) + 20) {return}
			}
		}
	}
	empty := Content{}
	if !testing.expect_value(tt, build_with(&p, &w, empty, options, nil, capture = true), Error.None) ||
	   !check_selection_walk(tt, &p.data, &w, empty, options, 8) {return}

	source, err := strings.repeat(FRAME_DUMP_LINE + "\n", 2048, context.allocator)
	if !testing.expect_value(tt, err, nil) {return}
	defer delete(source)
	large := Content{text = source[:len(source) - 1]}
	options = test_options(540)
	if !testing.expect_value(tt, build_with(&p, &w, large, options, nil, capture = true), Error.None) {return}
	for head in ([3]uint{0, uint(len(large.text) / 2), uint(len(large.text))}) {
		large.selection = {head, head}
		if !check_selection_walk(tt, &p.data, &w, large, options, 37) {return}
	}
	large.selection = {0, uint(len(large.text))}
	check_selection_walk(tt, &p.data, &w, large, options, len(p.data.rows) + 48)
}

// lifetime: doc owns the cached measurements and both stage-local parts die here.
@(private = "file")
check_selection_walk :: proc(tt: ^testing.T, doc: ^Plan_Data, w: ^Workspace, data: Content, options: Options, max_visits: int) -> bool {
	indexed, oracle: Selection_Part
	selection_part_init(&indexed, w.allocator)
	selection_part_init(&oracle, w.allocator)
	defer selection_part_destroy(&indexed)
	defer selection_part_destroy(&oracle)
	placement := selection_placement(data, options)
	before := w.audit.rows
	err := build_selection_part(&indexed, w, doc, placement, options)
	visits := w.audit.rows - before
	if !testing.expect_value(tt, err, Error.None) ||
	   !testing.expectf(tt, visits <= max_visits, "selection %v visited %d rows and probes, limit %d", data.selection, visits, max_visits) {return false}

	// The old traversal visits every row of every logical line.
	oracle.placement = placement
	next := 0
	for _, line in doc.measures.lines {
		first := next
		for next < len(doc.rows) && doc.rows[next].visual.line == uint(line) {next += 1}
		if !testing.expect_value(tt, selection_markers(w, doc.rows[first:next]), Error.None) {return false}
		owner := caret_owner(data.selection.head, w.markers[:])
		marker: uint
		for i in first ..< next {
			if !testing.expect_value(tt, place_selection_row(&oracle, &doc.rows[i], i, &doc.measures, options, owner, marker), Error.None) {return false}
			if doc.rows[i].block.present {marker += 1}
		}
	}
	if !testing.expectf(tt,
		same(indexed.rows[:], oracle.rows[:]) && len(indexed.rects) == len(oracle.rects) &&
		indexed.caret == oracle.caret && indexed.caret_distance == oracle.caret_distance,
		"selection %v (%v) differs from the full walk", data.selection, options.cursor) {return false}
	for rect, i in indexed.rects {
		if !testing.expect_value(tt, transmute([4]u32)rect, transmute([4]u32)oracle.rects[i]) {return false}
	}
	return true
}
