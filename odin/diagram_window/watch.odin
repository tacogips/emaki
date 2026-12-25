#+build darwin
package emaki_diagram_window

// Hot reload of external shape libraries (--library). The window owns a diagram_watch.Watcher
// and drives it from the service tick only: never from a draw, a completion or a GPU callback.
//
// One poll is a single guarded transaction (host_enter ... host_leave): Pass 1, parse, merge,
// document and history compatibility, preflight of every checked counter, presenter staging
// against the candidate, Pass 2, controller bind, commit. A failure at any step discards the
// candidate and leaves the editor, controller, presenter, lifecycle and watcher's active set
// exactly as they were. Success switches editor catalog, controller binding, presenter, source
// and generation together and requests one display.
//
// See odin/diagram_watch/design.md.

import "core:fmt"
import catalog "../diagram_catalog"
import edit "../diagram_edit"
import input "../diagram_input"
import presenter "../diagram_presenter"
import dview "../diagram_view"
import watch "../diagram_watch"
import gm "../../vendor/gekko/gpu"
import paths "../../vendor/gekko/paths"

Reload_Outcome :: enum u8 {
	Skipped, // gated off: not configured, stopping, busy, not due, not live
	Unchanged, // identical bytes: zero parses, zero damage
	Failed, // read, parse or merge failure: previous catalog stays
	Cached, // a known semantic conflict for these bytes and generation
	Rejected, // compatibility, preflight, staging, verification or bind rejected the candidate
	Committed, // a new catalog is live
}

Reload_Stats :: struct {
	ticks:     int, // admitted attempts
	unchanged: int,
	failed:    int,
	cached:    int,
	rejected:  int,
	commits:   int,
	wakes:     int, // display requests issued for a reload
}

// The pure admission of a reload by the lifecycle: live, unfailed, gen below the maximum, the
// proposed generation exactly gen + 1 and room for one descriptor and one demand increment.
lc_catalog_admit :: proc(lc: ^Lifecycle, gen_now: u64) -> bool {
	if lc.phase != .Live || lc.failed {return false}
	next, ok := watch.succ(lc.gen)
	if !ok || gen_now != next {return false}
	return lc.dsc < max(u64) && lc.demand < max(u64)
}

// Applies a catalog reload to the lifecycle. Rejection is (false, false) with the lifecycle
// byte for byte unchanged. Success adopts the generation, advances the descriptor revision and
// the damage serial once each and wants a display request only when none is outstanding and
// drawing is neither suspended nor deferred.
lc_catalog_reloaded :: proc(lc: ^Lifecycle, gen_now: u64) -> (accepted: bool, want: bool) {
	if !lc_catalog_admit(lc, gen_now) {return false, false}
	lc.gen = gen_now
	lc.dsc += 1
	lc.demand += 1
	if lc.susp || lc.deferred {return true, false}
	was := lc.req
	lc.req = true
	return true, !was
}

// Receives the epoch of the new catalog identity and the total active shape count, builtins
// included, after a verified publication and coherent binding.
Reloaded_Hook :: struct {
	data: rawptr,
	call: proc(data: rawptr, catalog_epoch: u64, shape_count: int),
}

// ---- presenter slots --------------------------------------------------------------------------

active_presenter :: proc(h: ^Host) -> ^presenter.Presenter {
	if h.active_slot == 0 {return &h.prs}
	return &h.prs2
}

spare_presenter :: proc(h: ^Host) -> ^presenter.Presenter {
	if h.active_slot == 0 {return &h.prs2}
	return &h.prs
}

// ---- startup ------------------------------------------------------------------------------------

// Creates the watcher and runs the first observation. On success the candidate is outstanding
// (borrowed from the watcher) and h.active_cat points at it; host_open_document validates the
// document against it, verifies Pass 2 and accepts.
host_libs_start :: proc(h: ^Host, libs: []string) -> bool {
	w, err := new(watch.Watcher, h.allocator)
	if err != nil {
		diag(h, "out of memory")
		return false
	}
	h.libs = w
	h.up += {.Watcher}
	reader := h.reader
	if reader.read == nil {
		reader = default_reader(h)
	}
	switch watch.watcher_init(w, h.allocator, reader, libs, &h.catalog_res.catalog) {
	case .Ok:
	case .Bad_Count, .Bad_Path, .Duplicate_Path:
		diag(h, "invalid library paths")
		return false
	case .Allocation:
		diag(h, "out of memory")
		return false
	}
	if watch.observe(w, 0) != .Proposal {
		if h.recover && watch.recovery_safe(w) {
			h.degraded = true // the builtin catalog stays active and the watcher keeps polling
			return true
		}
		diag(h, "%s", watch.diag_string(&w.diag))
		return false
	}
	h.active_cat = watch.proposal_catalog(w)
	return true
}

