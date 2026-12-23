package lasso

import "base:runtime"
import "core:unicode/utf8"

Allocator :: runtime.Allocator

// Error separates unavailability from hard failures. Missing_Block means a
// hit text block is absent from the snapshot (the controller retries);
// everything else is a hard error that never reads as "no text".
Error :: enum u8 {
	None,
	Missing_Block, // a hit block is not in the snapshot
	Invalid_Utf8, // a selected block is malformed
	Invalid_Data, // duplicate block IDs or invalid target or segment kinds
	Overflow, // a count, size or token would wrap
	Out_Of_Memory,
}

Target_Kind :: enum u8 {
	Text,
	Media,
}

// Target is one hit-testable box. Text carries a block id and a half-open
// block-local byte span (a reversed span is legal input); media carries its
// own id. Text and media ids live in independent namespaces.
Target :: struct {
	box:      Box,
	kind:     Target_Kind,
	id:       u64,
	from, to: uint,
}

// Block is one complete block string of a text snapshot.
Block :: struct {
	id:   u64,
	text: string,
}

// Frame borrows an ordered target slice with the surface revision the host
// certifies it for.
Frame :: struct {
	revision: u64,
	targets:  []Target,
}

// Snapshot borrows complete block strings with the revision they belong to.
Snapshot :: struct {
	revision: u64,
	blocks:   []Block,
}

Text_Range :: struct {
	id:       u64,
	from, to: uint,
}

// Selection is owned by its caller. ranges, text and media were allocated
// from `allocator`; selection_destroy frees them and zeros the value.
Selection :: struct {
	ranges:    []Text_Range,
	text:      string,
	media:     []u64,
	crop:      Box,
	has_crop:  bool,
	allocator: Allocator,
}

selection_destroy :: proc(s: ^Selection) {
	if len(s.ranges) > 0 {
		delete(s.ranges, s.allocator)
	}
	if len(s.text) > 0 {
		delete(s.text, s.allocator)
	}
	if len(s.media) > 0 {
		delete(s.media, s.allocator)
	}
	s^ = {}
}

// Checked, zeroed allocation. Zero length is nil without touching the
// allocator.
@(private)
alloc_n :: proc($T: typeid, n: uint, a: Allocator) -> (out: []T, err: Error) {
	if n == 0 {
		return nil, .None
	}
	if n > uint(max(int)) / uint(size_of(T)) {
		return nil, .Overflow
	}
	buf, e := make([]T, int(n), a)
	if e != nil {
		return nil, .Out_Of_Memory
	}
	return buf, .None
}

@(private)
free_n :: proc(s: []$T, a: Allocator) {
	if len(s) > 0 {
		delete(s, a)
	}
}

@(private)
add_checked :: proc "contextless" (x, y: uint) -> (uint, bool) {
	if y > max(uint) - x {
		return 0, false
	}
	return x + y, true
}

@(private)
Group :: struct {
	id:     u64,
	lo, hi: uint, // envelope, then the expanded range
	block:  int,
}

// Overlap_Predicate decides whether one target box is hit by the polygon. user is
// borrowed only for the duration of the filter_hits_with call.
Overlap_Predicate :: proc(poly: []Point, box: Box, user: rawptr) -> bool

// filter_hits_with returns the targets that pred accepts, in target order. The
// caller owns hits and frees them with delete(hits, a). No hits is nil. A polygon
// of fewer than three samples, or no targets, is a successful empty result that
// neither calls pred nor allocates. Otherwise pred runs once per target in order.
// A nil pred is Invalid_Data.
filter_hits_with :: proc(poly: []Point, targets: []Target, pred: Overlap_Predicate, user: rawptr, a: Allocator) -> (hits: []Target, err: Error) {
	if pred == nil {
		return nil, .Invalid_Data
	}
	if len(poly) < 3 || len(targets) == 0 {
		return nil, .None
	}
	hit := alloc_n(bool, uint(len(targets)), a) or_return
	defer free_n(hit, a)
	count: uint
	for t, i in targets {
		if pred(poly, t.box, user) {
			hit[i] = true
			count += 1
		}
	}
	hits = alloc_n(Target, count, a) or_return
	n := 0
	for t, i in targets {
		if hit[i] {
			hits[n] = t
			n += 1
		}
	}
	return hits, .None
}

