#+build darwin
package pdf_embed

// catalog.odin: the catalog_view backend of a "pdf-book" slot (`view=catalog`).
//
// A slot mounts one catalog_view.Owner and Handle that live inside the heap allocated Slot,
// so their addresses are stable. All pdf_embed calls on a catalog slot are forwarded to the
// real catalog_view procedures. The child reports absolute pages, hardcodes embed_id nil and
// takes source_rev from its own source. The adapter rewrites both on every emitted selection
// and leaves ownership with the caller.
//
// Pointer samples and the pane share one coordinate space: the host space of the slot
// rectangle. The pane is the slot, the host clip is the target clip, so scrolling stays
// anchored to the slot while a clip hides part of it. A wheel carries no position in this
// API and is delivered at the centre of the visible pane.

import "base:runtime"
import cv "../catalog_view"
import eh "../element_host"
import page "../page"
import pcat "../page_catalog"
import rd "../pdf_reader"

// Key is the keyboard key set of the catalog child.
Key :: cv.Key

// Largest logical or pixel edge accepted for a catalog viewport target.
CATALOG_MAX_EDGE :: f64(1 << 24)

@(private)
catalog_error :: proc(err: cv.Error) -> Error {
	#partial switch err {
	case .None:
		return .None
	case .Allocation:
		return .Out_Of_Memory
	case .Overflow:
		return .Overflow
	case .Stale:
		return .Stale
	case .Bad_Input, .Capacity:
		return .Invalid
	case .Geometry:
		return .No_Layout
	}
	return .Backend
}

// catalog_mount creates the child over the leased source for the absolute range [lo, hi).
// On failure nothing stays open.
@(private)
catalog_mount :: proc(s: ^Slot, reg: ^rd.Registry, source_allocator: runtime.Allocator) -> eh.Error {
	h, err := cv.init(&s.catalog_owner, reg, s.child_source, cv.DEFAULT_LIMITS, source_allocator)
	if err != .None {
		if err == .Allocation {
			return .Out_Of_Memory
		}
		return .Backend
	}
	if cv.set_range(h, pcat.Page_Range{s.lo, s.hi}) != .None {
		cv.close(h)
		return .Backend
	}
	// The child starts hidden and unlaid out. Mirror the slot state.
	if cv.set_visible(h, true) != .None {
		cv.close(h)
		return .Backend
	}
	s.catalog = h
	s.has_catalog = true
	return .None
}

// catalog_release closes the child exactly once and drops every capture identity.
@(private)
catalog_release :: proc(s: ^Slot) {
	if s.has_catalog {
		cv.close(s.catalog)
		s.has_catalog = false
		s.catalog = {}
		s.catalog_cap = {}
	}
}

@(private)
catalog_mode :: proc(tool: rd.Tool) -> pcat.Mode {
	if tool == .Browse {
		return .Browse
	}
	return .Select
}

// catalog_ready tells whether a visible slot has a positive viewport.
@(private)
catalog_ready :: proc(s: ^Slot) -> bool {
	return s.has_catalog && effective(s) && s.has_layout && rect_has_area(s.content)
}

// catalog_sync_visible mirrors the effective visibility. A failure fails closed through
// vis_failed, which makes the slot ineffective until a later transition succeeds.
@(private)
catalog_sync_visible :: proc(s: ^Slot) {
	want := s.host_visible && s.slot_visible
	s.vis_failed = cv.set_visible(s.catalog, want) != .None
	if want && !s.vis_failed && s.pending_target && catalog_ready(s) {
		apply_target(s)
	}
}

@(private)
catalog_cancel :: proc(s: ^Slot) {
	s.catalog_cap = {}
	cv.cancel(s.catalog)
}

@(private)
catalog_set_tool :: proc(s: ^Slot, tool: rd.Tool) -> Error {
	return .Backend if cv.set_mode(s.catalog, catalog_mode(tool)) != .None else .None
}

@(private)
catalog_highlights :: proc(s: ^Slot, hs: []page.Page_Highlight) -> Error {
	return catalog_error(cv.set_highlights(s.catalog, hs))
}

// Host_Target is the caller's target frame for a catalog slot: logical size, pixel size and
// inherited clip, all in the same space as the slot rectangle.
Host_Target :: struct {
	logical: [2]f64,
	pixels:  [2]int,
	clip:    Rect,
}

@(private)
host_target_valid :: proc(t: Host_Target) -> bool {
	for v in t.logical {
		if !(v > 0) || v - v != 0 || v > CATALOG_MAX_EDGE {
			return false
		}
	}
	for v in t.pixels {
		if v <= 0 || v > int(CATALOG_MAX_EDGE) {
			return false
		}
	}
	return rect_finite(t.clip)
}

// catalog_layout sets the pane to the slot and the target clip to the host clip. The scale
// is the device pixel ratio of the target.
@(private)
catalog_layout :: proc(s: ^Slot, slot, clip: Rect, scale: f64, host: Maybe(Host_Target) = nil) -> Error {
	target: rd.Frame_Params
	if ht, has := host.?; has {
		// The caller's host target frame: the pane stays the slot rectangle while the
		// reader frame matches the real target for any slot placement and drawable ratio.
		if !host_target_valid(ht) {
			return .Invalid
		}
		target = rd.Frame_Params {
			logical = ht.logical,
			pixels = ht.pixels,
			clip = {f64(ht.clip.x), f64(ht.clip.y), f64(max(ht.clip.w, 0)), f64(max(ht.clip.h, 0))},
		}
	} else {
		if !(scale > 0) || scale > CATALOG_MAX_EDGE {
			return .Invalid
		}
		lx := max(f64(slot.x) + f64(slot.w), 1)
		ly := max(f64(slot.y) + f64(slot.h), 1)
		if lx > CATALOG_MAX_EDGE || ly > CATALOG_MAX_EDGE || lx * scale > CATALOG_MAX_EDGE || ly * scale > CATALOG_MAX_EDGE {
			return .Invalid
		}
		px := max(int(lx * scale + 0.999999), 1)
		py := max(int(ly * scale + 0.999999), 1)
		target = rd.Frame_Params {
			logical = {lx, ly},
			pixels = {px, py},
			clip = {f64(clip.x), f64(clip.y), f64(max(clip.w, 0)), f64(max(clip.h, 0))},
		}
	}
	pane := cv.Bounds{f64(slot.x), f64(slot.y), f64(slot.w), f64(slot.h)}
	if err := cv.set_viewport(s.catalog, pane, target); err != .None {
		return catalog_error(err)
	}
	return .None
}

