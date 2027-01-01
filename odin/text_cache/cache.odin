package text_cache

// A bounded two layer cache with explicit ownership.
//
//   shape  : width independent native shaping of one segment
//   layout : width dependent breaking of one live shape
//
// Entries live in individually allocated stable nodes. A lookup lends a
// ticket; the entry (and through its parent edge the shape of a layout) cannot
// be reclaimed until the ticket is released. Removing visibility never revokes
// an outstanding borrow. Single owner thread, no reentrant callbacks, and the
// cache address is stable from init to a successful destroy.
//
// Every admission is planned first (victims, bucket growth, ticket) and only
// then committed with no allocation, so a rejection or allocation failure
// leaves membership, charges, recency and tickets untouched.

import "base:runtime"
import "core:sync"

A :: runtime.Allocator

TICKET_SLOTS :: 64
MIN_BUCKETS :: 8
RECENT_AGE :: 2
DEFAULT_BUDGET :: 2 * 1024 * 1024
PTR_BYTES :: u64(size_of(rawptr))

Status :: enum u8 {
	Ok,
	Hit,
	Miss,
	Invalid, // malformed key, ticket, or payload; nothing changed
	Duplicate, // the exact key is already visible
	Stale, // ticket is not a live borrow of this cache
	Retired_Parent, // parent shape is no longer visible
	No_Room, // admission cannot fit within the budget
	Zero_Budget, // storage disabled
	Out_Of_Memory, // cache-only allocation failure
	Exhausted, // checked identity or ticket space is used up
	Busy, // destroy with outstanding tickets
	Bad_Cost, // supplied cost differs from the recomputed one
}

Kind :: enum u8 {
	Shape,
	Layout,
}

// Cost is the adapter's account of one payload: Odin allocation request
// sizes owned by the payload and the deterministic native estimate.
Cost :: struct {
	odin_bytes:   u64,
	native_bytes: u64,
}

Ticket :: struct {
	owner:  u64,
	slot:   u32,
	serial: u64,
}

// Limits lower the checked identity ceilings. Zero means the type maximum
// (tickets: TICKET_SLOTS). Tests use small limits to reach exhaustion.
Limits :: struct {
	epoch:    u64,
	serial:   u64,
	pins:     u64,
	entry_id: u64,
	edges:    u64,
	tickets:  u32,
	// min_buckets is the smallest index capacity (a power of two, default 8).
	min_buckets: u64,
}

Stats :: struct {
	epoch:                    u64,
	visible, retired:         u64,
	shapes, layouts:          u64, // visible counts per layer
	pins:                     u64,
	shape_hits, shape_misses: u64,
	layout_hits, layout_misses: u64,
	evictions:                u64,
	invalidations:            u64,
	bypasses:                 u64,
	budget:                   u64,
	index_bytes:              u64,
	odin_bytes:               u64,
	native_bytes:             u64,
	retained:                 u64, // odin + native + index (the bounded sum)
	peak:                     u64,
	header_bytes:             u64, // fixed header, reported separately
}

Node :: struct($S: typeid, $L: typeid) {
	kind:             Kind,
	visible:          bool,
	planned:          bool,
	hash:             u64,
	id:               u64,
	last_epoch:       u64,
	pins:             u64,
	edges:            u64, // live children, retired included
	planned_children: u64,
	victim_next:      ^Node(S, L), // planning list link, valid only inside an admission
	parent:           ^Node(S, L),
	bucket_next:      ^Node(S, L),
	all_prev:         ^Node(S, L),
	all_next:         ^Node(S, L),
	// lifetime: age links borrow cache-owned nodes. retire unlinks them before reclaim.
	age_prev, age_next: ^Node(S, L),
	skey:             Shape_Key,
	lkey:             Layout_Key,
	cost:             Cost,
	charge:           u64, // complete charge of this node
	odin_part:        u64,
	shape:            S,
	layout:           L,
}

Slot :: struct($S: typeid, $L: typeid) {
	live:   bool,
	serial: u64,
	node:   ^Node(S, L),
}

