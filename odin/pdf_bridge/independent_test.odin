#+build darwin
#+test
package pdf_bridge

import "base:runtime"
import "core:math"
import "core:testing"
import eh "../element_host"
import page "../page"
import gpu "../../vendor/gekko/gpu"
import dec "./decision"

@(test)
independent_release_cancellation_does_not_change_upload_failure :: proc(t: ^testing.T) {
	r: DRig
	if !ind_init(t, &r, dec.DEFAULT_LIMITS, context.allocator) {return}
	defer drig_destroy(t, &r)
	testing.expect_value(t, dec.sync(r.st, 1, []eh.Key{DKEY1}), dec.Error.None)
	tok, _ := page.cancel_token_create()
	defer page.cancel_token_release(&tok)
	r.up.fail_offer = true
	r.up.cancel_release = &tok
	oc := dec.paint(r.st, 1, ind_demand(DKEY1), &tok)
	testing.expect_value(t, oc.status, dec.Error.GPU)
	testing.expect(t, !oc.authorized && r.up.uploads == 1 && r.up.frees == 1, "failed offer released once")
	r.up.cancel_release = nil
	r.up.fail_offer = false
	testing.expect_value(t, dec.paint(r.st, 1, ind_demand(DKEY1), nil).status, dec.Error.GPU)
	testing.expect_value(t, r.up.calls, 1)
	testing.expect_value(t, dec.retry(r.st, 1, DKEY1), dec.Error.None)
	testing.expect(t, dec.paint(r.st, 1, ind_demand(DKEY1), nil).authorized, "retry recovers")
}

@(test)
independent_cropped_book_parser_contract :: proc(t: ^testing.T) {
	// The batch admission example depends on accepting both the range and crop.
	// Keep this separate so a parser rejection cannot masquerade as eviction failure.
	for input in ([]string{"s.pdf#pages=1-2&crop=0,0.375,1,0.625", "s.pdf#pages=2-3&crop=0,0.375,1,0.625"}) {
		spec, err, res := page.pdf_embed_spec_parse(.Pdf_Book, input)
		if err == .None && res == .None {
			page.pdf_embed_spec_destroy(&spec)
		}
		testing.expectf(t, err == .None && res == .None, "cropped book %q: %v / %v", input, err, res)
		// The public named entry point must accept the same payload and own its
		// parsed source independently of the direct entry point.
		named, named_err, named_res := page.pdf_embed_spec_parse_named("pdf-book", input)
		if named_err == .None && named_res == .None {
			page.pdf_embed_spec_destroy(&named)
		}
		testing.expectf(t, named_err == .None && named_res == .None, "named cropped book %q: %v / %v", input, named_err, named_res)
	}
}

@(test)
independent_provider_instances_survive_other_teardown :: proc(t: ^testing.T) {
	a, b: DRig
	if !ind_init(t, &a, dec.DEFAULT_LIMITS, context.allocator) {return}
	if !ind_init(t, &b, dec.DEFAULT_LIMITS, context.allocator) {
		drig_destroy(t, &a)
		return
	}
	defer drig_destroy(t, &b)
	testing.expect_value(t, dec.sync(a.st, 1, []eh.Key{DKEY1}), dec.Error.None)
	testing.expect_value(t, dec.sync(b.st, 1, []eh.Key{DKEY1}), dec.Error.None)
	testing.expect(t, dec.paint(a.st, 1, ind_demand(DKEY1), nil).authorized, "first provider paints")
	testing.expect(t, dec.paint(b.st, 1, ind_demand(DKEY1), nil).authorized, "second provider paints")
	drig_destroy(t, &a)
	testing.expect(t, a.prov.acquires == a.prov.drops && a.up.uploads == a.up.frees, "first owner balanced")
	testing.expect(t, dec.paint(b.st, 1, ind_demand(DKEY1, 0, 1, 1), nil).authorized, "second provider remains usable after first teardown")
	testing.expect_value(t, b.prov.renders, 2)
}

@(test)
independent_batch_resize_reclaims_obsolete_residents :: proc(t: ^testing.T) {
	r: DRig
	limits := dec.Limits{max_keys = 64, max_payload = 4096, max_bytes = 16}
	if !ind_init(t, &r, limits, context.allocator) {return}
	defer drig_destroy(t, &r)
	a := eh.Key{id = 7, kind = "pdf-book", payload = "s.pdf#pages=1-2&crop=0,0.375,1,0.625"}
	b := eh.Key{id = 8, kind = "pdf-book", payload = "s.pdf#pages=2-3&crop=0,0.375,1,0.625"}
	testing.expect_value(t, dec.sync(r.st, 1, []eh.Key{a, b}), dec.Error.None)
	testing.expect(t, dec.paint(r.st, 1, ind_demand(a, 0, 1, 2), nil).authorized, "first resident")
	testing.expect(t, dec.paint(r.st, 1, ind_demand(b, 0, 1, 2), nil).authorized, "second resident")
	demands := []dec.Demand{ind_demand(a, 0, 1, 3), ind_demand(b, 0, 1, 3)}
	outcomes := make([]dec.Outcome, 2, context.temp_allocator)
	testing.expect_value(t, dec.prepare(r.st, 1, demands, nil, outcomes), dec.Error.None)
	testing.expect(t, outcomes[0].authorized, "first resize reclaims obsolete second resident")
	testing.expect(t, outcomes[1].authorized, "second resize fits after cropped first")
	testing.expect(t, outcomes[0].charge == 4 && outcomes[1].charge == 4, "one cropped pixel each")
	testing.expect_value(t, r.up.frees, 2)
	testing.expect_value(t, dec.stats(r.st).retained, u64(8))
	first_tex, second_tex := outcomes[0].tex, outcomes[1].tex
	testing.expect_value(t, dec.set_visible(r.st, 1, false), dec.Error.None)
	testing.expect_value(t, dec.prepare(r.st, 1, demands, nil, outcomes), dec.Error.None)
	testing.expect(t, outcomes[0].status == .Hidden && outcomes[1].status == .Hidden, "hidden demands rejected")
	testing.expect_value(t, dec.set_visible(r.st, 1, true), dec.Error.None)
	tok, _ := page.cancel_token_create()
	page.cancel_token_cancel(tok)
	testing.expect_value(t, dec.prepare(r.st, 1, demands, &tok, outcomes), dec.Error.None)
	testing.expect(t, outcomes[0].status == .Cancelled && outcomes[1].status == .Cancelled, "cancelled demands rejected")
	page.cancel_token_release(&tok)
	oversized := []dec.Demand{ind_demand(a, 0, 1, 5), ind_demand(b, 0, 1, 5)}
	testing.expect_value(t, dec.prepare(r.st, 1, oversized, nil, outcomes), dec.Error.None)
	testing.expect(t, outcomes[0].status == .Limit && outcomes[1].status == .Limit, "over-limit demands rejected")
	testing.expect(t, r.up.frees == 2 && dec.stats(r.st).retained == 8, "rejected demands preserve residents")
	renders, uploads, acquires := r.prov.renders, r.up.uploads, r.prov.acquires
	hits := dec.stats(r.st).hits
	testing.expect_value(t, dec.prepare(r.st, 1, demands, nil, outcomes), dec.Error.None)
	testing.expect(t, outcomes[0].authorized && outcomes[1].authorized && outcomes[0].tex == first_tex && outcomes[1].tex == second_tex, "both repeated demands hit same generations")
	testing.expect_value(t, dec.stats(r.st).hits, hits + 2)
	testing.expect(t, r.prov.renders == renders && r.up.uploads == uploads && r.prov.acquires == acquires && r.up.frees == 2, "repeat has no resource churn")
}

@(test)
independent_failed_resize_preserves_both_generations :: proc(t: ^testing.T) {
	r: DRig
	if !ind_init(t, &r, dec.Limits{max_keys = 64, max_payload = 4096, max_bytes = 8}, context.allocator) {return}
	defer drig_destroy(t, &r)
	testing.expect_value(t, dec.sync(r.st, 1, []eh.Key{DKEY1, DKEY2}), dec.Error.None)
	a := dec.paint(r.st, 1, ind_demand(DKEY1, 0, 1, 1), nil)
	b := dec.paint(r.st, 1, ind_demand(DKEY2, 0, 1, 1), nil)
	testing.expect(t, a.authorized && b.authorized, "seed both generations")
	demands := []dec.Demand{ind_demand(DKEY1, 0, 2, 1), ind_demand(DKEY2, 0, 1, 1)}
	outcomes := make([]dec.Outcome, 2, context.temp_allocator)
	testing.expect_value(t, dec.prepare(r.st, 1, demands, nil, outcomes), dec.Error.None)
	testing.expect_value(t, outcomes[0].status, dec.Error.Limit)
	testing.expect(t, outcomes[1].authorized && outcomes[1].tex == b.tex, "later generation remains authorized")
	testing.expect(t, r.prov.renders == 2 && r.up.uploads == 2 && r.up.frees == 0 && dec.stats(r.st).retained == 8, "failed admission has no resource churn")
	demands[0] = ind_demand(DKEY1, 0, 1, 1)
	testing.expect_value(t, dec.prepare(r.st, 1, demands, nil, outcomes), dec.Error.None)
	testing.expect(t, outcomes[0].authorized && outcomes[0].tex == a.tex && outcomes[1].authorized && outcomes[1].tex == b.tex, "original generations remain hits")
}

