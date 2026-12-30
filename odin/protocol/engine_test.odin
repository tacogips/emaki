#+test
package emaki_protocol

import "core:testing"
import editor "../editor"
import lasso "../lasso"
import rich "../rich"

// Explicit expected states are written by hand so that two paths sharing one
// bug still fail. The harness additionally derives the expected changed groups
// from field comparisons and requires direct and coded paths to agree.

video :: proc(src: string, duration: u64) -> rich.Video {
	return rich.Video{src = src, duration_ms = duration}
}

@(test)
test_stream_scenario :: proc(t: ^testing.T) {
	g: Fault
	alloc := begin_guard(&g)
	h: Harness
	harness_init(&h, t, "", alloc)
	r := expect_ok(&h, Start_Stream{})
	testing.expect_value(t, r.issued, Issued{true, .Stream, 0})
	testing.expect_value(t, r.patch.groups, Groups{.Entries})
	r = expect_ok(&h, Append_Stream{0, "hi"})
	testing.expect_value(t, r.patch.groups, Groups{.Entries})
	r = expect_ok(&h, Submit{}) // empty draft: nothing happens, stream 0 stays active
	testing.expect_value(t, r.patch.groups, Groups{})
	testing.expect(t, !r.issued.present, "an empty submit issues nothing")
	s := snapshot(&h.direct)
	testing.expect_value(t, s.entry_count, uint(1))
	row, _ := snapshot_entry(&h.direct, 0)
	testing.expect_value(t, row.content, "hi")
	testing.expect_value(t, row.streaming, true)
	harness_destroy(&h)
	end_guard(t, &g)
	free_all(context.temp_allocator)
}

@(test)
test_stream_interleaving_and_stale_ids :: proc(t: ^testing.T) {
	g: Fault
	alloc := begin_guard(&g)
	h: Harness
	harness_init(&h, t, "", alloc)
	expect_ok(&h, Start_Stream{}) // 0
	expect_ok(&h, Composer_Insert{"q"})
	r := expect_ok(&h, Submit{}) // 1, a User entry
	testing.expect_value(t, r.issued, Issued{true, .Stream, 1})
	testing.expect_value(t, r.patch.groups, Groups{.Composer, .Entries})
	r = expect_ok(&h, Start_Stream{}) // 2
	testing.expect_value(t, r.issued.id, u64(2))
	r = expect_ok(&h, Append_Stream{2, "x"})
	testing.expect_value(t, r.patch.groups, Groups{.Entries})
	r = expect_ok(&h, Append_Stream{0, "y"})
	testing.expect_value(t, r.patch.groups, Groups{.Entries})
	r = expect_ok(&h, Append_Stream{1, "z"}) // User entry is not streaming
	testing.expect_value(t, r.patch.groups, Groups{})
	r = expect_ok(&h, Append_Stream{99, "z"}) // future
	testing.expect_value(t, r.patch.groups, Groups{})
	r = expect_ok(&h, Append_Stream{2, ""}) // empty append
	testing.expect_value(t, r.patch.groups, Groups{})
	r = expect_ok(&h, Finish_Stream{2})
	testing.expect_value(t, r.patch.groups, Groups{.Entries})
	r = expect_ok(&h, Finish_Stream{2}) // repeated finish
	testing.expect_value(t, r.patch.groups, Groups{})
	r = expect_ok(&h, Append_Stream{2, "late"}) // finished
	testing.expect_value(t, r.patch.groups, Groups{})
	r = expect_ok(&h, Finish_Stream{77})
	testing.expect_value(t, r.patch.groups, Groups{})
	// A malformed chunk is refused even for a stale ID (direct path).
	_, err := dispatch(&h.direct, Append_Stream{99, "\xff"})
	testing.expect_value(t, err, Error.Invalid_Utf8)
	// Navigation: clamps to the last row, selects Normal, keeps the draft.
	expect_ok(&h, Composer_Insert{"draft"})
	r = expect_ok(&h, Navigate_History{1000})
	testing.expect_value(t, r.patch.groups, Groups{.Composer})
	s := snapshot(&h.direct)
	testing.expect_value(t, s.nav, Opt_Uint{true, 2})
	testing.expect_value(t, s.composer, "draft")
	r = expect_ok(&h, Navigate_History{1000}) // repeated
	testing.expect_value(t, r.patch.groups, Groups{})
	r = expect_ok(&h, Navigate_History{0})
	testing.expect_value(t, r.patch.groups, Groups{.Composer})
	harness_destroy(&h)
	// Empty history is unchanged.
	harness_init(&h, t, "", alloc)
	r = expect_ok(&h, Navigate_History{3})
	testing.expect_value(t, r.patch.groups, Groups{})
	harness_destroy(&h)
	end_guard(t, &g)
	free_all(context.temp_allocator)
}