// catalog_apply_target drives key navigation until the focus is the chosen absolute page.
// Left and Right move by one page, so every step must change the focus by one.
@(private)
catalog_apply_target :: proc(s: ^Slot) -> Error {
	st, serr := cv.snapshot(s.catalog)
	if serr != .None {
		return catalog_error(serr)
	}
	if !st.has_focus {
		return .No_Layout
	}
	for st.focus != s.target_page {
		key: cv.Key = .Right if st.focus < s.target_page else .Left
		res := cv.key(s.catalog, key, true)
		if res.err != .None {
			return catalog_error(res.err)
		}
		if !res.consumed {
			return .No_Layout
		}
		prev := st.focus
		st, serr = cv.snapshot(s.catalog)
		if serr != .None {
			return catalog_error(serr)
		}
		if !st.has_focus || st.focus == prev {
			return .No_Layout
		}
	}
	return .None
}

@(private)
catalog_page :: proc(s: ^Slot) -> u32 {
	st, err := cv.snapshot(s.catalog)
	if err != .None || !st.has_focus {
		return s.target_page
	}
	return st.focus
}

@(private)
catalog_can_scroll :: proc(s: ^Slot, dir: rd.Scroll_Dir) -> bool {
	can, err := cv.can_scroll(s.catalog, dir)
	return err == .None && can
}

@(private)
catalog_scroll :: proc(s: ^Slot, delta_y: f32, unit: rd.Scroll_Unit) -> Input {
	pos := pcat.Point{f64(s.content.x) + f64(s.content.w) / 2, f64(s.content.y) + f64(s.content.h) / 2}
	return from_catalog(s, cv.wheel(s.catalog, pos, f64(delta_y), unit, true))
}

// from_catalog converts a child result. A finished lasso is extracted here and carries the
// slot identity. An activation is forwarded as an absolute page.
@(private)
from_catalog :: proc(s: ^Slot, res: cv.Result) -> (out: Input) {
	out.consumed = res.consumed
	out.dirty = res.invalidate
	out.focus = res.request_focus
	if res.err != .None {
		out.err = catalog_error(res.err)
		if out.err == .Stale {
			out.err = .Backend
		}
	}
	if res.release_capture {
		s.cap_active = false
		s.catalog_cap = {}
	}
	#partial switch res.event.kind {
	case .Page_Activated:
		out.activated = res.event.page
	case .Lasso_Done:
		sel: page.Selection_Extracted
		ok: bool
		err: Error
		cverr: cv.Error
		if s.crop_adapter != nil {
			// The child recorded crop space points. Extract from the original source.
			sel, ok, err = crop_catalog_selection(s, res.event.points, res.event.page)
		} else {
			sel, ok, cverr = cv.extract(s.catalog, res.event, s.allocator)
			err = catalog_error(cverr)
		}
		if err != .None {
			out.err = err
			if out.err == .Stale {
				out.err = .Backend
			}
		} else if ok {
			sel.embed_id = s.element_id
			sel.source_rev = s.source_id
			out.selection = sel
		}
	}
	return
}

@(private)
catalog_down :: proc(s: ^Slot, x, y: f32) -> (out: Input) {
	res := cv.pointer_down(s.catalog, pcat.Point{f64(x), f64(y)})
	out = from_catalog(s, res)
	if res.capture.serial != 0 {
		s.cap_serial += 1
		s.cap_active = true
		s.catalog_cap = res.capture
		out.capture = Capture{s.uid, s.cap_serial}
	}
	return
}

@(private)
catalog_move :: proc(s: ^Slot, x, y: f32) -> Input {
	return from_catalog(s, cv.pointer_move(s.catalog, s.catalog_cap, pcat.Point{f64(x), f64(y)}))
}

@(private)
catalog_up :: proc(s: ^Slot, x, y: f32) -> Input {
	c := s.catalog_cap
	s.cap_active = false
	s.catalog_cap = {}
	return from_catalog(s, cv.pointer_up(s.catalog, c, pcat.Point{f64(x), f64(y)}))
}

// key forwards a key to a focused catalog book. A reader book and an unfocused, hidden or
// unmapped key bubble with consumed false. A focus change reports the new absolute page.
key :: proc(e: ^Embeds, t: Token, k: Key, focused: bool) -> (out: Input) {
	if err := enter(e); err != .None {
		out.err = err
		return
	}
	defer leave(e)
	s := slot_of(e, t)
	if s == nil {
		out.err = .Stale
		return
	}
	if !s.has_catalog || !effective(s) {
		return
	}
	before := catalog_page(s)
	res := cv.key(s.catalog, k, focused)
	out = from_catalog(s, res)
	if after := catalog_page(s); after != before {
		out.page_changed = after
	}
	return
}
