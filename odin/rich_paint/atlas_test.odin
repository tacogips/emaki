#+build darwin
package rich_paint

// Atlas, lifetime, failure-path and regression tests (round 3). Pure tests need no
// Metal; the others render offscreen on the real device and read the target back.

import "core:log"
import "core:mem"
import "core:testing"
import "core:time"
import rl "../rich_layout"
import t_ "../typography"
import metal "../../vendor/gekko/metal"
import text "../../vendor/gekko/text"
import NS "core:sys/darwin/Foundation"
import MTL "vendor:darwin/Metal"

// ---------------------------------------------------------------------------
// Pure: shelf allocator

@(test)
shelf_allocator_regions_stay_inside_the_page_and_never_overlap :: proc(tt: ^testing.T) {
	for dim in ([?]i32{16, 64, 100, 256}) {
		shelves := make([dynamic]Shelf, context.allocator)
		defer delete(shelves)
		regions := make([dynamic]Atlas_Region, context.allocator)
		defer delete(regions)
		next_y: i32
		seed := u64(0x9E3779B97F4A7C15) + u64(dim)
		failures := 0
		for _ in 0 ..< 1500 {
			seed = seed * 6364136223846793005 + 1442695040888963407
			w := i32((seed >> 33) % u64(max(dim / 2, 1))) + 1
			seed = seed * 6364136223846793005 + 1442695040888963407
			h := i32((seed >> 33) % u64(max(dim / 3, 1))) + 1
			before_len, before_y := len(shelves), next_y
			taken_before, _ := shelf_used_area(shelves[:])
			r, ok, err := shelf_alloc(&shelves, &next_y, dim, w, h)
			if !testing.expect_value(tt, err, Error.None) {return}
			if !ok {
				failures += 1
				taken_after, _ := shelf_used_area(shelves[:])
				testing.expect_value(tt, len(shelves), before_len)
				testing.expect_value(tt, next_y, before_y)
				testing.expect_value(tt, taken_after, taken_before)
				continue
			}
			testing.expect_value(tt, r.w, w)
			testing.expect_value(tt, r.h, h)
			testing.expect(tt, r.x >= 0 && r.y >= 0 && r.x + r.w <= dim && r.y + r.h <= dim, "region inside the page")
			for o in regions {
				disjoint := r.x + r.w <= o.x || o.x + o.w <= r.x || r.y + r.h <= o.y || o.y + o.h <= r.y
				if !testing.expect(tt, disjoint, "regions overlap") {return}
			}
			append(&regions, r)
			if !testing.expect(tt, shelf_ok(shelves[:], next_y, dim), "shelf invariants") {return}
		}
		testing.expect(tt, failures > 0, "a page must eventually fill")
		testing.expect(tt, len(regions) > 0)
		// A reset page behaves like a new one.
		shelf_reset(&shelves, &next_y)
		r, ok, _ := shelf_alloc(&shelves, &next_y, dim, 3, 3)
		testing.expect(tt, ok && r == Atlas_Region{0, 0, 3, 3})
	}
}

@(test)
shelf_allocator_rejects_invalid_sizes_and_bounds_fragmentation :: proc(tt: ^testing.T) {
	shelves := make([dynamic]Shelf, context.allocator)
	defer delete(shelves)
	next_y: i32
	for size in ([?][2]i32{{0, 4}, {4, 0}, {-1, 4}, {65, 4}, {4, 65}}) {
		_, ok, err := shelf_alloc(&shelves, &next_y, 64, size.x, size.y)
		testing.expect(tt, !ok)
		testing.expect_value(tt, err, Error.Bad_Input)
	}
	_, _, err := shelf_alloc(&shelves, &next_y, 0, 1, 1)
	testing.expect_value(tt, err, Error.Bad_Input)
	// Fragmentation: mixed glyph heights keep at least 45% of the reserved shelf texels.
	big := make([dynamic]Shelf, context.allocator)
	defer delete(big)
	by: i32
	covered: u64
	heights := [?]i32{12, 16, 20, 24, 14, 9, 22}
	for i in 0 ..< 400 {
		h := heights[i % len(heights)]
		r, ok, _ := shelf_alloc(&big, &by, 512, 10 + i32(i % 7), h)
		if ok {
			covered += u64(r.w) * u64(r.h)
		}
	}
	taken, _ := shelf_used_area(big[:])
	testing.expect(tt, covered * 100 >= taken * 45, "shelf utilisation fell below 45%")
}

