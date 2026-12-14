package main

// Real Odin replay of odin/rich_commands/commands.qnt ITF traces.
//
// Each trace runs against a fresh rich_commands.Rich_Commands. Only the decoded
// action fields (op and its inputs) reach the controller, through its public
// procedures. Every observable is derived from controller queries (text,
// selection, marked range, spans, blocks, elements, history depths, revision)
// and compared with the expected state after initialization and after every
// step; nothing in the expected state is ever copied into the implementation.
//
// Observables the controller does not expose (the raw composition bytes, the
// per-entry kinds of its stacks) are compared through what the queries do
// expose: the marked UTF-16 range after flooring and clamping, and the length
// and Text count of each rich stack.
//
// Memory: values decoded for a step live in the driver's per-step arena. The
// controller and everything it owns use context.allocator, which `run_cli`
// wraps in a tracking allocator.

import "core:fmt"
import "core:mem"
import "core:os"
import rc ".."
import rich "../../rich"
import document "../../document"
import q "../../../vendor/raven/quint-odin"

// ---------------------------------------------------------------------------
// Token tables (must mirror the header of commands.qnt)

TOKEN_STR := [5]string{"a", "日", "😀", "\n", rich.PLACEHOLDER}
TOKEN_BYTES := [5]int{1, 3, 4, 1, 3}
INIT_TEXTS := [6][]int{{}, {0}, {1, 2}, {2, 0, 3}, {1, 3, 2, 0}, {0, 2, 0}}
LINES :: 6
MAX_SELECT_BYTES :: 22
MAX_UNITS :: 12

// ---------------------------------------------------------------------------
// Typed action and expected state, decoded by hand (reviewed adapters)

Action :: struct {
	op:                string,
	tok, p, qv, rv, sv: int,
	b1, b2:            bool,
}

Expected :: struct {
	op:                                string,
	tok, p, qv, rv, sv:                int,
	b1, b2, res:                       bool,
	text:                              []int,
	sa, sh:                            int,
	mp:                                bool,
	mf, mt, muf, mut:                  int,
	sp, an:                            []int, // flattened rows
	nid:                               int,
	blk:                               []int,
	rev:                               int,
	cu_len, cr_len:                    int,
	ru_len, ru_text, rr_len, rr_text:  int,
}

VARS := []string {
	"op", "tok", "p", "q", "r", "s", "b1", "b2", "res",
	"text", "sa", "sh", "mp", "mf", "mt", "muf", "mut",
	"sp", "an", "nid", "blk", "rev", "cu", "cr", "ru", "rr", "ctr",
}

decode_ints :: proc(v: q.Value, a: mem.Allocator) -> (out: []int, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	out = q.alloc_slice(int, len(list), a) or_return
	for item, i in list {
		out[i] = q.expect_int(item, int) or_return
	}
	return out, nil
}

// Flattens a list of records into rows of the named int fields.
decode_rows :: proc(v: q.Value, fields: []string, a: mem.Allocator) -> (out: []int, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	out = q.alloc_slice(int, len(list) * len(fields), a) or_return
	for item, i in list {
		row := q.expect_record(item) or_return
		for name, j in fields {
			out[i * len(fields) + j] = q.expect_int(q.field_value(row, name), int) or_return
		}
	}
	return out, nil
}

