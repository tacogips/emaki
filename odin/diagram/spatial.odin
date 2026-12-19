// spatial.odin: uniform-grid index of world rectangles (spatial.rs).
//
// Ownership. A Spatial_Index owns copies of every ID and z string, its slot table, hash tables
// and cell buckets, all from the allocator given to index_init. It has one destroy operation.
// A slot handle (u32) is stable while the entry exists; handles are recycled only after every
// bucket membership was removed. IDs returned by queries are BORROWED from the index and expire
// at the next mutation or at destruction.
//
// Failure. Every fallible allocation of an upsert happens before the first mutation of
// observable state; a failed upsert leaves get/len/query results unchanged (it can leave
// empty buckets, which are invisible). Remove and clear never allocate.
//
// Queries use a caller-owned Query_Scratch (dedup marks + sorted candidates, each as long as
// the slot table) so repeated queries allocate nothing.
package diagram

import "core:math"
import "core:mem"

CELL_SIZE :: 256.0
MAX_CELLS :: 4096

World_Rect :: struct {
	min_x, min_y, max_x, max_y: f64,
}

// Normalizes signed extents by extrema. A non-finite argument yields an invalid (NaN) box.
rect_from_xywh :: proc "contextless" (x, y, w, h: f64) -> World_Rect {
	if !is_finite(x) || !is_finite(y) || !is_finite(w) || !is_finite(h) {
		nan := x + y + w + h + math.INF_F64 - math.INF_F64
		return World_Rect{nan, nan, nan, nan}
	}
	return World_Rect{rmin(x, x + w), rmin(y, y + h), rmax(x, x + w), rmax(y, y + h)}
}

rect_union :: proc "contextless" (a, b: World_Rect) -> World_Rect {
	return World_Rect{rmin(a.min_x, b.min_x), rmin(a.min_y, b.min_y), rmax(a.max_x, b.max_x), rmax(a.max_y, b.max_y)}
}

// Tight box of nonempty finite points; false for empty or any non-finite coordinate.
rect_from_points :: proc "contextless" (pts: [][2]f64) -> (World_Rect, bool) {
	if len(pts) == 0 {return {}, false}
	for p in pts {
		if !is_finite(p.x) || !is_finite(p.y) {return {}, false}
	}
	r := rect_from_xywh(pts[0].x, pts[0].y, 0, 0)
	for p in pts {
		r = rect_union(r, rect_from_xywh(p.x, p.y, 0, 0))
	}
	return r, true
}

rect_expand :: proc "contextless" (r: World_Rect, pad: f64) -> World_Rect {
	return World_Rect{r.min_x - pad, r.min_y - pad, r.max_x + pad, r.max_y + pad}
}

// Closed intersection.
rect_intersects :: proc "contextless" (a, b: World_Rect) -> bool {
	return a.min_x <= b.max_x && a.max_x >= b.min_x && a.min_y <= b.max_y && a.max_y >= b.min_y
}

// Point picking uses the same boundary rule as a four-corner even-odd
// path. Adjacent cards share exactly one owner of their seam. Spatial
// candidate queries still include both sides of a closed box.
rect_hit_half_open :: #force_inline proc "contextless" (r: World_Rect, x, y: f64) -> bool {
	return x >= r.min_x && x < r.max_x && y >= r.min_y && y < r.max_y
}

rect_contains_point :: proc "contextless" (r: World_Rect, x, y: f64) -> bool {
	return x >= r.min_x && x <= r.max_x && y >= r.min_y && y <= r.max_y
}

rect_width :: proc "contextless" (r: World_Rect) -> f64 {return r.max_x - r.min_x}
rect_height :: proc "contextless" (r: World_Rect) -> f64 {return r.max_y - r.min_y}

rect_valid :: proc "contextless" (r: World_Rect) -> bool {
	return is_finite(r.min_x) && is_finite(r.min_y) && is_finite(r.max_x) && is_finite(r.max_y) && r.min_x <= r.max_x && r.min_y <= r.max_y
}

// ---------------------------------------------------------------------------------------
// Cells.
// ---------------------------------------------------------------------------------------

Cell_Range :: struct {
	x0, y0, x1, y1: i32,
}

