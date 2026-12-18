#+build darwin
package avfoundation

// AVFoundation local-file provider. See ../formats.md for the format and
// mapping contract. Per-stream state lives in Stream_State; the decoder
// serializes probe, open, next and close.

import mp ".."
import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:strings"
import "core:sync"
import "core:time"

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

when COUNTERS {
	Backing_Event :: Event
} else {
	Backing_Event :: struct {}
}

Backing :: struct {
	event: Backing_Event,
	kind: mp.Frame_Kind,
	native: mp.Native_Image,
	stride: int,
	size: u64,
	reason: mp.Fallback_Reason,
	bytes:  []u8,
	refs:   int,
	shared: ^Shared,
	alloc:  runtime.Allocator,
	diag:   ^Observed,
}

// Each emitted frame gets its own reference in addition to the run owner.
// These helpers also let replay exercise the production reference operations.
backing_emit_add :: proc(refs: ^int) {
	intrinsics.atomic_add(refs, 1)
}

backing_drop :: proc(refs: ^int) -> bool {
	return intrinsics.atomic_sub(refs, 1) == 1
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
	when COUNTERS {
		add(&counts.emission_drops)
		record(b.event, .Drop)
	}
	if b.diag != nil {diag_add(&b.diag.emission_drops)}
	unref_backing(b)
}

@(private)
unref_backing :: proc(b: ^Backing) {
	if backing_drop(&b.refs) {
		sh := b.shared
		a := b.alloc
		if b.kind == .Native {
			when COUNTERS {
				record(b.event, .Release)
				add(&counts.released)
			}
			if b.diag != nil {diag_add(&b.diag.img_releases)}
			release_obj(rawptr(b.native.handle))
		} else {
			free_pixels(b.bytes, a)
		}
		add(&counts.backings_freed)
		free(b, a)
		intrinsics.atomic_sub(&sh.live, 1)
		shared_unref(sh)
	}
}

// ---------------------------------------------------------------------------
// Track metadata

Meta :: struct {
	video_end: Rat, // exact selected track duration relative to its own start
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
	if derr == .None && dur.num > 0 {meta.video_end = dur}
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
	video_end: Rat,
	stream_id: u64,
	mode: Output_Mode,
	opaque: bool,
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
	cell:        ^Interrupt_Cell,
	diag:        ^Observed,
	owner_tid:   int,
	phase:       mp.Reader_Phase,
	shared:      ^Shared,
	held:        rawptr, // retained CMSampleBuffer awaiting its end time
	conv:        ^Backing, // converted pixels of the sample being emitted
	emit_next:   u64,
	emit_left:   u64,
	finishing:   bool,
	eof:         bool,
	failed:      mp.Error,
}

// Interrupt_Cell is a small non-native cell allocated with the stream's
// thread-safe allocator. It holds no reader, stream pointer or mutable slot
// lookup: refs start at 2 (owner plus transferred callback), the handle is
// atomic, and stop is sticky once published. Only the winning callback drop
// decrements the callback reference; the final decrement frees the cell.
Interrupt_Cell :: struct {
	refs:   int,
	handle: int, // mp.Reader_Handle as int, accessed atomically
	stop:   int,
	alloc:  runtime.Allocator,
	diag:   ^Observed,
}

@(private)
cell_handle :: proc(cell: ^Interrupt_Cell) -> mp.Reader_Handle {
	return mp.Reader_Handle(intrinsics.atomic_load(&cell.handle))
}

@(private)
cell_stopped :: proc(cell: ^Interrupt_Cell) -> bool {
	if cell == nil {
		return false
	}
	return intrinsics.atomic_load(&cell.stop) != 0
}

@(private)
cell_signal :: proc(ctx: rawptr) {
	pool_scope()
	cell := cast(^Interrupt_Cell)ctx
	if cell == nil {
		return
	}
	if cell.diag != nil {diag_add(&cell.diag.callbacks)}
	for {
		cur := cell_handle(cell)
		nxt, _ := mp.reader_callback(cur, false)
		if _, ok := intrinsics.atomic_compare_exchange_strong(&cell.handle, int(cur), int(nxt)); ok {
			if nxt != .Released {
				intrinsics.atomic_store(&cell.stop, 1)
				if cell.diag != nil {diag_add(&cell.diag.stop_published)}
			}
			break
		}
	}
}

