#+build darwin
package main

// Entry point of the native Emaki macOS host.
//
//   emaki                 empty editable scratch buffer (no destination, cannot save)
//   emaki [--] PATH       open an existing UTF-8 regular file; Cmd+S saves to it only
//   emaki --smoke         self-driving native check on an in-memory fixture, then exit
//
// Arguments are validated before any IO. The Host is heap allocated once and never
// moved while `window.run` blocks. Teardown inside the run is done by `host_close`;
// everything that outlives it (engine, path, file state) is released here afterwards.
// If a GPU completion never arrived (`leaked`), the host memory is deliberately kept,
// because a pending completion block still points into it.

import "core:fmt"
import "core:os"
import "core:strings"
import "../editor"
import "../recovery"
import rh "../recovery_host"
import window "../../vendor/gekko/window"

WINDOW_TITLE :: "Emaki"

Cli :: struct {
	mode:       Mode,
	path:       string, // borrowed from os.args
	vim:        bool, // --vim (or --smoke-vim): the opt-in Vim binding, off by default
	smoke_vim:  bool, // --smoke-vim: the Vim smoke script (mode is .Smoke)
	smoke_hop:  bool, // --smoke-hop: the Hop smoke script (mode is .Smoke, Vim off)
	ok:         bool,
	msg:        string,
}

// Pure argument validation, kept separate so tests can exercise it without a process.
//   emaki [--vim] [[--] PATH]     --vim only as the first argument, at most once
//   emaki --smoke                 standalone
//   emaki --smoke-vim             standalone, Vim enabled
parse_cli :: proc(args: []string) -> (cli: Cli) {
	cli.mode = .Edit
	rest := args
	if len(rest) > 0 {
		rest = rest[1:] // program name
	}
	if len(rest) > 0 && rest[0] == "--vim" {
		cli.vim = true
		rest = rest[1:]
		if len(rest) > 0 {
			switch rest[0] {
			case "--vim":
				cli.vim = false
				cli.msg = "duplicate --vim"
				return
			case "--smoke", "--smoke-vim", "--smoke-hop":
				cli.vim = false
				cli.msg = "--smoke takes no other arguments"
				return
			}
		}
	}
	switch len(rest) {
	case 0:
		cli.ok = true
	case 1:
		a := rest[0]
		switch {
		case a == "--smoke":
			cli.mode = .Smoke
			cli.ok = true
		case a == "--smoke-vim":
			cli.mode = .Smoke
			cli.vim = true
			cli.smoke_vim = true
			cli.ok = true
		case a == "--smoke-hop":
			cli.mode = .Smoke
			cli.smoke_hop = true
			cli.ok = true
		case a == "--":
			cli.msg = "expected a path after --"
		case len(a) > 0 && a[0] == '-':
			cli.msg = "unknown switch"
		case len(a) == 0:
			cli.msg = "empty path"
		case:
			cli.path = a
			cli.ok = true
		}
	case 2:
		if rest[0] == "--" && len(rest[1]) > 0 {
			cli.path = rest[1]
			cli.ok = true
		} else if rest[0] == "--smoke" || rest[1] == "--smoke" || rest[0] == "--smoke-vim" || rest[1] == "--smoke-vim" || rest[0] == "--smoke-hop" || rest[1] == "--smoke-hop" {
			cli.msg = "--smoke takes no other arguments"
		} else {
			cli.msg = "too many arguments"
		}
	case:
		cli.msg = "too many arguments"
	}
	if !cli.ok {
		cli.vim, cli.smoke_vim, cli.smoke_hop, cli.path = false, false, false, "" // a rejection carries nothing
	}
	return
}

usage :: proc() {
	fmt.eprintln("usage: emaki [--vim] [[--] PATH] | emaki --smoke | emaki --smoke-vim | emaki --smoke-hop")
}

main :: proc() {
	os.exit(run_app(os.args))
}

// Returns the process exit status. Every acquired resource is released before it
// returns, except the host itself after an unfinished GPU drain.
run_app :: proc(args: []string) -> int {
	cli := parse_cli(args)
	if !cli.ok {
		fmt.eprintfln("emaki: %s", cli.msg)
		usage()
		return 2
	}

	h := new(Host)
	if h == nil {
		fmt.eprintln("emaki: out of memory")
		return 1
	}
	h.ctx = context
	h.allocator = context.allocator
	h.mode = cli.mode
	h.smoke_vim = cli.smoke_vim
	h.smoke_hop = cli.smoke_hop
	h.fs.dirfd = -1

	if cli.mode == .Edit {
		path_buf: [4096]u8
		cfg, _ := rh.user_config(path_buf[:])
		rh.guard_open(&h.recovery.guard, cfg, h.allocator)
	}
	status := run_host(h, cli)
	if !rh.guard_close(&h.recovery.guard) { h.leaked = true }

	// Outside every tick now. A timer still held would borrow the Host, so it pins it.
	// An empty owner is not asked: Gekko refuses that too off the main thread.
	if h.timer != {} && window.timer_release(&h.timer) != .None {
		h.leaked = true
	}
	if h.leaked {
		fmt.eprintln("emaki: GPU work did not drain; keeping host memory alive")
		return 1
	}
	free(h, h.allocator)
	return status
}

