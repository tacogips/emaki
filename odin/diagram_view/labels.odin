#+build darwin
package emaki_diagram_view

import "core:fmt"
import "core:strings"
import "core:unicode"
import "core:unicode/utf8"
import dg "../diagram"
import gpu "../../vendor/gekko/gpu"
import text "../../vendor/gekko/text"

// Label text in the mixed pass. Lines are shaped, rasterized and uploaded during
// preparation, cached as premultiplied sprites keyed by text, family, size, color and both
// device scales, and drawn between the path draws with the text painter's own pipeline.

@(private)
label_key :: proc(b: ^Builder, str: string, size: f64, rgba: Rgba) -> (key: string, ok: bool) {
	// The numeric header is at most 3 * 16 + 4 * 8 hex digits plus 7 separators, well under
	// the stack buffer, so formatting cannot truncate and never allocates.
	hdr: [192]u8
	head := fmt.bprintf(
		hdr[:],
		"%x|%x|%x|%x|%x|%x|%x|",
		transmute(u64)size,
		transmute(u32)rgba[0],
		transmute(u32)rgba[1],
		transmute(u32)rgba[2],
		transmute(u32)rgba[3],
		transmute(u64)b.scale.x,
		transmute(u64)b.scale.y,
	)
	prefix_len, nok := checked_add(u64(len(head)) + 1, u64(len(b.family)))
	n, nok2 := checked_add(prefix_len, u64(len(str)))
	if !nok || !nok2 || n > u64(max(int)) {return "", false}
	// One checked allocation of the exact size; a failed allocation is reported, never a
	// truncated key.
	buf, aerr := make([]u8, int(n), b.allocator)
	if aerr != nil {return "", false}
	at := copy(buf, head)
	at += copy(buf[at:], b.family)
	buf[at] = '|'
	at += 1
	copy(buf[at:], str)
	return string(buf), true
}

// The sprite of one unwrapped line. The returned record carries one reference for the caller
// (`rec_release` it, or hand it to `push_sprite`). A miss shapes (unless `pre` is an already
// shaped line of `str`), rasterizes and uploads; those temporaries are destroyed before
// return. New cache entries are tracked for rollback, and a hit that raises the `used`
// stamp of an older entry records the previous stamp so a failed candidate restores it.
// Every record is allocated from, and freed to, the view allocator (`Sprite_Rec.alloc`).
@(private)
sprite_acquire :: proc(b: ^Builder, str: string, size: f64, rgba: Rgba, pre: ^text.Line = nil) -> (rec: ^Sprite_Rec, err: Error) {
	v := b.v
	a := b.allocator
	key, kok := label_key(b, str, size, rgba)
	if !kok {return nil, .Allocation}
	if hit, ok := v.cache[key]; ok {
		delete(key, a)
		if hit.used != v.generation + 1 {
			if _, aerr := append(&b.touched, Touch{hit, hit.used}); aerr != nil {return nil, .Allocation}
			hit.used = v.generation + 1
		}
		hit.refs += 1
		b.hits += 1
		return hit, .None
	}
	line: text.Line
	ln := pre
	if ln == nil {
		nb, nok := checked_add(b.shaped_bytes, u64(len(str)))
		if !nok || nb > v.limits.shaped_bytes {
			delete(key, a)
			return nil, .Limit
		}
		b.shaped_bytes = nb
		if e := text.line_init(&line, str, b.family, size, a); e != .None {
			delete(key, a)
			return nil, to_error_text(e)
		}
		ln = &line
	}
	defer if pre == nil {text.line_destroy(&line)}
	bm: text.Bitmap
	if e := text.rasterize(&bm, ln, rgba, b.scale, a); e != .None {
		delete(key, a)
		return nil, to_error_text(e)
	}
	defer text.bitmap_destroy(&bm)
	// Checked payload (w * h * 4 + record + key), then the whole retained budget.
	pix, ok1 := checked_mul(u64(max(bm.width, 0)), u64(max(bm.height, 0)))
	px4, ok2 := checked_mul(pix, 4)
	p1, ok3 := checked_add(px4, size_of(Sprite_Rec))
	payload, ok4 := checked_add(p1, u64(len(key)))
	total, ok5 := candidate_total(b, payload)
	if !(ok1 && ok2 && ok3 && ok4 && ok5) || total > v.limits.retained_bytes {
		delete(key, a)
		return nil, .Limit
	}
	r := new(Sprite_Rec, a)
	if r == nil {
		delete(key, a)
		return nil, .Allocation
	}
	r.alloc = a
	r.metrics = text.line_metrics(ln)
	if e := text.upload(&r.sprite, v.text_painter, &bm); e != .None {
		free(r, a)
		delete(key, a)
		return nil, to_error_text(e)
	}
	r.bytes = payload
	r.refs = 2 // the cache and the caller
	r.used = v.generation + 1
	if map_insert(&v.cache, key, r) == nil {
		text.sprite_destroy(&r.sprite)
		free(r, a)
		delete(key, a)
		return nil, .Allocation
	}
	if _, aerr := append(&b.new_keys, key); aerr != nil {
		dk, dv := delete_key(&v.cache, key)
		if dv != nil {
			text.sprite_destroy(&dv.sprite)
			free(dv, a)
		}
		delete(dk, a)
		return nil, .Allocation
	}
	v.cache_bytes += payload
	b.made += 1
	return r, .None
}

