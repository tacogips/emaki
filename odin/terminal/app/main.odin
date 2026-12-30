#+build darwin
package main

// Native terminal application: `terminal` (interactive) or `terminal --smoke`. Any other
// argument is rejected before native initialization. Startup never sources a command:
// the working directory and HOME are data only, and nothing runs until the user presses
// Return in the interactive window.

import "core:fmt"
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

// The directory the session starts in and the home used by a bare `cd`. Data only: an
// unusable or missing value falls back to "/" and to no home.
// lifetime: the results view `cwd_raw` and `home_raw`; host_init copies what it keeps.
start_dirs :: proc(cwd_raw, home_raw: cstring) -> (cwd, home: string) {
	cwd = "/"
	if d, ok := usable_dir(cwd_raw); ok {cwd = d}
	if d, ok := usable_dir(home_raw); ok {home = d}
	return
}

usable_dir :: proc(raw: cstring) -> (string, bool) {
	if raw == nil {return "", false}
	s := string(raw)
	return s, len(s) > 0 && s[0] == '/' && utf8.valid_string(s)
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

// The smoke's deadline worker: started before the window, then cancelled and joined.
Watchdog :: struct {
	start: proc() -> ^thread.Thread,
	stop:  proc(wd: ^thread.Thread),
}

Run_Window :: proc(cfg: window.Config, hooks: window.Hooks, user: rawptr) -> window.Result

start_watchdog :: proc() -> ^thread.Thread {
	sync.atomic_store(&watchdog_cancel, 0)
	return thread.create_and_start(watchdog)
}

stop_watchdog :: proc(wd: ^thread.Thread) {
	sync.atomic_store(&watchdog_cancel, 1)
	thread.join(wd)
	thread.destroy(wd)
}

// Runs the window of an initialized host. A smoke does so only under a started deadline
// worker: a refused one tears the host down and reports that nothing ran.
run_window :: proc(h: ^Host, smoke: bool, dog: Watchdog, run: Run_Window) -> (res: window.Result, ran: bool) {
	wd: ^thread.Thread
	if smoke {
		wd = dog.start()
		if wd == nil {
			host_teardown(h)
			return
		}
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
	res = run(cfg, host_hooks(), h)
	g_host = nil
	if wd != nil {
		dog.stop(wd)
	}
	return res, true
}

main :: proc() {
	mode := parse_args(os.args[1:])
	if mode == .Invalid {
		fmt.eprintln("usage: terminal [--smoke]")
		os.exit(2) // before any window, runner or native initialization
	}
	smoke := mode == .Smoke
	h := &the_host

	buf: [1024]u8
	cwd, home: string = SMOKE_CWD, SMOKE_HOME
	if !smoke {
		cwd, home = start_dirs(cstring(c_getcwd(raw_data(buf[:]), len(buf))), c_getenv("HOME"))
	}
	if !host_init(h, .Smoke if smoke else .Interactive, cwd, home, 1) {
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

	res, ran := run_window(h, smoke, {start_watchdog, stop_watchdog}, window.run)
	if !ran {
		fmt.eprintln("terminal: could not start the smoke watchdog")
		os.exit(1)
	}

	clean := host_teardown(h)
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
