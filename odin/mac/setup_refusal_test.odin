#+build darwin
#+test
package main

import "base:runtime"
import "core:log"
import "core:mem"
import "core:strings"
import "core:testing"

// Calls another test's setup with one allocation refused: the `skip`+1-th allocation that
// `procedure` makes (of `size` bytes, or of any size for 0). The refused run must report
// one setup failure and release what it took; an unrefused run must then pass.
expect_setup_refusal :: proc(t: ^testing.T, procedure: string, size: int, run: proc(^testing.T), skip := 0) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	probe := Refusal_Probe{backing = mem.tracking_allocator(&track), procedure = procedure, size = size, skip = skip}
	refused: testing.T
	{
		// lifetime: `probe` and `track` outlive every use: the run returns here.
		context.allocator = {refusing_allocator, &probe}
		context.logger = {counting_logger, &probe, .Debug, nil}
		run(&refused)
	}
	testing.expectf(t, probe.refused == 1 && probe.errors == 1 && probe.setup == 1 && refused.error_count == 1,
		"%s size %d skip %d: refused %d, reported %d, setup %d", procedure, size, skip, probe.refused, probe.errors, probe.setup)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
	retry: testing.T
	run(&retry)
	testing.expect_value(t, retry.error_count, 0)
}

@(private = "file")
Refusal_Probe :: struct {
	backing:                             runtime.Allocator,
	procedure:                           string,
	size, skip, seen, refused, errors:   int,
	setup:                               int, // errors that are the fixture's own setup expectation
}

@(private = "file")
refusing_allocator :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
	p := (^Refusal_Probe)(data)
	if (mode == .Alloc || mode == .Alloc_Non_Zeroed) && loc.procedure == p.procedure && (p.size == 0 || p.size == size) {
		p.seen += 1
		if p.seen == p.skip + 1 {
			p.refused += 1
			return nil, .Out_Of_Memory
		}
	}
	return p.backing.procedure(p.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

@(private = "file")
counting_logger :: proc(data: rawptr, level: log.Level, text: string, _: log.Options, _ := #caller_location) {
	if level < .Error {return}
	p := (^Refusal_Probe)(data)
	p.errors += 1
	if strings.has_prefix(text, "setup:") {p.setup += 1}
}

@(test)
unchecked_mac_fixtures_report_a_refused_setup :: proc(t: ^testing.T) {
	expect_setup_refusal(t, "service_timer_parks_in_its_tick_and_restarts", size_of(Host), service_timer_parks_in_its_tick_and_restarts)
	expect_setup_refusal(t, "load_refused_off_the_main_thread_frees_the_host", 0, load_refused_off_the_main_thread_frees_the_host)
	expect_setup_refusal(t, "test_title_reserves_space_for_the_hop_segment", size_of(Host), test_title_reserves_space_for_the_hop_segment)
	when EMAKI_SMOKE {
		expect_setup_refusal(t, "test_native_vim_key_ownership", size_of(Host), test_native_vim_key_ownership)
	}
}
