#+test
package emaki_protocol

import "core:testing"
import lasso "../lasso"
import rich "../rich"

// Hand-written typed commands paired with hand-written canonical bytes. The
// bytes come from the table in design.md, not from the encoder.

Fixture :: struct {
	name:  string,
	tag:   u8,
	cmd:   Command,
	bytes: []u8,
}

fixtures :: proc() -> []Fixture {
	ta := context.temp_allocator
	poly := make([]lasso.Point, 3, ta)
	poly[0] = {0, 0}
	poly[1] = {10, 0}
	poly[2] = {10, 10}
	targets := make([]Lasso_Target, 2, ta)
	targets[0] = Lasso_Target{lasso.Box{1, 1, 2, 2}, Text_Span{0, 0, 1}}
	targets[1] = Lasso_Target{lasso.Box{1, 1, 2, 2}, Media_Element{1}}
	list := make([dynamic]Fixture, ta)
	add :: proc(list: ^[dynamic]Fixture, name: string, tag: u8, cmd: Command, bytes: []u8) {
		// Slice literals belong to this call frame. Keep an independent
		// copy alive for all consumers after fixtures returns.
		owned := make([]u8, len(bytes), context.temp_allocator)
		copy(owned, bytes)
		append(list, Fixture{name, tag, cmd, owned})
	}
	add(&list, "insert_text", 1, Insert_Text{" \\s\n😀\ufffc"}, []u8{0x45, 0x4d, 0x50, 1, 1, 11, 0, 0, 0, 0x20, 0x5c, 0x73, 0x0a, 0xf0, 0x9f, 0x98, 0x80, 0xef, 0xbf, 0xbc})
	add(&list, "insert_text_empty", 1, Insert_Text{""}, []u8{0x45, 0x4d, 0x50, 1, 1, 0, 0, 0, 0})
	add(&list, "delete_backward", 2, Delete_Backward{}, []u8{0x45, 0x4d, 0x50, 1, 2})
	add(&list, "delete_forward", 3, Delete_Forward{}, []u8{0x45, 0x4d, 0x50, 1, 3})
	add(&list, "set_selection", 4, Set_Selection{2, 3}, []u8{0x45, 0x4d, 0x50, 1, 4, 2, 0, 0, 0, 0, 0, 0, 0, 3, 0, 0, 0, 0, 0, 0, 0})
	add(&list, "set_selection_max", 4, Set_Selection{max(uint), 0x0102030405060708}, []u8{0x45, 0x4d, 0x50, 1, 4, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 8, 7, 6, 5, 4, 3, 2, 1})
	add(&list, "undo", 5, Undo{}, []u8{0x45, 0x4d, 0x50, 1, 5})
	add(&list, "redo", 6, Redo{}, []u8{0x45, 0x4d, 0x50, 1, 6})
	add(&list, "scroll_neg", 7, Scroll_To{-4}, []u8{0x45, 0x4d, 0x50, 1, 7, 0xfc, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff})
	add(&list, "scroll_min", 7, Scroll_To{min(i64)}, []u8{0x45, 0x4d, 0x50, 1, 7, 0, 0, 0, 0, 0, 0, 0, 0x80})
	add(&list, "insert_image", 8, Insert_Element{0, rich.Image{"", "a"}}, []u8{0x45, 0x4d, 0x50, 1, 8, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0, 0, 0, 0x61})
	add(
		&list,
		"insert_video_poster_empty",
		8,
		Insert_Element{0, rich.Video{src = "s", poster = {true, ""}, duration_ms = 42, playing = true, position_ms = 2}},
		[]u8{0x45, 0x4d, 0x50, 1, 8, 0, 0, 0, 0, 0, 0, 0, 0, 2, 1, 0, 0, 0, 0x73, 1, 0, 0, 0, 0, 42, 0, 0, 0, 0, 0, 0, 0, 1, 2, 0, 0, 0, 0, 0, 0, 0},
	)
	add(
		&list,
		"insert_video_no_poster",
		8,
		Insert_Element{3, rich.Video{src = "x", duration_ms = 100}},
		[]u8{0x45, 0x4d, 0x50, 1, 8, 3, 0, 0, 0, 0, 0, 0, 0, 2, 1, 0, 0, 0, 0x78, 0, 100, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0},
	)
	add(&list, "insert_custom", 8, Insert_Element{1, rich.Custom{"x", "y"}}, []u8{0x45, 0x4d, 0x50, 1, 8, 1, 0, 0, 0, 0, 0, 0, 0, 3, 1, 0, 0, 0, 0x78, 1, 0, 0, 0, 0x79})
	add(&list, "seek", 9, Seek_Video{1, 12}, []u8{0x45, 0x4d, 0x50, 1, 9, 1, 0, 0, 0, 0, 0, 0, 0, 12, 0, 0, 0, 0, 0, 0, 0})
	add(&list, "canvas_add", 10, Canvas_Add_Rect{1, 2, 3, 4}, []u8{0x45, 0x4d, 0x50, 1, 10, 1, 0, 0, 0, 2, 0, 0, 0, 3, 0, 0, 0, 4, 0, 0, 0})
	add(&list, "canvas_add_neg", 10, Canvas_Add_Rect{-1, min(i32), max(i32), 0}, []u8{0x45, 0x4d, 0x50, 1, 10, 0xff, 0xff, 0xff, 0xff, 0, 0, 0, 0x80, 0xff, 0xff, 0xff, 0x7f, 0, 0, 0, 0})
	add(&list, "canvas_delete", 11, Canvas_Delete{1}, []u8{0x45, 0x4d, 0x50, 1, 11, 1, 0, 0, 0, 0, 0, 0, 0})
	add(&list, "canvas_undo", 12, Canvas_Undo{}, []u8{0x45, 0x4d, 0x50, 1, 12})
	add(&list, "canvas_redo", 13, Canvas_Redo{}, []u8{0x45, 0x4d, 0x50, 1, 13})
	add(&list, "composer_insert", 14, Composer_Insert{"ab"}, []u8{0x45, 0x4d, 0x50, 1, 14, 2, 0, 0, 0, 0x61, 0x62})
	add(&list, "submit", 15, Submit{}, []u8{0x45, 0x4d, 0x50, 1, 15})
	add(&list, "start", 16, Start_Stream{}, []u8{0x45, 0x4d, 0x50, 1, 16})
	add(&list, "append", 17, Append_Stream{0, "hi"}, []u8{0x45, 0x4d, 0x50, 1, 17, 0, 0, 0, 0, 0, 0, 0, 0, 2, 0, 0, 0, 0x68, 0x69})
	add(&list, "finish", 18, Finish_Stream{0}, []u8{0x45, 0x4d, 0x50, 1, 18, 0, 0, 0, 0, 0, 0, 0, 0})
	add(&list, "navigate", 19, Navigate_History{2}, []u8{0x45, 0x4d, 0x50, 1, 19, 2, 0, 0, 0, 0, 0, 0, 0})
	add(
		&list,
		"lasso_mixed",
		20,
		Lasso_Select{poly, targets},
		[]u8{
			0x45, 0x4d, 0x50, 1, 20,
			3, 0, 0, 0,
			0, 0, 0, 0, 0, 0, 0, 0,
			10, 0, 0, 0, 0, 0, 0, 0,
			10, 0, 0, 0, 10, 0, 0, 0,
			2, 0, 0, 0,
			1, 0, 0, 0, 1, 0, 0, 0, 2, 0, 0, 0, 2, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0,
			1, 0, 0, 0, 1, 0, 0, 0, 2, 0, 0, 0, 2, 0, 0, 0, 2, 1, 0, 0, 0, 0, 0, 0, 0,
		},
	)
	add(&list, "lasso_empty", 20, Lasso_Select{}, []u8{0x45, 0x4d, 0x50, 1, 20, 0, 0, 0, 0, 0, 0, 0, 0})
	return list[:]
}

