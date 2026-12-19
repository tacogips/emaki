#+build darwin
#+test
package pdf_bridge

import "base:runtime"
import "core:testing"
import eh "../element_host"
import page "../page"
import rich "../rich"
import rp "../rich_paint"
import re "../rich_editor"
import rf "../../tests/render_frame"
import gt "../../vendor/gekko/gputest"
import gpu "../../vendor/gekko/gpu"
import gtext "../../vendor/gekko/text"
import typography "../typography"
import window "../../vendor/gekko/window"
import NS "core:sys/darwin/Foundation"
import rl "../rich_layout"
import dec "./decision"

Fake_Src :: struct {
	prov: ^Fake_Prov,
}

Fake_Prov :: struct {
	acquires: int,
	drops:    int,
	renders:  int,
	fault:    int, // 0 none, 1 acquire, 2 render, 3 cancel-during-render
	last_page: u32,
}

fake_table := page.Page_Source_Table {
	source_id = fs_id,
	page_count = fs_count,
	page_meta = fs_meta,
	text_layer = fs_text,
	image_regions = fs_regions,
	render = fs_render,
}

fs_id :: proc(state: rawptr) -> u64 {
	return 9
}

fs_count :: proc(state: rawptr) -> u32 {
	return 3
}

fs_meta :: proc(state: rawptr, p: u32) -> (page.Page_Meta, bool) {
	return page.Page_Meta{width = 200, height = 300, kind = page.source_kind_pdf()}, true
}

fs_text :: proc(state: rawptr, p: u32, allocator: runtime.Allocator) -> (page.Text_Layer_Lease, bool, page.Resource_Error) {
	return {}, false, .None
}

fs_regions :: proc(state: rawptr, p: u32, allocator: runtime.Allocator) -> (page.Image_Region_Lease, page.Resource_Error) {
	return {}, .None
}

fs_render :: proc(
	state: rawptr,
	p, w, h: u32,
	cancel: ^page.Cancel_Token,
	allocator: runtime.Allocator,
) -> (page.Rgba_Bitmap, page.Render_Error, page.Resource_Error) {
	prov := (^Fake_Src)(state).prov
	prov.renders += 1
	prov.last_page = p
	if cancel != nil && page.cancel_token_is_cancelled(cancel^) {
		return {}, page.Render_Error{kind = .Cancelled}, .None
	}
	if prov.fault == 3 {
		if cancel != nil {
			page.cancel_token_cancel(cancel^)
		}
		return {}, page.Render_Error{kind = .Cancelled}, .None
	}
	if prov.fault == 2 {
		return {}, page.Render_Error{kind = .Backend}, .None
	}
	bm, res := page.bitmap_init(w, h, allocator)
	if res != .None {
		return {}, {}, res
	}
	for i := 0; i < len(bm.pixels); i += 4 {
		bm.pixels[i] = 255
		bm.pixels[i + 1] = 0
		bm.pixels[i + 2] = 0
		bm.pixels[i + 3] = 255
	}
	return bm, {}, .None
}

fake_acquire :: proc(user: rawptr, src: string, allocator: runtime.Allocator) -> (eh.Lease, eh.Error) {
	prov := (^Fake_Prov)(user)
	st, merr := new(Fake_Src, allocator)
	if merr != nil {
		return {}, .Out_Of_Memory
	}
	st.prov = prov
	prov.acquires += 1
	lease := eh.Lease{handle = st, source = page.Page_Source{state = st, table = &fake_table}}
	if prov.fault == 1 {
		return lease, .Unavailable
	}
	return lease, .None
}

fake_drop :: proc(user: rawptr, handle: rawptr) {
	prov := (^Fake_Prov)(user)
	prov.drops += 1
	st := (^Fake_Src)(handle)
	free(st, context.allocator)
}

Fail_Alloc :: struct {
	backing: runtime.Allocator,
	nonzero: int,
	fail_at: int,
}

