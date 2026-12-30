#+test
package markup

// Regressions for behaviour matched to the pinned jotdown observations, with
// neighbouring negative cases. Expected values are written by hand.

import "base:runtime"
import "core:strings"
import "core:testing"

@(private = "file")
expect_brief :: proc(t: ^testing.T, src, want: string, targets := 0, loc := #caller_location) {
	d, ok := must_parse(t, src, loc = loc)
	if !ok {
		return
	}
	defer destroy(&d)
	testing.expect_value(t, brief(&d), want, loc = loc)
	testing.expect_value(t, len(image_targets(&d)), targets, loc = loc)
	for b in blocks(&d) {
		joined_runs(t, b, loc)
	}
}

@(test)
parity_typed_div_closes_at_its_own_fence_length :: proc(t: ^testing.T) {
	{
		d, ok := must_parse(t, "::: tex\n::: latex\n日\n:::\n:::\n\n![v](v.png)\n")
		if ok {
			defer destroy(&d)
			testing.expect_value(t, brief(&d), "T@0:::: latex\\n日|I@6:v")
			rs := requests(&d)
			if testing.expect_value(t, len(rs), 1) {
				testing.expect_value(t, rs[0].text, "::: latex\n日\n")
			}
		}
	}
	// A shorter inner closer is body of a longer outer div.
	expect_brief(t, ":::: typ\n::: a\nx\n:::\n::::\ny", "T@0:::: a\\nx\\n:::|P@5:y")
	// A longer inner fence also closes the shorter typed div.
	expect_brief(t, "::: typ\n:::: a\nx\n::::\n:::\ny", "T@0::::: a\\nx|P@5:y")
	// A bare fence that closes nothing opens a div and shows nothing.
	expect_brief(t, "::: typ\n::: a\n:::\n\n:::\n", "T@0:::: a")
	expect_brief(t, "::: typ\n::: a\n:::\n:::x\n", "T@0:::: a|C@3::::x\\n")
	// Quoted regions follow the same rule.
	expect_brief(t, "> ::: typ\n> ::: a\n> :::\n> :::\n\nz", "T@0:::: a|P@5:z")
	// Unknown divs still pair nested openers with closers.
	expect_brief(t, "::: n\n::: a\n:::\n![h](h.png)\n:::\n", "C@0:::: n\\n::: a\\n:::\\n![h](h.png)\\n:::")
}

@(test)
parity_typed_div_orphans_are_bounded_and_adjacent :: proc(t: ^testing.T) {
	// One closer per unmatched opener is consumed, and no more.
	expect_brief(t, "::: typ\n::: a\n::: b\n:::\n:::\n:::\nz", "T@0:::: a\\n::: b|P@6:z")
	expect_brief(t, "::: typ\n::: a\n:::\n:::\n:::\n", "T@0:::: a")
	// The typed div has ended, so a following image is discovered.
	expect_brief(t, "::: typ\n::: a\nx\n:::\n![h](h.png)\n", "T@0:::: a\\nx|I@4:h", 1)
	// A closer outside the quote is not an orphan of the quoted region.
	expect_brief(t, "> ::: typ\n> ::: a\n> :::\n:::\n", "T@0:::: a")
	// A closer shorter than the typed opener leaves the region unclosed.
	expect_brief(t, ":::: typ\n:::\nx", "C@0::::: typ\\n:::\\nx")
}

@(test)
parity_quoted_typed_and_raw_regions_own_their_bytes :: proc(t: ^testing.T) {
	src := transmute([]u8)strings.clone("> ::: tex\n> ::: a\n> 日\n> :::\n> :::\n\n> ``` =html\n> é\n> ```\n", context.temp_allocator)
	d, ok := must_parse(t, string(src))
	if !ok {
		return
	}
	defer destroy(&d)
	for &c in src {
		c = '#'
	}
	testing.expect_value(t, brief(&d), "T@0:::: a\\n日|C@6:é")
	rs := requests(&d)
	if testing.expect_value(t, len(rs), 1) {
		testing.expect_value(t, rs[0].text, "::: a\n日\n")
	}
}

@(test)
parity_neighbouring_tables_references_and_raw_blocks :: proc(t: ^testing.T) {
	// A blank header cell still counts toward the delimiter row.
	testing.expect_value(t, styled(t, "| a |  |\n|---|---|\n"), "a:b|  |  :")
	// An undefined reference around an image keeps the image target.
	expect_brief(t, "[![a](i.png)][k]", "I@0:a", 1)
	// Only the final line ending of a raw block is dropped.
	expect_brief(t, "``` =html\n<b>\n\n```", "C@0:<b>\\n")
	expect_brief(t, "> ``` =html\r\n> <b>\r\n> ```\r\n", "C@0:<b>")
}

