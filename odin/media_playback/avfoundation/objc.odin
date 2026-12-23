#+build darwin
package avfoundation

// Private Objective-C and C bindings. Every object is a rawptr. Typed message
// sends cast the single objc_msgSend entry point, so no vendor wrapper with an
// empty-struct CVPixelBufferRef or CVImageBufferRef is used. The arm64 C ABI
// returns large structs through the indirect result register and objc_msgSend
// forwards it, so no stret variant is required (Apple Silicon only).

import "base:intrinsics"
import "core:dynlib"
import "core:sync"

// Use the system Objective-C entry point. Typed sends select the message ABI.
@(ignore_duplicates)
foreign import objc_lib {
	"system:objc",
	"system:Foundation.framework",
	"system:AVFoundation.framework",
}
foreign import cm_fw "system:CoreMedia.framework"
foreign import cv_fw "system:CoreVideo.framework"
foreign import cf_fw "system:CoreFoundation.framework"

CMTime :: struct {
	value:     i64,
	timescale: i32,
	flags:     u32,
	epoch:     i64,
}

CMTimeRange :: struct {
	start, duration: CMTime,
}

CGSize :: struct {
	w, h: f64,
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

foreign cf_fw {
	CFRetain :: proc "c" (obj: rawptr) -> rawptr ---
	CFRelease :: proc "c" (obj: rawptr) ---
}

// AppKit imports the vendor CoreMedia wrappers, whose image result is an
// empty struct. Resolve the real pointer and CMTime signatures once, without
// conflicting declarations or symbol lookups in the decode loop. The system
// framework is linked above and lives for the duration of the process.
@(private)
sample_once: sync.Once
@(private)
sample_api: struct {
	image: proc "c" (rawptr) -> rawptr,
	presentation,duration: proc "c" (rawptr) -> CMTime,
}

@(private)
load_sample_api :: proc() {
	lib,ok := dynlib.load_library("/System/Library/Frameworks/CoreMedia.framework/CoreMedia")
	if !ok {return}
	defer dynlib.unload_library(lib)
	image,a := dynlib.symbol_address(lib,"CMSampleBufferGetImageBuffer")
	pts,b := dynlib.symbol_address(lib,"CMSampleBufferGetPresentationTimeStamp")
	duration,c := dynlib.symbol_address(lib,"CMSampleBufferGetDuration")
	if !a || !b || !c || image == nil || pts == nil || duration == nil {return}
	sample_api = {cast(proc "c" (rawptr) -> rawptr)image,
	              cast(proc "c" (rawptr) -> CMTime)pts,
	              cast(proc "c" (rawptr) -> CMTime)duration}
}

@(private)
sample_api_ready :: proc() -> bool {
	sync.once_do(&sample_once,load_sample_api)
	return sample_api.image != nil
}

foreign cv_fw {
	CVPixelBufferLockBaseAddress :: proc "c" (buf: rawptr, flags: u64) -> i32 ---
	CVPixelBufferUnlockBaseAddress :: proc "c" (buf: rawptr, flags: u64) -> i32 ---
	CVPixelBufferGetBaseAddress :: proc "c" (buf: rawptr) -> rawptr ---
	CVPixelBufferGetWidth :: proc "c" (buf: rawptr) -> uintptr ---
	CVPixelBufferGetHeight :: proc "c" (buf: rawptr) -> uintptr ---
	CVPixelBufferGetBytesPerRow :: proc "c" (buf: rawptr) -> uintptr ---
	CVPixelBufferGetDataSize :: proc "c" (buf: rawptr) -> uintptr ---
	CVPixelBufferGetExtendedPixels :: proc "c" (buf: rawptr, left, right, top, bottom: ^uintptr) ---
	CVPixelBufferGetPixelFormatType :: proc "c" (buf: rawptr) -> u32 ---
	CVPixelBufferIsPlanar :: proc "c" (buf: rawptr) -> u8 ---
	CVPixelBufferGetPlaneCount :: proc "c" (buf: rawptr) -> uintptr ---
	kCVPixelBufferPixelFormatTypeKey: rawptr
}

PIXEL_FORMAT_BGRA :: u32(0x42475241) // 'BGRA'
LOCK_READ_ONLY :: u64(1)

// ---------------------------------------------------------------------------
// Typed sends

@(private)
msg_entry :: proc "contextless" () -> rawptr {
	return cast(rawptr)objc_msgSend
}

sel :: proc "contextless" (name: cstring) -> rawptr {
	return sel_registerName(name)
}

cls :: proc "contextless" (name: cstring) -> rawptr {
	return objc_getClass(name)
}

send :: proc "contextless" (self: rawptr, name: cstring) -> rawptr {
	f := cast(proc "c" (rawptr, rawptr) -> rawptr)msg_entry()
	return f(self, sel(name))
}

send_b :: proc "contextless" (self: rawptr, name: cstring) -> bool {
	f := cast(proc "c" (rawptr, rawptr) -> u8)msg_entry()
	return f(self, sel(name)) != 0
}

send_u64 :: proc "contextless" (self: rawptr, name: cstring) -> u64 {
	f := cast(proc "c" (rawptr, rawptr) -> u64)msg_entry()
	return f(self, sel(name))
}

send_i64 :: proc "contextless" (self: rawptr, name: cstring) -> i64 {
	f := cast(proc "c" (rawptr, rawptr) -> i64)msg_entry()
	return f(self, sel(name))
}

send_f32 :: proc "contextless" (self: rawptr, name: cstring) -> f32 {
	f := cast(proc "c" (rawptr, rawptr) -> f32)msg_entry()
	return f(self, sel(name))
}

send_time :: proc "contextless" (self: rawptr, name: cstring) -> CMTime {
	f := cast(proc "c" (rawptr, rawptr) -> CMTime)msg_entry()
	return f(self, sel(name))
}

send_range :: proc "contextless" (self: rawptr, name: cstring) -> CMTimeRange {
	f := cast(proc "c" (rawptr, rawptr) -> CMTimeRange)msg_entry()
	return f(self, sel(name))
}

send_size :: proc "contextless" (self: rawptr, name: cstring) -> CGSize {
	f := cast(proc "c" (rawptr, rawptr) -> CGSize)msg_entry()
	return f(self, sel(name))
}

send_xform :: proc "contextless" (self: rawptr, name: cstring) -> CGAffineTransform {
	f := cast(proc "c" (rawptr, rawptr) -> CGAffineTransform)msg_entry()
	return f(self, sel(name))
}

send1 :: proc "contextless" (self: rawptr, name: cstring, a: rawptr) -> rawptr {
	f := cast(proc "c" (rawptr, rawptr, rawptr) -> rawptr)msg_entry()
	return f(self, sel(name), a)
}

send1_b :: proc "contextless" (self: rawptr, name: cstring, a: rawptr) -> bool {
	f := cast(proc "c" (rawptr, rawptr, rawptr) -> u8)msg_entry()
	return f(self, sel(name), a) != 0
}

send1_i64 :: proc "contextless" (self: rawptr, name: cstring, a: i64) -> rawptr {
	f := cast(proc "c" (rawptr, rawptr, i64) -> rawptr)msg_entry()
	return f(self, sel(name), a)
}

send1_u64 :: proc "contextless" (self: rawptr, name: cstring, a: u64) -> rawptr {
	f := cast(proc "c" (rawptr, rawptr, u64) -> rawptr)msg_entry()
	return f(self, sel(name), a)
}

send1_cstr :: proc "contextless" (self: rawptr, name: cstring, a: cstring) -> rawptr {
	f := cast(proc "c" (rawptr, rawptr, cstring) -> rawptr)msg_entry()
	return f(self, sel(name), a)
}

send2 :: proc "contextless" (self: rawptr, name: cstring, a, b: rawptr) -> rawptr {
	f := cast(proc "c" (rawptr, rawptr, rawptr, rawptr) -> rawptr)msg_entry()
	return f(self, sel(name), a, b)
}

send2_b :: proc "contextless" (self: rawptr, name: cstring, a, b: rawptr) -> bool {
	f := cast(proc "c" (rawptr, rawptr, rawptr, rawptr) -> u8)msg_entry()
	return f(self, sel(name), a, b) != 0
}

// Void sends for methods with no result (cancelReading, addOutput:,
// setObject:forKey:): never cast through an invented pointer return.
send_void :: proc "contextless" (self: rawptr, name: cstring) {
	f := cast(proc "c" (rawptr, rawptr))msg_entry()
	f(self, sel(name))
}

send1_void :: proc "contextless" (self: rawptr, name: cstring, a: rawptr) {
	f := cast(proc "c" (rawptr, rawptr, rawptr))msg_entry()
	f(self, sel(name), a)
}

send2_void :: proc "contextless" (self: rawptr, name: cstring, a, b: rawptr) {
	f := cast(proc "c" (rawptr, rawptr, rawptr, rawptr))msg_entry()
	f(self, sel(name), a, b)
}

// ---------------------------------------------------------------------------
// Helpers

@(deferred_out = pool_pop)
pool_scope :: proc "contextless" () -> rawptr {
	return objc_autoreleasePoolPush()
}

pool_pop :: proc "contextless" (p: rawptr) {
	objc_autoreleasePoolPop(p)
}

@(private)
native_live: int

// native_balance counts retained native objects not yet released: readers,
// outputs, assets, interrupt references and copied sample buffers. A balanced
// provider returns to the starting value after every stream is closed.
native_balance :: proc() -> int {
	return intrinsics.atomic_load(&native_live)
}

retain_obj :: proc "contextless" (p: rawptr) -> rawptr {
	if p == nil {
		return nil
	}
	intrinsics.atomic_add(&native_live, 1)
	return CFRetain(p)
}

release_obj :: proc "contextless" (p: rawptr) {
	if p == nil {
		return
	}
	intrinsics.atomic_sub(&native_live, 1)
	CFRelease(p)
}

// own_obj takes a +1 reference already returned by a copy method.
own_obj :: proc "contextless" (p: rawptr) -> rawptr {
	if p != nil {
		intrinsics.atomic_add(&native_live, 1)
	}
	return p
}

nsstring :: proc "contextless" (s: cstring) -> rawptr {
	return send1_cstr(cls("NSString"), "stringWithUTF8String:", s)
}

nsnumber :: proc "contextless" (v: i64) -> rawptr {
	return send1_i64(cls("NSNumber"), "numberWithLongLong:", v)
}

mutable_dict :: proc "contextless" () -> rawptr {
	return send(cls("NSMutableDictionary"), "dictionary")
}

dict_set :: proc "contextless" (d, key, value: rawptr) {
	send2_void(d, "setObject:forKey:", value, key)
}

file_url :: proc "contextless" (path: cstring) -> rawptr {
	return send1(cls("NSURL"), "fileURLWithPath:", nsstring(path))
}

// is_regular_file uses NSFileManager from the worker thread.
is_regular_file :: proc "contextless" (path: cstring) -> bool {
	fm := send(cls("NSFileManager"), "defaultManager")
	is_dir: u8
	ok := send2_b(fm, "fileExistsAtPath:isDirectory:", nsstring(path), &is_dir)
	return ok && is_dir == 0
}

foreign cv_fw {
	CVPixelBufferGetIOSurface :: proc "c" (buffer: rawptr) -> rawptr ---
}

foreign cm_fw {
	CMFormatDescriptionGetMediaType :: proc "c" (desc: rawptr) -> u32 ---
	CMFormatDescriptionGetMediaSubType :: proc "c" (desc: rawptr) -> u32 ---
	CMFormatDescriptionGetExtensions :: proc "c" (desc: rawptr) -> rawptr ---
}

foreign cf_fw {
	CFDictionaryGetValue :: proc "c" (dict, key: rawptr) -> rawptr ---
	CFGetTypeID :: proc "c" (obj: rawptr) -> uintptr ---
	CFBooleanGetTypeID :: proc "c" () -> uintptr ---
	CFBooleanGetValue :: proc "c" (obj: rawptr) -> u8 ---
	CFNumberGetTypeID :: proc "c" () -> uintptr ---
	CFNumberGetValue :: proc "c" (obj: rawptr, kind: int, out: rawptr) -> u8 ---
}

@(private)
framework_key :: proc(lib: dynlib.Library, key: string) -> rawptr {
	addr, ok := dynlib.symbol_address(lib, key)
	if !ok || addr == nil {return nil}
	return (cast(^rawptr)addr)^
}

@(private)
configure_surface :: proc(settings: rawptr) -> bool {
	lib, ok := dynlib.load_library("/System/Library/Frameworks/CoreVideo.framework/CoreVideo")
	if !ok {return false}
	defer dynlib.unload_library(lib)
	surface := framework_key(lib, "kCVPixelBufferIOSurfacePropertiesKey")
	compat := framework_key(lib, "kCVPixelBufferMetalCompatibilityKey")
	number := cast(proc "c" (rawptr, rawptr, bool) -> rawptr)msg_entry()
	flag := number(cls("NSNumber"), sel("numberWithBool:"), true)
	props := mutable_dict()
	if surface == nil || compat == nil || props == nil || flag == nil {return false}
	dict_set(settings, surface, props)
	dict_set(settings, compat, flag)
	return true
}

@(private)
disable_sample_copy :: proc(output: rawptr) {
	set := cast(proc "c" (rawptr, rawptr, bool))msg_entry()
	set(output, sel("setAlwaysCopiesSampleData:"), false)
}

Opacity_Evidence :: struct {
	media, codec: u32,
	has_alpha, depth_present, alpha_mode, contains_present, contains_alpha, valid: bool,
	depth: i64,
}

opaque_avc :: proc(e: Opacity_Evidence) -> bool {
	return e.valid && e.media == 0x76696465 && e.codec == 0x61766331 &&
	       !e.has_alpha && !e.alpha_mode && !e.contains_alpha &&
	       (!e.depth_present || e.depth == 24)
}

@(private)
track_opaque :: proc(track: rawptr, stream_id: u64) -> bool {
	descs := send(track, "formatDescriptions")
	count := send_u64(descs, "count")
	if count == 0 {return false}
	av, loaded := dynlib.load_library("/System/Library/Frameworks/AVFoundation.framework/AVFoundation")
	if !loaded {return false}
	defer dynlib.unload_library(av)
	cm, available := dynlib.load_library("/System/Library/Frameworks/CoreMedia.framework/CoreMedia")
	if !available {return false}
	defer dynlib.unload_library(cm)
	alpha := framework_key(av, "AVMediaCharacteristicContainsAlphaChannel")
	depth := framework_key(cm, "kCMFormatDescriptionExtension_Depth")
	mode := framework_key(cm, "kCMFormatDescriptionExtension_AlphaChannelMode")
	contains := framework_key(cm, "kCMFormatDescriptionExtension_ContainsAlphaChannel")
	if alpha == nil || depth == nil || mode == nil || contains == nil {return false}
	has_alpha := send1_b(track, "hasMediaCharacteristic:", alpha)
	opaque := true
	for i in 0 ..< count {
		desc := send1_u64(descs, "objectAtIndex:", i)
		if desc == nil {return false}
		ext := CMFormatDescriptionGetExtensions(desc)
		if ext == nil {return false}
		e := Opacity_Evidence{
			media = CMFormatDescriptionGetMediaType(desc),
			codec = CMFormatDescriptionGetMediaSubType(desc),
			has_alpha = has_alpha,
			alpha_mode = CFDictionaryGetValue(ext, mode) != nil,
			valid = true,
		}
		if d := CFDictionaryGetValue(ext, depth); d != nil {
			e.depth_present = true
			// kCFNumberSInt64Type = 4. Reject lossy conversions.
			e.valid = CFGetTypeID(d) == CFNumberGetTypeID() && CFNumberGetValue(d, 4, &e.depth) != 0
		}
		if a := CFDictionaryGetValue(ext, contains); a != nil {
			e.contains_present = true
			if CFGetTypeID(a) != CFBooleanGetTypeID() {
				e.valid = false
			} else {
				e.contains_alpha = CFBooleanGetValue(a) != 0
			}
		}
		when COUNTERS {record({stream_id = stream_id, index = i, count = count, evidence = e}, .Evidence)}
		opaque = opaque_avc(e) && opaque
	}
	return opaque
}
