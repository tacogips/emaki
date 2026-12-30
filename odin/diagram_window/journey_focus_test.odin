#+build darwin
#+test
package emaki_diagram_window

import "core:testing"
import window "../../vendor/gekko/window"
import "base:intrinsics"
import NS "core:sys/darwin/Foundation"

// The focus witness is one global, so one test owns it: tests run on several threads.
@(test)
journey_focus_transition_is_latched :: proc(t: ^testing.T) {
 installed := journey_witness_install()
 testing.expect(t, installed)
 if !installed {return}
 center := intrinsics.objc_send(^NS.Object, (^NS.Object)(intrinsics.objc_find_class("NSNotificationCenter")), "defaultCenter")
 names := [2]cstring{"NSApplicationDidBecomeActiveNotification", "NSWindowDidBecomeKeyNotification"}
 for name in names {
  journey_focus_transition = false
  n := intrinsics.objc_send(^NS.Object, (^NS.Object)(intrinsics.objc_find_class("NSString")), "stringWithUTF8String:", name)
  intrinsics.objc_send(nil, center, "postNotificationName:object:", n, (^NS.Object)(nil))
  testing.expect(t, journey_focus_transition)
  // A later notification cannot clear the recorded transition.
  intrinsics.objc_send(nil, center, "postNotificationName:object:", n, (^NS.Object)(nil))
  testing.expect(t, journey_focus_transition)
 }
 journey_witness_remove()
 journey_focus_transition = false
 n := intrinsics.objc_send(^NS.Object, (^NS.Object)(intrinsics.objc_find_class("NSString")), "stringWithUTF8String:", cstring("NSWindowDidBecomeKeyNotification"))
 intrinsics.objc_send(nil, center, "postNotificationName:object:", n, (^NS.Object)(nil))
 testing.expect(t, !journey_focus_transition)
 // No observer is left to write the witness under the verdict cases.
 expect_journey_terminal_verdicts(t)
}

@(private = "file")
expect_journey_terminal_verdicts :: proc(t: ^testing.T) {
 h: Host
 h.journey.phase = .Done
 journey_focus_transition = false
 result := window.Result{reason = .Requested}
 testing.expect(t, journey_verdict(&h, result))
 h.journey.phase = .Initial
 testing.expect(t, !journey_verdict(&h, result))
 h.journey.phase = .Done
 result.failure = .Gpu
 testing.expect(t, !journey_verdict(&h, result))
 result.failure = .None
 result.reason = .Native_Closed
 testing.expect(t, !journey_verdict(&h, result))
 result.reason = .Requested
 h.io_calls = 1
 testing.expect(t, !journey_verdict(&h, result))
 h.io_calls = 0
 h.fs.has_path = true
 testing.expect(t, !journey_verdict(&h, result))
 h.fs.has_path = false
 h.lc.created = 1
 testing.expect(t, !journey_verdict(&h, result))
 h.lc.released = 1
 h.lc.slots[0].state = .Reserved
 testing.expect(t, !journey_verdict(&h, result))
 h.lc.slots[0].state = .Free
 h.frame_errors = 1
 testing.expect(t, !journey_verdict(&h, result))
 h.frame_errors = 0
 journey_focus_transition = true
 testing.expect(t, !journey_verdict(&h, result))
 journey_focus_transition = false
}
