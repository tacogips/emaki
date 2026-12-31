#+build darwin
package emaki_diagram_window

import rh "../recovery_host"

// Entry point of the native diagram window.
//
//   diagram-window [--read-only] [--] PATH   open one existing JSONL diagram
//   diagram-window --smoke                   self-driving native check, in memory, no writes
//
// Exit status: 0 clean teardown, 1 startup, native, GPU or smoke failure, 2 invalid
// arguments (rejected before any IO). The Host is heap allocated once and never moved while
// window.run blocks. A GPU completion that never arrived keeps the host memory allocated
// through process exit because a pending block still points into it.

import "core:fmt"
import watch "../diagram_watch"
import window "../../vendor/gekko/window"

WINDOW_TITLE :: "Diagram"
JOURNEY_ENABLED :: #config(EMAKI_NATIVE_JOURNEY, false)

Cli :: struct {
	mode:      Mode,
	read_only: bool,
	path:      string, // borrowed from the argument list
	libs:      [watch.MAX_PATHS]string, // explicit --library paths in argument order, borrowed
	nlibs:     int,
	ok:        bool,
	msg:       string,
}

// Validates one --library operand without any I/O.
@(private = "file")
library_operand :: proc(cli: ^Cli, p: string) -> bool {
	if cli.nlibs >= watch.MAX_PATHS {
		cli.msg = "too many --library paths"
		return false
	}
	if len(p) > 0 && p[0] == '-' {
		cli.msg = "a library path may not start with '-' (write ./ before it)"
		return false
	}
	switch watch.validate_path(p) {
	case .None:
	case .Empty:
		cli.msg = "empty library path"
		return false
	case .Too_Long:
		cli.msg = "library path too long"
		return false
	case .Nul:
		cli.msg = "library path contains NUL"
		return false
	case .Invalid_UTF8:
		cli.msg = "library path is not valid UTF-8"
		return false
	}
	for k in 0 ..< cli.nlibs {
		if cli.libs[k] == p {
			cli.msg = "duplicate --library path"
			return false
		}
	}
	cli.libs[cli.nlibs] = p
	cli.nlibs += 1
	return true
}

// Pure argument validation. `args` includes the program name.
parse_cli :: proc(args: []string) -> (cli: Cli) {
	rest := args
	if len(rest) > 0 {
		rest = rest[1:]
	}
	smoke_seen, ro_seen, dd_seen := false, false, false
	journey_seen := false
	pos := 0
	for pos < len(rest) {
		a := rest[pos]
		pos += 1
		switch {
		case dd_seen:
			if cli.path != "" {
				cli.msg = "too many arguments"
				return
			}
			if len(a) == 0 {
				cli.msg = "empty path"
				return
			}
			cli.path = a
		case a == "--":
			dd_seen = true
		case a == "--read-only":
			if ro_seen {
				cli.msg = "duplicate --read-only"
				return
			}
			ro_seen = true
		case a == "--native-zoom-journey" && JOURNEY_ENABLED:
			if journey_seen {
				cli.msg = "duplicate journey flag"
				return
			}
			journey_seen = true
		case a == "--smoke":
			if smoke_seen {
				cli.msg = "duplicate --smoke"
				return
			}
			smoke_seen = true
		case a == "--library":
			if pos >= len(rest) {
				cli.msg = "--library needs a path"
				return
			}
			operand := rest[pos]
			pos += 1
			if !library_operand(&cli, operand) {
				return
			}
		case len(a) == 0:
			cli.msg = "empty path"
			return
		case a[0] == '-':
			cli.msg = "unknown flag"
			return
		case:
			if cli.path != "" {
				cli.msg = "too many arguments"
				return
			}
			cli.path = a
		}
	}
	if journey_seen {
		if smoke_seen || ro_seen || dd_seen || cli.path == "" || cli.nlibs != 0 {
			cli.msg = "journey requires one scratch path"
			return
		}
		cli.mode = .Journey
		cli.read_only = true
		cli.ok = true
		return
	}
	if smoke_seen {
		if ro_seen || dd_seen || cli.path != "" {
			cli.msg = "--smoke takes no other arguments"
			return
		}
		cli.mode = .Smoke
		cli.ok = true
		return
	}
	if cli.path == "" {
		cli.msg = "expected a path"
		return
	}
	cli.mode = .Edit
	cli.read_only = ro_seen
	cli.ok = true
	return
}

