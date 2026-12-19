#+build darwin
package video_host

// Delegate trampolines and the composer-facing adapter. Every production
// decision (begin/authorize/disposition/freshness/finish) flows through
// the decisions.State machine; the composer reports are translated into
// its facts exactly per design.md "Executable correspondence".

import "core:math"
import d "decisions"
import re "../rich_editor"
import rich "../rich"
import ev "../editor_video"
import rp "../rich_paint"
import gpu "../../vendor/gekko/gpu"
import pb "../../vendor/gekko/pixel_buffer"
import window "../../vendor/gekko/window"
import vp "../video_pass"
import vped "../video_pass/editor"
import mp "../media_playback"

@(private)
map_pb :: proc(st: pb.Status) -> re.Error {
	if st == .Ok {return .None}
	if st == .Busy || st == .Pending {return .Busy}
	if st == .Owner || st == .Input || st == .Phase || st == .Duplicate || st == .Dimensions {return .Invalid}
	if st == .Stale {return .Stale}
	if st == .Closed {return .Closed}
	if st == .Exhausted || st == .Overflow {return .Overflow}
	if st == .Allocation {return .Allocation}
	if st == .Encoding {return .Paint}
	if st == .GPU_Error || st == .Target || st == .Device {return .GPU}
	if st == .Layout {return .Layout}
	return .GPU
}

@(private)
map_painter :: proc(e: rp.Error) -> re.Error {
	switch e {
	case .None: return .None
	case .Out_Of_Memory: return .Allocation
	case .Stale: return .Stale
	case .Busy, .Limit: return .Busy
	case .Overflow, .Exhausted: return .Overflow
	case .Metal: return .GPU
	case .Bad_Input: return .Invalid
	case .Not_Ready: return .Closed
	case .Callback, .Poisoned: return .Paint
	case .Foreign: return .Invalid
	case .Wrong_Phase: return .Invalid
	case .Native: return .Native
	case .Bad_Face, .Face_Substituted, .Missing_Provenance, .Bad_Meta, .Mismatch, .Pinned:
		return .Paint
	}
	return .Paint
}

@(private)
map_report :: proc(r: vp.Report) -> re.Error {
	if r.stage != .None {
		if r.painter != .None {return map_painter(r.painter)}
		return .Paint
	}
	if r.painter != .None {return map_painter(r.painter)}
	if r.status != .Ok {return map_pb(r.status)}
	return .Paint
}

@(private)
save_last :: proc(h: ^Host, err: re.Error, publish: bool) {
	h.last = {
		phase      = d.Phase(int(h.dec.phase)),
		ticket     = h.ticket,
		has_ticket = h.has_ticket,
		err        = err,
		publish    = publish,
		stage      = h.rec_stage,
	}
}

@(private)
update_live :: proc(h: ^Host, layout_now, damage_now, surface_now: u64) {
	// Drive the verified Quint counters through the production events
	// (edit/seek/resize/close) instead of overwriting them unchecked:
	// any live movement after Begin makes the attempt stale.
	if h.media.closing && !h.dec.closing {
		_, _ = d.apply_event(&h.dec, .Close, 0, 0, true)
	}
	if layout_now != h.live_layout {
		_, _ = d.apply_event(&h.dec, .Edit, 0, 0, true)
	} else if damage_now != h.live_damage {
		_, _ = d.apply_event(&h.dec, .Seek, 0, 0, true)
	}
	if surface_now != h.live_surface {
		_, _ = d.apply_event(&h.dec, .Resize, 0, 0, true)
	}
	h.live_layout = layout_now
	h.live_damage = damage_now
	h.live_surface = surface_now
}

@(private)
find_frozen :: proc(h: ^Host, id: u64) -> (ev.Frozen_Place, bool) {
	for p in h.frozen[:h.frozen_count] {
		if p.id == id {return p, true}
	}
	return {}, false
}

// --- init / shutdown ---------------------------------------------------------

ad_init_internal :: proc(h: ^Host, painter: ^rp.Painter, renderer: ^gpu.Renderer) -> re.Error {
	if h.composer_inited && !h.composer_closed {
		return .Busy
	}
	if err := ev.ordered_bind(&h.media, renderer); err != .None {
		return err
	}
	st := vp.init(&h.composer, painter, renderer, h.panel, h.attach_lifetime)
	if st != .Ok {
		_ = ev.ordered_unbind(&h.media, renderer)
		return map_pb(st)
	}
	h.composer_inited = true
	h.composer_closed = false
	h.painter = painter
	h.renderer = renderer
	h.shutdown_stage = 0
	h.shutdown_err = .None
	h.off_run += 1
	return .None
}

