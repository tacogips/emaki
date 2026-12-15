package emaki_strip_layout

import strip "../strip"

// frame computes everything needed to draw one frame in a single linear pass
// over the strip, without allocating.

Frame_Input :: struct {
	viewport:       u64, // normal viewport width V
	height:         f64, // full strip height (header included)
	camera:         Camera, // visual camera (Normal mode)
	overview:       Position, // continuous overview position (Overview mode, >= 0)
	overscan:       u64, // overscan radius in columns
	weights:        []Id_Weight, // any order; missing IDs default to 1; no duplicates
	layout_changed: bool, // a Layout_Changed event was seen since the last frame
	elapsed_ms:     f64, // time on the *existing* transition set's clock
	has_snap:       bool,
	snap:           Position, // projected or visual position for the snap choice
}

// Frame_Result slices borrow bank storage of the Layout: they stay valid until
// the frame after the next one. On a non-Ok status every other field is zero
// and the Layout is unchanged.
Frame_Result :: struct {
	status:      Status,
	total_width: u64, // saturated last right edge plus the trailing gap
	start:       u64, // effective visibility interval [start, end)
	end:         u64,
	scale:       f64, // 1 in Normal, zoom / 100 in Overview
	overview:    bool,
	has_snap:    bool,
	snap_index:  u64,
	animating:   bool, // a transition is live or the spring is unsettled
	restarted:   bool, // a new transition set starts at zero elapsed this frame
	elapsed_ms:  f64, // clock of the transition set after this frame
	columns:     []Column_Row, // strip order
	visible:     []u64, // active column indexes, ascending
	panes:       []Pane_Row, // strip order, stack order within a column
	headers:     []Header_Row, // mounted columns only
	dividers:    []Divider_Row, // mounted columns only
	changes:     []Id_Tier, // ascending by ID
	transitions: []Transition, // ascending by ID
}

@(private)
fail :: #force_inline proc "contextless" (st: Status) -> (r: Frame_Result) {
	r.status = st
	return
}

