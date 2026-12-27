#+test
#+build darwin
package catalog_view

// Regression tests for the Retry 9 and Retry 10 fixes. Same headless cache, real registry and
// real worker as view_test.odin. No GPU evidence is produced here.

import "base:intrinsics"
import "core:testing"
import "core:os"
import "core:fmt"
import "core:time"
import "core:math"
import grid "../page_catalog"
import page "../page"
import pc "../pdf_cache"
import rd "../pdf_reader"

// A cancelled logical job may still have a physical result in flight. Wait
// for the registry to consume that result before expecting another dispatch.
@(private = "file")
wait_cancelled_result :: proc(t: ^testing.T, e: ^Env) -> bool {
	start := time.tick_now()
	for {
		n, res := rd.registry_poll(&e.reg)
		if !testing.expect_value(t, res, page.Resource_Error.None) {return false}
		if n > 0 {return true}
		if time.tick_since(start) > 10*time.Second {
			testing.expect(t, false, "cancelled physical result was not processed")
			return false
		}
		time.sleep(time.Millisecond)
	}
}

// Host-owned frame capabilities can be aborted without another view mutation.
// Observation must not count the stale entry retained for lazy pruning.
@(test)
test_snapshot_counts_only_live_frames :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {return}
	defer close(h)
	frame, err := prepare(h, nil)
	if !testing.expect_value(t, err, Error.None) {return}
	before, serr := snapshot(h)
	if !testing.expect_value(t, serr, Error.None) {return}
	testing.expect_value(t, before.live_frames, 1)
	if !testing.expect(t, rd.frame_abort(frame), "host aborts frame") {return}
	after, aerr := snapshot(h)
	if !testing.expect_value(t, aerr, Error.None) {return}
	testing.expect_value(t, after.live_frames, 0)
}

// Deferred metadata cannot be refreshed while the pane has zero width.
// Repeating that viewport must not manufacture a repaint.
@(test)
test_identical_zero_width_viewport_stays_clean :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {return}
	defer close(h)
	pane := PANE
	pane.width = 0
	if !testing.expect_value(t, set_viewport(h, pane, target_params()), Error.None) {return}
	_, _ = take_dirty(h)
	if !testing.expect_value(t, set_viewport(h, pane, target_params()), Error.None) {return}
	dirty, err := take_dirty(h)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, !dirty, "unchanged zero-width viewport stays clean")
}

// A visible consumer with no stored keys contributes nothing to the cache union.
@(test)
test_demand_active_tracks_published_keys :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {return}
	defer close(h)
	before, err := snapshot(h)
	if !testing.expect_value(t, err, Error.None) {return}
	testing.expect_value(t, len(before.published_demand), 0)
	testing.expect(t, !before.demand_active, "visible empty consumer contributes no keys")
	frame, perr := prepare(h, nil)
	if !testing.expect_value(t, perr, Error.None) {return}
	if !testing.expect(t, rd.frame_abort(frame), "frame is releasable") {return}
	after, aerr := snapshot(h)
	if !testing.expect_value(t, aerr, Error.None) {return}
	testing.expect(t, len(after.published_demand) > 0 && after.demand_active, "published keys contribute to union")
}

// A repeated viewport while hidden must not turn a clean view dirty merely
// because its metadata was intentionally deferred. Showing refreshes it.
@(test)
test_identical_hidden_viewport_does_not_repaint :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {return}
	defer close(h)
	if !testing.expect_value(t, set_visible(h, false), Error.None) {return}
	// Change geometry while hidden so the layout deliberately uses fallback metadata.
	pane := PANE
	pane.width += 1
	if !testing.expect_value(t, set_viewport(h, pane, target_params()), Error.None) {return}
	_, _ = take_dirty(h)
	if !testing.expect_value(t, set_viewport(h, pane, target_params()), Error.None) {return}
	dirty, err := take_dirty(h)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, !dirty, "unchanged hidden viewport stays clean")
	if !testing.expect_value(t, set_visible(h, true), Error.None) {return}
	dirty, err = take_dirty(h)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, dirty, "show requests repaint and metadata refresh")
}

// The inherited clip determines priority while the whole window remains wanted.
@(test)
test_inherited_clip_prioritizes_intersecting_thumbnail :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {return}
	defer close(h)
	frame, err := prepare(h, nil)
	if !testing.expect_value(t, err, Error.None) {return}
	if !testing.expect(t, rd.frame_abort(frame), "baseline frame is releasable") {return}
	baseline, baseline_err := snapshot(h)
	if !testing.expect_value(t, baseline_err, Error.None) {return}
	if !testing.expect(t, len(baseline.wanted) > 1, "baseline has multiple keys") {return}
	testing.expect_value(t, baseline.wanted[0].page, u32(7))
	count := len(baseline.wanted)
	// Only the first row's right card, page 8, intersects this clip.
	params := target_params()
	params.clip = {128, 0, 120, 100}
	if !testing.expect_value(t, set_viewport(h, PANE, params), Error.None) {return}
	clipped_frame, clipped_err := prepare(h, nil)
	if !testing.expect_value(t, clipped_err, Error.None) {return}
	if !testing.expect(t, rd.frame_abort(clipped_frame), "clipped frame is releasable") {return}
	clipped, snapshot_err := snapshot(h)
	if !testing.expect_value(t, snapshot_err, Error.None) {return}
	if !testing.expect_value(t, len(clipped.wanted), count) {return}
	testing.expect_value(t, clipped.wanted[0].page, u32(8))
	seen_seven := false
	for key in clipped.wanted {
		if key.page == 7 {seen_seven = true}
	}
	testing.expect(t, seen_seven, "clipped-out thumbnail remains wanted")
}

// A malformed replacement press retires the live capture before reporting
// the invalid point, rather than silently treating it as a finite clip miss.
@(test)
test_nonfinite_press_retires_capture_and_reports_bad_point :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {return}
	defer close(h)
	// A successful activation proves the fixture can arm and finish a press.
	control := pointer_down(h, grid.Point{20, 30})
	if !testing.expect(t, control.capture.serial != 0, "control press armed") {return}
	control_up := pointer_up(h, control.capture, grid.Point{20, 30})
	testing.expect_value(t, control_up.event.kind, Event_Kind.Page_Activated)
	values := [3]f64{f64(math.nan_f32()), f64(math.inf_f32(1)), f64(math.inf_f32(-1))}
	for value in values {
		for axis in 0..<2 {
			down := pointer_down(h, grid.Point{20, 30})
			if !testing.expect(t, down.capture.serial != 0, "press armed") {return}
			point := grid.Point{20, 30}
			if axis == 0 {point.x = value} else {point.y = value}
			bad := pointer_down(h, point)
			testing.expect_value(t, bad.reason, grid.Reason.Bad_Point)
			testing.expect(t, bad.release_capture && bad.consumed, "invalid replacement retires the capture")
			s, _ := snapshot(h)
			testing.expect_value(t, s.capture.serial, u64(0))
			up := pointer_up(h, down.capture, grid.Point{20, 30})
			testing.expect_value(t, up.event.kind, Event_Kind.None)
			testing.expect(t, !up.release_capture, "stale release cannot retire twice")
			fresh := pointer_down(h, grid.Point{20, 30})
			if !testing.expect(t, fresh.capture.serial != 0, "fresh press arms after rejection") {return}
			fresh_up := pointer_up(h, fresh.capture, grid.Point{20, 30})
			testing.expect_value(t, fresh_up.event.kind, Event_Kind.Page_Activated)
		}
	}
}

// Emptying one catalog must not discard a peer's deferred cache key.
@(test)
test_empty_range_withdraws_under_shared_deferral :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12, false, 0) {return}
	defer env_destroy(t, &env)
	first, second: Owner
	h1, ok1 := open_example(t, &env, &first)
	if !ok1 {return}
	defer close(h1)
	h2, ok2 := open_example(t, &env, &second)
	if !ok2 {return}
	defer close(h2)
	id1, err1 := prepare(h1, nil)
	if !testing.expect_value(t, err1, Error.None) {return}
	if !testing.expect(t, rd.frame_abort(id1), "abort first frame") {return}
	id2, err2 := prepare(h2, nil)
	if !testing.expect_value(t, err2, Error.None) {return}
	if !testing.expect(t, rd.frame_abort(id2), "abort peer frame") {return}
	if !settle(t, &env) {return}
	core := pc.cache_core(&env.cache)
	v1 := view_of(h1)
	v2 := view_of(h2)
	if !testing.expect(t, len(v1.demand) > 0 && len(v2.demand) > 0, "both catalogs published demand") {return}
	shared := false
	k: pc.Cache_Key
	for a in v1.demand {
		for b in v2.demand {
			if a == b && pc.inspect(core, a).lookup == .Deferred {
				k = a
				shared = true
				break
			}
		}
		if shared {break}
	}
	if !testing.expect(t, shared && pc.deferred_count(core) > 0, "baseline has a shared deferred key") {return}
	jobs := pc.job_count(core)
	deferrals := pc.deferred_count(core)
	// Hiding must not erase the peer's deferred retry state, even when the
	// cache cannot yet withdraw this consumer without changing that state.
	if !testing.expect_value(t, set_visible(h1, false), Error.None) {return}
	hidden, hidden_err := snapshot(h1)
	testing.expect_value(t, hidden_err, Error.None)
	testing.expect(t, !hidden.visible, "catalog is hidden")
	testing.expect_value(t, len(hidden.wanted), 0)
	testing.expect_value(t, pc.inspect(core, k).lookup, pc.Lookup.Deferred)
	testing.expect_value(t, pc.deferred_count(core), deferrals)
	testing.expect_value(t, pc.job_count(core), jobs)
	hidden_frame, hidden_prepare_err := prepare(h1, nil)
	if !testing.expect_value(t, hidden_prepare_err, Error.None) {return}
	testing.expect(t, rd.frame_abort(hidden_frame), "hidden frame is releasable")
	hidden_after, hidden_after_err := snapshot(h1)
	testing.expect_value(t, hidden_after_err, Error.None)
	testing.expect_value(t, len(hidden_after.wanted), 0)
	peer_hidden, peer_hidden_err := snapshot(h2)
	testing.expect_value(t, peer_hidden_err, Error.None)
	peer_hidden_wants := false
	for key in peer_hidden.wanted {
		if key == k {peer_hidden_wants = true}
	}
	testing.expect(t, peer_hidden_wants, "hidden preparation preserves peer demand")
	testing.expect_value(t, pc.inspect(core, k).lookup, pc.Lookup.Deferred)
	testing.expect_value(t, pc.deferred_count(core), deferrals)
	testing.expect_value(t, pc.job_count(core), jobs)
	if !testing.expect_value(t, set_visible(h1, true), Error.None) {return}
	if !testing.expect_value(t, set_range(h1, grid.Page_Range{0, 0}), Error.None) {return}
	empty_snapshot, snapshot_err := snapshot(h1)
	testing.expect_value(t, snapshot_err, Error.None)
	testing.expect_value(t, len(empty_snapshot.wanted), 0)
	testing.expect(t, !empty_snapshot.demand_active, "empty range does not contribute stored demand")
	testing.expect(t, pc.demanded(core, k), "shared key remains physically demanded by peer")
	peer_wants := false
	for key in v2.demand {
		if key == k {peer_wants = true}
	}
	testing.expect(t, peer_wants, "peer retains its published demand")
	testing.expect_value(t, pc.inspect(core, k).lookup, pc.Lookup.Deferred)
	testing.expect_value(t, pc.deferred_count(core), deferrals)
	testing.expect_value(t, pc.job_count(core), jobs)
	// Preparing the empty catalog must remain inert for the peer as well.
	empty_frame, empty_err := prepare(h1, nil)
	if !testing.expect_value(t, empty_err, Error.None) {return}
	testing.expect(t, rd.frame_abort(empty_frame), "empty frame is releasable")
	// Inactive preparation must not republish a stale window after withdrawal.
	// Check both the public snapshot and the peer's window after the frame has
	// been retired, rather than inferring ownership from the cache key alone.
	after_prepare, after_err := snapshot(h1)
	testing.expect_value(t, after_err, Error.None)
	testing.expect_value(t, len(after_prepare.wanted), 0)
	peer_after, peer_err := snapshot(h2)
	testing.expect_value(t, peer_err, Error.None)
	peer_still_wants := false
	for key in peer_after.wanted {
		if key == k {peer_still_wants = true}
	}
	testing.expect(t, peer_still_wants, "inactive prepare preserves peer wanted key")
	testing.expect_value(t, pc.inspect(core, k).lookup, pc.Lookup.Deferred)
	testing.expect_value(t, pc.deferred_count(core), deferrals)
	testing.expect_value(t, pc.job_count(core), jobs)
}

// A peer's deferred work must not erase the logical window of a newly
// prepared catalog, even if scheduling that window must wait.
@(test)
test_nonempty_window_remains_wanted_under_peer_deferral :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12, false, 0) {return}
	defer env_destroy(t, &env)
	first, second: Owner
	h1, ok1 := open_example(t, &env, &first)
	if !ok1 {return}
	defer close(h1)
	if !testing.expect_value(t, set_range(h1, grid.Page_Range{0, 3}), Error.None) {return}
	f1, err1 := prepare(h1, nil)
	if !testing.expect_value(t, err1, Error.None) {return}
	if !testing.expect(t, rd.frame_abort(f1), "baseline frame is releasable") {return}
	if !settle(t, &env) {return}
	core := pc.cache_core(&env.cache)
	v1 := view_of(h1)
	peer: pc.Cache_Key
	found := false
	for key in v1.demand {
		if pc.inspect(core, key).lookup == .Deferred {
			peer = key
			found = true
			break
		}
	}
	if !testing.expect(t, found && pc.demanded(core, peer), "baseline has a demanded deferred key") {return}
	jobs := pc.job_count(core)
	deferrals := pc.deferred_count(core)
	h2, ok2 := open_example(t, &env, &second)
	if !ok2 {return}
	defer close(h2)
	if !testing.expect_value(t, set_range(h2, grid.Page_Range{6, 9}), Error.None) {return}
	f2, err2 := prepare(h2, nil)
	if !testing.expect_value(t, err2, Error.None) {return}
	if !testing.expect(t, rd.frame_abort(f2), "second frame is releasable") {return}
	state, state_err := snapshot(h2)
	testing.expect_value(t, state_err, Error.None)
	testing.expect(t, len(state.cells) > 0, "second catalog has a visible window")
	testing.expect(t, len(state.wanted) > 0, "visible window remains logically wanted")
	testing.expect(t, pc.demanded(core, peer), "peer demand survives")
	testing.expect_value(t, pc.inspect(core, peer).lookup, pc.Lookup.Deferred)
	testing.expect_value(t, pc.deferred_count(core), deferrals)
	testing.expect_value(t, pc.job_count(core), jobs)
	// A blocked catalog must not sneak work into the shared cache on redraw.
	// Its logical window is nonempty, but none of its disjoint keys may be
	// physically published while the peer's deferred demand blocks launches.
	for key in state.wanted {
		testing.expect(t, !pc.demanded(core, key), "blocked catalog does not publish its disjoint window")
	}
	for _ in 0..<3 {
		retry, retry_err := prepare(h2, nil)
		if !testing.expect_value(t, retry_err, Error.None) {return}
		if !testing.expect(t, rd.frame_abort(retry), "blocked retry frame is releasable") {return}
		again, again_err := snapshot(h2)
		if !testing.expect_value(t, again_err, Error.None) {return}
		if !testing.expect(t, len(again.wanted) > 0, "blocked retry retains logical demand") {return}
		for key in again.wanted {
			testing.expect(t, !pc.demanded(core, key), "blocked retry does not publish catalog demand")
		}
		testing.expect(t, pc.demanded(core, peer), "blocked retry retains peer demand")
		testing.expect_value(t, pc.inspect(core, peer).lookup, pc.Lookup.Deferred)
		testing.expect_value(t, pc.deferred_count(core), deferrals)
		testing.expect_value(t, pc.job_count(core), jobs)
	}
}

// A cleared snapshot alone is insufficient: the cache union must also drop
// a hidden catalog's exclusive key while retaining a peer's deferred key.
@(test)
test_hidden_catalog_withdraws_exclusive_demand_under_peer_deferral :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	first, second: Owner
	h1, ok1 := open_example(t, &env, &first)
	if !ok1 {return}
	defer close(h1)
	h2, ok2 := open_example(t, &env, &second)
	if !ok2 {return}
	defer close(h2)
	if !testing.expect_value(t, set_range(h1, grid.Page_Range{0, 3}), Error.None) {return}
	if !testing.expect_value(t, set_range(h2, grid.Page_Range{8, 9}), Error.None) {return}
	f1, err1 := prepare(h1, nil)
	if !testing.expect_value(t, err1, Error.None) {return}
	if !testing.expect(t, rd.frame_abort(f1), "first frame is releasable") {return}
	// Dispatch is serialized across disjoint windows. First settle the resident
	// range, then request page 8 whose fixture metadata is deliberately absent.
	if !settle(t, &env) {return}
	f2, err2 := prepare(h2, nil)
	if !testing.expect_value(t, err2, Error.None) {return}
	if !testing.expect(t, rd.frame_abort(f2), "peer frame is releasable") {return}
	if !settle(t, &env) {return}
	core := pc.cache_core(&env.cache)
	v1, v2 := view_of(h1), view_of(h2)
	if !testing.expect(t, len(v1.demand) > 0 && len(v2.demand) > 0, "both ranges publish keys") {return}
	// Preserve the entire published window: the view may clear or reuse its
	// borrowed demand storage during the transition.
	own_keys: [12]pc.Cache_Key
	if !testing.expect(t, len(v1.demand) <= len(own_keys), "fixture window fits saved keys") {return}
	own_count := len(v1.demand)
	for key, i in v1.demand {
		own_keys[i] = key
		if !testing.expect(t, pc.demanded(core, key), "each exclusive key is initially demanded") {return}
		for peer_key in v2.demand {
			if !testing.expect(t, key != peer_key, "fixture ranges have disjoint cache keys") {return}
		}
	}
	peer: pc.Cache_Key
	found := false
	for key in v2.demand {
		if pc.inspect(core, key).lookup == .Deferred {
			peer = key
			found = true
			break
		}
	}
	if !testing.expect(t, found && pc.demanded(core, peer), "baseline has exclusive demand and peer deferral") {return}
	jobs := pc.job_count(core)
	deferrals := pc.deferred_count(core)
	peer_before, peer_before_err := snapshot(h2)
	if !testing.expect_value(t, peer_before_err, Error.None) {return}
	peer_token := peer_before.token
	if !testing.expect(t, rd.registry_subscribed(&env.reg, peer_token), "peer subscription exists before hide") {return}
	baseline, baseline_err := snapshot(h1)
	if !testing.expect_value(t, baseline_err, Error.None) {return}
	if !testing.expect(t, baseline.demand_active, "published baseline contributes to the cache union") {return}
	if !testing.expect_value(t, len(baseline.published_demand), own_count) {return}
	for key, i in baseline.published_demand {
		testing.expect_value(t, key, own_keys[i])
		testing.expect(t, pc.demanded(core, key), "snapshot published key is in the cache union")
	}
	if !testing.expect_value(t, set_visible(h1, false), Error.None) {return}
	state, state_err := snapshot(h1)
	testing.expect_value(t, state_err, Error.None)
	testing.expect_value(t, len(state.wanted), 0)
	testing.expect(t, !state.demand_active, "hidden stored demand does not contribute")
	for key in own_keys[:own_count] {
		testing.expect(t, !pc.demanded(core, key), "every hidden exclusive key leaves cache demand union")
	}
	testing.expect(t, pc.demanded(core, peer), "peer key stays in cache demand union")
	testing.expect_value(t, pc.inspect(core, peer).lookup, pc.Lookup.Deferred)
	testing.expect_value(t, pc.deferred_count(core), deferrals)
	testing.expect_value(t, pc.job_count(core), jobs)
	// A cleared public snapshot must not conceal retained cache demand, either
	// immediately after hiding or after the hidden view prepares an empty frame.
	hidden_frame, hidden_err := prepare(h1, nil)
	if !testing.expect_value(t, hidden_err, Error.None) {return}
	if !testing.expect(t, rd.frame_abort(hidden_frame), "hidden frame is releasable") {return}
	for key in own_keys[:own_count] {
		testing.expect(t, !pc.demanded(core, key), "inactive preparation does not restore hidden demand")
	}
	testing.expect(t, pc.demanded(core, peer), "inactive preparation preserves peer demand")
	testing.expect_value(t, pc.inspect(core, peer).lookup, pc.Lookup.Deferred)
	testing.expect_value(t, pc.deferred_count(core), deferrals)
	testing.expect_value(t, pc.job_count(core), jobs)
	// Showing alone must not restore the old physical window or dispatch jobs.
	// A later prepare is responsible for publishing the current window.
	if !testing.expect_value(t, set_visible(h1, true), Error.None) {return}
	shown, shown_err := snapshot(h1)
	testing.expect_value(t, shown_err, Error.None)
	testing.expect(t, shown.visible, "catalog is visible again")
	for key in own_keys[:own_count] {
		testing.expect(t, !pc.demanded(core, key), "show alone does not restore stale exclusive demand")
	}
	testing.expect(t, pc.demanded(core, peer), "show preserves peer demand")
	testing.expect_value(t, pc.inspect(core, peer).lookup, pc.Lookup.Deferred)
	testing.expect_value(t, pc.deferred_count(core), deferrals)
	testing.expect_value(t, pc.job_count(core), jobs)
	// Catalog design §6 and cache.qnt do_release: unlike hide/show, a
	// successful release clears deferrals. The peer remains subscribed
	// and demanded but neither release nor notification may start a retry.
	consumers := pc.consumer_count(core)
	releases := env.reg.consumer_releases
	testing.expect_value(t, jobs, 0)
	testing.expect_value(t, deferrals, 1)
	if !testing.expect(t, close(h1), "catalog closes once") {return}
	testing.expect_value(t, pc.consumer_count(core), consumers - 1)
	testing.expect_value(t, env.reg.consumer_releases, releases + 1)
	for key in own_keys[:own_count] {
		testing.expect(t, !pc.demanded(core, key), "close leaves no exclusive catalog demand")
	}
	testing.expect(t, pc.demanded(core, peer), "close preserves peer demand")
	testing.expect_value(t, pc.inspect(core, peer).lookup, pc.Lookup.Missing)
	testing.expect_value(t, pc.deferred_count(core), 0)
	testing.expect_value(t, pc.job_count(core), jobs)
	testing.expect(t, rd.registry_subscribed(&env.reg, peer_token), "close preserves peer subscription")
	if testing.expect(t, rd.registry_deliver(&env.reg, peer_token), "peer remains reachable after close") {
		peer_after, peer_err := snapshot(h2)
		testing.expect_value(t, peer_err, Error.None)
		testing.expect_value(t, peer_after.notifications, peer_before.notifications + 1)
		testing.expect(t, pc.demanded(core, peer), "peer notification preserves demand")
		testing.expect_value(t, pc.inspect(core, peer).lookup, pc.Lookup.Missing)
		testing.expect_value(t, pc.deferred_count(core), 0)
		testing.expect_value(t, pc.job_count(core), jobs)
	}
}

