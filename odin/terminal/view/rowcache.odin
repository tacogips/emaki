#+build darwin
package terminal_view

import "base:runtime"
import "core:math"
import "core:slice"
import "core:strings"
import "../../document"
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
retire_sprite :: proc(v: ^View, sp: ^text.Sprite, label := false) -> bool {
	if !(sp.ready || sp.texture != nil) {
		return true // nothing the GPU could reference
	}
	limit := v.retire_cap if v.retire_cap > 0 else 2 * MAX_RETIRED
	if len(v.retired) >= limit {
		v.stats.retire_refused += 1
		return false
	}
	if _, err := append(&v.retired, Retired{sp^, label}); err != nil {
		v.stats.retire_refused += 1
		return false
	}
	when TRACK_IMAGES {
		if !label && sp.texture != nil && v.observer.retired != nil {v.observer.retired(v.observer.data, rawptr(sp.texture))}
	}
	sp^ = {}
	v.stats.sprites_retired += 1
	return true
}

@(private)
sprite_live :: proc(sp: text.Sprite) -> bool {
	return sp.ready || sp.texture != nil
}

@(private)
invalidate_ink :: proc(e: ^Row_Entry) {
	e.sprite_ok = false
	e.scale = {}
	e.coverage = {}
}

@(private)
release_strips :: proc(v: ^View, strips: []Strip) {
	for &slot in strips {destroy_image(v, &slot.sprite)}
	if strips != nil {delete(strips, v.allocator)}
}

// A refusal before the first move leaves a valid, warm owner untouched.
// Once any image moves, the retained suffix can never be drawn by itself.
@(private)
entry_retire_sprites :: proc(v: ^View, e: ^Row_Entry) -> bool {
	if !e.empty_upload && sprite_live(e.sprite) {
		if !retire_sprite(v, &e.sprite) {return false}
		invalidate_ink(e)
	}
	for &slot in e.strips {
		if slot.empty_upload || !sprite_live(slot.sprite) {continue}
		if !retire_sprite(v, &slot.sprite) {return false}
		invalidate_ink(e)
	}
	invalidate_ink(e)
	if e.empty_upload {
		destroy_image(v, &e.sprite)
		e.empty_upload = false
	}
	release_strips(v, e.strips)
	e.strips = nil
	return true
}

@(private)
destroy_image :: proc(v: ^View, sp: ^text.Sprite) {
	when TRACK_IMAGES {
		handle := rawptr(sp.texture)
		text.sprite_destroy(sp)
		if handle != nil && sp.texture == nil && !sp.ready && v.observer.released != nil {
			v.observer.released(v.observer.data, handle)
		}
	} else {
		text.sprite_destroy(sp)
	}
}

// entry_destroy frees an entry. With `pin` its images are retired first; when that is
// refused nothing is freed and the entry stays owned by the caller.
@(private)
entry_destroy :: proc(v: ^View, e: ^Row_Entry, pin: bool) -> bool {
	if pin && !entry_retire_sprites(v, e) {
		return false
	}
	release_strips(v, e.strips)
	destroy_image(v, &e.sprite) // empty after a successful retire or on build failure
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
	src, from, owned, sok := view_row_source_checked(v, row)
	if !sok {
		// A failed lookup never authorizes drawing a previous entry. A prior owner stays
		// unusable until a later lookup validates it.
		if e, ok := v.cache[row]; ok {
			e.invalid = true
		}
		return nil
	}
	defer if owned {
		delete(src, v.allocator)
	}
	mark_from, mark_to := -1, -1
	if v.proj.composing && v.proj.has_mark && view_proj_valid(v) {
		p := term.session_prompt_start(v.s)
		if from <= p && p <= from + uint(len(src)) {
			base := int(p - from)
			mark_from, mark_to = base + v.proj.mark_lo, base + v.proj.mark_hi
		}
	}
	spans := term.session_spans(v.s)
	sig := row_signature(spans, from, len(src), v.blink_on, mark_from, mark_to)
	epoch := term.session_epoch(v.s)
	if e, ok := v.cache[row]; ok {
		if !e.invalid && e.line_ok && e.from == from && e.sig == sig && e.epoch == epoch && e.src == src && entry_matches(v, e, spans, mark_from, mark_to) {
			return e
		}
		e.invalid = true // stale: never a hit again, even if its image cannot be pinned
		if !entry_destroy(v, e, true) {
			reject_frame(v, .Retained)
			return nil // the old image cannot be pinned: keep it, skip this row this frame
		}
		delete_key(&v.cache, row)
	}
	if !view_admit(v) {
		return nil
	}

	e, alloc_err := new(Row_Entry, v.allocator)
	if alloc_err != nil || e == nil {
		reject_frame(v, .Allocation)
		return nil
	}
	e.row, e.from, e.sig, e.epoch = row, from, sig, epoch
	e.prompt = prompt_role(v, row)
	e.mark_from, e.mark_to = -1, -1
	cloned, cerr := strings.clone(src, v.allocator)
	if cerr != nil {
		reject_frame(v, .Allocation)
		free(e, v.allocator)
		return nil
	}
	e.src = cloned
	if !layout_build(&e.layout, e.src, "", 0, v.allocator) {
		reject_frame(v, .Allocation)
		entry_destroy(v, e, false)
		return nil
	}
	pieces, perr := make([dynamic]Piece, 0, 4, v.allocator)
	if perr != nil {
		reject_frame(v, .Allocation)
		entry_destroy(v, e, false)
		return nil
	}
	e.pieces = pieces
	if !project_pieces(&e.pieces, spans, from, len(e.src), &e.layout, v.blink_on) {
		reject_frame(v, .Allocation)
		entry_destroy(v, e, false)
		return nil
	}
	for p in e.pieces {
		e.has_blink ||= p.style.blink
	}
	if mark_from >= 0 {
		e.mark_from = src_to_disp(&e.layout, mark_from)
		e.mark_to = src_to_disp(&e.layout, mark_to)
	}
	if err := text.line_init(&e.line, string(e.layout.disp[:]), FONT_FAMILY, FONT_SIZE, v.allocator); err != .None {
		reject_text(v, err)
		entry_destroy(v, e, false)
		return nil
	}
	e.line_ok = true
	v.stats.rows_shaped += 1
	if _, err := map_insert(&v.cache, row, e); err != nil {
		reject_frame(v, .Allocation)
		entry_destroy(v, e, false)
		return nil
	}
	return e
}

