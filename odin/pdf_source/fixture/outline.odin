package pdf_fixture

import "core:fmt"
import "core:strings"

// Rows of `outlined`, in stable depth-first order. Pages are one-based; zero is unresolved.
Outline_Row :: struct {
	title: string,
	depth: u16,
	page:  u32,
}

NESTED_TITLE :: "第一章 Ünï"

OUTLINED_ROWS :: [4]Outline_Row {
	{"Intro", 0, 1},
	{NESTED_TITLE, 1, 2},
	{"Second", 0, 2},
	{"Nowhere", 0, 0},
}

// Two pages, each painting one blue patch (no text, no images), and an outline: Intro (page
// one) with the nested Unicode child (page two), the sibling Second (page two, an XYZ
// destination) and the sibling Nowhere whose named destination does not exist. Object
// numbers: 1 catalog, 2 page tree, 3 and 4 pages, 5 and 6 contents, 7 outline root, 8 to 11
// items.
outlined :: proc(allocator := context.allocator) -> []u8 {
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	offsets := make([dynamic]int, 0, 12, allocator)
	defer delete(offsets)
	strings.write_string(&b, "%PDF-1.4\n")
	patch :: "<< /Length 25 >>\nstream\n0 0 1 rg 20 20 60 40 re f\nendstream"
	obj(&b, &offsets, "<< /Type /Catalog /Pages 2 0 R /Outlines 7 0 R >>")
	obj(&b, &offsets, "<< /Type /Pages /Kids [3 0 R 4 0 R] /Count 2 >>")
	obj(&b, &offsets, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 200] /Contents 5 0 R >>")
	obj(&b, &offsets, "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 200] /Contents 6 0 R >>")
	obj(&b, &offsets, patch)
	obj(&b, &offsets, patch)
	obj(&b, &offsets, "<< /Type /Outlines /First 8 0 R >>")
	obj(&b, &offsets, "<< /Title (Intro) /Parent 7 0 R /Dest [3 0 R /Fit] /First 9 0 R /Next 10 0 R >>")
	hex := utf16_hex(NESTED_TITLE, allocator)
	defer delete(hex, allocator)
	child := fmt.aprintf("<< /Title <FEFF%s> /Parent 8 0 R /Dest [4 0 R /Fit] >>", hex, allocator = allocator)
	defer delete(child, allocator)
	obj(&b, &offsets, child)
	obj(&b, &offsets, "<< /Title (Second) /Parent 7 0 R /Dest [4 0 R /XYZ 0 0 0] /Next 11 0 R >>")
	obj(&b, &offsets, "<< /Title (Nowhere) /Parent 7 0 R /Dest /missing >>")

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

// One outlined page. The fixture supplies raw PDF destination syntax so unknown,
// partial, and named operands follow the same CoreGraphics path as ordinary bookmarks.
placed :: proc(page_options, item_options: string) -> []u8 {
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	offsets := make([dynamic]int, 0, 8)
	defer delete(offsets)
	strings.write_string(&b, "%PDF-1.4\n")
	obj(&b, &offsets, "<< /Type /Catalog /Pages 2 0 R /Outlines 4 0 R /Dests << /legacy [3 0 R /XYZ 75 150 null] /named [3 0 R /Fit] >> /Names << /Dests 6 0 R >> >>")
	obj(&b, &offsets, "<< /Type /Pages /Kids [3 0 R] /Count 1 >>")
	pg := fmt.aprintf("<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 200] %s >>", page_options)
	defer delete(pg)
	obj(&b, &offsets, pg)
	obj(&b, &offsets, "<< /Type /Outlines /First 5 0 R >>")
	item := fmt.aprintf("<< /Title (Placed) /Parent 4 0 R %s >>", item_options)
	defer delete(item)
	obj(&b, &offsets, item)
	obj(&b, &offsets, "<< /Kids [7 0 R] >>")
	obj(&b, &offsets, "<< /Names [(named) << /D [3 0 R /XYZ 75 150 null] >>] >>")
	xref := strings.builder_len(b)
	fmt.sbprintf(&b, "xref\n0 %d\n0000000000 65535 f \n", len(offsets)+1)
	for offset in offsets {fmt.sbprintf(&b, "%010d 00000 n \n", offset)}
	fmt.sbprintf(&b, "trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n", len(offsets)+1, xref)
	text := strings.to_string(b)
	out, err := make([]u8, len(text))
	if err != nil {return nil}
	copy(out, text)
	return out
}