// A nonempty range change must withdraw the old physical demand immediately,
// even when a disjoint peer has a deferred key. Logical snapshots alone cannot
// establish that the old keys left the shared cache union.
@(test)
test_nonempty_range_withdraws_exclusive_demand_under_peer_deferral :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	first, second: Owner
	h1, ok1 := open_example(t, &env, &first)
	if !ok1 {return}
	defer close(h1)
	h2, ok2 := open_example(t, &env, &second)
	if !ok2 {return}
	defer close(h2)
	if !testing.expect_value(t, set_range(h1, grid.Page_Range{0, 3}), Error.None) {return}
	if !testing.expect_value(t, set_range(h2, grid.Page_Range{8, 9}), Error.None) {return}
	f1, e1 := prepare(h1, nil)
	if !testing.expect_value(t, e1, Error.None) {return}
	if !testing.expect(t, rd.frame_abort(f1), "first frame is releasable") {return}
	// Dispatch is serialized across disjoint windows. First settle the resident
	// range, then request page 8 whose fixture metadata is deliberately absent.
	if !settle(t, &env) {return}
	f2, e2 := prepare(h2, nil)
	if !testing.expect_value(t, e2, Error.None) {return}
	if !testing.expect(t, rd.frame_abort(f2), "peer frame is releasable") {return}
	if !settle(t, &env) {return}
	core := pc.cache_core(&env.cache)
	v1, v2 := view_of(h1), view_of(h2)
	if !testing.expect(t, len(v1.demand) > 0 && len(v2.demand) > 0, "both ranges published demand") {return}
	old: [12]pc.Cache_Key
	if !testing.expect(t, len(v1.demand) <= len(old), "fixture window fits saved keys") {return}
	count := len(v1.demand)
	for key, i in v1.demand {
		old[i] = key
		if !testing.expect(t, pc.demanded(core, key), "old key is demanded at baseline") {return}
		for peer_key in v2.demand {
			if !testing.expect(t, key != peer_key, "baseline ranges are disjoint") {return}
		}
	}
	peer: pc.Cache_Key
	found := false
	for key in v2.demand {
		if pc.inspect(core, key).lookup == .Deferred {
			peer = key
			found = true
			break
		}
	}
	if !testing.expect(t, found && pc.demanded(core, peer), "peer has demanded deferred work") {return}
	jobs, deferrals := pc.job_count(core), pc.deferred_count(core)
	if !testing.expect_value(t, set_range(h1, grid.Page_Range{3, 6}), Error.None) {return}
	changed, changed_err := snapshot(h1)
	if !testing.expect_value(t, changed_err, Error.None) {return}
	if changed.demand_active {
		for published in changed.published_demand {
			for key in old[:count] {
				testing.expect(t, published != key, "active range demand excludes old keys")
			}
		}
	}
	for key in old[:count] {
		testing.expect(t, !pc.demanded(core, key), "range change withdraws every old exclusive key")
	}
	testing.expect(t, pc.demanded(core, peer), "range change preserves peer demand")
	testing.expect_value(t, pc.inspect(core, peer).lookup, pc.Lookup.Deferred)
	testing.expect_value(t, pc.deferred_count(core), deferrals)
	testing.expect_value(t, pc.job_count(core), jobs)
	// Preparing the replacement window must not reintroduce the old range or
	// consume the peer's retry state, even if scheduling is deferred.
	replacement, replacement_err := prepare(h1, nil)
	if !testing.expect_value(t, replacement_err, Error.None) {return}
	if !testing.expect(t, rd.frame_abort(replacement), "replacement frame is releasable") {return}
	replaced, replaced_err := snapshot(h1)
	if !testing.expect_value(t, replaced_err, Error.None) {return}
	if !testing.expect(t, len(replaced.wanted) > 0, "replacement has a nonempty logical window") {return}
	if replaced.demand_active {
		for published in replaced.published_demand {
			for key in old[:count] {
				testing.expect(t, published != key, "active replacement demand excludes old keys")
			}
		}
	}
	for key in old[:count] {
		testing.expect(t, !pc.demanded(core, key), "replacement preparation does not restore old demand")
	}
	testing.expect(t, pc.demanded(core, peer), "replacement preparation preserves peer demand")
	testing.expect_value(t, pc.inspect(core, peer).lookup, pc.Lookup.Deferred)
	testing.expect_value(t, pc.deferred_count(core), deferrals)
	testing.expect_value(t, pc.job_count(core), jobs)
}

// An empty inherited clip must withdraw physical demand as well as clearing
// the public wanted window, without disturbing a disjoint deferred peer.
@(test)
test_empty_clip_withdraws_exclusive_demand_under_peer_deferral :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	first, second: Owner
	h1, ok1 := open_example(t, &env, &first)
	if !ok1 {return}
	defer close(h1)
	h2, ok2 := open_example(t, &env, &second)
	if !ok2 {return}
	defer close(h2)
	if !testing.expect_value(t, set_range(h1, grid.Page_Range{0, 3}), Error.None) {return}
	if !testing.expect_value(t, set_range(h2, grid.Page_Range{8, 9}), Error.None) {return}
	f1, e1 := prepare(h1, nil)
	if !testing.expect_value(t, e1, Error.None) {return}
	if !testing.expect(t, rd.frame_abort(f1), "first frame is releasable") {return}
	// Dispatch is serialized across disjoint windows. First settle the resident
	// range, then request page 8 whose fixture metadata is deliberately absent.
	if !settle(t, &env) {return}
	f2, e2 := prepare(h2, nil)
	if !testing.expect_value(t, e2, Error.None) {return}
	if !testing.expect(t, rd.frame_abort(f2), "peer frame is releasable") {return}
	if !settle(t, &env) {return}
	core := pc.cache_core(&env.cache)
	v1, v2 := view_of(h1), view_of(h2)
	if !testing.expect(t, len(v1.demand) > 0 && len(v2.demand) > 0, "both catalogs published demand") {return}
	old: [12]pc.Cache_Key
	if !testing.expect(t, len(v1.demand) <= len(old), "fixture window fits saved keys") {return}
	count := len(v1.demand)
	for key, i in v1.demand {
		old[i] = key
		if !testing.expect(t, pc.demanded(core, key), "old key is demanded at baseline") {return}
		for peer_key in v2.demand {
			if !testing.expect(t, key != peer_key, "baseline ranges are disjoint") {return}
		}
	}
	peer: pc.Cache_Key
	found := false
	for key in v2.demand {
		if pc.inspect(core, key).lookup == .Deferred {
			peer = key
			found = true
			break
		}
	}
	if !testing.expect(t, found && pc.demanded(core, peer), "peer has demanded deferred work") {return}
	jobs, deferrals := pc.job_count(core), pc.deferred_count(core)
	params := target_params()
	params.clip = {0, 0, 0, 0}
	if !testing.expect_value(t, set_viewport(h1, PANE, params), Error.None) {return}
	state, state_err := snapshot(h1)
	testing.expect_value(t, state_err, Error.None)
	testing.expect_value(t, len(state.wanted), 0)
	for key in old[:count] {
		testing.expect(t, !pc.demanded(core, key), "empty clip withdraws each exclusive key")
	}
	testing.expect(t, pc.demanded(core, peer), "empty clip preserves peer demand")
	testing.expect_value(t, pc.inspect(core, peer).lookup, pc.Lookup.Deferred)
	testing.expect_value(t, pc.deferred_count(core), deferrals)
	testing.expect_value(t, pc.job_count(core), jobs)
	empty, empty_err := prepare(h1, nil)
	if !testing.expect_value(t, empty_err, Error.None) {return}
	if !testing.expect(t, rd.frame_abort(empty), "empty clipped frame is releasable") {return}
	for key in old[:count] {
		testing.expect(t, !pc.demanded(core, key), "empty preparation does not restore old demand")
	}
	testing.expect(t, pc.demanded(core, peer), "empty preparation preserves peer demand")
	testing.expect_value(t, pc.inspect(core, peer).lookup, pc.Lookup.Deferred)
	testing.expect_value(t, pc.deferred_count(core), deferrals)
	testing.expect_value(t, pc.job_count(core), jobs)
	// Repeating an empty viewport after its frame must be inert even while
	// another consumer has deferred work. Establish a clean baseline first.
	_, dirty_err := take_dirty(h1)
	if !testing.expect_value(t, dirty_err, Error.None) {return}
	if !testing.expect_value(t, set_viewport(h1, PANE, params), Error.None) {return}
	dirty, repeat_err := take_dirty(h1)
	testing.expect_value(t, repeat_err, Error.None)
	testing.expect(t, !dirty, "repeated empty clip stays clean under peer deferral")
	for key in old[:count] {
		testing.expect(t, !pc.demanded(core, key), "repeated empty clip keeps exclusive demand withdrawn")
	}
	testing.expect(t, pc.demanded(core, peer), "repeated empty clip preserves peer demand")
	testing.expect_value(t, pc.inspect(core, peer).lookup, pc.Lookup.Deferred)
	testing.expect_value(t, pc.deferred_count(core), deferrals)
	testing.expect_value(t, pc.job_count(core), jobs)
	// Restoring geometry alone must not resurrect the withdrawn window. The
	// next prepare owns publication of a fresh window, and the peer's retry
	// state must remain intact across this intermediate transition.
	if !testing.expect_value(t, set_viewport(h1, PANE, target_params()), Error.None) {return}
	for key in old[:count] {
		testing.expect(t, !pc.demanded(core, key), "restoring clip does not resurrect old demand")
	}
	testing.expect(t, pc.demanded(core, peer), "restoring clip preserves peer demand")
	testing.expect_value(t, pc.inspect(core, peer).lookup, pc.Lookup.Deferred)
	testing.expect_value(t, pc.deferred_count(core), deferrals)
	testing.expect_value(t, pc.job_count(core), jobs)
	// A fresh prepare must expose the restored logical window without consuming
	// the other catalog's deferred work, even if scheduling cannot proceed yet.
	restored, restored_err := prepare(h1, nil)
	if !testing.expect_value(t, restored_err, Error.None) {return}
	if !testing.expect(t, rd.frame_abort(restored), "restored frame is releasable") {return}
	restored_state, restored_state_err := snapshot(h1)
	if !testing.expect_value(t, restored_state_err, Error.None) {return}
	testing.expect(t, len(restored_state.wanted) > 0, "restored clip has a logical wanted window")
	testing.expect(t, pc.demanded(core, peer), "restored preparation preserves peer demand")
	testing.expect_value(t, pc.inspect(core, peer).lookup, pc.Lookup.Deferred)
	testing.expect_value(t, pc.deferred_count(core), deferrals)
	testing.expect_value(t, pc.job_count(core), jobs)
}

// An exhausted gesture serial reports invalidation even if hover is unchanged.
@(test)
test_press_overflow_sets_dirty_without_hover_change :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {return}
	defer close(h)
	point := grid.Point{20, 30}
	control := pointer_down(h, point)
	if !testing.expect(t, control.capture.serial != 0, "control press captures") {return}
	up := pointer_up(h, control.capture, point)
	testing.expect_value(t, up.event.kind, Event_Kind.Page_Activated)
	_, _ = take_dirty(h)
	before, _ := snapshot(h)
	if !testing.expect(t, before.has_hover && before.has_focus, "control leaves a hovered, focused page") {return}
	// Fault injection makes the otherwise unreachable exhaustion boundary practical.
	view_of(h).gesture.last_serial = max(u64)
	r := pointer_down(h, point)
	testing.expect_value(t, r.reason, grid.Reason.Serial_Exhausted)
	testing.expect(t, r.consumed && r.invalidate, "overflow requests repaint")
	testing.expect_value(t, r.capture.serial, u64(0))
	testing.expect(t, !r.release_capture, "overflow does not release an absent capture")
	after, _ := snapshot(h)
	testing.expect_value(t, after.capture.serial, u64(0))
	testing.expect(t, after.has_hover && after.has_focus, "overflow preserves hover and focus")
	testing.expect_value(t, after.focus, before.focus)
	dirty, err := take_dirty(h)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, dirty, "overflow is observable through dirty state")
	dirty, err = take_dirty(h)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, !dirty, "dirty is consumed exactly once")
	stale_up := pointer_up(h, control.capture, point)
	testing.expect_value(t, stale_up.event.kind, Event_Kind.None)
	testing.expect(t, !stale_up.release_capture, "old capture cannot activate or release again")
}

// The first visible page must retain every same-page highlight after skipping
// an earlier prefix, in the caller's original order. Empty matches on either
// side of the stored pages must not borrow a neighboring page's overlays.
@(test)
test_highlight_window_preserves_boundary_and_order :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {return}
	defer close(h)
	hs := [5]page.Page_Highlight{
		{id = 70, page = 7, rgba = {1, 0, 0, 1}},
		{id = 20, page = 2, rgba = {1, 0, 0, 1}},
		{id = 71, page = 7, rgba = {0, 1, 0, 1}},
		{id = 80, page = 8, rgba = {0, 0, 1, 1}},
		{id = 72, page = 7, rgba = {1, 1, 0, 1}},
	}
	if !testing.expect_value(t, set_highlights(h, hs[:]), Error.None) {return}
	for span in ([?]grid.Page_Range{{7, 9}, {9, 12}, {0, 2}}) {
		if !testing.expect_value(t, set_range(h, span), Error.None) {return}
		frame, err := prepare(h, nil)
		if !testing.expect_value(t, err, Error.None) {return}
		v := view_of(h)
		seen := 0
		seen_seven, seen_eight := false, false
		for d in v.descs {
			seen += 1
			switch d.page {
			case 7:
				seen_seven = true
				if testing.expect_value(t, len(d.highlights), 3) {
					testing.expect_value(t, d.highlights[0].id, u64(70))
					testing.expect_value(t, d.highlights[1].id, u64(71))
					testing.expect_value(t, d.highlights[2].id, u64(72))
				}
			case 8:
				seen_eight = true
				if testing.expect_value(t, len(d.highlights), 1) {
					testing.expect_value(t, d.highlights[0].id, u64(80))
				}
			case:
				testing.expect_value(t, len(d.highlights), 0)
			}
		}
		testing.expect(t, seen > 0, "window has prepared pages")
		if span.start == 7 {
			testing.expect(t, seen_seven && seen_eight, "both highlighted pages are prepared")
		}
		testing.expect(t, rd.frame_abort(frame), "prepared frame is released")
	}
}

// Reinitialization must preserve an existing subscriber and reject copied storage.
@(test)
test_registry_init_preserves_live_subscriptions :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 1) {return}
	defer env_destroy(t, &env)
	mailbox: rd.Mailbox
	tok, err := rd.registry_subscribe_mailbox(&env.reg, &mailbox)
	if !testing.expect_value(t, err, rd.Error.None) {return}
	defer rd.registry_unsubscribe(&env.reg, tok)
	frame, frame_err := rd.prepare_pages(&env.reg, nil, target_params(), nil, env.alloc)
	if !testing.expect_value(t, frame_err, rd.Error.None) {return}
	defer rd.frame_abort(frame)
	before_frame, before_id := env.reg.next_frame, env.reg.next_id
	copy := env.reg
	testing.expect_value(t, rd.registry_init(&env.reg, &env.cache, {}, env.alloc), rd.Error.Bad_Input)
	testing.expect_value(t, rd.registry_init(&copy, &env.cache, {}, env.alloc), rd.Error.Bad_Input)
	testing.expect_value(t, env.reg.next_frame, before_frame)
	testing.expect_value(t, env.reg.next_id, before_id)
	testing.expect_value(t, rd.registry_frames(&env.reg), 1)
	testing.expect(t, rd.registry_subscribed(&env.reg, tok), "live subscription survives rejected init")
	testing.expect(t, rd.registry_deliver(&env.reg, tok), "original registry still delivers")
	testing.expect_value(t, mailbox.notifications, 1)
	second, second_err := rd.prepare_pages(&env.reg, nil, target_params(), nil, env.alloc)
	if testing.expect_value(t, second_err, rd.Error.None) {
		testing.expect_value(t, rd.registry_frames(&env.reg), 2)
		testing.expect(t, rd.frame_abort(second), "new frame can be released after rejected initialization")
	}
	testing.expect(t, rd.frame_abort(frame), "original frame remains releasable")
	testing.expect_value(t, rd.registry_frames(&env.reg), 0)
}

// Both axes of the shared target scale must survive conversion to f32. Reject
// before publishing a frame, including when the f64 ratio itself is finite.
@(test)
test_prepared_pages_rejects_unrepresentable_scale :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	baseline, err := rd.prepare_pages(&env.reg, nil, target_params(), nil, env.alloc)
	if !testing.expect_value(t, err, rd.Error.None) {return}
	defer rd.frame_abort(baseline)
	testing.expect_value(t, rd.registry_frames(&env.reg), 1)
	// These ratios are finite in f64 but become infinity or zero in f32.
	for logical in ([?]f64{1e-300, 1e300}) {
		for axis in 0 ..< 2 {
			p := target_params()
			if axis == 0 {p.logical.x = logical} else {p.logical.y = logical}
			id, rejected := rd.prepare_pages(&env.reg, nil, p, nil, env.alloc)
			if rejected == .None {rd.frame_abort(id)}
			testing.expect_value(t, rejected, rd.Error.Bad_Input)
			testing.expect_value(t, rd.registry_frames(&env.reg), 1)
		}
	}
	recovered, recovery_err := rd.prepare_pages(&env.reg, nil, target_params(), nil, env.alloc)
	if testing.expect_value(t, recovery_err, rd.Error.None) {
		testing.expect_value(t, rd.registry_frames(&env.reg), 2)
		testing.expect(t, rd.frame_abort(recovered), "recovered frame can be released")
	}
	testing.expect_value(t, rd.registry_frames(&env.reg), 1)
}

// A copied registry must not consume a live worker's completion.
@(test)
test_copied_registry_poll_preserves_worker_delivery :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	mailbox: rd.Mailbox
	tok, sub_err := rd.registry_subscribe_mailbox(&env.reg, &mailbox)
	if !testing.expect_value(t, sub_err, rd.Error.None) {return}
	defer rd.registry_unsubscribe(&env.reg, tok)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {return}
	defer close(h)
	intrinsics.atomic_store(&env.fx.gate, true)
	defer intrinsics.atomic_store(&env.fx.gate, false)
	id, err := prepare(h, nil)
	if !testing.expect_value(t, err, Error.None) {return}
	testing.expect(t, rd.frame_abort(id), "release the prepared frame")
	s, _ := snapshot(h)
	if !testing.expect(t, len(s.wanted) > 0, "thumbnail demand exists") {return}
	k := s.wanted[0]
	if !testing.expect_value(t, pc.inspect(pc.cache_core(&env.cache), k).lookup, pc.Lookup.Pending) {return}
	intrinsics.atomic_store(&env.fx.gate, false)
	start := time.tick_now()
	for intrinsics.atomic_load(&env.fx.returned) == 0 {
		if time.duration_seconds(time.tick_since(start)) > 10 {
			testing.expect(t, false, "worker did not return a bitmap")
			return
		}
		time.sleep(500 * time.Microsecond)
	}
	copy := env.reg
	processed, poll_err := rd.registry_poll(&copy)
	testing.expect_value(t, processed, 0)
	testing.expect_value(t, poll_err, page.Resource_Error.Overflow)
	testing.expect_value(t, mailbox.notifications, 0)
	testing.expect_value(t, env.reg.polls, 0)
	if !settle(t, &env) {return}
	testing.expect_value(t, pc.inspect(pc.cache_core(&env.cache), k).lookup, pc.Lookup.Ready)
	testing.expect(t, mailbox.notifications > 0, "original registry delivers worker progress")
	testing.expect(t, mailbox.dirty, "original subscriber is notified")
}

// Invalid source descriptors must not disturb an existing binding or prevent
// a subsequent valid bind. The descriptor table is borrowed for each call.
@(test)
test_registry_rejects_incomplete_source_descriptors :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 1) {return}
	defer env_destroy(t, &env)
	src := env_source(&env)
	sid := page.page_source_id(src)
	if !testing.expect_value(t, rd.registry_bind(&env.reg, src), rd.Error.None) {return}
	defer rd.registry_unbind(&env.reg, sid)

	missing_table := src
	missing_table.table = nil
	table := src.table^
	table.source_id = nil
	missing_id := src
	missing_id.table = &table
	for bad in ([?]page.Page_Source{missing_table, missing_id}) {
		testing.expect(t, !rd.registry_source_compatible(&env.reg, bad), "invalid source is incompatible")
		testing.expect_value(t, rd.registry_bind(&env.reg, bad), rd.Error.Bad_Input)
		testing.expect(t, rd.registry_source_live(&env.reg, sid), "existing binding survives rejection")
	}
	testing.expect(t, rd.registry_source_compatible(&env.reg, src), "valid source remains compatible")
	if testing.expect_value(t, rd.registry_bind(&env.reg, src), rd.Error.None) {
		rd.registry_unbind(&env.reg, sid)
		testing.expect(t, rd.registry_source_live(&env.reg, sid), "one valid reference remains")
	}
}

// Rejected conflicting bindings must not acquire a reference belonging to
// another consumer or replace its source identity.
@(test)
test_registry_binding_reference_ownership :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 1) {return}
	defer env_destroy(t, &env)
	src := env_source(&env)
	sid := page.page_source_id(src)
	if !testing.expect_value(t, rd.registry_bind(&env.reg, src), rd.Error.None) {return}
	if !testing.expect_value(t, rd.registry_bind(&env.reg, src), rd.Error.None) {
		rd.registry_unbind(&env.reg, sid)
		return
	}
	table := src.table^
	conflict := src
	conflict.table = &table
	testing.expect(t, !rd.registry_source_compatible(&env.reg, conflict), "conflicting table is incompatible")
	testing.expect_value(t, rd.registry_bind(&env.reg, conflict), rd.Error.Bad_Input)
	testing.expect(t, rd.registry_source_compatible(&env.reg, src), "original source remains compatible")
	rd.registry_unbind(&env.reg, sid)
	testing.expect(t, rd.registry_source_live(&env.reg, sid), "second owner retains the binding")
	testing.expect(t, !rd.registry_source_compatible(&env.reg, conflict), "remaining owner retains source identity")
	rd.registry_unbind(&env.reg, sid)
	testing.expect(t, !rd.registry_source_live(&env.reg, sid), "last release removes the binding")
	if testing.expect_value(t, rd.registry_bind(&env.reg, conflict), rd.Error.None) {
		testing.expect(t, rd.registry_source_live(&env.reg, sid), "replacement binding is live")
		rd.registry_unbind(&env.reg, sid)
		testing.expect(t, !rd.registry_source_live(&env.reg, sid), "replacement release removes binding")
	}
}

// Ownership must fail closed whenever registry references and cache consumers
// disagree, including multiple consumers of the same source. Restoring the
// matching count must restore the positive result.
@(test)
test_registry_consumer_count_requires_exact_match :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 1) {return}
	defer env_destroy(t, &env)
	src := env_source(&env)
	sid := page.page_source_id(src)
	testing.expect(t, rd.registry_owns_consumers(&env.reg), "empty registry matches empty cache")
	testing.expect(t, rd.registry_catalog_quiescent(&env.reg), "empty matching registry is quiescent")
	if !testing.expect_value(t, rd.registry_bind(&env.reg, src), rd.Error.None) {return}
	defer rd.registry_unbind(&env.reg, sid)
	testing.expect(t, !rd.registry_owns_consumers(&env.reg), "binding without consumer is rejected")
	testing.expect(t, !rd.registry_catalog_quiescent(&env.reg), "unmatched binding cannot establish quiescence")
	first, err := pc.cache_register(&env.cache, src)
	if !testing.expect_value(t, err, page.Resource_Error.None) {return}
	defer pc.cache_release_consumer(&env.cache, first)
	testing.expect(t, rd.registry_owns_consumers(&env.reg), "one binding matches one consumer")
	testing.expect(t, rd.registry_catalog_quiescent(&env.reg), "matching idle consumer is quiescent")
	if !testing.expect_value(t, rd.registry_bind(&env.reg, src), rd.Error.None) {return}
	defer rd.registry_unbind(&env.reg, sid)
	testing.expect(t, !rd.registry_owns_consumers(&env.reg), "extra reference is rejected")
	second, second_err := pc.cache_register(&env.cache, src)
	if !testing.expect_value(t, second_err, page.Resource_Error.None) {return}
	defer pc.cache_release_consumer(&env.cache, second)
	testing.expect(t, rd.registry_owns_consumers(&env.reg), "two references match two consumers")
	third, third_err := pc.cache_register(&env.cache, src)
	if !testing.expect_value(t, third_err, page.Resource_Error.None) {return}
	testing.expect(t, !rd.registry_owns_consumers(&env.reg), "foreign same-source consumer is rejected")
	testing.expect(t, !rd.registry_catalog_quiescent(&env.reg), "idle foreign consumer cannot establish quiescence")
	pc.cache_release_consumer(&env.cache, third)
	testing.expect(t, rd.registry_owns_consumers(&env.reg), "releasing foreign consumer restores agreement")
	testing.expect(t, rd.registry_catalog_quiescent(&env.reg), "quiescence recovers after foreign release")
}

// A copied or absent registry must not acquire a reader subscription. The
// original registry remains usable after each rejected call.
@(test)
test_registry_rejects_invalid_reader_subscriptions :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 1) {return}
	defer env_destroy(t, &env)
	r: rd.Reader
	copy := env.reg
	_, err := rd.registry_subscribe(nil, &r)
	testing.expect_value(t, err, rd.Error.Bad_Input)
	_, err = rd.registry_subscribe(&copy, &r)
	testing.expect_value(t, err, rd.Error.Bad_Input)
	_, err = rd.registry_subscribe(&env.reg, nil)
	testing.expect_value(t, err, rd.Error.Bad_Input)
	subs, _, _ := rd.registry_pending(&env.reg)
	testing.expect_value(t, subs, 0)
	tok, valid_err := rd.registry_subscribe(&env.reg, &r)
	if !testing.expect_value(t, valid_err, rd.Error.None) {return}
	testing.expect(t, rd.registry_unsubscribe(&env.reg, tok), "valid registry remains usable")
}

