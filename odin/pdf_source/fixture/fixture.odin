// Package pdf_fixture generates deterministic, valid PDF documents in memory for the native
// tests and the Raven replay runner of odin/pdf_source. Object offsets, stream lengths, the
// xref table and the trailer are computed, never hard-coded. Nothing is read from disk and no
// external fixture or personal document is involved.
package pdf_fixture

import "base:runtime"
import "core:fmt"
import "core:strings"

// A one-page-per-descriptor document model. Media and crop are [x0, y0, x1, y1] in points.
Page_Desc :: struct {
	media:     [4]int,
	crop:      [4]int,
	has_crop:  bool,
	rotate:    int,
	content:   string,
	resources: string, // inner text of the /Resources dictionary
}

// An extra indirect object. When stream is set, body holds the dictionary entries (without
// the delimiters and without /Length) and data the stream bytes; otherwise body is the whole
// object text.
Extra :: struct {
	body:   string,
	data:   string,
	stream: bool,
}

DEFAULT_MEDIA :: [4]int{0, 0, 300, 200}

// Object numbers: 1 catalog, 2 page tree, then (page, content) pairs, then extras.
first_extra_id :: proc(pages: int) -> int {
	return 3 + 2 * pages
}

// Append one indirect object; its number is its 1-based position.
obj :: proc(out: ^strings.Builder, table: ^[dynamic]int, body: string) {
	append(table, strings.builder_len(out^))
	fmt.sbprintf(out, "%d 0 obj\n%s\nendobj\n", len(table^), body)
}

assemble :: proc(pages: []Page_Desc, extras: []Extra, allocator := context.allocator) -> []u8 {
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	offsets := make([dynamic]int, 0, 8, allocator)
	defer delete(offsets)

	strings.write_string(&b, "%PDF-1.4\n")

	obj(&b, &offsets, "<< /Type /Catalog /Pages 2 0 R >>")
	kids := strings.builder_make(allocator)
	defer strings.builder_destroy(&kids)
	for i in 0 ..< len(pages) {
		fmt.sbprintf(&kids, "%d 0 R ", 3 + 2 * i)
	}
	tree := fmt.aprintf("<< /Type /Pages /Kids [%s] /Count %d >>", strings.to_string(kids), len(pages), allocator = allocator)
	defer delete(tree, allocator)
	obj(&b, &offsets, tree)

	for p, i in pages {
		crop := ""
		if p.has_crop {
			crop = fmt.aprintf(" /CropBox [%d %d %d %d]", p.crop[0], p.crop[1], p.crop[2], p.crop[3], allocator = allocator)
		}
		page_body := fmt.aprintf(
			"<< /Type /Page /Parent 2 0 R /MediaBox [%d %d %d %d]%s /Rotate %d /Resources << %s >> /Contents %d 0 R >>",
			p.media[0],
			p.media[1],
			p.media[2],
			p.media[3],
			crop,
			p.rotate,
			p.resources,
			4 + 2 * i,
			allocator = allocator,
		)
		obj(&b, &offsets, page_body)
		delete(page_body, allocator)
		if p.has_crop {
			delete(crop, allocator)
		}
		content := fmt.aprintf("<< /Length %d >>\nstream\n%s\nendstream", len(p.content), p.content, allocator = allocator)
		obj(&b, &offsets, content)
		delete(content, allocator)
	}

	for e in extras {
		if e.stream {
			body := fmt.aprintf("<< %s /Length %d >>\nstream\n%s\nendstream", e.body, len(e.data), e.data, allocator = allocator)
			obj(&b, &offsets, body)
			delete(body, allocator)
		} else {
			obj(&b, &offsets, e.body)
		}
	}

	xref := strings.builder_len(b)
	fmt.sbprintf(&b, "xref\n0 %d\n0000000000 65535 f \n", len(offsets) + 1)
	for off in offsets {
		fmt.sbprintf(&b, "%010d 00000 n \n", off)
	}
	fmt.sbprintf(&b, "trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n", len(offsets) + 1, xref)

	text := strings.to_string(b)
	out := make([]u8, len(text), allocator)
	copy(out, text)
	return out
}

