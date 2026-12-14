package main

// Independent real-implementation replay of odin/mac/input.qnt ITF traces.
//
// Each trace gets a fresh editor.Engine and ime.Session built from constants (an empty
// document, the default config, an idle session joined through the production
// emaki_sync procedures). The only inputs are the decoded action fields; nothing from the
// expected state ever initializes or repairs the actual state. Native text operations go
// through the production transaction drivers (begin_native, the session's real mark_text,
// insert_text, unmark and cancel, the sync `changed` hook, end_native). Engine-side
// operations (selection, movement, return, paste, delete, undo, redo) call the same
// editor procedures the host reaches through metalview, followed by the production
// resynchronization. No window, GPU, IO or allocation fault is involved.
//
// Before every step the actual pre-state is captured; after it the full post-state is
// derived from engine, sync and session queries (bytes -> scalar IDs, UTF-8 and UTF-16
// endpoints, rollback, complete history stacks) and compared with the model's.
//
// Memory: values decoded for a step live in the driver's per-step arena. The engine,
// session, rollback storage and cached snapshots use context.allocator, which run_cli wraps
// in a tracking allocator. cleanup releases everything on every exit path.

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:unicode/utf8"
import document "../../document"
import editor "../../editor"
import ime "../../../vendor/gekko/ime"
import q "../../../vendor/raven/quint-odin"
import msync "../sync"

// ---------------------------------------------------------------------------
// Scalar IDs: 0 = "a", 1 = LF, 2 = "猫", 3 = "😀". Anything else is -1.

id_of_rune :: proc(r: rune) -> int {
	switch r {
	case 'a':
		return 0
	case '\n':
		return 1
	case '猫':
		return 2
	case '😀':
		return 3
	}
	return -1
}

ids_from_text :: proc(s: string, allocator: mem.Allocator) -> [dynamic]int {
	out := make([dynamic]int, 0, len(s), allocator)
	i := 0
	for i < len(s) {
		r, w := utf8.decode_rune_in_string(s[i:])
		if r == utf8.RUNE_ERROR && w <= 1 {
			append(&out, -1)
			i += 1
			continue
		}
		append(&out, id_of_rune(r))
		i += w
	}
	return out
}

// Builds the UTF-8 text of `ids` (0..3, or 0,2,3 when `allow_lf` is false).
text_from_ids :: proc(ids: []int, allow_lf: bool, allocator: mem.Allocator) -> (text: string, ok: bool) {
	sb := strings.builder_make(0, len(ids) * 4, allocator)
	for id in ids {
		switch id {
		case 0:
			strings.write_rune(&sb, 'a')
		case 1:
			if !allow_lf {
				strings.builder_destroy(&sb)
				return "", false
			}
			strings.write_rune(&sb, '\n')
		case 2:
			strings.write_rune(&sb, '猫')
		case 3:
			strings.write_rune(&sb, '😀')
		case:
			strings.builder_destroy(&sb)
			return "", false
		}
	}
	return strings.to_string(sb), true
}

// Byte offset of scalar index k in doc (own scan).
byte_of_scalar :: proc(doc: string, k: int) -> (b: int, ok: bool) {
	i := 0
	for n := 0; n < k; n += 1 {
		if i >= len(doc) {
			return 0, false
		}
		_, w := utf8.decode_rune_in_string(doc[i:])
		i += w
	}
	return i, true
}

// ---------------------------------------------------------------------------
// Snapshots: the actual state in the model's terms.

Snap :: struct {
	text:    [dynamic]int,
	sa:      int,
	sh:      int,
	mk:      bool,
	mf:      int,
	mt:      int,
	rbk:     bool,
	rbb:     int,
	rbe:     int,
	rbo:     [dynamic]int,
	rba:     int,
	rbh:     int,
	pb:      int,
	pl:      int,
	ls_lo:   int,
	ls_hi:   int,
	su_lo:   int,
	su_hi:   int,
	mu_lo:   int,
	mu_hi:   int,
	done:    [dynamic]string, // one canonical key per entry, oldest first
	undone:  [dynamic]string,
	rev:     int,
	foc:     bool,
	cmds:    int,
	status:  string, // literal
	lst:     string, // literal
	pt_ok:   bool, // the session text is exactly doc[pb:pb+pl]
}