// A copied registry aliases its dynamic storage but is not its owner. It must not
// remove a live subscriber or flush the real registry's cache.
@(test)
test_registry_copy_cannot_remove_live_mailbox :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 1) {return}
	defer env_destroy(t, &env)
	mailbox: rd.Mailbox
	tok, err := rd.registry_subscribe_mailbox(&env.reg, &mailbox)
	if !testing.expect_value(t, err, rd.Error.None) {return}
	defer rd.registry_unsubscribe(&env.reg, tok)
	copy := env.reg
	processed, poll_err := rd.registry_poll(&copy)
	testing.expect_value(t, processed, 0)
	testing.expect_value(t, poll_err, page.Resource_Error.Overflow)
	processed, poll_err = rd.registry_poll(nil)
	testing.expect_value(t, processed, 0)
	testing.expect_value(t, poll_err, page.Resource_Error.Overflow)
	testing.expect_value(t, env.reg.polls, 0)
	testing.expect(t, rd.registry_demands_known(&env.reg), "live registry has known demands")
	testing.expect(t, !rd.registry_demands_known(nil), "nil registry cannot establish known demands")
	testing.expect(t, !rd.registry_demands_known(&copy), "copied registry cannot establish known demands")
	touched, protect_err := rd.registry_protect_readers(nil)
	testing.expect_value(t, touched, 0)
	testing.expect_value(t, protect_err, page.Resource_Error.Overflow)
	touched, protect_err = rd.registry_protect_readers(&copy)
	testing.expect_value(t, touched, 0)
	testing.expect_value(t, protect_err, page.Resource_Error.Overflow)
	touched, protect_err = rd.registry_protect_readers(&env.reg)
	testing.expect_value(t, touched, 0)
	testing.expect_value(t, protect_err, page.Resource_Error.None)
	testing.expect(t, !rd.registry_deliver(nil, tok), "nil registry cannot deliver")
	testing.expect(t, !rd.registry_deliver(&copy, tok), "copy cannot deliver to a live mailbox")
	testing.expect_value(t, mailbox.notifications, 0)
	testing.expect(t, !mailbox.dirty, "rejected deliveries do not dirty the mailbox")
	testing.expect_value(t, env.reg.deliveries, 0)
	testing.expect_value(t, env.reg.stale_deliveries, 0)
	testing.expect(t, !rd.registry_subscribed(&copy, tok), "copy is not a live registry")
	testing.expect(t, !rd.registry_unsubscribe(&copy, tok), "copy cannot remove a subscription")
	rd.registry_flush(&copy)
	subs, inflight, tickets := rd.registry_pending(&copy)
	testing.expect(t, subs == 0 && inflight == 0 && tickets == 0, "copy exposes no live resources")
	testing.expect(t, rd.registry_subscribed(&env.reg, tok), "original subscription remains live")
	testing.expect(t, !rd.registry_unsubscribe(nil, tok), "nil registry is inert")
	// Membership alone is insufficient: the original registry must still be able
	// to deliver to this exact mailbox after all rejected operations on the copy.
	testing.expect(t, rd.registry_deliver(&env.reg, tok), "original delivers to the live mailbox")
	testing.expect(t, mailbox.dirty, "delivery marks the original mailbox dirty")
	testing.expect_value(t, mailbox.notifications, 1)
	testing.expect(t, rd.registry_unsubscribe(&env.reg, tok), "original can remove its subscription")
	testing.expect(t, !rd.registry_deliver(&env.reg, tok), "removed token cannot deliver")
	testing.expect_value(t, mailbox.notifications, 1)
	// A delayed completion must not notify a later subscriber, even when it
	// reuses the same mailbox storage.
	mailbox.dirty = false
	next, next_err := rd.registry_subscribe_mailbox(&env.reg, &mailbox)
	if !testing.expect_value(t, next_err, rd.Error.None) {return}
	defer rd.registry_unsubscribe(&env.reg, next)
	testing.expect(t, next != tok, "subscription identity is not reused")
	testing.expect(t, !rd.registry_deliver(&env.reg, tok), "stale token cannot notify the new subscription")
	testing.expect(t, !mailbox.dirty, "stale delivery leaves the new mailbox clean")
	testing.expect_value(t, mailbox.notifications, 1)
	testing.expect(t, rd.registry_deliver(&env.reg, next), "new token reaches the mailbox")
	testing.expect(t, mailbox.dirty)
	testing.expect_value(t, mailbox.notifications, 2)
}

invalid_dimensions_meta :: proc(state: rawptr, pg: u32) -> (page.Page_Meta, bool) {
	switch pg {
	case 0: return page.Page_Meta{width = 0, height = 800}, true
	case 1: return page.Page_Meta{width = 600, height = 0}, true
	case 2: return page.Page_Meta{width = -1, height = 800}, true
	case 3: return page.Page_Meta{width = 600, height = -1}, true
	}
	return {}, false
}

nonfinite_dimensions_meta :: proc(state: rawptr, pg: u32) -> (page.Page_Meta, bool) {
	switch pg {
	case 0: return page.Page_Meta{width = math.nan_f32(), height = 800}, true
	case 1: return page.Page_Meta{width = 600, height = math.nan_f32()}, true
	case 2: return page.Page_Meta{width = math.inf_f32(1), height = 800}, true
	case 3: return page.Page_Meta{width = 600, height = math.inf_f32(-1)}, true
	}
	return {}, false
}

// Exhaustion must not reuse a geometry frame or partially change its transform.
@(test)
test_layout_frame_exhaustion_is_transactional :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {return}
	defer close(h)
	v := view_of(h)
	v.frame = max(u64) - 1
	v.layout.frame = v.frame
	last_pane := v.pane
	last_pane.x += 1
	testing.expect_value(t, set_viewport(h, last_pane, v.target), Error.None)
	testing.expect_value(t, v.frame, max(u64))
	testing.expect_value(t, v.layout.frame, max(u64))
	testing.expect(t, v.pane == last_pane, "last available frame commits its transform")
	old_pane, old_card, old_layout := v.pane, v.card, v.layout
	testing.expect_value(t, set_card_size(h, old_card + 1), Error.Overflow)
	testing.expect(t, v.card == old_card && v.layout == old_layout, "failed reflow preserves layout")
	pane := old_pane
	pane.x += 1
	testing.expect_value(t, set_viewport(h, pane, v.target), Error.Overflow)
	testing.expect(t, v.pane == old_pane && v.layout == old_layout, "failed origin change preserves transform")
	testing.expect_value(t, set_viewport(h, old_pane, v.target), Error.None)
	testing.expect_value(t, v.frame, max(u64))
}

// Non-finite dimensions must not enter layout arithmetic.
@(test)
test_nonfinite_dimensions_use_fallback_aspect :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 4) {return}
	defer env_destroy(t, &env)
	table := fix_table
	table.page_meta = nonfinite_dimensions_meta
	source := page.Page_Source{state = &env.fx, table = &table}
	o: Owner
	h, err := init(&o, &env.reg, source, DEFAULT_LIMITS, env.alloc)
	if !testing.expect_value(t, err, Error.None) {return}
	defer close(h)
	testing.expect_value(t, set_card_size(h, 120), Error.None)
	testing.expect_value(t, set_viewport(h, PANE, target_params()), Error.None)
	s, _ := snapshot(h)
	seen := 0
	for cell in s.cells {
		if cell.page < 4 && cell.ok {
			seen += 1
			testing.expect_value(t, cell.aspect, f64(0.75))
		}
	}
	testing.expect_value(t, seen, 4)
}

// Invalid dimensions are treated like absent metadata, independently per page.
@(test)
test_invalid_dimensions_use_fallback_aspect :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 4) {return}
	defer env_destroy(t, &env)
	table := fix_table
	table.page_meta = invalid_dimensions_meta
	source := page.Page_Source{state = &env.fx, table = &table}
	o: Owner
	h, err := init(&o, &env.reg, source, DEFAULT_LIMITS, env.alloc)
	if !testing.expect_value(t, err, Error.None) {return}
	defer close(h)
	testing.expect_value(t, set_card_size(h, 120), Error.None)
	testing.expect_value(t, set_viewport(h, PANE, target_params()), Error.None)
	s, _ := snapshot(h)
	seen := 0
	for cell in s.cells {
		if cell.page < 4 && cell.ok {
			seen += 1
			testing.expect_value(t, cell.aspect, f64(0.75))
		}
	}
	testing.expect_value(t, seen, 4)
}

// Capacity is checked across highlights, and rejection preserves the previous owned data.
@(test)
test_highlight_rectangle_limit_is_transactional :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	limits := DEFAULT_LIMITS
	limits.max_rects = 1
	o: Owner
	h, err := init(&o, &env.reg, env_source(&env), limits, env.alloc)
	if !testing.expect_value(t, err, Error.None) {return}
	defer close(h)
	rects := [1]page.Norm_Rect{}
	hs := [2]page.Page_Highlight{
		{id = 1, rects = rects[:], rgba = {1, 0, 0, 1}},
		{id = 2, rects = rects[:], rgba = {0, 1, 0, 1}},
	}
	testing.expect_value(t, set_highlights(h, hs[:1]), Error.None)
	testing.expect_value(t, set_highlights(h, hs[:]), Error.Capacity)
	// Input validation takes precedence even when the first rectangle run has
	// already exhausted the limit. The previous highlight remains installed.
	hs[1].rgba = {2, 0, 0, 1}
	testing.expect_value(t, set_highlights(h, hs[:]), Error.Bad_Input)
	v := view_of(h)
	testing.expect_value(t, v.rect_total, 1)
	testing.expect_value(t, len(v.highlights), 1)
	testing.expect_value(t, v.highlights[0].id, u64(1))
}

// An empty source must remain inert through layout, input, and frame ownership.
@(test)
test_empty_document_has_no_focus_hits_or_demand :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 0) {return}
	defer env_destroy(t, &env)
	o: Owner
	h, err := init(&o, &env.reg, env_source(&env), DEFAULT_LIMITS, env.alloc)
	if !testing.expect_value(t, err, Error.None) {return}
	defer close(h)
	testing.expect_value(t, set_viewport(h, PANE, target_params()), Error.None)
	s, _ := snapshot(h)
	testing.expect(t, !s.has_focus && len(s.cells) == 0, "empty document has no focus or cells")
	r := key(h, .Down, true)
	testing.expect(t, !r.consumed && r.event.kind == .None, "navigation bubbles")
	_, hit_ok, hit_err := hit(h, grid.Point{10, 10})
	testing.expect_value(t, hit_err, Error.None)
	testing.expect(t, !hit_ok, "empty document has no hit")
	id, perr := prepare(h, nil)
	testing.expect_value(t, perr, Error.None)
	s, _ = snapshot(h)
	testing.expect_value(t, len(s.wanted), 0)
	testing.expect(t, rd.frame_abort(id), "empty frame remains host-owned")
}

// The final row of [7,12) has only one card. Its missing right-hand slot
// must not alias another page; absent metadata for page 8 uses a 3:4 fit.
@(test)
test_partial_final_row_hit_and_metadata_fallback :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {return}
	defer close(h)
	s, _ := snapshot(h)
	found := false
	for cell in s.cells {
		if cell.page == 8 && cell.ok {
			found = true
			testing.expect_value(t, cell.aspect, f64(0.75))
			testing.expect_value(t, cell.rect.right - cell.rect.left, f64(120))
			testing.expect_value(t, cell.rect.bottom - cell.rect.top, f64(160))
		}
	}
	testing.expect(t, found, "absent metadata page is in the visible window")
	key(h, .Down, true)
	key(h, .Down, true)
	s, _ = snapshot(h)
	testing.expect_value(t, s.focus, u32(11))
	found = false
	for cell in s.cells {
		if cell.page != 11 || !cell.ok {continue}
		found = true
		y := (cell.rect.top + cell.rect.bottom) / 2
		x := (cell.rect.left + cell.rect.right) / 2
		got, hit_ok, err := hit(h, grid.Point{x, y})
		testing.expect_value(t, err, Error.None)
		testing.expect(t, hit_ok && got.page == 11, "last card hits its absolute page")
		_, hole, hole_err := hit(h, grid.Point{x + 128, y})
		testing.expect_value(t, hole_err, Error.None)
		testing.expect(t, !hole, "partial final row has no right-hand card")
	}
	testing.expect(t, found, "last page is visible after navigation")
}

@(test)
test_identical_viewport_keeps_hover_and_clean_frame :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {return}
	defer close(h)
	pointer_move(h, Capture_Id{}, grid.Point{10, 10})
	before, _ := snapshot(h)
	testing.expect(t, before.has_hover, "fixture has a hovered page")
	take_dirty(h)
	testing.expect_value(t, set_viewport(h, before.pane, target_params()), Error.None)
	after, _ := snapshot(h)
	dirty, _ := take_dirty(h)
	testing.expect(t, after.has_hover, "unchanged viewport preserves hover")
	testing.expect_value(t, after.frame, before.frame)
	testing.expect(t, !dirty, "unchanged viewport does not request a repaint")
}

@(test)
test_select_enter_is_inert_and_keeps_the_capture :: proc(t: ^testing.T) {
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
	r := key(h, .Enter, true)
	testing.expect(t, !r.release_capture && !r.consumed && r.event.kind == .None, "Select Enter is inert")
	s, _ := snapshot(h)
	testing.expect_value(t, s.capture.serial, down.capture.serial)
	up := pointer_up(h, down.capture, grid.Point{10, 10})
	testing.expect(t, up.release_capture, "the capture still completes normally")
}

@(test)
test_browse_enter_retires_a_pending_press :: proc(t: ^testing.T) {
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
	down := pointer_down(h, grid.Point{10, 10})
	r := key(h, .Enter, true)
	testing.expect_value(t, r.event.kind, Event_Kind.Page_Activated)
	testing.expect(t, r.release_capture, "Browse Enter retires the press and releases the capture")
	up := pointer_up(h, down.capture, grid.Point{10, 10})
	testing.expect_value(t, up.event.kind, Event_Kind.None)
}

@(test)
test_retired_serial_is_inert_for_move_and_up :: proc(t: ^testing.T) {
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
	old := pointer_down(h, grid.Point{10, 10})
	cur := pointer_down(h, grid.Point{20, 20}) // retires the first press, same generation
	testing.expect(t, cur.capture.serial != old.capture.serial, "a new serial")
	before, _ := snapshot(h)
	mv := pointer_move(h, old.capture, grid.Point{60, 80})
	testing.expect(t, !mv.invalidate && !mv.release_capture && !mv.consumed, "a retired serial move is inert")
	up := pointer_up(h, old.capture, grid.Point{60, 80})
	testing.expect(t, !up.invalidate && !up.release_capture && up.event.kind == .None, "a retired serial release is inert")
	after, _ := snapshot(h)
	testing.expect_value(t, after.capture.serial, cur.capture.serial)
	testing.expect_value(t, len(after.samples), len(before.samples))
}

@(test)
test_replace_preserves_the_live_frame_budget :: proc(t: ^testing.T) {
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
	ids: [3]rd.Frame_Id
	for i in 0 ..< 3 {
		id, err := prepare(h, nil)
		testing.expect_value(t, err, Error.None)
		ids[i] = id
	}
	nh, rerr := replace(h, env_source(&env))
	testing.expect_value(t, rerr, Error.None)
	s, _ := snapshot(nh)
	testing.expect_value(t, s.live_frames, 3)
	_, perr := prepare(nh, nil)
	testing.expect_value(t, perr, Error.Capacity)
	for id in ids {
		testing.expect(t, rd.frame_abort(id), "host aborts its frame")
	}
	last, perr2 := prepare(nh, nil)
	testing.expect_value(t, perr2, Error.None) // pruned: budget is free again
	testing.expect(t, rd.frame_abort(last), "host aborts the final frame")
	close(nh)
}

@(test)
test_init_rejects_nil_callbacks_and_conflicting_bindings :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {
		return
	}
	defer env_destroy(t, &env)
	partial := fix_table
	partial.page_meta = nil
	o: Owner
	_, err := init(&o, &env.reg, page.Page_Source{state = &env.fx, table = &partial}, DEFAULT_LIMITS, env.alloc)
	testing.expect_value(t, err, Error.Bad_Input)
	partial = fix_table
	partial.text_layer = nil
	_, err = init(&o, &env.reg, page.Page_Source{state = &env.fx, table = &partial}, DEFAULT_LIMITS, env.alloc)
	testing.expect_value(t, err, Error.Bad_Input)
	h, herr := init(&o, &env.reg, env_source(&env), DEFAULT_LIMITS, env.alloc)
	testing.expect_value(t, herr, Error.None)
	// The same source id with another state must be rejected, not trap in cache_register.
	other: Fixture
	other.count = 12
	o2: Owner
	_, err = init(&o2, &env.reg, page.Page_Source{state = &other, table = &fix_table}, DEFAULT_LIMITS, env.alloc)
	testing.expect_value(t, err, Error.Bad_Input)
	_, rerr := replace(h, page.Page_Source{state = &other, table = &fix_table})
	testing.expect_value(t, rerr, Error.Bad_Input)
	s, serr := snapshot(h)
	testing.expect_value(t, serr, Error.None)
	testing.expect_value(t, s.generation, h.generation) // the old view is untouched
	testing.expect(t, close(h), "close")
}

@(test)
test_extract_rejects_a_foreign_owner_and_a_notified_completion :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {
		return
	}
	defer env_destroy(t, &env)
	o1, o2: Owner
	h1, ok := open_example(t, &env, &o1)
	if !ok {
		return
	}
	defer close(h1)
	h2, ok2 := open_example(t, &env, &o2)
	if !ok2 {
		return
	}
	defer close(h2)
	for h in ([2]Handle{h1, h2}) {
		testing.expect_value(t, set_mode(h, .Select), Error.None)
	}
	down := pointer_down(h1, grid.Point{10, 10})
	pointer_move(h1, down.capture, grid.Point{60, 80})
	up := pointer_up(h1, down.capture, grid.Point{60, 80})
	testing.expect_value(t, up.event.kind, Event_Kind.Lasso_Done)
	_, _, err := extract(h2, up.event, env.alloc)
	testing.expect_value(t, err, Error.Stale) // a different Owner never extracts
	// A registry notification after the event invalidates the borrowed samples.
	rd.registry_deliver(&env.reg, snapshot_token(h1))
	_, _, err = extract(h1, up.event, env.alloc)
	testing.expect_value(t, err, Error.Stale)
	// pointer_leave always expires a pending completion.
	down = pointer_down(h1, grid.Point{10, 10})
	pointer_move(h1, down.capture, grid.Point{60, 80})
	up = pointer_up(h1, down.capture, grid.Point{60, 80})
	testing.expect_value(t, up.event.kind, Event_Kind.Lasso_Done)
	pointer_leave(h1)
	_, _, err = extract(h1, up.event, env.alloc)
	testing.expect_value(t, err, Error.Stale)
}

snapshot_token :: proc(h: Handle) -> rd.Token {
	s, _ := snapshot(h)
	return s.token
}

// A later stroke on the same page can reuse the samples buffer. An old event
// must not consume the later completion, even when page and sample count match.
@(test)
test_old_lasso_cannot_consume_new_same_page_completion :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {return}
	defer close(h)
	testing.expect_value(t, set_mode(h, .Select), Error.None)
	first_down := pointer_down(h, grid.Point{10, 10})
	pointer_move(h, first_down.capture, grid.Point{60, 80})
	first := pointer_up(h, first_down.capture, grid.Point{60, 80})
	if !testing.expect_value(t, first.event.kind, Event_Kind.Lasso_Done) {return}
	second_down := pointer_down(h, grid.Point{10, 10})
	pointer_move(h, second_down.capture, grid.Point{60, 80})
	second := pointer_up(h, second_down.capture, grid.Point{60, 80})
	if !testing.expect_value(t, second.event.kind, Event_Kind.Lasso_Done) {return}
	testing.expect_value(t, first.event.page, second.event.page)
	testing.expect_value(t, len(first.event.points), len(second.event.points))
	testing.expect(t, first.event.serial != second.event.serial, "each stroke has a distinct serial")
	_, _, old_err := extract(h, first.event, env.alloc)
	testing.expect_value(t, old_err, Error.Stale)
	sel, found, new_err := extract(h, second.event, env.alloc)
	testing.expect_value(t, new_err, Error.None)
	if found {page.selection_destroy(&sel)}
	_, _, repeat_err := extract(h, second.event, env.alloc)
	testing.expect_value(t, repeat_err, Error.Stale)
}

@(test)
test_take_dirty_expires_lasso_completion :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {return}
	defer close(h)
	testing.expect_value(t, set_mode(h, .Select), Error.None)
	// Establish that this fixture can extract an identical completed stroke.
	control_down := pointer_down(h, grid.Point{10, 10})
	pointer_move(h, control_down.capture, grid.Point{60, 80})
	control := pointer_up(h, control_down.capture, grid.Point{60, 80})
	if !testing.expect_value(t, control.event.kind, Event_Kind.Lasso_Done) {return}
	sel, found, control_err := extract(h, control.event, env.alloc)
	if found {page.selection_destroy(&sel)}
	if !testing.expect_value(t, control_err, Error.None) {return}
	down := pointer_down(h, grid.Point{10, 10})
	pointer_move(h, down.capture, grid.Point{60, 80})
	up := pointer_up(h, down.capture, grid.Point{60, 80})
	if !testing.expect_value(t, up.event.kind, Event_Kind.Lasso_Done) {return}
	_, dirty_err := take_dirty(h)
	testing.expect_value(t, dirty_err, Error.None)
	_, _, err := extract(h, up.event, env.alloc)
	testing.expect_value(t, err, Error.Stale)
	// Expiring one completion must not prevent a later one from being used.
	recovery_down := pointer_down(h, grid.Point{10, 10})
	pointer_move(h, recovery_down.capture, grid.Point{60, 80})
	recovery := pointer_up(h, recovery_down.capture, grid.Point{60, 80})
	if !testing.expect_value(t, recovery.event.kind, Event_Kind.Lasso_Done) {return}
	sel, found, err = extract(h, recovery.event, env.alloc)
	if found {page.selection_destroy(&sel)}
	testing.expect_value(t, err, Error.None)
}

@(test)
test_press_origin_survives_a_pane_move_and_clip_changes_retire_browse :: proc(t: ^testing.T) {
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
	// Moving only the origin keeps the layout but must advance the frame (Stale_Frame for presses).
	tp := target_params()
	tp.logical = {400, 400}
	tp.pixels = {400, 400}
	tp.clip = {0, 0, 400, 400}
	testing.expect_value(t, set_viewport(h, Bounds{10, 20, 248, 200}, tp), Error.None)
	after, _ := snapshot(h)
	testing.expect(t, after.frame > before.frame, "an origin change advances the frame")
	testing.expect_value(t, after.effective_clip.x, 10)
	// A press survives nothing: it was armed on the previous frame in a separate check.
	down := pointer_down(h, grid.Point{20, 30})
	testing.expect(t, down.capture.serial != 0, "press at the moved origin")
	testing.expect_value(t, set_viewport(h, Bounds{10, 20, 248, 200}, tp), Error.None)
	up := pointer_up(h, down.capture, grid.Point{20, 30})
	testing.expect_value(t, up.event.kind, Event_Kind.Page_Activated) // an equal viewport keeps the press
	// Changing only the inherited clip invalidates a Browse press even when the
	// release remains inside both clips. The release must still refresh hover.
	down = pointer_down(h, grid.Point{20, 30})
	testing.expect(t, down.capture.serial != 0, "press before clip change")
	before, _ = snapshot(h)
	tp.clip = {15, 25, 380, 370}
	testing.expect_value(t, set_viewport(h, Bounds{10, 20, 248, 200}, tp), Error.None)
	after, _ = snapshot(h)
	testing.expect(t, after.frame > before.frame, "clip change advances the frame")
	up = pointer_up(h, down.capture, grid.Point{20, 30})
	testing.expect(t, up.release_capture, "stale press releases capture")
	testing.expect(t, up.event.kind != Event_Kind.Page_Activated, "stale press cannot activate")
	after, _ = snapshot(h)
	testing.expect(t, after.has_hover, "release refreshes hover after cancellation")
	// A target scale outside f32 range is rejected before any demand is published.
	bad := tp
	bad.logical = {1e-300, 1e-300} // scale 4e302 overflows f32
	testing.expect_value(t, set_viewport(h, Bounds{10, 20, 248, 200}, bad), Error.Bad_Input)
}

@(test)
test_zero_width_pane_keeps_arrows_working :: proc(t: ^testing.T) {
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
	testing.expect_value(t, set_viewport(h, Bounds{0, 0, 0, 200}, target_params()), Error.None)
	r := key(h, .Right, true)
	testing.expect_value(t, r.err, Error.None)
	s, _ := snapshot(h)
	testing.expect(t, !s.has_layout, "no layout in a zero width pane")
}

@(test)
test_pointer_hover_follows_cancelled_release_and_clip_miss :: proc(t: ^testing.T) {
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
	pointer_move(h, Capture_Id{}, grid.Point{10, 10})
	s, _ := snapshot(h)
	testing.expect(t, s.has_hover, "hover set")
	r := pointer_down(h, grid.Point{900, 900}) // clip miss
	testing.expect(t, r.capture.serial == 0, "no capture on a miss")
	s, _ = snapshot(h)
	testing.expect(t, !s.has_hover, "a press that misses the clip clears hover")
}

