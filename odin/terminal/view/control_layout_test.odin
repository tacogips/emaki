#+test
#+build darwin
package terminal_view

import "core:fmt"
import "core:testing"
import ink "../../controls/inkcheck"
import NS "core:sys/darwin/Foundation"

@(test)
control_pixels :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	rig: Rig
	if !rig_open(t,&rig) do return
	defer rig_close(t,&rig)
	for scale in 1 ..= 2 {
		for width in ([2]f64{300,900}) {
			shot, ok := render(t,&rig,width,220,f64(scale))
			if !ok do return
			img := ink.Image{shot.px,shot.w,shot.h,shot.w*4,true}
			x,y,w,h := button_rect(width,rig.v.button_w)
			box := ink.bounds({x,y,w,h},scale)
			button := ink.Row{window="terminal",control=HOP_BUTTON_LABEL,scale=scale,box=box,
				found=ink.measure(img,box,ink.rgb(ACCENT),ink.rgb(HOP_FG)),pad=4*scale}
			left := ink.bounds({PAD,0,x-PAD-8,HEADER_H},scale)
			mode_box := mode_background(img,left)
			if !testing.expect(t,mode_box[2]>mode_box[0],"painted mode badge") do return
			hint_box := [4]int{mode_box[2]+8*scale,left[1],left[2],left[3]}
			rows := [?]ink.Row{
				button,
				{window="terminal",control="mode",scale=scale,box=mode_box,found=ink.measure(img,mode_box,ink.rgb(ACCENT),ink.rgb(BG)),align=.Start},
				{window="terminal",control="hint",scale=scale,box=hint_box,found=ink.measure(img,hint_box,ink.rgb(HEADER_BG),ink.rgb(MUTED)),align=.Start},
			}
			path: [4096]u8
			if dir := ink.picture_dir(path[:]); len(dir) > 0 {
				testing.expect(t,ink.report(dir,fmt.tprintf("terminal-%d-%dx",int(width),scale),img,rows[:]))
			}
			for row in rows {
				pass, why := ink.verdict(row)
				testing.expectf(t,pass,"%s: %s %v",row.control,why,ink.rests(row))
			}
		}
	}
}

// Find the painted badge via its exact fill color. The hint is a different color
// and can be brighter than the header in the same channel as the badge.
@(private)
mode_background :: proc(img: ink.Image, bounds: [4]int) -> [4]int {
	edges := [4]int{bounds[2],bounds[3],0,0}
	color := ink.rgb(ACCENT)
	for y in bounds[1] ..< bounds[3] {
		for x in bounds[0] ..< bounds[2] {
			i := y*img.stride+x*4
			pixel := [3]u8{img.pixels[i],img.pixels[i+1],img.pixels[i+2]}
			if pixel != color do continue
			edges = {min(edges[0],x),min(edges[1],y),max(edges[2],x+1),max(edges[3],y+1)}
		}
	}
	return edges
}