frame :: proc(l: ^Layout, s: ^strip.Strip, fi: Frame_Input) -> (r: Frame_Result) {
	if l == nil || !l.valid {
		return fail(.Invalid_Input)
	}
	snap, sok := strip.snapshot(s)
	if !sok {
		return fail(.Invalid_Strip)
	}
	if !is_finite(fi.height) ||
	   !is_finite(fi.elapsed_ms) ||
	   !camera_valid(fi.camera) ||
	   !position_valid(fi.overview) ||
	   fi.overview.whole < 0 ||
	   (fi.has_snap && !position_valid(fi.snap)) {
		return fail(.Invalid_Input)
	}
	if len(fi.weights) > l.cap.weights || snap.columns > u64(l.cap.columns) {
		return fail(.Insufficient_Capacity)
	}
	for wt in fi.weights {
		if !is_finite(wt.weight) {
			return fail(.Invalid_Input)
		}
	}
	cam_pos, cok := camera_position(fi.camera)
	if !cok {
		return fail(.Unrepresentable)
	}

	in_overview := snap.mode.kind == .Overview
	zoom := zoom_of(snap.mode.zoom_pct)
	scale := 1.0
	view_pos := cam_pos
	start, end: u64
	if in_overview {
		scale = overview_scale(zoom)
		view_pos = fi.overview
		start = pos_floor_u64(fi.overview)
		end = sat_add(start, strip.overview_extent(fi.viewport, zoom))
	} else {
		start = pos_round_u64(cam_pos)
		end = sat_add(start, fi.viewport)
	}

	prev := &l.banks[l.active]
	out := &l.banks[1 - l.active]
	w := &l.work

	// ---- The one strip walk: spans, rows, active range, snap candidate.
	nrows, ncols := 0, 0
	total: u64
	first_a, last_a := -1, -1
	best: Snap_Key
	best_idx: u64
	have_best := false
	cur := strip.scan_columns(s, fi.viewport)
	for span in strip.cursor_next(&cur) {
		if span.index >= u64(l.cap.columns) {
			return fail(.Insufficient_Capacity)
		}
		ci := int(span.index)
		info, ok := strip.column_at(s, span.index)
		if !ok {
			return fail(.Invalid_Strip)
		}
		if info.panes > u64(l.cap.stack) || info.panes > u64(l.cap.panes - nrows) {
			return fail(.Insufficient_Capacity)
		}
		np := int(info.panes)
		for j in 0 ..< np {
			id, pok := strip.pane_at(s, span.index, u64(j))
			if !pok {
				return fail(.Invalid_Strip)
			}
			out.rows[nrows + j] = Pane_Row {
				id      = id,
				column  = span.index,
				index   = u64(j),
				focused = span.index == snap.focus_column && u64(j) == info.active,
			}
			w.row_keys[nrows + j] = id
		}
		out.columns[ci] = Column_Row {
			index      = span.index,
			left       = span.left,
			right      = span.right,
			width      = span.width,
			first_pane = nrows,
			panes      = np,
		}
		nrows += np
		ncols += 1
		if start < end && span.left < span.right && span.left < end && start < span.right {
			if first_a < 0 {
				first_a = ci
			}
			last_a = ci
		}
		if fi.has_snap {
			k := snap_key(span.left, span.width, fi.viewport, fi.snap)
			if !have_best || snap_less(k, best) {
				best = k
				best_idx = span.index
				have_best = true
			}
		}
		total = sat_add(span.right, snap.gap)
	}
	if u64(ncols) != snap.columns {
		return fail(.Invalid_Strip)
	}

	// ---- Tiers, linear in columns and rows.
	has_active := first_a >= 0
	for ci in 0 ..< ncols {
		col := &out.columns[ci]
		col.tier = tier_of(ci, first_a, last_a, has_active, fi.overscan)
		for j in 0 ..< col.panes {
			out.rows[col.first_pane + j].tier = col.tier
		}
	}
	nvis := 0
	if has_active {
		for ci in first_a ..= last_a {
			out.visible[nvis] = u64(ci)
			nvis += 1
		}
	}

	// ---- Sort pane IDs and supplied weights; reject duplicate keys.
	radix_order(w.row_keys, w.row_idx, w.row_tmp, nrows)
	for k in 1 ..< nrows {
		if w.row_keys[w.row_idx[k - 1]] == w.row_keys[w.row_idx[k]] {
			return fail(.Invalid_Input)
		}
	}
	nw := len(fi.weights)
	for i in 0 ..< nw {
		w.w_keys[i] = fi.weights[i].id
	}
	radix_order(w.w_keys, w.w_idx, w.w_tmp, nw)
	for k in 1 ..< nw {
		if w.w_keys[w.w_idx[k - 1]] == w.w_keys[w.w_idx[k]] {
			return fail(.Invalid_Input)
		}
	}

	// ---- Linear merge with weights, prior history and prior transitions.
	wi, hi, ti := 0, 0, 0
	for k in 0 ..< nrows {
		ri := w.row_idx[k]
		id := w.row_keys[ri]
		for wi < nw && w.w_keys[w.w_idx[wi]] < id {
			wi += 1
		}
		wt := 1.0
		if wi < nw && w.w_keys[w.w_idx[wi]] == id {
			wt = fi.weights[w.w_idx[wi]].weight
		}
		w.row_weight[ri] = wt
		for hi < prev.hist_count && prev.hist[hi].id < id {
			hi += 1
		}
		w.row_prior[ri] = hi if (hi < prev.hist_count && prev.hist[hi].id == id) else -1
		for ti < prev.trans_count && prev.trans[ti].id < id {
			ti += 1
		}
		w.row_tr[ri] = ti if (ti < prev.trans_count && prev.trans[ti].id == id) else -1
	}

	// ---- Stack heights and canonical targets, one solve per column.
	hh := max(0.0, fi.height - HEADER_H)
	if !is_finite(hh) {
		return fail(.Unrepresentable)
	}
	for ci in 0 ..< ncols {
		col := out.columns[ci]
		if col.panes == 0 {
			continue
		}
		a := col.first_pane
		n := col.panes
		if st := stack_heights(w.row_weight[a:a + n], hh, w.row_h[a:a + n], w.stack); st != .Ok {
			return fail(st)
		}
		y := f64(HEADER_H)
		for j in 0 ..< n {
			h := w.row_h[a + j]
			out.rows[a + j].target = Rect {
				x = pos_from_u64(col.left),
				w = pos_from_u64(col.width),
				y = y,
				h = h,
			}
			y += h + DIVIDER_H
			if !is_finite(y) {
				return fail(.Unrepresentable)
			}
		}
	}

	// ---- Transition set: restart on a layout event, else continue.
	nnew := 0
	restarted := false
	prog := fi.elapsed_ms / TRANSITION_MS
	if fi.layout_changed {
		for k in 0 ..< nrows {
			ri := w.row_idx[k]
			hp := w.row_prior[ri]
			if hp < 0 {
				continue
			}
			prior := prev.hist[hp].target
			if tr := w.row_tr[ri]; tr >= 0 {
				smp, st := interpolate_rect(prev.trans[tr].from, prev.trans[tr].to, prog)
				if st != .Ok {
					return fail(st)
				}
				prior = smp
			}
			now := out.rows[ri].target
			if !rect_equal(prior, now) {
				out.trans[nnew] = Transition {
					id   = out.rows[ri].id,
					from = prior,
					to   = now,
				}
				nnew += 1
			}
		}
		restarted = nnew > 0
	} else if prog < 1 {
		for k in 0 ..< nrows {
			tr := w.row_tr[w.row_idx[k]]
			if tr >= 0 {
				out.trans[nnew] = prev.trans[tr]
				nnew += 1
			}
		}
	}
	dprog := 0.0 if restarted else prog

	// ---- Sampled display rects, next history and tier changes (ID order).
	ntr, nchg := 0, 0
	for k in 0 ..< nrows {
		ri := w.row_idx[k]
		row := &out.rows[ri]
		rect := row.target
		for ntr < nnew && out.trans[ntr].id < row.id {
			ntr += 1
		}
		if ntr < nnew && out.trans[ntr].id == row.id {
			smp, st := interpolate_rect(out.trans[ntr].from, out.trans[ntr].to, dprog)
			if st != .Ok {
				return fail(st)
			}
			rect = smp
		}
		d, dok := project(rect, view_pos, scale)
		if !dok {
			return fail(.Unrepresentable)
		}
		row.display = d
		out.hist[k] = History {
			id     = row.id,
			target = row.target,
			tier   = row.tier,
		}
		hp := w.row_prior[ri]
		if hp < 0 || prev.hist[hp].tier != row.tier {
			out.changes[nchg] = Id_Tier {
				id   = row.id,
				tier = row.tier,
			}
			nchg += 1
		}
	}

	// ---- Mounted headers and dividers from the sampled pane geometry.
	nh, nd := 0, 0
	for ci in 0 ..< ncols {
		col := out.columns[ci]
		if col.tier == .Offscreen || col.panes == 0 {
			continue
		}
		first := out.rows[col.first_pane].display
		out.headers[nh] = Header_Row {
			column = col.index,
			rect = Display_Rect{x = first.x, y = 0, w = first.w, h = HEADER_H},
		}
		nh += 1
		for j in 0 ..< col.panes - 1 {
			row := out.rows[col.first_pane + j]
			if nd >= len(out.dividers) {
				return fail(.Insufficient_Capacity)
			}
			dy := row.display.y + row.display.h
			if !is_finite(dy) {
				return fail(.Unrepresentable)
			}
			out.dividers[nd] = Divider_Row {
				above  = row.id,
				column = col.index,
				rect   = Display_Rect{x = row.display.x, y = dy, w = row.display.w, h = DIVIDER_H},
			}
			nd += 1
		}
	}

	// ---- Commit: nothing above changed live state.
	out.hist_count = nrows
	out.trans_count = nnew
	l.active = 1 - l.active

	r = Frame_Result {
		status      = .Ok,
		total_width = total,
		start       = start,
		end         = end,
		scale       = scale,
		overview    = in_overview,
		has_snap    = fi.has_snap,
		snap_index  = best_idx,
		animating   = nnew > 0 || !camera_settled(fi.camera),
		restarted   = restarted,
		elapsed_ms  = 0.0 if restarted else fi.elapsed_ms,
		columns     = out.columns[:ncols],
		visible     = out.visible[:nvis],
		panes       = out.rows[:nrows],
		headers     = out.headers[:nh],
		dividers    = out.dividers[:nd],
		changes     = out.changes[:nchg],
		transitions = out.trans[:nnew],
	}
	return r
}