@(test)
independent_batch_resize_preserves_later_exact_hit :: proc(t: ^testing.T) {
	r: DRig
	limits := dec.Limits{max_keys = 64, max_payload = 4096, max_bytes = 16}
	if !ind_init(t, &r, limits, context.allocator) {return}
	defer drig_destroy(t, &r)
	testing.expect_value(t, dec.sync(r.st, 1, []eh.Key{DKEY1, DKEY2}), dec.Error.None)
	testing.expect(t, dec.paint(r.st, 1, ind_demand(DKEY1, 0, 1, 2), nil).authorized, "first resident")
	testing.expect(t, dec.paint(r.st, 1, ind_demand(DKEY2, 0, 1, 2), nil).authorized, "second resident")
	demands := []dec.Demand{ind_demand(DKEY1, 0, 1, 3), ind_demand(DKEY2, 0, 1, 2)}
	outcomes := make([]dec.Outcome, 2, context.temp_allocator)
	testing.expect_value(t, dec.prepare(r.st, 1, demands, nil, outcomes), dec.Error.None)
	testing.expect_value(t, outcomes[0].status, dec.Error.Limit)
	testing.expect(t, outcomes[1].authorized, "later exact hit remains available")
	testing.expect_value(t, r.up.frees, 0)
	testing.expect_value(t, r.prov.renders, 2)
	testing.expect_value(t, dec.stats(r.st).retained, u64(16))
}

// Independent tests added by the test step: numerical boundaries computed
// by hand, precedence counterexamples for failure suppression, exact-cap
// eviction/pinning, allocation-failure sweeps, ownership balance, and a
// deterministic replay script with hand-derived expectations. Helpers are
// reused from bridge_test.odin (same test package); expectations below are
// derived from design.md, not from the production code under test.

ind_init :: proc(tt: ^testing.T, r: ^DRig, limits: dec.Limits, allocator: runtime.Allocator) -> bool {
	return drig_init(tt, r, limits, allocator)
}

ind_demand :: proc(key: eh.Key, pg: u64 = 0, w: int = 2, h: int = 1) -> dec.Demand {
	return dec.Demand{key = key, page = pg, width = w, height = h}
}

DKEY3 :: eh.Key{id = 9, kind = "pdf-book", payload = "s.pdf#pages=1-2"}
DKEYP :: eh.Key{id = 11, kind = "pdf-page", payload = "s.pdf#page=1"}

@(test)
independent_draw_requires_exact_resident :: proc(t: ^testing.T) {
	r: DRig
	if !ind_init(t, &r, dec.DEFAULT_LIMITS, context.allocator) {return}
	defer drig_destroy(t, &r)
	testing.expect_value(t, dec.sync(r.st, 1, []eh.Key{DKEY1, DKEY2}), dec.Error.None)
	a := ind_demand(DKEY1)
	b := ind_demand(DKEY2)
	oa := dec.paint(r.st, 1, a, nil)
	ob := dec.paint(r.st, 1, b, nil)
	testing.expect(t, oa.authorized && ob.authorized && oa.tex != ob.tex, "distinct residents")
	testing.expect(t, dec.authorize_draw(r.st, 1, a, oa, nil), "exact resident authorized")
	testing.expect(t, !dec.authorize_draw(r.st, 1, a, ob, nil), "other resident cannot authorize draw")
	testing.expect(t, !dec.authorize_draw(r.st, 2, a, oa, nil), "wrong revision rejected")
	changed := a
	changed.width += 1
	testing.expect(t, !dec.authorize_draw(r.st, 1, changed, oa, nil), "wrong dimensions rejected")
	changed = a
	changed.page += 1
	testing.expect(t, !dec.authorize_draw(r.st, 1, changed, oa, nil), "wrong page rejected")
	tok, _ := page.cancel_token_create()
	defer page.cancel_token_release(&tok)
	page.cancel_token_cancel(tok)
	testing.expect(t, !dec.authorize_draw(r.st, 1, a, oa, &tok), "cancelled draw rejected")
	testing.expect(t, dec.authorize_draw(r.st, 1, a, oa, nil), "cancelled draw retains resident")
	testing.expect(t, r.up.uploads == 2 && r.up.frees == 0, "authorization has no texture churn")
}

ind_approx :: proc(a, b: f64) -> bool {
	return abs(a - b) < 0.0001
}

@(test)
independent_translated_anisotropic_fit :: proc(t: ^testing.T) {
	// 120/2 by 90/3 gives 60x30 logical pixels; a 30x60 slot
	// fits at half size and leaves 22.5 units above and below.
	r, ok := fit(gpu.Rect{-20, 7, 30, 60}, 120, 90, {2, 3})
	testing.expect(t, ok && ind_approx(r.x, -20) && ind_approx(r.y, 29.5) &&
		ind_approx(r.width, 30) && ind_approx(r.height, 15), "translated anisotropic fit")
	// A translated slot must translate the fitted rectangle by the same
	// amount without changing its dimensions.
	shifted, shifted_ok := fit(gpu.Rect{80, -33, 30, 60}, 120, 90, {2, 3})
	testing.expect(t, shifted_ok && ind_approx(shifted.x, r.x + 100) &&
		ind_approx(shifted.y, r.y - 40) && ind_approx(shifted.width, r.width) &&
		ind_approx(shifted.height, r.height), "fit translation invariance")
}

@(test)
independent_fit_uniform_scale_invariance :: proc(t: ^testing.T) {
	// Doubling both bitmap dimensions and their scales leaves the logical
	// extent at 40x20; the 30x40 slot therefore contains a 30x15 image.
	a, ok_a := fit(gpu.Rect{5, 10, 30, 40}, 80, 60, {2, 3})
	b, ok_b := fit(gpu.Rect{5, 10, 30, 40}, 160, 120, {4, 6})
	testing.expect(t, ok_a && ok_b, "both representations fit")
	testing.expect(t, ind_approx(a.x, 5) && ind_approx(a.y, 22.5) &&
		ind_approx(a.width, 30) && ind_approx(a.height, 15), "hand calculated fit")
	testing.expect(t, ind_approx(b.x, a.x) && ind_approx(b.y, a.y) &&
		ind_approx(b.width, a.width) && ind_approx(b.height, a.height), "equivalent logical extents")
}

@(test)
independent_fit_transposed_axes :: proc(t: ^testing.T) {
	// Logical bitmap 80x20 fitted into 40x60 yields 40x10, centered.
	a, ok_a := fit(gpu.Rect{3, 7, 40, 60}, 160, 60, {2, 3})
	b, ok_b := fit(gpu.Rect{7, 3, 60, 40}, 60, 160, {3, 2})
	testing.expect(t, ok_a && ok_b, "both axis orientations fit")
	testing.expect(t, ind_approx(a.x, 3) && ind_approx(a.y, 32) &&
		ind_approx(a.width, 40) && ind_approx(a.height, 10), "independent fit dimensions")
	testing.expect(t, ind_approx(b.x, a.y) && ind_approx(b.y, a.x) &&
		ind_approx(b.width, a.height) && ind_approx(b.height, a.width), "transposing axes transposes fit")
}

@(test)
independent_fit_exact_aspect :: proc(t: ^testing.T) {
	// 120x60 pixels at scale 3x2 is 40x30 logical; the slot has the
	// same 4:3 aspect ratio, so neither axis has a centering margin.
	r, ok := fit(gpu.Rect{-7, 13, 80, 60}, 120, 60, {3, 2})
	testing.expect(t, ok, "exact aspect fit succeeds")
	testing.expect(t, ind_approx(r.x, -7) && ind_approx(r.y, 13) &&
		ind_approx(r.width, 80) && ind_approx(r.height, 60), "exact aspect fills slot")
}

@(test)
independent_fit_height_bound_translation :: proc(t: ^testing.T) {
	// Logical 20x80 in a 90x40 slot becomes 10x40, centered horizontally.
	a, ok_a := fit(gpu.Rect{-20, 11, 90, 40}, 40, 240, {2, 3})
	b, ok_b := fit(gpu.Rect{7, -8, 90, 40}, 40, 240, {2, 3})
	testing.expect(t, ok_a && ok_b, "height-bound fits succeed")
	testing.expect(t, ind_approx(a.x, 20) && ind_approx(a.y, 11) &&
		ind_approx(a.width, 10) && ind_approx(a.height, 40), "hand calculated height-bound fit")
	testing.expect(t, ind_approx(b.x, 47) && ind_approx(b.y, -8) &&
		ind_approx(b.width, 10) && ind_approx(b.height, 40), "translated fit")
}

@(test)
independent_fit_width_bound_offset :: proc(t: ^testing.T) {
	// 160x120 pixels at scale 2x3 gives 80x40 logical units.
	// A 30x50 slot therefore contains 30x15, with 17.5 vertical margin.
	r, ok := fit(gpu.Rect{4, -10, 30, 50}, 160, 120, {2, 3})
	testing.expect(t, ok, "width-bound fit succeeds")
	testing.expect(t, ind_approx(r.x, 4) && ind_approx(r.y, 7.5) &&
		ind_approx(r.width, 30) && ind_approx(r.height, 15), "width-bound offset and extent")
}

