#+build darwin
#+test
package pdf_source

// Paragraph and crop mapping of paragraphs.md. The pure cutoffs run on exact binary inputs.
// The native cases open generated PDFs and compare against expectations computed from the
// content stream coordinates and the Helvetica advance widths, never from returned boxes.

import "core:slice"
import "core:strings"
import "core:testing"
import page "../page"
import fx "fixture"

// ---------------------------------------------------------------------------------------
// Pure cutoffs

// A 20 point tall rectangle whose midpoint is mid.
row :: proc(x0, x1, mid: f64) -> Bounds {
	return Bounds{x0, mid - 10, x1, mid + 10}
}

Step_Case :: struct {
	step: f64,
	want: bool,
}

@(test)
paragraph_step_cutoffs_include_the_edges_and_exclude_both_sides :: proc(t: ^testing.T) {
	last := row(0, 100, 100)
	// H is 20, so the step must lie in [10, 32].
	cases := [?]Step_Case{{9.99, false}, {10, true}, {20, true}, {32, true}, {32.01, false}, {0, false}, {-20, false}}
	for c in cases {
		got := para_continues(last, 0, 100, row(0, 100, 100 - c.step))
		testing.expectf(t, got == c.want, "step %v continues %v, want %v", c.step, got, c.want)
	}
	// The larger of the two heights is H. A step of 15 passes at H 20 and fails at H 40, where
	// the range is [20, 64]. A step of 40 is the middle of that range.
	testing.expect(t, !para_continues(last, 0, 100, Bounds{0, 65, 100, 105}))
	testing.expect(t, para_continues(row(0, 100, 130), 0, 100, Bounds{0, 70, 100, 110}))
}

@(test)
paragraph_overlap_cutoff_and_union_semantics :: proc(t: ^testing.T) {
	last := row(0, 100, 100)
	// Equal width lines overlap by exactly half at an offset of 50.
	testing.expect(t, para_continues(last, 0, 100, row(50, 150, 76)))
	testing.expect(t, !para_continues(last, 0, 100, row(50.1, 150.1, 76)))
	testing.expect(t, !para_continues(last, 0, 100, row(100, 200, 76)))
	// The narrower width decides, so a short line inside the block continues.
	testing.expect(t, para_continues(last, 0, 100, row(90, 100, 76)))

	// A second line to the right widens the union to [0, 300]. A third line under the first
	// column overlaps the union but misses the second line.
	second := row(200, 300, 76)
	testing.expect(t, !para_continues(last, 0, 100, second), "disjoint columns never continue")
	third := row(0, 100, 52)
	testing.expect(t, para_continues(row(200, 300, 76), 0, 300, third), "union overlap is enough")
	testing.expect(t, !para_continues(row(200, 300, 76), 200, 300, third), "the last line alone does not overlap")
}

@(test)
run_split_cutoffs_do_not_treat_a_word_gap_as_a_column :: proc(t: ^testing.T) {
	prev := row(0, 100, 100)
	// A gap of 6 points is 0.3 of the height and a normal word gap. Only a gap above H splits.
	testing.expect(t, !run_split(prev, row(106, 150, 100)))
	testing.expect(t, !run_split(prev, row(120, 150, 100)))
	testing.expect(t, run_split(prev, row(120.01, 150, 100)))
	// A backward jump up to one incoming height stays on the line.
	testing.expect(t, !run_split(prev, row(80, 150, 100)))
	testing.expect(t, run_split(prev, row(79.99, 150, 100)))
	// A midpoint offset of 0.3 H shares the row. Anything more leaves it.
	testing.expect(t, !run_split(prev, row(110, 150, 106)))
	testing.expect(t, run_split(prev, row(110, 150, 106.01)))
}

@(test)
cjk_ranges_and_separator_rule :: proc(t: ^testing.T) {
	inside := [?]rune{0x3400, 0x9FFF, 0xF900, 0xFAFF, 0x3040, 0x30FF, 0xFF00, 0xFFEF, 0x20000, 0x3134F}
	outside := [?]rune{0x33FF, 0xA000, 0xF8FF, 0xFB00, 0x303F, 0x3100, 0xFEFF, 0xFFF0, 0x1FFFF, 0x31350, 'a', ' '}
	for r in inside {
		testing.expectf(t, is_cjk(r), "U+%X is CJK", r)
	}
	for r in outside {
		testing.expectf(t, !is_cjk(r), "U+%X is not CJK", r)
	}
	testing.expect(t, !needs_separator("日本", "語"))
	testing.expect(t, !needs_separator("𠮷", "野"))
	testing.expect(t, !needs_separator("ｱ", "ア"))
	testing.expect(t, needs_separator("a", "語"))
	testing.expect(t, needs_separator("語", "b"))
	testing.expect(t, needs_separator("end", "next"))
	// U+3002 lies outside the reference ranges, so the Rust rule inserts a space.
	testing.expect(t, needs_separator("日本。", "語"))
}