// Plans and records one sprite draw. Consumes the caller's reference of `rec`.
@(private)
push_sprite :: proc(b: ^Builder, rec: ^Sprite_Rec, baseline: [2]f64, clip: gpu.Rect) -> Error {
	f := b.frame
	if len(f.sprites) >= b.v.limits.sprites {
		rec_release(rec)
		return .Limit
	}
	lw, lh := b.target.logical.x, b.target.logical.y
	w, h := b.target.pixels.x, b.target.pixels.y
	prepared, visible, perr := text.prepare_sprite(text.Draw{sprite = &rec.sprite, baseline = baseline, clip = clip}, {lw, lh}, {w, h}, b.scale)
	if perr != .None {
		rec_release(rec)
		return to_error_text(perr)
	}
	if !visible {
		rec_release(rec)
		return .None
	}
	op := Sprite_Op{rec = rec, prepared = prepared}
	if _, aerr := append(&f.sprites, op); aerr != nil {
		rec_release(rec)
		return .Allocation
	}
	if e := charge(b, size_of(Sprite_Op)); e != .None {return e}
	return push_span(b, .Sprites, len(f.sprites) - 1)
}

@(private)
split_hard_lines :: proc(s: string, out: ^[dynamic]string) -> Error {
	clear(out)
	start := 0
	i := 0
	for i < len(s) {
		r, w := utf8.decode_rune_in_string(s[i:])
		if text.is_hard_break(r) {
			if _, aerr := append(out, s[start:i]); aerr != nil {return .Allocation}
			width := w
			if r == '\r' && i + w < len(s) && s[i + w] == '\n' {width += 1}
			i += width
			start = i
		} else {
			i += w
		}
	}
	if _, aerr := append(out, s[start:]); aerr != nil {return .Allocation}
	return .None
}

@(private)
ends_with_space :: proc(s: string, end: int) -> bool {
	if end <= 0 {return false}
	r, _ := utf8.decode_last_rune_in_string(s[:end])
	return unicode.is_space(r)
}

