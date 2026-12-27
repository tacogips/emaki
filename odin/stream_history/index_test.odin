#+test
package emaki_stream_history

import "base:runtime"
import "core:math"
import "core:math/rand"
import "core:mem"
import "core:strings"
import "core:testing"
import "../stream"

// A height that grows with the lines and the bytes of a chunk, so that estimates
// and measurements differ.
uneven :: proc(user: rawptr, chunk: int) -> (f64, bool) {
	c := (^Index)(user).chunks[chunk]
	return f64(c.lines) + f64((c.end - c.start) / 40), true
}
whole_row_at :: proc(user: rawptr, chunk: int, y: f64) -> (Pos, f64, f64, bool) {
	c := (^Index)(user).chunks[chunk]
	return {c.entry, c.start}, 0, c.height, true
}
whole_row_of :: proc(user: rawptr, chunk: int, pos: Pos) -> (f64, f64, bool) {
	return 0, (^Index)(user).chunks[chunk].height, true
}
uneven_geometry :: proc(ix: ^Index) -> Geometry {
	return {user = ix, measure = uneven, row_at = whole_row_at, row_of = whole_row_of}
}

same_cut :: proc(a, b: ^Index) -> bool {
	if len(a.chunks) != len(b.chunks) {return false}
	for x, i in a.chunks {
		y := b.chunks[i]
		if x.entry != y.entry || x.start != y.start || x.end != y.end || x.next != y.next ||
		   x.lines != y.lines || x.column != y.column || x.open != y.open {
			return false
		}
	}
	return true
}

sums_hold :: proc(ix: ^Index) -> bool {
	total, above: f64
	for c, i in ix.chunks {
		total += c.height
		if i < ix.view {above += c.height}
	}
	return math.abs(total - ix.total) < 1e-6 && math.abs(above - ix.view_top) < 1e-6
}

PIECES := [?]string{"a", "word ", "\t", "\n", "\r", "\r\n", "日本語", "é", "\u2028", "x\n\n"}

@(test)
sync_matches_cold :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	state := rand.create(12345)
	context.random_generator = rand.default_random_generator(&state)
	s: stream.Stream
	stream.stream_init(&s)
	defer stream.stream_destroy(&s)
	ix: Index
	index_init(&ix, context.allocator)
	defer index_destroy(&ix)
	ids: [3]u64
	for &id in ids {
		id, _ = stream.stream_start_stream(&s)
	}
	long_run := strings.repeat("q", 700)
	defer delete(long_run)
	ix.history_height = 7
	for step in 0 ..< 2000 {
		which := ids[rand.int_max(len(ids))]
		piece := PIECES[rand.int_max(len(PIECES))]
		if rand.int_max(60) == 0 {piece = long_run}
		_, err := stream.stream_append_by_id(&s, which, piece)
		if !testing.expect(t, err == .None) {return}
		if !testing.expect_value(t, index_sync(&ix, &s, {which}, false), Error.None) {return}
		// Move about so that chunks are inserted before and after the view.
		switch rand.int_max(4) {
		case 0:
			index_seek(&ix, rand.float64() * ix.total)
		case 1:
			_, ok := index_scroll(&ix, uneven_geometry(&ix), rand.float64_range(-30, 30))
			testing.expect(t, ok)
		case 2:
			testing.expect(t, index_settle(&ix, uneven_geometry(&ix)))
		}
		if !testing.expectf(t, sums_hold(&ix), "step %d: total %v view_top %v", step, ix.total, ix.view_top) {return}
		if step % 20 != 0 && step != 1999 {continue}
		cold: Index
		index_init(&cold, context.allocator)
		testing.expect_value(t, index_sync(&cold, &s, nil, true), Error.None)
		same := same_cut(&ix, &cold)
		index_destroy(&cold)
		if !testing.expectf(t, same, "step %d: the chunks differ from a cold cut", step) {return}
	}
}

Refusing :: struct {
	backing:        runtime.Allocator,
	calls, fail_at: int,
}

