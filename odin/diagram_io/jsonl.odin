// jsonl.odin: JSONL persistence for the typed owned diagram document (Rust jsonl.rs).
//
//   parse_doc_jsonl(text, &result, allocator)    UTF-8 text  -> edit.Owned_Doc
//   serialize_doc_jsonl(&doc, &result, allocator) edit.Doc    -> owned canonical UTF-8 bytes
//
// Ownership. `text` and `doc` are borrowed only for the duration of the call; nothing retains a
// slice of them. A successful result owns its memory through `allocator`, which must stay valid
// until the matching *_destroy call. Results are move-only: pass them by pointer, destroy exactly
// the one that holds the data. Destroy is safe on a zero result and after a failure. A failed
// call leaves no document and no bytes, only a Jsonl_Error whose text the error itself owns.
//
// All scratch memory (decoded values, staging arrays, sort indices) is taken from `allocator` in
// call-local regions that are released on every exit path, so an allocation failure at any point
// is reported as Out_Of_Memory with nothing leaked.
//
// Rejection behaviour is that of the Rust oracle: the document header is typed at its own line,
// every other record after the whole text was scanned; syntax, non-object, missing kind and
// duplicate/missing header errors therefore precede an earlier record's schema error.
package emaki_diagram_io

import edit "../diagram_edit"
import "core:mem"
import "core:unicode/utf8"

Status :: enum u8 {
	Ok,
	Syntax, // not valid JSON (serde_json text and column)
	Record, // not an object, missing/invalid `k`, duplicate or missing document record
	Schema, // a record does not match the model (serde text)
	Invalid_Input, // invalid UTF-8 input; on save an unwritable document (bad opaque block, ...)
	Depth, // more than 127 nested JSON containers
	Capacity, // a size computation would overflow
	Out_Of_Memory,
}

// Mirrors Rust JsonlError. `line` is the one-based physical line, 0 when there is no source
// location. `field` is "k" or empty (`has_field` tells absence from an empty name).
Jsonl_Error :: struct {
	status:    Status,
	line:      int,
	has_field: bool,
	field:     string,
	message:   string,
	owned:     []byte, // allocation behind `message`; empty when the text is static
	allocator: mem.Allocator,
}

Parse_Result :: struct {
	ok:  bool,
	doc: edit.Owned_Doc, // zero unless ok
	err: Jsonl_Error, // zero when ok
}

Serialize_Result :: struct {
	ok:        bool,
	text:      string, // the complete document, LF terminated; a view of `buf`
	buf:       []byte,
	allocator: mem.Allocator,
	err:       Jsonl_Error,
}

fallback_text :: proc(status: Status) -> string {
	switch status {
	case .Ok:
		return ""
	case .Syntax:
		return "invalid JSON"
	case .Record:
		return "invalid record"
	case .Schema:
		return "record does not match the document model"
	case .Invalid_Input:
		return "invalid input"
	case .Depth:
		return "recursion limit exceeded"
	case .Capacity:
		return "capacity exceeded"
	case .Out_Of_Memory:
		return "out of memory"
	}
	return ""
}

// Static diagnostic: needs no allocation.
err_static :: proc(e: ^Jsonl_Error, status: Status, line: int, has_field: bool, message: string) {
	e^ = Jsonl_Error {
		status    = status,
		line      = line,
		has_field = has_field,
		message   = message,
	}
	if has_field {e.field = "k"}
}

// Diagnostic assembled from `parts` in memory owned by the error. If that allocation fails the
// error keeps a static category text instead; the status and line are unaffected.
err_build :: proc(e: ^Jsonl_Error, a: mem.Allocator, status: Status, line: int, has_field: bool, parts: ..string) {
	b := buf_make(a)
	for part in parts {
		buf_str(&b, part)
	}
	if b.fail != .None || b.n == 0 {
		buf_free(&b)
		err_static(e, status, line, has_field, fallback_text(status))
		return
	}
	e^ = Jsonl_Error {
		status    = status,
		line      = line,
		has_field = has_field,
		message   = buf_view(&b),
		owned     = b.data,
		allocator = a,
	}
	if has_field {e.field = "k"}
}

err_destroy :: proc(e: ^Jsonl_Error) {
	if len(e.owned) > 0 {mem.free_bytes(e.owned, e.allocator)}
	e^ = Jsonl_Error{}
}

parse_result_destroy :: proc(r: ^Parse_Result) {
	edit.doc_destroy(&r.doc)
	err_destroy(&r.err)
	r^ = Parse_Result{}
}

