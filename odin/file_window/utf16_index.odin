package file_window

// Bounded work for the committed text path: the work counters, the edit range that AppKit
// reported since the last sync and a checkpointed map between UTF-16 positions and UTF-8
// bytes of the committed text.

import "base:runtime"

// Work of the committed text path since the caller last cleared it. For observation.
Sync_Work :: struct {
	converted_bytes: int, // bytes converted from the control
	compared_bytes:  int, // bytes of both sides handed to change_between
	scanned_bytes:   int, // bytes walked to translate positions
	index_bytes:     int, // bytes walked to keep the index
	index_points:    int, // checkpoints moved to keep the index
	caret_lookups:   int, // caret positions translated
	full_syncs:      int, // syncs that converted the whole control
}

// ---------------------------------------------------------------------------
// The edited range

// The one replacement, in UTF-16 units, that turns the last synced text into the control's
// text: old_units at start became new_units. The zero value means the range is not known.
Pending_Edit :: struct {
	known, dirty:                 bool,
	start, old_units, new_units: int,
}

// Widen the pending replacement by one more edit of the current text: new_units now stand
// at location where new_units - delta units were.
pending_note :: proc "contextless" (p: ^Pending_Edit, location, new_units, delta: int) {
	old_units := new_units - delta
	if !p.known || location < 0 || new_units < 0 || old_units < 0 {
		p.known = false
		return
	}
	if !p.dirty {
		p^ = {true, true, location, old_units, new_units}
		return
	}
	current_end := p.start + p.new_units
	end := max(current_end, location + old_units)
	start := min(p.start, location)
	old_end := p.start + p.old_units + (end - current_end)
	p^ = {true, true, start, old_end - start, end - start + delta}
}

// ---------------------------------------------------------------------------
// The position index

INDEX_STRIDE :: 256

Utf16_Point :: struct {
	byte, unit: int,
}

// Checkpoints at scalar boundaries, about INDEX_STRIDE bytes apart. The position 0 is
// implied. The owner calls index_destroy.
Utf16_Index :: struct {
	points:       [dynamic]Utf16_Point,
	bytes, units: int,
	valid:        bool,
}

index_destroy :: proc(ix: ^Utf16_Index) {
	delete(ix.points)
	ix^ = {}
}

// Append checkpoints for text[from.byte:end] and return the units up to end.
@(private)
index_walk :: proc(points: ^[dynamic]Utf16_Point, text: string, from: Utf16_Point, end: int) -> (unit: int, ok: bool) {
	last := from.byte
	unit = from.unit
	for r, i in text[from.byte:end] {
		at := from.byte + i
		if at - last >= INDEX_STRIDE {
			if _, err := append(points, Utf16_Point{at, unit}); err != nil {
				return 0, false
			}
			last = at
		}
		unit += 2 if r >= 0x10000 else 1
	}
	return unit, true
}

// Index the whole text. False leaves the index invalid.
index_build :: proc(ix: ^Utf16_Index, text: string, allocator: runtime.Allocator, work: ^Sync_Work) -> bool {
	ix.valid = false
	if ix.points.allocator.procedure == nil {
		ix.points.allocator = allocator
	}
	clear(&ix.points)
	units, ok := index_walk(&ix.points, text, {}, len(text))
	work.index_bytes += len(text)
	if !ok {
		return false
	}
	ix.bytes, ix.units, ix.valid = len(text), units, true
	return true
}

// The number of checkpoints for which before holds. before is true for a prefix.
@(private)
index_count :: proc(points: []Utf16_Point, limit: int, by_unit: bool) -> int {
	low, high := 0, len(points)
	for low < high {
		mid := (low + high) / 2
		value := points[mid].unit if by_unit else points[mid].byte
		if value <= limit {
			low = mid + 1
		} else {
			high = mid
		}
	}
	return low
}

// The byte of a UTF-16 position in the indexed text. Refuses a position inside a surrogate
// pair or past the end.
index_lookup :: proc(ix: ^Utf16_Index, text: string, unit: int, work: ^Sync_Work) -> (offset: int, ok: bool) {
	if !ix.valid || unit < 0 || unit > ix.units {
		return 0, false
	}
	base: Utf16_Point
	if n := index_count(ix.points[:], unit, true); n > 0 {
		base = ix.points[n - 1]
	}
	walked, found := utf16_to_byte(text[base.byte:], uint(unit - base.unit))
	work.scanned_bytes += int(walked)
	return base.byte + int(walked), found
}

// Follow a replacement: the bytes from..old_to, old_units long, became new_bytes bytes,
// new_units long. text is the text after it. False leaves the index invalid.
index_replace :: proc(ix: ^Utf16_Index, text: string, from, old_to, new_bytes, old_units, new_units: int, work: ^Sync_Work) -> bool {
	if !ix.valid {
		return false
	}
	ix.valid = false
	n := len(ix.points)
	i := index_count(ix.points[:], from, false) // kept
	j := max(i, index_count(ix.points[:], old_to - 1, false)) // the first that moves
	byte_delta := new_bytes - (old_to - from)
	unit_delta := new_units - old_units
	if byte_delta != 0 || unit_delta != 0 {
		for &p in ix.points[j:] {
			p.byte += byte_delta
			p.unit += unit_delta
		}
		work.index_points += n - j
	}
	total := ix.bytes + byte_delta
	if total != len(text) {
		return false
	}
	base: Utf16_Point
	if i > 0 {
		base = ix.points[i - 1]
	}
	fresh := make([dynamic]Utf16_Point, ix.points.allocator)
	defer delete(fresh)
	for {
		end := ix.points[j].byte if j < n else total
		clear(&fresh)
		if _, ok := index_walk(&fresh, text, base, end); !ok {
			return false
		}
		work.index_bytes += end - base.byte
		if j == n {
			break
		}
		// Checkpoints do not crowd together after deletions.
		last := fresh[len(fresh) - 1].byte if len(fresh) > 0 else base.byte
		if end - last >= INDEX_STRIDE / 2 {
			break
		}
		if len(fresh) > 0 {
			pop(&fresh)
			break
		}
		j += 1
	}
	count := i + len(fresh) + (n - j)
	moved := n - j if i + len(fresh) != j else 0
	if count > n {
		if resize(&ix.points, count) != nil {
			return false
		}
		copy(ix.points[i + len(fresh):], ix.points[j:n])
	} else {
		copy(ix.points[i + len(fresh):], ix.points[j:n])
		resize(&ix.points, count) // shrinking cannot fail
	}
	copy(ix.points[i:], fresh[:])
	work.index_points += moved
	ix.bytes, ix.units, ix.valid = total, ix.units + unit_delta, true
	return true
}