fail_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]byte, runtime.Allocator_Error) {
	st := (^Fail_Alloc)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if size > 0 {
			st.nonzero += 1
			if st.fail_at != 0 && st.nonzero == st.fail_at {
				return nil, .Out_Of_Memory
			}
		}
	}
	return st.backing.procedure(st.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

Probe_Ctx :: struct {
	b:        ^Bridge,
	key:      eh.Key,
	fired:    bool,
	nested_page: Error,
	nested_destroy: Error,
	nested_sync: Error,
}

Probe_Alloc :: struct {
	backing: runtime.Allocator,
	ctx:     ^Probe_Ctx,
	armed:   bool,
}

probe_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]byte, runtime.Allocator_Error) {
	a := (^Probe_Alloc)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if a.armed && size > 0 && !a.ctx.fired {
			a.ctx.fired = true
			a.armed = false
			a.ctx.nested_page = set_page(a.ctx.b, 1, a.ctx.key, 1)
			a.ctx.nested_destroy = destroy(a.ctx.b)
			a.ctx.nested_sync = sync(a.ctx.b, nil, 9)
			return nil, .Out_Of_Memory
		}
	}
	return a.backing.procedure(a.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

Rig :: struct {
	fx:      gt.Fixture,
	tp:      gtext.Painter,
	painter: rp.Painter,
	prov:    Fake_Prov,
	bridge:  Bridge,
	alloc:   runtime.Allocator,
}

rig_setup :: proc(tt: ^testing.T, r: ^Rig) -> bool {

	if !testing.expect_value(tt, gt.init(&r.fx), gt.Status.Ok) {
		return false
	}
	if e := gtext.painter_init(&r.tp, gt.renderer(&r.fx)); e != .None {
		testing.expect_value(tt, gt.destroy(&r.fx), gt.Status.Ok)
		return false
	}
	if e := rp.painter_init(&r.painter, gt.renderer(&r.fx), &r.tp, context.allocator); e != .None {
		gtext.painter_destroy(&r.tp)
		testing.expect_value(tt, gt.destroy(&r.fx), gt.Status.Ok)
		return false
	}
	r.alloc = context.allocator
	return true
}

rig_teardown :: proc(tt: ^testing.T, r: ^Rig) {
	testing.expect_value(tt, destroy(&r.bridge), Error.None)
	testing.expect_value(tt, rp.painter_destroy(&r.painter), rp.Error.None)
	gtext.painter_destroy(&r.tp)
	testing.expect_value(tt, gt.destroy(&r.fx), gt.Status.Ok)
}

test_style :: proc(tt: ^testing.T) -> (re.Style, bool) {
	font, status := typography.named_font("Helvetica")
	if !testing.expect_value(tt, status, typography.Status.Ok) {
		return {}, false
	}
	return re.Style {
		font        = typography.Text_Style_Spec{size = 16, weight = 400, line_height = 20, family = font},
		font_key    = 1,
		wrap        = true,
		cursor      = .Bar,
		foreground  = {0, 0, 0, 1},
		caret       = {0, 0, 0, 1},
		composition = {0.2, 0.2, 0.9, 1},
	}, true
}

make_panel :: proc(tt: ^testing.T, markdown: string) -> ^re.Panel {
	style, ok := test_style(tt)
	if !ok {
		return nil
	}
	p := new(re.Panel)
	if init_markdown(p, markdown, style, context.allocator) != .None {
		testing.expect(tt, false, "init_markdown")
		free(p)
		return nil
	}
	vp := re.Viewport {
		bounds  = gpu.Rect{0, 0, 800, 600},
		clip    = gpu.Rect{0, 0, 800, 600},
		metrics = window.Metrics{width = 800, height = 600, scale = 1, pixel_w = 800, pixel_h = 600, revision = 1},
		focused = true,
	}
	res := re.configure(p, vp, style)
	if !testing.expect_value(tt, res.err, re.Error.None) {
		_ = re.destroy(p)
		free(p)
		return nil
	}
	return p
}

drop_panel :: proc(tt: ^testing.T, p: ^re.Panel) {
	testing.expect_value(tt, re.destroy(p), re.Error.None)
	free(p)
}

bridge_init_rig :: proc(tt: ^testing.T, r: ^Rig, panel: ^re.Panel) -> bool {
	provider := eh.Provider{user = &r.prov, acquire = fake_acquire, drop = fake_drop}
	e := init(&r.bridge, panel, gt.renderer(&r.fx), provider, r.alloc, DEFAULT_LIMITS)
	return testing.expect_value(tt, e, Error.None)
}

Shot :: struct {
	w, h: int,
	px:   []u8,
}

encode_read :: proc(
	tt: ^testing.T,
	r: ^Rig,
	panel: ^re.Panel,
	rev: u64,
	fallback: rp.Media_Provider = {},
	cancel: ^page.Cancel_Token = nil,
) -> (Shot, bool) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	capture: rf.Frame
	if !testing.expect_value(tt, rf.begin(&capture, &r.fx, {800, 600}), gt.Status.Ok) {
		return {}, false
	}
	defer rf.release(&capture)
	frame, gen, _, err := encode(&r.bridge, panel, rev, &r.painter, capture.cmd, capture.pass, {800, 600}, fallback, cancel)
	if !testing.expect_value(tt, err, Error.None) {
		return {}, false
	}
	token, serr := rp.submit(&r.painter, frame)
	if !testing.expect_value(tt, serr, rp.Error.None) {
		return {}, false
	}
	ok_st := rf.finish(&capture, true)
	testing.expect_value(tt, rp.complete(&r.painter, token), rp.Error.None)
	if !testing.expect_value(tt, ok_st, gt.Status.Ok) {
		_ = re.frame_finished(panel, gen, false)
		return {}, false
	}
	testing.expect_value(tt, re.frame_finished(panel, gen, true), re.Error.None)
	bytes, read := gt.take_bgra(&capture.work, context.temp_allocator)
	if !testing.expect_value(tt, read, gt.Status.Ok) {
		return {}, false
	}
	for i := 0; i < len(bytes); i += 4 {
		bytes[i], bytes[i + 2] = bytes[i + 2], bytes[i]
	}
	return Shot{w = 800, h = 600, px = bytes}, true
}

