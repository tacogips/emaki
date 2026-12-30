#+build darwin
#+test
package rich_paint

// Pure checks: spans, half-open intersection, pixel mapping, pen quantization and the
// ledger. No Metal device. The Lean facts of proofs/Paint.lean are tested here on the
// concrete Odin procedures they describe.

import "core:math"
import "core:testing"
import text "../../vendor/gekko/text"
import CT "core:sys/darwin/CoreText"
import CG "core:sys/darwin/CoreGraphics"
import rl "../rich_layout"
import gpu "../../vendor/gekko/gpu"

@(test)
media_placement_preserves_slot_and_clips :: proc(tt: ^testing.T) {
	raw := rl.IRect{0, 0, 40, 20}
	pub := rl.IRect{5, 0, 30, 20}
	slot, clip, box, valid, visible := media_placement(raw, pub, {10, 5}, gpu.Rect{20, 0, 20, 30}, {100, 100}, {200, 200})
	testing.expect(tt, valid && visible)
	testing.expect_value(tt, slot, gpu.Rect{10, 5, 40, 20})
	testing.expect_value(tt, clip, gpu.Rect{20, 5, 20, 20})
	testing.expect_value(tt, box, gpu.Pixel_Box{40, 10, 80, 50})
	_, _, _, valid, visible = media_placement(raw, pub, {10, 5}, gpu.Rect{80, 0, 10, 10}, {100, 100}, {200, 200})
	testing.expect(tt, valid && !visible)
	_, _, _, valid, _ = media_placement(raw, rl.IRect{0, 0, 41, 20}, {10, 5}, gpu.Rect{0, 0, 100, 100}, {100, 100}, {200, 200})
	testing.expect(tt, !valid)
}

// A deterministic generator (no global state) for property-style loops.
Lcg :: struct {
	state: u64,
}

lcg_next :: proc(g: ^Lcg) -> u64 {
	g.state = g.state * 6364136223846793005 + 1442695040888963407
	return g.state >> 33
}

@(test)
spans_expand_to_exact_operation_sequence :: proc(tt: ^testing.T) {
	for limit in ([?]int{1, 2, 3, 1000}) {
		g := Lcg{u64(limit) * 7919}
		spans := make([dynamic]Span, context.allocator)
		defer delete(spans)
		want := make([dynamic]Op_Ref, context.allocator)
		defer delete(want)
		next := [Op_Kind]int{}
		floor := 0
		for step in 0 ..< 400 {
			if step == 200 {
				floor = len(spans) // a second panel never extends the first panel's span
			}
			kind := Op_Kind(lcg_next(&g) % 3)
			index := next[kind]
			next[kind] += 1
			append(&want, Op_Ref{kind, index})
			testing.expect(tt, span_append(&spans, floor, kind, index, limit))
		}
		got := make([dynamic]Op_Ref, context.allocator)
		defer delete(got)
		testing.expect(tt, span_expand(spans[:], &got))
		testing.expect_value(tt, len(got), len(want))
		for i in 0 ..< min(len(got), len(want)) {
			if got[i] != want[i] {
				testing.expectf(tt, false, "limit %d: operation %d differs: %v vs %v", limit, i, got[i], want[i])
				break
			}
		}
		for s in spans {
			testing.expect(tt, s.count >= 1 && s.count <= limit)
		}
	}
}

@(test)
spans_keep_a_b_a_order_and_never_merge_across_other_kinds :: proc(tt: ^testing.T) {
	spans := make([dynamic]Span, context.allocator)
	defer delete(spans)
	// Quad, Sprite, Quad: the two quads are not adjacent operations.
	span_append(&spans, 0, .Quad, 0, 100)
	span_append(&spans, 0, .Sprite, 0, 100)
	span_append(&spans, 0, .Quad, 1, 100)
	testing.expect_value(tt, len(spans), 3)
	// Identical consecutive draws stay distinguishable operations.
	span_append(&spans, 0, .Quad, 2, 100)
	testing.expect_value(tt, len(spans), 3)
	testing.expect_value(tt, spans[2].count, 2)
	// A non-contiguous index of the same kind starts a new span.
	span_append(&spans, 0, .Quad, 9, 100)
	testing.expect_value(tt, len(spans), 4)
}

