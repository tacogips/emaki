package main

// Real Odin replay of odin/list_nav/list_nav.qnt ITF traces.
//
// Every trace runs against a fresh Host held by value, so nothing is allocated
// on the event path. Decoded inputs (op and arguments) drive the public
// list_nav procedures through the host sequence the model describes; the
// row's expected state and outputs are never copied into the implementation:
// the post-state, the pre-state witness and the key results are read back from
// the real values and compared field by field. Unknown ops, malformed rows,
// out-of-range or noncanonical inputs and a second init are rejected.
//
// Host sequence for a key (the replay is the host, the package the library):
//   list_key(key, modified, composing); Up and Down call step_index with the
//   visible count and update the selection only on success; Enter calls
//   activation_target_flags(query == shown && fresh, len(query) != 0, ...) on
//   the real query bytes and, whenever fresh, cross-checks the exact-byte
//   procedure activation_target on the same bytes.
//
// Witnesses are counted from the ACTUAL pre-state and results of each replayed
// step, never from the expected record, and printed on stdout after the run
// as `witness NAME COUNT` lines. The exit status is run_cli's: 1 on a
// divergence (with `<path> step <n> action <name> kind <KIND>` on stderr).

import "core:fmt"
import "core:mem"
import "core:os"
import ln ".."
import q "../../../vendor/raven/quint-odin"

// Query ids shared with list_nav.qnt. Distinct byte strings.
QUERY_TEXT := [6]string{"", "lean", "leans", "検索", "é", "é"}

// ---------------------------------------------------------------------------
// Typed decoding

In_Exp :: struct {
	q, n, i, key, mods: int,
}

St_Exp :: struct {
	query, shown:       int,
	fresh:              bool,
	visible, selected:  int,
	composing:          bool,
}

Out_Exp :: struct {
	cmd:  int,
	has:  bool,
	row:  int,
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
	res: Out_Exp,
}

VARS := []string{"op", "inp", "st", "pre", "res"}
IN_FIELDS := []string{"q", "n", "i", "key", "mods"}
ST_FIELDS := []string{"query", "shown", "fresh", "visible", "selected", "composing"}
OUT_FIELDS := []string{"cmd", "has", "row"}

ri :: proc(r: q.Record, name: string) -> (int, q.Decode_Error) {
	v, err := q.expect_int(q.field_value(r, name), int)
	return v, q.in_field(err, name)
}

rb :: proc(r: q.Record, name: string) -> (bool, q.Decode_Error) {
	v, err := q.expect_bool(q.field_value(r, name))
	return v, q.in_field(err, name)
}

decode_in :: proc(v: q.Value) -> (r: In_Exp, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, IN_FIELDS) or_return
	r.q = ri(rec, "q") or_return
	r.n = ri(rec, "n") or_return
	r.i = ri(rec, "i") or_return
	r.key = ri(rec, "key") or_return
	r.mods = ri(rec, "mods") or_return
	return r, nil
}

decode_st :: proc(v: q.Value) -> (r: St_Exp, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, ST_FIELDS) or_return
	r.query = ri(rec, "query") or_return
	r.shown = ri(rec, "shown") or_return
	r.fresh = rb(rec, "fresh") or_return
	r.visible = ri(rec, "visible") or_return
	r.selected = ri(rec, "selected") or_return
	r.composing = rb(rec, "composing") or_return
	return r, nil
}

decode_out :: proc(v: q.Value) -> (r: Out_Exp, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, OUT_FIELDS) or_return
	r.cmd = ri(rec, "cmd") or_return
	r.has = rb(rec, "has") or_return
	r.row = ri(rec, "row") or_return
	return r, nil
}

// The action needs only the op and the recorded inputs; everything else in the
// row is an expectation read by decode_expected.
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
	r.st = decode_st(q.field_value(row, "st")) or_return
	r.pre = decode_st(q.field_value(row, "pre")) or_return
	r.res = decode_out(q.field_value(row, "res")) or_return
	return r, nil
}

