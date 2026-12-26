#+build darwin
#+test
package ffmpeg_source

// Process behavior against the compiled local child. Every test checks the
// counters, and tests with a child also check its PID independently.

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:thread"
import "core:time"
import mp "../media_playback"
import "../rich"

VALID_PROBE :: `{"streams":[{"width":2,"height":2,"avg_frame_rate":"10/1","duration":"1.000"}]}`

// Real filesystem entries decide each case, including what a link points to.
@(test)
test_path_metadata :: proc(t: ^testing.T) {
	child := env(t, "FFMPEG_SOURCE_CHILD")
	work := env(t, "FFMPEG_SOURCE_WORK")
	at :: proc(dir, name: string) -> string {
		path := fmt.tprintf("%s/metadata-%s", dir, name)
		_ = os.remove(path)
		return path
	}

	tool := at(work, "tool-link")
	testing.expect(t, link_file(child, tool), "cannot link the child")
	testing.expect(t, tool_path_ok(tool), "linked executable rejected")

	plain := at(work, "plain")
	testing.expect(t, os.write_entire_file_from_string(plain, "x") == nil)
	testing.expect(t, set_mode(plain, {.IRUSR, .IWUSR}), "cannot clear execute bits")
	testing.expect(t, !tool_path_ok(plain), "tool without execute access accepted")
	testing.expect(t, video_path_ok(plain), "one byte video rejected")

	video := at(work, "video-link")
	testing.expect(t, link_file(plain, video), "cannot link the video")
	testing.expect(t, video_path_ok(video), "linked video rejected")

	broken := at(work, "broken-link")
	testing.expect(t, link_file("/nonexistent/target", broken), "cannot make a broken link")
	testing.expect(t, !tool_path_ok(broken) && !video_path_ok(broken), "broken link accepted")

	directory := at(work, "directory-link")
	testing.expect(t, link_file(work, directory), "cannot link the directory")
	testing.expect(t, !tool_path_ok(work) && !video_path_ok(work), "directory accepted")
	testing.expect(t, !tool_path_ok(directory) && !video_path_ok(directory), "linked directory accepted")

	fifo := at(work, "fifo")
	testing.expect(t, make_fifo(fifo), "cannot make a FIFO")
	testing.expect(t, !tool_path_ok(fifo) && !video_path_ok(fifo), "FIFO accepted")

	sized := at(work, "sized")
	testing.expect(t, os.write_entire_file_from_string(sized, "") == nil)
	testing.expect(t, !video_path_ok(sized), "empty video accepted")
	for size in ([?]i64{1, 1 << 30}) {
		testing.expect(t, resize_file(sized, size), "cannot make a sparse file")
		testing.expectf(t, video_path_ok(sized), "size %d rejected", size)
	}
	testing.expect(t, resize_file(sized, 1 << 30 + 1), "cannot make a sparse file")
	testing.expect(t, !video_path_ok(sized), "oversized video accepted")
	_ = os.remove(sized)
}

