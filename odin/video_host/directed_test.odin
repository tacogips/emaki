#+build darwin
#+test
package video_host

// Directed integration tests for the review findings in review.md:
// erased GPU/transfer failures, unverified composer reports,
// quarantine-retry refusal, service-callback validation and
// reentrancy, reading exclusions before allocation, pre-admission
// rollback, copied-host close, last-frame revalidation, and
// off-thread entry leaving shared storage untouched.

import "core:math"
import "core:sync"
import "core:testing"
import "core:thread"
import gpu "../../vendor/gekko/gpu"
import d "decisions"
import ev "../editor_video"
import re "../rich_editor"
import rp "../rich_paint"
import ty "../typography"
import window "../../vendor/gekko/window"
import vp "../video_pass"
import pb "../../vendor/gekko/pixel_buffer"

@(private)
directed_key :: proc() -> d.Key {
	return {lifetime = 11, surface = 22, frame = 33, batch = 44, layout = 55, damage = 66, placements = 77}
}

// Fabricate an occupied host in phase Succeeded (or Discarded) with
// the exact production key, without touching a composer.
@(private)
directed_succeeded_host :: proc(h: ^Host) {
	h.self = h
	h.has_ticket = true
	h.ticket = {run = 1, slot = 0, inc = 1, seq = 1, layout = 55, damage = 66}
	h.key = directed_key()
	h.has_key = true
	h.live_layout = 55
	h.live_damage = 66
	h.live_surface = 22
	h.dec = d.initial_state()
	_, _ = d.apply_event(&h.dec, .Begin, 1, 0, true)
	h.dec.layout = 55
	h.dec.damage = 66
	h.dec.surface = 22
	h.dec.saved_layout = 55
	h.dec.saved_damage = 66
	h.dec.saved_surface = 22
	_, _ = d.apply_event(&h.dec, .Authorize, 1, 0, true)
	_, _ = d.apply_event(&h.dec, .Submit, 1, 0, true)
	_, _ = d.apply_event(&h.dec, .Success, 1, 0, true)
	h.transfer_ok = true
	h.terminal_ok = true
}

@(private)
directed_report :: proc(h: ^Host, status: pb.Status, publish: bool) -> vp.Report {
	return {
		key = h.rec_key,
		command = h.rec_command,
		accepted = true,
		retired = true,
		publish = publish,
		status = status,
	}
}

@(test)
directed_finish_retired_preserves_gpu_failure :: proc(t: ^testing.T) {
	h: Host
	directed_succeeded_host(&h)
	h.sticky = .GPU
	r := directed_report(&h, .GPU_Error, true)
	res := finish_retired(&h, r, true, true)
	testing.expect(t, res.retired)
	testing.expect(t, !res.publish)
	testing.expect_value(t, res.err, re.Error.GPU)
	testing.expect_value(t, h.dec.phase, int(d.Phase.Gone))
	testing.expect_value(t, h.dec.releases, 1)
	testing.expect_value(t, h.last.err, re.Error.GPU)
	testing.expect(t, !h.has_ticket)
}

@(test)
directed_finish_retired_preserves_transfer_failure :: proc(t: ^testing.T) {
	h: Host
	directed_succeeded_host(&h)
	h.transfer_ok = false
	h.sticky = .Paint
	r := directed_report(&h, .Ok, true)
	res := finish_retired(&h, r, false, true)
	testing.expect(t, res.retired)
	testing.expect(t, !res.publish)
	testing.expect_value(t, res.err, re.Error.Paint)
}

@(test)
directed_finish_retired_happy_path_publishes_once :: proc(t: ^testing.T) {
	h: Host
	directed_succeeded_host(&h)
	r := directed_report(&h, .Ok, true)
	res := finish_retired(&h, r, true, true)
	testing.expect(t, res.retired && res.publish)
	testing.expect_value(t, res.err, re.Error.None)
	testing.expect_value(t, h.dec.releases, 1)
	// A second finish on the retired record cannot release again:
	// the ticket is gone, so observation is Stale at the seam.
	testing.expect(t, !h.has_ticket)
}

