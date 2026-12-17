package main

import "core:encoding/json"
import "core:fmt"
import "core:os"
import dh ".."
import dv "../../document_view"

INTERACTION_BODY :: "a😀\nx\n日b"
interaction_vars := []string{
	"op", "focused", "dragging", "anchor", "caret", "goalX", "consumed",
	"denied", "changed", "redraw", "copies", "copyLo", "copyHi",
}

interaction_coverage: struct {
	traces, steps, retained, reversed, copies, denied, ignored: int,
}

Clipboard :: struct {
	calls, size: int,
	bytes: [len(INTERACTION_BODY)]u8,
}

write_clipboard :: proc(user: rawptr, text: string) -> bool {
	c := cast(^Clipboard)user
	if len(text) > len(c.bytes) { return false }
	c.calls += 1
	c.size = copy(c.bytes[:], transmute([]u8)text)
	return true
}

interaction_action :: proc(h: ^dh.Host, op: string) -> (dh.Result, bool) {
	switch op {
	case "focus", "blur": return dh.dispatch(h, dh.Focus(op == "focus")), true
	case "press": return dh.pointer(h, .Down, 28, 5), true
	case "drag": return dh.pointer(h, .Drag, 0, 5), true
	case "release": return dh.pointer(h, .Up, 8, 5), true
	case "edit": return dh.dispatch(h, dh.Edit_Kind.Insert), true
	case "copy": return dh.dispatch(h, dh.Key_Input{cmd=true, rune='c'}), true
	case "left", "extendLeft": return dh.dispatch(h, dh.Key_Input{special=.Left, shift=op == "extendLeft"}), true
	case "right", "extendRight": return dh.dispatch(h, dh.Key_Input{special=.Right, shift=op == "extendRight"}), true
	case "down": return dh.dispatch(h, dh.Key_Input{special=.Down}), true
	case "up": return dh.dispatch(h, dh.Key_Input{special=.Up}), true
	}
	return {}, false
}

replay_interaction :: proc(path: string, f: ^Failure) -> bool {
	data, err := os.read_entire_file(path, context.allocator)
	if err != nil { return fail(f, "READ", 0, "", path) }
	defer delete(data)
	value, parse_err := json.parse(data, .JSON, false, context.allocator)
	if parse_err != .None { return fail(f, "PARSE", 0, "", path) }
	defer json.destroy_value(value)
	root, ok := value.(json.Object)
	if !ok { return fail(f, "BAD_TRACE", 0, "", "expected object") }
	vars, vars_ok := root["vars"].(json.Array)
	states, states_ok := root["states"].(json.Array)
	if !vars_ok || !states_ok || len(states) < 2 || !valid_schema(vars, interaction_vars) {
		return fail(f, "BAD_TRACE", 0, "", "invalid interaction schema")
	}

	h: dh.Host
	clip: Clipboard
	if dh.host_init(&h, {sink={user=&clip, write=write_clipboard}}) != .None {
		return fail(f, "INIT", 0, "", "host")
	}
	defer dh.host_destroy(&h)
	a := []dh.Stop{{byte=0}, {byte=1,x=8}, {byte=5,x=28}}
	b := []dh.Stop{{byte=6}, {byte=7,x=8}}
	c := []dh.Stop{{byte=8}, {byte=11,x=16}, {byte=12,x=28}}
	rows := []dh.Row{{y=0,h=20,start=0,end=5,stops=a}, {y=20,h=20,start=6,end=7,stops=b}, {y=40,h=20,start=8,end=12,stops=c}}
	if dh.bind(&h, dv.Text_Source{text=INTERACTION_BODY}).err != .None ||
	   dh.configure(&h, {width=100,height=60,scale=1}) != .None || dh.install_rows(&h, rows) != .None {
		return fail(f, "INIT", 0, "", "fixture")
	}
	offsets := [?]int{0,1,5,6,7,8,11,12}
	for value_row, i in states {
		row, row_ok := value_row.(json.Object)
		if !row_ok { return fail(f, "DECODE", i, "", "invalid state") }
		for name in row {
			known := name == "#meta"
			for field in interaction_vars { known = known || name == field }
			if !known { return fail(f, "DECODE", i, "schema", "unexpected field") }
		}
		op, op_ok := row["op"].(json.String)
		if !op_ok || (i == 0) != (op == "init") { return fail(f, "DECODE", i, "op", "invalid init") }
		clip.size = 0
		result: dh.Result
		before, _ := dh.snapshot(&h)
		if i > 0 {
			accepted: bool
			result, accepted = interaction_action(&h, op)
			if !accepted { return fail(f, "ACTION_REJECTED", i, "op", "unknown operation") }
			interaction_coverage.steps += 1
		}
		s, valid := dh.snapshot(&h)
		body, bound := dh.text(&h)
		if !valid || !bound || body != INTERACTION_BODY || s.source_epoch != 1 {
			return fail(f, "HOST", i, "source", "unexpected mutation")
		}
		if result.err != (.Read_Only if result.read_only else dh.Error.None) {
			return fail(f, "HOST", i, "err", "unexpected error")
		}
		for item in ([?]struct{name:string, actual:bool}{
			{"focused",s.focused},{"dragging",s.dragging},{"consumed",result.consumed},
			{"denied",result.read_only},{"changed",result.selection_changed},{"redraw",result.redraw},
		}) {
			want, decoded := row[item.name].(json.Boolean)
			if !decoded { return fail(f, "DECODE", i, item.name, "not boolean") }
			if want != item.actual {
				return fail(f, "STATE_MISMATCH", i, item.name, fmt.aprintf("expected %v actual %v",want,item.actual))
			}
		}
		goal := s.preferred_x if s.has_preferred_x else 99
		for item in ([?]struct{name:string, actual:f64}{
			{"anchor",f64(s.selection.anchor)},{"caret",f64(s.selection.head)},
			{"goalX",goal},{"copies",f64(clip.calls)},
		}) {
			want, decoded := int_of(row[item.name])
			if !decoded { return fail(f, "DECODE", i, item.name, "not bigint") }
			if item.name == "anchor" || item.name == "caret" {
				if want >= len(offsets) { return fail(f, "DECODE", i, item.name, "invalid scalar") }
				want = offsets[want]
			}
			if f64(want) != item.actual {
				return fail(f, "STATE_MISMATCH", i, item.name, fmt.aprintf("expected %d actual %v",want,item.actual))
			}
		}
		lo, lo_ok := int_of(row["copyLo"])
		hi, hi_ok := int_of(row["copyHi"])
		if !lo_ok || !hi_ok || lo > hi || hi >= len(offsets) || (lo == hi && lo != 0) {
			return fail(f, "DECODE", i, "payload", "invalid copy bounds")
		}
		want_text := body[offsets[lo]:offsets[hi]]
		if result.copied != (hi > lo) || result.copied_bytes != len(want_text) || string(clip.bytes[:clip.size]) != want_text {
			return fail(f, "HOST", i, "payload", "clipboard bytes differ")
		}
		if (op == "up" || op == "down") && before.has_preferred_x && before.preferred_x == 28 && before.selection.head == 7 &&
		   (s.selection.head == 5 || s.selection.head == 12) { interaction_coverage.retained += 1 }
		if result.selection_changed && s.selection.head < s.selection.anchor { interaction_coverage.reversed += 1 }
		if result.copied { interaction_coverage.copies += 1 }
		if result.read_only { interaction_coverage.denied += 1 }
		if op == "release" && !result.consumed && !s.focused { interaction_coverage.ignored += 1 }
	}
	interaction_coverage.traces += 1
	return true
}
