#+build darwin
package main

// Real Odin replay of odin/rich_editor/editor.qnt ITF traces.
//
// Each trace runs against a fresh rich_editor.Panel with a real CoreText style, a
// deterministic in-memory clipboard with injected outcomes and the production Frames slot
// machine. Only the decoded action fields (op and its inputs) reach the implementation, through
// the public procedures `dispatch`, `configure`, `layout` and `frame_finished` and the
// `frames_*` accounting. Every observable is derived from panel queries and compared with the
// expected state after initialization and after every step; nothing in the expected state is
// copied into the implementation.
//
// Symbolic pointer hits are mapped to window coordinates from actual layout: the x of the
// boundary comes from a probe panel holding the visible text (so the live panel's
// layout is never perturbed), the y from the line, the live scroll and the line height.
//
// The model knows the selection after every action, so `selk` must be true and the directed
// endpoints and the ordered public selection are always compared. Observables that are not
// exposed are skipped, never faked: the frame generation bookkeeping (`fg`) and the raw
// generation counter (only whether it advanced, `bumped`).

import "core:strings"
import "core:mem"
import "core:os"
import re ".."
import rc "../../rich_commands"
import typography "../../typography"
import gpu "../../../vendor/gekko/gpu"
import window "../../../vendor/gekko/window"
import q "../../../vendor/raven/quint-odin"

// ---------------------------------------------------------------------------
// Token tables (must mirror the header of editor.qnt)

TOKEN_STR := [4]string{"a", "日", "😀", "\n"}
TOKEN_BYTES := [4]int{1, 3, 4, 1}
TOKEN_UNITS := [4]int{1, 1, 2, 1}
INIT_TEXTS := [4][]int{{}, {0}, {1, 3, 2}, {0, 3, 0, 3, 2}}
LINE_HEIGHT :: 20.0
VIEW_HEIGHT :: 40.0 // two lines
VIEW_WIDTH :: 300.0
PANEL_X :: 10.0
PANEL_Y :: 20.0

// ---------------------------------------------------------------------------
// Typed action and expected state, decoded by hand (reviewed adapters)

Action :: struct {
	op:     string,
	i1, i2: int,
	f1, f2: bool,
}

Expected :: struct {
	using act:                          Action,
	res, err, resolved_ime, bumped:                   bool,
	text, vt:                           []int,
	sa, sh, vsa, vsh:                   int,
	selk, foc, comp:                    bool,
	ofr, oto:                           int,
	mk:                                 []int,
	us_len, rs_len:                     int,
	clip:                               []int,
	drag:                               bool,
	sc:                                 int,
	rv, fresh, dirty:                   bool,
	sx:                                 int,
	fs:                                 []int,
	cr, rel:                            int,
	dfd:                                bool,
	fq, fi:                             []int,
	sq, ni, rd:                         int,
	cf, ab:                             re.Slot_Set,
}

VARS := []string {
	"op", "i1", "i2", "f1", "f2", "res", "err", "bumped", "resolvedIme", "text", "vt", "sa", "sh", "vsa", "vsh",
	"selk", "foc", "comp", "ofr", "oto", "mk", "us", "rs", "clip", "drag", "sc", "rv", "fresh",
	"gen", "dirty", "sx", "fs", "fg", "cr", "rel", "dfd", "fq", "fi", "sq", "ni", "cf", "ab", "rd",
}

decode_ints :: proc(v: q.Value, a: mem.Allocator) -> (out: []int, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	out = q.alloc_slice(int, len(list), a) or_return
	for item, i in list {
		out[i] = q.expect_int(item, int) or_return
	}
	return out, nil
}

