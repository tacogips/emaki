#+build darwin
#+test
package metalview

import "core:testing"
import gm "../../vendor/gekko/gpu"
import gt "../../vendor/gekko/gputest"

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

// A hook installed before a real encode runs inside that encode, with the
// live encoder, target and geometry; a hook that reports failure fails the
// encode. This is the path the Vim status bar uses in production
// (host_draw installs status_hook, then encode must invoke it).
@(private = "file")
Real_Hook_Probe :: struct {
	calls:   int,
	enc_ok:  bool,
	tgt_ok:  bool,
	logical: [2]f64,
	pixels:  [2]int,
	ret:     bool,
	in_hook: bool,
	view: ^View,
	clear_err, set_err: Error,
}

@(private = "file")
real_probe :: proc(user: rawptr, enc: ^gm.Encoder, target: ^gm.Target, logical: [2]f64, pixels: [2]int) -> bool {
	p := (^Real_Hook_Probe)(user)
	p.calls += 1
	p.in_hook = p.view.in_pass_hook
	p.clear_err = clear_pass_hook(p.view)
	p.set_err = set_pass_hook(p.view, real_probe, p)
	p.enc_ok = enc != nil
	p.tgt_ok = target != nil
	p.logical = logical
	p.pixels = pixels
	return p.ret
}

@(test)
test_pass_hook_real_encode :: proc(t: ^testing.T) {
	h: Harness
	if !harness_init(t, &h, "hello\nworld\n") {return}
	defer harness_destroy(&h)
	p := params_for(160, 80, 1)
	testing.expect_value(t, prepare(&h.view, p), Error.None)
	color: gt.Color
	if !testing.expect_value(t, gt.make_color(&h.fixture, &color, p.pixels, .Private), gt.Status.Ok) {return}
	defer assert(gt.release_color(&color) == .Ok)

	probe := Real_Hook_Probe{ret = true, view = &h.view}
	testing.expect_value(t, set_pass_hook(&h.view, real_probe, &probe), Error.None)
	tok, err, done := submit_color(t, &h, &color, p.pixels)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, done, "GPU completion")
	frame_complete(&h.view, tok, true)
	testing.expect_value(t, probe.calls, 1)
	testing.expect(t, probe.in_hook && !h.view.in_pass_hook, "hook scope entered and exited")
	testing.expect_value(t, probe.clear_err, Error.Bad_Input)
	testing.expect_value(t, probe.set_err, Error.Bad_Input)
	testing.expect(t, probe.enc_ok && probe.tgt_ok, "hook saw the live encoder and target")
	testing.expect_value(t, probe.logical, p.logical)
	testing.expect_value(t, probe.pixels, p.pixels)
	testing.expect(t, !h.view.in_pass_hook, "hook scope ended with the encode")

	// A failing hook fails this encode (and is still invoked exactly once).
	probe = {ret = false, view = &h.view}
	tok2, err2, done2 := submit_color(t, &h, &color, p.pixels)
	testing.expect_value(t, err2, Error.Encode)
	testing.expect(t, !done2, "a failed encode is not submitted")
	testing.expect_value(t, probe.calls, 1)
	testing.expect(t, probe.in_hook && !h.view.in_pass_hook, "hook scope entered and exited")
	testing.expect_value(t, probe.clear_err, Error.Bad_Input)
	testing.expect_value(t, probe.set_err, Error.Bad_Input)
	frame_complete(&h.view, tok2, false)
	testing.expect_value(t, clear_pass_hook(&h.view), Error.None)
	tok3, err3, done3 := submit_color(t, &h, &color, p.pixels)
	testing.expect_value(t, err3, Error.None)
	testing.expect(t, done3, "encode recovered with the hook removed")
	frame_complete(&h.view, tok3, done3)
	testing.expect_value(t, probe.calls, 1)
}
