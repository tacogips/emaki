#+build darwin
#+test
package editor_video

import "core:sync"
import "core:testing"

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
	stale := b
	stale.incarnation += 1
	testing.expect_value(t, retry(&h,stale), .Stale)
	testing.expect_value(t, retry(&h,b), .None)
	testing.expect(t, s.key.state == .Draining && s.layout == 0 && h.blocked)
	testing.expect_value(t, retry(&h,b), .Stale)
}
