#+build darwin
package document_host_native

// Host-publication-driven prepare with per-line rich_layout plans: each
// logical line is shaped separately (local origin, scroll zero, collapsed
// selection, present font sizes rebased local, Rich then Search marks
// rebased local, block format rebased to line zero, registered markers
// substituted by zero-width spaces), rows are staged through the Host
// ticket protocol, measured with fitted media reserved, and one
// text+media frame is published for the retained stamp.

import "core:math"
import "core:slice"
import "core:unicode/utf8"
import host ".."
import dec "../../decor"
import dv "../../document_view"
import gpu "../../../vendor/gekko/gpu"
import heightmap "../../heightmap"
import lasso "../../lasso"
import rich "../../rich"
import rl "../../rich_layout"
import rp "../../rich_paint"
import t_ "../../typography"

@(private)
fail_published :: proc(s: ^Surface) -> Error {
	s.prepared = false
	s.has_stamp = false
	s.warm_valid = false
	s.layout.valid = false
	plans_clear(&s.layout)
	pub_free(s)
	host.invalidate(s.host)
	return .Layout
}

// snapped_media_top quantizes a slot's panel-space top once at
// ceil(slot.y - scroll). Reserved heights are integral, so the raw rect,
// the clipped rect, DV geometry and hit search all derive from this one
// base instead of independently rounding fractional edges.
@(private)
snapped_media_top :: proc(slot_y, scroll: f64) -> (i32, bool) {
	t := math.ceil(slot_y - scroll)
	if t < f64(min(i32)) || t > f64(max(i32)) {
		return 0, false
	}
	return i32(t), true
}

// media_geo derives the DV box plus rich_paint raw/clip pair for one slot
// from its snapped base. False when the slot has no positive snapped
// intersection with the pane (or the arithmetic is unrepresentable).
@(private)
media_geo :: proc(slot: host.Media_Slot, scroll: f64, width, height: i32) -> (box: lasso.Box, raw: rl.Media, clip: rl.Media, ok: bool) {
	top, tok := snapped_media_top(slot.y, scroll)
	if !tok || !(slot.w > 0) || !(slot.h > 0) || slot.h != math.floor(slot.h) ||
	   top < min(i32) || f64(top)+slot.h > f64(max(i32)) || slot.w > f64(max(i32)) {
		return {}, {}, {}, false
	}
	bottom := top + i32(slot.h)
	cw := min(i32(slot.w), width)
	ct := max(top, 0)
	cb := min(bottom, height)
	if cw <= 0 || cb <= ct {
		return {}, {}, {}, false
	}
	box = {0, ct, cw, cb}
	raw = rl.Media{id = slot.id, rect = {0, top, i32(slot.w), i32(slot.h)}}
	clip = rl.Media{id = slot.id, rect = {box.x0, box.y0, box.x1 - box.x0, box.y1 - box.y0}}
	return box, raw, clip, true
}