// One page of 24 pt Helvetica text at (60, 120): the Rust regression document.
one_line :: proc(rotate: int, crop: [4]int, has_crop: bool, text: string, allocator := context.allocator) -> []u8 {
	content := fmt.aprintf("BT /F1 24 Tf 60 120 Td (%s) Tj ET", text, allocator = allocator)
	defer delete(content, allocator)
	pages := [1]Page_Desc {
		{media = DEFAULT_MEDIA, crop = crop, has_crop = has_crop, rotate = rotate, content = content, resources = "/Font << /F1 5 0 R >>"},
	}
	extras := [1]Extra{{body = "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"}}
	return assemble(pages[:], extras[:], allocator)
}

// Two words far apart: "Lean" at (60, 120) and "Far" at (200, 40), both 24 pt Helvetica.
TWO_WORDS_CONTENT :: "BT /F1 24 Tf 60 120 Td (Lean) Tj ET BT /F1 24 Tf 200 40 Td (Far) Tj ET"

two_words :: proc(rotate: int, crop: [4]int, has_crop: bool, allocator := context.allocator) -> []u8 {
	pages := [1]Page_Desc {
		{media = DEFAULT_MEDIA, crop = crop, has_crop = has_crop, rotate = rotate, content = TWO_WORDS_CONTENT, resources = "/Font << /F1 5 0 R >>"},
	}
	extras := [1]Extra{{body = "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"}}
	return assemble(pages[:], extras[:], allocator)
}

// Two columns on a 600 x 800 page, 16 pt Helvetica, adapted from the Rust english_two_column
// sample. Column one holds a two-sentence line at (60, 700) and a continuation line 24 pt
// lower. Column two sits at (330, 500), well below the first baseline, so every extractor must
// give it a line of its own. The Rust sample put it on the first baseline.
TWO_COLUMNS_MEDIA :: [4]int{0, 0, 600, 800}
TWO_COLUMNS_CONTENT :: "BT /F1 16 Tf 60 700 Td (Alpha beta gamma. Delta epsilon) Tj ET " +
	"BT /F1 16 Tf 60 676 Td (continues here.) Tj ET " +
	"BT /F1 16 Tf 330 500 Td (Separate column.) Tj ET"

two_columns :: proc(rotate: int, crop: [4]int, has_crop: bool, allocator := context.allocator) -> []u8 {
	pages := [1]Page_Desc {
		{media = TWO_COLUMNS_MEDIA, crop = crop, has_crop = has_crop, rotate = rotate, content = TWO_COLUMNS_CONTENT, resources = "/Font << /F1 5 0 R >>"},
	}
	extras := [1]Extra{{body = "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"}}
	return assemble(pages[:], extras[:], allocator)
}

// Pages of Helvetica text, one line per page, "Page N" at the left. Page indices are
// zero-based; page k shows lines[k % len(lines)].
multi_page :: proc(lines: []string, count: int, allocator := context.allocator) -> []u8 {
	pages := make([]Page_Desc, count, allocator)
	defer delete(pages, allocator)
	contents := make([]string, count, allocator)
	defer {
		for c in contents {
			delete(c, allocator)
		}
		delete(contents, allocator)
	}
	for i in 0 ..< count {
		contents[i] = fmt.aprintf("BT /F1 24 Tf 60 120 Td (%s) Tj ET", lines[i % len(lines)], allocator = allocator)
		pages[i] = Page_Desc{media = DEFAULT_MEDIA, content = contents[i], resources = fmt.tprintf("/Font << /F1 %d 0 R >>", first_extra_id(count))}
	}
	extras := [1]Extra{{body = "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"}}
	return assemble(pages, extras[:], allocator)
}

// Colored patches: red at the bottom-left corner, blue at the top-right, green in the middle,
// on a 300 x 200 media box. Used for orientation, crop, bleed and padding checks.
SHAPES_CONTENT :: "1 0 0 rg 0 0 60 40 re f 0 0 1 rg 240 160 60 40 re f 0 0.6 0 rg 120 80 60 40 re f"

