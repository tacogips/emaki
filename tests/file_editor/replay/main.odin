#+build darwin
package main

// Real Odin replay of tests/file_editor/file_editor.qnt ITF traces.
//
// Every trace gets a fresh private root, a scripted host and a fresh file_editor.Session.
// The only inputs are the decoded action fields (op, iv, ich, ifc, itk). Nothing from the
// expected state is copied into the implementation. Each step calls the public production
// operations (dispatch, begin_save, finish_save, session_init) and changes the real
// filesystem for external rewrites. The observables compared with the model are read back
// through public queries and an independent read of the file on disk.
//
// Memory: every owner uses context.allocator, which q.run_cli wraps in a tracking allocator.

import "core:mem"
import "core:os"
import ed "../../../odin/editor"
import fe "../../../odin/file_editor"
import q "../../../vendor/raven/quint-odin"
import fx "../fixture"

VARS := []string{"op", "iv", "ich", "ifc", "itk", "s"}
S_FIELDS := []string {
	"live", "base", "disk", "dident", "bident", "bound", "pend", "psnap",
	"gen", "closed", "dirty", "kind", "err", "close", "blocked",
}

// The text of each version number of the model.
VERSIONS := [4]string{"", "one\n", "two\n", "three\n"}
FILE :: "A.txt"

Action :: struct {
	op:              string,
	iv, ich, itk:    int,
	ifc:             bool,
}

Obs :: struct {
	live, base, disk, gen, kind, err: int,
	bound, pend, closed, dirty, close, blocked: bool,
}

Expected :: struct {
	action: Action,
	st:     Obs,
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.iv = q.expect_int(q.field_value(row, "iv"), int) or_return
	r.ich = q.expect_int(q.field_value(row, "ich"), int) or_return
	r.ifc = q.expect_bool(q.field_value(row, "ifc")) or_return
	r.itk = q.expect_int(q.field_value(row, "itk"), int) or_return
	return r, nil
}

decode_state :: proc(v: q.Value) -> (r: Obs, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, S_FIELDS) or_return
	r.live = q.expect_int(q.field_value(rec, "live"), int) or_return
	r.base = q.expect_int(q.field_value(rec, "base"), int) or_return
	r.disk = q.expect_int(q.field_value(rec, "disk"), int) or_return
	// Identities are model-internal. They are decoded strictly and judged only by behavior.
	q.expect_int(q.field_value(rec, "dident"), int) or_return
	q.expect_int(q.field_value(rec, "bident"), int) or_return
	q.expect_int(q.field_value(rec, "psnap"), int) or_return
	r.gen = q.expect_int(q.field_value(rec, "gen"), int) or_return
	r.kind = q.expect_int(q.field_value(rec, "kind"), int) or_return
	r.err = q.expect_int(q.field_value(rec, "err"), int) or_return
	r.bound = q.expect_bool(q.field_value(rec, "bound")) or_return
	r.pend = q.expect_bool(q.field_value(rec, "pend")) or_return
	r.closed = q.expect_bool(q.field_value(rec, "closed")) or_return
	r.dirty = q.expect_bool(q.field_value(rec, "dirty")) or_return
	r.close = q.expect_bool(q.field_value(rec, "close")) or_return
	r.blocked = q.expect_bool(q.field_value(rec, "blocked")) or_return
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	r.action = decode_action(row, a) or_return
	r.st = decode_state(q.field_value(row, "s")) or_return
	return r, nil
}

State :: struct {
	root:   string,
	f:      fx.Fixture,
	s:      fe.Session,
	up:     bool,
	ticket: fe.Ticket,
	have:   bool,
	out:    fe.Outcome,
}

start_session :: proc(st: ^State) -> bool {
	cfg := fe.Config {
		root = st.root,
		cwd  = st.root,
		host = fx.host_of(&st.f),
	}
	if fe.session_init(&st.s, cfg) != .None {
		return false
	}
	st.up = true
	st.have = false
	st.out = {}
	return true
}

stop_session :: proc(st: ^State) {
	if st.up {
		fe.session_destroy(&st.s)
		st.up = false
	}
}

apply_init :: proc(st: ^State, a: Action) -> bool {
	if a.op != "init" || a.iv != 0 || a.ich != 0 || a.ifc || a.itk != 0 {
		return false
	}
	root, ok := fx.make_root()
	if !ok {
		return false
	}
	st.root = root
	fx.fixture_init(&st.f)
	if !fx.put(st.root, FILE, VERSIONS[1]) {
		return false
	}
	return start_session(st)
}

in_range :: proc(x, lo, hi: int) -> bool {
	return x >= lo && x <= hi
}

// Inputs a given operation does not use must be zero, so a malformed step is rejected.
inputs_ok :: proc(a: Action) -> bool {
	if !in_range(a.iv, 0, 3) || !in_range(a.ich, 0, 2) || !in_range(a.itk, 0, 1) {
		return false
	}
	switch a.op {
	case "edit", "ext":
		return a.ich == 0 && !a.ifc && a.itk == 0
	case "open", "new":
		return a.iv == 0 && !a.ifc && a.itk == 0
	case "close":
		return a.iv == 0 && a.itk == 0
	case "finish":
		return a.iv == 0 && a.ich == 0 && !a.ifc
	case "save", "begin", "restart", "uncertain":
		return a.iv == 0 && a.ich == 0 && !a.ifc && a.itk == 0
	}
	return false
}

