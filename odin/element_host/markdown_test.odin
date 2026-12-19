#+test
package element_host

import "core:testing"
import dv "../document_view"
import "../rich"

// Markdown PDF directives become real rich block anchors. Positions are UTF-8 byte offsets in the
// converted text: each converted line is replaced by one U+FFFC (three bytes).

Md_Case :: struct {
	name:  string,
	input: string,
	text:  string, // expected converted text
	pos:   []uint, // expected anchor byte offsets
}

md_table := [?]Md_Case {
		{"lf", "a\n![[x.pdf#page=1]]\nz", "a\n￼\nz", {2}},
		{"crlf", "a\r\n![[x.pdf#page=1]]\r\nb", "a\r\n￼\r\nb", {3}},
		{"final line without ending", "![[x.pdf#page=1]]", "￼", {0}},
		{"adjacent", "![[a.pdf]]\n![[b.pdf]]", "￼\n￼", {0, 4}},
		{"final crlf", "![[a.PDF]]\r\n", "￼\r\n", {0}},
		{"spec example", "日\r\n![[a.pdf]]\n![[b.PDF#page=2]]", "日\r\n￼\n￼", {5, 9}},
		{"japanese", "日本語\n![[資料/ファイル.pdf#page=2]]\n終", "日本語\n￼\n終", {10}},
		{"crop before page", "![[a.pdf#crop=0,0,0.5,0.5&page=2]]", "￼", {0}},
		{"cropped book", "![[a.pdf#crop=0,0,1,0.5&pages=2-3]]", "\uFFFC", {0}},
		{"empty book crop", "![[a.pdf#pages=all&crop=0,0,0,1]]", "![[a.pdf#pages=all&crop=0,0,0,1]]", {}},
		{"book catalog", "![[a.pdf#pages=all&view=catalog]]", "￼", {0}},
		{"book range", "x\n![[a.pdf#pages=2-3]]\n", "x\n￼\n", {2}},
		{"mixed endings", "a\n![[a.pdf]]\r\nb\r\n![[b.pdf]]", "a\n￼\r\nb\r\n￼", {2, 10}},
		{"inline delimiters never toggle", "`\n![[a.pdf]]\n`", "`\n￼\n`", {2}},
		// fences
		{"closed backtick fence", "```\n![[a.pdf]]\n```\n![[b.pdf]]", "```\n![[a.pdf]]\n```\n￼", {19}},
		{"tilde fence", "~~~\n![[a.pdf]]\n~~~", "~~~\n![[a.pdf]]\n~~~", {}},
		{"unterminated fence", "```\n![[a.pdf]]", "```\n![[a.pdf]]", {}},
		{"longer fence is not closed by a shorter one", "````\n```\n![[a.pdf]]\n````\n![[b.pdf]]", "````\n```\n![[a.pdf]]\n````\n￼", {25}},
		{"same-line backtick span is not a fence", "```x``` y\n![[a.pdf]]", "```x``` y\n￼", {10}},
		{"backtick in info is not a fence", "``` a`b\n![[a.pdf]]", "``` a`b\n￼", {8}},
		{"tilde info may contain backticks", "~~~ a`b\n![[a.pdf]]\n~~~\n![[b.pdf]]", "~~~ a`b\n![[a.pdf]]\n~~~\n￼", {23}},
		{"closing fence with text stays open", "```\n``` x\n![[a.pdf]]", "```\n``` x\n![[a.pdf]]", {}},
		{"closing fence with trailing blanks", "```\nx\n```  \n![[a.pdf]]", "```\nx\n```  \n￼", {12}},
		{"other fence character does not close", "```\n~~~\n![[a.pdf]]", "```\n~~~\n![[a.pdf]]", {}},
		// literals
		{"pdf.bak", "![[a.pdf.bak]]", "![[a.pdf.bak]]", {}},
		{"suffix only in fragment", "![[a.txt#x.pdf]]", "![[a.txt#x.pdf]]", {}},
		{"unknown fragment", "![[a.pdf#bogus]]", "![[a.pdf#bogus]]", {}},
		{"uppercase fragment key", "![[a.pdf#PAGE=1]]", "![[a.pdf#PAGE=1]]", {}},
		{"page zero", "![[a.pdf#page=0]]", "![[a.pdf#page=0]]", {}},
		{"page overflow", "![[a.pdf#page=4294967296]]", "![[a.pdf#page=4294967296]]", {}},
		{"reversed range", "![[a.pdf#pages=2-1]]", "![[a.pdf#pages=2-1]]", {}},
		{"view alone", "![[a.pdf#view=reader]]", "![[a.pdf#view=reader]]", {}},
		{"duplicate parameter", "![[a.pdf#page=1&page=2]]", "![[a.pdf#page=1&page=2]]", {}},
		{"empty crop", "![[a.pdf#page=1&crop=0.5,0.5,0.5,0.9]]", "![[a.pdf#page=1&crop=0.5,0.5,0.5,0.9]]", {}},
		{"empty target", "![[]]", "![[]]", {}},
		{"empty fragment", "![[a.pdf#]]", "![[a.pdf#]]", {}},
		{"trailing text", "![[a.pdf]] tail", "![[a.pdf]] tail", {}},
		{"leading text", "x ![[a.pdf]]", "x ![[a.pdf]]", {}},
		{"two on a line", "![[a.pdf]] ![[b.pdf]]", "![[a.pdf]] ![[b.pdf]]", {}},
		{"inner bracket", "![[a[b.pdf]]", "![[a[b.pdf]]", {}},
		{"embedded delimiter", "![[a]]b.pdf]]", "![[a]]b.pdf]]", {}},
		{"embedded NUL", "![[a\x00.pdf]]", "![[a\x00.pdf]]", {}},
		{"stray CR", "![[a\r.pdf]]\n", "![[a\r.pdf]]\n", {}},
		{"literal U+FFFC acquires no key", "￼\n￼", "￼\n￼", {}},
		{"plain text", "# title\nbody `code` ```x```\n", "# title\nbody `code` ```x```\n", {}},
		{"empty", "", "", {}},
}

