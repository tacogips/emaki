#+test
package emaki_workspace_decision

import "core:testing"

@(test)
sweep_waits_for_the_armed_deadline :: proc(t: ^testing.T) {
	tk := Wake_Ticket{10, 1, 1}
	w := Wake{ticket = tk, armed = true}
	testing.expect(t, !wake_sweep(&w, tk, true, 9, false), "claimed before the deadline")
	testing.expect(t, w == Wake{ticket = tk, armed = true}, "an early poll changed the wake")
	testing.expect(t, wake_sweep(&w, tk, true, 10, false), "missed an equal deadline")
	testing.expect(t, w == Wake{}, "consumed wake stayed armed")
	testing.expect(t, !wake_sweep(&w, tk, true, 99, false), "consumed wake delivered twice")
	w = Wake{ticket = tk, armed = true}
	testing.expect(t, wake_sweep(&w, tk, true, 11, false), "missed a past deadline")
}

@(test)
sweep_latches_busy_work_until_idle :: proc(t: ^testing.T) {
	tk := Wake_Ticket{10, 1, 1}
	w := Wake{ticket = tk, armed = true}
	testing.expect(t, !wake_sweep(&w, tk, true, 12, true) && w.due, "busy due work not latched")
	testing.expect(t, !wake_sweep(&w, tk, true, 12, true) && w.due, "busy poll lost the latch")
	testing.expect(t, wake_sweep(&w, tk, true, 12, false), "latched work did not run when idle")
	testing.expect(t, !wake_sweep(&w, tk, true, 13, false), "latched work ran twice")
}

@(test)
sweep_rejects_stale_cancelled_and_stopped :: proc(t: ^testing.T) {
	tk := Wake_Ticket{10, 1, 1}
	for current in ([?]Wake_Ticket{{11, 1, 1}, {10, 2, 1}, {10, 1, 2}}) {
		w := Wake{ticket = tk, armed = true}
		testing.expect(t, !wake_sweep(&w, current, true, 50, false) && w == Wake{}, "stale ticket delivered")
	}
	w := Wake{ticket = tk, armed = true}
	testing.expect(t, !wake_sweep(&w, tk, false, 50, false) && w == Wake{}, "stopped session delivered")
	w = Wake{}
	testing.expect(t, !wake_sweep(&w, tk, true, 50, false), "cancelled wake delivered")
	w = Wake{ticket = tk, armed = true, due = true}
	testing.expect(t, !wake_sweep(&w, Wake_Ticket{10, 1, 9}, true, 0, false) && w == Wake{}, "replaced wake kept old latch")
}

@(test)
inert_accepts_only_a_fully_quiet_observation :: proc(t: ^testing.T) {
	quiet := Inert_Sample{accessory = true}
	testing.expect(t, inert_ok(quiet))
	bad := [?]Inert_Sample{
		{}, {accessory = true, active = true}, {accessory = true, running = true},
		{accessory = true, key_window = true}, {accessory = true, main_window = true},
		{accessory = true, visible = true}, {accessory = true, app_key = true},
		{accessory = true, listed = true}, {accessory = true, forbidden = 1},
	}
	for s, i in bad {testing.expectf(t, !inert_ok(s), "unsafe sample %d accepted", i)}
}

@(test)
inert_log_latches_and_requires_coverage :: proc(t: ^testing.T) {
	quiet := Inert_Sample{accessory = true}
	l: Inert_Log
	testing.expect(t, !inert_accepts(l, {.Init}), "an empty log satisfied coverage")
	_ = inert_record(&l, .Init, quiet)
	_ = inert_record(&l, .Close, quiet)
	testing.expect(t, inert_accepts(l, {.Init, .Close}))
	testing.expect(t, !inert_accepts(l, {.Init, .Service, .Close}), "missing service phase accepted")
	testing.expect(t, !inert_record(&l, .Draw, Inert_Sample{accessory = true, visible = true}))
	_ = inert_record(&l, .Close, quiet)
	testing.expect(t, !inert_accepts(l, {.Init}), "a later quiet sample cleared a violation")
}