@(test)
test_paths_rejected :: proc(t: ^testing.T) {
	p: Provider
	child := env(t, "FFMPEG_SOURCE_CHILD")
	work := env(t, "FFMPEG_SOURCE_WORK")
	for bad in ([?]string{"", "ffmpeg", work, "/dev/null", "/nonexistent/ffmpeg", "http://localhost/ffmpeg"}) {
		_, e := source(&p, bad, child, context.allocator)
		testing.expectf(t, e == .Path, "ffmpeg path %q gave %v", bad, e)
		_, pe := source(&p, child, bad, context.allocator)
		testing.expectf(t, pe == .Path, "ffprobe path %q gave %v", bad, pe)
	}
	src := child_source(t, &p)
	empty := script(t, "empty", "")
	fifo_like := "/dev/zero"
	nul := "/tmp/a\x00b"
	long := strings.repeat("a", mp.MAX_PATH_BYTES, context.temp_allocator)
	bad_paths := [?]string {
		"relative.mkv",
		"file:///tmp/a.mkv",
		"http://localhost/a.mkv",
		work,
		empty,
		fifo_like,
		nul,
		"/nonexistent/a.mkv",
		"/\xff\xfe",
		fmt.tprintf("/%s", long),
	}
	for path in bad_paths {
		_, pe := src.probe(src.ctx, path, {}, nil)
		testing.expectf(t, pe == .Path, "probe %q gave %v", path, pe)
		_, oe := src.open(src.ctx, path, small_info(), 0, nil)
		testing.expectf(t, oe == .Path, "open %q gave %v", path, oe)
	}
	oversized := script(t, "oversized", "")
	// Exactly 1 GiB is admitted. Checked without a child, which would read it all.
	testing.expect(t, resize_file(oversized, 1 << 30), "cannot make a sparse file")
	testing.expect(t, video_path_ok(oversized), "exact size limit rejected")
	testing.expect(t, resize_file(oversized, 1 << 30 + 1), "cannot make a sparse file")
	_, big := src.open(src.ctx, oversized, small_info(), 0, nil)
	testing.expect_value(t, big, mp.Error.Path)
	_ = os.remove(oversized)

	good := script(t, "args", "stall\n")
	_, zero := src.open(src.ctx, good, mp.Info{w = 0, h = 2, rate = 1}, 0, nil)
	testing.expect_value(t, zero, mp.Error.Metadata)
	_, wide := src.open(src.ctx, good, mp.Info{w = 4096, h = 4097, rate = 1}, 0, nil)
	testing.expect_value(t, wide, mp.Error.Overflow)
	_, far := src.open(src.ctx, good, small_info(), u64(max(i64)) + 1, nil)
	testing.expect_value(t, far, mp.Error.Overflow)
	testing.expect_value(t, stats(&p).spawned, u64(0))
}

@(test)
test_child_probe_and_argv :: proc(t: ^testing.T) {
	p: Provider
	src := child_source(t, &p)
	// Metacharacters reach the tool as one literal argument.
	path := script(t, "meta $(x);'\"%d:[1] *", fmt.tprintf("probe\n%s", VALID_PROBE))
	before := open_descriptors()
	info, e := src.probe(src.ctx, path, {}, nil)
	testing.expect_value(t, e, mp.Error.None)
	testing.expect_value(t, info, mp.Info{w = 2, h = 2, rate = 10, duration_ms = 1000})
	expect_argv(
		t,
		path,
		{
			"-v", "error", "-protocol_whitelist", "file", "-f", "matroska", "-select_streams", "v:0",
			"-show_entries", "stream=width,height,avg_frame_rate,duration:format=duration",
			"-of", "json", "-i", path,
		},
	)
	expect_reaped(t, path)

	decode := script(t, "argv decode", "frames 0 0 0 2 2\n")
	stream := open_stream(t, src, decode, mp.Info{w = 7, h = 5, rate = 12, duration_ms = 1}, 9)
	expect_terminal(t, stream, .EOF, .None)
	stream.close(stream.ctx)
	expect_argv(
		t,
		decode,
		{
			"-nostdin", "-v", "error", "-protocol_whitelist", "file", "-f", "matroska", "-i", decode,
			"-map", "0:v:0", "-an", "-vf",
			"fps=12:round=up,trim=start_frame=9,setpts=PTS-STARTPTS,scale=7:5",
			"-fps_mode", "cfr", "-f", "rawvideo", "-pix_fmt", "rgba", "pipe:1",
		},
	)
	expect_reaped(t, decode)
	balanced(t, &p)
	testing.expect_value(t, open_descriptors(), before)
}

expect_argv :: proc(t: ^testing.T, path: string, want: []string) {
	data, err := os.read_entire_file_from_path(fmt.tprintf("%s.argv", path), context.temp_allocator)
	testing.expect(t, err == nil, "no argv evidence")
	expected := strings.builder_make(context.temp_allocator)
	for arg in want {
		strings.write_string(&expected, arg)
		strings.write_byte(&expected, '\n')
	}
	testing.expect_value(t, string(data), strings.to_string(expected))
}

