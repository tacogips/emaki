#+test
package page

import "base:runtime"
import "core:mem"
import "core:testing"
import "core:thread"

// ---------------------------------------------------------------------------
// Word validation

@(test)
test_validate_words_utf8 :: proc(t: ^testing.T) {
	words := [?]Word_Box{{0, 3, {0, 0, 1, 1}}, {3, 7, {2, 0, 3, 1}}}
	block, ok := text_block_init(1, "猫😀", words[:])
	testing.expect(t, ok)
	removed := text_block_validate_words(&block)
	testing.expect_value(t, removed, 0)
	testing.expect_value(t, len(block.words), 2)
	testing.expect_value(t, block.words[0].start, uint(0))
	testing.expect_value(t, block.words[0].end, uint(3))
	testing.expect_value(t, block.words[1].start, uint(3))
	testing.expect_value(t, block.words[1].end, uint(7))
}

@(test)
test_validate_words_drops :: proc(t: ^testing.T) {
	// start == end, end past the length, interior of a scalar (start and end), and a
	// word that starts before the last retained start.
	words := [?]Word_Box {
		{0, 3, {1, 1, 2, 2}}, // keep
		{3, 3, {}}, // empty
		{1, 3, {}}, // starts inside 猫
		{3, 5, {}}, // ends inside 😀
		{3, 8, {}}, // past the length
		{4, 4, {}}, // empty (and not a boundary)
		{3, 7, {5, 5, 6, 6}}, // keep
		{0, 3, {}}, // start 0 < last 3
		{7, 9, {}}, // start at the end but end past it
	}
	block := Text_Block {
		id    = 9,
		text  = "猫😀",
		words = words[:],
	}
	removed := text_block_validate_words(&block)
	testing.expect_value(t, removed, 7)
	testing.expect_value(t, len(block.words), 2)
	// Rectangles are untouched and order is stable.
	testing.expect_value(t, block.words[0].rect, Norm_Rect{1, 1, 2, 2})
	testing.expect_value(t, block.words[1].rect, Norm_Rect{5, 5, 6, 6})
	// The backing array keeps its full length for deallocation by the owner.
	testing.expect_value(t, len(words), 9)
}

@(test)
test_validate_words_equal_starts_and_overlap :: proc(t: ^testing.T) {
	// last tracks the START of the retained word only.
	words := [?]Word_Box {
		{0, 5, {}}, // keep, last = 0
		{2, 3, {}}, // keep, last = 2
		{1, 4, {}}, // drop: 1 < 2
		{2, 6, {}}, // keep: equal start survives, last = 2
		{3, 6, {}}, // keep, last = 3
		{3, 4, {}}, // keep: equal start
		{0, 1, {}}, // drop
	}
	block := Text_Block {
		id    = 1,
		text  = "abcdefg",
		words = words[:],
	}
	removed := text_block_validate_words(&block)
	testing.expect_value(t, removed, 2)
	starts := [?]uint{0, 2, 2, 3, 3}
	testing.expect_value(t, len(block.words), len(starts))
	for s, i in starts {
		testing.expect_value(t, block.words[i].start, s)
	}
}

@(test)
test_validate_layer_resets_last_per_block :: proc(t: ^testing.T) {
	w0 := [?]Word_Box{{4, 6, {}}, {1, 2, {}}}
	w1 := [?]Word_Box{{0, 1, {}}}
	blocks := [?]Text_Block{{id = 1, text = "abcdefg", words = w0[:]}, {id = 1, text = "xyz", words = w1[:]}}
	layer := Text_Layer {
		blocks = blocks[:],
	}
	removed := text_layer_validate_words(&layer)
	testing.expect_value(t, removed, 1)
	testing.expect_value(t, len(layer.blocks[0].words), 1)
	testing.expect_value(t, len(layer.blocks[1].words), 1)
}

@(test)
test_combining_marks_boundaries :: proc(t: ^testing.T) {
	// "e" + U+0301 (2 bytes) is two scalars; the mark is a valid word boundary.
	text := "éx"
	testing.expect_value(t, len(text), 4)
	testing.expect(t, is_char_boundary(text, 0))
	testing.expect(t, is_char_boundary(text, 1))
	testing.expect(t, !is_char_boundary(text, 2))
	testing.expect(t, is_char_boundary(text, 3))
	testing.expect(t, is_char_boundary(text, 4))
	testing.expect(t, !is_char_boundary(text, 5))
}

