#+build darwin
package main

// chart_view example. `--smoke` runs the deterministic finite script and exits 0 only if the
// script completed, the window result is ok, closed once, and every submitted frame finished
// with none failed. Exit 1: smoke failed; 2: invalid arguments. Coordinator runs the GUI.

import "core:fmt"
import "core:os"
import window "../../../vendor/gekko/window"

main :: proc() {
	smoke := false
	for arg in os.args[1:] {
		if arg == "--smoke" {
			smoke = true
		} else {
			fmt.eprintfln("unknown argument: %s (usage: chart_view_example [--smoke])", arg)
			os.exit(2)
		}
	}

	app := new(App)
	app.allocator = context.allocator
	app.smoke = smoke
	app.ctx = context

	hooks := window.Hooks {
		init    = host_init,
		resize  = host_resize,
		pointer = host_pointer,
		scroll  = host_scroll,
		key     = host_key,
		focus   = host_focus,
		draw    = host_draw,
		close   = host_close,
	}
	cfg := window.Config {
		title    = WINDOW_TITLE,
		width    = WINDOW_WIDTH,
		height   = WINDOW_HEIGHT,
		activate = !smoke,
	}
	res := window.run(cfg, hooks, app)
	code := 0
	if !window.result_ok(res) || app.failed {
		code = 1
	}
	if smoke {
		s := app.smoke_state
		g := res.gpu
		ok := s.complete && !s.timed_out && app.close_calls == 1 && g.submitted == g.finished && g.submitted > 0 && g.failed == 0
		if !ok {
			code = 1
		}
		fmt.printfln(
			"smoke %s: step=%v frames=%d submitted=%d finished=%d failed=%d closes=%d deferred=%d %s",
			code == 0 ? "ok" : "FAILED",
			s.step,
			app.encoded,
			g.submitted,
			g.finished,
			g.failed,
			app.close_calls,
			app.deferred,
			string(app.diag[:app.diag_len]),
		)
	} else if code != 0 {
		fmt.eprintfln("chart_view example failed: %s", string(app.diag[:app.diag_len]))
	}
	if !app.leaked {
		free(app)
	}
	os.exit(code)
}
