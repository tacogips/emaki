#+build darwin
package terminal_view

import text "../../../vendor/gekko/text"

// Only valid UTF-8 is supplied by the terminal. Count in the same device-independent
// units as push_display. Never construct a projected string or allocate a layout.
accept_row :: proc(prompt, before, insert, after: string) -> bool {
	return row_fits(prompt, before, insert, after, text.MAX_TEXT_BYTES)
}

@(private)
row_fits :: proc(prompt, before, insert, after: string, limit: int) -> bool {
	parts := [4]string{prompt, before, insert, after}
	// Each input byte occupies at least one output byte and at most four.
	// This also bounds the unexpanded IME tail. Most keystrokes need no scan.
	left := limit
	for part in parts {
		if len(part) > left {
			return false
		}
		left -= len(part)
	}
	if limit-left <= limit / TAB_STOP {
		return true
	}
	column := 0
	for part in parts {
		for r in part {
			if r == '\t' {
				n := TAB_STOP - column % TAB_STOP
				left -= n - 1
				column += n
			} else if needs_replacement(r) {
				// Replaced controls occupy one, two or three UTF-8 bytes.
				raw := 1 if r < 0x80 else (2 if r < 0x800 else 3)
				left -= len(REPLACEMENT) - raw
				column += 1
			} else {
				column += cell_width(r)
			}
			if left < 0 {
				return false
			}
		}
	}
	return true
}