@(test)
independent_fit_proportional_pixels :: proc(t: ^testing.T) {
	// 60x80 pixels at 2x4 scale is 30x20 logical units. In a
	// 45x45 slot it fits as 45x30 with a 7.5-unit vertical margin.
	a, ok_a := fit(gpu.Rect{-3, 5, 45, 45}, 60, 80, {2, 4})
	b, ok_b := fit(gpu.Rect{-3, 5, 45, 45}, 120, 160, {2, 4})
	testing.expect(t, ok_a && ok_b, "proportional pixel fits succeed")
	testing.expect(t, ind_approx(a.x, -3) && ind_approx(a.y, 12.5) &&
		ind_approx(a.width, 45) && ind_approx(a.height, 30), "hand calculated fit")
	testing.expect(t, ind_approx(b.x, a.x) && ind_approx(b.y, a.y) &&
		ind_approx(b.width, a.width) && ind_approx(b.height, a.height), "proportional pixels preserve fit")
}

@(test)
independent_fit_scaled_slot :: proc(t: ^testing.T) {
	// Logical bitmap is 40 x 20. Scaling the slot by three scales the
	// fitted rectangle and its centered margin by the same factor.
	a, oka := fit(gpu.Rect{0, 0, 30, 30}, 120, 80, {3, 4})
	b, okb := fit(gpu.Rect{0, 0, 90, 90}, 120, 80, {3, 4})
	testing.expect(t, oka && okb, "scaled slots fit")
	testing.expect(t, a.x == 0 && a.y == 7.5 && a.width == 30 && a.height == 15, "small slot geometry")
	testing.expect(t, b.x == 0 && b.y == 22.5 && b.width == 90 && b.height == 45, "large slot geometry")
}

@(test)
independent_fit_exact_aspect_offset :: proc(t: ^testing.T) {
	// Logical image is 40 x 20, exactly matching the 60 x 30 slot.
	r, ok := fit(gpu.Rect{-13, 9, 60, 30}, 80, 80, {2, 4})
	testing.expect(t, ok, "exact aspect fit succeeds")
	testing.expect(t, ind_approx(r.x, -13) && ind_approx(r.y, 9) &&
		ind_approx(r.width, 60) && ind_approx(r.height, 30), "exact aspect fills translated slot")
}

@(test)
independent_fit_height_bound_offset :: proc(t: ^testing.T) {
	// 120x60 pixels at scales 2x3 yield 60x20 logical units.
	// A 100x10 slot fits 30x10, leaving 35 units on each side.
	r, ok := fit(gpu.Rect{-20, 7, 100, 10}, 120, 60, {2, 3})
	testing.expect(t, ok, "height-bound fit succeeds")
	testing.expect(t, ind_approx(r.x, 15) && ind_approx(r.y, 7) &&
		ind_approx(r.width, 30) && ind_approx(r.height, 10), "height-bound offset and extent")
}

@(test)
independent_numerical_boundaries :: proc(t: ^testing.T) {
	// raster_dim: ceil with 0 / 4097 sentinels outside 1..4096; NaN and
	// infinities never narrow. Expected values computed by hand.
	vs := [?]f64{0, -0.0, -0.5, 0.1, 0.9999, 1, 1.0001, 1.5, 4095.1, 4095.9999, 4096, 4096.0001, 4096.5, math.nan_f64(), math.inf_f64(1), math.inf_f64(-1)}
	wants := [?]int{0, 0, 0, 1, 1, 1, 2, 2, 4096, 4096, 4096, 4097, 4097, 0, 0, 0}
	for v, i in vs {
		testing.expect_value(t, raster_dim(v), wants[i])
	}
	// limits_valid: each field in 1..max independently.
	testing.expect(t, dec.limits_valid(dec.DEFAULT_LIMITS), "default limits valid")
	testing.expect(t, dec.limits_valid(dec.Limits{max_keys = 1, max_payload = 1, max_bytes = 1}), "minimum limits valid")
	testing.expect(t, !dec.limits_valid(dec.Limits{max_keys = 0, max_payload = 1, max_bytes = 1}), "zero keys rejected")
	testing.expect(t, !dec.limits_valid(dec.Limits{max_keys = 65, max_payload = 1, max_bytes = 1}), "65 keys rejected")
	testing.expect(t, !dec.limits_valid(dec.Limits{max_keys = -1, max_payload = 1, max_bytes = 1}), "negative keys rejected")
	testing.expect(t, !dec.limits_valid(dec.Limits{max_keys = 1, max_payload = 0, max_bytes = 1}), "zero payload rejected")
	testing.expect(t, !dec.limits_valid(dec.Limits{max_keys = 1, max_payload = 4097, max_bytes = 1}), "4097 payload rejected")
	testing.expect(t, !dec.limits_valid(dec.Limits{max_keys = 1, max_payload = 1, max_bytes = 0}), "zero bytes rejected")
	testing.expect(t, !dec.limits_valid(dec.Limits{max_keys = 1, max_payload = 1, max_bytes = dec.MAX_BYTES + 1}), "over-cap bytes rejected")
	// fit: logical extents x = bmp_w/scale.x, y = bmp_h/scale.y, uniform
	// factor min(slot.w/x, slot.h/y), centered. Hand-computed cases.
	r1, ok1 := fit(gpu.Rect{0, 0, 100, 100}, 200, 100, {2, 1})
	testing.expect(t, ok1 && ind_approx(r1.x, 0) && ind_approx(r1.y, 0) && ind_approx(r1.width, 100) && ind_approx(r1.height, 100), "fit square")
	r2, ok2 := fit(gpu.Rect{10, 20, 100, 50}, 100, 100, {1, 1})
	testing.expect(t, ok2 && ind_approx(r2.x, 35) && ind_approx(r2.y, 20) && ind_approx(r2.width, 50) && ind_approx(r2.height, 50), "fit height-bound centered")
	r3, ok3 := fit(gpu.Rect{0, 0, 100, 100}, 10, 10, {0.1, 10})
	testing.expect(t, ok3 && ind_approx(r3.x, 0) && ind_approx(r3.y, 49.5) && ind_approx(r3.width, 100) && ind_approx(r3.height, 1), "fit extreme anisotropy")
	r4, ok4 := fit(gpu.Rect{5, 5, 90, 45}, 80, 40, {2, 2})
	testing.expect(t, ok4 && ind_approx(r4.x, 5) && ind_approx(r4.y, 5) && ind_approx(r4.width, 90) && ind_approx(r4.height, 45), "fit exact slot")
	// Rejected inputs: zero bitmap, non-positive or non-finite scale,
	// empty or non-finite slot.
	_, b1 := fit(gpu.Rect{0, 0, 100, 100}, 0, 100, {1, 1})
	testing.expect(t, !b1, "zero bitmap width rejected")
	_, b2 := fit(gpu.Rect{0, 0, 100, 100}, 100, 0, {1, 1})
	testing.expect(t, !b2, "zero bitmap height rejected")
	_, b3 := fit(gpu.Rect{0, 0, 100, 100}, 100, 100, {0, 1})
	testing.expect(t, !b3, "zero scale rejected")
	_, b4 := fit(gpu.Rect{0, 0, 100, 100}, 100, 100, {1, -1})
	testing.expect(t, !b4, "negative scale rejected")
	_, b5 := fit(gpu.Rect{0, 0, 100, 100}, 100, 100, {math.nan_f64(), 1})
	testing.expect(t, !b5, "NaN scale rejected")
	_, b6 := fit(gpu.Rect{0, 0, 100, 100}, 100, 100, {1, math.inf_f64(1)})
	testing.expect(t, !b6, "infinite scale rejected")
	_, b7 := fit(gpu.Rect{0, 0, 0, 100}, 100, 100, {1, 1})
	testing.expect(t, !b7, "empty slot width rejected")
	_, b8 := fit(gpu.Rect{0, 0, 100, -5}, 100, 100, {1, 1})
	testing.expect(t, !b8, "negative slot height rejected")
	_, b9 := fit(gpu.Rect{math.nan_f64(), 0, 100, 100}, 100, 100, {1, 1})
	testing.expect(t, !b9, "NaN slot origin rejected")
	_, b10 := fit(gpu.Rect{0, 0, 100, math.inf_f64(1)}, 100, 100, {1, 1})
	testing.expect(t, !b10, "infinite slot height rejected")
	// max(u32) bitmap at a 1e-300 scale overflows the logical extent to
	// +Inf (4.29e309 > f64 max); the finite check must reject it, not wrap.
	_, b11 := fit(gpu.Rect{0, 0, 100, 100}, max(u32), 100, {1e-300, 1})
	testing.expect(t, !b11, "overflowing logical extent rejected")
	// Extreme anisotropy the other way: bmp 1x100 at scale {1, 1e-300}
	// has logical extents 1 x 1e302, so s = 100/1e302 = 1e-300, giving
	// width 1e-300, height 100, centered at x = 50 (within 1e-9).
	r5, ok5 := fit(gpu.Rect{0, 0, 100, 100}, 1, 100, {1, 1e-300})
	testing.expect(t, ok5 && ind_approx(r5.height, 100) && abs(r5.width) < 1e-9 && ind_approx(r5.x, 50), "fit tiny height scale")
}

