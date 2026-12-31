package recovery_host

import "core:fmt"
import "core:time"

import "../recovery"

KIND_TEXT :: "text"
KIND_RICH :: "rich"
KIND_STREAM :: "stream"
KIND_DIAGRAM :: "diagram"
KIND_DRAWING :: "drawing"

DAMAGED :: "A recovery copy could not be read."
DEFERRED :: "A recovery copy will be offered the next time you open this document."
WAITING :: "The recovery copy opens as soon as the current input is finished."
RESTORE_FAILED :: "The recovery copy could not be restored."
NOT_KEPT :: "Recovery copy not kept"

@(private)
words :: proc(q: Question, f: Facts, buffer: []u8) -> (string, string) {
	switch q {
	case .Changed_File:
		timestamp := time.unix(f.saved_at, 0)
		year, month, day := time.date(timestamp)
		hour, minute, _ := time.clock(timestamp)
		changed := " The file has changed since then." if f.file_changed else ""
		message := fmt.bprintf(buffer, "They were kept on %d %v %d at %02d:%02d UTC.%s Copies available: %d.",
			day, month, year, hour, minute, changed, f.count)
		return "Unsaved changes were found", message
	case .Untitled:
		return "Unsaved work without a file was found", fmt.bprintf(buffer, "Copies available: %d.", f.count)
	case .Not_Kept:
		return NOT_KEPT, recovery.error_text(f.reason)
	}
	return "", ""
}