// Wraps one hard line to `width` points by measured width: at whitespace first, then at
// grapheme stops, always consuming at least one cluster.
//
// The unwrapped line is never rasterized, uploaded or cached unless it fits: a read-only
// cache probe decides whether it is already known to fit; otherwise it is shaped exactly
// once. A fitting line hands that shaped line to `sprite_acquire` (no second shaping); a
// longer one is split directly from the shaper's stops, so a paragraph whose unwrapped
// bitmap would exceed the Gekko bitmap limits wraps into small valid pieces.
@(private)
wrap_hard_line :: proc(b: ^Builder, hard: string, size: f64, width: f64, rgba: Rgba) -> Error {
	if len(hard) == 0 || !(width > 0) {
		if _, aerr := append(&b.vis_lines, hard); aerr != nil {return .Allocation}
		return .None
	}
	{
		key, kok := label_key(b, hard, size, rgba)
		if !kok {return .Allocation}
		defer delete(key, b.allocator)
		if hit, ok := b.v.cache[key]; ok && hit.metrics.advance <= width {
			if _, perr := append(&b.vis_lines, hard); perr != nil {return .Allocation}
			return .None
		}
	}

	nb, nok := checked_add(b.shaped_bytes, u64(len(hard)))
	if !nok || nb > b.v.limits.shaped_bytes {return .Limit}
	b.shaped_bytes = nb
	line: text.Line
	if e := text.line_init(&line, hard, b.family, size, b.allocator); e != .None {return to_error_text(e)}
	defer text.line_destroy(&line)
	if text.line_metrics(&line).advance <= width {
		// Fits: warm the cache from the line already shaped, then let draw_label hit it.
		rec, aerr := sprite_acquire(b, hard, size, rgba, &line)
		if aerr != .None {return aerr}
		rec_release(rec)
		if _, perr := append(&b.vis_lines, hard); perr != nil {return .Allocation}
		return .None
	}
	stops := text.line_stops(&line)
	// Stops must be strictly increasing in bytes to be usable; otherwise keep one line.
	usable := len(stops) >= 2
	for k in 1 ..< len(stops) {
		if stops[k].byte_offset <= stops[k - 1].byte_offset {usable = false}
	}
	if !usable {
		if _, perr := append(&b.vis_lines, hard); perr != nil {return .Allocation}
		return .None
	}
	last := len(stops) - 1
	first := 0
	for first < last {
		x0 := stops[first].primary
		reach := first
		for k in first + 1 ..= last {
			if stops[k].primary - x0 <= width {
				reach = k
			} else {
				break
			}
		}
		if reach == first {reach = first + 1}
		end := reach
		if reach < last {
			for k := reach; k > first; k -= 1 {
				if ends_with_space(hard, stops[k].byte_offset) {
					end = k
					break
				}
			}
		}
		piece := strings.trim_right_space(hard[stops[first].byte_offset:stops[end].byte_offset])
		if _, perr := append(&b.vis_lines, piece); perr != nil {return .Allocation}
		first = end
	}
	return .None
}

// Prepares the wrapped lines independently of their eventual placement.
@(private)
label_lines :: proc(b: ^Builder, str: string, bounds: gpu.Rect, font_pt: f64) -> Error {
	clear(&b.vis_lines)
	if len(str) == 0 {return .None}
	if !dg.is_finite(font_pt) || !dg.is_finite(bounds.x) || !dg.is_finite(bounds.y) || !dg.is_finite(bounds.width) || !dg.is_finite(bounds.height) {
		return .Bad_Input
	}
	size := max(font_pt, 1.0)
	if size > text.MAX_FONT_SIZE {return .Limit}
	if len(str) > b.v.limits.label_bytes - b.label_bytes {return .Limit}
	b.label_bytes += len(str)
	if !text.utf8_strict_valid(str) {return .Bad_Input}
	if rect_empty(rect_intersect(b.eff, bounds)) {return .None}
	rgba := hsl_to_rgba(GRAY_15_HSL, 1.0)
	if e := split_hard_lines(str, &b.hard_lines); e != .None {return e}
	for hard in b.hard_lines {
		if e := wrap_hard_line(b, hard, size, bounds.width, rgba); e != .None {return e}
	}
	return .None
}

@(private)
draw_label :: proc(b: ^Builder, str: string, bounds: gpu.Rect, font_pt: f64) -> Error {
	if e := label_lines(b, str, bounds, font_pt); e != .None {return e}
	return draw_label_lines(b, bounds, max(font_pt, 1))
}

@(private)
draw_label_lines :: proc(b: ^Builder, bounds: gpu.Rect, size: f64) -> Error {
	clip := rect_intersect(b.eff, bounds)
	if rect_empty(clip) {return .None}
	rgba := hsl_to_rgba(GRAY_15_HSL, 1.0)
	n := len(b.vis_lines)
	line_h := 1.2 * size
	y0 := bounds.y + (bounds.height - line_h * f64(n)) / 2.0
	cx := bounds.x + bounds.width / 2.0
	for piece, i in b.vis_lines {
		if len(piece) == 0 {continue}
		rec, aerr := sprite_acquire(b, piece, size, rgba)
		if aerr != .None {return aerr}
		if e := draw_label_line(b, rec, cx, y0 + line_h * f64(i), line_h, clip); e != .None {return e}
	}
	return .None
}

@(private)
draw_label_line :: proc(b: ^Builder, rec: ^Sprite_Rec, cx, top, line_h: f64, clip: gpu.Rect) -> Error {
	baseline := text.baseline_y(rec.metrics, top, line_h)
	pen := text.centered_pen_x(rec.metrics, cx)
	return push_sprite(b, rec, {pen, baseline}, clip)
}
