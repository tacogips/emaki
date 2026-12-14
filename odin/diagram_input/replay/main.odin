#+build darwin
package main

// Real Odin replay of odin/diagram_input/input.qnt ITF traces.
//
// Every trace runs against fresh production owners: a diagram_catalog catalog, a
// diagram_edit.Session holding element-one at x = 0, element-two at x = 200 and a straight
// connector between them (generation 1, empty history), and an input Controller. The only
// inputs are the decoded action fields (op, arg, flag): the driver converts them to semantic
// events at screen points computed from the controller's actual camera and the actual document,
// then drives the production controller, hit tests, guarded reducer and history. Nothing in
// the expected state is copied into the implementation.
//
// Every variable of the model is compared after every step against what the real owners
// report: document summaries read from the live session and its real undo/redo revision
// chains, selection, gesture kind and preview delta, draft, camera index, interaction token,
// status, generation, epochs and the projected overlay (preview x of both elements). The
// pre-state is captured from the actual owners before each step.

import dg "../../diagram"
import cat "../../diagram_catalog"
import edit "../../diagram_edit"
import input ".."
import q "../../../vendor/raven/quint-odin"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:unicode/utf8"

VARS := []string{"op", "arg", "flag", "st", "changed", "cur", "pre", "pv1", "pv2"}
S_FIELDS := []string {
	"doc",
	"undo",
	"redo",
	"gen",
	"sess",
	"catv",
	"editable",
	"sel1",
	"sel2",
	"selc",
	"drag",
	"dx",
	"mq",
	"draft",
	"dn",
	"cam",
	"serial",
}
DOC_FIELDS := []string{"e1", "x1", "f1", "l1", "e2", "x2", "f2", "l2", "c", "l3"}

Doc_M :: struct {
	e1:     bool,
	x1:     int,
	f1:     bool,
	l1:     int,
	e2:     bool,
	x2:     int,
	f2:     bool,
	l2:     int,
	c:      bool,
	l3:     int,
}

S_M :: struct {
	doc:      Doc_M,
	undo:     []Doc_M,
	redo:     []Doc_M,
	gen:      int,
	sess:     int,
	catv:     int,
	editable: bool,
	sel1:     bool,
	sel2:     bool,
	selc:     bool,
	drag:     string,
	dx:       int,
	mq:       int,
	draft:    int,
	dn:       int,
	cam:      int,
	serial:   int,
}

Action :: struct {
	op:   string,
	arg:  int,
	flag: bool,
}

Expected :: struct {
	op:      string,
	arg:     int,
	flag:    bool,
	st:      string,
	changed: bool,
	cur:     S_M,
	pre:     S_M,
	pv1:     int,
	pv2:     int,
}

decode_doc :: proc(v: q.Value) -> (d: Doc_M, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, DOC_FIELDS) or_return
	d.e1 = q.expect_bool(q.field_value(rec, "e1")) or_return
	d.x1 = q.expect_int(q.field_value(rec, "x1"), int) or_return
	d.f1 = q.expect_bool(q.field_value(rec, "f1")) or_return
	d.l1 = q.expect_int(q.field_value(rec, "l1"), int) or_return
	d.e2 = q.expect_bool(q.field_value(rec, "e2")) or_return
	d.x2 = q.expect_int(q.field_value(rec, "x2"), int) or_return
	d.f2 = q.expect_bool(q.field_value(rec, "f2")) or_return
	d.l2 = q.expect_int(q.field_value(rec, "l2"), int) or_return
	d.c = q.expect_bool(q.field_value(rec, "c")) or_return
	d.l3 = q.expect_int(q.field_value(rec, "l3"), int) or_return
	return d, nil
}

decode_docs :: proc(v: q.Value, a: mem.Allocator) -> (out: []Doc_M, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	out = q.alloc_slice(Doc_M, len(list), a) or_return
	for item, i in list {
		out[i] = decode_doc(item) or_return
	}
	return out, nil
}

