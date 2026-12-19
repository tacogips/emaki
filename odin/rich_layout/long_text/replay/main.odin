#+build darwin
package main

// Real Odin replay of odin/rich_layout/long_text/ranges.qnt ITF traces against
// production rich_editor.Panel + rich_layout bounded long-text shaping.
//
// Only decoded (op, arg) reach the implementation. Every observable (including
// prior receipt and live borrowed-plan pointers) is derived directly from the
// live Panel and its frozen rl.Plan, never copied from expected Quint states.

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import NS "core:sys/darwin/Foundation"
import rc "../../../rich_commands"
import re "../../../rich_editor"
import rl "../../../rich_layout"
import typography "../../../typography"
import gpu "../../../../vendor/gekko/gpu"
import window "../../../../vendor/gekko/window"
import q "../../../../vendor/raven/quint-odin"

// Fixture: U+10400 (4B, 2 u16) + four U+2014 (3B, 1 u16 each) = 16B, 6 u16.
// Target payload cap 7 produces cores [0,7), [7,13), [13,16) -> u16 [0,3), [3,5), [5,6).
INIT_TEXT :: "\U00010400————"
ALT_CHAR :: "日"   // U+65E5: 3 bytes, 1 UTF-16 unit
DASH_CHAR :: "—"   // U+2014: 3 bytes, 1 UTF-16 unit

// Forwarding allocator that can fail the next allocation on demand (for build(2)).
Fail_Alloc :: struct {
	backing: runtime.Allocator,
	armed:   bool,
}

fail_alloc_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	runtime.Allocator_Error,
) {
	fa := (^Fail_Alloc)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if fa.armed {
			return nil, .Out_Of_Memory
		}
	}
	return fa.backing.procedure(fa.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

Action :: struct {
	op:  string,
	arg: int,
}

Expected :: struct {
	using act: Action,
	rev:       int,
	target:    int,
	live_rev:  int,
	live_page: int,
	lo:        int,
	hi:        int,
	unit_lo:   int,
	unit_hi:   int,
	current:   bool,
	error:     string,
	prior:     []int,
}

VARS := []string{
	"op", "arg", "rev", "target", "liveRev", "livePage",
	"lo", "hi", "unitLo", "unitHi", "current", "error", "prior",
}

decode_ints :: proc(v: q.Value, a: mem.Allocator) -> (out: []int, err: q.Decode_Error) {
	list := q.expect_list(v) or_return
	out = q.alloc_slice(int, len(list), a) or_return
	for item, i in list {
		out[i] = q.expect_int(item, int) or_return
	}
	return out, nil
}

decode_action :: proc(row: q.Record, a: mem.Allocator) -> (r: Action, err: q.Decode_Error) {
	q.require_exact_fields(row, VARS) or_return
	r.op = q.expect_string(q.field_value(row, "op")) or_return
	r.arg = q.expect_int(q.field_value(row, "arg"), int) or_return
	return r, nil
}

decode_expected :: proc(row: q.Record, a: mem.Allocator) -> (r: Expected, err: q.Decode_Error) {
	r.act = decode_action(row, a) or_return
	r.rev = q.expect_int(q.field_value(row, "rev"), int) or_return
	r.target = q.expect_int(q.field_value(row, "target"), int) or_return
	r.live_rev = q.expect_int(q.field_value(row, "liveRev"), int) or_return
	r.live_page = q.expect_int(q.field_value(row, "livePage"), int) or_return
	r.lo = q.expect_int(q.field_value(row, "lo"), int) or_return
	r.hi = q.expect_int(q.field_value(row, "hi"), int) or_return
	r.unit_lo = q.expect_int(q.field_value(row, "unitLo"), int) or_return
	r.unit_hi = q.expect_int(q.field_value(row, "unitHi"), int) or_return
	r.current = q.expect_bool(q.field_value(row, "current")) or_return
	r.error = q.expect_string(q.field_value(row, "error")) or_return
	r.prior = decode_ints(q.field_value(row, "prior"), a) or_return
	return r, nil
}

Receipt :: [6]int

State :: struct {
	fa:             Fail_Alloc,
	p:              re.Panel,
	ready:          bool,
	target:         int,
	toggled:        bool,
	last_op:        string,
	last_arg:       int,
	last_err:       string,
	prior:          Receipt,
	prior_rows_ptr: rawptr,
	prior_text_ptr: rawptr,
	ptr_preserved:  bool,
}

base_long_config :: proc(page: int, fault: rl.Long_Fault_Kind = .None) -> rl.Long_Text_Config {
	return rl.Long_Text_Config{
		force_long        = true,
		max_request_bytes = 16,
		max_request_units = 16,
		target_payload    = 7,
		halo_override     = 3,
		single_core_page  = page + 1,
		fault             = fault,
		fault_at          = 1 if fault == .Native_At_Request else 0,
	}
}

// Read live receipt strictly from the frozen borrowed rl.View on Panel.
read_live_receipt :: proc(p: ^re.Panel) -> (rec: Receipt, rows_ptr: rawptr, text_ptr: rawptr) {
	if !p.plan.live {
		return Receipt{-1, -1, 0, 0, 0, 0}, nil, nil
	}
	v := rl.view(&p.plan)
	if len(v.rows) == 0 {
		return Receipt{-1, -1, 0, 0, 0, 0}, nil, nil
	}
	row := v.rows[0]
	lo := int(row.visual.bytes.from)
	hi := int(row.visual.bytes.to)
	page := -1
	switch lo {
	case 0:
		page = 0
	case 7:
		page = 1
	case 13:
		page = 2
	}
	u_lo, u_hi := 0, 0
	if len(row.positions) > 0 {
		u_lo = int(row.positions[0].units)
		u_hi = int(row.positions[len(row.positions) - 1].units)
		for pos in row.positions {
			if int(pos.units) < u_lo {
				u_lo = int(pos.units)
			}
			if int(pos.units) > u_hi {
				u_hi = int(pos.units)
			}
		}
	}
	return Receipt{int(v.inputs.doc_version), page, lo, hi, u_lo, u_hi}, raw_data(v.rows), raw_data(v.text)
}

err_to_quint :: proc(e: re.Error) -> string {
	#partial switch e {
	case .None:
		return "None"
	case .Native:
		return "Native"
	case .Allocation:
		return "Out_Of_Memory"
	}
	return fmt.tprintf("%v", e)
}

