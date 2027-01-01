#+build darwin
#+test
package document_host_native

import "core:testing"
import "core:fmt"
import ink "../../controls/inkcheck"
import NS "core:sys/darwin/Foundation"
import dh ".."
import dv "../../document_view"
import gt "../../../vendor/gekko/gputest"
import text "../../../vendor/gekko/text"

@(test)
ink_pixels :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	h: dh.Host
	if !testing.expect_value(t, dh.host_init(&h), dh.Error.None) {return}
	defer dh.host_destroy(&h)
	if !testing.expect_value(t, dh.bind(&h, dv.Text_Source{text = "White letters on black"}).err, dh.Error.None) {return}
	fixture: gt.Fixture
	if !testing.expect_value(t, gt.init(&fixture), gt.Status.Ok) {return}
	defer testing.expect_value(t, gt.destroy(&fixture), gt.Status.Ok)
	painter: text.Painter
	if !testing.expect_value(t, text.painter_init(&painter, gt.renderer(&fixture)), text.Error.None) {return}
	defer text.painter_destroy(&painter)
	s: Surface
	if !testing.expect_value(t, surface_init(&s, &h), Error.None) {return}
	defer surface_destroy(&s)
	testing.expect_value(t, surface_attach(&s, gt.renderer(&fixture), &painter), Error.None)
	testing.expect_value(t, surface_resize(&s, 240, 120, 1), Error.None)
	rec: Frame_Rec
	if _, err := surface_prepare_published(&s); !testing.expect_value(t, err, Error.None) {return}
	plain, ok := frame_shot(t, &fixture, &s, &rec, {240, 120}, {})
	if !ok {return}
	testing.expect_value(t, surface_set_ink(&s, DEFAULT_INK), Error.None)
	if _, err := surface_prepare_published(&s); !testing.expect_value(t, err, Error.None) {return}
	defaults, ok2 := frame_shot(t, &fixture, &s, &rec, {240, 120}, {})
	if !ok2 {return}
	same := len(plain.px) == len(defaults.px)
	for b, i in defaults.px {same = same && b == plain.px[i]}
	testing.expect(t, same, "default ink preserves the pixels")

	dark := DEFAULT_INK
	dark.text, dark.background, dark.caret = {1, 1, 1, 1}, {0, 0, 0, 1}, {}
	start, _ := dh.scroll_top(&h)
	testing.expect_value(t, surface_set_ink(&s, dark), Error.None)
	if _, err := surface_prepare_published(&s); !testing.expect_value(t, err, Error.None) {return}
	img, drawn := frame_shot(t, &fixture, &s, &rec, {240, 120}, {}, clear = {0, 0, 0, 1})
	if !drawn {return}
	testing.expect(t, pixel_is(img, 239, 119, {0, 0, 0}))
	white := 0
	for i := 0; i + 3 < len(img.px); i += 4 {
		if img.px[i] > 220 && img.px[i+1] > 220 && img.px[i+2] > 220 {white += 1}
	}
	testing.expect(t, white > 0, "white text painted over the clear")
	top, _ := dh.scroll_top(&h)
	testing.expect_value(t, top, start)
	before, _ := surface_stats(&s)
	dark.selection = {1, 0, 0, 0.3}
	testing.expect_value(t, surface_set_ink(&s, dark), Error.None)
	if _, err := surface_prepare_published(&s); !testing.expect_value(t, err, Error.None) {return}
	after, _ := surface_stats(&s)
	testing.expect_value(t, after.shaped_lines, before.shaped_lines)

	// Identical label and scale, different action ink. The old sprite stays cached.
	s.action_label = "Share"
	testing.expect_value(t, dh.set_selection16(&h, {0, 5}, false).err, dh.Error.None)
	dark.action_text, dark.action_fill = {1, 0, 0, 1}, {0, 0, 0, 1}
	testing.expect_value(t, surface_set_ink(&s, dark), Error.None)
	if _, err := surface_prepare_published(&s); !testing.expect_value(t, err, Error.None) {return}
	first, first_ok := frame_shot(t, &fixture, &s, &rec, {240, 120}, {}, clear = {0, 0, 0, 1})
	if !testing.expect(t, first_ok && s.action_rect.width > 0) {return}
	r := s.action_rect
	x0, y0, x1, y1 := int(r.x), int(r.y), int(r.x + r.width), int(r.y + r.height)
	red_label := 0
	for y in y0 ..< y1 {
		for x in x0 ..< x1 {
			i := (y * first.w + x) * 4
			if first.px[i] > 150 && first.px[i+1] < 30 {red_label += 1}
		}
	}
	testing.expect(t, red_label > 0)
	dark.action_text = {0, 1, 0, 1}
	testing.expect_value(t, surface_set_ink(&s, dark), Error.None)
	if _, err := surface_prepare_published(&s); !testing.expect_value(t, err, Error.None) {return}
	second, second_ok := frame_shot(t, &fixture, &s, &rec, {240, 120}, {}, clear = {0, 0, 0, 1})
	if !second_ok {return}
		green := 0
	for y in y0 ..< y1 {
		for x in x0 ..< x1 {
			i := (y * second.w + x) * 4
			if second.px[i+1] > 150 && second.px[i] < 30 {green += 1}
		}
	}
	testing.expect(t, green > 0, "action label uses the new colour")
}

