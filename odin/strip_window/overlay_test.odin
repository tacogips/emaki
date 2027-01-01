#+test
#+build darwin
package emaki_strip_window

import "core:testing"
import paths "../../vendor/gekko/paths"

@(test)
overlay_rollback :: proc(t: ^testing.T) {
	fake: Fake
	cache: Text_Cache
	if !testing.expect(t, tc_init(&cache, fake_env(&fake).text, 4, 1000, context.allocator)) {return}
	defer tc_destroy(&cache)
	list: Draw_List
	draw_list_init(&list)
	defer draw_list_destroy(&list)
	r := Rect{0, 0, 100, 100}
	c := Canvas{list = &list, cache = &cache, clip = r, viewport = r,
		target = paths.Target{logical = {100, 100}, pixels = {100, 100}}}
	ink := [4]f32{1, 1, 1, 1}
	testing.expect(t, canvas_fill(&c, r, ink))
	if _, ok := canvas_text(&c, "base", 0, 0, 20, 12, ink); !testing.expect(t, ok) {return}
	mark := canvas_mark(&c)
	base := list.pins[0]
	c.clip = {0, 0, 80, 80}
	testing.expect(t, canvas_fill(&c, r, ink))
	_, ok := canvas_text(&c, "base", 0, 0, 20, 12, ink)
	testing.expect(t, ok)
	_, ok = canvas_text(&c, "overlay", 0, 0, 20, 12, ink)
	if !testing.expect(t, ok) {return}
	extra := list.pins[2]
	c.failed, c.text_status = true, .Busy
	testing.expect(t, !canvas_contended(&c))
	testing.expect(t, canvas_rollback(&c, mark))
	testing.expect_value(t, list_mark(&list), mark.list)
	testing.expect(t, canvas_ok(&c) && c.clip == r && c.text_status == .Ok)
	testing.expect(t, base.pins[0] == 1 && extra.pins[0] == 0 && tc_pin_count(&cache) == 1)
	testing.expect(t, canvas_fill(&c, r, ink))
	testing.expect(t, canvas_custom(&c, {encode = custom_encode, retire = custom_retire}))
	after := list_mark(&list)
	testing.expect(t, !canvas_rollback(&c, mark))
	testing.expect_value(t, list_mark(&list), after)
	testing.expect_value(t, tc_pin_count(&cache), u32(1))
}

@(test)
title_refusal_keeps_the_panes :: proc(t: ^testing.T) {
	r := rig_new(t, {}, proc(cfg: ^Host_Config) {cfg.cache_bytes = 106})
	if r == nil {return}
	defer rig_free(r)
	rig_seed(t, r, 1)
	host_resize(&r.host, TEST_METRICS, 0)
	a, i := rig_draw(r, 1, 1)
	if !testing.expect_value(t, a, Attempt.Go) {return}
	testing.expect(t, r.host.recs[0].drawn && r.probes[0].draws == 1)
	testing.expect(t, len(r.host.slots[i].list.draws) == 1 && tc_pin_count(&r.host.cache) == 1)
	rig_finish(r, 1)
	testing.expect_value(t, tc_pin_count(&r.host.cache), u32(0))
}
