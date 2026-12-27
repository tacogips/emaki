#+test
package markup_styles_test

// External consumer of markup_view. Every expectation is written by hand from the Djot
// source, never copied from output.

import "base:runtime"
import "core:strings"
import "core:testing"
import mv "emaki:markup_view"
import "emaki:rich"

open :: proc(t: ^testing.T, src: string, loc := #caller_location) -> mv.View {
	v: mv.View
	owned := strings.clone(src)
	testing.expect_value(t, mv.init(&v, owned, {}, context.allocator), mv.Error.None, loc = loc)
	for &c in transmute([]u8)owned {c = 'Z'}
	delete(owned)
	return v
}

cells_of :: proc(v: ^mv.View, row: int) -> string {
	b := strings.builder_make(context.temp_allocator)
	for c in v.cells[v.rows[row].cells[0]:v.rows[row].cells[1]] {
		strings.write_byte(&b, '<')
		strings.write_string(&b, mv.text(v)[c.from:c.to])
		strings.write_byte(&b, '>')
	}
	return strings.to_string(b)
}

@(test)
projection_keeps_source_order :: proc(t: ^testing.T) {
	cases := [?][2]string{
		{"", ""},
		{"# H\n\na\n\nb", "H\n\na\n\nb"},
		{"- a\n- b\n\nc", "• a\n• b\n\nc"},
		{"x[^n]\n\n[^n]: 注 *b*", "x[n]\n\n[n] 注 b"},
		{"H~2~O 日^本^", "H2O 日本"},
	}
	for c in cases {
		v := open(t, c[0])
		testing.expect_value(t, mv.text(&v), c[1])
		mv.destroy(&v)
		mv.destroy(&v)
	}
}

@(test)
styles_have_exact_ranges :: proc(t: ^testing.T) {
	v := open(t, "日^本^ a~b~ {+c+} {=d=}")
	defer mv.destroy(&v)
	testing.expect_value(t, mv.text(&v), "日本 ab c d")
	if !testing.expect_value(t, len(v.shifts), 2) {return}
	testing.expect_value(t, v.shifts[0], mv.Shift{3, 6, 16, 0.35 * 16})
	testing.expect_value(t, v.shifts[1], mv.Shift{8, 9, 16, -0.15 * 16})
	spans := rich.spans(&v.store)
	if !testing.expect_value(t, len(spans), 4) {return}
	testing.expect(t, spans[0].from == 3 && spans[0].to == 6 && spans[0].font_size.value == 0.65 * 16)
	testing.expect(t, spans[2].from == 10 && spans[2].to == 11 && spans[2].underline.value)
	testing.expect(t, spans[3].from == 12 && spans[3].to == 13 && spans[3].highlight.value == mv.HIGHLIGHT)
	testing.expect_value(t, len(mv.shifts_in(&v, 0, 3)), 0)
	testing.expect_value(t, len(mv.shifts_in(&v, 3, 9)), 2)
}

@(test)
columns_come_from_the_source :: proc(t: ^testing.T) {
	Case :: struct {src, cells: string, row, skipped, aligns, columns: int}
	cases := [?]Case{
		{"| a | b |\n|---|--:|\n| c | d |", "<c><d>", 1, 0, 2, 2},
		{"> | a | b |\n> |:-:|---|\n> | c | d |", "<c><d>", 1, 0, 2, 2},
		{"| a | b | c |\n|---|---|---|\n| | | z |", "<z>", 1, 2, 3, 3},
		{"| a | b | c |\n|---|---|---|\n| x | | z |", "<x><><z>", 1, 0, 3, 3},
		{"| a | b |\n|--:|\n| c | d |", "<c><d>", 1, 0, 1, 2}, // a delimiter of another length
		{"| a |\n|--:|:-:|\n| c |", "<c>", 1, 0, 2, 1},
		{"| a || b |", "<a><><b>", 0, 0, 0, 3},
		{"| [a|b](u) |", "<[a><b](u)>", 0, 0, 0, 2}, // the pipe splits before links are read
		{"> | a | b |\n|---|--:|", "<a><b>", 0, 0, 0, 2}, // another quote depth
		{"| `a  |  b` | c |", "<a  |  b><c>", 0, 0, 0, 2},
		{"| a \\| b | c |", "<a | b><c>", 0, 0, 0, 2},
		{"| a  \\|  b | c |", "", 0, 0, 0, 0}, // ambiguous text is never split
	}
	for c in cases {
		v := open(t, c.src)
		if testing.expectf(t, len(v.rows) > c.row, "%q", c.src) {
			r := v.rows[c.row]
			testing.expectf(t, cells_of(&v, c.row) == c.cells, "%q: cells %s", c.src, cells_of(&v, c.row))
			testing.expectf(t, r.skipped == c.skipped, "%q: skipped %d", c.src, r.skipped)
			testing.expectf(t, r.aligns[1] - r.aligns[0] == c.aligns, "%q: aligns %v", c.src, r.aligns)
			testing.expectf(t, v.tables[r.table].columns == c.columns, "%q: columns %d", c.src, v.tables[r.table].columns)
		}
		mv.destroy(&v)
	}
}

