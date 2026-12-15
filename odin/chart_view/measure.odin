#+build darwin
#+private
package chart_view

// CoreText measurement for the headless layout. The interaction package asks its Measurer
// for the advance of an unwrapped line and for the longest prefix that fits. Both answers
// come from one shaped Gekko text.Line: width is the typographic advance, and fit scans the
// composed caret stops (never splitting a composed character, so combining marks and joined
// sequences stay whole; zero when not even the first fits). The shaped results are cached by
// content and size in bounded storage. Measurement never touches submitted GPU storage.
//
// A Measurer has no error result. A native failure latches `failed` and answers zero; the
// painter rejects the affected scene before encoding and reinstalls the measurer, which
// invalidates the chart's cached metrics before the retry.

import "base:runtime"
import gtext "../../vendor/gekko/text"

MEASURE_BUCKETS :: 2048 // power of two
FIT_TOLERANCE :: f32(0.001)

Stop_Pair :: struct {
	off: int, // byte offset of a composed caret stop
	x:   f32, // primary caret position from the pen origin
}

Measure_Entry :: struct {
	hash:               u64,
	text_off, text_len: int,
	size:               f32,
	width:              f32,
	stop_off, stop_len: int,
	next:               int, // chain in the bucket, -1 ends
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
	failed:      bool, // a native failure answered zero since the last reset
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

// Drops every entry. Nothing refers to an entry after a measure call returns.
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
measure_hash :: proc(text: string, size: f32) -> u64 {
	h := u64(0xcbf29ce484222325)
	for i in 0 ..< len(text) {
		h = (h ~ u64(text[i])) * 0x100000001b3
	}
	h = (h ~ u64(transmute(u32)size)) * 0x100000001b3
	return h
}

// measure_get returns the entry index of (text, size), shaping it on a miss.
@(private)
measure_get :: proc(c: ^Measure_Cache, text: string, size: f32) -> (idx: int, ok: bool) {
	if c == nil || !c.ready {
		return -1, false
	}
	h := measure_hash(text, size)
	bucket := int(h & u64(len(c.table) - 1))
	for i := c.table[bucket]; i >= 0; i = c.entries[i].next {
		e := &c.entries[i]
		if e.hash == h && e.size == size && string(c.text[e.text_off:e.text_off + e.text_len]) == text {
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
			c.failed = true // one item beyond the hard limit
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
	if good {
		entry := Measure_Entry {
			hash     = h,
			text_off = text_off,
			text_len = len(text),
			size     = size,
			width    = f32(m.advance),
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

measure_width_proc :: proc(user: rawptr, text: string, size: f32) -> f32 {
	c := (^Measure_Cache)(user)
	if len(text) == 0 {
		return 0
	}
	idx, ok := measure_get(c, text, size)
	if !ok {
		return 0
	}
	return c.entries[idx].width
}

// measure_fit_proc: byte length of the longest prefix, ending at a composed stop, whose
// width is at most max_width; 0 when none fits.
//
// A caret stop of the full line is only a candidate. Shaping the prefix on its own can
// differ at the break (kerning, ligatures, joined sequences), so a candidate short of the
// whole text is accepted only when the independently shaped prefix also measures at most
// max_width; otherwise the next smaller stop is tried. Measuring the prefix may flush the
// cache, so the entry is looked up again for every candidate and never held across calls.
measure_fit_proc :: proc(user: rawptr, text: string, size: f32, max_width: f32) -> int {
	c := (^Measure_Cache)(user)
	if len(text) == 0 || !(max_width >= 0) {
		return 0
	}
	limit := len(text) + 1 // exclusive upper bound of the next candidate
	for {
		idx, ok := measure_get(c, text, size)
		if !ok {
			return 0
		}
		e := c.entries[idx]
		best := 0
		for k in 0 ..< e.stop_len {
			s := c.stops[e.stop_off + k]
			if s.x <= max_width + FIT_TOLERANCE && s.off > best && s.off < limit && s.off <= len(text) {
				best = s.off
			}
		}
		if best == 0 || best == len(text) {
			return best // none fits, or the whole text fits by its own entry
		}
		if measure_width_proc(user, text[:best], size) <= max_width + FIT_TOLERANCE {
			return best
		}
		if c.failed {
			return 0
		}
		limit = best
	}
}
