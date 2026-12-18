#+build darwin
package fixture_gen

// Synthetic clip writer for the native smoke. It never decodes anything and
// imports neither the decoder nor the playback package; expectations come from
// the Frame_Spec table the caller declared.

import "core:strings"
import "core:time"
import "core:dynlib"
import "core:os"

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
	send1_void(writer, "addInput:", input)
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
	send_void(input, "markAsFinished")
	if !init_finish_block() {
		return false, "block isa"
	}
	send1_void(writer, "finishWritingWithCompletionHandler:", &finish_block)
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

// ---------------------------------------------------------------------------
// Audio-tail clip: ten 100x60 H.264 frames (100 ms each) plus 2.2 seconds of
// mono 48 kHz signed 16-bit linear PCM (22 blocks of 4800 frames). Samples are
// built explicitly with CMSampleBufferCreateReadyWithImageBuffer (video) and
// CMSampleBufferCreateReady over an owned CMBlockBuffer (audio), interleaved
// by presentation time. This never routes through the pixel-buffer adaptor,
// so the last video duration cannot be inferred from the movie end.

AT_W :: 100
AT_H :: 60
AT_VIDEO_FRAMES :: 10
AT_AUDIO_BLOCKS :: 22
AT_AUDIO_FRAMES :: 4800 // per block; 22 * 4800 = 105600 frames = 11/5 s
AT_SAMPLE_RATE :: 48000
AT_CODEC_AVC1 :: u32(0x61766331) // 'avc1'
AT_CODEC_LPCM :: u32(0x6C70636D) // 'lpcm'

@(private)
at_writer_failed :: proc(writer: rawptr) -> bool {
	status := send_i64(writer, "status")
	return status == 3 || status == 4 || send(writer, "error") != nil
}

@(private)
at_wait_ready :: proc(writer, input: rawptr) -> bool {
	start := time.now()
	for {
		if send_b(input, "isReadyForMoreMediaData") {
			return true
		}
		if at_writer_failed(writer) || time.since(start) > 10 * time.Second {
			return false
		}
		time.sleep(time.Millisecond)
	}
}

@(private)
at_append_video :: proc(make_sample: Image_Sample, writer, input, desc: rawptr, frames: []Frame_Spec, i: int) -> (bool, string) {
	if !at_wait_ready(writer, input) {
		return false, "audio-tail video input stalled or writer failed"
	}
	pb: rawptr
	if CVPixelBufferCreate(nil, uintptr(AT_W), uintptr(AT_H), PIXEL_FORMAT_BGRA, nil, &pb) != 0 || pb == nil {
		return false, "audio-tail pixel buffer"
	}
	if CVPixelBufferLockBaseAddress(pb, 0) != 0 {
		CVPixelBufferRelease(pb)
		return false, "audio-tail pixel lock"
	}
	base := CVPixelBufferGetBaseAddress(pb)
	stride := int(CVPixelBufferGetBytesPerRow(pb))
	if base == nil || stride < AT_W * 4 || stride > 64 * 1024 {
		CVPixelBufferUnlockBaseAddress(pb, 0)
		CVPixelBufferRelease(pb)
		return false, "audio-tail pixel base"
	}
	paint(([^]u8)(base)[:stride * AT_H], AT_W, AT_H, stride, frames[i])
	if CVPixelBufferUnlockBaseAddress(pb, 0) != 0 {
		CVPixelBufferRelease(pb)
		return false, "audio-tail pixel unlock"
	}
	timing := Sample_Timing {
		duration = CMTime{100, 1000, 1, 0},
		pts      = CMTime{i64(i) * 100, 1000, 1, 0},
		dts      = cmtime_invalid,
	}
	sample: rawptr
	status := make_sample(nil, pb, desc, &timing, &sample)
	CVPixelBufferRelease(pb) // the ready sample retains the image buffer
	if status != 0 || sample == nil {
		return false, "audio-tail video sample"
	}
	appended := send1_b(input, "appendSampleBuffer:", sample)
	CFRelease(sample)
	if !appended || at_writer_failed(writer) {
		return false, "audio-tail video append"
	}
	return true, ""
}

