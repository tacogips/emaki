#+build darwin
package main

// Independent real-implementation replay of odin/window_commands/commands.qnt ITF traces.
//
// Each trace builds a fresh production headless win.Host (real catalog, edit.Session,
// controller, presenter and lifecycle) over one element "box" (x = 40, 100 x 100) and drives
// it only through production entry points. The inputs are the decoded action fields (op, a, b)
// and nothing else; no expected value ever initializes or repairs the actual state.
//
//   down, drag, up       win.host_pointer with screen points derived from the actual box
//                        position and the actual controller camera; the release point is the
//                        recorded press point plus the recorded drag offset
//   key_undo, key_redo   win.dispatch of the controller's history commands (the hook path)
//   close                lifecycle lc_close         detach  input.controller_detach
//   jmove, jempty, jundo, jredo, jread, jexport, jcam, jdup, jbad
//                        wc.execute, the production JSON dispatch, on the process main thread
//   init                 a fresh host (after free of the previous one)
//
// After every action the full post-state is read back from the real host (lifecycle phase,
// controller binding, content of the current revision and both stacks in order, generation,
// controller camera, capture, selection, clean flag, parsed baseline) and compared with the
// model. The pre-state ghosts are captured from the actual host before the step. The independent
// lifecycle invariants are also checked. The model's preview offset `drag` has no separate
// observable (its effect is the committed x after the release) and is not compared.
//
// Memory: values decoded for a step live in the driver's per-step arena. The host and its
// owners use context.allocator, which run_cli wraps in a tracking allocator; cleanup frees
// everything on every exit path.

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import wc ".."
import dg "../../diagram"
import edit "../../diagram_edit"
import codec "../../diagram_io"
import input "../../diagram_input"
import win "../../diagram_window"
import window "../../../vendor/gekko/window"
import q "../../../vendor/raven/quint-odin"

BOX :: "box"
SOURCE :: `{"k":"doc","v":1,"id":"d","title":"D","libraries":["flowchart"]}` + "\n" + `{"k":"el","id":"box","shape":"flowchart/rect","x":40,"y":40,"w":100,"h":100,"z":"a"}` + "\n"

Exp_S :: struct {
	live:     bool,
	bound:    bool,
	editable: bool,
	x:        int,
	undo:     []int,
	redo:     []int,
	gen:      int,
	cam:      int,
	cap:      bool,
	drag:     int,
	sel:      bool,
	clean:    bool,
	bx:       int,
	pl:       bool,
	pb:       bool,
	px:       int,
	pundo:    []int,
	predo:    []int,
	pgen:     int,
	pcam:     int,
	pcap:     bool,
	psel:     bool,
}

Action :: struct {
	op: string,
	a:  int,
	b:  bool,
}

Expected :: struct {
	action: Action,
	st:     Exp_S,
	ok:     bool,
	rep:    string,
	dd:     int,
}

// The actual state of the real host in the model's terms. Owned lists are freed by
// snap_destroy.
Snap :: struct {
	live:     bool,
	bound:    bool,
	editable: bool,
	x:        int,
	undo:     []int,
	redo:     []int,
	gen:      int,
	cam:      int,
	cap:      bool,
	sel:      bool,
	clean:    bool,
	bx:       int,
}

State :: struct {
	h:      ^win.Host,
	op:     string,
	ok:     bool,
	rep:    string,
	dd:     int,
	pre:    Snap, // the actual pre-state of the last step (ghosts)
	down_x: f64, // screen point of the last press
	down_y: f64,
	off:    int, // last drag offset (decoded input)
	ready:  bool,
	// The reply payload agreed with the observed host state (true when the step had none).
	payload_ok: bool,
}

