#+test
package decision

import "base:runtime"
import "core:testing"
import eh "../../element_host"
import page "../../page"

Release_Cancel_Rig :: struct {
	token: ^page.Cancel_Token,
	offer: int,
	calls, releases: int,
	released: rawptr,
}

release_cancel_upload :: proc(user: rawptr, width, height: int, pixels: []u8) -> (rawptr, bool) {
	r := (^Release_Cancel_Rig)(user)
	r.calls += 1
	return rawptr(&r.offer), false
}

release_cancel_release :: proc(user: rawptr, tex: rawptr) {
	r := (^Release_Cancel_Rig)(user)
	r.releases += 1
	r.released = tex
	page.cancel_token_cancel(r.token^)
}

@(test)
independent_release_cancellation_preserves_upload_verdict :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(t, &r)
	tok, _ := page.cancel_token_create()
	defer page.cancel_token_release(&tok)
	fault := Release_Cancel_Rig{token = &tok}
	r.st.upload_user = &fault
	r.st.upload = release_cancel_upload
	r.st.release_tex = release_cancel_release
	testing.expect_value(t, sync(r.st, 1, []eh.Key{KEY1}), Error.None)
	oc := paint(r.st, 1, demand(KEY1), &tok)
	testing.expect_value(t, oc.status, Error.GPU)
	testing.expect(t, !oc.authorized && oc.tex == nil && oc.charge == 0, "failed offer never published")
	testing.expect(t, fault.calls == 1 && fault.releases == 1 && fault.released == rawptr(&fault.offer), "offered reference released exactly once")
	testing.expect(t, page.cancel_token_is_cancelled(tok), "release callback cancelled token")
	testing.expect_value(t, paint(r.st, 1, demand(KEY1), nil).status, Error.GPU)
	testing.expect(t, fault.calls == 1 && r.prov.renders == 1, "clear token sees persistent upload failure")
	testing.expect_value(t, retry(r.st, 1, KEY1), Error.None)
	again := paint(r.st, 1, demand(KEY1), nil)
	testing.expect(t, again.status == .GPU && !again.authorized && again.tex == nil && again.charge == 0, "retry attempts a fresh upload without publishing its failed offer")
	testing.expect(t, fault.calls == 2 && fault.releases == 2 && fault.released == rawptr(&fault.offer), "each failed offer is released once")
	testing.expect_value(t, destroy(r.st), Error.None)
	testing.expect_value(t, destroy(r.st), Error.None)
	testing.expect(t, fault.releases == 2 && r.prov.acquires == r.prov.drops, "repeated teardown balanced")
}

// Independent tests added by the test step for the headless decision core
// (run with `odin test odin/pdf_bridge/decision`). Expectations are
// derived by hand from design.md; helpers come from decision_test.odin.

INDKEY3 :: eh.Key{id = 9, kind = "pdf-book", payload = "s.pdf#pages=1-2"}

@(test)
independent_warm_cancel_preserves_resident :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(t, &r)
	tok, _ := page.cancel_token_create()
	defer page.cancel_token_release(&tok)
	testing.expect_value(t, sync(r.st, 1, []eh.Key{KEY1}), Error.None)
	first := paint(r.st, 1, demand(KEY1), nil)
	testing.expect(t, first.authorized && first.tex != nil, "seed resident")
	page.cancel_token_cancel(tok)
	cancelled := paint(r.st, 1, demand(KEY1), &tok)
	testing.expect(t, cancelled.status == .Cancelled && !cancelled.authorized, "cancelled hit is not published")
	again := paint(r.st, 1, demand(KEY1), nil)
	testing.expect(t, again.authorized && again.tex == first.tex, "clear demand reuses exact resident")
	testing.expect(t, r.prov.renders == 1 && r.up.uploads == 1 && r.up.frees == 0, "cancellation causes no resource churn")
	testing.expect_value(t, destroy(r.st), Error.None)
	testing.expect(t, r.prov.acquires == r.prov.drops && r.up.uploads == r.up.frees, "teardown balances ownership")
}