@(test)
directed_unverified_report_rejected :: proc(t: ^testing.T) {
	h: Host
	directed_succeeded_host(&h)
	r := directed_report(&h, .Ok, true)
	r.command ~= 1
	res := finish_retired(&h, r, true, true)
	testing.expect(t, !res.retired && !res.publish)
	testing.expect_value(t, res.err, re.Error.Paint)
	// Debt and pins stay occupied; the attempt did not advance.
	testing.expect(t, h.has_ticket)
	testing.expect_value(t, h.dec.phase, int(d.Phase.Succeeded))
	testing.expect_value(t, h.dec.releases, 0)
}

// --- service callback validation --------------------------------------------

@(private)
Directed_Svc :: struct {
	h:          ^Host,
	mode:       int, // 0 NaN, 1 unknown kind, 2 Down miss, 3 recursive probe
	inner:      re.Error,
	inner_done: bool,
}

@(private)
directed_service_cb :: proc(user: rawptr, view: re.Service_View) -> re.Service_Action {
	ctx := (^Directed_Svc)(user)
	switch ctx.mode {
	case 0:
		return {kind = .Continue, x = math.nan_f64(), y = 0}
	case 1:
		return {kind = re.Service_Action_Kind(99)}
	case 2:
		return {kind = .Down, x = 1e6, y = 1e6}
	case 3:
		ctx.inner = service(ctx.h)
		_ = last_frame(ctx.h) // copied read is allowed inside the callback
		ctx.inner_done = true
		return {kind = .Continue}
	}
	return {kind = .Continue}
}

@(private)
directed_attach :: proc(t: ^testing.T, p: ^re.Panel, h: ^Host, focused: bool) -> bool {
	font, fstatus := ty.named_font("Helvetica")
	if !testing.expect_value(t, fstatus, ty.Status.Ok) {
		return false
	}
	style := re.Style {
		font = {size = 16, weight = 400, line_height = 20, family = font},
		font_key = 1,
		wrap = true,
		cursor = .Bar,
		foreground = {0, 0, 0, 1},
		caret = {0, 0, 0, 1},
	}
	if !testing.expect_value(t, init_panel(p, style), re.Error.None) {
		return false
	}
	vp0 := re.Viewport {
		bounds = {10, 20, 600, 440},
		clip = {10, 20, 600, 440},
		focused = focused,
		metrics = {width = 640, height = 480, scale = 1, pixel_w = 640, pixel_h = 480, revision = 1},
	}
	if !testing.expect_value(t, re.configure(p, vp0, style).err, re.Error.None) {
		return false
	}
	if focused {
		if !testing.expect_value(t, re.layout(p), re.Error.None) {
			return false
		}
	}
	return testing.expect_value(t, attach(h, p, context.allocator), re.Error.None)
}

@(private)
init_panel :: proc(p: ^re.Panel, style: re.Style) -> re.Error {
	return re.init(p, "Hello\n", nil, style)
}

@(test)
directed_service_validation_and_recursion :: proc(t: ^testing.T) {
	panel: re.Panel
	h: Host
	if !directed_attach(t, &panel, &h, true) {return}
	defer {
		_ = close(&h)
		_ = re.destroy(&panel)
	}
	for mode in 0 ..< 3 {
		ctx := Directed_Svc{h = &h, mode = mode}
		h.service_cb = directed_service_cb
		h.service_user = &ctx
		act, err := ad_on_service(&h, 7)
		testing.expect_value(t, err, re.Error.Invalid)
		testing.expect_value(t, act.kind, re.Service_Action_Kind.Continue)
		// Guards are restored after every refused offer.
		testing.expect(t, !h.busy)
		testing.expect_value(t, panel.busy, 0)
	}
	// Recursive entry from inside the callback is Busy; the copied
	// last_frame read succeeds without disturbing the host.
	{
		ctx := Directed_Svc{h = &h, mode = 3}
		h.service_cb = directed_service_cb
		h.service_user = &ctx
		_, err := ad_on_service(&h, 7)
		testing.expect_value(t, err, re.Error.None)
		testing.expect(t, ctx.inner_done)
		testing.expect_value(t, ctx.inner, re.Error.Busy)
		testing.expect(t, !h.busy)
	}
}

@(private)
directed_reading_handler :: proc(user: rawptr, p: ^re.Panel, key: re.Reading_Key) -> re.Error {
	return .None
}