apply_step :: proc(st: ^State, a: Action) -> bool {
	if !st.up || !inputs_ok(a) {
		return false
	}
	st.out = {}
	file := fx.join(st.root, FILE, context.temp_allocator)
	switch a.op {
	case "edit":
		e := fe.session_engine(&st.s)
		n := uint(len(ed.engine_text(e)))
		ed.engine_set_selection(e, {0, n})
		ed.engine_insert_text(e, VERSIONS[a.iv])
		fe.session_sync(&st.s)
	case "ext":
		if !fx.put(st.root, FILE, VERSIONS[a.iv]) {
			return false
		}
	case "open":
		st.f.discard = fe.Choice(a.ich)
		st.f.open_pick = fx.pick(file)
		st.out = fe.dispatch(&st.s, fe.Cmd_Open{})
	case "new":
		st.f.discard = fe.Choice(a.ich)
		st.out = fe.dispatch(&st.s, fe.Cmd_New{})
	case "save":
		st.out = fe.dispatch(&st.s, fe.Cmd_Save{})
	case "begin":
		t, out := fe.begin_save(&st.s, .Save)
		st.out = out
		if out.kind == .Pending {
			st.ticket, st.have = t, true
		}
	case "finish":
		t := fe.Ticket{}
		if st.have {
			t = st.ticket
			if a.itk == 1 {
				t.gen += 1
			}
		}
		st.out = fe.finish_save(&st.s, t)
		if a.itk == 0 && st.out.err != .Stale {
			st.have = false // a presented valid ticket is consumed by any attempt that reaches the disk step
		}
	case "uncertain":
		if !st.have {
			return false
		}
		faults := fe.session_faults(&st.s)
		faults.fail_verify = true
		st.out = fe.finish_save(&st.s, st.ticket)
		faults.fail_verify = false
		st.have = false
	case "close":
		st.f.discard = fe.Choice(a.ich)
		st.out = fe.dispatch(&st.s, fe.Cmd_Close{force = a.ifc})
	case "restart":
		stop_session(st)
		return start_session(st)
	case:
		return false
	}
	return true
}

kind_code :: proc(k: fe.Outcome_Kind) -> int {
	#partial switch k {
	case .Done:
		return 0
	case .Cancelled:
		return 1
	case .Vetoed:
		return 2
	case .Failed:
		return 3
	case .Pending:
		return 5
	}
	return 9
}

err_code :: proc(e: fe.Error) -> int {
	#partial switch e {
	case .None:
		return 0
	case .Busy:
		return 1
	case .Changed:
		return 2
	case .Callback_Failed:
		return 3
	case .Closed:
		return 4
	case .Stale:
		return 5
	case .Post_Publish:
		return 6
	}
	return 99
}

// version_of maps text back to its model version, or -1 for text the model never writes.
version_of :: proc(text: string) -> int {
	for v, i in VERSIONS {
		if v == text {
			return i
		}
	}
	return -1
}

compare :: proc(st: ^State, want: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	w := want.st
	e := fe.session_engine(&st.s)
	ok := true
	ok = q.check_field(diffs, "s.live", w.live, version_of(ed.engine_text(e))) && ok
	ok = q.check_field(diffs, "s.base", w.base, version_of(ed.engine_clean_baseline(e))) && ok
	bytes, readable := fx.get(st.root, FILE, context.temp_allocator)
	ok = q.check_field(diffs, "disk.readable", true, readable) && ok
	ok = q.check_field(diffs, "s.disk", w.disk, version_of(bytes)) && ok
	_, bound := fe.session_path(&st.s)
	ok = q.check_field(diffs, "s.bound", w.bound, bound) && ok
	ok = q.check_field(diffs, "s.pend", w.pend, fe.session_pending(&st.s)) && ok
	ok = q.check_field(diffs, "s.gen", w.gen, int(fe.session_generation(&st.s))) && ok
	ok = q.check_field(diffs, "s.closed", w.closed, fe.session_closed(&st.s)) && ok
	ok = q.check_field(diffs, "s.dirty", w.dirty, fe.session_dirty(&st.s)) && ok
	ok = q.check_field(diffs, "s.kind", w.kind, kind_code(st.out.kind)) && ok
	ok = q.check_field(diffs, "s.err", w.err, err_code(st.out.err)) && ok
	ok = q.check_field(diffs, "s.close", w.close, st.out.close == .Approved) && ok
	ok = q.check_field(diffs, "s.blocked", w.blocked, fe.session_save_blocked(&st.s)) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(st: ^State) {
	stop_session(st)
	if len(st.root) > 0 {
		fx.remove_tree(st.root)
		delete(st.root)
	}
	fx.fixture_destroy(&st.f)
	st^ = {}
}

driver :: proc() -> q.Driver(State, Expected, Action) {
	return q.Driver(State, Expected, Action) {
		name = "file_editor",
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
	os.exit(q.run_cli(driver()))
}