@(test)
test_nonzero_capture_identity_with_zero_serial_is_inert :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {return}
	defer close(h)
	_ = pointer_move(h, Capture_Id{}, grid.Point{10, 10})
	before, _ := snapshot(h)
	testing.expect(t, before.has_hover, "zero identity permits hover")
	bad := pointer_move(h, Capture_Id{owner = &o}, grid.Point{900, 900})
	testing.expect(t, !bad.invalidate && !bad.consumed, "partial identity is inert")
	after, _ := snapshot(h)
	testing.expect(t, after.has_hover && after.hover == before.hover, "partial identity preserves hover")
	bad = pointer_move(h, Capture_Id{generation = h.generation}, grid.Point{900, 900})
	testing.expect(t, !bad.invalidate && !bad.consumed, "generation alone is inert")
	after, _ = snapshot(h)
	testing.expect(t, after.has_hover && after.hover == before.hover, "generation alone preserves hover")
	_ = pointer_move(h, Capture_Id{}, grid.Point{900, 900})
	after, _ = snapshot(h)
	testing.expect(t, !after.has_hover, "zero identity still updates hover")
}

@(test)
test_prepare_rejects_unbound_keys_and_caps_registry_frames :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {
		return
	}
	defer env_destroy(t, &env)
	// A key whose source id is not live in the cache is rejected before any lease is taken.
	d := rd.Page_Desc {
		page    = 0,
		bounds  = {0, 0, 10, 10},
		clip    = {0, 0, 10, 10},
		has_key = true,
	}
	d.key.source_id = 0xBAD
	d.key.page = 0
	d.key.lod = .Thumbnail
	d.key.width_px = 10
	_, err := rd.prepare_pages(&env.reg, nil, target_params(), []rd.Page_Desc{d}, env.alloc)
	testing.expect_value(t, err, rd.Error.Bad_Input)
	// The per-registry frame table is capped.
	ids := make([dynamic]rd.Frame_Id, 0, rd.MAX_REGISTRY_FRAMES, env.alloc)
	defer delete(ids)
	for _ in 0 ..< rd.MAX_REGISTRY_FRAMES {
		id, perr := rd.prepare_pages(&env.reg, nil, target_params(), nil, env.alloc)
		testing.expect_value(t, perr, rd.Error.None)
		append(&ids, id)
	}
	_, err = rd.prepare_pages(&env.reg, nil, target_params(), nil, env.alloc)
	testing.expect_value(t, err, rd.Error.Overflow)
	for id in ids {
		rd.frame_abort(id)
	}
}

// Retry 11 regressions.

@(test)
test_rejected_prepare_keeps_a_pending_completion :: proc(t: ^testing.T) {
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
	pointer_move(h, down.capture, grid.Point{60, 80})
	up := pointer_up(h, down.capture, grid.Point{60, 80})
	testing.expect_value(t, up.event.kind, Event_Kind.Lasso_Done)
	// An unready Gpu is rejected before any state changes.
	bad: rd.Gpu
	_, perr := prepare(h, &bad)
	testing.expect(t, perr != .None, "an unready gpu is rejected")
	sel, found, err := extract(h, up.event, env.alloc)
	testing.expect_value(t, err, Error.None)
	if found {
		page.selection_destroy(&sel)
	}
}

// Registry exhaustion must not consume the completed stroke, and releasing
// the competing frames must allow a subsequent preparation to succeed.
@(test)
test_capacity_failure_preserves_lasso_and_allows_retry :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {return}
	defer close(h)
	baseline, err := prepare(h, nil)
	if !testing.expect_value(t, err, Error.None) {return}
	testing.expect(t, rd.frame_abort(baseline), "baseline frame is releasable")
	testing.expect_value(t, set_mode(h, .Select), Error.None)
	down := pointer_down(h, grid.Point{10, 10})
	pointer_move(h, down.capture, grid.Point{60, 80})
	up := pointer_up(h, down.capture, grid.Point{60, 80})
	if !testing.expect_value(t, up.event.kind, Event_Kind.Lasso_Done) {return}
	ids := make([dynamic]rd.Frame_Id, 0, rd.MAX_REGISTRY_FRAMES, env.alloc)
	defer delete(ids)
	defer {
		for id in ids {rd.frame_abort(id)}
	}
	for _ in 0 ..< rd.MAX_REGISTRY_FRAMES {
		id, perr := rd.prepare_pages(&env.reg, nil, target_params(), nil, env.alloc)
		if !testing.expect_value(t, perr, rd.Error.None) {return}
		append(&ids, id)
	}
	_, err = prepare(h, nil)
	testing.expect_value(t, err, Error.Capacity)
	s, _ := snapshot(h)
	testing.expect(t, s.dirty, "failed preparation requests another frame")
	sel, found, extract_err := extract(h, up.event, env.alloc)
	if found {page.selection_destroy(&sel)}
	testing.expect_value(t, extract_err, Error.None)
	for id in ids {testing.expect(t, rd.frame_abort(id), "competing frame is releasable")}
	clear(&ids)
	retry, retry_err := prepare(h, nil)
	if testing.expect_value(t, retry_err, Error.None) {
		testing.expect(t, rd.frame_abort(retry), "retry frame is releasable")
	}
}

@(test)
test_escape_retiring_a_lasso_marks_the_view_dirty :: proc(t: ^testing.T) {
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
	take_dirty(h)
	r := key(h, .Escape, true)
	testing.expect(t, r.release_capture, "Escape releases the capture")
	dirty, _ := take_dirty(h)
	testing.expect(t, dirty, "the cleared stroke must be repainted")
	// A miss press retires a stroke too.
	down = pointer_down(h, grid.Point{10, 10})
	take_dirty(h)
	r = pointer_down(h, grid.Point{-500, -500})
	testing.expect(t, r.release_capture, "a miss press releases the old capture")
	dirty, _ = take_dirty(h)
	testing.expect(t, dirty, "a miss press that retires a stroke repaints")
}

@(test)
test_hidden_view_reads_no_metadata_until_shown :: proc(t: ^testing.T) {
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
	before := intrinsics.atomic_load(&env.fx.metas)
	testing.expect_value(t, set_card_size(h, 200), Error.None)
	testing.expect_value(t, set_range(h, grid.Page_Range{0, 12}), Error.None)
	testing.expect_value(t, intrinsics.atomic_load(&env.fx.metas), before)
	testing.expect_value(t, set_visible(h, true), Error.None)
	testing.expect(t, intrinsics.atomic_load(&env.fx.metas) > before, "metadata is read once shown")
}

@(test)
test_registry_tracks_bindings_through_public_api_only :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {
		return
	}
	defer env_destroy(t, &env)
	src := env_source(&env)
	testing.expect(t, !rd.registry_source_live(&env.reg, 1), "nothing is bound yet")
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {
		return
	}
	sid := page.page_source_id(src)
	testing.expect(t, rd.registry_source_live(&env.reg, sid), "the catalog binds its source")
	other := src
	other.state = rawptr(uintptr(&env.fx) + 8)
	testing.expect(t, !rd.registry_source_compatible(&env.reg, other), "a conflicting state is refused")
	o2: Owner
	_, err := init(&o2, &env.reg, other, DEFAULT_LIMITS, env.alloc)
	testing.expect_value(t, err, Error.Bad_Input)
	testing.expect(t, !rd.registry_source_compatible(nil, src), "a nil registry fails closed")
	close(h)
	testing.expect(t, !rd.registry_source_live(&env.reg, sid), "the last consumer unbinds the source")
}

// Retry 15 regressions.

@(test)
test_rejected_prepare_publishes_no_demand :: proc(t: ^testing.T) {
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
	ids := make([dynamic]rd.Frame_Id, 0, rd.MAX_REGISTRY_FRAMES, env.alloc)
	defer delete(ids)
	for _ in 0 ..< rd.MAX_REGISTRY_FRAMES {
		id, perr := rd.prepare_pages(&env.reg, nil, target_params(), nil, env.alloc)
		testing.expect_value(t, perr, rd.Error.None)
		append(&ids, id)
	}
	_, _ = take_dirty(h)
	_, err := prepare(h, nil)
	testing.expect_value(t, err, Error.Capacity)
	s, _ := snapshot(h)
	testing.expect_value(t, len(s.wanted), 0)
	testing.expect(t, s.dirty, "a rejected preparation requests a retry")
	for id in ids {
		rd.frame_abort(id)
	}
	// Frame ids exhausted: the Overflow category is preserved, still without demand.
	saved := env.reg.next_frame
	env.reg.next_frame = max(u64)
	_, err = prepare(h, nil)
	testing.expect_value(t, err, Error.Overflow)
	s, _ = snapshot(h)
	testing.expect_value(t, len(s.wanted), 0)
	env.reg.next_frame = saved
	id, err2 := prepare(h, nil)
	testing.expect_value(t, err2, Error.None)
	s, _ = snapshot(h)
	testing.expect(t, len(s.wanted) > 0, "a successful prepare publishes the window")
	rd.frame_abort(id)
}

@(test)
test_hide_show_prepare_withdraws_then_republishes_wanted :: proc(t: ^testing.T) {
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
	id, err := prepare(h, nil)
	testing.expect_value(t, err, Error.None)
	s, _ := snapshot(h)
	testing.expect(t, len(s.wanted) > 0, "a visible prepare publishes the window")
	rd.frame_abort(id)
	// Hiding withdraws by disabling the consumer: wanted is empty at once, no cache_request(nil).
	testing.expect_value(t, set_visible(h, false), Error.None)
	s, _ = snapshot(h)
	testing.expect_value(t, len(s.wanted), 0)
	// Showing alone publishes nothing; the next prepare re-enables the consumer and publishes.
	testing.expect_value(t, set_visible(h, true), Error.None)
	s, _ = snapshot(h)
	testing.expect_value(t, len(s.wanted), 0)
	id, err = prepare(h, nil)
	testing.expect_value(t, err, Error.None)
	s, _ = snapshot(h)
	testing.expect(t, len(s.wanted) > 0, "prepare after show republishes the window")
	rd.frame_abort(id)
}

// An empty window can remove its core demand without leaving dormant keys
// when no shared deferrals need preservation.
@(test)
test_empty_window_removes_dormant_keys_without_disabling_consumer :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {return}
	defer close(h)
	id, err := prepare(h, nil)
	if !testing.expect_value(t, err, Error.None) {return}
	rd.frame_abort(id)
	v := view_of(h)
	if !testing.expect(t, len(v.demand) > 0, "baseline has demand") {return}
	if !testing.expect_value(t, pc.deferred_count(pc.cache_core(v.cache)), 0) {return}
	testing.expect_value(t, set_range(h, grid.Page_Range{0, 0}), Error.None)
	testing.expect_value(t, len(v.demand), 0)
	testing.expect(t, !v.consumer_off, "empty demand was removed without leaving dormant keys")
}

// Emptying one catalog must not cancel a peer's shared in-flight thumbnail.
// A dormant old window must not be resurrected when joining a new one.
@(test)
test_dormant_geometry_joins_only_current_pending_key :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	first, second: Owner
	h1, ok1 := open_example(t, &env, &first)
	if !ok1 {return}
	defer close(h1)
	h2, ok2 := open_example(t, &env, &second)
	if !ok2 {return}
	defer close(h2)
	if !testing.expect_value(t, set_range(h1, grid.Page_Range{7, 8}), Error.None) {return}
	id, err := prepare(h1, nil)
	if !testing.expect_value(t, err, Error.None) {return}
	if !testing.expect(t, rd.frame_abort(id)) {return}
	if !settle(t, &env) {return}
	old_state, _ := snapshot(h1)
	if !testing.expect_value(t, len(old_state.published_demand), 1) {return}
	old := old_state.published_demand[0]
	core := pc.cache_core(&env.cache)
	if !testing.expect_value(t, pc.inspect(core, old).lookup, pc.Lookup.Ready) {return}
	if !testing.expect_value(t, set_range(h1, grid.Page_Range{9, 10}), Error.None) {return}
	if !testing.expect(t, !pc.demanded(core, old), "old geometry withdrawn") {return}
	if !testing.expect_value(t, set_range(h2, grid.Page_Range{9, 10}), Error.None) {return}
	intrinsics.atomic_store(&env.fx.gate, true)
	defer intrinsics.atomic_store(&env.fx.gate, false)
	id, err = prepare(h2, nil)
	if !testing.expect_value(t, err, Error.None) {return}
	if !testing.expect(t, rd.frame_abort(id)) {return}
	peer, _ := snapshot(h2)
	if !testing.expect_value(t, len(peer.published_demand), 1) {return}
	current := peer.published_demand[0]
	if !testing.expect(t, current != old, "new geometry has a distinct key") {return}
	before := pc.inspect(core, current)
	if !testing.expect_value(t, before.lookup, pc.Lookup.Pending) {return}
	jobs := pc.job_count(core)
	if !testing.expect(t, jobs > 0 && pc.deferred_count(core) == 0, "pending baseline without deferrals") {return}
	id, err = prepare(h1, nil)
	if !testing.expect_value(t, err, Error.None) {return}
	if !testing.expect(t, rd.frame_abort(id)) {return}
	joined, _ := snapshot(h1)
	if !testing.expect(t, joined.demand_active, "joining catalog contributes demand") {return}
	if !testing.expect_value(t, len(joined.published_demand), 1) {return}
	testing.expect_value(t, joined.published_demand[0], current)
	testing.expect(t, !pc.demanded(core, old), "joining did not restore obsolete demand")
	testing.expect_value(t, pc.job_count(core), jobs)
	// Repeated redraws while the peer's worker is gated must neither launch a
	// replacement nor resurrect the obsolete geometry. Check the generation
	// after each public prepare, rather than only after peer withdrawal.
	for _ in 0..<3 {
		retry, retry_err := prepare(h1, nil)
		if !testing.expect_value(t, retry_err, Error.None) {return}
		if !testing.expect(t, rd.frame_abort(retry), "joined redraw frame is releasable") {return}
		retry_state, retry_state_err := snapshot(h1)
		if !testing.expect_value(t, retry_state_err, Error.None) {return}
		if !testing.expect(t, retry_state.demand_active, "redraw retains joined demand") {return}
		if !testing.expect_value(t, len(retry_state.published_demand), 1) {return}
		testing.expect_value(t, retry_state.published_demand[0], current)
		testing.expect(t, pc.demanded(core, current), "joined key remains physically demanded")
		testing.expect(t, !pc.demanded(core, old), "redraw does not restore obsolete demand")
		testing.expect_value(t, pc.job_count(core), jobs)
		retry_entry := pc.inspect(core, current)
		testing.expect_value(t, retry_entry.lookup, pc.Lookup.Pending)
		testing.expect_value(t, retry_entry.generation, before.generation)
	}
	if !testing.expect_value(t, set_visible(h2, false), Error.None) {return}
	testing.expect(t, pc.demanded(core, current), "joining catalog retains the pending key")
	after := pc.inspect(core, current)
	testing.expect_value(t, after.lookup, pc.Lookup.Pending)
	testing.expect_value(t, after.generation, before.generation)
	testing.expect(t, !pc.demanded(core, old), "peer withdrawal does not restore obsolete demand")
	intrinsics.atomic_store(&env.fx.gate, false)
	if settle(t, &env) {
		// Completion must preserve the surviving consumer’s contribution and
		// admit the same generation, not merely leave a logical wanted key.
		completed, completed_err := snapshot(h1)
		testing.expect_value(t, completed_err, Error.None)
		testing.expect(t, completed.demand_active, "joining consumer remains active after completion")
		still_published := false
		for key in completed.published_demand {
			if key == current {still_published = true}
		}
		testing.expect(t, still_published && pc.demanded(core, current), "surviving consumer retains physical demand after completion")
		testing.expect(t, !pc.demanded(core, old), "completion does not restore obsolete demand")
		finished := pc.inspect(core, current)
		testing.expect_value(t, finished.lookup, pc.Lookup.Ready)
		testing.expect_value(t, finished.generation, before.generation)
	}
}

@(test)
test_empty_range_preserves_peer_pending_thumbnail :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	first, second: Owner
	h1, ok1 := open_example(t, &env, &first)
	if !ok1 {return}
	defer close(h1)
	h2, ok2 := open_example(t, &env, &second)
	if !ok2 {return}
	defer close(h2)
	intrinsics.atomic_store(&env.fx.gate, true)
	defer intrinsics.atomic_store(&env.fx.gate, false)
	id1, err1 := prepare(h1, nil)
	if !testing.expect_value(t, err1, Error.None) {return}
	testing.expect(t, rd.frame_abort(id1), "abort first frame")
	core := pc.cache_core(&env.cache)
	jobs_before_join := pc.job_count(core)
	if !testing.expect(t, jobs_before_join > 0, "baseline has an in-flight job") {return}
	id2, err2 := prepare(h2, nil)
	if !testing.expect_value(t, err2, Error.None) {return}
	testing.expect(t, rd.frame_abort(id2), "abort peer frame")
	testing.expect_value(t, pc.job_count(core), jobs_before_join)
	s1, _ := snapshot(h1)
	s2, _ := snapshot(h2)
	shared := false
	k: pc.Cache_Key
	for a in s1.wanted {
		for b in s2.wanted {
			if a == b && pc.inspect(core, a).lookup == .Pending {
				k = a
				shared = true
				break
			}
		}
		if shared {break}
	}
	if !testing.expect(t, shared, "baseline has a shared pending thumbnail") {return}
	if !testing.expect(t, s2.demand_active, "peer contributes cache demand") {return}
	peer_published := false
	for key in s2.published_demand {
		if key == k {peer_published = true}
	}
	if !testing.expect(t, peer_published && pc.demanded(core, k), "peer published the shared pending key") {return}
	before := pc.inspect(core, k)
	if !testing.expect_value(t, set_range(h1, grid.Page_Range{0, 0}), Error.None) {return}
	s1, _ = snapshot(h1)
	testing.expect_value(t, len(s1.wanted), 0)
	s2, _ = snapshot(h2)
	peer_wants := false
	for key in s2.wanted {
		if key == k {peer_wants = true}
	}
	testing.expect(t, peer_wants, "peer retains its demand")
	testing.expect(t, s2.demand_active && pc.demanded(core, k), "peer still contributes shared cache demand")
	testing.expect_value(t, pc.job_count(core), jobs_before_join)
	after := pc.inspect(core, k)
	testing.expect_value(t, after.lookup, pc.Lookup.Pending)
	testing.expect_value(t, after.generation, before.generation)
	intrinsics.atomic_store(&env.fx.gate, false)
	if settle(t, &env) {
		testing.expect_value(t, pc.inspect(core, k).lookup, pc.Lookup.Ready)
	}
}

// A nonempty range change also withdraws before the next prepare.
@(test)
test_range_change_withdraws_old_wanted_immediately :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {return}
	defer close(h)
	id, err := prepare(h, nil)
	if !testing.expect_value(t, err, Error.None) {return}
	rd.frame_abort(id)
	s, _ := snapshot(h)
	if !testing.expect(t, len(s.wanted) > 0, "initial demand") {return}
	old_range_key := false
	for k in s.wanted {
		if k.page >= 2 {old_range_key = true}
	}
	if !testing.expect(t, old_range_key, "baseline includes demand outside the replacement range") {return}
	testing.expect_value(t, set_range(h, grid.Page_Range{0, 2}), Error.None)
	s, _ = snapshot(h)
	for k in s.wanted {
		testing.expect(t, k.page < 2, "old-range demand must not remain visible")
	}
	// Withdrawal must not prevent a later prepare from publishing the new range.
	id, err = prepare(h, nil)
	if !testing.expect_value(t, err, Error.None) {return}
	rd.frame_abort(id)
	s, _ = snapshot(h)
	testing.expect(t, len(s.wanted) > 0, "replacement range can publish demand")
	for k in s.wanted {
		testing.expect(t, k.page < 2, "republished demand belongs to the replacement range")
	}
}

@(test)
test_card_resize_withdraws_old_window :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {return}
	defer close(h)
	id, err := prepare(h, nil)
	if !testing.expect_value(t, err, Error.None) {return}
	rd.frame_abort(id)
	v := view_of(h)
	if !testing.expect(t, len(v.demand) > 0, "initial window is published") {return}
	if !testing.expect_value(t, pc.deferred_count(pc.cache_core(v.cache)), 0) {return}
	testing.expect_value(t, set_card_size(h, 240), Error.None)
	testing.expect_value(t, len(v.demand), 0)
	testing.expect(t, !v.consumer_off, "withdrawal keeps the consumer enabled")
	if !wait_cancelled_result(t, &env) {return}
	id, err = prepare(h, nil)
	if !testing.expect_value(t, err, Error.None) {return}
	rd.frame_abort(id)
	testing.expect(t, len(v.demand) > 0, "next prepare publishes the resized window")
}

// A nonempty clip change replaces the hit frame even when grid geometry is
// unchanged. Its previous window must follow the same withdrawal path.
@(test)
test_clip_change_withdraws_old_window :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {return}
	defer close(h)
	id, err := prepare(h, nil)
	if !testing.expect_value(t, err, Error.None) {return}
	rd.frame_abort(id)
	v := view_of(h)
	if !testing.expect(t, len(v.demand) > 0, "initial window is published") {return}
	if !testing.expect_value(t, pc.deferred_count(pc.cache_core(v.cache)), 0) {return}
	tp := target_params()
	tp.clip = {0, 0, 100, 100}
	testing.expect_value(t, set_viewport(h, PANE, tp), Error.None)
	testing.expect_value(t, len(v.demand), 0)
	testing.expect(t, !v.consumer_off, "withdrawal keeps the consumer enabled")
	if !wait_cancelled_result(t, &env) {return}
	id, err = prepare(h, nil)
	if !testing.expect_value(t, err, Error.None) {return}
	rd.frame_abort(id)
	testing.expect(t, len(v.demand) > 0, "next prepare publishes the window")
}

// A resize must likewise withdraw only the resized catalog's demand, without
// dispatching new work or cancelling a shared in-flight thumbnail.
@(test)
test_card_resize_preserves_peer_pending_thumbnail :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	first, second: Owner
	h1, ok1 := open_example(t, &env, &first)
	if !ok1 {return}
	defer close(h1)
	h2, ok2 := open_example(t, &env, &second)
	if !ok2 {return}
	defer close(h2)
	intrinsics.atomic_store(&env.fx.gate, true)
	defer intrinsics.atomic_store(&env.fx.gate, false)
	id1, err1 := prepare(h1, nil)
	if !testing.expect_value(t, err1, Error.None) {return}
	testing.expect(t, rd.frame_abort(id1), "abort first frame")
	id2, err2 := prepare(h2, nil)
	if !testing.expect_value(t, err2, Error.None) {return}
	testing.expect(t, rd.frame_abort(id2), "abort peer frame")
	s1, _ := snapshot(h1)
	s2, _ := snapshot(h2)
	core := pc.cache_core(&env.cache)
	if !testing.expect_value(t, pc.deferred_count(core), 0) {return}
	shared := false
	k: pc.Cache_Key
	for a in s1.wanted {
		for b in s2.wanted {
			if a == b && pc.inspect(core, a).lookup == .Pending {
				k = a
				shared = true
				break
			}
		}
		if shared {break}
	}
	if !testing.expect(t, shared, "baseline has a shared pending thumbnail") {return}
	before := pc.inspect(core, k)
	jobs := pc.job_count(core)
	if !testing.expect_value(t, set_card_size(h1, 240), Error.None) {return}
	s1, _ = snapshot(h1)
	testing.expect_value(t, len(s1.wanted), 0)
	s2, _ = snapshot(h2)
	peer_still_wants := false
	for key in s2.wanted {
		if key == k {peer_still_wants = true}
	}
	testing.expect(t, peer_still_wants, "peer retains its demand")
	after := pc.inspect(core, k)
	testing.expect_value(t, after.lookup, pc.Lookup.Pending)
	testing.expect_value(t, after.generation, before.generation)
	testing.expect(t, pc.job_count(core) <= jobs, "resize does not dispatch additional jobs")
	intrinsics.atomic_store(&env.fx.gate, false)
	if settle(t, &env) {
		testing.expect_value(t, pc.inspect(core, k).lookup, pc.Lookup.Ready)
	}
}

// A range change must not cancel a thumbnail still demanded by a peer.
@(test)
test_range_change_preserves_peer_pending_thumbnail :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	first, second: Owner
	h1, ok1 := open_example(t, &env, &first)
	if !ok1 {return}
	defer close(h1)
	h2, ok2 := open_example(t, &env, &second)
	if !ok2 {return}
	defer close(h2)
	intrinsics.atomic_store(&env.fx.gate, true)
	defer intrinsics.atomic_store(&env.fx.gate, false)
	id1, err1 := prepare(h1, nil)
	if !testing.expect_value(t, err1, Error.None) {return}
	testing.expect(t, rd.frame_abort(id1), "abort first frame")
	id2, err2 := prepare(h2, nil)
	if !testing.expect_value(t, err2, Error.None) {return}
	testing.expect(t, rd.frame_abort(id2), "abort peer frame")
	s1, _ := snapshot(h1)
	s2, _ := snapshot(h2)
	core := pc.cache_core(&env.cache)
	shared := false
	k: pc.Cache_Key
	for a in s1.wanted {
		for b in s2.wanted {
			if a == b && a.page >= 2 && pc.inspect(core, a).lookup == .Pending {
				k = a
				shared = true
				break
			}
		}
		if shared {break}
	}
	if !testing.expect(t, shared, "baseline has a shared pending key outside the new range") {return}
	before := pc.inspect(core, k)
	if !testing.expect_value(t, set_range(h1, grid.Page_Range{0, 2}), Error.None) {return}
	s1, _ = snapshot(h1)
	for key in s1.wanted {
		testing.expect(t, key.page < 2, "changed catalog withdraws old demand immediately")
	}
	s2, _ = snapshot(h2)
	peer_still_wants := false
	for key in s2.wanted {
		if key == k {peer_still_wants = true}
	}
	testing.expect(t, peer_still_wants, "peer retains its demand")
	after := pc.inspect(core, k)
	testing.expect_value(t, after.lookup, pc.Lookup.Pending)
	testing.expect_value(t, after.generation, before.generation)
	intrinsics.atomic_store(&env.fx.gate, false)
	if settle(t, &env) {
		testing.expect_value(t, pc.inspect(core, k).lookup, pc.Lookup.Ready)
	}
}