@(test)
test_probe_limits :: proc(t: ^testing.T) {
	p: Provider
	src := child_source(t, &p)
	pad :: proc(total: int) -> string {
		spaces := strings.repeat(" ", total - len(VALID_PROBE), context.temp_allocator)
		return fmt.tprintf("probe\n%s%s", VALID_PROBE, spaces)
	}
	exact := script(t, "probe-exact", pad(PROBE_LIMIT))
	_, e := src.probe(src.ctx, exact, {}, nil)
	testing.expect_value(t, e, mp.Error.None)
	expect_reaped(t, exact)
	over := script(t, "probe-over", pad(PROBE_LIMIT + 1))
	_, oe := src.probe(src.ctx, over, {}, nil)
	testing.expect_value(t, oe, mp.Error.Overflow)
	expect_reaped(t, over)
	huge := script(t, "probe-huge", pad(4 * PROBE_LIMIT))
	start := time.tick_now()
	_, he := src.probe(src.ctx, huge, {}, nil)
	testing.expect_value(t, he, mp.Error.Overflow)
	testing.expect(t, time.tick_since(start) < 3 * time.Second)
	expect_reaped(t, huge)

	failed := script(t, "probe-failed", fmt.tprintf("probefail\n%s", VALID_PROBE))
	_, fe := src.probe(src.ctx, failed, {}, nil)
	testing.expect_value(t, fe, mp.Error.Probe)
	expect_reaped(t, failed)
	malformed := script(t, "probe-malformed", "probe\nnot json")
	_, me := src.probe(src.ctx, malformed, {}, nil)
	testing.expect_value(t, me, mp.Error.Probe)
	balanced(t, &p)
}

@(test)
test_child_frames :: proc(t: ^testing.T) {
	p: Provider
	src := child_source(t, &p)
	before := open_descriptors()
	path := script(t, "frames", "frames 3 0 0 2 2\n")
	all := read_all(t, src, path, small_info(), 0)
	testing.expect_value(t, len(all), 3)
	for f, i in all {
		testing.expect(t, filled(f.bytes, u8(i + 1)), "frame bytes")
		testing.expect_value(t, len(f.bytes), 16)
	}
	free_frames(&all)
	expect_reaped(t, path)
	suffix := read_all(t, src, path, small_info(), 2)
	testing.expect_value(t, len(suffix), 1)
	testing.expect(t, len(suffix) == 1 && filled(suffix[0].bytes, 3), "suffix bytes")
	free_frames(&suffix)
	past := read_all(t, src, path, small_info(), 5)
	testing.expect_value(t, len(past), 0)
	free_frames(&past)

	// A frame outlives next and close. EOF repeats without further I/O.
	stream := open_stream(t, src, path, small_info())
	held := expect_frame(t, stream, 0)
	second := expect_frame(t, stream, 1)
	mp.release_frame(&second)
	third := expect_frame(t, stream, 2)
	mp.release_frame(&third)
	expect_terminal(t, stream, .EOF, .None)
	expect_terminal(t, stream, .EOF, .None)
	stream.close(stream.ctx)
	testing.expect(t, filled(held.bytes, 1), "held frame changed")
	mp.release_frame(&held)
	balanced(t, &p)
	testing.expect_value(t, open_descriptors(), before)
}

@(test)
test_child_short_and_failed :: proc(t: ^testing.T) {
	p: Provider
	src := child_source(t, &p)
	Case :: struct {
		name, script: string,
		frames:       u64,
		kind:         mp.Item_Kind,
		err:          mp.Error,
	}
	cases := [?]Case {
		{"short", "frames 1 1 0 2 2\n", 1, .Failure, .Truncated},
		{"short-failed", "frames 1 1 3 2 2\n", 1, .Failure, .Truncated},
		{"failed", "frames 2 0 3 2 2\n", 2, .Failure, .Decode},
		{"empty-failed", "frames 0 0 3 2 2\n", 0, .Failure, .Decode},
		{"empty", "frames 0 0 0 2 2\n", 0, .EOF, .None},
		{"closeexit", "closeexit\n", 0, .EOF, .None},
	}
	for c in cases {
		path := script(t, c.name, c.script)
		stream := open_stream(t, src, path, small_info())
		for slot in 0 ..< c.frames {
			f := expect_frame(t, stream, slot)
			mp.release_frame(&f)
		}
		expect_terminal(t, stream, c.kind, c.err)
		expect_terminal(t, stream, .EOF, .None)
		stream.close(stream.ctx)
		expect_reaped(t, path)
	}
	balanced(t, &p)
}

