#+build darwin
package pdf_reader

import page "../page"

// Unmodified ANSI hardware keys for a focused reader. The host handles
// text input and modifier routing before asking for a tool.
tool_shortcut :: proc(code: u16) -> (Tool, bool) {
	switch code {
	case 11: return .Browse, true
	case 17: return .Text_Drag, true
	case 37: return .Lasso, true
	}
	return {}, false
}

// Borrow the extracted text highlights or the image-only selection's
// crop. The caller retains the event and scratch until highlights are copied.
selection_rects :: proc(event: ^Event, scratch: ^[1]page.Norm_Rect) -> []page.Norm_Rect {
	if event == nil || event.kind != .Selection_Extracted {return nil}
	s := &event.selection
	if len(s.rects) != 0 {return s.rects[:]}
	crop,ok := s.crop_rect.?
	if !ok {crop = event.region}
	if page.norm_rect_has_area(crop) && scratch != nil {
		scratch[0] = crop
		return scratch[:]
	}
	return nil
}