Cache :: struct($S: typeid, $L: typeid) {
	allocator:       A,
	budget:          u64,
	owner:           u64,
	ready:           bool,
	limits:          Limits,
	epoch:           u64,
	next_id:         u64,
	ticket_serial:   u64,
	active:          u64,
	buckets:         []^Node(S, L),
	head:            ^Node(S, L), // every live node, visible or retired
	age_first, age_last: [Kind]^Node(S, L),
	visible:         u64,
	retired:         u64,
	nodes_charge:    u64,
	odin_bytes:      u64,
	native_bytes:    u64,
	index_bytes:     u64,
	peak:            u64,
	stats:           Stats, // counters only; gauges are filled by `stats`
	shape_destroy:   proc(^S, A),
	layout_destroy:  proc(^L, A),
	shape_cost:      proc(^S) -> Cost,
	layout_cost:     proc(^L) -> Cost,
	hasher:          proc(u64) -> u64, // test hook; nil keeps the digest
	slots:           [TICKET_SLOTS]Slot(S, L),
}

@(private)
owner_counter: u64

@(private)
next_owner :: proc(counter: ^u64) -> (u64, bool) {
	for {
		current := sync.atomic_load(counter)
		if current == max(u64) {
			return 0, false
		}
		_, swapped := sync.atomic_compare_exchange_strong(counter, current, current + 1)
		if swapped {
			return current + 1, true
		}
	}
}

// ---------------------------------------------------------------------------
// Pure decision helpers. They are the executable counterparts of the Lean
// obligations in proofs/Verified.lean.

// succ_checked is the checked successor below a ceiling.
succ_checked :: proc(value, ceiling: u64) -> (u64, bool) {
	if value >= ceiling {
		return value, false
	}
	return value + 1, true
}

// is_recent: age at most RECENT_AGE by ordered subtraction.
is_recent :: proc(epoch, last: u64) -> bool {
	return last <= epoch && epoch - last <= RECENT_AGE
}

// admission_fits decides R - F + C + delta <= B without overflow, given
// F <= R <= B. Any violated precondition rejects.
admission_fits :: proc(retained, freed, budget, charge, delta: u64) -> bool {
	if freed > retained || retained > budget {
		return false
	}
	available := budget - (retained - freed)
	return charge <= available && delta <= available - charge
}

pow2_at_least :: proc(n: u64) -> (u64, bool) {
	value := u64(1)
	for value < n {
		if value > max(u64) / 2 {
			return 0, false
		}
		value *= 2
	}
	return value, true
}

// native_estimate: 512*T + 128*A + 64*S + 256*Fnt + 2*U + 48*I + 16*G with
// checked arithmetic.
native_estimate :: proc(typesetters, attributed, strings, fonts, units, intervals, glyphs: u64) -> (u64, bool) {
	terms := [7][2]u64{{512, typesetters}, {128, attributed}, {64, strings}, {256, fonts}, {2, units}, {48, intervals}, {16, glyphs}}
	total: u64
	for term in terms {
		if term[1] != 0 && term[0] > max(u64) / term[1] {
			return 0, false
		}
		product := term[0] * term[1]
		if product > max(u64) - total {
			return 0, false
		}
		total += product
	}
	return total, true
}

@(private)
mul_checked :: proc(lhs, rhs: u64) -> (u64, bool) {
	if lhs != 0 && rhs > max(u64) / lhs {
		return 0, false
	}
	return lhs * rhs, true
}

@(private)
add_checked :: proc(lhs, rhs: u64) -> (u64, bool) {
	if rhs > max(u64) - lhs {
		return 0, false
	}
	return lhs + rhs, true
}

// ---------------------------------------------------------------------------
// Lifecycle

init :: proc(
	c: ^Cache($S, $L),
	a: A,
	budget: u64,
	shape_destroy: proc(^S, A),
	layout_destroy: proc(^L, A),
	shape_cost: proc(^S) -> Cost,
	layout_cost: proc(^L) -> Cost,
	limits := Limits{},
) -> Status {
	if c == nil || a.procedure == nil || shape_destroy == nil || layout_destroy == nil || shape_cost == nil || layout_cost == nil {
		return .Invalid
	}
	if limits.tickets > TICKET_SLOTS || limits.min_buckets > 1 << 20 || (limits.min_buckets & (limits.min_buckets - 1)) != 0 && limits.min_buckets != 0 {
		return .Invalid
	}
	// A live cache owns nodes, keys and native handles; re-initialising it
	// would orphan them. Reject before issuing an owner id.
	if c.ready {
		return .Busy
	}
	owner, issued := next_owner(&owner_counter)
	if !issued {
		return .Exhausted
	}
	c^ = {}
	c.allocator = a
	c.budget = budget
	c.owner = owner
	c.limits = limits
	c.limits.epoch = limits.epoch if limits.epoch != 0 else max(u64)
	c.limits.serial = limits.serial if limits.serial != 0 else max(u64)
	c.limits.pins = limits.pins if limits.pins != 0 else max(u64)
	c.limits.entry_id = limits.entry_id if limits.entry_id != 0 else max(u64)
	c.limits.edges = limits.edges if limits.edges != 0 else max(u64)
	c.limits.tickets = limits.tickets if limits.tickets != 0 else TICKET_SLOTS
	c.limits.min_buckets = limits.min_buckets if limits.min_buckets != 0 else MIN_BUCKETS
	c.shape_destroy = shape_destroy
	c.layout_destroy = layout_destroy
	c.shape_cost = shape_cost
	c.layout_cost = layout_cost
	c.ready = true
	return .Ok
}

