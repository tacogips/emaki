#+build darwin
package demo

import pdf "../../../pdf_source"
import page "../../../page"

// Generated once by demo_pdf in crates/emaki-pdf-hayro/src/sample.rs at
// 6937479572a8e8fa83aecd514469fa73a44d409d. No Rust toolchain at runtime.
@(private)
DOCUMENT :: #load("demo.pdf", []u8)

// Open once per workspace. Reader, catalog and embeds borrow the same source.
// The owner calls pdf.close after the last page request and render have retired.
open :: proc() -> (pdf.Source, pdf.Open_Error, page.Resource_Error) {
	return pdf.open_bytes(DOCUMENT)
}