usage :: proc() {
	fmt.eprintln("usage: diagram-window [--read-only] [--library PATH]... [--] DOCUMENT | --smoke [--library PATH]...")
}

// Returns the process exit status.
run_app :: proc(args: []string) -> int {
	cli := parse_cli(args)
	if !cli.ok {
		fmt.eprintfln("diagram-window: %s", cli.msg)
		usage()
		return 2
	}
	h := new(Host)
	if h == nil {
		fmt.eprintln("diagram-window: out of memory")
		return 1
	}
	h.ctx = context
	h.allocator = context.allocator
	h.mode = cli.mode
	h.journey.scratch = cli.path
	h.read_only = cli.read_only
	h.fs.dirfd = -1
	if h.mode == .Edit && !h.read_only {
		base: [4096]u8
		cfg, _ := rh.user_config(base[:])
		rh.guard_open(&h.recovery.guard, cfg, h.allocator)
	}
	status := run_host(h, cli)
	if !diagram_recovery_close(h) {h.leaked = true}
	if h.leaked {
		fmt.eprintln("diagram-window: GPU work did not drain; keeping host memory alive")
		return 1
	}
	free(h, h.allocator)
	return status
}

// The window configuration of one mode, shared with the hidden input test.
host_window_config :: proc(mode: Mode) -> window.Config {
	config := window.Config {
		title     = WINDOW_TITLE,
		width     = WINDOW_WIDTH,
		height    = WINDOW_HEIGHT,
		activate  = mode != .Smoke,
		key_mode  = .Normal,
		installer = install_extra_input,
	}
	if mode == .Journey {
		config.activate = false
		config.nonactivating = true
		config.capture_drawable = true
	}
	return config
}

// Opens the document, runs the window and tears everything down once.
run_host :: proc(h: ^Host, cli: Cli) -> int {
	opened := false
	libs := cli.libs // addressable copy of borrowed argument strings
	explicit := libs[:cli.nlibs]
	if cli.mode == .Edit {
		h.recover = true // open with a warning when a library is missing or malformed
		opened = host_open_path(h, cli.path, explicit)
	} else if cli.mode == .Journey {
		opened = host_open_document(h, JOURNEY_FIXTURE, "zoom journey", explicit)
	} else {
		opened = host_open_document(h, SMOKE_FIXTURE, "smoke", explicit)
	}
	if !opened {
		if h.diag_len == 0 {
			fmt.eprintln("diagram-window: cannot open the document")
		}
		host_destroy(h)
		return 1
	}
	if !host_single_authority(h) {
		fmt.eprintln("diagram-window: internal error: document authority is not single")
		host_destroy(h)
		return 1
	}

	diagram_recovery_bind(h)
	config := host_window_config(h.mode)
	hooks := window.Hooks {
		init    = host_init,
		resize  = host_resize,
		pointer = host_pointer,
		scroll  = host_scroll,
		key     = host_key,
		focus   = host_focus,
		draw    = host_draw,
        disposition = journey_disposition,
		close   = host_close,
		close_request = diagram_recovery_close_request,
	}
	if h.mode == .Journey && !journey_witness_install() {
		fmt.eprintln("diagram-window: cannot install focus witness")
		host_destroy(h)
		return 1
	}
	result := window.run(config, hooks, h)
	rh.end(&h.recovery.guard)
	if !diagram_recovery_close(h) {h.leaked = true}
	if h.mode == .Journey {journey_witness_remove()}
    defer for &image in h.journey.images {
        if image.bgra != nil {delete(image.bgra, h.allocator)}
    }

	status := 0
	if !window.result_ok(result) {
		fmt.eprintfln(
			"diagram-window: window run failed: %v (gpu submitted %d, finished %d, failed %d) %s",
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
	if h.mode == .Smoke && !smoke_verdict(h, result) {
		status = 1
	}
	if h.mode == .Journey && !journey_verdict(h, result) {
		status = 1
	}
	if h.leaked {
		return 1
	}
	host_destroy(h)
	return status
}