// Completes a degraded startup once every builtin owner exists and is coherent. Only then is the
// first diagnostic kept as the warning and written once. Nothing is accepted or retired.
host_degraded_finish :: proc(h: ^Host) -> bool {
	w := h.libs
	text := watch.diag_string(&w.diag)
	if !host_single_authority(h) {
		diag(h, "%s", text)
		return false
	}
	set_library_warning(h, text)
	if !h.quiet {
		fmt.eprintfln("diagram-window: libraries: %s", text)
	}
	watch.note_attempt(w, host_clock(h))
	return true
}

// Completes startup after the document, session, controller and presenter exist: Pass 2, then
// publication. A failure leaves the proposal outstanding for host_destroy to discard.
host_libs_finish :: proc(h: ^Host) -> bool {
	w := h.libs
	if !watch.verify(w) {
		diag(h, "%s", watch.diag_string(&w.diag))
		return false
	}
	if !watch.accept(w) {
		diag(h, "cannot publish the shape libraries")
		return false
	}
	watch.retire(w)
	h.active_cat = watch.active_catalog(w)
	watch.note_attempt(w, host_clock(h))
	return true
}

// ---- compatibility text ------------------------------------------------------------------------

compat_code_text :: proc(code: edit.Compat_Code) -> string {
	switch code {
	case .Ok:
		return "ok"
	case .Missing_Shape:
		return "missing shape"
	case .Missing_Adjustment:
		return "missing adjustment"
	case .Bad_Label:
		return "label key not declared by the shape"
	case .Missing_Element:
		return "missing element"
	case .Missing_Port:
		return "missing port"
	case .Stale_Port:
		return "stale port"
	case .Geometry:
		return "invalid geometry"
	case .Allocation:
		return "out of memory"
	}
	return "unknown"
}

compat_message :: proc(t: ^watch.Text, rep: edit.Compat_Report) -> string {
	watch.text_put(t, compat_code_text(rep.code))
	if len(rep.id) > 0 {
		watch.text_put(t, " at \"")
		watch.text_put_escaped(t, rep.id)
		watch.text_put(t, "\"")
	}
	switch rep.stack {
	case .Current:
		watch.text_put(t, " in the current document")
	case .Undo:
		watch.text_put(t, " in undo step ")
		watch.text_put_int(t, rep.depth + 1)
	case .Redo:
		watch.text_put(t, " in redo step ")
		watch.text_put_int(t, rep.depth + 1)
	}
	return watch.text_finish(t)
}

// ---- the service routine ----------------------------------------------------------------------

// The only place that polls. Callable with nil native handles and an injected monotonic clock.
// `now` is a nanosecond sample on the monotonic clock. All gates run before any I/O.
host_watch_tick :: proc(h: ^Host, now: u64) -> Reload_Outcome {
	w := h.libs
	if w == nil || h.stopping || h.failed || !lc_live(&h.lc) || .Controller not_in h.up {return .Skipped}
	if h.busy || h.unwinding_draw || !watch.due(w, now) {return .Skipped}
	return host_watch_run(h, now, false)
}

// The manual Reload Libraries action: the same transaction, without waiting for the cadence or
// suppressing an unchanged set.
host_reload_libraries :: proc(h: ^Host) -> Reload_Outcome {
	w := h.libs
	if w == nil || h.stopping || h.failed || !lc_live(&h.lc) || .Controller not_in h.up {return .Skipped}
	if h.busy || h.unwinding_draw || w.stopped {return .Skipped}
	out := host_watch_run(h, host_clock(h), true)
	timer_schedule(h) // the shorter wait after a change applies to the parked timer as well
	return out
}

@(private = "file")
host_watch_run :: proc(h: ^Host, now: u64, force: bool) -> Reload_Outcome {
	w := h.libs
	if !host_enter(h) {return .Skipped}
	h.reload.ticks += 1
	seq := w.diag.seq
	out, want := host_watch_poll(h, force)
	if out == .Committed && h.mode == .Smoke {
		smoke_on_reload(h) // before any display request is issued
	}
	watch.note_attempt(w, max(now, host_clock(h)))
	// Only unchanged polls back off.
	idle := max(h.watch_idle_ns, watch.POLL_INTERVAL_NS)
	h.watch_idle_ns = min(idle * 2, WATCH_IDLE_MAX_NS) if out == .Unchanged else watch.POLL_INTERVAL_NS
	if w.diag.seq != seq && w.diag.len > 0 {
		// The text reaches the window title as well as stderr. update_title defers while the
		// host is held, and host_leave repeats it.
		text := watch.diag_string(&w.diag)
		if !h.quiet {
			fmt.eprintfln("diagram-window: libraries: %s", text)
		}
		set_library_warning(h, text)
		set_status(h, fmt.tprintf("libraries: %s", text))
		consumer_note(h, .Library_Error)
	}
	before := h.display_requests
	host_leave(h)
	// Only a still-outstanding request that nobody else woke is issued here.
	if want && !h.stopping && lc_live(&h.lc) && h.lc.req && !h.lc.susp && !h.lc.deferred && h.display_requests == before {
		h.reload.wakes += 1
		host_request_display(h)
	}
	h.last_reload = out
	return out
}

