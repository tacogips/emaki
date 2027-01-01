#+build darwin
package rich_paint

// prepare_panel: turns one borrowed View into the reference operation sequence of
// design.md "Reviewed ordering invariant", stored as typed slabs plus adjacent spans.
//
//   1  gutter fill, then labels                 (gutter mask)
//   2  backgrounds, literally or with edits     (text mask)
//   3  ordinary rows, then sized/justified rows (ink, underline, strike per row)
//   4  composition strips over Row.marked, then every Row.caret
//   5  visible media slots through the provider callback
//
// Nothing is reordered, merged across different kinds or sorted. Empty and fully
// clipped operations are removed; every kept operation keeps its place.

import ga "../../vendor/gekko/atlas"
import "core:slice"
import "core:simd"
import rl "../rich_layout"
import gpu "../../vendor/gekko/gpu"
import text "../../vendor/gekko/text"

NO_FONT :: max(u32)

@(private)
Build :: struct {
	p:           ^Painter,
	fr:          ^Frame_Rec,
	view:        rl.View,
	rows:        []rl.Row,
	first_row:   int,
	params:      ^Panel_Params,
	origin:      [2]f64,
	text_mask:   gpu.Rect,
	gutter_mask: gpu.Rect,
	check_ascent: bool,
	floor:       int, // first span of this panel
}

// A glyph ink never reaches farther than this many font sizes from its pen; used only to
// skip rastering glyphs that cannot touch the mask. Exact visibility is decided after.
GLYPH_REACH :: rl.PAINT_GLYPH_REACH

// Relative tolerance (4 * 2^-23) for joining decoration intervals of adjacent f32 glyphs.
DECO_JOIN :: 4.76837158203125e-7

@(private = "file")
Strip :: struct {
	on:     bool,
	x0, x1: f64,
	deco:   rl.Decoration,
	ascent: f64,
	rise:   f64, // baseline shift of struck glyphs
}

@(private = "file")
ops_room :: proc(b: ^Build) -> Error {
	if len(b.fr.quads) + len(b.fr.draws) + len(b.fr.medias) >= b.p.limits.max_ops {
		return .Limit
	}
	return .None
}

// push_quad appends one straight-alpha fill clipped by `mask`, or nothing when it is
// empty or fully clipped. Invalid numbers are an error, never silently dropped.
@(private = "file")
push_quad :: proc(b: ^Build, rect, mask: gpu.Rect, color: Color) -> Error {
	if !color_ok(color) || !rect_finite(rect) || !rect_finite(mask) {
		return .Bad_Input
	}
	if color[3] == 0 || rect_empty(rect) || rect_empty(mask) {
		return .None
	}
	fr := b.fr
	q := gpu.Quad {
		bounds = rect,
		clip   = mask,
		rgba   = color,
	}
	if _, visible := gpu.quad_pixel_box(q, fr.logical.x, fr.logical.y, fr.pixels.x, fr.pixels.y); !visible {
		return .None
	}
	if err := ops_room(b); err != .None {
		return err
	}
	if _, aerr := append(&fr.quads, q); aerr != nil {
		return .Out_Of_Memory
	}
	if !span_append(&fr.spans, b.floor, .Quad, len(fr.quads) - 1, b.p.limits.max_span) {
		return .Out_Of_Memory
	}
	return .None
}

