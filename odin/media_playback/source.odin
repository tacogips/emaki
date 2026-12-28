package media_playback

// Frame-source contract shared by the deterministic scheduler, the session and
// providers. Nothing here imports a provider, a GPU API or a UI toolkit.

import "../rich"

Error :: enum u8 {
	None,
	Path,
	Metadata,
	Unsupported,
	Probe,
	Open,
	Decode,
	Truncated,
	Discontinuity,
	Overflow,
	Allocation,
	Protocol,
	Cancelled,
	No_Frames,
	Invalid_Element,
	Missing_FFmpeg,
	Missing_FFprobe,
}

// error_text returns a static UTF-8 description. Provider text is never borrowed.
error_text :: proc(e: Error) -> string {
	switch e {
	case .None:
		return ""
	case .Path:
		return "invalid video path"
	case .Metadata:
		return "invalid video metadata"
	case .Unsupported:
		return "unsupported video"
	case .Probe:
		return "video probe failed"
	case .Open:
		return "video open failed"
	case .Decode:
		return "video decode failed"
	case .Truncated:
		return "video truncated"
	case .Discontinuity:
		return "video frame discontinuity"
	case .Overflow:
		return "video size or time overflow"
	case .Allocation:
		return "video allocation failed"
	case .Protocol:
		return "video protocol violation"
	case .Cancelled:
		return "video cancelled"
	case .No_Frames:
		return "no video frames"
	case .Invalid_Element:
		return "invalid video element"
	case .Missing_FFmpeg:
		return "ffmpeg not found: needed for this video"
	case .Missing_FFprobe:
		return "ffprobe not found: needed for this video"
	}
	return "video error"
}

Info :: struct {
	w, h, rate:  u32,
	duration_ms: u64,
}

// Output selects the frame grid. Absent fields follow the oriented natural size
// or the provider's nominal rate. Explicit zero is invalid.
Output :: struct {
	w, h, rate: rich.Opt(u32),
}

FRAME_LIMIT :: 64 * 1024 * 1024
MAX_PATH_BYTES :: 4096

// The native handle is borrowed from the provider until release_frame.
// Its lease token is separate and must never be used as the image handle.
Frame_Kind :: enum u8 { RGBA, Native }
Native_Handle :: distinct rawptr
Native_Format :: enum u8 { Invalid, Shared_BGRA8 }
Alpha :: enum u8 { Unknown, Opaque }
Fallback_Reason :: enum u8 { None, Requested, Transform, Opacity, Extended, Missing_Surface }

Native_Image :: struct {
	handle: Native_Handle,
	format: Native_Format,
	alpha: Alpha,
	size_bytes: u64,
	surface: bool,
}

Display_Stamp :: struct {
	session_id: u64,
	id: Identity,
	sequence, slot: u64,
}

// A frame owns exactly one lease. Only its tagged representation is readable.
Frame :: struct {
	slot, pts_ms: u64,
	w, h:         u32,
	stride:       int,
	bytes:        []u8,
	token:        rawptr,
	release:      proc(token: rawptr),
	kind:         Frame_Kind,
	native:       Native_Image,
	stamp:        Display_Stamp,
	reason:       Fallback_Reason,
	size_bytes, backing_serial, emission_id: u64,
}

validate_payload :: proc(f: Frame, w, h: u32) -> Error {
	if f.release == nil {return .Protocol}
	if f.w != w || f.h != h {return .Metadata}
	row, total, err := layout(w, h)
	if err != .None {return err}
	if u8(f.reason) > u8(Fallback_Reason.Missing_Surface) {return .Metadata}
	if f.kind == .RGBA {
		if f.native != (Native_Image{}) || f.stride != row || len(f.bytes) != total ||
		   (f.size_bytes != 0 && f.size_bytes != u64(total)) {
			return .Metadata
		}
		return .None
	}
	if f.kind != .Native || raw_data(f.bytes) != nil || len(f.bytes) != 0 ||
	   f.native.handle == nil || f.native.format != .Shared_BGRA8 ||
	   f.native.alpha != .Opaque || !f.native.surface || f.reason != .None ||
	   f.size_bytes != f.native.size_bytes {
		return .Metadata
	}
	if f.stride <= 0 {return .Metadata}
	if f.size_bytes > u64(max(int)) {return .Overflow}
	return native_layout(u64(w), u64(h), u64(f.stride), f.size_bytes)
}

// Cancel is an opaque job-local token; see cancel.odin.
Cancel :: struct {
	impl: rawptr,
}

// Interrupt wakes one blocked provider call cooperatively. `signal` may run on
// any thread and must be callable repeatedly; it only publishes cancellation
// (a local read can finish after a signal). `release` drops the retained
// reference once. Neither callback touches the native reader.
Interrupt :: struct {
	ctx:     rawptr,
	signal:  proc(ctx: rawptr),
	release: proc(ctx: rawptr),
}

Item_Kind :: enum u8 {
	Invalid,
	Frame,
	EOF,
	Cancelled,
	Failure,
}

Item :: struct {
	kind:  Item_Kind,
	frame: Frame,
	err:   Error,
}

Stream :: struct {
	ctx:   rawptr,
	next:  proc(ctx: rawptr, c: ^Cancel) -> Item,
	close: proc(ctx: rawptr),
}

// Source callbacks are serialized per decoder. A successful open owes one close.
Source :: struct {
	ctx:   rawptr,
	probe: proc(ctx: rawptr, path: string, out: Output, c: ^Cancel) -> (Info, Error),
	open:  proc(ctx: rawptr, path: string, info: Info, start_slot: u64, c: ^Cancel) -> (Stream, Error),
}

// release_frame consumes and zeroes a frame. Safe on a zero frame.
release_frame :: proc(f: ^Frame) {
	if f == nil {
		return
	}
	rel := f.release
	tok := f.token
	f^ = {}
	if rel != nil {
		rel(tok)
	}
}

// source_valid checks that every callback is present.
source_valid :: proc(s: Source) -> bool {
	return s.probe != nil && s.open != nil
}

// output_valid rejects explicit zeros and partial dimensions.
output_valid :: proc(o: Output) -> Error {
	if o.w.present != o.h.present {
		return .Metadata
	}
	if o.w.present && (o.w.value == 0 || o.h.value == 0) {
		return .Metadata
	}
	if o.rate.present && o.rate.value == 0 {
		return .Metadata
	}
	if o.w.present {
		_, _, err := layout(o.w.value, o.h.value)
		if err != .None {
			return err
		}
	}
	return .None
}

// info_check is the independent session-side validation of a probe result.
info_check :: proc(i: Info, out: Output) -> Error {
	if i.w == 0 || i.h == 0 || i.rate == 0 {
		return .Metadata
	}
	if out.w.present && (out.w.value != i.w || out.h.value != i.h) {
		return .Metadata
	}
	if out.rate.present && out.rate.value != i.rate {
		return .Metadata
	}
	_, _, err := layout(i.w, i.h)
	return err
}
