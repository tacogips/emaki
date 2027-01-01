#+build darwin
package emaki_sprite_cache

import "base:runtime"

@(private)
bump :: #force_inline proc "contextless" (x: ^u64) {
	if x^ != max(u64) {
		x^ += 1
	}
}

@(private)
Visit :: enum u8 {
	Candidate,
	Lookup,
	Resident,
	Slot_Scan,
	Plan,
	Commit,
	Release_Scan,
	Frame_Link,
}

@(private)
count_inc :: #force_inline proc "contextless" (c: ^Cache, which: Visit) {
	when INSTRUMENT {
		switch which {
		case .Candidate:
			bump(&c.instr.candidates)
		case .Lookup:
			bump(&c.instr.lookups)
		case .Resident:
			bump(&c.instr.resident_scans)
		case .Slot_Scan:
			bump(&c.instr.slot_scans)
		case .Plan:
			bump(&c.instr.plan_visits)
		case .Commit:
			bump(&c.instr.commit_visits)
		case .Release_Scan:
			bump(&c.instr.release_scans)
		case .Frame_Link:
			bump(&c.instr.frame_links)
		}
	}
}

// Visit counters; all zero unless built with -define:SPRITE_CACHE_INSTRUMENT=true.
counts :: proc(c: ^Cache) -> Counts {
	when INSTRUMENT {
		if c != nil {
			return c.instr
		}
	}
	return {}
}

// ---- initialization ----------------------------------------------------------------------------------

// Initializes a zero or destroyed Cache. A live Cache is refused without mutation. Every size
// is validated before the first allocation; on allocator failure everything is unwound and the
// Cache stays zero.
init :: proc(c: ^Cache, backend: Backend, limits: Limits, policy: Policy, allocator: runtime.Allocator) -> Status {
	if c == nil || c.ready {
		return .Invalid
	}
	if backend.make == nil || backend.destroy == nil || allocator.procedure == nil {
		return .Invalid
	}
	M :: max(int)
	capacity := limits.capacity
	if capacity < 1 || capacity > M / 2 || limits.max_bytes < 1 {
		return .Invalid
	}
	switch policy.mode {
	case .Slots:
		if policy.slots < 1 || policy.slots > M / capacity {
			return .Invalid
		}
	case .Frame:
		if policy.slots != 0 {
			return .Invalid
		}
	case:
		return .Invalid
	}
	if capacity + 1 > M / size_of(Cell) || 2 * capacity > M / size_of(int) || capacity > M / size_of(^Entry) {
		return .Invalid
	}
	nrows := capacity * policy.slots
	if nrows > M / size_of(u32) {
		return .Invalid
	}

	c^ = {}
	cells, e1 := make([]Cell, capacity + 1, allocator)
	if e1 != nil {
		return .Allocation
	}
	buckets, e2 := make([]int, 2 * capacity, allocator)
	if e2 != nil {
		delete(cells, allocator)
		return .Allocation
	}
	dense, e3 := make([]^Entry, capacity, allocator)
	if e3 != nil {
		delete(buckets, allocator)
		delete(cells, allocator)
		return .Allocation
	}
	rows: []u32
	if nrows > 0 {
		r, e4 := make([]u32, nrows, allocator)
		if e4 != nil {
			delete(dense, allocator)
			delete(buckets, allocator)
			delete(cells, allocator)
			return .Allocation
		}
		rows = r
	}
	for i in 0 ..< len(buckets) {
		buckets[i] = -1
	}
	for i in 0 ..< capacity {
		cells[i].next_free = i + 1 if i + 1 < capacity else -1
		cells[i].bnext, cells[i].bprev, cells[i].lprev, cells[i].lnext = -1, -1, -1, -1
		if policy.slots > 0 {
			cells[i].pins = rows[i * policy.slots:(i + 1) * policy.slots]
		}
	}
	cells[capacity].bnext, cells[capacity].bprev, cells[capacity].lprev, cells[capacity].lnext = -1, -1, -1, -1
	cells[capacity].next_free = -1

	c.allocator = allocator
	c.backend = backend
	c.limits = limits
	c.policy = policy
	c.cells = cells
	c.buckets = buckets
	c.dense = dense
	c.rows = rows
	c.entries = dense[:0]
	c.lhead, c.ltail = -1, -1
	c.marker = capacity
	c.free_head = 0
	c.ready = true
	return .Ok
}

