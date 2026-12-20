#+build darwin
#+test
package demo

import "core:strings"
import "core:testing"
import pdf "../../../pdf_source"
import page "../../../page"

@(test)
stock_pages :: proc(t: ^testing.T) {
	doc, err, resource := open()
	testing.expect(t, err == .None && resource == .None)
	if err != .None || resource != .None {return}
	defer pdf.close(&doc)
	view := pdf.page_source(doc)
	testing.expect_value(t, page.page_source_page_count(view), u32(5))
	for i in u32(0)..<5 {
		meta, ok := page.page_source_page_meta(view, i)
		testing.expect(t, ok && meta.kind == page.source_kind_pdf())
		// The second page has a 540 by 720 CropBox rotated through 90 degrees.
		testing.expect_value(t, meta.width, f32(i == 1 ? 720 : 600))
		testing.expect_value(t, meta.height, f32(i == 1 ? 540 : 800))
		if i < 3 {
			text, present, status := pdf.extract_page_text(doc, i)
			defer delete(text)
			testing.expect(t, present && status == .None)
			testing.expect(t, strings.contains(text, i == 2 ? "日本語" : "Alpha beta gamma"))
		} else {
			lease, status := page.page_source_image_regions(view, i)
			defer page.image_region_lease_release(&lease)
			testing.expect(t, status == .None)
			testing.expect_value(t, len(lease.regions), i == 3 ? 3 : 1)
			for region, j in lease.regions {
				box := page.norm_rect_to_px(region.rect, 600, 800)
				x, y, w, h := 120, 160, 360, 480
				if i == 3 {x, y, w, h = 60 + j*180, 80, 120, 160}
				// Normalization rounds outwards by at most a pixel.
				testing.expect(t, abs(int(box.x0)-x) <= 1 && abs(int(box.y0)-y) <= 1)
				testing.expect(t, abs(int(box.x1)-(x+w)) <= 1 && abs(int(box.y1)-(y+h)) <= 1)
			}
		}
	}
}

@(test)
only_the_granted_name_resolves :: proc(t: ^testing.T) {
	doc, err, resource := open()
	testing.expect(t, err == .None && resource == .None)
	if err != .None || resource != .None {return}
	defer pdf.close(&doc)
	provider := provider(&doc)
	for name in ([]string{"", "./demo.pdf", "../demo.pdf", "Demo.pdf", "file:///demo.pdf", "demo.pdf#page=1"}) {
		lease,status := provider.acquire(provider.user,name,context.allocator)
		testing.expect(t,status == .Unavailable && lease.handle == nil)
	}
	lease,status := provider.acquire(provider.user,"demo.pdf",context.allocator)
	testing.expect(t,status == .None && lease.source == pdf.page_source(doc))
	if status == .None {provider.drop(provider.user,lease.handle)}
}