@(test)
markdown_cases_convert_exactly_the_directive_lines :: proc(t: ^testing.T) {
	for c in md_table {
		md: Markdown
		err := markdown_init(&md, c.input, context.allocator)
		testing.expect_value(t, err, Error.None)
		els := markdown_elements(&md)
		testing.expectf(t, len(els) == len(c.pos), "%s: %d anchors, want %d", c.name, len(els), len(c.pos))
		if len(els) == len(c.pos) {
			for e, i in els {
				testing.expectf(t, e.pos == c.pos[i], "%s: anchor %d at %d, want %d", c.name, i, e.pos, c.pos[i])
			}
		}
		got := rich.buffer_text(&md.buffer)
		testing.expectf(t, got == c.text, "%s: text %q, want %q", c.name, got, c.text)
		markdown_destroy(&md)
	}
}

@(test)
anchors_are_real_rich_blocks_with_the_right_kind_and_size :: proc(t: ^testing.T) {
	md: Markdown
	input := "![[a.pdf#page=1]]\n![[b.pdf]]\n![[c.pdf#pages=2-3&view=catalog]]\n![[資料/日本.pdf#page=2&crop=0,0,0.5,0.5]]"
	testing.expect_value(t, markdown_init(&md, input, context.allocator), Error.None)
	defer markdown_destroy(&md)
	els := markdown_elements(&md)
	testing.expect_value(t, len(els), 4)
	if len(els) != 4 {
		return
	}
	kinds := [4]string{"pdf-page", "pdf-book", "pdf-book", "pdf-page"}
	targets := [4]string{"a.pdf#page=1", "b.pdf", "c.pdf#pages=2-3&view=catalog", "資料/日本.pdf#page=2&crop=0,0,0.5,0.5"}
	for e, i in els {
		testing.expect_value(t, e.display, rich.Element_Display.Block)
		c, ok := e.media.(rich.Custom)
		testing.expect(t, ok)
		testing.expect_value(t, c.kind, kinds[i])
		testing.expect_value(t, c.payload, targets[i])
		testing.expect_value(t, e.metrics.width, f32(600))
		height: f32 = 420 if kinds[i] == "pdf-page" else 480
		testing.expect_value(t, e.metrics.height, height)
		testing.expect_value(t, e.metrics.ascent, height)
	}
	// ids are distinct and positions strictly increase
	for i in 1 ..< len(els) {
		testing.expect(t, els[i].pos > els[i - 1].pos)
		testing.expect(t, els[i].id != els[i - 1].id)
	}
}