// ---------------------------------------------------------------------------
// Pure: page lifetimes in the ledger

@(test)
ledger_reset_respects_pins_and_raises_epochs :: proc(tt: ^testing.T) {
	l: Ledger
	testing.expect_value(tt, ledger_init(&l, context.allocator, 5, 2, 2, 3, 3, 1000), Error.None)
	defer ledger_destroy(&l)
	testing.expect_value(tt, ledger_reset(&l, 0), Error.Stale) // not resident
	testing.expect_value(tt, ledger_reset(&l, 9), Error.Bad_Input)
	testing.expect_value(tt, ledger_load(&l, 0), Error.None)
	testing.expect_value(tt, ledger_load(&l, 1), Error.None)
	f, berr := ledger_begin(&l)
	testing.expect_value(tt, berr, Error.None)
	_, perr := ledger_prepare(&l, f, []u32{0})
	testing.expect_value(tt, perr, Error.None)
	testing.expect_value(tt, ledger_reset(&l, 0), Error.Pinned)
	testing.expect_value(tt, ledger_epoch(&l, 0), 0)
	testing.expect_value(tt, ledger_reset(&l, 1), Error.None) // unpinned neighbour
	testing.expect_value(tt, ledger_epoch(&l, 1), 1)
	testing.expect_value(tt, ledger_epoch(&l, 0), 0) // the pinned page keeps its lifetime
	testing.expect_value(tt, ledger_abort(&l, f), Error.None)
	testing.expect_value(tt, ledger_reset(&l, 0), Error.None)
	testing.expect_value(tt, ledger_evict(&l, 0), Error.None)
	testing.expect_value(tt, ledger_epoch(&l, 0), 2) // reset then release: two lifetimes ended
	testing.expect(tt, ledger_safe(&l))
}

// ---------------------------------------------------------------------------
// Metal helpers

solid_region :: proc(tt: ^testing.T, p: ^Painter, w, h: int, bgra: [4]u8) -> (page: u32, r: Atlas_Region, ok: bool) {
	pix := make([]u8, w * h * 4, context.temp_allocator)
	for i in 0 ..< w * h {
		for c, j in bgra {pix[i * 4 + j] = c}
	}
	bm := text.Bitmap {
		pixels = pix,
		stride = w * 4,
		width  = w,
		height = h,
		scale  = {1, 1},
	}
	pg, reg, err := atlas_place(p, w, h)
	if !testing.expect_value(tt, err, Error.None) {return}
	if !testing.expect_value(tt, atlas_write(p, pg, reg, &bm), Error.None) {return}
	return pg, reg, true
}

// run_synthetic encodes hand-built sprite draws as one panel of a real frame and reads
// the target back. White-box: it fills the frame slabs the way prepare_panel does.
run_synthetic :: proc(tt: ^testing.T, r: ^Rig, logical: [2]f64, draws: []Sprite_Draw, pages: []u32) -> (img: Image, ok: bool) {
	of := open_frame(tt, r, logical, 1) or_return
	defer close_frame(r, of)
	fr := frame_slabs(r, of)
	for d in draws {
		append(&fr.draws, d)
		span_append(&fr.spans, 0, .Sprite, len(fr.draws) - 1, r.painter.limits.max_span)
	}
	ph, perr := ledger_prepare(&r.painter.ledger, of.frame, pages)
	if !testing.expect_value(tt, perr, Error.None) {return}
	append(&fr.panels, Panel_Rec{span_first = 0, span_count = len(fr.spans)})
	enc := of.cmd->renderCommandEncoderWithDescriptor(of.rpd)
	if !testing.expect(tt, enc != nil) {return}
	eerr := encode_panel(&r.painter, ph, enc)
	enc->endEncoding()
	if !testing.expect_value(tt, eerr, Error.None) {return}
	token, serr := submit(&r.painter, of.frame)
	if !testing.expect_value(tt, serr, Error.None) {return}
	rb, rok := readback_encode(tt, r, of.cmd, of.tr)
	if !rok {return}
	defer rb.buffer->release()
	of.cmd->commit()
	of.cmd->waitUntilCompleted()
	status_ok := testing.expect_value(tt, of.cmd->status(), MTL.CommandBufferStatus.Completed)
	testing.expect_value(tt, complete(&r.painter, token), Error.None)
	if !status_ok {return}
	return readback_decode(rb), true
}

