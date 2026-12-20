#+build darwin
// Package pdf_bridge composes a real rich_editor.Panel with element_host PDF
// anchors: Markdown conversion, host reconciliation, demand preparation and
// ordered media encoding through Gekko images. See design.md for the
// invariant: a PDF pixel enters a newly encoded panel only from a successful
// upload for the current visible, uncancelled demand whose identity matches
// exactly. One serial thread; every public call holds the busy guard across
// callbacks and nested calls return Busy. The application owns zero-initialized
// Bridge storage, the Panel, the renderer, the rich painter and all frame
// completion. Bukko supplies the element_host.Provider; this package never
// opens files or imports a backend beyond Gekko gpu/images/text.
package pdf_bridge

import "base:runtime"
import "core:math"
import eh "../element_host"
import page "../page"
import rich "../rich"
import rp "../rich_paint"
import rl "../rich_layout"
import re "../rich_editor"
import gpu "../../vendor/gekko/gpu"
import images "../../vendor/gekko/images"
import text "../../vendor/gekko/text"
import dec "./decision"

Error :: dec.Error
Limits :: dec.Limits
Stats :: dec.Stats
Row_Status :: dec.Row_View

DEFAULT_LIMITS :: dec.DEFAULT_LIMITS

// Aliases for the Bridge fields below: within the Bridge declaration the
// field name `dec` would shadow the decision package and cycle.
Dec_State :: dec.State
Dec_Demand :: dec.Demand
Dec_Outcome :: dec.Outcome
DEC_MAX_KEYS :: dec.MAX_KEYS

Mode :: enum u8 {
	Zero,
	Live,
	Closed,
}

Scope :: struct {
	active:   bool,
	strict:   bool,
	rev:      u64,
	cancel:   ^page.Cancel_Token,
	fallback: rp.Media_Provider,
	demands:  []dec.Demand,
	outcomes: []dec.Outcome,
}

Bridge :: struct {
	mode:          Mode,
	busy:          bool,
	allocator:     runtime.Allocator,
	panel:         ^re.Panel,
	renderer:      ^gpu.Renderer,
	renderer_snap: gpu.Renderer,
	dec:           Dec_State,
	painter:       images.Painter,
	active:        Scope,
	demands:       [DEC_MAX_KEYS]Dec_Demand,
	outcomes:      [DEC_MAX_KEYS]Dec_Outcome,
}

map_re :: proc(e: re.Error) -> Error {
	#partial switch e {
	case .None: return .None
	case .Invalid: return .Invalid
	case .Closed: return .Closed
	case .Busy: return .Busy
	case .Overflow: return .Overflow
	case .Allocation: return .Out_Of_Memory
	case .Clipboard: return .Callback
	case .Command: return .Callback
	case .Layout: return .Backend
	case .Stale: return .Stale
	case .Native: return .Backend
	case .Paint: return .GPU
	case .GPU: return .GPU
	}
	return .Callback
}

map_eh_bridge :: proc(e: eh.Error) -> Error {
	return dec.map_eh(e)
}

enter_bridge :: proc(b: ^Bridge) -> Error {
	if b == nil {
		return .Invalid
	}
	if b.busy {
		return .Busy
	}
	if b.mode != .Live {
		return .Closed
	}
	return .None
}

// init_markdown converts Markdown with element_host.markdown_init and opens a
// ready panel over the converted text and store. The panel deep-clones both
// through rich_commands, so the Markdown owner is destroyed on every path
// after a successful conversion. On failure the panel stays zero/uninitialized.
init_markdown :: proc(panel: ^re.Panel, markdown: string, style: re.Style, allocator: runtime.Allocator) -> Error {
	if panel == nil || allocator.procedure == nil {
		return .Invalid
	}
	if panel.ready {
		return .Invalid
	}
	md: eh.Markdown
	if e := eh.markdown_init(&md, markdown, allocator); e != .None {
		return map_eh_bridge(e)
	}
	defer eh.markdown_destroy(&md)
	text := rich.buffer_text(&md.buffer)
	if e := re.init(panel, text, &md.store, style, allocator); e != .None {
		return map_re(e)
	}
	return .None
}