// push_draw appends one sprite draw if any pixel of it is visible inside `mask`.
@(private = "file")
push_draw :: proc(b: ^Build, e: ^Entry, baseline: [2]f64, mask: gpu.Rect) -> Error {
	if e.page == NO_PAGE || e.width <= 0 || e.height <= 0 || rect_empty(mask) {
		return .None
	}
	fr := b.fr
	// Placement is Gekko's own plan_draw (baseline snap, clip box, sprite and target
	// intersection). The stand-in sprite describes only the region; the texture is the page.
	sp := text.Sprite {
		texture = ga.borrow_texture(b.p.pages[e.page].texture),
		device  = gpu.borrow_device(b.p.renderer),
		width   = int(e.width),
		height  = int(e.height),
		left    = int(e.left),
		top     = int(e.top),
		scale   = fr.scale,
		ready   = true,
	}
	d := text.Draw {
		sprite   = &sp,
		baseline = baseline,
		clip     = mask,
	}
	pl, visible, perr := text.plan_draw(d, fr.logical.x, fr.logical.y, fr.pixels.x, fr.pixels.y, fr.scale)
	if perr != .None {
		return .Bad_Input
	}
	if !visible {
		return .None
	}
	// The hardware scissor is the panel clip box (clip ∩ target), shared by every glyph of
	// the panel so the encoder sets it once per run, like Gekko's Draw_Bind.scissor. The
	// sprite extent is enforced by the quad geometry and by the fragment bounds test
	// (Gekko atlas), and plan_draw already proved the sprite overlaps this box.
	clip_box, clip_ok := rect_pixel_box(mask, fr.logical.x, fr.logical.y, fr.pixels.x, fr.pixels.y)
	if !clip_ok {
		return .None
	}
	if err := ops_room(b); err != .None {
		return err
	}
	draw := Sprite_Draw {
		page    = e.page,
		atlas   = {e.x, e.y},
		size    = {e.width, e.height},
		origin  = {i32(pl.origin.x), i32(pl.origin.y)},
		scissor = {u32(clip_box.left), u32(clip_box.top), u32(clip_box.right), u32(clip_box.bottom)},
	}
	if _, aerr := append(&fr.draws, draw); aerr != nil {
		return .Out_Of_Memory
	}
	if !span_append(&fr.spans, b.floor, .Sprite, len(fr.draws) - 1, b.p.limits.max_span) {
		return .Out_Of_Memory
	}
	return .None
}

@(private = "file")
ensure_font :: proc(b: ^Build, glyph: rl.Glyph) -> (id: u32, err: Error) {
	face := glyph.face
	faces := b.view.faces
	details := b.view.details
	if face >= uint(len(faces)) || (len(details) > 0 && len(details) != len(faces)) {
		return 0, .Bad_Face
	}
	if cached := b.p.face_fonts[face]; cached != NO_FONT {
		return cached, .None
	}
	sample: string
	if glyph.bytes.from < glyph.bytes.to && glyph.bytes.to <= uint(len(b.view.text)) {
		sample = b.view.text[glyph.bytes.from:glyph.bytes.to]
	}
	detail: ^rl.Face_Detail
	if len(details) > 0 {
		detail = &details[face]
	}
	fid, ferr := font_resolve(b.p, faces[face].postscript_name, faces[face].size, sample, detail)
	if ferr != .None {
		return 0, ferr
	}
	if b.check_ascent && b.p.fonts[fid].ascent != b.view.face_ascents[face] {
		b.p.stats.ascent_mismatches += 1
		return 0, .Bad_Face
	}
	b.p.face_fonts[face] = fid
	return fid, .None
}

@(private = "file")
near_mask :: proc(pen: [2]f64, margin: f64, mask: gpu.Rect) -> bool {
	return pen.x >= mask.x - margin && pen.x <= mask.x + mask.width + margin && pen.y >= mask.y - margin && pen.y <= mask.y + mask.height + margin
}

// ---------------------------------------------------------------------------
// Validation

@(private = "file")
validate_meta :: proc(meta: Paint_Meta, backgrounds: int) -> Error {
	if len(meta.swaps) > 8 {
		return .Bad_Meta
	}
	for swap in meta.swaps {
		if !color_ok(swap.to) {
			return .Bad_Input
		}
	}
	for tint, i in meta.tints {
		if tint.bytes.from >= tint.bytes.to || (i > 0 && tint.bytes.from < meta.tints[i - 1].bytes.to) {
			return .Bad_Meta
		}
		if !color_ok(tint.color) {return .Bad_Input}
	}
	for c, i in meta.classes {
		if c.bytes.from > c.bytes.to {
			return .Bad_Meta
		}
		if i > 0 {
			prev := meta.classes[i - 1]
			if c.line < prev.line || (c.line == prev.line && c.bytes.from <= prev.bytes.from) {
				return .Bad_Meta
			}
		}
	}
	switch meta.selection {
	case .Native:
		if len(meta.edits) != 0 {
			return .Bad_Meta
		}
	case .Edited:
		if len(meta.edits) == 0 {
			return .Missing_Provenance
		}
	}
	cursor := 0
	for e in meta.edits {
		if e.remove < 0 || e.at < cursor || e.at > backgrounds || e.remove > backgrounds - e.at {
			return .Bad_Meta
		}
		if e.remove == 0 && len(e.rects) == 0 {
			return .Bad_Meta
		}
		if !color_ok(e.color) {
			return .Bad_Input
		}
		cursor = e.at + e.remove
	}
	return .None
}

