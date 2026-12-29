#+build darwin
#+test
package editor_video

import "core:sync"
import "core:testing"
import rl "../rich_layout"
import re "../rich_editor"

@(test)
exhausted_host_never_restores_authority :: proc(t: ^testing.T) {
	h: Host
	h.self = &h
	h.thread = int(sync.current_thread_id())
	h.serials.exhausted = true
	h.residents[0].key.state = .Live
	h.residents[0].layout = 7
	observe(&h, rl.View{}, nil, re.Viewport{}, 8)
	testing.expect(t, h.invalid && h.residents[0].key.state == .Draining)
	observe(&h, rl.View{}, nil, re.Viewport{}, 9)
	testing.expect(t, h.invalid && h.residents[0].layout == 0)
}

@(test)
window_close_revokes_authority_before_drain :: proc(t: ^testing.T) {
	h: Host
	h.self = &h
	h.thread = int(sync.current_thread_id())
	h.lifetime = 1
	s := &h.residents[0]
	s.key.state, s.key.id = .Live, 8
	s.incarnation, s.layout = 2, 3
	s.token.serial = 4
	begin_close(&h)
	testing.expect(t, h.closing && !h.busy && s.key.state == .Draining)
	testing.expect(t, s.layout == 0 && s.token.serial == 0)
	testing.expect(t, !current(&h, {1, 2, 8, 3, 0}))
	begin_close(&h)
	testing.expect(t, s.key.state == .Draining)
}

@(test)
failed_bridge_cleanup_remains_scheduled :: proc(t: ^testing.T) {
	h: Host
	h.self = &h
	h.thread = int(sync.current_thread_id())
	s := &h.residents[0]
	s.key.state = .Failed
	s.bridge.self = &s.bridge
	testing.expect(t, needs_turn(&h))
	// An externally owned receipt must be retired by its owner, not polled
	// repeatedly by the panel timer.
	s.region.phase = .Bound
	testing.expect(t, !needs_turn(&h))
	s.region.phase = .Vacant
	s.bridge.self = nil
	testing.expect(t, !needs_turn(&h))
}

@(test)
retry_waits_for_cleanup_and_revokes_identity :: proc(t: ^testing.T) {
	h: Host
	h.self = &h
	h.thread = int(sync.current_thread_id())
	h.lifetime = 7
	s := &h.residents[0]
	s.key.state = .Failed
	s.key.id = 12
	s.incarnation = 3
	s.layout = 9
	b, ok := binding(&h,12)
	testing.expect(t, ok && !current(&h,b))
	s.initialized = true
	testing.expect_value(t, retry(&h,b), .Busy)
	testing.expect(t, s.key.state == .Failed && s.layout == 9)
	s.initialized = false
	s.projected = true
	testing.expect_value(t, retry(&h,b), .Busy)
	s.projected = false
	s.bridge.self = &s.bridge
	testing.expect_value(t, retry(&h,b), .Busy)
	testing.expect(t, s.key.state == .Failed && s.layout == 9)
	s.bridge.self = nil
	s.region.phase = .Ready
	testing.expect_value(t, retry(&h,b), .Busy)
	testing.expect(t, s.key.state == .Failed && s.layout == 9)
	s.region.phase = .Vacant
	stale := b
	stale.incarnation += 1
	testing.expect_value(t, retry(&h,stale), .Stale)
	testing.expect_value(t, retry(&h,b), .None)
	testing.expect(t, s.key.state == .Draining && s.layout == 0 && h.blocked)
	testing.expect_value(t, retry(&h,b), .Stale)
}

@(test)
invalid_snapshot_revokes_existing_residents :: proc(t: ^testing.T) {
	h: Host
	h.self = &h
	h.thread = int(sync.current_thread_id())
	h.blocked = true
	for &resident, i in h.residents {
		resident.key.state = .Live if i % 2 == 0 else .Failed
		resident.key.id, resident.layout = u64(i + 1), 4
	}
	// Duplicate raw IDs make the layout snapshot inconsistent.
	media := [?]rl.Media{{id = 3}, {id = 3}}
	observe(&h, rl.View{raw_media = media[:]}, nil, re.Viewport{}, 5)
	testing.expect(t, h.invalid && !h.blocked)
	for s in h.residents {
		testing.expect(t, s.key.state == .Draining && s.layout == 0)
	}
}

