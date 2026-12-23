package main

// Row generator for the five seeded families of crates/emaki-core/tests/lean_oracle.rs
// at 6937479 that have no other Lean executable: format, vim, diff, rich and canvas.
// The hop and decor rows of its hop_decor module are in hop_decor.odin.
//
//   core-oracle FAMILY
//
// Every family replays the same xorshift64 stream as the Rust test. The seed is
// 0x0123456789abcdef and advances once per case, in case order. The format
// family advances it once per generated scalar instead. Each line printed is
// `input TAB output`. The input is the Lean grammar of proofs/Main.lean at the
// pin and the output comes from the production Odin package under test. Nothing
// in this file computes an expected value. check.sh feeds the inputs to Lean
// and diffs the outputs.

import "core:fmt"
import "core:math"
import "core:os"
import "core:strings"
import "../../odin/diff"
import "../../odin/document"
import "../../odin/drawing"
import emaki_format "../../odin/format"
import "../../odin/rich"
import "../../odin/vim"

SEED :: u64(0x0123_4567_89ab_cdef)

// Case counts of the Rust test, checked again by check.sh.
FORMAT_CASES :: 2 + 200
VIM_CASES :: 206
DIFF_CASES :: 204
RICH_CASES :: 204
CANVAS_CASES :: 240

// One xorshift64 step with the shifts of the Rust test.
advance :: proc(seed: ^u64) {
	seed^ ~= seed^ << 13
	seed^ ~= seed^ >> 7
	seed^ ~= seed^ << 17
}

// An f32 that must hold a whole number, as every value of these families does.
whole :: proc(x: f32) -> int {
	n := int(x)
	ensure(f32(n) == x, "oracle value is not a whole number")
	return n
}

// `count scalar...` as in `encode` of the Rust test.
encode :: proc(text: string) -> string {
	b := strings.builder_make(context.temp_allocator)
	n := 0
	for _ in text {
		n += 1
	}
	fmt.sbprintf(&b, "%d", n)
	for r in text {
		fmt.sbprintf(&b, " %d", int(r))
	}
	return strings.to_string(b)
}

row :: proc(input, output: string) {
	fmt.printf("%s\t%s\n", input, output)
	free_all(context.temp_allocator)
}

run_format :: proc() {
	alphabet := [?]rune{'a', ' ', '\t', '漢', '😀', '￼'}
	seed := SEED
	// The texts outlive the per row reset of the temporary allocator.
	texts := make([dynamic]string)
	defer delete(texts)
	append(&texts, "", "漢😀￼ \t")
	for _ in 0 ..< 200 {
		b := strings.builder_make(context.temp_allocator)
		// The Rust range is evaluated once, before the stream advances.
		length := uint(seed) % 24
		for _ in 0 ..< length {
			advance(&seed)
			strings.write_rune(&b, alphabet[uint(seed) % len(alphabet)])
		}
		seed += 1
		append(&texts, strings.clone(strings.to_string(b)))
		free_all(context.temp_allocator)
	}
	ensure(len(texts) == FORMAT_CASES)
	for text in texts {
		out, diag := emaki_format.format_document(.PlainText, text, context.allocator)
		ensure(diag.status == .None, "plain text formatting failed")
		defer emaki_format.output_destroy(&out)
		row(encode(text), encode(emaki_format.output_string(&out)))
	}
}

mode_code :: proc(m: vim.Mode) -> int {
	switch m {
	case .Normal: return 0
	case .Insert: return 1
	case .Replace: return 2
	case .Visual: return 3
	case .Visual_Line: return 4
	case .Operator_Pending: return 5
	}
	panic("unknown vim mode")
}

shape_code :: proc(s: vim.Cursor_Shape) -> int {
	switch s {
	case .Bar: return 0
	case .Block: return 1
	case .Underline: return 2
	}
	panic("unknown cursor shape")
}

// `mode pending` as the Rust `encode_state` prints a snapshot.
vim_state :: proc(c: ^vim.Controller) -> string {
	snap := vim.snapshot(c)
	return fmt.tprintf("%d %d", mode_code(snap.mode), 1 if len(snap.pending) > 0 else 0)
}

run_vim :: proc() {
	// Keys that reach each mode from a fresh controller. Replace is not reached,
	// as in the Rust test, so mode 2 starts from normal.
	keys := [?]string{"", "i", "R", "v", "V", "d"}
	seed := SEED
	for i in 0 ..< VIM_CASES {
		advance(&seed)
		m := i % len(keys)
		col := uint(seed % 100)
		line_len := uint(0) if i < 6 else uint((seed >> 8) % 100)
		shape := shape_code(vim.mode_cursor_shape(vim.Mode(m)))

		doc: document.Document
		ensure(document.document_init(&doc, "abc") == .None)
		defer document.document_destroy(&doc)
		ctl: vim.Controller
		ensure(vim.controller_init(&ctl) == .None)
		defer vim.controller_destroy(&ctl)
		if m != 0 && m != 2 {
			consumed, _, err := vim.handle_key(&ctl, keys[m], false, &doc, document.Selection{})
			ensure(consumed && err == .None, "key did not reach the mode")
			ensure(mode_code(vim.mode(&ctl)) == m, "controller is in the wrong mode")
		}
		escaped: vim.Controller
		ensure(vim.controller_clone(&escaped, &ctl) == .None)
		defer vim.controller_destroy(&escaped)
		vim.handle_escape(&escaped)
		vim.blur(&ctl)
		row(
			fmt.tprintf("%d %d %d", m, col, line_len),
			fmt.tprintf("%d %d %s %s", shape, vim.clamp_normal_col(col, line_len), vim_state(&escaped), vim_state(&ctl)),
		)
	}
}

