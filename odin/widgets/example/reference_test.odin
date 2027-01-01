#+build darwin
#+test
package main

import "core:math"
import "core:fmt"
import "core:testing"
import w "emaki:widgets"
import paint "emaki:widgets/paint"
import decor "emaki:decor"
import gt "emaki:gekko/gputest"
import text "emaki:gekko/text"

// The oracle sees the input row, never the widget boxes, upload data or draws.
// Work in device pixels so the rounded edge fades across exactly one pixel.
Reference :: struct {
	left, top, right, bottom, radius: f64,
	cut: f64,
	pen_x, pen_y: int,
	ink: text.Bitmap,
	fill: decor.Rgba,
}

Fault :: enum { None, Shift, Palette, Absent, Unclipped }

compare_image :: proc(data: []byte, ref: ^Reference, fault: Fault) -> (bad, ink, fractional: int) {
	fill := ref.fill
	if fault == .Palette { fill = {0,1,0,1} }
	bm := &ref.ink
	for y in 0..<80 {
		for x in 0..<256 {
			px, py := f64(x)+0.5, f64(y)+0.5
			expected: [3]f64
			if px >= ref.left && px < ref.right && py >= ref.top && py < ref.bottom &&
			   (fault == .Unclipped || px < ref.cut) {
				// Distance to the closest point on the inset rectangle.
				dx := max(0.0, ref.left+ref.radius-px, px-ref.right+ref.radius)
				dy := max(0.0, ref.top+ref.radius-py, py-ref.bottom+ref.radius)
				coverage := clamp(ref.radius+0.5-math.sqrt(dx*dx+dy*dy), 0.0, 1.0)
				if coverage > 0 && coverage < 1 { fractional += 1 }
				for c in 0..<3 {
					expected[c] = 255 * coverage * f64(fill[3]) * f64(fill[2-c])
				}
				col := x-ref.pen_x-bm.left
				row := y-ref.pen_y-bm.top-int(fault == .Shift)
				if fault != .Absent && col >= 0 && col < bm.width && row >= 0 && row < bm.height {
					i := row*bm.stride+4*col
					alpha := f64(bm.pixels[i+3])/255
					if alpha > 0.05 { ink += 1 }
					for c in 0..<3 {
						expected[c] = f64(bm.pixels[i+c]) + (1-alpha)*expected[c]
					}
				}
			}
			i := 4*(256*y+x)
			if data[i+3] != 255 { bad += 1 }
			for c in 0..<3 {
				if abs(f64(data[i+c])-expected[c]) > 2.0 { bad += 1 }
			}
		}
	}
	return
}

