#+build darwin
package avfoundation

// AVFoundation local-file provider. See ../formats.md for the format and
// mapping contract. Per-stream state lives in Stream_State; the decoder
// serializes probe, open, next and close.

import mp ".."
import "base:intrinsics"
import "base:runtime"
import "core:strings"

MAX_LIVE_BACKINGS :: 4

// source returns the provider. It has no global state besides the balance counter.
source :: proc() -> mp.Source {
	return mp.Source{ctx = nil, probe = probe_proc, open = open_proc}
}

// ---------------------------------------------------------------------------
// Converted frame backing: shared by every frame emitted for one sample.

Shared :: struct {
	refs:  int, // stream + live backings
	live:  int, // live backings
	alloc: runtime.Allocator,
}

Backing :: struct {
	bytes:  []u8,
	refs:   int,
	shared: ^Shared,
	alloc:  runtime.Allocator,
}

@(private)
shared_unref :: proc(s: ^Shared) {
	if intrinsics.atomic_sub(&s.refs, 1) == 1 {
		a := s.alloc
		free(s, a)
	}
}

// backing_release is the Frame.release callback: atomic and nonblocking apart
// from freeing through the session's thread-safe allocator.
@(private)
backing_release :: proc(token: rawptr) {
	b := cast(^Backing)token
	if intrinsics.atomic_sub(&b.refs, 1) == 1 {
		sh := b.shared
		a := b.alloc
		delete(b.bytes, a)
		free(b, a)
		intrinsics.atomic_sub(&sh.live, 1)
		shared_unref(sh)
	}
}

// ---------------------------------------------------------------------------
// Track metadata

Meta :: struct {
	nw, nh:      u32,
	rot:         Rotation,
	fps:         f64,
	duration_ms: u64,
	start:       Rat, // track start, subtracted from every sample time
}

// load_asset returns autoreleased objects; the caller must hold a pool.
@(private)
load_asset :: proc(path: string) -> (asset, track: rawptr, meta: Meta, err: mp.Error) {
	if e := validate_path(path); e != .None {
		return nil, nil, {}, e
	}
	cpath, cerr := strings.clone_to_cstring(path)
	if cerr != nil {
		return nil, nil, {}, .Allocation
	}
	defer delete(cpath)
	if !is_regular_file(cpath) {
		return nil, nil, {}, .Path
	}
	url := file_url(cpath)
	if url == nil {
		return nil, nil, {}, .Path
	}
	opts := mutable_dict()
	dict_set(opts, nsstring("AVURLAssetReferenceRestrictionsKey"), nsnumber(0xFFFF))
	asset = send2(cls("AVURLAsset"), "URLAssetWithURL:options:", url, opts)
	if asset == nil {
		return nil, nil, {}, .Open
	}
	if send_b(asset, "hasProtectedContent") {
		return nil, nil, {}, .Unsupported
	}
	tracks := send1(asset, "tracksWithMediaType:", nsstring("vide"))
	if tracks == nil || send_u64(tracks, "count") == 0 {
		return nil, nil, {}, .Probe
	}
	track = send1_u64(tracks, "objectAtIndex:", 0)
	if track == nil {
		return nil, nil, {}, .Probe
	}

	size := send_size(track, "naturalSize")
	if !(size.w >= 1 && size.h >= 1 && size.w <= 16384 && size.h <= 16384) {
		return nil, nil, {}, .Metadata
	}
	meta.nw = u32(size.w)
	meta.nh = u32(size.h)
	if f64(meta.nw) != size.w || f64(meta.nh) != size.h {
		return nil, nil, {}, .Metadata
	}
	xf := send_xform(track, "preferredTransform")
	rot, rerr := classify_transform(xf.a, xf.b, xf.c, xf.d, xf.tx, xf.ty)
	if rerr != .None {
		return nil, nil, {}, rerr
	}
	meta.rot = rot
	meta.fps = f64(send_f32(track, "nominalFrameRate"))

	rng := send_range(track, "timeRange")
	start, serr := cmtime_to_rat(rng.start.value, rng.start.timescale, rng.start.flags)
	if serr != .None {
		return nil, nil, {}, serr
	}
	meta.start = start
	dur, derr := cmtime_to_rat(rng.duration.value, rng.duration.timescale, rng.duration.flags)
	if derr != .None {
		// Only a missing track duration falls back to the asset duration.
		ad := send_time(asset, "duration")
		dur, derr = cmtime_to_rat(ad.value, ad.timescale, ad.flags)
		if derr != .None {
			return nil, nil, {}, derr
		}
	}
	ms, merr := rat_to_ms(dur)
	if merr != .None {
		return nil, nil, {}, merr
	}
	meta.duration_ms = ms
	return asset, track, meta, .None
}