serialize_result_destroy :: proc(r: ^Serialize_Result) {
	if len(r.buf) > 0 {mem.free_bytes(r.buf, r.allocator)}
	err_destroy(&r.err)
	r^ = Serialize_Result{}
}

// ---------------------------------------------------------------------------------------
// Parsing
// ---------------------------------------------------------------------------------------

// Rust char::is_whitespace (Unicode White_Space).
is_unicode_ws :: proc(r: rune) -> bool {
	switch r {
	case 0x09 ..= 0x0D, 0x20, 0x85, 0xA0, 0x1680, 0x2000 ..= 0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000:
		return true
	}
	return false
}

is_blank :: proc(s: string) -> bool {
	for r in s {
		if !is_unicode_ws(r) {return false}
	}
	return true
}

// Line (one-based, counting LF) holding the first invalid UTF-8 sequence.
first_invalid_utf8 :: proc(s: string) -> (line: int, valid: bool) {
	i := 0
	ln := 1
	for i < len(s) {
		c := s[i]
		if c < 0x80 {
			if c == '\n' {ln += 1}
			i += 1
			continue
		}
		r, width := utf8.decode_rune_in_string(s[i:])
		if r == utf8.RUNE_ERROR && width <= 1 {return ln, false}
		i += width
	}
	return 0, true
}

fmt_uint :: proc(dst: []byte, u: u64) -> string {
	i := len(dst)
	x := u
	for {
		i -= 1
		dst[i] = byte('0' + x % 10)
		x /= 10
		if x == 0 {break}
	}
	return string(dst[i:])
}

Queued :: struct {
	line: int,
	kind: string,
	obj:  Value, // the record object without `k`
}

parse_fail_syntax :: proc(out: ^Parse_Result, a: mem.Allocator, p: ^Parser, line: int) {
	status := Status.Syntax
	#partial switch p.code {
	case .Recursion:
		status = .Depth
	case .Oom:
		err_static(&out.err, .Out_Of_Memory, 0, false, "out of memory")
		return
	}
	nb: [24]byte
	err_build(&out.err, a, status, line, false, syn_text(p.code), " at line 1 column ", fmt_uint(nb[:], u64(p.col)))
}

parse_fail_dec :: proc(out: ^Parse_Result, a: mem.Allocator, d: ^Dec, line: int) {
	#partial switch d.status {
	case .Out_Of_Memory:
		err_static(&out.err, .Out_Of_Memory, 0, false, "out of memory")
	case .Capacity:
		err_static(&out.err, .Capacity, line, false, "capacity exceeded")
	case:
		err_build(&out.err, a, d.status, line, false, d.msg)
	}
}

// Parses `text` (borrowed for the call) into a fresh owned document.
parse_doc_jsonl :: proc(text: string, out: ^Parse_Result, allocator: mem.Allocator) {
	out^ = Parse_Result{}
	scratch: edit.Region
	edit.region_init(&scratch, allocator)
	defer edit.region_free(&scratch)
	parse_into(text, out, allocator, edit.region_allocator(&scratch))
}

