#+test
#+build darwin
package main

import "core:mem"
import "core:testing"
import tv "../view"
import term ".."
import "../../../vendor/gekko/ime"

Fail_Alloc :: struct {
	backing: mem.Allocator,
	calls:   int,
	fail_at: int, // 0 = never
	failed:  bool,
}

fail_alloc_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	mem.Allocator_Error,
) {
	f := (^Fail_Alloc)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		f.calls += 1
		if f.calls == f.fail_at {
			f.failed = true
			return nil, .Out_Of_Memory
		}
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

fail_alloc_make :: proc(f: ^Fail_Alloc, backing: mem.Allocator) -> mem.Allocator {
	f^ = Fail_Alloc{backing = backing}
	return mem.Allocator{procedure = fail_alloc_proc, data = f}
}

arm :: proc(f: ^Fail_Alloc, n: int) {
	f.calls = 0
	f.fail_at = n
	f.failed = false
}

@(test)
startup_paths :: proc(t: ^testing.T) {
	f: Fail_Alloc
	a := fail_alloc_make(&f, context.allocator)
	for bad in ([4]string{"", "relative", "/bad\x00x", "/bad\xff"}) {
		d, ok := copy_dirs(bad, bad, a)
		testing.expect(t, ok && d.cwd == "/" && d.home == "" && f.calls == 0)
		release_dirs(&d)
	}
	for n in 1 ..= 2 {
		arm(&f, n)
		d, ok := copy_dirs("/資料", "/home", a)
		testing.expect(t, !ok && f.failed && d.owned == [2]string{})
		release_dirs(&d)
	}
	for fail in ([2]bool{true, false}) {
		arm(&f, 0)
		d, ok := copy_dirs("/資料", "/home", a)
		if !testing.expect(t, ok && f.calls == 2) {return}
		h: Host
		if fail {arm(&f, 1)}
		started := host_init(&h, .Interactive, d.cwd, d.home, 1, a)
		release_dirs(&d)
		testing.expect(t, started == !fail)
		if started {
			testing.expect_value(t, term.session_cwd(&h.sess), "/資料")
			testing.expect_value(t, h.sess.home, "/home")
		}
		testing.expect(t, host_teardown(&h) && host_teardown(&h))
	}
}

@(test)
startup_view_and_projection_rollback :: proc(t: ^testing.T) {
	s: term.Session
	if !testing.expect(t, term.session_init(&s, {cwd = "/"}) == .None) {return}
	defer term.session_destroy(&s)
	f: Fail_Alloc
	a := fail_alloc_make(&f, context.allocator)
	for projection in ([2]bool{false, true}) {
		count := 0
		for n in 1 ..= 64 {
			v: tv.View
			arm(&f, 0)
			if projection && !testing.expect(t, tv.view_init(&v, &s, a)) {return}
			arm(&f, n)
			ok := tv.view_proj_start(&v) if projection else tv.view_init(&v, &s, a)
			tripped := f.failed
			testing.expectf(t, ok == !tripped, "projection=%v index=%d", projection, n)
			if !ok {
				arm(&f, 0)
				if projection {
					testing.expect(t, !v.proj.up && !v.proj.sess.inited && !v.proj.sess.bound)
					testing.expect(t, tv.view_proj_start(&v))
				} else {
					testing.expect(t, !v.ready && v.s == nil && v.up == {})
					testing.expect(t, tv.view_init(&v, &s, a))
				}
				count += 1
			}
			testing.expect(t, tv.view_destroy(&v) && tv.view_destroy(&v))
			if !tripped {break}
		}
		testing.expectf(t, count >= (2 if projection else 6) && count < 64, "projection=%v count=%d", projection, count)
	}
}

@(test)
startup_missing_responder_spends_return :: proc(t: ^testing.T) {
	h: Host
	if !testing.expect(t, host_init(&h, .Interactive, "/a", "/", 1)) {return}
	defer host_teardown(&h)
	host_use_fake(&h, nil)
	host_focus(&h, true)
	event := Key_Input{identity = &h, key_code = KEY_RETURN, timestamp = 1}
	testing.expect_value(t, host_key_input(&h, event), Disposition.Ignored)
	testing.expect(t, h.event_count == 1 && !host_fresh_event(&h, event))
	testing.expect_value(t, h.stats.dispatched, 0)
}

// Run inside Gekko's real command borrow. Even without a wrapper depth
// marker, session_destroy must refuse and the owner must survive for retry.
teardown_during_ime :: proc(user, sel: rawptr) -> bool {
	v := (^tv.View)(user)
	h := (^Host)(v.owner)
	return !host_teardown(h) && h.detach_pending && .Proj in h.up &&
	       .Session in h.up && .View in h.up && .Fake in h.up && v.proj.sess.inited
}

@(test)
startup_busy_detach_retains_owner :: proc(t: ^testing.T) {
	h: Host
	if !testing.expect(t, host_init(&h, .Smoke, "/", "", 1)) {return}
	defer host_teardown(&h)
	host_use_fake(&h, nil)
	if !testing.expect(t, tv.view_proj_start(&h.view)) {return}
	h.up += {.Proj}
	p := tv.view_ime_session(&h.view)
	p.hooks.command = teardown_during_ime
	testing.expect(t, ime.command(p, &h, false))
	testing.expect(t, host_teardown(&h) && !h.detach_pending && h.up == {})
	testing.expect(t, h.runner.shutdown == nil && host_teardown(&h))
}