// destroy returns Busy, unchanged, while a ticket is outstanding.
destroy :: proc(c: ^Cache($S, $L)) -> Status {
	if c == nil || !c.ready {
		return .Invalid
	}
	if c.active > 0 {
		return .Busy
	}
	retire_all(c)
	sweep_retired(c)
	free_index(c)
	c^ = {}
	return .Ok
}

// begin_frame advances the epoch once per cached build. At the ceiling it
// returns Exhausted unchanged and the caller uses its uncached path.
begin_frame :: proc(c: ^Cache($S, $L)) -> Status {
	if c == nil || !c.ready {
		return .Invalid
	}
	next, ok := succ_checked(c.epoch, c.limits.epoch)
	if !ok {
		return .Exhausted
	}
	c.epoch = next
	return .Ok
}

note_bypass :: proc(c: ^Cache($S, $L)) {
	if c != nil && c.ready && c.stats.bypasses < max(u64) {
		c.stats.bypasses += 1
	}
}

stats :: proc(c: ^Cache($S, $L)) -> Stats {
	if c == nil || !c.ready {
		return {}
	}
	out := c.stats
	out.epoch = c.epoch
	out.visible = c.visible
	out.retired = c.retired
	out.pins = c.active
	out.budget = c.budget
	out.index_bytes = c.index_bytes
	out.odin_bytes = c.odin_bytes
	out.native_bytes = c.native_bytes
	out.retained = c.nodes_charge + c.index_bytes
	out.peak = c.peak
	out.header_bytes = u64(size_of(Cache(S, L)))
	cursor := c.head
	for cursor != nil {
		if cursor.visible {
			if cursor.kind == .Shape {
				out.shapes += 1
			} else {
				out.layouts += 1
			}
		}
		cursor = cursor.all_next
	}
	return out
}

// ---------------------------------------------------------------------------
// Tickets

@(private)
find_slot :: proc(c: ^Cache($S, $L)) -> (int, bool) {
	for i in 0 ..< int(c.limits.tickets) {
		if !c.slots[i].live {
			return i, true
		}
	}
	return 0, false
}

// Resolves a ticket to its node without side effects.
@(private)
resolve :: proc(c: ^Cache($S, $L), t: Ticket) -> ^Node(S, L) {
	if c == nil || !c.ready || t.owner != c.owner || t.owner == 0 || int(t.slot) >= int(c.limits.tickets) {
		return nil
	}
	slot := &c.slots[t.slot]
	if !slot.live || slot.serial != t.serial {
		return nil
	}
	return slot.node
}

// Checks every limit needed for a new borrow of `node` before mutation.
@(private)
borrow_ready :: proc(c: ^Cache($S, $L), node: ^Node(S, L)) -> (int, Status) {
	slot, found := find_slot(c)
	if !found {
		return 0, .Exhausted
	}
	if _, ok := succ_checked(c.ticket_serial, c.limits.serial); !ok {
		return 0, .Exhausted
	}
	if node != nil {
		if _, ok := succ_checked(node.pins, c.limits.pins); !ok {
			return 0, .Exhausted
		}
	}
	return slot, .Ok
}

@(private)
issue :: proc(c: ^Cache($S, $L), slot: int, node: ^Node(S, L)) -> Ticket {
	c.ticket_serial += 1
	c.slots[slot] = Slot(S, L){true, c.ticket_serial, node}
	node.pins += 1
	c.active += 1
	return Ticket{c.owner, u32(slot), c.ticket_serial}
}

