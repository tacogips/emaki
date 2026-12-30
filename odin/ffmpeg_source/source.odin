#+build darwin
package ffmpeg_source

// Opt-in media_playback.Source over operator supplied ffmpeg and ffprobe
// executables. Input is a local file. Nothing is searched on PATH.

import "base:runtime"
import "core:fmt"
import "core:sync"
import "core:time"
import mp "../media_playback"

@(private)
CALL_TIMEOUT :: 10 * time.Second
@(private)
REAP_TIMEOUT :: 2 * time.Second
@(private)
PROBE_LIMIT :: 64 * 1024

// Stats are cumulative. After every stream is closed spawned equals reaped,
// pipes_opened equals pipes_closed, interrupts balance and unresolved is zero.
Stats :: struct {
	spawned, reaped:                              u64,
	pipes_opened, pipes_closed:                   u64,
	interrupts_registered, interrupts_released:   u64,
	unresolved:                                   u64,
}

// Provider is configuration owned by the caller. Keep it unchanged and at one
// address while any Source, session or stream made from it is alive.
Provider :: struct {
	ffmpeg, ffprobe:            [mp.MAX_PATH_BYTES]u8,
	ffmpeg_len, ffprobe_len:    int,
	allocator:                  runtime.Allocator, // must be thread safe
	call_timeout, reap_timeout: time.Duration,
	input:                      Input,
	size_limit:                 i64,
	memory_limit:               u64,
	counters:                   Stats,
}

// source validates both executables and returns a Source borrowing p. Streams
// and frames are allocated with a, which must outlive the last release.
source :: proc(p: ^Provider, ffmpeg_path, ffprobe_path: string, a: runtime.Allocator, input := Input.Matroska) -> (mp.Source, mp.Error) {
	if p == nil || a.procedure == nil || (input != .Matroska && input != .Common) {
		return {}, .Protocol
	}
	if !tool_path_ok(ffmpeg_path) || !tool_path_ok(ffprobe_path) {
		return {}, .Path
	}
	p^ = {}
	p.ffmpeg_len = copy(p.ffmpeg[:], ffmpeg_path)
	p.ffprobe_len = copy(p.ffprobe[:], ffprobe_path)
	p.allocator = a
	p.input = input
	p.size_limit = VIDEO_LIMIT
	if input == .Common {
		p.size_limit = COMMON_VIDEO_LIMIT
		p.memory_limit = COMMON_MEMORY_LIMIT
	}
	p.call_timeout = CALL_TIMEOUT
	p.reap_timeout = REAP_TIMEOUT
	// lifetime: the caller owns p until every session and stream closes.
	return mp.Source{ctx = p, probe = source_probe, open = source_open}, .None
}

stats :: proc(p: ^Provider) -> Stats {
	return Stats {
		spawned = sync.atomic_load(&p.counters.spawned),
		reaped = sync.atomic_load(&p.counters.reaped),
		pipes_opened = sync.atomic_load(&p.counters.pipes_opened),
		pipes_closed = sync.atomic_load(&p.counters.pipes_closed),
		interrupts_registered = sync.atomic_load(&p.counters.interrupts_registered),
		interrupts_released = sync.atomic_load(&p.counters.interrupts_released),
		unresolved = sync.atomic_load(&p.counters.unresolved),
	}
}

// ---------------------------------------------------------------------------
// Cancellation

// The interrupt only publishes a flag. The owner observes it within one slice.
@(private)
Flag :: struct {
	signalled: bool,
	provider:  ^Provider,
}

@(private = "file")
flag_signal :: proc(ctx: rawptr) {
	f := cast(^Flag)ctx
	sync.atomic_store(&f.signalled, true)
}

@(private = "file")
flag_release :: proc(ctx: rawptr) {
	f := cast(^Flag)ctx
	sync.atomic_add(&f.provider.counters.interrupts_released, 1)
}

@(private = "file")
handle_of :: proc(f: ^Flag) -> mp.Interrupt {
	return mp.Interrupt{ctx = f, signal = flag_signal, release = flag_release}
}

// arm returns Read_More when blocking work may start. A Protocol rejection has
// already consumed the handle. Every other result owes one disarm.
@(private = "file")
arm :: proc(p: ^Provider, c: ^mp.Cancel, f: ^Flag) -> Verdict {
	f^ = Flag {
		provider = p,
	}
	if c == nil {
		return .Read_More
	}
	sync.atomic_add(&p.counters.interrupts_registered, 1)
	e := mp.register_interrupt(c, handle_of(f))
	if e == .None {
		return .Read_More
	}
	return .Cancelled if e == .Cancelled else .Protocol
}

// disarm drains accepted and latched registrations before f is reclaimed.
@(private = "file")
disarm :: proc(c: ^mp.Cancel, f: ^Flag, armed: Verdict) {
	if c != nil && armed != .Protocol {
		mp.unregister_interrupt(c, handle_of(f))
	}
}

