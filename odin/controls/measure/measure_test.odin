#+test
#+build darwin
package emaki_control_measure

import "core:math"
import "core:mem"
import "core:strings"
import "core:testing"
import controls ".."
import text "../../../vendor/gekko/text"
import gpu "../../../vendor/gekko/gpu"
import widgets "../../widgets"

@(test)
label_rests :: proc(t: ^testing.T) {
	for family in ([4]string{"", "Menlo", "Helvetica", "Hiragino Sans"}) {
		for size in ([4]f64{11,12,13,18}) {
			font: text.Font
			if !testing.expect_value(t, text.font_init(&font, family, size), text.Error.None) do return
			defer text.font_destroy(&font)
			for q in 1 ..= 2 {
				f := f64(q)
				scale := [2]f64{f,f}
				h: text.Line
				if !testing.expect_value(t, text.line_init_font(&h, "H", &font), text.Error.None) do return
				defer text.line_destroy(&h)
				h_ink: text.Bitmap
				if !testing.expect_value(t, text.rasterize(&h_ink, &h, {1,1,1,1}, scale), text.Error.None) do return
				defer text.bitmap_destroy(&h_ink)
				_, h_top, _ := reference_ink(&h_ink)
				cap, err := cap_rows(&font, scale)
				if !testing.expect_value(t, err, text.Error.None) do return
				testing.expect_value(t, cap, -h_top)
				for label in ([9]string{"Lasso", "Width +", "1", "‹", "日本語", "j", "W", "Jump to source", ""}) {
					line: text.Line
					if !testing.expect_value(t, text.line_init_font(&line, label, &font), text.Error.None) do return
					defer text.line_destroy(&line)
					bm: text.Bitmap
					if !testing.expect_value(t, text.rasterize(&bm, &line, {1,1,1,1}, scale), text.Error.None) do return
					defer text.bitmap_destroy(&bm)
					m := of_bitmap(text.line_metrics(&line), &bm, cap)
					spec := controls.Spec{pad=8}
					box := controls.Rect{3.125, 7.375, controls.natural_width(m.advance, spec), 28}
					p := controls.place(box, m, spec, scale)
					lo, _, hi := reference_ink(&bm)
					testing.expect_value(t, m.ink, [2]int{lo, hi})
					if lo < hi {
						left := int(p.pen.x*f) + lo - int(math.ceil(box.x*f - 0.5))
						right := int(math.ceil((box.x+box.w)*f - 0.5)) - int(p.pen.x*f) - hi
						overhang := max(hi - lo - int(math.ceil(m.advance*f)), 0)
						testing.expectf(t, abs(left-right) <= 1 && min(left,right) >= 8*q-overhang,
							"%s %v %s at %d: %d %d",family,size,label,q,left,right)
					}
					top := int(math.ceil(box.y*f-0.5))
					bottom := int(math.ceil((box.y+box.h)*f-0.5))
					baseline := int(p.pen.y*f)
					testing.expectf(t, abs(baseline+h_top-top-(bottom-baseline)) <= 1,
						"%s %v %s at %d: baseline %d, H begins %d",family,size,label,q,baseline,h_top)
				}
			}
		}
	}
}

// lifetime: the test owns the bitmap through this scan.
reference_ink :: proc(bm: ^text.Bitmap) -> (left, top, right: int) {
	left, top = bm.width, bm.height
	for y in 0 ..< bm.height {
		for x in 0 ..< bm.width {
			if bm.pixels[y*bm.stride + x*4 + 3] >= 64 {
				left, top, right = min(left,x), min(top,y), max(right,x+1)
			}
		}
	}
	if right <= left do return 0,0,0
	return left+bm.left, top+bm.top, right+bm.left
}

@(test)
shorten_clusters :: proc(t: ^testing.T) {
	font: text.Font
	if !testing.expect_value(t, text.font_init(&font, "", 13), text.Error.None) do return
	defer text.font_destroy(&font)
	buf: [512]u8
	for prefix in ([3]string{"e\u0301", "👨‍👩‍👧‍👦", "日本"}) {
		m, err := text.font_measure(&font, strings.concatenate({prefix,ELLIPSIS},context.temp_allocator))
		if !testing.expect_value(t, err, text.Error.None) do return
		body := strings.concatenate({prefix, " WWWW"},context.temp_allocator)
		got, cut, ok := shorten(buf[:], &font, body, m.advance + 0.01)
		testing.expect(t, cut && ok)
		testing.expect_value(t, got, strings.concatenate({prefix,ELLIPSIS},context.temp_allocator))
		again, again_err := text.font_measure(&font, got)
		testing.expect(t, again_err == .None && again.advance <= m.advance + 0.01)
		_, _, allocated := shorten(buf[:], &font, body, m.advance+0.01, mem.Allocator{procedure = refuse_allocation})
		testing.expect(t, !allocated)
	}
	got, cut, ok := shorten(buf[:], &font, "long", 0)
	testing.expect(t, got == "" && cut && ok)
}

// No memory is admitted, including zero-byte resize requests.
refuse_allocation :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int,
                          old: rawptr, old_size: int, loc := #caller_location) -> ([]u8, mem.Allocator_Error) {
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed: return nil, .Out_Of_Memory
	}
	return nil, .None
}

@(test)
edge_agreement :: proc(t: ^testing.T) {
	for scale in 1 ..= 2 {
		for tick in -256 ..= 4096 {
			x := f64(tick)/64
			width := 64.0
			extent := int(width)*scale
			pixel := clamp(controls.edge(x,f64(scale)),0,extent)
			testing.expect_value(t,gpu.edge_to_pixel(x,width,extent),pixel)
			testing.expect_value(t,widgets.edge_to_pixel(i64(tick),scale,extent),pixel)
		}
	}
}

@(private)
Cap_Refusal :: struct {
	backing: mem.Allocator,
	remaining: int,
	refused: bool,
}

@(private)
cap_refusal :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int,
                    old: rawptr, old_size: int, loc := #caller_location) -> ([]u8, mem.Allocator_Error) {
	// lifetime: caps_allocation_sweep owns the probe through the allocation call.
	probe := (^Cap_Refusal)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		if probe.remaining == 0 {
			probe.refused = true
			return nil, .Out_Of_Memory
		}
		probe.remaining -= 1
	}
	return probe.backing.procedure(probe.backing.data, mode, size, alignment, old, old_size, loc)
}

@(test)
caps_allocation_sweep :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)

	backing := mem.tracking_allocator(&track)
	for countdown in 0 ..< 128 {
		caps: Caps
		probe := Cap_Refusal{backing, countdown, false}
		// lifetime: probe is borrowed by caps_get and never stored in the cache.
		allocator := mem.Allocator{cap_refusal, &probe}
		rows, err := caps_get(&caps, "Menlo", 12, {2, 2}, allocator = allocator)
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)

		if !probe.refused {
			testing.expect(t, countdown > 0 && rows > 0 && err == .None)
			testing.expect_value(t, caps.next, 1)
			return
		}
		testing.expectf(t, rows == 0 && err == .Allocation, "countdown %d: %d, %v", countdown, rows, err)
		testing.expect_value(t, caps, Caps{})
		recovered, retry_err := caps_get(&caps, "Menlo", 12, {2, 2}, allocator = backing)
		testing.expect(t, retry_err == .None && recovered > 0)
		testing.expect_value(t, caps.next, 1)
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
	}
	testing.expect(t, false, "the sweep did not reach an unrefused call")
}
