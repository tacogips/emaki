#+build darwin
package terminal_view

import "base:runtime"
import "core:math"
import "core:strings"
import text "../../../vendor/gekko/text"
import window "../../../vendor/gekko/window"
import term ".."

// Row entries are cached by row index and validated by content: the display source,
// the absolute row start and a signature of the clipped spans (plus the IME mark and
// blink phase for rows that blink). Typing therefore reshapes only the tail row.

@(private)
mix64 :: proc(h: u64, v: u64) -> u64 {
	return (h ~ v) * 1099511628211
}

@(private)
color_bits :: proc(c: term.Color) -> u64 {
	return u64(c.kind) | u64(c.index) << 8 | u64(c.r) << 16 | u64(c.g) << 24 | u64(c.b) << 32
}

@(private)
row_signature :: proc(spans: []term.Span, from: uint, n: int, blink_on: bool, mark_from, mark_to: int) -> u64 {
	h := u64(14695981039346656037)
	to := from + uint(n)
	for i := first_span(spans, from); i < len(spans); i += 1 {
		sp := spans[i]
		if sp.from >= to {
			break
		}
		h = mix64(h, u64(max(sp.from, from) - from))
		h = mix64(h, u64(min(sp.to, to) - from))
		h = mix64(h, color_bits(sp.pen.fg))
		h = mix64(h, color_bits(sp.pen.bg))
		h = mix64(h, u64(transmute(u8)sp.pen.attrs))
		if .Blink in sp.pen.attrs {
			h = mix64(h, u64(blink_on))
		}
	}
	h = mix64(h, u64(mark_from + 1))
	h = mix64(h, u64(mark_to + 1))
	return h
}

// retire_sprite moves a live image to the retire list, where it stays pinned until the
// GPU settles. It reports false when the list refuses (hard cap or allocation failure);
// the sprite is then untouched and the caller MUST NOT destroy it or the structure that
// owns it: an in-flight command buffer may still sample the texture (invariant 5).
@(private)
retire_sprite :: proc(v: ^View, sp: ^text.Sprite) -> bool {
	if !(sp.ready || sp.texture != nil) {
		return true // nothing the GPU could reference
	}
	limit := v.retire_cap if v.retire_cap > 0 else 2 * MAX_RETIRED
	if len(v.retired) >= limit {
		v.stats.retire_refused += 1
		return false
	}
	if _, err := append(&v.retired, Retired{sp^, 0}); err != nil {
		v.stats.retire_refused += 1
		return false
	}
	sp^ = {}
	v.stats.sprites_retired += 1
	return true
}

@(private)
sprite_live :: proc(sp: text.Sprite) -> bool {
	return sp.ready || sp.texture != nil
}

// entry_retire_sprites pins both images of an entry. On refusal the entry keeps
// whichever image could not be pinned and stays valid; flags only clear for images that
// actually left the entry.
@(private)
entry_retire_sprites :: proc(v: ^View, e: ^Row_Entry) -> bool {
	ok := true
	if retire_sprite(v, &e.sprite) {
		e.sprite_ok = false
	} else {
		ok = false
	}
	if retire_sprite(v, &e.bold) {
		e.bold_ok = false
	} else {
		ok = false
	}
	return ok
}

// entry_destroy frees an entry. With `pin` its images are retired first; when that is
// refused nothing is freed and the entry stays owned by the caller.
@(private)
entry_destroy :: proc(v: ^View, e: ^Row_Entry, pin: bool) -> bool {
	if pin && !entry_retire_sprites(v, e) {
		return false
	}
	text.sprite_destroy(&e.sprite) // empty after a successful retire or on build failure
	text.sprite_destroy(&e.bold)
	if e.line_ok {
		text.line_destroy(&e.line)
	}
	layout_destroy(&e.layout)
	delete(e.pieces)
	delete(e.src, v.allocator)
	free(e, v.allocator)
	return true
}