@(test)
test_video_seek_survives_undo_and_dies_with_deletion :: proc(t: ^testing.T) {
	g: Fault
	alloc := begin_guard(&g)
	h: Harness
	harness_init(&h, t, "", alloc)
	r := expect_ok(&h, Insert_Element{0, video("x", 100)})
	testing.expect_value(t, r.issued, Issued{true, .Rich, 1})
	expect_ok(&h, Undo{})
	r = expect_ok(&h, Seek_Video{1, 5}) // absent: legal miss
	testing.expect_value(t, r.patch.groups, Groups{})
	expect_ok(&h, Redo{})
	r = expect_ok(&h, Seek_Video{1, 5})
	testing.expect_value(t, r.patch.groups, Groups{.Rich})
	r = expect_ok(&h, Seek_Video{1, 5}) // repeated
	testing.expect_value(t, r.patch.groups, Groups{})
	expect_ok(&h, Delete_Backward{})
	r = expect_ok(&h, Seek_Video{1, 6})
	testing.expect_value(t, r.patch.groups, Groups{})
	harness_destroy(&h)
	end_guard(t, &g)
	free_all(context.temp_allocator)
}

@(test)
test_identical_replacement_then_undo_keeps_element :: proc(t: ^testing.T) {
	g: Fault
	alloc := begin_guard(&g)
	h: Harness
	harness_init(&h, t, "hello", alloc)
	expect_ok(&h, Insert_Element{0, video("x", 100)})
	s := snapshot(&h.direct)
	testing.expect_value(t, s.text, "￼hello")
	testing.expect_value(t, s.selection.anchor, uint(3))
	testing.expect_value(t, s.selection.head, uint(3))
	testing.expect_value(t, s.revision, u64(1))
	expect_ok(&h, Set_Selection{3, 4})
	r := expect_ok(&h, Insert_Text{"h"}) // identical, nonempty: revision advances
	testing.expect(t, .Document in r.patch.groups, "an identical replacement is a document change")
	s = snapshot(&h.direct)
	testing.expect_value(t, s.revision, u64(2))
	testing.expect_value(t, s.history.undo, 2)
	expect_ok(&h, Undo{})
	s = snapshot(&h.direct)
	testing.expect_value(t, s.text, "￼hello")
	testing.expect_value(t, len(s.elements), 1)
	testing.expect_value(t, s.elements[0].pos, uint(0))
	testing.expect_value(t, s.selection.anchor, uint(3))
	testing.expect_value(t, s.selection.head, uint(4))
	r = expect_ok(&h, Seek_Video{1, 5})
	testing.expect_value(t, r.patch.groups, Groups{.Rich})
	expect_ok(&h, Undo{})
	s = snapshot(&h.direct)
	testing.expect_value(t, s.text, "hello")
	testing.expect_value(t, len(s.elements), 0)
	r = expect_ok(&h, Seek_Video{1, 9}) // stale
	testing.expect_value(t, r.patch.groups, Groups{})
	expect_ok(&h, Redo{})
	s = snapshot(&h.direct)
	v, _ := s.elements[0].media.(rich.Video)
	testing.expect_value(t, v.position_ms, u64(5)) // latest seek restored with the identity
	harness_destroy(&h)
	end_guard(t, &g)
	free_all(context.temp_allocator)
}