@(test)
independent_failure_precedence_counterexamples :: proc(t: ^testing.T) {
	// Order in design: membership/page, visibility, pre-cancel and size
	// checks run before exact-key failure suppression. Each check below
	// must win over a recorded Backend failure without clearing it, and
	// only an exact demand match is suppressed.
	r: DRig
	if !ind_init(t, &r, dec.DEFAULT_LIMITS, context.allocator) {return}
	defer drig_destroy(t, &r)
	testing.expect_value(t, dec.sync(r.st, 1, []eh.Key{DKEY1}), dec.Error.None)
	r.prov.fault = 2 // render Backend
	testing.expect_value(t, dec.paint(r.st, 1, ind_demand(DKEY1), nil).status, dec.Error.Backend)
	testing.expect_value(t, r.prov.renders, 1)
	r.prov.fault = 0
	// Exact match: suppressed, no new attempt.
	testing.expect_value(t, dec.paint(r.st, 1, ind_demand(DKEY1), nil).status, dec.Error.Backend)
	testing.expect_value(t, r.prov.renders, 1)
	testing.expect_value(t, dec.stats(r.st).attempts, u64(1))
	// Size failures precede suppression and preserve the record.
	testing.expect_value(t, dec.paint(r.st, 1, ind_demand(DKEY1, 0, 0, 1), nil).status, dec.Error.Limit)
	testing.expect_value(t, dec.paint(r.st, 1, ind_demand(DKEY1, 0, 4097, 1), nil).status, dec.Error.Limit)
	testing.expect_value(t, dec.paint(r.st, 1, ind_demand(DKEY1, 0, 2, 0), nil).status, dec.Error.Limit)
	testing.expect_value(t, r.prov.renders, 1)
	testing.expect_value(t, dec.paint(r.st, 1, ind_demand(DKEY1), nil).status, dec.Error.Backend)
	// Pre-cancel precedes suppression and preserves the record.
	tok, _ := page.cancel_token_create()
	page.cancel_token_cancel(tok)
	testing.expect_value(t, dec.paint(r.st, 1, ind_demand(DKEY1), &tok).status, dec.Error.Cancelled)
	page.cancel_token_release(&tok)
	testing.expect_value(t, r.prov.renders, 1)
	testing.expect_value(t, dec.paint(r.st, 1, ind_demand(DKEY1), nil).status, dec.Error.Backend)
	// Hidden precedes suppression and preserves the record.
	testing.expect_value(t, dec.set_visible(r.st, 1, false), dec.Error.None)
	testing.expect_value(t, dec.paint(r.st, 1, ind_demand(DKEY1), nil).status, dec.Error.Hidden)
	testing.expect_value(t, dec.set_visible(r.st, 1, true), dec.Error.None)
	testing.expect_value(t, dec.paint(r.st, 1, ind_demand(DKEY1), nil).status, dec.Error.Backend)
	testing.expect_value(t, r.prov.renders, 1)
	// Height-only change is a different admissible raster: fresh attempt.
	oc := dec.paint(r.st, 1, ind_demand(DKEY1, 0, 2, 2), nil)
	testing.expect(t, oc.authorized && oc.charge == 16, "height change recovers without retry")
	testing.expect_value(t, r.prov.renders, 2)
	// Returning to the old size misses again and replaces the texture.
	oc2 := dec.paint(r.st, 1, ind_demand(DKEY1, 0, 2, 1), nil)
	testing.expect(t, oc2.authorized && oc2.charge == 8, "size return re-renders")
	testing.expect_value(t, r.prov.renders, 3)
	st := dec.stats(r.st)
	testing.expect(t, st.attempts == 3 && st.hits == 0 && st.retained == 8, "precedence counters")
	testing.expect(t, r.up.uploads == 2 && r.up.frees == 1, "replaced texture released once")
}

@(test)
independent_exact_cap_eviction_and_pinning :: proc(t: ^testing.T) {
	// Cap holds exactly two 2x1 charges (8 bytes each). Expected eviction
	// order derived by hand: row order, never self, never pinned hits.
	r: DRig
	lim := dec.Limits{max_keys = 64, max_payload = 4096, max_bytes = 16}
	if !ind_init(t, &r, lim, context.allocator) {return}
	defer drig_destroy(t, &r)
	keys := []eh.Key{DKEY1, DKEY2, DKEY3}
	testing.expect_value(t, dec.sync(r.st, 1, keys), dec.Error.None)
	testing.expect(t, dec.paint(r.st, 1, ind_demand(DKEY1), nil).authorized, "k1 admitted")
	testing.expect(t, dec.paint(r.st, 1, ind_demand(DKEY2), nil).authorized, "k2 fills cap exactly")
	testing.expect_value(t, dec.stats(r.st).retained, u64(16))
	// Single paint of k3 evicts k1 (first evictable row) to make room.
	oc := dec.paint(r.st, 1, ind_demand(DKEY3), nil)
	testing.expect(t, oc.authorized && oc.charge == 8, "k3 admitted by eviction")
	testing.expect_value(t, r.up.frees, 1)
	testing.expect_value(t, dec.stats(r.st).retained, u64(16))
	// Single paint of k1 then evicts k2 (row 1; self is row 0).
	testing.expect(t, dec.paint(r.st, 1, ind_demand(DKEY1), nil).authorized, "k1 readmitted")
	testing.expect_value(t, r.up.frees, 2)
	testing.expect_value(t, r.prov.renders, 4)
	st := dec.stats(r.st)
	testing.expect(t, st.attempts == 4 && st.uploads == 4 && st.releases == 2 && st.hits == 0, "eviction counters")
	// Prepare with k3 and k1 as pinned exact hits: k2 cannot evict them.
	demands := []dec.Demand{ind_demand(DKEY2), ind_demand(DKEY3), ind_demand(DKEY1)}
	outcomes := make([]dec.Outcome, 3, context.temp_allocator)
	testing.expect_value(t, dec.prepare(r.st, 1, demands, nil, outcomes), dec.Error.None)
	testing.expect_value(t, outcomes[0].status, dec.Error.Limit)
	testing.expect(t, outcomes[1].authorized && outcomes[2].authorized, "pinned hits survive prepare")
	testing.expect_value(t, r.prov.renders, 4)
	testing.expect_value(t, r.up.frees, 2)
	testing.expect_value(t, dec.stats(r.st).hits, u64(2))
	// Over-cap full raster is Limit before any attempt and records nothing:
	// a following admissible demand still renders.
	testing.expect_value(t, dec.paint(r.st, 1, ind_demand(DKEY2, 0, 4096, 4096), nil).status, dec.Error.Limit)
	testing.expect_value(t, r.prov.renders, 4)
}

@(test)
independent_alloc_sweep_prior_state :: proc(t: ^testing.T) {
	// Failing a newer-revision sync at every allocation point must either
	// commit cleanly (rev 2, textures released) or roll back fully
	// (rev 1, retained texture still hits), with balanced ownership.
	keys := []eh.Key{DKEY1, DKEY2}
	for fail_at in 1 ..= 28 {
		r: DRig
		fa := Fail_Alloc{backing = context.allocator}
		if !ind_init(t, &r, dec.DEFAULT_LIMITS, runtime.Allocator{fail_proc, &fa}) {return}
		testing.expect_value(t, dec.sync(r.st, 1, keys), dec.Error.None)
		testing.expect(t, dec.paint(r.st, 1, ind_demand(DKEY1), nil).authorized, "sweep seed paint")
		fa.nonzero = 0
		fa.fail_at = fail_at
		e := dec.sync(r.st, 2, keys)
		rev, has := dec.committed(r.st)
		if e == .None {
			testing.expect(t, has && rev == 2 && dec.stats(r.st).retained == 0 && dec.row_count(r.st) == 2, "sweep commit state")
		} else {
			testing.expect_value(t, e, dec.Error.Out_Of_Memory)
			testing.expect(t, has && rev == 1 && dec.stats(r.st).retained == 8 && dec.row_count(r.st) == 2, "sweep rollback state")
			fa.fail_at = 0
			renders_before := r.prov.renders
			testing.expect(t, dec.paint(r.st, 1, ind_demand(DKEY1), nil).authorized, "rolled-back texture still hits")
			testing.expect_value(t, r.prov.renders, renders_before)
		}
		fa.fail_at = 0
		testing.expect_value(t, dec.destroy(r.st), dec.Error.None)
		testing.expect(t, r.prov.acquires == r.prov.drops, "sweep leases balanced")
		testing.expect(t, r.up.uploads == r.up.frees, "sweep textures balanced")
		free(r.st)
	}
}

@(test)
independent_alloc_sweep_paint_and_init :: proc(t: ^testing.T) {
	// Paint allocations: failure leaves no partial texture; after the
	// fault clears (plus retry for a recorded failure) paint succeeds.
	for fail_at in 1 ..= 20 {
		r: DRig
		fa := Fail_Alloc{backing = context.allocator}
		if !ind_init(t, &r, dec.DEFAULT_LIMITS, runtime.Allocator{fail_proc, &fa}) {return}
		testing.expect_value(t, dec.sync(r.st, 1, []eh.Key{DKEY1}), dec.Error.None)
		fa.nonzero = 0
		fa.fail_at = fail_at
		oc := dec.paint(r.st, 1, ind_demand(DKEY1), nil)
		fa.fail_at = 0
		want_retained: u64 = oc.authorized ? 8 : 0
		testing.expect_value(t, dec.stats(r.st).retained, want_retained)
		want_live := oc.authorized ? 1 : 0
		testing.expect_value(t, r.up.uploads - r.up.frees, want_live)
		if !oc.authorized {
			testing.expect_value(t, dec.retry(r.st, 1, DKEY1), dec.Error.None)
			testing.expect(t, dec.paint(r.st, 1, ind_demand(DKEY1), nil).authorized, "paint recovers after alloc fault")
		}
		testing.expect_value(t, dec.destroy(r.st), dec.Error.None)
		testing.expect(t, r.prov.acquires == r.prov.drops, "paint sweep leases balanced")
		testing.expect(t, r.up.uploads == r.up.frees, "paint sweep textures balanced")
		free(r.st)
	}
	// Init allocations: failure leaves a closed-but-reusable owner.
	for fail_at in 1 ..= 16 {
		r: DRig
			r.st = new(dec.State)
		r.up.alloc = context.allocator
		fa := Fail_Alloc{backing = context.allocator, fail_at = fail_at}
		provider := eh.Provider{user = &r.prov, acquire = fake_acquire, drop = fake_drop}
		alloc := runtime.Allocator{fail_proc, &fa}
		_ = dec.init(r.st, provider, &r.up, dup_upload, dup_release, alloc, dec.DEFAULT_LIMITS)
		testing.expect_value(t, dec.destroy(r.st), dec.Error.None)
		testing.expect(t, r.prov.acquires == r.prov.drops, "init sweep leases balanced")
		testing.expect_value(t, dec.init(r.st, provider, &r.up, dup_upload, dup_release, context.allocator, dec.DEFAULT_LIMITS), dec.Error.None)
		testing.expect_value(t, dec.destroy(r.st), dec.Error.None)
		free(r.st)
	}
}

