package main

// Independent real-gesture replay of odin/page_catalog/gesture.qnt ITF traces.
//
// Every trace gets a fresh pc.Gesture bound to fresh storage. Nothing from the
// expected state initializes or repairs the owner: the typed dispatch decodes
// only the action inputs (op and the `inp` record) and builds concrete
// fixtures from them (documents, the two frames, the points, serial tags and
// aspect arrays described in gesture.qnt), then calls the production
// operations. After init and every action the observables are taken from the
// owner (gesture_state), from the returned Outcome and from this runner's own
// record of terminal serials, and compared field by field with the decoded
// state: op, all inputs, own, pre, out and terms.
//
// Witnesses are counted only after every field matched, and printed as
// `WITNESS <name> <count>` lines on stdout after the run (also for failures).
//
// Memory: decoded values live in the driver's per-step arena. Everything the
// runner retains is fixed-size and copied out of borrowed Outcome slices
// before the next call. The runner allocates nothing itself.

import "core:fmt"
import "core:math"
import "core:mem"
import "core:os"
import page_core "../../page"
import pc ".."
import q "../../../vendor/raven/quint-odin"

VARS := []string{"op", "inp", "own", "pre", "out", "terms"}
IN_FIELDS := []string{"tag", "pt", "fr", "lay", "asp", "doc", "foc", "mode", "cap"}
OWN_FIELDS := []string{"mode", "doc", "serial", "active", "cser", "cpage", "cframe", "crect", "samples", "cap"}
RECT_FIELDS := []string{"l", "t", "r", "b"}
PT_FIELDS := []string{"x", "y"}
OUT_FIELDS := []string{"k", "page", "serial", "why", "pts"}

MAX_PTS :: 8
MAX_TERMS :: 256

// ---- Decoded shapes ---------------------------------------------------------

In :: struct {
	tag, pt, fr, lay, asp, doc, foc, mode, cap: int,
}

Pt :: struct {
	x, y: int,
}

Rc :: struct {
	l, t, r, b: int,
}

Own :: struct {
	mode, doc, serial: int,
	active:            bool,
	cser, cpage:       int,
	cframe:            int,
	crect:             Rc,
	samples:           []Pt,
	cap:               int,
}

Out :: struct {
	k, page, serial, why: int,
	pts:                  []Pt,
}

Action :: struct {
	op:  string,
	inp: In,
}

Expected :: struct {
	action: Action,
	own:    Own,
	pre:    Own,
	out:    Out,
	terms:  []int,
}

decode_in :: proc(v: q.Value) -> (r: In, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, IN_FIELDS) or_return
	r.tag = q.expect_int(q.field_value(rec, "tag"), int) or_return
	r.pt = q.expect_int(q.field_value(rec, "pt"), int) or_return
	r.fr = q.expect_int(q.field_value(rec, "fr"), int) or_return
	r.lay = q.expect_int(q.field_value(rec, "lay"), int) or_return
	r.asp = q.expect_int(q.field_value(rec, "asp"), int) or_return
	r.doc = q.expect_int(q.field_value(rec, "doc"), int) or_return
	r.foc = q.expect_int(q.field_value(rec, "foc"), int) or_return
	r.mode = q.expect_int(q.field_value(rec, "mode"), int) or_return
	r.cap = q.expect_int(q.field_value(rec, "cap"), int) or_return
	return r, nil
}

decode_pt :: proc(v: q.Value) -> (p: Pt, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, PT_FIELDS) or_return
	p.x = q.expect_int(q.field_value(rec, "x"), int) or_return
	p.y = q.expect_int(q.field_value(rec, "y"), int) or_return
	return p, nil
}

decode_pts :: proc(v: q.Value, a: mem.Allocator) -> (pts: []Pt, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	pts = q.alloc_slice(Pt, len(list), a) or_return
	for item, i in list {
		pts[i] = decode_pt(item) or_return
	}
	return pts, nil
}