@(test)
test_branch_never_revives_ids :: proc(t: ^testing.T) {
	g: Fault
	alloc := begin_guard(&g)
	h: Harness
	harness_init(&h, t, "hello", alloc)
	expect_ok(&h, Insert_Element{0, video("a", 50)}) // id 1
	expect_ok(&h, Undo{})
	r := expect_ok(&h, Insert_Element{0, video("b", 50)}) // branch: id 2, not 1
	testing.expect_value(t, r.issued, Issued{true, .Rich, 2})
	r = expect_ok(&h, Seek_Video{1, 5})
	testing.expect_value(t, r.patch.groups, Groups{})
	r = expect_ok(&h, Redo{}) // redo cleared by the new edit
	testing.expect_value(t, r.patch.groups, Groups{})
	r = expect_ok(&h, Seek_Video{2, 5})
	testing.expect_value(t, r.patch.groups, Groups{.Rich})
	harness_destroy(&h)
	end_guard(t, &g)
	free_all(context.temp_allocator)
}

@(test)
test_insert_element_undo_restores_reversed_selection :: proc(t: ^testing.T) {
	g: Fault
	alloc := begin_guard(&g)
	h: Harness
	harness_init(&h, t, "hello", alloc)
	expect_ok(&h, Set_Selection{4, 1})
	expect_ok(&h, Insert_Element{0, rich.Image{"i", "alt"}})
	s := snapshot(&h.direct)
	testing.expect_value(t, s.text, "￼hello") // selected text is preserved, insertion is inline
	testing.expect_value(t, s.selection.anchor, uint(3))
	testing.expect_value(t, s.selection.head, uint(3))
	expect_ok(&h, Undo{})
	s = snapshot(&h.direct)
	testing.expect_value(t, s.selection.anchor, uint(4))
	testing.expect_value(t, s.selection.head, uint(1))
	testing.expect_value(t, s.selected, "ell")
	harness_destroy(&h)
	end_guard(t, &g)
	free_all(context.temp_allocator)
}

@(test)
test_stacked_anchors_and_marker_replacement :: proc(t: ^testing.T) {
	g: Fault
	alloc := begin_guard(&g)
	h: Harness
	harness_init(&h, t, "ab", alloc)
	expect_ok(&h, Insert_Element{1, video("a", 10)}) // id 1 at 1
	expect_ok(&h, Insert_Element{1, video("b", 10)}) // id 2 at 1, id 1 moves to 4
	s := snapshot(&h.direct)
	testing.expect_value(t, len(s.elements), 2)
	testing.expect_value(t, s.elements[0].id, u64(1))
	testing.expect_value(t, s.elements[0].pos, uint(4))
	testing.expect_value(t, s.elements[1].id, u64(2))
	testing.expect_value(t, s.elements[1].pos, uint(1))
	// Replace the marker of id 2 by a raw U+FFFC: the identity is gone.
	expect_ok(&h, Set_Selection{1, 4})
	r := expect_ok(&h, Insert_Text{"￼"})
	testing.expect(t, .Rich in r.patch.groups, "the replaced marker's row is removed")
	s = snapshot(&h.direct)
	testing.expect_value(t, len(s.elements), 1)
	testing.expect_value(t, s.elements[0].id, u64(1))
	expect_ok(&h, Undo{})
	s = snapshot(&h.direct)
	testing.expect_value(t, len(s.elements), 2)
	harness_destroy(&h)
	end_guard(t, &g)
	free_all(context.temp_allocator)
}