@(test)
independent_ownership_page_and_lifecycle :: proc(t: ^testing.T) {
	r: DRig
	if !ind_init(t, &r, dec.DEFAULT_LIMITS, context.allocator) {return}
	defer drig_destroy(t, &r)
	testing.expect_value(t, dec.sync(r.st, 1, []eh.Key{DKEY1}), dec.Error.None)
	testing.expect(t, dec.paint(r.st, 1, ind_demand(DKEY1), nil).authorized, "page seed paint")
	// Same-page selection is a no-op; changed page frees exactly once and
	// is idempotent afterwards.
	testing.expect_value(t, dec.set_page(r.st, 1, DKEY1, 0), dec.Error.None)
	testing.expect_value(t, r.up.frees, 0)
	testing.expect_value(t, dec.set_page(r.st, 1, DKEY1, 1), dec.Error.None)
	testing.expect_value(t, r.up.frees, 1)
	testing.expect_value(t, dec.stats(r.st).retained, u64(0))
	testing.expect_value(t, dec.set_page(r.st, 1, DKEY1, 1), dec.Error.None)
	testing.expect_value(t, r.up.frees, 1)
	testing.expect(t, dec.paint(r.st, 1, ind_demand(DKEY1, 1), nil).authorized, "page one paint")
	testing.expect_value(t, r.prov.last_page, u32(1))
	testing.expect_value(t, dec.set_page(r.st, 1, DKEY1, 1), dec.Error.None)
	testing.expect_value(t, r.up.frees, 1)
	// pdf-page rows accept only index zero, with no state change.
	p: DRig
	if !ind_init(t, &p, dec.DEFAULT_LIMITS, context.allocator) {return}
	defer drig_destroy(t, &p)
	testing.expect_value(t, dec.sync(p.st, 1, []eh.Key{DKEYP}), dec.Error.None)
	testing.expect_value(t, dec.set_page(p.st, 1, DKEYP, 0), dec.Error.None)
	testing.expect_value(t, dec.set_page(p.st, 1, DKEYP, 1), dec.Error.Out_Of_Range)
	testing.expect_value(t, dec.set_page(p.st, 1, DKEYP, 0), dec.Error.None)
	testing.expect_value(t, p.up.frees, 0)
}

@(test)
independent_closed_zero_and_nil :: proc(t: ^testing.T) {
	// Nil owner: Invalid everywhere, empty queries.
	testing.expect_value(t, dec.paint(nil, 1, ind_demand(DKEY1), nil).status, dec.Error.Invalid)
	testing.expect_value(t, dec.sync(nil, 1, nil), dec.Error.Invalid)
	testing.expect_value(t, dec.set_visible(nil, 1, true), dec.Error.Invalid)
	testing.expect_value(t, dec.set_page(nil, 1, DKEY1, 0), dec.Error.Invalid)
	testing.expect_value(t, dec.retry(nil, 1, DKEY1), dec.Error.Invalid)
	testing.expect_value(t, dec.destroy(nil), dec.Error.Invalid)
	testing.expect(t, !dec.stats(nil).live, "nil stats not live")
	_, nhas := dec.committed(nil)
	testing.expect(t, !nhas, "nil committed has no revision")
	testing.expect_value(t, dec.init(nil, eh.Provider{}, nil, nil, nil, runtime.Allocator{}, dec.DEFAULT_LIMITS), dec.Error.Invalid)
	// Zero owner: Closed for operations, destroy idempotent.
	z := new(dec.State)
	defer free(z)
	testing.expect_value(t, dec.paint(z, 1, ind_demand(DKEY1), nil).status, dec.Error.Closed)
	testing.expect_value(t, dec.sync(z, 1, []eh.Key{DKEY1}), dec.Error.Closed)
	testing.expect_value(t, dec.set_visible(z, 1, true), dec.Error.Closed)
	testing.expect_value(t, dec.set_page(z, 1, DKEY1, 0), dec.Error.Closed)
	testing.expect_value(t, dec.retry(z, 1, DKEY1), dec.Error.Closed)
	outs := make([]dec.Outcome, 2, context.temp_allocator)
	testing.expect_value(t, dec.prepare(z, 1, []dec.Demand{ind_demand(DKEY1)}, nil, outs), dec.Error.Closed)
	testing.expect_value(t, outs[0].status, dec.Error.Closed)
	testing.expect_value(t, dec.destroy(z), dec.Error.None)
	testing.expect_value(t, dec.destroy(z), dec.Error.None)
	testing.expect(t, !dec.stats(z).live && dec.row_count(z) == 0, "zero stats empty")
	// Invalid limits leave the owner reusable for a valid init.
	bads := [?]dec.Limits{
		{max_keys = 0, max_payload = 1, max_bytes = 1},
		{max_keys = 65, max_payload = 1, max_bytes = 1},
		{max_keys = -1, max_payload = 1, max_bytes = 1},
		{max_keys = 1, max_payload = 0, max_bytes = 1},
		{max_keys = 1, max_payload = 4097, max_bytes = 1},
		{max_keys = 1, max_payload = 1, max_bytes = 0},
		{max_keys = 1, max_payload = 1, max_bytes = dec.MAX_BYTES + 1},
	}
	for lim in bads {
		r: DRig
			r.st = new(dec.State)
		r.up.alloc = context.allocator
		provider := eh.Provider{user = &r.prov, acquire = fake_acquire, drop = fake_drop}
		testing.expect_value(t, dec.init(r.st, provider, &r.up, dup_upload, dup_release, context.allocator, lim), dec.Error.Invalid)
		testing.expect_value(t, dec.init(r.st, provider, &r.up, dup_upload, dup_release, context.allocator, dec.DEFAULT_LIMITS), dec.Error.None)
		testing.expect_value(t, dec.destroy(r.st), dec.Error.None)
		free(r.st)
	}
	// Closed after destroy: every operation Closed, re-init works, final
	// ownership balances.
	r: DRig
	if !ind_init(t, &r, dec.DEFAULT_LIMITS, context.allocator) {return}
	testing.expect_value(t, dec.sync(r.st, 1, []eh.Key{DKEY1}), dec.Error.None)
	testing.expect(t, dec.paint(r.st, 1, ind_demand(DKEY1), nil).authorized, "closed seed paint")
	testing.expect_value(t, dec.destroy(r.st), dec.Error.None)
	testing.expect_value(t, dec.destroy(r.st), dec.Error.None)
	testing.expect_value(t, dec.paint(r.st, 1, ind_demand(DKEY1), nil).status, dec.Error.Closed)
	testing.expect_value(t, dec.sync(r.st, 2, []eh.Key{DKEY1}), dec.Error.Closed)
	testing.expect_value(t, dec.set_visible(r.st, 1, false), dec.Error.Closed)
	testing.expect_value(t, dec.set_page(r.st, 1, DKEY1, 1), dec.Error.Closed)
	testing.expect_value(t, dec.retry(r.st, 1, DKEY1), dec.Error.Closed)
	provider := eh.Provider{user = &r.prov, acquire = fake_acquire, drop = fake_drop}
	testing.expect_value(t, dec.init(r.st, provider, &r.up, dup_upload, dup_release, context.allocator, dec.DEFAULT_LIMITS), dec.Error.None)
	testing.expect_value(t, dec.sync(r.st, 1, []eh.Key{DKEY1}), dec.Error.None)
	testing.expect(t, dec.paint(r.st, 1, ind_demand(DKEY1), nil).authorized, "reinit paint")
	testing.expect_value(t, dec.destroy(r.st), dec.Error.None)
	testing.expect(t, r.prov.acquires == r.prov.drops, "lifecycle leases balanced")
	testing.expect(t, r.up.uploads == r.up.frees, "lifecycle textures balanced")
	free(r.st)
}

