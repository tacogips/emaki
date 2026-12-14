package main

// Independent real-controller replay of odin/vim/vim.qnt ITF traces.
//
// Each trace gets a fresh vim.Controller and document.Document built from the
// row-0 `ins` text. The only inputs are the decoded action fields; nothing from
// the expected state initializes or repairs the controller. Before every step the
// actual pre-state is observed from the controller, the action is dispatched
// through the public API, and the host contract of vim.odin is applied literally:
// Move sets the selection, Replace applies one edit through
// document.document_apply_edit and sets the explicit selection, and both
// selection endpoints are then floored independently with
// document.document_clamp_char_boundary. The post-state is derived from
// controller and document queries (bytes -> scalar IDs, byte strings -> key
// lists) and compared with every model variable, including the raw effect.
//
// Scalar IDs: 0 "a", 1 LF, 2 "é", 3 " ", 4 ".", 5 "中"; anything else is -1 and
// never matches the model.
//
// Memory: values decoded for a step live in the driver's per-step arena. The
// controller, document and the retained pre-observation use context.allocator,
// which run_cli wraps in a tracking allocator. cleanup releases everything.

import "core:mem"
import "core:os"
import "core:strings"
import "core:unicode/utf8"
import document "../../document"
import q "../../../vendor/raven/quint-odin"
import vim ".."

// ---------------------------------------------------------------------------
// Text <-> scalar IDs and key lists

ids_from_text :: proc(s: string, allocator: mem.Allocator) -> []int {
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
		case s[i] == ' ':
			append(&out, 3)
			i += 1
		case s[i] == '.':
			append(&out, 4)
			i += 1
		case s[i] == 0xC3 && i + 1 < len(s) && s[i + 1] == 0xA9:
			append(&out, 2)
			i += 2
		case s[i] == 0xE4 && i + 2 < len(s) && s[i + 1] == 0xB8 && s[i + 2] == 0xAD:
			append(&out, 5)
			i += 3
		case:
			append(&out, -1)
			i += 1
		}
	}
	return out[:]
}

