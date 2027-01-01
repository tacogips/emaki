#+test
#+build darwin
package render_consumer

import "core:fmt"
import "core:testing"
import ci "../../interaction"
import ink "../../../controls/inkcheck"
import NS "core:sys/darwin/Foundation"

@(test)
control_pixels :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	for scale in 1 ..= 2 {
		f: Fixture
		if !fixture_init(t,&f,true,12) do return
		defer fixture_destroy(&f)
		s, _ := ci.chart_scene(&f.chart)
		if !testing.expect(t,len(s.columns) > 1) do return
		col := s.columns[1]
		x := f64(s.plot.x + col.slot_x + col.slot_width/2)
		y := f64(s.plot.y + s.plot.height*0.9)
		_ = ci.chart_dispatch(&f.chart,ci.Move{pos={x,y}})
		shot, ok := render(t,&f,f64(scale),true)
		if !ok do return
		s, _ = ci.chart_scene(&f.chart)
		if !testing.expect(t,len(s.legend) > 0 && s.tooltip.active) do return
		th := ci.chart_theme(&f.chart)
		img := ink.Image{shot.px,shot.w,shot.h,shot.w*4,true}
		legend := s.legend[0].rect
		inset := f64(ci.SWATCH+ci.LEGEND_SWATCH_GAP)
		lbox := ink.bounds({f64(legend.x)+inset,f64(legend.y),f64(legend.width)-inset,f64(legend.height)},scale)
		tip := s.tooltip.bounds
		padx, pady := f64(ci.TT_PAD_X),f64(ci.TT_PAD_Y)
		tbox := ink.bounds({f64(tip.x)+padx,f64(tip.y)+pady,f64(tip.width)-2*padx,f64(ci.LINE_HEIGHT)},scale)
		back := rgb8(DARK_BG)
		legend_fg := rgb8(th.legend_text)
		tip_bg, tip_fg := rgb8(th.tooltip_bg),rgb8(th.tooltip_text)
		rows := [?]ink.Row{
			{window="chart",control="legend",scale=scale,box=lbox,align=.Start,
				found=ink.measure(img,lbox,{u8(back[0]),u8(back[1]),u8(back[2])},{u8(legend_fg[0]),u8(legend_fg[1]),u8(legend_fg[2])})},
			{window="chart",control="tooltip header",scale=scale,box=tbox,align=.Start,
				found=ink.measure(img,tbox,{u8(tip_bg[0]),u8(tip_bg[1]),u8(tip_bg[2])},{u8(tip_fg[0]),u8(tip_fg[1]),u8(tip_fg[2])})},
		}
		path: [4096]u8
		if dir := ink.picture_dir(path[:]); len(dir)>0 {
			testing.expect(t,ink.report(dir,fmt.tprintf("chart-%dx",scale),img,rows[:]))
		}
		for row in rows {
			pass, why := ink.verdict(row)
			testing.expectf(t,pass,"%s: %s %v",row.control,why,ink.rests(row))
		}
	}
}
