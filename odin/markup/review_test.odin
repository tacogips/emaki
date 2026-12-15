#+test
package markup

// Cases added after review: opaque regions inside quotes, combined nesting
// bounds, block anchors around media and display-math splits, and the two
// split forms in every heading, list and quote context. Every expected value
// is counted by hand from the quoted fixture; see tests.md.

import "base:runtime"
import "core:testing"

// ---------------------------------------------------------------------------
// Opaque regions inside quotes

@(test)
quoted_typst_div_is_opaque_and_hides_images :: proc(t: ^testing.T) {
	// "> ::: typst\n" is 12 bytes, "> ![hidden](secret.png)\n" is 24 (to 36), "> :::" ends at 41.
	src := "> ::: typst\n> ![hidden](secret.png)\n> :::"
	d, ok := must_parse(t, src)
	if !ok {
		return
	}
	defer destroy(&d)
	testing.expect_value(t, len(image_targets(&d)), 0)
	bs := blocks(&d)
	if !testing.expect_value(t, len(bs), 1) {
		return
	}
	testing.expect_value(t, bs[0].kind, Kind.Typeset)
	testing.expect_value(t, bs[0].quote_depth, 1)
	testing.expect_value(t, bs[0].request, 0)
	testing.expect_value(t, bs[0].at, Anchor{{0, 41}, 0})
	testing.expect_value(t, bs[0].text, "![hidden](secret.png)")
	rs := requests(&d)
	if testing.expect_value(t, len(rs), 1) {
		testing.expect_value(t, rs[0].syntax, Syntax.Typst_Fragment)
		testing.expect_value(t, rs[0].placement, Placement.Block)
		testing.expect_value(t, rs[0].at, Anchor{{0, 41}, 0})
		testing.expect_value(t, rs[0].body, Span{14, 36})
		testing.expect_value(t, rs[0].text, "![hidden](secret.png)\n")
	}
}

@(test)
quoted_tilde_fence_is_inert_code :: proc(t: ^testing.T) {
	// "> ~~~\n" [0,6), "> ![](secret.png)\n" [6,24), "> ~~~" [24,29).
	d, ok := must_parse(t, "> ~~~\n> ![](secret.png)\n> ~~~")
	if !ok {
		return
	}
	defer destroy(&d)
	testing.expect_value(t, len(image_targets(&d)), 0)
	testing.expect_value(t, len(requests(&d)), 0)
	bs := blocks(&d)
	if !testing.expect_value(t, len(bs), 1) {
		return
	}
	testing.expect_value(t, bs[0].kind, Kind.Code)
	testing.expect_value(t, bs[0].quote_depth, 1)
	testing.expect_value(t, bs[0].at, Anchor{{0, 29}, 0})
	testing.expect_value(t, bs[0].text, "![](secret.png)\n")
	if testing.expect_value(t, len(bs[0].runs), 1) {
		testing.expect_value(t, bs[0].runs[0].at, Anchor{{8, 24}, 1})
	}
}

@(test)
quoted_typst_fence_makes_a_request_without_prefixes :: proc(t: ^testing.T) {
	// "> ```typst\n" [0,11), "> #rect()\n" [11,21), "> y\n" [21,25), "> ```" [25,30).
	src := "> ```typst\n> #rect()\n> y\n> ```\n"
	d, ok := must_parse(t, src)
	if !ok {
		return
	}
	defer destroy(&d)
	bs := blocks(&d)
	if !testing.expect_value(t, len(bs), 1) {
		return
	}
	testing.expect_value(t, bs[0].kind, Kind.Typeset)
	testing.expect_value(t, bs[0].quote_depth, 1)
	testing.expect_value(t, bs[0].at, Anchor{{0, 30}, 0})
	testing.expect_value(t, bs[0].text, "#rect()\ny")
	rs := requests(&d)
	if !testing.expect_value(t, len(rs), 1) {
		return
	}
	testing.expect_value(t, rs[0].syntax, Syntax.Typst_Fragment)
	// The raw span still holds the interior prefix; the cooked text does not.
	testing.expect_value(t, rs[0].body, Span{13, 25})
	testing.expect_value(t, src[rs[0].body.lo:rs[0].body.hi], "#rect()\n> y\n")
	testing.expect_value(t, rs[0].text, "#rect()\ny\n")
	testing.expect_value(t, bs[0].runs[0].at, Anchor{{13, 24}, 1})
	// The provider receives the cooked body.
	pr := Probe {
		reply = Reply{status = .Unsupported},
	}
	res, err := render(&d, 0, Provider{data = &pr, typeset = probe_typeset}, context.allocator)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, pr.calls_typeset, 1)
	testing.expect_value(t, pr.last_body, "#rect()\ny\n")
	result_destroy(&res)
}

