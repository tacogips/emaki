#+build darwin
#+test
package emaki_window_commands

// Real-host tests. Every case runs production code on a headless win.Host: the production
// pointer, key and resize hooks, the lifecycle, the controller and the real bridge. The Odin
// test harness may run tests on worker threads; the public execute refuses those (see
// test_off_main_rejected), so cases use run_json, which takes the public path on the process
// main thread and the package seam otherwise. The replay driver and the CLI always run on the
// process main thread and cover the public path.

import "base:intrinsics"
import "core:mem"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"
import "core:thread"
import cmd "../diagram_command"
import dg "../diagram"
import catalog "../diagram_catalog"
import watch "../diagram_watch"
import edit "../diagram_edit"
import input "../diagram_input"
import win "../diagram_window"
import window "../../vendor/gekko/window"

BOX_DOC :: `{"k":"doc","v":1,"id":"d","title":"D","libraries":["flowchart"]}` + "\n" + `{"k":"el","id":"box","shape":"flowchart/rect","x":40,"y":40,"w":100,"h":100,"z":"a"}` + "\n"

TWO_DOC :: `{"k":"doc","v":1,"id":"d","title":"D","libraries":["flowchart"]}` + "\n" + `{"k":"el","id":"box","shape":"flowchart/rect","x":40,"y":40,"w":100,"h":100,"z":"a"}` + "\n" + `{"k":"el","id":"other","shape":"flowchart/rect","x":200,"y":40,"w":100,"h":100,"z":"b"}` + "\n"

MOVE_5 :: `{"cmd":"apply_ops","ops":[{"op":"move_elements","ids":["box"],"dx":5,"dy":0}]}`
UNDO :: `{"cmd":"undo"}`
REDO :: `{"cmd":"redo"}`
EXPORT :: `{"cmd":"export_jsonl"}`

Library_Fixture :: struct {bytes: string, stamp: i64}

library_read :: proc(data: rawptr, path: string, limit: u64, a: mem.Allocator) -> (bytes: []byte, id: watch.Ident, st: watch.Read_Status) {
	f := (^Library_Fixture)(data)
	if path != "lib.jsonl" {return nil, {}, .Missing}
	if u64(len(f.bytes)) > limit {return nil, {}, .Too_Large}
	out, err := make([]byte, len(f.bytes), a)
	if err != nil {return nil, {}, .Allocation}
	copy(out, f.bytes)
	return out, watch.Ident{dev = 1, ino = 1, size = i64(len(f.bytes)), mtime_s = f.stamp}, .Ok
}

library_stat :: proc(data: rawptr, path: string) -> (id: watch.Ident, st: watch.Read_Status) {
	f := (^Library_Fixture)(data)
	if path != "lib.jsonl" {return {}, .Missing}
	return watch.Ident{dev = 1, ino = 1, size = i64(len(f.bytes)), mtime_s = f.stamp}, .Ok
}

@(test)
active_external_catalog_survives_command_and_reload :: proc(t: ^testing.T) {
	asset := catalog.BUILTIN_FLOWCHART_JSONL
	first := strings.index_byte(asset, '\n')
	rest := asset[first + 1:]
	second := strings.index_byte(rest, '\n')
	line, _ := strings.replace(rest[:second + 1], "flowchart/rect", "custom/rect", 1, context.allocator)
	defer delete(line)
	changed, _ := strings.replace(line, `"name":"Rect"`, `"name":"Rect Two"`, 1, context.allocator)
	defer delete(changed)
	testing.expect(t, changed != line)
	f := Library_Fixture{bytes = line, stamp = 1}
	h, h_err := win.host_make(false)
	assert(h_err == nil)
	defer win.host_free(h)
	h.reader = watch.Reader{data = &f, read = library_read, stat = library_stat}
	h.fake_clock = true
	if !testing.expect(t, win.host_open_document(h, BOX_DOC, "test", {"lib.jsonl"})) {return}
	win.host_resize(nil, h, win.HEADLESS_METRICS)
	testing.expect(t, h.active_cat != &h.catalog_res.catalog && win.host_single_authority(h))
	for pass in 0 ..< 2 {
		before := shot_of(h)
		testing.expect(t, expect_ok(t, h, EXPORT))
		testing.expect(t, shot_of(h) == before)
		testing.expect(t, expect_ok(t, h, MOVE_5))
		after := shot_of(h)
		testing.expect_value(t, after.x, before.x + 5)
		testing.expect_value(t, after.gen, before.gen + 1)
		testing.expect(t, win.host_single_authority(h))
		if pass == 0 {
			epoch := h.binding.catalog_epoch
			f.bytes = changed
			f.stamp += 1
			testing.expect_value(t, win.host_reload_libraries(h), win.Reload_Outcome.Committed)
			testing.expect(t, h.binding.catalog_epoch > epoch && win.host_single_authority(h))
		}
	}
	h.ctrl.binding.catalog_epoch += 1
	expect_refused(t, h, EXPORT, .Binding)
	h.ctrl.binding.catalog_epoch -= 1
}

