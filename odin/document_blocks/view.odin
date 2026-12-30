#+build darwin
package document_blocks

// The binding of Blocks to one (Surface, host lifetime, source epoch) and the hooks the
// Surface calls. A different triple drops all state before anything is drawn.

import pl "./players"
import native "../document_host/native"
import dh "../document_host"
import d "../drawing"
import dv "../drawing_view"
import eh "../element_host"
import rich "../rich"
import ri "../rich_images"
import gpu "../../vendor/gekko/gpu"
import paths "../../vendor/gekko/paths"
import gimg "../../vendor/gekko/images"
import gtext "../../vendor/gekko/text"
import ui "../../vendor/gekko/ui"

@(private)
CANVAS_BAR :: 24.0

@(private)
hook_begin :: proc(user: rawptr, s: ^native.Surface) {
	b := (^Blocks)(user)
	if b == nil || b.self != b || s == nil || s.draw.sequence != 0 {return}
	snap, ok := dh.snapshot(s.host)
	life := dh.lifetime(s.host)
	if !ok || life == 0 {return}
	if b.bound && (b.surface != s || b.lifetime != life || b.epoch != snap.source_epoch) {
		drop_view(b)
		release_gpu(b)
		b.bound = false
	}
	// No draw is outstanding on s: the previous command is terminal or was discarded.
	retire_drawings(b)
	if b.renderer != nil && b.renderer != s.renderer {release_painters(b)}
	fresh := !b.bound
	if fresh {
		b.surface, b.lifetime, b.epoch, b.bound = s, life, snap.source_epoch, true
		b.rev += 1
		_ = pl.replace(&b.pool, b.rev)
		if staged, present := b.staged.?; present {
			staged := staged
			free_canvases(b, &b.current)
			delete(b.current)
			b.current = staged
			b.staged = nil
		}
	}
	elements, els_ok := dh.rich_elements(s.host)
	if !els_ok {return}
	if fresh {report_keys(b, elements)}
	for v in b.videos {v.visible = false}
	for src in b.sources {
		src.seen = false
		src.slot = 0
	}
	ri.begin_view(&b.images)
	playable := make([dynamic]u64, b.allocator)
	defer delete(playable)
	for raw in s.pub_raw {
		el, found := element_of(elements, raw.id)
		if !found {continue}
		#partial switch media in el.media {
		case rich.Image:
			source_use(b, media.src)
		case rich.Video:
			v := video_record(b, el.id, media.src)
			if v != nil {
				v.visible = true
				if v.refusal == .None && v.failure == .None {
					if _, err := append(&playable, el.id); err != nil {continue}
				}
			}
			if media.poster.present && len(media.poster.value) > 0 {source_use(b, media.poster.value)}
		}
	}
	sources_leave(b)
	rasters_leave(b, s)
	apply(b, pl.reconcile(&b.pool, playable[:]))
}

@(private)
element_of :: proc(elements: []rich.Rich_Element, id: u64) -> (rich.Rich_Element, bool) {
	for el in elements {
		if el.id == id {return el, true}
	}
	return {}, false
}

// Dispose before Start, so a player never takes a slot that is still being released.
@(private)
apply :: proc(b: ^Blocks, effects: [pl.MAX_PLAYERS]pl.Effect) {
	for e, i in effects {
		if e == .Dispose {player_dispose(b, i)}
	}
	for e, i in effects {
		if e == .Start {player_start(b, i)}
	}
}

// Join every Draining player. False: a join timed out and everything it reaches is kept.
@(private)
join_all :: proc(b: ^Blocks) -> bool {
	done := true
	for i in 0 ..< pl.MAX_PLAYERS {
		if b.pool.players[i].phase == .Draining && !player_join(b, i, true) {done = false}
	}
	return done
}

// All view state of the bound triple: players, requests, sources, records and rasters.
// Draining players stay until joined.
@(private)
drop_view :: proc(b: ^Blocks) {
	b.pan = {}
	b.rev += 1
	apply(b, pl.replace(&b.pool, b.rev))
	for src in b.sources {source_free(b, src)}
	clear(&b.sources)
	for v in b.videos {
		delete(v.src, b.allocator)
		free(v, b.allocator)
	}
	clear(&b.videos)
	for len(b.rasters) > 0 {drop_raster(b, len(b.rasters) - 1)}
	b.reported = false
}

@(private)
retire_drawings :: proc(b: ^Blocks) {
	for x in b.drawings {
		if x.submission.frame != nil {
			_ = dv.frame_done(x.submission)
			x.submission = {}
		}
		_ = dv.frame_destroy(&x.frame)
		free(x, b.allocator)
	}
	clear(&b.drawings)
}

