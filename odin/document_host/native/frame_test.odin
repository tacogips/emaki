#+build darwin
#+test
package document_host_native

// Regression tests of the two hooks that mount external panels: the optional panel frame
// (origin and clip) of the published encoder, and the live color target on the block
// request. Pixels come from fixed rectangles written by hand.

import "core:testing"
import "core:mem"
import "core:slice"
import NS "core:sys/darwin/Foundation"

import host ".."
import dv "../../document_view"
import gpu "../../../vendor/gekko/gpu"
import gt "../../../vendor/gekko/gputest"
import text "../../../vendor/gekko/text"
import rf "../../../vendor/gekko/gputest/frame"
import rich "../../rich"
import rl "../../rich_layout"
import rp "../../rich_paint"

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
Frame_Draw_Data :: struct {
	// lifetime: these test snapshots live in the test's temporary allocator.
	quads: []gpu.Quad,
	glyphs: []rp.Sprite_Draw,
}

frame_shot :: proc(t: ^testing.T, fixture: ^gt.Fixture, s: ^Surface, rec: ^Frame_Rec, size: [2]int, frame: Panel_Frame, scale := 1, clear := gpu.Clear_Color{f64(CLEAR[0]), f64(CLEAR[1]), f64(CLEAR[2]), f64(CLEAR[3])}, draw_data: ^Frame_Draw_Data = nil) -> (img: Image, ok: bool) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	pixels := [2]int{size.x * scale, size.y * scale}
	tr := new(rf.Frame, context.temp_allocator)
	if !testing.expect_value(t, rf.begin(tr, fixture, pixels), gt.Status.Ok) {
		return
	}
	defer rf.release(tr)
	rec.want_target = tr.target
	dst := Target{gt.renderer(fixture), tr.cmd, tr.pass, pixels, {f64(size.x), f64(size.y)}}
	seq, err := surface_encode_published(s, dst, clear, 1, frame)
	if !testing.expectf(t, err == .None && seq != 0, "surface_encode_published: %v", err) {
		return
	}
	if draw_data != nil {
		record := &s.painter.frames[s.draw.frame.slot]
		quads, qe := slice.clone(record.quads[:], context.temp_allocator)
		glyphs, ge := slice.clone(record.draws[:], context.temp_allocator)
		if !testing.expect_value(t, qe, nil) || !testing.expect_value(t, ge, nil) {
			surface_abandoned(s, seq)
			return
		}
		draw_data^ = {quads, glyphs}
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
	bytes, tst := rf.take_rgba(&tr.work, context.temp_allocator)
	if !testing.expect_value(t, tst, gt.Status.Ok) || !testing.expect_value(t, len(bytes), pixels.x * pixels.y * 4) {
		return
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

@(test)
published_panel_meta_matches_recolored_lines :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	h: host.Host
	if !testing.expect_value(t, host.host_init(&h), host.Error.None) {return}
	defer host.host_destroy(&h)
	if !testing.expect_value(t, host.bind(&h, dv.Text_Source{text = "First line\nSecond line\nLast line"}).err, host.Error.None) {return}
	if !testing.expect_value(t, host.set_selection16(&h, {3, 18}, false).err, host.Error.None) {return}
	fixture: gt.Fixture
	if !testing.expect_value(t, gt.init(&fixture), gt.Status.Ok) {return}
	defer testing.expect_value(t, gt.destroy(&fixture), gt.Status.Ok)
	tp: text.Painter
	if !testing.expect_value(t, text.painter_init(&tp, gt.renderer(&fixture)), text.Error.None) {return}
	defer text.painter_destroy(&tp)
	s: Surface
	if !testing.expect_value(t, surface_init(&s, &h), Error.None) {return}
	defer surface_destroy(&s)
	if !testing.expect_value(t, surface_attach(&s, gt.renderer(&fixture), &tp), Error.None) {return}
	if !testing.expect_value(t, surface_resize(&s, 240, 120, 1), Error.None) {return}
	if _, e := surface_prepare_published(&s); !testing.expect_value(t, e, Error.None) {return}
	if !testing.expect_value(t, len(s.layout.plans), 3) {return}

	stamp := s.stamp
	refused: Error
	{
		context.temp_allocator = mem.Allocator{procedure = proc(
			data: rawptr, mode: mem.Allocator_Mode, size, alignment: int,
			old_memory: rawptr, old_size: int, loc := #caller_location,
		) -> ([]byte, mem.Allocator_Error) {
			return nil, .Out_Of_Memory
		}}
		_, refused = surface_published_panels(&s)
	}
	testing.expect_value(t, refused, Error.Out_Of_Memory)
	_, still_published := host.frame(s.host, stamp)
	testing.expect(t, still_published && s.has_stamp && s.stamp == stamp)

	published, err := surface_published_panels(&s)
	if !testing.expect_value(t, err, Error.None) {return}
	if !testing.expect(t, len(published) == 3 && len(published[1].view.backgrounds) > 0) {return}
	before, clone_err := slice.clone(mem.slice_to_bytes(s.layout.sel_bgs[:]), context.temp_allocator)
	if !testing.expect_value(t, clone_err, nil) {return}
	row_bytes: [3][]byte
	piece_bytes: [3][]byte
	bg_bytes: [3][]byte
	for panel, i in published {
		if !testing.expect_value(t, len(panel.view.rows), 1) {return}
		row_bytes[i], clone_err = slice.clone(mem.slice_to_bytes(panel.view.rows), context.temp_allocator)
		if !testing.expect_value(t, clone_err, nil) {return}
		piece_bytes[i], clone_err = slice.clone(mem.slice_to_bytes(panel.view.rows[0].pieces), context.temp_allocator)
		if !testing.expect_value(t, clone_err, nil) {return}
		bg_bytes[i], clone_err = slice.clone(mem.slice_to_bytes(panel.view.backgrounds), context.temp_allocator)
		if !testing.expect_value(t, clone_err, nil) {return}
	}
	from := published[0].view.rows[0].pieces[0].style.color
	to := rp.Color{1, 0, 0, 1}
	swaps := [1]rp.Color_Swap{{from, to}}
	marker := [1]rl.Background{{{18, 2, 38, 14}, {0, 1, 0, 1}}}
	rec: Frame_Rec
	frame := Panel_Frame{
		caret = rp.Color{},
		swaps = swaps[:],
		// lifetime: this test owns the marker until frame_shot returns.
		under = {user = &marker, marks = proc(user: rawptr, line: int, view: rl.View) -> []rl.Background {
			return ((^[1]rl.Background)(user))[:] if line == 1 && len(view.backgrounds) > 0 else nil
		}},
	}
	actual_data, expected_data: Frame_Draw_Data
	actual, ok := frame_shot(t, &fixture, &s, &rec, {240, 120}, frame, draw_data = &actual_data)
	if !ok {return}
	testing.expect(t, slice.equal(before, mem.slice_to_bytes(s.layout.sel_bgs[:])))
	for panel, i in published {
		testing.expect(t, slice.equal(row_bytes[i], mem.slice_to_bytes(panel.view.rows)))
		testing.expect(t, slice.equal(piece_bytes[i], mem.slice_to_bytes(panel.view.rows[0].pieces)))
		testing.expect(t, slice.equal(bg_bytes[i], mem.slice_to_bytes(panel.view.backgrounds)))
	}

	plain, plain_ok := frame_shot(t, &fixture, &s, &rec, {240, 120}, {caret = rp.Color{}})
	if !plain_ok {return}
	for panel in published {
		for &piece in panel.view.rows[0].pieces {
			if piece.style.color == from {piece.style.color = to}
		}
	}
	// The fixture owns this array. Restore the original before destroying the surface.
	// lifetime: the temporary allocator owns the merged backgrounds through frame_shot.
	merged, ae := make([dynamic]rl.Background, 0, len(published[1].view.backgrounds) + 1, context.temp_allocator)
	if !testing.expect_value(t, ae, nil) {return}
	if _, e := append(&merged, ..published[1].view.backgrounds); !testing.expect_value(t, e, nil) {return}
	if _, e := append(&merged, marker[0]); !testing.expect_value(t, e, nil) {return}
	owned := s.layout.sel_bgs[1]
	s.layout.sel_bgs[1] = merged
	expected, expected_ok := frame_shot(t, &fixture, &s, &rec, {240, 120}, {caret = rp.Color{}}, draw_data = &expected_data)
	s.layout.sel_bgs[1] = owned
	if !expected_ok {return}
	testing.expect(t, len(expected_data.quads) > 1 && len(expected_data.glyphs) > 0)
	testing.expect(t, slice.equal(actual_data.quads, expected_data.quads), "panel-witness: published and extra quads must match")
	testing.expect(t, slice.equal(actual_data.glyphs, expected_data.glyphs), "panel-witness: swapped glyph draws must match")
	testing.expect(t, !slice.equal(plain.px, expected.px), "reference must change the pixels")
	testing.expect(t, slice.equal(actual.px, expected.px), "panel-witness: swaps and the second line's marks must reach the painter")
}
