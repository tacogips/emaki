#+build darwin
#+test
package pdf_source

import "core:strings"
import "core:testing"
import "core:unicode/utf8"
import page "../page"
import fx "fixture"

CROPS :: [2][4]int{{0, 0, 300, 200}, {40, 90, 240, 170}}

@(test)
match_rects_cover_the_rendered_glyphs_under_rotation_and_crop :: proc(t: ^testing.T) {
	for rotation in ([4]int{0, 90, 180, 270}) {
		for crop in CROPS {
			has_crop := crop != FULL_CROP
			data := fx.one_line(rotation, crop, has_crop, "Lean")
			s := open_ok(t, data)
			rects, res := locate_text(s, 0, "lean")
			testing.expect_value(t, res, page.Resource_Error.None)
			testing.expect_value(t, len(rects), 1)
			ink, ink_ok := ink_bounds(t, s)
			testing.expect(t, ink_ok, "page has no ink")
			if len(rects) == 1 && ink_ok {
				r := rects[0]
				slack := u16(150)
				testing.expect(t, page.norm_rect_has_area(r))
				covers := r.x0 <= ink.x0 + slack && r.y0 <= ink.y0 + slack && r.x1 + slack >= ink.x1 && r.y1 + slack >= ink.y1
				testing.expect(t, covers, "match rectangle does not cover the ink")
				cx, cy := (u32(r.x0) + u32(r.x1)) / 2, (u32(r.y0) + u32(r.y1)) / 2
				on_ink := cx >= u32(ink.x0) && cx <= u32(ink.x1) && cy >= u32(ink.y0) && cy <= u32(ink.y1)
				testing.expect(t, on_ink, "match rectangle center is off the ink")
			}
			delete(rects)
			close(&s)
			delete(data)
		}
	}
}

@(test)
locate_handles_misses_and_bad_pages :: proc(t: ^testing.T) {
	data := fx.one_line(0, FULL_CROP, false, "Lean")
	defer delete(data)
	s := open_ok(t, data)
	defer close(&s)
	for query in ([]string{"absent", "", "\xff", "Leans"}) {
		rects, res := locate_text(s, 0, query)
		testing.expect(t, len(rects) == 0 && res == .None)
	}
	rects, res := locate_text(s, 1, "Lean")
	testing.expect(t, len(rects) == 0 && res == .None)
	mixed, mres := locate_text(s, 0, "LEAN")
	defer delete(mixed)
	testing.expect(t, len(mixed) == 1 && mres == .None)
}

@(test)
region_text_inverts_the_display_map :: proc(t: ^testing.T) {
	for rotation in ([4]int{0, 90, 180, 270}) {
		data := fx.two_words(rotation, FULL_CROP, false)
		s := open_ok(t, data)
		lean, lres := locate_text(s, 0, "Lean")
		far, fres := locate_text(s, 0, "far")
		testing.expect(t, lres == .None && fres == .None)
		testing.expect_value(t, len(lean), 1)
		testing.expect_value(t, len(far), 1)
		if len(lean) == 1 && len(far) == 1 {
			text, present, res := extract_region_text(s, 0, lean[0])
			testing.expect(t, present && res == .None)
			testing.expect(t, strings.contains(text, "Lean"))
			testing.expect(t, !strings.contains(text, "Far"))
			testing.expect_value(t, text, strings.trim_space(text))
			delete(text)
			text2, present2, res2 := extract_region_text(s, 0, far[0])
			testing.expect(t, present2 && res2 == .None)
			testing.expect(t, strings.contains(text2, "Far"))
			testing.expect(t, !strings.contains(text2, "Lean"))
			delete(text2)
		}
		delete(lean)
		delete(far)
		close(&s)
		delete(data)
	}
}

@(test)
region_text_rejects_malformed_rectangles_and_image_only_pages :: proc(t: ^testing.T) {
	data := fx.two_words(0, FULL_CROP, false)
	defer delete(data)
	s := open_ok(t, data)
	defer close(&s)
	bad := [?]page.Norm_Rect{{5000, 0, 5000, 10000}, {0, 5000, 10000, 5000}, {6000, 0, 4000, 10000}, {0, 6000, 10000, 4000}, {0, 0, 10001, 10000}, {0, 0, 10000, 65535}}
	for r in bad {
		text, present, res := extract_region_text(s, 0, r)
		testing.expect(t, !present && len(text) == 0 && res == .None)
	}
	_, present, res := extract_region_text(s, 7, NORM_FULL)
	testing.expect(t, !present && res == .None)

	scan := fx.images(.Single, 0, FULL_CROP, false)
	defer delete(scan)
	s2 := open_ok(t, scan)
	defer close(&s2)
	text, has, rres := extract_region_text(s2, 0, NORM_FULL)
	testing.expect(t, !has && len(text) == 0 && rres == .None)
	// Page text of an image-only page is absent or empty, never an error.
	ptext, pwas, pres := extract_page_text(s2, 0)
	testing.expect(t, pres == .None)
	testing.expect(t, !pwas || len(strings.trim_space(ptext)) == 0)
	if pwas {
		delete(ptext)
	}
}

