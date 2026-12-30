#+build darwin
package document_host_native

import "base:intrinsics"
import "base:runtime"
import dh ".."
import rp "../../rich_paint"
import dv "../../document_view"
import "../../stream"
import vsrc "../../viewer_source"
import mv "../../markup_view"
import win "../../../vendor/gekko/window"

// A source that is not plain text. The rich store or stream is only borrowed for
// the call that receives it.
Typed_Source :: union {
	dv.Rich_Source,
	^stream.Stream,
	Djot_Source,
}

// One consistent source version: text, preview geometry and the provider that
// draws them. Text and ranges are copied during the call and may be reused by the
// producer on return. The caller keeps every accepted provider and its resources
// alive until a later replacement succeeds or the run ends. A refused update never
// releases the active provider. A nonempty previews list needs a draw proc.
// When typed is set it is the source, so source and previews must be empty.
Viewer_Update :: struct {
	version:  u64, // producer ordering, independent of any Host epoch or draw sequence
	source:   dv.Text_Source,
	previews: []dh.Preview,
	provider: rp.Media_Provider,
	typed:    Typed_Source,
}

// Refuses an update whose parts contradict each other, before any allocation.
update_admissible :: proc(u: Viewer_Update) -> (refusal: Replace_Outcome, ok: bool) {
	if u.typed != nil {
		if u.source != {} || len(u.previews) > 0 {return .Invalid_Source, false}
		if st, is_stream := u.typed.(^stream.Stream); is_stream && st == nil {return .Invalid_Source, false}
	}
	if len(u.previews) > 0 && u.provider.draw == nil {return .Missing_Provider, false}
	return .Committed, true
}

// The one binding step of startup and staging. The Host validates and copies.
@(private)
bind_update :: proc(h: ^dh.Host, u: Viewer_Update, view: ^mv.View) -> dh.Error {
	switch v in u.typed {
	case dv.Rich_Source: return dh.bind(h, v).err
	case ^stream.Stream: return dh.bind(h, v).err
	case Djot_Source: return bind_djot(h, view, v, context.allocator)
	}
	return dh.bind_previews(h, u.source, u.previews).err
}

// Binds one update into a fresh Host and continues what the live Host keeps:
// focus always, selection and search across Stream snapshots. replace_source and
// the workspace reload share it. The live Host is only read.
stage_host :: proc(staged, live: ^dh.Host, u: Viewer_Update, view: ^mv.View = nil) -> Replace_Outcome {
	if e := bind_update(staged, u, view); e != .None {
		return .Out_Of_Memory if e == .Out_Of_Memory else .Invalid_Source
	}
	if e := dh.carry_stream(staged, live); e != .None {
		return .Out_Of_Memory if e == .Out_Of_Memory else .Staging_Failed
	}
	// A fresh Host starts unfocused. Carry the live Host focus, never native focus.
	if snap, ok := dh.snapshot(live); ok && snap.focused {
		if dh.dispatch(staged, dh.Focus(true)).err != .None {return .Staging_Failed}
	}
	return .Committed
}

Replace_Outcome :: enum u8 {
	Committed,
	Bad_Control, // nil, copied, unbound or expired control
	Not_Live, // before attach, stopping, quiesced, failed or closed
	Nested, // replacement or run entered from a replacement
	Blocked, // input, draw, provider or sink work is on the stack
	Duplicate, // equal to the committed version
	Stale, // lower than the committed version
	No_Metrics, // no measured frame at positive metrics yet
	Busy, // the previous GPU sequence has not settled; retry later
	Missing_Provider,
	Invalid_Source, // text, ranges or limits rejected by the Host
	Invalid_Geometry, // the logical scroll position could not be captured or resolved
	Out_Of_Memory,
	Staging_Failed,
	Failed, // the device or an old resource failed; the run is closing
	Unsupported, // a provider combination this consumer cannot own
}

// Control for one refreshable run. Provide it zero-initialized at a stable address
// that outlives the run. Only the native run binds it, after attachment succeeds.
// It expires on every exit. A copy, a nil pointer or an expired control is refused.
Viewer_Source :: struct {
	self:  ^Viewer_Source,
	run:   u64,
	owner: ^Viewer,
}

@(private)
viewer_run_serial: u64

@(private)
next_run_id :: proc() -> u64 {
	return intrinsics.atomic_add(&viewer_run_serial, 1) + 1
}

// run_viewer with a replaceable source. The initial update commits its version
// at startup. Idle runs do no extra work. map_allocator, when set, backs
// heightmap storage for every Host of the run and must stay reliable.
run_viewer_refreshable :: proc(control: ^Viewer_Source, initial: Viewer_Update, config: win.Config, sink: dh.Copy_Sink = {}, strokes: Lasso_Sink = {}, retain_lasso := false, driver: Unattended_Driver = {}, map_allocator: runtime.Allocator = {}) -> Viewer_Result {
	if control == nil {
		r: Viewer_Result
		r.safe = true
		r.window.failure = .Bad_Config
		return r
	}
	return viewer_run(control, initial, config, {sink = sink, strokes = strokes, retain_lasso = retain_lasso, driver = driver, map_allocator = map_allocator}, true)
}