@(test)
word_translation_and_capacity_boundaries :: proc(t: ^testing.T) {
	// A run copied from source byte 31 after 46 prior bytes and one separator starts at 47.
	for sep in 0 ..= 1 {
		dest := 46 + sep
		s, e := translate_range(dest, 31, 31, 40)
		testing.expect_value(t, s, dest)
		testing.expect_value(t, e, dest + 9)
		// Last byte of the run and a supplementary scalar of four bytes.
		s, e = translate_range(dest, 31, 36, 40)
		testing.expect_value(t, s, dest + 5)
		testing.expect_value(t, e - s, 4)
		testing.expect(t, s >= 46)
	}
	// Words of a run stay in the run only when strictly inside [31, 40).
	run := Run{start = 31, end = 40}
	testing.expect(t, word_fits(run, Word_Rec{start = 31, end = 40}))
	testing.expect(t, word_fits(run, Word_Rec{start = 39, end = 40}))
	testing.expect(t, !word_fits(run, Word_Rec{start = 30, end = 35}), "starts before the run")
	testing.expect(t, !word_fits(run, Word_Rec{start = 39, end = 41}), "ends after the run")
	testing.expect(t, !word_fits(run, Word_Rec{start = 35, end = 35}), "empty")
	testing.expect(t, !word_fits(run, Word_Rec{start = 36, end = 35}), "reversed")

	// Exact capacity succeeds and one more byte overflows, with no large allocation.
	sum, ok := checked_add(max(int) - 1, 1)
	testing.expect(t, ok && sum == max(int))
	_, ok = checked_add(max(int), 1)
	testing.expect(t, !ok)
	_, ok = checked_add(max(int) - 1, 2)
	testing.expect(t, !ok)
	_, ok = checked_add(-1, 1)
	testing.expect(t, !ok)
}

// A run on one row. The words are marked present by a nonempty range.
make_run :: proc(start, end: int, geo: Bounds, boxed: bool) -> Run {
	return Run{start = start, end = end, wlo = 0, whi = boxed ? 1 : 0, geo = geo, next = -1}
}

chain :: proc(runs: []Run, p: Para) -> (ids: [dynamic]int) {
	for k := p.head; k != -1; k = runs[k].next {
		append(&ids, k)
	}
	return
}

@(test)
omitted_runs_close_every_earlier_paragraph :: proc(t: ^testing.T) {
	// Lines at midpoints 100 and 76 are joinable. A boxless run between them stops the join.
	a := make_run(0, 5, row(0, 100, 100), true)
	b := make_run(6, 11, row(0, 100, 76), true)
	hidden := make_run(12, 20, {}, false)
	{
		runs := []Run{a, b}
		paras: [dynamic]Para
		defer delete(paras)
		testing.expect_value(t, build_paras(runs, &paras), page.Resource_Error.None)
		testing.expect_value(t, len(paras), 1)
		ids := chain(runs, paras[0])
		defer delete(ids)
		testing.expect(t, slice.equal(ids[:], []int{0, 1}))
	}
	{
		runs := []Run{a, hidden, b}
		paras: [dynamic]Para
		defer delete(paras)
		testing.expect_value(t, build_paras(runs, &paras), page.Resource_Error.None)
		testing.expect_value(t, len(paras), 3)
		for p in paras {
			testing.expect_value(t, p.head, p.tail)
		}
	}
	{
		// Left, right and left again on the same rows. The second left line continues the first
		// and the right run stays separate, in first occurrence order.
		left1 := make_run(0, 5, row(0, 100, 100), true)
		right := make_run(6, 11, row(300, 400, 100), true)
		left2 := make_run(12, 17, row(0, 100, 76), true)
		runs := []Run{left1, right, left2}
		paras: [dynamic]Para
		defer delete(paras)
		testing.expect_value(t, build_paras(runs, &paras), page.Resource_Error.None)
		testing.expect_value(t, len(paras), 2)
		ids := chain(runs, paras[0])
		defer delete(ids)
		testing.expect(t, slice.equal(ids[:], []int{0, 2}))
		testing.expect_value(t, paras[1].head, 1)
	}
}

@(test)
a_hidden_run_also_blocks_paragraphs_before_an_intervening_column :: proc(t: ^testing.T) {
	// Left, right, hidden, left again. The second left line is joinable with the first left line
	// but the hidden run closes both earlier paragraphs, so it starts its own.
	runs := []Run {
		make_run(0, 5, row(0, 100, 100), true),
		make_run(6, 11, row(300, 400, 100), true),
		make_run(12, 20, {}, false),
		make_run(21, 26, row(0, 100, 76), true),
	}
	paras: [dynamic]Para
	defer delete(paras)
	testing.expect_value(t, build_paras(runs, &paras), page.Resource_Error.None)
	testing.expect_value(t, len(paras), 4)
	for p in paras {
		testing.expect_value(t, p.head, p.tail)
	}
	testing.expect(t, !paras[2].has_geo, "the hidden run is its own boxless paragraph")

	// A leading boxless run does not stop the visible lines after it from joining each other.
	lead := []Run {
		make_run(0, 8, {}, false),
		make_run(9, 14, row(0, 100, 100), true),
		make_run(15, 20, row(0, 100, 76), true),
	}
	paras2: [dynamic]Para
	defer delete(paras2)
	testing.expect_value(t, build_paras(lead, &paras2), page.Resource_Error.None)
	testing.expect_value(t, len(paras2), 2)
	ids := chain(lead, paras2[1])
	defer delete(ids)
	testing.expect(t, slice.equal(ids[:], []int{1, 2}))
}

