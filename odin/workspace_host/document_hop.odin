#+build darwin
package emaki_workspace_host

// Word Hop in the Document pane. The document host owns the session and the targets; the
// workspace paints the labels on top of the pane, since it does not draw the native
// viewer's overlay.

import sw "../strip_window"
import ce "../code_editor"
import hp "../hop/session"
import doc_host "../document_host"
import native_doc "../document_host/native"
import dec "./decision"

@(private = "file")
DOC_HOP_SIZE :: 14.0
@(private = "file")
DOC_HOP_HEIGHT :: 18.0

// The number of live targets, zero without a Hop session.
document_hop_count :: proc(b: ^Pane_Box) -> int {
	targets, ok := doc_host.hop_targets(&b.doc_host)
	return len(targets) if ok else 0
}

document_hop_paint :: proc(b: ^Pane_Box, c: ^sw.Canvas) -> bool {
	count := document_hop_count(b)
	if count == 0 {return true}
	style := ce.hop_style_default()
	badges, alloc_err := make([dynamic]ce.Badge, 0, count, context.temp_allocator)
	if alloc_err != nil {return false}
	buf: [64]u8
	// Farthest first, so the nearest label is painted last.
	for i := count - 1; i >= 0; i -= 1 {
		label, x, y0, y1, ok := native_doc.surface_hop_label(&b.doc_surface, i, buf[:])
		if !ok {continue}
		badge: ce.Badge
		badge.x = b.body.x + DOC_PAD + x
		badge.y = b.body.y + y0
		badge.h = y1 - y0 if y1 - y0 > 0 else DOC_HOP_HEIGHT
		badge.label_len = hp.label_copy(badge.label[:], label)
		width := measure_text(ce.badge_label(&badge), DOC_HOP_SIZE) + 2 * style.pad_x
		rect := dec.rect_intersect({badge.x, badge.y, width, badge.h}, b.body_clip)
		if dec.rect_empty(rect) {continue}
		badge.rect = {rect.x, rect.y, rect.w, rect.h}
		if _, err := append(&badges, badge); err != nil {return false}
	}
	if len(badges) == 0 {return true}
	saved := c.clip
	defer c.clip = saved
	c.clip = to_sw_rect(b.body_clip)
	return ce.hop_paint_badges(badges[:], DOC_HOP_SIZE, style, {user = c, fill = code_badge_fill, text = code_badge_text})
}

// Ends a session and keeps the selection.
document_hop_end :: proc(b: ^Pane_Box) {
	context.allocator = b.allocator
	_ = doc_host.dispatch(&b.doc_host, doc_host.Focus(false))
	if b.focused {_ = doc_host.dispatch(&b.doc_host, doc_host.Focus(true))}
}