VARS := []string{"op", "a", "b", "st", "ok", "rep", "dd"}
S_FIELDS := []string {
	"live",
	"bound",
	"editable",
	"x",
	"undo",
	"redo",
	"gen",
	"cam",
	"cap",
	"drag",
	"sel",
	"clean",
	"bx",
	"pl",
	"pb",
	"px",
	"pundo",
	"predo",
	"pgen",
	"pcam",
	"pcap",
	"psel",
}
OPS :: [?]string {
	"init",
	"down",
	"drag",
	"up",
	"key_undo",
	"key_redo",
	"close",
	"detach",
	"jmove",
	"jempty",
	"jundo",
	"jredo",
	"jread",
	"jexport",
	"jcam",
	"jdup",
	"jbad",
}
REPS :: [?]string{"-", "ok", "denied", "refused", "failed"}

// ---------------------------------------------------------------------------
// Decoding

decode_ints :: proc(v: q.Value, a: mem.Allocator) -> (out: []int, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	out = make([]int, len(list), a)
	for item, i in list {
		out[i] = q.expect_int(item, int) or_return
	}
	return out, nil
}

decode_snap :: proc(v: q.Value, a: mem.Allocator) -> (s: Exp_S, err: q.Decode_Error) {
	rec := q.expect_record(v) or_return
	q.require_exact_fields(rec, S_FIELDS) or_return
	int_field :: proc(rec: q.Record, name: string) -> (int, q.Decode_Error) {
		return q.expect_int(q.field_value(rec, name), int)
	}
	bool_field :: proc(rec: q.Record, name: string) -> (bool, q.Decode_Error) {
		return q.expect_bool(q.field_value(rec, name))
	}
	s.live = bool_field(rec, "live") or_return
	s.bound = bool_field(rec, "bound") or_return
	s.editable = bool_field(rec, "editable") or_return
	s.x = int_field(rec, "x") or_return
	s.undo = decode_ints(q.field_value(rec, "undo"), a) or_return
	s.redo = decode_ints(q.field_value(rec, "redo"), a) or_return
	s.gen = int_field(rec, "gen") or_return
	s.cam = int_field(rec, "cam") or_return
	s.cap = bool_field(rec, "cap") or_return
	s.drag = int_field(rec, "drag") or_return
	s.sel = bool_field(rec, "sel") or_return
	s.clean = bool_field(rec, "clean") or_return
	s.bx = int_field(rec, "bx") or_return
	s.pl = bool_field(rec, "pl") or_return
	s.pb = bool_field(rec, "pb") or_return
	s.px = int_field(rec, "px") or_return
	s.pundo = decode_ints(q.field_value(rec, "pundo"), a) or_return
	s.predo = decode_ints(q.field_value(rec, "predo"), a) or_return
	s.pgen = int_field(rec, "pgen") or_return
	s.pcam = int_field(rec, "pcam") or_return
	s.pcap = bool_field(rec, "pcap") or_return
	s.psel = bool_field(rec, "psel") or_return
	return s, nil
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	op := q.expect_string(q.field_value(row, "op")) or_return
	// The driver resets its decode arena between steps; keep only the literal.
	names := OPS
	for literal in names {
		if op == literal {
			r.op = literal
			break
		}
	}
	r.a = q.expect_int(q.field_value(row, "a"), int) or_return
	r.b = q.expect_bool(q.field_value(row, "b")) or_return
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	r.action = decode_action(row, a) or_return
	r.st = decode_snap(q.field_value(row, "st"), a) or_return
	r.ok = q.expect_bool(q.field_value(row, "ok")) or_return
	rep := q.expect_string(q.field_value(row, "rep")) or_return
	reps := REPS
	for literal in reps {
		if rep == literal {
			r.rep = literal
			break
		}
	}
	r.dd = q.expect_int(q.field_value(row, "dd"), int) or_return
	return r, nil
}

// ---------------------------------------------------------------------------
// Which raw fields an op reads. Everything else must be in its reset state.

