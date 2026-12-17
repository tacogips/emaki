#+test
#+build darwin
package catalog_view

// Native tests of the view against the real cache worker, the real registry and real readers.
// The cache is headless (device nil): bitmaps stay on the CPU and frames are headless tickets.
// GPU pixel evidence is NOT produced here (see tests/catalog-view/tests.md).

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:sync"
import "core:testing"
import "core:time"
import grid "../page_catalog"
import page "../page"
import pc "../pdf_cache"
import rd "../pdf_reader"

FIX_ID :: u64(0xCA7A)

Fixture :: struct {
	probe: ^Work_Probe,
	patches: bool, // opaque asymmetric test image for hardware readback
	all_meta: bool, // pressure fixtures need every thumbnail to be renderable
	allow_through: int, // atomic upper bound on render ordinals allowed through the gate
	allow_first: bool, // release just the first job while the replacement waits
	late_bitmap: bool, // immutable after the first request
	landscape: bool, // when set, every page reports a 2:1 landscape aspect
	fail_text: bool, // atomic: text_layer returns a resource failure
	fail_regions: bool, // atomic: image_regions returns a resource failure
	has_text:  bool, // text_layer returns a one-block full-page layer
	has_regions: bool, // image_regions returns one inner region
	returned: int, // atomic count of completed bitmaps
	count:     u32,
	gate:      bool, // atomic: closed gate blocks every render until cancelled
	renders:   int, // atomic
	metas:     int, // atomic: page_meta calls
	text_acq:  int,
	text_rel:  int,
	reg_acq:   int,
	reg_rel:   int,
	words:     [1]page.Word_Box,
	blocks:    [1]page.Text_Block,
	regions:   [1]page.Image_Region,
}

fix_id :: proc(state: rawptr) -> u64 {
	return FIX_ID
}

fix_count :: proc(state: rawptr) -> u32 {
	return (^Fixture)(state).count
}

fix_meta :: proc(state: rawptr, pg: u32) -> (page.Page_Meta, bool) {
	f := (^Fixture)(state)
	if f.probe != nil {record_page(f.probe, pg, false)}
	intrinsics.atomic_add(&f.metas, 1)
	if pg >= f.count {
		return {}, false
	}
	if !f.all_meta && pg % 5 == 3 {
		return {}, false // absent metadata: the view falls back to 0.75
	}
	if f.landscape {
		return page.Page_Meta{width = 800, height = 400, kind = page.source_kind_pdf()}, true
	}
	return page.Page_Meta{width = 600, height = 800, kind = page.source_kind_pdf()}, true
}

fix_release_text :: proc(owner: rawptr) {
	intrinsics.atomic_add(&(^Fixture)(owner).text_rel, 1)
}

fix_release_regions :: proc(owner: rawptr) {
	intrinsics.atomic_add(&(^Fixture)(owner).reg_rel, 1)
}

fix_text :: proc(state: rawptr, pg: u32, allocator: runtime.Allocator) -> (page.Text_Layer_Lease, bool, page.Resource_Error) {
	f := (^Fixture)(state)
	if intrinsics.atomic_load(&f.fail_text) {
		return {}, false, .Out_Of_Memory
	}
	if !f.has_text {
		return {}, false, .None
	}
	intrinsics.atomic_add(&f.text_acq, 1)
	f.words[0] = page.Word_Box{start = 0, end = 5, rect = page.Norm_Rect{0, 0, u16(page.NORM_SCALE), u16(page.NORM_SCALE)}}
	f.blocks[0] = page.Text_Block{id = 1, text = "Alpha beta.", words = f.words[:]}
	return page.Text_Layer_Lease{layer = page.Text_Layer{blocks = f.blocks[:]}, owner = f, release = fix_release_text}, true, .None
}

fix_regions :: proc(state: rawptr, pg: u32, allocator: runtime.Allocator) -> (page.Image_Region_Lease, page.Resource_Error) {
	f := (^Fixture)(state)
	if intrinsics.atomic_load(&f.fail_regions) {
		return {}, .Out_Of_Memory
	}
	intrinsics.atomic_add(&f.reg_acq, 1)
	lease := page.Image_Region_Lease{owner = f, release = fix_release_regions}
	if f.has_regions {
		f.regions[0] = page.Image_Region{id = 7, rect = page.Norm_Rect{2500, 2500, 7500, 7500}}
		lease.regions = f.regions[:]
	}
	return lease, .None
}

fix_render :: proc(state: rawptr, pg, w, h: u32, cancel: ^page.Cancel_Token, allocator: runtime.Allocator) -> (page.Rgba_Bitmap, page.Render_Error, page.Resource_Error) {
	f := (^Fixture)(state)
	if f.probe != nil {record_page(f.probe, pg, true)}
	intrinsics.atomic_add(&f.renders, 1)
	ordinal := intrinsics.atomic_load(&f.renders) // one render worker
	for intrinsics.atomic_load(&f.gate) {
		if ordinal <= intrinsics.atomic_load(&f.allow_through) || (ordinal == 1 && intrinsics.atomic_load(&f.allow_first)) {
			break
		}
		if !f.late_bitmap && cancel != nil && page.cancel_token_is_cancelled(cancel^) {
			return {}, page.Render_Error{kind = .Cancelled}, .None
		}
		time.sleep(200 * time.Microsecond)
	}
	bm, res := page.bitmap_init(w, h, allocator)
	if res != .None {
		return {}, {}, res
	}
	if f.patches {
		for y in 0 ..< int(h) {
			for x in 0 ..< int(w) {
				i := (y * int(w) + x) * 4
				bm.pixels[i + 0] = 32 if x < int(w)/3 else 96
				bm.pixels[i + 1] = 192 if y < int(h)/3 else 64
				bm.pixels[i + 2] = u8(120 + pg % 64)
				bm.pixels[i + 3] = 255
			}
		}
	} else {
		for i in 0 ..< len(bm.pixels) {
			bm.pixels[i] = u8(0x80 + pg % 64)
		}
	}
	if f.late_bitmap {
		bm.pixels[0] = u8(ordinal)
	}
	intrinsics.atomic_add(&f.returned, 1)
	return bm, {}, .None
}

