#+build darwin
#+test
package metalview

import "core:testing"
import gm "../../vendor/gekko/gpu"

hook_probe :: proc(user: rawptr, enc: ^gm.Encoder, target: ^gm.Target, logical: [2]f64, pixels: [2]int) -> bool {
 v := (^View)(user)
 assert(v.in_pass_hook)
 assert(set_pass_hook(v, hook_probe, user) == .Bad_Input)
 assert(clear_pass_hook(v) == .Bad_Input)
 assert(prepare(v, {}) == .Bad_Input)
 _, err := encode(v, nil, nil, nil)
 assert(err == .Bad_Input)
 destroy(v)
 assert(v.ready)
 return false
}

@(test)
test_pass_hook_state :: proc(t: ^testing.T) {
 testing.expect_value(t, set_pass_hook(nil, hook_probe, nil), .Not_Ready)
 v := View{ready = true}
 testing.expect_value(t, clear_pass_hook(&v), .Bad_Input)
 testing.expect_value(t, set_pass_hook(&v, nil, nil), .Bad_Input)
 testing.expect_value(t, set_pass_hook(&v, hook_probe, &v), .None)
 testing.expect_value(t, set_pass_hook(&v, hook_probe, &v), .Bad_Input)
 testing.expect(t, !invoke_pass_hook(&v, nil, nil))
 testing.expect(t, !v.in_pass_hook)
 testing.expect_value(t, clear_pass_hook(&v), .None)
 testing.expect(t, v.pass_hook == nil && v.pass_hook_user == nil)
}