slot_rect :: proc(panel: ^re.Panel) -> (gpu.Rect, bool) {
	_ = re.layout(panel)
	view, ok := re.view(panel)
	if !ok || len(view.raw_media) == 0 {
		return {}, false
	}
	m := view.raw_media[0]
	return gpu.Rect{f64(m.rect.x), f64(m.rect.y), f64(m.rect.w), f64(m.rect.h)}, true
}

px_at :: proc(s: Shot, x, y: int) -> [4]u8 {
	o := 4 * (y * s.w + x)
	return {s.px[o], s.px[o + 1], s.px[o + 2], s.px[o + 3]}
}

@(test)
fit_and_raster_dim :: proc(t: ^testing.T) {
	// Hand-derived: logical extents are 200/2 x 100/1 = 100x100, so the
	// uniform factor is 1 and the bitmap fills the slot exactly.
	rect, ok := fit(gpu.Rect{0, 0, 100, 100}, 200, 100, {2, 1})
	testing.expect(t, ok && rect.width == 100 && rect.height == 100 && rect.x == 0 && rect.y == 0, "anisotropic fit square logical extents")
	rect2, ok2 := fit(gpu.Rect{10, 10, 100, 100}, 100, 100, {2, 1})
	testing.expect(t, ok2 && rect2.width == 50 && rect2.height == 100 && rect2.x == 35, "anisotropic fit width")
	_, ok3 := fit(gpu.Rect{0, 0, 100, 100}, 100, 100, {0, 1})
	testing.expect(t, !ok3, "zero scale rejected")
	testing.expect_value(t, raster_dim(10.2), 11)
	testing.expect_value(t, raster_dim(4096), 4096)
	testing.expect_value(t, raster_dim(4096.1), 4097)
	testing.expect_value(t, raster_dim(-3), 0)
}

