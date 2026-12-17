#+build darwin
#+test
package rich_editor

import "core:testing"
import rl "../rich_layout"
import rich "../rich"

Observer_Test :: struct { panel: ^Panel, invalidations, layouts: int, reentry: Error, generation: u64 }
observer_invalidated :: proc(user: rawptr, items: []rich.Rich_Element, replaced: bool) {
	o := (^Observer_Test)(user)
	o.invalidations += 1
	o.reentry = destroy(o.panel)
}
observer_layout :: proc(user: rawptr, view: rl.View, items: []rich.Rich_Element, viewport: Viewport, generation: u64) {
	o := (^Observer_Test)(user)
	o.layouts += 1
	o.generation = generation
	o.reentry = destroy(o.panel)
}

@(test)
media_observer_is_guarded_and_tracks_layout :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t, &f, "observer") {return}
	defer fixture_destroy(t, &f)
	o := Observer_Test{panel = &f.p}
	observer := Media_Observer{user = &o, invalidated = observer_invalidated, layout = observer_layout}
	testing.expect_value(t, attach_media_observer(&f.p, observer), .None)
	testing.expect(t, o.layouts == 1 && o.generation == f.p.layout_gen && o.reentry == .Busy)
	testing.expect_value(t, attach_media_observer(&f.p, observer), .Busy)
	testing.expect_value(t, destroy(&f.p), .Busy)
	f.p.busy += 1
	bump(&f.p)
	f.p.busy -= 1
	testing.expect(t, o.invalidations == 1 && o.reentry == .Busy)
	testing.expect_value(t, layout(&f.p), .None)
	testing.expect(t, o.layouts == 2 && o.generation == f.p.layout_gen && o.reentry == .Busy)
	testing.expect_value(t, detach_media_observer(&f.p, nil), .Invalid)
	testing.expect_value(t, detach_media_observer(&f.p, &o), .None)
}

@(private)
test_service_turn :: proc(user: rawptr, can_publish: bool) -> (changed, reconcile: bool, err: Error) {
	o := (^Observer_Test)(user)
	o.reentry = service_media(o.panel, user)
	o.invalidations += 1
	return can_publish, can_publish, .None
}

@(private)
test_needs_turn :: proc(user: rawptr) -> bool {
	o := (^Observer_Test)(user)
	o.reentry = detach_media_observer(o.panel, user)
	return o.invalidations == 0
}

@(test)
media_service_coalesces_damage_and_stops_at_idle :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t, &f, "media") {return}
	defer fixture_destroy(t, &f)
	o := Observer_Test{panel = &f.p}
	observer := Media_Observer{user = &o, invalidated = observer_invalidated, layout = observer_layout,
	                          service = test_service_turn, needs_service = test_needs_turn}
	if !testing.expect_value(t, attach_media_observer(&f.p, observer), .None) {return}
	defer testing.expect_value(t, detach_media_observer(&f.p, &o), .None)
	h := Host{panel = &f.p}
	o.reentry = .None
	testing.expect(t, timer_needed(&h) && o.reentry == .Busy)
	g := f.p.generation
	testing.expect_value(t, service_media(&f.p, nil), .Invalid)
	testing.expect_value(t, service_media(&f.p, &o), .None)
	testing.expect(t, o.reentry == .Busy && o.layouts == 2 && o.invalidations == 1)
	testing.expect(t, !timer_needed(&h) && f.p.generation == g+1 && is_current(&f.p))
	f.p.generation = max(u64)
	testing.expect_value(t, service_media(&f.p, &o), .Overflow)
	testing.expect(t, o.invalidations == 2 && o.layouts == 2 && f.p.generation == max(u64))
}