decode_rect :: proc(v: q.Value) -> (r: Rc, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, RECT_FIELDS) or_return
	r.l = q.expect_int(q.field_value(rec, "l"), int) or_return
	r.t = q.expect_int(q.field_value(rec, "t"), int) or_return
	r.r = q.expect_int(q.field_value(rec, "r"), int) or_return
	r.b = q.expect_int(q.field_value(rec, "b"), int) or_return
	return r, nil
}

decode_own :: proc(v: q.Value, a: mem.Allocator) -> (o: Own, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, OWN_FIELDS) or_return
	o.mode = q.expect_int(q.field_value(rec, "mode"), int) or_return
	o.doc = q.expect_int(q.field_value(rec, "doc"), int) or_return
	o.serial = q.expect_int(q.field_value(rec, "serial"), int) or_return
	o.active = q.expect_bool(q.field_value(rec, "active")) or_return
	o.cser = q.expect_int(q.field_value(rec, "cser"), int) or_return
	o.cpage = q.expect_int(q.field_value(rec, "cpage"), int) or_return
	o.cframe = q.expect_int(q.field_value(rec, "cframe"), int) or_return
	o.crect = decode_rect(q.field_value(rec, "crect")) or_return
	o.samples = decode_pts(q.field_value(rec, "samples"), a) or_return
	o.cap = q.expect_int(q.field_value(rec, "cap"), int) or_return
	return o, nil
}

decode_out :: proc(v: q.Value, a: mem.Allocator) -> (o: Out, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, OUT_FIELDS) or_return
	o.k = q.expect_int(q.field_value(rec, "k"), int) or_return
	o.page = q.expect_int(q.field_value(rec, "page"), int) or_return
	o.serial = q.expect_int(q.field_value(rec, "serial"), int) or_return
	o.why = q.expect_int(q.field_value(rec, "why"), int) or_return
	o.pts = decode_pts(q.field_value(rec, "pts"), a) or_return
	return o, nil
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.inp = decode_in(q.field_value(row, "inp")) or_return
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	r.action = decode_action(row, a) or_return
	r.own = decode_own(q.field_value(row, "own"), a) or_return
	r.pre = decode_own(q.field_value(row, "pre"), a) or_return
	r.out = decode_out(q.field_value(row, "out"), a) or_return
	list := q.expect_list(q.field_value(row, "terms")) or_return
	r.terms = q.alloc_slice(int, len(list), a) or_return
	for item, i in list {
		r.terms[i] = q.expect_int(item, int) or_return
	}
	return r, nil
}

// ---- Fixtures (the concrete meaning of the abstract inputs) -----------------

// Documents: 0 revision 1 pages [4,7); 1 revision 2 pages [4,7); 2 revision 3 empty.
DOCS := [3]pc.Document{{1, 12, {4, 7}}, {2, 12, {4, 7}}, {3, 12, {6, 6}}}
MALFORMED :: pc.Document{9, 3, {5, 4}}
ASPECTS := [8]f64{0.75, 0.75, 0.75, 0.75, 0.75, 0.75, 0.75, 0.75}

point_of :: proc(p: int) -> pc.Point {
	switch p {
	case 0:
		return {60, 40}
	case 1:
		return {125, 40}
	case 2:
		return {180, 40}
	case 3:
		return {120, 40}
	case 4:
		return {500, 500}
	case 5:
		return {math.nan_f64(), 0}
	case 6:
		return {60, 248}
	case 7:
		return {60, 120}
	}
	return {}
}

make_layout :: proc(doc: pc.Document, fr, lay: int) -> (l: pc.Layout, ok: bool) {
	switch fr {
	case 1:
		l, ok = pc.layout(doc, pc.Viewport{300, 400, 0}, 120, 8, 1)
	case 2:
		l, ok = pc.layout(doc, pc.Viewport{300, 400, 80}, 120, 0, 2)
	case:
		return {}, false
	}
	if !ok {
		return {}, false
	}
	if lay == 1 {
		l.metrics.cols += 1 // a forged record
	}
	return l, true
}

doc_for :: proc(d: int, allow_malformed: bool) -> (doc: pc.Document, ok: bool) {
	if d >= 0 && d <= 2 {
		return DOCS[d], true
	}
	if allow_malformed && d == 3 {
		return MALFORMED, true
	}
	return {}, false
}

