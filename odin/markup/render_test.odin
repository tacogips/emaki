#+test
package markup

// ProviderOwnership and FailEveryAllocation: the typed renderer boundary
// (routes, caps, validation, deep copies) and allocator failure sweeps.

import "base:runtime"
import "core:strings"
import "core:testing"

render_status :: proc(t: ^testing.T, d: ^Document, idx: int, prov: Provider, loc := #caller_location) -> (st: Status, text: string, npages: int) {
	r, err := render(d, idx, prov, context.allocator)
	testing.expect_value(t, err, Error.None, loc = loc)
	rep := view(&r)
	st, npages = rep.status, len(rep.pages)
	text = strings.clone(rep.text, context.temp_allocator)
	result_destroy(&r)
	return
}

ONE_PAGE: [1]Page

// A one-page reply slice backed by package storage, valid for the whole test run.
one_page :: proc() -> []Page {
	ONE_PAGE[0] = Page {
		png    = PNG_OK[:],
		width  = 4,
		height = 4,
	}
	return ONE_PAGE[:]
}

@(test)
bad_index_fails_before_any_callback :: proc(t: ^testing.T) {
	d, ok := must_parse(t, "$`x`")
	if !ok {
		return
	}
	defer destroy(&d)
	probe := Probe {
		reply = Reply{status = .Text, text = "z"},
	}
	prov := Provider {
		data        = &probe,
		inline_math = probe_inline,
		typeset     = probe_typeset,
	}
	for idx in ([?]int{-1, 1, 5, -100}) {
		r, err := render(&d, idx, prov, context.allocator)
		testing.expect_value(t, err, Error.Bad_Index)
		testing.expect(t, r.storage == nil)
	}
	testing.expect_value(t, probe.calls_inline + probe.calls_typeset, 0)
}

@(test)
routes_select_exactly_one_provider_procedure :: proc(t: ^testing.T) {
	inline_doc, ok := must_parse(t, "$`x`")
	if !ok {
		return
	}
	defer destroy(&inline_doc)
	display_doc, ok2 := must_parse(t, "$$`x`")
	if !ok2 {
		return
	}
	defer destroy(&display_doc)
	typst_doc, ok3 := must_parse(t, "x", .Typst)
	if !ok3 {
		return
	}
	defer destroy(&typst_doc)
	{
		// inline math prefers inline_math when both are set
		probe := Probe {
			reply = Reply{status = .Text, text = "T"},
		}
		st, text, _ := render_status(t, &inline_doc, 0, Provider{data = &probe, inline_math = probe_inline, typeset = probe_typeset})
		testing.expect_value(t, st, Status.Text)
		testing.expect_value(t, text, "T")
		testing.expect_value(t, probe.calls_inline, 1)
		testing.expect_value(t, probe.calls_typeset, 0)
		testing.expect_value(t, probe.last_req, requests(&inline_doc)[0])
		testing.expect_value(t, probe.last_body, "x")
	}
	{
		// only typeset: inline math goes there and may only return pages
		probe := Probe {
			reply = Reply{status = .Text, text = "T"},
		}
		st, text, _ := render_status(t, &inline_doc, 0, Provider{data = &probe, typeset = probe_typeset})
		testing.expect_value(t, st, Status.Invalid_Result)
		testing.expect_value(t, text, "x")
		testing.expect_value(t, probe.calls_typeset, 1)
		probe.reply = Reply {
			status = .Pages,
			pages  = one_page(),
		}
		st2, _, n2 := render_status(t, &inline_doc, 0, Provider{data = &probe, typeset = probe_typeset})
		testing.expect_value(t, st2, Status.Pages)
		testing.expect_value(t, n2, 1)
	}
	{
		// display math and typst never use inline_math
		probe := Probe {
			reply = Reply{status = .Pages, pages = one_page()},
		}
		st, _, _ := render_status(t, &display_doc, 0, Provider{data = &probe, inline_math = probe_inline, typeset = probe_typeset})
		testing.expect_value(t, st, Status.Pages)
		testing.expect_value(t, probe.calls_inline, 0)
		testing.expect_value(t, probe.calls_typeset, 1)
		st2, text2, _ := render_status(t, &typst_doc, 0, Provider{data = &probe, inline_math = probe_inline})
		testing.expect_value(t, st2, Status.Unsupported)
		testing.expect_value(t, text2, "x")
		testing.expect_value(t, probe.calls_inline, 0)
	}
	{
		// a rejection never triggers a second provider
		probe := Probe {
			reply = Reply{status = .Rejected},
		}
		st, text, _ := render_status(t, &inline_doc, 0, Provider{data = &probe, inline_math = probe_inline, typeset = probe_typeset})
		testing.expect_value(t, st, Status.Rejected)
		testing.expect_value(t, text, "x")
		testing.expect_value(t, probe.calls_inline, 1)
		testing.expect_value(t, probe.calls_typeset, 0)
	}
	{
		st, text, _ := render_status(t, &inline_doc, 0, Provider{})
		testing.expect_value(t, st, Status.Unsupported)
		testing.expect_value(t, text, "x")
	}
}

