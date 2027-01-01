#+build darwin
#+test
package rich_paint

import "core:fmt"
import "core:mem"
import "core:math"
import "core:slice"
import "core:testing"
import "core:time"
import rl "../rich_layout"
import gpu "../../vendor/gekko/gpu"

FAR_BACKGROUNDS_BENCH :: #config(FAR_BACKGROUNDS_BENCH, false)

@(test)
far_backgrounds_cost :: proc(t: ^testing.T) {
	when !FAR_BACKGROUNDS_BENCH {return}
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(t, &rig)
	logical := [2]f64{80, 60}
	backgrounds: [4000]rl.Background
	red := Color{1, 0, 0, 1}
	green := Color{0, 1, 0, 1}
	for &bg, i in backgrounds {
		bg = {{1, f32(i), 16, 1}, red}
		if i >= 12 {bg.rect.y += 60}
	}
	view := synthetic_view({0, 0, 80, 60}, nil, backgrounds[:])
	params := default_params(view, logical)
	swaps := [1]Color_Swap{{red, green}}
	params.meta.swaps = swaps[:]
	full, short := [200]f64{}, [200]f64{}
	for i in 0 ..< len(full) {
		for j in 0 ..< 2 {
			which := (i + j) % 2
			view.backgrounds = backgrounds[:] if which == 0 else backgrounds[:12]
			of, ok := open_frame(t, &rig, logical, 2)
			if !ok {return}
			defer close_frame(&rig, of)
			start := time.tick_now()
			_, err := prepare_panel(&rig.painter, of.frame, view, &params)
			ns := time.duration_nanoseconds(time.tick_since(start))
			if !testing.expect_value(t, err, Error.None) {return}
			if which == 0 {full[i] = f64(ns)} else {short[i] = f64(ns)}
		}
	}
	slice.sort(full[:])
	slice.sort(short[:])
	full_ns := (full[99] + full[100]) / 2
	short_ns := (short[99] + short[100]) / 2
	fmt.printfln("4000 backgrounds: %.0f ns; 12 backgrounds: %.0f ns; difference: %.0f ns",
		full_ns, short_ns, full_ns - short_ns)
}

@(test)
far_backgrounds_preserve_draw_data_and_refusals :: proc(t: ^testing.T) {
	rig: Rig
	if !rig_init(t, &rig) {return}
	defer rig_destroy(t, &rig)
	logical := [2]f64{80, 60}
	red, green := Color{1, 0, 0, 1}, Color{0, 1, 0, 1}
	bg := [4]rl.Background{{{1, 2, 14, 9}, red}, {{1, 61, 14, 9}, red},
		{{2, 3, 16, 12}, green}, {{81, 2, 14, 9}, green}}
	view := synthetic_view({0, 0, 80, 60}, nil, bg[:2])
	params := default_params(view, logical)
	swap := [1]Color_Swap{{red, green}}
	params.meta.swaps = swap[:]
	params.meta.under = bg[2:]
	full, full_ok := open_frame(t, &rig, logical, 2)
	if !full_ok {return}
	defer close_frame(&rig, full)
	if _, err := prepare_panel(&rig.painter, full.frame, view, &params); !testing.expect_value(t, err, Error.None) {return}

	view.backgrounds = bg[:1]
	params.meta.under = bg[2:3]
	short, short_ok := open_frame(t, &rig, logical, 2)
	if !short_ok {return}
	defer close_frame(&rig, short)
	if _, err := prepare_panel(&rig.painter, short.frame, view, &params); !testing.expect_value(t, err, Error.None) {return}

	a, b := frame_slabs(&rig, full), frame_slabs(&rig, short)
	testing.expect_value(t, len(a.quads), 2)
	testing.expect_value(t, len(a.spans), 1)
	want := [2]gpu.Quad{{bounds = {1, 2, 14, 9}, clip = {0, 0, 80, 60}, rgba = green},
	                    {bounds = {2, 3, 16, 12}, clip = {0, 0, 80, 60}, rgba = green}}
	testing.expect(t, slice.equal(a.quads[:], want[:]))
	testing.expect(t, slice.equal(mem.slice_to_bytes(a.quads[:]), mem.slice_to_bytes(b.quads[:])))
	testing.expect(t, slice.equal(mem.slice_to_bytes(a.spans[:]), mem.slice_to_bytes(b.spans[:])))

	for under in ([2]bool{false, true}) {
		for bad_rect in ([2]bool{false, true}) {
			bad := [1]rl.Background{{{0, 60, 1, 1}, red}}
			if bad_rect {bad[0].rect.w = math.inf_f32(1)} else {bad[0].color.a = -1}
			if under {params.meta.under = bad[:]} else {view.backgrounds = bad[:]}
			of, ok := open_frame(t, &rig, logical, 2)
			if !ok {return}
			defer close_frame(&rig, of)
			_, err := prepare_panel(&rig.painter, of.frame, view, &params)
			testing.expect_value(t, err, Error.Bad_Input)
			view.backgrounds = nil
			params.meta.under = nil
		}
	}
}
