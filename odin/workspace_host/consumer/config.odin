#+build darwin
package main

import demo "./demo"
import opt "./options"
import host "emaki:workspace_host"
import page "emaki:page"
import pdf "emaki:pdf_source"

// The one initializer of borrowed sources, shared by the interactive window and
// every offscreen driver. A live document backs the Reader and Catalog pair and
// the embed provider together. The caller keeps every source open until the
// workspace is destroyed.
consumer_config :: proc(title, movie: string, doc: ^pdf.Source, scan_pages: page.Page_Source) -> host.Config {
	cfg := host.Config{requested_title = title, video = movie, scans = scan_pages}
	if doc != nil && doc.state != nil {
		cfg.book = pdf.page_source(doc^)
		cfg.embeds = demo.provider(doc)
	}
	return cfg
}

// The interactive window also edits its Rich pane: toolbar, pictures, drawings and
// quotes from the Reader. Scripted drivers keep the plain pane.
interactive_config :: proc(title, movie: string, doc: ^pdf.Source, scan_pages: page.Page_Source) -> host.Config {
	cfg := consumer_config(title, movie, doc, scan_pages)
	cfg.rich_editing = true
	return cfg
}

// An explicit book request must not fall back to another pane when the document
// cannot open.
book_requested :: proc(title: string) -> bool {
	return opt.equal_ascii_fold(title, "Reader") || opt.equal_ascii_fold(title, "Catalog")
}
