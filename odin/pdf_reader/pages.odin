#+build darwin
// pages.odin: the narrow shared entry for hosts that paint pages without a Reader (the page
// catalog) and the registry-scoped frame handles.
//
// prepare_pages reuses the Ticket, the Frame_Builder and the push_* helpers of frame.odin, so a
// catalog frame has exactly the ownership of a reader frame: one Image_Lease per drawn page is
// moved into the ticket, every draw record is owned by the ticket and nothing borrowed from the
// descriptors survives the call. Descriptors are borrowed for the call only.
//
// Frame_Id is a registry scoped, never reused identity backed by a bounded table of live
// tickets. It indexes tickets and owns nothing. ticket_free removes the entry on every path,
// so a stale id fails closed even after the ticket memory was reused.
package pdf_reader

import "base:intrinsics"
import pg "../page"
import pc "../pdf_cache"
import gfx "../../vendor/gekko/gpu"
import paths "../../vendor/gekko/paths"
import gi "../../vendor/gekko/images"

HOVER_RGBA :: [4]f32{0x19 / 255.0, 0x9C / 255.0, 0x91 / 255.0, 1}
FOCUS_RGBA :: [4]f32{0x31 / 255.0, 0x5F / 255.0, 0xD4 / 255.0, 1}
BAND_WIDTH :: f64(2)
FOCUS_INSET :: f64(3)

// Everything one page draws, in paint order: paper, image or label, hover band, focus band,
// highlights in the supplied order, then the open stroke. bounds is the full page rectangle,
// clip the effective clip (outer clip intersected with the page). Slices are borrowed.
Page_Desc :: struct {
	page:       u32,
	key:        pc.Cache_Key, // exact thumbnail key, meaningful only with has_key
	has_key:    bool,
	bounds:     gfx.Rect,
	clip:       gfx.Rect,
	highlights: []pg.Page_Highlight,
	hover:      bool,
	focus:      bool,
	stroke:     []pg.Norm_Pt, // normalized samples of the open lasso stroke, empty for none
}

@(private)
rect_ok :: proc(r: gfx.Rect) -> bool {
	return pg.finite_f64(r.x) && pg.finite_f64(r.y) && pg.finite_f64(r.width) && pg.finite_f64(r.height) && r.width >= 0 && r.height >= 0 && pg.finite_f64(r.x + r.width) && pg.finite_f64(r.y + r.height)
}

// Shared target validation of reader_prepare. Returns the device scales.
@(private)
validate_target :: proc(reg: ^Registry, gpu: ^Gpu, p: Frame_Params) -> (sx, sy: f64, err: Error) {
	if gpu != nil && !gpu.ready {
		return 0, 0, .Bad_Input
	}
	if gpu != nil && reg.cache.device != gfx.borrow_device(gpu.renderer) {
		return 0, 0, .Metal
	}
	if !pg.finite_f64(p.logical.x) || !pg.finite_f64(p.logical.y) || !(p.logical.x > 0) || !(p.logical.y > 0) || p.pixels.x <= 0 || p.pixels.y <= 0 {
		return 0, 0, .Bad_Input
	}
	if !rect_ok(p.clip) {
		return 0, 0, .Bad_Input
	}
	sx = f64(p.pixels.x) / p.logical.x
	sy = f64(p.pixels.y) / p.logical.y
	scale_x, scale_y := f32(sx), f32(sy)
	if !pg.finite_f64(sx) || !pg.finite_f64(sy) || !finite(scale_x) || !finite(scale_y) || !(scale_x > 0) || !(scale_y > 0) {
		return 0, 0, .Bad_Input
	}
	return sx, sy, .None
}

// Truncates in f64 (no f32 round trip), clamping to [1, max(u32)].
@(private)
trunc_u32_f64 :: proc(x: f64) -> u32 {
	if !(x >= 1) {
		return 1
	}
	if x >= f64(max(u32)) {
		return max(u32)
	}
	return u32(x)
}

