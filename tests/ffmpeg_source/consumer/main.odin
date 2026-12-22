#+build darwin
package main

// External user of odin/ffmpeg_source through the existing source injection
// boundary: ffmpeg_source.source -> media_playback.session_init -> bind.
//
// usage: consumer FFMPEG FFPROBE VIDEO   (all absolute paths)
// VIDEO is a 1 s, 10 Hz, 16x16 clip.

import "core:fmt"
import "core:os"
import "core:thread"
import "core:time"
import ff "../../../odin/ffmpeg_source"
import mp "../../../odin/media_playback"
import "../../../odin/rich"

foreign import libc "system:System"

@(default_calling_convention = "c")
foreign libc {
	@(link_name = "waitpid")
	c_waitpid :: proc(pid: i32, status: ^i32, options: i32) -> i32 ---
}

check :: proc(ok: bool, name: string) {
	if !ok {
		fmt.eprintfln("FFMPEG CONSUMER FAIL %s", name)
		os.exit(1)
	}
	fmt.printfln("FFMPEG CONSUMER PASS %s", name)
}

pump_idle :: proc(s: ^mp.Session) -> bool {
	start := time.tick_now()
	for time.tick_since(start) < 20 * time.Second {
		_ = mp.pump(s)
		if mp.snapshot(s).phase == .Idle {
			return true
		}
		time.sleep(time.Millisecond)
	}
	return false
}

Join :: struct {
	s:    ^mp.Session,
	kind: mp.Status_Kind,
}

join_proc :: proc(data: rawptr) {
	j := cast(^Join)data
	for {
		j.kind = mp.join_destroy(j.s).kind
		if j.kind != .Busy {
			return
		}
		time.sleep(time.Millisecond)
	}
}

main :: proc() {
	if len(os.args) != 4 {
		os.exit(2)
	}
	provider: ff.Provider // stable until join_destroy returns
	src, source_error := ff.source(&provider, os.args[1], os.args[2], context.allocator)
	check(source_error == .None, "source")

	store: rich.Rich_Store
	rich.store_init(&store)
	text: rich.Text_Buffer
	check(rich.buffer_init(&text, "clip") == .None, "buffer")
	metrics := rich.clamp_metrics(320, 200, 200)
	id, append_error := rich.append_element(&store, &text, .Block, rich.Video{src = os.args[3]}, metrics)
	check(append_error == .None, "video element")

	session: mp.Session
	check(mp.session_init(&session, src, {}, context.allocator) == .None, "session_init")
	check(mp.bind(&session, &store, id) == .None, "bind")
	check(pump_idle(&session), "probe")
	check(mp.play(&session).kind == .OK, "play")
	check(pump_idle(&session), "playback ends")
	view, found := rich.playback(&store, id)
	check(found && view.state == .Ended && view.position_slot == 9 && view.last_slot_exact, "natural end")

	held, held_status := mp.acquire_frame(&session)
	check(held_status.kind == .OK, "acquire")
	check(held.slot == 9 && held.pts_ms == 900 && held.stride == 64 && len(held.bytes) == 1024, "final frame")

	mp.dispose(&session)
	rich.buffer_destroy(&text)
	rich.store_destroy(&store)
	job := Join{s = &session}
	worker := thread.create_and_start_with_data(&job, join_proc)
	check(worker != nil, "join thread")
	time.sleep(5 * time.Millisecond)
	mp.release_frame(&held) // the last reader is done
	thread.join(worker)
	thread.destroy(worker)
	check(job.kind == .OK, "join_destroy")

	counts := ff.stats(&provider)
	check(counts.spawned >= 2 && counts.spawned == counts.reaped && counts.unresolved == 0, "every child reaped")
	check(counts.pipes_opened == counts.pipes_closed, "every pipe closed")
	check(counts.interrupts_registered == counts.interrupts_released, "interrupts balanced")
	status: i32
	check(c_waitpid(-1, &status, 1) == -1, "no child remains")
	fmt.println("FFMPEG CONSUMER OK")
}