bridge_upload :: proc(user: rawptr, width, height: int, pixels: []u8) -> (rawptr, bool) {
	b := (^Bridge)(user)
	device := gpu.borrow_device(b.renderer)
	tex, err := images.upload_rgba8(device, width, height, 4 * width, pixels)
	return rawptr(tex), err == .None && tex != nil
}

bridge_release :: proc(user: rawptr, tex: rawptr) {
	_ = user
	t := cast(^gpu.Texture)tex
	gpu.release_texture(&t)
}

// Shared preflight for callers that must reject invalid provider configuration
// before creating graphics resources or acquiring a document.
@(private)
provider_config_valid :: proc(provider: eh.Provider, allocator: runtime.Allocator, limits: Limits) -> bool {
	return provider.acquire != nil && provider.drop != nil && allocator.procedure != nil && dec.limits_valid(limits)
}

init :: proc(
	b: ^Bridge,
	panel: ^re.Panel,
	renderer: ^gpu.Renderer,
	provider: eh.Provider,
	allocator: runtime.Allocator,
	limits: Limits,
) -> Error {
	if b != nil && b.busy {return .Busy}
	if panel == nil || !panel.ready {return .Invalid}
	return init_common(b,panel,renderer,provider,allocator,limits)
}

// init_media supports a borrowed layout in an existing render pass.
// Use one bridge per in-flight slot. The source revision and its mappings
// must remain immutable until the slot retires.
init_media :: proc(b: ^Bridge, renderer: ^gpu.Renderer, provider: eh.Provider, allocator: runtime.Allocator, limits: Limits) -> Error {
	return init_common(b,nil,renderer,provider,allocator,limits)
}

@(private)
init_common :: proc(b: ^Bridge, panel: ^re.Panel, renderer: ^gpu.Renderer, provider: eh.Provider, allocator: runtime.Allocator, limits: Limits) -> Error {
	if b == nil {return .Invalid}
	if b.busy {return .Busy}
	if b.mode == .Live {
		return .Invalid
	}
	if renderer == nil || !gpu.ready(renderer) {
		return .Invalid
	}
	if !provider_config_valid(provider, allocator, limits) {
		return .Invalid
	}
	b.busy = true
	defer b.busy = false
	if e := dec.init(&b.dec, provider, b, bridge_upload, bridge_release, allocator, limits); e != .None {
		return e
	}
	device := gpu.borrow_device(renderer)
	painter, perr := images.painter_create(device)
	if perr != .None || device == nil {
		_ = dec.destroy(&b.dec)
		return .GPU
	}
	b.painter = painter
	b.panel = panel
	b.renderer = renderer
	b.renderer_snap = renderer^
	b.allocator = allocator
	b.mode = .Live
	return .None
}

destroy :: proc(b: ^Bridge) -> Error {
	if b == nil {
		return .Invalid
	}
	if b.busy {
		return .Busy
	}
	if b.mode != .Live {
		return .None
	}
	allocator := b.allocator
	b.busy = true
	b.mode = .Closed
	b.active = {}
	if e := dec.destroy(&b.dec); e != .None {return e}
	images.painter_destroy(&b.painter)
	b^ = {}
	b.mode = .Closed
	b.allocator = allocator
	return .None
}

// panel_keys reads the active owner's PDF anchors (including IME preview)
// into a borrowed key slice inside buf. Returns count and over-limit flag.
panel_keys :: proc(panel: ^re.Panel, buf: []eh.Key) -> (n: int, limited: bool) {
	return element_keys(re.state(panel).content.elements,buf)
}

@(private)
element_keys :: proc(elements: []rich.Rich_Element, buf: []eh.Key) -> (n: int, limited: bool) {
	for el in elements {
		custom, is_custom := el.media.(rich.Custom)
		if !is_custom {
			continue
		}
		if custom.kind != eh.PDF_PAGE_KIND && custom.kind != eh.PDF_BOOK_KIND {
			continue
		}
		if n >= len(buf) {
			return n, true
		}
		buf[n] = eh.Key{id = el.id, kind = custom.kind, payload = custom.payload}
		n += 1
	}
	return n, false
}

