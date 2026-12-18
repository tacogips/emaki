#+test
package document_host

import "core:fmt"
import "core:math"
import "core:mem"
import "core:testing"

// Counterexample boundaries for the pure helpers behind the Lean proofs and
// the UTF-16 index. Each case is an input the oracle vectors do not emit:
// non-finite or out-of-lattice coordinates, saturated fit/stack arithmetic,
// a zero serial, clips that only touch, surrogate-pair interiors, and a
// failure of the second index allocation (which must free the first).

nan64 :: proc() -> f64 {
	return transmute(f64)u64(0x7FF8000000000000)
}

@(test)
lattice_and_stop_reject_nonfinite_and_out_of_range :: proc(t: ^testing.T) {
	for bad in ([5]f64{nan64(), math.inf_f64(1), math.inf_f64(-1), LATTICE_LIMIT / LATTICE, -(LATTICE_LIMIT / LATTICE)}) {
		_, ok := lattice_key(bad)
		testing.expectf(t, !ok, "lattice_key(%v) must reject", bad)
	}
	zero_key, zero_ok := lattice_key(-0.0)
	testing.expect(t, zero_ok && zero_key == 0)

	stops := []Stop{{byte = 5, x = 10}, {byte = 3, x = 10}}
	_, ok := choose_stop(stops[:0], 0)
	testing.expect(t, !ok, "empty stop list")
	for probe in ([3]f64{nan64(), math.inf_f64(1), math.inf_f64(-1)}) {
		_, probe_ok := choose_stop(stops, probe)
		testing.expect(t, !probe_ok, "non-finite probe")
	}
	// A single non-finite stop anywhere rejects the whole choice, even last.
	trailing_nan := []Stop{{byte = 1, x = 0}, {byte = 2, x = nan64()}}
	_, ok = choose_stop(trailing_nan, 0)
	testing.expect(t, !ok, "trailing NaN stop")
	trailing_inf := []Stop{{byte = 1, x = 0}, {byte = 2, x = math.inf_f64(1)}}
	_, ok = choose_stop(trailing_inf, 0)
	testing.expect(t, !ok, "trailing infinite stop")

	// Identical distance/byte/secondary: the lower ordinal wins in any order.
	tied := []Stop{
		{byte = 7, x = 4, ordinal = 9},
		{byte = 7, x = 4, ordinal = 3},
		{byte = 7, x = 4, ordinal = 5},
	}
	idx, idx_ok := choose_stop(tied, 4)
	testing.expect(t, idx_ok && idx == 1)
	// Equal distance and byte: primary beats secondary regardless of ordinal.
	mixed := []Stop{
		{byte = 7, x = 4, secondary = true, ordinal = 0},
		{byte = 7, x = 4, ordinal = 99},
	}
	idx, idx_ok = choose_stop(mixed, 4)
	testing.expect(t, idx_ok && idx == 1)
}

