#+test
#+build darwin
package emaki_strip_window

import "core:mem"
import "core:strings"
import "core:testing"
import controls "../controls"
import paths "../../vendor/gekko/paths"

@(test)
label_cases :: proc(t: ^testing.T) {
	fake: Fake
	cache: Text_Cache
	if !testing.expect(t,tc_init(&cache,fake_env(&fake).text,1,4096,context.allocator)) do return
	defer tc_destroy(&cache)
	list: Draw_List
	draw_list_init(&list)
	defer draw_list_destroy(&list)
	r := Rect{0,0,110,24}
	c := Canvas{list=&list,cache=&cache,clip=r,viewport=r,target=paths.Target{logical={110,24},pixels={220,48}}}
	rgba := [4]f32{1,1,1,1}
	spec := controls.Spec{pad=8}
	mark := canvas_mark(&c)
	_, ok := canvas_label(&c,"Long label 日本語 with no room",r,spec,12,rgba)
	if !testing.expect(t,ok && len(list.pins)==1) do return
	testing.expect(t,strings.has_suffix(list.pins[0].text,"…"))
	testing.expect_value(t,tc_pin_count(&cache),u32(1))
	_, second := canvas_label(&c,"Next",r,spec,12,rgba)
	testing.expect(t,!second && c.text_status==.Busy)
	testing.expect(t,canvas_rollback(&c,mark))
	testing.expect_value(t,tc_pin_count(&cache),u32(0))

	refused: Draw_List
	draw_list_init(&refused,mem.nil_allocator())
	defer draw_list_destroy(&refused)
	c.list = &refused
	_, appended := canvas_label(&c,"Next",r,spec,12,rgba)
	testing.expect(t,!appended && c.failed)
	testing.expect_value(t,tc_pin_count(&cache),u32(0))
	testing.expect(t,draw_list_empty(&refused))
}
