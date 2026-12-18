#+test
package document_host

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:testing"

// Compares the production helpers with the vectors printed by proofs/Oracle.lean. check.py sets
// DOCUMENT_HOST_VECTORS. Without it the test fails; the gate also requires the "compared"
// marker with nonzero counts.

parse_u64s :: proc(fields: []string, out: []u64) -> bool {
	if len(fields) != len(out) {
		return false
	}
	for f, i in fields {
		n, ok := strconv.parse_u64(f)
		if !ok {
			return false
		}
		out[i] = n
	}
	return true
}

// The count oracle deliberately excludes an initial zero. Check that boundary
// separately, and check that a later zero participates in a real key sequence.
@(test)
vim_count_zero_boundary_and_consumption :: proc(t: ^testing.T) {
	initial := vim_step(Vim_State{}, '0', false)
	testing.expect_value(t, initial.action, Vim_Action.Move)
	testing.expect_value(t, initial.motion, Motion.Line_Start)
	testing.expect_value(t, initial.count, u32(1))
	testing.expect_value(t, initial.state.count, u32(0))

	first := vim_step(Vim_State{}, '1', false)
	testing.expect_value(t, first.action, Vim_Action.Consumed)
	testing.expect_value(t, first.state.count, u32(1))
	second := vim_step(first.state, '0', false)
	testing.expect_value(t, second.action, Vim_Action.Consumed)
	testing.expect_value(t, second.state.count, u32(10))
	move := vim_step(second.state, 'l', false)
	testing.expect_value(t, move.action, Vim_Action.Move)
	testing.expect_value(t, move.motion, Motion.Right)
	testing.expect_value(t, move.count, u32(10))
	testing.expect_value(t, move.state.count, u32(0))

	again := vim_step(move.state, '0', false)
	testing.expect_value(t, again.action, Vim_Action.Move)
	testing.expect_value(t, again.motion, Motion.Line_Start)
	testing.expect_value(t, again.count, u32(1))

	// The count cap absorbs further digits instead of wrapping past it.
	capped := vim_step(Vim_State{count = 1000}, '9', false)
	testing.expect_value(t, capped.state.count, u32(10000))
	capped = vim_step(capped.state, '9', false)
	testing.expect(t, capped.state.count == u32(10000), "cap absorbs another digit")
	capped = vim_step(capped.state, '0', false)
	testing.expect(t, capped.state.count == u32(10000), "cap absorbs a zero digit")

	// Ctrl clears any pending state; only Ctrl-R is denied, other ctrl keys are consumed.
	ctrl_l := vim_step(Vim_State{phase = .Pending_G, count = 7}, 'l', true)
	testing.expect(t, ctrl_l.action == .Consumed && ctrl_l.state == Vim_State{}, "ctrl+l consumed, state cleared")
	ctrl_r := vim_step(Vim_State{phase = .Reject_Motion, digits = true}, 'r', true)
	testing.expect(t, ctrl_r.action == .Denied && ctrl_r.state == Vim_State{}, "ctrl+r denied even mid-operator")

	// Pending_G keeps the count, gg moves once to the document start, and any
	// other key (even an edit key) is consumed with the state cleared.
	pg := vim_step(Vim_State{count = 5}, 'g', false)
	testing.expect(t, pg.action == .Consumed && pg.state.phase == .Pending_G && pg.state.count == 5)
	gg := vim_step(pg.state, 'g', false)
	testing.expect(t, gg.action == .Move && gg.motion == .Doc_Start && gg.count == 1 && gg.state == Vim_State{})
	miss := vim_step(pg.state, 'x', false)
	testing.expect(t, miss.action == .Consumed && miss.state == Vim_State{}, "Pending_G miss is consumed, not denied")

	// Entering Reject_Motion drops the count; digits keep it pending, a zero
	// after digits preserves the whole state, and a plain motion clears it.
	rm := vim_step(Vim_State{count = 5}, 'd', false)
	testing.expect(t, rm.action == .Denied && rm.state.phase == .Reject_Motion && rm.state.count == 0 && !rm.state.digits)
	digit := vim_step(rm.state, '2', false)
	testing.expect(t, digit.action == .Denied && digit.state.phase == .Reject_Motion && digit.state.digits)
	zero := vim_step(digit.state, '0', false)
	testing.expect(t, zero.action == .Denied && zero.state == digit.state, "0 after digits keeps Reject_Motion")
	plain := vim_step(rm.state, 'w', false)
	testing.expect(t, plain.action == .Denied && plain.state == Vim_State{})
	arg := vim_step(rm.state, 'f', false)
	testing.expect(t, arg.action == .Denied && arg.state.phase == .Reject_Argument)
	after_arg := vim_step(arg.state, 'l', false)
	testing.expect(t, after_arg.action == .Denied && after_arg.state == Vim_State{}, "motion after f is denied, not performed")
	g_reject := vim_step(rm.state, 'g', false)
	testing.expect(t, g_reject.action == .Denied && g_reject.state.phase == .Reject_G)
	after_g := vim_step(g_reject.state, '9', false)
	testing.expect(t, after_g.action == .Denied && after_g.state == Vim_State{}, "digit after dg is denied, not a count")

	// Finishing motions ignore a pending count; unbound keys consume and clear.
	dollar := vim_step(Vim_State{count = 5}, '$', false)
	testing.expect(t, dollar.action == .Move && dollar.motion == .Line_End && dollar.count == 1)
	gee := vim_step(Vim_State{count = 5}, 'G', false)
	testing.expect(t, gee.action == .Move && gee.motion == .Doc_End && gee.count == 1)
	unbound := vim_step(Vim_State{count = 5}, 'z', false)
	testing.expect(t, unbound.action == .Consumed && unbound.state == Vim_State{})
	edit := vim_step(Vim_State{count = 5}, 'x', false)
	testing.expect(t, edit.action == .Denied && edit.state == Vim_State{})
}