// release consumes a ticket once. A stale, foreign or copied ticket changes
// nothing. The last release of a retired entry reclaims it, and then a
// retired parent that lost its last edge.
release :: proc(c: ^Cache($S, $L), t: Ticket) -> Status {
	node := resolve(c, t)
	if node == nil {
		return .Stale
	}
	c.slots[t.slot] = {}
	node.pins -= 1
	c.active -= 1
	if !node.visible && node.pins == 0 && node.edges == 0 {
		parent := node.parent
		reclaim(c, node)
		if parent != nil && !parent.visible && parent.pins == 0 && parent.edges == 0 {
			reclaim(c, parent)
		}
	}
	return .Ok
}

// shape_data lends the shape payload until the ticket is released.
shape_data :: proc(c: ^Cache($S, $L), t: Ticket) -> ^S {
	node := resolve(c, t)
	if node == nil || node.kind != .Shape {
		return nil
	}
	return &node.shape
}

layout_data :: proc(c: ^Cache($S, $L), t: Ticket) -> ^L {
	node := resolve(c, t)
	if node == nil || node.kind != .Layout {
		return nil
	}
	return &node.layout
}

// ---------------------------------------------------------------------------
// Index

@(private)
digest :: proc(c: ^Cache($S, $L), h: u64) -> u64 {
	if c.hasher != nil {
		return c.hasher(h)
	}
	return h
}

@(private)
bucket_of :: proc(buckets: []^Node($S, $L), hash: u64) -> int {
	return int(hash & u64(len(buckets) - 1))
}

@(private)
bucket_link :: proc(buckets: []^Node($S, $L), node: ^Node(S, L)) {
	index := bucket_of(buckets, node.hash)
	node.bucket_next = buckets[index]
	buckets[index] = node
}

@(private)
bucket_unlink :: proc(c: ^Cache($S, $L), node: ^Node(S, L)) {
	if len(c.buckets) == 0 {
		return
	}
	slot := &c.buckets[bucket_of(c.buckets, node.hash)]
	for slot^ != nil {
		if slot^ == node {
			slot^ = node.bucket_next
			node.bucket_next = nil
			return
		}
		slot = &slot^.bucket_next
	}
}

@(private)
free_index :: proc(c: ^Cache($S, $L)) {
	if c.buckets != nil {
		delete(c.buckets, c.allocator)
		c.buckets = nil
	}
	c.index_bytes = 0
}

@(private)
find_shape :: proc(c: ^Cache($S, $L), hash: u64, key: Shape_Key) -> ^Node(S, L) {
	if len(c.buckets) == 0 {
		return nil
	}
	node := c.buckets[bucket_of(c.buckets, hash)]
	for node != nil {
		if node.visible && node.kind == .Shape && node.hash == hash && shape_key_equal(node.skey, key) {
			return node
		}
		node = node.bucket_next
	}
	return nil
}

@(private)
find_layout :: proc(c: ^Cache($S, $L), hash: u64, parent: ^Node(S, L), key: Layout_Key) -> ^Node(S, L) {
	if len(c.buckets) == 0 {
		return nil
	}
	node := c.buckets[bucket_of(c.buckets, hash)]
	for node != nil {
		if node.visible && node.kind == .Layout && node.hash == hash && node.parent == parent && layout_key_equal(node.lkey, key) {
			return node
		}
		node = node.bucket_next
	}
	return nil
}

@(private)
touch :: proc(c: ^Cache($S, $L), node: ^Node(S, L)) {
	if node.last_epoch == c.epoch {return}
	if node.visible {age_unlink(c, node)}
	node.last_epoch = c.epoch
	if node.visible {age_link(c, node)}
}

// Each kind keeps its visible nodes in ascending (last_epoch, id) order.
@(private)
age_link :: proc(c: ^Cache($S, $L), node: ^Node(S, L)) {
	after := c.age_last[node.kind]
	for after != nil && (after.last_epoch > node.last_epoch || after.last_epoch == node.last_epoch && after.id > node.id) {
		after = after.age_prev
	}
	node.age_prev = after
	if after != nil {
		node.age_next = after.age_next
		after.age_next = node
	} else {
		node.age_next = c.age_first[node.kind]
		c.age_first[node.kind] = node
	}
	if node.age_next != nil {node.age_next.age_prev = node} else {c.age_last[node.kind] = node}
}

@(private)
age_unlink :: proc(c: ^Cache($S, $L), node: ^Node(S, L)) {
	if node.age_prev != nil {node.age_prev.age_next = node.age_next} else {c.age_first[node.kind] = node.age_next}
	if node.age_next != nil {node.age_next.age_prev = node.age_prev} else {c.age_last[node.kind] = node.age_prev}
	node.age_prev, node.age_next = nil, nil
}

