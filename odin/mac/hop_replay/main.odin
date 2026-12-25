#+build darwin
package main

// Independent real-implementation replay of odin/mac/hop_route.qnt ITF traces.
//
// Each trace gets a fresh editor.Engine (the bounded fixture document chosen by `init`), a real
// ui.Window, Metal renderer, metalview.View and approved hop.Controller, and a frame ledger.
// Every key row is turned into the NSEvent-equivalent hop_route.Key_Event and driven through
// the SAME procedures the macOS host calls: classify, decode_scalar, owned_repeat_of, decide,
// own_end (which mutates nothing for an unavailable delivery), apply (start, feed), sync and cancel. The spies only count what the routing must
// not know about: the ordinary editor path, the mapped command and the host's presentation
// invalidation. Frames are real: every draw encodes through controller_encode into an
// offscreen texture and the GPU is waited on, but the token is reported to the controller only
// by the model's `complete` action, so the model's ledger of outstanding frames is a real
// bounded queue of tokens. Nothing from the expected state initializes or repairs the actual
// state. The only values read from an action row are its inputs: key token, repeat flag,
// nested flag, the fixture and the select target.
//
// Compared after init and after every step against the model: the whole post-state, the
// retained pre-state, the per-step owner counts, consumption, presentation change, jump and
// the geometry preparation.
//
// Modeling choices (see hop_docs/tests.md): every token has its own fake physical key code, so
// the model's consumed-key identity (the token) and the host's (the key code) coincide; the
// damage generation is the view's damage_gen relative to its value after the warm-up frame;
// `geo` is "the engine revision differs from the revision of the last prepare".
//
// Memory: values decoded for a step live in the driver's per-step arena. The engine, the
// view and the controller use context.allocator, which run_cli wraps in a tracking allocator.
// cleanup releases everything on every exit path.

import "core:mem"
import "core:os"
import "core:strings"
import "../../document"
import "../../editor"
import "../../hop"
import mv "../../metalview"
import gt "../../../vendor/gekko/gputest"
import ui "../../../vendor/gekko/ui"
import q "../../../vendor/raven/quint-odin"
import hr "../hop_route"
import NS "core:sys/darwin/Foundation"

// ---------------------------------------------------------------------------
// Model value views

S_V :: struct {
	foc:   bool,
	mark:  bool,
	vimok: bool,
	ph:    int,
	kd:    int,
	ro:    bool,
	live:  int,
	fresh: bool,
	rk:    []int,
	pr:    bool,
	n:     int,
	m:     int,
	sel:   int,
	rev:   int,
	hist:  int,
	fr:    []int,
	gen:   int,
	dirty: bool,
	own:   string,
	cmds:  int,
	geo:   bool,
	// Narrowing fields (hop_docs/narrowing.md): constant 0 and empty for n <= 3.
	used:   int,
	suffix: []int, // per live label: scalar count, then scalar values
}

Action :: struct {
	op:   string,
	k:    string,
	rep:  bool,
	nest: bool,
	in_n: int,
	in_m: int,
	in_s: int,
	in_f: bool,
}

Expected :: struct {
	action: Action,
	st:     S_V,
	pre:    S_V,
	oh:     int,
	oe:     int,
	oc:     int,
	cons:   bool,
	vis:    bool,
	jmp:    bool,
	prp:    bool,
}

VARS := []string{"op", "k", "rep", "nest", "in_n", "in_m", "in_s", "in_f", "st", "pre", "oh", "oe", "oc", "cons", "vis", "jmp", "prp"}
S_FIELDS := []string{"foc", "mark", "vimok", "ph", "kd", "ro", "live", "fresh", "rk", "pr", "n", "m", "sel", "rev", "hist", "fr", "gen", "dirty", "own", "cmds", "geo"}