fix_table := page.Page_Source_Table {
	source_id     = fix_id,
	page_count    = fix_count,
	page_meta     = fix_meta,
	text_layer    = fix_text,
	image_regions = fix_regions,
	render        = fix_render,
}

Env :: struct {
	deny_cache_alloc: bool, // atomic; frees always pass through
	tr:    mem.Tracking_Allocator,
	alloc: mem.Allocator,
	view_fa: Fail_Alloc,
	reg_fa:  Fail_Alloc,
	cache_fa: Fail_Alloc,
	view_alloc:  mem.Allocator, // view owner allocator (injectable, rollback_test)
	reg_alloc:   mem.Allocator, // registry allocator (injectable)
	cache_alloc: mem.Allocator, // cache allocator (injectable)
	cache: pc.Page_Bitmap_Cache,
	reg:   rd.Registry,
	fx:    Fixture,
	ok:    bool,
}

cache_allocator :: proc(
	data: rawptr, mode: mem.Allocator_Mode, size, alignment: int,
	old_memory: rawptr, old_size: int, loc := #caller_location,
) -> ([]byte, mem.Allocator_Error) {
	e := (^Env)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if intrinsics.atomic_load(&e.deny_cache_alloc) {
			return nil, .Out_Of_Memory
		}
	}
	return e.alloc.procedure(e.alloc.data, mode, size, alignment, old_memory, old_size, loc)
}

env_init :: proc(t: ^testing.T, e: ^Env, count: u32, inject_cache := false, max_bytes: u64 = 256 * 1024 * 1024, max_entries: int = 256) -> bool {
	e^ = {}
	mem.tracking_allocator_init(&e.tr, context.allocator)
	e.alloc = mem.tracking_allocator(&e.tr)
	e.fx.count = count
	cache_alloc := e.alloc
	if inject_cache {
		cache_alloc = mem.Allocator{procedure = cache_allocator, data = e}
	}
	if res := pc.cache_init(&e.cache, pc.Cache_Config{max_entries = max_entries, max_bytes = max_bytes}, nil, cache_alloc); !testing.expectf(t, res == .None, "cache_init %v", res) {
		return false
	}
	if err := rd.registry_init(&e.reg, &e.cache, {}, e.alloc); !testing.expectf(t, err == .None, "registry_init %v", err) {
		pc.cache_shutdown(&e.cache)
		return false
	}
	e.ok = true
	return true
}

env_source :: proc(e: ^Env) -> page.Page_Source {
	return page.Page_Source{state = &e.fx, table = &fix_table}
}

env_destroy :: proc(t: ^testing.T, e: ^Env) {
	intrinsics.atomic_store(&e.fx.gate, false)
	if e.ok {
		pc.cache_shutdown(&e.cache)
		subs, inflight, live := rd.registry_pending(&e.reg)
		testing.expectf(t, subs == 0, "%d live subscriptions at teardown", subs)
		testing.expectf(t, inflight == 0, "%d submitted tickets at teardown", inflight)
		testing.expectf(t, live == 0, "%d live tickets at teardown", live)
		testing.expectf(t, e.reg.live_leases == 0, "%d live leases at teardown", e.reg.live_leases)
		testing.expectf(t, rd.registry_frames(&e.reg) == 0, "%d live frame ids at teardown", rd.registry_frames(&e.reg))
		rd.registry_destroy(&e.reg)
	}
	testing.expectf(t, e.fx.text_acq == e.fx.text_rel, "text leases acquired %d released %d", e.fx.text_acq, e.fx.text_rel)
	testing.expectf(t, e.fx.reg_acq == e.fx.reg_rel, "region leases acquired %d released %d", e.fx.reg_acq, e.fx.reg_rel)
	testing.expectf(t, len(e.tr.allocation_map) == 0, "%d leaked allocations", len(e.tr.allocation_map))
	testing.expectf(t, len(e.tr.bad_free_array) == 0, "%d bad frees", len(e.tr.bad_free_array))
	mem.tracking_allocator_destroy(&e.tr)
}

settle :: proc(t: ^testing.T, e: ^Env) -> bool {
	start := time.tick_now()
	for {
		_, res := rd.registry_poll(&e.reg)
		if !testing.expectf(t, res == .None, "registry_poll %v", res) {
			return false
		}
		if pc.job_count(pc.cache_core(&e.cache)) == 0 {
			return true
		}
		if time.duration_seconds(time.tick_since(start)) > 10 {
			testing.expect(t, false, "settle: worker did not finish")
			return false
		}
		time.sleep(500 * time.Microsecond)
	}
}

PANE :: Bounds{0, 0, 248, 200}

