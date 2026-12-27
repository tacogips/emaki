package editor_video_decisions

CAPTION_ROW :: 18.0

// Rows of 18 points, from the bottom of the content up: the reason, then the title. A row
// that does not fit is empty, and the reason comes first.
caption_rows :: proc(content: Control_Rect, title, reason: bool) -> (title_row, reason_row: Control_Rect) {
	if content.w <= 0 {return}
	bottom := content.y + content.h
	if reason && bottom - CAPTION_ROW >= content.y {
		bottom -= CAPTION_ROW
		reason_row = {content.x, bottom, content.w, CAPTION_ROW}
	} else if reason {
		return
	}
	if title && bottom - CAPTION_ROW >= content.y {
		title_row = {content.x, bottom - CAPTION_ROW, content.w, CAPTION_ROW}
	}
	return
}
