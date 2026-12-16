#+build darwin
package main

// Synthetic producer only. The playback adapter never sees these declarations.
import "base:intrinsics"
import CF "core:sys/darwin/CoreFoundation"
import mp "../../media_playback"

foreign import cv "system:CoreVideo.framework"
foreign import cf "system:CoreFoundation.framework"
@(default_calling_convention = "c")
foreign cv {
	CVPixelBufferCreate :: proc(a: rawptr, w, h: uint, format: u32, props: rawptr, out: ^rawptr) -> i32 ---
	CVPixelBufferGetBaseAddress :: proc(buf: rawptr) -> rawptr ---
	CVPixelBufferGetBytesPerRow :: proc(buf: rawptr) -> uint ---
	CVPixelBufferGetDataSize :: proc(buf: rawptr) -> uint ---
	CVPixelBufferLockBaseAddress :: proc(buf: rawptr, flags: u64) -> i32 ---
	CVPixelBufferUnlockBaseAddress :: proc(buf: rawptr, flags: u64) -> i32 ---
	kCVPixelBufferIOSurfacePropertiesKey: rawptr
	kCVPixelBufferMetalCompatibilityKey: rawptr
}
@(default_calling_convention = "c")
foreign cf {
	CFRelease :: proc(obj: rawptr) ---
	CFDictionaryCreate :: proc(a: rawptr, keys, values: ^rawptr, count: int, kc, vc: rawptr) -> rawptr ---
	kCFBooleanTrue: rawptr
}

Producer :: struct {
	direct: bool,
	translucent: bool,
	made, released: int,
}

Token :: struct {
	p: ^Producer,
	buf: rawptr,
	pixels: [16]u8,
}

release :: proc(ctx: rawptr) {
	token := (^Token)(ctx)
	if token.buf != nil {CFRelease(token.buf)}
	intrinsics.atomic_add(&token.p.released, 1)
	free(token)
}

probe :: proc(ctx: rawptr, path: string, out: mp.Output, c: ^mp.Cancel) -> (mp.Info, mp.Error) {
	return {w = 2, h = 2, rate = 10, duration_ms = 100}, .None
}

Stream :: struct { p: ^Producer, emitted: bool }

open :: proc(ctx: rawptr, path: string, info: mp.Info, start: u64, c: ^mp.Cancel) -> (mp.Stream, mp.Error) {
	stream := new(Stream)
	stream.p = (^Producer)(ctx)
	return {ctx = stream, next = next, close = close}, .None
}

close :: proc(ctx: rawptr) {
	free((^Stream)(ctx))
}

next :: proc(ctx: rawptr, c: ^mp.Cancel) -> mp.Item {
	stream := (^Stream)(ctx)
	if stream.emitted {return {kind = .EOF}}
	stream.emitted = true
	t := new(Token)
	t.p = stream.p
	num := intrinsics.atomic_add(&t.p.made, 1) + 1
	f := mp.Frame{w = 2, h = 2, stride = 8, token = t, release = release, backing_serial = u64(num), emission_id = u64(num)}
	if !t.p.direct {
		t.pixels = {19, 44, 123, 255, 22, 0, 47, 255, 171, 81, 9, 255, 0, 63, 88, 255}
		if t.p.translucent {t.pixels[3], t.pixels[7], t.pixels[11] = 0, 96, 192}
		f.bytes = t.pixels[:]
		f.reason = .Requested
		return {kind = .Frame, frame = f}
	}
	empty := CFDictionaryCreate(nil, nil, nil, 0, &CF.kTypeDictionaryKeyCallBacks, &CF.kTypeDictionaryValueCallBacks)
	defer CFRelease(empty)
	keys := [2]rawptr{kCVPixelBufferIOSurfacePropertiesKey, kCVPixelBufferMetalCompatibilityKey}
	values := [2]rawptr{empty, kCFBooleanTrue}
	props := CFDictionaryCreate(nil, &keys[0], &values[0], 2, &CF.kTypeDictionaryKeyCallBacks, &CF.kTypeDictionaryValueCallBacks)
	defer CFRelease(props)
	check(CVPixelBufferCreate(nil, 2, 2, 0x42475241, props, &t.buf) == 0, "surface")
	check(CVPixelBufferLockBaseAddress(t.buf, 0) == 0, "fixture lock")
	f.stride = int(CVPixelBufferGetBytesPerRow(t.buf))
	f.size_bytes = u64(CVPixelBufferGetDataSize(t.buf))
	data := ([^]u8)(CVPixelBufferGetBaseAddress(t.buf))
	for y in 0 ..< 2 {
		copy(data[y*f.stride:][:8], expected[y*8:][:8])
	}
	check(CVPixelBufferUnlockBaseAddress(t.buf, 0) == 0, "fixture unlock")
	f.kind = .Native
	f.native = {mp.Native_Handle(t.buf), .Shared_BGRA8, .Opaque, f.size_bytes, true}
	return {kind = .Frame, frame = f}
}
