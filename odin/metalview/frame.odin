#+build darwin
package metalview

// Frame preparation (shape, stage, build the scene, commit) and single-pass encoding.
//
// prepare is all-or-nothing against the committed state: shaping, rasterizing and the
// scene build happen on a staged table; a failure at any step destroys only what this
// attempt created and leaves the previous table, scene, draw list and input geometry
// in force. Once ui.commit_frame succeeds nothing below it can fail recoverably.

import "core:math"
import "../document"
import "../editor"
import "../editor_scene"
import "../heightmap"
import bridge "../../vendor/gekko/bridge"
import metal "../../vendor/gekko/metal"
import text "../../vendor/gekko/text"
import ui "../../vendor/gekko/ui"
import NS "core:sys/darwin/Foundation"
import MTL "vendor:darwin/Metal"

Geometry :: struct {
	root:    ui.Rect, // viewport ∩ target
	content: ui.Rect, // C: remaining rectangle after the gutter
	gutter:  ui.Rect,
	scale:   [2]f64,
}

// f32 intersection with the endpoint sums the ui layer uses.
@(private)
rect_intersect :: proc(a, b: ui.Rect) -> (r: ui.Rect, ok: bool) {
	x0 := max(a.left, b.left)
	y0 := max(a.top, b.top)
	x1 := min(a.left + a.width, b.left + b.width)
	y1 := min(a.top + a.height, b.top + b.height)
	if !(x1 > x0) || !(y1 > y0) {
		return {}, false
	}
	return ui.Rect{x0, y0, x1 - x0, y1 - y0}, true
}

@(private)
rect_sums_finite :: proc(r: ui.Rect) -> bool {
	return ui.rect_valid(r) && ui.finite(r.left + r.width) && ui.finite(r.top + r.height)
}

@(private)
validate_params :: proc(v: ^View, p: Prepare_Params) -> (g: Geometry, err: Error) {
	if !fin64(p.logical.x) || !fin64(p.logical.y) || p.logical.x < 0 || p.logical.y < 0 || p.pixels.x < 0 || p.pixels.y < 0 {
		return {}, .Bad_Input
	}
	if p.logical.x == 0 || p.logical.y == 0 || p.pixels.x == 0 || p.pixels.y == 0 {
		return {}, .Suspended
	}
	lw, lh := f32(p.logical.x), f32(p.logical.y)
	if !ui.finite(lw) || !ui.finite(lh) || !(lw > 0) || !(lh > 0) {
		return {}, .Bad_Input
	}
	scale, ok := text.scale_for_target(p.logical.x, p.logical.y, p.pixels.x, p.pixels.y)
	if !ok || scale.x > MAX_SCALE || scale.y > MAX_SCALE {
		return {}, .Bad_Input
	}
	if !rect_sums_finite(p.viewport) || !rect_sums_finite(p.bounds) {
		return {}, .Bad_Input
	}
	// Intersect the viewport with the full target for the root clip.
	root, vis := rect_intersect(p.viewport, ui.Rect{0, 0, lw, lh})
	if !vis {
		return {}, .Suspended
	}
	b := p.bounds
	gw := min(GUTTER_WIDTH, b.width) if v.eng.line_numbers else f32(0)
	content := ui.Rect{b.left + gw, b.top, b.width - gw, b.height}
	if !rect_sums_finite(content) {
		return {}, .Bad_Input
	}
	return Geometry{root = root, content = content, gutter = ui.Rect{b.left, b.top, gw, b.height}, scale = scale}, .None
}

@(private)
usage_of_rows :: proc(rows: []^Row_Entry) -> Usage {
	u: Usage
	for e in rows {
		u = usage_add(u, entry_usage(e))
	}
	return u
}

