#+build darwin
#+test
package document_host_native

// Regression tests of the two hooks that mount external panels: the optional panel frame
// (origin and clip) of the published encoder, and the live color target on the block
// request. Pixels come from fixed rectangles written by hand.

import "core:testing"
import NS "core:sys/darwin/Foundation"

import host ".."
import dv "../../document_view"
import gpu "../../../vendor/gekko/gpu"
import gt "../../../vendor/gekko/gputest"
import text "../../../vendor/gekko/text"
import rf "../../../tests/render_frame"
import rich "../../rich"

Frame_Rec :: struct {
	calls:       int,
	target:      ^gpu.Texture,
	want_target: ^gpu.Texture,
	target_ok:   bool,
	slot, clip:  gpu.Rect,
}

GREEN :: [4]f32{0, 1, 0, 1}

// frame_custom draws the full slot green and records what the request carried.
frame_custom :: proc(user: rawptr, request: ^Block_Request, custom: rich.Custom) -> Provider_Result {
	rec := (^Frame_Rec)(user)
	rec.calls += 1
	rec.target = request.target
	rec.target_ok = request.target != nil && request.target == rec.want_target
	rec.slot = request.media.slot
	rec.clip = request.media.clip
	return .Drawn if emit_block_quad(request, request.media.slot, GREEN) else .Failed
}

// frame_shot encodes the published surface into a private target of the given size.
frame_shot :: proc(t: ^testing.T, fixture: ^gt.Fixture, s: ^Surface, rec: ^Frame_Rec, size: [2]int, frame: Panel_Frame, scale := 1) -> (img: Image, ok: bool) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	pixels := [2]int{size.x * scale, size.y * scale}
	tr := new(rf.Frame, context.temp_allocator)
	if !testing.expect_value(t, rf.begin(tr, fixture, pixels), gt.Status.Ok) {
		return
	}
	defer rf.release(tr)
	rec.want_target = tr.target
	clear := gpu.Clear_Color{f64(CLEAR[0]), f64(CLEAR[1]), f64(CLEAR[2]), f64(CLEAR[3])}
	dst := Target{gt.renderer(fixture), tr.cmd, tr.pass, pixels, {f64(size.x), f64(size.y)}}
	seq, err := surface_encode_published(s, dst, clear, 1, frame)
	if !testing.expectf(t, err == .None && seq != 0, "surface_encode_published: %v", err) {
		return
	}
	if !testing.expect_value(t, gt.stage_bgra(&tr.work, tr.size), gt.Status.Ok) ||
	   !testing.expect_value(t, gt.commit(&tr.work), gt.Status.Ok) {
		surface_abandoned(s, seq)
		return
	}
	tr.submitted = true
	surface_poll_window(s, {submitted = 1})
	waited := testing.expect_value(t, gt.wait(&tr.work), gt.Status.Ok)
	surface_poll_window(s, {submitted = 1, finished = 1, completed = 1, settled = true})
	if !waited {
		return
	}
	bytes, tst := gt.take_bgra(&tr.work, context.temp_allocator)
	if !testing.expect_value(t, tst, gt.Status.Ok) || !testing.expect_value(t, len(bytes), pixels.x * pixels.y * 4) {
		return
	}
	for i := 0; i < len(bytes); i += 4 {
		bytes[i], bytes[i + 2] = bytes[i + 2], bytes[i]
	}
	return Image{w = pixels.x, h = pixels.y, px = bytes}, true
}

is_green :: proc(img: Image, x, y: int) -> bool {
	return pixel_is(img, x, y, {0, 255, 0})
}

