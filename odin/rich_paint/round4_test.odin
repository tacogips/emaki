#+build darwin
package rich_paint

// Round 4 regression tests: CPU writes into pages pinned by submitted frames, hidden
// system UI face variants, the shared clip scissor, inkless glyphs and write bounds.

import "core:testing"
import rl "../rich_layout"
import t_ "../typography"
import metal "../../vendor/gekko/metal"
import text "../../vendor/gekko/text"
import NS "core:sys/darwin/Foundation"
import MTL "vendor:darwin/Metal"

// ---------------------------------------------------------------------------
// Pure: the submitted pin count gates CPU writes

@(test)
ledger_writable_tracks_submitted_pins_only :: proc(tt: ^testing.T) {
	l: Ledger
	testing.expect_value(tt, ledger_init(&l, context.allocator, 9, 2, 2, 3, 3, 1000), Error.None)
	defer ledger_destroy(&l)
	testing.expect_value(tt, ledger_load(&l, 0), Error.None)
	testing.expect_value(tt, ledger_load(&l, 1), Error.None)
	testing.expect(tt, ledger_writable(&l, 0) && ledger_writable(&l, 1))
	testing.expect(tt, !ledger_writable(&l, 99), "an unknown page is never writable")
	testing.expect(tt, !ledger_writable(nil, 0))
	f, _ := ledger_begin(&l)
	_, perr := ledger_prepare(&l, f, []u32{0})
	testing.expect_value(tt, perr, Error.None)
	testing.expect(tt, ledger_writable(&l, 0), "a page of an open frame is still writable")
	token, serr := ledger_submit(&l, f)
	testing.expect_value(tt, serr, Error.None)
	testing.expect(tt, !ledger_writable(&l, 0), "a submitted page is read-only")
	testing.expect(tt, ledger_writable(&l, 1))
	testing.expect(tt, ledger_safe(&l))
	// A second frame pins the same page; it stays read-only until BOTH completed.
	g, _ := ledger_begin(&l)
	_, perr2 := ledger_prepare(&l, g, []u32{0})
	testing.expect_value(tt, perr2, Error.None)
	token2, serr2 := ledger_submit(&l, g)
	testing.expect_value(tt, serr2, Error.None)
	testing.expect_value(tt, ledger_complete(&l, token), Error.None)
	testing.expect(tt, !ledger_writable(&l, 0))
	testing.expect_value(tt, ledger_complete(&l, token2), Error.None)
	testing.expect(tt, ledger_writable(&l, 0))
	// An aborted frame never made its pages read-only.
	h, _ := ledger_begin(&l)
	ledger_prepare(&l, h, []u32{1})
	testing.expect_value(tt, ledger_abort(&l, h), Error.None)
	testing.expect(tt, ledger_writable(&l, 1))
	testing.expect(tt, ledger_safe(&l))
}

// ---------------------------------------------------------------------------
// Metal: a submitted page is never written, placement moves to another page