@(private = "file")
host_watch_poll :: proc(h: ^Host, force: bool) -> (out: Reload_Outcome, want: bool) {
	w := h.libs
	gen := edit.generation(&h.sess)
	switch watch.observe(w, gen, force) {
	case .Busy:
		return .Skipped, false
	case .Unchanged:
		h.reload.unchanged += 1
		return .Unchanged, false
	case .Failed:
		h.reload.failed += 1
		return .Failed, false
	case .Cached:
		h.reload.cached += 1
		return .Cached, false
	case .Proposal:
	}
	return host_reload_stage(h, gen)
}

@(private = "file")
host_reload_reject :: proc(h: ^Host, kind: watch.Reject_Kind, phase: watch.Phase, text: string, gen: u64) -> (Reload_Outcome, bool) {
	watch.reject(h.libs, kind, phase, 0, 0, text, gen)
	h.reload.rejected += 1
	return .Rejected, false
}

// Steps of the design's host transition. Every failure path unwinds exactly what it acquired.
@(private = "file")
host_reload_stage :: proc(h: ^Host, gen: u64) -> (Reload_Outcome, bool) {
	w := h.libs
	cand := watch.proposal_catalog(w)
	cand_view := catalog.view(cand)

	// 1. compatibility of current, undo and redo
	rep: edit.Compat_Report
	if !edit.catalog_validate(&h.sess, cand_view, &rep) {
		tx: watch.Text
		kind := watch.Reject_Kind.Transient
		if edit.compat_is_semantic(rep.code) {kind = .Semantic}
		return host_reload_reject(h, kind, .Compatibility, compat_message(&tx, rep), gen)
	}

	// 2. preflight: every checked counter before any mutation
	next_gen, gen_ok := watch.succ(h.sess.generation)
	if !gen_ok || h.lc.gen != h.sess.generation || !lc_catalog_admit(&h.lc, next_gen) {
		return host_reload_reject(h, .Transient, .Preflight, "lifecycle refuses the reload", gen)
	}
	active := active_presenter(h)
	if active.revision > max(u64) - 2 {
		return host_reload_reject(h, .Transient, .Preflight, "presenter revision exhausted", gen)
	}
	tool_removed := false
	if h.ctrl.tool == .Insert {
		if _, found := catalog.find_index(cand, h.ctrl.tool_shape); !found {tool_removed = true}
	}
	need := u64(1)
	if tool_removed {need = 2}
	if h.ctrl.exhausted || h.ctrl.overlay_rev > max(u64) - need {
		return host_reload_reject(h, .Transient, .Preflight, "overlay revision exhausted", gen)
	}
	epoch, epoch_ok := fresh_epoch()
	if !epoch_ok || epoch <= h.binding.catalog_epoch {
		return host_reload_reject(h, .Transient, .Preflight, "catalog identity counter exhausted", gen)
	}
	new_idx := 0
	{
		old_id := ""
		if old_shapes := shape_defs(h); h.shape_idx >= 0 && h.shape_idx < len(old_shapes) {
			old_id = old_shapes[h.shape_idx].id
		}
		if idx, found := catalog.find_index(cand, old_id); found {
			new_idx = idx
		} else if idx, found = catalog.find_index(cand, BUILTIN_DEFAULT_SHAPE); found {
			new_idx = idx
		}
	}

	// 3. stage the editor view and a second presenter against the candidate
	tok: edit.Catalog_Token
	if !edit.catalog_stage(&h.sess, cand_view, &tok) {
		return host_reload_reject(h, .Transient, .Staging, "cannot stage the editor", gen)
	}
	spare := spare_presenter(h)
	if st := presenter.presenter_init(spare, h.allocator, active.revision); st != .Ok {
		_ = edit.catalog_stage_restore(&h.sess, &tok)
		return host_reload_reject(h, .Transient, .Staging, "cannot create the staging presenter", gen)
	}
	src := presenter.Source {
		session       = &h.sess,
		catalog       = cand,
		session_epoch = h.binding.session_epoch,
		catalog_epoch = epoch,
	}
	{
		m := h.metrics
		if !h.have_metrics || !metrics_ok(m) {
			m = HEADLESS_METRICS
		}
		ov: dview.Overlay
		params := presenter.Frame_Params {
			camera = input.controller_camera(&h.ctrl),
			origin = {0, 0},
			size = {m.width, m.height},
			clip = gm.Rect{0, 0, m.width, m.height},
			target = paths.Target{logical = {m.width, m.height}, pixels = {m.pixel_w, m.pixel_h}},
			overlay = &ov,
		}
		bundle: presenter.Bundle
		if st := presenter.presenter_assemble(spare, src, params, &bundle); st != .Ok {
			presenter.presenter_destroy(spare)
			_ = edit.catalog_stage_restore(&h.sess, &tok)
			return host_reload_reject(h, .Transient, .Staging, "the presenter rejected the candidate", gen)
		}
	}

	// 4. final verification (Pass 2) before anything is bound
	if h.stopping || w.stopped {
		presenter.presenter_destroy(spare)
		_ = edit.catalog_stage_restore(&h.sess, &tok)
		return host_reload_reject(h, .Transient, .Bind, "the window stopped during the reload", gen)
	}
	if !watch.verify(w) {
		presenter.presenter_destroy(spare)
		_ = edit.catalog_stage_restore(&h.sess, &tok)
		return host_reload_reject(h, .Transient, .None, "", gen)
	}
	if h.stopping || w.stopped || !lc_live(&h.lc) || watch.proposal_catalog(w) != cand {
		presenter.presenter_destroy(spare)
		_ = edit.catalog_stage_restore(&h.sess, &tok)
		return host_reload_reject(h, .Transient, .Bind, "the window stopped during the reload", gen)
	}

	// 5. bind last: failures here precede any mutation of the controller
	binding := input.Binding {
		session       = &h.sess,
		catalog       = cand,
		session_epoch = h.binding.session_epoch,
		catalog_epoch = epoch,
	}
	if st := input.controller_bind(&h.ctrl, binding); st != .Ok {
		presenter.presenter_destroy(spare)
		_ = edit.catalog_stage_restore(&h.sess, &tok)
		return host_reload_reject(h, .Transient, .Bind, input.status_string(st), gen)
	}

	// 6. infallible commit
	if tool_removed {
		_ = input.controller_set_tool(&h.ctrl, .Select, "")
	}
	h.capture = false
	h.swallow = false
	h.token = 0
	_ = edit.catalog_stage_commit(&h.sess, &tok)
	accepted, want := lc_catalog_reloaded(&h.lc, h.sess.generation)
	displaced := active
	h.active_slot = 1 - h.active_slot
	h.binding = binding
	h.source = src
	h.active_cat = cand
	h.shape_idx = new_idx
	_ = watch.accept(w)
	presenter.presenter_destroy(displaced) // before the old catalog is retired
	watch.retire(w)
	h.reload.commits += 1
	if !accepted {
		fail(h, "internal: the lifecycle refused a validated catalog reload")
		return .Committed, false
	}
	if !host_single_authority(h) {
		fail(h, "internal: document authority is not single after a catalog reload")
		return .Committed, false // no success status or delivery for an incoherent host
	}
	h.degraded = false
	h.warning_len = 0 // only a verified replacement clears the library warning
	set_status(h, "libraries reloaded")
	action_menu_release(h) // entries built against the old catalog are stale
	if hook := h.on_reloaded; hook.call != nil {
		// Scalars are copied before the call. The hook runs inside the guard, so any
		// action it attempts is refused as nested.
		hook.call(hook.data, h.binding.catalog_epoch, len(shape_defs(h)))
	}
	return .Committed, want
}

// ---- shutdown -----------------------------------------------------------------------------------

// Closes admission. After this no poll can start; callbacks that still run find nothing to do.
host_watch_stop :: proc(h: ^Host) {
	h.stopping = true
	h.on_reloaded = {} // no notification can follow a stop
	if h.libs != nil {
		watch.watcher_stop(h.libs)
	}
}

// Whether the service timer must keep running because a library watcher is live.
host_watch_live :: proc(h: ^Host) -> bool {
	return h.libs != nil && !h.stopping && h.libs.enabled && !h.libs.stopped
}

// Destroys the watcher after every consumer of its catalogs is gone.
host_watch_destroy :: proc(h: ^Host) {
	if h.libs != nil {
		watch.watcher_destroy(h.libs)
		free(h.libs, h.allocator)
		h.libs = nil
	}
	h.up -= {.Watcher}
}

// Monotonic nanoseconds. Tests inject the clock through fake_clock and clock_value.
host_clock :: proc(h: ^Host) -> u64 {
	if h.fake_clock {return h.clock_value}
	return u64(now_ns())
}

default_reader :: proc(h: ^Host) -> watch.Reader {
	return watch.darwin_reader(&h.lib_fs)
}
