package main

// Real Odin replay of odin/rich_paint/paint.qnt ITF traces.
//
// Each trace starts from `init` and then drives the production ledger procedures of
// odin/rich_paint/ledger.odin (the same ones painter.odin and encode.odin call) with decoded
// inputs only: the operation, a frame index, a handle selector, a panel index, a page set,
// the injected encode failure and a page. Handles are built from the ACTUAL ledger state, so
// a "live" handle is whatever the production slot currently accepts; expected outputs are
// never assigned to actual state. After init and after every step the returned error, slot
// and panel, all frames (phase, generation, panels, pinned pages), pins, residency,
// counters and the pre-state witness are compared field by field, and the production
// invariant check `ledger_safe` must hold.
//
// The model's constants are mirrored below from paint.qnt: two frames, two panels per frame,
// three pages of which two may be resident, generation ceiling three, owner 77.
// Memory: values decoded for a step live in the driver's per-step arena.

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import rp ".."
import rl "../../rich_layout"
import q "../../../vendor/raven/quint-odin"

FRAMES :: 2
MAXP :: 2
PAGES :: 3
CAP :: 2
CEIL :: 3
OWNER :: 77
MAXF :: 3

// The face table of paint.qnt: name, wght coordinate and whether an axis exists.
Model_Face :: struct {
	name:  string,
	value: f64,
	axis:  bool,
}

MODEL_FACES := [6]Model_Face {
	{"Face-A", 400, true},
	{"Face-A", 500, true},
	{"Face-A", 600, true},
	{"Face-A", 0, false},
	{"Face-B", 400, true},
	{"Face-A", 0h7ff8_0000_0000_0000, true}, // NaN, inadmissible
}

Exp_Faces :: struct {
	ids:   [MAXF]int,
	count: int,
}

model_detail :: proc(face: Model_Face) -> (d: rl.Face_Detail) {
	if face.axis {
		d.identity.axis_count = 1
		d.identity.axes[0] = rl.Face_Axis{0x77676874, face.value}
	}
	d.origin = rl.Face_Origin{system = true, base_size = 16, size = 16, weight = 400}
	return d
}

Exp_Panel :: struct {
	phase: string,
	pages: [PAGES]int,
	count: int,
}

Exp_Frame :: struct {
	phase:  string,
	gen:    u64,
	panels: [MAXP]Exp_Panel,
	count:  int,
}

Exp_Led :: struct {
	frames:    [FRAMES]Exp_Frame,
	pins:      [PAGES]int,
	resident:  [PAGES]bool,
	epochs:    [PAGES]int,
	writes:    [PAGES]int,
	submitted: int,
	retired:   int,
	aborted:   int,
	alive:     bool,
}

Action :: struct {
	op:    string,
	frame: int,
	sel:   string,
	panel: int,
	pages: [PAGES]int,
	count: int,
	fail:  bool,
	page:  int,
	face:  int,
}

Expected :: struct {
	op:    string,
	err:   string,
	slot:  int,
	panel: int,
	led:   Exp_Led,
	pre:   Exp_Led,
	face_id:          int,
	fonts, pre_fonts: Exp_Faces,
}

State :: struct {
	fonts:     [MAXF]rp.Font_Rec,
	n_fonts:   int,
	pre_fonts: Exp_Faces,
	face_id:   int,
	l:     rp.Ledger,
	writes: [PAGES]int, // admitted CPU texel writes per page (the painter's atlas_write gate)
	pre:   Exp_Led,
	op:    string,
	err:   string,
	slot:  int,
	panel: int,
	ready: bool,
}

VARS := []string {
	"op", "a_frame", "a_sel", "a_panel", "a_pages", "a_fail", "a_page", "r_err", "r_slot", "r_panel", "led", "pre",
	"a_face", "r_face", "fonts", "pre_fonts",
}

LED_FIELDS := []string{"frames", "pins", "resident", "epochs", "writes", "submitted", "retired", "aborted", "alive"}
FRAME_FIELDS := []string{"phase", "gen", "panels"}
PANEL_FIELDS := []string{"phase", "pages"}

err_name :: proc(e: rp.Error) -> string {
	return strings.to_lower(fmt.tprintf("%v", e), context.temp_allocator)
}

frame_phase_name :: proc(p: rp.Frame_Phase) -> string {
	switch p {
	case .Free:
		return "free"
	case .Open:
		return "open"
	case .Poisoned:
		return "poisoned"
	case .Submitted:
		return "submitted"
	case .Dead:
		return "dead"
	}
	return "?"
}

panel_phase_name :: proc(p: rp.Panel_Phase) -> string {
	switch p {
	case .Prepared:
		return "prepared"
	case .Encoded:
		return "encoded"
	}
	return "?"
}