@(private)
push_rects_f64 :: proc(b: ^Frame_Builder, rects: []pg.Norm_Rect, rect, clip: gfx.Rect, rgba: [4]f32) -> Error {
	pw := trunc_u32_f64(rect.width)
	ph := trunc_u32_f64(rect.height)
	for nr in rects {
		if !pg.norm_rect_is_well_formed(nr) {
			continue
		}
		px := pg.norm_rect_to_px(nr, pw, ph)
		bounds := gfx.Rect{rect.x + f64(px.x0), rect.y + f64(px.y0), f64(px.x1) - f64(px.x0), f64(px.y1) - f64(px.y0)}
		if e := push_quad(b, bounds, clip, rgba); e != .None {
			return e
		}
	}
	return .None
}

@(private)
inset_rect :: proc(r: gfx.Rect, d: f64) -> gfx.Rect {
	return gfx.Rect{r.x + d, r.y + d, max(r.width - 2 * d, 0), max(r.height - 2 * d, 0)}
}

// A band of BAND_WIDTH just inside `inset` from the page boundary: the outer rectangle minus
// the further inset rectangle, as four strips. An empty inner rectangle leaves a solid fill.
@(private)
push_band :: proc(b: ^Frame_Builder, full, clip: gfx.Rect, inset: f64, rgba: [4]f32) -> Error {
	o := inset_rect(full, inset)
	if rect_empty(o) {
		return .None
	}
	in_ := inset_rect(o, BAND_WIDTH)
	if rect_empty(in_) {
		return push_quad(b, o, clip, rgba)
	}
	top := gfx.Rect{o.x, o.y, o.width, in_.y - o.y}
	bot := gfx.Rect{o.x, in_.y + in_.height, o.width, (o.y + o.height) - (in_.y + in_.height)}
	left := gfx.Rect{o.x, in_.y, in_.x - o.x, in_.height}
	right := gfx.Rect{in_.x + in_.width, in_.y, (o.x + o.width) - (in_.x + in_.width), in_.height}
	for strip in ([4]gfx.Rect{top, bot, left, right}) {
		if e := push_quad(b, strip, clip, rgba); e != .None {
			return e
		}
	}
	return .None
}

// Open stroke over normalized samples projected through the full page rectangle.
@(private)
push_stroke_pts :: proc(b: ^Frame_Builder, pts: []pg.Norm_Pt, rect, clip: gfx.Rect) -> Error {
	if e := gpu_step(b.g); e != .None {
		return e
	}
	t := b.t
	a := t.allocator
	cmds, cerr := make([dynamic]paths.Command, 0, len(pts), a)
	if cerr != .None {
		return .Allocation
	}
	defer delete(cmds)
	last: paths.Point
	for p in pts {
		pt := paths.Point{rect.x + rect.width * (f64(p.x) / 10000), rect.y + rect.height * (f64(p.y) / 10000)}
		if len(cmds) > 0 && pt == last {
			continue
		}
		verb := paths.Verb.Line if len(cmds) > 0 else paths.Verb.Move
		if _, aerr := append(&cmds, paths.Command{verb = verb, p = {pt, {}, {}}}); aerr != .None {
			return .Allocation
		}
		last = pt
	}
	if len(cmds) < 2 {
		return .None
	}
	if reserve(&t.prepared, len(t.prepared) + 1) != .None || reserve(&t.path_draws, len(t.path_draws) + 1) != .None {
		return .Allocation
	}
	pr, aerr := new(paths.Prepared, a)
	if aerr != .None {
		return .Allocation
	}
	if perr := paths.prepare(b.g.path_painter, t.target, cmds[:], paths.stroke_style(STROKE_WIDTH), pr, a); perr != .None {
		free(pr, a)
		return .Paths
	}
	append(&t.prepared, pr)
	append(&t.path_draws, paths.Draw{prepared = pr, clip = clip, color = SELECTION_STROKE()})
	return push_span(t, .Paths, len(t.path_draws) - 1)
}

