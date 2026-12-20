#+build darwin
#+test
package pdf_source

// Independent differential, boundary, allocation and integration tests. Each oracle here is
// written separately from the production code it checks: a brute-force matcher, direct integer
// box arithmetic, the ideal rotation maps of design.md, and counting by substring search.
// Inputs come from a fixed-seed generator, so every run is identical.

import "core:strings"
import "core:testing"
import "core:thread"
import "core:unicode/utf8"
import page "../page"
import fx "fixture"

// ---------------------------------------------------------------------------------------
// Deterministic generator (xorshift64). Never seeded from time.

Rng :: struct {
	s: u64,
}

rng_next :: proc(r: ^Rng) -> u64 {
	r.s ~= r.s << 13
	r.s ~= r.s >> 7
	r.s ~= r.s << 17
	return r.s
}

// Uniform enough for test inputs; lo <= hi, both inclusive.
rng_range :: proc(r: ^Rng, lo, hi: int) -> int {
	return lo + int(rng_next(r) % u64(hi - lo + 1))
}

// ---------------------------------------------------------------------------------------
// Differential: native page metadata against direct integer box arithmetic

@(test)
page_meta_agrees_with_independent_box_arithmetic :: proc(t: ^testing.T) {
	rng := Rng{0x9E3779B97F4A7C15}
	rotations := [?]int{0, 90, 180, 270, -90}
	for _ in 0 ..< 48 {
		mx, my := rng_range(&rng, -200, 200), rng_range(&rng, -200, 200)
		mw, mh := rng_range(&rng, 1, 400), rng_range(&rng, 1, 400)
		media := [4]int{mx, my, mx + mw, my + mh}
		cx, cy := rng_range(&rng, -300, 300), rng_range(&rng, -300, 300)
		cw, ch := rng_range(&rng, 1, 400), rng_range(&rng, 1, 400)
		crop := [4]int{cx, cy, cx + cw, cy + ch}
		has_crop := rng_range(&rng, 0, 3) != 0
		rotate := rotations[rng_range(&rng, 0, len(rotations) - 1)]

		// Expected: the crop clipped to the media when that overlaps with positive area on
		// both axes, otherwise the media.
		box := media
		if has_crop {
			ix0, iy0 := max(media[0], crop[0]), max(media[1], crop[1])
			ix1, iy1 := min(media[2], crop[2]), min(media[3], crop[3])
			if ix1 > ix0 && iy1 > iy0 {
				box = [4]int{ix0, iy0, ix1, iy1}
			}
		}
		w, h := box[2] - box[0], box[3] - box[1]
		turns := ((rotate % 360) + 360) % 360
		if turns == 90 || turns == 270 {
			w, h = h, w
		}

		data := fx.boxes(media, crop, has_crop, rotate)
		s := open_ok(t, data)
		meta, present := page.page_source_page_meta(page_source(s), 0)
		testing.expect(t, present)
		testing.expect_value(t, meta.width, f32(w))
		testing.expect_value(t, meta.height, f32(h))
		close(&s)
		delete(data)
	}
}