// Counts of a rich stack: length and entries of kind 0 (Text).
decode_kinds :: proc(v: q.Value) -> (total, texts: int, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	for item in list {
		row := q.expect_record(item) or_return
		kind := q.expect_int(q.field_value(row, "kind"), int) or_return
		total += 1
		if kind == 0 {
			texts += 1
		}
	}
	return total, texts, nil
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.tok = q.expect_int(q.field_value(row, "tok"), int) or_return
	r.p = q.expect_int(q.field_value(row, "p"), int) or_return
	r.qv = q.expect_int(q.field_value(row, "q"), int) or_return
	r.rv = q.expect_int(q.field_value(row, "r"), int) or_return
	r.sv = q.expect_int(q.field_value(row, "s"), int) or_return
	r.b1 = q.expect_bool(q.field_value(row, "b1")) or_return
	r.b2 = q.expect_bool(q.field_value(row, "b2")) or_return
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.tok = q.expect_int(q.field_value(row, "tok"), int) or_return
	r.p = q.expect_int(q.field_value(row, "p"), int) or_return
	r.qv = q.expect_int(q.field_value(row, "q"), int) or_return
	r.rv = q.expect_int(q.field_value(row, "r"), int) or_return
	r.sv = q.expect_int(q.field_value(row, "s"), int) or_return
	r.b1 = q.expect_bool(q.field_value(row, "b1")) or_return
	r.b2 = q.expect_bool(q.field_value(row, "b2")) or_return
	r.res = q.expect_bool(q.field_value(row, "res")) or_return
	r.text = decode_ints(q.field_value(row, "text"), a) or_return
	r.sa = q.expect_int(q.field_value(row, "sa"), int) or_return
	r.sh = q.expect_int(q.field_value(row, "sh"), int) or_return
	r.mp = q.expect_bool(q.field_value(row, "mp")) or_return
	r.mf = q.expect_int(q.field_value(row, "mf"), int) or_return
	r.mt = q.expect_int(q.field_value(row, "mt"), int) or_return
	r.muf = q.expect_int(q.field_value(row, "muf"), int) or_return
	r.mut = q.expect_int(q.field_value(row, "mut"), int) or_return
	r.sp = decode_rows(q.field_value(row, "sp"), []string{"f", "t", "b"}, a) or_return
	r.an = decode_rows(q.field_value(row, "an"), []string{"id", "pos"}, a) or_return
	r.nid = q.expect_int(q.field_value(row, "nid"), int) or_return
	r.blk = decode_ints(q.field_value(row, "blk"), a) or_return
	r.rev = q.expect_int(q.field_value(row, "rev"), int) or_return
	cu := q.expect_list(q.field_value(row, "cu")) or_return
	cr := q.expect_list(q.field_value(row, "cr")) or_return
	r.cu_len, r.cr_len = len(cu), len(cr)
	r.ru_len, r.ru_text = decode_kinds(q.field_value(row, "ru")) or_return
	r.rr_len, r.rr_text = decode_kinds(q.field_value(row, "rr")) or_return
	return r, nil
}

// ---------------------------------------------------------------------------
// Coverage of successful changes by kind, reported at exit

Coverage :: struct {
	inits, edit, format, mark, commit, undo, redo, stale_redo, steps: int,
}

@(thread_local)
coverage: Coverage

// ---------------------------------------------------------------------------
// Implementation state

State :: struct {
	c:     rc.Rich_Commands,
	ready: bool,
	op:    string, // static name of the last applied action
	act:   Action,
	res:   bool,
}

static_op :: proc(name: string) -> (string, bool) {
	switch name {
	case "select":
		return "select", true
	case "insert":
		return "insert", true
	case "image":
		return "image", true
	case "bold":
		return "bold", true
	case "align":
		return "align", true
	case "mark":
		return "mark", true
	case "commit":
		return "commit", true
	case "unmark":
		return "unmark", true
	case "undo":
		return "undo", true
	case "redo":
		return "redo", true
	}
	return "", false
}

token_of :: proc(r: rune) -> int {
	switch r {
	case 'a':
		return 0
	case '日':
		return 1
	case '😀':
		return 2
	case '\n':
		return 3
	case rich.OBJECT_REPLACEMENT_CHAR:
		return 4
	}
	return -1
}

// Tokens of the actual text; an unknown scalar becomes -1 and never matches.
tokens_of :: proc(value: string, allocator: mem.Allocator) -> [dynamic]int {
	out := make([dynamic]int, 0, len(value), allocator)
	for r in value {
		append(&out, token_of(r))
	}
	return out
}

