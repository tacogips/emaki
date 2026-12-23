#+test
package typeset

// Standalone document markup (document-grammar.md): exact emissions written by
// hand, rejections and bounds. No compiler or process is involved.

import "core:strings"
import "core:testing"
import m "../markup"

Doc_Case :: struct {
	source, want: string,
}

expect_docs :: proc(t: ^testing.T, cases: []Doc_Case) {
	for c in cases {
		expect_body(t, .Typst, c.source, c.want)
	}
}

// One paragraph: the expected runs and tokens without the paragraph break.
expect_paras :: proc(t: ^testing.T, cases: []Doc_Case) {
	for c in cases {
		want := strings.concatenate({c.want, "\n\n"})
		expect_body(t, .Typst, c.source, want)
		delete(want)
	}
}

doc_rejects :: proc(t: ^testing.T, sources: []string) {
	for src in sources {
		expect_reject(t, .Typst, src)
	}
}

@(test)
document_punctuation_maps_to_fixed_tokens :: proc(t: ^testing.T) {
	expect_paras(
		t,
		[]Doc_Case {
			{`say "hi" -- done`, `#"say ""#"hi""#" "–#" done"`},
			{`don't`, `#"don"'#"t"`},
			{`"a 'b' c"`, `"#"a "'#"b"'#" c""`},
			{`a " b`, `#"a ""#" b"`},
			{`"_x_"`, `"#emph[#"x"]"`},
			// each source quote stays on its own side of the span delimiters
			{`_"x"_`, `#emph["#"x""]`},
			{`"_x_`, `"#emph[#"x"]`},
			{`_x_"`, `#emph[#"x"]"`},
			{`""_x_""`, `""#emph[#"x"]""`},
			{`*"x"*`, `#strong["#"x""]`},
			{`é"ü"日`, `#"é""#"ü""#"日"`},
			{`“x” — …`, `#"“x” — …"`},
			{"a-b", `#"a-b"`},
			{"a--b", `#"a"–#"b"`},
			{"a---b", `#"a"—#"b"`},
			{"a----b", `#"a"—#"-b"`},
			{"a-----b", `#"a"—–#"b"`},
			{"a------b", `#"a"——#"b"`},
			{"--", "–"},
			// escapes protect exactly one byte
			{`\"x\"`, `#"\"x"#"\""`},
			{`\'x`, `#"'x"`},
			{`\--`, `#"--"`},
			{`\---`, `#"-"–`},
			{`\\"`, `#"\\""`},
			{`\\\"`, `#"\\"#"\""`},
			{`\- x`, `#"- x"`},
		},
	)
	// fragments keep the previous literal behaviour
	expect_body(t, .Typst_Fragment, `don't -- "x"`, "#\"don't -- \\\"x\\\"\"\n\n")
	expect_body(t, .Typst_Fragment, "- a // b\n+ c -- d", "#\"- a // b\" #\"+ c -- d\"\n\n")
	// text shaped like code stays inside its literal runs
	expect_paras(t, []Doc_Case{{`a"); read("p"); ("b`, `#"a""#"); read(""#"p""#"); (""#"b"`}})
}

@(test)
document_comments_are_validated_and_discarded :: proc(t: ^testing.T) {
	expect_paras(
		t,
		[]Doc_Case {
			{"a/*x*/b", `#"a"#"b"`},
			{"a /*x*/ b", `#"a "#" b"`},
			{"/*c*/ b", `#"b"`},
			{"a//x\nb", `#"a" #"b"`},
			{"a //x\nb", `#"a" #"b"`},
			{"a\n// c\nb", `#"a" #"b"`},
			{"a\n  /* c */\nb", `#"a" #"b"`},
			{"a/*\n\n*/b", `#"a"#"b"`},
			{"a/*1/*2*/1*/b", `#"a"#"b"`},
			{"a/* // \" $ # \\ */b", `#"a"#"b"`},
			{"a // /* not opened", `#"a"`},
			{`a /* #import "x" */ b`, `#"a "#" b"`},
			{"a /* 日本語 */", `#"a"`},
			// a comment never joins its neighbours into a new token
			{"-/*x*/-", `#"-"#"-"`},
			{"--/*x*/--", "––"},
			{`\//x`, `#"//x"`},
			{`\/\/ no`, `#"/"#"/ no"`},
			{`\/\* x \*\/`, `#"/"#"* x "#"*"#"/"`},
			{`\\// c`, `#"\\"`},
			{"/*c*/- x", `#"- x"`},
		},
	)
	expect_docs(t, []Doc_Case{{"a\n\n// c\n\nb", "#\"a\"\n\n#\"b\"\n\n"}, {"= T /* c */ // d\nx", "= #\"T\"\n#\"x\"\n\n"}})
	doc_rejects(
		t,
		[]string {
			"// only",
			"/* only */",
			"a */ b",
			"a /* b",
			"/* /* */ a",
			"a/*x*/#read(\"p\")",
			"a//x\n#read(\"p\")",
			"/*c*/ #read(\"p\")",
			"a /* c */ #read(\"p\")",
			"= /* c */",
			"= // c",
		},
	)
}