@(test)
parity_table_blank_cells :: proc(t: ^testing.T) {
	expect_brief(t, "| a |  |\n", "P@0:a  |  ")
	expect_brief(t, "| 日 |  |", "P@0:日  |  ")
	// No separator precedes the first text of a row.
	expect_brief(t, "|  | b |", "P@0:b")
	expect_brief(t, "|  |  |\nz", "P@1:z")
	// Adjacent pipes hold an empty cell. Unbounded rows stay literal.
	expect_brief(t, "| a ||", "P@0:a  |  ")
	expect_brief(t, "| a |  ", "P@0:a")
	expect_brief(t, "| a |  b", "P@0:| a |  b")
}

@(test)
parity_undefined_references_link_to_the_label :: proc(t: ^testing.T) {
	{
		src := [?]u8{'[', 'a', ']', '[', 'k', ']', ' ', 'z'}
		d, ok := must_parse(t, string(src[:]))
		if ok {
			defer destroy(&d)
			src = {}
			b := blocks(&d)[0]
			testing.expect_value(t, b.text, "a z")
			if testing.expect_value(t, len(b.runs), 2) {
				testing.expect(t, b.runs[0].linked)
				testing.expect_value(t, b.runs[0].href, "k")
				testing.expect_value(t, b.runs[0].text, Span{0, 1})
				testing.expect(t, !b.runs[1].linked)
			}
		}
	}
	{
		d, ok := must_parse(t, "[日本][キー]")
		if ok {
			defer destroy(&d)
			testing.expect_value(t, blocks(&d)[0].text, "日本")
			testing.expect_value(t, blocks(&d)[0].runs[0].href, "キー")
		}
	}
	// A definition, wherever it is, resolves the reference and shows nothing.
	expect_brief(t, "[r]: u\n\n[a][r]", "P@2:a")
	expect_brief(t, "[a][r]\n\n> [r]: u", "P@0:a")
	expect_brief(t, "[a][r]\n\n- [r]: u", "P@0:a")
	// Undefined images and collapsed references use the label.
	expect_brief(t, "![a][m]", "I@0:a", 1)
	expect_brief(t, "[a][]", "P@0:a")
	// Separated and malformed references stay literal.
	expect_brief(t, "[a] [b]", "P@0:[a] [b]")
	expect_brief(t, "[a][b", "P@0:[a][b")
	expect_brief(t, "[a][[b]", "P@0:[a][[b]")
	// Brackets inside a label balance.
	expect_brief(t, "[a][[b]]", "P@0:a")
}

@(private = "file")
references_fn :: proc(a: runtime.Allocator) -> Error {
	d, err := parse("[a][x] [b][y]\n\n[y]: u\n[z]: v\n", a)
	destroy(&d)
	return err
}

@(test)
parity_references_survive_every_allocation_failure :: proc(t: ^testing.T) {
	testing.expect(t, sweep(t, "references", references_fn) > 0)
}

@(test)
parity_raw_blocks_drop_the_final_line_ending :: proc(t: ^testing.T) {
	expect_brief(t, "``` =html\n<b>\n```\n", "C@0:<b>")
	expect_brief(t, "``` =html\r\n<b>\r\n```\r\n", "C@0:<b>")
	expect_brief(t, "```=html\n日\n\ny\n```", "C@0:日\\n\\ny")
	expect_brief(t, "> ``` =html\n> <b>\n> ```", "C@0:<b>")
	expect_brief(t, "``` =html\n```", "C@0:")
	// Ordinary and unclosed fences keep their line endings.
	expect_brief(t, "``` html\n<b>\n```", "C@0:<b>\\n")
	expect_brief(t, "``` =html\n<b>\n", "C@0:``` =html\\n<b>\\n")
}

@(private = "file")
expect_markers :: proc(t: ^testing.T, src: string, want: []string, loc := #caller_location) {
	owned := transmute([]u8)strings.clone(src, context.temp_allocator)
	d, ok := must_parse(t, string(owned), loc = loc)
	if !ok {
		return
	}
	defer destroy(&d)
	for &c in owned {
		c = '#'
	}
	bs := blocks(&d)
	if !testing.expect_value(t, len(bs), len(want), loc = loc) {
		return
	}
	for b, i in bs {
		testing.expect_value(t, b.kind, Kind.List_Item, loc = loc)
		testing.expect_value(t, b.marker, want[i], loc = loc)
		joined_runs(t, b, loc)
	}
}