// Inclusive cell range of an ordinary rectangle. false means "oversized": an endpoint cell does
// not fit i32 or the widened cell count exceeds MAX_CELLS.
cells_for :: proc "contextless" (r: World_Rect) -> (Cell_Range, bool) {
	vals := [4]f64 {
		math.floor(r.min_x / CELL_SIZE),
		math.floor(r.min_y / CELL_SIZE),
		math.floor(r.max_x / CELL_SIZE),
		math.floor(r.max_y / CELL_SIZE),
	}
	for v in vals {
		if v != v || v < -2147483648.0 || v > 2147483647.0 {return {}, false}
	}
	rg := Cell_Range{i32(vals[0]), i32(vals[1]), i32(vals[2]), i32(vals[3])}
	if rg.x1 < rg.x0 || rg.y1 < rg.y0 {return {}, false} // reversed rectangle: never "ordinary"
	w := u128(i64(rg.x1) - i64(rg.x0) + 1)
	h := u128(i64(rg.y1) - i64(rg.y0) + 1)
	if w * h > MAX_CELLS {return {}, false}
	return rg, true
}

// ---------------------------------------------------------------------------------------
// Owned strings.
// ---------------------------------------------------------------------------------------

clone_str :: proc(s: string, a: mem.Allocator) -> (string, bool) {
	if len(s) == 0 {return "", true}
	buf, err := make([]byte, len(s), a)
	if err != nil {return "", false}
	copy(buf, s)
	return string(buf), true
}

free_str :: proc(s: string, a: mem.Allocator) {
	if len(s) > 0 {delete(s, a)}
}

// Bytewise comparison, like Rust String ordering.
str_cmp :: proc "contextless" (a, b: string) -> int {
	n := min(len(a), len(b))
	for i in 0 ..< n {
		if a[i] != b[i] {
			if a[i] < b[i] {return -1}
			return 1
		}
	}
	if len(a) < len(b) {return -1}
	if len(a) > len(b) {return 1}
	return 0
}

hash_bytes :: proc "contextless" (s: string) -> u64 {
	h: u64 = 0xcbf29ce484222325
	for i in 0 ..< len(s) {
		h ~= u64(s[i])
		h *= 0x100000001b3
	}
	return h
}

hash_cell :: proc "contextless" (c: [2]i32) -> u64 {
	h := (u64(u32(c[0])) << 32) | u64(u32(c[1]))
	h ~= h >> 33
	h *= 0xff51afd7ed558ccd
	h ~= h >> 33
	h *= 0xc4ceb9fe1a85ec53
	h ~= h >> 33
	return h
}

// ---------------------------------------------------------------------------------------
// Index.
// ---------------------------------------------------------------------------------------

Entry :: struct {
	id, z:     string, // owned
	rect:      World_Rect,
	cells:     [dynamic][2]i32, // memberships, for removal
	oversized: bool,
	live:      bool,
	id_hash:   u64,
}

Bucket :: struct {
	key:     [2]i32,
	members: [dynamic]u32,
	live:    bool,
}

Spatial_Index :: struct {
	allocator:    mem.Allocator,
	entries:      [dynamic]Entry,
	free_entries: [dynamic]u32,
	live_count:   int,
	id_table:     []i32, // 0 empty, -1 tombstone, else slot+1
	id_used:      int, // non-empty (live or tombstone) positions
	buckets:      [dynamic]Bucket,
	free_buckets: [dynamic]u32,
	cell_live:    int,
	cell_table:   []i32,
	cell_used:    int,
	oversized:    [dynamic]u32,
}

Entry_View :: struct {
	id, z: string, // borrowed from the index
	rect:  World_Rect,
}

// Every dynamic array is bound to `allocator` up front (capacity zero allocates nothing), so no
// later growth can fall back to context.allocator.
index_init :: proc(idx: ^Spatial_Index, allocator: mem.Allocator) {
	idx^ = Spatial_Index{}
	idx.allocator = allocator
	idx.entries, _ = make([dynamic]Entry, 0, 0, allocator)
	idx.free_entries, _ = make([dynamic]u32, 0, 0, allocator)
	idx.buckets, _ = make([dynamic]Bucket, 0, 0, allocator)
	idx.free_buckets, _ = make([dynamic]u32, 0, 0, allocator)
	idx.oversized, _ = make([dynamic]u32, 0, 0, allocator)
}

