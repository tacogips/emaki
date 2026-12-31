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
import rh "emaki:recovery_host"

// The package and AppKit keep the window's address, so it outlives every procedure frame.
@(private = "file")
launch_window: fw.File_Window
// lifetime: AppKit callbacks borrow this guard through window_destroy.
launch_guard: rh.Guard

launch :: proc() -> bool {
	buf: [1024]u8
	root, ok := fw.launch_directory(buf[:])
	if !ok {
		fmt.eprintln("file-window: cannot resolve the working directory")
		return false
	}
	base: [4096]u8
	cfg, _ := rh.user_config(base[:])
	rh.guard_open(&launch_guard, cfg)
	defer _ = rh.guard_close(&launch_guard)
	w := &launch_window
	if err := fw.window_open(w, fw.Options{root = root, argv = os.args, recovery = recovery_hooks(&launch_guard)}); err != .None {
		fmt.eprintfln("file-window: cannot open the window: %v", err)
		return false
	}
	// Borrowed engine access stays available to a host that wants to inspect the document.
	fmt.printfln("file-window: %d bytes loaded", len(editor.engine_text(fe.session_engine(&w.session))))
	fw.window_run(w)
	return fw.window_destroy(w) == .None
}

main :: proc() {
	if len(os.args) == 4 && os.args[1] == "--recovery-check" {
		os.exit(0 if run_recovery_check(os.args[2], os.args[3]) else 1)
	}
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