// visible_line_window binary-searches the retained per-line tops for the
// lines whose text band [tops[i], tops[i]+heights[i]) intersects
// [scroll, scroll+height) in document space. No O(N) band slice is
// built on warm or encode paths.
@(private)
visible_line_window :: proc(s: ^Surface, scroll: f64, height: f64) -> (int, int) {
	n := len(s.layout.tops)
	if n == 0 || len(s.layout.heights) < n {
		return 0, 0
	}
	bottom := scroll + height
	// First line whose bottom exceeds the clip top.
	lo, hi := 0, n
	for lo < hi {
		mid := lo + (hi - lo) / 2
		b := s.layout.tops[mid] + s.layout.heights[mid]
		if b > scroll {
			hi = mid
		} else {
			lo = mid + 1
		}
	}
	vf := lo
	// First line whose top is at or below the clip bottom.
	lo, hi = vf, n
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if s.layout.tops[mid] < bottom {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return vf, lo
}

// media_reserved computes fitted reserved heights per logical line from the
// cloned rich elements, in document order. Scratch uses the temp allocator.
@(private)
media_reserved :: proc(s: ^Surface, line_count: uint) -> ([]f64, bool) {
	reserved, merr := make([]f64, int(line_count), context.temp_allocator)
	if merr != nil {return nil,false}
	elements := host.media_anchors(s.host)
	if len(elements) == 0 {return reserved,true}
	avail_f := math.floor(f64(s.width))
	if avail_f < 1 || avail_f > f64(max(i32)) {return nil,false}
	for el in elements {
		lo, hi := uint(0), line_count
		line: uint
		found := false
		for lo < hi {
			mid := lo + (hi - lo) / 2
			ln, lok := host.line(s.host, mid)
			if !lok {
				break
			}
			if el.from < ln.range.from {
				hi = mid
			} else if el.to > ln.range.to {
				lo = mid + 1
			} else {
				line, found = mid, true
				break
			}
		}
		if !found {
			return nil, false
		}
		nw := math.floor(f64(el.width))
		nh := math.floor(f64(el.height))
		if nw < 1 || nh < 1 || nw > f64(max(i32)) || nh > f64(max(i32)) {
			return nil, false
		}
		_, fh, fok := host.fit_slot(i64(nw), i64(nh), i64(avail_f), s.fit)
		if !fok {
			return nil, false
		}
		reserved[line] += f64(fh)
	}
	return reserved, true
}

// append_split_run emits one dv.Run for a sub-range outside every marker,
// taking its x extent from shaped IME glyphs of the row (falling back to
// bracketing position stops for glyph-less whitespace).
@(private)
append_split_run :: proc(
	runs: ^[dynamic]dv.Run, row: rl.Row, base: uint, ry0: i32, rh: i32, box: lasso.Box, from_b, to_b: uint,
) -> bool {
	ux0, ux1 := 0.0, 0.0
	found := false
	for g in row.ime.glyphs {
		gf := base + g.bytes.from
		gt := base + g.bytes.to
		if gf < to_b && from_b < gt {
			if !found || f64(g.x0) < ux0 {
				ux0 = f64(g.x0)
			}
			if !found || f64(g.x1) > ux1 {
				ux1 = f64(g.x1)
			}
			found = true
		}
	}
	if !found {
		for p in row.positions {
			if base + p.offset <= from_b {
				ux0 = f64(p.x)
				found = true
			}
			if base + p.offset <= to_b {
				ux1 = f64(p.x)
			}
		}
		if !found {
			return true
		}
	}
	rb := host.Box{i64(i32(math.floor(ux0))), i64(ry0), i64(i32(math.ceil(ux1))), i64(ry0 + rh)}
	want := host.Box{i64(box.x0), i64(box.y0), i64(box.x1), i64(box.y1)}
	inter, iok := host.visible_intersection(rb, want)
	if !iok {
		return true
	}
	clipped := lasso.Box{i32(inter.x0), i32(inter.y0), i32(inter.x1), i32(inter.y1)}
	_, err := append(runs, dv.Run{from = from_b, to = to_b, box = clipped})
	return err == nil
}

// sorted_elements copies cloned elements in document order (temp scratch).
@(private)
sorted_elements :: proc(s: ^Surface) -> []rich.Rich_Element {
	elements, ok := host.rich_elements(s.host)
	if !ok || len(elements) == 0 {
		return nil
	}
	sorted := make([]rich.Rich_Element, len(elements), context.temp_allocator)
	copy(sorted, elements)
	slice.sort_by(sorted, proc(a, b: rich.Rich_Element) -> bool {
		if a.pos != b.pos {
			return a.pos < b.pos
		}
		return a.id < b.id
	})
	return sorted
}

// els_free releases the cached sorted-elements slice owned by the Surface.
@(private)
els_free :: proc(s: ^Surface) {
	if s.els_cache != nil {
		delete(s.els_cache, context.allocator)
		s.els_cache = nil
	}
	s.els_valid = false
}

// sorted_elements_cached returns the elements in document order, sorted once
// per (source epoch, DV version) and reused afterwards. The warm path must
// not copy/sort every element on each scroll or selection republish; the
// cache key changes exactly when the Host's cloned rich store can change
// (bind advances the epoch, a committed refresh advances the DV version).
@(private)
sorted_elements_cached :: proc(s: ^Surface) -> []rich.Rich_Element {
	snap, sok := host.snapshot(s.host)
	if sok && s.els_valid && s.els_epoch == snap.source_epoch && s.els_version == snap.version {
		return s.els_cache
	}
	els_free(s)
	fresh := sorted_elements(s)
	if len(fresh) == 0 {
		if sok {
			s.els_epoch, s.els_version, s.els_valid = snap.source_epoch, snap.version, true
		}
		return nil
	}
	owned, e := make([]rich.Rich_Element, len(fresh), context.allocator)
	if e != nil {
		return fresh // temp scratch still valid for this prepare
	}
	copy(owned, fresh)
	s.els_cache = owned
	if sok {
		s.els_epoch, s.els_version, s.els_valid = snap.source_epoch, snap.version, true
	}
	return owned
}

// visible_slot_window binary-searches slots (document order, snapped tops
// monotonic as in publication.odin) for the window intersecting the panel
// [0, height) at the given scroll. No O(M) scan over offscreen slots.
@(private)
visible_slot_window :: proc(slots: []host.Media_Slot, scroll: f64, height: f64) -> (int, int) {
	if len(slots) == 0 || !(height > 0) {
		return 0, 0
	}
	lo, hi := 0, len(slots)
	for lo < hi { // first slot whose snapped bottom exceeds the panel top
		mid := lo + (hi - lo) / 2
		t, tok := snapped_media_top(slots[mid].y, scroll)
		if !tok {
			// Unrepresentable top: treat as past the window end.
			hi = mid
			continue
		}
		if f64(t) + slots[mid].h > 0 {
			hi = mid
		} else {
			lo = mid + 1
		}
	}
	vf := lo
	hi = len(slots)
	for lo < hi { // first slot whose snapped top is at or below the panel bottom
		mid := lo + (hi - lo) / 2
		t, tok := snapped_media_top(slots[mid].y, scroll)
		if !tok {
			hi = mid
			continue
		}
		if f64(t) < height {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return vf, max(lo, vf)
}

// marker_first_after returns the index of the first element whose 3-byte
// marker ends after `from`, by binary search on pos. Run splitting starts
// there instead of scanning every earlier element for every run.
@(private)
marker_first_after :: proc(sorted: []rich.Rich_Element, from: uint) -> int {
	lo, hi := 0, len(sorted)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if sorted[mid].pos + 3 > from {
			hi = mid
		} else {
			lo = mid + 1
		}
	}
	return lo
}

// marker_overlaps reports whether any element in the document-sorted slice
// has its 3-byte marker intersecting [gf, gt), by binary search on pos.
@(private)
marker_overlaps :: proc(sorted: []rich.Rich_Element, gf, gt: uint) -> bool {
	lo := marker_first_after(sorted, gf)
	for i := lo; i < len(sorted) && sorted[i].pos < gt; i += 1 {
		if sorted[i].pos < gt && gf < sorted[i].pos + 3 {
			return true
		}
	}
	return false
}

// Width is invalidated across all lines by plans_begin's caller. Keep
// exact owned inputs so padding, omitted style fields and hash collisions
// cannot cause stale layout or paint.
@(private)
Shape_Key :: struct {
	foreground: rl.Color,
	valid: bool,
	display: [dynamic]u8,
	spans: [dynamic]rich.Rich_Span,
	blocks: [dynamic]rich.Block_Entry,
	marks: [dynamic]dec.Mark,
	shifts: [dynamic]rl.Baseline_Shift,
	// Table rows only: the pads of the current plan and the natural cell widths.
	lead: f32,
	pads: [dynamic]rl.Row_Pad,
	columns: [dynamic]rl.Column_Box,
	measured: bool,
	widths: [dynamic]f32,
	words: [dynamic]f32,
	gap: f32,
	indent: f32, // text before the first cell, such as quote markers
	plain: bool, // the row can take pads: one visual row without right-to-left runs
}

@(private)
shape_matches :: proc(k: ^Shape_Key, display: []u8, spans: []rich.Rich_Span, blocks: []rich.Block_Entry, marks: []dec.Mark, shifts: []rl.Baseline_Shift = nil) -> bool {
	return k.valid && shape_inputs_equal(k, display, spans, blocks, marks, shifts)
}

@(private)
shape_inputs_equal :: proc(k: ^Shape_Key, display: []u8, spans: []rich.Rich_Span, blocks: []rich.Block_Entry, marks: []dec.Mark, shifts: []rl.Baseline_Shift) -> bool {
	return slice.equal(k.shifts[:], shifts) && slice.equal(k.display[:], display) && slice.equal(k.spans[:], spans) &&
	       slice.equal(k.blocks[:], blocks) && slice.equal(k.marks[:], marks)
}

@(private)
shape_store :: proc(k: ^Shape_Key, display: []u8, spans: []rich.Rich_Span, blocks: []rich.Block_Entry, marks: []dec.Mark, shifts: []rl.Baseline_Shift = nil) {
	same := shape_inputs_equal(k, display, spans, blocks, marks, shifts)
	clear(&k.display)
	clear(&k.spans)
	clear(&k.blocks)
	clear(&k.marks)
	append(&k.display, ..display)
	append(&k.spans, ..spans)
	append(&k.blocks, ..blocks)
	append(&k.marks, ..marks)
	clear(&k.shifts)
	append(&k.shifts, ..shifts)
	k.lead = 0
	clear(&k.pads)
	clear(&k.columns)
	if !same {
		k.measured = false
		clear(&k.widths)
		clear(&k.words)
	}
	k.valid = len(k.shifts) == len(shifts) && len(k.display) == len(display) && len(k.spans) == len(spans) &&
	          len(k.blocks) == len(blocks) && len(k.marks) == len(marks)
	if !k.valid {k.measured = false}
}

@(private)
Sel_Span :: struct {
	x0, x1: f64,
}

// Selection backgrounds for one shaped line: the plan backgrounds plus a
// selection-color rect per row segment intersecting the directed selection
// (glyph extents, markers excluded). Painted last, like rich_layout does.
@(private)
line_selection_backgrounds :: proc(s: ^Surface, li: int, base: uint, sel_lo, sel_hi: uint, elements: []rich.Rich_Element) -> ([dynamic]rl.Background, bool) {
	plan_view := rl.view(&s.layout.plans[li])
	out, alloc_err := make([dynamic]rl.Background, 0, rl.background_count(plan_view) + len(plan_view.rows), context.allocator)
	if alloc_err != nil {return nil, false}
	complete := false
	defer {if !complete {delete(out)}}
	for index in 0 ..< rl.background_count(plan_view) {
		if _, err := append(&out, rl.background(plan_view, index)); err != nil {return nil, false}
	}
	if sel_lo >= sel_hi {
		complete = true
		return out, true
	}
	for row, index in plan_view.rows {
		rf := base + row.visual.bytes.from
		rt := base + row.visual.bytes.to
		seg_lo := max(sel_lo, rf)
		seg_hi := min(sel_hi, rt)
		if seg_lo >= seg_hi {
			continue
		}
		// Merge only touching/overlapping visual intervals: a mixed
		// bidi row can hold disjoint selected pieces, and one spanning
		// rect would paint the unselected glyphs between them.
		spans, span_err := make([dynamic]Sel_Span, 0, len(row.ime.glyphs), context.temp_allocator)
		if span_err != nil {return nil, false}
		for g in row.ime.glyphs {
			gf := base + g.bytes.from
			gt := base + g.bytes.to
			if gf >= seg_hi || seg_lo >= gt {
				continue
			}
			if marker_overlaps(elements, gf, gt) {
				continue
			}
			if _, err := append(&spans, Sel_Span{f64(g.x0), f64(g.x1)}); err != nil {return nil, false}
		}
		if len(spans) == 0 {
			// Glyphless whitespace (spaces/tabs shape no IME glyphs): use the
			// bracketing position stops. Positions are ordered by visual x,
			// so consecutive stops are screen neighbours in any direction;
			// emit the positive interval between a neighbouring pair whose
			// logical byte interval overlaps the segment. Isolated {x, x}
			// points would never merge and flush would drop them all.
			seg_from := seg_lo - base
			seg_to := seg_hi - base
			for pi in 1 ..< len(row.positions) {
				a := row.positions[pi - 1]
				b := row.positions[pi]
				lo_off := min(a.offset, b.offset)
				hi_off := max(a.offset, b.offset)
				if lo_off < seg_to && seg_from < hi_off {
					lo_x := min(f64(a.x), f64(b.x))
					hi_x := max(f64(a.x), f64(b.x))
					if hi_x > lo_x {
						if _, err := append(&spans, Sel_Span{lo_x, hi_x}); err != nil {return nil, false}
					}
				}
			}
		}
		if row.column[1] > row.column[0] {
			for &span in spans {
				span.x0 = max(span.x0, f64(row.column[0]))
				span.x1 = min(span.x1, f64(row.column[1]))
			}
		}
		if len(spans) == 0 {
			continue
		}
		slice.sort_by(spans[:], proc(a, b: Sel_Span) -> bool { return a.x0 < b.x0 })
		mx0, mx1 := spans[0].x0, spans[0].x1
		flush :: proc(out: ^[dynamic]rl.Background, top, height: f32, x0, x1: f64, color: rl.Color) -> bool {
			if x1 > x0 {
				_, err := append(out, rl.Background{rect = {f32(x0), top, f32(x1 - x0), height}, color = color})
				return err == nil
			}
			return true
		}
		for sp in spans[1:] {
			if sp.x0 <= mx1 {
				if sp.x1 > mx1 { mx1 = sp.x1 }
			} else {
				if !flush(&out, rl.row_top(plan_view, index), row.height, mx0, mx1, surface_ink(s).selection) {return nil, false}
				mx0, mx1 = sp.x0, sp.x1
			}
		}
		if !flush(&out, rl.row_top(plan_view, index), row.height, mx0, mx1, surface_ink(s).selection) {return nil, false}
	}
	complete = true
	return out, true
}

// surface_prepare_warm republishes after a scroll-only or selection-only
// change: retained per-line shapes and the Host's active measured index are
// reused, no line is compared/shaped/staged/measured, and only the visible
// window's rows, selection backgrounds and media are projected.
// handled=false means the caller must take the cold path. A retired Host
// index (search/invalidate/invalidate_rows bumped row_revision and freed
// the layout, so the current row_ticket no longer matches s.layout.ticket
// or media_slots reports none) is NOT a failure: fall back to cold, which
// restages and remeasures from the retained shapes.
@(private)
surface_prepare_warm :: proc(s: ^Surface) -> (stamp: host.Stamp, err: Error, handled: bool) {
	line_count, count_ok := host.line_count(s.host)
	if !count_ok || int(line_count) != len(s.layout.plans) || len(s.layout.tops) != len(s.layout.plans) {
		return {}, .None, false
	}
	ticket_now, ticket_err := host.row_ticket(s.host)
	if ticket_err != .None || ticket_now != s.layout.ticket {
		return {}, .None, false
	}
	slots, slots_ok := host.media_slots(s.host)
	scroll, scroll_ok := host.scroll_top(s.host)
	if !slots_ok || !scroll_ok {
		return {}, .None, false
	}
	scratch := context.temp_allocator
	vf, vl := visible_line_window(s, f64(scroll), f64(s.height))
	snap_sel, _ := host.snapshot(s.host)
	sel_lo := min(snap_sel.selection.anchor, snap_sel.selection.head)
	sel_hi := max(snap_sel.selection.anchor, snap_sel.selection.head)
	sorted_els := sorted_elements_cached(s)
	sf, sl := visible_slot_window(slots, f64(scroll), f64(s.height))
	visible_slots := max(sl - sf, 0)
	geo_rows := make([dynamic]dv.Layout_Row, 0, 16, scratch)
	geo_media := make([dynamic]dv.Media, 0, visible_slots, scratch)
	pub_raw_list := make([dynamic]rl.Media, 0, visible_slots, scratch)
	pub_clip_list := make([dynamic]rl.Media, 0, visible_slots, scratch)
	for li in vf ..< vl {
		ln, lok := host.line(s.host, uint(li))
		if !lok {
			return {}, fail_published(s), true
		}
		if s.layout.sel_bgs[li] != nil {
			delete(s.layout.sel_bgs[li])
			s.layout.sel_bgs[li] = nil
		}
		ok: bool
		s.layout.sel_bgs[li], ok = line_selection_backgrounds(s, li, ln.range.from, sel_lo, sel_hi, sorted_els)
		if !ok {return {}, fail_published(s), true}
		view := rl.view(&s.layout.plans[li])
		if len(view.rows) == 0 {
			return {}, fail_published(s), true
		}
		dy := s.layout.tops[li] - f64(scroll)
		if len(s.layout.cache_keys[li].columns) > 0 {
			row, complete := grid_geometry(view, uint(li), ln.range.from, dy, s.width, s.height)
			if !complete {return {}, fail_published(s), true}
			if _, e := append(&geo_rows, row); e != nil {return {}, fail_published(s), true}
			continue
		}
		for vr, wrap in view.visible {
			full_row := view.rows[wrap]
			top := dy + f64(rl.row_top(view, wrap))
			ct := max(top, 0)
			cb := min(top + f64(full_row.height), f64(s.height))
			if cb <= ct {
				continue
			}
			box := lasso.Box{0, i32(math.floor(ct)), s.width, i32(math.ceil(cb))}
			runs := make([dynamic]dv.Run, 0, 4, scratch)
			for run in vr.runs {
				if run.bytes.from == run.bytes.to {
					continue
				}
				abs_from := ln.range.from + run.bytes.from
				abs_to := ln.range.from + run.bytes.to
				ry0 := i32(math.floor(f64(run.rect.y) + dy))
				seg_from := abs_from
				for el in sorted_els[marker_first_after(sorted_els, seg_from):] {
					if el.pos + 3 <= seg_from {
						continue
					}
					if el.pos >= abs_to {
						break
					}
					if el.pos > seg_from {
						append_split_run(&runs, full_row, ln.range.from, ry0, run.rect.h, box, seg_from, min(el.pos, abs_to))
					}
					if el.pos + 3 > seg_from {
						seg_from = el.pos + 3
					}
					if seg_from >= abs_to {
						break
					}
				}
				if seg_from < abs_to {
					append_split_run(&runs, full_row, ln.range.from, ry0, run.rect.h, box, seg_from, abs_to)
				}
			}
			append(&geo_rows, dv.Layout_Row{line = uint(li), wrap_index = uint(wrap), from = ln.range.from + full_row.visual.bytes.from, to = ln.range.from + full_row.visual.bytes.to, box = box, runs = runs[:]})
		}
	}
	for slot in slots[sf:sl] {
		box, raw_m, clip_m, mok := media_geo(slot, f64(scroll), s.width, s.height)
		if !mok {
			continue
		}
		append(&geo_media, dv.Media{id = slot.id, box = box})
		append(&pub_raw_list, raw_m)
		append(&pub_clip_list, clip_m)
	}
	ticket, terr := host.sample(s.host)
	if terr != .None {
		return {}, fail_published(s), true
	}
	// Stage the owned media lists locally and only swap them into the
	// Surface after publish succeeds, so a Needs_Layout fallback to the
	// cold path (or any other failure) never clobbers the prior lists
	// before the Host has accepted the new pair.
	raw_owned: []rl.Media
	clip_owned: []rl.Media
	if len(pub_raw_list) > 0 {
		ro, e1 := make([]rl.Media, len(pub_raw_list), context.allocator)
		co, e2 := make([]rl.Media, len(pub_clip_list), context.allocator)
		if e1 != nil || e2 != nil {
			delete(ro, context.allocator)
			delete(co, context.allocator)
			return {}, fail_published(s), true
		}
		copy(ro, pub_raw_list[:])
		copy(co, pub_clip_list[:])
		raw_owned, clip_owned = ro, co
	}
	stamp_new, perr := host.publish(s.host, ticket, {viewport = {0, 0, s.width, s.height}, rows = geo_rows[:], media = geo_media[:]})
	if perr == .Needs_Layout {
		// The active index was retired behind our back; the cold path
		// restages and remeasures from the retained shapes.
		delete(raw_owned, context.allocator)
		delete(clip_owned, context.allocator)
		return {}, .None, false
	}
	if perr != .None {
		delete(raw_owned, context.allocator)
		delete(clip_owned, context.allocator)
		return {}, fail_published(s), true
	}
	pub_free(s)
	s.pub_raw, s.pub_clip = raw_owned, clip_owned
	snap, snap_ok := host.snapshot(s.host)
	ticket_now, ticket_err = host.row_ticket(s.host)
	if !snap_ok || ticket_err != .None {
		return {}, fail_published(s), true
	}
	s.layout.ticket = ticket_now
	s.layout.width, s.layout.height, s.layout.scale = s.width, s.height, s.scale
	s.layout.has_metrics = true
	s.layout.host_lifetime = s.host_lifetime
	s.layout.valid = true
	s.stamp = stamp_new
	s.has_stamp = true
	s.prepared_epoch = snap.source_epoch
	s.prepared = true
	s.fast_reuses += 1
	s.warm_epoch = snap.source_epoch
	s.warm_version = snap.version
	s.warm_generation = snap.generation
	s.warm_anchor = snap.selection.anchor
	s.warm_head = snap.selection.head
	s.warm_scroll = scroll
	s.warm_width, s.warm_height, s.warm_scale, s.warm_fit = s.width, s.height, s.scale, s.fit
	s.warm_valid = true
	return stamp_new, .None, true
}

surface_prepare_published :: proc(s: ^Surface) -> (host.Stamp, Error) {
	if s == nil || !s.ready || !s.has_metrics {
		return {}, .Layout
	}
	if s.width < 1 || s.height < 1 {
		return {}, .Bad_Input
	}
	if host.lifetime(s.host) != s.host_lifetime {
		return {}, .Host
	}
	// Warm-frame reuse: nothing that shapes, measures or publishes changed,
	// so the live stamp is returned with zero shaping/provider work.
	if s.prepared && s.has_stamp && s.warm_valid {
		if snap_w, sok := host.snapshot(s.host); sok {
			if scroll_w, wok := host.scroll_top(s.host); wok {
				if snap_w.source_epoch == s.warm_epoch && snap_w.version == s.warm_version &&
				   snap_w.generation == s.warm_generation && snap_w.selection.anchor == s.warm_anchor &&
				   snap_w.selection.head == s.warm_head && scroll_w == s.warm_scroll &&
				   s.width == s.warm_width && s.height == s.warm_height && s.scale == s.warm_scale && s.fit == s.warm_fit {
					if _, fok := host.frame(s.host, s.stamp); fok {
						s.warm_reuses += 1
						return s.stamp, .None
					}
				}
			}
		}
	}
	// Scroll/selection-only change with retained shapes: republish the
	// visible window from the active measured index without shaping,
	// staging or measuring any line. Scale must also match: a scale-only
	// resize retires the Host pair via configure in surface_resize and
	// takes the cold path below, which reuses the retained logical plans
	// by exact shape key (no reshaping) while restaging the index. The
	// row_ticket must still be the one the retained index was published
	// under; search/invalidate/invalidate_rows bump it and force cold.
	if s.warm_valid && s.layout.valid && len(s.layout.plans) > 0 &&
	   s.width == s.warm_width && s.height == s.warm_height && s.scale == s.warm_scale && s.fit == s.warm_fit {
		if snap_f, sok := host.snapshot(s.host); sok &&
		   snap_f.source_epoch == s.warm_epoch && snap_f.version == s.warm_version {
			if ticket_f, terr := host.row_ticket(s.host); terr == .None && ticket_f == s.layout.ticket {
				if stamp_f, ferr, handled := surface_prepare_warm(s); handled {
					return stamp_f, ferr
				}
			}
		}
	}
	if e := host.configure(s.host, {width = f32(s.width), height = f32(s.height), scale = s.scale, fit = s.fit}); e != .None {
		return {}, .Host
	}
	body, body_ok := host.text(s.host)
	line_count, count_ok := host.line_count(s.host)
	if !body_ok || !count_ok {
		return {}, fail_published(s)
	}
	reserved, reserved_ok := media_reserved(s, line_count)
	if !reserved_ok {
		return {}, fail_published(s)
	}
	if !plans_begin(&s.layout, int(line_count)) {
		return {}, fail_published(s)
	}
	if s.layout.cache_width != s.width {
		for i in 0 ..< len(s.layout.cache_keys) {
			s.layout.cache_keys[i].valid = false
		}
		s.layout.cache_width = s.width
	}
	rebuilt_lines: u64
	markup := surface_markup(s)
	scratch := context.temp_allocator
	elements, _ := host.rich_elements(s.host)
	spans_all, _ := host.rich_spans(s.host)
	blocks_all, _ := host.rich_blocks(s.host)
	marks_rich := make([dynamic]dec.Mark, 0, scratch)
	if n, mok := host.mark_count(s.host, .Rich); mok {
		for i in 0 ..< n {
			if m, ok := host.mark_at(s.host, .Rich, i); ok {
				append(&marks_rich, m)
			}
		}
	}
	marks_search := make([dynamic]dec.Mark, 0, scratch)
	if n, mok := host.mark_count(s.host, .Search); mok {
		for i in 0 ..< n {
			if m, ok := host.mark_at(s.host, .Search, i); ok {
				append(&marks_search, m)
			}
		}
	}
	palette := dec.Palette{selection = rl.DEFAULT_SELECTION}
	font, status := t_.named_font("Helvetica")
	if status != .Ok {
		return {}, fail_published(s)
	}
	line_views := make([]rl.View, int(line_count), scratch)
	line_froms := make([]uint, int(line_count), scratch)
	for li in 0 ..< int(line_count) {
		ln, lok := host.line(s.host, uint(li))
		if !lok {
			return {}, fail_published(s)
		}
		line_froms[li] = ln.range.from
		raw_line := body[ln.range.from:ln.range.to]
		display := make([]u8, len(raw_line), scratch)
		copy(display, raw_line)
		for el in elements {
			if el.pos >= ln.range.from && el.pos + 3 <= ln.range.to {
				at := el.pos - ln.range.from
				display[at] = 0xE2
				display[at + 1] = 0x80
				display[at + 2] = 0x8B
			}
		}
		local_spans := make([dynamic]rich.Rich_Span, 0, scratch)
		for span in spans_all {
			if !span.font_size.present {
				continue
			}
			lo := max(span.from, ln.range.from)
			hi := min(span.to, ln.range.to)
			if lo < hi {
				append(&local_spans, rich.Rich_Span{from = lo - ln.range.from, to = hi - ln.range.from, font_size = span.font_size})
			}
		}
		local_blocks := make([dynamic]rich.Block_Entry, 0, 1, scratch)
		for b in blocks_all {
			if b.line == uint(li) {
				append(&local_blocks, rich.Block_Entry{line = 0, layout = b.layout})
				break
			}
		}
		local_marks := make([dynamic]dec.Mark, 0, scratch)
		for marks in ([2][dynamic]dec.Mark{marks_rich, marks_search}) {
			for m in marks {
				lo := max(m.from, ln.range.from)
				hi := min(m.to, ln.range.to)
				if lo < hi {
					append(&local_marks, dec.Mark{from = lo - ln.range.from, to = hi - ln.range.from, style = m.style})
				}
			}
		}
		options := line_options(s, &palette, font, local_marks[:])
		if s.line_foreground != nil {
			options.foreground = s.line_foreground(string(display))
		}
		content := rl.Content {
			text = string(display),
			spans = local_spans[:],
			blocks = local_blocks[:],
		}
		content.shifts = line_shifts(markup, ln.range.from, ln.range.to)
		key := &s.layout.cache_keys[li]
		s.lines_compared += 1
		// Pads outlive the shape inputs only while their view is still lent.
		padded := key.lead != 0 || len(key.pads) > 0 || len(key.columns) > 0
		if key.foreground == options.foreground && (markup != nil || !padded) && shape_matches(key, display, local_spans[:], local_blocks[:], local_marks[:], content.shifts) {
			s.lines_reused += 1
		} else {
			key.valid = false
			if rl.build(&s.layout.plans[li], &s.layout.work, content, options) != .None {
				return {}, fail_published(s)
			}
			key.foreground = options.foreground
			shape_store(key, display, local_spans[:], local_blocks[:], local_marks[:], content.shifts)
			if !key.valid {return {}, fail_published(s)}
			rebuilt_lines += 1
			if s.layout.sel_bgs[li] != nil {
				delete(s.layout.sel_bgs[li])
				s.layout.sel_bgs[li] = nil
			}
		}
		line_views[li] = rl.view(&s.layout.plans[li])
		if len(line_views[li].rows) == 0 {
			return {}, fail_published(s)
		}
	}
	if !align_tables(s, markup, line_views, line_froms, &rebuilt_lines) {
		return {}, fail_published(s)
	}
	total_rows := 0
	for view, li in line_views {
		total_rows += 1 if len(s.layout.cache_keys[li].columns) > 0 else len(view.rows)
	}
	// Per-line backgrounds incl. the current selection (rebuilt every
	// non-warm prepare; plans above are reused on exact shape match).
	sorted_cached := sorted_elements_cached(s)
	{
		snap_sel, _ := host.snapshot(s.host)
		sel_lo := min(snap_sel.selection.anchor, snap_sel.selection.head)
		sel_hi := max(snap_sel.selection.anchor, snap_sel.selection.head)
		for li in 0 ..< int(line_count) {
			if s.layout.sel_bgs[li] != nil {
				delete(s.layout.sel_bgs[li])
			}
			ok: bool
			s.layout.sel_bgs[li], ok = line_selection_backgrounds(s, li, line_froms[li], sel_lo, sel_hi, sorted_cached)
			if !ok {return {}, fail_published(s)}
		}
	}
	// Derive Host rows: wraps contiguous per line, media reserved below the
	// last wrap before the next line starts.
	rows := make([]host.Row, total_rows, scratch)
	row_line := make([]uint, total_rows, scratch)
	row_wrap := make([]uint, total_rows, scratch)
	cursor: f64
	ri := 0
	for li in 0 ..< int(line_count) {
		base := line_froms[li]
		s.layout.tops[li] = cursor
		if len(s.layout.cache_keys[li].columns) > 0 {
			row, ok := make_grid_row(line_views[li], grid_cells_for_line(markup, uint(li)), base, cursor)
			if !ok {return {}, fail_published(s)}
			rows[ri], row_line[ri] = row, uint(li)
			ri += 1
			s.layout.heights[li] = row.h
			cursor += row.h + reserved[li]
			continue
		}
		text_h: f64
		wrap: uint
		for rrow in line_views[li].rows {
			if !(rrow.height > 0) {
				return {}, fail_published(s)
			}
			abs_from := base + rrow.visual.bytes.from
			abs_to := base + rrow.visual.bytes.to
			stops := make([dynamic]host.Stop, 0, len(rrow.positions) + 2, scratch)
			has_start, has_end := false, false
			for p, pi in rrow.positions {
				abs_off := base + p.offset
				append(&stops, host.Stop{byte = abs_off, x = f64(p.x), secondary = p.secondary, ordinal = u32(pi)})
				if abs_off == abs_from {
					has_start = true
				}
				if abs_off == abs_to {
					has_end = true
				}
			}
			if !has_start {
				x0 := f64(rrow.origin_x)
				if len(stops) > 0 {
					x0 = stops[0].x
				}
				append(&stops, host.Stop{byte = abs_from, x = x0, ordinal = u32(len(stops))})
			}
			if !has_end {
				x1 := f64(rrow.origin_x)
				if len(stops) > 0 {
					x1 = stops[len(stops) - 1].x
				}
				append(&stops, host.Stop{byte = abs_to, x = x1, ordinal = u32(len(stops))})
			}
			h := f64(rrow.height)
			rows[ri] = host.Row{y = cursor, h = h, start = abs_from, end = abs_to, stops = stops[:]}
			row_line[ri] = uint(li)
			row_wrap[ri] = wrap
			wrap += 1
			ri += 1
			text_h += h
			cursor += h
		}
		s.layout.heights[li] = text_h
		cursor += reserved[li]
	}
	updates := make([]heightmap.Text_Update, int(line_count), scratch)
	for i in 0 ..< int(line_count) {
		updates[i] = {line = uint(i), height = f32(s.layout.heights[i] + reserved[i])}
	}
	ticket, terr := host.sample(s.host)
	if terr != .None {
		return {}, fail_published(s)
	}
	if e := host.stage_rows(s.host, ticket, rows); e != .None {
		return {}, fail_published(s)
	}
	again, merr := host.measure(s.host, ticket, updates, true)
	if merr != .None {
		return {}, fail_published(s)
	}
	if again {
		ticket, terr = host.sample(s.host)
		if terr != .None {
			return {}, fail_published(s)
		}
		again, merr = host.measure(s.host, ticket, updates, true)
		if merr != .None || again {
			return {}, fail_published(s)
		}
	}
	slots, slots_ok := host.media_slots(s.host)
	scroll, scroll_ok := host.scroll_top(s.host)
	if !slots_ok || !scroll_ok {
		return {}, fail_published(s)
	}
	vf, vl := host.row_window_yh(rows, f64(scroll), f64(scroll) + f64(s.height))
	sorted_els := sorted_cached
	csf, csl := visible_slot_window(slots, f64(scroll), f64(s.height))
	visible_slots := max(csl - csf, 0)
	geo_rows := make([]dv.Layout_Row, vl - vf, scratch)
	geo_media := make([dynamic]dv.Media, 0, visible_slots, scratch)
	pub_raw_list := make([dynamic]rl.Media, 0, visible_slots, scratch)
	pub_clip_list := make([dynamic]rl.Media, 0, visible_slots, scratch)
	for ri2 in vf ..< vl {
		r := rows[ri2]
		li := int(row_line[ri2])
		top := r.y - f64(scroll)
		if len(r.cells) > 0 {
			row, complete := grid_geometry(line_views[li], row_line[ri2], r.start, top, s.width, s.height)
			if !complete {return {}, fail_published(s)}
			geo_rows[ri2 - vf] = row
			continue
		}
		ct := max(top, 0)
		cb := min(top + r.h, f64(s.height))
		box := lasso.Box{0, i32(math.floor(ct)), s.width, i32(math.ceil(cb))}
		runs := make([dynamic]dv.Run, 0, 4, scratch)
		visible := line_views[li].visible
		if int(row_wrap[ri2]) >= len(visible) {
			return {}, fail_published(s)
		}
		vr := visible[row_wrap[ri2]]
		dy := s.layout.tops[li] - f64(scroll)
		full_row := line_views[li].rows[row_wrap[ri2]]
		for run in vr.runs {
			if run.bytes.from == run.bytes.to {
				continue
			}
			abs_from := line_froms[li] + run.bytes.from
			abs_to := line_froms[li] + run.bytes.to
			ry0 := i32(math.floor(f64(run.rect.y) + dy))
			// Split at marker boundaries: emit the parts outside markers
			// with x extents from shaped glyphs (or bracketing stops).
			seg_from := abs_from
			for el in sorted_els[marker_first_after(sorted_els, seg_from):] {
				if el.pos + 3 <= seg_from {
					continue
				}
				if el.pos >= abs_to {
					break
				}
				if el.pos > seg_from {
					append_split_run(&runs, full_row, line_froms[li], ry0, run.rect.h, box, seg_from, min(el.pos, abs_to))
				}
				if el.pos + 3 > seg_from {
					seg_from = el.pos + 3
				}
				if seg_from >= abs_to {
					break
				}
			}
			if seg_from < abs_to {
				append_split_run(&runs, full_row, line_froms[li], ry0, run.rect.h, box, seg_from, abs_to)
			}
		}
		geo_rows[ri2 - vf] = dv.Layout_Row{line = row_line[ri2], wrap_index = row_wrap[ri2], from = r.start, to = r.end, box = box, runs = runs[:]}
	}
	for slot in slots[csf:csl] {
		box, raw_m, clip_m, mok := media_geo(slot, f64(scroll), s.width, s.height)
		if !mok {
			continue
		}
		append(&geo_media, dv.Media{id = slot.id, box = box})
		append(&pub_raw_list, raw_m)
		append(&pub_clip_list, clip_m)
	}
	// Stage owned media lists locally; swap into the Surface only after
	// publish succeeds so a failed publish never clobbers them first.
	cold_raw: []rl.Media
	cold_clip: []rl.Media
	if len(pub_raw_list) > 0 {
		ro, e1 := make([]rl.Media, len(pub_raw_list), context.allocator)
		co, e2 := make([]rl.Media, len(pub_clip_list), context.allocator)
		if e1 != nil || e2 != nil {
			delete(ro, context.allocator)
			delete(co, context.allocator)
			return {}, fail_published(s)
		}
		copy(ro, pub_raw_list[:])
		copy(co, pub_clip_list[:])
		cold_raw, cold_clip = ro, co
	}
	stamp, perr := host.publish(s.host, ticket, {viewport = {0, 0, s.width, s.height}, rows = geo_rows, media = geo_media[:]})
	if perr != .None {
		delete(cold_raw, context.allocator)
		delete(cold_clip, context.allocator)
		return {}, fail_published(s)
	}
	pub_free(s)
	s.pub_raw, s.pub_clip = cold_raw, cold_clip
	snap, snap_ok := host.snapshot(s.host)
	ticket_now, ticket_err := host.row_ticket(s.host)
	if !snap_ok || ticket_err != .None {
		return {}, fail_published(s)
	}
	s.layout.ticket = ticket_now
	s.layout.width, s.layout.height, s.layout.scale = s.width, s.height, s.scale
	s.layout.has_metrics = true
	s.layout.host_lifetime = s.host_lifetime
	s.layout.valid = true
	s.stamp = stamp
	s.has_stamp = true
	s.prepared_epoch = snap.source_epoch
	s.prepared = true
	s.shaped_lines += rebuilt_lines
	s.warm_epoch = snap.source_epoch
	s.warm_version = snap.version
	s.warm_generation = snap.generation
	s.warm_anchor = snap.selection.anchor
	s.warm_head = snap.selection.head
	if sc, sok2 := host.scroll_top(s.host); sok2 {
		s.warm_scroll = sc
	}
	s.warm_width, s.warm_height, s.warm_scale, s.warm_fit = s.width, s.height, s.scale, s.fit
	s.warm_valid = true
	return stamp, .None
}

// surface_published_panels borrows the current measured lines for a synchronous
// compositor. Views refer to the Surface and the temporary allocator. Consume
// them before the next layout, input, resize or destruction. A media panel
// requires the typed provider dispatch used by surface_encode_published.
surface_published_panels :: proc(s: ^Surface, frame := Panel_Frame{}) -> ([]Panel_View, Error) {
	if s == nil || !s.ready || !s.prepared || !s.has_stamp {
		return nil, .Layout
	}
	if _, ok := host.frame(s.host, s.stamp); !ok {
		return nil, .Layout
	}
	scroll, scroll_ok := host.scroll_top(s.host)
	if !scroll_ok {
		return nil, .Layout
	}
	scratch := context.temp_allocator
	// Visible-line window by binary search over document tops, with the
	// pre-encode panel limit and checked i32 viewport narrowing.
	vf, vl := visible_line_window(s, f64(scroll), f64(s.height))
	has_media_panel := len(s.pub_raw) > 0
	panel_count := (vl - vf) + (1 if has_media_panel else 0)
	if panel_count > 4096 + (1 if has_media_panel else 0) || vl - vf > 4096 {
		fail_published(s)
		return nil, .Limit
	}
	panels, alloc_err := make([dynamic]Panel_View, 0, panel_count, scratch)
	if alloc_err != nil {return nil, .Out_Of_Memory}
	for li in vf ..< vl {
		top := s.layout.tops[li]
		l_off := top - f64(scroll)
		view := rl.view(&s.layout.plans[li])
		if li < len(s.layout.sel_bgs) && s.layout.sel_bgs[li] != nil {
			view.backgrounds = s.layout.sel_bgs[li][:]
		}
		y0f := math.floor(-l_off)
		y1f := math.ceil(f64(s.height) - l_off)
		if y0f < f64(min(i32)) || y1f > f64(max(i32)) || y1f <= y0f || y1f - y0f > f64(max(i32)) {
			fail_published(s)
			return nil, .Limit
		}
		y0 := i32(y0f)
		y1 := i32(y1f)
		view.inputs.viewport = {0, y0, s.width, y1 - y0}
		meta := rp.Paint_Meta{swaps = frame.swaps}
		if frame.under.marks != nil {meta.under = frame.under.marks(frame.under.user, li, view)}
		if _, err := append(&panels, Panel_View{view = view, origin = {frame.origin.x, frame.origin.y + l_off}, meta = meta}); err != nil {
			return nil, .Out_Of_Memory
		}
	}
	if has_media_panel {
		media_view := rl.View {
			inputs = rl.Inputs{viewport = {0, 0, s.width, s.height}},
			media = s.pub_clip,
			raw_media = s.pub_raw,
		}
		if _, err := append(&panels, Panel_View{view = media_view, origin = frame.origin}); err != nil {
			return nil, .Out_Of_Memory
		}
	}
	if len(panels) == 0 {
		return nil, .Layout
	}
	return panels[:], .None
}

// surface_encode_published encodes one panel per visible text line (view
// viewport covering the pane translated by -L, origin at L) plus the final
// media-only panel, all through typed provider dispatch.
surface_encode_published :: proc(s: ^Surface, dst: Target, clear: gpu.Clear_Color, candidate: u32 = 0, frame := Panel_Frame{}) -> (u64, Error) {
	if s == nil || !s.ready || !s.attached || !s.prepared || !s.has_stamp {
		return 0, .Layout
	}
	if dst.renderer != s.renderer {
		return 0, .Bad_Input
	}
	frame := frame
	surface_begin_blocks(s)
	panels, perr := surface_published_panels(s, frame)
	if perr != .None {
		return 0, perr
	}
	s.media_ctx.renderer = dst.renderer
	if s.has_ink {frame.caret = rp.Color(s.ink.caret)}
	s.overlay_frame = {origin = frame.origin, clip = frame.clip, has_clip = frame.has_clip}
	seq, err := encode_draw_panels(&s.draw, &s.painter, dst, panels[:], clear, candidate, media_provider(&s.media_ctx), surface_overlay_draw, rawptr(s), surface_overlay_prepare, frame)
	if err != .None {
		if err == .Busy {
			return 0, .Busy
		}
		overlay_release_pins(s)
		if err == .Limit {
			// Overlay working set cannot fit: refuse before encoding
			// and retire the publication (design.md native paint).
			fail_published(s)
			return 0, .Limit
		}
		return 0, .Encode
	}
	s.panels_encoded += u64(len(panels))
	return seq, .None
}

// surface_frame returns the published lasso frame for the current stamp.
surface_frame :: proc(s: ^Surface) -> (lasso.Frame, bool) {
	if s == nil || !s.ready || !s.has_stamp {
		return {}, false
	}
	return host.frame(s.host, s.stamp)
}

// surface_media_at_point tests fitted slots before text. The point is in
// panel-local logical coordinates.
surface_media_at_point :: proc(s: ^Surface, x, y: f64) -> (host.Media_Slot, bool) {
	if s == nil || !s.ready || !s.has_stamp {
		return {}, false
	}
	if _, ok := host.lattice_key(x); !ok {
		return {}, false
	}
	if _, ok := host.lattice_key(y); !ok {
		return {}, false
	}
	if _, ok := host.frame(s.host, s.stamp); !ok {
		return {}, false
	}
	slots, ok := host.media_slots(s.host)
	if !ok {
		return {}, false
	}
	scroll, scroll_ok := host.scroll_top(s.host)
	if !scroll_ok {
		return {}, false
	}
	// Snapped tops are monotonic and slot bands disjoint, so the only
	// candidate is the last slot whose snapped top is at or below y.
	lo, hi := 0, len(slots)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		top, tok := snapped_media_top(slots[mid].y, f64(scroll))
		if tok && f64(top) <= y {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	for i := max(lo - 1, 0); i < len(slots) && i < lo + 1; i += 1 {
		slot := slots[i]
		top, tok := snapped_media_top(slot.y, f64(scroll))
		if !tok {
			continue
		}
		if x >= 0 && x < slot.w && y >= f64(top) && y < f64(top) + slot.h {
			return slot, true
		}
	}
	return {}, false
}

// byte_to_units16 counts UTF-16 units for the scalar prefix ending at byte.
byte_to_units16 :: proc(h: ^host.Host, target: uint) -> u64 {
	body, ok := host.text(h)
	if !ok {
		return 0
	}
	units: u64
	offset: uint
	for offset < target && offset < uint(len(body)) {
		r, size := utf8.decode_rune_in_string(body[offset:])
		if size <= 0 {
			size = 1
		}
		if r < 0x10000 {
			units += 1
		} else {
			units += 2
		}
		offset += uint(size)
	}
	return units
}

// units16_to_byte floors a UTF-16 offset to the greatest scalar boundary at
// or below it and returns that byte plus the actual unit count.
units16_to_byte :: proc(h: ^host.Host, target: u64) -> (uint, u64) {
	body, ok := host.text(h)
	if !ok {
		return 0, 0
	}
	units: u64
	offset: uint
	for offset < uint(len(body)) {
		r, size := utf8.decode_rune_in_string(body[offset:])
		if size <= 0 {
			size = 1
		}
		ru: u64 = 1
		if r >= 0x10000 {
			ru = 2
		}
		if units + ru > target {
			break
		}
		units += ru
		offset += uint(size)
	}
	return offset, units
}

// surface_character_index16 resolves a panel point to a UTF-16 index:
// media slots win and resolve to the nearer marker endpoint.
surface_character_index16 :: proc(s: ^Surface, x, y: f64) -> (u64, bool) {
	if slot, hit := surface_media_at_point(s, x, y); hit {
		if x < slot.w / 2 {
			return byte_to_units16(s.host, slot.marker_from), true
		}
		return byte_to_units16(s.host, slot.marker_to), true
	}
	idx, ok := surface_index_at_point(s, x, y)
	if !ok || idx < 0 {
		return 0, false
	}
	return u64(idx), true
}

// text_bounds_in_rows unions IME glyph extents for [from_b, to_b) in the row
// owning from_b. top_off translates row-local y (per-line) or document y
// (whole-text) into panel coordinates. Caret ranges use the nearest glyph
// edge or the preceding stop.
@(private)
text_bounds_in_rows :: proc(
	s: ^Surface, view: rl.View, base: uint, top_off: f64, from_b, to_b: uint,
) -> (x0, y0, x1, y1: f64, rep_from, rep_to: uint, ok: bool) {
	if len(view.rows) == 0 {
		return 0, 0, 0, 0, 0, 0, false
	}
	index := len(view.rows) - 1
	for r, i in view.rows {
		af := base + r.visual.bytes.from
		at := base + r.visual.bytes.to
		if from_b >= af && from_b < at {
			index = i
			break
		}
		if from_b == af && from_b == at {
			index = i
			break
		}
	}
	row := view.rows[index]
	ry0 := top_off + f64(rl.row_top(view, index))
	ry1 := ry0 + f64(row.height)
	if from_b == to_b {
		caret_x := f64(row.origin_x)
		found := false
		for g in row.ime.glyphs {
			gf := base + g.bytes.from
			gt := base + g.bytes.to
			if gt == from_b {
				caret_x = f64(g.x1)
				found = true
			} else if gf == from_b && !found {
				caret_x = f64(g.x0)
				found = true
			}
		}
		if !found {
			for p in row.positions {
				if base + p.offset <= from_b {
					caret_x = f64(p.x)
					found = true
				}
			}
		}
		cy0 := max(ry0, 0)
		cy1 := min(ry1, f64(s.height))
		if cy1 <= cy0 || caret_x < 0 || caret_x > f64(s.width) {
			return 0, 0, 0, 0, 0, 0, false
		}
		return caret_x, cy0, caret_x, cy1, from_b, from_b, true
	}
	// A multi-glyph request covers the union of its glyphs. Intersect
	// with the row once, independently of visual (including bidi) order.
	rep_from = max(from_b, base + row.visual.bytes.from)
	rep_to = min(to_b, base + row.visual.bytes.to)
	if rep_from >= rep_to {
		return 0, 0, 0, 0, 0, 0, false
	}
	found_any := false
	ux0, ux1 := 0.0, 0.0
	for g in row.ime.glyphs {
		gf := base + g.bytes.from
		gt := base + g.bytes.to
		if gf < to_b && from_b < gt {
			if !found_any || f64(g.x0) < ux0 {
				ux0 = f64(g.x0)
			}
			if !found_any || f64(g.x1) > ux1 {
				ux1 = f64(g.x1)
			}
			found_any = true
		}
	}
	if !found_any {
		// Whitespace without glyphs: bracket with visual stops in the row.
		for p in row.positions {
			if base + p.offset <= from_b {
				ux0 = f64(p.x)
				found_any = true
			}
			if base + p.offset <= to_b {
				ux1 = f64(p.x)
				found_any = true
			}
		}
		if !found_any || ux1 <= ux0 {
			return 0, 0, 0, 0, 0, 0, false
		}
	}
	// Per the bounds contract a range spanning past this row reports the
	// first row's represented subrange only.
	cx0 := max(ux0, 0)
	cx1 := min(ux1, f64(s.width))
	cy0 := max(ry0, 0)
	cy1 := min(ry1, f64(s.height))
	if cx1 <= cx0 || cy1 <= cy0 {
		return 0, 0, 0, 0, 0, 0, false
	}
	return cx0, cy0, cx1, cy1, rep_from, rep_to, true
}

// surface_bounds16 returns the clipped panel rect and actual range for a
// media marker range or a text range on the first represented row.
surface_bounds16 :: proc(s: ^Surface, r: host.Range16) -> (x0, y0, x1, y1: f64, actual: host.Range16, ok: bool) {
	if s == nil || !s.ready || !s.has_stamp {
		return 0, 0, 0, 0, {}, false
	}
	if _, fok := host.frame(s.host, s.stamp); !fok {
		return 0, 0, 0, 0, {}, false
	}
	slots, sok := host.media_slots(s.host)
	scroll, scroll_ok := host.scroll_top(s.host)
	if !sok || !scroll_ok {
		return 0, 0, 0, 0, {}, false
	}
	for slot in slots {
		from_u := byte_to_units16(s.host, slot.marker_from)
		to_u := byte_to_units16(s.host, slot.marker_to)
		if r.location == from_u && r.length == to_u - from_u {
			stop, stok := snapped_media_top(slot.y, f64(scroll))
			if !stok {
				return 0, 0, 0, 0, {}, false
			}
			ty0 := max(f64(stop), 0)
			ty1 := min(f64(stop) + slot.h, f64(s.height))
			tx1 := min(slot.w, f64(s.width))
			if ty1 > ty0 && tx1 > 0 {
				return 0, ty0, tx1, ty1, r, true
			}
			return 0, 0, 0, 0, {}, false
		}
	}
	body, body_ok := host.text(s.host)
	if !body_ok {
		return 0, 0, 0, 0, {}, false
	}
	total_u := byte_to_units16(s.host, uint(len(body)))
	end_u := total_u
	if r.location <= total_u {
		end_u = r.location + r.length
		if end_u < r.location || end_u > total_u {
			end_u = total_u
		}
	}
	from_b, _ := units16_to_byte(s.host, r.location)
	to_b, _ := units16_to_byte(s.host, end_u)
	view: rl.View
	base: uint
	top_off: f64
	if len(s.layout.plans) > 0 {
		count, cok := host.line_count(s.host)
		if !cok || count == 0 {
			return 0, 0, 0, 0, {}, false
		}
		line := count - 1
		lo, hi := uint(0), count
		for lo < hi {
			mid := lo + (hi - lo) / 2
			ln, lok := host.line(s.host, mid)
			if !lok {
				break
			}
			if from_b < ln.range.from {
				hi = mid
			} else if from_b >= ln.range.to && mid + 1 < count {
				// Advance only while a later line can still own the byte;
				// EOF and line-final bytes stay on their line.
				next, nok := host.line(s.host, mid + 1)
				if nok && from_b >= next.range.from {
					lo = mid + 1
				} else {
					line = mid
					lo = hi
				}
			} else {
				line = mid
				lo = hi
			}
		}
		ln, lok := host.line(s.host, line)
		if !lok || int(line) >= len(s.layout.plans) {
			return 0, 0, 0, 0, {}, false
		}
		view = rl.view(&s.layout.plans[line])
		base = ln.range.from
		top_off = s.layout.tops[line] - f64(scroll)
	} else if s.layout.valid {
		view = rl.view(&s.layout.plan)
		base = 0
		top_off = -f64(scroll)
	} else {
		return 0, 0, 0, 0, {}, false
	}
	// Clamp the requested end to the owning row's represented extent by
	// letting text_bounds_in_rows union only glyphs in that row; the
	// actual range below reflects the represented subrange.
	bx0, by0, bx1, by1, rep_from, rep_to, tok := text_bounds_in_rows(s, view, base, top_off, from_b, to_b)
	if !tok {
		return 0, 0, 0, 0, {}, false
	}
	act_from := byte_to_units16(s.host, rep_from)
	act_to := byte_to_units16(s.host, rep_to)
	if act_to < act_from {return 0, 0, 0, 0, {}, false}
	return bx0, by0, bx1, by1, {location = act_from, length = act_to - act_from}, true
}