@(private)
probe_proc :: proc(ctx: rawptr, path: string, out: mp.Output, c: ^mp.Cancel) -> (mp.Info, mp.Error) {
	pool_scope()
	if mp.cancelled(c) {
		return {}, .Cancelled
	}
	if e := mp.output_valid(out); e != .None {
		return {}, e
	}
	_, _, meta, err := load_asset(path)
	if err != .None {
		return {}, err
	}
	if mp.cancelled(c) {
		return {}, .Cancelled
	}
	ow, oh := oriented_size(meta.nw, meta.nh, meta.rot)
	info: mp.Info
	info.w, info.h = ow, oh
	if out.w.present {
		info.w, info.h = out.w.value, out.h.value
	}
	rate, rerr := nominal_rate(meta.fps, out.rate.value, out.rate.present)
	if rerr != .None {
		return {}, rerr
	}
	info.rate = rate
	info.duration_ms = meta.duration_ms
	if _, _, le := mp.layout(info.w, info.h); le != .None {
		return {}, le
	}
	return info, .None
}

// ---------------------------------------------------------------------------
// Stream

Stream_State :: struct {
	alloc:       runtime.Allocator,
	asset:       rawptr,
	reader:      rawptr,
	output:      rawptr,
	info:        mp.Info,
	nw, nh:      u32,
	rot:         Rotation,
	start:       Rat,
	sel:         Selector,
	token:       ^mp.Cancel,
	intr:        mp.Interrupt,
	shared:      ^Shared,
	held:        rawptr, // retained CMSampleBuffer awaiting its end time
	conv:        ^Backing, // converted pixels of the sample being emitted
	emit_next:   u64,
	emit_left:   u64,
	finishing:   bool,
	eof:         bool,
	failed:      mp.Error,
}

@(private)
intr_signal :: proc(ctx: rawptr) {
	pool_scope()
	send(ctx, "cancelReading")
}

@(private)
intr_release :: proc(ctx: rawptr) {
	pool_scope()
	release_obj(ctx)
}

@(private)
open_proc :: proc(
	ctx: rawptr,
	path: string,
	info: mp.Info,
	start_slot: u64,
	c: ^mp.Cancel,
) -> (
	mp.Stream,
	mp.Error,
) {
	pool_scope()
	if info.w == 0 || info.h == 0 || info.rate == 0 {
		return {}, .Metadata
	}
	if _, _, le := mp.layout(info.w, info.h); le != .None {
		return {}, le
	}
	asset, track, meta, err := load_asset(path)
	if err != .None {
		return {}, err
	}
	reader := send2(cls("AVAssetReader"), "assetReaderWithAsset:error:", asset, nil)
	if reader == nil {
		return {}, .Open
	}
	settings := mutable_dict()
	dict_set(settings, kCVPixelBufferPixelFormatTypeKey, nsnumber(i64(PIXEL_FORMAT_BGRA)))
	output := send2(cls("AVAssetReaderTrackOutput"), "assetReaderTrackOutputWithTrack:outputSettings:", track, settings)
	if output == nil || !send1_b(reader, "canAddOutput:", output) {
		return {}, .Open
	}
	send1(reader, "addOutput:", output)

	alloc := context.allocator
	st, aerr := new(Stream_State, alloc)
	if aerr != nil {
		return {}, .Allocation
	}
	sh, serr := new(Shared, alloc)
	if serr != nil {
		free(st, alloc)
		return {}, .Allocation
	}
	sh.refs = 1
	sh.alloc = alloc
	st.alloc = alloc
	st.shared = sh
	st.info = info
	st.nw, st.nh, st.rot, st.start = meta.nw, meta.nh, meta.rot, meta.start
	st.sel = sel_init(info.rate, start_slot)
	st.token = c
	st.asset = retain_obj(asset)
	st.reader = retain_obj(reader)
	st.output = retain_obj(output)

	if !send_b(reader, "startReading") {
		destroy_state(st)
		return {}, .Open
	}

	// One retained interrupt registered before any blocking read. Registration
	// consumes it even when cancellation was already latched.
	h := mp.Interrupt {
		ctx     = retain_obj(reader),
		signal  = intr_signal,
		release = intr_release,
	}
	st.intr = h
	if rerr := mp.register_interrupt(c, h); rerr == .Protocol {
		st.intr = {}
		destroy_state(st)
		return {}, .Open
	}
	return mp.Stream{ctx = st, next = stream_next, close = stream_close}, .None
}