@(test)
test_invalid_utf8_rejected_at_ingestion :: proc(t: ^testing.T) {
	_, ok := text_block_init(1, "ab\xffcd", nil)
	testing.expect(t, !ok)
	_, ok = text_block_init(1, "\xe3\x81", nil) // truncated scalar
	testing.expect(t, !ok)
	_, ok = text_block_init(1, "\xed\xa0\x80", nil) // surrogate
	testing.expect(t, !ok)
	_, ok = text_block_init(1, "", nil)
	testing.expect(t, ok)
	_, ok = text_block_init(1, "plain 猫", nil)
	testing.expect(t, ok)
}

@(test)
test_source_kind_text_support :: proc(t: ^testing.T) {
	testing.expect(t, source_kind_supports_text(source_kind_pdf()))
	testing.expect(t, source_kind_supports_text(source_kind_scanned(true)))
	testing.expect(t, !source_kind_supports_text(source_kind_scanned(false)))
}

// ---------------------------------------------------------------------------
// Cancellation

@(test)
test_cancel_token_shared_cell :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	tok, res := cancel_token_create(a)
	testing.expect_value(t, res, Resource_Error.None)
	testing.expect(t, !cancel_token_is_cancelled(tok))
	clone := cancel_token_retain(tok)
	testing.expect(t, clone.cell == tok.cell)
	cancel_token_cancel(clone)
	testing.expect(t, cancel_token_is_cancelled(tok))
	testing.expect(t, cancel_token_is_cancelled(clone))
	// Releasing one owner keeps the cell alive for the other and clears the handle.
	cancel_token_release(&clone)
	testing.expect(t, clone.cell == nil)
	testing.expect(t, cancel_token_is_cancelled(tok))
	cancel_token_release(&tok)
	testing.expect(t, tok.cell == nil)
	// Releasing a cleared handle is a no-op.
	cancel_token_release(&tok)
	// A zero or released handle never traps: cancel is a no-op and it reads as not cancelled.
	cancel_token_cancel(tok)
	testing.expect(t, !cancel_token_is_cancelled(tok))
	zero: Cancel_Token
	cancel_token_cancel(zero)
	testing.expect(t, !cancel_token_is_cancelled(zero))
	cancel_token_release(&zero)
}

@(test)
test_cancel_token_allocation_failure :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	base := begin_track(&tr)
	defer end_track(t, &tr)
	fa: Fail_Alloc
	a := fail_alloc_make(&fa, base)
	arm(&fa, 1)
	tok, res := cancel_token_create(a)
	testing.expect_value(t, res, Resource_Error.Out_Of_Memory)
	testing.expect(t, tok.cell == nil)
}

// ---------------------------------------------------------------------------
// Bitmaps and render errors

@(test)
test_bitmap_sizes :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	bm, res := bitmap_init(2, 3, a)
	testing.expect_value(t, res, Resource_Error.None)
	testing.expect_value(t, len(bm.pixels), 24)
	testing.expect_value(t, bm.width, u32(2))
	testing.expect_value(t, bm.height, u32(3))
	bitmap_destroy(&bm)
	testing.expect(t, bm.pixels == nil)

	// Empty bitmaps need no allocation.
	bm, res = bitmap_init(0, 5, a)
	testing.expect_value(t, res, Resource_Error.None)
	testing.expect_value(t, len(bm.pixels), 0)
	bitmap_destroy(&bm)

	// Oversized dimensions are rejected before any allocation.
	before := tr.total_allocation_count
	_, res = bitmap_init(max(u32), max(u32), a)
	testing.expect_value(t, res, Resource_Error.Overflow)
	// Only the true overflow is asserted: (2^32-1) * 3 cells would be a legal (huge) request.
	testing.expect_value(t, tr.total_allocation_count, before)
}

@(test)
test_bitmap_allocation_failure :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	base := begin_track(&tr)
	defer end_track(t, &tr)
	fa: Fail_Alloc
	a := fail_alloc_make(&fa, base)
	arm(&fa, 1)
	bm, res := bitmap_init(4, 4, a)
	testing.expect_value(t, res, Resource_Error.Out_Of_Memory)
	testing.expect(t, bm.pixels == nil)
}