@(test)
paragraph_grouping_allocation_failures_are_reported_and_leave_nothing :: proc(t: ^testing.T) {
	finished := false
	for fail_at in 1 ..= 8 {
		runs := []Run{make_run(0, 5, row(0, 100, 100), true), make_run(6, 11, row(0, 100, 76), true), make_run(12, 17, row(300, 400, 100), true)}
		counting: Counting
		allocator := counting_make(&counting, fail_at)
		paras := make([dynamic]Para, 0, 0, allocator)
		res := build_paras(runs, &paras)
		expect_sweep_class(t, res, counting, fail_at)
		found := len(paras)
		delete(paras)
		testing.expect_value(t, counting.live, 0)
		if res == .None {
			// The first two runs form one paragraph and the right run another.
			testing.expect_value(t, found, 2)
			finished = true
			break
		}
	}
	testing.expect(t, finished)
}

// ---------------------------------------------------------------------------------------
// Independent Helvetica geometry

// Advance widths of the characters used here, in 1/1000 em.
helv_units :: proc(r: rune) -> int {
	switch r {
	case ' ', '.':
		return 278
	case 'A', 'S':
		return 667
	case 'a', 'b', 'd', 'e', 'g', 'h', 'n', 'o', 'p', 'u', 'q':
		return 556
	case 'c', 's', 'k', 'v', 'x', 'y', 'z':
		return 500
	case 'f', 't':
		return 278
	case 'i', 'j', 'l':
		return 222
	case 'm':
		return 833
	case 'r':
		return 333
	case 'w':
		return 722
	}
	return 556
}

// Width in points of s at 16 point.
helv :: proc(s: string) -> f64 {
	total := 0
	for r in s {
		total += helv_units(r)
	}
	return f64(total) * 16 / 1000
}

WRAP_TEXT :: "Alpha beta gamma delta epsilon continues here."
WRAP_STOP_TEXT :: "Alpha beta gamma. delta epsilon continues here."

text_page_source :: proc(t: ^testing.T, content: string, rotation, crop_index: int) -> (data: []u8, s: Source, lease: page.Text_Layer_Lease) {
	crops := TWO_COLUMN_CROPS
	data = fx.text_page(content, rotation, crops[crop_index], crop_index > 0)
	s = open_ok(t, data)
	present: bool
	res: page.Resource_Error
	lease, present, res = page.page_source_text_layer(page_source(s), 0)
	testing.expect(t, present && res == .None)
	return
}

block_with_prefix :: proc(layer: page.Text_Layer, prefix: string) -> int {
	for b, i in layer.blocks {
		if strings.has_prefix(b.text, prefix) {
			return i
		}
	}
	return -1
}

// Lasso over the display box of the single hit of query.
select_at :: proc(t: ^testing.T, s: Source, lease: page.Text_Layer_Lease, query: string, loc := #caller_location) -> (sel: page.Selection_Extracted, ok: bool) {
	hits, hres := locate_text(s, 0, query)
	defer delete(hits)
	testing.expect_value(t, hres, page.Resource_Error.None, loc)
	if len(hits) != 1 {
		testing.expectf(t, false, "%s located %d times", query, len(hits), loc = loc)
		return {}, false
	}
	poly := lasso_around(hits[0], 20)
	res: page.Resource_Error
	sel, ok, res = page.select_lasso(lease.layer, nil, poly[:], page.Lasso_Ctx{})
	testing.expect_value(t, res, page.Resource_Error.None, loc)
	return sel, ok
}

Expect_Sel :: struct {
	query, text:       string,
	raw_start, raw_end: uint,
	start, end:        uint,
	x0, x1:            f64,
	base_lo, base_hi:  f64,
}

check_selection :: proc(t: ^testing.T, s: Source, lease: page.Text_Layer_Lease, left: int, c: Expect_Sel, rotation, crop_index: int) {
	label := c.query
	sel, ok := select_at(t, s, lease, c.query)
	if !ok {
		return
	}
	defer page.selection_destroy(&sel)
	testing.expectf(t, sel.text == c.text, "rotation %d crop %d %s: text %q, want %q", rotation, crop_index, label, sel.text, c.text)
	testing.expect_value(t, len(sel.expanded_ranges), 1)
	if len(sel.expanded_ranges) == 1 {
		er := sel.expanded_ranges[0]
		testing.expect_value(t, int(er.block_id), left)
		testing.expect_value(t, er.start, c.start)
		testing.expect_value(t, er.end, c.end)
	}
	hit_raw := false
	for rr in sel.raw_ranges {
		testing.expect_value(t, int(rr.block_id), left)
		hit_raw ||= rr.start == c.raw_start && rr.end == c.raw_end && lease.layer.blocks[rr.block_id].text[rr.start:rr.end] == c.query
	}
	testing.expectf(t, hit_raw, "rotation %d crop %d: raw range [%d,%d) of %s is missing", rotation, crop_index, c.raw_start, c.raw_end, label)

	// Every contributing rectangle belongs to a word of the paragraph, and their union stays
	// near the expected box and covers its core.
	crops := TWO_COLUMN_CROPS
	block := lease.layer.blocks[left]
	for r in sel.rects {
		found := false
		for w in block.words {
			found ||= w.rect == r
		}
		testing.expect(t, found, "sentence rectangle is not a word rectangle of the paragraph")
	}
	outer := display_box({c.x0 - 10, c.base_lo - 12, c.x1 + 10, c.base_hi + 21}, crops[crop_index], crop_index > 0, rotation)
	inner := display_box({c.x0 + 8, c.base_lo, c.x1 - 8, c.base_hi + 8}, crops[crop_index], crop_index > 0, rotation)
	u := union_box(sel.rects[:])
	within := u[0] >= outer[0] - 2 && u[1] >= outer[1] - 2 && u[2] <= outer[2] + 2 && u[3] <= outer[3] + 2
	covers := u[0] <= inner[0] + 2 && u[1] <= inner[1] + 2 && u[2] >= inner[2] - 2 && u[3] >= inner[3] - 2
	testing.expectf(t, within && covers, "rotation %d crop %d %s: union %v outside %v or short of %v", rotation, crop_index, label, u, outer, inner)
}

