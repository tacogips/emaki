#+test
package emaki_control_inkcheck

import "core:testing"

@(test)
centred_bar :: proc(t: ^testing.T) {
	for shift in 0 ..= 2 {
		pixels: [20*12*4]u8
		for y in 3 ..< 9 {
			for x in (7+shift) ..< (13+shift) do pixels[4*(y*20+x)] = 255
		}
		img := Image{pixels[:],20,12,80,false}
		box := [4]int{0,0,20,12}
		row := Row{box=box, found=measure(img,box,{0,0,0},{0,0,255}), pad=4, capitals=true}
		ok, _ := verdict(row)
		testing.expect_value(t, ok, shift == 0)
	}
}