index_destroy :: proc(idx: ^Spatial_Index) {
	a := idx.allocator
	for &e in idx.entries {
		if e.live {
			free_str(e.id, a)
			free_str(e.z, a)
		}
		delete(e.cells)
	}
	delete(idx.entries)
	delete(idx.free_entries)
	for &b in idx.buckets {
		delete(b.members)
	}
	delete(idx.buckets)
	delete(idx.free_buckets)
	if idx.id_table != nil {delete(idx.id_table, a)}
	if idx.cell_table != nil {delete(idx.cell_table, a)}
	delete(idx.oversized)
	// Leave a valid empty index bound to the same allocator.
	index_init(idx, a)
}

// Drops all entries and memory; never allocates (capacity-zero arrays allocate nothing).
index_clear :: proc(idx: ^Spatial_Index) {
	index_destroy(idx)
}

index_len :: proc "contextless" (idx: ^Spatial_Index) -> int {return idx.live_count}
index_is_empty :: proc "contextless" (idx: ^Spatial_Index) -> bool {return idx.live_count == 0}

@(private = "file")
id_find :: proc "contextless" (idx: ^Spatial_Index, id: string, h: u64) -> (pos: int, entry: int) {
	n := len(idx.id_table)
	if n == 0 {return -1, -1}
	p := int(h & u64(n - 1))
	for _ in 0 ..< n {
		v := idx.id_table[p]
		if v == 0 {return -1, -1}
		if v > 0 {
			e := &idx.entries[v - 1]
			if e.id_hash == h && e.id == id {return p, int(v - 1)}
		}
		p = (p + 1) & (n - 1)
	}
	return -1, -1
}

@(private = "file")
id_table_insert :: proc "contextless" (idx: ^Spatial_Index, h: u64, slot: int) {
	n := len(idx.id_table)
	p := int(h & u64(n - 1))
	for idx.id_table[p] > 0 {
		p = (p + 1) & (n - 1)
	}
	if idx.id_table[p] == 0 {idx.id_used += 1}
	idx.id_table[p] = i32(slot + 1)
}

// Makes room for `extra` more IDs, rebuilding (and dropping tombstones) when needed.
@(private = "file")
id_table_ensure :: proc(idx: ^Spatial_Index, extra: int) -> Status {
	n := len(idx.id_table)
	if n > 0 && (idx.id_used + extra) * 2 <= n {return .Ok}
	want := (idx.live_count + extra) * 4
	cap := 16
	for cap < want {
		cap *= 2
	}
	table, err := make([]i32, cap, idx.allocator)
	if err != nil {return .Out_Of_Memory}
	old := idx.id_table
	idx.id_table = table
	idx.id_used = 0
	for i in 0 ..< len(idx.entries) {
		if idx.entries[i].live {id_table_insert(idx, idx.entries[i].id_hash, i)}
	}
	if old != nil {delete(old, idx.allocator)}
	return .Ok
}

@(private = "file")
cell_find :: proc "contextless" (idx: ^Spatial_Index, key: [2]i32) -> (pos: int, bucket: int) {
	n := len(idx.cell_table)
	if n == 0 {return -1, -1}
	p := int(hash_cell(key) & u64(n - 1))
	for _ in 0 ..< n {
		v := idx.cell_table[p]
		if v == 0 {return -1, -1}
		if v > 0 && idx.buckets[v - 1].key == key {return p, int(v - 1)}
		p = (p + 1) & (n - 1)
	}
	return -1, -1
}

@(private = "file")
cell_table_insert :: proc "contextless" (idx: ^Spatial_Index, key: [2]i32, bucket: int) {
	n := len(idx.cell_table)
	p := int(hash_cell(key) & u64(n - 1))
	for idx.cell_table[p] > 0 {
		p = (p + 1) & (n - 1)
	}
	if idx.cell_table[p] == 0 {idx.cell_used += 1}
	idx.cell_table[p] = i32(bucket + 1)
}