@(private = "file")
validate_params :: proc(b: ^Build) -> Error {
	params := b.params
	view := b.view
	if !finite64(params.origin.x) || !finite64(params.origin.y) || !rect_finite(params.bounds) || !rect_finite(params.clip) {
		return .Bad_Input
	}
	if !color_ok(params.composition) || !color_ok(params.cursor) {
		return .Bad_Input
	}
	if params.content_key != view.inputs.content_key || params.font_key != view.inputs.font_key {
		return .Stale
	}
	vp := view.inputs.viewport
	if vp.w < 0 || vp.h < 0 {
		return .Bad_Input
	}
	g := params.gutter
	if g.enabled {
		if !finite32(g.size) || !(g.size > 0) || g.size > 4096 || len(g.family) > text.MAX_FAMILY_BYTES ||
		   !finite32(g.line_height) || !(g.line_height > 0) || !color_ok(g.background) || !color_ok(g.foreground) {
			return .Bad_Input
		}
		if f64(vp.x) < GUTTER_WIDTH {
			return .Bad_Input
		}
	}
	return validate_meta(params.meta, len(view.backgrounds))
}

// ---------------------------------------------------------------------------
// Phases

@(private = "file")
build_gutter :: proc(b: ^Build) -> Error {
	g := b.params.gutter
	vp := b.view.inputs.viewport
	left := f64(vp.x) - GUTTER_WIDTH + b.origin.x
	rect := gpu.Rect{left, f64(vp.y) + b.origin.y, GUTTER_WIDTH, f64(vp.h)}
	if err := push_quad(b, rect, b.gutter_mask, g.background); err != .None {
		return err
	}
	if rect_empty(b.gutter_mask) {
		return .None
	}
	font, ferr := label_font(b.p, g.family, g.size)
	if ferr != .None {
		return ferr
	}
	scale := b.fr.scale
	for &row, i in b.rows {
		b.p.stats.rows_walked += 1
		if row.block.present || row.visual.wrap_index != 0 {
			continue // media blocks consume a row but carry no number; continuations are never relabelled
		}
		if row.visual.line == max(uint) {
			return .Overflow
		}
		row_y := rl.row_top(b.view, b.first_row + i)
		if !finite32(row_y) || !finite32(row.height) {
			return .Bad_Input
		}
		number := u64(row.visual.line) + 1
		top := f64(row_y) + b.origin.y
		reach := f64(g.size) * 2
		if !finite64(top) {
			return .Bad_Input
		}
		if top + f64(g.line_height) + reach < b.gutter_mask.y || top - reach > b.gutter_mask.y + b.gutter_mask.height {
			continue
		}
		e, lerr := cache_label(b.p, font, number, scale, g.foreground)
		if lerr != .None {
			return lerr
		}
		x := max(0.0, GUTTER_WIDTH - e.metrics.advance - GUTTER_PAD)
		pen := [2]f64{left + x, text.baseline_y(e.metrics, top, f64(g.line_height))}
		if !finite64(pen.x) || !finite64(pen.y) {
			return .Bad_Input
		}
		if perr := push_draw(b, e, pen, b.gutter_mask); perr != .None {
			return perr
		}
	}
	return .None
}

@(private = "file")
swapped_color :: proc(color: Color, swaps: []Color_Swap) -> Color {
	for swap in swaps {
		if swap.from == color {
			return swap.to
		}
	}
	return color
}