@(test)
fit_and_stack_saturated_boundaries :: proc(t: ^testing.T) {
	for args in ([6][3]i64{{0, 1, 1}, {1, 0, 1}, {1, 1, 0}, {-1, 1, 1}, {1, -1, 1}, {1, 1, -1}}) {
		_, _, ok := fit_slot(args[0], args[1], args[2], true)
		testing.expectf(t, !ok, "fit_slot(%v) must reject", args)
	}
	// The i128 intermediate keeps these exact where i64 multiplication wraps.
	fw, fh, ok := fit_slot(max(i64), max(i64), 1, true)
	testing.expect(t, ok && fw == 1 && fh == 1)
	fw, fh, ok = fit_slot(3, max(i64), 1, true)
	testing.expect(t, ok && fw == 1 && fh == max(i64) / 3)
	// Without fit the available width is ignored entirely.
	fw, fh, ok = fit_slot(2, 5, 1, false)
	testing.expect(t, ok && fw == 2 && fh == 5)
	// Fitting to a width at or above the natural width changes nothing.
	fw, fh, ok = fit_slot(4, 7, 400, true)
	testing.expect(t, ok && fw == 4 && fh == 7)
	// Available width exactly equal to the natural width also changes nothing.
	fw, fh, ok = fit_slot(4, 7, 4, true)
	testing.expect(t, ok && fw == 4 && fh == 7)
	// Fitted height truncates toward zero, then the minimum-one clamp applies:
	// 2*2/3 = 1 exactly, and 1*2/3 = 0 clamps back to 1 (never zero height).
	fw, fh, ok = fit_slot(3, 2, 2, true)
	testing.expect(t, ok && fw == 2 && fh == 1)
	fw, fh, ok = fit_slot(3, 1, 2, true)
	testing.expect(t, ok && fw == 2 && fh == 1, "zero quotient clamps to height 1")

	sum, sok := stack_step(i64(max(i32)) - 1, 1)
	testing.expect(t, sok && sum == i64(max(i32)))
	sum, sok = stack_step(i64(max(i32)) - 5, 5)
	testing.expect(t, sok && sum == i64(max(i32)), "landing exactly on the i32 stack limit")
	_, sok = stack_step(i64(max(i32)) - 5, 6)
	testing.expect(t, !sok, "one past the i32 stack limit from below")
	_, sok = stack_step(i64(max(i32)), 1)
	testing.expect(t, !sok, "one past the i32 stack limit")
	sum, sok = stack_step(0, i64(max(i32)))
	testing.expect(t, sok && sum == i64(max(i32)))
	_, sok = stack_step(i64(max(i32)), i64(max(i32)))
	testing.expect(t, !sok)
	_, sok = stack_step(-1, 1)
	testing.expect(t, !sok, "negative running total")
	for h in ([2]i64{0, -3}) {
		_, sok = stack_step(0, h)
		testing.expect(t, !sok, "non-positive step")
	}
}

@(test)
admission_and_checked_end_boundaries :: proc(t: ^testing.T) {
	cur := Identity{lifetime = 1, source_epoch = 2, generation = 3, geometry = 4, text_revision = 5, serial = 6}
	testing.expect(t, admit(cur, cur, 6, false))
	testing.expect(t, !admit(cur, cur, 6, true), "used ticket")
	testing.expect(t, !admit(cur, cur, 5, false), "older serial")
	testing.expect(t, !admit(cur, cur, 7, false), "newer-than-latest serial")
	// A zero serial never admits, even when candidate, current and latest agree.
	zero := cur
	zero.serial = 0
	testing.expect(t, !admit(zero, zero, 0, false))
	// Every identity field participates: flip one at a time.
	for which in 0 ..< 6 {
		cand := cur
		switch which {
		case 0: cand.lifetime = 9
		case 1: cand.source_epoch = 9
		case 2: cand.generation = 9
		case 3: cand.geometry = 9
		case 4: cand.text_revision = 9
		case 5: cand.serial = 9
		}
		testing.expectf(t, !admit(cur, cand, cand.serial, false), "identity field %d must participate", which)
	}

	end, ok := checked_end(max(u64), 0, max(u64))
	testing.expect(t, ok && end == max(u64))
	end, ok = checked_end(5, 0, 5)
	testing.expect(t, ok && end == 5, "zero length exactly at the limit")
	_, ok = checked_end(max(u64), 1, max(u64))
	testing.expect(t, !ok, "end wraps past u64")
	end, ok = checked_end(0, max(u64), max(u64))
	testing.expect(t, ok && end == max(u64))
	_, ok = checked_end(6, 0, 5)
	testing.expect(t, !ok, "start past limit even with zero length")
	end, ok = checked_end(0, 0, 0)
	testing.expect(t, ok && end == 0, "zero range at zero limit")
	end, ok = checked_end(5, 5, 10)
	testing.expect(t, ok && end == 10, "range ending exactly at the limit")
	_, ok = checked_end(5, 6, 10)
	testing.expect(t, !ok, "one past the limit from inside")
}

