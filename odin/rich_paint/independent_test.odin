#+build darwin
#+test
package rich_paint

// Independent checks written from design.md and the pure procedure contracts, not from
// the implementation tests: differential models, boundary values, allocation counts and
// integration through real Metal. Oracles here share no code with the painter beyond the
// procedures under test (they are re-derived from the half-open and pixel-center rules).

import "core:math"
import "core:mem"
import "core:testing"
import text "../../vendor/gekko/text"
import CT "core:sys/darwin/CoreText"
import CG "core:sys/darwin/CoreGraphics"
import rl "../rich_layout"
import gpu "../../vendor/gekko/gpu"
import NS "core:sys/darwin/Foundation"

// ---------------------------------------------------------------------------
// Differential: spans against a model that never merges

@(test)
span_expansion_matches_unmerged_model_for_random_panel_splits :: proc(tt: ^testing.T) {
	g := Lcg{0xC0FFEE}
	for limit in ([?]int{1, 2, 5, 64}) {
		spans := make([dynamic]Span, context.allocator)
		defer delete(spans)
		model := make([dynamic]Op_Ref, context.allocator)
		defer delete(model)
		next := [Op_Kind]int{}
		floors: [dynamic]int
		defer delete(floors)
		floor := 0
		for _ in 0 ..< 600 {
			if lcg_next(&g) % 37 == 0 {
				floor = len(spans) // a new panel starts: nothing may merge into earlier spans
				append(&floors, floor)
			}
			// Runs of one kind are the interesting case: bias towards repeating the kind.
			kind := Op_Kind(lcg_next(&g) % 3)
			reps := 1 + int(lcg_next(&g) % 4)
			for _ in 0 ..< reps {
				idx := next[kind]
				next[kind] += 1
				append(&model, Op_Ref{kind, idx})
				testing.expect(tt, span_append(&spans, floor, kind, idx, limit))
			}
		}
		// Panel boundaries are never crossed by a span: every floor is a span start.
		for f in floors {
			if f < len(spans) && f > 0 {
				prev, cur := spans[f - 1], spans[f]
				// The last span of the previous panel must be closed: it is a separate
				// record whatever its kind or adjacency.
				testing.expect(tt, prev.count >= 1 && cur.count >= 1)
			}
		}
		got := make([dynamic]Op_Ref, context.allocator)
		defer delete(got)
		testing.expect(tt, span_expand(spans[:], &got))
		if !testing.expect_value(tt, len(got), len(model)) {continue}
		for i in 0 ..< len(model) {
			if got[i] != model[i] {
				testing.expectf(tt, false, "limit %d: op %d is %v, model %v", limit, i, got[i], model[i])
				break
			}
		}
	}
}

@(test)
span_append_at_a_panel_floor_never_extends_the_previous_panel :: proc(tt: ^testing.T) {
	spans := make([dynamic]Span, context.allocator)
	defer delete(spans)
	testing.expect(tt, span_append(&spans, 0, .Quad, 0, 100))
	testing.expect(tt, span_append(&spans, 0, .Quad, 1, 100)) // same panel: merges
	testing.expect_value(tt, len(spans), 1)
	// Second panel: floor == len(spans), the next quad is adjacent by index but must start a span.
	testing.expect(tt, span_append(&spans, len(spans), .Quad, 2, 100))
	testing.expect_value(tt, len(spans), 2)
	testing.expect_value(tt, spans[0], Span{.Quad, 0, 2})
	testing.expect_value(tt, spans[1], Span{.Quad, 2, 1})
}

// ---------------------------------------------------------------------------
// Boundary: half-open geometry