@(private)
release_conv :: proc(st: ^Stream_State) {
	if st.conv != nil {
		backing_release(st.conv)
		st.conv = nil
	}
}

@(private)
destroy_state :: proc(st: ^Stream_State) {
	release_obj(st.held)
	release_conv(st)
	release_obj(st.output)
	release_obj(st.reader)
	release_obj(st.asset)
	sh := st.shared
	a := st.alloc
	free(st, a)
	shared_unref(sh)
}

@(private)
stream_close :: proc(ctx: rawptr) {
	pool_scope()
	st := cast(^Stream_State)ctx
	// Unregister and drain every interrupt before releasing the reader.
	mp.unregister_interrupt(st.token, st.intr)
	send(st.reader, "cancelReading")
	destroy_state(st)
}

// convert_held converts the held sample into a fresh backing.
@(private)
convert_held :: proc(st: ^Stream_State) -> mp.Error {
	release_conv(st)
	img := CMSampleBufferGetImageBuffer(st.held)
	if img == nil {
		return .Decode
	}
	if CVPixelBufferGetPixelFormatType(img) != PIXEL_FORMAT_BGRA || CVPixelBufferIsPlanar(img) != 0 {
		return .Unsupported
	}
	w := u64(CVPixelBufferGetWidth(img))
	h := u64(CVPixelBufferGetHeight(img))
	if w != u64(st.nw) || h != u64(st.nh) {
		return .Unsupported
	}
	stride := u64(CVPixelBufferGetBytesPerRow(img))
	size := u64(CVPixelBufferGetDataSize(img))
	if stride > u64(max(int)) || size > u64(max(int)) {
		return .Overflow
	}
	if le := mp.native_layout(w, h, stride, size); le != .None {
		return le
	}
	_, total, oe := mp.layout(st.info.w, st.info.h)
	if oe != .None {
		return oe
	}
	if intrinsics.atomic_load(&st.shared.live) >= MAX_LIVE_BACKINGS {
		return .Allocation
	}
	bytes, berr := make([]u8, total, st.alloc)
	if berr != nil {
		return .Allocation
	}
	if CVPixelBufferLockBaseAddress(img, LOCK_READ_ONLY) != 0 {
		delete(bytes, st.alloc)
		return .Decode
	}
	base := CVPixelBufferGetBaseAddress(img)
	cerr := mp.Error.Decode
	if base != nil {
		src := ([^]u8)(base)[:int(size)]
		cerr = convert_frame(src, st.nw, st.nh, int(stride), st.rot, st.info.w, st.info.h, bytes)
	}
	CVPixelBufferUnlockBaseAddress(img, LOCK_READ_ONLY)
	if cerr != .None {
		delete(bytes, st.alloc)
		return cerr
	}
	b, nerr := new(Backing, st.alloc)
	if nerr != nil {
		delete(bytes, st.alloc)
		return .Allocation
	}
	b.bytes = bytes
	b.refs = 1
	b.shared = st.shared
	b.alloc = st.alloc
	intrinsics.atomic_add(&st.shared.live, 1)
	intrinsics.atomic_add(&st.shared.refs, 1)
	st.conv = b
	return .None
}

