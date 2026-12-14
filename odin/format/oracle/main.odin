#+build darwin
package main

// Format oracle for external differential consumers.
//
//   format-oracle MODE < input > output      MODE: plain json rust typescript markdown
//
// Reads binary stdin to EOF (NUL included), calls the public checked API and
// writes exactly the formatted bytes to stdout on success (no added newline).
// Exit 0: success, empty stderr.
// Exit 2: invalid JSON, or malformed UTF-8 in json mode; stderr is the decimal
//         byte offset and LF only, stdout is empty.
// Exit 1: usage, malformed UTF-8 in other modes, resource and I/O errors; a
//         one-line diagnostic on stderr. Nothing is written to stdout before
//         formatting has succeeded; a failed stdout write may follow a prefix.

import "core:c"
import "core:fmt"
import "core:os"
import "core:sys/posix"
import format ".."
import highlight "../../highlight"

foreign import libc "system:System"

@(default_calling_convention = "c")
foreign libc {
	@(link_name = "read")
	sys_read :: proc(fd: c.int, buf: rawptr, n: c.size_t) -> c.ssize_t ---
	@(link_name = "write")
	sys_write :: proc(fd: c.int, buf: rawptr, n: c.size_t) -> c.ssize_t ---
}

STDIN :: c.int(0)
STDOUT :: c.int(1)
STDERR :: c.int(2)

USAGE :: "usage: format-oracle plain|json|rust|typescript|markdown < input > output"

mode_language :: proc(arg: string) -> (lang: highlight.Language_Id, ok: bool) {
	switch arg {
	case "plain":
		return .PlainText, true
	case "json":
		return .Json, true
	case "rust":
		return .Rust, true
	case "typescript":
		return .TypeScript, true
	case "markdown":
		return .Markdown, true
	}
	return .PlainText, false
}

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

// Reads stdin to EOF into an owned buffer.
read_stdin :: proc() -> (data: [dynamic]u8, ok: bool) {
	chunk := make([]u8, 1 << 16)
	if chunk == nil {
		return nil, false
	}
	defer delete(chunk)
	for {
		n := sys_read(STDIN, raw_data(chunk), c.size_t(len(chunk)))
		if n < 0 && posix.errno() == .EINTR {
			continue
		}
		if n < 0 {
			delete(data)
			return nil, false
		}
		if n == 0 {
			return data, true
		}
		if _, err := append(&data, ..chunk[:int(n)]); err != nil {
			delete(data)
			return nil, false
		}
	}
}

fail :: proc(message: string) -> int {
	fmt.eprintln("format-oracle:", message)
	return 1
}

// Returns the process status so every deferred cleanup runs before exit.
run :: proc() -> int {
	if len(os.args) != 2 {
		return fail(USAGE)
	}
	lang, mode_ok := mode_language(os.args[1])
	if !mode_ok {
		return fail(USAGE)
	}
	input, read_ok := read_stdin()
	if !read_ok {
		return fail("cannot read stdin")
	}
	defer delete(input)

	out, diag := format.format_document_checked(lang, string(input[:]), context.allocator)
	defer format.output_destroy(&out)
	switch diag.status {
	case .None:
	case .Invalid_Json:
		fmt.eprintfln("%d", diag.offset)
		return 2
	case .Invalid_Utf8:
		if lang == .Json {
			fmt.eprintfln("%d", diag.offset)
			return 2
		}
		fmt.eprintfln("format-oracle: %s at byte %d", diag.message, diag.offset)
		return 1
	case .Overflow, .Out_Of_Memory:
		return fail(diag.message)
	}
	if !write_all(STDOUT, format.output_bytes(&out)) {
		return fail("cannot write stdout")
	}
	return 0
}

main :: proc() {
	os.exit(run())
}