// ---- helpers --------------------------------------------------------------------------

run_json :: proc(h: ^win.Host, text: string, rep: ^Reply) {
	if on_main_thread() {
		execute(h, text, rep, context.allocator)
	} else {
		run_admitted(h, text, rep, context.allocator, context.allocator)
	}
}

expect_ok :: proc(t: ^testing.T, h: ^win.Host, text: string) -> bool {
	rep: Reply
	defer reply_destroy(&rep)
	run_json(h, text, &rep)
	ok := rep.disposition == .Succeeded && rep.fault == .None
	testing.expectf(t, ok, "%s: disposition %v reason %v fault %v", text, rep.disposition, rep.reason, rep.fault)
	return ok
}

expect_refused :: proc(t: ^testing.T, h: ^win.Host, text: string, want: Reason) {
	rep: Reply
	defer reply_destroy(&rep)
	before := shot_of(h)
	run_json(h, text, &rep)
	testing.expectf(t, rep.disposition != .Succeeded, "%s unexpectedly succeeded", text)
	testing.expect_value(t, rep.reason, want)
	testing.expectf(t, shot_of(h) == before, "%s changed the host", text)
}

Shot :: struct {
	gen:     u64,
	x:       f64,
	undo:    int,
	redo:    int,
	cam:     dg.Diagram_Camera,
	rev:     u64,
	demand:  u64,
	dsc:     u64,
	clean:   bool,
	display: int,
	capture: bool,
	token:   u64,
	swallow: bool,
	sel:     int,
	drag:    input.Drag_Kind,
	draft:   bool,
	space:   bool,
	io:      int,
	base:    u64,
	req:     bool,
}

x_of :: proc(h: ^win.Host, id := "box") -> f64 {
	for el in edit.snapshot(&h.sess).doc.elements {
		if el.id == id {return el.x}
	}
	return -1
}

shot_of :: proc(h: ^win.Host) -> Shot {
	info := edit.history_info(&h.sess, false)
	return Shot {
		gen = edit.snapshot(&h.sess).generation,
		x = x_of(h),
		undo = info.undo_depth,
		redo = info.redo_depth,
		cam = input.controller_camera(&h.ctrl),
		rev = input.controller_revision(&h.ctrl),
		demand = h.lc.demand,
		dsc = h.lc.dsc,
		clean = h.lc.clean,
		display = h.display_requests,
		capture = h.capture,
		token = h.token,
		swallow = h.swallow,
		sel = len(h.ctrl.selected),
		drag = h.ctrl.drag.kind,
		draft = h.ctrl.draft.active,
		space = h.ctrl.space_held,
		io = h.io_calls,
		base = h.lc.baseline,
		req = h.lc.req,
	}
}

// Setup refusal control, read by setup_refusal.py: "k,s" makes the k-th open of the process
// refuse from its s-th allocation on (1 is the Host, 2 the catalog of its document).
REFUSE_OPEN :: "WINDOW_COMMANDS_REFUSE_OPEN"

Refusal :: struct {
	backing:   mem.Allocator,
	calls, at: int,
}

// lifetime: a refused open leaves no Host behind, so nothing outlives these.
refusal: Refusal
opens: int