// Destroys every sprite oldest first and frees all storage with the original allocator.
// True for nil and already closed caches. False, unchanged, while any pin or frame is
// outstanding: the host must retire GPU work first.
destroy :: proc(c: ^Cache) -> bool {
	if c == nil || !c.ready {
		return true
	}
	if c.total_pins != 0 || c.phase != .Idle {
		return false
	}
	allocator := c.allocator
	i := c.lhead
	for i != -1 {
		cell := &c.cells[i]
		next := cell.lnext
		count_inc(c, .Resident)
		c.backend.destroy(c.backend.user, &cell.sprite)
		if len(cell.text) > 0 {
			delete(cell.text, allocator)
		}
		i = next
	}
	if c.rows != nil {
		delete(c.rows, allocator)
	}
	delete(c.dense, allocator)
	delete(c.buckets, allocator)
	delete(c.cells, allocator)
	c^ = {}
	return true
}

// ---- links ------------------------------------------------------------------------------------------

@(private)
lru_unlink :: proc(c: ^Cache, i: int) {
	cell := &c.cells[i]
	if cell.lprev != -1 {
		c.cells[cell.lprev].lnext = cell.lnext
	} else {
		c.lhead = cell.lnext
	}
	if cell.lnext != -1 {
		c.cells[cell.lnext].lprev = cell.lprev
	} else {
		c.ltail = cell.lprev
	}
	cell.lprev, cell.lnext = -1, -1
}

@(private)
lru_push :: proc(c: ^Cache, i: int) {
	cell := &c.cells[i]
	cell.lprev = c.ltail
	cell.lnext = -1
	if c.ltail != -1 {
		c.cells[c.ltail].lnext = i
	} else {
		c.lhead = i
	}
	c.ltail = i
}

@(private)
bucket_of :: #force_inline proc(c: ^Cache, hash: u64) -> int {
	return int(hash % u64(len(c.buckets)))
}

@(private)
bucket_insert :: proc(c: ^Cache, i: int) {
	cell := &c.cells[i]
	b := bucket_of(c, cell.hash)
	head := c.buckets[b]
	cell.bprev = -1
	cell.bnext = head
	if head != -1 {
		c.cells[head].bprev = i
	}
	c.buckets[b] = i
}

@(private)
bucket_remove :: proc(c: ^Cache, i: int) {
	cell := &c.cells[i]
	if cell.bprev != -1 {
		c.cells[cell.bprev].bnext = cell.bnext
	} else {
		c.buckets[bucket_of(c, cell.hash)] = cell.bnext
	}
	if cell.bnext != -1 {
		c.cells[cell.bnext].bprev = cell.bprev
	}
	cell.bprev, cell.bnext = -1, -1
}

// Index of the cell holding `p`, validated against the slab bounds and the cell size before
// anything is read through the pointer, then against the live cell and dense slice.
@(private)
entry_cell :: proc(c: ^Cache, p: ^Entry) -> (int, bool) {
	if c == nil || !c.ready || p == nil {
		return -1, false
	}
	base := uintptr(raw_data(c.cells))
	addr := uintptr(p)
	if base == 0 || addr < base {
		return -1, false
	}
	diff := addr - base
	if diff >= uintptr(c.limits.capacity) * size_of(Cell) || diff % size_of(Cell) != 0 {
		return -1, false
	}
	i := int(diff / size_of(Cell))
	cell := &c.cells[i]
	if !cell.live || cell.live_index < 0 || cell.live_index >= len(c.entries) || c.entries[cell.live_index] != p {
		return -1, false
	}
	return i, true
}

@(private)
cell_of_live :: #force_inline proc(c: ^Cache, e: ^Entry) -> int {
	return int((uintptr(e) - uintptr(raw_data(c.cells))) / size_of(Cell))
}

