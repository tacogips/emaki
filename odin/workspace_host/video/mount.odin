#+build darwin
// Package workspace_video mounts one inline movie over an editable Rich panel.
// It owns the editor_video host, a private scratch capture that only obtains a
// placement token, and the single region receipt appended to a caller's frame
// command. Authority and debt decisions come from ./decisions. See design.md.
//
// The Mount stays at one address. All calls run on the owner thread outside
// panel and host callbacks. The workspace owns the strip hooks.
package workspace_video

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:time"
import NS "core:sys/darwin/Foundation"
import d "./decisions"
import ev "../../editor_video"
import re "../../rich_editor"
import rp "../../rich_paint"
import pb "../../pdf_bridge"
import eh "../../element_host"
import vs "../../video_source"
import mp "../../media_playback"
import gpu "../../../vendor/gekko/gpu"
import surface "../../../vendor/gekko/surface"
import gtext "../../../vendor/gekko/text"
import gpb "../../../vendor/gekko/pixel_buffer"

// One scratch capture target of BGRA pixels.
MAX_CAPTURE_BYTES :: u64(64 << 20)
CLOSE_WAIT :: 5 * time.Second

// PDF sibling inputs for the capture. They mirror the visible panel encode.
Siblings :: struct {
	provider: eh.Provider,
	fallback: rp.Media_Provider,
	pages:    []pb.Media_Page,
}

// Device pixel edges, half open.
Box :: struct {
	left, top, right, bottom: i64,
}

Counts :: struct {
	captures, regions, published, discarded, abandoned: u64,
}

Mount :: struct {
	self:      ^Mount,
	decisions: d.State,
	host:      ev.Host,
	panel:     ^re.Panel,
	element:   u64,
	allocator: runtime.Allocator,
	counts:    Counts,

	// Scratch capture resources of one renderer.
	renderer:      ^gpu.Renderer,
	compositor:    surface.Compositor,
	target:        surface.Target,
	producer:      surface.Producer,
	painter:       rp.Painter,
	painter_ready: bool,
	siblings:      ^pb.Bridge,
	block:         ^NS.Block,
	status:        u32, // completion block: 0 pending, 1 completed, 2 failed
	serial:        u64,
	frame:         rp.Frame_Handle,

	// The one region receipt and the strip slot that carries it.
	handle:      ev.Region_Handle,
	slot:        int,
	incarnation: u64,
	terminal:    Terminal,

	reported: bool,
	// Test input: refuse the next receipt so its command must be abandoned.
	refuse_receipt: bool,
}

// A command disposition that editor_video has not accepted yet.
Terminal :: enum u8 {
	None,
	Discarded,
	Success,
	Failure,
}

// The allocator must support worker threads and outlive close. Posters are read
// only below poster_roots; a folder that cannot serve as a root leaves the movie
// without posters. The caller owns source and keeps it alive through close.
attach :: proc(m: ^Mount, panel: ^re.Panel, allocator: runtime.Allocator, poster_roots: []string = nil, source := mp.Source{}) -> bool {
	if m == nil || m.self != nil || panel == nil || allocator.procedure == nil {return false}
	m^ = {self = m, panel = panel, allocator = allocator, decisions = d.init()}
	m.block = NS.Block_createLocalWithParam(m, capture_complete)
	if m.block == nil {m^ = {}; return false}
	attached := ev.attach(&m.host, panel, allocator, source = source, poster_roots = poster_roots)
	if attached == .Invalid && len(poster_roots) > 0 {attached = ev.attach(&m.host, panel, allocator, source = source)}
	if attached != .None {
		m.block->release()
		m^ = {}
		return false
	}
	return true
}

@(private)
capture_complete :: proc "c" (user: rawptr, cmd: ^gpu.Command) {
	context = runtime.default_context()
	m := (^Mount)(user)
	intrinsics.atomic_store_explicit(&m.status, u32(1) if gpu.completed(cmd) else u32(2), .Release)
}

live :: proc(m: ^Mount) -> bool {
	return m != nil && m.self == m && m.host.self != nil
}

idle :: proc(m: ^Mount) -> bool {
	return d.idle(m.decisions) && m.terminal == .None
}

