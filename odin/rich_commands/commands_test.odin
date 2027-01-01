#+test
package rich_commands

// Core tests: Rust parity (commands.rs, history_tests.rs, stack_rules.rs, the
// RichHistory test in rich_editor.rs and the input.rs tests), editor-engine
// differential parity, Japanese and supplementary-scalar offsets, formatting,
// IME, canvas persistence and ownership (borrowed input, failing allocator,
// allocation cost). See tests.md in implementation.md.

import "base:runtime"
import "core:strings"
import "core:testing"
import codec "../rich_codec"
import document "../document"
import drawing "../drawing"
import editor "../editor"
import rich "../rich"

// ---------------------------------------------------------------------------
// Helpers

Fail_State :: struct {
	backing: runtime.Allocator,
	count:   int,
	bytes:   int,
	fail_at: int, // 0 = never fail; else the allocation ordinal that fails
	refused: runtime.Source_Code_Location, // the caller of the last refused allocation
}

fail_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	runtime.Allocator_Error,
) {
	fs := (^Fail_State)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		fs.count += 1
		fs.bytes += size
		if fs.fail_at != 0 && fs.count == fs.fail_at {
			fs.refused = loc
			return nil, .Out_Of_Memory
		}
	}
	return fs.backing.procedure(fs.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

fail_allocator :: proc(fs: ^Fail_State) -> runtime.Allocator {
	return runtime.Allocator{fail_proc, fs}
}

done :: proc(applied: bool, err: Error) -> bool {
	return applied && err == .None
}

rejected :: proc(applied: bool, err: Error) -> bool {
	return !applied && err == .None
}

setup :: proc(t: ^testing.T, c: ^Rich_Commands, value: string, allocator := context.allocator) -> bool {
	return testing.expect_value(t, init(c, value, nil, allocator), Error.None)
}

cursor :: proc(c: ^Rich_Commands, at: uint) {
	set_selection(c, document.selection_cursor(at))
}

select_all :: proc(c: ^Rich_Commands) {
	set_selection(c, document.Selection{0, uint(len(text(c)))})
}

image :: proc(src, alt: string) -> rich.Media_Kind {
	return rich.Image{src, alt}
}

some :: proc(v: $T) -> rich.Opt(T) {
	return rich.Opt(T){true, v}
}

// Encodes the controller and decodes the result; returns the saved canvas count
// and the first saved canvas ID.
saved_canvases :: proc(t: ^testing.T, c: ^Rich_Commands) -> (count: int, first: u64) {
	enc: codec.Encoded
	defer codec.encoded_destroy(&enc)
	if !testing.expect(t, to_json(c, &enc).code == .None) {
		return -1, 0
	}
	env: codec.Doc_Envelope
	defer codec.destroy(&env)
	if !testing.expect(t, codec.decode(&env, codec.json(&enc)).code == .None) {
		return -1, 0
	}
	view := codec.view(&env)
	if len(view.canvases) > 0 {
		first = view.canvases[0].id
	}
	return len(view.canvases), first
}

anchors_ok :: proc(c: ^Rich_Commands) -> bool {
	body := text(c)
	markers := 0
	for r in body {
		if r == rich.OBJECT_REPLACEMENT_CHAR {
			markers += 1
		}
	}
	if markers != len(elements(c)) {
		return false
	}
	for item in elements(c) {
		if item.pos + 3 > uint(len(body)) || body[item.pos:item.pos + 3] != rich.PLACEHOLDER {
			return false
		}
	}
	return true
}

align_of_line :: proc(c: ^Rich_Commands, line: uint) -> rich.Block_Align {
	return block(c, line).align
}

// ---------------------------------------------------------------------------
// Rust: rich_editor.rs push detection

@(test)
test_push_detection :: proc(t: ^testing.T) {
	change := document.Edit{0, 0, "X"}
	testing.expect(t, edit_pushes_history(true, true, change))
	testing.expect(t, !edit_pushes_history(false, true, change))
	testing.expect(t, !edit_pushes_history(true, false, change))
	testing.expect(t, !edit_pushes_history(true, true, document.Edit{0, 0, ""}))
	testing.expect(t, edit_pushes_history(true, true, document.Edit{0, 1, ""}))
	testing.expect(t, edit_pushes_history(true, true, document.Edit{1, 1, "a"}))
}

@(test)
test_ordered_history_text_then_format :: proc(t: ^testing.T) {
	c: Rich_Commands
	if !setup(t, &c, "abc") {return}
	defer destroy(&c)
	testing.expect(t, done(insert(&c, "X")))
	testing.expect(t, done(set_block_align(&c, .Center)))
	testing.expect(t, done(undo(&c)))
	testing.expect(t, align_of_line(&c, 0) == .Left)
	testing.expect(t, text(&c) == "Xabc")
	testing.expect(t, done(undo(&c)))
	testing.expect(t, text(&c) == "abc")
	testing.expect(t, done(redo(&c)))
	testing.expect(t, done(redo(&c)))
	testing.expect(t, align_of_line(&c, 0) == .Center)
	testing.expect(t, text(&c) == "Xabc")
	testing.expect(t, rejected(redo(&c)))
}

// ---------------------------------------------------------------------------
// Rust: commands.rs

@(test)
test_cross_block_image_delete_undo_and_roundtrip :: proc(t: ^testing.T) {
	c, copy_c: Rich_Commands
	if !setup(t, &c, "Hello\nWorld") {return}
	defer destroy(&c)
	if !setup(t, &copy_c, "") {return}
	defer destroy(&copy_c)
	cursor(&c, 5)
	testing.expect(t, done(insert_element(&c, image("a", "b"))))
	testing.expect(t, elements(&c)[0].pos == 5)
	enc: codec.Encoded
	defer codec.encoded_destroy(&enc)
	testing.expect(t, to_json(&c, &enc).code == .None)
	testing.expect(t, load_json(&copy_c, codec.json(&enc)).code == .None)
	testing.expect(t, text(&copy_c) == text(&c))
	testing.expect(t, len(elements(&copy_c)) == 1 && elements(&copy_c)[0] == elements(&c)[0])
	select_all(&c)
	testing.expect(t, done(insert(&c, "")))
	testing.expect(t, len(elements(&c)) == 0)
	testing.expect(t, done(undo(&c)))
	testing.expect(t, elements(&c)[0].pos == 5)
	testing.expect(t, text(&c) == "Hello" + rich.PLACEHOLDER + "\nWorld")
	testing.expect(t, done(redo(&c)))
	testing.expect(t, len(elements(&c)) == 0)
}

@(test)
test_canvas_persistence_follows_anchor_undo_and_redo :: proc(t: ^testing.T) {
	c: Rich_Commands
	if !setup(t, &c, "abc") {return}
	defer destroy(&c)
	cursor(&c, 1)
	testing.expect(t, done(insert_element(&c, rich.Canvas{42, "Sketch"})))
	sketch: drawing.Canvas_Doc
	testing.expect(t, drawing.canvas_init(&sketch, 42, "Sketch") == .None)
	defer drawing.canvas_destroy(&sketch)
	testing.expect(t, append_canvas(&c, &sketch) == .None)
	n, first := saved_canvases(t, &c)
	testing.expect(t, n == 1 && first == 42)
	testing.expect(t, done(undo(&c)))
	n, _ = saved_canvases(t, &c)
	testing.expect(t, n == 0)
	testing.expect(t, done(redo(&c)))
	n, first = saved_canvases(t, &c)
	testing.expect(t, n == 1 && first == 42)
	select_all(&c)
	testing.expect(t, done(insert(&c, "")))
	n, _ = saved_canvases(t, &c)
	testing.expect(t, n == 0)
	testing.expect(t, len(canvases(&c)) == 1) // the pool is never purged
	testing.expect(t, done(undo(&c)))
	n, first = saved_canvases(t, &c)
	testing.expect(t, n == 1 && first == 42)
	testing.expect(t, len(elements(&c)) == 1)
}

@(test)
test_image_undo_and_mixed_history_divergence :: proc(t: ^testing.T) {
	c: Rich_Commands
	if !setup(t, &c, "one\ntwo") {return}
	defer destroy(&c)
	cursor(&c, 1)
	testing.expect(t, done(insert_element(&c, image("image", ""))))
	testing.expect(t, done(undo(&c)))
	testing.expect(t, text(&c) == "one\ntwo")
	testing.expect(t, len(elements(&c)) == 0)
	testing.expect(t, done(insert(&c, "X")))
	testing.expect(t, history(&c).core_redo == 0)
	testing.expect(t, rejected(redo(&c)))
	set_selection(&c, document.Selection{5, 8})
	testing.expect(t, done(toggle_style(&c, .Bold)))
	testing.expect(t, done(set_block_align(&c, .Center)))
	testing.expect(t, done(undo(&c)))
	testing.expect(t, align_of_line(&c, 1) == .Left)
	testing.expect(t, len(spans(&c)) == 1)
	testing.expect(t, done(undo(&c)))
	testing.expect(t, len(spans(&c)) == 0)
	testing.expect(t, done(undo(&c)))
	// The third undo reverts the X insertion.
	testing.expect(t, text(&c) == "one\ntwo")
	testing.expect(t, done(redo(&c)))
	testing.expect(t, done(redo(&c)))
	testing.expect(t, done(redo(&c)))
	testing.expect(t, align_of_line(&c, 1) == .Center)
	testing.expect(t, done(undo(&c)))
	testing.expect(t, done(undo(&c)))
	cursor(&c, 0)
	testing.expect(t, done(insert(&c, "Y")))
	testing.expect(t, rejected(redo(&c)))
	testing.expect(t, history(&c).core_redo == 0 && history(&c).redo == 0)
}

@(test)
test_style_shifts_and_ime_keeps_anchor :: proc(t: ^testing.T) {
	c, copy_c: Rich_Commands
	if !setup(t, &c, "AB") {return}
	defer destroy(&c)
	if !setup(t, &copy_c, "") {return}
	defer destroy(&copy_c)
	cursor(&c, 1)
	testing.expect(t, done(insert_element(&c, image("a", "b"))))
	testing.expect(t, anchors_ok(&c))
	set_selection(&c, document.Selection{4, 5})
	testing.expect(t, done(toggle_style(&c, .Bold)))
	testing.expect(t, anchors_ok(&c))
	cursor(&c, 0)
	testing.expect(t, done(replace_ime(&c, {}, "x", .Mark)))
	testing.expect(t, anchors_ok(&c))
	testing.expect(t, elements(&c)[0].pos == 2)
	testing.expect(t, spans(&c)[0].from == 5)
	enc: codec.Encoded
	defer codec.encoded_destroy(&enc)
	testing.expect(t, to_json(&c, &enc).code == .None)
	testing.expect(t, load_json(&copy_c, codec.json(&enc)).code == .None)
	testing.expect(t, text(&copy_c) == text(&c))
	testing.expect(t, len(spans(&copy_c)) == 1 && spans(&copy_c)[0] == spans(&c)[0])
	testing.expect(t, elements(&copy_c)[0] == elements(&c)[0])
	testing.expect(t, anchors_ok(&copy_c))
	// Commit the identical text: a nonempty replacement still pushes history.
	testing.expect(t, done(replace_ime(&c, {}, "x", .Commit)))
	testing.expect(t, anchors_ok(&c))
	depth := history(&c).core_undo
	body := strings.clone(text(&c))
	defer delete(body)
	rev := revision(&c)
	unmark_text(&c)
	testing.expect(t, history(&c).core_undo == depth && text(&c) == body && revision(&c) == rev)
	testing.expect(t, anchors_ok(&c))
	testing.expect(t, done(undo(&c)))
	testing.expect(t, anchors_ok(&c))
	testing.expect(t, done(undo(&c)))
	testing.expect(t, anchors_ok(&c))
	testing.expect(t, text(&c) == "A" + rich.PLACEHOLDER + "B")
	testing.expect(t, elements(&c)[0].pos == 1)
	testing.expect(t, done(undo(&c)))
	testing.expect(t, anchors_ok(&c))
	testing.expect(t, len(spans(&c)) == 0)
	for _ in 0 ..< 3 {
		testing.expect(t, done(redo(&c)))
		testing.expect(t, anchors_ok(&c))
	}
	testing.expect(t, elements(&c)[0].pos == 2)
	testing.expect(t, spans(&c)[0].bold == some(true))
}

// ---------------------------------------------------------------------------
// Rust: history_tests.rs

@(test)
test_same_cost_eviction_keeps_latest_snapshot :: proc(t: ^testing.T) {
	c: Rich_Commands
	testing.expect_value(t, init_with_budget(&c, "abcdefgh", nil, 160, context.allocator), Error.None)
	defer destroy(&c)
	set_selection(&c, document.Selection{0, 3})
	testing.expect(t, done(insert_element(&c, image("image", ""))))
	testing.expect(t, text(&c) == rich.PLACEHOLDER + "defgh")
	testing.expect(t, len(elements(&c)) == 1)
	set_selection(&c, document.Selection{0, 3})
	testing.expect(t, done(insert(&c, "abc")))
	testing.expect(t, text(&c) == "abcdefgh")
	testing.expect(t, len(elements(&c)) == 0)
	h := history(&c)
	testing.expect(t, h.core_undo == 1 && h.core_bytes == 144)
	set_selection(&c, document.Selection{7, 8})
	testing.expect(t, done(insert(&c, "X")))
	h = history(&c)
	testing.expect(t, h.core_undo == 1 && h.core_bytes == 144 && h.undo_text == 1 && h.reduced)
	testing.expect(t, done(undo(&c)))
	testing.expect(t, text(&c) == "abcdefgh" && len(elements(&c)) == 0)
	testing.expect(t, rejected(undo(&c)))
	testing.expect(t, text(&c) == "abcdefgh" && len(elements(&c)) == 0)
	testing.expect(t, done(redo(&c)))
	testing.expect(t, text(&c) == "abcdefgX")
	testing.expect(t, done(undo(&c)))
	testing.expect(t, text(&c) == "abcdefgh" && len(elements(&c)) == 0)
}

@(test)
test_formatting_clears_rich_redo_without_replaying_core_redo :: proc(t: ^testing.T) {
	c: Rich_Commands
	if !setup(t, &c, "word") {return}
	defer destroy(&c)
	testing.expect(t, done(insert(&c, "X")))
	testing.expect(t, done(undo(&c)))
	testing.expect(t, history(&c).core_redo == 1)
	testing.expect(t, done(set_block_align(&c, .Center)))
	testing.expect(t, history(&c).redo == 0)
	testing.expect(t, rejected(redo(&c)))
	testing.expect(t, text(&c) == "word")
	testing.expect(t, history(&c).core_redo == 1) // stale and unreachable
}

@(test)
test_rich_history_caps_format_entries_and_evicts_oldest :: proc(t: ^testing.T) {
	c: Rich_Commands
	if !setup(t, &c, "a") {return}
	defer destroy(&c)
	aligns := [3]rich.Block_Align{.Center, .Right, .Justify}
	for i in 0 ..< RICH_HISTORY_MAX_ENTRIES + 1 {
		testing.expect(t, done(set_block_align(&c, aligns[i % 3])))
	}
	testing.expect(t, history(&c).undo == RICH_HISTORY_MAX_ENTRIES)
	for _ in 0 ..< RICH_HISTORY_MAX_ENTRIES {
		testing.expect(t, done(undo(&c)))
	}
	// The first push (Center) was evicted, so its result is what undo reaches.
	testing.expect(t, align_of_line(&c, 0) == .Center)
	testing.expect(t, rejected(undo(&c)))
	testing.expect(t, revision(&c) == 0)
}

@(test)
test_leading_formats_are_trimmed_with_unreachable_text :: proc(t: ^testing.T) {
	c: Rich_Commands
	testing.expect_value(t, init_with_budget(&c, "abc", nil, 0, context.allocator), Error.None)
	defer destroy(&c)
	testing.expect(t, done(set_block_align(&c, .Center)))
	testing.expect(t, done(set_block_align(&c, .Right)))
	testing.expect(t, history(&c).undo == 2)
	testing.expect(t, done(insert(&c, "Z"))) // core entry exceeds the budget at once
	h := history(&c)
	testing.expect(t, text(&c) == "Zabc" && revision(&c) == 1)
	testing.expect(t, h.core_undo == 0 && h.undo == 0 && h.reduced)
	testing.expect(t, rejected(undo(&c)))
}

@(test)
test_mixed_cap_keeps_newest_text_entries :: proc(t: ^testing.T) {
	c: Rich_Commands
	if !setup(t, &c, "") {return}
	defer destroy(&c)
	for _ in 0 ..< RICH_HISTORY_MAX_ENTRIES - 1 {
		testing.expect(t, done(set_block_align(&c, .Center)))
	}
	for _ in 0 ..< 5 {
		testing.expect(t, done(insert(&c, "a")))
	}
	h := history(&c)
	testing.expect(t, h.undo == RICH_HISTORY_MAX_ENTRIES && h.undo_text == 5 && h.core_undo == 5)
	for _ in 0 ..< 5 {
		testing.expect(t, done(undo(&c)))
	}
	testing.expect(t, text(&c) == "")
}

@(test)
test_oversized_newest_entry_commits_and_loses_history :: proc(t: ^testing.T) {
	c: Rich_Commands
	testing.expect_value(t, init_with_budget(&c, "", nil, 200, context.allocator), Error.None)
	defer destroy(&c)
	testing.expect(t, done(insert(&c, "ab"))) // 128 + 0 + 2
	big := strings.repeat("x", 300)
	defer delete(big)
	testing.expect(t, done(insert(&c, big)))
	h := history(&c)
	testing.expect(t, uint(len(text(&c))) == 302 && h.core_undo == 0 && h.undo == 0 && h.reduced)
	testing.expect(t, rejected(undo(&c)))
}

@(test)
test_two_typed_inserts_take_two_undos :: proc(t: ^testing.T) {
	c: Rich_Commands
	if !setup(t, &c, "") {return}
	defer destroy(&c)
	testing.expect(t, done(insert(&c, "a")))
	testing.expect(t, done(insert(&c, "b")))
	testing.expect(t, text(&c) == "ab" && history(&c).core_undo == 2)
	testing.expect(t, done(undo(&c)))
	testing.expect(t, text(&c) == "a")
	testing.expect(t, done(undo(&c)))
	testing.expect(t, text(&c) == "")
}

@(test)
test_missing_core_partner_leaves_both_sides_intact :: proc(t: ^testing.T) {
	c: Rich_Commands
	if !setup(t, &c, "ab") {return}
	defer destroy(&c)
	testing.expect(t, done(insert(&c, "X")))
	// Break the pairing artificially: drop the core entry only.
	document.history_reset(&c.core)
	before := history(&c)
	rev := revision(&c)
	testing.expect(t, rejected(undo(&c)))
	testing.expect(t, history(&c) == before && revision(&c) == rev && text(&c) == "Xab")
}

// ---------------------------------------------------------------------------
// Edit semantics

@(test)
test_edit_rejections_and_empty_edit :: proc(t: ^testing.T) {
	c: Rich_Commands
	if !setup(t, &c, "a日b") {return}
	defer destroy(&c)
	sel := document.selection_cursor(0)
	testing.expect(t, rejected(edit(&c, document.Edit{3, 1, "x"}, sel, .Input_Type))) // reversed
	testing.expect(t, rejected(edit(&c, document.Edit{0, 99, "x"}, sel, .Input_Type))) // out of bounds
	testing.expect(t, rejected(edit(&c, document.Edit{2, 3, "x"}, sel, .Input_Type))) // interior
	a, e := edit(&c, document.Edit{0, 0, "\xff"}, sel, .Input_Type)
	testing.expect(t, !a && e == .Invalid_Utf8)
	testing.expect(t, revision(&c) == 0 && text(&c) == "a日b")
	set_selection(&c, document.Selection{1, 4})
	// An accepted empty edit moves selection, advances the revision, pushes nothing.
	testing.expect(t, done(edit(&c, document.Edit{1, 1, ""}, document.Selection{99, 2}, .Selection)))
	testing.expect(t, revision(&c) == 1)
	testing.expect(t, selection(&c) == document.Selection{5, 1}) // clamped to len, 2 floors to 1
	h := history(&c)
	testing.expect(t, h.undo == 0 && h.core_undo == 0)
}

@(test)
test_insert_collapses_after_insertion_and_deletes_selection :: proc(t: ^testing.T) {
	c: Rich_Commands
	if !setup(t, &c, "a日😀b") {return}
	defer destroy(&c)
	set_selection(&c, document.Selection{8, 1}) // backward selection of 日😀
	testing.expect(t, done(insert(&c, "猫")))
	testing.expect(t, text(&c) == "a猫b")
	testing.expect(t, selection(&c) == document.selection_cursor(4))
	set_selection(&c, document.Selection{1, 4})
	testing.expect(t, done(insert(&c, "")))
	testing.expect(t, text(&c) == "ab" && selection(&c) == document.selection_cursor(1))
}

@(test)
test_selection_floors_each_endpoint :: proc(t: ^testing.T) {
	c: Rich_Commands
	if !setup(t, &c, "a日😀b") {return}
	defer destroy(&c)
	set_selection(&c, document.Selection{3, 99})
	testing.expect(t, selection(&c) == document.Selection{1, 9})
	testing.expect(t, selected_text(&c) == "日😀b")
	set_selection(&c, document.Selection{6, 2})
	testing.expect(t, selection(&c) == document.Selection{4, 1})
	testing.expect(t, selected_text(&c) == "日")
}

// ---------------------------------------------------------------------------
// Differential parity with the default editor engine

Rng :: struct {
	state: u64,
}

rng_next :: proc(r: ^Rng) -> u64 {
	x := r.state
	x ~= x << 13
	x ~= x >> 7
	x ~= x << 17
	r.state = x
	return x
}

rng_below :: proc(r: ^Rng, n: uint) -> uint {
	return uint(rng_next(r) % u64(n))
}

PARITY_INSERTS := [?]string{"", "a", "日", "😀", "\n", "\r\n", "\x00", "\xef\xbf\xbd", "xyz", "𐐷é", rich.PLACEHOLDER, "\xff", "\xe6\x97"}

@(test)
test_differential_against_editor_engine :: proc(t: ^testing.T) {
	for seed in u64(1) ..= 12 {
		c: Rich_Commands
		e: editor.Engine
		start := "a日😀\nb\r\nc"
		if !setup(t, &c, start) {return}
		if !testing.expect_value(t, editor.engine_init(&e, start, editor.config_default()), editor.Error.None) {
			destroy(&c)
			return
		}
		rng := Rng{seed * 0x9E3779B97F4A7C15 + 1}
		for step in 0 ..< 300 {
			length := uint(len(text(&c)))
			span := length + 3
			switch rng_below(&rng, 9) {
			case 0 ..< 4:
				change := document.Edit{rng_below(&rng, span), rng_below(&rng, span), PARITY_INSERTS[rng_below(&rng, uint(len(PARITY_INSERTS)))]}
				next := document.Selection{rng_below(&rng, span + 4), rng_below(&rng, span + 4)}
				event := document.User_Event(rng_below(&rng, 6))
				ca, ce := edit(&c, change, next, event)
				ea, ee := editor.engine_apply_edit(&e, change, next, event, true)
				testing.expectf(t, ca == ea && (ce == .None) == (ee == .None), "seed %d step %d edit %v: %v/%v vs %v/%v", seed, step, change, ca, ce, ea, ee)
			case 4:
				sel := document.Selection{rng_below(&rng, span), rng_below(&rng, span)}
				set_selection(&c, sel)
				editor.engine_set_selection(&e, sel)
			case 5:
				ca, _ := undo(&c)
				ea, _ := editor.engine_undo(&e)
				testing.expectf(t, ca == ea, "seed %d step %d undo", seed, step)
			case 6:
				ca, _ := redo(&c)
				ea, _ := editor.engine_redo(&e)
				testing.expectf(t, ca == ea, "seed %d step %d redo", seed, step)
			case 8:
				if rng_below(&rng, 3) == 0 {
					c.mark = {}
					editor.engine_set_composition(&e, document.Range{}, false)
				} else {
					raw := document.Range{rng_below(&rng, span + 4), rng_below(&rng, span + 4)}
					c.mark = Composition{true, raw}
					editor.engine_set_composition(&e, raw, true)
				}
			case 7:
				ins := PARITY_INSERTS[rng_below(&rng, 5)]
				ca, _ := insert(&c, ins)
				sel := editor.engine_selection(&e)
				ea, _ := editor.engine_apply_edit(
					&e,
					document.Edit{document.selection_from(sel), document.selection_to(sel), ins},
					document.selection_cursor(document.selection_from(sel) + uint(len(ins))),
					.Input_Type,
					true,
				)
				testing.expectf(t, ca == ea, "seed %d step %d insert", seed, step)
			}
			range, present := editor.engine_composition(&e)
			testing.expectf(
				t,
				text(&c) == editor.engine_text(&e) &&
				selection(&c) == editor.engine_selection(&e) &&
				revision(&c) == editor.engine_revision(&e) &&
				c.mark.present == present &&
				(!present || c.mark.range == range) &&
				history(&c).core_undo == uint(document.history_undo_depth(editor.engine_history(&e))) &&
				history(&c).core_redo == uint(document.history_redo_depth(editor.engine_history(&e))),
				"seed %d step %d state diverged (range %v)",
				seed,
				step,
				range,
			)
		}
		editor.engine_destroy(&e)
		destroy(&c)
	}
}

// ---------------------------------------------------------------------------
// Formatting

@(test)
test_toggle_style_whole_cover_and_negation :: proc(t: ^testing.T) {
	c: Rich_Commands
	if !setup(t, &c, "abcdef") {return}
	defer destroy(&c)
	set_selection(&c, document.Selection{1, 5})
	testing.expect(t, done(toggle_style(&c, .Bold)))
	testing.expect(t, len(spans(&c)) == 1)
	row := spans(&c)[0]
	testing.expect(t, row.from == 1 && row.to == 5 && !row.inclusive && row.bold == some(true))
	testing.expect(t, !row.italic.present && !row.underline.present && !row.strike.present)
	// Sub-selection is wholly covered: the lookup finds true and negates it.
	set_selection(&c, document.Selection{2, 4})
	testing.expect(t, done(toggle_style(&c, .Bold)))
	testing.expect(t, spans(&c)[1].bold == some(false))
	// Back to the explicit false row: covers wholly, present false -> true again.
	testing.expect(t, done(toggle_style(&c, .Bold)))
	testing.expect(t, spans(&c)[2].bold == some(true))
	// Partial cover does not count: default false -> true over the wider range.
	set_selection(&c, document.Selection{0, 6})
	testing.expect(t, done(toggle_style(&c, .Bold)))
	testing.expect(t, spans(&c)[3].bold == some(true) && len(spans(&c)) == 4)
	// Each flag is independent.
	testing.expect(t, done(toggle_style(&c, .Italic)))
	testing.expect(t, spans(&c)[4].italic == some(true) && !spans(&c)[4].bold.present)
	testing.expect(t, done(toggle_style(&c, .Underline)))
	testing.expect(t, spans(&c)[5].underline == some(true))
	testing.expect(t, done(toggle_style(&c, .Strike)))
	testing.expect(t, spans(&c)[6].strike == some(true))
	testing.expect(t, revision(&c) == 0 && text(&c) == "abcdef")
	testing.expect(t, selection(&c) == document.Selection{0, 6})
}

@(test)
test_toggle_style_empty_selection_keeps_redo :: proc(t: ^testing.T) {
	c: Rich_Commands
	if !setup(t, &c, "ab") {return}
	defer destroy(&c)
	testing.expect(t, done(insert(&c, "x")))
	testing.expect(t, done(undo(&c)))
	cursor(&c, 1)
	testing.expect(t, rejected(toggle_style(&c, .Bold)))
	testing.expect(t, history(&c).redo == 1 && history(&c).core_redo == 1)
	testing.expect(t, done(redo(&c)))
}

@(test)
test_toggle_style_tracks_edits :: proc(t: ^testing.T) {
	c: Rich_Commands
	if !setup(t, &c, "abcd") {return}
	defer destroy(&c)
	set_selection(&c, document.Selection{1, 3})
	testing.expect(t, done(toggle_style(&c, .Bold)))
	// Insertion at the span start moves it right (After); at the end it stays (Before).
	cursor(&c, 1)
	testing.expect(t, done(insert(&c, "X")))
	testing.expect(t, spans(&c)[0].from == 2 && spans(&c)[0].to == 4)
	cursor(&c, 4)
	testing.expect(t, done(insert(&c, "Y")))
	testing.expect(t, spans(&c)[0].from == 2 && spans(&c)[0].to == 4)
	// Collapse by deletion removes the row.
	set_selection(&c, document.Selection{2, 4})
	testing.expect(t, done(insert(&c, "")))
	testing.expect(t, len(spans(&c)) == 0)
	testing.expect(t, done(undo(&c)))
	testing.expect(t, len(spans(&c)) == 1)
}

@(test)
test_block_align_repeat_and_backward_selection :: proc(t: ^testing.T) {
	c: Rich_Commands
	if !setup(t, &c, "ab\ncd\n") {return}
	defer destroy(&c)
	// Backward selection with the head on the first LF byte (offset 2).
	set_selection(&c, document.Selection{5, 2})
	testing.expect(t, done(set_block_align(&c, .Right)))
	testing.expect(t, align_of_line(&c, 0) == .Right && align_of_line(&c, 1) == .Left)
	n := history(&c).undo
	testing.expect(t, done(set_block_align(&c, .Right)))
	testing.expect(t, history(&c).undo == n + 1)
	testing.expect(t, revision(&c) == 0 && selection(&c) == document.Selection{5, 2})
	// Head on the trailing empty line.
	cursor(&c, 6)
	testing.expect(t, done(set_block_align(&c, .Justify)))
	testing.expect(t, align_of_line(&c, 2) == .Justify)
	testing.expect(t, len(blocks(&c)) == 2)
}

// ---------------------------------------------------------------------------
// UTF-16 and IME

@(test)
test_utf16_boundaries_snap_and_clamp :: proc(t: ^testing.T) {
	value := "a😀b"
	testing.expect(t, utf16_to_byte(value, 3) == 5)
	testing.expect(t, utf16_to_byte(value, 2) == 1)
	testing.expect(t, byte_to_utf16(value, 3) == 1)
	testing.expect(t, utf16_to_byte(value, 20) == uint(len(value)))
	testing.expect(t, utf16_to_byte(value, max(uint)) == uint(len(value)))
	testing.expect(t, byte_to_utf16(value, max(uint)) == 4)
	testing.expect(t, bytes_range_to_utf16(value, document.Range{1, 5}) == UTF16_Range{1, 3})
	testing.expect(t, utf16_range_to_bytes(value, UTF16_Range{1, 3}) == document.Range{1, 5})
	testing.expect(t, utf16_range_to_bytes(value, UTF16_Range{3, 1}) == document.Range{5, 1}) // direction kept
	testing.expect(t, utf16_to_byte("", 0) == 0 && byte_to_utf16("", 5) == 0)
}

@(test)
test_japanese_and_supplementary_sweep :: proc(t: ^testing.T) {
	value := "日😀本𐐷"
	byte_at := [5]uint{0, 3, 7, 10, 14}
	unit_at := [5]uint{0, 1, 3, 4, 6}
	for i in 0 ..< 5 {
		testing.expect(t, utf16_to_byte(value, unit_at[i]) == byte_at[i])
		testing.expect(t, byte_to_utf16(value, byte_at[i]) == unit_at[i])
	}
	// Every unit offset floors to the greatest boundary at or below it.
	for u in uint(0) ..= 9 {
		want: uint
		for i in 0 ..< 5 {
			if unit_at[i] <= u {
				want = byte_at[i]
			}
		}
		testing.expectf(t, utf16_to_byte(value, u) == want, "unit %d", u)
	}
	// Every byte offset (interiors and past EOF) floors to a scalar boundary.
	for b in uint(0) ..= 17 {
		want: uint
		for i in 0 ..< 5 {
			if byte_at[i] <= b {
				want = unit_at[i]
			}
		}
		testing.expectf(t, byte_to_utf16(value, b) == want, "byte %d", b)
	}
	// Combining marks are scalars: e + U+0301 is two units.
	testing.expect(t, byte_to_utf16("éx", 3) == 2)
	testing.expect(t, utf16_to_byte("éx", 2) == 3)
}

@(test)
test_text_for_range_and_marked_range :: proc(t: ^testing.T) {
	c: Rich_Commands
	if !setup(t, &c, "a😀b") {return}
	defer destroy(&c)
	body, actual := text_for_range(&c, UTF16_Range{1, 3})
	testing.expect(t, body == "😀" && actual == UTF16_Range{1, 3})
	body, actual = text_for_range(&c, UTF16_Range{2, 2}) // inside the pair: floors to 1
	testing.expect(t, body == "" && actual == UTF16_Range{1, 1})
	body, actual = text_for_range(&c, UTF16_Range{3, 1}) // reversed: end raised to start
	testing.expect(t, body == "" && actual == UTF16_Range{3, 3})
	body, actual = text_for_range(&c, UTF16_Range{0, 99})
	testing.expect(t, body == "a😀b" && actual == UTF16_Range{0, 4})
	set_selection(&c, document.Selection{5, 1})
	testing.expect(t, selected_text_range(&c) == UTF16_Range{1, 3})
	// A stale raw mark (past EOF, interior) is floored and clamped on read.
	c.mark = Composition{true, document.Range{3, 99}}
	testing.expect(t, marked_text_range(&c) == Optional_Range{true, UTF16_Range{1, 4}})
	unmark_text(&c)
	testing.expect(t, marked_text_range(&c) == Optional_Range{})
}

@(test)
test_ime_mark_and_commit_use_utf16_and_history :: proc(t: ^testing.T) {
	c: Rich_Commands
	if !setup(t, &c, "a😀b") {return}
	defer destroy(&c)
	testing.expect(t, done(replace_ime(&c, Optional_Range{true, {1, 3}}, "猫", .Mark, Optional_Range{true, {0, 1}})))
	testing.expect(t, marked_text_range(&c) == Optional_Range{true, UTF16_Range{1, 2}})
	testing.expect(t, selection(&c) == document.Selection{1, 4}) // relative 0..1 inside 猫, plus start 1
	testing.expect(t, done(replace_ime(&c, {}, "犬", .Commit)))
	testing.expect(t, text(&c) == "a犬b")
	testing.expect(t, marked_text_range(&c) == Optional_Range{})
	testing.expect(t, done(undo(&c)))
	testing.expect(t, text(&c) == "a猫b")
	testing.expect(t, done(replace_ime(&c, Optional_Range{true, {1, 2}}, "", .Mark)))
	testing.expect(t, marked_text_range(&c) == Optional_Range{})
	testing.expect(t, text(&c) == "ab")
}

@(test)
test_ime_target_resolution_and_redo_cursor :: proc(t: ^testing.T) {
	c: Rich_Commands
	if !setup(t, &c, "日😀本𐐷") {return}
	defer destroy(&c)
	// No target, no mark: the selection (units 1..3 = 😀) is replaced.
	set_selection(&c, document.Selection{3, 7})
	testing.expect(t, done(replace_ime(&c, {}, "ab", .Mark)))
	testing.expect(t, text(&c) == "日ab本𐐷")
	testing.expect(t, marked_text_range(&c) == Optional_Range{true, UTF16_Range{1, 3}})
	// An explicit present 0..0 beats the mark and the selection.
	testing.expect(t, done(replace_ime(&c, Optional_Range{true, {}}, "Z", .Commit)))
	testing.expect(t, text(&c) == "Z日ab本𐐷" && marked_text_range(&c) == Optional_Range{})
	// Mark fallback: replace the marked range when the target is absent.
	testing.expect(t, done(replace_ime(&c, Optional_Range{true, {2, 4}}, "pq", .Mark)))
	testing.expect(t, text(&c) == "Z日pq本𐐷")
	testing.expect(t, done(replace_ime(&c, {}, "RS", .Mark, Optional_Range{true, {2, 1}}))) // reversed relative
	testing.expect(t, text(&c) == "Z日RS本𐐷")
	testing.expect(t, selection(&c) == document.Selection{6, 5})
	// Undo then redo: redo restores the original end cursor, not the relative one.
	testing.expect(t, done(undo(&c)))
	testing.expect(t, done(redo(&c)))
	testing.expect(t, selection(&c) == document.selection_cursor(6))
	// Reversed replacement range collapses at its start.
	testing.expect(t, done(replace_ime(&c, Optional_Range{true, {3, 1}}, "!", .Commit)))
	testing.expect(t, text(&c) == "Z日R!S本𐐷")
}

@(test)
test_ime_stale_mark_after_undo :: proc(t: ^testing.T) {
	c: Rich_Commands
	if !setup(t, &c, "ab") {return}
	defer destroy(&c)
	testing.expect(t, done(replace_ime(&c, Optional_Range{true, {2, 2}}, "xyz", .Mark)))
	testing.expect(t, marked_text_range(&c) == Optional_Range{true, UTF16_Range{2, 5}})
	testing.expect(t, done(undo(&c)))
	// Raw composition survives undo; reading floors and clamps it against "ab".
	testing.expect(t, c.mark.present && c.mark.range == document.Range{2, 5})
	testing.expect(t, marked_text_range(&c) == Optional_Range{true, UTF16_Range{2, 2}})
	testing.expect(t, done(redo(&c)))
	testing.expect(t, marked_text_range(&c) == Optional_Range{true, UTF16_Range{2, 5}})
}

@(test)
test_absent_option_payload_is_ignored :: proc(t: ^testing.T) {
	c: Rich_Commands
	if !setup(t, &c, "abc") {return}
	defer destroy(&c)
	set_selection(&c, document.selection_cursor(1))
	garbage := Optional_Range{false, UTF16_Range{0, 3}}
	testing.expect(t, done(replace_ime(&c, garbage, "X", .Commit, garbage)))
	testing.expect(t, text(&c) == "aXbc")
	testing.expect(t, done(replace_ime(&c, {}, "Y", .Mark, garbage)))
	testing.expect(t, text(&c) == "aXYbc" && marked_text_range(&c) == Optional_Range{true, UTF16_Range{2, 3}})
}

// ---------------------------------------------------------------------------
// Anchor and registered-element behavior

@(test)
test_replace_selection_covering_styled_media :: proc(t: ^testing.T) {
	c: Rich_Commands
	if !setup(t, &c, "AB") {return}
	defer destroy(&c)
	cursor(&c, 1)
	testing.expect(t, done(insert_element(&c, image("a", ""))))
	set_selection(&c, document.Selection{0, 5})
	testing.expect(t, done(toggle_style(&c, .Bold)))
	testing.expect(t, done(insert_element(&c, rich.Custom{"k", "p"})))
	// The first element lay inside the replaced range and is gone; one remains.
	testing.expect(t, len(elements(&c)) == 1 && anchors_ok(&c))
	testing.expect(t, text(&c) == rich.PLACEHOLDER)
	testing.expect(t, len(spans(&c)) == 0) // the whole-range span collapsed
	testing.expect(t, done(undo(&c)))
	testing.expect(t, len(elements(&c)) == 1 && anchors_ok(&c) && len(spans(&c)) == 1)
	testing.expect(t, next_id(&c) == 2) // the whole previous store returns, ID counter included
	testing.expect(t, done(redo(&c)))
	testing.expect(t, next_id(&c) == 3 && elements(&c)[0].id == 2)
}

@(test)
test_literal_placeholder_needs_no_registration :: proc(t: ^testing.T) {
	c: Rich_Commands
	if !setup(t, &c, "ab") {return}
	defer destroy(&c)
	cursor(&c, 1)
	testing.expect(t, done(insert(&c, rich.PLACEHOLDER)))
	testing.expect(t, len(elements(&c)) == 0 && text(&c) == "a" + rich.PLACEHOLDER + "b")
	enc: codec.Encoded
	defer codec.encoded_destroy(&enc)
	testing.expect(t, to_json(&c, &enc).code == .None)
}

@(test)
test_init_with_supplied_store_validates_and_clones :: proc(t: ^testing.T) {
	src: Rich_Commands
	if !setup(t, &src, "AB") {return}
	defer destroy(&src)
	cursor(&src, 1)
	testing.expect(t, done(insert_element(&src, rich.Video{src = "v", duration_ms = 9})))
	c: Rich_Commands
	testing.expect_value(t, init(&c, text(&src), &src.store), Error.None)
	defer destroy(&c)
	testing.expect(t, next_id(&c) == 2 && len(elements(&c)) == 1 && elements(&c)[0] == elements(&src)[0])
	testing.expect(t, raw_data(elements(&c)) != raw_data(elements(&src))) // deep copy
	bad: Rich_Commands
	testing.expect_value(t, init(&bad, "AB", &src.store), Error.Invalid_Data) // anchor not at its text
	testing.expect(t, !bad.ready)
	testing.expect_value(t, init(&bad, "\xff"), Error.Invalid_Utf8)
}

// ---------------------------------------------------------------------------
// Persistence

BAD_ANCHOR_DOC :: `{"format":"emaki-doc-v1","docFormat":"rich","language":null,"text":"","spans":[],"blocks":[],"elements":[{"id":1,"anchor":0,"display":"inline","metrics":{"width":1,"height":1,"ascent":0},"media":{"kind":"image","src":"a","alt":"b"}}],"canvases":[]}`
BAD_SPAN_DOC :: `{"format":"emaki-doc-v1","docFormat":"rich","language":null,"text":"ab","spans":[{"bold":true,"color":null,"fontSize":null,"from":1,"highlight":null,"inclusive":false,"italic":null,"strike":null,"to":9,"underline":null}],"blocks":[],"elements":[],"canvases":[]}`

@(test)
test_load_failure_is_atomic :: proc(t: ^testing.T) {
	c: Rich_Commands
	if !setup(t, &c, "keep") {return}
	defer destroy(&c)
	testing.expect(t, done(insert(&c, "!")))
	before := history(&c)
	pe := load_json(&c, "{not json")
	testing.expect(t, pe.code == .Syntax)
	pe = load_json(&c, BAD_ANCHOR_DOC)
	testing.expect(t, pe.code == .Invalid_Data && pe.offset == 0 && pe.message == codec.MSG_INVALID_DATA)
	pe = load_json(&c, BAD_SPAN_DOC)
	testing.expect(t, pe.code == .Invalid_Data)
	testing.expect(t, text(&c) == "!keep" && history(&c) == before && revision(&c) == 1)
	testing.expect(t, done(undo(&c)))
}

@(test)
test_load_resets_state_and_keeps_unreferenced_drawings :: proc(t: ^testing.T) {
	src: Rich_Commands
	if !setup(t, &src, "ab") {return}
	defer destroy(&src)
	cursor(&src, 1)
	testing.expect(t, done(insert_element(&src, rich.Canvas{7, "T"})))
	sketch: drawing.Canvas_Doc
	testing.expect(t, drawing.canvas_init(&sketch, 7, "T") == .None)
	defer drawing.canvas_destroy(&sketch)
	sketch.camera = drawing.Canvas_Camera{10, -4, 2}
	_, aerr := drawing.add_shape(&sketch, drawing.Text{origin = {1, 2}, w = 3, h = 4, label = "日😀"}, {true, {1, 0, 0, 1}})
	testing.expect(t, aerr == .None)
	_, aerr = drawing.add_shape(&sketch, drawing.Line{{0, 0}, {5, 5}}, {})
	testing.expect(t, aerr == .None)
	testing.expect(t, append_canvas(&src, &sketch) == .None)
	other: drawing.Canvas_Doc
	testing.expect(t, drawing.canvas_init(&other, 99, "unreferenced") == .None)
	defer drawing.canvas_destroy(&other)
	testing.expect(t, append_canvas(&src, &other) == .None)
	enc: codec.Encoded
	defer codec.encoded_destroy(&enc)
	testing.expect(t, to_json(&src, &enc).code == .None)
	// The unreferenced drawing is not saved; the shared ID is saved once.
	n, first := saved_canvases(t, &src)
	testing.expect(t, n == 1 && first == 7)

	dst: Rich_Commands
	if !setup(t, &dst, "old") {return}
	defer destroy(&dst)
	testing.expect(t, done(insert(&dst, "x")))
	testing.expect(t, done(replace_ime(&dst, {}, "m", .Mark)))
	testing.expect(t, load_json(&dst, codec.json(&enc)).code == .None)
	testing.expect(t, text(&dst) == "a" + rich.PLACEHOLDER + "b")
	testing.expect(t, revision(&dst) == 0 && selection(&dst) == document.Selection{})
	testing.expect(t, marked_text_range(&dst) == Optional_Range{})
	testing.expect(t, history(&dst) == History_State{})
	pool := canvases(&dst)
	testing.expect(t, len(pool) == 1 && pool[0].id == 7 && pool[0].title == "T")
	testing.expect(t, pool[0].camera == drawing.Canvas_Camera{10, -4, 2})
	shapes := drawing.shapes(&pool[0])
	testing.expect(t, len(shapes) == 2)
	if len(shapes) == 2 {
		label, is_text := shapes[0].kind.(drawing.Text)
		testing.expect(t, is_text && label.label == "日😀" && shapes[0].fill == drawing.Opt(drawing.Rgba){true, {1, 0, 0, 1}})
		_, is_line := shapes[1].kind.(drawing.Line)
		testing.expect(t, is_line)
	}
	// A second load of the unchanged output must be a fixed point of save.
	again: codec.Encoded
	defer codec.encoded_destroy(&again)
	testing.expect(t, to_json(&dst, &again).code == .None)
	testing.expect(t, codec.json(&again) == codec.json(&enc))
}

@(test)
test_repeated_canvas_ids_keep_insertion_order :: proc(t: ^testing.T) {
	c: Rich_Commands
	if !setup(t, &c, "ab") {return}
	defer destroy(&c)
	cursor(&c, 1)
	testing.expect(t, done(insert_element(&c, rich.Canvas{7, "T"})))
	testing.expect(t, done(insert_element(&c, rich.Canvas{7, "T"}))) // shared ID, two anchors
	first, second: drawing.Canvas_Doc
	testing.expect(t, drawing.canvas_init(&first, 7, "first") == .None)
	defer drawing.canvas_destroy(&first)
	testing.expect(t, drawing.canvas_init(&second, 7, "second") == .None)
	defer drawing.canvas_destroy(&second)
	testing.expect(t, append_canvas(&c, &first) == .None)
	testing.expect(t, append_canvas(&c, &second) == .None)
	pool := canvases(&c)
	testing.expect(t, len(pool) == 2 && pool[0].title == "first" && pool[1].title == "second")
	// Each pool row is saved once; two anchors do not multiply a row.
	n, _ := saved_canvases(t, &c)
	testing.expect(t, n == 2)
}

@(test)
test_missing_and_unrelated_drawings :: proc(t: ^testing.T) {
	c: Rich_Commands
	if !setup(t, &c, "ab") {return}
	defer destroy(&c)
	cursor(&c, 1)
	testing.expect(t, done(insert_element(&c, rich.Canvas{5, "missing"}))) // no drawing in the pool
	other: drawing.Canvas_Doc
	testing.expect(t, drawing.canvas_init(&other, 6, "unrelated") == .None)
	defer drawing.canvas_destroy(&other)
	testing.expect(t, append_canvas(&c, &other) == .None)
	n, _ := saved_canvases(t, &c)
	testing.expect(t, n == 0)
	testing.expect(t, len(elements(&c)) == 1)
}

// ---------------------------------------------------------------------------
// Paragraph stack

@(test)
test_mid_paragraph_block_is_stacked :: proc(t: ^testing.T) {
	s := stack_init(5)
	testing.expect(t, stack_y(&s) == 5)
	y0 := stack_y(&s)
	push_text(&s, 12)
	rect := push_block(&s, 10, 80, 19)
	y1 := stack_y(&s)
	push_text(&s, 12)
	testing.expect(t, y0 == 5 && y1 == 36)
	testing.expect(t, rect == IRect{10, 17, 80, 19})
	testing.expect(t, stack_height(&s) == 43)
}

@(test)
test_stack_fractional_negative_and_saturating :: proc(t: ^testing.T) {
	s := stack_init(-0.5)
	push_text(&s, 0.25)
	rect := push_block(&s, -3, 7, 0.2) // y = floor(-0.25) = -1, h = ceil(0.2) -> 1
	testing.expect(t, rect == IRect{-3, -1, 7, 1})
	testing.expect(t, stack_height(&s) == 1.25)
	rect = push_block(&s, 0, 0, 0)
	testing.expect(t, rect.h == 1 && rect.y == 0) // floor(-0.5 + 1.25) = 0
	rect = push_block(&s, 0, 0, -7)
	testing.expect(t, rect.h == 1)
	rect = push_block(&s, 0, 0, 2.1)
	testing.expect(t, rect.h == 3)
	huge := stack_init(3e30)
	rect = push_block(&huge, 1, 2, 1e30)
	testing.expect(t, rect.y == max(i32) && rect.h == max(i32))
	low := stack_init(-3e30)
	rect = push_block(&low, 1, 2, 0)
	testing.expect(t, rect.y == min(i32) && rect.h == 1)
	zero := f32(0)
	nan := zero / zero
	notnum := stack_init(nan)
	rect = push_block(&notnum, 0, 0, nan)
	testing.expect(t, rect.y == 0 && rect.h == 1)
}

// ---------------------------------------------------------------------------
// Ownership: borrowed input

@(test)
test_inputs_are_not_retained :: proc(t: ^testing.T) {
	c: Rich_Commands
	if !setup(t, &c, "ab") {return}
	defer destroy(&c)
	buf := make([]u8, 3)
	copy(buf, "XYZ")
	testing.expect(t, done(insert(&c, string(buf))))
	for i in 0 ..< len(buf) {
		buf[i] = '#'
	}
	testing.expect(t, text(&c) == "XYZab")
	src := make([]u8, 2)
	alt := make([]u8, 2)
	copy(src, "s1")
	copy(alt, "a1")
	testing.expect(t, done(insert_element(&c, rich.Image{string(src), string(alt)})))
	src[0], src[1], alt[0], alt[1] = '#', '#', '#', '#'
	delete(src)
	delete(alt)
	image_value := elements(&c)[0].media.(rich.Image)
	testing.expect(t, image_value.src == "s1" && image_value.alt == "a1")
	copy(buf, "QQQ")
	testing.expect(t, done(replace_ime(&c, {}, string(buf), .Mark, Optional_Range{true, {1, 2}})))
	copy(buf, "###")
	delete(buf)
	testing.expect(t, text(&c) == "XYZ" + rich.PLACEHOLDER + "QQQab")
}

@(test)
test_self_borrowed_edit_and_ime :: proc(t: ^testing.T) {
	c: Rich_Commands
	if !setup(t, &c, "abcdef") {return}
	defer destroy(&c)
	// The insertion is a view of the very text being replaced.
	self_view := text(&c)[1:3]
	testing.expect(t, done(edit(&c, document.Edit{0, 6, self_view}, document.selection_cursor(2), .Input_Paste)))
	testing.expect(t, text(&c) == "bc")
	set_selection(&c, document.Selection{0, 2})
	testing.expect(t, done(replace_ime(&c, {}, selected_text(&c), .Mark, Optional_Range{true, {1, 2}})))
	testing.expect(t, text(&c) == "bc" && selection(&c) == document.Selection{1, 2})
	testing.expect(t, done(insert(&c, text(&c))))
	testing.expect(t, text(&c) == "bbc")
	// A media view of a live row.
	cursor(&c, 0)
	testing.expect(t, done(insert_element(&c, image("keep", "alt"))))
	live := elements(&c)[0].media
	cursor(&c, 0)
	testing.expect(t, done(insert_element(&c, live)))
	testing.expect(t, len(elements(&c)) == 2 && elements(&c)[1].media == live)
	testing.expect(t, anchors_ok(&c))
}

@(test)
test_canvas_append_and_load_do_not_borrow :: proc(t: ^testing.T) {
	c: Rich_Commands
	if !setup(t, &c, "z") {return}
	defer destroy(&c)
	title := make([]u8, 4)
	copy(title, "tttt")
	local: drawing.Canvas_Doc
	testing.expect(t, drawing.canvas_init(&local, 3, string(title)) == .None)
	testing.expect(t, append_canvas(&c, &local) == .None)
	drawing.canvas_destroy(&local)
	title[0] = '#'
	delete(title)
	testing.expect(t, canvases(&c)[0].title == "tttt")
	json := make([]u8, len(BAD_SPAN_DOC))
	copy(json, BAD_SPAN_DOC)
	testing.expect(t, load_json(&c, string(json)).code == .Invalid_Data)
	delete(json)
	testing.expect(t, text(&c) == "z")
}

// ---------------------------------------------------------------------------
// Ownership: failing allocator

Fixture :: struct {
	fs: Fail_State,
	c:  Rich_Commands,
	enc: codec.Encoded,
}

Snapshot :: struct {
	body:    string,
	sel:     document.Selection,
	mark:    Composition,
	rev:     u64,
	hist:    History_State,
	n_spans: int,
	n_els:   int,
	n_pool:  int,
	n_blocks: int,
	next:    u64,
	text_p:  rawptr,
	spans_p: rawptr,
	els_p:   rawptr,
	pool_p:  rawptr,
}

snap_of :: proc(c: ^Rich_Commands) -> Snapshot {
	return Snapshot {
		body = strings.clone(text(c)),
		sel = selection(c),
		mark = c.mark,
		rev = revision(c),
		hist = history(c),
		n_spans = len(spans(c)),
		n_els = len(elements(c)),
		n_pool = len(canvases(c)),
		n_blocks = len(blocks(c)),
		next = next_id(c),
		text_p = raw_data(text(c)),
		spans_p = raw_data(spans(c)),
		els_p = raw_data(elements(c)),
		pool_p = raw_data(canvases(c)),
	}
}

snap_same :: proc(a: Snapshot, c: ^Rich_Commands) -> bool {
	b := snap_of(c)
	defer delete(b.body)
	return a.body == b.body && a.sel == b.sel && a.mark == b.mark && a.rev == b.rev && a.hist == b.hist &&
		a.n_spans == b.n_spans && a.n_els == b.n_els && a.n_pool == b.n_pool && a.n_blocks == b.n_blocks &&
		a.next == b.next && a.text_p == b.text_p && a.spans_p == b.spans_p && a.els_p == b.els_p && a.pool_p == b.pool_p
}

// Builds the fixture on the failing allocator with every collection populated
// so growth and clones are exercised.
fixture_make :: proc(t: ^testing.T, f: ^Fixture, with_undo: bool) -> bool {
	f.fs = Fail_State {
		backing = context.allocator,
	}
	a := fail_allocator(&f.fs)
	if !testing.expect_value(t, init(&f.c, "Hello\nWorld", nil, a), Error.None) {return false}
	cursor(&f.c, 5)
	if !testing.expect(t, done(insert_element(&f.c, rich.Video{src = "v", poster = some("p"), duration_ms = 5}))) {return false}
	set_selection(&f.c, document.Selection{0, 3})
	if !testing.expect(t, done(toggle_style(&f.c, .Bold))) {return false}
	if !testing.expect(t, done(set_block_align(&f.c, .Center))) {return false}
	cv: drawing.Canvas_Doc
	if !testing.expect(t, drawing.canvas_init(&cv, 1, "c") == .None) {return false}
	defer drawing.canvas_destroy(&cv)
	if !testing.expect(t, append_canvas(&f.c, &cv) == .None) {return false}
	cursor(&f.c, 0)
	if with_undo {
		if !testing.expect(t, done(insert(&f.c, "Q"))) {return false}
		if !testing.expect(t, done(undo(&f.c))) {return false}
	}
	set_selection(&f.c, document.Selection{1, 4})
	return true
}

fixture_destroy :: proc(f: ^Fixture) {
	codec.encoded_destroy(&f.enc)
	destroy(&f.c)
}

// op returns true when the operation succeeded. Every failure is an injected
// allocation failure; the controller must then equal its snapshot and the same
// operation must succeed on retry.
sweep :: proc(t: ^testing.T, name: string, with_undo: bool, op: proc(f: ^Fixture) -> bool) {
	finished := false
	failures := 0
	for ordinal in 1 ..= 200 {
		f: Fixture
		if !fixture_make(t, &f, with_undo) {
			fixture_destroy(&f)
			return
		}
		snap := snap_of(&f.c)
		f.fs.fail_at = f.fs.count + ordinal
		ok := op(&f)
		f.fs.fail_at = 0
		if ok {
			finished = true
		} else {
			failures += 1
			testing.expectf(t, snap_same(snap, &f.c), "%s ordinal %d: state changed", name, ordinal)
			testing.expectf(t, op(&f), "%s ordinal %d: retry failed", name, ordinal)
		}
		delete(snap.body)
		fixture_destroy(&f)
		if finished {
			break
		}
	}
	testing.expectf(t, finished, "%s never succeeded", name)
	testing.expectf(t, failures > 0, "%s injected no failure", name)
}

@(test)
test_inject_insert_and_edit :: proc(t: ^testing.T) {
	sweep(t, "insert", false, proc(f: ^Fixture) -> bool {
		a, e := insert(&f.c, "X\nY日")
		return a && e == .None
	})
	sweep(t, "edit", false, proc(f: ^Fixture) -> bool {
		a, e := edit(&f.c, document.Edit{1, 4, "zz"}, document.selection_cursor(2), .Input_Paste)
		return a && e == .None
	})
}

@(test)
test_inject_insert_element :: proc(t: ^testing.T) {
	sweep(t, "insert_element", false, proc(f: ^Fixture) -> bool {
		a, e := insert_element(&f.c, rich.Video{src = "vv", poster = some("pp")})
		return a && e == .None
	})
}

@(test)
test_inject_formatting :: proc(t: ^testing.T) {
	sweep(t, "toggle", false, proc(f: ^Fixture) -> bool {
		a, e := toggle_style(&f.c, .Italic)
		return a && e == .None
	})
	sweep(t, "align", false, proc(f: ^Fixture) -> bool {
		a, e := set_block_align(&f.c, .Justify)
		return a && e == .None
	})
}

@(test)
test_inject_undo_and_redo :: proc(t: ^testing.T) {
	sweep(t, "redo", true, proc(f: ^Fixture) -> bool {
		a, e := redo(&f.c)
		return a && e == .None
	})
	sweep(t, "undo", false, proc(f: ^Fixture) -> bool {
		if len(f.c.undos) == 0 {return false}
		a, e := undo(&f.c)
		return a && e == .None
	})
}

@(test)
test_inject_ime :: proc(t: ^testing.T) {
	sweep(t, "ime", false, proc(f: ^Fixture) -> bool {
		a, e := replace_ime(&f.c, Optional_Range{true, {1, 2}}, "猫😀", .Mark, Optional_Range{true, {1, 3}})
		return a && e == .None
	})
}

@(test)
test_inject_canvas_and_json :: proc(t: ^testing.T) {
	sweep(t, "append_canvas", false, proc(f: ^Fixture) -> bool {
		cv: drawing.Canvas_Doc
		if drawing.canvas_init(&cv, 8, "new", context.allocator) != .None {return false}
		defer drawing.canvas_destroy(&cv)
		_, serr := drawing.add_shape(&cv, drawing.Line{{0, 0}, {1, 1}}, {})
		if serr != .None {return false}
		return append_canvas(&f.c, &cv) == .None
	})
	sweep(t, "to_json", false, proc(f: ^Fixture) -> bool {
		// A live destination is replaced only on success.
		if f.enc.ready {
			return false
		}
		return to_json(&f.c, &f.enc, fail_allocator(&f.fs)).code == .None
	})
	sweep(t, "load_json", false, proc(f: ^Fixture) -> bool {
		return load_json(&f.c, MIN_LOAD_DOC).code == .None
	})
}

MIN_LOAD_DOC :: `{"format":"emaki-doc-v1","docFormat":"rich","language":null,"text":"日本\n","spans":[],"blocks":[],"elements":[],"canvases":[{"camera":{"panX":0,"panY":0,"zoom":1},"id":4,"shapes":[],"title":"t"}]}`

// ---------------------------------------------------------------------------
// Cost: ordinary edits do not scale with unrelated drawing payload

measure_insert_bytes :: proc(t: ^testing.T, title_len: int) -> (count, bytes: int) {
	fs := Fail_State {
		backing = context.allocator,
	}
	c: Rich_Commands
	if !testing.expect_value(t, init(&c, "abc", nil, fail_allocator(&fs)), Error.None) {return -1, -1}
	defer destroy(&c)
	title := strings.repeat("t", title_len)
	defer delete(title)
	cv: drawing.Canvas_Doc
	if !testing.expect(t, drawing.canvas_init(&cv, 1, title) == .None) {return -1, -1}
	defer drawing.canvas_destroy(&cv)
	if !testing.expect(t, append_canvas(&c, &cv) == .None) {return -1, -1}
	cursor(&c, 1)
	if !testing.expect(t, done(insert(&c, "x"))) {return -1, -1}
	fs.count, fs.bytes = 0, 0
	for _ in 0 ..< 3 {
		if !testing.expect(t, done(insert(&c, "y"))) {return -1, -1}
	}
	return fs.count, fs.bytes
}

@(test)
test_edit_cost_is_independent_of_drawing_payload :: proc(t: ^testing.T) {
	small_n, small_b := measure_insert_bytes(t, 1)
	large_n, large_b := measure_insert_bytes(t, 1 << 20)
	testing.expect(t, small_n > 0)
	testing.expect_value(t, large_n, small_n)
	testing.expect_value(t, large_b, small_b)
}

// Random edit, format, mark, commit, undo and redo histories with the invariants
// checked after every step. The counters keep the test from passing vacuously:
// every kind must succeed, and core redo must outlive rich redo at least once.
@(test)
test_random_mixed_histories_are_nonvacuous :: proc(t: ^testing.T) {
	Kind :: enum {
		Edit,
		Image,
		Format,
		Mark,
		Commit,
		Undo,
		Redo,
		Stale_Core_Redo,
	}
	counts: [Kind]int
	values := [?]string{"", "a", "日", "😀", "x😀y", "\n"}
	styles := [?]Inline_Style{.Bold, .Italic, .Underline, .Strike}
	for seed in u64(1) ..= 24 {
		c: Rich_Commands
		if !setup(t, &c, "a日😀\nb") {return}
		rng := Rng{seed * 0x2545F4914F6CDD1D + 7}
		for step in 0 ..< 150 {
			length := uint(len(text(&c)))
			room := length < 60
			applied := false
			err := Error.None
			switch rng_below(&rng, 11) {
			case 0:
				set_selection(&c, document.Selection{rng_below(&rng, length + 3), rng_below(&rng, length + 3)})
			case 1, 2:
				if room {
					applied, err = insert(&c, values[rng_below(&rng, uint(len(values)))])
					if applied {counts[.Edit] += 1}
				}
			case 3:
				if room {
					applied, err = insert_element(&c, rich.Image{"s", "a"})
					if applied {counts[.Image] += 1}
				}
			case 4:
				applied, err = toggle_style(&c, styles[rng_below(&rng, 4)])
				if applied {counts[.Format] += 1}
			case 5:
				applied, err = set_block_align(&c, rich.Block_Align(rng_below(&rng, 4)))
				if applied {counts[.Format] += 1}
			case 6, 7:
				if room {
					target := Optional_Range{}
					if rng_below(&rng, 2) == 0 {
						target = Optional_Range{true, UTF16_Range{rng_below(&rng, length + 3), rng_below(&rng, length + 3)}}
					}
					relative := Optional_Range{}
					if rng_below(&rng, 2) == 0 {
						relative = Optional_Range{true, UTF16_Range{rng_below(&rng, 4), rng_below(&rng, 4)}}
					}
					value := values[rng_below(&rng, uint(len(values)))]
					if rng_below(&rng, 2) == 0 {
						applied, err = replace_ime(&c, target, value, .Mark, relative)
						if applied {counts[.Mark] += 1}
					} else {
						applied, err = replace_ime(&c, target, value, .Commit, relative)
						if applied {counts[.Commit] += 1}
					}
				}
			case 8:
				applied, err = undo(&c)
				if applied {counts[.Undo] += 1}
			case 9:
				applied, err = redo(&c)
				if applied {counts[.Redo] += 1}
			case 10:
				unmark_text(&c)
			}
			testing.expectf(t, err == .None, "seed %d step %d: %v", seed, step, err)
			body := text(&c)
			testing.expectf(t, anchors_ok(&c), "seed %d step %d anchors", seed, step)
			for row in spans(&c) {
				testing.expectf(t, row.from < row.to && row.to <= uint(len(body)), "seed %d step %d span %v", seed, step, row)
			}
			sel := selection(&c)
			testing.expect(t, sel.anchor <= uint(len(body)) && sel.head <= uint(len(body)))
			testing.expect(t, is_boundary(body, sel.anchor) && is_boundary(body, sel.head))
			h := history(&c)
			testing.expectf(t, h.undo_text <= int(h.core_undo) && h.redo_text <= int(h.core_redo), "seed %d step %d depths %v", seed, step, h)
			testing.expect(t, h.undo <= RICH_HISTORY_MAX_ENTRIES && h.redo <= RICH_HISTORY_MAX_ENTRIES)
			if h.core_redo > uint(h.redo_text) {
				counts[.Stale_Core_Redo] += 1
			}
			// A save must always succeed and reload to the same text.
			if step % 25 == 0 {
				saved: codec.Encoded
				testing.expect(t, to_json(&c, &saved).code == .None)
				again: Rich_Commands
				if setup(t, &again, "") {
					testing.expect(t, load_json(&again, codec.json(&saved)).code == .None)
					testing.expect(t, text(&again) == body && len(elements(&again)) == len(elements(&c)))
					destroy(&again)
				}
				codec.encoded_destroy(&saved)
			}
		}
		destroy(&c)
	}
	for kind in Kind {
		testing.expectf(t, counts[kind] > 0, "no successful %v in any random history", kind)
	}
}

@(test)
test_destroy_is_repeatable_and_zeroes :: proc(t: ^testing.T) {
	c: Rich_Commands
	if !setup(t, &c, "abc") {return}
	testing.expect(t, done(insert(&c, "d")))
	destroy(&c)
	destroy(&c)
	testing.expect(t, !c.ready)
	z: Rich_Commands
	destroy(&z)
}

@(test)
test_style_on_follows_toggle :: proc(t: ^testing.T) {
	c: Rich_Commands
	if !setup(t, &c, "abcdef") {return}
	defer destroy(&c)
	cursor(&c, 2)
	testing.expect(t, !style_on(&c, .Bold))
	set_selection(&c, document.Selection{1, 5})
	testing.expect(t, done(toggle_style(&c, .Bold)))
	testing.expect(t, style_on(&c, .Bold))
	set_selection(&c, document.Selection{0, 6})
	testing.expect(t, !style_on(&c, .Bold))
	set_selection(&c, document.Selection{5, 1})
	testing.expect(t, done(toggle_style(&c, .Bold)))
	testing.expect(t, !style_on(&c, .Bold))
}
