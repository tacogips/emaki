#+build darwin
package rich_editor

// configure, layout, scroll clamping and caret reveal.

import rl "../rich_layout"
import rc "../rich_commands"
import gpu "../../vendor/gekko/gpu"
import window "../../vendor/gekko/window"
import rp "../rich_paint"
import ui "../../vendor/gekko/ui"

// Bounds and ancestor clip are top-left window points. Everything must be finite, the target
// metrics valid and the converted integer extents representable.
@(private)
rect_ok :: proc(r: gpu.Rect) -> bool {
	return(
		finite64(r.x) && finite64(r.y) && finite64(r.width) && finite64(r.height) &&
		r.width >= 0 && r.height >= 0 && r.width < COORD_LIMIT && r.height < COORD_LIMIT &&
		abs(r.x) < COORD_LIMIT && abs(r.y) < COORD_LIMIT \
	)
}

// Bound on every coordinate so f32 conversion and sums in window_origin never overflow.
@(private)
COORD_LIMIT :: 1.0e7

// Half-open overlap; the zero rectangle when it is empty.
@(private)
intersect :: proc(a, b: gpu.Rect) -> gpu.Rect {
	r, _ := ui.area_intersect(a, b)
	return r
}

// configure installs a validated snapshot atomically. Invalid input changes nothing.
configure :: proc(p: ^Panel, viewport: Viewport, style: Style) -> Result {
	if p == nil || !p.ready {
		return Result{err = .Closed}
	}
	if p.busy != 0 {
		return Result{err = .Busy}
	}
	if !rect_ok(viewport.bounds) || !rect_ok(viewport.clip) || !window.metrics_valid(viewport.metrics) || !style_ok(style) {
		return Result{err = .Invalid}
	}
	if !generation_ok(p) {
		return Result{err = .Overflow}
	}
	p.busy += 1
	defer p.busy -= 1

	before := snapshot_of(p)
	was_focused := p.focused
	r := Result{handled = true}

	p.style = style
	p.vp = viewport
	inset := f64(0)
	if style.gutter.enabled {
		inset = rp.GUTTER_WIDTH
	}
	text_box := gpu.Rect{viewport.bounds.x + inset, viewport.bounds.y, viewport.bounds.width - inset, viewport.bounds.height}
	p.text_clip = intersect(text_box, viewport.clip)
	area := text_area(p)
	p.vp_valid = area.w > 0 && area.h > 0 && p.text_clip.width > 0 && p.text_clip.height > 0
	focus := viewport.focused && (p.vp_valid || was_focused)
	p.focused = focus

	if was_focused && !focus {
		sel_before := rc.selection(owner(p))
		r.err = merge(r.err, lose_focus(p, &r))
		if r.err != .None && p.comp.active {p.focused = true}
		if rc.selection(&p.cmds) != sel_before {
			r.selection_changed = true // directed endpoints only
		}
	}
	after := viewport_snapshot(p)
	if !snapshot_equal(before, after) || was_focused != focus {
		bump(p, preserve = was_focused == focus && resize_compatible(before, after))
		r.redraw = true
		r.input_changed = true // geometry changed: the native input context must re-query
	} else {
		// lifetime: the caller owns style strings until the next replacement; rebind
		// eligible snapshots while both the old and new strings remain valid.
		if p.built {p.built_vp.style = p.style}
		if p.retained {p.retained_vp.style = p.style}
	}
	if !p.vp_valid {
		p.built = false
		p.retained = false
		rl.invalidate(&p.plan)
		if p.media_attached {p.media_observer.invalidated(p.media_observer.user, rc.elements(owner(p)), true)}
	}
	return r
}

@(private)
snapshot_of :: proc(p: ^Panel) -> Snapshot {
	return viewport_snapshot(p)
}

// Focus loss: release capture, forget the preferred column and end composition by unmarking.
@(private)
lose_focus :: proc(p: ^Panel, r: ^Result) -> Error {
	cancel_gestures(p)
	r.input_changed = true
	if p.comp.active {
		return accept_composition(p, r, true)
	}
	return .None
}

// End transient pointer state without changing the text or composition.
cancel_gestures :: proc(p: ^Panel) {
	p.dragging = false
	p.has_pref = false
	blocks_cancel(p)
}

@(private)
build_options :: proc(p: ^Panel) -> rl.Options {
	return rl.Options {
		previews = p.preview_slots,
		inputs = live_inputs(p),
		font = p.style.font,
		cursor = p.style.cursor,
		foreground = rl.Color(p.style.foreground),
	}
}

// layout rebuilds the plan on the active owner when it is stale. A failure never authorizes
// the old slabs: built stays false and every pure query misses.
layout :: proc(p: ^Panel) -> Error {
	if p == nil || !p.ready {
		return .Closed
	}
	if p.busy != 0 {
		return .Busy
	}
	if !p.vp_valid {
		return .Invalid
	}
	if is_current(p) {
		return .None
	}
	if !generation_ok(p) {
		return .Overflow
	}
	p.busy += 1
	defer p.busy -= 1
	return build_locked(p)
}