@(test)
caps_come_before_blank_checks :: proc(t: ^testing.T) {
	probe := Probe {
		reply = Reply{status = .Text, text = "ok"},
	}
	prov := Provider {
		data        = &probe,
		inline_math = probe_inline,
	}
	{
		src := rep("$`a` ", 65)
		defer delete(src)
		d, ok := must_parse(t, src)
		if !ok {
			return
		}
		defer destroy(&d)
		testing.expect_value(t, len(requests(&d)), 65)
		st, _, _ := render_status(t, &d, 63, prov) // ordinal 64
		testing.expect_value(t, st, Status.Text)
		testing.expect_value(t, probe.calls_inline, 1)
		st2, text2, _ := render_status(t, &d, 64, prov) // ordinal 65
		testing.expect_value(t, st2, Status.Limited)
		testing.expect_value(t, text2, "a")
		testing.expect_value(t, probe.calls_inline, 1)
	}
	{
		// A blank body at ordinal 65 is Limited, at ordinal 1 it is Rejected.
		src := build("", "$`a` ", 64, "", 0, "$` `")
		defer delete(src)
		d, ok := must_parse(t, src)
		if !ok {
			return
		}
		defer destroy(&d)
		probe.calls_inline = 0
		st, text, _ := render_status(t, &d, 64, prov)
		testing.expect_value(t, st, Status.Limited)
		testing.expect_value(t, text, "$` `")
		testing.expect_value(t, probe.calls_inline, 0)
	}
	{
		d, ok := must_parse(t, "$` `")
		if !ok {
			return
		}
		defer destroy(&d)
		probe.calls_inline = 0
		st, text, _ := render_status(t, &d, 0, prov)
		testing.expect_value(t, st, Status.Rejected)
		testing.expect_value(t, text, "$` `")
		testing.expect_value(t, probe.calls_inline, 0)
	}
	{
		// raw body size caps: exact size reaches the provider, one more does not
		exact := rep("a", MAX_RENDER_BODY_BYTES)
		over := rep("a", MAX_RENDER_BODY_BYTES + 1)
		defer delete(exact)
		defer delete(over)
		probe.calls_inline = 0
		probe.reply = Reply {
			status = .Pages,
			pages  = one_page(),
		}
		pp := Provider {
			data    = &probe,
			typeset = probe_typeset,
		}
		d1, ok1 := must_parse(t, exact, .Typst)
		if ok1 {
			st, _, _ := render_status(t, &d1, 0, pp)
			testing.expect_value(t, st, Status.Pages)
			testing.expect_value(t, probe.calls_typeset, 1)
			destroy(&d1)
		}
		d2, ok2 := must_parse(t, over, .Typst)
		if ok2 {
			st, text, _ := render_status(t, &d2, 0, pp)
			testing.expect_value(t, st, Status.Limited)
			testing.expect_value(t, len(text), MAX_RENDER_BODY_BYTES + 1)
			testing.expect_value(t, probe.calls_typeset, 1)
			destroy(&d2)
		}
		// U+3000 is content, so the provider is called.
		d3, ok3 := must_parse(t, "　", .Typst)
		if ok3 {
			st, _, _ := render_status(t, &d3, 0, pp)
			testing.expect_value(t, st, Status.Pages)
			testing.expect_value(t, probe.calls_typeset, 2)
			destroy(&d3)
		}
	}
}

