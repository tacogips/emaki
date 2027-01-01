#+build darwin
#+test
package emaki_diagram_window

import "core:testing"
import NS "core:sys/darwin/Foundation"
import events "../../vendor/gekko/tests/command_keys/events"
import window "../../vendor/gekko/window"

@(test)
quit_without_menu :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	h := open_or_fail(t, SMOKE_FIXTURE)
	if h == nil {return}
	defer host_free(h)
	// lifetime: the test owns the close counter, backend and window through key delivery.
	closes := 0
	backend := window.Backend{
		data = &closes,
		modal_busy = proc(_: ^window.Backend, _: ^window.Window) -> bool {return false},
		close_now = proc(b: ^window.Backend, _: ^window.Window) {(^int)(b.data)^ += 1},
	}
	w := window.Window{b = &backend, ctx = context, user = h, phase = .Live, callbacks = true,
		hooks = {close_request = diagram_recovery_close_request}}
	ev := events.Answers{type = events.DOWN, flags = events.COMMAND, code = 12, plain = NS.AT("た"), command = NS.AT("q")}
	event := events.event(&ev)
	defer events.dispose(event)
	testing.expect(t, host_key(&w, h, {kind = .Down, key_code = 12, modifiers = {.Command}, event = auto_cast event}))
	testing.expect_value(t, closes, 1)
}