decode_s :: proc(v: q.Value, a: mem.Allocator) -> (s: S_M, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, S_FIELDS) or_return
	s.doc = decode_doc(q.field_value(rec, "doc")) or_return
	s.undo = decode_docs(q.field_value(rec, "undo"), a) or_return
	s.redo = decode_docs(q.field_value(rec, "redo"), a) or_return
	s.gen = q.expect_int(q.field_value(rec, "gen"), int) or_return
	s.sess = q.expect_int(q.field_value(rec, "sess"), int) or_return
	s.catv = q.expect_int(q.field_value(rec, "catv"), int) or_return
	s.editable = q.expect_bool(q.field_value(rec, "editable")) or_return
	s.sel1 = q.expect_bool(q.field_value(rec, "sel1")) or_return
	s.sel2 = q.expect_bool(q.field_value(rec, "sel2")) or_return
	s.selc = q.expect_bool(q.field_value(rec, "selc")) or_return
	s.drag = q.expect_string(q.field_value(rec, "drag")) or_return
	s.dx = q.expect_int(q.field_value(rec, "dx"), int) or_return
	s.mq = q.expect_int(q.field_value(rec, "mq"), int) or_return
	s.draft = q.expect_int(q.field_value(rec, "draft"), int) or_return
	s.dn = q.expect_int(q.field_value(rec, "dn"), int) or_return
	s.cam = q.expect_int(q.field_value(rec, "cam"), int) or_return
	s.serial = q.expect_int(q.field_value(rec, "serial"), int) or_return
	return s, nil
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.arg = q.expect_int(q.field_value(row, "arg"), int) or_return
	r.flag = q.expect_bool(q.field_value(row, "flag")) or_return
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.arg = q.expect_int(q.field_value(row, "arg"), int) or_return
	r.flag = q.expect_bool(q.field_value(row, "flag")) or_return
	r.st = q.expect_string(q.field_value(row, "st")) or_return
	r.changed = q.expect_bool(q.field_value(row, "changed")) or_return
	r.cur = decode_s(q.field_value(row, "cur"), a) or_return
	r.pre = decode_s(q.field_value(row, "pre"), a) or_return
	r.pv1 = q.expect_int(q.field_value(row, "pv1"), int) or_return
	r.pv2 = q.expect_int(q.field_value(row, "pv2"), int) or_return
	return r, nil
}

// ---------------------------------------------------------------------------------------
// Real owners
// ---------------------------------------------------------------------------------------

State :: struct {
	ready:       bool,
	lib:         ^cat.Load_Result,
	sess:        edit.Session,
	ctl:         input.Controller,
	sess_epoch:  u64,
	cat_epoch:   u64,
	op:          string, // owned copy of the retained trace string
	arg:         int,
	flag:        bool,
	st:          string,
	changed:     bool,
	pre:         S_M,
	pre_undo:    [dynamic]Doc_M,
	pre_redo:    [dynamic]Doc_M,
	press_world: [2]f64,
}

seed_session :: proc(s: ^State) -> bool {
	o: edit.Owned_Doc
	if !edit.doc_new(&o, "doc", "Document", context.allocator) {return false}
	defer edit.doc_destroy(&o)
	els := [2]edit.Element {
		{id = "element-one", shape = "flowchart/rect", x = 0, y = 0, w = 100, h = 100, z = "a"},
		{id = "element-two", shape = "flowchart/rect", x = 200, y = 0, w = 100, h = 100, z = "b"},
	}
	conns := [1]edit.Connector {
		{
			id = "conn",
			from = edit.Attached_Ep{el = "element-one", port = "e"},
			to = edit.Attached_Ep{el = "element-two", port = "w"},
			routing = .Straight,
			z = "c",
		},
	}
	o.doc.elements = els[:]
	o.doc.connectors = conns[:]
	status := edit.session_init(&s.sess, &o.doc, cat.view(&s.lib.catalog), context.allocator)
	o.doc.elements = nil // the owned region never owned the stack-resident seed
	o.doc.connectors = nil
	return status == .Ok
}

binding :: proc(s: ^State) -> input.Binding {
	return input.Binding{session = &s.sess, catalog = &s.lib.catalog, session_epoch = s.sess_epoch, catalog_epoch = s.cat_epoch}
}

