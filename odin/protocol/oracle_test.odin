#+test
package emaki_protocol

// Independent oracles, boundary, allocation and integration tests.
//
// The oracles below do not call any protocol logic to derive an expectation:
// they re-derive the observable result of ASCII text, canvas and stream
// commands from the rules written in design.md using plain arrays and
// strings. Every step still runs through the two-path harness (`step`), so the
// direct path, the coded path, the oracle and the field-by-field patch
// derivation must all agree.

import "core:strings"
import "core:testing"
import lasso "../lasso"
import rich "../rich"

next_rand :: proc(s: ^u64) -> u64 {
	x := s^
	x ~= x << 13
	x ~= x >> 7
	x ~= x << 17
	s^ = x
	return x
}

// ---------------------------------------------------------------------------
// ASCII text and selection oracle

Text_Oracle :: struct {
	text:     [dynamic]u8,
	anchor:   uint,
	head:     uint,
	revision: u64,
}

oracle_replace :: proc(o: ^Text_Oracle, from, to: uint, ins: string) -> (edited: bool) {
	if from == to && len(ins) == 0 {
		return false // empty cut with empty insertion is skipped
	}
	rest := make([]u8, len(o.text) - int(to), context.temp_allocator)
	copy(rest, o.text[to:])
	resize(&o.text, int(from))
	append(&o.text, ins)
	append(&o.text, ..rest)
	o.anchor = from + uint(len(ins))
	o.head = o.anchor
	o.revision += 1
	return true
}

@(test)
test_ascii_text_oracle_agrees_with_both_paths :: proc(t: ^testing.T) {
	g: Fault
	alloc := begin_guard(&g)
	h: Harness
	harness_init(&h, t, "seed", alloc)
	o := Text_Oracle {
		text = make([dynamic]u8, context.temp_allocator),
	}
	append(&o.text, "seed")
	o.anchor, o.head = 0, 0
	o.revision = snapshot(&h.direct).revision
	// A fresh engine selects the start; check rather than assume.
	sel0 := snapshot(&h.direct).selection
	o.anchor, o.head = sel0.anchor, sel0.head

	words := [?]string{"", "a", "xy", "zzz\n", " ", "\\s", "\x00", "EMP"}
	seed := u64(0xdeadbeefcafef00d)
	for _ in 0 ..< 400 {
		pick := next_rand(&seed) % 4
		edited := false
		cmd: Command
		switch pick {
		case 0:
			w := words[next_rand(&seed) % len(words)]
			cmd = Insert_Text{w}
			lo, hi := min(o.anchor, o.head), max(o.anchor, o.head)
			edited = oracle_replace(&o, lo, hi, w)
		case 1, 2:
			a := uint(next_rand(&seed) % 12)
			b := uint(next_rand(&seed) % 12)
			cmd = Set_Selection{a, b}
			o.anchor = min(a, uint(len(o.text)))
			o.head = min(b, uint(len(o.text)))
		case 3:
			backward := next_rand(&seed) & 1 == 0
			lo, hi := min(o.anchor, o.head), max(o.anchor, o.head)
			if lo == hi {
				if backward && lo > 0 {
					lo -= 1
				} else if !backward && hi < uint(len(o.text)) {
					hi += 1
				}
			}
			if backward {
				cmd = Delete_Backward{}
			} else {
				cmd = Delete_Forward{}
			}
			edited = oracle_replace(&o, lo, hi, "")
		}
		r, err := step(&h, cmd)
		testing.expect_value(t, err, Error.None)
		s := snapshot(&h.direct)
		testing.expect_value(t, s.text, string(o.text[:]))
		testing.expect_value(t, s.selection.anchor, o.anchor)
		testing.expect_value(t, s.selection.head, o.head)
		testing.expect_value(t, s.revision, o.revision)
		testing.expect_value(t, r.patch.revision, o.revision)
		testing.expect_value(t, .Document in r.patch.groups, edited)
	}
	harness_destroy(&h)
	end_guard(t, &g)
	free_all(context.temp_allocator)
}

// ---------------------------------------------------------------------------
// Canvas and stream oracle

