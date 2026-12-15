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

// Frame owns one lease. `release(token)` is called exactly once, thread-safe and
// nonblocking. Pixels are packed or padded RGBA with opaque alpha and are
// immutable until release.
Frame :: struct {
	slot, pts_ms: u64,
	w, h:         u32,
	stride:       int,
	bytes:        []u8,
	token:        rawptr,
	release:      proc(token: rawptr),
}

// Cancel is an opaque job-local token; see cancel.odin.
Cancel :: struct {
	impl: rawptr,
}

// Interrupt wakes one blocked provider call. `signal` may run on any thread and
// must be callable repeatedly; `release` drops the retained reference once.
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