fnv64 :: proc(b: []u8) -> u64 {
	h := u64(0xcbf29ce484222325)
	for v in b {
		h = (h ~ u64(v)) * 0x100000001b3
	}
	return h
}

// ---------------------------------------------------------------------------
// Metal: ordered contiguous batching over pages

@(test)
page_changes_flush_batches_in_order_and_preserve_overdraw :: proc(tt: ^testing.T) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	limits := DEFAULT_LIMITS
	limits.atlas_page_dim = 64
	limits.max_atlas_pages = 2
	rig: Rig
	if !rig_init(tt, &rig, limits) {return}
	defer rig_destroy(tt, &rig)
	p := &rig.painter

	// Page 0: a full-width red strip, then a filler that closes the page. Page 1: blue.
	pa, ra, aok := solid_region(tt, p, 64, 24, {0, 0, 255, 255})
	if !aok {return}
	_, _, fok := solid_region(tt, p, 64, 40, {0, 255, 0, 255})
	if !fok {return}
	pb, rb_, bok := solid_region(tt, p, 64, 24, {255, 0, 0, 255})
	if !bok {return}
	testing.expect_value(tt, pa, 0)
	testing.expect_value(tt, pb, 1)

	mk :: proc(page: u32, r: Atlas_Region, x, y: i32) -> Sprite_Draw {
		return Sprite_Draw {
			page = page,
			atlas = {r.x, r.y},
			size = {r.w, r.h},
			origin = {x, y},
			scissor = {u32(x), u32(y), u32(x + r.w), u32(y + r.h)},
		}
	}
	// A (red, page 0), B (blue, page 1, overlaps A), A again (overlaps B and A).
	draws := []Sprite_Draw{mk(pa, ra, 10, 10), mk(pb, rb_, 10, 18), mk(pa, ra, 10, 26)}
	before := painter_stats(p)
	img, ok := run_synthetic(tt, &rig, {100, 60}, draws, []u32{0, 1})
	if !ok {return}
	after := painter_stats(p)
	testing.expect_value(tt, after.sprite_draws - before.sprite_draws, 3)
	testing.expect_value(tt, after.batch_flushes - before.batch_flushes, 3) // A | B | A, never A A | B
	testing.expect_value(tt, after.page_switches - before.page_switches, 2)
	testing.expect_value(tt, pixel(img, 40, 12), [4]int{255, 0, 0, 255}) // A only
	testing.expect_value(tt, pixel(img, 40, 22), [4]int{0, 0, 255, 255}) // B over A
	testing.expect_value(tt, pixel(img, 40, 38), [4]int{255, 0, 0, 255}) // second A over B
	testing.expect_value(tt, pixel(img, 40, 47), [4]int{255, 0, 0, 255})
	testing.expect(tt, is_clear(img, 5, 12), "left of the strips stays clear")
	testing.expect(tt, is_clear(img, 40, 55), "below the strips stays clear")

	// Same page, 200 contiguous draws: batches only split at the 85 record capacity.
	many := make([]Sprite_Draw, 200, context.temp_allocator)
	for i in 0 ..< 200 {
		many[i] = mk(pa, ra, i32(i % 30), i32(i % 36))
	}
	before = painter_stats(p)
	_, ok2 := run_synthetic(tt, &rig, {100, 60}, many, []u32{0})
	if !ok2 {return}
	after = painter_stats(p)
	testing.expect_value(tt, after.batch_flushes - before.batch_flushes, 3)
	testing.expect_value(tt, after.page_switches - before.page_switches, 0)
}

// ---------------------------------------------------------------------------
// Metal: page pressure, reuse and reset against a roomy painter

