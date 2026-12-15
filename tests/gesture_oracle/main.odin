package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import g "../../odin/strip_gesture"

number :: proc(s: string) -> f32 {
	n, ok := strconv.parse_f32(s)
	assert(ok)
	return n
}

main :: proc() {
	assert(len(os.args) == 3)
	check_placement(os.args[2])
	data, err := os.read_entire_file(os.args[1], context.allocator)
	assert(err == nil)
	defer delete(data)
	rows := strings.split(string(data), "\n")
	defer delete(rows)
	events := [g.Outcome_Kind]string{
		.Pass = "pass", .Claim = "claim", .Set_Visual = "visual",
		.Replay_Click = "replay", .Drop_Click = "drop", .Start_Glide = "glide",
		.Commit_Snap = "snap", .Settle = "settle", .None = "none",
	}
	phases := [g.Phase]string{.Idle = "Idle", .Pending = "Pending", .Panning = "Panning", .Gliding = "Gliding"}
	pan: g.Drag_Pan
	cases, steps := 0, 0
	max_delta: f32
	for line in rows {
		if line == "" {continue}
		f := strings.split(line, " ")
		defer delete(f)
		assert(len(f) == 11)
		axis := g.Pan_Axis{cam_now = number(f[2]), scale = number(f[3])/2, max = 500}
		pos := g.Pos{x = number(f[5])}
		t := number(f[6]) / 1000
		out: g.Outcome
		switch f[4] {
		case "begin":
			assert(g.drag_phase(&pan) == .Idle && f[1] == "0")
			g.drag_init(&pan, 4)
			out = g.begin(&pan, {button = .Right}, pos)
			cases += 1
		case "move": out = g.move_to(&pan, pos, t, axis)
		case "wrong", "invalid", "free", "snap":
			button: g.Pan_Button = f[4] == "wrong" ? .Left : .Right
			mode: g.Pan_Release = f[4] == "snap" ? .Snap_To_Column : .Free
			out = g.release(&pan, button, pos, t, axis, mode, false, f[4] != "invalid")
		case "step": out = g.step_glide(&pan, t)
		case "cancel": out = g.cancel(&pan)
		case "wheel":
			x, ok := g.abandon_glide_for_wheel(&pan)
			out = {kind = ok ? .Settle : .None, value = x}
		case: panic("unknown Rust action")
		}
		phase := g.drag_phase(&pan)
		trigger := g.drag_trigger_button(&pan)
		delta := abs(out.value - number(f[10]))
		if trigger != nil {
			assert(trigger.(g.Pan_Button) == .Right)
		}
		if phases[phase] != f[7] || (trigger != nil) != (f[8] == "1") ||
		   events[out.kind] != f[9] || !(delta <= 0.001) {
			fmt.eprintfln("Rust row %s, Odin phase %v trigger %v outcome %v", line, phase, trigger, out)
			os.exit(1)
		}
		max_delta = max(max_delta, delta)
		steps += 1
	}
	assert(cases == 384 && steps == 7232 && g.drag_phase(&pan) == .Idle)
	fmt.printfln("Matched %d gestures, %d transitions, largest position difference %.7f", cases, steps, max_delta)
}

check_placement :: proc(path: string) {
	data, err := os.read_entire_file(path, context.allocator)
	assert(err == nil)
	defer delete(data)
	rows := strings.split(string(data), "\n")
	defer delete(rows)
	rects := [?]g.Pane_Rect{{0, {0,0,100,50}}, {max(u64), {80,0,100,50}}}
	total, valid_count := 0, 0
	for row in rows {
		if row == "" {continue}
		f := strings.split(row, " ")
		defer delete(f)
		assert(len(f) == 7)
		a := g.Pos{number(f[0]), number(f[1])}
		b := g.Pos{number(f[2]), number(f[3])}
		mask := int(number(f[4]))
		press := g.Placement_Snapshot{
			mode = g.mode_normal(), camera = 10, viewport = {180,50},
			layout_epoch = 1, animating = mask & 1 != 0,
		}
		if id, ok := g.pane_at(a, rects[:]); ok {press.target = id}
		now := press
		now.target = nil
		if id, ok := g.pane_at(b, rects[:]); ok {now.target = id}
		if mask & 2 != 0 {now.mode = g.mode_overview(45)}
		if mask & 4 != 0 {now.camera += 1}
		if mask & 8 != 0 {now.layout_epoch += 1}
		if mask & 16 != 0 {now.origin.x += 1}
		if mask & 32 != 0 {now.viewport.h += 1}
		moved := g.placement_moved_step(mask & 64 != 0, press, now, mask & 128 != 0, false, false)
		valid := g.click_still_valid(press, now, moved, a, b, rects[:])
		if moved != (f[5] == "1") || valid != (f[6] == "1") {
			fmt.eprintfln("Unexpected movement or click validity for Rust row %s", row)
			os.exit(1)
		}
		if valid {valid_count += 1}
		total += 1
	}
	assert(total == 16384 && valid_count == 13)
	fmt.printfln("Matched %d Rust placement decisions including %d replays", total, valid_count)
}