entry_key :: proc(before, after: []int, bsa, bsh, asa, ash: int, allocator: mem.Allocator) -> string {
	return fmt.aprintf("%v|%v|%d|%d|%d|%d", before, after, bsa, bsh, asa, ash, allocator = allocator)
}

stack_keys :: proc(h: ^document.History, done: bool, allocator: mem.Allocator) -> [dynamic]string {
	out := make([dynamic]string, 0, 4, allocator)
	depth := document.history_undo_depth(h) if done else document.history_redo_depth(h)
	for i in 0 ..< depth {
		view: document.History_Entry_View
		ok: bool
		if done {
			view, ok = document.history_undo_at(h, i)
		} else {
			view, ok = document.history_redo_at(h, i)
		}
		if !ok {
			append(&out, fmt.aprintf("<missing>", allocator = allocator))
			continue
		}
		b := ids_from_text(view.before_doc, context.temp_allocator)
		a := ids_from_text(view.after_doc, context.temp_allocator)
		append(
			&out,
			entry_key(
				b[:],
				a[:],
				int(view.before_sel.anchor),
				int(view.before_sel.head),
				int(view.after_sel.anchor),
				int(view.after_sel.head),
				allocator,
			),
		)
	}
	return out
}

// ---------------------------------------------------------------------------
// Implementation state. Stable address: the session's user pointer is the Sync, which
// points back at the engine and session in this struct.

State :: struct {
	eng:    editor.Engine,
	sess:   ime.Session,
	sy:     msync.Sync,
	ready:  bool,
	foc:    bool,
	cmds:   int,
	status: string,
	lst:    string,
	op:     string, // the op the implementation just executed
	ok:     bool, // status derived from the implementation's own result
	pre:    Snap, // captured from the actual state before dispatch
}

snapshot :: proc(s: ^State, allocator: mem.Allocator) -> Snap {
	e := &s.eng
	out: Snap
	doc := editor.engine_text(e)
	out.text = ids_from_text(doc, allocator)
	sel := editor.engine_selection(e)
	out.sa = int(sel.anchor)
	out.sh = int(sel.head)
	comp, present := editor.engine_composition(e)
	out.mk = present
	out.mf = int(comp.from)
	out.mt = int(comp.to)
	out.rbk = s.sy.rb.active
	out.rbb = s.sy.rb.base
	out.rbe = s.sy.rb.end
	out.rbo = ids_from_text(string(s.sy.rb.orig), allocator)
	out.rba = int(s.sy.rb.anchor)
	out.rbh = int(s.sy.rb.head)
	live := ime.session_read(&s.sess)
	out.pb = s.sy.proj.base
	out.pl = len(live.text)
	out.ls_lo = live.sel_lo
	out.ls_hi = live.sel_hi
	out.pt_ok = out.pb >= 0 && out.pb + out.pl <= len(doc) && doc[out.pb:out.pb + out.pl] == live.text
	sr := ime.selected_range(&s.sess)
	out.su_lo = int(sr.location)
	out.su_hi = int(sr.location + sr.length)
	mr := ime.marked_range(&s.sess)
	if ime.is_missing(mr) {
		out.mu_lo = -1
		out.mu_hi = -1
	} else {
		out.mu_lo = int(mr.location)
		out.mu_hi = int(mr.location + mr.length)
	}
	out.done = stack_keys(editor.engine_history(e), true, allocator)
	out.undone = stack_keys(editor.engine_history(e), false, allocator)
	out.rev = int(editor.engine_revision(e))
	out.foc = s.foc
	out.cmds = s.cmds
	out.status = s.status
	out.lst = s.lst
	return out
}

snap_destroy :: proc(s: ^Snap) {
	delete(s.text)
	delete(s.rbo)
	for k in s.done {
		delete(k)
	}
	for k in s.undone {
		delete(k)
	}
	delete(s.done)
	delete(s.undone)
	s^ = {}
}

// ---------------------------------------------------------------------------
// Typed action and expected state, decoded by hand (reviewed adapters).

Action :: struct {
	op:  string,
	rm:  bool,
	rl:  int,
	rn:  int,
	pay: []int,
	sm:  bool,
	sl:  int,
	sn:  int,
	xa:  int,
	xh:  int,
	ext: bool,
}