@(private)
count :: proc(counter: ^u64) {
	if counter^ < max(u64) {
		counter^ += 1
	}
}

// ---------------------------------------------------------------------------
// Lookup

// acquire_shape lends the visible shape of an exact key. Miss grants nothing.
acquire_shape :: proc(c: ^Cache($S, $L), key: Shape_Key) -> (Ticket, Status) {
	if c == nil || !c.ready || !valid_shape_key(key) {
		return {}, .Invalid
	}
	hash := digest(c, shape_digest(key))
	node := find_shape(c, hash, key)
	if node == nil {
		count(&c.stats.shape_misses)
		return {}, .Miss
	}
	slot, status := borrow_ready(c, node)
	if status != .Ok {
		return {}, status
	}
	touch(c, node)
	count(&c.stats.shape_hits)
	return issue(c, slot, node), .Hit
}

// acquire_layout looks up the layout of a live parent ticket and refreshes the
// parent on a hit.
acquire_layout :: proc(c: ^Cache($S, $L), parent: Ticket, key: Layout_Key) -> (Ticket, Status) {
	if c == nil || !c.ready || !valid_layout_key(key) {
		return {}, .Invalid
	}
	shape := resolve(c, parent)
	if shape == nil || shape.kind != .Shape {
		return {}, .Stale
	}
	if !shape.visible {
		return {}, .Retired_Parent
	}
	hash := digest(c, layout_digest(shape.id, key))
	node := find_layout(c, hash, shape, key)
	if node == nil {
		count(&c.stats.layout_misses)
		return {}, .Miss
	}
	slot, status := borrow_ready(c, node)
	if status != .Ok {
		return {}, status
	}
	touch(c, node)
	touch(c, shape)
	count(&c.stats.layout_hits)
	return issue(c, slot, node), .Hit
}

// ---------------------------------------------------------------------------
// Reclamation

@(private)
all_unlink :: proc(c: ^Cache($S, $L), node: ^Node(S, L)) {
	if node.all_prev != nil {
		node.all_prev.all_next = node.all_next
	} else {
		c.head = node.all_next
	}
	if node.all_next != nil {
		node.all_next.all_prev = node.all_prev
	}
	node.all_prev, node.all_next = nil, nil
}

@(private)
free_shape_key :: proc(key: ^Shape_Key, a: A) {
	if len(key.text) > 0 {
		delete(key.text, a)
	}
	if len(key.family) > 0 {
		delete(key.family, a)
	}
	if len(key.language) > 0 {
		delete(key.language, a)
	}
	if len(key.runs) > 0 {
		delete(key.runs, a)
	}
	if len(key.frags) > 0 {
		delete(key.frags, a)
	}
	key^ = {}
}

// reclaim frees an entry that is no longer referenced: it runs the payload
// destructor once, drops the parent edge after it, frees key and node and
// subtracts the saved charge once.
@(private)
reclaim :: proc(c: ^Cache($S, $L), node: ^Node(S, L)) {
	if node.kind == .Layout {
		c.layout_destroy(&node.layout, c.allocator)
		if node.parent != nil {
			node.parent.edges -= 1
		}
	} else {
		c.shape_destroy(&node.shape, c.allocator)
	}
	if !node.visible {
		c.retired -= 1
	}
	all_unlink(c, node)
	c.nodes_charge -= node.charge
	c.odin_bytes -= node.odin_part
	c.native_bytes -= node.cost.native_bytes
	free_shape_key(&node.skey, c.allocator)
	free(node, c.allocator)
}

// retire removes visibility. The entry stays charged and reachable through
// existing tickets and parent edges.
@(private)
retire :: proc(c: ^Cache($S, $L), node: ^Node(S, L)) {
	bucket_unlink(c, node)
	age_unlink(c, node)
	node.visible = false
	c.visible -= 1
	c.retired += 1
}

@(private)
retire_all :: proc(c: ^Cache($S, $L)) {
	cursor := c.head
	for cursor != nil {
		if cursor.visible {
			retire(c, cursor)
		}
		cursor = cursor.all_next
	}
}