shapes :: proc(rotate: int, crop: [4]int, has_crop: bool, allocator := context.allocator) -> []u8 {
	pages := [1]Page_Desc{{media = DEFAULT_MEDIA, crop = crop, has_crop = has_crop, rotate = rotate, content = SHAPES_CONTENT}}
	return assemble(pages[:], nil, allocator)
}

// Page with an arbitrary media box and optional crop and rotation, empty content.
boxes :: proc(media, crop: [4]int, has_crop: bool, rotate: int, allocator := context.allocator) -> []u8 {
	pages := [1]Page_Desc{{media = media, crop = crop, has_crop = has_crop, rotate = rotate, content = "0 g 1 1 2 2 re f"}}
	return assemble(pages[:], nil, allocator)
}

// A document with zero pages in its page tree.
no_pages :: proc(allocator := context.allocator) -> []u8 {
	return assemble(nil, nil, allocator)
}

// UTF-16BE hex of a string, for ToUnicode destinations.
utf16_hex :: proc(s: string, allocator: runtime.Allocator) -> string {
	b := strings.builder_make(allocator)
	for r in s {
		if r >= 0x10000 {
			v := int(r) - 0x10000
			fmt.sbprintf(&b, "%04X%04X", 0xD800 + (v >> 10), 0xDC00 + (v & 0x3FF))
		} else {
			fmt.sbprintf(&b, "%04X", int(r))
		}
	}
	return strings.to_string(b)
}

// Japanese and multi-scalar text through a Type0/Identity-H font with a ToUnicode CMap. Each
// line is a list of clusters; a cluster is one glyph code whose ToUnicode destination is the
// whole cluster string (so "e" + U+0301 or a supplementary scalar stay one code). Lines are
// drawn top to bottom at 40 pt left, 30 pt apart starting at y = 160 on a 300 x 200 page.
cid_text :: proc(lines: [][]string, rotate: int, allocator := context.allocator) -> []u8 {
	codes := make([dynamic]string, 0, 16, allocator)
	defer delete(codes)
	content := strings.builder_make(allocator)
	defer strings.builder_destroy(&content)
	for line, li in lines {
		fmt.sbprintf(&content, "BT /F1 20 Tf 1 0 0 1 40 %d Tm <", 160 - 30 * li)
		for cluster in line {
			index := -1
			for known, k in codes {
				if known == cluster {
					index = k
					break
				}
			}
			if index < 0 {
				index = len(codes)
				append(&codes, cluster)
			}
			fmt.sbprintf(&content, "%04X", index + 1)
		}
		strings.write_string(&content, "> Tj ET\n")
	}

	cmap := strings.builder_make(allocator)
	defer strings.builder_destroy(&cmap)
	strings.write_string(&cmap, "/CIDInit /ProcSet findresource begin\n12 dict begin\nbegincmap\n")
	strings.write_string(&cmap, "/CIDSystemInfo << /Registry (Adobe) /Ordering (UCS) /Supplement 0 >> def\n")
	strings.write_string(&cmap, "/CMapName /Adobe-Identity-UCS def\n/CMapType 2 def\n")
	strings.write_string(&cmap, "1 begincodespacerange\n<0000> <FFFF>\nendcodespacerange\n")
	start := 0
	for start < len(codes) {
		end := min(start + 100, len(codes))
		fmt.sbprintf(&cmap, "%d beginbfchar\n", end - start)
		for k in start ..< end {
			hex := utf16_hex(codes[k], allocator)
			fmt.sbprintf(&cmap, "<%04X> <%s>\n", k + 1, hex)
			delete(hex, allocator)
		}
		strings.write_string(&cmap, "endbfchar\n")
		start = end
	}
	strings.write_string(&cmap, "endcmap\nCMapName currentdict /CMap defineresource pop\nend\nend\n")

	first := first_extra_id(1)
	resources := fmt.aprintf("/Font << /F1 %d 0 R >>", first, allocator = allocator)
	defer delete(resources, allocator)
	type0 := fmt.aprintf(
		"<< /Type /Font /Subtype /Type0 /BaseFont /HeiseiMin-W3 /Encoding /Identity-H /DescendantFonts [%d 0 R] /ToUnicode %d 0 R >>",
		first + 1,
		first + 2,
		allocator = allocator,
	)
	defer delete(type0, allocator)
	pages := [1]Page_Desc{{media = DEFAULT_MEDIA, rotate = rotate, content = strings.to_string(content), resources = resources}}
	extras := [3]Extra {
		{body = type0},
		{body = "<< /Type /Font /Subtype /CIDFontType0 /BaseFont /HeiseiMin-W3 /CIDSystemInfo << /Registry (Adobe) /Ordering (Japan1) /Supplement 2 >> /DW 1000 >>"},
		{body = "", data = strings.to_string(cmap), stream = true},
	}
	return assemble(pages[:], extras[:], allocator)
}

