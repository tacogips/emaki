#+build darwin
#+test
package rich_editor

import "core:fmt"
import "core:strings"
import "core:testing"
import rl "../rich_layout"

@(test)
resize_without_wrap_lays_out_nothing :: proc(t: ^testing.T) {
	for count in ([2]int{400, 5000}) {
		body, err := strings.builder_make()
		if !testing.expect(t, err == nil) {return}
		defer strings.builder_destroy(&body)
		for i in 0 ..< count {
			fmt.sbprintf(&body, "%04d The quick brown fox jumps over the lazy dog. 日本語の行です。\n", i)
		}
		for wrap in ([2]bool{false, true}) {
			if wrap && count > 400 {continue}
			p: Panel
			style, ok := test_style(t)
			if !ok {return}
			style.wrap = wrap
			if !testing.expect_value(t, init_source(&p, strings.to_string(body), style), Error.None) {return}
			defer testing.expect_value(t, destroy(&p), Error.None)
			vp := test_viewport(1, true, 900, 100)
			vp.metrics = test_metrics(1, 900, 300)
			if !testing.expect_value(t, configure(&p, vp, style).err, Error.None) ||
			   !testing.expect_value(t, layout(&p), Error.None) {return}
			before := rl.workspace_cache_stats(&p.work)
			lines := p.work.audit_lines
			for step in 1 ..= 20 {
				vp.bounds.width = 900 - f64(step * 20)
				vp.clip = vp.bounds
				if !testing.expect_value(t, configure(&p, vp, style).err, Error.None) ||
				   !testing.expect_value(t, layout(&p), Error.None) {return}
			}
			after := rl.workspace_cache_stats(&p.work)
			testing.expect_value(t, after.shape_misses, before.shape_misses)
			if !wrap {
				testing.expect_value(t, after.layout_misses, before.layout_misses)
				testing.expect_value(t, p.work.audit_lines, lines)
			}
		}
	}
}

@(test)
budget_follows_the_text :: proc(t: ^testing.T) {
	for c in ([7]struct{bytes: int, budget: u64}{
		{-1, 2097152}, {0, 2097152}, {5461, 2097152}, {5462, 2097408},
		{174762, 67108608}, {174763, 67108864}, {max(int), 67108864},
	}) {
		testing.expect_value(t, rl.source_budget(c.bytes), c.budget)
	}
	style, ok := test_style(t)
	if !ok {return}
	p: Panel
	if !testing.expect_value(t, init_source(&p, "", style), Error.None) {return}
	defer testing.expect_value(t, destroy(&p), Error.None)
	vp := test_viewport(1)
	if !testing.expect_value(t, configure(&p, vp, style).err, Error.None) {return}
	buf: [6000]u8
	for &c in buf {c = 'x'}
	testing.expect_value(t, dispatch(&p, {kind = .Insert, text = string(buf[:])}).err, Error.None)
	testing.expect_value(t, layout(&p), Error.None)
	testing.expect_value(t, rl.workspace_cache_stats(&p.work).budget, u64(6000 * 384))
	testing.expect_value(t, dispatch(&p, key("a", {.Command})).err, Error.None)
	testing.expect_value(t, dispatch(&p, key("backspace")).err, Error.None)
	testing.expect_value(t, layout(&p), Error.None)
	testing.expect_value(t, rl.workspace_cache_stats(&p.work).budget, u64(6000 * 384))
}

@(test)
a_disabled_source_cache_stays_disabled :: proc(t: ^testing.T) {
	w: rl.Workspace
	if !testing.expect_value(t, rl.workspace_init_with_cache(&w, context.allocator, context.allocator, 0), rl.Error.None) {return}
	defer rl.workspace_destroy(&w)
	rl.workspace_raise_budget(&w, rl.source_budget(100000))
	testing.expect_value(t, rl.workspace_cache_stats(&w).budget, u64(0))
}
