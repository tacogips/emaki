#+build darwin
package main

import mp ".."
import "../../rich"
import "../avfoundation"
import "core:os"
import "core:time"

// Model a container whose estimated duration includes 1.2 seconds of audio
// after the video. Only the probe duration changes. Decode real AVC samples
// on every open, including recovery from an empty first seek.
Tail :: struct {
	src: mp.Source,
	starts: [3]u64,
	count: int,
}

tail_probe :: proc(ctx: rawptr, path: string, output: mp.Output, token: ^mp.Cancel) -> (mp.Info, mp.Error) {
	t := (^Tail)(ctx)
	info, err := t.src.probe(t.src.ctx, path, output, token)
	if err == .None {info.duration_ms = 2200}
	return info, err
}

tail_open :: proc(ctx: rawptr, path: string, info: mp.Info, start: u64, token: ^mp.Cancel) -> (mp.Stream, mp.Error) {
	// One decode worker writes the log. The owner reads it only after join.
	t := (^Tail)(ctx)
	if t.count < len(t.starts) {t.starts[t.count] = start}
	t.count += 1
	return t.src.open(t.src.ctx, path, info, start, token)
}

tail_settle :: proc(s: ^mp.Session) -> bool {
	for _ in 0 ..< 4000 {
		mp.pump(s)
		if mp.snapshot(s).phase == .Idle {return true}
		time.sleep(5*time.Millisecond)
	}
	return false
}

tail_smoke :: proc(path: string) {
	t := Tail{src = avfoundation.source()}
	store: rich.Rich_Store
	rich.store_init(&store)
	defer rich.store_destroy(&store)
	buf: rich.Text_Buffer
	if rich.buffer_init(&buf, "x") != .None {os.exit(1)}
	defer rich.buffer_destroy(&buf)
	id, err := rich.append_element(&store, &buf, .Block, rich.Video{src = path}, rich.clamp_metrics(100,60,60))
	if err != .None {os.exit(1)}
	s: mp.Session
	src := mp.Source{ctx = &t, probe = tail_probe, open = tail_open}
	if mp.session_init(&s, src, {}, context.allocator) != .None {os.exit(1)}
	defer {
		mp.dispose(&s)
		if mp.join_destroy(&s).kind != .OK {os.exit(1)}
		check(t.count == 3 && t.starts == [3]u64{21,0,9}, "tail: opens 21 then 0 then 9")
	}
	if mp.bind(&s, &store, id) != .None || !tail_settle(&s) {os.exit(1)}
	initial, ok := rich.playback(&store, id)
	check(ok && initial.last_slot == 21 && !initial.last_slot_exact, "tail: estimated slot 21")
	for attempt in 0 ..< 2 {
		if mp.seek_ms(&s, 2200).kind != .OK || !tail_settle(&s) {os.exit(1)}
		row, found := rich.playback(&store, id)
		snap := mp.snapshot(&s)
		frame, status := mp.acquire_frame(&s)
		valid := status.kind == .OK && frame.slot == 9 && frame.pts_ms == 900 && frame_ok(frame, PERM_R0, 9)
		if status.kind == .OK {mp.release_frame(&frame)}
		valid = valid && found && row.state == .Ended && row.position_slot == 9 && row.last_slot_exact && row.last_slot == 9
		if attempt == 0 {
			check(valid && snap.recovery_count == 1, "tail: recovered frame 9 at 900 ms")
		} else {
			check(valid && snap.recovery_count == 0, "tail: cached seek to frame 9")
		}
	}
}
