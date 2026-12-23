#+test
package lasso

import "core:strings"
import "core:testing"

EN :: "Hello. World." // H0 e1 l2 l3 o4 .5 _6 W7 o8 r9 l10 d11 .12
JA :: "今日は。晴れ！" // 今日は = 0..9, 。= 9..12, 晴れ = 12..18, ！= 18..21

fixture_blocks :: proc() -> [3]Block {
	return [3]Block{{9, EN}, {2, JA}, {3, ""}}
}

@(test)
interleaved_blocks_media_gaps_and_crop :: proc(t: ^testing.T) {
	blocks := fixture_blocks()
	targets := []Target {
		text_target(9, 0, 2, Box{0, 0, 5, 5}),
		media_target(5, Box{10, 0, 15, 5}),
		text_target(2, 9, 12, Box{0, 10, 5, 15}),
		text_target(9, 8, 9, Box{6, 0, 9, 5}),
		media_target(5, Box{20, 0, 25, 5}), // duplicate media id keeps its slot
		text_target(77, 0, 1, Box{500, 500, 510, 510}), // missing but unhit: ignored
	}
	sel, err := extract(BIG[:], targets, blocks[:], context.allocator)
	defer selection_destroy(&sel)
	testing.expect_value(t, err, Error.None)
	// Group order follows the first hit: block 9 then block 2. The gap
	// between spans (0,2) and (8,9) is covered by one envelope.
	testing.expect_value(t, len(sel.ranges), 2)
	if len(sel.ranges) == 2 {
		testing.expect_value(t, sel.ranges[0], Text_Range{9, 0, 13})
		testing.expect_value(t, sel.ranges[1], Text_Range{2, 0, 12})
	}
	testing.expect_value(t, sel.text, "Hello. World.\n今日は。")
	testing.expect_value(t, len(sel.media), 2)
	if len(sel.media) == 2 {
		testing.expect_value(t, sel.media[0], u64(5))
		testing.expect_value(t, sel.media[1], u64(5))
	}
	testing.expect(t, sel.has_crop)
	testing.expect_value(t, sel.crop, Box{0, 0, 25, 15})
}

@(test)
reversed_and_nested_spans :: proc(t: ^testing.T) {
	blocks := []Block{{9, EN}}
	// A later reversed hit contributes its own start (12): the Rust
	// aggregation would take max(1, 3) and lose the second sentence.
	targets := []Target{text_target(9, 0, 1, Box{0, 0, 1, 1}), text_target(9, 12, 3, Box{2, 0, 3, 1})}
	sel, err := extract(BIG[:], targets, blocks, context.allocator)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, sel.ranges[0], Text_Range{9, 0, 13})
	selection_destroy(&sel)
	// A lone reversed span collapses at its start.
	targets = []Target{text_target(9, 8, 3, Box{0, 0, 1, 1})}
	sel, err = extract(BIG[:], targets, blocks, context.allocator)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, sel.ranges[0], Text_Range{9, 6, 13})
	testing.expect_value(t, sel.text, " World.")
	selection_destroy(&sel)
	// Nested and overlapping spans merge to one envelope.
	targets = []Target{text_target(9, 0, 12, Box{0, 0, 1, 1}), text_target(9, 2, 4, Box{0, 0, 1, 1}), text_target(9, 3, 7, Box{0, 0, 1, 1})}
	sel, err = extract(BIG[:], targets, blocks, context.allocator)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, len(sel.ranges), 1)
	testing.expect_value(t, sel.text, EN)
	selection_destroy(&sel)
}

@(test)
empty_groups_keep_their_separator :: proc(t: ^testing.T) {
	blocks := fixture_blocks()
	targets := []Target{text_target(3, 0, 0, Box{0, 0, 1, 1}), text_target(9, 0, 1, Box{0, 0, 1, 1}), text_target(3, 5, 1, Box{0, 0, 1, 1})}
	sel, err := extract(BIG[:], targets, blocks[:], context.allocator)
	defer selection_destroy(&sel)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, len(sel.ranges), 2)
	testing.expect_value(t, sel.text, "\nHello.")
}

