#+test
package pdf_cache

// Shared helpers for the unit tests (compiled only by `odin test`).

import "base:intrinsics"
import "core:mem"
import "core:testing"
import page "../page"

begin_track :: proc(tr: ^mem.Tracking_Allocator) -> mem.Allocator {
	mem.tracking_allocator_init(tr, context.allocator)
	return mem.tracking_allocator(tr)
}

// Declare `defer end_track` FIRST so owners destroyed by later defers are released before the
// leak check runs.
end_track :: proc(t: ^testing.T, tr: ^mem.Tracking_Allocator) {
	testing.expectf(t, len(tr.allocation_map) == 0, "%d leaked allocations", len(tr.allocation_map))
	testing.expectf(t, len(tr.bad_free_array) == 0, "%d bad frees", len(tr.bad_free_array))
	mem.tracking_allocator_destroy(tr)
}

// Thread-safe failure injector: fails the fail_at-th (1-based) allocating call after arm(), or
// every allocating call while deny is set. Frees always pass through.
Fail_Alloc :: struct {
	backing: mem.Allocator,
	calls:   int,
	fail_at: int, // 0 = never
	deny:    bool,
	failed:  bool,
}

fail_alloc_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	mem.Allocator_Error,
) {
	f := (^Fail_Alloc)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		n := intrinsics.atomic_add(&f.calls, 1) + 1
		if intrinsics.atomic_load(&f.deny) || n == f.fail_at {
			intrinsics.atomic_store(&f.failed, true)
			return nil, .Out_Of_Memory
		}
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

fail_alloc_make :: proc(f: ^Fail_Alloc, backing: mem.Allocator) -> mem.Allocator {
	f^ = Fail_Alloc {
		backing = backing,
	}
	return mem.Allocator{procedure = fail_alloc_proc, data = f}
}

arm :: proc(f: ^Fail_Alloc, n: int) {
	intrinsics.atomic_store(&f.calls, 0)
	f.fail_at = n
	intrinsics.atomic_store(&f.failed, false)
}

did_fail :: proc(f: ^Fail_Alloc) -> bool {
	return intrinsics.atomic_load(&f.failed)
}

// ---------------------------------------------------------------------------
// Keys and drains

key_of :: proc(pg: u32, source_id: u64 = 1, lod := Lod.Thumbnail, width: u32 = 120) -> Cache_Key {
	return Cache_Key{source_id = source_id, page = pg, lod = lod, width_px = width}
}

keys_range :: proc(from, to: u32, allocator := context.temp_allocator) -> []Cache_Key {
	out := make([]Cache_Key, int(to - from), allocator)
	for i in 0 ..< int(to - from) {
		out[i] = key_of(from + u32(i))
	}
	return out
}

// Pop every drop and every retired generation. Appends drops to `out` when given.
drain :: proc(c: ^Cache_Core, out: ^[dynamic]Drop) -> (retired: int) {
	for {
		d, ok := pop_drop(c)
		if !ok {
			break
		}
		if out != nil {
			append(out, d)
		}
	}
	for {
		_, ok := pop_retired(c)
		if !ok {
			break
		}
		retired += 1
	}
	return
}

// Start every eligible job and complete each one with `bytes`, painting it. Returns how many
// were inserted.
run_all :: proc(t: ^testing.T, c: ^Cache_Core, bytes: u64, paint: bool) -> (inserted: int) {
	jobs, res := jobs_to_start(c)
	testing.expect_value(t, res, page.Resource_Error.None)
	defer jobs_destroy(c, &jobs)
	for j in jobs {
		adm, cres := complete(c, j.key, j.generation, bytes)
		testing.expect_value(t, cres, page.Resource_Error.None)
		if adm == .Inserted {
			inserted += 1
			if paint {
				mark_painted(c, j.key)
			}
		}
	}
	return
}

// Structural invariants that must hold after every public transition.
check_invariants :: proc(t: ^testing.T, c: ^Cache_Core) -> bool {
	ok := true
	sum: u64 = 0
	for e in c.entries {
		sum += e.bytes
		if find_job(c, e.key) >= 0 || find_deferred(c, e.key) >= 0 {
			ok = false
			testing.expectf(t, false, "resident key %v also job/deferred", e.key)
		}
		if e.age == 0 || e.generation == 0 {
			ok = false
			testing.expect(t, false, "resident with zero age or generation")
		}
	}
	if sum != c.live {
		ok = false
		testing.expectf(t, false, "live bytes %v != sum %v", c.live, sum)
	}
	if len(c.entries) > c.config.max_entries || c.live > c.config.max_bytes {
		ok = false
		testing.expectf(t, false, "limits violated: %d entries, %v bytes", len(c.entries), c.live)
	}
	for j in c.jobs {
		if !union_has(c, j.key) {
			ok = false
			testing.expectf(t, false, "job %v outside the union", j.key)
		}
		if find_deferred(c, j.key) >= 0 {
			ok = false
			testing.expectf(t, false, "job %v also deferred", j.key)
		}
		if j.generation > c.clock {
			ok = false
			testing.expect(t, false, "job generation beyond the clock")
		}
	}
	for k in c.deferred {
		if !union_has(c, k) {
			ok = false
			testing.expectf(t, false, "deferred %v outside the union", k)
		}
	}
	return ok
}