refusal_proc :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	r := (^Refusal)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		r.calls += 1
		if r.calls >= r.at {
			return nil, .Out_Of_Memory
		}
	}
	return r.backing.procedure(r.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

// The caller checks for nil: a setup failure is reported here, once.
open :: proc(t: ^testing.T, source: string, read_only := false) -> ^win.Host {
	allocator := context.allocator
	spec := os.get_env(REFUSE_OPEN, context.temp_allocator)
	if comma := strings.index_byte(spec, ','); comma > 0 {
		k, _ := strconv.parse_int(spec[:comma])
		if intrinsics.atomic_add(&opens, 1) + 1 == k {
			at, _ := strconv.parse_int(spec[comma + 1:])
			refusal = {backing = allocator, at = at}
			allocator = {procedure = refusal_proc, data = &refusal}
		}
	}
	context.allocator = allocator
	h, ok := win.host_make_open(source, read_only)
	testing.expect(t, ok, "open")
	return h
}

ptr :: proc(h: ^win.Host, kind: window.Pointer_Kind, x, y: f64, mods: window.Modifiers = {}) {
	win.host_pointer(nil, h, window.Pointer{kind = kind, x = x, y = y, click_count = 1, modifiers = mods})
}

native :: proc(h: ^win.Host, c: input.Command) {
	_ = win.dispatch(h, input.Key_Event{cmd = c})
}

lc_ok :: proc(t: ^testing.T, h: ^win.Host, what: string) {
	ok, why := win.lc_invariants(&h.lc)
	testing.expectf(t, ok, "%s: %s", what, why)
}

// ---- classification and policy --------------------------------------------------------

@(test)
test_kind_classes_and_authority :: proc(t: ^testing.T) {
	for k in Kind {
		c := class_of(k)
		switch k {
		case .None:
			testing.expect_value(t, c, Class.Deny)
			testing.expect(t, !authorized(k, true))
			testing.expect(t, !authorized(k, false))
		case .List_Shapes, .Scene_Outline, .Get_Element, .Export_Svg, .Export_Jsonl, .Set_Camera, .Zoom_At, .Fit_To_Content:
			testing.expect(t, c != .Deny && c != .Write)
			testing.expect(t, authorized(k, true))
			testing.expect(t, authorized(k, false))
		case .Apply_Ops, .Undo, .Redo:
			testing.expect_value(t, c, Class.Write)
			testing.expect(t, authorized(k, true))
			testing.expect(t, !authorized(k, false))
		}
	}
}

@(test)
test_kind_of_decoded_variants :: proc(t: ^testing.T) {
	testing.expect_value(t, kind_of(nil), Kind.None)
	testing.expect_value(t, kind_of(cmd.Cmd_Undo{}), Kind.Undo)
	testing.expect_value(t, kind_of(cmd.Cmd_Redo{}), Kind.Redo)
	testing.expect_value(t, kind_of(cmd.Cmd_Export_Jsonl{}), Kind.Export_Jsonl)
	testing.expect_value(t, kind_of(cmd.Cmd_Set_Camera{}), Kind.Set_Camera)
	testing.expect_value(t, kind_of(cmd.Cmd_Apply_Ops{}), Kind.Apply_Ops)
}

@(test)
test_parse_args :: proc(t: ^testing.T) {
	o, e := parse_args({"--read-only", "--", "a.jsonl"})
	testing.expect_value(t, e, Args_Error.None)
	testing.expect(t, o.read_only)
	testing.expect_value(t, o.path, "a.jsonl")
	_, e = parse_args({"--", "--read-only"})
	testing.expect_value(t, e, Args_Error.None)
	_, e = parse_args({"--read-only", "--read-only", "a"})
	testing.expect_value(t, e, Args_Error.Duplicate_Option)
	_, e = parse_args({"--bogus", "a"})
	testing.expect_value(t, e, Args_Error.Unknown_Option)
	_, e = parse_args({""})
	testing.expect_value(t, e, Args_Error.Empty_Path)
	_, e = parse_args({"--read-only"})
	testing.expect_value(t, e, Args_Error.Missing_Path)
	_, e = parse_args({"a", "b"})
	testing.expect_value(t, e, Args_Error.Extra_Operand)
	_, e = parse_args({"a.jsonl", "--read-only"})
	testing.expect_value(t, e, Args_Error.Extra_Operand)
	_, e = parse_args({"a.jsonl", "--"})
	testing.expect_value(t, e, Args_Error.Extra_Operand)
}

@(test)
test_trim_line :: proc(t: ^testing.T) {
	testing.expect_value(t, string(trim_line(transmute([]u8)string("x\r\n"))), "x")
	testing.expect_value(t, string(trim_line(transmute([]u8)string("x\n"))), "x")
	testing.expect_value(t, string(trim_line(transmute([]u8)string("x\r"))), "x\r")
	testing.expect_value(t, string(trim_line(transmute([]u8)string(""))), "")
}

// ---- admission ------------------------------------------------------------------------

@(test)
test_admission_rejections :: proc(t: ^testing.T) {
	rep: Reply
	defer reply_destroy(&rep)
	run_json(nil, UNDO, &rep)
	testing.expect_value(t, rep.reason, Reason.Nil_Host)
	testing.expect_value(t, rep.disposition, Disposition.Rejected)

	// nil output performs no work
	h0 := open(t, BOX_DOC)
	if h0 == nil {return}
	defer win.host_free(h0)
	execute(h0, UNDO, nil, context.allocator)

	// busy and saving
	h := open(t, BOX_DOC)
	if h == nil {return}
	defer win.host_free(h)
	h.busy = true
	expect_refused(t, h, EXPORT, .Busy)
	h.busy = false
	h.lc.saving = true
	expect_refused(t, h, EXPORT, .Saving)
	h.lc.saving = false

	// stale generation: an external edit the controller has not synchronized with
	ops := []edit.Reducer_Op{edit.Update_Element{id = "box", x = 99}}
	br: edit.Batch_Result
	edit.apply_batch(&h.sess, ops, &br, h.allocator)
	testing.expect(t, br.ok)
	edit.batch_result_destroy(&br)
	expect_refused(t, h, EXPORT, .Stale_Generation)

	// detached controller keeps its stored binding on the host
	h2 := open(t, BOX_DOC)
	if h2 == nil {return}
	defer win.host_free(h2)
	input.controller_detach(&h2.ctrl)
	expect_refused(t, h2, EXPORT, .Unbound)

	// mismatched epochs
	h3 := open(t, BOX_DOC)
	if h3 == nil {return}
	defer win.host_free(h3)
	h3.source.catalog_epoch += 1
	expect_refused(t, h3, EXPORT, .Authority)
	h3.source.catalog_epoch -= 1
	h3.ctrl.binding.session_epoch += 1
	expect_refused(t, h3, EXPORT, .Binding)
	h3.ctrl.binding.session_epoch -= 1
	testing.expect(t, expect_ok(t, h3, EXPORT)) // the restored host is admitted again
}

@(test)
test_closed_failed_and_partial_hosts :: proc(t: ^testing.T) {
	h := open(t, BOX_DOC)
	if h == nil {return}
	defer win.host_free(h)
	win.lc_close(&h.lc)
	for text in ([]string{EXPORT, UNDO, MOVE_5, `{"cmd":`, ``}) {
		expect_refused(t, h, text, .Not_Live)
	}

	f := open(t, BOX_DOC)
	if f == nil {return}
	defer win.host_free(f)
	f.failed = true
	expect_refused(t, f, EXPORT, .Host_Failed)

	// a host with no owners cannot be snapshotted: check the reply only
	p, p_err := win.host_make(false)
	assert(p_err == nil)
	defer win.host_free(p)
	rep: Reply
	defer reply_destroy(&rep)
	run_json(p, EXPORT, &rep)
	testing.expect_value(t, rep.disposition, Disposition.Rejected)
	testing.expect_value(t, rep.reason, Reason.Not_Live)
}

@(test)
test_off_main_rejected :: proc(t: ^testing.T) {
	h := open(t, BOX_DOC)
	if h == nil {return}
	defer win.host_free(h)
	Args :: struct {
		h:   ^win.Host,
		rep: Reply,
	}
	args := Args {
		h = h,
	}
	th := thread.create(proc(th: ^thread.Thread) {
		a := (^Args)(th.data)
		execute(a.h, UNDO, &a.rep, context.allocator)
	})
	th.data = &args
	before := shot_of(h)
	thread.start(th)
	thread.join(th)
	thread.destroy(th)
	testing.expect_value(t, args.rep.reason, Reason.Off_Main_Thread)
	testing.expect_value(t, args.rep.disposition, Disposition.Rejected)
	testing.expect(t, shot_of(h) == before)
}

// ---- policy and parser ----------------------------------------------------------------

@(test)
test_read_only_policy :: proc(t: ^testing.T) {
	h := open(t, BOX_DOC, true)
	if h == nil {return}
	defer win.host_free(h)
	for text in ([]string{MOVE_5, UNDO, REDO, `{"cmd":"apply_ops","ops":[]}`}) {
		expect_refused(t, h, text, .Denied_Read_Only)
	}
	for text in ([]string{
			EXPORT,
			`{"cmd":"export_svg"}`,
			`{"cmd":"list_shapes"}`,
			`{"cmd":"scene_outline"}`,
			`{"cmd":"get_element","id":"box"}`,
		}) {
		before := shot_of(h)
		testing.expect(t, expect_ok(t, h, text))
		testing.expect(t, shot_of(h) == before, text)
	}
	testing.expect(t, expect_ok(t, h, `{"cmd":"set_camera","panX":10,"panY":0,"zoom":1}`))
	testing.expect_value(t, input.controller_camera(&h.ctrl), dg.camera_from_f64(10, 0, 1))
	testing.expect_value(t, shot_of(h).gen, u64(1))
	lc_ok(t, h, "read-only")
}

@(test)
test_each_permission_bit_restricts_writes :: proc(t: ^testing.T) {
	for bit in 0 ..< 3 {
		h := open(t, BOX_DOC)
		if h == nil {return}
		switch bit {
		case 0:
			h.read_only = true
		case 1:
			h.lc.editable = false
		case 2:
			h.ctrl.editable = false
		}
		expect_refused(t, h, MOVE_5, .Denied_Read_Only)
		expect_refused(t, h, UNDO, .Denied_Read_Only)
		testing.expect(t, expect_ok(t, h, EXPORT))
		win.host_free(h)
	}
}

@(test)
test_duplicate_key_cannot_bypass_policy :: proc(t: ^testing.T) {
	h := open(t, BOX_DOC, true)
	if h == nil {return}
	defer win.host_free(h)
	// the last duplicate wins in the decoder, so the authorization sees undo
	expect_refused(t, h, `{"cmd":"export_jsonl","cmd":"undo"}`, .Denied_Read_Only)
	testing.expect(t, expect_ok(t, h, `{"cmd":"undo","cmd":"export_jsonl"}`))

	e := open(t, BOX_DOC)
	if e == nil {return}
	defer win.host_free(e)
	testing.expect(t, expect_ok(t, e, MOVE_5))
	before := shot_of(e)
	testing.expect(t, expect_ok(t, e, `{"cmd":"undo","cmd":"export_jsonl"}`))
	testing.expect(t, shot_of(e).gen == before.gen, "export decoy never undoes")
	testing.expect(t, expect_ok(t, e, `{"cmd":"export_jsonl","cmd":"undo"}`))
	testing.expect_value(t, shot_of(e).gen, before.gen + 1)
}

@(test)
test_malformed_input_is_inert :: proc(t: ^testing.T) {
	h := open(t, BOX_DOC)
	if h == nil {return}
	defer win.host_free(h)
	bad := []string {
		``,
		`   `,
		`{`,
		`{"cmd":"undo"`,
		`[]`,
		`{"cmd":"nope"}`,
		`{"cmd":"undo","extra":1}`,
		"{\"cmd\":\"export_jsonl\",\"x\":\"\xff\"}",
		`{"cmd":"apply_ops","ops":[{"op":"move_elements","ids":["box"],"dx":1,"dy":0},{"op":"bogus"}]}`,
		`{"cmd":"apply_ops","ops":[{"op":"move_elements","ids":["missing"],"dx":1,"dy":0}]}`,
	}
	for text in bad {
		rep: Reply
		before := shot_of(h)
		run_json(h, text, &rep)
		testing.expectf(t, rep.disposition == .Failed, "%q: %v/%v", text, rep.disposition, rep.reason)
		testing.expectf(
			t,
			rep.reason == .Decode_Error || rep.reason == .Command_Error || rep.reason == .Native_Failure,
			"%q reason %v",
			text,
			rep.reason,
		)
		testing.expectf(t, shot_of(h) == before, "%q changed the host", text)
		line, owned := reply_line(&rep, context.allocator)
		testing.expect(t, strings.has_prefix(line, `{"ok":false,"disposition":"failed"`))
		if owned {delete(line)}
		reply_destroy(&rep)
	}
	lc_ok(t, h, "malformed")
}

// ---- writer ordering ------------------------------------------------------------------

@(test)
test_command_and_native_writer_ordering :: proc(t: ^testing.T) {
	h := open(t, BOX_DOC)
	if h == nil {return}
	defer win.host_free(h)
	testing.expect_value(t, shot_of(h).gen, u64(1))
	ptr(h, .Down, 90, 90)
	ptr(h, .Drag, 100, 90)
	ptr(h, .Drag, 110, 90)
	testing.expect_value(t, x_of(h), 40) // preview only
	testing.expect(t, expect_ok(t, h, EXPORT))
	testing.expect_value(t, shot_of(h).gen, u64(1))
	testing.expect(t, shot_of(h).drag == .Move, "query keeps the gesture")
	ptr(h, .Up, 110, 90)
	testing.expect_value(t, x_of(h), 60)
	testing.expect_value(t, shot_of(h).gen, u64(2))

	testing.expect(t, expect_ok(t, h, MOVE_5))
	testing.expect_value(t, x_of(h), 65)
	testing.expect_value(t, shot_of(h).gen, u64(3))

	native(h, .Undo)
	testing.expect_value(t, x_of(h), 60)
	testing.expect_value(t, shot_of(h).gen, u64(4))
	testing.expect(t, expect_ok(t, h, UNDO))
	testing.expect_value(t, x_of(h), 40)
	testing.expect_value(t, shot_of(h).gen, u64(5))
	testing.expect(t, shot_of(h).clean, "undo to the baseline is clean")
	native(h, .Redo)
	testing.expect_value(t, x_of(h), 60)
	testing.expect_value(t, shot_of(h).gen, u64(6))
	testing.expect(t, !shot_of(h).clean)
	testing.expect(t, expect_ok(t, h, REDO))
	testing.expect_value(t, x_of(h), 65)
	testing.expect_value(t, shot_of(h).gen, u64(7))
	testing.expect_value(t, h.lc.gen, u64(7))
	testing.expect_value(t, h.ctrl.gen_seen, u64(7))
	lc_ok(t, h, "ordering")

	// branch after undo from the JSON side clears redo; native continues on the same stacks
	testing.expect(t, expect_ok(t, h, UNDO))
	testing.expect_value(t, shot_of(h).redo, 1)
	testing.expect(t, expect_ok(t, h, MOVE_5))
	testing.expect_value(t, shot_of(h).redo, 0)
	native(h, .Undo)
	testing.expect_value(t, x_of(h), 60)
}

@(test)
test_json_during_drag_wins_and_stale_release_is_ignored :: proc(t: ^testing.T) {
	h := open(t, BOX_DOC)
	if h == nil {return}
	defer win.host_free(h)
	ptr(h, .Down, 90, 90)
	ptr(h, .Drag, 110, 90)
	testing.expect(t, h.capture)
	testing.expect(t, expect_ok(t, h, MOVE_5))
	testing.expect_value(t, x_of(h), 45)
	testing.expect_value(t, shot_of(h).gen, u64(2))
	testing.expect(t, shot_of(h).drag == .None, "gesture interrupted")
	testing.expect(t, !h.capture && !h.swallow)
	testing.expect_value(t, shot_of(h).sel, 1) // surviving ID stays selected
	ptr(h, .Drag, 130, 90)
	ptr(h, .Up, 130, 90)
	testing.expect_value(t, x_of(h), 45)
	testing.expect_value(t, shot_of(h).gen, u64(2))
	// the next gesture is unaffected by the stale one
	ptr(h, .Down, 95, 90)
	ptr(h, .Up, 115, 90)
	testing.expect_value(t, x_of(h), 65)
	lc_ok(t, h, "interrupted")
}

@(test)
test_failed_and_denied_calls_keep_the_gesture :: proc(t: ^testing.T) {
	h := open(t, BOX_DOC)
	if h == nil {return}
	defer win.host_free(h)
	ptr(h, .Down, 90, 90)
	ptr(h, .Drag, 110, 90)
	before := shot_of(h)
	expect_refused(t, h, `{"cmd":"apply_ops","ops":[{"op":"bogus"}]}`, .Decode_Error)
	testing.expect(t, shot_of(h) == before)
	rep: Reply
	run_json(h, `{"cmd":"apply_ops","ops":[{"op":"move_elements","ids":["missing"],"dx":1,"dy":0}]}`, &rep)
	testing.expect_value(t, rep.reason, Reason.Command_Error)
	reply_destroy(&rep)
	testing.expect(t, expect_ok(t, h, `{"cmd":"apply_ops","ops":[]}`)) // empty batch
	testing.expect(t, expect_ok(t, h, REDO)) // unavailable history
	testing.expect(t, shot_of(h).drag == .Move && h.capture)
	ptr(h, .Up, 110, 90)
	testing.expect_value(t, x_of(h), 60)
}

@(test)
test_selection_intersection_after_delete :: proc(t: ^testing.T) {
	h := open(t, TWO_DOC)
	if h == nil {return}
	defer win.host_free(h)
	ptr(h, .Down, 90, 90)
	ptr(h, .Up, 90, 90)
	ptr(h, .Down, 250, 90, {.Shift})
	ptr(h, .Up, 250, 90, {.Shift})
	testing.expect_value(t, shot_of(h).sel, 2)
	testing.expect(t, expect_ok(t, h, `{"cmd":"apply_ops","ops":[{"op":"delete_elements","ids":["other"],"mode":"cascade"}]}`))
	testing.expect_value(t, shot_of(h).sel, 1)
	testing.expect_value(t, h.ctrl.selected[0], "box")
	testing.expect(t, expect_ok(t, h, UNDO)) // the deleted ID comes back but is not reselected
	testing.expect_value(t, shot_of(h).sel, 1)
}

// ---- camera ---------------------------------------------------------------------------

@(test)
test_camera_commands_synchronize_the_controller :: proc(t: ^testing.T) {
	h := open(t, BOX_DOC)
	if h == nil {return}
	defer win.host_free(h)
	before := shot_of(h)
	testing.expect(t, expect_ok(t, h, `{"cmd":"set_camera","panX":10,"panY":0,"zoom":1}`))
	after := shot_of(h)
	testing.expect_value(t, after.cam, dg.camera_from_f64(10, 0, 1))
	testing.expect_value(t, after.gen, before.gen)
	testing.expect_value(t, after.demand, before.demand + 1)
	testing.expect_value(t, after.dsc, before.dsc + 1)
	testing.expect(t, after.display > before.display)

	// the same camera again changes nothing and requests nothing
	testing.expect(t, expect_ok(t, h, `{"cmd":"set_camera","panX":10,"panY":0,"zoom":1}`))
	testing.expect(t, shot_of(h) == after)

	// a native hit test uses the staged camera: screen 80 is world 90
	ptr(h, .Down, 80, 90)
	ptr(h, .Drag, 100, 90)
	ptr(h, .Up, 100, 90)
	testing.expect_value(t, x_of(h), 60)

	// reads never request display
	r := shot_of(h)
	testing.expect(t, expect_ok(t, h, EXPORT))
	testing.expect_value(t, shot_of(h).display, r.display)

	testing.expect(t, expect_ok(t, h, `{"cmd":"zoom_at","screenX":0,"screenY":0,"zoom":2}`))
	testing.expect_value(t, input.controller_camera(&h.ctrl).zoom, dg.camera_from_f64(0, 0, 2).zoom)
	testing.expect(t, expect_ok(t, h, `{"cmd":"fit_to_content","viewportW":400,"viewportH":300}`))
	lc_ok(t, h, "camera")
}

@(test)
test_camera_command_cancels_pan_even_when_read_only :: proc(t: ^testing.T) {
	for ro in ([]bool{false, true}) {
		h := open(t, BOX_DOC, ro)
		if h == nil {return}
		native(h, .Space_Down)
		h.space = true
		ptr(h, .Down, 10, 10)
		testing.expect(t, shot_of(h).drag == .Pan)
		testing.expect(t, expect_ok(t, h, `{"cmd":"set_camera","panX":5,"panY":5,"zoom":1}`))
		s := shot_of(h)
		testing.expect(t, s.drag == .None && !s.capture)
		testing.expect(t, s.space, "physical Space survives")
		testing.expect_value(t, s.cam, dg.camera_from_f64(5, 5, 1))
		ptr(h, .Drag, 50, 50)
		testing.expect_value(t, shot_of(h).cam, dg.camera_from_f64(5, 5, 1))
		win.host_free(h)
	}
}

@(test)
test_wheel_then_json_zoom :: proc(t: ^testing.T) {
	h := open(t, BOX_DOC)
	if h == nil {return}
	defer win.host_free(h)
	_ = win.dispatch(h, input.Wheel{pos = {0, 0}, delta = {20, 0}, zoom = false})
	c0 := input.controller_camera(&h.ctrl)
	testing.expect(t, c0 != dg.camera_default())
	testing.expect(t, expect_ok(t, h, `{"cmd":"zoom_at","screenX":0,"screenY":0,"zoom":2}`))
	testing.expect(t, input.controller_camera(&h.ctrl) != c0)
}

// ---- export and baseline --------------------------------------------------------------

@(test)
test_export_and_baseline_are_untouched :: proc(t: ^testing.T) {
	h := open(t, BOX_DOC)
	if h == nil {return}
	defer win.host_free(h)
	canon := strings.clone(h.canon)
	defer delete(canon)
	a: Reply
	defer reply_destroy(&a)
	run_json(h, EXPORT, &a)
	testing.expect_value(t, a.disposition, Disposition.Succeeded)
	first := strings.clone(string(a.result.bytes))
	defer delete(first)
	testing.expect(t, expect_ok(t, h, MOVE_5))
	b: Reply
	defer reply_destroy(&b)
	run_json(h, EXPORT, &b)
	testing.expect(t, string(b.result.bytes) != first, "export follows the document")
	svg: Reply
	defer reply_destroy(&svg)
	run_json(h, `{"cmd":"export_svg"}`, &svg)
	testing.expect_value(t, svg.disposition, Disposition.Succeeded)
	testing.expect_value(t, h.canon, canon)
	testing.expect_value(t, h.io_calls, 0)
	testing.expect_value(t, h.lc.baseline, u64(1))
	testing.expect(t, !h.lc.clean)
	testing.expect(t, expect_ok(t, h, UNDO))
	testing.expect(t, h.lc.clean)
	testing.expect(t, expect_ok(t, h, REDO))
	testing.expect(t, !h.lc.clean)
	testing.expect_value(t, h.lc.baseline, u64(1))
	// an equal-content new revision is clean
	testing.expect(t, expect_ok(t, h, UNDO))
	testing.expect(t, expect_ok(t, h, `{"cmd":"apply_ops","ops":[{"op":"move_elements","ids":["box"],"dx":0,"dy":0}]}`))
	testing.expect(t, h.lc.clean)
}

@(test)
test_results_outlive_the_host :: proc(t: ^testing.T) {
	h := open(t, BOX_DOC)
	if h == nil {return}
	rep: Reply
	defer reply_destroy(&rep)
	run_json(h, EXPORT, &rep)
	testing.expect_value(t, rep.disposition, Disposition.Succeeded)
	win.host_free(h)
	testing.expect(t, strings.contains(string(rep.result.bytes), "jsonl"))
	line, owned := reply_line(&rep, context.allocator)
	testing.expect(t, strings.has_prefix(line, `{"ok":true,"result":{`))
	testing.expect(t, owned)
	if owned {delete(line)}
}

// ---- atomicity ------------------------------------------------------------------------

Failing :: struct {
	inner:     mem.Allocator,
	countdown: int, // negative: never fail
	failures:  int,
}

failing_allocator :: proc(f: ^Failing) -> mem.Allocator {
	return mem.Allocator{procedure = failing_proc, data = f}
}

failing_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	mem.Allocator_Error,
) {
	f := (^Failing)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if f.countdown == 0 {
			f.failures += 1
			return nil, .Out_Of_Memory
		}
		if f.countdown > 0 {
			f.countdown -= 1
		}
	}
	return f.inner.procedure(f.inner.data, mode, size, alignment, old_memory, old_size, loc)
}

