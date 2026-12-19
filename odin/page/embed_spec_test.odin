#+test
package page

import "core:mem"
import "core:testing"

expect_invalid :: proc(t: ^testing.T, kind: Embed_Kind, input: string, loc := #caller_location) {
	spec, err, res := pdf_embed_spec_parse(kind, input)
	if err == .None && res == .None {
		pdf_embed_spec_destroy(&spec)
	}
	testing.expectf(t, err == .Invalid && res == .None, "%q: want Invalid, got %v / %v", input, err, res, loc = loc)
}

parse_page_ok :: proc(t: ^testing.T, input: string, a: mem.Allocator, loc := #caller_location) -> (spec: Pdf_Embed_Spec, page: Pdf_Embed_Page, ok: bool) {
	err: Spec_Error
	res: Resource_Error
	spec, err, res = pdf_embed_spec_parse(.Pdf_Page, input, a)
	testing.expectf(t, err == .None && res == .None, "%q: %v / %v", input, err, res, loc = loc)
	if err != .None || res != .None {
		return {}, {}, false
	}
	body, is_page := spec.body.(Pdf_Embed_Page)
	testing.expect(t, is_page, loc = loc)
	return spec, body, is_page
}

parse_book_ok :: proc(t: ^testing.T, input: string, a: mem.Allocator, loc := #caller_location) -> (spec: Pdf_Embed_Spec, book: Pdf_Embed_Book, ok: bool) {
	err: Spec_Error
	res: Resource_Error
	spec, err, res = pdf_embed_spec_parse(.Pdf_Book, input, a)
	testing.expectf(t, err == .None && res == .None, "%q: %v / %v", input, err, res, loc = loc)
	if err != .None || res != .None {
		return {}, {}, false
	}
	body, is_book := spec.body.(Pdf_Embed_Book)
	testing.expect(t, is_book, loc = loc)
	return spec, body, is_book
}

@(test)
test_page_with_crop :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	source := "doc.pdf#page=3&crop=0.1,0.1,0.5,0.5"
	spec, page, ok := parse_page_ok(t, source, a)
	if !ok {
		return
	}
	defer pdf_embed_spec_destroy(&spec)
	testing.expect_value(t, page.src, "doc.pdf")
	testing.expect_value(t, page.page, u32(3))
	crop, has := page.crop.?
	testing.expect(t, has)
	testing.expect_value(t, crop, Norm_Rect{1000, 1000, 5000, 5000})
	testing.expect_value(t, pdf_embed_spec_src(spec), "doc.pdf")

	lo, hi, err := pdf_embed_spec_resolve(spec, 5)
	testing.expect_value(t, err, Spec_Error.None)
	testing.expect_value(t, lo, u32(2))
	testing.expect_value(t, hi, u32(3))
	// The source buffer is cloned: it does not alias the input.
	testing.expect(t, raw_data(page.src) != raw_data(source))
}

@(test)
test_page_without_crop_and_plus_and_zeros :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	spec, page, ok := parse_page_ok(t, "a.pdf#page=+007", a)
	if !ok {
		return
	}
	defer pdf_embed_spec_destroy(&spec)
	testing.expect_value(t, page.page, u32(7))
	_, has := page.crop.?
	testing.expect(t, !has)

	spec2, page2, ok2 := parse_page_ok(t, "a.pdf#page=4294967295", a)
	if ok2 {
		testing.expect_value(t, page2.page, max(u32))
		pdf_embed_spec_destroy(&spec2)
	}
}