@(test)
wrapped_prose_is_one_block_with_exact_ranges_under_rotation_and_crop :: proc(t: ^testing.T) {
	first_x1 := 60 + helv("Alpha beta gamma delta epsilon")
	second_x1 := 60 + helv("continues here.")
	whole_x1 := max(first_x1, second_x1)
	for rotation in ([4]int{0, 90, 180, 270}) {
		for ci in 0 ..< 3 {
			data, s, lease := text_page_source(t, fx.WRAPPED_CONTENT, rotation, ci)
			left := block_with_prefix(lease.layer, "Alpha")
			testing.expectf(t, left >= 0, "rotation %d crop %d: no Alpha block", rotation, ci)
			if left >= 0 {
				testing.expect_value(t, lease.layer.blocks[left].text, WRAP_TEXT)
				testing.expect_value(t, len(WRAP_TEXT), 46)
				for b, i in lease.layer.blocks {
					testing.expect_value(t, b.id, u32(i))
					testing.expect(t, !(strings.contains(b.text, "epsilon") && strings.contains(b.text, "Separate")), "columns merged")
				}
				// A word on either line expands to the whole one-sentence paragraph.
				check_selection(t, s, lease, left, {"Alpha", WRAP_TEXT, 0, 5, 0, 46, 60, whole_x1, 676, 700}, rotation, ci)
				check_selection(t, s, lease, left, {"continues", WRAP_TEXT, 31, 40, 0, 46, 60, whole_x1, 676, 700}, rotation, ci)

				// Words slice exactly their source bytes in order.
				// The final period may be its own word, so only the start of here is fixed.
				words := [?]string{"Alpha", "beta", "gamma", "delta", "epsilon", "continues"}
				starts := [?]uint{0, 6, 11, 17, 23, 31}
				wi := 0
				last := uint(0)
				here := false
				for w in lease.layer.blocks[left].words {
					text := lease.layer.blocks[left].text[w.start:w.end]
					testing.expect(t, w.start >= last && !strings.contains(text, " "))
					last = w.end
					if wi < len(words) && text == words[wi] && w.start == starts[wi] {
						wi += 1
					}
					here ||= w.start == 41
				}
				testing.expect_value(t, wi, len(words))
				testing.expect(t, here, "a word starts at here")
			}

			right := block_with_prefix(lease.layer, "Separate")
			if ci == 2 {
				// Below the crop edge. The column has no display box, so nothing selects it.
				if right >= 0 {
					testing.expect_value(t, len(lease.layer.blocks[right].words), 0)
				}
				hits, _ := locate_text(s, 0, "Separate")
				testing.expect_value(t, len(hits), 0)
				delete(hits)
			} else {
				testing.expect(t, right >= 0 && right != left)
				if right >= 0 && right != left {
					sel, ok := select_at(t, s, lease, "Separate")
					testing.expect(t, ok)
					testing.expect_value(t, sel.text, "Separate column.")
					testing.expect_value(t, len(sel.expanded_ranges), 1)
					if len(sel.expanded_ranges) == 1 {
						testing.expect_value(t, int(sel.expanded_ranges[0].block_id), right)
					}
					page.selection_destroy(&sel)
				}
			}

			// Whole page lasso joins the selected paragraphs with one LF.
			whole := [4]page.Norm_Pt{{0, 0}, {10000, 0}, {10000, 10000}, {0, 10000}}
			sel, ok, sres := page.select_lasso(lease.layer, nil, whole[:], page.Lasso_Ctx{})
			testing.expect(t, ok && sres == .None)
			want := make([dynamic]string)
			append(&want, WRAP_TEXT)
			if ci != 2 {
				append(&want, "Separate column.")
			}
			pieces := strings.split(sel.text, "\n")
			slice.sort(want[:])
			slice.sort(pieces)
			testing.expectf(t, slice.equal(pieces, want[:]), "rotation %d crop %d: pieces %q, want %q", rotation, ci, pieces, want[:])
			delete(pieces)
			delete(want)
			page.selection_destroy(&sel)
			page.text_layer_lease_release(&lease)
			close(&s)
			delete(data)
		}
	}
}

