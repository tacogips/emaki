#+test
package document_host

import "core:testing"
import dv "../document_view"
import "../heightmap"

@(private)
hop_open :: proc(t: ^testing.T, h: ^Host, body: string, width: f32) {
	testing.expect_value(t, host_init(h), Error.None)
	testing.expect_value(t, bind(h, dv.Text_Source{text = body}).err, Error.None)
	testing.expect_value(t, configure(h, {width = width, height = 50, scale = 1}), Error.None)
	testing.expect_value(t, dispatch(h, Focus(true)).err, Error.None)
}

@(private)
hop_stage_one_line :: proc(t: ^testing.T, h: ^Host, n: uint, width_x: f64) {
	ticket, err := sample(h)
	testing.expect_value(t, err, Error.None)
	stops := []Stop{{byte = 0, x = 0}, {byte = n, x = width_x}}
	rows := []Row{{y = 0, h = 20, start = 0, end = n, stops = stops}}
	testing.expect_value(t, stage_rows(h, ticket, rows), Error.None)
	settle_measure(t, h, ticket, []heightmap.Text_Update{{line = 0, height = 20}})
}

@(test)
hop_labels_rank_and_jump :: proc(t: ^testing.T) {
	h: Host
	hop_open(t, &h, "one two three four", 200)
	defer host_destroy(&h)
	hop_stage_one_line(t, &h, 18, 180)
	testing.expect_value(t, set_selection16(&h, {location = 0, length = 0}, false).err, Error.None)
	r := dispatch(&h, Key_Input{rune = 'j', cmd = true})
	testing.expect(t, r.consumed && r.err == .None)
	targets, ok := hop_targets(&h)
	testing.expect(t, ok && len(targets) == 3)
	if ok && len(targets) == 3 {
		testing.expect(t, targets[0].byte == 4 && targets[0].label[0] == 'a' && targets[0].depth == 1)
		testing.expect(t, targets[1].byte == 8 && targets[1].label[0] == 's')
		testing.expect(t, targets[2].byte == 14 && targets[2].label[0] == 'd')
	}
	// Typing the second label jumps and collapses the selection there.
	r = dispatch(&h, Key_Input{rune = 's'})
	testing.expect(t, r.consumed && r.selection_changed)
	_, still := hop_targets(&h)
	testing.expect(t, !still)
	sel, serr := selection16(&h)
	testing.expect(t, serr == .None && sel.location == 8 && sel.length == 0)
	// Escape cancels an active hop without moving.
	r = dispatch(&h, Key_Input{rune = 'j', cmd = true})
	testing.expect(t, r.consumed)
	_, still = hop_targets(&h)
	testing.expect(t, still)
	r = dispatch(&h, Key_Input{special = .Escape})
	testing.expect(t, r.consumed)
	_, still = hop_targets(&h)
	testing.expect(t, !still)
	sel, _ = selection16(&h)
	testing.expect(t, sel.location == 8 && sel.length == 0)
	// A miss (label key with no match in depth 1 from here is impossible for
	// a-s-d labels; use a non-label key) cancels and is consumed.
	r = dispatch(&h, Key_Input{rune = 'j', cmd = true})
	testing.expect(t, r.consumed)
	r = dispatch(&h, Key_Input{rune = '1'})
	testing.expect(t, r.consumed)
	_, still = hop_targets(&h)
	testing.expect(t, !still)

	// Pure label geometry: depth is the smallest d with len(HOP_KEYS)^d >= n,
	// and labels count in base len(HOP_KEYS) over HOP_KEYS, most significant
	// key first. The exact powers pin both boundaries.
	testing.expect_value(t, hop_depth(0), 1)
	testing.expect_value(t, hop_depth(1), 1)
	testing.expect_value(t, hop_depth(26), 1)
	testing.expect_value(t, hop_depth(27), 2)
	testing.expect_value(t, hop_depth(676), 2)
	testing.expect_value(t, hop_depth(677), 3)
	testing.expect_value(t, hop_depth(HOP_MAX_TARGETS), 3)
	lab := hop_label_for(0, 1)
	testing.expect(t, lab[0] == 'a' && lab[1] == 0)
	lab = hop_label_for(25, 1)
	testing.expect(t, lab[0] == 'j' && lab[1] == 0)
	lab = hop_label_for(26, 2)
	testing.expect(t, lab[0] == 's' && lab[1] == 'a' && lab[2] == 0)
	lab = hop_label_for(27, 2)
	testing.expect(t, lab[0] == 's' && lab[1] == 's')
	lab = hop_label_for(675, 2)
	testing.expect(t, lab[0] == 'j' && lab[1] == 'j')
}