@(test)
submitted_frames_pin_their_pages_against_cpu_writes :: proc(tt: ^testing.T) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	limits := DEFAULT_LIMITS
	limits.atlas_page_dim = 64
	limits.max_atlas_pages = 2
	rig: Rig
	if !rig_init(tt, &rig, limits) {return}
	defer rig_destroy(tt, &rig)
	p := &rig.painter
	pg0, r0, ok := solid_region(tt, p, 16, 16, {0, 0, 255, 255})
	if !ok {return}
	of, fok := open_frame(tt, &rig, {64, 64}, 1)
	if !fok {return}
	defer close_frame(&rig, of)
	_, perr := ledger_prepare(&p.ledger, of.frame, []u32{pg0})
	testing.expect_value(tt, perr, Error.None)
	// Nothing is committed yet: the open frame's own page can still take regions.
	pg_open, _, ok_open := solid_region(tt, p, 16, 16, {0, 255, 0, 255})
	if !ok_open {return}
	testing.expect_value(tt, pg_open, pg0)

	token, serr := submit(p, of.frame)
	testing.expect_value(tt, serr, Error.None)
	testing.expect(tt, !ledger_writable(&p.ledger, pg0))
	pix := make([]u8, 16 * 16 * 4, context.temp_allocator)
	bm := text.Bitmap {
		pixels = pix,
		stride = 64,
		width  = 16,
		height = 16,
		scale  = {1, 1},
	}
	refusals := p.stats.write_refusals
	uploads := p.stats.uploads
	testing.expect_value(tt, atlas_write(p, pg0, r0, &bm), Error.Pinned)
	testing.expect_value(tt, p.stats.write_refusals, refusals + 1)
	testing.expect_value(tt, p.stats.uploads, uploads) // nothing was written

	// Placement skips the read-only page even though it has room, and opens another one.
	pg1, r1, ok1 := solid_region(tt, p, 16, 16, {255, 0, 0, 255})
	if !ok1 {return}
	testing.expect(tt, pg1 != pg0, "a new region must not land on a submitted page")
	testing.expect_value(tt, p.live_pages, 2)
	// Budget exhausted: a full page region resets the unpinned page, never the pinned one.
	pg2, _, ok2 := solid_region(tt, p, 64, 64, {255, 255, 0, 255})
	if !ok2 {return}
	testing.expect_value(tt, pg2, pg1)
	testing.expect_value(tt, ledger_epoch(&p.ledger, pg0), 0) // the submitted page kept its contents
	testing.expect(tt, r1.w == 16)
	testing.expect_value(tt, p.stats.page_resets, 1)
	// With the other page pinned too there is no room at all: a clean failure.
	of2, f2ok := open_frame(tt, &rig, {64, 64}, 1)
	if !f2ok {return}
	defer close_frame(&rig, of2)
	_, p2err := ledger_prepare(&p.ledger, of2.frame, []u32{pg1})
	testing.expect_value(tt, p2err, Error.None)
	token2, s2err := submit(p, of2.frame)
	testing.expect_value(tt, s2err, Error.None)
	_, _, e3 := atlas_place(p, 16, 16)
	testing.expect_value(tt, e3, Error.Limit)
	testing.expect_value(tt, complete(p, token), Error.None)
	// Retired: the page is writable again and is the first with room.
	testing.expect(tt, ledger_writable(&p.ledger, pg0))
	pg3, _, ok3 := solid_region(tt, p, 16, 16, {1, 2, 3, 255})
	if !ok3 {return}
	testing.expect_value(tt, pg3, pg0)
	testing.expect_value(tt, complete(p, token2), Error.None)
	testing.expect(tt, ledger_safe(&p.ledger))
}

// ---------------------------------------------------------------------------
// Metal: frame 2 misses and uploads while frame 1 is committed and in flight

@(test)
second_frame_misses_while_the_first_is_in_flight_and_both_readbacks_match :: proc(tt: ^testing.T) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	lay1, lay2: Layout
	if !layout_init(tt, &lay1) {return}
	defer layout_destroy(&lay1)
	if !layout_init(tt, &lay2) {return}
	defer layout_destroy(&lay2)
	view1, b1 := layout_build(tt, &lay1, "first frame alpha 日本語 WWW", 0, 200, 40)
	if !b1 {return}
	view2, b2 := layout_build(tt, &lay2, "second βeta qrstuvxyz 漢字仮名 ZZZ", 0, 200, 40)
	if !b2 {return}
	logical := [2]f64{200, 40}
	for scale in SCALES {
		p := &rig.painter
		painter_trim(p) // cold: every page of the earlier scale is gone
		a, aok := open_frame(tt, &rig, logical, scale)
		if !aok {return}
		defer close_frame(&rig, a)
		b, bok := open_frame(tt, &rig, logical, scale)
		if !bok {return}
		defer close_frame(&rig, b)
		params1 := default_params(view1, logical)
		params2 := default_params(view2, logical)

		ha, ea := prepare_panel(p, a.frame, view1, &params1)
		if !testing.expect_value(tt, ea, Error.None) {return}
		enc_a := a.cmd->renderCommandEncoderWithDescriptor(a.rpd)
		testing.expect_value(tt, encode_panel(p, ha, enc_a), Error.None)
		enc_a->endEncoding()
		rba, rbaok := readback_encode(tt, &rig, a.cmd, a.tr)
		if !rbaok {return}
		defer rba.buffer->release()
		token_a, sa := submit(p, a.frame)
		testing.expect_value(tt, sa, Error.None)
		a.cmd->commit() // in flight: the ledger keeps its page pinned until complete()

		before := painter_stats(p)
		hb, eb := prepare_panel(p, b.frame, view2, &params2)
		if !testing.expect_value(tt, eb, Error.None) {return}
		after := painter_stats(p)
		testing.expect(tt, after.glyph_misses > before.glyph_misses, "frame 2 must rasterize new glyphs")
		testing.expect(tt, after.uploads > before.uploads, "frame 2 must upload regions")
		testing.expect_value(tt, after.write_refusals, before.write_refusals) // placement avoided the page
		testing.expect(tt, after.page_creates > before.page_creates, "regions go to a page no submitted frame pins")
		enc_b := b.cmd->renderCommandEncoderWithDescriptor(b.rpd)
		testing.expect_value(tt, encode_panel(p, hb, enc_b), Error.None)
		enc_b->endEncoding()
		rbb, rbbok := readback_encode(tt, &rig, b.cmd, b.tr)
		if !rbbok {return}
		defer rbb.buffer->release()
		token_b, sb := submit(p, b.frame)
		testing.expect_value(tt, sb, Error.None)
		b.cmd->commit()

		a.cmd->waitUntilCompleted()
		b.cmd->waitUntilCompleted()
		testing.expect_value(tt, a.cmd->status(), MTL.CommandBufferStatus.Completed)
		testing.expect_value(tt, b.cmd->status(), MTL.CommandBufferStatus.Completed)
		testing.expect_value(tt, complete(p, token_a), Error.None)
		testing.expect_value(tt, complete(p, token_b), Error.None)
		img_a, img_b := readback_decode(rba), readback_decode(rbb)

		// References from a warm painter with nothing in flight.
		ref_a, rok_a := render(tt, &rig, logical, scale, []Panel_Case{{view1, params1}})
		ref_b, rok_b := render(tt, &rig, logical, scale, []Panel_Case{{view2, params2}})
		if !rok_a || !rok_b {return}
		testing.expect(tt, ink_in(img_a, metal.Pixel_Box{0, 0, img_a.w, img_a.h}) > 40)
		testing.expect(tt, ink_in(img_b, metal.Pixel_Box{0, 0, img_b.w, img_b.h}) > 40)
		testing.expect_value(tt, string(img_a.px), string(ref_a.px))
		testing.expect_value(tt, string(img_b.px), string(ref_b.px))
		testing.expect(tt, ledger_safe(&p.ledger))
	}
}