@(test)
row_window_and_intersection_counterexamples :: proc(t: ^testing.T) {
	bands := []Band{{y = 0, h = 10}, {y = 10, h = 10}, {y = 20, h = 10}}
	first, last := row_window(bands[:0], 0, 100)
	testing.expect(t, first == 0 && last == 0, "no bands")
	for clip in ([4][2]f64{{nan64(), 10}, {0, nan64()}, {10, 10}, {20, 10}}) {
		first, last = row_window(bands, clip[0], clip[1])
		testing.expectf(t, first == 0 && last == 0, "empty/non-finite clip %v", clip)
	}
	// Touching edges are excluded on both sides.
	first, last = row_window(bands, 10, 20)
	testing.expect(t, first == 1 && last == 2)
	first, last = row_window(bands, 0, 10)
	testing.expect(t, first == 0 && last == 1)
	first, last = row_window(bands, 30, 40)
	testing.expect(t, first == 3 && last == 3, "clip below all bands")
	first, last = row_window(bands, -40, 0)
	testing.expect(t, first == 0 && last == 0, "clip above all bands")

	// Fractional bands and clips keep the same touching-edge exclusions.
	fractional := []Band{{y = 0.5, h = 0.5}}
	first, last = row_window(fractional, 0, 0.5)
	testing.expect(t, first == 0 && last == 0, "clip bottom touches band top")
	first, last = row_window(fractional, 0, 0.75)
	testing.expect(t, first == 0 && last == 1)
	first, last = row_window(fractional, 0.5, 1)
	testing.expect(t, first == 0 && last == 1)
	first, last = row_window(fractional, 1, 2)
	testing.expect(t, first == 1 && last == 1, "clip top touches band bottom")

	// Inverted and point boxes are never visible intersections.
	_, ok := visible_intersection(Box{x0 = 10, y0 = 0, x1 = 0, y1 = 10}, Box{x0 = -5, y0 = 0, x1 = 20, y1 = 10})
	testing.expect(t, !ok, "inverted box")
	_, ok = visible_intersection(Box{x0 = 5, y0 = 5, x1 = 5, y1 = 5}, Box{x0 = 0, y0 = 0, x1 = 9, y1 = 9})
	testing.expect(t, !ok, "point box")
}

@(test)
index16_surrogate_combining_and_overflow_counterexamples :: proc(t: ^testing.T) {
	invalid := []u8{0xff, 0xfe}
	_, err := index16_build(string(invalid))
	testing.expect_value(t, err, Error.Invalid_Utf8)

	empty, eerr := index16_build("")
	testing.expect_value(t, eerr, Error.None)
	defer index16_destroy(&empty)
	testing.expect_value(t, floor_prefix(empty, 5), 0)
	n, nerr := normalize16(empty, {})
	testing.expect(t, nerr == .None && n.actual == Range16{} && n.from == 0 && n.to == 0)

	// Surrogate pair: units are [0, 2, 3] over bytes [0, 4, 5]; unit 1 is
	// the pair interior and floors to the scalar start.
	idx, ierr := index16_build("😀x")
	testing.expect_value(t, ierr, Error.None)
	defer index16_destroy(&idx)
	testing.expect_value(t, floor_prefix(idx, 1), 0)
	testing.expect_value(t, floor_prefix(idx, 2), 1)
	// A byte inside the pair floors to its start: units_at(2) is 0.
	testing.expect_value(t, units_at(idx, 2), u64(0))
	n, nerr = normalize16(idx, {location = 1, length = 1})
	testing.expect(t, nerr == .None && n.actual.location == 0 && n.actual.length == 2 && n.from == 0 && n.to == 4)
	n, nerr = normalize16(idx, {location = 99, length = 0})
	testing.expect(t, nerr == .None && n.actual.location == 3 && n.actual.length == 0 && n.from == 5 && n.to == 5)

	// Combining acute is its own scalar: units [0, 1, 2, 3], bytes [0, 1, 3, 4].
	comb, cerr := index16_build("e\u0301x")
	testing.expect_value(t, cerr, Error.None)
	defer index16_destroy(&comb)
	n, nerr = normalize16(comb, {location = 1, length = 1})
	testing.expect(t, nerr == .None && n.actual.location == 1 && n.actual.length == 1 && n.from == 1 && n.to == 3)
	n, nerr = normalize16(comb, {location = 2, length = 1})
	testing.expect(t, nerr == .None && n.actual.location == 2 && n.actual.length == 1 && n.from == 3 && n.to == 4)

	// A zero-value or length-mismatched index is unavailable, never a
	// silently floored range; byte queries on it floor to unit 0.
	zero_idx: Index16
	_, zerr := normalize16(zero_idx, {})
	testing.expect_value(t, zerr, Error.Unavailable)
	testing.expect_value(t, units_at(zero_idx, 3), u64(0))
	testing.expect_value(t, floor_prefix(zero_idx, 3), 0)
	mb := [2]uint{0, 1}
	mu := [1]u64{0}
	mismatch := Index16{bytes = mb[:], units = mu[:]}
	_, merr := normalize16(mismatch, {})
	testing.expect_value(t, merr, Error.Unavailable)
	testing.expect_value(t, units_at(mismatch, 1), u64(0))

	_, err = normalize16(idx, {location = NS_NOT_FOUND, length = 0})
	testing.expect_value(t, err, Error.Invalid_Data)
	_, err = normalize16(idx, {location = max(u64) - 1, length = 3})
	testing.expect_value(t, err, Error.Overflow)
}