// ---------------------------------------------------------------------------
// Decoding

decode_ints :: proc(v: q.Value, out: []int) -> (n: int, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	if len(list) > len(out) {
		return 0, q.Decode_Fault{kind = .Type_Mismatch, detail = "list longer than the model bound"}
	}
	for item, k in list {
		out[k] = q.expect_int(item, int) or_return
	}
	return len(list), nil
}

decode_panel :: proc(v: q.Value) -> (p: Exp_Panel, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, PANEL_FIELDS) or_return
	p.phase = q.expect_string(q.field_value(rec, "phase")) or_return
	p.count = decode_ints(q.field_value(rec, "pages"), p.pages[:]) or_return
	return p, nil
}

decode_frame :: proc(v: q.Value) -> (f: Exp_Frame, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, FRAME_FIELDS) or_return
	f.phase = q.expect_string(q.field_value(rec, "phase")) or_return
	f.gen = q.expect_int(q.field_value(rec, "gen"), u64) or_return
	panels := q.expect_list(q.field_value(rec, "panels")) or_return
	if len(panels) > MAXP {
		return {}, q.Decode_Fault{kind = .Type_Mismatch, detail = "too many panels"}
	}
	for item, k in panels {
		f.panels[k] = decode_panel(item) or_return
	}
	f.count = len(panels)
	return f, nil
}

decode_led :: proc(v: q.Value) -> (l: Exp_Led, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, LED_FIELDS) or_return
	frames := q.expect_list(q.field_value(rec, "frames")) or_return
	if len(frames) != FRAMES {
		return {}, q.Decode_Fault{kind = .Type_Mismatch, detail = "frame list must have exactly two entries"}
	}
	for item, k in frames {
		l.frames[k] = decode_frame(item) or_return
	}
	pins := q.expect_list(q.field_value(rec, "pins")) or_return
	resident := q.expect_list(q.field_value(rec, "resident")) or_return
	epochs := q.expect_list(q.field_value(rec, "epochs")) or_return
	writes := q.expect_list(q.field_value(rec, "writes")) or_return
	if len(pins) != PAGES || len(resident) != PAGES || len(epochs) != PAGES || len(writes) != PAGES {
		return {}, q.Decode_Fault{kind = .Type_Mismatch, detail = "page lists must have exactly three entries"}
	}
	for k in 0 ..< PAGES {
		l.pins[k] = q.expect_int(pins[k], int) or_return
		l.resident[k] = q.expect_bool(resident[k]) or_return
		l.epochs[k] = q.expect_int(epochs[k], int) or_return
		l.writes[k] = q.expect_int(writes[k], int) or_return
	}
	l.submitted = q.expect_int(q.field_value(rec, "submitted"), int) or_return
	l.retired = q.expect_int(q.field_value(rec, "retired"), int) or_return
	l.aborted = q.expect_int(q.field_value(rec, "aborted"), int) or_return
	l.alive = q.expect_bool(q.field_value(rec, "alive")) or_return
	return l, nil
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.frame = q.expect_int(q.field_value(row, "a_frame"), int) or_return
	r.sel = q.expect_string(q.field_value(row, "a_sel")) or_return
	r.panel = q.expect_int(q.field_value(row, "a_panel"), int) or_return
	r.count = decode_ints(q.field_value(row, "a_pages"), r.pages[:]) or_return
	r.fail = q.expect_bool(q.field_value(row, "a_fail")) or_return
	r.page = q.expect_int(q.field_value(row, "a_page"), int) or_return
	r.face = q.expect_int(q.field_value(row, "a_face"), int) or_return
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.err = q.expect_string(q.field_value(row, "r_err")) or_return
	r.slot = q.expect_int(q.field_value(row, "r_slot"), int) or_return
	r.panel = q.expect_int(q.field_value(row, "r_panel"), int) or_return
	r.led = decode_led(q.field_value(row, "led")) or_return
	r.pre = decode_led(q.field_value(row, "pre")) or_return
	r.face_id = q.expect_int(q.field_value(row, "r_face"), int) or_return
	r.fonts.count = decode_ints(q.field_value(row, "fonts"), r.fonts.ids[:]) or_return
	r.pre_fonts.count = decode_ints(q.field_value(row, "pre_fonts"), r.pre_fonts.ids[:]) or_return
	return r, nil
}

// Resident production records named back to model faces by name and identity.
resident_faces :: proc(s: ^State) -> (out: Exp_Faces) {
	out.count = s.n_fonts
	for rec, i in s.fonts[:s.n_fonts] {
		out.ids[i] = -1
		for face, id in MODEL_FACES {
			if rec.name == face.name && rec.identity == model_detail(face).identity {
				out.ids[i] = id
			}
		}
	}
	return out
}