@(test)
small_atlas_pages_reset_and_reuse_but_match_a_roomy_painter_pixel_for_pixel :: proc(tt: ^testing.T) {
	small_limits := DEFAULT_LIMITS
	small_limits.atlas_page_dim = 256
	small_limits.max_atlas_pages = 2
	small, roomy: Rig
	if !rig_init(tt, &small, small_limits) {return}
	defer rig_destroy(tt, &small)
	if !rig_init(tt, &roomy) {return}
	defer rig_destroy(tt, &roomy)
	words := [?]string {
		"quickbrown", "jumpsover", "lazydogs", "PACKMYBOX", "WITHFIVE", "DOZENLIQ",
		"hello日本語", "こんにちは", "stuvwxyz01", "2345678!?", "ABCDEFGHIJ", "klmnopqrst",
		"天地玄黄宇宙", "日月盈昃辰宿", "寒来暑往秋収", "金生麗水玉出",
		"天地玄黄宇宙", "quickbrown", "日本語漢字仮名",
	}
	logical := [2]f64{200, 30}
	for word in words {
		lay: Layout
		if !layout_init(tt, &lay) {return}
		defer layout_destroy(&lay)
		view, built := layout_build(tt, &lay, word, 0, 200, 30)
		if !built {return}
		for scale in SCALES {
			params := default_params(view, logical)
			a, aok := render(tt, &small, logical, scale, []Panel_Case{{view, params}})
			b, bok := render(tt, &roomy, logical, scale, []Panel_Case{{view, params}})
			if !aok || !bok {return}
			if !testing.expect_value(tt, string(a.px), string(b.px)) {
				log.errorf("page pressure changed the pixels of %q at %vx", word, scale)
				return
			}
		}
	}
	s := painter_stats(&small.painter)
	testing.expect_value(tt, s.page_creates, 2)
	testing.expect(tt, s.page_resets > 0, "the two pages must have been reset and reused")
	testing.expect_value(tt, s.alloc_failures, 0)
	testing.expect(tt, small.painter.live_pages <= 2)
	info := painter_atlas_info(&small.painter)
	testing.expect(tt, info.pages == 2 && info.bytes == 2 * 256 * 256 * 4)
	testing.expect(tt, info.taken_texels <= info.shelf_texels && info.shelf_texels <= info.capacity)
	testing.expect_value(tt, painter_stats(&roomy.painter).page_resets, 0)
	// Page reuse is bounded memory: trimming releases exactly the live pages.
	testing.expect_value(tt, painter_trim(&small.painter), 2)
	bytes, _ := painter_cache_bytes(&small.painter)
	testing.expect_value(tt, bytes, 0)
}

// ---------------------------------------------------------------------------
// Metal: pins, resets and failure paths

@(test)
pinned_pages_refuse_reset_and_unpinned_pages_reset_whole :: proc(tt: ^testing.T) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	limits := DEFAULT_LIMITS
	limits.atlas_page_dim = 64
	limits.max_atlas_pages = 1
	rig: Rig
	if !rig_init(tt, &rig, limits) {return}
	defer rig_destroy(tt, &rig)
	lay: Layout
	if !layout_init(tt, &lay) {return}
	defer layout_destroy(&lay)
	view, built := layout_build(tt, &lay, "ab", 0, 100, 30)
	if !built {return}
	logical := [2]f64{100, 30}
	of, ok := open_frame(tt, &rig, logical, 1)
	if !ok {return}
	defer close_frame(&rig, of)
	params := default_params(view, logical)
	_, perr := prepare_panel(&rig.painter, of.frame, view, &params)
	testing.expect_value(tt, perr, Error.None)
	p := &rig.painter
	testing.expect_value(tt, ledger_pins(&p.ledger, 0), 1)
	// The only page is pinned: nothing can reset it and nothing else fits.
	testing.expect_value(tt, atlas_reset_page(p, 0), Error.Pinned)
	_, _, e1 := atlas_place(p, 64, 64)
	testing.expect_value(tt, e1, Error.Limit)
	_, _, e2 := atlas_place(p, 65, 10) // wider than a page: never fits
	testing.expect_value(tt, e2, Error.Limit)
	testing.expect(tt, p.stats.alloc_failures >= 2)
	testing.expect_value(tt, painter_trim(p), 0)
	_, entries := painter_cache_bytes(p)
	testing.expect(tt, entries >= 2)
	// Retire the frame: the page may be reset as a whole, dropping every region on it.
	testing.expect_value(tt, abort(p, of.frame), Error.None)
	page, reg, e3 := atlas_place(p, 64, 64)
	testing.expect_value(tt, e3, Error.None)
	testing.expect_value(tt, page, 0)
	testing.expect_value(tt, reg, Atlas_Region{0, 0, 64, 64})
	testing.expect_value(tt, p.stats.page_resets, 1)
	_, entries = painter_cache_bytes(p)
	testing.expect_value(tt, entries, 0)
	testing.expect_value(tt, ledger_epoch(&p.ledger, 0), 1)
	testing.expect(tt, ledger_safe(&p.ledger))
	testing.expect_value(tt, painter_trim(p), 1)
	testing.expect_value(tt, p.live_pages, 0)
}