// Empty geometry withdraws the old demand before another frame is prepared.
@(test)
test_empty_geometry_withdraws_wanted_immediately :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {return}
	defer close(h)
	id, err := prepare(h, nil)
	if !testing.expect_value(t, err, Error.None) {return}
	rd.frame_abort(id)
	s, _ := snapshot(h)
	testing.expect(t, len(s.wanted) > 0, "initial demand")
	tp := target_params()
	tp.clip.width = 0
	testing.expect_value(t, set_viewport(h, PANE, tp), Error.None)
	s, _ = snapshot(h)
	testing.expect_value(t, len(s.wanted), 0)
	testing.expect_value(t, set_viewport(h, PANE, target_params()), Error.None)
	id, err = prepare(h, nil)
	if !testing.expect_value(t, err, Error.None) {return}
	rd.frame_abort(id)
	s, _ = snapshot(h)
	testing.expect(t, len(s.wanted) > 0, "demand restored")
	testing.expect_value(t, set_range(h, grid.Page_Range{0, 0}), Error.None)
	s, _ = snapshot(h)
	testing.expect_value(t, len(s.wanted), 0)
}

// A hidden catalog must remove its pending job, and showing it must start fresh work.
// A shared key remains owned by the other visible catalog when one hides.
@(test)
test_hide_preserves_peer_pending_thumbnail :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	first, second: Owner
	h1, ok1 := open_example(t, &env, &first)
	if !ok1 {return}
	defer close(h1)
	h2, ok2 := open_example(t, &env, &second)
	if !ok2 {return}
	defer close(h2)
	intrinsics.atomic_store(&env.fx.gate, true)
	defer intrinsics.atomic_store(&env.fx.gate, false)
	id1, err1 := prepare(h1, nil)
	if !testing.expect_value(t, err1, Error.None) {return}
	testing.expect(t, rd.frame_abort(id1), "abort first frame")
	s1, _ := snapshot(h1)
	if !testing.expect(t, len(s1.wanted) > 0, "first catalog has demand") {return}
	k := s1.wanted[0]
	core := pc.cache_core(&env.cache)
	before := pc.inspect(core, k)
	if !testing.expect_value(t, before.lookup, pc.Lookup.Pending) {return}
	id2, err2 := prepare(h2, nil)
	if !testing.expect_value(t, err2, Error.None) {return}
	testing.expect(t, rd.frame_abort(id2), "abort peer frame")
	s2, _ := snapshot(h2)
	shared := false
	for key in s2.wanted {
		if key == k {shared = true}
	}
	if !testing.expect(t, shared, "peer also demands the pending key") {return}
	testing.expect_value(t, set_visible(h1, false), Error.None)
	after := pc.inspect(core, k)
	testing.expect_value(t, after.lookup, pc.Lookup.Pending)
	testing.expect_value(t, after.generation, before.generation)
	intrinsics.atomic_store(&env.fx.gate, false)
	if settle(t, &env) {
		testing.expect_value(t, pc.inspect(core, k).lookup, pc.Lookup.Ready)
	}
}

@(test)
test_hidden_replacement_dispatches_only_after_show_and_prepare :: proc(t: ^testing.T) {
	check_hidden_replacement(t, true)
	check_hidden_replacement(t, false)
}

@(private)
check_hidden_replacement :: proc(t: ^testing.T, same_source: bool) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {return}
	defer close(h)
	if !testing.expect_value(t, set_visible(h, false), Error.None) {return}
	src := env_source(&env)
	other := Fixture{count = 12}
	table := fix_table
	table.source_id = proc(_: rawptr) -> u64 {return FIX_ID + 1}
	if !same_source {
		src = page.Page_Source{state = &other, table = &table}
	}
	nh, err := replace(h, src)
	if !testing.expect_value(t, err, Error.None) {return}
	defer close(nh)
	fx := (^Fixture)(src.state)
	intrinsics.atomic_store(&fx.gate, true)
	defer intrinsics.atomic_store(&fx.gate, false)
	core := pc.cache_core(&env.cache)
	_, stale := snapshot(h)
	testing.expect_value(t, stale, Error.Stale)
	frame, prep := prepare(nh, nil)
	if !testing.expect_value(t, prep, Error.None) {return}
	testing.expect(t, rd.frame_abort(frame))
	hidden, herr := snapshot(nh)
	testing.expect_value(t, herr, Error.None)
	testing.expect(t, !hidden.visible && !hidden.demand_active && len(hidden.wanted) == 0)
	testing.expect_value(t, pc.job_count(core), 0)
	if !testing.expect_value(t, set_visible(nh, true), Error.None) {return}
	testing.expect_value(t, pc.job_count(core), 0)
	if !same_source {
		if !testing.expect_value(t, set_range(nh, grid.Page_Range{7, 8}), Error.None) {return}
	}
	frame, prep = prepare(nh, nil)
	if !testing.expect_value(t, prep, Error.None) {return}
	testing.expect(t, rd.frame_abort(frame))
	shown, serr := snapshot(nh)
	if !testing.expect_value(t, serr, Error.None) {return}
	if !testing.expect(t, shown.visible && shown.demand_active && len(shown.wanted) > 0) {return}
	key := shown.wanted[0]
	testing.expect_value(t, key.source_id, src.table.source_id(src.state))
	if !same_source {
		testing.expect_value(t, len(shown.wanted), 1)
		testing.expect_value(t, key.page, u32(7))
	}
	testing.expect(t, pc.demanded(core, key), "shown replacement must contribute its wanted key")
	testing.expect_value(t, pc.inspect(core, key).lookup, pc.Lookup.Pending)
	intrinsics.atomic_store(&fx.gate, false)
	if settle(t, &env) {
		testing.expect_value(t, pc.inspect(core, key).lookup, pc.Lookup.Ready)
	}
}

@(test)
test_hide_show_reissues_cancelled_thumbnail :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	intrinsics.atomic_store(&env.fx.gate, true)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {
		intrinsics.atomic_store(&env.fx.gate, false)
		return
	}
	defer close(h)
	// Defers are LIFO: release the worker before close and cache shutdown wait.
	defer intrinsics.atomic_store(&env.fx.gate, false)
	id, err := prepare(h, nil)
	if !testing.expect_value(t, err, Error.None) {return}
	rd.frame_abort(id)
	s, _ := snapshot(h)
	if !testing.expect(t, len(s.wanted) > 0, "initial demand") {return}
	k := s.wanted[0]
	core := pc.cache_core(&env.cache)
	old := pc.inspect(core, k)
	if !testing.expect_value(t, old.lookup, pc.Lookup.Pending) {return}
	if !testing.expect_value(t, pc.deferred_count(core), 0) {return}
	testing.expect_value(t, set_visible(h, false), Error.None)
	testing.expect(t, pc.inspect(core, k).lookup != .Pending, "hide removes the pending job")
	jobs_after_hide := pc.job_count(core)
	testing.expect_value(t, set_visible(h, true), Error.None)
	testing.expect(t, pc.inspect(core, k).lookup != .Pending, "show alone must not restore stale demand")
	testing.expect_value(t, pc.job_count(core), jobs_after_hide)
	if !wait_cancelled_result(t, &env) {return}
	id, err = prepare(h, nil)
	if !testing.expect_value(t, err, Error.None) {return}
	rd.frame_abort(id)
	fresh := pc.inspect(core, k)
	testing.expect_value(t, fresh.lookup, pc.Lookup.Pending)
	testing.expect(t, fresh.generation != old.generation, "show starts a new generation")
	intrinsics.atomic_store(&env.fx.gate, false)
	if settle(t, &env) {
		testing.expect_value(t, pc.inspect(core, k).lookup, pc.Lookup.Ready)
	}
}

@(test)
test_hidden_leave_and_cancel_are_inert :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {return}
	defer close(h)
	testing.expect_value(t, set_visible(h, false), Error.None)
	// A sentinel exposes an otherwise unobservable begin() call. Hidden input
	// must not expire borrowed state or alter the gesture.
	v := view_of(h)
	v.completion.valid = true
	leave := pointer_leave(h)
	testing.expect_value(t, leave.err, Error.None)
	testing.expect(t, !leave.consumed && !leave.invalidate && !leave.release_capture)
	testing.expect(t, v.completion.valid, "hidden leave does not begin a mutation")
	result := cancel(h)
	testing.expect_value(t, result.err, Error.None)
	testing.expect(t, !result.consumed && !result.invalidate && !result.release_capture)
	testing.expect(t, v.completion.valid, "hidden cancel does not begin a mutation")
}

@(test)
test_browse_press_is_retired_by_an_origin_move :: proc(t: ^testing.T) {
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
	down := pointer_down(h, grid.Point{20, 30})
	testing.expect(t, down.capture.serial != 0, "press armed")
	tp := target_params()
	tp.logical = {400, 400}
	tp.pixels = {400, 400}
	tp.clip = {0, 0, 400, 400}
	testing.expect_value(t, set_viewport(h, Bounds{10, 20, 248, 200}, tp), Error.None)
	up := pointer_up(h, down.capture, grid.Point{20, 30})
	testing.expect(t, up.event.kind != .Page_Activated, "a press on a replaced frame does not activate")
	testing.expect_value(t, up.reason, grid.Reason.Stale_Frame)
	testing.expect(t, up.release_capture, "the stale release still frees the host capture")
	s, _ := snapshot(h)
	testing.expect_value(t, s.capture.serial, u64(0))
}

// Leaving the pane clears hover but does not consume the host's active capture.
@(test)
test_pointer_leave_preserves_browse_capture :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {return}
	defer close(h)
	down := pointer_down(h, grid.Point{20, 30})
	if !testing.expect(t, down.capture.serial != 0, "press armed") {return}
	before, err := snapshot(h)
	if !testing.expect_value(t, err, Error.None) {return}
	if !testing.expect(t, before.has_hover, "press establishes hover") {return}
	left := pointer_leave(h)
	testing.expect(t, !left.release_capture, "leave does not release capture")
	after, after_err := snapshot(h)
	testing.expect_value(t, after_err, Error.None)
	testing.expect(t, !after.has_hover, "leave clears hover")
	testing.expect_value(t, after.capture.serial, down.capture.serial)
	up := pointer_up(h, down.capture, grid.Point{20, 30})
	testing.expect(t, up.release_capture, "release returns host capture")
	testing.expect_value(t, up.event.kind, Event_Kind.Page_Activated)
}

// A clip-only change replaces the hit frame even with an unchanged pane origin.
@(test)
test_browse_press_is_retired_by_clip_change :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {return}
	defer close(h)
	down := pointer_down(h, grid.Point{20, 30})
	if !testing.expect(t, down.capture.serial != 0, "press armed") {return}
	tp := target_params()
	tp.clip.x += 1
	tp.clip.width -= 1
	if !testing.expect_value(t, set_viewport(h, PANE, tp), Error.None) {return}
	before, before_err := snapshot(h)
	if !testing.expect_value(t, before_err, Error.None) {return}
	if !testing.expect(t, !before.has_hover, "replaced hit frame clears hover") {return}
	up := pointer_up(h, down.capture, grid.Point{20, 30})
	testing.expect(t, up.event.kind != .Page_Activated, "a replaced hit frame cannot activate")
	testing.expect_value(t, up.reason, grid.Reason.Stale_Frame)
	testing.expect(t, up.release_capture, "stale release frees the host capture")
	after, after_err := snapshot(h)
	testing.expect_value(t, after_err, Error.None)
	testing.expect(t, after.has_hover, "stale release updates hover in the current hit frame")
	testing.expect_value(t, after.hover, u32(7))
	testing.expect_value(t, after.capture.serial, u64(0))
}

// Scale changes replace thumbnail keys without changing the logical hit frame.
@(test)
test_scale_change_retires_thumbnail_window_but_preserves_press :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {return}
	defer close(h)
	id, err := prepare(h, nil)
	if !testing.expect_value(t, err, Error.None) {return}
	if !testing.expect(t, rd.frame_abort(id), "release initial frame") {return}
	before, _ := snapshot(h)
	if !testing.expect(t, len(before.wanted) > 0, "initial thumbnail window exists") {return}
	frame := before.frame
	down := pointer_down(h, grid.Point{20, 30})
	if !testing.expect(t, down.capture.serial != 0, "press armed") {return}
	tp := target_params()
	tp.pixels = {496, 400}
	if !testing.expect_value(t, set_viewport(h, PANE, tp), Error.None) {return}
	after, _ := snapshot(h)
	testing.expect_value(t, after.frame, frame)
	testing.expect_value(t, len(after.wanted), 0)
	up := pointer_up(h, down.capture, grid.Point{20, 30})
	testing.expect_value(t, up.event.kind, Event_Kind.Page_Activated)
	id2, err2 := prepare(h, nil)
	if !testing.expect_value(t, err2, Error.None) {return}
	testing.expect(t, rd.frame_abort(id2), "release scaled frame")
	rescaled, _ := snapshot(h)
	testing.expect(t, len(rescaled.wanted) > 0, "scaled thumbnail window is republished")
}

@(test)
test_browse_press_is_retired_by_a_clip_change :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {return}
	defer close(h)
	down := pointer_down(h, grid.Point{20, 30})
	testing.expect(t, down.capture.serial != 0, "press armed")
	before, _ := snapshot(h)
	testing.expect(t, before.has_hover, "press establishes hover")
	tp := target_params()
	tp.clip = {0, 0, 100, 100}
	testing.expect_value(t, set_viewport(h, Bounds{0, 0, 248, 200}, tp), Error.None)
	up := pointer_up(h, down.capture, grid.Point{150, 30})
	testing.expect_value(t, up.reason, grid.Reason.Stale_Frame)
	testing.expect(t, up.release_capture, "clip change retires the capture")
	testing.expect(t, up.event.kind != .Page_Activated, "stale press does not activate")
	after, _ := snapshot(h)
	testing.expect(t, !after.has_hover, "stale release outside the clip clears hover")
}

// A stale release inside the new clip must resolve hover in the new frame,
// while never activating the page pressed in the previous frame.
@(test)
test_stale_browse_release_updates_hover_inside_new_clip :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {return}
	defer close(h)
	down := pointer_down(h, grid.Point{20, 30})
	if !testing.expect(t, down.capture.serial != 0, "press armed") {return}
	tp := target_params()
	tp.clip = {0, 0, 100, 100}
	if !testing.expect_value(t, set_viewport(h, PANE, tp), Error.None) {return}
	up := pointer_up(h, down.capture, grid.Point{20, 30})
	testing.expect_value(t, up.reason, grid.Reason.Stale_Frame)
	testing.expect(t, up.release_capture, "stale release frees capture")
	testing.expect(t, up.event.kind != .Page_Activated, "stale release cannot activate")
	after, err := snapshot(h)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, after.has_hover, "release resolves hover in the new clip")
	testing.expect_value(t, after.hover, after.doc.pages.start)
}

@(test)
test_viewport_geometry_and_origin_advance_one_frame :: proc(t: ^testing.T) {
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
	tp := target_params()
	tp.logical = {400, 400}
	tp.pixels = {400, 400}
	tp.clip = {0, 0, 400, 400}
	testing.expect_value(t, set_viewport(h, Bounds{10, 20, 120, 200}, tp), Error.None)
	after, _ := snapshot(h)
	testing.expect_value(t, after.frame, before.frame + 1)
}

@(test)
test_registry_extensions_reject_invalid_owner :: proc(t: ^testing.T) {
	mailbox: rd.Mailbox
	_, err := rd.registry_subscribe_mailbox(nil, &mailbox)
	testing.expect_value(t, err, rd.Error.Bad_Input)
	reg: rd.Registry
	_, err = rd.registry_subscribe_mailbox(&reg, &mailbox)
	testing.expect_value(t, err, rd.Error.Bad_Input)
	testing.expect_value(t, rd.registry_frames(nil), 0)
	testing.expect_value(t, rd.registry_frames(&reg), 0)
	rd.registry_release_consumer(nil, pc.Consumer_Id(0))
	rd.registry_release_consumer(&reg, pc.Consumer_Id(0))
}

// Invalid subscription attempts must not consume IDs or disturb an existing
// subscriber, even when a copied registry aliases the live registry's storage.
@(test)
test_invalid_reader_subscription_preserves_live_mailbox :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	mailbox: rd.Mailbox
	tok, err := rd.registry_subscribe_mailbox(&env.reg, &mailbox)
	if !testing.expect_value(t, err, rd.Error.None) {return}
	defer rd.registry_unsubscribe(&env.reg, tok)
	before := env.reg.next_id
	reader: rd.Reader
	copy := env.reg
	_, err = rd.registry_subscribe(nil, &reader)
	testing.expect_value(t, err, rd.Error.Bad_Input)
	_, err = rd.registry_subscribe(&copy, &reader)
	testing.expect_value(t, err, rd.Error.Bad_Input)
	_, err = rd.registry_subscribe(&env.reg, nil)
	testing.expect_value(t, err, rd.Error.Bad_Input)
	testing.expect_value(t, env.reg.next_id, before)
	testing.expect(t, rd.registry_subscribed(&env.reg, tok), "existing mailbox remains subscribed")
	testing.expect(t, rd.registry_deliver(&env.reg, tok), "existing mailbox still receives delivery")
	testing.expect_value(t, mailbox.notifications, 1)
	reader_tok, valid_err := rd.registry_subscribe(&env.reg, &reader)
	if testing.expect_value(t, valid_err, rd.Error.None) {
		testing.expect_value(t, env.reg.next_id, before + 1)
		testing.expect(t, rd.registry_unsubscribe(&env.reg, reader_tok), "valid subscription can be removed")
	}
}

@(test)
test_select_press_survives_a_pane_origin_move :: proc(t: ^testing.T) {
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
	// Capture a control stroke before moving the pane. Its points are borrowed,
	// so copy them before starting the next gesture.
	control_down := pointer_down(h, grid.Point{20, 30})
	testing.expect(t, control_down.capture.serial != 0, "control press armed")
	pointer_move(h, control_down.capture, grid.Point{30, 40})
	control := pointer_up(h, control_down.capture, grid.Point{30, 40})
	testing.expect_value(t, control.event.kind, Event_Kind.Lasso_Done)
	if len(control.event.points) != 3 {
		testing.expect_value(t, len(control.event.points), 3)
		return
	}
	expected := [3]page.Norm_Pt{control.event.points[0], control.event.points[1], control.event.points[2]}
	down := pointer_down(h, grid.Point{20, 30})
	testing.expect(t, down.capture.serial != 0, "select press armed")
	tp := target_params()
	tp.logical = {400, 400}
	tp.pixels = {400, 400}
	tp.clip = {0, 0, 400, 400}
	testing.expect_value(t, set_viewport(h, Bounds{10, 20, 248, 200}, tp), Error.None)
	s, _ := snapshot(h)
	testing.expect_value(t, s.capture.serial, down.capture.serial)
	mv := pointer_move(h, down.capture, grid.Point{30, 40})
	testing.expect_value(t, mv.err, Error.None)
	testing.expect(t, !mv.release_capture, "a Select drag continues across an origin move")
	up := pointer_up(h, down.capture, grid.Point{30, 40})
	testing.expect(t, up.release_capture, "release completes the capture")
	testing.expect_value(t, up.event.kind, Event_Kind.Lasso_Done)
	if testing.expect_value(t, len(up.event.points), len(expected)) {
		for point, i in up.event.points {
			testing.expect_value(t, point, expected[i])
		}
	}
}

@(test)
test_cancelled_press_never_activates_on_release :: proc(t: ^testing.T) {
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
	down := pointer_down(h, grid.Point{10, 10})
	testing.expect(t, down.capture.serial != 0, "press armed")
	cr := cancel(h)
	testing.expect_value(t, cr.err, Error.None)
	up := pointer_up(h, down.capture, grid.Point{10, 10})
	testing.expect_value(t, up.event.kind, Event_Kind.None)
	s, _ := snapshot(h)
	testing.expect_value(t, s.capture.serial, u64(0))
}

// A zero-width pane cannot have a layout, but repeated effective sizes still
// must leave a clean view clean.
@(test)
test_unchanged_card_size_in_zero_width_pane_stays_clean :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {return}
	defer close(h)
	pane := PANE
	pane.width = 0
	if !testing.expect_value(t, set_viewport(h, pane, target_params()), Error.None) {return}
	_, _ = take_dirty(h)
	before, _ := snapshot(h)
	// open_example configures the card size to 120, not CARD_DEFAULT.
	if !testing.expect_value(t, set_card_size(h, 120), Error.None) {return}
	after, err := snapshot(h)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, after.frame, before.frame)
	testing.expect(t, !after.dirty, "unchanged card size does not dirty an empty-width pane")
}

@(test)
test_card_size_clamps_instead_of_rejecting_finite_values :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 20) {
		return
	}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {
		return
	}
	defer close(h)
	// Compare the complete first-cell geometry and scroll limit with the explicit
	// endpoint, not just the number of cells. Snapshot slices are borrowed.
	testing.expect_value(t, set_card_size(h, grid.MIN_CARD), Error.None)
	s, _ := snapshot(h)
	if !testing.expect(t, len(s.cells) > 0 && s.cells[0].ok, "minimum card has a cell") {return}
	min_rect, min_scroll := s.cells[0].rect, s.max_scroll
	for value in ([]f64{-50, 0}) {
		testing.expect_value(t, set_card_size(h, value), Error.None)
		s, _ = snapshot(h)
		if testing.expect(t, len(s.cells) > 0 && s.cells[0].ok, "clamped minimum has a cell") {
			testing.expect_value(t, s.cells[0].rect, min_rect)
			testing.expect_value(t, s.max_scroll, min_scroll)
		}
	}
	testing.expect_value(t, set_card_size(h, grid.MAX_CARD), Error.None)
	s, _ = snapshot(h)
	if !testing.expect(t, len(s.cells) > 0 && s.cells[0].ok, "maximum card has a cell") {return}
	max_rect, max_scroll := s.cells[0].rect, s.max_scroll
	testing.expect_value(t, set_card_size(h, 1e9), Error.None)
	s, _ = snapshot(h)
	if testing.expect(t, len(s.cells) > 0 && s.cells[0].ok, "clamped maximum has a cell") {
		testing.expect_value(t, s.cells[0].rect, max_rect)
		testing.expect_value(t, s.max_scroll, max_scroll)
	}
}

// A catalog launch refreshes the recency of a live reader's Ready demand, so every job the
// catalog just started is older than every resident reader page: pick_victim(before=job
// generation) can no longer choose them (design.md, protecting residents, step 3).
@(test)
test_catalog_launch_protects_live_reader_residents :: proc(t: ^testing.T) {
	check_residents(t, false)
}

@(test)
test_catalog_protects_unsubscribed_reader :: proc(t: ^testing.T) {
	check_residents(t, true)
}

check_residents :: proc(t: ^testing.T, unsubscribe: bool) {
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
	testing.expect_value(t, rd.reader_set_bounds(&reader, true, rd.Rect{0, 0, 248, 200}), rd.Error.None)
	tk, perr := rd.reader_prepare(&reader, nil, target_params(), env.alloc)
	if !testing.expect_value(t, perr, rd.Error.None) {
		return
	}
	testing.expect(t, rd.ticket_abort(tk), "abort the reader ticket")
	testing.expect(t, settle(t, &env), "reader jobs settle")
	if unsubscribe {
		testing.expect(t, rd.reader_unsubscribe(&reader))
		testing.expect(t, !rd.reader_snapshot(&reader).subscribed)
	}
	rdemand := rd.reader_snapshot(&reader).demand
	core := pc.cache_core(&env.cache)
	ready := 0
	for k in rdemand {
		if pc.inspect(core, k).lookup == .Ready {
			ready += 1
		}
	}
	if !testing.expect(t, ready > 0, "the reader has resident pages before the catalog launches") {
		return
	}
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {
		return
	}
	defer close(h)
	intrinsics.atomic_store(&env.fx.gate, true) // keep the catalog jobs in flight
	id, err := prepare(h, nil)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, rd.frame_abort(id), "abort")
	st, _ := snapshot(h)
	max_job: u64
	jobs := 0
	for k in st.wanted {
		if ob := pc.inspect(core, k); ob.lookup == .Pending {
			jobs += 1
			max_job = max(max_job, ob.generation)
		}
	}
	testing.expect(t, jobs > 0, "the catalog started jobs")
	for k in rdemand {
		if ob := pc.inspect(core, k); ob.lookup == .Ready {
			testing.expectf(t, ob.age > max_job, "reader page age %d must exceed catalog job generation %d", ob.age, max_job)
		}
	}
	intrinsics.atomic_store(&env.fx.gate, false)
	settle(t, &env)
}