Exp_S :: struct {
	text:   []int,
	sa:     int,
	sh:     int,
	mk:     bool,
	mf:     int,
	mt:     int,
	rbk:    bool,
	rbb:    int,
	rbe:    int,
	rbo:    []int,
	rba:    int,
	rbh:    int,
	pb:     int,
	pl:     int,
	ls_lo:  int,
	ls_hi:  int,
	su_lo:  int,
	su_hi:  int,
	mu_lo:  int,
	mu_hi:  int,
	done:   []string,
	undone: []string,
	rev:    int,
	foc:    bool,
	cmds:   int,
	status: string,
	lst:    string,
}

Expected :: struct {
	action: Action,
	st:     Exp_S,
	pre:    Exp_S,
	ok:     bool,
}

VARS := []string{"op", "rm", "rl", "rn", "pay", "sm", "sl", "sn", "xa", "xh", "ext", "st", "pre", "ok"}
S_FIELDS := []string {
	"text",
	"sa",
	"sh",
	"mk",
	"mf",
	"mt",
	"rbk",
	"rbb",
	"rbe",
	"rbo",
	"rba",
	"rbh",
	"pb",
	"pl",
	"ls_lo",
	"ls_hi",
	"su_lo",
	"su_hi",
	"mu_lo",
	"mu_hi",
	"done",
	"undone",
	"rev",
	"foc",
	"cmds",
	"status",
	"lst",
}
ENTRY_FIELDS := []string{"bt", "at", "bsa", "bsh", "asa", "ash"}

decode_int_list :: proc(v: q.Value, a: mem.Allocator) -> (out: []int, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	out = q.alloc_slice(int, len(list), a) or_return
	for item, i in list {
		out[i] = q.expect_int(item, int) or_return
	}
	return out, nil
}

decode_entries :: proc(v: q.Value, a: mem.Allocator) -> (out: []string, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	out = q.alloc_slice(string, len(list), a) or_return
	for item, i in list {
		rec := q.expect_record(item) or_return
		q.require_exact_fields(rec, ENTRY_FIELDS) or_return
		bt := decode_int_list(q.field_value(rec, "bt"), a) or_return
		at := decode_int_list(q.field_value(rec, "at"), a) or_return
		bsa := q.expect_int(q.field_value(rec, "bsa"), int) or_return
		bsh := q.expect_int(q.field_value(rec, "bsh"), int) or_return
		asa := q.expect_int(q.field_value(rec, "asa"), int) or_return
		ash := q.expect_int(q.field_value(rec, "ash"), int) or_return
		out[i] = entry_key(bt, at, bsa, bsh, asa, ash, a)
	}
	return out, nil
}