@(private)
directed_viewport :: proc(user: rawptr, m: window.Metrics, active: bool) -> re.Viewport {
	return {metrics = m, focused = active}
}

@(test)
directed_reading_exclusions_and_admission_rollback :: proc(t: ^testing.T) {
	panel: re.Panel
	h: Host
	if !directed_attach(t, &panel, &h, false) {return}
	defer {
		_ = close(&h)
		_ = re.destroy(&panel)
	}
	obs_user := panel.media_observer.user
	// Finite reading refuses the attached panel before any window
	// work, with the observer untouched. (focused=false isolates
	// media_attached as the refusal reason.)
	r := re.run_reading_session(&panel, "t", nil, directed_reading_handler, {}, 1000)
	testing.expect_value(t, r.status, re.Reading_Session_Status.Busy)
	testing.expect(t, panel.media_attached)
	testing.expect_value(t, panel.media_observer.user, obs_user)
	testing.expect_value(t, panel.adapters, 0)
	// Pre-admission refusal (panel busy) rolls the run markers back:
	// the host is not bricked and close/detach still work.
	panel.busy = 1
	out := run_window(&h, window.Config{}, re.Client{viewport = directed_viewport})
	panel.busy = 0
	testing.expect_value(t, out.status, window.Retirement_Status.Busy)
	testing.expect(t, !h.run_active)
	testing.expect(t, !h.client_made)
	testing.expect(t, !h.cont.admitted)
	// A decorated client with a reading handler is excluded before
	// allocation in the plain entry as well.
	c, cerr := client(&h, re.Client{viewport = directed_viewport})
	testing.expect_value(t, cerr, re.Error.None)
	res, err := re.run_window(&panel, window.Config{}, c, directed_reading_handler)
	testing.expect_value(t, err, re.Error.Invalid)
	testing.expect_value(t, res.failure, window.Failure.Bad_Config)
	// Copied host is rejected by close, never a silent success.
	orig := h
	copied := orig
	testing.expect_value(t, close(&copied), re.Error.Invalid)
	testing.expect_value(t, close(&h), re.Error.None)
	testing.expect(t, !panel.media_attached)
}

// --- last-frame revalidation --------------------------------------------------

@(test)
directed_last_frame_revalidation :: proc(t: ^testing.T) {
	panel: re.Panel
	h: Host
	if !directed_attach(t, &panel, &h, true) {return}
	defer {
		_ = close(&h)
		_ = re.destroy(&panel)
	}
	h.last = {
		phase = .Gone,
		err = .None,
		publish = true,
	}
	h.last.places[0] = {id = 9, slot = 1, incarnation = 3}
	h.last.place_count = 1
	h.pub_layout = re.layout_generation(&panel)
	h.pub_damage = re.state(&panel).generation
	h.pub_surface = h.live_surface
	// Fresh authority: the copied record is preserved verbatim.
	got := last_frame(&h)
	testing.expect(t, got.publish && got.place_count == 1)
	// Authority movement (new damage generation) invalidates it.
	h.pub_damage += 1
	got2 := last_frame(&h)
	testing.expect(t, !got2.publish && got2.place_count == 0)
	// Closing invalidates even a fresh record.
	h.pub_damage = re.state(&panel).generation
	h.dec.closing = true
	got3 := last_frame(&h)
	testing.expect(t, !got3.publish && got3.place_count == 0)
}

// --- off-thread entry ---------------------------------------------------------

@(private)
Off_Thread_Result :: struct {
	prog:   re.Window_Outcome,
	out:    re.Window_Outcome,
	ran:    bool,
	out2:   re.Window_Outcome,
	ran_vh: bool,
}

@(private)
off_thread_main :: proc(th: ^thread.Thread) {
	r := (^Off_Thread_Result)(th.data)
	r.prog = re.progress_window(r_prog_cont)
	r.out = re.window_outcome(r_prog_cont)
	r.ran = true
	r.out2 = progress(r_prog_host)
	r.ran_vh = true
}

@(private)
r_prog_cont: ^re.Window_Continuation

@(private)
r_prog_host: ^Host

