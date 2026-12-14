package main

// Independent real-engine replay of odin/editor/vim_binding.qnt ITF traces.
//
// Each trace gets a fresh editor.Engine built from constants (empty text, the default
// config with the Vim binding enabled and a 40 px viewport). The only inputs are the
// decoded action fields; nothing from the expected state ever initializes or repairs
// the engine. Before every step the actual pre-state is captured from engine queries
// (and the controller's public fields for the pending count and register), the action
// is dispatched through the public operations, and the full post-state plus the
// command output are derived from engine queries and return values.
//
// Memory: values decoded for a step live in the driver's per-step arena. The engine,
// the retained pre-snapshot and the copied command bytes use context.allocator, which
// run_cli wraps in a tracking allocator. cleanup releases everything on every exit
// path.
//
// Run: RAVEN_RUNNER=odin/editor/vim_replay .raven/raven quint test \
//        odin/editor/vim_binding.qnt safe 100 60 12345

import "core:fmt"
import "core:mem"
import "core:os"
import editor ".."
import document "../../document"
import heightmap "../../heightmap"
import vim "../../vim"
import q "../../../vendor/raven/quint-odin"

// ---------------------------------------------------------------------------
// Scalar IDs: 0 = "a", 1 = LF, 2 = "é" (UTF-8 C3 A9). Anything else is -1.

ids_from_text :: proc(s: string, allocator: mem.Allocator) -> [dynamic]int {
	out := make([dynamic]int, 0, len(s), allocator)
	i := 0
	for i < len(s) {
		switch {
		case s[i] == 'a':
			append(&out, 0)
			i += 1
		case s[i] == '\n':
			append(&out, 1)
			i += 1
		case s[i] == 0xC3 && i + 1 < len(s) && s[i + 1] == 0xA9:
			append(&out, 2)
			i += 2
		case:
			append(&out, -1)
			i += 1
		}
	}
	return out
}

text_from_ids :: proc(ids: []int, allocator: mem.Allocator) -> (text: string, ok: bool) {
	buf := make([dynamic]u8, 0, len(ids) * 2, allocator)
	for id in ids {
		switch id {
		case 0:
			append(&buf, 'a')
		case 1:
			append(&buf, '\n')
		case 2:
			append(&buf, 0xC3, 0xA9)
		case:
			delete(buf)
			return "", false
		}
	}
	if len(buf) == 0 {
		delete(buf)
		return "", true
	}
	return string(buf[:]), true
}

// Raw bytes as ints (pending, prompt and Ex bytes are not document text).
ints_from_bytes :: proc(s: string, allocator: mem.Allocator) -> [dynamic]int {
	out := make([dynamic]int, 0, len(s), allocator)
	for i in 0 ..< len(s) {
		append(&out, int(s[i]))
	}
	return out
}

// ---------------------------------------------------------------------------
// Snapshots: the engine state in the model's terms.

Snap :: struct {
	text:   [dynamic]int,
	base:   [dynamic]int,
	sa:     int,
	sh:     int,
	ro:     bool,
	rev:    int,
	lines:  int,
	vh:     f32,
	scroll: f32,
	dirty:  bool,
	vf:     int,
	vt:     int,
	done:   [dynamic]string,
	undone: [dynamic]string,
	tk:     int,
	told:   int,
	tnew:   int,
	en:     bool,
	mode:   int,
	pend:   [dynamic]int,
	cnt:    int,
	pr_on:  bool,
	pr:     [dynamic]int,
	reg:    [dynamic]int,
	allow:  bool,
	shape:  int,
	msg:    bool, // the model never produces a message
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

// The model's mode codes: 0 Normal, 1 Insert, 2 Operator_Pending. Anything else is
// reported as -1 so a modal state the model cannot reach shows up as a divergence.
mode_code :: proc(m: vim.Mode) -> int {
	#partial switch m {
	case .Normal:
		return 0
	case .Insert:
		return 1
	case .Operator_Pending:
		return 2
	}
	return -1
}

