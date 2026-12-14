package main

// Real Odin replay of odin/rich_codec/codec.qnt ITF traces.
//
// Each step decodes only the action inputs (op, src, inj) and runs the actual
// package on them: decode of a named source (valid, invalid or with the first
// allocation failing), encode of the held envelope, restore into a rich store,
// and destruction of either owner. Actual results are observed from the
// library and compared with the model's expected record; nothing expected is
// ever copied into the implementation.
//
// Observation never trusts a model value: the held document id is found by
// re-encoding view(doc) and matching it to the canonical text of document 1 or
// 2, and the held snapshot id by matching json(enc) the same way (-1 when the
// text matches neither). A failed decode or encode must also leave the
// destination's memory image byte for byte unchanged (transactional rule).
//
// Ownership: the State owns the Doc_Envelope, the Encoded snapshot and the
// failing allocator state; trace values borrowed from the driver's per-step
// arena are never retained. cleanup releases everything. Sampled coverage
// only: not a proof and not Rust parity.

import "base:runtime"
import "core:mem"
import "core:os"
import rc ".."
import q "../../../vendor/raven/quint-odin"
import rich "../../rich"

MIN_TEXT :: `{"format":"emaki-doc-v1","docFormat":"rich","language":null,"text":"","spans":[],"blocks":[],"elements":[],"canvases":[]}`
ONE_TEXT :: `{"format":"emaki-doc-v1","docFormat":"rich","language":"rust","text":"hi","spans":[],"blocks":[],"elements":[],"canvases":[]}`
UNKNOWN_TEXT :: `{"zz":[1,2.5e3,null,{"a":"b"}],"format":"emaki-doc-v1","docFormat":"rich","language":null,"text":"","spans":[],"blocks":[],"elements":[],"canvases":[]}`
SHAPE_TEXT :: `{"fill":null,"id":3,"kind":{"a":{"x":1,"y":2},"b":{"x":3,"y":4},"kind":"rect"},"stroke":{"a":1,"b":0.5,"g":0.5,"r":0.5},"strokeWidth":2.5}`
DUP_TEXT :: `{"format":"emaki-doc-v1","docFormat":"rich","language":null,"text":"","spans":[],"blocks":[],"elements":[],"canvases":[{"camera":{"panX":0,"panY":0,"zoom":1},"id":1,"shapes":[` + SHAPE_TEXT + `,` + SHAPE_TEXT + `],"title":"t"}]}`

Row :: struct {
	op:   string,
	src:  string,
	inj:  bool,
	err:  string,
	doc:  int,
	enc:  int,
	pdoc: int,
	penc: int,
}

Action :: Row
Expected :: Row

VARS := []string{"op", "src", "inj", "err", "doc", "enc", "pdoc", "penc"}

decode_row :: proc(row: q.Record, a: mem.Allocator) -> (r: Row, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.src = q.expect_string(q.field_value(row, "src")) or_return
	r.inj = q.expect_bool(q.field_value(row, "inj")) or_return
	r.err = q.expect_string(q.field_value(row, "err")) or_return
	r.doc = q.expect_int(q.field_value(row, "doc"), int) or_return
	r.enc = q.expect_int(q.field_value(row, "enc"), int) or_return
	r.pdoc = q.expect_int(q.field_value(row, "pdoc"), int) or_return
	r.penc = q.expect_int(q.field_value(row, "penc"), int) or_return
	return r, nil
}

// ---------------------------------------------------------------------------
// Failing allocator: the ordinal-th allocation after arming returns an error.

Fail_State :: struct {
	backing: runtime.Allocator,
	count:   int,
	fail_at: int, // 0 = never fail
}

