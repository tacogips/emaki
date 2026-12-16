#+build darwin
package main

import "core:fmt"
import "core:math"
import pb "../../../../vendor/gekko/pixel_buffer"

// Independent top-down BGRA reference. Never normalize against the clipped box.
Reference :: struct {
	bytes: []u8,
	size: [2]int,
	pitch: int,
}

inside :: proc(rect: pb.Pixel_Rect, x, y: int) -> bool {
	dx, dy := i128(x)-i128(rect.x), i128(y)-i128(rect.y)
	return 0 <= dx && dx < i128(rect.width) && 0 <= dy && dy < i128(rect.height)
}

sample_region :: proc(src: Reference, layer: pb.Region, x, y: int) -> [4]f64 {
	d := layer.destination
	u := (f64(x)-f64(d.x)+0.5)/f64(d.width)
	v := (f64(y)-f64(d.y)+0.5)/f64(d.height)
	// Invert each clockwise turn before undoing the source reflection.
	for _ in 0 ..< int(layer.orientation)%4 {u, v = v, 1-u}
	if int(layer.orientation) >= 4 {u = 1-u}
	sx, sy := u*f64(src.size.x)-0.5, v*f64(src.size.y)-0.5
	ix, iy := int(math.floor(sx)), int(math.floor(sy))
	fx, fy := sx-f64(ix), sy-f64(iy)
	value: [4]f64
	for j in 0 ..< 2 {
		for i in 0 ..< 2 {
			col := clamp(ix+i, 0, src.size.x-1)
			row := clamp(iy+j, 0, src.size.y-1)
			weight := (fx if i == 1 else 1-fx)*(fy if j == 1 else 1-fy)
			for ch in 0 ..< 4 {
				value[ch] += weight*f64(src.bytes[row*src.pitch+4*col+ch])
			}
		}
	}
	return value
}

// A center maps to a center iff its doubled coordinate in source texels
// is an odd integer. Reflection preserves this test. A quarter turn swaps
// the extents. Use wide products even when the signed destination is huge.
center_axis :: proc(pixel: int, origin, extent: i64, texels: int) -> bool {
	n := (2*(i128(pixel)-i128(origin))+1)*i128(texels)
	return n % (2*i128(extent)) == i128(extent)
}

texel_center :: proc(src: Reference, layer: pb.Region, x,y: int) -> bool {
	d := layer.destination
	w,h := src.size.x,src.size.y
	if int(layer.orientation)%2 == 1 {w,h = h,w}
	return center_axis(x,d.x,d.width,w) && center_axis(y,d.y,d.height,h)
}

verify_region :: proc(src: Reference, bg, actual: []u8, layers: []pb.Region, route: string) {
	check(len(actual) == len(bg) && len(bg) == CANVAS.x*CANVAS.y*4, "canvas length")
	for y in 0 ..< CANVAS.y {
		for x in 0 ..< CANVAS.x {
			offset := 4*(y*CANVAS.x+x)
			pixel: [4]u8
			copy(pixel[:], bg[offset:][:4])
			tolerance := 0
			for layer in layers {
				if !inside(layer.destination,x,y) || !inside(layer.clip,x,y) {continue}
				s := sample_region(src,layer,x,y)
				alpha := s[3]/255
				for ch in 0 ..< 4 {
					component := s[3] if ch == 3 else s[ch]*alpha
					pixel[ch] = u8(clamp(math.round(component+f64(pixel[ch])*(1-alpha)), 0, 255))
				}
				if texel_center(src,layer,x,y) && math.round(s[3]) == 255 {
					// An opaque center completely replaces any previous layer.
					tolerance = 0
				} else {
					tolerance += 2
				}
			}
			for value, ch in pixel {
				if abs(int(value)-int(actual[offset+ch])) > tolerance {
					fmt.eprintfln("route=%s size=%v src=%v layers=%v x=%d y=%d channel=%d expected=%d actual=%d",
					              route, CANVAS, src.size, layers, x, y, ch, value, actual[offset+ch])
					check(false, "region pixels")
				}
			}
		}
	}
}