@(test)
test_book_defaults_and_ranges :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	spec, book, ok := parse_book_ok(t, "book.pdf", a)
	if ok {
		testing.expect_value(t, book.pages.kind, Page_Sel_Kind.All)
		testing.expect_value(t, book.view, Embed_View.Reader)
		lo, hi, err := pdf_embed_spec_resolve(spec, 5)
		testing.expect_value(t, err, Spec_Error.None)
		testing.expect_value(t, lo, u32(0))
		testing.expect_value(t, hi, u32(5))
		// All resolves to [0, count) even at zero.
		lo, hi, err = pdf_embed_spec_resolve(spec, 0)
		testing.expect_value(t, err, Spec_Error.None)
		testing.expect_value(t, lo, u32(0))
		testing.expect_value(t, hi, u32(0))
		pdf_embed_spec_destroy(&spec)
	}

	spec, book, ok = parse_book_ok(t, "book.pdf#pages=2-3&view=catalog", a)
	if ok {
		testing.expect_value(t, book.pages, Page_Sel{kind = .Range, first = 2, last = 3})
		testing.expect_value(t, book.view, Embed_View.Catalog)
		lo, hi, err := pdf_embed_spec_resolve(spec, 5)
		testing.expect_value(t, err, Spec_Error.None)
		testing.expect_value(t, lo, u32(1))
		testing.expect_value(t, hi, u32(3))
		_, _, err = pdf_embed_spec_resolve(spec, 2)
		testing.expect_value(t, err, Spec_Error.Out_Of_Range)
		pdf_embed_spec_destroy(&spec)
	}

	spec, book, ok = parse_book_ok(t, "book.pdf#pages=all", a)
	if ok {
		testing.expect_value(t, book.pages.kind, Page_Sel_Kind.All)
		testing.expect_value(t, book.view, Embed_View.Reader)
		pdf_embed_spec_destroy(&spec)
	}

	// The view may precede pages, and +/leading zeros are accepted for A and B.
	spec, book, ok = parse_book_ok(t, "b.pdf#view=reader&pages=+01-+0000003", a)
	if ok {
		testing.expect_value(t, book.pages, Page_Sel{kind = .Range, first = 1, last = 3})
		pdf_embed_spec_destroy(&spec)
	}

	// The maximum u32 range resolves without B+1.
	spec, book, ok = parse_book_ok(t, "b.pdf#pages=1-4294967295", a)
	if ok {
		lo, hi, err := pdf_embed_spec_resolve(spec, max(u32))
		testing.expect_value(t, err, Spec_Error.None)
		testing.expect_value(t, lo, u32(0))
		testing.expect_value(t, hi, max(u32))
		pdf_embed_spec_destroy(&spec)
	}
}

@(test)
test_resolve_page_out_of_range_and_manual_specs :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	spec, _, ok := parse_page_ok(t, "d.pdf#page=6", a)
	if ok {
		_, _, err := pdf_embed_spec_resolve(spec, 5)
		testing.expect_value(t, err, Spec_Error.Out_Of_Range)
		lo, hi, err2 := pdf_embed_spec_resolve(spec, 6)
		testing.expect_value(t, err2, Spec_Error.None)
		testing.expect_value(t, lo, u32(5))
		testing.expect_value(t, hi, u32(6))
		pdf_embed_spec_destroy(&spec)
	}

	// Manually built values are rechecked.
	manual := Pdf_Embed_Spec{}
	manual.body = Pdf_Embed_Page{src = "x", page = 0}
	_, _, err := pdf_embed_spec_resolve(manual, 5)
	testing.expect_value(t, err, Spec_Error.Out_Of_Range)
	manual.body = Pdf_Embed_Book{src = "x", pages = Page_Sel{kind = .Range, first = 3, last = 2}}
	_, _, err = pdf_embed_spec_resolve(manual, 5)
	testing.expect_value(t, err, Spec_Error.Out_Of_Range)
	manual.body = Pdf_Embed_Book{src = "x", pages = Page_Sel{kind = .Range, first = 0, last = 2}}
	_, _, err = pdf_embed_spec_resolve(manual, 5)
	testing.expect_value(t, err, Spec_Error.Out_Of_Range)
	manual.body = Pdf_Embed_Book{src = "x", pages = Page_Sel{kind = .Range, first = 1, last = 6}}
	_, _, err = pdf_embed_spec_resolve(manual, 5)
	testing.expect_value(t, err, Spec_Error.Out_Of_Range)
	manual.body = nil
	_, _, err = pdf_embed_spec_resolve(manual, 5)
	testing.expect_value(t, err, Spec_Error.Invalid)
}