S_EXTENDED := []string{"foc", "mark", "vimok", "ph", "kd", "ro", "live", "fresh", "rk", "pr", "n", "m", "sel", "rev", "hist", "fr", "gen", "dirty", "own", "cmds", "geo", "used", "suffix"}
LARGE_N :: 28 // the one directed Rust-policy fixture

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
	// Either all extended fields, or exactly the legacy ones for a small fixture.
	_, has_used := q.record_get(rec, "used")
	_, has_suffix := q.record_get(rec, "suffix")
	legacy := !has_used && !has_suffix
	q.require_exact_fields(rec, S_FIELDS if legacy else S_EXTENDED) or_return
	if !legacy {
		s.used = q.expect_int(q.field_value(rec, "used"), int) or_return
		s.suffix = decode_int_list(q.field_value(rec, "suffix"), a) or_return
	}
	s.foc = q.expect_bool(q.field_value(rec, "foc")) or_return
	s.mark = q.expect_bool(q.field_value(rec, "mark")) or_return
	s.vimok = q.expect_bool(q.field_value(rec, "vimok")) or_return
	s.ph = q.expect_int(q.field_value(rec, "ph"), int) or_return
	s.kd = q.expect_int(q.field_value(rec, "kd"), int) or_return
	s.ro = q.expect_bool(q.field_value(rec, "ro")) or_return
	s.live = q.expect_int(q.field_value(rec, "live"), int) or_return
	s.fresh = q.expect_bool(q.field_value(rec, "fresh")) or_return
	s.rk = decode_int_list(q.field_value(rec, "rk"), a) or_return
	s.pr = q.expect_bool(q.field_value(rec, "pr")) or_return
	s.n = q.expect_int(q.field_value(rec, "n"), int) or_return
	s.m = q.expect_int(q.field_value(rec, "m"), int) or_return
	s.sel = q.expect_int(q.field_value(rec, "sel"), int) or_return
	s.rev = q.expect_int(q.field_value(rec, "rev"), int) or_return
	s.hist = q.expect_int(q.field_value(rec, "hist"), int) or_return
	s.fr = decode_int_list(q.field_value(rec, "fr"), a) or_return
	s.gen = q.expect_int(q.field_value(rec, "gen"), int) or_return
	s.dirty = q.expect_bool(q.field_value(rec, "dirty")) or_return
	s.own = q.expect_string(q.field_value(rec, "own")) or_return
	s.cmds = q.expect_int(q.field_value(rec, "cmds"), int) or_return
	s.geo = q.expect_bool(q.field_value(rec, "geo")) or_return
	if legacy && s.n > 3 {
		q.require_exact_fields(rec, S_EXTENDED) or_return // reports the missing field
	}
	return s, nil
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.k = q.expect_string(q.field_value(row, "k")) or_return
	r.rep = q.expect_bool(q.field_value(row, "rep")) or_return
	r.nest = q.expect_bool(q.field_value(row, "nest")) or_return
	r.in_n = q.expect_int(q.field_value(row, "in_n"), int) or_return
	r.in_m = q.expect_int(q.field_value(row, "in_m"), int) or_return
	r.in_s = q.expect_int(q.field_value(row, "in_s"), int) or_return
	r.in_f = q.expect_bool(q.field_value(row, "in_f")) or_return
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	r.action = decode_action(row, a) or_return
	r.st = decode_state(q.field_value(row, "st"), a) or_return
	r.pre = decode_state(q.field_value(row, "pre"), a) or_return
	r.oh = q.expect_int(q.field_value(row, "oh"), int) or_return
	r.oe = q.expect_int(q.field_value(row, "oe"), int) or_return
	r.oc = q.expect_int(q.field_value(row, "oc"), int) or_return
	r.cons = q.expect_bool(q.field_value(row, "cons")) or_return
	r.vis = q.expect_bool(q.field_value(row, "vis")) or_return
	r.jmp = q.expect_bool(q.field_value(row, "jmp")) or_return
	r.prp = q.expect_bool(q.field_value(row, "prp")) or_return
	return r, nil
}

// ---------------------------------------------------------------------------
// Key tokens

Tok :: struct {
	name:    string,
	chars:   string,
	typed:   string,
	code:    u16,
	command: bool,
	control: bool,
	option:  bool,
	shift:   bool,
}