// ---------------------------------------------------------------------------
// Metal: system UI bold and italic faces

build_system_ui :: proc(tt: ^testing.T, l: ^Layout, body: string, weight: f32, italic: bool) -> (rl.View, bool) {
	options := rl.Options {
		inputs     = rl.Inputs{viewport = rl.IRect{0, 0, 240, 40}, wrap_width = 240, wrap = true},
		font       = t_.Text_Style_Spec{size = 16, weight = weight, line_height = 20, italic = italic}, // empty family
		foreground = rl.Color{0, 0, 0, 1},
	}
	if !testing.expect_value(tt, rl.build(&l.plan, &l.work, rl.Content{text = body}, options), rl.Error.None) {
		return {}, false
	}
	return rl.view(&l.plan), true
}

@(test)
system_ui_bold_and_italic_faces_resolve_and_paint_at_both_scales :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	logical := [2]f64{240, 40}
	Variant :: struct {
		weight: f32,
		italic: bool,
	}
	variants := [4]Variant{{400, false}, {700, false}, {400, true}, {700, true}}
	body := "Bold Italic WWW iii 日本語 ABC"
	for scale in SCALES {
		images: [4]Image
		for v, i in variants {
			lay: Layout
			if !layout_init(tt, &lay) {return}
			defer layout_destroy(&lay)
			view, built := build_system_ui(tt, &lay, body, v.weight, v.italic)
			if !built {return}
			img, ok := render(tt, &rig, logical, scale, []Panel_Case{{view, default_params(view, logical)}})
			if !ok {return}
			testing.expectf(tt, ink_in(img, metal.Pixel_Box{0, 0, img.w, img.h}) > 80, "variant %d at %vx must leave ink", i, scale)
			images[i] = img
		}
		for i in 1 ..< 4 {
			testing.expectf(tt, string(images[i].px) != string(images[0].px), "variant %d must differ from the regular face at %vx", i, scale)
		}
	}
	// An unrelated hidden name stays an explicit failure, never a silent substitute.
	_, e1 := font_resolve(&rig.painter, ".NotASystemFace-Regular", 16, "A")
	testing.expect(tt, e1 == .Face_Substituted || e1 == .Bad_Face)
}

// ---------------------------------------------------------------------------
// Inkless glyphs and the shared clip scissor

