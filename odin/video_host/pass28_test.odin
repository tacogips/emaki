#+build darwin
#+test
package video_host

// Independent tests, twenty-eighth pass (after the retry-27
// directed2/pass25 compile repairs, and the pass27 switch/vet
// hardening in this file's predecessors): finite64 and the
// lifetime saturation row, which no earlier pass pinned directly;
// the attached_ok/client/attach gate axes; the last_frame
// revalidation axes (only the happy/discard rows were pinned);
// the same host gates under a zero-budget allocator; and a
// replay of consecutive attach lifetimes ending in the
// saturation Overflow refusal. Oracles are hand-derived from
// the production gate order in host.odin/adapter.odin and
// design.md; failures here indict production, not this file.

import "base:runtime"
import "core:math"
import "core:testing"
import d "decisions"
import re "../rich_editor"

// Numerical: finite64 is exactly !is_nan && !is_inf over zero,
// signed unit, fractional and near-maximum magnitudes, and
// false for NaN and both infinities (3 of 9). new_lifetime
// returns successive values, saturates from max(u64) to 0
// without wrapping, and the saved counter is restored.
@(test)
numerical_finite64_and_lifetime_saturation_p28 :: proc(t: ^testing.T) {
	ok_vals := [6]f64{0, -0, 1, -1, 0.5, 1e308}
	for v in ok_vals {
		testing.expect(t, finite64(v))
	}
	testing.expect(t, finite64(-1e308))
	bad_vals := [3]f64{math.nan_f64(), math.inf_f64(1), math.inf_f64(-1)}
	bad_n := 0
	for v in bad_vals {
		testing.expect(t, !finite64(v))
		if !finite64(v) {bad_n += 1}
	}
	testing.expect_value(t, bad_n, 3)
	saved_p28 := last_lifetime
	last_lifetime = 41
	testing.expect_value(t, new_lifetime(), u64(42))
	testing.expect_value(t, new_lifetime(), u64(43))
	testing.expect_value(t, last_lifetime, u64(43))
	last_lifetime = max(u64) - 1
	testing.expect_value(t, new_lifetime(), max(u64))
	testing.expect_value(t, new_lifetime(), u64(0))
	testing.expect_value(t, last_lifetime, max(u64))
	last_lifetime = saved_p28
}

// Counterexample: attached_ok fails closed on nil, zero, copied,
// panel-less, wrong-thread and self-less hosts; client refuses
// in production order (unattached Invalid, nil-viewport Invalid,
// second installation Busy); attach refuses nil host/panel and a
// nil-procedure allocator Invalid, and an already attached host
// Busy, without disturbing the attached host.
@(test)
counterexample_attached_ok_and_client_gates_p28 :: proc(t: ^testing.T) {
	testing.expect(t, !attached_ok(nil))
	zero_p28: Host
	testing.expect(t, !attached_ok(&zero_p28))
	panel_p28: re.Panel
	h_p28: Host
	if !directed_attach(t, &panel_p28, &h_p28, true) {return}
	defer {
		_ = close(&h_p28)
		_ = re.destroy(&panel_p28)
	}
	testing.expect(t, attached_ok(&h_p28))
	copied_p28 := h_p28
	testing.expect(t, !attached_ok(&copied_p28))
	saved_panel_p28 := h_p28.panel
	h_p28.panel = nil
	testing.expect(t, !attached_ok(&h_p28))
	h_p28.panel = saved_panel_p28
	saved_thread_p28 := h_p28.thread
	h_p28.thread = saved_thread_p28 + 1
	testing.expect(t, !attached_ok(&h_p28))
	h_p28.thread = saved_thread_p28
	h_p28.self = nil
	testing.expect(t, !attached_ok(&h_p28))
	h_p28.self = &h_p28
	testing.expect(t, attached_ok(&h_p28))
	// client gates, in production order on this fresh host.
	_, no_vp_err_p28 := client(&h_p28, re.Client{})
	testing.expect_value(t, no_vp_err_p28, re.Error.Invalid)
	testing.expect(t, !h_p28.client_made)
	good_client_p28, good_err_p28 := client(&h_p28, re.Client{viewport = directed_viewport})
	testing.expect_value(t, good_err_p28, re.Error.None)
	testing.expect(t, h_p28.client_made && good_client_p28.delegate.on_service != nil)
	_, second_err_p28 := client(&h_p28, re.Client{viewport = directed_viewport})
	testing.expect_value(t, second_err_p28, re.Error.Busy)
	zero_client_p28, zero_err_p28 := client(&zero_p28, re.Client{viewport = directed_viewport})
	testing.expect_value(t, zero_err_p28, re.Error.Invalid)
	testing.expect(t, zero_client_p28.viewport == nil)
	// attach gates leave the attached host untouched.
	testing.expect_value(t, attach(nil, &panel_p28, context.allocator), re.Error.Invalid)
	testing.expect_value(t, attach(&h_p28, nil, context.allocator), re.Error.Invalid)
	testing.expect_value(t, attach(&h_p28, &panel_p28, runtime.Allocator{}), re.Error.Invalid)
	testing.expect_value(t, attach(&h_p28, &panel_p28, context.allocator), re.Error.Busy)
	testing.expect(t, attached_ok(&h_p28) && h_p28.panel == &panel_p28)
}