@(private = "file")
cell_table_ensure :: proc(idx: ^Spatial_Index, extra: int) -> Status {
	n := len(idx.cell_table)
	if n > 0 && (idx.cell_used + extra) * 2 <= n {return .Ok}
	want := (idx.cell_live + extra) * 4
	cap := 16
	for cap < want {
		cap *= 2
	}
	table, err := make([]i32, cap, idx.allocator)
	if err != nil {return .Out_Of_Memory}
	old := idx.cell_table
	idx.cell_table = table
	idx.cell_used = 0
	for i in 0 ..< len(idx.buckets) {
		if idx.buckets[i].live {cell_table_insert(idx, idx.buckets[i].key, i)}
	}
	if old != nil {delete(old, idx.allocator)}
	return .Ok
}

// Removes every bucket membership and the oversized registration of a slot. Never allocates.
@(private = "file")
entry_detach :: proc(idx: ^Spatial_Index, slot: int, keep: ^Cell_Range = nil) {
	e := &idx.entries[slot]
	for cell in e.cells {
		pos, bi := cell_find(idx, cell)
		if bi < 0 {continue}
		b := &idx.buckets[bi]
		for i in 0 ..< len(b.members) {
			if b.members[i] == u32(slot) {
				unordered_remove(&b.members, i)
				break
			}
		}
		// A replacement may be the sole occupant of a shared cell.
		// Keep its staged bucket alive until the new membership is installed.
		if keep != nil && cell.x >= keep.x0 && cell.x <= keep.x1 && cell.y >= keep.y0 && cell.y <= keep.y1 {
			continue
		}
		if len(b.members) == 0 {
			delete(b.members)
			b.members = {}
			b.live = false
			idx.cell_table[pos] = -1
			idx.cell_live -= 1
			append(&idx.free_buckets, u32(bi)) // capacity reserved when the bucket was created
		}
	}
	clear(&e.cells)
	if e.oversized {
		for i in 0 ..< len(idx.oversized) {
			if idx.oversized[i] == u32(slot) {
				unordered_remove(&idx.oversized, i)
				break
			}
		}
		e.oversized = false
	}
}

// Creates every missing bucket for `cells` and reserves one more member slot in each.
@(private = "file")
cells_stage :: proc(idx: ^Spatial_Index, cells: [][2]i32) -> Status {
	if len(cells) == 0 {return .Ok}
	if len(idx.buckets) + len(cells) >= int(max(i32)) - 2 {return .Overflow}
	if cell_table_ensure(idx, len(cells)) != .Ok {return .Out_Of_Memory}
	if reserve(&idx.buckets, len(idx.buckets) + len(cells)) != nil {return .Out_Of_Memory}
	if reserve(&idx.free_buckets, len(idx.buckets) + len(cells)) != nil {return .Out_Of_Memory}
	for cell in cells {
		_, bi := cell_find(idx, cell)
		if bi < 0 {
			if len(idx.free_buckets) > 0 {
				bi = int(pop(&idx.free_buckets))
			} else {
				append(&idx.buckets, Bucket{}) // capacity reserved above
				bi = len(idx.buckets) - 1
			}
			members, _ := make([dynamic]u32, 0, 0, idx.allocator)
			idx.buckets[bi] = Bucket {
				key     = cell,
				members = members,
				live    = true,
			}
			idx.cell_live += 1
			cell_table_insert(idx, cell, bi)
		}
		b := &idx.buckets[bi]
		if reserve(&b.members, len(b.members) + 1) != nil {return .Out_Of_Memory}
	}
	return .Ok
}

