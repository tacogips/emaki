#+build darwin
package chart_view

// painter_prepare: stage one frame. Everything the pass needs (instance records, prepared
// paths, text sprites, ordered spans) is built before any encoder is opened and published
// only when the whole build succeeds. The chart is read through its scene, which borrows
// chart storage only during this call: no chart pointer, temporary string or borrowed slice
// survives into encoding.

import "core:mem"
import charts "../charts"
import gm "../../vendor/gekko/metal"
import paths "../../vendor/gekko/paths"
import gtext "../../vendor/gekko/text"
import MTL "vendor:darwin/Metal"
import NS "core:sys/darwin/Foundation"
import ci "interaction"

MAX_TARGET_AXIS :: 16384

// Scene_Input is everything one frame shows. The slices are borrowed only during
// painter_prepare. A zero clip means the whole viewport. `content_rev` must change whenever
// the host changes fills, texts or gauges, so an unchanged frame can be served again.
Scene_Input :: struct {
	chart:          ^ci.Chart, // nil: gauges and decorations only
	background:     ci.Hsla,
	has_background: bool,
	clip:           charts.Rect2,
	content_rev:    u64,
	fills:          []Fill_Item,
	texts:          []Text_Item,
	donuts:         []Donut_Item,
	quotas:         []Quota_Item,
}

@(private)
life_status :: proc(r: Life_Result) -> Status {
	switch r {
	case .Ok:
		return .Ok
	case .Stale, .Wrong_Owner:
		return .Stale
	case .Wrong_Phase, .Protocol:
		return .Protocol
	case .Busy:
		return .Busy
	case .Closed:
		return .Closed
	case .Overflow:
		return .Overflow
	case .Bad_Argument:
		return .Bad_Argument
	}
	return .Protocol
}

@(private)
target_valid :: proc(t: paths.Target) -> bool {
	ok_f :: proc(v: f64) -> bool {
		return v > 0 && v < 1.0e9
	}
	return t.pixels.x > 0 && t.pixels.y > 0 && t.pixels.x <= MAX_TARGET_AXIS && t.pixels.y <= MAX_TARGET_AXIS && ok_f(t.logical.x) && ok_f(t.logical.y)
}

// painter_prepare reserves the one frame generation, stages `in_` for `target` (logical
// points and actual attachment pixels) and returns the token that encode, discard and
// retirement must present. On failure nothing is published, the generation is retired as a
// failed stage and the same call can be repeated. Busy means the previous frame is still
// in flight; the host defers and retries after reconciling.
painter_prepare :: proc(p: ^Painter, in_: Scene_Input, target: paths.Target) -> (tok: Token, st: Status) {
	if p == nil || !p.ready {
		return {}, .Not_Ready
	}
	if !target_valid(target) {
		return {}, .Zero_Target
	}
	t, r := life_reserve(&p.life)
	if r != .Ok {
		return {}, life_status(r)
	}
	st = stage_frame(p, in_, target)
	if st != .Ok {
		frame_reset(p)
		life_stage_failed(&p.life, t)
		p.stats.stage_failures += 1
		return {}, st
	}
	life_staged(&p.life, t)
	return t, .Ok
}