@(test)
panel_binding_lifecycle :: proc(t: ^testing.T) {
	r: Rig
	if !rig_setup(t, &r) {return}
	defer rig_teardown(t, &r)
	p1 := make_panel(t, "a\n![[x.pdf#page=1]]\n")
	p2 := make_panel(t, "b\n![[x.pdf#page=1]]\n")
	defer drop_panel(t, p1)
	defer drop_panel(t, p2)
	if p1 == nil || p2 == nil {return}
	if !bridge_init_rig(t, &r, p1) {return}
	testing.expect_value(t, init(&r.bridge, p1, gt.renderer(&r.fx), eh.Provider{user = &r.prov, acquire = fake_acquire, drop = fake_drop}, context.allocator, DEFAULT_LIMITS), Error.Invalid)
	testing.expect_value(t, set_visible(&r.bridge, 1, false), Error.Stale)
	testing.expect_value(t, sync(&r.bridge, p2, 1), Error.Stale)
	testing.expect_value(t, sync(&r.bridge, p1, 0), Error.Stale)
	testing.expect_value(t, sync(&r.bridge, p1, 1), Error.None)
	testing.expect_value(t, sync(&r.bridge, p2, 1), Error.Stale)
	testing.expect_value(t, sync(&r.bridge, p1, 1), Error.None)
	testing.expect_value(t, sync(&r.bridge, p2, 2), Error.None)
	testing.expect_value(t, sync(&r.bridge, p1, 2), Error.Stale)
	testing.expect_value(t, sync(&r.bridge, p1, 3), Error.None)
	// After the second switch p1 is bound again at rev 3; p2 is stale.
	testing.expect_value(t, sync(&r.bridge, p2, 3), Error.Stale)
}

@(test)
failed_switch_keeps_old_binding :: proc(t: ^testing.T) {
	r: Rig
	if !rig_setup(t, &r) {return}
	defer rig_teardown(t, &r)
	p1 := make_panel(t, "a\n![[x.pdf#page=1]]\n")
	p2 := make_panel(t, "b\n![[x.pdf#page=1]]\n")
	defer drop_panel(t, p1)
	defer drop_panel(t, p2)
	if p1 == nil || p2 == nil {return}
	fa := Fail_Alloc{backing = context.allocator}
	r.alloc = runtime.Allocator{fail_proc, &fa}
	if !bridge_init_rig(t, &r, p1) {return}
	testing.expect_value(t, sync(&r.bridge, p1, 1), Error.None)
	fa.nonzero = 0
	fa.fail_at = 1
	testing.expect_value(t, sync(&r.bridge, p2, 2), Error.Out_Of_Memory)
	fa.fail_at = 0
	// Binding still p1: encoding p2 is Stale, encoding p1 with a nil command
	// passes the binding checks and fails later as Invalid.
	_, _, _, e2 := encode(&r.bridge, p2, 1, &r.painter, nil, nil, {800, 600}, {}, nil)
	testing.expect_value(t, e2, Error.Stale)
	_, _, _, e1 := encode(&r.bridge, p1, 1, &r.painter, nil, nil, {800, 600}, {}, nil)
	testing.expect_value(t, e1, Error.Invalid)
	testing.expect_value(t, r.prov.renders, 0)
}

@(test)
invalid_limits_and_encode_inputs_do_no_work :: proc(t: ^testing.T) {
	r: Rig
	if !rig_setup(t, &r) {return}
	defer rig_teardown(t, &r)
	p1 := make_panel(t, "a\n![[x.pdf#page=1]]\n")
	defer drop_panel(t, p1)
	if p1 == nil {return}
	provider := eh.Provider{user = &r.prov, acquire = fake_acquire, drop = fake_drop}
	testing.expect_value(t, init(&r.bridge, p1, gt.renderer(&r.fx), provider, context.allocator, Limits{max_keys = 65, max_payload = 1, max_bytes = 8}), Error.Invalid)
	testing.expect_value(t, init(&r.bridge, p1, nil, provider, context.allocator, DEFAULT_LIMITS), Error.Invalid)
	if !bridge_init_rig(t, &r, p1) {return}
	testing.expect_value(t, sync(&r.bridge, p1, 1), Error.None)
	capture: rf.Frame
	testing.expect_value(t, rf.begin(&capture, &r.fx, {800, 600}), gt.Status.Ok)
	defer rf.release(&capture)
	routing := rp.routing_provider()
	_, _, _, e1 := encode(&r.bridge, p1, 1, &r.painter, capture.cmd, capture.pass, {800, 600}, routing, nil)
	testing.expect_value(t, e1, Error.Invalid)
	_, _, _, e2 := encode(&r.bridge, p1, 9, &r.painter, capture.cmd, capture.pass, {800, 600}, {}, nil)
	testing.expect_value(t, e2, Error.Stale)
	_, _, _, e3 := encode(&r.bridge, p1, 1, nil, capture.cmd, capture.pass, {800, 600}, {}, nil)
	testing.expect_value(t, e3, Error.Invalid)
	_, _, _, e4 := encode(&r.bridge, p1, 1, &r.painter, nil, capture.pass, {800, 600}, {}, nil)
	testing.expect_value(t, e4, Error.Invalid)
	testing.expect_value(t, r.prov.renders, 0)
}

