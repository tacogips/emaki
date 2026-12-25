#+build darwin
package main

// Independent real-implementation replay of odin/mac/vim_route.qnt ITF traces.
//
// Each trace gets a fresh editor.Engine (one ASCII line "aaa..." of the length chosen by
// `init`, Vim enabled and read-only as the init inputs say), a fresh ime.Session joined
// through the production msync procedures, and spies for the three owners. Every key row
// is turned into an NSEvent-equivalent vim_route.Key_Event and driven through the SAME
// procedures the macOS host calls: vim_route.deliver (decide, decode_modal, the read-only
// allowlist, dispatch_key, classify_ex, settle). The spies only count and perform the host
// effects the routing must not know about (typing, history restore, save intent). Nothing
// from the expected state ever initializes or repairs the actual state.
//
// Compared after init and after every step, against the model: the whole post-state
// (including the retained pre-state witness), the per-step owner counts, the route, denial
// and damage. The caret column is compared only while the model says it is predicted (an
// undo or redo restores a selection the model does not predict). Reached cases are reported
// by the Quint `never_*` witnesses, separately from the sampled trace count.
//
// Memory: values decoded for a step live in the driver's per-step arena. The engine, the
// session and the observed lists use context.allocator, which run_cli wraps in a tracking
// allocator. cleanup releases everything on every exit path.

import "core:mem"
import "core:os"
import "core:strings"
import "../../document"
import "../../editor"
import "../../vim"
import ime "../../../vendor/gekko/ime"
import q "../../../vendor/raven/quint-odin"
import msync "../sync"
import vr "../vim_route"

// ---------------------------------------------------------------------------
// Model value views

S_V :: struct {
	vim:    bool,
	ro:     bool,
	foc:    bool,
	marked: bool,
	mode:   int,
	n:      int,
	cur:    int,
	ck:     bool,
	us:     []int,
	rs:     []int,
	pr:     bool,
	pl:     int,
	pk:     int,
	sav:    int,
	err:    int,
}

Action :: struct {
	op:   string,
	k:    string,
	nest: bool,
	iv:   bool,
	ir:   bool,
	ifo:  bool,
	iln:  int,
}

Expected :: struct {
	action: Action,
	st:     S_V,
	pre:    S_V,
	route:  int,
	ec:     int,
	gc:     int,
	sc:     int,
	fc:     int,
	den:    bool,
	dmg:    bool,
}

VARS := []string{"op", "k", "nest", "iv", "ir", "ifo", "iln", "st", "pre", "route", "ec", "gc", "sc", "fc", "den", "dmg"}
S_FIELDS := []string{"vim", "ro", "foc", "marked", "mode", "n", "cur", "ck", "us", "rs", "pr", "pl", "pk", "sav", "err"}

decode_int_list :: proc(v: q.Value, a: mem.Allocator) -> (out: []int, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	out = q.alloc_slice(int, len(list), a) or_return
	for item, i in list {
		out[i] = q.expect_int(item, int) or_return
	}
	return out, nil
}

decode_state :: proc(v: q.Value, a: mem.Allocator) -> (s: S_V, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, S_FIELDS) or_return
	s.vim = q.expect_bool(q.field_value(rec, "vim")) or_return
	s.ro = q.expect_bool(q.field_value(rec, "ro")) or_return
	s.foc = q.expect_bool(q.field_value(rec, "foc")) or_return
	s.marked = q.expect_bool(q.field_value(rec, "marked")) or_return
	s.mode = q.expect_int(q.field_value(rec, "mode"), int) or_return
	s.n = q.expect_int(q.field_value(rec, "n"), int) or_return
	s.cur = q.expect_int(q.field_value(rec, "cur"), int) or_return
	s.ck = q.expect_bool(q.field_value(rec, "ck")) or_return
	s.us = decode_int_list(q.field_value(rec, "us"), a) or_return
	s.rs = decode_int_list(q.field_value(rec, "rs"), a) or_return
	s.pr = q.expect_bool(q.field_value(rec, "pr")) or_return
	s.pl = q.expect_int(q.field_value(rec, "pl"), int) or_return
	s.pk = q.expect_int(q.field_value(rec, "pk"), int) or_return
	s.sav = q.expect_int(q.field_value(rec, "sav"), int) or_return
	s.err = q.expect_int(q.field_value(rec, "err"), int) or_return
	return s, nil
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.k = q.expect_string(q.field_value(row, "k")) or_return
	r.nest = q.expect_bool(q.field_value(row, "nest")) or_return
	r.iv = q.expect_bool(q.field_value(row, "iv")) or_return
	r.ir = q.expect_bool(q.field_value(row, "ir")) or_return
	r.ifo = q.expect_bool(q.field_value(row, "ifo")) or_return
	r.iln = q.expect_int(q.field_value(row, "iln"), int) or_return
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	r.action = decode_action(row, a) or_return
	r.st = decode_state(q.field_value(row, "st"), a) or_return
	r.pre = decode_state(q.field_value(row, "pre"), a) or_return
	r.route = q.expect_int(q.field_value(row, "route"), int) or_return
	r.ec = q.expect_int(q.field_value(row, "ec"), int) or_return
	r.gc = q.expect_int(q.field_value(row, "gc"), int) or_return
	r.sc = q.expect_int(q.field_value(row, "sc"), int) or_return
	r.fc = q.expect_int(q.field_value(row, "fc"), int) or_return
	r.den = q.expect_bool(q.field_value(row, "den")) or_return
	r.dmg = q.expect_bool(q.field_value(row, "dmg")) or_return
	return r, nil
}