// The serial a tag stands for, from the owner's own counter.
serial_for :: proc(g: ^pc.Gesture, tag: int) -> (u64, bool) {
	st, ok := pc.gesture_state(g)
	if !ok {
		return 0, false
	}
	switch tag {
	case 0:
		return st.last_serial, true
	case 1:
		if st.last_serial > 0 {
			return st.last_serial - 1, true
		}
		return 0, true
	case 2:
		return st.last_serial + 7, true
	}
	return 0, false
}

// ---- Implementation state ---------------------------------------------------

Obs :: struct {
	mode, doc, serial: int,
	active:            bool,
	cser, cpage:       int,
	cframe:            int,
	crect:             Rc,
	samples:           [MAX_PTS]Pt,
	n:                 int,
	cap:               int,
}

Out_Obs :: struct {
	k, page, serial, why: int,
	pts:                  [MAX_PTS]Pt,
	n:                    int,
}

State :: struct {
	up:            bool,
	g:             pc.Gesture,
	storage:       [MAX_PTS]page_core.Norm_Pt,
	op:            string, // a literal from the dispatch table
	inputs:        In,
	cur, pre:      Obs,
	out:           Out_Obs,
	terms:         [MAX_TERMS]int,
	nterms:        int,
	overflowed:    bool, // the previous step ended a pointer capture in Overflow
	inert:         bool, // this step is the first pointer event after such an overflow
}

int_of :: proc(f: f64) -> int {
	if f == math.floor(f) && abs(f) < 1e9 {
		return int(f)
	}
	return -999999 // not an integral rectangle edge: guaranteed mismatch
}

doc_id :: proc(d: pc.Document) -> int {
	for i in 0 ..< len(DOCS) {
		if DOCS[i] == d {
			return i
		}
	}
	return -1
}

observe :: proc(s: ^State) -> Obs {
	st, ok := pc.gesture_state(&s.g)
	if !ok {
		return Obs{mode = -1, doc = -1, serial = -1}
	}
	o := Obs {
		mode   = int(st.mode),
		doc    = doc_id(st.doc),
		serial = int(st.last_serial),
		active = st.active,
		cser   = int(st.capture.serial),
		cpage  = int(st.capture.page),
		cframe = int(st.capture.frame),
		crect  = Rc{int_of(st.capture.rect.left), int_of(st.capture.rect.top), int_of(st.capture.rect.right), int_of(st.capture.rect.bottom)},
		n      = len(st.points),
		cap    = st.capacity,
	}
	for i in 0 ..< min(len(st.points), MAX_PTS) {
		o.samples[i] = Pt{int(st.points[i].x), int(st.points[i].y)}
	}
	return o
}

kind_code :: proc(k: pc.Outcome_Kind) -> int {
	switch k {
	case .None:
		return 0
	case .Activate:
		return 1
	case .Lasso_Done:
		return 2
	case .Cancelled:
		return 3
	case .Overflow:
		return 4
	case .Invalid:
		return 5
	}
	return -1
}

why_code :: proc(r: pc.Reason) -> int {
	switch r {
	case .None:
		return 0
	case .Escape:
		return 1
	case .Document_Changed:
		return 2
	case .Mode_Changed:
		return 3
	case .Stale_Frame:
		return 4
	case .Serial_Exhausted:
		return 5
	case .Storage_Full:
		return 6
	case .Uninitialized:
		return 7
	case .Bad_Document:
		return 8
	case .Bad_Mode:
		return 9
	case .Bad_Layout:
		return 10
	case .Document_Mismatch:
		return 11
	case .Bad_Aspect_Count:
		return 12
	case .Bad_Point:
		return 13
	}
	return -1
}