@(private)
at_append_audio :: proc(writer, input, desc: rawptr, block: int) -> (bool, string) {
	if !at_wait_ready(writer, input) {
		return false, "audio-tail audio input stalled or writer failed"
	}
	// Deterministic nonzero waveform: +4096 / -4096 alternating every 24
	// frames, signed little-endian, copied into CM-owned block storage so no
	// stack storage is borrowed after the append.
	pcm: [AT_AUDIO_FRAMES * 2]u8
	for j in 0 ..< AT_AUDIO_FRAMES {
		g := block * AT_AUDIO_FRAMES + j
		v: i16 = 4096 if (g / 24) % 2 == 0 else -4096
		pcm[2 * j] = u8(v)
		pcm[2 * j + 1] = u8(v >> 8)
	}
	bb: rawptr
	if CMBlockBufferCreateWithMemoryBlock(
		nil, nil, uintptr(len(pcm)), nil, nil, 0, uintptr(len(pcm)), 0, &bb,
	) != 0 || bb == nil {
		return false, "audio-tail block buffer"
	}
	if CMBlockBufferReplaceDataBytes(rawptr(&pcm[0]), bb, 0, uintptr(len(pcm))) != 0 {
		CFRelease(bb)
		return false, "audio-tail block fill"
	}
	timing := Sample_Timing {
		duration = CMTime{1, AT_SAMPLE_RATE, 1, 0},
		pts      = CMTime{i64(block) * AT_AUDIO_FRAMES, AT_SAMPLE_RATE, 1, 0},
		dts      = cmtime_invalid,
	}
	sizes: uintptr = 2 // one frame per packet, two bytes per frame
	sample: rawptr
	status := CMSampleBufferCreateReady(nil, bb, desc, AT_AUDIO_FRAMES, 1, &timing, 1, &sizes, &sample)
	CFRelease(bb) // the ready sample retains the block buffer
	if status != 0 || sample == nil {
		return false, "audio-tail audio sample"
	}
	appended := send1_b(input, "appendSampleBuffer:", sample)
	CFRelease(sample)
	if !appended || at_writer_failed(writer) {
		return false, "audio-tail audio append"
	}
	return true, ""
}

