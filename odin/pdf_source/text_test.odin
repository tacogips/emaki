#+build darwin
#+test
package pdf_source

import "core:slice"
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

// Lasso polygon around a normalized rectangle, grown by pad and clamped to the page.
lasso_around :: proc(r: page.Norm_Rect, pad: u16) -> [4]page.Norm_Pt {
	lo :: proc(v, pad: u16) -> u16 {return v > pad ? v - pad : 0}
	hi :: proc(v, pad: u16) -> u16 {return u16(min(u32(v) + u32(pad), 10000))}
	x0, y0, x1, y1 := lo(r.x0, pad), lo(r.y0, pad), hi(r.x1, pad), hi(r.y1, pad)
	return {{x0, y0}, {x1, y0}, {x1, y1}, {x0, y1}}
}

// Mirrors Rust backend.rs text_selection_and_regions. The real extracted text layer feeds
// select_lasso on unrotated and rotated pages.
@(test)
lasso_selects_extracted_words_under_rotation :: proc(t: ^testing.T) {
	for rotation in ([4]int{0, 90, 180, 270}) {
		data := fx.two_words(rotation, FULL_CROP, false)
		s := open_ok(t, data)
		lean, lres := locate_text(s, 0, "Lean")
		far, fres := locate_text(s, 0, "Far")
		testing.expect(t, lres == .None && fres == .None && len(lean) == 1 && len(far) == 1)
		if len(lean) == 1 && len(far) == 1 {
			lease, present, res := page.page_source_text_layer(page_source(s), 0)
			testing.expect(t, present && res == .None)
			ctx := page.Lasso_Ctx{source_rev = 7, abs_page = 3}

			poly := lasso_around(lean[0], 50)
			sel, ok, sres := page.select_lasso(lease.layer, nil, poly[:], ctx)
			testing.expect(t, ok && sres == .None)
			testing.expect_value(t, sel.source_rev, u64(7))
			testing.expect_value(t, sel.abs_page, u32(3))
			testing.expect(t, strings.contains(sel.text, "Lean"), "lasso over Lean must select Lean")
			testing.expect(t, !strings.contains(sel.text, "Far"), "lasso over Lean must not select Far")
			testing.expect(t, len(sel.rects) >= 1)
			for r in sel.rects {
				testing.expect(t, page.norm_rect_has_area(r))
			}
			page.selection_destroy(&sel)

			both := [4]page.Norm_Pt{{0, 0}, {10000, 0}, {10000, 10000}, {0, 10000}}
			sel, ok, sres = page.select_lasso(lease.layer, nil, both[:], ctx)
			testing.expect(t, ok && sres == .None)
			testing.expect(t, strings.contains(sel.text, "Lean") && strings.contains(sel.text, "Far"))
			page.selection_destroy(&sel)

			// A degenerate lasso is refused without a selection.
			line := [3]page.Norm_Pt{{0, 0}, {5000, 5000}, {10000, 10000}}
			sel, ok, sres = page.select_lasso(lease.layer, nil, line[:], ctx)
			testing.expect(t, !ok && sres == .None)
			page.text_layer_lease_release(&lease)
		}
		delete(lean)
		delete(far)
		close(&s)
		delete(data)
	}
}

@(test)
lasso_on_cropped_page_selects_only_visible_words :: proc(t: ^testing.T) {
	// Crop (40,90)-(240,170) keeps Lean at (60,120) and drops Far at (200,40).
	for rotation in ([4]int{0, 90, 180, 270}) {
		data := fx.two_words(rotation, CROPS[1], true)
		s := open_ok(t, data)
		lease, present, res := page.page_source_text_layer(page_source(s), 0)
		testing.expect(t, present && res == .None)
		whole := [4]page.Norm_Pt{{0, 0}, {10000, 0}, {10000, 10000}, {0, 10000}}
		sel, ok, sres := page.select_lasso(lease.layer, nil, whole[:], page.Lasso_Ctx{})
		testing.expect(t, ok && sres == .None)
		testing.expect(t, strings.contains(sel.text, "Lean"))
		testing.expect(t, !strings.contains(sel.text, "Far"), "word outside the crop is not selectable")
		for r in sel.rects {
			testing.expect(t, page.norm_rect_has_area(r))
		}
		page.selection_destroy(&sel)
		page.text_layer_lease_release(&lease)
		close(&s)
		delete(data)
	}
}

// ---------------------------------------------------------------------------------------
// Two-column page: expanded sentences, block separation and sentence rectangles
//
// Mirrors the second half of Rust backend.rs text_selection_and_regions on the generated
// two-column page. The wrapped lines of column one form one paragraph block, so a sentence
// that wraps is selected whole. Expected rectangles are computed from the PDF coordinates of
// the content stream with plain arithmetic, never from the extractor.

TWO_COLUMN_CROPS :: [3][4]int{{0, 0, 0, 0}, {30, 40, 570, 760}, {30, 600, 320, 760}}

Sentence_Case :: struct {
	query, text:       string,
	x0, x1:            f64, // PDF-space horizontal extent of the sentence
	base_lo, base_hi:  f64, // lowest and highest baseline the sentence touches
	min_rects:         int,
}

