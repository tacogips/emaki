#+build darwin
#+test
package ffmpeg_fallback

import "core:bytes"
import "core:os"
import "core:testing"
import "core:time"
import ff ".."
import mp "../../media_playback"
import "../../rich"

init_real :: proc(t: ^testing.T, f: ^Fallback, primary := mp.Source{}) -> bool {
	if !testing.expect_value(t, init(f, {
		folders = {work_path(t, "media")},
		tool_folders = {test_env(t, "FFMPEG_FALLBACK_TOOLS")},
		primary = primary,
		allocator = context.allocator,
	}), Error.None) {return false}
	if !testing.expect_value(t, missing(f), mp.Error.None) {
		destroy(f)
		return false
	}
	return true
}

wait_idle :: proc(s: ^mp.Session) -> bool {
	start := time.tick_now()
	for time.tick_since(start) < 20 * time.Second {
		_ = mp.pump(s)
		phase := mp.snapshot(s).phase
		if phase == .Idle {return true}
		if phase == .Unavailable {return false}
		time.sleep(time.Millisecond)
	}
	return false
}

play_clip :: proc(t: ^testing.T, src: mp.Source, path: string) {
	store: rich.Rich_Store
	rich.store_init(&store)
	defer rich.store_destroy(&store)
	buffer: rich.Text_Buffer
	if !testing.expect_value(t, rich.buffer_init(&buffer, "clip"), rich.Error.None) {return}
	defer rich.buffer_destroy(&buffer)
	id, append_error := rich.append_element(&store, &buffer, .Block, rich.Video{src = path}, rich.clamp_metrics(320, 200, 200))
	if !testing.expect_value(t, append_error, rich.Error.None) {return}

	session: mp.Session
	if !testing.expect_value(t, mp.session_init(&session, src, {}, context.allocator), mp.Error.None) {return}
	defer {
		mp.dispose(&session)
		testing.expect_value(t, mp.join_destroy(&session).kind, mp.Status_Kind.OK)
	}
	if !testing.expect_value(t, mp.bind(&session, &store, id), mp.Error.None) {return}
	if !testing.expectf(t, wait_idle(&session), "%s did not finish probing", path) {return}
	if !testing.expectf(t, mp.play(&session).kind == .OK, "%s could not start playback", path) {return}
	if !testing.expectf(t, wait_idle(&session), "%s did not finish playing", path) {return}
	view, found := rich.playback(&store, id)
	testing.expectf(t, found && view.state == .Ended && view.position_slot == 9 && view.last_slot_exact,
		"%s did not end at slot 9: %v", path, view)

	frame, result := mp.acquire_frame(&session)
	if !testing.expect_value(t, result.kind, mp.Status_Kind.OK) {return}
	defer mp.release_frame(&frame)
	testing.expect_value(t, frame.slot, u64(9))
	testing.expect_value(t, frame.pts_ms, u64(900))
	testing.expect_value(t, frame.w, u32(64))
	testing.expect_value(t, frame.h, u32(48))
	if path == "clip.mkv" {
		raw, err := os.read_entire_file_from_path(work_path(t, "reference.rgba"), context.temp_allocator)
		stride :: 64 * 48 * 4
		if testing.expect(t, err == nil && len(raw) == 10 * stride) {
			testing.expect(t, bytes.equal(frame.bytes, raw[9 * stride:]), "MKV final pixels differ")
		}
	}
}

@(test)
plays_real_files :: proc(t: ^testing.T) {
	f: Fallback
	if !init_real(t, &f) {return}
	defer destroy(&f)
	src := source(&f)
	for name in ([?]string{"clip.mkv", "clip.webm", "clip.avi", "clip.flv"}) {
		play_clip(t, src, name)
	}
	counts := ff.stats(&f.provider)
	testing.expect(t, counts.spawned >= 2, "the platform never routed to ffmpeg")
	testing.expect_value(t, counts.spawned, counts.reaped)
	testing.expect_value(t, counts.pipes_opened, counts.pipes_closed)
	testing.expect_value(t, counts.interrupts_registered, counts.interrupts_released)
	testing.expect_value(t, counts.unresolved, u64(0))

	// A refusing primary exercises both route codes independently of Apple codecs.
	fake := Fake{probe_error = .Unsupported, open_error = .Probe}
	routed: Fallback
	if !init_real(t, &routed, fake_source(&fake)) {return}
	defer destroy(&routed)
	routed_src := source(&routed)
	_, err := routed_src.probe(routed_src.ctx, "clip.mkv", {}, nil)
	if !testing.expectf(t, err == .None, "unsupported native probe did not route: %v", err) {return}
	play_clip(t, routed_src, "clip.mkv")
}

read_to :: proc(t: ^testing.T, src: mp.Source, path: string, info: mp.Info, start, goal: u64) -> (mp.Frame, bool) {
	stream, err := src.open(src.ctx, path, info, start, nil)
	if !testing.expect_value(t, err, mp.Error.None) {return {}, false}
	defer stream.close(stream.ctx)
	for slot in start ..= goal {
		item := stream.next(stream.ctx, nil)
		if !testing.expectf(t, item.kind == .Frame && item.frame.slot == slot, "expected slot %d, got %v (%v)", slot, item.kind, item.err) {
			mp.release_frame(&item.frame)
			return {}, false
		}
		if slot == goal {return item.frame, true}
		mp.release_frame(&item.frame)
	}
	return {}, false
}

@(test)
seeks_far :: proc(t: ^testing.T) {
	f: Fallback
	fake := Fake{probe_error = .Unsupported, open_error = .Unsupported}
	if !init_real(t, &f, fake_source(&fake)) {return}
	defer destroy(&f)
	src := source(&f)
	path :: "late.mkv"
	info, e := src.probe(src.ctx, path, {}, nil)
	if !testing.expect_value(t, e, mp.Error.None) {return}
	testing.expect_value(t, info.rate, u32(10))
	seq, seq_ok := read_to(t, src, path, info, 0, 300)
	if !seq_ok {return}
	defer mp.release_frame(&seq)
	direct, direct_ok := read_to(t, src, path, info, 300, 300)
	if !direct_ok {return}
	defer mp.release_frame(&direct)
	testing.expect_value(t, direct.pts_ms, u64(30_000))
	testing.expect(t, bytes.equal(seq.bytes, direct.bytes), "seek pixels differ from sequential decode")
}

@(test)
refuses_playlists :: proc(t: ^testing.T) {
	f: Fallback
	fake := Fake{probe_error = .Unsupported}
	if !init_real(t, &f, fake_source(&fake)) {return}
	defer destroy(&f)
	src := source(&f)
	for path in ([?]string{"concat.mkv", "playlist.ts"}) {
		_, err := src.probe(src.ctx, path, {}, nil)
		testing.expectf(t, err == .Probe, "%s returned %v, expected Probe", path, err)
	}
}