// write_audio_tail writes the two-track audio-tail movie at path (which must
// not exist) from the caller's ten declared A-pattern frame specs. The movie
// ends at 11/5 seconds on the audio track; the video track ends at one
// second. On failure the active writer is cancelled and only this attempt's
// partial file is removed.
write_audio_tail :: proc(path: string, frames: []Frame_Spec) -> (ok: bool, why: string) {
	pool_scope()
	if len(frames) != AT_VIDEO_FRAMES || os.exists(path) {
		return false, "audio-tail bad frames or existing path"
	}
	// Resolve once per clip, before creating any output or writer resources.
	cm, loaded := dynlib.load_library("/System/Library/Frameworks/CoreMedia.framework/CoreMedia")
	if !loaded {
		return false, "CoreMedia"
	}
	defer dynlib.unload_library(cm)
	desc_sym, desc_ok := dynlib.symbol_address(cm, "CMVideoFormatDescriptionCreateForImageBuffer")
	sample_sym, sample_ok := dynlib.symbol_address(cm, "CMSampleBufferCreateReadyWithImageBuffer")
	if !desc_ok || desc_sym == nil || !sample_ok || sample_sym == nil {
		return false, "CoreMedia image-buffer functions"
	}
	make_desc := cast(Image_Description)desc_sym
	make_sample := cast(Image_Sample)sample_sym
	// The writer stamps its own 100/1000 grid (frame i at i*100 ms); reject a
	// caller spec that declares any other presentation times instead of
	// silently ignoring the declared values.
	for f, i in frames {
		if f.pts_value != i64(i) * 100 {
			return false, "audio-tail frame PTS off the 100 ms grid"
		}
	}
	cpath, cerr := strings.clone_to_cstring(path)
	if cerr != nil {
		return false, "audio-tail allocation"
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
		return false, "audio-tail writer"
	}

	// Audio format description first: it is the source format hint for the
	// pass-through audio input. Kept alive through every append.
	asbd := ASBD {
		sample_rate        = f64(AT_SAMPLE_RATE),
		format_id          = AT_CODEC_LPCM,
		format_flags       = 0x04 | 0x08, // signed integer, packed (little-endian)
		bytes_per_packet   = 2,
		frames_per_packet  = 1,
		bytes_per_frame    = 2,
		channels           = 1,
		bits_per_channel   = 16,
		reserved           = 0,
	}
	audio_desc: rawptr
	if CMAudioFormatDescriptionCreate(nil, &asbd, 0, nil, 0, nil, nil, &audio_desc) != 0 || audio_desc == nil {
		return false, "audio-tail audio format"
	}
	defer CFRelease(audio_desc)

	comp := mutable_dict()
	dict_set(comp, nsstring("AllowFrameReordering"), nsnumber(0))
	vsettings := mutable_dict()
	dict_set(vsettings, nsstring("AVVideoCodecKey"), nsstring("avc1"))
	dict_set(vsettings, nsstring("AVVideoWidthKey"), nsnumber(i64(AT_W)))
	dict_set(vsettings, nsstring("AVVideoHeightKey"), nsnumber(i64(AT_H)))
	dict_set(vsettings, nsstring("AVVideoCompressionPropertiesKey"), comp)
	video_input := send2(
		cls("AVAssetWriterInput"),
		"assetWriterInputWithMediaType:outputSettings:",
		nsstring("vide"),
		vsettings,
	)
	if video_input == nil {
		return false, "audio-tail video input"
	}
	audio_input := send3(
		cls("AVAssetWriterInput"),
		"assetWriterInputWithMediaType:outputSettings:sourceFormatHint:",
		nsstring("soun"),
		nil,
		audio_desc,
	)
	if audio_input == nil {
		return false, "audio-tail audio input"
	}

	// Matching video format description for image-buffer samples, created
	// from a first pixel buffer (codec type follows the buffer). Released
	// only after the writer completes or is cancelled.
	video_desc: rawptr
	{
		pb: rawptr
		if CVPixelBufferCreate(nil, uintptr(AT_W), uintptr(AT_H), PIXEL_FORMAT_BGRA, nil, &pb) != 0 || pb == nil {
			return false, "audio-tail desc pixel buffer"
		}
		status := make_desc(nil, pb, &video_desc)
		CVPixelBufferRelease(pb)
		if status != 0 || video_desc == nil {
			if CMVideoFormatDescriptionCreate(nil, AT_CODEC_AVC1, AT_W, AT_H, nil, &video_desc) != 0 ||
			   video_desc == nil {
				return false, "audio-tail video format"
			}
		}
	}
	defer CFRelease(video_desc)

	if !send1_b(writer, "canAddInput:", video_input) || !send1_b(writer, "canAddInput:", audio_input) {
		return false, "audio-tail cannot add input"
	}
	send1_void(writer, "addInput:", video_input)
	send1_void(writer, "addInput:", audio_input)

	started := false
	// Registered last so it runs first: cancel active work, then remove only
	// this attempt's partial file. Registered desc releases run afterwards.
	defer {
		if !ok {
			if started {
				send_void(writer, "cancelWriting")
			}
			_ = os.remove(path)
		}
	}
	if !send_b(writer, "startWriting") {
		return false, "audio-tail startWriting"
	}
	started = true
	if at_writer_failed(writer) {
		return false, "audio-tail startWriting"
	}
	send1_time(writer, "startSessionAtSourceTime:", CMTime{0, 1000, 1, 0})
	if at_writer_failed(writer) {
		return false, "audio-tail start session"
	}

	// Interleave by next presentation time (video frame i and audio block i
	// share PTS i/10 s; video wins the tie), preserving per-track order.
	// Each input is marked finished exactly once, after its last append.
	vi := 0
	ai := 0
	for vi < AT_VIDEO_FRAMES || ai < AT_AUDIO_BLOCKS {
		if ai >= AT_AUDIO_BLOCKS || (vi < AT_VIDEO_FRAMES && vi <= ai) {
			wok, wwhy := at_append_video(make_sample, writer, video_input, video_desc, frames, vi)
			if !wok {
				return false, wwhy
			}
			vi += 1
			if vi == AT_VIDEO_FRAMES {
				send_void(video_input, "markAsFinished")
			}
		} else {
			wok, wwhy := at_append_audio(writer, audio_input, audio_desc, ai)
			if !wok {
				return false, wwhy
			}
			ai += 1
			if ai == AT_AUDIO_BLOCKS {
				send_void(audio_input, "markAsFinished")
			}
		}
	}
	if at_writer_failed(writer) {
		return false, "audio-tail writer failed"
	}
	send1_time(writer, "endSessionAtSourceTime:", CMTime{11, 5, 1, 0})
	if at_writer_failed(writer) {
		return false, "audio-tail end session"
	}
	if !init_finish_block() {
		return false, "audio-tail block isa"
	}
	send1_void(writer, "finishWritingWithCompletionHandler:", &finish_block)
	start := time.now()
	for {
		status := send_i64(writer, "status")
		if status == 2 {
			if send(writer, "error") != nil {
				return false, "audio-tail writer error"
			}
			ok = true
			return true, ""
		}
		if status != 1 && status != 2 {
			return false, "audio-tail writer failed"
		}
		if time.since(start) > 30 * time.Second {
			return false, "audio-tail finish timeout"
		}
		time.sleep(time.Millisecond)
	}
}
