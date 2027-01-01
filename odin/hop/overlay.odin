#+build darwin
package hop

// Metal label overlay. After metalview.encode stores the editor, a second
// Load/Store render pass on the SAME target and command buffer draws a contrasting
// badge per live target plus its remaining (untyped) suffix, using Gekko text.
// (Gekko's encode_composite clears the attachment and would erase the editor.)
//
// Positions come from Target.x (measured at scan time with text.caret_at on the
// view's own retained row line) and the same f32 row band metalview uses:
// content.top + (heightmap.line_top - scroll), heightmap.text_height. Badges and
// glyphs are clipped to the row's intersection with content, viewport and target.
// Targets are drawn farthest first, so the nearest wins any overlap.
//
// Resources: sprites live in a controller-owned cache (suffix text -> line +
// sprite) keyed to the prepared scale and font. A cache reset retires sprites and
// frees them only when no encoded frame is outstanding, so a cancel or a rebuild
// never frees a sprite a submitted frame still references.

import controls "../controls"
import measure "../controls/measure"
import "base:runtime"
import "core:strings"
import "core:unicode/utf8"
import mv "../metalview"
import gpu "../../vendor/gekko/gpu"
import text "../../vendor/gekko/text"
import ui "../../vendor/gekko/ui"
import NS "core:sys/darwin/Foundation"

MAX_GLYPHS :: 8192

Overlay_Quad :: gpu.Quad
Overlay_Rect :: gpu.Rect

Style :: struct {
	fill:  [4]f32, // badge background, straight RGBA
	text:  [4]f32, // label ink, straight RGBA
	pad_x: f32, // horizontal badge padding in points
	pad_y: f32,
}

style_default :: proc() -> Style {
	return Style{fill = {1, 0.82, 0.1, 1}, text = {0, 0, 0, 1}, pad_x = 2, pad_y = 1}
}

style_valid :: proc(s: Style) -> bool {
	for x in s.fill {
		if !(x >= 0 && x <= 1) {
			return false
		}
	}
	for x in s.text {
		if !(x >= 0 && x <= 1) {
			return false
		}
	}
	return s.pad_x >= 0 && s.pad_x <= 64 && s.pad_y >= 0 && s.pad_y <= 64
}

// One shaped, uploaded label suffix. Heap allocated so `line` keeps its address.
Glyph :: struct {
	key:    string, // owned
	line:   text.Line,
	sprite: text.Sprite,
}

glyph_free :: proc(g: ^Glyph, allocator: runtime.Allocator) {
	if g == nil {
		return
	}
	text.sprite_destroy(&g.sprite)
	text.line_destroy(&g.line)
	if len(g.key) > 0 {
		delete(g.key, allocator)
	}
	free(g, allocator)
}

// Waits until every earlier submission on the renderer queue completed.
@(private)
overlay_drain :: proc(c: ^Controller) -> bool {
	if c.outstanding == 0 {return true}
	if !gpu.drain(c.view.renderer) {return false}
	c.outstanding = 0
	return true
}

@(private)
free_retired_if_idle :: proc(c: ^Controller) {
	if c.outstanding > 0 {
		return
	}
	for g in c.retired {
		glyph_free(g, c.allocator)
	}
	clear(&c.retired)
}

// Moves every cached sprite to the retired list.
@(private)
retire_all :: proc(c: ^Controller) -> Error {
	if len(c.glyphs) == 0 {
		return .None
	}
	if rerr := reserve(&c.retired, len(c.retired) + len(c.glyphs)); rerr != nil {
		return .Allocation
	}
	for g in c.glyphs {
		append(&c.retired, g)
	}
	clear(&c.glyphs)
	free_retired_if_idle(c)
	return .None
}

// Drops the cache when the raster key (scale, font) changed.
@(private)
cache_sync :: proc(c: ^Controller) -> Error {
	v := c.view
	size := mv.view_font_size(v)
	if c.cache_set && c.cache_scale == v.scale && c.cache_font == v.font_gen && c.cache_size == size {
		return .None
	}
	// This cache holds only the current family. Publish the new key after measuring it.
	caps: measure.Caps
	cap, cap_err := measure.caps_get(&caps, mv.view_family(v), size, v.scale, allocator = c.allocator)
	if cap_err != .None {
		return .Allocation
	}
	if c.cache_set {
		if err := retire_all(c); err != .None {
			return err
		}
	}
	c.cache_cap = cap
	c.cache_scale = v.scale
	c.cache_font = v.font_gen
	c.cache_size = size
	c.cache_set = true
	return .None
}

