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
import t_ "../../typography"

@(private)
fail_published :: proc(s: ^Surface) -> Error {
	s.prepared = false
	s.has_stamp = false
	s.layout.valid = false
	plans_clear(&s.layout)
	pub_free(s)
	host.invalidate(s.host)
	return .Layout
}

// media_reserved computes fitted reserved heights per logical line from the
// cloned rich elements, in document order. Scratch uses the temp allocator.
@(private)
media_reserved :: proc(s: ^Surface, line_count: uint) -> ([]f64, bool) {
	reserved := make([]f64, int(line_count), context.temp_allocator)
	elements, ok := host.rich_elements(s.host)
	if !ok || len(elements) == 0 {
		return reserved, true
	}
	avail_f := math.floor(f64(s.width))
	if avail_f < 1 || avail_f > f64(max(i32)) {
		return nil, false
	}
	sorted := make([]rich.Rich_Element, len(elements), context.temp_allocator)
	copy(sorted, elements)
	slice.sort_by(sorted, proc(a, b: rich.Rich_Element) -> bool {
		if a.pos != b.pos {
			return a.pos < b.pos
		}
		return a.id < b.id
	})
	for el in sorted {
		lo, hi := uint(0), line_count
		line: uint
		found := false
		for lo < hi {
			mid := lo + (hi - lo) / 2
			ln, lok := host.line(s.host, mid)
			if !lok {
				break
			}
			if el.pos < ln.range.from {
				hi = mid
			} else if el.pos + 3 > ln.range.to {
				lo = mid + 1
			} else {
				line, found = mid, true
				break
			}
		}
		if !found {
			return nil, false
		}
		nw := math.floor(f64(el.metrics.width))
		nh := math.floor(f64(el.metrics.height))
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
) {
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
			return
		}
	}
	rb := lasso.Box{i32(math.floor(ux0)), ry0, i32(math.ceil(ux1)), ry0 + rh}
	clipped := lasso.Box{max(rb.x0, box.x0), max(rb.y0, box.y0), min(rb.x1, box.x1), min(rb.y1, box.y1)}
	if clipped.x1 <= clipped.x0 || clipped.y1 <= clipped.y0 {
		return
	}
	append(runs, dv.Run{from = from_b, to = to_b, box = clipped})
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
	total_rows := 0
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
		options := rl.Options {
			palette = &palette,
			inputs = rl.Inputs {
				viewport = {0, 0, s.width, 1 << 20},
				scroll_y = 0,
				wrap_width = s.width,
				wrap = true,
			},
			font = t_.Text_Style_Spec{size = FONT_SIZE, weight = 400, line_height = LINE_HEIGHT, family = font},
			foreground = rl.Color{0, 0, 0, 1},
			marks = local_marks[:],
		}
		content := rl.Content {
			text = string(display),
			spans = local_spans[:],
			blocks = local_blocks[:],
		}
		if rl.build(&s.layout.plans[li], &s.layout.work, content, options) != .None {
			return {}, fail_published(s)
		}
		line_views[li] = rl.view(&s.layout.plans[li])
		if len(line_views[li].rows) == 0 {
			return {}, fail_published(s)
		}
		total_rows += len(line_views[li].rows)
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
	visible_idx := make([dynamic]int, 0, len(rows), scratch)
	for r, i in rows {
		if r.y + r.h > f64(scroll) && r.y < f64(scroll) + f64(s.height) {
			append(&visible_idx, i)
		}
	}
	sorted_els := sorted_elements(s)
	geo_rows := make([]dv.Layout_Row, len(visible_idx), scratch)
	geo_media := make([dynamic]dv.Media, 0, len(slots), scratch)
	pub_raw_list := make([dynamic]rl.Media, 0, len(slots), scratch)
	pub_clip_list := make([dynamic]rl.Media, 0, len(slots), scratch)
	for ri2, k in visible_idx {
		r := rows[ri2]
		li := int(row_line[ri2])
		top := r.y - f64(scroll)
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
			for el in sorted_els {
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
		geo_rows[k] = dv.Layout_Row{line = row_line[ri2], wrap_index = row_wrap[ri2], from = r.start, to = r.end, box = box, runs = runs[:]}
	}
	for slot in slots {
		if slot.y + slot.h <= f64(scroll) || slot.y >= f64(scroll) + f64(s.height) || !(slot.w > 0) {
			continue
		}
		top := slot.y - f64(scroll)
		ct := max(top, 0)
		cb := min(top + slot.h, f64(s.height))
		cw := min(i32(slot.w), s.width)
		if cw <= 0 || cb <= ct {
			continue
		}
		box := lasso.Box{0, i32(math.floor(ct)), cw, i32(math.ceil(cb))}
		append(&geo_media, dv.Media{id = slot.id, box = box})
		append(&pub_raw_list, rl.Media{id = slot.id, rect = {0, i32(math.floor(top)), i32(slot.w), i32(slot.h)}})
		append(&pub_clip_list, rl.Media{id = slot.id, rect = {box.x0, box.y0, box.x1 - box.x0, box.y1 - box.y0}})
	}
	pub_free(s)
	if len(pub_raw_list) > 0 {
		raw_owned, e1 := make([]rl.Media, len(pub_raw_list), context.allocator)
		clip_owned, e2 := make([]rl.Media, len(pub_clip_list), context.allocator)
		if e1 != nil || e2 != nil {
			delete(raw_owned, context.allocator)
			delete(clip_owned, context.allocator)
			return {}, fail_published(s)
		}
		copy(raw_owned, pub_raw_list[:])
		copy(clip_owned, pub_clip_list[:])
		s.pub_raw, s.pub_clip = raw_owned, clip_owned
	}
	stamp, perr := host.publish(s.host, ticket, {viewport = {0, 0, s.width, s.height}, rows = geo_rows, media = geo_media[:]})
	if perr != .None {
		return {}, fail_published(s)
	}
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
	s.shaped_lines += u64(line_count)
	return stamp, .None
}