@(test)
directed_off_thread_entry_untouched :: proc(t: ^testing.T) {
	cont := re.Window_Continuation {
		done = true,
		admitted = true,
		outcome = {status = .Done, timed_out = true, host_err = .GPU},
	}
	h: Host
	res := Off_Thread_Result{}
	r_prog_cont = &cont
	r_prog_host = &h
	defer {
		r_prog_cont = nil
		r_prog_host = nil
	}
	th := thread.create(off_thread_main)
	th.data = &res
	thread.start(th)
	thread.join(th)
	thread.destroy(th)
	testing.expect(t, res.ran && res.ran_vh)
	for o in ([3]re.Window_Outcome{res.prog, res.out, res.out2}) {
		testing.expect_value(t, o.status, window.Retirement_Status.Wrong_Thread)
		testing.expect_value(t, o.result, window.Result{})
		testing.expect(t, !o.timed_out)
		testing.expect_value(t, o.host_err, re.Error.Invalid)
	}
	// Shared continuation/host storage is byte-identical afterwards.
	testing.expect_value(t, cont.outcome.status, window.Retirement_Status.Done)
	testing.expect(t, cont.outcome.timed_out)
	testing.expect_value(t, cont.outcome.host_err, re.Error.GPU)
	testing.expect(t, h.self == nil && !h.run_active)
}

// --- quarantine retry refusal -------------------------------------------------

@(test)
directed_quarantine_retry_refused :: proc(t: ^testing.T) {
	h: Host
	directed_succeeded_host(&h)
	// Rewind to a pinned Discarded attempt.
	h.dec = d.initial_state()
	h.dec.layout = 55
	h.dec.damage = 66
	h.dec.surface = 22
	_, _ = d.apply_event(&h.dec, .Begin, 1, 0, true)
	h.dec.saved_layout = 55
	h.dec.saved_damage = 66
	h.dec.saved_surface = 22
	_, _ = d.apply_event(&h.dec, .Discard, 1, 0, true)
	_, _ = d.apply_event(&h.dec, .Quarantine, 1, 0, true)
	testing.expect(t, h.dec.pinned)
	h.sticky = .Paint
	pre_phase := h.dec.phase
	res := ad_observe_internal(&h, h.ticket, .Retry, h.ticket.metrics, true, false, 22, 55, 66)
	testing.expect(t, !res.retired)
	testing.expect_value(t, res.err, re.Error.Paint)
	testing.expect_value(t, h.dec.phase, pre_phase)
	testing.expect(t, h.dec.pinned)
	testing.expect(t, h.has_ticket)
}

// --- Staged shutdown resume and latched refusal ------------------------------

@(test)
directed_shutdown_stage_resume_and_latch :: proc(t: ^testing.T) {
	panel: re.Panel
	h: Host
	if !directed_attach(t, &panel, &h, true) {return}
	defer {
		_ = close(&h)
		_ = re.destroy(&panel)
	}
	renderer: gpu.Renderer
	// Composer close already succeeded on an earlier turn; the ordered
	// unbind is refused Busy while the panel is busy. The resume turn
	// must not re-close the composer and must finish the unbind.
	h.composer_inited = true
	h.composer_closed = true
	h.media.ordered_bound = true
	h.media.bound_renderer = &renderer
	panel.busy = 1
	testing.expect_value(t, ad_shutdown_internal(&h, &renderer), re.Error.Busy)
	testing.expect(t, h.media.ordered_bound)
	testing.expect_value(t, h.shutdown_stage, 1)
	panel.busy = 0
	testing.expect_value(t, ad_shutdown_internal(&h, &renderer), re.Error.None)
	testing.expect(t, !h.media.ordered_bound)
	testing.expect_value(t, h.shutdown_stage, 2)
	// A latched destruction failure is returned verbatim on every
	// later turn without advancing or retrying any stage.
	h2: Host
	h2.self = &h2
	h2.composer_inited = true
	h2.shutdown_err = .Paint
	testing.expect_value(t, ad_shutdown_internal(&h2, &renderer), re.Error.Paint)
	testing.expect_value(t, h2.shutdown_stage, 0)
}

// --- Outcome reads across the run lifecycle ----------------------------------

