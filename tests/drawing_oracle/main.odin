package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import d "../../odin/drawing"

A :: d.Pt{13,-7}
B :: d.Pt{-9,12}

step :: proc(c: ^d.Canvas_Doc, op: u64) -> u64 {
	points: []d.Pt
	defer delete(points)
	kind: d.Shape_Kind
	switch op {
	case 0:
		points = make([]d.Pt, 3)
		points[0], points[1], points[2] = A, d.Pt{30,20}, B
		kind = d.Freehand{points}
	case 1: kind = d.Rect{A,B}
	case 2: kind = d.Ellipse{B,A}
	case 3: kind = d.Line{A,B}
	case 4: kind = d.Arrow{B,A}
	case 5: kind = d.Text{B,13,2,"見出し"}
	case 6:
		changed, err := d.delete_shape(c, 1)
		assert(err == .None)
		return 1 if changed else 0
	case 7:
		_, err := d.clear(c)
		assert(err == .None)
		return 0
	case 8: return 1 if d.undo(c) else 0
	case 9: return 1 if d.redo(c) else 0
	case: panic("invalid drawing operation")
	}
	id, err := d.add_shape(c, kind, {})
	assert(err == .None)
	return id
}

fp :: proc(v: u64) -> f32 {
	return transmute(f32)u32(v)
}

main :: proc() {
	assert(len(os.args) == 2)
	data, err := os.read_entire_file(os.args[1], context.allocator)
	assert(err == nil)
	defer delete(data)
	lines := strings.split(string(data), "\n")
	defer delete(lines)
	probes := [?]d.Pt{A, B, {0,0}, {30,20}, {4,14}, {31,21}}
	doc: d.Canvas_Doc
	steps, cameras := 0, 0
	for line in lines {
		if line == "" {continue}
		f := strings.split(line, ",")
		defer delete(f)
		v: [10]u64
		for str,i in f[1:] {
			num, ok := strconv.parse_uint(str, 10)
			assert(ok)
			v[i] = u64(num)
		}
		switch f[0] {
		case "H":
			assert(len(f) == 11 && int(v[0]) == steps%4)
			if v[0] == 0 {assert(d.canvas_init(&doc, 0, "図形") == .None)}
			assert(step(&doc, v[1]) == v[2])
			ids: u64
			for s in d.shapes(&doc) {ids = ids*10 + s.id}
			assert(ids == v[3])
			for pt,i in probes {
				h := d.hit_test(&doc, pt)
				assert(h.present == (v[i+4] != 0))
				if h.present {assert(h.value == v[i+4])}
			}
			if v[0] == 3 {d.canvas_destroy(&doc)}
			steps += 1
		case "C":
			assert(len(f) == 9)
			c := d.Canvas_Camera{9.5, -1.75, 1}
			assert(d.set_zoom(&c, fp(v[2])) == .None && c.zoom == fp(v[3]))
			pt := d.Pt{fp(v[0]),fp(v[1])}
			screen, ok1 := d.world_to_screen(c, pt)
			world, ok2 := d.screen_to_world(c, pt)
			assert(ok1 && screen == d.Pt{fp(v[4]),fp(v[5])})
			assert(ok2 && world == d.Pt{fp(v[6]),fp(v[7])})
			cameras += 1
		case: panic("invalid drawing case")
		}
	}
	assert(steps == 40_000 && cameras == 343)
	fmt.println("Matched Rust drawing history steps and camera projections", steps, cameras)
}
