#+build darwin
package main

import "core:fmt"
import "core:os"
import "core:time"
import "../../rich"
import mp "../../media_playback"
import av "../../media_playback/avfoundation"
import d "../decisions"

require :: proc(ok: bool) {
	if !ok {os.exit(2)}
}

probe :: proc(ctx: rawptr, path: string, out: mp.Output, c: ^mp.Cancel) -> (mp.Info, mp.Error) {
	return {w = 1, h = 1, rate = 10, duration_ms = 100}, .None
}

open :: proc(ctx: rawptr, path: string, info: mp.Info, start: u64, c: ^mp.Cancel) -> (mp.Stream, mp.Error) {
	return {ctx = new(bool), next = next, close = close}, .None
}

close :: proc(ctx: rawptr) {free((^bool)(ctx))}
release :: proc(ctx: rawptr) {free((^[4]u8)(ctx))}

next :: proc(ctx: rawptr, c: ^mp.Cancel) -> mp.Item {
	sent := (^bool)(ctx)
	if sent^ {return {kind = .EOF}}
	sent^ = true
	buf := new([4]u8)
	return {kind = .Frame, frame = {w = 1, h = 1, stride = 4, bytes = buf[:], token = buf, release = release}}
}

pump :: proc(s: ^mp.Session) {
	for _ in 0 ..< 10000 {
		_ = mp.pump(s)
		if mp.snapshot(s).phase == .Idle {return}
		time.sleep(time.Millisecond)
	}
	require(false)
}

same_slot :: proc() {
	store: rich.Rich_Store
	rich.store_init(&store)
	defer rich.store_destroy(&store)
	buf: rich.Text_Buffer
	require(rich.buffer_init(&buf, "test") == .None)
	defer rich.buffer_destroy(&buf)
	id, e := rich.append_element(&store, &buf, .Block, rich.Video{src = "one.mov"}, rich.clamp_metrics(320,200,200))
	require(e == .None)
	s: mp.Session
	require(mp.session_init(&s, {probe = probe, open = open}, {}, context.allocator) == .None)
	require(mp.bind(&s, &store, id) == .None)
	pump(&s)
	require(mp.seek_ms(&s, 0).kind == .OK)
	pump(&s)
	frame, first := mp.acquire_frame(&s)
	require(first.kind == .OK && frame.slot == 0)
	mp.release_frame(&frame)
	require(mp.seek_ms(&s, 0).kind == .OK)
	// No pump between replacement and observation.
	stale, status := mp.acquire_frame(&s)
	if status.kind == .OK {mp.release_frame(&stale)}
	mp.dispose(&s)
	for _ in 0 ..< 10000 {
		if mp.join_destroy(&s).kind == .OK {
			fmt.println("same-slot 2 acquire", status.kind)
			return
		}
		time.sleep(time.Millisecond)
	}
	require(false)
}

main :: proc() {
	require(len(os.args) == 2)
	switch os.args[1] {
	case "surface":
		p := av.classify({
			prefer_native = true, image_present = true, bgra = true, opaque = true,
			natural_w = 2, natural_h = 2, image_w = 2, image_h = 2,
			output_w = 2, output_h = 2, pitch = 16, size = 32,
		})
		require(p.err == .None)
		fmt.println("missing-surface 1 route", p.kind)
	case "refs":
		refs := 1
		av.backing_emit_add(&refs)
		fmt.println("emit 1 refs", refs)
	case "seek": same_slot()
	case "pending":
		// Replay a single acquired, bound ticket through its first observation.
		outstanding := 1
		e := d.poll_effect(.Bound, .Pending, true)
		if e.retired {outstanding -= 1}
		fmt.println("bound-pending 1 outstanding", outstanding)
	case: os.exit(2)
	}
}
