// Package heightmap is a sparse line-height map: fixed-height rows with sparse
// widget spacing (above/below) and custom text heights.
//
// Port of crates/emaki-core/src/heightmap.rs at commit 6937479. It has no
// rendering, IO or Lean dependency at runtime. See design.md for the contract.
//
// Ownership: the caller owns a Heightmap. Initialize with `init`, release with
// `destroy` (use `defer destroy(&hm)`). The allocator passed to `init` must
// outlive the map. Plain struct assignment aliases storage; use `clone` for a
// deep copy. Fields are package-controlled: read through the query procedures
// and mutate only through the setters.
//
// Except for try_init_heights and try_init_uniform, allocation is fail-fast: allocation failure or size overflow traps.
// Floating point: binary32 intermediates, source grouping, no reassociation.
package heightmap

import "base:runtime"
import "core:math"
import "core:slice"

#assert(size_of(uint) == 8, "heightmap assumes 64-bit uint (Rust usize)")

// Absolute binary32 epsilon, 2^-23 (Rust f32::EPSILON).
EPSILON :: f32(1.1920928955078125e-7)

// 2^64 as binary32: smallest value that saturates a float->uint cast.
@(private)
UINT_LIMIT :: f32(18446744073709551616.0)

Line_Region :: enum u8 {
	Above = 0,
	Text  = 1,
	Below = 2,
}

// Sparse spacing/override for one zero-based line. When has_text_height is
// false, text_height must be zero.
Block_Entry :: struct {
	line:            uint,
	above:           f32,
	below:           f32,
	has_text_height: bool,
	text_height:     f32,
}

// A (line, height) custom text height request.
Text_Update :: struct {
	line:   uint,
	height: f32,
}

Heightmap :: struct {
	height_px: f32, // H
	lines:     uint, // N
	rev:       u64,
	blocks:    [dynamic]Block_Entry, // sorted, unique, normalized
	prefix:    [dynamic]f32, // len == len(blocks) + 1
	ready:     bool, // false for a zeroed (uninitialized) struct
}

// ---------------------------------------------------------------------------
// Lifetime

// init prepares a fresh (zeroed or destroyed) destination. Replaces Rust
// `Heightmap::new`. Precondition: hm is not already initialized; init on a live
// map would leak its storage, so it traps. Call destroy first.
init :: proc(hm: ^Heightmap, default_height: f32, allocator := context.allocator) {
	ensure(!hm.ready, "heightmap already initialized; call destroy first")
	ensure(valid_height(default_height), "Invalid line height")
	hm^ = {}
	hm.height_px = default_height
	hm.blocks = make_dyn(Block_Entry, 0, allocator)
	hm.prefix = make_dyn(f32, 1, allocator)
	append(&hm.prefix, 0)
	hm.ready = true
}

// Construct the same map as init, set_line_count and set_text_heights
// with one update per line in ascending order. Both arrays are private until
// the prefix is complete. A failed allocation leaves the destination untouched.
@(require_results)
try_init_heights :: proc(hm: ^Heightmap, h: f32, heights: []f32, allocator := context.allocator) -> bool {
	ensure(!hm.ready, "heightmap already initialized")
	ensure(valid_height(h), "Invalid line height")
	count := 0
	for x in heights {
		if valid_height(x) && abs(x - h) > EPSILON {count += 1}
	}
	if count > max(int) / size_of(Block_Entry) {return false}
	blocks, berr := make([dynamic]Block_Entry, 0, count, allocator)
	if berr != nil {return false}
	prefix, perr := make([dynamic]f32, 0, count + 1, allocator)
	if perr != nil {
		delete(blocks)
		return false
	}
	for x, i in heights {
		if valid_height(x) && abs(x - h) > EPSILON {
			append(&blocks, Block_Entry{line=uint(i), has_text_height=true, text_height=x})
		}
	}
	fill_prefix(&prefix, blocks[:], h)
	hm^ = Heightmap{height_px=h, lines=uint(len(heights)), blocks=blocks, prefix=prefix, ready=true}
	if count > 0 {bump(hm)}
	return true
}

