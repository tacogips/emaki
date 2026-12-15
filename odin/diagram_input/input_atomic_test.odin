#+build darwin
#+test
package emaki_diagram_input

// Round 2 tests: failure atomicity (allocation sweeps over every event kind, controller and
// result allocator separately), stale-continuation tokens, allocator guards, derived geometry,
// checked capacities, ownership of borrowed event strings and the acceptance-matrix gaps.

import "base:runtime"
import dg "../diagram"
import edit "../diagram_edit"
import "core:fmt"
import "core:mem"
import "core:testing"

// ---------------------------------------------------------------------------------------
// Input-state snapshots
// ---------------------------------------------------------------------------------------

Snap :: struct {
	sel:         [dynamic]string,
	drag_kind:   Drag_Kind,
	drag_start:  [2]f64,
	drag_cur:    [2]f64,
	drag_rect:   [4]f64,
	drag_rot:    f64,
	drag_serial: u64,
	drag_target: string,
	drag_adj:    [dynamic]i64,
	draft_on:    bool,
	draft_text:  string,
	serial:      u64,
	camera:      dg.Diagram_Camera,
	rev:         u64,
	has_sample:  bool,
	last_sample: [2]f64,
	tool:        Tool_Kind,
	space:       bool,
	gen:         u64,
	undo_len:    int,
	redo_len:    int,
	doc:         [dynamic]f64, // element geometry and counts
	// Structural dump of every element, connector, scene and label (field by field through %v)
	// and of the full ordered undo and redo stacks (each revision's address and contents).
	doc_text:    string,
	undo_text:   string,
	redo_text:   string,
	// Borrowed snapshot and stack identities: a rejected event must not republish anything.
	ptrs:        [8]rawptr,
}

stack_dump :: proc(top: ^edit.Revision) -> string {
	b: [dynamic]u8
	defer delete(b)
	for rev := top; rev != nil; rev = rev.link {
		line := fmt.aprintf("%p|%v|%v|%v\n", rev, rev.doc.elements, rev.doc.connectors, rev.doc.scenes)
		append(&b, ..transmute([]u8)line)
		delete(line)
	}
	return clone_str(string(b[:]))
}

snap_take :: proc(r: ^Rig) -> (s: Snap) {
	c := &r.ctl
	for id in c.selected {
		append(&s.sel, clone_str(id))
	}
	s.drag_kind = c.drag.kind
	s.drag_start = c.drag.start
	s.drag_cur = c.drag.cur
	s.drag_rect = c.drag.rect
	s.drag_rot = c.drag.rot
	s.drag_serial = c.drag.serial
	s.drag_target = clone_str(c.drag.target.port)
	for a in c.drag.adj {
		append(&s.drag_adj, a.value)
	}
	s.draft_on = c.draft.active
	s.draft_text = clone_str(string(c.draft.text[:]))
	s.serial = c.serial
	s.camera = c.camera
	s.rev = c.overlay_rev
	s.has_sample = c.has_sample
	s.last_sample = c.last_sample
	s.tool = c.tool
	s.space = c.space_held
	s.gen = edit.generation(&r.sess)
	s.undo_len = r.sess.undo_len
	s.redo_len = r.sess.redo_len
	d := doc_of(r)
	append(&s.doc, f64(len(d.elements)), f64(len(d.connectors)))
	for e in d.elements {
		append(&s.doc, e.x, e.y, e.w, e.h, e.rot, f64(len(e.labels)), 1.0 if e.flip_x else 0.0, 1.0 if e.flip_y else 0.0)
	}
	txt := fmt.aprintf("%v|%v|%v", d.elements, d.connectors, d.scenes)
	s.doc_text = clone_str(txt)
	delete(txt)
	s.undo_text = stack_dump(r.sess.undo_top)
	s.redo_text = stack_dump(r.sess.redo_top)
	sn := edit.snapshot(&r.sess)
	s.ptrs = {
		rawptr(sn.doc),
		rawptr(sn.geo),
		rawptr(sn.catalog),
		rawptr(raw_data(d.elements)),
		rawptr(raw_data(d.connectors)),
		rawptr(r.sess.current),
		rawptr(r.sess.undo_top),
		rawptr(r.sess.redo_top),
	}
	return
}

clone_str :: proc(s: string) -> string {
	b := make([]u8, len(s))
	copy(b, s)
	return string(b)
}

snap_free :: proc(s: ^Snap) {
	for id in s.sel {
		delete(id)
	}
	delete(s.sel)
	delete(s.drag_target)
	delete(s.drag_adj)
	delete(s.draft_text)
	delete(s.doc)
	delete(s.doc_text)
	delete(s.undo_text)
	delete(s.redo_text)
	s^ = Snap{}
}

snap_equal :: proc(a, b: ^Snap) -> bool {
	if len(a.sel) != len(b.sel) || len(a.doc) != len(b.doc) || len(a.drag_adj) != len(b.drag_adj) {return false}
	for i in 0 ..< len(a.sel) {
		if a.sel[i] != b.sel[i] {return false}
	}
	for i in 0 ..< len(a.doc) {
		if a.doc[i] != b.doc[i] {return false}
	}
	for i in 0 ..< len(a.drag_adj) {
		if a.drag_adj[i] != b.drag_adj[i] {return false}
	}
	same := a.drag_kind == b.drag_kind && a.drag_start == b.drag_start && a.drag_cur == b.drag_cur
	same = same && a.drag_rect == b.drag_rect && a.drag_rot == b.drag_rot && a.drag_serial == b.drag_serial
	same = same && a.drag_target == b.drag_target && a.draft_on == b.draft_on && a.draft_text == b.draft_text
	same = same && a.serial == b.serial && a.camera == b.camera && a.rev == b.rev
	same = same && a.has_sample == b.has_sample && a.last_sample == b.last_sample
	same = same && a.tool == b.tool && a.space == b.space && a.gen == b.gen
	same = same && a.undo_len == b.undo_len && a.redo_len == b.redo_len
	same = same && a.doc_text == b.doc_text && a.undo_text == b.undo_text && a.redo_text == b.redo_text
	same = same && a.ptrs == b.ptrs
	return same
}

// ---------------------------------------------------------------------------------------
// Allocation-failure sweeps: every event kind, controller and result allocator separately
// ---------------------------------------------------------------------------------------

