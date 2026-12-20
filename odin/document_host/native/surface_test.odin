#+build darwin
#+test
package document_host_native

// Surface lifecycle, typed provider dispatch, placeholder fallback, selected
// outline and frame poisoning through real Gekko readbacks. Expected pixels
// come from the fixed synthetic media rects below, not from the dispatch.

import "base:runtime"
import "core:math"
import "core:testing"
import NS "core:sys/darwin/Foundation"

import host ".."
import dv "../../document_view"
import gpu "../../../vendor/gekko/gpu"
import gt "../../../vendor/gekko/gputest"
import text "../../../vendor/gekko/text"
import rf "../../../tests/render_frame"
import lasso "../../lasso"
import rich "../../rich"
import rp "../../rich_paint"
import rl "../../rich_layout"
import t_ "../../typography"

Provider_Rec :: struct {
	image_calls:   int,
	video_calls:   int,
	canvas_calls:  int,
	custom_calls:  int,
	fail_image:    bool,
	last_id:       u64,
	last_selected: bool,
	last_from:     uint,
	last_to:       uint,
	last_src:      string,
	last_slot_y:   f64,
	last_slot_h:   f64,
	last_renderer: ^gpu.Renderer,
	last_clip:     gpu.Rect,
	last_clip_px:  gpu.Pixel_Box,
	last_logical:  [2]f64,
	last_pixels:   [2]int,
	last_scale:    [2]f64,
}

// One-shot allocation fault injector for rich_layout build probes below.
Native_Faulty :: struct {
	inner:   runtime.Allocator,
	count:   int,
	fail_at: int,
	hit:     bool,
	enabled: bool,
}

native_faulty_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]byte, runtime.Allocator_Error) {
	f := (^Native_Faulty)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if f.enabled {
			f.count += 1
			if f.count == f.fail_at {
				f.hit = true
				return nil, .Out_Of_Memory
			}
		}
	}
	return f.inner.procedure(f.inner.data, mode, size, alignment, old, old_size, loc)
}

native_faulty_allocator :: proc(f: ^Native_Faulty) -> runtime.Allocator {
	return runtime.Allocator{procedure = native_faulty_proc, data = f}
}

record_request :: proc(rec: ^Provider_Rec, request: ^Block_Request) {
	rec.last_id = request.id
	rec.last_selected = request.selected
	rec.last_from = request.marker_from
	rec.last_to = request.marker_to
	rec.last_slot_y = request.media.slot.y
	rec.last_slot_h = request.media.slot.height
	rec.last_renderer = request.renderer
	rec.last_clip = request.media.clip
	rec.last_clip_px = request.media.clip_px
	rec.last_logical = request.media.logical
	rec.last_pixels = request.media.pixels
	rec.last_scale = request.media.scale
}

// Recording-only provider for direct Media_Draw probes: it draws nothing, so
// an unselected Drawn result must settle without touching the encoder.
record_only_image :: proc(user: rawptr, request: ^Block_Request, image: rich.Image) -> Provider_Result {
	rec := (^Provider_Rec)(user)
	rec.image_calls += 1
	record_request(rec, request)
	rec.last_src = image.src
	return .Drawn
}

record_only_video :: proc(user: rawptr, request: ^Block_Request, video: rich.Video) -> Provider_Result {
	rec := (^Provider_Rec)(user)
	rec.video_calls += 1
	record_request(rec, request)
	rec.last_src = video.src
	return .Drawn
}

record_only_canvas :: proc(user: rawptr, request: ^Block_Request, canvas: rich.Canvas) -> Provider_Result {
	_ = canvas
	rec := (^Provider_Rec)(user)
	rec.canvas_calls += 1
	record_request(rec, request)
	return .Drawn
}

record_only_custom :: proc(user: rawptr, request: ^Block_Request, custom: rich.Custom) -> Provider_Result {
	_ = custom
	rec := (^Provider_Rec)(user)
	rec.custom_calls += 1
	record_request(rec, request)
	return .Drawn
}

record_image :: proc(user: rawptr, request: ^Block_Request, image: rich.Image) -> Provider_Result {
	rec := (^Provider_Rec)(user)
	rec.image_calls += 1
	record_request(rec, request)
	rec.last_src = image.src
	if rec.fail_image {
		return .Failed
	}
	// Patterned provider: 10pt stripes anchored at the full slot top, so
	// band phase is fixed by the slot, not by the clip.
	slot := request.media.slot
	for band in 0 ..< 2 {
		color: [4]f32 = {0, 1, 0, 1} if band == 0 else {0, 0, 1, 1}
		bound := gpu.Rect{slot.x, slot.y + f64(band) * 10, slot.width, 10}
		if !emit_block_quad(request, bound, color) {
			return .Failed
		}
	}
	return .Drawn
}

rp_color :: proc() -> [4]f32 {
	return {0, 1, 0, 1}
}

render_surface :: proc(t: ^testing.T, fixture: ^gt.Fixture, s: ^Surface, w: int, h: int, scale: int) -> (img: Image, ok: bool) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	pixels := [2]int{w * scale, h * scale}
	tr := new(rf.Frame, context.temp_allocator)
	if !testing.expect_value(t, rf.begin(tr, fixture, pixels), gt.Status.Ok) {
		return
	}
	defer rf.release(tr)
	clear := gpu.Clear_Color{f64(CLEAR[0]), f64(CLEAR[1]), f64(CLEAR[2]), f64(CLEAR[3])}
	dst := Target{gt.renderer(fixture), tr.cmd, tr.pass, pixels, {f64(w), f64(h)}}
	seq, err := surface_encode_published(s, dst, clear, 1)
	if !testing.expectf(t, err == .None && seq != 0, "surface_encode_published: %v seq=%d", err, seq) {
		return
	}
	if !testing.expect_value(t, gt.stage_bgra(&tr.work, tr.size), gt.Status.Ok) ||
	   !testing.expect_value(t, gt.commit(&tr.work), gt.Status.Ok) {
		testing.expect_value(t, surface_abandoned(s, seq), rp.Error.None)
		return
	}
	tr.submitted = true
	testing.expect_value(t, surface_poll_window(s, {submitted = 1}), rp.Error.Busy)
	status_ok := testing.expect_value(t, gt.wait(&tr.work), gt.Status.Ok)
	testing.expect_value(t, surface_poll_window(s, {submitted = 1, finished = 1, completed = 1, settled = true}), rp.Error.None)
	testing.expect_value(t, s.draw.sequence, u64(0))
	if !status_ok {
		return
	}
	bytes, tst := gt.take_bgra(&tr.work, context.temp_allocator)
	if !testing.expect_value(t, tst, gt.Status.Ok) {
		return
	}
	if !testing.expect_value(t, len(bytes), pixels.x * pixels.y * 4) {
		return
	}
	for i := 0; i < len(bytes); i += 4 {
		bytes[i], bytes[i + 2] = bytes[i + 2], bytes[i]
	}
	return Image{w = pixels.x, h = pixels.y, px = bytes}, true
}

pixel_is :: proc(img: Image, x, y: int, rgb: [3]int) -> bool {
	o := 4 * (y * img.w + x)
	return int(img.px[o]) == rgb[0] && int(img.px[o + 1]) == rgb[1] && int(img.px[o + 2]) == rgb[2]
}