@(test)
a_sentence_stop_splits_the_wrapped_paragraph_by_sentence :: proc(t: ^testing.T) {
	stop_x1 := 60 + helv("Alpha beta gamma.")
	// The second sentence starts at delta, but its second line reaches back to x = 60.
	second_x1 := max(60 + helv("Alpha beta gamma. delta epsilon"), 60 + helv("continues here."))
	for rotation in ([4]int{0, 90, 180, 270}) {
		for ci in 0 ..< 3 {
			data, s, lease := text_page_source(t, fx.WRAPPED_STOP_CONTENT, rotation, ci)
			left := block_with_prefix(lease.layer, "Alpha")
			testing.expectf(t, left >= 0, "rotation %d crop %d: no Alpha block", rotation, ci)
			if left >= 0 {
				testing.expect_value(t, lease.layer.blocks[left].text, WRAP_STOP_TEXT)
				// beta stops at the period. epsilon reaches the second line.
				check_selection(t, s, lease, left, {"beta", "Alpha beta gamma.", 6, 10, 0, 17, 60, stop_x1, 700, 700}, rotation, ci)
				check_selection(t, s, lease, left, {"epsilon", "delta epsilon continues here.", 24, 31, 18, 47, 60, second_x1, 676, 700}, rotation, ci)
			}
			page.text_layer_lease_release(&lease)
			close(&s)
			delete(data)
		}
	}
}

@(test)
clearly_spaced_lines_beyond_the_join_limit_stay_separate :: proc(t: ^testing.T) {
	// The second line is 60 points lower, more than 1.6 times the line height.
	content := "BT /F1 16 Tf 60 700 Td (Alpha beta) Tj ET BT /F1 16 Tf 60 640 Td (gamma delta) Tj ET"
	for rotation in ([4]int{0, 90, 180, 270}) {
		data, s, lease := text_page_source(t, content, rotation, 0)
		a, b := block_with_prefix(lease.layer, "Alpha beta"), block_with_prefix(lease.layer, "gamma delta")
		testing.expect(t, a >= 0 && b >= 0 && a != b, "two separate blocks")
		for blk in lease.layer.blocks {
			testing.expect(t, !(strings.contains(blk.text, "beta") && strings.contains(blk.text, "gamma")))
		}
		page.text_layer_lease_release(&lease)
		close(&s)
		delete(data)
	}
}

@(test)
a_word_repeated_across_lines_keeps_distinct_offsets_and_positions :: proc(t: ^testing.T) {
	content := "BT /F1 16 Tf 60 700 Td (echo alpha echo) Tj ET BT /F1 16 Tf 60 676 Td (echo beta echo) Tj ET"
	Word_Case :: struct {
		start, end: uint,
		line:       string,
		before:     string,
		base:       f64,
	}
	cases := [6]Word_Case {
		{0, 4, "echo alpha echo", "", 700},
		{5, 10, "echo alpha echo", "echo ", 700},
		{11, 15, "echo alpha echo", "echo alpha ", 700},
		{16, 20, "echo beta echo", "", 676},
		{21, 25, "echo beta echo", "echo ", 676},
		{26, 30, "echo beta echo", "echo beta ", 676},
	}
	for rotation in ([4]int{0, 90, 180, 270}) {
		for ci in 0 ..< 2 {
			data, s, lease := text_page_source(t, content, rotation, ci)
			crops := TWO_COLUMN_CROPS
			testing.expect_value(t, len(lease.layer.blocks), 1)
			if len(lease.layer.blocks) == 1 {
				block := lease.layer.blocks[0]
				testing.expect_value(t, block.text, "echo alpha echo echo beta echo")
				testing.expect_value(t, len(block.words), len(cases))
				if len(block.words) == len(cases) {
					for c, i in cases {
						w := block.words[i]
						testing.expectf(t, w.start == c.start && w.end == c.end, "word %d is [%d,%d)", i, w.start, w.end)
						x0 := 60 + helv(c.before)
						word := block.text[c.start:c.end]
						want := display_box({x0, c.base - 4, x0 + helv(word), c.base + 13}, crops[ci], ci > 0, rotation)
						got := [4]f64{f64(w.rect.x0), f64(w.rect.y0), f64(w.rect.x1), f64(w.rect.y1)}
						for k in 0 ..< 4 {
							testing.expectf(t, abs(got[k] - want[k]) <= 130, "rotation %d crop %d word %d: box %v, want near %v", rotation, ci, i, got, want)
						}
					}
				}
			}
			// Literal search finds all four hits at four offsets. Each hit sits in its own place.
			matches, mres := page.find_text(page_source(s), "echo")
			testing.expect_value(t, mres, page.Resource_Error.None)
			testing.expect_value(t, len(matches.items), 4)
			starts: [dynamic]uint
			for m in matches.items {
				append(&starts, m.start)
			}
			testing.expect(t, slice.equal(starts[:], []uint{0, 11, 16, 26}), "offsets")
			delete(starts)
			page.match_list_destroy(&matches)
			page.text_layer_lease_release(&lease)
			close(&s)
			delete(data)
		}
	}
}