@(private = "file")
stop_requested :: proc(c: ^mp.Cancel, f: ^Flag) -> bool {
	return sync.atomic_load(&f.signalled) || mp.cancelled(c)
}

// ---------------------------------------------------------------------------
// Probe

@(private = "file")
probe_read :: proc(p: ^Provider, child: ^Child, c: ^mp.Cancel, f: ^Flag, scratch: []u8, got: ^int) -> Probe_Verdict {
	start := time.tick_now()
	read_error := false
	for {
		v := probe_decision(
			stop_requested(c, f),
			got^ == len(scratch),
			read_error,
			child.fd < 0,
			time.tick_since(start) >= p.call_timeout,
			child.exit,
		)
		if v != .Cancelled && child_over_memory(p, child) {
			return .Overflow
		}
		if v != .Read_More {
			return v
		}
		read_error = child_step(p, child, scratch, got)
	}
}

@(private = "file")
source_probe :: proc(ctx: rawptr, path: string, out: mp.Output, c: ^mp.Cancel) -> (mp.Info, mp.Error) {
	p := cast(^Provider)ctx
	if mp.cancelled(c) {
		return {}, .Cancelled
	}
	if e := mp.output_valid(out); e != .None {
		return {}, e
	}
	if !video_path_ok(path, p.size_limit) {
		return {}, .Path
	}
	// One spare byte detects output beyond the limit.
	scratch, merr := make([]u8, PROBE_LIMIT + 1, p.allocator)
	if merr != nil {
		return {}, .Allocation
	}
	defer delete(scratch, p.allocator)

	args: Args
	args_push(&args, string(p.ffprobe[:p.ffprobe_len]), "-v", "error")
	input_args(&args, p.input)
	entries := "stream=width,height,avg_frame_rate,duration:format=duration"
	if p.input == .Common {
		entries = "stream=width,height,avg_frame_rate,duration:format=duration:stream_side_data=rotation"
	}
	args_push(&args, "-select_streams", "v:0", "-show_entries", entries, "-of", "json", "-i", path)
	child, spawned := child_spawn(p, &args)
	if !spawned {
		return {}, .Probe
	}
	flag: Flag
	armed := arm(p, c, &flag)
	verdict := Probe_Verdict.Read_More
	got := 0
	if armed == .Read_More {
		verdict = probe_read(p, &child, c, &flag, scratch, &got)
	}
	disarm(c, &flag, armed)
	child_terminate(p, &child)

	if armed == .Protocol {
		return {}, .Protocol
	}
	if armed == .Cancelled || verdict == .Cancelled || mp.cancelled(c) {
		return {}, .Cancelled
	}
	if verdict == .Overflow {
		return {}, .Overflow
	}
	if verdict != .Parse {
		return {}, .Probe
	}
	return resolve_info(scratch[:got], out, p.input)
}

// ---------------------------------------------------------------------------
// Stream

@(private)
Stream_State :: struct {
	provider:  ^Provider,
	allocator: runtime.Allocator,
	child:     Child,
	flag:      Flag,
	w, h:      u32,
	rate:      u32,
	row, size: int,
	slot:      u64,
	delivered: u64,
	cap:       u64,
	pending:   Verdict, // terminal result owed after the last complete frame
	done:      bool,
}

@(private = "file")
Token :: struct {
	allocator: runtime.Allocator,
	bytes:     []u8,
}

// A token never refers to the stream or the provider, so frames outlive both.
@(private = "file")
frame_release :: proc(token: rawptr) {
	t := cast(^Token)token
	a := t.allocator
	delete(t.bytes, a)
	free(t, a)
}