// Frees every retired entry without borrows: layouts first so that a parent
// that lost its last edge is reclaimed in the second pass.
@(private)
sweep_retired :: proc(c: ^Cache($S, $L)) {
	for pass in 0 ..< 2 {
		cursor := c.head
		for cursor != nil {
			next := cursor.all_next
			if !cursor.visible && cursor.pins == 0 && cursor.edges == 0 && (cursor.kind == .Layout) == (pass == 0) {
				reclaim(c, cursor)
			}
			cursor = next
		}
	}
}

// invalidate_shape hides the exact shape and all of its layouts (children
// before parent). Unpinned entries are freed now, pinned ones when released.
invalidate_shape :: proc(c: ^Cache($S, $L), key: Shape_Key) -> Status {
	if c == nil || !c.ready || !valid_shape_key(key) {
		return .Invalid
	}
	node := find_shape(c, digest(c, shape_digest(key)), key)
	if node == nil {
		return .Miss
	}
	cursor := c.head
	for cursor != nil {
		if cursor.kind == .Layout && cursor.visible && cursor.parent == node {
			retire(c, cursor)
		}
		cursor = cursor.all_next
	}
	retire(c, node)
	count(&c.stats.invalidations)
	sweep_retired(c)
	if c.visible == 0 {
		free_index(c)
	}
	return .Ok
}

// clear hides everything. Counters, epoch and identity sequences are kept.
clear_all :: proc(c: ^Cache($S, $L)) -> Status {
	if c == nil || !c.ready {
		return .Invalid
	}
	retire_all(c)
	sweep_retired(c)
	free_index(c)
	count(&c.stats.invalidations)
	return .Ok
}

// ---------------------------------------------------------------------------
// Publication

@(private)
clone_shape_key :: proc(key: Shape_Key, a: A) -> (out: Shape_Key, ok: bool) {
	fail :: proc(out: ^Shape_Key, a: A) -> (Shape_Key, bool) {
		free_shape_key(out, a)
		return {}, false
	}
	out.slot, out.font_key, out.provider = key.slot, key.font_key, key.provider
	out.size, out.weight, out.italic, out.tracking = key.size, key.weight, key.italic, key.tracking
	out.scale_x, out.scale_y = key.scale_x, key.scale_y
	if len(key.text) > 0 {
		bytes, err := make([]u8, len(key.text), a)
		if err != nil {
			return fail(&out, a)
		}
		copy(bytes, key.text)
		out.text = string(bytes)
	}
	if len(key.family) > 0 {
		bytes, err := make([]u8, len(key.family), a)
		if err != nil {
			return fail(&out, a)
		}
		copy(bytes, key.family)
		out.family = string(bytes)
	}
	if len(key.language) > 0 {
		bytes, err := make([]u8, len(key.language), a)
		if err != nil {
			return fail(&out, a)
		}
		copy(bytes, key.language)
		out.language = string(bytes)
	}
	if len(key.runs) > 0 {
		runs, err := make([]Run_Key, len(key.runs), a)
		if err != nil {
			return fail(&out, a)
		}
		copy(runs, key.runs)
		out.runs = runs
	}
	if len(key.frags) > 0 {
		frags, err := make([]Frag_Key, len(key.frags), a)
		if err != nil {
			return fail(&out, a)
		}
		copy(frags, key.frags)
		out.frags = frags
	}
	return out, true
}

// Allocates the detached node with its charge. On failure nothing remains.
@(private)
prepare_node :: proc(c: ^Cache($S, $L), kind: Kind, skey: Shape_Key, lkey: Layout_Key, parent: ^Node(S, L), cost: Cost) -> (node: ^Node(S, L), status: Status) {
	if c.budget == 0 {
		return nil, .Zero_Budget
	}
	key_bytes: u64
	if kind == .Shape {
		key_ok: bool
		key_bytes, key_ok = shape_key_bytes(skey)
		if !key_ok {
			return nil, .Invalid
		}
	}
	odin_part, ok := add_checked(u64(size_of(Node(S, L))), key_bytes)
	if !ok {
		return nil, .Invalid
	}
	odin_part, ok = add_checked(odin_part, cost.odin_bytes)
	if !ok {
		return nil, .Invalid
	}
	charge: u64
	charge, ok = add_checked(odin_part, cost.native_bytes)
	if !ok {
		return nil, .Invalid
	}
	if charge > c.budget {
		return nil, .No_Room
	}
	allocated, err := new(Node(S, L), c.allocator)
	if err != nil {
		return nil, .Out_Of_Memory
	}
	allocated.kind = kind
	allocated.parent = parent
	allocated.lkey = lkey
	allocated.cost = cost
	allocated.charge = charge
	allocated.odin_part = odin_part
	if kind == .Shape {
		cloned, cloned_ok := clone_shape_key(skey, c.allocator)
		if !cloned_ok {
			free(allocated, c.allocator)
			return nil, .Out_Of_Memory
		}
		allocated.skey = cloned
	}
	return allocated, .Ok
}