@(test)
text_replies_are_validated :: proc(t: ^testing.T) {
	d, ok := must_parse(t, "$`x`")
	if !ok {
		return
	}
	defer destroy(&d)
	long_ok := rep("a", MAX_RENDER_TEXT_BYTES)
	long_bad := rep("a", MAX_RENDER_TEXT_BYTES + 1)
	defer delete(long_ok)
	defer delete(long_bad)
	pages := one_page()
	cases := [?]struct {
		reply: Reply,
		want:  Status,
		text:  string,
	} {
		{Reply{status = .Text, text = "ok"}, .Text, "ok"},
		{Reply{status = .Text, text = "  \t\r\n"}, .Invalid_Result, "x"},
		{Reply{status = .Text, text = "\xff"}, .Invalid_Result, "x"},
		{Reply{}, .Invalid_Result, "x"}, // the zero reply has no payload
		{Reply{status = .Text, text = long_ok}, .Text, long_ok},
		{Reply{status = .Text, text = long_bad}, .Invalid_Result, "x"},
		{Reply{status = .Text, text = "ok", pages = pages}, .Invalid_Result, "x"},
		{Reply{status = .Pages, pages = pages}, .Invalid_Result, "x"},
		{Reply{status = .Unsupported, text = "ignored", pages = pages}, .Unsupported, "x"},
		{Reply{status = .Rejected, text = "ignored"}, .Rejected, "x"},
		{Reply{status = .Invalid_Result}, .Invalid_Result, "x"},
		{Reply{status = .Limited}, .Invalid_Result, "x"},
		{Reply{status = .Text, text = "　"}, .Text, "　"},
	}
	for c in cases {
		probe := Probe {
			reply = c.reply,
		}
		st, text, np := render_status(t, &d, 0, Provider{data = &probe, inline_math = probe_inline})
		testing.expect_value(t, st, c.want)
		testing.expect_value(t, text, c.text)
		testing.expect_value(t, np, 0)
		testing.expect_value(t, probe.calls_inline, 1)
	}
}

make_pages :: proc(n: int, w, h: u32) -> []Page {
	out := make([]Page, n)
	for i in 0 ..< n {
		out[i] = Page{png = PNG_OK[:], width = w, height = h}
	}
	return out
}

@(test)
page_replies_are_validated :: proc(t: ^testing.T) {
	d, ok := must_parse(t, "x", .Typst)
	if !ok {
		return
	}
	defer destroy(&d)
	big := make([]u8, MAX_RENDER_PNG_BYTES + 1)
	defer delete(big)
	copy(big, PNG_OK[:])
	half := make([]u8, MAX_RENDER_PNG_BYTES / 2 + 1)
	defer delete(half)
	copy(half, PNG_OK[:])
	bad_sig := [?]u8{0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0B, 'p'}
	only_sig := [?]u8{0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A}
	p32 := make_pages(32, 1, 1)
	p33 := make_pages(33, 1, 1)
	defer delete(p32)
	defer delete(p33)
	max_u32 := max(u32)
	cases := [?]struct {
		name:  string,
		pages: []Page,
		want:  Status,
	} {
		{"one", {{png = PNG_OK[:], width = 1, height = 1}}, .Pages},
		{"empty", {}, .Invalid_Result},
		{"32 pages", p32, .Pages},
		{"33 pages", p33, .Invalid_Result},
		{"zero width", {{png = PNG_OK[:], width = 0, height = 1}}, .Invalid_Result},
		{"zero height", {{png = PNG_OK[:], width = 1, height = 0}}, .Invalid_Result},
		{"u32 max", {{png = PNG_OK[:], width = max_u32, height = 1}}, .Invalid_Result},
		{"8192 wide", {{png = PNG_OK[:], width = 8192, height = 1}}, .Pages},
		{"8193 wide", {{png = PNG_OK[:], width = 8193, height = 1}}, .Invalid_Result},
		{"exactly 16M pixels", {{png = PNG_OK[:], width = 4000, height = 4000}}, .Pages},
		{"16M pixels plus one", {{png = PNG_OK[:], width = 4000, height = 4000}, {png = PNG_OK[:], width = 1, height = 1}}, .Invalid_Result},
		{"two pages exactly 16M", {{png = PNG_OK[:], width = 4000, height = 2000}, {png = PNG_OK[:], width = 4000, height = 2000}}, .Pages},
		{"over 16M in one page", {{png = PNG_OK[:], width = 4001, height = 4000}}, .Invalid_Result},
		{"bad signature", {{png = bad_sig[:], width = 1, height = 1}}, .Invalid_Result},
		{"signature only", {{png = only_sig[:], width = 1, height = 1}}, .Invalid_Result},
		{"second page malformed", {{png = PNG_OK[:], width = 1, height = 1}, {png = bad_sig[:], width = 1, height = 1}}, .Invalid_Result},
		{"one page over the byte cap", {{png = big, width = 1, height = 1}}, .Invalid_Result},
		{"two halves over the byte cap", {{png = half, width = 1, height = 1}, {png = half, width = 1, height = 1}}, .Invalid_Result},
	}
	for c in cases {
		probe := Probe {
			reply = Reply{status = .Pages, pages = c.pages},
		}
		st, text, np := render_status(t, &d, 0, Provider{data = &probe, typeset = probe_typeset})
		testing.expect_value(t, st, c.want)
		if c.want == .Pages {
			testing.expect_value(t, np, len(c.pages))
			testing.expect_value(t, text, "")
		} else {
			testing.expect_value(t, np, 0)
			testing.expect_value(t, text, "x")
		}
	}
	// Text from the page route is invalid, and a valid page set with text is mixed.
	probe := Probe {
		reply = Reply{status = .Pages, text = "t", pages = one_page()},
	}
	st, _, _ := render_status(t, &d, 0, Provider{data = &probe, typeset = probe_typeset})
	testing.expect_value(t, st, Status.Invalid_Result)
}