// Inserts or replaces the entry for `id`. Invalid rectangles are ignored before anything else
// is touched (stored = false). The old data of a replaced ID is removed only after all new
// storage was obtained.
index_upsert :: proc(idx: ^Spatial_Index, id, z: string, rect: World_Rect) -> (stored: bool, status: Status) {
	if !rect_valid(rect) {return false, .Ok}
	a := idx.allocator
	h := hash_bytes(id)
	_, existing := id_find(idx, id, h)
	range, ordinary := cells_for(rect)

	new_cells: [dynamic][2]i32
	if ordinary {
		count := int(i64(range.x1) - i64(range.x0) + 1) * int(i64(range.y1) - i64(range.y0) + 1)
		arr, err := make([dynamic][2]i32, 0, count, a)
		if err != nil {return false, .Out_Of_Memory}
		new_cells = arr
		for x := i64(range.x0); x <= i64(range.x1); x += 1 {
			for y := i64(range.y0); y <= i64(range.y1); y += 1 {
				append(&new_cells, [2]i32{i32(x), i32(y)})
			}
		}
	}
	z_copy, z_ok := clone_str(z, a)
	if !z_ok {
		delete(new_cells)
		return false, .Out_Of_Memory
	}
	id_copy: string
	if existing < 0 {
		ok: bool
		id_copy, ok = clone_str(id, a)
		if !ok {
			free_str(z_copy, a)
			delete(new_cells)
			return false, .Out_Of_Memory
		}
	}
	fail :: proc(idx: ^Spatial_Index, z_copy, id_copy: string, new_cells: [dynamic][2]i32, st: Status) -> (bool, Status) {
		free_str(z_copy, idx.allocator)
		free_str(id_copy, idx.allocator)
		delete(new_cells)
		return false, st
	}
	if existing < 0 {
		if len(idx.entries) >= int(max(i32)) - 2 {return fail(idx, z_copy, id_copy, new_cells, .Overflow)}
		if id_table_ensure(idx, 1) != .Ok {return fail(idx, z_copy, id_copy, new_cells, .Out_Of_Memory)}
		if len(idx.free_entries) == 0 {
			if reserve(&idx.entries, len(idx.entries) + 1) != nil {return fail(idx, z_copy, id_copy, new_cells, .Out_Of_Memory)}
		}
		if reserve(&idx.free_entries, len(idx.entries) + 1) != nil {return fail(idx, z_copy, id_copy, new_cells, .Out_Of_Memory)}
	}
	if ordinary {
		if cst := cells_stage(idx, new_cells[:]); cst != .Ok {return fail(idx, z_copy, id_copy, new_cells, cst)}
	} else {
		if reserve(&idx.oversized, len(idx.oversized) + 1) != nil {return fail(idx, z_copy, id_copy, new_cells, .Out_Of_Memory)}
	}

	// Commit: nothing below can fail.
	slot: int
	if existing >= 0 {
		slot = existing
		entry_detach(idx, slot, &range if ordinary else nil)
		free_str(idx.entries[slot].z, a)
		delete(idx.entries[slot].cells)
	} else {
		if len(idx.free_entries) > 0 {
			slot = int(pop(&idx.free_entries))
		} else {
			append(&idx.entries, Entry{})
			slot = len(idx.entries) - 1
		}
		idx.entries[slot].id = id_copy
		idx.entries[slot].id_hash = h
		idx.entries[slot].live = true
		idx.live_count += 1
		id_table_insert(idx, h, slot)
	}
	e := &idx.entries[slot]
	e.z = z_copy
	e.rect = rect
	e.cells = new_cells
	e.oversized = !ordinary
	for cell in e.cells {
		_, bi := cell_find(idx, cell)
		append(&idx.buckets[bi].members, u32(slot))
	}
	if e.oversized {append(&idx.oversized, u32(slot))}
	return true, .Ok
}

// Removes an ID; true when it was present. Never allocates.
index_remove :: proc(idx: ^Spatial_Index, id: string) -> bool {
	h := hash_bytes(id)
	pos, slot := id_find(idx, id, h)
	if slot < 0 {return false}
	entry_detach(idx, slot)
	e := &idx.entries[slot]
	free_str(e.id, idx.allocator)
	free_str(e.z, idx.allocator)
	delete(e.cells)
	e^ = Entry{}
	idx.id_table[pos] = -1
	idx.live_count -= 1
	append(&idx.free_entries, u32(slot)) // capacity reserved at insertion
	return true
}

index_get :: proc "contextless" (idx: ^Spatial_Index, id: string) -> (Entry_View, bool) {
	_, slot := id_find(idx, id, hash_bytes(id))
	if slot < 0 {return {}, false}
	e := &idx.entries[slot]
	return Entry_View{e.id, e.z, e.rect}, true
}