// Prelude per variant: the tool and the events that lead up to the stepped event.
Variant :: enum {
	Select_Edit, // click, move, labels, marquee, fit, delete, undo, redo
	Connect, // connector with attached ends
	Insert, // element insertion
	Resize, // select then resize handle
	Flip_Pan, // flip, wheel, pinch, middle pan
	Rotate, // select then rotation handle (rotate drag, snapped release)
	Adjust, // rounded rectangle: adjustment handle drag (adj_clone in press and publish)
}

// Local fixture of the Adjust variant: a rounded rectangle at (400, 0), 160x100.
adjust_fixture :: proc(r: ^Rig) -> bool {
	res: edit.Batch_Result
	edit.apply_batch(
		&r.sess,
		[]edit.Reducer_Op{edit.Add_Element{id = "rounded", shape = "flowchart/rounded-rect", x = 400, y = 0, w = 160, h = 100}},
		&res,
		context.allocator,
	)
	ok := res.ok
	edit.batch_result_destroy(&res)
	return ok && controller_sync(&r.ctl) == .Ok
}

// World position of the first evaluated adjustment handle of the "rounded" element.
adjust_handle_pos :: proc(r: ^Rig) -> (p: [2]f64, ok: bool) {
	snap := edit.snapshot(&r.sess)
	i := find_geo_element(snap.geo, "rounded")
	if i < 0 {return}
	el := &snap.geo.elements[i]
	def := dg.catalog_get(snap.catalog, el.shape)
	if def == nil {return}
	es: dg.Eval_Scratch
	dg.eval_scratch_init(&es, context.allocator)
	defer dg.eval_scratch_destroy(&es)
	shape: dg.Evaluated_Shape
	if dg.evaluate_shape(def, el, &es, &shape, context.allocator) != .Ok {return}
	defer dg.evaluated_shape_destroy(&shape)
	if len(shape.handles) == 0 {return}
	return {shape.handles[0].world_x, shape.handles[0].world_y}, true
}

// The caller owns the returned list. `r` (optional) supplies the Adjust handle position; the
// sweep only needs the script length when it is nil.
variant_script :: proc(v: Variant, r: ^Rig = nil) -> (script: [dynamic]Event) {
	#partial switch v {
	case .Rotate:
		// Select, press the rotation site (50, -24) at zoom 1, drag, release with a final sample.
		append(&script, down(50, 50), up(50, 50), down(50, -24), move(110, -10), up(130, 20, true), Key_Event{cmd = .Undo})
	case .Adjust:
		h := [2]f64{416, 0}
		if r != nil {
			if p, ok := adjust_handle_pos(r); ok {h = p}
		}
		append(&script, down(480, 50), up(480, 50), down(h.x, h.y), move(h.x + 25, h.y), up(h.x + 25, h.y), Key_Event{cmd = .Undo})
	case:
		script = variant_script_base(v)
	}
	return
}

variant_script_base :: proc(v: Variant) -> (script: [dynamic]Event) {
	switch v {
	case .Rotate, .Adjust:
		// unreachable: handled by variant_script
	case .Select_Edit:
		append(
			&script,
			down(50, 50),
			move(70, 60),
			up(70, 60),
			Double_Click{pos = {70, 60}},
			// 16 bytes exceed the 8 bytes begin_label reserves: draft growth must allocate.
			Text_Input{text = "abcdefghijklmnop"},
			Key_Event{cmd = .Enter},
			Key_Event{cmd = .Select_All},
			down(150, -30),
			move(320, 120),
			up(330, 130),
			Key_Event{cmd = .Fit},
			Key_Event{cmd = .Delete},
			Key_Event{cmd = .Undo},
			Key_Event{cmd = .Redo},
			Key_Event{cmd = .Undo},
		)
	case .Connect:
		append(&script, down(100, 50), move(150, 50), up(200, 50), Key_Event{cmd = .Undo})
	case .Insert:
		// Both explicit geometry and the click-to-use-default-size path, then
		// branch from undo and verify a fresh insert can replace the redo chain.
		append(&script, down(400, 20), move(430, 40), up(450, 70),
		       down(500, 100), up(500, 100), Key_Event{cmd = .Undo},
		       down(600, 100), up(680, 200), Key_Event{cmd = .Undo}, Key_Event{cmd = .Redo})
	case .Resize:
		append(&script, down(50, 50), up(50, 50), down(100, 100), move(140, 130), up(150, 140), Key_Event{cmd = .Undo})
	case .Flip_Pan:
		append(
			&script,
			down(50, 50),
			up(50, 50),
			Key_Event{cmd = .Flip_H},
			Key_Event{cmd = .Flip_V},
			Wheel{pos = {5, 5}, delta = {10, 4}},
			Wheel{pos = {5, 5}, delta = {0, 40}, zoom = true},
			Pinch{pos = {5, 5}, delta = 0.1},
			Pointer_Down{pos = {10, 10}, button = .Middle},
			move(40, 40),
			Pointer_Up{button = .Middle},
			Key_Event{cmd = .Undo},
		)
	}
	return
}

variant_tool :: proc(r: ^Rig, v: Variant) {
	#partial switch v {
	case .Connect:
		controller_set_tool(&r.ctl, .Connect_Straight)
	case .Insert:
		controller_set_tool(&r.ctl, .Insert, "flowchart/rect")
	}
}