@(test)
results_own_their_bytes_and_outlive_documents :: proc(t: ^testing.T) {
	for order in 0 ..< 2 {
		d, ok := must_parse(t, "a\n\n$`q`\n\n::: typst\nz\n:::\n")
		if !ok {
			return
		}
		buf := make([]u8, 10)
		copy(buf, PNG_OK[:])
		buf[9] = 'Q'
		txt := strings.clone("formula")
		probe := Probe {
			reply = Reply{status = .Pages, pages = []Page{{png = buf, width = 3, height = 2}}},
		}
		r, err := render(&d, 1, Provider{data = &probe, typeset = probe_typeset}, context.allocator)
		testing.expect_value(t, err, Error.None)
		probe.reply = Reply {
			status = .Text,
			text   = txt,
		}
		rt, errt := render(&d, 0, Provider{data = &probe, inline_math = probe_inline}, context.allocator)
		testing.expect_value(t, errt, Error.None)
		// The provider's buffers are released and scribbled on immediately.
		buf[9] = 'X'
		for i in 0 ..< len(txt) {
			(transmute([]u8)txt)[i] = '!'
		}
		delete(buf)
		delete(txt)
		if order == 0 {
			destroy(&d)
		}
		rep := view(&r)
		if testing.expect_value(t, len(rep.pages), 1) {
			testing.expect_value(t, rep.pages[0].png[9], u8('Q'))
			testing.expect_value(t, rep.pages[0].width, u32(3))
			testing.expect_value(t, len(rep.pages[0].png), 10)
		}
		testing.expect_value(t, view(&rt).text, "formula")
		if order == 1 {
			destroy(&d)
		}
		result_destroy(&r)
		result_destroy(&rt)
		testing.expect(t, r.storage == nil && rt.storage == nil)
	}
}

// ---------------------------------------------------------------------------
// FailEveryAllocation

RICH_SRC :: "# T\n\n- a *b* [l](u)\n- c\n\n> q $`x`\n\n![i](p)\n\n::: typst\nz\n:::\n\n```text\nc\n```\n\n|h|h|\n|---|---|\n\n$$`d`\n\n[![a](s)](h) 'q' ...\n"

parse_fn :: proc(src: string, f: Format, a: runtime.Allocator) -> Error {
	d, err := parse(src, a, f)
	if err != .None {
		if d.storage != nil {
			return .Bad_Index
		}
		return err
	}
	destroy(&d)
	return .None
}

rich_fn :: proc(a: runtime.Allocator) -> Error {
	return parse_fn(RICH_SRC, .Djot, a)
}

typst_fn :: proc(a: runtime.Allocator) -> Error {
	return parse_fn("= T\n$ x $", .Typst, a)
}

latex_fn :: proc(a: runtime.Allocator) -> Error {
	return parse_fn("\\section{A}", .Latex, a)
}

empty_fn :: proc(a: runtime.Allocator) -> Error {
	return parse_fn("", .Djot, a)
}

blank_standalone_fn :: proc(a: runtime.Allocator) -> Error {
	return parse_fn(" \n", .Typst, a)
}

growth_fn :: proc(a: runtime.Allocator) -> Error {
	src := rep("- a *b* [l](u) ![i](p) $`m`\n", 150)
	defer delete(src)
	return parse_fn(src, .Djot, a)
}