// The pixel-center oracle: pixel j is covered by [a, b) iff its center lies inside it.
@(private = "file")
oracle_box :: proc(a, b, length: f64, pixels: int) -> (lo, hi: int) {
	lo, hi = pixels, 0
	for j in 0 ..< pixels {
		center := (f64(j) + 0.5) * length / f64(pixels)
		if center >= a && center < b {
			lo = min(lo, j)
			hi = max(hi, j + 1)
		}
	}
	if lo > hi {
		return 0, 0
	}
	return lo, hi
}

@(test)
pixel_boxes_match_the_pixel_center_oracle :: proc(tt: ^testing.T) {
	g := Lcg{12345}
	for _ in 0 ..< 2000 {
		length := 10 + f64(lcg_next(&g) % 90)
		pixels := 5 + int(lcg_next(&g) % 200)
		a := (f64(lcg_next(&g) % 4000) / 4000 - 0.2) * length
		b := a + f64(lcg_next(&g) % 3000) / 3000 * length
		r := gpu.Rect{a, 3, b - a, 4}
		box, ok := rect_pixel_box(r, length, 100, pixels, 100)
		lo, hi := oracle_box(max(a, 0), min(b, length), length, pixels)
		if lo >= hi {
			testing.expectf(tt, !ok, "empty oracle but box %v for [%v,%v) L=%v N=%v", box, a, b, length, pixels)
		} else if testing.expectf(tt, ok, "oracle [%d,%d) but empty for [%v,%v) L=%v N=%v", lo, hi, a, b, length, pixels) {
			testing.expectf(tt, box.left == lo && box.right == hi, "x [%d,%d) want [%d,%d) for [%v,%v) L=%v N=%v", box.left, box.right, lo, hi, a, b, length, pixels)
		}
	}
}

@(test)
adjacent_masks_share_edges_without_gap_or_overlap :: proc(tt: ^testing.T) {
	for scale in ([?]f64{1, 2, 1.5, 3}) {
		logical := [2]f64{37.3, 21.9}
		w, h := int(math.round(logical.x * scale)), int(math.round(logical.y * scale))
		for edge in ([?]f64{0.25, 5.5, 12.4999, 12.5, 12.5001, 30.1}) {
			left, lok := rect_pixel_box(gpu.Rect{0, 0, edge, 10}, logical.x, logical.y, w, h)
			right, rok := rect_pixel_box(gpu.Rect{edge, 0, logical.x - edge, 10}, logical.x, logical.y, w, h)
			if lok && rok {
				testing.expectf(tt, left.right == right.left, "scale %v edge %v: %d vs %d", scale, edge, left.right, right.left)
				testing.expect(tt, box_empty(box_intersect(left, right)))
			}
		}
	}
}

@(test)
box_intersection_is_membership_in_both_and_idempotent :: proc(tt: ^testing.T) {
	g := Lcg{99}
	for _ in 0 ..< 500 {
		mk := proc(gen: ^Lcg) -> gpu.Pixel_Box {
			l := int(lcg_next(gen) % 30)
			t := int(lcg_next(gen) % 30)
			return {l, t, l + int(lcg_next(gen) % 20), t + int(lcg_next(gen) % 20)}
		}
		a, b := mk(&g), mk(&g)
		c := box_intersect(a, b)
		testing.expect_value(tt, box_intersect(c, c), c)
		for _ in 0 ..< 20 {
			x, y := int(lcg_next(&g) % 60), int(lcg_next(&g) % 60)
			in_a := x >= a.left && x < a.right && y >= a.top && y < a.bottom
			in_b := x >= b.left && x < b.right && y >= b.top && y < b.bottom
			in_c := x >= c.left && x < c.right && y >= c.top && y < c.bottom
			testing.expect_value(tt, in_c, in_a && in_b)
		}
	}
}

@(test)
rect_intersection_touching_edges_is_empty :: proc(tt: ^testing.T) {
	a := gpu.Rect{0, 0, 10, 10}
	b := gpu.Rect{10, 0, 5, 10}
	testing.expect(tt, rect_empty(rect_intersect(a, b)))
	c := rect_intersect(a, gpu.Rect{4, 4, 100, 100})
	testing.expect_value(tt, c, gpu.Rect{4, 4, 6, 6})
	testing.expect_value(tt, rect_intersect(c, c), c)
}

