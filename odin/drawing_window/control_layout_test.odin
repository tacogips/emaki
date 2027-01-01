#+test
#+build darwin
package emaki_drawing_window

import "core:fmt"
import "core:testing"
import gt "../../vendor/gekko/gputest"
import ink "../controls/inkcheck"

@(test)
control_widths :: proc(t: ^testing.T) {
	default := layout_compute(360, 430)
	testing.expect_value(t, layout_compute_widths(360,430,ctl_min_widths()), default)
	widths: [CTL_COUNT]f64
	for &w in widths do w = 90
	grown := layout_compute_widths(360,430,widths)
	testing.expect_value(t, grown.cells[Ctl.Select].w, 90)
	testing.expect(t, grown.cells[Ctl.Pen].x > default.cells[Ctl.Pen].x)
	testing.expect(t, grown.canvas.y > default.canvas.y)
}

@(test)
control_pixels :: proc(t: ^testing.T) {
	for scale in 1 ..= 2 {
		fx: gt.Fixture
		if !gpu_fixture(t, &fx) do return
		defer gpu_fixture_destroy(t, &fx)
		m := metrics_at(360,430,f64(scale),1)
		h, opened := gpu_open(t,&fx,m)
		if !opened do return
		defer host_free(h)
		shot, _, valid := render_offscreen(t,h,&fx,m,true)
		if !valid do return
		img := ink.Image{shot.px,shot.w,shot.h,shot.w*4,true}
		rows: [CTL_COUNT+1]ink.Row
		n := 0
		for ctl in Ctl {
			if !h.layout.visible[ctl] do continue
			r := h.layout.cells[ctl]
			box := ink.bounds({r.x,r.y,r.w,r.h},scale)
			sample := ((box[1]+1)*shot.w+box[0]+1)*4
			back := [3]u8{shot.px[sample],shot.px[sample+1],shot.px[sample+2]}
			text_color := COL_TEXT_OFF if back == ink.rgb(COL_DISABLED) else COL_TEXT
			found := ink.measure(img,box,back,ink.rgb(text_color))
			if ctl == .Cyan || ctl == .Green || ctl == .Red {
				c := swatch_rgba(ctl_swatch(ctl))
				chip := ink.measure(img,box,back,ink.rgb({c[0],c[1],c[2],1}))
				if chip.any && found.any {
					found.ink[0] = min(found.ink[0],chip.ink[0])
					found.ink[2] = max(found.ink[2],chip.ink[2])
				}
			}
			rows[n] = {window="drawing",control=ctl_label(ctl),scale=scale,box=box,found=found,pad=8*scale}
			n += 1
		}
		r := h.layout.status
		box := ink.bounds({r.x,r.y,r.w,r.h},scale)
		rows[n] = {window="drawing",control="status",scale=scale,box=box,found=ink.measure(img,box,ink.rgb(COL_BAR),ink.rgb(COL_TEXT)),align=.Start,pad=8*scale}
		n += 1
		testing.expect_value(t,n,CTL_COUNT+1)
		path: [4096]u8
		if dir := ink.picture_dir(path[:]); len(dir) > 0 {
			testing.expect(t,ink.report(dir,fmt.tprintf("drawing-%dx",scale),img,rows[:n]))
		}
		for row in rows[:n] {
			pass, why := ink.verdict(row)
			testing.expectf(t,pass,"%s: %s %v",row.control,why,ink.rests(row))
		}
	}
}