@(test)
encode_reuse_hidden_and_release_in_flight :: proc(t: ^testing.T) {
	r: Rig
	if !rig_setup(t, &r) {return}
	defer rig_teardown(t, &r)
	p1 := make_panel(t, "a\n![[x.pdf#page=1]]\n")
	defer drop_panel(t, p1)
	if p1 == nil {return}
	if !bridge_init_rig(t, &r, p1) {return}
	testing.expect_value(t, sync(&r.bridge, p1, 1), Error.None)
	slot, sok := slot_rect(p1)
	testing.expect(t, sok, "slot found")
	shot, ok := encode_read(t, &r, p1, 1)
	if !ok {return}
	cx := int(slot.x + slot.width / 2)
	cy := int(slot.y + slot.height / 2)
	got := px_at(shot, cx, cy)
	testing.expect(t, got[0] > 200 && got[1] < 60 && got[2] < 60, "pdf pixel drawn")
	testing.expect_value(t, r.prov.renders, 1)
	shot2, ok2 := encode_read(t, &r, p1, 1)
	if !ok2 {return}
	testing.expect_value(t, r.prov.renders, 1)
	testing.expect(t, stats(&r.bridge).hits >= 1, "cache hit counted")
	_ = shot2
	testing.expect_value(t, set_visible(&r.bridge, 1, false), Error.None)
	shot3, ok3 := encode_read(t, &r, p1, 1)
	if !ok3 {return}
	got3 := px_at(shot3, cx, cy)
	testing.expect(t, !(got3[0] > 200 && got3[1] < 60 && got3[2] < 60), "hidden suppresses pdf pixels")
	testing.expect_value(t, r.prov.renders, 1)
	testing.expect_value(t, set_visible(&r.bridge, 1, true), Error.None)
	// Release during flight: submit, destroy bridge, then complete.
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	capture: rf.Frame
	if !testing.expect_value(t, rf.begin(&capture, &r.fx, {800, 600}), gt.Status.Ok) {return}
	frame, gen, _, eerr := encode(&r.bridge, p1, 1, &r.painter, capture.cmd, capture.pass, {800, 600}, {}, nil)
	testing.expect_value(t, eerr, Error.None)
	token, serr := rp.submit(&r.painter, frame)
	testing.expect_value(t, serr, rp.Error.None)
	testing.expect_value(t, destroy(&r.bridge), Error.None)
	testing.expect_value(t, rf.finish(&capture, false), gt.Status.Ok)
	testing.expect_value(t, rp.complete(&r.painter, token), rp.Error.None)
	testing.expect_value(t, re.frame_finished(p1, gen, true), re.Error.None)
	rf.release(&capture)
	testing.expect(t, r.prov.acquires == r.prov.drops, "leases balanced after in-flight release")
	// rig_teardown destroys the (already closed) bridge again: idempotent.
}

Observer_Log :: struct {
	video_calls:  int,
	video_id:     u64,
	fallback_calls: int,
	fallback_ids: [8]u64,
}

obs_invalidated :: proc(user: rawptr, items: []rich.Rich_Element, replaced: bool) {}
obs_layout :: proc(user: rawptr, view: rl.View, items: []rich.Rich_Element, vp: re.Viewport, generation: u64) {}
obs_video :: proc(user: rawptr, renderer: ^gpu.Renderer, enc: ^gpu.Encoder, req: ^rp.Media_Request, layout: u64) -> bool {
	log := (^Observer_Log)(user)
	log.video_calls += 1
	log.video_id = req.id
	return true
}

