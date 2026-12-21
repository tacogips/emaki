#+build darwin
#+test
package rich_editor

// Unattended driver contracts that need no native window: admission before any
// setup, the scoped synthetic-input grant, and driver ownership on shutdown.

import "core:testing"
import window "../../vendor/gekko/window"
import sp "../silent_policy"

noop_viewport :: proc(user: rawptr, m: window.Metrics, active: bool) -> Viewport {
	return {}
}

reading_noop :: proc(user: rawptr, p: ^Panel, key: Reading_Key) -> Error {
	return .None
}

count_driver :: proc(user: rawptr, w: ^window.Window) {
	(^int)(user)^ += 1
}

@(test)
silent_conflicts_rejected_before_native_setup :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t, &f, "東京です", 1, false) {return}
	defer fixture_destroy(t, &f)
	calls := 0
	driven := Client{viewport = noop_viewport, driver = {&calls, count_driver}}
	plain := Client{viewport = noop_viewport}
	cases := [5]struct{cfg: window.Config, client: Client, read: Reading_Handler} {
		{{unattended = true, activate = true}, driven, nil}, // mixed
		{{unattended = true, activate = true}, plain, nil}, // mixed without a driver
		{{}, driven, nil}, // driver without unattended
		{{unattended = true, nonactivating = true}, driven, nil}, // incompatible Gekko flags
		{{unattended = true}, driven, reading_noop}, // reading handler
	}
	for c, i in cases {
		r, err := run_window(&f.p, c.cfg, c.client, c.read)
		testing.expectf(t, err == .Invalid && r.failure == .Bad_Config, "case %d: %v %v", i, err, r.failure)
		testing.expectf(t, f.p.adapters == 0 && !f.p.grant, "case %d left an adapter pin", i)
	}
	testing.expect_value(t, calls, 0)
}

@(test)
silent_grant_is_scoped_and_not_focus :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t, &f, "東京です", 1, false) {return}
	defer fixture_destroy(t, &f)
	testing.expect(t, !f.p.focused)
	// Outside the grant an unfocused insertion is refused and changes nothing.
	r := dispatch(&f.p, Event{kind = .Insert, text = "X"})
	testing.expect(t, !r.changed)
	testing.expect_value(t, panel_text(&f), "東京です")
	// Inside the grant the same insertion applies, yet the panel is still not focused.
	f.p.grant = true
	r = dispatch(&f.p, Event{kind = .Insert, text = "X"})
	f.p.grant = false
	testing.expect(t, r.changed)
	testing.expect(t, !f.p.focused)
	after := panel_text(&f)
	testing.expect(t, after != "東京です")
	// Once cleared, the next one is refused again and the bytes are unchanged.
	r = dispatch(&f.p, Event{kind = .Insert, text = "Y"})
	testing.expect(t, !r.changed)
	testing.expect_value(t, panel_text(&f), after)
}

@(test)
silent_driver_ownership_ends_on_quiesce :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t, &f, "東京です", 1, false) {return}
	defer fixture_destroy(t, &f)
	calls := 0
	h := Host{panel = &f.p, client = Client{driver = {&calls, count_driver}}}
	h.panel.grant = true
	host_disable_driver(&h, .Quiesce)
	testing.expect(t, h.client.driver.deliver == nil && h.client.driver.user == nil)
	testing.expect(t, !h.panel.grant)
	testing.expect_value(t, h.life.phase, sp.Phase.Quiesced)
	fx, d := host_event(&h, .Deliver, sp.Facts{true, true, true, true, true, true, true, true, true, true, true})
	testing.expect_value(t, fx, sp.Effect.Refused)
	testing.expect_value(t, d, sp.Denial.Terminal)
	testing.expect_value(t, calls, 0)
}
