#+build darwin
package fixture_gen

// Synthetic clip writer for the native smoke. It never decodes anything and
// imports neither the decoder nor the playback package; expectations come from
// the Frame_Spec table the caller declared.

import "core:strings"
import "core:time"
import "core:dynlib"

// Frame_Spec describes one frame: four flat quadrants (top-left, top-right,
// bottom-left, bottom-right) and a centre marker patch, all RGB.
Frame_Spec :: struct {
	pts_value: i64, // presentation time in units of Spec.timescale
	quad:      [4][3]u8,
	marker:    [3]u8,
	marker_dx: int, // horizontal offset in native pixels, zero centers the patch
}

Spec :: struct {
	w, h:       int, // native size, even
	timescale:  i32,
	frames:     []Frame_Spec,
	end_value:  i64, // explicit end of the session, same units
	rotation:   int, // 0, 90, 180 or 270 degrees clockwise (preferredTransform)
}

// paint fills a BGRA buffer. The marker occupies the central quarter of each
// axis (3/8 .. 5/8), leaving the quadrant sample points at 1/4 and 3/4 flat.
paint :: proc(dst: []u8, w, h, stride: int, f: Frame_Spec) {
	for y in 0 ..< h {
		for x in 0 ..< w {
			qi := 0
			if x >= w / 2 {
				qi += 1
			}
			if y >= h / 2 {
				qi += 2
			}
			rgb := f.quad[qi]
			if x >= w * 3 / 8 + f.marker_dx && x < w * 5 / 8 + f.marker_dx && y >= h * 3 / 8 && y < h * 5 / 8 {
				rgb = f.marker
			}
			p := y * stride + x * 4
			dst[p] = rgb[2]
			dst[p + 1] = rgb[1]
			dst[p + 2] = rgb[0]
			dst[p + 3] = 255
		}
	}
}

// transform returns the preferredTransform for a clockwise rotation.
transform :: proc(rotation, w, h: int) -> CGAffineTransform {
	switch rotation {
	case 90:
		return CGAffineTransform{0, 1, -1, 0, f64(h), 0}
	case 180:
		return CGAffineTransform{-1, 0, 0, -1, f64(w), f64(h)}
	case 270:
		return CGAffineTransform{0, -1, 1, 0, 0, f64(w)}
	}
	return CGAffineTransform{1, 0, 0, 1, 0, 0}
}

// write_clip writes a QuickTime movie with one H.264 track at path (which must
// not exist). It returns a static failure description.
write_clip :: proc(path: string, spec: Spec) -> (ok: bool, why: string) {
	pool_scope()
	if spec.w <= 0 || spec.h <= 0 || spec.w % 2 != 0 || spec.h % 2 != 0 || len(spec.frames) == 0 || spec.timescale <= 0 {
		return false, "bad spec"
	}
	cpath, cerr := strings.clone_to_cstring(path)
	if cerr != nil {
		return false, "allocation"
	}
	defer delete(cpath)
	url := send1(cls("NSURL"), "fileURLWithPath:", nsstring(cpath))
	writer := send3(
		cls("AVAssetWriter"),
		"assetWriterWithURL:fileType:error:",
		url,
		nsstring("com.apple.quicktime-movie"),
		nil,
	)
	if writer == nil {
		return false, "writer"
	}

	comp := mutable_dict()
	dict_set(comp, nsstring("AllowFrameReordering"), nsnumber(0))
	settings := mutable_dict()
	dict_set(settings, nsstring("AVVideoCodecKey"), nsstring("avc1"))
	dict_set(settings, nsstring("AVVideoWidthKey"), nsnumber(i64(spec.w)))
	dict_set(settings, nsstring("AVVideoHeightKey"), nsnumber(i64(spec.h)))
	dict_set(settings, nsstring("AVVideoCompressionPropertiesKey"), comp)
	input := send2(cls("AVAssetWriterInput"), "assetWriterInputWithMediaType:outputSettings:", nsstring("vide"), settings)
	if input == nil {
		return false, "input"
	}
	if spec.rotation != 0 {
		send1_xform(input, "setTransform:", transform(spec.rotation, spec.w, spec.h))
	}
	attrs := mutable_dict()
	// The decoder binds this pointer global directly. A second foreign global
	// in the fixture becomes an unresolved .1 symbol in single-module builds.
	// Keep the writer independent and resolve the data symbol in CoreVideo.
	cv, loaded := dynlib.load_library("/System/Library/Frameworks/CoreVideo.framework/CoreVideo")
	if !loaded {
		return false, "CoreVideo"
	}
	defer dynlib.unload_library(cv)
	key, found := dynlib.symbol_address(cv, "kCVPixelBufferPixelFormatTypeKey")
	if !found || key == nil || (cast(^rawptr)key)^ == nil {
		return false, "pixel format key"
	}
	dict_set(attrs, (cast(^rawptr)key)^, nsnumber(i64(PIXEL_FORMAT_BGRA)))
	dict_set(attrs, nsstring("Width"), nsnumber(i64(spec.w)))
	dict_set(attrs, nsstring("Height"), nsnumber(i64(spec.h)))
	adaptor := send2(
		cls("AVAssetWriterInputPixelBufferAdaptor"),
		"assetWriterInputPixelBufferAdaptorWithAssetWriterInput:sourcePixelBufferAttributes:",
		input,
		attrs,
	)
	if adaptor == nil || !send1_b(writer, "canAddInput:", input) {
		return false, "adaptor"
	}
	send1(writer, "addInput:", input)
	if !send_b(writer, "startWriting") {
		return false, "startWriting"
	}
	send1_time(writer, "startSessionAtSourceTime:", CMTime{0, spec.timescale, 1, 0})

	for f in spec.frames {
		waited := 0
		for !send_b(input, "isReadyForMoreMediaData") {
			time.sleep(time.Millisecond)
			waited += 1
			if waited > 10000 {
				return false, "writer stalled"
			}
		}
		pb: rawptr
		if CVPixelBufferCreate(nil, uintptr(spec.w), uintptr(spec.h), PIXEL_FORMAT_BGRA, nil, &pb) != 0 || pb == nil {
			return false, "pixel buffer"
		}
		if CVPixelBufferLockBaseAddress(pb, 0) != 0 {
			CVPixelBufferRelease(pb)
			return false, "lock"
		}
		base := CVPixelBufferGetBaseAddress(pb)
		stride := int(CVPixelBufferGetBytesPerRow(pb))
		if base == nil || stride < spec.w * 4 {
			CVPixelBufferUnlockBaseAddress(pb, 0)
			CVPixelBufferRelease(pb)
			return false, "base address"
		}
		buf := ([^]u8)(base)[:stride * spec.h]
		paint(buf, spec.w, spec.h, stride, f)
		CVPixelBufferUnlockBaseAddress(pb, 0)
		appended := send_append(adaptor, "appendPixelBuffer:withPresentationTime:", pb, CMTime{f.pts_value, spec.timescale, 1, 0})
		CVPixelBufferRelease(pb)
		if !appended {
			return false, "append"
		}
	}
	send1_time(writer, "endSessionAtSourceTime:", CMTime{spec.end_value, spec.timescale, 1, 0})
	send(input, "markAsFinished")
	if !init_finish_block() {
		return false, "block isa"
	}
	send1(writer, "finishWritingWithCompletionHandler:", &finish_block)
	for _ in 0 ..< 20000 {
		status := send_i64(writer, "status")
		if status == 2 {
			return true, ""
		}
		if status == 3 || status == 4 {
			return false, "writer failed"
		}
		time.sleep(time.Millisecond)
	}
	return false, "finish timeout"
}
