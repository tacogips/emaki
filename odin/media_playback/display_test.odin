#+test
package media_playback

import "core:testing"
import "../rich"

@(test)
test_frame_representation_and_ownership :: proc(t: ^testing.T) {
	producer: Fake
	bytes: [16]u8
	f := Frame{
		w = 2, h = 2, stride = 12, size_bytes = 20, kind = .Native,
		native = {Native_Handle(rawptr(&bytes)), .Shared_BGRA8, .Opaque, 20, true},
		token = &producer, release = fake_frame_release,
		backing_serial = 31, emission_id = 7, stamp = {12, {4, 9}, 8, 2},
	}
	testing.expect_value(t, validate_payload(f, 2, 2), Error.None)
	bad := f
	bad.bytes = bytes[:0]
	testing.expect_value(t, validate_payload(bad, 2, 2), Error.Metadata)
	bad = f
	bad.native.surface = false
	testing.expect_value(t, validate_payload(bad, 2, 2), Error.Metadata)
	bad = f
	bad.reason = .Requested
	testing.expect_value(t, validate_payload(bad, 2, 2), Error.Metadata)
	bad = f
	bad.size_bytes, bad.native.size_bytes = 19, 19
	testing.expect_value(t, validate_payload(bad, 2, 2), Error.Truncated)
	bad.size_bytes, bad.native.size_bytes = max(u64), max(u64)
	testing.expect_value(t, validate_payload(bad, 2, 2), Error.Overflow)
	bad.release = nil
	testing.expect_value(t, validate_payload(bad, 0, 0), Error.Protocol)
	bad = f
	bad.kind, bad.stride, bad.bytes = .RGBA, 8, bytes[:]
	bad.size_bytes = 16
	testing.expect_value(t, validate_payload(bad, 2, 2), Error.Metadata)
	bad.native = {}
	testing.expect_value(t, validate_payload(bad, 2, 2), Error.None)
	bad.size_bytes = 17
	testing.expect_value(t, validate_payload(bad, 2, 2), Error.Metadata)

	impl: Session_Impl
	sl := lease_reserve_locked(&impl)
	lease_adopt_locked(sl, &f)
	testing.expect(t, f.release == nil && f.native.handle == nil)
	held := lease_wrap(sl, false)
	testing.expect(t, held.stamp == (Display_Stamp{}) && held.token == sl)
	testing.expect(t, held.native.handle == Native_Handle(rawptr(&bytes)) && held.bytes == nil)
	testing.expect(t, held.backing_serial == 31 && held.emission_id == 7 && held.size_bytes == 20)
	release_frame(&held)
	release_frame(&held)
	testing.expect(t, held.native.handle == nil && ld(&producer.released) == 1)
}

@(test)
test_display_replacement_and_restart :: proc(t: ^testing.T) {
	f: Fake
	fake_init(&f, 10, 1000, 10)
	fx: Fixture
	fixture_init(t, &fx, "clip.mov")
	defer fixture_destroy(&fx)
	s: Session
	previous: Display_Stamp
	for turn in 0 ..< 2 {
		run: Run
		ready_session(t, &s, &f, &fx, &run)
		testing.expect_value(t, seek_ms(&s, 200).kind, Status_Kind.OK)
		_ = manual_run(&s, &run)
		fr, status := acquire_frame(&s)
		testing.expect_value(t, status.kind, Status_Kind.OK)
		stamp := fr.stamp
		testing.expect(t, fr.size_bytes == 4 && stamp.slot == 2 && stamp.sequence != 0)
		testing.expect(t, stamp.session_id == session_id(&s) && display_current(&s, stamp))
		testing.expect(t, !display_current(&s, previous))
		if turn > 0 {
			testing.expect(t, previous.id == stamp.id && previous.sequence == stamp.sequence &&
			                  previous.slot == stamp.slot && previous.session_id != stamp.session_id)
		}
		previous = stamp
		testing.expect_value(t, pause(&s).kind, Status_Kind.OK)
		testing.expect(t, display_current(&s, stamp))
		impl := impl_of(&s)
		saved := impl.request_gen
		impl.request_gen = max(u64)
		testing.expect_value(t, seek_ms(&s, 200).err, Error.Overflow)
		impl.request_gen = saved
		testing.expect(t, display_current(&s, stamp))
		testing.expect_value(t, seek_ms(&s, 200).kind, Status_Kind.OK)
		testing.expect(t, !display_current(&s, stamp) && fr.bytes != nil)
		_, unavailable := acquire_frame(&s)
		testing.expect_value(t, unavailable.kind, Status_Kind.Empty)
		testing.expect_value(t, cancel(&s).kind, Status_Kind.OK)
		testing.expect(t, !display_current(&s, stamp))
		release_frame(&fr)
		testing.expect_value(t, seek_ms(&s, 200).kind, Status_Kind.OK)
		_ = manual_run(&s, &run)
		next, next_status := acquire_frame(&s)
		testing.expect_value(t, next_status.kind, Status_Kind.OK)
		testing.expect(t, next.stamp.slot == stamp.slot && display_current(&s, next.stamp))
		testing.expect(t, !display_current(&s, stamp))
		dispose(&s)
		testing.expect(t, !display_current(&s, next.stamp) && session_id(&s) == stamp.session_id)
		release_frame(&next)
		testing.expect_value(t, join_retry(&s), Status_Kind.OK)
		testing.expect_value(t, session_id(&s), u64(0))
	}
	testing.expect_value(t, ld(&f.made), ld(&f.released))
	counter := max(u64)-u64(1)
	testing.expect_value(t, reserve_id(&counter), u64(max(u64)))
	testing.expect_value(t, reserve_id(&counter), u64(0))
}

@(test)
test_current_is_read_only_on_changed_row :: proc(t: ^testing.T) {
	f: Fake
	fake_init(&f, 10, 300, 3)
	fx: Fixture
	fixture_init(t, &fx, "clip.mov")
	defer fixture_destroy(&fx)
	s: Session
	run: Run
	ready_session(t, &s, &f, &fx, &run)
	testing.expect_value(t, play(&s).kind, Status_Kind.OK)
	_ = manual_run(&s, &run)
	fr, status := acquire_frame(&s)
	testing.expect_value(t, status.kind, Status_Kind.OK)
	stamp := fr.stamp
	release_frame(&fr)
	testing.expect(t, display_current(&s, stamp) && stamp.slot == 2)
	items := copy_items(&fx)
	for &item in items {
		if item.id == fx.a {item.media = rich.Video{src = "other.mov"}}
	}
	testing.expect_value(t, rich.replace_elements(&fx.store, rich.buffer_text(&fx.buf), items), rich.Error.None)
	delete(items)
	before := snapshot(&s)
	testing.expect(t, !display_current(&s, stamp))
	testing.expect(t, snapshot(&s).phase == before.phase && snapshot(&s).lease_balance == before.lease_balance)
	_, stale := acquire_frame(&s)
	testing.expect_value(t, stale.kind, Status_Kind.Stale)
	testing.expect_value(t, snapshot(&s).phase, Phase.Detached)
	finish_session(t, &s)
	testing.expect_value(t, ld(&f.made), ld(&f.released))
}
