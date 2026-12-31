#+build darwin
package emaki_drawing_window

import rh "../recovery_host"

// Entry point of the native drawing window.
//
//   drawing-window [--read-only] [--file FILE]
//   drawing-window --smoke
//   drawing-window --smoke --file drawing-window-smoke/fixture.json
//
// Options may appear in either order, once each. FILE is one nonempty argument immediately
// after --file with no leading dash (use ./ for such names). Smoke accepts only the two
// literal argument lists above. Anything else (duplicates, unknown switches, positional
// arguments, missing values, other combinations) is rejected before any IO with usage on
// stderr and exit status 2. Exit status 1 reports a load, safety, initialization, native,
// GPU, teardown or smoke failure; 0 a normal clean or explicitly discarded close or a
// verified smoke run.
//
// The Host is heap allocated once and never moved while window.run blocks. A GPU completion
// that never arrived keeps the host memory allocated through process exit because a pending
// block still points into it.

import "core:fmt"
import window "../../vendor/gekko/window"

WINDOW_TITLE :: "Drawing"

Cli :: struct {
	ok:        bool,
	msg:       string,
	smoke:     bool,
	read_only: bool,
	path:      string, // borrowed from the argument list; empty without --file
	has_file:  bool,
}

// Pure argument validation. `args` includes the program name.
parse_cli :: proc(args: []string) -> (cli: Cli) {
	rest := args
	if len(rest) > 0 {
		rest = rest[1:]
	}
	i := 0
	for i < len(rest) {
		a := rest[i]
		switch a {
		case "--read-only":
			if cli.read_only {
				cli.msg = "duplicate --read-only"
				return
			}
			cli.read_only = true
			i += 1
		case "--smoke":
			if cli.smoke {
				cli.msg = "duplicate --smoke"
				return
			}
			cli.smoke = true
			i += 1
		case "--file":
			if cli.has_file {
				cli.msg = "duplicate --file"
				return
			}
			if i + 1 >= len(rest) {
				cli.msg = "--file needs a value"
				return
			}
			value := rest[i + 1]
			if len(value) == 0 || value[0] == '-' {
				cli.msg = "--file needs a nonempty value without a leading dash (use ./ for such names)"
				return
			}
			cli.has_file = true
			cli.path = value
			i += 2
		case:
			if len(a) > 0 && a[0] == '-' {
				cli.msg = "unknown switch"
			} else {
				cli.msg = "unexpected positional argument"
			}
			return
		}
	}
	if cli.smoke {
		// Only the two literal smoke argument lists.
		plain := len(rest) == 1 && rest[0] == "--smoke"
		fixture := len(rest) == 3 && rest[0] == "--smoke" && rest[1] == "--file" && rest[2] == SMOKE_FIXTURE_PATH
		if !plain && !fixture {
			cli.msg = "--smoke accepts only: --smoke | --smoke --file " + SMOKE_FIXTURE_PATH
			return
		}
	}
	cli.ok = true
	return
}

usage :: proc() {
	fmt.eprintln("usage: drawing-window [--read-only] [--file FILE]")
	fmt.eprintln("       drawing-window --smoke")
	fmt.eprintln("       drawing-window --smoke --file " + SMOKE_FIXTURE_PATH)
}

kind_of :: proc(cli: Cli) -> Kind {
	switch {
	case cli.smoke && cli.has_file:
		return .Smoke_Fixture
	case cli.smoke:
		return .Smoke_Demo
	case cli.has_file:
		return .File
	}
	return .Demo
}

// Returns the process exit status.
run_app :: proc(args: []string) -> int {
	cli := parse_cli(args)
	if !cli.ok {
		fmt.eprintfln("drawing-window: %s", cli.msg)
		usage()
		return 2
	}
	h := new(Host)
	if h == nil {
		fmt.eprintln("drawing-window: out of memory")
		return 1
	}
	h.ctx = context
	h.allocator = context.allocator
	h.kind = kind_of(cli)
	h.read_only = cli.read_only
	h.fs.dirfd = -1
	if !is_smoke(h) && !h.read_only {
		base: [4096]u8
		cfg, _ := rh.user_config(base[:])
		rh.guard_open(&h.recovery.guard, cfg, h.allocator)
	}
	status := run_host(h, cli)
	if !drawing_recovery_close(h) {h.leaked = true}
	if h.leaked {
		fmt.eprintln("drawing-window: GPU work did not drain; keeping host memory alive")
		return 1
	}
	free(h, h.allocator)
	return status
}

// Opens the document, runs the window and tears everything down once.
run_host :: proc(h: ^Host, cli: Cli) -> int {
	opened := false
	switch h.kind {
	case .Demo, .Smoke_Demo:
		opened = host_open_demo(h)
	case .File, .Smoke_Fixture:
		opened = host_open_path(h, cli.path)
	}
	if !opened {
		if h.diag_len == 0 {
			fmt.eprintln("drawing-window: cannot open the document")
		}
		host_destroy(h)
		return 1
	}
	if !host_single_authority(h) {
		fmt.eprintln("drawing-window: internal error: document authority is not single")
		host_destroy(h)
		return 1
	}

	drawing_recovery_bind(h)
	config := window.Config {
		title    = WINDOW_TITLE,
		width    = WINDOW_WIDTH,
		height   = WINDOW_HEIGHT,
		activate = !is_smoke(h),
		key_mode = .Normal,
	}
	hooks := window.Hooks {
		init    = host_init,
		resize  = host_resize,
		pointer = host_pointer,
		scroll  = host_scroll,
		key     = host_key,
		focus   = host_focus,
		draw    = host_draw,
		close   = host_close,
		close_request = host_close_request,
	}
	result := window.run(config, hooks, h)
	rh.end(&h.recovery.guard)
	if !drawing_recovery_close(h) {h.leaked = true}

	status := 0
	if !window.result_ok(result) {
		fmt.eprintfln(
			"drawing-window: window run failed: %v (gpu submitted %d, finished %d, failed %d) %s",
			result.failure,
			result.gpu.submitted,
			result.gpu.finished,
			result.gpu.failed,
			window.result_diag(&result),
		)
		status = 1
	}
	if h.failed {
		status = 1
	}
	line := ""
	if is_smoke(h) {
		ok, completed := smoke_verdict(h, result)
		if !ok {
			status = 1
		} else if status == 0 {
			line = smoke_success_line(h, completed)
		}
	}
	if h.leaked {
		return 1
	}
	host_destroy(h)
	if line != "" {
		fmt.println(line) // exactly one success line, after teardown
	}
	return status
}