@(test)
independent_replay_script :: proc(t: ^testing.T) {
	// Deterministic replay-style script. Every expectation (status,
	// retained bytes, counters) is derived by hand from design.md rules
	// before running: hits only on exact rev/page/size matches, page
	// change revokes, same-revision delete frees but keeps the mount for
	// undo, newer revision retires textures and mounts.
	r: DRig
	if !ind_init(t, &r, dec.DEFAULT_LIMITS, context.allocator) {return}
	both := []eh.Key{DKEY1, DKEY2}
	testing.expect_value(t, dec.sync(r.st, 1, both), dec.Error.None)
	testing.expect(t, dec.row_count(r.st) == 2 && dec.stats(r.st).retained == 0, "step init rows")
	testing.expect(t, dec.paint(r.st, 1, ind_demand(DKEY1), nil).authorized, "step paint k1 miss")
	testing.expect(t, dec.paint(r.st, 1, ind_demand(DKEY1), nil).authorized, "step paint k1 hit")
	testing.expect_value(t, dec.set_page(r.st, 1, DKEY2, 1), dec.Error.None)
	testing.expect_value(t, dec.paint(r.st, 1, ind_demand(DKEY2, 0), nil).status, dec.Error.Stale)
	testing.expect(t, dec.paint(r.st, 1, ind_demand(DKEY2, 1), nil).authorized, "step paint k2 page1")
	testing.expect_value(t, dec.stats(r.st).retained, u64(16))
	testing.expect_value(t, dec.sync(r.st, 1, []eh.Key{DKEY1}), dec.Error.None)
	testing.expect_value(t, dec.stats(r.st).retained, u64(8))
	testing.expect_value(t, r.up.frees, 1)
	testing.expect_value(t, dec.paint(r.st, 1, ind_demand(DKEY2, 1), nil).status, dec.Error.Stale)
	testing.expect_value(t, dec.sync(r.st, 1, both), dec.Error.None)
	testing.expect(t, dec.paint(r.st, 1, ind_demand(DKEY1), nil).authorized, "step k1 survives delete of k2")
	testing.expect_value(t, r.prov.renders, 2)
	testing.expect(t, dec.paint(r.st, 1, ind_demand(DKEY2, 0), nil).authorized, "step undo k2 at page zero")
	testing.expect_value(t, r.prov.acquires, 2)
	testing.expect_value(t, dec.paint(r.st, 1, ind_demand(DKEY2, 1), nil).status, dec.Error.Stale)
	testing.expect_value(t, dec.set_visible(r.st, 1, false), dec.Error.None)
	testing.expect_value(t, dec.paint(r.st, 1, ind_demand(DKEY1), nil).status, dec.Error.Hidden)
	testing.expect_value(t, dec.set_visible(r.st, 1, true), dec.Error.None)
	testing.expect_value(t, dec.set_visible(r.st, 2, false), dec.Error.Stale)
	absent := DKEY1
	absent.id = 99
	testing.expect_value(t, dec.retry(r.st, 1, absent), dec.Error.Stale)
	testing.expect_value(t, dec.sync(r.st, 2, both), dec.Error.None)
	st2 := dec.stats(r.st)
	testing.expect(t, st2.retained == 0 && st2.rows == 2 && st2.rev == 2, "step revision retires textures")
	testing.expect(t, r.up.uploads == 3 && r.up.frees == 3, "step revision frees balanced")
	testing.expect_value(t, dec.paint(r.st, 1, ind_demand(DKEY1), nil).status, dec.Error.Stale)
	testing.expect(t, dec.paint(r.st, 2, ind_demand(DKEY1), nil).authorized, "step paint at rev two")
	testing.expect_value(t, dec.sync(r.st, 2, both), dec.Error.None)
	testing.expect_value(t, r.prov.renders, 4)
	st := dec.stats(r.st)
	testing.expect(t, st.attempts == 4 && st.hits == 2 && st.uploads == 4 && st.retained == 8, "step final counters")
	testing.expect_value(t, dec.destroy(r.st), dec.Error.None)
	testing.expect(t, r.prov.acquires == r.prov.drops, "replay leases balanced")
	testing.expect(t, r.up.uploads == r.up.frees, "replay textures balanced")
	free(r.st)
}

@(test)
independent_charge_and_sync_limits :: proc(t: ^testing.T) {
	// Payload-limit rejection is atomic (no revision committed).
	q: DRig
	if !ind_init(t, &q, dec.Limits{max_keys = 64, max_payload = 4, max_bytes = 1024}, context.allocator) {return}
	defer drig_destroy(t, &q)
	testing.expect_value(t, dec.sync(q.st, 1, []eh.Key{DKEY1}), dec.Error.Limit)
	_, qhas := dec.committed(q.st)
	testing.expect(t, !qhas && dec.row_count(q.st) == 0, "payload limit commits nothing")
	// Key-count rejection is atomic too, before any staging.
	r: DRig
	lim := dec.Limits{max_keys = 64, max_payload = 4096, max_bytes = 24}
	if !ind_init(t, &r, lim, context.allocator) {return}
	many := make([]eh.Key, 65, context.temp_allocator)
	for i in 0 ..< 65 {
		many[i] = DKEY1
		many[i].id = u64(i + 1)
	}
	testing.expect_value(t, dec.sync(r.st, 1, many), dec.Error.Limit)
	_, has := dec.committed(r.st)
	testing.expect(t, !has && dec.row_count(r.st) == 0, "key-count limit commits nothing")
	testing.expect_value(t, dec.sync(r.st, 1, []eh.Key{DKEY1}), dec.Error.None)
	// Full-charge boundary at a 24-byte cap: 1x4096 fits the dimension
	// range but its 16384-byte charge is Limit; 3x2 (24 bytes) is exactly
	// admissible; 3x3 (36 bytes) is Limit and preserves the retained hit.
	testing.expect_value(t, dec.paint(r.st, 1, ind_demand(DKEY1, 0, 1, 4096), nil).status, dec.Error.Limit)
	testing.expect_value(t, r.prov.renders, 0)
	testing.expect_value(t, dec.stats(r.st).attempts, u64(0))
	oc := dec.paint(r.st, 1, ind_demand(DKEY1, 0, 3, 2), nil)
	testing.expect(t, oc.authorized && oc.charge == 24, "exact-charge paint admitted")
	testing.expect_value(t, dec.paint(r.st, 1, ind_demand(DKEY1, 0, 3, 3), nil).status, dec.Error.Limit)
	testing.expect_value(t, r.prov.renders, 1)
	testing.expect(t, dec.paint(r.st, 1, ind_demand(DKEY1, 0, 3, 2), nil).authorized, "hit preserved after charge limit")
	testing.expect_value(t, dec.stats(r.st).hits, u64(1))
	testing.expect_value(t, dec.destroy(r.st), dec.Error.None)
	testing.expect(t, r.up.uploads == 1 && r.up.frees == 1, "charge textures balanced at destroy")
	testing.expect(t, r.prov.acquires == r.prov.drops, "charge leases balanced at destroy")
	free(r.st)
}

@(test)
independent_mismatch_preserves_failure :: proc(t: ^testing.T) {
	// Counterexample: single-field key mismatches (id, kind, payload,
	// page) are Stale and must neither render nor clear a recorded
	// failure; only exact retry clears it.
	r: DRig
	if !ind_init(t, &r, dec.DEFAULT_LIMITS, context.allocator) {return}
	defer drig_destroy(t, &r)
	testing.expect_value(t, dec.sync(r.st, 1, []eh.Key{DKEY1}), dec.Error.None)
	r.prov.fault = 2 // render Backend
	testing.expect_value(t, dec.paint(r.st, 1, ind_demand(DKEY1), nil).status, dec.Error.Backend)
	r.prov.fault = 0
	bad_id := DKEY1
	bad_id.id = 99
	testing.expect_value(t, dec.paint(r.st, 1, ind_demand(bad_id), nil).status, dec.Error.Stale)
	bad_kind := DKEY1
	bad_kind.kind = "pdf-page"
	testing.expect_value(t, dec.paint(r.st, 1, ind_demand(bad_kind), nil).status, dec.Error.Stale)
	bad_pay := DKEY1
	bad_pay.payload = "s.pdf#pages=1-3"
	testing.expect_value(t, dec.paint(r.st, 1, ind_demand(bad_pay), nil).status, dec.Error.Stale)
	testing.expect_value(t, dec.paint(r.st, 1, ind_demand(DKEY1, 1), nil).status, dec.Error.Stale)
	testing.expect_value(t, r.prov.renders, 1)
	testing.expect_value(t, dec.paint(r.st, 1, ind_demand(DKEY1), nil).status, dec.Error.Backend)
	testing.expect_value(t, r.prov.renders, 1)
	st := dec.stats(r.st)
	testing.expect(t, st.attempts == 1 && st.hits == 0 && st.retained == 0, "mismatch counters")
	testing.expect_value(t, dec.retry(r.st, 2, DKEY1), dec.Error.Stale)
	testing.expect_value(t, dec.paint(r.st, 1, ind_demand(DKEY1), nil).status, dec.Error.Backend)
	testing.expect_value(t, dec.retry(r.st, 1, DKEY1), dec.Error.None)
	testing.expect(t, dec.paint(r.st, 1, ind_demand(DKEY1), nil).authorized, "exact retry recovers")
	testing.expect_value(t, r.prov.renders, 2)
}