// A redraw that starts no work must not refresh an unrelated reader page.
@(test)
test_quiescent_catalog_redraw_preserves_reader_age :: proc(t: ^testing.T) {
	e: Env
	if !env_init(t, &e, 12) {return}
	defer env_destroy(t, &e)
	r: rd.Reader
	if !testing.expect_value(t, rd.reader_init(&r, &e.cache, &e.reg, env_source(&e), e.alloc), rd.Error.None) {return}
	defer rd.reader_release(&r)
	if !testing.expect_value(t, rd.reader_set_bounds(&r, true, rd.Rect{0, 0, 248, 200}), rd.Error.None) {return}
	ticket, err := rd.reader_prepare(&r, nil, target_params(), e.alloc)
	if !testing.expect_value(t, err, rd.Error.None) {return}
	if !testing.expect(t, rd.ticket_abort(ticket)) {return}
	if !settle(t, &e) {return}
	o: Owner
	h, ok := open_example(t, &e, &o)
	if !ok {return}
	defer close(h)
	// Page 8 has deliberately missing metadata. This test needs quiescence.
	if !testing.expect_value(t, set_range(h, grid.Page_Range{9, 12}), Error.None) {return}
	frame, perr := prepare(h, nil)
	if !testing.expect_value(t, perr, Error.None) {return}
	if !testing.expect(t, rd.frame_abort(frame)) {return}
	if !settle(t, &e) {return}
	core := pc.cache_core(&e.cache)
	// A catalog prepare launches at most one missing key. Drain the logical
	// window before measuring a redraw that is supposed to start no work.
	resident := false
	for _ in 0 ..< 16 {
		window, werr := snapshot(h)
		if !testing.expect_value(t, werr, Error.None) {return}
		if !testing.expect(t, len(window.wanted) > 0, "catalog has a wanted window") {return}
		resident = true
		for wanted in window.wanted {
			if pc.inspect(core, wanted).lookup != .Ready {resident = false; break}
		}
		if resident {break}
		frame, perr = prepare(h, nil)
		if !testing.expect_value(t, perr, Error.None) {return}
		if !testing.expect(t, rd.frame_abort(frame)) {return}
		if !settle(t, &e) {return}
	}
	if !testing.expect(t, resident, "catalog window became resident") {return}
	state, serr := snapshot(h)
	if !testing.expect_value(t, serr, Error.None) {return}
	key: pc.Cache_Key
	found := false
	for candidate in rd.reader_snapshot(&r).demand {
		shared := false
		for wanted in state.wanted {
			if wanted == candidate {shared = true}
		}
		if !shared && pc.inspect(core, candidate).lookup == .Ready {
			key = candidate
			found = true
			break
		}
	}
	if !testing.expect(t, found, "reader has an unrelated resident page") {return}
	if !testing.expect_value(t, pc.job_count(core), 0) {return}
	if !testing.expect_value(t, pc.deferred_count(core), 0) {return}
	before := pc.inspect(core, key)
	frame, perr = prepare(h, nil)
	if !testing.expect_value(t, perr, Error.None) {return}
	if !testing.expect(t, rd.frame_abort(frame)) {return}
	testing.expect_value(t, pc.job_count(core), 0)
	after := pc.inspect(core, key)
	testing.expect_value(t, after.lookup, pc.Lookup.Ready)
	testing.expect_value(t, after.generation, before.generation)
	testing.expect_value(t, after.age, before.age)
}

@(test)
test_foreign_consumer_blocks_catalog :: proc(t: ^testing.T) {
	e: Env
	if !env_init(t, &e, 12) { return }
	defer env_destroy(t, &e)
	o: Owner
	h, ok := open_example(t, &e, &o)
	if !ok { return }
	defer close(h)
	{
		id, res := pc.cache_register(&e.cache, env_source(&e))
		if !testing.expect_value(t, res, page.Resource_Error.None) { return }
		defer pc.cache_release_consumer(&e.cache, id)
		other: Owner
		h2, err := init(&other, &e.reg, env_source(&e), DEFAULT_LIMITS, e.alloc)
		if err == .None { close(h2) }
		testing.expect_value(t, err, Error.Bad_Input)
		frame, perr := prepare(h, nil)
		if perr == .None { rd.frame_abort(frame) }
		testing.expect_value(t, perr, Error.Cache)
		testing.expect_value(t, rd.registry_frames(&e.reg), 0)
		testing.expect_value(t, pc.job_count(pc.cache_core(&e.cache)), 0)
	}
	frame, err := prepare(h, nil)
	if testing.expect_value(t, err, Error.None) {
		testing.expect(t, rd.frame_abort(frame))
	}
}

// A resident redraw does not publish demand or start work, so a consumer
// registered after the window settled must not prevent this read-only path.
@(test)
test_foreign_consumer_allows_resident_redraw :: proc(t: ^testing.T) {
	e: Env
	if !env_init(t, &e, 12) {return}
	defer env_destroy(t, &e)
	o: Owner
	h, ok := open_example(t, &e, &o)
	if !ok {return}
	defer close(h)
	if !testing.expect_value(t, set_range(h, grid.Page_Range{0, 1}), Error.None) {return}
	frame, err := prepare(h, nil)
	if !testing.expect_value(t, err, Error.None) {return}
	if !testing.expect(t, rd.frame_abort(frame)) {return}
	if !settle(t, &e) {return}
	state, _ := snapshot(h)
	if !testing.expect_value(t, len(state.published_demand), 1) {return}
	core := pc.cache_core(&e.cache)
	if !testing.expect_value(t, pc.inspect(core, state.published_demand[0]).lookup, pc.Lookup.Ready) {return}
	id, res := pc.cache_register(&e.cache, env_source(&e))
	if !testing.expect_value(t, res, page.Resource_Error.None) {return}
	defer pc.cache_release_consumer(&e.cache, id)
	frame, err = prepare(h, nil)
	if testing.expect_value(t, err, Error.None) {
		testing.expect(t, rd.frame_abort(frame))
	}
	testing.expect_value(t, pc.job_count(core), 0)
}

@(test)
test_live_reader_chain_survives_out_of_order_release :: proc(t: ^testing.T) {
	e: Env
	if !env_init(t, &e, 12) { return }
	defer env_destroy(t, &e)
	readers: [3]rd.Reader
	for &r in readers {
		if !testing.expect_value(t, rd.reader_init(&r, &e.cache, &e.reg, env_source(&e), e.alloc), rd.Error.None) {
			for &other in readers {
				if other.self != nil { rd.reader_release(&other) }
			}
			return
		}
	}
	testing.expect(t, rd.reader_unsubscribe(&readers[0]))
	for i in ([?]int{1, 2, 0}) {
		testing.expect(t, rd.reader_release(&readers[i]))
		testing.expect(t, !rd.reader_release(&readers[i]))
		testing.expect(t, rd.registry_owns_consumers(&e.reg))
		_, res := rd.registry_protect_readers(&e.reg)
		testing.expect_value(t, res, page.Resource_Error.None)
	}
	testing.expect(t, e.reg.readers == nil)
}

// A copied registry aliases the reader chain. Reject it before it can touch
// the live reader's cached pages, while the original remains usable.
@(test)
test_invalid_protection_does_not_touch_live_reader :: proc(t: ^testing.T) {
	e: Env
	if !env_init(t, &e, 12) {return}
	defer env_destroy(t, &e)
	r: rd.Reader
	if !testing.expect_value(t, rd.reader_init(&r, &e.cache, &e.reg, env_source(&e), e.alloc), rd.Error.None) {return}
	defer rd.reader_release(&r)
	testing.expect_value(t, rd.reader_set_bounds(&r, true, rd.Rect{0, 0, 248, 200}), rd.Error.None)
	ticket, err := rd.reader_prepare(&r, nil, target_params(), e.alloc)
	if !testing.expect_value(t, err, rd.Error.None) {return}
	testing.expect(t, rd.ticket_abort(ticket))
	if !testing.expect(t, settle(t, &e), "reader jobs settle") {return}
	core := pc.cache_core(&e.cache)
	demand := rd.reader_snapshot(&r).demand
	found := false
	key: pc.Cache_Key
	for k in demand {
		if pc.inspect(core, k).lookup == .Ready {
			key = k
			found = true
			break
		}
	}
	if !testing.expect(t, found, "reader has a ready page") {return}
	before := pc.inspect(core, key)
	copy := e.reg
	touched, res := rd.registry_protect_readers(&copy)
	testing.expect(t, res != .None, "copied registry cannot establish protection")
	testing.expect_value(t, touched, 0)
	_, res = rd.registry_protect_readers(nil)
	testing.expect(t, res != .None, "nil registry cannot establish protection")
	after := pc.inspect(core, key)
	testing.expect_value(t, after.lookup, pc.Lookup.Ready)
	testing.expect_value(t, after.age, before.age)
	testing.expect_value(t, after.generation, before.generation)
	touched, res = rd.registry_protect_readers(&e.reg)
	testing.expect_value(t, res, page.Resource_Error.None)
	testing.expect(t, touched > 0, "the original registry still protects the reader")
}

// Invalid wheel magnitudes bubble before interpreting the unit, without changing scroll.
@(test)
test_nonfinite_wheel_bubbles_with_invalid_unit :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {return}
	defer close(h)
	// Establish that this point and view accept wheel input before testing bubbles.
	r := wheel(h, grid.Point{10, 10}, -1, .Pixels, true)
	if !testing.expect_value(t, r.err, Error.None) {return}
	if !testing.expect(t, r.consumed && r.invalidate, "finite wheel baseline scrolls") {return}
	before, _ := snapshot(h)
	values := [3]f64{f64(math.nan_f32()), f64(math.inf_f32(1)), f64(math.inf_f32(-1))}
	units := [3]rd.Scroll_Unit{.Pixels, .Lines, rd.Scroll_Unit(255)}
	for value in values {
		for unit in units {
			r = wheel(h, grid.Point{10, 10}, value, unit, true)
			testing.expect_value(t, r.err, Error.None)
			testing.expect(t, !r.consumed && !r.invalidate, "nonfinite wheel bubbles")
			after, _ := snapshot(h)
			testing.expect_value(t, after.scroll, before.scroll)
		}
	}
	r = wheel(h, grid.Point{10, 10}, -1, rd.Scroll_Unit(255), true)
	testing.expect_value(t, r.err, Error.Bad_Input)
	testing.expect(t, !r.consumed && !r.invalidate, "finite invalid unit is rejected")
	after, _ := snapshot(h)
	testing.expect_value(t, after.scroll, before.scroll)
}

// Leaving clears hover but must not retire an active Select capture. Cancelling
// that capture must retire it exactly once and a later release cannot complete it.
@(test)
test_leave_preserves_select_capture_until_cancel :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {return}
	defer close(h)
	testing.expect_value(t, set_mode(h, .Select), Error.None)
	_ = pointer_move(h, Capture_Id{}, grid.Point{20, 30})
	before, _ := snapshot(h)
	if !testing.expect(t, before.has_hover, "baseline pointer is over a page") {return}
	down := pointer_down(h, grid.Point{20, 30})
	if !testing.expect(t, down.capture.serial != 0, "select capture starts") {return}
	left := pointer_leave(h)
	testing.expect_value(t, left.err, Error.None)
	testing.expect(t, !left.release_capture, "leave does not release capture")
	after, _ := snapshot(h)
	testing.expect(t, !after.has_hover, "leave clears hover")
	testing.expect_value(t, after.capture.serial, down.capture.serial)
	moved := pointer_move(h, down.capture, grid.Point{30, 40})
	testing.expect_value(t, moved.err, Error.None)
	testing.expect(t, !moved.release_capture, "capture remains usable after leave")
	stopped := cancel(h)
	testing.expect_value(t, stopped.err, Error.None)
	testing.expect(t, stopped.release_capture, "cancel releases the live capture")
	again := cancel(h)
	testing.expect(t, !again.release_capture, "cancel cannot release twice")
	up := pointer_up(h, down.capture, grid.Point{30, 40})
	testing.expect_value(t, up.event.kind, Event_Kind.None)
	testing.expect(t, !up.release_capture, "stale release cannot complete the stroke")
}

// An unchanged effective card size has no geometry to repaint before a pane exists.
@(test)
test_same_card_before_pane_does_not_request_repaint :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	o: Owner
	h, err := init(&o, &env.reg, env_source(&env), DEFAULT_LIMITS, env.alloc)
	if !testing.expect_value(t, err, Error.None) {return}
	defer close(h)
	dirty, _ := take_dirty(h)
	testing.expect(t, dirty, "initial view requests a repaint")
	before, _ := snapshot(h)
	testing.expect_value(t, set_card_size(h, 160), Error.None)
	after, _ := snapshot(h)
	dirty, _ = take_dirty(h)
	testing.expect(t, !dirty, "same effective size before a pane is clean")
	testing.expect_value(t, after.frame, before.frame)
	testing.expect_value(t, set_card_size(h, f64(math.nan_f32())), Error.Bad_Input)
	dirty, _ = take_dirty(h)
	testing.expect(t, !dirty, "rejected size does not request repaint")
	after, _ = snapshot(h)
	testing.expect_value(t, after.frame, before.frame)
	// A real size change still requests repaint, including before a pane.
	testing.expect_value(t, set_card_size(h, 120), Error.None)
	dirty, _ = take_dirty(h)
	testing.expect(t, dirty, "changed size requests repaint")
	changed, _ := snapshot(h)
	testing.expect_value(t, set_card_size(h, 120), Error.None)
	dirty, _ = take_dirty(h)
	testing.expect(t, !dirty, "repeating the changed size remains clean")
	after, _ = snapshot(h)
	testing.expect_value(t, after.frame, changed.frame)
}

// A redundant visibility assignment must not turn a clean frame dirty.
@(test)
test_redundant_show_preserves_clean_view :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {return}
	defer close(h)
	id, err := prepare(h, nil)
	testing.expect_value(t, err, Error.None)
	if err != .None {return}
	testing.expect(t, rd.frame_abort(id), "host releases prepared frame")
	before, _ := snapshot(h)
	testing.expect(t, !before.dirty, "prepared view is clean")
	testing.expect_value(t, set_visible(h, true), Error.None)
	after, _ := snapshot(h)
	testing.expect(t, !after.dirty, "redundant show leaves the view clean")
	testing.expect_value(t, after.frame, before.frame)
}

// Repeating the current visibility must preserve an armed Browse gesture;
// repeating hidden visibility must not produce a second dirty notification.
@(test)
test_redundant_visibility_preserves_capture_and_hidden_cleanliness :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {return}
	defer close(h)
	down := pointer_down(h, grid.Point{20, 30})
	if !testing.expect(t, down.capture.serial != 0, "baseline Browse press arms capture") {return}
	before, _ := snapshot(h)
	testing.expect_value(t, set_visible(h, true), Error.None)
	after, _ := snapshot(h)
	testing.expect_value(t, after.capture.serial, down.capture.serial)
	testing.expect_value(t, after.frame, before.frame)
	up := pointer_up(h, down.capture, grid.Point{20, 30})
	testing.expect(t, up.release_capture, "release still retires the capture")
	testing.expect_value(t, up.event.kind, Event_Kind.Page_Activated)
	testing.expect_value(t, set_visible(h, false), Error.None)
	dirty, err := take_dirty(h)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, dirty, "hiding produces a dirty notification")
	hidden, _ := snapshot(h)
	testing.expect_value(t, set_visible(h, false), Error.None)
	dirty, err = take_dirty(h)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, !dirty, "redundant hide does not dirty the view")
	after, _ = snapshot(h)
	testing.expect_value(t, after.frame, hidden.frame)
}

// A lease requires overlap of the page, descriptor clip, inherited clip and target.
@(test)
test_prepared_page_clip_limits_lease_acquisition :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {return}
	defer close(h)
	first, err := prepare(h, nil)
	if !testing.expect_value(t, err, Error.None) {return}
	testing.expect(t, rd.frame_abort(first), "release initial frame")
	if !testing.expect(t, settle(t, &env), "thumbnail work settles") {return}
	s, _ := snapshot(h)
	core := pc.cache_core(&env.cache)
	found := false
	key: pc.Cache_Key
	for k in s.wanted {
		if pc.inspect(core, k).lookup == .Ready {
			key = k
			found = true
			break
		}
	}
	if !testing.expect(t, found, "baseline has a ready thumbnail") {return}
	params := target_params()
	params.clip = {10, 10, 30, 30}
	d := rd.Page_Desc{page = key.page, key = key, has_key = true, bounds = {0, 0, 50, 50}, clip = {0, 0, 50, 50}}
	baseline := env.reg.live_leases
	id, perr := rd.prepare_pages(&env.reg, nil, params, []rd.Page_Desc{d}, env.alloc)
	if !testing.expect_value(t, perr, rd.Error.None) {return}
	testing.expect_value(t, env.reg.live_leases, baseline + 1)
	testing.expect(t, rd.frame_abort(id), "abort releases the visible lease")
	testing.expect_value(t, env.reg.live_leases, baseline)
	cases := [3]rd.Page_Desc{d, d, d}
	cases[0].clip = {50, 50, 10, 10}
	cases[1].bounds = {50, 50, 10, 10}
	cases[2].bounds = {300, 10, 10, 10}
	cases[2].clip = {300, 10, 10, 10}
	for c in cases {
		id, perr = rd.prepare_pages(&env.reg, nil, params, []rd.Page_Desc{c}, env.alloc)
		if !testing.expect_value(t, perr, rd.Error.None) {return}
		testing.expect_value(t, env.reg.live_leases, baseline)
		testing.expect(t, rd.frame_abort(id), "empty clipped frame is releasable")
	}
}

// A device-scale change repaints but does not change the logical hit geometry.
@(test)
test_scale_change_preserves_hover_and_frame :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {return}
	defer close(h)
	pointer_move(h, Capture_Id{}, grid.Point{10, 10})
	before, _ := snapshot(h)
	testing.expect(t, before.has_hover, "fixture has a hovered page")
	take_dirty(h)
	tp := target_params()
	tp.pixels = {tp.pixels.x * 2, tp.pixels.y * 2}
	testing.expect_value(t, set_viewport(h, before.pane, tp), Error.None)
	after, _ := snapshot(h)
	dirty, _ := take_dirty(h)
	testing.expect(t, after.has_hover && after.hover == before.hover, "logical hover survives scale change")
	testing.expect_value(t, after.frame, before.frame)
	testing.expect(t, dirty, "scale change requests repaint")
}

// Scale-only changes preserve a Browse press; a subsequent effective clip
// change must still invalidate a press at the same logical point.
@(test)
test_scale_change_preserves_browse_capture_but_clip_change_retires_it :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {return}
	defer close(h)
	point := grid.Point{20, 30}
	down := pointer_down(h, point)
	if !testing.expect(t, down.capture.serial != 0, "baseline press captures") {return}
	before, _ := snapshot(h)
	tp := target_params()
	tp.pixels = {tp.pixels.x * 2, tp.pixels.y * 2}
	testing.expect_value(t, set_viewport(h, before.pane, tp), Error.None)
	after, _ := snapshot(h)
	testing.expect_value(t, after.frame, before.frame)
	testing.expect_value(t, after.capture.serial, down.capture.serial)
	up := pointer_up(h, down.capture, point)
	testing.expect(t, up.release_capture, "scale-only press releases")
	testing.expect_value(t, up.event.kind, Event_Kind.Page_Activated)

	down = pointer_down(h, point)
	if !testing.expect(t, down.capture.serial != 0, "second press captures") {return}
	before, _ = snapshot(h)
	tp.clip = {1, 1, 247, 199}
	testing.expect_value(t, set_viewport(h, before.pane, tp), Error.None)
	after, _ = snapshot(h)
	testing.expect(t, after.frame > before.frame, "effective clip change advances frame")
	testing.expect(t, !after.has_hover, "effective clip change clears hover")
	up = pointer_up(h, down.capture, point)
	testing.expect(t, up.release_capture, "stale press releases")
	testing.expect(t, up.event.kind != Event_Kind.Page_Activated, "stale press cannot activate")
}

// A clip change must preserve a peer's shared pending thumbnail.
@(test)
test_clip_change_preserves_peer_pending_thumbnail :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	first, second: Owner
	h1, ok1 := open_example(t, &env, &first)
	if !ok1 {return}
	defer close(h1)
	h2, ok2 := open_example(t, &env, &second)
	if !ok2 {return}
	defer close(h2)
	intrinsics.atomic_store(&env.fx.gate, true)
	defer intrinsics.atomic_store(&env.fx.gate, false)
	id1, err1 := prepare(h1, nil)
	if !testing.expect_value(t, err1, Error.None) {return}
	testing.expect(t, rd.frame_abort(id1), "abort first frame")
	id2, err2 := prepare(h2, nil)
	if !testing.expect_value(t, err2, Error.None) {return}
	testing.expect(t, rd.frame_abort(id2), "abort peer frame")
	s1, _ := snapshot(h1)
	s2, _ := snapshot(h2)
	core := pc.cache_core(&env.cache)
	if !testing.expect_value(t, pc.deferred_count(core), 0) {return}
	shared := false
	k: pc.Cache_Key
	for a in s1.wanted {
		for b in s2.wanted {
			if a == b && pc.inspect(core, a).lookup == .Pending {
				k = a
				shared = true
				break
			}
		}
		if shared {break}
	}
	if !testing.expect(t, shared, "baseline has a shared pending thumbnail") {return}
	before := pc.inspect(core, k)
	jobs := pc.job_count(core)
	tp := target_params()
	tp.clip = {0, 0, 100, 100}
	if !testing.expect_value(t, set_viewport(h1, PANE, tp), Error.None) {return}
	s1, _ = snapshot(h1)
	testing.expect_value(t, len(s1.wanted), 0)
	s2, _ = snapshot(h2)
	peer_still_wants := false
	for key in s2.wanted {
		if key == k {peer_still_wants = true}
	}
	testing.expect(t, peer_still_wants, "peer retains its demand")
	after := pc.inspect(core, k)
	testing.expect_value(t, after.lookup, pc.Lookup.Pending)
	testing.expect_value(t, after.generation, before.generation)
	testing.expect(t, pc.job_count(core) <= jobs, "clip change does not dispatch additional jobs")
	intrinsics.atomic_store(&env.fx.gate, false)
	if settle(t, &env) {
		testing.expect_value(t, pc.inspect(core, k).lookup, pc.Lookup.Ready)
	}
}


// Empty clipping must not cancel a thumbnail still wanted by a peer.
@(test)
test_empty_clip_preserves_peer_pending_thumbnail :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	first, second: Owner
	h1, ok1 := open_example(t, &env, &first)
	if !ok1 {return}
	defer close(h1)
	h2, ok2 := open_example(t, &env, &second)
	if !ok2 {return}
	defer close(h2)
	intrinsics.atomic_store(&env.fx.gate, true)
	defer intrinsics.atomic_store(&env.fx.gate, false)
	id1, err1 := prepare(h1, nil)
	if !testing.expect_value(t, err1, Error.None) {return}
	testing.expect(t, rd.frame_abort(id1), "abort first frame")
	id2, err2 := prepare(h2, nil)
	if !testing.expect_value(t, err2, Error.None) {return}
	testing.expect(t, rd.frame_abort(id2), "abort peer frame")
	s1, _ := snapshot(h1)
	s2, _ := snapshot(h2)
	core := pc.cache_core(&env.cache)
	if !testing.expect_value(t, pc.deferred_count(core), 0) {return}
	shared := false
	k: pc.Cache_Key
	for a in s1.wanted {
		for b in s2.wanted {
			if a == b && pc.inspect(core, a).lookup == .Pending {
				k = a
				shared = true
				break
			}
		}
		if shared {break}
	}
	if !testing.expect(t, shared, "baseline has a shared pending thumbnail") {return}
	before := pc.inspect(core, k)
	jobs := pc.job_count(core)
	tp := target_params()
	tp.clip = {0, 0, 0, 0}
	if !testing.expect_value(t, set_viewport(h1, PANE, tp), Error.None) {return}
	s1, _ = snapshot(h1)
	testing.expect_value(t, len(s1.wanted), 0)
	s2, _ = snapshot(h2)
	peer_wants := false
	for key in s2.wanted {
		if key == k {peer_wants = true}
	}
	testing.expect(t, peer_wants, "peer retains its demand")
	after := pc.inspect(core, k)
	testing.expect_value(t, after.lookup, pc.Lookup.Pending)
	testing.expect_value(t, after.generation, before.generation)
	testing.expect(t, pc.job_count(core) <= jobs, "empty clip does not dispatch work")
	intrinsics.atomic_store(&env.fx.gate, false)
	if settle(t, &env) {
		testing.expect_value(t, pc.inspect(core, k).lookup, pc.Lookup.Ready)
	}
}