@(test)
directed_outcome_across_lifecycle :: proc(t: ^testing.T) {
	h: Host
	h.self = &h
	h.thread = int(sync.current_thread_id())
	// Before admission: Invalid with a zero result, from both the
	// progress and cached-outcome surfaces.
	o1 := progress(&h)
	testing.expect_value(t, o1.status, window.Retirement_Status.Invalid)
	testing.expect_value(t, o1.result, window.Result{})
	testing.expect(t, !o1.timed_out)
	o2 := outcome(&h)
	testing.expect_value(t, o2.status, window.Retirement_Status.Invalid)
	// Admitted but the token was already invalidated: Stale, zero
	// result, no timeout, first host error preserved.
	h.cont.admitted = true
	h.cont.outcome = {status = .Pending, host_err = .GPU}
	o3 := progress(&h)
	testing.expect_value(t, o3.status, window.Retirement_Status.Stale)
	testing.expect_value(t, o3.result, window.Result{})
	testing.expect(t, !o3.timed_out)
	testing.expect_value(t, o3.host_err, re.Error.GPU)
	// Recursive admission is Busy and reads no prior outcome as its own.
	{
		panel2: re.Panel
		h2: Host
		if directed_attach(t, &panel2, &h2, false) {
			h2.cont.admitted = true
			h2.cont.outcome = {status = .Pending, host_err = .None}
			busy := run_window(&h2, window.Config{}, re.Client{viewport = directed_viewport})
			testing.expect_value(t, busy.status, window.Retirement_Status.Busy)
			testing.expect_value(t, busy.result, window.Result{})
			testing.expect(t, !busy.timed_out)
			h2.cont.admitted = false
			testing.expect_value(t, close(&h2), re.Error.None)
			_ = re.destroy(&panel2)
		}
	}
	// After Done: progress is Stale with a zero result while the
	// cached outcome stays readable verbatim (timeout and first
	// failure included).
	h.cont.done = true
	h.cont.outcome = {
		status    = .Done,
		timed_out = true,
		result    = {failure = .Gpu},
		host_err  = .GPU,
	}
	o4 := progress(&h)
	testing.expect_value(t, o4.status, window.Retirement_Status.Stale)
	testing.expect_value(t, o4.result, window.Result{})
	testing.expect(t, !o4.timed_out)
	testing.expect_value(t, o4.host_err, re.Error.GPU)
	o5 := outcome(&h)
	testing.expect_value(t, o5.status, window.Retirement_Status.Done)
	testing.expect(t, o5.timed_out)
	testing.expect_value(t, o5.result.failure, window.Failure.Gpu)
	testing.expect_value(t, o5.host_err, re.Error.GPU)
	// A copied host reads Invalid, never the original's outcome.
	copied := h
	testing.expect_value(t, outcome(&copied).status, window.Retirement_Status.Invalid)
}

// --- Review round 2: quarantine predicate, frozen freshness, unbind -------

@(test)
directed_retry_quarantine_predicate :: proc(t: ^testing.T) {
	// .Phase cleanup failure with all tickets drained: permanent.
	r: vp.Report
	r.status = .Phase
	r.stage = .Cleanup
	testing.expect(t, retry_quarantines(r))
	// A ticket still .Bound: independent drain continues first.
	r.results[0].phase = .Bound
	testing.expect(t, !retry_quarantines(r))
	r.results[0].phase = .Vacant
	r.results[1].phase = .Bound
	testing.expect(t, !retry_quarantines(r))
	// Merely .Pending with drained tickets: still retryable.
	r.results[1].phase = .Vacant
	r.status = .Pending
	testing.expect(t, !retry_quarantines(r))
}