// end_time is the exclusive end of the held sample: its positive duration or
// one grid interval from its time.
@(private)
end_time :: proc(st: ^Stream_State) -> (Rat, mp.Error) {
	d := CMSampleBufferGetDuration(st.held)
	if dr, e := cmtime_to_rat(d.value, d.timescale, d.flags); e == .None && dr.num > 0 {
		return rat_add(st.sel.held, dr)
	}
	return rat_add(st.sel.held, Rat{1, i128(st.info.rate)})
}

// queue_run converts the held sample and schedules its slots when count > 0.
@(private)
queue_run :: proc(st: ^Stream_State, first, count: u64) -> mp.Error {
	if count == 0 {
		return .None
	}
	if e := convert_held(st); e != .None {
		return e
	}
	st.emit_next = first
	st.emit_left = count
	return .None
}

@(private)
fetch :: proc(st: ^Stream_State, c: ^mp.Cancel) -> mp.Error {
	sample := own_obj(send(st.output, "copyNextSampleBuffer"))
	if sample == nil {
		status := send_i64(st.reader, "status")
		switch status {
		case 2: // completed
			if st.held != nil {
				end, ee := end_time(st)
				if ee != .None {
					return ee
				}
				first, count, se := sel_finish(&st.sel, end)
				if se != .None {
					return se
				}
				if qe := queue_run(st, first, count); qe != .None {
					return qe
				}
				release_obj(st.held)
				st.held = nil
			}
			st.finishing = true
			return .None
		case 4: // cancelled
			if mp.cancelled(c) {
				return .Cancelled
			}
			return .Decode
		case:
			return .Decode // failed, or unexplained nil while reading
		}
	}
	pt := CMSampleBufferGetPresentationTimeStamp(sample)
	pts, pe := cmtime_to_rat(pt.value, pt.timescale, pt.flags)
	if pe != .None {
		release_obj(sample)
		return pe
	}
	norm, ne := rat_sub(pts, st.start)
	if ne != .None {
		release_obj(sample)
		return ne
	}
	first, count, se := sel_push(&st.sel, norm)
	if se != .None {
		release_obj(sample)
		return se
	}
	if qe := queue_run(st, first, count); qe != .None {
		release_obj(sample)
		return qe
	}
	release_obj(st.held)
	st.held = sample
	return .None
}

@(private)
failure :: proc(e: mp.Error) -> mp.Item {
	if e == .Cancelled {
		return mp.Item{kind = .Cancelled}
	}
	return mp.Item{kind = .Failure, err = e}
}

@(private)
stream_next :: proc(ctx: rawptr, c: ^mp.Cancel) -> mp.Item {
	pool_scope()
	st := cast(^Stream_State)ctx
	for {
		if st.failed != .None {
			return failure(st.failed)
		}
		if st.eof {
			return mp.Item{kind = .EOF} // sticky
		}
		if mp.cancelled(c) {
			return mp.Item{kind = .Cancelled}
		}
		if st.emit_left > 0 {
			slot := st.emit_next
			st.emit_left -= 1
			if st.emit_left > 0 {
				st.emit_next += 1
			}
			pts, _ := mp.grid_ms(slot, st.info.rate)
			b := st.conv
			intrinsics.atomic_add(&b.refs, 1)
			row, _, _ := mp.layout(st.info.w, st.info.h)
			return mp.Item {
				kind = .Frame,
				frame = mp.Frame {
					slot = slot,
					pts_ms = pts,
					w = st.info.w,
					h = st.info.h,
					stride = row,
					bytes = b.bytes,
					token = b,
					release = backing_release,
				},
			}
		}
		if st.finishing {
			release_conv(st)
			st.eof = true
			continue
		}
		// Each fetch runs in its own pool so decoded samples never accumulate.
		e: mp.Error
		{
			pool_scope()
			e = fetch(st, c)
		}
		if e == .Cancelled {
			return mp.Item{kind = .Cancelled}
		}
		if e != .None {
			st.failed = e
			release_obj(st.held)
			st.held = nil
			release_conv(st)
		}
	}
}
