package main

import replay ".."
import nd "app:odin/viewport"

step :: proc(s:^replay.State, cursor:[2]f64, request:int) -> ([2]f64,bool) {
	offset,ticks,ok := nd.zoom_to(s.pan,cursor,s.ticks,request)
	if !ok {return {},false}
	s^ = {offset,ticks}
	return nd.drag_origin({80,100},{90,110},cursor,ticks)
}

main :: proc() {
	replay.run("Nodetto",{{13,-29},200},{"nx","ny","nz"},step)
}