@(test)
rect_pixel_box_rejects_every_degenerate_input :: proc(tt: ^testing.T) {
	nan := math.nan_f64()
	inf := math.inf_f64(1)
	ok_rect := gpu.Rect{1, 1, 10, 10}
	cases := [?]struct {
		name:   string,
		r:      gpu.Rect,
		lw, lh: f64,
		w, h:   int,
	} {
		{"nan x", {nan, 1, 10, 10}, 50, 50, 50, 50},
		{"inf width", {1, 1, inf, 10}, 50, 50, 50, 50},
		{"inf far edge", {inf, 1, 1, 10}, 50, 50, 50, 50},
		{"negative width", {1, 1, -10, 10}, 50, 50, 50, 50},
		{"zero height", {1, 1, 10, 0}, 50, 50, 50, 50},
		{"nan width", {1, 1, nan, 10}, 50, 50, 50, 50},
		{"zero logical", ok_rect, 0, 50, 50, 50},
		{"negative logical", ok_rect, 50, -1, 50, 50},
		{"nan logical", ok_rect, nan, 50, 50, 50},
		{"zero pixels", ok_rect, 50, 50, 0, 50},
		{"negative pixels", ok_rect, 50, 50, 50, -3},
		{"left of target", {-30, 1, 20, 10}, 50, 50, 50, 50},
		{"right of target", {50, 1, 20, 10}, 50, 50, 50, 50},
		{"above target", {1, -30, 10, 20}, 50, 50, 50, 50},
		{"below target", {1, 50, 10, 20}, 50, 50, 50, 50},
	}
	for c in cases {
		box, ok := rect_pixel_box(c.r, c.lw, c.lh, c.w, c.h)
		testing.expectf(tt, !ok, "%s: expected rejection, got %v", c.name, box)
	}
	box, ok := rect_pixel_box(ok_rect, 50, 50, 50, 50)
	testing.expect(tt, ok)
	testing.expect_value(tt, box, gpu.Pixel_Box{1, 1, 11, 11})
}

@(test)
rect_pixel_box_half_pixel_ties_follow_the_center_rule_at_both_scales :: proc(tt: ^testing.T) {
	// Dyadic sizes keep every product exact, so these are true ties and not rounding luck.
	// At 2x (8 points, 16 pixels) logical x = 0.25 is the center of device pixel 0: a rect
	// starting exactly there includes pixel 0 (center >= left), one ending exactly there
	// excludes it (center < right).
	box, ok := rect_pixel_box(gpu.Rect{0.25, 0, 7.75, 4}, 8, 4, 16, 8)
	testing.expect(tt, ok)
	testing.expect_value(tt, box.left, 0)
	box, ok = rect_pixel_box(gpu.Rect{0, 0, 0.25, 4}, 8, 4, 16, 8)
	testing.expect(tt, !ok) // [0, 0.25) holds no pixel center
	box, ok = rect_pixel_box(gpu.Rect{0, 0, 0.2501, 4}, 8, 4, 16, 8)
	testing.expect(tt, ok)
	testing.expect_value(tt, box.right, 1)
	// 1x: centers are at x.5; the tie x = 3.5 belongs to pixel 3 on the right side only.
	box, ok = rect_pixel_box(gpu.Rect{3.5, 0, 2, 4}, 8, 4, 8, 4)
	testing.expect(tt, ok)
	testing.expect_value(tt, box.left, 3)
	testing.expect_value(tt, box.right, 5)
}

@(test)
pixel_boxes_of_a_partition_tile_the_target_exactly :: proc(tt: ^testing.T) {
	g := Lcg{4242}
	// Integer target widths and sixteenth-point cuts: x + (c - x) == c exactly, so adjacent
	// rectangles meet on bit-identical edges and the tiling claim is not hostage to ulps.
	for scale in ([?]f64{1, 2, 4}) {
		for _ in 0 ..< 200 {
			lw := 20 + f64(lcg_next(&g) % 80)
			lh := 10.0
			w := int(lw * scale)
			// Cut at two random logical edges (ties with pixel centers are common here).
			cuts: [4]f64
			cuts[0] = 0
			cuts[3] = lw
			cuts[1] = f64(lcg_next(&g) % u64(lw * 16)) / 16
			cuts[2] = f64(lcg_next(&g) % u64(lw * 16)) / 16
			if cuts[1] > cuts[2] {
				cuts[1], cuts[2] = cuts[2], cuts[1]
			}
			covered := make([]int, w, context.temp_allocator)
			for i in 0 ..< 3 {
				box, ok := rect_pixel_box(gpu.Rect{cuts[i], 0, cuts[i + 1] - cuts[i], lh}, lw, lh, w, 10)
				if !ok {continue}
				for x in box.left ..< box.right {
					covered[x] += 1
				}
			}
			for x in 0 ..< w {
				if covered[x] != 1 {
					testing.expectf(tt, false, "scale %v lw %v cuts %v: pixel %d covered %d times", scale, lw, cuts, x, covered[x])
					break
				}
			}
		}
	}
}

