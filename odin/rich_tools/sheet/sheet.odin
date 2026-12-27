#+build darwin
// Package sheet is the native file sheet as a rich_tools.Chooser. It is the only package of
// the Rich toolbar that imports Gekko dialogs.
package rich_tools_sheet

import rt ".."
import fs "../../../vendor/gekko/dialogs/file_sheet"

// Zero initialize, set number, and keep at a stable address while the chooser is used.
// number answers the window number just before each begin.
Sheet :: struct {
	user:   rawptr,
	number: proc(user: rawptr) -> int,
}

chooser :: proc(s: ^Sheet) -> rt.Chooser {
	return {user = s, begin = begin, poll = poll, cancel = cancel}
}

@(private)
begin :: proc(user: rawptr, media: rt.Media) -> (request: u64, ok: bool) {
	s := (^Sheet)(user)
	if s == nil || s.number == nil {return}
	title := "Choose video" if media == .Video else "Choose image"
	id, _, started := fs.begin(s.number(s.user), {title = title})
	if !started {return}
	return u64(id), true
}

@(private)
poll :: proc(user: rawptr, request: u64, out: []u8) -> (rt.Choice, int) {
	status, n := fs.poll(fs.Request(request), out)
	#partial switch status {
	case .Pending:
		return .Pending, 0
	case .Chosen:
		return .Chosen, n
	case .Cancelled:
		return .Cancelled, 0
	}
	return .Failed, 0
}

@(private)
cancel :: proc(user: rawptr, request: u64) {
	fs.cancel(fs.Request(request))
}
