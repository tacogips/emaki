package pdf_fixture

import "core:fmt"

GUTTER_CONTENT :: "BT /F1 16 Tf 60 700 Td (left) Tj ET BT /F1 16 Tf 160 700 Td (right) Tj ET\n" +
	"BT /F1 16 Tf 60 676 Td (more) Tj ET BT /F1 16 Tf 160 676 Td (text) Tj ET"

// A 600 x 800 page with one Type0 font and a caller-provided bfchar section.
range_cid :: proc(content, encoding, bfchars: string, allocator := context.allocator) -> []u8 {
	cmap := fmt.tprintf("/CIDInit /ProcSet findresource begin\n12 dict begin\nbegincmap\n"+
		"/CIDSystemInfo << /Registry (Adobe) /Ordering (UCS) /Supplement 0 >> def\n"+
		"/CMapName /RangeUnicode def\n/CMapType 2 def\n1 begincodespacerange\n<0000> <FFFF>\nendcodespacerange\n"+
		"%s\nendcmap\nCMapName currentdict /CMap defineresource pop\nend end", bfchars)
	pages := [1]Page_Desc{{media = TWO_COLUMNS_MEDIA, content = content, resources = "/Font << /F1 5 0 R >>"}}
	extras := [3]Extra {
		{body = fmt.tprintf("<< /Type /Font /Subtype /Type0 /BaseFont /HeiseiKakuGo-W5 /Encoding /%s /DescendantFonts [6 0 R] /ToUnicode 7 0 R >>", encoding)},
		{body = "<< /Type /Font /Subtype /CIDFontType0 /BaseFont /HeiseiKakuGo-W5 /CIDSystemInfo << /Registry (Adobe) /Ordering (Japan1) /Supplement 0 >> /DW 1000 /DW2 [880 -1000] >>"},
		{body = "", data = cmap, stream = true},
	}
	return assemble(pages[:], extras[:], allocator)
}