@(test)
page_create_and_upload_failures_leave_the_painter_consistent :: proc(tt: ^testing.T) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	lay: Layout
	if !layout_init(tt, &lay) {return}
	defer layout_destroy(&lay)
	view, built := layout_build(tt, &lay, "fault 日本語", 0, 200, 30)
	if !built {return}
	logical := [2]f64{200, 30}
	of, ok := open_frame(tt, &rig, logical, 2)
	if !ok {return}
	defer close_frame(&rig, of)
	params := default_params(view, logical)
	p := &rig.painter
	fr := frame_slabs(&rig, of)

	p.faults.page_create = 1
	_, err := prepare_panel(p, of.frame, view, &params)
	testing.expect_value(tt, err, Error.Metal)
	testing.expect_value(tt, len(p.pages), 0)
	testing.expect_value(tt, p.live_pages, 0)
	testing.expect_value(tt, len(fr.draws), 0)
	testing.expect_value(tt, len(fr.panels), 0)
	testing.expect_value(tt, len(p.scratch_pages), 0)
	testing.expect(tt, ledger_safe(&p.ledger))

	p.faults.write = 3
	_, err = prepare_panel(p, of.frame, view, &params)
	testing.expect_value(tt, err, Error.Metal)
	testing.expect_value(tt, len(fr.draws), 0)
	testing.expect_value(tt, len(fr.panels), 0)
	testing.expect(tt, ledger_safe(&p.ledger))
	testing.expect_value(tt, ledger_pins(&p.ledger, 0), 0)
	pages_after_failure := p.live_pages

	// The same frame is still usable and finishes normally once the faults are gone.
	ph, err2 := prepare_panel(p, of.frame, view, &params)
	testing.expect_value(tt, err2, Error.None)
	testing.expect_value(tt, p.live_pages, pages_after_failure)
	testing.expect_value(tt, ledger_pins(&p.ledger, 0), 1)
	enc := of.cmd->renderCommandEncoderWithDescriptor(of.rpd)
	testing.expect_value(tt, encode_panel(p, ph, enc), Error.None)
	enc->endEncoding()
}

@(test)
fresh_painters_never_reuse_an_owner_and_invalid_limits_are_rejected :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {return}
	first := rig.painter.ledger.owner
	frame, ferr := ledger_begin(&rig.painter.ledger)
	testing.expect_value(tt, ferr, Error.None)
	stale := frame
	testing.expect_value(tt, ledger_abort(&rig.painter.ledger, frame), Error.None)
	testing.expect(tt, ledger_idle(&rig.painter.ledger), "rig-check first")
	rig_destroy(tt, &rig)
	rig = {}
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	testing.expect(tt, rig.painter.ledger.owner != first, "owner identity must be monotonic")
	second, serr := ledger_begin(&rig.painter.ledger)
	testing.expect_value(tt, serr, Error.None)
	testing.expect_value(tt, ledger_abort(&rig.painter.ledger, stale), Error.Foreign)
	testing.expect_value(tt, ledger_abort(&rig.painter.ledger, second), Error.None)

	testing.expect(tt, ledger_idle(&rig.painter.ledger), "rig-check second")
	bad: [6]Limits
	for i in 0 ..< len(bad) {
		bad[i] = DEFAULT_LIMITS
	}
	bad[0].max_cache_entries = MAX_CACHE_ENTRIES + 1
	bad[1].atlas_page_dim = MIN_ATLAS_DIM - 1
	bad[2].atlas_page_dim = MAX_ATLAS_DIM + 1
	bad[3].max_atlas_pages = 0
	bad[4].max_atlas_pages = MAX_ATLAS_PAGES + 1
	bad[5].max_cache_bytes = 1 // below one page
	for limits, i in bad {
		candidate: Painter
		got := painter_init(&candidate, &rig.renderer, &rig.tp, context.allocator, limits)
		testing.expectf(tt, got == .Bad_Input, "limits %d: got %v", i, got)
		if got == .None {
			painter_destroy(&candidate)
		}
	}
	// A budget near max(u64) must neither overflow nor be refused.
	huge := DEFAULT_LIMITS
	huge.max_cache_bytes = max(u64)
	other: Rig
	if rig_init(tt, &other, huge) {
		rig_destroy(tt, &other)
	}
}

