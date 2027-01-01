#+build darwin
package main

// Entry point of the native Emaki macOS host.
//
//   emaki                 empty editable scratch buffer (no destination, cannot save)
//   emaki [--] PATH       open an existing UTF-8 regular file; Cmd+S saves to it only
//   emaki --smoke, --smoke-vim, --smoke-hop require build:mac-check (EMAKI_SMOKE),
//   show a window and run outside the verification gates.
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
EMAKI_SMOKE :: #config(EMAKI_SMOKE, false)

when EMAKI_SMOKE {
	Smoke_Args :: struct {
		smoke_vim: bool,
		smoke_hop: bool,
	}
} else {
	Smoke_Args :: struct {}
}

Cli :: struct {
	mode:       Mode,
	path:       string, // borrowed from os.args
	vim:        bool, // --vim is opt-in
	using smoke_args: Smoke_Args,
	ok:         bool,
	msg:        string,
}

// Pure argument validation, kept separate so tests can exercise it without a process.
//   emaki [--vim] [[--] PATH]     --vim only as the first argument, at most once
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
			if rest[0] == "--vim" {
				cli.vim = false
				cli.msg = "duplicate --vim"
				return
			}
			if retired_smoke_switch(rest[0]) {
				cli.vim = false
				cli.msg = smoke_argument_error()
				return
			}
		}
	}
	switch len(rest) {
	case 0:
		cli.ok = true
	case 1:
		a := rest[0]
		when EMAKI_SMOKE {
			if parse_smoke_flag(&cli, a) {return}
		}
		switch {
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
		} else {
			cli.msg = "too many arguments"
			if retired_smoke_switch(rest[0]) || retired_smoke_switch(rest[1]) {
				cli.msg = smoke_argument_error()
			}
		}
	case:
		cli.msg = "too many arguments"
	}
	if !cli.ok {
		cli.vim, cli.path = false, "" // a rejection carries nothing
	}
	return
}

usage :: proc() {
	when EMAKI_SMOKE {
		fmt.eprintln("usage: emaki [--vim] [[--] PATH] | emaki --smoke | emaki --smoke-vim | emaki --smoke-hop")
	} else {
		fmt.eprintln("usage: emaki [--vim] [[--] PATH]")
	}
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
	when EMAKI_SMOKE {
		h.smoke_args = cli.smoke_args
	}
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
	when EMAKI_SMOKE {fixture := ""} // owned here in a smoke run
	text := ""
	when EMAKI_SMOKE {
		if cli.mode == .Smoke {
			made: bool
			fixture, made = smoke_load_fixture(h, cli)
			if !made {
				fmt.eprintln("emaki: out of memory")
				file_state_destroy(&h.fs)
				return false
			}
			text = fixture
		}
	}
	if cli.mode == .Edit && cli.path != "" {
		data, ferr := file_open(&h.fs, cli.path, h.allocator)
		if ferr != .None {
			fmt.eprintfln("emaki: %s: %s", cli.path, file_error_text(ferr))
			return false
		}
		loaded = data
		text = string(loaded)
	}
	eerr := editor.engine_init(&h.eng, text, cfg, h.allocator)
	defer delete(loaded, h.allocator)
	when EMAKI_SMOKE {
		if fixture != "" {delete(fixture, h.allocator)}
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
		activate  = !smoke_mode(h),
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
	when EMAKI_SMOKE {
		if smoke_mode(h) && !smoke_verdict(h, result) {
			status = 1
		}
	}
	if h.leaked {
		// Pending completion blocks still reference the slots. Release nothing they use.
		return 1
	}

	when EMAKI_SMOKE {smoke_destroy(h)}
	editor.engine_destroy(&h.eng)
	if h.path != "" {
		delete(h.path, h.allocator)
		h.path = ""
	}
	file_state_destroy(&h.fs)
	return status
}

// Recognize the retired switch names only to preserve the diagnostic precedence
// for malformed invocations. A name after -- remains a path.
retired_smoke_switch :: proc(a: string) -> bool {
	if !strings.has_prefix(a, "--") {return false}
	name := a[2:]
	return name == "smoke" || name == "smoke-vim" || name == "smoke-hop"
}

smoke_argument_error :: proc() -> string {
	when EMAKI_SMOKE {
		return "--smoke takes no other arguments"
	} else {
		return "unknown switch"
	}
}

when EMAKI_SMOKE {
	// lifetime: parse_cli owns cli and its arguments for this call.
	parse_smoke_flag :: proc(cli: ^Cli, a: string) -> bool {
		if !retired_smoke_switch(a) {return false}
		cli.mode = .Smoke
		cli.ok = true
		cli.smoke_vim = a == "--smoke-vim"
		cli.smoke_hop = a == "--smoke-hop"
		cli.vim = cli.smoke_vim
		return true
	}

	// lifetime: the loaded Host owns the allocator. The caller owns the returned fixture.
	smoke_load_fixture :: proc(h: ^Host, cli: Cli) -> (string, bool) {
		if cli.smoke_hop {return hop_smoke_fixture(h.allocator)}
		return smoke_fixture(h.allocator)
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
}