@(test)
test_canvas_and_stream_oracle :: proc(t: ^testing.T) {
	g: Fault
	alloc := begin_guard(&g)
	h: Harness
	harness_init(&h, t, "", alloc)
	seed := u64(0x0123456789abcdef)

	live := make([dynamic]u64, context.temp_allocator)
	next_shape := snapshot(&h.direct).canvas_next_id
	Row :: struct {
		id:        u64,
		content:   [dynamic]u8,
		streaming: bool,
	}
	rows := make([dynamic]Row, context.temp_allocator)
	next_entry := snapshot(&h.direct).entries_next_id

	for _ in 0 ..< 300 {
		switch next_rand(&seed) % 5 {
		case 0:
			x := i32(next_rand(&seed) % 2000) - 1000
			r := expect_ok(&h, Canvas_Add_Rect{x, -x, x + 7, 3})
			testing.expect_value(t, r.issued, Issued{true, .Canvas, next_shape})
			testing.expect_value(t, r.patch.groups, Groups{.Canvas})
			append(&live, next_shape)
			next_shape += 1
		case 1:
			id := next_rand(&seed) % (next_shape + 2)
			present := false
			at := 0
			for v, i in live {
				if v == id {
					present, at = true, i
				}
			}
			r := expect_ok(&h, Canvas_Delete{id})
			if present {
				testing.expect_value(t, r.patch.groups, Groups{.Canvas})
				ordered_remove(&live, at)
			} else {
				testing.expect_value(t, r.patch.groups, Groups{})
			}
			testing.expect(t, !r.issued.present, "delete never issues an ID")
		case 2:
			r := expect_ok(&h, Start_Stream{})
			testing.expect_value(t, r.issued, Issued{true, .Stream, next_entry})
			append(&rows, Row{id = next_entry, content = make([dynamic]u8, context.temp_allocator), streaming = true})
			next_entry += 1
		case 3:
			id := next_rand(&seed) % (next_entry + 2)
			// An empty chunk is a legal miss on a live row and must report {}.
			chunk := "é\n\x00#" if next_rand(&seed) % 2 == 1 else ""
			hit := false
			for &row in rows {
				if row.id == id && row.streaming && len(chunk) > 0 {
					hit = true
					append(&row.content, chunk)
				}
			}
			r := expect_ok(&h, Append_Stream{id, chunk})
			testing.expect_value(t, r.patch.groups, Groups{.Entries} if hit else Groups{})
		case 4:
			id := next_rand(&seed) % (next_entry + 2)
			hit := false
			for &row in rows {
				if row.id == id && row.streaming {
					hit = true
					row.streaming = false
				}
			}
			r := expect_ok(&h, Finish_Stream{id})
			testing.expect_value(t, r.patch.groups, Groups{.Entries} if hit else Groups{})
		}
		s := snapshot(&h.direct)
		testing.expect_value(t, len(s.shapes), len(live))
		for sh, i in s.shapes {
			testing.expect_value(t, sh.id, live[i])
		}
		testing.expect_value(t, s.canvas_next_id, next_shape)
		testing.expect_value(t, s.entries_next_id, next_entry)
		testing.expect_value(t, s.entry_count, uint(len(rows)))
		for row, i in rows {
			view, ok := snapshot_entry(&h.direct, uint(i))
			testing.expect(t, ok, "row missing")
			testing.expect_value(t, view.id, row.id)
			testing.expect_value(t, view.content, string(row.content[:]))
			testing.expect_value(t, view.streaming, row.streaming)
		}
	}
	harness_destroy(&h)
	end_guard(t, &g)
	free_all(context.temp_allocator)
}

// ---------------------------------------------------------------------------
// Boundaries

@(test)
test_binary_delimiters_and_unicode_through_every_text_command :: proc(t: ^testing.T) {
	g: Fault
	alloc := begin_guard(&g)
	h: Harness
	harness_init(&h, t, "", alloc)
	// Delimiters of the retired line codec, the frame magic, NUL, CRLF, U+FFFC,
	// a ZWJ sequence, a combining mark, a non-BMP scalar and max code point.
	tricky := "EMP\x01\x01\r\n\x00 \\ \\n ￼ ‍ é́ 😀 \U0010ffff|"
	expect_ok(&h, Insert_Text{tricky})
	expect_ok(&h, Composer_Insert{tricky})
	expect_ok(&h, Start_Stream{})
	expect_ok(&h, Append_Stream{0, tricky})
	expect_ok(&h, Insert_Element{0, rich.Custom{tricky, tricky}})
	expect_ok(&h, Insert_Element{0, rich.Image{tricky, tricky}})
	expect_ok(&h, Insert_Element{0, rich.Video{src = tricky, poster = {true, tricky}, duration_ms = 9}})
	s := snapshot(&h.direct)
	testing.expect(t, strings.contains(s.text, tricky), "text lost bytes")
	testing.expect_value(t, s.composer, tricky)
	row, _ := snapshot_entry(&h.direct, 0)
	testing.expect_value(t, row.content, tricky)
	// Every byte offset, including those inside multibyte scalars, clamps to a
	// boundary identically on both paths.
	n := uint(len(s.text)) // s is borrowed; capture before dispatching
	for i in 0 ..< n + 2 {
		expect_ok(&h, Set_Selection{i, n - i if i <= n else 0})
	}
	harness_destroy(&h)
	end_guard(t, &g)
	free_all(context.temp_allocator)
}