@(test)
capture_layout_callback_preserves_outer_guard :: proc(t: ^testing.T) {
	p: re.Panel
	h: Host
	h.self, h.panel = &h, &p
	h.thread = int(sync.current_thread_id())
	h.busy, h.capture.encoding = true, true
	p.busy = 1
	h.residents[0].key.state = .Live
	h.residents[0].layout = 4
	media := [?]rl.Media{{id = 3}, {id = 3}}
	observe(&h, rl.View{raw_media = media[:]}, nil, re.Viewport{}, 5)
	testing.expect(t, h.busy && h.invalid)
	testing.expect(t, h.residents[0].key.state == .Draining && h.residents[0].layout == 0)
}

@(test)
capture_invalidation_revokes_replaced_resident :: proc(t: ^testing.T) {
	p: re.Panel
	h: Host
	h.self, h.panel = &h, &p
	h.thread = int(sync.current_thread_id())
	h.busy, h.capture.encoding = true, true
	p.busy = 1
	h.blocked = true
	h.residents[0].key.state = .Live
	h.residents[0].layout = 4
	invalidate(&h, nil, true)
	testing.expect(t, h.busy && !h.blocked)
	testing.expect(t, h.residents[0].key.state == .Draining && h.residents[0].layout == 0)
}

@(test)
capture_draw_rejects_invalid_callback_authority :: proc(t: ^testing.T) {
	testing.expect(t, !draw_video(nil, nil, nil, 0))
	p: re.Panel
	h: Host
	h.self, h.panel = &h, &p
	h.thread = int(sync.current_thread_id())
	h.busy, h.capture.encoding = true, true
	// A capture flag alone must not admit a callback outside the panel guard.
	testing.expect(t, !draw_video(&h, nil, nil, 0))
	p.busy = 1
	h.self = nil
	testing.expect(t, !draw_video(&h, nil, nil, 0))
}

@(test)
retry_damage_waits_for_publishable_service :: proc(t: ^testing.T) {
	h: Host
	h.self = &h
	h.thread = int(sync.current_thread_id())
	h.retry_damage = true
	testing.expect(t, needs_turn(&h))
	changed, _, err := turn(&h, false)
	testing.expect(t, !changed && err == .None && h.retry_damage)
	testing.expect(t, needs_turn(&h))
	changed, _, err = turn(&h, true)
	testing.expect(t, changed && err == .None && !h.retry_damage)
	testing.expect(t, !needs_turn(&h))
	changed, _, err = turn(&h, true)
	testing.expect(t, !changed && err == .None)
}

@(test)
replacement_reconcile_waits_for_publishable_service :: proc(t: ^testing.T) {
	h: Host
	h.self = &h
	h.thread = int(sync.current_thread_id())
	h.blocked = true
	h.residents[0].key.state = .Draining
	changed, reconcile, err := turn(&h, false)
	testing.expect(t, !changed && !reconcile && err == .None)
	testing.expect(t, h.residents[0].key.state == .Free && h.reconcile_pending && needs_turn(&h))
	changed, reconcile, err = turn(&h, true)
	testing.expect(t, !changed && reconcile && err == .None && !h.reconcile_pending)
	changed, reconcile, err = turn(&h, true)
	testing.expect(t, !changed && !reconcile && err == .None && !needs_turn(&h))
}

@(test)
replacement_capture_revokes_prior_placement :: proc(t: ^testing.T) {
	testing.expect(t, !still_visible(nil, {}))
	h: Host
	h.self = &h
	h.thread = int(sync.current_thread_id())
	h.lifetime = 1
	s := &h.residents[0]
	s.key.state, s.key.id = .Live, 8
	s.incarnation, s.layout = 2, 3
	token := Placement_Token{binding = {1, 2, 8, 3, 0}, serial = 4}
	s.token = token
	h.capture.serial = 5
	// No panel or playback session is needed: a superseded serial must be
	// rejected before either is consulted, even with the same binding.
	testing.expect(t, !still_visible(&h, token))
	h.capture.serial = 4
	h.capture.pending = true
	testing.expect(t, !still_visible(&h, token))
	h.capture.pending = false
	s.token = {}
	testing.expect(t, !still_visible(&h, token))
}