@(test)
test_canvas_ids_are_independent :: proc(t: ^testing.T) {
	g: Fault
	alloc := begin_guard(&g)
	h: Harness
	harness_init(&h, t, "", alloc)
	r := expect_ok(&h, Canvas_Add_Rect{5, 6, 1, 2}) // reversed endpoints preserved
	testing.expect_value(t, r.issued, Issued{true, .Canvas, 1})
	r = expect_ok(&h, Canvas_Add_Rect{min(i32), max(i32), 0, 0})
	testing.expect_value(t, r.issued, Issued{true, .Canvas, 2})
	r = expect_ok(&h, Start_Stream{})
	testing.expect_value(t, r.issued, Issued{true, .Stream, 0})
	r = expect_ok(&h, Canvas_Delete{1})
	testing.expect_value(t, r.patch.groups, Groups{.Canvas})
	r = expect_ok(&h, Canvas_Delete{1}) // missing
	testing.expect_value(t, r.patch.groups, Groups{})
	r = expect_ok(&h, Canvas_Undo{}) // restores shape 1 at its position
	testing.expect_value(t, r.patch.groups, Groups{.Canvas})
	s := snapshot(&h.direct)
	testing.expect_value(t, len(s.shapes), 2)
	testing.expect_value(t, s.shapes[0].id, u64(1))
	testing.expect_value(t, s.shapes[1].id, u64(2))
	r = expect_ok(&h, Canvas_Redo{})
	testing.expect_value(t, r.patch.groups, Groups{.Canvas})
	r = expect_ok(&h, Canvas_Redo{})
	testing.expect_value(t, r.patch.groups, Groups{})
	expect_ok(&h, Canvas_Undo{})
	expect_ok(&h, Canvas_Undo{})
	r = expect_ok(&h, Canvas_Undo{})
	testing.expect_value(t, r.patch.groups, Groups{.Canvas})
	testing.expect_value(t, len(snapshot(&h.direct).shapes), 0)
	r = expect_ok(&h, Canvas_Undo{})
	testing.expect_value(t, r.patch.groups, Groups{})
	r = expect_ok(&h, Canvas_Add_Rect{0, 0, 1, 1}) // undo never lowers the next ID
	testing.expect_value(t, r.issued.id, u64(3))
	harness_destroy(&h)
	end_guard(t, &g)
	free_all(context.temp_allocator)
}

@(test)
test_lasso_results_and_atomic_failure :: proc(t: ^testing.T) {
	g: Fault
	alloc := begin_guard(&g)
	h: Harness
	harness_init(&h, t, "hello world. second", alloc)
	ta := context.temp_allocator
	square := []lasso.Point{{0, 0}, {10, 0}, {10, 10}, {0, 10}}
	hit := Lasso_Target{lasso.Box{1, 1, 2, 2}, Text_Span{0, 0, 5}}
	far := Lasso_Target{lasso.Box{100, 100, 101, 101}, Text_Span{7, 0, 1}} // not hit: block 7 never resolved
	r := expect_ok(&h, Lasso_Select{square, []Lasso_Target{hit, far}})
	testing.expect_value(t, r.patch.groups, Groups{.Lasso})
	testing.expect(t, snapshot(&h.direct).has_lasso, "a hit selects")
	r = expect_ok(&h, Lasso_Select{square, []Lasso_Target{hit, far}}) // equal repeat
	testing.expect_value(t, r.patch.groups, Groups{})
	// A hit on an unavailable block fails atomically and keeps the old result.
	bad := Lasso_Target{lasso.Box{1, 1, 2, 2}, Text_Span{7, 0, 1}}
	_, err := step(&h, Lasso_Select{square, []Lasso_Target{bad}})
	testing.expect_value(t, err, Error.Missing_Block)
	testing.expect(t, snapshot(&h.direct).has_lasso, "failure keeps the previous result")
	// Edit afterwards: the stored result is a historical value.
	before_text := snapshot(&h.direct).lasso.text
	saved := make([]u8, len(before_text), ta)
	copy(saved, before_text)
	expect_ok(&h, Set_Selection{0, 5})
	expect_ok(&h, Insert_Text{"X"})
	testing.expect_value(t, snapshot(&h.direct).lasso.text, string(saved))
	// Media-only hit.
	media := Lasso_Target{lasso.Box{1, 1, 2, 2}, Media_Element{9}}
	r = expect_ok(&h, Lasso_Select{square, []Lasso_Target{media, media}})
	testing.expect_value(t, r.patch.groups, Groups{.Lasso})
	testing.expect_value(t, len(snapshot(&h.direct).lasso.media), 2) // duplicates keep order
	// Fewer than three points or no hits clears once.
	r = expect_ok(&h, Lasso_Select{square[:2], []Lasso_Target{hit}})
	testing.expect_value(t, r.patch.groups, Groups{.Lasso})
	r = expect_ok(&h, Lasso_Select{square[:2], []Lasso_Target{hit}})
	testing.expect_value(t, r.patch.groups, Groups{})
	harness_destroy(&h)
	end_guard(t, &g)
	free_all(context.temp_allocator)
}