// Builds the UTF-8 text of `ids`; ok is false for an ID outside 0..5.
text_from_ids :: proc(ids: []int, allocator: mem.Allocator) -> (text: string, ok: bool) {
	buf := make([dynamic]u8, 0, len(ids) * 3, allocator)
	for id in ids {
		switch id {
		case 0:
			append(&buf, 'a')
		case 1:
			append(&buf, '\n')
		case 2:
			append(&buf, 0xC3, 0xA9)
		case 3:
			append(&buf, ' ')
		case 4:
			append(&buf, '.')
		case 5:
			append(&buf, 0xE4, 0xB8, 0xAD)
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

// One string per scalar (prompt buffers, search queries, Ex names and arguments).
runes_list :: proc(s: string, allocator: mem.Allocator) -> []string {
	out := make([dynamic]string, 0, len(s), allocator)
	i := 0
	for i < len(s) {
		_, w := utf8.decode_rune_in_string(s[i:])
		append(&out, strings.clone(s[i:i + w], allocator))
		i += w
	}
	return out[:]
}

// One string per byte (the pending prefix is ASCII).
bytes_list :: proc(s: string, allocator: mem.Allocator) -> []string {
	out := make([dynamic]string, 0, len(s), allocator)
	for i in 0 ..< len(s) {
		append(&out, strings.clone(s[i:i + 1], allocator))
	}
	return out[:]
}

free_strings :: proc(l: []string, allocator: mem.Allocator) {
	for s in l {
		delete(s, allocator)
	}
	delete(l, allocator)
}

// ---------------------------------------------------------------------------
// Observations in the model's terms

Msg_V :: struct {
	k: int,
	n: int,
	q: []string,
}

Obs :: struct {
	// api_ok: the public queries (mode, cursor_shape, allows_text_input, snapshot)
	// agree with the raw fields and with the model's independent tables. It is a
	// driver-side check, never decoded from ITF, so compare_obs does not read it.
	api_ok: bool,
	text: []int,
	sa:   int,
	sh:   int,
	mode: int,
	pend: []string,
	cnt:  int,
	pa:   bool,
	pk:   int,
	pb:   []string,
	msg:  Msg_V,
	va:   bool,
	vanc: int,
	reg:  []int,
	lw:   bool,
	hs:   bool,
	sk:   int,
	sq:   []string,
}

Eff_V :: struct {
	k:    int,
	a:    int,
	h:    int,
	f:    int,
	t:    int,
	ins:  []int,
	na:   int,
	nh:   int,
	name: []string,
	args: []string,
}

PREFIX_YANK :: " line(s) yanked"
PREFIX_MISS :: "Pattern not found: "

parse_message :: proc(has: bool, msg: string, allocator: mem.Allocator) -> Msg_V {
	if !has {
		return {}
	}
	if strings.has_prefix(msg, PREFIX_MISS) {
		return {k = 2, q = runes_list(msg[len(PREFIX_MISS):], allocator)}
	}
	if strings.has_suffix(msg, PREFIX_YANK) {
		digits := msg[:len(msg) - len(PREFIX_YANK)]
		n := 0
		valid := len(digits) > 0 && len(digits) < 9
		for ch in digits {
			if ch < '0' || ch > '9' {
				valid = false
				break
			}
			n = n * 10 + int(ch - '0')
		}
		if valid {
			return {k = 1, n = n}
		}
	}
	return {k = -1} // unrecognized message: never equal to the model
}

observe :: proc(c: ^vim.Controller, doc: ^document.Document, sel: document.Selection, allocator: mem.Allocator) -> Obs {
	o: Obs
	o.text = ids_from_text(document.document_text(doc), allocator)
	o.sa = int(sel.anchor)
	o.sh = int(sel.head)
	o.mode = int(c.mode)
	o.pend = bytes_list(string(c.pending[:]), allocator)
	o.cnt = int(c.count)
	o.pa = c.prompt_active
	o.pk = int(c.prompt_kind)
	o.pb = runes_list(string(c.prompt_buf[:]), allocator)
	o.msg = parse_message(c.has_message, string(c.message[:]), allocator)
	o.va = c.has_anchor
	o.vanc = int(c.anchor)
	o.reg = ids_from_text(string(c.register[:]), allocator)
	o.lw = c.linewise
	o.hs = c.has_search
	o.sk = int(c.search_kind)
	o.sq = runes_list(string(c.search[:]), allocator)
	o.api_ok = api_consistent(c)
	return o
}

// Cross-checks the public query procedures against the raw fields the replay reads.
// Cursor shapes and text-input permission are compared with literal tables written
// from the model (Insert: bar; Replace and operator-pending: underline; others:
// block; typing allowed only in Insert/Replace with no open prompt).
api_consistent :: proc(c: ^vim.Controller) -> bool {
	snap := vim.snapshot(c)
	shape: vim.Cursor_Shape
	switch c.mode {
	case .Insert:
		shape = .Bar
	case .Replace, .Operator_Pending:
		shape = .Underline
	case .Normal, .Visual, .Visual_Line:
		shape = .Block
	}
	typing := !c.prompt_active && (c.mode == .Insert || c.mode == .Replace)
	ok := vim.mode(c) == c.mode && snap.mode == c.mode
	ok = ok && snap.pending == string(c.pending[:])
	ok = ok && snap.has_prompt == c.prompt_active && snap.prompt_kind == c.prompt_kind
	ok = ok && snap.prompt_text == string(c.prompt_buf[:])
	ok = ok && snap.has_message == c.has_message && snap.message == string(c.message[:])
	ok = ok && snap.cursor_shape == shape && vim.cursor_shape(c) == shape
	ok = ok && vim.allows_text_input(c) == typing
	return ok
}

obs_destroy :: proc(o: ^Obs, allocator: mem.Allocator) {
	delete(o.text, allocator)
	free_strings(o.pend, allocator)
	free_strings(o.pb, allocator)
	free_strings(o.msg.q, allocator)
	delete(o.reg, allocator)
	free_strings(o.sq, allocator)
	o^ = {}
}

// Copies the raw effect before the host touches the document (insert/name/args are
// borrowed from controller storage).
effect_view :: proc(e: vim.Effect, allocator: mem.Allocator) -> Eff_V {
	v: Eff_V
	switch e.kind {
	case .None:
	case .Move:
		v.k = 1
		v.a = int(e.selection.anchor)
		v.h = int(e.selection.head)
	case .Replace:
		v.k = 2
		v.f = int(e.from)
		v.t = int(e.to)
		v.ins = ids_from_text(e.insert, allocator)
		v.na = int(e.next_sel.anchor)
		v.nh = int(e.next_sel.head)
	case .Undo:
		v.k = 3
	case .Redo:
		v.k = 4
	case .Ex_Command:
		v.k = 5
		v.name = runes_list(e.name, allocator)
		v.args = runes_list(e.args, allocator)
	}
	return v
}

eff_destroy :: proc(e: ^Eff_V, allocator: mem.Allocator) {
	delete(e.ins, allocator)
	free_strings(e.name, allocator)
	free_strings(e.args, allocator)
	e^ = {}
}

// ---------------------------------------------------------------------------
// Typed action and expected state, decoded by hand (reviewed adapters).

Action :: struct {
	op:   string,
	key:  string,
	ctrl: bool,
	ia:   int,
	ih:   int,
	ins:  []int,
}

Expected :: struct {
	action: Action,
	st:     Obs,
	pre:    Obs,
	con:    bool,
	eff:    Eff_V,
}

VARS := []string{"op", "key", "ctrl", "ia", "ih", "ins", "st", "pre", "con", "eff"}
S_FIELDS := []string {
	"text",
	"sa",
	"sh",
	"mode",
	"pend",
	"cnt",
	"pa",
	"pk",
	"pb",
	"msg",
	"va",
	"vanc",
	"reg",
	"lw",
	"hs",
	"sk",
	"sq",
}
MSG_FIELDS := []string{"k", "n", "q"}
EFF_FIELDS := []string{"k", "a", "h", "f", "t", "ins", "na", "nh", "name", "args"}

decode_int_list :: proc(v: q.Value, a: mem.Allocator) -> (out: []int, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	out = q.alloc_slice(int, len(list), a) or_return
	for item, i in list {
		out[i] = q.expect_int(item, int) or_return
	}
	return out, nil
}

decode_str_list :: proc(v: q.Value, a: mem.Allocator) -> (out: []string, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	out = q.alloc_slice(string, len(list), a) or_return
	for item, i in list {
		out[i] = q.expect_string(item) or_return
	}
	return out, nil
}

decode_msg :: proc(v: q.Value, a: mem.Allocator) -> (m: Msg_V, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, MSG_FIELDS) or_return
	m.k = q.expect_int(q.field_value(rec, "k"), int) or_return
	m.n = q.expect_int(q.field_value(rec, "n"), int) or_return
	m.q = decode_str_list(q.field_value(rec, "q"), a) or_return
	return m, nil
}

decode_state :: proc(v: q.Value, a: mem.Allocator) -> (s: Obs, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, S_FIELDS) or_return
	s.text = decode_int_list(q.field_value(rec, "text"), a) or_return
	s.sa = q.expect_int(q.field_value(rec, "sa"), int) or_return
	s.sh = q.expect_int(q.field_value(rec, "sh"), int) or_return
	s.mode = q.expect_int(q.field_value(rec, "mode"), int) or_return
	s.pend = decode_str_list(q.field_value(rec, "pend"), a) or_return
	s.cnt = q.expect_int(q.field_value(rec, "cnt"), int) or_return
	s.pa = q.expect_bool(q.field_value(rec, "pa")) or_return
	s.pk = q.expect_int(q.field_value(rec, "pk"), int) or_return
	s.pb = decode_str_list(q.field_value(rec, "pb"), a) or_return
	s.msg = decode_msg(q.field_value(rec, "msg"), a) or_return
	s.va = q.expect_bool(q.field_value(rec, "va")) or_return
	s.vanc = q.expect_int(q.field_value(rec, "vanc"), int) or_return
	s.reg = decode_int_list(q.field_value(rec, "reg"), a) or_return
	s.lw = q.expect_bool(q.field_value(rec, "lw")) or_return
	s.hs = q.expect_bool(q.field_value(rec, "hs")) or_return
	s.sk = q.expect_int(q.field_value(rec, "sk"), int) or_return
	s.sq = decode_str_list(q.field_value(rec, "sq"), a) or_return
	return s, nil
}

decode_eff :: proc(v: q.Value, a: mem.Allocator) -> (e: Eff_V, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, EFF_FIELDS) or_return
	e.k = q.expect_int(q.field_value(rec, "k"), int) or_return
	e.a = q.expect_int(q.field_value(rec, "a"), int) or_return
	e.h = q.expect_int(q.field_value(rec, "h"), int) or_return
	e.f = q.expect_int(q.field_value(rec, "f"), int) or_return
	e.t = q.expect_int(q.field_value(rec, "t"), int) or_return
	e.ins = decode_int_list(q.field_value(rec, "ins"), a) or_return
	e.na = q.expect_int(q.field_value(rec, "na"), int) or_return
	e.nh = q.expect_int(q.field_value(rec, "nh"), int) or_return
	e.name = decode_str_list(q.field_value(rec, "name"), a) or_return
	e.args = decode_str_list(q.field_value(rec, "args"), a) or_return
	return e, nil
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.key = q.expect_string(q.field_value(row, "key")) or_return
	r.ctrl = q.expect_bool(q.field_value(row, "ctrl")) or_return
	r.ia = q.expect_int(q.field_value(row, "ia"), int) or_return
	r.ih = q.expect_int(q.field_value(row, "ih"), int) or_return
	r.ins = decode_int_list(q.field_value(row, "ins"), a) or_return
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	r.action = decode_action(row, a) or_return
	r.st = decode_state(q.field_value(row, "st"), a) or_return
	r.pre = decode_state(q.field_value(row, "pre"), a) or_return
	r.con = q.expect_bool(q.field_value(row, "con")) or_return
	r.eff = decode_eff(q.field_value(row, "eff"), a) or_return
	return r, nil
}

