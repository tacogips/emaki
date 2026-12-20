#+build darwin
#+test
package document_host_native

// Offscreen rendering of a Host's text through rich_layout and rich_paint on Gekko test
// targets at 1x and 2x. Expected pixel regions come from fixed geometry written by hand
// (row bands of the 20 point line height, the known width of a three character Japanese
// highlight), not from the layout under test. A missing device fails; it never skips.

import "core:fmt"
import "core:testing"
import NS "core:sys/darwin/Foundation"

import host ".."
import dv "../../document_view"
import gpu "../../../vendor/gekko/gpu"
import gt "../../../vendor/gekko/gputest"
import text "../../../vendor/gekko/text"
import rf "../../../tests/render_frame"
import rl "../../rich_layout"
import rp "../../rich_paint"
import stream "../../stream"

CLEAR :: [4]f32{0.9, 0.85, 0.7, 1}
LOGICAL :: [2]f64{200, 100}

Image :: struct {
	w, h: int,
	px:   []u8, // RGBA
}

clear_byte :: proc(k: int) -> int {
	c := CLEAR
	return int(f64(c[k]) * 255 + 0.5)
}

is_clear :: proc(img: Image, x, y: int) -> bool {
	o := 4 * (y * img.w + x)
	return int(img.px[o]) == clear_byte(0) && int(img.px[o + 1]) == clear_byte(1) && int(img.px[o + 2]) == clear_byte(2)
}

// ink counts pixels differing from the clear color in the half-open box.
ink :: proc(img: Image, x0, y0, x1, y1: int) -> int {
	n := 0
	for y in max(y0, 0) ..< min(y1, img.h) {
		for x in max(x0, 0) ..< min(x1, img.w) {
			if !is_clear(img, x, y) {
				n += 1
			}
		}
	}
	return n
}

// red counts pixels that are pure highlight red.
red :: proc(img: Image, x0, y0, x1, y1: int) -> int {
	n := 0
	for y in max(y0, 0) ..< min(y1, img.h) {
		for x in max(x0, 0) ..< min(x1, img.w) {
			o := 4 * (y * img.w + x)
			if img.px[o] == 255 && img.px[o + 1] == 0 && img.px[o + 2] == 0 {
				n += 1
			}
		}
	}
	return n
}