decode_slots :: proc(v: q.Value) -> (out: re.Slot_Set, err: q.Decode_Error) {
	set := q.expect_set(v) or_return
	for item in set {
		i := q.expect_int(item, int) or_return
		// A slot outside the machine cannot be named: it never equals a production set.
		if i < 0 || i >= re.SLOT_COUNT {
			_ = q.expect_bool(item) or_return
		}
		out += {i}
	}
	return out, nil
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.i1 = q.expect_int(q.field_value(row, "i1"), int) or_return
	r.i2 = q.expect_int(q.field_value(row, "i2"), int) or_return
	r.f1 = q.expect_bool(q.field_value(row, "f1")) or_return
	r.f2 = q.expect_bool(q.field_value(row, "f2")) or_return
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	r.act = decode_action(row, a) or_return
	r.res = q.expect_bool(q.field_value(row, "res")) or_return
	r.err = q.expect_bool(q.field_value(row, "err")) or_return
	r.resolved_ime = q.expect_bool(q.field_value(row, "resolvedIme")) or_return
	r.bumped = q.expect_bool(q.field_value(row, "bumped")) or_return
	r.text = decode_ints(q.field_value(row, "text"), a) or_return
	r.vt = decode_ints(q.field_value(row, "vt"), a) or_return
	r.sa = q.expect_int(q.field_value(row, "sa"), int) or_return
	r.sh = q.expect_int(q.field_value(row, "sh"), int) or_return
	r.vsa = q.expect_int(q.field_value(row, "vsa"), int) or_return
	r.vsh = q.expect_int(q.field_value(row, "vsh"), int) or_return
	r.selk = q.expect_bool(q.field_value(row, "selk")) or_return
	r.foc = q.expect_bool(q.field_value(row, "foc")) or_return
	r.comp = q.expect_bool(q.field_value(row, "comp")) or_return
	r.ofr = q.expect_int(q.field_value(row, "ofr"), int) or_return
	r.oto = q.expect_int(q.field_value(row, "oto"), int) or_return
	r.mk = decode_ints(q.field_value(row, "mk"), a) or_return
	r.us_len = len(q.expect_list(q.field_value(row, "us")) or_return)
	r.rs_len = len(q.expect_list(q.field_value(row, "rs")) or_return)
	r.clip = decode_ints(q.field_value(row, "clip"), a) or_return
	r.drag = q.expect_bool(q.field_value(row, "drag")) or_return
	r.sc = q.expect_int(q.field_value(row, "sc"), int) or_return
	r.rv = q.expect_bool(q.field_value(row, "rv")) or_return
	r.fresh = q.expect_bool(q.field_value(row, "fresh")) or_return
	r.dirty = q.expect_bool(q.field_value(row, "dirty")) or_return
	r.sx = q.expect_int(q.field_value(row, "sx"), int) or_return
	r.fs = decode_ints(q.field_value(row, "fs"), a) or_return
	r.cr = q.expect_int(q.field_value(row, "cr"), int) or_return
	r.rel = q.expect_int(q.field_value(row, "rel"), int) or_return
	r.dfd = q.expect_bool(q.field_value(row, "dfd")) or_return
	r.fq = decode_ints(q.field_value(row, "fq"), a) or_return
	r.fi = decode_ints(q.field_value(row, "fi"), a) or_return
	r.sq = q.expect_int(q.field_value(row, "sq"), int) or_return
	r.ni = q.expect_int(q.field_value(row, "ni"), int) or_return
	r.rd = q.expect_int(q.field_value(row, "rd"), int) or_return
	r.cf = decode_slots(q.field_value(row, "cf")) or_return
	r.ab = decode_slots(q.field_value(row, "ab")) or_return
	return r, nil
}

// ---------------------------------------------------------------------------
// Implementation state

Clip :: struct {
	value:    string, // what a paste reads (the last written text, owned)
	present:  bool,
	read_ok:  bool,
	write_ok: bool,
	written:  string, // owned
	writes:   int,
}

clip_read :: proc(user: rawptr) -> (string, bool, bool) {
	c := (^Clip)(user)
	return c.value, c.present, c.read_ok
}

clip_write :: proc(user: rawptr, value: string) -> bool {
	c := (^Clip)(user)
	if !c.write_ok {
		return false
	}
	// The replacement exists before the old text is released, so a refusal changes nothing.
	copied, err := strings.clone(value)
	if err != nil {
		return false
	}
	delete(c.written)
	c.written = copied
	c.writes += 1
	return true
}