target_params :: proc() -> rd.Frame_Params {
	return rd.Frame_Params{logical = {248, 200}, pixels = {248, 200}, clip = {0, 0, 248, 200}}
}

// The design example: card 120, width 248, height 200, range [7, 12).
open_example :: proc(t: ^testing.T, e: ^Env, o: ^Owner) -> (Handle, bool) {
	h, err := init(o, &e.reg, env_source(e), DEFAULT_LIMITS, e.alloc)
	if !testing.expectf(t, err == .None, "init %v", err) {
		return {}, false
	}
	ok := testing.expect_value(t, set_card_size(h, 120), Error.None)
	ok = testing.expect_value(t, set_viewport(h, PANE, target_params()), Error.None) && ok
	ok = testing.expect_value(t, set_range(h, grid.Page_Range{7, 12}), Error.None) && ok
	return h, ok
}

@(test)
test_empty_document_prepares_without_metadata_or_jobs :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 0) {return}
	defer env_destroy(t, &env)
	o: Owner
	h, err := init(&o, &env.reg, env_source(&env), DEFAULT_LIMITS, env.alloc)
	if !testing.expect_value(t, err, Error.None) {return}
	defer close(h)
	if !testing.expect_value(t, set_viewport(h, PANE, target_params()), Error.None) {return}
	s, serr := snapshot(h)
	if !testing.expect_value(t, serr, Error.None) {return}
	testing.expect(t, !s.has_focus, "empty document has no focus")
	testing.expect_value(t, len(s.cells), 0)
	frame, perr := prepare(h, nil)
	if !testing.expect_value(t, perr, Error.None) {return}
	testing.expect(t, rd.frame_abort(frame), "empty frame can be aborted")
	testing.expect_value(t, intrinsics.atomic_load(&env.fx.metas), 0)
	testing.expect_value(t, intrinsics.atomic_load(&env.fx.renders), 0)
	testing.expect_value(t, pc.job_count(pc.cache_core(&env.cache)), 0)
}

@(test)
test_handle_generations :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {
		return
	}
	defer env_destroy(t, &env)
	o: Owner
	h1, err := init(&o, &env.reg, env_source(&env), DEFAULT_LIMITS, env.alloc)
	testing.expect_value(t, err, Error.None)
	_, err = init(&o, &env.reg, env_source(&env), DEFAULT_LIMITS, env.alloc)
	testing.expect_value(t, err, Error.Bad_Input) // live: close first
	h2, rerr := replace(h1, env_source(&env))
	testing.expect_value(t, rerr, Error.None)
	testing.expect(t, h2.generation > h1.generation, "replace issues a new generation even for equal content")
	_, serr := snapshot(h1)
	testing.expect_value(t, serr, Error.Stale)
	testing.expect(t, !close(h1), "the stale handle cannot close")
	testing.expect(t, close(h2), "the live handle closes once")
	testing.expect(t, !close(h2), "a second close fails")
	h3, ierr := init(&o, &env.reg, env_source(&env), DEFAULT_LIMITS, env.alloc)
	testing.expect_value(t, ierr, Error.None)
	testing.expect(t, h3.generation > h2.generation, "generations are never reused")
	_, serr = snapshot(h2)
	testing.expect_value(t, serr, Error.Stale)
	testing.expect(t, close(h3), "close")
	subs, _, _ := rd.registry_pending(&env.reg)
	testing.expect_value(t, subs, 0)
}

@(test)
test_arrow_reveal_matches_the_design_example :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {
		return
	}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {
		return
	}
	defer close(h)
	s, _ := snapshot(h)
	testing.expect_value(t, s.focus, 7)
	testing.expect_value(t, s.max_scroll, 304)
	step :: proc(t: ^testing.T, h: Handle, k: Key, focus: u32, scroll: f64) {
		r := key(h, k, true)
		testing.expect_value(t, r.err, Error.None)
		testing.expect(t, r.consumed, "an arrow is consumed")
		s, _ := snapshot(h)
		testing.expectf(t, s.focus == focus && s.scroll == scroll, "%v: focus %d scroll %v, want %d %v", k, s.focus, s.scroll, focus, scroll)
	}
	step(t, h, .Right, 8, 0)
	step(t, h, .Down, 10, 136)
	step(t, h, .Down, 11, 304)
	step(t, h, .Right, 11, 304)
	step(t, h, .Up, 9, 168)
	// Unfocused and unmapped keys bubble untouched.
	r := key(h, .Left, false)
	testing.expect(t, !r.consumed, "unfocused arrow bubbles")
	r = key(h, .Other, true)
	testing.expect(t, !r.consumed, "unmapped key bubbles")
	// Invalid enum values are rejected only for input eligible for this view.
	r = key(h, Key(255), true)
	testing.expect_value(t, r.err, Error.Bad_Input)
	testing.expect(t, !r.consumed, "invalid focused key is not consumed")
	r = key(h, Key(255), false)
	testing.expect_value(t, r.err, Error.None)
	testing.expect(t, !r.consumed, "unfocused invalid key bubbles")
	s, _ = snapshot(h)
	testing.expect_value(t, s.focus, 9)
}

