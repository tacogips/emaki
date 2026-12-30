#+test
#+build darwin
package emaki_drawing_window

import "base:runtime"
import "core:log"
import "core:strings"
import "core:testing"

@(private = "file")
Probe :: struct {
	backing:                 runtime.Allocator,
	refuse:                  string, // the procedure whose replacement storage is refused
	refused, errors, setup: int,
}

@(private = "file")
refusing_replacement :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
	p := (^Probe)(data)
	if mode == .Alloc_Non_Zeroed && loc.procedure == p.refuse && p.refused == 0 {
		p.refused += 1
		return nil, .Out_Of_Memory
	}
	return p.backing.procedure(p.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

@(private = "file")
probe_logger :: proc(data: rawptr, level: log.Level, text: string, _: log.Options, _ := #caller_location) {
	if level < .Error {return}
	p := (^Probe)(data)
	p.errors += 1
	if strings.has_prefix(text, "setup:") {p.setup += 1}
}

@(test)
missing_token_is_a_setup_failure :: proc(t: ^testing.T) {
	p: Probe
	inner: testing.T
	made: bool
	{
		// lifetime: `p` outlives the only call that logs through it.
		context.logger = {probe_logger, &p, .Debug, nil}
		_, made = substitute(&inner, "abc", "zzz", "y")
	}
	testing.expect(t, !made)
	testing.expectf(t, p.errors == 1 && p.setup == 1, "%d errors, %d setup", p.errors, p.setup)
	got, ok := substitute(t, "Edit", "Edit", "Edix")
	testing.expect(t, ok && got == "Edix")
}

// A refused replacement stops the test before anything is written from it: the only
// report is the setup failure.
@(test)
refused_substitution_stops_each_file_test :: proc(t: ^testing.T) {
	Case :: struct {name: string, run: proc(^testing.T)}
	for c in ([?]Case{
		{"test_file_smoke_reopen_helper", test_file_smoke_reopen_helper},
		{"test_file_save_conflict_keeps_edits_and_disk", test_file_save_conflict_keeps_edits_and_disk},
		{"test_file_failed_read_creates_and_writes_nothing", test_file_failed_read_creates_and_writes_nothing},
	}) {
		p := Probe{backing = context.temp_allocator, refuse = "substitute"}
		inner: testing.T
		{
			// lifetime: `p` outlives every use: the run returns here.
			context.temp_allocator = {refusing_replacement, &p}
			context.logger = {probe_logger, &p, .Debug, nil}
			c.run(&inner)
		}
		testing.expectf(t, p.refused == 1 && p.errors == 1 && p.setup == 1, "%s: refused %d, %d errors, %d setup", c.name, p.refused, p.errors, p.setup)
		retry: testing.T
		c.run(&retry)
		testing.expectf(t, retry.error_count == 0, "%s: retry", c.name)
	}
}
