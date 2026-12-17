package main

import cap "../rich_capture"
import re "../../odin/rich_editor"

render :: proc(p: ^re.Panel, scale: int) -> []u8 {
	return cap.render(p, {600,400}, {600*scale,400*scale})
}

compare_shift :: proc(first_bytes, second_bytes: []u8, scale: int) {
	count := 600*400*scale*scale
	assert(len(first_bytes) == count*4 && len(second_bytes) == count*4)
	first := cap.pixels_bgra(first_bytes)
	second := cap.pixels_bgra(second_bytes)
	width := 600*scale
	ink := 0
	for pixel, i in first {
		x, y := i%width, i/width
		if pixel != first[0] {
			assert(x >= 31*scale && x < 451*scale && y >= 47*scale && y < 277*scale)
			ink += 1
		}
		want := first[0]
		if x >= 40*scale && y >= 20*scale {want = first[i-(20*width+40)*scale]}
		assert(second[i] == want)
	}
	assert(ink > 50*scale*scale)
}