@(test)
published_panel_frame_origin_clip_and_target_reach_the_provider :: proc(t: ^testing.T) {
	h: host.Host
	testing.expect_value(t, host.host_init(&h), host.Error.None)
	defer host.host_destroy(&h)
	body := "a￼b"
	store: rich.Rich_Store
	rich.store_init(&store)
	defer rich.store_destroy(&store)
	items := []rich.Rich_Element{{id = 7, pos = 1, display = .Block, media = rich.Custom{kind = "probe", payload = "p"}, metrics = {width = 30, height = 20}}}
	testing.expect_value(t, rich.store_restore(&store, body, nil, nil, items), rich.Error.None)
	testing.expect_value(t, host.bind(&h, dv.Rich_Source{text = body, store = &store}).err, host.Error.None)
	rich.store_destroy(&store)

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
	rec: Frame_Rec
	s: Surface
	testing.expect_value(t, surface_init(&s, &h, Providers{user = &rec, custom = frame_custom}), Error.None)
	defer surface_destroy(&s)
	testing.expect_value(t, surface_attach(&s, renderer, &tp), Error.None)
	testing.expect_value(t, surface_resize(&s, 100, 60, 1), Error.None)
	surface_set_fit(&s, true)
	_, perr := surface_prepare_published(&s)
	testing.expect_value(t, perr, Error.None)
	slots, slots_ok := host.media_slots(&h)
	if !testing.expect(t, slots_ok && len(slots) == 1) {
		return
	}
	sy := int(slots[0].y)
	testing.expect(t, sy > 0 && slots[0].w == 30 && slots[0].h == 20, "the fitted slot is 30 by 20 below the first text line")

	// The zero frame reproduces the unframed output byte for byte, and the provider sees the
	// live target of that frame.
	plain, ok1 := frame_shot(t, &fixture, &s, &rec, {100, 60}, {})
	if !ok1 {
		return
	}
	testing.expect(t, rec.target_ok, "the block request carries the live color target")
	testing.expect_value(t, rec.slot, gpu.Rect{0, f64(sy), 30, 20})
	testing.expect(t, is_green(plain, 15, sy + 10), "the slot is drawn at its published place")
	zero, ok2 := frame_shot(t, &fixture, &s, &rec, {100, 60}, Panel_Frame{})
	if !ok2 {
		return
	}
	testing.expect(t, len(zero.px) == len(plain.px), "same size")
	same := len(zero.px) == len(plain.px)
	for i in 0 ..< min(len(zero.px), len(plain.px)) {
		if zero.px[i] != plain.px[i] {
			same = false
			break
		}
	}
	testing.expect(t, same, "a zero origin with no clip reproduces the present output")

	// A nonzero origin moves text, slot and request together, at 1x and 2x.
	for scale in 1 ..= 2 {
		moved, ok := frame_shot(t, &fixture, &s, &rec, {140, 100}, Panel_Frame{origin = {20, 10}}, scale)
		if !ok {
			return
		}
		testing.expect_value(t, rec.slot, gpu.Rect{20, f64(sy + 10), 30, 20})
		testing.expect_value(t, rec.clip, gpu.Rect{20, f64(sy + 10), 30, 20})
		testing.expect(t, is_green(moved, 35 * scale, (sy + 20) * scale), "slot moved by the origin")
		testing.expect(t, is_clear(moved, 15 * scale, (sy + 20) * scale), "nothing remains at the unshifted slot")
		testing.expect(t, ink(moved, 0, 0, 20 * scale, 10 * scale) == 0, "nothing is drawn above and left of the origin")
		testing.expect(t, ink(moved, 20 * scale, 10 * scale, 40 * scale, sy * scale + 10 * scale) > 0, "the first text line moved with the origin")
	}

	// An ancestor clip cuts the slot while the request keeps the full slot.
	clipped, ok3 := frame_shot(t, &fixture, &s, &rec, {140, 100}, Panel_Frame{origin = {20, 10}, clip = gpu.Rect{0, 0, 40, 100}, has_clip = true})
	if !ok3 {
		return
	}
	testing.expect_value(t, rec.slot, gpu.Rect{20, f64(sy + 10), 30, 20})
	testing.expect_value(t, rec.clip, gpu.Rect{20, f64(sy + 10), 20, 20})
	testing.expect(t, is_green(clipped, 30, sy + 20), "left of the ancestor clip edge")
	testing.expect(t, is_clear(clipped, 45, sy + 20), "right of the ancestor clip edge")
	testing.expect_value(t, rec.calls, 5)
}