@(test)
pen_quantization_rounds_into_the_next_pixel :: proc(tt: ^testing.T) {
	w, p := quantize_pen(10.0)
	testing.expect_value(tt, w, 10)
	testing.expect_value(tt, p, 0)
	w, p = quantize_pen(10.37)
	testing.expect_value(tt, w, 10)
	testing.expect_value(tt, p, 1)
	w, p = quantize_pen(10.9)
	testing.expect_value(tt, w, 11)
	testing.expect_value(tt, p, 0)
	w, p = quantize_pen(-0.1)
	testing.expect_value(tt, w, 0)
	testing.expect_value(tt, p, 0)
	w, p = quantize_pen(-0.4)
	testing.expect_value(tt, w, -1)
	testing.expect_value(tt, p, 2)
}

@(test)
glyph_box_pads_ink_and_skips_inkless_glyphs :: proc(tt: ^testing.T) {
	p := Painter{allocator = context.allocator, limits = {max_fonts = 1}}
	defer fonts_destroy(&p)
	id, ferr := font_resolve(&p, "Helvetica", 13, "")
	if !testing.expect_value(tt, ferr, Error.None) {return}
	chars := [?]u16{' ', 'H'}
	glyphs: [len(chars)]CG.Glyph
	if !testing.expect(tt, bool(CT.FontGetGlyphsForCharacters(CT.FontRef(p.fonts[id].ref), &chars[0], &glyphs[0], len(chars)))) {return}
	space, serr := raster_glyph(&p, id, u16(glyphs[0]), {0, 0}, {2, 2}, Color{0, 0, 0, 1})
	defer text.bitmap_destroy(&space)
	testing.expect_value(tt, serr, Error.None)
	testing.expect(tt, text.bitmap_empty(&space))
	clear, cerr := raster_glyph(&p, id, u16(glyphs[1]), {0, 0}, {2, 2}, Color{0, 0, 0, 0})
	defer text.bitmap_destroy(&clear)
	testing.expect_value(tt, cerr, Error.None)
	testing.expect(tt, text.bitmap_empty(&clear))
	// The box is the ink plus a small margin: at least one clear pixel, at most four, per side.
	bm, err := raster_glyph(&p, id, u16(glyphs[1]), {0, 0}, {2, 2}, Color{0, 0, 0, 1})
	defer text.bitmap_destroy(&bm)
	if !testing.expect(tt, err == .None && !text.bitmap_empty(&bm)) {return}
	x0, y0, x1, y1 := bm.width, bm.height, -1, -1
	for y in 0 ..< bm.height {
		for x in 0 ..< bm.width {
			if bm.pixels[y * bm.stride + x * 4 + 3] != 0 {
				x0, y0, x1, y1 = min(x0, x), min(y0, y), max(x1, x), max(y1, y)
			}
		}
	}
	for margin in ([?]int{x0, y0, bm.width - 1 - x1, bm.height - 1 - y1}) {
		testing.expectf(tt, margin >= 1 && margin <= 4, "margin %d", margin)
	}
}

// ---------------------------------------------------------------------------
// Ledger

@(private = "file")
test_ledger :: proc(l: ^Ledger, ceiling: u64 = 100) -> Error {
	return ledger_init(l, context.allocator, 77, 2, 2, 3, 2, ceiling)
}

