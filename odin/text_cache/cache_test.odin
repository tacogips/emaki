#+test
package text_cache

// Store tests. Every operation is checked against an independent live
// allocation ledger (a forwarding allocator that records every request), and
// rejected operations are checked against a full observable snapshot.

import "base:runtime"
import "core:math"
import "core:mem"
import "core:testing"

// ---------------------------------------------------------------------------
// Probe allocator

Probe :: struct {
	backing:    A,
	live:       map[rawptr]int,
	live_bytes: int,
	calls:      int,
	fail_at:    int, // 0 disabled; the nth allocation call fails
}

probe_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	runtime.Allocator_Error,
) {
	probe := (^Probe)(data)
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed:
		probe.calls += 1
		if probe.fail_at != 0 && probe.calls == probe.fail_at {
			return nil, .Out_Of_Memory
		}
		out, err := probe.backing.procedure(probe.backing.data, mode, size, alignment, old_memory, old_size, loc)
		if err == nil && size > 0 {
			probe.live[raw_data(out)] = size
			probe.live_bytes += size
		}
		return out, err
	case .Free:
		if old_memory != nil {
			probe.live_bytes -= probe.live[old_memory]
			delete_key(&probe.live, old_memory)
		}
		return probe.backing.procedure(probe.backing.data, mode, size, alignment, old_memory, old_size, loc)
	case .Resize, .Resize_Non_Zeroed:
		probe.calls += 1
		if probe.fail_at != 0 && probe.calls == probe.fail_at {
			return nil, .Out_Of_Memory
		}
		before := probe.live[old_memory]
		out, err := probe.backing.procedure(probe.backing.data, mode, size, alignment, old_memory, old_size, loc)
		if err == nil {
			delete_key(&probe.live, old_memory)
			probe.live[raw_data(out)] = size
			probe.live_bytes += size - before
		}
		return out, err
	case .Free_All, .Query_Features, .Query_Info:
		return probe.backing.procedure(probe.backing.data, mode, size, alignment, old_memory, old_size, loc)
	}
	return nil, .Mode_Not_Implemented
}

probe_init :: proc(probe: ^Probe) -> A {
	probe.backing = context.allocator
	probe.live = make(map[rawptr]int, 16, context.allocator)
	return A{probe_proc, probe}
}

probe_destroy :: proc(probe: ^Probe) {
	delete(probe.live)
}

// ---------------------------------------------------------------------------
// Payloads: bytes owned by the payload, accounted exactly.

Payload :: struct {
	data: []u8,
}

payload_make :: proc(a: A, n: int) -> Payload {
	if n == 0 {
		return {}
	}
	data, err := make([]u8, n, a)
	if err != nil {
		return {}
	}
	return Payload{data}
}

payload_destroy :: proc(p: ^Payload, a: A) {
	if len(p.data) > 0 {
		delete(p.data, a)
	}
	p^ = {}
}

payload_cost :: proc(p: ^Payload) -> Cost {
	return Cost{u64(len(p.data)), u64(len(p.data)) * 2}
}

Test_Cache :: Cache(Payload, Payload)

Fixture :: struct {
	probe: Probe,
	cache: Test_Cache,
	a:     A,
}

fixture_init :: proc(f: ^Fixture, budget: u64, limits := Limits{}) -> Status {
	f.a = probe_init(&f.probe)
	return init(&f.cache, f.a, budget, payload_destroy, payload_destroy, payload_cost, payload_cost, limits)
}

fixture_destroy :: proc(f: ^Fixture) {
	destroy(&f.cache)
	probe_destroy(&f.probe)
}

Key_Store :: struct {
	runs:  [2]Run_Key,
	frags: [2]Frag_Key,
}

base_key :: proc(text: string, ks: ^Key_Store) -> Shape_Key {
	ks.runs[0] = Run_Key {
		len    = uint(len(text)),
		weight = 400,
		color  = {0, 0, 0, 1},
	}
	return Shape_Key{text = text, family = "Menlo", size = 14, weight = 400, runs = ks.runs[:1], scale_x = 1, scale_y = 1}
}

wrap_key :: proc(width: f32) -> Layout_Key {
	return Layout_Key{wrap = true, width = width}
}

node_charge :: proc(key: Shape_Key, cost: Cost, layout: bool) -> u64 {
	key_bytes, _ := shape_key_bytes(key)
	if layout {
		key_bytes = 0
	}
	return u64(size_of(Node(Payload, Payload))) + key_bytes + cost.odin_bytes + cost.native_bytes
}

// add_shape publishes a shape with `n` payload bytes and returns its ticket.
add_shape :: proc(f: ^Fixture, key: Shape_Key, n: int) -> (Ticket, Status) {
	payload := payload_make(f.a, n)
	cost := payload_cost(&payload)
	ticket, status := publish_shape(&f.cache, key, &payload, cost)
	if status != .Ok {
		payload_destroy(&payload, f.a)
	}
	return ticket, status
}

add_layout :: proc(f: ^Fixture, parent: Ticket, key: Layout_Key, n: int) -> (Ticket, Status) {
	payload := payload_make(f.a, n)
	cost := payload_cost(&payload)
	ticket, status := publish_layout(&f.cache, parent, key, &payload, cost)
	if status != .Ok {
		payload_destroy(&payload, f.a)
	}
	return ticket, status
}

// The ledger invariant: every unique live allocation is charged exactly once.
ledger :: proc(t: ^testing.T, f: ^Fixture, loc := #caller_location) {
	s := stats(&f.cache)
	testing.expect_value(t, u64(f.probe.live_bytes), s.odin_bytes + s.index_bytes, loc)
	testing.expect(t, s.retained <= s.budget || s.budget == 0, "retained within budget", loc = loc)
	testing.expect_value(t, s.retained, s.odin_bytes + s.native_bytes + s.index_bytes, loc)
}

// ---------------------------------------------------------------------------
// Keys

zero_hash :: proc(h: u64) -> u64 {
	return 0
}

@(test)
equal_values_from_different_allocations_hit :: proc(t: ^testing.T) {
	f: Fixture
	testing.expect_value(t, fixture_init(&f, 1 << 20), Status.Ok)
	defer fixture_destroy(&f)
	f.cache.hasher = zero_hash
	ks1, ks2: Key_Store
	first := base_key("hello", &ks1)
	ticket, status := add_shape(&f, first, 16)
	testing.expect_value(t, status, Status.Ok)
	release(&f.cache, ticket)
	text := make([]u8, 5)
	defer delete(text)
	copy(text, "hello")
	second := base_key(string(text), &ks2)
	again, hit := acquire_shape(&f.cache, second)
	testing.expect_value(t, hit, Status.Hit)
	release(&f.cache, again)
	ledger(t, &f)
}