bytes_of :: proc(s: string) -> []u8 {
	return transmute([]u8)s
}

@(test)
test_every_tag_matches_literal_bytes :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	seen: [21]bool
	for f in fixtures() {
		seen[f.tag] = true
		size, serr := command_size(f.cmd)
		testing.expect_value(t, serr, Error.None)
		testing.expectf(t, size == len(f.bytes), "%s: size %d want %d", f.name, size, len(f.bytes))
		testing.expect_value(t, command_tag(f.cmd), f.tag)

		enc: Encoded
		testing.expect_value(t, encode(f.cmd, &enc), Error.None)
		testing.expectf(t, string(enc.bytes) == string(f.bytes), "%s: encoded bytes differ: %v", f.name, enc.bytes)
		encoded_destroy(&enc)

		dec: Decoded
		testing.expect_value(t, decode(f.bytes, &dec), Error.None)
		testing.expectf(t, command_equal(dec.command, f.cmd), "%s: decoded command differs", f.name)
		// encode(decode(b)) = b for accepted b.
		testing.expect_value(t, encode(dec.command, &enc), Error.None)
		testing.expectf(t, string(enc.bytes) == string(f.bytes), "%s: re-encoding differs", f.name)
		encoded_destroy(&enc)
		decoded_destroy(&dec)
	}
	for tag in 1 ..= 20 {
		testing.expectf(t, seen[tag], "tag %d has no fixture", tag)
	}
}