@(test)
document_urls_math_and_code_keep_their_context :: proc(t: ^testing.T) {
	expect_paras(
		t,
		[]Doc_Case {
			{"see https://a.org//x_y--z", `#"see https://a.org//x_y--z"`},
			{"http://a.org/*b*/c", `#"http://a.org/*b*/c"`},
			{"http://a.org/o'neil", `#"http://a.org/o'neil"`},
			{"https://a.org /* c */", `#"https://a.org"`},
			{"https://a.org//p // c", `#"https://a.org//p"`},
			{`"https://a.org"`, `"#"https://a.org""`},
			{`'https://a.org'`, `'#"https://a.org"'`},
			// quotes around prose do not shield a comment
			{`"a//b"`, `"#"a"`},
			{"x $a+b$ // c", `#"x "$a + b$`},
			{"#text(fill: blue)[a//b]", `#text(fill: blue)[#"a//b"]`},
			{"$ x^2 $ // note", "$ x^2 $"},
			{"$ x^2 $ /* a\nb */", "$ x^2 $"},
		},
	)
	doc_rejects(
		t,
		[]string {
			"https://a.org/#read(\"p\")",
			"https://a.org/$",
			"#pagebreak() // x",
			"#rect(width: 1pt, height: 1pt) /* x */",
			"a $x /* $ */",
			"$ a $ and $ b $",
		},
	)
}

@(test)
document_lists_are_typed_and_numbered :: proc(t: ^testing.T) {
	expect_docs(
		t,
		[]Doc_Case {
			{"- a\n- b", "- #\"a\"\n- #\"b\"\n"},
			{"+ a\n+ b", "1. #\"a\"\n2. #\"b\"\n"},
			{"5. a\n+ b\n- c\n+ d", "5. #\"a\"\n6. #\"b\"\n- #\"c\"\n1. #\"d\"\n"},
			{"+ a\n\n\n+ b", "1. #\"a\"\n\n2. #\"b\"\n"},
			{"intro\n- a\n\ntext\n\n+ b", "#\"intro\"\n- #\"a\"\n\n#\"text\"\n\n1. #\"b\"\n"},
			{"- a\n\nsecond", "- #\"a\"\n\n#\"second\"\n\n"},
			{"-\ta\n+ \t b", "- #\"a\"\n1. #\"b\"\n"},
			{"  - x  ", "- #\"x\"\n"},
			{"- a\r\n- b\r\n", "- #\"a\"\n- #\"b\"\n"},
			{"- a\n= H\n+ b\n#pagebreak()\n+ c", "- #\"a\"\n= #\"H\"\n1. #\"b\"\n#pagebreak()\n1. #\"c\"\n"},
			{"- a\n// c\n- b", "- #\"a\"\n- #\"b\"\n"},
			// display math ends an enumeration run
			{"+ a\n$ x^2 $\n+ b", "1. #\"a\"\n$ x^2 $\n\n1. #\"b\"\n"},
			{"- a /*x*/ // y", "- #\"a\"\n"},
			{"- a /*\n*/ b", "- #\"a \"#\" b\"\n"},
			{"- /*c*/ - x", "- #\"- x\"\n"},
			{"- -x", "- #\"-x\"\n"},
			{"- *a* $x$ \"q\"", "- #strong[#\"a\"]#\" \"$x$#\" \"\"#\"q\"\"\n"},
			{"4096. x", "4096. #\"x\"\n"},
			{"4095. a\n+ b", "4095. #\"a\"\n4096. #\"b\"\n"},
		},
	)
	// midline, negative and unspaced markers stay text
	expect_paras(
		t,
		[]Doc_Case {
			{"a - b + c 1. d", `#"a - b + c 1. d"`},
			{"-5", `#"-5"`},
			{"-x +y", `#"-x +y"`},
			{"1.5 m", `#"1.5 m"`},
			{"12", `#"12"`},
		},
	)
}