// ---------------------------------------------------------------------------
// Implementation state

State :: struct {
	eng:       editor.Engine,
	sess:      ime.Session,
	sy:        msync.Sync,
	ready:     bool,
	// fixture facts supplied by the model's inputs
	vim, ro:   bool,
	foc:       bool,
	marked:    bool,
	// host-effect spies
	sav, err:  int, // cumulative save intents and explicit diagnostics
	gekko:     int, // per step
	shortcut:  int,
	finish:    int,
	den:       bool, // a Command was refused by the read-only authority
	// per-step results
	op:        string,
	route:     int,
	ec:        int,
	dmg:       bool,
	cur_ok:    bool, // the sync after the step succeeded
	pre:       S_V,
	pre_ready: bool,
	// the retained status of the last dispatch
	denied:    bool,
}

MAX_TEXT :: 4

token_event :: proc(tok: string) -> (ev: vr.Key_Event, ok: bool) {
	switch tok {
	case "escape":
		return {chars = "\x1b", key_code = vr.KEY_ESCAPE}, true
	case "ctrl-lb":
		return {chars = "[", key_code = 33, control = true}, true
	case "ctrl-r":
		return {chars = "r", key_code = 15, control = true}, true
	case "enter":
		return {chars = "\r", key_code = vr.KEY_RETURN}, true
	case "cmd-z":
		return {chars = "z", key_code = 6, command = true}, true
	case "cmd-s":
		return {chars = "s", key_code = 1, command = true}, true
	case "cmd-y":
		return {chars = "y", key_code = 16, command = true}, true
	case "i", "d", "h", "l", "x", "u", "q", ":", "w":
		return {chars = tok}, true
	}
	return {}, false
}

is_print :: proc(tok: string) -> bool {
	switch tok {
	case "i", "d", "h", "l", "x", "u", "q", ":", "w":
		return true
	}
	return false
}

// ---- spies: the host effects of the three owners ----------------------------------------

Spy_Ctx :: struct {
	s:   ^State,
	tok: string,
}

spy_shortcut :: proc(user: rawptr, ev: vr.Key_Event) {
	c := (^Spy_Ctx)(user)
	s := c.s
	s.shortcut += 1
	switch c.tok {
	case "cmd-y":
		return // unknown combination: stays with AppKit
	case "cmd-z":
		if editor.engine_is_read_only(&s.eng) {
			s.den = true
			return
		}
		if _, err := editor.engine_undo(&s.eng); err == .None {
			s.cur_ok = msync.after_restore(&s.sy)
		} else {
			s.cur_ok = false
		}
	case "cmd-s":
		if editor.engine_is_read_only(&s.eng) {
			s.den = true
			return
		}
		s.sav += 1
	}
}

spy_gekko :: proc(user: rawptr, ev: vr.Key_Event) {
	c := (^Spy_Ctx)(user)
	s := c.s
	s.gekko += 1
	// One interpretation: a printable key becomes one history step through the production
	// replacement path; everything else (Enter, Ctrl-r, Escape of a live mark) is the input
	// method's and does nothing here. A live mark makes the input method own the key.
	if !is_print(c.tok) || s.marked || editor.engine_is_read_only(&s.eng) {
		return
	}
	if msync.replace_selection(&s.sy, c.tok, .Input_Paste) != .None {
		s.cur_ok = false
	}
}

spy_finish_mark :: proc(user: rawptr) -> bool {
	c := (^Spy_Ctx)(user)
	c.s.finish += 1
	c.s.marked = false
	return true
}

// ---- observation ------------------------------------------------------------------------

mode_code :: proc(m: vim.Mode) -> int {
	switch m {
	case .Normal:
		return 0
	case .Insert:
		return 1
	case .Operator_Pending:
		return 2
	case .Replace, .Visual, .Visual_Line:
		return 90 // unreachable from the model's alphabet: never equal
	}
	return 99
}

