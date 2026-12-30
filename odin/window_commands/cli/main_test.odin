#+build darwin
#+test
package main

// Startup of the command driver when the Host allocation is refused: exit status 1 with
// nothing opened or freed, then a successful start with a balanced release. serve is not
// entered, so the test reads no standard input.

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:testing"
import win "../../diagram_window"

Deny_Host :: struct {
	inner:  runtime.Allocator,
	denied: int,
	after:  int, // allocator calls after the refusal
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
	} else if size == size_of(win.Host) && (mode == .Alloc || mode == .Alloc_Non_Zeroed) {
		d.denied += 1
		return nil, .Out_Of_Memory
	}
	return d.inner.procedure(d.inner.data, mode, size, alignment, old_memory, old_size, loc)
}

@(test)
test_refused_host_exits_without_opening :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	deny := Deny_Host{inner = mem.tracking_allocator(&track)}

	root := test_root()
	if !testing.expect(t, root != "") {return}
	path := fmt.tprintf("%s/window-command-cli-startup-%d.jsonl", root, os.get_pid())
	testing.expect(t, os.write_entire_file(path, transmute([]u8)string(win.SMOKE_FIXTURE)) == nil)
	defer os.remove(path)

	context.allocator = runtime.Allocator{deny_host_proc, &deny}
	testing.expect_value(t, run([]string{"window-commands", path}), 1)
	testing.expect_value(t, deny.denied, 1)
	testing.expect_value(t, deny.after, 0)
	testing.expect_value(t, len(track.allocation_map), 0)

	context.allocator = deny.inner
	h, err := win.host_make(true)
	testing.expect(t, err == nil && h != nil)
	if h != nil {
		testing.expect(t, start(h, path))
		win.host_free(h)
	}
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

// The returned path belongs to the test's temporary allocator.
@(private = "file")
test_root :: proc() -> string {
	dir := os.get_env("RAVEN_OUTPUT_DIR", context.temp_allocator)
	if dir == "" {
		system, err := os.temp_directory(context.temp_allocator)
		if err != nil {return ""}
		dir = system
	}
	// Resolve links before handing the fixture to the no-follow file APIs.
	root, err := os.get_absolute_path(dir, context.temp_allocator)
	return "" if err != nil else root
}