@(test)
latin_lines_join_with_one_space_and_cjk_lines_without :: proc(t: ^testing.T) {
	latin := fx.text_page("BT /F1 16 Tf 60 700 Td (Wrap) Tj ET BT /F1 16 Tf 60 676 Td (text) Tj ET", 0, FULL_CROP, false)
	defer delete(latin)
	s := open_ok(t, latin)
	defer close(&s)
	lease, present, res := page.page_source_text_layer(page_source(s), 0)
	defer page.text_layer_lease_release(&lease)
	testing.expect(t, present && res == .None)
	testing.expect_value(t, len(lease.layer.blocks), 1)
	if len(lease.layer.blocks) == 1 {
		block := lease.layer.blocks[0]
		testing.expect_value(t, block.text, "Wrap text")
		testing.expect_value(t, len(block.words), 2)
		if len(block.words) == 2 {
			testing.expect_value(t, block.words[0].start, uint(0))
			testing.expect_value(t, block.words[0].end, uint(4))
			testing.expect_value(t, block.words[1].start, uint(5))
			testing.expect_value(t, block.words[1].end, uint(9))
		}
	}

	cjk := fx.mixed_cid(fx.WRAPPED_CJK_CONTENT)
	defer delete(cjk)
	s2 := open_ok(t, cjk)
	defer close(&s2)
	lease2, present2, res2 := page.page_source_text_layer(page_source(s2), 0)
	defer page.text_layer_lease_release(&lease2)
	testing.expect(t, present2 && res2 == .None)
	testing.expect_value(t, len(lease2.layer.blocks), 1)
	if len(lease2.layer.blocks) == 1 {
		block := lease2.layer.blocks[0]
		testing.expect_value(t, block.text, "日本語")
		ok_first, ok_second := false, false
		for w in block.words {
			testing.expect(t, page.norm_rect_has_area(w.rect))
			ok_first ||= w.start == 0 && w.end == 6
			ok_second ||= w.start == 6 && w.end == 9 && block.text[w.start:w.end] == "語"
		}
		testing.expect(t, ok_first && ok_second, "the wrapped halves are bytes [0,6) and [6,9)")
		testing.expect_value(t, page.text_layer_validate_words(&lease2.layer), 0)
	}
}

@(test)
mixed_and_unmapped_cids_never_invent_text :: proc(t: ^testing.T) {
	mixed := fx.mixed_cid(fx.MIXED_CONTENT)
	defer delete(mixed)
	s := open_ok(t, mixed)
	defer close(&s)
	lease, present, res := page.page_source_text_layer(page_source(s), 0)
	defer page.text_layer_lease_release(&lease)
	testing.expect(t, present && res == .None)
	all := strings.builder_make()
	defer strings.builder_destroy(&all)
	for b in lease.layer.blocks {
		strings.write_string(&all, b.text)
		for w in b.words {
			testing.expect(t, page.norm_rect_has_area(w.rect))
		}
	}
	testing.expect_value(t, strings.trim_space(strings.to_string(all)), "日本語")
	testing.expect(t, !strings.contains(strings.to_string(all), "�"), "no replacement character")
	hits, hres := locate_text(s, 0, "日本語")
	defer delete(hits)
	testing.expect(t, hres == .None && len(hits) >= 1)

	only := fx.mixed_cid(fx.UNMAPPED_ONLY_CONTENT)
	defer delete(only)
	s2 := open_ok(t, only)
	defer close(&s2)
	lease2, present2, res2 := page.page_source_text_layer(page_source(s2), 0)
	defer page.text_layer_lease_release(&lease2)
	testing.expect_value(t, res2, page.Resource_Error.None)
	if present2 {
		for b in lease2.layer.blocks {
			testing.expect_value(t, len(b.words), 0)
			testing.expect(t, !strings.contains(b.text, "�"))
		}
	}
	matches, mres := page.find_text(page_source(s2), "日")
	defer page.match_list_destroy(&matches)
	testing.expect(t, mres == .None && len(matches.items) == 0)
}