@(test)
test_decoded_views_are_independent_of_input :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	frame := []u8{0x45, 0x4d, 0x50, 1, 14, 2, 0, 0, 0, 0x61, 0x62}
	dec: Decoded
	defer decoded_destroy(&dec)
	testing.expect_value(t, decode(frame, &dec), Error.None)
	for i in 0 ..< len(frame) {
		frame[i] = 0xAA // poison the source
	}
	c, ok := dec.command.(Composer_Insert)
	testing.expect(t, ok && c.text == "ab", "decoded text must not alias the source")
	// Replacing from the decoded frame itself must be safe.
	own := dec.frame
	testing.expect_value(t, decode(own, &dec), Error.None)
	c2, ok2 := dec.command.(Composer_Insert)
	testing.expect(t, ok2 && c2.text == "ab", "self-aliased decode")
}

@(test)
test_strict_refusal :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	for f in fixtures() {
		// every strict prefix
		for n in 0 ..< len(f.bytes) {
			dec: Decoded
			err := decode(f.bytes[:n], &dec)
			testing.expectf(t, err != .None, "%s: prefix %d accepted", f.name, n)
			testing.expect(t, dec.frame == nil, "failed decode must leave destination untouched")
		}
		// extra suffix
		longer := make([]u8, len(f.bytes) + 1, context.temp_allocator)
		copy(longer, f.bytes)
		dec: Decoded
		testing.expect_value(t, decode(longer, &dec), Error.Malformed_Frame)
		// wrong magic and version
		for pos in 0 ..< 4 {
			mut := make([]u8, len(f.bytes), context.temp_allocator)
			copy(mut, f.bytes)
			mut[pos] ~= 0x01
			testing.expect_value(t, decode(mut, &dec), Error.Malformed_Frame)
		}
	}
	bad := [][]u8 {
		{}, // empty
		{0x45, 0x4d, 0x50, 1}, // no tag
		{0x45, 0x4d, 0x50, 1, 0}, // tag 0
		{0x45, 0x4d, 0x50, 1, 21}, // tag 21
		{0x45, 0x4d, 0x50, 1, 255},
		{0x45, 0x4d, 0x50, 2, 2}, // unknown version
		// legacy lines and spellings
		bytes_of("Bogus 1"),
		bytes_of("InsertText"),
		bytes_of("SetSelection a b"),
		bytes_of("InsertText a\nb"),
		bytes_of("LassoSelect 18446744073709551615"),
		// nested media tag 0 and 4
		{0x45, 0x4d, 0x50, 1, 8, 0, 0, 0, 0, 0, 0, 0, 0, 0},
		{0x45, 0x4d, 0x50, 1, 8, 0, 0, 0, 0, 0, 0, 0, 0, 4},
		// video poster flag 2
		{0x45, 0x4d, 0x50, 1, 8, 0, 0, 0, 0, 0, 0, 0, 0, 2, 0, 0, 0, 0, 2},
		// video playing flag 2
		{0x45, 0x4d, 0x50, 1, 8, 0, 0, 0, 0, 0, 0, 0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0},
		// invalid UTF-8: lone continuation, overlong NUL, surrogate, truncated
		{0x45, 0x4d, 0x50, 1, 1, 1, 0, 0, 0, 0x80},
		{0x45, 0x4d, 0x50, 1, 1, 2, 0, 0, 0, 0xc0, 0x80},
		{0x45, 0x4d, 0x50, 1, 1, 3, 0, 0, 0, 0xed, 0xa0, 0x80},
		{0x45, 0x4d, 0x50, 1, 1, 2, 0, 0, 0, 0xe2, 0x82},
		{0x45, 0x4d, 0x50, 1, 14, 1, 0, 0, 0, 0xff},
		// u32 max length and counts
		{0x45, 0x4d, 0x50, 1, 1, 0xff, 0xff, 0xff, 0xff},
		{0x45, 0x4d, 0x50, 1, 20, 0xff, 0xff, 0xff, 0xff},
		{0x45, 0x4d, 0x50, 1, 20, 0, 0, 0, 0, 0xff, 0xff, 0xff, 0xff},
		// point count needs bytes that are not there
		{0x45, 0x4d, 0x50, 1, 20, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0},
		// unknown target tags
		{0x45, 0x4d, 0x50, 1, 20, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0},
	}
	for b in bad {
		dec: Decoded
		testing.expectf(t, decode(b, &dec) != .None, "accepted %v", b)
	}
}

