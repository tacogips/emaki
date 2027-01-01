#+build darwin
#+test
package pdf_source

import "core:strings"
import "core:testing"
import "core:thread"
import "core:time"
import "core:sync"
import page "../page"
import fx "fixture"

FULL_CROP :: [4]int{0, 0, 300, 200}

@(test)
open_reports_identity_and_metadata :: proc(t: ^testing.T) {
	data := fx.one_line(0, FULL_CROP, false, "Lean")
	defer delete(data)
	s := open_ok(t, data)
	defer close(&s)
	view := page_source(s)
	testing.expect_value(t, page.page_source_id(view), fnv1a_64(data))
	testing.expect_value(t, page.page_source_page_count(view), u32(1))
	meta, present := page.page_source_page_meta(view, 0)
	testing.expect(t, present)
	testing.expect_value(t, meta.width, f32(300))
	testing.expect_value(t, meta.height, f32(200))
	testing.expect_value(t, meta.kind, page.source_kind_pdf())
	_, present = page.page_source_page_meta(view, 1)
	testing.expect(t, !present)
	_, present = page.page_source_page_meta(view, max(u32))
	testing.expect(t, !present)

	// One changed trailing byte changes the identity.
	other := make([]u8, len(data))
	defer delete(other)
	copy(other, data)
	other[len(other) - 1] ~= 0x01
	testing.expect(t, fnv1a_64(other) != page.page_source_id(view))
}

@(test)
open_preserves_the_supplied_digest_and_source_id :: proc(t: ^testing.T) {
	data := fx.one_line(0, FULL_CROP, false, "Lean")
	defer delete(data)
	plain := open_ok(t, data)
	defer close(&plain)
	digest := [32]u8{0 = 0x31, 1 = 0x42}
	source, err, res := open_bytes(data, content_sha = digest)
	defer close(&source)
	testing.expect_value(t, err, Open_Error.None)
	testing.expect_value(t, res, page.Resource_Error.None)
	sha, ok := content_sha(source)
	testing.expect(t, ok)
	testing.expect_value(t, sha, digest)
	testing.expect_value(t, page.page_source_id(page_source(source)), page.page_source_id(page_source(plain)))
	_, ok = content_sha(plain)
	testing.expect(t, !ok)
	_, ok = content_sha({})
	testing.expect(t, !ok)
}

@(test)
open_copies_the_caller_bytes :: proc(t: ^testing.T) {
	data := fx.two_words(0, FULL_CROP, false)
	s := open_ok(t, data)
	defer close(&s)
	// Overwrite and free before first text, scan and draw (all lazy).
	for i in 0 ..< len(data) {
		data[i] = 0xAA
	}
	delete(data)
	text, present, res := extract_page_text(s, 0)
	defer delete(text)
	testing.expect(t, present)
	testing.expect_value(t, res, page.Resource_Error.None)
	testing.expect(t, strings.contains(text, "Lean"))
	bm := render_view(t, s, 0, 300, 200)
	defer page.bitmap_destroy(&bm)
	dark := 0
	for i := 0; i < len(bm.pixels); i += 4 {
		if bm.pixels[i] < 128 {
			dark += 1
		}
	}
	testing.expect(t, dark > 0)
}

@(test)
multipage_first_last_and_one_past_end :: proc(t: ^testing.T) {
	data := fx.multi_page([]string{"Lean", "Second"}, 3)
	defer delete(data)
	s := open_ok(t, data)
	defer close(&s)
	view := page_source(s)
	testing.expect_value(t, page.page_source_page_count(view), u32(3))
	for index in 0 ..< u32(3) {
		_, present := page.page_source_page_meta(view, index)
		testing.expect(t, present)
	}
	_, present := page.page_source_page_meta(view, 3)
	testing.expect(t, !present)
	text, has, res := extract_page_text(s, 2)
	defer delete(text)
	testing.expect(t, has && res == .None)
	testing.expect(t, strings.contains(text, "Lean"))
	text2, has2, res2 := extract_page_text(s, 1)
	defer delete(text2)
	testing.expect(t, has2 && res2 == .None)
	testing.expect(t, strings.contains(text2, "Second"))
	// One past the end and the maximum index are absent, not errors.
	for index in ([]u32{3, max(u32)}) {
		text3, has3, res3 := extract_page_text(s, index)
		testing.expect(t, !has3 && len(text3) == 0 && res3 == .None)
		rects, lres := locate_text(s, index, "Lean")
		testing.expect(t, len(rects) == 0 && lres == .None)
		bm, rerr, rres := page.page_source_render(view, index, 10, 10, nil)
		testing.expect_value(t, rerr.kind, page.Render_Error_Kind.Page_Out_Of_Range)
		testing.expect_value(t, rres, page.Resource_Error.None)
		testing.expect_value(t, len(bm.pixels), 0)
	}
}