// Extents come from Helvetica advance widths at 16 pt. "Alpha beta gamma." is 40.9 + 4.5 +
// 31.1 + 4.5 + 57.8 points wide from x = 60. The second sentence wraps from the end of the
// first line at x = 296 to the second line that ends at x = 169.4.
SENTENCES :: [4]Sentence_Case {
	{"beta", "Alpha beta gamma.", 60, 199, 700, 700, 3},
	{"epsilon", "Delta epsilon continues here.", 60, 296, 676, 700, 4},
	{"continues", "Delta epsilon continues here.", 60, 296, 676, 700, 4},
	{"Separate", "Separate column.", 330, 455.4, 500, 500, 2},
}

// Display-space normalized box (0..10000) of a PDF rectangle [x0, y0, x1, y1] with a bottom
// left origin, from the page box and /Rotate alone.
display_box :: proc(pdf: [4]f64, crop: [4]int, has_crop: bool, rotation: int) -> [4]f64 {
	box := has_crop ? crop : fx.TWO_COLUMNS_MEDIA
	cx0, cy0, cx1, cy1 := f64(box[0]), f64(box[1]), f64(box[2]), f64(box[3])
	cw, ch := cx1 - cx0, cy1 - cy0
	u0, u1 := (pdf[0] - cx0) / cw, (pdf[2] - cx0) / cw
	v0, v1 := (cy1 - pdf[3]) / ch, (cy1 - pdf[1]) / ch
	r: [4]f64
	switch rotation {
	case 90:
		r = {1 - v1, u0, 1 - v0, u1}
	case 180:
		r = {1 - u1, 1 - v1, 1 - u0, 1 - v0}
	case 270:
		r = {v0, 1 - u1, v1, 1 - u0}
	case:
		r = {u0, v0, u1, v1}
	}
	return r * 10000
}

union_box :: proc(rects: []page.Norm_Rect) -> (u: [4]f64) {
	u = {1e9, 1e9, -1e9, -1e9}
	for r in rects {
		u[0], u[1] = min(u[0], f64(r.x0)), min(u[1], f64(r.y0))
		u[2], u[3] = max(u[2], f64(r.x1)), max(u[3], f64(r.y1))
	}
	return
}

two_column_source :: proc(t: ^testing.T, rotation, crop_index: int) -> (data: []u8, s: Source, lease: page.Text_Layer_Lease) {
	crops := TWO_COLUMN_CROPS
	data = fx.two_columns(rotation, crops[crop_index], crop_index > 0)
	s = open_ok(t, data)
	present: bool
	res: page.Resource_Error
	lease, present, res = page.page_source_text_layer(page_source(s), 0)
	testing.expect(t, present && res == .None)
	return
}

@(test)
lasso_expands_to_the_sentence_in_rotated_and_cropped_columns :: proc(t: ^testing.T) {
	for rotation in ([4]int{0, 90, 180, 270}) {
		for ci in 0 ..< 3 {
			data, s, lease := two_column_source(t, rotation, ci)
			crops := TWO_COLUMN_CROPS
			for c in SENTENCES {
				hits, hres := locate_text(s, 0, c.query)
				testing.expect_value(t, hres, page.Resource_Error.None)
				if ci == 2 && c.query == "Separate" {
					testing.expectf(t, len(hits) == 0, "rotation %d: a word below the crop has no display box", rotation)
					delete(hits)
					continue
				}
				if len(hits) != 1 {
					testing.expectf(t, false, "rotation %d crop %d: %s located %d times", rotation, ci, c.query, len(hits))
					delete(hits)
					continue
				}
				poly := lasso_around(hits[0], 20)
				delete(hits)
				sel, ok, sres := page.select_lasso(lease.layer, nil, poly[:], page.Lasso_Ctx{source_rev = 9, abs_page = 0})
				testing.expect(t, ok && sres == .None)
				testing.expectf(t, sel.text == c.text, "rotation %d crop %d: %q expanded to %q, want %q", rotation, ci, c.query, sel.text, c.text)
				testing.expect_value(t, len(sel.expanded_ranges), 1)

				// The expanded range is a slice of one paragraph block and equals the selection text.
				if len(sel.expanded_ranges) == 1 {
					er := sel.expanded_ranges[0]
					block := lease.layer.blocks[er.block_id]
					testing.expect_value(t, block.text[er.start:er.end], c.text)
				}
				// The hit word itself is among the raw ranges.
				hit_word := false
				for rr in sel.raw_ranges {
					hit_word ||= lease.layer.blocks[rr.block_id].text[rr.start:rr.end] == c.query
				}
				testing.expectf(t, hit_word, "rotation %d crop %d: raw ranges lack %q", rotation, ci, c.query)

				// Every sentence rectangle is a word rectangle of the block, as in Rust.
				testing.expectf(t, len(sel.rects) >= c.min_rects, "rotation %d crop %d: %q has %d rects", rotation, ci, c.query, len(sel.rects))
				if len(sel.expanded_ranges) == 1 {
					block := lease.layer.blocks[sel.expanded_ranges[0].block_id]
					for r in sel.rects {
						found := false
						for w in block.words {
							found ||= w.rect == r
						}
						testing.expect(t, found, "sentence rect is not a word rect of its block")
					}
				}

				// Independent geometry. The union covers the sentence core and stays near its
				// box. The slack is ten points across and a line is baseline minus 4 to plus 13.
				outer := display_box({c.x0 - 10, c.base_lo - 12, c.x1 + 10, c.base_hi + 21}, crops[ci], ci > 0, rotation)
				inner := display_box({c.x0 + 8, c.base_lo, c.x1 - 8, c.base_hi + 8}, crops[ci], ci > 0, rotation)
				u := union_box(sel.rects[:])
				within := u[0] >= outer[0] - 2 && u[1] >= outer[1] - 2 && u[2] <= outer[2] + 2 && u[3] <= outer[3] + 2
				covers := u[0] <= inner[0] + 2 && u[1] <= inner[1] + 2 && u[2] >= inner[2] - 2 && u[3] >= inner[3] - 2
				testing.expectf(t, within && covers, "rotation %d crop %d %q: union %v outside outer %v or short of inner %v", rotation, ci, c.query, u, outer, inner)
				page.selection_destroy(&sel)
			}
			page.text_layer_lease_release(&lease)
			close(&s)
			delete(data)
		}
	}
}