snapshot :: proc(e: ^editor.Engine, allocator: mem.Allocator) -> Snap {
	s: Snap
	s.text = ids_from_text(editor.engine_text(e), allocator)
	s.base = ids_from_text(editor.engine_clean_baseline(e), allocator)
	sel := editor.engine_selection(e)
	s.sa = int(sel.anchor)
	s.sh = int(sel.head)
	s.ro = editor.engine_is_read_only(e)
	s.rev = int(editor.engine_revision(e))
	s.lines = int(heightmap.line_count(editor.engine_heightmap(e)))
	s.vh = editor.engine_viewport_height(e)
	s.scroll = editor.engine_scroll_top(e)
	s.dirty = editor.engine_is_dirty(e)
	from, to := editor.engine_visible_lines(e)
	s.vf = int(from)
	s.vt = int(to)
	s.done = stack_keys(editor.engine_history(e), true, allocator)
	s.undone = stack_keys(editor.engine_history(e), false, allocator)
	tr := editor.engine_transition(e)
	s.tk = int(tr.kind)
	s.told = int(tr.old_revision)
	s.tnew = int(tr.new_revision)
	s.en = editor.engine_vim_enabled(e)
	s.pend = make([dynamic]int, 0, 0, allocator)
	s.pr = make([dynamic]int, 0, 0, allocator)
	s.reg = make([dynamic]int, 0, 0, allocator)
	if vs, present := editor.engine_vim_snapshot(e); present {
		s.mode = mode_code(vs.mode)
		delete(s.pend)
		s.pend = ints_from_bytes(vs.pending, allocator)
		s.pr_on = vs.has_prompt
		delete(s.pr)
		s.pr = ints_from_bytes(vs.prompt_text, allocator)
		s.msg = vs.has_message
		c := &e.vims[e.vim_idx]
		s.cnt = int(c.count)
		delete(s.reg)
		s.reg = ids_from_text(string(c.register[:]), allocator)
	}
	s.allow = editor.engine_allows_text_input(e)
	s.shape = int(editor.engine_cursor_shape(e))
	return s
}

snap_destroy :: proc(s: ^Snap) {
	delete(s.text)
	delete(s.base)
	for k in s.done {
		delete(k)
	}
	for k in s.undone {
		delete(k)
	}
	delete(s.done)
	delete(s.undone)
	delete(s.pend)
	delete(s.pr)
	delete(s.reg)
	s^ = {}
}

// ---------------------------------------------------------------------------
// Typed action and expected state, decoded by hand (reviewed adapters).

Action :: struct {
	op:  string,
	k:   string,
	b:   bool,
	ins: []int,
	na:  int,
	nh:  int,
	num: int,
}

Exp_S :: struct {
	text:   []int,
	sa:     int,
	sh:     int,
	ro:     bool,
	base:   []int,
	done:   []string,
	undone: []string,
	rev:    int,
	lines:  int,
	vh:     int,
	scroll: int,
	dirty:  bool,
	vf:     int,
	vt:     int,
	tk:     int,
	told:   int,
	tnew:   int,
	en:     bool,
	mode:   int,
	pend:   []int,
	cnt:    int,
	pr_on:  bool,
	pr:     []int,
	reg:    []int,
	allow:  bool,
	shape:  int,
}

Expected :: struct {
	action: Action,
	st:     Exp_S,
	pre:    Exp_S,
	con:    bool,
	exo:    bool,
	exn:    []int,
	exa:    []int,
	ok:     bool,
}

VARS := []string{"op", "k", "b", "ins", "na", "nh", "num", "st", "pre", "con", "exo", "exn", "exa", "ok"}
S_FIELDS := []string {
	"text",
	"sa",
	"sh",
	"ro",
	"base",
	"done",
	"undone",
	"rev",
	"lines",
	"vh",
	"scroll",
	"dirty",
	"vf",
	"vt",
	"tk",
	"told",
	"tnew",
	"en",
	"mode",
	"pend",
	"cnt",
	"pr_on",
	"pr",
	"reg",
	"allow",
	"shape",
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
	s.text = decode_int_list(q.field_value(rec, "text"), a) or_return
	s.sa = q.expect_int(q.field_value(rec, "sa"), int) or_return
	s.sh = q.expect_int(q.field_value(rec, "sh"), int) or_return
	s.ro = q.expect_bool(q.field_value(rec, "ro")) or_return
	s.base = decode_int_list(q.field_value(rec, "base"), a) or_return
	s.done = decode_entries(q.field_value(rec, "done"), a) or_return
	s.undone = decode_entries(q.field_value(rec, "undone"), a) or_return
	s.rev = q.expect_int(q.field_value(rec, "rev"), int) or_return
	s.lines = q.expect_int(q.field_value(rec, "lines"), int) or_return
	s.vh = q.expect_int(q.field_value(rec, "vh"), int) or_return
	s.scroll = q.expect_int(q.field_value(rec, "scroll"), int) or_return
	s.dirty = q.expect_bool(q.field_value(rec, "dirty")) or_return
	s.vf = q.expect_int(q.field_value(rec, "vf"), int) or_return
	s.vt = q.expect_int(q.field_value(rec, "vt"), int) or_return
	s.tk = q.expect_int(q.field_value(rec, "tk"), int) or_return
	s.told = q.expect_int(q.field_value(rec, "told"), int) or_return
	s.tnew = q.expect_int(q.field_value(rec, "tnew"), int) or_return
	s.en = q.expect_bool(q.field_value(rec, "en")) or_return
	s.mode = q.expect_int(q.field_value(rec, "mode"), int) or_return
	s.pend = decode_int_list(q.field_value(rec, "pend"), a) or_return
	s.cnt = q.expect_int(q.field_value(rec, "cnt"), int) or_return
	s.pr_on = q.expect_bool(q.field_value(rec, "pr_on")) or_return
	s.pr = decode_int_list(q.field_value(rec, "pr"), a) or_return
	s.reg = decode_int_list(q.field_value(rec, "reg"), a) or_return
	s.allow = q.expect_bool(q.field_value(rec, "allow")) or_return
	s.shape = q.expect_int(q.field_value(rec, "shape"), int) or_return
	return s, nil
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.k = q.expect_string(q.field_value(row, "k")) or_return
	r.b = q.expect_bool(q.field_value(row, "b")) or_return
	r.ins = decode_int_list(q.field_value(row, "ins"), a) or_return
	r.na = q.expect_int(q.field_value(row, "na"), int) or_return
	r.nh = q.expect_int(q.field_value(row, "nh"), int) or_return
	r.num = q.expect_int(q.field_value(row, "num"), int) or_return
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	r.action = decode_action(row, a) or_return
	r.st = decode_snap(q.field_value(row, "st"), a) or_return
	r.pre = decode_snap(q.field_value(row, "pre"), a) or_return
	r.con = q.expect_bool(q.field_value(row, "con")) or_return
	r.exo = q.expect_bool(q.field_value(row, "exo")) or_return
	r.exn = decode_int_list(q.field_value(row, "exn"), a) or_return
	r.exa = decode_int_list(q.field_value(row, "exa"), a) or_return
	r.ok = q.expect_bool(q.field_value(row, "ok")) or_return
	return r, nil
}

