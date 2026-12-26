#+build darwin
#+test
package emaki_diagram_window

// Refused Host allocation during headless construction: a normal failure that opens and
// frees nothing, then a successful retry with a balanced release.

import "base:runtime"
import "core:mem"
import "core:testing"

// Refuses the first allocation of exactly sizeof(Host) and records what happens after it.
Deny_Host :: struct {
	inner:   runtime.Allocator,
	denied:  int,
	after:   int, // allocator calls after the refusal
}

deny_host_proc :: proc(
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
	d := (^Deny_Host)(data)
	if d.denied > 0 {
		d.after += 1
	} else if size == size_of(Host) && (mode == .Alloc || mode == .Alloc_Non_Zeroed) {
		d.denied += 1
		return nil, .Out_Of_Memory
	}
	return d.inner.procedure(d.inner.data, mode, size, alignment, old_memory, old_size, loc)
}

@(test)
refused_host_allocation_opens_nothing :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	deny := Deny_Host{inner = mem.tracking_allocator(&track)}
	context.allocator = runtime.Allocator{deny_host_proc, &deny}

	h, ok := host_make_open(SMOKE_FIXTURE, false)
	testing.expect(t, !ok && h == nil)
	testing.expect_value(t, deny.denied, 1)
	testing.expect_value(t, deny.after, 0)
	testing.expect_value(t, len(track.allocation_map), 0)

	// The next construction succeeds and releases everything.
	again, opened := host_make_open(SMOKE_FIXTURE, false)
	testing.expect(t, opened)
	if opened {
		host_free(again)
	}
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}