@(test)
surface_typed_providers_fallback_outline_and_poisoning :: proc(t: ^testing.T) {
	// Pure dispatch decisions before any GPU work.
	probe_img := rich.Rich_Element{id = 1, media = rich.Image{src = "x"}}
	testing.expect_value(t, provider_action_for(Providers{}, probe_img), provider_action.Placeholder)
	testing.expect_value(t, provider_action_for(Providers{image = record_image}, probe_img), provider_action.Call_Image)
	bad_el := rich.Rich_Element{id = 2}
	testing.expect_value(t, provider_action_for(Providers{}, bad_el), provider_action.Failed)
	// Every concrete kind dispatches only to its own typed proc; a proc for
	// a different kind must not cover it.
	probe_vid := rich.Rich_Element{id = 11, media = rich.Video{src = "v"}}
	probe_can := rich.Rich_Element{id = 12, media = rich.Canvas{}}
	probe_cus := rich.Rich_Element{id = 13, media = rich.Custom{}}
	testing.expect_value(t, provider_action_for(Providers{}, probe_vid), provider_action.Placeholder)
	testing.expect_value(t, provider_action_for(Providers{image = record_image}, probe_vid), provider_action.Placeholder)
	testing.expect_value(t, provider_action_for(Providers{video = record_only_video}, probe_vid), provider_action.Call_Video)
	testing.expect_value(t, provider_action_for(Providers{}, probe_can), provider_action.Placeholder)
	testing.expect_value(t, provider_action_for(Providers{canvas = record_only_canvas}, probe_can), provider_action.Call_Canvas)
	testing.expect_value(t, provider_action_for(Providers{}, probe_cus), provider_action.Placeholder)
	testing.expect_value(t, provider_action_for(Providers{custom = record_only_custom}, probe_cus), provider_action.Call_Custom)
	testing.expect_value(t, provider_action_for(Providers{image = record_image, video = record_only_video, canvas = record_only_canvas, custom = record_only_custom}, bad_el), provider_action.Failed)

	// Emit guards fail closed before any GPU call: nil request, renderer or
	// encoder is a failure, a zero-size bounds is a no-op success, and an
	// unselected outline needs no encoder at all.
	{
		dummy_r: gpu.Renderer
		dummy_e: gpu.Encoder
		guard_req := Block_Request{renderer = &dummy_r, encoder = &dummy_e}
		guard_req.media.clip = {1, 1, 10, 10}
		testing.expect(t, !emit_block_quad(nil, {0, 0, 5, 5}, PLACEHOLDER_COLOR))
		no_renderer := guard_req
		no_renderer.renderer = nil
		testing.expect(t, !emit_block_quad(&no_renderer, {0, 0, 5, 5}, PLACEHOLDER_COLOR))
		no_encoder := guard_req
		no_encoder.encoder = nil
		testing.expect(t, !emit_block_quad(&no_encoder, {0, 0, 5, 5}, PLACEHOLDER_COLOR))
		testing.expect(t, emit_block_quad(&guard_req, {0, 0, 0, 5}, PLACEHOLDER_COLOR), "zero width is a no-op")
		testing.expect(t, emit_block_quad(&guard_req, {0, 0, 5, 0}, PLACEHOLDER_COLOR), "zero height is a no-op")
		testing.expect(t, !emit_placeholder(&no_encoder), "placeholder without encoder fails closed")
		testing.expect(t, emit_selected_outline(&no_encoder), "unselected outline is a no-op")
		selected_req := guard_req
		selected_req.selected = true
		selected_req.encoder = nil
		testing.expect(t, !emit_selected_outline(&selected_req), "selected outline without encoder fails closed")
	}

	h: host.Host
	testing.expect_value(t, host.host_init(&h), host.Error.None)
	defer host.host_destroy(&h)
	body := "a￼b￼c"
	store: rich.Rich_Store
	rich.store_init(&store)
	defer rich.store_destroy(&store)
	items := []rich.Rich_Element{
		{id = 3, pos = 1, display = .Block, media = rich.Image{src = "img"}, metrics = {width = 30, height = 20}},
		{id = 4, pos = 5, display = .Block, media = rich.Video{src = "clip", duration_ms = 100}, metrics = {width = 30, height = 20}},
	}
	testing.expect_value(t, rich.store_restore(&store, body, nil, nil, items), rich.Error.None)
	testing.expect_value(t, host.bind(&h, dv.Rich_Source{text = body, store = &store}).err, host.Error.None)
	rich.store_destroy(&store) // dispatch reads the Host clone
	testing.expect_value(t, host.set_selection16(&h, {location = 1, length = 1}, false).err, host.Error.None)

	fixture: gt.Fixture
	if !testing.expect_value(t, gt.init(&fixture), gt.Status.Ok) {
		return
	}
	defer testing.expect_value(t, gt.destroy(&fixture), gt.Status.Ok)
	renderer := gt.renderer(&fixture)
	tp: text.Painter
	if e := text.painter_init(&tp, renderer); !testing.expectf(t, e == .None, "text.painter_init: %v", e) {
		return
	}
	defer text.painter_destroy(&tp)

	rec: Provider_Rec
	s: Surface
	testing.expect_value(t, surface_init(&s, &h, Providers{user = &rec, image = record_image}), Error.None)
	defer surface_destroy(&s)
	testing.expect_value(t, surface_init(&s, &h), Error.Layout)
	testing.expect_value(t, surface_attach(&s, renderer, &tp), Error.None)
	testing.expect_value(t, surface_attach(&s, renderer, &tp), Error.Bad_Input)
	testing.expect_value(t, surface_resize(&s, 100, 60, 1), Error.None)
	surface_set_fit(&s, true)
	stamp, perr := surface_prepare_published(&s)
	testing.expect_value(t, perr, Error.None)
	// Geometry below comes from the Host's published slots, not hand-written rects.
	slots, slots_ok := host.media_slots(&h)
	testing.expect(t, slots_ok && len(slots) == 2)
	if !slots_ok || len(slots) != 2 {
		return
	}
	slot0, slot1 := slots[0], slots[1]
	testing.expect(t, slot0.id == 3 && slot0.w == 30 && slot0.h == 20 && slot0.y > 0)
	testing.expect(t, slot1.id == 4 && slot1.w == 30 && slot1.h == 20 && slot1.y == slot0.y + 20)
	y0 := int(slot0.y)
	y1 := int(slot1.y)
	frame0, frame_ok := surface_frame(&s)
	testing.expect(t, frame_ok)
	found_media := 0
	for target in frame0.targets {
		if target.kind == .Media {
			found_media += 1
			testing.expect(t, target.box == lasso.Box{0, i32(math.floor(slot0.y)), 30, i32(math.ceil(slot0.y + 20))} || target.id == 4)
		}
	}
	testing.expect_value(t, found_media, 2)
	_ = stamp

	for scale in ([2]int{1, 2}) {
		img, ok := render_surface(t, &fixture, &s, 100, 60, scale)
		if !ok {
			return
		}
		testing.expect(t, pixel_is(img, 15 * scale, (y0 + 5) * scale, {0, 255, 0}), "image provider quad")
		testing.expect(t, pixel_is(img, 15 * scale, (y0 + 15) * scale, {0, 0, 255}), "pattern second band anchored at slot top")
		testing.expect(t, pixel_is(img, 0, y0 * scale, {0, 0, 0}), "selected outline corner")
		testing.expect(t, pixel_is(img, 15 * scale, (y1 + 5) * scale, {255, 0, 255}), "nil video provider placeholder")
		testing.expect(t, is_clear(img, 35 * scale, (y0 + 5) * scale), "clear right of image slot")
		testing.expect(t, is_clear(img, 35 * scale, (y1 + 5) * scale), "clear right of placeholder slot")
		testing.expect(t, is_clear(img, 90 * scale, 5 * scale), "clear beyond text row")
	}
	testing.expect_value(t, rec.image_calls, 2)
	testing.expect(t, rec.last_id == 3 && rec.last_selected && rec.last_from == 1 && rec.last_to == 4 && rec.last_src == "img" &&
		rec.last_slot_y == slot0.y && rec.last_slot_h == slot0.h)

	// A Failed result poisons the encode: no sequence, Surface idle, and a
	// later encode with the provider healed succeeds again.
	rec.fail_image = true
	{
		pool := NS.AutoreleasePool.alloc()->init()
		defer pool->drain()
		tr := new(rf.Frame, context.temp_allocator)
		if !testing.expect_value(t, rf.begin(tr, &fixture, {100, 60}), gt.Status.Ok) {
			return
		}
		defer rf.release(tr)
		clear := gpu.Clear_Color{f64(CLEAR[0]), f64(CLEAR[1]), f64(CLEAR[2]), f64(CLEAR[3])}
		dst := Target{gt.renderer(&fixture), tr.cmd, tr.pass, {100, 60}, {100, 60}}
		seq, serr := surface_encode_published(&s, dst, clear, 1)
		testing.expect(t, seq == 0 && serr == .Encode)
		testing.expect_value(t, s.draw.sequence, u64(0))
	}
	rec.fail_image = false
	healed, healed_ok := render_surface(t, &fixture, &s, 100, 60, 1)
	testing.expect(t, healed_ok && pixel_is(healed, 15, y0 + 5, {0, 255, 0}))
	testing.expect_value(t, rec.image_calls, 4)
	sstats, sstats_ok := surface_stats(&s)
	testing.expect(t, sstats_ok && sstats.shaped_lines == 1 && sstats.panels_encoded >= 6 &&
		sstats.provider_calls >= 5 && sstats.provider_fallbacks >= 3 &&
		sstats.glyph_misses > 0 && sstats.glyph_uploads > 0)

	// Detach is blocked while a draw is outstanding, then succeeds after
	// abandonment; destroy is idempotent afterwards.
	{
		pool := NS.AutoreleasePool.alloc()->init()
		defer pool->drain()
		tr := new(rf.Frame, context.temp_allocator)
		if !testing.expect_value(t, rf.begin(tr, &fixture, {100, 60}), gt.Status.Ok) {
			return
		}
		defer rf.release(tr)
		clear := gpu.Clear_Color{f64(CLEAR[0]), f64(CLEAR[1]), f64(CLEAR[2]), f64(CLEAR[3])}
		dst := Target{gt.renderer(&fixture), tr.cmd, tr.pass, {100, 60}, {100, 60}}
		seq, serr := surface_encode_published(&s, dst, clear, 1)
		testing.expect(t, seq != 0 && serr == .None)
		testing.expect_value(t, surface_detach(&s), Error.Busy)
		testing.expect_value(t, surface_destroy(&s), Error.Busy)
		testing.expect_value(t, surface_abandoned(&s, seq), rp.Error.None)
	}
	// Media hit testing through the published slots: nearer endpoint by x,
	// marker selection on pointer down, and exact marker bounds.
	hit_slot, hit_ok := surface_media_at_point(&s, 15, slot1.y + 5)
	testing.expect(t, hit_ok && hit_slot.id == 4)
	_, miss_ok := surface_media_at_point(&s, 35, slot1.y + 5)
	testing.expect(t, !miss_ok)
	left_u, left_ok := surface_character_index16(&s, 5, slot1.y + 5)
	right_u, right_ok := surface_character_index16(&s, 25, slot1.y + 5)
	testing.expect(t, left_ok && left_u == 3 && right_ok && right_u == 4)
	bx0, by0, bx1, by1, media_actual, bounds_ok := surface_bounds16(&s, {location = 3, length = 1})
	testing.expect(t, bounds_ok && bx0 == 0 && by0 == slot1.y && bx1 == 30 && by1 == slot1.y + 20 && media_actual.location == 3 && media_actual.length == 1)
	// Text bounds from the per-line plans: first letter and the caret at 0.
	tx0, ty0, tx1, ty1, text_actual, text_ok := surface_bounds16(&s, {location = 0, length = 1})
	testing.expect(t, text_ok && tx0 == 0 && tx1 > tx0 && ty0 == 0 && ty1 > ty0 && text_actual.location == 0 && text_actual.length == 1)
	cx0, cy0, cx1, cy1, caret_actual, caret_ok := surface_bounds16(&s, {location = 0, length = 0})
	testing.expect(t, caret_ok && cx0 == 0 && cx1 == 0 && cy1 > cy0 && caret_actual.location == 0 && caret_actual.length == 0)
	// Per-line hit testing agrees with the published rows.
	text_idx, text_idx_ok := surface_index_at_point(&s, tx0 + (tx1 - tx0) * 0.25, (ty0 + ty1) * 0.5)
	testing.expect(t, text_idx_ok && text_idx == 0)
	pointer_r := surface_pointer(&s, host.Pointer_Phase.Down, 15, slot1.y + 5)
	testing.expect(t, pointer_r.err == .None && pointer_r.consumed)
	picked, picked_ok := host.selected_text(&h)
	testing.expect(t, picked_ok && picked == "￼")
	// Text Shift-click extends from the drag anchor (never collapses to it).
	shift_r := surface_pointer(&s, host.Pointer_Phase.Down, 2, 5, true)
	testing.expect(t, shift_r.err == .None && shift_r.consumed)
	ext_text, _ := host.selected_text(&h)
	testing.expect_value(t, ext_text, "a￼b")
	testing.expect_value(t, surface_pointer(&s, host.Pointer_Phase.Down, 90, 5).err, host.Error.None)
	testing.expect_value(t, surface_pointer(&s, host.Pointer_Phase.Up, 90, 5).err, host.Error.None)
	// Re-anchor at the first character and publish the changed selection
	// before hit-testing the next media slot.
	testing.expect_value(t, surface_pointer(&s, host.Pointer_Phase.Down, 2, 5).err, host.Error.None)
	_, refresh_err := surface_prepare_published(&s)
	testing.expect_value(t, refresh_err, Error.None)
	fwd_r := surface_pointer(&s, host.Pointer_Phase.Down, 15, slot1.y + 5, true)
	testing.expect_value(t, fwd_r.err, host.Error.None)
	fwd_text, _ := host.selected_text(&h)
	testing.expect_value(t, fwd_text, "a￼b￼")

	released := surface_pointer(&s,host.Pointer_Phase.Up,15,slot1.y + 5)
	held,_ := host.selected_text(&h)
	testing.expect(t,released.consumed && !s.has_anchor && held == fwd_text && len(held) > 0)

	// Restore the video-only selection used by the provider and clip probes.
	testing.expect_value(t, host.set_selection16(&h, {location = 3, length = 1}, false).err, host.Error.None)
	_, refresh_err = surface_prepare_published(&s)
	testing.expect_value(t, refresh_err, Error.None)

	// Direct Media_Draw regression probes (the deps failure that stopped the
	// previous run): surface_media_draw must satisfy rp.Media_Proc exactly,
	// copy the embedded Media_Request, prefer draw.renderer over the Surface
	// context renderer, and fail closed on stale or nil state before any
	// provider dispatch. The recording provider draws nothing and the image
	// element is unselected here (selection is the video marker), so no GPU
	// encoder is touched; the unknown-id probe uses a nil encoder, which the
	// placeholder path must reject before emitting.
	{
		probe: rp.Media_Proc = surface_media_draw
		testing.expect(t, probe != nil)
		dummy_owner: gpu.Renderer
		dummy := &dummy_owner
		saved_providers := s.providers
		saved_epoch := s.prepared_epoch
		saved_ctx_renderer := s.media_ctx.renderer
		s.providers = Providers{user = &rec, image = record_only_image}
		slot := gpu.Rect{2, 3, 30, 20}
		clip := gpu.Rect{9, 9, 11, 13}
		clip_px := gpu.Pixel_Box{18, 18, 40, 44}
		req := rp.Media_Request {
			id      = 3,
			slot    = slot,
			clip    = clip,
			clip_px = clip_px,
			logical = {100, 60},
			pixels  = {200, 120},
			scale   = {2, 2},
		}
		draw := rp.Media_Draw{request = req, renderer = renderer}
		calls0, pcalls0 := rec.image_calls, s.provider_calls
		s.media_ctx.renderer = dummy
		testing.expect(t, probe(rawptr(&s.media_ctx), nil, &draw))
		testing.expect_value(t, rec.image_calls, calls0 + 1)
		testing.expect_value(t, s.provider_calls, pcalls0 + 1)
		testing.expect(t, rec.last_renderer == renderer, "draw renderer must win over context renderer")
		testing.expect(t, rec.last_clip == clip && rec.last_clip_px == clip_px &&
			rec.last_logical == ([2]f64{100, 60}) && rec.last_pixels == ([2]int{200, 120}) &&
			rec.last_scale == ([2]f64{2, 2}) && rec.last_slot_y == slot.y && rec.last_slot_h == slot.height &&
			!rec.last_selected && rec.last_id == 3 && rec.last_from == 1 && rec.last_to == 4,
			"embedded Media_Request must be copied into Block_Request")
		draw.renderer = nil
		testing.expect(t, probe(rawptr(&s.media_ctx), nil, &draw) && rec.last_renderer == dummy,
			"nil draw renderer must fall back to context renderer")
		s.media_ctx.renderer = nil
		testing.expect(t, probe(rawptr(&s.media_ctx), nil, &draw) && rec.last_renderer == nil,
			"both renderers nil must still settle an unselected recording provider")
		calls1, pcalls1 := rec.image_calls, s.provider_calls
		s.prepared_epoch = saved_epoch + 1
		testing.expect(t, !probe(rawptr(&s.media_ctx), nil, &draw), "stale epoch must fail closed")
		testing.expect_value(t, rec.image_calls, calls1)
		testing.expect_value(t, s.provider_calls, pcalls1 + 1)
		s.prepared_epoch = saved_epoch
		pcalls2 := s.provider_calls
		testing.expect(t, !surface_media_draw(nil, nil, &draw))
		testing.expect(t, !surface_media_draw(rawptr(&s.media_ctx), nil, nil))
		empty_ctx: media_context
		testing.expect(t, !surface_media_draw(rawptr(&empty_ctx), nil, &draw))
		testing.expect_value(t, s.provider_calls, pcalls2)
		fb0, calls2 := s.provider_fallbacks, rec.image_calls
		s.media_ctx.renderer = dummy
		bad_draw := rp.Media_Draw {
			request  = rp.Media_Request{id = 999, slot = slot, clip = clip, logical = {100, 60}, pixels = {200, 120}, scale = {2, 2}},
			renderer = dummy,
		}
		testing.expect(t, !probe(rawptr(&s.media_ctx), nil, &bad_draw),
			"unknown id with nil encoder must fail closed")
		testing.expect_value(t, s.provider_fallbacks, fb0 + 1)
		testing.expect_value(t, rec.image_calls, calls2)
		// Video dispatch through the same Media_Draw entry: the video
		// element (id 4, marker bytes 5..8) is the current selection, so a
		// Drawn result still fails closed when the selected outline has no
		// encoder to emit into. The typed proc must run exactly once.
		{
			s.providers = Providers{user = &rec, video = record_only_video}
			s.media_ctx.renderer = dummy
			vid_draw := rp.Media_Draw {
				request  = rp.Media_Request{id = 4, slot = slot, clip = clip, clip_px = clip_px, logical = {100, 60}, pixels = {200, 120}, scale = {2, 2}},
				renderer = dummy,
			}
			vcalls0, vpcalls0 := rec.video_calls, s.provider_calls
			testing.expect(t, !probe(rawptr(&s.media_ctx), nil, &vid_draw),
				"selected video Drawn without encoder must fail closed at the outline")
			testing.expect_value(t, rec.video_calls, vcalls0 + 1)
			testing.expect_value(t, s.provider_calls, vpcalls0 + 1)
			testing.expect(t, rec.last_id == 4 && rec.last_selected && rec.last_from == 5 && rec.last_to == 8 && rec.last_src == "clip" &&
				rec.last_renderer == dummy && rec.last_clip == clip,
				"video Block_Request must carry the embedded request and selection")
			// With no video proc the same element takes the placeholder
			// path, which also fails closed without an encoder and must
			// not call the video proc.
			s.providers = Providers{user = &rec, image = record_only_image}
			fb1 := s.provider_fallbacks
			testing.expect(t, !probe(rawptr(&s.media_ctx), nil, &vid_draw),
				"nil video provider placeholder without encoder must fail closed")
			testing.expect_value(t, rec.video_calls, vcalls0 + 1)
			testing.expect_value(t, s.provider_fallbacks, fb1 + 1)
		}
		s.providers = saved_providers
		s.prepared_epoch = saved_epoch
		s.media_ctx.renderer = saved_ctx_renderer
	}

	// Changing style with unchanged text must invalidate the retained line.
	{
		l: Layout
		if !testing.expect(t, plans_begin(&l, 1)) { return }
		defer plans_clear(&l)
		k := &l.cache_keys[0]
		body := []u8{'x'}
		spans := []rich.Rich_Span{{from = 0, to = 1, bold = {true, false}}}
		shape_store(k, body, spans, nil, nil)
		testing.expect(t, shape_matches(k, body, spans, nil, nil))
		spans[0].bold.value = true
		testing.expect(t, !shape_matches(k, body, spans, nil, nil))
	}
	// Growing the pointer array and evicting younger labels must keep
	// the pinned sprite alive until draw retirement.
	{
		tmp: Surface
		c := &tmp.overlay
		c.entries = make([dynamic]^Sprite_Entry, 0, 1)
		defer overlay_destroy(c)
		first := new(Sprite_Entry)
		first.pinned, first.cost = true, 1
		append(&c.entries, first)
		c.bytes = 1
		for _ in 0 ..< 32 {
			e := new(Sprite_Entry)
			e.cost = 1
			append(&c.entries, e)
			c.bytes += 1
		}
		testing.expect(t, !overlay_evict(c, OVERLAY_MAX_BYTES))
		testing.expect(t, len(c.entries) == 1 && c.entries[0] == first)
		overlay_release_pins(&tmp)
		testing.expect(t, overlay_evict(c, OVERLAY_MAX_BYTES))
		testing.expect_value(t, c.bytes, 0)
	}
	// Eviction skips pinned entries wherever they sit (not only at the
	// head), accounts their cost out of the byte total, and refuses a
	// single entry larger than the whole cache without mutating anything.
	{
		c2: Overlay_Cache
		c2.entries = make([dynamic]^Sprite_Entry, 0, 3)
		defer overlay_destroy(&c2)
		keep_a := new(Sprite_Entry)
		keep_a.pinned, keep_a.cost = true, 2
		drop_b := new(Sprite_Entry)
		drop_b.cost = 2
		keep_c := new(Sprite_Entry)
		keep_c.pinned, keep_c.cost = true, 2
		append(&c2.entries, keep_a, drop_b, keep_c)
		c2.bytes = 6
		testing.expect(t, overlay_evict(&c2, OVERLAY_MAX_BYTES - 5))
		testing.expect(t, len(c2.entries) == 2 && c2.entries[0] == keep_a && c2.entries[1] == keep_c)
		testing.expect_value(t, c2.bytes, 4)
		testing.expect(t, !overlay_evict(&c2, OVERLAY_MAX_BYTES + 1))
		testing.expect(t, len(c2.entries) == 2 && c2.bytes == 4)
	}
	// Liang-Barsky clipping of the lasso overlay segments: exact cut
	// points on each edge, a diagonal entering through the corner region,
	// and wholly-outside / point segments.
	{
		cut_x0, cut_y0, cut_x1, cut_y1, cok := clip_segment(10, 10, 90, 50, 100, 100)
		testing.expect(t, cok && cut_x0 == 10 && cut_y0 == 10 && cut_x1 == 90 && cut_y1 == 50)
		_, _, _, _, cok = clip_segment(-20, 0, -10, 50, 100, 100)
		testing.expect(t, !cok, "segment wholly left of the pane")
		cut_x0, cut_y0, cut_x1, cut_y1, cok = clip_segment(-10, 5, 30, 5, 100, 100)
		testing.expect(t, cok && cut_x0 == 0 && cut_y0 == 5 && cut_x1 == 30 && cut_y1 == 5)
		cut_x0, cut_y0, cut_x1, cut_y1, cok = clip_segment(90, 5, 110, 5, 100, 100)
		testing.expect(t, cok && cut_x0 == 90 && cut_x1 == 100)
		cut_x0, cut_y0, cut_x1, cut_y1, cok = clip_segment(5, -10, 5, 30, 100, 100)
		testing.expect(t, cok && cut_x0 == 5 && cut_y0 == 0 && cut_y1 == 30)
		cut_x0, cut_y0, cut_x1, cut_y1, cok = clip_segment(-10, -10, 10, 30, 100, 100)
		testing.expect(t, cok && cut_x0 == 0 && cut_y0 == 10 && cut_x1 == 10 && cut_y1 == 30)
		cut_x0, cut_y0, cut_x1, cut_y1, cok = clip_segment(5, 5, 5, 5, 100, 100)
		testing.expect(t, cok && cut_x0 == 5 && cut_y0 == 5 && cut_x1 == 5 && cut_y1 == 5)
		_, _, _, _, cok = clip_segment(-5, 5, -5, 5, 100, 100)
		testing.expect(t, !cok, "point segment outside the pane")
		// Bottom-edge cut, both-end cuts, a reversed segment clipped at its
		// far end, a segment lying on the pane boundary, and a zero pane.
		cut_x0, cut_y0, cut_x1, cut_y1, cok = clip_segment(5, 90, 5, 110, 100, 100)
		testing.expect(t, cok && cut_x0 == 5 && cut_y0 == 90 && cut_x1 == 5 && cut_y1 == 100)
		cut_x0, cut_y0, cut_x1, cut_y1, cok = clip_segment(-32, 32, 96, 32, 64, 64)
		testing.expect(t, cok && cut_x0 == 0 && cut_y0 == 32 && cut_x1 == 64 && cut_y1 == 32)
		cut_x0, cut_y0, cut_x1, cut_y1, cok = clip_segment(32, -32, 32, 96, 64, 64)
		testing.expect(t, cok && cut_x0 == 32 && cut_y0 == 0 && cut_x1 == 32 && cut_y1 == 64)
		cut_x0, cut_y0, cut_x1, cut_y1, cok = clip_segment(30, 5, -10, 5, 100, 100)
		testing.expect(t, cok && cut_x0 == 30 && cut_y0 == 5 && cut_x1 == 0 && cut_y1 == 5)
		cut_x0, cut_y0, cut_x1, cut_y1, cok = clip_segment(-10, 0, 30, 0, 100, 100)
		testing.expect(t, cok && cut_x0 == 0 && cut_y0 == 0 && cut_x1 == 30 && cut_y1 == 0)
		_, _, _, _, cok = clip_segment(5, 5, 5, 5, 0, 0)
		testing.expect(t, !cok, "zero-size pane clips everything")
	}
	// Hop label suffixes copy runes (including multibyte) until depth or
	// the zero terminator, whichever comes first.
	{
		buf: [64]u8
		tgt := host.Hop_Target{depth = 2, label = {'a', 'é', 0}}
		testing.expect_value(t, hop_label_text(tgt, buf[:]), "aé")
		tgt = host.Hop_Target{depth = 0, label = {'a', 'b', 'c'}}
		testing.expect_value(t, hop_label_text(tgt, buf[:]), "")
		tgt = host.Hop_Target{depth = 3, label = {'a', 0, 'b'}}
		testing.expect_value(t, hop_label_text(tgt, buf[:]), "a")
		// A short buffer truncates the copied suffix, including at a
		// multibyte boundary already written.
		tgt = host.Hop_Target{depth = 3, label = {'a', 'b', 'c'}}
		testing.expect_value(t, hop_label_text(tgt, buf[:2]), "ab")
		tgt = host.Hop_Target{depth = 2, label = {'é', 'a', 0}}
		testing.expect_value(t, hop_label_text(tgt, buf[:2]), "é")
		testing.expect_value(t, hop_label_text(tgt, buf[:0]), "")
	}

	// Selection backgrounds merge only touching visual intervals: spaced
	// glyphs (as disjoint bidi pieces produce) stay separate rects, and
	// touching glyphs merge into one.
	{
		bs: Surface
		testing.expect_value(t, layout_init(&bs.layout), Error.None)
		defer layout_destroy(&bs.layout)
		testing.expect(t, plans_begin(&bs.layout, 1))
		bfont, bfst := t_.named_font("Helvetica")
		testing.expect_value(t, bfst, t_.Status.Ok)
		bopts := rl.Options{
			inputs = rl.Inputs{viewport = {0, 0, 200, 1 << 20}, wrap_width = 200, wrap = true},
			font = t_.Text_Style_Spec{size = FONT_SIZE, weight = 400, line_height = LINE_HEIGHT, family = bfont},
		}
		testing.expect_value(t, rl.build(&bs.layout.plans[0], &bs.layout.work, rl.Content{text = "abc"}, bopts), rl.Error.None)
		bview := rl.view(&bs.layout.plans[0])
		if testing.expect(t, len(bview.rows) == 1 && len(bview.rows[0].ime.glyphs) >= 3, "three glyphs shaped") {
			glyphs := bview.rows[0].ime.glyphs
			for gi in 0 ..< 3 {
				glyphs[gi].x0 = i32(gi) * 50
				glyphs[gi].x1 = i32(gi) * 50 + 5
			}
			bgs, bgs_ok := line_selection_backgrounds(&bs, 0, 0, 0, 3, nil)
			testing.expect(t, bgs_ok)
			defer delete(bgs)
			sel_rects := 0
			for bg in bgs {
				if bg.color == rl.DEFAULT_SELECTION {
					sel_rects += 1
				}
			}
			testing.expect_value(t, sel_rects, 3)
			for gi in 0 ..< 3 {
				glyphs[gi].x0 = i32(gi) * 5
				glyphs[gi].x1 = i32(gi) * 5 + 5
			}
			bgs2, bgs2_ok := line_selection_backgrounds(&bs, 0, 0, 0, 3, nil)
			testing.expect(t, bgs2_ok)
			defer delete(bgs2)
			sel_rects = 0
			for bg in bgs2 {
				if bg.color == rl.DEFAULT_SELECTION {
					sel_rects += 1
				}
			}
			testing.expect_value(t, sel_rects, 1)
		}
	}

	// Upstream reproduction (documented in implementation.md):
	// RL.layout_block passes viewport.w to push_block, so a 20pt block in a
	// 200pt viewport gets a 200pt raw media rect instead of its own width.
	{
		ws: rl.Workspace
		testing.expect_value(t, rl.workspace_init(&ws, context.allocator), rl.Error.None)
		defer rl.workspace_destroy(&ws)
		plan: rl.Plan
		defer rl.plan_destroy(&plan)
		font, fst := t_.named_font("Helvetica")
		testing.expect_value(t, fst, t_.Status.Ok)
		els := []rich.Rich_Element{{id = 9, pos = 1, display = .Block, media = rich.Image{src = "i"}, metrics = {width = 20, height = 10}}}
		content := rl.Content{text = "a￼b", elements = els}
		opts := rl.Options{
			inputs = rl.Inputs{viewport = {0, 0, 200, 1 << 20}, wrap_width = 200, wrap = true},
			font = t_.Text_Style_Spec{size = FONT_SIZE, weight = 400, line_height = LINE_HEIGHT, family = font},
		}
		testing.expect_value(t, rl.build(&plan, &ws, content, opts), rl.Error.None)
		pv := rl.view(&plan)
		testing.expect(t, len(pv.raw_media) >= 1 && pv.raw_media[0].rect.w == 200,
			"RL.layout_block width bug reproduced (viewport width used)")
	}
	// RL allocation faults: fail every recoverable allocation ordinal of
	// one rich_layout build in turn. Each injected failure must be
	// requested, and the same workspace/plan must rebuild cleanly once
	// the fault is removed (no poisoned plan is reused).
	{
		probe_font, probe_fst := t_.named_font("Helvetica")
		testing.expect_value(t, probe_fst, t_.Status.Ok)
		probe_content := rl.Content{text = "Hello wide world"}
		probe_opts := rl.Options{
			inputs = rl.Inputs{viewport = {0, 0, 200, 1 << 20}, wrap_width = 200, wrap = true},
			font = t_.Text_Style_Spec{size = FONT_SIZE, weight = 400, line_height = LINE_HEIGHT, family = probe_font},
		}
		nf := Native_Faulty{inner = context.allocator}
		baseline_ws: rl.Workspace
		testing.expect_value(t, rl.workspace_init(&baseline_ws, native_faulty_allocator(&nf)), rl.Error.None)
		baseline_plan: rl.Plan
		nf.count, nf.fail_at, nf.hit, nf.enabled = 0, 0, false, true
		testing.expect_value(t, rl.build(&baseline_plan, &baseline_ws, probe_content, probe_opts), rl.Error.None)
		total_build := nf.count
		testing.expect(t, total_build > 0, "RL build performs recoverable allocations")
		rl.plan_destroy(&baseline_plan)
		rl.workspace_destroy(&baseline_ws)
		surfaced_build := 0
		for ordinal in 1 ..= total_build {
			ws: rl.Workspace
			testing.expect_value(t, rl.workspace_init(&ws, native_faulty_allocator(&nf)), rl.Error.None)
			plan: rl.Plan
			nf.count, nf.fail_at, nf.hit, nf.enabled = 0, ordinal, false, true
			ferr := rl.build(&plan, &ws, probe_content, probe_opts)
			testing.expectf(t, nf.hit, "RL build ordinal %d was never requested", ordinal)
			if ferr != .None {
				surfaced_build += 1
			}
			nf.enabled = false
			testing.expect_value(t, rl.build(&plan, &ws, probe_content, probe_opts), rl.Error.None)
			testing.expect(t, len(rl.view(&plan).rows) > 0, "RL rebuild after fault shapes rows")
			rl.plan_destroy(&plan)
			rl.workspace_destroy(&ws)
		}
		testing.expectf(t, surfaced_build > 0, "no RL build ordinal surfaced an allocation error")
	}
	// Clip-edge pattern phase: shrink the pane to 30pt so the image slot
	// (y0..y0+20) is cut at its first band bottom and the placeholder slot
	// falls entirely below the pane. Bands stay anchored at the full slot.
	testing.expect_value(t, surface_resize(&s, 100, 30, 1), Error.None)
	_, clip_err := surface_prepare_published(&s)
	testing.expect_value(t, clip_err, Error.None)
	// Resizing a bottom-pinned view follows its last line. Reset the scroll
	// explicitly to probe the upper clip in document coordinates.
	testing.expect_value(t, host.scroll_to(&h, 0), host.Error.None)
	_, clip_err = surface_prepare_published(&s)
	testing.expect_value(t, clip_err, Error.None)
	clipped, clipped_ok := render_surface(t, &fixture, &s, 100, 30, 1)
	if clipped_ok {
		testing.expect(t, pixel_is(clipped, 15, y0 + 5, {0, 255, 0}), "clip-edge first band")
		testing.expect(t, pixel_is(clipped, 15, 29, {0, 255, 0}), "clip-edge phase at pane bottom")
		magenta := 0
		for yy in 0 ..< clipped.h {
			for xx in 0 ..< clipped.w {
				if pixel_is(clipped, xx, yy, {255, 0, 255}) {
					magenta += 1
				}
			}
		}
		testing.expect_value(t, magenta, 0)
	}

	// Keep the entire text row offscreen. A full-height viewport would
	// clamp this request to zero and never exercise the fractional edge.
	testing.expect_value(t, surface_resize(&s, 100, 24, 1), Error.None)
	fractional_top := f32(y0) + 0.5
	testing.expect_value(t, host.scroll_to(&h, fractional_top), host.Error.None)
	_, frac_err := surface_prepare_published(&s)
	testing.expect_value(t, frac_err, Error.None)
	actual_scroll, scroll_ok := host.scroll_top(&h)
	testing.expect(t, scroll_ok && actual_scroll == fractional_top, "fractional scroll was clamped")
	frac_frame, frac_frame_ok := surface_frame(&s)
	testing.expect(t, frac_frame_ok)
	media_count := 0
	for target in frac_frame.targets {
		if target.kind != .Media {continue}
		media_count += 1
		if target.id == 3 {
			testing.expect_value(t, target.box, lasso.Box{0, 0, 30, 20})
		} else {
			testing.expect_value(t, target.id, 4)
			testing.expect_value(t, target.box, lasso.Box{0, 20, 30, 24})
		}
	}
	testing.expect_value(t, media_count, 2)
	frac, frac_ok := render_surface(t, &fixture, &s, 100, 24, 1)
	if frac_ok {
		check_media_preview(t, &fixture, &s, frac, 1)
		testing.expect(t, pixel_is(frac, 15, 5, {0, 255, 0}), "fractional scroll media band")
		testing.expect(t, pixel_is(frac, 15, 19, {0, 0, 255}), "fractional scroll media second band at snapped bottom")
	}
	{
		stats_before, _ := surface_stats(&s)
		testing.expect_value(t, host.scroll_to(&h, f32(y0) + 1), host.Error.None)
		_, warm_err := surface_prepare_published(&s)
		testing.expect_value(t, warm_err, Error.None)
		stats_after, _ := surface_stats(&s)
		testing.expect(t, stats_after.fast_reuses > stats_before.fast_reuses, "scroll-only prepare took the warm fast path")
		testing.expect_value(t, stats_after.shaped_lines, stats_before.shaped_lines)
		testing.expect_value(t, stats_after.lines_compared, stats_before.lines_compared)
		warmed, warmed_ok := render_surface(t, &fixture, &s, 100, 24, 1)
		if warmed_ok {
			testing.expect(t, pixel_is(warmed, 15, 4, {0, 255, 0}), "warm path media at snapped top after one pixel of scroll")
		}
	}

	// host.search and host.invalidate bump row_revision and free the Host
	// layout behind the Surface's back. The next published prepare must
	// fall back to the cold path (retained shapes, restaged index), not
	// fail with Error.Layout from the warm fast path.
	{
		stats_pre_search, _ := surface_stats(&s)
		count, sres := host.search(&h, "b")
		testing.expect(t, sres.err == host.Error.None && count == 1, "search for b")
		search_stamp, search_err := surface_prepare_published(&s)
		testing.expect_value(t, search_err, Error.None)
		_, search_live := host.frame(&h, search_stamp)
		testing.expect(t, search_live, "stamp live after search cold fallback")
		stats_post_search, _ := surface_stats(&s)
		testing.expect_value(t, stats_post_search.fast_reuses, stats_pre_search.fast_reuses)
		// An identical query retires nothing: the next prepare still
		// succeeds with a live stamp and reshapes no line.
		count2, sres2 := host.search(&h, "b")
		testing.expect(t, sres2.err == host.Error.None && count2 == 1 && !sres2.redraw, "identical search is a no-op")
		again_stamp, again_err := surface_prepare_published(&s)
		testing.expect_value(t, again_err, Error.None)
		_, again_live := host.frame(&h, again_stamp)
		testing.expect(t, again_live, "stamp live after identical search")
		stats_again, _ := surface_stats(&s)
		testing.expect_value(t, stats_again.shaped_lines, stats_post_search.shaped_lines)
		testing.expect_value(t, host.invalidate(&h), host.Error.None)
		inv_stamp, inv_err := surface_prepare_published(&s)
		testing.expect_value(t, inv_err, Error.None)
		_, inv_live := host.frame(&h, inv_stamp)
		testing.expect(t, inv_live, "stamp live after invalidate cold fallback")
		stats_post_inv, _ := surface_stats(&s)
		testing.expect_value(t, stats_post_inv.fast_reuses, stats_again.fast_reuses)
		testing.expect_value(t, host.invalidate_rows(&h), host.Error.None)
		inv_rows_stamp, inv_rows_err := surface_prepare_published(&s)
		testing.expect_value(t, inv_rows_err, Error.None)
		_, inv_rows_live := host.frame(&h, inv_rows_stamp)
		testing.expect(t, inv_rows_live, "stamp live after invalidate_rows cold fallback")
		stats_post_inv_rows, _ := surface_stats(&s)
		testing.expect_value(t, stats_post_inv_rows.fast_reuses, stats_post_inv.fast_reuses)
		// Search marks paint after the cold restage: a byte inside the
		// search hit must differ from the clear colour at 1x.
		search_img, search_ok := render_surface(t, &fixture, &s, 100, 24, 1)
		if search_ok {
			non_clear := false
			for yy in 0 ..< search_img.h {
				for xx in 0 ..< search_img.w {
					if !is_clear(search_img, xx, yy) {
						non_clear = true
					}
				}
			}
			testing.expect(t, non_clear, "searched text paints after cold restage")
		}
	}

	// Scale-only resize (1x -> 2x, same logical size): the old Host stamp
	// is retired immediately by configure in surface_resize, the geometry
	// epoch (stamp.revision / row_revision) advances, no line is reshaped,
	// and the 2x readback succeeds through the published path.
	{
		old_stamp := s.stamp
		_, old_live := host.frame(&h, old_stamp)
		testing.expect(t, old_live, "stamp live before scale resize")
		stats_scale0, _ := surface_stats(&s)
		testing.expect_value(t, surface_resize(&s, 100, 24, 2), Error.None)
		_, retired_live := host.frame(&h, old_stamp)
		testing.expect(t, !retired_live, "scale-only resize retires old stamp immediately")
		new_stamp, scale_err := surface_prepare_published(&s)
		testing.expect_value(t, scale_err, Error.None)
		testing.expect(t, new_stamp.revision > old_stamp.revision, "geometry epoch advances on scale change")
		stats_scale1, _ := surface_stats(&s)
		testing.expect_value(t, stats_scale1.shaped_lines, stats_scale0.shaped_lines)
		scale_img, scale_ok := render_surface(t, &fixture, &s, 100, 24, 2)
		if scale_ok {
			check_media_preview(t, &fixture, &s, scale_img, 2)
			// First media band (green) at its snapped top: scroll is
			// y0+1, so the band covers panel y -1..9 (px y 8 at 2x).
			testing.expect(t, pixel_is(scale_img, 30, 8, {0, 255, 0}),
				"2x readback after scale-only resize")
		}
		// Resizing to the same scale retires nothing at the Host: the
		// live stamp survives until the next prepare republishes.
		testing.expect_value(t, surface_resize(&s, 100, 24, 2), Error.None)
		_, same_scale_live := host.frame(&h, new_stamp)
		testing.expect(t, same_scale_live, "same-scale resize does not retire the Host stamp")
		// Scaling back 2x -> 1x retires again, advances the epoch again,
		// still reshapes nothing, and reads back at 1x.
		testing.expect_value(t, surface_resize(&s, 100, 24, 1), Error.None)
		_, back_retired := host.frame(&h, new_stamp)
		testing.expect(t, !back_retired, "scale back to 1x retires the 2x stamp immediately")
		back_stamp, back_err := surface_prepare_published(&s)
		testing.expect_value(t, back_err, Error.None)
		testing.expect(t, back_stamp.revision > new_stamp.revision, "geometry epoch advances on scale back")
		stats_back, _ := surface_stats(&s)
		testing.expect_value(t, stats_back.shaped_lines, stats_scale0.shaped_lines)
		back_img, back_ok := render_surface(t, &fixture, &s, 100, 24, 1)
		if back_ok {
			testing.expect(t, pixel_is(back_img, 15, 4, {0, 255, 0}),
				"1x readback after scale back to 1x")
		}
		// A width-only change takes the same configure retirement: the
		// live stamp dies at resize and the next prepare republishes live.
		testing.expect_value(t, surface_resize(&s, 120, 24, 1), Error.None)
		_, width_retired := host.frame(&h, back_stamp)
		testing.expect(t, !width_retired, "width-only resize retires old stamp immediately")
		width_stamp, width_err := surface_prepare_published(&s)
		testing.expect_value(t, width_err, Error.None)
		_, width_live := host.frame(&h, width_stamp)
		testing.expect(t, width_live, "stamp live after width resize prepare")
	}

	// Whitespace-only selection: a shaped row whose selected bytes carry
	// no IME glyphs must still emit a positive-width selection rect from
	// the bracketing position stops (previously zero-width {x,x} points
	// were all dropped by flush).
	{
		ws_surf: Surface
		testing.expect_value(t, layout_init(&ws_surf.layout), Error.None)
		defer layout_destroy(&ws_surf.layout)
		testing.expect(t, plans_begin(&ws_surf.layout, 1))
		wfont, wfst := t_.named_font("Helvetica")
		testing.expect_value(t, wfst, t_.Status.Ok)
		wopts := rl.Options{
			inputs = rl.Inputs{viewport = {0, 0, 200, 1 << 20}, wrap_width = 200, wrap = true},
			font = t_.Text_Style_Spec{size = FONT_SIZE, weight = 400, line_height = LINE_HEIGHT, family = wfont},
		}
		testing.expect_value(t, rl.build(&ws_surf.layout.plans[0], &ws_surf.layout.work, rl.Content{text = "a \tb"}, wopts), rl.Error.None)
		wview := rl.view(&ws_surf.layout.plans[0])
		if testing.expect(t, len(wview.rows) == 1, "whitespace row shaped") {
			// Unforced first: whatever glyphs shaping produced, selecting
			// the space+tab bytes (1..3) must emit positive rects.
			ubgs, ubgs_ok := line_selection_backgrounds(&ws_surf, 0, 0, 1, 3, nil)
			testing.expect(t, ubgs_ok)
			defer delete(ubgs)
			ucount, uwidth := 0, f32(0)
			for bg in ubgs {
				if bg.color == rl.DEFAULT_SELECTION {
					ucount += 1
					uwidth += bg.rect.w
					testing.expect(t, bg.rect.w > 0, "unforced whitespace rect has positive width")
				}
			}
			testing.expect(t, ucount >= 1 && uwidth > 0, "unforced whitespace selection paints")
			// Force the glyphless path deterministically: with no glyphs,
			// the bracketing-stop intervals for bytes 1..3 are two
			// touching spans that merge into exactly one rect, strictly
			// wider than the space-only interval and narrower than the
			// whole-row interval.
			wview.rows[0].ime.glyphs = nil
			sel_widths: [4]f32
			sel_counts: [4]int
			for range2, probe in ([4][2]uint{{1, 3}, {1, 2}, {0, 4}, {2, 2}}) {
				pbgs, pbgs_ok := line_selection_backgrounds(&ws_surf, 0, 0, range2[0], range2[1], nil)
				testing.expect(t, pbgs_ok)
				for bg in pbgs {
					if bg.color == rl.DEFAULT_SELECTION {
						sel_counts[probe] += 1
						sel_widths[probe] += bg.rect.w
						testing.expect(t, bg.rect.w > 0, "glyphless whitespace rect has positive width")
					}
				}
				delete(pbgs)
			}
			testing.expect_value(t, sel_counts[0], 1)
			testing.expect(t, sel_widths[0] > sel_widths[1] && sel_widths[1] > 0,
				"space+tab interval strictly wider than space-only")
			testing.expect_value(t, sel_counts[2], 1)
			testing.expect(t, sel_widths[2] > sel_widths[0], "whole-row interval wider than space+tab")
			testing.expect_value(t, sel_counts[3], 0)
		}
	}

	// Real shaped mixed RTL/LTR row: selecting "abc אב" (excluding the
	// final Hebrew letter) yields disjoint selection rects, because the
	// unselected final-letter glyph sits between the pieces visually.
	{
		bidi_surf: Surface
		testing.expect_value(t, layout_init(&bidi_surf.layout), Error.None)
		defer layout_destroy(&bidi_surf.layout)
		testing.expect(t, plans_begin(&bidi_surf.layout, 1))
		bfont2, bfst2 := t_.named_font("Helvetica")
		testing.expect_value(t, bfst2, t_.Status.Ok)
		bopts2 := rl.Options{
			inputs = rl.Inputs{viewport = {0, 0, 400, 1 << 20}, wrap_width = 400, wrap = true},
			font = t_.Text_Style_Spec{size = FONT_SIZE, weight = 400, line_height = LINE_HEIGHT, family = bfont2},
		}
		testing.expect_value(t, rl.build(&bidi_surf.layout.plans[0], &bidi_surf.layout.work, rl.Content{text = "abc אבג def"}, bopts2), rl.Error.None)
		bview2 := rl.view(&bidi_surf.layout.plans[0])
		if testing.expect(t, len(bview2.rows) == 1, "bidi row shaped") {
			bbgs, bbgs_ok := line_selection_backgrounds(&bidi_surf, 0, 0, 0, 8, nil)
			testing.expect(t, bbgs_ok)
			defer delete(bbgs)
			sel_rects := [8]rl.Rect{}
			sel_count := 0
			for bg in bbgs {
				if bg.color == rl.DEFAULT_SELECTION {
					if sel_count < len(sel_rects) {
						sel_rects[sel_count] = bg.rect
					}
					sel_count += 1
					testing.expect(t, bg.rect.w > 0, "bidi selection rect has positive width")
				}
			}
			testing.expect(t, sel_count >= 2, "mixed RTL/LTR selection is disjoint")
			// Emitted rects are visual-x ordered and pairwise disjoint
			// with a real gap: touching pieces would have merged.
			for ri in 1 ..< min(sel_count, len(sel_rects)) {
				testing.expect(t, sel_rects[ri].x > sel_rects[ri - 1].x + sel_rects[ri - 1].w,
					"bidi selection rects are ordered with a gap")
			}
			// The contiguous LTR prefix alone ("abc") is one merged rect.
			pbgs, pbgs_ok := line_selection_backgrounds(&bidi_surf, 0, 0, 0, 3, nil)
			testing.expect(t, pbgs_ok)
			defer delete(pbgs)
			prefix_count := 0
			for bg in pbgs {
				if bg.color == rl.DEFAULT_SELECTION {
					prefix_count += 1
				}
			}
			testing.expect_value(t, prefix_count, 1)
		}
	}

	testing.expect_value(t, surface_detach(&s), Error.None)
	testing.expect_value(t, surface_destroy(&s), Error.None)
	testing.expect_value(t, surface_destroy(&s), Error.None)
}