decode_snap :: proc(v: q.Value, a: mem.Allocator) -> (s: Exp_S, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, S_FIELDS) or_return
	int_field :: proc(rec: q.Record, name: string) -> (int, q.Decode_Error) {
		return q.expect_int(q.field_value(rec, name), int)
	}
	s.text = decode_int_list(q.field_value(rec, "text"), a) or_return
	s.sa = int_field(rec, "sa") or_return
	s.sh = int_field(rec, "sh") or_return
	s.mk = q.expect_bool(q.field_value(rec, "mk")) or_return
	s.mf = int_field(rec, "mf") or_return
	s.mt = int_field(rec, "mt") or_return
	s.rbk = q.expect_bool(q.field_value(rec, "rbk")) or_return
	s.rbb = int_field(rec, "rbb") or_return
	s.rbe = int_field(rec, "rbe") or_return
	s.rbo = decode_int_list(q.field_value(rec, "rbo"), a) or_return
	s.rba = int_field(rec, "rba") or_return
	s.rbh = int_field(rec, "rbh") or_return
	s.pb = int_field(rec, "pb") or_return
	s.pl = int_field(rec, "pl") or_return
	s.ls_lo = int_field(rec, "ls_lo") or_return
	s.ls_hi = int_field(rec, "ls_hi") or_return
	s.su_lo = int_field(rec, "su_lo") or_return
	s.su_hi = int_field(rec, "su_hi") or_return
	s.mu_lo = int_field(rec, "mu_lo") or_return
	s.mu_hi = int_field(rec, "mu_hi") or_return
	s.done = decode_entries(q.field_value(rec, "done"), a) or_return
	s.undone = decode_entries(q.field_value(rec, "undone"), a) or_return
	s.rev = int_field(rec, "rev") or_return
	s.foc = q.expect_bool(q.field_value(rec, "foc")) or_return
	s.cmds = int_field(rec, "cmds") or_return
	// Cloned: the decoded string borrows from the trace value.
	status := q.expect_string(q.field_value(rec, "status")) or_return
	lst := q.expect_string(q.field_value(rec, "lst")) or_return
	s.status = strings.clone(status, a)
	s.lst = strings.clone(lst, a)
	return s, nil
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	op := q.expect_string(q.field_value(row, "op")) or_return
	// The driver resets its decode arena between steps. Both st.lst and
	// pre.lst must retain the action name across that reset.
	names :: [?]string{"init", "mark", "commit", "paste", "select", "move_left", "move_right", "unmark", "cancel", "return", "delete_backward", "delete_forward", "select_all", "undo", "redo", "blur", "focus"}
	for literal in names {
		if op == literal {
			r.op = literal
			break
		}
	}
	r.rm = q.expect_bool(q.field_value(row, "rm")) or_return
	r.rl = q.expect_int(q.field_value(row, "rl"), int) or_return
	r.rn = q.expect_int(q.field_value(row, "rn"), int) or_return
	r.pay = decode_int_list(q.field_value(row, "pay"), a) or_return
	r.sm = q.expect_bool(q.field_value(row, "sm")) or_return
	r.sl = q.expect_int(q.field_value(row, "sl"), int) or_return
	r.sn = q.expect_int(q.field_value(row, "sn"), int) or_return
	r.xa = q.expect_int(q.field_value(row, "xa"), int) or_return
	r.xh = q.expect_int(q.field_value(row, "xh"), int) or_return
	r.ext = q.expect_bool(q.field_value(row, "ext")) or_return
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	r.action = decode_action(row, a) or_return
	r.st = decode_snap(q.field_value(row, "st"), a) or_return
	r.pre = decode_snap(q.field_value(row, "pre"), a) or_return
	r.ok = q.expect_bool(q.field_value(row, "ok")) or_return
	return r, nil
}

// ---------------------------------------------------------------------------
// Implementation steps

RANGE_MAX :: 17
SCALAR_MAX :: 8
PAYLOAD_MAX :: 2

// Which raw inputs an op reads. Everything else must be in its reset state.
Uses :: struct {
	range:   bool, // rm, rl, rn
	rel:     bool, // sm, sl, sn
	payload: bool,
	lf:      bool, // payload may contain LF
	select:  bool, // xa, xh
	ext:     bool,
}

uses_of :: proc(op: string) -> (u: Uses, known: bool) {
	switch op {
	case "mark":
		return Uses{range = true, rel = true, payload = true}, true
	case "commit":
		return Uses{range = true, payload = true}, true
	case "paste":
		return Uses{payload = true, lf = true}, true
	case "select":
		return Uses{select = true}, true
	case "move_left", "move_right":
		return Uses{ext = true}, true
	case "unmark", "cancel", "return", "delete_backward", "delete_forward", "select_all", "undo", "redo", "blur", "focus":
		return Uses{}, true
	}
	return {}, false
}

// Shape and bound validation. A violation is a malformed action, not a model rejection.
valid_inputs :: proc(a: Action) -> bool {
	u, known := uses_of(a.op)
	if !known {
		return false
	}
	if a.rl < 0 || a.rl > RANGE_MAX || a.rn < 0 || a.rn > RANGE_MAX || a.sl < 0 || a.sl > RANGE_MAX || a.sn < 0 || a.sn > RANGE_MAX {
		return false
	}
	if a.xa < 0 || a.xa > SCALAR_MAX || a.xh < 0 || a.xh > SCALAR_MAX || len(a.pay) > PAYLOAD_MAX {
		return false
	}
	if !u.range && (a.rm || a.rl != 0 || a.rn != 0) {
		return false
	}
	if a.rm && (a.rl != 0 || a.rn != 0) {
		return false
	}
	if !u.rel && (a.sm || a.sl != 0 || a.sn != 0) {
		return false
	}
	if a.sm && (a.sl != 0 || a.sn != 0) {
		return false
	}
	if !u.payload && len(a.pay) != 0 {
		return false
	}
	if !u.select && (a.xa != 0 || a.xh != 0) {
		return false
	}
	if !u.ext && a.ext {
		return false
	}
	return true
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	zero := !a.rm && a.rl == 0 && a.rn == 0 && len(a.pay) == 0 && !a.sm && a.sl == 0 && a.sn == 0 && a.xa == 0 && a.xh == 0 && !a.ext
	if a.op != "init" || !zero {
		return false
	}
	if editor.engine_init(&s.eng, "", editor.config_default(), context.allocator) != .None {
		return false
	}
	msync.init(&s.sy, &s.eng, &s.sess, nil, nil, context.allocator)
	if msync.start(&s.sy, ime.Hooks{}) != .None {
		editor.engine_destroy(&s.eng)
		s.sy = {}
		return false
	}
	s.ready = true
	s.foc = true
	s.cmds = 0
	s.status = "init"
	s.lst = "init"
	s.op = "init"
	s.ok = true
	s.pre = snapshot(s, context.allocator)
	return true
}

