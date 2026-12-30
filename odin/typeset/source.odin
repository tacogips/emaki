#+private
package typeset

// The Typst input. The host's markup is handed to the compiler unchanged below a
// two line header that follows the page rule of the frozen Rust version. What the
// document may reach is decided by the confinement, not here.

import "base:runtime"
import "core:unicode/utf8"
import m "../markup"

HEADER_LINES :: 2
MAX_BRACKET_DEPTH :: 64

// Where the trimmed markup starts in the request body.
Trim :: struct {
	lines:   int, // line breaks before it
	columns: int, // bytes of white space before it on its line
}

Typst_Input :: struct {
	source:  []u8, // owned by the allocator of typst_input
	layout:  Layout,
	trim:    Trim,
	math:    bool, // the markup is wrapped in `$ … $`
}

body_trim :: proc "contextless" (body: string) -> (t: Trim) {
	for i in 0 ..< len(body) {
		c := body[i]
		if c == '\n' {
			t.lines += 1
			t.columns = 0
		} else if c == ' ' || c == '\t' || c == '\r' {
			t.columns += 1
		} else {
			break
		}
	}
	return
}

// The bracket depth that the Rust version bounded before it parsed.
brackets_ok :: proc "contextless" (s: string) -> (ok: bool, at: int) {
	depth := 0
	for i in 0 ..< len(s) {
		switch s[i] {
		case '(', '[', '{':
			depth += 1
			if depth > MAX_BRACKET_DEPTH {
				return false, i
			}
		case ')', ']', '}':
			depth = max(depth - 1, 0)
		}
	}
	return true, 0
}

// 1-based line and column, in characters, of the byte at `at`.
body_place :: proc "contextless" (body: string, at: int) -> (line, column: int) {
	line, column = 1, 1
	for i := 0; i < min(at, len(body)); i += 1 {
		c := body[i]
		if c == '\n' {
			line += 1
			column = 1
		} else if c & 0xC0 != 0x80 {
			column += 1
		}
	}
	return
}

// The place in the request body of a compiler position, 0 0 when it lies in the header.
map_place :: proc "contextless" (input_math: bool, trim: Trim, line, column: int) -> (int, int) {
	l := line - HEADER_LINES
	if l < 1 || column < 0 {
		return 0, 0
	}
	c := column
	if l == 1 {
		if input_math {
			c = max(c - 2, 0)
		}
		c += trim.columns
	}
	return l + trim.lines, c + 1
}

@(private = "file")
has_prefix :: proc "contextless" (s, p: string) -> bool {
	return len(s) >= len(p) && s[:len(p)] == p
}

@(private = "file")
has_suffix :: proc "contextless" (s, p: string) -> bool {
	return len(s) >= len(p) && s[len(s) - len(p):] == p
}

@(private = "file")
contains_byte :: proc "contextless" (s: string, c: u8) -> bool {
	for i in 0 ..< len(s) {
		if s[i] == c {
			return true
		}
	}
	return false
}

// A fragment that starts with an absolute drawing is cropped to it.
@(private = "file")
is_drawing :: proc "contextless" (markup: string) -> bool {
	if contains_byte(markup, '%') {
		return false
	}
	for p in ([?]string{"#rect(", "#square(", "#circle(", "#ellipse(", "#line(", "#polygon("}) {
		if has_prefix(markup, p) {
			return true
		}
	}
	return false
}

// Builds the compiler input for a Typst request. body is the request body as the
// host gave it. A refusal is recorded in detail.
typst_input :: proc(
	syntax: m.Syntax,
	body: string,
	a: runtime.Allocator,
	detail: ^Detail,
) -> (
	out: Typst_Input,
	fail: Fail,
) {
	if !utf8.valid_string(body) {
		detail_refuse(detail, .Bad_Text)
		return {}, .Reject
	}
	trimmed := trim_ws(body)
	if len(trimmed) == 0 {
		detail_refuse(detail, .Empty)
		return {}, .Reject
	}
	if ok, at := brackets_ok(body); !ok {
		line, column := body_place(body, at)
		detail_refuse(detail, .Too_Deep, line, column)
		return {}, .Reject
	}
	math := syntax == .Typst_Math
	open, close := "", ""
	if math {
		open, close = "$ ", " $"
	}
	lines := 1
	for i in 0 ..< len(trimmed) {
		if trimmed[i] == '\n' {
			lines += 1
		}
	}
	size := len(open) + len(trimmed) + len(close)
	fixed_height := use_fixed_height(u64(size), u64(lines))
	auto_width := math || (has_prefix(trimmed, "$ ") && has_suffix(trimmed, " $")) ||
	              (syntax == .Typst_Fragment && is_drawing(trimmed))

	parts := [?]string {
		"#set page(width: ",
		"auto" if auto_width else "480pt",
		", height: ",
		"720pt" if fixed_height else "auto",
		", margin: 14pt)\n#set text(size: 14pt)\n",
		open,
		trimmed,
		close,
	}
	total := 0
	for p in parts {
		total += len(p)
	}
	source, err := make([]u8, total, a)
	if err != nil {
		return {}, .Oom
	}
	n := 0
	for p in parts {
		n += copy(source[n:], p)
	}
	out.source = source
	out.layout = Layout{width_fixed = !auto_width, height_fixed = fixed_height, width_pt = FIXED_WIDTH_PT, height_pt = FIXED_HEIGHT_PT}
	out.trim = body_trim(body)
	out.math = math
	return out, .None
}