apply_init :: proc(s: ^State, _act: Action) -> bool {
	NS.scoped_autoreleasepool()
	s.fa = Fail_Alloc{backing = context.allocator, armed = false}
	alloc := runtime.Allocator{fail_alloc_proc, &s.fa}

	style := re.Style{
		font        = typography.Text_Style_Spec{family = typography.Font_Slot{kind = .Named, name = "Menlo"}, size = 16, weight = 400, line_height = 20},
		wrap        = false,
		cursor      = .Bar,
		foreground  = {0, 0, 0, 1},
		caret       = {0, 0, 0, 1},
		composition = {0, 0, 1, 1},
	}
	if err := re.init(&s.p, INIT_TEXT, nil, style, alloc); err != .None {
		fmt.eprintf("re.init failed: %v\n", err)
		return false
	}
	s.ready = true

	box := gpu.Rect{0, 0, 400, 120}
	vp := re.Viewport{
		bounds  = box,
		clip    = box,
		metrics = window.Metrics{width = 400, height = 120, scale = 1, pixel_w = 400, pixel_h = 120, revision = 1},
		focused = true,
	}
	cfg_res := re.configure(&s.p, vp, style)
	if cfg_res.err != .None {
		fmt.eprintf("re.configure failed: %v\n", cfg_res.err)
		return false
	}

	s.target = 0
	s.toggled = false
	s.last_op = "init"
	s.last_arg = 0
	s.last_err = "None"
	re.set_long_config(&s.p, base_long_config(0))
	s.prior, s.prior_rows_ptr, s.prior_text_ptr = read_live_receipt(&s.p)
	s.ptr_preserved = true
	return true
}