fail_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	runtime.Allocator_Error,
) {
	fs := (^Fail_State)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		fs.count += 1
		if fs.fail_at != 0 && fs.count == fs.fail_at {
			return nil, .Out_Of_Memory
		}
	}
	return fs.backing.procedure(fs.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

// ---------------------------------------------------------------------------
// Replay state

State :: struct {
	doc:       rc.Doc_Envelope,
	enc:       rc.Encoded,
	fs:        ^Fail_State, // stable address for the allocator data pointer
	op:        string, // static literal
	src:       string, // static literal
	inj:       bool,
	err:       string, // static literal
	pdoc:      int,
	penc:      int,
	untouched: bool, // a failed operation left the destination image unchanged
}

allocator_of :: proc(s: ^State) -> runtime.Allocator {
	if s.fs == nil {
		s.fs = new(Fail_State)
		s.fs.backing = context.allocator
	}
	return runtime.Allocator{fail_proc, s.fs}
}

same_image :: proc(a, b: ^$T) -> bool {
	return mem.compare(mem.ptr_to_bytes(a), mem.ptr_to_bytes(b)) == 0
}

classify :: proc(text: string) -> int {
	if text == MIN_TEXT {
		return 1
	}
	if text == ONE_TEXT {
		return 2
	}
	return -1
}

// Document id observed by re-encoding the held view.
doc_id :: proc(s: ^State) -> int {
	if !s.doc.ready {
		return 0
	}
	e: rc.Encoded
	defer rc.encoded_destroy(&e)
	if rc.encode(&e, rc.view(&s.doc)).code != .None {
		return -1
	}
	return classify(rc.json(&e))
}

enc_id :: proc(s: ^State) -> int {
	if !s.enc.ready {
		return 0
	}
	return classify(rc.json(&s.enc))
}

source_bytes :: proc(name: string) -> (text: string, ok: bool) {
	switch name {
	case "min":
		return MIN_TEXT, true
	case "one":
		return ONE_TEXT, true
	case "min_unknown":
		return UNKNOWN_TEXT, true
	case "syntax":
		return `{"format":`, true
	case "schema":
		return `[]`, true
	case "utf8":
		return "[\"\xff\"]", true
	case "dup":
		return DUP_TEXT, true
	case "deep":
		b := make([]u8, 200, context.temp_allocator)
		for i in 0 ..< len(b) {
			b[i] = '['
		}
		return string(b), true
	}
	return "", false
}

error_tag :: proc(code: rc.Error) -> string {
	switch code {
	case .None:
		return "None"
	case .Syntax:
		return "Syntax"
	case .Schema:
		return "Schema"
	case .Invalid_Utf8:
		return "Invalid_Utf8"
	case .Invalid_Data:
		return "Invalid_Data"
	case .Limit_Exceeded:
		return "Limit_Exceeded"
	case .Overflow:
		return "Overflow"
	case .Out_Of_Memory:
		return "Out_Of_Memory"
	}
	return "?"
}

release :: proc(s: ^State) {
	rc.destroy(&s.doc)
	rc.encoded_destroy(&s.enc)
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	if a.op != "init" {
		return false
	}
	release(s)
	allocator_of(s) // ensure the failing allocator state exists
	s.fs.fail_at = 0
	s.op = "init"
	s.src = ""
	s.inj = false
	s.err = "None"
	s.pdoc = 0
	s.penc = 0
	s.untouched = true
	return true
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	alloc := allocator_of(s)
	s.pdoc = doc_id(s)
	s.penc = enc_id(s)
	s.inj = a.inj
	s.err = "None"
	s.untouched = true
	s.src = ""
	switch a.op {
	case "decode":
		text, known := source_bytes(a.src)
		if !known {
			return false
		}
		s.op = "decode"
		s.src = static_name(a.src)
		before := s.doc
		if a.inj {
			s.fs.fail_at = s.fs.count + 1
		}
		err := rc.decode(&s.doc, text, alloc)
		s.fs.fail_at = 0
		s.err = error_tag(err.code)
		if err.code != .None {
			s.untouched = same_image(&before, &s.doc)
		}
		return true
	case "encode":
		s.op = "encode"
		before := s.enc
		if a.inj {
			s.fs.fail_at = s.fs.count + 1
		}
		err := rc.encode(&s.enc, rc.view(&s.doc), alloc)
		s.fs.fail_at = 0
		s.err = error_tag(err.code)
		if err.code != .None {
			s.untouched = same_image(&before, &s.enc)
		}
		return true
	case "restore":
		s.op = "restore"
		store: rich.Rich_Store
		rich.store_init(&store)
		defer rich.store_destroy(&store)
		code := rc.restore_store(&store, &s.doc)
		s.err = "None" if code == .None else "Invalid_Data"
		return true
	case "destroy_doc":
		s.op = "destroy_doc"
		rc.destroy(&s.doc)
		return true
	case "destroy_enc":
		s.op = "destroy_enc"
		rc.encoded_destroy(&s.enc)
		return true
	}
	return false
}

// Map a trace string to a static literal so the State never borrows from the
// driver's per-step arena.
static_name :: proc(name: string) -> string {
	switch name {
	case "min":
		return "min"
	case "one":
		return "one"
	case "min_unknown":
		return "min_unknown"
	case "syntax":
		return "syntax"
	case "schema":
		return "schema"
	case "utf8":
		return "utf8"
	case "dup":
		return "dup"
	case "deep":
		return "deep"
	}
	return ""
}

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	ok = q.check_field(diffs, "op", e.op, s.op) && ok
	ok = q.check_field(diffs, "src", e.src, s.src) && ok
	ok = q.check_field(diffs, "inj", e.inj, s.inj) && ok
	ok = q.check_field(diffs, "err", e.err, s.err) && ok
	ok = q.check_field(diffs, "doc", e.doc, doc_id(s)) && ok
	ok = q.check_field(diffs, "enc", e.enc, enc_id(s)) && ok
	ok = q.check_field(diffs, "pdoc", e.pdoc, s.pdoc) && ok
	ok = q.check_field(diffs, "penc", e.penc, s.penc) && ok
	// Independent evidence: failed operations did not touch the destination.
	ok = q.check_field(diffs, "actual.untouched_on_failure", true, s.untouched) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(s: ^State) {
	release(s)
	if s.fs != nil {
		free(s.fs)
		s.fs = nil
	}
}

main :: proc() {
	driver := q.Driver(State, Expected, Action) {
		name            = "emaki_rich_codec",
		decode_action   = decode_row,
		decode_expected = decode_row,
		apply_init      = apply_init,
		apply_step      = apply_step,
		compare         = compare,
		action_name     = action_name,
		cleanup         = cleanup,
	}
	os.exit(q.run_cli(driver))
}