@(test)
whole_page_lasso_keeps_each_paragraph_a_separate_block :: proc(t: ^testing.T) {
	whole := [4]page.Norm_Pt{{0, 0}, {10000, 0}, {10000, 10000}, {0, 10000}}
	for rotation in ([4]int{0, 90, 180, 270}) {
		for ci in 0 ..< 3 {
			data, s, lease := two_column_source(t, rotation, ci)
			sel, ok, sres := page.select_lasso(lease.layer, nil, whole[:], page.Lasso_Ctx{})
			testing.expect(t, ok && sres == .None)

			// Sentences never merge across blocks and pieces are joined with one LF.
			want: [dynamic]string
			append(&want, "Alpha beta gamma.", "Delta epsilon continues here.")
			if ci != 2 {
				append(&want, "Separate column.")
			}
			pieces := strings.split(sel.text, "\n")
			slice.sort(want[:])
			slice.sort(pieces)
			testing.expectf(t, slice.equal(pieces, want[:]), "rotation %d crop %d: pieces %q, want %q", rotation, ci, pieces, want[:])
			delete(pieces)
			delete(want)

			testing.expect_value(t, len(sel.expanded_ranges), ci == 2 ? 2 : 3)
			ids := make(map[u32]int)
			slices := make([dynamic]string)
			for er in sel.expanded_ranges {
				ids[er.block_id] += 1
				block := lease.layer.blocks[er.block_id]
				testing.expect(t, er.start < er.end && er.end <= uint(len(block.text)))
				append(&slices, block.text[er.start:er.end])
			}
			testing.expect_value(t, len(ids), ci == 2 ? 1 : 2)
			for id, n in ids {
				// Only the two-sentence paragraph holds two ranges. None of them reaches another block.
				testing.expectf(t, (n == 2) == strings.has_prefix(lease.layer.blocks[id].text, "Alpha"), "block %d has %d ranges", id, n)
			}
			joined := strings.join(slices[:], "\n")
			testing.expect_value(t, joined, sel.text)
			delete(joined)
			delete(slices)
			delete(ids)
			page.selection_destroy(&sel)
			page.text_layer_lease_release(&lease)
			close(&s)
			delete(data)
		}
	}
}

// Rust backend.rs puts the first word box near (0.10, 0.109) unrotated and near
// (0.91, 0.055) with CropBox [30 40 570 760] and Rotate 90. The tolerances are the Rust ones.
@(test)
first_word_box_matches_the_rust_reference_positions :: proc(t: ^testing.T) {
	Case :: struct {
		rotation, crop_index:   int,
		x0, y0, tol_x, tol_y: int,
	}
	for c in ([2]Case{{0, 0, 1000, 1090, 100, 200}, {90, 1, 9100, 550, 250, 150}}) {
		data, s, lease := two_column_source(t, c.rotation, c.crop_index)
		alpha_block, other_block := -1, -1
		for block, i in lease.layer.blocks {
			if strings.has_prefix(block.text, "Alpha") {
				alpha_block = i
			}
			if strings.has_prefix(block.text, "Separate") {
				other_block = i
			}
		}
		testing.expect(t, alpha_block >= 0 && other_block >= 0 && alpha_block != other_block, "two distinct blocks")
		if alpha_block >= 0 {
			block := lease.layer.blocks[alpha_block]
			found := false
			for w in block.words {
				if block.text[w.start:w.end] == "Alpha" {
					found = true
					dx, dy := int(w.rect.x0) - c.x0, int(w.rect.y0) - c.y0
					testing.expectf(t, abs(dx) < c.tol_x && abs(dy) < c.tol_y, "rotation %d: Alpha box %v", c.rotation, w.rect)
				}
			}
			testing.expect(t, found, "Alpha has a word box")
		}
		page.text_layer_lease_release(&lease)
		close(&s)
		delete(data)
	}
}