@(private)
cell_release :: proc(ctx: rawptr) {
	pool_scope()
	cell := cast(^Interrupt_Cell)ctx
	if cell == nil {
		return
	}
	for {
		cur := cell_handle(cell)
		nxt, drop := mp.reader_callback(cur, true)
		if _, ok := intrinsics.atomic_compare_exchange_strong(&cell.handle, int(cur), int(nxt)); ok {
			if drop {
				if cell.diag != nil {diag_add(&cell.diag.handle_drops)}
				if intrinsics.atomic_sub(&cell.refs, 1) == 1 {
					a := cell.alloc
					free(cell, a)
				}
			}
			break
		}
	}
}

// cell_unref_owner drops the owner reference (never via a callback decision).
@(private)
cell_unref_owner :: proc(cell: ^Interrupt_Cell) {
	if cell == nil {
		return
	}
	a := cell.alloc
	if intrinsics.atomic_sub(&cell.refs, 1) == 1 {
		free(cell, a)
	}
}

@(private)
new_cell :: proc(alloc: runtime.Allocator, diag: ^Observed) -> (^Interrupt_Cell, bool) {
	cell, err := new(Interrupt_Cell, alloc)
	if err != nil {
		return nil, false
	}
	cell.refs = 2
	cell.handle = int(mp.Reader_Handle.Live)
	cell.alloc = alloc
	cell.diag = diag
	return cell, true
}

Output_Mode :: enum u8 { Software, Prefer_Native }

source_with_mode :: proc(mode: Output_Mode) -> mp.Source {
	switch mode {
	case .Software: return source()
	case .Prefer_Native: return {probe = probe_proc, open = open_native}
	}
	return {}
}

@(private)
open_native :: proc(ctx: rawptr, path: string, info: mp.Info, start_slot: u64, c: ^mp.Cancel) -> (mp.Stream, mp.Error) {
	return open_impl(.Prefer_Native, path, info, start_slot, c, nil)
}

@(private)
open_proc :: proc(ctx: rawptr, path: string, info: mp.Info, start_slot: u64, c: ^mp.Cancel) -> (mp.Stream, mp.Error) {
	return open_impl(.Software, path, info, start_slot, c, nil)
}

