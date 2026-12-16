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
