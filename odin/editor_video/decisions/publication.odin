package editor_video_decisions

// Publication requires all four independently established facts. This does
// not establish those facts or retire the underlying command and receipt.
publishable :: proc(live_generation, current_display, terminal_success, receipt_publishable: bool) -> bool {
	return live_generation && current_display && terminal_success && receipt_publishable
}