@(test)
test_every_allocation_failure_preserves_the_host :: proc(t: ^testing.T) {
	texts := []string{MOVE_5, UNDO, REDO, EXPORT, `{"cmd":"set_camera","panX":10,"panY":0,"zoom":1}`}
	for text in texts {
		reached := false
		for n in 0 ..< 400 {
			f := Failing {
				inner     = context.allocator,
				countdown = -1,
			}
			saved := context.allocator
			context.allocator = failing_allocator(&f)
			h := open(t, BOX_DOC)
			if h == nil {return}
			// prepare a redo chain and an undo chain: undo, then redo-able
			ok := expect_ok(t, h, MOVE_5) && expect_ok(t, h, MOVE_5) && expect_ok(t, h, UNDO)
			testing.expect(t, ok)
			before := shot_of(h)
			f.countdown = n
			rep: Reply
			run_json(h, text, &rep)
			f.countdown = -1
			if rep.disposition == .Succeeded {
				reached = true
				after := shot_of(h)
				if text == MOVE_5 || text == UNDO || text == REDO {
					testing.expect_value(t, after.gen, before.gen + 1)
				}
				reply_destroy(&rep)
				win.host_free(h)
				context.allocator = saved
				break
			}
			testing.expectf(t, shot_of(h) == before, "%s n=%d changed the host (%v/%v)", text, n, rep.disposition, rep.reason)
			testing.expect(t, rep.fault == .None)
			// the retry succeeds
			reply_destroy(&rep)
			testing.expect(t, expect_ok(t, h, text))
			win.host_free(h)
			context.allocator = saved
		}
		testing.expectf(t, reached, "%s never succeeded within the bound", text)
	}
}