find_el :: proc(d: ^edit.Doc, id: string) -> int {
	for i in 0 ..< len(d.elements) {
		if d.elements[i].id == id {return i}
	}
	return -1
}

// Label code: 0 absent, 1 empty, 2 and 3 one and two multibyte scalars, -1 anything else.
label_code :: proc(text: string, has: bool) -> int {
	if !has {return 0}
	switch text {
	case "":
		return 1
	case "é":
		return 2
	case "éé":
		return 3
	}
	return -1
}

observe_doc :: proc(d: ^edit.Doc) -> Doc_M {
	m := Doc_M {
		x1 = -1,
		x2 = -1,
	}
	if i := find_el(d, "element-one"); i >= 0 {
		el := &d.elements[i]
		m.e1 = true
		m.x1 = int(el.x)
		m.f1 = el.flip_x
		for l in el.labels {
			if l.key == "main" {m.l1 = label_code(l.value, true)}
		}
	}
	if i := find_el(d, "element-two"); i >= 0 {
		el := &d.elements[i]
		m.e2 = true
		m.x2 = int(el.x)
		m.f2 = el.flip_x
		for l in el.labels {
			if l.key == "main" {m.l2 = label_code(l.value, true)}
		}
	}
	if len(d.connectors) > 0 {
		m.c = true
		text, has := d.connectors[0].label.?
		m.l3 = label_code(text, has)
	}
	return m
}

stack_docs :: proc(top: ^edit.Revision, a: mem.Allocator) -> [dynamic]Doc_M {
	out := make([dynamic]Doc_M, 0, 4, a)
	for r := top; r != nil; r = r.link {
		append(&out, observe_doc(&r.doc))
	}
	return out
}

drag_name :: proc(k: input.Drag_Kind) -> string {
	#partial switch k {
	case .None:
		return "none"
	case .Move:
		return "move"
	case .Marquee:
		return "marquee"
	}
	return "other"
}

// Reads the live owners; the stack slices live in `a`.
observe :: proc(s: ^State, a: mem.Allocator) -> S_M {
	c := &s.ctl
	doc := edit.snapshot(&s.sess).doc
	m: S_M
	m.doc = observe_doc(doc)
	undo := stack_docs(s.sess.undo_top, a)
	redo := stack_docs(s.sess.redo_top, a)
	m.undo = undo[:]
	m.redo = redo[:]
	m.gen = int(edit.generation(&s.sess))
	m.sess = int(s.sess_epoch)
	m.catv = int(s.cat_epoch)
	m.editable = c.editable
	for id in input.controller_selection(c) {
		if id == "element-one" {m.sel1 = true}
		if id == "element-two" {m.sel2 = true}
		// Matched by the connector's fixed ID: a selection leaked past the connector's deletion
		// must stay visible to the comparison.
		if id == "conn" {m.selc = true}
	}
	m.drag = drag_name(c.drag.kind)
	#partial switch c.drag.kind {
	case .Move:
		m.dx = int(c.drag.cur.x)
	case .Marquee:
		cx := c.drag.cur.x
		cy := c.drag.cur.y
		if (cx == -20 && cy == -80) || (cx == -10 && cy == -60) {
			m.mq = 0
		} else if cx == 50 && cy == 50 {
			m.mq = 1
		} else if cx == 250 && cy == 50 {
			m.mq = 2
		} else {
			m.mq = -1
		}
	}
	if c.draft.active {
		switch c.draft.id {
		case "element-one":
			m.draft = 1
		case "element-two":
			m.draft = 2
		case:
			m.draft = 3
		}
		m.dn = utf8.rune_count(c.draft.text[:])
	}
	m.cam = int(c.camera.pan_x / 1000)
	m.serial = int(c.serial)
	return m
}

// Preview x of the element in the real overlay, or -1.
preview_x :: proc(fr: ^input.Frame, id: string) -> int {
	for p in fr.overlay.preview_elements {
		if p.id == id {return int(p.element.x)}
	}
	return -1
}

// ---------------------------------------------------------------------------------------
// Driver
// ---------------------------------------------------------------------------------------