@(private)
viewer_bind_control :: proc(a: ^Viewer) {
	c := a.ctl
	if c == nil {return}
	c.self, c.run, c.owner = c, a.run_id, a
	a.src,_,_ = vsrc.step(a.src, .Attach)
}

@(private)
viewer_revoke :: proc(a: ^Viewer) {
	c := a.ctl
	a.src,_,_ = vsrc.step(a.src, .Close)
	if c != nil && c.owner == a {c.owner = nil}
}

@(private)
control_owner :: proc(c: ^Viewer_Source) -> ^Viewer {
	if c == nil || c.self != c || c.owner == nil {return nil}
	a := c.owner
	if a.ctl != c || a.run_id != c.run {return nil}
	return a
}

outcome_of :: proc(d: vsrc.Denial) -> Replace_Outcome {
	switch d {
	case .None: return .Committed
	case .Not_Live, .No_Transaction: return .Not_Live
	case .Nested: return .Nested
	case .Blocked: return .Blocked
	case .Duplicate: return .Duplicate
	case .Stale: return .Stale
	case .No_Metrics: return .No_Metrics
	case .Exhausted: return .Failed
	}
	return .Failed
}

// Replace the source of a live refreshable viewer. Synchronous, main thread, from an
// application callback or the unattended driver. Returns the outcome and the version
// committed after the call. A refusal keeps the previous content, selection and
// correction usable and never consumes the version. The producer owns retries.
replace_source :: proc(control: ^Viewer_Source, update: Viewer_Update) -> (outcome: Replace_Outcome, version: u64) {
	a := control_owner(control)
	if a == nil {return .Bad_Control, 0}
	context = a.ctx
	d := win.unattended_dispatch_state(a.w)
	s := &a.act.s
	metrics_ok := a.measured && s.has_metrics && s.width > 0 && s.height > 0
	next, fx, den := vsrc.step(a.src, .Begin, {version = update.version, metrics_ok = metrics_ok, busy = d.in_draw || d.draw_depth > 0})
	a.src = next
	if fx != .Proceed {return outcome_of(den), a.src.version}
	outcome = replace_stage(a, update)
	if outcome != .Committed {
		a.src,_,_ = vsrc.step(a.src, .Abort)
	}
	return outcome, a.src.version
}

@(private)
host_line_start :: proc(user: rawptr, i: uint) -> (f32, bool) {
	l, ok := dh.line((^dh.Host)(user), i)
	return l.top, ok
}

@(private)
host_entry_at :: proc(user: rawptr, i: uint) -> (u64, uint, bool) {
	return dh.entry_at_line((^dh.Host)(user), i)
}

@(private)
host_entry_extent :: proc(user: rawptr, id: u64) -> (uint, uint, bool) {
	return dh.entry_extent((^dh.Host)(user), id)
}

// Measured geometry of a Surface's Host in DV units. Every value is a read, so
// publication, correction, generation and fresh-top state are untouched. The
// bound viewport must be the one the Surface measured.
@(private)
host_geometry :: proc(s: ^Surface) -> (g: vsrc.Geometry, top: f32, ok: bool) {
	count, cok := dh.line_count(s.host)
	t, tok := dh.scroll_top(s.host)
	viewport, vok := dh.viewport_height(s.host)
	total, hok := dh.total_height(s.host)
	if !cok || !tok || !vok || !hok || viewport != f32(s.height) {return}
	lines := vsrc.Lines{user = s.host, count = count, start = host_line_start, entry_at = host_entry_at, extent = host_entry_extent}
	return {lines = lines, viewport = viewport, total = total}, t, true
}

// The logical position to carry into a new source when the viewer has no
// correction of its own. A pending model anchor is older than the measured top.
logical_anchor :: proc(s: ^Surface) -> (vsrc.Anchor, bool) {
	if p, pending := dh.pending_anchor(s.host); pending {
		return {bottom = p.bottom, line = p.line, offset = p.offset, has_entry = p.has_entry, id = p.id, rel = p.rel}, true
	}
	g, top, ok := host_geometry(s)
	if !ok {return {}, false}
	a, err := vsrc.capture(g, top)
	return a, err == .None
}

// Reapply the original correction after measurement, repeating while a resize or
// remeasurement moved the target. dh.scroll_to drops DV's own anchor, so the
// viewer_source correction is the only one that survives.
apply_anchor :: proc(s: ^Surface, anchor: vsrc.Anchor) -> bool {
	for _ in 0 ..< 3 {
		if _, err := surface_prepare_published(s); err != .None {return false}
		g, top, ok := host_geometry(s)
		if !ok {return false}
		target, _, _, err := vsrc.resolve(g, anchor, dv.anchor_line)
		if err != .None {return false}
		if target == top {return true}
		if dh.scroll_to(s.host, target) != .None {return false}
	}
	return true
}