@(private = "file")
source_open :: proc(ctx: rawptr, path: string, info: mp.Info, start_slot: u64, c: ^mp.Cancel) -> (mp.Stream, mp.Error) {
	p := cast(^Provider)ctx
	if mp.cancelled(c) {
		return {}, .Cancelled
	}
	if info.w == 0 || info.h == 0 || info.rate == 0 {
		return {}, .Metadata
	}
	row, size, layout_error := mp.layout(info.w, info.h)
	if layout_error != .None {
		return {}, layout_error
	}
	if start_slot > u64(max(i64)) {
		return {}, .Overflow
	}
	if !video_path_ok(path, p.size_limit) {
		return {}, .Path
	}
	s, merr := new(Stream_State, p.allocator)
	if merr != nil {
		return {}, .Allocation
	}
	// lifetime: the caller owns p until this stream closes.
	s^ = Stream_State {
		provider  = p,
		allocator = p.allocator,
		w         = info.w,
		h         = info.h,
		rate      = info.rate,
		row       = row,
		size      = size,
		slot      = start_slot,
		cap       = frame_cap(size),
	}

	fps_buf, trim_buf, seek_buf: [64]u8
	filter_buf: [256]u8
	fps := fmt.bprintf(fps_buf[:], "fps=%d:round=up", info.rate)
	skip := start_slot
	args: Args
	args_push(&args, string(p.ffmpeg[:p.ffmpeg_len]), "-nostdin", "-v", "error")
	input_args(&args, p.input)
	if p.input == .Common {
		fps = fmt.bprintf(fps_buf[:], "fps=%d:round=up:start_time=0", info.rate)
		seconds: u64
		seconds, skip = seek_plan(start_slot, info.rate)
		if seconds > 0 {
			args_push(&args, "-ss", fmt.bprintf(seek_buf[:], "%d", seconds))
		}
	}
	trim := fmt.bprintf(trim_buf[:], "trim=start_frame=%d", skip)
	filter := fmt.bprintf(filter_buf[:], "%s,%s,setpts=PTS-STARTPTS,scale=%d:%d", fps, trim, info.w, info.h)
	args_push(
		&args,
		"-i", path,
		"-map", "0:v:0",
		"-an",
		"-vf", filter,
		"-fps_mode", "cfr",
		"-f", "rawvideo",
		"-pix_fmt", "rgba",
		"pipe:1",
	)
	child, spawned := child_spawn(p, &args)
	if !spawned {
		free(s, p.allocator)
		return {}, .Open
	}
	s.child = child
	if mp.cancelled(c) {
		child_terminate(p, &s.child)
		free(s, p.allocator)
		return {}, .Cancelled
	}
	// lifetime: the returned stream owns s until stream_close.
	return mp.Stream{ctx = s, next = stream_next, close = stream_close}, .None
}

@(private = "file")
finish :: proc(s: ^Stream_State, v: Verdict) -> mp.Item {
	child_terminate(s.provider, &s.child)
	s.done = true
	return terminal_item(v)
}

@(private = "file")
frame_read :: proc(s: ^Stream_State, c: ^mp.Cancel, dst: []u8) -> Verdict {
	p := s.provider
	start := time.tick_now()
	excess := s.delivered >= s.cap
	// At the limit one byte separates a clean end from surplus output.
	target := dst[:1] if excess else dst
	got := 0
	read_error := false
	for {
		v := read_decision(
			Read_Facts {
				cancelled = stop_requested(c, &s.flag),
				excess = excess,
				read_error = read_error,
				over_memory = child_over_memory(p, &s.child),
				eof = s.child.fd < 0,
				timed_out = time.tick_since(start) >= p.call_timeout,
				got = got,
				want = len(target),
				exit = s.child.exit,
			},
		)
		if v != .Read_More {
			return v
		}
		read_error = child_step(p, &s.child, target, &got)
	}
}

@(private = "file")
stream_next :: proc(ctx: rawptr, c: ^mp.Cancel) -> mp.Item {
	s := cast(^Stream_State)ctx
	if s.done {
		return {kind = .EOF}
	}
	if s.pending != .Read_More {
		return finish(s, s.pending)
	}
	if mp.cancelled(c) {
		return finish(s, .Cancelled)
	}
	token, token_error := new(Token, s.allocator)
	if token_error != nil {
		return finish(s, .Allocation)
	}
	bytes, bytes_error := make([]u8, s.size, s.allocator)
	if bytes_error != nil {
		free(token, s.allocator)
		return finish(s, .Allocation)
	}
	token^ = Token{s.allocator, bytes}

	armed := arm(s.provider, c, &s.flag)
	verdict := armed
	if armed == .Read_More {
		verdict = frame_read(s, c, bytes)
	}
	disarm(c, &s.flag, armed)
	// Cancellation observed before the transfer wins.
	if verdict == .Frame && stop_requested(c, &s.flag) {
		verdict = .Cancelled
	}
	pts, pts_error := mp.grid_ms(s.slot, s.rate)
	if verdict == .Frame && pts_error != .None {
		verdict = .Overflow
	}
	if verdict != .Frame {
		frame_release(token)
		return finish(s, verdict)
	}

	frame := mp.Frame {
		slot    = s.slot,
		pts_ms  = pts,
		w       = s.w,
		h       = s.h,
		stride  = s.row,
		bytes   = bytes,
		token   = token,
		release = frame_release,
	}
	s.delivered += 1
	next, next_error := mp.next_slot(s.slot)
	if next_error != .None {
		s.pending = .Overflow
	} else {
		s.slot = next
	}
	return {kind = .Frame, frame = frame}
}

@(private = "file")
stream_close :: proc(ctx: rawptr) {
	s := cast(^Stream_State)ctx
	child_terminate(s.provider, &s.child)
	a := s.allocator
	free(s, a)
}