@(private)
resize_compatible :: proc(old, next: Snapshot) -> bool {
	if old.style.wrap || next.style.wrap || old.vp.metrics.scale != next.vp.metrics.scale {return false}
	resized := old
	resized.vp.bounds.width, resized.vp.bounds.height = next.vp.bounds.width, next.vp.bounds.height
	resized.vp.clip.width, resized.vp.clip.height = next.vp.clip.width, next.vp.clip.height
	resized.vp.metrics = next.vp.metrics
	return snapshot_equal(resized, next)
}

@(private)
build_locked :: proc(p: ^Panel) -> Error {
	p.built = false
	completed := false
	defer {
		p.slots_current = completed
		if !completed {
			p.retained = false
			rl.invalidate(&p.plan)
			blocks_cancel(p)
		}
		if !completed && p.media_attached {p.media_observer.invalidated(p.media_observer.user, rc.elements(owner(p)), true)}
	}
	if p.source_mode {rl.workspace_raise_budget(&p.work, rl.source_budget(len(rc.text(owner(p)))))}
	now := observe(p)
	saved := p.retained_observed
	vp := viewport_snapshot(p)
	vp.scroll = p.retained_vp.scroll
	size_change := !snapshot_equal(p.retained_vp, vp)
	retained := p.retained && p.plan.invalidated && p.plan.revision == p.retained_stamp &&
		(!size_change || resize_compatible(p.retained_vp, vp))
	when ODIN_TEST {retained &= !force_whole_edit_layout}
	same_owner := now.prev == saved.prev && now.active == saved.active && now.serial == saved.serial
	compatible := retained && same_owner && now.rev == saved.rev && now.mark == saved.mark && now.len == saved.len
	if src := p.source_previews; p.source_mode && src.resolve != nil {
		body := rc.text(owner(p))
		// A resize or scroll can reuse the bindings of the last complete
		// plan. A failed build must never reuse bindings for another body.
		when ODIN_TEST {p.work.audit.compared += len(body)}
		if !p.slots_current || rl.view(&p.plan).text != body {
			compatible = false
			p.preview_slots = src.resolve(src.user,body)
		}
	}
	edited := retained && !compatible && !size_change
	if p.plan.revision == max(u64) {
		return layout_error(.Overflow)
	}
	// lifetime: this local candidate owns its slabs until publication or cleanup.
	candidate: rl.Plan
	defer rl.plan_destroy(&candidate)
	// lifetime: p.plan owns the retained indexes until pending is committed or discarded.
	pending: rl.Pending_Build
	defer rl.pending_discard(&pending)
	when ODIN_TEST {p.work.audit_editor_pass_lines = {}}
	for pass in 0 ..< 2 {
		build_err := rl.Error.None
		when ODIN_TEST {lines_before := p.work.audit_lines}
		options := build_options(p)
		if compatible {
			build_err = rl.stage_refreshed_commands(&pending, &p.plan, p.retained_stamp, &p.work, owner(p), options)
			if size_change && build_err == .Invalid_Data {compatible = false}
		} else if edited {
			build_err = rl.stage_edited_commands(&pending, &p.plan, p.retained_stamp, &p.work, owner(p), options)
			if build_err == .Whole_Build {edited = false}
		}
		if !compatible && !edited {
			if candidate.live {
				build_err = rl.build_commands_correction(&candidate, &p.work, owner(p), options)
			} else {
				build_err = rl.build_commands(&candidate, &p.work, owner(p), options)
			}
		}
		staged := compatible || edited
		when ODIN_TEST {p.work.audit_editor_pass_lines[pass] = p.work.audit_lines - lines_before}
		if build_err != .None {return layout_error(build_err)}
		view := rl.pending_view(&pending) if staged else rl.view(&candidate)
		want := p.scroll_y
		if p.reveal {
			want = reveal_target(p, view)
		}
		want = clamp_scroll(p, view, want)
		if want == p.scroll_y {
			publish_err := rl.pending_commit(&pending, &p.plan) if staged else rl.publish_candidate(&p.plan, &candidate)
			if publish_err != .None {return layout_error(publish_err)}
			if edited {p.edit_layouts += 1}
			view = rl.view(&p.plan)
			p.reveal = false
			p.built = true
			p.built_gen = p.layout_gen
			p.built_vp = viewport_snapshot(p)
			p.retained_vp = p.built_vp
			p.retained_observed = observe(p)
			p.retained_stamp = p.plan.revision
			p.retained = true
			completed = true
			if p.media_attached {
				p.media_observer.layout(p.media_observer.user, view, rc.elements(owner(p)), p.vp, p.built_gen)
			}
			return .None
		}
		if pass == 1 {
			break
		}
		if staged {rl.pending_discard(&pending)}
		p.scroll_y = want
		p.reveal = false
		bump(p, preserve = staged)
	}
	return .Layout
}