@(test)
index16_partial_allocation_failure_frees_first_array :: proc(t: ^testing.T) {
	for ordinal in 1 ..= 2 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		f := Faulty{inner = mem.tracking_allocator(&track), fail_at = ordinal, enabled = true}
		idx, err := index16_build("ab😀", faulty_allocator(&f))
		testing.expect_value(t, err, Error.Out_Of_Memory)
		testing.expectf(t, f.hit, "ordinal %d was never requested", ordinal)
		testing.expect(t, idx.bytes == nil && idx.units == nil)
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	// The empty index allocates the same two arrays (one sentinel entry
	// each), so both ordinals fault cleanly with no leak.
	for ordinal in 1 ..= 2 {
		track: mem.Tracking_Allocator
		mem.tracking_allocator_init(&track, context.allocator)
		f := Faulty{inner = mem.tracking_allocator(&track), fail_at = ordinal, enabled = true}
		idx, err := index16_build("", faulty_allocator(&f))
		testing.expect_value(t, err, Error.Out_Of_Memory)
		testing.expectf(t, f.hit, "empty ordinal %d was never requested", ordinal)
		testing.expect(t, idx.bytes == nil && idx.units == nil)
		testing.expect_value(t, len(track.allocation_map), 0)
		testing.expect_value(t, len(track.bad_free_array), 0)
		mem.tracking_allocator_destroy(&track)
	}
	// The unfaulted build through the same tracking allocator is leak-clean.
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	idx, err := index16_build("ab😀", mem.tracking_allocator(&track))
	testing.expect_value(t, err, Error.None)
	index16_destroy(&idx)
	// Destroy zeroed the index, so a second destroy (or destroying a
	// zero-value index) is a no-op rather than a double free.
	index16_destroy(&idx)
	zero_idx: Index16
	index16_destroy(&zero_idx)
	testing.expect_value(t, len(track.allocation_map), 0)
	testing.expect_value(t, len(track.bad_free_array), 0)
}