@(test)
test_wheel_bubbles_at_both_ends :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {
		return
	}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {
		return
	}
	defer close(h)
	in_pane := grid.Point{50, 50}
	r := wheel(h, in_pane, 40, .Pixels, true) // up at the top
	testing.expect(t, !r.consumed, "up at the top bubbles")
	r = wheel(h, in_pane, -40, .Pixels, true)
	testing.expect(t, r.consumed, "down at the top is consumed")
	s, _ := snapshot(h)
	testing.expect_value(t, s.scroll, 40)
	r = wheel(h, in_pane, -2, .Lines, true) // 2 lines = 80 points
	testing.expect(t, r.consumed, "lines are consumed")
	s, _ = snapshot(h)
	testing.expect_value(t, s.scroll, 120)
	r = wheel(h, in_pane, -1000, .Pixels, true)
	s, _ = snapshot(h)
	testing.expect_value(t, s.scroll, 304)
	r = wheel(h, in_pane, -40, .Pixels, true)
	testing.expect(t, !r.consumed, "down at the bottom bubbles")
	r = wheel(h, in_pane, 0, .Pixels, true)
	testing.expect(t, !r.consumed, "a zero delta bubbles")
	r = wheel(h, in_pane, 40, .Pixels, false)
	testing.expect(t, !r.consumed, "not hovered bubbles")
	r = wheel(h, grid.Point{500, 500}, 40, .Pixels, true)
	testing.expect(t, !r.consumed, "outside the clip bubbles")
	can, _ := can_scroll(h, .Up)
	testing.expect(t, can, "can scroll up from the bottom")
	can, _ = can_scroll(h, .Down)
	testing.expect(t, !can, "cannot scroll down from the bottom")
}

@(test)
test_pointer_activate_and_enter :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {
		return
	}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {
		return
	}
	defer close(h)
	down := pointer_down(h, grid.Point{140, 10}) // page 8, right column
	testing.expect(t, down.capture.serial != 0 && down.request_focus && down.consumed, "press on a page captures and requests focus")
	s, _ := snapshot(h)
	testing.expect_value(t, s.focus, 8)
	up := pointer_up(h, down.capture, grid.Point{140, 10})
	testing.expect_value(t, up.event.kind, Event_Kind.Page_Activated)
	testing.expect_value(t, up.event.page, 8)
	testing.expect(t, up.release_capture, "release is always instructed")
	// The same capture cannot activate twice.
	up2 := pointer_up(h, down.capture, grid.Point{140, 10})
	testing.expect_value(t, up2.event.kind, Event_Kind.None)
	// A release outside the page never activates.
	down = pointer_down(h, grid.Point{10, 10})
	up = pointer_up(h, down.capture, grid.Point{240, 190})
	testing.expect_value(t, up.event.kind, Event_Kind.None)
	// Enter activates the focused page once.
	r := key(h, .Enter, true)
	testing.expect_value(t, r.event.kind, Event_Kind.Page_Activated)
	testing.expect_value(t, r.event.page, 7)
	// Escape cancels a press.
	down = pointer_down(h, grid.Point{10, 10})
	r = key(h, .Escape, true)
	testing.expect(t, r.release_capture, "escape releases the capture")
	up = pointer_up(h, down.capture, grid.Point{10, 10})
	testing.expect_value(t, up.event.kind, Event_Kind.None)
}

@(test)
test_select_lasso_and_extract_once :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {
		return
	}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {
		return
	}
	defer close(h)
	testing.expect_value(t, set_mode(h, .Select), Error.None)
	down := pointer_down(h, grid.Point{10, 10})
	testing.expect(t, down.capture.serial != 0, "select press captures")
	mv := pointer_move(h, down.capture, grid.Point{60, 80})
	testing.expect(t, mv.invalidate, "a select move invalidates")
	up := pointer_up(h, down.capture, grid.Point{60, 80})
	testing.expect_value(t, up.event.kind, Event_Kind.Lasso_Done)
	testing.expect_value(t, up.event.page, 7)
	testing.expect_value(t, len(up.event.points), 3)
	sel, found, err := extract(h, up.event, env.alloc)
	testing.expect_value(t, err, Error.None)
	if found {
		page.selection_destroy(&sel)
	}
	_, _, err = extract(h, up.event, env.alloc)
	testing.expect_value(t, err, Error.Stale) // the record is consumed once
	testing.expect_value(t, env.fx.reg_acq, 1)
	testing.expect_value(t, env.fx.reg_rel, 1)
}

@(test)
test_hidden_view_is_inert_and_requests_nothing :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {
		return
	}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {
		return
	}
	defer close(h)
	testing.expect_value(t, set_visible(h, false), Error.None)
	r := wheel(h, grid.Point{50, 50}, -40, .Pixels, true)
	testing.expect(t, !r.consumed, "hidden wheel bubbles")
	r = pointer_down(h, grid.Point{10, 10})
	testing.expect(t, r.capture.serial == 0 && !r.consumed, "hidden press is inert")
	r = key(h, .Down, true)
	testing.expect(t, !r.consumed, "hidden key bubbles")
	id, err := prepare(h, nil)
	testing.expect_value(t, err, Error.None)
	s, _ := snapshot(h)
	testing.expect_value(t, len(s.wanted), 0)
	testing.expect_value(t, pc.job_count(pc.cache_core(&env.cache)), 0)
	testing.expect_value(t, intrinsics.atomic_load(&env.fx.renders), 0)
	testing.expect(t, rd.frame_abort(id), "an empty frame aborts")
}

