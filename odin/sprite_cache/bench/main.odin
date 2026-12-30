#+build darwin
package main

// Isolated comparison of the three lookup/admission algorithms with identical fake costs, keys
// and limits. Nothing here is production code and neither application is linked in:
//   strip    the strip_window snapshot: a growing pointer list, a linear candidate scan per lookup
//            and a scan for the least recent unpinned entry per victim;
//   library  the library_window snapshot: fixed cells, one cell per hash in a map and a scan of
//            every cell per victim, frame stamps for protection;
//   shared   odin/sprite_cache (slot mode).
// For each capacity (256 and 4096) a warm workload (every lookup hits, permuted order) and a churn
// workload (a cyclic working set of twice the capacity: every lookup misses and evicts) report
// median and p95 time per pass, allocation count and bytes, key probes or victim visits, and the
// number of fake uploads (makes). Initialization is excluded; native raster time is not involved.
//
//   odin run odin/sprite_cache/bench -o:speed -- [passes]

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:slice"
import "core:strconv"
import "core:time"
import sc ".."
import gtext "../../../vendor/gekko/text"

// ---- counting allocator -----------------------------------------------------------------------------

Counting :: struct {
	backing: runtime.Allocator,
	allocs:  int,
	bytes:   int,
}

counting_proc :: proc(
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
	c := (^Counting)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		c.allocs += 1
		c.bytes += size
	}
	return c.backing.procedure(c.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

// ---- workload ---------------------------------------------------------------------------------------

Key :: struct {
	text:  string,
	size:  f64,
	rgba:  [4]f32,
	scale: [2]f64,
}

CHARGE :: 100

make_keys :: proc(n: int) -> []Key {
	keys := make([]Key, n)
	for i in 0 ..< n {
		keys[i] = Key{fmt.aprintf("行 %d: label %d / 日本語 line", i, i * 7919), 13, {1, 1, 1, 1}, {2, 2}}
	}
	return keys
}

Result :: struct {
	name:    string,
	times:   [dynamic]i64, // ns per pass
	allocs:  int,
	bytes:   int,
	probes:  u64, // key probes: entries or bucket candidates compared by lookups
	victims: u64, // entries visited while choosing victims
	uploads: int,
}

// ---- strip snapshot algorithm -----------------------------------------------------------------------

A_Entry :: struct {
	text:  string,
	size:  f64,
	rgba:  [4]f32,
	scale: [2]f64,
	pin:   int,
	last:  u64,
}

A :: struct {
	es:      [dynamic]^A_Entry,
	cap:     int,
	tick:    u64,
	probes:  u64,
	victims: u64,
	uploads: int,
}

a_get :: proc(a: ^A, k: Key) {
	a.tick += 1
	for e in a.es {
		a.probes += 1
		if e.size == k.size && e.rgba == k.rgba && e.scale == k.scale && e.text == k.text {
			e.last = a.tick
			return
		}
	}
	a.uploads += 1
	for len(a.es) >= a.cap {
		best := -1
		for e, i in a.es {
			a.victims += 1
			if e.pin == 0 && (best < 0 || e.last < a.es[best].last) {
				best = i
			}
		}
		victim := a.es[best]
		ordered_remove(&a.es, best)
		delete(victim.text)
		free(victim)
	}
	e := new(A_Entry)
	e^ = A_Entry{text = clone(k.text), size = k.size, rgba = k.rgba, scale = k.scale, last = a.tick}
	append(&a.es, e)
}

clone :: proc(s: string) -> string {
	b := make([]u8, len(s))
	copy(b, s)
	return string(b)
}

// ---- library snapshot algorithm ---------------------------------------------------------------------

B_Cell :: struct {
	key:   Key,
	live:  bool,
	last:  u64,
	stamp: u64,
}

B :: struct {
	cells:   []B_Cell,
	index:   map[u64]int,
	free:    [dynamic]int,
	tick:    u64,
	frame:   u64,
	probes:  u64,
	victims: u64,
	uploads: int,
}

// The library snapshot's same_key: one hash entry per key, then an exact comparison.
same_key :: proc(a, b: Key) -> bool {
	return a.text == b.text && a.size == b.size && a.rgba == b.rgba && a.scale == b.scale
}

b_get :: proc(b: ^B, k: Key) {
	b.tick += 1
	h := sc.key_hash(sc.Key{text = k.text, size = k.size, rgba = k.rgba, scale = k.scale})
	b.probes += 1
	if i, ok := b.index[h]; ok {
		if same_key(b.cells[i].key, k) {
			b.cells[i].last = b.tick
			b.cells[i].stamp = b.frame
			return
		}
		// Hash collision: the snapshot evicts the other key (never seen with these keys).
		delete_key(&b.index, h)
		delete(b.cells[i].key.text)
		b.cells[i] = {}
		append(&b.free, i)
	}
	b.uploads += 1
	if len(b.free) == 0 {
		best := -1
		for c, i in b.cells {
			b.victims += 1
			if c.live && c.stamp != b.frame && (best < 0 || c.last < b.cells[best].last) {
				best = i
			}
		}
		old := &b.cells[best]
		delete_key(&b.index, sc.key_hash(sc.Key{text = old.key.text, size = old.key.size, rgba = old.key.rgba, scale = old.key.scale}))
		delete(old.key.text)
		old^ = {}
		append(&b.free, best)
	}
	i := pop(&b.free)
	b.cells[i] = B_Cell{key = Key{clone(k.text), k.size, k.rgba, k.scale}, live = true, last = b.tick, stamp = b.frame}
	b.index[h] = i
}

// ---- shared cache -------------------------------------------------------------------------------------

Fake :: struct {
	makes: int,
}

fake_make :: proc(user: rawptr, text: string, size: f64, rgba: [4]f32, scale: [2]f64) -> (m: sc.Made, ok: bool) {
	(^Fake)(user).makes += 1
	return sc.Made{sprite = gtext.Sprite{ready = true}, bytes = CHARGE}, true
}

fake_destroy :: proc(user: rawptr, sprite: ^gtext.Sprite) {
}

// ---- measurement --------------------------------------------------------------------------------------

median_p95 :: proc(times: []i64) -> (i64, i64) {
	sorted := slice.clone(times)
	defer delete(sorted)
	slice.sort(sorted)
	return sorted[len(sorted) / 2], sorted[min(len(sorted) - 1, len(sorted) * 95 / 100)]
}

report :: proc(r: Result, n: int, workload: string) {
	med, p95 := median_p95(r.times[:])
	fmt.printfln(
		"bench: impl=%-7s n=%-4d workload=%-5s median_ns=%d p95_ns=%d allocs=%d bytes=%d probes=%d victims=%d uploads=%d",
		r.name,
		n,
		workload,
		med,
		p95,
		r.allocs,
		r.bytes,
		r.probes,
		r.victims,
		r.uploads,
	)
}

// One pass issues `count` lookups in an order that visits `span` distinct keys.
order :: proc(pass, i, span: int) -> int {
	return (i * 7 + pass * 13) % span
}

run :: proc(n, passes: int, warm: bool) {
	span := n if warm else 2 * n
	count := span
	keys := make_keys(span)
	defer {
		for k in keys {
			delete(k.text)
		}
		delete(keys)
	}
	workload := "warm" if warm else "churn"

	// strip
	{
		cnt := Counting {
			backing = context.allocator,
		}
		context.allocator = runtime.Allocator{counting_proc, &cnt}
		a := A {
			cap = n,
		}
		if warm {
			for i in 0 ..< n {
				a_get(&a, keys[i])
			}
		}
		r := Result {
			name  = "strip",
			times = make([dynamic]i64, 0, passes),
		}
		cnt.allocs, cnt.bytes, a.probes, a.victims, a.uploads = 0, 0, 0, 0, 0
		for p in 0 ..< passes {
			t0 := time.tick_now()
			for i in 0 ..< count {
				a_get(&a, keys[order(p, i, span)] if warm else keys[(p * count + i) % span])
			}
			append(&r.times, time.duration_nanoseconds(time.tick_since(t0)))
		}
		r.allocs, r.bytes, r.probes, r.victims, r.uploads = cnt.allocs, cnt.bytes, a.probes, a.victims, a.uploads
		context.allocator = cnt.backing
		report(r, n, workload)
		delete(r.times)
		for e in a.es {
			delete(e.text)
			free(e)
		}
		delete(a.es)
	}

	// library
	{
		cnt := Counting {
			backing = context.allocator,
		}
		context.allocator = runtime.Allocator{counting_proc, &cnt}
		b := B {
			cells = make([]B_Cell, n),
			index = make(map[u64]int, n),
			frame = 1,
		}
		for i := n - 1; i >= 0; i -= 1 {
			append(&b.free, i)
		}
		if warm {
			for i in 0 ..< n {
				b_get(&b, keys[i])
			}
		}
		r := Result {
			name  = "library",
			times = make([dynamic]i64, 0, passes),
		}
		cnt.allocs, cnt.bytes, b.probes, b.victims, b.uploads = 0, 0, 0, 0, 0
		for p in 0 ..< passes {
			b.frame += 1
			t0 := time.tick_now()
			for i in 0 ..< count {
				if !warm {
					b.frame += 1 // a frame per draw: a cyclic working set larger than the cache must not be protected whole
				}
				b_get(&b, keys[order(p, i, span)] if warm else keys[(p * count + i) % span])
			}
			append(&r.times, time.duration_nanoseconds(time.tick_since(t0)))
		}
		r.allocs, r.bytes, r.probes, r.victims, r.uploads = cnt.allocs, cnt.bytes, b.probes, b.victims, b.uploads
		context.allocator = cnt.backing
		report(r, n, workload)
		delete(r.times)
		for c in b.cells {
			if c.live {
				delete(c.key.text)
			}
		}
		delete(b.cells)
		delete(b.index)
		delete(b.free)
	}

	// shared
	{
		cnt := Counting {
			backing = context.allocator,
		}
		f: Fake
		c: sc.Cache
		st := sc.init(&c, sc.Backend{user = &f, make = fake_make, destroy = fake_destroy}, sc.Limits{n, 1 << 40}, sc.Policy{mode = .Slots, slots = 2}, runtime.Allocator{counting_proc, &cnt})
		if st != .Ok {
			fmt.eprintln("bench: init failed")
			os.exit(1)
		}
		touch :: proc(target: ^sc.Cache, k: Key) {
			e, status := sc.acquire_slot(target, sc.Key{text = k.text, size = k.size, rgba = k.rgba, scale = k.scale}, 0)
			if status != .Ok {
				fmt.eprintln("bench: acquire failed", status)
				os.exit(1)
			}
			_ = sc.release_slot(target, e, 0)
		}
		if warm {
			for i in 0 ..< n {
				touch(&c, keys[i])
			}
		}
		cnt.allocs, cnt.bytes = 0, 0
		before := sc.counts(&c)
		makes := f.makes
		r := Result {
			name = "shared",
		}
		for p in 0 ..< passes {
			t0 := time.tick_now()
			for i in 0 ..< count {
				touch(&c, keys[order(p, i, span)] if warm else keys[(p * count + i) % span])
			}
			append(&r.times, time.duration_nanoseconds(time.tick_since(t0)))
		}
		after := sc.counts(&c)
		r.allocs, r.bytes, r.uploads = cnt.allocs, cnt.bytes, f.makes - makes
		// Zero unless instrumented: bucket candidates are probes, planning visits are victims.
		r.probes = after.candidates - before.candidates
		r.victims = after.plan_visits - before.plan_visits
		report(r, n, workload)
		delete(r.times)
		_ = sc.destroy(&c)
	}
}

main :: proc() {
	passes := 9
	if len(os.args) > 1 {
		if v, ok := strconv.parse_int(os.args[1]); ok && v > 0 {
			passes = v
		}
	}
	fmt.printfln("bench: passes=%d instrumented=%v (shared probes and victims need -define:SPRITE_CACHE_INSTRUMENT=true; time the uninstrumented build)", passes, sc.INSTRUMENT)
	for n in ([2]int{256, 4096}) {
		run(n, passes, true)
		run(n, passes, false)
	}
}