// lifetime: the caller owns b and the frame-local swaps through this call.
@(private = "file")
push_background :: #force_inline proc(b: ^Build, bg: rl.Background, swaps: []Color_Swap, finite_mask: bool) -> Error {
	mask := b.text_mask
	rect := view_rect_to_rect(bg.rect, b.origin)
	if finite_mask &&
	   (rect.y >= mask.y + mask.height || rect.y + rect.height <= mask.y ||
	    rect.x >= mask.x + mask.width || rect.x + rect.width <= mask.x) {
		// The origin is finite f64 and the rectangle is f32. Finite f32
		// components cannot overflow f64 during translation or edge addition.
		Lanes :: #simd[4]f32
		coords := transmute(Lanes)bg.rect
		color := transmute(Lanes)bg.color
		finite := simd.lanes_le(simd.abs(coords), Lanes(max(f32)))
		in_range := simd.lanes_ge(color, Lanes(0)) & simd.lanes_le(color, Lanes(1))
		if simd.reduce_and(finite & in_range) != 0 {return .None}
	}
	// Preserve rejection of bad geometry and resolve swaps as usual.
	return push_quad(b, rect, mask, swapped_color(bg.color, swaps))
}

@(private = "file")
build_backgrounds :: proc(b: ^Build) -> Error {
	bgs := b.view.backgrounds
	finite_mask := rect_finite(b.text_mask)
	edits := b.params.meta.edits
	ei := 0
	i := 0
	for {
		if ei < len(edits) && edits[ei].at == i {
			e := edits[ei]
			for r in e.rects {
				if err := push_quad(b, view_rect_to_rect(r, b.origin), b.text_mask, e.color); err != .None {
					return err
				}
			}
			i += e.remove
			ei += 1
			continue
		}
		if i >= len(bgs) {
			break
		}
		if err := push_background(b, bgs[i], b.params.meta.swaps, finite_mask); err != .None {
			return err
		}
		i += 1
	}
	for bg in b.params.meta.under {
		if err := push_background(b, bg, nil, finite_mask); err != .None {
			return err
		}
	}
	return .None
}

@(private = "file")
build_glyph :: proc(b: ^Build, color: Color, g: rl.Glyph, baseline, rise: f32) -> Error {
	b.p.stats.glyphs_walked += 1
	if !color_ok(color) {
		return .Bad_Input
	}
	fid, ferr := ensure_font(b, g)
	if ferr != .None {
		return ferr
	}
	pen := [2]f64{f64(g.pen.x) + b.origin.x, f64(rl.pen_y(baseline, g.pen.y, rise)) + b.origin.y}
	if !finite64(pen.x) || !finite64(pen.y) {
		return .Bad_Input
	}
	scale := b.fr.scale
	LIMIT :: 1.0e9
	if !(abs(pen.x * scale.x) < LIMIT) || !(abs(pen.y * scale.y) < LIMIT) {
		return .Bad_Input
	}
	if color[3] == 0 || rect_empty(b.text_mask) {
		return .None
	}
	size := f64(b.view.faces[g.face].size)
	if !near_mask(pen, size * GLYPH_REACH, b.text_mask) {
		return .None
	}
	wx, phx := quantize_pen(pen.x * scale.x)
	wy, phy := quantize_pen(pen.y * scale.y)
	e, cerr := cache_glyph(b.p, fid, g.id, {phx, phy}, scale, color)
	if cerr != .None {
		return cerr
	}
	// The sprite is placed on the whole pixel; the phase lives inside the raster.
	return push_draw(b, e, {f64(wx) / scale.x, f64(wy) / scale.y}, b.text_mask)
}

@(private = "file")
flush_strip :: proc(b: ^Build, top, height, baseline: f32, s: ^Strip, strike: bool) -> Error {
	defer s.on = false
	thickness := f64(s.deco.thickness)
	if !s.on || !(s.x1 > s.x0) || !(thickness > 0) {
		return .None
	}
	// Odin's min/max swallow a NaN operand: corrupt row geometry is an error, not a guess.
	if !finite32(baseline) || !finite32(top) || !finite32(height) {
		return .Bad_Input
	}
	y: f64
	if strike {
		y = f64(baseline) - s.rise - 0.35 * s.ascent - thickness / 2
	} else {
		y = min(f64(baseline) + 1, f64(top) + f64(height) - thickness)
	}
	rect := gpu.Rect{s.x0 + b.origin.x, y + b.origin.y, s.x1 - s.x0, thickness}
	return push_quad(b, rect, b.text_mask, s.deco.color)
}