@(test)
document_item_and_continuation_errors_reject :: proc(t: ^testing.T) {
	doc_rejects(
		t,
		[]string {
			// markers alone, also at the end of input, and comment only bodies
			"-", "+", "1.", "- ", "a\n-", "a\n+\nb", "- /* c */", "- // c", "+ /* c */ // d",
			// nested blocks
			"- - x", "- + x", "- 1. x", "- = x", "- #rect(width: 1pt, height: 1pt)",
			// indentation
			"a\n  - x", "a\n\t+ x", "- a\n  - b", "- a\n  b", "- a\n\n  b", "- a\n  #rect(width: 1pt, height: 1pt)",
			// unindented continuation without a blank line
			"- a\nsecond", "+ a\nsecond", "3. a\nsecond", "- a\n// c\nsecond", "- a\n/* c */\nsecond", "- a\n/*c*/- b",
			// ordinals
			"0. x", "01. x", "4097. x", "99999999999999999999999999. x", "4096. a\n+ b",
			// spans never cross items
			"- *a\n- b*", "- _a",
		},
	)
}

@(test)
document_malformed_lines_and_encodings_reject :: proc(t: ^testing.T) {
	doc_rejects(
		t,
		[]string {
			"a\rb",
			"a\r\rb",
			"a/*\r*/b",
			"a //\r x",
			"a \xff",
			"a // \xff",
			"a /* \xc3 */",
			"a /* \x01 */",
			"a \xe2\x80",
			"- \xed\xa0",
			"a \xe2\x80\xae",
			"a $x",
			"a $$",
			"a\\",
			"a\\\nb",
			`a \q`,
			"*a",
			"a `#` b",
		},
	)
	expect_docs(t, []Doc_Case{{"a\r\nb\r\n\r\nc", "#\"a\" #\"b\"\n\n#\"c\"\n\n"}, {"a\n \t \nb", "#\"a\"\n\n#\"b\"\n\n"}})
}

@(test)
document_depth_token_and_emission_bounds_are_exact :: proc(t: ^testing.T) {
	nest :: proc(prefix, suffix: string, n: int) -> string {
		open := strings.repeat("/*", n)
		defer delete(open)
		close := strings.repeat("*/", n)
		defer delete(close)
		return strings.concatenate({prefix, open, close, suffix})
	}
	for n in ([]int{63, 64, 65}) {
		plain := nest("a", "b", n)
		testing.expect_value(t, fail_of(.Typst, plain), Fail.None if n <= 64 else Fail.Reject)
		delete(plain)
		// an open span shares the same bound
		spanned := nest("*a", "b*", n)
		testing.expect_value(t, fail_of(.Typst, spanned), Fail.None if n <= 63 else Fail.Reject)
		delete(spanned)
	}
	// punctuation tokens and the paragraph node share the node bound
	for n in ([]int{MAX_NODES - 1, MAX_NODES}) {
		quotes := strings.repeat("'", n)
		testing.expect_value(t, fail_of(.Typst, quotes), Fail.None if n < MAX_NODES else Fail.Reject)
		delete(quotes)
	}
	// one token and one paragraph node per block, never reset between lines
	for n in ([]int{MAX_NODES / 2, MAX_NODES / 2 + 1}) {
		blocks := strings.repeat("'\n\n", n)
		testing.expect_value(t, fail_of(.Typst, blocks), Fail.None if n == MAX_NODES / 2 else Fail.Reject)
		delete(blocks)
	}
	for n in ([]int{MAX_NODES, MAX_NODES + 1}) {
		items := strings.repeat("- a\n", n)
		testing.expect_value(t, fail_of(.Typst, items), Fail.None if n == MAX_NODES else Fail.Reject)
		delete(items)
	}
	// `#"a"`, the dash, `#"b"` and the paragraph break are 13 bytes
	for over in ([]int{0, 1}) {
		e: Emitter
		emitter_init(&e, context.allocator)
		filler := strings.repeat("x", MAX_EMIT - 13 + over)
		testing.expect(t, put(&e, filler))
		testing.expect_value(t, parse_typst(&e, "a--b", .Document), over == 0)
		testing.expect_value(t, e.fail, Fail.None if over == 0 else Fail.Reject)
		testing.expect(t, len(e.buf) <= MAX_EMIT)
		delete(filler)
		emitter_destroy(&e)
	}
}

