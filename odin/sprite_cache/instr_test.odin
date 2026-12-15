#+test
#+build darwin
package emaki_sprite_cache

// Work bounds measured on the visit counters compiled into the real loops under
// -define:SPRITE_CACHE_INSTRUMENT=true. Without the define the counters are absent and these
// tests assert that fact, so a normal build proves the instrumentation costs nothing.

import "core:fmt"
import "core:testing"

// Always compiled, so the fmt import stays used when the instrumented branches are not.
line_name :: proc(prefix: string, i: int) -> string {
	return fmt.tprintf("%s%d", prefix, i)
}

delta :: proc(a, b: Counts) -> Counts {
	return Counts {
		candidates = b.candidates - a.candidates,
		lookups = b.lookups - a.lookups,
		resident_scans = b.resident_scans - a.resident_scans,
		slot_scans = b.slot_scans - a.slot_scans,
		plan_visits = b.plan_visits - a.plan_visits,
		commit_visits = b.commit_visits - a.commit_visits,
		release_scans = b.release_scans - a.release_scans,
		frame_links = b.frame_links - a.frame_links,
	}
}

@(test)
instrumentation_is_absent_unless_requested :: proc(t: ^testing.T) {
	r: Rig
	testing.expect_value(t, rig_open(&r, 4, 400, SLOTS), Status.Ok)
	e, _ := acquire_slot(&r.c, K("a"), 0)
	h, _ := acquire_slot(&r.c, K("a"), 0)
	testing.expect(t, e == h)
	when INSTRUMENT {
		testing.expect_value(t, counts(&r.c).lookups, u64(2))
	} else {
		testing.expect_value(t, counts(&r.c), Counts{})
		testing.expect_value(t, size_of(Instr), 0)
	}
	testing.expect(t, release_slot(&r.c, e, 0) && release_slot(&r.c, h, 0))
	rig_close(t, &r)
}

@(test)
instrumented_slot_work_is_constant_at_256_and_4096 :: proc(t: ^testing.T) {
	when INSTRUMENT {
		for n in ([2]int{256, 4096}) {
			r: Rig
			testing.expect_value(t, rig_open(&r, n, 1 << 30, SLOTS), Status.Ok)
			for i in 0 ..< n {
				e, _ := acquire_slot(&r.c, K(line_name("line ", i)), 0)
				testing.expect(t, release_slot(&r.c, e, 0))
			}
			free_all(context.temp_allocator)
			before := counts(&r.c)
			HITS :: 1000
			for i in 0 ..< HITS {
				e, st := acquire_slot(&r.c, K(line_name("line ", (i * 7) % n)), i & 1)
				testing.expect_value(t, st, Status.Ok)
				testing.expect(t, release_slot(&r.c, e, i & 1))
			}
			free_all(context.temp_allocator)
			d := delta(before, counts(&r.c))
			testing.expect_value(t, d.lookups, u64(HITS))
			testing.expectf(t, d.candidates >= HITS && d.candidates < 8 * HITS, "n=%d candidates %d", n, d.candidates)
			testing.expect_value(t, d.resident_scans, u64(0))
			testing.expect_value(t, d.slot_scans, u64(0))
			testing.expect_value(t, d.plan_visits, u64(0))
			testing.expect_value(t, d.commit_visits, u64(0))
			testing.expect_value(t, d.release_scans, u64(0))
			testing.expect_value(t, d.frame_links, u64(0))
			// One miss over a full unpinned cache visits exactly one victim, at any capacity.
			before = counts(&r.c)
			e, st := acquire_slot(&r.c, K("fresh"), 0)
			testing.expect_value(t, st, Status.Ok)
			d = delta(before, counts(&r.c))
			testing.expect_value(t, d.plan_visits, u64(1))
			testing.expect_value(t, d.commit_visits, u64(1))
			testing.expect_value(t, d.resident_scans, u64(0))
			testing.expect(t, release_slot(&r.c, e, 0))
			rig_close(t, &r)
		}
	} else {
		testing.expect_value(t, size_of(Instr), 0)
	}
}

@(test)
instrumented_frame_boundaries_do_not_scale_with_touched_entries :: proc(t: ^testing.T) {
	when INSTRUMENT {
		for touched in ([2]int{4, 200} ) {
			r: Rig
			testing.expect_value(t, rig_open(&r, 256, 1 << 30, FRAME), Status.Ok)
			before := counts(&r.c)
			id, _ := begin_frame(&r.c)
			for i in 0 ..< touched {
				_, st := acquire_frame(&r.c, id, K(line_name("f", i)))
				testing.expect_value(t, st, Status.Ok)
			}
			free_all(context.temp_allocator)
			testing.expect_value(t, delta(before, counts(&r.c)).frame_links, u64(1))
			testing.expect_value(t, seal_frame(&r.c, id), Status.Ok)
			testing.expect_value(t, submit_frame(&r.c, id), Status.Ok)
			mid := counts(&r.c)
			testing.expect_value(t, complete_frame(&r.c, id), Status.Ok)
			d := delta(mid, counts(&r.c))
			testing.expect_value(t, d.frame_links, u64(1))
			testing.expect_value(t, d.resident_scans, u64(0))
			rig_close(t, &r)
		}
	} else {
		testing.expect_value(t, size_of(Instr), 0)
	}
}