// ---------------------------------------------------------------------------
// Implementation state

State :: struct {
	c:         vim.Controller,
	doc:       document.Document,
	sel:       document.Selection,
	ctrl_up:   bool, // controller initialized
	doc_up:    bool, // document initialized
	op:        string, // the op the controller just executed (a literal from the dispatch table)
	consumed:  bool,
	eff:       Eff_V, // raw effect of the last step
	pre:       Obs, // observed from the controller before dispatch
	pre_ready: bool,
}

MAX_SEL :: 16
MAX_INS :: 8
MAX_KEY :: 16

clamp_sel :: proc(s: ^State, anchor, head: uint) -> document.Selection {
	return {
		anchor = document.document_clamp_char_boundary(&s.doc, anchor),
		head = document.document_clamp_char_boundary(&s.doc, head),
	}
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	zero := a.key == "" && !a.ctrl && a.ia == 0 && a.ih == 0
	if a.op != "init" || !zero || len(a.ins) > MAX_INS {
		return false
	}
	text, text_ok := text_from_ids(a.ins, context.allocator)
	if !text_ok {
		return false
	}
	defer if len(text) > 0 {
		delete(text)
	}
	if document.document_init(&s.doc, text, context.allocator) != .None {
		return false
	}
	s.doc_up = true
	if vim.controller_init(&s.c, context.allocator) != .None {
		return false
	}
	s.ctrl_up = true
	s.sel = {}
	s.op = "init"
	s.consumed = false
	s.pre = observe(&s.c, &s.doc, s.sel, context.allocator)
	s.pre_ready = true
	return true
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	if !s.ctrl_up || !s.doc_up || a.ia < 0 || a.ia > MAX_SEL || a.ih < 0 || a.ih > MAX_SEL {
		return false
	}
	if len(a.key) > MAX_KEY || (a.op != "host_edit" && len(a.ins) != 0) {
		return false
	}

	if s.pre_ready {
		obs_destroy(&s.pre, context.allocator)
	}
	eff_destroy(&s.eff, context.allocator)
	s.pre = observe(&s.c, &s.doc, s.sel, context.allocator) // actual pre-state witness
	s.pre_ready = true
	s.consumed = false
	s.op = "" // set to a literal by the accepted branch only; never aliases decoded data

	switch a.op {
	case "key":
		if a.ia != 0 || a.ih != 0 {
			return false
		}
		consumed, eff, err := vim.handle_key(&s.c, a.key, a.ctrl, &s.doc, s.sel)
		if err != .None {
			return false // the model has no input or resource errors
		}
		s.op = "key"
		s.consumed = consumed
		s.eff = effect_view(eff, context.allocator)
		switch eff.kind {
		case .None, .Undo, .Redo, .Ex_Command:
		case .Move:
			s.sel = clamp_sel(s, eff.selection.anchor, eff.selection.head)
		case .Replace:
			applied, derr := document.document_apply_edit(&s.doc, document.Edit{eff.from, eff.to, eff.insert})
			if !applied || derr != .None {
				return false
			}
			s.sel = clamp_sel(s, eff.next_sel.anchor, eff.next_sel.head)
		}
	case "escape_state":
		if a.key != "" || a.ctrl || a.ia != 0 || a.ih != 0 {
			return false
		}
		vim.handle_escape(&s.c)
		s.op = "escape_state"
	case "boundary":
		if a.key != "" || a.ctrl || a.ia != 0 || a.ih != 0 {
			return false
		}
		vim.on_document_boundary(&s.c)
		s.op = "boundary"
	case "blur":
		if a.key != "" || a.ctrl || a.ia != 0 || a.ih != 0 {
			return false
		}
		vim.blur(&s.c)
		s.op = "blur"
	case "tap":
		if a.key != "" || a.ctrl || a.ia != 0 || a.ih != 0 {
			return false
		}
		vim.tap_mode(&s.c)
		s.op = "tap"
	case "select":
		if a.key != "" || a.ctrl {
			return false
		}
		s.sel = clamp_sel(s, uint(a.ia), uint(a.ih))
		s.op = "select"
	case "host_edit":
		// An edit made by the host behind the controller's back: the controller is
		// not told, so a live visual anchor can go stale. Endpoints are floored
		// independently, the span between them is replaced and the selection collapses
		// after the insertion (a boundary by construction).
		if a.key != "" || a.ctrl {
			return false
		}
		lo, hi := min(a.ia, a.ih), max(a.ia, a.ih)
		from := document.document_clamp_char_boundary(&s.doc, uint(lo))
		to := document.document_clamp_char_boundary(&s.doc, uint(hi))
		text, text_ok := text_from_ids(a.ins, context.temp_allocator)
		if !text_ok {
			return false
		}
		applied, derr := document.document_apply_edit(&s.doc, document.Edit{from, to, text})
		if !applied || derr != .None {
			return false
		}
		at := from + uint(len(text))
		s.sel = clamp_sel(s, at, at)
		s.op = "host_edit"
	case:
		return false // unknown operation (including a second init)
	}
	return true
}