sync :: proc(b: ^Bridge, panel: ^re.Panel, revision: u64) -> Error {
	if err := enter_bridge(b); err != .None {
		return err
	}
	if panel == nil || !panel.ready {
		return .Invalid
	}
	_, has_rev := dec.committed(&b.dec)
	cur_rev, _ := dec.committed(&b.dec)
	if !has_rev {
		if panel != b.panel {
			return .Stale
		}
	} else if revision == cur_rev {
		if panel != b.panel {
			return .Stale
		}
	} else if revision < cur_rev {
		return .Stale
	}
	// revision > cur_rev (or first): candidate may be b.panel or a replacement.
	buf: [dec.MAX_KEYS]eh.Key
	n, limited := panel_keys(panel, buf[:])
	if limited {
		return .Limit
	}
	b.busy = true
	defer b.busy = false
	if e := dec.sync(&b.dec, revision, buf[:n]); e != .None {
		return e
	}
	b.panel = panel
	return .None
}

set_visible :: proc(b: ^Bridge, revision: u64, on: bool) -> Error {
	if err := enter_bridge(b); err != .None {
		return err
	}
	b.busy = true
	defer b.busy = false
	return dec.set_visible(&b.dec, revision, on)
}

set_page :: proc(b: ^Bridge, revision: u64, key: eh.Key, index: u64) -> Error {
	if err := enter_bridge(b); err != .None {
		return err
	}
	b.busy = true
	defer b.busy = false
	return dec.set_page(&b.dec, revision, key, index)
}

retry :: proc(b: ^Bridge, revision: u64, key: eh.Key) -> Error {
	if err := enter_bridge(b); err != .None {
		return err
	}
	b.busy = true
	defer b.busy = false
	return dec.retry(&b.dec, revision, key)
}

status :: proc(b: ^Bridge, id: u64) -> (Row_Status, bool) {
	if b == nil || b.busy || b.mode != .Live {
		return {}, false
	}
	j := dec.row_by_id(&b.dec, id)
	if j < 0 {
		return {}, false
	}
	return dec.row_view(&b.dec, j), true
}

stats :: proc(b: ^Bridge) -> Stats {
	// Callbacks can reenter while teardown or preparation has only partly
	// updated the counters. Do not expose that intermediate snapshot.
	if b == nil || b.busy || b.mode != .Live {
		return {}
	}
	return dec.stats(&b.dec)
}

finite64 :: proc(v: f64) -> bool {
	return !math.is_nan(v) && !math.is_inf(v)
}

// raster_dim ceils a scaled slot extent in f64. Values outside 1..4096 are
// reported as sentinels (0 or 4097) so decision size checks reject them
// without a narrowing conversion of an unchecked float.
raster_dim :: proc(v: f64) -> int {
	if !finite64(v) || !(v > 0) {
		return 0
	}
	c := math.ceil(v)
	if c > 4096 {
		return 4097
	}
	if c < 1 {
		return 0
	}
	return int(c)
}

// fit maps a cropped bitmap into a slot preserving aspect: bitmap pixels are
// converted to logical extents through the per-axis request scale, both axes
// share one uniform minimum factor, and the result is centered.
fit :: proc(slot: gpu.Rect, bmp_w, bmp_h: u32, scale: [2]f64) -> (gpu.Rect, bool) {
	if bmp_w == 0 || bmp_h == 0 || !finite64(scale.x) || !finite64(scale.y) || !(scale.x > 0) || !(scale.y > 0) {
		return {}, false
	}
	if !finite64(slot.x) || !finite64(slot.y) || !finite64(slot.width) || !finite64(slot.height) ||
	   !(slot.width > 0) || !(slot.height > 0) {
		return {}, false
	}
	x := f64(bmp_w) / scale.x
	y := f64(bmp_h) / scale.y
	if !finite64(x) || !finite64(y) || !(x > 0) || !(y > 0) {
		return {}, false
	}
	s := min(slot.width / x, slot.height / y)
	if !finite64(s) || !(s > 0) {
		return {}, false
	}
	w := x * s
	h := y * s
	if !finite64(w) || !finite64(h) || !(w > 0) || !(h > 0) {
		return {}, false
	}
	if w > slot.width {
		if w <= slot.width + 1e-9 {
			w = slot.width
		} else {
			return {}, false
		}
	}
	if h > slot.height {
		if h <= slot.height + 1e-9 {
			h = slot.height
		} else {
			return {}, false
		}
	}
	return gpu.Rect{slot.x + (slot.width - w) / 2, slot.y + (slot.height - h) / 2, w, h}, true
}

