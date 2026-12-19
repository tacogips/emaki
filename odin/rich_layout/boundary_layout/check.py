"""Verification gate, controls, parity, and paired benchmarks for caret-layout.

Run from repository root:

    mise exec -- python -B odin/rich_layout/boundary_layout/check.py <evidence_dir>

All scratch builds, isolated baseline trees, projection mutation trees, traces,
Lean vector artifacts, parity dumps, and benchmark results are written inside
<evidence_dir>. Repository inputs are never mutated and are SHA-256 verified
before and after. Emits BOUNDARY_LAYOUT_OK exactly once only after every gate
passes.
"""

import hashlib
import json
import math
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = Path.cwd().resolve()
PKG = Path("odin/rich_layout/boundary_layout")
LAYOUT = Path("odin/rich_layout")
REPLAY = PKG / "replay"
MODEL = PKG / "mapping.qnt"
LEAN_SRC = PKG / "proofs/BoundaryLayout.lean"
RAVEN = ".raven/raven"
BASELINE_REV = "91708e1"
SEED = "12345"
BENCH_PAIRS = 13

EXPECTED_LEAN_SCALARS = [
    "",
    "97,98,99",
    "26085,128512,26412",
    "101,769,120",
    "97,10,128512,133,30028",
    "8232,13,11,12,8233",
    "128105,8205,128187",
    "1488,97",
]

# ---------------------------------------------------------------------------
# Odin harnesses compiled only inside <evidence_dir> scratch trees.

CALLPATH_HARNESS = r'''#+build darwin
package main

import "core:fmt"
import NS "core:sys/darwin/Foundation"
import r "../odin/rich"
import rc "../odin/rich_commands"
import rl "../odin/rich_layout"
import t "../odin/typography"

main :: proc() {
	NS.scoped_autoreleasepool()
	w: rl.Workspace
	p: rl.Plan
	if rl.workspace_init(&w, context.allocator) != .None {
		panic("workspace_init failed")
	}
	defer rl.workspace_destroy(&w)
	defer rl.plan_destroy(&p)

	text := "Hello world 日本語 😀 שלום wrapped styled paragraph"
	spans := []r.Rich_Span{{from = 0, to = 11, bold = {true, true}}}
	opts := rl.Options{
		inputs = rl.Inputs{viewport = rl.IRect{0, 0, 200, 300}, wrap = true, wrap_width = 120},
		font = t.Text_Style_Spec{size = 16, weight = 400, line_height = 20},
		foreground = rl.Color{0, 0, 0, 1},
	}
	if rl.build(&p, &w, rl.Content{text = text, spans = spans}, opts) != .None {
		panic("build failed")
	}
	v1 := rl.view(&p)

	ed: rc.Rich_Commands
	if rc.init(&ed, text) != .None {
		panic("rc.init failed")
	}
	defer rc.destroy(&ed)
	if rl.build_commands(&p, &w, &ed, opts) != .None {
		panic("build_commands failed")
	}
	v2 := rl.view(&p)
	fmt.printfln("CALLPATH_OK rows=%d,%d faces=%d,%d", len(v1.rows), len(v2.rows), len(v1.faces), len(v2.faces))
}
'''

VECTOR_BRIDGE = r'''#+build darwin
package rich_layout

Eval_Segment :: Native_Segment

eval_seg_init :: proc(ns: ^Eval_Segment, a: A) {
	native_segment_init(ns, a)
}

eval_seg_destroy :: proc(ns: ^Eval_Segment) {
	native_segment_destroy(ns)
}

eval_build_prefix :: proc(ns: ^Eval_Segment, text: string) -> (bool, bool) {
	has_ctrl, ok := build_prefix(ns, text)
	if ok {
		ns.total16 = int(ns.scalar_units[len(ns.scalar_units) - 1])
	}
	return has_ctrl, ok
}

eval_total16 :: proc(ns: ^Eval_Segment) -> int {
	return ns.total16
}

eval_project_unit :: proc(ns: ^Eval_Segment, raw_unit: int) -> (uint, bool) {
	return project_unit(ns, raw_unit)
}

eval_fill_lattice :: proc(ns: ^Eval_Segment, units: []int) -> Error {
	clear(&ns.lattice_units)
	clear(&ns.lattice_bytes)
	return fill_lattice(ns, units)
}

eval_lattice_units :: proc(ns: ^Eval_Segment) -> []uint {
	return ns.lattice_units[:]
}

eval_lattice_bytes :: proc(ns: ^Eval_Segment) -> []uint {
	return ns.lattice_bytes[:]
}
'''

VECTOR_DRIVER = r'''#+build darwin
package main

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:unicode/utf8"
import rl "../odin/rich_layout"

decode_scalars :: proc(field: string, allocator := context.allocator) -> (string, bool) {
	if len(field) == 0 {
		return "", true
	}
	buf := make([dynamic]u8, 0, len(field), allocator)
	it := field
	for part in strings.split_iterator(&it, ",") {
		v, ok := strconv.parse_uint(part, 10)
		if !ok || v > 0x10FFFF {
			delete(buf)
			return "", false
		}
		bytes, n := utf8.encode_rune(rune(v))
		if n <= 0 {
			delete(buf)
			return "", false
		}
		for i in 0 ..< n {
			append(&buf, bytes[i])
		}
	}
	return string(buf[:]), true
}

run_check :: proc(path: string) -> int {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)

	code := 0
	{
		raw, rerr := os.read_entire_file(path, context.allocator)
		if rerr != nil {
			fmt.eprintfln("ERROR reading vector file: %s", path)
			return 2
		}
		defer delete(raw)

		ns: rl.Eval_Segment
		rl.eval_seg_init(&ns, context.allocator)
		defer rl.eval_seg_destroy(&ns)

		content := string(raw)
		rows := 0
		total_cells := 0
		mismatches := 0
		line_it := content
		for line in strings.split_lines_iterator(&line_it) {
			if len(line) == 0 {
				continue
			}
			fields := strings.split(line, "\t", context.allocator)
			defer delete(fields)
			if len(fields) != 4 || fields[0] != "VECTOR" {
				fmt.eprintfln("ERROR malformed vector line: %s", line)
				return 2
			}
			scalars_str := fields[1]
			want_len, len_ok := strconv.parse_int(fields[2], 10)
			if !len_ok || want_len < 2 {
				fmt.eprintfln("ERROR bad length field: %s", fields[2])
				return 2
			}
			cells := strings.split(fields[3], ",", context.allocator)
			defer delete(cells)
			if len(cells) != want_len {
				fmt.eprintfln("ERROR row %d length mismatch: header=%d actual=%d", rows, want_len, len(cells))
				return 2
			}

			text, dec_ok := decode_scalars(scalars_str, context.allocator)
			if !dec_ok {
				fmt.eprintfln("ERROR bad scalars at row %d: %s", rows, scalars_str)
				return 2
			}
			defer delete(text)

			_, pref_ok := rl.eval_build_prefix(&ns, text)
			if !pref_ok {
				fmt.eprintfln("ERROR build_prefix failed at row %d", rows)
				return 2
			}
			total16 := rl.eval_total16(&ns)
			if want_len != total16 + 2 {
				fmt.eprintfln("ERROR row %d total16+2=%d != want_len=%d", rows, total16 + 2, want_len)
				return 2
			}

			valid_units := make([dynamic]int, 0, want_len, context.allocator)
			defer delete(valid_units)
			valid_bytes := make([dynamic]uint, 0, want_len, context.allocator)
			defer delete(valid_bytes)

			for u in 0 ..< want_len {
				want := cells[u]
				off, ok := rl.eval_project_unit(&ns, u)
				got := "none"
				got_owned := false
				if ok {
					got = fmt.aprintf("some:%d", off)
					got_owned = true
				}
				if got != want {
					fmt.printfln("MISMATCH row=%d scalars=%s unit=%d want=%s got=%s", rows, scalars_str, u, want, got)
					mismatches += 1
				}
				if got_owned {
					delete(got)
				}
				if strings.has_prefix(want, "some:") {
					wb, bok := strconv.parse_uint(want[5:], 10)
					if !bok {
						fmt.eprintfln("ERROR bad cell: %s", want)
						return 2
					}
					append(&valid_units, u)
					append(&valid_bytes, wb)
				} else if want != "none" {
					fmt.eprintfln("ERROR unknown cell token: %s", want)
					return 2
				}
				total_cells += 1
			}

			// Feed synthetic full scalar-edge sequence (including edges omitted by Gekko,
			// such as combining mark boundary in "e\u0301x" and ZWJ edges in "👩‍💻")
			// directly through fill_lattice.
			if mismatches == 0 {
				ferr := rl.eval_fill_lattice(&ns, valid_units[:])
				if ferr != .None {
					fmt.printfln("SYNTHETIC_FAIL row=%d err=%v", rows, ferr)
					mismatches += 1
				} else {
					lu := rl.eval_lattice_units(&ns)
					lb := rl.eval_lattice_bytes(&ns)
					if len(lu) != len(valid_units) || len(lb) != len(valid_bytes) {
						fmt.printfln("SYNTHETIC_LEN_FAIL row=%d", rows)
						mismatches += 1
					} else {
						for k in 0 ..< len(valid_units) {
							if lu[k] != uint(valid_units[k]) || lb[k] != valid_bytes[k] {
								fmt.printfln(
									"SYNTHETIC_MISMATCH row=%d idx=%d want=(%d,%d) got=(%d,%d)",
									rows, k, valid_units[k], valid_bytes[k], lu[k], lb[k],
								)
								mismatches += 1
							}
						}
					}
				}
			}

			rows += 1
		}

		if rows == 0 {
			fmt.eprintln("ERROR zero vector rows")
			return 2
		}

		// Explicitly check negative and malformed boundary slice rejection on "a😀b".
		if mismatches == 0 {
			_, pref_ok := rl.eval_build_prefix(&ns, "a😀b")
			if !pref_ok {
				return 2
			}
			bad_cases := [?][]int{
				{},
				{1, 4},
				{0, 3},
				{-1, 0, 4},
				{0, -1, 4},
				{0, 1, 1, 4},
				{0, 3, 1, 4},
				{0, 1, 2, 3, 4},
				{0, 1, 4, 5},
			}
			for bad, idx in bad_cases {
				if err := rl.eval_fill_lattice(&ns, bad); err != .Native {
					fmt.printfln("MALFORMED_NOT_REJECTED idx=%d err=%v", idx, err)
					mismatches += 1
				}
			}
			// Negative raw_unit direct project_unit check.
			if _, ok := rl.eval_project_unit(&ns, -1); ok {
				fmt.println("NEGATIVE_UNIT_ACCEPTED")
				mismatches += 1
			}
		}

		if mismatches > 0 {
			fmt.printfln("LEAN_VECTORS_FAILED mismatches=%d rows=%d cells=%d", mismatches, rows, total_cells)
			code = 1
		} else {
			fmt.printfln("LEAN_VECTORS_OK rows=%d cells=%d", rows, total_cells)
		}
	}

	if len(track.allocation_map) > 0 || len(track.bad_free_array) > 0 {
		fmt.eprintfln("MEMORY_ERROR leaks=%d bad_frees=%d", len(track.allocation_map), len(track.bad_free_array))
		return 3
	}
	return code
}

main :: proc() {
	if len(os.args) != 2 {
		fmt.eprintfln("usage: %s VECTORS_TSV", os.args[0])
		os.exit(2)
	}
	os.exit(run_check(os.args[1]))
}
'''

