package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import d "../../odin/drawing"
import g "../../odin/drawing_input"

check :: proc(seed: int, row: string) {
	fields := strings.split(row, " ")
	defer delete(fields)
	v: [15]u64
	for field, i in fields {
		x, valid := strconv.parse_uint(field, 10)
		assert(valid)
		v[i] = u64(x)
	}
	assert(v[0] == u64(seed))
	doc: d.Canvas_Doc
	assert(d.canvas_init(&doc, 1, "描画") == .None)
	defer d.canvas_destroy(&doc)
	tools := [?]d.Draw_Tool{.Select,.Pen,.Rect,.Ellipse,.Line,.Arrow}
	zooms := [?]f32{0.5,1,2}
	doc.tool = tools[seed%6]
	doc.camera = {-3,2,zooms[seed/6%3]}
	_, err := d.add_shape(&doc, d.Rect{{-5,0},{32,35}}, {})
	assert(err == .None)
	c: g.Controller
	assert(g.init(&c, &doc, seed/18%2 == 0) == .None)
	defer g.destroy(&c)
	changes: u64
	send :: proc(ctrl: ^g.Controller, count: ^u64, cmd: g.Command) {
		r := g.dispatch(ctrl, cmd)
		assert(r.err == .None)
		if .Changed in r.events {count^ += 1}
	}
	send(&c, &changes, g.Set_Bounds{{true, {{8,16},{100,100}}}})
	send(&c, &changes, g.Down{.Left, {20,28}})
	id := g.state(&c).left
	mode := seed/36%4
	if mode > 0 {send(&c, &changes, g.Move{id,{25,31}})}
	if mode == 2 {send(&c, &changes, g.Move{id,{25,31}})}
	if mode == 3 {send(&c, &changes, g.Set_Editable{false})}
	ends := [?]d.Pt{{20,28},{20,33},{32,28},{25,31},{10,18},{40,56}}
	for _ in 0 ..< 2 {send(&c, &changes, g.Up{.Left,id,ends[seed/144]})}
	assert(changes == v[1] && g.state(&c).left == 0)
	assert(doc.selected_id.present == (v[2] != 0) && doc.selected_id.value == v[2])
	shapes := d.shapes(&doc)
	assert(len(shapes) == int(v[3]))
	if changes == 0 {assert(len(fields) == 4);return}
	s := shapes[1]
	assert(s.id == v[4] && s.fill.present == (v[5] != 0))
	if s.fill.present {assert(transmute(u32)s.fill.value[3] == u32(v[5]))}
	pair: [2]d.Pt
	pts := pair[:]
	switch k in s.kind {
	case d.Freehand: assert(doc.tool == .Pen); pts = k.points
	case d.Rect:     assert(doc.tool == .Rect); pair = {k.a,k.b}
	case d.Ellipse:  assert(doc.tool == .Ellipse); pair = {k.a,k.b}
	case d.Line:     assert(doc.tool == .Line); pair = {k.a,k.b}
	case d.Arrow:    assert(doc.tool == .Arrow); pair = {k.a,k.b}
	case nil: panic("missing tool output")
	case d.Text: panic("unexpected tool output")
	}
	assert(len(pts) == int(v[6]) && len(fields) == 7+2*len(pts))
	for p, i in pts {
		assert(transmute(u32)p.x == u32(v[7+2*i]))
		assert(transmute(u32)p.y == u32(v[8+2*i]))
	}
	send(&c, &changes, g.Toolbar{.Undo})
	assert(len(d.shapes(&doc)) == 1 && changes == 2)
	send(&c, &changes, g.Toolbar{.Redo})
	assert(len(d.shapes(&doc)) == 2 && d.shapes(&doc)[1].id == v[4] && changes == 3)
}

main :: proc() {
	assert(len(os.args) == 2)
	data, err := os.read_entire_file(os.args[1], context.allocator)
	assert(err == nil)
	defer delete(data)
	rows := strings.split(string(data), "\n")
	defer delete(rows)
	assert(len(rows) == 865 && rows[864] == "")
	for row, seed in rows[:864] {check(seed, row)}
	fmt.println("Matched 864 Rust gestures including read-only, cancellation, duplicate releases and selection")
}