@(test)
independent_precancelled_cold_demand_recovers :: proc(t: ^testing.T) {
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(t, &r)
	tok, _ := page.cancel_token_create()
	defer page.cancel_token_release(&tok)
	page.cancel_token_cancel(tok)
	testing.expect_value(t, sync(r.st, 1, []eh.Key{KEY1}), Error.None)
	cancelled := paint(r.st, 1, demand(KEY1), &tok)
	testing.expect(t, cancelled.status == .Cancelled && !cancelled.authorized && cancelled.tex == nil, "cancelled demand publishes nothing")
	testing.expect(t, r.prov.renders == 0 && r.up.uploads == 0, "pre-cancellation avoids work")
	recovered := paint(r.st, 1, demand(KEY1), nil)
	testing.expect(t, recovered.authorized && recovered.tex != nil && recovered.charge == 8, "clear demand recovers without retry")
	testing.expect(t, r.prov.renders == 1 && r.up.uploads == 1, "recovery performs one upload")
	testing.expect_value(t, destroy(r.st), Error.None)
	testing.expect(t, r.up.uploads == r.up.frees && r.prov.acquires == r.prov.drops, "recovery teardown balances ownership")
}

@(test)
independent_limits_and_zero_nil :: proc(t: ^testing.T) {
	testing.expect(t, limits_valid(DEFAULT_LIMITS), "default limits valid")
	testing.expect(t, limits_valid(Limits{max_keys = 64, max_payload = 4096, max_bytes = MAX_BYTES}), "max limits valid")
	testing.expect(t, !limits_valid(Limits{max_keys = 0, max_payload = 4096, max_bytes = MAX_BYTES}), "zero keys")
	testing.expect(t, !limits_valid(Limits{max_keys = 65, max_payload = 4096, max_bytes = MAX_BYTES}), "65 keys")
	testing.expect(t, !limits_valid(Limits{max_keys = 64, max_payload = -1, max_bytes = MAX_BYTES}), "negative payload")
	testing.expect(t, !limits_valid(Limits{max_keys = 64, max_payload = 4096, max_bytes = MAX_BYTES + 1}), "bytes over max")
	// Nil owner.
	testing.expect_value(t, paint(nil, 1, demand(KEY1), nil).status, Error.Invalid)
	testing.expect_value(t, sync(nil, 1, nil), Error.Invalid)
	testing.expect_value(t, set_visible(nil, 1, true), Error.Invalid)
	testing.expect_value(t, set_page(nil, 1, KEY1, 0), Error.Invalid)
	testing.expect_value(t, retry(nil, 1, KEY1), Error.Invalid)
	testing.expect_value(t, destroy(nil), Error.Invalid)
	testing.expect(t, !stats(nil).live, "nil stats")
	// Zero owner.
	z := new(State)
	defer free(z)
	testing.expect_value(t, paint(z, 1, demand(KEY1), nil).status, Error.Closed)
	testing.expect_value(t, sync(z, 1, []eh.Key{KEY1}), Error.Closed)
	testing.expect_value(t, destroy(z), Error.None)
	testing.expect_value(t, destroy(z), Error.None)
}

@(test)
independent_dim_limits_record_nothing :: proc(t: ^testing.T) {
	// Size and full-charge Limit outcomes precede suppression and never
	// create a failure record: a later admissible demand renders.
	r: Rig
	lim := Limits{max_keys = 64, max_payload = 4096, max_bytes = 8}
	if !rig_init(t, &r, lim) {return}
	defer rig_destroy(t, &r)
	testing.expect_value(t, sync(r.st, 1, []eh.Key{KEY1}), Error.None)
	testing.expect_value(t, paint(r.st, 1, demand(KEY1, 0, 0, 1), nil).status, Error.Limit)
	testing.expect_value(t, paint(r.st, 1, demand(KEY1, 0, -1, 1), nil).status, Error.Limit)
	testing.expect_value(t, paint(r.st, 1, demand(KEY1, 0, 4097, 1), nil).status, Error.Limit)
	testing.expect_value(t, paint(r.st, 1, demand(KEY1, 0, 3, 1), nil).status, Error.Limit)
	testing.expect_value(t, paint(r.st, 1, demand(KEY1, 0, 4096, 4096), nil).status, Error.Limit)
	testing.expect_value(t, r.prov.renders, 0)
	testing.expect_value(t, stats(r.st).attempts, u64(0))
	oc := paint(r.st, 1, demand(KEY1), nil)
	testing.expect(t, oc.authorized && oc.charge == 8, "admissible paint after limits")
	testing.expect_value(t, r.prov.renders, 1)
	// A Limit after success preserves the retained texture (still a hit).
	testing.expect_value(t, paint(r.st, 1, demand(KEY1, 0, 4097, 1), nil).status, Error.Limit)
	testing.expect(t, paint(r.st, 1, demand(KEY1), nil).authorized, "hit preserved after limit")
	testing.expect_value(t, r.prov.renders, 1)
}

