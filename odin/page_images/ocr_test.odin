#+test
#+build darwin
package page_images

// OCR sidecar parsing, serialization, validation and text-layer conversion. Ports every
// assertion of the reference test `exhaustive_round_trip_and_validation` and adds the
// grammar, budget and ownership checks required by the design.

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"
import "../page"

REPEATED_JSON :: `{"version":1,"page_width":12,"page_height":16,"blocks":[{"text":"猫 猫","words":[{"text":"猫","rect":[0.1,0.1,0.2,0.2]},{"text":"猫","rect":[0.3,0.1,0.4,0.2]}]}]}`
TWO_COLUMN_JSON :: `{"version":1,"page_width":12,"page_height":16,"blocks":[{"text":"Alpha one. Beta two.","words":[{"text":"Alpha","rect":[0.1,0.1,0.2,0.2]},{"text":"one.","rect":[0.2,0.1,0.3,0.2]}]},{"text":"Other column.","words":[{"text":"Other","rect":[0.7,0.1,0.8,0.2]}]}]}`
JAPANESE_JSON :: `{"version":1,"page_width":12,"page_height":16,"language":"ja","blocks":[{"text":"猫です。犬です。","words":[{"text":"猫","rect":[0.1,0.1,0.2,0.2],"confidence":0.9},{"text":"犬","rect":[0.5,0.1,0.6,0.2],"confidence":0.8}]}]}`

@(private = "file")
reference_input :: proc(r, c: string) -> string {
	return fmt.tprint(
		`{"version":1,"page_width":1,"page_height":1,"extra":true,"blocks":[{"text":"x","words":[{"text":"x","rect":`, r, `,"confidence":`, c, `}]}]}`,
	)
}

@(test)
test_exhaustive_round_trip :: proc(t: ^testing.T) {
	cases := 0
	for n in 0 ..= 10000 {
		for k in 0 ..< 2 {
			r := page.Norm_Rect{u16(n), u16(n), 10000, 10000} if k == 0 else page.Norm_Rect{0, 0, u16(n), u16(n)}
			words: [1]Ocr_Word
			blocks: [1]Ocr_Block
			v := single_view(r, &words, &blocks)
			js, err := serialize_ocr_sidecar(v)
			if !error_is_ok(err) {
				testing.expectf(t, false, "serialize failed at n=%d k=%d: %v", n, k, err)
				return
			}
			doc, perr := parse_ocr_sidecar(string(js.data))
			if !error_is_ok(perr) || !view_equal(doc.view, v) {
				testing.expectf(t, false, "round trip differs at n=%d k=%d (%v) json=%s", n, k, perr, string(js.data))
				json_destroy(&js)
				ocr_destroy(&doc)
				return
			}
			ocr_destroy(&doc)
			json_destroy(&js)
			cases += 1
		}
	}
	testing.expect_value(t, cases, 20002)
}

@(test)
test_reference_validation :: proc(t: ^testing.T) {
	doc, err := parse_ocr_sidecar(reference_input("[0.00074,0,0.00074,1]", "1"))
	testing.expect(t, error_is_ok(err))
	defer ocr_destroy(&doc)
	w := doc.view.blocks[0].words[0]
	testing.expect_value(t, w.rect.x0, u16(7))
	testing.expect_value(t, w.rect.x1, u16(8))
	js, serr := serialize_ocr_sidecar(doc.view)
	testing.expect(t, error_is_ok(serr))
	defer json_destroy(&js)
	testing.expect(t, strings.contains(string(js.data), "0.0007,0.0000,0.0008"))
	again, aerr := parse_ocr_sidecar(string(js.data))
	testing.expect(t, error_is_ok(aerr) && view_equal(again.view, doc.view))
	ocr_destroy(&again)

	for r in ([]string{"[-0.0001,0,1,1]", "[0,0,1.00001,1]", "[1,0,0,1]"}) {
		d, e := parse_ocr_sidecar(reference_input(r, "1"))
		testing.expectf(t, e.status == .Geometry, "%s gave %v", r, e)
		ocr_destroy(&d)
	}
	d1, e1 := parse_ocr_sidecar(reference_input(`["NaN",0,1,1]`, "1"))
	testing.expect_value(t, e1.status, Status.Schema)
	ocr_destroy(&d1)
	d2, e2 := parse_ocr_sidecar(reference_input("[0,0,1,1]", "1.5"))
	testing.expect_value(t, e2.status, Status.Confidence)
	ocr_destroy(&d2)
	v2, _ := strings.replace(reference_input("[0,0,1,1]", "1"), `"version":1`, `"version":2`, 1, context.temp_allocator)
	d3, e3 := parse_ocr_sidecar(v2)
	testing.expect_value(t, e3.status, Status.Version)
	ocr_destroy(&d3)
	d4, e4 := parse_ocr_sidecar(`{"version":1,"page_width":1,"page_height":1}`)
	testing.expect_value(t, e4.status, Status.Schema)
	ocr_destroy(&d4)
}