@(test)
independent_empty_advance_and_payload_swap :: proc(t: ^testing.T) {
	// Replay-style ownership script: same-revision delete frees the
	// texture but keeps the tombstone mount; an empty-to-empty revision
	// advance drops that mount; a same-ID payload swap at one revision
	// releases the old texture immediately.
	r: DRig
	if !ind_init(t, &r, dec.DEFAULT_LIMITS, context.allocator) {return}
	testing.expect_value(t, dec.sync(r.st, 1, []eh.Key{DKEY1}), dec.Error.None)
	testing.expect(t, dec.paint(r.st, 1, ind_demand(DKEY1), nil).authorized, "seed paint")
	testing.expect_value(t, dec.sync(r.st, 1, nil), dec.Error.None)
	testing.expect_value(t, dec.stats(r.st).retained, u64(0))
	testing.expect_value(t, r.up.frees, 1)
	drops_before := r.prov.drops
	testing.expect_value(t, dec.sync(r.st, 2, nil), dec.Error.None)
	testing.expect_value(t, r.prov.drops, drops_before + 1)
	rev, has := dec.committed(r.st)
	testing.expect(t, has && rev == 2, "empty advance commits revision")
	testing.expect_value(t, dec.sync(r.st, 2, nil), dec.Error.None)
	testing.expect_value(t, r.prov.drops, drops_before + 1)
	testing.expect_value(t, dec.paint(r.st, 1, ind_demand(DKEY1), nil).status, dec.Error.Stale)
	testing.expect_value(t, dec.sync(r.st, 2, []eh.Key{DKEY1}), dec.Error.None)
	testing.expect(t, dec.paint(r.st, 2, ind_demand(DKEY1), nil).authorized, "paint after advance")
	testing.expect_value(t, r.prov.renders, 2)
	swapped := DKEY1
	swapped.payload = "s.pdf#pages=1-3"
	testing.expect_value(t, dec.sync(r.st, 2, []eh.Key{swapped}), dec.Error.None)
	testing.expect_value(t, r.up.frees, 2)
	testing.expect_value(t, dec.stats(r.st).retained, u64(0))
	testing.expect_value(t, dec.paint(r.st, 2, ind_demand(DKEY1), nil).status, dec.Error.Stale)
	testing.expect(t, dec.paint(r.st, 2, ind_demand(swapped), nil).authorized, "swapped payload paints")
	testing.expect_value(t, r.prov.renders, 3)
	testing.expect_value(t, dec.destroy(r.st), dec.Error.None)
	testing.expect(t, r.up.uploads == r.up.frees, "swap textures balanced")
	testing.expect(t, r.prov.acquires == r.prov.drops, "swap leases balanced")
	free(r.st)
}

@(test)
independent_prepare_duplicate_and_wrong_rev :: proc(t: ^testing.T) {
	// Counterexample: a duplicated demand inside one prepare batch must
	// render and upload once; the second copy is an exact hit on the
	// texture the first copy just admitted, never a second render.
	r: DRig
	if !ind_init(t, &r, dec.DEFAULT_LIMITS, context.allocator) {return}
	defer drig_destroy(t, &r)
	testing.expect_value(t, dec.sync(r.st, 1, []eh.Key{DKEY1, DKEY2}), dec.Error.None)
	demands := []dec.Demand{ind_demand(DKEY1), ind_demand(DKEY1), ind_demand(DKEY2)}
	outcomes := make([]dec.Outcome, 3, context.temp_allocator)
	testing.expect_value(t, dec.prepare(r.st, 1, demands, nil, outcomes), dec.Error.None)
	testing.expect(t, outcomes[0].authorized && outcomes[1].authorized && outcomes[2].authorized, "duplicate batch all authorized")
	testing.expect(t, outcomes[0].tex == outcomes[1].tex, "duplicate demand selects the same texture generation")
	testing.expect(t, outcomes[0].charge == 8 && outcomes[1].charge == 8, "duplicate outcomes report the same full charge")
	testing.expect_value(t, r.prov.renders, 2)
	st := dec.stats(r.st)
	testing.expect(t, st.attempts == 2 && st.uploads == 2 && st.hits == 1 && st.retained == 16, "duplicate batch counters")
	// A wrong-revision batch authorizes nothing and renders nothing;
	// prepare itself still succeeds with per-demand Stale outcomes.
	one := []dec.Demand{ind_demand(DKEY1)}
	one_out := make([]dec.Outcome, 1, context.temp_allocator)
	testing.expect_value(t, dec.prepare(r.st, 9, one, nil, one_out), dec.Error.None)
	testing.expect_value(t, one_out[0].status, dec.Error.Stale)
	testing.expect(t, !one_out[0].authorized, "wrong rev authorizes nothing")
	testing.expect_value(t, r.prov.renders, 2)
	testing.expect_value(t, dec.stats(r.st).hits, u64(1))
	// The retained hit is untouched by the stale batch.
	testing.expect(t, dec.paint(r.st, 1, ind_demand(DKEY1), nil).authorized, "hit survives stale batch")
	testing.expect_value(t, r.prov.renders, 2)
}

@(test)
independent_upload_failure_releases_prior_texture :: proc(t: ^testing.T) {
	// Counterexample against stale display: a size-miss paint evicts the
	// prior texture before rendering, so an upload failure leaves no
	// retained texture (and no stale hit), keeps the warm mount, and
	// records GPU until exact retry.
	r: DRig
	if !ind_init(t, &r, dec.DEFAULT_LIMITS, context.allocator) {return}
	testing.expect_value(t, dec.sync(r.st, 1, []eh.Key{DKEY1}), dec.Error.None)
	testing.expect(t, dec.paint(r.st, 1, ind_demand(DKEY1), nil).authorized, "seed paint")
	testing.expect_value(t, r.up.uploads, 1)
	r.up.fail = true
	oc := dec.paint(r.st, 1, ind_demand(DKEY1, 0, 1, 1), nil)
	testing.expect_value(t, oc.status, dec.Error.GPU)
	testing.expect(t, !oc.authorized, "upload failure publishes nothing")
	testing.expect_value(t, r.up.frees, 1)
	testing.expect_value(t, dec.stats(r.st).retained, u64(0))
	testing.expect_value(t, r.prov.drops, 0)
	// Suppressed exact repaint makes no further upload attempt.
	calls_before := r.up.calls
	testing.expect_value(t, dec.paint(r.st, 1, ind_demand(DKEY1, 0, 1, 1), nil).status, dec.Error.GPU)
	testing.expect_value(t, r.up.calls, calls_before)
	r.up.fail = false
	testing.expect_value(t, dec.retry(r.st, 1, DKEY1), dec.Error.None)
	oc2 := dec.paint(r.st, 1, ind_demand(DKEY1, 0, 1, 1), nil)
	testing.expect(t, oc2.authorized && oc2.charge == 4, "retry after upload failure")
	testing.expect_value(t, r.up.uploads, 2)
	testing.expect_value(t, r.prov.renders, 3)
	testing.expect_value(t, dec.destroy(r.st), dec.Error.None)
	testing.expect(t, r.up.uploads == r.up.frees, "upload-failure textures balanced")
	testing.expect(t, r.prov.acquires == r.prov.drops, "upload-failure leases balanced")
	free(r.st)
}

@(test)
independent_alloc_sweep_same_rev_delete :: proc(t: ^testing.T) {
	// Failing a same-revision delete sync at every allocation point must
	// either roll back fully (both rows, both textures still hit) or
	// commit cleanly (deleted row gone and Stale, survivor still hits),
	// with balanced ownership either way.
	both := []eh.Key{DKEY1, DKEY2}
	for fail_at in 1 ..= 20 {
		r: DRig
		fa := Fail_Alloc{backing = context.allocator}
		if !ind_init(t, &r, dec.DEFAULT_LIMITS, runtime.Allocator{fail_proc, &fa}) {return}
		testing.expect_value(t, dec.sync(r.st, 1, both), dec.Error.None)
		testing.expect(t, dec.paint(r.st, 1, ind_demand(DKEY1), nil).authorized, "delete sweep seed k1")
		testing.expect(t, dec.paint(r.st, 1, ind_demand(DKEY2), nil).authorized, "delete sweep seed k2")
		fa.nonzero = 0
		fa.fail_at = fail_at
		e := dec.sync(r.st, 1, []eh.Key{DKEY1})
		fa.fail_at = 0
		renders_before := r.prov.renders
		if e == .None {
			testing.expect_value(t, dec.row_count(r.st), 1)
			testing.expect_value(t, dec.stats(r.st).retained, u64(8))
			testing.expect_value(t, dec.paint(r.st, 1, ind_demand(DKEY2), nil).status, dec.Error.Stale)
			testing.expect(t, dec.paint(r.st, 1, ind_demand(DKEY1), nil).authorized, "committed survivor hits")
		} else {
			testing.expect_value(t, e, dec.Error.Out_Of_Memory)
			testing.expect_value(t, dec.row_count(r.st), 2)
			testing.expect_value(t, dec.stats(r.st).retained, u64(16))
			testing.expect(t, dec.paint(r.st, 1, ind_demand(DKEY2), nil).authorized, "rolled-back deleted row still hits")
		}
		testing.expect_value(t, r.prov.renders, renders_before)
		testing.expect_value(t, dec.destroy(r.st), dec.Error.None)
		testing.expect(t, r.prov.acquires == r.prov.drops, "delete sweep leases balanced")
		testing.expect(t, r.up.uploads == r.up.frees, "delete sweep textures balanced")
		free(r.st)
	}
}