// Destroys what the current attempt created and drops its staged sprites.
@(private)
rollback_stage :: proc(v: ^View) {
	had := len(v.fresh) > 0 || len(v.restaged) > 0 || len(v.stage_rows) > 0
	for e in v.fresh {
		entry_destroy(e)
	}
	for e in v.restaged {
		text.sprite_destroy(&e.next_sprite)
		raster_key_release(&e.next_raster, e.allocator)
		e.has_next = false
		text.sprite_destroy(&e.label.next_sprite)
		e.label.next_raster = {}
		e.label.has_next = false
	}
	clear(&v.fresh)
	clear(&v.restaged)
	clear(&v.stage_rows)
	v.stage_extra = {}
	v.build_ctx = {} // its table slice aliased the stage rows cleared above
	paint_rollback(v) // staged overlay and fresh marker labels
	if had {
		v.stats.rollbacks += 1
	}
}

// Stops pointer capture and invalidates input until the next successful prepare.
@(private)
suspend :: proc(v: ^View) {
	cancel_capture(v)
	v.suspended = true
	v.stamp.valid = false
	v.syntax.refine = false // no scheduling while suspended; resize re-prepares
	v.syntax.hold = false
	v.syntax.phase = .Exact
	v.syntax.commit = {} // stored runs may be approximate; recompute after resume
	invalidate(v)
}

