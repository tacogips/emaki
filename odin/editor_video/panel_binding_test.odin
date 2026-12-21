#+build darwin
#+test
package editor_video

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:testing"
import "core:time"
import NS "core:sys/darwin/Foundation"
import re "../rich_editor"
import r "../rich"
import typography "../typography"
import mp "../media_playback"
import "../media_playback/platform"
import vs "../video_source"
import fg "../media_playback/fixture_gen"

@(test)
attach_to_current_panel_schedules_reconciliation :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	font, status := typography.named_font("Helvetica")
	if !testing.expect_value(t, status, .Ok) {return}
	style := re.Style{font = {size = 16, weight = 400, line_height = 20, family = font}, font_key = 1, wrap = true}
	p: re.Panel
	if !testing.expect_value(t, re.init(&p, "", nil, style), .None) {return}
	defer testing.expect_value(t, re.destroy(&p), .None)
	vp := re.Viewport{bounds = {0,0,320,240}, clip = {0,0,320,240},
		metrics = {width = 320, height = 240, pixel_w = 320, pixel_h = 240, scale = 1, revision = 1}}
	if !testing.expect_value(t, re.configure(&p, vp, style).err, .None) {return}
	if !testing.expect_value(t, re.layout(&p), .None) {return}
	if !testing.expect(t, re.state(&p).current) {return}
	h: Host
	if !testing.expect_value(t, attach(&h, &p, runtime.heap_allocator()), .None) {return}
	defer testing.expect_value(t, close(&h), .None)
	before := re.state(&p).generation
	testing.expect(t, h.reconcile_pending && needs_turn(&h))
	testing.expect_value(t, service(&h), .None)
	testing.expect(t, !h.reconcile_pending && re.state(&p).generation > before)
}

@(test)
undo_revokes_pending_clip_before_redo_and_playback :: proc(t: ^testing.T) {
	exercise_movie(t, {}, .Native_Direct)
}

@(test)
software_movie_uses_copy_region :: proc(t: ^testing.T) {
	exercise_movie(t, platform.source(.Software), .Software_Copy)
}

@(test)
ended_movie_invalidation_keeps_native_ownership :: proc(t: ^testing.T) {
	exercise_movie(t, {}, .Native_Direct, true)
}

@(test)
ended_movie_invalidation_keeps_copy_ownership :: proc(t: ^testing.T) {
	exercise_movie(t, platform.source(.Software), .Software_Copy, true)
}

