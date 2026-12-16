#+build darwin
package main

// Native terminal application: `terminal` (interactive) or `terminal --smoke`. Any other
// argument is rejected before native initialization. Startup never sources a command:
// the working directory and HOME are data only, and nothing runs until the user presses
// Return in the interactive window.

import "core:fmt"
import "core:mem"
import "core:strings"
import "core:os"
import "core:sync"
import "core:thread"
import "core:time"
import "core:unicode/utf8"
import "../../../vendor/gekko/window"

foreign import libc "system:System"

@(default_calling_convention = "c")
foreign libc {
	@(link_name = "getcwd")
	c_getcwd :: proc(buf: [^]u8, size: uint) -> [^]u8 ---
	@(link_name = "getenv")
	c_getenv :: proc(name: cstring) -> cstring ---
}

the_host: Host
watchdog_cancel: u32

Args :: enum u8 {
	Interactive,
	Smoke,
	Invalid,
}

parse_args :: proc(args: []string) -> Args {
	switch {
	case len(args) == 0:
		return .Interactive
	case len(args) == 1 && args[0] == "--smoke":
		return .Smoke
	}
	return .Invalid
}

// Borrowed defaults and the process environment never pass to delete.
Start_Dirs :: struct {
	cwd, home: string,
	owned: [2]string,
	allocator: mem.Allocator,
}

release_dirs :: proc(d: ^Start_Dirs) {
	for path in d.owned {
		if len(path) > 0 {delete(path, d.allocator)}
	}
	d^ = {}
}

copy_dirs :: proc(cwd, home: string, allocator := context.allocator) -> (dirs: Start_Dirs, ok: bool) {
	dirs.cwd = "/"
	dirs.allocator = allocator
	for src, i in ([2]string{cwd, home}) {
		if len(src) == 0 || src[0] != '/' || !utf8.valid_string(src) || strings.contains(src, "\x00") {
			continue
		}
		path, err := strings.clone(src, allocator)
		if err != nil {
			release_dirs(&dirs)
			return {}, false
		}
		dirs.owned[i] = path
		if i == 0 {dirs.cwd = path} else {dirs.home = path}
	}
	return dirs, true
}

start_dirs :: proc() -> (Start_Dirs, bool) {
	buf: [1024]u8
	cwd, home: string
	if c_getcwd(raw_data(buf[:]), len(buf)) != nil {
		n := 0
		for n < len(buf) && buf[n] != 0 {n += 1}
		if n < len(buf) {cwd = string(buf[:n])}
	}
	if h := c_getenv("HOME"); h != nil {home = string(h)}
	return copy_dirs(cwd, home)
}

// Demo-style watchdog: joined and cancellable, it never touches AppKit. A stalled loop
// or drain exits the process nonzero without running unsafe destructors.
watchdog :: proc() {
	start := time.now()
	for sync.atomic_load(&watchdog_cancel) == 0 {
		if time.since(start) > PROCESS_DEADLINE {
			fmt.eprintln("terminal: process deadline exceeded (stalled loop or drain)")
			os.exit(1)
		}
		time.sleep(50 * time.Millisecond)
	}
}

main :: proc() {
	mode := parse_args(os.args[1:])
	if mode == .Invalid {
		fmt.eprintln("usage: terminal [--smoke]")
		os.exit(2) // before any window, runner or native initialization
	}
	smoke := mode == .Smoke
	h := &the_host

	dirs := Start_Dirs{cwd = SMOKE_CWD, home = SMOKE_HOME}
	if !smoke {
		ok: bool
		dirs, ok = start_dirs()
		if !ok {
			fmt.eprintln("terminal: could not allocate startup paths")
			os.exit(1)
		}
	}
	initialized := host_init(h, .Smoke if smoke else .Interactive, dirs.cwd, dirs.home, 1)
	release_dirs(&dirs)
	if !initialized {
		fmt.eprintln("terminal: could not create the session")
		os.exit(1)
	}
	if smoke {
		host_use_fake(h, smoke_respond)
	} else if !host_use_real(h) {
		fmt.eprintln("terminal: could not start the process worker")
		host_teardown(h)
		os.exit(1)
	}

	wd: ^thread.Thread
	if smoke {
		wd = thread.create_and_start(watchdog)
	}
	g_host = h
	cfg := window.Config {
		title     = "emaki terminal",
		width     = WINDOW_WIDTH,
		height    = WINDOW_HEIGHT,
		activate  = !smoke, // smoke suppresses activation
		key_mode  = .Text_Client,
		installer = install_class,
	}
	res := window.run(cfg, host_hooks(), h)
	g_host = nil
	if wd != nil {
		sync.atomic_store(&watchdog_cancel, 1)
		thread.join(wd)
		thread.destroy(wd)
	}

	clean := host_teardown(h)
	when #config(TERMINAL_STARTUP_TEST, false) {
		if smoke && h.failed && res.failure == .Init_Rejected && clean && h.closed &&
		   h.close_calls == 1 && h.up == {} && h.timer == nil && h.timer_block == nil &&
		   !h.detach_pending && !h.view.ready && !h.view.proj.sess.bound && !h.sess.ready &&
		   h.stats.dispatched == 0 && host_teardown(h) {
			fmt.println("startup rollback verified")
			fmt.eprintfln("terminal: %s", string(h.diag[:h.diag_len]))
			os.exit(1)
		}
	}
	ok := window.result_ok(res) && !h.failed && !h.smoke.failed && clean
	if res.failure != .None {
		fmt.eprintfln("terminal: run failed: %v (%s)", res.failure, window.result_diag(&res))
	}
	if h.failed {
		fmt.eprintfln("terminal: %s", string(h.diag[:h.diag_len]))
	}
	if smoke {
		if h.smoke.stage != .Closing {
			fmt.eprintfln("terminal smoke: ended in stage %v", h.smoke.stage)
			ok = false
		}
		if res.reason != .Native_Closed || h.close_calls != 1 {
			fmt.eprintfln("terminal smoke: expected one native close, got reason %v and %d close hooks", res.reason, h.close_calls)
			ok = false
		}
		if !(res.gpu.settled && res.gpu.submitted > 0 && res.gpu.completed == res.gpu.submitted) {
			fmt.eprintfln("terminal smoke: GPU not settled: %v", res.gpu)
			ok = false
		}
		if h.stats.dispatched != 1 {
			fmt.eprintfln("terminal smoke: expected exactly one fake dispatch, got %d", h.stats.dispatched)
			ok = false
		}
	}
	if ok {
		if smoke {
			fmt.println("smoke: success")
		}
		return
	}
	os.exit(1)
}
