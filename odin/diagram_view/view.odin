#+build darwin
package emaki_diagram_view

import "base:runtime"
import dg "../diagram"
import metal "../../vendor/gekko/metal"
import paths "../../vendor/gekko/paths"
import text "../../vendor/gekko/text"
import NS "core:sys/darwin/Foundation"
import MTL "vendor:darwin/Metal"

// Ownership
//   borrowed (must outlive the view): the ready metal.Renderer and both painters, which
//     must have been created from that renderer. Input slices and strings are read only
//     during `view_prepare`.
//   owned: the scene (paint index, sidecar copy), the published generation, retired
//     generations still referenced by submissions, and the sprite cache.
//   thread: the host serializes `view_prepare`, `view_encode`, `view_submission_done` and
//     `view_destroy`. Nothing here waits for the GPU, reads back or creates a pipeline.
View :: struct {
	allocator:    runtime.Allocator,
	renderer:     ^metal.Renderer,
	path_painter: ^paths.Painter,
	text_painter: ^text.Painter,
	limits:       Limits,
	scene:        ^Scene,
	current:      ^Frame,
	retired:      [dynamic]^Frame,
	cache:        map[string]^Sprite_Rec,
	cache_bytes:  u64,
	generation:   u64,
	stats:        Stats,
	ready:        bool,
}

view_init :: proc(
	v: ^View,
	renderer: ^metal.Renderer,
	path_painter: ^paths.Painter,
	text_painter: ^text.Painter,
	allocator := context.allocator,
) -> Error {
	if v == nil || v.ready {return .Bad_Input}
	v^ = {}
	if renderer == nil || renderer.state != .Ready || renderer.device == nil {return .Not_Ready}
	if path_painter == nil || !path_painter.ready || path_painter.renderer != renderer {return .Not_Ready}
	if text_painter == nil || !text_painter.ready || text_painter.renderer != renderer || text_painter.pipeline == nil {return .Not_Ready}
	v.allocator = allocator
	v.renderer = renderer
	v.path_painter = path_painter
	v.text_painter = text_painter
	v.limits = DEFAULT_LIMITS
	v.retired = make([dynamic]^Frame, 0, DEFAULT_LIMITS.generations + 1, allocator)
	v.cache = make(map[string]^Sprite_Rec, allocator)
	v.ready = true
	return .None
}

// Releases every owned object. The host must have received completion for every
// outstanding submission first; this never waits.
view_destroy :: proc(v: ^View) {
	if v == nil || !v.ready {return}
	if v.current != nil {frame_destroy(v.current)}
	for f in v.retired {
		frame_destroy(f)
	}
	for k, r in v.cache {
		rec_release(r)
		delete(k, v.allocator)
	}
	delete(v.cache)
	delete(v.retired)
	if v.scene != nil {
		scene_destroy(v.scene)
		free(v.scene, v.allocator)
	}
	v^ = {}
}

@(private)
view_usable :: proc(v: ^View) -> bool {
	if v == nil || !v.ready || v.renderer == nil {return false}
	r := v.renderer
	if r.state != .Ready || r.device == nil || r.queue == nil {return false}
	if v.path_painter == nil || !v.path_painter.ready || v.path_painter.renderer != r {return false}
	if v.text_painter == nil || !v.text_painter.ready || v.text_painter.renderer != r || v.text_painter.pipeline == nil {return false}
	return true
}

@(private)
reap_retired :: proc(v: ^View) {
	i := 0
	for i < len(v.retired) {
		if v.retired[i].in_flight <= 0 {
			frame_destroy(v.retired[i])
			ordered_remove(&v.retired, i)
		} else {
			i += 1
		}
	}
}

@(private)
validate_input :: proc(in_: ^Prepare_Input) -> Error {
	if in_ == nil || in_.doc == nil || in_.catalog == nil {return .Bad_Input}
	t := in_.target
	if t.pixels.x < 1 || t.pixels.y < 1 {return .Bad_Input}
	if !dg.is_finite(t.logical.x) || !dg.is_finite(t.logical.y) || !(t.logical.x > 0) || !(t.logical.y > 0) {return .Bad_Input}
	if !dg.is_finite(in_.origin.x) || !dg.is_finite(in_.origin.y) {return .Bad_Input}
	if !dg.is_finite(in_.size.x) || !dg.is_finite(in_.size.y) || !(in_.size.x > 0) || !(in_.size.y > 0) {return .Bad_Input}
	c := in_.clip
	if !dg.is_finite(c.x) || !dg.is_finite(c.y) || !dg.is_finite(c.width) || !dg.is_finite(c.height) {return .Bad_Input}
	if !dg.is_finite(c.x + c.width) || !dg.is_finite(c.y + c.height) || c.width < 0 || c.height < 0 {return .Bad_Input}
	z := in_.camera.zoom
	if z < dg.MIN_ZOOM || z > dg.MAX_ZOOM {return .Bad_Input}
	return .None
}

