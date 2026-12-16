#+test
#+build darwin
package terminal_view

import "core:testing"
import "core:fmt"
import "core:strings"
import "../../hop"
import "../../document"
import term ".."

@(test)
hop_disjoint_sweep :: proc(t: ^testing.T) {
	_ = fmt.printfln
	// Compare the three-bucket lookup with exhaustive intersection for
	// reverse runs, same-row duplicates and partial vertical overlap.
	for width in ([3]int{11,22,33}) {
		buckets: [64][2]int
		boxes: [1024][2]int
		count := 0
		for i in 0 ..< len(boxes) {
			p := [2]int{(997 - i * 13 % 997) % 500, i / 29 * 9}
			want := true
			for b in boxes[:count] {
				if abs(b.x-p.x) < width && abs(b.y-p.y) < 17 {
					want = false
					break
				}
			}
			got := hop_claim(buckets[:], p, width, 17)
			when #config(HOP_CELL_VECTORS, false) {
				fmt.printfln("cell %d %d %d %d %d", width, i, p.x, p.y, int(got))
			}
			if !testing.expect_value(t, got, want) {
				return
			}
			if want {
				boxes[count] = p
				count += 1
			}
		}
	}
}

@(test)
hop_full_cells_only :: proc(t: ^testing.T) {
	v := View{scale = {2,2}, row_h = 10, end = 2, hop_cells = {w = 20, h = 20}}
	c := Content{12,46,30,20}
	for n in 1 ..= 3 {
		right := f32(30 - 10*n)
		p, ok := hop_place(&v, c, 1, right, n)
		testing.expect(t, ok && p.x + n*20 == 84 && p.y == 112)
		_, clipped := hop_place(&v, c, 1, right+0.25, n)
		testing.expect(t, !clipped)
	}
	_, two := hop_place(&v, c, 0, 20, 2)
	testing.expect(t, !two)
	v.scroll_y = 0.5
	_, top := hop_place(&v, c, 0, 0, 1)
	testing.expect(t, !top)
	v.scroll_y = 0
	c.h -= 0.5
	_, bottom := hop_place(&v, c, 1, 0, 1)
	testing.expect(t, !bottom)
}

@(test)
hop_dense_digits :: proc(t: ^testing.T) {
	sb := strings.builder_make(context.temp_allocator)
	for _ in 0 ..< 90 {
		strings.write_string(&sb, "one   two   three   four   five   six   seven   eight   nine   ten   red   pink   blue   teal   mint   dye\n")
	}
	g: Rig
	if !rig_open(t, &g, transcript = strings.to_string(sb)) {return}
	defer rig_close(t, &g)
	term.session_key(&g.s, "escape", false)
	v := &g.v
	if _, ok := render(t, &g, 920, 1920, 1); !ok {return}
	if !testing.expect_value(t, view_hop_start(v, .Word), Hop_Outcome.Started) {return}
	n := view_hop_count(v)
	if !testing.expectf(t, n > 676, "only %d targets", n) {return}
	saved, _ := hop.session_target(&v.hop, 0)
	for remaining := 3; remaining > 0; remaining -= 1 {
		if _, ok := render(t, &g, 920, 1920, 1); !ok {return}
		suffix := hop.session_suffix(&v.hop, 0)
		if !testing.expect_value(t, len(suffix), remaining) {return}
		num := 0
		for key, l in v.labels {
			if len(key) < 2 || key[len(key)-1] != u8(Label_Slot.Hop)+'0' {continue}
			testing.expect_value(t, len(key), 3)
			for d in v.draws {
				if d.sprite == &l.sprite {
					num += 1
				}
			}
		}
		testing.expect_value(t, num, int(view_hop_count(v))*remaining)
		want := Hop_Outcome.Jumped if remaining == 1 else Hop_Outcome.Narrowed
		if !testing.expect_value(t, view_hop_feed(v, suffix[0]), want) {return}
	}
	testing.expect_value(t, term.session_selection(&g.s).head, saved.byte)
}

@(test)
hop_refuse_broken_sprite :: proc(t: ^testing.T) {
	g: Rig
	if !rig_open(t, &g) {return}
	defer rig_close(t, &g)
	term.session_key(&g.s, "escape", false)
	v := &g.v
	if _, ok := render(t, &g, LW, LH, 2); !ok {return}
	if !testing.expect_value(t, view_hop_start(v, .Word), Hop_Outcome.Started) {return}
	before := term.session_selection(&g.s)
	l := view_label(v, "a", .Hop)
	if !testing.expect(t, l != nil) {return}
	l.sprite.left += 1
	// Preflight must fail before the encoder even sees these null handles.
	testing.expect(t, !view_encode(v, nil, nil, LW, LH))
	l.sprite.left -= 1
	testing.expect(t, v.hop_rejected && len(v.draws) == 0 && len(v.quads) == 0)
	testing.expect_value(t, view_hop_feed(v,'a'), Hop_Outcome.Refused)
	testing.expect_value(t, term.session_owner(&g.s), term.Owner.Ordinary)
	testing.expect_value(t, term.session_selection(&g.s), before)
	_, clean := render(t, &g, LW, LH, 2)
	testing.expect(t, clean && !v.hop_rejected)
}