compare_obs :: proc(diffs: ^[dynamic]q.Field_Diff, prefix: string, e, a: Obs) -> bool {
	ok := true
	n :: proc(prefix, field: string) -> string {
		return strings.concatenate({prefix, ".", field}, context.temp_allocator)
	}
	ok = q.check_list(diffs, n(prefix, "text"), e.text, a.text) && ok
	ok = q.check_field(diffs, n(prefix, "sa"), e.sa, a.sa) && ok
	ok = q.check_field(diffs, n(prefix, "sh"), e.sh, a.sh) && ok
	ok = q.check_field(diffs, n(prefix, "mode"), e.mode, a.mode) && ok
	ok = q.check_list(diffs, n(prefix, "pend"), e.pend, a.pend) && ok
	ok = q.check_field(diffs, n(prefix, "cnt"), e.cnt, a.cnt) && ok
	ok = q.check_field(diffs, n(prefix, "pa"), e.pa, a.pa) && ok
	ok = q.check_field(diffs, n(prefix, "pk"), e.pk, a.pk) && ok
	ok = q.check_list(diffs, n(prefix, "pb"), e.pb, a.pb) && ok
	ok = q.check_field(diffs, n(prefix, "msg.k"), e.msg.k, a.msg.k) && ok
	ok = q.check_field(diffs, n(prefix, "msg.n"), e.msg.n, a.msg.n) && ok
	ok = q.check_list(diffs, n(prefix, "msg.q"), e.msg.q, a.msg.q) && ok
	ok = q.check_field(diffs, n(prefix, "va"), e.va, a.va) && ok
	ok = q.check_field(diffs, n(prefix, "vanc"), e.vanc, a.vanc) && ok
	ok = q.check_list(diffs, n(prefix, "reg"), e.reg, a.reg) && ok
	ok = q.check_field(diffs, n(prefix, "lw"), e.lw, a.lw) && ok
	ok = q.check_field(diffs, n(prefix, "hs"), e.hs, a.hs) && ok
	ok = q.check_field(diffs, n(prefix, "sk"), e.sk, a.sk) && ok
	ok = q.check_list(diffs, n(prefix, "sq"), e.sq, a.sq) && ok
	return ok
}

