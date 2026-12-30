#+build darwin
package rich_paint

import "core:mem"
import rich "../rich"
import rl "../rich_layout"

// Segments are keyed by (line, bytes), with one class shared by all wraps.
// Justified blocks and segments overlapping a font-size span are sized.
// The caller owns the returned array and releases it with delete.
// lifetime: the caller lends store and rows only for this call.
classify_rows :: proc(store: ^rich.Rich_Store, rows: []rl.Row, allocator: mem.Allocator) -> ([dynamic]Segment_Class, Error) {
	return classify_rows_counted(store, rows, allocator, nil)
}

@(private)
Class_Audit :: struct {
	segments, span_tests: int,
}

// lifetime: the caller owns the store, rows and optional audit for the call.
@(private)
classify_rows_counted :: proc(store: ^rich.Rich_Store, rows: []rl.Row, allocator: mem.Allocator, audit: ^Class_Audit) -> ([dynamic]Segment_Class, Error) {
	spans := rich.spans(store)
	out, merr := make([dynamic]Segment_Class, 0, len(rows), allocator)
	if merr != nil {
		return nil, .Out_Of_Memory
	}
	for row in rows {
		if row.block.present {
			continue
		}
		n := len(out)
		if n > 0 && out[n - 1].line == row.visual.line && out[n - 1].bytes == row.segment {
			continue // another wrap of the same segment
		}
		when ODIN_TEST {if audit != nil {audit.segments += 1}}
		sized := rich.block(store, row.visual.line).align == .Justify
		if !sized {
			for s in spans {
				when ODIN_TEST {if audit != nil {audit.span_tests += 1}}
				if s.font_size.present && s.from < s.to && max(s.from, row.segment.from) < min(s.to, row.segment.to) {
					sized = true
					break
				}
			}
		}
		if _, aerr := append(&out, Segment_Class{line = row.visual.line, bytes = row.segment, sized = sized}); aerr != nil {
			delete(out)
			return nil, .Out_Of_Memory
		}
	}
	return out, .None
}