// Drive the real Retry seam against a fabricated composer in the
// permanent-cleanup-failure state (Submitted_No_Token, retirement
// failed, stage Cleanup): while a ticket is still .Bound the Retry
// continues independent ticket drain (sticky latched, not pinned);
// once every ticket is .Vacant the same .Phase report quarantines
// permanently (pinned, Fault+Quarantine), and a further Retry is
// refused without touching the phase or pins.
@(test)
directed_retry_quarantine_transition :: proc(t: ^testing.T) {
	h: Host
	directed_succeeded_host(&h)
	// Rewind to a Discarded attempt (Retry phase gate admits 4..6).
	h.dec = d.initial_state()
	h.dec.layout = 55
	h.dec.damage = 66
	h.dec.surface = 22
	_, _ = d.apply_event(&h.dec, .Begin, 1, 0, true)
	h.dec.saved_layout = 55
	h.dec.saved_damage = 66
	h.dec.saved_surface = 22
	h.sticky = .None
	_, _ = d.apply_event(&h.dec, .Discard, 1, 0, true)
	testing.expect_value(t, h.dec.phase, int(d.Phase.Discarded))
	// Fabricate the composer: verified identity, terminal seen, painter
	// retirement failed in Cleanup, one ticket still Bound.
	h.composer.self = &h.composer
	h.composer.active = true
	h.composer.terminal_seen = true
	h.composer.state.phase = .Submitted_No_Token
	h.composer.state.hold = .Quarantine
	h.composer.state.sticky_failure = true
	h.composer.state.retirement_failed = true
	h.composer.batch.accepted = true
	h.composer.batch.failed = .Cleanup
	h.composer.batch.painter = .Callback
	h.composer.batch.count = 1
	h.composer.batch.entries[0].result.phase = .Bound
	h.composer.binding.command = 4242
	h.rec_key = h.composer.key
	h.rec_command = 4242
	// Bound ticket: independent drain continues, sticky latched, no pin.
	res1 := ad_observe_internal(&h, h.ticket, .Retry, h.ticket.metrics, true, false, 22, 55, 66)
	testing.expect(t, !res1.retired && !res1.publish)
	testing.expect_value(t, res1.err, re.Error.Paint)
	testing.expect_value(t, h.sticky, re.Error.Paint)
	testing.expect(t, !h.dec.pinned)
	testing.expect(t, h.has_ticket)
	// All tickets Vacant: the same .Phase cleanup report quarantines.
	h.composer.batch.entries[0].result.phase = .Vacant
	res2 := ad_observe_internal(&h, h.ticket, .Retry, h.ticket.metrics, true, false, 22, 55, 66)
	testing.expect(t, !res2.retired && !res2.publish)
	testing.expect_value(t, res2.err, re.Error.Paint)
	testing.expect(t, h.dec.pinned)
	testing.expect(t, h.has_ticket)
	// Permanent quarantine refuses even Retry; phase and pins intact.
	pre_phase := h.dec.phase
	res3 := ad_observe_internal(&h, h.ticket, .Retry, h.ticket.metrics, true, false, 22, 55, 66)
	testing.expect(t, !res3.retired)
	testing.expect_value(t, res3.err, re.Error.Paint)
	testing.expect_value(t, h.dec.phase, pre_phase)
	testing.expect(t, h.dec.pinned && h.has_ticket)
}

@(test)
directed_frozen_fresh_rejects_stale_resident :: proc(t: ^testing.T) {
	h: Host
	testing.expect(t, frozen_fresh(&h, 7))
	h.frozen_count = 1
	h.frozen[0] = {slot = 5, id = 42, layout = 7}
	testing.expect(t, !frozen_fresh(&h, 7))
	h.frozen_count = 0
	testing.expect(t, frozen_fresh(&h, 7))
}

@(test)
directed_unbind_renderer_mismatch_refused :: proc(t: ^testing.T) {
	panel: re.Panel
	h: Host
	if !directed_attach(t, &panel, &h, true) {return}
	defer {
		_ = close(&h)
		_ = re.destroy(&panel)
	}
	a, b: gpu.Renderer
	h.media.ordered_bound = true
	h.media.bound_renderer = &a
	testing.expect_value(t, ev.ordered_unbind(&h.media, &b), re.Error.Invalid)
	testing.expect(t, h.media.ordered_bound)
	testing.expect_value(t, h.media.bound_renderer, &a)
	// Unbind with the matched renderer so the deferred close can
	// detach (leaving the binding in place would refuse it).
	testing.expect_value(t, ev.ordered_unbind(&h.media, &a), re.Error.None)
	testing.expect(t, !h.media.ordered_bound)
}

