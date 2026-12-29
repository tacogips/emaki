#+test
#+build darwin
package main

import "core:testing"
import NS "core:sys/darwin/Foundation"
import cn "emaki:composer/native"
import host "emaki:workspace_host"
import sh "emaki:stream_history"
import window "../../../vendor/gekko/window"

@(test)
stream_vim_keeps_the_draft :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	p: Stream_Probe
	defer echo_destroy(&p.echo)
	s, ok := stream_stage(t, &p, 1)
	if !ok {return}
	defer stage_close(t, s)
	b := s.ws.boxes[STREAM_PANE]
	a := &b.stream.adapter
	stream_type_hi(t, s)
	history_reply(t, s, STREAM_PANE, "alpha beta")
	stage_refresh(t, s)
	point := history_point(t, b, {})
	history_gesture(s, point, point, 1)
	// This is the same character gate that client_key uses before host_key.
	if !testing.expect(t, host.stream_wants_chars(b)) {return}
	stream_press(t, s, window.KEY_SLASH, "/")
	stream_press(t, s, window.KEY_B, "b")
	stream_press(t, s, window.KEY_RETURN, "\r")
	testing.expect_value(t, a.history.head, sh.Pos{0, 6})
	testing.expect_value(t, stream_draft(b), "hi")
	input := [2]f64{b.body.x + 30, b.body.y + b.body.h * 0.75}
	if !testing.expect(t, cn.embedded_input_hit(a, input.x, input.y)) {return}
	history_gesture(s, input, input, 2)
	testing.expect(t, !a.history.active)
	stream_press(t, s, window.KEY_X, "x")
	draft := stream_draft(b)
	testing.expect(t, draft == "xhi" || draft == "hxi" || draft == "hix")
}
