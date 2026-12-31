#+test
#+build darwin
package emaki_workspace_host

// The real Close hook ends an unattended process that had an unsafe reading at Draw. The hook
// exits the process, so a child of this test binary runs it, with no window and no AppKit
// sampling: a fake backend holds the handles and the observation is substituted.

import "base:intrinsics"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import NS "core:sys/darwin/Foundation"
import win "../../vendor/gekko/window"
import strip "../strip"
import sw "../strip_window"
import rh "../recovery_host"

@(private = "file")
CASE_ENV :: "EMAKI_INERT_CLOSE_CASE"
@(private = "file")
ACCEPTED :: "INERT_CLOSE_ACCEPTED"

// Only the child writes these, from its single test.
@(private = "file")
probe_policy: int
@(private = "file")
close_native: win.Native

@(test)
inert_close_exit :: proc(t: ^testing.T) {
	Case :: struct {name: string, code: int}
	// Not os.args[0]: odin test may start the program under another spelling of its name.
	exe, exe_err := os.get_executable_path(context.temp_allocator)
	if !testing.expect_value(t, exe_err, nil) {return}
	for c in ([2]Case{{"reject", INERT_EXIT}, {"accept", 0}}) {
		env, env_err := os.environ(context.temp_allocator)
		if !testing.expect(t, env_err == nil) {return}
		child_env := make([dynamic]string, 0, len(env) + 1, context.temp_allocator)
		for entry in env {
			// A sink descriptor of the parent is not open in the child.
			if strings.has_prefix(entry, CASE_ENV + "=") || strings.has_prefix(entry, INERT_FD_ENV + "=") {continue}
			append(&child_env, entry)
		}
		append(&child_env, fmt.tprintf("%s=%s", CASE_ENV, c.name))
		command := [2]string{exe, "-tests:emaki_workspace_host.inert_close_child"}
		state, out, errs, err := os.process_exec({command = command[:], env = child_env[:]}, context.temp_allocator)
		if !testing.expectf(t, err == nil, "%s: child did not run: %v", c.name, err) {return}
		report := string(errs)
		testing.expectf(t, state.exited && state.exit_code == c.code, "%s: exit %d, want %d\n%s%s", c.name, state.exit_code, c.code, string(out), report)
		if c.name == "accept" {
			testing.expectf(t, strings.contains(report, ACCEPTED) && !strings.contains(report, "WORKSPACE_INERT_VIOLATION"), "accept: %s", report)
			continue
		}
		// Both reports keep the first reading, from Draw, through the quiet Close sample.
		draw, close: bool
		rest := report
		for line in strings.split_lines_iterator(&rest) {
			at := strings.index(line, "WORKSPACE_INERT_VIOLATION phase=")
			if at < 0 || !strings.contains(line, "first=Draw window=present native=present exists=true policy=0 ") {continue}
			draw ||= strings.has_prefix(line[at:], "WORKSPACE_INERT_VIOLATION phase=Draw ")
			close ||= strings.has_prefix(line[at:], "WORKSPACE_INERT_VIOLATION phase=Close ")
		}
		testing.expectf(t, draw && close, "reject: violation lines missing (Draw %v, Close %v)\n%s", draw, close, report)
	}
}

// Does nothing unless inert_close_exit started this process.
@(test)
inert_close_child :: proc(t: ^testing.T) {
	name := os.get_env(CASE_ENV, context.temp_allocator)
	if name == "" {return}
	NS.scoped_autoreleasepool()
	// lifetime: handle stands for both native handles until the process ends. It has no
	// session slot, so the IME binding check reads nothing from it.
	handle := intrinsics.objc_send(^NS.Object, (^NS.Object)(intrinsics.objc_find_class("NSObject")), "new")
	if !testing.expect(t, handle != nil) {return}
	close_native.window, close_native.view = auto_cast handle, auto_cast handle

	f: win.Fake
	win.fake_init(&f)
	defer win.fake_destroy(&f)
	f.b.native = proc(b: ^win.Backend, w: ^win.Window) -> win.Native {return close_native}

	ws: Workspace
	app: sw.App
	specs := [1]Pane_Spec{{kind = .Document, title = "Close", width = strip.proportion(1, 2), doc_text = "text"}}
	if !testing.expect_value(t, init(&ws, {}, specs[:]), Error.None) {return}
	env := sw.Env{text = {make = test_text, destroy = test_drop_text}}
	if !testing.expect_value(t, sw.host_init(&app.host, env, strip_config()), sw.Host_Status.Ok) {return}
	// lifetime: w borrows f, ws and app, which all outlive the close call below.
	w := win.Window{b = &f.b, user = &app, phase = .Draining, stopped = true, depth = 1, close_calls = 1,
	                init_entered = true, reason = .Requested, acquired = win.SLOTS_ALL}
	app.cfg.user, app.win, app.native = &ws, &w, close_native
	app.renderer = w.b.renderer(w.b, &w)
	ws.unattended, ws.init_entered = true, true
	ws.inert.probe = proc(w: ^win.Window, native: win.Native) -> Inert_Observation {
		return inert_observation({exists = true, policy = probe_policy}, w != nil, native.window != nil, 0, {})
	}

	probe_policy = win.UNATTENDED_POLICY_ACCESSORY
	testing.expect(t, observe_inert(&ws, &w, close_native, .Init))
	testing.expect(t, observe_inert(&ws, &w, close_native, .Service))
	probe_policy = 0 if name == "reject" else 2
	testing.expect_value(t, observe_inert(&ws, &w, close_native, .Draw), name != "reject")
	probe_policy = win.UNATTENDED_POLICY_ACCESSORY
	if name == "recovery" {
		root := os.get_env("RAVEN_RUN_DIR", context.temp_allocator)
		rh.guard_open(&ws.recovery.guard, {base = root, below = "timer-check"})
		if !testing.expect(t, rh.guard_start(&ws.recovery.guard, workspace_recovery_tick, &ws)) {return}
		if !testing.expect(t, rh.guard_held(&ws.recovery.guard)) {return}
	}
	// A latched reading ends the process here, before any release.
	workspace_close(&w, &app, close_native, .Requested)
	inert_verdict(&ws, {.Init, .Service, .Draw, .Close})
	testing.expect(t, ws.close_returned)
	testing.expect_value(t, destroy(&ws), Error.None)
	fmt.eprintln(ACCEPTED)
}
