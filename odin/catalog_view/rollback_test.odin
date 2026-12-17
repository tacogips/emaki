#+test
#+build darwin
package catalog_view

// Failing-allocator rollback sweeps for the catalog paths that gained ownership
// machinery after the reader sweeps in odin/pdf_reader/rollback_test.odin:
// view_build (init + transactional replace), set_highlights staged copies,
// prepare / rd.prepare_pages (headless and GPU label/path/image preparation,
// publish set_demand/cache_request failure with credit repayment), and extract
// with failing text/region leases or a failing select_lasso allocator. Every
// fixture sits on one tracking allocator, so env_destroy proves zero leaks and
// zero bad frees after each sweep, and each successful position proves baseline
// recovery through the public API.

import "base:intrinsics"
import "core:mem"
import "core:testing"
import grid "../page_catalog"
import page "../page"
import pc "../pdf_cache"
import rd "../pdf_reader"
import gfx "../../vendor/gekko/gpu"
import gt "../../vendor/gekko/gputest"

// Thread-safe failure injector, mirroring odin/pdf_reader/helpers_test.odin:
// fails the fail_at-th (1-based) allocating call after arm, or every call while
// deny is set. Frees always pass through.
Fail_Alloc :: struct {
	backing: mem.Allocator,
	calls:   int,
	fail_at: int,
	deny:    bool,
	failed:  bool,
}