PARITY_BENCH_BRIDGE = r'''#+build darwin
package rich_layout

import t "../typography"

Eval_Segment :: Native_Segment
Eval_Fonts :: Native_Fonts

Eval_Probe :: struct {
	line_init:         u64,
	caret_boundaries:  u64,
	boundaries_freed:  u64,
	typesetter_create: u64,
	line_full:         u64,
	line_range:        u64,
	suggest:           u64,
	cf_retains:        u64,
	cf_releases:       u64,
}

eval_workspace_probe :: proc(w: ^Workspace) -> Eval_Probe {
	p := w.seg.probe
	return Eval_Probe{
		line_init         = p.line_init,
		caret_boundaries  = p.caret_boundaries,
		boundaries_freed  = p.boundaries_freed,
		typesetter_create = p.typesetter_create,
		line_full         = p.line_full,
		line_range        = p.line_range,
		suggest           = p.suggest,
		cf_retains        = p.cf_retains,
		cf_releases       = p.cf_releases,
	}
}

eval_seg_probe :: proc(ns: ^Eval_Segment) -> Eval_Probe {
	p := ns.probe
	return Eval_Probe{
		line_init         = p.line_init,
		caret_boundaries  = p.caret_boundaries,
		boundaries_freed  = p.boundaries_freed,
		typesetter_create = p.typesetter_create,
		line_full         = p.line_full,
		line_range        = p.line_range,
		suggest           = p.suggest,
		cf_retains        = p.cf_retains,
		cf_releases       = p.cf_releases,
	}
}

eval_fonts_init :: proc(nf: ^Eval_Fonts, spec: t.Text_Style_Spec, a: A) -> Error {
	return native_fonts_init(nf, spec, a)
}

eval_fonts_destroy :: proc(nf: ^Eval_Fonts) {
	native_fonts_destroy(nf)
}

eval_segment_init :: proc(ns: ^Eval_Segment, a: A) {
	native_segment_init(ns, a)
}

eval_segment_destroy :: proc(ns: ^Eval_Segment) {
	native_segment_destroy(ns)
}

eval_segment_release :: proc(ns: ^Eval_Segment) {
	native_segment_release(ns)
}

eval_segment_begin :: proc(
	ns: ^Eval_Segment,
	nf: ^Eval_Fonts,
	text: string,
	runs: []Text_Run,
	fragments: []Size_Range,
) -> Error {
	return native_segment_begin(ns, nf, text, runs, fragments)
}

eval_segment_total16 :: proc(ns: ^Eval_Segment) -> int {
	return ns.total16
}

eval_segment_lattice_units :: proc(ns: ^Eval_Segment) -> []uint {
	return ns.lattice_units[:]
}

eval_segment_lattice_bytes :: proc(ns: ^Eval_Segment) -> []uint {
	return ns.lattice_bytes[:]
}
'''