@(test)
test_generation_exhaustion_is_native_and_inert :: proc(t: ^testing.T) {
	h := open(t, BOX_DOC)
	if h == nil {return}
	defer win.host_free(h)
	testing.expect(t, expect_ok(t, h, MOVE_5))
	h.sess.generation = max(u64)
	h.ctrl.gen_seen = max(u64)
	h.lc.gen = max(u64)
	before := shot_of(h)
	rep: Reply
	defer reply_destroy(&rep)
	run_json(h, UNDO, &rep)
	testing.expect_value(t, rep.disposition, Disposition.Failed)
	testing.expect_value(t, rep.reason, Reason.Native_Failure)
	testing.expect_value(t, rep.native, cmd.Status.Generation_Exhausted)
	testing.expect(t, shot_of(h) == before)
	testing.expect(t, expect_ok(t, h, EXPORT))
}

@(test)
test_overlay_exhaustion_rejects_writers_only :: proc(t: ^testing.T) {
	h := open(t, BOX_DOC)
	if h == nil {return}
	defer win.host_free(h)
	ptr(h, .Down, 90, 90)
	h.ctrl.overlay_rev = max(u64)
	expect_refused(t, h, MOVE_5, .Overlay_Exhausted)
	expect_refused(t, h, `{"cmd":"set_camera","panX":10,"panY":0,"zoom":1}`, .Overlay_Exhausted)
	testing.expect(t, expect_ok(t, h, EXPORT))
}