// view_row_entry returns the validated entry for `row`, building the layout, shaped
// line and style pieces on demand. Sprites are built separately for drawn rows only.
view_row_entry :: proc(v: ^View, row: uint) -> ^Row_Entry {
	src, from, owned := view_row_source(v, row)
	defer if owned {
		delete(src, v.allocator)
	}
	mark_from, mark_to := -1, -1
	last_row := false
	if v.proj.composing && v.proj.has_mark {
		p := term.session_prompt_start(v.s)
		if from <= p && p <= from + uint(len(src)) {
			last_row = true
			base := int(p - from)
			mark_from, mark_to = base + v.proj.mark_lo, base + v.proj.mark_hi
		}
	}
	_ = last_row
	spans := term.session_spans(v.s)
	sig := row_signature(spans, from, len(src), v.blink_on, mark_from, mark_to)
	if e, ok := v.cache[row]; ok {
		if e.line_ok && e.from == from && e.sig == sig && e.src == src {
			return e
		}
		if !entry_destroy(v, e, true) {
			return nil // the old image cannot be pinned: keep it, skip this row this frame
		}
		delete_key(&v.cache, row)
	}

	e := new(Row_Entry, v.allocator)
	e.row, e.from, e.sig = row, from, sig
	e.mark_from, e.mark_to = -1, -1
	cloned, cerr := strings.clone(src, v.allocator)
	if cerr != nil {
		free(e, v.allocator)
		return nil
	}
	e.src = cloned
	if !layout_build(&e.layout, e.src, "", 0, v.allocator) {
		entry_destroy(v, e, false)
		return nil
	}
	e.pieces = make([dynamic]Piece, 0, 4, v.allocator)
	if !project_pieces(&e.pieces, spans, from, len(e.src), &e.layout, v.blink_on) {
		entry_destroy(v, e, false)
		return nil
	}
	for p in e.pieces {
		e.has_blink ||= p.style.blink
		e.has_bold ||= p.style.bold
	}
	if mark_from >= 0 {
		e.mark_from = src_to_disp(&e.layout, mark_from)
		e.mark_to = src_to_disp(&e.layout, mark_to)
	}
	if err := text.line_init(&e.line, string(e.layout.disp[:]), FONT_FAMILY, FONT_SIZE, v.allocator); err != .None {
		entry_destroy(v, e, false)
		return nil
	}
	e.line_ok = true
	v.stats.rows_shaped += 1
	if _, err := map_insert(&v.cache, row, e); err != nil {
		entry_destroy(v, e, false)
		return nil
	}
	return e
}

@(private)
build_sprite :: proc(v: ^View, e: ^Row_Entry, sp: ^text.Sprite, base: Rgba, runs: []text.Color_Run) -> bool {
	bm: text.Bitmap
	if err := text.rasterize_styled(&bm, &e.line, base, runs, v.scale, v.allocator); err != .None {
		text.bitmap_destroy(&bm)
		return false
	}
	defer text.bitmap_destroy(&bm)
	if err := text.upload(sp, &v.painter, &bm); err != .None {
		return false
	}
	v.stats.sprites_made += 1
	return true
}

// entry_ensure_sprites rasterizes and uploads the ink (and the bold overlay) for the
// current scale. The two bitmaps are independent: color rides in Color_Run, weight is
// a second ink pass offset by a fraction of a point.
entry_ensure_sprites :: proc(v: ^View, e: ^Row_Entry) -> bool {
	if e.sprite_ok && e.scale == v.scale {
		return true
	}
	if !entry_retire_sprites(v, e) {
		return false
	}
	runs := make([dynamic]text.Color_Run, 0, len(e.pieces), v.allocator)
	defer delete(runs)
	for p in e.pieces {
		c := p.style.ink
		if p.style.hidden {
			c.a = 0
		}
		if c != FG {
			append(&runs, text.Color_Run{p.from, p.to, c})
		}
	}
	if !build_sprite(v, e, &e.sprite, FG, runs[:]) {
		return false
	}
	e.sprite_ok = true
	if e.has_bold {
		clear(&runs)
		for p in e.pieces {
			if p.style.bold {
				c := p.style.ink
				if p.style.hidden {
					c.a = 0
				}
				append(&runs, text.Color_Run{p.from, p.to, c})
			}
		}
		if len(runs) > 0 && build_sprite(v, e, &e.bold, Rgba{0, 0, 0, 0}, runs[:]) {
			e.bold_ok = true
		}
	}
	e.scale = v.scale
	v.stats.rows_rasterized += 1
	return true
}

// Keep entries near the viewport; the rest are destroyed (their images pinned).
view_evict :: proc(v: ^View) {
	lo := v.first - min(v.first, EVICT_MARGIN)
	hi := v.end + EVICT_MARGIN
	drop := make([dynamic]uint, 0, 8, context.temp_allocator)
	for row, _ in v.cache {
		if row < lo || row >= hi {
			append(&drop, row)
		}
	}
	for row in drop {
		if e, ok := v.cache[row]; ok {
			if entry_destroy(v, e, true) {
				delete_key(&v.cache, row)
			}
		}
	}
}