PARITY_BENCH_DRIVER = r'''#+build darwin
package main

import "core:fmt"
import "core:mem"
import "core:os"
import "core:strconv"
import "core:strings"
import "core:time"
import NS "core:sys/darwin/Foundation"
import d "../odin/document"
import r "../odin/rich"
import rc "../odin/rich_commands"
import rl "../odin/rich_layout"
import t "../odin/typography"

// ---------------------------------------------------------------------------
// FNV-1a 64-bit semantic digest helper (used for per-pair equality in bench)

Digest :: struct {
	h: u64,
}

digest_init :: proc() -> Digest {
	return Digest{h = 0xcbf29ce484222325}
}

digest_u64 :: proc(dg: ^Digest, v: u64) {
	x := v
	for _ in 0 ..< 8 {
		dg.h ~= (x & 0xFF)
		dg.h *= 0x100000001b3
		x >>= 8
	}
}

digest_f32 :: proc(dg: ^Digest, f: f32) {
	bits := transmute(u32)f
	if bits == 0x80000000 {
		bits = 0 // normalize -0.0
	}
	digest_u64(dg, u64(bits))
}

digest_str :: proc(dg: ^Digest, s: string) {
	digest_u64(dg, u64(len(s)))
	for i in 0 ..< len(s) {
		dg.h ~= u64(s[i])
		dg.h *= 0x100000001b3
	}
}

digest_view :: proc(v: rl.View) -> u64 {
	dg := digest_init()
	digest_str(&dg, v.text)
	digest_u64(&dg, u64(len(v.faces)))
	for f in v.faces {
		digest_str(&dg, f.postscript_name)
		digest_f32(&dg, f.size)
	}
	digest_u64(&dg, u64(len(v.heights)))
	for h in v.heights {
		digest_f32(&dg, h)
	}
	digest_u64(&dg, u64(len(v.rows)))
	for row in v.rows {
		digest_u64(&dg, u64(row.visual.line))
		digest_u64(&dg, u64(row.visual.wrap_index))
		digest_u64(&dg, u64(row.visual.bytes.from))
		digest_u64(&dg, u64(row.visual.bytes.to))
		digest_u64(&dg, u64(row.segment.from))
		digest_u64(&dg, u64(row.segment.to))
		digest_u64(&dg, u64(row.display.from))
		digest_u64(&dg, u64(row.display.to))
		digest_f32(&dg, row.y)
		digest_f32(&dg, row.height)
		digest_f32(&dg, row.baseline)
		digest_f32(&dg, row.origin_x)
		digest_u64(&dg, u64(len(row.pieces)))
		for p in row.pieces {
			digest_u64(&dg, u64(p.display.from))
			digest_u64(&dg, u64(p.display.to))
			digest_f32(&dg, p.origin.x)
			digest_f32(&dg, p.origin.y)
			digest_u64(&dg, u64(1 if p.rtl else 0))
			digest_u64(&dg, u64(len(p.glyphs)))
			for g in p.glyphs {
				digest_u64(&dg, u64(g.id))
				digest_u64(&dg, u64(g.face))
				digest_u64(&dg, u64(g.bytes.from))
				digest_u64(&dg, u64(g.bytes.to))
				digest_f32(&dg, g.origin.x)
				digest_f32(&dg, g.origin.y)
				digest_f32(&dg, g.advance.x)
				digest_f32(&dg, g.advance.y)
			}
		}
		digest_u64(&dg, u64(len(row.positions)))
		for pos in row.positions {
			digest_u64(&dg, u64(pos.offset))
			digest_u64(&dg, u64(pos.units))
			digest_f32(&dg, pos.x)
			digest_u64(&dg, u64(1 if pos.secondary else 0))
		}
		digest_u64(&dg, u64(len(row.ime.stops)))
		for s in row.ime.stops {
			digest_u64(&dg, u64(s.offset))
			digest_u64(&dg, u64(i64(s.x)))
		}
		digest_u64(&dg, u64(len(row.ime.glyphs)))
		for g in row.ime.glyphs {
			digest_u64(&dg, u64(g.bytes.from))
			digest_u64(&dg, u64(g.bytes.to))
			digest_u64(&dg, u64(i64(g.x0)))
			digest_u64(&dg, u64(i64(g.x1)))
		}
	}
	return dg.h
}

f32_hex :: proc(f: f32) -> u32 {
	bits := transmute(u32)f
	if bits == 0x80000000 {
		return 0
	}
	return bits
}

// ---------------------------------------------------------------------------
// Complete canonical dump for baseline vs new semantic parity

Parity_Stats :: struct {
	saw_rtl:          int,
	saw_secondary:    int,
	saw_wrap:         int,
	saw_selection:    int,
	saw_marked:       int,
	saw_decorations:  int,
	saw_coincident_x: int,
	hit_queries:      int,
	ime_queries:      int,
}

dump_rect :: proc(b: ^strings.Builder, r: rl.Rect) {
	fmt.sbprintf(b, "(%08x,%08x,%08x,%08x)", f32_hex(r.x), f32_hex(r.y), f32_hex(r.w), f32_hex(r.h))
}

dump_irect :: proc(b: ^strings.Builder, r: rl.IRect) {
	fmt.sbprintf(b, "(%d,%d,%d,%d)", r.x, r.y, r.w, r.h)
}

dump_color :: proc(b: ^strings.Builder, c: rl.Color) {
	fmt.sbprintf(b, "(%08x,%08x,%08x,%08x)", f32_hex(c.r), f32_hex(c.g), f32_hex(c.b), f32_hex(c.a))
}

dump_plan_and_queries :: proc(b: ^strings.Builder, label: string, p: ^rl.Plan, st: ^Parity_Stats) {
	v := rl.view(p)
	fmt.sbprintfln(b, "CASE %s text_len=%d faces=%d rows=%d heights=%d visible=%d media=%d bgs=%d",
		label, len(v.text), len(v.faces), len(v.rows), len(v.heights), len(v.visible), len(v.media), len(v.backgrounds))

	for f, fi in v.faces {
		fmt.sbprintfln(b, "  FACE %d %s %08x", fi, f.postscript_name, f32_hex(f.size))
	}
	for h, hi in v.heights {
		fmt.sbprintfln(b, "  HEIGHT %d %08x", hi, f32_hex(h))
	}
	for bg, bi in v.backgrounds {
		fmt.sbprintf(b, "  BG %d ", bi)
		dump_rect(b, bg.rect)
		strings.write_string(b, " ")
		dump_color(b, bg.color)
		strings.write_string(b, "\n")
	}

	for row, ri in v.rows {
		if row.visual.wrap_index > 0 {
			st.saw_wrap += 1
		}
		if len(row.selection) > 0 {
			st.saw_selection += 1
		}
		if len(row.marked) > 0 {
			st.saw_marked += 1
		}
		fmt.sbprintf(b, "  ROW %d line=%d wrap=%d vbytes=%d..%d vrect=",
			ri, row.visual.line, row.visual.wrap_index, row.visual.bytes.from, row.visual.bytes.to)
		dump_irect(b, row.visual.rect)
		fmt.sbprintfln(b, " seg=%d..%d disp=%d..%d y=%08x h=%08x base=%08x ox=%08x caret=%v",
			row.segment.from, row.segment.to, row.display.from, row.display.to,
			f32_hex(row.y), f32_hex(row.height), f32_hex(row.baseline), f32_hex(row.origin_x),
			row.caret.present)
		if row.caret.present {
			strings.write_string(b, "    CARET ")
			dump_rect(b, row.caret.value)
			strings.write_string(b, "\n")
		}
		for sr, si in row.selection {
			fmt.sbprintf(b, "    SEL %d ", si)
			dump_rect(b, sr)
			strings.write_string(b, "\n")
		}
		for mr, mi in row.marked {
			fmt.sbprintf(b, "    MARK %d ", mi)
			dump_rect(b, mr)
			strings.write_string(b, "\n")
		}
		for vr, vri in row.visual.runs {
			fmt.sbprintf(b, "    VRUN %d %d..%d comp=%v ", vri, vr.bytes.from, vr.bytes.to, vr.composing)
			dump_irect(b, vr.rect)
			strings.write_string(b, "\n")
		}
		fmt.sbprintf(b, "    IME rect=")
		dump_irect(b, row.ime.rect)
		fmt.sbprintfln(b, " stops=%d glyphs=%d", len(row.ime.stops), len(row.ime.glyphs))
		for s, si in row.ime.stops {
			fmt.sbprintfln(b, "      ISTOP %d off=%d x=%d", si, s.offset, s.x)
		}
		for g, gi in row.ime.glyphs {
			fmt.sbprintfln(b, "      IGLYPH %d %d..%d x=%d..%d", gi, g.bytes.from, g.bytes.to, g.x0, g.x1)
		}
		for pc, pci in row.pieces {
			if pc.rtl {
				st.saw_rtl += 1
			}
			if pc.style.underline.present || pc.style.strike.present {
				st.saw_decorations += 1
			}
			fmt.sbprintf(b, "    PIECE %d disp=%d..%d orig=(%08x,%08x) rtl=%v wt=%08x it=%v ul=%v st=%v col=",
				pci, pc.display.from, pc.display.to, f32_hex(pc.origin.x), f32_hex(pc.origin.y),
				pc.rtl, f32_hex(pc.style.weight), pc.style.italic,
				pc.style.underline.present, pc.style.strike.present)
			dump_color(b, pc.style.color)
			if pc.style.underline.present {
				fmt.sbprintf(b, " ul_t=%08x", f32_hex(pc.style.underline.value.thickness))
			}
			if pc.style.strike.present {
				fmt.sbprintf(b, " st_t=%08x", f32_hex(pc.style.strike.value.thickness))
			}
			fmt.sbprintfln(b, " glyphs=%d", len(pc.glyphs))
			for g, gi in pc.glyphs {
				fmt.sbprintfln(b, "      GLYPH %d id=%d face=%d b=%d..%d d=%d..%d o=(%08x,%08x) a=(%08x,%08x)",
					gi, g.id, g.face, g.bytes.from, g.bytes.to, g.display.from, g.display.to,
					f32_hex(g.origin.x), f32_hex(g.origin.y), f32_hex(g.advance.x), f32_hex(g.advance.y))
			}
		}
		for pos, pi in row.positions {
			if pos.secondary {
				st.saw_secondary += 1
			}
			if pi > 0 && row.positions[pi - 1].x == pos.x {
				st.saw_coincident_x += 1
			}
			fmt.sbprintfln(b, "    POS %d off=%d u16=%d x=%08x sec=%v",
				pi, pos.offset, pos.units, f32_hex(pos.x), pos.secondary)
		}

		// Hit tests: every position, +/-1e-4 jitter, ties, adjacent midpoints, wrap edges.
		mid_y := row.y + row.height * 0.5
		origin := rl.Point{10, 20}
		for pos, pi in row.positions {
			for dx in ([?]f32{0, -1e-4, 1e-4}) {
				pt := rl.Point{pos.x + dx, mid_y}
				hit, ok := rl.hit_test(p, v.inputs, pt)
				st.hit_queries += 1
				fmt.sbprintfln(b, "    HIT r%d p%d dx=%08x ok=%v hr=%d off=%d u16=%d x=%08x sec=%v",
					ri, pi, f32_hex(dx), ok, hit.row, hit.position.offset, hit.position.units,
					f32_hex(hit.position.x), hit.position.secondary)
			}
			cidx, cok := rl.character_index_window(p, v.inputs, rl.Point{pos.x + origin.x, mid_y + origin.y}, origin)
			fmt.sbprintfln(b, "    CIDX r%d p%d ok=%v u16=%d", ri, pi, cok, cidx)
			if pi + 1 < len(row.positions) {
				mid_x := (pos.x + row.positions[pi + 1].x) * 0.5
				hit, ok := rl.hit_test(p, v.inputs, rl.Point{mid_x, mid_y})
				st.hit_queries += 1
				fmt.sbprintfln(b, "    MID r%d p%d ok=%v hr=%d off=%d u16=%d x=%08x sec=%v",
					ri, pi, ok, hit.row, hit.position.offset, hit.position.units,
					f32_hex(hit.position.x), hit.position.secondary)
			}
		}
		if len(row.positions) > 0 {
			first_x := row.positions[0].x
			last_x := row.positions[len(row.positions) - 1].x
			for edge_x in ([?]f32{first_x - 1, first_x, last_x, last_x + 20}) {
				hit, ok := rl.hit_test(p, v.inputs, rl.Point{edge_x, mid_y})
				st.hit_queries += 1
				fmt.sbprintfln(b, "    EDGE r%d x=%08x ok=%v hr=%d off=%d u16=%d sec=%v",
					ri, f32_hex(edge_x), ok, hit.row, hit.position.offset, hit.position.units, hit.position.secondary)
			}
		}
	}

	// Outside-row hit tests.
	last_bottom: f32 = 0
	if len(v.rows) > 0 {
		last := v.rows[len(v.rows) - 1]
		last_bottom = last.y + last.height
	}
	outside := [?]rl.Point{
		{-1, 1},
		{5, -1},
		{f32(v.inputs.viewport.x + v.inputs.viewport.w) + 5, 5},
		{5, last_bottom + 20},
		{5, f32(v.inputs.viewport.y + v.inputs.viewport.h) + 5},
	}
	for pt, oi in outside {
		hit, ok := rl.hit_test(p, v.inputs, pt)
		st.hit_queries += 1
		fmt.sbprintfln(b, "  OUT %d ok=%v hr=%d off=%d", oi, ok, hit.row, hit.position.offset)
	}

	// IME window bounds over several UTF-16 ranges.
	if len(v.rows) > 0 {
		max_u16: uint = 0
		for row in v.rows {
			for pos in row.positions {
				if pos.units > max_u16 {
					max_u16 = pos.units
				}
			}
		}
		origin := rl.Point{10, 20}
		ranges := [?]rc.UTF16_Range{
			{0, 0},
			{0, min(uint(1), max_u16)},
			{0, min(uint(4), max_u16)},
			{min(uint(2), max_u16), min(uint(8), max_u16)},
			{max_u16 / 2, max_u16},
			{min(uint(3), max_u16), 0}, // reversed -> rejected
		}
		for rng, ii in ranges {
			rect, ok := rl.ime_bounds_window(p, v.inputs, rng, origin)
			st.ime_queries += 1
			fmt.sbprintf(b, "  IMEW %d %d..%d ok=%v ", ii, rng.from, rng.to, ok)
			dump_rect(b, rect)
			strings.write_string(b, "\n")
		}
	}
}

run_parity :: proc(dump_path, probe_path: string) -> int {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	context.allocator = mem.tracking_allocator(&track)

	{
		NS.scoped_autoreleasepool()
		b: strings.Builder
		strings.builder_init(&b, context.allocator)
		defer strings.builder_destroy(&b)

		st: Parity_Stats

		w: rl.Workspace
		p: rl.Plan
		if rl.workspace_init(&w, context.allocator) != .None {
			return 2
		}
		defer rl.workspace_destroy(&w)
		defer rl.plan_destroy(&p)

		base_opts := rl.Options{
			inputs = rl.Inputs{viewport = rl.IRect{0, 0, 420, 800}, wrap = true, wrap_width = 160},
			font = t.Text_Style_Spec{size = 16, weight = 400, line_height = 22, tracking = 0.5},
			cursor = .Bar,
			foreground = rl.Color{0.1, 0.1, 0.1, 1},
		}

		// 1. Public build across comprehensive Unicode, styling, decorations, cursor shapes, bidi, wraps.
		{
			// Empty
			if rl.build(&p, &w, rl.Content{text = ""}, base_opts) != .None {
				return 2
			}
			dump_plan_and_queries(&b, "pub_empty", &p, &st)

			// ASCII + tabs + styled spans (bold, italic, underline, strike, color, font_size) + cursor shapes
			text1 := "Alpha\tBeta\tGamma delta epsilon zeta eta theta iota kappa lambda mu nu xi omicron pi"
			spans1 := []r.Rich_Span{
				{from = 0, to = 10, bold = {true, true}, underline = {true, true}},
				{from = 11, to = 25, italic = {true, true}, strike = {true, true}, font_size = {true, 20}},
				{from = 26, to = 40, color = {true, rl.Color{0.8, 0.1, 0.2, 1}}},
			}
			for cur, ci in ([?]rl.Cursor{.Bar, .Block, .Underline}) {
				o := base_opts
				o.cursor = cur
				o.inputs.wrap_width = 140
				o.inputs.selection = d.Selection{anchor = 6, head = 28}
				o.inputs.marked = rl.Opt_Range{true, rl.R{0, 10}}
				c := rl.Content{
					text = text1,
					spans = spans1,
					selection = o.inputs.selection,
					marked = o.inputs.marked,
				}
				if rl.build(&p, &w, c, o) != .None {
					return 2
				}
				lbl := fmt.aprintf("pub_styled_cur_%d", ci)
				defer delete(lbl)
				dump_plan_and_queries(&b, lbl, &p, &st)
			}

			// Japanese + punctuation + narrow wraps + shared row ends
			jp := "日本語の長い文章です。「括弧」や句読点、カタカナとひらがな、さらに漢字を混ぜて折り返し境界とカーソル位置を確認します。12345 テスト終了。"
			o_jp := base_opts
			o_jp.inputs.wrap_width = 130
			o_jp.inputs.selection = d.Selection{anchor = 3, head = 45}
			o_jp.inputs.marked = rl.Opt_Range{true, rl.R{9, 27}}
			if rl.build(&p, &w, rl.Content{text = jp, selection = o_jp.inputs.selection, marked = o_jp.inputs.marked}, o_jp) != .None {
				return 2
			}
			dump_plan_and_queries(&b, "pub_japanese", &p, &st)

			// Emoji, modifiers, flags, ZWJ, combining marks, NUL, fallback
			uni := "a😀b 👍🏽 🇯🇵🇺🇸 👩‍💻 👨‍👩‍👧‍👦 e\u0301 a\u0300\u0301\u0302 か\u3099 \x00NUL\x00 𝒳𝒴𝒵 end"
			o_uni := base_opts
			o_uni.inputs.wrap_width = 120
			if rl.build(&p, &w, rl.Content{text = uni}, o_uni) != .None {
				return 2
			}
			dump_plan_and_queries(&b, "pub_unicode", &p, &st)

			// Mixed bidi (Hebrew + Arabic + Latin + digits) wrapped with selection & marked range
			bidi := "abc שלום مرحبا def אa 123 שלום עולם 456 مرحبا بالعالم 789 xyz end"
			o_bidi := base_opts
			o_bidi.inputs.wrap_width = 150
			o_bidi.inputs.selection = d.Selection{anchor = 4, head = 30}
			o_bidi.inputs.marked = rl.Opt_Range{true, rl.R{0, 12}}
			if rl.build(&p, &w, rl.Content{text = bidi, selection = o_bidi.inputs.selection, marked = o_bidi.inputs.marked}, o_bidi) != .None {
				return 2
			}
			dump_plan_and_queries(&b, "pub_bidi", &p, &st)
		}

		// 2. Cached build_commands lifecycle: cold, warm, width change, style change, clear.
		{
			ed: rc.Rich_Commands
			cmd_text := "日本語\t👩‍💻 👍🏽 🇯🇵 e\u0301\n\nabc שלום مرحبا def wrapped paragraph for cached lifecycle"
			if rc.init(&ed, cmd_text) != .None {
				return 2
			}
			defer rc.destroy(&ed)

			o := base_opts
			o.inputs.wrap_width = 160
			if rl.build_commands(&p, &w, &ed, o) != .None { return 2 }
			dump_plan_and_queries(&b, "cmd_cold", &p, &st)

			if rl.build_commands(&p, &w, &ed, o) != .None { return 2 }
			dump_plan_and_queries(&b, "cmd_warm", &p, &st)

			o.inputs.wrap_width = 96
			if rl.build_commands(&p, &w, &ed, o) != .None { return 2 }
			dump_plan_and_queries(&b, "cmd_width_96", &p, &st)

			o.inputs.wrap_width = 240
			if rl.build_commands(&p, &w, &ed, o) != .None { return 2 }
			dump_plan_and_queries(&b, "cmd_width_240", &p, &st)

			o.font.size = 20
			o.inputs.font_key = 2
			if rl.build_commands(&p, &w, &ed, o) != .None { return 2 }
			dump_plan_and_queries(&b, "cmd_style_20", &p, &st)

			if rl.workspace_cache_clear(&w) != .None { return 2 }
			if rl.build_commands(&p, &w, &ed, o) != .None { return 2 }
			dump_plan_and_queries(&b, "cmd_after_clear", &p, &st)
		}

		// 3. Direct segment-level hard controls + styled runs & fragments.
		{
			nf: rl.Eval_Fonts
			ns: rl.Eval_Segment
			if rl.eval_fonts_init(&nf, base_opts.font, context.allocator) != .None {
				return 2
			}
			defer rl.eval_fonts_destroy(&nf)
			rl.eval_segment_init(&ns, context.allocator)
			defer rl.eval_segment_destroy(&ns)

			seg_cases := [?]string{
				"",
				"abc",
				"日😀本",
				"e\u0301x",
				"👩‍💻",
				"אa",
				"\n",
				"\v",
				"\f",
				"\r",
				"\u0085",
				"\u2028",
				"\u2029",
				"a\n😀\u0085界",
				"\u2028\r\u000b\u000c\u2029",
				"\r\n\u2028\u2029\u0085\v\f",
				"\x00a\x00😀\x00",
			}
			for txt, si in seg_cases {
				runs := []rl.Text_Run{{len = uint(len(txt))}}
				if len(txt) == 0 {
					runs = nil
				}
				err := rl.eval_segment_begin(&ns, &nf, txt, runs, nil)
				fmt.sbprintfln(&b, "SEG %d err=%v total16=%d", si, err, rl.eval_segment_total16(&ns))
				lu := rl.eval_segment_lattice_units(&ns)
				lb := rl.eval_segment_lattice_bytes(&ns)
				fmt.sbprintf(&b, "  LATTICE len=%d", len(lu))
				for k in 0 ..< len(lu) {
					fmt.sbprintf(&b, " (%d,%d)", lu[k], lb[k])
				}
				strings.write_string(&b, "\n")
			}

			// Styled runs + size fragments over controls.
			mixed := "a\n😀\u0085界x"
			runs := []rl.Text_Run{
				{len = 2, style = rl.Style{weight = 700}},
				{len = 4, style = rl.Style{weight = 400, italic = true}},
				{len = uint(len(mixed)) - 6, style = rl.Style{weight = 400}},
			}
			frags := []rl.Size_Range{
				{bytes = {0, 6}, size = 14},
				{bytes = {6, uint(len(mixed))}, size = 22},
			}
			err := rl.eval_segment_begin(&ns, &nf, mixed, runs, frags)
			fmt.sbprintfln(&b, "SEG_MIXED err=%v total16=%d", err, rl.eval_segment_total16(&ns))
			lu := rl.eval_segment_lattice_units(&ns)
			lb := rl.eval_segment_lattice_bytes(&ns)
			fmt.sbprintf(&b, "  LATTICE len=%d", len(lu))
			for k in 0 ..< len(lu) {
				fmt.sbprintf(&b, " (%d,%d)", lu[k], lb[k])
			}
			strings.write_string(&b, "\n")

			wp := rl.eval_workspace_probe(&w)
			sp := rl.eval_seg_probe(&ns)
			probe_json := fmt.aprintf(
				"{{\"workspace\":{{\"line_init\":%d,\"caret_boundaries\":%d,\"boundaries_freed\":%d,\"typesetter_create\":%d,\"line_full\":%d,\"line_range\":%d,\"suggest\":%d}},\"segment\":{{\"line_init\":%d,\"caret_boundaries\":%d,\"boundaries_freed\":%d,\"typesetter_create\":%d}},\"stats\":{{\"saw_rtl\":%d,\"saw_secondary\":%d,\"saw_wrap\":%d,\"saw_selection\":%d,\"saw_marked\":%d,\"saw_decorations\":%d,\"saw_coincident_x\":%d,\"hit_queries\":%d,\"ime_queries\":%d}}}}\n",
				wp.line_init, wp.caret_boundaries, wp.boundaries_freed, wp.typesetter_create, wp.line_full, wp.line_range, wp.suggest,
				sp.line_init, sp.caret_boundaries, sp.boundaries_freed, sp.typesetter_create,
				st.saw_rtl, st.saw_secondary, st.saw_wrap, st.saw_selection, st.saw_marked, st.saw_decorations, st.saw_coincident_x, st.hit_queries, st.ime_queries,
			)
			defer delete(probe_json)
			if os.write_entire_file(probe_path, transmute([]u8)probe_json) != nil {
				return 2
			}
		}

		if os.write_entire_file(dump_path, transmute([]u8)strings.to_string(b)) != nil {
			return 2
		}
	}

	if len(track.allocation_map) > 0 || len(track.bad_free_array) > 0 {
		fmt.eprintfln("PARITY_MEMORY_ERROR leaks=%d bad_frees=%d", len(track.allocation_map), len(track.bad_free_array))
		return 3
	}
	return 0
}

// ---------------------------------------------------------------------------
// Long wrapped corpora & paired timing harness (no tracking allocator overhead)

make_corpus :: proc(name: string, allocator := context.allocator) -> (string, bool) {
	b: strings.Builder
	strings.builder_init(&b, allocator)
	switch name {
	case "ascii_long":
		chunk := "The quick brown fox jumps over the lazy dog while verifying caret boundary offsets across long wrapped paragraphs with punctuation, numbers 1234567890, and varied word lengths. "
		for _ in 0 ..< 40 {
			strings.write_string(&b, chunk)
		}
		return strings.to_string(b), true
	case "japanese_long":
		chunk := "日本語の長文レイアウトにおけるキャレット境界の検証では、漢字とひらがな、カタカナ、句読点、「括弧」、数字12345を混在させた長い段落を折り返し描画して計測します。"
		for _ in 0 ..< 30 {
			strings.write_string(&b, chunk)
		}
		return strings.to_string(b), true
	}
	strings.builder_destroy(&b)
	return "", false
}

run_bench :: proc(mode, corpus_name: string, warmup, batch: int) -> int {
	text, ok := make_corpus(corpus_name, context.allocator)
	if !ok {
		fmt.eprintfln("unknown corpus: %s", corpus_name)
		return 2
	}
	defer delete(text)

	opts := rl.Options{
		inputs = rl.Inputs{viewport = rl.IRect{0, 0, 520, 4000}, wrap = true, wrap_width = 480},
		font = t.Text_Style_Spec{size = 16, weight = 400, line_height = 22},
		foreground = rl.Color{0, 0, 0, 1},
	}

	switch mode {
	case "first_pass":
		nf: rl.Eval_Fonts
		ns: rl.Eval_Segment
		if ferr := rl.eval_fonts_init(&nf, opts.font, context.allocator); ferr != .None {
			fmt.eprintfln("first_pass eval_fonts_init failed: %v", ferr)
			return 2
		}
		defer rl.eval_fonts_destroy(&nf)
		rl.eval_segment_init(&ns, context.allocator)
		defer rl.eval_segment_destroy(&ns)
		runs := []rl.Text_Run{{len = uint(len(text))}}

		// Distinct warmup.
		for wi in 0 ..< warmup {
			NS.scoped_autoreleasepool()
			if serr := rl.eval_segment_begin(&ns, &nf, text, runs, nil); serr != .None {
				fmt.eprintfln("first_pass warmup %d eval_segment_begin failed: %v", wi, serr)
				return 2
			}
		}

		before := rl.eval_seg_probe(&ns)
		total_ns: i64 = 0
		sink: u64 = 0
		for bi in 0 ..< batch {
			NS.scoped_autoreleasepool()
			t0 := time.tick_now()
			err := rl.eval_segment_begin(&ns, &nf, text, runs, nil)
			elapsed := time.tick_since(t0)
			if err != .None {
				fmt.eprintfln("first_pass batch %d eval_segment_begin failed: %v", bi, err)
				return 2
			}
			total_ns += i64(elapsed)
			lu := rl.eval_segment_lattice_units(&ns)
			lb := rl.eval_segment_lattice_bytes(&ns)
			sink += u64(len(lu)) + u64(lb[len(lb) - 1]) + u64(rl.eval_segment_total16(&ns))
		}
		after := rl.eval_seg_probe(&ns)

		// Semantic digest outside timing.
		dg := digest_init()
		digest_u64(&dg, u64(rl.eval_segment_total16(&ns)))
		lu := rl.eval_segment_lattice_units(&ns)
		lb := rl.eval_segment_lattice_bytes(&ns)
		digest_u64(&dg, u64(len(lu)))
		for k in 0 ..< len(lu) {
			digest_u64(&dg, u64(lu[k]))
			digest_u64(&dg, u64(lb[k]))
		}
		fmt.printfln(
			"{{\"mode\":\"first_pass\",\"corpus\":\"%s\",\"bytes\":%d,\"total16\":%d,\"stops\":%d,\"rows\":0,\"warmup\":%d,\"batch\":%d,\"total_ns\":%d,\"per_iter_us\":%.3f,\"digest\":\"%016x\",\"sink\":%d,\"line_init\":%d,\"caret_boundaries\":%d,\"boundaries_freed\":%d,\"typesetter_create\":%d,\"line_full\":0,\"line_range\":0,\"shape_hits\":0,\"layout_hits\":0}}",
			corpus_name, len(text), rl.eval_segment_total16(&ns), len(lu),
			warmup, batch, total_ns, f64(total_ns) / (1000.0 * f64(batch)),
			dg.h, sink,
			after.line_init - before.line_init,
			after.caret_boundaries - before.caret_boundaries,
			after.boundaries_freed - before.boundaries_freed,
			after.typesetter_create - before.typesetter_create,
		)
		return 0

	case "cold_e2e":
		w: rl.Workspace
		p: rl.Plan
		ed: rc.Rich_Commands
		if werr := rl.workspace_init(&w, context.allocator); werr != .None {
			fmt.eprintfln("cold_e2e workspace_init failed: %v", werr)
			return 2
		}
		defer rl.workspace_destroy(&w)
		defer rl.plan_destroy(&p)
		if cerr := rc.init(&ed, text); cerr != .None {
			fmt.eprintfln("cold_e2e rc.init failed: %v", cerr)
			return 2
		}
		defer rc.destroy(&ed)

		for wi in 0 ..< warmup {
			NS.scoped_autoreleasepool()
			if clr := rl.workspace_cache_clear(&w); clr != .None {
				fmt.eprintfln("cold_e2e warmup clear failed: %v", clr)
				return 2
			}
			if berr := rl.build_commands(&p, &w, &ed, opts); berr != .None {
				fmt.eprintfln("cold_e2e warmup %d build_commands failed: %v", wi, berr)
				return 2
			}
		}

		before := rl.eval_workspace_probe(&w)
		before_stats := rl.workspace_cache_stats(&w)
		total_ns: i64 = 0
		sink: u64 = 0
		for bi in 0 ..< batch {
			NS.scoped_autoreleasepool()
			if clr := rl.workspace_cache_clear(&w); clr != .None {
				fmt.eprintfln("cold_e2e batch clear failed: %v", clr)
				return 2
			}
			t0 := time.tick_now()
			err := rl.build_commands(&p, &w, &ed, opts)
			elapsed := time.tick_since(t0)
			if err != .None {
				fmt.eprintfln("cold_e2e batch %d build_commands failed: %v", bi, err)
				return 2
			}
			total_ns += i64(elapsed)
			v := rl.view(&p)
			sink += u64(len(v.rows)) + u64(len(v.faces))
		}
		after := rl.eval_workspace_probe(&w)
		after_stats := rl.workspace_cache_stats(&w)
		v := rl.view(&p)
		dg := digest_view(v)
		fmt.printfln(
			"{{\"mode\":\"cold_e2e\",\"corpus\":\"%s\",\"bytes\":%d,\"total16\":0,\"stops\":0,\"rows\":%d,\"warmup\":%d,\"batch\":%d,\"total_ns\":%d,\"per_iter_us\":%.3f,\"digest\":\"%016x\",\"sink\":%d,\"line_init\":%d,\"caret_boundaries\":%d,\"boundaries_freed\":%d,\"typesetter_create\":%d,\"line_full\":%d,\"line_range\":%d,\"shape_hits\":%d,\"layout_hits\":%d}}",
			corpus_name, len(text), len(v.rows),
			warmup, batch, total_ns, f64(total_ns) / (1000.0 * f64(batch)),
			dg, sink,
			after.line_init - before.line_init,
			after.caret_boundaries - before.caret_boundaries,
			after.boundaries_freed - before.boundaries_freed,
			after.typesetter_create - before.typesetter_create,
			after.line_full - before.line_full,
			after.line_range - before.line_range,
			after_stats.shape_hits - before_stats.shape_hits,
			after_stats.layout_hits - before_stats.layout_hits,
		)
		return 0

	case "warm_cache":
		w: rl.Workspace
		p: rl.Plan
		ed: rc.Rich_Commands
		if werr := rl.workspace_init(&w, context.allocator); werr != .None {
			fmt.eprintfln("warm_cache workspace_init failed: %v", werr)
			return 2
		}
		defer rl.workspace_destroy(&w)
		defer rl.plan_destroy(&p)
		if cerr := rc.init(&ed, text); cerr != .None {
			fmt.eprintfln("warm_cache rc.init failed: %v", cerr)
			return 2
		}
		defer rc.destroy(&ed)

		// Separately prime the cache outside timing.
		{
			NS.scoped_autoreleasepool()
			if berr := rl.build_commands(&p, &w, &ed, opts); berr != .None {
				fmt.eprintfln("warm_cache prime failed: %v", berr)
				return 2
			}
		}
		// Distinct warmups on warm path.
		for wi in 0 ..< warmup {
			NS.scoped_autoreleasepool()
			if berr := rl.build_commands(&p, &w, &ed, opts); berr != .None {
				fmt.eprintfln("warm_cache warmup %d failed: %v", wi, berr)
				return 2
			}
		}

		before := rl.eval_workspace_probe(&w)
		before_stats := rl.workspace_cache_stats(&w)
		total_ns: i64 = 0
		sink: u64 = 0
		for bi in 0 ..< batch {
			NS.scoped_autoreleasepool()
			t0 := time.tick_now()
			err := rl.build_commands(&p, &w, &ed, opts)
			elapsed := time.tick_since(t0)
			if err != .None {
				fmt.eprintfln("warm_cache batch %d failed: %v", bi, err)
				return 2
			}
			total_ns += i64(elapsed)
			v := rl.view(&p)
			sink += u64(len(v.rows)) + u64(len(v.faces))
		}
		after := rl.eval_workspace_probe(&w)
		after_stats := rl.workspace_cache_stats(&w)
		v := rl.view(&p)
		dg := digest_view(v)
		fmt.printfln(
			"{{\"mode\":\"warm_cache\",\"corpus\":\"%s\",\"bytes\":%d,\"total16\":0,\"stops\":0,\"rows\":%d,\"warmup\":%d,\"batch\":%d,\"total_ns\":%d,\"per_iter_us\":%.3f,\"digest\":\"%016x\",\"sink\":%d,\"line_init\":%d,\"caret_boundaries\":%d,\"boundaries_freed\":%d,\"typesetter_create\":%d,\"line_full\":%d,\"line_range\":%d,\"shape_hits\":%d,\"layout_hits\":%d}}",
			corpus_name, len(text), len(v.rows),
			warmup, batch, total_ns, f64(total_ns) / (1000.0 * f64(batch)),
			dg, sink,
			after.line_init - before.line_init,
			after.caret_boundaries - before.caret_boundaries,
			after.boundaries_freed - before.boundaries_freed,
			after.typesetter_create - before.typesetter_create,
			after.line_full - before.line_full,
			after.line_range - before.line_range,
			after_stats.shape_hits - before_stats.shape_hits,
			after_stats.layout_hits - before_stats.layout_hits,
		)
		return 0
	}

	fmt.eprintfln("unknown mode: %s", mode)
	return 2
}

main :: proc() {
	if len(os.args) < 2 {
		fmt.eprintln("usage: runner parity DUMP PROBES | runner bench MODE CORPUS WARMUP BATCH")
		os.exit(2)
	}
	switch os.args[1] {
	case "parity":
		if len(os.args) != 4 {
			fmt.eprintfln("parity expected 4 args, got %d", len(os.args))
			os.exit(2)
		}
		os.exit(run_parity(os.args[2], os.args[3]))
	case "bench":
		if len(os.args) != 6 {
			fmt.eprintfln("bench expected 6 args, got %d", len(os.args))
			os.exit(2)
		}
		warmup, wok := strconv.parse_int(os.args[4], 10)
		batch, bok := strconv.parse_int(os.args[5], 10)
		if !wok || !bok || warmup < 1 || batch < 1 {
			fmt.eprintfln("bad bench warmup/batch: %q %q", os.args[4], os.args[5])
			os.exit(2)
		}
		os.exit(run_bench(os.args[2], os.args[3], warmup, batch))
	}
	fmt.eprintfln("unknown command: %s", os.args[1])
	os.exit(2)
}
'''