@(private)
prompt_role :: proc(v: ^View, row: uint) -> bool {
	return row == document.document_line_at_offset(term.session_document(v.s), term.session_prompt_start(v.s))
}

// entry_matches confirms a cached entry against the current clipped spans by walking
// them through the cached layout: ranges, pens, resolved visibility, count and mark.
// It runs even when the quick signature agrees, so a digest collision cannot reuse
// stale ink.
@(private)
entry_matches :: proc(v: ^View, e: ^Row_Entry, spans: []term.Span, mark_from, mark_to: int) -> bool {
	if e.prompt != prompt_role(v, e.row) {return false}
	row_len := len(e.src)
	row_to := e.from + uint(row_len)
	idx := 0
	for i := first_span(spans, e.from); i < len(spans); i += 1 {
		sp := spans[i]
		if sp.from >= row_to {
			break
		}
		lo := max(sp.from, e.from) - e.from
		hi := min(sp.to, row_to) - e.from
		if lo >= hi {
			continue
		}
		d0 := src_to_disp(&e.layout, int(lo))
		d1 := src_to_disp(&e.layout, int(hi))
		if d1 <= d0 {
			continue
		}
		if idx >= len(e.pieces) {
			return false
		}
		p := e.pieces[idx]
		if p.from != d0 || p.to != d1 || p.pen != sp.pen {
			return false
		}
		if p.style.hidden != pen_style(sp.pen, v.blink_on).hidden {
			return false
		}
		idx += 1
	}
	if idx != len(e.pieces) {
		return false
	}
	want_from, want_to := -1, -1
	if mark_from >= 0 {
		want_from = src_to_disp(&e.layout, mark_from)
		want_to = src_to_disp(&e.layout, mark_to)
	}
	return e.mark_from == want_from && e.mark_to == want_to
}

// view_limit is the admission bound: the visible rows plus the eviction margin on both
// sides and one slot for geometry queries outside the retained interval.
@(private)
view_limit :: proc(v: ^View) -> (limit: int, ok: bool) {
	if v.end < v.first || v.end - v.first > uint(max(int) / 4) {
		return 0, false
	}
	return int(v.end - v.first) + 2 * EVICT_MARGIN + 1, true
}

// view_admit makes room for one more owner. It must run before every insertion.
@(private)
view_admit :: proc(v: ^View) -> bool {
	limit, ok := view_limit(v)
	if !ok {
		return false
	}
	if len(v.cache) >= limit {
		view_evict(v)
		if len(v.cache) >= limit {
			reject_frame(v, .Retained)
			return false
		}
	}
	return true
}

