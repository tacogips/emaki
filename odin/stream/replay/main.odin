package main

// Real Odin replay of odin/stream/stream.qnt ITF traces.
//
// Each trace runs against a fresh emaki_stream.Stream created with
// context.allocator (which run_cli wraps in a tracking allocator), outside the
// per-step decode arena. The only inputs are the decoded action fields (op and
// the `inp` record); the implementation result, the pre-state witness and the
// full post-state are all read back from the real Stream through its public
// queries and compared with the expected record. Nothing expected is ever
// copied into the implementation. Unknown operations and out-of-range catalog
// keys are rejected. The Stream is released on every exit path.
//
// Compared per step: op, every input field, the optional result (has_ret,
// ret, applied), and both `st` and `pre` completely: ordered entries (id,
// role, streaming, bytes), count, next_id, composer bytes, directed selection,
// optional navigation index, mode and Rust well-formedness.

import "core:fmt"
import "core:mem"
import "core:os"
import document "../../document"
import stream ".."
import q "../../../vendor/raven/quint-odin"

// Catalog; mirrors the table at the top of stream.qnt. The Quint model writes
// the bytes by hand, so a mistake on either side shows up as a composer or
// content mismatch.
TEXTS := [7]string{"", "a", "漢", "😀", "￼", "\x00", "ab"}

// ---------------------------------------------------------------------------
// Typed decoding (reviewed adapters)

In_Exp :: struct {
	ef:    uint,
	et:    uint,
	ins:   int,
	sa:    uint,
	sh:    uint,
	id:    u64,
	chunk: int,
	idx:   uint,
}

Entry_Exp :: struct {
	id:        u64,
	role:      int,
	content:   []int,
	streaming: bool,
}

St_Exp :: struct {
	entries: []Entry_Exp,
	next_id: u64,
	composer: []int,
	sel_a:   uint,
	sel_h:   uint,
	has_nav: bool,
	nav:     uint,
	mode:    int,
}

Res_Exp :: struct {
	has_ret: bool,
	ret:     u64,
	applied: bool,
}

Action :: struct {
	op:  string,
	inp: In_Exp,
}

Expected :: struct {
	op:  string,
	inp: In_Exp,
	st:  St_Exp,
	pre: St_Exp,
	res: Res_Exp,
}

VARS := []string{"op", "inp", "st", "pre", "res"}
IN_FIELDS := []string{"ef", "et", "ins", "sa", "sh", "id", "chunk", "idx"}
ENTRY_FIELDS := []string{"id", "role", "content", "streaming"}
ST_FIELDS := []string{"entries", "next_id", "composer", "sel_a", "sel_h", "has_nav", "nav", "mode"}
RES_FIELDS := []string{"has_ret", "ret", "applied"}

decode_int_list :: proc(v: q.Value, a: mem.Allocator) -> (out: []int, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	out = q.alloc_slice(int, len(list), a) or_return
	for item, i in list {
		out[i] = q.expect_int(item, int) or_return
	}
	return out, nil
}

decode_in :: proc(v: q.Value) -> (r: In_Exp, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, IN_FIELDS) or_return
	r.ef = q.expect_int(q.field_value(rec, "ef"), uint) or_return
	r.et = q.expect_int(q.field_value(rec, "et"), uint) or_return
	r.ins = q.expect_int(q.field_value(rec, "ins"), int) or_return
	r.sa = q.expect_int(q.field_value(rec, "sa"), uint) or_return
	r.sh = q.expect_int(q.field_value(rec, "sh"), uint) or_return
	r.id = q.expect_int(q.field_value(rec, "id"), u64) or_return
	r.chunk = q.expect_int(q.field_value(rec, "chunk"), int) or_return
	r.idx = q.expect_int(q.field_value(rec, "idx"), uint) or_return
	return r, nil
}

decode_res :: proc(v: q.Value) -> (r: Res_Exp, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, RES_FIELDS) or_return
	r.has_ret = q.expect_bool(q.field_value(rec, "has_ret")) or_return
	r.ret = q.expect_int(q.field_value(rec, "ret"), u64) or_return
	r.applied = q.expect_bool(q.field_value(rec, "applied")) or_return
	return r, nil
}