@(test)
test_prepare_requests_only_the_window_and_budgets_frames :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 1_000_000) {
		return
	}
	defer env_destroy(t, &env)
	o: Owner
	h, err := init(&o, &env.reg, env_source(&env), DEFAULT_LIMITS, env.alloc)
	testing.expect_value(t, err, Error.None)
	defer close(h)
	testing.expect_value(t, set_card_size(h, 120), Error.None)
	testing.expect_value(t, set_viewport(h, PANE, target_params()), Error.None)
	// Jump to the middle through the public wheel: no whole-document work.
	testing.expect_value(t, set_range(h, grid.Page_Range{0, 1_000_000}), Error.None)
	for _ in 0 ..< 50 {
		wheel(h, grid.Point{50, 50}, -4000, .Pixels, true)
	}
	s, _ := snapshot(h)
	testing.expect(t, s.scroll > 0, "scrolled")
	testing.expectf(t, s.meta_reads <= 4 * len(s.cells) * 51, "metadata reads %d are not bounded by the visible window", s.meta_reads)
	ids: [4]rd.Frame_Id
	for i in 0 ..< 3 {
		id, perr := prepare(h, nil)
		testing.expect_value(t, perr, Error.None)
		ids[i] = id
	}
	_, perr := prepare(h, nil)
	testing.expect_value(t, perr, Error.Capacity) // max_live_frames
	s, _ = snapshot(h)
	for k in s.wanted {
		testing.expectf(t, k.page >= s.span.start && k.page < s.span.end, "key %d outside the span [%d,%d)", k.page, s.span.start, s.span.end)
	}
	testing.expect(t, len(s.wanted) <= len(s.cells), "no more keys than cells")
	// Abort one, submit and retire another, then the budget is free again.
	testing.expect(t, rd.frame_abort(ids[0]), "abort")
	testing.expect_value(t, rd.frame_submit(ids[1], nil), rd.Error.None)
	testing.expect(t, !rd.frame_abort(ids[1]), "a submitted frame cannot abort")
	testing.expect(t, rd.frame_complete_manual(ids[1], true), "first completion")
	testing.expect(t, !rd.frame_complete_manual(ids[1], true), "duplicate completion is rejected")
	testing.expect_value(t, rd.registry_retire_done(&env.reg), 1)
	_, live := rd.frame_status(ids[1])
	testing.expect(t, !live, "a retired id is stale")
	id4, perr2 := prepare(h, nil)
	testing.expect_value(t, perr2, Error.None)
	testing.expect(t, rd.frame_abort(id4), "abort")
	testing.expect(t, rd.frame_abort(ids[2]), "abort")
	// Let the worker finish whatever was started, then drop its results.
	settle(t, &env)
}

@(test)
test_close_while_loading_and_shared_reader :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {
		return
	}
	defer env_destroy(t, &env)
	reader: rd.Reader
	if err := rd.reader_init(&reader, &env.cache, &env.reg, env_source(&env), env.alloc); !testing.expectf(t, err == .None, "reader_init %v", err) {
		return
	}
	defer rd.reader_release(&reader)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {
		return
	}
	subs, _, _ := rd.registry_pending(&env.reg)
	testing.expect_value(t, subs, 2)
	intrinsics.atomic_store(&env.fx.gate, true)
	id, err := prepare(h, nil) // jobs start and block in the gated worker
	testing.expect_value(t, err, Error.None)
	testing.expect(t, rd.frame_abort(id), "abort the empty-lease frame")
	testing.expect(t, close(h), "close while loading")
	// The reader's registration and notifications survive the catalog.
	subs, _, _ = rd.registry_pending(&env.reg)
	testing.expect_value(t, subs, 1)
	snap := rd.reader_snapshot(&reader)
	testing.expect(t, snap.subscribed && snap.has_consumer && !snap.released, "the reader keeps its subscription and consumer")
	intrinsics.atomic_store(&env.fx.gate, false)
	settle(t, &env)
}

@(test)
test_ready_thumbnails_are_leased_by_the_frame :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {
		return
	}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {
		return
	}
	defer close(h)
	id, err := prepare(h, nil) // placeholders: nothing is Ready yet, work is queued
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, env.reg.live_leases, 0)
	testing.expect(t, rd.frame_abort(id), "abort")
	testing.expect(t, settle(t, &env), "worker settles")
	id, err = prepare(h, nil)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, env.reg.live_leases > 0, "ready thumbnails are moved into the frame as leases")
	testing.expect(t, rd.frame_abort(id), "abort releases them")
	testing.expect_value(t, env.reg.live_leases, 0)
}

@(test)
test_setters_reject_bad_input_without_changing_state :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {
		return
	}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {
		return
	}
	defer close(h)
	before, _ := snapshot(h)
	nan := transmute(f64)u64(0x7FF8000000000000)
	testing.expect_value(t, set_card_size(h, nan), Error.Bad_Input)
	testing.expect_value(t, set_viewport(h, Bounds{0, 0, nan, 10}, target_params()), Error.Bad_Input)
	bad_target := target_params()
	bad_target.pixels = {0, 0}
	testing.expect_value(t, set_viewport(h, PANE, bad_target), Error.Bad_Input)
	after, _ := snapshot(h)
	testing.expect(t, before.frame == after.frame && before.scroll == after.scroll && before.focus == after.focus && before.pane == after.pane, "failed setters leave the state intact")
	_, perr := prepare(Handle{}, nil)
	testing.expect_value(t, perr, Error.Stale)
	// No viewport yet: prepare fails and leaves the view dirty.
	o2: Owner
	h2, err := init(&o2, &env.reg, env_source(&env), DEFAULT_LIMITS, env.alloc)
	testing.expect_value(t, err, Error.None)
	_, perr = prepare(h2, nil)
	testing.expect_value(t, perr, Error.Bad_Input)
	dirty, _ := take_dirty(h2)
	testing.expect(t, dirty, "a failed prepare keeps the view dirty")
	testing.expect(t, close(h2), "close")
}

