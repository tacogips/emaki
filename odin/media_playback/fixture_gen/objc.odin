#+build darwin
package fixture_gen

// Private bindings for the writer. Independent from the decoder package on
// purpose, so the oracle clip is produced by separate code.

import "core:dynlib"

// objc_msgSend is linked from libobjc and _NSConcreteGlobalBlock is looked
// up by name, because both symbols are already declared elsewhere with
// different types and a second declaration is rejected.
foreign import objc_lib {
	"system:objc",
	"system:Foundation.framework",
	"system:AVFoundation.framework",
	"system:CoreMedia.framework",
}
foreign import cv_fw "system:CoreVideo.framework"

CMTime :: struct {
	value:     i64,
	timescale: i32,
	flags:     u32,
	epoch:     i64,
}

CGAffineTransform :: struct {
	a, b, c, d, tx, ty: f64,
}

foreign objc_lib {
	objc_msgSend :: proc "c" (self, op: rawptr, #c_vararg args: ..any) ---
	objc_getClass :: proc "c" (name: cstring) -> rawptr ---
	sel_registerName :: proc "c" (name: cstring) -> rawptr ---
	objc_autoreleasePoolPush :: proc "c" () -> rawptr ---
	objc_autoreleasePoolPop :: proc "c" (pool: rawptr) ---
}

foreign cv_fw {
	CVPixelBufferCreate :: proc "c" (allocator: rawptr, w, h: uintptr, fmt: u32, attrs: rawptr, out: ^rawptr) -> i32 ---
	CVPixelBufferLockBaseAddress :: proc "c" (buf: rawptr, flags: u64) -> i32 ---
	CVPixelBufferUnlockBaseAddress :: proc "c" (buf: rawptr, flags: u64) -> i32 ---
	CVPixelBufferGetBaseAddress :: proc "c" (buf: rawptr) -> rawptr ---
	CVPixelBufferGetBytesPerRow :: proc "c" (buf: rawptr) -> uintptr ---
	CVPixelBufferRelease :: proc "c" (buf: rawptr) ---
	kCVPixelBufferPixelFormatTypeKey: rawptr
}

PIXEL_FORMAT_BGRA :: u32(0x42475241)

@(private)
entry :: proc "contextless" () -> rawptr {
	return cast(rawptr)objc_msgSend
}

@(private)
sel :: proc "contextless" (n: cstring) -> rawptr {
	return sel_registerName(n)
}

@(private)
cls :: proc "contextless" (n: cstring) -> rawptr {
	return objc_getClass(n)
}

@(private)
send :: proc "contextless" (self: rawptr, name: cstring) -> rawptr {
	f := cast(proc "c" (rawptr, rawptr) -> rawptr)entry()
	return f(self, sel(name))
}

@(private)
send_b :: proc "contextless" (self: rawptr, name: cstring) -> bool {
	f := cast(proc "c" (rawptr, rawptr) -> u8)entry()
	return f(self, sel(name)) != 0
}

@(private)
send_i64 :: proc "contextless" (self: rawptr, name: cstring) -> i64 {
	f := cast(proc "c" (rawptr, rawptr) -> i64)entry()
	return f(self, sel(name))
}

@(private)
send1 :: proc "contextless" (self: rawptr, name: cstring, a: rawptr) -> rawptr {
	f := cast(proc "c" (rawptr, rawptr, rawptr) -> rawptr)entry()
	return f(self, sel(name), a)
}

@(private)
send1_b :: proc "contextless" (self: rawptr, name: cstring, a: rawptr) -> bool {
	f := cast(proc "c" (rawptr, rawptr, rawptr) -> u8)entry()
	return f(self, sel(name), a) != 0
}

@(private)
send1_i64 :: proc "contextless" (self: rawptr, name: cstring, a: i64) -> rawptr {
	f := cast(proc "c" (rawptr, rawptr, i64) -> rawptr)entry()
	return f(self, sel(name), a)
}

@(private)
send1_cstr :: proc "contextless" (self: rawptr, name: cstring, a: cstring) -> rawptr {
	f := cast(proc "c" (rawptr, rawptr, cstring) -> rawptr)entry()
	return f(self, sel(name), a)
}

@(private)
send1_time :: proc "contextless" (self: rawptr, name: cstring, t: CMTime) {
	f := cast(proc "c" (rawptr, rawptr, CMTime))entry()
	f(self, sel(name), t)
}

@(private)
send1_xform :: proc "contextless" (self: rawptr, name: cstring, x: CGAffineTransform) {
	f := cast(proc "c" (rawptr, rawptr, CGAffineTransform))entry()
	f(self, sel(name), x)
}

@(private)
send2 :: proc "contextless" (self: rawptr, name: cstring, a, b: rawptr) -> rawptr {
	f := cast(proc "c" (rawptr, rawptr, rawptr, rawptr) -> rawptr)entry()
	return f(self, sel(name), a, b)
}

@(private)
send3 :: proc "contextless" (self: rawptr, name: cstring, a, b, c: rawptr) -> rawptr {
	f := cast(proc "c" (rawptr, rawptr, rawptr, rawptr, rawptr) -> rawptr)entry()
	return f(self, sel(name), a, b, c)
}

// appendPixelBuffer:withPresentationTime: with the CMTime passed by value and a
// Darwin BOOL result.
@(private)
send_append :: proc "contextless" (self: rawptr, name: cstring, buf: rawptr, t: CMTime) -> bool {
	f := cast(proc "c" (rawptr, rawptr, rawptr, CMTime) -> u8)entry()
	return f(self, sel(name), buf, t) != 0
}

@(deferred_out = pool_pop)
@(private)
pool_scope :: proc "contextless" () -> rawptr {
	return objc_autoreleasePoolPush()
}

@(private)
pool_pop :: proc "contextless" (p: rawptr) {
	objc_autoreleasePoolPop(p)
}

@(private)
nsstring :: proc "contextless" (s: cstring) -> rawptr {
	return send1_cstr(cls("NSString"), "stringWithUTF8String:", s)
}

@(private)
nsnumber :: proc "contextless" (v: i64) -> rawptr {
	return send1_i64(cls("NSNumber"), "numberWithLongLong:", v)
}

@(private)
mutable_dict :: proc "contextless" () -> rawptr {
	return send(cls("NSMutableDictionary"), "dictionary")
}

@(private)
dict_set :: proc "contextless" (d, key, value: rawptr) {
	send2(d, "setObject:forKey:", value, key)
}

// A global block literal for finishWritingWithCompletionHandler:. Completion is
// observed by polling the writer status, so the body does nothing.
Block_Desc :: struct {
	reserved: uint,
	size:     uint,
}

Block_Literal :: struct {
	isa:      rawptr,
	flags:    i32,
	reserved: i32,
	invoke:   proc "c" (b: ^Block_Literal),
	desc:     ^Block_Desc,
}

@(private)
finish_desc: Block_Desc
@(private)
finish_block: Block_Literal

@(private)
finish_invoke :: proc "c" (b: ^Block_Literal) {}

@(private)
init_finish_block :: proc() -> bool {
	lib, ok := dynlib.load_library("/usr/lib/libSystem.B.dylib")
	if !ok {
		return false
	}
	isa, found := dynlib.symbol_address(lib, "_NSConcreteGlobalBlock")
	if !found || isa == nil {
		return false
	}
	finish_desc = Block_Desc{0, size_of(Block_Literal)}
	finish_block = Block_Literal {
		isa      = isa,
		flags    = 1 << 28, // BLOCK_IS_GLOBAL
		invoke   = finish_invoke,
		desc     = &finish_desc,
	}
	return true
}