@(test)
hop_two_digit_labels_narrow_then_jump :: proc(t: ^testing.T) {
	h: Host
	body := "w0 w1 w2 w3 w4 w5 w6 w7 w8 w9 wa wb wc wd we wf wg wh wi wj wk wl wm wn wo wp wq wr"
	hop_open(t, &h, body, 600)
	defer host_destroy(&h)
	hop_stage_one_line(t, &h, uint(len(body)), 600)
	testing.expect_value(t, set_selection16(&h, {location = 0, length = 0}, false).err, Error.None)
	r := dispatch(&h, Key_Input{rune = 'j', cmd = true})
	testing.expect(t, r.consumed)
	targets, ok := hop_targets(&h)
	testing.expect(t, ok && len(targets) == 27)
	if !ok || len(targets) != 27 {
		return
	}
	testing.expect_value(t, targets[0].depth, 2)
	first := targets[0]
	r = dispatch(&h, Key_Input{rune = first.label[0]})
	testing.expect(t, r.consumed)
	narrowed, still := hop_targets(&h)
	testing.expect(t, still && len(narrowed) == len(HOP_KEYS))
	testing.expect(t, narrowed[25].depth == 1 && narrowed[25].label[0] == 'j')
	r = dispatch(&h, Key_Input{rune = first.label[1]})
	testing.expect(t, r.consumed && r.selection_changed)
	_, still = hop_targets(&h)
	testing.expect(t, !still)
	sel, serr := selection16(&h)
	testing.expect(t, serr == .None && sel.location == u64(first.byte) && sel.length == 0)
}

@(test)
hop_without_layout_is_unavailable_and_inactive :: proc(t: ^testing.T) {
	h: Host
	testing.expect_value(t, host_init(&h), Error.None)
	defer host_destroy(&h)
	testing.expect_value(t, bind(&h, dv.Text_Source{text = "one two"}).err, Error.None)
	testing.expect_value(t, configure(&h, {width = 100, height = 50, scale = 1}), Error.None)
	testing.expect_value(t, dispatch(&h, Focus(true)).err, Error.None)
	r := dispatch(&h, Key_Input{rune = 'j', cmd = true})
	testing.expect(t, r.err == .Needs_Layout && r.needs_layout)
	_, ok := hop_targets(&h)
	testing.expect(t, !ok)
}

@(test)
initial_top_clears_on_settle_and_explicit_scroll_and_pins_at_end :: proc(t: ^testing.T) {
	h: Host
	testing.expect_value(t, host_init(&h), Error.None)
	defer host_destroy(&h)
	testing.expect_value(t, bind(&h, dv.Text_Source{text = "l1\nl2\nl3"}).err, Error.None)
	testing.expect(t, h.s.initial_top)
	testing.expect_value(t, configure(&h, {width = 100, height = 20, scale = 1}), Error.None)
	// Explicit scroll clears the policy even when clamped at zero.
	testing.expect_value(t, scroll_by(&h, 0), Error.None)
	testing.expect(t, !h.s.initial_top)
	// Rebind restores it; first settled measurement clears it.
	testing.expect_value(t, bind(&h, dv.Text_Source{text = "l1\nl2\nl3"}).err, Error.None)
	testing.expect(t, h.s.initial_top)
	stage3 := proc(t: ^testing.T, h: ^Host, height: f64) {
		ticket, err := sample(h)
		testing.expect_value(t, err, Error.None)
		stops0 := []Stop{{byte = 0, x = 0}, {byte = 2, x = 20}}
		stops1 := []Stop{{byte = 3, x = 0}, {byte = 5, x = 20}}
		stops2 := []Stop{{byte = 6, x = 0}, {byte = 8, x = 20}}
		rows := []Row{
			{y = 0, h = height, start = 0, end = 2, stops = stops0},
			{y = height, h = height, start = 3, end = 5, stops = stops1},
			{y = 2 * height, h = height, start = 6, end = 8, stops = stops2},
		}
		testing.expect_value(t, stage_rows(h, ticket, rows), Error.None)
		settle_measure(t, h, ticket, []heightmap.Text_Update{
			{line = 0, height = f32(height)}, {line = 1, height = f32(height)}, {line = 2, height = f32(height)},
		})
	}
	// Estimated rows fit entirely. Actual rows overflow after measurement.
	// The first sample must remain at the top and reuse the measured rows.
	testing.expect_value(t, configure(&h, {width = 100, height = 100, scale = 1}), Error.None)
	stage3(t, &h, 200)
	initial, ok := scroll_top(&h)
	testing.expect(t, ok && initial == 0 && !h.s.initial_top)
	testing.expect_value(t, configure(&h, {width = 100, height = 20, scale = 1}), Error.None)
	stage3(t, &h, 20)
	testing.expect(t, !h.s.initial_top)
	top, _ := scroll_top(&h)
	testing.expect_value(t, top, f32(0))
	// End pinning: scroll to the bottom (60-20), grow rows to 30pt lines;
	// the DV anchor keeps the view at the new bottom (90-20=70).
	testing.expect_value(t, scroll_to(&h, 40), Error.None)
	stage3(t, &h, 30)
	top, _ = scroll_top(&h)
	testing.expect_value(t, top, f32(70))
	// Away from the bottom, growth does not move the view.
	testing.expect_value(t, scroll_to(&h, 0), Error.None)
	stage3(t, &h, 50)
	top, _ = scroll_top(&h)
	testing.expect_value(t, top, f32(0))
}