@(test)
invalid_inputs_produce_no_owner :: proc(t: ^testing.T) {
	cases := [][]u8{nil, {}, transmute([]u8)string("not a pdf at all"), transmute([]u8)string("%PDF-1.4\n%%EOF\n")}
	for data in cases {
		s, err, res := open_bytes(data)
		testing.expect(t, err == .Invalid_Document || err == .Invalid_Page_Count || err == .Backend)
		testing.expect_value(t, res, page.Resource_Error.None)
		testing.expect(t, s.state == nil)
	}
	nopages := fx.no_pages()
	defer delete(nopages)
	s, err, res := open_bytes(nopages)
	testing.expect(t, err != .None)
	testing.expect_value(t, res, page.Resource_Error.None)
	testing.expect(t, s.state == nil)
}

@(test)
page_count_policy_is_checked_before_allocation :: proc(t: ^testing.T) {
	data := fx.one_line(0, FULL_CROP, false, "Lean")
	defer delete(data)
	defer hooks = {}
	hooks.page_count = proc(actual: uint) -> uint {
		return 0
	}
	s, err, res := open_bytes(data)
	testing.expect_value(t, err, Open_Error.Invalid_Page_Count)
	testing.expect_value(t, res, page.Resource_Error.None)
	testing.expect(t, s.state == nil)
	hooks.page_count = proc(actual: uint) -> uint {
		return uint(max(u32)) + 1
	}
	s, err, res = open_bytes(data)
	testing.expect_value(t, err, Open_Error.Invalid_Page_Count)
	testing.expect(t, s.state == nil)
	// A count that passes policy but names pages the document lacks: Missing_Page, never a
	// partial owner. (The metadata is sized from the count, so keep it small.)
	hooks.page_count = proc(actual: uint) -> uint {
		return actual + 3
	}
	counting: Counting
	allocator := counting_make(&counting, 0)
	s, err, res = open_bytes(data, allocator)
	testing.expect(t, s.state == nil)
	testing.expect_value(t, err, Open_Error.Missing_Page)
	testing.expect_value(t, res, page.Resource_Error.None)
	testing.expect_value(t, counting.live, 0)
}

@(test)
page_boxes_follow_the_selection_rules :: proc(t: ^testing.T) {
	Case :: struct {
		media:    [4]int,
		crop:     [4]int,
		has_crop: bool,
		rotate:   int,
		w, h:     f32,
	}
	cases := [?]Case {
		{{0, 0, 300, 200}, {}, false, 0, 300, 200},
		{{0, 0, 300, 200}, {40, 90, 240, 170}, true, 0, 200, 80},
		{{0, 0, 300, 200}, {40, 90, 240, 170}, true, 90, 80, 200},
		{{0, 0, 300, 200}, {40, 90, 240, 170}, true, 270, 80, 200},
		{{0, 0, 300, 200}, {250, 150, 350, 250}, true, 0, 50, 50},
		{{0, 0, 300, 200}, {300, 0, 310, 200}, true, 0, 300, 200}, // touching
		{{0, 0, 300, 200}, {400, 400, 500, 500}, true, 0, 300, 200}, // disjoint
		{{-100, -50, 200, 150}, {}, false, 0, 300, 200}, // negative origin
		{{-100, -50, 200, 150}, {-150, -80, 50, 50}, true, 180, 150, 100},
		{{0, 0, 300, 200}, {}, false, -90, 200, 300}, // negative rotation
		{{0, 0, 1, 1}, {}, false, 0, 1, 1}, // tiny media
	}
	for c in cases {
		data := fx.boxes(c.media, c.crop, c.has_crop, c.rotate)
		s := open_ok(t, data)
		view := page_source(s)
		meta, present := page.page_source_page_meta(view, 0)
		testing.expect(t, present)
		testing.expect_value(t, meta.width, c.w)
		testing.expect_value(t, meta.height, c.h)
		close(&s)
		delete(data)
	}
}