// Copies the outcome out of the borrowed storage before anything else runs.
record :: proc(s: ^State, o: pc.Outcome) {
	s.out = Out_Obs {
		k      = kind_code(o.kind),
		page   = int(o.page),
		serial = int(o.serial),
		why    = why_code(o.reason),
		n      = len(o.points),
	}
	for i in 0 ..< min(len(o.points), MAX_PTS) {
		s.out.pts[i] = Pt{int(o.points[i].x), int(o.points[i].y)}
	}
	if s.out.serial > 0 && s.out.k >= 1 && s.out.k <= 5 && s.nterms < MAX_TERMS {
		s.terms[s.nterms] = s.out.serial
		s.nterms += 1
	}
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	i := a.inp
	if a.op != "init" || i.cap < 0 || i.cap > 4 || i.mode < 0 || i.mode > 1 || i.doc < 0 || i.doc > 2 {
		return false
	}
	if (In{cap = i.cap, mode = i.mode, doc = i.doc}) != i {
		return false
	}
	if !pc.gesture_init(&s.g, pc.Mode(i.mode), DOCS[i.doc], s.storage[:i.cap]) {
		return false
	}
	s.up = true
	s.op = "init"
	s.inputs = i
	s.cur = observe(s)
	s.pre = s.cur
	s.out = {}
	return true
}

// Unused inputs must be canonical zero for each op.
canonical :: proc(op: string, i: In) -> bool {
	allowed: In
	switch op {
	case "down":
		allowed = In{doc = i.doc, fr = i.fr, lay = i.lay, asp = i.asp, pt = i.pt}
	case "down_aspect":
		allowed = In{doc = i.doc, fr = i.fr, lay = i.lay, pt = i.pt}
	case "move":
		allowed = In{tag = i.tag, pt = i.pt}
	case "up":
		allowed = In{tag = i.tag, pt = i.pt, fr = i.fr}
	case "enter":
		allowed = In{doc = i.doc, foc = i.foc}
	case "escape":
	case "set_doc":
		allowed = In{doc = i.doc}
	case "set_mode":
		allowed = In{mode = i.mode}
	case:
		return false
	}
	return allowed == i
}

in_range :: proc(v, lo, hi: int) -> bool {
	return v >= lo && v <= hi
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	i := a.inp
	if !s.up || !canonical(a.op, i) {
		return false
	}
	if !in_range(i.tag, 0, 2) || !in_range(i.pt, 0, 7) || !in_range(i.lay, 0, 1) || !in_range(i.asp, 0, 1) || !in_range(i.doc, 0, 3) || !in_range(i.foc, 0, 7) || !in_range(i.mode, 0, 2) || !in_range(i.fr, 0, 2) {
		return false
	}
	s.pre = s.cur
	s.inputs = i
	s.inert = false
	pointer_event := a.op == "move" || a.op == "up"
	o: pc.Outcome
	switch a.op {
	case "down", "down_aspect":
		if i.fr == 0 || i.doc > 2 {
			return false
		}
		doc := DOCS[i.doc]
		l, ok := make_layout(doc, i.fr, i.lay)
		if !ok {
			return false
		}
		p := point_of(i.pt)
		if a.op == "down" {
			n := int(pc.document_len(doc))
			if i.asp == 1 {
				n += 1
			}
			o = pc.on_down(&s.g, l, ASPECTS[:n], p)
		} else {
			o = pc.on_down_aspect(&s.g, l, p, 0.75)
		}
	case "move":
		serial, ok := serial_for(&s.g, i.tag)
		if !ok {
			return false
		}
		o = pc.on_move(&s.g, serial, point_of(i.pt))
	case "up":
		if i.fr == 0 {
			return false
		}
		serial, ok := serial_for(&s.g, i.tag)
		if !ok {
			return false
		}
		o = pc.on_up(&s.g, serial, point_of(i.pt), u64(i.fr))
	case "enter":
		doc, ok := doc_for(i.doc, true)
		if !ok {
			return false
		}
		o = pc.on_key_enter(&s.g, doc, u32(i.foc))
	case "escape":
		o = pc.on_escape(&s.g)
	case "set_doc":
		doc, ok := doc_for(i.doc, true)
		if !ok {
			return false
		}
		o = pc.set_document(&s.g, doc)
	case "set_mode":
		o = pc.set_mode(&s.g, pc.Mode(i.mode))
	case:
		return false
	}
	s.op = a.op
	record(s, o)
	if pointer_event && s.overflowed {
		s.inert = true
	}
	s.overflowed = pointer_event && s.out.k == 4 && s.out.serial > 0
	s.cur = observe(s)
	return true
}

