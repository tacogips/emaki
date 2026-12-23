#+build darwin
#+test
package ffmpeg_source

// Shared test support. Every environment input is required; a missing one fails
// the test. Tests run on one thread so descriptor deltas are meaningful.

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strconv"
import "core:sys/posix"
import "core:testing"
import "core:time"
import mp "../media_playback"

foreign import test_libc "system:System"

@(default_calling_convention = "c")
foreign test_libc {
	@(link_name = "truncate")
	c_truncate :: proc(path: cstring, length: i64) -> i32 ---
	@(link_name = "symlink")
	c_symlink :: proc(target: cstring, path: cstring) -> i32 ---
}

resize_file :: proc(path: string, length: i64) -> bool {
	buf: [PATH_BUF]u8
	c, ok := cpath(&buf, path)
	return ok && c_truncate(c, length) == 0
}

link_file :: proc(target, path: string) -> bool {
	from, to: [PATH_BUF]u8
	a, a_ok := cpath(&from, target)
	b, b_ok := cpath(&to, path)
	return a_ok && b_ok && c_symlink(a, b) == 0
}

make_fifo :: proc(path: string) -> bool {
	buf: [PATH_BUF]u8
	c, ok := cpath(&buf, path)
	return ok && posix.mkfifo(c, {.IRUSR, .IWUSR, .IXUSR}) == .OK
}

set_mode :: proc(path: string, mode: posix.mode_t) -> bool {
	buf: [PATH_BUF]u8
	c, ok := cpath(&buf, path)
	return ok && posix.chmod(c, mode) == .OK
}

env :: proc(t: ^testing.T, name: string) -> string {
	v := os.get_env(name, context.temp_allocator)
	testing.expectf(t, v != "", "required environment %s is missing", name)
	return v
}

// script writes a child script and clears its earlier markers.
script :: proc(t: ^testing.T, name, text: string) -> string {
	path := fmt.tprintf("%s/%s.mkv", env(t, "FFMPEG_SOURCE_WORK"), name)
	_ = os.remove(fmt.tprintf("%s.ready", path))
	_ = os.remove(fmt.tprintf("%s.pid", path))
	_ = os.remove(fmt.tprintf("%s.argv", path))
	err := os.write_entire_file_from_string(path, text)
	testing.expect(t, err == nil, "cannot write child script")
	return path
}

child_source :: proc(t: ^testing.T, p: ^Provider) -> mp.Source {
	child := env(t, "FFMPEG_SOURCE_CHILD")
	src, e := source(p, child, child, context.allocator)
	testing.expect_value(t, e, mp.Error.None)
	return src
}

real_source :: proc(t: ^testing.T, p: ^Provider) -> mp.Source {
	src, e := source(p, env(t, "FFMPEG_SOURCE_FFMPEG"), env(t, "FFMPEG_SOURCE_FFPROBE"), context.allocator)
	testing.expect_value(t, e, mp.Error.None)
	return src
}

wait_file :: proc(t: ^testing.T, path: string) -> bool {
	start := time.tick_now()
	for time.tick_since(start) < 10 * time.Second {
		if os.exists(path) {
			return true
		}
		time.sleep(time.Millisecond)
	}
	testing.expectf(t, false, "no child evidence at %s", path)
	return false
}

// wait_pid waits for the complete PID marker. The file can exist while still empty.
wait_pid :: proc(t: ^testing.T, path: string) -> (int, bool) {
	pid_path := fmt.tprintf("%s.pid", path)
	start := time.tick_now()
	for time.tick_since(start) < 10 * time.Second {
		data, err := os.read_entire_file_from_path(pid_path, context.temp_allocator)
		if err == nil {
			if pid, ok := strconv.parse_int(string(data)); ok && pid > 1 {
				return pid, true
			}
		}
		time.sleep(time.Millisecond)
	}
	testing.expectf(t, false, "no child pid at %s", pid_path)
	return 0, false
}

// expect_reaped is independent process evidence: waiting on the recorded child
// PID must report that no such child remains.
expect_reaped :: proc(t: ^testing.T, path: string) {
	pid, found := wait_pid(t, path)
	if !found {
		return
	}
	status: i32
	testing.expect_value(t, c_waitpid(i32(pid), &status, WNOHANG), i32(-1))
}

open_descriptors :: proc() -> int {
	F_GETFD :: i32(1)
	n := 0
	for fd in 0 ..< 1024 {
		if c_fcntl(i32(fd), F_GETFD) >= 0 {
			n += 1
		}
	}
	return n
}