observe :: proc(m: ^Mount) {
	d.step(&m.decisions, {op = .Observe, generation = re.state(m.panel).generation})
}

// A movie whose probe or decode failed keeps its block and loses `current`.
failed :: proc(m: ^Mount) -> bool {
	if !live(m) || m.element == 0 {return false}
	binding, present := ev.binding(&m.host, m.element)
	return present && !ev.current(&m.host, binding)
}

// Public playback facts for drivers and diagnostics.
working :: proc(m: ^Mount) -> bool {
	if !live(m) {return false}
	o := m.panel.media_observer
	return o.needs_service != nil && o.needs_service(o.user)
}

placement :: proc(m: ^Mount) -> (ev.Placement_Token, bool) {
	if !live(m) || m.element == 0 {return {}, false}
	return ev.placement(&m.host, m.element)
}

// The logical slot whose bottom row holds the controls. It exists before the
// first decoded frame, when there is no placement yet.
control_slot :: proc(m: ^Mount) -> (gpu.Rect, bool) {
	if !live(m) || m.element == 0 {return {}, false}
	binding, present := ev.binding(&m.host, m.element)
	if !present || !ev.current(&m.host, binding) {return {}, false}
	view, viewed := re.view(m.panel)
	if !viewed {return {}, false}
	origin := [2]f64{m.panel.vp.bounds.x, m.panel.vp.bounds.y}
	for media in view.raw_media {
		if media.id == m.element {return rp.irect_to_rect(media.rect, origin), true}
	}
	return {}, false
}

// Decide what the next window draw does. True means the caller defers it.
// `eligible` is false while the strip animates or the metrics are stale.
gate :: proc(m: ^Mount, eligible, visible: bool, renderer: ^gpu.Renderer, tp: ^gtext.Painter, siblings: Siblings) -> bool {
	if !live(m) {return false}
	settle(m)
	poll_capture(m)
	observe(m)
	_, current := placement(m)
	shown := visible && m.element != 0
	if shown {_, shown = ev.binding(&m.host, m.element)}
	if m.terminal != .None {
		// The receipt is still ours. Reserve nothing until it is accepted.
		m.decisions.owed = true
		m.decisions.woke = false
		return true
	}
	#partial switch d.step(&m.decisions, {op = .Gate, eligible = eligible, visible = shown, current = current}) {
	case .Capture:
		if !start_capture(m, renderer, tp, siblings) {
			d.step(&m.decisions, {op = .Capture_Done})
		}
		return true
	case .Defer:
		return true
	}
	return false
}

@(private)
capture_resources :: proc(m: ^Mount, renderer: ^gpu.Renderer, tp: ^gtext.Painter, provider: eh.Provider) -> bool {
	if m.renderer != nil && m.renderer != renderer && !release_renderer(m) {return false}
	if m.renderer == nil {
		if surface.init(&m.compositor, renderer) != .None {return false}
		m.renderer = renderer
	}
	if !m.painter_ready {
		if rp.painter_init(&m.painter, renderer, tp, m.allocator) != .None {return false}
		m.painter_ready = true
	}
	if m.siblings == nil && provider.acquire != nil {
		bridge, err := new(pb.Bridge, m.allocator)
		if err != nil {return false}
		if pb.init_media(bridge, renderer, provider, m.allocator, pb.DEFAULT_LIMITS) != .None {
			free(bridge, m.allocator)
			return false
		}
		m.siblings = bridge
	}
	return true
}