compare_eff :: proc(diffs: ^[dynamic]q.Field_Diff, e, a: Eff_V) -> bool {
	ok := true
	ok = q.check_field(diffs, "eff.k", e.k, a.k) && ok
	ok = q.check_field(diffs, "eff.a", e.a, a.a) && ok
	ok = q.check_field(diffs, "eff.h", e.h, a.h) && ok
	ok = q.check_field(diffs, "eff.f", e.f, a.f) && ok
	ok = q.check_field(diffs, "eff.t", e.t, a.t) && ok
	ok = q.check_list(diffs, "eff.ins", e.ins, a.ins) && ok
	ok = q.check_field(diffs, "eff.na", e.na, a.na) && ok
	ok = q.check_field(diffs, "eff.nh", e.nh, a.nh) && ok
	ok = q.check_list(diffs, "eff.name", e.name, a.name) && ok
	ok = q.check_list(diffs, "eff.args", e.args, a.args) && ok
	return ok
}

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	ok = q.check_field(diffs, "op", e.action.op, s.op) && ok
	ok = q.check_field(diffs, "con", e.con, s.consumed) && ok
	ok = compare_eff(diffs, e.eff, s.eff) && ok
	actual := observe(&s.c, &s.doc, s.sel, context.temp_allocator)
	ok = compare_obs(diffs, "st", e.st, actual) && ok
	ok = compare_obs(diffs, "pre", e.pre, s.pre) && ok
	ok = q.check_field(diffs, "st.api_ok", true, actual.api_ok) && ok
	ok = q.check_field(diffs, "pre.api_ok", true, s.pre.api_ok) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	if a.op == "key" {
		return strings.concatenate({"key:", a.key, "/ctrl=", "1" if a.ctrl else "0"}, context.temp_allocator)
	}
	return a.op
}

cleanup :: proc(s: ^State) {
	if s.pre_ready {
		obs_destroy(&s.pre, context.allocator)
	}
	eff_destroy(&s.eff, context.allocator)
	if s.ctrl_up {
		vim.controller_destroy(&s.c)
	}
	if s.doc_up {
		document.document_destroy(&s.doc)
	}
	s^ = {}
}

main :: proc() {
	driver := q.Driver(State, Expected, Action) {
		name            = "vim",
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