// Fails the `which` allocator (0 controller, 1 result) at its k-th allocation during step
// `step` of the variant. Returns whether a failure was injected (false ends the sweep).
atomic_try :: proc(t: ^testing.T, v: Variant, step, which, k: int) -> (injected: bool) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	fc := Fail {
		backing = mem.tracking_allocator(&track),
	}
	fr := Fail {
		backing = context.allocator,
	}
	ca := mem.Allocator {
		procedure = fail_proc,
		data      = &fc,
	}
	ra := mem.Allocator {
		procedure = fail_proc,
		data      = &fr,
	}
	r: Rig
	if !rig_init(t, &r, ca) {return false}
	defer {
		rig_destroy(&r)
		testing.expectf(t, len(track.allocation_map) == 0, "%v step %d which %d k %d: %d leaked blocks", v, step, which, k, len(track.allocation_map))
		testing.expectf(t, len(track.bad_free_array) == 0, "%v step %d which %d k %d: bad frees", v, step, which, k)
	}
	controller_set_viewport(&r.ctl, {800, 600})
	variant_tool(&r, v)
	if v == .Adjust && !testing.expect(t, adjust_fixture(&r), "adjust fixture") {return false}
	script := variant_script(v, &r)
	defer delete(script)
	for i in 0 ..< step {
		out: Outcome
		st := handle_event(&r.ctl, script[i], &out, ra)
		outcome_destroy(&out)
		if !testing.expectf(t, st == .Ok, "%v prelude step %d: %v", v, i, st) {return false}
	}
	before := snap_take(&r)
	defer snap_free(&before)
	fc.n, fr.n = 0, 0
	if which == 0 {fc.fail_at = k} else {fr.fail_at = k}
	out: Outcome
	st := handle_event(&r.ctl, script[step], &out, ra)
	hit := fc.failed || fr.failed
	if !hit {
		outcome_destroy(&out)
		return false
	}
	testing.expectf(t, st != .Ok, "%v step %d which %d k %d: an allocation failure was swallowed", v, step, which, k)
	if st != .Ok {
		after := snap_take(&r)
		defer snap_free(&after)
		testing.expectf(
			t,
			snap_equal(&before, &after),
			"%v step %d which %d k %d (%v): rejected event changed state",
			v,
			step,
			which,
			k,
			st,
		)
	}
	outcome_destroy(&out)
	// The same event succeeds when retried without injection.
	fc.fail_at, fr.fail_at = 0, 0
	out2: Outcome
	st2 := handle_event(&r.ctl, script[step], &out2, ra)
	testing.expectf(t, st2 == .Ok, "%v step %d which %d k %d: retry %v", v, step, which, k, st2)
	outcome_destroy(&out2)
	return true
}

sweep_variant :: proc(t: ^testing.T, v: Variant) -> int {
	total := 0
	script := variant_script(v)
	defer delete(script)
	for step in 0 ..< len(script) {
		for which in 0 ..< 2 {
			for k in 1 ..= 120 {
				if !atomic_try(t, v, step, which, k) {break}
				total += 1
			}
		}
	}
	return total
}

@(test)
diagram_input_atomic_sweep_select_edit :: proc(t: ^testing.T) {
	testing.expect(t, sweep_variant(t, .Select_Edit) > 20, "sweep injected failures")
}

@(test)
diagram_input_atomic_sweep_connect :: proc(t: ^testing.T) {
	testing.expect(t, sweep_variant(t, .Connect) > 5, "sweep injected failures")
}

@(test)
diagram_input_atomic_sweep_insert :: proc(t: ^testing.T) {
	testing.expect(t, sweep_variant(t, .Insert) > 5, "sweep injected failures")
}

@(test)
diagram_input_atomic_sweep_resize :: proc(t: ^testing.T) {
	testing.expect(t, sweep_variant(t, .Resize) > 5, "sweep injected failures")
}

@(test)
diagram_input_atomic_sweep_flip_and_navigation :: proc(t: ^testing.T) {
	testing.expect(t, sweep_variant(t, .Flip_Pan) > 5, "sweep injected failures")
}

@(test)
diagram_input_atomic_sweep_rotate :: proc(t: ^testing.T) {
	testing.expect(t, sweep_variant(t, .Rotate) > 5, "sweep injected failures")
}

// Press clones the original adjustments (adj_clone), every sample re-clones them
// (publish_staged) and the sample itself runs dg.drag_adjust_handle in the scope allocator.
@(test)
diagram_input_atomic_sweep_adjust :: proc(t: ^testing.T) {
	testing.expect(t, sweep_variant(t, .Adjust) > 8, "sweep injected failures")
}

// Allocation failure while assembling the overlay leaves the input untouched and the frame zero.
@(test)
diagram_input_frame_build_failure_sweep :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	testing.expect_value(t, send(&r, down(50, 50)), Status.Ok)
	testing.expect_value(t, send(&r, move(80, 70)), Status.Ok)
	before := snap_take(&r)
	defer snap_free(&before)
	failures := 0
	for k in 1 ..= 40 {
		f := Fail {
			backing = context.allocator,
			fail_at = k,
		}
		a := mem.Allocator {
			procedure = fail_proc,
			data      = &f,
		}
		fr: Frame
		st := frame_build(&r.ctl, &fr, a)
		if !f.failed {
			testing.expect_value(t, st, Status.Ok)
			frame_destroy(&fr)
			break
		}
		failures += 1
		testing.expect_value(t, st, Status.Allocation)
		testing.expect_value(t, fr.revision, u64(0))
		testing.expect(t, len(fr.overlay.preview_elements) == 0 && fr.overlay.selected_ids == nil)
		after := snap_take(&r)
		testing.expect(t, snap_equal(&before, &after), "frame_build failure changed input")
		snap_free(&after)
	}
	testing.expect(t, failures > 0, "frame_build allocation sites exercised")
}

// ---------------------------------------------------------------------------------------
// Rejected release with a final sample keeps the drag exactly
// ---------------------------------------------------------------------------------------

@(test)
diagram_input_failing_release_preserves_drag_and_revision :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	testing.expect_value(t, controller_set_tool(&r.ctl, .Connect_Straight), Status.Ok)
	testing.expect_value(t, send(&r, down(100, 50)), Status.Ok)
	testing.expect_value(t, send(&r, move(150, 50)), Status.Ok)
	port_free(r.ctl.allocator, &r.ctl.drag.source)
	bad, pst := port_own(r.ctl.allocator, "element-one", "no-such-port")
	if !testing.expect_value(t, pst, Status.Ok) {return}
	r.ctl.drag.source = bad
	before := snap_take(&r)
	defer snap_free(&before)
	out: Outcome
	defer outcome_destroy(&out)
	// The release carries a new final sample (snapping to element-two) and is rejected.
	st := handle_event(&r.ctl, up(200, 50), &out, context.allocator)
	testing.expect_value(t, st, Status.Reducer)
	after := snap_take(&r)
	defer snap_free(&after)
	testing.expect(t, snap_equal(&before, &after), "the failed release moved the drag, sample or revision")
	testing.expect(t, !r.ctl.drag.target.has, "the rejected sample was not published")
	// Retrying after a repair succeeds.
	port_free(r.ctl.allocator, &r.ctl.drag.source)
	outcome_destroy(&out)
	testing.expect_value(t, handle_event(&r.ctl, up(200, 50), &out, context.allocator), Status.Ok)
	testing.expect_value(t, len(doc_of(&r).connectors), 1)
}