parse_into :: proc(text: string, out: ^Parse_Result, allocator, ra: mem.Allocator) {
	if bad_line, valid := first_invalid_utf8(text); !valid {
		err_static(&out.err, .Invalid_Input, bad_line, false, "input is not valid UTF-8")
		return
	}
	n := len(text)
	pos := 0
	line_no := 0
	have_doc := false
	queue := make([dynamic]Queued, 0, 0, ra)
	d := Dec {
		a = ra,
	}
	bld := build_make(ra)

	for pos < n {
		end := pos
		for end < n && text[end] != '\n' {end += 1}
		has_nl := end < n
		line := text[pos:end]
		if has_nl && len(line) > 0 && line[len(line) - 1] == '\r' {line = line[:len(line) - 1]}
		line_no += 1
		pos = has_nl ? end + 1 : n
		if is_blank(line) {continue}

		p := parser_make(line, ra)
		val, ok := parse_document(&p)
		if !ok {
			parse_fail_syntax(out, allocator, &p, line_no)
			return
		}
		if val.kind != .Object {
			err_static(&out.err, .Record, line_no, false, "record must be an object")
			return
		}
		kind: string
		kind_ok := false
		ki := find_member(val.members, "k")
		if ki >= 0 {
			if val.members[ki].val.kind == .String {
				kind = val.members[ki].val.s
				kind_ok = true
			}
			val.members = remove_member(val.members, ki)
		}
		if !kind_ok {
			err_static(&out.err, .Record, line_no, true, "missing or invalid record kind")
			return
		}
		if kind == "doc" {
			if have_doc {
				err_static(&out.err, .Record, line_no, true, "duplicate document record")
				return
			}
			if !dec_header(&d, val, &bld) {
				parse_fail_dec(out, allocator, &d, line_no)
				return
			}
			have_doc = true
		} else {
			if _, err := append(&queue, Queued{line_no, kind, val}); err != nil {
				err_static(&out.err, .Out_Of_Memory, 0, false, "out of memory")
				return
			}
		}
	}
	if !have_doc {
		err_static(&out.err, .Record, 0, true, "missing document record")
		return
	}

	for q in queue {
		good := true
		switch q.kind {
		case "style":
			sc: edit.Style_Class
			good = dec_style_class(&d, q.obj, &sc)
			if good {
				if _, err := append(&bld.styles, sc); err != nil {good = dec_oom(&d)}
			}
		case "scene":
			sc: edit.Scene
			good = dec_scene(&d, q.obj, &sc)
			if good {
				if _, err := append(&bld.scenes, sc); err != nil {good = dec_oom(&d)}
			}
		case "el":
			el: edit.Element
			good = dec_element(&d, q.obj, &el)
			if good {
				if _, err := append(&bld.elements, el); err != nil {good = dec_oom(&d)}
			}
		case "conn":
			cn: edit.Connector
			good = dec_connector(&d, q.obj, &cn)
			if good {
				if _, err := append(&bld.conns, cn); err != nil {good = dec_oom(&d)}
			}
		case:
			ur := edit.Unknown_Record {
				kind = q.kind,
			}
			good = dec_extra_map(&d, q.obj, &ur.data)
			if good {
				if _, err := append(&bld.unknown, ur); err != nil {good = dec_oom(&d)}
			}
		}
		if !good {
			parse_fail_dec(out, allocator, &d, q.line)
			return
		}
	}

	if len(bld.scenes) == 0 {
		if _, err := append(&bld.scenes, edit.Scene{id = "main", name = "Main"}); err != nil {
			err_static(&out.err, .Out_Of_Memory, 0, false, "out of memory")
			return
		}
	}
	default_scene := bld.scenes[0].id
	for i in 0 ..< len(bld.elements) {
		if bld.elements[i].scene == nil {bld.elements[i].scene = default_scene}
	}
	for i in 0 ..< len(bld.conns) {
		if bld.conns[i].scene == nil {bld.conns[i].scene = default_scene}
	}

	full := edit.Doc {
		v               = bld.v,
		id              = bld.id,
		title           = bld.title,
		libraries       = bld.libraries,
		styles          = bld.styles[:],
		scenes          = bld.scenes[:],
		elements        = bld.elements[:],
		connectors      = bld.conns[:],
		unknown_records = bld.unknown[:],
		extra           = bld.extra,
	}
	// One copy into memory owned by the result; nothing in it aliases `text` or the scratch.
	if !edit.doc_clone(&out.doc, &full, allocator) {
		err_static(&out.err, .Out_Of_Memory, 0, false, "out of memory")
		return
	}
	out.ok = true
}

// ---------------------------------------------------------------------------------------
// Serialization
// ---------------------------------------------------------------------------------------

// Canonical JSONL for a full document (borrowed for the call). On success `out.text` holds the
// complete bytes; on failure there are no bytes and `out.err` says why (an opaque block that is
// not exactly one JSON value, a missing endpoint, a string that is not UTF-8, resource limits).
serialize_doc_jsonl :: proc(doc: ^edit.Doc, out: ^Serialize_Result, allocator: mem.Allocator) {
	out^ = Serialize_Result{}
	if doc == nil {
		err_static(&out.err, .Invalid_Input, 0, false, "no document")
		return
	}
	w := Writer {
		a   = allocator,
		out = buf_make(allocator),
	}
	good := write_doc(&w, doc)
	if good && !w.failed && w.out.fail == .None {
		out.ok = true
		out.text = buf_view(&w.out)
		out.buf = w.out.data
		out.allocator = allocator
		return
	}
	if !w.failed {
		if w.out.fail != .None {
			w_check(&w, &w.out)
		} else {
			w_fail(&w, .Invalid_Input, "document could not be serialized")
		}
	}
	buf_free(&w.out)
	out.err = w.err
}
