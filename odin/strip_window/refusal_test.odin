#+build darwin
#+test
package emaki_strip_window

import "base:runtime"
import "core:testing"
import gm "../../vendor/gekko/gpu"
import paths "../../vendor/gekko/paths"

Refusal_Probe :: struct {
	host: ^Host,
	custom: Custom_Probe,
	remove: bool,
	calls: int,
	close: Host_Status,
}

@(private)
draw_then_refuse :: proc(id: Pane_Id, user: rawptr, pl: Placement, c: ^Canvas) -> Draw_Status {
	// lifetime: the enclosing test keeps the probe alive until every slot retires.
	p := (^Refusal_Probe)(user)
	p.calls += 1
	p.close = host_close_pane(p.host, id, 1)
	_ = canvas_fill(c, pl.bounds, {1, 0, 0, 1})
	_ = canvas_fill(c, pl.bounds, {0, 1, 0, 1})
	_, _ = canvas_text(c, "rollback", c.clip.x, c.clip.y, 24, 13, TITLE_COLOR)
	p.custom.slot = &p.host.slots[c.slot]
	_ = canvas_custom(c, {user = &p.custom, prepare = custom_prepare, encode = custom_encode, retire = custom_retire})
	if p.remove {p.host.recs[find_rec(p.host, id)].dying = true}
	host_note(p.host, id, "layout Invalid")
	return .Failed
}

@(private)
same_pane_fallback :: proc(t: ^testing.T, a, b: ^Draw_List) {
	if !testing.expect(t, list_mark(a) == list_mark(b)) {return}
	for quad, i in a.quads {testing.expect_value(t, quad, b.quads[i])}
	for draw, i in a.draws {testing.expect_value(t, draw, b.draws[i])}
	for pin, i in a.pins {testing.expect(t, pin == b.pins[i])}
	for item, i in a.items {testing.expect_value(t, item, b.items[i])}
}

@(test)
refused_pane_leaves_the_others :: proc(t: ^testing.T) {
	p: Refusal_Probe
	r := rig_ready(t, 3)
	if r == nil {return}
	defer rig_free(r)
	h := &r.host
	p.host = h
	rec := &h.recs[find_rec(h, r.ids[1])]
	rec.ops.draw, rec.ops.destroy, rec.user = draw_then_refuse, nil, &p
	rec.ops.visibility, rec.ops.layout, rec.ops.focus = nil, nil, nil
	host_damage(h)
	attempt, idx := host_begin_attempt(h, 1, 2, TEST_METRICS)
	if !testing.expect_value(t, attempt, Attempt.Go) {return}
	l := &h.slots[idx].list
	testing.expect(t, !h.failed && r.fake.closes == 0 && h.hits_ok)
	testing.expect_value(t, p.close, Host_Status.Busy)
	testing.expect(t, find_rec(h,r.ids[1]) >= 0)
	testing.expect(t, p.custom.prepared == 1 && p.custom.retired == 1 && p.custom.outcome == .Discard)
	testing.expect_value(t, len(l.customs), 0)
	testing.expect_value(t, rec.refs, 0)
	testing.expect_value(t, r.probes[0].draws, 2)
	testing.expect_value(t, r.probes[2].draws, 2)
	for quad in l.quads {
		testing.expect(t, quad.rgba != [4]f32{1, 0, 0, 1} && quad.rgba != [4]f32{0, 1, 0, 1})
	}
	for entry in l.pins {testing.expect(t, entry != nil)}
	refusal := host_last_refusal(h)
	testing.expect(t, refusal.pane == r.ids[1] && refusal.stage == .Draw && refusal_text(&refusal) == "layout Invalid")
	testing.expect(t, host_encoded(h, idx))
	host_end_attempt(h, 1)
	host_damage(h)
	retry, second := host_begin_attempt(h, 2, 3, TEST_METRICS)
	if testing.expect_value(t, retry, Attempt.Go) {
		same_pane_fallback(t, l, &h.slots[second].list)
		testing.expect(t, host_encoded(h, second))
		host_end_attempt(h, 2)
	}
	rig_finish(r, 3)
	testing.expect(t, p.custom.retired == 1 && tc_pin_count(&h.cache) == 0 && h.lc.created == h.lc.released)
}