// ---- Comparison -------------------------------------------------------------

compare_own :: proc(diffs: ^[dynamic]q.Field_Diff, name: string, x: Own, a: ^Obs) -> bool {
	ok := true
	f :: proc(name, field: string) -> string {
		return fmt.tprintf("%s.%s", name, field)
	}
	ok = q.check_field(diffs, f(name, "mode"), x.mode, a.mode) && ok
	ok = q.check_field(diffs, f(name, "doc"), x.doc, a.doc) && ok
	ok = q.check_field(diffs, f(name, "serial"), x.serial, a.serial) && ok
	ok = q.check_field(diffs, f(name, "active"), x.active, a.active) && ok
	ok = q.check_field(diffs, f(name, "cser"), x.cser, a.cser) && ok
	ok = q.check_field(diffs, f(name, "cpage"), x.cpage, a.cpage) && ok
	ok = q.check_field(diffs, f(name, "cframe"), x.cframe, a.cframe) && ok
	ok = q.check_field(diffs, f(name, "crect.l"), x.crect.l, a.crect.l) && ok
	ok = q.check_field(diffs, f(name, "crect.t"), x.crect.t, a.crect.t) && ok
	ok = q.check_field(diffs, f(name, "crect.r"), x.crect.r, a.crect.r) && ok
	ok = q.check_field(diffs, f(name, "crect.b"), x.crect.b, a.crect.b) && ok
	ok = q.check_list(diffs, f(name, "samples"), x.samples, a.samples[:min(a.n, MAX_PTS)]) && ok
	ok = q.check_field(diffs, f(name, "samples.len"), len(x.samples), a.n) && ok
	ok = q.check_field(diffs, f(name, "cap"), x.cap, a.cap) && ok
	return ok
}

Witness :: enum {
	Active_None,
	Down_Miss,
	Browse_Activate,
	Browse_Miss_Release,
	Enter_Activate,
	Enter_Retires_Press,
	Enter_Ignored,
	Lasso_Done,
	Lasso_Clamped,
	Sample_Appended,
	Escape_Cancel,
	Mode_Cancel,
	Document_Cancel,
	Frame_Cancel,
	Replacement,
	Stale_Move,
	Stale_Up,
	Invalid_Bad_Layout,
	Invalid_Document_Mismatch,
	Invalid_Bad_Aspect_Count,
	Invalid_Bad_Point_Down,
	Invalid_Bad_Point_Move,
	Invalid_Bad_Point_Up,
	Invalid_Bad_Document,
	Invalid_Bad_Mode,
	Overflow_Down,
	Overflow_Move,
	Overflow_Up,
	Inert_After_Overflow,
}

witness_counts: [Witness]int
steps_matched: int
inits_matched: int