@(test)
quoted_region_ends_when_the_quote_drops :: proc(t: ^testing.T) {
	// The fence opened in the quote never closes; the unquoted image after it is visible.
	d, ok := must_parse(t, "> ```\n> ![](h.png)\n![](v.png)\n")
	if !ok {
		return
	}
	defer destroy(&d)
	ts := image_targets(&d)
	if testing.expect_value(t, len(ts), 1) {
		testing.expect_value(t, ts[0], "v.png")
	}
	bs := blocks(&d)
	if !testing.expect_value(t, len(bs), 2) {
		return
	}
	testing.expect_value(t, bs[0].kind, Kind.Code)
	testing.expect_value(t, bs[0].quote_depth, 1)
	// "> ```\n" [0,6), "> ![](h.png)\n" [6,19): the region ends after the last payload byte, 18.
	testing.expect_value(t, bs[0].at, Anchor{{0, 18}, 0})
	testing.expect_value(t, bs[0].text, "```\n![](h.png)")
	testing.expect_value(t, bs[1].kind, Kind.Image)
	testing.expect_value(t, bs[1].quote_depth, 0)
	testing.expect_value(t, bs[1].at.line, 2)
}

@(test)
nested_quoted_unknown_div_is_one_code_block :: proc(t: ^testing.T) {
	// "> > ::: note\n" 13, "> > ![](h.png)\n" 15 (to 28), "> > :::" ends at 35.
	d, ok := must_parse(t, "> > ::: note\n> > ![](h.png)\n> > :::")
	if !ok {
		return
	}
	defer destroy(&d)
	testing.expect_value(t, len(image_targets(&d)), 0)
	testing.expect_value(t, len(requests(&d)), 0)
	bs := blocks(&d)
	if testing.expect_value(t, len(bs), 1) {
		testing.expect_value(t, bs[0].kind, Kind.Code)
		testing.expect_value(t, bs[0].quote_depth, 2)
		testing.expect_value(t, bs[0].at, Anchor{{0, 35}, 0})
		testing.expect_value(t, bs[0].text, "::: note\n![](h.png)\n:::")
	}
}

@(test)
quoted_opaque_regions_survive_every_allocation_failure :: proc(t: ^testing.T) {
	n := sweep(t, "quoted opaque", quoted_opaque_fn)
	testing.expect(t, n > 0)
}

quoted_opaque_fn :: proc(a: runtime.Allocator) -> Error {
	d, err := parse("> ```typst\n> a\n> ```\n\n> ::: n\n> b\n> :::\n\n> ```\n> tail\nafter", a)
	destroy(&d)
	return err
}

// ---------------------------------------------------------------------------
// Combined nesting depth