@(test)
zero_and_closed_handles_are_tolerated :: proc(t: ^testing.T) {
	close(nil)
	zero: Source
	close(&zero)
	testing.expect(t, zero.state == nil)
	view := page_source(zero)
	testing.expect(t, view.state == nil && view.table == nil)
	text, present, res := extract_page_text(zero, 0)
	testing.expect(t, text == "" && !present && res == .None)
	text, present, res = extract_region_text(zero, 0, NORM_FULL)
	testing.expect(t, text == "" && !present && res == .None)
	rects, lres := locate_text(zero, 0, "a")
	testing.expect(t, rects == nil && lres == .None)

	data := fx.one_line(0, FULL_CROP, false, "Lean")
	defer delete(data)
	s := open_ok(t, data)
	close(&s)
	testing.expect(t, s.state == nil)
	close(&s) // double close
}

@(test)
leases_are_independent_and_outlive_close :: proc(t: ^testing.T) {
	data := fx.two_words(0, FULL_CROP, false)
	defer delete(data)
	s := open_ok(t, data)
	view := page_source(s)
	first, present1, res1 := page.page_source_text_layer(view, 0)
	testing.expect(t, present1 && res1 == .None)
	second, present2, res2 := page.page_source_text_layer(view, 0)
	testing.expect(t, present2 && res2 == .None)
	imgs, ires := page.page_source_image_regions(view, 0)
	testing.expect_value(t, ires, page.Resource_Error.None)
	testing.expect(t, raw_data(first.layer.blocks) != raw_data(second.layer.blocks))
	text := strings.clone(first.layer.blocks[0].text)
	defer delete(text)
	close(&s)

	// Reopen the same bytes: the old leases do not retarget.
	s2 := open_ok(t, data)
	defer close(&s2)
	testing.expect(t, len(first.layer.blocks) > 0)
	testing.expect_value(t, first.layer.blocks[0].text, text)
	testing.expect_value(t, second.layer.blocks[0].text, text)
	// Release out of order; imgs is empty and still released.
	page.text_layer_lease_release(&second)
	page.image_region_lease_release(&imgs)
	testing.expect_value(t, first.layer.blocks[0].text, text)
	page.text_layer_lease_release(&first)
}

Worker :: struct {
	source: Source,
	index:  u32,
	rounds: int,
	ok:     bool,
}

worker_main :: proc(w: ^Worker) {
	w.ok = true
	view := page_source(w.source)
	for _ in 0 ..< w.rounds {
		bm, rerr, rres := page.page_source_render(view, w.index, 150, 100, nil)
		if rerr.kind != .None || rres != .None || len(bm.pixels) != 150 * 100 * 4 {
			w.ok = false
		}
		page.bitmap_destroy(&bm)
		layer, present, lres := page.page_source_text_layer(view, w.index)
		if lres != .None || !present || len(layer.layer.blocks) == 0 {
			w.ok = false
		}
		page.text_layer_lease_release(&layer)
		regions, ires := page.page_source_image_regions(view, w.index)
		if ires != .None {
			w.ok = false
		}
		page.image_region_lease_release(&regions)
		rects, loc := locate_text(w.source, w.index, "lean")
		if loc != .None || len(rects) == 0 {
			w.ok = false
		}
		delete(rects)
	}
}

Reader_Event :: enum {
	Start,
	Join,
	Close,
}

Reader_Step :: struct {
	event: Reader_Event,
	index: int,
}

Reader_Log :: struct {
	steps: [12]Reader_Step,
	count: int,
}

reader_note :: proc(log: ^Reader_Log, event: Reader_Event, index := 0) {
	log.steps[log.count] = {event, index}
	log.count += 1
}