// Construct the same map as init followed by set_line_count(lines): no blocks,
// the single zero prefix, revision zero and no per-line storage. A failed
// allocation returns false and leaves the destination untouched.
@(require_results)
try_init_uniform :: proc(hm: ^Heightmap, h: f32, lines: uint, allocator := context.allocator) -> bool {
	ensure(!hm.ready, "heightmap already initialized")
	ensure(valid_height(h), "Invalid line height")
	blocks, berr := make([dynamic]Block_Entry, 0, 0, allocator)
	if berr != nil {return false}
	prefix, perr := make([dynamic]f32, 0, 1, allocator)
	if perr != nil {
		delete(blocks)
		return false
	}
	fill_prefix(&prefix, nil, h)
	hm^ = Heightmap{height_px=h, lines=lines, blocks=blocks, prefix=prefix, ready=true}
	return true
}

// destroy frees storage with its owning allocator and resets the struct.
destroy :: proc(hm: ^Heightmap) {
	delete(hm.blocks)
	delete(hm.prefix)
	hm^ = {}
}

// clone deep-copies src (including revision and prefix) into fresh storage.
// Preconditions: dst is a fresh (zeroed or destroyed) destination distinct from
// src. Self-clone and cloning onto a live map trap instead of leaking or
// wiping data.
clone :: proc(dst: ^Heightmap, src: ^Heightmap, allocator := context.allocator) {
	ensure(dst != src, "cannot clone heightmap onto itself")
	check_ready(src)
	ensure(!dst.ready, "destination heightmap already initialized; call destroy first")
	dst^ = {}
	dst.height_px = src.height_px
	dst.lines = src.lines
	dst.rev = src.rev
	dst.blocks = make_dyn(Block_Entry, len(src.blocks), allocator)
	append(&dst.blocks, ..src.blocks[:])
	dst.prefix = make_dyn(f32, len(src.prefix), allocator)
	append(&dst.prefix, ..src.prefix[:])
	dst.ready = true
}

// ---------------------------------------------------------------------------
// Read-only state

line_height :: proc(hm: ^Heightmap) -> f32 {
	check_ready(hm)
	return hm.height_px
}

line_count :: proc(hm: ^Heightmap) -> uint {
	check_ready(hm)
	return hm.lines
}

revision :: proc(hm: ^Heightmap) -> u64 {
	check_ready(hm)
	return hm.rev
}

// ---------------------------------------------------------------------------
// Mutation

set_line_height :: proc(hm: ^Heightmap, px: f32) {
	check_ready(hm)
	ensure(valid_height(px), "Invalid line height")
	if abs(px - hm.height_px) > EPSILON {
		hm.height_px = px
		if has_override(hm.blocks[:]) {
			replace_prefix(hm)
		}
		bump(hm)
	}
}

set_line_count :: proc(hm: ^Heightmap, count: uint) {
	check_ready(hm)
	if count == hm.lines {
		return
	}
	had_blocks := len(hm.blocks) > 0
	// Entries are sorted: dropping lines >= count keeps a prefix. Build exact-
	// sized replacements first, then swap, so no dead capacity is retained.
	keep := lower_bound(hm.blocks[:], count)
	alloc := hm.blocks.allocator
	blocks := tight_copy(hm.blocks[:keep], alloc)
	prefix := build_prefix(blocks[:], hm.height_px, alloc)
	delete(hm.blocks)
	delete(hm.prefix)
	hm.blocks = blocks
	hm.prefix = prefix
	hm.lines = count
	if had_blocks {
		bump(hm)
	}
}

// set_blocks replaces all widget spacing; existing text-height overrides are
// preserved and incoming text fields are ignored.
set_blocks :: proc(hm: ^Heightmap, entries: []Block_Entry) {
	check_ready(hm)
	alloc := hm.blocks.allocator

	// Aggregate by distinct line: duplicates add above and below separately,
	// in input order, from zero (same f32 accumulation order as the source).
	agg := make(map[uint][2]f32, allocator = alloc)
	defer delete(agg)
	for e in entries {
		if !spacing_ok(e.above) || !spacing_ok(e.below) || e.line >= hm.lines {
			continue
		}
		_, v, _, err := map_entry(&agg, e.line)
		ensure(err == nil, "failed to allocate widget entry")
		v[0] += e.above
		v[1] += e.below
	}
	keys := sorted_keys(agg, alloc)
	defer delete(keys)
	widgets := make_dyn(Block_Entry, len(keys), alloc)
	defer delete(widgets)
	for k in keys {
		v := agg[k]
		append(&widgets, Block_Entry{line = k, above = v[0], below = v[1]})
	}

	old := hm.blocks[:]
	next := make_dyn(Block_Entry, len(widgets) + len(old), alloc)
	i, j := 0, 0
	for {
		for j < len(old) && !old[j].has_text_height {
			j += 1
		}
		if i >= len(widgets) && j >= len(old) {
			break
		}
		e: Block_Entry
		if j >= len(old) || (i < len(widgets) && widgets[i].line < old[j].line) {
			e = widgets[i]
			i += 1
		} else if i >= len(widgets) || old[j].line < widgets[i].line {
			e = Block_Entry {
				line            = old[j].line,
				has_text_height = true,
				text_height     = old[j].text_height,
			}
			j += 1
		} else {
			e = widgets[i]
			e.has_text_height = true
			e.text_height = old[j].text_height
			i += 1
			j += 1
		}
		if e.above != 0 || e.below != 0 || e.has_text_height {
			append(&next, e)
		}
	}
	commit(hm, next)
}

