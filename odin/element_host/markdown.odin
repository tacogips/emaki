package element_host

// markdown.odin: whole-line `![[target.pdf...]]` directives become rich block anchors.
//
// Lines are scanned LF-inclusive with CRLF kept as a unit. Outside fences only the
// space/tab-trimmed content is inspected. A directive line becomes one U+FFFC placeholder
// (three bytes) registered through rich.append_element as a Custom block of kind "pdf-page"
// or "pdf-book"; everything else is copied byte for byte, including original line endings.

import "base:runtime"
import "core:unicode/utf8"
import "../document"
import dv "../document_view"
import "../page"
import "../rich"

PDF_PAGE_KIND :: "pdf-page"
PDF_BOOK_KIND :: "pdf-book"

@(private)
rich_error :: proc(e: rich.Error) -> Error {
	#partial switch e {
	case .None:
		return .None
	case .Id_Exhausted, .Overflow:
		return .Overflow
	case .Out_Of_Memory:
		return .Out_Of_Memory
	}
	return .Invalid
}

@(private)
flush :: proc(buf: ^rich.Text_Buffer, s: string) -> Error {
	if len(s) == 0 {
		return .None
	}
	return rich_error(rich.buffer_append(buf, s))
}

@(private)
trim_ht ::proc(s: string) -> string {
	lo, hi := 0, len(s)
	for lo < hi && (s[lo] == ' ' || s[lo] == '\t') {
		lo += 1
	}
	for hi > lo && (s[hi - 1] == ' ' || s[hi - 1] == '\t') {
		hi -= 1
	}
	return s[lo:hi]
}

// leading run of one fence character
@(private)
fence_run :: proc(s: string) -> (ch: u8, n: int) {
	if len(s) == 0 || (s[0] != '`' && s[0] != '~') {
		return 0, 0
	}
	ch = s[0]
	for n < len(s) && s[n] == ch {
		n += 1
	}
	return ch, n
}

@(private)
contains_byte :: proc(s: string, b: u8) -> bool {
	for i in 0 ..< len(s) {
		if s[i] == b {
			return true
		}
	}
	return false
}

@(private)
has_pdf_suffix :: proc(target: string) -> bool {
	base := target
	for i in 0 ..< len(target) {
		if target[i] == '#' {
			base = target[:i]
			break
		}
	}
	if len(base) < 4 {
		return false
	}
	tail := base[len(base) - 4:]
	return tail[0] == '.' && (tail[1] | 0x20) == 'p' && (tail[2] | 0x20) == 'd' && (tail[3] | 0x20) == 'f'
}

// directive_target extracts the target of a whole-line `![[target]]`.
@(private)
directive_target :: proc(t: string) -> (target: string, ok: bool) {
	if len(t) < 6 || t[:3] != "![[" || t[len(t) - 2:] != "]]" {
		return "", false
	}
	target = t[3:len(t) - 2]
	if len(target) == 0 {
		return "", false
	}
	for i in 0 ..< len(target) {
		switch target[i] {
		case '[', ']', 0, '\r':
			return "", false
		}
	}
	if !has_pdf_suffix(target) {
		return "", false
	}
	return target, true
}

// classify tries the page grammar then the book grammar, falling through only on grammar
// failure. A resource failure aborts.
@(private)
classify :: proc(target: string, allocator: runtime.Allocator) -> (kind: page.Embed_Kind, matched: bool, err: Error) {
	for k in ([2]page.Embed_Kind{.Pdf_Page, .Pdf_Book}) {
		spec, serr, res := page.pdf_embed_spec_parse(k, target, allocator)
		if res != .None {
			return k, false, resource_error(res)
		}
		if serr == .None {
			page.pdf_embed_spec_destroy(&spec)
			return k, true, .None
		}
	}
	return .Pdf_Page, false, .None
}

// markdown_init converts input into owned text plus a rich store. On any failure everything
// is released and out stays zero.
markdown_init :: proc(out: ^Markdown, input: string, allocator: runtime.Allocator) -> Error {
	if out == nil {
		return .Invalid
	}
	if out.ready {
		return .In_Use
	}
	if allocator.procedure == nil || !utf8.valid_string(input) {
		return .Invalid
	}
	if uint(len(input)) > document.MAX_TEXT_LEN {
		return .Overflow
	}
	buf: rich.Text_Buffer
	store: rich.Rich_Store
	if e := rich.buffer_init(&buf, "", allocator); e != .None {
		return rich_error(e)
	}
	rich.store_init(&store, allocator)
	ok := false
	defer if !ok {
		rich.store_destroy(&store)
		rich.buffer_destroy(&buf)
	}

	pos, lit := 0, 0
	in_fence := false
	fence_ch: u8
	fence_len := 0
	for pos < len(input) {
		end := pos
		for end < len(input) && input[end] != '\n' {
			end += 1
		}
		next := min(end + 1, len(input))
		content_end := end
		if end < len(input) && content_end > pos && input[content_end - 1] == '\r' {
			content_end -= 1
		}
		trimmed := trim_ht(input[pos:content_end])
		if in_fence {
			ch, n := fence_run(trimmed)
			if n >= fence_len && n > 0 && ch == fence_ch && len(trimmed) == n {
				in_fence = false
			}
		} else {
			ch, n := fence_run(trimmed)
			if n >= 3 && (ch == '~' || !contains_byte(trimmed[n:], '`')) {
				in_fence = true
				fence_ch = ch
				fence_len = n
			} else if target, is_dir := directive_target(trimmed); is_dir {
				kind, matched, cerr := classify(target, allocator)
				if cerr != .None {
					return cerr
				}
				if matched {
					if ferr := flush(&buf, input[lit:pos]); ferr != .None {
						return ferr
					}
					name := PDF_PAGE_KIND if kind == .Pdf_Page else PDF_BOOK_KIND
					height: f32 = 420 if kind == .Pdf_Page else 480
					_, aerr := rich.append_element(&store, &buf, .Block, rich.Custom{name, target}, rich.Element_Metrics{600, height, height})
					if aerr != .None {
						return rich_error(aerr)
					}
					lit = content_end
				}
			}
		}
		pos = next
	}
	if ferr := flush(&buf, input[lit:]); ferr != .None {
		return ferr
	}
	out.buffer = buf
	out.store = store
	out.allocator = allocator
	out.ready = true
	ok = true
	return .None
}

// markdown_source borrows text and store until markdown_destroy. Plain input yields a text
// source, converted input a rich source. Nil or unready owners yield the nil union.
markdown_source :: proc(m: ^Markdown) -> dv.Source {
	if m == nil || !m.ready {
		return nil
	}
	text := rich.buffer_text(&m.buffer)
	if len(rich.elements(&m.store)) == 0 {
		return dv.Text_Source{text = text, language = .Markdown}
	}
	return dv.Rich_Source{text = text, store = &m.store}
}

// markdown_elements borrows the anchored elements for reporting and layout.
markdown_elements :: proc(m: ^Markdown) -> []rich.Rich_Element {
	if m == nil || !m.ready {
		return nil
	}
	return rich.elements(&m.store)
}

markdown_destroy :: proc(m: ^Markdown) {
	if m == nil || !m.ready {
		return
	}
	rich.store_destroy(&m.store)
	rich.buffer_destroy(&m.buffer)
	m^ = {}
}