Grammar_Case :: struct {
	json:   string,
	status: Status,
	res:    page.Resource_Error,
}

@(private = "file")
top :: proc(members: string) -> string {
	return fmt.tprint(`{"version":1,"page_width":1,"page_height":1,`, members, `}`)
}

@(private = "file")
word :: proc(members: string) -> string {
	return top(fmt.tprint(`"blocks":[{"text":"x","words":[{`, members, `}]}]`))
}

@(private = "file")
cat :: proc(parts: ..string) -> string {
	out, _ := strings.concatenate(parts, context.temp_allocator)
	return out
}

@(test)
test_strict_grammar :: proc(t: ^testing.T) {
	cases := []Grammar_Case {
		{json = top(`"blocks":[]`)},
		{json = top(`"blocks":[],"language":null`)},
		{json = top(`"blocks":[],"language":""`)},
		{json = `{"version":01,"page_width":1,"page_height":1,"blocks":[]}`, status = .Schema},
		{json = `{"version":1.0,"page_width":1,"page_height":1,"blocks":[]}`, status = .Schema},
		{json = `{"version":1e0,"page_width":1,"page_height":1,"blocks":[]}`, status = .Schema},
		{json = `{"version":-1,"page_width":1,"page_height":1,"blocks":[]}`, status = .Schema},
		{json = `{"version":"1","page_width":1,"page_height":1,"blocks":[]}`, status = .Schema},
		{json = `{"version":4294967296,"page_width":1,"page_height":1,"blocks":[]}`, status = .Schema},
		{json = `{"version":2,"page_width":1,"page_height":1,"blocks":[]}`, status = .Version},
		{json = `{"version":1,"page_width":0,"page_height":1,"blocks":[]}`, status = .Schema},
		{json = `{"version":1,"page_width":1,"page_height":4294967296,"blocks":[]}`, status = .Schema},
		{json = top(`"blocks":[],"blocks":[]`), status = .Schema},
		{json = top(`"blocks":[],"x":[1,]`), status = .Schema},
		{json = top(`"blocks":[],`), status = .Schema},
		{json = cat(top(`"blocks":[]`), " x"), status = .Schema},
		{json = top(`"blocks":[]/*c*/`), status = .Schema},
		{json = top(`"blocks":[],"x":+1`), status = .Schema},
		{json = top(`"blocks":[],"x":1.`), status = .Schema},
		{json = top(`"blocks":[],"x":.5`), status = .Schema},
		{json = top(`"blocks":[],"x":NaN`), status = .Schema},
		{json = top(`"blocks":[],"x":Infinity`), status = .Schema},
		{json = top(`"blocks":[],"x":1e`), status = .Schema},
		{json = top(`"blocks":[],"x":-`), status = .Schema},
		{json = top(`"blocks":[],"x":{"a":[true,false,null,1.5e-3,"s\n"]}`)},
		{json = top(`"blocks":[{"text":"a\u0000b","words":[]}]`)},
		{json = top(`"blocks":[{"text":"😀","words":[]}]`)},
		{json = top(`"blocks":[{"text":"\ud800","words":[]}]`), status = .Schema},
		{json = top(`"blocks":[{"text":"\ude00","words":[]}]`), status = .Schema},
		{json = top(`"blocks":[{"text":"\x","words":[]}]`), status = .Schema},
		{json = top("\"blocks\":[{\"text\":\"a\tb\",\"words\":[]}]"), status = .Schema},
		{json = top("\"blocks\":[{\"text\":\"\xff\",\"words\":[]}]"), status = .Invalid_UTF8},
		{json = top(`"blocks":[{"text":"x"}]`), status = .Schema},
		{json = top(`"blocks":[{"words":[]}]`), status = .Schema},
		{json = word(`"text":"x","rect":[0,0,1]`), status = .Schema},
		{json = word(`"text":"x","rect":[0,0,1,1,1]`), status = .Schema},
		{json = word(`"text":"x","rect":[0,0,1,1],"rect":[0,0,1,1]`), status = .Schema},
		{json = word(`"text":"x","rect":[0,0,1,1e999]`), status = .Geometry},
		{json = word(`"text":"x","rect":[0,0,1,1],"confidence":1e999`), status = .Confidence},
		{json = word(`"text":"x","rect":[0,0,1,1],"confidence":-0.1`), status = .Confidence},
		{json = word(`"text":"x","rect":[0,0,1,1],"confidence":1.00001`), status = .Confidence},
		{json = word(`"text":"x","rect":[0,0,1,1],"confidence":"1"`), status = .Schema},
		{json = word(`"text":"x","rect":[0,0,1,1],"confidence":null`)},
		{json = word(`"text":"x","rect":[0,0,1,1]`)},
		{json = word(`"text":"x","rect":[0,0,1,1],"confidence":-0`)},
		{json = "", status = .Schema},
		{json = "[]", status = .Schema},
		{json = cat(" \t\r\n", top(`"blocks":[]`), " \n")},
		{json = cat("\xef\xbb\xbf", top(`"blocks":[]`)), status = .Schema},
	}
	for c, i in cases {
		doc, err := parse_ocr_sidecar(c.json)
		testing.expectf(t, err.status == c.status && err.res == c.res, "case %d %q: want %v/%v got %v/%v", i, c.json, c.status, c.res, err.status, err.res)
		ocr_destroy(&doc)
	}
}

