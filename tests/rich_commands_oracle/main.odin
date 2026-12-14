package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import drawing "../../odin/drawing"
import rc "../../odin/rich_commands"
import rich "../../odin/rich"
import codec "../../odin/rich_codec"

number :: proc(s: string) -> uint {
	n, ok := strconv.parse_uint(s, 10)
	assert(ok)
	return uint(n)
}

apply :: proc(c: ^rc.Rich_Commands, op: uint, saved: ^codec.Encoded) -> (bool, rc.Error) {
	n := uint(len(rc.text(c)))
	switch op {
	case 0:
		rc.set_selection(c, {anchor=n, head=0})
	case 1: return rc.toggle_style(c, .Bold)
	case 2: return rc.toggle_style(c, .Italic)
	case 3: return rc.set_block_align(c, .Center)
	case 4:
		rc.set_selection(c, {anchor=n, head=n})
	case 5: return rc.insert_element(c, rich.Image{"絵.png", "図"})
	case 6: return rc.insert(c, "語🙂")
	case 7: return rc.replace_ime(c, {}, "に", .Mark, {true, {0,1}})
	case 8: return rc.replace_ime(c, {}, "日本", .Commit)
	case 9: return rc.undo(c)
	case 10: return rc.redo(c)
	case 11: return rc.insert(c, "\nA")
	case 12: return rc.load_json(c, codec.json(saved)).code == .None, .None
	case 13: return rc.toggle_style(c, .Underline)
	case 14: return rc.toggle_style(c, .Strike)
	case 15: return rc.replace_ime(c, {true, {0,1}}, "文", .Commit)
	case 16: rc.unmark_text(c)
	case 17:
		ok, err := rc.insert_element(c, rich.Canvas{42, "図"})
		assert(ok && err == .None)
		canvas: drawing.Canvas_Doc
		assert(drawing.canvas_init(&canvas, 42, "図") == .None)
		defer drawing.canvas_destroy(&canvas)
		return true, rc.append_canvas(c, &canvas)
	case 18: return rc.insert(c, "")
	case 19: return rc.replace_ime(c, {true, {4,5}}, "新", .Mark)
	case: panic("unknown command")
	}
	return true, .None
}

trial :: proc(rows: []string, id: int) {
	c: rc.Rich_Commands
	assert(rc.init(&c, "日本語🙂\n文") == .None)
	defer rc.destroy(&c)
	saved: codec.Encoded
	defer codec.encoded_destroy(&saved)
	for row, step in rows {
		fields := strings.split(row, "\t")
		defer delete(fields)
		assert(len(fields) == 12 && number(fields[0]) == uint(id) && number(fields[1]) == uint(step))
		applied, err := apply(&c, number(fields[2]), &saved)
		assert(err == .None)
		assert(rc.to_json(&c, &saved).code == .None)
		s := rc.selection(&c)
		m := rc.marked_text_range(&c)
		h := rc.history(&c)
		if applied != (fields[3] == "true") ||
		   s.anchor != number(fields[4]) || s.head != number(fields[5]) ||
		   m.present != (fields[6] == "true") ||
		   (m.present && (m.value.from != number(fields[7]) || m.value.to != number(fields[8]))) ||
		   uint(h.undo) != number(fields[9]) || uint(h.redo) != number(fields[10]) ||
		   codec.json(&saved) != fields[11] {
			fmt.eprintfln("Rust %s", row)
			fmt.eprintfln("Odin %v %v %v %v %s", applied, s, m, h, codec.json(&saved))
			panic("Rich edit divergence")
		}
	}
}

main :: proc() {
	data, err := os.read_entire_file(os.args[1], context.allocator)
	assert(err == nil)
	defer delete(data)
	rows := strings.split(string(data), "\n")
	defer delete(rows)
	assert(len(rows) == 4609 && rows[4608] == "")
	for i in 0..<64 {trial(rows[i*72:][:72], i)}
	fmt.println("Matched 4608 Rust rich edits, selections, marked ranges, history depths and JSON bytes")
}
