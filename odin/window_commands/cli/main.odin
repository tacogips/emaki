#+build darwin
package main

// window-commands [--read-only] [--] PATH
//
// A JSONL stdin driver over one real headless window host. Each input line is one JSON
// command run through wc.execute (the window menu runs the bridge itself, and both reconcile
// through win.host_publish); each reply is one compact JSON
// object on stdout, flushed before the next line is read. The document is only ever read: the
// driver never enters window.run, never starts Metal, never saves, never rewrites PATH and
// creates no files. Editable mode changes the in-memory session only.
//
// Exit status: 0 at EOF, 1 for startup, stream or fatal host failure, 2 for usage.

import "core:c"
import "core:fmt"
import "core:os"
import "core:sys/posix"
import wc ".."
import win "../../diagram_window"

foreign import libc "system:System"

@(default_calling_convention = "c")
foreign libc {
	@(link_name = "read")
	sys_read :: proc(fd: c.int, buf: rawptr, n: c.size_t) -> c.ssize_t ---
	@(link_name = "write")
	sys_write :: proc(fd: c.int, buf: rawptr, n: c.size_t) -> c.ssize_t ---
	@(link_name = "signal")
	sys_signal :: proc(sig: c.int, handler: rawptr) -> rawptr ---
}

SIGPIPE :: c.int(13)
STDIN :: c.int(0)
STDOUT :: c.int(1)
MAX_LINE_BYTES :: 1 << 26 // 64 MiB of pending input without a terminator

USAGE :: "usage: window-commands [--read-only] [--] PATH"

write_all :: proc(fd: c.int, data: []u8) -> bool {
	rest := data
	for len(rest) > 0 {
		n := sys_write(fd, raw_data(rest), c.size_t(len(rest)))
		if n < 0 && posix.errno() == .EINTR {
			continue
		}
		if n <= 0 {
			return false
		}
		rest = rest[int(n):]
	}
	return true
}

// Executes one line and flushes its response. False means the output failed: the command has
// already run and is never replayed.
respond :: proc(h: ^win.Host, raw: []u8) -> bool {
	line := wc.trim_line(raw)
	resp, owned := wc.process_line(h, line, context.allocator)
	defer if owned {delete(resp)}
	out := make([]u8, len(resp) + 1)
	if out == nil {
		// Without memory for one buffer, write the pieces separately.
		return write_all(STDOUT, transmute([]u8)resp) && write_all(STDOUT, []u8{'\n'})
	}
	defer delete(out)
	copy(out, transmute([]u8)resp)
	out[len(resp)] = '\n'
	return write_all(STDOUT, out)
}

serve :: proc(h: ^win.Host) -> int {
	lines: wc.Lines
	defer wc.lines_destroy(&lines)
	chunk := make([]u8, 1 << 16)
	defer delete(chunk)
	if chunk == nil {
		fmt.eprintln("window-commands: out of memory")
		return 1
	}
	for {
		n := sys_read(STDIN, raw_data(chunk), c.size_t(len(chunk)))
		if n < 0 && posix.errno() == .EINTR {
			continue
		}
		if n < 0 {
			fmt.eprintln("window-commands: cannot read stdin")
			return 1
		}
		if n == 0 {
			break
		}
		if !wc.lines_push(&lines, chunk[:int(n)]) {
			fmt.eprintln("window-commands: out of memory")
			return 1
		}
		for {
			line := wc.lines_next(&lines) or_break
			if !respond(h, line) {
				fmt.eprintln("window-commands: cannot write stdout")
				return 1
			}
			if wc.host_fatal(h) {
				fmt.eprintln("window-commands: the window host stopped")
				return 1
			}
		}
		if wc.lines_compact(&lines) > MAX_LINE_BYTES {
			fmt.eprintln("window-commands: input line too long")
			return 1
		}
	}
	if rest := wc.lines_rest(&lines); len(rest) > 0 { // a final unterminated line
		if !respond(h, rest) {
			fmt.eprintln("window-commands: cannot write stdout")
			return 1
		}
		if wc.host_fatal(h) {
			fmt.eprintln("window-commands: the window host stopped")
			return 1
		}
	}
	return 0
}

run :: proc(args: []string) -> int {
	operands := args[1:] if len(args) > 0 else args
	opts, aerr := wc.parse_args(operands)
	if aerr != .None {
		fmt.eprintfln("window-commands: %v\n%s", aerr, USAGE)
		return 2
	}
	_ = sys_signal(SIGPIPE, rawptr(uintptr(1))) // SIG_IGN: a closed pipe is a write error
	h, herr := win.host_make(opts.read_only)
	if herr != nil {
		fmt.eprintln("window-commands: out of memory")
		return 1
	}
	defer win.host_free(h)
	if !start(h, opts.path) {
		return 1
	}
	return serve(h)
}

// Opens the document into a fresh host and reports why it cannot serve.
start :: proc(h: ^win.Host, path: string) -> bool {
	if !win.host_open_path(h, path) {
		fmt.eprintfln("window-commands: %s", win.diag_text(h))
		return false
	}
	win.host_resize(nil, h, win.HEADLESS_METRICS)
	if wc.host_fatal(h) {
		fmt.eprintln("window-commands: the window host did not start")
		return false
	}
	return true
}

main :: proc() {
	os.exit(run(os.args))
}
