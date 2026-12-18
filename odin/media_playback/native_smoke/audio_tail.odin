#+build darwin
package main

// Audio-tail smoke: a real two-track movie (1 s video, 2.2 s audio) decoded
// three independent ways -- an AVAssetReader reader that trusts neither the
// writer nor the provider, the unmodified AVFoundation provider directly,
// and the real session over a rich.Video row. Each stage reports exactly one
// named check; a prerequisite failure suppresses dependent checks.

import mp ".."
import "../../rich"
import "../avfoundation"
import "../fixture_gen"
import "core:dynlib"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:time"

foreign import at_objc {
	"system:objc",
	"system:Foundation.framework",
	"system:AVFoundation.framework",
}
foreign import at_cm "system:CoreMedia.framework"
foreign import at_cv "system:CoreVideo.framework"
foreign import at_cf "system:CoreFoundation.framework"

AT_Time :: struct {
	value:     i64,
	timescale: i32,
	flags:     u32,
	epoch:     i64,
}

AT_Range :: struct {
	start, duration: AT_Time,
}

AT_Size :: struct {
	w, h: f64,
}

AT_Xform :: struct {
	a, b, c, d, tx, ty: f64,
}

AT_Timing :: struct {
	duration: AT_Time,
	pts:      AT_Time,
	dts:      AT_Time,
}

AT_ASBD :: struct {
	sample_rate:       f64,
	format_id:         u32,
	format_flags:      u32,
	bytes_per_packet:  u32,
	frames_per_packet: u32,
	bytes_per_frame:   u32,
	channels:          u32,
	bits_per_channel:  u32,
	reserved:          u32,
}