@(test)
test_extreme_scalars_agree :: proc(t: ^testing.T) {
	g: Fault
	alloc := begin_guard(&g)
	h: Harness
	harness_init(&h, t, "a\nb\nc", alloc)
	for v in ([?]i64{min(i64), -1, 0, 1, 19, 20, 21, 1 << 40, max(i64)}) {
		expect_ok(&h, Scroll_To{v})
		s := snapshot(&h.direct)
		testing.expect(t, s.scroll >= 0, "scroll must be non-negative")
	}
	for v in ([?]uint{0, 1, 2, max(uint) - 1, max(uint)}) {
		expect_ok(&h, Set_Selection{v, v})
		expect_ok(&h, Insert_Element{v, rich.Image{"s", "a"}})
	}
	for id in ([?]u64{0, 1, max(u64) - 1, max(u64)}) {
		expect_ok(&h, Seek_Video{id, max(u64)})
		expect_ok(&h, Canvas_Delete{id})
		expect_ok(&h, Append_Stream{id, "x"})
		expect_ok(&h, Finish_Stream{id})
	}
	expect_ok(&h, Navigate_History{max(uint)})
	for v in ([?]i32{min(i32), -1, 0, 1, max(i32)}) {
		expect_ok(&h, Canvas_Add_Rect{v, v, v, v})
		expect_ok(&h, Canvas_Add_Rect{v, min(i32), max(i32), v})
	}
	harness_destroy(&h)
	end_guard(t, &g)
	free_all(context.temp_allocator)
}

@(test)
test_maximum_lasso_and_string_round_trip :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	poly := make([]lasso.Point, MAX_LASSO, context.temp_allocator)
	targets := make([]Lasso_Target, MAX_LASSO, context.temp_allocator)
	for i in 0 ..< MAX_LASSO {
		poly[i] = lasso.Point{i32(i), i32(-i)}
		if i % 2 == 0 {
			targets[i] = Lasso_Target{lasso.Box{i32(i), 1, 2, i32(i)}, Text_Span{u64(i), uint(i), uint(i / 2)}}
		} else {
			targets[i] = Lasso_Target{lasso.Box{1, 2, 3, 4}, Media_Element{u64(i)}}
		}
	}
	cmd := Lasso_Select{poly, targets}
	enc: Encoded
	defer encoded_destroy(&enc)
	testing.expect_value(t, encode(cmd, &enc), Error.None)
	testing.expect_value(t, len(enc.bytes), 5 + 4 + 8 * MAX_LASSO + 4 + 41 * MAX_LASSO - 16 * (MAX_LASSO / 2))
	dec: Decoded
	defer decoded_destroy(&dec)
	testing.expect_value(t, decode(enc.bytes, &dec), Error.None)
	testing.expect(t, command_equal(dec.command, cmd), "maximal lasso round trip")
	again: Encoded
	defer encoded_destroy(&again)
	testing.expect_value(t, encode(dec.command, &again), Error.None)
	testing.expect(t, string(again.bytes) == string(enc.bytes), "encode(decode(b)) must equal b")

	// A maximal string, then the same frame with the high length byte set to 5
	// (0x050000 = 327,680 > MAX_STRING; the exact boundary 262,145 is covered in
	// codec_test.odin).
	body := make([]u8, MAX_STRING, context.temp_allocator)
	for i in 0 ..< len(body) {
		body[i] = u8('a' + i % 26)
	}
	max_enc: Encoded
	defer encoded_destroy(&max_enc)
	testing.expect_value(t, encode(Composer_Insert{string(body)}, &max_enc), Error.None)
	testing.expect_value(t, len(max_enc.bytes), 9 + MAX_STRING)
	testing.expect_value(t, decode(max_enc.bytes, &dec), Error.None)
	bumped := make([]u8, len(max_enc.bytes) + 1, context.temp_allocator)
	copy(bumped, max_enc.bytes)
	bumped[7] = 5 // length bytes are 5..8: 0x050000 = 327,680 > MAX_STRING
	testing.expect_value(t, decode(bumped, &dec), Error.Limit_Exceeded)
}