@(private)
cell_protected :: #force_inline proc(c: ^Cache, cell: ^Cell) -> bool {
	if c.policy.mode == .Slots {
		return cell.total != 0
	}
	return c.active != 0 && cell.stamp == c.active
}

// ---- lookup, acquisition ----------------------------------------------------------------------------

@(private)
find :: proc(c: ^Cache, key: Key, hash: u64) -> int {
	count_inc(c, .Lookup)
	i := c.buckets[bucket_of(c, hash)]
	for i != -1 {
		cell := &c.cells[i]
		count_inc(c, .Candidate)
		if cell.hash == hash && key_equal(&cell.entry, key) {
			return i
		}
		i = cell.bnext
	}
	return -1
}

@(private)
pin :: #force_inline proc(c: ^Cache, cell: ^Cell, slot: int) {
	if c.policy.mode == .Slots {
		cell.pins[slot] += 1
		cell.total += 1
		c.total_pins += 1
	} else {
		cell.stamp = c.active
	}
}

@(private)
touch :: proc(c: ^Cache, i: int) {
	if c.ltail == i {
		return
	}
	lru_unlink(c, i)
	lru_push(c, i)
}

// Removes a live, unprotected cell: unlinks it, hands its sprite back, frees the cloned key
// and swap-removes it from the dense slice in constant time.
@(private)
remove_cell :: proc(c: ^Cache, i: int) {
	cell := &c.cells[i]
	lru_unlink(c, i)
	bucket_remove(c, i)
	c.backend.destroy(c.backend.user, &cell.sprite)
	c.bytes -= cell.bytes
	if len(cell.text) > 0 {
		delete(cell.text, c.allocator)
	}
	at := cell.live_index
	last := len(c.entries) - 1
	moved := c.dense[last]
	if at != last {
		c.dense[at] = moved
		c.cells[cell_of_live(c, moved)].live_index = at
	}
	c.dense[last] = nil
	c.entries = c.dense[:last]
	row := cell.pins
	cell^ = {}
	cell.pins = row
	cell.bnext, cell.bprev, cell.lprev, cell.lnext = -1, -1, -1, -1
	cell.next_free = c.free_head
	c.free_head = i
}

@(private)
plan :: proc(c: ^Cache, charge: int) -> (victims: int, ok: bool) {
	count, retained := len(c.entries), c.bytes
	i := c.lhead
	for !fits_budget(count, c.limits.capacity, retained, c.limits.max_bytes, charge) {
		if i == -1 || i == c.marker {
			return 0, false
		}
		cell := &c.cells[i]
		count_inc(c, .Plan)
		if !cell_protected(c, cell) {
			victims += 1
			count -= 1
			retained -= cell.bytes
		}
		i = cell.lnext
	}
	return victims, true
}

