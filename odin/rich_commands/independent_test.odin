#+test
package rich_commands

// Independent checks. Every expectation is a hand-computed constant, so none of
// these tests shares code or an oracle with the implementation. They reuse only
// the plain helpers of commands_test.odin (setup, done, rejected, cursor).

import "core:testing"
import document "../document"

// "a😀日": bytes a=[0,1) 😀=[1,5) 日=[5,8); UTF-16 units 0,1,3,4.
@(test)
test_independent_offset_table :: proc(t: ^testing.T) {
	value := "a😀日"
	byte_cases := [?][2]uint{{0, 0}, {1, 1}, {2, 1}, {3, 5}, {4, 8}, {5, 8}, {max(uint), 8}}
	for cs in byte_cases {
		testing.expect_value(t, utf16_to_byte(value, cs[0]), cs[1])
	}
	unit_cases := [?][2]uint{{0, 0}, {1, 1}, {2, 1}, {3, 1}, {4, 1}, {5, 3}, {6, 3}, {7, 3}, {8, 4}, {100, 4}}
	for cs in unit_cases {
		testing.expect_value(t, byte_to_utf16(value, cs[0]), cs[1])
	}
	// Reversed ranges keep their direction.
	testing.expect_value(t, utf16_range_to_bytes(value, UTF16_Range{4, 1}), document.Range{8, 1})
}

@(test)
test_independent_interior_cut_is_rejected_without_change :: proc(t: ^testing.T) {
	c: Rich_Commands
	if !setup(t, &c, "日") {
		return
	}
	defer destroy(&c)
	ok, err := edit(&c, document.Edit{1, 1, "x"}, document.selection_cursor(0), .Input_Type)
	testing.expect(t, rejected(ok, err))
	testing.expect_value(t, text(&c), "日")
	testing.expect_value(t, revision(&c), u64(0))
	testing.expect_value(t, history(&c).undo, 0)
}

@(test)
test_independent_insert_undo_redo_counts :: proc(t: ^testing.T) {
	c: Rich_Commands
	if !setup(t, &c, "ab") {
		return
	}
	defer destroy(&c)
	cursor(&c, 1)
	ok, err := insert(&c, "😀")
	testing.expect(t, done(ok, err))
	testing.expect_value(t, text(&c), "a😀b")
	testing.expect_value(t, selection(&c), document.selection_cursor(5))
	testing.expect_value(t, revision(&c), u64(1))
	h := history(&c)
	testing.expect_value(t, h.undo, 1)
	testing.expect_value(t, h.undo_text, 1)
	testing.expect_value(t, h.core_undo, uint(1))

	ok, err = undo(&c)
	testing.expect(t, done(ok, err))
	testing.expect_value(t, text(&c), "ab")
	testing.expect_value(t, revision(&c), u64(2))
	h = history(&c)
	testing.expect_value(t, h.redo, 1)
	testing.expect_value(t, h.core_redo, uint(1))

	ok, err = redo(&c)
	testing.expect(t, done(ok, err))
	testing.expect_value(t, text(&c), "a😀b")
	testing.expect_value(t, revision(&c), u64(3))

	// Nothing further to redo.
	ok, err = redo(&c)
	testing.expect(t, rejected(ok, err))
	testing.expect_value(t, revision(&c), u64(3))
}

@(test)
test_independent_ime_commit_then_mark :: proc(t: ^testing.T) {
	c: Rich_Commands
	if !setup(t, &c, "a😀b") {
		return
	}
	defer destroy(&c)
	// Units 1..3 cover the whole 😀 (bytes 1..5).
	ok, err := replace_ime(&c, Optional_Range{true, UTF16_Range{1, 3}}, "犬", .Commit)
	testing.expect(t, done(ok, err))
	testing.expect_value(t, text(&c), "a犬b")
	testing.expect_value(t, selection(&c), document.selection_cursor(4))
	testing.expect(t, !marked_text_range(&c).present)

	// Units 1..2 cover 犬 (bytes 1..4); the 猫 replacement becomes the mark.
	ok, err = replace_ime(&c, Optional_Range{true, UTF16_Range{1, 2}}, "猫", .Mark)
	testing.expect(t, done(ok, err))
	testing.expect_value(t, text(&c), "a猫b")
	m := marked_text_range(&c)
	testing.expect(t, m.present)
	testing.expect_value(t, m.value, UTF16_Range{1, 2})

	// Unmarking changes neither revision nor history.
	rev := revision(&c)
	depth := history(&c).undo
	unmark_text(&c)
	testing.expect(t, !marked_text_range(&c).present)
	testing.expect_value(t, revision(&c), rev)
	testing.expect_value(t, history(&c).undo, depth)
}

// A U+FFFC B: text row 12 at origin 5 puts the block at y 17 with height 19;
// the next row starts at 36.
@(test)
test_independent_stack_rows :: proc(t: ^testing.T) {
	s := stack_init(5)
	testing.expect_value(t, stack_y(&s), f32(5))
	push_text(&s, 12)
	testing.expect_value(t, stack_y(&s), f32(17))
	r := push_block(&s, 10, 80, 19)
	testing.expect_value(t, r, IRect{10, 17, 80, 19})
	testing.expect_value(t, stack_y(&s), f32(36))
	testing.expect_value(t, stack_height(&s), f32(31))
	// Heights under one pixel (and zero) take one row.
	r = push_block(&s, 0, 4, 0.2)
	testing.expect_value(t, r.h, i32(1))
	r = push_block(&s, 0, 4, 0)
	testing.expect_value(t, r.h, i32(1))
}