valid_inputs :: proc(a: Action) -> bool {
	switch a.op {
	case "init", "jdup":
		return a.a == 0
	case "down", "up", "key_undo", "key_redo", "close", "detach", "jempty", "jundo", "jredo", "jread", "jexport", "jbad":
		return a.a == 0 && !a.b
	case "drag":
		return (a.a == 10 || a.a == 20 || a.a == 30) && !a.b
	case "jmove":
		return a.a >= 1 && a.a <= 5 && !a.b
	case "jcam":
		return (a.a == 0 || a.a == 10 || a.a == 20) && !a.b
	}
	return false
}

// ---------------------------------------------------------------------------
// The actual state in the model's terms

rev_x :: proc(rev: ^edit.Revision) -> int {
	for el in rev.doc.elements {
		if el.id == BOX {
			return int(el.x)
		}
	}
	return -1
}

// Stack contents bottom to top, like the model's lists (the session links top first).
stack_of :: proc(top: ^edit.Revision) -> []int {
	n := 0
	for r := top; r != nil; r = r.link {
		n += 1
	}
	out := make([]int, n)
	i := n - 1
	for r := top; r != nil; r = r.link {
		out[i] = rev_x(r)
		i -= 1
	}
	return out
}

// The x stored in the host's baseline text (the document at the last verified save).
baseline_x :: proc(h: ^win.Host) -> int {
	if len(h.canon) == 0 {
		return -1
	}
	pr: codec.Parse_Result
	codec.parse_doc_jsonl(h.canon, &pr, context.allocator)
	defer codec.parse_result_destroy(&pr)
	if !pr.ok {
		return -1
	}
	for el in pr.doc.doc.elements {
		if el.id == BOX {
			return int(el.x)
		}
	}
	return -1
}

snapshot :: proc(h: ^win.Host) -> Snap {
	e: Snap
	e.live = h.lc.phase == .Live && !h.lc.failed && !h.failed
	e.bound = h.ctrl.bound
	e.editable = !h.read_only
	snap := edit.snapshot(&h.sess)
	e.x = -1
	for el in snap.doc.elements {
		if el.id == BOX {
			e.x = int(el.x)
		}
	}
	e.undo = stack_of(h.sess.undo_top)
	e.redo = stack_of(h.sess.redo_top)
	e.gen = int(snap.generation)
	e.cam = int(input.controller_camera(&h.ctrl).pan_x / 100)
	e.cap = h.capture && h.ctrl.drag.kind != .None
	e.sel = len(h.ctrl.selected) == 1 && h.ctrl.selected[0] == BOX
	e.clean = h.lc.clean
	e.bx = baseline_x(h)
	return e
}

snap_destroy :: proc(s: ^Snap) {
	delete(s.undo)
	delete(s.redo)
	s^ = Snap{}
}

// ---------------------------------------------------------------------------
// Implementation steps

drop_host :: proc(s: ^State) {
	if s.h != nil {
		win.host_free(s.h)
		s.h = nil
	}
	snap_destroy(&s.pre)
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	if a.op != "init" || !valid_inputs(a) {
		return false
	}
	drop_host(s)
	h, ok := win.host_make_open(SOURCE, !a.b)
	if !ok {
		return false
	}
	s.h = h
	s.ready = true
	s.op = "init"
	s.ok = true
	s.rep = "-"
	s.dd = -1
	s.off = 0
	s.payload_ok = true
	s.pre = snapshot(h) // ghosts of the initial state equal the state itself
	return true
}

// Screen point of the center of the box under the actual camera.
box_point :: proc(h: ^win.Host) -> (x, y: f64) {
	bx := 0.0
	for el in edit.snapshot(&h.sess).doc.elements {
		if el.id == BOX {
			bx = el.x + el.w / 2
		}
	}
	return dg.camera_world_to_screen_f64(input.controller_camera(&h.ctrl), bx, 90)
}

ptr :: proc(h: ^win.Host, kind: window.Pointer_Kind, x, y: f64) {
	win.host_pointer(nil, h, window.Pointer{kind = kind, x = x, y = y, click_count = 1})
}