// Drop every entry (clear epoch, font change). An entry whose image cannot be pinned
// stays cached (content validation keeps it correct) and is freed by a later pass.
view_release_rows :: proc(v: ^View) {
	drop := make([dynamic]uint, 0, len(v.cache), context.temp_allocator)
	for row, e in v.cache {
		if entry_destroy(v, e, true) {
			append(&drop, row)
		}
	}
	for row in drop {
		delete_key(&v.cache, row)
	}
}

// Move every sprite to the retire list, keeping layouts (scale change). A refused image
// stays in place with its flag cleared, so it is retried before any rebuild.
view_retire_sprites :: proc(v: ^View, seq: u32) {
	for _, e in v.cache {
		entry_retire_sprites(v, e)
		e.sprite_ok, e.bold_ok = false, false
	}
	for _, l in v.labels {
		// A refused retirement keeps the image live, so the label must stay usable.
		if retire_sprite(v, &l.sprite) {
			l.ok = false
		}
	}
	view_drop_labels(v, false)
}

// view_trim_labels runs at the start of a frame: an oversized label cache is retired
// (images pinned until the GPU settles) before any draw refers to it.
view_trim_labels :: proc(v: ^View) {
	if len(v.labels) < MAX_LABELS {
		return
	}
	for _, l in v.labels {
		retire_sprite(v, &l.sprite)
	}
	view_drop_labels(v, false)
}

// view_drop_labels frees labels that hold no image. With `force` (GPU drained, closing)
// every label is destroyed with its image; otherwise a label whose image could not be
// pinned stays cached (and is replaced on its next use).
@(private)
view_drop_labels :: proc(v: ^View, force: bool) {
	keep := make(map[string]^Label, 0, context.temp_allocator)
	for k, l in v.labels {
		if !force && sprite_live(l.sprite) {
			keep[k] = l
			continue
		}
		text.sprite_destroy(&l.sprite)
		delete(k, v.allocator)
		free(l, v.allocator)
	}
	clear(&v.labels)
	for k, l in keep {
		v.labels[k] = l
	}
}

// view_collect destroys pinned images once the GPU is fully settled: every submission
// finished successfully and none started during the sample. Completion order of
// individual frames is unknown, so a partial count never frees anything.
view_collect :: proc(v: ^View, snap: window.Gpu_Snapshot) -> int {
	if !snap.settled || snap.failed != 0 {
		return 0
	}
	n := len(v.retired)
	for &r in v.retired {
		text.sprite_destroy(&r.sprite)
	}
	clear(&v.retired)
	return n
}

// Backpressure: too many pinned images means the caller should defer the frame.
view_backpressured :: proc(v: ^View) -> bool {
	return len(v.retired) >= MAX_RETIRED - 256
}

// view_release_all destroys every resource. The host must have drained the GPU first.
view_release_all :: proc(v: ^View) {
	for _, e in v.cache {
		entry_destroy(v, e, false) // GPU drained: the images die with the entry
	}
	clear(&v.cache)
	view_drop_labels(v, true)
	for &r in v.retired {
		text.sprite_destroy(&r.sprite)
	}
	clear(&v.retired)
}

// ---------------------------------------------------------------------------
// Labels: small shaped strings (Hop badges, header text) cached by content.

Label_Slot :: enum u8 {
	Hop,
	Muted,
	Accent,
	Button,
	Count,
}

@(private)
slot_style :: proc(slot: Label_Slot) -> (ink: Rgba, bg: Rgba, pad: f64, size: f64) {
	switch slot {
	case .Hop:
		return HOP_FG, HOP_BG, 2, HINT_SIZE
	case .Muted:
		return MUTED, {}, 0, HINT_SIZE
	case .Accent:
		return ACCENT, {}, 0, HINT_SIZE
	case .Button:
		return HOP_FG, ACCENT, 4, HINT_SIZE
	case .Count:
		return HOP_FG, HOP_BG, 3, HINT_SIZE
	}
	return FG, {}, 0, HINT_SIZE
}