@(test)
test_depth_limits :: proc(t: ^testing.T) {
	// The root object is depth 1; an unknown member nested to total depth 64 is accepted,
	// 65 is a resource Overflow.
	nest :: proc(levels: int) -> string {
		b := strings.builder_make(context.temp_allocator)
		strings.write_string(&b, `{"version":1,"page_width":1,"page_height":1,"blocks":[],"x":`)
		for _ in 0 ..< levels {
			strings.write_byte(&b, '[')
		}
		for _ in 0 ..< levels {
			strings.write_byte(&b, ']')
		}
		strings.write_byte(&b, '}')
		return strings.to_string(b)
	}
	// "blocks":[] closes before "x", so only "x" contributes: depth = 1 + levels.
	good, gerr := parse_ocr_sidecar(nest(63))
	testing.expect(t, error_is_ok(gerr))
	ocr_destroy(&good)
	bad, berr := parse_ocr_sidecar(nest(64))
	testing.expect_value(t, berr.res, page.Resource_Error.Overflow)
	testing.expect_value(t, berr.status, Status.None)
	ocr_destroy(&bad)
}

@(test)
test_validation_of_caller_views :: proc(t: ^testing.T) {
	words: [1]Ocr_Word
	blocks: [1]Ocr_Block
	base := single_view(page.Norm_Rect{0, 0, 10000, 10000}, &words, &blocks)
	testing.expect(t, error_is_ok(ocr_validate(base)))

	bad_rects := []page.Norm_Rect{{5, 0, 4, 1}, {0, 5, 1, 4}, {0, 0, 10001, 1}, {0, 0, 1, 10001}}
	for r in bad_rects {
		v := single_view(r, &words, &blocks)
		testing.expect_value(t, ocr_validate(v).status, Status.Geometry)
		_, e1 := serialize_ocr_sidecar(v)
		testing.expect_value(t, e1.status, Status.Geometry)
		_, e2 := ocr_to_text_layer(v)
		testing.expect_value(t, e2.status, Status.Geometry)
	}
	nan_bits, inf_bits := u32(0x7FC00000), u32(0x7F800000)
	nan := transmute(f32)nan_bits
	inf := transmute(f32)inf_bits
	for c in ([]f32{nan, inf, -inf, -0.001, 1.001}) {
		v := single_view(page.Norm_Rect{0, 0, 1, 1}, &words, &blocks)
		words[0].confidence = c
		testing.expect_value(t, ocr_validate(v).status, Status.Confidence)
	}
	// invalid UTF-8 in every string position
	v := single_view(page.Norm_Rect{0, 0, 1, 1}, &words, &blocks)
	words[0].text = "\xff"
	testing.expect_value(t, ocr_validate(v).status, Status.Invalid_UTF8)
	v = single_view(page.Norm_Rect{0, 0, 1, 1}, &words, &blocks)
	blocks[0].text = "\xc3"
	testing.expect_value(t, ocr_validate(v).status, Status.Invalid_UTF8)
	v = single_view(page.Norm_Rect{0, 0, 1, 1}, &words, &blocks)
	v.language = "\xe3\x81"
	testing.expect_value(t, ocr_validate(v).status, Status.Invalid_UTF8)
	v = single_view(page.Norm_Rect{0, 0, 1, 1}, &words, &blocks)
	v.page_width = 0
	testing.expect_value(t, ocr_validate(v).status, Status.Schema)
}