// Slot handle of an ID, valid until the entry is removed or the index destroyed.
index_handle :: proc "contextless" (idx: ^Spatial_Index, id: string) -> (u32, bool) {
	_, slot := id_find(idx, id, hash_bytes(id))
	if slot < 0 {return 0, false}
	return u32(slot), true
}

index_entry :: proc "contextless" (idx: ^Spatial_Index, handle: u32) -> Entry_View {
	e := &idx.entries[handle]
	return Entry_View{e.id, e.z, e.rect}
}

// Number of slots a Query_Scratch must cover (including recycled ones).
index_slot_count :: proc "contextless" (idx: ^Spatial_Index) -> int {return len(idx.entries)}

Spatial_Item :: struct {
	id, z: string,
	rect:  World_Rect,
}

// Replaces the contents by successive upserts of `items`. On failure the index is unchanged.
index_rebuild :: proc(idx: ^Spatial_Index, items: []Spatial_Item) -> Status {
	fresh: Spatial_Index
	index_init(&fresh, idx.allocator)
	for it in items {
		_, st := index_upsert(&fresh, it.id, it.z, it.rect)
		if st != .Ok {
			index_destroy(&fresh)
			return st
		}
	}
	index_destroy(idx)
	idx^ = fresh
	return .Ok
}

index_content_bounds :: proc "contextless" (idx: ^Spatial_Index) -> (World_Rect, bool) {
	r: World_Rect
	have := false
	for i in 0 ..< len(idx.entries) {
		if !idx.entries[i].live {continue}
		if have {
			r = rect_union(r, idx.entries[i].rect)
		} else {
			r = idx.entries[i].rect
			have = true
		}
	}
	return r, have
}

// ---------------------------------------------------------------------------------------
// Queries.
// ---------------------------------------------------------------------------------------

Query_Scratch :: struct {
	allocator:  mem.Allocator,
	marks:      []u32,
	cand:       []u32,
	generation: u32,
}

scratch_init :: proc(s: ^Query_Scratch, allocator: mem.Allocator) {
	s^ = Query_Scratch{}
	s.allocator = allocator
}

scratch_destroy :: proc(s: ^Query_Scratch) {
	if s.marks != nil {delete(s.marks, s.allocator)}
	if s.cand != nil {delete(s.cand, s.allocator)}
	a := s.allocator
	s^ = Query_Scratch{}
	s.allocator = a
}

// Grows the scratch so it covers every slot of `idx`. Call after mutating the index and before
// querying; queries themselves never allocate.
scratch_ensure :: proc(s: ^Query_Scratch, idx: ^Spatial_Index) -> Status {
	n := len(idx.entries)
	if len(s.marks) >= n && len(s.cand) >= n {return .Ok}
	size := max(n, 16)
	marks, e1 := make([]u32, size, s.allocator)
	if e1 != nil {return .Out_Of_Memory}
	cand, e2 := make([]u32, size, s.allocator)
	if e2 != nil {
		delete(marks, s.allocator)
		return .Out_Of_Memory
	}
	if s.marks != nil {delete(s.marks, s.allocator)}
	if s.cand != nil {delete(s.cand, s.allocator)}
	s.marks = marks
	s.cand = cand
	s.generation = 0
	return .Ok
}

@(private = "file")
next_generation :: proc "contextless" (s: ^Query_Scratch) -> u32 {
	s.generation += 1
	if s.generation == 0 {
		for i in 0 ..< len(s.marks) {
			s.marks[i] = 0
		}
		s.generation = 1
	}
	return s.generation
}

@(private = "file")
entry_less :: proc "contextless" (idx: ^Spatial_Index, a, b: u32) -> bool {
	ea := &idx.entries[a]
	eb := &idx.entries[b]
	c := str_cmp(ea.z, eb.z)
	if c != 0 {return c < 0}
	return str_cmp(ea.id, eb.id) < 0
}