@(test)
media_only_no_hits_and_short_polygon :: proc(t: ^testing.T) {
	// Media-only: crop is the media box, there is no text.
	targets := []Target{media_target(4, Box{3, 4, 8, 9}), media_target(4, Box{-7, 0, -2, 2}), media_target(1, Box{900, 900, 901, 901})}
	sel, err := extract(BIG[:], targets, nil, context.allocator)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, len(sel.ranges), 0)
	testing.expect_value(t, sel.text, "")
	testing.expect_value(t, len(sel.media), 2)
	testing.expect_value(t, sel.crop, Box{-7, 0, 8, 9})
	testing.expect(t, sel.has_crop)
	selection_destroy(&sel)
	testing.expect(t, zero_selection(sel))
	// No hits: crop is absent (not a zero box).
	none, none_err := extract(BIG[:], targets[2:], nil, context.allocator)
	testing.expect_value(t, none_err, Error.None)
	testing.expect(t, !none.has_crop)
	testing.expect_value(t, len(none.media), 0)
	// A two-sample polygon is a successful empty selection.
	empty, empty_err := extract(BIG[:2], targets, nil, context.allocator)
	testing.expect_value(t, empty_err, Error.None)
	testing.expect(t, !empty.has_crop)
	testing.expect_value(t, len(empty.ranges), 0)
	// Text and media ids are independent namespaces.
	blocks := []Block{{4, "Hi."}}
	both := []Target{text_target(4, 0, 1, Box{0, 0, 1, 1}), media_target(4, Box{2, 2, 3, 3})}
	mixed, mixed_err := extract(BIG[:], both, blocks, context.allocator)
	defer selection_destroy(&mixed)
	testing.expect_value(t, mixed_err, Error.None)
	testing.expect_value(t, mixed.text, "Hi.")
	testing.expect_value(t, len(mixed.media), 1)
	testing.expect_value(t, mixed.crop, Box{0, 0, 3, 3})
}

@(test)
atomic_failures :: proc(t: ^testing.T) {
	good := Block{9, EN}
	targets := []Target{text_target(9, 0, 1, Box{0, 0, 1, 1}), text_target(2, 0, 1, Box{0, 0, 1, 1})}
	// Late missing block invalidates the whole attempt.
	sel, err := extract(BIG[:], targets, []Block{good}, context.allocator)
	testing.expect_value(t, err, Error.Missing_Block)
	testing.expect(t, zero_selection(sel))
	// Invalid UTF-8 in a hit block is a hard error, not a missing block.
	bad := []Block{good, {2, "ab\xffcd"}}
	sel, err = extract(BIG[:], targets, bad, context.allocator)
	testing.expect_value(t, err, Error.Invalid_Utf8)
	testing.expect(t, zero_selection(sel))
	// An invalid block that no hit selects is never read.
	sel, err = extract(BIG[:], targets[:1], bad, context.allocator)
	testing.expect_value(t, err, Error.None)
	selection_destroy(&sel)
	// Duplicate block ids are invalid data.
	dup := []Block{good, good}
	sel, err = extract(BIG[:], targets[:1], dup, context.allocator)
	testing.expect_value(t, err, Error.Invalid_Data)
	testing.expect(t, zero_selection(sel))
}

