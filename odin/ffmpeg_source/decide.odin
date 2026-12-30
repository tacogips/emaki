#+build darwin
package ffmpeg_source

// Pure read decisions. Nothing here performs I/O or owns memory.

import mp "../media_playback"

@(private)
DEFAULT_RATE :: u32(30)
@(private)
MAX_FRAMES :: u64(1_000_000)
@(private)
MAX_STREAM_BYTES :: u64(64) << 30

@(private)
Exit :: enum u8 {
	Running,
	Success,
	Failure,
}

@(private)
Verdict :: enum u8 {
	Read_More,
	Frame,
	EOF,
	Cancelled,
	Truncated,
	Decode,
	Overflow,
	Allocation,
	Protocol,
}

@(private)
Read_Facts :: struct {
	cancelled:  bool,
	excess:     bool, // the stream limit is reached and any further byte is surplus
	read_error: bool,
	over_memory: bool,
	eof:        bool,
	timed_out:  bool,
	got, want:  int,
	exit:       Exit,
}

// Precedence: cancellation, complete frame or surplus, memory limit, read error, short frame,
// exit status at a frame boundary, deadline.
@(private)
read_decision :: proc(f: Read_Facts) -> Verdict {
	if f.cancelled {
		return .Cancelled
	}
	if f.excess {
		if f.got > 0 {
			return .Overflow
		}
	} else if f.got == f.want {
		return .Frame
	}
	if f.over_memory {
		return .Overflow
	}
	if f.read_error {
		return .Decode
	}
	if f.eof && f.got > 0 {
		return .Truncated
	}
	if f.eof && f.exit != .Running {
		return .EOF if f.exit == .Success else .Decode
	}
	if f.timed_out {
		return .Decode
	}
	return .Read_More
}

@(private)
Probe_Verdict :: enum u8 {
	Read_More,
	Parse,
	Cancelled,
	Overflow,
	Failed,
}

@(private)
probe_decision :: proc(cancelled, surplus, read_error, eof, timed_out: bool, exit: Exit) -> Probe_Verdict {
	if cancelled {
		return .Cancelled
	}
	if surplus {
		return .Overflow
	}
	if read_error {
		return .Failed
	}
	if eof && exit != .Running {
		return .Parse if exit == .Success else .Failed
	}
	if timed_out {
		return .Failed
	}
	return .Read_More
}

// terminal_item maps a terminal verdict to the one item the caller sees.
@(private)
terminal_item :: proc(v: Verdict) -> mp.Item {
	switch v {
	case .EOF:
		return {kind = .EOF}
	case .Cancelled:
		return {kind = .Cancelled, err = .Cancelled}
	case .Truncated:
		return {kind = .Failure, err = .Truncated}
	case .Overflow:
		return {kind = .Failure, err = .Overflow}
	case .Allocation:
		return {kind = .Failure, err = .Allocation}
	case .Protocol:
		return {kind = .Failure, err = .Protocol}
	case .Decode, .Read_More, .Frame:
		return {kind = .Failure, err = .Decode}
	}
	return {kind = .Failure, err = .Decode}
}

// frame_cap is the number of frames of `size` bytes one stream may deliver.
@(private)
frame_cap :: proc(size: int) -> u64 {
	if size <= 0 {
		return 0
	}
	return min(MAX_FRAMES, MAX_STREAM_BYTES / u64(size))
}