ad_init :: proc(user: rawptr, painter: ^rp.Painter, renderer: ^gpu.Renderer) -> re.Error {
	h := (^Host)(user)
	if h == nil || h.self != h {
		return .Invalid
	}
	return ad_init_internal(h, painter, renderer)
}

ad_shutdown_internal :: proc(h: ^Host, renderer: ^gpu.Renderer) -> re.Error {
	if h == nil || !h.composer_inited {
		return .None
	}
	if h.shutdown_err != .None {
		return h.shutdown_err
	}
	if h.shutdown_stage == 0 {
		if !h.composer_closed {
			st := vp.close(&h.composer)
			if st == .Busy {return .Busy}
			if st != .Ok {
				h.shutdown_err = map_pb(st)
				return h.shutdown_err
			}
			h.composer_closed = true
		}
		h.shutdown_stage = 1
	}
	if h.shutdown_stage == 1 {
		if h.media.ordered_bound {
			err := ev.ordered_unbind(&h.media, renderer)
			if err == .Busy {return .Busy}
			if err != .None {
				h.shutdown_err = err
				return err
			}
		}
		h.shutdown_stage = 2
	}
	return .None
}

ad_shutdown :: proc(user: rawptr, renderer: ^gpu.Renderer) -> re.Error {
	h := (^Host)(user)
	if h == nil || h.self != h {
		return .Invalid
	}
	return ad_shutdown_internal(h, renderer)
}

ad_reconcile_demand :: proc(user: rawptr, panel: ^re.Panel) -> re.Error {
	h := (^Host)(user)
	if h == nil || h.self != h || h.panel != panel {
		return .Invalid
	}
	if panel.busy != 0 {
		return .Busy
	}
	if !re.state(panel).current {
		return .Stale
	}
	if ev.ordered_reconcile_pending(&h.media) {
		return re.reconcile_media(panel, &h.media)
	}
	return .None
}

// --- composer hooks ----------------------------------------------------------

ad_snapshot :: proc(user: rawptr) {
	h := (^Host)(user)
	if h == nil || h.self != h {
		return
	}
	if h.panel == nil || h.panel.busy != 1 {
		h.freeze_ok = false
		h.frozen_count = 0
		return
	}
	count, ok := ev.ordered_freeze(&h.media, h.renderer, h.freeze_layout, h.frozen[:])
	h.freeze_ok = ok
	if ok {
		h.frozen_count = count
	} else {
		h.frozen_count = 0
	}
}

ad_resolve :: proc(user: rawptr, req: rp.Media_Request, ordinal: int, layout, damage: u64) -> (vp.Placement, bool) {
	h := (^Host)(user)
	if h == nil || h.self != h || (!h.encoding && !h.has_ticket) {
		return {}, false
	}
	if !vp.on_main_thread() {
		return {}, false
	}
	if !h.freeze_ok {
		return {}, false
	}
	if h.panel == nil || (h.encoding && h.panel.busy != 1) || (!h.encoding && h.panel.busy != 0) {
		return {}, false
	}
	st := re.state(h.panel)
	if !st.current || st.generation != damage || layout == 0 || layout > damage {
		return {}, false
	}
	place, found := find_frozen(h, req.id)
	if !found {
		// Only videos are frozen. A miss also includes ordinary images,
		// which the composer must forward to the caller's media provider.
		video := false
		seen := 0
		for item in st.content.elements {
			if item.id != req.id {continue}
			seen += 1
			if seen > 1 {return {}, false}
			_, video = item.media.(rich.Video)
		}
		if seen == 1 {
			for item in st.content.elements {
				if item.id != req.id {continue}
				if _, image := item.media.(rich.Image); image {return {}, true}
				break
			}
		}
		if !video {return {}, false}
		// Unsupported, excess or non-resident video: unselected frozen
		// chrome (matte/controls), never an ordinary image.
		return vp.Placement{
			video = true, request = req, layout = layout, damage = damage, slot = -1,
		}, true
	}
	if place.layout != layout {
		return {}, false
	}
	if req != place.request {
		return {}, false
	}
	selected := place.decoded && place.content_visible && place.bridge != nil
	matched := ev.ordered_matches(&h.media, place, layout)
	if selected && !matched {
		return {}, false
	}
	if !selected && !matched {
		// Fallback/poster residents are revalidated live: a stale pin
		// is refused outright, never degraded to unselected chrome.
		return {}, false
	}
	return vp.Placement{
		video      = true,
		selected   = selected,
		decoded    = selected,
		has_poster = place.has_poster && place.content_visible,
		slot       = place.slot if selected else -1,
		incarnation = place.incarnation,
		layout     = layout,
		damage     = damage,
		request    = req,
		source     = place.source,
		poster     = place.poster,
		bridge     = place.bridge if selected else nil,
		stamp      = place.stamp if selected else mp.Display_Stamp{},
		visual     = place.visual,
	}, true
}