@(test)
lean_vectors_match_production_helpers :: proc(t: ^testing.T) {
	path := os.get_env("DOCUMENT_HOST_VECTORS", context.temp_allocator)
	defer free_all(context.temp_allocator)
	if len(path) == 0 {
		testing.fail_now(t, "DOCUMENT_HOST_VECTORS is not set; run through check.py")
	}
	data, err := os.read_entire_file_from_path(path, context.allocator)
	if err != nil {
		testing.fail_now(t, "cannot read vectors")
	}
	defer delete(data)

	// The fixed text whose prefix units are [0,1,2,4,5,6,8].
	idx, ierr := index16_build("ab😀cd😀")
	testing.expect_value(t, ierr, Error.None)
	defer index16_destroy(&idx)

	n_checked, n_fit, n_stack, n_floor, n_count, n_admission, n_window, n_inter, n_stop, bad: int
	text := string(data)
	for line in strings.split_lines_iterator(&text) {
		if len(line) == 0 {
			continue
		}
		fields := strings.fields(line, context.temp_allocator)
		if len(fields) == 0 {
			bad += 1
			continue
		}
		switch fields[0] {
		case "checked":
			v: [5]u64
			if !parse_u64s(fields[1:], v[:]) {
				bad += 1
				continue
			}
			end, ok := checked_end(v[0], v[1], v[2])
			got := [2]u64{ok ? 1 : 0, end}
			if got != ([2]u64{v[3], v[4]}) {
				bad += 1
				fmt.eprintln("checked mismatch:", line)
			}
			n_checked += 1
		case "fit":
			v: [7]u64
			if !parse_u64s(fields[1:], v[:]) {
				bad += 1
				continue
			}
			fw, fh, ok := fit_slot(i64(v[0]), i64(v[1]), i64(v[2]), v[3] == 1)
			got := [3]u64{ok ? 1 : 0, u64(fw), u64(fh)}
			if got != ([3]u64{v[4], v[5], v[6]}) {
				bad += 1
				fmt.eprintln("fit mismatch:", line)
			}
			n_fit += 1
		case "stack":
			v: [5]u64
			if !parse_u64s(fields[1:], v[:]) {
				bad += 1
				continue
			}
			sum, ok := stack_step(i64(v[0]), i64(v[1]))
			got := [2]u64{ok ? 1 : 0, u64(sum)}
			if got != ([2]u64{v[3], v[4]}) {
				bad += 1
				fmt.eprintln("stack mismatch:", line)
			}
			n_stack += 1
		case "floor":
			v: [2]u64
			if !parse_u64s(fields[1:], v[:]) {
				bad += 1
				continue
			}
			if u64(floor_prefix(idx, v[0])) != v[1] {
				bad += 1
				fmt.eprintln("floor mismatch:", line)
			}
			n_floor += 1
		case "count":
			v: [3]u64
			if !parse_u64s(fields[1:], v[:]) || v[0] > COUNT_MAX || v[1] > 9 || (v[0] == 0 && v[1] == 0) {
				bad += 1
				continue
			}
			step := vim_step(Vim_State{count = u32(v[0])}, '0' + rune(v[1]), false)
			if step.action != .Consumed || u64(step.state.count) != v[2] {
				bad += 1
				fmt.eprintln("count mismatch:", line)
			}
			n_count += 1
		case "admission":
			v: [4]u64
			if !parse_u64s(fields[1:], v[:]) || v[0] > 7 || v[2] > 1 || v[3] > 1 {
				bad += 1
				continue
			}
			current := Identity{1, 2, 3, 4, 5, 6}
			if v[0] == 7 {
				current.serial = 0
			}
			candidate := current
			switch v[0] {
			case 1: candidate.lifetime = 0
			case 2: candidate.source_epoch = 0
			case 3: candidate.generation = 0
			case 4: candidate.geometry = 0
			case 5: candidate.text_revision = 0
			case 6: candidate.serial = 0
			}
			if admit(current, candidate, v[1], v[2] == 1) != (v[3] == 1) {
				bad += 1
				fmt.eprintln("admission mismatch:", line)
			}
			n_admission += 1
		case "window":
			v: [4]u64
			if !parse_u64s(fields[1:], v[:]) {
				bad += 1
				continue
			}
			bands := [4]Band{{0, 10}, {10, 10}, {25, 10}, {40, 5}}
			f, l := row_window(bands[:], f64(i64(v[0]) - 1000), f64(i64(v[1]) - 1000))
			if u64(f) != v[2] || u64(l) != v[3] {
				bad += 1
				fmt.eprintln("window mismatch:", line)
			}
			n_window += 1
		case "inter":
			v: [13]u64
			if !parse_u64s(fields[1:], v[:]) {
				bad += 1
				continue
			}
			a := Box{i64(v[0]) - 1000, i64(v[1]) - 1000, i64(v[2]) - 1000, i64(v[3]) - 1000}
			b := Box{i64(v[4]) - 1000, i64(v[5]) - 1000, i64(v[6]) - 1000, i64(v[7]) - 1000}
			r, ok := visible_intersection(a, b)
			got := [5]u64{ok ? 1 : 0, u64(r.x0 + 1000), u64(r.y0 + 1000), u64(r.x1 + 1000), u64(r.y1 + 1000)}
			if !ok {
				got = [5]u64{0, 0, 0, 0, 0}
			}
			if got != ([5]u64{v[8], v[9], v[10], v[11], v[12]}) {
				bad += 1
				fmt.eprintln("inter mismatch:", line)
			}
			n_inter += 1
		case "stop":
			v: [2]u64
			if !parse_u64s(fields[1:], v[:]) {
				bad += 1
				continue
			}
			cases := [4][]Stop{
				{{byte = 10, x = 5, ordinal = 0}, {byte = 20, x = 3, ordinal = 1}, {byte = 15, x = 3, secondary = true, ordinal = 2}},
				{{byte = 10, x = 2, secondary = true, ordinal = 0}, {byte = 10, x = 2, ordinal = 5}, {byte = 10, x = 2, ordinal = 3}},
				{{byte = 5, x = 0, ordinal = 0}},
				{{byte = 1, x = 7, ordinal = 2}, {byte = 1, x = 7, ordinal = 1}, {byte = 0, x = 9, ordinal = 0}},
			}
			if v[0] >= u64(len(cases)) {
				bad += 1
				continue
			}
			wi, wok := choose_stop(cases[v[0]], 0)
			if !wok || u64(wi) != v[1] {
				bad += 1
				fmt.eprintln("stop mismatch:", line)
			}
			n_stop += 1
		case:
			bad += 1
		}
	}
	testing.expect_value(t, bad, 0)
	testing.expect(t, n_checked > 70 && n_fit > 200 && n_stack > 15 && n_floor == 13 && n_count == 27 && n_admission == 48 && n_window == 156 && n_inter == 8 && n_stop == 4)
	fmt.printfln(
		"document_host vectors: compared checked=%d fit=%d stack=%d floor=%d",
		n_checked,
		n_fit,
		n_stack,
		n_floor,
	)
	fmt.printfln("document_host vectors: compared count=%d admission=%d window=%d inter=%d stop=%d", n_count, n_admission, n_window, n_inter, n_stop)
}