@(test)
test_child_fragmented_and_flood :: proc(t: ^testing.T) {
	p: Provider
	src := child_source(t, &p)
	path := script(t, "fragment", "fragment 3 2 2\n")
	all := read_all(t, src, path, small_info(), 0)
	testing.expect_value(t, len(all), 3)
	for f, i in all {
		testing.expect(t, filled(f.bytes, u8(i + 1)), "fragmented frame bytes")
	}
	free_frames(&all)
	flood := script(t, "flood", "flood\n")
	one := read_all(t, src, flood, small_info(), 0)
	testing.expect_value(t, len(one), 1)
	free_frames(&one)
	expect_reaped(t, flood)
	balanced(t, &p)
}

@(test)
test_child_timeouts :: proc(t: ^testing.T) {
	p: Provider
	src := child_source(t, &p)
	testing.expect_value(t, p.call_timeout, 10 * time.Second)
	testing.expect_value(t, p.reap_timeout, 2 * time.Second)
	p.call_timeout = 500 * time.Millisecond
	for mode in ([?]string{"stall", "partialstall", "trickle", "closestall"}) {
		path := script(t, fmt.tprintf("timeout-%s", mode), fmt.tprintf("%s\n", mode))
		stream := open_stream(t, src, path, small_info(16, 16))
		if !wait_file(t, fmt.tprintf("%s.ready", path)) {
			stream.close(stream.ctx)
			continue
		}
		start := time.tick_now()
		expect_terminal(t, stream, .Failure, .Decode)
		elapsed := time.tick_since(start)
		testing.expectf(t, elapsed >= 400 * time.Millisecond && elapsed < 4 * time.Second, "%s took %v", mode, elapsed)
		expect_reaped(t, path)
		stream.close(stream.ctx)
	}
	probe := script(t, "timeout-probe", "probestall\n")
	_, e := src.probe(src.ctx, probe, {}, nil)
	testing.expect_value(t, e, mp.Error.Probe)
	expect_reaped(t, probe)
	balanced(t, &p)
}

@(test)
test_cancel_before_and_between :: proc(t: ^testing.T) {
	p: Provider
	src := child_source(t, &p)
	c := new_cancel(t)
	defer mp.cancel_free(c)
	path := script(t, "cancel-between", "frames 3 0 0 2 2\n")
	stream := open_stream(t, src, path, small_info())
	held := expect_frame(t, stream, 0, c)
	latch(c)
	latch(c)
	expect_terminal(t, stream, .Cancelled, .Cancelled, c)
	expect_terminal(t, stream, .EOF, .None, c)
	stream.close(stream.ctx)
	expect_reaped(t, path)
	testing.expect(t, filled(held.bytes, 1), "held frame changed")
	mp.release_frame(&held)

	spawned := stats(&p).spawned
	_, pe := src.probe(src.ctx, path, {}, c)
	testing.expect_value(t, pe, mp.Error.Cancelled)
	_, oe := src.open(src.ctx, path, small_info(), 0, c)
	testing.expect_value(t, oe, mp.Error.Cancelled)
	testing.expect_value(t, stats(&p).spawned, spawned)

	// A token that already holds a registration is a broken registration.
	busy := new_cancel(t)
	defer mp.cancel_free(busy)
	other := mp.Interrupt{ctx = &spawned}
	testing.expect_value(t, mp.register_interrupt(busy, other), mp.Error.None)
	second := open_stream(t, src, path, small_info())
	expect_terminal(t, second, .Failure, .Protocol, busy)
	second.close(second.ctx)
	mp.unregister_interrupt(busy, other)
	balanced(t, &p)
}

Read_Job :: struct {
	stream: mp.Stream,
	c:      ^mp.Cancel,
	item:   mp.Item,
}

read_proc :: proc(j: ^Read_Job) {
	j.item = j.stream.next(j.stream.ctx, j.c)
}