ad_paint :: proc(user: rawptr, enc: ^gpu.Encoder, stage: vp.Stage, req: rp.Media_Request, place: vp.Placement) -> bool {
	h := (^Host)(user)
	if h == nil || h.self != h || enc == nil || h.renderer == nil {
		return false
	}
	if h.panel == nil || h.panel.busy != 1 {
		return false
	}
	frozen, found := find_frozen(h, req.id)
	#partial switch stage {
	case .Matte:
		return ev.ordered_stage_matte(&h.media, frozen, h.renderer, enc, req)
	case .Poster:
		if !found {return true}
		return ev.ordered_stage_poster(&h.media, frozen, h.renderer, enc, req)
	case .Controls:
		return ev.ordered_stage_controls(&h.media, frozen, h.renderer, enc, req)
	}
	return true
}

ad_current :: proc(user: rawptr, panel: rawptr, host, layout, damage: u64) -> bool {
	h := (^Host)(user)
	if h == nil || h.self != h || panel != h.panel {
		return false
	}
	if host != h.attach_lifetime || layout != h.ticket.layout || damage != h.ticket.damage {
		return false
	}
	if h.media.closing || h.dec.closing {
		return false
	}
	st := re.state(h.panel)
	return st.current && st.generation == damage && layout <= damage
}

@(private)
make_authority :: proc(h: ^Host) -> vp.Authority {
	return {
		host    = h.attach_lifetime,
		layout  = h.ticket.layout,
		damage  = h.ticket.damage,
		panel   = h.panel,
		user    = h,
		current = ad_current,
		resolve = ad_resolve,
	}
}

// --- encode ------------------------------------------------------------------

ad_encode_internal :: proc(h: ^Host, panel: ^re.Panel, renderer: ^gpu.Renderer, cmd: ^gpu.Command, pass: ^gpu.Pass, logical: [2]f64, pixels: [2]int, metrics: window.Metrics, media: rp.Media_Provider, ticket: ^re.Frame_Ticket) -> (owned, ready: bool, err: re.Error) {
	if h == nil || h.self != h || panel != h.panel || cmd == nil || pass == nil {
		return false, false, .Invalid
	}
	if !h.composer_inited || h.composer_closed || renderer != h.renderer {
		return false, false, .Closed
	}
	if h.has_ticket {
		return false, false, .Busy
	}
	if !vp.on_main_thread() {
		return false, false, .Invalid
	}
	target := gpu.color_target(pass)
	if target == nil {
		return false, false, .GPU
	}
	if pixels != gpu.target_size(target) || metrics.pixel_w != pixels.x || metrics.pixel_h != pixels.y {
		return false, false, .Invalid
	}
	if logical.x <= 0 || logical.y <= 0 || !finite64(logical.x) || !finite64(logical.y) {
		return false, false, .Invalid
	}
	update_live(h, ticket.layout, ticket.damage, ticket.surface_epoch)
	h.live_layout = ticket.layout
	serial, ok := ev.ordered_loan_open(&h.media)
	if !ok {
		return false, false, .Busy
	}
	h.loan_serial = serial
	h.frozen_count = 0
	h.freeze_ok = false
	h.freeze_layout = ticket.layout
	h.encoding = true
	hooks := vp.Hooks{user = h, snapshot = ad_snapshot, resolve = ad_resolve, paint = ad_paint, media = media}
	options := pb.Pass_Options{pixels = pixels, parent = {0, 0, pixels.x, pixels.y}, load = .Clear, clear = re.BACKGROUND}
	res := vped.encode(&h.composer, panel, cmd, pass, logical, options, ticket.layout, ticket.damage, hooks)
	h.encoding = false
	// A freeze failure surfaces as a scan failure in the report; any pins
	// taken before it stay transferred to the record until retirement.
	if !res.accepted {
		ev.ordered_unpin_all(&h.media, serial)
		h.frozen_count = 0
		if res.stage == .Cleanup {
			// Retained untagged painter quarantine fault.
			h.sticky = .Paint
			h.rec_stage = .Cleanup
			save_last(h, .Paint, false)
			return false, false, .Paint
		}
		e := map_report(res)
		if st := ev.ordered_freeze_error(&h.media); st != .Ok {e = map_pb(st)}
		h.sticky = e
		save_last(h, e, false)
		return false, false, e
	}
	// Accepted: install the record immediately, even on pass error.
	ticket.serial = serial
	h.ticket = ticket^
	h.has_ticket = true
	h.rec_key = res.key
	h.rec_command = res.command
	h.rec_cmd = cmd
	h.rec_target = target
	h.rec_stage = res.stage
	h.transfer_ok = false
	h.terminal_ok = false
	h.sticky = .None
	h.published_count = 0
	h.issued = {}
	h.issued_stamp = {}
	for i in 0 ..< 2 {
		h.issued[i] = res.results[i].phase == .Bound
		h.issued_stamp[i] = res.results[i].receipt.stamp
	}
	h.key = {
		lifetime  = h.attach_lifetime,
		surface   = ticket.surface_epoch,
		frame     = ticket.inc,
		batch     = res.key.pass.serial,
		layout    = ticket.layout,
		damage    = ticket.damage,
		placements = serial,
	}
	h.has_key = true
	good := res.stage == .None && res.status == .Ok
	_, _ = d.apply_event(&h.dec, .Begin, 0, 0, good)
	save_last(h, .None, false)
	if !good {
		e := map_report(res)
		h.sticky = e
		save_last(h, e, false)
		return true, false, e
	}
	return true, true, .None
}