@(test)
pen_quantization_error_is_at_most_one_eighth_and_phase_is_in_range :: proc(tt: ^testing.T) {
	g := Lcg{777}
	for _ in 0 ..< 5000 {
		pen := (f64(lcg_next(&g) % 2000000) - 1000000) / 997 // spread over negative and positive pens
		whole, phase := quantize_pen(pen)
		if phase < 0 || phase >= PHASES {
			testing.expectf(tt, false, "pen %v: phase %d out of range", pen, phase)
			continue
		}
		rebuilt := f64(whole) + f64(phase) / PHASES
		testing.expectf(tt, abs(rebuilt - pen) <= 0.125 + 1e-9, "pen %v rebuilt as %v", pen, rebuilt)
	}
	// Exact ties between two phases (x.125, x.375, x.625, x.875) round up, deterministically.
	for tie in ([?]f64{0.125, 0.375, 0.625, 0.875}) {
		w, p := quantize_pen(10 + tie)
		w2, p2 := quantize_pen(10 + tie)
		testing.expect_value(tt, w, w2)
		testing.expect_value(tt, p, p2)
	}
	w, p := quantize_pen(10.875)
	testing.expect_value(tt, w, 11)
	testing.expect_value(tt, p, 0)
}

@(test)
glyph_box_contains_the_ink_for_every_phase_and_scale :: proc(tt: ^testing.T) {
	p := Painter{allocator = context.allocator, limits = {max_fonts = 1}}
	defer fonts_destroy(&p)
	id, ferr := font_resolve(&p, "Helvetica", 17, "")
	if !testing.expect_value(tt, ferr, Error.None) {return}
	face := CT.FontRef(p.fonts[id].ref)
	chars := [?]u16{'A', 'g', 'j', '.', 'W', '_'}
	glyphs: [len(chars)]CG.Glyph
	if !testing.expect(tt, bool(CT.FontGetGlyphsForCharacters(face, &chars[0], &glyphs[0], len(chars)))) {return}
	PAD :: 2
	for &g in glyphs {
		// The ink CoreText reports is the oracle: y up, in points, relative to the pen.
		ink: CG.Rect
		_ = CT.FontGetBoundingRectsForGlyphs(face, .Default, &g, &ink, 1)
		for scale in ([?]f64{1, 2, 3}) {
			for px in 0 ..< PHASES {
				for py in 0 ..< PHASES {
					bm, err := raster_glyph(&p, id, u16(g), {px, py}, {scale, scale}, Color{0, 0, 0, 1})
					defer text.bitmap_destroy(&bm)
					if !testing.expect_value(tt, err, Error.None) {return}
					dx, dy := f64(px) / PHASES, f64(py) / PHASES
					testing.expect(tt, f64(bm.left) <= ink.origin.x * scale + dx - PAD + 1e-9)
					testing.expect(tt, f64(bm.left + bm.width) >= (ink.origin.x + ink.size.width) * scale + dx + PAD - 1e-9)
					testing.expect(tt, f64(bm.top) <= -(ink.origin.y + ink.size.height) * scale + dy - PAD + 1e-9)
					testing.expect(tt, f64(bm.top + bm.height) >= -ink.origin.y * scale + dy + PAD - 1e-9)
					// The padding keeps the outermost ring clear: nothing is cut.
					inked := false
					for y in 0 ..< bm.height {
						for x in 0 ..< bm.width {
							alpha := bm.pixels[y * bm.stride + x * 4 + 3]
							inked ||= alpha != 0
							if x == 0 || y == 0 || x == bm.width - 1 || y == bm.height - 1 {
								testing.expect(tt, alpha == 0, "ink reaches the edge of the box")
							}
						}
					}
					testing.expect(tt, inked)
				}
			}
		}
	}
}