classify :: proc(s: ^State) {
	o := &s.out
	p := &s.pre
	hit :: proc(w: Witness) {
		witness_counts[w] += 1
	}
	if s.inert && o.k == 0 && s.op != "init" {
		hit(.Inert_After_Overflow)
	}
	switch s.op {
	case "down", "down_aspect":
		if p.active {
			hit(.Replacement)
		}
		switch o.k {
		case 0:
			if o.serial > 0 {
				hit(.Active_None)
			} else {
				hit(.Down_Miss)
			}
		case 4:
			if o.why == 6 {
				hit(.Overflow_Down)
			}
		case 5:
			switch o.why {
			case 10:
				hit(.Invalid_Bad_Layout)
			case 11:
				hit(.Invalid_Document_Mismatch)
			case 12:
				hit(.Invalid_Bad_Aspect_Count)
			case 13:
				hit(.Invalid_Bad_Point_Down)
			}
		}
	case "move":
		switch {
		case o.k == 4:
			hit(.Overflow_Move)
		case o.k == 5:
			hit(.Invalid_Bad_Point_Move)
		case p.active && s.inputs.tag != 0 && o.k == 0:
			hit(.Stale_Move)
		case p.active && o.k == 0 && s.cur.n > p.n:
			hit(.Sample_Appended)
		}
	case "up":
		switch o.k {
		case 0:
			if p.active && s.inputs.tag != 0 {
				hit(.Stale_Up)
			} else if p.active && p.mode == 0 {
				hit(.Browse_Miss_Release)
			}
		case 1:
			hit(.Browse_Activate)
		case 2:
			hit(.Lasso_Done)
			for j in 1 ..< min(o.n, MAX_PTS) {
				pt := o.pts[j]
				if pt.x == 0 || pt.x == 10000 || pt.y == 0 || pt.y == 10000 {
					hit(.Lasso_Clamped)
					break
				}
			}
		case 3:
			hit(.Frame_Cancel)
		case 4:
			hit(.Overflow_Up)
		case 5:
			hit(.Invalid_Bad_Point_Up)
		}
	case "enter":
		switch o.k {
		case 1:
			hit(.Enter_Activate)
			if p.active {
				hit(.Enter_Retires_Press)
			}
		case 0:
			hit(.Enter_Ignored)
		}
	case "escape":
		if o.k == 3 {
			hit(.Escape_Cancel)
		}
	case "set_doc":
		if o.k == 3 {
			hit(.Document_Cancel)
		} else if o.k == 5 {
			hit(.Invalid_Bad_Document)
		}
	case "set_mode":
		if o.k == 3 {
			hit(.Mode_Cancel)
		} else if o.k == 5 {
			hit(.Invalid_Bad_Mode)
		}
	}
}

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	x := e.action.inp
	y := s.inputs
	ok = q.check_field(diffs, "op", e.action.op, s.op) && ok
	ok = q.check_field(diffs, "inp.tag", x.tag, y.tag) && ok
	ok = q.check_field(diffs, "inp.pt", x.pt, y.pt) && ok
	ok = q.check_field(diffs, "inp.fr", x.fr, y.fr) && ok
	ok = q.check_field(diffs, "inp.lay", x.lay, y.lay) && ok
	ok = q.check_field(diffs, "inp.asp", x.asp, y.asp) && ok
	ok = q.check_field(diffs, "inp.doc", x.doc, y.doc) && ok
	ok = q.check_field(diffs, "inp.foc", x.foc, y.foc) && ok
	ok = q.check_field(diffs, "inp.mode", x.mode, y.mode) && ok
	ok = q.check_field(diffs, "inp.cap", x.cap, y.cap) && ok
	ok = compare_own(diffs, "own", e.own, &s.cur) && ok
	ok = compare_own(diffs, "pre", e.pre, &s.pre) && ok
	ok = q.check_field(diffs, "out.k", e.out.k, s.out.k) && ok
	ok = q.check_field(diffs, "out.page", e.out.page, s.out.page) && ok
	ok = q.check_field(diffs, "out.serial", e.out.serial, s.out.serial) && ok
	ok = q.check_field(diffs, "out.why", e.out.why, s.out.why) && ok
	ok = q.check_list(diffs, "out.pts", e.out.pts, s.out.pts[:min(s.out.n, MAX_PTS)]) && ok
	ok = q.check_field(diffs, "out.pts.len", len(e.out.pts), s.out.n) && ok
	ok = q.check_list(diffs, "terms", e.terms, s.terms[:s.nterms]) && ok
	if ok && len(diffs) == 0 {
		if s.op == "init" {
			inits_matched += 1
		} else {
			steps_matched += 1
			classify(s)
		}
	}
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(s: ^State) {
	s^ = {}
}

driver :: proc() -> q.Driver(State, Expected, Action) {
	return q.Driver(State, Expected, Action) {
		name = "page_catalog",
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
	fmt.printfln("COUNTS inits=%d steps=%d", inits_matched, steps_matched)
	for w in Witness {
		fmt.printfln("WITNESS %v %d", w, witness_counts[w])
	}
	os.exit(code)
}