// A reader resident newer than a pending catalog generation needs no touch.
@(test)
test_reader_protection_respects_generation_threshold :: proc(t: ^testing.T) {
	e: Env
	if !env_init(t, &e, 12) {return}
	defer env_destroy(t, &e)
	r: rd.Reader
	if !testing.expect_value(t, rd.reader_init(&r, &e.cache, &e.reg, env_source(&e), e.alloc), rd.Error.None) {return}
	defer rd.reader_release(&r)
	if !testing.expect_value(t, rd.reader_set_bounds(&r, true, rd.Rect{0, 0, 248, 200}), rd.Error.None) {return}
	ticket, err := rd.reader_prepare(&r, nil, target_params(), e.alloc)
	if !testing.expect_value(t, err, rd.Error.None) {return}
	if !testing.expect(t, rd.ticket_abort(ticket)) {return}
	if !settle(t, &e) {return}
	core := pc.cache_core(&e.cache)
	key: pc.Cache_Key
	found := false
	for k in rd.reader_snapshot(&r).demand {
		if pc.inspect(core, k).lookup == .Ready {key = k; found = true; break}
	}
	if !testing.expect(t, found, "reader has a resident") {return}
	before := pc.inspect(core, key)
	if !testing.expect(t, before.age > 0, "resident has a positive age") {return}
	touched, res := rd.registry_protect_readers_through(&e.reg, 0)
	testing.expect_value(t, res, page.Resource_Error.None)
	testing.expect_value(t, touched, 0)
	testing.expect_value(t, pc.inspect(core, key).age, before.age)
	// The immediately preceding age is excluded, not just the zero sentinel.
	touched, res = rd.registry_protect_readers_through(&e.reg, before.age - 1)
	testing.expect_value(t, res, page.Resource_Error.None)
	below := pc.inspect(core, key)
	testing.expect_value(t, below.lookup, pc.Lookup.Ready)
	testing.expect_value(t, below.generation, before.generation)
	testing.expect_value(t, below.age, before.age)
	touched, res = rd.registry_protect_readers_through(&e.reg, before.age)
	testing.expect_value(t, res, page.Resource_Error.None)
	testing.expect(t, touched > 0, "eligible resident is protected")
	protected := pc.inspect(core, key)
	testing.expect_value(t, protected.lookup, pc.Lookup.Ready)
	testing.expect_value(t, protected.generation, before.generation)
	testing.expect(t, protected.age > before.age, "eligible resident age advances")
	// Reusing the original threshold cannot refresh this newer resident again.
	touched, res = rd.registry_protect_readers_through(&e.reg, before.age)
	testing.expect_value(t, res, page.Resource_Error.None)
	again := pc.inspect(core, key)
	testing.expect_value(t, again.lookup, pc.Lookup.Ready)
	testing.expect_value(t, again.generation, before.generation)
	testing.expect_value(t, again.age, protected.age)
}

// Premature destruction must not invalidate either a live owner or a frame
// which outlives its catalog. The host can destroy the registry after abort.
@(test)
test_registry_destroy_waits_for_owner_and_frame :: proc(t: ^testing.T) {
	e: Env
	if !env_init(t, &e, 12) {return}
	defer env_destroy(t, &e)
	o: Owner
	h, ok := open_example(t, &e, &o)
	if !ok {return}
	rd.registry_destroy(&e.reg)
	if !testing.expect(t, rd.registry_source_live(&e.reg, FIX_ID), "live owner keeps registry") {
		close(h)
		return
	}
	frame, err := prepare(h, nil)
	if !testing.expect_value(t, err, Error.None) {
		close(h)
		return
	}
	close(h)
	rd.registry_destroy(&e.reg)
	_, live := rd.frame_status(frame)
	testing.expect(t, live, "published frame keeps registry after owner closes")
	testing.expect(t, rd.frame_abort(frame), "frame remains abortable")
}

// Under entry pressure, a catalog may launch only one physical thumbnail at
// a time. The worker gate makes queued work observable before any completion.
@(test)
test_pressure_launch_has_one_physical_key :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12, false, 256 * 1024 * 1024, 2) {return}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {return}
	defer close(h)
	intrinsics.atomic_store(&env.fx.gate, true)
	defer intrinsics.atomic_store(&env.fx.gate, false)
	frame, err := prepare(h, nil)
	if !testing.expect_value(t, err, Error.None) {return}
	if !testing.expect(t, rd.frame_abort(frame), "frame abort releases its ticket") {return}
	state, state_err := snapshot(h)
	if !testing.expect_value(t, state_err, Error.None) {return}
	if !testing.expect(t, len(state.wanted) > 1, "pressure fixture has multiple wanted thumbnails") {return}
	core := pc.cache_core(&env.cache)
	testing.expect_value(t, pc.job_count(core), 1)
	physical := 0
	for key in state.wanted {
		if pc.demanded(core, key) {physical += 1}
	}
	testing.expect_value(t, physical, 1)
}

// Withdrawing a launch cancels its logical demand, but the worker still owns
// a physical result. A second catalog sharing the source must wait until the
// host processes that result; closing the first owner is not a source barrier.
@(test)
test_withdrawn_launch_keeps_credit_until_host_poll :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	env.fx.all_meta = true
	first, second: Owner
	h1, ok1 := open_example(t, &env, &first)
	if !ok1 {return}
	h2, ok2 := open_example(t, &env, &second)
	if !ok2 {close(h1); return}
	defer close(h2)
	defer close(h1)
	if !testing.expect_value(t, set_range(h1, grid.Page_Range{0, 1}), Error.None) {return}
	if !testing.expect_value(t, set_range(h2, grid.Page_Range{9, 10}), Error.None) {return}
	intrinsics.atomic_store(&env.fx.gate, true)
	defer intrinsics.atomic_store(&env.fx.gate, false)
	frame, err := prepare(h1, nil)
	if !testing.expect_value(t, err, Error.None) {return}
	if !testing.expect(t, rd.frame_abort(frame), "abort first frame") {return}
	state, serr := snapshot(h1)
	if !testing.expect_value(t, serr, Error.None) || !testing.expect_value(t, len(state.wanted), 1) {return}
	key := state.wanted[0]
	core := pc.cache_core(&env.cache)
	if !testing.expect_value(t, pc.inspect(core, key).lookup, pc.Lookup.Pending) {return}
	if !testing.expect(t, env.reg.catalog_credit_busy, "launch charges physical credit") {return}
	if !testing.expect_value(t, set_visible(h1, false), Error.None) {return}
	if !testing.expect(t, env.reg.catalog_credit_busy, "withdrawal retains physical credit") {return}
	if !testing.expect(t, close(h1), "first catalog closes") {return}
	if !testing.expect(t, env.reg.catalog_credit_busy, "shared source keeps credit after close") {return}
	frame, err = prepare(h2, nil)
	if !testing.expect_value(t, err, Error.None) {return}
	if !testing.expect(t, rd.frame_abort(frame), "abort blocked peer frame") {return}
	peer, perr := snapshot(h2)
	if !testing.expect_value(t, perr, Error.None) || !testing.expect_value(t, len(peer.wanted), 1) {return}
	peer_key := peer.wanted[0]
	testing.expect(t, !pc.demanded(core, peer_key), "peer cannot dispatch while credit is held")
	intrinsics.atomic_store(&env.fx.gate, false)
	if !wait_cancelled_result(t, &env) {return}
	if !testing.expect(t, !env.reg.catalog_credit_busy, "host poll repays physical credit") {return}
	frame, err = prepare(h2, nil)
	if !testing.expect_value(t, err, Error.None) {return}
	if !testing.expect(t, rd.frame_abort(frame), "abort peer frame") {return}
	testing.expect_value(t, pc.inspect(core, peer_key).lookup, pc.Lookup.Pending)
	testing.expect(t, env.reg.catalog_credit_busy, "peer launch charges a new credit")
	if !settle(t, &env) {return}
	testing.expect_value(t, pc.inspect(core, peer_key).lookup, pc.Lookup.Ready)
	testing.expect(t, !env.reg.catalog_credit_busy, "completed peer launch repays credit")
}

// A catalog release helper must not release a live reader's consumer, even
// after the reader has withdrawn its notification subscription.
@(test)
test_registry_catalog_release_preserves_unsubscribed_reader :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	r: rd.Reader
	if !testing.expect_value(t, rd.reader_init(&r, &env.cache, &env.reg, env_source(&env), env.alloc), rd.Error.None) {return}
	defer rd.reader_release(&r)
	if !testing.expect(t, rd.reader_unsubscribe(&r), "reader unsubscribes") {return}
	core := pc.cache_core(&env.cache)
	before := pc.consumer_count(core)
	rd.registry_release_consumer(&env.reg, r.consumer)
	testing.expect_value(t, pc.consumer_count(core), before)
	testing.expect(t, rd.reader_snapshot(&r).has_consumer, "reader still owns its consumer")
	testing.expect_value(t, rd.reader_set_bounds(&r, true, rd.Rect{0, 0, 248, 200}), rd.Error.None)
	ticket, err := rd.reader_prepare(&r, nil, target_params(), env.alloc)
	if !testing.expect_value(t, err, rd.Error.None) {return}
	testing.expect(t, rd.ticket_abort(ticket), "reader remains usable")
}

// Three wanted thumbnails in a two-entry cache must settle without evicting
// either resident or relaunching the refused third key on every repaint.
run_two_resident_pressure :: proc(t: ^testing.T, max_bytes: u64, max_entries: int, byte_limited: bool) {
	env: Env
	if !env_init(t, &env, 12, false, max_bytes, max_entries) {return}
	defer env_destroy(t, &env)
	// Page 8 normally has absent metadata to exercise layout fallback. The
	// cache cannot render it, so use valid metadata to exercise admission.
	env.fx.all_meta = true
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {return}
	defer close(h)
	if !testing.expect_value(t, set_range(h, grid.Page_Range{7, 10}), Error.None) {return}
	core := pc.cache_core(&env.cache)
	keys: [3]pc.Cache_Key
	// Hold each physical job until its identity and the older residents' ages
	// have been observed. The gate is always opened before teardown.
	defer intrinsics.atomic_store(&env.fx.gate, false)
	for iteration in 0 ..< 3 {
		intrinsics.atomic_store(&env.fx.gate, true)
		frame, err := prepare(h, nil)
		if !testing.expect_value(t, err, Error.None) {return}
		if !testing.expect(t, rd.frame_abort(frame), "abort pressure frame") {return}
		state, serr := snapshot(h)
		if !testing.expect_value(t, serr, Error.None) {return}
		if !testing.expect_value(t, len(state.wanted), 3) {return}
		for key, i in state.wanted {keys[i] = key}
		if !testing.expect_value(t, pc.job_count(core), 1) {return}
		pending := pc.inspect(core, keys[iteration])
		if !testing.expect_value(t, pending.lookup, pc.Lookup.Pending) {return}
		if !testing.expect(t, pending.generation != 0, "physical launch has a generation") {return}
		for resident in 0 ..< iteration {
			ob := pc.inspect(core, keys[resident])
			if !testing.expect_value(t, ob.lookup, pc.Lookup.Ready) {return}
			if !testing.expect(t, ob.age > pending.generation, "resident protected from pending admission") {return}
		}
		intrinsics.atomic_store(&env.fx.gate, false)
		if !settle(t, &env) {return}
		if !testing.expect_value(t, intrinsics.atomic_load(&env.fx.renders), iteration + 1) {return}
		// Pinpoint whether a resident was lost on the second admission or the
		// refused third admission; a final-state assertion alone cannot tell.
		if !testing.expect_value(t, pc.inspect(core, keys[0]).lookup, pc.Lookup.Ready) {return}
		if iteration >= 1 {
			if !testing.expect_value(t, pc.inspect(core, keys[1]).lookup, pc.Lookup.Ready) {return}
		}
	}
	if !testing.expect_value(t, pc.inspect(core, keys[0]).lookup, pc.Lookup.Ready) {return}
	if !testing.expect_value(t, pc.inspect(core, keys[1]).lookup, pc.Lookup.Ready) {return}
	before0 := pc.inspect(core, keys[0])
	before1 := pc.inspect(core, keys[1])
	if byte_limited {
		// Verify the budget itself is binding: two images fit, three cannot.
		if !testing.expect(t, before0.bytes > 0 && before0.bytes == before1.bytes, "equal nonempty resident images") {return}
		if !testing.expect(t, before0.bytes * 2 <= max_bytes && max_bytes < before0.bytes * 3, "byte limit admits exactly two images") {return}
	}
	launches := intrinsics.atomic_load(&env.fx.renders)
	for _ in 0 ..< 10 {
		frame, err := prepare(h, nil)
		if !testing.expect_value(t, err, Error.None) {return}
		if !testing.expect(t, rd.frame_abort(frame), "abort repeated frame") {return}
		if !settle(t, &env) {return}
	}
	testing.expect_value(t, intrinsics.atomic_load(&env.fx.renders), launches)
	after0 := pc.inspect(core, keys[0])
	after1 := pc.inspect(core, keys[1])
	testing.expect_value(t, after0.lookup, pc.Lookup.Ready)
	testing.expect_value(t, after1.lookup, pc.Lookup.Ready)
	testing.expect_value(t, after0.generation, before0.generation)
	testing.expect_value(t, after1.generation, before1.generation)
}

@(test)
test_two_entry_pressure_settles_without_relaunch :: proc(t: ^testing.T) {
	run_two_resident_pressure(t, 256 * 1024 * 1024, 2, false)
}

// Discover the real rendered byte size in a separate, unconstrained cache.
// This avoids guessing the thumbnail dimensions or accepting a nonbinding limit.
@(test)
test_two_image_byte_pressure_settles_without_relaunch :: proc(t: ^testing.T) {
	bytes: u64
	{
		env: Env
		if !env_init(t, &env, 12) {return}
		defer env_destroy(t, &env)
		env.fx.all_meta = true
		o: Owner
		h, ok := open_example(t, &env, &o)
		if !ok {return}
		defer close(h)
		if !testing.expect_value(t, set_range(h, grid.Page_Range{7, 10}), Error.None) {return}
		frame, err := prepare(h, nil)
		if !testing.expect_value(t, err, Error.None) {return}
		if !testing.expect(t, rd.frame_abort(frame), "abort sizing frame") {return}
		state, serr := snapshot(h)
		if !testing.expect_value(t, serr, Error.None) || !testing.expect(t, len(state.wanted) > 0, "sizing key exists") {return}
		key := state.wanted[0]
		if !settle(t, &env) {return}
		ob := pc.inspect(pc.cache_core(&env.cache), key)
		if !testing.expect_value(t, ob.lookup, pc.Lookup.Ready) || !testing.expect(t, ob.bytes > 0 && ob.bytes <= max(u64) / 3, "valid image size") {return}
		bytes = ob.bytes
	}
	run_two_resident_pressure(t, bytes * 2, 256, true)
}

// A reader that republishes a resident while a catalog job is pending must
// protect that resident before the catalog completion can choose a victim.
@(test)
test_reader_republishes_resident_during_catalog_launch :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	env.fx.all_meta = true
	r: rd.Reader
	if !testing.expect_value(t, rd.reader_init(&r, &env.cache, &env.reg, env_source(&env), env.alloc), rd.Error.None) {return}
	defer rd.reader_release(&r)
	if !testing.expect_value(t, rd.reader_set_bounds(&r, true, rd.Rect{0, 0, 248, 200}), rd.Error.None) {return}
	ticket, err := rd.reader_prepare(&r, nil, target_params(), env.alloc)
	if !testing.expect_value(t, err, rd.Error.None) {return}
	if !testing.expect(t, rd.ticket_abort(ticket), "abort reader frame") {return}
	if !settle(t, &env) {return}
	core := pc.cache_core(&env.cache)
	key: pc.Cache_Key
	found := false
	for candidate in rd.reader_snapshot(&r).demand {
		if pc.inspect(core, candidate).lookup == .Ready {
			key = candidate
			found = true
			break
		}
	}
	if !testing.expect(t, found, "reader has a resident key") {return}
	if !testing.expect_value(t, rd.reader_set_visible(&r, false), rd.Error.None) {return}
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {return}
	defer close(h)
	if !testing.expect_value(t, set_range(h, grid.Page_Range{9, 10}), Error.None) {return}
	intrinsics.atomic_store(&env.fx.gate, true)
	defer intrinsics.atomic_store(&env.fx.gate, false)
	frame, ferr := prepare(h, nil)
	if !testing.expect_value(t, ferr, Error.None) {return}
	if !testing.expect(t, rd.frame_abort(frame), "abort catalog frame") {return}
	state, serr := snapshot(h)
	if !testing.expect_value(t, serr, Error.None) || !testing.expect(t, len(state.wanted) == 1, "one catalog key") {return}
	pending := pc.inspect(core, state.wanted[0])
	if !testing.expect_value(t, pending.lookup, pc.Lookup.Pending) {return}
	before := pc.inspect(core, key)
	if !testing.expect_value(t, before.lookup, pc.Lookup.Ready) {return}
	if !testing.expect(t, before.age <= pending.generation, "resident requires protection") {return}
	if !testing.expect_value(t, rd.reader_set_visible(&r, true), rd.Error.None) {return}
	ticket, err = rd.reader_prepare(&r, nil, target_params(), env.alloc)
	if !testing.expect_value(t, err, rd.Error.None) {return}
	if !testing.expect(t, rd.ticket_abort(ticket), "abort republished reader frame") {return}
	after := pc.inspect(core, key)
	testing.expect_value(t, after.lookup, pc.Lookup.Ready)
	testing.expect(t, after.age > pending.generation, "republished resident protected from pending launch")
	intrinsics.atomic_store(&env.fx.gate, false)
	if !settle(t, &env) {return}
	testing.expect_value(t, pc.inspect(core, key).lookup, pc.Lookup.Ready)
}

// A pre-dispatch failure returns the credit without producing a poll event.
// Waiting catalogs still need a repaint to retry when the registry is reconciled.
@(test)
test_failed_catalog_reservation_wakes_waiter :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	mailbox: rd.Mailbox
	token, err := rd.registry_subscribe_mailbox(&env.reg, &mailbox)
	if !testing.expect_value(t, err, rd.Error.None) {return}
	defer rd.registry_unsubscribe(&env.reg, token)
	if !testing.expect(t, rd.registry_catalog_charge(&env.reg, 123), "credit reserved") {return}
	mailbox.waiting_for_readers = true
	rd.registry_catalog_request_failed(&env.reg, 456)
	testing.expect(t, mailbox.waiting_for_readers && !mailbox.dirty, "unrelated source cannot repay credit")
	rd.registry_catalog_request_failed(&env.reg, 123)
	testing.expect(t, !mailbox.waiting_for_readers && mailbox.dirty, "failed launch wakes waiter without a poll")
}

// A release can remove the reader demand blocking a catalog without a job
// completion or a physical-credit repayment to generate a later notification.
@(test)
test_reader_release_wakes_catalog_without_credit :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	r: rd.Reader
	if !testing.expect_value(t, rd.reader_init(&r, &env.cache, &env.reg, env_source(&env), env.alloc), rd.Error.None) {return}
	defer rd.reader_release(&r)
	mailbox: rd.Mailbox
	token, err := rd.registry_subscribe_mailbox(&env.reg, &mailbox)
	if !testing.expect_value(t, err, rd.Error.None) {return}
	defer rd.registry_unsubscribe(&env.reg, token)
	mailbox.waiting_for_readers = true
	if !testing.expect(t, !env.reg.catalog_credit_busy, "fixture has no dispatch credit") {return}
	if !testing.expect(t, rd.reader_release(&r), "reader releases its consumer") {return}
	testing.expect(t, !mailbox.waiting_for_readers && mailbox.dirty, "release wakes waiter without a poll")
	testing.expect_value(t, env.reg.polls, 0)
}

// A cancelled job can occupy a physical result slot after its logical key
// disappears. Only the last consumer of that source runs the discard barrier.
@(test)
test_last_reader_discards_catalog_credit_without_poll :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	core := pc.cache_core(&env.cache)
	shared, unrelated: rd.Reader
	if !testing.expect_value(t, rd.reader_init(&shared, &env.cache, &env.reg, env_source(&env), env.alloc), rd.Error.None) {return}
	defer rd.reader_release(&shared)
	other := Fixture{count = 12}
	table := fix_table
	table.source_id = proc(_: rawptr) -> u64 {return FIX_ID + 1}
	src := page.Page_Source{state = &other, table = &table}
	if !testing.expect_value(t, rd.reader_init(&unrelated, &env.cache, &env.reg, src, env.alloc), rd.Error.None) {return}
	defer rd.reader_release(&unrelated)
	a, b: Owner
	h, ok := open_example(t, &env, &a)
	if !ok {return}
	defer close(h)
	intrinsics.atomic_store(&env.fx.gate, true)
	defer intrinsics.atomic_store(&env.fx.gate, false)
	id, err := prepare(h, nil)
	if !testing.expect_value(t, err, Error.None) {return}
	if !testing.expect(t, rd.frame_abort(id)) {return}
	start := time.tick_now()
	for intrinsics.atomic_load(&env.fx.renders) == 0 {
		if time.tick_since(start) > 10 * time.Second {
			testing.expect(t, false, "worker did not enter the shared source")
			return
		}
		time.sleep(time.Millisecond)
	}
	if !testing.expect_value(t, set_visible(h, false), Error.None) {return}
	if !testing.expect(t, close(h)) {return}
	testing.expect_value(t, pc.job_count(core), 0)
	testing.expect_value(t, env.reg.consumer_releases, 1)
	if !testing.expect(t, rd.reader_release(&unrelated)) {return}
	testing.expect_value(t, env.reg.consumer_releases, 2)
	if !testing.expect(t, !rd.registry_catalog_quiescent(&env.reg), "unrelated release cannot repay a cancelled render") {return}
	peer, init_err := init(&b, &env.reg, src, DEFAULT_LIMITS, env.alloc)
	if !testing.expect_value(t, init_err, Error.None) {return}
	defer close(peer)
	if !testing.expect_value(t, set_viewport(peer, PANE, target_params()), Error.None) {return}
	if !testing.expect_value(t, set_range(peer, grid.Page_Range{7, 8}), Error.None) {return}
	intrinsics.atomic_store(&other.gate, true)
	defer intrinsics.atomic_store(&other.gate, false)
	id, err = prepare(peer, nil)
	if !testing.expect_value(t, err, Error.None) {return}
	if !testing.expect(t, rd.frame_abort(id)) {return}
	waiting, snap_err := snapshot(peer)
	if !testing.expect_value(t, snap_err, Error.None) {return}
	if !testing.expect_value(t, len(waiting.wanted), 1) {return}
	key := waiting.wanted[0]
	testing.expect_value(t, key.source_id, u64(FIX_ID + 1))
	testing.expect_value(t, pc.inspect(core, key).lookup, pc.Lookup.Missing)
	testing.expect_value(t, pc.job_count(core), 0)
	dirty, derr := take_dirty(peer)
	if !testing.expect_value(t, derr, Error.None) {return}
	testing.expect(t, !dirty, "blocked prepare must not spin while the slot is occupied")
	if !testing.expect(t, rd.reader_release(&shared)) {return}
	dirty, derr = take_dirty(peer)
	if !testing.expect_value(t, derr, Error.None) {return}
	testing.expect(t, dirty, "last reader release must wake blocked peer without a poll")
	dirty, derr = take_dirty(peer)
	testing.expect_value(t, derr, Error.None)
	testing.expect(t, !dirty, "wake is consumed exactly once")
	testing.expect_value(t, env.reg.consumer_releases, 3)
	if !testing.expect(t, rd.registry_catalog_quiescent(&env.reg), "last source release discards its slot") {return}
	id, err = prepare(peer, nil)
	if !testing.expect_value(t, err, Error.None) {return}
	if !testing.expect(t, rd.frame_abort(id)) {return}
	testing.expect_value(t, env.reg.polls, 0)
	testing.expect_value(t, pc.inspect(core, key).lookup, pc.Lookup.Pending)
	testing.expect_value(t, pc.job_count(core), 1)
	intrinsics.atomic_store(&other.gate, false)
	if !settle(t, &env) {return}
	testing.expect_value(t, pc.inspect(core, key).lookup, pc.Lookup.Ready)
	testing.expect_value(t, env.reg.processed_total, 1)
	testing.expect_value(t, intrinsics.atomic_load(&other.renders), 1)
	testing.expect(t, close(peer))
	testing.expect_value(t, env.reg.consumer_releases, 4)
}

// Permit one render at a time. Entry into the next render proves that the
// previous result has reached the completion queue of this single worker.
@(private)
await_catalog_render :: proc(t: ^testing.T, fx: ^Fixture, ordinal: int) -> bool {
	start := time.tick_now()
	for intrinsics.atomic_load(&fx.renders) < ordinal {
		if time.tick_since(start) > 10 * time.Second {
			testing.expectf(t, false, "render %d did not start", ordinal)
			return false
		}
		time.sleep(time.Millisecond)
	}
	return testing.expect_value(t, intrinsics.atomic_load(&fx.renders), ordinal)
}

