#+build darwin
package main

// Text geometry for the input method: caret rectangles in screen points and hit testing
// from screen points. Row text and CoreText metrics come from the committed Metal view
// through metalview.shaper_measure / shaper_hit; the rows are the live document lines, so
// nothing is copied. Session byte offsets are segment-local; msync's projection base maps
// them to document bytes.

import "base:intrinsics"
import NS "core:sys/darwin/Foundation"
import "../document"
import "../editor"
import "../editor_scene"
import "../heightmap"
import "../metalview"
import ime "../../vendor/gekko/ime"
import ui "../../vendor/gekko/ui"
import window "../../vendor/gekko/window"
import msync "sync"

CARET_RECT_WIDTH :: f32(1)

committed_shaper :: proc(h: ^Host) -> editor_scene.Shaper {
	return editor_scene.Shaper{user = &h.view.ctx, hit = metalview.shaper_hit, measure = metalview.shaper_measure}
}

prepare_params :: proc(m: window.Metrics) -> metalview.Prepare_Params {
	r := ui.Rect{0, 0, f32(m.width), f32(m.height)}
	return metalview.Prepare_Params{logical = {m.width, m.height}, pixels = {m.pixel_w, m.pixel_h}, viewport = r, bounds = r}
}

// Makes the committed geometry current for the last published metrics.
ensure_ready :: proc(h: ^Host) -> bool {
	if !h.have_metrics || .View not_in h.up || !window.metrics_valid(h.metrics) {
		return false
	}
	p := prepare_params(h.metrics)
	if h.view.committed && metalview.geometry_fresh(&h.view, p) {
		return true
	}
	err := metalview.prepare(&h.view, p)
	return err == .None && h.view.committed
}

// View-local (top-left origin) position of a document byte: x of the caret, row top and
// row height. False when the row is not resident in the committed table.
point_of_offset :: proc(h: ^Host, off: uint) -> (x, top, height: f32, ok: bool) {
	doc := editor.engine_doc(&h.eng)
	row := document.document_line_at_offset(doc, off)
	r := document.document_line_range(doc, row)
	src := document.document_line_text(doc, row)
	local := min(off, r.to) - r.from
	mx, mok := metalview.shaper_measure(&h.view.ctx, row, src, local)
	if !mok {
		return 0, 0, 0, false
	}
	c := metalview.committed_content(&h.view)
	t, hh := metalview.row_band(editor.engine_heightmap(&h.eng), c.top, editor.engine_scroll_top(&h.eng), row)
	if !ui.finite(t) || !ui.finite(hh) {
		return 0, 0, 0, false
	}
	return c.left + mx, t, hh, true
}

// View-local top-left rectangle to screen points (bottom-left screen origin).
screen_rect :: proc(h: ^Host, x, top, w, hgt: f64) -> (r: ime.Rect, ok: bool) {
	if h.native.view == nil || h.native.window == nil {
		return {}, false
	}
	b := intrinsics.objc_send(NS.Rect, (^NS.Object)(h.native.view), "bounds")
	// Top-left rectangle -> unflipped view coordinates; the rect's bottom edge is y + height.
	u, v, cok := window.from_top_left(x, top + hgt, f64(b.origin.x), f64(b.origin.y), h.metrics.width, h.metrics.height)
	if !cok {
		return {}, false
	}
	local := NS.Rect{origin = {u, v}, size = {w, hgt}}
	win_r := intrinsics.objc_send(NS.Rect, (^NS.Object)(h.native.view), "convertRect:toView:", local, (^NS.Object)(nil))
	scr := intrinsics.objc_send(NS.Rect, (^NS.Object)(h.native.window), "convertRectToScreen:", win_r)
	return ime.Rect{f64(scr.origin.x), f64(scr.origin.y), f64(scr.size.width), f64(scr.size.height)}, true
}

host_caret_hook :: proc(user: rawptr, v: ime.View, lo, hi: int) -> (rect: ime.Rect, actual_hi: int, ok: bool) {
	s := (^msync.Sync)(user)
	h := (^Host)(s.owner)
	if h == nil || s.proj.joined || !ensure_ready(h) {
		return {}, lo, false
	}
	base := s.proj.base
	if lo < 0 || hi < lo || hi > s.proj.length || base < 0 {
		return {}, lo, false
	}
	doc := editor.engine_doc(&h.eng)
	d_lo := uint(base + lo)
	row := document.document_line_at_offset(doc, d_lo)
	rr := document.document_line_range(doc, row)
	ahi := min(hi, int(rr.to) - base)
	if ahi < lo || (hi > lo && ahi == lo) {
		return {}, lo, false
	}
	x0, top, hh, ok0 := point_of_offset(h, d_lo)
	if !ok0 {
		return {}, lo, false
	}
	x1 := x0
	if ahi > lo {
		px, _, _, ok1 := point_of_offset(h, uint(base + ahi))
		if !ok1 {
			return {}, lo, false
		}
		x1 = px
	}
	// An empty request still gets a narrow caret rectangle.
	r, rok := screen_rect(h, f64(x0), f64(top), f64(max(x1 - x0, CARET_RECT_WIDTH)), f64(hh))
	if !rok {
		return {}, lo, false
	}
	return r, ahi, true
}

host_hit_hook :: proc(user: rawptr, v: ime.View, p: ime.Point) -> (offset: int, ok: bool) {
	s := (^msync.Sync)(user)
	h := (^Host)(s.owner)
	if h == nil || s.proj.joined || !ensure_ready(h) || h.native.view == nil || h.native.window == nil {
		return 0, false
	}
	pt := NS.Rect{origin = {p.x, p.y}, size = {0, 0}}
	win_r := intrinsics.objc_send(NS.Rect, (^NS.Object)(h.native.window), "convertRectFromScreen:", pt)
	vp := intrinsics.objc_send(NS.Point, (^NS.Object)(h.native.view), "convertPoint:fromView:", win_r.origin, (^NS.Object)(nil))
	b := intrinsics.objc_send(NS.Rect, (^NS.Object)(h.native.view), "bounds")
	tx, ty, tok := window.to_top_left(f64(vp.x), f64(vp.y), f64(b.origin.x), f64(b.origin.y), h.metrics.width, h.metrics.height)
	if !tok {
		return 0, false
	}
	fx, xok := window.narrow(tx)
	fy, yok := window.narrow(ty)
	if !xok || !yok {
		return 0, false
	}
	c := metalview.committed_content(&h.view)
	scroll := editor.engine_scroll_top(&h.eng)
	// Outside the text content area: gutter, margins and beyond are not hits.
	if fx < c.left || fx > c.left + c.width || fy < c.top || fy > c.top + c.height {
		return 0, false
	}
	hm := editor.engine_heightmap(&h.eng)
	row, _ := heightmap.line_at_height(hm, (fy - c.top) + scroll)
	// The point must lie inside the matched row's band.
	band_top, band_h := metalview.row_band(hm, c.top, scroll, row)
	if !ui.finite(band_top) || !ui.finite(band_h) || fy < band_top || fy >= band_top + band_h {
		return 0, false
	}
	doc := editor.engine_doc(&h.eng)
	rr := document.document_line_range(doc, row)
	src := document.document_line_text(doc, row)
	local, hok := metalview.shaper_hit(&h.view.ctx, row, src, fx - c.left)
	if !hok {
		return 0, false
	}
	off := int(rr.from + local) - s.proj.base
	if off < 0 || off > s.proj.length {
		return 0, false
	}
	return off, true
}