@(test)
test_confidence_text :: proc(t: ^testing.T) {
	words: [1]Ocr_Word
	blocks: [1]Ocr_Block
	one_bits, neg_bits := u32(1), u32(0x80000000)
	smallest := transmute(f32)one_bits // smallest positive subnormal
	neg_zero := transmute(f32)neg_bits
	for c in ([]f32{0, neg_zero, 1, 0.5, 0.1, smallest, 0.99999994}) {
		v := single_view(page.Norm_Rect{0, 0, 1, 1}, &words, &blocks)
		words[0].confidence = c
		js, err := serialize_ocr_sidecar(v)
		testing.expect(t, error_is_ok(err))
		text := string(js.data)
		testing.expectf(t, !strings.contains(text, `"confidence":+`), "leading plus in %s", text)
		doc, perr := parse_ocr_sidecar(text)
		testing.expectf(t, error_is_ok(perr), "reparse of %s failed: %v", text, perr)
		got, _ := doc.view.blocks[0].words[0].confidence.?
		testing.expectf(t, got == c, "confidence %v came back as %v from %s", c, got, text)
		if c == 0 {
			testing.expectf(t, strings.contains(text, `"confidence":0}`), "zero not canonical in %s", text)
		}
		ocr_destroy(&doc)
		json_destroy(&js)
	}
}

@(test)
test_language_presence :: proc(t: ^testing.T) {
	words: [1]Ocr_Word
	blocks: [1]Ocr_Block
	v := single_view(page.Norm_Rect{0, 0, 1, 1}, &words, &blocks)
	js, _ := serialize_ocr_sidecar(v)
	testing.expect(t, strings.contains(string(js.data), `"language":null`))
	doc, _ := parse_ocr_sidecar(string(js.data))
	_, has := doc.view.language.?
	testing.expect(t, !has)
	ocr_destroy(&doc)
	json_destroy(&js)
	v.language = ""
	js2, _ := serialize_ocr_sidecar(v)
	testing.expect(t, strings.contains(string(js2.data), `"language":""`))
	doc2, _ := parse_ocr_sidecar(string(js2.data))
	lang, has2 := doc2.view.language.?
	testing.expect(t, has2 && lang == "")
	ocr_destroy(&doc2)
	json_destroy(&js2)
}

@(test)
test_escaped_output_overflow :: proc(t: ^testing.T) {
	// 3 MiB of control bytes is within the 16 MiB string budget but escapes to 18 MiB.
	text, _ := strings.repeat("\x01", 3 << 20, context.temp_allocator)
	blocks := [1]Ocr_Block{{text = text}}
	v := Ocr_View {
		page_width  = 1,
		page_height = 1,
		blocks      = blocks[:],
	}
	testing.expect(t, error_is_ok(ocr_validate(v)))
	_, err := serialize_ocr_sidecar(v)
	testing.expect_value(t, err.res, page.Resource_Error.Overflow)
	// a view past the string budget fails validation before any traversal
	big, _ := strings.repeat("a", MAX_STRING_BYTES + 1, context.temp_allocator)
	blocks[0].text = big
	testing.expect_value(t, ocr_validate(v).res, page.Resource_Error.Overflow)
	// the exact budget is accepted
	blocks[0].text = big[:MAX_STRING_BYTES]
	testing.expect(t, error_is_ok(ocr_validate(v)))
}