@(test)
collision_matrix_distinguishes_every_field :: proc(t: ^testing.T) {
	f: Fixture
	testing.expect_value(t, fixture_init(&f, 1 << 20), Status.Ok)
	defer fixture_destroy(&f)
	f.cache.hasher = zero_hash // every digest collides
	ks: Key_Store
	base := base_key("hello", &ks)
	ticket, status := add_shape(&f, base, 8)
	testing.expect_value(t, status, Status.Ok)
	parent_layout, layout_status := add_layout(&f, ticket, wrap_key(100), 8)
	testing.expect_value(t, layout_status, Status.Ok)
	release(&f.cache, parent_layout)
	release(&f.cache, ticket)

	mutations := [?]struct {
		name:   string,
		mutate: proc(key: ^Shape_Key, ks: ^Key_Store),
	} {
		{"text", proc(key: ^Shape_Key, ks: ^Key_Store) {key.text = "hellp"}},
		{"slot", proc(key: ^Shape_Key, ks: ^Key_Store) {key.slot = 1}},
		{"family", proc(key: ^Shape_Key, ks: ^Key_Store) {key.family = "Menlp"}},
		{"font_key", proc(key: ^Shape_Key, ks: ^Key_Store) {key.font_key = 9}},
		{"provider", proc(key: ^Shape_Key, ks: ^Key_Store) {key.provider = 9}},
		{"size", proc(key: ^Shape_Key, ks: ^Key_Store) {key.size = 15}},
		{"weight", proc(key: ^Shape_Key, ks: ^Key_Store) {key.weight = 700}},
		{"italic", proc(key: ^Shape_Key, ks: ^Key_Store) {key.italic = true}},
		{"tracking", proc(key: ^Shape_Key, ks: ^Key_Store) {key.tracking = 0.5}},
		{"language", proc(key: ^Shape_Key, ks: ^Key_Store) {key.language = "ja"}},
		{"scale_x", proc(key: ^Shape_Key, ks: ^Key_Store) {key.scale_x = 2}},
		{"scale_y", proc(key: ^Shape_Key, ks: ^Key_Store) {key.scale_y = 2}},
		{"run weight", proc(key: ^Shape_Key, ks: ^Key_Store) {ks.runs[0].weight = 700}},
		{"run italic", proc(key: ^Shape_Key, ks: ^Key_Store) {ks.runs[0].italic = true}},
		{"run color", proc(key: ^Shape_Key, ks: ^Key_Store) {ks.runs[0].color[2] = 0.5}},
		{"underline", proc(key: ^Shape_Key, ks: ^Key_Store) {ks.runs[0].underline = {true, {0, 0, 0, 1}, 1}}},
		{"strike", proc(key: ^Shape_Key, ks: ^Key_Store) {ks.runs[0].strike = {true, {0, 0, 0, 1}, 1}}},
		{"run split", proc(key: ^Shape_Key, ks: ^Key_Store) {
				ks.runs[0].len = 2
				ks.runs[1] = Run_Key{len = 3, weight = 400, color = {0, 0, 0, 1}}
				key.runs = ks.runs[:2]
			}},
		{"fragment size", proc(key: ^Shape_Key, ks: ^Key_Store) {
				ks.frags[0] = Frag_Key{0, 5, 20}
				key.frags = ks.frags[:1]
			}},
	}
	for m in mutations {
		other: Key_Store
		key := base_key("hello", &other)
		m.mutate(&key, &other)
		testing.expect(t, valid_shape_key(key), m.name)
		_, probed := acquire_shape(&f.cache, key)
		testing.expect_value(t, probed, Status.Miss)
		testing.expect(t, !shape_key_equal(base, key), m.name)
	}
	// Same style values, moved endpoint: equal lengths 2+3 versus 3+2.
	a, b: Key_Store
	left := base_key("hello", &a)
	a.runs[0].len = 2
	a.runs[1] = Run_Key{len = 3, weight = 400, color = {0, 0, 0, 1}}
	left.runs = a.runs[:2]
	right := base_key("hello", &b)
	b.runs[0].len = 3
	b.runs[1] = Run_Key{len = 2, weight = 400, color = {0, 0, 0, 1}}
	right.runs = b.runs[:2]
	testing.expect(t, !shape_key_equal(left, right))
	// Fragment endpoints.
	a.frags[0], a.frags[1] = Frag_Key{0, 2, 14}, Frag_Key{2, 5, 20}
	b.frags[0], b.frags[1] = Frag_Key{0, 3, 14}, Frag_Key{3, 5, 20}
	left.frags, right.frags = a.frags[:2], b.frags[:2]
	testing.expect(t, !shape_key_equal(left, right))

	// Layout layer: adjacent finite widths, wrap presence, sized, justify.
	first, shape_status := acquire_shape(&f.cache, base)
	testing.expect_value(t, shape_status, Status.Hit)
	layouts := [?]Layout_Key{wrap_key(100), wrap_key(100.0001), {wrap = false}, {wrap = true, width = 100, sized = true}, {wrap = true, width = 100, justify = true}, {wrap = true, width = 100, cell = true}}
	expected := [?]Status{.Hit, .Miss, .Miss, .Miss, .Miss, .Miss}
	for key, index in layouts {
		got, got_status := acquire_layout(&f.cache, first, key)
		testing.expect_value(t, got_status, expected[index])
		if got_status == .Hit {
			release(&f.cache, got)
		}
	}
	// A no-wrap layout ignores the width.
	testing.expect(t, layout_key_equal(Layout_Key{wrap = false, width = 1}, Layout_Key{wrap = false, width = 2}))
	release(&f.cache, first)
	ledger(t, &f)
}

