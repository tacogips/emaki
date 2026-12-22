#+build darwin
package main

// Replays odin/document_pdf/host.qnt traces through the public document_pdf Panel. Only the
// typed action of a row is applied. The expected result and observables of the row are
// compared with what the real Panel reports after init and after every step, and are never
// copied back. The real Panel runs over an offscreen Gekko device with private PDF files.
//
// Exit codes are those of the quint-odin driver, plus 4 when teardown leaves a lease, an
// allocation or a pending frame behind.

import "core:fmt"
import "core:mem"
import "core:os"
import dh "emaki:document_host"
import dp "emaki:document_pdf"
import page "emaki:page"
import q "../../../quint-odin"
import support "../support"

LAYOUT :: dp.Layout{width = 280, height = 1500, scale = 1, origin = {20, 30}}
TARGET :: [2]int{300, 1530}
PROBE :: [2]f64{150, 100}

OPS :: [?]string{"init", "configure", "replace", "visible", "draw", "submit", "commit", "settle", "abandon", "down", "up", "wheel", "close"}

op_hits: [len(OPS)]int
steps_applied: int
teardown_failures: int

Action :: struct {
	op:   string,
	n:    int,
	flag: bool,
}

Out_E :: struct {
	err:     string,
	display: bool,
	cap_out: int,
}

Obs_E :: struct {
	gen:    int,
	frame:  bool,
	shown:  int,
	cap:    bool,
	busy:   bool,
	closed: bool,
	vis:    bool,
}

Expected :: struct {
	out: Out_E,
	obs: Obs_E,
}

State :: struct {
	r:     support.Rig,
	up:    bool,
	run:   support.Run,
	phase: int, // 0 none, 1 drawn, 2 submitted, 3 committed
	caps:  [dynamic]dp.Capture_Id,
	pt:    [2]f64,
	out:   Out_E,
}

ACT_FIELDS := []string{"op", "n", "flag"}
OUT_FIELDS := []string{"err", "display", "capOut"}
OBS_FIELDS := []string{"gen", "frame", "shown", "cap", "busy", "closed", "vis"}
ROW_FIELDS := []string{"act", "st", "out", "obs"}

// --- decoding -------------------------------------------------------------------------------

get_int :: proc(r: q.Record, name: string) -> (x: int, err: q.Decode_Error) {
	v, e := q.require_field(r, name)
	if e != nil {
		return 0, q.in_field(e, name)
	}
	x, e = q.expect_int(v, int)
	if e != nil {
		return 0, q.in_field(e, name)
	}
	return x, nil
}

get_bool :: proc(r: q.Record, name: string) -> (x: bool, err: q.Decode_Error) {
	v, e := q.require_field(r, name)
	if e != nil {
		return false, q.in_field(e, name)
	}
	x, e = q.expect_bool(v)
	if e != nil {
		return false, q.in_field(e, name)
	}
	return x, nil
}

get_str :: proc(r: q.Record, name: string) -> (x: string, err: q.Decode_Error) {
	v, e := q.require_field(r, name)
	if e != nil {
		return "", q.in_field(e, name)
	}
	x, e = q.expect_string(v)
	if e != nil {
		return "", q.in_field(e, name)
	}
	return x, nil
}

