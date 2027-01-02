#+build darwin
#+test
package document_host_native

import "core:testing"
import "core:strings"
import mv "../../markup_view"
import rl "../../rich_layout"

ORBIT_TABLE :: "| Orbit | Altitude (km) | Period (min) |\n" +
	"| --- | ---: | ---: |\n" +
	"| Low Earth orbit | 400 | 92.6 |\n" +
	"| Sun-synchronous | 800 | 100.9 |\n" +
	"| Geostationary | 35,786 | 1,436.1 |"

// lifetime: the stage owns the plan and projected cells throughout this check.
expect_cell_lines :: proc(t: ^testing.T, d: ^Djot_Stage, row: mv.Row, column: int, expected: []string) {
	c := d.m.cells[row.cells[0] + column]
	v := rl.view(&d.s.layout.plans[row.line])
	i := 0
	for line in v.rows {
		from, to := row.from + line.visual.bytes.from, row.from + line.visual.bytes.to
		if from < c.from || to > c.to || from == to {continue}
		if !testing.expectf(t, i < len(expected), "extra line %q", v.text[from-row.from:to-row.from]) {return}
		testing.expect_value(t, v.text[from-row.from:to-row.from], expected[i])
		i += 1
	}
	testing.expect_value(t, i, len(expected))
}

expect_orbit_table :: proc(t: ^testing.T, d: ^Djot_Stage, side_width: f32) {
	if !testing.expect_value(t, len(d.m.rows), 4) {return}
	for row, i in d.m.rows {
		switch i {
		case 0: expect_cell_lines(t, d, row, 0, {"Orbit"})
		case 1: expect_cell_lines(t, d, row, 0, {"Low Earth ", "orbit"})
		case 2: expect_cell_lines(t, d, row, 0, {"Sun-", "synchronous"})
		case 3: expect_cell_lines(t, d, row, 0, {"Geostationary"})
		}
		boxes := d.s.layout.cache_keys[row.line].columns
		if !testing.expect_value(t, len(boxes), 5) {continue}
		v := rl.view(&d.s.layout.plans[row.line])
		for width, j in ([3]f32{99.6, side_width, side_width}) {
			box := boxes[2*j]
			djot_near(t, box.width, width, 0.1, "orbit column")
			if i == 0 || j == 0 {continue}
			seen := false
			for line in v.rows {
				if line.visual.bytes.from != box.bytes.from || line.visual.bytes.to != box.bytes.to {continue}
				x, ok := position_x(line, box.bytes.to)
				if testing.expect(t, ok) {djot_near(t, x, box.x + box.width, 0.1, "number right edge")}
				seen = true
			}
			testing.expect(t, seen)
		}
	}
	expect_cell_lines(t, d, d.m.rows[0], 1, {"Altitude ", "(km)"})
	expect_cell_lines(t, d, d.m.rows[0], 2, {"Period ", "(min)"})
}

@(test)
narrow_split_keeps_words :: proc(t: ^testing.T) {
	d, err := new(Djot_Stage)
	if !testing.expect(t, err == nil) {return}
	defer djot_close(t, d)
	if !pipe_stage(t, d, 289, 200, ORBIT_TABLE) {return}
	expect_orbit_table(t, d, 76.9)
	djot_prepare(t, d, 289, 200, 2)
	img, ok := render_surface(t, &d.f, &d.s, 289, 200, 2)
	if testing.expect(t, ok && img.w == 578 && img.h == 400) {
		ink := djot_ink(img, 2, 0, 100, 100, 140)
		testing.expect(t, ink[1] > ink[0] && ink[3] > ink[2], "bottom orbit cell was painted")
	}
}

@(test)
narrow_djot_table_keeps_words :: proc(t: ^testing.T) {
	d := djot_open(t, ORBIT_TABLE, 289, 200)
	defer djot_close(t, d)
	// Djot keeps its 21.94 pt visible separators, so the same cap rule has
	// less usable width than in Markdown, which has four-space separators.
	expect_orbit_table(t, d, 72.75)
}

@(test)
around_the_sum_of_minimums :: proc(t: ^testing.T) {
	d, err := new(Djot_Stage)
	if !testing.expect(t, err == nil) {return}
	defer djot_close(t, d)
	if !pipe_stage(t, d, 252, 200, ORBIT_TABLE) {return}
	for width in ([2]i32{252, 245}) {
		djot_prepare(t, d, width, 200, 1)
		expect_cell_lines(t, d, d.m.rows[1], 0, {"Low Earth ", "orbit"})
		expect_cell_lines(t, d, d.m.rows[2], 0, {"Sun-", "synchronous"})
		expect_cell_lines(t, d, d.m.rows[0], 1, {"Altitude ", "(km)"})
		expect_cell_lines(t, d, d.m.rows[0], 2, {"Period ", "(min)"})
		for numbers, i in ([3][2]string{{"400", "92.6"}, {"800", "100.9"}, {"35,786", "1,436.1"}}) {
			values := numbers
			expect_cell_lines(t, d, d.m.rows[i + 1], 1, values[:1])
			expect_cell_lines(t, d, d.m.rows[i + 1], 2, values[1:])
		}
		if width == 252 {
			expect_cell_lines(t, d, d.m.rows[3], 0, {"Geostationary"})
		} else {
			expect_cell_lines(t, d, d.m.rows[3], 0, {"Geostation", "ary"})
		}
	}
}