decode_st :: proc(v: q.Value, a: mem.Allocator) -> (r: St_Exp, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, ST_FIELDS) or_return
	list := q.expect_list(q.field_value(rec, "entries")) or_return
	r.entries = q.alloc_slice(Entry_Exp, len(list), a) or_return
	for item, i in list {
		er := q.expect_record(item) or_return
		q.require_exact_fields(er, ENTRY_FIELDS) or_return
		r.entries[i].id = q.expect_int(q.field_value(er, "id"), u64) or_return
		r.entries[i].role = q.expect_int(q.field_value(er, "role"), int) or_return
		r.entries[i].content = decode_int_list(q.field_value(er, "content"), a) or_return
		r.entries[i].streaming = q.expect_bool(q.field_value(er, "streaming")) or_return
	}
	r.next_id = q.expect_int(q.field_value(rec, "next_id"), u64) or_return
	r.composer = decode_int_list(q.field_value(rec, "composer"), a) or_return
	r.sel_a = q.expect_int(q.field_value(rec, "sel_a"), uint) or_return
	r.sel_h = q.expect_int(q.field_value(rec, "sel_h"), uint) or_return
	r.has_nav = q.expect_bool(q.field_value(rec, "has_nav")) or_return
	r.nav = q.expect_int(q.field_value(rec, "nav"), uint) or_return
	r.mode = q.expect_int(q.field_value(rec, "mode"), int) or_return
	return r, nil
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.inp = decode_in(q.field_value(row, "inp")) or_return
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.inp = decode_in(q.field_value(row, "inp")) or_return
	r.st = decode_st(q.field_value(row, "st"), a) or_return
	r.pre = decode_st(q.field_value(row, "pre"), a) or_return
	r.res = decode_res(q.field_value(row, "res")) or_return
	return r, nil
}

// ---------------------------------------------------------------------------
// Implementation state

Op :: enum u8 {
	Init,
	Edit,
	Submit,
	Start,
	Append,
	Finish,
	Nav,
}

op_name :: proc(o: Op) -> string {
	switch o {
	case .Init:
		return "init"
	case .Edit:
		return "edit"
	case .Submit:
		return "submit"
	case .Start:
		return "start"
	case .Append:
		return "append"
	case .Finish:
		return "finish"
	case .Nav:
		return "nav"
	}
	return "?"
}

State :: struct {
	s:       stream.Stream, // the real owner under test
	pre:     stream.Stream, // deep copy of `s` taken before the step
	ready:   bool,
	op:      Op,
	inp:     In_Exp, // the decoded inputs that were dispatched
	has_ret: bool,
	ret:     u64,
	applied: bool,
}

apply_init :: proc(st: ^State, a: Action) -> bool {
	if a.op != "init" {
		return false
	}
	stream.stream_init(&st.s, context.allocator)
	if stream.stream_clone(&st.pre, &st.s, context.allocator) != .None {
		stream.stream_destroy(&st.s)
		return false
	}
	st.ready = true
	st.op = .Init
	st.inp = {}
	return true
}

catalog_text :: proc(key: int) -> (string, bool) {
	if key < 0 || key >= len(TEXTS) {
		return "", false
	}
	return TEXTS[key], true
}

apply_step :: proc(st: ^State, a: Action) -> bool {
	if !st.ready {
		return false
	}
	// Pre-state witness from the implementation itself.
	stream.stream_destroy(&st.pre)
	if stream.stream_clone(&st.pre, &st.s, context.allocator) != .None {
		return false
	}
	st.inp = a.inp
	st.has_ret = false
	st.ret = 0
	st.applied = false
	err: stream.Error
	switch a.op {
	case "edit":
		text, ok := catalog_text(a.inp.ins)
		if !ok {
			return false
		}
		st.op = .Edit
		st.applied, err = stream.stream_edit_composer(
			&st.s,
			document.Edit{a.inp.ef, a.inp.et, text},
			document.Selection{a.inp.sa, a.inp.sh},
		)
	case "submit":
		st.op = .Submit
		st.ret, st.has_ret, err = stream.stream_submit_composer(&st.s)
		st.applied = st.has_ret
	case "start":
		st.op = .Start
		st.ret, err = stream.stream_start_stream(&st.s)
		st.has_ret = err == .None
		st.applied = st.has_ret
	case "append":
		text, ok := catalog_text(a.inp.chunk)
		if !ok {
			return false
		}
		st.op = .Append
		st.applied, err = stream.stream_append_by_id(&st.s, a.inp.id, text)
	case "finish":
		st.op = .Finish
		st.applied = stream.stream_finish_by_id(&st.s, a.inp.id)
	case "nav":
		st.op = .Nav
		st.applied = stream.stream_navigate_history(&st.s, a.inp.idx)
	case:
		return false // unknown input
	}
	return err == .None
}