@(private)
build_desc :: proc(b: ^Frame_Builder, d: Page_Desc, lease_idx: int) -> Error {
	t := b.t
	g := b.g
	if e := push_quad(b, d.bounds, d.clip, PAPER_RGBA); e != .None {
		return e
	}
	if lease_idx >= 0 {
		if e := gpu_step(g); e != .None {
			return e
		}
		tex := pc.image_texture(t.leases[lease_idx].lease)
		if !gfx.owns_texture(g.renderer, tex) {
			return .Metal
		}
		_, vis := gfx.quad_pixel_box(gfx.Quad{bounds = d.clip, clip = d.clip, rgba = {0, 0, 0, 1}}, b.lw, b.lh, t.pixels.x, t.pixels.y)
		if vis {
			append(&t.images, gi.Draw{texture = tex, bounds = d.bounds, clip = d.clip})
			t.leases[lease_idx].visible = true
			if e := push_span(t, .Images, len(t.images) - 1); e != .None {
				return e
			}
		}
	} else if e := push_label(b, d.page, {d.bounds.x, d.bounds.y}, d.clip); e != .None {
		return e
	}
	if d.hover {
		if e := push_band(b, d.bounds, d.clip, 0, HOVER_RGBA); e != .None {
			return e
		}
	}
	if d.focus {
		if e := push_band(b, d.bounds, d.clip, FOCUS_INSET, FOCUS_RGBA); e != .None {
			return e
		}
	}
	for h in d.highlights {
		if h.page != d.page {
			continue
		}
		if e := push_rects_f64(b, h.rects, d.bounds, d.clip, quantize_color(h.rgba)); e != .None {
			return e
		}
	}
	if len(d.stroke) > 0 {
		if e := push_stroke_pts(b, d.stroke, d.bounds, d.clip); e != .None {
			return e
		}
	}
	return .None
}

// Prepare one frame for the given descriptors (ascending pages). Validates everything before
// any lease is taken. On error nothing leaks and no id is issued. With a nil gpu the ticket
// only holds leases (headless lifetime tests). Never requests cache work: demand belongs to
// the caller's consumer.
// Live frame ids one registry will hold (prepared or submitted, not yet freed).
MAX_REGISTRY_FRAMES :: 256

prepare_pages :: proc(reg: ^Registry, gpu: ^Gpu, p: Frame_Params, descs: []Page_Desc, allocator := context.allocator) -> (id: Frame_Id, err: Error) {
	if reg == nil || reg.self != reg {
		return {}, .Bad_Input
	}
	sx, sy, verr := validate_target(reg, gpu, p)
	if verr != .None {
		return {}, verr
	}
	last_page: u32
	for d, i in descs {
		if !rect_ok(d.bounds) || !rect_ok(d.clip) {
			return {}, .Bad_Input
		}
		if i > 0 && d.page <= last_page {
			return {}, .Bad_Input
		}
		last_page = d.page
		if d.has_key && (d.key.page != d.page || d.key.lod != .Thumbnail || !registry_source_live(reg, d.key.source_id)) {
			return {}, .Bad_Input
		}
		for h in d.highlights {
			if !color_valid(h.rgba) {
				return {}, .Bad_Input
			}
		}
	}
	if reg.next_frame == max(u64) {
		return {}, .Overflow
	}
	if len(reg.frames) >= MAX_REGISTRY_FRAMES {
		return {}, .Overflow
	}
	if reserve(&reg.frames, len(reg.frames) + 1) != .None {
		return {}, .Allocation
	}
	tk, terr := ticket_new(reg, gpu, p, allocator)
	if terr != .None {
		return {}, terr
	}
	b := Frame_Builder {
		t  = tk,
		g  = gpu,
		lw = p.logical.x,
		lh = p.logical.y,
	}
	b.scale2 = {sx, sy}
	for desc in descs {
		// A descriptor cannot extend the host's inherited clip or the page.  Do
		// this before acquiring a lease as well as before producing draw records.
		d := desc
		d.clip = rect_intersect(rect_intersect(d.clip, d.bounds), rect_intersect(p.clip, gfx.Rect{0, 0, p.logical.x, p.logical.y}))
		if rect_empty(d.clip) {
			continue
		}
		_, visible := gfx.quad_pixel_box(gfx.Quad{bounds = d.clip, clip = d.clip, rgba = {0, 0, 0, 1}}, p.logical.x, p.logical.y, p.pixels.x, p.pixels.y)
		if !visible {
			continue
		}
		// Capacity first, so a lease can never be orphaned by a failed append.
		if reserve(&tk.leases, len(tk.leases) + 1) != .None || reserve(&tk.images, len(tk.images) + 1) != .None {
			ticket_free(tk)
			return {}, .Allocation
		}
		lease_idx := -1
		if d.has_key {
			look, lease, lres := pc.cache_get(reg.cache, d.key)
			if lres != .None {
				ticket_free(tk)
				return {}, error_from_resource(lres)
			}
			if look == .Ready {
				append(&tk.leases, Lease_Rec{key = d.key, lease = lease})
				reg.live_leases += 1
				lease_idx = len(tk.leases) - 1
			}
		}
		if gpu == nil {
			continue
		}
		if e := build_desc(&b, d, lease_idx); e != .None {
			ticket_free(tk)
			return {}, e
		}
	}
	if gpu != nil {
		if perr := paths.validate_draws(gpu.path_painter, tk.target, tk.path_draws[:]); perr != .None {
			ticket_free(tk)
			return {}, .Paths
		}
	}
	reg.next_frame += 1
	tk.frame_id = reg.next_frame
	// Capacity was reserved above.
	append(&reg.frames, Frame_Rec{id = tk.frame_id, ticket = tk})
	reg.tickets_prepared += 1
	return Frame_Id{reg = reg, id = tk.frame_id}, .None
}

