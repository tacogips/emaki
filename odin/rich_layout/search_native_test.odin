#+build darwin
#+test
package rich_layout

import "core:fmt"
import "core:math/rand"
import "core:testing"
import c "../rich_commands"
import r "../rich"

EDIT_PROBES_LIMIT :: 372965

@(test)
edit_search_probes :: proc(tt: ^testing.T) {
	line : string : "0123456789 12345678 0123456789 123456789"
	body, alloc_err := make([]u8, (len(line) + 1) * 2048 - 1)
	if !testing.expect_value(tt, alloc_err, nil) {return}
	defer delete(body)
	for i in 0 ..< 2048 {
		from := i * (len(line) + 1)
		copy(body[from:], transmute([]u8)line)
		if i < 2047 {body[from + len(line)] = '\n'}
	}
	commands: c.Rich_Commands
	if !testing.expect_value(tt, c.init(&commands, string(body), nil), c.Error.None) {return}
	defer c.destroy(&commands)
	work: Workspace
	if !testing.expect_value(tt, workspace_init(&work, context.allocator), Error.None) {return}
	defer workspace_destroy(&work)
	plan: Plan
	defer plan_destroy(&plan)
	search_probes = 0
	err := build_commands(&plan, &work, &commands, test_options(540))
	fmt.printf("EDIT_PROBES %d\n", search_probes)
	testing.expect_value(tt, err, Error.None)
	testing.expect(tt, search_probes <= EDIT_PROBES_LIMIT, "binary-search probes must stay within the edit budget")
}

@(test)
line_units_match_the_document_prefix :: proc(tt: ^testing.T) {
	p: Plan
	w: Workspace
	if !testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None) {return}
	defer workspace_destroy(&w)
	defer plan_destroy(&p)
	head :: "é界😀\n\n"
	data := Content{
		text = head + "￼x\né界😀",
		elements = []r.Rich_Element{block_element(1, len(head))},
	}
	options := test_options(180)
	if !testing.expect_value(tt, build(&p, &w, data, options), Error.None) {return}
	assert_document_units(tt, view(&p), &p.data)
	pending: Pending_Build
	defer pending_discard(&pending)
	if !testing.expect_value(tt, stage_borrowed(&pending, &p, p.revision, false, &w, data, options, nil), Error.None) {return}
	assert_document_units(tt, pending.data.view, &p.data)
}

// lifetime: the live plan owns the reference prefix tables and frozen rows.
assert_document_units :: proc(tt: ^testing.T, frozen: View, reference: ^Plan_Data) {
	positions := 0
	for row in frozen.rows {
		for pos in row.positions {
			index := count_le(reference.scalar_bytes[:], pos.offset) - 1
			testing.expect_value(tt, pos.units, reference.scalar_units[index])
			positions += 1
		}
	}
	testing.expect(tt, positions > 8)
}

@(test)
hinted_partitions_match_bisection :: proc(tt: ^testing.T) {
	state := rand.create(82371)
	gen := rand.default_random_generator(&state)
	for _ in 0 ..< 2000 {
		length := rand.int_max(65, gen)
		values: [64]uint
		stops: [64]Stop
		bounds: [64]Boundary
		key: uint
		for i in 0 ..< length {
			key += rand.uint_max(4, gen)
			values[i], stops[i], bounds[i] = key, {key, 0}, {key, key * 2}
		}
		top := key + 3
		for direction in 0 ..< 3 {
			hints: [6]int
			for step in 0 ..= top {
				query := step
				switch direction {
				case 1: query = top - step
				case 2: query = rand.uint_max(top + 1, gen)
				}
				testing.expect_value(tt, hinted_search(values[:length], query, &hints[0], uint_key, count_le, true), count_le(values[:length], query))
				testing.expect_value(tt, hinted_search(values[:length], query, &hints[1], uint_key, count_less, false), count_less(values[:length], query))
				testing.expect_value(tt, hinted_search(stops[:length], query, &hints[2], stop_key, stops_le, true), stops_le(stops[:length], query))
				testing.expect_value(tt, hinted_search(stops[:length], query, &hints[3], stop_key, stops_less, false), stops_less(stops[:length], query))
				testing.expect_value(tt, hinted_search(bounds[:length], query, &hints[4], source_key, boundary_source_le, true), boundary_source_le(bounds[:length], query))
				testing.expect_value(tt, hinted_search(bounds[:length], query * 2 + 1, &hints[5], display_key, boundary_display_le, true), boundary_display_le(bounds[:length], query * 2 + 1))
			}
		}
	}
}

@(test)
hinted_search_accepts_cursors_outside_the_slice :: proc(tt: ^testing.T) {
	values := [?]uint{1, 3, 3, 7}
	for length in ([?]int{0, len(values)}) {
		for start in ([?]int{1000, -1000}) {
			for query in ([?]uint{0, 3, 10}) {
				cursor := start
				want := count_le(values[:length], query)
				got := hinted_search(values[:length], query, &cursor, uint_key, count_le, true)
				testing.expect_value(tt, got, want)
			}
		}
	}
}

@(test)
hinted_build_matches_plain_build :: proc(tt: ^testing.T) {
	compare_search_fixtures(tt, false)
}

@(test)
reserved_build_matches_unreserved_build :: proc(tt: ^testing.T) {
	compare_search_fixtures(tt, true)
}

// lifetime: the test runner owns tt for the fixture comparisons.
compare_search_fixtures :: proc(tt: ^testing.T, compare_reservation: bool) {
	w: Workspace
	if !testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None) {return}
	defer workspace_destroy(&w)
	hinted, plain: Plan
	defer plan_destroy(&hinted)
	defer plan_destroy(&plain)
	defer search_hints_disabled = false
	defer whole_reserve_disabled = false
	corpus := corpus_text()
	defer delete(corpus)
	corpus_store: Corpus_Storage
	justify := []r.Block_Entry{{line = 0, layout = {align = .Justify}}}
	sized := []r.Rich_Span{{from = 0, to = 4, font_size = {true, 24}}}
	markers := []r.Rich_Element{block_element(1, 0), block_element(2, 4)}
	fixtures := [?]Content{
		corpus_data(&corpus_store, corpus),
		{text = "￼A￼", elements = markers},
		{text = "éx😀\na👨‍👩‍👧b"},
		{text = "\tleft\tmiddle\tright", selection = {1, 10}},
		{text = BIDI_TEXT, selection = {2, 15}},
		{text = "a ́b a ́b a ́b a ́b a ́b", blocks = justify},
		{text = "Size changes inside the line", spans = sized},
	}
	for data, i in fixtures {
		for width in ([?]i32{45, 180, 400}) {
			options := test_options(width)
			search_hints_disabled = false
			whole_reserve_disabled = true
			if !testing.expect_value(tt, build(&hinted, &w, data, options), Error.None) {return}
			search_hints_disabled = !compare_reservation
			whole_reserve_disabled = !compare_reservation
			if !testing.expect_value(tt, build(&plain, &w, data, options), Error.None) {return}
			if !views_equal(tt, view(&hinted), view(&plain), fmt.tprintf("fixture %d width %d", i, width)) {return}
		}
	}
}
