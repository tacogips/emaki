#+build darwin
package main

// Compares the rows printed by the executable Lean reference (odin/pdf_embed/proofs) with the
// public Odin procedures. Usage: vectors ROWS_FILE. The file holds one row per line, see
// proofs/Vectors.lean.fragment for the grammar. Nothing here knows an expected value: every
// result comes from the Lean row and is checked against pe.crop_axis, pe.crop_point,
// pe.crop_valid, rd.drag_rect_polygon and pcat.document with pcat.absolute_page.
//
// Exit status 1 on any mismatch, malformed row, missing end row or row count difference.
// Success prints one line: pdf_embed vectors: ok rows=N axis=.. point=.. drag=.. abs=.. valid=..

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strconv"
import "core:strings"
import page "emaki:page"
import pcat "emaki:page_catalog"
import pe "emaki:pdf_embed"
import rd "emaki:pdf_reader"

ARROW :: "=>"
END_ROW :: "end"
NONE_TEXT :: "none"

// Fixed field counts per row kind: arguments after the label, results after the arrow.
AXIS_ARGS :: 3
AXIS_RESULTS :: 1
POINT_ARGS :: 6
POINT_RESULTS :: 2
DRAG_ARGS :: 4
DRAG_RESULTS :: 8
ABS_ARGS :: 4
ABS_RESULTS :: 1
VALID_ARGS :: 4
VALID_RESULTS :: 1

Counts :: struct {
	axis, point, drag, abs, valid: int,
}

Outcome :: enum {
	Match,
	Mismatch,
	Malformed,
}

// parse_all reads decimal u64 fields into out. The field count must match exactly.
parse_all :: proc(fields: []string, out: []u64) -> bool {
	if len(fields) != len(out) {
		return false
	}
	for f, i in fields {
		v, ok := strconv.parse_u64_of_base(f, 10)
		if !ok {
			return false
		}
		out[i] = v
	}
	return true
}

fits_u16 :: proc(vals: []u64) -> bool {
	for v in vals {
		if v > u64(max(u16)) {
			return false
		}
	}
	return true
}

fits_u32 :: proc(vals: []u64) -> bool {
	for v in vals {
		if v > u64(max(u32)) {
			return false
		}
	}
	return true
}

verdict :: proc(equal: bool) -> Outcome {
	return .Match if equal else .Mismatch
}

check_axis :: proc(args, res: []string) -> Outcome {
	a: [AXIS_ARGS]u64
	r: [AXIS_RESULTS]u64
	if !parse_all(args, a[:]) || !parse_all(res, r[:]) || !fits_u16(a[:]) {
		return .Malformed
	}
	return verdict(u64(pe.crop_axis(u16(a[0]), u16(a[1]), u16(a[2]))) == r[0])
}

check_point :: proc(args, res: []string) -> Outcome {
	a: [POINT_ARGS]u64
	r: [POINT_RESULTS]u64
	if !parse_all(args, a[:]) || !parse_all(res, r[:]) || !fits_u16(a[:]) {
		return .Malformed
	}
	crop := page.Norm_Rect{u16(a[2]), u16(a[3]), u16(a[4]), u16(a[5])}
	got := pe.crop_point(page.Norm_Pt{u16(a[0]), u16(a[1])}, crop)
	return verdict(u64(got.x) == r[0] && u64(got.y) == r[1])
}

check_drag :: proc(args, res: []string) -> Outcome {
	a: [DRAG_ARGS]u64
	r: [DRAG_RESULTS]u64
	if !parse_all(args, a[:]) || !parse_all(res, r[:]) || !fits_u16(a[:]) {
		return .Malformed
	}
	poly := rd.drag_rect_polygon(page.Norm_Pt{u16(a[0]), u16(a[1])}, page.Norm_Pt{u16(a[2]), u16(a[3])})
	for p, i in poly {
		if u64(p.x) != r[2 * i] || u64(p.y) != r[2 * i + 1] {
			return .Mismatch
		}
	}
	return .Match
}

check_abs :: proc(args, res: []string) -> Outcome {
	a: [ABS_ARGS]u64
	if !parse_all(args, a[:]) || len(res) != ABS_RESULTS || !fits_u32(a[:3]) {
		return .Malformed
	}
	want_none := res[0] == NONE_TEXT
	want: u64
	if !want_none {
		ok: bool
		if want, ok = strconv.parse_u64_of_base(res[0], 10); !ok {
			return .Malformed
		}
	}
	doc := pcat.document(0, u32(a[0]), pcat.Page_Range{u32(a[1]), u32(a[2])})
	id, ok := pcat.absolute_page(doc, a[3])
	if want_none {
		return verdict(!ok)
	}
	return verdict(ok && u64(id) == want)
}

