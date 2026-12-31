#+test
#+build darwin
package emaki_workspace_host

import "core:testing"
import dh "../document_host"
import native_doc "../document_host/native"
import rl "../rich_layout"
import strip "../strip"

@(test)
document_measured_selection :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	specs := [1]Pane_Spec{{
		kind = .Document, title = "Measured", width = strip.proportion(1, 2),
		doc_text = "# Wi日本😀WiiiiWWWWWWWWWWWW\nplain",
	}}
	ws := Workspace{allocator = context.allocator, specs = specs[:]}
	b, err := box_new(&ws, 0)
	if !testing.expect_value(t, err, Error.None) {return}
	defer box_destroy_local(b)
	b.body = {0, 0, 500, 250}
	b.placement.scale = {1, 1}
	if !testing.expect(t, document_prepare(b)) {return}
	s := &b.doc_surface
	shaped := s.shaped_lines
	if !testing.expect(t, document_prepare(b) && s.warm_reuses > 0 && s.shaped_lines == shaped) {return}
	panels, pe := native_doc.surface_published_panels(s)
	if !testing.expect(t, pe == .None && len(panels) == 2 && len(panels[0].view.rows) == 1) {return}
	row := panels[0].view.rows[0]
	if !testing.expect(t, len(row.pieces) > 0 && row.pieces[0].style.color == DOC_HEADING) {return}
	// Measure W and i separately and select the full Japanese/emoji run.
	// Save coordinates only. The borrowed view expires on input.
	xs: [5]f64
	for pos in row.positions {
		for off, i in ([5]uint{2, 3, 4, 10, 14}) {
			if pos.offset == off {xs[i] = DOC_PAD + f64(pos.x)}
		}
	}
	y := f64(rl.row_top(panels[0].view, 0) + row.height / 2)
	if !testing.expect(t, xs[1]-xs[0] > xs[2]-xs[1] && xs[2] < xs[3] && xs[3] < xs[4]) {return}
	testing.expect(t, document_pointer(b, .Down, {xs[2], y}, false).capture == .Acquire)
	testing.expect(t, document_pointer(b, .Move, {xs[4], y}, false).handled)
	testing.expect(t, document_pointer(b, .Up, {xs[4], y}, false).capture == .Release)
	sel, ok := dh.selection_bytes(&b.doc_host)
	testing.expect(t, ok && sel.anchor == 4 && sel.head == 14 && !s.has_anchor)
	u, ue := dh.selection16(&b.doc_host)
	testing.expect(t, ue == .None && u.location == 4 && u.length == 4)
	if !testing.expect(t, document_prepare(b) && s.shaped_lines == shaped) {return}
	selected, se := native_doc.surface_published_panels(s)
	testing.expect(t, se == .None && len(selected) > 0 && rl.background_count(selected[0].view) > 0)
	_ = document_pointer(b, .Down, {xs[0], y}, true)
	_ = document_pointer(b, .Up, {xs[0], y}, true)
	sel, ok = dh.selection_bytes(&b.doc_host)
	testing.expect(t, ok && sel.anchor == 4 && sel.head == 2)
	if !testing.expect(t, document_prepare(b)) {return}
	stamp := s.stamp
	b.body.w = 105
	document_layout(b, b.placement)
	_, stale := dh.frame(&b.doc_host, stamp)
	_, stale_hit := native_doc.surface_index_at_point(s, 12, 12)
	_, stale_view := native_doc.surface_published_panels(s)
	testing.expect(t, !stale && !stale_hit && stale_view == .Layout)
	if !testing.expect(t, document_prepare(b) && s.shaped_lines > shaped) {return}
	wrapped, we := native_doc.surface_published_panels(s)
	if !testing.expect(t, we == .None && len(wrapped) > 0 && len(wrapped[0].view.rows) > 1) {return}
	second := wrapped[0].view.rows[1]
	if !testing.expect(t, len(second.positions) > 1 && len(second.pieces) > 0 && second.pieces[0].style.color == DOC_HEADING) {return}
	stop := second.positions[1]
	at := [2]f64{DOC_PAD + f64(stop.x), f64(rl.row_top(wrapped[0].view, 1) + second.height/2)}
	_ = document_pointer(b, .Down, at, false)
	_ = document_pointer(b, .Up, at, false)
	sel, ok = dh.selection_bytes(&b.doc_host)
	testing.expect(t, ok && sel.anchor == stop.offset && sel.head == stop.offset)

	if !testing.expect(t, document_prepare(b)) {return}
	stamp = s.stamp
	shaped = s.shaped_lines
	b.placement.scale = {2, 2}
	document_layout(b, b.placement)
	_, stale = dh.frame(&b.doc_host, stamp)
	testing.expect(t, !stale && document_prepare(b) && s.shaped_lines == shaped)
	stamp = s.stamp
	b.body.w = 0
	document_layout(b, b.placement)
	_, stale = dh.frame(&b.doc_host, stamp)
	testing.expect(t, !stale && !document_prepare(b))
	b.body.w = 105
	testing.expect(t, document_prepare(b))
}
