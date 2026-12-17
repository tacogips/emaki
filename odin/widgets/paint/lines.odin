#+build darwin
package paint

import "base:runtime"
import widgets ".."
import text "../../gekko/text"

// Scratch lines stay at stable addresses until the render preparation finishes.
// The initialized prefix is the only set of owners released on failure.
@(private)
Lines :: struct {
	allocator: runtime.Allocator,
	lines: []text.Line,
	metrics: []widgets.Metric,
	owners: []int,
	initialized: int,
}

@(private)
lines_destroy :: proc(s: ^Lines) {
	if s == nil { return }
	for i := s.initialized-1; i >= 0; i -= 1 { text.line_destroy(&s.lines[i]) }
	delete(s.owners, s.allocator)
	delete(s.metrics, s.allocator)
	delete(s.lines, s.allocator)
	s^ = {}
}

// rows must already have passed widgets.validate; no input is retained.
@(private)
lines_init :: proc(s: ^Lines, rows: []widgets.Row, count: int, family: string, size: f64, allocator: runtime.Allocator) -> widgets.Error {
	s^ = {allocator = allocator}
	if count < 0 || count > max(int)/size_of(text.Line) || count > max(int)/size_of(widgets.Metric) { return .Capacity }
	if count == 0 {
		for row in rows {
			if len(row.items) != 0 { return .Invalid_Count }
		}
		return .None
	}
	alloc_err: runtime.Allocator_Error
	s.lines, alloc_err = make([]text.Line, count, allocator)
	if alloc_err != nil { return .Allocation }
	s.metrics, alloc_err = make([]widgets.Metric, count, allocator)
	if alloc_err != nil { lines_destroy(s); return .Allocation }
	s.owners, alloc_err = make([]int, count, allocator)
	if alloc_err != nil { lines_destroy(s); return .Allocation }
	// Font and size are fixed within one publication. Adjacent equal UTF-8
	// labels can borrow one shaped owner, even across an empty row. Only
	// numeric indices survive this loop. Each item still gets its metrics.
	previous: string
	i := 0
	for row in rows {
		for item in row.items {
			if i == count { lines_destroy(s); return .Invalid_Count }
			if i == 0 || item.label != previous {
				err := text.line_init(&s.lines[s.initialized], item.label, family, size, allocator)
				if err != .None {
					lines_destroy(s)
					if err == .Allocation { return .Allocation }
					return .Text
				}
				s.initialized += 1
				previous = item.label
			}
			s.owners[i] = s.initialized - 1
			m := text.line_metrics(&s.lines[s.owners[i]])
			s.metrics[i] = {m.advance, m.height}
			i += 1
		}
	}
	if i != count { lines_destroy(s); return .Invalid_Count }
	return .None
}