@(test)
action_pixels :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	h: dh.Host
	if !testing.expect_value(t,dh.host_init(&h),dh.Error.None) do return
	defer dh.host_destroy(&h)
	if !testing.expect_value(t,dh.bind(&h,dv.Text_Source{text="Sample for selection"}).err,dh.Error.None) do return
	fixture: gt.Fixture
	if !testing.expect_value(t,gt.init(&fixture),gt.Status.Ok) do return
	defer testing.expect_value(t,gt.destroy(&fixture),gt.Status.Ok)
	painter: text.Painter
	if !testing.expect_value(t,text.painter_init(&painter,gt.renderer(&fixture)),text.Error.None) do return
	defer text.painter_destroy(&painter)
	s: Surface
	if !testing.expect_value(t,surface_init(&s,&h),Error.None) do return
	defer surface_destroy(&s)
	if !testing.expect_value(t,surface_attach(&s,gt.renderer(&fixture),&painter),Error.None) do return
	theme := DEFAULT_INK
	theme.action_text, theme.action_fill = {1,1,1,1}, {0,0,0,1}
	if !testing.expect_value(t,surface_set_ink(&s,theme),Error.None) do return
	for scale in 1 ..= 2 {
		testing.expect_value(t,surface_resize(&s,240,120,f32(scale)),Error.None)
		for label, i in ([2]string{"HELP","日本語"}) {
			s.action_label = label
			testing.expect_value(t,dh.set_selection16(&h,{0,5},false).err,dh.Error.None)
			if _, err := surface_prepare_published(&s); !testing.expect_value(t,err,Error.None) do return
			rec: Frame_Rec
			shot, ok := frame_shot(t,&fixture,&s,&rec,{240,120},{},scale)
			if !ok do return
			img := ink.Image{shot.px,shot.w,shot.h,shot.w*4,true}
			r := s.action_rect
			box := ink.bounds({r.x,r.y,r.width,r.height},scale)
			row := [?]ink.Row{{window="document",control=label,scale=scale,box=box,pad=8*scale,
				found=ink.measure(img,box,{0,0,0},{255,255,255}),capitals=i==0}}
			path: [4096]u8
			if dir := ink.picture_dir(path[:]); len(dir) > 0 {
				testing.expect(t,ink.report(dir,fmt.tprintf("document-action-%d-%dx",i,scale),img,row[:]))
			}
			pass, why := ink.verdict(row[0])
			testing.expectf(t,pass,"%s: %s %v",label,why,ink.rests(row[0]))
		}
	}
}
