#+build darwin
package emaki_sprite_cache

// The CoreText and Metal backend over Gekko's text package: shape one line with the default
// font at the exact size, rasterize at the requested color and both scales, upload one sprite.
// Gekko keeps the primitives; this file only sequences them, checks the arithmetic and maps
// failures to a stage.

import "base:runtime"
import measure "../controls/measure"
import gtext "../../vendor/gekko/text"

// Caller-owned context bound to a Backend. It must outlive the cache and keep its address.
// The painter may be set up later than init: make requires a non-nil ready painter.
Native :: struct {
	painter:   ^gtext.Painter,
	allocator: runtime.Allocator, // passed to line_init and rasterize; context.allocator when unset
	caps:      measure.Caps,
	stage:     Failure, // stage of the last make, reset on every call
	failures:  [Failure]u64, // refusals by stage
	uploads:   u64, // successful uploads of a non-nil texture, even if rolled back later
}

native_backend :: proc(n: ^Native) -> Backend {
	return Backend{user = n, make = native_make, destroy = native_destroy, failure = native_failure, emphasize = native_emphasize}
}

native_failure :: proc(user: rawptr) -> Failure {
	return (^Native)(user).stage
}

native_destroy :: proc(user: rawptr, sprite: ^gtext.Sprite) {
	gtext.sprite_destroy(sprite)
}

@(private)
native_fail :: proc(n: ^Native, err: gtext.Error, stage: Failure) -> (Made, bool) {
	n.stage = .Allocation if err == .Allocation else stage
	n.failures[n.stage] += 1
	return {}, false
}

native_make :: proc(user: rawptr, text: string, size: f64, rgba: [4]f32, scale: [2]f64) -> (m: Made, ok: bool) {
	return native_render(user, text, size, rgba, scale, {})
}

// Bold and oblique ink over the advances of the plain line.
native_emphasize :: proc(user: rawptr, text: string, size: f64, rgba: [4]f32, scale: [2]f64, flags: gtext.Emphasis_Flags) -> (m: Made, ok: bool) {
	return native_render(user, text, size, rgba, scale, flags)
}

@(private)
native_render :: proc(user: rawptr, text: string, size: f64, rgba: [4]f32, scale: [2]f64, flags: gtext.Emphasis_Flags) -> (m: Made, ok: bool) {
	n := (^Native)(user)
	n.stage = .None
	if n.painter == nil || !n.painter.ready {
		return native_fail(n, .Not_Ready, .Upload)
	}
	allocator := n.allocator
	if allocator.procedure == nil {
		allocator = context.allocator
	}
	line: gtext.Line
	if err := gtext.line_init(&line, text, "", size, allocator); err != .None {
		return native_fail(n, err, .Shape)
	}
	defer gtext.line_destroy(&line)
	bm: gtext.Bitmap
	err: gtext.Error
	if flags == {} {
		err = gtext.rasterize(&bm, &line, rgba, scale, allocator)
	} else {
		run := [1]gtext.Emphasis_Run{{from = 0, to = len(text), rgba = rgba, flags = flags}}
		err = gtext.rasterize_emphasized(&bm, &line, rgba, run[:1 if len(text) > 0 else 0], scale, allocator)
	}
	if err != .None {
		return native_fail(n, err, .Raster)
	}
	defer gtext.bitmap_destroy(&bm)
	bytes, valid := checked_pixel_bytes(bm.width, bm.height, bm.stride, len(bm.pixels))
	if !valid {
		return native_fail(n, .Too_Large, .Raster)
	}
	cap, cap_err := measure.caps_get(&n.caps, "", size, scale, allocator = allocator)
	if cap_err != .None {
		return native_fail(n, cap_err, .Raster)
	}
	sprite: gtext.Sprite
	if upload_err := gtext.upload(&sprite, n.painter, &bm); upload_err != .None {
		return native_fail(n, upload_err, .Upload)
	}
	if sprite.texture != nil {
		n.uploads += 1
	}
	met := measure.of_bitmap(gtext.line_metrics(&line), &bm, cap, rgba[3])
	return Made{sprite = sprite, bytes = bytes, ascent = met.ascent, descent = met.descent, advance = met.advance, cap = met.cap, ink = met.ink}, true
}
