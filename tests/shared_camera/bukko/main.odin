package main

import replay ".."
import dg "app:vendor/emaki/odin/diagram"
import bk "app:odin/canvas_window"

step :: proc(s:^replay.State, cursor:[2]f64, request:int) -> ([2]f64,bool) {
	camera := dg.camera_make(dg.fp100(s.pan.x),dg.fp100(s.pan.y),u32(s.ticks*100))
	z,scaled := bk.scale_zoom(camera.zoom,f64(request)*100/f64(camera.zoom))
	next,valid := bk.zoom_at_checked(camera,cursor.x,cursor.y,z)
	if !scaled || !valid || next.zoom%100 != 0 {return {},false}
	s^ = {{f64(next.pan_x)/100,f64(next.pan_y)/100},int(next.zoom/100)}
	x,y,_,ok := bk.drag_target({80,100,180,160},{90,110},cursor,z)
	return {x,y},ok
}

main :: proc() {
	replay.run("Bukko",{{-13,29},200},{"bx","by","bz"},step)
}