@(test)
hop_keeps_nearest_targets_when_head_is_at_end :: proc(t: ^testing.T) {
	h: Host
	body: [2 * (HOP_MAX_TARGETS + 10)]u8
	for i in 0 ..< len(body) {
		body[i] = 'a' if i % 2 == 0 else ' '
	}
	hop_open(t, &h, string(body[:]), 100)
	defer host_destroy(&h)
	hop_stage_one_line(t, &h, len(body), 100)
	testing.expect_value(t, set_selection16(&h, {location = len(body)}, false).err, Error.None)
	testing.expect_value(t, dispatch(&h, Key_Input{rune = 'j', cmd = true}).err, Error.None)
	targets, ok := hop_targets(&h)
	testing.expect(t, ok && len(targets) == HOP_MAX_TARGETS)
	for target, i in targets {
		testing.expect_value(t, target.byte, uint(len(body) - 2 * (i + 1)))
		testing.expect_value(t, target.depth, 3)
	}
}

@(test)
hop_ranks_across_soft_wrap_in_scalar_columns :: proc(t: ^testing.T) {
	h: Host
	// The wrap splits "日本". Its second scalar is not a word start.
	body := "a 日本 b c"
	hop_open(t, &h, body, 100)
	defer host_destroy(&h)
	ticket, err := sample(&h)
	testing.expect_value(t, err, Error.None)
	first := []Stop{{byte = 0}, {byte = 5, x = 30}}
	last := []Stop{{byte = 5}, {byte = len(body), x = 50}}
	rows := []Row{{y = 0, h = 20, start = 0, end = 5, stops = first},
	              {y = 20, h = 20, start = 5, end = len(body), stops = last}}
	testing.expect_value(t, stage_rows(&h, ticket, rows), Error.None)
	settle_measure(t, &h, ticket, []heightmap.Text_Update{{line = 0, height = 40}})
	testing.expect_value(t, set_selection16(&h, {location = 5}, false).err, Error.None)
	testing.expect_value(t, dispatch(&h, Key_Input{rune = 'j', cmd = true}).err, Error.None)
	targets, ok := hop_targets(&h)
	testing.expect(t, ok && len(targets) == 3)
	if len(targets) == 3 {
		testing.expect(t, targets[0].byte == 11 && targets[1].byte == 2 && targets[2].byte == 0)
	}
}

@(test)
hop_label_keys_land_on_either_wrapped_row :: proc(t: ^testing.T) {
	// Same wrapped layout as the ranking test. The caret starts at the first
	// scalar of the second row. Expected UTF-16 locations come from the fixed
	// text "a 日本 b c": "c" is unit 7 on the second row, "日" is unit 2 and
	// "a" is unit 0 on the first row.
	body := "a 日本 b c"
	expected := [3]u64{7, 2, 0}
	keys := [3]rune{'a', 's', 'd'}
	for pick in 0 ..< 3 {
		h: Host
		hop_open(t, &h, body, 100)
		ticket, err := sample(&h)
		testing.expect_value(t, err, Error.None)
		first := []Stop{{byte = 0}, {byte = 5, x = 30}}
		last := []Stop{{byte = 5}, {byte = len(body), x = 50}}
		rows := []Row{{y = 0, h = 20, start = 0, end = 5, stops = first},
		              {y = 20, h = 20, start = 5, end = len(body), stops = last}}
		testing.expect_value(t, stage_rows(&h, ticket, rows), Error.None)
		settle_measure(t, &h, ticket, []heightmap.Text_Update{{line = 0, height = 40}})
		testing.expect_value(t, set_selection16(&h, {location = 5}, false).err, Error.None)
		testing.expect_value(t, dispatch(&h, Key_Input{rune = 'j', cmd = true}).err, Error.None)
		r := dispatch(&h, Key_Input{rune = keys[pick]})
		testing.expect(t, r.consumed && r.selection_changed && r.err == .None)
		_, still := hop_targets(&h)
		testing.expect(t, !still, "a unique label ends the hop")
		sel, serr := selection16(&h)
		testing.expect_value(t, serr, Error.None)
		testing.expect_value(t, sel.location, expected[pick])
		testing.expect_value(t, sel.length, u64(0))
		host_destroy(&h)
	}
}