// ---------------------------------------------------------------------------
// Regressions for the round 1 and 2 findings

@(test)
leading_block_row_gets_no_label_and_classes_skip_blocks :: proc(tt: ^testing.T) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	block := rl.Row {
		y      = 0,
		height = 30,
	}
	block.block.present = true
	block.block.value = 1
	block.visual.line = 0
	line := rl.Row {
		y      = 30,
		height = 20,
		baseline = 45,
	}
	line.visual.line = 1
	line.segment = rl.R{0, 0}
	rows := []rl.Row{block, line}
	view := synthetic_view(rl.IRect{40, 0, 100, 60}, rows, nil)
	logical := [2]f64{200, 60}
	params := default_params(view, logical)
	params.gutter = Gutter{true, "Helvetica", 16, 20, Color{0.8, 0.8, 0.8, 1}, Color{0, 0, 0.6, 1}}
	params.meta.classes = []Segment_Class{{line = 1, bytes = rl.R{0, 0}, sized = false}}
	of, ok := open_frame(tt, &rig, logical, 1)
	if !ok {return}
	defer close_frame(&rig, of)
	_, err := prepare_panel(&rig.painter, of.frame, view, &params)
	testing.expect_value(tt, err, Error.None) // classes no longer reject block rows
	fr := frame_slabs(&rig, of)
	testing.expect_value(tt, len(fr.draws), 1) // exactly one label: the text row, not the block
	// Labels are positioned from the row they belong to: the block row (top 0) is unlabelled.
	if len(fr.draws) == 1 {
		testing.expect(tt, fr.draws[0].origin.y >= 30, "label belongs to the second row")
	}

	bad := params
	bad.meta.classes = []Segment_Class{{line = 1, bytes = rl.R{5, 3}}}
	_, err = prepare_panel(&rig.painter, of.frame, view, &bad)
	testing.expect_value(tt, err, Error.Bad_Meta)
}

@(test)
media_pairing_is_validated_without_a_provider :: proc(tt: ^testing.T) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	logical := [2]f64{100, 60}
	raw := []rl.Media{{1, rl.IRect{0, 0, 50, 50}}}
	cases := [?]struct {
		raw, pub: []rl.Media,
		want:     Error,
	} {
		{raw, []rl.Media{{99, rl.IRect{0, 0, 5, 5}}}, .Mismatch}, // wrong id
		{raw, []rl.Media{{1, rl.IRect{10, 10, -5, -5}}}, .Mismatch}, // negative published size
		{raw, []rl.Media{{1, rl.IRect{40, 40, 20, 20}}}, .Mismatch}, // escapes the raw slot
		{[]rl.Media{{1, rl.IRect{0, 0, 5, 5}}, {1, rl.IRect{0, 0, 5, 5}}}, nil, .Mismatch}, // duplicate raw ids
		{raw, []rl.Media{{1, rl.IRect{5, 5, 20, 20}}}, .None},
		{raw, nil, .None}, // fully clipped: no published slot
	}
	for c, i in cases {
		view := synthetic_view(rl.IRect{0, 0, 100, 60}, nil, nil)
		view.raw_media = c.raw
		view.media = c.pub
		_, err := render_expect_prepare_error(tt, &rig, logical, 1, view, default_params(view, logical))
		testing.expectf(tt, err == c.want, "case %d: got %v want %v", i, err, c.want)
	}
}

