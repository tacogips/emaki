package main

// One program that links the image decoder and the PDF renderer. Both reach CoreGraphics,
// and the pinned compiler fails when two packages declare one framework procedure with
// incompatible types, so this must build at every optimization level. It then decodes.

import "core:fmt"
import "core:os"
import "emaki:page_images"
import "emaki:page_images/fixtures"
import "emaki:page"
import "emaki:pdf_source"

main :: proc() {
	data := fixtures.png_solid(4, 2, 12, 34, 56, 255)
	defer delete(data)
	bm, ok := page_images.thumbnail(data, 2, 8)
	defer page.bitmap_destroy(&bm)
	_, refused, _ := pdf_source.open_bytes(data)
	fmt.printfln("COEXIST image=%v %dx%d first=%v pdf_refused=%v", ok, bm.width, bm.height, bm.pixels[:4] if ok else nil, refused != .None)
	if !ok {
		os.exit(1)
	}
}