apply_init :: proc(s: ^State, a: Action) -> bool {
	if a.op != "init" {return false}
	s.lib = new(cat.Load_Result)
	if !cat.load_builtin(s.lib, context.allocator) {return false}
	s.sess_epoch = 1
	s.cat_epoch = 1
	if !seed_session(s) {return false}
	if input.controller_init(&s.ctl, context.allocator) != .Ok {return false}
	s.ctl.editable = true
	if input.controller_set_viewport(&s.ctl, {800, 600}) != .Ok {return false}
	if input.controller_bind(&s.ctl, binding(s)) != .Ok {return false}
	s.ready = true
	s.op = strings.clone("init")
	s.st = "ok"
	s.pre_undo = make([dynamic]Doc_M, 0, 4, context.allocator)
	s.pre_redo = make([dynamic]Doc_M, 0, 4, context.allocator)
	capture_pre(s) // at init the pre-state witness equals the state
	return true
}

capture_pre :: proc(s: ^State) {
	m := observe(s, context.temp_allocator)
	delete(s.pre_undo)
	delete(s.pre_redo)
	s.pre_undo = make([dynamic]Doc_M, 0, len(m.undo), context.allocator)
	s.pre_redo = make([dynamic]Doc_M, 0, len(m.redo), context.allocator)
	append(&s.pre_undo, ..m.undo)
	append(&s.pre_redo, ..m.redo)
	s.pre = m
	s.pre.undo = s.pre_undo[:]
	s.pre.redo = s.pre_redo[:]
}

// Screen point of a world point under the actual camera.
screen :: proc(s: ^State, p: [2]f64) -> [2]f64 {
	x, y := dg.camera_world_to_screen_f64(s.ctl.camera, p.x, p.y)
	return {x, y}
}

// Use the upper interior. A flipped horizontal port routes through the center.
item_world :: proc(s: ^State, k: int) -> (p: [2]f64, ok: bool) {
	d := edit.snapshot(&s.sess).doc
	i1 := find_el(d, "element-one")
	i2 := find_el(d, "element-two")
	switch k {
	case 1:
		if i1 < 0 {return {}, false}
		return {d.elements[i1].x + 50, d.elements[i1].y + 28}, true
	case 2:
		if i2 < 0 {return {}, false}
		return {d.elements[i2].x + 50, d.elements[i2].y + 28}, true
	case 3:
		if i1 < 0 || i2 < 0 || len(d.connectors) == 0 {return {}, false}
		return {(d.elements[i1].x + 100 + d.elements[i2].x) / 2, 50}, true
	}
	return {}, false
}

send :: proc(s: ^State, ev: input.Event, allowed: ..input.Status) -> (input.Status, input.Outcome, bool) {
	out: input.Outcome
	st := input.handle_event(&s.ctl, ev, &out, context.allocator)
	if st == .Ok {return st, out, true}
	for ok in allowed {
		if ok == st {return st, out, true}
	}
	input.outcome_destroy(&out)
	return st, {}, false
}