@(test)
every_allocation_failure_is_clean :: proc(t: ^testing.T) {
	blocks := fixture_blocks()
	targets := []Target {
		text_target(9, 0, 2, Box{0, 0, 5, 5}),
		media_target(5, Box{10, 0, 15, 5}),
		text_target(2, 9, 12, Box{0, 10, 5, 15}),
		text_target(9, 8, 9, Box{6, 0, 9, 5}),
	}
	probe: Fail_State
	pa := fail_allocator(&probe)
	ok_sel, ok_err := extract(BIG[:], targets, blocks[:], pa)
	testing.expect_value(t, ok_err, Error.None)
	selection_destroy(&ok_sel)
	testing.expect_value(t, probe.live, 0)
	total := probe.count
	testing.expect(t, total >= 4)
	for fail in 1 ..= total {
		s: Fail_State
		s.fail_at = fail
		a := fail_allocator(&s)
		sel, err := extract(BIG[:], targets, blocks[:], a)
		testing.expect_value(t, err, Error.Out_Of_Memory)
		testing.expect(t, zero_selection(sel))
		testing.expect_value(t, s.live, 0)
	}
	// Resubmission after the failure succeeds.
	s2: Fail_State
	a2 := fail_allocator(&s2)
	again, again_err := extract(BIG[:], targets, blocks[:], a2)
	testing.expect_value(t, again_err, Error.None)
	selection_destroy(&again)
	testing.expect_value(t, s2.live, 0)
}

// The selection owns independent copies: mutating or freeing every input
// after success cannot change it.
@(test)
selection_survives_input_mutation :: proc(t: ^testing.T) {
	src := strings.clone(EN)
	blocks := []Block{{9, src}}
	targets := make([]Target, 1)
	targets[0] = text_target(9, 0, 1, Box{0, 0, 1, 1})
	poly := make([]Point, 3)
	poly[0], poly[1], poly[2] = Point{-5, -5}, Point{5, -5}, Point{0, 5}
	sel, err := extract(poly, targets, blocks, context.allocator)
	defer selection_destroy(&sel)
	testing.expect_value(t, err, Error.None)
	for i in 0 ..< len(src) {
		(transmute([]u8)src)[i] = 'X'
	}
	targets[0] = {}
	poly[0] = {}
	delete(src)
	delete(targets)
	delete(poly)
	testing.expect_value(t, sel.text, "Hello.")
	testing.expect_value(t, sel.ranges[0], Text_Range{9, 0, 6})
}

// Extreme offsets never index out of range.
@(test)
huge_offsets_clamp :: proc(t: ^testing.T) {
	blocks := []Block{{9, EN}}
	targets := []Target{text_target(9, max(uint) - 1, max(uint), Box{0, 0, 1, 1})}
	sel, err := extract(BIG[:], targets, blocks, context.allocator)
	defer selection_destroy(&sel)
	testing.expect_value(t, err, Error.None)
	// Both offsets floor to EOF just after the final period: an empty
	// position after punctuation starts the (empty) next sentence.
	testing.expect_value(t, sel.text, "")
	testing.expect_value(t, sel.ranges[0], Text_Range{9, 13, 13})
}

// A corrupted kind on a hit target is invalid data (atomic, nothing leaked);
// the same value on a target that is not hit is never read.
@(test)
corrupt_kind_is_invalid_data_atomically :: proc(t: ^testing.T) {
	fs: Fail_State
	a := fail_allocator(&fs)
	blocks := fixture_blocks()
	bad := text_target(9, 0, 1, Box{0, 0, 10, 10})
	bad.kind = Target_Kind(9)
	far := bad
	far.box = Box{500, 500, 510, 510}
	poly := []Point{{-5, -5}, {20, -5}, {20, 20}}
	targets := []Target{text_target(9, 0, 1, Box{0, 0, 10, 10}), bad}
	sel, err := extract(poly, targets, blocks[:], a)
	testing.expect_value(t, err, Error.Invalid_Data)
	testing.expect(t, zero_selection(sel))
	testing.expect_value(t, fs.live, 0)
	targets = []Target{text_target(9, 0, 1, Box{0, 0, 10, 10}), far}
	sel, err = extract(poly, targets, blocks[:], a)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, len(sel.ranges), 1)
	selection_destroy(&sel)
	testing.expect_value(t, fs.live, 0)
}

// Records every predicate call and accepts the boxes whose x0 bit is set in mask.
Probe :: struct {
	mask:  int,
	seen:  [4]i32,
	calls: int,
}

probe_overlap :: proc(_: []Point, box: Box, user: rawptr) -> bool {
	p := (^Probe)(user)
	p.seen[p.calls] = box.x0
	p.calls += 1
	return p.mask & (1 << uint(box.x0)) != 0
}