bytes_as_ints :: proc(s: string) -> []int {
	out := make([]int, len(s), context.temp_allocator)
	for i in 0 ..< len(s) {
		out[i] = int(s[i])
	}
	return out
}

fname :: proc(pfx, f: string) -> string {
	return fmt.tprintf("%s.%s", pfx, f)
}

compare_state :: proc(diffs: ^[dynamic]q.Field_Diff, pfx: string, s: ^stream.Stream, e: St_Exp) -> bool {
	ok := true
	count := int(stream.stream_count(s))
	ok = q.check_field(diffs, fname(pfx, "count"), len(e.entries), count) && ok
	ok = q.check_field(diffs, fname(pfx, "next_id"), e.next_id, stream.stream_next_id(s)) && ok
	ok = q.check_list(diffs, fname(pfx, "composer"), e.composer, bytes_as_ints(stream.stream_composer(s))) && ok
	sel := stream.stream_selection(s)
	ok = q.check_field(diffs, fname(pfx, "sel_a"), e.sel_a, sel.anchor) && ok
	ok = q.check_field(diffs, fname(pfx, "sel_h"), e.sel_h, sel.head) && ok
	idx, has := stream.stream_nav_index(s)
	ok = q.check_field(diffs, fname(pfx, "has_nav"), e.has_nav, has) && ok
	ok = q.check_field(diffs, fname(pfx, "nav"), e.nav, idx) && ok
	ok = q.check_field(diffs, fname(pfx, "mode"), e.mode, int(stream.stream_mode(s))) && ok
	ok = q.check_field(diffs, fname(pfx, "well_formed"), true, stream.stream_is_well_formed(s)) && ok
	for i in 0 ..< min(len(e.entries), count) {
		v, vok := stream.stream_entry_at(s, uint(i))
		label := fmt.tprintf("%s.entries[%d]", pfx, i)
		ok = q.check_field(diffs, fname(label, "present"), true, vok) && ok
		ok = q.check_field(diffs, fname(label, "id"), e.entries[i].id, v.id) && ok
		ok = q.check_field(diffs, fname(label, "role"), e.entries[i].role, int(v.role)) && ok
		ok = q.check_field(diffs, fname(label, "streaming"), e.entries[i].streaming, v.streaming) && ok
		ok = q.check_list(diffs, fname(label, "content"), e.entries[i].content, bytes_as_ints(v.content)) && ok
	}
	_, past := stream.stream_entry_at(s, uint(len(e.entries)))
	ok = q.check_field(diffs, fname(pfx, "past_end"), false, past) && ok
	return ok
}

compare :: proc(st: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	ok = q.check_field(diffs, "op", e.op, op_name(st.op)) && ok
	ok = q.check_field(diffs, "inp.ef", e.inp.ef, st.inp.ef) && ok
	ok = q.check_field(diffs, "inp.et", e.inp.et, st.inp.et) && ok
	ok = q.check_field(diffs, "inp.ins", e.inp.ins, st.inp.ins) && ok
	ok = q.check_field(diffs, "inp.sa", e.inp.sa, st.inp.sa) && ok
	ok = q.check_field(diffs, "inp.sh", e.inp.sh, st.inp.sh) && ok
	ok = q.check_field(diffs, "inp.id", e.inp.id, st.inp.id) && ok
	ok = q.check_field(diffs, "inp.chunk", e.inp.chunk, st.inp.chunk) && ok
	ok = q.check_field(diffs, "inp.idx", e.inp.idx, st.inp.idx) && ok
	ok = compare_state(diffs, "st", &st.s, e.st) && ok
	ok = compare_state(diffs, "pre", &st.pre, e.pre) && ok
	ok = q.check_field(diffs, "res.has_ret", e.res.has_ret, st.has_ret) && ok
	ok = q.check_field(diffs, "res.ret", e.res.ret, st.ret) && ok
	ok = q.check_field(diffs, "res.applied", e.res.applied, st.applied) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(st: ^State) {
	if st.ready {
		stream.stream_destroy(&st.s)
		stream.stream_destroy(&st.pre)
	}
	st^ = {}
}

main :: proc() {
	driver := q.Driver(State, Expected, Action) {
		name            = "emaki_stream",
		decode_action   = decode_action,
		decode_expected = decode_expected,
		apply_init      = apply_init,
		apply_step      = apply_step,
		compare         = compare,
		action_name     = action_name,
		cleanup         = cleanup,
	}
	os.exit(q.run_cli(driver))
}