// Every token has its own fake key code (Escape keeps the real one).
TOKENS := [?]Tok {
	{name = "cmd-j", chars = "j", typed = "j", code = 100, command = true},
	{name = "cmd-sj", chars = "j", typed = "J", code = 101, command = true, shift = true},
	{name = "cmd-cj", chars = "j", typed = "j", code = 102, command = true, control = true},
	{name = "cmd-csj", chars = "j", typed = "J", code = 103, command = true, control = true, shift = true},
	{name = "x", chars = "x", typed = "x", code = 107},
	{name = "y", chars = "y", typed = "y", code = 108},
	{name = "k0", chars = "a", typed = "a", code = 110},
	{name = "k1", chars = "s", typed = "s", code = 111},
	{name = "k2", chars = "d", typed = "d", code = 112},
	{name = "k3", chars = "g", typed = "g", code = 113},
	{name = "kz", chars = "h", typed = "h", code = 114},
	{name = "multi", chars = "ab", typed = "ab", code = 115},
	{name = "dead", chars = "", typed = "", code = 116},
	{name = "cmd-s", chars = "s", typed = "s", code = 117, command = true},
	{name = "cmd-y", chars = "y", typed = "y", code = 118, command = true},
	{name = "cmd-oj", chars = "j", typed = "j", code = 119, command = true, option = true},
	{name = "kj", chars = "j", typed = "j", code = 120},
	{name = "esc", chars = "\x1b", typed = "\x1b", code = hr.KEY_ESCAPE},
}

token_event :: proc(name: string) -> (ev: hr.Key_Event, ok: bool) {
	for t in TOKENS {
		if t.name == name {
			return hr.Key_Event {
					chars = t.chars,
					typed = t.typed,
					key_code = t.code,
					command = t.command,
					control = t.control,
					option = t.option,
					shift = t.shift,
				},
				true
		}
	}
	return {}, false
}

token_of_code :: proc(code: u16) -> string {
	for t in TOKENS {
		if t.code == code {
			return t.name
		}
	}
	return "?"
}

// ---------------------------------------------------------------------------
// Implementation state

MAX_FR :: 3 // the host's bounded pending frames
LOGICAL_W :: 360
LOGICAL_H :: 200
LARGE_W :: 1024 // every target of the 28-word row is visible

Pending :: struct {
	tok:  mv.Frame_Token,
	gen:  int, // damage generation relative to gen0 at encode
	good: bool, // the GPU reported success
}

State :: struct {
	eng:         editor.Engine,
	scene:       ui.Window,
	fixture:  gt.Fixture,
	view:        mv.View,
	ctl:         hop.Controller,
	up:          bool,
	ready:       bool,
	params:      mv.Prepare_Params,
	// fixture facts supplied by the model's inputs
	n, m:        int,
	in_s:        int,
	in_f:        bool,
	foc:         bool,
	mark:        bool,
	vimok:       bool,
	// baselines
	gen0:        u64, // view damage generation after the warm-up frame
	rev0:        u64,
	prepared:    u64, // engine revision of the last prepare
	// host state the routing owns
	own:         hr.Own,
	ro_started:  bool, // the started chord was the cursor-row one (remembered, never observed)
	cmds:        int,
	ledger:      [MAX_FR]Pending,
	nfr:         int,
	// per-step spies and results
	op:          string,
	oh, oe, oc:  int,
	cons:        bool,
	vis:         bool,
	jmp:         bool,
	prp:         bool,
	pre:         S_V,
	pre_ready:   bool,
}

doc_text :: proc(n, m: int, allocator: mem.Allocator) -> string {
	b := strings.builder_make(allocator)
	for i in 0 ..< n {
		if i > 0 {
			strings.write_string(&b, " ")
		}
		strings.write_string(&b, "x")
	}
	if m == 1 {
		strings.write_string(&b, "\nx")
	}
	return strings.to_string(b)
}

start_ok :: proc(s: ^State) -> bool {
	return !s.mark && s.vimok
}

// Makes the committed geometry current when the revision moved (the host's ensure_ready).
// Returns whether it prepared. A prepare always invalidates the view's presentation.
ensure_geometry :: proc(s: ^State) -> (prepared: bool, ok: bool) {
	if editor.engine_revision(&s.eng) == s.prepared {
		return false, true
	}
	if mv.prepare(&s.view, s.params) != .None {
		return false, false
	}
	s.prepared = editor.engine_revision(&s.eng)
	return true, true
}

