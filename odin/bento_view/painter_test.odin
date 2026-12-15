#+build darwin
#+test
package bento_view

// In-package painter tests over a real Metal renderer (no window): allocation-failure
// sweeps, the instance bound, warm-frame heap churn, offscreen culling and a measured
// prepare cost. Timings are printed from real runs and never asserted.

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:testing"
import "core:time"
import gm "../../vendor/gekko/metal"
import bi "interaction"

Sweep_Alloc :: struct {
	inner:   runtime.Allocator,
	calls:   int,
	fail_at: int,
}

sweep_alloc_proc :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
	s := (^Sweep_Alloc)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		s.calls += 1
		if s.fail_at != 0 && s.calls == s.fail_at {
			return nil, .Out_Of_Memory
		}
	}
	return s.inner.procedure(s.inner.data, mode, size, alignment, old_memory, old_size, loc)
}

test_renderer :: proc(t: ^testing.T, r: ^gm.Renderer) -> bool {
	err := gm.renderer_init(r)
	if !testing.expectf(t, err == "", "no Metal device or renderer_init failed: %s", err) {
		delete(err)
		return false
	}
	return true
}

test_scene :: proc(items: []Standalone, rev: u64) -> Scene_Input {
	return Scene_Input{standalone = items, content_rev = rev}
}

TEST_TARGET :: Target {
	logical = {240, 120},
	pixels  = {240, 120},
}

@(test)
test_painter_init_fails_closed_at_every_allocation :: proc(t: ^testing.T) {
	r: gm.Renderer
	if !test_renderer(t, &r) {
		return
	}
	defer gm.renderer_destroy(&r)
	completed := false
	for n in 1 ..= 600 {
		s := Sweep_Alloc {
			inner   = context.allocator,
			fail_at = n,
		}
		a := runtime.Allocator {
			procedure = sweep_alloc_proc,
			data      = &s,
		}
		p: Painter
		st := painter_init(&p, &r, a, default_painter_config())
		if st == .Ok {
			_ = painter_close(&p, true)
			_ = painter_destroy(&p)
			completed = true
			break
		}
		testing.expectf(t, !p.ready, "failed init %d left a ready painter", n)
	}
	testing.expect(t, completed, "the sweep must reach a successful init")
}

@(test)
test_prepare_fails_closed_at_every_heap_call :: proc(t: ^testing.T) {
	r: gm.Renderer
	if !test_renderer(t, &r) {
		return
	}
	defer gm.renderer_destroy(&r)
	items := [2]Standalone{{kind = .Icon_Button, rect = {20, 20, 28, 28}, icon = .Search}, {kind = .Icon_Label_Button, rect = {60, 20, 90, 28}, icon = .Refresh, label = "Refresh"}}
	completed := false
	failures := 0
	// A fresh Painter per ordinal: no grown capacity from an earlier attempt can bypass the
	// n-th allocation of a cold prepare.
	for n in 1 ..= 400 {
		p: Painter
		if !testing.expect_value(t, painter_init(&p, &r, context.allocator, default_painter_config()), Status.Ok) {
			return
		}
		p.heap.fail_at = u64(n)
		tok, st := painter_prepare(&p, test_scene(items[:], u64(n)), TEST_TARGET)
		p.heap.fail_at = 0
		if st == .Ok {
			testing.expect_value(t, painter_discard(&p, tok), Status.Ok)
			completed = true
		} else {
			failures += 1
			testing.expectf(t, painter_idle(&p), "a failed prepare %d stranded the frame (status %v)", n, st)
			// The same painter recovers on retry.
			tok2, st2 := painter_prepare(&p, test_scene(items[:], u64(n) + 1000), TEST_TARGET)
			testing.expect_value(t, st2, Status.Ok)
			if st2 == .Ok {
				testing.expect_value(t, painter_discard(&p, tok2), Status.Ok)
			}
		}
		testing.expect_value(t, painter_close(&p, true), Status.Ok)
		testing.expect_value(t, painter_destroy(&p), Status.Ok)
		if completed {
			break
		}
	}
	testing.expect(t, completed, "the sweep must reach a successful prepare")
	testing.expect(t, failures > 0, "the sweep must exercise failing prepares")
}

@(test)
test_instance_limit_fails_closed_and_recovers :: proc(t: ^testing.T) {
	r: gm.Renderer
	if !test_renderer(t, &r) {
		return
	}
	defer gm.renderer_destroy(&r)
	cfg := default_painter_config()
	cfg.max_instances = 1
	p: Painter
	if !testing.expect_value(t, painter_init(&p, &r, context.allocator, cfg), Status.Ok) {
		return
	}
	defer {
		_ = painter_close(&p, true)
		_ = painter_destroy(&p)
	}
	items := [1]Standalone{{kind = .Icon_Button, rect = {20, 20, 28, 28}, icon = .Search}}
	_, st := painter_prepare(&p, test_scene(items[:], 1), TEST_TARGET)
	testing.expect_value(t, st, Status.Limit)
	testing.expect(t, painter_idle(&p))
	// An empty scene still fits and the painter keeps working.
	tok, st2 := painter_prepare(&p, test_scene(nil, 2), TEST_TARGET)
	testing.expect_value(t, st2, Status.Ok)
	testing.expect_value(t, painter_discard(&p, tok), Status.Ok)
}