@(test)
non_finite_and_malformed_keys_leave_everything_unchanged :: proc(t: ^testing.T) {
	f: Fixture
	testing.expect_value(t, fixture_init(&f, 1 << 20), Status.Ok)
	defer fixture_destroy(&f)
	ks: Key_Store
	base := base_key("hello", &ks)
	ticket, _ := add_shape(&f, base, 8)
	release(&f.cache, ticket)
	before := stats(&f.cache)
	calls := f.probe.calls

	nan := f32(math.nan_f32())
	inf := f32(math.inf_f32(1))
	ninf := f32(math.inf_f32(-1))
	for bad in ([?]f32{nan, inf, ninf}) {
		fields := [?]proc(key: ^Shape_Key, ks: ^Key_Store, v: f32){
			proc(key: ^Shape_Key, ks: ^Key_Store, v: f32) {key.size = v},
			proc(key: ^Shape_Key, ks: ^Key_Store, v: f32) {key.weight = v},
			proc(key: ^Shape_Key, ks: ^Key_Store, v: f32) {key.tracking = v},
			proc(key: ^Shape_Key, ks: ^Key_Store, v: f32) {key.scale_x = v},
			proc(key: ^Shape_Key, ks: ^Key_Store, v: f32) {key.scale_y = v},
			proc(key: ^Shape_Key, ks: ^Key_Store, v: f32) {ks.runs[0].weight = v},
			proc(key: ^Shape_Key, ks: ^Key_Store, v: f32) {ks.runs[0].color[3] = v},
			proc(key: ^Shape_Key, ks: ^Key_Store, v: f32) {ks.runs[0].underline = {true, {0, 0, 0, 1}, v}},
			proc(key: ^Shape_Key, ks: ^Key_Store, v: f32) {
				ks.frags[0] = Frag_Key{0, 5, v}
				key.frags = ks.frags[:1]
			},
		}
		for set in fields {
			other: Key_Store
			key := base_key("hello", &other)
			set(&key, &other, bad)
			_, status := acquire_shape(&f.cache, key)
			testing.expect_value(t, status, Status.Invalid)
			// Allocated outside the probe: the allocator-call count below
			// must cover only the cache's own behaviour.
			payload := payload_make(context.allocator, 4)
			_, publish_status := publish_shape(&f.cache, key, &payload, payload_cost(&payload))
			testing.expect_value(t, publish_status, Status.Invalid)
			testing.expect(t, payload.data != nil, "payload stays with caller")
			payload_destroy(&payload, context.allocator)
		}
		_, layout_status := acquire_layout(&f.cache, Ticket{}, Layout_Key{wrap = true, width = bad})
		testing.expect(t, layout_status == .Invalid)
	}
	// Other malformed forms.
	malformed := [?]proc(key: ^Shape_Key, ks: ^Key_Store){
		proc(key: ^Shape_Key, ks: ^Key_Store) {key.text = "\xff\xfe"},
		proc(key: ^Shape_Key, ks: ^Key_Store) {key.family = "\xc0"},
		proc(key: ^Shape_Key, ks: ^Key_Store) {key.size = 0},
		proc(key: ^Shape_Key, ks: ^Key_Store) {key.scale_x = 0},
		proc(key: ^Shape_Key, ks: ^Key_Store) {ks.runs[0].len = 4},
		proc(key: ^Shape_Key, ks: ^Key_Store) {ks.runs[0].len = max(uint)},
		proc(key: ^Shape_Key, ks: ^Key_Store) {
			ks.frags[0] = Frag_Key{0, 3, 14}
			key.frags = ks.frags[:1] // does not cover the text
		},
		proc(key: ^Shape_Key, ks: ^Key_Store) {
			ks.frags[0], ks.frags[1] = Frag_Key{0, 3, 14}, Frag_Key{2, 5, 14}
			key.frags = ks.frags[:2] // overlap
		},
	}
	for mutate in malformed {
		other: Key_Store
		key := base_key("hello", &other)
		mutate(&key, &other)
		_, status := acquire_shape(&f.cache, key)
		testing.expect_value(t, status, Status.Invalid)
	}
	// Mid-scalar fragment endpoint.
	other: Key_Store
	key := base_key("é", &other) // two bytes
	other.frags[0], other.frags[1] = Frag_Key{0, 1, 14}, Frag_Key{1, 2, 14}
	key.frags = other.frags[:2]
	_, status := acquire_shape(&f.cache, key)
	testing.expect_value(t, status, Status.Invalid)

	after := stats(&f.cache)
	testing.expect_value(t, after, before)
	testing.expect_value(t, f.probe.calls, calls)
	ledger(t, &f)
}

// ---------------------------------------------------------------------------
// Lifecycle

@(test)
lifecycle_admit_pin_evict_clear_reinsert :: proc(t: ^testing.T) {
	f: Fixture
	testing.expect_value(t, fixture_init(&f, 1 << 20), Status.Ok)
	defer fixture_destroy(&f)
	ks: Key_Store
	key := base_key("shape", &ks)
	s, s_status := add_shape(&f, key, 32)
	testing.expect_value(t, s_status, Status.Ok)
	la, la_status := add_layout(&f, s, wrap_key(100), 16)
	lb, lb_status := add_layout(&f, s, wrap_key(50), 16)
	testing.expect_value(t, la_status, Status.Ok)
	testing.expect_value(t, lb_status, Status.Ok)
	ledger(t, &f)

	// A second reader of A, then the shape's direct ticket goes away.
	la2, again := acquire_layout(&f.cache, s, wrap_key(100))
	testing.expect_value(t, again, Status.Hit)
	testing.expect_value(t, stats(&f.cache).pins, u64(4))
	testing.expect_value(t, release(&f.cache, lb), Status.Ok)
	testing.expect_value(t, release(&f.cache, lb), Status.Stale) // consumed once
	testing.expect_value(t, release(&f.cache, s), Status.Ok)

	// Busy destroy keeps every ticket valid.
	testing.expect_value(t, destroy(&f.cache), Status.Busy)
	testing.expect(t, layout_data(&f.cache, la) != nil)

	// Invalidate the shape: both layouts retire, A stays readable.
	testing.expect_value(t, invalidate_shape(&f.cache, key), Status.Ok)
	snapshot := stats(&f.cache)
	testing.expect_value(t, snapshot.visible, u64(0))
	testing.expect_value(t, snapshot.index_bytes, u64(0))
	testing.expect(t, snapshot.retired >= 2)
	testing.expect(t, layout_data(&f.cache, la) != nil)
	ledger(t, &f)

	// A new exact key coexists with its retired predecessor.
	fresh, fresh_status := add_shape(&f, key, 32)
	testing.expect_value(t, fresh_status, Status.Ok)
	testing.expect(t, shape_data(&f.cache, fresh) != nil)
	testing.expect_value(t, release(&f.cache, fresh), Status.Ok)
	ledger(t, &f)

	// A retired parent rejects new layouts through its old ticket... which is
	// gone, so use the retired entry via a layout ticket's parent path.
	_, stale := acquire_layout(&f.cache, s, wrap_key(100))
	testing.expect_value(t, stale, Status.Stale)

	// Release in the other order and verify that everything is reclaimed.
	testing.expect_value(t, release(&f.cache, la), Status.Ok)
	testing.expect_value(t, release(&f.cache, la2), Status.Ok)
	snapshot = stats(&f.cache)
	testing.expect_value(t, snapshot.retired, u64(0))
	testing.expect_value(t, snapshot.pins, u64(0))
	ledger(t, &f)
	testing.expect_value(t, clear_all(&f.cache), Status.Ok)
	testing.expect_value(t, f.probe.live_bytes, 0)
}