@(private)
frame_key_of :: proc(v: ^View, in_: ^Prepare_Input) -> Frame_Key {
	return Frame_Key {
		scene_revision = in_.scene_revision,
		overlay_revision = in_.overlay_revision if in_.overlay != nil else 0,
		camera = in_.camera,
		origin = in_.origin,
		size = in_.size,
		clip = in_.clip,
		logical = in_.target.logical,
		pixels = in_.target.pixels,
		device = device_of(v.renderer),
		has_overlay = in_.overlay != nil,
	}
}

@(private)
scene_matches :: proc(s: ^Scene, in_: ^Prepare_Input) -> bool {
	if s == nil || s.revision != in_.scene_revision {return false}
	want := in_.scene_id
	if len(want) == 0 {want = dg.doc_default_scene_id(in_.doc)}
	return s.scene_id == want && s.n_elements == len(in_.doc.elements) && s.n_connectors == len(in_.doc.connectors)
}

// Prepares one generation and publishes it with a single owner swap. Unchanged inputs
// (same revisions, camera, origin, clip, target and device) perform no work at all. On any
// error the candidate, its new cache entries and a candidate scene are released and the
// published generation and the cache are exactly as before.
view_prepare :: proc(v: ^View, in_: ^Prepare_Input) -> Error {
	if !view_usable(v) {return .Not_Ready}
	if e := validate_input(in_); e != .None {return e}
	reap_retired(v)
	key := frame_key_of(v, in_)
	if v.current != nil && v.current.key == key && scene_matches(v.scene, in_) {
		v.stats.reuses += 1
		return .None
	}
	live := len(v.retired)
	if v.current != nil {live += 1}
	if live + 1 > v.limits.generations {return .Busy}
	// Reserve before building so the publish step below can never allocate or fail, even if
	// the caller raised `limits.generations` after init.
	if reserve(&v.retired, v.limits.generations + 1) != nil {return .Allocation}

	scene := v.scene
	cand_scene: ^Scene
	if !scene_matches(v.scene, in_) {
		cand_scene = new(Scene, v.allocator)
		if cand_scene == nil {return .Allocation}
		if e := scene_build(cand_scene, in_, v.limits, v.allocator); e != .None {
			scene_destroy(cand_scene)
			free(cand_scene, v.allocator)
			v.stats.rejected += 1
			return e
		}
		v.stats.scene_builds += 1
		scene = cand_scene
	}
	frame, ferr := frame_build(v, scene, in_, key)
	if ferr != .None {
		if cand_scene != nil {
			scene_destroy(cand_scene)
			free(cand_scene, v.allocator)
		}
		v.stats.rejected += 1
		return ferr
	}
	v.stats.prepares += 1

	// Publish: nothing below can fail.
	if cand_scene != nil {
		old_scene := v.scene
		v.scene = cand_scene
		if old_scene != nil {
			scene_destroy(old_scene)
			free(old_scene, v.allocator)
		}
	}
	v.generation = frame.generation
	old := v.current
	v.current = frame
	if old != nil {
		if old.in_flight <= 0 {
			frame_destroy(old)
		} else {
			append(&v.retired, old) // capacity reserved above; cannot allocate
		}
	}
	evict_cache(v)
	v.stats.published += 1
	return .None
}

// Drops cache entries not requested by the generation just published. Frames that still
// reference them keep them alive through their own references.
@(private)
evict_cache :: proc(v: ^View) {
	stale := make([dynamic]string, 0, 0, v.allocator)
	defer delete(stale)
	for k, r in v.cache {
		if r.used < v.generation {
			if _, aerr := append(&stale, k); aerr != nil {break}
		}
	}
	for k in stale {
		dk, dv := delete_key(&v.cache, k)
		if dv != nil {
			v.cache_bytes -= min(v.cache_bytes, dv.bytes)
			rec_release(dv)
			delete(dk, v.allocator)
		}
	}
}

// Rechecks every range, sprite, scissor and device of a generation without touching any
// encoder. Used at publication and again before the first encoder setter.
validate_frame :: proc(v: ^View, f: ^Frame) -> Error {
	if f == nil {return .Not_Ready}
	device := device_of(v.renderer)
	if f.device != device || device == nil {return .Stale}
	w, h := f.target.pixels.x, f.target.pixels.y
	q, d, s: int
	for sp in f.spans {
		if sp.count < 1 {return .Bad_Input}
		switch sp.kind {
		case .Quads:
			if sp.first != q || u64(sp.first) + u64(sp.count) > u64(len(f.quads)) {return .Bad_Input}
			q += sp.count
		case .Paths:
			if sp.first != d || u64(sp.first) + u64(sp.count) > u64(len(f.draws)) {return .Bad_Input}
			d += sp.count
		case .Sprites:
			if sp.first != s || u64(sp.first) + u64(sp.count) > u64(len(f.sprites)) {return .Bad_Input}
			s += sp.count
		}
	}
	if q != len(f.quads) || d != len(f.draws) || s != len(f.sprites) {return .Bad_Input}
	for op in f.sprites {
		rec := op.rec
		if rec == nil || !rec.sprite.ready || rec.sprite.texture == nil {return .Stale}
		if rec.sprite.device != device {return .Stale}
		sc := op.scissor
		if !(0 <= sc[0] && sc[0] < sc[2] && sc[2] <= w && 0 <= sc[1] && sc[1] < sc[3] && sc[3] <= h) {return .Bad_Input}
		if op.consts.size.x != i32(rec.sprite.width) || op.consts.size.y != i32(rec.sprite.height) {return .Bad_Input}
	}
	return .None
}