@(test)
directed_resolve_stale_fallback_refused :: proc(t: ^testing.T) {
	panel: re.Panel
	h: Host
	if !directed_attach(t, &panel, &h, true) {return}
	defer {
		_ = close(&h)
		_ = re.destroy(&panel)
	}
	st := re.state(&panel)
	layout_now := re.layout_generation(&panel)
	testing.expect(t, layout_now != 0 && layout_now <= st.generation)
	h.has_ticket = true
	h.freeze_ok = true
	req := rp.Media_Request{id = 42}
	h.frozen[0] = {slot = 5, id = 42, layout = layout_now, request = req}
	h.frozen_count = 1
	place, ok := ad_resolve(&h, req, 0, layout_now, st.generation)
	testing.expect(t, !ok)
	testing.expect_value(t, place.video, false)
}

@(test)
directed_legacy_refusal_is_bad_config :: proc(t: ^testing.T) {
	panel: re.Panel
	h: Host
	if !directed_attach(t, &panel, &h, false) {return}
	defer {
		_ = close(&h)
		_ = re.destroy(&panel)
	}
	c, cerr := client(&h, re.Client{viewport = directed_viewport})
	testing.expect_value(t, cerr, re.Error.None)
	// Busy panel: pre-admission refusal projects Bad_Config/.Busy on
	// the legacy surface (never a zero result).
	panel.busy = 1
	res, err := re.run_window(&panel, window.Config{}, c)
	panel.busy = 0
	testing.expect_value(t, err, re.Error.Busy)
	testing.expect_value(t, res.failure, window.Failure.Bad_Config)
	// Before admission the cached-outcome surface reads Invalid with
	// a zeroed result; the refusal is never cached as its own outcome.
	o := re.window_outcome(&h.cont)
	testing.expect_value(t, o.status, window.Retirement_Status.Invalid)
	testing.expect_value(t, o.result, window.Result{})
}

// --- Off-thread run/outcome entry against an attached panel ----------------

@(private)
Off_Thread_Run_Result :: struct {
	ran:      bool,
	vh_run:   re.Window_Outcome,
	ordered:  re.Window_Outcome,
	vh_out:   re.Window_Outcome,
	legacy:   window.Result,
	legacy_e: re.Error,
}

@(private)
off_thread_run_main :: proc(th: ^thread.Thread) {
	r := (^Off_Thread_Run_Result)(th.data)
	r.vh_run = run_window(r_run_host, window.Config{}, re.Client{viewport = directed_viewport})
	r.ordered = re.run_ordered_window(r_run_panel, window.Config{}, r_run_client)
	r.vh_out = outcome(r_run_host)
	r.legacy, r.legacy_e = re.run_window(r_run_panel, window.Config{}, r_run_client)
	r.ran = true
}

@(private)
r_run_host: ^Host
@(private)
r_run_panel: ^re.Panel
@(private)
r_run_client: re.Client

@(test)
directed_off_thread_run_and_outcome_untouched :: proc(t: ^testing.T) {
	panel: re.Panel
	h: Host
	if !directed_attach(t, &panel, &h, false) {return}
	defer {
		_ = close(&h)
		_ = re.destroy(&panel)
	}
	c, cerr := client(&h, re.Client{viewport = directed_viewport})
	testing.expect_value(t, cerr, re.Error.None)
	res := Off_Thread_Run_Result{}
	r_run_host, r_run_panel, r_run_client = &h, &panel, c
	defer {
		r_run_host, r_run_panel, r_run_client = nil, nil, {}
	}
	th := thread.create(off_thread_run_main)
	th.data = &res
	thread.start(th)
	thread.join(th)
	thread.destroy(th)
	testing.expect(t, res.ran)
	for o in ([3]re.Window_Outcome{res.vh_run, res.ordered, res.vh_out}) {
		testing.expect_value(t, o.status, window.Retirement_Status.Wrong_Thread)
		testing.expect_value(t, o.result, window.Result{})
		testing.expect_value(t, o.host_err, re.Error.Invalid)
	}
	testing.expect_value(t, res.legacy.failure, window.Failure.Bad_Config)
	testing.expect_value(t, res.legacy_e, re.Error.Invalid)
	// Panel and continuation are untouched: no admission, no adapter.
	testing.expect_value(t, panel.adapters, 0)
	testing.expect_value(t, panel.busy, 0)
	testing.expect(t, !h.cont.admitted && !h.cont.done && !h.run_active)
}