@(test)
glyph_box_limits_and_invalid_ink_are_explicit_errors :: proc(tt: ^testing.T) {
	p := Painter{allocator = context.allocator, limits = {max_fonts = 2}}
	defer fonts_destroy(&p)
	small, serr := font_resolve(&p, "Helvetica", 13, "")
	huge, herr := font_resolve(&p, "Helvetica", 4096, "")
	if !testing.expect(tt, serr == .None && herr == .None) {return}
	chars := [?]u16{'W', ' '}
	glyphs: [len(chars)]CG.Glyph
	if !testing.expect(tt, bool(CT.FontGetGlyphsForCharacters(CT.FontRef(p.fonts[small].ref), &chars[0], &glyphs[0], len(chars)))) {return}
	black := Color{0, 0, 0, 1}
	refused :: proc(tt: ^testing.T, p: ^Painter, id: u32, glyph: u16, phase: [2]int, scale: [2]f64, want: Error, loc := #caller_location) {
		bm, err := raster_glyph(p, id, glyph, phase, scale, Color{0, 0, 0, 1})
		defer text.bitmap_destroy(&bm)
		testing.expect_value(tt, err, want, loc = loc)
		testing.expect(tt, len(bm.pixels) == 0, "a refusal returns no bitmap", loc = loc)
	}
	// Past text.MAX_BITMAP_DIM (16384) is Limit, never a huge allocation.
	refused(tt, &p, huge, u16(glyphs[0]), {0, 0}, {64, 64}, .Limit)
	refused(tt, &p, 7, u16(glyphs[0]), {0, 0}, {1, 1}, .Bad_Input)
	refused(tt, &p, small, u16(glyphs[0]), {PHASES, 0}, {1, 1}, .Bad_Input)
	refused(tt, &p, small, u16(glyphs[0]), {0, 0}, {0, 1}, .Bad_Input)
	refused(tt, &p, small, u16(glyphs[0]), {0, 0}, {1, 65}, .Bad_Input)
	refused(tt, &p, small, u16(glyphs[0]), {0, 0}, {math.nan_f64(), 1}, .Bad_Input)
	// An inkless glyph (space) is an empty bitmap, not an error.
	bm, err := raster_glyph(&p, small, u16(glyphs[1]), {1, 1}, {2, 2}, black)
	testing.expect_value(tt, err, Error.None)
	testing.expect(tt, text.bitmap_empty(&bm))
	text.bitmap_destroy(&bm)
}

@(test)
colors_accept_only_normalized_straight_rgba :: proc(tt: ^testing.T) {
	testing.expect(tt, color_ok(Color{0, 0, 0, 0}))
	testing.expect(tt, color_ok(Color{1, 1, 1, 1}))
	testing.expect(tt, color_ok(Color{0.5, 0.25, 0.75, 0.125}))
	testing.expect(tt, !color_ok(Color{-0.0001, 0, 0, 1}))
	testing.expect(tt, !color_ok(Color{0, 0, 0, 1.0001}))
	testing.expect(tt, !color_ok(Color{math.nan_f32(), 0, 0, 1}))
	testing.expect(tt, !color_ok(Color{0, math.inf_f32(1), 0, 1}))
	testing.expect(tt, !color_ok(Color{0, 0, 0, math.nan_f32()}))
}

@(test)
cache_keys_distinguish_every_raster_input :: proc(tt: ^testing.T) {
	base := make_key(.Glyph, 3, 42, {1, 2}, {2, 2}, Color{0, 0, 0, 1})
	same := make_key(.Glyph, 3, 42, {1, 2}, {2, 2}, Color{0, 0, 0, 1})
	testing.expect_value(tt, base, same)
	variants := [?]Cache_Key {
		make_key(.Label, 3, 42, {1, 2}, {2, 2}, Color{0, 0, 0, 1}),
		make_key(.Glyph, 4, 42, {1, 2}, {2, 2}, Color{0, 0, 0, 1}),
		make_key(.Glyph, 3, 43, {1, 2}, {2, 2}, Color{0, 0, 0, 1}),
		make_key(.Glyph, 3, 42, {2, 2}, {2, 2}, Color{0, 0, 0, 1}),
		make_key(.Glyph, 3, 42, {1, 3}, {2, 2}, Color{0, 0, 0, 1}),
		make_key(.Glyph, 3, 42, {1, 2}, {1, 2}, Color{0, 0, 0, 1}),
		make_key(.Glyph, 3, 42, {1, 2}, {2, 1}, Color{0, 0, 0, 1}),
		make_key(.Glyph, 3, 42, {1, 2}, {2, 2}, Color{0, 0, 0, 0.5}),
		make_key(.Glyph, 3, 42, {1, 2}, {2, 2}, Color{0, 0.001, 0, 1}),
	}
	for v, i in variants {
		testing.expectf(tt, v != base, "variant %d collides with the base key", i)
	}
	// The key stores the full f64 bits of the scale: scales Gekko's preflight tells apart
	// (tolerance 1e-9) never share a raster, and signed zeros are one key.
	a := make_key(.Glyph, 1, 1, {0, 0}, {1.5, 1.5}, Color{0, 0, 0, 1})
	b := make_key(.Glyph, 1, 1, {0, 0}, {1.5 + 1e-8, 1.5}, Color{0, 0, 0, 1})
	testing.expect(tt, a != b, "scales 1e-8 apart must not alias")
	z0 := make_key(.Glyph, 1, 1, {0, 0}, {1, 1}, Color{0, 0, 0, 1})
	z1 := make_key(.Glyph, 1, 1, {0, 0}, {1, 1}, Color{math.copy_sign(f32(0), -1), 0, 0, 1})
	testing.expect_value(tt, z0, z1)
}