@(test)
test_cancel_blocked_read :: proc(t: ^testing.T) {
	p: Provider
	src := child_source(t, &p)
	before := open_descriptors()
	for mode in ([?]string{"stall", "partialstall", "closestall", "trickle"}) {
		path := script(t, fmt.tprintf("cancel-%s", mode), fmt.tprintf("%s\n", mode))
		c := new_cancel(t)
		stream := open_stream(t, src, path, small_info(16, 16))
		job := Read_Job{stream = stream, c = c}
		// lifetime: job lives until the thread is joined below.
		th := thread.create_and_start_with_poly_data(&job, read_proc)
		if !testing.expect(t, th != nil, "thread") {
			stream.close(stream.ctx)
			mp.cancel_free(c)
			return
		}
		wait_file(t, fmt.tprintf("%s.ready", path))
		time.sleep(50 * time.Millisecond)
		start := time.tick_now()
		latch(c)
		latch(c)
		thread.join(th)
		thread.destroy(th)
		testing.expect(t, time.tick_since(start) < 3 * time.Second, "cancellation latency")
		testing.expect_value(t, job.item.kind, mp.Item_Kind.Cancelled)
		testing.expect_value(t, job.item.err, mp.Error.Cancelled)
		expect_reaped(t, path)
		stream.close(stream.ctx)
		signals, releases := mp.cancel_counts(c)
		testing.expect_value(t, releases, 1)
		testing.expect(t, signals <= 1, "signalled more than once")
		mp.cancel_free(c)
	}
	balanced(t, &p)
	testing.expect_value(t, open_descriptors(), before)
}

Probe_Job :: struct {
	src:  mp.Source,
	path: string,
	c:    ^mp.Cancel,
	err:  mp.Error,
}

probe_proc :: proc(j: ^Probe_Job) {
	_, j.err = j.src.probe(j.src.ctx, j.path, {}, j.c)
}

@(test)
test_cancel_blocked_probe :: proc(t: ^testing.T) {
	p: Provider
	src := child_source(t, &p)
	path := script(t, "cancel-probe", "probestall\n")
	c := new_cancel(t)
	defer mp.cancel_free(c)
	job := Probe_Job{src = src, path = path, c = c}
	// lifetime: job lives until the thread is joined below.
	th := thread.create_and_start_with_poly_data(&job, probe_proc)
	if !testing.expect(t, th != nil, "thread") {return}
	wait_file(t, fmt.tprintf("%s.ready", path))
	time.sleep(50 * time.Millisecond)
	start := time.tick_now()
	latch(c)
	thread.join(th)
	thread.destroy(th)
	testing.expect(t, time.tick_since(start) < 3 * time.Second, "cancellation latency")
	testing.expect_value(t, job.err, mp.Error.Cancelled)
	expect_reaped(t, path)
	balanced(t, &p)
}

@(test)
test_close_blocked_producer :: proc(t: ^testing.T) {
	p: Provider
	src := child_source(t, &p)
	before := open_descriptors()
	for mode in ([?]string{"full", "framestall", "stall"}) {
		path := script(t, fmt.tprintf("close-%s", mode), fmt.tprintf("%s\n", mode))
		info := small_info(64, 64) if mode == "full" else small_info()
		stream := open_stream(t, src, path, info)
		if mode != "stall" {
			f := expect_frame(t, stream, 0)
			mp.release_frame(&f)
		}
		wait_file(t, fmt.tprintf("%s.ready", path))
		start := time.tick_now()
		stream.close(stream.ctx)
		testing.expect(t, time.tick_since(start) < 3 * time.Second, "close latency")
		expect_reaped(t, path)
	}
	balanced(t, &p)
	testing.expect_value(t, open_descriptors(), before)
}

@(test)
test_frame_limit :: proc(t: ^testing.T) {
	p: Provider
	src := child_source(t, &p)
	for total in 2 ..= 3 {
		path := script(t, fmt.tprintf("limit-%d", total), fmt.tprintf("frames %d 0 0 2 2\n", total))
		stream := open_stream(t, src, path, small_info())
		(cast(^Stream_State)stream.ctx).cap = 2
		for slot in 0 ..< u64(2) {
			f := expect_frame(t, stream, slot)
			mp.release_frame(&f)
		}
		if total == 2 {
			expect_terminal(t, stream, .EOF, .None)
		} else {
			expect_terminal(t, stream, .Failure, .Overflow)
		}
		stream.close(stream.ctx)
		expect_reaped(t, path)
	}
	balanced(t, &p)
}