@(private)
default_overlap :: proc(poly: []Point, box: Box, _: rawptr) -> bool {
	return overlaps(poly, box)
}

// filter_hits is filter_hits_with over the closed-polygon overlap test.
filter_hits :: proc(poly: []Point, targets: []Target, a: Allocator) -> (hits: []Target, err: Error) {
	return filter_hits_with(poly, targets, default_overlap, nil, a)
}

// extract builds the selection for the targets that filter_hits accepts,
// atomically: any error returns the zero Selection and frees everything it
// staged. No hits (including a polygon of fewer than three samples) is a
// successful empty selection. Hits keep target order; text is grouped by the
// first hit of each block; every distinct hit block is resolved once. A reversed
// span collapses at its own start before merging.
extract :: proc(poly: []Point, targets: []Target, blocks: []Block, a: Allocator) -> (sel: Selection, err: Error) {
	sel.allocator = a
	hits, hits_err := filter_hits(poly, targets, a)
	if hits_err != .None {
		return {}, hits_err
	}
	defer free_n(hits, a)
	if len(hits) == 0 {
		return sel, .None
	}

	crop := hits[0].box
	text_hits, media_hits: uint
	for t in hits {
		crop = Box{min(crop.x0, t.box.x0), min(crop.y0, t.box.y0), max(crop.x1, t.box.x1), max(crop.y1, t.box.y1)}
		// Exhaustive on kind: a corrupted enum value is invalid data, never
		// silently counted as media, so the counts always match the fills.
		switch t.kind {
		case .Text:
			text_hits += 1
		case .Media:
			media_hits += 1
		case:
			return {}, .Invalid_Data
		}
	}

	groups, group_err := alloc_n(Group, text_hits, a)
	if group_err != .None {
		return {}, group_err
	}
	defer free_n(groups, a)
	count: uint
	for t in hits {
		if t.kind != .Text {
			continue
		}
		// A reversed span collapses at its own start.
		to := max(t.from, t.to)
		found := false
		for g in 0 ..< count {
			if groups[g].id == t.id {
				groups[g].lo = min(groups[g].lo, t.from)
				groups[g].hi = max(groups[g].hi, to)
				found = true
				break
			}
		}
		if !found {
			groups[count] = Group{t.id, t.from, to, -1}
			count += 1
		}
	}

	// Resolve, validate and expand each distinct block once.
	total: uint
	for g in 0 ..< count {
		grp := &groups[g]
		matches := 0
		for b, bi in blocks {
			if b.id == grp.id {
				matches += 1
				grp.block = bi
			}
		}
		if matches == 0 {
			return {}, .Missing_Block
		}
		if matches > 1 {
			return {}, .Invalid_Data
		}
		text := blocks[grp.block].text
		if !utf8.valid_string(text) {
			return {}, .Invalid_Utf8
		}
		grp.lo, grp.hi = expand_valid(text, grp.lo, grp.hi)
		ok: bool
		total, ok = add_checked(total, grp.hi - grp.lo)
		if !ok {
			return {}, .Overflow
		}
		if g > 0 {
			total, ok = add_checked(total, 1)
			if !ok {
				return {}, .Overflow
			}
		}
	}

	ranges, ranges_err := alloc_n(Text_Range, count, a)
	if ranges_err != .None {
		return {}, ranges_err
	}
	media, media_err := alloc_n(u64, media_hits, a)
	if media_err != .None {
		free_n(ranges, a)
		return {}, media_err
	}
	bytes, bytes_err := alloc_n(u8, total, a)
	if bytes_err != .None {
		free_n(ranges, a)
		free_n(media, a)
		return {}, bytes_err
	}
	cursor := 0
	for g in 0 ..< count {
		grp := groups[g]
		if g > 0 {
			bytes[cursor] = '\n'
			cursor += 1
		}
		piece := blocks[grp.block].text[grp.lo:grp.hi]
		copy(bytes[cursor:], piece)
		cursor += len(piece)
		ranges[g] = Text_Range{grp.id, grp.lo, grp.hi}
	}
	m := 0
	for t in hits {
		if t.kind == .Media {
			media[m] = t.id
			m += 1
		}
	}
	sel.ranges = ranges
	sel.text = string(bytes)
	sel.media = media
	sel.crop = crop
	sel.has_crop = true
	return sel, .None
}