@(test)
combined_demo_document_pages_in_order :: proc(t: ^testing.T) {
	data := fx.demo()
	defer delete(data)
	s := open_ok(t, data)
	defer close(&s)
	view := page_source(s)
	testing.expect_value(t, page.page_source_page_count(view), u32(5))
	sizes := [5][2]f32{{600, 800}, {720, 540}, {600, 800}, {600, 800}, {600, 800}}
	for want, i in sizes {
		meta, present := page.page_source_page_meta(view, u32(i))
		testing.expect(t, present)
		testing.expect_value(t, meta.width, want[0])
		testing.expect_value(t, meta.height, want[1])
	}

	// English pages carry one paragraph and one column, whatever the crop and rotation.
	for index in 0 ..< 2 {
		lease, present, res := page.page_source_text_layer(view, u32(index))
		testing.expect(t, present && res == .None)
		left := block_with_prefix(lease.layer, "Alpha")
		right := block_with_prefix(lease.layer, "Separate")
		testing.expect(t, left >= 0 && right >= 0 && left != right)
		if left >= 0 {
			testing.expect_value(t, lease.layer.blocks[left].text, WRAP_TEXT)
		}
		hits, hres := locate_text(s, u32(index), "epsilon")
		testing.expect(t, hres == .None && len(hits) == 1)
		if len(hits) == 1 {
			poly := lasso_around(hits[0], 20)
			sel, ok, sres := page.select_lasso(lease.layer, nil, poly[:], page.Lasso_Ctx{})
			testing.expect(t, ok && sres == .None)
			testing.expect_value(t, sel.text, WRAP_TEXT)
			page.selection_destroy(&sel)
		}
		delete(hits)
		page.text_layer_lease_release(&lease)
		images, ires := page.page_source_image_regions(view, u32(index))
		testing.expect_value(t, ires, page.Resource_Error.None)
		testing.expect_value(t, len(images.regions), 0)
		page.image_region_lease_release(&images)
	}

	// The mixed CID page yields only the mapped text.
	lease, present, res := page.page_source_text_layer(view, 2)
	testing.expect(t, present && res == .None)
	joined := strings.builder_make()
	defer strings.builder_destroy(&joined)
	for b in lease.layer.blocks {
		strings.write_string(&joined, b.text)
	}
	testing.expect_value(t, strings.trim_space(strings.to_string(joined)), "日本語")
	page.text_layer_lease_release(&lease)

	// Image pages have no text layer and the expected placements in order.
	for index in 3 ..< 5 {
		_, has, tres := page.page_source_text_layer(view, u32(index))
		testing.expect(t, !has && tres == .None)
	}
	repeated, rres := page.page_source_image_regions(view, 3)
	testing.expect_value(t, rres, page.Resource_Error.None)
	want_repeated := [3]page.Norm_Rect{{1000, 1000, 3000, 3000}, {4000, 1000, 6000, 3000}, {7000, 1000, 9000, 3000}}
	testing.expect_value(t, len(repeated.regions), 3)
	for region, i in repeated.regions {
		testing.expect_value(t, region.id, u32(i))
		if i < 3 {
			testing.expectf(t, near(region.rect, want_repeated[i], 2), "region %d is %v, want near %v", i, region.rect, want_repeated[i])
		}
	}
	page.image_region_lease_release(&repeated)
	single, sres := page.page_source_image_regions(view, 4)
	testing.expect_value(t, sres, page.Resource_Error.None)
	testing.expect_value(t, len(single.regions), 1)
	if len(single.regions) == 1 {
		testing.expect_value(t, single.regions[0].id, u32(0))
		testing.expect(t, near(single.regions[0].rect, page.Norm_Rect{2000, 2000, 8000, 8000}, 2))
	}
	page.image_region_lease_release(&single)
}

// ---------------------------------------------------------------------------------------
// Allocation failure of the paragraph owners

@(test)
paragraph_layer_sweep_every_ordinal_on_fresh_sources :: proc(t: ^testing.T) {
	Case :: struct {
		data: []u8,
		text: string,
	}
	cases := [3]Case{{fx.text_page(fx.WRAPPED_CONTENT, 0, FULL_CROP, false), WRAP_TEXT}, {fx.mixed_cid(fx.WRAPPED_CJK_CONTENT), "日本語"}, {fx.text_page(fx.WRAPPED_CONTENT, 90, TWO_COLUMN_CROPS[1], true), WRAP_TEXT}}
	defer for c in cases {
		delete(c.data)
	}
	for c in cases {
		finished := false
		for fail_at in 1 ..= SWEEP_LIMIT {
			s := open_ok(t, c.data)
			view := page_source(s)
			counting: Counting
			allocator := counting_make(&counting, fail_at)
			lease, present, res := page.page_source_text_layer(view, 0, allocator)
			expect_sweep_class(t, res, counting, fail_at)
			if res == .None {
				testing.expect(t, present)
				found := false
				for b in lease.layer.blocks {
					found ||= b.text == c.text
				}
				testing.expectf(t, found, "the layer lacks %q", c.text)
				page.text_layer_lease_release(&lease)
				finished = true
			} else {
				testing.expect(t, !present && lease.owner == nil && lease.release == nil)
				// The same source recovers and publishes the same paragraph.
				again, has, ares := page.page_source_text_layer(view, 0)
				testing.expect(t, has && ares == .None)
				found := false
				for b in again.layer.blocks {
					found ||= b.text == c.text
				}
				testing.expect(t, found)
				page.text_layer_lease_release(&again)
			}
			testing.expect_value(t, counting.live, 0)
			close(&s)
			if finished {
				break
			}
		}
		testing.expect(t, finished)
	}
}

@(test)
bad_pages_and_unavailable_pdfkit_stay_absent_for_paragraph_pages :: proc(t: ^testing.T) {
	data := fx.text_page(fx.WRAPPED_CONTENT, 0, FULL_CROP, false)
	defer delete(data)
	s := open_ok(t, data)
	defer close(&s)
	_, present, res := page.page_source_text_layer(page_source(s), 5)
	testing.expect(t, !present && res == .None)

	defer hooks = {}
	hooks.fail_kit_create = true
	s2 := open_ok(t, data)
	defer close(&s2)
	_, present2, res2 := page.page_source_text_layer(page_source(s2), 0)
	testing.expect(t, !present2 && res2 == .None)
}