// Ownership: last_frame is a pure copied read. A published frame
// whose layout, damage or surface no longer matches the
// publication counters, or whose host is closing on either side,
// is returned unpublished with places cleared; the panel-less
// and unpublished rows return the copy verbatim; nil and copied
// hosts return the zero frame. The stored record is untouched.
@(test)
ownership_last_frame_revalidation_axes_p28 :: proc(t: ^testing.T) {
	panel_p28: re.Panel
	h_p28: Host
	if !directed_attach(t, &panel_p28, &h_p28, true) {return}
	defer {
		_ = close(&h_p28)
		_ = re.destroy(&panel_p28)
	}
	h_p28.pub_layout = re.layout_generation(&panel_p28)
	h_p28.pub_damage = re.state(&panel_p28).generation
	h_p28.pub_surface = 7
	h_p28.live_surface = 7
	h_p28.last.publish = true
	h_p28.last.err = .None
	h_p28.last.place_count = 1
	h_p28.last.places[0] = {id = 42, slot = 3, incarnation = 7}
	fresh_p28 := last_frame(&h_p28)
	testing.expect(t, fresh_p28.publish && fresh_p28.place_count == 1)
	testing.expect_value(t, fresh_p28.places[0].id, u64(42))
	testing.expect_value(t, fresh_p28.places[0].slot, 3)
	testing.expect_value(t, fresh_p28.places[0].incarnation, u64(7))
	// Each single revalidation axis vetoes and clears the copy.
	h_p28.media.closing = true
	vetoed_p28 := last_frame(&h_p28)
	testing.expect(t, !vetoed_p28.publish && vetoed_p28.place_count == 0 && vetoed_p28.places[0].id == 0)
	h_p28.media.closing = false
	h_p28.dec.closing = true
	vetoed_p28 = last_frame(&h_p28)
	testing.expect(t, !vetoed_p28.publish && vetoed_p28.place_count == 0)
	h_p28.dec.closing = false
	h_p28.pub_damage += 1
	vetoed_p28 = last_frame(&h_p28)
	testing.expect(t, !vetoed_p28.publish && vetoed_p28.place_count == 0)
	h_p28.pub_damage -= 1
	h_p28.pub_layout += 1
	vetoed_p28 = last_frame(&h_p28)
	testing.expect(t, !vetoed_p28.publish && vetoed_p28.place_count == 0)
	h_p28.pub_layout -= 1
	h_p28.live_surface = 8
	vetoed_p28 = last_frame(&h_p28)
	testing.expect(t, !vetoed_p28.publish && vetoed_p28.place_count == 0)
	h_p28.live_surface = 7
	testing.expect(t, last_frame(&h_p28).publish)
	// Panel-less: no revalidation is possible, copy is verbatim.
	saved_panel_p28 := h_p28.panel
	h_p28.panel = nil
	panelless_p28 := last_frame(&h_p28)
	testing.expect(t, panelless_p28.publish && panelless_p28.place_count == 1)
	h_p28.panel = saved_panel_p28
	// Unpublished: gates do not clear the verbatim copy either.
	h_p28.last.publish = false
	h_p28.media.closing = true
	unpub_p28 := last_frame(&h_p28)
	testing.expect(t, !unpub_p28.publish && unpub_p28.place_count == 1 && unpub_p28.places[0].id == 42)
	h_p28.media.closing = false
	h_p28.last.publish = true
	// Nil and copied hosts read as the zero frame.
	nil_frame_p28 := last_frame(nil)
	testing.expect(t, !nil_frame_p28.publish && nil_frame_p28.place_count == 0 && nil_frame_p28.places[0].id == 0)
	copied_p28 := h_p28
	copied_frame_p28 := last_frame(&copied_p28)
	testing.expect(t, !copied_frame_p28.publish && copied_frame_p28.place_count == 0 && copied_frame_p28.places[0].id == 0)
	// Stored record untouched by every vetoed read above.
	testing.expect(t, h_p28.last.publish && h_p28.last.place_count == 1 && h_p28.last.places[0].id == 42)
}