@(test)
test_selection_floor_and_deletion :: proc(t: ^testing.T) {
	g: Fault
	alloc := begin_guard(&g)
	h: Harness
	text := "a€\U0001F600b" // 1 + 3 + 4 + 1 = 9 bytes
	harness_init(&h, t, text, alloc)
	bounds := [?]uint{0, 1, 4, 8, 9}
	is_bound :: proc(p: uint) -> bool {
		return p == 0 || p == 1 || p == 4 || p == 8 || p == 9
	}
	floor :: proc(p: uint) -> uint {
		q := min(p, 9)
		for !is_bound(q) {
			q -= 1
		}
		return q
	}
	offsets := [?]uint{0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, max(uint)}
	for a in offsets {
		for b in offsets {
			expect_ok(&h, Set_Selection{a, b})
			s := snapshot(&h.direct)
			testing.expect_value(t, s.selection.anchor, floor(a))
			testing.expect_value(t, s.selection.head, floor(b))
		}
	}
	_ = bounds
	expect_ok(&h, Set_Selection{9, 9})
	for _ in 0 ..< 5 {
		expect_ok(&h, Delete_Backward{}) // removes whole scalars
	}
	testing.expect_value(t, snapshot(&h.direct).text, "")
	r := expect_ok(&h, Delete_Backward{}) // at the boundary: nothing
	testing.expect_value(t, r.patch.groups, Groups{})
	r = expect_ok(&h, Delete_Forward{})
	testing.expect_value(t, r.patch.groups, Groups{})
	harness_destroy(&h)
	end_guard(t, &g)
	free_all(context.temp_allocator)
}

@(test)
test_unicode_text_round_trip :: proc(t: ^testing.T) {
	g: Fault
	alloc := begin_guard(&g)
	h: Harness
	harness_init(&h, t, "", alloc)
	pieces := [?]string{"", " ", "\t", "\\", "\x00", " ", " ", "é", "\U0001F600", "漢字", "�", "￼", "\r\n", "\n", "ab\ncd"}
	want := make([dynamic]u8, context.temp_allocator)
	for p in pieces {
		expect_ok(&h, Insert_Text{p})
		append(&want, p)
		testing.expect_value(t, snapshot(&h.direct).text, string(want[:]))
	}
	harness_destroy(&h)
	end_guard(t, &g)
	free_all(context.temp_allocator)
}

@(test)
test_history_depth_and_entry_cap :: proc(t: ^testing.T) {
	g: Fault
	alloc := begin_guard(&g)
	e: Engine
	testing.expect_value(t, engine_init(&e, "", alloc), Error.None)
	for _ in 0 ..< 1100 {
		_, err := dispatch(&e, Insert_Text{"a"})
		testing.expect_value(t, err, Error.None)
	}
	s := snapshot(&e)
	testing.expect_value(t, s.history.undo, 1000)
	undone := 0
	for {
		r, err := dispatch(&e, Undo{})
		testing.expect_value(t, err, Error.None)
		if r.patch.groups == {} {
			break
		}
		undone += 1
	}
	testing.expect_value(t, undone, 1000)
	testing.expect_value(t, len(snapshot(&e).text), 100)
	redone := 0
	for {
		r, _ := dispatch(&e, Redo{})
		if r.patch.groups == {} {
			break
		}
		redone += 1
	}
	testing.expect_value(t, redone, 1000)
	engine_destroy(&e)
	engine_destroy(&e) // repeatable
	end_guard(t, &g)
}