// Drives the production lookup decision; a created record holds no native font.
apply_face :: proc(s: ^State, a: Action) -> bool {
	s.err = "none"
	if a.op == "forget" {
		s.n_fonts = 0
		return true
	}
	if a.face < 0 || a.face >= len(MODEL_FACES) {
		return false
	}
	face := MODEL_FACES[a.face]
	detail := model_detail(face)
	id, admission := rp.font_admit(s.fonts[:s.n_fonts], MAXF, face.name, 16, &detail)
	switch admission {
	case .Hit:
		s.face_id = id
	case .Create:
		if id != s.n_fonts || id >= MAXF {
			return false
		}
		s.fonts[id] = rp.Font_Rec{name = face.name, size = 16, enriched = true, identity = detail.identity}
		s.n_fonts += 1
		s.face_id = id
	case .Bad_Face:
		s.err = "bad_face"
	case .Limit:
		s.err = "limit"
	}
	return true
}

// ---------------------------------------------------------------------------
// Actual state

snapshot :: proc(l: ^rp.Ledger, writes: [PAGES]int) -> (s: Exp_Led) {
	s.alive = l.ready
	s.writes = writes
	if !l.ready {
		return s
	}
	for f, i in l.frames {
		s.frames[i].phase = frame_phase_name(f.phase)
		s.frames[i].gen = f.gen
		s.frames[i].count = len(f.panels)
		for p, k in f.panels {
			s.frames[i].panels[k].phase = panel_phase_name(p.phase)
			s.frames[i].panels[k].count = p.count
			for page, m in f.pages[p.first:p.first + p.count] {
				s.frames[i].panels[k].pages[m] = int(page)
			}
		}
	}
	for k in 0 ..< PAGES {
		s.pins[k] = int(l.pins[k])
		s.resident[k] = l.resident[k]
		s.epochs[k] = int(l.epochs[k])
	}
	s.submitted = int(l.submitted)
	s.retired = int(l.retired)
	s.aborted = int(l.aborted)
	return s
}

// force_idle retires every pending frame so the ledger can be destroyed between traces.
force_idle :: proc(l: ^rp.Ledger) {
	if !l.ready {
		return
	}
	for f, i in l.frames {
		h := rp.Frame_Handle{l.owner, u32(i), f.gen}
		#partial switch f.phase {
		case .Open, .Poisoned:
			rp.ledger_abort(l, h)
		case .Submitted:
			rp.ledger_complete(l, rp.Token{h.owner, h.slot, h.gen})
		}
	}
}

handle_of :: proc(l: ^rp.Ledger, slot: int, sel: string) -> rp.Frame_Handle {
	h := rp.Frame_Handle {
		owner = l.owner,
		slot  = u32(slot),
	}
	if slot >= 0 && slot < len(l.frames) {
		h.gen = l.frames[slot].gen
	}
	switch sel {
	case "stale":
		h.gen -= 1
	case "foreign":
		h.owner += 1
	}
	return h
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	if a.op != "init" {
		return false
	}
	cleanup(s)
	if rp.ledger_init(&s.l, context.allocator, OWNER, FRAMES, MAXP, PAGES, CAP, CEIL) != .None {
		return false
	}
	s.op = "init"
	s.err = "none"
	s.ready = true
	s.pre = snapshot(&s.l, s.writes)
	return true
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	if !s.ready {
		return false
	}
	l := &s.l
	s.pre = snapshot(l, s.writes)
	s.op = a.op
	s.slot, s.panel, s.face_id = 0, 0, 0
	s.pre_fonts = resident_faces(s)
	if a.op == "face" || a.op == "forget" {
		return apply_face(s, a)
	}
	err: rp.Error
	h := handle_of(l, a.frame, a.sel)
	switch a.op {
	case "begin":
		begun, e := rp.ledger_begin(l)
		err = e
		if e == .None {
			s.slot = int(begun.slot)
		}
	case "prepare":
		pages: [PAGES]u32
		for k in 0 ..< a.count {
			pages[k] = u32(a.pages[k])
		}
		ph, e := rp.ledger_prepare(l, h, pages[:a.count])
		err = e
		if e == .None {
			s.slot = int(ph.frame.slot)
			s.panel = int(ph.index)
		}
	case "encode":
		err = rp.ledger_encode(l, rp.Panel_Handle{frame = h, index = u32(a.panel)}, a.fail)
	case "submit":
		_, err = rp.ledger_submit(l, h)
	case "abort":
		err = rp.ledger_abort(l, h)
	case "complete":
		err = rp.ledger_complete(l, rp.Token{h.owner, h.slot, h.gen})
	case "load":
		err = rp.ledger_load(l, u32(a.page))
	case "evict":
		err = rp.ledger_evict(l, u32(a.page))
	case "reset":
		err = rp.ledger_reset(l, u32(a.page))
	case "write":
		// The painter's gate in front of replaceRegion (atlas_write): resident, then writable.
		switch {
		case !l.ready:
			err = .Not_Ready
		case a.page < 0 || a.page >= PAGES:
			err = .Bad_Input
		case !l.resident[a.page]:
			err = .Stale
		case !rp.ledger_writable(l, u32(a.page)):
			err = .Pinned
		case:
			s.writes[a.page] += 1
		}
	case "destroy":
		err = rp.ledger_destroy(l)
		if err == .None {
			s.writes = {}
		}
	case:
		return false
	}
	s.err = err_name(err)
	return true
}