// ---------------------------------------------------------------------------
// Ops and validation

Op :: enum u8 {
	Init,
	Edit,
	Outdate,
	Publish,
	Begin,
	End,
	Select,
	Clear,
	Key,
}

OP_NAMES := [Op]string {
	.Init    = "init",
	.Edit    = "edit",
	.Outdate = "outdate",
	.Publish = "publish",
	.Begin   = "begin",
	.End     = "end",
	.Select  = "select",
	.Clear   = "clear",
	.Key     = "key",
}

op_from_name :: proc(name: string) -> (Op, bool) {
	for n, op in OP_NAMES {
		if n == name {
			return op, true
		}
	}
	return .Init, false
}

// Keeps only the inputs an op consumes; every other field must be the
// canonical zero of the model.
mask :: proc(op: Op, i: In_Exp) -> (m: In_Exp) {
	switch op {
	case .Init, .Outdate, .Begin, .End, .Clear:
	case .Edit:
		m.q = i.q
	case .Publish:
		m.q, m.n = i.q, i.n
	case .Select:
		m.i = i.i
	case .Key:
		m.key, m.mods = i.key, i.mods
	}
	return
}

valid_input :: proc(op: Op, i: In_Exp) -> bool {
	if i.q < 0 || i.q > 5 || i.n < 0 || i.n > 4 || i.i < 0 || i.i > 6 || i.key < 0 || i.key > 3 || i.mods < 0 || i.mods > 15 {
		return false
	}
	return i == mask(op, i)
}

// ---------------------------------------------------------------------------
// Implementation state

Out_Act :: struct {
	cmd: int,
	has: bool,
	row: int,
}

Snap :: struct {
	query, shown:      int,
	fresh:             bool,
	visible:           int,
	selected:          Maybe(int),
	composing:         bool,
}

Witness :: enum {
	Composing_Modified_Enter,
	Composing_Plain_Arrow,
	Modified_Arrow_Pass,
	Modified_Enter_Hit,
	Edit_Then_Denied_Enter,
	Same_Text_Outdated_Denial,
	Republish_Then_Success,
	Clear_Then_Fallback,
	Blank_Miss,
	Explicit_Blank_Hit,
	Initial_Down,
	Initial_Up,
	Clamp_Top,
	Clamp_Bottom,
	Shrink_Then_Repair,
	Empty_List_Miss,
}

// Totals over every replayed trace of this process.
witness_totals: [Witness]int

State :: struct {
	ready:         bool,
	cur:           Snap,
	pre:           Snap,
	op:            Op,
	inp:           In_Exp,
	res:           Out_Act,
	cross_ok:      bool, // flag procedure agrees with the exact-byte procedure
	// Trace context for witnesses (derived from replayed actions only).
	edited:        bool,
	denied:        bool,
	republished:   bool,
	cleared:       bool,
	shrunk:        bool,
	witness:       [Witness]int,
}

to_snapshot_selection :: proc(code: int) -> Maybe(int) {
	if code < 0 {
		return nil
	}
	return code
}

selection_code :: proc(m: Maybe(int)) -> int {
	if v, ok := m.?; ok {
		return v
	}
	return -1
}

apply_init :: proc(st: ^State, a: Action) -> bool {
	if a.op != "init" || st.ready || !valid_input(.Init, a.inp) {
		return false
	}
	st^ = {}
	st.ready = true
	st.cross_ok = true
	st.op = .Init
	st.inp = a.inp
	st.cur = Snap{}
	st.pre = st.cur
	return true
}

valid_selection :: proc(s: Snap) -> bool {
	if v, ok := s.selected.?; ok {
		return v >= 0 && v < s.visible
	}
	return false
}

hit :: proc(st: ^State, w: Witness) {
	st.witness[w] += 1
}