@(private)
discard_node :: proc(c: ^Cache($S, $L), node: ^Node(S, L)) {
	free_shape_key(&node.skey, c.allocator)
	free(node, c.allocator)
}

// Plan is the detached part of an admission. Victims are threaded through the
// nodes themselves (victim_next), so planning allocates only the replacement
// bucket array.
@(private)
Plan :: struct($S: typeid, $L: typeid) {
	first, last: ^Node(S, L),
	new_buckets: []^Node(S, L),
	new_cap:     u64,
}

// Chooses the minimum unplanned visible unpinned victim by
// (is_recent, is_shape, last_epoch, id). A shape needs all children planned.
@(private)
pick_victim :: proc(c: ^Cache($S, $L)) -> ^Node(S, L) {
	for recent in ([2]bool{false, true}) {
		for kind in ([2]Kind{.Layout, .Shape}) {
			for node := c.age_first[kind]; node != nil; node = node.age_next {
				age := is_recent(c.epoch, node.last_epoch)
				if age && !recent {break}
				if age != recent {continue}
				if node.planned || node.pins != 0 {continue}
				if kind == .Shape && node.edges != node.planned_children {continue}
				return node
			}
		}
	}
	return nil
}

@(private)
unplan :: proc(plan: ^Plan($S, $L)) {
	for victim := plan.first; victim != nil; victim = victim.victim_next {
		victim.planned = false
		if victim.parent != nil {
			victim.parent.planned_children = 0
		}
	}
}

// plan_admission performs the whole fallible part of an admission. Temporary
// planning state is restored before returning in every case.
@(private)
plan_admission :: proc(c: ^Cache($S, $L), charge: u64, plan: ^Plan(S, L)) -> Status {
	if c.budget == 0 {
		return .Zero_Budget
	}
	retained, retained_ok := add_checked(c.nodes_charge, c.index_bytes)
	if !retained_ok || retained > c.budget {
		return .No_Room
	}
	freed: u64
	removed_visible: u64
	status := Status.No_Room
	for {
		survivors := c.visible - removed_visible + 1
		wanted, pow_ok := pow2_at_least(survivors)
		capacity := max(u64(len(c.buckets)), c.limits.min_buckets, wanted)
		if !pow_ok || capacity > max(u64) / PTR_BYTES {
			status = .Invalid
			break
		}
		delta := capacity * PTR_BYTES - c.index_bytes
		if admission_fits(retained, freed, c.budget, charge, delta) {
			plan.new_cap = capacity
			status = .Ok
			break
		}
		victim := pick_victim(c)
		if victim == nil {
			break
		}
		victim.victim_next = nil
		if plan.last == nil {
			plan.first = victim
		} else {
			plan.last.victim_next = victim
		}
		plan.last = victim
		victim.planned = true
		if victim.parent != nil {
			victim.parent.planned_children += 1
		}
		freed, _ = add_checked(freed, victim.charge)
		removed_visible += 1
	}
	unplan(plan)
	if status == .Ok && plan.new_cap > u64(len(c.buckets)) {
		buckets, err := make([]^Node(S, L), int(plan.new_cap), c.allocator)
		if err != nil {
			return .Out_Of_Memory
		}
		plan.new_buckets = buckets
	}
	return status
}

@(private)
discard_plan :: proc(c: ^Cache($S, $L), plan: ^Plan(S, L)) {
	if plan.new_buckets != nil {
		delete(plan.new_buckets, c.allocator)
		plan.new_buckets = nil
	}
	for victim := plan.first; victim != nil; {
		next := victim.victim_next
		victim.victim_next = nil
		victim = next
	}
	plan.first, plan.last = nil, nil
}