@(test)
retired_parent_is_kept_alive_by_a_retired_child_pin :: proc(t: ^testing.T) {
	f: Fixture
	testing.expect_value(t, fixture_init(&f, 1 << 20), Status.Ok)
	defer fixture_destroy(&f)
	ks: Key_Store
	key := base_key("shape", &ks)
	s, _ := add_shape(&f, key, 32)
	l, _ := add_layout(&f, s, wrap_key(100), 16)
	testing.expect_value(t, release(&f.cache, s), Status.Ok)
	testing.expect_value(t, clear_all(&f.cache), Status.Ok)
	snapshot := stats(&f.cache)
	// Both are retired; the parent has no direct pin but one edge.
	testing.expect_value(t, snapshot.retired, u64(2))
	ledger(t, &f)
	testing.expect_value(t, release(&f.cache, l), Status.Ok)
	testing.expect_value(t, stats(&f.cache).retired, u64(0))
	testing.expect_value(t, f.probe.live_bytes, 0)
}

@(test)
tickets_do_not_survive_destroy_and_reinit :: proc(t: ^testing.T) {
	f: Fixture
	testing.expect_value(t, fixture_init(&f, 1 << 20), Status.Ok)
	ks: Key_Store
	key := base_key("shape", &ks)
	first, _ := add_shape(&f, key, 8)
	testing.expect_value(t, release(&f.cache, first), Status.Ok)
	testing.expect_value(t, destroy(&f.cache), Status.Ok)
	testing.expect_value(t, init(&f.cache, f.a, 1 << 20, payload_destroy, payload_destroy, payload_cost, payload_cost), Status.Ok)
	second, _ := add_shape(&f, key, 8)
	// The slot and serial are reissued under a new owner; the old ticket is stale.
	testing.expect_value(t, second.slot, first.slot)
	testing.expect(t, second.owner != first.owner)
	testing.expect_value(t, release(&f.cache, first), Status.Stale)
	testing.expect_value(t, stats(&f.cache).pins, u64(1))
	testing.expect_value(t, release(&f.cache, second), Status.Ok)
	testing.expect_value(t, destroy(&f.cache), Status.Ok)
	testing.expect_value(t, f.probe.live_bytes, 0)
	probe_destroy(&f.probe)
}

@(test)
duplicate_publication_and_wrong_ticket_use_are_rejected_unchanged :: proc(t: ^testing.T) {
	f: Fixture
	testing.expect_value(t, fixture_init(&f, 1 << 20), Status.Ok)
	defer fixture_destroy(&f)
	ks: Key_Store
	key := base_key("shape", &ks)
	s, _ := add_shape(&f, key, 8)
	l, _ := add_layout(&f, s, wrap_key(100), 8)
	before := stats(&f.cache)
	_, dup_shape := add_shape(&f, key, 8)
	_, dup_layout := add_layout(&f, s, wrap_key(100), 8)
	testing.expect_value(t, dup_shape, Status.Duplicate)
	testing.expect_value(t, dup_layout, Status.Duplicate)
	// A layout ticket is not a parent.
	_, wrong := add_layout(&f, l, wrap_key(10), 8)
	testing.expect_value(t, wrong, Status.Stale)
	// A cost that disagrees with the payload.
	payload := payload_make(f.a, 8)
	_, bad := publish_layout(&f.cache, s, wrap_key(10), &payload, Cost{1, 1})
	testing.expect_value(t, bad, Status.Bad_Cost)
	payload_destroy(&payload, f.a)
	after := stats(&f.cache)
	testing.expect_value(t, after, before)
	ledger(t, &f)
	release(&f.cache, l)
	release(&f.cache, s)
}

// ---------------------------------------------------------------------------
// Budget and admission

@(test)
exact_fit_and_one_byte_short_include_the_index :: proc(t: ^testing.T) {
	ks: Key_Store
	key := base_key("shape", &ks)
	payload := Payload{make([]u8, 8)}
	defer delete(payload.data)
	cost := payload_cost(&payload)
	charge := node_charge(key, cost, false)
	for extra in ([?]i64{0, -1, 1}) {
		f: Fixture
		budget := u64(i64(charge) + i64(MIN_BUCKETS * PTR_BYTES) + extra)
		testing.expect_value(t, fixture_init(&f, budget), Status.Ok)
		ticket, status := add_shape(&f, key, 8)
		if extra < 0 {
			testing.expect_value(t, status, Status.No_Room)
			testing.expect_value(t, stats(&f.cache).retained, u64(0))
		} else {
			testing.expect_value(t, status, Status.Ok)
			testing.expect_value(t, stats(&f.cache).retained, charge + MIN_BUCKETS * PTR_BYTES)
			release(&f.cache, ticket)
		}
		ledger(t, &f)
		fixture_destroy(&f)
	}
	// Zero budget bypasses storage and allocates nothing.
	f: Fixture
	testing.expect_value(t, fixture_init(&f, 0), Status.Ok)
	defer fixture_destroy(&f)
	_, status := add_shape(&f, key, 8)
	testing.expect_value(t, status, Status.Zero_Budget)
	testing.expect_value(t, f.probe.live_bytes, 0)
}