@(private)
glyph_create :: proc(c: ^Controller, key: string) -> (g: ^Glyph, err: Error) {
	ng, aerr := new(Glyph, c.allocator)
	if aerr != nil {
		return nil, .Allocation
	}
	defer if err != .None {
		glyph_free(ng, c.allocator)
	}
	owned, cerr := strings.clone(key, c.allocator)
	if cerr != nil {
		return nil, .Allocation
	}
	ng.key = owned
	v := c.view
	if lerr := text.line_init(&ng.line, key, mv.view_family(v), mv.view_font_size(v), c.allocator); lerr != .None {
		return nil, .Allocation if lerr == .Allocation else .Overlay
	}
	bm: text.Bitmap
	defer text.bitmap_destroy(&bm)
	if rerr := text.rasterize(&bm, &ng.line, c.style.text, v.scale, c.allocator); rerr != .None {
		return nil, .Allocation if rerr == .Allocation else .Overlay
	}
	if uerr := text.upload(&ng.sprite, &c.painter, &bm); uerr != .None {
		return nil, .Allocation if uerr == .Allocation else .Overlay
	}
	return ng, .None
}

@(private)
glyph_get :: proc(c: ^Controller, key: string) -> (g: ^Glyph, err: Error) {
	lo, hi := 0, len(c.glyphs)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		cmp := strings.compare(c.glyphs[mid].key, key)
		if cmp == 0 {
			return c.glyphs[mid], .None
		}
		if cmp < 0 {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	if len(c.glyphs) >= MAX_GLYPHS {
		if rerr := retire_all(c); rerr != .None {
			return nil, rerr
		}
		lo = 0
	}
	created, cerr := glyph_create(c, key)
	if cerr != .None {
		return nil, cerr
	}
	if _, ierr := inject_at(&c.glyphs, lo, created); ierr != nil {
		glyph_free(created, c.allocator)
		return nil, .Allocation
	}
	return created, .None
}

@(private)
rects_overlap :: proc(a, b: Overlay_Rect) -> bool {
	return a.x < b.x + b.width && b.x < a.x + a.width && a.y < b.y + b.height && b.y < a.y + a.height
}

@(private)
to_metal_rect :: proc(r: ui.Rect) -> Overlay_Rect {
	return Overlay_Rect{f64(r.left), f64(r.top), f64(r.width), f64(r.height)}
}

// Builds badge quads and glyph draws for the live targets into reusable storage.
@(private)
overlay_build :: proc(c: ^Controller, params: mv.Prepare_Params) -> Error {
	clear(&c.quads)
	clear(&c.draws)
	clear(&c.rects)
	count := session_count(&c.s)
	if count == 0 {
		return .None
	}
	clip, clip_ok := visible_clip(c.view, params)
	if !clip_ok {
		return .None
	}
	if err := cache_sync(c); err != .None {
		return err
	}
	n := int(count)
	if reserve(&c.quads, n) != nil || reserve(&c.draws, n) != nil || reserve(&c.rects, n) != nil {
		return .Allocation
	}
	v := c.view
	content := mv.committed_content(v)
	scroll := v.eng.scroll_top
	// Farthest first, so the nearest label is drawn last and wins overlaps.
	for ii := n - 1; ii >= 0; ii -= 1 {
		i := uint(ii)
		t, _ := session_target(&c.s, i)
		suffix := session_suffix(&c.s, i)
		need := 0
		for r in suffix {
			need += utf8.rune_size(r)
		}
		if resize(&c.key_bytes, need) != nil {
			return .Allocation
		}
		kn := 0
		for r in suffix {
			b, w := utf8.encode_rune(r)
			copy(c.key_bytes[kn:], b[:w])
			kn += w
		}
		g, gerr := glyph_get(c, string(c.key_bytes[:kn]))
		if gerr != .None {
			return gerr
		}
		top, h := mv.row_band(&v.eng.hm, content.top, scroll, t.row)
		if !ui.finite(top) || !ui.finite(h) || !(h > 0) {
			continue
		}
		row_clip, rok := ui.area_intersect(clip, ui.Rect{clip.left, top, clip.width, h})
		if !rok {
			continue
		}
		m := g.line.metrics
		pad_x, pad_y := f64(c.style.pad_x), f64(c.style.pad_y)
		bw := m.advance + 2 * pad_x
		bh := min(f64(h), m.height + 2 * pad_y)
		bx := f64(content.left) + f64(t.x)
		by := f64(top) + (f64(h) - bh) / 2
		rect := Overlay_Rect{bx, by, bw, bh}
		clip_m := to_metal_rect(row_clip)
		if !gpu.rect_valid(rect) || !gpu.rect_valid(clip_m) {
			continue
		}
		append(&c.quads, Overlay_Quad{bounds = rect, clip = clip_m, rgba = c.style.fill})
		append(
			&c.draws,
			text.Draw{sprite = &g.sprite, baseline = {bx + pad_x, controls.baseline(by, bh, {ascent = m.ascent, descent = m.descent, cap = c.cache_cap}, v.scale.y)}, clip = clip_m},
		)
		append(&c.rects, rect)
	}
	return .None
}

// Opens a second Load/Store pass and emits badges in order, flushing a batch only
// where a badge overlaps an earlier one in the batch (so text never ends up under
// a later badge's fill while non-overlapping badges still batch).
@(private)
overlay_emit :: proc(
	c: ^Controller,
	cmd: ^gpu.Command,
	rpd: ^gpu.Pass,
	target: ^gpu.Target,
) -> Error {
	v := c.view
	if len(c.draws) == 0 {
		return .None
	}
	if terr := text.validate_pass_descriptor(&c.painter, cmd, rpd, target, v.logical, false); terr != .None {
		return .Allocation if terr == .Allocation else .Overlay
	}
	if terr := text.validate_draws(&c.painter, target, v.logical, c.draws[:]); terr != .None {
		return .Allocation if terr == .Allocation else .Overlay
	}
	enc := gpu.begin_preserving(cmd, rpd, target)
	if enc == nil {return .Overlay}
	defer gpu.end_overlay(enc)
	pixels, valid := gpu.encoder_extent(v.renderer, enc, target)
	if !valid {return .Overlay}
	start := 0
	for i in 0 ..< len(c.rects) {
		for j in start ..< i {
			if rects_overlap(c.rects[i], c.rects[j]) {
				if ferr := overlay_flush(c, enc, target, pixels, start, i); ferr != .None {
					return ferr
				}
				start = i
				break
			}
		}
	}
	return overlay_flush(c, enc, target, pixels, start, len(c.rects))
}

// Emits badges [a, b): their fills, then their glyphs.
@(private)
overlay_flush :: proc(c: ^Controller, enc: ^gpu.Encoder, target: ^gpu.Target, pixels: [2]int, a, b: int) -> Error {
	if b <= a {
		return .None
	}
	logical := c.view.logical
	gpu.emit_quads(c.view.renderer, enc, logical, pixels, c.quads[a:b], nil)
	if terr := text.emit_draws(&c.painter, enc, target, logical, c.draws[a:b], nil); terr != .None {
		return .Allocation if terr == .Allocation else .Overlay
	}
	return .None
}

// Encodes the base editor frame and, while a session shows labels, the overlay.
// A stale session is cancelled first (no drawing from stale state). On a base
// failure `verr` carries the metalview error. On an overlay failure the base
// token is completed with ok = false (metalview requests a redraw) and the host
// must discard the command buffer. Report each returned token through
// controller_frame_complete exactly once.
controller_encode :: proc(
	c: ^Controller,
	cmd: ^gpu.Command,
	rpd: ^gpu.Pass,
	target: ^gpu.Target,
	params: mv.Prepare_Params,
) -> (
	tok: mv.Frame_Token,
	err: Error,
	verr: mv.Error,
) {
	if !usable(c) {
		return {}, .Not_Ready, .None
	}
	NS.scoped_autoreleasepool()
	if session_active(&c.s) && controller_stale(c, params) {
		session_cancel(&c.s)
	}
	base, berr := mv.encode(c.view, cmd, rpd, target)
	if berr != .None {
		return {}, .Geometry, berr
	}
	c.outstanding += 1
	if session_phase(&c.s) != .Choosing {
		return base, .None, .None
	}
	oerr := overlay_build(c, params)
	if oerr == .None {
		oerr = overlay_emit(c, cmd, rpd, target)
	}
	if oerr != .None {
		c.outstanding -= 1
		mv.frame_complete(c.view, base, false)
		free_retired_if_idle(c)
		return {}, oerr, .None
	}
	return base, .None, .None
}

// Reports the GPU outcome of a token returned by controller_encode (call with
// ok = false when the host discards the buffer).
controller_frame_complete :: proc(c: ^Controller, tok: mv.Frame_Token, ok: bool) {
	if !usable(c) {
		return
	}
	mv.frame_complete(c.view, tok, ok)
	if tok.serial > 0 && c.outstanding > 0 {
		c.outstanding -= 1
	}
	free_retired_if_idle(c)
}