apply_key :: proc(st: ^State, i: In_Exp) {
	pre := st.cur
	modified := i.mods & 1 != 0 || i.mods & 2 != 0 || i.mods & 4 != 0 || i.mods & 8 != 0
	cmd := ln.list_key(ln.Key(i.key), modified, pre.composing)
	st.res = Out_Act {
		cmd = int(cmd),
	}
	arrow := i.key == int(ln.Key.Up) || i.key == int(ln.Key.Down)
	switch cmd {
	case .Pass:
		if pre.composing && i.key == int(ln.Key.Enter) && modified {
			hit(st, .Composing_Modified_Enter)
		}
		if pre.composing && arrow && !modified {
			hit(st, .Composing_Plain_Arrow)
		}
		if !pre.composing && arrow && modified {
			hit(st, .Modified_Arrow_Pass)
		}
	case .Up, .Down:
		row, ok := ln.step_index(pre.selected, pre.visible, cmd == .Down)
		st.res.has, st.res.row = ok, row
		if ok {
			st.cur.selected = row
		}
		step_witnesses(st, pre, cmd, ok, row)
	case .Activate:
		query, shown := QUERY_TEXT[pre.query], QUERY_TEXT[pre.shown]
		row, ok := ln.activation_target_flags(query == shown && pre.fresh, len(query) != 0, pre.selected, pre.visible)
		if pre.fresh {
			wrow, wok := ln.activation_target(query, shown, pre.selected, pre.visible)
			if wrow != row || wok != ok {
				st.cross_ok = false
			}
		}
		st.res.has, st.res.row = ok, row
		activation_witnesses(st, pre, modified, ok, row)
	}
}

step_witnesses :: proc(st: ^State, pre: Snap, cmd: ln.Command, ok: bool, row: int) {
	if pre.visible <= 0 {
		if !ok {
			hit(st, .Empty_List_Miss)
		}
		return
	}
	sel, has := pre.selected.?
	if !has || sel < 0 {
		if cmd == .Down && ok && row == 0 {
			hit(st, .Initial_Down)
		}
		if cmd == .Up && ok && row == pre.visible - 1 {
			hit(st, .Initial_Up)
		}
		return
	}
	if cmd == .Up && sel == 0 && ok && row == 0 {
		hit(st, .Clamp_Top)
	}
	if cmd == .Down && sel == pre.visible - 1 && ok && row == sel {
		hit(st, .Clamp_Bottom)
	}
	if cmd == .Up && st.shrunk && sel >= pre.visible && ok && row == pre.visible - 1 {
		hit(st, .Shrink_Then_Repair)
	}
}

activation_witnesses :: proc(st: ^State, pre: Snap, modified: bool, ok: bool, row: int) {
	same := pre.query == pre.shown
	if pre.composing {
		return
	}
	if modified && ok {
		hit(st, .Modified_Enter_Hit)
	}
	if pre.visible <= 0 {
		if !ok {
			hit(st, .Empty_List_Miss)
		}
		return
	}
	if !ok && pre.fresh && !same && st.edited {
		hit(st, .Edit_Then_Denied_Enter)
	}
	if !ok && same && !pre.fresh && (valid_selection(pre) || pre.query != 0) {
		hit(st, .Same_Text_Outdated_Denial)
	}
	if !ok && (!same || !pre.fresh) {
		st.denied = true
	}
	if ok && st.denied && st.republished {
		hit(st, .Republish_Then_Success)
		st.denied, st.republished = false, false
	}
	_, has := pre.selected.?
	if ok && st.cleared && !has && pre.query != 0 && row == 0 {
		hit(st, .Clear_Then_Fallback)
	}
	if same && pre.query == 0 && pre.fresh {
		if !ok && !valid_selection(pre) {
			hit(st, .Blank_Miss)
		}
		if ok && valid_selection(pre) {
			sel, _ := pre.selected.?
			if row == sel {
				hit(st, .Explicit_Blank_Hit)
			}
		}
	}
}