cancelled_req :: proc(cancel: ^page.Cancel_Token) -> bool {
	return cancel != nil && page.cancel_token_is_cancelled(cancel^)
}

media_draw :: proc(user: rawptr, enc: ^gpu.Encoder, req: ^rp.Media_Draw) -> bool {
	b := (^Bridge)(user)
	if b == nil || req == nil || !b.active.active {
		return false
	}
	scope := b.active
	for d, i in scope.demands {
		if d.key.id != req.id {
			continue
		}
		oc := scope.outcomes[i]
		// Observe cancellation even when preparation did not authorize an offer
		// or the ordered callback no longer matches its dimensions.
		if !dec.authorize_draw(&b.dec, scope.rev, d, oc, scope.cancel) {
			if b.panel == nil && oc.status != .None && scope.fallback.draw != nil {
				return scope.fallback.draw(scope.fallback.user,enc,req)
			}
			return true
		}
		// A prepared result is usable only for the exact raster requested by
		// the ordered callback and still resident in this revision.
		if d.width != raster_dim(req.slot.width * req.scale.x) ||
		   d.height != raster_dim(req.slot.height * req.scale.y) {
			return !scope.strict
		}
		rect, ok := fit(req.slot, oc.bmp_width, oc.bmp_height, req.scale)
		if !ok {
			return true
		}
		tex := cast(^gpu.Texture)oc.tex
		draw := images.Draw{texture = tex, bounds = rect, clip = req.clip}
		draws := [1]images.Draw{draw}
		if images.emit_draws(&b.painter, enc, req.target, req.logical, draws[:]) != .None {
			return false
		}
		pixels := gpu.target_size(req.target)
		if !gpu.set_clip(enc, pixels, req.clip_px) {
			return false
		}
		return true
	}
	if dec.row_by_id(&b.dec, req.id) >= 0 {
		return true
	}
	if scope.fallback.draw != nil {
		return scope.fallback.draw(scope.fallback.user, enc, req)
	}
	return true
}

// collect_demands computes the ordered visible PDF batch without invoking provider callbacks.
@(private)
collect_demands :: proc(b: ^Bridge, panel: ^re.Panel, view: rl.View, logical: [2]f64, pixels: [2]int, scale: [2]f64) -> int {
	return collect_view(b,panel.vp.bounds,panel.vp.clip,view,logical,pixels,scale)
}

@(private)
collect_view :: proc(b: ^Bridge, bounds, clip: gpu.Rect, view: rl.View, logical: [2]f64, pixels: [2]int, scale: [2]f64) -> int {
	origin := [2]f64{bounds.x, bounds.y}
	count := 0
	full := gpu.Rect{0, 0, logical.x, logical.y}
	panel_clip := rp.rect_intersect(rp.rect_intersect(bounds, clip), full)
	mask := rp.rect_intersect(rp.irect_to_rect(view.inputs.viewport, origin), panel_clip)
	for raw in view.raw_media {
		pub_idx := -1
		for m, mi in view.media {
			if m.id == raw.id {
				pub_idx = mi
				break
			}
		}
		if pub_idx < 0 {
			continue
		}
		pub := view.media[pub_idx]
		slot, _, _, valid, visible := rp.media_placement(raw.rect, pub.rect, origin, mask, logical, pixels)
		if !valid || !visible {
			continue
		}
		j := dec.row_by_id(&b.dec, raw.id)
		if j < 0 || count >= dec.MAX_KEYS {
			continue
		}
		row := dec.row_view(&b.dec, j)
		b.demands[count] = dec.Demand {
			key    = row.key,
			page   = row.page,
			width  = raster_dim(slot.width * scale.x),
			height = raster_dim(slot.height * scale.y),
		}
		count += 1
	}
	return count
}