@(test)
ledger_pins_follow_live_panels_and_retire_once :: proc(tt: ^testing.T) {
	l: Ledger
	testing.expect_value(tt, test_ledger(&l), Error.None)
	defer ledger_destroy(&l)
	testing.expect_value(tt, ledger_load(&l, 0), Error.None)
	testing.expect_value(tt, ledger_load(&l, 1), Error.None)
	testing.expect_value(tt, ledger_load(&l, 2), Error.Limit) // capacity two
	f0, e0 := ledger_begin(&l)
	f1, e1 := ledger_begin(&l)
	testing.expect_value(tt, e0, Error.None)
	testing.expect_value(tt, e1, Error.None)
	_, e2 := ledger_begin(&l)
	testing.expect_value(tt, e2, Error.Busy)
	a, ea := ledger_prepare(&l, f0, []u32{0, 1})
	b, eb := ledger_prepare(&l, f1, []u32{1})
	testing.expect_value(tt, ea, Error.None)
	testing.expect_value(tt, eb, Error.None)
	testing.expect_value(tt, ledger_pins(&l, 0), 1)
	testing.expect_value(tt, ledger_pins(&l, 1), 2)
	testing.expect(tt, ledger_safe(&l))
	// Eviction and duplicate pages are rejected without changing anything.
	testing.expect_value(tt, ledger_evict(&l, 1), Error.Pinned)
	_, dup := ledger_prepare(&l, f0, []u32{0, 0})
	testing.expect_value(tt, dup, Error.Bad_Input)
	testing.expect_value(tt, ledger_pins(&l, 0), 1)
	_, missing := ledger_prepare(&l, f0, []u32{2})
	testing.expect_value(tt, missing, Error.Stale)
	testing.expect(tt, ledger_safe(&l))
	// Encode, submit, complete.
	testing.expect_value(tt, ledger_encode(&l, a, false), Error.None)
	testing.expect_value(tt, ledger_encode(&l, a, false), Error.Wrong_Phase)
	token0, s0 := ledger_submit(&l, f0)
	testing.expect_value(tt, s0, Error.None)
	_, s0b := ledger_submit(&l, f0)
	testing.expect_value(tt, s0b, Error.Wrong_Phase)
	testing.expect_value(tt, ledger_abort(&l, f0), Error.Wrong_Phase)
	// A foreign token is rejected and changes nothing.
	other_owner := token0
	other_owner.owner += 1
	testing.expect_value(tt, ledger_complete(&l, other_owner), Error.Foreign)
	// Out of order completion across frames: abort frame 1 first, then complete frame 0.
	testing.expect_value(tt, ledger_abort(&l, f1), Error.None)
	testing.expect_value(tt, ledger_pins(&l, 1), 1)
	testing.expect_value(tt, ledger_encode_check(&l, b), Error.Stale)
	testing.expect_value(tt, ledger_complete(&l, token0), Error.None)
	testing.expect_value(tt, ledger_complete(&l, token0), Error.Stale) // never twice
	testing.expect_value(tt, ledger_pins(&l, 0), 0)
	testing.expect_value(tt, ledger_pins(&l, 1), 0)
	testing.expect_value(tt, ledger_evict(&l, 1), Error.None)
	testing.expect(tt, ledger_safe(&l))
	testing.expect_value(tt, l.retired, 1)
	testing.expect_value(tt, l.aborted, 1)
}

@(test)
ledger_poison_requires_abort_and_blocks_destroy :: proc(tt: ^testing.T) {
	l: Ledger
	testing.expect_value(tt, test_ledger(&l), Error.None)
	defer ledger_destroy(&l)
	f, _ := ledger_begin(&l)
	p0, _ := ledger_prepare(&l, f, []u32{})
	p1, _ := ledger_prepare(&l, f, []u32{})
	_, third := ledger_prepare(&l, f, []u32{})
	testing.expect_value(tt, third, Error.Limit)
	testing.expect_value(tt, ledger_encode(&l, p0, true), Error.Callback)
	testing.expect_value(tt, ledger_encode(&l, p1, false), Error.Poisoned)
	_, sub := ledger_submit(&l, f)
	testing.expect_value(tt, sub, Error.Poisoned)
	testing.expect_value(tt, ledger_destroy(&l), Error.Pinned)
	testing.expect_value(tt, ledger_abort(&l, f), Error.None)
	testing.expect_value(tt, ledger_abort(&l, f), Error.Stale)
}

@(test)
ledger_generations_never_wrap_into_live_identities :: proc(tt: ^testing.T) {
	l: Ledger
	testing.expect_value(tt, ledger_init(&l, context.allocator, 1, 1, 1, 1, 1, 2), Error.None)
	defer ledger_destroy(&l)
	f1, _ := ledger_begin(&l) // gen 1
	testing.expect_value(tt, ledger_abort(&l, f1), Error.None) // -> gen 2
	f2, e2 := ledger_begin(&l)
	testing.expect_value(tt, e2, Error.None)
	testing.expect(tt, f2.gen != f1.gen)
	testing.expect_value(tt, ledger_abort(&l, f2), Error.None) // at the ceiling: Dead
	_, e3 := ledger_begin(&l)
	testing.expect_value(tt, e3, Error.Exhausted)
	testing.expect_value(tt, ledger_abort(&l, f1), Error.Stale)
	testing.expect_value(tt, ledger_abort(&l, f2), Error.Stale)
}