// build_decorations synthesizes one row's underline or strike from the union of the
// visual advance intervals of its glyphs. Only touching or overlapping strips of the
// same decoration (and face ascent for strikes) merge, so a bidi gap or a space between
// glyph runs stays a gap.
@(private = "file")
build_decorations :: proc(b: ^Build, row: ^rl.Row, top, baseline: f32, strike: bool) -> Error {
	s: Strip
	for piece in row.pieces {
		deco := piece.style.strike if strike else piece.style.underline
		if !deco.present {
			if err := flush_strip(b, top, row.height, baseline, &s, strike); err != .None {
				return err
			}
			continue
		}
		deco.value.color = swapped_color(deco.value.color, b.params.meta.swaps)
		if !color_ok(deco.value.color) || !finite32(deco.value.thickness) || deco.value.thickness < 0 {
			return .Bad_Input
		}
		for g in piece.glyphs {
			a := f64(g.pen.x)
			z := a + f64(g.advance.x)
			if z < a {
				a, z = z, a
			}
			if !finite64(a) || !finite64(z) {
				return .Bad_Input
			}
			ascent, rise := 0.0, 0.0
			if strike {
				rise = f64(piece.rise)
				if !finite64(rise) {
					return .Bad_Input
				}
				fid, ferr := ensure_font(b, g)
				if ferr != .None {
					return ferr
				}
				ascent = b.p.fonts[fid].ascent
			}
			// Origins and advances are f32, so a glyph that starts exactly where the previous
				// one ends may be a few f32 ULPs apart after the f64 sum. DECO_JOIN (relative,
				// 4 f32 ULPs) closes that and nothing visible: real gaps are a whitespace wide.
				join := DECO_JOIN * max(1.0, abs(a), abs(s.x1))
				if s.on && s.deco == deco.value && s.ascent == ascent && s.rise == rise && a <= s.x1 + join && z >= s.x0 - join {
				s.x0 = min(s.x0, a)
				s.x1 = max(s.x1, z)
				continue
			}
			if err := flush_strip(b, top, row.height, baseline, &s, strike); err != .None {
				return err
			}
			s = Strip{true, a, z, deco.value, ascent, rise}
		}
	}
	return flush_strip(b, top, row.height, baseline, &s, strike)
}

@(private = "file")
class_sized :: proc(classes: []Segment_Class, row: ^rl.Row) -> (sized: bool, err: Error) {
	if len(classes) == 0 {
		return false, .None
	}
	lo, hi := 0, len(classes)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		c := classes[mid]
		if c.line < row.visual.line || (c.line == row.visual.line && c.bytes.from < row.segment.from) {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	if lo < len(classes) && classes[lo].line == row.visual.line && classes[lo].bytes == row.segment {
		return classes[lo].sized, .None
	}
	return false, .Bad_Meta
}

// Find the first tint ending after this byte. A piece may start anywhere in
// the document, including in the middle of a tint on a wrapped row.
@(private = "file")
tint_start :: proc(tints: []Tint, at: uint) -> int {
	lo, hi := 0, len(tints)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if tints[mid].bytes.to <= at {lo = mid + 1} else {hi = mid}
	}
	return lo
}