State :: struct {
	p:      re.Panel,
	style:  re.Style,
	clip:   Clip,
	frames: re.Frames,
	seq:    u32,
	sx:     int,
	ready:  bool,
	act:    Action,
	res:    bool,
	err:    bool,
	bumped: bool,
	resolved_ime: bool,
	// What the step's reconcile reported and how many obligations the step ended.
	confirmed, abandoned: re.Slot_Set,
	retired:              int,
}

make_style :: proc() -> (re.Style, bool) {
	font, status := typography.named_font("Helvetica")
	if status != typography.Status.Ok {
		return {}, false
	}
	return re.Style {
			font = typography.Text_Style_Spec{size = 16, weight = 400, line_height = LINE_HEIGHT, family = font},
			font_key = 1,
			wrap = true,
			cursor = .Bar,
			foreground = {0, 0, 0, 1},
			caret = {0, 0, 0, 1},
			composition = {0.2, 0.2, 0.9, 1},
		},
		true
}

viewport_for :: proc(sx: int, focused: bool) -> re.Viewport {
	box := gpu.Rect{PANEL_X, PANEL_Y, VIEW_WIDTH, VIEW_HEIGHT}
	scale := f64(sx)
	return re.Viewport {
		bounds = box,
		clip = box,
		metrics = window.Metrics{width = 400, height = 300, scale = scale, pixel_w = int(400 * scale), pixel_h = int(300 * scale), revision = 1},
		focused = focused,
	}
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
	}
	return -1
}

// Both conversions report a refused allocation: a shortened result would compare equal to a
// shortened expectation.
tokens_of :: proc(value: string, allocator: mem.Allocator) -> ([dynamic]int, bool) {
	out, err := make([dynamic]int, 0, len(value), allocator)
	if err != nil {return nil, false}
	for r in value {
		if _, push := append(&out, token_of(r)); push != nil {
			delete(out)
			return nil, false
		}
	}
	return out, true
}