@(test)
paragraph_leases_are_independent_and_selection_outlives_close :: proc(t: ^testing.T) {
	data := fx.text_page(fx.WRAPPED_CONTENT, 0, FULL_CROP, false)
	defer delete(data)
	s := open_ok(t, data)
	view := page_source(s)
	first, p1, r1 := page.page_source_text_layer(view, 0)
	second, p2, r2 := page.page_source_text_layer(view, 0)
	testing.expect(t, p1 && p2 && r1 == .None && r2 == .None)
	testing.expect(t, raw_data(first.layer.blocks) != raw_data(second.layer.blocks))
	close(&s)
	// Closing the source does not invalidate either lease or a selection made from it.
	whole := [4]page.Norm_Pt{{0, 0}, {10000, 0}, {10000, 10000}, {0, 10000}}
	sel, ok, sres := page.select_lasso(first.layer, nil, whole[:], page.Lasso_Ctx{})
	testing.expect(t, ok && sres == .None)
	page.text_layer_lease_release(&first)
	testing.expect(t, strings.contains(sel.text, WRAP_TEXT))
	idx := block_with_prefix(second.layer, "Alpha")
	testing.expect(t, idx >= 0)
	if idx >= 0 {
		testing.expect_value(t, second.layer.blocks[idx].text, WRAP_TEXT)
	}
	page.selection_destroy(&sel)
	page.text_layer_lease_release(&second)
}

// A real cropped PDF where a middle line lies wholly outside the CropBox between two joinable
// visible lines. PDFKit drops text outside the CropBox from the page text, so the native
// boundary offers no run to bridge. Expectations follow from the content stream alone. The
// visible lines stay one paragraph, cropped-out lines are never invented by the layer, search
// or lasso, and the partly clipped run keeps a positive visible box.
@(test)
a_cropped_out_middle_line_leaves_visible_lines_one_paragraph :: proc(t: ^testing.T) {
	content := "BT /F1 16 Tf 60 700 Td (Alpha beta) Tj ET " +
		"BT /F1 16 Tf 580 688 Td (hidden middle) Tj ET " +
		"BT /F1 16 Tf 60 676 Td (continues here.) Tj ET " +
		"BT /F1 16 Tf 520 500 Td (Clipped edgeword) Tj ET " +
		"BT /F1 16 Tf 60 780 Td (Gone above) Tj ET"
	for rotation in ([4]int{0, 90, 180, 270}) {
		data, s, lease := text_page_source(t, content, rotation, 1)
		first, ok1 := select_at(t, s, lease, "Alpha")
		second, ok2 := select_at(t, s, lease, "continues")
		if ok1 && ok2 {
			testing.expectf(t, first.text == "Alpha beta continues here.", "rotation %d: first hit expands to %q", rotation, first.text)
			testing.expectf(t, second.text == "Alpha beta continues here.", "rotation %d: second hit expands to %q", rotation, second.text)
			testing.expect_value(t, len(first.expanded_ranges), 1)
			testing.expect_value(t, len(second.expanded_ranges), 1)
			if len(first.expanded_ranges) == 1 && len(second.expanded_ranges) == 1 {
				testing.expect_value(t, first.expanded_ranges[0].block_id, second.expanded_ranges[0].block_id)
			}
		}
		if ok1 {
			page.selection_destroy(&first)
		}
		if ok2 {
			page.selection_destroy(&second)
		}

		// The partly clipped run keeps a positive box inside the page.
		clipped := block_with_prefix(lease.layer, "Clipped")
		testing.expect(t, clipped >= 0, "the partly clipped run stays in the layer")
		if clipped >= 0 {
			words := lease.layer.blocks[clipped].words
			testing.expect(t, len(words) > 0, "the partly clipped run keeps a visible fragment")
			for w in words {
				testing.expectf(t, w.rect.x1 > w.rect.x0 && w.rect.y1 > w.rect.y0 && w.rect.x1 <= 10000 && w.rect.y1 <= 10000, "rotation %d: clipped box %v", rotation, w.rect)
			}
		}

		// Text wholly outside the crop is absent from search, the layer and the lasso.
		for query in ([2]string{"hidden", "Gone"}) {
			matches, mres := page.find_text(page_source(s), query)
			testing.expect_value(t, mres, page.Resource_Error.None)
			testing.expectf(t, len(matches.items) == 0, "rotation %d: %s found %d times", rotation, query, len(matches.items))
			page.match_list_destroy(&matches)
		}
		for b in lease.layer.blocks {
			testing.expect(t, !strings.contains(b.text, "hidden") && !strings.contains(b.text, "Gone"), "cropped-out text is not invented")
		}
		whole := [4]page.Norm_Pt{{0, 0}, {10000, 0}, {10000, 10000}, {0, 10000}}
		sel, ok, sres := page.select_lasso(lease.layer, nil, whole[:], page.Lasso_Ctx{})
		testing.expect(t, ok && sres == .None)
		testing.expect(t, !strings.contains(sel.text, "hidden") && !strings.contains(sel.text, "Gone"), "hidden text is not selected")
		testing.expect(t, strings.contains(sel.text, "Alpha beta continues here."), "visible lines are selected")
		page.selection_destroy(&sel)
		page.text_layer_lease_release(&lease)
		close(&s)
		delete(data)
	}
}
