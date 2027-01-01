#+test
package pipe_tables_test

import "base:runtime"
import "core:mem"
import "core:strings"
import "core:testing"
import mk "../../odin/markup"

SAMPLE :: "| Orbit | Altitude (km) | Period (min) |\n" +
	"| --- | ---: | ---: |\n" +
	"| Low Earth | 400 | 92.7 |\n" +
	"| Medium Earth | 20,200 | 718 |\n" +
	"| Geostationary | 35,786 | 1,436.1 |"

line_spans :: proc(src: string, out: []mk.Span) -> []mk.Span {
	from, n := 0, 0
	for i in 0 ..< len(src) {
		if src[i] != '\n' {continue}
		out[n] = {from, i + 1}
		n += 1
		from = i + 1
	}
	if from < len(src) {
		out[n] = {from, len(src)}
		n += 1
	}
	return out[:n]
}

read :: proc(t: ^testing.T, tbl: ^mk.Pipe_Table, src: string) -> bool {
	spans: [16]mk.Span
	found, err := mk.pipe_table_read(tbl, src, line_spans(src, spans[:]))
	return testing.expect(t, found && err == .None)
}

cell_text :: proc(tbl: ^mk.Pipe_Table, i: int) -> string {
	at := tbl.cells[i].text
	return tbl.text[at.lo:at.hi]
}

@(test)
sample_is_a_table :: proc(t: ^testing.T) {
	tbl: mk.Pipe_Table
	defer mk.pipe_table_destroy(&tbl)
	if !read(t, &tbl, SAMPLE) {return}
	src := string(SAMPLE)
	testing.expect(t, tbl.columns == 3 && tbl.lines == 5 && len(tbl.rows) == 4)
	want := [3]string{"Geostationary", "35,786", "1,436.1"}
	for text, i in want {testing.expect_value(t, cell_text(&tbl, 9 + i), text)}
	for cell, i in tbl.cells {
		testing.expect_value(t, src[cell.at.lo:cell.at.hi], cell_text(&tbl, i))
	}
	testing.expect(t, !strings.contains(tbl.text, "|") && !strings.contains(tbl.text, "---"))
}

@(test)
each_alignment :: proc(t: ^testing.T) {
	tbl: mk.Pipe_Table
	defer mk.pipe_table_destroy(&tbl)
	if !read(t, &tbl, "one | two | three | four\n---|:--|--:|:-:") {return}
	for want, i in ([4]mk.Column_Align{.None, .Left, .Right, .Center}) {
		testing.expect_value(t, tbl.aligns[i], want)
	}
}

@(test)
escaped_pipes :: proc(t: ^testing.T) {
	src := "x|y\n-|-\na\\|b | `x \\| y`\n`x | y`\na\\\\|b"
	tbl: mk.Pipe_Table
	defer mk.pipe_table_destroy(&tbl)
	if !read(t, &tbl, src) {return}
	got := tbl.cells[2]
	testing.expect_value(t, src[got.at.lo:got.at.hi], "a\\|b")
	testing.expect_value(t, got.runs[1] - got.runs[0], 2)
	for want, i in ([6]string{"a|b", "`x | y`", "`x", "y`", "a\\\\", "b"}) {
		testing.expect_value(t, cell_text(&tbl, i + 2), want)
	}
	b, ok := mk.pipe_source_at(&tbl, 2, got.text.lo + 2)
	testing.expect(t, ok && b == got.at.lo + 3)
}

@(test)
uneven_rows :: proc(t: ^testing.T) {
	for src in ([2]string{"|a|b|c|\n|-|-|-|\n| 1 |\n|1|2|3|4|", "a|b|c\n-|-|-\n1\n1|2|3|4"}) {
		tbl: mk.Pipe_Table
		defer mk.pipe_table_destroy(&tbl)
		if !read(t, &tbl, src) {return}
		for want, i in ([6]string{"1", "", "", "1", "2", "3"}) {
			testing.expect_value(t, cell_text(&tbl, i + 3), want)
		}
	}
}

@(test)
not_a_table :: proc(t: ^testing.T) {
	for src in ([4]string{"a|b\nx|y", "a|b\n-|-|-", "text\n---", "a|b\n|--|x|"}) {
		spans: [4]mk.Span
		tbl: mk.Pipe_Table
		found, err := mk.pipe_table_read(&tbl, src, line_spans(src, spans[:]), allocator = mem.nil_allocator())
		testing.expect(t, !found && err == .None && tbl.allocator.procedure == nil)
	}
}