// For a short line one texture is independent of the scroll position.
// A sliced row is valid only at the viewport used to choose its guards.
entry_ensure_sprites :: proc(v: ^View, e: ^Row_Entry, target := Strip_Coverage{}) -> bool {
	if e == nil || !e.line_ok || e.invalid || .Painter not_in v.up {
		return false
	}
	if e.coverage != (Strip_Coverage{}) && e.coverage != target {invalidate_ink(e)}
	if e.sprite_ok && e.scale == v.scale {
		return true
	}
	invalidate_ink(e)
	if !entry_retire_sprites(v, e) {
		reject_frame(v, .Retained)
		return false
	}
	if e.slice_scale != v.scale {e.slice_scale = {}}
	width := math.ceil(e.line.metrics.advance * v.scale.x)
	if !finite(width) || width < 0 {return false}
	if width <= 16128 && e.slice_scale != v.scale {
		ok, too_large := upload_range(v, e, &e.line, 0, len(e.layout.disp), &e.sprite)
		if ok {
			e.empty_upload = e.sprite.texture == nil
			e.scale = v.scale
			e.sprite_ok = true
			return true
		}
		if !too_large {return false}
	}
	e.slice_scale = v.scale
	if !prepare_strips(v, e, target) {return false}
	e.coverage = target
	e.scale = v.scale
	e.sprite_ok = true
	return true
}

// The caller already excluded pieces disjoint from the strip. Indices are
// display UTF-8 byte offsets relative to the shaped substring.
@(private)
rebase_run :: #force_inline proc(a, b, lo, hi: int) -> (int, int) {
	return max(a, lo) - lo, min(b, hi) - lo
}

@(private)
upload_range :: proc(v: ^View, e: ^Row_Entry, line: ^text.Line, lo, hi: int, dst: ^text.Sprite, phase: f64 = 0) -> (ok, too_large: bool) {
	// Map every piece through row_ink; any visible flag selects the emphasis route.
	fallback := PROMPT_FG if e.prompt else FG
	pieces := e.pieces[:]
	for len(pieces) > 0 && pieces[0].to <= lo {pieces = pieces[1:]}
	for len(pieces) > 0 && pieces[len(pieces)-1].from >= hi {pieces = pieces[:len(pieces)-1]}
	n := len(pieces)
	any_flags := false
	for p in pieces {
		_, flags, _ := row_ink(p.style)
		if flags != {} {
			any_flags = true
			break
		}
	}
	emph: [dynamic]text.Emphasis_Run
	colors: [dynamic]text.Color_Run
	if n > 0 {
		if any_flags {
			err: runtime.Allocator_Error
			emph, err = make([dynamic]text.Emphasis_Run, 0, n, v.allocator)
			if err != nil {reject_frame(v, .Allocation); return false, false }
		} else {
			err: runtime.Allocator_Error
			colors, err = make([dynamic]text.Color_Run, 0, n, v.allocator)
			if err != nil {reject_frame(v, .Allocation); return false, false }
		}
	}
	defer delete(emph)
	defer delete(colors)
	last_to: int
	last_rgba: Rgba
	for piece in pieces {
		p := piece
		p.from, p.to = rebase_run(p.from, p.to, lo, hi)
		rgba, flags, _ := row_ink(p.style)
		if rgba == fallback && flags == {} {
			continue
		}
		if any_flags {
			if k := len(emph); k > 0 && emph[k - 1].to == p.from && emph[k - 1].rgba == rgba && emph[k - 1].flags == flags {
				emph[k - 1].to = p.to
			} else if _, err := append(&emph, text.Emphasis_Run{p.from, p.to, rgba, flags}); err != nil {
				reject_frame(v, .Allocation)
				return false, false
			}
		} else {
			if k := len(colors); k > 0 && last_to == p.from && last_rgba == rgba {
				colors[k - 1].to = p.to
			} else if _, err := append(&colors, text.Color_Run{p.from, p.to, rgba}); err != nil {
				reject_frame(v, .Allocation)
				return false, false
			}
			last_to, last_rgba = p.to, rgba
		}
	}

	bm: text.Bitmap
	rerr: text.Error
	v.stats.rows_rasterized += 1
	if any_flags {
		v.stats.row_raster_emphasized += 1
		rerr = text.rasterize_emphasized(&bm, line, fallback, emph[:], v.scale, v.allocator, phase)
	} else {
		v.stats.row_raster_styled += 1
		rerr = text.rasterize_styled(&bm, line, fallback, colors[:], v.scale, v.allocator, phase)
	}
	if rerr != .None {
		if rerr != .Too_Large {reject_text(v, rerr)}
		v.stats.row_raster_failures += 1
		text.bitmap_destroy(&bm)
		return false, rerr == .Too_Large
	}
	defer text.bitmap_destroy(&bm)
	cand: text.Sprite
	v.stats.row_upload_attempts += 1
	if err := text.upload(&cand, &v.painter, &bm); err != .None {
		reject_text(v, err)
		v.stats.row_upload_failures += 1
		text.sprite_destroy(&cand)
		return false, false
	}
	dst^ = cand
	v.stats.sprites_made += 1
	when TRACK_IMAGES {
		if dst.texture != nil && v.observer.created != nil {v.observer.created(v.observer.data, rawptr(dst.texture))}
	}
	return true, false
}