@(test)
test_page_rejects :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	context.allocator = a

	bad := [?]string {
		"", // empty src
		"#page=1", // empty src with fragment
		"d.pdf", // page required
		"d.pdf#", // empty fragment
		"d.pdf#page=", // empty value
		"d.pdf#page", // no '='
		"d.pdf#=3", // empty key
		"d.pdf#page=0",
		"d.pdf#page=-1",
		"d.pdf#page=++1",
		"d.pdf#page=+",
		"d.pdf#page=1x",
		"d.pdf#page= 1",
		"d.pdf#page=1 ",
		"d.pdf#page=0x1",
		"d.pdf#page=1_0",
		"d.pdf#page=1.0",
		"d.pdf#page=4294967296", // u32 max successor
		"d.pdf#page=99999999999999999999",
		"d.pdf#page=1&page=2", // duplicate
		"d.pdf#page=1&",
		"d.pdf#&page=1",
		"d.pdf#page=1&&crop=0.1,0.1,0.5,0.5", // repeated delimiter
		"d.pdf#page=1&bogus=1",
		"d.pdf#Page=1", // case-sensitive keys
		"d.pdf#page=1&pages=all", // mixed kind
		"d.pdf#page=1&view=reader", // mixed kind
		"d.pdf#page=1&crop=0.1,0.1,0.5,0.5&crop=0.1,0.1,0.5,0.5",
		"d.pdf#page=1&crop=0.5,0.1,0.5,0.5", // equal x edges
		"d.pdf#page=1&crop=0.1,0.5,0.5,0.5", // equal y edges
		"d.pdf#page=1&crop=0.6,0.1,0.5,0.5", // reversed
		"d.pdf#page=1&crop=-0.1,0.1,0.5,0.5", // negative
		"d.pdf#page=1&crop=0.1,0.1,1.5,0.5", // excessive
		"d.pdf#page=1&crop=nan,0.1,0.5,0.5",
		"d.pdf#page=1&crop=0.1,0.1,inf,0.5",
		"d.pdf#page=1&crop=0.1,0.1,1e999,0.5",
		"d.pdf#page=1&crop=0.1,0.1,0.5",
		"d.pdf#page=1&crop=0.1,0.1,0.5,0.5,0.9",
		"d.pdf#page=1&crop=0.1,0.1,0.5,0.5,",
		"d.pdf#page=1&crop=0.1,,0.5,0.5",
		"d.pdf#page=1&crop=0.1, 0.1,0.5,0.5",
		"d.pdf#page=1&crop=0x1p-1,0.1,0.5,0.5",
		"d.pdf#page=1&crop=1_0,0.1,0.5,0.5",
		"d.pdf#page=1&crop=0.1;0.1;0.5;0.5",
		// strictly positive in f64 but collapsed by snapping to the same scaled integer
		"d.pdf#page=1&crop=0.50000000001,0.1,0.50000000002,0.5",
	}
	for s in bad {
		expect_invalid(t, .Pdf_Page, s)
	}
}

