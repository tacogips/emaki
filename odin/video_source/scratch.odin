#+build darwin
package video_source

import "base:intrinsics"
import "core:c/libc"
import mp "../media_playback"
import pb "../../vendor/gekko/pixel_buffer"

foreign import cv "system:CoreVideo.framework"
foreign import cf "system:CoreFoundation.framework"

@(default_calling_convention = "c")
foreign cv {
	CVPixelBufferCreateWithBytes :: proc(allocator: rawptr, width, height: uint, format: u32, base: rawptr, pitch: uint, release, refcon, attributes: rawptr, out: ^rawptr) -> i32 ---
	CVPixelBufferGetIOSurface :: proc(buffer: rawptr) -> rawptr ---
	CVPixelBufferGetBytesPerRow :: proc(buffer: rawptr) -> uint ---
}

@(default_calling_convention = "c")
foreign cf {
	CFRelease :: proc(object: rawptr) ---
}

@(private)
Backing :: struct {
	base: rawptr,
	size: u64,
	released, refs: u32,
}

@(private)
unref :: proc "contextless" (b: ^Backing) {
	if intrinsics.atomic_sub_explicit(&b.refs, 1, .Acq_Rel) == 1 {
		libc.free(b)
		add(&counts.controls_freed)
	}
}

// The caller and the prospective callback each own a reference. CoreVideo
// may invoke the callback inline before a failing constructor returns.
@(private)
finish_once :: proc "contextless" (b: ^Backing) {
	if intrinsics.atomic_exchange(&b.released, 1) != 0 {return}
	libc.free(b.base)
	sub(&counts.scratch_live_bytes, b.size)
	sub(&counts.scratch_live)
	add(&counts.scratch_frees)
	unref(b)
}

@(private)
release_bytes :: proc "c" (refcon, base: rawptr) {
	finish_once((^Backing)(refcon))
}

@(private)
stage :: proc(f: mp.Frame, create := CVPixelBufferCreateWithBytes) -> (rawptr, pb.Status) {
	if refuse(.Control) {return nil, .Allocation}
	b := (^Backing)(libc.malloc(size_of(Backing)))
	if b == nil {return nil, .Allocation}
	add(&counts.controls_made)
	// RGBA payloads may omit size_bytes; validate_payload establishes that
	// the byte slice itself is the complete packed image.
	size := u64(len(f.bytes))
	b^ = {size = size, refs = 2}
	if !refuse(.Scratch) {b.base = libc.malloc(uint(size))}
	defer unref(b)
	if b.base == nil {
		unref(b)
		return nil, .Allocation
	}
	add(&counts.scratch_allocs)
	add(&counts.scratch_live)
	charge(&counts.scratch_live_bytes, &counts.scratch_peak_bytes, b.size)
	dst := ([^]u8)(b.base)[:len(f.bytes)]
	for i := 0; i < len(dst); i += 4 {
		dst[i], dst[i+1], dst[i+2], dst[i+3] = f.bytes[i+2], f.bytes[i+1], f.bytes[i], f.bytes[i+3]
	}
	add(&counts.swizzles)
	add(&counts.row_copies, u64(f.h))
	buf: rawptr
	rc := create(nil, uint(f.w), uint(f.h), 0x42475241, b.base,
	                                    uint(f.stride), rawptr(release_bytes), b, nil, &buf)
	if buf == nil {
		finish_once(b)
		return nil, .Mapping
	}
	if rc != 0 {
		CFRelease(buf)
		return nil, .Mapping
	}
	if CVPixelBufferGetIOSurface(buf) != nil || CVPixelBufferGetBytesPerRow(buf) != uint(f.stride) {
		CFRelease(buf)
		return nil, .Layout
	}
	return buf, .Ok
}