// view_sorted_keys snapshots cache keys in ascending order with the view allocator.
// It reports false (and frees nothing it did not own) when storage is unavailable.
@(private)
view_sorted_keys :: proc(v: ^View, want: proc(v: ^View, row: uint, e: ^Row_Entry) -> bool) -> (keys: [dynamic]uint, ok: bool) {
	k, err := make([dynamic]uint, 0, len(v.cache), v.allocator)
	if err != nil {
		return nil, false
	}
	for row, e in v.cache {
		if want(v, row, e) {
			if _, aerr := append(&k, row); aerr != nil {
				delete(k)
				return nil, false
			}
		}
	}
	slice.sort(k[:])
	return k, true
}

// Drop every entry that is invalid, outside the document or outside the retained
// interval; their images are pinned first and a refusal keeps the owner for a later pass.
view_evict :: proc(v: ^View) {
	if v.end < v.first {
		return
	}
	rows := view_rows(v)
	for row, e in v.cache {
		if row >= rows {
			e.invalid = true // out of the document: unusable before pinning
		}
	}
	// The predicate cannot capture, so it recomputes the interval from the view.
	keys, ok := view_sorted_keys(v, proc(v: ^View, row: uint, e: ^Row_Entry) -> bool {
		lo := v.first - min(v.first, EVICT_MARGIN)
		hi := v.end + EVICT_MARGIN
		if hi < v.end {
			hi = max(uint)
		}
		return e.invalid || row >= view_rows(v) || row < lo || row >= hi
	})
	if !ok {
		return
	}
	defer delete(keys)
	for row in keys {
		if e, found := v.cache[row]; found {
			if entry_destroy(v, e, true) {
				delete_key(&v.cache, row)
			}
		}
	}
}

// Drop every entry (clear epoch, font change). Every entry is invalidated first, so one
// whose image cannot be pinned stays owned but is never a hit; a later pass frees it.
view_release_rows :: proc(v: ^View) {
	for _, e in v.cache {
		e.invalid = true
	}
	keys, ok := view_sorted_keys(v, proc(v: ^View, row: uint, e: ^Row_Entry) -> bool {
		return true
	})
	if !ok {
		return // abandon the sweep before destroying anything
	}
	defer delete(keys)
	for row in keys {
		if e, found := v.cache[row]; found {
			if entry_destroy(v, e, true) {
				delete_key(&v.cache, row)
			}
		}
	}
}