@(test)
test_render_error_message_ownership :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	msg := [?]u8{'b', 'o', 'o', 'm'}
	err, ok, res := render_error_backend(string(msg[:]), a)
	testing.expect(t, ok)
	testing.expect_value(t, res, Resource_Error.None)
	testing.expect_value(t, err.kind, Render_Error_Kind.Backend)
	// The message is an independent copy.
	msg[0] = 'X'
	testing.expect_value(t, err.message, "boom")
	render_error_destroy(&err)
	testing.expect_value(t, err.kind, Render_Error_Kind.None)

	// Invalid UTF-8 is rejected, never replaced.
	_, ok, res = render_error_backend("bad\xff", a)
	testing.expect(t, !ok)
	testing.expect_value(t, res, Resource_Error.None)

	// An empty message is valid and destroys cleanly.
	empty, eok, eres := render_error_backend("", a)
	testing.expect(t, eok)
	testing.expect_value(t, eres, Resource_Error.None)
	testing.expect_value(t, empty.kind, Render_Error_Kind.Backend)
	testing.expect_value(t, len(empty.message), 0)
	render_error_destroy(&empty)
	testing.expect_value(t, empty.kind, Render_Error_Kind.None)
}

@(test)
test_render_error_backend_allocation_failure :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	base := begin_track(&tr)
	defer end_track(t, &tr)

	fa: Fail_Alloc
	a := fail_alloc_make(&fa, base)
	arm(&fa, 1)
	err, ok, res := render_error_backend("boom", a)
	testing.expect(t, !ok)
	testing.expect_value(t, res, Resource_Error.Out_Of_Memory)
	testing.expect_value(t, err.kind, Render_Error_Kind.None)
}

// A static lease (release == nil) releases as a no-op and stays usable.
@(test)
test_static_lease_release_noop :: proc(t: ^testing.T) {
	words := [?]Word_Box{{0, 1, {0, 0, 1, 1}}}
	blocks := [?]Text_Block{{id = 1, text = "a", words = words[:]}}
	lease := Text_Layer_Lease {
		layer = Text_Layer{blocks = blocks[:]},
	}
	text_layer_lease_release(&lease)
	text_layer_lease_release(&lease)
	testing.expect(t, lease.release == nil)
	rl := Image_Region_Lease{}
	image_region_lease_release(&rl)
	image_region_lease_release(&rl)
}

Cancel_Worker :: struct {
	tok:   Cancel_Token,
	spins: int,
}

cancel_worker_proc :: proc(data: rawptr) {
	w := (^Cancel_Worker)(data)
	cancel_token_cancel(w.tok)
	w.spins = 1
	cancel_token_release(&w.tok)
}

// Retain/cancel/release across real threads: the cell is freed exactly once.
@(test)
test_cancel_token_threads :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	tok, res := cancel_token_create(a)
	testing.expect_value(t, res, Resource_Error.None)
	N :: 8
	workers: [N]Cancel_Worker
	threads: [N]^thread.Thread
	for i in 0 ..< N {
		workers[i].tok = cancel_token_retain(tok)
		threads[i] = thread.create_and_start_with_data(&workers[i], cancel_worker_proc, context)
	}
	for i in 0 ..< N {
		thread.join(threads[i])
		thread.destroy(threads[i])
		testing.expect_value(t, workers[i].spins, 1)
	}
	testing.expect(t, cancel_token_is_cancelled(tok))
	cancel_token_release(&tok)
}

// ---------------------------------------------------------------------------
// Fake sources

Fake_Page :: struct {
	meta:      Page_Meta,
	has_meta:  bool,
	layer:     Text_Layer,
	has_layer: bool,
	regions:   []Image_Region,
}

Fake :: struct {
	pages:    []Fake_Page,
	calls:    int,
	acquires: int,
	releases: int,
	renders:  int,
	// When set, fake_text_layer allocates a scratch buffer from the caller's allocator (so
	// the allocator can fail inside the source) and fake_release frees it.
	alloc_layer: bool,
	scratch:     []byte,
	scratch_a:   runtime.Allocator,
	// When non-nil, fake_release overwrites these words, invalidating the lease's buffers.
	scribble: []Word_Box,
}

