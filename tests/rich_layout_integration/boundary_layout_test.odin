#+build darwin
package rich_layout_integration

import "core:testing"
import NS "core:sys/darwin/Foundation"
import d "../../odin/document"
import r "../../odin/rich"
import c "../../odin/rich_commands"
import l "../../odin/rich_layout"
import t "../../odin/typography"

// Independent external integration coverage for legal caret boundaries,
// styled fragments, bidi secondary affinity, wrapping, hit testing, and cache
// invalidation across public build and cached build_commands.
@(test)
boundary_layout_public_and_cached_geometry_and_hit_tests :: proc(tt: ^testing.T) {
	NS.scoped_autoreleasepool()
	w_pub, w_cmd: l.Workspace
	p_pub, p_cmd: l.Plan
	testing.expect_value(tt, l.workspace_init(&w_pub, context.allocator), l.Error.None)
	testing.expect_value(tt, l.workspace_init(&w_cmd, context.allocator), l.Error.None)
	defer l.workspace_destroy(&w_pub)
	defer l.workspace_destroy(&w_cmd)
	defer l.plan_destroy(&p_pub)
	defer l.plan_destroy(&p_cmd)

	body := "日本語の文章\t👨‍👩‍👧‍👦 👍🏽 🇯🇵 e\u0301\n\nabc שלום مرحبا def wrapped long paragraph with styled spans"
	ed: c.Rich_Commands
	testing.expect_value(tt, c.init(&ed, body), c.Error.None)
	defer c.destroy(&ed)

	spans := []r.Rich_Span{
		{from = 0, to = 18, bold = {true, true}},
		{from = 19, to = 40, italic = {true, true}, font_size = {true, 20}},
	}
	base := l.Options{
		inputs = l.Inputs{viewport = l.IRect{0, 0, 320, 600}, wrap = true, wrap_width = 160},
		font = t.Text_Style_Spec{size = 16, weight = 400, line_height = 22, tracking = 0.5},
		foreground = l.Color{0, 0, 0, 1},
	}

	for width in ([?]i32{160, 96, 160, 420}) {
		opts := base
		opts.inputs.wrap_width = width
		content_pub := l.Content{
			text = body,
			spans = spans,
			selection = d.Selection{anchor = 3, head = 28},
			marked = l.Opt_Range{true, l.R{0, 9}},
		}
		testing.expect_value(tt, l.build(&p_pub, &w_pub, content_pub, opts), l.Error.None)
		testing.expect_value(tt, l.build_commands(&p_cmd, &w_cmd, &ed, opts), l.Error.None)

		vp := l.view(&p_pub)
		testing.expect(tt, len(vp.rows) >= 4)
		testing.expect(tt, len(vp.faces) > 0)

		saw_rtl := false
		saw_secondary := false
		saw_wrap := false
		saw_selection := false
		saw_marked := false

		for row, ridx in vp.rows {
			if row.visual.wrap_index > 0 {
				saw_wrap = true
			}
			if len(row.selection) > 0 {
				saw_selection = true
			}
			if len(row.marked) > 0 {
				saw_marked = true
			}
			for piece in row.pieces {
				if piece.rtl {
					saw_rtl = true
				}
			}
			mid_y := row.y + row.height / 2
			for pos, pidx in row.positions {
				if pos.secondary {
					saw_secondary = true
				}
				// Every legal offset must lie on a UTF-8 scalar boundary.
				testing.expect(tt, pos.offset <= uint(len(body)))
				if pos.offset < uint(len(body)) {
					testing.expect(tt, (body[pos.offset] & 0xC0) != 0x80)
				}
				if hit, ok := l.hit_test(&p_pub, vp.inputs, l.Point{pos.x, mid_y}); ok {
					testing.expect_value(tt, hit.row, uint(ridx))
					testing.expect_value(tt, hit.position.x, pos.x)
				} else {
					// Point outside viewport x bounds only.
					testing.expect(tt, pos.x < f32(vp.inputs.viewport.x) || pos.x >= f32(vp.inputs.viewport.x + vp.inputs.viewport.w))
				}
				if pidx + 1 < len(row.positions) {
					mid_x := (pos.x + row.positions[pidx + 1].x) * 0.5
					if mid_x >= f32(vp.inputs.viewport.x) && mid_x < f32(vp.inputs.viewport.x + vp.inputs.viewport.w) {
						hit, ok := l.hit_test(&p_pub, vp.inputs, l.Point{mid_x, mid_y})
						testing.expect(tt, ok)
						testing.expect_value(tt, hit.row, uint(ridx))
					}
				}
			}
		}

		// Outside rows rejected.
		_, hit_neg := l.hit_test(&p_pub, vp.inputs, l.Point{-1, 1})
		_, hit_far := l.hit_test(&p_pub, vp.inputs, l.Point{5, 599})
		testing.expect(tt, !hit_neg)
		testing.expect(tt, !hit_far)

		// IME window bounds and character index queries match positions.
		origin := l.Point{12, 34}
		ime_rect, ime_ok := l.ime_bounds_window(&p_pub, vp.inputs, c.UTF16_Range{from = 0, to = 3}, origin)
		testing.expect(tt, ime_ok)
		testing.expect(tt, ime_rect.h > 0)
		_, ime_rev := l.ime_bounds_window(&p_pub, vp.inputs, c.UTF16_Range{from = 3, to = 0}, origin)
		testing.expect(tt, !ime_rev)
		if len(vp.rows) > 0 && len(vp.rows[0].positions) > 0 {
			first_pos := vp.rows[0].positions[0]
			first_mid_y := vp.rows[0].y + vp.rows[0].height * 0.5
			got_u16, got_ok := l.character_index_window(&p_pub, vp.inputs, l.Point{first_pos.x + origin.x, first_mid_y + origin.y}, origin)
			testing.expect(tt, got_ok)
			testing.expect_value(tt, got_u16, first_pos.units)
		}

		testing.expect(tt, saw_rtl)
		testing.expect(tt, saw_secondary)
		testing.expect(tt, saw_selection)
		testing.expect(tt, saw_marked)
		if width <= 160 {
			testing.expect(tt, saw_wrap)
		}
	}

	// Cache clear + style change round-trip.
	testing.expect_value(tt, l.workspace_cache_clear(&w_cmd), l.Error.None)
	changed := base
	changed.font.size = 20
	testing.expect_value(tt, l.build_commands(&p_cmd, &w_cmd, &ed, changed), l.Error.None)
	testing.expect(tt, len(l.view(&p_cmd).rows) > 0)
}