// Only individual content errors can leave a placeholder. A broken batch,
// allocation failure or failed upload must not become a presentable frame.
@(private)
window_batch_error :: proc(prep: Error, outcomes: []dec.Outcome) -> Error {
	if prep != .None {return prep}
	failure := Error.None
	for outcome in outcomes {
		switch outcome.status {
		case .None, .Missing, .Unavailable, .Invalid_Source, .Invalid_Spec, .Out_Of_Range,
		     .Backend, .Callback, .Limit:
		case .GPU: return .GPU
		case .Busy, .Closed, .Invalid, .Stale, .Hidden, .Cancelled, .Out_Of_Memory, .Overflow, .Duplicate_Id:
			if failure == .None {failure = outcome.status}
		}
	}
	return failure
}

encode :: proc(
	b: ^Bridge,
	panel: ^re.Panel,
	revision: u64,
	painter: ^rp.Painter,
	cmd: ^gpu.Command,
	pass: ^gpu.Pass,
	logical: [2]f64,
	fallback: rp.Media_Provider,
	cancel: ^page.Cancel_Token,
) -> (frame: rp.Frame_Handle, gen: u64, diag: Stats, err: Error) {
	return encode_impl(b,panel,revision,painter,cmd,pass,logical,fallback,cancel,nil)
}

@(private)
encode_impl :: proc(
	b: ^Bridge,
	panel: ^re.Panel,
	revision: u64,
	painter: ^rp.Painter,
	cmd: ^gpu.Command,
	pass: ^gpu.Pass,
	logical: [2]f64,
	fallback: rp.Media_Provider,
	cancel: ^page.Cancel_Token,
	a: ^Adapter,
) -> (frame: rp.Frame_Handle, gen: u64, diag: Stats, err: Error) {
	if e := enter_bridge(b); e != .None {
		return {}, 0, {}, e
	}
	if panel == nil || !panel.ready {
		return {}, 0, dec.stats(&b.dec), .Invalid
	}
	if panel != b.panel {
		return {}, 0, dec.stats(&b.dec), .Stale
	}
	cur_rev, has_rev := dec.committed(&b.dec)
	if !has_rev || (a == nil && revision != cur_rev) {
		return {}, 0, dec.stats(&b.dec), .Stale
	}
	if painter == nil || !painter.ready || painter.renderer != b.renderer {
		return {}, 0, dec.stats(&b.dec), .Invalid
	}
	if b.renderer_snap != painter.renderer^ {
		return {}, 0, dec.stats(&b.dec), .Invalid
	}
	if !gpu.ready(b.renderer) || cmd == nil || pass == nil {
		return {}, 0, dec.stats(&b.dec), .Invalid
	}
	target := gpu.color_target(pass)
	if target == nil || !gpu.owns_command(b.renderer, cmd) || !gpu.owns_texture(b.renderer, target) {
		return {}, 0, dec.stats(&b.dec), .Invalid
	}
	pixels := gpu.target_size(target)
	scale, scale_ok := text.scale_for_target(logical.x, logical.y, pixels.x, pixels.y)
	if !scale_ok {
		return {}, 0, dec.stats(&b.dec), .Invalid
	}
	if text.validate_pass_descriptor(painter.tp, cmd, pass, target, logical, true, re.BACKGROUND) != .None {
		return {}, 0, dec.stats(&b.dec), .Invalid
	}
	if fallback.draw == rp.routing_provider().draw {
		return {}, 0, dec.stats(&b.dec), .Invalid
	}
	b.busy = true
	defer b.busy = false
	defer b.active = {}
	buf: [dec.MAX_KEYS]eh.Key
	n, limited := panel_keys(panel, buf[:])
	if limited {
		return {}, 0, dec.stats(&b.dec), .Limit
	}
	if a != nil {
		panel.busy += 1
		if a.sources != nil {a.sources.busy = true}
	}
	sync_error := dec.sync(&b.dec,revision,buf[:n])
	if a != nil {
		if s := a.sources; s != nil {
			if s.requested != a.epoch {
				s.last_error = sync_error
				if sync_error == .None {
					a.epoch,s.failed_epoch = s.requested,0
					s.activate(s.user,a.epoch)
				} else if sync_error == .Out_Of_Memory {
					s.failed_epoch = s.requested
				}
			}
			s.busy = false
		}
		panel.busy -= 1
	}
	if sync_error != .None {return {},0,dec.stats(&b.dec),sync_error}
	if a != nil && !same_document(a,panel) {return {},0,dec.stats(&b.dec),.Stale}
	if e := re.layout(panel); e != .None {
		return {}, 0, dec.stats(&b.dec), map_re(e)
	}
	view, vok := re.view(panel)
	if !vok {
		return {}, 0, dec.stats(&b.dec), .Stale
	}
	count := 0
	if dec.is_visible(&b.dec) {
		count = collect_demands(b, panel, view, logical, pixels, scale)
		// Preparation borrows only bridge-owned demands. The window pins
		// the panel, but a provider may edit it or stage a new mapping.
		prep := dec.prepare(&b.dec, revision, b.demands[:count], cancel, b.outcomes[:count])
		if a != nil {
			if failure := window_batch_error(prep,b.outcomes[:count]); failure != .None {
				return {},0,dec.stats(&b.dec),failure
			}
			if !source_current(a.sources,a.epoch,a.epoch) || !same_document(a,panel) {
				return {},0,dec.stats(&b.dec),.Stale
			}
			if le := re.layout(panel); le != .None {return {},0,dec.stats(&b.dec),map_re(le)}
			fresh,ok := re.view(panel)
			old := b.demands
			if !ok || collect_demands(b,panel,fresh,logical,pixels,scale) != count {
				return {},0,dec.stats(&b.dec),.Stale
			}
			for d,i in b.demands[:count] {
				if d != old[i] {return {},0,dec.stats(&b.dec),.Stale}
			}
		}
	}
	if _, ok2 := re.view(panel); !ok2 {
		return {}, 0, dec.stats(&b.dec), .Stale
	}
	b.active = Scope{active = true, strict = a != nil, rev = revision, cancel = cancel, fallback = fallback, demands = b.demands[:count], outcomes = b.outcomes[:count]}
	debt: ^bool
	if a != nil {debt = &a.debt}
	f, g, eerr := re.encode_frame(panel, painter, cmd, pass, logical, rp.Media_Provider{user = b, draw = media_draw},re.BACKGROUND,debt)
	b.active = {}
	if eerr != .None {
		return f, 0, dec.stats(&b.dec), map_re(eerr)
	}
	return f, g, dec.stats(&b.dec), .None
}