// The cached production transform against the ideal rotation maps, evaluated on corners, the
// center and an interior point of the effective box. This is independent of CoreGraphics.
@(test)
native_transform_matches_the_ideal_rotation_maps :: proc(t: ^testing.T) {
	Case :: struct {
		media:    [4]int,
		crop:     [4]int,
		has_crop: bool,
	}
	cases := [?]Case {
		{{0, 0, 300, 200}, {}, false},
		{{0, 0, 300, 200}, {40, 90, 240, 170}, true},
		{{-100, -50, 200, 150}, {-150, -80, 50, 50}, true},
		{{20, 30, 120, 330}, {}, false},
	}
	for c in cases {
		for rotation in ([4]int{0, 90, 180, 270}) {
			data := fx.boxes(c.media, c.crop, c.has_crop, rotation)
			s := open_ok(t, data)
			info := state_of(s.state).pages[0]
			testing.expect(t, info.usable)
			ox, oy := info.box.origin.x, info.box.origin.y
			bw, bh := info.box.size.width, info.box.size.height
			ideal := ideal_transform(i32(rotation), bw, bh)
			samples := [?][2]f64{{0, 0}, {bw, 0}, {bw, bh}, {0, bh}, {bw / 2, bh / 2}, {bw / 4, bh * 3 / 4}}
			for p in samples {
				gx, gy := affine_apply(info.t, ox + p[0], oy + p[1])
				wx, wy := affine_apply(ideal, p[0], p[1])
				testing.expect(t, abs(gx - wx) < 1e-6 && abs(gy - wy) < 1e-6, "production transform disagrees with the ideal map")
			}
			// The displayed extent is the box extent, swapped at the odd quarter turns.
			if rotation == 90 || rotation == 270 {
				testing.expect_value(t, info.w, bh)
				testing.expect_value(t, info.h, bw)
			} else {
				testing.expect_value(t, info.w, bw)
				testing.expect_value(t, info.h, bh)
			}
			close(&s)
			delete(data)
		}
	}
}

// ---------------------------------------------------------------------------------------
// Differential: UTF-16 decoding and match ranges against a brute-force matcher

DIFF_ALPHABET :: [?]rune{'a', 'A', 'b', 'B', 'e', '́', 'Σ', 'σ', '自', '然', '\U00020BB7', '\U0001F600', ' '}

// Lowercase for the alphabet only, written out so it does not share the production mapping.
diff_fold :: proc(r: rune) -> rune {
	switch {
	case r >= 'A' && r <= 'Z':
		return r + 32
	case r == 'Σ':
		return 'σ'
	}
	return r
}

diff_flip :: proc(r: rune) -> rune {
	switch {
	case r >= 'a' && r <= 'z':
		return r - 32
	case r >= 'A' && r <= 'Z':
		return r + 32
	case r == 'Σ':
		return 'σ'
	case r == 'σ':
		return 'Σ'
	}
	return r
}

diff_string :: proc(rs: []rune) -> string {
	b := strings.builder_make()
	for r in rs {
		strings.write_rune(&b, r)
	}
	return strings.to_string(b)
}

@(test)
match_ranges_agree_with_a_brute_force_matcher :: proc(t: ^testing.T) {
	alphabet := DIFF_ALPHABET
	rng := Rng{0x2545F4914F6CDD1D}
	for _ in 0 ..< 400 {
		n := rng_range(&rng, 0, 20)
		text := make([]rune, n)
		defer delete(text)
		for i in 0 ..< n {
			text[i] = alphabet[rng_range(&rng, 0, len(alphabet) - 1)]
		}
		m := rng_range(&rng, 1, 3)
		query := make([]rune, m)
		defer delete(query)
		if n >= m && rng_range(&rng, 0, 1) == 0 {
			// A substring of the text with its case flipped, so hits are common.
			start := rng_range(&rng, 0, n - m)
			for k in 0 ..< m {
				query[k] = diff_flip(text[start + k])
			}
		} else {
			for k in 0 ..< m {
				query[k] = alphabet[rng_range(&rng, 0, len(alphabet) - 1)]
			}
		}

		// Independent prefixes: UTF-16 units and UTF-8 bytes before each scalar.
		unit_prefix := make([]int, n + 1)
		defer delete(unit_prefix)
		byte_prefix := make([]int, n + 1)
		defer delete(byte_prefix)
		for i in 0 ..< n {
			unit_prefix[i + 1] = unit_prefix[i] + (2 if text[i] >= 0x10000 else 1)
			byte_prefix[i + 1] = byte_prefix[i] + utf8.rune_size(text[i])
		}

		// Brute force: try every start, take the first scalar of each fold, advance by the
		// needle on a hit and by one scalar on a miss.
		want := make([dynamic][2]int)
		defer delete(want)
		for i := 0; i < n; {
			hit := i + m <= n
			for k := 0; hit && k < m; k += 1 {
				hit = diff_fold(text[i + k]) == diff_fold(query[k])
			}
			if hit {
				append(&want, [2]int{unit_prefix[i], unit_prefix[i + m]})
				i += m
			} else {
				i += 1
			}
		}

		text_str := diff_string(text)
		defer delete(text_str)
		query_str := diff_string(query)
		defer delete(query_str)
		units := units_of(text_str)
		defer delete(units)
		d, ok, res := utf16_decode(units, context.allocator)
		defer decoded_destroy(&d, context.allocator)
		testing.expect(t, ok && res == .None)
		testing.expect_value(t, d.text, text_str)
		testing.expect_value(t, len(d.boundaries), n + 1)
		if len(d.boundaries) == n + 1 {
			for i in 0 ..= n {
				testing.expect_value(t, d.boundaries[i], Boundary{byte_prefix[i], unit_prefix[i]})
			}
		}

		got, mres := utf16_match_ranges(d, query_str, context.allocator)
		defer delete(got)
		testing.expect_value(t, mres, page.Resource_Error.None)
		testing.expect_value(t, len(got), len(want))
		if len(got) == len(want) {
			for i in 0 ..< len(got) {
				testing.expect_value(t, [2]int{got[i].start, got[i].end}, want[i])
				// Both ends land on scalar boundaries, and the matched bytes fold to the needle.
				lo, lok := boundary_of_unit(d.boundaries, got[i].start)
				hi, hok := boundary_of_unit(d.boundaries, got[i].end)
				testing.expect(t, lok && hok && hi - lo == m)
				if lok && hok && hi - lo == m {
					k := 0
					for r in d.text[d.boundaries[lo].byte:d.boundaries[hi].byte] {
						testing.expect_value(t, diff_fold(r), diff_fold(query[k]))
						k += 1
					}
				}
			}
		}
	}
}