@(test)
test_error_classes :: proc(t: ^testing.T) {
	dec: Decoded
	testing.expect_value(t, decode({0x45, 0x4d, 0x50, 1, 21}, &dec), Error.Invalid_Command)
	testing.expect_value(t, decode({0x45, 0x4d, 0x50, 1, 1, 1, 0, 0, 0, 0x80}, &dec), Error.Invalid_Utf8)
	testing.expect_value(t, decode({0x45, 0x4d, 0x50, 1, 1, 1, 0, 4, 0}, &dec), Error.Limit_Exceeded) // 262,145
	testing.expect_value(t, decode({0x45, 0x4d, 0x50, 1, 20, 0x01, 0x10, 0, 0}, &dec), Error.Limit_Exceeded) // 4,097 points
	testing.expect_value(t, decode({0x45, 0x4d, 0x50, 1, 1, 4, 0, 0, 0, 0x61}, &dec), Error.Malformed_Frame)
	var: Command
	_, serr := command_size(var)
	testing.expect_value(t, serr, Error.Invalid_Command)
	enc: Encoded
	testing.expect_value(t, encode(nil, &enc), Error.Invalid_Command)
	testing.expect(t, enc.bytes == nil, "failed encode must leave destination zero")
}

@(test)
test_exact_bounds :: proc(t: ^testing.T) {
	// One string: exactly MAX_STRING and one beyond.
	ok_text := make([]u8, MAX_STRING, context.temp_allocator)
	for i in 0 ..< len(ok_text) {
		ok_text[i] = 'a'
	}
	defer free_all(context.temp_allocator)
	_, e1 := command_size(Insert_Text{string(ok_text)})
	testing.expect_value(t, e1, Error.None)
	big := make([]u8, MAX_STRING + 1, context.temp_allocator)
	for i in 0 ..< len(big) {
		big[i] = 'a'
	}
	_, e2 := command_size(Insert_Text{string(big)})
	testing.expect_value(t, e2, Error.Limit_Exceeded)

	// Frame bound with several fields: custom = header 5 + anchor 8 + tag 1 +
	// two S (4 + n each). Max frame is 1,048,576.
	a := string(ok_text)
	// 5 + 8 + 1 + 4 + 262144 + 4 + 262144 = 524,310: fine.
	_, e3 := command_size(Insert_Element{0, rich.Custom{a, a}})
	testing.expect_value(t, e3, Error.None)
	// No legal field combination reaches MAX_FRAME (at most two S fields plus
	// scalars, or the maximal lasso product below), so the outer bound is only
	// exercised by oversized garbage in test_oversized_frame_refused_before_scan.
	// Check the exact size of the largest legal lasso frame instead.
	poly := make([]lasso.Point, MAX_LASSO, context.temp_allocator)
	targets := make([]Lasso_Target, MAX_LASSO, context.temp_allocator)
	for i in 0 ..< MAX_LASSO {
		targets[i] = Lasso_Target{{}, Text_Span{}}
	}
	size, e4 := command_size(Lasso_Select{poly, targets})
	testing.expect_value(t, e4, Error.None)
	testing.expect_value(t, size, 5 + 4 + 8 * MAX_LASSO + 4 + 41 * MAX_LASSO)
	_, e5 := command_size(Lasso_Select{make([]lasso.Point, MAX_LASSO + 1, context.temp_allocator), nil})
	testing.expect_value(t, e5, Error.Limit_Exceeded)
	_, e6 := command_size(Lasso_Select{nil, make([]Lasso_Target, MAX_LASSO + 1, context.temp_allocator)})
	testing.expect_value(t, e6, Error.Limit_Exceeded)
	// A nil hit is an invalid direct union.
	_, e7 := command_size(Lasso_Select{nil, []Lasso_Target{{}}})
	testing.expect_value(t, e7, Error.Invalid_Command)
	// Inactive poster data is refused directly.
	_, e8 := command_size(Insert_Element{0, rich.Video{src = "s", poster = {false, "x"}}})
	testing.expect_value(t, e8, Error.Invalid_Data)
	_, e9 := command_size(Insert_Element{0, nil})
	testing.expect_value(t, e9, Error.Invalid_Command)
	_, e10 := command_size(Insert_Text{"\xff"})
	testing.expect_value(t, e10, Error.Invalid_Utf8)
}

