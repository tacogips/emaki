#+build darwin
package demo

import "base:runtime"
import eh "../../../element_host"
import pdf "../../../pdf_source"
import page "../../../page"

// Generated once by demo_pdf in crates/emaki-pdf-hayro/src/sample.rs at
// 6937479572a8e8fa83aecd514469fa73a44d409d. The mapped run on page 3
// and its ToUnicode source codes use Adobe-Japan1 CIDs 3284, 3722, 1952
// for 日本語. The original 1,2,3 extracted correctly but drew punctuation.
// The intentionally unmapped second run is unchanged.
@(private)
DOCUMENT :: #load("demo.pdf", []u8)

// Open once per workspace. Reader, catalog and embeds borrow the same source.
// The owner calls pdf.close after the last page request and render have retired.
open :: proc() -> (pdf.Source, pdf.Open_Error, page.Resource_Error) {
	return pdf.open_bytes(DOCUMENT)
}

// The workspace owns the document until all panes and leases are gone.
// A Markdown reference never authorizes a new file or network operation.
provider :: proc(doc: ^pdf.Source) -> eh.Provider {
	return {user=doc,acquire=acquire,drop=drop}
}

@(private)
acquire :: proc(user: rawptr, name: string, _: runtime.Allocator) -> (eh.Lease,eh.Error) {
	doc := (^pdf.Source)(user)
	if name != "demo.pdf" || doc == nil || doc.state == nil {return {},.Unavailable}
	return {handle=user,source=pdf.page_source(doc^)},.None
}

@(private)
drop :: proc(user, handle: rawptr) {
	assert(user == handle)
}

MARKDOWN :: "# PDF embeds\n\n![[demo.pdf#page=1&crop=0.1,0.1,0.9,0.5]]\n\n![[demo.pdf#pages=2-3&view=catalog]]\n\n![[demo.pdf#page=1&crop=-0.2,0.1,0.5,0.8]]\n\n![[demo.pdf#page=99]]\n\n```\n![[demo.pdf#page=1]]\n```\n"
RICH :: "PDF page\n\n![[demo.pdf#page=1]]\n\nUnavailable page\n\n![[demo.pdf#page=99]]\n"