// ---------------------------------------------------------------------------------------
// Differential: located boxes against occurrence counts in the page text

// Non-overlapping case-insensitive occurrences, counted by the standard library on ASCII.
ascii_count :: proc(haystack, needle: string) -> int {
	h := strings.to_lower(haystack)
	defer delete(h)
	n := strings.to_lower(needle)
	defer delete(n)
	return strings.count(h, n)
}

@(test)
locate_counts_agree_with_page_text_occurrences :: proc(t: ^testing.T) {
	for rotation in ([4]int{0, 90, 180, 270}) {
		data := fx.two_words(rotation, FULL_CROP, false)
		s := open_ok(t, data)
		text, present, res := extract_page_text(s, 0)
		testing.expect(t, present && res == .None)
		for query in ([]string{"a", "e", "n", "l", "ea", "lean", "FAR", "r", "zz"}) {
			rects, lres := locate_text(s, 0, query)
			testing.expect_value(t, lres, page.Resource_Error.None)
			testing.expect_value(t, len(rects), ascii_count(text, query))
			for r in rects {
				testing.expect(t, page.norm_rect_has_area(r))
				testing.expect(t, u32(r.x1) <= page.NORM_SCALE && u32(r.y1) <= page.NORM_SCALE)
			}
			delete(rects)
		}
		delete(text)
		close(&s)
		delete(data)
	}
}

// ---------------------------------------------------------------------------------------
// Integration: region text follows geometry

@(test)
region_text_splits_the_page_at_the_display_midline :: proc(t: ^testing.T) {
	data := fx.two_words(0, FULL_CROP, false)
	defer delete(data)
	s := open_ok(t, data)
	defer close(&s)
	// Lean sits above the midline of the display and Far below it.
	top, top_ok, tres := extract_region_text(s, 0, page.Norm_Rect{0, 0, 10000, 5000})
	defer delete(top)
	testing.expect(t, top_ok && tres == .None)
	testing.expect(t, strings.contains(top, "Lean") && !strings.contains(top, "Far"))
	bottom, bottom_ok, bres := extract_region_text(s, 0, page.Norm_Rect{0, 5000, 10000, 10000})
	defer delete(bottom)
	testing.expect(t, bottom_ok && bres == .None)
	testing.expect(t, strings.contains(bottom, "Far") && !strings.contains(bottom, "Lean"))
}

