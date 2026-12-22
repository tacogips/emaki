#+build darwin
package main

// External replay of odin/ffmpeg_source/stream.qnt through the public Source
// and Stream callbacks and public cancellation, over the local child.
//
// Only op and arg reach the implementation. Every compared value is observed
// from returned items, frames, the token, provider counters and waitpid.
//
// check.py builds this package in an isolated tree after generating
// stream_*.gen.odin from raven.model.json.

import "core:fmt"
import "core:os"
import ff "../../../odin/ffmpeg_source"
import mp "../../../odin/media_playback"
import q "../../../quint-odin"

foreign import libc "system:System"

@(default_calling_convention = "c")
foreign libc {
	@(link_name = "waitpid")
	c_waitpid :: proc(pid: i32, status: ^i32, options: i32) -> i32 ---
}

State :: struct {
	provider: ff.Provider,
	src:      mp.Source,
	stream:   mp.Stream,
	open:     bool,
	finished: bool, // a terminal item was returned by the current stream
	c:        ^mp.Cancel,
	held:     [dynamic]mp.Frame,
	item:     string,
	slot:     i64,
}

apply_init :: proc(s: ^State, a: Action) -> bool {
	if a.op != "init" {
		return false
	}
	child := os.get_env("FFMPEG_SOURCE_CHILD", context.temp_allocator)
	src, e := ff.source(&s.provider, child, child, context.allocator)
	if e != .None {
		return false
	}
	s.src = src
	s.held = make([dynamic]mp.Frame)
	s.item, s.slot = "none", -1
	return true
}

close_stream :: proc(s: ^State) {
	if s.open {
		s.stream.close(s.stream.ctx)
		s.open = false
		s.finished = false
		mp.cancel_free(s.c)
		s.c = nil
	}
}

next_item :: proc(s: ^State) -> bool {
	if !s.open {
		return false
	}
	it := s.stream.next(s.stream.ctx, s.c)
	switch it.kind {
	case .Frame:
		s.item, s.slot = "frame", i64(it.frame.slot)
		append(&s.held, it.frame)
		return it.err == .None
	case .EOF:
		s.item = "eof"
	case .Cancelled:
		s.item = "cancelled"
	case .Failure:
		#partial switch it.err {
		case .Truncated:
			s.item = "truncated"
		case .Decode:
			s.item = "decode"
		case:
			return false
		}
	case .Invalid:
		return false
	}
	s.finished = true
	return true
}

apply_step :: proc(s: ^State, a: Action) -> bool {
	s.item, s.slot = "none", -1
	switch a.op {
	case "open":
		if s.open {
			return false
		}
		code := a.arg
		dir := os.get_env("FFMPEG_SOURCE_REPLAY_DIR", context.temp_allocator)
		path := fmt.tprintf("%s/case.mkv", dir)
		script := fmt.tprintf("frames %d %d %d 2 2\n", (code / 100) % 10, (code / 10) % 10, code % 10)
		if os.write_entire_file_from_string(path, script) != nil {
			return false
		}
		c, ce := mp.cancel_new(context.allocator)
		if ce != .None {
			return false
		}
		info := mp.Info{w = 2, h = 2, rate = 10, duration_ms = 1000}
		stream, e := s.src.open(s.src.ctx, path, info, u64(code / 1000), c)
		if e != .None {
			mp.cancel_free(c)
			return false
		}
		s.stream, s.c, s.open = stream, c, true
	case "next":
		return next_item(s)
	case "cancel":
		if !s.open {
			return false
		}
		mp.cancel_latch(s.c)
		mp.service_claim(s.c)
	case "release":
		if len(s.held) == 0 {
			return false
		}
		mp.release_frame(&s.held[0])
		ordered_remove(&s.held, 0)
	case "close":
		if !s.open {
			return false
		}
		close_stream(s)
	case:
		return false
	}
	return true
}

compare :: proc(s: ^State, expected: Expected, diffs: ^[dynamic]q.Field_Diff) -> bool {
	e := expected.s
	phase := "Idle"
	if s.open {
		phase = "Done" if s.finished else "Open"
	}
	ok := q.check_field(diffs, "s.phase", e.phase, phase)
	ok = q.check_field(diffs, "s.item", e.item, s.item) && ok
	ok = q.check_field(diffs, "s.slot", e.slot, s.slot) && ok
	ok = q.check_field(diffs, "s.cancelled", e.cancelled, s.open && mp.cancelled(s.c)) && ok

	held := make([]i64, len(s.held), context.temp_allocator)
	intact := true
	for f, i in s.held {
		held[i] = i64(f.slot)
		pts, _ := mp.grid_ms(f.slot, 10)
		intact = intact && f.pts_ms == pts && len(f.bytes) == 16
		for b in f.bytes {
			intact = intact && b == u8(f.slot + 1)
		}
	}
	ok = q.check_list(diffs, "s.held", e.held, held) && ok
	ok = q.check_field(diffs, "held bytes intact", true, intact) && ok

	counts := ff.stats(&s.provider)
	ok = q.check_field(diffs, "s.spawned", e.spawned, i64(counts.spawned)) && ok
	ok = q.check_field(diffs, "s.reaped", e.reaped, i64(counts.reaped)) && ok
	ok = q.check_field(diffs, "unresolved", u64(0), counts.unresolved) && ok
	// Waiting is only safe once the provider claims nothing is outstanding.
	if counts.spawned == counts.reaped {
		status: i32
		ok = q.check_field(diffs, "no child", i32(-1), c_waitpid(-1, &status, 1)) && ok
	}
	return ok
}

action_name :: proc(a: Action) -> string {
	return a.op
}

cleanup :: proc(s: ^State) {
	close_stream(s)
	for &f in s.held {
		mp.release_frame(&f)
	}
	delete(s.held)
}

main :: proc() {
	driver := q.Driver(State, Expected, Action) {
		name            = "ffmpeg_stream",
		decode_action   = decode_action,
		decode_expected = decode_expected,
		apply_init      = apply_init,
		apply_step      = apply_step,
		compare         = compare,
		action_name     = action_name,
		cleanup         = cleanup,
	}
	os.exit(q.run_cli(driver))
}