// Hold the only page in render while withdrawing its demand. The idle reader
// keeps the same source alive so shutdown cannot discard the result for us.
@(test)
test_hidden_worker_completion :: proc(t: ^testing.T) {
	check_hidden_completion(t, false)
}

@(test)
test_reader_reissues_before_poll :: proc(t: ^testing.T) {
	check_hidden_completion(t, true)
}

check_hidden_completion :: proc(t: ^testing.T, reissue: bool) {
	e: Env
	if !env_init(t, &e, 12) { return }
	defer env_destroy(t, &e)
	e.fx.late_bitmap = true
	peer: rd.Reader
	if !testing.expect_value(t, rd.reader_init(&peer, &e.cache, &e.reg, env_source(&e), e.alloc), rd.Error.None) { return }
	defer rd.reader_release(&peer)
	o: Owner
	h, ok := open_example(t, &e, &o)
	if !ok { return }
	defer close(h)
	// Always release the worker before any owner can join it.
	defer intrinsics.atomic_store(&e.fx.gate, false)
	intrinsics.atomic_store(&e.fx.gate, true)
	if !testing.expect_value(t, set_range(h, grid.Page_Range{7, 8}), Error.None) { return }
	id, err := prepare(h, nil)
	if !testing.expect_value(t, err, Error.None) { return }
	testing.expect(t, rd.frame_abort(id))
	st, _ := snapshot(h)
	if !testing.expect_value(t, len(st.wanted), 1) { return }
	key := st.wanted[0]
	core := pc.cache_core(&e.cache)
	old := pc.inspect(core, key)
	testing.expect_value(t, old.lookup, pc.Lookup.Pending)
	start := time.tick_now()
	for intrinsics.atomic_load(&e.fx.renders) == 0 {
		if time.tick_since(start) > 10*time.Second {
			testing.expect(t, false, "render never entered")
			return
		}
		time.sleep(time.Millisecond)
	}
	before := e.cache.upload_attempts
	testing.expect_value(t, set_visible(h, false), Error.None)
	hidden, _ := snapshot(h)
	testing.expect_value(t, len(hidden.wanted), 0)
	testing.expect_value(t, pc.inspect(core, key).lookup, pc.Lookup.Missing)
	if reissue {
		// Publish the same thumbnail key before polling. Entry to the second
		// render proves that the single worker has enqueued the old result.
		testing.expect_value(t, key.width_px, u32(120))
		testing.expect_value(t, rd.reader_set_range(&peer, 7, 8), rd.Error.None)
		testing.expect_value(t, rd.reader_set_prefetch(&peer, false), rd.Error.None)
		testing.expect_value(t, rd.reader_set_bounds(&peer, true, rd.Rect{0, 0, 248, 200}), rd.Error.None)
		ticket, perr := rd.reader_prepare(&peer, nil, target_params(), e.alloc)
		if !testing.expect_value(t, perr, rd.Error.None) { return }
		testing.expect(t, rd.ticket_abort(ticket))
		next := pc.inspect(core, key)
		if !testing.expect_value(t, next.lookup, pc.Lookup.Pending) { return }
		testing.expect(t, next.generation != old.generation)
		intrinsics.atomic_store(&e.fx.allow_first, true)
		start = time.tick_now()
		for intrinsics.atomic_load(&e.fx.renders) < 2 {
			if time.tick_since(start) > 10*time.Second {
				testing.expect(t, false, "replacement render never entered")
				return
			}
			time.sleep(time.Millisecond)
		}
		n, res := rd.registry_poll(&e.reg)
		testing.expect_value(t, res, page.Resource_Error.None)
		testing.expect_value(t, n, 1)
		testing.expect_value(t, intrinsics.atomic_load(&e.fx.returned), 1)
		testing.expect_value(t, e.cache.upload_attempts, before)
		pending := pc.inspect(core, key)
		testing.expect_value(t, pending.lookup, pc.Lookup.Pending)
		testing.expect_value(t, pending.generation, next.generation)
		intrinsics.atomic_store(&e.fx.gate, false)
		if !settle(t, &e) { return }
		lookup, lease, get_err := pc.cache_get(&e.cache, key)
		defer pc.image_release(&lease)
		testing.expect_value(t, get_err, page.Resource_Error.None)
		if !testing.expect_value(t, lookup, pc.Lookup.Ready) { return }
		testing.expect_value(t, pc.image_generation(lease), next.generation)
		pixels := pc.image_pixels(lease)
		if testing.expect(t, len(pixels) > 0) {
			testing.expect_value(t, pixels[0], u8(2))
		}
		return
	}
	intrinsics.atomic_store(&e.fx.gate, false)
	start = time.tick_now()
	for {
		n, res := rd.registry_poll(&e.reg)
		if !testing.expect_value(t, res, page.Resource_Error.None) { return }
		if n > 0 {
			testing.expect_value(t, n, 1)
			break
		}
		if time.tick_since(start) > 10*time.Second {
			testing.expect(t, false, "old completion never processed")
			return
		}
		time.sleep(time.Millisecond)
	}
	testing.expect_value(t, intrinsics.atomic_load(&e.fx.returned), 1)
	testing.expect_value(t, e.cache.upload_attempts, before)
	testing.expect_value(t, pc.inspect(core, key).lookup, pc.Lookup.Missing)
	testing.expect_value(t, rd.reader_snapshot(&peer).count, u32(12))
	testing.expect_value(t, set_visible(h, true), Error.None)
	id, err = prepare(h, nil)
	if !testing.expect_value(t, err, Error.None) { return }
	testing.expect(t, rd.frame_abort(id))
	next := pc.inspect(core, key)
	testing.expect_value(t, next.lookup, pc.Lookup.Pending)
	testing.expect(t, next.generation != old.generation)
	if !settle(t, &e) { return }
	ready := pc.inspect(core, key)
	testing.expect_value(t, ready.lookup, pc.Lookup.Ready)
	testing.expect_value(t, ready.generation, next.generation)
	testing.expect_value(t, e.cache.upload_attempts, before + 1)
	testing.expect_value(t, intrinsics.atomic_load(&e.fx.returned), 2)
}