@(test)
test_block_and_word_budgets :: proc(t: ^testing.T) {
	blocks := make([]Ocr_Block, MAX_BLOCKS + 1, context.temp_allocator)
	v := Ocr_View {
		page_width  = 1,
		page_height = 1,
		blocks      = blocks[:MAX_BLOCKS],
	}
	testing.expect(t, error_is_ok(ocr_validate(v)))
	v.blocks = blocks
	testing.expect_value(t, ocr_validate(v).res, page.Resource_Error.Overflow)
	words := make([]Ocr_Word, MAX_WORDS + 1, context.temp_allocator)
	for &w in words {
		w.rect = page.Norm_Rect{0, 0, 1, 1}
	}
	one := [1]Ocr_Block{{words = words[:MAX_WORDS]}}
	v = Ocr_View {
		page_width  = 1,
		page_height = 1,
		blocks      = one[:],
	}
	testing.expect(t, error_is_ok(ocr_validate(v)))
	one[0].words = words
	testing.expect_value(t, ocr_validate(v).res, page.Resource_Error.Overflow)
}

@(test)
test_text_layer_ranges :: proc(t: ^testing.T) {
	doc, err := parse_ocr_sidecar(REPEATED_JSON)
	testing.expect(t, error_is_ok(err))
	defer ocr_destroy(&doc)
	lease, lerr := ocr_to_text_layer(doc.view)
	testing.expect(t, error_is_ok(lerr))
	defer page.text_layer_lease_release(&lease)
	words := lease.layer.blocks[0].words
	testing.expect_value(t, len(words), 2)
	testing.expect(t, words[0].start == 0 && words[0].end == 3)
	testing.expect(t, words[1].start == 4 && words[1].end == 7)
	testing.expect_value(t, lease.layer.blocks[0].id, u32(0))
}

@(test)
test_word_placement_edge_cases :: proc(t: ^testing.T) {
	// An unmatched word, a repeated word, a word that only occurs before the cursor, emoji,
	// combining marks, an empty word and an empty block.
	w := []Ocr_Word {
		{text = "a", rect = {0, 0, 1, 1}},
		{text = "zz", rect = {1, 1, 2, 2}}, // never occurs: skipped, cursor stays
		{text = "a", rect = {2, 2, 3, 3}}, // second occurrence
		{text = "", rect = {3, 3, 4, 4}}, // empty: skipped
		{text = "😀", rect = {4, 4, 5, 5}},
		{text = "é", rect = {5, 5, 6, 6}},
		{text = "a", rect = {6, 6, 7, 7}}, // no occurrence after the cursor
	}
	blocks := [2]Ocr_Block{{text = "a a 😀 é", words = w}, {text = "", words = nil}}
	v := Ocr_View {
		page_width  = 1,
		page_height = 1,
		blocks      = blocks[:],
	}
	lease, err := ocr_to_text_layer(v)
	testing.expect(t, error_is_ok(err))
	defer page.text_layer_lease_release(&lease)
	got := lease.layer.blocks[0].words
	testing.expect_value(t, len(got), 4)
	spans := [][2]uint{{0, 1}, {2, 3}, {4, 8}, {9, 12}}
	for sp, i in spans {
		testing.expectf(t, i < len(got) && got[i].start == sp[0] && got[i].end == sp[1], "word %d span %v", i, got)
	}
	testing.expect_value(t, len(lease.layer.blocks[1].words), 0)
	testing.expect_value(t, lease.layer.blocks[1].id, u32(1))
	// block text is copied even without words
	testing.expect_value(t, lease.layer.blocks[0].text, "a a 😀 é")
}

@(test)
test_japanese_search_and_selection_on_layer :: proc(t: ^testing.T) {
	doc, err := parse_ocr_sidecar(JAPANESE_JSON)
	testing.expect(t, error_is_ok(err))
	defer ocr_destroy(&doc)
	lease, lerr := ocr_to_text_layer(doc.view)
	testing.expect(t, error_is_ok(lerr))
	list, res := page.find_text_in_layer(0, lease.layer, "犬")
	testing.expect_value(t, res, page.Resource_Error.None)
	testing.expect_value(t, len(list.items), 1)
	testing.expect(t, list.items[0].start == 12 && list.items[0].end == 15)
	page.match_list_destroy(&list)
	poly := [4]page.Norm_Pt{{4500, 500}, {6500, 500}, {6500, 2500}, {4500, 2500}}
	sel, ok, sres := page.select_lasso(lease.layer, nil, poly[:], page.Lasso_Ctx{abs_page = 3})
	testing.expect(t, ok && sres == .None)
	page.text_layer_lease_release(&lease)
	testing.expect_value(t, len(sel.raw_ranges), 1)
	testing.expect(t, sel.raw_ranges[0].block_id == 0 && sel.raw_ranges[0].start == 12 && sel.raw_ranges[0].end == 15)
	testing.expect(t, sel.expanded_ranges[0].start == 12 && sel.expanded_ranges[0].end == 24)
	testing.expect_value(t, sel.text, "犬です。")
	testing.expect_value(t, sel.abs_page, u32(3))
	page.selection_destroy(&sel)
}