@(test)
test_oversized_frame_refused_before_scan :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	garbage := make([]u8, MAX_FRAME + 1, context.temp_allocator)
	dec: Decoded
	testing.expect_value(t, decode(garbage, &dec), Error.Limit_Exceeded)
	exact := make([]u8, MAX_FRAME, context.temp_allocator) // garbage of exact size: refused as malformed
	testing.expect_value(t, decode(exact, &dec), Error.Malformed_Frame)
}

@(test)
test_codec_allocation_failures :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	f: Fault
	alloc := begin_guard(&f)
	for fx in fixtures() {
		// encode
		for ordinal in 0 ..< 3 {
			fault_reset(&f, ordinal)
			enc: Encoded
			err := encode(fx.cmd, &enc, alloc)
			if err == .None {
				encoded_destroy(&enc)
			} else {
				testing.expect_value(t, err, Error.Out_Of_Memory)
				testing.expect(t, enc.bytes == nil, "failed encode must not publish")
			}
		}
		// decode: fail every allocation site in turn, destination must survive
		for ordinal in 0 ..< 6 {
			fault_reset(&f, ordinal)
			dec: Decoded
			prev := []u8{0x45, 0x4d, 0x50, 1, 5}
			fault_reset(&f, -1)
			testing.expect_value(t, decode(prev, &dec, alloc), Error.None)
			fault_reset(&f, ordinal)
			err := decode(fx.bytes, &dec, alloc)
			if err == .Out_Of_Memory {
				_, still_undo := dec.command.(Undo)
				testing.expect(t, still_undo, "failed decode must preserve the destination")
			} else {
				testing.expect_value(t, err, Error.None)
			}
			decoded_destroy(&dec)
		}
	}
	end_guard(t, &f)
}