@(private = "file")
sift_down :: proc "contextless" (idx: ^Spatial_Index, c: []u32, start, end: int) {
	root := start
	for {
		child := 2 * root + 1
		if child >= end {break}
		if child + 1 < end && entry_less(idx, c[child], c[child + 1]) {child += 1}
		if entry_less(idx, c[root], c[child]) {
			c[root], c[child] = c[child], c[root]
			root = child
		} else {
			break
		}
	}
}

// In-place heapsort ascending by (z, id) bytes. No allocation.
@(private = "file")
sort_candidates :: proc "contextless" (idx: ^Spatial_Index, c: []u32) {
	n := len(c)
	for i := n / 2 - 1; i >= 0; i -= 1 {
		sift_down(idx, c, i, n)
	}
	for end := n - 1; end > 0; end -= 1 {
		c[0], c[end] = c[end], c[0]
		sift_down(idx, c, 0, end)
	}
}

@(private = "file")
consider :: #force_inline proc "contextless" (idx: ^Spatial_Index, s: ^Query_Scratch, gen: u32, rect: World_Rect, h: u32, n: int) -> int {
	if s.marks[h] == gen {return n}
	s.marks[h] = gen
	if rect_intersects(idx.entries[h].rect, rect) {
		s.cand[n] = h
		return n + 1
	}
	return n
}

// Sorted handles of all entries intersecting `rect`, stored in s.cand[:n]. Ordinary queries
// include all oversized entries; oversized queries scan every live entry.
index_query_rect_handles :: proc "contextless" (idx: ^Spatial_Index, rect: World_Rect, s: ^Query_Scratch) -> (handles: []u32, status: Status) {
	if !rect_valid(rect) {return nil, .Ok}
	slots := len(idx.entries)
	if len(s.marks) < slots || len(s.cand) < slots {return nil, .Scratch_Too_Small}
	gen := next_generation(s)
	n := 0
	range, ordinary := cells_for(rect)
	if ordinary {
		for h in idx.oversized {
			n = consider(idx, s, gen, rect, h, n)
		}
		for x := i64(range.x0); x <= i64(range.x1); x += 1 {
			for y := i64(range.y0); y <= i64(range.y1); y += 1 {
				_, bi := cell_find(idx, [2]i32{i32(x), i32(y)})
				if bi < 0 {continue}
				for h in idx.buckets[bi].members {
					n = consider(idx, s, gen, rect, h, n)
				}
			}
		}
	} else {
		for i in 0 ..< slots {
			if idx.entries[i].live {
				n = consider(idx, s, gen, rect, u32(i), n)
			}
		}
	}
	sort_candidates(idx, s.cand[:n])
	return s.cand[:n], .Ok
}

// Point query with padding; invalid points or negative / non-finite padding find nothing.
index_query_point_handles :: proc "contextless" (idx: ^Spatial_Index, x, y, pad: f64, s: ^Query_Scratch) -> (handles: []u32, status: Status) {
	if !is_finite(x) || !is_finite(y) || !is_finite(pad) || pad < 0.0 {return nil, .Ok}
	return index_query_rect_handles(idx, rect_expand(rect_from_xywh(x, y, 0, 0), pad), s)
}

// Caller-buffer variant. `count` is always the required size; when `out` is smaller the
// result is .Insufficient_Space and nothing is copied.
index_query_rect :: proc "contextless" (idx: ^Spatial_Index, rect: World_Rect, s: ^Query_Scratch, out: []string) -> (count: int, status: Status) {
	handles, st := index_query_rect_handles(idx, rect, s)
	if st != .Ok {return 0, st}
	if len(handles) > len(out) {return len(handles), .Insufficient_Space}
	for h, i in handles {
		out[i] = idx.entries[h].id
	}
	return len(handles), .Ok
}

index_query_point :: proc "contextless" (idx: ^Spatial_Index, x, y, pad: f64, s: ^Query_Scratch, out: []string) -> (count: int, status: Status) {
	handles, st := index_query_point_handles(idx, x, y, pad, s)
	if st != .Ok {return 0, st}
	if len(handles) > len(out) {return len(handles), .Insufficient_Space}
	for h, i in handles {
		out[i] = idx.entries[h].id
	}
	return len(handles), .Ok
}