observe :: proc(s: ^State, allocator: mem.Allocator) -> S_V {
	o: S_V
	o.vim = editor.engine_vim_enabled(&s.eng)
	o.ro = editor.engine_is_read_only(&s.eng)
	o.foc = s.foc
	o.marked = s.marked
	text := editor.engine_text(&s.eng)
	o.n = len(text)
	o.cur = int(editor.engine_selection(&s.eng).head)
	h := editor.engine_history(&s.eng)
	// Only the live entries: eviction leaves dead slots in the raw arrays. Index 0 is the oldest.
	undo_depth := int(document.history_undo_depth(h))
	us := make([dynamic]int, 0, undo_depth, allocator)
	for i := undo_depth - 1; i >= 0; i -= 1 { // newest first = next undo
		e, _ := document.history_undo_at(h, uint(i))
		append(&us, len(e.before_doc))
	}
	redo_depth := int(document.history_redo_depth(h))
	rs := make([dynamic]int, 0, redo_depth, allocator)
	for i := redo_depth - 1; i >= 0; i -= 1 { // newest first = next redo
		e, _ := document.history_redo_at(h, uint(i))
		append(&rs, len(e.after_doc))
	}
	o.us = us[:]
	o.rs = rs[:]
	if snap, present := editor.engine_vim_snapshot(&s.eng); present {
		o.mode = mode_code(snap.mode)
		o.pr = snap.has_prompt
		o.pl = len(snap.prompt_text)
		switch {
		case !snap.has_prompt || len(snap.prompt_text) == 0:
			o.pk = 0
		case snap.prompt_text == "w":
			o.pk = 1
		case snap.prompt_text == "q":
			o.pk = 2
		case:
			o.pk = 3
		}
	}
	o.sav = s.sav
	o.err = s.err
	return o
}

// Whether the observed caret is compared: only while the model predicts it. The model's
// `ck` is not an implementation fact, so it is never compared itself.
compare_state :: proc(diffs: ^[dynamic]q.Field_Diff, prefix: string, e, a: S_V) -> bool {
	n :: proc(prefix, field: string) -> string {
		return strings.concatenate({prefix, ".", field}, context.temp_allocator)
	}
	ok := true
	ok = q.check_field(diffs, n(prefix, "vim"), e.vim, a.vim) && ok
	ok = q.check_field(diffs, n(prefix, "ro"), e.ro, a.ro) && ok
	ok = q.check_field(diffs, n(prefix, "foc"), e.foc, a.foc) && ok
	ok = q.check_field(diffs, n(prefix, "marked"), e.marked, a.marked) && ok
	ok = q.check_field(diffs, n(prefix, "n"), e.n, a.n) && ok
	if e.ck {
		ok = q.check_field(diffs, n(prefix, "cur"), e.cur, a.cur) && ok
	} else if a.cur > a.n {
		ok = q.check_field(diffs, n(prefix, "cur<=n"), true, false) && ok
	}
	ok = q.check_list(diffs, n(prefix, "us"), e.us, a.us) && ok
	ok = q.check_list(diffs, n(prefix, "rs"), e.rs, a.rs) && ok
	if e.vim {
		ok = q.check_field(diffs, n(prefix, "mode"), e.mode, a.mode) && ok
		ok = q.check_field(diffs, n(prefix, "pr"), e.pr, a.pr) && ok
		ok = q.check_field(diffs, n(prefix, "pl"), e.pl, a.pl) && ok
		ok = q.check_field(diffs, n(prefix, "pk"), e.pk, a.pk) && ok
	} else {
		ok = q.check_field(diffs, n(prefix, "mode"), e.mode, 0) && ok
	}
	ok = q.check_field(diffs, n(prefix, "sav"), e.sav, a.sav) && ok
	ok = q.check_field(diffs, n(prefix, "err"), e.err, a.err) && ok
	return ok
}

// ---- driver procedures ------------------------------------------------------------------

apply_init :: proc(s: ^State, a: Action) -> bool {
	if a.op != "init" || a.k != "" || a.nest || a.iln < 0 || a.iln > MAX_TEXT {
		return false
	}
	buf: [MAX_TEXT]u8
	for i in 0 ..< a.iln {
		buf[i] = 'a'
	}
	cfg := editor.config_default()
	cfg.vim_enabled = a.iv
	cfg.read_only = a.ir
	if editor.engine_init(&s.eng, string(buf[:a.iln]), cfg, context.allocator) != .None {
		return false
	}
	msync.init(&s.sy, &s.eng, &s.sess, nil, nil, context.allocator)
	if msync.start(&s.sy, ime.Hooks{}) != .None {
		editor.engine_destroy(&s.eng)
		s.sy = {}
		return false
	}
	s.ready = true
	s.vim, s.ro, s.foc = a.iv, a.ir, a.ifo
	s.op = "init"
	s.pre = observe(s, context.allocator)
	s.pre_ready = true
	return true
}