@(private)
start_capture :: proc(m: ^Mount, renderer: ^gpu.Renderer, tp: ^gtext.Painter, siblings: Siblings) -> bool {
	NS.scoped_autoreleasepool()
	vp := m.panel.vp
	w, h := vp.metrics.pixel_w, vp.metrics.pixel_h
	if renderer == nil || tp == nil || w < 1 || h < 1 || w > 16384 || h > 16384 || u64(w)*u64(h)*4 > MAX_CAPTURE_BYTES {
		report(m, "capture target exceeds 64 MiB or has no renderer")
		return false
	}
	if !capture_resources(m, renderer, tp, siblings.provider) ||
	   surface.ensure(&m.compositor, &m.target, {w, h}) != .None {
		report(m, "capture resources unavailable")
		return false
	}
	_, texture, berr := surface.begin(&m.compositor, &m.target, {0, 0, 0, 0}, &m.producer)
	if berr != .None {return false}
	intrinsics.atomic_store_explicit(&m.status, 0, .Release)
	cmd, aerr := surface.end_attach(&m.producer, m.block)
	if aerr != .None {
		surface.discard(&m.producer)
		return false
	}
	pass := gpu.overlay_pass(texture)
	logical := [2]f64{vp.metrics.width, vp.metrics.height}
	media: rp.Media_Provider
	view, viewed := re.view(m.panel)
	if m.siblings != nil {
		status: pb.Error
		if viewed {
			media, status = pb.begin_media(m.siblings, 1, re.state(m.panel).content.elements, view,
			                               vp.bounds, vp.clip, logical, {w, h}, siblings.fallback, siblings.pages)
		}
		if !viewed || status != .None {
			surface.discard(&m.producer)
			return false
		}
	}
	defer pb.end_media(m.siblings)
	frame, _, serial, err := ev.encode_capture(&m.host, &m.painter, cmd, pass, logical, media)
	if err != .None {
		surface.discard(&m.producer)
		return false
	}
	surface.commit(&m.producer)
	m.frame, m.serial = frame, serial
	m.counts.captures += 1
	return true
}

// A capture stays pending until its command is terminal. Nothing times out here.
@(private)
poll_capture :: proc(m: ^Mount) {
	if m.decisions.capture == 0 {return}
	status := intrinsics.atomic_load_explicit(&m.status, .Acquire)
	if status == 0 || m.panel.busy != 0 {return}
	NS.scoped_autoreleasepool()
	if token, err := rp.submit(&m.painter, m.frame); err == .None {
		_ = rp.complete(&m.painter, token)
	} else {
		_ = rp.abort(&m.painter, m.frame)
	}
	// The capture recorded the panel's drawings in this frame.
	re.retire_block_frame(m.panel, m.frame)
	observe(m)
	accept := d.step(&m.decisions, {op = .Capture_Done, ok = status == 1}) == .Accept
	if ev.finish_capture(&m.host, m.serial, m.frame, accept) != .None {
		report(m, "capture could not finish")
	}
	m.frame = {}
}

// The visible movie area of the current placement, or nothing.
candidate :: proc(m: ^Mount) -> (Box, bool) {
	token, current := placement(m)
	if !current {return {}, false}
	region, coverage := ev.content_region(token.request)
	if coverage != .Visible {return {}, false}
	c := region.clip
	return {i64(c.x), i64(c.y), i64(c.x + c.width), i64(c.y + c.height)}, true
}

// Append the region to a command whose strip encoder has ended. True means the
// whole command must be abandoned because it carries an unusable receipt.
append_region :: proc(m: ^Mount, renderer: ^gpu.Renderer, cmd: ^gpu.Command, target: ^gpu.Target,
                      covered: bool, slot: int, incarnation: u64) -> bool {
	if !live(m) || m.terminal != .None {return false}
	observe(m)
	token, current := placement(m)
	if d.step(&m.decisions, {op = .Append, current = current, clear = current && !covered}) != .Encode {
		return false
	}
	handle, result, encoded := ev.encode_region(&m.host, token, renderer, cmd, target)
	receipt := result.phase != vs.Phase.Vacant || result.receipt != {}
	eligible := receipt && encoded && ev.can_submit(&m.host, handle)
	if m.refuse_receipt && receipt {
		m.refuse_receipt, eligible = false, false
	}
	effect := d.step(&m.decisions, {op = .Encoded, receipt = receipt, eligible = eligible})
	if receipt {
		m.handle, m.slot, m.incarnation = handle, slot, incarnation
		m.counts.regions += 1
	}
	if effect == .Abandon {
		m.counts.abandoned += 1
		return true
	}
	return false
}

// The strip retired the slot that may carry the region.
retire :: proc(m: ^Mount, slot: int, incarnation: u64, submitted, success: bool) {
	if !live(m) || m.decisions.region != .Appended || m.terminal != .None ||
	   slot != m.slot || incarnation != m.incarnation {
		return
	}
	m.terminal = .Discarded if !submitted else .Success if success else .Failure
	settle(m)
}