@(test)
non_finite_row_geometry_and_gutter_fonts_are_rejected :: proc(tt: ^testing.T) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	logical := [2]f64{200, 60}
	nan := f32(0)
	nan = nan / nan
	// A NaN baseline under a composition strip must not be masked by min().
	marked := []rl.Rect{{0, 0, 10, 20}}
	row := rl.Row {
		y        = 0,
		height   = 20,
		baseline = nan,
		marked   = marked,
	}
	view := synthetic_view(rl.IRect{0, 0, 100, 20}, []rl.Row{row}, nil)
	_, err := render_expect_prepare_error(tt, &rig, logical, 1, view, default_params(view, logical))
	testing.expect_value(tt, err, Error.Bad_Input)
	// A NaN row top under a visible gutter is a Bad_Input, not a skipped label.
	labelled := rl.Row {
		y      = nan,
		height = 20,
	}
	view2 := synthetic_view(rl.IRect{40, 0, 100, 20}, []rl.Row{labelled}, nil)
	params := default_params(view2, logical)
	params.gutter = Gutter{true, "Helvetica", 16, 20, Color{0.8, 0.8, 0.8, 1}, Color{0, 0, 0.6, 1}}
	_, err = render_expect_prepare_error(tt, &rig, logical, 1, view2, params)
	testing.expect_value(tt, err, Error.Bad_Input)
	// Gutter font parameters are validated even when the gutter is entirely clipped away.
	params.bounds = metal.Rect{150, 0, 10, 10}
	params.gutter.size = 5000
	view3 := synthetic_view(rl.IRect{40, 0, 100, 20}, nil, nil)
	params.content_key = view3.inputs.content_key
	params.font_key = view3.inputs.font_key
	_, err = render_expect_prepare_error(tt, &rig, logical, 1, view3, params)
	testing.expect_value(tt, err, Error.Bad_Input)
}

@(test)
decorations_join_contiguous_f32_glyphs_but_not_real_gaps :: proc(tt: ^testing.T) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	of, ok := open_frame(tt, &rig, {2000, 40}, 1)
	if !ok {return}
	defer close_frame(&rig, of)
	deco := rl.Decoration {
		color     = Color{0, 0, 0, 1},
		thickness = 1.5,
	}
	// Adjacent f32 glyphs whose f64 sum may fall a few ULPs short of the next origin.
	starts := [?]f32{0.1, 1.1, 33.3, 123.456, 999.9}
	advances := [?]f32{0.3, 2.2, 7.7, 5.55, 9.1}
	for s, i in starts {
		a := advances[i]
		next := f32(f64(s) + f64(a)) // nearest f32 of the exact sum, possibly a ULP off
		g1 := rl.Glyph {
			origin  = rl.Point{s, 10},
			advance = rl.Point{a, 0},
		}
		g2 := rl.Glyph {
			origin  = rl.Point{next + 0.0000001 * next, 10}, // a few ULPs of slack
			advance = rl.Point{a, 0},
		}
		g3 := rl.Glyph { // a real gap: a whole advance of whitespace
			origin  = rl.Point{next + 3 * a, 10},
			advance = rl.Point{a, 0},
		}
		piece := rl.Piece{glyphs = []rl.Glyph{g1, g2, g3}}
		piece.style.underline.present = true
		piece.style.underline.value = deco
		row := rl.Row {
			height   = 20,
			baseline = 15,
			pieces   = []rl.Piece{piece},
		}
		view := synthetic_view(rl.IRect{0, 0, 2000, 40}, []rl.Row{row}, nil)
		view.faces = []rl.Face{{"Helvetica", 16}}
		params := default_params(view, {2000, 40})
		fr := frame_slabs(&rig, of)
		before := len(fr.quads)
		_, err := prepare_panel(&rig.painter, of.frame, view, &params)
		testing.expect_value(tt, err, Error.None)
		testing.expectf(tt, len(fr.quads) - before == 2, "start %v: want the joined pair and the separate glyph, got %d quads", s, len(fr.quads) - before)
	}
}

