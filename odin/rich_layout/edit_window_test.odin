#+build darwin
#+test
package rich_layout

import "core:math/rand"
import "core:slice"
import "core:strings"
import "core:testing"
import dec "../decor"
import h "../highlight"
import r "../rich"

@(test)
edit_window_named_cases :: proc(tt: ^testing.T) {
	old :: "bold word\nsecond\nthird\nfourth\nfifth\nsixth"
	w: Workspace
	if !testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None) {return}
	defer workspace_destroy(&w)
	p: Plan
	defer plan_destroy(&p)
	spans := [1]r.Rich_Span{{0, 4, true, r.Opt(bool){true, true}, {}, {}, {}, {}, {}, {}}}
	old_data := Content{text = old, spans = spans[:]}
	options := test_options()
	if !testing.expect_value(tt, build_with(&p, &w, old_data, options, nil, capture = true), Error.None) {return}
	cases := [?]struct{body: string, first, old_end, new_end: int}{
		{"boXld word\nsecond\nthird\nfourth\nfifth\nsixth", 0, 1, 1},
		{"boldX word\nsecond\nthird\nfourth\nfifth\nsixth", 0, 1, 1},
		{"bold wordsecond\nthird\nfourth\nfifth\nsixth", 0, 2, 1},
		{"bold\n word\nsecond\nthird\nfourth\nfifth\nsixth", 0, 1, 2},
		{"bold word\nsecond\nthird\nfourth\nfifth", 4, 6, 5},
	}
	for item in cases {
		win, ok := edit_window(&p.data, Content{text = item.body, spans = spans[:]}, options)
		if !testing.expect(tt, ok) {return}
		testing.expect_value(tt, [3]int{win.first, win.old_end, win.new_end}, [3]int{item.first, item.old_end, item.new_end})
	}
	spans[0].inclusive = false
	win, ok := edit_window(&p.data, Content{text = cases[1].body, spans = spans[:]}, options)
	testing.expect(tt, ok && win.first == 0 && win.old_end == 1)

	// A style change below the text edit extends the tail cut.
	lists := [3][]h.Line_Token{{}, {}, {{0, 1, "keyword"}}}
	with_tokens := options
	with_tokens.tokens = lists[:]
	win, ok = edit_window(&p.data, Content{text = cases[0].body}, with_tokens)
	testing.expect(tt, ok && win.old_end == 3)

	// The text joins two lines, with the retained format moving back one.
	fmts := [1]dec.Resolved_Line_Format{{line = 4, style = {weight = dec.Font_Weight.Bold}}}
	options.formats = fmts[:]
	if !testing.expect_value(tt, build_with(&p, &w, old_data, options, nil, capture = true), Error.None) {return}
	fmts[0].line = 3
	win, ok = edit_window(&p.data, Content{text = cases[2].body, spans = spans[:]}, options)
	testing.expect(tt, ok && win.old_end == 2 && win.new_end == 1)

	// A crossing range with a changed far end must reach the differing line.
	crossing := [1]r.Rich_Span{{from = 0, to = 22, bold = {true, true}}}
	old_data.spans = crossing[:]
	old_data.marked = {true, {5, 7}}
	options.formats = nil
	if !testing.expect_value(tt, build_with(&p, &w, old_data, options, nil, capture = true), Error.None) {return}
	crossing[0].to = 30
	win, ok = edit_window(&p.data, Content{text = cases[0].body, spans = crossing[:]}, options)
	testing.expect(tt, ok && win.old_end == 4)
	win, ok = edit_window(&p.data, Content{text = cases[0].body, marked = {true, {32, 34}}}, options)
	testing.expect(tt, ok && win.old_end == 5)
	win, ok = edit_window(&p.data, Content{text = "bold word\nsecond\nthird\nfourth\nfifth\nsixth!"}, options)
	testing.expect(tt, ok && win.first == 0) // retained span and IME composition disappear
	old_data.spans = nil
	if !testing.expect_value(tt, build_with(&p, &w, old_data, options, nil, capture = true), Error.None) {return}
	win, ok = edit_window(&p.data, Content{text = old + "!"}, options)
	testing.expect(tt, ok && win.first == 0) // retained IME alone widens the head
}