Image_Kind :: enum u8 {
	Single, // one image under cm
	Repeated, // the same image painted three times, twice at the same place
	Nested_Form, // image inside two nested forms with matrices
	Unused, // an image resource that is never painted
	Clipped_Form, // nonidentity Matrix and reversed BBox corners
	Cyclic_Form, // a form that paints an image and then itself
	Vector_Only, // shapes only, no image resource
}

// Expected placements in PDF user space [x0, y0, x1, y1] in paint order.
Placements :: struct {
	count: int,
	rects: [3][4]f64,
}

image_placements :: proc(kind: Image_Kind) -> Placements {
	switch kind {
	case .Single:
		return Placements{1, {{40, 100, 140, 150}, {}, {}}}
	case .Repeated:
		return Placements{3, {{40, 100, 140, 150}, {200, 20, 230, 50}, {40, 100, 140, 150}}}
	case .Nested_Form:
		return Placements{1, {{25, 35, 75, 75}, {}, {}}}
	case .Clipped_Form:
		// Local image [0,0,50,40], clipped to [5,10,30,35], then scaled
		// by (2,3), translated by (7,9) and finally shifted by (20,30).
		return Placements{1, {{37, 69, 87, 144}, {}, {}}}
	case .Cyclic_Form:
		return Placements{1, {{0, 0, 10, 10}, {}, {}}}
	case .Unused, .Vector_Only:
		return Placements{}
	}
	return Placements{}
}

images :: proc(kind: Image_Kind, rotate: int, crop: [4]int, has_crop: bool, allocator := context.allocator) -> []u8 {
	first := first_extra_id(1) // Im1; the forms follow
	content: string
	resources := fmt.aprintf("/XObject << /Im1 %d 0 R /Fm1 %d 0 R /Fm2 %d 0 R >>", first, first + 1, first + 2, allocator = allocator)
	defer delete(resources, allocator)
	form_resources := fmt.aprintf("<< /XObject << /Im1 %d 0 R /Fm1 %d 0 R /Fm2 %d 0 R >> >>", first, first + 1, first + 2, allocator = allocator)
	defer delete(form_resources, allocator)
	fm1_data: string
	form_bounds := "/BBox [0 0 200 200]"
	fm2_data := "q 50 0 0 40 0 0 cm /Im1 Do Q"
	switch kind {
	case .Single:
		content = "q 100 0 0 50 40 100 cm /Im1 Do Q"
	case .Repeated:
		content = "q 100 0 0 50 40 100 cm /Im1 Do Q q 30 0 0 30 200 20 cm /Im1 Do Q q 100 0 0 50 40 100 cm /Im1 Do Q"
	case .Nested_Form:
		content = "q 1 0 0 1 20 30 cm /Fm1 Do Q"
		fm1_data = "q 1 0 0 1 5 5 cm /Fm2 Do Q"
	case .Clipped_Form:
		content = "q 1 0 0 1 20 30 cm /Fm1 Do Q"
		fm1_data = fm2_data
		form_bounds = "/Matrix [2 0 0 3 7 9] /BBox [30 35 5 10]"
	case .Unused:
		content = "0.5 g 10 10 50 50 re f"
	case .Cyclic_Form:
		content = "/Fm1 Do"
		fm1_data = "q 10 0 0 10 0 0 cm /Im1 Do Q /Fm1 Do"
	case .Vector_Only:
		content = "0.2 0.4 0.8 rg 40 40 120 80 re f"
	}
	fm1 := fmt.aprintf("/Type /XObject /Subtype /Form %s /Resources %s", form_bounds, form_resources, allocator = allocator)
	defer delete(fm1, allocator)
	fm2 := fmt.aprintf("/Type /XObject /Subtype /Form /BBox [0 0 200 200] /Resources %s", form_resources, allocator = allocator)
	defer delete(fm2, allocator)
	pages := [1]Page_Desc{{media = DEFAULT_MEDIA, crop = crop, has_crop = has_crop, rotate = rotate, content = content, resources = resources}}
	extras := [3]Extra {
		{body = "/Type /XObject /Subtype /Image /Width 2 /Height 2 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /ASCIIHexDecode", data = "FF0000 00FF00 0000FF FFFF00>", stream = true},
		{body = fm1, data = fm1_data, stream = true},
		{body = fm2, data = fm2_data, stream = true},
	}
	return assemble(pages[:], extras[:], allocator)
}

