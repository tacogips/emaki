#+test
package font_catalog

// Allocation and ownership checks of the pure package. Each allocation ordinal
// of every allocating entry point fails once. The test runner's bad-memory
// check reports any leak or double free.

import "base:runtime"
import "core:testing"
import t "../typography"

Fail_State :: struct {
	backing: runtime.Allocator,
	count:   int,
	fail_at: int,
	live:    int,
	peak:    int,
}

fail_proc :: proc(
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
	state := (^Fail_State)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		state.count += 1
		if state.fail_at != 0 && state.count == state.fail_at {
			return nil, .Out_Of_Memory
		}
		// live counts allocations so the balance does not depend on sized frees.
		if old_memory == nil {
			state.live += 1
		}
		state.peak = max(state.peak, state.live)
	case .Free:
		if old_memory != nil {
			state.live -= 1
		}
	}
	return state.backing.procedure(state.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

NAMES := [?]string{"Menlo", "MENLO", "Georgia", "  Inter ", "İstanbul", "", "Helvetica Neue"}

@(test)
from_names_fails_cleanly_at_every_ordinal :: proc(tt: ^testing.T) {
	state := Fail_State {
		backing = context.allocator,
	}
	alloc := runtime.Allocator{fail_proc, &state}
	succeeded := false
	for ordinal in 1 ..= 128 {
		state.count, state.fail_at, state.live = 0, ordinal, 0
		catalog, status := from_names(NAMES[:], alloc)
		state.fail_at = 0
		if status == .Ok {
			testing.expect_value(tt, count(&catalog), 5)
			destroy(&catalog)
			testing.expect_value(tt, state.live, 0)
			succeeded = true
			break
		}
		testing.expect_value(tt, status, Status.Allocation_Failed)
		testing.expect_value(tt, state.live, 0)
	}
	testing.expect(tt, succeeded)
	testing.expect(tt, state.peak > 0)
}

@(test)
resolution_fails_cleanly_at_every_ordinal :: proc(tt: ^testing.T) {
	catalog, _ := from_names(NAMES[:])
	defer destroy(&catalog)
	state := Fail_State {
		backing = context.allocator,
	}
	alloc := runtime.Allocator{fail_proc, &state}
	for raw in ([]string{"\"Missing\", menlo", "sans-serif", "Menlo, Georgia, Inter"}) {
		succeeded := false
		for ordinal in 1 ..= 64 {
			state.count, state.fail_at, state.live = 0, ordinal, 0
			choice, status := resolve_list(&catalog, raw, alloc)
			state.fail_at = 0
			if status == .Ok {
				choice_destroy(&choice)
				testing.expect_value(tt, state.live, 0)
				succeeded = true
				break
			}
			testing.expect_value(tt, status, Status.Allocation_Failed)
			testing.expect_value(tt, state.live, 0)
		}
		testing.expect(tt, succeeded)
	}
	spec := t.mono(t.text_style(13, 600))
	for ordinal in 1 ..= 64 {
		state.count, state.fail_at, state.live = 0, ordinal, 0
		style, status := resolve_style(&catalog, spec, allocator = alloc)
		state.fail_at = 0
		if status == .Ok {
			testing.expect_value(tt, style.family, "Menlo")
			style_destroy(&style)
			testing.expect_value(tt, state.live, 0)
			break
		}
		testing.expect_value(tt, state.live, 0)
	}
}

@(test)
zero_values_and_nil_are_safe :: proc(tt: ^testing.T) {
	destroy(nil)
	choice_destroy(nil)
	style_destroy(nil)
	zero: Catalog
	destroy(&zero)
	testing.expect_value(tt, count(&zero), 0)
	testing.expect_value(tt, count(nil), 0)
	choice, status := resolve_list(&zero, "system-ui")
	testing.expect_value(tt, status, Status.Ok)
	testing.expect(tt, choice.system)
	choice_destroy(&choice)
	choice_destroy(&choice)
	// A zero allocator cannot allocate and reports it.
	_, bad := from_names([]string{"Menlo"}, runtime.Allocator{})
	testing.expect_value(tt, bad, Status.Allocation_Failed)
}

@(test)
chain_search_is_order_stable_for_exhaustive_short_installs :: proc(tt: ^testing.T) {
	// Every subset of the sans chain installed in reverse order picks the least
	// available rank. Expected names are written out, not read from the table.
	chain := [4]string{"Helvetica Neue", "Inter", "Arial", "Segoe UI"}
	for mask in 0 ..< 16 {
		installed: [4]string
		n := 0
		want := ""
		for i := 3; i >= 0; i -= 1 {
			if mask & (1 << uint(i)) != 0 {
				installed[n] = chain[i]
				n += 1
				want = chain[i]
			}
		}
		catalog, _ := from_names(installed[:n])
		choice, status := resolve_list(&catalog, "sans-serif")
		testing.expect_value(tt, status, Status.Ok)
		testing.expect_value(tt, choice.family, want)
		testing.expect_value(tt, choice.system, want == "")
		choice_destroy(&choice)
		destroy(&catalog)
	}
}
