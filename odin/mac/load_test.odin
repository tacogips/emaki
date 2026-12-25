#+build darwin
#+test
package main

// The buffer a file is read into must not live as long as the window: host_load is everything
// that runs before the blocking loop.

import "base:runtime"
import "core:mem"
import "core:strings"
import "core:testing"
import "../editor"

@(private = "file")
Load_Watch :: struct {
	track:    mem.Tracking_Allocator,
	deny:     string, // refuse requests made by this procedure
	denied:   int,
	buffer:   rawptr, // the latest load buffer
	size:     int,
	releases: int,
}

@(private = "file")
load_watch_proc :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int,
	loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
	w := (^Load_Watch)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if w.deny != "" && loc.procedure == w.deny {
			w.denied += 1
			return nil, .Out_Of_Memory
		}
	case .Free:
		if old_memory == w.buffer && w.buffer != nil {
			w.releases += 1
			w.buffer = nil
		}
	}
	out, err := mem.tracking_allocator_proc(&w.track, mode, size, alignment, old_memory, old_size, loc)
	if err == nil && loc.procedure == "read_exact" && mode == .Alloc {
		w.buffer, w.size = raw_data(out), size
	}
	return out, err
}

@(private = "file")
Load_Case :: struct {
	bytes:  int,
	deny:   string,
	loaded: bool,
}

@(test)
test_load_buffer_is_released_before_the_window_loop :: proc(t: ^testing.T) {
	dir := fixture_dir()
	cases := [?]Load_Case {
		{bytes = 4096, loaded = true},
		{bytes = 8192, loaded = true},
		{bytes = 4096, deny = "document_init"}, // the engine refuses the text
		{bytes = 4096, deny = "host_load"}, // the path clone
	}
	for c, i in cases {
		text := strings.repeat("line of text\n", c.bytes / 13 + 1, context.temp_allocator)[:c.bytes]
		path := fx_path(dir, c.deny == "" ? (c.bytes == 4096 ? "a" : "b") : c.deny)
		if !testing.expect(t, fx_write(path, text)) {return}

		w: Load_Watch
		mem.tracking_allocator_init(&w.track, context.allocator)
		defer mem.tracking_allocator_destroy(&w.track)
		w.deny = c.deny
		h: Host
		h.allocator = {load_watch_proc, &w}
		h.fs.dirfd = -1
		cli := Cli{mode = .Edit, path = path, ok = true}
		ok := host_load(&h, cli)
		testing.expectf(t, ok == c.loaded, "case %d: loaded %v", i, ok)
		testing.expectf(t, w.size == c.bytes, "case %d: a load buffer of %d bytes", i, w.size)
		testing.expectf(t, w.releases == 1 && w.buffer == nil, "case %d: %d releases before the loop, %d bytes retained", i, w.releases, w.buffer == nil ? 0 : w.size)
		if c.deny != "" {testing.expectf(t, w.denied > 0, "case %d: nothing was refused", i)}
		if ok {
			testing.expect(t, h.path == path && !editor.engine_is_dirty(&h.eng))
			editor.engine_destroy(&h.eng)
			delete(h.path, h.allocator)
			file_state_destroy(&h.fs)
		}
		testing.expectf(t, len(w.track.allocation_map) == 0, "case %d: %d allocations left", i, len(w.track.allocation_map))
	}
}

// A file that is not text is refused by the reader, which releases its own buffer.
@(test)
test_refused_text_releases_the_load_buffer_once :: proc(t: ^testing.T) {
	dir := fixture_dir()
	path := fx_path(dir, "bad")
	if !testing.expect(t, fx_write(path, "ok \xff\xfe")) {return}
	w: Load_Watch
	mem.tracking_allocator_init(&w.track, context.allocator)
	defer mem.tracking_allocator_destroy(&w.track)
	h: Host
	h.allocator = {load_watch_proc, &w}
	h.fs.dirfd = -1
	testing.expect(t, !host_load(&h, Cli{mode = .Edit, path = path, ok = true}))
	testing.expect_value(t, w.releases, 1)
	testing.expect_value(t, len(w.track.allocation_map), 0)
}
