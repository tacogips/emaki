package main

// Real Odin replay of odin/format/format.qnt ITF traces against the public
// emaki_format package.
//
// Inputs only: the decoded action fields (op, in_lang, in_checked, in_text,
// in_fail) drive real calls. "format" formats the decoded bytes. "reformat"
// ignores the decoded text and formats the bytes the real retained Output holds,
// borrowed directly (no copy), so a failed or successful call proves the old
// owner stays readable until it is replaced. "release" calls output_destroy.
// in_fail makes the first allocation or resize of the call fail through a
// wrapping allocator. Nothing in the expected state is ever copied into the
// actual observation.
//
// Observables compared at init and after every action: op and every recorded
// input, the retained bytes (held) and whether the owner is allocated (owned),
// the bytes the call produced (ref; empty on error), the status and offset of
// the last call, and the witnesses of the state before the action (pre_held,
// pre_status, pre_offset), all taken from the real package. held_lang and
// held_stable are model bookkeeping: they are decoded and shape-checked but not
// observable in the implementation.
//
// A deliberate mismatch is available at compile time:
//   odin build odin/format/replay -define:MUTANT=byte|offset|owner
// and must make the replay fail (see implementation.md).
//
// Memory: values decoded for a step live in the driver's per-step arena. All
// persistent state uses context.allocator, which run_cli wraps in a tracking
// allocator. cleanup releases every owner on every exit path.

import "base:runtime"
import "core:os"
import format ".."
import highlight "../../highlight"
import q "../../../vendor/raven/quint-odin"

MUTANT :: #config(MUTANT, "")

Action :: struct {
	op:      string,
	lang:    string,
	checked: bool,
	text:    []int,
	fail:    bool,
}

Expected :: struct {
	op:          string,
	in_lang:     string,
	in_checked:  bool,
	in_text:     []int,
	in_fail:     bool,
	held:        []int,
	owned:       bool,
	ref:         []int,
	status:      string,
	offset:      int,
	held_lang:   string,
	held_stable: bool,
	pre_held:    []int,
	pre_status:  string,
	pre_offset:  int,
}

VARS := []string {
	"op",
	"in_lang",
	"in_checked",
	"in_text",
	"in_fail",
	"held",
	"owned",
	"ref",
	"status",
	"offset",
	"held_lang",
	"held_stable",
	"pre_held",
	"pre_status",
	"pre_offset",
}

// ---------------------------------------------------------------------------
// Decoding (reviewed adapters)

decode_int_list :: proc(v: q.Value, a: runtime.Allocator) -> (out: []int, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	out = q.alloc_slice(int, len(list), a) or_return
	for item, i in list {
		out[i] = q.expect_int(item, int) or_return
	}
	return out, nil
}

// Only the action inputs are read here.
decode_action :: proc(row: q.Record, a: runtime.Allocator) -> (r: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.lang = q.expect_string(q.field_value(row, "in_lang")) or_return
	r.checked = q.expect_bool(q.field_value(row, "in_checked")) or_return
	r.text = decode_int_list(q.field_value(row, "in_text"), a) or_return
	r.fail = q.expect_bool(q.field_value(row, "in_fail")) or_return
	return r, nil
}

decode_expected :: proc(row: q.Record, a: runtime.Allocator) -> (r: Expected, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.in_lang = q.expect_string(q.field_value(row, "in_lang")) or_return
	r.in_checked = q.expect_bool(q.field_value(row, "in_checked")) or_return
	r.in_text = decode_int_list(q.field_value(row, "in_text"), a) or_return
	r.in_fail = q.expect_bool(q.field_value(row, "in_fail")) or_return
	r.held = decode_int_list(q.field_value(row, "held"), a) or_return
	r.owned = q.expect_bool(q.field_value(row, "owned")) or_return
	r.ref = decode_int_list(q.field_value(row, "ref"), a) or_return
	r.status = q.expect_string(q.field_value(row, "status")) or_return
	r.offset = q.expect_int(q.field_value(row, "offset"), int) or_return
	r.held_lang = q.expect_string(q.field_value(row, "held_lang")) or_return
	r.held_stable = q.expect_bool(q.field_value(row, "held_stable")) or_return
	r.pre_held = decode_int_list(q.field_value(row, "pre_held"), a) or_return
	r.pre_status = q.expect_string(q.field_value(row, "pre_status")) or_return
	r.pre_offset = q.expect_int(q.field_value(row, "pre_offset"), int) or_return
	return r, nil
}