balanced :: proc(t: ^testing.T, p: ^Provider, loc := #caller_location) {
	s := stats(p)
	testing.expect_value(t, s.spawned, s.reaped, loc = loc)
	testing.expect_value(t, s.pipes_opened, s.pipes_closed, loc = loc)
	testing.expect_value(t, s.interrupts_registered, s.interrupts_released, loc = loc)
	testing.expect_value(t, s.unresolved, u64(0), loc = loc)
}

new_cancel :: proc(t: ^testing.T) -> ^mp.Cancel {
	c, e := mp.cancel_new(context.allocator)
	testing.expect_value(t, e, mp.Error.None)
	return c
}

latch :: proc(c: ^mp.Cancel) {
	mp.cancel_latch(c)
	mp.service_claim(c)
}

small_info :: proc(w: u32 = 2, h: u32 = 2) -> mp.Info {
	return {w = w, h = h, rate = 10, duration_ms = 1000}
}

open_stream :: proc(t: ^testing.T, src: mp.Source, path: string, info: mp.Info, start: u64 = 0) -> mp.Stream {
	stream, e := src.open(src.ctx, path, info, start, nil)
	testing.expect_value(t, e, mp.Error.None)
	return stream
}

// expect_frame reads one frame and returns it for the caller to release.
expect_frame :: proc(t: ^testing.T, stream: mp.Stream, slot: u64, c: ^mp.Cancel = nil, loc := #caller_location) -> mp.Frame {
	item := stream.next(stream.ctx, c)
	testing.expect_value(t, item.kind, mp.Item_Kind.Frame, loc = loc)
	testing.expect_value(t, item.err, mp.Error.None, loc = loc)
	testing.expect_value(t, item.frame.slot, slot, loc = loc)
	return item.frame
}

expect_terminal :: proc(t: ^testing.T, stream: mp.Stream, kind: mp.Item_Kind, err: mp.Error, c: ^mp.Cancel = nil, loc := #caller_location) {
	item := stream.next(stream.ctx, c)
	testing.expect_value(t, item.kind, kind, loc = loc)
	testing.expect_value(t, item.err, err, loc = loc)
	testing.expect(t, item.frame.release == nil, "terminal item owns a frame", loc = loc)
	mp.release_frame(&item.frame)
}

// Frames are full copies held independently of the stream.
read_all :: proc(t: ^testing.T, src: mp.Source, path: string, info: mp.Info, start: u64) -> [dynamic]mp.Frame {
	frames := make([dynamic]mp.Frame)
	stream := open_stream(t, src, path, info, start)
	if stream.next == nil {
		return frames
	}
	defer stream.close(stream.ctx)
	for len(frames) < 1000 {
		item := stream.next(stream.ctx, nil)
		if item.kind != .Frame {
			testing.expect_value(t, item.kind, mp.Item_Kind.EOF)
			testing.expect_value(t, item.err, mp.Error.None)
			return frames
		}
		testing.expect_value(t, mp.validate_payload(item.frame, info.w, info.h), mp.Error.None)
		testing.expect_value(t, item.frame.slot, start + u64(len(frames)))
		pts, _ := mp.grid_ms(item.frame.slot, info.rate)
		testing.expect_value(t, item.frame.pts_ms, pts)
		append(&frames, item.frame)
	}
	testing.expect(t, false, "stream did not end")
	return frames
}

free_frames :: proc(frames: ^[dynamic]mp.Frame) {
	for &f in frames {
		mp.release_frame(&f)
	}
	delete(frames^)
}

same_bytes :: proc(a, b: []u8) -> bool {
	if len(a) != len(b) {
		return false
	}
	for v, i in a {
		if b[i] != v {
			return false
		}
	}
	return true
}

filled :: proc(bytes: []u8, v: u8) -> bool {
	for b in bytes {
		if b != v {
			return false
		}
	}
	return len(bytes) > 0
}

// Fail_Alloc refuses allocations after `remaining` successes.
Fail_Alloc :: struct {
	backing:   runtime.Allocator,
	remaining: int,
}

fail_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	location := #caller_location,
) -> (
	[]byte,
	runtime.Allocator_Error,
) {
	f := cast(^Fail_Alloc)data
	if mode == .Alloc || mode == .Alloc_Non_Zeroed {
		if f.remaining == 0 {
			return nil, .Out_Of_Memory
		}
		f.remaining -= 1
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, location)
}