@(test)
edit_window_preserves_line_inputs_over_seeded_changes :: proc(tt: ^testing.T) {
	state := rand.create(184377)
	gen := rand.default_random_generator(&state)
	w: Workspace
	if !testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None) {return}
	defer workspace_destroy(&w)
	p: Plan
	defer plan_destroy(&p)
	compared := 0
	for body in ([?]string{"", "a\nbc\ndef\nx\n\nlast", "ab\ncd\nef\ngh\nijk\n", "abcd\nefgh\nijk\nlmn\nopq\nrst\nuvw"}) {
		spans := [?]r.Rich_Span{
			{from = 0, to = 6, bold = {true, true}},
			{from = 3, to = 7, highlight = {true, {1, 0, 0, 1}}},
			{from = 5, to = 10, italic = {true, true}},
		}
		marks := [?]dec.Mark{{0, 3, {}}, {2, 9, {weight = dec.Font_Weight.Bold}}}
		blocks := [?]r.Block_Entry{{line = 4, layout = {align = .Center}}}
		formats := [?]dec.Resolved_Line_Format{{line = 2, style = {weight = dec.Font_Weight.Bold}}}
		tokens := [3][]h.Line_Token{{}, {}, {{0, 1, "keyword"}}}
		options := test_options()
		options.marks, options.formats, options.tokens = marks[:], formats[:], tokens[:]
		data := Content{text = body, spans = spans[:], blocks = blocks[:]}
		if !testing.expect_value(tt, build_with(&p, &w, data, options, nil, capture = true), Error.None) {return}
		for trial in 0 ..< 600 {
			from := rand.int_max(len(body)+1, gen)
			to := min(len(body), from + rand.int_max(5, gen))
			inserts := [?]string{"", "x", "界", "😀\n", "\n", "x\n\ny"}
			replacement := inserts[rand.int_max(len(inserts), gen)]
			new, err := strings.concatenate({body[:from], replacement, body[to:]})
			if !testing.expect_value(tt, err, nil) {return}
			defer delete(new)
			if new == body {continue}
			next := data
			next.text = new
			if trial % 4 == 0 {next.spans = spans[1:]}
			if trial % 5 == 0 {next.blocks = nil}
			if trial % 7 == 0 {next.marked = {true, {uint(from), uint(from+len(replacement))}}}
			after := options
			if trial % 3 == 0 {after.tokens = nil}
			if trial % 6 == 0 {after.formats = nil}
			if trial % 8 == 0 {after.marks = marks[1:]}
			win, ok := edit_window(&p.data, next, after)
			if !testing.expectf(tt, ok, "short fixture trial %d", trial) {return}
			if !verify_edit_window(tt, win, data, next, options, after) {return}
			compared += 1
		}
	}
	testing.expect(tt, compared >= 2000)
}

// Walk both documents independently of the retained indexes. Compare every
// copied line's bytes and its style inputs in their original precedence order.
verify_edit_window :: proc(tt: ^testing.T, win: Edit_Window, old, new: Content, before, after: Options) -> bool {
	old_lines, oe := strings.split(old.text, "\n")
	if !testing.expect_value(tt, oe, nil) {return false}
	defer delete(old_lines)
	new_lines, ne := strings.split(new.text, "\n")
	if !testing.expect_value(tt, ne, nil) {return false}
	defer delete(new_lines)
	if !testing.expect_value(tt, win.lines, len(new_lines)-len(old_lines)) ||
	   !testing.expect_value(tt, win.units, edit_utf16_len(new.text)-edit_utf16_len(old.text)) ||
	   !testing.expect(tt, 0 <= win.first && win.first <= min(win.old_end, win.new_end) &&
			win.old_end <= len(old_lines) && win.new_end <= len(new_lines)) {return false}
	of, nf: uint
	for text, line in old_lines {
		if line == win.old_end {
			nf = uint(int(of) + win.bytes)
		}
		if line < win.first || line >= win.old_end {
			index := line + (win.lines if line >= win.old_end else 0)
			if !testing.expect(tt, index >= 0 && index < len(new_lines)) {return false}
			next := new_lines[index]
			a, b := R{of, of + uint(len(text))}, R{nf, nf + uint(len(next))}
			if !testing.expect_value(tt, text, next) ||
			   !testing.expect(tt, line_entries_equal(old.spans, new.spans, a, b)) ||
			   !testing.expect(tt, line_entries_equal(before.marks, after.marks, a, b)) ||
			   !testing.expect(tt, slice.equal(tokens_for(before.tokens, line), tokens_for(after.tokens, index))) ||
			   !testing.expect(tt, format_for(before.formats, line) == format_for(after.formats, index)) ||
			   !testing.expect(tt, block_for(old.blocks, line) == block_for(new.blocks, index)) ||
			   !testing.expect(tt, !mark_hits(old.marked, a) && !mark_hits(new.marked, b)) {return false}
			nf += uint(len(next) + 1)
		}
		of += uint(len(text) + 1)
	}
	return true
}

line_entries_equal :: proc(old, new: []$T, a, b: R) -> bool {
	j := 0
	for entry in old {
		if !entry_hits(entry.from, entry.to, a) {continue}
		for j < len(new) && !entry_hits(new[j].from, new[j].to, b) {j += 1}
		if j == len(new) {return false}
		first, second := entry, new[j]
		first.from, first.to = max(a.from, first.from) - a.from, min(a.to, first.to) - a.from
		second.from, second.to = max(b.from, second.from) - b.from, min(b.to, second.to) - b.from
		if first != second {return false}
		j += 1
	}
	for entry in new[j:] {
		if entry_hits(entry.from, entry.to, b) {return false}
	}
	return true
}

entry_hits :: proc(from, to: uint, line: R) -> bool {
	return from < to && from < line.to && line.from < to
}

mark_hits :: proc(mark: Opt_Range, line: R) -> bool {
	return mark.present && mark.value.from < line.to && mark.value.to > line.from
}

tokens_for :: proc(lines: [][]h.Line_Token, line: int) -> []h.Line_Token {
	return lines[line] if line < len(lines) else nil
}

format_for :: proc(values: []dec.Resolved_Line_Format, line: int) -> dec.Line_Format_Style {
	for value in values {if value.line == uint(line) {return value.style}}
	return {}
}

block_for :: proc(values: []r.Block_Entry, line: int) -> r.Block_Layout {
	for value in values {if value.line == uint(line) {return value.layout}}
	return {}
}