fallback_draw :: proc(user: rawptr, enc: ^gpu.Encoder, req: ^rp.Media_Draw) -> bool {
	log := (^Observer_Log)(user)
	if log.fallback_calls < len(log.fallback_ids) {
		log.fallback_ids[log.fallback_calls] = req.id
	}
	log.fallback_calls += 1
	return true
}

@(test)
video_observer_and_fallback_routing :: proc(t: ^testing.T) {
	r: Rig
	if !rig_setup(t, &r) {return}
	defer rig_teardown(t, &r)
	p1 := make_panel(t, "a\n![[x.pdf#page=1]]\n[[mid]]\n")
	defer drop_panel(t, p1)
	if p1 == nil {return}
	// Insert a video element and a non-PDF custom element after the PDF anchor.
	_ = re.dispatch(p1, re.Event{kind = .Key, key = "end"})
	testing.expect(t, re.dispatch(p1, re.Event{kind = .Insert_Element, media = rich.Video{src = "movie.mp4"}}).changed, "video inserted")
	testing.expect(t, re.dispatch(p1, re.Event{kind = .Insert_Element, media = rich.Custom{"other-kind", "payload"}}).changed, "custom inserted")
	log := Observer_Log{}
	observer := re.Media_Observer{user = &log, invalidated = obs_invalidated, layout = obs_layout, draw_video = obs_video}
	testing.expect_value(t, re.attach_media_observer(p1, observer), re.Error.None)
	defer re.detach_media_observer(p1, &log)
	if !bridge_init_rig(t, &r, p1) {return}
	testing.expect_value(t, sync(&r.bridge, p1, 1), Error.None)
	fallback := rp.Media_Provider{user = &log, draw = fallback_draw}
	_, ok := encode_read(t, &r, p1, 1, fallback)
	testing.expect(t, ok, "encode with observer and fallback")
	testing.expect_value(t, r.prov.renders, 1)
	testing.expect_value(t, log.video_calls, 1)
	testing.expect_value(t, log.fallback_calls, 1)
}

@(test)
nested_bridge_probe_is_busy :: proc(t: ^testing.T) {
	r: Rig
	if !rig_setup(t, &r) {return}
	defer rig_teardown(t, &r)
	p1 := make_panel(t, "a\n![[x.pdf#pages=1-2]]\n")
	defer drop_panel(t, p1)
	if p1 == nil {return}
	pc := Probe_Ctx{b = &r.bridge, key = eh.Key{id = 1, kind = "pdf-book", payload = "x.pdf#pages=1-2"}}
	// The real element id is assigned by conversion; resolve it from the panel.
	{
		elements := re.state(p1).content.elements
		for el in elements {
			if c, is_custom := el.media.(rich.Custom); is_custom && c.kind == "pdf-book" {
				pc.key.id = el.id
			}
		}
	}
	pa := Probe_Alloc{backing = context.allocator, ctx = &pc}
	r.alloc = runtime.Allocator{probe_proc, &pa}
	if !bridge_init_rig(t, &r, p1) {return}
	testing.expect_value(t, sync(&r.bridge, p1, 1), Error.None)
	pa.armed = true
	testing.expect_value(t, sync(&r.bridge, p1, 2), Error.Out_Of_Memory)
	testing.expect(t, pc.fired, "probe fired")
	testing.expect_value(t, pc.nested_page, Error.Busy)
	testing.expect_value(t, pc.nested_destroy, Error.Busy)
	testing.expect_value(t, pc.nested_sync, Error.Busy)
	testing.expect_value(t, sync(&r.bridge, p1, 1), Error.None)
}

// Directed decision-core scenarios reachable from `odin test odin/pdf_bridge`
// (the fuller suite lives in decision/decision_test.odin).
DUp :: struct {
	fail:    bool,
	fail_offer: bool,
	cancel_release: ^page.Cancel_Token,
	calls:   int,
	uploads: int,
	frees:   int,
	alloc:   runtime.Allocator,
}

dup_upload :: proc(user: rawptr, w, h: int, pixels: []u8) -> (rawptr, bool) {
	up := (^DUp)(user)
	up.calls += 1
	if up.fail {
		return nil, false
	}
	tok := new(int, up.alloc)
	up.uploads += 1
	return rawptr(tok), !up.fail_offer
}