// check.py compares each public snapshot with the Lean focus and reveal queries.
// One continuous session retains the previous scroll and focus across reflows.
@(test)
test_snapshot_reveal_path :: proc(t: ^testing.T) {
	e: Env
	if !env_init(t, &e, 12) { return }
	defer env_destroy(t, &e)
	o: Owner
	h, ok := open_example(t, &e, &o)
	if !ok { return }
	defer close(h)
	report :: proc(t: ^testing.T, h: Handle, cols, height, op: int) {
		s, err := snapshot(h)
		testing.expect_value(t, err, Error.None)
		testing.expect(t, s.has_focus && s.has_layout && s.visible)
		testing.expect_value(t, s.pane.height, f64(height))
		testing.expect_value(t, s.pane.width, f64(cols*128 - 8))
		testing.expect_value(t, s.scroll, f64(int(s.scroll)))
		testing.expect_value(t, s.max_scroll, f64(int(s.max_scroll)))
		fmt.printf("CATALOG_STATE %d %d %d %d %d %d\n", cols, height, op, s.focus, int(s.scroll), int(s.max_scroll))
	}
	for size in ([?][2]int{{2, 200}, {1, 112}, {2, 168}, {2, 504}}) {
		cols, height := size[0], size[1]
		width := cols*128 - 8
		target := rd.Frame_Params{logical = {248, 504}, pixels = {248, 504}, clip = {0, 0, 248, 504}}
		err := set_viewport(h, Bounds{0, 0, f64(width), f64(height)}, target)
		if !testing.expect_value(t, err, Error.None) { return }
		report(t, h, cols, height, -1)
		for k in ([?]Key{.Right, .Down, .Down, .Right, .Up, .Left, .Up, .Up, .Down}) {
			result := key(h, k, true)
			testing.expect_value(t, result.err, Error.None)
			testing.expect(t, result.consumed)
			report(t, h, cols, height, int(k))
		}
	}
}

@(test)
test_catalog_waits_for_reader_reconciliation :: proc(t: ^testing.T) {
	for release in ([?]bool{false, true}) {
		e: Env
		if !env_init(t, &e, 12, true) { return }
		defer env_destroy(t, &e)
		r: rd.Reader
		err := rd.reader_init(&r, &e.cache, &e.reg, env_source(&e), e.alloc)
		if !testing.expect_value(t, err, rd.Error.None) { return }
		defer rd.reader_release(&r)
		testing.expect_value(t, rd.reader_set_bounds(&r, true, rd.Rect{0, 0, 248, 200}), rd.Error.None)
		o: Owner
		h, ok := open_example(t, &e, &o)
		if !ok { return }
		defer close(h)
		intrinsics.atomic_store(&e.deny_cache_alloc, true)
		ticket, failure := rd.reader_prepare(&r, nil, target_params(), e.alloc)
		intrinsics.atomic_store(&e.deny_cache_alloc, false)
		if ticket != nil { rd.ticket_abort(ticket) }
		if !testing.expect(t, failure != .None && !rd.registry_demands_known(&e.reg)) { return }

		frame, perr := prepare(h, nil)
		if !testing.expect_value(t, perr, Error.None) { return }
		testing.expect(t, rd.frame_abort(frame))
		testing.expect_value(t, pc.job_count(pc.cache_core(&e.cache)), 0)
		before, _ := snapshot(h)
		testing.expect(t, !before.dirty, "blocked view must not spin")
		// A blocked cache publication must still expose the frame's logical
		// window. Copy it because snapshot slices are borrowed across mutation.
		wanted: [12]pc.Cache_Key
		if !testing.expect(t, len(before.wanted) > 0 && len(before.wanted) <= len(wanted), "blocked frame has a bounded wanted window") { return }
		wanted_count := len(before.wanted)
		copy(wanted[:], before.wanted)
		testing.expect_value(t, len(before.published_demand), 0)
		if release {
			testing.expect(t, rd.reader_release(&r))
		} else {
			testing.expect_value(t, rd.reader_set_visible(&r, false), rd.Error.None)
		}
		after, _ := snapshot(h)
		testing.expect(t, after.dirty, "wake on reconciliation without a poll")
		testing.expect_value(t, after.notifications, before.notifications)
		frame, perr = prepare(h, nil)
		if !testing.expect_value(t, perr, Error.None) { return }
		testing.expect(t, rd.frame_abort(frame))
		reconciled, snap_err := snapshot(h)
		if !testing.expect_value(t, snap_err, Error.None) { return }
		if testing.expect_value(t, len(reconciled.wanted), wanted_count) {
			for key, i in reconciled.wanted {
				testing.expect_value(t, key, wanted[i])
			}
		}
		testing.expect(t, pc.job_count(pc.cache_core(&e.cache)) > 0)
		testing.expect(t, settle(t, &e))
	}
}

