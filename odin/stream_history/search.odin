package emaki_stream_history

import "core:strings"
import "../stream"

@(private)
searchable :: proc(query: string) -> bool {
	return len(query) > 0 && !strings.contains_any(query, "\r\n")
}

// Appends non-overlapping, case-sensitive hits intersecting [from, to).
// The caller owns out. False indicates invalid bounds or an allocation failure.
hits_in :: proc(content: string, line_start, from, to: int, query: string, out: ^[dynamic][2]int) -> bool {
	if out == nil || line_start < 0 || from < 0 || to < from || to > len(content) {return false}
	if !searchable(query) || from == to {return true}
	at := max(line_start, from - len(query) + 1)
	end := to + min(len(content) - to, len(query) - 1)
	for at < to {
		offset := strings.index(content[at:end], query)
		if offset < 0 {break}
		start := at + offset
		if start >= to {break}
		at = start + len(query)
		if _, err := append(out, [2]int{start, at}); err != nil {return false}
	}
	return true
}

count_hits :: proc(h: ^stream.Stream, query: string) -> int {
	if h == nil || !searchable(query) {return 0}
	total := 0
	for i in 0 ..< stream.stream_count(h) {
		entry, ok := stream.stream_entry_at(h, i)
		if !ok {continue}
		left := entry.content
		for len(left) >= len(query) {
			offset := strings.index(left, query)
			if offset < 0 {break}
			if total == max(int) {return total}
			total += 1
			left = left[offset + len(query):]
		}
	}
	return total
}
