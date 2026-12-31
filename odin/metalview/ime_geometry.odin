#+build darwin
package metalview

import "../document"
import "../editor"
import text "../gekko/text"

// Measure a marked caret using the committed font. A row outside the frame
// needs shaping but no cache entry, raster, or change to the committed scene.
measure_caret :: proc(v: ^View, row: uint, src: string, offset: uint) -> (f32, bool) {
	if v == nil || !v.committed || offset > uint(len(src)) {return 0, false}
	if ctx_entry(&v.ctx, row, src) != nil {
		return shaper_measure(&v.ctx, row, src, offset)
	}
	doc := editor.engine_doc(v.eng)
	rows := document.document_line_count(doc)
	if row >= rows || document.document_line_text(doc, row) != src {return 0, false}
	display: Display_Map
	if display_map_init(&display, src, row + 1 < rows, v.allocator) != .None {return 0, false}
	defer display_map_destroy(&display)
	line: text.Line
	if text.line_init_font(&line, display.display, &v.font, v.allocator) != .None {return 0, false}
	defer text.line_destroy(&line)
	caret, err := text.caret_at(&line, display_of_source(&display, int(offset)), .Primary)
	if err != .None || !text.finite(caret.x) || abs(caret.x) > f64(max(f32)) {return 0, false}
	return f32(caret.x), true
}