@(test)
test_book_rejects :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	context.allocator = a

	bad := [?]string {
		"", // empty src
		"#pages=all",
		"b.pdf#",
		"b.pdf#view=reader", // a view alone is invalid
		"b.pdf#view=catalog",
		"b.pdf#pages=",
		"b.pdf#pages=3", // no hyphen
		"b.pdf#pages=3-2", // reversed
		"b.pdf#pages=0-2",
		"b.pdf#pages=1-0",
		"b.pdf#pages=1-",
		"b.pdf#pages=-2",
		"b.pdf#pages=1-2-3",
		"b.pdf#pages=1--2",
		"b.pdf#pages=1+2",
		"b.pdf#pages=1 -2",
		"b.pdf#pages=ALL",
		"b.pdf#pages=all ",
		"b.pdf#pages=1-4294967296",
		"b.pdf#pages=all&pages=all",
		"b.pdf#pages=all&view=reader&view=reader",
		"b.pdf#pages=all&view=grid",
		"b.pdf#pages=all&view=Reader",
		"b.pdf#pages=all&view=",
		"b.pdf#pages=all&",
		"b.pdf#pages=all&&view=reader",
		"b.pdf#page=1", // pdf-page key in a book
		"b.pdf#crop=0.1,0.1,0.5,0.5", // pages still required
		"b.pdf#pages=all&crop=0.1,0.1,0.5,0.5&crop=0,0,1,1",
		"b.pdf#pages=1-2&crop=0,0,0,1",
		"b.pdf#pages=all&crop=0,0,1,1.1",
		"b.pdf#pages=all&bogus=1",
	}
	for s in bad {
		expect_invalid(t, .Pdf_Book, s)
	}
}

@(test)
test_src_is_preserved_verbatim :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	// No trimming, URL decoding, suffix check or path rewriting; case is kept.
	spec, page, ok := parse_page_ok(t, " My File%20(1).TXT=v?q#page=1", a)
	if ok {
		testing.expect_value(t, page.src, " My File%20(1).TXT=v?q")
		pdf_embed_spec_destroy(&spec)
	}
	// Only the first '#' splits: later ones are part of the value and fail the grammar.
	expect_invalid(t, .Pdf_Page, "a.pdf#page=1#2")
	// '=' splits at the first occurrence, so a second '=' stays in the value and is rejected.
	expect_invalid(t, .Pdf_Page, "a.pdf#page==1")
}

@(test)
test_crop_numeric_syntax :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	spec, page, ok := parse_page_ok(t, "d.pdf#page=1&crop=.1,.1,.5e0,5E-1", a)
	if ok {
		crop, has := page.crop.?
		testing.expect(t, has)
		testing.expect_value(t, crop, Norm_Rect{1000, 1000, 5000, 5000})
		pdf_embed_spec_destroy(&spec)
	}
	// Underflow to zero is a valid low edge; so is a signed zero.
	spec, page, ok = parse_page_ok(t, "d.pdf#page=1&crop=1e-400,-0,1.,+1", a)
	if ok {
		crop, has := page.crop.?
		testing.expect(t, has)
		testing.expect_value(t, crop, Norm_Rect{0, 0, 10000, 10000})
		pdf_embed_spec_destroy(&spec)
	}
	// Rounding near the snap threshold: 7.4 scaled units widens to [7,8] but the rectangle
	// is still accepted because the edges differ after quantization.
	spec, page, ok = parse_page_ok(t, "d.pdf#page=1&crop=0.00074,0.1,0.00075,0.2", a)
	if ok {
		crop, has := page.crop.?
		testing.expect(t, has)
		testing.expect_value(t, crop, Norm_Rect{7, 1000, 8, 2000})
		pdf_embed_spec_destroy(&spec)
	}
}

@(test)
test_named_kind_and_failures :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	spec, err, res := pdf_embed_spec_parse_named("pdf-book", "x.pdf", a)
	testing.expect_value(t, err, Spec_Error.None)
	testing.expect_value(t, res, Resource_Error.None)
	pdf_embed_spec_destroy(&spec)
	testing.expect(t, spec.body == nil)

	spec, err, res = pdf_embed_spec_parse_named("pdf-page", "x.pdf#page=2", a)
	testing.expect_value(t, err, Spec_Error.None)
	pdf_embed_spec_destroy(&spec)

	_, err, res = pdf_embed_spec_parse_named("pdf-slides", "x.pdf", a)
	testing.expect_value(t, err, Spec_Error.Invalid)
	testing.expect_value(t, res, Resource_Error.None)
}