// Deliver a retained disposition and poll. Busy keeps the record for service.
@(private)
settle :: proc(m: ^Mount) {
	if !live(m) || m.panel.busy != 0 {return}
	observe(m)
	switch m.terminal {
	case .None:
	case .Discarded:
		if ev.report_region(&m.host, m.handle, .Discarded) != gpb.Status.Ok {return}
		d.step(&m.decisions, {op = .Retire})
		m.counts.discarded += 1
		m.terminal = .None
	case .Success, .Failure:
		// A repeated Submitted report is refused, which is harmless here.
		_ = ev.report_region(&m.host, m.handle, .Submitted)
		disposition := ev.Disposition.Completed if m.terminal == .Success else ev.Disposition.Failed
		if ev.report_region(&m.host, m.handle, disposition) != gpb.Status.Ok {return}
		d.step(&m.decisions, {op = .Retire, submitted = true, success = m.terminal == .Success})
		m.terminal = .None
	}
	if m.decisions.region == .Completed || m.decisions.region == .Failed {
		status, publish := ev.poll_region(&m.host, m.handle)
		done := status == .Ok || status == .GPU_Error
		if d.step(&m.decisions, {op = .Poll, ok = done, eligible = publish}) == .Released && publish {
			m.counts.published += 1
		}
	}
}

// One eligible service turn. True means the panel's picture changed.
service :: proc(m: ^Mount) -> bool {
	if !live(m) {return false}
	settle(m)
	poll_capture(m)
	changed := false
	if d.pump_allowed(m.decisions) && m.terminal == .None && working(m) {
		before := re.state(m.panel).generation
		if ev.service(&m.host) == .Invalid {report(m, "editor snapshot refused")}
		changed = re.state(m.panel).generation != before
		observe(m)
	}
	if failed(m) {report(m, "movie unavailable")}
	return changed
}

needs_service :: proc(m: ^Mount) -> bool {
	if !live(m) {return false}
	return d.demand(m.decisions) || m.terminal != .None || (d.pump_allowed(m.decisions) && working(m))
}

// True exactly once for each owed redraw, after the mount became idle.
wake :: proc(m: ^Mount) -> bool {
	if !live(m) || m.terminal != .None {return false}
	return d.step(&m.decisions, {op = .Wake}) == .Wake
}

@(private)
report :: proc(m: ^Mount, message: string) {
	if m.reported {return}
	m.reported = true
	fmt.eprintfln("video: %s", message)
}

// Drop renderer-specific state. The paused playback session survives.
release_renderer :: proc(m: ^Mount) -> bool {
	if m.renderer == nil {return true}
	if !idle(m) {return false}
	if live(m) && ev.release_renderer(&m.host, m.renderer) != .Ok {return false}
	if m.siblings != nil {
		if pb.destroy(m.siblings) != .None {return false}
		free(m.siblings, m.allocator)
		m.siblings = nil
	}
	if m.painter_ready {
		if rp.painter_destroy(&m.painter) != .None {return false}
		m.painter_ready = false
	}
	surface.release(&m.target)
	surface.destroy(&m.compositor)
	m.renderer = nil
	return true
}

// Stop admission and release everything. False means retry later. A closed or
// never attached Mount reports true.
close :: proc(m: ^Mount) -> bool {
	if m == nil || m.self == nil {return true}
	if m.self != m {return false}
	if live(m) {
		d.step(&m.decisions, {op = .Close})
		settle(m)
		poll_capture(m)
	}
	if !idle(m) || !release_renderer(m) {return false}
	if live(m) && ev.close(&m.host) != .None {return false}
	m.block->release()
	m^ = {}
	return true
}

// For a final teardown with no later service turn. The caller has already
// retired its slots. A false result keeps every owner alive.
close_wait :: proc(m: ^Mount) -> bool {
	start := time.tick_now()
	for !close(m) {
		if time.tick_since(start) >= CLOSE_WAIT {return false}
		time.sleep(500 * time.Microsecond)
	}
	return true
}