// Token index of a byte offset, or -1 when it is not a boundary of the tokens.
index_of_byte :: proc(tokens: []int, b: uint) -> int {
	at := uint(0)
	for i in 0 ..< len(tokens) {
		if at == b {
			return i
		}
		if tokens[i] < 0 {
			return -1
		}
		at += uint(TOKEN_BYTES[tokens[i]])
	}
	return len(tokens) if at == b else -1
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	if a.op != "init" || a.p < 0 || a.p >= len(INIT_TEXTS) {
		return false
	}
	if a.tok != 0 || a.qv != 0 || a.rv != 0 || a.sv != 0 || a.b1 || a.b2 {
		return false
	}
	builder := make([dynamic]u8, 0, 16, context.temp_allocator)
	for tok in INIT_TEXTS[a.p] {
		append(&builder, ..transmute([]u8)TOKEN_STR[tok])
	}
	if rc.init(&s.c, string(builder[:]), nil, context.allocator) != .None {
		return false
	}
	s.ready = true
	s.op = "init"
	s.act = a
	s.res = false
	coverage.inits += 1
	return true
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	if !s.ready {
		return false
	}
	name, known := static_op(a.op)
	if !known {
		return false
	}
	c := &s.c
	applied := false
	err := rc.Error.None
	switch name {
	case "select":
		if a.p < 0 || a.p > MAX_SELECT_BYTES || a.qv < 0 || a.qv > MAX_SELECT_BYTES {
			return false
		}
		rc.set_selection(c, document.Selection{uint(a.p), uint(a.qv)})
		applied = true
	case "insert":
		if a.tok < -1 || a.tok > 3 {
			return false
		}
		value := "" if a.tok < 0 else TOKEN_STR[a.tok]
		applied, err = rc.insert(c, value)
	case "image":
		applied, err = rc.insert_element(c, rich.Image{"i", "a"})
	case "bold":
		applied, err = rc.toggle_style(c, .Bold)
	case "align":
		if a.rv < 0 || a.rv > 3 {
			return false
		}
		applied, err = rc.set_block_align(c, rich.Block_Align(a.rv))
	case "mark", "commit":
		if a.tok < -1 || a.tok > 3 || a.p < 0 || a.p > MAX_UNITS || a.qv < 0 || a.qv > MAX_UNITS {
			return false
		}
		if a.rv < 0 || a.rv > 3 || a.sv < 0 || a.sv > 3 {
			return false
		}
		target := rc.Optional_Range{}
		if a.b1 {
			target = rc.Optional_Range{true, rc.UTF16_Range{uint(a.p), uint(a.qv)}}
		}
		relative := rc.Optional_Range{}
		if a.b2 {
			relative = rc.Optional_Range{true, rc.UTF16_Range{uint(a.rv), uint(a.sv)}}
		}
		value := "" if a.tok < 0 else TOKEN_STR[a.tok]
		mode := rc.IME_Mode.Commit if name == "commit" else rc.IME_Mode.Mark
		applied, err = rc.replace_ime(c, target, value, mode, relative)
	case "unmark":
		rc.unmark_text(c)
		applied = true
	case "undo":
		applied, err = rc.undo(c)
	case "redo":
		applied, err = rc.redo(c)
	}
	if err != .None {
		return false // an unexpected failure is a replay failure, not a recorded result
	}
	s.op = name
	s.act = a
	s.res = applied
	coverage.steps += 1
	if applied {
		switch name {
		case "insert", "image":
			coverage.edit += 1
		case "mark":
			coverage.edit += 1
			coverage.mark += 1
		case "commit":
			coverage.edit += 1
			coverage.commit += 1
		case "bold", "align":
			coverage.format += 1
		case "undo":
			coverage.undo += 1
		case "redo":
			coverage.redo += 1
		case "select", "unmark":
		}
	}
	h := rc.history(c)
	if h.core_redo > uint(h.redo_text) {
		coverage.stale_redo += 1 // core redo outlives rich redo: the histories diverged
	}
	return true
}

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	c := &s.c
	ok := true
	a := s.act
	ok = q.check_field(diffs, "op", e.op, s.op) && ok
	ok = q.check_field(diffs, "tok", e.tok, a.tok) && ok
	ok = q.check_field(diffs, "p", e.p, a.p) && ok
	ok = q.check_field(diffs, "q", e.qv, a.qv) && ok
	ok = q.check_field(diffs, "r", e.rv, a.rv) && ok
	ok = q.check_field(diffs, "s", e.sv, a.sv) && ok
	ok = q.check_field(diffs, "b1", e.b1, a.b1) && ok
	ok = q.check_field(diffs, "b2", e.b2, a.b2) && ok
	ok = q.check_field(diffs, "res", e.res, s.res) && ok

	tokens := tokens_of(rc.text(c), context.temp_allocator)
	ok = q.check_list(diffs, "text", e.text, tokens[:]) && ok
	sel := rc.selection(c)
	ok = q.check_field(diffs, "sa", e.sa, index_of_byte(tokens[:], sel.anchor)) && ok
	ok = q.check_field(diffs, "sh", e.sh, index_of_byte(tokens[:], sel.head)) && ok

	marked := rc.marked_text_range(c)
	ok = q.check_field(diffs, "mp", e.mp, marked.present) && ok
	ok = q.check_field(diffs, "muf", e.muf, int(marked.value.from) if marked.present else 0) && ok
	ok = q.check_field(diffs, "mut", e.mut, int(marked.value.to) if marked.present else 0) && ok

	rows := make([dynamic]int, 0, 16, context.temp_allocator)
	for row in rc.spans(c) {
		bold := 0
		if row.bold.present {
			bold = 1 if row.bold.value else 2
		}
		// A row with any other attribute or an inclusive end never matches the model.
		other := row.inclusive || row.italic.present || row.underline.present || row.strike.present
		other = other || row.font_size.present || row.color.present || row.highlight.present
		append(&rows, int(row.from), int(row.to), bold if !other else 9)
	}
	ok = q.check_list(diffs, "sp", e.sp, rows[:]) && ok
	clear(&rows)
	for item in rc.elements(c) {
		append(&rows, int(item.id), int(item.pos))
	}
	ok = q.check_list(diffs, "an", e.an, rows[:]) && ok
	ok = q.check_field(diffs, "nid", e.nid, int(rc.next_id(c))) && ok
	clear(&rows)
	for line in 0 ..< LINES {
		append(&rows, int(rc.block(c, uint(line)).align))
	}
	ok = q.check_list(diffs, "blk", e.blk, rows[:]) && ok
	ok = q.check_field(diffs, "rev", e.rev, int(rc.revision(c))) && ok

	h := rc.history(c)
	ok = q.check_field(diffs, "cu", e.cu_len, int(h.core_undo)) && ok
	ok = q.check_field(diffs, "cr", e.cr_len, int(h.core_redo)) && ok
	ok = q.check_field(diffs, "ru", e.ru_len, h.undo) && ok
	ok = q.check_field(diffs, "ru_text", e.ru_text, h.undo_text) && ok
	ok = q.check_field(diffs, "rr", e.rr_len, h.redo) && ok
	ok = q.check_field(diffs, "rr_text", e.rr_text, h.redo_text) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(s: ^State) {
	if s.ready {
		rc.destroy(&s.c)
	}
	s^ = {}
}