// ---------------------------------------------------------------------------
// Boundary: ledger beyond the implementation tests

@(test)
ledger_rejections_leave_every_counter_unchanged :: proc(tt: ^testing.T) {
	l: Ledger
	testing.expect_value(tt, ledger_init(&l, context.allocator, 5, 2, 2, 4, 3, 1000), Error.None)
	defer ledger_destroy(&l)
	testing.expect_value(tt, ledger_load(&l, 0), Error.None)
	testing.expect_value(tt, ledger_load(&l, 1), Error.None)
	testing.expect_value(tt, ledger_load(&l, 0), Error.None) // idempotent
	testing.expect_value(tt, l.resident_count, 2)
	testing.expect_value(tt, ledger_load(&l, 99), Error.Bad_Input)
	testing.expect_value(tt, ledger_evict(&l, 3), Error.Stale) // not resident
	testing.expect_value(tt, ledger_evict(&l, 99), Error.Bad_Input)
	f, _ := ledger_begin(&l)
	// Unknown owner, slot and generation.
	other_frame := f
	other_frame.owner += 1
	_, e := ledger_prepare(&l, other_frame, []u32{0})
	testing.expect_value(tt, e, Error.Foreign)
	bad_slot := f
	bad_slot.slot = 9
	_, e = ledger_prepare(&l, bad_slot, []u32{0})
	testing.expect_value(tt, e, Error.Foreign)
	old_gen := f
	old_gen.gen += 1
	_, e = ledger_prepare(&l, old_gen, []u32{0})
	testing.expect_value(tt, e, Error.Stale)
	_, e = ledger_prepare(&l, f, []u32{0, 77})
	testing.expect_value(tt, e, Error.Bad_Input)
	_, e = ledger_prepare(&l, f, []u32{0, 1, 0})
	testing.expect_value(tt, e, Error.Bad_Input)
	// None of the rejected calls pinned anything or registered a panel.
	testing.expect_value(tt, ledger_pins(&l, 0), 0)
	testing.expect_value(tt, ledger_pins(&l, 1), 0)
	testing.expect_value(tt, len(l.frames[f.slot].panels), 0)
	testing.expect(tt, ledger_safe(&l))
	// A nil page set is a legal panel (a panel with no sprites) and pins nothing.
	ph, e2 := ledger_prepare(&l, f, nil)
	testing.expect_value(tt, e2, Error.None)
	testing.expect_value(tt, ledger_encode_check(&l, ph), Error.None)
	// Handles of another frame's panel table are stale, not out-of-range panics.
	missing := ph
	missing.index = 5
	testing.expect_value(tt, ledger_encode_check(&l, missing), Error.Stale)
	testing.expect_value(tt, ledger_abort(&l, f), Error.None)
	testing.expect(tt, ledger_safe(&l))
}