@(test)
independent_exact_cap_eviction :: proc(t: ^testing.T) {
	r: Rig
	lim := Limits{max_keys = 64, max_payload = 4096, max_bytes = 16}
	if !rig_init(t, &r, lim) {return}
	defer rig_destroy(t, &r)
	keys := []eh.Key{KEY1, KEY2, INDKEY3}
	testing.expect_value(t, sync(r.st, 1, keys), Error.None)
	testing.expect(t, paint(r.st, 1, demand(KEY1), nil).authorized, "k1")
	testing.expect(t, paint(r.st, 1, demand(KEY2), nil).authorized, "k2 fills cap")
	testing.expect_value(t, stats(r.st).retained, u64(16))
	testing.expect(t, paint(r.st, 1, demand(INDKEY3), nil).authorized, "k3 evicts k1")
	testing.expect_value(t, r.up.frees, 1)
	testing.expect_value(t, stats(r.st).retained, u64(16))
	demands := []Demand{demand(KEY1), demand(INDKEY3), demand(KEY2)}
	outcomes := make([]Outcome, 3, context.temp_allocator)
	testing.expect_value(t, prepare(r.st, 1, demands, nil, outcomes), Error.None)
	testing.expect_value(t, outcomes[0].status, Error.Limit)
	testing.expect(t, outcomes[1].authorized && outcomes[2].authorized, "pinned hits kept")
	testing.expect_value(t, r.up.frees, 1)
}

@(test)
independent_oversize_preserves_exact_cap_resident :: proc(t: ^testing.T) {
	// An inadmissible request must not evict the sole exact-cap resident.
	r: Rig
	lim := Limits{max_keys = 64, max_payload = 4096, max_bytes = 8}
	if !rig_init(t, &r, lim) {return}
	defer rig_destroy(t, &r)
	testing.expect_value(t, sync(r.st, 1, []eh.Key{KEY1, KEY2}), Error.None)
	first := paint(r.st, 1, demand(KEY1), nil)
	testing.expect(t, first.authorized && first.charge == 8, "resident fills cap")
	testing.expect_value(t, paint(r.st, 1, demand(KEY2, 0, 3, 1), nil).status, Error.Limit)
	again := paint(r.st, 1, demand(KEY1), nil)
	testing.expect(t, again.authorized && again.tex == first.tex && again.charge == 8, "same resident survives oversized request")
	testing.expect(t, r.prov.renders == 1 && r.up.uploads == 1 && r.up.frees == 0, "no resource churn")
	st := stats(r.st)
	testing.expect(t, st.attempts == 1 && st.hits == 1 && st.retained == 8, "exact-cap counters")
}