// Each lane writes only its own counters. Read worker records after registry_poll
// consumes its completion. No document-sized instrumentation is needed.
Work_Probe :: struct {
	owner: int,
	local, worker, draws: [128]u32,
	nlocal, nworker, ndraws, synchronous: int,
}

record_page :: proc(p: ^Work_Probe, pg: u32, render: bool) {
	if int(sync.current_thread_id()) == p.owner {
		if render {
			p.synchronous += 1
			return
		}
		if p.nlocal < len(p.local) {p.local[p.nlocal] = pg}
		p.nlocal += 1
	} else if render {
		if p.ndraws < len(p.draws) {p.draws[p.ndraws] = pg}
		p.ndraws += 1
	} else {
		if p.nworker < len(p.worker) {p.worker[p.nworker] = pg}
		p.nworker += 1
	}
}

@(test)
test_virtual_document_work :: proc(t: ^testing.T) {
	budget: i64
	for count in ([3]u32{100, 1_000_000, max(u32)}) {
		e: Env
		if !env_init(t, &e, count) {return}
		defer env_destroy(t, &e)
		p := Work_Probe{owner = int(sync.current_thread_id())}
		e.fx.probe = &p
		e.fx.all_meta = true
		tr: mem.Tracking_Allocator
		mem.tracking_allocator_init(&tr, e.alloc)
		defer mem.tracking_allocator_destroy(&tr)
		o: Owner
		limits := DEFAULT_LIMITS
		limits.max_cells = 32
		h, err := init(&o, &e.reg, env_source(&e), limits, mem.tracking_allocator(&tr))
		if !testing.expect_value(t, err, Error.None) {return}
		defer close(h)
		defer intrinsics.atomic_store(&e.fx.gate, false)
		if !testing.expect_value(t, set_card_size(h, 120), Error.None) {return}
		if !testing.expect_value(t, set_viewport(h, PANE, target_params()), Error.None) {return}
		if count == 100 {budget = tr.total_memory_allocated}
		testing.expect_value(t, tr.total_memory_allocated, budget)
		allocs := tr.total_allocation_count
		for pos in 0 ..< 3 {
			if pos != 0 {
				before, _ := snapshot(h)
				target := before.max_scroll * f64(pos) / 2
				r := wheel(h, {20, 20}, before.scroll-target, .Pixels, true)
				if !testing.expect(t, r.consumed && r.err == .None) {return}
			}
			intrinsics.atomic_store(&e.fx.gate, true)
			start := time.tick_now()
			for i in 0 ..< 33 {
				ticket, perr := prepare(h, nil)
				if !testing.expect_value(t, perr, Error.None) {return}
				if !testing.expect(t, rd.frame_abort(ticket)) {return}
				if i == 0 {
					for intrinsics.atomic_load(&e.fx.renders) <= pos {
						if time.tick_since(start) > 5*time.Second {
							testing.expect(t, false, "no worker progress")
							return
						}
						time.sleep(time.Millisecond)
					}
					start = time.tick_now()
				}
				testing.expect_value(t, pc.job_count(pc.cache_core(&e.cache)), 1)
			}
			ns := i64(time.tick_since(start))/32
			s, se := snapshot(h)
			if !testing.expect_value(t, se, Error.None) {return}
			in_span :: proc(span: grid.Page_Range, id: u32) -> bool {
				return id >= span.start && id < span.end
			}
			testing.expect(t, in_span(s.span, ([3]u32{0, count/2, count-1})[pos]))
			testing.expect(t, len(s.cells) > 0 && len(s.cells) <= 12)
			testing.expect_value(t, len(s.cells), int(s.span.end-s.span.start))
			testing.expect_value(t, len(s.wanted), len(s.cells))
			for k in s.wanted {testing.expect(t, in_span(s.span, k.page))}
			testing.expect_value(t, len(s.published_demand), 1)
			if !testing.expect_value(t, p.nlocal, len(s.cells)) {return}
			for id, i in p.local[:p.nlocal] {testing.expect_value(t, id, s.span.start+u32(i))}
			intrinsics.atomic_store(&e.fx.gate, false)
			if !settle(t, &e) {return}
			testing.expect_value(t, p.synchronous, 0)
			if !testing.expect_value(t, p.nworker, pos+1) || !testing.expect_value(t, p.ndraws, pos+1) {return}
			testing.expect(t, in_span(s.span, p.worker[pos]))
			testing.expect_value(t, p.draws[pos], p.worker[pos])
			testing.expect_value(t, tr.total_allocation_count, allocs)
			fmt.printf("CATALOG_WORK %d %d %d %d %d %d %d %d %d %d\n", count, pos, p.nlocal, len(s.wanted), p.nworker, p.ndraws, allocs, tr.peak_memory_allocated, cap(o.view.cells), ns)
			p.nlocal = 0
		}
	}
}