// Warm scroll/selection republishes over a large offscreen tail do zero
// compared/shaped-line work: the counters are identical for a 600-line
// document as for a one-line document (publication and warm prepare
// binary-search their visible windows instead of copying/scanning all
// rows and slots).
@(test)
warm_prepare_large_tail_zero_work :: proc(t: ^testing.T) {
	// The snapped slot window binary search (no O(M) scan): exact cut
	// indices at integral and fractional scroll, touching edges excluded,
	// and empty/above/below windows collapsing to the ends.
	{
		slots := [4]host.Media_Slot{{y = 0, h = 10}, {y = 10, h = 10}, {y = 25, h = 10}, {y = 40, h = 5}}
		vf, vl := visible_slot_window(slots[:], 0, 20)
		testing.expect(t, vf == 0 && vl == 2, "slot window at scroll 0")
		vf, vl = visible_slot_window(slots[:], 0, 10)
		testing.expect(t, vf == 0 && vl == 1, "slot window bottom touches snapped top")
		vf, vl = visible_slot_window(slots[:], 0.5, 20)
		testing.expect(t, vf == 0 && vl == 2, "slot window at fractional scroll 0.5")
		vf, vl = visible_slot_window(slots[:], 9.5, 10)
		testing.expect(t, vf == 0 && vl == 2, "slot window at fractional scroll 9.5")
		vf, vl = visible_slot_window(slots[:], 100, 10)
		testing.expect(t, vf == 4 && vl == 4, "slot window scrolled past all slots")
		vf, vl = visible_slot_window(slots[:], -100, 10)
		testing.expect(t, vf == 0 && vl == 0, "slot window above all slots")
		vf, vl = visible_slot_window(slots[:0], 0, 20)
		testing.expect(t, vf == 0 && vl == 0, "slot window over no slots")
		vf, vl = visible_slot_window(slots[:], 0, 0)
		testing.expect(t, vf == 0 && vl == 0, "slot window with zero height")
	}
	h: host.Host
	if !testing.expect_value(t, host.host_init(&h), host.Error.None) {
		return
	}
	defer host.host_destroy(&h)
	body := make([dynamic]u8, 0, 4096)
	defer delete(body)
	for _ in 0 ..< 600 {
		append(&body, 'x', '\n')
	}
	testing.expect_value(t, host.bind(&h, dv.Text_Source{text = string(body[:])}).err, host.Error.None)
	s: Surface
	if !testing.expect_value(t, surface_init(&s, &h), Error.None) {
		return
	}
	defer surface_destroy(&s)
	testing.expect_value(t, surface_resize(&s, 100, 60, 1), Error.None)
	_, cold_err := surface_prepare_published(&s)
	testing.expect_value(t, cold_err, Error.None)
	base, base_ok := surface_stats(&s)
	testing.expect(t, base_ok && base.shaped_lines >= 600, "600 lines shaped cold")
	testing.expect_value(t, host.scroll_to(&h, 20), host.Error.None)
	_, warm_err := surface_prepare_published(&s)
	testing.expect_value(t, warm_err, Error.None)
	after_scroll, _ := surface_stats(&s)
	testing.expect(t, after_scroll.fast_reuses > base.fast_reuses, "scroll republish took warm path")
	testing.expect_value(t, after_scroll.shaped_lines, base.shaped_lines)
	testing.expect_value(t, after_scroll.lines_compared, base.lines_compared)
	testing.expect_value(t, host.set_selection16(&h, {location = 100, length = 1}, false).err, host.Error.None)
	_, sel_err := surface_prepare_published(&s)
	testing.expect_value(t, sel_err, Error.None)
	after_sel, _ := surface_stats(&s)
	testing.expect(t, after_sel.fast_reuses > after_scroll.fast_reuses, "selection republish took warm path")
	testing.expect_value(t, after_sel.shaped_lines, base.shaped_lines)
	testing.expect_value(t, after_sel.lines_compared, base.lines_compared)
	// Repeated alternating warm republishes stay on the warm path, keep
	// every counter pinned, and retire each republish's owned selection
	// backgrounds/media lists: under the tracked allocator a leak here
	// fails the test at teardown.
	prev_fast := after_sel.fast_reuses
	for rep in 0 ..< 8 {
		testing.expect_value(t, host.scroll_to(&h, f32(20 + rep * 3)), host.Error.None)
		_, rep_scroll_err := surface_prepare_published(&s)
		testing.expect_value(t, rep_scroll_err, Error.None)
		testing.expect_value(t, host.set_selection16(&h, {location = u64(200 + rep * 17), length = 1}, false).err, host.Error.None)
		_, rep_sel_err := surface_prepare_published(&s)
		testing.expect_value(t, rep_sel_err, Error.None)
		rep_stats, _ := surface_stats(&s)
		testing.expect(t, rep_stats.fast_reuses > prev_fast, "repeated republish stays warm")
		testing.expect_value(t, rep_stats.shaped_lines, base.shaped_lines)
		testing.expect_value(t, rep_stats.lines_compared, base.lines_compared)
		prev_fast = rep_stats.fast_reuses
	}
}