@(private)
finite64 :: proc(v: f64) -> bool {
	return !math.is_nan(v) && !math.is_inf(v)
}

ad_encode :: proc(user: rawptr, panel: ^re.Panel, renderer: ^gpu.Renderer, cmd: ^gpu.Command, pass: ^gpu.Pass, logical: [2]f64, pixels: [2]int, metrics: window.Metrics, media: rp.Media_Provider, ticket: ^re.Frame_Ticket) -> (owned, ready: bool, err: re.Error) {
	h := (^Host)(user)
	if h == nil || h.self != h {
		return false, false, .Invalid
	}
	return ad_encode_internal(h, panel, renderer, cmd, pass, logical, pixels, metrics, media, ticket)
}

// --- authorize ---------------------------------------------------------------

ad_authorize_internal :: proc(h: ^Host, ticket: ^re.Frame_Ticket, surface_now: u64, metrics_stale: bool, layout_now, damage_now: u64) -> re.Error {
	if h == nil || !h.has_ticket || ticket^ != h.ticket {
		return .Stale
	}
	if h.dec.phase != int(d.Phase.Recording) {
		return .Invalid
	}
	update_live(h, layout_now, damage_now, surface_now)
	// Every freshness/authority gate runs BEFORE authorize_commit
	// freezes the painter: stale metrics/surface, a non-fresh live
	// key, closing, a busy panel, a failed freeze, or any pinned
	// resident (decoded or fallback) that no longer matches live
	// authority vetoes authorization without freezing.
	if metrics_stale || ticket.surface_epoch != surface_now || ticket.metrics_stale {
		_, _ = d.apply_event(&h.dec, .Authorize, h.dec.serial, 0, false)
		return .Stale
	}
	if h.panel != nil {
		live_m := h.panel.vp.metrics
		want_m := ticket.metrics
		live_m.revision = 0
		want_m.revision = 0
		if live_m != want_m {
			_, _ = d.apply_event(&h.dec, .Authorize, h.dec.serial, 0, false)
			return .Stale
		}
	}
	if h.panel == nil || h.panel.busy != 0 || !h.freeze_ok || h.media.closing || h.dec.closing || !d.fresh(h.dec) {
		_, _ = d.apply_event(&h.dec, .Authorize, h.dec.serial, 0, false)
		return .Stale
	}
	for place in h.frozen[:h.frozen_count] {
		if !ev.ordered_matches(&h.media, place, layout_now) {
			_, _ = d.apply_event(&h.dec, .Authorize, h.dec.serial, 0, false)
			return .Stale
		}
	}
	auth := make_authority(h)
	st := vp.authorize_commit(&h.composer, h.rec_key, h.rec_cmd, h.rec_target, auth)
	if st == .Ok {
		_, _ = d.apply_event(&h.dec, .Authorize, h.dec.serial, 0, true)
		save_last(h, .None, false)
		return .None
	}
	_, _ = d.apply_event(&h.dec, .Authorize, h.dec.serial, 0, false)
	e := map_pb(st)
	h.sticky = e
	save_last(h, e, false)
	return e
}

ad_authorize :: proc(user: rawptr, ticket: ^re.Frame_Ticket, surface_epoch: u64, metrics_stale: bool, layout_now, damage_now: u64) -> re.Error {
	h := (^Host)(user)
	if h == nil || h.self != h {
		return .Invalid
	}
	return ad_authorize_internal(h, ticket, surface_epoch, metrics_stale, layout_now, damage_now)
}