@(test)
default_system_ui_face_resolves_and_paints :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	lay: Layout
	if !layout_init(tt, &lay) {return}
	defer layout_destroy(&lay)
	options := rl.Options {
		inputs     = rl.Inputs{viewport = rl.IRect{0, 0, 200, 40}, wrap_width = 200, wrap = true},
		font       = t_.Text_Style_Spec{size = 16, weight = 400, line_height = 20}, // empty family: system UI font
		foreground = rl.Color{0, 0, 0, 1},
	}
	if !testing.expect_value(tt, rl.build(&lay.plan, &lay.work, rl.Content{text = "System UI 日本語"}, options), rl.Error.None) {return}
	view := rl.view(&lay.plan)
	logical := [2]f64{200, 40}
	for scale in SCALES {
		img, ok := render(tt, &rig, logical, scale, []Panel_Case{{view, default_params(view, logical)}})
		if !ok {continue}
		testing.expect(tt, ink_in(img, metal.Pixel_Box{0, 0, img.w, img.h}) > 40, "system UI text must leave ink")
	}
}

// ---------------------------------------------------------------------------
// Matched warm/cold fixture for later optimization

@(test)
warm_and_cold_frames_match_pixels_and_the_warm_path_allocates_nothing :: proc(tt: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	{
		rig: Rig
		if !rig_init(tt, &rig, DEFAULT_LIMITS, mem.tracking_allocator(&track)) {return}
		defer rig_destroy(tt, &rig)
		lay: Layout
		if !layout_init(tt, &lay) {return}
		defer layout_destroy(&lay)
		view, built := layout_build(tt, &lay, "The quick brown fox 日本語 jumps over the lazy dog, 12345.", 0, 200, 60)
		if !built {return}
		logical := [2]f64{200, 60}
		for scale in SCALES {
			rig.painter.stats = {}
			params := default_params(view, logical)
			params.gutter = Gutter{}
			timings: [3]time.Duration
			images: [3]Image
			stats: [3]Stats
			allocs: [3]i64
			for k in 0 ..< 3 {
				if k == 0 {
					// Cold means an empty atlas: release every page of the earlier scale.
					painter_trim(&rig.painter)
				}
				a0 := track.total_allocation_count
				t0 := time.tick_now()
				img, ok := render(tt, &rig, logical, scale, []Panel_Case{{view, params}})
				timings[k] = time.tick_since(t0)
				if !ok {return}
				allocs[k] = track.total_allocation_count - a0
				images[k] = img
				stats[k] = painter_stats(&rig.painter)
			}
			testing.expect_value(tt, string(images[0].px), string(images[1].px))
			testing.expect_value(tt, string(images[1].px), string(images[2].px))
			testing.expect(tt, stats[0].glyph_misses > 0 && stats[0].uploads > 0 && stats[0].cold_panels == 1)
			testing.expect_value(tt, stats[2].glyph_misses, stats[0].glyph_misses) // warm frames never raster
			testing.expect_value(tt, stats[2].uploads, stats[0].uploads)
			testing.expect_value(tt, stats[2].warm_panels, 2)
			testing.expect(tt, stats[2].glyph_hits > stats[0].glyph_hits)
			testing.expect_value(tt, stats[2].page_creates, stats[0].page_creates)
			draws0 := stats[0].sprite_draws
			testing.expect_value(tt, stats[1].sprite_draws - stats[0].sprite_draws, draws0)
			testing.expect_value(tt, stats[2].sprite_draws - stats[1].sprite_draws, draws0)
			testing.expect_value(tt, stats[2].batch_flushes - stats[1].batch_flushes, stats[1].batch_flushes - stats[0].batch_flushes)
			// The second warm frame allocates nothing in the painter (slabs and indexes are reused).
			testing.expect_value(tt, allocs[2], 0)
				// The panel clip is the full target, so no draw ever changes the scissor.
				testing.expect_value(tt, stats[2].scissor_sets, 0)
			log.infof(
				"rich_paint fixture scale=%vx draws=%d flushes=%d scissor_sets=%d page_switches=%d regions=%d upload_bytes=%d cold=%v warm1=%v warm2=%v cold_allocs=%d hash=%016x",
				scale,
				draws0,
				stats[0].batch_flushes,
					stats[0].scissor_sets,
					stats[0].page_switches,
				stats[0].uploads,
				stats[0].upload_bytes,
				timings[0],
				timings[1],
				timings[2],
				allocs[0],
				fnv64(images[0].px),
			)
		}
	}
	testing.expect_value(tt, len(track.allocation_map), 0)
	testing.expect_value(tt, len(track.bad_free_array), 0)
}