fake_source_id :: proc(state: rawptr) -> u64 {
	f := (^Fake)(state)
	f.calls += 1
	return 0xABCD_0001
}

fake_page_count :: proc(state: rawptr) -> u32 {
	f := (^Fake)(state)
	f.calls += 1
	return u32(len(f.pages))
}

fake_page_meta :: proc(state: rawptr, page: u32) -> (Page_Meta, bool) {
	f := (^Fake)(state)
	f.calls += 1
	if int(page) >= len(f.pages) || !f.pages[page].has_meta {
		return {}, false
	}
	return f.pages[page].meta, true
}

fake_release :: proc(owner: rawptr) {
	f := (^Fake)(owner)
	f.releases += 1
	if f.scratch != nil {
		delete(f.scratch, f.scratch_a)
		f.scratch = nil
	}
	for i in 0 ..< len(f.scribble) {
		f.scribble[i] = Word_Box{}
	}
}

fake_text_layer :: proc(state: rawptr, page: u32, allocator: runtime.Allocator) -> (Text_Layer_Lease, bool, Resource_Error) {
	f := (^Fake)(state)
	f.calls += 1
	if int(page) >= len(f.pages) || !f.pages[page].has_layer {
		return {}, false, .None
	}
	if f.alloc_layer {
		buf, e := make([]byte, 16, allocator)
		if e != .None {
			return {}, false, resource_from_alloc(e)
		}
		f.scratch = buf
		f.scratch_a = allocator
	}
	f.acquires += 1
	return Text_Layer_Lease{layer = f.pages[page].layer, owner = f, release = fake_release}, true, .None
}

fake_image_regions :: proc(state: rawptr, page: u32, allocator: runtime.Allocator) -> (Image_Region_Lease, Resource_Error) {
	f := (^Fake)(state)
	f.calls += 1
	f.acquires += 1
	if int(page) >= len(f.pages) {
		return Image_Region_Lease{owner = f, release = fake_release}, .None
	}
	return Image_Region_Lease{regions = f.pages[page].regions, owner = f, release = fake_release}, .None
}

fake_render :: proc(state: rawptr, page, width_px, height_px: u32, cancel: ^Cancel_Token, allocator: runtime.Allocator) -> (Rgba_Bitmap, Render_Error, Resource_Error) {
	f := (^Fake)(state)
	f.calls += 1
	f.renders += 1
	if int(page) >= len(f.pages) {
		return {}, Render_Error{kind = .Page_Out_Of_Range}, .None
	}
	if cancel != nil && cancel_token_is_cancelled(cancel^) {
		return {}, Render_Error{kind = .Cancelled}, .None
	}
	if page == 1 {
		e, ok, res := render_error_backend("backend failed", allocator)
		if !ok || res != .None {
			return {}, {}, res
		}
		return {}, e, .None
	}
	bm, res := bitmap_init(width_px, height_px, allocator)
	return bm, {}, res
}

fake_table := Page_Source_Table {
	source_id     = fake_source_id,
	page_count    = fake_page_count,
	page_meta     = fake_page_meta,
	text_layer    = fake_text_layer,
	image_regions = fake_image_regions,
	render        = fake_render,
}

