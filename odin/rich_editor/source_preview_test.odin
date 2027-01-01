#+build darwin
#+test
package rich_editor

import "core:testing"
import "core:strings"
import rl "../rich_layout"
import rp "../rich_paint"

@(test)
source_previews_keep_byte_offsets :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t,&rig) {return}
	defer rig_destroy(t,&rig)
	for scale in ([2]f64{1,2}) {
		f: Fixture
		style,ok := test_style(t)
		if !ok {return}
		f.style,f.scale = style,scale
		Bindings :: struct {slots:[1]rl.Line_Preview,calls:int}
		slot: Bindings
		resolve := proc(user: rawptr, text: string) -> []rl.Line_Preview {
			b := (^Bindings)(user)
			b.calls += 1
			i := strings.index(text,"pic.png")
			if i < 0 {return nil}
			b.slots[0] = {at=uint(i),height=32}
			return b.slots[:]
		}
		body :: "前\n猫![a](pic.png)\n次"
		if !testing.expect_value(t,init_source(&f.p,body,style,previews={&slot,resolve}),Error.None) {return}
		defer fixture_destroy(t,&f)
		testing.expect_value(t,configure(&f.p,test_viewport(scale),style).err,Error.None)
		if !testing.expect_value(t,layout(&f.p),Error.None) {return}
		testing.expect_value(t,configure(&f.p,test_viewport(scale,width=280),style).err,Error.None)
		testing.expect_value(t,layout(&f.p),Error.None)
		testing.expect_value(t,slot.calls,1)
		v,current := view(&f.p)
		if !testing.expect(t,current && len(v.media)==1 && rl.line_count(v)==3) {return}
		testing.expect_value(t,v.text,body)
		testing.expect(t,rl.line_height(v, 1) == rl.line_height(v, 2)+32)
		box := v.media[0].rect
		base := window_origin(&f.p)
		at,hit := media_hit(&f.p,{base.x+f32(box.x)+2,base.y+f32(box.y)+2})
		testing.expect(t,hit && at == uint(len("前\n猫![a](")))
		log: Media_Log
		_,drawn := render_panel(t,&rig,&f,rp.Media_Provider{user=&log,draw=media_draw})
		testing.expect(t,drawn && log.calls == 1)

		// An edit before the preview must move its source anchor while keeping its hit box.
		before := edit_layout_count(&f.p)
		dispatch(&f.p,{kind=.Select,target={true,{0,0}}})
		dispatch(&f.p,{kind=.Insert,text="x"})
		if !testing.expect_value(t,layout(&f.p),Error.None) {return}
		testing.expect_value(t,edit_layout_count(&f.p),before+1)
		edited,current_edit := view(&f.p)
		if !testing.expect(t,current_edit && edited.text=="x"+body && len(edited.media)==1) {return}
		box,base = edited.media[0].rect,window_origin(&f.p)
		at,hit = media_hit(&f.p,{base.x+f32(box.x)+2,base.y+f32(box.y)+2})
		testing.expect(t,hit && at == uint(len("x前\n猫![a](")))
		dispatch(&f.p,key("z",{.Command}))
		if !testing.expect_value(t,layout(&f.p),Error.None) {return}
		dispatch(&f.p,key("a",{.Command}))
		dispatch(&f.p,{kind=.Insert,text="変更"})
		testing.expect_value(t,layout(&f.p),Error.None)
		new_view,_ := view(&f.p)
		testing.expect(t,len(new_view.media)==0 && new_view.text=="変更")
		dispatch(&f.p,key("z",{.Command}))
		testing.expect_value(t,layout(&f.p),Error.None)
		restored,_ := view(&f.p)
		testing.expect(t,len(restored.media)==1 && restored.text==body)
	}
}