fail_alloc_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]byte, mem.Allocator_Error) {
	f := (^Fail_Alloc)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		n := intrinsics.atomic_add(&f.calls, 1) + 1
		if intrinsics.atomic_load(&f.deny) || n == f.fail_at {
			intrinsics.atomic_store(&f.failed, true)
			return nil, .Out_Of_Memory
		}
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

fail_alloc_make :: proc(f: ^Fail_Alloc, backing: mem.Allocator) -> mem.Allocator {
	f^ = Fail_Alloc{backing = backing}
	return mem.Allocator{procedure = fail_alloc_proc, data = f}
}

arm :: proc(f: ^Fail_Alloc, n: int) {
	intrinsics.atomic_store(&f.calls, 0)
	f.fail_at = n
	intrinsics.atomic_store(&f.failed, false)
}

disarm :: proc(f: ^Fail_Alloc) {
	f.fail_at = 0
	intrinsics.atomic_store(&f.deny, false)
}

did_fail :: proc(f: ^Fail_Alloc) -> bool {
	return intrinsics.atomic_load(&f.failed)
}

// Headless (or device-backed) Env whose view, registry and cache allocators are
// independently injectable over the shared tracking allocator.
env_init_injected :: proc(t: ^testing.T, e: ^Env, count: u32, device: ^gfx.Device = nil) -> bool {
	e^ = {}
	mem.tracking_allocator_init(&e.tr, context.allocator)
	e.alloc = mem.tracking_allocator(&e.tr)
	e.fx.count = count
	e.view_alloc = fail_alloc_make(&e.view_fa, e.alloc)
	e.cache_alloc = fail_alloc_make(&e.cache_fa, e.alloc)
	e.reg_alloc = fail_alloc_make(&e.reg_fa, e.alloc)
	if res := pc.cache_init(&e.cache, pc.Cache_Config{max_entries = 256, max_bytes = 256 * 1024 * 1024}, device, e.cache_alloc); !testing.expectf(t, res == .None, "cache_init %v", res) {
		return false
	}
	if err := rd.registry_init(&e.reg, &e.cache, {}, e.reg_alloc); !testing.expectf(t, err == .None, "registry_init %v", err) {
		pc.cache_shutdown(&e.cache)
		return false
	}
	e.ok = true
	return true
}

open_injected :: proc(t: ^testing.T, e: ^Env, o: ^Owner, range: grid.Page_Range) -> (Handle, bool) {
	h, err := init(o, &e.reg, env_source(e), DEFAULT_LIMITS, e.view_alloc)
	if !testing.expectf(t, err == .None, "init %v", err) {
		return {}, false
	}
	ok := testing.expect_value(t, set_card_size(h, 120), Error.None)
	ok = testing.expect_value(t, set_viewport(h, PANE, target_params()), Error.None) && ok
	ok = testing.expect_value(t, set_range(h, range), Error.None) && ok
	return h, ok
}

fault_kind :: enum {View, Registry, Cache}

fault_ptr :: proc(e: ^Env, kind: fault_kind) -> ^Fail_Alloc {
	switch kind {
	case .View:
		return &e.view_fa
	case .Registry:
		return &e.reg_fa
	case .Cache:
		return &e.cache_fa
	}
	return &e.view_fa
}

@(test)
test_init_rollback_sweeps :: proc(t: ^testing.T) {
	for kind in ([?]fault_kind{.View, .Registry, .Cache}) {
		e: Env
		if !env_init_injected(t, &e, 12) {return}
		failures := 0
		succeeded := false
		for n in 1 ..= 32 {
			o: Owner
			fa := fault_ptr(&e, kind)
			arm(fa, n)
			h, err := init(&o, &e.reg, env_source(&e), DEFAULT_LIMITS, e.view_alloc)
			failed := did_fail(fa)
			disarm(fa)
			if failed {
				failures += 1
				testing.expectf(t, err != .None, "%v n=%d: init reports the failure", kind, n)
				_, serr := snapshot(h)
				testing.expect_value(t, serr, Error.Stale)
				testing.expect_value(t, pc.consumer_count(pc.cache_core(&e.cache)), 0)
				subs, _, _ := rd.registry_pending(&e.reg)
				testing.expect_value(t, subs, 0)
				testing.expect_value(t, rd.registry_frames(&e.reg), 0)
				testing.expect_value(t, e.reg.live_leases, 0)
			} else {
				if !testing.expect_value(t, err, Error.None) {break}
				testing.expect(t, close(h))
				succeeded = true
				break
			}
		}
		testing.expectf(t, failures > 0, "%v: injector reached init", kind)
		testing.expectf(t, succeeded, "%v: sweep reaches a successful init", kind)
		env_destroy(t, &e)
	}
}

@(test)
test_replace_rollback_sweeps :: proc(t: ^testing.T) {
	for kind in ([?]fault_kind{.View, .Registry, .Cache}) {
		failures := 0
		succeeded := false
		for n in 1 ..= 32 {
			e: Env
			if !env_init_injected(t, &e, 12) {return}
			o: Owner
			h, ok := open_injected(t, &e, &o, grid.Page_Range{7, 12})
			if !ok {
				env_destroy(t, &e)
				return
			}
			gen_before := snapshot_gen(t, h)
			fa := fault_ptr(&e, kind)
			arm(fa, n)
			nh, err := replace(h, env_source(&e))
			failed := did_fail(fa)
			disarm(fa)
			if failed {
				failures += 1
				testing.expectf(t, err != .None, "%v n=%d: replace reports the failure", kind, n)
				// Transactional: the old view is untouched and still the only consumer.
				testing.expect_value(t, snapshot_gen(t, h), gen_before)
				testing.expect_value(t, pc.consumer_count(pc.cache_core(&e.cache)), 1)
				subs, _, _ := rd.registry_pending(&e.reg)
				testing.expect_value(t, subs, 1)
				testing.expect(t, close(h))
			} else {
				if !testing.expect_value(t, err, Error.None) {
					close(h)
					env_destroy(t, &e)
					return
				}
				_, serr := snapshot(h)
				testing.expect_value(t, serr, Error.Stale)
				testing.expect(t, close(nh))
				succeeded = true
				env_destroy(t, &e)
				break
			}
			env_destroy(t, &e)
		}
		testing.expectf(t, failures > 0, "%v: injector reached replace", kind)
		testing.expectf(t, succeeded, "%v: sweep reaches a successful replace", kind)
	}
}

snapshot_gen :: proc(t: ^testing.T, h: Handle) -> u64 {
	s, err := snapshot(h)
	testing.expect_value(t, err, Error.None)
	return s.generation
}

@(test)
test_set_highlights_rollback_sweep :: proc(t: ^testing.T) {
	e: Env
	if !env_init_injected(t, &e, 12) {return}
	defer env_destroy(t, &e)
	o: Owner
	h, ok := open_injected(t, &e, &o, grid.Page_Range{7, 12})
	if !ok {return}
	defer close(h)
	rects_a := [2]page.Norm_Rect{{100, 100, 200, 200}, {300, 300, 400, 400}}
	rects_b := [1]page.Norm_Rect{{500, 500, 600, 600}}
	base := [2]page.Page_Highlight {
		{id = 1, page = 7, rects = rects_a[:], rgba = {1, 0.5, 0, 0.4}},
		{id = 2, page = 8, rects = rects_b[:], rgba = {0, 0.5, 1, 0.4}},
	}
	testing.expect_value(t, set_highlights(h, base[:]), Error.None)
	v := view_of(h)
	assert_view_highlights :: proc(t: ^testing.T, v: ^View, want: []page.Page_Highlight) {
		testing.expect_value(t, len(v.highlights), len(want))
		total := 0
		for w, i in want {
			if i >= len(v.highlights) {break}
			got := v.highlights[i]
			testing.expect_value(t, got.id, w.id)
			testing.expect_value(t, got.page, w.page)
			testing.expect_value(t, len(got.rects), len(w.rects))
			for wr, j in w.rects {
				if j < len(got.rects) {
					testing.expect_value(t, got.rects[j], wr)
				}
			}
			total += len(w.rects)
		}
		testing.expect_value(t, v.rect_total, total)
	}
	assert_view_highlights(t, v, base[:])
	rects_c := [2]page.Norm_Rect{{1000, 1000, 2000, 2000}, {2100, 2100, 2200, 2200}}
	rects_d := [2]page.Norm_Rect{{3000, 3000, 4000, 4000}, {4100, 4100, 4200, 4200}}
	next := [3]page.Page_Highlight {
		{id = 3, page = 7, rects = rects_c[:], rgba = {0, 1, 0, 0.5}},
		{id = 4, page = 8, rects = rects_d[:], rgba = {1, 0, 0, 0.5}},
		{id = 5, page = 9, rects = rects_c[:], rgba = {0, 0, 1, 0.5}},
	}
	failures := 0
	succeeded := false
	for n in 1 ..= 16 {
		arm(&e.view_fa, n)
		err := set_highlights(h, next[:])
		failed := did_fail(&e.view_fa)
		disarm(&e.view_fa)
		if failed {
			failures += 1
			testing.expectf(t, err == .Allocation, "n=%d: staged copy failure reports Allocation, got %v", n, err)
			assert_view_highlights(t, v, base[:])
		} else {
			testing.expect_value(t, err, Error.None)
			assert_view_highlights(t, v, next[:])
			succeeded = true
			break
		}
	}
	testing.expect(t, failures >= 2, "outer slice and a nested rects copy both failed")
	testing.expect(t, succeeded, "sweep reaches a successful staged copy")
}

// Headless prepare sweep over the registry allocator: ticket_new, the frame
// table reserve and per-page lease/image reserves all roll back through
// ticket_free with no live ticket, lease or frame id left behind.
@(test)
test_prepare_registry_rollback_sweep :: proc(t: ^testing.T) {
	e: Env
	if !env_init_injected(t, &e, 12) {return}
	defer env_destroy(t, &e)
	o: Owner
	h, ok := open_injected(t, &e, &o, grid.Page_Range{7, 12})
	if !ok {return}
	defer close(h)
	warm, werr := prepare(h, nil)
	testing.expect_value(t, werr, Error.None)
	testing.expect(t, rd.frame_abort(warm))
	if !settle(t, &e) {return}
	failures := 0
	succeeded := false
	// The cap only bounds the sweep; success is the first position past the
	// last registry allocation of a successful prepare, however many the
	// label/stroke preparation paths allocate.
	for n in 1 ..= 256 {
		arm(&e.reg_fa, n)
		id, err := prepare(h, nil)
		failed := did_fail(&e.reg_fa)
		disarm(&e.reg_fa)
		if failed {
			failures += 1
			testing.expectf(t, err != .None && id.id == 0 && id.reg == nil, "n=%d: no frame on failure", n)
			testing.expect_value(t, e.reg.live_tickets, 0)
			testing.expect_value(t, e.reg.live_leases, 0)
			testing.expect_value(t, rd.registry_frames(&e.reg), 0)
			s, _ := snapshot(h)
			testing.expect(t, s.dirty, "failed preparation keeps dirty set")
		} else {
			testing.expect_value(t, err, Error.None)
			testing.expect(t, rd.frame_abort(id))
			succeeded = true
			break
		}
	}
	testing.expect(t, failures > 0, "injector reached headless prepare")
	testing.expect(t, succeeded, "sweep reaches a successful headless prepare")
	testing.expect_value(t, e.reg.live_tickets, 0)
	testing.expect_value(t, e.reg.live_leases, 0)
}

// Publish sweep over the cache allocator with a fresh single-cell view per
// position, so every failure is followed by a recovery prepare that must
// actually launch the missing key. That launch is the proof that a
// cache_request failure repaid the physical credit
// (registry_catalog_request_failed) and withdrew the failed demand instead of
// stranding the debit until a poll that never produces a slot.
@(test)
test_prepare_cache_publish_rollback_sweep :: proc(t: ^testing.T) {
	failures := 0
	succeeded := false
	for n in 1 ..= 40 {
		e: Env
		if !env_init_injected(t, &e, 12) {return}
		o: Owner
		h, ok := open_injected(t, &e, &o, grid.Page_Range{7, 8})
		if !ok {
			env_destroy(t, &e)
			return
		}
		// Gate the worker before the armed prepare: it allocates bitmaps on
		// the cache allocator before rendering, so an ungated worker would
		// race the injector and could consume the failure position instead
		// of the publish allocations on this thread.
		intrinsics.atomic_store(&e.fx.gate, true)
		arm(&e.cache_fa, n)
		id, err := prepare(h, nil)
		failed := did_fail(&e.cache_fa)
		disarm(&e.cache_fa)
		if failed {
			failures += 1
			testing.expectf(t, err != .None && id.id == 0, "n=%d: publish failure issues no frame", n)
			testing.expect_value(t, e.reg.live_tickets, 0)
			testing.expect_value(t, e.reg.live_leases, 0)
			testing.expect_value(t, rd.registry_frames(&e.reg), 0)
			testing.expect(t, rd.registry_demands_known(&e.reg), "demand withdrawn after failed publish")
			s, _ := snapshot(h)
			testing.expect_value(t, len(s.published_demand), 0)
			testing.expect(t, s.dirty, "failed publish keeps dirty set")
			// Baseline recovery through the public API must launch the key:
			// a stranded credit would block the turn and start no job. The
			// gate keeps the launched job pending so the count is exact.
			intrinsics.atomic_store(&e.fx.gate, true)
			rid, rerr := prepare(h, nil)
			testing.expect_value(t, rerr, Error.None)
			testing.expect(t, pc.job_count(pc.cache_core(&e.cache)) > 0, "recovery prepare launches after credit repayment")
			testing.expect(t, rd.frame_abort(rid))
			intrinsics.atomic_store(&e.fx.gate, false)
			if !settle(t, &e) {
				close(h)
				env_destroy(t, &e)
				return
			}
		} else {
			testing.expect_value(t, err, Error.None)
			testing.expect(t, rd.frame_abort(id))
			succeeded = true
			intrinsics.atomic_store(&e.fx.gate, false)
			if !settle(t, &e) {
				close(h)
				env_destroy(t, &e)
				return
			}
		}
		testing.expect(t, close(h))
		env_destroy(t, &e)
		if succeeded {break}
	}
	testing.expect(t, failures > 0, "injector reached cache publish")
	testing.expect(t, succeeded, "sweep reaches a successful publish")
}

// GPU prepare sweep: one ready image cell (image lease + draw), one missing
// cell (paper label), hover/focus bands, an ordered highlight and an open
// Select stroke (path preparation) are all live in every attempt, so the
// registry-allocator sweep crosses push_label, push_band, push_rects_f64 and
// push_stroke_pts allocations as well as ticket/lease/image reserves.
@(test)
test_prepare_gpu_rollback_sweep :: proc(t: ^testing.T) {
	rig: GRig
	if !grig_init(t, &rig) {return}
	defer grig_destroy(&rig)
	e: Env
	if !env_init_injected(t, &e, 12, gfx.borrow_device(gt.renderer(&rig.fixture))) {return}
	defer env_destroy(t, &e)
	o: Owner
	h, ok := open_injected(t, &e, &o, grid.Page_Range{1, 12})
	if !ok {return}
	defer close(h)
	for _ in 0 ..< 3 {
		warm, werr := prepare(h, nil)
		if !testing.expect_value(t, werr, Error.None) {return}
		testing.expect(t, rd.frame_abort(warm))
		if !settle(t, &e) {return}
	}
	rects := [2]page.Norm_Rect{{1000, 1000, 5000, 5000}, {5500, 5500, 9000, 9000}}
	hs := [1]page.Page_Highlight{{id = 1, page = 1, rects = rects[:], rgba = {1, 0, 0, 0.5}}}
	testing.expect_value(t, set_highlights(h, hs[:]), Error.None)
	pointer_move(h, {}, grid.Point{60, 80})
	testing.expect_value(t, set_mode(h, .Select), Error.None)
	down := pointer_down(h, grid.Point{10, 10})
	if !testing.expect(t, down.capture.serial != 0, "stroke armed") {return}
	pointer_move(h, down.capture, grid.Point{90, 70})
	failures := 0
	succeeded := false
	// As in the headless sweep, the cap is only a bound: the sweep ends at
	// the first position past the last registry allocation, which includes
	// per-label text allocations and path preparation for the stroke.
	for n in 1 ..= 512 {
		arm(&e.reg_fa, n)
		id, err := prepare(h, &rig.gpu)
		failed := did_fail(&e.reg_fa)
		disarm(&e.reg_fa)
		if failed {
			failures += 1
			testing.expectf(t, err != .None && id.id == 0, "n=%d: GPU prepare failure issues no frame", n)
			testing.expect_value(t, e.reg.live_tickets, 0)
			testing.expect_value(t, e.reg.live_leases, 0)
			testing.expect_value(t, rd.registry_frames(&e.reg), 0)
		} else {
			testing.expect_value(t, err, Error.None)
			testing.expect(t, rd.frame_abort(id))
			succeeded = true
			break
		}
	}
	testing.expect(t, failures > 0, "injector reached GPU prepare")
	testing.expect(t, succeeded, "sweep reaches a successful GPU prepare")
	testing.expect_value(t, e.reg.live_tickets, 0)
	testing.expect_value(t, e.reg.live_leases, 0)
	cancel(h)
}

make_lasso :: proc(t: ^testing.T, h: Handle) -> (Event, bool) {
	down := pointer_down(h, grid.Point{10, 10})
	if !testing.expect(t, down.capture.serial != 0, "select press captures") {
		return {}, false
	}
	pointer_move(h, down.capture, grid.Point{60, 10})
	up := pointer_up(h, down.capture, grid.Point{60, 80})
	if !testing.expect_value(t, up.event.kind, Event_Kind.Lasso_Done) {
		return {}, false
	}
	return up.event, true
}

// extract lease discipline: a failing text_layer returns no lease and never
// reaches image_regions; a failing image_regions releases the text lease it
// already took. In both cases the completion record stays consumed, so a
// retry of the same up event is Stale and cannot replay extraction.
@(test)
test_extract_failing_leases_balance_and_stay_consumed :: proc(t: ^testing.T) {
	e: Env
	if !env_init_injected(t, &e, 12) {return}
	defer env_destroy(t, &e)
	o: Owner
	h, ok := open_injected(t, &e, &o, grid.Page_Range{7, 12})
	if !ok {return}
	defer close(h)
	testing.expect_value(t, set_mode(h, .Select), Error.None)

	// Absent text, empty regions: normal absence, region lease balanced.
	ev, evok := make_lasso(t, h)
	if !evok {return}
	sel, found, err := extract(h, ev, e.view_alloc)
	testing.expect_value(t, err, Error.None)
	if found {
		page.selection_destroy(&sel)
	}
	testing.expect_value(t, e.fx.text_acq, e.fx.text_rel)
	testing.expect_value(t, e.fx.reg_acq, e.fx.reg_rel)
	_, _, err = extract(h, ev, e.view_alloc)
	testing.expect_value(t, err, Error.Stale)

	// Failing text_layer: no lease taken, regions never reached, no replay.
	intrinsics.atomic_store(&e.fx.fail_text, true)
	ev, evok = make_lasso(t, h)
	if !evok {return}
	taq, taq_rel, raq := e.fx.text_acq, e.fx.text_rel, e.fx.reg_acq
	sel, found, err = extract(h, ev, e.view_alloc)
	intrinsics.atomic_store(&e.fx.fail_text, false)
	testing.expect(t, err != .None && !found)
	testing.expect_value(t, e.fx.text_acq, taq)
	testing.expect_value(t, e.fx.text_rel, taq_rel)
	testing.expect_value(t, e.fx.reg_acq, raq)
	_, _, err = extract(h, ev, e.view_alloc)
	testing.expect_value(t, err, Error.Stale)

	// Failing image_regions with a live text layer: the text lease is
	// released on the error path and the record stays consumed.
	e.fx.has_text = true
	intrinsics.atomic_store(&e.fx.fail_regions, true)
	ev, evok = make_lasso(t, h)
	if !evok {return}
	taq, taq_rel = e.fx.text_acq, e.fx.text_rel
	sel, found, err = extract(h, ev, e.view_alloc)
	intrinsics.atomic_store(&e.fx.fail_regions, false)
	testing.expect(t, err != .None && !found)
	testing.expect_value(t, e.fx.text_acq, taq + 1)
	testing.expect_value(t, e.fx.text_rel, taq_rel + 1)
	testing.expect_value(t, e.fx.text_acq, e.fx.text_rel)
	_, _, err = extract(h, ev, e.view_alloc)
	testing.expect_value(t, err, Error.Stale)
}

// select_lasso allocation sweep: the extract allocator fails at each position
// inside selection extraction. Both source leases must balance on every
// failure, partial selections must be destroyed by select_lasso itself, and
// every consumed record must stay Stale on retry.
@(test)
test_extract_select_lasso_rollback_sweep :: proc(t: ^testing.T) {
	e: Env
	if !env_init_injected(t, &e, 12) {return}
	defer env_destroy(t, &e)
	o: Owner
	h, ok := open_injected(t, &e, &o, grid.Page_Range{7, 12})
	if !ok {return}
	defer close(h)
	e.fx.has_text = true
	e.fx.has_regions = true
	testing.expect_value(t, set_mode(h, .Select), Error.None)
	failures := 0
	succeeded := false
	for n in 1 ..= 32 {
		ev, evok := make_lasso(t, h)
		if !evok {return}
		arm(&e.view_fa, n)
		sel, found, err := extract(h, ev, e.view_alloc)
		failed := did_fail(&e.view_fa)
		disarm(&e.view_fa)
		testing.expect_value(t, e.fx.text_acq, e.fx.text_rel)
		testing.expect_value(t, e.fx.reg_acq, e.fx.reg_rel)
		_, _, rerr := extract(h, ev, e.view_alloc)
		testing.expect_value(t, rerr, Error.Stale)
		if failed {
			failures += 1
			testing.expectf(t, err != .None && !found, "n=%d: extraction failure reports an error", n)
		} else {
			testing.expect_value(t, err, Error.None)
			testing.expect(t, found, "full-page word overlaps the lasso")
			page.selection_destroy(&sel)
			succeeded = true
			break
		}
	}
	testing.expect(t, failures > 0, "injector reached select_lasso")
	testing.expect(t, succeeded, "sweep reaches a successful extraction")
}