// Encodes the published generation into the host's active encoder. The attachment must be
// the single-sample BGRA8Unorm target of `target` with the full viewport and default raster
// state. Everything is verified before the first setter. The encoder is never opened,
// ended, retained or submitted; bindings are left dirty and the scissor is restored to the
// full target. A generation with no work touches nothing and returns a nil submission.
view_encode :: proc(v: ^View, enc: ^MTL.RenderCommandEncoder, target: paths.Target) -> (sub: Submission, err: Error) {
	if !view_usable(v) {return {}, .Not_Ready}
	f := v.current
	if f == nil {return {}, .Not_Ready}
	if enc == nil {return {}, .Bad_Input}
	if f.target != target {return {}, .Stale}
	if enc->device() != v.renderer.device {return {}, .Metal}
	if e := validate_frame(v, f); e != .None {return {}, e}
	if len(f.spans) == 0 {return {}, .None}
	if perr := paths.validate_draws(v.path_painter, target, f.draws[:]); perr != .None {return {}, to_error_paths(perr)}

	w, h := target.pixels.x, target.pixels.y
	full := MTL.ScissorRect{x = 0, y = 0, width = NS.UInteger(w), height = NS.UInteger(h)}
	enc->setScissorRect(full)
	for sp in f.spans {
		switch sp.kind {
		case .Quads:
			metal.emit_quads(v.renderer, enc, target.logical, target.pixels, f.quads[sp.first:sp.first + sp.count], nil)
		case .Paths:
			if perr := paths.emit_paths(v.path_painter, enc, target, f.draws[sp.first:sp.first + sp.count]); perr != .None {
				// Cannot happen after the whole-array validation; report it faithfully.
				enc->setScissorRect(full)
				return {}, to_error_paths(perr)
			}
		case .Sprites:
			enc->setRenderPipelineState(v.text_painter.pipeline)
			for i in sp.first ..< sp.first + sp.count {
				op := &f.sprites[i]
				bytes := ([^]byte)(&op.consts)[:size_of(text.Sprite_Constants)]
				enc->setVertexBytes(bytes, 0)
				enc->setFragmentTexture(op.rec.sprite.texture, 0)
				enc->setScissorRect(
					MTL.ScissorRect {
						x = NS.UInteger(op.scissor[0]),
						y = NS.UInteger(op.scissor[1]),
						width = NS.UInteger(op.scissor[2] - op.scissor[0]),
						height = NS.UInteger(op.scissor[3] - op.scissor[1]),
					},
				)
				enc->drawPrimitives(.TriangleStrip, 0, 4)
			}
			// Never leave a per-sprite scissor active for the next span (quads never set one,
			// and an all-invisible path span issues no setters).
			enc->setScissorRect(full)
		}
	}
	enc->setScissorRect(full)
	f.in_flight += 1
	v.stats.encodes += 1
	return Submission{frame = f}, .None
}

// Tells the view that the host learned the submission completed. Retired generations with
// no outstanding submission are released here, never by waiting.
view_submission_done :: proc(v: ^View, sub: Submission) {
	if v == nil || !v.ready || sub.frame == nil {return}
	sub.frame.in_flight -= 1
	reap_retired(v)
}

// Items of the published generation, for tests and telemetry.
view_item_count :: proc(v: ^View) -> int {
	if v == nil || v.current == nil {return 0}
	return v.current.items
}

// ---------------------------------------------------------------------------------------
// Interaction helpers.
// ---------------------------------------------------------------------------------------

// Pointer to selection handle. Removes the canvas origin, inverts the camera
// (`camera_screen_to_world_f64`) and delegates to `hit_selection_handles` with the displayed
// adjustments. The 8 point hit radius, lock guard and adjustment / rotate / resize
// precedence belong to that procedure and do not depend on the painted size.
pick_handle :: proc(el: ^dg.Element, adjust: []dg.Evaluated_Handle, camera: dg.Diagram_Camera, origin, pointer: [2]f64) -> dg.Selection_Hit {
	wx, wy := dg.camera_screen_to_world_f64(camera, pointer.x - origin.x, pointer.y - origin.y)
	return dg.hit_selection_handles(el, adjust, dg.camera_zoom_f64(camera), wx, wy)
}

// Screen centers of the painted handles: eight resize squares and the rotate square.
handle_screen_centers :: proc(el: ^dg.Element, camera: dg.Diagram_Camera, origin: [2]f64) -> (resize: [8][2]f64, rotate: [2]f64) {
	pj := Projection{origin, camera, dg.camera_zoom_f64(camera)}
	hs := dg.selection_handles_world(el, pj.zoom)
	for p, i in hs.resize {
		q := project(&pj, p.x, p.y)
		resize[i] = {q.x, q.y}
	}
	r := project(&pj, hs.rotate.x, hs.rotate.y)
	return resize, {r.x, r.y}
}