@(test)
parity_alphabetic_lists_are_numbered_from_their_letter :: proc(t: ^testing.T) {
	expect_markers(t, "a. b\n", {"1."})
	// Roman numeral letters continue an alphabetic list.
	expect_markers(t, "b. x\nc. y\nd. z", {"2.", "3.", "4."})
	expect_markers(t, "h) 日\n\ni) é", {"8.", "9."})
	expect_markers(t, "Y. x\nZ. y", {"25.", "26."})
	expect_markers(t, "> e. x\n> f. y", {"5.", "6."})
	// Case and delimiter separate the families.
	expect_markers(t, "a. x\n\nB. y\n\ne) z", {"1.", "2.", "5."})
	expect_markers(t, "a. x\n\n   b. y\n\nb. z", {"1.", "2.", "2."})
}

@(test)
parity_alphabetic_list_families_restart_numbering :: proc(t: ^testing.T) {
	// The second number differs from the running count in each pair, so a
	// merged family would be visible.
	expect_markers(t, "e. x\n\nb) y", {"5.", "2."})
	expect_markers(t, "e. x\n\nB. y", {"5.", "2."})
	expect_markers(t, "7. x\n\nb. y", {"7.", "2."})
	expect_markers(t, "e. x\n\n- y\n\nb. z", {"5.", "•", "2."})
	// An uppercase roman numeral letter continues an alphabetic list.
	expect_markers(t, "H. x\nI. y", {"8.", "9."})
	// A blank line closes open text, so a list can follow a paragraph.
	expect_brief(t, "text\n\nb. x", "P@0:text|L@2:x")
}

@(test)
parity_alphabetic_marker_near_misses_stay_text :: proc(t: ^testing.T) {
	// A single roman numeral letter opens a list with its roman value.
	expect_markers(t, "i. x", {"1."})
	expect_markers(t, "v) x", {"5."})
	expect_markers(t, "X. x", {"10."})
	expect_markers(t, "l. x", {"50."})
	expect_markers(t, "c. x", {"100."})
	expect_markers(t, "D. x", {"500."})
	expect_markers(t, "m. x", {"1000."})
	expect_brief(t, "ab. x", "P@0:ab. x")
	expect_brief(t, "é. x", "P@0:é. x")
	expect_brief(t, "a.x", "P@0:a.x")
	expect_markers(t, "(a) x", {"1."})
	expect_brief(t, "\\a. x", "P@0:\\a. x")
	expect_brief(t, "b. ", "P@0:b. ")
	// An alphabetic marker does not interrupt open text or open a tight child
	// right of its item's marker.
	expect_brief(t, "text\nb. x", "P@0:text b. x")
	expect_brief(t, "- x\nb. y", "L@0:x|L@1:y")
	expect_brief(t, "a. x\n   b. y", "L@0:x b. y")
}

@(private = "file")
alphabetic_fn :: proc(a: runtime.Allocator) -> Error {
	d, err := parse("a. x\nb. y\n\n| h |\n|-|\n", a)
	destroy(&d)
	return err
}

@(test)
parity_alphabetic_lists_survive_every_allocation_failure :: proc(t: ^testing.T) {
	testing.expect(t, sweep(t, "alphabetic", alphabetic_fn) > 0)
}

@(test)
parity_short_table_separators :: proc(t: ^testing.T) {
	testing.expect_value(t, styled(t, "| a | b |\n|--|--|\n"), "a:b|  |  :|b:b")
	testing.expect_value(t, styled(t, "| 日 | é |\n|-| -- |\n"), "日:b|  |  :|é:b")
	expect_brief(t, "> | a |\n> |-|\n\nc", "P@0:a|P@3:c")
	// Alignment colons are part of a separator. The cell count may differ. Other bytes
	// and blank cells are not separators. styled puts nothing between the runs of different blocks.
	testing.expect_value(t, styled(t, "| a | b |\n|--|"), "a:b|  |  :|b:b")
	testing.expect_value(t, styled(t, "| a |\n|-x|"), "a:-x:")
	testing.expect_value(t, styled(t, "| a |\n|  |"), "a:")
	testing.expect_value(t, styled(t, "| a |\n|:-:|"), "a:b")
	testing.expect_value(t, styled(t, "| a |\n> |-|"), "a:")
}

@(test)
parity_balanced_destinations_keep_their_parentheses :: proc(t: ^testing.T) {
	for c in ([][2]string{{"[a](u(v)w)\n", "u(v)w"}, {"[a](u\\)w)\n", "u)w"}, {"[a](u)\n", "u"}}) {
		d, ok := must_parse(t, c[0])
		if !ok {
			continue
		}
		b := blocks(&d)[0]
		testing.expect_value(t, b.text, "a")
		if testing.expect_value(t, len(b.runs), 1) {
			testing.expect(t, b.runs[0].linked)
			testing.expect_value(t, b.runs[0].href, c[1])
		}
		destroy(&d)
	}
}
