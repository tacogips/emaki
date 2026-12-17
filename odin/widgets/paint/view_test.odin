#+build darwin
#+test
package paint

import "core:testing"
import widgets ".."

@(test)
zero_handle_lifecycle :: proc(t: ^testing.T) {
	v: View
	testing.expect_value(t, init(nil, nil, context.allocator), widgets.Error.Not_Initialized)
	testing.expect_value(t, init(&v, nil, {}), widgets.Error.Invalid_Allocator)
	testing.expect_value(t, init(&v, nil, context.allocator), widgets.Error.Invalid_Renderer)
	testing.expect_value(t, inspect(&v), widgets.Snapshot{})
	_, err := event(&v, {})
	testing.expect_value(t, err, widgets.Error.Not_Initialized)
	result, close_err := close(&v)
	testing.expect_value(t, close_err, widgets.Error.None)
	testing.expect_value(t, result.changed, false)
	testing.expect_value(t, v.closed, false)
}

@(test)
close_retains_published_generation :: proc(t: ^testing.T) {
	// Construct a device-free owner to exercise the View/State ownership seam.
	d, alloc_err := new(View_Data, context.allocator)
	if !testing.expect_value(t, alloc_err, nil) { return }
	d.allocator = context.allocator
	if !testing.expect_value(t, widgets.init(&d.state, context.allocator), widgets.Error.None) {
		free(d, context.allocator)
		return
	}
	if !testing.expect_value(t, widgets.stage(&d.state, {10, 10}, 1, nil, nil), widgets.Error.None) {
		_, _ = widgets.close(&d.state)
		free(d, context.allocator)
		return
	}
	_, err := widgets.publish(&d.state)
	testing.expect_value(t, err, widgets.Error.None)
	v := View{impl = d}
	result, close_err := close(&v)
	testing.expect_value(t, close_err, widgets.Error.None)
	testing.expect_value(t, result.generation, u64(1))
	testing.expect_value(t, inspect(&v).generation, u64(1))
	again, _ := close(&v)
	testing.expect_value(t, again.generation, u64(1))
	closed := inspect(&v)
	testing.expect_value(t, closed.closed, true)
	testing.expect_value(t, closed.generation, u64(1))
	after_event, event_err := event(&v, {})
	testing.expect_value(t, event_err, widgets.Error.Closed)
	testing.expect_value(t, after_event.generation, u64(1))
	testing.expect_value(t, init(&v, nil, context.allocator), widgets.Error.Closed)
	testing.expect_value(t, box_count(&v), 0)
	_, found := box(&v, 0)
	testing.expect_value(t, found, false)
}