apply_step :: proc(st: ^State, a: Action) -> bool {
	if !st.ready {
		return false
	}
	op, known := op_from_name(a.op)
	if !known || op == .Init || !valid_input(op, a.inp) {
		return false
	}
	i := a.inp
	st.pre = st.cur
	st.op = op
	st.inp = i
	st.res = {}
	switch op {
	case .Init:
		return false
	case .Edit:
		st.cur.query = i.q
		st.edited = true
	case .Outdate:
		st.cur.fresh = false
	case .Publish:
		// Publishing keeps the selection, even when it now points past the end.
		if sel, has := st.cur.selected.?; has && sel >= 0 && sel < st.cur.visible && sel >= i.n {
			st.shrunk = true
		}
		st.cur.shown, st.cur.visible, st.cur.fresh = i.q, i.n, true
		st.edited = false
		if st.denied {
			st.republished = true
		}
	case .Begin:
		st.cur.composing = true
	case .End:
		st.cur.composing = false
	case .Select:
		st.cur.selected = to_snapshot_selection(i.i)
		st.cleared, st.shrunk = false, false
	case .Clear:
		st.cur.selected = nil
		st.cleared = true
		st.shrunk = false
	case .Key:
		apply_key(st, i)
	}
	return true
}

// ---------------------------------------------------------------------------
// Comparison

compare_snap :: proc(diffs: ^[dynamic]q.Field_Diff, pfx: string, e: St_Exp, a: Snap) -> bool {
	ok := q.check_field(diffs, fmt.tprintf("%s.query", pfx), e.query, a.query)
	ok = q.check_field(diffs, fmt.tprintf("%s.shown", pfx), e.shown, a.shown) && ok
	ok = q.check_field(diffs, fmt.tprintf("%s.fresh", pfx), e.fresh, a.fresh) && ok
	ok = q.check_field(diffs, fmt.tprintf("%s.visible", pfx), e.visible, a.visible) && ok
	ok = q.check_field(diffs, fmt.tprintf("%s.selected", pfx), e.selected, selection_code(a.selected)) && ok
	ok = q.check_field(diffs, fmt.tprintf("%s.composing", pfx), e.composing, a.composing) && ok
	return ok
}

compare :: proc(st: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := q.check_field(diffs, "op", e.op, OP_NAMES[st.op])
	ok = q.check_field(diffs, "inp.q", e.inp.q, st.inp.q) && ok
	ok = q.check_field(diffs, "inp.n", e.inp.n, st.inp.n) && ok
	ok = q.check_field(diffs, "inp.i", e.inp.i, st.inp.i) && ok
	ok = q.check_field(diffs, "inp.key", e.inp.key, st.inp.key) && ok
	ok = q.check_field(diffs, "inp.mods", e.inp.mods, st.inp.mods) && ok
	ok = compare_snap(diffs, "st", e.st, st.cur) && ok
	ok = compare_snap(diffs, "pre", e.pre, st.pre) && ok
	ok = q.check_field(diffs, "res.cmd", e.res.cmd, st.res.cmd) && ok
	ok = q.check_field(diffs, "res.has", e.res.has, st.res.has) && ok
	ok = q.check_field(diffs, "res.row", e.res.row, st.res.row) && ok
	want_cross := true
	ok = q.check_field(diffs, "cross_check", want_cross, st.cross_ok) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

// Runs once per trace: folds this trace's witnesses into the process totals.
cleanup :: proc(st: ^State) {
	for w in Witness {
		witness_totals[w] += st.witness[w]
	}
	st^ = {}
}

driver :: proc() -> q.Driver(State, Expected, Action) {
	return q.Driver(State, Expected, Action) {
		name = "emaki_list_nav",
		decode_action = decode_action,
		decode_expected = decode_expected,
		apply_init = apply_init,
		apply_step = apply_step,
		compare = compare,
		action_name = action_name,
		cleanup = cleanup,
	}
}

main :: proc() {
	code := q.run_cli(driver())
	for w in Witness {
		fmt.printfln("witness %v %d", w, witness_totals[w])
	}
	os.exit(code)
}