// A multi-op batch that fails on its second operation reports that index and changes nothing.
@(test)
diagram_input_second_op_failure_preserves_session :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	testing.expect_value(t, send(&r, down(50, 50)), Status.Ok)
	before := snap_take(&r)
	defer snap_free(&before)
	g := edit.generation(&r.sess)
	ops := [2]edit.Reducer_Op{edit.Move_Elements{ids = []string{"element-one"}, dx = 10}, edit.Update_Element{id = "no-such-element", x = 1}}
	out: Outcome
	defer outcome_destroy(&out)
	live, lst := check_binding(r.ctl.binding)
	testing.expect_value(t, lst, Status.Ok)
	st := commit_edit(&r.ctl, live, ops[:], g, &out, context.allocator)
	testing.expect_value(t, st, Status.Reducer)
	idx, has := out.batch.error.op_index.?
	testing.expect(t, has && idx == 1)
	after := snap_take(&r)
	defer snap_free(&after)
	testing.expect(t, snap_equal(&before, &after))
	testing.expect_value(t, elem(&r, "element-one").x, f64(0))
}

// ---------------------------------------------------------------------------------------
// Stale-continuation tokens
// ---------------------------------------------------------------------------------------

@(test)
diagram_input_obsolete_tokens_do_not_touch_newer_work :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	testing.expect_value(t, send(&r, down(50, 50)), Status.Ok)
	old := controller_token(&r.ctl)
	testing.expect_value(t, send(&r, down(250, 50)), Status.Ok) // supersedes the first press
	cur := controller_token(&r.ctl)
	testing.expect(t, cur != old)
	before := snap_take(&r)
	defer snap_free(&before)
	// Every obsolete continuation is Stale and changes nothing.
	testing.expect_value(t, send(&r, Pointer_Exit{button = .Left, token = old}), Status.Stale)
	testing.expect_value(t, send(&r, Key_Event{cmd = .Escape, token = old}), Status.Stale)
	testing.expect_value(t, send(&r, Key_Event{cmd = .Focus_Lost, token = old}), Status.Stale)
	testing.expect_value(t, send(&r, Key_Event{cmd = .Backspace, token = old}), Status.Stale)
	testing.expect_value(t, send(&r, Key_Event{cmd = .Enter, token = old}), Status.Stale)
	testing.expect_value(t, send(&r, Pointer_Move{pos = {260, 60}, token = old}), Status.Stale)
	testing.expect_value(t, send(&r, Pointer_Up{button = .Left, token = old}), Status.Stale)
	testing.expect_value(t, send(&r, Text_Input{text = "x", token = old}), Status.Stale)
	after := snap_take(&r)
	defer snap_free(&after)
	testing.expect(t, snap_equal(&before, &after), "obsolete tokens changed the newer gesture")
	// The current token works, then a draft supersedes the gesture.
	testing.expect_value(t, send(&r, Pointer_Move{pos = {260, 60}, token = cur}), Status.Ok)
	testing.expect_value(t, send(&r, Double_Click{pos = {50, 50}}), Status.Ok)
	dtok := controller_token(&r.ctl)
	testing.expect_value(t, send(&r, Text_Input{text = "q", token = cur}), Status.Stale)
	testing.expect_value(t, send(&r, Key_Event{cmd = .Backspace, token = cur}), Status.Stale)
	testing.expect_value(t, send(&r, Key_Event{cmd = .Escape, token = cur}), Status.Stale)
	testing.expect_value(t, string(r.ctl.draft.text[:]), "")
	testing.expect_value(t, send(&r, Text_Input{text = "q", token = dtok}), Status.Ok)
	testing.expect_value(t, string(r.ctl.draft.text[:]), "q")
	testing.expect_value(t, send(&r, Key_Event{cmd = .Escape, token = dtok}), Status.Ok)
	testing.expect(t, !r.ctl.draft.active)
}

// A drag invalidated by an external edit must not make a later Enter Stale, and a draft
// invalidated by an external edit must not make a later release Stale.
@(test)
diagram_input_stale_flags_are_separate :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	res: edit.Batch_Result
	// Draft invalidated, then a release with no drag: Ok.
	testing.expect_value(t, send(&r, Double_Click{pos = {50, 50}}), Status.Ok)
	edit.apply_batch(&r.sess, []edit.Reducer_Op{edit.Move_Elements{ids = []string{"element-two"}, dx = 1}}, &res, context.allocator)
	edit.batch_result_destroy(&res)
	testing.expect_value(t, send(&r, Pointer_Up{button = .Left}), Status.Ok)
	testing.expect(t, !r.ctl.draft.active)
	// Drag invalidated, then Enter with no draft: Ok.
	testing.expect_value(t, send(&r, down(50, 50)), Status.Ok)
	edit.apply_batch(&r.sess, []edit.Reducer_Op{edit.Move_Elements{ids = []string{"element-two"}, dx = 1}}, &res, context.allocator)
	edit.batch_result_destroy(&res)
	testing.expect_value(t, send(&r, key(.Enter)), Status.Ok)
	// Both kinds still report their own staleness.
	testing.expect_value(t, send(&r, down(50, 50)), Status.Ok)
	edit.apply_batch(&r.sess, []edit.Reducer_Op{edit.Move_Elements{ids = []string{"element-two"}, dx = 1}}, &res, context.allocator)
	edit.batch_result_destroy(&res)
	testing.expect_value(t, send(&r, Pointer_Up{button = .Left}), Status.Stale)
}

// ---------------------------------------------------------------------------------------
// Allocator guards
// ---------------------------------------------------------------------------------------

@(test)
diagram_input_nil_allocator_guards :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	testing.expect_value(t, send(&r, down(50, 50)), Status.Ok)
	before := snap_take(&r)
	defer snap_free(&before)
	out: Outcome
	testing.expect_value(t, handle_event(&r.ctl, up(60, 50), &out, mem.Allocator{}), Status.Invalid_Argument)
	fr: Frame
	testing.expect_value(t, frame_build(&r.ctl, &fr, mem.Allocator{}), Status.Invalid_Argument)
	testing.expect_value(t, fr.revision, u64(0))
	testing.expect_value(t, controller_init(&Controller{}, mem.Allocator{}), Status.Invalid_Argument)
	after := snap_take(&r)
	defer snap_free(&after)
	testing.expect(t, snap_equal(&before, &after), "a nil allocator changed the controller")
}