// ---------------------------------------------------------------------------
// Implementation state

State :: struct {
	e:     editor.Engine,
	ready: bool,
	op:    string, // the op the engine just executed (a literal from the dispatch table)
	ok:    bool, // status derived from the engine's own return value
	con:   bool, // consumed, from handle_vim_key
	exo:   bool, // a command was returned
	exn:   [dynamic]int, // copied command name bytes
	exa:   [dynamic]int, // copied command argument bytes
	pre:   Snap, // captured from the engine before dispatch
}

INIT_VIEWPORT :: f32(40)

// The model's keys and the (key, ctrl) pair they dispatch as. `ok` is false for any
// string the model does not define.
key_of :: proc(k: string) -> (key: string, ctrl: bool, ok: bool) {
	switch k {
	case "h", "l", "i", "escape", "x", "p", "u", "2", "d", "z", ":", "enter":
		return k, false, true
	case "ctrl-r":
		return "r", true, true
	}
	return "", false, false
}

valid_ints :: proc(a: Action) -> bool {
	if a.na < 0 || a.na > 13 || a.nh < 0 || a.nh > 13 || len(a.ins) > 6 {
		return false
	}
	return a.num >= -1000 && a.num <= 1000
}

clear_command :: proc(s: ^State) {
	delete(s.exn)
	delete(s.exa)
	s.exn = nil
	s.exa = nil
	s.exo = false
	s.con = false
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	zero := a.k == "" && !a.b && len(a.ins) == 0 && a.na == 0 && a.nh == 0 && a.num == 0
	if a.op != "init" || !zero {
		return false
	}
	cfg := editor.config_default()
	cfg.vim_enabled = true
	if editor.engine_init(&s.e, "", cfg, context.allocator) != .None {
		return false
	}
	s.ready = true
	editor.engine_set_viewport_height(&s.e, INIT_VIEWPORT)
	s.op = "init"
	s.ok = true
	s.exn = make([dynamic]int, 0, 0, context.allocator)
	s.exa = make([dynamic]int, 0, 0, context.allocator)
	s.pre = snapshot(&s.e, context.allocator)
	return true
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	if !s.ready || !valid_ints(a) {
		return false
	}
	text, text_ok := text_from_ids(a.ins, context.allocator)
	if !text_ok {
		return false
	}
	defer if len(text) > 0 {
		delete(text)
	}
	if a.op != "key" && a.k != "" {
		return false
	}

	snap_destroy(&s.pre)
	s.pre = snapshot(&s.e, context.allocator) // actual pre-state witness
	clear_command(s)
	s.exn = make([dynamic]int, 0, 0, context.allocator)
	s.exa = make([dynamic]int, 0, 0, context.allocator)

	e := &s.e
	applied: bool
	err: editor.Error
	status := true
	switch a.op {
	case "key":
		key, ctrl, known := key_of(a.k)
		if !known {
			return false
		}
		consumed: bool
		ex: editor.Ex_Command
		has_ex: bool
		consumed, ex, has_ex, err = editor.engine_handle_vim_key(e, key, ctrl)
		s.con = consumed
		s.exo = has_ex
		if has_ex {
			// The strings borrow controller storage: copy before anything else runs.
			delete(s.exn)
			delete(s.exa)
			s.exn = ints_from_bytes(ex.name, context.allocator)
			s.exa = ints_from_bytes(ex.args, context.allocator)
		}
	case "blur":
		editor.engine_on_blur(e)
	case "enable":
		err = editor.engine_set_vim_enabled(e, a.b)
	case "set_read_only":
		editor.engine_set_read_only(e, a.b)
	case "insert":
		applied, err = editor.engine_insert_text(e, text)
		status = applied
	case "set_selection":
		editor.engine_set_selection(e, document.Selection{uint(a.na), uint(a.nh)})
	case "scroll_to":
		editor.engine_scroll_to(e, f32(a.num))
	case "load":
		err = editor.engine_set_doc(e, text)
	case:
		return false // unknown operation
	}
	if err != .None {
		return false // the model has no resource errors
	}
	s.op = a.op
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
	ok = q.check_field(diffs, name(prefix, "ro"), e.ro, a.ro) && ok
	ok = q.check_list(diffs, name(prefix, "base"), e.base, a.base[:]) && ok
	ok = q.check_list(diffs, name(prefix, "done"), e.done, a.done[:]) && ok
	ok = q.check_list(diffs, name(prefix, "undone"), e.undone, a.undone[:]) && ok
	ok = q.check_field(diffs, name(prefix, "rev"), e.rev, a.rev) && ok
	ok = q.check_field(diffs, name(prefix, "lines"), e.lines, a.lines) && ok
	ok = q.check_field(diffs, name(prefix, "vh"), f32(e.vh), a.vh) && ok
	ok = q.check_field(diffs, name(prefix, "scroll"), f32(e.scroll), a.scroll) && ok
	ok = q.check_field(diffs, name(prefix, "dirty"), e.dirty, a.dirty) && ok
	ok = q.check_field(diffs, name(prefix, "vf"), e.vf, a.vf) && ok
	ok = q.check_field(diffs, name(prefix, "vt"), e.vt, a.vt) && ok
	ok = q.check_field(diffs, name(prefix, "tk"), e.tk, a.tk) && ok
	ok = q.check_field(diffs, name(prefix, "told"), e.told, a.told) && ok
	ok = q.check_field(diffs, name(prefix, "tnew"), e.tnew, a.tnew) && ok
	ok = q.check_field(diffs, name(prefix, "en"), e.en, a.en) && ok
	ok = q.check_field(diffs, name(prefix, "mode"), e.mode, a.mode) && ok
	ok = q.check_list(diffs, name(prefix, "pend"), e.pend, a.pend[:]) && ok
	ok = q.check_field(diffs, name(prefix, "cnt"), e.cnt, a.cnt) && ok
	ok = q.check_field(diffs, name(prefix, "pr_on"), e.pr_on, a.pr_on) && ok
	ok = q.check_list(diffs, name(prefix, "pr"), e.pr, a.pr[:]) && ok
	ok = q.check_list(diffs, name(prefix, "reg"), e.reg, a.reg[:]) && ok
	ok = q.check_field(diffs, name(prefix, "allow"), e.allow, a.allow) && ok
	ok = q.check_field(diffs, name(prefix, "shape"), e.shape, a.shape) && ok
	// The model never produces a message.
	ok = q.check_field(diffs, name(prefix, "msg"), false, a.msg) && ok
	return ok
}

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	ok = q.check_field(diffs, "op", e.action.op, s.op) && ok
	ok = q.check_field(diffs, "ok", e.ok, s.ok) && ok
	ok = q.check_field(diffs, "con", e.con, s.con) && ok
	ok = q.check_field(diffs, "exo", e.exo, s.exo) && ok
	ok = q.check_list(diffs, "exn", e.exn, s.exn[:]) && ok
	ok = q.check_list(diffs, "exa", e.exa, s.exa[:]) && ok
	actual := snapshot(&s.e, context.temp_allocator)
	ok = compare_snap(diffs, "st", e.st, actual) && ok
	ok = compare_snap(diffs, "pre", e.pre, s.pre) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(s: ^State) {
	snap_destroy(&s.pre)
	delete(s.exn)
	delete(s.exa)
	if s.ready {
		editor.engine_destroy(&s.e)
	}
	s^ = {}
}

main :: proc() {
	driver := q.Driver(State, Expected, Action) {
		name            = "vim_binding",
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