// set_text_heights replaces all custom text heights; existing nonzero widget
// spacing is preserved.
set_text_heights :: proc(hm: ^Heightmap, entries: []Text_Update) {
	check_ready(hm)
	alloc := hm.blocks.allocator

	// Document view has already checked line order. Count accepted rows so
	// rejected updates do not increase the retained block capacity.
	strictly_increasing := true
	valid_count := 0
	for e, i in entries {
		if text_update_valid(hm, e) {
			valid_count += 1
		}
		if i > 0 && e.line <= entries[i - 1].line {
			strictly_increasing = false
			break
		}
	}
	if strictly_increasing {
		merge_text_heights(hm, entries, valid_count)
		return
	}

	// Fallback for unordered or duplicate input. Last valid duplicate wins;
	// rejected values never overwrite a valid one.
	agg := make(map[uint]f32, allocator = alloc)
	defer delete(agg)
	for e in entries {
		if !text_update_valid(hm, e) {
			continue
		}
		_, err := map_insert(&agg, e.line, e.height)
		ensure(err == nil, "failed to allocate height entry")
	}
	keys := sorted_keys(agg, alloc)
	defer delete(keys)
	picked := make_dyn(Text_Update, len(keys), alloc)
	defer delete(picked)
	for k in keys {
		append(&picked, Text_Update{line = k, height = agg[k]})
	}

	merge_text_heights(hm, picked[:], len(picked))
}

// A text-height request is kept only when in range and finite, positive,
// and more than EPSILON away from the default height.
@(private)
text_update_valid :: proc(hm: ^Heightmap, e: Text_Update) -> bool {
	return e.line < hm.lines && is_finite(e.height) && e.height > 0 && abs(e.height - hm.height_px) > EPSILON
}

// Merge sorted, unique updates directly with the old widget spacing.
@(private)
merge_text_heights :: proc(hm: ^Heightmap, picked: []Text_Update, valid_count: int) {
	old := hm.blocks[:]
	ensure(valid_count <= max(int) - len(old), "heightmap: allocation size overflow")
	next := make_dyn(Block_Entry, valid_count + len(old), hm.blocks.allocator)
	i, j := 0, 0
	for {
		for i < len(picked) && !text_update_valid(hm, picked[i]) {
			i += 1
		}
		for j < len(old) && old[j].above == 0 && old[j].below == 0 {
			j += 1
		}
		if i >= len(picked) && j >= len(old) {
			break
		}
		e: Block_Entry
		if j >= len(old) || (i < len(picked) && picked[i].line < old[j].line) {
			e = Block_Entry {
				line            = picked[i].line,
				has_text_height = true,
				text_height     = picked[i].height,
			}
			i += 1
		} else if i >= len(picked) || old[j].line < picked[i].line {
			e = Block_Entry {
				line  = old[j].line,
				above = old[j].above,
				below = old[j].below,
			}
			j += 1
		} else {
			e = Block_Entry {
				line            = old[j].line,
				above           = old[j].above,
				below           = old[j].below,
				has_text_height = true,
				text_height     = picked[i].height,
			}
			i += 1
			j += 1
		}
		append(&next, e)
	}
	commit(hm, next)
}

// ---------------------------------------------------------------------------
// Geometry queries

text_height :: proc(hm: ^Heightmap, line: uint) -> f32 {
	check_ready(hm)
	idx := lower_bound(hm.blocks[:], line)
	if idx < len(hm.blocks) && hm.blocks[idx].line == line && hm.blocks[idx].has_text_height {
		return hm.blocks[idx].text_height
	}
	return hm.height_px
}

