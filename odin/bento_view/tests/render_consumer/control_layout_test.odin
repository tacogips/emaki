#+test
#+build darwin
package render_consumer

import "core:fmt"
import "core:testing"
import bv "../.."
import bi "../../interaction"
import ink "../../../controls/inkcheck"
import NS "core:sys/darwin/Foundation"

@(test)
control_pixels :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	f: Fixture
	if !fixture_init(t,&f) do return
	defer fixture_destroy(&f)
	th := bi.theme_dark()
	items := [?]bv.Standalone{
		{kind=.Pill,rect={20,20,100,28},label="HELP"},
		{kind=.Badge,rect={20,60,100,28},label="日本語"},
		{kind=.Chip_Body,rect={20,100,100,28},label="Chip label"},
	}
	for scale in 1 ..= 2 {
		shot, ok := render(t,&f,scene(items[:],&th,BACKDROP_DARK),scale,BACKDROP_DARK)
		if !ok do return
		img := ink.Image{shot.px,shot.w,shot.h,shot.w*4,true}
		rows: [len(items)]ink.Row
		for item, i in items {
			r := item.rect
			inset := 3.0
			box := ink.bounds({f64(r.x)+inset,f64(r.y)+inset,f64(r.w)-2*inset,f64(r.h)-2*inset},scale)
			back_i := pixel(shot,f64(r.x+r.w)-10,f64(r.y+r.h/2),scale)
			back := [3]u8{u8(back_i[0]),u8(back_i[1]),u8(back_i[2])}
			fg := rgb8(th.text_secondary)
			target := [3]u8{u8(fg[0]),u8(fg[1]),u8(fg[2])}
			scan := box
			if item.kind == .Badge {
				// The shell has a rounded border. The label is inside its 7-point
				// side insets and a centered font line band.
				h := f64(bi.font_line_height(.Xs))
				scan = ink.bounds({f64(r.x)+5,f64(r.y)+(f64(r.h)-h)/2,f64(r.w)-10,h},scale)
			}
			rows[i] = {window="bento",control=item.label,scale=scale,box=box,
				found=ink.measure(img,scan,back,target),align=.Center if i==0 else .Start,pad=2*scale,capitals=i==0}
		}
		path: [4096]u8
		if dir := ink.picture_dir(path[:]); len(dir) > 0 {
			testing.expect(t,ink.report(dir,fmt.tprintf("bento-%dx",scale),img,rows[:]))
		}
		for row in rows {
			pass, why := ink.verdict(row)
			testing.expectf(t,pass,"%s: %s %v",row.control,why,ink.rests(row))
		}
	}
}