render :: proc(t: ^testing.T, fixture: ^gt.Fixture, painter: ^rp.Painter, view: rl.View, scale: f64) -> (img: Image, ok: bool) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	pixels := [2]int{int(LOGICAL.x * scale), int(LOGICAL.y * scale)}
	tr := new(rf.Frame, context.temp_allocator)
	if !testing.expect_value(t, rf.begin(tr, fixture, pixels), gt.Status.Ok) {
		return
	}
	defer rf.release(tr)
	clear := gpu.Clear_Color{f64(CLEAR[0]), f64(CLEAR[1]), f64(CLEAR[2]), f64(CLEAR[3])}
	dst := Target{gt.renderer(fixture), tr.cmd, tr.pass, pixels, LOGICAL}
	bad := dst
	bad.pixels.x += 1
	_, rejected := encode_document(painter, bad, view, clear)
	if !testing.expect_value(t, rejected, rp.Error.Bad_Input) {
		return
	}
	draw: Draw
	seq, err := encode_draw(&draw, painter, dst, view, clear, 1)
	if !testing.expectf(t, err == .None, "encode_document: %v", err) {
		return
	}
	testing.expect(t, seq != 0)
	testing.expect_value(t, submitted(&draw, seq-1), rp.Error.Stale)
	testing.expect_value(t, settle(&draw, seq, .Completed), rp.Error.Wrong_Phase)
	other, busy := encode_draw(&draw, painter, dst, view, clear)
	testing.expect(t, other == 0 && busy == .Busy)
	if !testing.expect_value(t, gt.stage_bgra(&tr.work, tr.size), gt.Status.Ok) ||
	   !testing.expect_value(t, gt.commit(&tr.work), gt.Status.Ok) {
		testing.expect_value(t, abandoned(&draw, seq), rp.Error.None)
		return
	}
	tr.submitted = true
	serr := poll_window(&draw, seq, {submitted = 1})
	if !testing.expectf(t, serr == .Busy && draw.committed, "submit: %v", serr) {
		gt.wait(&tr.work)
		return
	}
	status_ok := testing.expect_value(t, gt.wait(&tr.work), gt.Status.Ok)
	testing.expect_value(t, submitted(&draw, seq), rp.Error.Wrong_Phase)
	testing.expect_value(t, abandoned(&draw, seq), rp.Error.Wrong_Phase)
	testing.expect_value(t, settle(&draw, seq, .Unknown), rp.Error.Bad_Input)
	testing.expect_value(t, settle(&draw, seq-1, .Completed), rp.Error.Stale)
	testing.expect_value(t, poll_window(&draw, seq, {submitted = 1, finished = 1}), rp.Error.Busy)
	testing.expect_value(t, poll_window(&draw, seq, {submitted = 1, finished = 1, completed = 1, settled = true}), rp.Error.None)
	testing.expect_value(t, settle(&draw, seq, .Completed), rp.Error.Stale)
	if !status_ok {
		return
	}
	bytes, tst := gt.take_bgra(&tr.work, context.temp_allocator)
	if !testing.expect_value(t, tst, gt.Status.Ok) {
		return
	}
	// Validate dimensions and byte length before trusting any pixel, then swap BGRA to RGBA.
	if !testing.expect_value(t, len(bytes), pixels.x * pixels.y * 4) {
		return
	}
	for i := 0; i < len(bytes); i += 4 {
		bytes[i], bytes[i + 2] = bytes[i + 2], bytes[i]
	}
	return Image{w = pixels.x, h = pixels.y, px = bytes}, true
}

