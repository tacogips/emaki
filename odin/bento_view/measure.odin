#+build darwin
#+private
package bento_view

// CoreText measurement for the headless layout. The interaction package asks its Measurer
// for the advance of an unwrapped line and for the longest prefix that fits. Both answers
// come from one shaped Gekko text.Line: width is the typographic advance (plus the faux
// bold extra), and fit scans the composed caret stops, never splitting a composed
// character, so combining marks and joined sequences stay whole. Results are cached by
// content, size and weight in bounded storage.
//
// A Measurer has no error result. A native failure latches `failed` and answers zero; the
// painter rejects the affected scene before encoding and the host reinstalls the measurer,
// which invalidates the view's layout before the retry.

import "base:runtime"
import gtext "../../vendor/gekko/text"

MEASURE_BUCKETS :: 2048 // power of two
FIT_TOLERANCE :: f32(0.001)

// BOLD_EXTRA is the width added by the faux semibold (a second sprite drawn this far right).
// Gekko text has no weight selection; see implementation.md.
BOLD_EXTRA :: f32(0.4)

Stop_Pair :: struct {
	off: int,
	x:   f32,
}

Measure_Entry :: struct {
	hash:               u64,
	text_off, text_len: int,
	size:               f32,
	bold:               bool,
	width:              f32,
	stop_off, stop_len: int,
	next:               int,
}

Measure_Cache :: struct {
	alloc:       runtime.Allocator,
	stats:       ^Painter_Stats,
	entries:     [dynamic]Measure_Entry,
	text:        [dynamic]u8,
	stops:       [dynamic]Stop_Pair,
	table:       []int,
	max_entries: int,
	max_bytes:   int,
	failed:      bool,
	fail_err:    gtext.Error,
	ready:       bool,
}

measure_init :: proc(c: ^Measure_Cache, alloc: runtime.Allocator, stats: ^Painter_Stats, max_entries, max_bytes: int) -> Status {
	c^ = {}
	c.alloc = alloc
	c.stats = stats
	c.max_entries = max_entries
	c.max_bytes = max_bytes
	c.entries = make([dynamic]Measure_Entry, 0, 0, alloc)
	c.text = make([dynamic]u8, 0, 0, alloc)
	c.stops = make([dynamic]Stop_Pair, 0, 0, alloc)
	table, err := make([]int, MEASURE_BUCKETS, alloc)
	if err != nil {
		return .Allocation_Failed
	}
	for i in 0 ..< len(table) {
		table[i] = -1
	}
	c.table = table
	c.ready = true
	return .Ok
}

measure_destroy :: proc(c: ^Measure_Cache) {
	delete(c.stops)
	delete(c.text)
	delete(c.entries)
	if c.table != nil {
		delete(c.table, c.alloc)
	}
	c^ = {}
}

measure_flush :: proc(c: ^Measure_Cache) {
	clear(&c.entries)
	clear(&c.text)
	clear(&c.stops)
	for i in 0 ..< len(c.table) {
		c.table[i] = -1
	}
	c.stats.measure_flushes += 1
}

@(private)
measure_hash :: proc(text: string, size: f32, bold: bool) -> u64 {
	h := u64(0xcbf29ce484222325)
	for i in 0 ..< len(text) {
		h = (h ~ u64(text[i])) * 0x100000001b3
	}
	h = (h ~ u64(transmute(u32)size)) * 0x100000001b3
	b: u64 = 1 if bold else 0
	h = (h ~ b) * 0x100000001b3
	return h
}

@(private)
measure_get :: proc(c: ^Measure_Cache, text: string, size: f32, bold: bool) -> (idx: int, ok: bool) {
	if c == nil || !c.ready {
		return -1, false
	}
	h := measure_hash(text, size, bold)
	bucket := int(h & u64(len(c.table) - 1))
	for i := c.table[bucket]; i >= 0; i = c.entries[i].next {
		e := &c.entries[i]
		if e.hash == h && e.size == size && e.bold == bold && string(c.text[e.text_off:e.text_off + e.text_len]) == text {
			c.stats.measure_hits += 1
			return i, true
		}
	}
	c.stats.measure_misses += 1

	line: gtext.Line
	if err := gtext.line_init(&line, text, "", f64(size), c.alloc); err != .None {
		c.failed = true
		c.fail_err = err
		return -1, false
	}
	defer gtext.line_destroy(&line)
	c.stats.native_measures += 1
	m := gtext.line_metrics(&line)
	stops := gtext.line_stops(&line)

	max_stops := c.max_bytes / size_of(Stop_Pair)
	if len(c.entries) >= c.max_entries || len(text) > c.max_bytes - len(c.text) || len(stops) > max_stops - len(c.stops) {
		measure_flush(c)
		bucket = int(h & u64(len(c.table) - 1))
		if len(text) > c.max_bytes || len(stops) > max_stops {
			c.failed = true
			return -1, false
		}
	}

	text_off, stop_off, n_entries := len(c.text), len(c.stops), len(c.entries)
	good := true
	for i in 0 ..< len(text) {
		if _, e := append(&c.text, text[i]); e != nil {
			good = false
			break
		}
	}
	if good {
		for s in stops {
			if _, e := append(&c.stops, Stop_Pair{off = s.byte_offset, x = f32(s.primary)}); e != nil {
				good = false
				break
			}
		}
	}
	extra: f32 = BOLD_EXTRA if bold else 0
	if good {
		entry := Measure_Entry {
			hash     = h,
			text_off = text_off,
			text_len = len(text),
			size     = size,
			bold     = bold,
			width    = f32(m.advance) + extra,
			stop_off = stop_off,
			stop_len = len(stops),
			next     = c.table[bucket],
		}
		if _, e := append(&c.entries, entry); e != nil {
			good = false
		}
	}
	if !good {
		resize(&c.text, text_off)
		resize(&c.stops, stop_off)
		resize(&c.entries, n_entries)
		c.failed = true
		return -1, false
	}
	c.table[bucket] = n_entries
	return n_entries, true
}

measure_width_proc :: proc(user: rawptr, text: string, size: f32, bold: bool) -> f32 {
	c := (^Measure_Cache)(user)
	if len(text) == 0 {
		return 0
	}
	idx, ok := measure_get(c, text, size, bold)
	if !ok {
		return 0
	}
	return c.entries[idx].width
}

// measure_fit_proc: byte length of the longest prefix, ending at a composed stop, whose
// width is at most max_width; 0 when none fits. A candidate short of the whole text is
// accepted only when the independently shaped prefix also fits, so kerning or ligatures at
// the break cannot overflow the slot.
measure_fit_proc :: proc(user: rawptr, text: string, size: f32, bold: bool, max_width: f32) -> int {
	c := (^Measure_Cache)(user)
	if len(text) == 0 || !(max_width >= 0) {
		return 0
	}
	limit := len(text) + 1
	for {
		idx, ok := measure_get(c, text, size, bold)
		if !ok {
			return 0
		}
		e := c.entries[idx]
		extra: f32 = BOLD_EXTRA if bold else 0
		best := 0
		for k in 0 ..< e.stop_len {
			s := c.stops[e.stop_off + k]
			if s.x + extra <= max_width + FIT_TOLERANCE && s.off > best && s.off < limit && s.off <= len(text) {
				best = s.off
			}
		}
		if best == 0 || best == len(text) {
			return best
		}
		if measure_width_proc(user, text[:best], size, bold) <= max_width + FIT_TOLERANCE {
			return best
		}
		if c.failed {
			return 0
		}
		limit = best
	}
}