@(test)
region_text_is_limited_to_the_crop_box :: proc(t: ^testing.T) {
	crop := [4]int{40, 90, 240, 170} // keeps Lean, drops Far
	for rotation in ([4]int{0, 90, 180, 270}) {
		data := fx.two_words(rotation, crop, true)
		s := open_ok(t, data)
		text, present, res := extract_region_text(s, 0, NORM_FULL)
		testing.expect(t, present && res == .None)
		testing.expect(t, strings.contains(text, "Lean"))
		testing.expect(t, !strings.contains(text, "Far"))
		delete(text)
		// The word that is cropped away has no display box at all.
		rects, lres := locate_text(s, 0, "Far")
		testing.expect(t, len(rects) == 0 && lres == .None)
		delete(rects)
		close(&s)
		delete(data)
	}
}

// ---------------------------------------------------------------------------------------
// Integration: two opens of the same bytes are observably identical

@(test)
independent_opens_agree_exactly :: proc(t: ^testing.T) {
	data := fx.two_words(90, [4]int{20, 20, 280, 180}, true)
	defer delete(data)
	a := open_ok(t, data)
	defer close(&a)
	b := open_ok(t, data)
	defer close(&b)
	testing.expect(t, a.state != b.state)
	va, vb := page_source(a), page_source(b)
	testing.expect_value(t, page.page_source_id(va), page.page_source_id(vb))
	ma, _ := page.page_source_page_meta(va, 0)
	mb, _ := page.page_source_page_meta(vb, 0)
	testing.expect_value(t, ma.width, mb.width)
	testing.expect_value(t, ma.height, mb.height)
	testing.expect_value(t, ma.kind, mb.kind)

	la, pa, ra := page.page_source_text_layer(va, 0)
	defer page.text_layer_lease_release(&la)
	lb, pb, rb := page.page_source_text_layer(vb, 0)
	defer page.text_layer_lease_release(&lb)
	testing.expect(t, pa && pb && ra == .None && rb == .None)
	testing.expect_value(t, len(la.layer.blocks), len(lb.layer.blocks))
	if len(la.layer.blocks) == len(lb.layer.blocks) {
		for i in 0 ..< len(la.layer.blocks) {
			x, y := la.layer.blocks[i], lb.layer.blocks[i]
			testing.expect_value(t, x.id, y.id)
			testing.expect_value(t, x.text, y.text)
			testing.expect_value(t, len(x.words), len(y.words))
			if len(x.words) == len(y.words) {
				for k in 0 ..< len(x.words) {
					testing.expect_value(t, x.words[k], y.words[k])
				}
			}
		}
	}

	bma := render_view(t, a, 0, 130, 150)
	defer page.bitmap_destroy(&bma)
	bmb := render_view(t, b, 0, 130, 150)
	defer page.bitmap_destroy(&bmb)
	testing.expect_value(t, len(bma.pixels), len(bmb.pixels))
	if len(bma.pixels) == len(bmb.pixels) {
		same := true
		for i in 0 ..< len(bma.pixels) {
			if bma.pixels[i] != bmb.pixels[i] {
				same = false
				break
			}
		}
		testing.expect(t, same, "the same bytes rendered differently")
	}
}

@(test)
trailing_byte_changes_identity_not_content :: proc(t: ^testing.T) {
	data := fx.two_words(0, FULL_CROP, false)
	defer delete(data)
	longer := make([]u8, len(data) + 1)
	defer delete(longer)
	copy(longer, data)
	longer[len(data)] = '\n'
	a := open_ok(t, data)
	defer close(&a)
	b := open_ok(t, longer)
	defer close(&b)
	ida, idb := page.page_source_id(page_source(a)), page.page_source_id(page_source(b))
	testing.expect(t, ida != idb)
	testing.expect_value(t, idb, fnv1a_64(longer))
	ta, _, _ := extract_page_text(a, 0)
	defer delete(ta)
	tb, _, _ := extract_page_text(b, 0)
	defer delete(tb)
	testing.expect_value(t, ta, tb)
}