@(private = "file")
build_text :: proc(b: ^Build) -> Error {
	classes := b.params.meta.classes
	tints := b.params.meta.tints
	passes := 2 if len(classes) > 0 else 1
	for pass in 0 ..< passes {
		for &row, i in b.rows {
			b.p.stats.rows_walked += 1
			if row.block.present {
					continue // media blocks are not text segments: no class, no glyphs
				}
				sized, cerr := class_sized(classes, &row)
			if cerr != .None {
				return cerr
			}
			if sized != (pass == 1) {
				continue
			}
			top := rl.row_top(b.view, b.first_row + i)
			baseline := rl.baseline_at(top, row.baseline_offset)
			for piece in row.pieces {
				color := swapped_color(piece.style.color, b.params.meta.swaps)
				if len(tints) == 0 {
					for g in piece.glyphs {
						if err := build_glyph(b, color, g, baseline, piece.rise); err != .None {return err}
					}
					continue
				}
				if len(piece.glyphs) == 0 {continue}
				index := tint_start(tints, piece.glyphs[0].bytes.from)
				for g in piece.glyphs {
					at := g.bytes.from
					// The visual glyph order can descend within a right-to-left run.
					for index > 0 && at < tints[index - 1].bytes.to {index -= 1}
					for index < len(tints) && at >= tints[index].bytes.to {index += 1}
					ink := color
					if index < len(tints) && at >= tints[index].bytes.from {ink = tints[index].color}
					if err := build_glyph(b, ink, g, baseline, piece.rise); err != .None {return err}
				}
			}
			if err := build_decorations(b, &row, top, baseline, false); err != .None {
				return err
			}
			if err := build_decorations(b, &row, top, baseline, true); err != .None {
				return err
			}
		}
	}
	return .None
}

@(private = "file")
build_overlays :: proc(b: ^Build) -> Error {
	for &row, i in b.rows {
		b.p.stats.rows_walked += 1
		if len(row.marked_local) == 0 {continue}
		top := rl.row_top(b.view, b.first_row + i)
		baseline := rl.baseline_at(top, row.baseline_offset)
		if !finite32(baseline) || !finite32(top) || !finite32(row.height) {
			return .Bad_Input
		}
		bottom := f64(top) + f64(row.height)
		for m in row.marked_local {
			rect := view_rect_to_rect(rl.row_local_rect_at(&row, m, top), b.origin)
			t := f64(COMPOSITION_THICKNESS)
			y := min(f64(baseline) + 1, bottom - t)
			rect.y = y + b.origin.y
			rect.height = t
			if err := push_quad(b, rect, b.text_mask, b.params.composition); err != .None {
				return err
			}
		}
	}
	if row, shown := rl.caret_row(b.view); shown && b.first_row <= row && row < b.first_row + len(b.rows) {
		caret := rl.row_caret(b.view, row)
		rect := view_rect_to_rect(caret.value, b.origin)
		mask := b.text_mask
		if value, ok := b.view.caret.?; ok && value.bar && !rect_empty(mask) {
			left := max(mask.x - rect.width, b.params.clip.x, 0)
			if b.params.gutter.enabled {left = max(left, b.gutter_mask.x + b.gutter_mask.width)}
			if rect.x - rect.width >= left {
				rect.x -= rect.width
				mask.width += mask.x - left
				mask.x = left
			} else {
				rect.width = min(rect.width, 1)
			}
		}
		if err := push_quad(b, rect, mask, b.params.cursor); err != .None {
			return err
		}
	}
	return .None
}

@(private = "file")
media_less :: proc(a, c: Media_Index) -> bool {
	return a.id < c.id
}

