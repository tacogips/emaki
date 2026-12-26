#+test
package rich_commands

// Saving visits every element, pool row and canvas a bounded number of times, however many of
// them are unrelated to each other.

import codec "../rich_codec"
import drawing "../drawing"
import rich "../rich"
import "base:runtime"
import "core:mem"
import "core:strings"
import "core:testing"

// One pool row as a test attaches it: an empty drawing under the default camera.
@(private = "file")
Row :: struct {
	id:    u64,
	title: string,
}

// The setup steps report a failure and nothing else, so a refused allocation can be swept.
@(private = "file")
add_row :: proc(c: ^Rich_Commands, row: Row, allocator: runtime.Allocator) -> bool {
	cv: drawing.Canvas_Doc
	if drawing.canvas_init(&cv, row.id, row.title, allocator) != .None {return false}
	defer drawing.canvas_destroy(&cv)
	return append_canvas(c, &cv) == .None
}

@(private = "file")
add_element :: proc(c: ^Rich_Commands, media: rich.Media_Kind) -> bool {
	applied, err := insert_element(c, media)
	return applied && err == .None
}

// The whole pool in order, compared without copying it.
@(private = "file")
pool_matches :: proc(c: ^Rich_Commands, rows: []Row) -> bool {
	if len(canvases(c)) != len(rows) {return false}
	for &item, i in canvases(c) {
		if item.id != rows[i].id || item.title != rows[i].title {return false}
		if item.camera != (drawing.Canvas_Camera{0, 0, 1}) || len(drawing.shapes(&item)) != 0 {return false}
	}
	return true
}

// n unreferenced drawings, n elements without a drawing, and a referenced drawing whose id
// appears twice in the pool. c is a zero destination that the caller destroys either way.
@(private = "file")
linear_setup :: proc(c: ^Rich_Commands, n: int, allocator: runtime.Allocator) -> bool {
	if init(c, "", nil, allocator) != .None {return false}
	for i in 0 ..< n {
		if !add_row(c, {u64(100 + i), "unused"}, allocator) {return false}
		if !add_element(c, rich.Custom{"k", "p"}) {return false}
	}
	if !add_element(c, rich.Canvas{canvas_id = 7, title = "kept"}) {return false}
	for title in ([2]string{"first", "second"}) {
		if !add_row(c, {7, title}, allocator) {return false}
	}
	return len(canvases(c)) == n + 2
}

@(test)
test_save_work_is_linear_in_pool_and_elements :: proc(t: ^testing.T) {
	for n in ([2]int{64, 128}) {
		c: Rich_Commands
		defer destroy(&c)
		if !testing.expect(t, linear_setup(&c, n, context.allocator), "the pool was not built") {return}
		enc: codec.Encoded
		defer codec.encoded_destroy(&enc)
		save_work = 0
		if !testing.expect_value(t, to_json(&c, &enc).code, codec.Error.None) {return}
		// pool, elements and no interactive canvases
		total := (n + 2) + (n + 1)
		testing.expectf(t, save_work <= 3 * total, "n %d: %d visits for %d pool rows and elements", n, save_work, total)
		// Both rows of the duplicated id, in pool order, and nothing unreferenced.
		out := string(enc.bytes)
		first, second := strings.index(out, `"title":"first"`), strings.index(out, `"title":"second"`)
		testing.expect(t, first >= 0 && second > first && !strings.contains(out, "unused"))
	}
}

// The expected bytes, encoded in full from the rows the test names, without the save's index.
// The caller owns the result and has checked that the pool holds these rows.
@(private = "file")
full_encoding :: proc(c: ^Rich_Commands, rows: [3]int, allocator: runtime.Allocator) -> (string, bool) {
	picked: [3]drawing.Canvas_Doc // borrowed headers
	for row, i in rows {picked[i] = canvases(c)[row]}
	view := codec.Doc_View {
		doc_format = "rich",
		text       = text(c),
		spans      = spans(c),
		blocks     = blocks(c),
		elements   = elements(c),
		canvases   = picked[:],
	}
	dst: codec.Encoded
	defer codec.encoded_destroy(&dst)
	if codec.encode(&dst, view, allocator).code != .None {return "", false}
	out, err := strings.clone(string(dst.bytes), allocator)
	if err != nil {return "", false}
	return out, true
}

// A referenced id that appears twice, a second referenced id and unused rows between them.
@(private = "file")
ROWS := [6]Row{{100, "unused-a"}, {7, "first"}, {101, "unused-b"}, {7, "second"}, {8, "third"}, {102, "unused-c"}}

// What the refusal sweep starts from. old_bytes and expected belong to the setup allocator.
@(private = "file")
Refused_Index :: struct {
	c:                   Rich_Commands,
	dst:                 codec.Encoded,
	old_bytes, expected: string,
	old_data:            [^]u8,
}