dup_release :: proc(user: rawptr, tex: rawptr) {
	up := (^DUp)(user)
	up.frees += 1
	if up.cancel_release != nil {
		page.cancel_token_cancel(up.cancel_release^)
	}
	free((^int)(tex), up.alloc)
}

DRig :: struct {
	st:   ^dec.State,
	prov: Fake_Prov,
	up:   DUp,
}

drig_init :: proc(tt: ^testing.T, r: ^DRig, limits: dec.Limits, allocator: runtime.Allocator) -> bool {
	r.st = new(dec.State)
	r.up.alloc = context.allocator
	provider := eh.Provider{user = &r.prov, acquire = fake_acquire, drop = fake_drop}
	return testing.expect_value(tt, dec.init(r.st, provider, &r.up, dup_upload, dup_release, allocator, limits), dec.Error.None)
}

drig_destroy :: proc(tt: ^testing.T, r: ^DRig) {
	testing.expect_value(tt, dec.destroy(r.st), dec.Error.None)
	free(r.st)
}

DKEY1 :: eh.Key{id = 7, kind = "pdf-book", payload = "s.pdf#pages=1-2"}
DKEY2 :: eh.Key{id = 8, kind = "pdf-book", payload = "s.pdf#pages=2-3"}

@(test)
decision_core_directed :: proc(t: ^testing.T) {
	// Hit, mismatches, suppression, retry, cancel-during-render clearing.
	r: DRig
	if !drig_init(t, &r, dec.DEFAULT_LIMITS, context.allocator) {return}
	defer drig_destroy(t, &r)
	keys := []eh.Key{DKEY1, DKEY2}
	testing.expect_value(t, dec.sync(r.st, 1, keys), dec.Error.None)
	d1 := dec.Demand{key = DKEY1, page = 0, width = 2, height = 1}
	testing.expect(t, dec.paint(r.st, 1, d1, nil).authorized, "d paint1")
	testing.expect(t, dec.paint(r.st, 1, d1, nil).authorized, "d hit")
	testing.expect_value(t, r.prov.renders, 1)
	testing.expect_value(t, dec.paint(r.st, 2, d1, nil).status, dec.Error.Stale)
	bad := DKEY1
	bad.payload = "s.pdf#pages=1-3"
	testing.expect_value(t, dec.paint(r.st, 1, dec.Demand{key = bad, page = 0, width = 2, height = 1}, nil).status, dec.Error.Stale)
	r.prov.fault = 2
	dw := dec.Demand{key = DKEY1, page = 0, width = 1, height = 1}
	testing.expect_value(t, dec.paint(r.st, 1, dw, nil).status, dec.Error.Backend)
	r.prov.fault = 0
	renders_before := r.prov.renders
	testing.expect_value(t, dec.paint(r.st, 1, dw, nil).status, dec.Error.Backend)
	testing.expect_value(t, r.prov.renders, renders_before)
	testing.expect_value(t, dec.retry(r.st, 1, DKEY1), dec.Error.None)
	testing.expect(t, dec.paint(r.st, 1, dw, nil).authorized, "d retry recovers")
	// Cancel during render clears the superseded failure record.
	r.prov.fault = 2
	testing.expect_value(t, dec.paint(r.st, 1, dec.Demand{key = DKEY1, page = 0, width = 2, height = 1}, nil).status, dec.Error.Backend)
	r.prov.fault = 3
	tok, _ := page.cancel_token_create()
	testing.expect_value(t, dec.paint(r.st, 1, dw, &tok).status, dec.Error.Cancelled)
	page.cancel_token_release(&tok)
	r.prov.fault = 0
	testing.expect(t, dec.paint(r.st, 1, dw, nil).authorized, "d cancel cleared record")
	// Delete / undo same revision: texture freed, mount restored warm.
	d2 := dec.Demand{key = DKEY2, page = 0, width = 2, height = 1}
	testing.expect(t, dec.paint(r.st, 1, d2, nil).authorized, "d paint2")
	testing.expect_value(t, dec.sync(r.st, 1, []eh.Key{DKEY1}), dec.Error.None)
	testing.expect_value(t, dec.stats(r.st).rows, 1)
	testing.expect_value(t, dec.sync(r.st, 1, keys), dec.Error.None)
	acq_before := r.prov.acquires
	testing.expect(t, dec.paint(r.st, 1, d2, nil).authorized, "d undo paint")
	testing.expect_value(t, r.prov.acquires, acq_before)
	// Upload failure keeps the mount; later paint suppressed with no upload.
	r.up.fail = true
	calls_before := r.up.calls
	testing.expect_value(t, dec.paint(r.st, 1, dec.Demand{key = DKEY1, page = 0, width = 3, height = 1}, nil).status, dec.Error.GPU)
	r.up.fail = false
	testing.expect_value(t, dec.paint(r.st, 1, dec.Demand{key = DKEY1, page = 0, width = 3, height = 1}, nil).status, dec.Error.GPU)
	testing.expect_value(t, r.up.calls, calls_before + 1)
	testing.expect_value(t, r.prov.drops, 0)
}