apply_step :: proc(s: ^State, act: Action) -> bool {
	NS.scoped_autoreleasepool()
	// Capture prior receipt and borrowed-plan pointers BEFORE executing the step.
	s.prior, s.prior_rows_ptr, s.prior_text_ptr = read_live_receipt(&s.p)
	s.last_op = act.op
	s.last_arg = act.arg
	s.last_err = "None"
	s.ptr_preserved = true

	switch act.op {
	case "edit":
		// Toggle final 3-byte scalar between U+2014 and U+65E5.
		sel_res := re.dispatch(&s.p, re.Event{kind = .Select, target = rc.Optional_Range{true, rc.UTF16_Range{5, 6}}})
		if sel_res.err != .None {
			fmt.eprintf("edit select failed: %v\n", sel_res.err)
			return false
		}
		repl := ALT_CHAR if !s.toggled else DASH_CHAR
		ins_res := re.dispatch(&s.p, re.Event{kind = .Insert, text = repl})
		if ins_res.err != .None {
			fmt.eprintf("edit insert failed: %v\n", ins_res.err)
			return false
		}
		s.toggled = !s.toggled
		_, rptr, tptr := read_live_receipt(&s.p)
		s.ptr_preserved = rptr == s.prior_rows_ptr && tptr == s.prior_text_ptr
		return true

	case "scroll":
		if act.arg < 0 || act.arg > 2 {
			fmt.eprintf("invalid scroll target %d\n", act.arg)
			return false
		}
		changed := act.arg != s.target
		s.target = act.arg
		re.set_long_config(&s.p, base_long_config(s.target))
		if changed {
			inv := re.dispatch(&s.p, re.Event{kind = .Invalidate})
			if inv.err != .None {
				fmt.eprintf("scroll invalidate failed: %v\n", inv.err)
				return false
			}
		}
		_, rptr, tptr := read_live_receipt(&s.p)
		s.ptr_preserved = rptr == s.prior_rows_ptr && tptr == s.prior_text_ptr
		return true

	case "build":
		// Force a fresh build even on warm input (design-review Note 7) so
		// injected Native (1) and Out_Of_Memory (2) exercise real staging rollback.
		inv := re.dispatch(&s.p, re.Event{kind = .Invalidate})
		if inv.err != .None {
			fmt.eprintf("build invalidate failed: %v\n", inv.err)
			return false
		}
		switch act.arg {
		case 0:
			re.set_long_config(&s.p, base_long_config(s.target, .None))
			s.fa.armed = false
			err := re.layout(&s.p)
			s.last_err = err_to_quint(err)
		case 1:
			re.set_long_config(&s.p, base_long_config(s.target, .Native_At_Request))
			s.fa.armed = false
			err := re.layout(&s.p)
			s.last_err = err_to_quint(err)
			re.set_long_config(&s.p, base_long_config(s.target, .None))
			_, rptr, tptr := read_live_receipt(&s.p)
			s.ptr_preserved = rptr == s.prior_rows_ptr && tptr == s.prior_text_ptr
		case 2:
			re.set_long_config(&s.p, base_long_config(s.target, .None))
			s.fa.armed = true
			err := re.layout(&s.p)
			s.fa.armed = false
			s.last_err = err_to_quint(err)
			_, rptr, tptr := read_live_receipt(&s.p)
			s.ptr_preserved = rptr == s.prior_rows_ptr && tptr == s.prior_text_ptr
		case:
			fmt.eprintf("unknown build arg %d\n", act.arg)
			return false
		}
		return true
	}
	fmt.eprintf("unknown action %q\n", act.op)
	return false
}

compare :: proc(s: ^State, e: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	ok := true
	st := re.state(&s.p)
	rec, _, _ := read_live_receipt(&s.p)

	ok = q.check_field(diffs, "op", e.op, s.last_op) && ok
	ok = q.check_field(diffs, "arg", e.arg, s.last_arg) && ok
	ok = q.check_field(diffs, "rev", e.rev, int(st.content.revision)) && ok
	ok = q.check_field(diffs, "target", e.target, s.target) && ok
	ok = q.check_field(diffs, "liveRev", e.live_rev, rec[0]) && ok
	ok = q.check_field(diffs, "livePage", e.live_page, rec[1]) && ok
	ok = q.check_field(diffs, "lo", e.lo, rec[2]) && ok
	ok = q.check_field(diffs, "hi", e.hi, rec[3]) && ok
	ok = q.check_field(diffs, "unitLo", e.unit_lo, rec[4]) && ok
	ok = q.check_field(diffs, "unitHi", e.unit_hi, rec[5]) && ok
	ok = q.check_field(diffs, "current", e.current, st.current) && ok
	ok = q.check_field(diffs, "error", e.error, s.last_err) && ok
	ok = q.check_list(diffs, "prior", e.prior, s.prior[:]) && ok
	ok = q.check_field(diffs, "ptr_preserved", true, s.ptr_preserved) && ok
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(s: ^State) {
	s.fa.armed = false
	if s.ready {
		_ = re.destroy(&s.p)
	}
	s^ = {}
}

run_main :: proc() -> int {
	driver := q.Driver(State, Expected, Action){
		name            = "long_text_ranges",
		decode_action   = decode_action,
		decode_expected = decode_expected,
		apply_init      = apply_init,
		apply_step      = apply_step,
		compare         = compare,
		action_name     = action_name,
		cleanup         = cleanup,
	}
	args := os.args
	if len(args) < 2 {
		fmt.eprintfln("usage: %s TRACE...", args[0])
		return 2
	}
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)

	suite := q.Suite(State, Expected, Action){driver = driver, traces = args[1:]}
	res := q.run_suite(suite, args[0])
	if len(track.allocation_map) > 0 || len(track.bad_free_array) > 0 {
		fmt.eprintfln("memory error: %d leaked allocations, %d bad frees", len(track.allocation_map), len(track.bad_free_array))
		for _, entry in track.allocation_map {
			fmt.eprintfln("  leak %d bytes at %v", entry.size, entry.location)
		}
		return 3
	}
	if res.failed > 0 {
		return 1
	}
	fmt.printfln("Replayed %d traces", res.passed)
	return 0
}

main :: proc() {
	os.exit(run_main())
}