// Allocation failure at every site: a resource status, never a domain error, nothing leaked
// and nothing owned by the caller.
@(test)
test_parse_allocation_failure :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	base := begin_track(&tr)
	defer end_track(t, &tr)
	fa: Fail_Alloc
	a := fail_alloc_make(&fa, base)

	for n in 1 ..= 4 {
		arm(&fa, n)
		spec, err, res := pdf_embed_spec_parse(.Pdf_Page, "doc.pdf#page=3&crop=0.1,0.1,0.5,0.5", a)
		if fa.failed {
			testing.expect_value(t, err, Spec_Error.None)
			testing.expect_value(t, res, Resource_Error.Out_Of_Memory)
			testing.expect(t, spec.body == nil)
		} else {
			testing.expect_value(t, res, Resource_Error.None)
			pdf_embed_spec_destroy(&spec)
		}
	}
	// Grammar failures never allocate.
	arm(&fa, 1)
	_, err, res := pdf_embed_spec_parse(.Pdf_Page, "doc.pdf#page=0", a)
	testing.expect_value(t, err, Spec_Error.Invalid)
	testing.expect_value(t, res, Resource_Error.None)
	testing.expect(t, !fa.failed && fa.calls == 0)
}

// Rust takes &str, so invalid UTF-8 in src is rejected (never replaced) with no allocation.
@(test)
test_invalid_utf8_src_rejected :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	bad_pages := [?]string {
		"\xff#page=1",
		"bad\xff.pdf#page=1",
		"trunc\xe7\x8c#page=1", // truncated 3-byte sequence
		"\xed\xa0\x80#page=1", // UTF-16 surrogate encoded as UTF-8
		"\xc0\xaf#page=1", // overlong
		"\xf4\x90\x80\x80#page=1", // above U+10FFFF
	}
	for input in bad_pages {
		_, err, res := pdf_embed_spec_parse(.Pdf_Page, input, a)
		testing.expectf(t, err == .Invalid && res == .None, "page %q: %v / %v", input, err, res)
	}
	bad_books := [?]string{"\xff", "bad\xff.pdf", "trunc\xe7\x8c", "\xed\xa0\x80#pages=1"}
	for input in bad_books {
		_, err, res := pdf_embed_spec_parse(.Pdf_Book, input, a)
		testing.expectf(t, err == .Invalid && res == .None, "book %q: %v / %v", input, err, res)
		_, err2, res2 := pdf_embed_spec_parse_named("pdf-book", input, a)
		testing.expectf(t, err2 == .Invalid && res2 == .None, "named %q: %v / %v", input, err2, res2)
	}
	testing.expect_value(t, len(tr.allocation_map), 0)

	// Valid multibyte src still parses and is kept verbatim.
	spec, page, ok := parse_page_ok(t, "猫😀.pdf#page=2", a)
	if ok {
		defer pdf_embed_spec_destroy(&spec)
		testing.expect_value(t, page.src, "猫😀.pdf")
	}
}

// -1e-400 underflows to negative zero, which is a valid low edge of 0.
@(test)
test_crop_negative_zero_underflow :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	spec, page, ok := parse_page_ok(t, "d.pdf#page=1&crop=-1e-400,0,0.5,0.5", a)
	if !ok {
		return
	}
	defer pdf_embed_spec_destroy(&spec)
	crop, has := page.crop.?
	testing.expect(t, has)
	testing.expect_value(t, crop, Norm_Rect{0, 0, 5000, 5000})
}

@(test)
book_crop_preserves_whole_book_selection :: proc(t: ^testing.T) {
	spec, book, ok := parse_book_ok(t, "b.pdf#pages=all&crop=0.1,0.1,0.5,0.5", context.allocator)
	if !ok {return}
	defer pdf_embed_spec_destroy(&spec)
	rect, present := book.crop.?
	testing.expect(t, present)
	testing.expect_value(t, rect, Norm_Rect{1000, 1000, 5000, 5000})
	lo, hi, err := pdf_embed_spec_resolve(spec, 7)
	testing.expect_value(t, err, Spec_Error.None)
	testing.expect(t, lo == 0 && hi == 7 && book.view == .Reader)
}