@(private)
open_impl :: proc(
	mode: Output_Mode,
	path: string,
	info: mp.Info,
	start_slot: u64,
	c: ^mp.Cancel,
	diag: ^Observed,
) -> (
	mp.Stream,
	mp.Error,
) {
	pool_scope()
	if !sample_api_ready() {return {}, .Unsupported}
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
	if fail_decoder(.Settings) {return {}, .Open}
	settings := mutable_dict()
	format := nsnumber(i64(PIXEL_FORMAT_BGRA))
	if settings == nil || format == nil || kCVPixelBufferPixelFormatTypeKey == nil {return {}, .Open}
	dict_set(settings, kCVPixelBufferPixelFormatTypeKey, format)
	if mode == .Prefer_Native && !configure_surface(settings) {return {}, .Open}
	output := send2(cls("AVAssetReaderTrackOutput"), "assetReaderTrackOutputWithTrack:outputSettings:", track, settings)
	if output == nil || !send1_b(reader, "canAddOutput:", output) {
		return {}, .Open
	}
	if mode == .Prefer_Native {disable_sample_copy(output)}
	send1_void(reader, "addOutput:", output)

	alloc := context.allocator
	if fail_decoder(.State) {return {}, .Allocation}
	st, aerr := new(Stream_State, alloc)
	if aerr != nil {
		return {}, .Allocation
	}
	if fail_decoder(.Shared) {
		free(st, alloc)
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
	st.diag = diag
	st.owner_tid = int(sync.current_thread_id())
	st.phase = .Ready
	st.shared = sh
	st.info = info
	st.mode = mode
	st.video_end = meta.video_end
	id, reserved := reserve_id()
	if !reserved {
		destroy_state(st)
		return {}, .Overflow
	}
	st.stream_id = id
	st.opaque = mode == .Prefer_Native && track_opaque(track, id)
	st.nw, st.nh, st.rot, st.start = meta.nw, meta.nh, meta.rot, meta.start
	st.sel = sel_init(info.rate, start_slot)
	st.token = c
	st.asset = retain_obj(asset)
	st.reader = retain_obj(reader)
	add(&counts.live_readers)
	st.output = retain_obj(output)

	// Allocate the cooperative interrupt cell before start; it is fully
	// initialized before its ctx is published under the token mutex.
	cell: ^Interrupt_Cell
	cok := false
	if !fail_decoder(.Cell) {cell, cok = new_cell(alloc, diag)}
	if !cok {
		destroy_state(st)
		return {}, .Allocation
	}
	st.cell = cell
	st.intr = mp.Interrupt{ctx = cell, signal = cell_signal, release = cell_release}

	if !send_b(reader, "startReading") {
		free(cell, alloc)
		st.cell = nil
		destroy_state(st)
		return {}, .Open
	}
	if diag != nil {diag_add(&diag.starts)}

	// Registration consumes the callback reference on every result. A latched
	// token accepts the registration straight into the claim slot (Cancelled)
	// and the stream is still returned; its first next reports Cancelled.
	if rerr := mp.register_interrupt(c, st.intr); rerr == .Protocol {
		rollback_started(st)
		return {}, .Open
	}
	return mp.Stream{ctx = st, next = stream_next, close = stream_close}, .None
}

@(private)
release_conv :: proc(st: ^Stream_State) {
	if st.conv != nil {
		unref_backing(st.conv)
		st.conv = nil
	}
}

@(private)
destroy_state :: proc(st: ^Stream_State) {
	drop_sample(st, st.held)
	release_conv(st)
	release_obj(st.output)
	release_obj(st.reader)
	if st.reader != nil {sub(&counts.live_readers)}
	release_obj(st.asset)
	sh := st.shared
	a := st.alloc
	free(st, a)
	shared_unref(sh)
}

// native_cancel is the only cancelReading site: owner thread, after drain,
// at most once per stream (guarded by the Destroy decision).
@(private)
native_cancel :: proc(st: ^Stream_State, reading: bool) {
	if st.reader == nil {
		return
	}
	if st.diag != nil {
		diag_add(&st.diag.cancels)
		if reading {diag_add(&st.diag.cancels_reading)}
		if intrinsics.atomic_load(&st.diag.in_read) > 0 {
			diag_add(&st.diag.cancels_in_read)
			diag_add(&st.diag.overlap)
		}
	}
	send_void(st.reader, "cancelReading")
}

// destroy_after_drain commits the Destroy decision once the interrupt is
// drained, executes its effect, drops the owner cell reference and releases
// all native objects exactly once.
@(private)
destroy_after_drain :: proc(st: ^Stream_State) {
	running := st.reader != nil && send_i64(st.reader, "status") == 1
	np, eff := mp.reader_decide(st.phase, .Destroy, true, false, true, running)
	if eff != .Release && eff != .Cancel_Release {
		fmt.eprintfln("media_playback: reader destroy refused (phase=%v effect=%v)", st.phase, eff)
		return
	}
	st.phase = np
	cell := st.cell
	st.cell = nil
	if eff == .Cancel_Release {
		native_cancel(st, running)
	}
	cell_unref_owner(cell)
	if st.diag != nil {diag_add(&st.diag.closes)}
	destroy_state(st)
}

// rollback_started closes a started but unpublished reader with the same
// close decisions; registration rejected it and released the callback
// reference synchronously, so no interrupt is outstanding.
@(private)
rollback_started :: proc(st: ^Stream_State) {
	np, eff := mp.reader_decide(st.phase, .Close, true, false, false, false)
	if eff != .Drain {
		fmt.eprintfln("media_playback: reader rollback refused (phase=%v effect=%v)", st.phase, eff)
		return
	}
	st.phase = np
	destroy_after_drain(st)
}

@(private)
stream_close :: proc(ctx: rawptr) {
	pool_scope()
	st := cast(^Stream_State)ctx
	if st == nil {
		return
	}
	// Owner check before any mutable field: a foreign close has no error
	// channel, so diagnose and refuse native access, leaving cleanup to the
	// owner (caution: never read phase/failed/eof unsynchronized here).
	if int(sync.current_thread_id()) != st.owner_tid {
		if st.diag != nil {
			diag_add(&st.diag.wrong_thread)
			diag_add(&st.diag.overlap)
		}
		fmt.eprintfln("media_playback: reader close from a foreign thread refused")
		return
	}
	np, eff := mp.reader_decide(st.phase, .Close, true, false, false, false)
	if eff != .Drain {
		fmt.eprintfln("media_playback: reader close refused (phase=%v effect=%v)", st.phase, eff)
		return
	}
	st.phase = np
	// Stop admission (Closing), then unregister and drain: after this returns
	// the callback reference is gone and no callback can touch the cell.
	mp.unregister_interrupt(st.token, st.intr)
	destroy_after_drain(st)
}

// prepare_held retains or converts the held sample into a fresh backing.
@(private)
prepare_held :: proc(st: ^Stream_State) -> mp.Error {
	release_conv(st)
	img := sample_api.image(st.held)
	if img == nil {
		return .Decode
	}
	w, h := CVPixelBufferGetWidth(img), CVPixelBufferGetHeight(img)
	planes := CVPixelBufferGetPlaneCount(img)
	if w != uintptr(st.nw) || h != uintptr(st.nh) || planes != 0 {return .Unsupported}
	stride := u64(CVPixelBufferGetBytesPerRow(img))
	size := u64(CVPixelBufferGetDataSize(img))
	left, right, top, bottom: uintptr
	CVPixelBufferGetExtendedPixels(img, &left, &right, &top, &bottom)
	surface := CVPixelBufferGetIOSurface(img) != nil
	plan := classify({
		prefer_native = st.mode == .Prefer_Native, image_present = true,
		bgra = CVPixelBufferGetPixelFormatType(img) == PIXEL_FORMAT_BGRA,
		planar = CVPixelBufferIsPlanar(img) != 0, planes = u32(planes),
		opaque = st.opaque, surface = surface,
		natural_w = st.nw, natural_h = st.nh, image_w = u32(w), image_h = u32(h),
		output_w = st.info.w, output_h = st.info.h, rotation = st.rot,
		left = u64(left), right = u64(right), top = u64(top), bottom = u64(bottom),
		pitch = stride, size = size,
	})
	if plan.err != .None {return plan.err}
	if intrinsics.atomic_load(&st.shared.live) >= MAX_LIVE_BACKINGS {return .Allocation}
	if fail_decoder(.Backing) {return .Allocation}
	b, nerr := new(Backing, st.alloc)
	if nerr != nil {return .Allocation}
	b.diag = st.diag
	when COUNTERS {
		serial, ok := reserve_id()
		if !ok {
			free(b, st.alloc)
			return .Overflow
		}
		b.event = {
			stream_id = st.stream_id, backing_serial = serial, sample = uintptr(st.held),
			image = uintptr(img), data_size = size, pitch = stride, w = st.nw, h = st.nh,
			left = u64(left), right = u64(right), top = u64(top), bottom = u64(bottom),
			fourcc = PIXEL_FORMAT_BGRA, surface = surface, reason = plan.reason,
		}
	}
	b.reason = plan.reason
	if plan.kind == .Native {
		ref := retain_obj(img)
		if ref == nil {
			free(b, st.alloc)
			return .Decode
		}
		when COUNTERS {
			add(&counts.retained)
			record(b.event, .Retain)
		}
		if st.diag != nil {diag_add(&st.diag.retains)}
		if fail_decoder(.Retain) {
			when COUNTERS {
				record(b.event, .Release)
				add(&counts.released)
			}
			if st.diag != nil {diag_add(&st.diag.img_releases)}
			release_obj(ref)
			free(b, st.alloc)
			return .Decode
		}
		b.kind = .Native
		b.stride = int(stride)
		b.size = size
		b.native = {handle = mp.Native_Handle(ref), format = .Shared_BGRA8, alpha = .Opaque, size_bytes = size, surface = true}
	} else {
		if err := convert_sample(st, b, img, stride, plan.span); err != .None {
			free(b, st.alloc)
			return err
		}
	}
	add(&counts.backings_made)
	b.refs = 1
	b.shared = st.shared
	b.alloc = st.alloc
	intrinsics.atomic_add(&st.shared.live, 1)
	intrinsics.atomic_add(&st.shared.refs, 1)
	st.conv = b
	return .None
}

@(private)
convert_sample :: proc(st: ^Stream_State, b: ^Backing, img: rawptr, stride, span: u64) -> mp.Error {
	row, total, oe := mp.layout(st.info.w, st.info.h)
	if oe != .None {return oe}
	if fail_decoder(.Pixels) {return .Allocation}
	bytes, berr := make([]u8, total, st.alloc)
	if berr != nil {
		return .Allocation
	}
	add(&counts.rgba_allocs)
	charge(&counts.rgba_live_bytes, &counts.rgba_peak_bytes, u64(total))
	if fail_decoder(.Lock) {
		free_pixels(bytes, st.alloc)
		return .Decode
	}
	add(&counts.locks)
	if CVPixelBufferLockBaseAddress(img, LOCK_READ_ONLY) != 0 {
		free_pixels(bytes, st.alloc)
		return .Decode
	}
	add(&counts.base_reads)
	base := CVPixelBufferGetBaseAddress(img)
	if fail_decoder(.Base) {base = nil}
	cerr := mp.Error.Decode
	if base != nil {
		// CoreVideo returns the active origin, not the allocation origin.
		src := ([^]u8)(base)[:int(span)]
		when COUNTERS {
			add(&counts.conversions)
			add(&counts.swizzles)
			record(b.event, .Convert)
		}
		cerr = convert_frame(src, st.nw, st.nh, int(stride), st.rot, st.info.w, st.info.h, bytes)
		if cerr == .None {add(&counts.row_copies, u64(st.info.h))}
		if fail_decoder(.Convert) {cerr = .Decode}
	}
	add(&counts.unlocks)
	rc := CVPixelBufferUnlockBaseAddress(img, LOCK_READ_ONLY)
	if (rc != 0 || fail_decoder(.Unlock)) && cerr == .None {
		cerr = .Decode
	}
	if cerr != .None {
		free_pixels(bytes, st.alloc)
		return cerr
	}
	b.bytes = bytes
	b.stride = row
	b.size = u64(total)
	return .None
}

// Some decoded buffers have no sample duration, even for constant-rate AVC.
// Use the selected track's precise range before falling back to one grid tick.
// Never substitute a rounded probe estimate or an asset-wide audio duration.
@(private)
end_time :: proc(st: ^Stream_State) -> (Rat, mp.Error) {
	d := sample_api.duration(st.held)
	duration, err := cmtime_to_rat(d.value, d.timescale, d.flags)
	if err != .None {duration = {}}
	return sample_end(st.sel.held, duration, st.video_end, st.info.rate)
}

// queue_run retains or converts the held sample and schedules its slots when count > 0.
@(private)
queue_run :: proc(st: ^Stream_State, first, count: u64) -> mp.Error {
	if count == 0 {
		return .None
	}
	if e := prepare_held(st); e != .None {
		return e
	}
	st.emit_next = first
	st.emit_left = count
	return .None
}

// copy_step performs only the native copy inside the admitted interval,
// between the guard's in_read entry and exit accounting.
@(private)
copy_step :: proc(st: ^Stream_State) -> (rawptr, mp.Error) {
	if fail_decoder(.Read) {return nil, .Decode}
	d := st.diag
	if d != nil {
		if intrinsics.atomic_add(&d.in_read, 1) != 0 {diag_add(&d.overlap)}
		if int(sync.current_thread_id()) != st.owner_tid {
			diag_add(&d.wrong_thread)
			diag_add(&d.overlap)
		}
		diag_add(&d.copy_entries)
		if _, ok := intrinsics.atomic_compare_exchange_strong(&d.hook_armed, 1, 0); ok {
			sync.sema_post(&d.hook_entered)
			for _ in 0 ..< 2000 {
				if sync.sema_wait_with_timeout(&d.hook_resume, 10 * time.Millisecond) {break}
			}
		}
	}
	if d != nil {observe_stack(d)}
	sample := own_obj(send(st.output, "copyNextSampleBuffer"))
	when COUNTERS {if sample != nil {sample_event(st, sample, .SampleIn)}}
	if d != nil {
		diag_add(&d.copy_exits)
		intrinsics.atomic_sub(&d.in_read, 1)
		if sample != nil {
			diag_add(&d.reads)
			diag_add(&d.live_samples)
		}
	}
	return sample, .None
}

// process_fetched handles an accepted copy result: nil status handling, or
// timestamp/selection/conversion of a nonnil sample.
@(private)
process_fetched :: proc(st: ^Stream_State, c: ^mp.Cancel, sample: rawptr) -> mp.Error {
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
				drop_sample(st, st.held)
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
	pt := sample_api.presentation(sample)
	pts, pe := cmtime_to_rat(pt.value, pt.timescale, pt.flags)
	if pe != .None {
		drop_sample(st, sample)
		return pe
	}
	norm, ne := rat_sub(pts, st.start)
	if ne != .None {
		drop_sample(st, sample)
		return ne
	}
	first, count, se := sel_push(&st.sel, norm)
	if se != .None {
		drop_sample(st, sample)
		return se
	}
	if qe := queue_run(st, first, count); qe != .None {
		drop_sample(st, sample)
		return qe
	}
	drop_sample(st, st.held)
	st.held = sample
	return .None
}

// guarded_fetch pairs Enter/Leave around every copy, including injected
// failure and nil. Observed cancellation at Leave wins over the returned
// sample or nil: the sample is dropped once and status/conversion skipped.
@(private)
guarded_fetch :: proc(st: ^Stream_State, c: ^mp.Cancel) -> mp.Error {
	stopped := mp.cancelled(c) || cell_stopped(st.cell)
	np, eff := mp.reader_decide(st.phase, .Enter, true, stopped, false, false)
	st.phase = np
	switch eff {
	case .Discard:
		return .Cancelled
	case .Read:
	case .Reject, .Accept, .Publish, .Drain, .Release, .Cancel_Release:
		return .Protocol
	}
	sample: rawptr
	cerr: mp.Error
	{
		pool_scope()
		sample, cerr = copy_step(st)
	}
	stopped_after := mp.cancelled(c) || cell_stopped(st.cell)
	np2, eff2 := mp.reader_decide(st.phase, .Leave, true, stopped_after, false, false)
	st.phase = np2
	if eff2 == .Discard {
		if sample != nil {
			if st.diag != nil {diag_add(&st.diag.cancelled_samples)}
			drop_sample(st, sample)
		}
		if st.diag != nil {diag_add(&st.diag.cancelled_returns)}
		return .Cancelled
	}
	if eff2 != .Accept {
		return .Protocol
	}
	if cerr != .None {
		return cerr
	}
	return process_fetched(st, c, sample)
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
	if st == nil {
		return failure(.Protocol)
	}
	// Owner and token checks use only immutable fields, before any mutable
	// stream field is read, so a foreign call cannot race the owner.
	if int(sync.current_thread_id()) != st.owner_tid {
		if st.diag != nil {
			diag_add(&st.diag.wrong_thread)
			diag_add(&st.diag.overlap)
		}
		return failure(.Protocol)
	}
	if c != st.token {
		return failure(.Protocol)
	}
	for {
		if st.failed != .None {
			return failure(st.failed)
		}
		if st.eof {
			return mp.Item{kind = .EOF} // sticky
		}
		if st.emit_left > 0 {
			stopped := mp.cancelled(c) || cell_stopped(st.cell)
			np, eff := mp.reader_decide(st.phase, .Emit, true, stopped, false, false)
			st.phase = np
			if eff == .Discard {
				if st.diag != nil {diag_add(&st.diag.cancelled_returns)}
				return mp.Item{kind = .Cancelled}
			}
			if eff != .Publish {
				st.failed = .Protocol
				return failure(.Protocol)
			}
			emission, reserved := reserve_id()
			if !reserved {
				st.failed = .Overflow
				return failure(.Overflow)
			}
			slot := st.emit_next
			st.emit_left -= 1
			if st.emit_left > 0 {
				st.emit_next += 1
			}
			pts, _ := mp.grid_ms(slot, st.info.rate)
			b := st.conv
			backing_emit_add(&b.refs)
			if st.diag != nil {diag_add(&st.diag.emissions)}
			serial: u64
			when COUNTERS {
				serial = b.event.backing_serial
				add(&counts.emissions)
				record(b.event, .Emit, emission)
			}
			return mp.Item {
				kind = .Frame,
				frame = mp.Frame {
					slot = slot,
					backing_serial = serial, emission_id = emission,
					pts_ms = pts,
					w = st.info.w,
					h = st.info.h,
					stride = b.stride,
					kind = b.kind,
					reason = b.reason,
					native = b.native,
					size_bytes = b.size,
					bytes = b.bytes,
					token = b,
					release = backing_release,
				},
			}
		}
		if st.finishing {
			if mp.cancelled(c) || cell_stopped(st.cell) {
				if st.diag != nil {diag_add(&st.diag.cancelled_returns)}
				return mp.Item{kind = .Cancelled}
			}
			release_conv(st)
			st.eof = true
			continue
		}
		// Each guarded fetch runs its copy in its own pool so decoded samples
		// never accumulate.
		e := guarded_fetch(st, c)
		if e == .Cancelled {
			return mp.Item{kind = .Cancelled}
		}
		if e != .None {
			st.failed = e
			drop_sample(st, st.held)
			st.held = nil
			release_conv(st)
		}
	}
}