@(test)
geometry_box_and_range_flooring_counterexamples :: proc(t: ^testing.T) {
	// visible_intersection returns the exact max/min box (the oracle vectors
	// already pin the ok flag; here the coordinates and idempotence are pinned).
	r, ok := visible_intersection(Box{0, 0, 10, 10}, Box{5, 5, 20, 20})
	testing.expect(t, ok && r == Box{5, 5, 10, 10})
	r2, ok2 := visible_intersection(r, Box{5, 5, 20, 20})
	testing.expect(t, ok2 && r2 == r, "intersection is idempotent")
	inner, iok := visible_intersection(Box{2, 3, 8, 9}, Box{0, 0, 20, 20})
	testing.expect(t, iok && inner == Box{2, 3, 8, 9}, "containment returns the inner box")
	_, tok := visible_intersection(Box{0, 0, 10, 10}, Box{10, 0, 20, 10})
	testing.expect(t, !tok, "edge-touching boxes have no positive-area intersection")
	r, ok = visible_intersection(Box{-10, -10, 0, 0}, Box{-5, -20, 5, 5})
	testing.expect(t, ok && r == Box{-5, -10, 0, 0}, "negative-coordinate intersection is exact")

	// Distance tie broken by byte also when the lower byte comes first.
	stops := []Stop{{byte = 3, x = 50}, {byte = 5, x = 0}}
	idx, idx_ok := choose_stop(stops, 25)
	testing.expect(t, idx_ok && idx == 0)
	// Equal distance and byte: primary beats secondary when it comes first.
	stops = []Stop{{byte = 7, x = 4}, {byte = 7, x = 4, secondary = true, ordinal = 0}}
	idx, idx_ok = choose_stop(stops, 4)
	testing.expect(t, idx_ok && idx == 0, "primary beats secondary when it comes first")

	// Largest coordinates strictly inside the lattice limit stay exact.
	just_in := f64((1 << 42) - 1)
	key, kok := lattice_key(just_in)
	testing.expect(t, kok && key == (1 << 52) - 1024)
	key, kok = lattice_key(-just_in)
	testing.expect(t, kok && key == -((1 << 52) - 1024))
	half_in := f64(1 << 42) - 0.5
	key, kok = lattice_key(half_in)
	testing.expect(t, kok && key == (1 << 52) - 512)
	key, kok = lattice_key(-half_in)
	testing.expect(t, kok && key == -((1 << 52) - 512))
	key, kok = lattice_key(1)
	testing.expect(t, kok && key == 1024, "unit coordinate keys to one lattice step")
	key, kok = lattice_key(-1)
	testing.expect(t, kok && key == -1024)

	// A range wholly inside one surrogate pair collapses to the empty range
	// at the pair start; a range running past the terminal unit clamps to it.
	idx16, ierr := index16_build("😀x")
	testing.expect_value(t, ierr, Error.None)
	defer index16_destroy(&idx16)
	n, nerr := normalize16(idx16, {location = 0, length = 1})
	testing.expect(t, nerr == .None && n.actual == Range16{} && n.from == 0 && n.to == 0)
	n, nerr = normalize16(idx16, {location = 2, length = 999})
	testing.expect(t, nerr == .None && n.actual.location == 2 && n.actual.length == 1 && n.from == 4 && n.to == 5)
	testing.expect_value(t, units_at(idx16, 4), u64(2))
	testing.expect_value(t, units_at(idx16, 5), u64(3))
	testing.expect_value(t, units_at(idx16, 999), u64(3))

	// Interior bytes of a three-byte scalar floor to its start.
	euro, eerr := index16_build("€x")
	testing.expect_value(t, eerr, Error.None)
	defer index16_destroy(&euro)
	testing.expect_value(t, units_at(euro, 1), u64(0))
	testing.expect_value(t, units_at(euro, 2), u64(0))
	testing.expect_value(t, units_at(euro, 3), u64(1))
}