@(test)
ends_and_line_breaks :: proc(t: ^testing.T) {
	for src in ([3]string{"a|b\r\n-|-\r\n1|2\r\n", "a|b\n-|-\n1|2\n", "a|b\n-|-\n1|2"}) {
		tbl: mk.Pipe_Table
		defer mk.pipe_table_destroy(&tbl)
		if !read(t, &tbl, src) {return}
		testing.expect(t, tbl.lines == 3 && cell_text(&tbl, 3) == "2")
	}
	for tail in ([14]string{"", "   \t", " >", "   # h", "######", "```txt", "~~~", "- item", "+ item", "* item", "123456789) item", "_ _ _", "    text", "\ttext"}) {
		src := strings.concatenate({"a|b\n-|-\nx|y\n", tail, "\n3|4"})
		defer delete(src)
		tbl: mk.Pipe_Table
		defer mk.pipe_table_destroy(&tbl)
		if !read(t, &tbl, src) {return}
		testing.expect_value(t, tbl.lines, 3)
	}
}

@(test)
japanese_cells :: proc(t: ^testing.T) {
	src := "| 軌道 | 高度 |\n|---|---:|\n|静止軌道|35,786|"
	tbl: mk.Pipe_Table
	defer mk.pipe_table_destroy(&tbl)
	if !read(t, &tbl, src) {return}
	testing.expect_value(t, cell_text(&tbl, 2), "静止軌道")
	for cell, i in tbl.cells {
		testing.expect_value(t, src[cell.at.lo:cell.at.hi], cell_text(&tbl, i))
	}
}

Fail :: struct {
	target, calls: int,
	parent: runtime.Allocator,
}

fail_alloc :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int,
	old: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
	// lifetime: the test owns the state and parent until the attempted owner is destroyed.
	f := (^Fail)(data)
	if mode == .Alloc || mode == .Alloc_Non_Zeroed || mode == .Resize || mode == .Resize_Non_Zeroed {
		f.calls += 1
		if f.calls == f.target {return nil, .Out_Of_Memory}
	}
	return f.parent.procedure(f.parent.data, mode, size, alignment, old, old_size, loc)
}

@(test)
limits_and_failures :: proc(t: ^testing.T) {
	src := "a|b\n-|-\nx|y"
	spans: [4]mk.Span
	lines := line_spans(src, spans[:])
	tbl: mk.Pipe_Table
	defer mk.pipe_table_destroy(&tbl)
	limits := mk.Pipe_Limits{len(src), 2, 4, 4}
	found, err := mk.pipe_table_read(&tbl, src, lines, limits)
	testing.expect(t, found && err == .None)
	mk.pipe_table_destroy(&tbl)
	for i in 0 ..< 4 {
		small := limits
		switch i {
		case 0: small.source_bytes -= 1
		case 1: small.columns -= 1
		case 2: small.cells -= 1
		case 3: small.runs -= 1
		}
		found, err = mk.pipe_table_read(&tbl, src, lines, small)
		testing.expect(t, !found && err == (.Source_Limit if i == 0 else .Output_Limit))
	}
	for n in 1 ..= 6 {
		f := Fail{n, 0, context.allocator}
		found, err = mk.pipe_table_read(&tbl, src, lines, allocator = {fail_alloc, &f})
		if found {mk.pipe_table_destroy(&tbl)}
		testing.expect(t, (found && n > f.calls) || (!found && err == .Out_Of_Memory && tbl.allocator.procedure == nil))
	}
	lines[1].lo = 0
	_, err = mk.pipe_table_read(&tbl, src, lines)
	testing.expect_value(t, err, mk.Error.Bad_Index)
}

@(test)
cell_product_is_checked_before_allocating :: proc(t: ^testing.T) {
	body, err := strings.builder_make()
	if !testing.expect(t, err == nil) {return}
	defer strings.builder_destroy(&body)
	for _ in 0 ..< 256 {strings.write_string(&body, "|a")}
	strings.write_string(&body, "|\n")
	for _ in 0 ..< 256 {strings.write_string(&body, "|-")}
	strings.write_string(&body, "|\n")
	for _ in 0 ..< 3000 {strings.write_string(&body, "a\n")}
	spans: [3002]mk.Span
	src := strings.to_string(body)
	tbl: mk.Pipe_Table
	f := Fail{1, 0, context.allocator}
	found, e := mk.pipe_table_read(&tbl, src, line_spans(src, spans[:]), allocator = {fail_alloc, &f})
	testing.expect(t, !found && e == .Output_Limit && f.calls == 0 && tbl.allocator.procedure == nil)
}