block_above :: proc(hm: ^Heightmap, line: uint) -> f32 {
	check_ready(hm)
	idx := lower_bound(hm.blocks[:], line)
	if idx < len(hm.blocks) && hm.blocks[idx].line == line {
		return hm.blocks[idx].above
	}
	return 0
}

block_below :: proc(hm: ^Heightmap, line: uint) -> f32 {
	check_ready(hm)
	idx := lower_bound(hm.blocks[:], line)
	if idx < len(hm.blocks) && hm.blocks[idx].line == line {
		return hm.blocks[idx].below
	}
	return 0
}

// line_start is the top y of the line's slot (including above spacing).
// Forward coordinates extrapolate; lines are not clamped.
line_start :: proc(hm: ^Heightmap, line: uint) -> f32 {
	check_ready(hm)
	idx := lower_bound(hm.blocks[:], line)
	return f32(line) * hm.height_px + hm.prefix[idx]
}

// line_top is the top y of the line's text region.
line_top :: proc(hm: ^Heightmap, line: uint) -> f32 {
	return line_start(hm, line) + block_above(hm, line)
}

total_height :: proc(hm: ^Heightmap) -> f32 {
	check_ready(hm)
	return f32(hm.lines) * hm.height_px + hm.prefix[len(hm.blocks)]
}

// line_at_height is the inverse of line_top: maps y to (line, region).
line_at_height :: proc(hm: ^Heightmap, y: f32) -> (line: uint, region: Line_Region) {
	check_ready(hm)
	if hm.lines == 0 {
		return 0, .Text
	}
	if y < 0 {
		if block_above(hm, 0) > 0 {
			return 0, .Above
		}
		return 0, .Text
	}
	if y >= total_height(hm) {
		return hm.lines - 1, .Text
	}

	// First entry whose slot start is greater than y.
	low, high := 0, len(hm.blocks)
	for low < high {
		mid := low + (high - low) / 2
		start := f32(hm.blocks[mid].line) * hm.height_px + hm.prefix[mid]
		if start <= y {
			low = mid + 1
		} else {
			high = mid
		}
	}
	if low > 0 {
		index := low - 1
		entry := hm.blocks[index]
		start := f32(entry.line) * hm.height_px + hm.prefix[index]
		if y < start + entry.above {
			return entry.line, .Above
		}
		h := entry.text_height if entry.has_text_height else hm.height_px
		if y < start + entry.above + h {
			return entry.line, .Text
		}
		if y < start + entry.above + h + entry.below {
			return entry.line, .Below
		}
	}
	q := saturating_uint(math.floor((y - hm.prefix[low]) / hm.height_px))
	return min(q, hm.lines - 1), .Text
}

// ---------------------------------------------------------------------------
// Scrolling

max_scroll :: proc(hm: ^Heightmap, viewport_height: f32) -> f32 {
	return fmax(total_height(hm) - fmax(viewport_height, 0), 0)
}

// clamp_scroll clamps to [0, max_scroll]; NaN scroll_top is preserved.
clamp_scroll :: proc(hm: ^Heightmap, scroll_top, viewport_height: f32) -> f32 {
	hi := max_scroll(hm, viewport_height)
	x := scroll_top
	if x < 0 {
		x = 0
	}
	if x > hi {
		x = hi
	}
	return x
}

// visible_range returns [from, to) for [scroll_top, scroll_top + viewport).
visible_range :: proc(hm: ^Heightmap, scroll_top, viewport_height: f32) -> (from, to: uint) {
	check_ready(hm)
	if hm.lines == 0 {
		return 0, 0
	}
	v := fmax(viewport_height, 0)
	from, _ = line_at_height(hm, fmax(scroll_top, 0))
	last, _ := line_at_height(hm, fmax(scroll_top + v, 0))
	to = min(hm.lines, max(from, last + 1))
	return from, to
}

// ---------------------------------------------------------------------------
// Internals

// Sorted distinct keys of m, in storage from allocator (caller deletes).
@(private)
sorted_keys :: proc(m: map[uint]$V, allocator: runtime.Allocator) -> [dynamic]uint {
	keys := make_dyn(uint, len(m), allocator)
	for k in m {
		append(&keys, k)
	}
	slice.sort(keys[:])
	return keys
}

// Exact-capacity copy (no allocation when empty).
@(private)
tight_copy :: proc(src: []Block_Entry, allocator: runtime.Allocator) -> [dynamic]Block_Entry {
	out := make_dyn(Block_Entry, len(src), allocator)
	append(&out, ..src)
	return out
}