@(test)
test_exhaustion_and_overflow_preserve_state :: proc(t: ^testing.T) {
	g: Fault
	alloc := begin_guard(&g)
	e: Engine
	testing.expect_value(t, engine_init(&e, "abc", alloc), Error.None)
	e.next_rich = max(u64)
	before := serialize(&e)
	_, err := dispatch(&e, Insert_Element{0, video("x", 1)})
	testing.expect_value(t, err, Error.Id_Exhausted)
	testing.expect(t, serialize(&e) == before, "exhaustion changed state")
	e.next_rich = 1
	e.cmds.revision = max(u64)
	before = serialize(&e)
	for cmd in ([]Command{Insert_Text{"x"}, Insert_Element{0, video("x", 1)}}) {
		_, err = dispatch(&e, cmd)
		testing.expect_value(t, err, Error.Overflow)
	}
	testing.expect(t, serialize(&e) == before, "overflow changed state")
	engine_destroy(&e)
	end_guard(t, &g)
	free_all(context.temp_allocator)
}

@(test)
test_scroll_matches_editor_engine :: proc(t: ^testing.T) {
	g: Fault
	alloc := begin_guard(&g)
	text_b := make([dynamic]u8, context.temp_allocator)
	for i in 0 ..< 40 {
		append(&text_b, "line\n")
		_ = i
	}
	text := string(text_b[:])
	e: Engine
	testing.expect_value(t, engine_init(&e, text, alloc), Error.None)
	ed: editor.Engine
	testing.expect_value(t, editor.engine_init(&ed, text, editor.config_default(), alloc), editor.Error.None)

	scroll_values := [?]i64{-5, 0, 7, 100, 199, 200, 201, 100000, max(i64), min(i64), 200, 200}
	for v in scroll_values {
		_, err := dispatch(&e, Scroll_To{v})
		testing.expect_value(t, err, Error.None)
		editor.engine_scroll_to(&ed, f32(v))
		testing.expect_value(t, e.scroll, editor.engine_scroll_top(&ed))
	}
	testing.expect_value(t, e.scroll, f32(200)) // 41 lines * 20 - 600
	// Caret reveal and edits, with the two engines synchronized before each
	// step. Where the editor leaves a stale scroll after shrinking, the
	// protocol clamps it (documented difference), so compare against the clamp.
	cmds := [?]Command{
		Set_Selection{0, 0},
		Insert_Text{"x"},
		Set_Selection{5 * 30, 5 * 30},
		Insert_Text{"y\n"},
		Delete_Backward{},
		Undo{},
		Redo{},
		Delete_Forward{},
		Set_Selection{0, 1000},
		Insert_Text{""},
		Undo{},
	}
	for c in cmds {
		editor.engine_scroll_to(&ed, e.scroll)
		_, err := dispatch(&e, c)
		testing.expect_value(t, err, Error.None)
		switch v in c {
		case Insert_Text:
			_, _ = editor.engine_insert_text(&ed, v.text)
		case Delete_Backward:
			_, _ = editor.engine_delete_backward(&ed)
		case Delete_Forward:
			_, _ = editor.engine_delete_forward(&ed)
		case Undo:
			_, _ = editor.engine_undo(&ed)
		case Redo:
			_, _ = editor.engine_redo(&ed)
		case Set_Selection:
			editor.engine_set_selection(&ed, {v.anchor, v.head})
		case Scroll_To, Insert_Element, Seek_Video, Canvas_Add_Rect, Canvas_Delete, Canvas_Undo, Canvas_Redo, Composer_Insert, Submit, Start_Stream, Append_Stream, Finish_Stream, Navigate_History, Lasso_Select:
		}
		testing.expect_value(t, snapshot(&e).text, editor.engine_text(&ed))
		sel := editor.engine_selection(&ed)
		testing.expect_value(t, snapshot(&e).selection.anchor, sel.anchor)
		testing.expect_value(t, snapshot(&e).selection.head, sel.head)
		want := editor.engine_scroll_top(&ed)
		max_top := max(f32(0), f32(line_count_of(snapshot(&e).text)) * 20 - 600)
		if want > max_top {
			want = max_top
		}
		testing.expect_value(t, e.scroll, want)
	}
	editor.engine_destroy(&ed)
	engine_destroy(&e)
	end_guard(t, &g)
	free_all(context.temp_allocator)
}