@(private)
acquire :: proc(c: ^Cache, key: Key, slot: int) -> (^Entry, Status) {
	hash := hash_of(c, key)
	if i := find(c, key, hash); i >= 0 {
		cell := &c.cells[i]
		pin(c, cell, slot)
		touch(c, i)
		bump(&c.hits)
		return &cell.entry, .Ok
	}
	bump(&c.make_attempts)
	made: Made
	ok: bool
	if key.flags == {} {
		made, ok = c.backend.make(c.backend.user, key.text, key.size, key.rgba, key.scale)
	} else if c.backend.emphasize != nil {
		made, ok = c.backend.emphasize(c.backend.user, key.text, key.size, key.rgba, key.scale, key.flags)
	} else {
		return nil, .Failed
	}
	if !ok {
		if c.backend.failure != nil && c.backend.failure(c.backend.user) == .Allocation {
			return nil, .Allocation
		}
		return nil, .Failed
	}
	bump(&c.make_successes)
	if made.bytes < 0 || made.bytes > c.limits.max_bytes {
		c.backend.destroy(c.backend.user, &made.sprite)
		return nil, .Limit
	}
	victims, fits := plan(c, made.bytes)
	if !fits {
		c.backend.destroy(c.backend.user, &made.sprite)
		return nil, .Busy
	}
	text: string
	if len(key.text) > 0 {
		buf, err := make([]u8, len(key.text), c.allocator)
		if err != nil {
			c.backend.destroy(c.backend.user, &made.sprite)
			return nil, .Allocation
		}
		copy(buf, key.text)
		text = string(buf)
	}
	// No fallible work remains.
	n := 0
	i := c.lhead
	for n < victims && i != -1 && i != c.marker {
		cell := &c.cells[i]
		next := cell.lnext
		count_inc(c, .Commit)
		if !cell_protected(c, cell) {
			remove_cell(c, i)
			bump(&c.evictions)
			n += 1
		}
		i = next
	}
	idx := c.free_head
	cell := &c.cells[idx]
	c.free_head = cell.next_free
	row := cell.pins
	live_index := len(c.entries)
	cell^ = Cell {
		entry = Entry {
			text = text,
			size = key.size,
			rgba = key.rgba,
			scale = key.scale,
			flags = key.flags,
			sprite = made.sprite,
			bytes = made.bytes,
			ascent = made.ascent,
			descent = made.descent,
			advance = made.advance,
			cap     = made.cap,
			ink     = made.ink,
			pins = row,
		},
		hash = hash,
		live = true,
		live_index = live_index,
		bnext = -1,
		bprev = -1,
		lprev = -1,
		lnext = -1,
		next_free = -1,
	}
	c.dense[live_index] = &cell.entry
	c.entries = c.dense[:live_index + 1]
	bucket_insert(c, idx)
	lru_push(c, idx)
	c.bytes += made.bytes
	bump(&c.misses)
	pin(c, cell, slot)
	return &cell.entry, .Ok
}

// Returns the entry for the key, protected for `slot` until the matching release_slot.
// Failure returns nil and leaves membership, order, charges, pins and the hit, admission
// and eviction counts unchanged.
acquire_slot :: proc(c: ^Cache, key: Key, slot: int) -> (^Entry, Status) {
	if c == nil || !c.ready {
		return nil, .Invalid
	}
	if c.policy.mode != .Slots {
		return nil, .State
	}
	if slot < 0 || slot >= c.policy.slots || !key_valid(key) {
		return nil, .Invalid
	}
	if c.total_pins == max(u32) {
		return nil, .Exhausted
	}
	return acquire(c, key, slot)
}

// Releases one occurrence in constant time. False, unchanged, for wrong mode, unready
// cache, nil, invalid slot, foreign or stale pointers and zero counts.
release_slot :: proc(c: ^Cache, e: ^Entry, slot: int) -> bool {
	if c == nil || !c.ready || c.policy.mode != .Slots || slot < 0 || slot >= c.policy.slots {
		return false
	}
	i, ok := entry_cell(c, e)
	if !ok {
		return false
	}
	cell := &c.cells[i]
	if cell.pins[slot] == 0 {
		return false
	}
	cell.pins[slot] -= 1
	cell.total -= 1
	c.total_pins -= 1
	return true
}

// ---- single frame -----------------------------------------------------------------------------------

@(private)
frame_ready :: #force_inline proc(c: ^Cache, id: Frame_Id, from: Phase) -> Status {
	if c == nil || !c.ready {
		return .Invalid
	}
	if c.policy.mode != .Frame || c.phase != from || id == 0 || id != c.active {
		return .State
	}
	return .Ok
}

@(private)
frame_idle :: proc(c: ^Cache) {
	lru_unlink(c, c.marker)
	count_inc(c, .Frame_Link)
	c.active = 0
	c.phase = .Idle
}

// Idle to Preparing: a marker at the newest position separates unprotected residents from
// the frame's acquisitions.
begin_frame :: proc(c: ^Cache) -> (Frame_Id, Status) {
	if c == nil || !c.ready {
		return 0, .Invalid
	}
	if c.policy.mode != .Frame || c.phase != .Idle {
		return 0, .State
	}
	if c.last_id == max(Frame_Id) {
		return 0, .Exhausted
	}
	c.last_id += 1
	c.active = c.last_id
	c.phase = .Preparing
	lru_push(c, c.marker)
	count_inc(c, .Frame_Link)
	return c.active, .Ok
}