@(test)
host_text_renders_at_1x_and_2x_with_independent_probes :: proc(t: ^testing.T) {
	h: host.Host
	testing.expect_value(t, host.host_init(&h), host.Error.None)
	defer host.host_destroy(&h)
	// First hard line is five Japanese characters (80 points wide). The second wraps.
	body := "こんにちは\nHello wide text to wrap around the pane"
	testing.expect_value(t, host.bind(&h, dv.Text_Source{text = body}).err, host.Error.None)
	testing.expect_value(t, host.set_selection16(&h, {0, 3}, false).err, host.Error.None)

	layout: Layout
	testing.expect_value(t, layout_init(&layout), Error.None)
	defer layout_destroy(&layout)
	view, lerr := layout_host(&layout, &h, i32(LOGICAL.x), i32(LOGICAL.y), rl.Color{1, 0, 0, 1})
	if !testing.expect_value(t, lerr, Error.None) {
		return
	}
	testing.expect(t, len(view.rows) >= 3, "text shaped into at least three rows")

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
	painter: rp.Painter
	if e := rp.painter_init(&painter, renderer, &tp, context.allocator); !testing.expectf(t, e == .None, "painter_init: %v", e) {
		return
	}
	defer testing.expect_value(t, rp.painter_destroy(&painter), rp.Error.None)

	replay_draws(t, &fixture, &painter, view)
	check_draw_retirement(t, &fixture, &painter, view)
	ink_1x := 0
	for scale in ([2]f64{1, 2}) {
		img, ok := render(t, &fixture, &painter, view, scale)
		if !ok {
			return
		}
		s := int(scale)
		testing.expect_value(t, img.w, 200 * s)
		testing.expect_value(t, img.h, 100 * s)
		// Rows 1..3 hold text (60 points). Everything from y=80 down stays clear.
		testing.expectf(t, ink(img, 0, 0, 200 * s, 60 * s) > 200 * s, "scale %d: text ink in the first three rows", s)
		testing.expect_value(t, ink(img, 0, 80 * s, 200 * s, 100 * s), 0)
		// The first row holds only five Japanese characters: nothing right of x = 100.
		testing.expect_value(t, ink(img, 100 * s, 0, 200 * s, 20 * s), 0)
		// Highlight: most of the 48 x 20 box is pure red; no red anywhere else (no spill).
		box := 48 * 20 * s * s
		got := red(img, 0, 0, 48 * s, 20 * s)
		testing.expectf(t, got * 10 >= box * 6, "scale %d: highlight covers %d of %d pixels", s, got, box)
		testing.expect_value(t, red(img, 0, 0, 200 * s, 100 * s) - got, 0)
		// Negative displaced probe: the same box moved down by 40 points sees no highlight.
		testing.expect_value(t, red(img, 0, 40 * s, 48 * s, 60 * s), 0)
		total := ink(img, 0, 0, img.w, img.h)
		if s == 1 {
			ink_1x = total
		} else {
			testing.expectf(t, total > ink_1x * 2, "2x ink %d should exceed twice the 1x ink %d", total, ink_1x)
		}
		fmt.printfln("document_host native_render: scale=%d size=%dx%d ink=%d highlight=%d/%d", s, img.w, img.h, total, got, box)

		// A collapsed Host selection must remove the fill from the rendered frame.
		// Rebuild the plan from Host state so this catches a layout path that paints
		// the original selection unconditionally. The first image has already been
		// inspected because a rebuild invalidates the borrowed view.
		testing.expect_value(t, host.set_selection16(&h, {0, 0}, false).err, host.Error.None)
		collapsed, cerr := layout_host(&layout, &h, i32(LOGICAL.x), i32(LOGICAL.y), rl.Color{1, 0, 0, 1})
		if !testing.expect_value(t, cerr, Error.None) {
			return
		}
		plain, plain_ok := render(t, &fixture, &painter, collapsed, scale)
		if !plain_ok {
			return
		}
		testing.expect_value(t, red(plain, 0, 0, plain.w, plain.h), 0)
		testing.expectf(t, ink(plain, 0, 0, plain.w, plain.h) > 0, "scale %d: collapsed selection preserves text ink", s)

		// Move the selection to the final two characters of the first line.
		// A stale or hardcoded first-three-character highlight must not pass.
		testing.expect_value(t, host.set_selection16(&h, {3, 2}, false).err, host.Error.None)
		moved, merr := layout_host(&layout, &h, i32(LOGICAL.x), i32(LOGICAL.y), rl.Color{1, 0, 0, 1})
		if !testing.expect_value(t, merr, Error.None) {
			return
		}
		shifted, shifted_ok := render(t, &fixture, &painter, moved, scale)
		if !shifted_ok {
			return
		}
		shifted_red := red(shifted, 48 * s, 0, 80 * s, 20 * s)
		testing.expectf(t, shifted_red * 10 >= 32 * 20 * s * s * 6, "scale %d: moved highlight covers %d pixels", s, shifted_red)
		testing.expect_value(t, red(shifted, 0, 0, 48 * s, 20 * s), 0)
		testing.expect_value(t, red(shifted, 0, 0, shifted.w, shifted.h) - shifted_red, 0)
		testing.expect_value(t, host.set_selection16(&h, {0, 3}, false).err, host.Error.None)
		view, lerr = layout_host(&layout, &h, i32(LOGICAL.x), i32(LOGICAL.y), rl.Color{1, 0, 0, 1})
		if !testing.expect_value(t, lerr, Error.None) {
			return
		}
	}
	// Published per-line path: the selection highlight must be painted by
	// surface_prepare_published/surface_encode_published (not only the
	// legacy whole-text layout_host path above), and a warm second prepare
	// must reuse the stamp with no reshaping.
	{
		s: Surface
		testing.expect_value(t, surface_init(&s, &h), Error.None)
		defer surface_destroy(&s)
		testing.expect_value(t, surface_attach(&s, renderer, &tp), Error.None)
		testing.expect_value(t, surface_resize(&s, i32(LOGICAL.x), i32(LOGICAL.y), 1), Error.None)
		stamp1, e1 := surface_prepare_published(&s)
		testing.expect_value(t, e1, Error.None)
		testing.expect(t, len(s.layout.sel_bgs) > 0 && len(s.layout.sel_bgs[0]) > len(rl.view(&s.layout.plans[0]).backgrounds),
			"published line carries selection backgrounds")
		img, ok := render_surface(t, &fixture, &s, 200, 100, 1)
		if ok {
			box_ink := ink(img, 0, 0, 48, 20)
			testing.expectf(t, box_ink > 48 * 20 / 2, "published highlight covers %d of box", box_ink)
		}
		shaped0 := s.shaped_lines
		stamp2, e2 := surface_prepare_published(&s)
		testing.expect_value(t, e2, Error.None)
		testing.expect_value(t, stamp2, stamp1)
		testing.expect_value(t, s.shaped_lines, shaped0)
		testing.expect(t, s.warm_reuses >= 1, "warm prepare reused stamp")
		// Collapsed selection: highlight disappears on the published path.
		testing.expect_value(t, host.set_selection16(&h, {0, 0}, false).err, host.Error.None)
		_, e3 := surface_prepare_published(&s)
		testing.expect_value(t, e3, Error.None)
		img2, ok2 := render_surface(t, &fixture, &s, 200, 100, 1)
		if ok2 && ok {
			testing.expect(t, ink(img2, 0, 0, 48, 20) < ink(img, 0, 0, 48, 20), "collapsed selection removes published highlight")
		}
		// Hop labels and the lasso polyline ride the overlay preflight on
		// the published path: activating Hop uploads label sprites before
		// encode, and an active stroke paints blue quads inside the
		// encoder (none of which touches the encoder during upload).
		{
			overlay_before := len(s.overlay.entries)
			testing.expect_value(t, host.dispatch(&h, host.Focus(true)).err, host.Error.None)
			hop_r := host.dispatch(&h, host.Key_Input{rune = 'j', cmd = true})
			testing.expect(t, hop_r.consumed && hop_r.err == .None, "hop activated on published layout")
			hop_img, hop_ok := render_surface(t, &fixture, &s, 200, 100, 1)
			if hop_ok {
				testing.expect(t, len(s.overlay.entries) > overlay_before, "hop label sprites uploaded during preflight")
				testing.expect(t, ink(hop_img, 0, 0, 200, 20) > 0, "hop frame has text ink")
			}
			testing.expect_value(t, host.lasso_start(&h, {2, 5}).err, host.Error.None)
			testing.expect_value(t, host.lasso_move(&h, {60, 5}).err, host.Error.None)
			lasso_img, lasso_ok := render_surface(t, &fixture, &s, 200, 100, 1)
			if lasso_ok {
				blue := 0
				for xx in 0 ..< 200 {
					o := 4 * (5 * lasso_img.w + xx)
					if int(lasso_img.px[o + 2]) > 200 && int(lasso_img.px[o]) < 80 {
						blue += 1
					}
				}
				testing.expectf(t, blue >= 40, "lasso polyline paints %d blue pixels on row 5", blue)
			}
			testing.expect_value(t, host.dispatch(&h, host.Key_Input{special = .Escape}).err, host.Error.None)
		}
		for scale in 1..=2 {
			testing.expect_value(t, surface_resize(&s, 200, 100, f32(scale)), Error.None)
			_, prep := surface_prepare_published(&s)
			testing.expect_value(t, prep, Error.None)
			plain, plain_ok := render_surface(t, &fixture, &s, 200, 100, scale)
			testing.expect_value(t, host.lasso_start(&h, {-4,-4}).err, host.Error.None)
			for pt in ([3][2]i32{{42,-4},{42,19},{-4,19}}) {
				testing.expect_value(t, host.lasso_move(&h, {pt.x,pt.y}).err, host.Error.None)
			}
			preview, preview_ok := render_surface(t, &fixture, &s, 200, 100, scale)
			if plain_ok && preview_ok {
				changed, outside := 0, 0
				for y in 1..<17*scale {
					for x in 0..<200*scale {
						k := 4*(y*preview.w+x)
						if preview.px[k] != plain.px[k] {
							if x < 32*scale {changed += 1}
							if x > 90*scale {outside += 1}
						}
					}
				}
				testing.expectf(t, changed > 150*scale*scale && outside == 0, "scale %d preview changed=%d outside=%d", scale,changed,outside)
			}
			s.lasso_copy = {write = proc(_: rawptr, _: string) -> bool {return false}}
			r := host.lasso_release(&h, {-4, -4})
			testing.expect_value(t, r.err, host.Error.None)
			deliver_lasso(&s, r.event)
			testing.expect_value(t, s.picked.text, "こんにちは")
			testing.expect_value(t, surface_key(&s, {cmd = true, rune = 'c'}).err, host.Error.Copy_Failed)
			held, held_ok := render_surface(t, &fixture, &s, 200, 100, scale)
			if plain_ok && held_ok {
				// The sentence extends to x=80, beyond the stroke's right edge.
				changed, next_row := 0, 0
				for y in 1..<17*scale {
					for x in 48*scale..<80*scale {
						k := 4*(y*held.w+x)
						if held.px[k] != plain.px[k] {changed += 1}
						k += 4*20*scale*held.w
						if held.px[k] != plain.px[k] {next_row += 1}
					}
				}
				testing.expectf(t, changed > 150*scale*scale && next_row == 0, "scale %d retained changed=%d next=%d", scale,changed,next_row)
			}
			testing.expect_value(t, surface_key(&s, {special = .Escape}).err, host.Error.None)
			testing.expect(t, len(s.picked.text) == 0)
		}
		testing.expect_value(t, surface_detach(&s), Error.None)
	}
	// Streaming dot: drawn while the entry streams, removed after it
	// finishes and the Host refreshes. The 4096-line panel limit then
	// refuses pre-encode with .Limit and retires the publication.
	{
		producer: stream.Stream
		stream.stream_init(&producer)
		defer stream.stream_destroy(&producer)
		sid, serr := stream.stream_start_stream(&producer)
		testing.expect_value(t, serr, stream.Error.None)
		applied, aerr := stream.stream_append_by_id(&producer, sid, "streaming text")
		testing.expect(t, applied)
		testing.expect_value(t, aerr, stream.Error.None)
		h2: host.Host
		testing.expect_value(t, host.host_init(&h2), host.Error.None)
		defer host.host_destroy(&h2)
		testing.expect_value(t, host.bind(&h2, &producer).err, host.Error.None)
		testing.expect(t, host.streaming_indicator(&h2, 0), "entry is streaming")
		s2: Surface
		testing.expect_value(t, surface_init(&s2, &h2), Error.None)
		defer surface_destroy(&s2)
		testing.expect_value(t, surface_attach(&s2, renderer, &tp), Error.None)
		testing.expect_value(t, surface_resize(&s2, 200, 100, 1), Error.None)
		_, e4 := surface_prepare_published(&s2)
		testing.expect_value(t, e4, Error.None)
		testing.expect(t, surface_overlay_prepare(rawptr(&s2)), "overlay preflight with streaming dot")
		testing.expect_value(t, len(s2.overlay_draws), 1)
		dot_img, dot_ok := render_surface(t, &fixture, &s2, 200, 100, 1)
		if dot_ok {
			testing.expect(t, ink(dot_img, 150, 0, 200, 20) > 0, "streaming dot ink at right edge")
		}
		ver_before, _ := host.snapshot(&h2)
		testing.expect(t, stream.stream_finish_by_id(&producer, sid))
		testing.expect_value(t, host.refresh_stream(&h2, &producer, ver_before.version + 1).err, host.Error.None)
		testing.expect(t, !host.streaming_indicator(&h2, 0), "entry finished")
		_, e5 := surface_prepare_published(&s2)
		testing.expect_value(t, e5, Error.None)
		testing.expect(t, surface_overlay_prepare(rawptr(&s2)), "overlay preflight after finish")
		testing.expect_value(t, len(s2.overlay_draws), 0)
		// Panel limit: expand the retained index to 4097 visible bands;
		// encode must refuse with .Limit before touching any plan and
		// retire the current publication.
		{
			saved_tops, saved_heights := s2.layout.tops, s2.layout.heights
			fake_tops := make([]f64, 4097, context.allocator)
			fake_heights := make([]f64, 4097, context.allocator)
			for i in 0 ..< 4097 {
				fake_tops[i] = f64(i) * 0.01
				fake_heights[i] = 0.01
			}
			s2.layout.tops, s2.layout.heights = fake_tops, fake_heights
			pool := NS.AutoreleasePool.alloc()->init()
			defer pool->drain()
			tr := new(rf.Frame, context.temp_allocator)
			if testing.expect_value(t, rf.begin(tr, &fixture, {200, 100}), gt.Status.Ok) {
				defer rf.release(tr)
				dst := Target{renderer, tr.cmd, tr.pass, {200, 100}, {200, 100}}
				seq_lim, err_lim := surface_encode_published(&s2, dst, {0, 0, 0, 1}, 1)
				testing.expect(t, seq_lim == 0 && err_lim == .Limit, "4097 visible lines refused with Limit")
				testing.expect(t, !s2.has_stamp, "limit refusal retired the publication")
				_, frame_ok := surface_frame(&s2)
				testing.expect(t, !frame_ok)
			}
			// fail_published freed the fake index and cleared the saved
			// arrays' owner slot; release the saved arrays here.
			delete(saved_tops, context.allocator)
			delete(saved_heights, context.allocator)
		}
		testing.expect_value(t, surface_detach(&s2), Error.None)
	}
}