@(private)
max_scroll :: proc(p: ^Panel, view: rl.View) -> f32 {
	return max(0, view.total_height - f32(text_area(p).h))
}

@(private)
clamp_scroll :: proc(p: ^Panel, view: rl.View, want: f32) -> f32 {
	if !finite32(want) {
		return 0
	}
	return clamp(want, 0, max_scroll(p, view))
}

// The row that owns the head: the first row containing it, else the last row
// ending at it. Rows follow the document, so neither end of their byte ranges
// decreases: search for the first row ending at or after the head and visit
// only the rows that start at or before it.
@(private)
head_row :: proc(view: rl.View, head: uint, audit: ^rl.Work_Audit) -> (int, bool) {
	lo, hi := 0, len(view.rows)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		when ODIN_TEST {audit.head_probes += 1}
		if view.rows[mid].visual.bytes.to < head {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	fallback := -1
	for i in lo ..< len(view.rows) {
		b := view.rows[i].visual.bytes
		if b.from > head {
			break
		}
		when ODIN_TEST {audit.head_rows += 1}
		if head < b.to || (b.from == b.to && head == b.from) {
			return i, true
		}
		if head == b.to {
			fallback = i
		}
	}
	return fallback, fallback >= 0
}

// Move minimally so the full owning row fits; top-align an oversized row.
@(private)
reveal_target :: proc(p: ^Panel, view: rl.View) -> f32 {
	sel := rc.selection(owner(p))
	idx, ok := head_row(view, sel.head, &p.work.audit)
	if !ok {
		return p.scroll_y
	}
	row := view.rows[idx]
	area := text_area(p)
	vh := f32(area.h)
	top := rl.row_top(view, idx) - f32(area.y) + rl.frame_scroll(view)
	bottom := top + row.height
	switch {
	case row.height > vh:
		return top
	case top < p.scroll_y:
		return top
	case bottom > p.scroll_y + vh:
		return bottom - vh
	}
	return p.scroll_y
}

// view returns the current layout for queries and paint, or false when stale.
view :: proc(p: ^Panel) -> (rl.View, bool) {
	if p == nil || !p.ready || !is_current(p) {
		return {}, false
	}
	return rl.view(&p.plan), true
}

// plan_frame lists the targets of the current layout publication. A stale or
// unconfigured panel is absent, not an error. Release a present frame with
// rl.frame_destroy.
plan_frame :: proc(p: ^Panel, allocator := context.allocator) -> (out: rl.Frame, present: bool, err: Error) {
	if allocator.procedure == nil {
		return {}, false, .Invalid
	}
	if p == nil || !p.ready || !is_current(p) {
		return {}, false, .None
	}
	frame, found, ferr := rl.plan_frame(&p.plan, live_inputs(p), allocator)
	if ferr != .None {
		return {}, false, layout_error(ferr)
	}
	return frame, found, .None
}

// line_text returns logical line `id` without its LF while `revision` is the
// current publication. The string borrows the plan until the next rebuild or
// destroy.
line_text :: proc(p: ^Panel, revision: u64, id: u64) -> (string, bool) {
	if p == nil || !p.ready || !is_current(p) {
		return "", false
	}
	return rl.line_text(&p.plan, live_inputs(p), revision, id)
}

@(private)
line_height :: proc(p: ^Panel) -> f64 {
	return f64(p.style.font.line_height)
}

// Position a zero-based logical line at the top, clamped to the final
// viewport. The caller must have laid out the current document. Use the
// measured heights so wrapped lines, empty paragraphs and blocks all count.
// Like a wheel event, a change invalidates the layout until layout() runs.
scroll_to_line :: proc(p: ^Panel, line: uint) -> Error {
	if p == nil || !p.ready {return .Closed}
	if p.busy != 0 || p.comp.active {return .Busy}
	if !is_current(p) {return .Stale}
	v := rl.view(&p.plan)
	if line >= uint(rl.line_count(v)) {return .Invalid}
	when ODIN_TEST {p.work.audit_height_index_reads += 1}
	return scroll_to_offset(p,rl.line_top(v, int(line)))
}

// Restore a saved vertical position after a document swap. Clamp against
// the current layout in case the viewport was resized in the meantime.
scroll_to_offset :: proc(p: ^Panel, offset: f32) -> Error {
	if p == nil || !p.ready {return .Closed}
	if p.busy != 0 || p.comp.active {return .Busy}
	if !is_current(p) {return .Stale}
	if !finite64(f64(offset)) {return .Invalid}
	target := clamp_scroll(p,rl.view(&p.plan),offset)
	if target == p.scroll_y {return .None}
	if !generation_ok(p) {return .Overflow}
	p.busy += 1
	defer p.busy -= 1
	p.reveal = false
	p.scroll_y = target
	bump(p, preserve = true)
	return .None
}

// The number of published edited layouts for this panel's lifetime.
edit_layout_count :: proc(p: ^Panel) -> u64 {
	return p.edit_layouts
}

when ODIN_TEST {
	@(private, thread_local)
	force_whole_edit_layout: bool
}