@(test)
rollback_survives_a_removed_pane :: proc(t: ^testing.T) {
	p := Refusal_Probe{remove = true}
	r := rig_ready(t, 3)
	if r == nil {return}
	defer rig_free(r)
	h := &r.host
	p.host = h
	rec := &h.recs[find_rec(h, r.ids[0])]
	rec.ops, rec.user = {draw = draw_then_refuse}, &p
	host_damage(h)
	a, idx := host_begin_attempt(h, 1, 2, TEST_METRICS)
	if !testing.expect_value(t, a, Attempt.Go) {return}
	testing.expect(t, p.custom.retired == 1 && find_rec_any(h, r.ids[0]) < 0)
	testing.expect(t, h.cnt.refusals == 0 && h.slots[idx].meta.panes == 2)
	for id in r.ids[1:3] {
		i := find_rec(h, id)
		if testing.expect(t, i >= 0) {testing.expect(t, h.recs[i].drawn && !h.recs[i].gate.refused)}
	}
	testing.expect(t, host_encoded(h,idx))
	host_end_attempt(h,1)
	rig_finish(r,2)
}

@(private)
cold_chrome_fault :: proc(h: ^Host, state: ^Fail_At) {
	// lifetime: the test keeps the allocator state through host destruction.
	draw_list_destroy(&h.slots[0].list)
	draw_list_init(&h.slots[0].list, runtime.Allocator{procedure = fail_at_proc, data = state})
}

@(test)
frame_refusal_keeps_running :: proc(t: ^testing.T) {
	fault := Fail_At{backing = context.allocator}
	r := rig_ready(t, 3)
	if r == nil {return}
	defer rig_free(r)
	h := &r.host
	cold_chrome_fault(h, &fault)
	host_damage(h)
	a, _ := host_begin_attempt(h, 0, 2, TEST_METRICS)
	testing.expect_value(t, a, Attempt.Defer)
	testing.expect(t, !h.failed && !h.hits_ok && r.fake.closes == 0 && lc_occupied(&h.lc) == 0)
	before := r.fake.displays
	host_tick(h, 99)
	testing.expect_value(t, r.fake.displays, before)
	host_tick(h, 100)
	host_tick(h, 101)
	testing.expect_value(t, r.fake.displays, before + 1)
	a, _ = rig_draw(r, 100, 2)
	testing.expect_value(t, a, Attempt.Go)
	rig_finish(r, 2)
	testing.expect(t, !h.gate.refused && tc_pin_count(&h.cache) == 0)
}

@(test)
encode_refusal_shows_the_reason :: proc(t: ^testing.T) {
	cp: Custom_Probe
	r := rig_ready(t, 3)
	if r == nil {return}
	defer rig_free(r)
	h := &r.host
	p := &r.probes[1]
	p.custom = &cp
	host_damage(h)
	a, idx := host_begin_attempt(h, 0, 2, TEST_METRICS)
	if !testing.expect_value(t, a, Attempt.Go) {return}
	l := &h.slots[idx].list
	item: int
	for entry, i in l.items {
		if entry.kind == .Custom {item = i; break}
	}
	// Select the actual custom run. Its refusal occurs before reaching a GPU call.
	l.customs[0].op.encode = proc(rawptr, ^gm.Encoder, ^gm.Texture, paths.Target) -> bool {return false}
	resize(&l.items, item + 1)
	l.items[0] = l.items[item]
	resize(&l.items, 1)
	testing.expect(t, !host_encode_list(l, nil, nil, nil, nil, {}, &h.culprit))
	host_encode_failed(h, idx, 0)
	host_end_attempt(h, 0)
	testing.expect(t, cp.retired == 1 && lc_occupied(&h.lc) == 0 && h.lc.deferred && !h.failed)
	refusal := host_last_refusal(h)
	testing.expect(t, refusal.pane == r.ids[1] && refusal.stage == .Encode)
	draws := p.draws
	host_tick(h, 1)
	a, _ = rig_draw(r, 1, 2)
	testing.expect(t, a == .Go && p.draws == draws)
	rig_finish(r, 2)
	host_tick(h, 100)
	a, _ = rig_draw(r, 100, 3)
	testing.expect(t, a == .Go && p.draws == draws + 1 && !h.recs[find_rec(h, p.id)].gate.refused)
	rig_finish(r, 3)
}

@(test)
gpu_error_still_ends :: proc(t: ^testing.T) {
	cp: Custom_Probe
	r := rig_ready(t, 3)
	if r == nil {return}
	defer rig_free(r)
	h := &r.host
	r.probes[0].custom = &cp
	host_damage(h)
	a, idx := rig_draw(r, 0, 2)
	if !testing.expect_value(t, a, Attempt.Go) {return}
	host_refuse_pane(h, r.ids[1], 1)
	testing.expect_value(t, host_complete(h, idx, h.lc.slots[idx].inc, false), Complete_Result.Done)
	testing.expect(t, h.failed && r.fake.closes == 1 && cp.retired == 1 && h.lc.created == h.lc.released)
}
