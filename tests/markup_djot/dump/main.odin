// Test-only dumper. Prints the production projection of each case in the
// record format of the Rust reference generator. See
// odin/markup/djot-differential.md.
package main

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import markup "emaki:markup"

die :: proc(why: string, id := "") -> ! {
	fmt.eprintfln("dump: %s %s", why, id)
	os.exit(1)
}

nibble :: proc(c: u8) -> u8 {
	switch c {
	case '0' ..= '9':
		return c - '0'
	case 'a' ..= 'f':
		return c - 'a' + 10
	}
	die("bad hex")
}

unhex :: proc(s: string) -> string {
	if s == "-" {
		return ""
	}
	buf := make([]u8, len(s) / 2, context.temp_allocator)
	for i in 0 ..< len(buf) {
		buf[i] = nibble(s[2 * i]) << 4 | nibble(s[2 * i + 1])
	}
	return string(buf)
}

hex :: proc(s: string) -> string {
	if len(s) == 0 {
		return "-"
	}
	b := strings.builder_make(context.temp_allocator)
	for i in 0 ..< len(s) {
		fmt.sbprintf(&b, "%02x", s[i])
	}
	return strings.to_string(b)
}

Piece :: struct {
	text:   string,
	style:  markup.Style,
	linked: bool,
	href:   string,
}

KINDS := [markup.Kind]string {
	.Heading   = "heading",
	.Paragraph = "paragraph",
	.Quote     = "quote",
	.List_Item = "list",
	.Code      = "code",
	.Rule      = "rule",
	.Image     = "image",
	.Typeset   = "typeset",
}

SYNTAXES := [markup.Syntax]string {
	.Typst          = "typst",
	.Typst_Fragment = "typst_fragment",
	.Typst_Math     = "typst_math",
	.Latex          = "latex",
	.Latex_Math     = "latex_math",
}

// The fallback of a Typeset block is projected out of the comparison, so it is
// checked here against the request and the authored source bytes.
check_fallback :: proc(id, source: string, b: markup.Block, r: markup.Request) {
	want := strings.trim(r.text, " \t\r\n")
	if want == "" {
		// A quoted blank region keeps its own cooked construct.
		if strings.trim(b.text, " \t\r\n") == "" {
			die("blank fallback lost its construct", id)
		}
		if b.quote_depth == 0 && b.text != source[r.at.bytes.lo:r.at.bytes.hi] {
			die("blank fallback differs from source", id)
		}
	} else if b.text != want {
		die("fallback differs from the trimmed body", id)
	}
	if len(b.runs) != 1 || b.runs[0].style != {.Code} || b.runs[0].request != -1 || b.runs[0].linked {
		die("fallback run attributes", id)
	}
}

// The text of an inline math run is replaced by a token in the record, so it
// is checked here against the authored source bytes.
check_inline_math :: proc(id, source, text: string, style: markup.Style, r: markup.Request) {
	body := source[r.body.lo:r.body.hi]
	want := strings.trim(body, " \t\r\n")
	if want == "" {
		want = source[r.at.bytes.lo:r.at.bytes.hi]
	}
	if text != want {
		die("inline math fallback differs from source", id)
	}
	if .Code not_in style || r.text != body {
		die("inline math attributes", id)
	}
}