@(test)
independent_widget_pixels :: proc(t: ^testing.T) {
	f: gt.Fixture
	if !testing.expect_value(t, gt.init(&f), gt.Status.Ok) { return }
	defer testing.expect_value(t, gt.destroy(&f), gt.Status.Ok)
	v: paint.View
	if !testing.expect_value(t, paint.init(&v, gt.renderer(&f), context.allocator), w.Error.None) { return }
	defer {
		_, err := paint.close(&v)
		testing.expect_value(t, err, w.Error.None)
	}
	pal: decor.Palette
	if !testing.expect_value(t, decor.palette_init_default(&pal), decor.Error.None) { return }
	defer decor.palette_destroy(&pal)
	for custom in 0..=1 {
		if custom == 1 {
			pal.status_bg = {0.75,0.25,0.125,0.8}
			pal.selection = {0.375,0.125,0.875,0.75}
			pal.active_line = {0.5,0.875,0.25,0.9}
			pal.text = {1,0.875,0.75,1}
		}
		for scale in 1..=2 {
			q := f64(scale)
			negative := false
			for label, n in ([?]string{"日本語","e\u0301g","office","אבג"," jg ","j","", "   ", "MMMM", "WWW", "jj"}) {
				line: text.Line
				if !testing.expect(t, text.line_init(&line,label,"",16,context.allocator) == .None) { return }
				defer text.line_destroy(&line)
				m := text.line_metrics(&line)
				width := 16 + math.ceil(64*m.advance)/64
				height := 8 + math.ceil(64*m.height)/64
				x := -15.0 if n == 9 else 5.25
				y := 4.25
				cut := x+16.25 if n == 8 else 256/q
				selected := n == 1 || n == 2
				disabled := n == 2 || n == 3
				items := [1]w.Item{w.toggle_button(7,label,9,selected)}
				items[0].disabled = disabled
				clip := w.Rect{0,0,cut,80/q}
				rows := [?]w.Row{w.toolbar({x,y},clip,items[:]), w.toolbar({0,0},clip,nil)}
				_, err := paint.update(&v,{256/q,80/q},scale,rows[:],&pal,"",16)
				if !testing.expect_value(t, err, w.Error.None) { return }
				ref := Reference{
					left=x*q, top=y*q, right=(x+width)*q, bottom=(y+height)*q, radius=4*q, cut=cut*q,
					pen_x=int(math.ceil(x*q-0.5)) + 8*scale,
				}
				base := decor.Rgba{0.075,0.095,0.135,1}
				hover := decor.Rgba{0.10,0.125,0.17,0.65}
				ink := decor.Rgba{216.0/255,222.0/255,233.0/255,1}
				if selected { base = {0.218,0.4,0.582,0.55} }
				if custom == 1 {
					base = {0.75,0.25,0.125,0.8}
					if selected { base = {0.375,0.125,0.875,0.75} }
					hover = {0.5,0.875,0.25,0.9}
					ink = {1,0.875,0.75,1}
				}
				if disabled { base[3] *= 0.5; ink[3] *= 0.5 }
				ref.fill = base
				if !testing.expect(t, text.rasterize(&ref.ink,&line,ink,{q,q},context.allocator) == .None) { return }
				defer text.bitmap_destroy(&ref.ink)
				// Reference the visible ink and capital rows independently of controls.place.
				capital: text.Line
				if !testing.expect_value(t, text.line_init(&capital,"H","",16), text.Error.None) do return
				defer text.line_destroy(&capital)
				h_bitmap: text.Bitmap
				if !testing.expect_value(t, text.rasterize(&h_bitmap,&capital,{1,1,1,1},{q,q}), text.Error.None) do return
				defer text.bitmap_destroy(&h_bitmap)
				cap := 0
				for row in 0 ..< h_bitmap.height {
					for col in 0 ..< h_bitmap.width {
						if h_bitmap.pixels[row*h_bitmap.stride + 4*col + 3] >= 64 {
							cap = max(cap, -h_bitmap.top-row)
						}
					}
				}
				first := 0
				for row in 0 ..< ref.ink.height {
					for col in 0 ..< ref.ink.width {
						if f32(ref.ink.pixels[row*ref.ink.stride + 4*col + 3]) >= 64*ink[3] {
							first = min(first, ref.ink.left+col)
						}
					}
				}
				ref.pen_x -= first
				top_px := int(math.ceil(y*q-0.5))
				bottom_px := int(math.ceil((y+height)*q-0.5))
				ref.pen_y = top_px + int(math.floor(f64(bottom_px-top_px-cap)/2)) + cap
				negative = negative || ref.ink.left < 0
				visible := label != "" && label != "   "
				testing.expectf(t, paint.last_update_work(&v).atlas_uploads == u64(!text.bitmap_empty(&ref.ink)), "label %d uploads %d", n, paint.last_update_work(&v).atlas_uploads)
				data := capture(&f,&v,1,u64(!text.bitmap_empty(&ref.ink)))
				defer delete(data)
				bad, count, aa := compare_image(data,&ref,.None)
				testing.expectf(t, bad == 0 && (count > 0) == visible && aa > 0,
					"label %d scale %d custom %d bad %d ink %d aa %d", n,scale,custom,bad,count,aa)
				if n == 8 {
					for fault in ([?]Fault{.Shift,.Palette,.Absent,.Unclipped}) {
						delta, _, _ := compare_image(data,&ref,fault)
						testing.expectf(t, delta > 0, "undetected reference fault %v", fault)
					}
				}
				if n == 1 {
					pressed := hover
					for k in 0..<3 { pressed[k] *= 0.8 }
					events := [?]w.Event{{.Move,{10,10}},{.Down,{10,10}},{.Move,{100,10}},
						{.Move,{10,10}},{.Up,{10,10}},{.Leave,{}}}
					for fill, i in ([?]decor.Rgba{hover,pressed,base,pressed,hover,base}) {
						_, status := paint.event(&v, events[i])
						testing.expect_value(t, status, w.Error.None)
						ref.fill = fill
						updated := capture(&f,&v,1,1)
						defer delete(updated)
						delta, _, _ := compare_image(updated,&ref,.None)
						testing.expectf(t, delta == 0, "event %d bad %d", i, delta)
					}
				}
			}
			testing.expect(t, negative)
		}
	}
	// At 2x the shared edge is exactly on a pixel center. Only the
	// right row may shade that pixel even though both clips span the view.
	pal.status_bg, pal.selection = {1,0,0,1}, {0,1,0,1}
	for scale in 1..=2 {
		q := f64(scale)
		items := [?]w.Item{w.button(7,"",9), w.toggle_button(8,"",10,true)}
		clip := w.Rect{0,0,256/q,80/q}
		rows := [?]w.Row{w.toolbar({5.25,4.25},clip,items[:1]), w.toolbar({21.25,4.25},clip,items[1:])}
		_, err := paint.update(&v,{256/q,80/q},scale,rows[:],&pal,"",16)
		if !testing.expect_value(t, err, w.Error.None) { return }
		data := capture(&f,&v,2,0)
		defer delete(data)
		for x in (21*scale-1)..=(21*scale+1) {
			i := 4*(256*10*scale+x)
			distance := f64(x)+0.5-21.25*q
			coverage := min(1.0, abs(distance)+0.5)
			channel := 2 if distance < 0 else 1
			testing.expect(t, data[i+3-channel] == 0 && abs(f64(data[i+channel])-255*coverage) <= 2)
		}
	}
	fmt.println("widget reference: 1x 2x BGRA, glyphs, gestures, cuts and four negative controls")
}