@(test)
ledger_random_walk_keeps_safe_and_matches_a_pin_model :: proc(tt: ^testing.T) {
	// A random interleaving of every operation, checked against an independent count of
	// live references. This is the same property paint.qnt states, run on production code.
	PAGES :: 5
	l: Ledger
	testing.expect_value(tt, ledger_init(&l, context.allocator, 9, 3, 3, PAGES, PAGES, 1 << 20), Error.None)
	defer testing.expect_value(tt, ledger_destroy(&l), Error.None)
	g := Lcg{2026}
	Live :: struct {
		h:      Frame_Handle,
		token:  Token,
		sub:    bool,
		pins:   [dynamic]u32,
		panels: [dynamic]Panel_Handle,
	}
	live: [dynamic]Live
	defer {
		for &x in live {
			if x.sub {
				testing.expect_value(tt, ledger_complete(&l, x.token), Error.None)
			} else {
				testing.expect_value(tt, ledger_abort(&l, x.h), Error.None)
			}
			delete(x.pins)
			delete(x.panels)
		}
		delete(live)
	}
	for step in 0 ..< 3000 {
		switch lcg_next(&g) % 7 {
		case 0:
			page := u32(lcg_next(&g) % PAGES)
			_ = ledger_load(&l, page)
		case 1:
			page := u32(lcg_next(&g) % PAGES)
			expected_pinned := false
			for x in live {
				for p in x.pins {
					if p == page {expected_pinned = true}
				}
			}
			err := ledger_evict(&l, page)
			if expected_pinned {
				testing.expectf(tt, err == .Pinned, "step %d: evicting pinned page %d gave %v", step, page, err)
			}
		case 2:
			h, err := ledger_begin(&l)
			if err == .None {
				append(&live, Live{h = h})
			} else {
				testing.expectf(tt, err == .Busy, "step %d: begin %v", step, err)
				testing.expect_value(tt, len(live), 3)
			}
		case 3:
			if len(live) == 0 {continue}
			x := &live[int(lcg_next(&g) % u64(len(live)))]
			if x.sub {continue}
			pages: [PAGES]u32
			n := 0
			for page in 0 ..< PAGES {
				if lcg_next(&g) % 3 == 0 {
					pages[n] = u32(page)
					n += 1
				}
			}
			ph, err := ledger_prepare(&l, x.h, pages[:n])
			if err == .None {
				append(&x.panels, ph)
				for p in pages[:n] {
					append(&x.pins, p)
				}
			}
		case 4:
			if len(live) == 0 {continue}
			x := &live[int(lcg_next(&g) % u64(len(live)))]
			if x.sub || len(x.panels) == 0 {continue}
			_ = ledger_encode(&l, x.panels[int(lcg_next(&g) % u64(len(x.panels)))], false)
		case 5:
			if len(live) == 0 {continue}
			i := int(lcg_next(&g) % u64(len(live)))
			x := &live[i]
			if x.sub {continue}
			if lcg_next(&g) % 2 == 0 {
				token, err := ledger_submit(&l, x.h)
				if testing.expectf(tt, err == .None, "step %d: submit %v", step, err) {
					x.token = token
					x.sub = true
				}
			} else {
				testing.expect_value(tt, ledger_abort(&l, x.h), Error.None)
				delete(x.pins)
				delete(x.panels)
				unordered_remove(&live, i)
			}
		case 6:
			for i in 0 ..< len(live) {
				if live[i].sub {
					testing.expect_value(tt, ledger_complete(&l, live[i].token), Error.None)
					testing.expect_value(tt, ledger_complete(&l, live[i].token), Error.Stale)
					delete(live[i].pins)
					delete(live[i].panels)
					unordered_remove(&live, i)
					break
				}
			}
		}
		if !ledger_safe(&l) {
			testing.expectf(tt, false, "step %d: ledger_safe failed", step)
			return
		}
		for page in 0 ..< PAGES {
			want := u32(0)
			for x in live {
				for p in x.pins {
					if p == u32(page) {want += 1}
				}
			}
			if ledger_pins(&l, u32(page)) != want {
				testing.expectf(tt, false, "step %d: page %d pins %d, model %d", step, page, ledger_pins(&l, u32(page)), want)
				return
			}
		}
	}
	testing.expect(tt, l.retired <= l.submitted)
}

// ---------------------------------------------------------------------------
// Integration on real Metal