Media_Page :: struct {
	key: eh.Key,
	first, count, index: u32,
}

// Borrow the provider only through the corresponding encode. Keep the
// bridge and textures alive until GPU completion before preparing again.
begin_media :: proc(b: ^Bridge, revision: u64, elements: []rich.Rich_Element, view: rl.View,
                    bounds, clip: gpu.Rect, logical: [2]f64, pixels: [2]int, fallback: rp.Media_Provider, pages: []Media_Page = nil) -> (rp.Media_Provider, Error) {
	if e := enter_bridge(b); e != .None {return {},e}
	if b.panel != nil {return {},.Invalid}
	scale, ok := text.scale_for_target(logical.x,logical.y,pixels.x,pixels.y)
	if !ok {return {},.Invalid}
	b.busy = true
	defer if !b.active.active {b.busy = false}
	keys: [dec.MAX_KEYS]eh.Key
	n, limited := element_keys(elements,keys[:])
	if limited {return {},.Limit}
	if e := dec.sync(&b.dec,revision,keys[:n]); e != .None {return {},e}
	// Apply the pane's selection to this idle slot only. Other slots may
	// still be sampling the previous page.
	for choice in pages {
		if choice.index >= choice.count {return {},.Out_Of_Range}
		if e := dec.set_page(&b.dec,revision,choice.key,u64(choice.index)); e != .None {return {},e}
	}
	count := collect_view(b,bounds,clip,view,logical,pixels,scale)
	demands, outcomes := b.demands[:count], b.outcomes[:count]
	prep := dec.prepare(&b.dec,revision,demands,nil,outcomes)
	if e := window_batch_error(prep,outcomes); e != .None {return {},e}
	b.active = {active=true,strict=true,rev=revision,fallback=fallback,demands=demands,outcomes=outcomes}
	return {user=b,draw=media_draw},.None
}

end_media :: proc(b: ^Bridge) {
	if b != nil && b.panel == nil && b.active.active {
		b.active = {}
		b.busy = false
	}
}