// surface_encode_published encodes one panel per visible text line (view
// viewport covering the pane translated by -L, origin at L) plus the final
// media-only panel, all through typed provider dispatch.
surface_encode_published :: proc(s: ^Surface, dst: Target, clear: gpu.Clear_Color, candidate: u32 = 0) -> (u64, Error) {
	if s == nil || !s.ready || !s.attached || !s.prepared || !s.has_stamp {
		return 0, .Layout
	}
	if dst.renderer != s.renderer {
		return 0, .Bad_Input
	}
	if _, ok := host.frame(s.host, s.stamp); !ok {
		return 0, .Layout
	}
	scroll, scroll_ok := host.scroll_top(s.host)
	if !scroll_ok {
		return 0, .Layout
	}
	s.media_ctx.renderer = dst.renderer
	scratch := context.temp_allocator
	panels := make([dynamic]Panel_View, 0, 8, scratch)
	for li in 0 ..< len(s.layout.plans) {
		top := s.layout.tops[li]
		if top + s.layout.heights[li] <= f64(scroll) || top >= f64(scroll) + f64(s.height) {
			continue
		}
		l_off := top - f64(scroll)
		view := rl.view(&s.layout.plans[li])
		y0 := i32(math.floor(-l_off))
		y1 := i32(math.ceil(f64(s.height) - l_off))
		view.inputs.viewport = {0, y0, s.width, y1 - y0}
		append(&panels, Panel_View{view = view, origin = {0, l_off}})
	}
	if len(s.pub_raw) > 0 {
		media_view := rl.View {
			inputs = rl.Inputs{viewport = {0, 0, s.width, s.height}},
			media = s.pub_clip,
			raw_media = s.pub_raw,
		}
		append(&panels, Panel_View{view = media_view})
	}
	if len(panels) == 0 {
		return 0, .Layout
	}
	seq, err := encode_draw_panels(&s.draw, &s.painter, dst, panels[:], clear, candidate, media_provider(&s.media_ctx))
	if err != .None {
		if err == .Busy {
			return 0, .Busy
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
	doc_y := y + f64(scroll)
	for slot in slots {
		if x >= 0 && x < slot.w && doc_y >= slot.y && doc_y < slot.y + slot.h {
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
	s: ^Surface, rows: []rl.Row, base: uint, top_off: f64, from_b, to_b: uint,
) -> (x0, y0, x1, y1: f64, rep_from, rep_to: uint, ok: bool) {
	if len(rows) == 0 {
		return 0, 0, 0, 0, 0, 0, false
	}
	row := rows[len(rows) - 1]
	for r in rows {
		af := base + r.visual.bytes.from
		at := base + r.visual.bytes.to
		if from_b >= af && from_b < at {
			row = r
			break
		}
		if from_b == af && from_b == at {
			row = r
			break
		}
	}
	ry0 := top_off + f64(row.y)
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
	rep_from, rep_to = from_b, to_b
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
			if gf > rep_from {
				rep_from = gf
			}
			if gt < rep_to {
				rep_to = gt
			}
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
			ty0 := max(slot.y - f64(scroll), 0)
			ty1 := min(slot.y + slot.h - f64(scroll), f64(s.height))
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
	from_b, from_u := units16_to_byte(s.host, r.location)
	to_b, _ := units16_to_byte(s.host, end_u)
	rows: []rl.Row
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
		rows = rl.view(&s.layout.plans[line]).rows
		base = ln.range.from
		top_off = s.layout.tops[line] - f64(scroll)
	} else if s.layout.valid {
		rows = rl.view(&s.layout.plan).rows
		base = 0
		top_off = -f64(scroll)
	} else {
		return 0, 0, 0, 0, {}, false
	}
	// Clamp the requested end to the owning row's represented extent by
	// letting text_bounds_in_rows union only glyphs in that row; the
	// actual range below reflects the represented subrange.
	bx0, by0, bx1, by1, rep_from, rep_to, tok := text_bounds_in_rows(s, rows, base, top_off, from_b, to_b)
	if !tok {
		return 0, 0, 0, 0, {}, false
	}
	act_from := byte_to_units16(s.host, rep_from)
	act_to := byte_to_units16(s.host, rep_to)
	_ = from_u
	return bx0, by0, bx1, by1, {location = act_from, length = act_to - act_from}, true
}