// Encodes one frame through the controller into an offscreen target and waits for the GPU.
// The token is NOT reported here.
encode_frame :: proc(s: ^State) -> (tok: mv.Frame_Token, good: bool, ok: bool) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	p := s.params
	color: gt.Color
	if gt.make_color(&s.fixture, &color, p.pixels, .Private) != .Ok {return {}, false, false}
	defer check_release(gt.release_color(&color))
	k: gt.Command
	if gt.begin(&s.fixture, &k, &color, p.pixels) != .Ok {return {}, false, false}
	submitted := false
	defer {
		if submitted {
			check_release(gt.close(&k))
		} else {
			check_release(gt.discard(&k))
		}
	}
	rpd, st := gt.pass(&k, .Clear)
	if st != .Ok {return {}, false, false}
	t, err, _ := hop.controller_encode(&s.ctl, gt.handle(&k), rpd, gt.target(&color), p)
	if err != .None || gt.commit(&k) != .Ok {return {}, false, false}
	submitted = true
	return t, gt.wait(&k) == .Ok, true
}

// ---------------------------------------------------------------------------
// Observation

phase_code :: proc(p: hop.Phase) -> int {
	switch p {
	case .Idle:
		return 0
	case .Await_Query:
		return 1
	case .Choosing:
		return 2
	}
	return 99
}

kind_code :: proc(k: hop.Kind) -> int {
	switch k {
	case .Word:
		return 0
	case .Line:
		return 1
	case .Char:
		return 2
	}
	return 99
}

observe :: proc(s: ^State, allocator: mem.Allocator) -> S_V {
	o: S_V
	o.foc = s.foc
	o.mark = s.mark
	o.vimok = s.vimok
	v := hr.observe(&s.ctl)
	o.ph = phase_code(v.phase)
	o.fresh = true
	rk := make([dynamic]int, 0, 4, allocator)
	if v.phase != .Idle {
		o.kd = kind_code(v.kind)
		o.fresh = !hop.controller_stale(&s.ctl, s.params)
		if v.phase == .Await_Query {
			o.ro = v.row_only
		} else {
			o.ro = s.ro_started
			o.live = int(v.live)
			for i in s.ctl.s.lo ..< s.ctl.s.hi {
				append(&rk, int(s.ctl.s.targets[i].byte))
			}
		}
	}
	o.rk = rk[:]
	// Small fixtures write the constants without reading the controller.
	suffix := make([dynamic]int, 0, 4, allocator)
	if s.n == LARGE_N && v.phase == .Choosing {
		o.used = int(v.used)
		for i in 0 ..< v.live {
			scalars := hop.session_suffix(&s.ctl.s, i)
			append(&suffix, len(scalars))
			for r in scalars {
				append(&suffix, int(r))
			}
		}
	}
	o.suffix = suffix[:]
	o.pr = v.phase == .Await_Query
	o.n = s.n
	o.m = s.m
	o.sel = int(editor.engine_selection(&s.eng).head)
	o.rev = int(editor.engine_revision(&s.eng) - s.rev0)
	o.hist = int(document.history_undo_depth(editor.engine_history(&s.eng)))
	fr := make([dynamic]int, 0, MAX_FR, allocator)
	for i in 0 ..< s.nfr {
		append(&fr, s.ledger[i].gen)
	}
	o.fr = fr[:]
	o.gen = int(s.view.damage_gen - s.gen0)
	o.dirty = s.view.present_dirty
	if s.own.valid {
		o.own = token_of_code(s.own.code)
	}
	o.cmds = s.cmds
	o.geo = editor.engine_revision(&s.eng) != s.prepared
	return o
}