@(test)
test_two_column_selection_on_layer :: proc(t: ^testing.T) {
	doc, _ := parse_ocr_sidecar(TWO_COLUMN_JSON)
	defer ocr_destroy(&doc)
	lease, err := ocr_to_text_layer(doc.view)
	testing.expect(t, error_is_ok(err))
	defer page.text_layer_lease_release(&lease)
	poly := [4]page.Norm_Pt{{1100, 1100}, {1900, 1100}, {1900, 1900}, {1100, 1900}}
	sel, ok, _ := page.select_lasso(lease.layer, nil, poly[:], page.Lasso_Ctx{})
	testing.expect(t, ok)
	testing.expect_value(t, sel.text, "Alpha one.")
	page.selection_destroy(&sel)
	// without text the same lasso still yields the crop and no raw ranges
	empty, eok, _ := page.select_lasso(nil, nil, poly[:], page.Lasso_Ctx{})
	testing.expect(t, eok)
	_, has_crop := empty.crop_rect.?
	testing.expect(t, has_crop)
	testing.expect_value(t, len(empty.raw_ranges), 0)
	page.selection_destroy(&empty)
}

@(test)
test_buffers_are_not_borrowed :: proc(t: ^testing.T) {
	// Scribble over the input after parsing and over the view after conversion.
	input := strings.clone(JAPANESE_JSON)
	doc, err := parse_ocr_sidecar(input)
	testing.expect(t, error_is_ok(err))
	for i in 0 ..< len(input) {
		(transmute([]u8)input)[i] = 'Z'
	}
	delete(input)
	testing.expect_value(t, doc.view.blocks[0].text, "猫です。犬です。")
	lease, lerr := ocr_to_text_layer(doc.view)
	testing.expect(t, error_is_ok(lerr))
	ocr_destroy(&doc)
	testing.expect_value(t, lease.layer.blocks[0].text, "猫です。犬です。")
	page.text_layer_lease_release(&lease)
}

// ---------------------------------------------------------------------------
// Allocation failures

@(test)
test_alloc_failure_parse :: proc(t: ^testing.T) {
	sweep_alloc_failures(t, "parse", proc(a: runtime.Allocator) -> Error {
		doc, err := parse_ocr_sidecar(JAPANESE_JSON, a)
		if error_is_ok(err) {
			ocr_destroy(&doc)
		}
		return err
	})
}

@(test)
test_alloc_failure_serialize :: proc(t: ^testing.T) {
	sweep_alloc_failures(t, "serialize", proc(a: runtime.Allocator) -> Error {
		doc, perr := parse_ocr_sidecar(JAPANESE_JSON)
		defer ocr_destroy(&doc)
		if !error_is_ok(perr) {
			return perr
		}
		js, err := serialize_ocr_sidecar(doc.view, a)
		if error_is_ok(err) {
			json_destroy(&js)
		}
		return err
	})
}

@(test)
test_alloc_failure_conversion :: proc(t: ^testing.T) {
	sweep_alloc_failures(t, "to_text_layer", proc(a: runtime.Allocator) -> Error {
		doc, perr := parse_ocr_sidecar(JAPANESE_JSON)
		defer ocr_destroy(&doc)
		if !error_is_ok(perr) {
			return perr
		}
		lease, err := ocr_to_text_layer(doc.view, a)
		if error_is_ok(err) {
			page.text_layer_lease_release(&lease)
		}
		return err
	})
}

@(test)
test_zero_destroy_is_safe :: proc(t: ^testing.T) {
	doc: Ocr_Doc
	ocr_destroy(&doc)
	js: Json_Buffer
	json_destroy(&js)
	tr: mem.Tracking_Allocator
	a := begin_track(&tr, context.allocator)
	defer end_track(t, &tr)
	d2, err := parse_ocr_sidecar(REPEATED_JSON, a)
	testing.expect(t, error_is_ok(err))
	ocr_destroy(&d2)
	ocr_destroy(&d2) // second destroy of a cleared handle
}