refusing_proc :: proc(data: rawptr, mode: mem.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, mem.Allocator_Error) {
	f := (^Refusing)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		f.calls += 1
		if f.fail_at > 0 && f.calls >= f.fail_at {return nil, .Out_Of_Memory}
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

@(test)
sync_refused :: proc(t: ^testing.T) {
	s: stream.Stream
	stream.stream_init(&s)
	defer stream.stream_destroy(&s)
	lines := strings.repeat("line\n", 100)
	defer delete(lines)
	ids: [3]u64
	for &id in ids {
		id, _ = stream.stream_start_stream(&s)
		_, _ = stream.stream_append_by_id(&s, id, "start\n")
	}
	cold: Index
	index_init(&cold, context.allocator)
	defer index_destroy(&cold)
	for id in ids {_, _ = stream.stream_append_by_id(&s, id, lines)}
	testing.expect_value(t, index_sync(&cold, &s, nil, true), Error.None)

	refused := 0
	for at := 1; at < 200; at += 1 {
		f := Refusing{backing = context.allocator}
		ix: Index
		index_init(&ix, {refusing_proc, &f})
		old: stream.Stream
		stream.stream_init(&old)
		for _ in ids {
			id, _ := stream.stream_start_stream(&old)
			_, _ = stream.stream_append_by_id(&old, id, "start\n")
		}
		testing.expect_value(t, index_sync(&ix, &old, nil, true), Error.None)
		stream.stream_destroy(&old)
		ix.history_height = 2
		index_seek(&ix, 1)
		state := State{anchor = {0, 1}, head = {1, 2}, active = true}
		offset := ix.scroll_y
		f.calls, f.fail_at = 0, at
		err := index_sync(&ix, &s, ids[:], false)
		f.fail_at = 0
		testing.expect(t, ix.scroll_y == offset && state == State{anchor = {0, 1}, head = {1, 2}, active = true})
		testing.expect(t, sums_hold(&ix))
		// Each entry is either complete or untouched.
		for entry in 0 ..< 3 {
			first := entry_first(&ix, entry)
			end := entry_first(&ix, entry + 1)
			content, _ := stream.stream_entry_at(&s, uint(entry))
			complete := end > first && ix.chunks[end - 1].end == len(content.content)
			testing.expect(t, complete || end - first == 1 && ix.chunks[first].end == len("start\n"))
		}
		if err == .None {
			testing.expect(t, same_cut(&ix, &cold))
			index_destroy(&ix)
			break
		}
		testing.expect_value(t, err, Error.Out_Of_Memory)
		refused += 1
		testing.expect_value(t, index_sync(&ix, &s, ids[:], false), Error.None)
		testing.expect(t, same_cut(&ix, &cold))
		index_destroy(&ix)
	}
	testing.expect(t, refused > 0, "no allocation was refused")
}

@(test)
clean_and_append_work :: proc(t: ^testing.T) {
	s: stream.Stream
	stream.stream_init(&s)
	defer stream.stream_destroy(&s)
	id, _ := stream.stream_start_stream(&s)
	text := strings.repeat("twenty thousand\n", 20_000)
	defer delete(text)
	_, _ = stream.stream_append_by_id(&s, id, text)
	ix: Index
	index_init(&ix, context.allocator)
	defer index_destroy(&ix)
	ix.history_height = 100
	g := uneven_geometry(&ix)
	prepare :: proc(t: ^testing.T, ix: ^Index, s: ^stream.Stream, g: Geometry, dirty: []u64, follow: bool) {
		testing.expect_value(t, index_sync(ix, s, dirty, false), Error.None)
		if follow {
			_, ok := index_measure_end(ix, g)
			testing.expect(t, ok)
			index_seek(ix, index_limit(ix))
		} else {
			testing.expect(t, index_settle(ix, g))
		}
	}
	for follow in ([]bool{true, false}) {
		prepare(t, &ix, &s, g, nil, follow)
		// Settle once so that a following view also has an anchor.
		prepare(t, &ix, &s, g, nil, follow)
		ix.work = {}
		prepare(t, &ix, &s, g, nil, follow)
		testing.expectf(t, ix.work.scanned == 0 && ix.work.measured == 0, "follow %v: clean %v", follow, ix.work)
		visible := 0
		for c, i in ix.chunks {
			top := index_top(&ix, i)
			if top + c.height > ix.scroll_y && top < ix.scroll_y + ix.history_height {visible += 1}
		}
		testing.expectf(t, ix.work.visited <= u64(visible + 2), "follow %v: visited %d of %d visible", follow, ix.work.visited, visible)
		ix.work = {}
		_, _ = stream.stream_append_by_id(&s, id, "x")
		prepare(t, &ix, &s, g, {id}, follow)
		testing.expectf(t, ix.work.scanned <= 4100, "follow %v: scanned %d", follow, ix.work.scanned)
		testing.expectf(t, ix.work.visited <= u64(visible + 2), "follow %v: after an append visited %d of %d", follow, ix.work.visited, visible)
	}
}