compare_state :: proc(diffs: ^[dynamic]q.Field_Diff, prefix: string, e, a: S_V) -> bool {
	n :: proc(prefix, field: string) -> string {
		return strings.concatenate({prefix, ".", field}, context.temp_allocator)
	}
	ok := true
	ok = q.check_field(diffs, n(prefix, "foc"), e.foc, a.foc) && ok
	ok = q.check_field(diffs, n(prefix, "mark"), e.mark, a.mark) && ok
	ok = q.check_field(diffs, n(prefix, "vimok"), e.vimok, a.vimok) && ok
	ok = q.check_field(diffs, n(prefix, "ph"), e.ph, a.ph) && ok
	ok = q.check_field(diffs, n(prefix, "kd"), e.kd, a.kd) && ok
	ok = q.check_field(diffs, n(prefix, "ro"), e.ro, a.ro) && ok
	ok = q.check_field(diffs, n(prefix, "live"), e.live, a.live) && ok
	ok = q.check_field(diffs, n(prefix, "fresh"), e.fresh, a.fresh) && ok
	ok = q.check_list(diffs, n(prefix, "rk"), e.rk, a.rk) && ok
	ok = q.check_field(diffs, n(prefix, "pr"), e.pr, a.pr) && ok
	ok = q.check_field(diffs, n(prefix, "n"), e.n, a.n) && ok
	ok = q.check_field(diffs, n(prefix, "m"), e.m, a.m) && ok
	ok = q.check_field(diffs, n(prefix, "sel"), e.sel, a.sel) && ok
	ok = q.check_field(diffs, n(prefix, "rev"), e.rev, a.rev) && ok
	ok = q.check_field(diffs, n(prefix, "hist"), e.hist, a.hist) && ok
	ok = q.check_list(diffs, n(prefix, "fr"), e.fr, a.fr) && ok
	ok = q.check_field(diffs, n(prefix, "gen"), e.gen, a.gen) && ok
	ok = q.check_field(diffs, n(prefix, "dirty"), e.dirty, a.dirty) && ok
	ok = q.check_field(diffs, n(prefix, "own"), e.own, a.own) && ok
	ok = q.check_field(diffs, n(prefix, "cmds"), e.cmds, a.cmds) && ok
	ok = q.check_field(diffs, n(prefix, "geo"), e.geo, a.geo) && ok
	ok = q.check_field(diffs, n(prefix, "used"), e.used, a.used) && ok
	ok = q.check_list(diffs, n(prefix, "suffix"), e.suffix, a.suffix) && ok
	return ok
}

// ---------------------------------------------------------------------------
// Driver procedures

apply_init :: proc(s: ^State, a: Action) -> bool {
	small := a.in_n >= 1 && a.in_n <= 3 && a.in_m >= 0 && a.in_m <= 1
	large := a.in_n == LARGE_N && a.in_m == 0 && a.in_s == 0 && a.in_f
	if a.op != "init" || a.k != "" || a.rep || a.nest || !(small || large) {
		return false
	}
	text := doc_text(a.in_n, a.in_m, context.allocator)
	defer delete(text)
	if editor.engine_init(&s.eng, text, editor.config_default(), context.allocator) != .None {
		return false
	}
	ui.window_init(&s.scene)
	if gt.init(&s.fixture) != .Ok {
		ui.window_close(&s.scene)
		editor.engine_destroy(&s.eng)
		return false
	}
	id, idok := ui.window_allocate_id(&s.scene)
	if !idok || mv.init(&s.view, &s.eng, &s.scene, id, gt.renderer(&s.fixture), mv.style_default()) != .None {
		check_release(gt.destroy(&s.fixture))
		ui.window_close(&s.scene)
		editor.engine_destroy(&s.eng)
		return false
	}
	s.up = true
	if hop.controller_init(&s.ctl, &s.eng, &s.view, hop.DEFAULT_KEYS, {}, context.allocator, .Rust) != .None {
		cleanup(s)
		return false
	}
	width := LARGE_W if large else LOGICAL_W
	r := ui.Rect{0, 0, f32(width), LOGICAL_H}
	s.params = mv.Prepare_Params {
		logical  = {f64(width), LOGICAL_H},
		pixels   = {width, LOGICAL_H},
		viewport = r,
		bounds   = r,
	}
	s.n, s.m = a.in_n, a.in_m
	s.in_s, s.in_f = a.in_s, a.in_f
	s.foc = a.in_f
	s.vimok = true
	s.rev0 = editor.engine_revision(&s.eng)
	editor.engine_set_selection(&s.eng, document.selection_cursor(uint(a.in_s)))
	if mv.prepare(&s.view, s.params) != .None {
		cleanup(s)
		return false
	}
	s.prepared = editor.engine_revision(&s.eng)
	// Warm-up frame: completes cleanly so the model's `dirty = false, gen = 0` start holds.
	tok, good, ok := encode_frame(s)
	if !ok {
		cleanup(s)
		return false
	}
	hop.controller_frame_complete(&s.ctl, tok, good)
	if !good {
		cleanup(s)
		return false
	}
	s.gen0 = s.view.damage_gen
	s.ready = true
	s.op = "init"
	s.pre = observe(s, context.allocator)
	s.pre_ready = true
	return true
}

reset_step :: proc(s: ^State) {
	s.oh, s.oe, s.oc = 0, 0, 0
	s.cons = false
	s.vis = false
	s.jmp = false
	s.prp = false
}

// The host's hop_present: a presentation change invalidates before damage is requested.
present :: proc(s: ^State, changed: bool) {
	if changed {
		mv.invalidate(&s.view)
	}
}