@(test)
text_layer_has_real_word_boxes_and_valid_offsets :: proc(t: ^testing.T) {
	data := fx.two_words(0, FULL_CROP, false)
	defer delete(data)
	s := open_ok(t, data)
	defer close(&s)
	view := page_source(s)
	lease, present, res := page.page_source_text_layer(view, 0)
	defer page.text_layer_lease_release(&lease)
	testing.expect(t, present && res == .None)
	joined := strings.builder_make()
	defer strings.builder_destroy(&joined)
	words := 0
	for block, i in lease.layer.blocks {
		testing.expect_value(t, block.id, u32(i)) // consecutive zero-based IDs
		testing.expect(t, utf8.valid_string(block.text))
		testing.expect_value(t, block.text, strings.trim_space(block.text))
		strings.write_string(&joined, block.text)
		strings.write_byte(&joined, ' ')
		last := uint(0)
		for w in block.words {
			testing.expect(t, w.start < w.end && w.end <= uint(len(block.text)))
			testing.expect(t, page.is_char_boundary(block.text, w.start) && page.is_char_boundary(block.text, w.end))
			testing.expect(t, w.start >= last)
			testing.expect(t, page.norm_rect_has_area(w.rect))
			last = w.start
			words += 1
		}
	}
	testing.expect(t, strings.contains(strings.to_string(joined), "Lean"))
	testing.expect(t, strings.contains(strings.to_string(joined), "Far"))
	testing.expect(t, words >= 2, "PDFKit should supply selectable word geometry")
	// Emaki validation removes nothing from a well-formed layer.
	removed := page.text_layer_validate_words(&lease.layer)
	testing.expect_value(t, removed, 0)

	// Emaki's literal search is independent of the case-insensitive locator.
	matches, mres := page.find_text(view, "Lean")
	defer page.match_list_destroy(&matches)
	testing.expect_value(t, mres, page.Resource_Error.None)
	testing.expect(t, len(matches.items) >= 1)
	lower, lres := page.find_text(view, "lean")
	defer page.match_list_destroy(&lower)
	testing.expect_value(t, lres, page.Resource_Error.None)
	testing.expect_value(t, len(lower.items), 0)
}

// One string per scalar, with combining sequences kept in one cluster.
scalars :: proc(s: string, allocator := context.allocator) -> []string {
	out := make([dynamic]string, 0, len(s), allocator)
	i := 0
	for i < len(s) {
		_, width := utf8.decode_rune_in_string(s[i:])
		append(&out, s[i:i + width])
		i += width
	}
	return out[:]
}

@(test)
japanese_and_multi_scalar_text :: proc(t: ^testing.T) {
	texts := [?]string{"自然数と構造体", "練習問題 自然数", "𠮷野 Lean"}
	lines := make([][]string, len(texts) + 1)
	defer {
		for l in lines {
			delete(l)
		}
		delete(lines)
	}
	for src, i in texts {
		lines[i] = scalars(src)
	}
	// Multi-scalar glyphs: each combining sequence is one glyph code.
	combining := []string{"é", "a", " ", "が"}
	lines[len(texts)] = make([]string, len(combining))
	copy(lines[len(texts)], combining)
	data := fx.cid_text(lines, 0)
	defer delete(data)
	s := open_ok(t, data)
	defer close(&s)

	text, present, res := extract_page_text(s, 0)
	defer delete(text)
	testing.expect(t, present && res == .None)
	for needle in ([]string{"自然数", "構造体", "練習問題", "𠮷野", "Lean"}) {
		testing.expect(t, strings.contains(text, needle), needle)
	}

	// Two occurrences of 自然数 and case-insensitive Lean.
	hits, hres := locate_text(s, 0, "自然数")
	defer delete(hits)
	testing.expect_value(t, hres, page.Resource_Error.None)
	testing.expect(t, len(hits) >= 2, "both occurrences have a display box")
	for r in hits {
		testing.expect(t, page.norm_rect_has_area(r))
	}
	lean, lres := locate_text(s, 0, "lean")
	defer delete(lean)
	testing.expect(t, lres == .None && len(lean) >= 1)

	// Word boxes: UTF-8 slices are valid, ordered scalar-boundary intervals, and no word
	// separates a base from its combining mark.
	lease, has, lres2 := page.page_source_text_layer(page_source(s), 0)
	defer page.text_layer_lease_release(&lease)
	testing.expect(t, has && lres2 == .None)
	total := 0
	for block in lease.layer.blocks {
		for w in block.words {
			slice := block.text[w.start:w.end]
			testing.expect(t, utf8.valid_string(slice))
			if int(w.end) < len(block.text) {
				next, _ := utf8.decode_rune_in_string(block.text[w.end:])
				testing.expect(t, next != '́' && next != '゙', "a word must not split a combining sequence")
			}
			total += 1
		}
	}
	testing.expect(t, total > 0, "PDFKit should supply word geometry for CID text")
	removed := page.text_layer_validate_words(&lease.layer)
	testing.expect_value(t, removed, 0)
}