@(test)
pressure_prefers_stale_layouts_then_free_shapes_and_skips_pins :: proc(t: ^testing.T) {
	ks1, ks2: Key_Store
	k1 := base_key("one", &ks1)
	k2 := base_key("two", &ks2)
	f: Fixture
	// Room for two shapes, one layout and half of a second layout.
	shape_charge := node_charge(k1, Cost{8, 16}, false)
	layout_charge := node_charge(k1, Cost{8, 16}, true)
	testing.expect_value(t, fixture_init(&f, 2 * shape_charge + layout_charge + layout_charge / 2 + 64), Status.Ok)
	defer fixture_destroy(&f)
	s1, _ := add_shape(&f, k1, 8)
	l1, _ := add_layout(&f, s1, wrap_key(10), 8)
	release(&f.cache, l1)
	release(&f.cache, s1)
	for _ in 0 ..< 4 {
		begin_frame(&f.cache) // everything becomes stale
	}
	pinned, _ := add_shape(&f, k2, 8)
	// A third entry forces pressure: the stale layout goes first, then its
	// free stale parent, but never the pinned shape.
	l2, status := add_layout(&f, pinned, wrap_key(10), 8)
	testing.expect_value(t, status, Status.Ok)
	l3, status3 := add_layout(&f, pinned, wrap_key(20), 8)
	testing.expect_value(t, status3, Status.Ok)
	testing.expect(t, stats(&f.cache).evictions >= 1)
	testing.expect(t, shape_data(&f.cache, pinned) != nil)
	_, gone := acquire_shape(&f.cache, k1)
	testing.expect_value(t, gone, Status.Miss)
	ledger(t, &f)
	release(&f.cache, l2)
	release(&f.cache, l3)
	release(&f.cache, pinned)
	// A pinned shape with a pinned layout is not a victim: with every entry
	// pinned an admission is rejected without any eviction.
	held_shape, _ := acquire_shape(&f.cache, k2)
	held_a, _ := acquire_layout(&f.cache, held_shape, wrap_key(10))
	held_b, _ := acquire_layout(&f.cache, held_shape, wrap_key(20))
	before := stats(&f.cache)
	_, rejected := add_shape(&f, k1, 8)
	testing.expect_value(t, rejected, Status.No_Room)
	testing.expect_value(t, stats(&f.cache), before)
	release(&f.cache, held_a)
	release(&f.cache, held_b)
	release(&f.cache, held_shape)
	ledger(t, &f)
}

@(test)
recent_unpinned_entries_are_evicted_when_nothing_else_fits :: proc(t: ^testing.T) {
	ks1, ks2: Key_Store
	k1 := base_key("one", &ks1)
	k2 := base_key("two", &ks2)
	entry := node_charge(k1, Cost{8, 16}, false)
	f: Fixture
	testing.expect_value(t, fixture_init(&f, entry + 64), Status.Ok)
	defer fixture_destroy(&f)
	s1, _ := add_shape(&f, k1, 8)
	release(&f.cache, s1)
	s2, status := add_shape(&f, k2, 8) // same epoch, so k1 is recent
	testing.expect_value(t, status, Status.Ok)
	testing.expect_value(t, stats(&f.cache).evictions, u64(1))
	release(&f.cache, s2)
	ledger(t, &f)
}

@(test)
index_growth_with_leases_and_injected_failure :: proc(t: ^testing.T) {
	f: Fixture
	testing.expect_value(t, fixture_init(&f, 1 << 20), Status.Ok)
	defer fixture_destroy(&f)
	texts := [10]string{"a0", "a1", "a2", "a3", "a4", "a5", "a6", "a7", "a8", "a9"}
	stores: [10]Key_Store
	tickets: [10]Ticket
	for text, i in texts[:8] {
		key := base_key(text, &stores[i])
		ticket, status := add_shape(&f, key, 4)
		testing.expect_value(t, status, Status.Ok)
		tickets[i] = ticket // leases stay held across the growth
	}
	testing.expect_value(t, stats(&f.cache).index_bytes, u64(8 * PTR_BYTES))
	// The ninth entry doubles the table. Fail every allocation ordinal of the
	// publication in turn (node, key bytes, key runs, buckets): nothing may
	// change. The first ordinal beyond the last allocation succeeds.
	key := base_key(texts[8], &stores[8])
	before := stats(&f.cache)
	published := false
	for ordinal in 1 ..= 16 {
		payload := payload_make(f.a, 4)
		f.probe.calls = 0
		f.probe.fail_at = ordinal
		ticket, status := publish_shape(&f.cache, key, &payload, payload_cost(&payload))
		f.probe.fail_at = 0
		if status == .Ok {
			tickets[8] = ticket
			published = true
			testing.expect(t, ordinal >= 4, "growth needs at least four allocations")
			break
		}
		testing.expect_value(t, status, Status.Out_Of_Memory)
		after := stats(&f.cache)
		testing.expect_value(t, after.visible, before.visible)
		testing.expect_value(t, after.retained, before.retained)
		testing.expect_value(t, after.index_bytes, before.index_bytes)
		testing.expect_value(t, after.pins, before.pins)
		payload_destroy(&payload, f.a)
		ledger(t, &f)
	}
	testing.expect(t, published)
	testing.expect_value(t, stats(&f.cache).index_bytes, u64(16 * PTR_BYTES))
	for i in 0 ..< 9 {
		testing.expect(t, shape_data(&f.cache, tickets[i]) != nil)
		release(&f.cache, tickets[i])
	}
	ledger(t, &f)
}

@(test)
growth_that_does_not_fit_is_rejected_unchanged :: proc(t: ^testing.T) {
	ks: Key_Store
	key := base_key("x", &ks)
	entry := node_charge(key, Cost{4, 8}, false)
	// Budget for eight entries and the 8-bucket table, but not for a ninth
	// entry plus the doubled table.
	f: Fixture
	testing.expect_value(t, fixture_init(&f, 9 * entry + 8 * PTR_BYTES), Status.Ok)
	defer fixture_destroy(&f)
	texts := [10]string{"a0", "a1", "a2", "a3", "a4", "a5", "a6", "a7", "a8", "a9"}
	stores: [10]Key_Store
	held: [9]Ticket
	n_held := 0
	for i in 0 ..< 9 {
		k := base_key(texts[i], &stores[i])
		ticket, status := add_shape(&f, k, 4)
		if status != .Ok {
			testing.expect_value(t, status, Status.No_Room)
			break
		}
		held[n_held] = ticket
		n_held += 1
	}
	testing.expect_value(t, n_held, 8)
	// All pinned: the next admission must fail and change nothing.
	k := base_key(texts[9], &stores[9])
	before := stats(&f.cache)
	_, status := add_shape(&f, k, 4)
	testing.expect_value(t, status, Status.No_Room)
	testing.expect_value(t, stats(&f.cache), before)
	for i in 0 ..< n_held {
		release(&f.cache, held[i])
	}
	ledger(t, &f)
}

@(test)
every_allocation_failure_of_a_layout_publication_recovers :: proc(t: ^testing.T) {
	f: Fixture
	testing.expect_value(t, fixture_init(&f, 1 << 20), Status.Ok)
	defer fixture_destroy(&f)
	ks: Key_Store
	key := base_key("shape", &ks)
	s, _ := add_shape(&f, key, 8)
	before := stats(&f.cache)
	published := false
	for ordinal in 1 ..= 8 {
		payload := payload_make(f.a, 8)
		f.probe.calls = 0
		f.probe.fail_at = ordinal
		ticket, status := publish_layout(&f.cache, s, wrap_key(100), &payload, payload_cost(&payload))
		f.probe.fail_at = 0
		if status == .Ok {
			release(&f.cache, ticket)
			published = true
			break
		}
		testing.expect_value(t, status, Status.Out_Of_Memory)
		testing.expect_value(t, stats(&f.cache).retained, before.retained)
		testing.expect_value(t, stats(&f.cache).layouts, u64(0))
		payload_destroy(&payload, f.a)
		ledger(t, &f)
	}
	testing.expect(t, published)
	// The identical request now hits.
	l, status := acquire_layout(&f.cache, s, wrap_key(100))
	testing.expect_value(t, status, Status.Hit)
	release(&f.cache, l)
	release(&f.cache, s)
	ledger(t, &f)
}