// ---------------------------------------------------------------------------------------
// Derived geometry
// ---------------------------------------------------------------------------------------

@(test)
diagram_input_rejects_infinite_derived_extents :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	big := 1.0e308
	// Marquee: finite endpoints with an infinite extent.
	// The setup is asserted: a failing press must fail the test, never skip the checks.
	testing.expect_value(t, send(&r, down(-big, 900)), Status.Ok)
	testing.expect_value(t, r.ctl.drag.kind, Drag_Kind.Marquee)
	if r.ctl.drag.kind == .Marquee {
		before := snap_take(&r)
		defer snap_free(&before)
		testing.expect_value(t, send(&r, move(big, 900)), Status.Invalid_Input)
		out: Outcome
		testing.expect_value(t, handle_event(&r.ctl, up(big, 900), &out, context.allocator), Status.Invalid_Input)
		outcome_destroy(&out)
		after := snap_take(&r)
		defer snap_free(&after)
		testing.expect(t, snap_equal(&before, &after), "an infinite extent changed the marquee")
		testing.expect_value(t, r.ctl.drag.kind, Drag_Kind.Marquee)
	}
	send(&r, key(.Escape))
	// Insert: the same for the preview and the commit.
	testing.expect_value(t, controller_set_tool(&r.ctl, .Insert, "flowchart/rect"), Status.Ok)
	testing.expect_value(t, send(&r, down(-big, 0)), Status.Ok)
	testing.expect_value(t, send(&r, move(big, 0)), Status.Invalid_Input)
	g := edit.generation(&r.sess)
	testing.expect_value(t, send(&r, up(big, 0)), Status.Invalid_Input)
	testing.expect_value(t, edit.generation(&r.sess), g)
	testing.expect_value(t, r.ctl.drag.kind, Drag_Kind.Insert)
	fr: Frame
	testing.expect_value(t, frame_build(&r.ctl, &fr, context.allocator), Status.Ok)
	frame_destroy(&fr)
}

@(test)
diagram_input_zoom_out_underflow_clamps :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	testing.expect_value(t, send(&r, Pinch{pos = {1, 1}, delta = -1000}), Status.Ok)
	testing.expect_value(t, r.ctl.camera.zoom, u32(dg.MIN_ZOOM))
	controller_set_camera(&r.ctl, dg.camera_default())
	testing.expect_value(t, send(&r, Wheel{pos = {1, 1}, delta = {0, 1e5}, zoom = true}), Status.Ok)
	testing.expect_value(t, r.ctl.camera.zoom, u32(dg.MIN_ZOOM))
	// Zooming in beyond the maximum clamps; overflow is still rejected.
	controller_set_camera(&r.ctl, dg.camera_default())
	testing.expect_value(t, send(&r, Pinch{pos = {1, 1}, delta = 50}), Status.Ok)
	testing.expect_value(t, r.ctl.camera.zoom, u32(dg.MAX_ZOOM))
	testing.expect_value(t, send(&r, Pinch{pos = {1, 1}, delta = 1e6}), Status.Invalid_Input)
}

// ---------------------------------------------------------------------------------------
// Checked counts
// ---------------------------------------------------------------------------------------

@(test)
diagram_input_checked_counts :: proc(t: ^testing.T) {
	testing.expect(t, count_fits(0, 8))
	testing.expect(t, count_fits(MAX_ALLOC_BYTES / 8, 8))
	testing.expect(t, !count_fits(MAX_ALLOC_BYTES / 8 + 1, 8))
	testing.expect(t, !count_fits(-1, 8))
	testing.expect(t, !count_fits(1, 0))
	n, ok := add_count(max(int) - 1, 1)
	testing.expect(t, ok && n == max(int))
	_, ok = add_count(max(int), 1)
	testing.expect(t, !ok)
	_, ok = add_count(-1, 1)
	testing.expect(t, !ok)
	s, st := make_slice(string, MAX_ALLOC_BYTES, context.allocator)
	testing.expect_value(t, st, Status.Capacity)
	testing.expect(t, s == nil)
	_, lst := make_list(u8, MAX_ALLOC_BYTES + 1, context.allocator)
	testing.expect_value(t, lst, Status.Capacity)
	cl, cst := sel_clone(context.allocator, nil)
	testing.expect_value(t, cst, Status.Ok)
	list_free(context.allocator, &cl)
}

// Oversized draft text is Capacity before any byte is read, and the draft is unchanged.
@(test)
diagram_input_oversized_text_is_capacity :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	testing.expect_value(t, send(&r, Double_Click{pos = {50, 50}}), Status.Ok)
	testing.expect_value(t, send(&r, Text_Input{text = "ab"}), Status.Ok)
	before := snap_take(&r)
	defer snap_free(&before)
	zb: u8 = 'z'
	huge: string
	raw := (^runtime.Raw_String)(&huge)
	raw.data = &zb
	raw.len = max(int) // the sum overflows
	testing.expect_value(t, send(&r, Text_Input{text = huge}), Status.Capacity)
	raw.len = max(int) / 2 // does not overflow but exceeds the allocation bound
	testing.expect_value(t, send(&r, Text_Input{text = huge}), Status.Capacity)
	after := snap_take(&r)
	defer snap_free(&after)
	testing.expect(t, snap_equal(&before, &after))
	// Invalid UTF-8 is rejected without changing the draft.
	bad := [?]u8{0xff, 0xfe}
	testing.expect_value(t, send(&r, Text_Input{text = string(bad[:])}), Status.Invalid_Input)
	testing.expect_value(t, string(r.ctl.draft.text[:]), "ab")
}

// ---------------------------------------------------------------------------------------
// Ownership of borrowed event data
// ---------------------------------------------------------------------------------------