// The reply in the model's vocabulary.
rep_of :: proc(r: ^wc.Reply) -> string {
	if r.fault != .None {
		return "fault" // never expected: reported as a divergence
	}
	switch r.disposition {
	case .Succeeded:
		return "ok"
	case .Failed:
		return "failed"
	case .Rejected:
		if r.reason == .Denied_Read_Only {
			return "denied"
		}
		return "refused"
	}
	return "?"
}

json_text :: proc(a: Action) -> string {
	switch a.op {
	case "jmove":
		return fmt.tprintf(`{{"cmd":"apply_ops","ops":[{{"op":"move_elements","ids":["box"],"dx":%d,"dy":0}}]}}`, a.a)
	case "jempty":
		return `{"cmd":"apply_ops","ops":[]}`
	case "jundo":
		return `{"cmd":"undo"}`
	case "jredo":
		return `{"cmd":"redo"}`
	case "jread":
		return `{"cmd":"get_element","id":"box"}`
	case "jexport":
		return `{"cmd":"export_jsonl"}`
	case "jcam":
		return fmt.tprintf(`{{"cmd":"set_camera","panX":%d,"panY":0,"zoom":1}}`, a.a)
	case "jdup":
		if a.b {
			return `{"cmd":"undo","cmd":"export_jsonl"}`
		}
		return `{"cmd":"export_jsonl","cmd":"undo"}`
	case "jbad":
		return `{"cmd":`
	}
	return ""
}

apply_json :: proc(s: ^State, a: Action) {
	h := s.h
	demand := h.lc.demand
	display := h.display_requests
	rep: wc.Reply
	wc.execute(h, json_text(a), &rep, context.allocator)
	s.rep = rep_of(&rep)
	s.ok = rep.disposition == .Succeeded
	// demand and display advance together exactly when the call changed the window
	dd := int(h.lc.demand - demand)
	dr := h.display_requests - display
	s.dd = dd if dd == dr else -2
	s.payload_ok = payload_matches(a, &rep, h)
	wc.reply_destroy(&rep)
}

// The reply bytes against the host as observed after the call (design.md: status and payload
// are read from real state). Only layout-independent facts are checked.
payload_matches :: proc(a: Action, r: ^wc.Reply, h: ^win.Host) -> bool {
	body := string(r.result.bytes)
	switch r.disposition {
	case .Rejected:
		return len(body) == 0
	case .Failed:
		if a.op == "jbad" {
			return r.reason == .Decode_Error
		}
		return false // no other replayed command may fail
	case .Succeeded:
		if len(body) == 0 || r.fault != .None {
			return false
		}
		switch a.op {
		case "jundo", "jredo":
			changed := strings.contains(body, `"changed":true`)
			unchanged := strings.contains(body, `"changed":false`)
			return changed != unchanged && changed == r.published
		case "jread", "jexport":
			return strings.contains(body, BOX) && !r.published
		case "jmove":
			return r.published
		case "jdup":
			if a.b {
				return !r.published // the last duplicate is the export
			}
			// the last duplicate is the undo
			return strings.contains(body, `"changed":true`) == r.published
		case "jempty", "jcam":
			return !r.published
		}
	}
	return false
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	if !valid_inputs(a) {
		return false
	}
	if a.op == "init" {
		if s.h != nil && s.h.lc.phase == .Live {
			return false // reopening is only legal after a close
		}
		return apply_init(s, a)
	}
	if !s.ready || s.h == nil {
		return false
	}
	h := s.h
	snap_destroy(&s.pre)
	s.pre = snapshot(h)
	s.dd = -1
	s.rep = "-"
	s.ok = true
	s.payload_ok = true
	switch a.op {
	case "down":
		x, y := box_point(h)
		s.down_x = x
		s.down_y = y
		s.off = 0
		ptr(h, .Down, x, y)
	case "drag":
		s.off = a.a
		ptr(h, .Drag, s.down_x + f64(s.off), s.down_y)
	case "up":
		ptr(h, .Up, s.down_x + f64(s.off), s.down_y)
	case "key_undo":
		_ = win.dispatch(h, input.Key_Event{cmd = .Undo})
	case "key_redo":
		_ = win.dispatch(h, input.Key_Event{cmd = .Redo})
	case "close":
		win.lc_close(&h.lc)
	case "detach":
		input.controller_detach(&h.ctrl)
	case "jmove", "jempty", "jundo", "jredo", "jread", "jexport", "jcam", "jdup", "jbad":
		apply_json(s, a)
	case:
		return false
	}
	s.op = a.op
	return true
}