@(test)
decision_limits_and_sweep :: proc(t: ^testing.T) {
	// Pinned hits under prepare with an 8-byte cap.
	r: DRig
	lim := dec.Limits{max_keys = 64, max_payload = 4096, max_bytes = 8}
	if !drig_init(t, &r, lim, context.allocator) {return}
	defer drig_destroy(t, &r)
	keys := []eh.Key{DKEY1, DKEY2}
	testing.expect_value(t, dec.sync(r.st, 1, keys), dec.Error.None)
	d2 := dec.Demand{key = DKEY2, page = 0, width = 2, height = 1}
	testing.expect(t, dec.paint(r.st, 1, d2, nil).authorized, "cap paint")
	demands := []dec.Demand{{key = DKEY1, page = 0, width = 2, height = 1}, d2}
	outcomes := make([]dec.Outcome, 2, context.temp_allocator)
	testing.expect_value(t, dec.prepare(r.st, 1, demands, nil, outcomes), dec.Error.None)
	testing.expect_value(t, outcomes[0].status, dec.Error.Limit)
	testing.expect(t, outcomes[1].authorized, "pinned hit survives prepare")
	// Allocator sweep: sync either commits cleanly or rolls back fully.
	for fail_at in 1 ..= 10 {
		sr: DRig
		fa := Fail_Alloc{backing = context.allocator}
		if !drig_init(t, &sr, dec.DEFAULT_LIMITS, runtime.Allocator{fail_proc, &fa}) {return}
		fa.nonzero = 0
		fa.fail_at = fail_at
		e := dec.sync(sr.st, 1, keys)
		_, has := dec.committed(sr.st)
		if e == .None {
			testing.expect(t, has && dec.row_count(sr.st) == 2, "sweep commit")
		} else {
			testing.expect_value(t, e, dec.Error.Out_Of_Memory)
			testing.expect(t, !has && dec.row_count(sr.st) == 0, "sweep rollback")
		}
		fa.fail_at = 0
		testing.expect_value(t, dec.destroy(sr.st), dec.Error.None)
		testing.expect(t, sr.prov.acquires == sr.prov.drops, "sweep balanced")
		free(sr.st)
	}
}


@(test)
window_batch_errors_before_submission :: proc(t:^testing.T) {
	for e in ([9]Error{.None,.Missing,.Unavailable,.Invalid_Source,.Invalid_Spec,.Out_Of_Range,.Backend,.Callback,.Limit}) {
		testing.expect_value(t,window_batch_error(.None,[]dec.Outcome{{status=e}}),Error.None)
	}
	for e in ([9]Error{.Busy,.Closed,.Invalid,.Stale,.Hidden,.Cancelled,.Out_Of_Memory,.Overflow,.Duplicate_Id}) {
		testing.expect_value(t,window_batch_error(.None,[]dec.Outcome{{status=.Limit},{status=e}}),e)
		testing.expect_value(t,window_batch_error(.None,[]dec.Outcome{{status=e},{status=.GPU}}),Error.GPU)
	}
	testing.expect_value(t,window_batch_error(.Limit,nil),Error.Limit)
}