@(test)
diagram_input_deep_copies_borrowed_strings :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	shape := make([]u8, len("flowchart/rect"))
	defer delete(shape)
	copy(shape, "flowchart/rect")
	testing.expect_value(t, controller_set_tool(&r.ctl, .Insert, string(shape)), Status.Ok)
	for i in 0 ..< len(shape) {
		shape[i] = 'X'
	}
	testing.expect_value(t, r.ctl.tool_shape, "flowchart/rect")
	testing.expect_value(t, send(&r, down(400, 20)), Status.Ok)
	testing.expect_value(t, r.ctl.drag.shape, "flowchart/rect")
	testing.expect_value(t, send(&r, up(450, 70)), Status.Ok)
	testing.expect_value(t, len(doc_of(&r).elements), 3)
	testing.expect_value(t, doc_of(&r).elements[2].shape, "flowchart/rect")

	testing.expect_value(t, controller_set_tool(&r.ctl, .Select), Status.Ok)
	testing.expect_value(t, send(&r, Double_Click{pos = {50, 50}}), Status.Ok)
	text := make([]u8, 2)
	defer delete(text)
	copy(text, "ab")
	testing.expect_value(t, send(&r, Text_Input{text = string(text)}), Status.Ok)
	text[0], text[1] = 'Z', 'Z'
	testing.expect_value(t, string(r.ctl.draft.text[:]), "ab")
	testing.expect_value(t, send(&r, key(.Enter)), Status.Ok)
	labels := elem(&r, "element-one").labels
	if testing.expect(t, len(labels) == 1) {testing.expect_value(t, labels[0].value, "ab")}
}

// ---------------------------------------------------------------------------------------
// Revision continuation, status mapping and tool switching at exhaustion
// ---------------------------------------------------------------------------------------

@(test)
diagram_input_revision_floor_continues_across_controllers :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	send(&r, down(50, 50))
	floor := controller_revision(&r.ctl)
	testing.expect(t, floor > 0)
	controller_detach(&r.ctl)
	controller_destroy(&r.ctl)
	testing.expect_value(t, controller_init(&r.ctl, context.allocator, floor), Status.Ok)
	r.ctl.editable = true
	testing.expect_value(t, controller_bind(&r.ctl, rig_binding(&r)), Status.Ok)
	testing.expect(t, controller_revision(&r.ctl) >= floor)
	rev := controller_revision(&r.ctl)
	send(&r, down(50, 50))
	testing.expect(t, controller_revision(&r.ctl) > rev)
	rig_destroy(&r)
}

@(test)
diagram_input_tool_switch_refused_at_revision_exhaustion :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	r.ctl.overlay_rev = max(u64)
	testing.expect_value(t, controller_set_tool(&r.ctl, .Insert, "flowchart/rect"), Status.Revision_Exhausted)
	testing.expect_value(t, r.ctl.tool, Tool_Kind.Select)
	testing.expect(t, !r.ctl.exhausted)
	// Space does not change the overlay and stays available.
	testing.expect_value(t, send(&r, key(.Space_Down)), Status.Ok)
	testing.expect(t, r.ctl.space_held)
	testing.expect_value(t, send(&r, key(.Space_Up)), Status.Ok)
}

// ---------------------------------------------------------------------------------------
// Acceptance-matrix gaps: camera
// ---------------------------------------------------------------------------------------

@(test)
diagram_input_camera_matrix :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	// Pan at zoom 2: the displacement divides by the zoom.
	controller_set_camera(&r.ctl, dg.camera_make(0, 0, 20000))
	testing.expect_value(t, send(&r, Wheel{pos = {1, 1}, delta = {10, 20}}), Status.Ok)
	testing.expect_value(t, r.ctl.camera.pan_x, i64(500))
	testing.expect_value(t, r.ctl.camera.pan_y, i64(1000))
	// Anchors round to hundredths, ties away from zero: 0.005 -> 0.01.
	controller_set_camera(&r.ctl, dg.camera_default())
	testing.expect_value(t, send(&r, Pinch{pos = {0.005, 0.005}, delta = 0.2}), Status.Ok)
	want := dg.camera_zoom_at(dg.camera_default(), dg.Fp_Pt{1, 1}, dg.sat_u32(dg.round_half_away(dg.camera_zoom_f64(dg.camera_default()) * f64(dg.ZOOM_SCALE) * 1.2214027581601699)))
	testing.expect_value(t, r.ctl.camera, want)
	// MAX_ZOOM clamps toolbar zoom.
	controller_set_camera(&r.ctl, dg.camera_make(0, 0, u32(dg.MAX_ZOOM)))
	testing.expect_value(t, send(&r, key(.Zoom_In)), Status.Ok)
	testing.expect_value(t, r.ctl.camera.zoom, u32(dg.MAX_ZOOM))
	// Fit on a zero-size viewport is rejected and leaves the camera.
	cam := r.ctl.camera
	testing.expect_value(t, send(&r, key(.Fit)), Status.Invalid_Input)
	testing.expect_value(t, r.ctl.camera, cam)
}

@(test)
diagram_input_fit_empty_document_and_redo_preservation :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	controller_set_viewport(&r.ctl, {800, 600})
	// Create redo history, then navigate: redo stays available and unchanged.
	testing.expect_value(t, send(&r, down(50, 50)), Status.Ok)
	testing.expect_value(t, send(&r, up(60, 50)), Status.Ok)
	testing.expect_value(t, send(&r, key(.Undo)), Status.Ok)
	redo := r.sess.redo_len
	g := edit.generation(&r.sess)
	testing.expect_value(t, redo, 1)
	testing.expect_value(t, send(&r, Wheel{pos = {1, 1}, delta = {3, 3}}), Status.Ok)
	testing.expect_value(t, send(&r, Pinch{pos = {1, 1}, delta = 0.1}), Status.Ok)
	testing.expect_value(t, send(&r, key(.Fit)), Status.Ok)
	testing.expect_value(t, r.sess.redo_len, redo)
	testing.expect_value(t, edit.generation(&r.sess), g)
	// Delete everything: Fit on an empty document resets the camera.
	testing.expect_value(t, send(&r, key(.Select_All)), Status.Ok)
	testing.expect_value(t, send(&r, key(.Delete)), Status.Ok)
	testing.expect_value(t, len(doc_of(&r).elements), 0)
	testing.expect_value(t, send(&r, key(.Fit)), Status.Ok)
	testing.expect_value(t, r.ctl.camera, dg.camera_default())
}

// ---------------------------------------------------------------------------------------
// Acceptance-matrix gaps: selection, move, delete, history
// ---------------------------------------------------------------------------------------