// ---------------------------------------------------------------------------
// Exhaustion

@(test)
checked_exhaustion_of_every_identity_and_ticket_space :: proc(t: ^testing.T) {
	ks: Key_Store
	key := base_key("shape", &ks)
	{ // epoch
		f: Fixture
		testing.expect_value(t, fixture_init(&f, 1 << 20, Limits{epoch = 2}), Status.Ok)
		defer fixture_destroy(&f)
		testing.expect_value(t, begin_frame(&f.cache), Status.Ok)
		testing.expect_value(t, begin_frame(&f.cache), Status.Ok)
		testing.expect_value(t, begin_frame(&f.cache), Status.Exhausted)
		testing.expect_value(t, stats(&f.cache).epoch, u64(2))
		testing.expect_value(t, clear_all(&f.cache), Status.Ok)
		testing.expect_value(t, begin_frame(&f.cache), Status.Exhausted) // clear never resets
	}
	{ // ticket serial: the second issuance is refused unchanged
		f: Fixture
		testing.expect_value(t, fixture_init(&f, 1 << 20, Limits{serial = 1}), Status.Ok)
		defer fixture_destroy(&f)
		first, status := add_shape(&f, key, 4)
		testing.expect_value(t, status, Status.Ok)
		before := stats(&f.cache)
		_, again := acquire_shape(&f.cache, key)
		testing.expect_value(t, again, Status.Exhausted)
		testing.expect_value(t, stats(&f.cache), before)
		release(&f.cache, first)
	}
	{ // pins per entry
		f: Fixture
		testing.expect_value(t, fixture_init(&f, 1 << 20, Limits{pins = 2}), Status.Ok)
		defer fixture_destroy(&f)
		first, _ := add_shape(&f, key, 4)
		second, hit := acquire_shape(&f.cache, key)
		testing.expect_value(t, hit, Status.Hit)
		_, third := acquire_shape(&f.cache, key)
		testing.expect_value(t, third, Status.Exhausted)
		release(&f.cache, first)
		release(&f.cache, second)
	}
	{ // entry id (also insertion sequence)
		f: Fixture
		testing.expect_value(t, fixture_init(&f, 1 << 20, Limits{entry_id = 1}), Status.Ok)
		defer fixture_destroy(&f)
		first, _ := add_shape(&f, key, 4)
		before := stats(&f.cache)
		layout, status := add_layout(&f, first, wrap_key(10), 4)
		testing.expect_value(t, status, Status.Exhausted)
		testing.expect_value(t, stats(&f.cache), before)
		_ = layout
		release(&f.cache, first)
	}
	{ // parent edge count
		f: Fixture
		testing.expect_value(t, fixture_init(&f, 1 << 20, Limits{edges = 1}), Status.Ok)
		defer fixture_destroy(&f)
		first, _ := add_shape(&f, key, 4)
		layout, status := add_layout(&f, first, wrap_key(10), 4)
		testing.expect_value(t, status, Status.Ok)
		_, second := add_layout(&f, first, wrap_key(20), 4)
		testing.expect_value(t, second, Status.Exhausted)
		release(&f.cache, layout)
		release(&f.cache, first)
	}
	{ // full ticket table
		f: Fixture
		testing.expect_value(t, fixture_init(&f, 1 << 20, Limits{tickets = 2}), Status.Ok)
		defer fixture_destroy(&f)
		first, _ := add_shape(&f, key, 4)
		second, hit := acquire_shape(&f.cache, key)
		testing.expect_value(t, hit, Status.Hit)
		before := stats(&f.cache)
		_, full := acquire_shape(&f.cache, key)
		testing.expect_value(t, full, Status.Exhausted)
		_, publish := add_layout(&f, first, wrap_key(10), 4)
		testing.expect_value(t, publish, Status.Exhausted)
		testing.expect_value(t, stats(&f.cache), before)
		release(&f.cache, first)
		release(&f.cache, second)
	}
	{ // owner counter: a local counter, never the shared one other tests use
		local := max(u64)
		_, issued := next_owner(&local)
		testing.expect(t, !issued)
		testing.expect_value(t, local, max(u64))
		local = max(u64) - 1
		id, ok := next_owner(&local)
		testing.expect(t, ok && id == max(u64))
		_, again := next_owner(&local)
		testing.expect(t, !again)
	}
}

// ---------------------------------------------------------------------------
// Decision helpers against exact natural arithmetic

@(test)
admission_and_clock_helpers_match_exact_arithmetic :: proc(t: ^testing.T) {
	edge := [?]u64{0, 1, 2, 8, 63, 64, 65, 1 << 32, max(u64) - 64, max(u64) - 1, max(u64)}
	for budget in edge {
		for retained in edge {
			for freed in edge {
				for charge in edge {
					for delta in edge {
						got := admission_fits(retained, freed, budget, charge, delta)
						want := false
						if freed <= retained && retained <= budget {
							total := u128(retained) - u128(freed) + u128(charge) + u128(delta)
							want = total <= u128(budget)
						}
						if got != want {
							testing.expectf(t, false, "R=%v F=%v B=%v C=%v d=%v got=%v want=%v", retained, freed, budget, charge, delta, got, want)
							return
						}
					}
				}
			}
		}
	}
	for epoch in edge {
		for last in edge {
			want := last <= epoch && u128(epoch) - u128(last) <= 2
			testing.expect_value(t, is_recent(epoch, last), want)
		}
	}
	for value in edge {
		next, ok := succ_checked(value, max(u64))
		testing.expect_value(t, ok, value != max(u64))
		testing.expect_value(t, next, value + 1 if ok else value)
	}
	testing.expect_value(t, native_estimate(1, 1, 1, 1, 10, 3, 4) or_else 0, u64(512 + 128 + 64 + 256 + 20 + 144 + 64))
	_, overflow := native_estimate(max(u64), 0, 0, 0, 0, 0, 0)
	testing.expect(t, !overflow)
	size, ok := pow2_at_least(9)
	testing.expect(t, ok && size == 16)
	_, huge := pow2_at_least(max(u64))
	testing.expect(t, !huge)
}