// build_media matches raw_media with media by ID from the same snapshot and keeps
// provider child order (the order of raw_media). A slot whose published clip is absent
// is fully hidden. The full translated slot is passed on; only the clip is reduced.
@(private = "file")
build_media :: proc(b: ^Build) -> Error {
	view := b.view
	provider := b.params.media
	// The pairing is validated even without a provider (only the emission is skipped), so
	// a corrupt snapshot is rejected the same way whether or not media is drawn.
	emit := provider.draw != nil
	if len(view.media) > len(view.raw_media) {
		return .Mismatch
	}
	if len(view.raw_media) == 0 {
		return .None
	}
	// Duplicate raw IDs would make the pairing ambiguous: sorted copy, O(M log M).
	clear(&b.p.raw_index)
	for m, i in view.raw_media {
		if _, aerr := append(&b.p.raw_index, Media_Index{m.id, i}); aerr != nil {
			return .Out_Of_Memory
		}
	}
	raws := b.p.raw_index[:]
	slice.sort_by(raws, media_less)
	for i in 1 ..< len(raws) {
		if raws[i].id == raws[i - 1].id {
			return .Mismatch
		}
	}
	clear(&b.p.media_index)
	for m, i in view.media {
		if _, aerr := append(&b.p.media_index, Media_Index{m.id, i}); aerr != nil {
			return .Out_Of_Memory
		}
	}
	idx := b.p.media_index[:]
	slice.sort_by(idx, media_less)
	for i in 1 ..< len(idx) {
		if idx[i].id == idx[i - 1].id {
			return .Mismatch
		}
	}
	matched := 0
	for raw in view.raw_media {
		lo, hi := 0, len(idx)
		for lo < hi {
			mid := lo + (hi - lo) / 2
			if idx[mid].id < raw.id {
				lo = mid + 1
			} else {
				hi = mid
			}
		}
		if lo >= len(idx) || idx[lo].id != raw.id {
			continue // fully clipped away: no published slot
		}
		matched += 1
		pub := view.media[idx[lo].index]
		slot, clip, box, valid, visible := media_placement(raw.rect, pub.rect, b.origin, b.text_mask, b.fr.logical, b.fr.pixels)
		if !valid {
			return .Mismatch
		}
		if !emit || !visible {
			continue
		}
		if err := ops_room(b); err != .None {
			return err
		}
		op := Media_Op{raw.id, slot, clip, box}
		if _, aerr := append(&b.fr.medias, op); aerr != nil {
			return .Out_Of_Memory
		}
		if !span_append(&b.fr.spans, b.floor, .Media, len(b.fr.medias) - 1, b.p.limits.max_span) {
			return .Out_Of_Memory
		}
	}
	if matched != len(view.media) {
		return .Mismatch // a published slot without a raw slot
	}
	return .None
}

// The layout range is valid for the viewport it was built for. Check the
// actual masks and reach once before the phases share that row slice.
// lifetime: build_panel owns b. The layout plan owns the returned rows.
@(private)
panel_rows :: proc(b: ^Build, text_rect, gutter_rect: gpu.Rect) -> (window: [2]int, accepted: bool) {
	rows, known := rl.paint_rows(b.view)
	hint, _ := b.view.paint_reach.?
	all_rows := [2]int{0, len(b.view.rows)}
	if !known || len(b.view.face_ascents) != len(b.view.faces) ||
	   len(b.view.details) != len(b.view.faces) ||
	   !finite64(b.origin.x) || !(abs(b.origin.y) <= f64(1 << 32)) {
		return all_rows, false
	}

	if !mask_contained(b.text_mask, text_rect) {
		return all_rows, false
	}
	g := b.params.gutter
	if g.enabled && (!(rl.paint_gutter_reach(g.size, g.line_height) <= hint.margin) ||
	                 !mask_contained(b.gutter_mask, gutter_rect)) {
		return all_rows, false
	}
	for face in b.view.faces {
		if !(f64(face.size) * GLYPH_REACH <= hint.margin) {
			return all_rows, false
		}
	}
	return rows, true
}

// Check in target coordinates. Compare extents with the same edge subtraction
// used by rect_intersect so re-adding a rounded width cannot reject its result.
@(private = "file")
mask_contained :: proc(mask, limits: gpu.Rect) -> bool {
	return rect_empty(mask) ||
	       (mask.x >= limits.x && mask.y >= limits.y &&
	        mask.width <= limits.x + limits.width - mask.x &&
	        mask.height <= limits.y + limits.height - mask.y)
}

// lifetime: b belongs to the query or prepare call and borrows the frame and view.
@(private = "file")
panel_geometry :: proc(b: ^Build) -> ([2]int, bool) {
	b.origin = b.params.origin
	full := gpu.Rect{0, 0, b.fr.logical.x, b.fr.logical.y}
	panel_clip := rect_intersect(rect_intersect(b.params.bounds, b.params.clip), full)
	vp := b.view.inputs.viewport
	text_rect := irect_to_rect(vp, b.origin)
	b.text_mask = rect_intersect(text_rect, panel_clip)
	gutter_rect: gpu.Rect
	if b.params.gutter.enabled {
		gutter_rect = gpu.Rect{f64(vp.x) - GUTTER_WIDTH + b.origin.x, f64(vp.y) + b.origin.y, GUTTER_WIDTH, f64(vp.h)}
		b.gutter_mask = rect_intersect(gutter_rect, panel_clip)
	}
	return panel_rows(b, text_rect, gutter_rect)
}