// ---------------------------------------------------------------------------
// Comparison

compare_snap :: proc(diffs: ^[dynamic]q.Field_Diff, e: Exp_S, a: Snap, pre: Snap) -> bool {
	ok := true
	f :: proc(diffs: ^[dynamic]q.Field_Diff, name: string, e, a: $T) -> bool {
		return q.check_field(diffs, fmt.tprintf("st.%s", name), e, a)
	}
	l :: proc(diffs: ^[dynamic]q.Field_Diff, name: string, e, a: []int) -> bool {
		return q.check_list(diffs, fmt.tprintf("st.%s", name), e, a)
	}
	ok = f(diffs, "live", e.live, a.live) && ok
	ok = f(diffs, "bound", e.bound, a.bound) && ok
	ok = f(diffs, "editable", e.editable, a.editable) && ok
	ok = f(diffs, "x", e.x, a.x) && ok
	ok = l(diffs, "undo", e.undo, a.undo) && ok
	ok = l(diffs, "redo", e.redo, a.redo) && ok
	ok = f(diffs, "gen", e.gen, a.gen) && ok
	ok = f(diffs, "cam", e.cam, a.cam) && ok
	ok = f(diffs, "cap", e.cap, a.cap) && ok
	ok = f(diffs, "sel", e.sel, a.sel) && ok
	ok = f(diffs, "clean", e.clean, a.clean) && ok
	ok = f(diffs, "bx", e.bx, a.bx) && ok
	// ghosts: the actual pre-state of the step
	ok = f(diffs, "pl", e.pl, pre.live) && ok
	ok = f(diffs, "pb", e.pb, pre.bound) && ok
	ok = f(diffs, "px", e.px, pre.x) && ok
	ok = l(diffs, "pundo", e.pundo, pre.undo) && ok
	ok = l(diffs, "predo", e.predo, pre.redo) && ok
	ok = f(diffs, "pgen", e.pgen, pre.gen) && ok
	ok = f(diffs, "pcam", e.pcam, pre.cam) && ok
	ok = f(diffs, "pcap", e.pcap, pre.cap) && ok
	ok = f(diffs, "psel", e.psel, pre.sel) && ok
	return ok
}

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	ok = q.check_field(diffs, "op", e.action.op, s.op) && ok
	ok = q.check_field(diffs, "ok", e.ok, s.ok) && ok
	ok = q.check_field(diffs, "rep", e.rep, s.rep) && ok
	ok = q.check_field(diffs, "dd", e.dd, s.dd) && ok
	if s.h == nil {
		return false
	}
	actual := snapshot(s.h)
	defer snap_destroy(&actual)
	ok = compare_snap(diffs, e.st, actual, s.pre) && ok
	ok = q.check_field(diffs, "payload", true, s.payload_ok) && ok
	if actual.live && actual.bound {
		// The host's capture flag and the controller's gesture never disagree on a bound host,
		// and the window stays the single owner of its session, source and controller.
		ok = q.check_field(diffs, "capture_sync", s.h.capture, s.h.ctrl.drag.kind != .None) && ok
		ok = q.check_field(diffs, "single_authority", true, win.host_single_authority(s.h)) && ok
	}
	inv, why := win.lc_invariants(&s.h.lc)
	ok = q.check_field(diffs, fmt.tprintf("lc_invariants(%s)", why), true, inv) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(s: ^State) {
	drop_host(s)
	s^ = {}
}

main :: proc() {
	driver := q.Driver(State, Expected, Action) {
		name            = "window_commands",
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