@(private)
release_painters :: proc(b: ^Blocks) {
	if b.renderer == nil {return}
	gtext.painter_destroy(&b.text)
	paths.painter_destroy(&b.paths)
	gimg.painter_destroy(&b.pixels)
	b.text, b.paths, b.pixels = {}, {}, {}
	b.renderer = nil
}

// Every GPU object, before the renderer can go away.
@(private)
release_gpu :: proc(b: ^Blocks) {
	retire_drawings(b)
	for len(b.rasters) > 0 {drop_raster(b, len(b.rasters) - 1)}
	for &p in b.players {release_texture(b, &p.texture)}
	for &item in b.images.items {
		if item.texture != nil {b.released += 1}
	}
	b.uploads += b.images.uploads
	ri.destroy(&b.images)
	release_painters(b)
}

@(private)
release_texture :: proc(b: ^Blocks, texture: ^^gpu.Texture) {
	if texture^ == nil {return}
	gpu.release_texture(texture)
	b.released += 1
}

@(private)
hook_detach :: proc(user: rawptr, s: ^native.Surface) {
	b := (^Blocks)(user)
	if b == nil || b.self != b {return}
	if b.bound && b.surface == s {
		drop_view(b)
		release_gpu(b)
		b.bound = false
		b.surface = nil
	}
	if b.attached == s {b.attached = nil}
}

@(private)
hook_turn :: proc(user: rawptr) -> (redraw, again: bool) {
	b := (^Blocks)(user)
	if b == nil || b.self != b {return}
	for src in b.sources {
		if !src.requested {continue}
		source_poll(b, src)
		if src.requested {again = true} else {redraw = true}
	}
	for i in 0 ..< pl.MAX_PLAYERS {
		#partial switch b.pool.players[i].phase {
		case .Live:
			r, a := player_turn(b, i)
			redraw ||= r
			again ||= a
		case .Draining:
			// A freed slot may serve a waiting video at the next begin.
			if player_join(b, i) {redraw = true} else {again = true}
		}
	}
	return
}

@(private)
report_keys :: proc(b: ^Blocks, elements: []rich.Rich_Element) {
	b.reported = false
	if !b.has_host {return}
	keys := make([dynamic]eh.Key, b.allocator)
	defer delete(keys)
	for el in elements {
		custom, ok := el.media.(rich.Custom)
		if !ok || len(custom.kind) == 0 {continue}
		if _, err := append(&keys, eh.Key{el.id, custom.kind, custom.payload}); err != nil {return}
	}
	b.reported = eh.report(b.registry, b.host, b.rev, keys[:]) == .None
}

@(private)
panel_rect :: proc(x, y, w, h: i32) -> gpu.Rect {
	return {f64(x), f64(y), f64(w), f64(h)}
}

// The first visible media under the point, with its unclipped geometry.
@(private)
media_at :: proc(b: ^Blocks, s: ^native.Surface, x, y: f64) -> (el: rich.Rich_Element, slot, clip: gpu.Rect, ok: bool) {
	if b == nil || b.self != b || !b.bound || b.surface != s {return}
	snap, live := dh.snapshot(s.host)
	if !live || snap.source_epoch != b.epoch || dh.lifetime(s.host) != b.lifetime {return}
	elements, ready := dh.rich_elements(s.host)
	if !ready {return}
	for published in s.pub_clip {
		clip = panel_rect(published.rect.x, published.rect.y, published.rect.w, published.rect.h)
		if !ui.area_contains(clip, x, y) {continue}
		slot = clip
		for raw in s.pub_raw {
			if raw.id == published.id {slot = panel_rect(raw.rect.x, raw.rect.y, raw.rect.w, raw.rect.h); break}
		}
		el, ok = element_of(elements, published.id)
		return
	}
	return
}

@(private)
hook_press :: proc(user: rawptr, s: ^native.Surface, x, y: f64) -> bool {
	b := (^Blocks)(user)
	el, slot, clip, ok := media_at(b, s, x, y)
	if !ok {return false}
	#partial switch media in el.media {
	case rich.Video:
		return video_press(b, el.id, slot, clip, x, y)
	case rich.Canvas:
		minus := gpu.Rect{slot.x + slot.width - 2 * CANVAS_BAR, slot.y, CANVAS_BAR, CANVAS_BAR}
		plus := gpu.Rect{slot.x + slot.width - CANVAS_BAR, slot.y, CANVAS_BAR, CANVAS_BAR}
		step: f32
		if ui.area_contains(minus, x, y) {step = -0.2} else if ui.area_contains(plus, x, y) {step = 0.2} else {return false}
		doc := canvas_for(b, media.canvas_id, media.title)
		if doc == nil {return false}
		return d.set_zoom(&doc.camera, doc.camera.zoom + step) == .None
	}
	return false
}
