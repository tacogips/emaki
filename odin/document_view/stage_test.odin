#+test
package document_view

import "base:runtime"
import "core:strings"
import "core:testing"

// odin/heightmap stops the process on a refused allocation by design, so the sweep lets its
// requests through and refuses every other one past the budget.
@(private = "file")
stage_fault_proc :: proc(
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
	f := (^Fault)(data)
	if strings.has_suffix(loc.file_path, "heightmap.odin") {
		return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
	}
	return fault_proc(data, mode, size, alignment, old_memory, old_size, loc)
}

// A failed stage returns no generation: not one its cleanup already destroyed.
@(test)
failed_stage_returns_nothing_and_leaves_the_live_generation :: proc(t: ^testing.T) {
	f := Fault {
		backing = context.allocator,
		budget  = max(int),
	}
	v: View
	testing.expect_value(t, init(&v, runtime.Allocator{procedure = stage_fault_proc, data = &f}), Error.None)
	defer destroy(&v)
	_, serr := set_source(&v, ab_feed[:])
	testing.expect_value(t, serr, Error.None)
	s := v.s
	live, revision := s.gen, generation(&v)

	bad, berr := stage_gen(s, Stage{src = Text_Source{text = "a\xff"}, prev = live})
	testing.expect_value(t, berr, Error.Invalid_Utf8)
	testing.expect(t, bad == nil, "invalid input returns no generation")

	st := Stage{src = Source(ab_feed[:]), query = "a", prev = live, carry = true}
	refused := 0
	for budget := 0; budget < 512; budget += 1 {
		f.calls, f.budget, f.failed = 0, budget, false
		g, err := stage_gen(s, st)
		f.budget = max(int)
		if !f.failed {
			testing.expect_value(t, err, Error.None)
			testing.expect(t, g != nil, "the retry stages a generation")
			gen_destroy(g, s.allocator)
			break
		}
		if err == .None {
			// An optional allocation was refused and the stage still completed.
			gen_destroy(g, s.allocator)
			continue
		}
		refused += 1
		testing.expectf(t, err == .Out_Of_Memory, "budget %d: %v", budget, err)
		testing.expectf(t, g == nil, "budget %d returned a destroyed generation", budget)
		testing.expect(t, s.gen == live && generation(&v) == revision, "live generation unchanged")
	}
	testing.expect(t, refused > 2, "refusals after the first acquisition were exercised")
}