acquire_frame :: proc(c: ^Cache, id: Frame_Id, key: Key) -> (^Entry, Status) {
	if st := frame_ready(c, id, .Preparing); st != .Ok {
		return nil, st
	}
	if !key_valid(key) {
		return nil, .Invalid
	}
	return acquire(c, key, 0)
}

// Preparing to Idle: preparation unwound (including Busy or Limit).
abort_frame :: proc(c: ^Cache, id: Frame_Id) -> Status {
	if st := frame_ready(c, id, .Preparing); st != .Ok {
		return st
	}
	frame_idle(c)
	return .Ok
}

// Preparing to Pending: preparation succeeded, encoding follows.
seal_frame :: proc(c: ^Cache, id: Frame_Id) -> Status {
	if st := frame_ready(c, id, .Preparing); st != .Ok {
		return st
	}
	c.phase = .Pending
	return .Ok
}

// Pending to Idle: the host confirms nothing was submitted.
discard_frame :: proc(c: ^Cache, id: Frame_Id) -> Status {
	if st := frame_ready(c, id, .Pending); st != .Ok {
		return st
	}
	frame_idle(c)
	return .Ok
}

// Pending to Inflight: the host observed submission.
submit_frame :: proc(c: ^Cache, id: Frame_Id) -> Status {
	if st := frame_ready(c, id, .Pending); st != .Ok {
		return st
	}
	c.phase = .Inflight
	return .Ok
}

// Inflight to Idle: the host confirmed the GPU finished (or failed) the frame.
complete_frame :: proc(c: ^Cache, id: Frame_Id) -> Status {
	if st := frame_ready(c, id, .Inflight); st != .Ok {
		return st
	}
	frame_idle(c)
	return .Ok
}

// ---- inspection -------------------------------------------------------------------------------------

stats :: proc(c: ^Cache) -> Stats {
	if c == nil || !c.ready {
		return {}
	}
	return Stats {
		ready = true,
		live = len(c.entries),
		bytes = c.bytes,
		total_pins = c.total_pins,
		hits = c.hits,
		admissions = c.misses,
		evictions = c.evictions,
		make_attempts = c.make_attempts,
		make_successes = c.make_successes,
	}
}

phase :: proc(c: ^Cache) -> Phase {
	if c == nil || !c.ready {
		return .Idle
	}
	return c.phase
}

active_frame :: proc(c: ^Cache) -> Frame_Id {
	if c == nil || !c.ready {
		return 0
	}
	return c.active
}

// The most recent Frame_Id handed out by begin_frame in this cache lifetime (zero before any).
last_frame :: proc(c: ^Cache) -> Frame_Id {
	if c == nil || !c.ready {
		return 0
	}
	return c.last_id
}

// The protection contract chosen at init (Slots for an unready cache).
mode_of :: proc(c: ^Cache) -> Mode {
	if c == nil || !c.ready {
		return .Slots
	}
	return c.policy.mode
}

// Whether eviction or teardown is currently forbidden for the entry. Foreign and misaligned
// pointers never dereference out-of-slab memory.
is_protected :: proc(c: ^Cache, e: ^Entry) -> bool {
	i, ok := entry_cell(c, e)
	if !ok {
		return false
	}
	return cell_protected(c, &c.cells[i])
}

// Writes the live entries oldest first, without the marker, into `dst`. Fails without
// writes when dst is short. The pointers expire on the next mutation.
ordered_entries :: proc(c: ^Cache, dst: []^Entry) -> (int, bool) {
	if c == nil || !c.ready || len(dst) < len(c.entries) {
		return 0, false
	}
	n := 0
	i := c.lhead
	for i != -1 {
		if i != c.marker {
			if n >= len(dst) {
				return 0, false
			}
			dst[n] = &c.cells[i].entry
			n += 1
		}
		i = c.cells[i].lnext
	}
	return n, true
}
