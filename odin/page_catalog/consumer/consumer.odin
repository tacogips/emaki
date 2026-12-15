package consumer

// External smoke consumer: it sees only the public contract of
// odin/page_catalog through the `emaki` collection, so a leaked private name
// or a missing export breaks this package. Not part of the production
// compiler inputs.

import pc "emaki:page_catalog"

// visible_span is the page demand of one painted frame.
visible_span :: proc(doc: pc.Document, viewport: pc.Viewport, card, gap: f64) -> (span: pc.Page_Range, ok: bool) {
	l := pc.layout(doc, viewport, card, gap, 1) or_return
	return pc.visible_pages(l)
}