// ---------------------------------------------------------------------------
// Comparison

label :: proc(parts: ..string) -> string {
	return strings.concatenate(parts, context.temp_allocator)
}

index_label :: proc(name: string, k: int, field: string) -> string {
	return fmt.tprintf("%s[%d].%s", name, k, field)
}

check_led :: proc(diffs: ^[dynamic]q.Field_Diff, name: string, want, got: Exp_Led) -> bool {
	ok := q.check_field(diffs, label(name, ".alive"), want.alive, got.alive)
	if !want.alive || !got.alive {
		return ok // a destroyed ledger owns nothing; only liveness is observable
	}
	for i in 0 ..< FRAMES {
		w, g := want.frames[i], got.frames[i]
		frames_name := label(name, ".frames")
		ok = q.check_field(diffs, index_label(frames_name, i, "phase"), w.phase, g.phase) && ok
		ok = q.check_field(diffs, index_label(frames_name, i, "gen"), w.gen, g.gen) && ok
		ok = q.check_field(diffs, index_label(frames_name, i, "panels"), w.count, g.count) && ok
		if w.count != g.count {
			continue
		}
		for k in 0 ..< w.count {
			wp, gp := w.panels[k], g.panels[k]
			base := fmt.tprintf("%s.frames[%d].panels", name, i)
			ok = q.check_field(diffs, index_label(base, k, "phase"), wp.phase, gp.phase) && ok
			ok = q.check_field(diffs, index_label(base, k, "count"), wp.count, gp.count) && ok
			if wp.count == gp.count {
				ok = q.check_list(diffs, index_label(base, k, "pages"), wp.pages[:wp.count], gp.pages[:gp.count]) && ok
			}
		}
	}
	want_pins, got_pins := want.pins, got.pins
	want_resident, got_resident := want.resident, got.resident
	ok = q.check_list(diffs, label(name, ".pins"), want_pins[:], got_pins[:]) && ok
	ok = q.check_list(diffs, label(name, ".resident"), want_resident[:], got_resident[:]) && ok
	want_epochs, got_epochs := want.epochs, got.epochs
	ok = q.check_list(diffs, label(name, ".epochs"), want_epochs[:], got_epochs[:]) && ok
	want_writes, got_writes := want.writes, got.writes
	ok = q.check_list(diffs, label(name, ".writes"), want_writes[:], got_writes[:]) && ok
	ok = q.check_field(diffs, label(name, ".submitted"), want.submitted, got.submitted) && ok
	ok = q.check_field(diffs, label(name, ".retired"), want.retired, got.retired) && ok
	ok = q.check_field(diffs, label(name, ".aborted"), want.aborted, got.aborted) && ok
	return ok
}

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	ok = q.check_field(diffs, "op", e.op, s.op) && ok
	ok = q.check_field(diffs, "r_err", e.err, s.err) && ok
	ok = q.check_field(diffs, "r_slot", e.slot, s.slot) && ok
	ok = q.check_field(diffs, "r_panel", e.panel, s.panel) && ok
	ok = check_led(diffs, "led", e.led, snapshot(&s.l, s.writes)) && ok
	ok = check_led(diffs, "pre", e.pre, s.pre) && ok
	ok = q.check_field(diffs, "r_face", e.face_id, s.face_id) && ok
	want_fonts, got_fonts := e.fonts, resident_faces(s)
	ok = q.check_list(diffs, "fonts", want_fonts.ids[:want_fonts.count], got_fonts.ids[:got_fonts.count]) && ok
	want_before, got_before := e.pre_fonts, s.pre_fonts
	ok = q.check_list(diffs, "pre_fonts", want_before.ids[:want_before.count], got_before.ids[:got_before.count]) && ok
	if !rp.ledger_safe(&s.l) {
		append(diffs, q.Field_Diff{"ledger_safe", "true", "false"})
		ok = false
	}
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(s: ^State) {
	if s.ready {
		force_idle(&s.l)
		rp.ledger_destroy(&s.l)
	}
	s^ = {}
}

main :: proc() {
	driver := q.Driver(State, Expected, Action) {
		name            = "rich_paint",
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