// The mapped command and the ordinary path: what runs when Hop did not consume the key.
ordinary :: proc(s: ^State, a: Action, avail: bool) {
	if avail && a.k == "cmd-s" {
		s.cons = true
		if !a.rep {
			s.oc = 1
			s.cmds += 1
		}
		return
	}
	s.oe = 1
}

// Another Command after the session was cancelled: the mapped command runs once, an unknown
// combination stays with the superclass.
command_after_cancel :: proc(s: ^State, a: Action) {
	if a.k == "cmd-s" {
		s.cons = true
		if !a.rep {
			s.oc = 1
			s.cmds += 1
		}
		return
	}
	s.oe = 1
}

step_key :: proc(s: ^State, a: Action) -> bool {
	ev, tok_ok := token_event(a.k)
	if !tok_ok {
		return false
	}
	ev.repeat = a.rep
	chord := hr.classify(ev)
	owned := hr.owned_repeat_of(s.own, ev) // read-only until availability is known
	r, scalar := hr.decode_scalar(ev)
	f := hr.Facts {
		has_event    = true,
		alive        = true,
		nested       = a.nest,
		busy         = false,
		focused      = s.foc,
		equivalent   = false,
		chord        = chord,
		command      = ev.command,
		escape       = hr.is_escape(ev),
		scalar       = scalar,
		repeat       = ev.repeat,
		owned_repeat = owned,
		active       = hop.controller_active(&s.ctl),
		start_ok     = start_ok(s),
	}
	d := hr.decide(f)
	avail := hr.available(f)
	hr.own_end(&s.own, f, d, ev) // no mutation unless available
	if d == .Pass {
		ordinary(s, a, avail)
		return true
	}
	switch d {
	case .Pass:
	case .Consume:
		s.cons = true
	case .Start:
		s.oh, s.cons = 1, true
		prepared, ok := ensure_geometry(s)
		if !ok {
			return false
		}
		s.prp = prepared
		s.ro_started = chord == .Char_Row
		st := hr.apply(&s.ctl, .Start, chord, 0, s.params)
		if st.err != .None {
			return false
		}
		s.jmp = st.outcome.result.kind == .Jump
		s.vis = st.changed
		present(s, st.changed)
	case .Feed:
		s.oh, s.cons = 1, true
		st := hr.apply(&s.ctl, .Feed, .None, r, s.params)
		if st.err != .None {
			return false
		}
		s.jmp = st.outcome.result.kind == .Jump
		s.vis = st.changed
		present(s, st.changed)
	case .Cancel:
		s.oh, s.cons = 1, true
		st := hr.cancel(&s.ctl)
		s.vis = st.changed
		present(s, st.changed)
	case .Cancel_Command:
		st := hr.cancel(&s.ctl)
		s.vis = st.changed
		present(s, st.changed)
		command_after_cancel(s, a)
	}
	return true
}

// A platform event that cancels Hop (blur, resize, pointer, wheel, composition change).
cancel_event :: proc(s: ^State) {
	st := hr.cancel(&s.ctl)
	s.vis = st.changed
	present(s, st.changed)
}

draw :: proc(s: ^State, abandon: bool) -> bool {
	if s.nfr >= MAX_FR {
		return true // deferred: no token, no prepare
	}
	if _, ok := ensure_geometry(s); !ok {
		return false
	}
	hr.sync(&s.ctl, s.params)
	if hop.controller_active(&s.ctl) && !start_ok(s) {
		hr.cancel(&s.ctl)
	}
	tok, good, ok := encode_frame(s)
	if !ok {
		return false
	}
	if abandon {
		hop.controller_frame_complete(&s.ctl, tok, false)
		return true
	}
	s.ledger[s.nfr] = Pending{tok = tok, gen = int(s.view.damage_gen - s.gen0), good = good}
	s.nfr += 1
	return good
}