native_range :: proc(missing: bool, loc, n: int) -> ime.Range {
	if missing {
		return ime.MISSING
	}
	return ime.Range{uint(loc), uint(n)}
}

// Engine-side transitions end with the production resynchronization of an idle session.
resynced :: proc(s: ^State) -> bool {
	return msync.resync(&s.sy)
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	if !s.ready || s.sy.dead || !valid_inputs(a) {
		return false
	}
	if a.op != "focus" && !s.foc {
		return false // the model disables every input while unfocused
	}
	if a.op == "focus" && s.foc {
		return false
	}

	snap_destroy(&s.pre)
	s.pre = snapshot(s, context.allocator) // actual pre-state witness

	e := &s.eng
	status := true
	switch a.op {
	case "select":
		doc := editor.engine_text(e)
		ba, aok := byte_of_scalar(doc, a.xa)
		bh, hok := byte_of_scalar(doc, a.xh)
		if !aok || !hok {
			return false
		}
		editor.engine_set_selection(e, document.Selection{uint(ba), uint(bh)})
		status = resynced(s)
	case "move_left":
		editor.engine_move_left(e, a.ext)
		status = resynced(s)
	case "move_right":
		editor.engine_move_right(e, a.ext)
		status = resynced(s)
	case "select_all":
		editor.engine_select_all(e)
		status = resynced(s)
	case "mark":
		payload, pok := text_from_ids(a.pay, false, context.allocator)
		if !pok {
			return false
		}
		defer if len(payload) > 0 {
			delete(payload)
		}
		err, good := msync.native_mark(&s.sy, payload, native_range(a.sm, a.sl, a.sn), native_range(a.rm, a.rl, a.rn))
		status = err == .None && good
	case "commit":
		payload, pok := text_from_ids(a.pay, false, context.allocator)
		if !pok {
			return false
		}
		defer if len(payload) > 0 {
			delete(payload)
		}
		err, good := msync.native_insert(&s.sy, payload, native_range(a.rm, a.rl, a.rn))
		status = err == .None && good
	case "unmark":
		err, good := msync.native_unmark(&s.sy)
		status = err == .None && good
	case "cancel":
		err, good := msync.native_cancel(&s.sy)
		status = err == .None && good
	case "return":
		applied, err := editor.engine_insert_text(e, "\n")
		if err != .None {
			return false // the model has no resource errors
		}
		status = applied && resynced(s)
	case "paste":
		payload, pok := text_from_ids(a.pay, true, context.allocator)
		if !pok || len(payload) == 0 {
			return false
		}
		defer delete(payload)
		status = msync.replace_selection(&s.sy, payload, .Input_Paste) == .None
	case "delete_backward":
		applied, err := editor.engine_delete_backward(e)
		if err != .None {
			return false
		}
		synced := resynced(s)
		status = applied && synced
	case "delete_forward":
		applied, err := editor.engine_delete_forward(e)
		if err != .None {
			return false
		}
		synced := resynced(s)
		status = applied && synced
	case "undo":
		applied, err := editor.engine_undo(e)
		if err != .None {
			return false
		}
		status = applied
		if applied {
			status = msync.after_restore(&s.sy)
		}
	case "redo":
		applied, err := editor.engine_redo(e)
		if err != .None {
			return false
		}
		status = applied
		if applied {
			status = msync.after_restore(&s.sy)
		}
	case "blur":
		if msync.composing(&s.sy) { // the host finishes a composition before blur
			err, good := msync.native_unmark(&s.sy)
			status = err == .None && good
		}
		s.foc = false
	case "focus":
		s.foc = true
	case:
		return false // unknown operation
	}
	if s.sy.dead || s.sy.fault != .None {
		status = false
	}
	s.cmds += 1
	s.status = "ok" if status else "rejected"
	s.op = a.op
	s.lst = a.op
	s.ok = status
	return true
}