status_text :: proc(st: input.Status) -> string {
	#partial switch st {
	case .Stale:
		return "stale"
	case .Read_Only:
		return "read_only"
	case .Reducer:
		return "rejected"
	case .Invalid_Argument:
		return "invalid"
	}
	return "ok"
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	if !s.ready {return false}
	capture_pre(s)
	delete(s.op)
	s.op = strings.clone(a.op) // trace strings are borrowed only for this step
	s.arg = a.arg
	s.flag = a.flag
	s.st = "ok"
	s.changed = false

	status := input.Status.Ok
	out: input.Outcome
	have := false
	defer if have {input.outcome_destroy(&out)}
	run :: proc(s: ^State, ev: input.Event, stp: ^input.Status, outp: ^input.Outcome, havep: ^bool, allowed: ..input.Status) -> bool {
		if havep^ {
			input.outcome_destroy(outp)
			havep^ = false
		}
		st, o, ok := send(s, ev, ..allowed)
		stp^ = st
		if !ok {return false}
		outp^ = o
		havep^ = true
		return true
	}

	switch a.op {
	case "press":
		p, ok := item_world(s, a.arg)
		if !ok {return false}
		s.press_world = p
		if !run(s, input.Pointer_Down{pos = screen(s, p), button = .Left, shift = a.flag}, &status, &out, &have) {return false}
	case "press_blank":
		s.press_world = {-20, -80}
		if !run(s, input.Pointer_Down{pos = screen(s, s.press_world), button = .Left, shift = a.flag}, &status, &out, &have) {return false}
	case "move":
		p := s.press_world + [2]f64{f64(a.arg), 0}
		if !run(s, input.Pointer_Move{pos = screen(s, p)}, &status, &out, &have) {return false}
	case "move_mq":
		targets := [3][2]f64{{-10, -60}, {50, 50}, {250, 50}}
		if a.arg < 0 || a.arg > 2 {return false}
		if !run(s, input.Pointer_Move{pos = screen(s, targets[a.arg])}, &status, &out, &have) {return false}
	case "release":
		if !run(s, input.Pointer_Up{button = .Left}, &status, &out, &have) {return false}
	case "stale_release":
		// Every continuation kind with an obsolete token is Stale and changes nothing.
		if s.ctl.serial < 2 {return false}
		old := s.ctl.serial - 1
		ev: input.Event
		switch a.arg {
		case 0:
			ev = input.Pointer_Up{button = .Left, token = old}
		case 1:
			ev = input.Pointer_Exit{button = .Left, token = old}
		case 2:
			ev = input.Key_Event{cmd = .Escape, token = old}
		case 3:
			ev = input.Key_Event{cmd = .Backspace, token = old}
		case 4:
			ev = input.Text_Input{text = "é", token = old}
		case 5:
			ev = input.Pointer_Move{pos = screen(s, s.press_world), token = old}
		case 6:
			ev = input.Key_Event{cmd = .Focus_Lost, token = old}
		case:
			return false
		}
		if !run(s, ev, &status, &out, &have, .Stale) {return false}
		if status != .Stale {return false}
	case "reject_release":
		// A release with a new final sample that the reducer rejects (an unknown target ID):
		// the drag, its preview, the sample and the revision must survive untouched.
		if s.ctl.drag.kind != .Move || len(s.ctl.drag.ids) == 0 {return false}
		orig := s.ctl.drag.ids[0]
		bad := strings.clone("no-such-element")
		s.ctl.drag.ids[0] = bad
		sample := screen(s, s.press_world + [2]f64{s.ctl.drag.cur.x + 5, 0})
		ok := run(s, input.Pointer_Up{button = .Left, pos = sample}, &status, &out, &have, .Reducer)
		s.ctl.drag.ids[0] = orig
		delete(bad)
		if !ok || status != .Reducer {return false}
	case "invalid":
		// A nil allocator is an invalid argument and never touches the controller.
		switch a.arg {
		case 0:
			dummy: input.Outcome
			status = input.handle_event(&s.ctl, input.Pointer_Up{button = .Left}, &dummy, mem.Allocator{})
		case 1:
			fr: input.Frame
			status = input.frame_build(&s.ctl, &fr, mem.Allocator{})
		case:
			return false
		}
		if status != .Invalid_Argument {return false}
	case "external_lazy":
		// An external edit with no synchronization before the next event: the event itself
		// finds the obsolete gesture or draft, reports Stale and commits nothing.
		res: edit.Batch_Result
		ids := [1]string{"element-two"}
		edit.apply_batch(&s.sess, []edit.Reducer_Op{edit.Move_Elements{ids = ids[:], dx = 10}}, &res, context.allocator)
		eok := res.ok
		edit.batch_result_destroy(&res)
		if !eok {return false}
		ev: input.Event
		switch a.arg {
		case 0:
			ev = input.Pointer_Up{button = .Left}
		case 1:
			ev = input.Key_Event{cmd = .Enter}
		case:
			return false
		}
		if !run(s, ev, &status, &out, &have, .Stale) {return false}
		if status != .Stale {return false}
	case "cancel":
		switch a.arg {
		case 0:
			if !run(s, input.Key_Event{cmd = .Escape}, &status, &out, &have) {return false}
		case 1:
			if !run(s, input.Key_Event{cmd = .Focus_Lost}, &status, &out, &have) {return false}
		case 2:
			if !run(s, input.Pointer_Exit{button = .Left}, &status, &out, &have) {return false}
		case:
			return false
		}
	case "cam":
		if !run(s, input.Wheel{pos = {0, 0}, delta = {f64(10 * a.arg), 0}}, &status, &out, &have) {return false}
	case "begin_label":
		p, ok := item_world(s, a.arg)
		if !ok {return false}
		if !run(s, input.Double_Click{pos = screen(s, p)}, &status, &out, &have) {return false}
	case "type":
		if !run(s, input.Text_Input{text = "é"}, &status, &out, &have) {return false}
	case "backspace":
		if !run(s, input.Key_Event{cmd = .Backspace}, &status, &out, &have) {return false}
	case "commit":
		if !run(s, input.Key_Event{cmd = .Enter}, &status, &out, &have) {return false}
	case "delete":
		if !run(s, input.Key_Event{cmd = .Delete}, &status, &out, &have, .Read_Only) {return false}
	case "flip":
		if !run(s, input.Key_Event{cmd = .Flip_H}, &status, &out, &have, .Read_Only) {return false}
	case "undo":
		if !run(s, input.Key_Event{cmd = .Undo}, &status, &out, &have, .Read_Only) {return false}
	case "redo":
		if !run(s, input.Key_Event{cmd = .Redo}, &status, &out, &have, .Read_Only) {return false}
	case "external":
		res: edit.Batch_Result
		ids := [1]string{"element-two"}
		edit.apply_batch(&s.sess, []edit.Reducer_Op{edit.Move_Elements{ids = ids[:], dx = 10}}, &res, context.allocator)
		ok := res.ok
		edit.batch_result_destroy(&res)
		if !ok {return false}
		if input.controller_sync(&s.ctl) != .Ok {return false}
		s.changed = true
	case "reload":
		next := new(cat.Load_Result)
		if !cat.load_builtin(next, context.allocator) {
			free(next)
			return false
		}
		cr: edit.Catalog_Result
		edit.replace_catalog(&s.sess, cat.view(&next.catalog), &cr, context.allocator)
		cok := cr.status == .Ok
		edit.catalog_result_destroy(&cr)
		if !cok {
			cat.load_result_destroy(next)
			free(next)
			return false
		}
		old := s.lib
		s.lib = next
		s.cat_epoch += 1
		if input.controller_bind(&s.ctl, binding(s)) != .Ok {return false}
		// The previous catalog is released promptly: nothing borrows it any more.
		cat.load_result_destroy(old)
		free(old)
	case "swap":
		input.controller_detach(&s.ctl)
		edit.session_destroy(&s.sess)
		if !seed_session(s) {return false}
		s.sess_epoch += 1
		if input.controller_bind(&s.ctl, binding(s)) != .Ok {return false}
	case "editable":
		input.controller_set_editable(&s.ctl, a.flag)
	case:
		return false
	}
	if have {s.changed = out.doc_changed}
	if a.op == "external" || a.op == "external_lazy" {s.changed = true}
	s.st = status_text(status)
	return true
}

