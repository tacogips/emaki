#+build darwin
#+test
package document_host_native

import "core:slice"
import "core:strings"
import "core:testing"
import host ".."
import mk "../../markup"
import mv "../../markup_view"
import rl "../../rich_layout"
import gt "../../../vendor/gekko/gputest"
import text "../../../vendor/gekko/text"

@(private)
position_x :: proc(row: rl.Row, offset: uint) -> (f32, bool) {
	for p in row.positions {
		if p.offset == offset && !p.secondary {return p.x, true}
	}
	return 0, false
}

GRID_SAMPLE :: "| Orbit | Altitude (km) | Period (min) |\n" +
	"| --- | ---: | ---: |\n" +
	"| Low Earth | 400 | 92.7 |\n" +
	"| Medium Earth | 20,200 | 718 |\n" +
	"| Geostationary | 35,786 | 1,436.1 |\n" +
	"| 日本語の長い文章です日本語の長い文章です | 12,345 | 123.4 |"

pipe_stage :: proc(t: ^testing.T, d: ^Djot_Stage, w, h: i32, src := string(GRID_SAMPLE)) -> bool {
	spans: [6]mk.Span
	from, n := 0, 0
	for i in 0 ..< len(src) {
		if src[i] == '\n' {
			if n + 1 >= len(spans) {return false}
			spans[n] = {from, i}
			from = i + 1
			n += 1
		}
	}
	spans[n] = {from, len(src)}
	tab: mk.Pipe_Table
	defer mk.pipe_table_destroy(&tab)
	found, e := mk.pipe_table_read(&tab, src, spans[:n + 1])
	if !testing.expect(t, found && e == .None) {return false}
	if !testing.expect_value(t, mv.init_pipe_table(&d.m, &tab, {}, context.allocator), mv.Error.None) {return false}
	if !testing.expect_value(t, host.host_init(&d.h), host.Error.None) {return false}
	if !testing.expect_value(t, host.bind(&d.h, mv.source(&d.m)).err, host.Error.None) {return false}
	if !testing.expect_value(t, gt.init(&d.f), gt.Status.Ok) {return false}
	if !testing.expect_value(t, text.painter_init(&d.tp, gt.renderer(&d.f)), text.Error.None) {return false}
	if !testing.expect_value(t, surface_init(&d.s, &d.h), Error.None) ||
	   !testing.expect_value(t, surface_set_markup(&d.s, &d.m), Error.None) ||
	   !testing.expect_value(t, surface_attach(&d.s, gt.renderer(&d.f), &d.tp), Error.None) {return false}
	djot_prepare(t, d, w, h, 1)
	return d.s.prepared
}

@(test)
sample_keeps_columns_at_652 :: proc(t: ^testing.T) {
	d, err := new(Djot_Stage)
	if !testing.expect(t, err == nil) {return}
	defer djot_close(t, d)
	if !pipe_stage(t, d, 652, 200) {return}
	for width in ([2]i32{652, 240}) {
		djot_prepare(t, d, width, 200, 1)
		edges: [3]f32
		saw_wrap := false
		for row, i in d.m.rows {
			v := rl.view(&d.s.layout.plans[row.line])
			for cell, j in d.m.cells[row.cells[0]:row.cells[1]] {
				offset := cell.from - row.from if j == 0 else cell.to - row.from
				got: f32
				ok := false
				for visual in v.rows {
					if len(v.rows) > 1 && (visual.segment.from != cell.from - row.from || visual.segment.to != cell.to - row.from) {continue}
					if x, exists := position_x(visual, offset); exists {
						got, ok = x, true
						break
					}
				}
				testing.expect(t, ok)
				if i == 0 {edges[j] = got}
				djot_near(t, got, edges[j], 1.0/64, "aligned cell edge")
			}
			saw_wrap ||= v.heights[0] > LINE_HEIGHT
		}
		if width == 240 {testing.expect(t, saw_wrap)}
		img, ok := render_surface(t, &d.f, &d.s, int(width), 200, 1)
		testing.expect(t, ok && img.w == int(width))
	}
}

@(test)
too_narrow_keeps_natural_rows :: proc(t: ^testing.T) {
	d, err := new(Djot_Stage)
	if !testing.expect(t, err == nil) {return}
	defer djot_close(t, d)
	if !pipe_stage(t, d, 40, 200) {return}
	for key, i in d.s.layout.cache_keys {
		testing.expect(t, len(key.columns) == 0)
		line, _ := host.line(&d.h, uint(i))
		body := mv.text(&d.m)
		testing.expect_value(t, rl.view(&d.s.layout.plans[i]).text, body[line.range.from:line.range.to])
	}
}

@(test)
selection_copy_and_find_follow_cells :: proc(t: ^testing.T) {
	d, err := new(Djot_Stage)
	if !testing.expect(t, err == nil) {return}
	defer djot_close(t, d)
	if !pipe_stage(t, d, 240, 80) {return}
	body := mv.text(&d.m)
	start := uint(strings.index(body, "長い文章"))
	end := uint(strings.index(body, "12,345")) + 6
	first := byte_to_units16(&d.h, start)
	last := byte_to_units16(&d.h, end)
	testing.expect_value(t, host.set_selection16(&d.h, {first, last - first}, false).err, host.Error.None)
	selected, ok := host.selected_text(&d.h)
	testing.expect(t, ok && selected == body[start:end])
	hits, result := host.search(&d.h, "文章")
	testing.expect(t, result.err == .None && hits == 2)
	if _, e := surface_prepare_published(&d.s); !testing.expect_value(t, e, Error.None) {return}
	testing.expect_value(t, host.scroll_to(&d.h, 100), host.Error.None)
	stamp, e := surface_prepare_published(&d.s)
	if !testing.expect_value(t, e, Error.None) {return}
	warm, present := host.frame(&d.h, stamp)
	if !testing.expect(t, present) {return}
	targets := slice.clone(warm.targets)
	defer delete(targets)
	d.s.warm_valid = false
	stamp, e = surface_prepare_published(&d.s)
	if !testing.expect_value(t, e, Error.None) {return}
	cold, valid := host.frame(&d.h, stamp)
	testing.expect(t, valid && slice.equal(cold.targets, targets))
	testing.expect(t, len(d.s.layout.sel_bgs[4]) > 1)
	v := rl.view(&d.s.layout.plans[4])
	for bg in d.s.layout.sel_bgs[4] {
		if bg.color != surface_ink(&d.s).selection {continue}
		inside := false
		for row, i in v.rows {
			inside ||= bg.rect.y == rl.row_top(v, i) && bg.rect.x >= row.column[0] &&
				bg.rect.x + bg.rect.w <= row.column[1] + 1.0/64
		}
		testing.expect(t, inside, "selection paint stays within a cell or separator")
	}
	scroll, _ := host.scroll_top(&d.h)
	top := d.s.layout.tops[4] - f64(scroll)
	if top + 25 < 80 && top + 25 >= 0 {
		at, visible := surface_index_at_point(&d.s, 5, top + 25)
		testing.expect(t, visible && at > int(byte_to_units16(&d.h, d.m.rows[4].from)) && at < int(last))
	}
}