compare_snap :: proc(diffs: ^[dynamic]q.Field_Diff, prefix: string, e: Exp_S, a: Snap) -> bool {
	ok := true
	name :: proc(prefix, field: string) -> string {
		return fmt.tprintf("%s.%s", prefix, field)
	}
	ok = q.check_list(diffs, name(prefix, "text"), e.text, a.text[:]) && ok
	ok = q.check_field(diffs, name(prefix, "sa"), e.sa, a.sa) && ok
	ok = q.check_field(diffs, name(prefix, "sh"), e.sh, a.sh) && ok
	ok = q.check_field(diffs, name(prefix, "mk"), e.mk, a.mk) && ok
	ok = q.check_field(diffs, name(prefix, "mf"), e.mf, a.mf) && ok
	ok = q.check_field(diffs, name(prefix, "mt"), e.mt, a.mt) && ok
	ok = q.check_field(diffs, name(prefix, "rbk"), e.rbk, a.rbk) && ok
	ok = q.check_field(diffs, name(prefix, "rbb"), e.rbb, a.rbb) && ok
	ok = q.check_field(diffs, name(prefix, "rbe"), e.rbe, a.rbe) && ok
	ok = q.check_list(diffs, name(prefix, "rbo"), e.rbo, a.rbo[:]) && ok
	ok = q.check_field(diffs, name(prefix, "rba"), e.rba, a.rba) && ok
	ok = q.check_field(diffs, name(prefix, "rbh"), e.rbh, a.rbh) && ok
	ok = q.check_field(diffs, name(prefix, "pb"), e.pb, a.pb) && ok
	ok = q.check_field(diffs, name(prefix, "pl"), e.pl, a.pl) && ok
	ok = q.check_field(diffs, name(prefix, "ls_lo"), e.ls_lo, a.ls_lo) && ok
	ok = q.check_field(diffs, name(prefix, "ls_hi"), e.ls_hi, a.ls_hi) && ok
	ok = q.check_field(diffs, name(prefix, "su_lo"), e.su_lo, a.su_lo) && ok
	ok = q.check_field(diffs, name(prefix, "su_hi"), e.su_hi, a.su_hi) && ok
	ok = q.check_field(diffs, name(prefix, "mu_lo"), e.mu_lo, a.mu_lo) && ok
	ok = q.check_field(diffs, name(prefix, "mu_hi"), e.mu_hi, a.mu_hi) && ok
	ok = q.check_list(diffs, name(prefix, "done"), e.done, a.done[:]) && ok
	ok = q.check_list(diffs, name(prefix, "undone"), e.undone, a.undone[:]) && ok
	ok = q.check_field(diffs, name(prefix, "rev"), e.rev, a.rev) && ok
	ok = q.check_field(diffs, name(prefix, "foc"), e.foc, a.foc) && ok
	ok = q.check_field(diffs, name(prefix, "cmds"), e.cmds, a.cmds) && ok
	ok = q.check_field(diffs, name(prefix, "status"), e.status, a.status) && ok
	ok = q.check_field(diffs, name(prefix, "lst"), e.lst, a.lst) && ok
	ok = q.check_field(diffs, name(prefix, "text_slice"), true, a.pt_ok) && ok
	return ok
}

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	ok = q.check_field(diffs, "op", e.action.op, s.op) && ok
	ok = q.check_field(diffs, "ok", e.ok, s.ok) && ok
	actual := snapshot(s, context.temp_allocator)
	ok = compare_snap(diffs, "st", e.st, actual) && ok
	ok = compare_snap(diffs, "pre", e.pre, s.pre) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(s: ^State) {
	snap_destroy(&s.pre)
	if s.ready {
		msync.destroy(&s.sy)
		ime.session_destroy(&s.sess)
		editor.engine_destroy(&s.eng)
	}
	s^ = {}
}

main :: proc() {
	driver := q.Driver(State, Expected, Action) {
		name            = "input",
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