compare_doc :: proc(diffs: ^[dynamic]q.Field_Diff, prefix: string, e, a: Doc_M) -> bool {
	if e == a {return true}
	return q.check_field(diffs, prefix, e, a)
}

compare_s :: proc(diffs: ^[dynamic]q.Field_Diff, p: string, e, a: S_M) -> bool {
	ok := true
	f :: proc(p, n: string) -> string {return fmt.tprintf("%s.%s", p, n)}
	ok = compare_doc(diffs, f(p, "doc"), e.doc, a.doc) && ok
	ok = q.check_list(diffs, f(p, "undo"), e.undo, a.undo) && ok
	ok = q.check_list(diffs, f(p, "redo"), e.redo, a.redo) && ok
	ok = q.check_field(diffs, f(p, "gen"), e.gen, a.gen) && ok
	ok = q.check_field(diffs, f(p, "sess"), e.sess, a.sess) && ok
	ok = q.check_field(diffs, f(p, "catv"), e.catv, a.catv) && ok
	ok = q.check_field(diffs, f(p, "editable"), e.editable, a.editable) && ok
	ok = q.check_field(diffs, f(p, "sel1"), e.sel1, a.sel1) && ok
	ok = q.check_field(diffs, f(p, "sel2"), e.sel2, a.sel2) && ok
	ok = q.check_field(diffs, f(p, "selc"), e.selc, a.selc) && ok
	ok = q.check_field(diffs, f(p, "drag"), e.drag, a.drag) && ok
	ok = q.check_field(diffs, f(p, "dx"), e.dx, a.dx) && ok
	ok = q.check_field(diffs, f(p, "mq"), e.mq, a.mq) && ok
	ok = q.check_field(diffs, f(p, "draft"), e.draft, a.draft) && ok
	ok = q.check_field(diffs, f(p, "dn"), e.dn, a.dn) && ok
	ok = q.check_field(diffs, f(p, "cam"), e.cam, a.cam) && ok
	ok = q.check_field(diffs, f(p, "serial"), e.serial, a.serial) && ok
	return ok
}

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	ok = q.check_field(diffs, "op", e.op, s.op) && ok
	ok = q.check_field(diffs, "arg", e.arg, s.arg) && ok
	ok = q.check_field(diffs, "flag", e.flag, s.flag) && ok
	ok = q.check_field(diffs, "st", e.st, s.st) && ok
	ok = q.check_field(diffs, "changed", e.changed, s.changed) && ok
	actual := observe(s, context.temp_allocator)
	ok = compare_s(diffs, "cur", e.cur, actual) && ok
	ok = compare_s(diffs, "pre", e.pre, s.pre) && ok
	// The projected overlay: preview x of both elements.
	fr: input.Frame
	pv1 := -1
	pv2 := -1
	fst := input.frame_build(&s.ctl, &fr, context.allocator)
	if fst == .Ok {
		pv1 = preview_x(&fr, "element-one")
		pv2 = preview_x(&fr, "element-two")
		// The overlay must carry the model's selection, marquee and label draft.
		osel1, osel2, oselc := false, false, false
		for id in fr.overlay.selected_ids {
			switch id {
			case "element-one":
				osel1 = true
			case "element-two":
				osel2 = true
			case "conn":
				oselc = true
			}
		}
		ok = q.check_field(diffs, "overlay.sel1", e.cur.sel1, osel1) && ok
		ok = q.check_field(diffs, "overlay.sel2", e.cur.sel2, osel2) && ok
		ok = q.check_field(diffs, "overlay.selc", e.cur.selc, oselc) && ok
		_, has_mq := fr.overlay.marquee_world.?
		ok = q.check_field(diffs, "overlay.marquee", e.cur.drag == "marquee", has_mq) && ok
		odraft, odn := 0, 0
		if el, has := fr.overlay.editing_label.?; has {
			switch el.id {
			case "element-one":
				odraft = 1
			case "element-two":
				odraft = 2
			case:
				odraft = 3
			}
			odn = utf8.rune_count_in_string(el.text)
		}
		ok = q.check_field(diffs, "overlay.draft", e.cur.draft, odraft) && ok
		ok = q.check_field(diffs, "overlay.dn", e.cur.dn, odn) && ok
		input.frame_destroy(&fr)
	} else {
		ok = q.check_field(diffs, "frame_status", "ok", input.status_string(fst)) && ok
	}
	ok = q.check_field(diffs, "pv1", e.pv1, pv1) && ok
	ok = q.check_field(diffs, "pv2", e.pv2, pv2) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(s: ^State) {
	delete(s.op)
	delete(s.pre_undo)
	delete(s.pre_redo)
	if s.ready {
		input.controller_detach(&s.ctl)
		input.controller_destroy(&s.ctl)
		edit.session_destroy(&s.sess)
		cat.load_result_destroy(s.lib)
		free(s.lib)
	}
	s^ = {}
}

main :: proc() {
	driver := q.Driver(State, Expected, Action) {
		name            = "diagram_input_controller",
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