// ---------------------------------------------------------------------------------------
// Paragraph and combined demo documents, recreated from the Rust sample generator. Pages are
// 600 x 800 points. Coordinates in the content strings are PDF user space.

// Helvetica 16 text. Alpha starts the wrapped left column at (60, 700) and the next line sits
// 24 points lower. Separate column. shares the first baseline at x = 330.
WRAPPED_CONTENT :: "BT /F1 16 Tf 60 700 Td (Alpha beta gamma delta epsilon) Tj ET " +
	"BT /F1 16 Tf 60 676 Td (continues here.) Tj ET " +
	"BT /F1 16 Tf 330 700 Td (Separate column.) Tj ET"

// The same page with a sentence stop after gamma.
WRAPPED_STOP_CONTENT :: "BT /F1 16 Tf 60 700 Td (Alpha beta gamma. delta epsilon) Tj ET " +
	"BT /F1 16 Tf 60 676 Td (continues here.) Tj ET " +
	"BT /F1 16 Tf 330 700 Td (Separate column.) Tj ET"

// Mapped CIDs 1 to 3 are U+65E5, U+672C and U+8A9E through the ToUnicode map of F1. F2 has no
// ToUnicode map and draws three CID FFFF codes.
MIXED_CONTENT :: "BT /F1 24 Tf 60 700 Td <000100020003> Tj ET\nBT /F2 24 Tf 60 650 Td <FFFFFFFFFFFF> Tj ET"
UNMAPPED_ONLY_CONTENT :: "BT /F2 24 Tf 60 650 Td <FFFFFFFFFFFF> Tj ET"
// 日本 wraps onto a second line holding 語.
WRAPPED_CJK_CONTENT :: "BT /F1 24 Tf 60 700 Td <00010002> Tj ET\nBT /F1 24 Tf 60 676 Td <0003> Tj ET"

CID_CMAP :: "/CIDInit /ProcSet findresource begin\n12 dict begin\nbegincmap\n" +
	"/CIDSystemInfo << /Registry (Adobe) /Ordering (UCS) /Supplement 0 >> def\n" +
	"/CMapName /FixtureUnicode def\n/CMapType 2 def\n1 begincodespacerange\n<0000> <FFFF>\nendcodespacerange\n" +
	"3 beginbfchar\n<0001> <65E5>\n<0002> <672C>\n<0003> <8A9E>\nendbfchar\n" +
	"endcmap\nCMapName currentdict /CMap defineresource pop\nend end"

// Raw Helvetica content on the 600 x 800 media.
text_page :: proc(content: string, rotate: int, crop: [4]int, has_crop: bool, allocator := context.allocator) -> []u8 {
	pages := [1]Page_Desc{{media = TWO_COLUMNS_MEDIA, crop = crop, has_crop = has_crop, rotate = rotate, content = content, resources = "/Font << /F1 5 0 R >>"}}
	extras := [1]Extra{{body = "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"}}
	return assemble(pages[:], extras[:], allocator)
}

