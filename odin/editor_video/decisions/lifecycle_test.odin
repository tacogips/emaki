#+test
package editor_video_decisions

import "core:testing"

@(test)
slot_lifecycle :: proc(t: ^testing.T) {
	s, ok := slot_transition(.Free, .Admit, false)
	testing.expect(t, ok && s == .Starting)
	s, ok = slot_transition(s, .Setup_Ok, false)
	testing.expect(t, ok && s == .Live)
	s, ok = slot_transition(s, .Unavailable, false)
	testing.expect(t, ok && s == .Failed)
	s, ok = slot_transition(s, .Retry, true)
	testing.expect(t, !ok && s == .Failed)
	s, ok = slot_transition(s, .Retry, false)
	testing.expect(t, ok && s == .Draining)
	s, ok = slot_transition(s, .Drained, true)
	testing.expect(t, !ok && s == .Draining)
	s, ok = slot_transition(s, .Drained, false)
	testing.expect(t, ok && s == .Free)
	_, ok = slot_transition(.Starting, .Revoke, false)
	testing.expect(t, !ok)
	_, ok = slot_transition(.Draining, .Admit, false)
	testing.expect(t, !ok)
	_, ok = slot_transition(.Live, .Retry, false)
	testing.expect(t, !ok)
}