@(test)
document_item_estimates_reserve_marker_and_gutter :: proc(t: ^testing.T) {
	plan :: proc(marker: string, chars: int) -> (Layout, bool) {
		body := strings.repeat("a", chars)
		defer delete(body)
		text := strings.concatenate({marker, body})
		defer delete(text)
		e: Emitter
		emitter_init(&e, context.allocator)
		defer emitter_destroy(&e)
		if !parse_body(&e, .Typst, text) {
			return {}, false
		}
		return plan_layout(&e, .Typst)
	}
	// marker, characters, page height: one line is 76 pt, two are 104 pt
	Row :: struct {
		marker: string,
		chars:  int,
		height: u64,
	}
	for row in ([]Row{{"", 21, 76}, {"- ", 20, 76}, {"- ", 21, 104}, {"+ ", 16, 76}, {"+ ", 17, 104}}) {
		l, ok := plan(row.marker, row.chars)
		testing.expect(t, ok && l.width_fixed && l.width_pt == FIXED_WIDTH_PT)
		testing.expectf(t, l.height_pt == row.height, "%q %d: height %d", row.marker, row.chars, l.height_pt)
	}
	avail, ok := usable_width(452, ENUM_GUTTER_PT)
	testing.expect(t, ok && avail == 332)
	_, ok = usable_width(ENUM_GUTTER_PT, ENUM_GUTTER_PT)
	testing.expect(t, !ok)
	lines, lok := wrap_lines(333, 332)
	testing.expect(t, lok && lines == 2)
	_, lok = wrap_lines(1, 0)
	testing.expect(t, !lok)
	// 60 body lines keep the auto height, 61 select the fixed one
	for n in ([]int{60, 61}) {
		list := strings.repeat("- a\n", n)
		defer delete(list)
		le: Emitter
		emitter_init(&le, context.allocator)
		defer emitter_destroy(&le)
		testing.expect(t, parse_body(&le, .Typst, trim_ws(list)))
		l, lfit := plan_layout(&le, .Typst)
		testing.expect(t, lfit && l.width_fixed && l.height_fixed == (n == 61))
		testing.expect_value(t, l.height_pt, u64(2908) if n == 60 else u64(FIXED_HEIGHT_PT))
	}
	// items beyond the page bound are refused before any launch
	items := strings.repeat("- a\n", 1000)
	defer delete(items)
	e: Emitter
	emitter_init(&e, context.allocator)
	defer emitter_destroy(&e)
	testing.expect(t, parse_body(&e, .Typst, trim_ws(items)))
	_, ok = plan_layout(&e, .Typst)
	testing.expect(t, !ok)
}

@(test)
document_translation_is_allocation_safe :: proc(t: ^testing.T) {
	source :: "= \"T\"\n- a -- b /* c */\n+ d $x^2$\n\ne https://a.org//f // g"
	cfg := Config{}
	probe: Frame
	frame_init(&probe, &cfg, context.allocator, Hooks{})
	pt, pfail := translate(&probe, .Typst, source)
	testing.expect_value(t, pfail, Fail.None)
	total := probe.budget.requests
	delete(pt.source, probe.a)
	frame_release(&probe)
	failed := 0
	for index in 0 ..< total {
		f: Frame
		frame_init(&f, &cfg, context.allocator, Hooks{})
		f.budget.fail_at = index
		f.budget.fail_count = 1
		tr, fail := translate(&f, .Typst, source)
		if fail == .None {
			delete(tr.source, f.a)
		} else {
			testing.expect_value(t, fail, Fail.Oom)
			failed += 1
		}
		frame_release(&f)
		testing.expect_value(t, f.budget.live, 0)
	}
	testing.expect(t, failed * 2 >= total, "most request indexes must fail the translation")
	// a rejected document leaves no partial source behind
	f: Frame
	frame_init(&f, &cfg, context.allocator, Hooks{})
	tr, fail := translate(&f, m.Syntax.Typst, "- a\nsecond")
	testing.expect_value(t, fail, Fail.Reject)
	testing.expect_value(t, len(tr.source), 0)
	frame_release(&f)
	testing.expect_value(t, f.budget.live, 0)
}