// Every single-bit flip of every fixture is either refused or decodes to a
// command whose re-encoding is exactly the mutated bytes (strictness).
@(test)
test_bit_flip_strictness :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	for f in fixtures() {
		for pos in 0 ..< len(f.bytes) {
			for bit in 0 ..< 8 {
				mut := make([]u8, len(f.bytes), context.temp_allocator)
				copy(mut, f.bytes)
				mut[pos] ~= u8(1) << uint(bit)
				dec: Decoded
				if err := decode(mut, &dec); err == .None {
					enc: Encoded
					testing.expect_value(t, encode(dec.command, &enc), Error.None)
					testing.expectf(t, string(enc.bytes) == string(mut), "%s: pos %d bit %d accepted but not canonical", f.name, pos, bit)
					encoded_destroy(&enc)
				}
				decoded_destroy(&dec)
			}
		}
	}
}

// ---------------------------------------------------------------------------
// Allocation

@(test)
test_allocation_failure_sweep_media_and_lasso :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	poly := make([]lasso.Point, 4, context.temp_allocator)
	poly[0] = {-100, -100}
	poly[1] = {100, -100}
	poly[2] = {100, 100}
	poly[3] = {-100, 100}
	targets := make([]Lasso_Target, 3, context.temp_allocator)
	targets[0] = Lasso_Target{lasso.Box{0, 0, 5, 5}, Text_Span{0, 0, 2}}
	targets[1] = Lasso_Target{lasso.Box{1, 1, 5, 5}, Media_Element{1}}
	targets[2] = Lasso_Target{lasso.Box{1, 1, 5, 5}, Text_Span{999, 0, 1}}
	cmds := []Command {
		Insert_Text{"héllo\nworld"},
		Insert_Element{0, rich.Image{"a.png", "alt"}},
		Insert_Element{3, rich.Video{src = "v", poster = {true, "p"}, duration_ms = 9, playing = true, position_ms = 3}},
		Insert_Element{max(uint), rich.Custom{"k", "payload"}},
		Seek_Video{2, 5},
		Lasso_Select{poly, targets},
		Lasso_Select{poly, targets[:2]},
		Lasso_Select{},
		Undo{},
		Seek_Video{2, 7},
		Redo{},
		Canvas_Add_Rect{1, 2, 3, 4},
		Canvas_Undo{},
		Canvas_Redo{},
		Composer_Insert{"q"},
		Submit{},
		Start_Stream{},
		Append_Stream{1, "streamed"},
		Finish_Stream{1},
		Navigate_History{0},
		Delete_Backward{},
		Insert_Text{"tail"},
	}
	sweep(t, cmds, false)
	sweep(t, cmds, true)
}

// ---------------------------------------------------------------------------
// Integration: whole session through the sequence runners

@(test)
test_session_run_encoded_equals_run_direct :: proc(t: ^testing.T) {
	g: Fault
	alloc := begin_guard(&g)
	cmds := random_commands(200, 0x51ed270b)
	defer free_all(context.temp_allocator)

	a, b: Engine
	testing.expect_value(t, engine_init(&a, "hello", alloc), Error.None)
	testing.expect_value(t, engine_init(&b, "hello", alloc), Error.None)

	// A probe engine keeps only commands that succeed, so the sequence runners
	// see a stream with no error. A failure changes nothing, so the probe state
	// equals the state of both real engines at every kept command.
	good := make([dynamic]Command, context.temp_allocator)
	frames := make([dynamic][]u8, context.temp_allocator)
	encs := make([dynamic]Encoded, context.temp_allocator)
	n := 0
	probe: Engine
	testing.expect_value(t, engine_init(&probe, "hello", alloc), Error.None)
	for c in cmds {
		_, perr := dispatch(&probe, c)
		if perr != .None {
			continue
		}
		append(&good, c)
		enc: Encoded
		testing.expect_value(t, encode(c, &enc, alloc), Error.None)
		append(&encs, enc)
		append(&frames, enc.bytes)
		n += 1
	}
	engine_destroy(&probe)

	ra := make([]Result, n + 1, context.temp_allocator)
	rb := make([]Result, n + 1, context.temp_allocator)
	done_a, err_a := run_direct(&a, good[:], ra)
	done_b, err_b := run_encoded(&b, frames[:], rb)
	testing.expect_value(t, err_a, Error.None)
	testing.expect_value(t, err_b, Error.None)
	testing.expect_value(t, done_a, n)
	testing.expect_value(t, done_b, n)
	for i in 0 ..< n {
		testing.expectf(t, ra[i] == rb[i], "result %d differs", i)
	}
	sa, sb := serialize(&a), serialize(&b)
	testing.expect(t, sa == sb, "final projections differ")

	for &enc in encs {
		encoded_destroy(&enc)
	}
	engine_destroy(&a)
	engine_destroy(&b)
	end_guard(t, &g)
}