probe_targets :: proc() -> [4]Target {
	return {
		media_target(10, Box{0, 0, 0, 0}),
		text_target(1, 0, 1, Box{1, 0, 1, 0}),
		media_target(12, Box{2, 0, 2, 0}),
		text_target(3, 0, 1, Box{3, 0, 3, 0}),
	}
}

@(test)
filter_hits_with_keeps_order_and_calls_once_per_target :: proc(t: ^testing.T) {
	targets := probe_targets()
	p := Probe{mask = 0b1010}
	hits, err := filter_hits_with(BIG[:3], targets[:], probe_overlap, &p, context.allocator)
	defer delete(hits)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, p.calls, 4)
	for want, i in ([]i32{0, 1, 2, 3}) {
		testing.expect_value(t, p.seen[i], want)
	}
	if testing.expect_value(t, len(hits), 2) {
		testing.expect_value(t, hits[0], targets[1])
		testing.expect_value(t, hits[1], targets[3])
	}
}

@(test)
filter_hits_with_never_calls_pred_on_invalid_input :: proc(t: ^testing.T) {
	targets := probe_targets()
	fs: Fail_State
	a := fail_allocator(&fs)
	p := Probe{mask = 0b1111}
	for n in 0 ..< 3 {
		hits, err := filter_hits_with(BIG[:n], targets[:], probe_overlap, &p, a)
		testing.expect_value(t, err, Error.None)
		testing.expect(t, hits == nil)
	}
	hits, err := filter_hits_with(BIG[:], nil, probe_overlap, &p, a)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, hits == nil)
	hits, err = filter_hits_with(BIG[:], targets[:], nil, &p, a)
	testing.expect_value(t, err, Error.Invalid_Data)
	testing.expect(t, hits == nil)
	testing.expect_value(t, p.calls, 0)
	testing.expect_value(t, fs.count, 0)
	// No accepted target is nil with nothing left live.
	p.mask = 0
	hits, err = filter_hits_with(BIG[:], targets[:], probe_overlap, &p, a)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, hits == nil)
	testing.expect_value(t, p.calls, 4)
	testing.expect_value(t, fs.live, 0)
}

@(test)
filter_hits_allocation_failures_are_clean :: proc(t: ^testing.T) {
	targets := probe_targets()
	// The hit mask and the result are the two allocations.
	for fail in 1 ..= 2 {
		for custom in ([]bool{false, true}) {
			fs := Fail_State{fail_at = fail}
			a := fail_allocator(&fs)
			p := Probe{mask = 0b1111}
			hits: []Target
			err: Error
			if custom {
				hits, err = filter_hits_with(BIG[:], targets[:], probe_overlap, &p, a)
			} else {
				hits, err = filter_hits(BIG[:], targets[:], a)
			}
			testing.expect_value(t, err, Error.Out_Of_Memory)
			testing.expect(t, hits == nil)
			testing.expect_value(t, fs.live, 0)
		}
	}
}

@(test)
filter_hits_agrees_with_extract :: proc(t: ^testing.T) {
	targets := []Target{media_target(4, Box{3, 4, 8, 9}), media_target(7, Box{900, 900, 901, 901}), media_target(2, Box{-7, 0, -2, 2})}
	hits, err := filter_hits(BIG[:], targets, context.allocator)
	defer delete(hits)
	testing.expect_value(t, err, Error.None)
	sel, sel_err := extract(BIG[:], targets, nil, context.allocator)
	defer selection_destroy(&sel)
	testing.expect_value(t, sel_err, Error.None)
	if testing.expect_value(t, len(hits), 2) && testing.expect_value(t, len(sel.media), 2) {
		testing.expect_value(t, hits[0].id, u64(4))
		testing.expect_value(t, hits[1].id, u64(2))
		testing.expect_value(t, sel.media[0], hits[0].id)
		testing.expect_value(t, sel.media[1], hits[1].id)
	}
}
