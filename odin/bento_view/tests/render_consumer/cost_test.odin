#+build darwin
#+test
package render_consumer

import "base:runtime"
import "core:fmt"
import "core:slice"
import "core:testing"
import "core:time"
import bv "../.."
import bi "../../interaction"
import gt "../../../../vendor/gekko/gputest"
import NS "core:sys/darwin/Foundation"

Counter :: struct {
	inner: runtime.Allocator,
	calls: int,
}

count_calls :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, align: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
	c := (^Counter)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		c.calls += 1
	}
	return c.inner.procedure(c.inner.data, mode, size, align, old, old_size, loc)
}

// Time only CPU preparation and encoding. Submission and retirement are outside
// both intervals. Each frame uses the same texture and a fresh command buffer.
@(test)
test_warm_view_cost :: proc(t: ^testing.T) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	f: Fixture
	if !fixture_init(t, &f) { return }
	defer fixture_destroy(&f)
	v: bi.View
	if bi.view_init(&v, bi.Config{max_panels = 400}, context.allocator) != .Ok {
		testing.fail_now(t, "view init")
	}
	defer bi.view_destroy(&v)
	bv.painter_attach(&f.p, &v)
	defer bv.painter_detach(&v)
	items := [1]bi.Item{{kind = .Spinner, id = 1, label = "Working", min_height = 28}}
	tools := [1]bi.Item{{kind = .Icon_Button, id = 1, icon = .Search}}
	panels: [400]bi.Panel
	for &panel, i in panels {
		panel = {id = u64(i+1), title = "Busy", height = 120, items = items[:]}
	}
	pw, ph :: 320, 240
	target := bv.Target{logical = {pw, ph}, pixels = {pw, ph}}
	color: gt.Color
	if gt.make_color(&f.r, &color, target.pixels, .Private) != .Ok {testing.fail_now(t, "target")}
	defer {
		if gt.release_color(&color) != .Ok {testing.fail_now(t, "color release")}
	}
	name, info := gt.device_name(&f.r)
	if info != .Ok {testing.fail_now(t, "device name")}
	defer delete(name)
	clear := clear_color(BACKDROP_DARK)
	key := bi.Key{scope = .Toolbar, role = .Icon_Button, local = 1}
	N :: 1000
	WARM :: 16
	instances, spans: [2]u64
	prev_visible: u64
	// The counting wrappers must never wrap themselves: capture the real allocators once
	// and restore them after every measured loop.
	saved_alloc, saved_temp := context.allocator, context.temp_allocator
	defer {
		context.allocator = saved_alloc
		context.temp_allocator = saved_temp
	}
	for count in ([2]int{8, 400}) {
		if bi.view_load(&v, bi.Content{panels = panels[:count], toolbar = tools[:]}).status != .Ok ||
		   bi.view_resize(&v, bi.View_Metrics{width = pw, height = ph, scale = 1, margin = 16, min_column_width = 240, column_gap = 8, row_gap = 8}).status != .Ok {
			testing.fail_now(t, "view setup")
		}
		rect, found := bi.view_slot_rect(&v, key)
		if !found { testing.fail_now(t, "toolbar icon") }
		prepare, encode: [N]f64
		root := Counter{inner = saved_alloc}
		temp := Counter{inner = saved_temp}
		before: bv.Painter_Stats
		calls: u64
		for i in -WARM ..< N {
			if i == 0 {
				before = bv.painter_stats(&f.p)
				calls = bv.painter_heap(&f.p).calls
				root.calls, temp.calls = 0, 0
			}
			frame := NS.AutoreleasePool.alloc()->init()
			defer frame->drain()
			work: gt.Command
			if gt.begin(&f.r, &work, &color, target.pixels) != .Ok {testing.fail_now(t, "begin")}
			cmd := gt.handle(&work)
			pass, st := gt.pass(&work, .Clear)
			if st != .Ok {testing.fail_now(t, "pass")}
			if cmd == nil { testing.fail_now(t, "command buffer") }
			context.allocator = runtime.Allocator{count_calls, &root}
			context.temp_allocator = runtime.Allocator{count_calls, &temp}
			hover := i % 2 == 0
			bi.view_route(&v, bi.Pointer_Event{kind = hover ? .Move : .Leave, x = f64(rect.x + rect.w/2), y = f64(rect.y + rect.h/2)})
			if bi.view_set_phase(&v, f32(i + WARM) / 60) != .Ok { testing.fail_now(t, "phase") }
			snap, valid := bi.view_snapshot(&v)
			if !valid || (snap.hover == key) != hover { testing.fail_now(t, "hover") }
			start := time.tick_now()
			tok, status := bv.painter_prepare(&f.p, bv.Scene_Input{view = &v}, target)
			mid := time.tick_now()
			if status != .Ok { testing.fail_now(t, "prepare") }
			encoded := bv.painter_encode_pass(&f.p, tok, cmd, pass, clear, 1)
			end := time.tick_now()
			if encoded != .Ok { testing.fail_now(t, "encode") }
			if gt.commit(&work) != .Ok {testing.fail_now(t, "commit")}
			good := gt.wait(&work) == .Ok
			retired := bv.painter_complete(&f.p, tok, good)
			if gt.close(&work) != .Ok || retired != .Ok || !good {
				testing.fail_now(t, "completion")
			}
			if i >= 0 {
				stats := bv.painter_stats(&f.p)
				state := i % 2
				if count == 8 && i < 2 {
					instances[state], spans[state] = stats.instances, stats.spans
				}
				if stats.instances != instances[state] || stats.spans != spans[state] {
					testing.fail_now(t, "offscreen content changed visible work")
				}
				prepare[i] = f64(time.tick_diff(start, mid))/1000
				encode[i] = f64(time.tick_diff(mid, end))/1000
			}
		}
		context.allocator = saved_alloc
		context.temp_allocator = saved_temp
		after := bv.painter_stats(&f.p)
		heap := bv.painter_heap(&f.p).calls - calls
		slice.sort(prepare[:])
		slice.sort(encode[:])
		visible := after.visible_cards - before.visible_cards
		fmt.printfln(
			"Bento %s %v n=%d panels=%d visible/frame=%d instances=%d spans=%d CPU us p50/p95 prepare=%.2f/%.2f encode=%.2f/%.2f",
			name, ODIN_OPTIMIZATION_MODE, N, count, visible/N, after.instances, after.spans,
			prepare[N/2], prepare[N*95/100-1], encode[N/2], encode[N*95/100-1],
		)
		fmt.printfln(
			"warm totals draws(inst/text)=%d/%d uploads/bytes=%d/%d buffers=%d growth=%d sprites(miss/evict)=%d/%d nativeMeasures=%d allocations(context/temp/painter)=%d/%d/%d",
			after.inst_draws-before.inst_draws, after.text_draws-before.text_draws,
			after.buffer_uploads-before.buffer_uploads, after.uploaded_bytes-before.uploaded_bytes,
			after.buffer_creations-before.buffer_creations, after.growth_events-before.growth_events,
			after.sprite_misses-before.sprite_misses, after.sprite_evictions-before.sprite_evictions,
			after.native_measures-before.native_measures, root.calls, temp.calls, heap,
		)
		testing.expect(t, after.encodes-before.encodes == N && after.rebuilds-before.rebuilds == N)
		testing.expect(t, root.calls == 0 && temp.calls == 0 && heap == 0)
		testing.expect(t, after.buffer_creations == before.buffer_creations && after.growth_events == before.growth_events)
		testing.expect(t, after.sprite_misses == before.sprite_misses && after.sprite_evictions == before.sprite_evictions && after.native_measures == before.native_measures)
		testing.expect(t, visible > 0 && after.instances > 0 && after.inst_draws > before.inst_draws && after.text_draws > before.text_draws)
		if prev_visible > 0 {
			testing.expect_value(t, visible, prev_visible)
		}
		prev_visible = visible
	}
}