// ---------------------------------------------------------------------------------------
// Boundary: raster limits

@(test)
raster_side_limits_are_exact :: proc(t: ^testing.T) {
	data := fx.shapes(0, FULL_CROP, false)
	defer delete(data)
	s := open_ok(t, data)
	defer close(&s)
	view := page_source(s)

	// Exactly the side cap is allowed while the area stays small.
	for dims in ([][2]u32{{MAX_RASTER_SIDE, 1}, {1, MAX_RASTER_SIDE}}) {
		bm := render_view(t, s, 0, dims[0], dims[1])
		testing.expect_value(t, bm.width, dims[0])
		testing.expect_value(t, bm.height, dims[1])
		testing.expect_value(t, len(bm.pixels), int(dims[0]) * int(dims[1]) * 4)
		opaque := true
		for i := 3; i < len(bm.pixels); i += 4 {
			if bm.pixels[i] != 255 {
				opaque = false
				break
			}
		}
		testing.expect(t, opaque, "every pixel is opaque")
		page.bitmap_destroy(&bm)
	}

	// One over the side cap, or one pixel row over the area cap with legal sides, is refused
	// before any bitmap is requested: the only allocation is the small diagnostic.
	over := [][2]u32{{MAX_RASTER_SIDE + 1, 1}, {1, MAX_RASTER_SIDE + 1}, {MAX_RASTER_SIDE, 2049}, {2049, MAX_RASTER_SIDE}, {8193, 8192}}
	for dims in over {
		counting: Counting
		allocator := counting_make(&counting, 0)
		bm, rerr, res := page.page_source_render(view, 0, dims[0], dims[1], nil, allocator)
		testing.expect_value(t, rerr.kind, page.Render_Error_Kind.Backend)
		testing.expect_value(t, res, page.Resource_Error.None)
		testing.expect_value(t, len(bm.pixels), 0)
		testing.expect(t, counting.largest < 4096, "no bitmap-sized request was made")
		page.render_error_destroy(&rerr)
		testing.expect_value(t, counting.live, 0)
	}
}

@(test)
raster_extreme_aspect_still_covers_the_page :: proc(t: ^testing.T) {
	data := fx.shapes(0, FULL_CROP, false)
	defer delete(data)
	s := open_ok(t, data)
	defer close(&s)
	// A wide strip: the page is scaled to fit the height and padded with white on both sides.
	bm := render_view(t, s, 0, 600, 20)
	defer page.bitmap_destroy(&bm)
	testing.expect_value(t, len(bm.pixels), 600 * 20 * 4)
	testing.expect(t, is_white(pixel(bm, 0, 10)))
	testing.expect(t, is_white(pixel(bm, 599, 10)))
	// Scale is 0.1, so the page is 30 x 20 px centered at x = 285..315. The red patch
	// (0..60 x 0..40 pt) covers x 285..291, y 16..20; the blue one x 309..315, y 0..4.
	testing.expect(t, is_red(pixel(bm, 288, 18)))
	testing.expect(t, is_blue(pixel(bm, 312, 2)))
	testing.expect(t, is_white(pixel(bm, 284, 10)))
	testing.expect(t, is_white(pixel(bm, 316, 10)))
}

// ---------------------------------------------------------------------------------------
// Allocation: refuse each request in turn across the remaining paths