@(test)
hop_exact_depth_boundaries :: proc(t: ^testing.T) {
	g: Rig
	if !rig_open(t, &g, 690, "seed\n") {return}
	defer rig_close(t, &g)
	term.session_key(&g.s, "escape", false)
	v := &g.v
	v.row_h = 20
	view_sync(v)
	for n in ([4]int{26,27,676,677}) {
		h := int(HEADER_H + 2*PAD) + n*20
		if !testing.expect(t, view_resize(v, {width = 300, height = f64(h), pixel_w = 300, pixel_h = h, scale = 1})) {return}
		v.scroll_y = 0
		if !testing.expect_value(t, view_hop_start(v, .Line), Hop_Outcome.Started) {return}
		testing.expect_value(t, int(view_hop_count(v)), n)
		want := 1 if n == 26 else (3 if n == 677 else 2)
		testing.expect_value(t, len(hop.session_suffix(&v.hop, 0)), want)
		view_hop_cancel(v)
	}
}

@(test)
hop_second_digit_upload_refused :: proc(t: ^testing.T) {
	g: Rig
	if !rig_open(t, &g, transcript = "a b c\nVim + Hop\n") {return}
	defer rig_close(t, &g)
	term.session_key(&g.s, "escape", false)
	v := &g.v
	v.row_h = 20
	if _, ok := render(t, &g, LW, LH, 1); !ok {return}
	// Restrict the Line scan to two full rows and keep the head below.
	if !testing.expect(t, view_resize(v, {width = LW, height = 98, pixel_w = LW, pixel_h = 98, scale = 1})) {return}
	v.scroll_y = 0
	first := view_label(v, "a", .Hop)
	if !testing.expect(t, first != nil && first.sprite.texture != nil) {return}
	before := term.session_selection(&g.s)
	// The first key hits a real resident texture. The next distinct key
	// must go through text.upload, which rejects an unready painter.
	v.painter.ready = false
	out := view_hop_start(v, .Line)
	v.painter.ready = true
	testing.expect_value(t, out, Hop_Outcome.Error)
	testing.expect_value(t, term.session_owner(&g.s), term.Owner.Ordinary)
	testing.expect_value(t, term.session_selection(&g.s), before)
	testing.expect_value(t, view_hop_count(v), uint(0))
	if !testing.expect_value(t, view_hop_start(v, .Line), Hop_Outcome.Started) {return}
	testing.expect_value(t, view_hop_count(v), uint(2))
	view_hop_cancel(v)
	txt := term.session_text(&g.s)
	a, b := strings.index(txt, "a b c"), strings.last_index(txt, "Vim + Hop")
	if !testing.expect(t, a >= 0 && b >= 0) {return}
	row := document.document_line_at_offset(term.session_document(&g.s), uint(a))
	v.scroll_y = f64(row) * v.row_h
	if !testing.expect_value(t, view_hop_start(v, .Word), Hop_Outcome.Started) {return}
	testing.expect_value(t, view_hop_count(v), uint(5))
	found: [5]bool
	for i in 0 ..< view_hop_count(v) {
		target, _ := hop.session_target(&v.hop, i)
		expected := [5]int{a, a+2, a+4, b, b+6}
		for off, j in expected {
			if int(target.byte) == off {
				found[j] = true
			}
		}
	}
	testing.expect_value(t, found, [5]bool{true,true,true,true,true})
}

@(test)
hop_failed_rewarm_discards_choices :: proc(t: ^testing.T) {
	g: Rig
	if !rig_open(t, &g) {return}
	defer rig_close(t, &g)
	term.session_key(&g.s, "escape", false)
	v := &g.v
	if _, ok := render(t, &g, LW, LH, 1); !ok {return}
	if !testing.expect_value(t, view_hop_start(v, .Word), Hop_Outcome.Started) {return}
	for i in 0 ..< MAX_LABELS {
		if len(v.labels) >= MAX_LABELS {break}
		if !testing.expect(t, view_label(v, itoa(uint(i)), .Muted) != nil) {return}
	}
	// Fill the only retirement slot with the first digit. Trimming must
	// keep every other live image pinned while dropping the missing key.
	v.retire_cap = 1
	a := view_label(v, "a", .Hop)
	if !testing.expect(t, a != nil && retire_sprite(v, &a.sprite)) {return}
	before := v.stats
	v.painter.ready = false
	ok := view_encode(v, nil, nil, LW, LH)
	v.painter.ready = true
	testing.expect(t, !ok && v.hop_rejected && !v.hop_active)
	testing.expect(t, v.stats.retire_refused > before.retire_refused)
	testing.expect_value(t, v.stats.frames_encoded, before.frames_encoded)
	testing.expect(t, len(v.draws) == 0 && len(v.quads) == 0)
	testing.expect_value(t, term.session_owner(&g.s), term.Owner.Ordinary)
	v.retire_cap = 0
	img, clean := render(t, &g, LW, LH, 1)
	if clean {
		c, _ := view_content(v)
		testing.expect_value(t, count(img, box_of(c.x,c.y,c.w,c.h,1), yellow), 0)
	}
}