@(test)
combined_nesting_is_bounded_by_the_depth_limit :: proc(t: ^testing.T) {
	lim := proc(n: int) -> Limits {
		l := DEFAULT_LIMITS
		l.depth = n
		return l
	}
	// quote prefixes plus pending brackets
	expect_error(t, "> > [[", .Depth_Limit, .Djot, lim(2))
	expect_error(t, "> [[a", .Depth_Limit, .Djot, lim(2))
	expect_ok(t, "> [a", .Djot, lim(2))
	expect_ok(t, "> > a", .Djot, lim(2))
	// container plus image opener
	expect_error(t, "> > ![a]((x)){{k=\"v\"}}", .Depth_Limit, .Djot, lim(2))
	// list frame plus pending brackets
	expect_error(t, "- [[a", .Depth_Limit, .Djot, lim(2))
	expect_ok(t, "- [a", .Djot, lim(2))
	// quote plus destination parentheses: depth counts every open parenthesis
	expect_error(t, "> [a](((x)))", .Depth_Limit, .Djot, lim(3))
	expect_ok(t, "> [a]((x))", .Djot, lim(3))
	// quote plus attribute braces
	expect_error(t, "> ![a](x){{{k}}}", .Depth_Limit, .Djot, lim(3))
	d, ok := must_parse(t, "> ![a](x){{k}}", .Djot, lim(3))
	if ok {
		testing.expect_value(t, len(image_targets(&d)), 1)
		destroy(&d)
	}
	// fences count as one nesting level, also inside containers
	expect_error(t, "```\nx\n```\n", .Depth_Limit, .Djot, lim(0))
	expect_ok(t, "```\nx\n```\n", .Djot, lim(1))
	expect_error(t, "> ```\n> x\n> ```\n", .Depth_Limit, .Djot, lim(1))
	expect_ok(t, "> ```\n> x\n> ```\n", .Djot, lim(2))
	expect_error(t, "- a\n\n  ```\n  x\n  ```\n", .Depth_Limit, .Djot, lim(1))
	// an inert fence inside a div is one more level
	expect_ok(t, "::: a\n```\nx\n```\n:::\n", .Djot, lim(2))
	expect_error(t, "::: a\n```\nx\n```\n:::\n", .Depth_Limit, .Djot, lim(1))
	expect_error(t, "::: a\n::: b\n```\n```\n:::\n:::\n", .Depth_Limit, .Djot, lim(2))
	// a quoted div and its nested div
	expect_ok(t, "> ::: a\n> ::: b\n> :::\n> :::\n", .Djot, lim(3))
	expect_error(t, "> ::: a\n> ::: b\n> :::\n> :::\n", .Depth_Limit, .Djot, lim(2))
}

// ---------------------------------------------------------------------------
// Block anchors around media and display-math splits

@(test)
anchors_include_delimiters_next_to_a_split :: proc(t: ^testing.T) {
	// "[a](https://example.org)" is 3 + 21 = 24 bytes; the image is 6.
	{
		d, ok := must_parse(t, "[a](https://example.org)![](x)")
		if !ok {
			return
		}
		defer destroy(&d)
		bs := blocks(&d)
		if testing.expect_value(t, len(bs), 2) {
			testing.expect_value(t, bs[0].kind, Kind.Paragraph)
			testing.expect_value(t, bs[0].at.bytes, Span{0, 24})
			testing.expect_value(t, bs[1].kind, Kind.Image)
			testing.expect_value(t, bs[1].at.bytes, Span{24, 30})
		}
	}
	{
		d, ok := must_parse(t, "*a*![](x)")
		if !ok {
			return
		}
		defer destroy(&d)
		bs := blocks(&d)
		if testing.expect_value(t, len(bs), 2) {
			testing.expect_value(t, bs[0].at.bytes, Span{0, 3})
			testing.expect_value(t, bs[1].at.bytes, Span{3, 9})
		}
	}
	{
		d, ok := must_parse(t, "![](x)*bold*")
		if !ok {
			return
		}
		defer destroy(&d)
		bs := blocks(&d)
		if testing.expect_value(t, len(bs), 2) {
			testing.expect_value(t, bs[0].at.bytes, Span{0, 6})
			testing.expect_value(t, bs[1].kind, Kind.Paragraph)
			testing.expect_value(t, bs[1].at.bytes, Span{6, 12})
			testing.expect_value(t, bs[1].text, "bold")
		}
	}
	{
		// "[label]" is 7 and "(u)" is 3.
		d, ok := must_parse(t, "![](x)[label](u)")
		if !ok {
			return
		}
		defer destroy(&d)
		bs := blocks(&d)
		if testing.expect_value(t, len(bs), 2) {
			testing.expect_value(t, bs[1].at.bytes, Span{6, 16})
		}
	}
	{
		d, ok := must_parse(t, "_a_![](x)_b_")
		if !ok {
			return
		}
		defer destroy(&d)
		bs := blocks(&d)
		if testing.expect_value(t, len(bs), 3) {
			testing.expect_value(t, bs[0].at.bytes, Span{0, 3})
			testing.expect_value(t, bs[1].at.bytes, Span{3, 9})
			testing.expect_value(t, bs[2].at.bytes, Span{9, 12})
		}
	}
	{
		// Deletion delimiters next to display math: "{-a-}" is 5 bytes, "$$`z`" is 5.
		d, ok := must_parse(t, "{-a-}$$`z`{-b-}")
		if !ok {
			return
		}
		defer destroy(&d)
		bs := blocks(&d)
		if testing.expect_value(t, len(bs), 3) {
			testing.expect_value(t, bs[0].at.bytes, Span{0, 5})
			testing.expect_value(t, bs[1].kind, Kind.Typeset)
			testing.expect_value(t, bs[2].at.bytes, Span{10, 15})
		}
	}
}