@(test)
source_is_text_when_plain_and_rich_when_converted :: proc(t: ^testing.T) {
	plain: Markdown
	testing.expect_value(t, markdown_init(&plain, "just text ![[a.pdf]] inline", context.allocator), Error.None)
	defer markdown_destroy(&plain)
	src := markdown_source(&plain)
	ts, is_text := src.(dv.Text_Source)
	testing.expect(t, is_text)
	testing.expect_value(t, ts.text, "just text ![[a.pdf]] inline")
	// design.md: plain input is a Markdown text source (the highlight language is part of the contract)
	testing.expect(t, ts.language == .Markdown, "plain input must be a Markdown text source")
	conv: Markdown
	testing.expect_value(t, markdown_init(&conv, "a\n![[a.pdf]]\n", context.allocator), Error.None)
	defer markdown_destroy(&conv)
	src = markdown_source(&conv)
	rs, is_rich := src.(dv.Rich_Source)
	testing.expect(t, is_rich)
	testing.expect_value(t, rs.text, "a\n￼\n")
	testing.expect(t, rs.store == &conv.store)
}

@(test)
markdown_owner_lifecycle_and_input_errors :: proc(t: ^testing.T) {
	testing.expect_value(t, markdown_init(nil, "x", context.allocator), Error.Invalid)
	md: Markdown
	testing.expect_value(t, markdown_init(&md, "x", {}), Error.Invalid)
	testing.expect_value(t, markdown_init(&md, "\xff", context.allocator), Error.Invalid)
	testing.expect_value(t, markdown_init(&md, "a\xc3", context.allocator), Error.Invalid) // truncated sequence
	testing.expect(t, !md.ready && md.allocator.procedure == nil)
	testing.expect(t, markdown_source(&md) == nil)
	testing.expect(t, markdown_source(nil) == nil)
	testing.expect(t, markdown_elements(&md) == nil)
	testing.expect(t, markdown_elements(nil) == nil)
	markdown_destroy(nil)
	markdown_destroy(&md) // zero is a no-op
	testing.expect_value(t, markdown_init(&md, "![[a.pdf]]", context.allocator), Error.None)
	testing.expect_value(t, markdown_init(&md, "other", context.allocator), Error.In_Use)
	testing.expect_value(t, len(markdown_elements(&md)), 1) // the failed re-init changed nothing
	markdown_destroy(&md)
	markdown_destroy(&md)
	testing.expect(t, !md.ready)
	testing.expect_value(t, markdown_init(&md, "![[a.pdf]]\n![[b.pdf]]", context.allocator), Error.None)
	testing.expect_value(t, len(markdown_elements(&md)), 2)
	markdown_destroy(&md)
}

@(test)
reported_anchor_keys_round_trip_through_a_host :: proc(t: ^testing.T) {
	md: Markdown
	testing.expect_value(t, markdown_init(&md, "a\n![[a.pdf#page=1]]\n![[b.pdf]]\n", context.allocator), Error.None)
	defer markdown_destroy(&md)
	g: Rig
	rig_init(t, &g, "pdf-page", "pdf-book")
	defer rig_free(t, &g)
	keys := make([dynamic]Key, 0, 2, context.temp_allocator)
	for e in markdown_elements(&md) {
		if c, ok := e.media.(rich.Custom); ok {
			append(&keys, Key{e.id, c.kind, c.payload})
		}
	}
	testing.expect_value(t, len(keys), 2)
	testing.expect_value(t, report(&g.r, g.h, 1, keys[:]), Error.None)
	testing.expect_value(t, len(g.p.docs), 1)
	snap, _ := inspect(&g.r, g.h)
	testing.expect_value(t, snap.rows_len, 2)
	k0, _ := snapshot_row(snap, 0)
	testing.expect_value(t, k0.kind, "pdf-page")
	testing.expect_value(t, k0.payload, "a.pdf#page=1")
}