get_record :: proc(r: q.Record, name: string, fields: []string) -> (rec: q.Record, err: q.Decode_Error) {
	v, e := q.require_field(r, name)
	if e != nil {
		return nil, q.in_field(e, name)
	}
	rec, e = q.expect_record(v)
	if e != nil {
		return nil, q.in_field(e, name)
	}
	if e = q.require_exact_fields(rec, fields); e != nil {
		return nil, q.in_field(e, name)
	}
	return rec, nil
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (act: Action, err: q.Decode_Error) {
	if err = q.require_exact_fields(row, ROW_FIELDS); err != nil {
		return
	}
	rec := get_record(row, "act", ACT_FIELDS) or_return
	act.op = get_str(rec, "op") or_return
	act.n = get_int(rec, "n") or_return
	act.flag = get_bool(rec, "flag") or_return
	return
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (ex: Expected, err: q.Decode_Error) {
	if err = q.require_exact_fields(row, ROW_FIELDS); err != nil {
		return
	}
	if _, e := q.require_field(row, "st"); e != nil {
		return ex, q.in_field(e, "st")
	}
	out := get_record(row, "out", OUT_FIELDS) or_return
	ex.out.err = get_str(out, "err") or_return
	ex.out.display = get_bool(out, "display") or_return
	ex.out.cap_out = get_int(out, "capOut") or_return
	obs := get_record(row, "obs", OBS_FIELDS) or_return
	ex.obs.gen = get_int(obs, "gen") or_return
	ex.obs.frame = get_bool(obs, "frame") or_return
	ex.obs.shown = get_int(obs, "shown") or_return
	ex.obs.cap = get_bool(obs, "cap") or_return
	ex.obs.busy = get_bool(obs, "busy") or_return
	ex.obs.closed = get_bool(obs, "closed") or_return
	ex.obs.vis = get_bool(obs, "vis") or_return
	return
}

// --- driving --------------------------------------------------------------------------------

err_name :: proc(e: dp.Error) -> string {
	#partial switch e {
	case .None:
		return "none"
	case .Closed:
		return "closed"
	case .Stale:
		return "stale"
	case .No_Frame:
		return "no_frame"
	case .Disagree:
		return "disagree"
	case .Hidden:
		return "hidden"
	case .Busy:
		return "busy"
	}
	return "other"
}

MARKDOWN := [3]string {
	"intro line\n\noutro line\n",
	"intro line\n\n![[a.pdf#page=1]]\n\noutro line\n",
	"intro line\n\n![[a.pdf#page=1]]\n\nmid\n\n![[c.pdf#page=1]]\n\noutro line\n",
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	op_hits[0] += 1
	if !support.rig_init(&s.r) {
		return false
	}
	s.up = true
	if !support.write_pdf(&s.r, "a.pdf", support.RED_PX, "ALPHA") || !support.write_pdf(&s.r, "c.pdf", support.BLUE_PX, "OMEGA") {
		return false
	}
	s.out = {err = "none"}
	return true
}

// tok_of is the live draw token, or the zero token when no draw is held.
tok_of :: proc(s: ^State) -> dp.Draw_Token {
	return s.run.tok if s.phase != 0 else dp.Draw_Token{}
}

op_index :: proc(op: string) -> int {
	for name, i in OPS {
		if name == op {
			return i
		}
	}
	return -1
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	idx := op_index(a.op)
	if idx < 1 {
		fmt.eprintfln("unknown action %q", a.op)
		return false
	}
	op_hits[idx] += 1
	steps_applied += 1
	p := &s.r.panel
	s.out = {err = "none"}
	switch a.op {
	case "configure":
		s.out.err = err_name(dp.configure(p, LAYOUT))
	case "replace":
		if a.n < 0 || a.n > 2 {
			return false
		}
		s.out.err = err_name(dp.replace(p, MARKDOWN[a.n]))
	case "visible":
		s.out.err = err_name(dp.set_visible(p, a.flag))
	case "draw":
		if s.phase != 0 {
			// The real answer of a second draw while one is outstanding.
			_, err := dp.draw(p, {}, {})
			s.out.err = err_name(err)
			break
		}
		run, err := support.run_begin(&s.r, TARGET, 1)
		s.out.err = err_name(err)
		if err == .None {
			s.run, s.phase = run, 1
		}
	case "submit":
		if s.phase == 1 {
			err := dp.submit(p, s.run.tok, s.run.tr.cmd)
			s.out.err = err_name(err)
			if err == .None {
				s.phase = 2
			} else {
				support.run_discard(&s.r, &s.run)
				s.phase = 0
			}
		} else {
			s.out.err = err_name(dp.submit(p, tok_of(s), nil))
		}
	case "commit":
		if s.phase == 2 {
			err := support.run_commit(&s.r, &s.run)
			s.out.err = err_name(err)
			s.phase = 3 if err == .None else 0
		} else {
			s.out.err = err_name(dp.committed(p, tok_of(s)))
		}
	case "settle":
		if s.phase == 3 {
			_, displayed, _ := support.run_settle(&s.r, &s.run)
			s.out.display = displayed
			s.phase = 0
			support.idle(&s.r)
		} else {
			displayed, err := dp.settle(p, tok_of(s), .Completed)
			s.out.display = displayed
			s.out.err = err_name(err)
		}
	case "abandon":
		if s.phase == 1 {
			support.run_discard(&s.r, &s.run)
			s.phase = 0
		} else {
			s.out.err = err_name(dp.discard(p, tok_of(s)))
		}
	case "down":
		x, y := PROBE.x, PROBE.y
		if id, vis, _, ok := dp.displayed_slot(p, 0); ok {
			x, y = f64(vis.x0 + vis.x1) / 2, f64(vis.y0 + vis.y1) / 2
			dp.set_tool(p, id, .Text_Drag)
		}
		s.pt = {x, y}
		res := dp.pointer(p, dh.Pointer_Phase.Down, x, y)
		s.out.err = err_name(res.err)
		s.out.cap_out = int(res.capture.serial)
		if res.capture != (dp.Capture_Id{}) {
			append(&s.caps, res.capture)
		}
		release_selection(&res)
	case "up":
		id: dp.Capture_Id
		n := len(s.caps)
		if a.flag && n > 0 {
			id = s.caps[n - 1]
		} else if !a.flag {
			back := 2 if dp.capturing(p) else 1
			if n >= back {
				id = s.caps[n - back]
			}
		}
		res := dp.pointer(p, dh.Pointer_Phase.Up, s.pt.x + 30, s.pt.y + 20, false, id)
		s.out.err = err_name(res.err)
		release_selection(&res)
	case "wheel":
		res := dp.wheel(p, PROBE.x, PROBE.y, 10)
		s.out.err = err_name(res.err)
	case "close":
		s.out.err = err_name(dp.close(p))
	case:
		return false
	}
	return true
}

release_selection :: proc(res: ^dp.Pointer_Result) {
	if sel, has := res.selection.?; has {
		page.selection_destroy(&sel)
		res.selection = nil
	}
}

observe :: proc(s: ^State) -> Obs_E {
	p := &s.r.panel
	return Obs_E {
		gen = int(dp.generation(p)),
		frame = dp.has_frame(p),
		shown = dp.displayed_slots(p),
		cap = dp.capturing(p),
		busy = dp.draw_outstanding(p),
		closed = !dp.is_open(p),
		vis = dp.is_visible(p),
	}
}

compare :: proc(s: ^State, ex: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	ok = q.check_field(diffs, "out.err", ex.out.err, s.out.err) && ok
	ok = q.check_field(diffs, "out.display", ex.out.display, s.out.display) && ok
	ok = q.check_field(diffs, "out.capOut", ex.out.cap_out, s.out.cap_out) && ok
	got := observe(s)
	ok = q.check_field(diffs, "obs.gen", ex.obs.gen, got.gen) && ok
	ok = q.check_field(diffs, "obs.frame", ex.obs.frame, got.frame) && ok
	ok = q.check_field(diffs, "obs.shown", ex.obs.shown, got.shown) && ok
	ok = q.check_field(diffs, "obs.cap", ex.obs.cap, got.cap) && ok
	ok = q.check_field(diffs, "obs.busy", ex.obs.busy, got.busy) && ok
	ok = q.check_field(diffs, "obs.closed", ex.obs.closed, got.closed) && ok
	ok = q.check_field(diffs, "obs.vis", ex.obs.vis, got.vis) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

teardown_fail :: proc(format: string, args: ..any) {
	teardown_failures += 1
	fmt.eprint("teardown: ")
	fmt.eprintfln(format, ..args)
}

// cleanup finishes whatever the trace left outstanding, then closes and destroys every
// owner. Each remaining failure names a real leak or pending resource.
cleanup :: proc(s: ^State) {
	switch s.phase {
	case 1:
		support.run_discard(&s.r, &s.run)
	case 2:
		if support.run_commit(&s.r, &s.run) == .None {
			support.run_settle(&s.r, &s.run)
		}
	case 3:
		support.run_settle(&s.r, &s.run)
	}
	delete(s.caps)
	if s.r.stage > 0 && !support.rig_destroy(&s.r) {
		teardown_fail("the rig did not tear down cleanly")
	}
}

main :: proc() {
	driver := q.Driver(State, Expected, Action) {
		name            = "document_pdf",
		decode_action   = decode_action,
		decode_expected = decode_expected,
		apply_init      = apply_init,
		apply_step      = apply_step,
		compare         = compare,
		action_name     = action_name,
		cleanup         = cleanup,
	}
	code := q.run_cli(driver)
	if code == 0 {
		if teardown_failures > 0 {
			fmt.eprintfln("replay teardown failed %d checks", teardown_failures)
			code = 4
		} else {
			fmt.printfln("document_pdf replay steps=%d", steps_applied)
			fmt.print("document_pdf replay ops")
			for op, i in OPS {
				fmt.printf(" %s=%d", op, op_hits[i])
			}
			fmt.println()
		}
	}
	os.exit(code)
}