@(test)
image_region_allocation_failures_leave_no_partial_owner :: proc(t: ^testing.T) {
	data := fx.images(.Repeated, 0, FULL_CROP, false)
	defer delete(data)
	s := open_ok(t, data)
	defer close(&s)
	view := page_source(s)
	finished := false
	for fail_at in 1 ..= 60 {
		counting: Counting
		allocator := counting_make(&counting, fail_at)
		lease, res := page.page_source_image_regions(view, 0, allocator)
		if res != .None {
			testing.expect_value(t, res, page.Resource_Error.Out_Of_Memory)
			testing.expect(t, len(lease.regions) == 0 && lease.owner == nil && lease.release == nil)
		} else {
			testing.expect_value(t, len(lease.regions), 3)
			page.image_region_lease_release(&lease)
			finished = true
		}
		testing.expect_value(t, counting.live, 0)
		if finished {
			break
		}
	}
	testing.expect(t, finished, "some allocation budget lets the scan succeed")
	again, ares := page.page_source_image_regions(view, 0)
	defer page.image_region_lease_release(&again)
	testing.expect(t, ares == .None && len(again.regions) == 3)
}

@(test)
cid_text_layer_allocation_failures_leave_no_partial_owner :: proc(t: ^testing.T) {
	lines := [][]string{{"自", "然", "数"}, {"𠮷", "野", " ", "L", "e", "a", "n"}}
	data := fx.cid_text(lines, 0)
	defer delete(data)
	s := open_ok(t, data)
	defer close(&s)
	view := page_source(s)
	finished := false
	for fail_at in 1 ..= 1500 {
		counting: Counting
		allocator := counting_make(&counting, fail_at)
		lease, present, res := page.page_source_text_layer(view, 0, allocator)
		expect_sweep_class(t, res, counting, fail_at)
		if res != .None {
			testing.expect(t, !present && lease.owner == nil && lease.release == nil && len(lease.layer.blocks) == 0)
		} else {
			testing.expect(t, present)
			page.text_layer_lease_release(&lease)
			finished = true
		}
		testing.expect_value(t, counting.live, 0)
		if finished {
			break
		}
	}
	testing.expect(t, finished, "some allocation budget lets the layer succeed")
}

@(test)
open_allocation_failures_across_a_multipage_document :: proc(t: ^testing.T) {
	data := fx.multi_page([]string{"Lean", "Far"}, 3)
	defer delete(data)
	finished := false
	for fail_at in 1 ..= 40 {
		counting: Counting
		allocator := counting_make(&counting, fail_at)
		s, err, res := open_bytes(data, allocator)
		if res != .None {
			testing.expect_value(t, res, page.Resource_Error.Out_Of_Memory)
			testing.expect_value(t, err, Open_Error.None)
			testing.expect(t, s.state == nil)
		} else {
			testing.expect_value(t, err, Open_Error.None)
			testing.expect_value(t, page.page_source_page_count(page_source(s)), u32(3))
			close(&s)
			finished = true
		}
		testing.expect_value(t, counting.live, 0)
		if finished {
			break
		}
	}
	testing.expect(t, finished)
}

// ---------------------------------------------------------------------------------------
// Integration: leases are disposed on another thread than the one that acquired them

Release_Job :: struct {
	text:   page.Text_Layer_Lease,
	images: page.Image_Region_Lease,
}

release_job_main :: proc(th: ^thread.Thread) {
	job := cast(^Release_Job)th.data
	page.text_layer_lease_release(&job.text)
	page.image_region_lease_release(&job.images)
}

@(test)
leases_can_be_released_on_another_thread_after_close :: proc(t: ^testing.T) {
	data := fx.two_words(0, FULL_CROP, false)
	defer delete(data)
	counting: Counting
	allocator := counting_make(&counting, 0)
	s := open_ok(t, data)
	view := page_source(s)
	job: Release_Job
	present: bool
	res: page.Resource_Error
	job.text, present, res = page.page_source_text_layer(view, 0, allocator)
	testing.expect(t, present && res == .None)
	job.images, res = page.page_source_image_regions(view, 0, allocator)
	testing.expect_value(t, res, page.Resource_Error.None)
	testing.expect(t, counting.live > 0)
	close(&s) // the leases own their storage, so they outlive the source

	th := thread.create(release_job_main)
	th.data = &job
	thread.start(th)
	thread.join(th)
	thread.destroy(th)
	testing.expect_value(t, counting.live, 0)
	testing.expect(t, job.text.release == nil && job.images.release == nil)
}