@(test)
diagram_input_select_all_hidden_and_locked :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	res: edit.Batch_Result
	edit.apply_batch(
		&r.sess,
		[]edit.Reducer_Op{edit.Update_Element{id = "element-one", locked = true}, edit.Update_Element{id = "element-two", hidden = true}},
		&res,
		context.allocator,
	)
	edit.batch_result_destroy(&res)
	controller_sync(&r.ctl)
	testing.expect_value(t, send(&r, key(.Select_All)), Status.Ok)
	testing.expect(t, sel_is(&r, "element-one")) // locked included, hidden excluded
	g := edit.generation(&r.sess)
	// Delete and flip skip locked elements; nothing to do is Ok without an edit.
	testing.expect_value(t, send(&r, key(.Flip_H)), Status.Ok)
	testing.expect_value(t, send(&r, key(.Backspace)), Status.Ok)
	testing.expect_value(t, send(&r, key(.Delete)), Status.Ok)
	testing.expect_value(t, edit.generation(&r.sess), g)
	testing.expect_value(t, len(doc_of(&r).elements), 2)
}

@(test)
diagram_input_backspace_deletes_when_not_drafting :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	testing.expect_value(t, send(&r, down(50, 50)), Status.Ok)
	testing.expect_value(t, send(&r, up(50, 50)), Status.Ok)
	testing.expect_value(t, send(&r, key(.Backspace)), Status.Ok)
	testing.expect_value(t, len(doc_of(&r).elements), 1)
	// Both an element and its incident connector selected: connectors are deleted first, once.
	testing.expect_value(t, send(&r, key(.Undo)), Status.Ok)
	if !connect_fixture(t, &r) {return}
	testing.expect_value(t, send(&r, down(150, 50)), Status.Ok) // the connector
	testing.expect_value(t, send(&r, up(150, 50)), Status.Ok)
	testing.expect_value(t, send(&r, down(50, 50, true)), Status.Ok) // plus an element
	testing.expect_value(t, send(&r, up(50, 50)), Status.Ok)
	testing.expect(t, len(controller_selection(&r.ctl)) == 2)
	un := r.sess.undo_len
	testing.expect_value(t, send(&r, key(.Delete)), Status.Ok)
	testing.expect_value(t, len(doc_of(&r).connectors), 0)
	testing.expect_value(t, len(doc_of(&r).elements), 1)
	testing.expect_value(t, r.sess.undo_len, un + 1)
	testing.expect(t, sel_is(&r))
}

@(test)
diagram_input_connector_draft_overlay :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	if !connect_fixture(t, &r) {return}
	testing.expect_value(t, send(&r, Double_Click{pos = {150, 50}}), Status.Ok)
	testing.expect_value(t, send(&r, Text_Input{text = "hi"}), Status.Ok)
	fr: Frame
	if !testing.expect_value(t, frame_build(&r.ctl, &fr, context.allocator), Status.Ok) {return}
	defer frame_destroy(&fr)
	if el, has := fr.overlay.editing_label.?; testing.expect(t, has) {
		testing.expect_value(t, el.text, "hi")
		testing.expect_value(t, el.id, doc_of(&r).connectors[0].id)
	}
}

reset_input :: proc(r: ^Rig) {
	controller_set_tool(&r.ctl, .Select)
	send(r, key(.Escape))
}

// Starts a gesture of the given kind from the shared seed plus the adjust fixture. `handle` is
// the world position of the rounded element's first adjustment handle.
start_drag :: proc(r: ^Rig, kind: Drag_Kind, handle: [2]f64) {
	switch kind {
	case .None:
	case .Pan:
		send(r, Pointer_Down{pos = {10, 10}, button = .Middle})
	case .Marquee:
		send(r, down(150, -30))
	case .Move:
		send(r, down(50, 50))
	case .Resize:
		send(r, down(50, 50))
		send(r, up(50, 50))
		send(r, down(100, 100))
	case .Rotate:
		send(r, down(50, 50))
		send(r, up(50, 50))
		send(r, down(50, -24))
	case .Adjust:
		send(r, down(480, 50))
		send(r, up(480, 50))
		send(r, down(handle.x, handle.y))
	case .Insert:
		controller_set_tool(&r.ctl, .Insert, "flowchart/rect")
		send(r, down(400, 20))
	case .Connect:
		controller_set_tool(&r.ctl, .Connect_Straight)
		send(r, down(100, 50))
	}
}

@(test)
diagram_input_interrupting_every_drag_kind :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	g := edit.generation(&r.sess)
	if !testing.expect(t, adjust_fixture(&r), "adjust fixture") {return}
	g = edit.generation(&r.sess)
	hp, hok := adjust_handle_pos(&r)
	if !testing.expect(t, hok, "adjust handle") {return}
	// Every drag kind: Pan, Marquee, Move, Resize, Rotate, Adjust, Insert and Connect.
	kinds := [?]Drag_Kind{.Pan, .Marquee, .Move, .Resize, .Rotate, .Adjust, .Insert, .Connect}
	for kind in kinds {
		button := Mouse_Button.Middle if kind == .Pan else Mouse_Button.Left
		reset_input(&r)
		start_drag(&r, kind, hp)
		testing.expect_value(t, r.ctl.drag.kind, kind)
		// Pointer_Exit of the gesture's own button.
		testing.expect_value(t, send(&r, Pointer_Exit{button = button}), Status.Ok)
		testing.expect_value(t, r.ctl.drag.kind, Drag_Kind.None)
		// Pointer_Exit of the other button leaves the gesture alone; focus loss ends it.
		reset_input(&r)
		start_drag(&r, kind, hp)
		other := Mouse_Button.Middle if button == .Left else Mouse_Button.Left
		testing.expect_value(t, send(&r, Pointer_Exit{button = other}), Status.Ok)
		testing.expect_value(t, r.ctl.drag.kind, kind)
		testing.expect_value(t, send(&r, key(.Focus_Lost)), Status.Ok)
		testing.expect_value(t, r.ctl.drag.kind, Drag_Kind.None)
		reset_input(&r)
		start_drag(&r, kind, hp)
		testing.expect_value(t, send(&r, Key_Event{cmd = .Escape, token = controller_token(&r.ctl)}), Status.Ok)
		testing.expect_value(t, r.ctl.drag.kind, Drag_Kind.None)
		// A cancelled gesture leaves no preview and no document change, and the stale release
		// that follows is a no-op.
		fr: Frame
		if testing.expect_value(t, frame_build(&r.ctl, &fr, context.allocator), Status.Ok) {
			testing.expect_value(t, len(fr.overlay.preview_elements), 0)
			frame_destroy(&fr)
		}
		testing.expect_value(t, send(&r, Pointer_Up{button = button, pos = [2]f64{300, 300}}), Status.Ok)
		testing.expect_value(t, edit.generation(&r.sess), g)
	}
	// A draft is also cancelled by Pointer_Down and Escape.
	controller_set_tool(&r.ctl, .Select)
	testing.expect_value(t, send(&r, Double_Click{pos = {50, 50}}), Status.Ok)
	testing.expect_value(t, send(&r, down(250, 50)), Status.Ok)
	testing.expect(t, !r.ctl.draft.active)
	testing.expect_value(t, edit.generation(&r.sess), g)
}