run_diff :: proc() {
	seed := SEED
	for i in 0 ..< DIFF_CASES {
		advance(&seed)
		v: [4]uint
		if i != 0 {
			v = {uint(seed) % 30, uint(seed >> 8) % 30, uint(seed >> 16) % 30, uint(seed >> 24) % 30}
		}
		source_head := v[0] if i % 2 == 0 else v[3]
		a := diff.align_hunk(diff.Hunk{u64(v[0]), u64(v[1]), u64(v[2]), u64(source_head)})
		ops := [?]diff.Diff_Op(uint){{.Equal, v[0]}, {.Delete, v[1]}, {.Insert, v[2]}}
		source := [?]uint{source_head, v[1]}
		values, status := diff.apply_diff(uint, ops[:], source[:], context.temp_allocator)
		result := "0"
		switch status {
		case .Ok:
			b := strings.builder_make(context.temp_allocator)
			fmt.sbprintf(&b, "1 %d", len(values))
			for x in values {
				fmt.sbprintf(&b, " %d", x)
			}
			result = strings.to_string(b)
		case .Invalid_Script:
		case .Limit_Exceeded, .Overflow, .Allocation_Failed:
			panic("apply_diff failed for a reason other than a mismatched script")
		}
		row(
			fmt.tprintf("%d %d %d %d", v[0], v[1], v[2], source_head),
			fmt.tprintf("%d %d %d %d %d %s", a.paired, a.removed, a.added, a.a_fillers, a.b_fillers, result),
		)
	}
}

run_rich :: proc() {
	seed := SEED
	for i in 0 ..< RICH_CASES {
		advance(&seed)
		v: [7]uint
		if i != 0 {
			v = {
				uint(seed) % 15000,
				uint(seed >> 9) % 15000,
				uint(seed >> 18) % 15000,
				uint(seed >> 27) % 6000,
				uint(seed >> 36) % 6000,
				uint(seed >> 44) % 6000,
				uint(seed >> 52) % 20,
			}
		}
		m := rich.clamp_metrics(f32(v[0]), f32(v[1]), f32(v[2]))
		l := rich.clamp_block(
			rich.Block_Layout{indent = f32(v[3]), space_before = f32(v[4]), space_after = f32(v[5]), heading_level = u8(v[6])},
		)
		edit := document.edit_make(min(v[0] % 5, v[1] % 5), max(v[0] % 5, v[1] % 5), "x")
		span := rich.Rich_Span{from = min(v[2] % 5, v[3] % 5), to = max(v[2] % 5, v[3] % 5), inclusive = v[6] % 2 == 1}
		mapped, keep, err := rich.map_span(span, edit)
		ensure(err == .None, "span mapping failed")
		result := fmt.tprintf("1 %d %d", mapped.from, mapped.to) if keep else "0"
		row(
			fmt.tprintf("%d %d %d %d %d %d %d", v[0], v[1], v[2], v[3], v[4], v[5], v[6]),
			fmt.tprintf(
				"%d %d %d %d %d %d %d %s",
				whole(m.width),
				whole(m.height),
				whole(m.ascent),
				whole(l.indent),
				whole(l.space_before),
				whole(l.space_after),
				l.heading_level,
				result,
			),
		)
	}
}

run_canvas :: proc() {
	seed := SEED
	for i in 0 ..< CANVAS_CASES {
		advance(&seed)
		v: [6]i32
		if i == 0 {
			v = {0, 0, 10, 10, 12, 5}
		} else {
			for j in 0 ..< 6 {
				v[j] = i32((seed >> uint(j * 9)) % 41) - 20
			}
		}
		a := drawing.Pt{f32(v[0]), f32(v[1])}
		b := drawing.Pt{f32(v[2]), f32(v[3])}
		bounds, bounds_ok := drawing.bbox_from_corners(a, b)
		ensure(bounds_ok)

		doc: drawing.Canvas_Doc
		ensure(drawing.canvas_init(&doc, 1, "test") == .None)
		defer drawing.canvas_destroy(&doc)
		_, add_err := drawing.add_shape(&doc, drawing.Rect{a, b}, {})
		ensure(add_err == .None)
		point := drawing.Pt{f32(v[4]), f32(v[5])}
		hit := drawing.hit_test(&doc, point)

		zooms := [?]int{0, 100, 500}
		zoom := zooms[i % len(zooms)]
		camera := drawing.Canvas_Camera{pan_x = a.x, pan_y = a.y, zoom = 1}
		world, world_ok := drawing.screen_to_world(camera, point)
		screen, screen_ok := drawing.world_to_screen(camera, point)
		ensure(world_ok && screen_ok)
		ensure(drawing.set_zoom(&camera, f32(zoom) / 100) == .None)
		row(
			fmt.tprintf("%d %d %d %d %d %d %d", v[0], v[1], v[2], v[3], v[4], v[5], zoom),
			fmt.tprintf(
				"%d %d %d %d %d %d %d %d %d %d",
				whole(bounds.min_x),
				whole(bounds.min_y),
				whole(bounds.max_x),
				whole(bounds.max_y),
				hit.value if hit.present else 0,
				int(math.round(camera.zoom * 100)),
				whole(world.x),
				whole(world.y),
				whole(screen.x),
				whole(screen.y),
			),
		)
	}
}

main :: proc() {
	if len(os.args) != 2 {
		fmt.eprintln("usage: core-oracle format|vim|diff|rich|canvas|hop|decor")
		os.exit(2)
	}
	switch os.args[1] {
	case "format": run_format()
	case "vim": run_vim()
	case "diff": run_diff()
	case "rich": run_rich()
	case "canvas": run_canvas()
	case "hop": run_hop()
	case "decor": run_decor()
	case:
		fmt.eprintln("unknown family", os.args[1])
		os.exit(2)
	}
}