// Independent line count: one plus the number of LF bytes.
line_count_of :: proc(text: string) -> int {
	n := 1
	for b in transmute([]u8)text {
		if b == '\n' {
			n += 1
		}
	}
	return n
}

// ---------------------------------------------------------------------------
// Fixed-seed corpus (xorshift 0x12345678, 500 steps)

random_commands :: proc(n: int, seed_in: u64) -> []Command {
	choices := fixtures()
	pieces := [6]string{"", " ", "\n", "\\", "\U0001F600", "￼"}
	out := make([]Command, n, context.temp_allocator)
	seed := seed_in
	for i in 0 ..< n {
		seed ~= seed << 13
		seed ~= seed >> 7
		seed ~= seed << 17
		c := choices[int(seed % u64(len(choices)))].cmd
		if _, ok := c.(Insert_Text); ok {
			count := int((seed >> 16) % 4)
			piece := pieces[int((seed >> 8) % 6)]
			b := make([dynamic]u8, context.temp_allocator)
			for _ in 0 ..< count {
				append(&b, piece)
			}
			c = Insert_Text{string(b[:])}
		}
		out[i] = c
	}
	return out
}

@(test)
test_fixed_seed_direct_and_coded_agree :: proc(t: ^testing.T) {
	g: Fault
	alloc := begin_guard(&g)
	cmds := random_commands(500, 0x12345678)
	h: Harness
	harness_init(&h, t, "hello", alloc)
	for c in cmds {
		// every command round-trips by value and bytes
		enc: Encoded
		if encode(c, &enc, alloc) == .None {
			dec: Decoded
			testing.expect_value(t, decode(enc.bytes, &dec, alloc), Error.None)
			testing.expect(t, command_equal(dec.command, c), "round trip")
			decoded_destroy(&dec)
		}
		encoded_destroy(&enc)
		step(&h, c)
	}
	harness_destroy(&h)
	end_guard(t, &g)
	free_all(context.temp_allocator)
}

// Fails each successive allocation of every command in turn. A failed call must
// leave F untouched; a later retry must match a control engine.
sweep :: proc(t: ^testing.T, cmds: []Command, coded: bool) {
	g: Fault
	alloc := begin_guard(&g)
	control, victim: Engine
	testing.expect_value(t, engine_init(&control, "hello", context.allocator), Error.None)
	testing.expect_value(t, engine_init(&victim, "hello", alloc), Error.None)
	for c, idx in cmds {
		rc, rerr := dispatch(&control, c)
		before := serialize(&victim)
		done := false
		for ordinal in 0 ..< 64 {
			fault_reset(&g, ordinal)
			res: Result
			err: Error
			if coded {
				enc: Encoded
				if eerr := encode(c, &enc, alloc); eerr != .None {
					testing.expect_value(t, eerr, Error.Out_Of_Memory)
					continue
				}
				res, err = dispatch_encoded(&victim, enc.bytes)
				encoded_destroy(&enc)
			} else {
				res, err = dispatch(&victim, c)
			}
			if err == .Out_Of_Memory {
				testing.expectf(t, serialize(&victim) == before, "step %d ordinal %d: OOM changed state", idx, ordinal)
				continue
			}
			testing.expect_value(t, err, rerr)
			testing.expect_value(t, res, rc)
			done = true
			break
		}
		fault_reset(&g, -1)
		testing.expectf(t, done, "step %d never succeeded", idx)
		testing.expectf(t, serialize(&victim) == serialize(&control), "step %d diverged from control", idx)
	}
	engine_destroy(&victim)
	engine_destroy(&control)
	end_guard(t, &g)
	// The caller owns the scratch space, including any borrowed command payloads.
}

@(test)
test_allocation_failure_sweep_direct :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	sweep(t, random_commands(80, 0x9e3779b9), false)
}