// Places a sized, never published Surface at a carried logical position.
stage_position :: proc(s: ^Surface, anchor: vsrc.Anchor) -> Replace_Outcome {
	// Fresh-bind measurement settles at the top, then the correction is applied.
	if _, err := surface_prepare_published(s); err != .None {return .Out_Of_Memory}
	g, _, ok := host_geometry(s)
	if !ok {return .Invalid_Geometry}
	target, _, _, rerr := vsrc.resolve(g, anchor, dv.anchor_line)
	if rerr != .None {return .Invalid_Geometry}
	if dh.scroll_to(s.host, target) != .None {return .Staging_Failed}
	if _, err := surface_prepare_published(s); err != .None {return .Out_Of_Memory}
	return .Committed
}

@(private)
replace_discard :: proc(a: ^Viewer, b: ^Bundle) {
	if surface_destroy(&b.s) != .None {
		a.retired = b // never freed: its borrows could not be released
		return
	}
	dh.host_destroy(&b.h)
	mv.destroy(&b.m)
	free(b, a.ctx.allocator)
}

@(private)
replace_fail :: proc(a: ^Viewer) -> Replace_Outcome {
	a.failed = true
	viewer_event(a, .Fail, {})
	a.src,_,_ = vsrc.step(a.src, .Fail)
	win.request_close(a.w)
	return .Failed
}

@(private)
replace_stage :: proc(a: ^Viewer, u: Viewer_Update) -> Replace_Outcome {
	old := a.act
	if refusal, ok := update_admissible(u); !ok {return refusal}
	if a.blocks.begin != nil && u.provider.draw != nil {return .Unsupported}
	// Reconcile the previous sequence with the real GPU snapshot.
	if old.s.draw.sequence != 0 {
		snap := win.gpu_snapshot(a.w)
		err := surface_poll_window(&old.s, snap)
		if err == .Busy {return .Busy}
		if err != .None || snap.failed != 0 {return replace_fail(a)}
		if old.s.draw.sequence != 0 {return .Busy}
	}
	cb, aerr := new(Bundle, a.ctx.allocator)
	if aerr != nil {return .Out_Of_Memory}
	cb.heap = true
	committed := false
	defer if !committed {replace_discard(a, cb)}

	if e := dh.host_init(&cb.h, {allocator = a.ctx.allocator, map_allocator = a.map_alloc, sink = a.sink}); e != .None {
		return .Out_Of_Memory if e == .Out_Of_Memory else .Staging_Failed
	}
	if outcome := stage_host(&cb.h, &old.h, u, &cb.m); outcome != .Committed {return outcome}
	if surface_init(&cb.s, &cb.h) != .None {return .Staging_Failed}
	if cb.m.ready && surface_set_markup(&cb.s, &cb.m) != .None {return .Staging_Failed}
	if old.s.has_ink && surface_set_ink(&cb.s, old.s.ink) != .None {return .Staging_Failed}
	cb.s.action_label = old.s.action_label
	cb.s.retain_pick = old.s.retain_pick
	cb.s.preview = u.provider
	cb.s.fit = u.provider.draw != nil
	cb.s.lasso_sink = a.strokes
	cb.s.lasso_copy = a.lasso_copy
	cb.s.display_window = a.w
	if a.blocks.begin != nil {
		if surface_set_blocks(&cb.s, a.blocks) != .None {return .Staging_Failed}
		cb.s.fit = true
	}
	if surface_attach(&cb.s, a.r, &a.tp) != .None {return .Out_Of_Memory}
	if surface_resize(&cb.s, old.s.width, old.s.height, old.s.scale) != .None {return .Staging_Failed}
	anchor := a.src.anchor
	if !a.src.pending {
		c, ok := logical_anchor(&old.s)
		if !ok {return .Invalid_Geometry}
		anchor = c
	}
	if outcome := stage_position(&cb.s, anchor); outcome != .Committed {return outcome}

	// Preflight the client binding and the old owner before any effect.
	if !a.lent && (a.client.view == nil || a.client.pending || a.client.surface != &old.s) {return .Failed}
	if a.lent && a.client.view != nil {return .Failed}
	// Deliver any outstanding stroke cancellation once, still under the guard.
	cancel_lasso(&old.s)
	_ = surface_pan(&old.s, .Cancel, 0, 0)
	if a.src.phase != .Live || a.failed || a.closed || a.act != old || old.s.draw.sequence != 0 {return .Not_Live}
	if old.s.width != cb.s.width || old.s.height != cb.s.height || old.s.scale != cb.s.scale {return .Staging_Failed}

	next, fx, den := vsrc.step(a.src, .Commit, {version = u.version, anchor = anchor})
	a.src = next
	if fx != .Request_Display {return outcome_of(den)}
	// Callback-free switch: one owner, one client slot, one version.
	a.client.surface = &cb.s
	a.act = cb
	a.place, a.place_wish, a.place_due = nil, nil, false
	committed = true
	// Release old borrows, plans and Surface before their Host.
	if surface_destroy(&old.s) != .None {
		// Committed, but the old pair could not be released. Close the run unsafely.
		a.retired = old
		replace_fail(a)
		return .Committed
	}
	dh.host_destroy(&old.h)
	mv.destroy(&old.m)
	if old.heap {free(old, a.ctx.allocator)}
	win.request_display(a.w)
	return .Committed
}
