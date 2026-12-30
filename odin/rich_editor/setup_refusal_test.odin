#+test
#+build darwin
package rich_editor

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
refused_layer_fixture_reports_setup_failure :: proc(t: ^testing.T) {
	expect_setup_refusal(t, "layer_run_refused_off_the_main_thread_unpins_the_panel", size_of(Fixture), layer_run_refused_off_the_main_thread_unpins_the_panel)
}

// A fixture whose first layout is refused after a successful configure owns nothing.
@(test)
fixture_releases_the_panel_when_the_first_layout_is_refused :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	fs := Fail_State{backing = mem.tracking_allocator(&track)}
	style, ok := test_style(t)
	if !ok {return}
	measured: Fixture
	if !testing.expect_value(t, init(&measured.p, "hello world", nil, style, fail_allocator(&fs)), Error.None) {return}
	testing.expect_value(t, configure(&measured.p, test_viewport(1), style).err, Error.None)
	configured := fs.count
	testing.expect_value(t, destroy(&measured.p), Error.None)

	f: Fixture
	fs.count, fs.fail_at = 0, configured + 1
	seen: Layout_Refusal
	refused: testing.T
	made: bool
	{
		// lifetime: `seen` outlives the only call that logs through it.
		context.logger = {layout_refusal_logger, &seen, .Debug, nil}
		made = fixture_init(&refused, &f, "hello world", allocator = fail_allocator(&fs))
	}
	testing.expect(t, !made)
	testing.expectf(t, seen.errors == 1 && seen.layout == 1, "%d errors, %d from the layout", seen.errors, seen.layout)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)

	fs.fail_at = 0
	retry: Fixture
	if !testing.expect(t, fixture_init(t, &retry, "hello world", allocator = fail_allocator(&fs))) {return}
	fixture_destroy(t, &retry)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(private = "file")
Layout_Refusal :: struct {errors, layout: int}

@(private = "file")
layout_refusal_logger :: proc(data: rawptr, level: log.Level, text: string, _: log.Options, _ := #caller_location) {
	if level < .Error {return}
	r := (^Layout_Refusal)(data)
	r.errors += 1
	if strings.contains(text, "layout(&f.p)") {r.layout += 1}
}