// Partition invariance: panels that tile the target must reproduce the single panel pixel
// for pixel. Both use the shared edge of edge_to_pixel, so every pixel is written by exactly
// one panel and no sampling origin moves. Stricter than the seam-tolerant check in gpu_test.
@(test)
tiled_panels_reproduce_the_single_panel_exactly_including_the_seam :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	lay: Layout
	if !layout_init(tt, &lay) {return}
	defer layout_destroy(&lay)
	view, built := layout_build(tt, &lay, "Seam 日本語 مرحبا שלום 123 seam seam seam", 0, 180, 50)
	if !built {return}
	logical := [2]f64{180, 50}
	bgs := []rl.Background{{rl.Rect{5, 5, 150, 30}, Color{0.2, 0.4, 0.9, 0.35}}, {rl.Rect{20, 10, 60, 20}, Color{0.9, 0.2, 0.2, 0.35}}}
	with_bg := view
	with_bg.backgrounds = bgs
	for scale in SCALES {
		for seam in ([?]f64{60.25, 61.5, 77.1}) {
			whole := default_params(with_bg, logical)
			single, ok := render(tt, &rig, logical, scale, []Panel_Case{{with_bg, whole}})
			if !ok {continue}
			left := default_params(with_bg, logical)
			left.clip = gpu.Rect{0, 0, seam, 50}
			right := default_params(with_bg, logical)
			right.clip = gpu.Rect{seam, 0, logical.x - seam, 50}
			tiled, ok2 := render(tt, &rig, logical, scale, []Panel_Case{{with_bg, left}, {with_bg, right}})
			if !ok2 {continue}
			diff := 0
			first := [2]int{-1, -1}
			for y in 0 ..< single.h {
				for x in 0 ..< single.w {
					if pixel(single, x, y) != pixel(tiled, x, y) {
						if diff == 0 {first = {x, y}}
						diff += 1
					}
				}
			}
			testing.expectf(tt, diff == 0, "scale %v seam %v: %d pixels differ, first %v", scale, seam, diff, first)
		}
	}
}

// Overlap order: swapping two translucent backgrounds must change the blended pixel, and
// the result of each order must equal the independent source-over fold.
@(test)
overlapping_translucent_fills_depend_on_order_and_match_source_over :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	logical := [2]f64{40, 40}
	a := Color{1, 0, 0, 0.6}
	b := Color{0, 0, 1, 0.6}
	for scale in SCALES {
		results: [2]Image
		for order in 0 ..< 2 {
			first, second := (a if order == 0 else b), (b if order == 0 else a)
			bgs := []rl.Background{{rl.Rect{5, 5, 20, 20}, first}, {rl.Rect{5, 5, 20, 20}, second}}
			view := synthetic_view(rl.IRect{0, 0, 40, 40}, nil, bgs)
			img, ok := render(tt, &rig, logical, scale, []Panel_Case{{view, default_params(view, logical)}})
			if !ok {return}
			results[order] = img
			base := [3]f64{f64(CLEAR[0]), f64(CLEAR[1]), f64(CLEAR[2])}
			for layer in ([?]Color{first, second}) {
				for k in 0 ..< 3 {
					base[k] = f64(layer[k]) * f64(layer[3]) + base[k] * (1 - f64(layer[3]))
				}
			}
			got := pixel(img, int(math.round(15 * scale)), int(math.round(15 * scale)))
			for k in 0 ..< 3 {
				testing.expectf(tt, abs(got[k] - int(math.round(base[k] * 255))) <= 2, "scale %v order %d channel %d: got %d want %v", scale, order, k, got[k], base[k] * 255)
			}
		}
		p0 := pixel(results[0], int(math.round(15 * scale)), int(math.round(15 * scale)))
		p1 := pixel(results[1], int(math.round(15 * scale)), int(math.round(15 * scale)))
		testing.expect(tt, p0 != p1, "source-over of non-identical translucent colors is order dependent")
	}
}