@(test)
test_incoming_prefetch_survives_catalog_then_yields_to_visible_page :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12, false, 256 * 1024 * 1024, 1) {return}
	defer env_destroy(t, &env)
	env.fx.all_meta = true
	core := pc.cache_core(&env.cache)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {return}
	defer close(h)
	// Warm page 8, then switch the catalog to page 9. Page 8 must be
	// resident but have no owner when the new catalog request starts.
	if !testing.expect_value(t, set_range(h, grid.Page_Range{8, 9}), Error.None) {return}
	frame, err := prepare(h, nil)
	if !testing.expect_value(t, err, Error.None) {return}
	if !testing.expect(t, rd.frame_abort(frame)) {return}
	if !settle(t, &env) {return}
	p := pc.Cache_Key{FIX_ID, 8, .Thumbnail, 120}
	c := pc.Cache_Key{FIX_ID, 9, .Thumbnail, 120}
	v := pc.Cache_Key{FIX_ID, 7, .Thumbnail, 120}
	if !testing.expect_value(t, pc.inspect(core, p).lookup, pc.Lookup.Ready) {return}
	if !testing.expect_value(t, set_range(h, grid.Page_Range{9, 10}), Error.None) {return}
	intrinsics.atomic_store(&env.fx.gate, true)
	defer intrinsics.atomic_store(&env.fx.gate, false)
	frame, err = prepare(h, nil)
	if !testing.expect_value(t, err, Error.None) {return}
	if !testing.expect(t, rd.frame_abort(frame)) {return}
	if !await_catalog_render(t, &env.fx, 2) {return}
	catalog := pc.inspect(core, c)
	if !testing.expect_value(t, catalog.lookup, pc.Lookup.Pending) {return}
	if !testing.expect(t, !pc.demanded(core, p) && pc.inspect(core, p).age < catalog.generation) {return}

	r: rd.Reader
	if !testing.expect_value(t, rd.reader_init(&r, &env.cache, &env.reg, env_source(&env), env.alloc), rd.Error.None) {return}
	defer rd.reader_release(&r)
	defer intrinsics.atomic_store(&env.fx.gate, false)
	if !testing.expect(t, rd.reader_unsubscribe(&r)) {return}
	if !testing.expect_value(t, rd.reader_set_range(&r, 7, 9), rd.Error.None) {return}
	if !testing.expect_value(t, rd.reader_set_bounds(&r, true, rd.Rect{0, 0, 248, 200}), rd.Error.None) {return}
	ticket, terr := rd.reader_prepare(&r, nil, target_params(), env.alloc)
	if !testing.expect_value(t, terr, rd.Error.None) {return}
	if !testing.expect(t, rd.ticket_abort(ticket)) {return}
	keys := rd.reader_snapshot(&r).demand
	if !testing.expect_value(t, len(keys), 4) {return}
	testing.expect_value(t, keys[0], v)
	testing.expect_value(t, keys[2], p)
	protected := pc.inspect(core, p)
	visible := pc.inspect(core, v)
	if !testing.expect_value(t, visible.lookup, pc.Lookup.Pending) {return}
	if !testing.expect(t, catalog.generation < protected.age && protected.age < visible.generation,
	                   "prefetch protection must precede visible dispatch") {return}

	intrinsics.atomic_store(&env.fx.allow_through, 2)
	if !await_catalog_render(t, &env.fx, 3) {return}
	n, result := rd.registry_poll(&env.reg)
	if !testing.expect_value(t, result, page.Resource_Error.None) {return}
	if !testing.expect_value(t, n, 1) {return}
	testing.expect_value(t, pc.inspect(core, c).lookup, pc.Lookup.Deferred)
	testing.expect_value(t, pc.inspect(core, p).lookup, pc.Lookup.Ready)
	testing.expect_value(t, pc.inspect(core, p).age, protected.age)
	intrinsics.atomic_store(&env.fx.allow_through, 3)
	if !await_catalog_render(t, &env.fx, 4) {return}
	n, result = rd.registry_poll(&env.reg)
	if !testing.expect_value(t, result, page.Resource_Error.None) {return}
	if !testing.expect_value(t, n, 1) {return}
	testing.expect_value(t, pc.inspect(core, v).lookup, pc.Lookup.Ready)
	testing.expect_value(t, pc.inspect(core, p).lookup, pc.Lookup.Deferred)
	testing.expect_value(t, pc.inspect(core, c).lookup, pc.Lookup.Deferred)
	intrinsics.atomic_store(&env.fx.gate, false)
	if !settle(t, &env) {return}
	testing.expect_value(t, intrinsics.atomic_load(&env.fx.renders), 5)
}

// The visible geometry owns its residents before the host can paint it.
// Block page 9 and expose a warm page 8 either side of the launch.
@(test)
test_unpainted_peer_window_protects_resident :: proc(t: ^testing.T) {
	for during_launch in 0 ..< 3 {
		env: Env
		if !env_init(t, &env, 12, false, 256 * 1024 * 1024, 1) {return}
		defer env_destroy(t, &env)
		env.fx.all_meta = true
		core := pc.cache_core(&env.cache)
		a, b: Owner
		h, ok := open_example(t, &env, &a)
		if !ok {return}
		defer close(h)
		if !testing.expect_value(t, set_range(h, grid.Page_Range{8, 9}), Error.None) {return}
		frame, err := prepare(h, nil)
		if !testing.expect_value(t, err, Error.None) {return}
		if !testing.expect(t, rd.frame_abort(frame)) {return}
		if !settle(t, &env) {return}
		p := pc.Cache_Key{FIX_ID, 8, .Thumbnail, 120}
		c := pc.Cache_Key{FIX_ID, 9, .Thumbnail, 120}
		warm := pc.inspect(core, p)
		if !testing.expect_value(t, warm.lookup, pc.Lookup.Ready) {return}
		if !testing.expect_value(t, set_range(h, grid.Page_Range{9, 10}), Error.None) {return}
		peer, opened := open_example(t, &env, &b)
		if !opened {return}
		defer close(peer)
		if !testing.expect_value(t, set_visible(peer, false), Error.None) {return}
		if !testing.expect_value(t, set_range(peer, grid.Page_Range{8, 9}), Error.None) {return}
		if during_launch == 0 {
			if !testing.expect_value(t, set_visible(peer, true), Error.None) {return}
		}
		intrinsics.atomic_store(&env.fx.gate, true)
		defer intrinsics.atomic_store(&env.fx.gate, false)
		frame, err = prepare(h, nil)
		if !testing.expect_value(t, err, Error.None) {return}
		if !testing.expect(t, rd.frame_abort(frame)) {return}
		if !await_catalog_render(t, &env.fx, 2) {return}
		job := pc.inspect(core, c)
		if !testing.expect_value(t, job.lookup, pc.Lookup.Pending) {return}
		// A second catalog joins the pending work. Its launcher can close
		// before the incoming resident becomes visible.
		keeper: Owner
		joined: Handle
		defer if during_launch == 2 && joined.owner != nil {close(joined)}
		if during_launch == 2 {
			joined, err = init(&keeper, &env.reg, env_source(&env), DEFAULT_LIMITS, env.alloc)
			if !testing.expect_value(t, err, Error.None) {return}
			if !testing.expect_value(t, set_card_size(joined, 120), Error.None) {return}
			if !testing.expect_value(t, set_range(joined, grid.Page_Range{9, 10}), Error.None) {return}
			if !testing.expect_value(t, set_viewport(joined, PANE, target_params()), Error.None) {return}
			ticket, terr := prepare(joined, nil)
			if !testing.expect_value(t, terr, Error.None) {return}
			if !testing.expect(t, rd.frame_abort(ticket)) {return}
			if !testing.expect(t, close(h)) {return}
			if !testing.expect_value(t, pc.inspect(core, c).lookup, pc.Lookup.Pending) {return}
			testing.expect_value(t, pc.inspect(core, c).generation, job.generation)
		}
		if during_launch != 0 {
			testing.expect_value(t, pc.inspect(core, p).age, warm.age)
			if !testing.expect_value(t, set_visible(peer, true), Error.None) {return}
		}
		state, serr := snapshot(peer)
		if !testing.expect_value(t, serr, Error.None) {return}
		testing.expect(t, !state.demand_active && len(state.wanted) == 0 && !pc.demanded(core, p))
		testing.expectf(t, pc.inspect(core, p).age > job.generation, "unpainted resident protected, during=%d", during_launch)
		intrinsics.atomic_store(&env.fx.gate, false)
		if !settle(t, &env) {return}
		testing.expect_value(t, pc.inspect(core, p).lookup, pc.Lookup.Ready)
		testing.expect_value(t, pc.inspect(core, p).generation, warm.generation)
		testing.expect_value(t, pc.inspect(core, c).lookup, pc.Lookup.Deferred)
	}
}

// Reduced from seed 12346, trace 85. Showing before any viewport is
// configured must not synthesize scroll bounds from the default card.
@(test)
test_show_before_first_viewport_preserves_empty_geometry :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	o: Owner
	h, err := init(&o, &env.reg, env_source(&env), DEFAULT_LIMITS, env.alloc)
	if !testing.expect_value(t, err, Error.None) {return}
	defer close(h)
	if !testing.expect_value(t, set_visible(h, false), Error.None) {return}
	if !testing.expect_value(t, set_visible(h, true), Error.None) {return}
	state, serr := snapshot(h)
	if !testing.expect_value(t, serr, Error.None) {return}
	testing.expect_value(t, state.max_scroll, f64(0))
	testing.expect(t, !state.has_layout && len(state.wanted) == 0 && state.meta_reads == 0)
	testing.expect_value(t, pc.job_count(pc.cache_core(&env.cache)), 0)
}

// A shared pending generation outlives its launcher's mailbox. Its identity
// remains available to the registry for incoming resident protection.
@(test)
test_shared_launch_identity_survives_catalog_close :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	a, b: Owner
	h1, ok1 := open_example(t, &env, &a)
	if !ok1 {return}
	defer close(h1)
	h2, ok2 := open_example(t, &env, &b)
	if !ok2 {return}
	defer close(h2)
	defer intrinsics.atomic_store(&env.fx.gate, false)
	intrinsics.atomic_store(&env.fx.gate, true)
	f, err := prepare(h1, nil)
	if !testing.expect_value(t, err, Error.None) {return}
	if !testing.expect(t, rd.frame_abort(f)) {return}
	state, serr := snapshot(h1)
	if !testing.expect_value(t, serr, Error.None) || !testing.expect(t, len(state.wanted) > 0) {return}
	core := pc.cache_core(&env.cache)
	key := state.wanted[0]
	job := pc.inspect(core, key)
	if !testing.expect_value(t, job.lookup, pc.Lookup.Pending) {return}
	f, err = prepare(h2, nil)
	if !testing.expect_value(t, err, Error.None) {return}
	if !testing.expect(t, rd.frame_abort(f)) {return}
	if !testing.expect(t, close(h1)) {return}
	testing.expect_value(t, pc.inspect(core, key).lookup, pc.Lookup.Pending)
	testing.expect_value(t, env.reg.catalog_launch_key, key)
	testing.expect_value(t, env.reg.catalog_launch_generation, job.generation)
}

// A reserved physical dispatch is registry-owned even before a subscriber or
// frame exists. Destroying the registry at that point would lose the credit.
@(test)
test_registry_destroy_waits_for_catalog_credit :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	if !testing.expect(t, rd.registry_catalog_charge(&env.reg, FIX_ID), "reserve catalog credit") {return}
	rd.registry_destroy(&env.reg)
	testing.expect(t, env.reg.self == &env.reg, "reserved credit keeps registry alive")
	testing.expect(t, env.reg.catalog_credit_busy, "destroy preserves outstanding credit")
	rd.registry_catalog_request_failed(&env.reg, FIX_ID)
	testing.expect(t, !env.reg.catalog_credit_busy, "failed reservation returns credit")
}

@(private = "file")
open_three_catalogs :: proc(t: ^testing.T, env: ^Env, owners: ^[3]Owner, views: ^[3]Handle) -> bool {
	for &h, i in views^ {
		err: Error
		h, err = init(&owners^[i], &env.reg, env_source(env), DEFAULT_LIMITS, env.alloc)
		if !testing.expect_value(t, err, Error.None) {return false}
		if !testing.expect_value(t, set_card_size(h, 120), Error.None) {return false}
		if !testing.expect_value(t, set_range(h, grid.Page_Range{u32(i*4), u32(i*4+4)}), Error.None) {return false}
		if !testing.expect_value(t, set_viewport(h, PANE, target_params()), Error.None) {return false}
	}
	return true
}

// A host always paints in the same order. A completion must give the next
// waiting window a chance before the first one can fill its entire range.
@(test)
test_catalog_rotation_under_fixed_host_order :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	env.fx.all_meta = true
	owners: [3]Owner
	views: [3]Handle
	defer {
		for h in views {close(h)}
	}
	if !open_three_catalogs(t, &env, &owners, &views) {return}
	core := pc.cache_core(&env.cache)
	for round in 0 ..< 12 {
		for h in views {
			ticket, err := prepare(h, nil)
			if !testing.expect_value(t, err, Error.None) {return}
			if !testing.expect(t, rd.frame_abort(ticket)) {return}
		}
		if !testing.expect_value(t, pc.job_count(core), 1) {return}
		page_id := u32(4*(round%3) + round/3)
		key := pc.Cache_Key{FIX_ID, page_id, .Thumbnail, 120}
		if !testing.expectf(t, pc.inspect(core, key).lookup == .Pending,
			"round %d should dispatch page %d, got %d", round, page_id, env.reg.catalog_launch_key.page) {return}
		if !settle(t, &env) {return}
	}
	testing.expect_value(t, intrinsics.atomic_load(&env.fx.renders), 12)
}

// Remove the next two waiters without a worker completion. A denied peer
// must be woken even if the host consumed its dirty bit after polling.
@(test)
test_catalog_turn_withdrawal_wakes_next :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	env.fx.all_meta = true
	owners: [3]Owner
	views: [3]Handle
	defer {
		for h in views {close(h)}
	}
	if !open_three_catalogs(t, &env, &owners, &views) {return}
	for h in views {
		for _ in 0 ..< 3 {
			ticket, perr := prepare(h, nil)
			if !testing.expect_value(t, perr, Error.None) {return}
			if !testing.expect(t, rd.frame_abort(ticket)) {return}
		}
	}
	if !settle(t, &env) {return}
	// The first view wants another key but must wait behind both peers.
	ticket, err := prepare(views[0], nil)
	if !testing.expect_value(t, err, Error.None) {return}
	if !testing.expect(t, rd.frame_abort(ticket)) {return}
	if !testing.expect_value(t, len(env.reg.catalog_waiters), 3) {return}
	if !testing.expect_value(t, set_visible(views[1], false), Error.None) {return}
	testing.expect_value(t, len(env.reg.catalog_waiters), 2)
	before, _ := snapshot(views[0])
	testing.expect(t, !before.dirty)
	if !testing.expect(t, close(views[2])) {return}
	after, _ := snapshot(views[0])
	testing.expect(t, after.dirty)
	testing.expect_value(t, after.notifications, before.notifications)
	ticket, err = prepare(views[0], nil)
	if !testing.expect_value(t, err, Error.None) {return}
	if !testing.expect(t, rd.frame_abort(ticket)) {return}
	testing.expect_value(t, len(env.reg.catalog_waiters), 0)
	testing.expect_value(t, env.reg.catalog_launch_key.page, u32(1))
	if !settle(t, &env) {return}
}

// The input contains only actions. Read every result from the live cache,
// registry and mailboxes, never from the model's expected state.
@(private = "file")
replay_turns :: proc(t: ^testing.T, trace: int, ops: []byte) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	env.fx.all_meta = true
	owners: [3]Owner
	views: [3]Handle
	defer {
		for h in views {close(h)}
	}
	if !open_three_catalogs(t, &env, &owners, &views) {return}
	core := pc.cache_core(&env.cache)
	for op, step in ops {
		switch op {
		case 0:
			if !testing.expect_value(t, step, 0) {return}
		case 1, 2, 3:
			f, err := prepare(views[op-1], nil)
			if !testing.expect_value(t, err, Error.None) {return}
			if !testing.expect(t, rd.frame_abort(f)) {return}
		case 4, 5, 6:
			h := views[op-4]
			if !testing.expect_value(t, set_visible(h, false), Error.None) {return}
			if !testing.expect_value(t, set_visible(h, true), Error.None) {return}
		case 7:
			if !settle(t, &env) {return}
		case:
			testing.fail_now(t, "unrecognized catalog turn")
		}
		owner, order := 0, 0
		ready: [3]int
		for pg in 0 ..< 12 {
			key := pc.Cache_Key{FIX_ID, u32(pg), .Thumbnail, 120}
			#partial switch pc.inspect(core, key).lookup {
			case .Pending:
				if !testing.expect_value(t, owner, 0) {return}
				owner = pg/4 + 1
			case .Ready:
				ready[pg/4] += 1
			}
		}
		testing.expect_value(t, env.reg.catalog_credit_busy, owner != 0)
		for waiter in env.reg.catalog_waiters {
			id := 0
			for &o, i in owners {
				if waiter == &o.view.mailbox {id = i+1}
			}
			if !testing.expect(t, id != 0) {return}
			order = 10*order + id
		}
		fmt.printf("CATALOG_TURN %d %d %d %d %d %d %d %d\n", trace, step, op, owner, order, ready[0], ready[1], ready[2])
	}
}

@(test)
test_catalog_turn_replay :: proc(t: ^testing.T) {
	path := os.get_env("CATALOG_TURNS", context.temp_allocator)
	defer free_all(context.temp_allocator)
	if path == "" {return} // stage_native requires every trace row
	data, err := os.read_entire_file_from_path(path, context.allocator)
	if err != nil {testing.fail_now(t, "cannot read catalog operations")}
	defer delete(data)
	start, trace := 0, 0
	for op, i in data {
		if i > 0 && op == 0 {
			replay_turns(t, trace, data[start:i])
			start = i
			trace += 1
		}
	}
	replay_turns(t, trace, data[start:])
}

// Page 3 has no metadata in the worker. It should keep its paper fallback
// while page 4 can still load, with or without a global deferral.
@(test)
test_failed_thumbnail_yields_to_following_page :: proc(t: ^testing.T) {
	for i in 0 ..< 2 {
		testing.expect_value(t, check_thumbnail_failure(t, i == 1), 2)
	}
}

@(private = "file")
check_thumbnail_failure :: proc(t: ^testing.T, release_empty: bool) -> (renders: int) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	o: Owner
	h, ok := open_example(t, &env, &o)
	if !ok {return}
	defer close(h)
	if !testing.expect_value(t, set_range(h, grid.Page_Range{3,5}), Error.None) {return}
	core := pc.cache_core(&env.cache)
	bad := pc.Cache_Key{FIX_ID, 3, .Thumbnail, 120}
	good := pc.Cache_Key{FIX_ID, 4, .Thumbnail, 120}
	for round in 0 ..< 8 {
		f, err := prepare(h, nil)
		if !testing.expect_value(t, err, Error.None) {return}
		if !testing.expect(t, rd.frame_abort(f)) {return}
		if round == 0 {
			if !testing.expect_value(t, pc.inspect(core, bad).lookup, pc.Lookup.Pending) {return}
		} else if round == 1 {
			if !testing.expect_value(t, pc.inspect(core, good).lookup, pc.Lookup.Pending) {return}
		} else {
			testing.expect_value(t, pc.job_count(core), 0)
		}
		if !settle(t, &env) {return}
		if round == 0 && release_empty {
			// A consumer with no protected pages frees no space, but its
			// release clears cache-global deferrals.
			unused: Owner
			tmp, init_err := init(&unused, &env.reg, env_source(&env), DEFAULT_LIMITS, env.alloc)
			if !testing.expect_value(t, init_err, Error.None) {return}
			if !testing.expect(t, close(tmp)) {return}
			testing.expect_value(t, pc.inspect(core, bad).lookup, pc.Lookup.Missing)
		}
	}
	testing.expect_value(t, pc.inspect(core, good).lookup, pc.Lookup.Ready)
	testing.expect_value(t, intrinsics.atomic_load(&env.fx.renders), 1)

	// Removing a protected window permits exactly one fresh attempt.
	env.fx.all_meta = true
	other: Owner
	peer, opened := open_example(t, &env, &other)
	if !opened {return}
	defer close(peer)
	if !testing.expect_value(t, set_visible(peer, false), Error.None) {return}
	f, err := prepare(h, nil)
	if !testing.expect_value(t, err, Error.None) {return}
	if !testing.expect(t, rd.frame_abort(f)) {return}
	if !settle(t, &env) {return}
	testing.expect_value(t, pc.inspect(core, bad).lookup, pc.Lookup.Ready)
	return intrinsics.atomic_load(&env.fx.renders)
}

// A peer may consume its poll delivery while the owner's failed key is
// still Deferred. Retiring that demand must wake the peer without a poll.
@(test)
test_deferred_cleanup_wakes_blocked_peer :: proc(t: ^testing.T) {
	env: Env
	if !env_init(t, &env, 12) {return}
	defer env_destroy(t, &env)
	a, b: Owner
	h, ok := open_example(t, &env, &a)
	if !ok {return}
	defer close(h)
	peer, opened := open_example(t, &env, &b)
	if !opened {return}
	defer close(peer)
	if !testing.expect_value(t, set_range(h, grid.Page_Range{3,4}), Error.None) {return}
	if !testing.expect_value(t, set_range(peer, grid.Page_Range{4,5}), Error.None) {return}
	paint :: proc(t: ^testing.T, view: Handle) -> bool {
		f, err := prepare(view, nil)
		return testing.expect_value(t, err, Error.None) && testing.expect(t, rd.frame_abort(f))
	}
	if !paint(t, h) || !settle(t, &env) {return}
	if !paint(t, peer) {return}
	before, _ := snapshot(peer)
	testing.expect(t, !before.dirty)
	if !paint(t, h) {return}
	after, _ := snapshot(peer)
	testing.expect(t, after.dirty, "peer can retry after catalog deferral ends")
	testing.expect_value(t, after.notifications, before.notifications)
	if !paint(t, peer) || !settle(t, &env) {return}
	testing.expect_value(t, pc.inspect(pc.cache_core(&env.cache), {FIX_ID, 4, .Thumbnail, 120}).lookup, pc.Lookup.Ready)
}

// A publication that would take a resident out of the union while a peer's key is deferred
// is refused: losing the resident would reset the peer's retry state. The keys are handed to
// publish directly, because a window change withdraws demand before the next publication.
@(test)
test_publication_that_drops_a_resident_keeps_a_peer_deferral :: proc(t: ^testing.T) {
	env: Env
	// One cache entry: the peer's thumbnail is refused while the resident is demanded.
	if !env_init(t, &env, 12, false, 256 * 1024 * 1024, 1) {return}
	defer env_destroy(t, &env)
	first, second: Owner
	h1, ok1 := open_example(t, &env, &first)
	if !ok1 {return}
	defer close(h1)
	h2, ok2 := open_example(t, &env, &second)
	if !ok2 {return}
	defer close(h2)
	if !testing.expect_value(t, set_range(h1, grid.Page_Range{7, 8}), Error.None) {return}
	id, err := prepare(h1, nil)
	if !testing.expect_value(t, err, Error.None) {return}
	if !testing.expect(t, rd.frame_abort(id)) {return}
	if !settle(t, &env) {return}
	core := pc.cache_core(&env.cache)
	v1 := view_of(h1)
	if !testing.expect_value(t, len(v1.demand), 1) {return}
	resident := v1.demand[0]
	if !testing.expect_value(t, pc.inspect(core, resident).lookup, pc.Lookup.Ready) {return}
	if !testing.expect_value(t, set_range(h2, grid.Page_Range{0, 1}), Error.None) {return}
	id, err = prepare(h2, nil)
	if !testing.expect_value(t, err, Error.None) {return}
	if !testing.expect(t, rd.frame_abort(id)) {return}
	if !settle(t, &env) {return}
	v2 := view_of(h2)
	if !testing.expect_value(t, len(v2.demand), 1) {return}
	refused := v2.demand[0]
	if !testing.expect_value(t, pc.inspect(core, refused).lookup, pc.Lookup.Deferred) {return}
	other := resident
	other.page = 9
	jobs := pc.job_count(core)
	testing.expect_value(t, publish(v1, []pc.Cache_Key{other}), Error.None)
	testing.expect_value(t, pc.inspect(core, refused).lookup, pc.Lookup.Deferred)
	testing.expect_value(t, pc.deferred_count(core), 1)
	testing.expect_value(t, pc.job_count(core), jobs)
	if testing.expect_value(t, len(v1.demand), 1) {
		testing.expect_value(t, v1.demand[0], resident)
	}
}