// Allocation failure: attached_ok, the client nil-viewport and
// second-install refusals, the attach nil/zero-allocator/Busy
// refusals, finite64, new_lifetime and last_frame run under a
// zero-budget allocator with 0 allocation attempts and unchanged
// results. The host is fabricated under the real allocator
// first; assertions run after the restore.
@(test)
allocation_failure_host_gates_p28 :: proc(t: ^testing.T) {
	panel_p28: re.Panel
	h_p28: Host
	if !directed_attach(t, &panel_p28, &h_p28, true) {return}
	defer {
		_ = close(&h_p28)
		_ = re.destroy(&panel_p28)
	}
	h_p28.pub_layout = re.layout_generation(&panel_p28)
	h_p28.pub_damage = re.state(&panel_p28).generation
	h_p28.pub_surface = 7
	h_p28.live_surface = 7
	h_p28.last.publish = true
	h_p28.last.place_count = 1
	h_p28.last.places[0] = {id = 42, slot = 3, incarnation = 7}
	_, first_err_p28 := client(&h_p28, re.Client{})
	saved_lifetime_p28 := last_lifetime
	fa_p28 := Indep_Fail_Allocator{remaining = 0, inner = context.allocator}
	old_p28 := context.allocator
	context.allocator = runtime.Allocator{indep_fail_allocator_proc, &fa_p28}
	attached_p28 := attached_ok(&h_p28)
	_, second_err_p28 := client(&h_p28, re.Client{viewport = directed_viewport})
	_, busy_err_p28 := client(&h_p28, re.Client{viewport = directed_viewport})
	attach_nil_p28 := attach(&h_p28, nil, context.allocator)
	attach_zero_p28 := attach(&h_p28, &panel_p28, runtime.Allocator{})
	attach_busy_p28 := attach(&h_p28, &panel_p28, context.allocator)
	finite_p28 := finite64(math.inf_f64(1))
	last_lifetime = 900
	lifetime_p28 := new_lifetime()
	frame_p28 := last_frame(&h_p28)
	context.allocator = old_p28
	last_lifetime = saved_lifetime_p28
	testing.expect(t, attached_p28)
	testing.expect_value(t, first_err_p28, re.Error.Invalid)
	testing.expect_value(t, second_err_p28, re.Error.None)
	testing.expect_value(t, busy_err_p28, re.Error.Busy)
	testing.expect_value(t, attach_nil_p28, re.Error.Invalid)
	testing.expect_value(t, attach_zero_p28, re.Error.Invalid)
	testing.expect_value(t, attach_busy_p28, re.Error.Busy)
	testing.expect(t, !finite_p28)
	testing.expect_value(t, lifetime_p28, u64(901))
	testing.expect(t, frame_p28.publish && frame_p28.place_count == 1)
	testing.expect_value(t, fa_p28.calls, 0)
	testing.expect_value(t, fa_p28.remaining, 0)
}

// Replay: consecutive attaches take successive lifetimes with a
// fresh decisions state each; after both hosts close, a saturated
// lifetime counter refuses the next attach with .Overflow and
// leaves the would-be host zeroed. The saved counter is restored.
@(test)
replay_attach_lifetime_episodes_p28 :: proc(t: ^testing.T) {
	saved_p28 := last_lifetime
	last_lifetime = 100
	panel1_p28: re.Panel
	h1_p28: Host
	if !directed_attach(t, &panel1_p28, &h1_p28, true) {return}
	defer {
		_ = close(&h1_p28)
		_ = re.destroy(&panel1_p28)
	}
	testing.expect_value(t, h1_p28.attach_lifetime, u64(101))
	testing.expect_value(t, h1_p28.dec, d.State{layout = 1, damage = 1, surface = 1})
	panel2_p28: re.Panel
	h2_p28: Host
	if !directed_attach(t, &panel2_p28, &h2_p28, true) {return}
	defer {
		_ = close(&h2_p28)
		_ = re.destroy(&panel2_p28)
	}
	testing.expect_value(t, h2_p28.attach_lifetime, u64(102))
	testing.expect(t, h2_p28.attach_lifetime != h1_p28.attach_lifetime)
	testing.expect_value(t, h2_p28.dec, d.State{layout = 1, damage = 1, surface = 1})
	testing.expect_value(t, close(&h1_p28), re.Error.None)
	testing.expect_value(t, close(&h2_p28), re.Error.None)
	last_lifetime = max(u64)
	h3_p28: Host
	// Saturation refuses before ev.attach consumes the panel.
	testing.expect_value(t, attach(&h3_p28, &panel1_p28, context.allocator), re.Error.Overflow)
	testing.expect(t, h3_p28.self == nil && h3_p28.attach_lifetime == 0 && h3_p28.panel == nil)
	last_lifetime = saved_p28
}