// ---------------------------------------------------------------------------
// Failure injection: fails the allocation or resize with ordinal fail_at.

Fail_Alloc :: struct {
	calls:   int,
	fail_at: int, // -1 never
	backing: runtime.Allocator,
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
	fa := (^Fail_Alloc)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		ordinal := fa.calls
		fa.calls += 1
		if ordinal == fa.fail_at {
			return nil, .Out_Of_Memory
		}
	}
	return fa.backing.procedure(fa.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

// ---------------------------------------------------------------------------
// Implementation state

State :: struct {
	ready:      bool,
	fa:         Fail_Alloc, // stable address: owners keep a pointer to it
	held:       format.Output,
	op:         string,
	in_lang:    string,
	in_checked: bool,
	in_text:    [dynamic]u8,
	in_fail:    bool,
	ref:        [dynamic]u8,
	status:     string,
	offset:     int,
	pre_held:   [dynamic]u8,
	pre_status: string,
	pre_offset: int,
}

LANG_NAMES := [5]string{"plain", "json", "rust", "typescript", "markdown"}
LANG_IDS := [5]highlight.Language_Id{.PlainText, .Json, .Rust, .TypeScript, .Markdown}

parse_lang :: proc(name: string) -> (lang: highlight.Language_Id, static_name: string, ok: bool) {
	for n, i in LANG_NAMES {
		if n == name {
			return LANG_IDS[i], LANG_NAMES[i], true
		}
	}
	return .PlainText, "", false
}

status_name :: proc(st: format.Status) -> string {
	switch st {
	case .None:
		return "none"
	case .Invalid_Json:
		return "invalid_json"
	case .Invalid_Utf8:
		return "invalid_utf8"
	case .Out_Of_Memory:
		return "out_of_memory"
	case .Overflow:
		return "overflow"
	}
	return "unknown"
}

// Bytes of a decoded list; false if any value is not a byte.
to_bytes :: proc(list: []int, allocator := context.allocator) -> (out: [dynamic]u8, ok: bool) {
	out = make([dynamic]u8, 0, len(list), allocator)
	for v in list {
		if v < 0 || v > 255 {
			delete(out)
			return nil, false
		}
		append(&out, u8(v))
	}
	return out, true
}

to_ints :: proc(b: []u8, allocator := context.temp_allocator) -> []int {
	out := make([]int, len(b), allocator)
	for v, i in b {
		out[i] = int(v)
	}
	return out
}

replace_bytes :: proc(dst: ^[dynamic]u8, src: []u8) -> bool {
	clear(dst)
	_, err := append(dst, ..src)
	return err == nil
}

record_pre :: proc(s: ^State) -> bool {
	s.pre_status = s.status
	s.pre_offset = s.offset
	return replace_bytes(&s.pre_held, format.output_bytes(&s.held))
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	if a.op != "init" || a.lang != "" || a.checked || len(a.text) != 0 || a.fail {
		return false
	}
	s.fa = Fail_Alloc {
		fail_at = -1,
		backing = context.allocator,
	}
	s.ready = true
	s.op = "init"
	s.in_lang = ""
	s.status = "none"
	s.pre_status = "none"
	return true
}

do_format :: proc(s: ^State, a: Action, reformat: bool) -> bool {
	lang, lang_name, lang_ok := parse_lang(a.lang)
	if !lang_ok {
		return false
	}
	text_copy: [dynamic]u8
	if !reformat {
		bytes, bytes_ok := to_bytes(a.text)
		if !bytes_ok {
			return false
		}
		text_copy = bytes
	}
	defer delete(text_copy)
	if !record_pre(s) {
		return false
	}

	// Reformat borrows the live retained bytes; format borrows the decoded copy.
	input: string
	if reformat {
		input = format.output_string(&s.held)
	} else {
		input = string(text_copy[:])
	}
	if !replace_bytes(&s.in_text, transmute([]u8)input) {
		return false
	}

	s.fa.calls = 0
	s.fa.fail_at = 0 if a.fail else -1
	allocator := runtime.Allocator {
		procedure = fail_proc,
		data      = &s.fa,
	}
	out: format.Output
	diag: format.Diagnostic
	if a.checked {
		out, diag = format.format_document_checked(lang, input, allocator)
	} else {
		out, diag = format.format_document(lang, input, allocator)
	}
	s.fa.fail_at = -1

	s.op = "reformat" if reformat else "format"
	s.in_lang = lang_name
	s.in_checked = a.checked
	s.in_fail = a.fail
	s.status = status_name(diag.status)
	s.offset = int(diag.offset)
	clear(&s.ref)
	if diag.status != .None {
		// An error exposes no output and leaves the previous owner untouched.
		format.output_destroy(&out)
		return true
	}
	if !replace_bytes(&s.ref, format.output_bytes(&out)) {
		format.output_destroy(&out)
		return false
	}
	old := s.held
	s.held = out
	format.output_destroy(&old) // released only after the replacement exists
	return true
}

do_release :: proc(s: ^State, a: Action) -> bool {
	if a.lang != "" || a.checked || len(a.text) != 0 || a.fail {
		return false
	}
	if !record_pre(s) {
		return false
	}
	format.output_destroy(&s.held)
	s.op = "release"
	s.in_lang = ""
	s.in_checked = false
	clear(&s.in_text)
	s.in_fail = false
	clear(&s.ref)
	return true
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	if !s.ready {
		return false
	}
	switch a.op {
	case "format":
		return do_format(s, a, false)
	case "reformat":
		return do_format(s, a, true)
	case "release":
		return do_release(s, a)
	}
	return false // unknown input (including a second "init")
}

// ---------------------------------------------------------------------------
// Comparison

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	ok = q.check_field(diffs, "op", e.op, s.op) && ok
	ok = q.check_field(diffs, "in_lang", e.in_lang, s.in_lang) && ok
	ok = q.check_field(diffs, "in_checked", e.in_checked, s.in_checked) && ok
	ok = q.check_list(diffs, "in_text", e.in_text, to_ints(s.in_text[:])) && ok
	ok = q.check_field(diffs, "in_fail", e.in_fail, s.in_fail) && ok

	held := to_ints(format.output_bytes(&s.held))
	owned := cap(s.held.data) > 0
	status := s.status
	offset := s.offset
	switch MUTANT {
	case "byte":
		if len(held) > 0 {
			held[0] += 1
		}
	case "offset":
		if status == "invalid_json" || status == "invalid_utf8" {
			offset += 1
		}
	case "owner":
		owned = !owned
	}
	ok = q.check_list(diffs, "held", e.held, held) && ok
	ok = q.check_field(diffs, "owned", e.owned, owned) && ok
	ok = q.check_list(diffs, "ref", e.ref, to_ints(s.ref[:])) && ok
	ok = q.check_field(diffs, "status", e.status, status) && ok
	ok = q.check_field(diffs, "offset", e.offset, offset) && ok
	ok = q.check_list(diffs, "pre_held", e.pre_held, to_ints(s.pre_held[:])) && ok
	ok = q.check_field(diffs, "pre_status", e.pre_status, s.pre_status) && ok
	ok = q.check_field(diffs, "pre_offset", e.pre_offset, s.pre_offset) && ok

	// Model bookkeeping: shape only. A nonempty retained owner has a language
	// and the model never records one for an empty owner after init or release.
	_, _, lang_known := parse_lang(e.held_lang)
	ok = q.check_field(diffs, "held_lang_known", true, e.held_lang == "" || lang_known) && ok

	// Runner-level checks, independent of the ITF state.
	ok = q.check_field(diffs, "owner_matches_bytes", true, owned == (len(held) > 0)) && ok
	in_range := s.offset >= 0 && (s.op == "release" || s.op == "init" || s.offset <= len(s.in_text))
	ok = q.check_field(diffs, "offset_in_range", true, in_range) && ok
	ok = q.check_field(diffs, "error_has_no_ref", true, s.status == "none" || len(s.ref) == 0) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(s: ^State) {
	format.output_destroy(&s.held)
	delete(s.in_text)
	delete(s.ref)
	delete(s.pre_held)
	s^ = {}
}

main :: proc() {
	driver := q.Driver(State, Expected, Action) {
		name            = "format_headless",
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