// Runs four readers over one source. False: a start was refused (deny refuses that one in a
// test) and no later one was tried. Every started reader is joined before this returns, so the
// caller may close the source.
read_concurrently :: proc(s: Source, workers: ^[4]Worker, log: ^Reader_Log, deny := 0) -> bool {
	// lifetime: the caller owns workers and the source; each thread is joined below.
	threads: [4]^thread.Thread
	all := true
	for i in 0 ..< len(workers) {
		workers[i] = Worker{source = s, index = 0, rounds = 3}
		th: ^thread.Thread
		if deny != i + 1 {
			// lifetime: the worker is the caller's; it outlives the join below.
			th = thread.create_and_start_with_poly_data(&workers[i], worker_main)
		}
		if th == nil {
			all = false
			break
		}
		threads[i] = th
		reader_note(log, .Start, i)
	}
	for th, i in threads {
		if th != nil {
			thread.destroy(th)
			reader_note(log, .Join, i)
		}
	}
	return all
}

@(test)
concurrent_calls_share_one_source :: proc(t: ^testing.T) {
	data := fx.two_words(0, FULL_CROP, false)
	defer delete(data)
	// Each start refused in turn: the readers that started are joined, then the source closes.
	for deny in 1 ..= 4 {
		s := open_ok(t, data)
		workers: [4]Worker
		log: Reader_Log
		testing.expect(t, !read_concurrently(s, &workers, &log, deny))
		close(&s)
		reader_note(&log, .Close)
		want: Reader_Log
		for i in 0 ..< deny - 1 {reader_note(&want, .Start, i)}
		for i in 0 ..< deny - 1 {reader_note(&want, .Join, i)}
		reader_note(&want, .Close)
		testing.expectf(t, log == want, "start %d: %v", deny, log.steps[:log.count])
		for w, i in workers[:deny - 1] {
			testing.expectf(t, w.ok, "start %d: reader %d", deny, i)
		}
	}

	s := open_ok(t, data)
	defer close(&s)
	workers: [4]Worker
	log: Reader_Log
	// Join every user before close (the deferred close runs after this).
	if !testing.expect(t, read_concurrently(s, &workers, &log), "a reader thread did not start") {return}
	testing.expect_value(t, log.count, 8)
	for w in workers {
		testing.expect(t, w.ok)
	}
}

@(test)
allocation_failures_leave_no_partial_owner :: proc(t: ^testing.T) {
	data := fx.two_words(0, FULL_CROP, false)
	defer delete(data)

	// open_bytes: refuse each allocation in turn.
	opened := false
	for fail_at in 1 ..= 12 {
		counting: Counting
		allocator := counting_make(&counting, fail_at)
		s, err, res := open_bytes(data, allocator)
		if res != .None {
			testing.expect_value(t, res, page.Resource_Error.Out_Of_Memory)
			testing.expect_value(t, err, Open_Error.None)
			testing.expect(t, s.state == nil)
		} else {
			testing.expect_value(t, err, Open_Error.None)
			close(&s)
			opened = true
		}
		testing.expect_value(t, counting.live, 0)
		if opened {
			break
		}
	}
	testing.expect(t, opened)

	s := open_ok(t, data)
	defer close(&s)
	view := page_source(s)

	for fail_at in 1 ..= 40 {
		counting: Counting
		allocator := counting_make(&counting, fail_at)
		layer, present, res := page.page_source_text_layer(view, 0, allocator)
		expect_sweep_class(t, res, counting, fail_at)
		if res != .None {
			testing.expect(t, !present && layer.owner == nil && len(layer.layer.blocks) == 0)
		} else {
			page.text_layer_lease_release(&layer)
		}
		testing.expect_value(t, counting.live, 0)
		if res == .None {
			break
		}
	}
	for fail_at in 1 ..= 12 {
		counting: Counting
		allocator := counting_make(&counting, fail_at)
		text, present, res := extract_page_text(s, 0, allocator)
		expect_sweep_class(t, res, counting, fail_at)
		if res != .None {
			testing.expect(t, !present && len(text) == 0)
		} else {
			delete(text, allocator)
		}
		testing.expect_value(t, counting.live, 0)
		if res == .None {
			break
		}
	}
	for fail_at in 1 ..= 12 {
		counting: Counting
		allocator := counting_make(&counting, fail_at)
		text, present, res := extract_region_text(s, 0, NORM_FULL, allocator)
		expect_sweep_class(t, res, counting, fail_at)
		if res != .None {
			testing.expect(t, !present && len(text) == 0)
		} else {
			delete(text, allocator)
		}
		testing.expect_value(t, counting.live, 0)
		if res == .None {
			break
		}
	}
	for fail_at in 1 ..= 20 {
		counting: Counting
		allocator := counting_make(&counting, fail_at)
		rects, res := locate_text(s, 0, "lean", allocator)
		expect_sweep_class(t, res, counting, fail_at)
		if res != .None {
			testing.expect(t, len(rects) == 0)
		} else {
			delete(rects, allocator)
		}
		testing.expect_value(t, counting.live, 0)
		if res == .None {
			break
		}
	}
	for fail_at in 1 ..= 6 {
		counting: Counting
		allocator := counting_make(&counting, fail_at)
		bm, rerr, res := page.page_source_render(view, 0, 30, 20, nil, allocator)
		if res != .None {
			testing.expect_value(t, rerr.kind, page.Render_Error_Kind.None)
			testing.expect_value(t, len(bm.pixels), 0)
		} else {
			page.bitmap_destroy(&bm)
		}
		testing.expect_value(t, counting.live, 0)
		if res == .None {
			break
		}
	}
	// A later call on the same source still works.
	text, present, res := extract_page_text(s, 0)
	defer delete(text)
	testing.expect(t, present && res == .None)
}