// Establishes the committed scene, measured rows and draw list for `p`. On any error
// the previous committed frame (rows, scene, draws, geometry) is unchanged and its
// freshness is re-evaluated against `p`, so stale hits are rejected. `.Suspended`
// (zero-size or invisible target) cancels capture; retry on resize.
prepare :: proc(v: ^View, p: Prepare_Params) -> (err: Error) {
	if v == nil || !v.ready {
		return .Not_Ready
	}
	if !v.eng.ready || v.renderer.state != .Ready || !v.painter.ready {
		return .Not_Ready
	}
	NS.scoped_autoreleasepool()
	v.want = p
	v.want_set = true

	g, gerr := validate_params(v, p)
	if gerr == .Suspended {
		suspend(v)
		return .Suspended
	}
	if gerr != .None {
		return gerr
	}
	eng := v.eng
	hm := &eng.hm
	doc := editor.engine_doc(eng)
	c := g.content

	// ---- candidate rows
	count: uint
	win: Window
	scroll: f32
	// Candidates follow editor_scene.adapter_add: only the height gates them, so a gutter-only
	// pane (width 0, height > 0) still measures carets and selections against real rows.
	if c.height > 0 {
		scroll = heightmap.clamp_scroll(hm, eng.scroll_top, c.height)
		from, to := heightmap.visible_range(hm, scroll, c.height)
		n := heightmap.line_count(hm)
		w, wok := window_from_range(n, from, to)
		if !wok || n != document.document_line_count(doc) {
			return .Bad_Input
		}
		win = w
		count = window_count(win)
		if count > uint(v.limits.max_rows) {
			return .Over_Budget
		}
	} else {
		scroll = heightmap.clamp_scroll(hm, eng.scroll_top, eng.viewport_height)
	}
	with_label := eng.line_numbers && g.gutter.width > 0

	// ---- stage
	v.serial += 1
	serial := v.serial
	rollback_stage(v)
	began := false
	defer if err != .None {
		if began {
			ui.abort_frame(v.scene)
			editor_scene.adapter_discard(&v.adapter)
		}
		rollback_stage(v)
	}
	if e := reserve(&v.stage_rows, int(count)); e != nil {
		return .Allocation
	}
	if e := reserve(&v.fresh, int(count)); e != nil {
		return .Allocation
	}
	if e := reserve(&v.restaged, int(count)); e != nil {
		return .Allocation
	}
	if e := reserve(&v.draws, 3 * int(count)); e != nil {
		return .Allocation
	}
	if e := reserve(&v.stage_markers, int(count)); e != nil {
		return .Allocation
	}
	if e := reserve(&v.fresh_markers, int(count)); e != nil {
		return .Allocation
	}
	old_scale, old_pixels, old_logical := v.scale, v.pixels, v.logical
	v.scale, v.pixels, v.logical = g.scale, p.pixels, p.logical
	defer if err != .None {
		v.scale, v.pixels, v.logical = old_scale, old_pixels, old_logical
	}
	v.usage = usage_of_rows(v.rows[:])

	// ---- syntax: at most one bounded token request for the window, none when the
	// committed colors are still valid (pure geometry or presentation change, or the
	// focus-only second pass of one draw).
	// Stored colors are all or nothing: if any row must be rebuilt, the whole window is
	// resolved from one fresh batch, never a mix of old and new tokens. One pass spends at
	// most one engine advance (one token request or one catch-up).
	syn := &v.syntax
	hold := syn.hold // consumed by syntax_publish at commit, so a failed prepare keeps it
	rows_ok := v.committed && count > 0
	if rows_ok {
		for i in 0 ..< count {
			r := window_row(win, i)
			j, ok := window_lookup(v.win, r)
			if !ok || j >= uint(len(v.rows)) || !entry_reusable(v, v.rows[j], r, with_label) {
				rows_ok = false
				break
			}
		}
	}
	pass, perr := syntax_begin(v, win, count, rows_ok, hold)
	if perr != .None {
		return perr
	}
	defer syntax_pass_destroy(&pass)
	resolve_rows := !pass.reuse && (pass.hl_on || pass.decor_on)

	for i in 0 ..< count {
		r := window_row(win, i)
		var_e: ^Row_Entry
		if j, ok := window_lookup(v.win, r); ok && v.committed && j < uint(len(v.rows)) {
			cand := v.rows[j]
			if entry_reusable(v, cand, r, with_label) {
				var_e = cand
			}
		}
		if var_e == nil {
			ne, cerr := entry_create(v, r, with_label)
			if cerr != .None {
				return cerr
			}
			var_e = ne
		} else {
			v.stats.reused += 1
			append(&v.restaged, var_e) // reserved above
		}
		runs: []text.Color_Run
		if pass.reuse {
			runs = var_e.raster.runs
		} else if resolve_rows {
			if merr := syntax_row_runs(v, &pass, var_e, i, r); merr != .None {
				return merr
			}
			runs = syn.scratch[:]
		}
		if rerr := entry_stage_raster(v, var_e, with_label, runs); rerr != .None {
			return rerr
		}
		append(&v.stage_rows, var_e)
	}

	// ---- decoration overlay and marker labels (staged; promoted at commit)
	if oerr := overlay_stage(v, &pass, win, count, scroll, g); oerr != .None {
		return oerr
	}
	if merr := markers_stage(v, &pass, win, count, g); merr != .None {
		return merr
	}

	// ---- scene
	bctx := &v.build_ctx
	bctx^ = Shaper_Ctx {
		table   = v.stage_rows[:],
		first   = win.first,
		eng     = eng,
		active  = true,
		fail_at = v.hooks.fail_measure_at,
	}
	shaper := editor_scene.Shaper {
		user    = bctx,
		hit     = shaper_hit,
		measure = shaper_measure,
	}
	if ferr := ui.begin_frame(v.scene, g.root); ferr != .None {
		v.last_scene = ferr
		return .Scene
	}
	began = true
	// Paint order follows text_element.rs: gutter, then content decorations.
	if g.gutter.width > 0 && g.gutter.height > 0 && v.style.gutter_fill[3] > 0 {
		if ferr := ui.add_decoration(v.scene, g.gutter, .Ordinary, v.style.gutter_fill); ferr != .None {
			v.last_scene = ferr
			return .Scene
		}
	}
	if ferr := editor_scene.adapter_add(&v.adapter, eng, v.scene, c, shaper); ferr != .None {
		v.last_scene = ferr
		return .Scene
	}
	// The decoration code silently omits a failed measurement; surface it.
	if bctx.err != .None {
		return bctx.err
	}
	st := v.adapter.staged
	if !st.valid || st.content != c || st.scroll != scroll || (count > 0 && !st.has_vh) {
		return .Scene
	}
	if ferr := editor_scene.adapter_commit(&v.adapter, eng, shaper, v.scene); ferr != .None {
		v.last_scene = ferr
		return .Scene // adapter_commit discarded its staging; the prior scene stands
	}
	began = false

	// ---- published: nothing below can fail
	v.build_ctx = {} // its table slice belongs to the arrays swapped below
	v.last_scene = .None
	clear(&v.draws) // drop sprite borrows before any eviction
	for e in v.stage_rows {
		entry_promote(e)
		e.mark = serial
	}
	for e in v.rows {
		if e.mark != serial {
			entry_destroy(e)
			v.stats.evicted += 1
		}
	}
	paint_publish(v, serial)
	v.rows, v.stage_rows = v.stage_rows, v.rows
	clear(&v.stage_rows)
	clear(&v.fresh)
	clear(&v.restaged)
	v.stage_extra = {}
	v.win = win
	v.ctx = Shaper_Ctx {
		table  = v.rows[:],
		first  = win.first,
		eng    = eng,
		active = true,
	}
	v.root, v.content, v.gutter = g.root, c, g.gutter
	v.committed = true
	v.suspended = false
	v.usage = usage_of_rows(v.rows[:])
	build_draws(v, scroll)
	v.stamp = current_stamp(v, p)
	v.stats.commits += 1
	syntax_publish(v, &pass, win)
	syntax_trim_scratch(v)
	invalidate(v)
	return .None
}