run_host :: proc(h: ^Host, cli: Cli) -> int {
	if !host_load(h, cli) {
		return 1
	}
	return run_window(h, cli)
}

// Builds the engine and the owned path before the window loop. The load buffer and the smoke
// fixture are copied by the engine, so both are released here, never kept for the loop.
host_load :: proc(h: ^Host, cli: Cli) -> bool {
	cfg := editor.config_default()
	cfg.vim_enabled = cli.vim // before either file or scratch initialization; default off
	loaded: []u8 // the file's bytes, owned here
	fixture := "" // owned here
	text := ""
	switch cli.mode {
	case .Smoke:
		made: bool
		if cli.smoke_hop {
			fixture, made = hop_smoke_fixture(h.allocator)
		} else {
			fixture, made = smoke_fixture(h.allocator)
		}
		if !made {
			fmt.eprintln("emaki: out of memory")
			file_state_destroy(&h.fs)
			return false
		}
		text = fixture
	case .Edit:
		if cli.path != "" {
			data, ferr := file_open(&h.fs, cli.path, h.allocator)
			if ferr != .None {
				fmt.eprintfln("emaki: %s: %s", cli.path, file_error_text(ferr))
				return false
			}
			loaded = data
			text = string(loaded)
		}
	}
	eerr := editor.engine_init(&h.eng, text, cfg, h.allocator)
	defer delete(loaded, h.allocator)
	if fixture != "" {
		delete(fixture, h.allocator)
	}
	if eerr != .None {
		fmt.eprintfln("emaki: cannot create the document: %v", eerr)
		file_state_destroy(&h.fs)
		return false
	}
	if cli.path != "" {
		cloned, cerr := strings.clone(cli.path, h.allocator)
		if cerr != nil {
			fmt.eprintln("emaki: out of memory")
			editor.engine_destroy(&h.eng)
			file_state_destroy(&h.fs)
			return false
		}
		h.path = cloned
	}
	code_recovery_bind(h, text)
	return true
}

host_close_request :: proc(w: ^window.Window, user: rawptr, request: window.Close_Request) -> window.Close_Answer {
	if !finish_mark((^Host)(user)) {return .Refuse}
	return code_recovery_close_request(w, user, request)
}

// Runs the blocking window loop over a loaded host and releases what host_load built.
run_window :: proc(h: ^Host, cli: Cli) -> int {
	config := window.Config {
		title     = WINDOW_TITLE,
		width     = WINDOW_WIDTH,
		height    = WINDOW_HEIGHT,
		activate  = h.mode != .Smoke,
		key_mode  = .Text_Client,
		installer = install_class,
	}
	hooks := window.Hooks {
		init    = host_init,
		resize  = host_resize,
		pointer = host_pointer,
		scroll  = host_scroll,
		focus   = host_focus,
		draw    = host_draw,
		disposition = host_disposition,
		close   = host_close,
		close_request = host_close_request,
	}

	result := window.run(config, hooks, h)
	// A failed startup may have returned before entering the close hook.
	recovery.record_destroy(&h.recovery.pending)
	rh.end(&h.recovery.guard)
	if !rh.guard_close(&h.recovery.guard) { h.leaked = true }

	status := 0
	if !window.result_ok(result) {
		fmt.eprintfln(
			"emaki: window run failed: %v (gpu submitted %d, finished %d, failed %d) %s",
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
	if h.mode == .Smoke {
		if !smoke_verdict(h, result) {
			status = 1
		}
	}
	if h.leaked {
		// Pending completion blocks still reference the slots. Release nothing they use.
		return 1
	}

	smoke_destroy(h)
	editor.engine_destroy(&h.eng)
	if h.path != "" {
		delete(h.path, h.allocator)
		h.path = ""
	}
	file_state_destroy(&h.fs)
	return status
}

// A smoke run passes only if every phase finished, it closed by its own request, no file
// or pasteboard call was made and the GPU drained.
smoke_verdict :: proc(h: ^Host, result: window.Result) -> bool {
	ok := true
	if h.smoke.phase != .Done || !h.smoke.done {
		fmt.eprintfln("emaki: smoke did not finish (stopped in %v)", h.smoke.phase)
		ok = false
	}
	if h.smoke_vim && (h.vsmoke.step != .Finish || h.vsmoke.keys == 0) {
		fmt.eprintfln("emaki: smoke-vim script stopped at %v after %d keys", h.vsmoke.step, h.vsmoke.keys)
		ok = false
	}
	if h.smoke_hop && !hop_smoke_verdict(h) {
		ok = false
	}
	if result.reason != .Requested {
		fmt.eprintfln("emaki: smoke closed with reason %v", result.reason)
		ok = false
	}
	if h.io_calls != 0 {
		fmt.eprintfln("emaki: smoke performed %d file or pasteboard operations", h.io_calls)
		ok = false
	}
	if h.pending_frames != 0 || h.frame_errors != 0 || h.frames_ok + h.smoke.abandoned != h.frames_encoded {
		fmt.eprintfln(
			"emaki: smoke frame accounting: pending %d, errors %d, ok %d of %d",
			h.pending_frames,
			h.frame_errors,
			h.frames_ok,
			h.frames_encoded,
		)
		ok = false
	}
	if ok {
		fmt.printfln("emaki: smoke passed (%d steps, %d frames)", h.smoke.steps, h.frames_encoded)
	}
	return ok
}