@(test)
test_page_source_forwarding :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	regions := [?]Image_Region{{7, {1, 2, 3, 4}}}
	words := [?]Word_Box{{0, 1, {0, 0, 5, 5}}}
	blocks := [?]Text_Block{{id = 3, text = "x", words = words[:]}}
	pages := [?]Fake_Page {
		{meta = {612, 792, source_kind_pdf()}, has_meta = true, layer = {blocks = blocks[:]}, has_layer = true, regions = regions[:]},
		{meta = {100, 50, source_kind_scanned(false)}, has_meta = true},
		{},
	}
	fake := Fake {
		pages = pages[:],
	}
	src := Page_Source {
		state = &fake,
		table = &fake_table,
	}

	testing.expect_value(t, page_source_id(src), u64(0xABCD_0001))
	testing.expect_value(t, page_source_page_count(src), u32(3))

	meta, present := page_source_page_meta(src, 0)
	testing.expect(t, present)
	testing.expect_value(t, meta.width, f32(612))
	testing.expect_value(t, meta.height, f32(792))
	testing.expect(t, source_kind_supports_text(meta.kind))
	meta, present = page_source_page_meta(src, 1)
	testing.expect(t, present)
	testing.expect(t, !source_kind_supports_text(meta.kind))
	// Missing metadata is a normal outcome, as is an out-of-range index (forwarded as is).
	_, present = page_source_page_meta(src, 2)
	testing.expect(t, !present)
	_, present = page_source_page_meta(src, 99)
	testing.expect(t, !present)

	// Text layer: present, absent; every acquisition is released exactly once.
	lease, has, res := page_source_text_layer(src, 0, a)
	testing.expect(t, has)
	testing.expect_value(t, res, Resource_Error.None)
	testing.expect_value(t, len(lease.layer.blocks), 1)
	testing.expect_value(t, lease.layer.blocks[0].id, u32(3))
	testing.expect_value(t, fake.releases, 0)
	text_layer_lease_release(&lease)
	testing.expect_value(t, fake.releases, 1)
	testing.expect(t, lease.release == nil)
	_, has, res = page_source_text_layer(src, 1, a)
	testing.expect(t, !has)
	testing.expect_value(t, res, Resource_Error.None)
	testing.expect_value(t, fake.acquires, 1)

	// Regions: nonempty, and empty (still released once).
	rl, rres := page_source_image_regions(src, 0, a)
	testing.expect_value(t, rres, Resource_Error.None)
	testing.expect_value(t, len(rl.regions), 1)
	testing.expect_value(t, rl.regions[0].id, u32(7))
	image_region_lease_release(&rl)
	rl, rres = page_source_image_regions(src, 1, a)
	testing.expect_value(t, rres, Resource_Error.None)
	testing.expect_value(t, len(rl.regions), 0)
	image_region_lease_release(&rl)
	testing.expect_value(t, fake.acquires, 3)
	testing.expect_value(t, fake.releases, 3)
}

@(test)
test_page_source_render :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)

	pages := [?]Fake_Page{{}, {}, {}}
	fake := Fake {
		pages = pages[:],
	}
	src := Page_Source {
		state = &fake,
		table = &fake_table,
	}

	bm, rerr, res := page_source_render(src, 0, 4, 2, nil, a)
	testing.expect_value(t, res, Resource_Error.None)
	testing.expect_value(t, rerr.kind, Render_Error_Kind.None)
	testing.expect_value(t, len(bm.pixels), 32)
	bitmap_destroy(&bm)

	_, rerr, res = page_source_render(src, 9, 4, 2, nil, a)
	testing.expect_value(t, rerr.kind, Render_Error_Kind.Page_Out_Of_Range)
	testing.expect_value(t, res, Resource_Error.None)

	// Backend error: the message is owned by the caller.
	_, rerr, res = page_source_render(src, 1, 4, 2, nil, a)
	testing.expect_value(t, rerr.kind, Render_Error_Kind.Backend)
	testing.expect_value(t, rerr.message, "backend failed")
	render_error_destroy(&rerr)

	// Cancellation shared across clones; the pointer to the token is only borrowed.
	tok, tres := cancel_token_create(a)
	testing.expect_value(t, tres, Resource_Error.None)
	worker := cancel_token_retain(tok)
	bm, rerr, res = page_source_render(src, 0, 4, 2, &worker, a)
	testing.expect_value(t, rerr.kind, Render_Error_Kind.None)
	bitmap_destroy(&bm)
	cancel_token_cancel(tok)
	_, rerr, res = page_source_render(src, 0, 4, 2, &worker, a)
	testing.expect_value(t, rerr.kind, Render_Error_Kind.Cancelled)
	testing.expect_value(t, fake.renders, 5)
	cancel_token_release(&worker)
	cancel_token_release(&tok)

	// Oversized dimensions surface as a resource status from the backend's allocation.
	bm, rerr, res = page_source_render(src, 0, max(u32), max(u32), nil, a)
	testing.expect_value(t, res, Resource_Error.Overflow)
	testing.expect_value(t, rerr.kind, Render_Error_Kind.None)
	testing.expect(t, bm.pixels == nil)
}