// Assembles the ordered draw records borrowing the stable sprites. Bands are clipped
// to C, the root and the target; the original baseline is retained. Capacity was
// reserved before the commit.
@(private)
build_draws :: proc(v: ^View, scroll: f32) {
	hm := &v.eng.hm
	clip_c, c_ok := rect_intersect(v.content, v.root)
	clip_g, g_ok := rect_intersect(v.gutter, v.root)
	for e, i in v.rows {
		r := v.win.first + uint(i)
		top, h := row_band(hm, v.content.top, scroll, r)
		if !ui.finite(top) || !ui.finite(h) || !(h > 0) {
			continue
		}
		band := ui.Rect{v.root.left, top, v.root.width, h}
		if c_ok {
			if clip, ok := rect_intersect(clip_c, band); ok {
				append(
					&v.draws,
					text.Draw {
						sprite = &e.sprite,
						baseline = {f64(v.content.left), text.baseline_y(e.line.metrics, f64(top), f64(h))},
						clip = metal.Rect{f64(clip.left), f64(clip.top), f64(clip.width), f64(clip.height)},
					},
				)
			}
		}
		if g_ok && e.label.ready {
			if clip, ok := rect_intersect(clip_g, band); ok {
				adv := e.label.line.metrics.advance
				x := max(f64(v.gutter.left), f64(v.gutter.left) + f64(v.gutter.width) - f64(GUTTER_INSET) - adv)
				append(
					&v.draws,
					text.Draw {
						sprite = &e.label.sprite,
						baseline = {x, text.baseline_y(e.label.line.metrics, f64(top), f64(h))},
						clip = metal.Rect{f64(clip.left), f64(clip.top), f64(clip.width), f64(clip.height)},
					},
				)
			}
		}
	}
	build_marker_draws(v, scroll)
}

@(private)
current_stamp :: proc(v: ^View, p: Prepare_Params) -> Frame_Stamp {
	comp, comp_on := editor.engine_composition(v.eng)
	store := editor.engine_decor(v.eng)
	return Frame_Stamp {
		valid = true,
		params = p,
		revision = v.eng.revision,
		hm_revision = heightmap.revision(&v.eng.hm),
		scroll = v.eng.scroll_top,
		font_gen = v.font_gen,
		style_gen = v.style_gen,
		line_numbers = v.eng.line_numbers,
		syntax_gen = v.syntax.binding_gen,
		store_uid = store.uid,
		store_rev = store.revision,
		comp_on = comp_on,
		comp = comp,
		shape = editor.engine_cursor_shape(v.eng),
		vim_on = editor.engine_vim_enabled(v.eng),
	}
}

// True when committed geometry matches the engine and `p` exactly.
geometry_fresh :: proc(v: ^View, p: Prepare_Params) -> bool {
	return usable(v) && v.committed && !v.suspended && v.stamp.valid && v.stamp == current_stamp(v, p)
}

