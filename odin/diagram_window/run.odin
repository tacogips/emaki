#+build darwin
package emaki_diagram_window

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
import window "../../vendor/gekko/window"

WINDOW_TITLE :: "Diagram"

Cli :: struct {
	mode:      Mode,
	read_only: bool,
	path:      string, // borrowed from the argument list
	ok:        bool,
	msg:       string,
}

// Pure argument validation. `args` includes the program name.
parse_cli :: proc(args: []string) -> (cli: Cli) {
	rest := args
	if len(rest) > 0 {
		rest = rest[1:]
	}
	smoke_seen, ro_seen, dd_seen := false, false, false
	for a in rest {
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
		case a == "--smoke":
			if smoke_seen {
				cli.msg = "duplicate --smoke"
				return
			}
			smoke_seen = true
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
	fmt.eprintln("usage: diagram-window [--read-only] [--] PATH | --smoke")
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
	h.read_only = cli.read_only
	h.fs.dirfd = -1
	status := run_host(h, cli)
	if h.leaked {
		fmt.eprintln("diagram-window: GPU work did not drain; keeping host memory alive")
		return 1
	}
	free(h, h.allocator)
	return status
}

// Opens the document, runs the window and tears everything down once.
run_host :: proc(h: ^Host, cli: Cli) -> int {
	opened := false
	if cli.mode == .Edit {
		opened = host_open_path(h, cli.path)
	} else {
		opened = host_open_document(h, SMOKE_FIXTURE, "smoke")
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

	config := window.Config {
		title    = WINDOW_TITLE,
		width    = WINDOW_WIDTH,
		height   = WINDOW_HEIGHT,
		activate = h.mode != .Smoke,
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
	}
	result := window.run(config, hooks, h)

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
	if h.leaked {
		return 1
	}
	host_destroy(h)
	return status
}