complete :: proc(s: ^State, good: bool) -> bool {
	if s.nfr == 0 {
		return false
	}
	p := s.ledger[0]
	for i in 1 ..< s.nfr {
		s.ledger[i - 1] = s.ledger[i]
	}
	s.nfr -= 1
	s.ledger[s.nfr] = {}
	hop.controller_frame_complete(&s.ctl, p.tok, good && p.good)
	return true
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	if !s.ready {
		return false
	}
	if a.in_n != s.n || a.in_m != s.m || a.in_s != s.in_s || a.in_f != s.in_f {
		return false // the init inputs are constants of a trace
	}
	if s.pre_ready {
		delete(s.pre.rk)
		delete(s.pre.fr)
		delete(s.pre.suffix)
	}
	s.pre = observe(s, context.allocator)
	s.pre_ready = true
	reset_step(s)
	s.op = a.op

	switch a.op {
	case "key":
		return step_key(s, a)
	case "mark":
		if a.k != "on" && a.k != "off" {
			return false
		}
		cancel_event(s) // a composition change cancels Hop first
		s.mark = a.k == "on"
	case "vimok":
		if a.k != "on" && a.k != "off" {
			return false
		}
		s.vimok = a.k == "on"
	case "blur":
		cancel_event(s)
		s.foc = false
		s.own.valid = false
	case "resize", "pointer", "wheel":
		cancel_event(s)
	case "focus":
		s.foc = true
	case "edit":
		// An equal-text replacement recorded in history: the revision still advances.
		text := strings.clone(editor.engine_text(&s.eng), context.temp_allocator)
		sel := editor.engine_selection(&s.eng)
		applied, err := editor.engine_apply_edit(&s.eng, document.Edit{from = 0, to = uint(len(text)), insert = text}, sel, .Programmatic, true)
		if !applied || err != .None {
			return false
		}
	case "undo":
		sel := editor.engine_selection(&s.eng)
		applied, err := editor.engine_undo(&s.eng)
		if !applied || err != .None {
			return false
		}
		editor.engine_set_selection(&s.eng, sel) // the host preserves the live selection
	case "select":
		if len(a.k) != 2 || a.k[0] != 'b' || a.k[1] < '0' || a.k[1] > '9' {
			return false
		}
		editor.engine_set_selection(&s.eng, document.selection_cursor(uint(a.k[1] - '0')))
	case "draw":
		return draw(s, false)
	case "draw_abandon":
		return draw(s, true)
	case "complete":
		return complete(s, true)
	case "complete_fail":
		return complete(s, false)
	case:
		return false // unknown or malformed rows (including a second init) are rejected
	}
	return true
}

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	ok = q.check_field(diffs, "op", e.action.op, s.op) && ok
	actual := observe(s, context.temp_allocator)
	ok = compare_state(diffs, "st", e.st, actual) && ok
	ok = compare_state(diffs, "pre", e.pre, s.pre) && ok
	// The controller's outstanding count is the ledger.
	ok = q.check_field(diffs, "outstanding", s.nfr, s.ctl.outstanding) && ok
	if e.action.op != "init" {
		ok = q.check_field(diffs, "oh", e.oh, s.oh) && ok
		ok = q.check_field(diffs, "oe", e.oe, s.oe) && ok
		ok = q.check_field(diffs, "oc", e.oc, s.oc) && ok
		ok = q.check_field(diffs, "cons", e.cons, s.cons) && ok
		ok = q.check_field(diffs, "vis", e.vis, s.vis) && ok
		ok = q.check_field(diffs, "jmp", e.jmp, s.jmp) && ok
		ok = q.check_field(diffs, "prp", e.prp, s.prp) && ok
	}
	return ok
}

action_name :: proc(a: Action) -> string {
	if a.op == "key" {
		return strings.concatenate({"key:", a.k, "/rep=", "1" if a.rep else "0", "/nest=", "1" if a.nest else "0"}, context.temp_allocator)
	}
	return a.op
}

cleanup :: proc(s: ^State) {
	if s.pre_ready {
		delete(s.pre.rk)
		delete(s.pre.fr)
		delete(s.pre.suffix)
	}
	if s.up {
		for i in 0 ..< s.nfr {
			hop.controller_frame_complete(&s.ctl, s.ledger[i].tok, true)
		}
		hop.controller_destroy(&s.ctl)
		mv.destroy(&s.view)
		ui.window_close(&s.scene)
		editor.engine_destroy(&s.eng)
		check_release(gt.destroy(&s.fixture))
	}
	s^ = {}
}

main :: proc() {
	driver := q.Driver(State, Expected, Action) {
		name            = "hop_route",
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

check_release :: proc(st: gt.Status) {
	if st != .Ok {panic("GPU replay cleanup failed")}
}