// True when the host must prepare and present again: presentation damage (exposure,
// a new drawable, a failed or pending frame), stale geometry for `p` (edit, scroll,
// resize, scale, font, style) or an adapter change (selection, caret, focus).
needs_redraw :: proc(v: ^View, p: Prepare_Params) -> bool {
	if !usable(v) {
		return false
	}
	return(
		v.present_dirty ||
		v.suspended ||
		v.syntax.refine || // approximate rows need another bounded advance

		!geometry_fresh(v, p) ||
		editor_scene.adapter_needs_redraw(&v.adapter, v.eng) \
	)
}

// Re-prepares with the most recent parameters.
refresh :: proc(v: ^View) -> Error {
	if v == nil || !v.ready || !v.want_set {
		return .Not_Prepared
	}
	return prepare(v, v.want)
}

@(private)
scale_matches :: proc(a, b: [2]f64) -> bool {
	return abs(a.x - b.x) <= 1e-9 * max(1.0, abs(b.x)) && abs(a.y - b.y) <= 1e-9 * max(1.0, abs(b.y))
}

// Encode background quads and CoreText sprites in one Metal render pass.
// Attachment zero must name the dedicated target. The pass clears the entire
// target. Gekko validates all sprites before opening the encoder. On error
// discard the command buffer. Report each successful token to frame_complete once.
encode :: proc(
	v: ^View,
	cmd: ^MTL.CommandBuffer,
	rpd: ^MTL.RenderPassDescriptor,
	target: ^MTL.Texture,
) -> (
	tok: Frame_Token,
	err: Error,
) {
	if v == nil || !v.ready {
		return {}, .Not_Ready
	}
	if !v.committed {
		return {}, .Not_Prepared
	}
	if v.suspended {
		return {}, .Suspended
	}
	r := v.renderer
	if r.state != .Ready || r.device == nil || !v.painter.ready {
		return {}, .Not_Ready
	}
	if cmd == nil || rpd == nil || target == nil {
		return {}, .Bad_Input
	}
	NS.scoped_autoreleasepool()
	defer if err != .None {
		invalidate(v)
	}
	device := r.device
	if cmd->device() != device || target->device() != device {
		return {}, .Target_Mismatch
	}
	usage := target->usage()
	if target->pixelFormat() != metal.PIXEL_FORMAT || target->sampleCount() != 1 || .RenderTarget not_in usage {
		return {}, .Target_Mismatch
	}
	if rpd->colorAttachments()->object(0)->texture() != target {
		return {}, .Target_Mismatch
	}
	w, h := int(target->width()), int(target->height())
	if w != v.pixels.x || h != v.pixels.y {
		return {}, .Stale_Target
	}
	scale, sok := text.scale_for_target(v.logical.x, v.logical.y, w, h)
	if !sok || !scale_matches(scale, v.scale) {
		return {}, .Stale_Target
	}
	if v.outstanding >= v.limits.max_pending {
		return {}, .Too_Many_Pending
	}
	// Project the committed scene into reusable quad storage.
	need := len(ui.window_commands(v.scene))
	if rerr := resize(&v.quads, need); rerr != nil {
		return {}, .Allocation
	}
	if bgn := overlay_bg_count(&v.ov); bgn > 0 {
		if rerr := reserve(&v.merged, need + bgn); rerr != nil {
			return {}, .Allocation
		}
	}
	n, perr := bridge.project(v.scene, v.quads[:])
	if perr != .None {
		return {}, .Encode
	}
	// The caret quad is located and reshaped on the adapter's own projection; decoration
	// quads are merged afterwards and can never be mistaken for it.
	scene := v.quads[:n]
	k := scene_prefix_quads(v, n)
	ci := -1
	if sel := editor.engine_selection(v.eng); sel.anchor == sel.head && v.adapter.caret_visible {
		if i := caret_quad_index(v, scene[k:]); i >= 0 {
			ci = k + i
		}
	}
	apply_caret_shape(v, scene)
	bg := scene
	if overlay_bg_count(&v.ov) > 0 {
		bg = splice_overlay(v, scene, k, ci)
	}
	if eerr := encode_interleaved(v, cmd, rpd, target, bg, v.ov.fg[:]); eerr != .None {
		return {}, eerr
	}
	v.frame_serial += 1
	v.outstanding += 1
	return Frame_Token{serial = v.frame_serial, damage = v.damage_gen}, .None
}