depth_error_fn :: proc(a: runtime.Allocator) -> Error {
	// A hard error that is not an allocation failure must stay that error when
	// no allocation fails; the sweep only uses success paths, so check directly.
	return parse_fn("plain text\n\n> quote", .Djot, a)
}

@(test)
every_parse_allocation_failure_is_reported_and_clean :: proc(t: ^testing.T) {
	counts := [?]int {
		sweep(t, "rich", rich_fn),
		sweep(t, "typst", typst_fn),
		sweep(t, "latex", latex_fn),
		sweep(t, "empty", empty_fn),
		sweep(t, "blank standalone", blank_standalone_fn),
		sweep(t, "growth", growth_fn),
		sweep(t, "quote", depth_error_fn),
	}
	// The rich and growth documents exercise resizes, so they allocate more.
	testing.expect(t, counts[0] > counts[1])
	testing.expect(t, counts[5] > counts[0])
	for c in counts {
		testing.expect(t, c > 0)
	}
}

render_text_fn :: proc(a: runtime.Allocator) -> Error {
	d, err := parse("a $`x`", context.allocator)
	if err != .None {
		return err
	}
	defer destroy(&d)
	before := strings.clone(brief(&d), context.allocator)
	defer delete(before)
	probe := Probe {
		reply = Reply{status = .Text, text = "formula"},
	}
	r, rerr := render(&d, 0, Provider{data = &probe, inline_math = probe_inline}, a)
	// A failed render leaves the document intact and returns a zero result.
	if brief(&d) != before {
		return .Bad_Index
	}
	if rerr != .None {
		if r.storage != nil {
			return .Bad_Index
		}
		return rerr
	}
	if view(&r).text != "formula" {
		return .Bad_Index
	}
	result_destroy(&r)
	return .None
}

render_pages_fn :: proc(a: runtime.Allocator) -> Error {
	d, err := parse("x", context.allocator, .Typst)
	if err != .None {
		return err
	}
	defer destroy(&d)
	pages := make_pages(3, 5, 5)
	defer delete(pages)
	probe := Probe {
		reply = Reply{status = .Pages, pages = pages},
	}
	r, rerr := render(&d, 0, Provider{data = &probe, typeset = probe_typeset}, a)
	if rerr != .None {
		if r.storage != nil {
			return .Bad_Index
		}
		return rerr
	}
	if len(view(&r).pages) != 3 {
		return .Bad_Index
	}
	result_destroy(&r)
	return .None
}

render_fallback_fn :: proc(a: runtime.Allocator) -> Error {
	d, err := parse("x", context.allocator, .Typst)
	if err != .None {
		return err
	}
	defer destroy(&d)
	r, rerr := render(&d, 0, Provider{}, a)
	if rerr != .None {
		if r.storage != nil {
			return .Bad_Index
		}
		return rerr
	}
	if view(&r).status != .Unsupported || view(&r).text != "x" {
		return .Bad_Index
	}
	result_destroy(&r)
	return .None
}

@(test)
every_render_allocation_failure_is_reported_and_clean :: proc(t: ^testing.T) {
	testing.expect(t, sweep(t, "text", render_text_fn) > 0)
	testing.expect(t, sweep(t, "pages", render_pages_fn) > 0)
	testing.expect(t, sweep(t, "fallback", render_fallback_fn) > 0)
}

@(test)
zero_allocation_paths_never_allocate :: proc(t: ^testing.T) {
	f := Fail_Alloc {
		backing = context.allocator,
		fail_at = 1,
	}
	a := runtime.Allocator {
		procedure = fail_alloc_proc,
		data      = &f,
	}
	// Source limit, invalid limits, UTF-8 and bad index all fail before allocating.
	small := DEFAULT_LIMITS
	small.source_bytes = 1
	_, e1 := parse("ab", a, .Djot, small)
	testing.expect_value(t, e1, Error.Source_Limit)
	bad := DEFAULT_LIMITS
	bad.depth = -1
	_, e2 := parse("a", a, .Djot, bad)
	testing.expect_value(t, e2, Error.Invalid_Limits)
	_, e3 := parse("\xff", a)
	testing.expect_value(t, e3, Error.Invalid_UTF8)
	_, e4 := render(nil, 0, Provider{}, a)
	testing.expect_value(t, e4, Error.Bad_Index)
	testing.expect_value(t, f.count, 0)
	testing.expect(t, !f.failed)
}
