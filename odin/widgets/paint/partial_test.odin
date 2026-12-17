#+build darwin
#+test
package paint

import "core:testing"
import widgets ".."
import gt "../../gekko/gputest"

when #config(WIDGETS_TEST_HOOKS, false) {
	@(test)
	partial_native_initialization :: proc(t: ^testing.T) {
		f: gt.Fixture
		if !testing.expect_value(t,gt.init(&f),gt.Status.Ok) {return}
		defer testing.expect_value(t,gt.destroy(&f),gt.Status.Ok)
		defer {test_failpoint, acquired, released = 0,0,0}
		for ordinal in 1..=3 {
			test_failpoint, acquired, released = ordinal,0,0
			v: View
			err := init(&v,gt.renderer(&f),context.allocator)
			testing.expect_value(t,err,widgets.Error.GPU)
			testing.expect(t,v == {} && acquired == ordinal-1 && released == acquired)
			test_failpoint = 0
			if !testing.expect_value(t,init(&v,gt.renderer(&f),context.allocator),widgets.Error.None) {return}
			testing.expect_value(t,acquired,ordinal+2)
			_, close_err := close(&v)
			testing.expect_value(t,close_err,widgets.Error.None)
			testing.expect_value(t,released,acquired)
			_, close_err = close(&v)
			testing.expect(t,close_err == .None && released == acquired)
		}
	}
} else {
	// Inline tests compile this package without hooks as an external dependency.
	@(private)
	unused_hook_test_imports :: proc(_: ^testing.T) {
		_ = widgets.Error.None
		_ = gt.Status.Ok
	}
}