text_of_tokens :: proc(tokens: []int) -> (string, bool) {
	size := 0
	for t in tokens {
		size += TOKEN_BYTES[t]
	}
	b, err := make([]u8, size, context.temp_allocator)
	if err != nil {return "", false}
	at := 0
	for t in tokens {
		at += copy(b[at:], TOKEN_STR[t])
	}
	return string(b), true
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

units_before :: proc(tokens: []int, index: int) -> uint {
	n := 0
	for i in 0 ..< min(index, len(tokens)) {
		n += TOKEN_UNITS[tokens[i]]
	}
	return uint(n)
}

active_owner :: proc(p: ^re.Panel) -> ^rc.Rich_Commands {
	return &p.preview if p.comp.active else &p.cmds
}

line_of :: proc(tokens: []int, index: int) -> int {
	n := 0
	for i in 0 ..< min(index, len(tokens)) {
		if tokens[i] == 3 {
			n += 1
		}
	}
	return n
}

create :: proc(s: ^State, text: string) -> bool {
	style, ok := make_style()
	if !ok {
		return false
	}
	s.style = style
	s.sx = 1
	if re.init(&s.p, text, nil, style) != .None {
		return false
	}
	if r := re.configure(&s.p, viewport_for(1, true), style); r.err != .None {
		re.destroy(&s.p)
		return false
	}
	if re.layout(&s.p) != .None {
		re.destroy(&s.p)
		return false
	}
	s.clip = Clip{read_ok = true, write_ok = true}
	s.ready = true
	return true
}

// A pointer position over the visible document boundary `index`, from a probe panel.
hit_point :: proc(s: ^State, index: int) -> (x, y: f64, ok: bool) {
	body := rc.text(active_owner(&s.p))
	tokens, converted := tokens_of(body, context.temp_allocator)
	if !converted {
		return
	}
	probe: re.Panel
	if re.init(&probe, body, nil, s.style) != .None {
		return
	}
	defer re.destroy(&probe)
	if r := re.configure(&probe, viewport_for(s.sx, false), s.style); r.err != .None {
		return
	}
	probe.scroll_y = s.p.scroll_y
	probe.reveal = false
	if re.layout(&probe) != .None {
		return
	}
	u := units_before(tokens[:], index)
	rect, found := re.bounds_for_range(&probe, rc.UTF16_Range{u, u})
	if !found {
		return
	}
	line := line_of(tokens[:], index)
	y = PANEL_Y + f64(line) * LINE_HEIGHT - f64(s.p.scroll_y) + LINE_HEIGHT / 2
	return f64(rect.x) + 0.5, y, true
}

generation :: proc(s: ^State) -> u64 {
	return re.state(&s.p).generation
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	if a.op != "init" || a.i1 < 0 || a.i1 >= len(INIT_TEXTS) || a.i2 != 0 || a.f1 || a.f2 {
		return false
	}
	initial, converted := text_of_tokens(INIT_TEXTS[a.i1])
	if !converted || !create(s, initial) {
		return false
	}
	s.act = a
	s.res, s.err, s.bumped = false, false, false
	return true
}

dispatch :: re.dispatch

key_event :: proc(name: string, mods: window.Modifiers) -> re.Event {
	return re.Event{kind = .Key, key = name, mods = mods}
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	if !s.ready {
		return false
	}
	p := &s.p
	before_gen := generation(s)
	was_composing := p.comp.active
	preview := ""
	if was_composing {
		copied, err := strings.clone(rc.text(active_owner(p)), context.temp_allocator)
		if err != nil {return false}
		preview = copied
	}
	before_hist := rc.history(&p.cmds)
	preview_changes_text := was_composing && preview != rc.text(&p.cmds)
	// Both copies precede every dispatch: a refusal leaves the panel untouched.
	tokens, converted := tokens_of(rc.text(&p.cmds), context.temp_allocator)
	if !converted {return false}
	res, failed := false, false
	s.confirmed, s.abandoned = {}, {}
	released := s.frames.released
	r: re.Result
	clipboard := re.Clipboard{user = &s.clip, read = clip_read, write = clip_write}

	switch a.op {
	case "focus":
		r = re.configure(p, viewport_for(s.sx, a.f1), s.style)
		res = true
	case "rescale":
		if a.i1 != 1 && a.i1 != 2 {
			return false
		}
		s.sx = a.i1
		r = re.configure(p, viewport_for(s.sx, p.focused), s.style)
		res = true
	case "insert":
		if a.i1 < 0 || a.i1 > 3 {
			return false
		}
		r = dispatch(p, re.Event{kind = .Insert, text = TOKEN_STR[a.i1]}, clipboard)
		res = r.handled
	case "move":
		mods := window.Modifiers{.Shift} if a.f1 else window.Modifiers{}
		name := "left" if a.i1 == 0 else "right"
		if a.i1 != 0 && a.i1 != 1 {
			return false
		}
		r = dispatch(p, key_event(name, mods), clipboard)
		res = r.handled
	case "select":
		if a.i1 < 0 || a.i2 < a.i1 || a.i2 > len(tokens) {
			return false
		}
		target := rc.Optional_Range{true, rc.UTF16_Range{units_before(tokens[:], a.i1), units_before(tokens[:], a.i2)}}
		r = dispatch(p, re.Event{kind = .Select, target = target}, clipboard)
		res = r.handled
	case "mark", "commit":
		if a.i1 < 0 || a.i1 > 2 {
			return false
		}
		kind := re.Kind.Mark if a.op == "mark" else re.Kind.Commit
		r = dispatch(p, re.Event{kind = kind, text = TOKEN_STR[a.i1]}, clipboard)
		res = r.handled
	case "cancel":
		was := p.comp.active
		r = dispatch(p, re.Event{kind = .Cancel}, clipboard)
		res = r.handled && was
	case "undo", "redo":
		mods := window.Modifiers{.Command}
		if a.op == "redo" {
			mods = window.Modifiers{.Command, .Shift}
		}
		r = re.dispatch(p, key_event("z", mods), clipboard)
		after := rc.history(&p.cmds)
		if a.op == "undo" {
			res = (was_composing && r.handled && !p.comp.active) || after.undo < before_hist.undo
		} else {
			// A preview that changed the text clears redo when accepted.
			res = !preview_changes_text && after.redo < before_hist.redo
		}
	case "down":
		visible, valid := tokens_of(rc.text(active_owner(p)), context.temp_allocator)
		if !valid || a.i1 < 0 || a.i1 > len(visible) {
			return false
		}
		x, y := f64(PANEL_X - 5), f64(PANEL_Y + 5)
		if a.f2 {
			found: bool
			x, y, found = hit_point(s, a.i1)
			if !found {return false}
		}
		mods := window.Modifiers{.Shift} if a.f1 else window.Modifiers{}
		r = dispatch(p, re.Event{kind = .Down, x = x, y = y, mods = mods}, clipboard)
		res = r.handled || !a.f2
	case "drag":
		if a.i1 < 0 || a.i1 > len(tokens) {
			return false
		}
		x, y, found := hit_point(s, a.i1)
		if !found {
			return false
		}
		r = dispatch(p, re.Event{kind = .Drag, x = x, y = y}, clipboard)
		res = r.handled
	case "up":
		r = dispatch(p, re.Event{kind = .Up}, clipboard)
		res = r.handled
	case "copy", "cut":
		s.clip.write_ok = a.f1
		writes := s.clip.writes
		name := "c" if a.op == "copy" else "x"
		r = dispatch(p, key_event(name, window.Modifiers{.Command}), clipboard)
		res = s.clip.writes > writes
		if a.op == "cut" {
			res = res && r.changed
		}
	case "paste":
		s.clip.read_ok = a.f1
		s.clip.present = a.f2
		s.clip.value = s.clip.written
		r = dispatch(p, key_event("v", window.Modifiers{.Command}), clipboard)
		res = a.f2 && r.changed && r.err == .None
	case "layout":
		failed = re.layout(p) != .None
		res = true
	case "scroll":
		if a.i1 == 0 || a.i1 < -2 || a.i1 > 2 {
			return false
		}
		r = dispatch(p, re.Event{kind = .Scroll, x = PANEL_X + 5, y = PANEL_Y + 5, dy = f64(a.i1) * LINE_HEIGHT, precise = true}, clipboard)
		res = true
	case "reserve":
		_, ok := re.frames_reserve(&s.frames)
		res = ok
	case "encode":
		if a.i1 < 0 || a.i1 >= re.SLOT_COUNT {
			return false
		}
		st := re.state(p)
		if st.current {
			s.seq += 1
			res = re.frames_encoded(&s.frames, a.i1, s.seq, st.generation)
		} else {
			re.frames_cancel(&s.frames, a.i1)
			res = false
		}
	case "reconcile":
		if a.i1 < 0 || u64(a.i1) > u64(max(u32)) {
			return false
		}
		s.confirmed, s.abandoned = re.frames_reconcile(&s.frames, u32(a.i1))
		res = s.confirmed != {} || s.abandoned != {}
	case "complete":
		if a.i1 < 0 || a.i1 >= re.SLOT_COUNT || a.i2 < 0 {
			return false
		}
		// The callback names its own incarnation; the window drain confirms, then completes.
		inc := u64(a.i2)
		gen := s.frames.slots[a.i1].gen
		done := re.Complete_Result.Ignored
		if re.frames_confirm(&s.frames, a.i1, inc) {
			done = re.frames_complete(&s.frames, a.i1, inc)
		}
		res = done == .Done
		if res {
			// The public acknowledgement must distinguish an older generation (Stale), the
			// live one (None) and one that never existed (Invalid).
			live := re.state(p).generation
			want: re.Error = .None
			if gen < live {
				want = .Stale
			} else if gen > live {
				want = .Invalid
			}
			got := re.frame_finished(p, gen, a.f1)
			failed = got == .Invalid || got != want
		}
	case:
		return false
	}
	s.retired = int(s.frames.released - released)
	s.act = a
	s.res = res
	s.err = r.err != .None || failed
	after_hist := rc.history(&p.cmds)
	accepted_preview := after_hist.undo == before_hist.undo + 1 if preview_changes_text else
		a.op != "undo" && a.op != "cancel" && after_hist == before_hist
	s.resolved_ime = was_composing && !p.comp.active && preview == rc.text(&p.cmds) && accepted_preview
	s.bumped = generation(s) != before_gen
	return true
}

tokens_valid :: proc(tokens: []int) -> bool {
	for t in tokens {
		if t < 0 || t >= len(TOKEN_UNITS) {return false}
	}
	return true
}

// The public marked range: presence, then both UTF-16 endpoints taken from the expected visible
// tokens at ofr and ofr + the mark's length. A mark outside those tokens is rejected.
compare_marked :: proc(e: Expected, got: rc.Optional_Range, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := q.check_field(diffs, "api_marked", e.comp, got.present)
	if !e.comp || !got.present {return ok}
	// ofr is bounded before the subtraction, so an extreme offset cannot wrap the sum.
	in_tokens := tokens_valid(e.vt) && e.ofr >= 0 && e.ofr <= len(e.vt) && len(e.mk) <= len(e.vt) - e.ofr
	if !q.check_field(diffs, "api_marked_tokens", true, in_tokens) {return false}
	want := rc.UTF16_Range{units_before(e.vt, e.ofr), units_before(e.vt, e.ofr + len(e.mk))}
	return q.check_field(diffs, "api_marked_range", want, got.value) && ok
}

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	p := &s.p
	ok := true
	a := s.act
	ok = q.check_field(diffs, "op", e.op, a.op) && ok
	ok = q.check_field(diffs, "i1", e.i1, a.i1) && ok
	ok = q.check_field(diffs, "i2", e.i2, a.i2) && ok
	ok = q.check_field(diffs, "f1", e.f1, a.f1) && ok
	ok = q.check_field(diffs, "f2", e.f2, a.f2) && ok
	ok = q.check_field(diffs, "res", e.res, s.res) && ok
	ok = q.check_field(diffs, "err", e.err, s.err) && ok
	ok = q.check_field(diffs, "resolvedIme", e.resolved_ime, s.resolved_ime) && ok
	ok = q.check_field(diffs, "bumped", e.bumped, s.bumped) && ok

	visible_owner := active_owner(p)
	// All three observations exist before any of them is compared.
	committed, committed_ok := tokens_of(rc.text(&p.cmds), context.temp_allocator)
	visible, visible_ok := tokens_of(rc.text(visible_owner), context.temp_allocator)
	written, written_ok := tokens_of(s.clip.written, context.temp_allocator)
	if !q.check_field(diffs, "replay_storage", true, committed_ok && visible_ok && written_ok) {
		return false
	}
	ok = q.check_list(diffs, "text", e.text, committed[:]) && ok
	ok = q.check_list(diffs, "vt", e.vt, visible[:]) && ok
	ok = q.check_field(diffs, "foc", e.foc, p.focused) && ok
	ok = q.check_field(diffs, "comp", e.comp, p.comp.active) && ok
	ok = q.check_field(diffs, "selk", true, e.selk) && ok
	sel := rc.selection(&p.cmds)
	ok = q.check_field(diffs, "sa", e.sa, index_of_byte(committed[:], sel.anchor)) && ok
	ok = q.check_field(diffs, "sh", e.sh, index_of_byte(committed[:], sel.head)) && ok
	vsel := rc.selection(visible_owner)
	ok = q.check_field(diffs, "vsa", e.vsa, index_of_byte(visible[:], vsel.anchor)) && ok
	ok = q.check_field(diffs, "vsh", e.vsh, index_of_byte(visible[:], vsel.head)) && ok
	// Public UTF-16 queries, checked against the model's expected tokens and never against
	// Panel fields: the length, the ordered selection and the marked range.
	// Every expected token is validated before the first UTF-16 sum over them.
	if q.check_field(diffs, "vt_tokens", true, tokens_valid(e.vt)) {
		exp_len := int(units_before(e.vt, len(e.vt)))
		ok = q.check_field(diffs, "api_len", exp_len, int(re.length_utf16(p))) && ok
		lo_i, hi_i := min(e.vsa, e.vsh), max(e.vsa, e.vsh)
		want := rc.UTF16_Range{units_before(e.vt, lo_i), units_before(e.vt, hi_i)}
		ok = q.check_field(diffs, "api_sel", want, re.selected_range(p)) && ok
		ok = compare_marked(e, re.marked_range(p), diffs) && ok
	} else {
		ok = false
	}
	if e.comp && p.comp.active {
		ok = q.check_field(diffs, "ofr", e.ofr, index_of_byte(committed[:], p.comp.orig.from)) && ok
		ok = q.check_field(diffs, "oto", e.oto, index_of_byte(committed[:], p.comp.orig.to)) && ok
		from := index_of_byte(visible[:], p.comp.ins.from)
		to := index_of_byte(visible[:], p.comp.ins.to)
		marked := visible[from:to] if from >= 0 && to >= from else []int{}
		ok = q.check_list(diffs, "mk", e.mk, marked) && ok
	}
	h := rc.history(&p.cmds)
	ok = q.check_field(diffs, "us", e.us_len, h.undo) && ok
	ok = q.check_field(diffs, "rs", e.rs_len, h.redo) && ok
	ok = q.check_list(diffs, "clip", e.clip, written[:]) && ok
	ok = q.check_field(diffs, "drag", e.drag, p.dragging) && ok
	ok = q.check_field(diffs, "sc", e.sc, int(p.scroll_y / LINE_HEIGHT + 0.5)) && ok
	ok = q.check_field(diffs, "rv", e.rv, p.reveal) && ok
	st := re.state(p)
	ok = q.check_field(diffs, "fresh", e.fresh, st.current) && ok
	ok = q.check_field(diffs, "dirty", e.dirty, st.dirty) && ok
	ok = q.check_field(diffs, "sx", e.sx, s.sx) && ok
	ok = compare_slots(e, s, diffs) && ok
	ok = q.check_field(diffs, "cr", e.cr, int(s.frames.created)) && ok
	ok = q.check_field(diffs, "rel", e.rel, int(s.frames.released)) && ok
	ok = q.check_field(diffs, "dfd", e.dfd, s.frames.deferred) && ok
	ok = q.check_field(diffs, "sq", e.sq, int(s.seq)) && ok
	ok = q.check_field(diffs, "ni", e.ni, int(s.frames.next_inc)) && ok
	ok = q.check_field(diffs, "cf", e.cf, s.confirmed) && ok
	ok = q.check_field(diffs, "ab", e.ab, s.abandoned) && ok
	ok = q.check_field(diffs, "rd", e.rd, s.retired) && ok
	ok = q.check_field(diffs, "outstanding", e.cr - e.rel, int(re.frames_outstanding(&s.frames))) && ok
	return ok
}

// The state, sequence and incarnation of every frame slot.
compare_slots :: proc(e: Expected, s: ^State, diffs: ^[dynamic]q.Field_Diff) -> bool {
	slots, seqs, incs: [re.SLOT_COUNT]int
	for slot, i in s.frames.slots {
		slots[i], seqs[i], incs[i] = int(slot.state), int(slot.seq), int(slot.inc)
	}
	ok := q.check_list(diffs, "fs", e.fs, slots[:])
	ok = q.check_list(diffs, "fq", e.fq, seqs[:]) && ok
	ok = q.check_list(diffs, "fi", e.fi, incs[:]) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(s: ^State) {
	if s.ready {
		re.destroy(&s.p)
	}
	delete(s.clip.written)
	s^ = {}
}

editor_driver :: proc() -> q.Driver(State, Expected, Action) {
	return {
		name            = "rich_editor",
		decode_action   = decode_action,
		decode_expected = decode_expected,
		apply_init      = apply_init,
		apply_step      = apply_step,
		compare         = compare,
		action_name     = action_name,
		cleanup         = cleanup,
	}
}

main :: proc() {
	os.exit(q.run_cli(editor_driver()))
}