@(test)
framework_refusals_are_cached_and_reported :: proc(t: ^testing.T) {
	data := fx.two_words(0, FULL_CROP, false)
	defer delete(data)
	defer hooks = {}

	s := open_ok(t, data)
	defer close(&s)
	hooks.fail_kit_create = true
	text, present, res := extract_page_text(s, 0)
	testing.expect(t, !present && len(text) == 0 && res == .None)
	hooks = {}
	// PDFKit rejection is cached as unavailable for the life of the source.
	text, present, res = extract_page_text(s, 0)
	testing.expect(t, !present && len(text) == 0 && res == .None)
	view := page_source(s)
	layer, has, lres := page.page_source_text_layer(view, 0)
	testing.expect(t, !has && lres == .None)
	page.text_layer_lease_release(&layer)
	rects, loc := locate_text(s, 0, "Lean")
	testing.expect(t, len(rects) == 0 && loc == .None)

	// A fresh source is unaffected.
	s2 := open_ok(t, data)
	defer close(&s2)
	text2, present2, res2 := extract_page_text(s2, 0)
	defer delete(text2)
	testing.expect(t, present2 && res2 == .None)

	// Missing sRGB space or bitmap context is a Backend render error with a diagnostic.
	hooks.fail_srgb = true
	bm, rerr, rres := page.page_source_render(view, 0, 30, 20, nil)
	testing.expect_value(t, rerr.kind, page.Render_Error_Kind.Backend)
	testing.expect(t, len(rerr.message) > 0)
	testing.expect_value(t, rres, page.Resource_Error.None)
	testing.expect_value(t, len(bm.pixels), 0)
	page.render_error_destroy(&rerr)
	hooks = {}
	hooks.fail_context = true
	_, rerr2, rres2 := page.page_source_render(view, 0, 30, 20, nil)
	testing.expect_value(t, rerr2.kind, page.Render_Error_Kind.Backend)
	testing.expect_value(t, rres2, page.Resource_Error.None)
	page.render_error_destroy(&rerr2)
	hooks = {}
	// A refused diagnostic allocation is a resource failure that clears the domain error.
	hooks.fail_srgb = true
	for fail_at in 1 ..= 3 {
		counting: Counting
		allocator := counting_make(&counting, fail_at)
		_, rerr3, rres3 := page.page_source_render(view, 0, 30, 20, nil, allocator)
		if rres3 != .None {
			testing.expect_value(t, rerr3.kind, page.Render_Error_Kind.None)
			testing.expect_value(t, rres3, page.Resource_Error.Out_Of_Memory)
		} else {
			page.render_error_destroy(&rerr3)
		}
		testing.expect_value(t, counting.live, 0)
	}
	hooks = {}
	// And the source still renders afterwards.
	bm2 := render_view(t, s, 0, 30, 20)
	page.bitmap_destroy(&bm2)
}

