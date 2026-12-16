#+build darwin
package main

// External consumer of the terminal view's public style mapping. It calls the production
// `row_ink` for every (hidden, bold, italic) combination and four payload classes, with an
// incoming alpha of zero and of one, and prints one keyed row per vector in the format of
// `Oracle.lean`. It reconstructs none of the results: RGB, alpha, flags and the omission
// decision are printed exactly as returned. Channel identity is checked by f32 bit pattern.
//
// Exercise a real session and shaped row without opening a window.

import "core:fmt"
import "core:os"
import "core:slice"
import "core:strings"
import term "../.."
import view "../../view"

PAYLOAD_X :: view.Rgba{0.25, 0.5, 0.75, 0}

bits :: proc(c: [4]f32) -> [3]u32 {
	return {transmute(u32)c[0], transmute(u32)c[1], transmute(u32)c[2]}
}

b2 :: proc(b: bool) -> string {
	return "1" if b else "0"
}

// Capture a prompt, edit it, and revalidate the row through the public API.
exercise_session :: proc() -> (ok: bool) {
	s: term.Session
	if term.session_init(&s, term.Config{cwd = "/", home = "/", generation = 1}) != .None {return}
	defer term.session_destroy(&s)
	term.session_set_focus(&s, true)
	v: view.View
	if !view.view_init(&v, &s) {return}
	defer if !view.view_destroy(&v) {ok = false}
	if !view.view_measure(&v) || view.view_rows(&v) == 0 {return}
	row := view.view_rows(&v) - 1
	if view.view_row_entry(&v, row) == nil {return}
	input := "日本語😀"
	status, err := term.session_insert_text(&s, input)
	if status != .Applied || err != .None || term.session_input(&s) != input {return}
	view.view_sync(&v)
	entry := view.view_row_entry(&v, row)
	if entry == nil || !entry.line_ok || !strings.has_suffix(entry.src, input) {return}
	return view.view_row_entry(&v, row) == entry
}

main :: proc() {
	if !exercise_session() {
		fmt.eprintln("FAIL session lifecycle")
		os.exit(1)
	}
	fmt.eprintln("session=ok")
	rows: [dynamic]string
	defer delete(rows)
	defer {for row in rows {delete(row)}}
	failures := 0
	vectors := 0
	for pass in 0 ..< 2 {
		in_alpha := f32(pass) // incoming alpha 0, then 1: it must never change the result
		payloads := [4]struct {
			name: string,
			rgb:  view.Rgba,
		}{{"fg", view.FG}, {"x", PAYLOAD_X}, {"black", {0, 0, 0, 0}}, {"white", {1, 1, 1, 0}}}
		for p in payloads {
			for h in 0 ..< 2 {
				for b in 0 ..< 2 {
					for i in 0 ..< 2 {
						ink := p.rgb
						ink.a = in_alpha
						s := view.Pen_Style {
							ink    = ink,
							hidden = h == 1,
							bold   = b == 1,
							italic = i == 1,
						}
						rgba, flags, omit := view.row_ink(s)
						if bits(rgba) != bits(ink) {
							fmt.eprintfln("FAIL channel identity %s h=%d b=%d i=%d", p.name, h, b, i)
							failures += 1
						}
						row := fmt.aprintf(
							"%d%d%d.%s %d %d %s %d %d %d",
							h,
							b,
							i,
							p.name,
							int(rgba.a),
							int(transmute(u8)flags),
							b2(omit),
							bits(rgba)[0], bits(rgba)[1], bits(rgba)[2],
						)
						if transmute(u32)rgba.a != 0 && rgba.a != 1 {
							fmt.eprintfln("FAIL non-binary alpha %v for %s", rgba.a, row)
							failures += 1
						}
						if pass == 0 {
							append(&rows, row)
						} else {
							defer delete(row)
							idx := vectors % len(rows)
							if rows[idx] != row {
								fmt.eprintfln("FAIL incoming alpha changed the result: %s vs %s", rows[idx], row)
								failures += 1
							}
						}
						vectors += 1
					}
				}
			}
		}
	}
	slice.sort(rows[:])
	for r in rows {
		fmt.println(r)
	}
	fmt.eprintfln("vectors=%d failures=%d", vectors, failures)
	if failures != 0 || vectors != 64 {
		os.exit(1)
	}
}