@(private)
check_ready :: proc(hm: ^Heightmap, loc := #caller_location) {
	assert(hm.ready, "heightmap used before init", loc)
}

@(private)
is_finite :: proc(x: f32) -> bool {
	return !math.is_nan(x) && !math.is_inf(x)
}

@(private)
valid_height :: proc(x: f32) -> bool {
	return is_finite(x) && x > 0
}

@(private)
spacing_ok :: proc(x: f32) -> bool {
	return is_finite(x) && !(x < 0)
}

// Rust f32::max: a single NaN selects the other operand.
@(private)
fmax :: proc(a, b: f32) -> f32 {
	if a != a {
		return b
	}
	if b != b {
		return a
	}
	return a if a > b else b
}

// Rust `f32 as usize`: NaN and negatives give 0, overflow saturates.
@(private)
saturating_uint :: proc(x: f32) -> uint {
	if !(x > 0) {
		return 0
	}
	if x >= UINT_LIMIT {
		return max(uint)
	}
	return uint(x)
}

@(private)
bump :: proc(hm: ^Heightmap) {
	ensure(hm.rev < max(u64), "heightmap revision exhausted")
	hm.rev += 1
}

@(private)
has_override :: proc(blocks: []Block_Entry) -> bool {
	for b in blocks {
		if b.has_text_height {
			return true
		}
	}
	return false
}

// First position with key >= line, or len(blocks).
@(private)
lower_bound :: proc(blocks: []Block_Entry, line: uint) -> int {
	lo, hi := 0, len(blocks)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if blocks[mid].line < line {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return lo
}

// Checked, fail-fast dynamic array allocation.
@(private)
make_dyn :: proc($T: typeid, capacity: int, allocator: runtime.Allocator) -> [dynamic]T {
	ensure(capacity >= 0 && capacity <= max(int) / size_of(T), "heightmap: allocation size overflow")
	arr, err := make([dynamic]T, 0, capacity, allocator)
	ensure(err == nil, "heightmap: allocation failed")
	return arr
}

// prefix[0] = 0; prefix[j+1] = prefix[j] + ((above + below) + (custom - h)).
@(private)
build_prefix :: proc(blocks: []Block_Entry, h: f32, allocator: runtime.Allocator) -> [dynamic]f32 {
	ensure(len(blocks) < max(int), "heightmap: allocation size overflow")
	p := make_dyn(f32, len(blocks) + 1, allocator)
	fill_prefix(&p, blocks, h)
	return p
}

@(private)
fill_prefix :: proc(p: ^[dynamic]f32, blocks: []Block_Entry, h: f32) {
	ensure(len(p^) == 0 && cap(p^) > len(blocks), "prefix storage too small")
	append(p, 0)
	for e in blocks {
		prev := p^[len(p^) - 1]
		extra: f32 = 0
		if e.has_text_height {
			extra = e.text_height - h
		}
		delta := (e.above + e.below) + extra
		append(p, prev + delta)
	}
}

@(private)
replace_prefix :: proc(hm: ^Heightmap) {
	fresh := build_prefix(hm.blocks[:], hm.height_px, hm.blocks.allocator)
	delete(hm.prefix)
	hm.prefix = fresh
}

@(private)
entries_equal :: proc(a, b: []Block_Entry) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		x, y := a[i], b[i]
		if x.line != y.line ||
		   x.above != y.above ||
		   x.below != y.below ||
		   x.has_text_height != y.has_text_height {
			return false
		}
		if x.has_text_height && x.text_height != y.text_height {
			return false
		}
	}
	return true
}

// commit consumes the temporary `next` (always freed here). When it differs
// from the current entries, an exact-sized copy and a fresh prefix are built
// first, then the old arrays are freed and the new ones installed, and the
// revision is bumped. No spare capacity from `next` is retained.
@(private)
commit :: proc(hm: ^Heightmap, next: [dynamic]Block_Entry) {
	defer delete(next)
	if entries_equal(next[:], hm.blocks[:]) {
		return
	}
	ensure(hm.rev < max(u64), "heightmap revision exhausted")
	alloc := hm.blocks.allocator
	blocks := tight_copy(next[:], alloc)
	prefix := build_prefix(blocks[:], hm.height_px, alloc)
	delete(hm.blocks)
	delete(hm.prefix)
	hm.blocks = blocks
	hm.prefix = prefix
	bump(hm)
}