@(private)
exercise_movie :: proc(t: ^testing.T, source: mp.Source, route: vs.Route, ended_inflight := false) {
	NS.scoped_autoreleasepool()
	exe, err := os.get_executable_path(context.temp_allocator)
	if !testing.expect(t, err == nil) {return}
	path := fmt.tprintf("%s.%d.%v.mov", exe, os.get_pid(), route)
	// A failed writer can still leave a partial file behind.
	defer _ = os.remove(path)
	frames: [10]fg.Frame_Spec
	for &f, i in frames {
		f.pts_value = 100*i64(i)
		f.marker = {u8(i*20), 90, 200}
		f.quad = {{210,20,30},{20,210,30},{20,30,210},{215,215,30}}
	}
	ok, why := fg.write_clip(path, {w = 100, h = 60, timescale = 1000, frames = frames[:], end_value = 1000})
	if !testing.expectf(t, ok, "fixture %s", why) {return}

	font, status := typography.named_font("Helvetica")
	if !testing.expect_value(t, status, .Ok) {return}
	style := re.Style{
		font = {size = 16, weight = 400, line_height = 20, family = font},
		font_key = 1, wrap = true, cursor = .Bar, foreground = {0,0,0,1}, caret = {0,0,0,1},
	}
	p: re.Panel
	if !testing.expect_value(t, re.init(&p, "", nil, style), .None) {return}
	defer testing.expect_value(t, re.destroy(&p), .None)
	vp := re.Viewport{
		bounds = {10,20,600,440}, clip = {10,20,600,440}, focused = true,
		metrics = {width = 640, height = 480, pixel_w = 640, pixel_h = 480, scale = 1, revision = 1},
	}
	if !testing.expect_value(t, re.configure(&p, vp, style).err, .None) {return}
	h: Host
	if !testing.expect_value(t, attach(&h, &p, runtime.heap_allocator(), source), .None) {return}
	defer {
		for close(&h) == .Busy {time.sleep(time.Millisecond)}
		testing.expect(t, h.self == nil)
	}

	res := re.dispatch(&p, {kind = .Insert_Element, media = r.Video{src = path}})
	if !testing.expect(t, res.changed && re.layout(&p) == .None) {return}
	id := re.state(&p).content.elements[0].id
	old, present := binding(&h, id)
	if !testing.expect(t, present && current(&h, old)) {return}
	initial, found_initial := r.playback(&h.residents[old.slot].store, id)
	if !testing.expect(t, found_initial) {return}
	testing.expect_value(t, h.residents[old.slot].visual.state, initial.state)
	testing.expect_value(t, h.residents[old.slot].visual.resume, initial.resume_state)
	if !testing.expect(t, re.dispatch(&p, {kind = .Key, key = "z", mods = {.Command}}).changed) {return}
	testing.expect(t, !current(&h, old))
	if !testing.expect(t, re.dispatch(&p, {kind = .Key, key = "z", mods = {.Command,.Shift}}).changed) {return}
	if !testing.expect_value(t, re.layout(&p), .None) {return}
	fresh, found := binding(&h, id)
	if !testing.expect(t, found && fresh.incarnation != old.incarnation && current(&h, fresh)) {return}
	before := re.state(&p)
	s := &h.residents[fresh.slot]
	box := s.request.slot
	toggle := re.Event{kind = .Down, x = box.x+12, y = box.y+box.height-10}
	disabled := re.dispatch(&p, toggle)
	if !testing.expectf(t, disabled.handled && !disabled.redraw && !re.state(&p).dragging && current(&h,fresh), "disabled hit %v in %v", disabled, box) {return}
	started, ended := false, false
	for _ in 0 ..< 6000 {
		if !testing.expect_value(t, service(&h), .None) {return}
		if !testing.expect(t, !current(&h, old) && current(&h, fresh)) {return}
		v, valid := r.playback(&s.store, id)
		if valid && v.state == .Ready && !started {
			play := re.dispatch(&p, toggle)
			if !testing.expect(t, play.handled && play.redraw && !play.input_changed && !play.selection_changed && current(&h, fresh)) {return}
			started = true
		}
		if started {
			frame, st := mp.acquire_frame(&s.session)
			if st.kind == .OK {mp.release_frame(&frame)}
		}
		if valid && v.state == .Ended {
			ended = v.last_slot_exact && v.last_slot == 9
			break
		}
		time.sleep(2*time.Millisecond)
	}
	testing.expect(t, started && ended)
	testing.expect(t, s.visual.state == .Ended && s.visual.stamp.session_id != 0)
	testing.expect(t, mp.display_current(&s.session, s.visual.stamp) && !mp.snapshot(&s.session).consumer_held)
	testing.expect(t, !needs_turn(&h))
	after := re.state(&p)
	testing.expect_value(t, re.frame_finished(&p, before.generation, true), .Stale)
	testing.expect_value(t, re.frame_finished(&p, after.generation, true), .None)
	testing.expect_value(t, service(&h), .None)
	testing.expect(t, !re.state(&p).dirty && re.state(&p).generation == after.generation)
	testing.expect(t, before.generation < after.generation && before.history == after.history && after.current)
	// Read real offscreen pixels at the terminal state. The end frame is slot 9
	// (marker red 180) and the control strip shows an enabled Play glyph with a
	// 90 percent progress bar.
	check_controls(t, &h, s.request, route, 9, true)
	if !testing.expect_value(t, service(&h), .None) {return}
	testing.expect(t, s.visual.state == .Ended && current(&h, fresh) && mp.display_current(&s.session, s.visual.stamp))

	// Restart, pause while decoding and seek to the midpoint of the
	// unclipped track. No stale last-frame identity may survive restart.
	last := s.visual.stamp
	toggle.mods = {.Caps_Lock}
	if !testing.expect(t, re.dispatch(&p, toggle).redraw && !mp.display_current(&s.session, last)) {return}
	if !testing.expect(t, re.dispatch(&p, toggle).redraw && s.visual.state == .Paused) {return}
	seek := toggle
	seek.x = box.x + 24 + (box.width-24)*0.5
	result := re.dispatch(&p, seek)
	if !testing.expect(t, result.handled && result.redraw && !result.changed && !result.input_changed) {return}
	for _ in 0 ..< 3000 {
		if !testing.expect_value(t, service(&h), .None) {return}
		if !needs_turn(&h) {break}
		time.sleep(2*time.Millisecond)
	}
	testing.expectf(t, s.visual.state == .Paused && s.visual.position == 5 && s.visual.stamp.slot == 5,
	                "expected paused frame 5, got %v", s.visual)
	testing.expect(t, mp.display_current(&s.session, s.visual.stamp) && current(&h, fresh))
	testing.expect(t, !re.state(&p).dragging && before.history == re.state(&p).history)
	check_controls(t, &h, s.request, route)
	vp.metrics.scale = 2
	vp.metrics.pixel_w *= 2
	vp.metrics.pixel_h *= 2
	vp.metrics.revision += 1
	if !testing.expect_value(t, re.configure(&p, vp, style).err, .None) {return}
	testing.expect(t, !current(&h, fresh))
	if _, present_now := placement(&h, id); present_now {testing.expect(t, false, "placement survived resize")}
	if !testing.expect_value(t, re.layout(&p), .None) {return}
	scaled, bound := binding(&h, id)
	if !testing.expect(t, bound && scaled.incarnation == fresh.incarnation && current(&h, scaled)) {return}
	testing.expect(t, s.visual.position == 5 && s.request.scale.x == 2)
	if !ended_inflight {
		// Undoes the insert while a GPU command is in flight.
		check_controls(t, &h, s.request, route, 5, false, true)
		return
	}
	// Resume from the paused midpoint at scale 2 and play to the terminal
	// state. The in-flight pass below revokes the binding and leaves the host
	// closing, so it must be the last action on this host.
	toggle.mods = {}
	if !testing.expect(t, re.dispatch(&p, toggle).handled) {return}
	finished := false
	for _ in 0 ..< 6000 {
		if !serviced(t, &h) {return}
		frame, st := mp.acquire_frame(&s.session)
		if st.kind == .OK {mp.release_frame(&frame)}
		v, valid := r.playback(&s.store, id)
		if valid && v.state == .Ended {
			finished = v.last_slot_exact && v.last_slot == 9
			break
		}
		time.sleep(2*time.Millisecond)
	}
	if !testing.expect(t, finished && s.visual.state == .Ended && current(&h, scaled)) {return}
	// Ended pixels at scale 2, then undo while the Ended region command is in
	// flight. The region pass asserts Busy ownership and no publication.
	check_controls(t, &h, s.request, route, 9, true, true)
	testing.expect(t, !current(&h, scaled))
	serviced(t, &h)
}

// A revoked resident drains asynchronously, so service reports Busy until the
// in-flight GPU command retires. Any other error is a real failure.
@(private)
serviced :: proc(t: ^testing.T, h: ^Host) -> bool {
	err := service(h)
	return testing.expectf(t, err == .None || err == .Busy, "service returned %v", err)
}