// s is a zero destination; refused_index_destroy releases it whether or not this succeeds.
@(private = "file")
refused_index_setup :: proc(s: ^Refused_Index, live: bool, allocator: runtime.Allocator) -> bool {
	if init(&s.c, "", nil, allocator) != .None {return false}
	for row in ROWS {
		if !add_row(&s.c, row, allocator) {return false}
	}
	for id in ([2]u64{8, 7}) {
		if !add_element(&s.c, rich.Canvas{canvas_id = id, title = "kept"}) {return false}
	}
	// Rows are only looked up, and only saved, once all six are there.
	if !pool_matches(&s.c, ROWS[:]) {return false}
	if live {
		if to_json(&s.c, &s.dst, allocator).code != .None {return false}
		old, err := strings.clone(string(s.dst.bytes), allocator)
		if err != nil {return false}
		s.old_bytes, s.old_data = old, raw_data(s.dst.bytes)
		applied, ierr := insert(&s.c, "Z")
		if !applied || ierr != .None {return false}
	}
	expected, ok := full_encoding(&s.c, {1, 3, 4}, allocator)
	s.expected = expected
	return ok
}

@(private = "file")
refused_index_destroy :: proc(s: ^Refused_Index, allocator: runtime.Allocator) {
	codec.encoded_destroy(&s.dst)
	delete(s.old_bytes, allocator)
	delete(s.expected, allocator)
	destroy(&s.c)
}

// Every setup allocation is refused in turn: setup reports it, saves nothing from an incomplete
// pool and leaves nothing behind.
@(test)
test_save_refused_setup_stops_and_releases :: proc(t: ^testing.T) {
	Fixture_Kind :: enum {Linear, Zero_Destination, Live_Destination}
	for kind in Fixture_Kind {
		at_append: [2]bool // the first and the second pool append
		refusals := 0
		for ordinal in 1 ..= 2000 {
			track: mem.Tracking_Allocator
			mem.tracking_allocator_init(&track, context.allocator)
			defer mem.tracking_allocator_destroy(&track)
			track.bad_free_callback = mem.tracking_allocator_bad_free_callback_add_to_array
			fs := Fail_State{backing = mem.tracking_allocator(&track), fail_at = ordinal}
			allocator := fail_allocator(&fs)
			s: Refused_Index
			before := save_work
			ready: bool
			if kind == .Linear {
				ready = linear_setup(&s.c, 2, allocator)
			} else {
				ready = refused_index_setup(&s, kind == .Live_Destination, allocator)
			}
			rows := len(s.c.pool)
			if !ready && (kind == .Linear || rows < len(ROWS)) {
				testing.expectf(t, save_work == before, "%v ordinal %d: saved %d rows", kind, ordinal, rows)
			}
			refused_index_destroy(&s, allocator)
			testing.expectf(t, len(track.allocation_map) == 0 && len(track.bad_free_array) == 0,
				"%v ordinal %d: %d leaks, %d bad frees", kind, ordinal, len(track.allocation_map), len(track.bad_free_array))
			if fs.refused == {} {
				testing.expectf(t, ready, "%v: setup failed without a refusal", kind)
				break
			}
			refusals += 1
			testing.expectf(t, !ready, "%v ordinal %d: a refusal in %s was not reported", kind, ordinal, fs.refused.procedure)
			if fs.refused.procedure == "append_canvas" && rows < 2 {at_append[rows] = true}
		}
		testing.expectf(t, refusals > 0 && refusals < 2000, "%v: %d refusals", kind, refusals)
		testing.expectf(t, at_append[0] && at_append[1], "%v: first and second append refused: %v", kind, at_append)
	}
}

// Each allocation of the save is refused in turn, the canvas index among them, until it succeeds.
@(test)
test_save_refused_index_keeps_destination_and_pool :: proc(t: ^testing.T) {
	for live in ([2]bool{false, true}) {
		s: Refused_Index
		defer refused_index_destroy(&s, context.allocator)
		if !testing.expect(t, refused_index_setup(&s, live, context.allocator), "the fixture was not built") {return}
		testing.expect(t, s.expected != s.old_bytes)

		fs := Fail_State{backing = context.allocator}
		succeeded, index_refused := false, false
		for ordinal in 1 ..= 500 {
			fs.count, fs.fail_at, fs.refused = 0, ordinal, {}
			pe := to_json(&s.c, &s.dst, fail_allocator(&fs))
			fs.fail_at = 0
			if pe.code == .None {
				succeeded = true
				testing.expect_value(t, string(s.dst.bytes), s.expected)
				break
			}
			index_refused ||= fs.refused.procedure == "referenced_canvases"
			testing.expect_value(t, pe.code, codec.Error.Out_Of_Memory)
			if live {
				testing.expect(t, raw_data(s.dst.bytes) == s.old_data && string(s.dst.bytes) == s.old_bytes)
			} else {
				testing.expect(t, !s.dst.ready && len(s.dst.bytes) == 0)
			}
			testing.expect(t, pool_matches(&s.c, ROWS[:]), "the pool changed")
			// The retry gives the exact bytes; a zero destination is zero again for the next round.
			retry: codec.Encoded
			testing.expect_value(t, to_json(&s.c, &retry, fail_allocator(&fs)).code, codec.Error.None)
			testing.expect_value(t, string(retry.bytes), s.expected)
			codec.encoded_destroy(&retry)
		}
		testing.expectf(t, succeeded, "live=%v: the sweep stopped before a success", live)
		testing.expectf(t, index_refused, "live=%v: no refusal reached the canvas index", live)
		testing.expect(t, pool_matches(&s.c, ROWS[:]), "the pool changed")
	}
}