// ---------------------------------------------------------------------------
// Both split forms in each heading, list and quote context

@(test)
split_forms_in_heading_list_and_quote_contexts :: proc(t: ^testing.T) {
	{
		d, ok := must_parse(t, "- a $$`z` b")
		if !ok {
			return
		}
		defer destroy(&d)
		testing.expect_value(t, brief(&d), "L@0:a |T@0:z|P@0: b")
		bs := blocks(&d)
		testing.expect_value(t, bs[0].marker, "•")
		testing.expect_value(t, bs[0].at.bytes.lo, 0)
		testing.expect_value(t, bs[1].request, 0)
		testing.expect_value(t, bs[1].depth, 0)
		testing.expect_value(t, bs[1].quote_depth, 0)
		testing.expect_value(t, bs[2].kind, Kind.Paragraph)
		testing.expect_value(t, bs[2].depth, 0)
		rs := requests(&d)
		if testing.expect_value(t, len(rs), 1) {
			testing.expect_value(t, rs[0].placement, Placement.Display)
			testing.expect_value(t, rs[0].body, Span{7, 8})
		}
	}
	{
		d, ok := must_parse(t, "> a $$`z` b")
		if !ok {
			return
		}
		defer destroy(&d)
		testing.expect_value(t, brief(&d), "Q@0:a |T@0:z|P@0: b")
		bs := blocks(&d)
		testing.expect_value(t, bs[0].quote_depth, 1)
		testing.expect_value(t, bs[0].at.bytes.lo, 0)
		testing.expect_value(t, bs[1].quote_depth, 1)
		testing.expect_value(t, bs[2].quote_depth, 1)
		rs := requests(&d)
		if testing.expect_value(t, len(rs), 1) {
			testing.expect_value(t, rs[0].body, Span{7, 8})
		}
	}
	{
		d, ok := must_parse(t, "> a ![](x) b")
		if !ok {
			return
		}
		defer destroy(&d)
		testing.expect_value(t, brief(&d), "Q@0:a |I@0:|P@0: b")
		bs := blocks(&d)
		testing.expect_value(t, bs[1].quote_depth, 1)
		testing.expect_value(t, bs[1].target, "x")
		testing.expect_value(t, bs[2].quote_depth, 1)
		testing.expect_value(t, bs[2].kind, Kind.Paragraph)
		testing.expect_value(t, len(image_targets(&d)), 1)
	}
	{
		d, ok := must_parse(t, "- a ![](x) b")
		if !ok {
			return
		}
		defer destroy(&d)
		testing.expect_value(t, brief(&d), "L@0:a |I@0:|P@0: b")
		testing.expect_value(t, blocks(&d)[0].marker, "•")
	}
}

// ---------------------------------------------------------------------------
// Budget order: an ordered marker is charged before it is copied

@(test)
ordered_marker_is_charged_before_allocation :: proc(t: ^testing.T) {
	l := DEFAULT_LIMITS
	l.cooked_bytes = 0
	f := Fail_Alloc {
		backing = context.allocator,
	}
	a := runtime.Allocator {
		procedure = fail_alloc_proc,
		data      = &f,
	}
	// With no cooked budget the marker "7." is refused as Output_Limit, never as an
	// allocation failure of its copy: only the owner, the retained source and the
	// parser scratch allocate before the refusal.
	d, err := parse("7. x", a, .Djot, l)
	testing.expect_value(t, err, Error.Output_Limit)
	destroy(&d)
	before := f.count
	f2 := Fail_Alloc {
		backing = context.allocator,
	}
	a2 := runtime.Allocator {
		procedure = fail_alloc_proc,
		data      = &f2,
	}
	d2, err2 := parse("7. x", a2)
	testing.expect_value(t, err2, Error.None)
	destroy(&d2)
	testing.expect(t, f2.count > before, "the successful parse also allocates the marker copy")
}