@(test)
test_allocation_failure_sweep_coded :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	sweep(t, random_commands(80, 0x2545f491), true)
}

@(test)
test_init_allocation_failures :: proc(t: ^testing.T) {
	g: Fault
	alloc := begin_guard(&g)
	for ordinal in 0 ..< 24 {
		e: Engine
		fault_reset(&g, ordinal)
		err := engine_init(&e, "hello", alloc)
		fault_reset(&g, -1)
		if err == .None {
			engine_destroy(&e)
		} else {
			testing.expect_value(t, err, Error.Out_Of_Memory)
			testing.expect(t, !e.ready, "failed init must leave zero")
		}
	}
	e: Engine
	testing.expect_value(t, engine_init(&e, "\xff", alloc), Error.Invalid_Utf8)
	end_guard(t, &g)
}

@(test)
test_aliasing_of_live_views :: proc(t: ^testing.T) {
	g: Fault
	alloc := begin_guard(&g)
	h: Harness
	harness_init(&h, t, "abc", alloc)
	// InsertText of the selected text itself.
	expect_ok(&h, Set_Selection{0, 3})
	expect_ok(&h, Insert_Text{snapshot(&h.direct).selected})
	// A substring of the live document.
	expect_ok(&h, Insert_Text{snapshot(&h.direct).text[1:3]})
	// Composer aliasing and entry growth aliasing.
	expect_ok(&h, Composer_Insert{"abcd"})
	expect_ok(&h, Composer_Insert{snapshot(&h.direct).composer[1:3]})
	expect_ok(&h, Start_Stream{})
	expect_ok(&h, Append_Stream{0, "0123456789abcdef"})
	for _ in 0 ..< 6 {
		row, _ := snapshot_entry(&h.direct, 0)
		_, err := step(&h, Append_Stream{0, row.content})
		testing.expect_value(t, err, Error.None)
	}
	row, _ := snapshot_entry(&h.direct, 0)
	testing.expect_value(t, len(row.content), 16 * 64)
	harness_destroy(&h)

	// Encoding a command that borrows the very Encoded it replaces.
	enc: Encoded
	testing.expect_value(t, encode(Insert_Text{"abc"}, &enc, alloc), Error.None)
	borrowed := string(enc.bytes[9:])
	testing.expect_value(t, encode(Insert_Text{borrowed}, &enc, alloc), Error.None)
	testing.expect_value(t, string(enc.bytes), "EMP\x01\x01\x03\x00\x00\x00abc")
	encoded_destroy(&enc)
	encoded_destroy(&enc)
	end_guard(t, &g)
	free_all(context.temp_allocator)
}

@(test)
test_sequence_runners_stop_at_first_error :: proc(t: ^testing.T) {
	g: Fault
	alloc := begin_guard(&g)
	e: Engine
	testing.expect_value(t, engine_init(&e, "", alloc), Error.None)
	cmds := []Command{Insert_Text{"a"}, Insert_Text{"\xff"}, Insert_Text{"b"}}
	results := make([]Result, 3, context.temp_allocator)
	n, err := run_direct(&e, cmds, results)
	testing.expect_value(t, n, 1)
	testing.expect_value(t, err, Error.Invalid_Utf8)
	testing.expect_value(t, snapshot(&e).text, "a") // earlier commits stand
	testing.expect_value(t, results[0].patch.revision, u64(1))
	frames := [][]u8{{0x45, 0x4d, 0x50, 1, 2}, {0x45, 0x4d, 0x50, 1, 99}, {0x45, 0x4d, 0x50, 1, 2}}
	n, err = run_encoded(&e, frames, results)
	testing.expect_value(t, n, 1)
	testing.expect_value(t, err, Error.Invalid_Command)
	testing.expect_value(t, snapshot(&e).text, "")
	_, err = run_direct(&e, cmds, results[:1])
	testing.expect_value(t, err, Error.Invalid_Data)
	engine_destroy(&e)
	end_guard(t, &g)
	free_all(context.temp_allocator)
}
