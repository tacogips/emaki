#+build darwin
#+test
package editor_video

import "core:sync"
import "core:testing"
import rl "../rich_layout"
import re "../rich_editor"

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
	h.residents[0].key.state = .Live
	h.residents[0].layout = 4
	h.residents[1].key.state = .Failed
	h.residents[1].layout = 4
	// Duplicate raw IDs make the layout snapshot inconsistent.
	media := [?]rl.Media{{id = 3}, {id = 3}}
	observe(&h, rl.View{raw_media = media[:]}, nil, re.Viewport{}, 5)
	testing.expect(t, h.invalid && !h.blocked)
	for s in h.residents {
		testing.expect(t, s.key.state == .Draining && s.layout == 0)
	}
}