check_valid :: proc(args, res: []string) -> Outcome {
	a: [VALID_ARGS]u64
	r: [VALID_RESULTS]u64
	if !parse_all(args, a[:]) || !parse_all(res, r[:]) || !fits_u16(a[:]) || r[0] > 1 {
		return .Malformed
	}
	got := pe.crop_valid(page.Norm_Rect{u16(a[0]), u16(a[1]), u16(a[2]), u16(a[3])})
	return verdict(got == (r[0] == 1))
}

// check_row routes one row. A row needs kind, label, the argument count of its kind, the
// arrow and the result count of its kind.
check_row :: proc(fields: []string, counts: ^Counts) -> Outcome {
	if len(fields) < 3 {
		return .Malformed
	}
	arrow := -1
	for f, i in fields {
		if f == ARROW {
			arrow = i
			break
		}
	}
	if arrow < 2 {
		return .Malformed
	}
	args := fields[2:arrow]
	res := fields[arrow + 1:]
	switch fields[0] {
	case "axis":
		counts.axis += 1
		return check_axis(args, res)
	case "point":
		counts.point += 1
		return check_point(args, res)
	case "drag":
		counts.drag += 1
		return check_drag(args, res)
	case "abs":
		counts.abs += 1
		return check_abs(args, res)
	case "valid":
		counts.valid += 1
		return check_valid(args, res)
	}
	return .Malformed
}

run :: proc() -> int {
	if len(os.args) != 2 {
		fmt.eprintln("usage: vectors ROWS_FILE")
		return 1
	}
	data, rerr := os.read_entire_file(os.args[1], context.allocator)
	if rerr != nil {
		fmt.eprintfln("pdf_embed vectors: cannot read %s", os.args[1])
		return 1
	}
	defer delete(data)
	lines := strings.split_lines(string(data))
	defer delete(lines)

	counts: Counts
	rows, bad := 0, 0
	declared := -1
	for line, i in lines {
		if len(strings.trim_space(line)) == 0 {
			continue
		}
		fields := strings.fields(line)
		defer delete(fields)
		if declared >= 0 {
			fmt.eprintfln("pdf_embed vectors: line %d follows the end row", i + 1)
			bad += 1
			continue
		}
		if fields[0] == END_ROW {
			n, ok := strconv.parse_int(fields[1] if len(fields) == 2 else "", 10)
			if !ok {
				fmt.eprintfln("pdf_embed vectors: line %d malformed end row", i + 1)
				bad += 1
			}
			declared = n if ok else -2
			continue
		}
		rows += 1
		switch check_row(fields, &counts) {
		case .Match:
		case .Mismatch:
			fmt.eprintfln("pdf_embed vectors: line %d mismatch: %s", i + 1, line)
			bad += 1
		case .Malformed:
			fmt.eprintfln("pdf_embed vectors: line %d malformed: %s", i + 1, line)
			bad += 1
		}
	}
	if declared < 0 {
		fmt.eprintln("pdf_embed vectors: missing end row")
		bad += 1
	} else if declared != rows {
		fmt.eprintfln("pdf_embed vectors: end row declares %d rows, found %d", declared, rows)
		bad += 1
	}
	if rows == 0 {
		fmt.eprintln("pdf_embed vectors: no rows")
		bad += 1
	}
	if bad != 0 {
		fmt.eprintfln("pdf_embed vectors: FAILED %d of %d rows", bad, rows)
		return 1
	}
	fmt.printfln("pdf_embed vectors: ok rows=%d axis=%d point=%d drag=%d abs=%d valid=%d", rows, counts.axis, counts.point, counts.drag, counts.abs, counts.valid)
	return 0
}

main :: proc() {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	context.allocator = mem.tracking_allocator(&track)
	code := run()
	if len(track.allocation_map) != 0 || len(track.bad_free_array) != 0 {
		fmt.eprintfln("pdf_embed vectors: leaks=%d bad_frees=%d", len(track.allocation_map), len(track.bad_free_array))
		code = 1
	}
	mem.tracking_allocator_destroy(&track)
	os.exit(code)
}