// ---------------------------------------------------------------------------
// Frame handles

@(private)
frame_unindex :: proc(reg: ^Registry, id: u64) {
	for rec, i in reg.frames {
		if rec.id == id {
			ordered_remove(&reg.frames, i)
			return
		}
	}
}

// Validates the registry, the id and the live table before any ticket pointer is followed.
@(private)
frame_lookup :: proc(id: Frame_Id) -> ^Ticket {
	reg := id.reg
	if reg == nil || reg.self != reg || id.id == 0 {
		return nil
	}
	for rec in reg.frames {
		if rec.id == id.id {
			if rec.ticket != nil && rec.ticket.self == rec.ticket && rec.ticket.frame_id == id.id {
				return rec.ticket
			}
			return nil
		}
	}
	return nil
}

frame_encode :: proc(id: Frame_Id, enc: ^gfx.Encoder, target: ^gfx.Texture) -> (err: Error, partial: bool) {
	t := frame_lookup(id)
	if t == nil {
		return .Bad_Input, false
	}
	return ticket_encode(t, enc, target)
}

frame_submit :: proc(id: Frame_Id, cmd: ^gfx.Command) -> Error {
	t := frame_lookup(id)
	if t == nil {
		return .Bad_Input
	}
	return ticket_submit(t, cmd)
}

// True when an unsubmitted frame was aborted. A submitted, stale or foreign id returns false.
frame_abort :: proc(id: Frame_Id) -> bool {
	t := frame_lookup(id)
	if t == nil {
		return false
	}
	return ticket_abort(t)
}

// (state, live). Stale ids report (zero, false). A submitted frame stays Submitted until
// registry_retire_done.
frame_status :: proc(id: Frame_Id) -> (state: Ticket_State, live: bool) {
	t := frame_lookup(id)
	if t == nil {
		return {}, false
	}
	return t.state, true
}

// Headless stand-in for the completion handler. Accepts exactly one signal for a live
// Submitted headless frame whose completion is still pending.
frame_complete_manual :: proc(id: Frame_Id, success: bool) -> bool {
	t := frame_lookup(id)
	if t == nil || t.state != .Submitted || t.gpu != nil || t.block != nil {
		return false
	}
	if intrinsics.atomic_load_explicit(&t.gpu_state, .Acquire) != GPU_PENDING {
		return false
	}
	ticket_complete_manual(t, success)
	return true
}

// Number of live frame ids of the registry (prepared or submitted, not yet freed).
registry_frames :: proc(reg: ^Registry) -> int {
	if reg == nil || reg.self != reg {
		return 0
	}
	return len(reg.frames)
}

// See ticket_retire_external. Stale ids cannot retire a later frame.
frame_retire_external :: proc(id: Frame_Id) -> bool {
	return ticket_retire_external(frame_lookup(id))
}