@(test)
independent_cancel_during_render_clears_record :: proc(t: ^testing.T) {
	// Counterexample: a fresh admissible miss supersedes the recorded
	// failure before rendering, so a cancellation delivered during that
	// render leaves no record behind; the same demand then paints
	// without retry. (The exact failed demand stays suppressed; only a
	// different admissible raster reaches the renderer.)
	r: DRig
	if !ind_init(t, &r, dec.DEFAULT_LIMITS, context.allocator) {return}
	defer drig_destroy(t, &r)
	testing.expect_value(t, dec.sync(r.st, 1, []eh.Key{DKEY1}), dec.Error.None)
	r.prov.fault = 2 // render Backend
	testing.expect_value(t, dec.paint(r.st, 1, ind_demand(DKEY1), nil).status, dec.Error.Backend)
	testing.expect_value(t, r.prov.renders, 1)
	r.prov.fault = 3 // cancel during render
	tok, _ := page.cancel_token_create()
	testing.expect_value(t, dec.paint(r.st, 1, ind_demand(DKEY1, 0, 1, 1), &tok).status, dec.Error.Cancelled)
	page.cancel_token_release(&tok)
	testing.expect_value(t, r.prov.renders, 2)
	r.prov.fault = 0
	oc := dec.paint(r.st, 1, ind_demand(DKEY1, 0, 1, 1), nil)
	testing.expect(t, oc.authorized && oc.charge == 4, "cancel during render cleared the superseded record")
	testing.expect_value(t, r.prov.renders, 3)
	st := dec.stats(r.st)
	testing.expect(t, st.attempts == 3 && st.hits == 0 && st.uploads == 1 && st.retained == 4, "cancel-clear counters")
}

@(test)
independent_same_rev_reorder_preserves_state :: proc(t: ^testing.T) {
	// Counterexample: a same-revision sync that only reorders keys is
	// not keys_unchanged, so it stages and commits through report; the
	// transfer must carry both the live texture and the recorded
	// failure to the reordered rows (hit stays a hit, suppressed
	// failure stays suppressed, nothing re-renders).
	r: DRig
	if !ind_init(t, &r, dec.DEFAULT_LIMITS, context.allocator) {return}
	defer drig_destroy(t, &r)
	testing.expect_value(t, dec.sync(r.st, 1, []eh.Key{DKEY1, DKEY2}), dec.Error.None)
	testing.expect(t, dec.paint(r.st, 1, ind_demand(DKEY1), nil).authorized, "reorder seed hit")
	r.prov.fault = 2 // render Backend
	testing.expect_value(t, dec.paint(r.st, 1, ind_demand(DKEY2), nil).status, dec.Error.Backend)
	r.prov.fault = 0
	testing.expect_value(t, r.prov.renders, 2)
	testing.expect_value(t, dec.sync(r.st, 1, []eh.Key{DKEY2, DKEY1}), dec.Error.None)
	testing.expect(t, dec.paint(r.st, 1, ind_demand(DKEY1), nil).authorized, "texture survives reorder")
	testing.expect_value(t, dec.paint(r.st, 1, ind_demand(DKEY2), nil).status, dec.Error.Backend)
	testing.expect_value(t, r.prov.renders, 2)
	st := dec.stats(r.st)
	testing.expect(t, st.attempts == 2 && st.hits == 1 && st.retained == 8 && st.rows == 2, "reorder counters")
}

@(test)
independent_set_page_clears_failure :: proc(t: ^testing.T) {
	// Counterexample: changing the selected page clears the row's
	// failure record (and texture), so the new page paints without
	// retry; changing back likewise re-renders instead of reviving
	// the old record or texture.
	r: DRig
	if !ind_init(t, &r, dec.DEFAULT_LIMITS, context.allocator) {return}
	defer drig_destroy(t, &r)
	testing.expect_value(t, dec.sync(r.st, 1, []eh.Key{DKEY1}), dec.Error.None)
	r.prov.fault = 2 // render Backend
	testing.expect_value(t, dec.paint(r.st, 1, ind_demand(DKEY1), nil).status, dec.Error.Backend)
	r.prov.fault = 0
	testing.expect_value(t, dec.set_page(r.st, 1, DKEY1, 1), dec.Error.None)
	testing.expect(t, dec.paint(r.st, 1, ind_demand(DKEY1, 1), nil).authorized, "new page paints without retry")
	testing.expect_value(t, r.prov.renders, 2)
	testing.expect_value(t, dec.set_page(r.st, 1, DKEY1, 0), dec.Error.None)
	testing.expect_value(t, r.up.frees, 1)
	testing.expect(t, dec.paint(r.st, 1, ind_demand(DKEY1), nil).authorized, "return to page zero re-renders")
	testing.expect_value(t, r.prov.renders, 3)
	st := dec.stats(r.st)
	testing.expect(t, st.attempts == 3 && st.hits == 0 && st.uploads == 2 && st.retained == 8, "set_page-clear counters")
}

@(test)
independent_lower_revision_atomic_and_eviction_mounts :: proc(t: ^testing.T) {
	// Revision zero as a first sync and any lower revision afterwards
	// are Stale before staging: no acquires, no row or texture change,
	// and the committed texture still hits.
	r: DRig
	if !ind_init(t, &r, dec.DEFAULT_LIMITS, context.allocator) {return}
	defer drig_destroy(t, &r)
	testing.expect_value(t, dec.sync(r.st, 0, []eh.Key{DKEY1}), dec.Error.Stale)
	_, has0 := dec.committed(r.st)
	testing.expect(t, !has0 && dec.row_count(r.st) == 0 && r.prov.acquires == 0, "zero first revision commits nothing")
	testing.expect_value(t, dec.sync(r.st, 2, []eh.Key{DKEY1}), dec.Error.None)
	testing.expect(t, dec.paint(r.st, 1, ind_demand(DKEY1), nil).status == dec.Error.Stale, "wrong rev paint stale")
	testing.expect(t, dec.paint(r.st, 2, ind_demand(DKEY1), nil).authorized, "rev two paint")
	testing.expect_value(t, dec.sync(r.st, 1, []eh.Key{DKEY1, DKEY2}), dec.Error.Stale)
	rev, has := dec.committed(r.st)
	testing.expect(t, has && rev == 2 && dec.row_count(r.st) == 1 && dec.stats(r.st).retained == 8, "lower revision changes nothing")
	testing.expect_value(t, r.prov.acquires, 1)
	testing.expect(t, dec.paint(r.st, 2, ind_demand(DKEY1), nil).authorized, "hit survives lower revision")
	testing.expect_value(t, r.prov.renders, 1)
	// Eviction releases textures only: mounts (leases) stay acquired,
	// so re-painting an evicted key re-renders warm with no new lease.
	q: DRig
	lim := dec.Limits{max_keys = 64, max_payload = 4096, max_bytes = 16}
	if !ind_init(t, &q, lim, context.allocator) {return}
	defer drig_destroy(t, &q)
	testing.expect_value(t, dec.sync(q.st, 1, []eh.Key{DKEY1, DKEY2, DKEY3}), dec.Error.None)
	testing.expect(t, dec.paint(q.st, 1, ind_demand(DKEY1), nil).authorized, "mount seed k1")
	testing.expect(t, dec.paint(q.st, 1, ind_demand(DKEY2), nil).authorized, "mount seed k2")
	testing.expect(t, dec.paint(q.st, 1, ind_demand(DKEY3), nil).authorized, "k3 evicts k1 texture")
	testing.expect(t, q.prov.acquires == 3 && q.prov.drops == 0, "eviction keeps every mount")
	testing.expect(t, dec.paint(q.st, 1, ind_demand(DKEY1), nil).authorized, "evicted key re-renders warm")
	testing.expect_value(t, q.prov.renders, 4)
	testing.expect(t, q.prov.acquires == 3 && q.prov.drops == 0, "warm re-render takes no new lease")
}

@(test)
independent_stale_retry_preserves_failure :: proc(t: ^testing.T) {
	// A retry from an old revision must not erase the current failure.
	r: DRig
	if !ind_init(t, &r, dec.DEFAULT_LIMITS, context.allocator) {return}
	defer drig_destroy(t, &r)
	testing.expect_value(t, dec.sync(r.st, 2, []eh.Key{DKEY1}), dec.Error.None)
	r.prov.fault = 2
	testing.expect_value(t, dec.paint(r.st, 2, ind_demand(DKEY1), nil).status, dec.Error.Backend)
	r.prov.fault = 0
	testing.expect_value(t, dec.retry(r.st, 1, DKEY1), dec.Error.Stale)
	testing.expect_value(t, dec.paint(r.st, 2, ind_demand(DKEY1), nil).status, dec.Error.Backend)
	testing.expect_value(t, r.prov.renders, 1)
	testing.expect_value(t, dec.retry(r.st, 2, DKEY1), dec.Error.None)
	testing.expect(t, dec.paint(r.st, 2, ind_demand(DKEY1), nil).authorized, "current retry recovers")
	testing.expect_value(t, r.prov.renders, 2)
}

@(test)
independent_stale_visibility_preserves_warm_texture :: proc(t: ^testing.T) {
	r: DRig
	if !ind_init(t, &r, dec.DEFAULT_LIMITS, context.allocator) {return}
	defer drig_destroy(t, &r)
	testing.expect_value(t, dec.sync(r.st, 2, []eh.Key{DKEY1}), dec.Error.None)
	first := dec.paint(r.st, 2, ind_demand(DKEY1), nil)
	testing.expect(t, first.authorized, "warm texture published")
	testing.expect_value(t, dec.sync(r.st, 1, []eh.Key{}), dec.Error.Stale)
	again := dec.paint(r.st, 2, ind_demand(DKEY1), nil)
	testing.expect(t, again.authorized && again.tex == first.tex, "stale deletion preserves texture identity")
	testing.expect_value(t, r.prov.renders, 1)
	testing.expect_value(t, r.up.frees, 0)
}
