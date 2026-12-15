#+test
package rich

import "core:testing"
import document "../document"

// Round 2 regressions: canonical absence, stage_room bounds and the
// lean_oracle.rs::rich (runRich) acceptance rows.

@(test)
test_absent_options_canonicalize_to_zero :: proc(t: ^testing.T) {
	ghost_bool := Opt(bool){false, true}
	testing.expect_value(t, resolve_opt_bool(ghost_bool, ghost_bool), Opt(bool){})
	testing.expect_value(t, resolve_opt_bool(ghost_bool, Opt(bool){true, false}), Opt(bool){true, false})
	testing.expect_value(t, resolve_opt_bool(Opt(bool){true, true}, ghost_bool), Opt(bool){true, true})
	testing.expect_value(t, resolve_opt_bool({}, {}), Opt(bool){})

	ghost_span := Rich_Span {
		from      = 0,
		to        = 2,
		bold      = {false, true},
		italic    = {false, true},
		underline = {false, true},
		strike    = {false, true},
		font_size = {false, 99},
		color     = {false, {1, 2, 3, 4}},
		highlight = {false, {5, 6, 7, 8}},
	}
	clean := Rich_Span {
		from = 0,
		to   = 2,
	}
	s: Rich_Store
	store_init(&s)
	defer store_destroy(&s)
	added, aerr := add_span(&s, ghost_span, 5)
	testing.expect(t, added && aerr == .None)
	testing.expect_value(t, s.spans[0], clean)

	// store_restore canonicalizes spans, block backgrounds and video posters;
	// numeric lanes of present values stay raw; the last row per line wins.
	layouts := []Block_Entry {
		{line = 3, layout = Block_Layout{indent = 9000, background = {false, {1, 2, 3, 4}}}},
		{line = 1, layout = Block_Layout{background = {true, {9, 9, 9, 9}}}},
		{line = 3, layout = Block_Layout{indent = 7000, background = {false, {4, 3, 2, 1}}}},
	}
	items := []Rich_Element{anchor(4, 1, Video{src = "v", poster = {false, "ghost"}})}
	doc_text := "a\xef\xbf\xbcb"
	testing.expect_value(t, store_restore(&s, doc_text, []Rich_Span{ghost_span}, layouts, items), Error.None)
	testing.expect_value(t, s.spans[0], clean)
	testing.expect_value(t, len(s.blocks), 2)
	testing.expect_value(t, s.blocks[0], Block_Entry{line = 1, layout = Block_Layout{background = {true, {9, 9, 9, 9}}}})
	testing.expect_value(t, s.blocks[1], Block_Entry{line = 3, layout = Block_Layout{indent = 7000}})
	testing.expect_value(t, s.elements[0].media.(Video).poster, Opt(string){})

	// set_block and clamp_block canonicalize absent backgrounds too.
	testing.expect_value(t, set_block(&s, 5, Block_Layout{background = {false, {1, 1, 1, 1}}}), Error.None)
	testing.expect_value(t, s.blocks[len(s.blocks) - 1].layout, Block_Layout{})
	testing.expect_value(t, clamp_block(Block_Layout{background = {false, {1, 1, 1, 1}}}), Block_Layout{})
}

@(test)
test_stage_room_bounds :: proc(t: ^testing.T) {
	arr: [dynamic]Rich_Element
	defer delete(arr)
	max_elems := max(int) / size_of(Rich_Element)
	_, grown, err := stage_room(&arr, max_elems + 1, context.allocator)
	testing.expect_value(t, err, Error.Overflow)
	testing.expect(t, !grown)
	_, _, err = stage_room(&arr, -1, context.allocator)
	testing.expect_value(t, err, Error.Overflow)
	stage, g2, err2 := stage_room(&arr, 3, context.allocator)
	defer delete(stage)
	testing.expect_value(t, err2, Error.None)
	testing.expect(t, g2 && cap(stage) >= 4)
}

// Independent integer reference for mapPos with Edit{f, t, "x"}.
@(private = "file")
ref_map_pos :: proc(f, t, pos: uint, after: bool) -> uint {
	if pos < f {
		return pos
	}
	if pos > t {
		return pos - (t - f) + 1
	}
	if f < t {
		if pos == f {
			return f
		}
		if pos == t {
			return f + 1
		}
	}
	return f + 1 if after else f
}

// The 204 rows of lean_oracle.rs::rich / Main.lean runRich (seed
// 0x0123456789abcdef, first row all zero).
@(test)
test_lean_oracle_run_rich_204 :: proc(t: ^testing.T) {
	seed: u64 = 0x0123_4567_89ab_cdef
	for i in 0 ..< 204 {
		seed ~= seed << 13
		seed ~= seed >> 7
		seed ~= seed << 17
		v: [7]uint
		if i != 0 {
			v = {
				uint(seed % 15000),
				uint((seed >> 9) % 15000),
				uint((seed >> 18) % 15000),
				uint((seed >> 27) % 6000),
				uint((seed >> 36) % 6000),
				uint((seed >> 44) % 6000),
				uint((seed >> 52) % 20),
			}
		}
		m := clamp_metrics(f32(v[0]), f32(v[1]), f32(v[2]))
		l := clamp_block(Block_Layout{indent = f32(v[3]), space_before = f32(v[4]), space_after = f32(v[5]), heading_level = u8(v[6])})
		w := clamp(v[0], 1, 4000)
		h := clamp(v[1], 1, 10000)
		a := min(v[2], h)
		ok := m.width == f32(w) && m.height == f32(h) && m.ascent == f32(a)
		ok &&= l.indent == f32(min(v[3], 4000)) && l.space_before == f32(min(v[4], 4000)) && l.space_after == f32(min(v[5], 4000))
		ok &&= l.heading_level == u8(min(v[6], 6)) && l.align == .Left && l.background == Opt(Rgba){}
		testing.expectf(t, ok, "row %d metrics/layout %v %v", i, m, l)

		ef, et := min(v[0] % 5, v[1] % 5), max(v[0] % 5, v[1] % 5)
		sf, st := min(v[2] % 5, v[3] % 5), max(v[2] % 5, v[3] % 5)
		inclusive := v[6] % 2 == 1
		span := Rich_Span {
			from      = sf,
			to        = st,
			inclusive = inclusive,
		}
		out, keep, err := map_span(span, document.Edit{ef, et, "x"})
		testing.expect_value(t, err, Error.None)
		wf := ref_map_pos(ef, et, sf, true)
		wt := ref_map_pos(ef, et, st, inclusive)
		testing.expectf(t, keep == (wf < wt), "row %d keep", i)
		if keep && wf < wt {
			testing.expectf(t, out.from == wf && out.to == wt && out.inclusive == inclusive, "row %d span %v want %d %d", i, out, wf, wt)
		}
	}
}