// Move every sprite to the retire list, keeping layouts (scale change). A refused image
// stays in place with its flag and scale key cleared, so it is retried before any rebuild
// and can never appear scale-matched.
view_retire_sprites :: proc(v: ^View, seq: u32) {
	for _, e in v.cache {
		entry_retire_sprites(v, e)
		invalidate_ink(e)
		e.slice_scale = {}
	}
	for _, l in v.labels {
		// A refused retirement keeps the image live, so the label must stay usable.
		if retire_sprite(v, &l.sprite, true) {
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
		retire_sprite(v, &l.sprite, true)
	}
	view_drop_labels(v, false)
}

// view_drop_labels frees labels that hold no image. With `force` (GPU drained, closing)
// every label is destroyed with its image; otherwise a label whose image could not be
// pinned stays cached (and is replaced on its next use).
@(private)
view_drop_labels :: proc(v: ^View, force: bool) {
	// Snapshot only removable keys. Refused owners never move, and cleanup
	// after a drained frame needs neither map growth nor a scratch allocator.
	keys: [LABEL_CAP]string
	count := 0
	for k, l in v.labels {
		if !force && sprite_live(l.sprite) {continue}
		ensure(count < len(keys), "label cache exceeded admission limit")
		keys[count] = k
		count += 1
	}
	for k in keys[:count] {
		l := v.labels[k]
		delete_key(&v.labels, k)
		text.sprite_destroy(&l.sprite)
		delete(k, v.allocator)
		free(l, v.allocator)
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
		if r.label {text.sprite_destroy(&r.sprite)} else {destroy_image(v, &r.sprite)}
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
		if r.label {text.sprite_destroy(&r.sprite)} else {destroy_image(v, &r.sprite)}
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
	Mode,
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
		return HOP_FG, HOP_BG, 4, HINT_SIZE
	case .Mode:
		return BG, ACCENT, 3, HINT_SIZE
	}
	return FG, {}, 0, HINT_SIZE
}

// CPU admission and Metal upload must agree on bearings and rounding.
@(private)
badge_bounds :: proc(ink: ^text.Bitmap, ln: ^text.Line, pad: f64, scale: [2]f64) -> (box: Badge_Box, ok: bool) {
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
	return {x0, y0, w, h}, true
}

// compose_badge paints an opaque rounded-free badge under premultiplied ink, so a
// label sprite drawn after the row ink hides the text beneath it.
@(private)
compose_badge :: proc(v: ^View, ink: ^text.Bitmap, bg: Rgba, ln: ^text.Line, pad: f64, scale: [2]f64, a: runtime.Allocator) -> (out: text.Bitmap, ok: bool) {
	box, valid := badge_bounds(ink, ln, pad, scale)
	if !valid {
		return {}, false
	}
	x0, y0, w, h := box.left, box.top, box.w, box.h
	stride := w * 4
	if h > text.MAX_BITMAP_BYTES / stride {return {}, false}
	pixels, err := make([]u8, stride * h, a)
	if err != nil {
		reject_frame(v, .Allocation)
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
	// Probe short labels directly from stack storage. Only a published map
	// key may outlive this call, and it always has an owning allocation.
	scratch: [256]u8
	key: string
	owned := false
	if len(str) <= len(scratch)-2 {
		copy(scratch[:], str)
		scratch[len(str)+1] = u8(slot) + '0'
		key = string(scratch[:len(str)+2])
	} else {
		k, err := strings.concatenate({str, "\x00", string([]u8{u8(slot) + '0'})}, v.allocator)
		if err != nil {reject_frame(v, .Allocation); return nil}
		key, owned = k, true
	}
	defer if owned {delete(key, v.allocator)}
	if l, ok := v.labels[key]; ok {
		if l.ok && l.scale == v.scale && sprite_live(l.sprite) {
			return l
		}
		if !retire_sprite(v, &l.sprite, true) {reject_frame(v, .Retained); return nil}
		old_key, _ := delete_key(&v.labels, key)
		delete(old_key, v.allocator)
		free(l, v.allocator)
	}
	if len(v.labels) >= LABEL_CAP {reject_frame(v, .Retained); return nil}
	if !owned {
		k, err := strings.clone(key, v.allocator)
		if err != nil {reject_frame(v, .Allocation); return nil}
		key, owned = k, true
	}
	ink, bg, pad, size := slot_style(slot)
	ln: text.Line
	if err := text.line_init(&ln, str, FONT_FAMILY, size, v.allocator); err != .None {
		reject_text(v, err)
		return nil
	}
	defer text.line_destroy(&ln)
	bm: text.Bitmap
	if err := text.rasterize(&bm, &ln, ink, v.scale, v.allocator); err != .None {
		reject_text(v, err)
		text.bitmap_destroy(&bm)
		return nil
	}
	defer text.bitmap_destroy(&bm)
	m := text.line_metrics(&ln)
	l, alloc_err := new(Label, v.allocator)
	if alloc_err != nil || l == nil {
		reject_frame(v, .Allocation)
		return nil
	}
	l.pad, l.asc, l.scale = pad, m.ascent, v.scale
	l.w, l.h = m.advance + 2 * pad, m.ascent + m.descent + 2 * pad
	up_ok := false
	if bg.a > 0 {
		composed, cok := compose_badge(v, &bm, bg, &ln, pad, v.scale, v.allocator)
		if cok {
			err := text.upload(&l.sprite, &v.painter, &composed)
			up_ok = err == .None
			if !up_ok {reject_text(v, err)}
			text.bitmap_destroy(&composed)
		}
	} else {
		err := text.upload(&l.sprite, &v.painter, &bm)
		up_ok = err == .None
		if !up_ok {reject_text(v, err)}
	}
	if !up_ok {
		text.sprite_destroy(&l.sprite)
		free(l, v.allocator)
		return nil
	}
	l.ok = true
	if _, err := map_insert(&v.labels, key, l); err != nil {
		reject_frame(v, .Allocation)
		text.sprite_destroy(&l.sprite)
		free(l, v.allocator)
		return nil
	}
	owned = false
	v.stats.labels_made += 1
	return l
}