reset_step :: proc(s: ^State) {
	s.gekko, s.shortcut, s.finish = 0, 0, 0
	s.den = false
	s.denied = false
	s.ec = 0
	s.route = 0
	s.dmg = false
	s.cur_ok = true
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	if !s.ready || s.sy.dead {
		return false
	}
	if a.iv != s.vim || a.ir != s.ro || a.ifo != s.foc || a.iln < 0 || a.iln > MAX_TEXT {
		return false // the init inputs are constants of a trace
	}
	if s.pre_ready {
		delete(s.pre.us)
		delete(s.pre.rs)
	}
	s.pre = observe(s, context.allocator)
	s.pre_ready = true
	reset_step(s)

	switch a.op {
	case "key":
		ev, ok := token_event(a.k)
		if !ok {
			return false
		}
		ctx := Spy_Ctx{s, a.k}
		deps := vr.Deps {
			user        = &ctx,
			shortcut    = spy_shortcut,
			gekko       = spy_gekko,
			finish_mark = spy_finish_mark,
		}
		facts := vr.Facts {
			has_event   = true,
			alive       = true,
			nested      = a.nest,
			busy        = false,
			vim         = editor.engine_vim_enabled(&s.eng),
			focused     = s.foc,
			command     = ev.command,
			marked      = s.marked,
			allows_text = editor.engine_allows_text_input(&s.eng),
		}
		out := vr.deliver(&s.eng, &s.sy, facts, ev, deps)
		s.route = int(out.route)
		if !out.sync_ok {
			return false
		}
		if out.route == .Engine {
			d := out.dispatch
			if d.err != .None {
				return false // the model has no engine errors
			}
			s.ec = 1 if d.ran else 0
			s.denied = d.denied
			switch d.ex {
			case .None:
			case .Save:
				s.sav += 1
			case .Format:
				return false // the standalone host never enables formatting
			case .Read_Only, .Unsupported:
				s.err += 1
			}
			s.dmg = true // the host requests damage for every engine delivery
		}
		s.op = "key"
	case "mark":
		// Whether a composition mark is live is a fact supplied by the input method; the
		// fixture records it and the routing consumes it.
		switch a.k {
		case "on":
			s.marked = true
		case "off":
			s.marked = false
		case:
			return false
		}
		if a.nest {
			return false
		}
		s.op = "mark"
	case "blur":
		if a.k != "" || a.nest {
			return false
		}
		if s.marked {
			s.finish += 1
			s.marked = false
		}
		editor.engine_on_blur(&s.eng)
		s.dmg = true
		s.op = "blur"
	case:
		return false // unknown or malformed rows (including a second init) are rejected
	}
	return s.cur_ok && !s.sy.dead
}

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	ok = q.check_field(diffs, "op", e.action.op, s.op) && ok
	actual := observe(s, context.temp_allocator)
	ok = compare_state(diffs, "st", e.st, actual) && ok
	ok = compare_state(diffs, "pre", e.pre, s.pre) && ok
	if e.action.op != "init" {
		ok = q.check_field(diffs, "route", e.route, s.route) && ok
		ok = q.check_field(diffs, "ec", e.ec, s.ec) && ok
		ok = q.check_field(diffs, "gc", e.gc, s.gekko) && ok
		ok = q.check_field(diffs, "sc", e.sc, s.shortcut) && ok
		ok = q.check_field(diffs, "fc", e.fc, s.finish) && ok
		ok = q.check_field(diffs, "den", e.den, s.denied || s.den) && ok
		ok = q.check_field(diffs, "dmg", e.dmg, s.dmg) && ok
	}
	return ok
}

action_name :: proc(a: Action) -> string {
	if a.op == "key" {
		return strings.concatenate({"key:", a.k, "/nest=", "1" if a.nest else "0"}, context.temp_allocator)
	}
	return a.op
}

cleanup :: proc(s: ^State) {
	if s.pre_ready {
		delete(s.pre.us)
		delete(s.pre.rs)
	}
	if s.ready {
		msync.destroy(&s.sy)
		ime.session_destroy(&s.sess)
		editor.engine_destroy(&s.eng)
	}
	s^ = {}
}

main :: proc() {
	driver := q.Driver(State, Expected, Action) {
		name            = "vim_route",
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