// Random runs (many traces) must exercise every kind of successful change and
// a reachable divergence between core and rich redo.
coverage_ok :: proc(cv: Coverage) -> bool {
	return cv.edit > 0 && cv.format > 0 && cv.mark > 0 && cv.commit > 0 && cv.undo > 0 && cv.redo > 0 && cv.stale_redo > 0
}

REQUIRE_COVERAGE_AT :: 20 // traces

main :: proc() {
	driver := q.Driver(State, Expected, Action) {
		name            = "rich_commands",
		decode_action   = decode_action,
		decode_expected = decode_expected,
		apply_init      = apply_init,
		apply_step      = apply_step,
		compare         = compare,
		action_name     = action_name,
		cleanup         = cleanup,
	}
	code := q.run_cli(driver)
	fmt.printfln(
		"coverage: traces=%d steps=%d edit=%d format=%d mark=%d commit=%d undo=%d redo=%d stale_core_redo=%d",
		coverage.inits,
		coverage.steps,
		coverage.edit,
		coverage.format,
		coverage.mark,
		coverage.commit,
		coverage.undo,
		coverage.redo,
		coverage.stale_redo,
	)
	if code == 0 && coverage.inits >= REQUIRE_COVERAGE_AT && !coverage_ok(coverage) {
		fmt.eprintln("coverage: a random run left a kind of change or the redo divergence unexercised")
		code = 1
	}
	os.exit(code)
}