// Five font objects starting at object number first. F1 is first, mapped by the CMap at
// first + 2. F2 is first + 3 and has no ToUnicode entry.
mixed_font_extras :: proc(first: int) -> [5]Extra {
	return {
		{body = fmt.tprintf("<< /Type /Font /Subtype /Type0 /BaseFont /HeiseiKakuGo-W5 /Encoding /Identity-H /DescendantFonts [%d 0 R] /ToUnicode %d 0 R >>", first + 1, first + 2)},
		{body = "<< /Type /Font /Subtype /CIDFontType0 /BaseFont /HeiseiKakuGo-W5 /CIDSystemInfo << /Registry (Adobe) /Ordering (Japan1) /Supplement 0 >> /DW 1000 /W [1 [1000 1000 1000]] >>"},
		{body = "", data = CID_CMAP, stream = true},
		{body = fmt.tprintf("<< /Type /Font /Subtype /Type0 /BaseFont /HeiseiMin-W3 /Encoding /Identity-H /DescendantFonts [%d 0 R] >>", first + 4)},
		{body = "<< /Type /Font /Subtype /CIDFontType0 /BaseFont /HeiseiMin-W3 /CIDSystemInfo << /Registry (Adobe) /Ordering (Japan1) /Supplement 0 >> /DW 1000 /W [1 [1000 1000 1000]] >>"},
	}
}

// Content using F1 (mapped) and F2 (unmapped) Identity-H fonts on the 600 x 800 media.
mixed_cid :: proc(content: string, allocator := context.allocator) -> []u8 {
	pages := [1]Page_Desc{{media = TWO_COLUMNS_MEDIA, content = content, resources = "/Font << /F1 5 0 R /F2 8 0 R >>"}}
	extras := mixed_font_extras(5)
	return assemble(pages[:], extras[:], allocator)
}

DEMO_ENGLISH :: "BT /F1 16 Tf 60 700 Td (Alpha beta gamma delta epsilon) Tj 0 -24 Td (continues here.) Tj ET\n" +
	"BT /F1 16 Tf 330 700 Td (Separate column.) Tj ET"
DEMO_REPEATED :: "q 0 0 600 800 re W n q 120 0 0 160 60 560 cm /Im Do Q q 120 0 0 160 240 560 cm /Fm Do Q q 120 0 0 160 420 560 cm /Fm Do Q Q"
DEMO_SINGLE :: "q 360 0 0 480 120 160 cm /Im Do Q"

// Five pages in order: plain English, English with CropBox [30 40 570 760] and Rotate 90, mixed
// CID text, an image drawn once directly and twice through a form, and a single image. Object
// numbers 13 to 20 are Helvetica, the five mixed fonts, the image and the form.
demo :: proc(allocator := context.allocator) -> []u8 {
	pages := [5]Page_Desc {
		{media = TWO_COLUMNS_MEDIA, content = DEMO_ENGLISH, resources = "/Font << /F1 13 0 R >>"},
		{media = TWO_COLUMNS_MEDIA, crop = {30, 40, 570, 760}, has_crop = true, rotate = 90, content = DEMO_ENGLISH, resources = "/Font << /F1 13 0 R >>"},
		{media = TWO_COLUMNS_MEDIA, content = MIXED_CONTENT, resources = "/Font << /F1 14 0 R /F2 17 0 R >>"},
		{media = TWO_COLUMNS_MEDIA, content = DEMO_REPEATED, resources = "/XObject << /Im 19 0 R /Fm 20 0 R >>"},
		{media = TWO_COLUMNS_MEDIA, content = DEMO_SINGLE, resources = "/XObject << /Im 19 0 R >>"},
	}
	fonts := mixed_font_extras(14)
	extras := [8]Extra {
		{body = "<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>"},
		fonts[0],
		fonts[1],
		fonts[2],
		fonts[3],
		fonts[4],
		{body = "/Type /XObject /Subtype /Image /Width 2 /Height 2 /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /ASCIIHexDecode", data = "FF0000 00FF00 0000FF FFFF00>", stream = true},
		{body = "/Type /XObject /Subtype /Form /BBox [0 0 1 1] /Resources << /XObject << /Im 19 0 R >> >>", data = "/Im Do", stream = true},
	}
	return assemble(pages[:], extras[:], allocator)
}