// Cross only a corner of the first media target. Its interior should be
// tinted even outside the polygon, while the unselected neighbour stays put.
check_media_preview :: proc(t: ^testing.T, fixture: ^gt.Fixture, s: ^Surface, before: Image, scale: int) {
	testing.expect_value(t, host.lasso_start(s.host, {-4,1}).err, host.Error.None)
	for pt in ([3]lasso.Point{{5,1},{5,8},{-4,8}}) {
		testing.expect_value(t, host.lasso_move(s.host, pt).err, host.Error.None)
	}
	after, ok := render_surface(t, fixture, s, 100, 24, scale)
	if ok {
		offset := 4*(4*scale*after.w+15*scale)
		testing.expectf(t, after.px[offset+1] < 255 && after.px[offset+1] > 140 &&
		                 after.px[offset+2] > 20, "scale %d tinted green media %v", scale, after.px[offset:offset+3])
		for xy in ([2][2]int{{15,22},{33,4}}) {
			k := 4*scale*(xy.y*after.w+xy.x)
			for c in 0..<4 {testing.expect_value(t, after.px[k+c], before.px[k+c])}
		}
	}
	r := host.dispatch(s.host, host.Key_Input{special = .Escape})
	testing.expect_value(t, r.event.kind, lasso.Event_Kind.Cancelled)
}