@(private = "file")
build_panel :: proc(b: ^Build) -> Error {
	if err := validate_params(b); err != .None {
		return err
	}
	window, accepted := panel_geometry(b)
	b.check_ascent = accepted
	b.rows = b.view.rows[window[0]:window[1]]
	b.first_row = window[0]
	if !accepted && b.view.paint_reach != nil {
		b.p.stats.range_refused += 1
	}
	if resize(&b.p.face_fonts, len(b.view.faces)) != nil {
		return .Out_Of_Memory
	}
	for &v in b.p.face_fonts {
		v = NO_FONT
	}
	if b.params.gutter.enabled {
		if err := build_gutter(b); err != .None {
			return err
		}
	}
	if err := build_backgrounds(b); err != .None {
		return err
	}
	if err := build_text(b); err != .None {
		return err
	}
	if err := build_overlays(b); err != .None {
		return err
	}
	return build_media(b)
}

// lifetime: the painter owns the returned frame; params is borrowed for validation.
@(private = "file")
panel_frame :: proc(p: ^Painter, frame: Frame_Handle, params: ^Panel_Params) -> (^Frame_Rec, Error) {
	if p == nil || !p.ready {return nil, .Not_Ready}
	if painter_excluded(p) {return nil, .Busy}
	if params == nil {return nil, .Bad_Input}
	if _, err := ledger_check_open(&p.ledger, frame); err != .None {return nil, err}
	fr := frame_rec(p, frame.slot)
	if fr.binding.owner != 0 {return nil, .Busy}
	return fr, .None
}

// Returns the half-open range prepare_panel will walk for the same frame,
// view and parameters. The query does not reserve space or change counters.
// lifetime: the caller owns the painter, view borrow and params for this call.
panel_row_range :: proc(p: ^Painter, frame: Frame_Handle, view: rl.View, params: ^Panel_Params) -> ([2]int, Error) {
	fr, admission := panel_frame(p, frame, params)
	if admission != .None {return {}, admission}
	b := Build{fr = fr, view = view, params = params}
	if err := validate_params(&b); err != .None {return {}, err}
	window, _ := panel_geometry(&b)
	return window, .None
}

// prepare_panel builds the panel's operations from `view` (borrowed only during this
// call; every retained value is copied) and pins the sprites it references. The View
// and params must come from the same layout build: content_key and font_key must match.
// Any failure leaves the frame, earlier panels and the pin counts exactly as before.
prepare_panel :: proc(p: ^Painter, frame: Frame_Handle, view: rl.View, params: ^Panel_Params) -> (Panel_Handle, Error) {
	fr, admission := panel_frame(p, frame, params)
	if admission != .None {
		return {}, admission
	}
	nq, nd, nm, ns := len(fr.quads), len(fr.draws), len(fr.medias), len(fr.spans)
	b := Build {
		p      = p,
		fr     = fr,
		view   = view,
		params = params,
		floor  = ns,
	}
	// Reserve the panel record first so publishing it cannot fail after the ledger pinned.
	if reserve(&fr.panels, len(fr.panels) + 1) != nil {
		return {}, .Out_Of_Memory
	}
	clear(&p.scratch_pages)
	p.cold_hit = false
	err := build_panel(&b)
	handle: Panel_Handle
	if err == .None {
		handle, err = ledger_prepare(&p.ledger, frame, p.scratch_pages[:])
	}
	if err == .None {
		append(&fr.panels, Panel_Rec{span_first = ns, span_count = len(fr.spans) - ns, provider = params.media})
		if p.cold_hit {
			p.stats.cold_panels += 1
		} else {
			p.stats.warm_panels += 1
		}
	}
	cache_release_holds(p)
	if err != .None {
		_ = resize(&fr.quads, nq)
		_ = resize(&fr.draws, nd)
		_ = resize(&fr.medias, nm)
		_ = resize(&fr.spans, ns)
		return {}, err
	}
	return handle, .None
}