@(test)
independent_alloc_sweep_with_prior_state :: proc(t: ^testing.T) {
	keys := []eh.Key{KEY1, KEY2}
	for fail_at in 1 ..= 28 {
		r: Rig
		fa := Fail_Alloc{backing = context.allocator}
		if !rig_init(t, &r, DEFAULT_LIMITS, runtime.Allocator{fail_proc, &fa}) {return}
		testing.expect_value(t, sync(r.st, 1, keys), Error.None)
		testing.expect(t, paint(r.st, 1, demand(KEY1), nil).authorized, "seed paint")
		fa.nonzero = 0
		fa.fail_at = fail_at
		e := sync(r.st, 2, keys)
		rev, has := committed(r.st)
		if e == .None {
			testing.expect(t, has && rev == 2 && stats(r.st).retained == 0, "sweep commit")
		} else {
			testing.expect_value(t, e, Error.Out_Of_Memory)
			testing.expect(t, has && rev == 1 && stats(r.st).retained == 8, "sweep rollback")
			fa.fail_at = 0
			renders_before := r.prov.renders
			testing.expect(t, paint(r.st, 1, demand(KEY1), nil).authorized, "rolled-back hit")
			testing.expect_value(t, r.prov.renders, renders_before)
		}
		fa.fail_at = 0
		testing.expect_value(t, destroy(r.st), Error.None)
		testing.expect(t, r.prov.acquires == r.prov.drops, "sweep leases balanced")
		testing.expect(t, r.up.uploads == r.up.frees, "sweep textures balanced")
		free(r.st)
	}
}

@(test)
independent_replay_script_core :: proc(t: ^testing.T) {
	// Hand-derived script: miss, hit, page change, delete/undo, hidden,
	// revision retirement. Counters asserted exactly at the end.
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(t, &r)
	both := []eh.Key{KEY1, KEY2}
	testing.expect_value(t, sync(r.st, 1, both), Error.None)
	testing.expect(t, paint(r.st, 1, demand(KEY1), nil).authorized, "k1 miss")
	testing.expect(t, paint(r.st, 1, demand(KEY1), nil).authorized, "k1 hit")
	testing.expect_value(t, set_page(r.st, 1, KEY2, 1), Error.None)
	testing.expect_value(t, paint(r.st, 1, demand(KEY2, 0), nil).status, Error.Stale)
	testing.expect(t, paint(r.st, 1, demand(KEY2, 1), nil).authorized, "k2 page1")
	testing.expect_value(t, stats(r.st).retained, u64(16))
	testing.expect_value(t, sync(r.st, 1, []eh.Key{KEY1}), Error.None)
	testing.expect_value(t, stats(r.st).retained, u64(8))
	testing.expect_value(t, sync(r.st, 1, both), Error.None)
	testing.expect(t, paint(r.st, 1, demand(KEY1), nil).authorized, "k1 hit after delete")
	testing.expect_value(t, r.prov.renders, 2)
	testing.expect(t, paint(r.st, 1, demand(KEY2, 0), nil).authorized, "k2 undo re-render")
	testing.expect_value(t, r.prov.acquires, 2)
	testing.expect_value(t, set_visible(r.st, 1, false), Error.None)
	testing.expect_value(t, paint(r.st, 1, demand(KEY1), nil).status, Error.Hidden)
	testing.expect_value(t, set_visible(r.st, 1, true), Error.None)
	testing.expect_value(t, sync(r.st, 2, both), Error.None)
	testing.expect_value(t, stats(r.st).retained, u64(0))
	testing.expect(t, paint(r.st, 2, demand(KEY1), nil).authorized, "k1 rev2")
	st := stats(r.st)
	testing.expect(t, st.attempts == 4 && st.hits == 2 && st.uploads == 4 && st.retained == 8, "replay counters")
	testing.expect_value(t, r.prov.renders, 4)
}

