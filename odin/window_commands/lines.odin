#+build darwin
package emaki_window_commands

import "core:bytes"

// Splits a byte stream into lines as the chunks arrive. The buffer is owned: push appends, next
// hands out views into it, and compact drops what was handed out. A view dies at the next push,
// compact or destroy.
Lines :: struct {
	data:     [dynamic]u8, // released by lines_destroy
	start:    int, // first byte of the pending line
	scan:     int, // first byte not yet searched for a newline, at least start
	examined: int, // bytes searched for a newline, over the whole stream
}

lines_destroy :: proc(l: ^Lines) {
	delete(l.data)
	l^ = {}
}

// False when the buffer cannot grow: the stream cannot be continued.
lines_push :: proc(l: ^Lines, chunk: []u8) -> bool {
	_, err := append(&l.data, ..chunk)
	return err == nil
}

// The next complete line, its newline included.
lines_next :: proc(l: ^Lines) -> (line: []u8, ok: bool) {
	idx := bytes.index_byte(l.data[l.scan:], '\n')
	if idx < 0 {
		l.examined += len(l.data) - l.scan
		l.scan = len(l.data)
		return nil, false
	}
	l.examined += idx + 1
	end := l.scan + idx + 1
	line = l.data[l.start:end]
	l.start = end
	l.scan = end
	return line, true
}

// Moves the pending line to the front and returns its length.
lines_compact :: proc(l: ^Lines) -> int {
	if l.start > 0 {
		remaining := len(l.data) - l.start
		copy(l.data[:remaining], l.data[l.start:])
		resize(&l.data, remaining)
		l.scan -= l.start
		l.start = 0
	}
	return len(l.data)
}

// The unterminated line left at the end of the stream, empty when there is none.
lines_rest :: proc(l: ^Lines) -> []u8 {
	return l.data[l.start:]
}