// ---------------------------------------------------------------------------------------
// Acceptance-matrix gaps: resize math, rotation, snapping
// ---------------------------------------------------------------------------------------

@(test)
diagram_input_resize_handles_and_aspect :: proc(t: ^testing.T) {
	orig := [5]f64{0, 0, 100, 100, 0}
	rc, ok := resize_rect(orig, .N, {50, 30}, false)
	testing.expect(t, ok)
	testing.expect_value(t, rc, [4]f64{0, 30, 100, 70})
	rc, ok = resize_rect(orig, .S, {50, 140}, false)
	testing.expect_value(t, rc, [4]f64{0, 0, 100, 140})
	rc, ok = resize_rect(orig, .W, {-20, 50}, false)
	testing.expect_value(t, rc, [4]f64{-20, 0, 120, 100})
	rc, ok = resize_rect(orig, .Ne, {130, -10}, false)
	testing.expect_value(t, rc, [4]f64{0, -10, 130, 110})
	rc, ok = resize_rect(orig, .Sw, {-10, 120}, false)
	testing.expect_value(t, rc, [4]f64{-10, 0, 110, 120})
	// Crossing clamps one unit from the opposite edge.
	rc, ok = resize_rect(orig, .N, {50, 500}, false)
	testing.expect_value(t, rc, [4]f64{0, 99, 100, 1})
	// Shift, ratio 2: a wide drag (w/h > ratio) grows the bottom, a tall drag grows the right.
	wide := [5]f64{0, 0, 200, 100, 0}
	rc, ok = resize_rect(wide, .Se, {400, 100}, true)
	testing.expect_value(t, rc, [4]f64{0, 0, 400, 200})
	rc, ok = resize_rect(wide, .Se, {200, 300}, true)
	testing.expect_value(t, rc, [4]f64{0, 0, 600, 300})
	// A rotated element: the full rectangle, about the original center in the rotated frame.
	// 100x50 rotated 90 degrees about (50, 25): local +x is world +y, so dragging E to world
	// (50, 105) is local x = 80. The width becomes 130 and the center moves 15 along local +x.
	rc, ok = resize_rect([5]f64{0, 0, 100, 50, 90}, .E, {50, 105}, false)
	testing.expect(t, ok)
	testing.expect(t, abs(rc[2] - 130) < 1e-9 && abs(rc[3] - 50) < 1e-9, "size")
	testing.expect(t, abs((rc[0] + rc[2] / 2) - 50) < 1e-9, "center x")
	testing.expect(t, abs((rc[1] + rc[3] / 2) - 40) < 1e-9, "center y")
}

@(test)
diagram_input_rotation_snaps_only_with_shift :: proc(t: ^testing.T) {
	el := dg.Element {
		id    = "e",
		shape = "flowchart/rect",
		w     = 100,
		h     = 100,
	}
	start := dg.rotate_start_angle(&el, 50, -12)
	loose := dg.rotate_drag_degrees(&el, start, 70, -10, false)
	snapped := dg.rotate_drag_degrees(&el, start, 70, -10, true)
	testing.expect(t, abs(loose - math_round15(loose)) > 1e-6, "an unsnapped drag keeps its exact angle")
	testing.expect(t, abs(snapped - math_round15(snapped)) < 1e-9, "shift snaps to 15 degrees")
}

math_round15 :: proc(v: f64) -> f64 {
	q := v / 15.0
	r := f64(i64(q + 0.5)) if q >= 0 else f64(i64(q - 0.5))
	return r * 15.0
}

@(test)
diagram_input_snap_ties_scenes_and_locks :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	// Locked elements still snap.
	res: edit.Batch_Result
	edit.apply_batch(&r.sess, []edit.Reducer_Op{edit.Update_Element{id = "element-two", locked = true}}, &res, context.allocator)
	edit.batch_result_destroy(&res)
	controller_sync(&r.ctl)
	testing.expect_value(t, controller_set_tool(&r.ctl, .Connect_Straight), Status.Ok)
	testing.expect_value(t, send(&r, down(100, 50)), Status.Ok)
	testing.expect_value(t, send(&r, move(200, 50)), Status.Ok)
	testing.expect(t, r.ctl.drag.target.has && r.ctl.drag.target.el == "element-two")
	// Flipping mirrors the span ports: element-one's east port moves to the west edge.
	send(&r, key(.Escape))
	controller_set_tool(&r.ctl, .Select)
	send(&r, down(50, 50))
	send(&r, up(50, 50))
	testing.expect_value(t, send(&r, key(.Flip_H)), Status.Ok)
	testing.expect(t, elem(&r, "element-one").flip_x)
	controller_set_tool(&r.ctl, .Connect_Straight)
	testing.expect_value(t, send(&r, down(0, 50)), Status.Ok)
	testing.expect(t, r.ctl.drag.source.has && r.ctl.drag.source.el == "element-one" && r.ctl.drag.source.port == "e")
}

// ---------------------------------------------------------------------------------------
// Catalog reload failure keeps the binding and the gesture
// ---------------------------------------------------------------------------------------

@(test)
diagram_input_failed_bind_keeps_gesture :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(&r)
	testing.expect_value(t, send(&r, down(50, 50)), Status.Ok)
	before := snap_take(&r)
	defer snap_free(&before)
	bad := rig_binding(&r)
	bad.catalog_epoch = 2
	bad.catalog = nil
	testing.expect_value(t, controller_bind(&r.ctl, bad), Status.Invalid_Binding)
	// An older catalog epoch for the same session is also refused.
	older := rig_binding(&r)
	older.catalog_epoch = 0
	testing.expect_value(t, controller_bind(&r.ctl, older), Status.Invalid_Binding)
	after := snap_take(&r)
	defer snap_free(&after)
	testing.expect(t, snap_equal(&before, &after), "a failed bind changed input")
	testing.expect_value(t, send(&r, up(60, 50)), Status.Ok)
	testing.expect_value(t, elem(&r, "element-one").x, f64(10))
}