@(test)
whitespace_only_text_is_inkless_not_a_native_failure :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	lay: Layout
	if !layout_init(tt, &lay) {return}
	defer layout_destroy(&lay)
	view, built := layout_build(tt, &lay, "     ", 0, 100, 30)
	if !built {return}
	logical := [2]f64{100, 30}
	params := default_params(view, logical)
	params.cursor = {} // Isolate glyph ink from the insertion caret.
	for scale in SCALES {
		img, ok := render(tt, &rig, logical, scale, []Panel_Case{{view, params}})
		if !ok {continue}
		testing.expect_value(tt, ink_in(img, metal.Pixel_Box{0, 0, img.w, img.h}), 0)
	}
	testing.expect(tt, painter_stats(&rig.painter).glyph_misses > 0)
	testing.expect_value(tt, painter_stats(&rig.painter).sprite_draws, 0)
}

@(test)
every_glyph_shares_the_panel_clip_scissor_and_it_is_set_once_per_run :: proc(tt: ^testing.T) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	lay: Layout
	if !layout_init(tt, &lay) {return}
	defer layout_destroy(&lay)
	view, built := layout_build(tt, &lay, "Clipping clipping clipping 日本語 clipping", 0, 200, 60)
	if !built {return}
	logical := [2]f64{200, 60}
	for scale in SCALES {
		of, ok := open_frame(tt, &rig, logical, scale)
		if !ok {return}
		defer close_frame(&rig, of)
		params := default_params(view, logical)
		params.clip = metal.Rect{10.3, 4.2, 120.6, 40.1}
		ph, err := prepare_panel(&rig.painter, of.frame, view, &params)
		if !testing.expect_value(tt, err, Error.None) {return}
		fr := frame_slabs(&rig, of)
		box, bok := rect_pixel_box(params.clip, logical.x, logical.y, fr.pixels.x, fr.pixels.y)
		testing.expect(tt, bok)
		testing.expect(tt, len(fr.draws) > 8, "enough glyphs to distinguish per-glyph from per-clip scissors")
		want := [4]u32{u32(box.left), u32(box.top), u32(box.right), u32(box.bottom)}
		for d in fr.draws {
			testing.expect_value(tt, d.scissor, want)
		}
		sprite_spans: u64
		for s in fr.spans {
			if s.kind == .Sprite {
				sprite_spans += 1
			}
		}
		before := painter_stats(&rig.painter)
		enc := of.cmd->renderCommandEncoderWithDescriptor(of.rpd)
		testing.expect_value(tt, encode_panel(&rig.painter, ph, enc), Error.None)
		enc->endEncoding()
		after := painter_stats(&rig.painter)
		testing.expect(tt, sprite_spans > 0)
		testing.expect_value(tt, after.scissor_sets - before.scissor_sets, sprite_spans)
	}
}

// ---------------------------------------------------------------------------
// Bounds of region writes

@(test)
atlas_write_rejects_empty_and_mismatched_regions :: proc(tt: ^testing.T) {
	limits := DEFAULT_LIMITS
	limits.atlas_page_dim = 64
	limits.max_atlas_pages = 1
	rig: Rig
	if !rig_init(tt, &rig, limits) {return}
	defer rig_destroy(tt, &rig)
	p := &rig.painter
	pg, reg, ok := solid_region(tt, p, 8, 8, {9, 9, 9, 255})
	if !ok {return}
	pix := make([]u8, 8 * 8 * 4, context.temp_allocator)
	good := text.Bitmap{pixels = pix, stride = 32, width = 8, height = 8, scale = {1, 1}}
	uploads := p.stats.uploads
	testing.expect_value(tt, atlas_write(p, pg, Atlas_Region{reg.x, reg.y, 0, 8}, &good), Error.Bad_Input)
	testing.expect_value(tt, atlas_write(p, pg, Atlas_Region{reg.x, reg.y, 8, 0}, &good), Error.Bad_Input)
	testing.expect_value(tt, atlas_write(p, pg, Atlas_Region{reg.x, reg.y, 8, 7}, &good), Error.Bad_Input) // size mismatch
	testing.expect_value(tt, atlas_write(p, pg + 5, reg, &good), Error.Bad_Input) // unknown page
	empty := text.Bitmap{scale = {1, 1}}
	testing.expect_value(tt, atlas_write(p, pg, Atlas_Region{reg.x, reg.y, 0, 0}, &empty), Error.Bad_Input)
	testing.expect_value(tt, p.stats.uploads, uploads)
	testing.expect_value(tt, atlas_write(p, pg, reg, &good), Error.None)
	testing.expect_value(tt, p.stats.uploads, uploads + 1)
}