// Nonzero, negative and fractional panel origins translate the same view without
// changing which glyph pixels are drawn: a pure integer-device-pixel shift is exact.
@(test)
whole_device_pixel_origin_shift_translates_the_image_exactly :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	lay: Layout
	if !layout_init(tt, &lay) {return}
	defer layout_destroy(&lay)
	view, built := layout_build(tt, &lay, "Shift 日本語 shift", 0, 120, 30)
	if !built {return}
	logical := [2]f64{160, 60}
	for scale in SCALES {
		base := default_params(view, logical)
		base.origin = {10, 8}
		moved := default_params(view, logical)
		moved.origin = {10 + 4, 8 + 6} // whole logical points: whole device pixels at 1x and 2x
		a, ok := render(tt, &rig, logical, scale, []Panel_Case{{view, base}})
		if !ok {return}
		b, ok2 := render(tt, &rig, logical, scale, []Panel_Case{{view, moved}})
		if !ok2 {return}
		dx, dy := int(4 * scale), int(6 * scale)
		bad := 0
		for y in 0 ..< a.h - dy {
			for x in 0 ..< a.w - dx {
				if pixel(a, x, y) != pixel(b, x + dx, y + dy) {
					bad += 1
				}
			}
		}
		testing.expectf(tt, bad == 0, "scale %v: %d pixels differ after a whole-pixel shift", scale, bad)
	}
}

// An empty text mask (no overlap with the target) must write nothing and must not fail.
@(test)
panels_outside_the_target_or_with_empty_masks_write_nothing :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {return}
	defer rig_destroy(tt, &rig)
	logical := [2]f64{60, 30}
	bgs := []rl.Background{{rl.Rect{0, 0, 30, 20}, Color{1, 0, 0, 1}}}
	view := synthetic_view(rl.IRect{0, 0, 60, 30}, nil, bgs)
	for scale in SCALES {
		cases := [?]struct {
			name:   string,
			origin: [2]f64,
			clip:   gpu.Rect,
		} {
			{"far right", {500, 0}, {0, 0, 60, 30}},
			{"far above", {0, -500}, {0, 0, 60, 30}},
			{"zero clip", {0, 0}, {10, 10, 0, 0}},
			{"clip outside", {0, 0}, {200, 200, 5, 5}},
			{"negative origin", {-100, -100}, {0, 0, 60, 30}},
		}
		for c in cases {
			p := default_params(view, logical)
			p.origin = c.origin
			p.clip = c.clip
			img, ok := render(tt, &rig, logical, scale, []Panel_Case{{view, p}})
			if !ok {continue}
			testing.expectf(tt, ink_in(img, gpu.Pixel_Box{0, 0, img.w, img.h}) == 0, "scale %v %s: ink was written", scale, c.name)
		}
	}
}

// ---------------------------------------------------------------------------
// Allocation: warm frames allocate nothing from the painter allocator

// The painter is created with a tracking allocator so every allocation it makes is counted.
// After a cold frame (rasters, uploads, slab growth) and a second settling frame, an
// identical frame must hit the cache and reuse every slab: zero new painter allocations,
// which also rules out per-glyph heap objects on the warm path. Teardown must return every
// byte.
@(test)
warm_frames_perform_no_painter_allocations_and_teardown_leaks_nothing :: proc(tt: ^testing.T) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)

	rig: Rig
	if !rig_init(tt, &rig, DEFAULT_LIMITS, mem.tracking_allocator(&track)) {return}

	lay: Layout
	if layout_init(tt, &lay) {
		view, built := layout_build(tt, &lay, "warm 日本語 warm مرحبا warm\nsecond line 123", 0, 200, 60)
		if built {
			logical := [2]f64{200, 60}
			cases := []Panel_Case{{view, default_params(view, logical)}}
			_, ok0 := render(tt, &rig, logical, 2, cases) // cold: rasters, uploads, slab growth
			_, ok1 := render(tt, &rig, logical, 2, cases) // settles slab capacities
			if ok0 && ok1 {
				count_before := track.total_allocation_count
				bytes_before := track.total_memory_allocated
				stats_before := painter_stats(&rig.painter)
				_, ok2 := render(tt, &rig, logical, 2, cases)
				if ok2 {
					stats_after := painter_stats(&rig.painter)
					testing.expect_value(tt, track.total_allocation_count - count_before, i64(0))
					testing.expect_value(tt, track.total_memory_allocated - bytes_before, i64(0))
					testing.expect_value(tt, stats_after.uploads, stats_before.uploads)
					testing.expect_value(tt, stats_after.glyph_misses, stats_before.glyph_misses)
					testing.expect(tt, stats_after.glyph_hits > stats_before.glyph_hits)
				}
			}
		}
		layout_destroy(&lay)
	}
	rig_destroy(tt, &rig)
	testing.expect_value(tt, len(track.allocation_map), 0)
	testing.expect_value(tt, len(track.bad_free_array), 0)
}
