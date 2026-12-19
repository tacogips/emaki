#+feature dynamic-literals
package main

import "core:fmt"
import "core:os"
import d ".."
import q "../../../vendor/raven/quint-odin"

State :: struct {
	b: d.Diagram_Camera,
	offset: [2]f64,
	ticks: i64,
}

start :: proc(s:^State, row:q.Row) -> bool {
	s^ = {{-1300,2900,20000},{13,-29},200}
	return true
}

zoom :: proc(s:^State, row:q.Row) -> bool {
	r,ok := q.integer(row["request"])
	x,xok := q.integer(row["sx"])
	y,yok := q.integer(row["sy"])
	if !ok || !xok || !yok || r < 0 || r > 400000 || x < -500 || x > 500 || y < -500 || y > 500 {return false}
	b,valid := d.camera_zoom_at_checked(s.b,{100*x,100*y},u32(clamp(r,25,300)*100))
	ticks := clamp(r,10,800)
	origin,good := d.camera_reanchor_f64(-s.offset,{f64(x),f64(y)},f64(s.ticks)/100,f64(ticks)/100)
	if !valid || !good {return false}
	s^ = {b,-origin,ticks}
	return true
}

matches :: proc(s:^State, row:q.Row) -> bool {
	bx,v1 := q.integer(row["bx"])
	by,v2 := q.integer(row["by"])
	bz,v3 := q.integer(row["bz"])
	nx,v4 := q.integer(row["nx"])
	ny,v5 := q.integer(row["ny"])
	nz,v6 := q.integer(row["nz"])
	return v1 && v2 && v3 && v4 && v5 && v6 &&
	       s.b.pan_x == bx && s.b.pan_y == by && i64(s.b.zoom) == 100*bz &&
	       abs(s.offset.x-f64(nx)/100) < 1e-8 && abs(s.offset.y-f64(ny)/100) < 1e-8 && s.ticks == nz
}

main :: proc() {
	if len(os.args) < 2 {os.exit(2)}
	model := q.Model(State){selector="op",matches=matches,actions={"init"=start,"zoom"=zoom}}
	defer delete(model.actions)
	for path in os.args[1:] {
		s: State
		defer free_all(context.temp_allocator)
		if !q.replay(model,&s,path) {os.exit(1)}
	}
	fmt.println("Replayed both camera conventions on",len(os.args)-1,"histories")
}