@(private = "file")
stage_frame :: proc(p: ^Painter, in_: Scene_Input, target: paths.Target) -> Status {
	f := &p.frame
	lw, lh := target.logical.x, target.logical.y

	sc: ^ci.Scene
	if in_.chart != nil {
		s, cst := ci.chart_scene(in_.chart)
		if p.measure.failed {
			// Reinstall the measurer: it invalidates the chart's cached bad metrics.
			painter_attach(p, in_.chart)
			return .Measure_Failed
		}
		if cst != .Ok || s == nil || !s.valid {
			if cst == .Allocation_Failed {
				return .Allocation_Failed
			}
			return .Chart_Failed
		}
		sc = s
	}

	full := gm.Rect{0, 0, lw, lh}
	clip := full
	if in_.clip.width > 0 && in_.clip.height > 0 {
		clip = clip_isect(rect_of(in_.clip), full)
	}
	key := Frame_Key {
		chart       = uintptr(in_.chart),
		content_rev = in_.content_rev,
		logical     = target.logical,
		pixels      = target.pixels,
		clip        = {f32(clip.x), f32(clip.y), f32(clip.width), f32(clip.height)},
		background  = in_.background,
		has_bg      = in_.has_background,
	}
	if sc != nil {
		key.scene_rev = sc.revision
	}
	// A latched measurement failure forbids reuse: the cached frame holds zero-width text.
	if f.key_valid && f.key == key && f.target == target && !p.measure.failed {
		p.stats.prepares += 1
		p.stats.reuses += 1
		return .Ok
	}

	frame_reset(p)
	scale, ok := gtext.scale_for_target(lw, lh, target.pixels.x, target.pixels.y)
	if !ok {
		return .Zero_Target
	}
	f.target = target
	f.scale = scale
	b := B {
		p     = p,
		f     = f,
		c     = in_.chart,
		lw    = lw,
		lh    = lh,
		w     = target.pixels.x,
		h     = target.pixels.y,
		scale = scale,
		clip  = clip,
	}
	if in_.chart != nil {
		b.theme = ci.chart_theme(in_.chart)
	}

	if in_.has_background {
		// The background obeys the caller's sub-viewport, like every other fill.
		b_fill(&b, 0, 0, lw, lh, clip, rgba_of(in_.background))
	}
	for it in in_.fills {
		draw_fill(&b, it)
	}
	for it in in_.texts {
		draw_text_item(&b, it)
	}
	for it in in_.donuts {
		draw_donut(&b, it)
	}
	for it in in_.quotas {
		draw_quota(&b, it)
	}
	if sc != nil {
		draw_chart(&b, sc)
	}
	// A measurement failure anywhere in the build (quota readouts, X labels, truncation,
	// wrapped tooltip text) answered zero widths: the scene is rejected before it is
	// published, whatever secondary error it caused. The measurer is reinstalled, which
	// invalidates the chart's cached metrics, so the same call can be repeated.
	if p.measure.failed {
		if in_.chart != nil {
			painter_attach(p, in_.chart)
		} else {
			p.measure.failed = false
		}
		return .Measure_Failed
	}
	if b.err != .Ok {
		return b.err
	}
	if st := upload_instances(p); st != .Ok {
		return st
	}

	if in_.chart != nil {
		cs := ci.chart_stats(in_.chart)
		p.stats.rows_visited = cs.rows_visited
		p.stats.columns = cs.columns
	}
	p.stats.instances = u64(len(f.inst))
	p.stats.spans = u64(len(f.spans))
	p.stats.prepares += 1
	f.key = key
	f.key_valid = true
	return .Ok
}

// Copies the staged records into the persistent shared buffer, growing it (by doubling)
// only when too small. The one frame is not in flight here, so the old buffer is free.
@(private = "file")
upload_instances :: proc(p: ^Painter) -> Status {
	f := &p.frame
	n := len(f.inst)
	if n == 0 {
		return .Ok
	}
	if n > MAX_INSTANCES_LIMIT {
		return .Overflow // cannot happen under painter_init's bound; kept as the last guard
	}
	bytes := n * size_of(gm.Quad_Constants)
	if f.buf == nil || f.buf_bytes < bytes {
		device := p.renderer.device
		limit := int(device->maxBufferLength())
		if bytes > limit {
			return .Limit
		}
		doubled := f.buf_bytes > max(int) / 2 ? max(int) : f.buf_bytes * 2
		want := max(bytes, doubled, 4096)
		want = min(want, limit)
		NS.scoped_autoreleasepool()
		nb := device->newBufferWithLength(NS.UInteger(want), MTL.ResourceOptions{})
		if nb == nil {
			return .Metal_Failed
		}
		if f.buf != nil {
			f.buf->release()
		}
		f.buf = nb
		f.buf_bytes = want
		p.stats.buffer_creations += 1
	}
	contents := f.buf->contents()
	if contents == nil {
		return .Metal_Failed
	}
	mem.copy(contents, raw_data(f.inst), bytes)
	p.stats.buffer_uploads += 1
	p.stats.uploaded_bytes += u64(bytes)
	return .Ok
}