foreign at_objc {
	objc_msgSend :: proc "c" (self, op: rawptr, #c_vararg args: ..any) ---
	objc_getClass :: proc "c" (name: cstring) -> rawptr ---
	sel_registerName :: proc "c" (name: cstring) -> rawptr ---
	objc_autoreleasePoolPush :: proc "c" () -> rawptr ---
	objc_autoreleasePoolPop :: proc "c" (pool: rawptr) ---
}

foreign at_cm {
	CMSampleBufferGetImageBuffer :: proc "c" (sample: rawptr) -> rawptr ---
	CMSampleBufferGetFormatDescription :: proc "c" (sample: rawptr) -> rawptr ---
	CMSampleBufferGetPresentationTimeStamp :: proc "c" (sample: rawptr) -> AT_Time ---
	CMSampleBufferGetDuration :: proc "c" (sample: rawptr) -> AT_Time ---
	CMSampleBufferGetNumSamples :: proc "c" (sample: rawptr) -> i64 ---
	CMSampleBufferGetSampleTimingInfo :: proc "c" (sample: rawptr, index: i64, out: ^AT_Timing) -> i32 ---
	CMSampleBufferGetDataBuffer :: proc "c" (sample: rawptr) -> rawptr ---
	CMBlockBufferGetDataPointer :: proc "c" (
		block: rawptr,
		offset: uintptr,
		len_at: ^uintptr,
		total: ^uintptr,
		data: ^^u8,
	) -> i32 ---
	CMBlockBufferGetDataLength :: proc "c" (block: rawptr) -> uintptr ---
	CMFormatDescriptionGetMediaType :: proc "c" (desc: rawptr) -> u32 ---
	CMFormatDescriptionGetMediaSubType :: proc "c" (desc: rawptr) -> u32 ---
	CMAudioFormatDescriptionGetStreamBasicDescription :: proc "c" (desc: rawptr) -> ^AT_ASBD ---
}

foreign at_cv {
	CVPixelBufferGetWidth :: proc "c" (buf: rawptr) -> uintptr ---
	CVPixelBufferGetHeight :: proc "c" (buf: rawptr) -> uintptr ---
	CVPixelBufferGetBytesPerRow :: proc "c" (buf: rawptr) -> uintptr ---
	CVPixelBufferGetBaseAddress :: proc "c" (buf: rawptr) -> rawptr ---
	CVPixelBufferLockBaseAddress :: proc "c" (buf: rawptr, flags: u64) -> i32 ---
	CVPixelBufferUnlockBaseAddress :: proc "c" (buf: rawptr, flags: u64) -> i32 ---
}

foreign at_cf {
	CFRelease :: proc "c" (obj: rawptr) ---
}

@(private)
at_entry :: proc "contextless" () -> rawptr {
	return cast(rawptr)objc_msgSend
}

@(private)
at_sel :: proc "contextless" (n: cstring) -> rawptr {
	return sel_registerName(n)
}

@(private)
at_cls :: proc "contextless" (n: cstring) -> rawptr {
	return objc_getClass(n)
}

@(private)
at_send :: proc "contextless" (self: rawptr, name: cstring) -> rawptr {
	f := cast(proc "c" (rawptr, rawptr) -> rawptr)at_entry()
	return f(self, at_sel(name))
}

@(private)
at_send_b :: proc "contextless" (self: rawptr, name: cstring) -> bool {
	f := cast(proc "c" (rawptr, rawptr) -> u8)at_entry()
	return f(self, at_sel(name)) != 0
}

@(private)
at_send_i64 :: proc "contextless" (self: rawptr, name: cstring) -> i64 {
	f := cast(proc "c" (rawptr, rawptr) -> i64)at_entry()
	return f(self, at_sel(name))
}

@(private)
at_send_u64 :: proc "contextless" (self: rawptr, name: cstring) -> u64 {
	f := cast(proc "c" (rawptr, rawptr) -> u64)at_entry()
	return f(self, at_sel(name))
}

@(private)
at_send_time :: proc "contextless" (self: rawptr, name: cstring) -> AT_Time {
	f := cast(proc "c" (rawptr, rawptr) -> AT_Time)at_entry()
	return f(self, at_sel(name))
}

@(private)
at_send_range :: proc "contextless" (self: rawptr, name: cstring) -> AT_Range {
	f := cast(proc "c" (rawptr, rawptr) -> AT_Range)at_entry()
	return f(self, at_sel(name))
}

@(private)
at_send_size :: proc "contextless" (self: rawptr, name: cstring) -> AT_Size {
	f := cast(proc "c" (rawptr, rawptr) -> AT_Size)at_entry()
	return f(self, at_sel(name))
}

@(private)
at_send_xform :: proc "contextless" (self: rawptr, name: cstring) -> AT_Xform {
	f := cast(proc "c" (rawptr, rawptr) -> AT_Xform)at_entry()
	return f(self, at_sel(name))
}

@(private)
at_xform_identity :: proc "contextless" (x: AT_Xform) -> bool {
	return x.a == 1 && x.b == 0 && x.c == 0 && x.d == 1 && x.tx == 0 && x.ty == 0
}

@(private)
at_send1 :: proc "contextless" (self: rawptr, name: cstring, a: rawptr) -> rawptr {
	f := cast(proc "c" (rawptr, rawptr, rawptr) -> rawptr)at_entry()
	return f(self, at_sel(name), a)
}

@(private)
at_send1_b :: proc "contextless" (self: rawptr, name: cstring, a: rawptr) -> bool {
	f := cast(proc "c" (rawptr, rawptr, rawptr) -> u8)at_entry()
	return f(self, at_sel(name), a) != 0
}

@(private)
at_send1_u64 :: proc "contextless" (self: rawptr, name: cstring, a: u64) -> rawptr {
	f := cast(proc "c" (rawptr, rawptr, u64) -> rawptr)at_entry()
	return f(self, at_sel(name), a)
}

@(private)
at_send1_i64 :: proc "contextless" (self: rawptr, name: cstring, a: i64) -> rawptr {
	f := cast(proc "c" (rawptr, rawptr, i64) -> rawptr)at_entry()
	return f(self, at_sel(name), a)
}

@(private)
at_send1_cstr :: proc "contextless" (self: rawptr, name: cstring, a: cstring) -> rawptr {
	f := cast(proc "c" (rawptr, rawptr, cstring) -> rawptr)at_entry()
	return f(self, at_sel(name), a)
}

@(private)
at_send2 :: proc "contextless" (self: rawptr, name: cstring, a, b: rawptr) -> rawptr {
	f := cast(proc "c" (rawptr, rawptr, rawptr, rawptr) -> rawptr)at_entry()
	return f(self, at_sel(name), a, b)
}

@(private)
at_send_void :: proc "contextless" (self: rawptr, name: cstring) {
	f := cast(proc "c" (rawptr, rawptr))at_entry()
	f(self, at_sel(name))
}

@(private)
at_send1_void :: proc "contextless" (self: rawptr, name: cstring, a: rawptr) {
	f := cast(proc "c" (rawptr, rawptr, rawptr))at_entry()
	f(self, at_sel(name), a)
}

@(private)
at_send2_void :: proc "contextless" (self: rawptr, name: cstring, a, b: rawptr) {
	f := cast(proc "c" (rawptr, rawptr, rawptr, rawptr))at_entry()
	f(self, at_sel(name), a, b)
}

@(deferred_out = at_pool_pop)
@(private)
at_pool_scope :: proc "contextless" () -> rawptr {
	return objc_autoreleasePoolPush()
}

@(private)
at_pool_pop :: proc "contextless" (p: rawptr) {
	objc_autoreleasePoolPop(p)
}

@(private)
at_nsstring :: proc "contextless" (s: cstring) -> rawptr {
	return at_send1_cstr(at_cls("NSString"), "stringWithUTF8String:", s)
}

@(private)
at_nsnumber :: proc "contextless" (v: i64) -> rawptr {
	return at_send1_i64(at_cls("NSNumber"), "numberWithLongLong:", v)
}

@(private)
at_dict :: proc "contextless" () -> rawptr {
	return at_send(at_cls("NSMutableDictionary"), "dictionary")
}

@(private)
at_dict_set :: proc "contextless" (d, key, value: rawptr) {
	at_send2_void(d, "setObject:forKey:", value, key)
}

// --- exact rational time checks --------------------------------------------

at_time_valid :: proc(t: AT_Time) -> bool {
	// Finite, valid, epoch-zero, non-negative times only: an
	// indefinite/negative-flagged, negative-valued or nonzero-epoch time
	// with a matching rational value must not pass.
	return (t.flags & 1) != 0 && (t.flags & 0x1C) == 0 && t.timescale > 0 && t.epoch == 0 && t.value >= 0
}

at_time_form_valid :: proc(t: AT_Time) -> bool {
	return (t.flags & 1) != 0 && (t.flags & 0x1C) == 0 && t.timescale > 0 && t.epoch == 0
}

at_time_eq :: proc(t: AT_Time, num, den: i64) -> bool {
	return at_time_valid(t) && i128(t.value) * i128(den) == i128(num) * i128(t.timescale)
}

at_time_supplied :: proc(t: AT_Time, num, den: i64) -> bool {
	// Optional durations only: an invalid/absent CMTime is unsupplied and
	// passes, but a validly-formed time must match exactly — including
	// rejecting valid zero durations where a positive one is expected and
	// any valid negative value. Supplied PTS uses at_time_eq instead.
	if !at_time_form_valid(t) {
		return true
	}
	return at_time_valid(t) && i128(t.value) * i128(den) == i128(num) * i128(t.timescale)
}

at_need :: proc(cond: bool, what: string) -> bool {
	if !cond {
		fmt.eprintfln("audio tail track durations: %s", what)
	}
	return cond
}

at_reader_start :: proc(asset, track, settings: rawptr) -> (reader, output: rawptr, ok: bool) {
	reader = at_send2(at_cls("AVAssetReader"), "assetReaderWithAsset:error:", asset, nil)
	if reader == nil {
		return nil, nil, false
	}
	output = at_send2(
		at_cls("AVAssetReaderTrackOutput"),
		"assetReaderTrackOutputWithTrack:outputSettings:",
		track,
		settings,
	)
	if output == nil || !at_send1_b(reader, "canAddOutput:", output) {
		return nil, nil, false
	}
	at_send1_void(reader, "addOutput:", output)
	if !at_send_b(reader, "startReading") {
		return nil, nil, false
	}
	return reader, output, true
}

at_reader_completed :: proc(reader: rawptr) -> bool {
	// AVAssetReaderStatusCompleted == 2, with no error.
	if at_send_i64(reader, "status") != 2 {
		at_send_void(reader, "cancelReading")
		return false
	}
	return at_send(reader, "error") == nil
}

at_pb_pixels_ok :: proc(img: rawptr, index: int) -> bool {
	if CVPixelBufferGetWidth(img) != 100 || CVPixelBufferGetHeight(img) != 60 {
		return false
	}
	if CVPixelBufferLockBaseAddress(img, 1) != 0 {
		return false
	}
	defer CVPixelBufferUnlockBaseAddress(img, 1)
	base := CVPixelBufferGetBaseAddress(img)
	stride := int(CVPixelBufferGetBytesPerRow(img))
	if base == nil || stride < 400 || stride > 64 * 1024 {
		return false
	}
	row := ([^]u8)(base)[:stride * 60]
	spec := frame_spec(index, 0)
	pts := [4][2]int{{25, 15}, {75, 15}, {25, 45}, {75, 45}}
	for k in 0 ..< 4 {
		p := pts[k].y * stride + pts[k].x * 4
		px := [4]u8{row[p + 2], row[p + 1], row[p], 255}
		if !near(px, spec.quad[k]) {
			return false
		}
	}
	p := 30 * stride + 50 * 4
	return near([4]u8{row[p + 2], row[p + 1], row[p], 255}, spec.marker)
}

at_decode_video :: proc(asset, track: rawptr) -> bool {
	ok := true
	// Explicit 32BGRA output settings: nil would vend compressed buffers.
	settings := at_dict()
	key: rawptr
	lib, loaded := dynlib.load_library("/System/Library/Frameworks/CoreVideo.framework/CoreVideo")
	if loaded {
		addr, found := dynlib.symbol_address(lib, "kCVPixelBufferPixelFormatTypeKey")
		if found && addr != nil {
			key = (cast(^rawptr)addr)^
		}
		dynlib.unload_library(lib)
	}
	if key == nil || settings == nil {
		return at_need(false, "video pixel format key")
	}
	at_dict_set(settings, key, at_nsnumber(i64(0x42475241)))
	reader, output, rok := at_reader_start(asset, track, settings)
	ok = at_need(rok, "video reader start") && ok
	if !rok {
		return false
	}
	count := 0
	for _ in 0 ..< 64 {
		sample := at_send(output, "copyNextSampleBuffer")
		if sample == nil {
			break
		}
		i := count
		count += 1
		if i >= 10 {
			ok = at_need(false, "extra video sample") && ok
			CFRelease(sample)
			break
		}
		ok = at_need(CMSampleBufferGetNumSamples(sample) == 1, "video sample has exactly one sample") && ok
		pts := CMSampleBufferGetPresentationTimeStamp(sample)
		ok = at_need(at_time_eq(pts, i64(i), 10), "video sample PTS") && ok
		ok = at_need(at_time_supplied(CMSampleBufferGetDuration(sample), 1, 10), "video sample duration") && ok
		v_timing: AT_Timing
		if CMSampleBufferGetSampleTimingInfo(sample, 0, &v_timing) == 0 {
			ok = at_need(at_time_eq(v_timing.pts, i64(i), 10), "video timing PTS") && ok
			ok = at_need(at_time_supplied(v_timing.duration, 1, 10), "video timing duration") && ok
		}
		img := CMSampleBufferGetImageBuffer(sample)
		ok = at_need(img != nil && at_pb_pixels_ok(img, i), "video sample pixels") && ok
		CFRelease(sample)
	}
	ok = at_need(count == 10, "exactly ten video samples") && ok
	ok = at_need(at_reader_completed(reader), "video reader completed without error") && ok
	return ok
}

at_asbd_ok :: proc(desc: rawptr) -> bool {
	if desc == nil || CMFormatDescriptionGetMediaType(desc) != 0x736F756E {
		return false
	}
	if CMFormatDescriptionGetMediaSubType(desc) != 0x6C70636D { // 'lpcm'
		return false
	}
	asbd := CMAudioFormatDescriptionGetStreamBasicDescription(desc)
	if asbd == nil {
		return false
	}
	// Exactly signed-integer packed little-endian (0x0c): any extra flag
	// bit (float, big-endian, non-interleaved, ...) fails instead of passing
	// a masked subset.
	return asbd.sample_rate == 48000 &&
		asbd.format_id == 0x6C70636D &&
		asbd.format_flags == 0x0C &&
		asbd.bytes_per_packet == 2 &&
		asbd.frames_per_packet == 1 &&
		asbd.bytes_per_frame == 2 &&
		asbd.channels == 1 &&
		asbd.bits_per_channel == 16 &&
		asbd.reserved == 0
}

at_pcm_value :: proc(g: i64) -> i16 {
	return 4096 if (g / 24) % 2 == 0 else -4096
}

at_decode_audio :: proc(asset, track: rawptr) -> bool {
	ok := true
	reader, output, rok := at_reader_start(asset, track, nil)
	ok = at_need(rok, "audio reader start") && ok
	if !rok {
		return false
	}
	cum_frames: i64 = 0
	total_bytes: i64 = 0
	empty_buffers := 0
	for _ in 0 ..< 4096 {
		sample := at_send(output, "copyNextSampleBuffer")
		if sample == nil {
			break
		}
		num := CMSampleBufferGetNumSamples(sample)
		if num <= 0 {
			// AVAssetReader yields trailing zero-sample buffers only (an
			// independent Swift probe of this fixture observed exactly two,
			// after all 105600 frames, with no format description and no
			// data block). Tolerate those, bounded; a zero-sample buffer
			// anywhere else, a ninth one, or one carrying a format or a
			// payload fails.
			empty_buffers += 1
			block := CMSampleBufferGetDataBuffer(sample)
			ok = at_need(cum_frames == 105600, "audio empty sample before end of stream") && ok
			ok = at_need(empty_buffers <= 8, "too many audio empty samples") && ok
			ok = at_need(CMSampleBufferGetFormatDescription(sample) == nil, "audio empty sample has format") && ok
			ok = at_need(block == nil || CMBlockBufferGetDataLength(block) == 0, "audio empty sample carries payload") && ok
			CFRelease(sample)
			continue
		}
		ok = at_need(at_asbd_ok(CMSampleBufferGetFormatDescription(sample)), "audio sample format") && ok
		pts := CMSampleBufferGetPresentationTimeStamp(sample)
		ok = at_need(at_time_eq(pts, cum_frames, 48000), "audio sample PTS") && ok
		ok = at_need(at_time_supplied(CMSampleBufferGetDuration(sample), num, 48000), "audio sample duration") && ok
		timing: AT_Timing
		// Every non-empty audio buffer must supply timing info (the Swift
		// probe observed status 0 on both); silently skipping a buffer
		// whose timing cannot be read is not allowed. The writer's DTS is
		// invalid, and the reader returns it that way (0/0, flags 0).
		// CMSampleTimingInfo.duration is the per-sample duration, while
		// CMSampleBufferGetDuration (checked above) is the buffer's.
		if at_need(CMSampleBufferGetSampleTimingInfo(sample, 0, &timing) == 0, "audio timing info unavailable") {
			ok = at_need(at_time_supplied(timing.duration, 1, 48000), "audio timing duration") && ok
			ok = at_need(at_time_eq(timing.pts, cum_frames, 48000), "audio timing PTS") && ok
			ok = at_need(
				timing.dts.value == 0 && timing.dts.timescale == 0 && timing.dts.flags == 0 && timing.dts.epoch == 0,
				"audio timing DTS is not invalid",
			) && ok
		} else {
			ok = false
		}
		block := CMSampleBufferGetDataBuffer(sample)
		if block == nil {
			ok = at_need(false, "audio data buffer missing") && ok
		} else {
			total_len := CMBlockBufferGetDataLength(block)
			ok = at_need(total_len == uintptr(num * 2), "audio buffer byte length") && ok
			offset: uintptr = 0
			for offset < total_len {
				len_at: uintptr
				total_out: uintptr
				ptr: ^u8
				st := CMBlockBufferGetDataPointer(block, offset, &len_at, &total_out, &ptr)
				if st != 0 || ptr == nil || len_at == 0 || len_at % 2 != 0 || len_at > total_len - offset {
					ok = at_need(false, "audio data pointer") && ok
					break
				}
				chunk := ([^]u8)(ptr)[:int(len_at)]
				for j in 0 ..< int(len_at / 2) {
					g := cum_frames + i64(offset / 2) + i64(j)
					uv := u16(chunk[2 * j]) | u16(chunk[2 * j + 1]) << 8
					ok = at_need(i16(uv) == at_pcm_value(g), "audio PCM waveform") && ok
				}
				offset += len_at
			}
			total_bytes += i64(num * 2)
		}
		cum_frames += num
		CFRelease(sample)
		if cum_frames > 105600 {
			ok = at_need(false, "extra audio frames") && ok
			break
		}
	}
	ok = at_need(cum_frames == 105600, "exactly 105600 audio frames") && ok
	ok = at_need(total_bytes == 211200, "exactly 211200 audio bytes") && ok
	ok = at_need(at_reader_completed(reader), "audio reader completed without error") && ok
	return ok
}

at_track_durations :: proc(path: string) -> bool {
	at_pool_scope()
	ok := true
	cpath, cerr := strings.clone_to_cstring(path)
	if cerr != nil {
		return false
	}
	defer delete(cpath)
	url := at_send1(at_cls("NSURL"), "fileURLWithPath:", at_nsstring(cpath))
	opts := at_dict()
	at_dict_set(opts, at_nsstring("AVURLAssetReferenceRestrictionsKey"), at_nsnumber(0xFFFF))
	asset := at_send2(at_cls("AVURLAsset"), "URLAssetWithURL:options:", url, opts)
	if !at_need(asset != nil, "asset created") {
		return false
	}
	tracks := at_send(asset, "tracks")
	ok = at_need(tracks != nil && at_send_u64(tracks, "count") == 2, "exactly two tracks") && ok
	vtracks := at_send1(asset, "tracksWithMediaType:", at_nsstring("vide"))
	ok = at_need(vtracks != nil && at_send_u64(vtracks, "count") == 1, "exactly one video track") && ok
	stracks := at_send1(asset, "tracksWithMediaType:", at_nsstring("soun"))
	ok = at_need(stracks != nil && at_send_u64(stracks, "count") == 1, "exactly one audio track") && ok
	if !ok {
		return false
	}
	vtrack := at_send1_u64(vtracks, "objectAtIndex:", 0)
	strack := at_send1_u64(stracks, "objectAtIndex:", 0)
	if !at_need(vtrack != nil && strack != nil, "track objects") {
		return false
	}
	vrng := at_send_range(vtrack, "timeRange")
	ok = at_need(at_time_eq(vrng.start, 0, 1), "video track starts at zero") && ok
	ok = at_need(at_time_eq(vrng.duration, 1, 1), "video track duration is one second") && ok
	srng := at_send_range(strack, "timeRange")
	ok = at_need(at_time_eq(srng.start, 0, 1), "audio track starts at zero") && ok
	ok = at_need(at_time_eq(srng.duration, 11, 5), "audio track duration is 11/5 seconds") && ok
	ok = at_need(at_time_eq(at_send_time(asset, "duration"), 11, 5), "asset duration is 11/5 seconds") && ok
	// Declared geometry, independent of decoded pixels: the video track's
	// natural size is the 100x60 A-pattern size and neither track carries a
	// rotation/translation transform (a rotated track would change the
	// oriented size the provider reports).
	vsize := at_send_size(vtrack, "naturalSize")
	ok = at_need(vsize.w == 100 && vsize.h == 60, "video natural size is 100x60") && ok
	ok = at_need(at_xform_identity(at_send_xform(vtrack, "preferredTransform")), "video preferred transform is identity") && ok
	ok = at_need(at_xform_identity(at_send_xform(strack, "preferredTransform")), "audio preferred transform is identity") && ok

	vdescs := at_send(vtrack, "formatDescriptions")
	// Exactly one format description per track: a second (e.g. a stray PCM or
	// second avc1 description) must fail rather than be silently ignored.
	vdesc := at_send1_u64(vdescs, "objectAtIndex:", 0) if vdescs != nil && at_send_u64(vdescs, "count") == 1 else nil
	ok = at_need(
		vdesc != nil &&
		CMFormatDescriptionGetMediaType(vdesc) == 0x76696465 && // 'vide'
		CMFormatDescriptionGetMediaSubType(vdesc) == 0x61766331, // 'avc1'
		"video format is H.264",
	) && ok
	sdescs := at_send(strack, "formatDescriptions")
	sdesc := at_send1_u64(sdescs, "objectAtIndex:", 0) if sdescs != nil && at_send_u64(sdescs, "count") == 1 else nil
	ok = at_need(at_asbd_ok(sdesc), "audio format is signed 16-bit mono LPCM at 48 kHz") && ok
	if !ok {
		return false
	}
	ok = at_decode_video(asset, vtrack) && ok
	ok = at_decode_audio(asset, strack) && ok
	return ok
}

// --- session stages ---------------------------------------------------------

AT_Counter :: struct {
	src:      mp.Source,
	opens:    [64]u64,
	count:    int,
	overflow: bool,
}

at_count_probe :: proc(ctx: rawptr, path: string, out: mp.Output, token: ^mp.Cancel) -> (mp.Info, mp.Error) {
	c := (^AT_Counter)(ctx)
	return c.src.probe(c.src.ctx, path, out, token)
}

at_count_open :: proc(
	ctx: rawptr,
	path: string,
	info: mp.Info,
	start: u64,
	token: ^mp.Cancel,
) -> (mp.Stream, mp.Error) {
	c := (^AT_Counter)(ctx)
	if c.count < len(c.opens) {
		c.opens[c.count] = start
	} else {
		c.overflow = true
	}
	c.count += 1
	return c.src.open(c.src.ctx, path, info, start, token)
}

at_pump_idle :: proc(s: ^mp.Session) -> bool {
	for _ in 0 ..< 4000 {
		mp.pump(s)
		if mp.snapshot(s).phase == .Idle {
			return true
		}
		time.sleep(5 * time.Millisecond)
	}
	return false
}

at_join :: proc(s: ^mp.Session) -> bool {
	mp.dispose(s)
	for _ in 0 ..< 2000 {
		if mp.join_destroy(s).kind == .OK {
			return true
		}
		time.sleep(5 * time.Millisecond)
	}
	return false
}

at_run_ok :: proc(r: Run, first_slot: u64, total_slots: int) -> bool {
	want := total_slots - int(first_slot)
	if want < 0 {
		want = 0
	}
	if r.open != .None || len(r.got) != want || r.end != .EOF || r.err != .None || !r.sticky {
		return false
	}
	for g, i in r.got {
		if g.slot != first_slot + u64(i) || !g.ok {
			return false
		}
	}
	return true
}

// at_seek_ended issues seek_ms(2200), settles, and validates the displayed
// final frame and endpoint bookkeeping. `first` distinguishes the seek that
// learns the exact end (request exact_end false) from the cached repeat
// (exact_end true on entry). It also returns the entry request generation
// so the caller can assert the cached seek strictly advances it.
at_seek_ended :: proc(s: ^mp.Session, store: ^rich.Rich_Store, id: u64, first: bool) -> (bool, u64) {
	ok := true
	if mp.seek_ms(s, 2200).kind != .OK {
		return false, 0
	}
	entry := mp.snapshot(s)
	gen := entry.request_gen
	ok = ok && entry.request.start_slot == 9 && entry.request.estimated_end == 9
	ok = ok && entry.request.exact_end == !first
	if !at_pump_idle(s) {
		return false, gen
	}
	frame, status := mp.acquire_frame(s)
	if status.kind == .OK {
		ok = ok && frame.slot == 9 && frame.pts_ms == 900 && frame.w == 100 && frame.h == 60
		ok = ok && frame_ok(frame, PERM_R0, 9)
		mp.release_frame(&frame)
	} else {
		ok = false
	}
	view, found := rich.playback(store, id)
	snap := mp.snapshot(s)
	ok = ok && found && view.state == .Ended && view.position_slot == 9 && view.last_slot == 9 && view.last_slot_exact
	ok = ok && snap.phase == .Idle && snap.recovery_count == 0
	ok = ok && snap.request.start_slot == 9 && snap.request.estimated_end == 9 && snap.request.exact_end == !first
	ok = ok && snap.last_ack.present && snap.last_ack.value == 9
	ok = ok && snap.outcome.kind == .Ended && snap.outcome.last.present && snap.outcome.last.value == 9
	return ok, gen
}

// at_teardown disposes and joins the session (when live) and only then
// destroys the buffer and store. A failed join leaves both untouched.
at_teardown :: proc(s: ^mp.Session, store: ^rich.Rich_Store, buf: ^rich.Text_Buffer, session_live: bool) -> bool {
	if !session_live {
		rich.buffer_destroy(buf)
		rich.store_destroy(store)
		return true
	}
	j := at_join(s)
	if j {
		rich.buffer_destroy(buf)
		rich.store_destroy(store)
	}
	return j
}

audio_tail_smoke :: proc(dir: string) {
	real_src := avfoundation.source()

	at_path := join(dir, "audio-tail.mov")
	at_pts: [10]i64
	for i in 0 ..< 10 {
		at_pts[i] = i64(i) * 100
	}
	spec := make_spec(100, 60, 1000, at_pts[:], 1000, 0)
	wok, why := fixture_gen.write_audio_tail(at_path, spec.frames)
	delete(spec.frames)
	if !wok {
		fmt.eprintfln("audio-tail fixture: %s", why)
		delete(at_path)
		os.exit(1)
	}

	track_ok := at_track_durations(at_path)
	check(track_ok, "audio tail: track durations")
	if !track_ok {
		delete(at_path)
		return
	}

	// Direct probe through the real provider. The observed duration is
	// printed either way so a wrong value is diagnosable from the log.
	info, perr := probe(real_src, at_path, mp.Output{})
	fmt.printfln(
		"audio_tail_probe duration_ms=%d err=%d w=%d h=%d rate=%d",
		info.duration_ms, int(perr), info.w, info.h, info.rate,
	)
	probe_ok := perr == .None && info.w == 100 && info.h == 60 && info.rate == 10 && info.duration_ms == 1000
	if !probe_ok {
		check(false, "audio tail: video probe")
		delete(at_path)
		return
	}

	counter := new(AT_Counter)
	counter.src = real_src
	store: rich.Rich_Store
	rich.store_init(&store)
	buf: rich.Text_Buffer
	joined := false
	session_live := false
	if rich.buffer_init(&buf, "x") != .None {
		check(false, "audio tail: video probe")
		rich.store_destroy(&store)
		free(counter)
		delete(at_path)
		return
	}
	id, aerr := rich.append_element(&store, &buf, .Block, rich.Video{src = at_path}, rich.clamp_metrics(100, 60, 60))
	s: mp.Session
	wrapped := mp.Source{ctx = counter, probe = at_count_probe, open = at_count_open}
	init_ok := aerr == .None && id != 0 && mp.session_init(&s, wrapped, mp.Output{}, context.allocator) == .None
	session_live = init_ok
	if init_ok && mp.bind(&s, &store, id) != .None {
		init_ok = false
	}
	probe_ok = probe_ok && init_ok
	if init_ok {
		probe_ok = probe_ok && at_pump_idle(&s)
	}
	if init_ok && probe_ok {
		view, found := rich.playback(&store, id)
		probe_ok = found && view.state == .Ready && view.rate == 10 && view.duration_ms == 1000 &&
			view.position_slot == 0 && view.last_slot == 9 && !view.last_slot_exact &&
			mp.snapshot(&s).phase == .Idle
	}
	check(probe_ok, "audio tail: video probe")
	if !probe_ok {
		joined = at_teardown(&s, &store, &buf, session_live)
		if joined || !session_live {
			free(counter)
			delete(at_path)
		}
		return
	}

	// Final pixels: direct provider drain outside the counting wrapper,
	// including an immediate sticky EOF when opened at slot 10.
	final_ok := true
	ident := identity_map(10)
	r0 := run_stream(real_src, at_path, info, 0, ident, PERM_R0)
	final_ok = at_run_ok(r0, 0, 10) && final_ok
	delete(r0.got)
	r10 := run_stream(real_src, at_path, info, 10, ident, PERM_R0)
	final_ok = at_run_ok(r10, 10, 10) && final_ok
	delete(r10.got)
	delete(ident)
	first_gen: u64 = 0
	if final_ok {
		final_ok, first_gen = at_seek_ended(&s, &store, id, true)
	}
	check(final_ok, "audio tail: final pixels")
	if !final_ok {
		joined = at_teardown(&s, &store, &buf, session_live)
		if joined || !session_live {
			free(counter)
			delete(at_path)
		}
		return
	}

	// Cached seek: same seek again, exact end already known on entry, with
	// a strictly advanced request generation. The open log is read only
	// after a successful dispose and join.
	cached_ok, second_gen := at_seek_ended(&s, &store, id, false)
	cached_ok = cached_ok && second_gen > first_gen
	joined = at_teardown(&s, &store, &buf, session_live)
	if joined {
		cached_ok = cached_ok && !counter.overflow && counter.count == 2 &&
			counter.opens[0] == 9 && counter.opens[1] == 9
		free(counter)
		delete(at_path)
	} else {
		cached_ok = false
		if !session_live {
			delete(at_path)
		}
	}
	check(cached_ok, "audio tail: cached seek")
}