// ---------------------------------------------------------------------------
// Re-initialisation, checked key bytes and the remaining admission cases

@(test)
reinitialising_a_live_cache_is_rejected_unchanged :: proc(t: ^testing.T) {
	f: Fixture
	testing.expect_value(t, fixture_init(&f, 1 << 20), Status.Ok)
	defer fixture_destroy(&f)
	ks: Key_Store
	key := base_key("shape", &ks)
	ticket, status := add_shape(&f, key, 8)
	testing.expect_value(t, status, Status.Ok)
	owner := f.cache.owner
	before := stats(&f.cache)
	live := f.probe.live_bytes
	again := init(&f.cache, f.a, 1 << 20, payload_destroy, payload_destroy, payload_cost, payload_cost)
	testing.expect_value(t, again, Status.Busy)
	testing.expect_value(t, f.cache.owner, owner)
	testing.expect_value(t, stats(&f.cache), before)
	testing.expect_value(t, f.probe.live_bytes, live)
	// The outstanding ticket and its payload survived the rejected call.
	testing.expect(t, shape_data(&f.cache, ticket) != nil)
	testing.expect_value(t, release(&f.cache, ticket), Status.Ok)
	ledger(t, &f)
}

@(test)
key_byte_sums_are_checked :: proc(t: ^testing.T) {
	product, ok := mul_checked(1 << 32, 1 << 32)
	testing.expect(t, !ok)
	testing.expect_value(t, product, u64(0))
	product, ok = mul_checked(0, max(u64))
	testing.expect(t, ok && product == 0)
	product, ok = mul_checked(1 << 31, 1 << 32)
	testing.expect(t, ok && product == 1 << 63)
	// A key whose tables would overflow u64 bytes is refused. The slices are
	// never dereferenced by the size computation.
	ks: Key_Store
	key := base_key("x", &ks)
	key.runs = mem.slice_ptr(cast(^Run_Key)uintptr(64), max(int) / 2)
	_, sized := shape_key_bytes(key)
	testing.expect(t, !sized, "run table byte count overflows")
	key = base_key("x", &ks)
	key.frags = mem.slice_ptr(cast(^Frag_Key)uintptr(64), max(int))
	_, sized = shape_key_bytes(key)
	testing.expect(t, !sized, "fragment table byte count overflows")
	key = base_key("x", &ks)
	bytes, fine := shape_key_bytes(key)
	testing.expect(t, fine)
	testing.expect_value(t, bytes, u64(1 + len("Menlo") + size_of(Run_Key)))
}

@(test)
eviction_that_keeps_the_table_small_admits_without_growing :: proc(t: ^testing.T) {
	ks: Key_Store
	key := base_key("a0", &ks) // every key below has a 2-byte text
	entry := node_charge(key, Cost{4, 8}, false)
	// Exactly full: eight unpinned entries and the 8-bucket table. Growing for a
	// ninth would add eight more buckets, but evicting one victim leaves eight
	// survivors, so the table stays and the net change is zero.
	f: Fixture
	testing.expect_value(t, fixture_init(&f, 8 * entry + 8 * PTR_BYTES), Status.Ok)
	defer fixture_destroy(&f)
	texts := [9]string{"a0", "a1", "a2", "a3", "a4", "a5", "a6", "a7", "a8"}
	stores: [9]Key_Store
	for i in 0 ..< 8 {
		ticket, status := add_shape(&f, base_key(texts[i], &stores[i]), 4)
		testing.expect_value(t, status, Status.Ok)
		release(&f.cache, ticket)
	}
	before := stats(&f.cache)
	testing.expect_value(t, before.index_bytes, 8 * PTR_BYTES)
	testing.expect_value(t, before.retained, before.budget)
	ticket, status := add_shape(&f, base_key(texts[8], &stores[8]), 4)
	testing.expect_value(t, status, Status.Ok)
	after := stats(&f.cache)
	testing.expect_value(t, after.evictions, before.evictions + 1)
	testing.expect_value(t, after.visible, u64(8))
	testing.expect_value(t, after.index_bytes, 8 * PTR_BYTES) // no growth
	testing.expect(t, after.retained <= after.budget)
	release(&f.cache, ticket)
	ledger(t, &f)
}

// Node by id for synthetic recency fixtures.
node_with_id :: proc(c: ^Test_Cache, id: u64) -> ^Node(Payload, Payload) {
	for node := c.head; node != nil; node = node.all_next {
		if node.id == id {
			return node
		}
	}
	return nil
}

@(test)
planner_picks_a_newly_free_stale_parent_before_remaining_recent_layouts :: proc(t: ^testing.T) {
	ks1, ks2, ks3: Key_Store
	k1 := base_key("p1", &ks1)
	k2 := base_key("p2", &ks2)
	k3 := base_key("p3", &ks3)
	shape_charge := node_charge(k1, Cost{4, 8}, false)
	layout_charge := node_charge(k1, Cost{4, 8}, true)
	testing.expect(t, layout_charge < shape_charge)
	retained := 2 * shape_charge + 2 * layout_charge + 8 * PTR_BYTES
	f: Fixture
	testing.expect_value(t, fixture_init(&f, retained), Status.Ok)
	defer fixture_destroy(&f)
	for _ in 0 ..< 4 {
		begin_frame(&f.cache)
	}
	// ids: P1=1, L1=2, P2=3, L2=4, all published at the current epoch.
	p1, _ := add_shape(&f, k1, 4)
	l1, _ := add_layout(&f, p1, wrap_key(10), 4)
	p2, _ := add_shape(&f, k2, 4)
	l2, _ := add_layout(&f, p2, wrap_key(10), 4)
	for ticket in ([?]Ticket{l2, p2, l1, p1}) {
		testing.expect_value(t, release(&f.cache, ticket), Status.Ok)
	}
	// The public API refreshes a parent with its child, so the order the
	// planner must handle (stale parent, recent child) is built directly.
	stale := node_with_id(&f.cache, 1)
	age_unlink(&f.cache, stale)
	stale.last_epoch = 0
	age_link(&f.cache, stale)
	testing.expect(t, !is_recent(f.cache.epoch, 0))
	testing.expect(t, is_recent(f.cache.epoch, node_with_id(&f.cache, 2).last_epoch))
	testing.expect_value(t, stats(&f.cache).retained, retained)
	// A third shape needs a whole shape's room. The only non-recent entry (P1)
	// is blocked by L1; L1 is the cheapest recent victim (a layout, lowest id),
	// which frees P1, and P1 must then precede the remaining recent layout L2.
	p3, status := add_shape(&f, k3, 4)
	testing.expect_value(t, status, Status.Ok)
	testing.expect_value(t, stats(&f.cache).evictions, u64(2))
	_, gone := acquire_shape(&f.cache, k1)
	testing.expect_value(t, gone, Status.Miss)
	kept, hit := acquire_shape(&f.cache, k2)
	testing.expect_value(t, hit, Status.Hit)
	child, child_hit := acquire_layout(&f.cache, kept, wrap_key(10))
	testing.expect_value(t, child_hit, Status.Hit)
	release(&f.cache, child)
	release(&f.cache, kept)
	release(&f.cache, p3)
	ledger(t, &f)
}