// Discard one real command. Then inject a terminal failure snapshot only
// after a second real command has finished, so no live GPU pins are released.
check_draw_retirement :: proc(t: ^testing.T, fixture: ^gt.Fixture, painter: ^rp.Painter, view: rl.View) {
	counter := max(u64)-1
	testing.expect_value(t, reserve_sequence(&counter), max(u64))
	testing.expect_value(t, reserve_sequence(&counter), u64(0))
	testing.expect_value(t, counter, max(u64))
	draw: Draw
	previous: u64
	for i in 0..<2 {
		tr := new(rf.Frame, context.temp_allocator)
		if !testing.expect_value(t, rf.begin(tr, fixture, {200, 100}), gt.Status.Ok) {
			return
		}
		defer rf.release(tr)
		dst := Target{gt.renderer(fixture), tr.cmd, tr.pass, tr.size, LOGICAL}
		seq, err := encode_draw(&draw, painter, dst, view, {0, 0, 0, 1}, 2)
		if !testing.expect_value(t, err, rp.Error.None) {
			return
		}
		testing.expect(t, seq > previous)
		testing.expect_value(t, abandoned(&draw, previous), rp.Error.Stale)
		testing.expect_value(t, poll_window(&draw, seq, {}), rp.Error.Busy)
		if i == 0 {
			testing.expect_value(t, poll_window(&draw, seq, {submitted = 1, finished = 1, completed = 1, settled = true}), rp.Error.None)
			testing.expect_value(t, abandoned(&draw, seq), rp.Error.Stale)
		} else {
			if !testing.expect_value(t, rf.finish(tr), gt.Status.Ok) {
				return
			}
			testing.expect_value(t, poll_window(&draw, seq, {submitted = 2, finished = 2, completed = 1, failed = 1}), rp.Error.Metal)
			testing.expect_value(t, settle(&draw, seq, .Failed), rp.Error.Stale)
		}
		testing.expect_value(t, draw.sequence, u64(0))
		previous = seq
	}
}