# ---------------------------------------------------------------------------
# Helpers


def fail(msg):
    log(f"FAIL: {msg}")
    raise SystemExit(msg)


def log(msg):
    print(msg, flush=True)
    with LOG.open("a") as f:
        f.write(msg + "\n")


def run(*args, expect_fail=False, env=None, cwd=None, timeout=1800):
    cmd = [str(a) for a in args]
    log("$ " + " ".join(cmd))
    merged = dict(BASE_ENV)
    if env:
        merged.update(env)
    proc = subprocess.run(
        cmd,
        cwd=str(cwd or ROOT),
        env=merged,
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        timeout=timeout,
    )
    if proc.stdout:
        out_text = proc.stdout
        if len(out_text) > 12000:
            head = out_text[:4000]
            tail = out_text[-4000:]
            log(head + f"\n... [truncated {len(out_text) - 8000} bytes] ...\n" + tail)
        else:
            log(out_text.rstrip("\n"))
    log(f"exit {proc.returncode}")
    if expect_fail:
        return proc
    if proc.returncode != 0:
        fail(f"command failed ({proc.returncode}): {' '.join(cmd)}")
    return proc


def sha256_file(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def snapshot_tree(root_dir):
    snap = {}
    for p in sorted(root_dir.rglob("*")):
        if p.is_file():
            snap[str(p.relative_to(ROOT))] = sha256_file(p)
    return snap


def make_isolated_rich_layout_tree(tree_dir, native_bytes=None, bridge_code=None):
    """Create an isolated scratch tree with symlinked sibling odin/* + vendor/ and copied odin/rich_layout/*.odin."""
    if tree_dir.exists():
        shutil.rmtree(tree_dir)
    (tree_dir / "odin").mkdir(parents=True)
    (tree_dir / "vendor").symlink_to(ROOT / "vendor")
    for sibling in (ROOT / "odin").iterdir():
        if sibling.is_dir() and sibling.name != LAYOUT.name:
            (tree_dir / "odin" / sibling.name).symlink_to(sibling)
    dst = tree_dir / "odin" / LAYOUT.name
    dst.mkdir(parents=True)
    for src in sorted((ROOT / LAYOUT).glob("*.odin")):
        if src.name.endswith("_test.odin"):
            continue
        text = src.read_text()
        if re.search(r"^\s*#\+test\b", text, re.M):
            continue
        shutil.copy2(src, dst / src.name)
    if native_bytes is not None:
        (dst / "native.odin").write_bytes(native_bytes)
    if bridge_code is not None:
        (dst / "boundary_eval_bridge.odin").write_text(bridge_code)
    return dst


def nearest_rank_p95(values):
    s = sorted(values)
    idx = max(0, math.ceil(0.95 * len(s)) - 1)
    return s[idx]


def median_val(values):
    s = sorted(values)
    n = len(s)
    if n % 2 == 1:
        return s[n // 2]
    return 0.5 * (s[n // 2 - 1] + s[n // 2])


# ---------------------------------------------------------------------------
# Gate stages


def stage_preflight():
    log("=== Stage 1: Preflight, Contract Digests, Package Boundary ===")
    for tool in ("odin", "quint", "mise", "git", "nm"):
        if shutil.which(tool, path=BASE_ENV.get("PATH")) is None:
            fail(f"missing required tool: {tool}")
    if not (ROOT / RAVEN).is_file() or not os.access(ROOT / RAVEN, os.X_OK):
        fail(f"missing executable {RAVEN}")

    qv = run("quint", "--version").stdout.strip()
    if "0.35.0" not in qv:
        fail(f"Quint 0.35.0 required, found: {qv}")
    cache = Path.home() / ".quint"
    if not any(cache.glob("rust-evaluator-*/quint_evaluator*")):
        fail(f"Quint Rust evaluator not cached under {cache}")

    lean_dir = Path(run("mise", "where", "github:leanprover/lean4").stdout.strip())
    lean_bin = lean_dir / "bin" / "lean"
    if not lean_bin.is_file():
        fail(f"pinned lean not found at {lean_bin}")
    lv = run(lean_bin, "--version").stdout.strip()
    if "4.36.0" not in lv:
        fail(f"Lean 4.36.0 required, found: {lv}")

    # Verify baseline revision exists locally (no network).
    run("git", "cat-file", "-e", f"{BASELINE_REV}:odin/rich_layout/native.odin")

    # Verify contract digests match .raven/caret-layout-contract.json if present.
    stamp = ROOT / ".raven/caret-layout-contract.json"
    if stamp.is_file():
        recorded = json.loads(stamp.read_text())
        for name in ("design.md", "proofs/BoundaryLayout.lean", "mapping.qnt"):
            actual = sha256_file(ROOT / PKG / name)
            if recorded.get(name) != actual:
                fail(f"contract hash mismatch for {name}: stamp={recorded.get(name)} actual={actual}")
        log("contract SHA-256 digests match .raven/caret-layout-contract.json")

    # Package boundary and vet check.
    deps_py = ".agents/skills/odin-package-design/scripts/deps.py"
    run(sys.executable, "-B", deps_py, LAYOUT, "--forbid-tests-under", "odin", "--forbid", "odin/rich_paint")
    run(
        sys.executable, "-B", deps_py, REPLAY,
        "--forbid-tests-under", "odin",
        "--require", LAYOUT,
        "--require", "vendor/raven/quint-odin",
    )
    run(sys.executable, "-B", ".agents/skills/odin-package-design/scripts/darwin_imports.py", LAYOUT)
    run("odin", "check", LAYOUT, "-no-entry-point", "-vet")
    return lean_bin


def stage_callpath_guard():
    log("=== Stage 2: Static + Dead-Stripped Binary Call-Path Guards ===")
    # Static check of production odin/rich_layout/*.odin.
    prod_files = []
    for src in sorted((ROOT / LAYOUT).glob("*.odin")):
        if src.name.endswith("_test.odin"):
            continue
        text = src.read_text()
        if re.search(r"^\s*#\+test\b", text, re.M):
            continue
        prod_files.append(src)
        code_only = re.sub(r"//.*", "", text)
        for forbidden in ("gt.line_init", "gt.line_destroy", "gt.line_stops"):
            if forbidden in code_only:
                fail(f"forbidden uniform shaping call {forbidden} in production file {src.name}")

    native_code = re.sub(r"//.*", "", (ROOT / LAYOUT / "native.odin").read_text())
    for required in (
        "gt.caret_boundaries",
        "native_segment_boundaries",
        "CTTypesetterCreateWithAttributedStringAndOptions",
        "CTTypesetterCreateLine",
    ):
        if required not in native_code:
            fail(f"missing required production symbol/proc {required} in native.odin")
    log(f"static guard passed across {len(prod_files)} production files")

    # Dead-stripped binary symbol guard on production build + build_commands.
    guard_tree = OUT / "guard" / "tree"
    guard_tree.mkdir(parents=True)
    (guard_tree / "odin").symlink_to(ROOT / "odin")
    (guard_tree / "vendor").symlink_to(ROOT / "vendor")
    guard_dir = guard_tree / "callpath"
    guard_dir.mkdir(parents=True)
    (guard_dir / "main.odin").write_text(CALLPATH_HARNESS)
    bin_path = OUT / "guard" / "callpath_bin"
    run(
        "odin", "build", guard_dir, "-o:minimal", "-vet", "-vet-packages:main",
        "-extra-linker-flags:-Wl,-dead_strip", f"-out:{bin_path}",
    )
    proc = run(bin_path)
    if "CALLPATH_OK" not in proc.stdout:
        fail("callpath binary did not print CALLPATH_OK")

    nm_out = run("nm", bin_path).stdout
    (OUT / "guard" / "symbols.txt").write_text(nm_out)
    for forbidden_pat in (
        r"gekko_text(?:::|\.)line_init\b",
        r"gekko_text(?:::|\.)line_destroy\b",
        r"gekko_text(?:::|\.)line_stops\b",
        r"\b_?CTLineCreateWithAttributedString\b",
    ):
        if re.search(forbidden_pat, nm_out):
            fail(f"dead-stripped production binary still links forbidden symbol matching: {forbidden_pat}")
    for required_sym in (
        "_gekko_text::caret_boundaries",
        "_CFStringGetRangeOfComposedCharactersAtIndex",
        "_CTTypesetterCreateLine",
        "_CTTypesetterCreateWithAttributedStringAndOptions",
    ):
        if required_sym not in nm_out:
            fail(f"dead-stripped production binary missing required symbol: {required_sym}")
    log("dead-stripped binary symbol guard passed (no gekko_text::line_init/destroy/stops or CTLineCreateWithAttributedString; caret_boundaries + CTTypesetter present)")


def stage_lean_vectors_and_mutation(lean_bin):
    log("=== Stage 3: Fresh Lean 4.36.0 Vectors & Clean->Mutated->Clean Projection Control ===")
    lean_out = OUT / "lean"
    olean_dir = lean_out / "olean"
    olean_dir.mkdir(parents=True)
    lean_env = {"LEAN_PATH": str(olean_dir)}

    run(
        lean_bin,
        f"--root={ROOT / PKG / 'proofs'}",
        "-DwarningAsError=true",
        "-o", olean_dir / "BoundaryLayout.olean",
        ROOT / LEAN_SRC,
        env=lean_env,
    )

    eval_lean = lean_out / "EvalVectors.lean"
    eval_lean.write_text(
        "import BoundaryLayout\n"
        "def encOpt : Option Nat -> String\n"
        "  | none => \"none\"\n"
        "  | some n => s!\"some:{n}\"\n"
        "def encScalars (s : String) : String :=\n"
        "  String.intercalate \",\" (s.toList.map (fun c => toString c.toNat))\n"
        "def main : IO Unit := do\n"
        "  for (s, ans) in BoundaryLayout.vectors do\n"
        "    let scalars := encScalars s\n"
        "    let cells := String.intercalate \",\" (ans.map encOpt)\n"
        "    IO.println s!\"VECTOR\\t{scalars}\\t{ans.length}\\t{cells}\"\n"
    )
    vec_stdout = run(lean_bin, "--run", eval_lean, env=lean_env).stdout
    vec_lines = [ln for ln in vec_stdout.splitlines() if ln.strip()]
    if len(vec_lines) != len(EXPECTED_LEAN_SCALARS):
        fail(f"expected {len(EXPECTED_LEAN_SCALARS)} Lean vector rows, got {len(vec_lines)}")
    seen = set()
    for idx, ln in enumerate(vec_lines):
        parts = ln.split("\t")
        if len(parts) != 4 or parts[0] != "VECTOR":
            fail(f"malformed Lean vector line {idx}: {ln}")
        if parts[1] != EXPECTED_LEAN_SCALARS[idx]:
            fail(f"Lean vector row {idx} scalars mismatch: want={EXPECTED_LEAN_SCALARS[idx]} got={parts[1]}")
        if parts[1] in seen:
            fail(f"duplicate Lean vector input: {parts[1]}")
        seen.add(parts[1])
        row_len = int(parts[2])
        cells = parts[3].split(",")
        if len(cells) != row_len or row_len < 2:
            fail(f"Lean vector row {idx} bad length {row_len} vs {len(cells)}")
        for cell in cells:
            if cell != "none" and not re.fullmatch(r"some:\d+", cell):
                fail(f"Lean vector row {idx} invalid cell token: {cell}")
        if cells[0] != "some:0" or cells[-1] != "none":
            fail(f"Lean vector row {idx} bad endpoints: first={cells[0]} last={cells[-1]}")

    vec_path = lean_out / "vectors.tsv"
    vec_path.write_text("\n".join(vec_lines) + "\n")
    log(f"fresh Lean 4.36.0 evaluated {len(vec_lines)} lossless vector rows -> {vec_path}")

    def build_and_run_vector_tree(name, mutate_proj=False):
        tree = OUT / "mutation" / name
        native_bytes = (ROOT / LAYOUT / "native.odin").read_bytes()
        if mutate_proj:
            src_text = native_bytes.decode("utf-8")
            old = (
                "\tif byte_to_unit(ns, offset) != unit {\n"
                "\t\treturn 0, false\n"
                "\t}\n"
                "\treturn offset, true\n"
            )
            new = (
                "\tif byte_to_unit(ns, offset) != unit {\n"
                "\t\treturn 0, false\n"
                "\t}\n"
                "\treturn unit, true\n"
            )
            if src_text.count(old) != 1:
                fail("projection mutation target not found exactly once in native.odin")
            native_bytes = src_text.replace(old, new, 1).encode("utf-8")
        make_isolated_rich_layout_tree(tree, native_bytes=native_bytes, bridge_code=VECTOR_BRIDGE)
        drv = tree / "driver"
        drv.mkdir(parents=True)
        (drv / "main.odin").write_text(VECTOR_DRIVER)
        bin_path = tree / "runner"
        # Clean compilation is required for BOTH clean and mutated trees.
        run("odin", "build", drv, "-vet", "-vet-packages:main", f"-out:{bin_path}")
        return run(bin_path, vec_path, expect_fail=mutate_proj)

    # Clean pass 1
    p1 = build_and_run_vector_tree("clean1", mutate_proj=False)
    if "LEAN_VECTORS_OK rows=8 " not in p1.stdout:
        fail("clean pass 1 did not confirm LEAN_VECTORS_OK rows=8")

    # Mutated pass (must compile cleanly, exit 1, and catch 日 at unit 1: some:3 vs some:1)
    pm = build_and_run_vector_tree("mutated", mutate_proj=True)
    if pm.returncode != 1:
        fail(f"projection mutation control expected exit 1, got {pm.returncode}")
    want_mismatch = "MISMATCH row=2 scalars=26085,128512,26412 unit=1 want=some:3 got=some:1"
    if want_mismatch not in pm.stdout:
        fail(f"projection mutation control missing expected mismatch line: {want_mismatch}")
    if "LEAN_VECTORS_FAILED " not in pm.stdout:
        fail("projection mutation control did not finish cleanly with LEAN_VECTORS_FAILED")

    # Clean pass 2
    p2 = build_and_run_vector_tree("clean2", mutate_proj=False)
    if "LEAN_VECTORS_OK rows=8 " not in p2.stdout:
        fail("clean pass 2 did not confirm LEAN_VECTORS_OK rows=8")
    log("clean -> mutated (日 unit 1: some:3 vs some:1) -> clean projection control passed")


def stage_quint_and_tamper():
    log("=== Stage 4: Quint retryTest, 100x60 Replay, and Tamper Negative Controls ===")
    qdir = OUT / "quint"
    qdir.mkdir(parents=True)

    # Build replay driver in debug and speed.
    replay_debug = qdir / "replay-debug"
    replay_speed = qdir / "replay-speed"
    run("odin", "build", REPLAY, "-debug", "-vet", "-vet-packages:main", f"-out:{replay_debug}")
    run("odin", "build", REPLAY, "-o:speed", "-vet", "-vet-packages:main", f"-out:{replay_speed}")

    # Run retryTest and emit ITF trace.
    run(
        "quint", "test", MODEL, "--backend", "rust", f"--seed={SEED}",
        "--out-itf", qdir / "{test}.itf.json",
    )
    retry_trace = qdir / "retryTest.itf.json"
    if not retry_trace.is_file():
        fail("retryTest.itf.json was not generated")
    retry_data = json.loads(retry_trace.read_text())
    if len(retry_data.get("states", [])) < 7:
        fail(f"retryTest trace unexpectedly short: {len(retry_data.get('states', []))} states")

    for bin_path in (replay_debug, replay_speed):
        p = run(bin_path, retry_trace)
        if "Replayed 1 traces" not in p.stdout:
            fail(f"{bin_path.name} did not replay retryTest")

    # Run 100x60 safe simulation and replay all 100 traces.
    sim = run(
        "quint", "run", MODEL, "--backend", "rust", "--invariant=safe",
        "--max-samples=100", "--n-traces=100", "--max-steps=60", f"--seed={SEED}",
        "--out-itf", qdir / "safe{seq}.itf.json",
    )
    if "[ok] No violation found" not in sim.stdout:
        fail("Quint safe simulation did not report [ok] No violation found")
    safe_traces = sorted(qdir.glob("safe*.itf.json"))
    if len(safe_traces) != 100:
        fail(f"expected 100 safe traces, got {len(safe_traces)}")
    for tr in safe_traces:
        if len(json.loads(tr.read_text()).get("states", [])) < 2:
            fail(f"trace {tr.name} has < 2 states")
    p100 = run(replay_speed, *safe_traces)
    if "Replayed 100 traces" not in p100.stdout:
        fail("replay-speed did not report Replayed 100 traces")

    # Replay tamper negative controls on retryTest.itf.json:
    # Step 1: cold build(true) -> error="Out_Of_Memory", cached=false
    # Step 2: cold build(false) -> error="None", cached=true, calls=1, lines=0, released=1, planBytes=[0,1,5,6]
    # Step 3: warm build(true) -> hit=true, calls=0
    def bump_itf_int(v):
        if isinstance(v, dict) and "#bigint" in v:
            return {"#bigint": str(int(v["#bigint"]) + 1)}
        return v + 1

    tamper_cases = [
        (1, "error", lambda _: "None"),
        (2, "cached", lambda v: not v),
        (2, "calls", bump_itf_int),
        (2, "lines", bump_itf_int),
        (2, "released", bump_itf_int),
        (2, "planBytes", lambda _: [
            {"#bigint": "0"}, {"#bigint": "1"}, {"#bigint": "4"}, {"#bigint": "6"}
        ]),
        (3, "hit", lambda v: not v),
    ]
    for step, field, mutator in tamper_cases:
        mutated = json.loads(json.dumps(retry_data))
        mutated["states"][step][field] = mutator(mutated["states"][step][field])
        tpath = qdir / f"tamper-s{step}-{field}.itf.json"
        tpath.write_text(json.dumps(mutated))
        proc = run(replay_speed, tpath, expect_fail=True)
        op_name = mutated["states"][step]["op"]
        want_hdr = f"{tpath} step {step} action {op_name} kind STATE_MISMATCH"
        want_fld = f"field {field}: expected "
        if proc.returncode != 1 or want_hdr not in proc.stdout or want_fld not in proc.stdout:
            fail(f"tamper control failed for step {step} field {field}: rc={proc.returncode}")

    # Bogus action rejection control.
    mutated = json.loads(json.dumps(retry_data))
    mutated["states"][2]["op"] = "bogus"
    tpath = qdir / "tamper-s2-op.itf.json"
    tpath.write_text(json.dumps(mutated))
    proc = run(replay_speed, tpath, expect_fail=True)
    want_hdr = f"{tpath} step 2 action bogus kind ACTION_REJECTED"
    if proc.returncode != 1 or want_hdr not in proc.stdout:
        fail(f"bogus action tamper control failed: rc={proc.returncode}")
    log(f"Quint retryTest, 100x60 safe replay, and {len(tamper_cases) + 1} tamper controls passed")


def build_parity_bench_binaries():
    pdir = OUT / "parity"
    pdir.mkdir(parents=True)

    baseline_native = subprocess.run(
        ["git", "show", f"{BASELINE_REV}:odin/rich_layout/native.odin"],
        cwd=str(ROOT), check=True, stdout=subprocess.PIPE,
    ).stdout
    new_native = (ROOT / LAYOUT / "native.odin").read_bytes()
    if baseline_native == new_native:
        fail("baseline native.odin matches current native.odin unexpectedly")

    (pdir / "baseline_native.sha256").write_text(hashlib.sha256(baseline_native).hexdigest() + "\n")
    (pdir / "new_native.sha256").write_text(hashlib.sha256(new_native).hexdigest() + "\n")

    runners = {}
    for label, nat_bytes in (("baseline", baseline_native), ("new", new_native)):
        tree = pdir / label
        make_isolated_rich_layout_tree(tree, native_bytes=nat_bytes, bridge_code=PARITY_BENCH_BRIDGE)
        drv = tree / "driver"
        drv.mkdir(parents=True)
        (drv / "main.odin").write_text(PARITY_BENCH_DRIVER)
        bin_path = pdir / f"{label}_runner"
        run("odin", "build", drv, "-o:speed", "-vet", "-vet-packages:main", f"-out:{bin_path}")
        runners[label] = bin_path
    return runners["baseline"], runners["new"]


def stage_semantic_parity(baseline_bin, new_bin):
    log("=== Stage 5: Full Semantic Parity vs Isolated 91708e1 Baseline ===")
    pdir = OUT / "parity"
    base_dump = pdir / "baseline_dump.txt"
    new_dump = pdir / "new_dump.txt"
    base_probes = pdir / "baseline_probes.json"
    new_probes = pdir / "new_probes.json"

    run(baseline_bin, "parity", base_dump, base_probes)
    run(new_bin, "parity", new_dump, new_probes)

    b_lines = base_dump.read_text().splitlines()
    n_lines = new_dump.read_text().splitlines()
    if b_lines != n_lines:
        for i in range(min(len(b_lines), len(n_lines))):
            if b_lines[i] != n_lines[i]:
                fail(f"parity mismatch at line {i + 1}:\n  baseline: {b_lines[i]}\n  new:      {n_lines[i]}")
        fail(f"parity dump line count mismatch: baseline={len(b_lines)} new={len(n_lines)}")

    bp = json.loads(base_probes.read_text())
    np = json.loads(new_probes.read_text())
    st = np["stats"]
    for key in ("saw_rtl", "saw_secondary", "saw_wrap", "saw_selection", "saw_marked", "saw_decorations", "saw_coincident_x"):
        if st[key] <= 0:
            fail(f"vacuous parity check: {key} == {st[key]}")
    if st["hit_queries"] < 100 or st["ime_queries"] < 10:
        fail(f"insufficient query coverage: hit={st['hit_queries']} ime={st['ime_queries']}")

    # Probe assertions on baseline vs new.
    if bp["workspace"]["line_init"] <= 0 or bp["segment"]["line_init"] <= 0:
        fail(f"baseline did not exercise gt.line_init: {bp}")
    if bp["workspace"]["caret_boundaries"] != 0 or bp["segment"]["caret_boundaries"] != 0:
        fail(f"baseline unexpectedly called caret_boundaries: {bp}")

    if np["workspace"]["line_init"] != 0 or np["segment"]["line_init"] != 0:
        fail(f"new path still called gt.line_init: {np}")
    if np["workspace"]["caret_boundaries"] <= 0 or np["segment"]["caret_boundaries"] <= 0:
        fail(f"new path did not call caret_boundaries: {np}")
    if np["workspace"]["boundaries_freed"] != np["workspace"]["caret_boundaries"]:
        fail(f"workspace boundaries_freed mismatch: {np['workspace']}")
    if np["segment"]["boundaries_freed"] != np["segment"]["caret_boundaries"]:
        fail(f"segment boundaries_freed mismatch: {np['segment']}")
    if np["workspace"]["line_full"] <= 0 or np["workspace"]["line_range"] <= 0:
        fail(f"styled line shaping missing on new path: {np['workspace']}")

    report = {
        "dump_lines": len(n_lines),
        "dump_sha256": sha256_file(new_dump),
        "baseline_probes": bp,
        "new_probes": np,
    }
    (pdir / "report.json").write_text(json.dumps(report, indent=2) + "\n")
    log(
        f"parity matched {len(n_lines)} canonical lines (sha256={report['dump_sha256'][:16]}), "
        f"stats={st}, new_ws_probes={np['workspace']}"
    )


def stage_paired_benchmarks(baseline_bin, new_bin):
    log(f"=== Stage 6: Paired Alternating -o:speed Benchmarks ({BENCH_PAIRS} pairs per corpus & mode) ===")
    bdir = OUT / "bench"
    bdir.mkdir(parents=True)

    configs = [
        ("first_pass", "ascii_long", 2, 3),
        ("first_pass", "japanese_long", 2, 5),
        ("cold_e2e", "ascii_long", 1, 2),
        ("cold_e2e", "japanese_long", 1, 3),
        ("warm_cache", "ascii_long", 5, 50),
        ("warm_cache", "japanese_long", 5, 50),
    ]

    summary = {"pairs": BENCH_PAIRS, "baseline_rev": BASELINE_REV, "series": {}}

    for mode, corpus, warmup, batch in configs:
        series_key = f"{mode}:{corpus}"
        pairs_data = []
        base_us = []
        new_us = []
        ref_digest = None

        for pair_idx in range(BENCH_PAIRS):
            order = ("baseline", "new") if (pair_idx % 2 == 0) else ("new", "baseline")
            rec = {}
            for side in order:
                bin_path = baseline_bin if side == "baseline" else new_bin
                proc = subprocess.run(
                    [str(bin_path), "bench", mode, corpus, str(warmup), str(batch)],
                    cwd=str(ROOT), env=BASE_ENV, text=True,
                    stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=600,
                )
                if proc.returncode != 0:
                    fail(f"bench {series_key} pair {pair_idx} {side} failed ({proc.returncode}): {proc.stdout}")
                lines = [ln for ln in proc.stdout.splitlines() if ln.strip()]
                if len(lines) != 1:
                    fail(f"bench {series_key} pair {pair_idx} {side} unexpected output: {proc.stdout}")
                rec[side] = json.loads(lines[0])

            # Require equal semantic output on EVERY pair.
            if rec["baseline"]["digest"] != rec["new"]["digest"]:
                fail(
                    f"bench semantic mismatch on {series_key} pair {pair_idx}: "
                    f"baseline={rec['baseline']['digest']} new={rec['new']['digest']}"
                )
            if ref_digest is None:
                ref_digest = rec["new"]["digest"]
            elif rec["new"]["digest"] != ref_digest:
                fail(f"non-deterministic digest within {series_key} pair {pair_idx}")

            # Probe invariants on every pair.
            if rec["new"]["line_init"] != 0:
                fail(f"new path called line_init on {series_key} pair {pair_idx}: {rec['new']}")
            if mode in ("first_pass", "cold_e2e"):
                if rec["baseline"]["line_init"] != batch:
                    fail(f"baseline line_init={rec['baseline']['line_init']} != batch {batch} on {series_key}")
                if rec["new"]["caret_boundaries"] != batch or rec["new"]["boundaries_freed"] != batch:
                    fail(f"new boundary counts mismatch on {series_key}: {rec['new']}")
            if mode == "cold_e2e":
                if rec["new"]["line_full"] != batch or rec["new"]["line_range"] <= 0:
                    fail(f"styled line shaping missing on {series_key}: {rec['new']}")
                if rec["new"]["rows"] < 5 or rec["baseline"]["rows"] != rec["new"]["rows"]:
                    fail(f"unexpected wrapped row count on {series_key}: base={rec['baseline']['rows']} new={rec['new']['rows']}")
            if mode == "warm_cache":
                if rec["new"]["caret_boundaries"] != 0 or rec["new"]["typesetter_create"] != 0:
                    fail(f"warm_cache performed shaping on {series_key}: {rec['new']}")
                if rec["new"]["shape_hits"] != batch or rec["new"]["layout_hits"] != batch:
                    fail(f"warm_cache did not hit cache on every iteration of {series_key}: {rec['new']}")

            base_us.append(rec["baseline"]["per_iter_us"])
            new_us.append(rec["new"]["per_iter_us"])
            pairs_data.append({
                "pair": pair_idx,
                "order": list(order),
                "baseline": rec["baseline"],
                "new": rec["new"],
            })

        b_med = median_val(base_us)
        n_med = median_val(new_us)
        b_p95 = nearest_rank_p95(base_us)
        n_p95 = nearest_rank_p95(new_us)
        med_ratio = n_med / b_med if b_med > 0 else 0.0
        p95_ratio = n_p95 / b_p95 if b_p95 > 0 else 0.0
        speedup = b_med / n_med if n_med > 0 else 0.0
        regressed = n_med > b_med

        entry = {
            "mode": mode,
            "corpus": corpus,
            "bytes": pairs_data[0]["new"]["bytes"],
            "total16": pairs_data[0]["new"]["total16"],
            "stops": pairs_data[0]["new"]["stops"],
            "rows": pairs_data[0]["new"]["rows"],
            "warmup": warmup,
            "batch": batch,
            "digest": ref_digest,
            "baseline_us": base_us,
            "new_us": new_us,
            "baseline_median_us": round(b_med, 3),
            "new_median_us": round(n_med, 3),
            "baseline_p95_us": round(b_p95, 3),
            "new_p95_us": round(n_p95, 3),
            "median_ratio_new_over_base": round(med_ratio, 4),
            "p95_ratio_new_over_base": round(p95_ratio, 4),
            "median_speedup_base_over_new": round(speedup, 4),
            "median_regressed": regressed,
            "pairs": pairs_data,
        }
        summary["series"][series_key] = entry
        note = " [REGRESSION RECORDED]" if regressed else ""
        log(
            f"BENCH {series_key:26s} bytes={entry['bytes']} rows={entry['rows']} "
            f"base_med={b_med:.1f}us new_med={n_med:.1f}us ratio={med_ratio:.4f}x "
            f"(speedup={speedup:.3f}x) base_p95={b_p95:.1f}us new_p95={n_p95:.1f}us "
            f"digest={ref_digest}{note}"
        )

    (bdir / "results.json").write_text(json.dumps(summary, indent=2) + "\n")

    # Required gates: first-pass median strictly improved on BOTH long ASCII and long Japanese.
    for corpus in ("ascii_long", "japanese_long"):
        s = summary["series"][f"first_pass:{corpus}"]
        if not (s["new_median_us"] < s["baseline_median_us"]):
            fail(
                f"first_pass median did not improve on {corpus}: "
                f"new={s['new_median_us']}us >= baseline={s['baseline_median_us']}us"
            )
    log("paired alternating benchmarks passed: zero disposable lines and lower first-pass median on both corpora")


# ---------------------------------------------------------------------------
# Entrypoint


def main():
    global OUT, LOG, BASE_ENV
    build_root = subprocess.run(
        [sys.executable, "-B", "scripts/odin_paths.py"],
        cwd=str(ROOT), check=True, text=True, stdout=subprocess.PIPE,
    ).stdout.strip()
    Path(build_root).mkdir(parents=True, exist_ok=True)
    run_dir = Path(tempfile.mkdtemp(prefix="run.", dir=build_root))

    if len(sys.argv) >= 2:
        OUT = Path(sys.argv[1]).resolve()
        OUT.mkdir(parents=True, exist_ok=True)
    else:
        (ROOT / ".raven").mkdir(exist_ok=True)
        OUT = Path(tempfile.mkdtemp(prefix="caret-layout-check.", dir=ROOT / ".raven")).resolve()

    LOG = OUT / "commands.log"
    BASE_ENV = {
        **os.environ,
        "TMPDIR": str(run_dir),
        "TMP": str(run_dir),
        "TEMP": str(run_dir),
    }

    try:
        log(f"evidence {OUT}")
        log(f"run_dir {run_dir}")
        before_snap = snapshot_tree(ROOT / LAYOUT)

        lean_bin = stage_preflight()
        stage_callpath_guard()
        stage_lean_vectors_and_mutation(lean_bin)
        stage_quint_and_tamper()
        baseline_bin, new_bin = build_parity_bench_binaries()
        stage_semantic_parity(baseline_bin, new_bin)
        stage_paired_benchmarks(baseline_bin, new_bin)

        after_snap = snapshot_tree(ROOT / LAYOUT)
        if before_snap != after_snap:
            fail("workspace odin/rich_layout changed during check.py execution")
        log("workspace SHA-256 identity confirmed unchanged")
        print("BOUNDARY_LAYOUT_OK", flush=True)
        with LOG.open("a") as f:
            f.write("BOUNDARY_LAYOUT_OK\n")
    finally:
        shutil.rmtree(run_dir, ignore_errors=True)


if __name__ == "__main__":
    main()