@(test)
victims_follow_the_scan_order :: proc(t: ^testing.T) {
	f: Fixture
	status := fixture_init(&f, 2800)
	defer fixture_destroy(&f)
	if !testing.expect_value(t, status, Status.Ok) {return}
	stores: [6]Key_Store
	keys: [6]Shape_Key
	for text, i in ([6]string{"alpha", "beta", "gamma", "delta", "epsilon", "zeta"}) {
		keys[i] = base_key(text, &stores[i])
	}

	// Seed one old and one recent eligible node so the order is observable.
	old, old_status := add_shape(&f, keys[0], 8)
	testing.expect_value(t, old_status, Status.Ok)
	testing.expect_value(t, release(&f.cache, old), Status.Ok)
	for _ in 0 ..< 3 {begin_frame(&f.cache)}
	recent, recent_status := add_shape(&f, keys[1], 8)
	testing.expect_value(t, recent_status, Status.Ok)
	testing.expect_value(t, release(&f.cache, recent), Status.Ok)

	held: [6]Ticket
	random: u64 = 5731
	for step in 0 ..< 1200 {
		check_victim_order(t, &f.cache, step)
		random = (48271 * random) % 2147483647
		i := int(random / 16 % u64(len(keys)))
		switch random % 16 {
		case 0:
			clear_all(&f.cache)
		case 1, 2:
			invalidate_shape(&f.cache, keys[i])
		case 3, 4, 5, 6:
			begin_frame(&f.cache)
		case 7, 8:
			if held[i] != (Ticket{}) {
				testing.expect_value(t, release(&f.cache, held[i]), Status.Ok)
				held[i] = {}
			}
		case 9, 10:
			if held[i] == (Ticket{}) {
				ticket, result := acquire_shape(&f.cache, keys[i])
				if result == .Hit {held[i] = ticket}
			}
		case 11, 12:
			if held[i] == (Ticket{}) {
				ticket, result := add_shape(&f, keys[i], 8)
				if result == .Ok {held[i] = ticket}
			}
		case 13, 14, 15:
			parent, result := acquire_shape(&f.cache, keys[i])
			if result == .Hit {
				width := f32(10 + random % 3)
				child, published := add_layout(&f, parent, wrap_key(width), 8)
				if published == .Ok {release(&f.cache, child)}
				release(&f.cache, parent)
			}
		}
	}
	for ticket in held {
		if ticket != (Ticket{}) {testing.expect_value(t, release(&f.cache, ticket), Status.Ok)}
	}
	check_victim_order(t, &f.cache, 1200)
	ledger(t, &f)
}

check_victim_order :: proc(t: ^testing.T, c: ^Test_Cache, step: int) {
	counts: [Kind]u64
	best: ^Node(Payload, Payload) // lifetime: cache owns all nodes for this check.
	best_rank: [4]u64
	for node := c.head; node != nil; node = node.all_next {
		if !node.visible {
			testing.expect(t, node.age_prev == nil && node.age_next == nil)
			continue
		}
		counts[node.kind] += 1
		if node.pins != 0 || node.planned || node.kind == .Shape && node.edges != node.planned_children {continue}
		rank := [4]u64{u64(c.epoch - node.last_epoch <= 2), u64(node.kind == .Shape), node.last_epoch, node.id}
		for component, index in rank {
			if best != nil && component == best_rank[index] {continue}
			if best == nil || component < best_rank[index] {best, best_rank = node, rank}
			break
		}
	}
	testing.expectf(t, pick_victim(c) == best, "eviction order at step %d", step)

	for kind in ([2]Kind{.Shape, .Layout}) {
		previous: ^Node(Payload, Payload) // lifetime: cache owns the list nodes.
		seen: u64
		for node := c.age_first[kind]; node != nil; node = node.age_next {
			seen += 1
			if !testing.expect(t, seen <= counts[kind]) {return}
			testing.expect(t, node.visible && node.kind == kind && node.age_prev == previous)
			testing.expect(t, node_with_id(c, node.id) == node)
			if previous != nil {
				testing.expect(t, previous.last_epoch < node.last_epoch ||
					previous.last_epoch == node.last_epoch && previous.id < node.id)
			}
			previous = node
		}
		testing.expect(t, seen == counts[kind] && previous == c.age_last[kind])
	}
}

@(test)
exact_fit_after_an_unpinned_clear_includes_the_index :: proc(t: ^testing.T) {
	ks, seed_ks: Key_Store
	key := base_key("shape", &ks)
	seed := base_key("seed", &seed_ks)
	payload := Payload{make([]u8, 8)}
	defer delete(payload.data)
	charge := node_charge(key, payload_cost(&payload), false)
	for extra in ([?]i64{0, -1, 1}) {
		f: Fixture
		budget := u64(i64(charge) + i64(MIN_BUCKETS * PTR_BYTES) + extra)
		testing.expect_value(t, fixture_init(&f, budget), Status.Ok)
		first, populated := add_shape(&f, seed, 0)
		testing.expect_value(t, populated, Status.Ok)
		release(&f.cache, first)
		testing.expect_value(t, clear_all(&f.cache), Status.Ok)
		cleared := stats(&f.cache)
		testing.expect_value(t, cleared.retained, u64(0))
		testing.expect_value(t, cleared.index_bytes, u64(0))
		testing.expect_value(t, cleared.retired, u64(0))
		ticket, status := add_shape(&f, key, 8)
		if extra < 0 {
			testing.expect_value(t, status, Status.No_Room)
			testing.expect_value(t, stats(&f.cache).retained, u64(0))
		} else {
			testing.expect_value(t, status, Status.Ok)
			testing.expect_value(t, stats(&f.cache).retained, charge + MIN_BUCKETS * PTR_BYTES)
			release(&f.cache, ticket)
		}
		ledger(t, &f)
		fixture_destroy(&f)
	}
}
