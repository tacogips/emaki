#+build darwin
package main

// A small macOS file editor. Files are limited to the directory it is launched from.
//
//   odin build examples/file_window -vet -out:"$(raven home --create)/file-window"
//   cd <directory> && <path to file-window> [file]
//
// `--acceptance` runs the hidden check in acceptance.odin and never shows anything. It
// expects the fixture directory prepared by tests/file_window/check.py.

import "core:fmt"
import "core:mem"
import "core:os"
import editor "emaki:editor"
import fe "emaki:file_editor"
import fw "emaki:file_window"

// The package and AppKit keep the window's address, so it outlives every procedure frame.
@(private = "file")
launch_window: fw.File_Window

launch :: proc() -> bool {
	buf: [1024]u8
	root, ok := fw.launch_directory(buf[:])
	if !ok {
		fmt.eprintln("file-window: cannot resolve the working directory")
		return false
	}
	w := &launch_window
	if err := fw.window_open(w, fw.Options{root = root, argv = os.args}); err != .None {
		fmt.eprintfln("file-window: cannot open the window: %v", err)
		return false
	}
	// Borrowed engine access stays available to a host that wants to inspect the document.
	fmt.printfln("file-window: %d bytes loaded", len(editor.engine_text(fe.session_engine(&w.session))))
	fw.window_run(w)
	return fw.window_destroy(w) == .None
}

main :: proc() {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	context.allocator = mem.tracking_allocator(&track)
	acceptance := false
	for arg in os.args {
		if arg == "--acceptance" {
			acceptance = true
		}
	}
	ok := run_acceptance(&track) if acceptance else launch()
	free_all(context.temp_allocator)
	leaks := len(track.allocation_map)
	bad := len(track.bad_free_array)
	mem.tracking_allocator_destroy(&track)
	if acceptance {
		fmt.printfln("acceptance: leaks=%d bad_frees=%d", leaks, bad)
	}
	if !ok || (acceptance && (leaks != 0 || bad != 0)) {
		os.exit(1)
	}
}