@(test)
test_warm_rebuilds_make_no_heap_calls_and_report_cost :: proc(t: ^testing.T) {
	r: gm.Renderer
	if !test_renderer(t, &r) {
		return
	}
	defer gm.renderer_destroy(&r)
	p: Painter
	if !testing.expect_value(t, painter_init(&p, &r, context.allocator, default_painter_config()), Status.Ok) {
		return
	}
	defer {
		_ = painter_close(&p, true)
		_ = painter_destroy(&p)
	}
	items := [3]Standalone {
		{kind = .Icon_Button, rect = {20, 20, 28, 28}, icon = .Search},
		{kind = .Icon_Label_Button, rect = {60, 20, 90, 28}, icon = .Refresh, label = "Refresh"},
		{kind = .Spinner, rect = {20, 60, 120, 28}, label = "Working"},
	}
	// Warm both alternating states so every cache, array and sprite exists.
	for i in 0 ..< 8 {
		items[0].selected = i % 2 == 0
		items[2].phase = f32(i % 2)
		tok, st := painter_prepare(&p, test_scene(items[:], u64(i + 1)), TEST_TARGET)
		if !testing.expect_value(t, st, Status.Ok) {
			return
		}
		_ = painter_discard(&p, tok)
	}
	calls := painter_heap(&p).calls
	creations := painter_stats(&p).buffer_creations
	N :: 1000
	rebuild_ns: [N]f64
	reuse_ns: [N]f64
	rev := u64(100)
	for i in 0 ..< N {
		items[0].selected = i % 2 == 0
		items[2].phase = f32(i % 2)
		rev += 1
		t0 := time.tick_now()
		tok, st := painter_prepare(&p, test_scene(items[:], rev), TEST_TARGET)
		rebuild_ns[i] = f64(time.tick_diff(t0, time.tick_now()))
		if !testing.expect_value(t, st, Status.Ok) {
			return
		}
		_ = painter_discard(&p, tok)
		t1 := time.tick_now()
		tok, st = painter_prepare(&p, test_scene(items[:], rev), TEST_TARGET)
		reuse_ns[i] = f64(time.tick_diff(t1, time.tick_now()))
		if !testing.expect_value(t, st, Status.Ok) {
			return
		}
		_ = painter_discard(&p, tok)
	}
	testing.expect_value(t, painter_heap(&p).calls, calls)
	testing.expect_value(t, painter_stats(&p).buffer_creations, creations)
	slice.sort(rebuild_ns[:])
	slice.sort(reuse_ns[:])
	fmt.printfln(
		"bento painter prepare, %d samples, standalone 3 controls (cpu, o:%v): rebuild median %.1f us p95 %.1f us; reuse median %.1f us p95 %.1f us",
		N,
		ODIN_OPTIMIZATION_MODE,
		rebuild_ns[N / 2] / 1000,
		rebuild_ns[N * 95 / 100] / 1000,
		reuse_ns[N / 2] / 1000,
		reuse_ns[N * 95 / 100] / 1000,
	)
}

visible_instances_with_panels :: proc(t: ^testing.T, p: ^Painter, count: int) -> (instances, skipped: u64, ok: bool) {
	v: bi.View
	if bi.view_init(&v, bi.Config{max_panels = 400}, context.allocator) != .Ok {
		testing.fail_now(t, "view_init")
	}
	defer bi.view_destroy(&v)
	painter_attach(p, &v)
	defer painter_detach(&v)
	panels := make([]bi.Panel, count, context.temp_allocator)
	items := [1]bi.Item{{kind = .Pill, id = 1, label = "x"}}
	for i in 0 ..< count {
		panels[i] = bi.Panel {
			id     = u64(i + 1),
			height = 100,
			title  = "Card",
			items  = items[:],
		}
	}
	if r := bi.view_load(&v, bi.Content{panels = panels}); !testing.expect_value(t, r.status, bi.Status.Ok) {
		return
	}
	m := bi.View_Metrics {
		width            = 152,
		height           = 300,
		scale            = 1,
		margin           = 16,
		min_column_width = 100,
		column_gap       = 8,
		row_gap          = 8,
	}
	if r := bi.view_resize(&v, m); !testing.expect_value(t, r.status, bi.Status.Ok) {
		return
	}
	before := painter_stats(p)
	tok, st := painter_prepare(p, Scene_Input{view = &v, content_rev = u64(count)}, Target{logical = {152, 300}, pixels = {152, 300}})
	if !testing.expect_value(t, st, Status.Ok) {
		return
	}
	_ = painter_discard(p, tok)
	after := painter_stats(p)
	return after.instances, after.skipped_cards - before.skipped_cards, true
}

@(test)
test_offscreen_cards_add_no_instances :: proc(t: ^testing.T) {
	r: gm.Renderer
	if !test_renderer(t, &r) {
		return
	}
	defer gm.renderer_destroy(&r)
	p: Painter
	if !testing.expect_value(t, painter_init(&p, &r, context.allocator, default_painter_config()), Status.Ok) {
		return
	}
	defer {
		_ = painter_close(&p, true)
		_ = painter_destroy(&p)
	}
	few, few_skipped, ok1 := visible_instances_with_panels(t, &p, 10)
	many, many_skipped, ok2 := visible_instances_with_panels(t, &p, 300)
	if !ok1 || !ok2 {
		return
	}
	testing.expect(t, few > 0)
	testing.expect_value(t, many, few)
	testing.expect(t, many_skipped > few_skipped)
}
