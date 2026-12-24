#+build darwin
#+test
package document_host_native

// The selected outline: one point wide on all four edges, inside the clip, nothing inside or
// outside. Probes and colours are written out here.

import "core:testing"
import gpu "../../../vendor/gekko/gpu"
import gt "../../../vendor/gekko/gputest"
import NS "core:sys/darwin/Foundation"

@(test)
selected_outline_covers_all_four_edges :: proc(t: ^testing.T) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	fixture: gt.Fixture
	if !testing.expect_value(t, gt.init(&fixture), gt.Status.Ok) {
		return
	}
	defer testing.expect_value(t, gt.destroy(&fixture), gt.Status.Ok)
	Case :: struct {
		clip: gpu.Rect,
		on:   []([2]int),
		off:  []([2]int),
	}
	cases := [2]Case {
		// Rows 5 and 14, columns 4 and 23; corners belong to the outline too.
		{{4, 5, 20, 10}, {{4, 5}, {23, 5}, {4, 14}, {23, 14}, {12, 5}, {12, 14}, {4, 9}, {23, 9}}, {{5, 6}, {22, 13}, {12, 9}, {3, 9}, {24, 9}, {12, 4}, {12, 15}}},
		// Too small to have an inside: filled.
		{{4, 5, 1, 10}, {{4, 5}, {4, 9}, {4, 14}}, {{3, 9}, {5, 9}, {4, 4}, {4, 15}}},
	}
	for c in cases {
		color: gt.Color
		k: gt.Command
		if !testing.expect_value(t, gt.make_color(&fixture, &color, {32, 24}, .Private), gt.Status.Ok) {
			return
		}
		defer testing.expect_value(t, gt.release_color(&color), gt.Status.Ok)
		if !testing.expect_value(t, gt.begin(&fixture, &k, &color, {32, 24}), gt.Status.Ok) {
			return
		}
		pass, _ := gt.pass(&k, .Clear)
		enc := gpu.begin_clear(gt.renderer(&fixture), gt.handle(&k), pass, {32, 24}, {1, 1, 1, 1})
		request := Block_Request{renderer = gt.renderer(&fixture), encoder = enc, selected = true}
		request.media.clip, request.media.logical, request.media.pixels = c.clip, {32, 24}, {32, 24}
		testing.expect(t, emit_selected_outline(&request))
		gpu.end_overlay(enc)
		img, st := gt.finish_image(&k, {32, 24}, context.temp_allocator)
		if !testing.expect_value(t, st, gt.Status.Ok) {
			return
		}
		for p in c.on {
			got := gt.pixel(img, p.x, p.y)
			testing.expectf(t, got.r == 0, "%v %v: outline missing, %v", c.clip, p, got)
		}
		for p in c.off {
			got := gt.pixel(img, p.x, p.y)
			testing.expectf(t, got.r == 255, "%v %v: painted, %v", c.clip, p, got)
		}
	}
}
