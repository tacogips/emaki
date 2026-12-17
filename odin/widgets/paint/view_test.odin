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