@(test)
independent_mismatch_preserves_failure_core :: proc(t: ^testing.T) {
	// Counterexample: single-field mismatches are Stale, render nothing
	// and leave the recorded failure intact; only exact retry clears it.
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(t, &r)
	testing.expect_value(t, sync(r.st, 1, []eh.Key{KEY1}), Error.None)
	r.prov.fault = .Render
	testing.expect_value(t, paint(r.st, 1, demand(KEY1), nil).status, Error.Backend)
	r.prov.fault = .None
	bad_id := KEY1
	bad_id.id = 99
	testing.expect_value(t, paint(r.st, 1, demand(bad_id), nil).status, Error.Stale)
	bad_kind := KEY1
	bad_kind.kind = "pdf-page"
	testing.expect_value(t, paint(r.st, 1, demand(bad_kind), nil).status, Error.Stale)
	bad_pay := KEY1
	bad_pay.payload = "s.pdf#pages=1-3"
	testing.expect_value(t, paint(r.st, 1, demand(bad_pay), nil).status, Error.Stale)
	testing.expect_value(t, paint(r.st, 1, demand(KEY1, 1), nil).status, Error.Stale)
	testing.expect_value(t, r.prov.renders, 1)
	testing.expect_value(t, paint(r.st, 1, demand(KEY1), nil).status, Error.Backend)
	testing.expect_value(t, r.prov.renders, 1)
	st := stats(r.st)
	testing.expect(t, st.attempts == 1 && st.hits == 0 && st.retained == 0, "mismatch counters")
	testing.expect_value(t, retry(r.st, 2, KEY1), Error.Stale)
	testing.expect_value(t, paint(r.st, 1, demand(KEY1), nil).status, Error.Backend)
	testing.expect_value(t, retry(r.st, 1, KEY1), Error.None)
	testing.expect(t, paint(r.st, 1, demand(KEY1), nil).authorized, "exact retry recovers")
	testing.expect_value(t, r.prov.renders, 2)
}

@(test)
independent_set_page_clears_failure_core :: proc(t: ^testing.T) {
	// Changing the selected page clears the failure record: the new
	// page paints with no retry, and changing back re-renders.
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(t, &r)
	testing.expect_value(t, sync(r.st, 1, []eh.Key{KEY1}), Error.None)
	r.prov.fault = .Render
	testing.expect_value(t, paint(r.st, 1, demand(KEY1), nil).status, Error.Backend)
	r.prov.fault = .None
	testing.expect_value(t, set_page(r.st, 1, KEY1, 1), Error.None)
	testing.expect(t, paint(r.st, 1, demand(KEY1, 1), nil).authorized, "new page paints without retry")
	testing.expect_value(t, r.prov.renders, 2)
	testing.expect_value(t, set_page(r.st, 1, KEY1, 0), Error.None)
	testing.expect_value(t, r.up.frees, 1)
	testing.expect(t, paint(r.st, 1, demand(KEY1), nil).authorized, "page zero re-renders")
	testing.expect_value(t, r.prov.renders, 3)
	st := stats(r.st)
	testing.expect(t, st.attempts == 3 && st.hits == 0 && st.uploads == 2 && st.retained == 8, "set_page-clear counters")
}

@(test)
independent_lower_rev_and_reorder_core :: proc(t: ^testing.T) {
	// Zero first revision and lower revisions are Stale before staging
	// (no acquires, texture intact); a same-revision reorder commits
	// and transfers both the texture and the recorded failure.
	r: Rig
	if !rig_init(t, &r) {return}
	defer rig_destroy(t, &r)
	testing.expect_value(t, sync(r.st, 0, []eh.Key{KEY1}), Error.Stale)
	_, has0 := committed(r.st)
	testing.expect(t, !has0 && r.prov.acquires == 0, "zero first revision commits nothing")
	testing.expect_value(t, sync(r.st, 2, []eh.Key{KEY1, KEY2}), Error.None)
	testing.expect(t, paint(r.st, 2, demand(KEY1), nil).authorized, "rev two seed")
	r.prov.fault = .Render
	testing.expect_value(t, paint(r.st, 2, demand(KEY2), nil).status, Error.Backend)
	r.prov.fault = .None
	testing.expect_value(t, sync(r.st, 1, []eh.Key{KEY1}), Error.Stale)
	rev, has := committed(r.st)
	testing.expect(t, has && rev == 2 && stats(r.st).retained == 8 && stats(r.st).rows == 2, "lower revision changes nothing")
	testing.expect_value(t, sync(r.st, 2, []eh.Key{KEY2, KEY1}), Error.None)
	testing.expect(t, paint(r.st, 2, demand(KEY1), nil).authorized, "texture survives reorder")
	testing.expect_value(t, paint(r.st, 2, demand(KEY2), nil).status, Error.Backend)
	testing.expect_value(t, r.prov.renders, 2)
	st := stats(r.st)
	testing.expect(t, st.attempts == 2 && st.hits == 1 && st.retained == 8, "reorder counters")
}

