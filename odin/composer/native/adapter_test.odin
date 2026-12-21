#+build darwin
#+test
package composer_native

import "core:testing"
import composer ".."

Submit_Probe :: struct {
 calls: int,
 id: u64,
 text_ok: bool,
 reentry_rejected: bool,
 adapter: ^Adapter,
}

probe_submitted :: proc(user: rawptr, event: composer.Submitted) {
 p := (^Submit_Probe)(user)
 p.calls += 1
 p.id = event.id
 // The event text is borrowed from history and must be valid inside the callback.
 p.text_ok = event.text == "hello"
 // The adapter is busy for the whole callback, so re-entry is refused.
 _, _, accepted := submit(p.adapter)
 p.reentry_rejected = !accepted
}

// A bound adapter is simulated without a window: only the controller state matters here.
bound_adapter :: proc(c: ^composer.Controller, probe: ^Submit_Probe) -> Adapter {
 a := Adapter{controller = c, on_submitted = probe_submitted, user = probe, allocator = context.allocator}
 a.dirty_ids = make([dynamic]u64)
 probe.adapter = nil
 return a
}

@(test)
attach_rejects_missing_responder_without_binding :: proc(t: ^testing.T) {
 c: composer.Controller
 testing.expect_value(t, composer.controller_init(&c, composer.config_default()), .None)
 defer composer.controller_destroy(&c)
 a: Adapter
 // A null window or view can never become first responder, so nothing may bind.
 testing.expect(t, !attach(&a, &c, nil, {}, nil, nil))
 testing.expect(t, a.controller == nil && !a.busy)
 testing.expect(t, !native_focused(&a))
 testing.expect(t, !set_focus(&a, true))
 testing.expect(t, !detach(&a))
 testing.expect(t, !composer.controller_focused(&c))
}

@(test)
focus_requires_the_native_first_responder :: proc(t: ^testing.T) {
 c: composer.Controller
 testing.expect_value(t, composer.controller_init(&c, composer.config_default()), .None)
 defer composer.controller_destroy(&c)
 composer.controller_set_focus(&c, true)
 a := Adapter{controller = &c}
 defer delete(a.dirty_ids)
 // Controller focus alone is not enough: the responder chain must name the view.
 testing.expect(t, !native_focused(&a))
 testing.expect(t, !native_shortcut(&a, nil))
}

@(test)
submission_text_lives_through_callback_and_rejects_reentry :: proc(t: ^testing.T) {
 c: composer.Controller
 testing.expect_value(t, composer.controller_init(&c, composer.config_default()), .None)
 defer composer.controller_destroy(&c)
 composer.controller_set_focus(&c, true)
 applied, _ := composer.controller_insert(&c, "hello")
 testing.expect(t, applied)
 probe: Submit_Probe
 a := bound_adapter(&c, &probe)
 defer delete(a.dirty_ids)
 probe.adapter = &a
 result, err, accepted := submit(&a)
 testing.expect(t, accepted && err == .None && result == .Submitted)
 testing.expect_value(t, probe.calls, 1)
 testing.expect(t, probe.text_ok)
 testing.expect(t, probe.reentry_rejected)
 testing.expect(t, !a.busy)
 testing.expect(t, composer.controller_draft(&c) == "")
 ids, all := dirty_entries(&a)
 testing.expect(t, len(ids) == 1 && ids[0] == probe.id && !all)
 testing.expect(t, clear_dirty(&a))
}

@(test)
deferred_submission_does_not_notify :: proc(t: ^testing.T) {
 c: composer.Controller
 testing.expect_value(t, composer.controller_init(&c, composer.config_default()), .None)
 defer composer.controller_destroy(&c)
 applied, _ := composer.controller_insert(&c, "hello")
 testing.expect(t, !applied)
 probe: Submit_Probe
 a := bound_adapter(&c, &probe)
 defer delete(a.dirty_ids)
 probe.adapter = &a
 // Unfocused composer defers; the callback must not run and nothing becomes dirty.
 result, _, accepted := submit(&a)
 testing.expect(t, accepted && result != .Submitted)
 testing.expect_value(t, probe.calls, 0)
 ids, _ := dirty_entries(&a)
 testing.expect(t, len(ids) == 0)
}