dump :: proc(id, source: string, d: ^markup.Document) {
	requests := markup.requests(d)
	bodies := make([dynamic]string, context.temp_allocator)
	blocks := markup.blocks(d)
	fmt.printfln("blocks %d", len(blocks))
	for b, i in blocks {
		fmt.printfln("block.%d.kind %s", i, KINDS[b.kind])
		fmt.printfln("block.%d.line %d", i, b.at.line)
		#partial switch b.kind {
		case .Heading:
			fmt.printfln("block.%d.level %d", i, b.level)
		case .List_Item:
			fmt.printfln("block.%d.marker %s", i, hex(b.marker))
			fmt.printfln("block.%d.depth %d", i, b.depth)
		case .Image:
			fmt.printfln("block.%d.src %s", i, hex(b.target))
		case .Typeset:
			check_fallback(id, source, b, requests[b.request])
			continue
		}
		merged := make([dynamic]Piece, context.temp_allocator)
		at := 0
		for r in b.runs {
			if r.text.lo != at || r.text.hi <= r.text.lo {
				die("runs do not partition the block text", id)
			}
			at = r.text.hi
			// Rust has no other flags; they are tested by tests/djot_constructs.
			style := r.style & {.Bold, .Italic, .Strike, .Code}
			piece := Piece{b.text[r.text.lo:r.text.hi], style, r.linked, r.href}
			if r.request >= 0 {
				if requests[r.request].placement != .Inline {
					die("run owns a request that is not inline", id)
				}
				check_inline_math(id, source, piece.text, r.style, requests[r.request])
				token := fmt.tprintf("\ue000%d\ue001", len(bodies))
				if strings.contains(source, token) {
					die("token collides with the input", id)
				}
				append(&bodies, source[requests[r.request].body.lo:requests[r.request].body.hi])
				piece.text = token
			}
			n := len(merged)
			if n > 0 && merged[n - 1].style == piece.style && merged[n - 1].linked == piece.linked && merged[n - 1].href == piece.href {
				merged[n - 1].text = strings.concatenate({merged[n - 1].text, piece.text}, context.temp_allocator)
			} else {
				append(&merged, piece)
			}
		}
		if at != len(b.text) {
			die("runs do not cover the block text", id)
		}
		text := strings.builder_make(context.temp_allocator)
		for piece in merged {
			strings.write_string(&text, piece.text)
		}
		fmt.printfln("block.%d.text %s", i, hex(strings.to_string(text)))
		fmt.printfln("block.%d.runs %d", i, len(merged))
		lo := 0
		for piece, k in merged {
			style := strings.builder_make(context.temp_allocator)
			if .Bold in piece.style {strings.write_byte(&style, 'b')}
			if .Italic in piece.style {strings.write_byte(&style, 'i')}
			if .Strike in piece.style {strings.write_byte(&style, 's')}
			if .Code in piece.style {strings.write_byte(&style, 'c')}
			if strings.builder_len(style) == 0 {strings.write_byte(&style, '-')}
			href := "-"
			if piece.linked {
				href = piece.href == "" ? "+" : fmt.tprintf("+%s", hex(piece.href))
			}
			fmt.printfln("block.%d.run.%d.span %d..%d", i, k, lo, lo + len(piece.text))
			fmt.printfln("block.%d.run.%d.style %s", i, k, strings.to_string(style))
			fmt.printfln("block.%d.run.%d.href %s", i, k, href)
			lo += len(piece.text)
		}
	}
	targets := markup.image_targets(d)
	fmt.printfln("targets %d", len(targets))
	for target, i in targets {
		fmt.printfln("target.%d %s", i, hex(target))
	}
	fmt.printfln("math %d", len(bodies))
	for body, i in bodies {
		fmt.printfln("math.%d %s", i, hex(body))
	}
	calls := 0
	for r in requests {
		if r.placement != .Inline {
			calls += 1
		}
	}
	fmt.printfln("calls %d", calls)
	i := 0
	for r in requests {
		if r.placement == .Inline {
			continue
		}
		fmt.printfln("call.%d.syntax %s", i, SYNTAXES[r.syntax])
		fmt.printfln("call.%d.line %d", i, r.at.line)
		fmt.printfln("call.%d.body %s", i, hex(r.text))
		i += 1
	}
}

main :: proc() {
	if len(os.args) != 2 {
		die("usage: dump CASES")
	}
	data, err := os.read_entire_file_from_path(os.args[1], context.allocator)
	if err != nil {
		die("cannot read the cases")
	}
	defer delete(data)

	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	alloc := mem.tracking_allocator(&track)

	text := string(data)
	for line in strings.split_lines_iterator(&text) {
		fields := strings.fields(line, context.temp_allocator)
		if len(fields) != 4 || fields[0] != "case" {
			die("malformed case line")
		}
		id := fields[1]
		source := unhex(fields[3])
		doc, perr := markup.parse(source, alloc)
		if perr != .None {
			die("parse error", id)
		}
		fmt.printfln("case %s", id)
		fmt.printfln("source %s", fields[3])
		dump(id, source, &doc)
		fmt.println("end")
		markup.destroy(&doc)
		free_all(context.temp_allocator)
	}
	leaks := len(track.allocation_map)
	bads := len(track.bad_free_array)
	mem.tracking_allocator_destroy(&track)
	fmt.printfln("# leaks=%d bad_frees=%d", leaks, bads)
	if leaks != 0 || bads != 0 {
		os.exit(1)
	}
}