// The binary searches that replaced the O(N) Band copies on the publish
// path (row_window_rows / slot_window_rows in publication.odin) must agree
// with a brute-force linear window over every clip in a touching-edge grid,
// including the snapped slot tops at fractional scroll. The mutant anchors
// in check.py sit on the two touching-edge comparisons; the grid clips at
// exactly those edges kill them.
@(test)
publication_window_rows_counterexamples :: proc(t: ^testing.T) {
	// Exact touching-edge cases first (also the mutant killing cases).
	trio := [3]Stored_Row{{y = 0, h = 10}, {y = 10, h = 10}, {y = 20, h = 10}}
	f, l := row_window_rows(trio[:0], 0, 100)
	testing.expect(t, f == 0 && l == 0, "row window over no rows")
	for clip in ([4][2]f64{{10, 10}, {20, 10}, {0, nan64()}, {nan64(), 10}}) {
		f, l = row_window_rows(trio[:], clip[0], clip[1])
		testing.expectf(t, f == 0 && l == 0, "empty row clip %v", clip)
	}
	f, l = row_window_rows(trio[:], 10, 20)
	testing.expect(t, f == 1 && l == 2, "row clip touching both edges")
	f, l = row_window_rows(trio[:], -5, 10)
	testing.expect(t, f == 0 && l == 1, "row clip bottom touches second top")

	// The cold Row path, stored rows, and public Band API share the same cuts.
	cold := [3]Row{{y = 0.5, h = 0.5}, {y = 1, h = 1.5}, {y = 3, h = 0.25}}
	stored := [3]Stored_Row{{y = 0.5, h = 0.5}, {y = 1, h = 1.5}, {y = 3, h = 0.25}}
	bands := [3]Band{{y = 0.5, h = 0.5}, {y = 1, h = 1.5}, {y = 3, h = 0.25}}
	// Expected half-open cuts are independent of the shared binary search.
	clips := [10][2]f64{
		{0, 0.5}, {0, 0.75}, {0.5, 1}, {1, 2.5}, {2.5, 3},
		{3.25, 4}, {1, 1}, {2, 1}, {nan64(), 1}, {0, nan64()},
	}
	want := [len(clips)][2]int{
		{0, 0}, {0, 1}, {0, 1}, {1, 2}, {2, 2},
		{3, 3}, {0, 0}, {0, 0}, {0, 0}, {0, 0},
	}
	for clip, i in clips {
		bf, bl := row_window(bands[:], clip[0], clip[1])
		cf, cl := row_window_yh(cold[:], clip[0], clip[1])
		sf, sl := row_window_rows(stored[:], clip[0], clip[1])
		testing.expectf(t, bf == want[i][0] && bl == want[i][1], "row window cuts %v", clip)
		testing.expectf(t, cf == bf && cl == bl && sf == bf && sl == bl, "row window equivalence %v", clip)
	}
	cf, cl := row_window_yh(cold[:0], 0, 1)
	testing.expect(t, cf == 0 && cl == 0, "cold window over no rows")

	// Brute-force agreement over a large band stack and a clip grid that
	// lands on, inside, and between every edge class.
	big := make([dynamic]Stored_Row, 0, 600)
	defer delete(big)
	for i in 0 ..< 600 {
		append(&big, Stored_Row{y = f64(i) * 10, h = 10})
	}
	for top_i in -1 ..= 40 {
		for bot_i in -1 ..= 40 {
			ct, cb := f64(top_i) * 10, f64(bot_i) * 10
			gf, gl := row_window_rows(big[:], ct, cb)
			wf, wl := 600, 600
			if ct < cb {
				wf = 600
				for row, i in big {
					if row.y + row.h > ct { wf = i; break }
				}
				wl = wf
				for wl < 600 && big[wl].y < cb { wl += 1 }
			} else {
				wf, wl = 0, 0
			}
			if gf != wf || gl != wl {
				fmt.eprintln("row window mismatch:", top_i, bot_i, gf, gl, wf, wl)
				testing.expect(t, false, "row_window_rows disagrees with brute force")
			}
		}
	}

	// Slot windows snap once at ceil(y - scroll) + scroll; the brute force
	// recomputes that snapped band independently, then applies the same
	// touching-edge exclusions in document coordinates.
	slots := [4]Media_Slot{{y = 0, h = 10}, {y = 10, h = 10}, {y = 25, h = 10}, {y = 40, h = 5}}
	for scroll in ([4]f64{0, 0.5, 9.5, 100}) {
		for top_i in -1 ..= 10 {
			for bot_i in -1 ..= 10 {
				ct, cb := f64(top_i) * 5, f64(bot_i) * 5
				gf, gl := slot_window_rows(slots[:], scroll, ct, cb)
				wf, wl := 0, 0
				if ct < cb {
					wf, wl = len(slots), len(slots)
					for slot, i in slots {
						snapped := math.ceil(slot.y-scroll) + scroll
						if snapped + slot.h > ct { wf = i; break }
					}
					wl = wf
					for wl < len(slots) {
						snapped := math.ceil(slots[wl].y-scroll) + scroll
						if !(snapped < cb) { break }
						wl += 1
					}
				}
				if gf != wf || gl != wl {
					fmt.eprintln("slot window mismatch:", scroll, top_i, bot_i, gf, gl, wf, wl)
					testing.expect(t, false, "slot_window_rows disagrees with brute force")
				}
			}
		}
	}
	// Integral scroll: a clip bottom exactly at a snapped top excludes the
	// slot (the check.py mutant anchor), and a clip top exactly at a snapped
	// bottom excludes it from below.
	f, l = slot_window_rows(slots[:], 0, 0, 10)
	testing.expect(t, f == 0 && l == 1, "slot clip bottom touches snapped top")
	f, l = slot_window_rows(slots[:], 0, 10, 25)
	testing.expect(t, f == 1 && l == 2, "slot clip edges touch snapped bands")
	f, l = slot_window_rows(slots[:], 0, 45, 50)
	testing.expect(t, f == 4 && l == 4, "slot clip below all snapped bands")
}