// compose_badge paints an opaque rounded-free badge under premultiplied ink, so a
// label sprite drawn after the row ink hides the text beneath it.
@(private)
compose_badge :: proc(ink: ^text.Bitmap, bg: Rgba, ln: ^text.Line, pad: f64, scale: [2]f64, a: runtime.Allocator) -> (out: text.Bitmap, ok: bool) {
	m := text.line_metrics(ln)
	bx0 := -int(math.ceil(pad * scale.x))
	bx1 := int(math.ceil((m.advance + pad) * scale.x))
	by0 := -int(math.ceil((m.ascent + pad) * scale.y))
	by1 := int(math.ceil((m.descent + pad) * scale.y))
	x0, y0, x1, y1 := bx0, by0, bx1, by1
	if ink.width > 0 && ink.height > 0 {
		x0, y0 = min(x0, ink.left), min(y0, ink.top)
		x1, y1 = max(x1, ink.left + ink.width), max(y1, ink.top + ink.height)
	}
	w, h := x1 - x0, y1 - y0
	if w <= 0 || h <= 0 || w > text.MAX_BITMAP_DIM || h > text.MAX_BITMAP_DIM {
		return {}, false
	}
	stride := w * 4
	pixels, err := make([]u8, stride * h, a)
	if err != nil {
		return {}, false
	}
	b, g, r := u8(math.round(f64(bg.b) * 255)), u8(math.round(f64(bg.g) * 255)), u8(math.round(f64(bg.r) * 255))
	for y in 0 ..< h {
		for x in 0 ..< w {
			o := y * stride + x * 4
			pixels[o], pixels[o + 1], pixels[o + 2], pixels[o + 3] = b, g, r, 255
		}
	}
	for y in 0 ..< ink.height {
		for x in 0 ..< ink.width {
			s := y * ink.stride + x * 4
			sa := int(ink.pixels[s + 3])
			if sa == 0 {
				continue
			}
			o := (y + ink.top - y0) * stride + (x + ink.left - x0) * 4
			for c in 0 ..< 4 {
				d := int(pixels[o + c])
				pixels[o + c] = u8(min(255, int(ink.pixels[s + c]) + d * (255 - sa) / 255))
			}
		}
	}
	return text.Bitmap{allocator = a, pixels = pixels, stride = stride, width = w, height = h, scale = scale, left = x0, top = y0}, true
}

// view_label returns the cached sprite for `str` in a slot, shaping and uploading it on
// first use. nil when the device or font is unavailable.
view_label :: proc(v: ^View, str: string, slot: Label_Slot) -> ^Label {
	if len(str) == 0 || .Painter not_in v.up {
		return nil
	}
	key, kerr := strings.concatenate({str, "\x00", string([]u8{u8(slot) + '0'})}, v.allocator)
	if kerr != nil {
		return nil
	}
	if l, ok := v.labels[key]; ok {
		if l.scale == v.scale {
			delete(key, v.allocator)
			return l
		}
		// Rasterized for another scale: replace it, unless its image cannot be pinned.
		if !retire_sprite(v, &l.sprite) {
			delete(key, v.allocator)
			return nil
		}
		old_key, _ := delete_key(&v.labels, key)
		delete(old_key, v.allocator)
		free(l, v.allocator)
	}
	if len(v.labels) >= MAX_LABELS + 64 {
		delete(key, v.allocator) // never drop mid-frame: earlier draws point at cached labels
		return nil
	}
	ink, bg, pad, size := slot_style(slot)
	ln: text.Line
	if err := text.line_init(&ln, str, FONT_FAMILY, size, v.allocator); err != .None {
		delete(key, v.allocator)
		return nil
	}
	defer text.line_destroy(&ln)
	bm: text.Bitmap
	if err := text.rasterize(&bm, &ln, ink, v.scale, v.allocator); err != .None {
		text.bitmap_destroy(&bm)
		delete(key, v.allocator)
		return nil
	}
	defer text.bitmap_destroy(&bm)
	m := text.line_metrics(&ln)
	l := new(Label, v.allocator)
	l.pad, l.asc, l.scale = pad, m.ascent, v.scale
	l.w, l.h = m.advance + 2 * pad, m.ascent + m.descent + 2 * pad
	up_ok := false
	if bg.a > 0 {
		composed, cok := compose_badge(&bm, bg, &ln, pad, v.scale, v.allocator)
		if cok {
			up_ok = text.upload(&l.sprite, &v.painter, &composed) == .None
			text.bitmap_destroy(&composed)
		}
	} else {
		up_ok = text.upload(&l.sprite, &v.painter, &bm) == .None
	}
	if !up_ok {
		free(l, v.allocator)
		delete(key, v.allocator)
		return nil
	}
	l.ok = true
	v.stats.labels_made += 1
	v.labels[key] = l
	return l
}