@(test)
test_allocation_failures :: proc(t: ^testing.T) {
	p: Provider
	src := child_source(t, &p)
	original := p.allocator
	before := open_descriptors()
	path := script(t, "alloc", "frames 2 0 0 2 2\n")
	fail := Fail_Alloc{backing = original, remaining = 0}
	failing := runtime.Allocator{procedure = fail_proc, data = &fail}

	p.allocator = failing
	_, pe := src.probe(src.ctx, path, {}, nil)
	testing.expect_value(t, pe, mp.Error.Allocation)
	_, oe := src.open(src.ctx, path, small_info(), 0, nil)
	testing.expect_value(t, oe, mp.Error.Allocation)
	testing.expect_value(t, stats(&p).spawned, u64(0))

	// One allocation admits the stream. The token or the pixels then fail.
	for extra in 0 ..= 1 {
		fail.remaining = 1 + extra
		_ = os.remove(fmt.tprintf("%s.pid", path))
		stream := open_stream(t, src, path, small_info())
		// The failing read kills the child at once, so record its PID first.
		wait_pid(t, path)
		expect_terminal(t, stream, .Failure, .Allocation)
		expect_terminal(t, stream, .EOF, .None)
		stream.close(stream.ctx)
		expect_reaped(t, path)
	}
	// A later failure preserves the complete frame before it.
	fail.remaining = 3
	stream := open_stream(t, src, path, small_info())
	held := expect_frame(t, stream, 0)
	expect_terminal(t, stream, .Failure, .Allocation)
	stream.close(stream.ctx)
	testing.expect(t, filled(held.bytes, 1), "held frame changed")
	mp.release_frame(&held)
	p.allocator = original
	balanced(t, &p)
	testing.expect_value(t, open_descriptors(), before)
}

@(test)
test_missing_tools :: proc(t: ^testing.T) {
	p: Provider
	work := env(t, "FFMPEG_SOURCE_WORK")
	tool := fmt.tprintf("%s/vanishing-tool", work)
	_ = os.remove(tool)
	testing.expect(t, link_file(env(t, "FFMPEG_SOURCE_CHILD"), tool), "cannot link the child")
	src, e := source(&p, tool, tool, context.allocator)
	testing.expect_value(t, e, mp.Error.None)
	path := script(t, "vanish", "stall\n")
	testing.expect(t, os.remove(tool) == nil)
	_, pe := src.probe(src.ctx, path, {}, nil)
	testing.expect_value(t, pe, mp.Error.Probe)
	_, oe := src.open(src.ctx, path, small_info(), 0, nil)
	testing.expect_value(t, oe, mp.Error.Open)
	balanced(t, &p)
}

@(test)
test_session_retirement :: proc(t: ^testing.T) {
	p: Provider
	src := child_source(t, &p)
	path := script(t, "session-stall", "session\n")
	h: Harness
	if !harness_open(t, &h, src, {}, path) {return}
	testing.expect(t, pump_idle(&h.s), "probe")
	_ = os.remove(fmt.tprintf("%s.ready", path))
	testing.expect_value(t, mp.seek_ms(&h.s, 0).kind, mp.Status_Kind.OK)
	wait_file(t, fmt.tprintf("%s.ready", path))
	time.sleep(50 * time.Millisecond)
	testing.expect_value(t, mp.cancel(&h.s).kind, mp.Status_Kind.OK)
	view, ok := rich.playback(&h.store, h.id)
	testing.expect(t, ok && view.state != .Loading, "cancel restored the row")
	_, got := mp.acquire_frame(&h.s)
	testing.expect_value(t, got.kind, mp.Status_Kind.Empty)
	start := time.tick_now()
	harness_close(t, &h)
	testing.expect(t, time.tick_since(start) < 4 * time.Second, "teardown latency")
	expect_reaped(t, path)
	balanced(t, &p)
}