// commit has no allocation and no fallible callback besides destructors.
@(private)
commit :: proc(c: ^Cache($S, $L), node: ^Node(S, L), plan: ^Plan(S, L), hash: u64) {
	for victim := plan.first; victim != nil; {
		next := victim.victim_next
		retire(c, victim)
		count(&c.stats.evictions)
		reclaim(c, victim)
		victim = next
	}
	plan.first, plan.last = nil, nil
	if plan.new_buckets != nil {
		cursor := c.head
		for cursor != nil {
			if cursor.visible {
				cursor.bucket_next = nil
				bucket_link(plan.new_buckets, cursor)
			}
			cursor = cursor.all_next
		}
		free_index(c)
		c.buckets = plan.new_buckets
		c.index_bytes = u64(len(c.buckets)) * PTR_BYTES
		plan.new_buckets = nil
	}
	node.hash = hash
	node.id = c.next_id + 1
	c.next_id += 1
	node.last_epoch = c.epoch
	node.visible = true
	age_link(c, node)
	bucket_link(c.buckets, node)
	node.all_next = c.head
	if c.head != nil {
		c.head.all_prev = node
	}
	c.head = node
	c.visible += 1
	c.nodes_charge += node.charge
	c.odin_bytes += node.odin_part
	c.native_bytes += node.cost.native_bytes
	total := c.nodes_charge + c.index_bytes
	if total > c.peak {
		c.peak = total
	}
}

@(private)
entry_ready :: proc(c: ^Cache($S, $L)) -> Status {
	if c.next_id >= c.limits.entry_id {
		return .Exhausted
	}
	return .Ok
}

// publish_shape moves a constructed payload into the cache and returns a
// pinned ticket. On any non-Ok status the payload stays with the caller and
// the cache is unchanged.
publish_shape :: proc(c: ^Cache($S, $L), key: Shape_Key, payload: ^S, cost: Cost) -> (Ticket, Status) {
	if c == nil || !c.ready || payload == nil || !valid_shape_key(key) {
		return {}, .Invalid
	}
	hash := digest(c, shape_digest(key))
	if find_shape(c, hash, key) != nil {
		return {}, .Duplicate
	}
	if c.shape_cost(payload) != cost {
		return {}, .Bad_Cost
	}
	if status := entry_ready(c); status != .Ok {
		return {}, status
	}
	slot, ready := borrow_ready(c, nil)
	if ready != .Ok {
		return {}, ready
	}
	node, prepared := prepare_node(c, .Shape, key, {}, nil, cost)
	if prepared != .Ok {
		return {}, prepared
	}
	plan: Plan(S, L)
	if status := plan_admission(c, node.charge, &plan); status != .Ok {
		discard_plan(c, &plan)
		discard_node(c, node)
		return {}, status
	}
	node.shape = payload^
	payload^ = {}
	commit(c, node, &plan, hash)
	return issue(c, slot, node), .Ok
}

// publish_layout requires a live ticket of the visible parent. The new entry
// adds one edge to its parent and refreshes the parent's epoch.
publish_layout :: proc(c: ^Cache($S, $L), parent_ticket: Ticket, key: Layout_Key, payload: ^L, cost: Cost) -> (Ticket, Status) {
	if c == nil || !c.ready || payload == nil || !valid_layout_key(key) {
		return {}, .Invalid
	}
	parent := resolve(c, parent_ticket)
	if parent == nil || parent.kind != .Shape {
		return {}, .Stale
	}
	if !parent.visible {
		return {}, .Retired_Parent
	}
	hash := digest(c, layout_digest(parent.id, key))
	if find_layout(c, hash, parent, key) != nil {
		return {}, .Duplicate
	}
	if c.layout_cost(payload) != cost {
		return {}, .Bad_Cost
	}
	if status := entry_ready(c); status != .Ok {
		return {}, status
	}
	if _, ok := succ_checked(parent.edges, c.limits.edges); !ok {
		return {}, .Exhausted
	}
	slot, ready := borrow_ready(c, nil)
	if ready != .Ok {
		return {}, ready
	}
	node, prepared := prepare_node(c, .Layout, {}, key, parent, cost)
	if prepared != .Ok {
		return {}, prepared
	}
	// The parent is pinned by the caller's ticket, so it cannot be a victim.
	plan: Plan(S, L)
	if status := plan_admission(c, node.charge, &plan); status != .Ok {
		discard_plan(c, &plan)
		discard_node(c, node)
		return {}, status
	}
	node.layout = payload^
	payload^ = {}
	commit(c, node, &plan, hash)
	parent.edges += 1
	touch(c, parent)
	return issue(c, slot, node), .Ok
}

// Existing charges remain valid when an enabled cache's budget increases.
raise_budget :: proc(c: ^Cache($S, $L), budget: u64) {
	if c != nil && c.ready && c.budget > 0 && budget > c.budget {
		c.budget = budget
	}
}