// ---- driver lines ---------------------------------------------------------------------

@(test)
test_process_line_formats :: proc(t: ^testing.T) {
	h := open(t, BOX_DOC, true)
	if h == nil {return}
	defer win.host_free(h)
	run :: proc(h: ^win.Host, line: string) -> string {
		resp: string
		owned: bool
		if on_main_thread() {
			resp, owned = process_line(h, transmute([]u8)line, context.allocator)
		} else {
			rep: Reply
			run_admitted(h, line, &rep, context.allocator, context.allocator)
			resp, owned = reply_line(&rep, context.allocator)
			reply_destroy(&rep)
		}
		if owned {
			defer delete(resp)
			return strings.clone(resp, context.temp_allocator)
		}
		return resp
	}
	testing.expect(t, strings.has_prefix(run(h, EXPORT), `{"ok":true,"result":{"jsonl":"`))
	testing.expect_value(t, run(h, UNDO), `{"ok":false,"disposition":"rejected","reason":"denied_read_only"}`)
	// The command codec sorts error members and can include candidates before code.
	for request, i in ([]string{``, `{"cmd":"x"}`}) {
		reply := run(h, request)
		testing.expect(t, strings.has_prefix(reply, `{"ok":false,"disposition":"failed","reason":"decode_error","error":{`))
		testing.expect(t, strings.contains(reply, `"code":"invalid_json"` if i == 0 else `"code":"unknown_command"`))
	}
	// embedded newlines stay escaped: one line per reply
	testing.expect(t, !strings.contains(run(h, EXPORT), "\n"))
}