@(test)
cancellation_while_waiting_for_the_cg_lock :: proc(t: ^testing.T) {
	data := fx.shapes(0, FULL_CROP, false)
	defer delete(data)
	s := open_ok(t, data)
	defer close(&s)
	token, tres := page.cancel_token_create()
	testing.expect_value(t, tres, page.Resource_Error.None)
	defer page.cancel_token_release(&token)

	Job :: struct {
		ready: sync.Wait_Group,
		source: Source,
		token:  page.Cancel_Token,
		kind:   page.Render_Error_Kind,
		pixels: int,
	}
	job := Job {
		source = s,
		token  = token,
	}
	st := state_of(s.state)
	// Hold the CG lock so the worker must wait for it.
	lock_cg(st)
	sync.wait_group_add(&job.ready, 1)
	th := thread.create(proc(self: ^thread.Thread) {
			j := cast(^Job)self.data
			hooks.before_lock = &j.ready
			defer hooks.before_lock = nil
			cancel := j.token
			bm, rerr, _ := page.page_source_render(page_source(j.source), 0, 300, 200, &cancel)
			j.kind = rerr.kind
			j.pixels = len(bm.pixels)
			page.bitmap_destroy(&bm)
		})
	th.data = &job
	thread.start(th)
	testing.expect(t, sync.wait_group_wait_with_timeout(&job.ready, 5 * time.Second), "worker reached the draw lock")
	page.cancel_token_cancel(token)
	unlock_cg(st)
	thread.join(th)
	thread.destroy(th)
	testing.expect_value(t, job.kind, page.Render_Error_Kind.Cancelled)
	testing.expect_value(t, job.pixels, 0)

	// Cancellation is monotone: the same token stays cancelled.
	testing.expect(t, page.cancel_token_is_cancelled(token))
	_, rerr, _ := page.page_source_render(page_source(s), 0, 300, 200, &token)
	testing.expect_value(t, rerr.kind, page.Render_Error_Kind.Cancelled)
}

@(thread_local)
hook_token: page.Cancel_Token

cancel_from_hook :: proc() {
	page.cancel_token_cancel(hook_token)
}

@(test)
cancellation_after_drawing_discards_pixels :: proc(t: ^testing.T) {
	data := fx.shapes(0, FULL_CROP, false)
	defer delete(data)
	s := open_ok(t, data)
	defer close(&s)
	token, tres := page.cancel_token_create()
	testing.expect_value(t, tres, page.Resource_Error.None)
	defer page.cancel_token_release(&token)
	hook_token = token
	defer hooks = {}
	hooks.after_draw = cancel_from_hook
	counting: Counting
	allocator := counting_make(&counting, 0)
	bm, rerr, res := page.page_source_render(page_source(s), 0, 300, 200, &token, allocator)
	testing.expect_value(t, rerr.kind, page.Render_Error_Kind.Cancelled)
	testing.expect_value(t, res, page.Resource_Error.None)
	testing.expect_value(t, len(bm.pixels), 0)
	testing.expect_value(t, counting.live, 0)
}

@(test)
unusable_media_box_cannot_produce_a_raster :: proc(t: ^testing.T) {
	data := fx.boxes({0,0,0,0}, FULL_CROP, false, 0)
	defer delete(data)
	s := open_ok(t, data)
	defer close(&s)
	view := page_source(s)
	meta, present := page.page_source_page_meta(view, 0)
	testing.expect(t, present && meta.width == 0 && meta.height == 0)
	bm, e, res := page.page_source_render(view, 0, 16, 16, nil)
	defer page.bitmap_destroy(&bm)
	defer page.render_error_destroy(&e)
	testing.expect(t, res == .None && e.kind == .Backend && len(bm.pixels) == 0)
}