@(test)
pads_fill_every_small_column :: proc(t: ^testing.T) {
	for align in mv.Align {
		for column in i64(0) ..= 70 {
			for width in i64(0) ..= column {
				b, a := mv.cell_pads(align, column, width)
				testing.expect(t, b >= 0 && a >= 0 && b + width + a == column)
				switch align {
				case .Left: testing.expect(t, b == 0)
				case .Right: testing.expect(t, a == 0)
				case .Center: testing.expect(t, a - b == 0 || a - b == 1)
				}
			}
		}
	}
}

@(test)
table_fit_is_exact_and_bounded :: proc(t: ^testing.T) {
	v := open(t, "| a | b |\n|--:|:--|\n| c | d |")
	defer mv.destroy(&v)
	columns: [2]i64
	fits: [2]mv.Row_Fit
	pads := make([dynamic]mv.Pad)
	defer delete(pads)
	// Columns 20 and 7, separator 5: exactly 32 points.
	widths := [?]f32{10, 7, 20, 3}
	testing.expect(t, mv.fit_table(&v, 0, widths[:], 5, 32, columns[:], fits[:], &pads))
	testing.expect_value(t, columns, [2]i64{20 * 64, 7 * 64})
	testing.expect(t, fits[0].lead == 10 && fits[1].lead == 0)
	testing.expect(t, !mv.fit_table(&v, 0, widths[:], 5, 31.9, columns[:], fits[:], &pads))
	testing.expect(t, !mv.fit_table(&v, 0, widths[:3], 5, 32, columns[:], fits[:], &pads))
}

Fault :: struct {backing: runtime.Allocator, left: int}
fault :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, align: int, old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
	f := (^Fault)(data)
	if mode != .Free && mode != .Free_All && mode != .Query_Features && mode != .Query_Info {
		if f.left == 0 {return nil, .Out_Of_Memory}
		f.left -= 1
	}
	return f.backing.procedure(f.backing.data, mode, size, align, old, old_size, loc)
}

@(test)
every_failed_allocation_leaves_nothing :: proc(t: ^testing.T) {
	src := "# H\n\nx^1^ {=m=}[^n]\n\n| a | b |\n|--:|---|\n| `c` | d |\n\n[^n]: 注"
	for n in 0 ..< 10000 {
		f := Fault{context.allocator, n}
		v: mv.View
		e := mv.init(&v, src, {}, {fault, &f})
		if e == .None {
			testing.expect(t, n > 10)
			f.left = -1
			mv.destroy(&v)
			return
		}
		if !testing.expectf(t, e == .Out_Of_Memory && !v.ready, "fault %d: %v", n, e) {return}
	}
	testing.expect(t, false, "never succeeded")
}

@(test)
bad_input_is_refused :: proc(t: ^testing.T) {
	v: mv.View
	testing.expect_value(t, mv.init(&v, "\xff", {}, context.allocator), mv.Error.Invalid)
	testing.expect_value(t, mv.init(&v, "a", {size = 0.5}, context.allocator), mv.Error.Invalid)
	testing.expect_value(t, mv.init(nil, "a", {}, context.allocator), mv.Error.Invalid)
	testing.expect_value(t, mv.init(&v, "a", {}, context.allocator), mv.Error.None)
	testing.expect_value(t, mv.init(&v, "b", {}, context.allocator), mv.Error.In_Use)
	testing.expect_value(t, mv.text(&v), "a")
	mv.destroy(&v)
	testing.expect(t, mv.source(&v) == nil)
}