// Reports the GPU outcome of a token returned by encode (also call with ok = false
// when the host discards the buffer). A late completion cannot clear newer damage:
// presentation becomes clean only when the frame is still the latest and nothing has
// invalidated the view since it was encoded. A failure always requests a redraw; a
// presentation retry never replays an edit.
frame_complete :: proc(v: ^View, tok: Frame_Token, ok: bool) {
	if v == nil || !v.ready {
		return
	}
	if tok.serial == 0 || tok.serial > v.frame_serial {return}
	if v.outstanding > 0 {
		v.outstanding -= 1
	}
	if !ok {
		invalidate(v)
		return
	}
	if tok.serial > 0 && tok.serial == v.frame_serial && tok.damage == v.damage_gen {
		v.present_dirty = false
	}
}

// Frames encoded and not yet completed.
pending_frames :: proc(v: ^View) -> int {
	if v == nil {
		return 0
	}
	return v.outstanding
}

// ---- shaper callbacks over the exact retained lines ---------------------------

@(private)
latch :: proc(ctx: ^Shaper_Ctx, err: Error, terr: text.Error = .None) {
	if ctx.err == .None {
		ctx.err = err
		ctx.text_err = terr
	}
}

// The entry for `row` in the table this context is bound to, or nil. The row must be
// a member of the table, belong to the live engine revision and have exactly the
// source bytes the callback received.
@(private)
ctx_entry :: proc(ctx: ^Shaper_Ctx, row: uint, src: string) -> ^Row_Entry {
	if ctx == nil || !ctx.active || ctx.eng == nil || row < ctx.first {
		return nil
	}
	slot := row - ctx.first
	if slot >= uint(len(ctx.table)) {
		return nil
	}
	e := ctx.table[slot]
	if e == nil || !e.line.ready || e.row != row || e.generation != ctx.eng.revision {
		return nil
	}
	if entry_source(e) != src {
		return nil
	}
	return e
}

shaper_measure :: proc(user: rawptr, row: uint, src: string, offset: uint) -> (x: f32, ok: bool) {
	ctx := (^Shaper_Ctx)(user)
	if ctx == nil {
		return 0, false
	}
	ctx.calls += 1
	if ctx.fail_at > 0 && ctx.calls == ctx.fail_at {
		latch(ctx, .Callback)
		return 0, false
	}
	e := ctx_entry(ctx, row, src)
	if e == nil || offset > uint(len(src)) {
		latch(ctx, .Callback)
		return 0, false
	}
	d := display_of_source(&e.dmap, int(offset))
	c, err := text.caret_at(&e.line, d, .Primary)
	if err != .None || !text.finite(c.x) || abs(c.x) > f64(max(f32)) {
		latch(ctx, .Callback, err)
		return 0, false
	}
	return f32(c.x), true
}

shaper_hit :: proc(user: rawptr, row: uint, src: string, x: f32) -> (offset: uint, ok: bool) {
	ctx := (^Shaper_Ctx)(user)
	if ctx == nil {
		return 0, false
	}
	e := ctx_entry(ctx, row, src)
	if e == nil || math.is_nan(x) || math.is_inf(x) {
		latch(ctx, .Callback)
		return 0, false
	}
	c, err := text.hit_test(&e.line, f64(x))
	if err != .None {
		latch(ctx, .Callback, err)
		return 0, false
	}
	off := source_of_display(&e.dmap, c.byte_offset)
	if !is_scalar_boundary(src, off) {
		latch(ctx, .Callback)
		return 0, false
	}
	return uint(off), true
}
