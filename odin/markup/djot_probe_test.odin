#+test
package markup

// Paired probes from djot-differential.md. Every expected value is written by
// hand from the source bytes. They do not depend on the Rust observations.

import "core:strings"
import "core:testing"

Probe_Case :: struct {
	src, blocks: string,
	targets:     int,
}

check_probes :: proc(t: ^testing.T, cases: []Probe_Case, loc := #caller_location) {
	for c in cases {
		d, ok := must_parse(t, c.src, loc = loc)
		if !ok {
			continue
		}
		testing.expectf(t, brief(&d) == c.blocks, "%q gave %q, expected %q", c.src, brief(&d), c.blocks, loc = loc)
		testing.expectf(t, len(image_targets(&d)) == c.targets, "%q gave %d targets", c.src, len(image_targets(&d)), loc = loc)
		for b in blocks(&d) {
			joined_runs(t, b, loc)
		}
		destroy(&d)
	}
}

// "text:FLAGS" per run, joined by "|". L marks a linked run.
styled :: proc(t: ^testing.T, src: string) -> string {
	d, ok := must_parse(t, src)
	if !ok {
		return ""
	}
	defer destroy(&d)
	b := strings.builder_make(context.temp_allocator)
	for blk in blocks(&d) {
		for r, i in blk.runs {
			if i > 0 {
				strings.write_byte(&b, '|')
			}
			strings.write_string(&b, blk.text[r.text.lo:r.text.hi])
			strings.write_byte(&b, ':')
			if .Bold in r.style {strings.write_byte(&b, 'b')}
			if .Italic in r.style {strings.write_byte(&b, 'i')}
			if .Strike in r.style {strings.write_byte(&b, 's')}
			if .Code in r.style {strings.write_byte(&b, 'c')}
			if r.linked {strings.write_byte(&b, 'L')}
		}
	}
	return strings.to_string(b)
}

@(test)
probe_first_closer_wins_across_styles :: proc(t: ^testing.T) {
	testing.expect_value(t, styled(t, "*a _b* c_"), "a _b:b| c_:")
	testing.expect_value(t, styled(t, "_a *b_ c*"), "a *b:i| c*:")
	testing.expect_value(t, styled(t, "*a {-b* c-}"), "a {-b:b| c-}:")
	testing.expect_value(t, styled(t, "{-a *b-} c*"), "a *b:s| c*:")
	// Properly nested pairs keep every style and restore it in order.
	testing.expect_value(t, styled(t, "*a _b_ c* d"), "a :b|b:bi| c:b| d:")
	// Omitted closers stay literal.
	testing.expect_value(t, styled(t, "*a _b"), "*a _b:")
	// A bracket is a barrier for openers outside the label.
	testing.expect_value(t, styled(t, "*a [b* c](u)"), "*a :|b* c:L")
}

@(test)
probe_verbatim_padding :: proc(t: ^testing.T) {
	testing.expect_value(t, styled(t, "`` `a` ``"), "`a`:c")
	testing.expect_value(t, styled(t, "`` `a ``"), "`a :c")
	// Spaces away from a tick are content.
	testing.expect_value(t, styled(t, "` a `"), " a :c")
}

@(test)
probe_math_fallbacks_and_link_occurrences :: proc(t: ^testing.T) {
	testing.expect_value(t, styled(t, "日 $`é` 後"), "日 :|é:c| 後:")
	// A blank body keeps the authored construct.
	testing.expect_value(t, styled(t, "a $` ` b"), "a :|$` `:c| b:")
	// Equal destinations stay two link occurrences.
	testing.expect_value(t, styled(t, "[c](u)[d](u)"), "c:L|d:L")
	check_probes(t, {
		{"$$` `\n", "T@0:$$` `", 0},
		{"```typst\n\n```\n", "T@0:```typst\\n\\n```", 0},
	})
}

@(test)
probe_unclosed_regions :: proc(t: ^testing.T) {
	check_probes(t, {
		// A line without the quote prefix ends the quoted fence unclosed.
		{"> ```\n> ![h](h.png)\n![v](v.png)\n", "C@0:```\\n![h](h.png)|I@2:v", 1},
		{"::: typst\n![h](h.png)\n", "C@0:::: typst\\n![h](h.png)\\n", 0},
	})
}

@(test)
probe_opacity :: proc(t: ^testing.T) {
	check_probes(t, {
		{"::: typ\n![h](h.png)\n:::\n![v](v.png)\n", "T@0:![h](h.png)|I@3:v", 1},
		{"```\n![h](h.png)\n```\n![v](v.png)\n", "C@0:![h](h.png)\\n|I@3:v", 1},
		{"::: note\n![h](h.png)\n:::\n", "C@0:::: note\\n![h](h.png)\\n:::", 0},
		{"```Typst\nx\n```\n", "C@0:x\\n", 0},
		{"``` typstx\nx\n```\n", "C@0:x\\n", 0},
		{"```typst-math\nx\n```\n", "T@0:x", 0},
		{"```latex-math\nx\n```\n", "T@0:x", 0},
		{"```tex\nx\n```\n", "T@0:x", 0},
	})
}

@(test)
probe_unicode_lines_and_breaks :: proc(t: ^testing.T) {
	check_probes(t, {
		{"日e\u0301😀 ![i](i.png) 後\n", "P@0:日e\u0301😀 |I@0:i|P@0: 後", 1},
		{"a\nb", "P@0:a b", 0},
		{"a\r\nb\r\n", "P@0:a b", 0},
		{"a\\\nb", "P@0:a\\nb", 0},
		{"a\\\r\nb", "P@0:a\\nb", 0},
		{"a\r\n\r\nb", "P@0:a|P@2:b", 0},
	})
}

@(test)
probe_lists_tables_and_links :: proc(t: ^testing.T) {
	check_probes(t, {
		{"3. a\n4. b\n\nc", "L@0:a|L@1:b|P@3:c", 0},
		{"> - [x] a\n> - [ ] b", "L@0:a|L@1:b", 0},
		{"- [y] a", "L@0:[y] a", 0},
		{"a. b", "L@0:b", 0},
		{"| a | b |\n|---|---|\nc", "P@0:a  |  b|P@2:c", 0},
		{"| a | b |\n|--|--|", "P@0:a  |  b", 0},
		{"| a\\|b | `|` |", "P@0:a|b  |  |", 0},
		{"[a]()", "P@0:a", 0},
		{"[a](u(v)w)", "P@0:a", 0},
		{"[a](u(v", "P@0:[a](u(v", 0},
		{"[a][r]\n\n[r]: u", "P@0:[a][r]", 0},
	})
}

@(test)
probe_images_and_escapes :: proc(t: ^testing.T) {
	check_probes(t, {
		{"![](i.png) ![](i.png)", "I@0:|P@0: |I@0:", 2},
		{"[![a](i.png)](u)", "I@0:a", 1},
		{"![a](i.png){title=\"} x\"}", "I@0:a", 1},
		{"![a](i.png){title=", "I@0:a|P@0:{title=", 1},
		{"\\![a](u)", "P@0:!a", 0},
		{"\\\\![a](i.png)", "P@0:\\|I@0:a", 1},
		{"a\\ b...--c", "P@0:a\u00a0b…–c", 0},
	})
}