@(test)
resize_has_no_jump :: proc(t: ^testing.T) {
	d, err := new(Djot_Stage)
	if !testing.expect(t, err == nil) {return}
	defer djot_close(t, d)
	if !pipe_stage(t, d, 350, 200, ORBIT_TABLE) {return}
	measured := u64(len(d.m.rows))
	testing.expect_value(t, d.s.rows_measured, measured)
	words: [4][3]f32
	for row, i in d.m.rows {
		key := d.s.layout.cache_keys[row.line]
		if !testing.expect(t, key.measured && len(key.words) == 3) {return}
		copy(words[i][:], key.words[:])
	}
	widths: [201][3]f32
	for pass in 0 ..= 1 {
		for step in 0 ..= 200 {
			index := step if pass == 0 else 200 - step
			djot_prepare(t, d, 350 - i32(index), 200, 1)
			if !testing.expect_value(t, d.s.rows_measured, measured) {return}
			for row, i in d.m.rows {
				key := d.s.layout.cache_keys[row.line]
				if !testing.expect(t, key.measured && len(key.words) == 3) {return}
				for word, c in key.words {testing.expect_value(t, word, words[i][c])}
			}
			got: [3]f32
			key := d.s.layout.cache_keys[d.m.rows[0].line]
			if len(key.columns) == 5 {
				for &width, i in got {width = key.columns[2*i].width}
			} else {
				// At a natural fit the published plan has padding instead of boxes.
				for row in d.m.rows {
					for width, i in d.s.layout.cache_keys[row.line].widths {
						got[i] = max(got[i], f32(mv.units(width)) / mv.UNIT)
					}
				}
			}
			if pass == 0 {
				if index > 0 {
					for w, i in got {if !testing.expectf(t, w <= widths[index-1][i], "column %d grew at pane %d: %v", i, 350-index, got) {return}}
				}
				widths[index] = got
			} else {
				testing.expect_value(t, got, widths[index])
			}
		}
	}
	testing.expect_value(t, surface_set_markup(&d.s, &d.m), Error.None)
	djot_prepare(t, d, 350, 200, 1)
	testing.expect_value(t, d.s.rows_measured, 2 * measured)
}

@(test)
one_long_word_and_many_columns :: proc(t: ^testing.T) {
	long :: "mmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmmm"
	d := djot_open(t, "| id | " + long + " | 35,786 |\n| --- | --- | ---: |", 260, 200)
	defer djot_close(t, d)
	if !testing.expect_value(t, len(d.m.rows), 1) {return}
	row := d.m.rows[0]
	expect_cell_lines(t, d, row, 0, {"id"})
	expect_cell_lines(t, d, row, 2, {"35,786"})
	cell := d.m.cells[row.cells[0] + 1]
	at := cell.from
	for line in rl.view(&d.s.layout.plans[row.line]).rows {
		from, to := line.visual.bytes.from + row.from, line.visual.bytes.to + row.from
		if from < cell.from || to > cell.to {continue}
		testing.expect(t, at == from && to - from >= 3)
		at = to
	}
	testing.expect_value(t, at, cell.to)

	many := djot_open(t,
		"| alpha | alpha | alpha | alpha | alpha | alpha | alpha | alpha | alpha | alpha | alpha | alpha |\n" +
		"| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |", 600, 200)
	defer djot_close(t, many)
	if !testing.expect_value(t, len(many.m.rows), 1) {return}
	r := many.m.rows[0]
	covered: [12]uint
	for visual in rl.view(&many.s.layout.plans[r.line]).rows {
		from, to := r.from + visual.visual.bytes.from, r.from + visual.visual.bytes.to
		for c, i in many.m.cells[r.cells[0]:r.cells[1]] {
			if min(to, c.to) > max(from, c.from) {covered[i] += min(to, c.to) - max(from, c.from)}
		}
	}
	testing.expect_value(t, covered, [12]uint{5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5, 5})
	key := many.s.layout.cache_keys[r.line]
	minimum := mv.units(key.gap) * 11
	for word in key.words {minimum += mv.units(word) + 1}
	if minimum <= mv.units(600) {
		for i in 0 ..< 12 {expect_cell_lines(t, many, r, i, {"alpha"})}
	}
}

@(test)
mixed_japanese_table :: proc(t: ^testing.T) {
	d := djot_open(t, "| 軌道 | 説明 |\n| --- | --- |\n| 静止軌道（GEO） | ここに長い日本語の文章とGeostationaryがあります。 |", 200, 200)
	defer djot_close(t, d)
	if !testing.expect_value(t, len(d.m.rows), 2) {return}
	row := d.m.rows[1]
	v := rl.view(&d.s.layout.plans[row.line])
	whole := false
	for line in v.rows {
		whole ||= strings.contains(v.text[line.visual.bytes.from:line.visual.bytes.to], "Geostationary")
	}
	key := d.s.layout.cache_keys[row.line]
	testing.expectf(t, whole, "Japanese row %q, columns %v, words %v", v.text, key.columns, key.words)
	if !whole {
		for line in v.rows {
			testing.expectf(t, false, "visual line %q", v.text[line.visual.bytes.from:line.visual.bytes.to])
		}
	}
}
