#+test
package document_view

import "core:testing"
import "../lasso"
import "../stream"

@(test)
zero_view_guards :: proc(t: ^testing.T) {
	v: View
	_, err := set_source(&v, Text_Source{text = "x"})
	testing.expect_value(t, err, Error.Uninitialized)
	testing.expect_value(t, refresh_stream(&v, nil, 1), Error.Uninitialized)
	testing.expect_value(t, refresh_entries(&v, nil, 1), Error.Uninitialized)
	testing.expect_value(t, set_selection(&v, {}), Error.Uninitialized)
	testing.expect_value(t, set_viewport_height(&v, 1), Error.Uninitialized)
	testing.expect_value(t, scroll_to(&v, 1), Error.Uninitialized)
	testing.expect_value(t, invalidate(&v), Error.Uninitialized)
	_, perr := publish(&v, nil, nil)
	testing.expect_value(t, perr, Error.Uninitialized)
	_, _, merr := measure(&v, 0, nil, true)
	testing.expect_value(t, merr, Error.Uninitialized)
	_, qerr := search(&v, "a")
	testing.expect_value(t, qerr, Error.Uninitialized)
	_, ok := text(&v)
	testing.expect(t, !ok)
	_, ok = frame(&v, nil)
	testing.expect(t, !ok)
	testing.expect_value(t, generation(&v), u64(0))
	testing.expect_value(t, stroke(&v), Stroke{})
	destroy(&v)
	destroy(&v)
	destroy(nil)
}

@(test)
no_source_guards_come_before_input_checks :: proc(t: ^testing.T) {
	v := open(t)
	defer destroy(&v)
	testing.expect_value(t, init(&v), Error.Invalid_Config) // live handle is left unchanged
	testing.expect_value(t, refresh_stream(&v, nil, 5), Error.Missing_Source)
	testing.expect_value(t, refresh_entries(&v, nil, 5), Error.Missing_Source)
	testing.expect_value(t, set_viewport_height(&v, transmute(f32)u32(0x7fc00000)), Error.Missing_Source)
	testing.expect_value(t, scroll_to(&v, 3), Error.Missing_Source)
	testing.expect_value(t, set_selection(&v, {}), Error.Missing_Source)
	testing.expect_value(t, invalidate(&v), Error.None)
	_, perr := publish(&v, nil, nil)
	testing.expect_value(t, perr, Error.Missing_Source)
	_, serr := start(&v, lasso.Point{1, 1}, nil)
	testing.expect_value(t, serr, Error.Missing_Source)
	_, cur, merr := measure(&v, 0, nil, true)
	testing.expect_value(t, merr, Error.Missing_Source)
	testing.expect_value(t, cur, u64(0))
	_, ok := text(&v)
	testing.expect(t, !ok)
	testing.expect(t, !is_current(&v, nil, nil))
	testing.expect_value(t, generation(&v), u64(0))
	testing.expect_value(t, stroke(&v).phase, lasso.Phase.Idle)
}

@(test)
bound_source_kind_and_version_guards :: proc(t: ^testing.T) {
	v := open(t)
	defer destroy(&v)
	_, _ = set_source(&v, Text_Source{text = "abc"})
	testing.expect_value(t, refresh_stream(&v, nil, 1), Error.Wrong_Source)
	testing.expect_value(t, refresh_entries(&v, nil, 1), Error.Wrong_Source)
	one := [1]stream.Entry_View{{id = 0, content = "a"}}
	_, _ = set_source(&v, one[:])
	testing.expect_value(t, refresh_stream(&v, nil, 1), Error.Wrong_Source)
	two := [1]stream.Entry_View{{id = 0, content = "ab"}}
	testing.expect_value(t, refresh_entries(&v, two[:], 3), Error.None)
	g := generation(&v)
	// lower version: obsolete, unusable payload never read
	testing.expect_value(t, refresh_entries(&v, nil, 2), Error.Obsolete)
	// equal version: success without inspecting the payload
	testing.expect_value(t, refresh_entries(&v, nil, 3), Error.None)
	testing.expect_value(t, generation(&v), g)
	body, _ := text(&v)
	testing.expect_value(t, body, "ab")
	// stream sources: nil and unready pointers are invalid for a greater version
	st: stream.Stream
	stream.stream_init(&st)
	defer stream.stream_destroy(&st)
	_, err := set_source(&v, &st)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, refresh_stream(&v, nil, 1), Error.Invalid_Data)
	dead: stream.Stream
	testing.expect_value(t, refresh_stream(&v, &dead, 1), Error.Invalid_Data)
	testing.expect_value(t, refresh_entries(&v, nil, 1), Error.Wrong_Source)
	_, err = set_source(&v, nil)
	testing.expect_value(t, err, Error.Invalid_Data)
}

@(test)
real_stream_updates_search_and_selection :: proc(t: ^testing.T) {
	st: stream.Stream
	stream.stream_init(&st)
	defer stream.stream_destroy(&st)
	_, ok, serr := stream.stream_submit_text(&st, "こんにちは\n世界")
	testing.expect(t, ok)
	testing.expect_value(t, serr, stream.Error.None)
	sid, aerr := stream.stream_start_stream(&st)
	testing.expect_value(t, aerr, stream.Error.None)
	v := open(t)
	defer destroy(&v)
	_, err := set_source(&v, &st)
	testing.expect_value(t, err, Error.None)
	body, _ := text(&v)
	testing.expect_value(t, body, "こんにちは\n世界\n")
	n, _ := line_count(&v)
	testing.expect_value(t, n, uint(3))
	applied, _ := stream.stream_append_by_id(&st, sid, "答え")
	testing.expect(t, applied)
	testing.expect_value(t, refresh_stream(&v, &st, 1), Error.None)
	body, _ = text(&v)
	testing.expect_value(t, body, "こんにちは\n世界\n答え")
	hits, _ := search(&v, "世界")
	testing.expect_value(t, hits, uint(1))
	m, _ := mark_at(&v, .Search, 0)
	testing.expect_value(t, m.from, uint(16))
	testing.expect_value(t, m.to, uint(22))
	testing.expect_value(t, set_selection(&v, {anchor = 16, head = 22}), Error.None)
	got, _ := selected_text(&v)
	testing.expect_value(t, got, "世界")
	// finishing and a late chunk leave the producer unchanged
	testing.expect(t, stream.stream_finish_by_id(&st, sid))
	late, _ := stream.stream_append_by_id(&st, sid, "late")
	testing.expect(t, !late)
	e, _ := entry(&v, sid)
	testing.expect_value(t, e.first_line, uint(2))
}

@(test)
many_batched_appends_match_independent_bytes :: proc(t: ^testing.T) {
	st: stream.Stream
	stream.stream_init(&st)
	defer stream.stream_destroy(&st)
	sid, _ := stream.stream_start_stream(&st)
	v := open(t)
	defer destroy(&v)
	_, _ = set_source(&v, &st)
	expect := make([dynamic]u8, context.temp_allocator)
	defer free_all(context.temp_allocator)
	version: u64
	for i in 0 ..< 200 {
		chunk := "猫\n" if i % 3 == 0 else "a"
		_, _ = stream.stream_append_by_id(&st, sid, chunk)
		append(&expect, chunk)
		if i % 10 == 9 {
			// project once per dirty batch
			version += 1
			testing.expect_value(t, refresh_stream(&v, &st, version), Error.None)
		}
	}
	body, _ := text(&v)
	testing.expect_value(t, body, string(expect[:]))
	// an unchanged version costs nothing and changes nothing
	g := generation(&v)
	for _ in 0 ..< 1000 {
		testing.expect_value(t, refresh_stream(&v, &st, version), Error.None)
	}
	testing.expect_value(t, generation(&v), g)
}

// Fault sweeps: every recoverable allocation ordinal fails once.

fault_view :: proc(f: ^Fault) -> View {
	f.budget = max(int)
	v: View
	_ = init(&v, fault_allocator(f), f.backing)
	return v
}

@(test)
fault_sweep_set_source :: proc(t: ^testing.T) {
	f := Fault {
		backing = context.allocator,
	}
	v := fault_view(&f)
	f.calls = 0
	_, err := set_source(&v, ab_feed[:])
	testing.expect_value(t, err, Error.None)
	total := f.calls
	destroy(&v)
	testing.expect(t, total > 0)
	for k in 0 ..< total {
		g := Fault {
			backing = context.allocator,
		}
		w := fault_view(&g)
		g.calls = 0
		g.budget = k
		_, e := set_source(&w, ab_feed[:])
		testing.expect(t, g.failed)
		testing.expect(t, e != .None)
		testing.expect_value(t, source_kind(&w), Kind.None)
		testing.expect_value(t, generation(&w), u64(0))
		g.budget = max(int)
		_, e = set_source(&w, ab_feed[:]) // retry equivalence
		testing.expect_value(t, e, Error.None)
		body, _ := text(&w)
		testing.expect_value(t, body, "ab\n😀c\n猫")
		destroy(&w)
	}
}

@(test)
fault_sweep_refresh_and_search_keep_the_old_generation :: proc(t: ^testing.T) {
	more := [2]stream.Entry_View{{id = 1, content = "ab"}, {id = 2, content = "😀c\n猫猫猫"}}
	f := Fault {
		backing = context.allocator,
	}
	v := fault_view(&f)
	_, _ = set_source(&v, ab_feed[:])
	_, _ = search(&v, "c")
	f.calls = 0
	testing.expect_value(t, refresh_entries(&v, more[:], 1), Error.None)
	refresh_total := f.calls
	f.calls = 0
	_, _ = search(&v, "猫")
	search_total := f.calls
	destroy(&v)
	for k in 0 ..< refresh_total {
		g := Fault {
			backing = context.allocator,
		}
		w := fault_view(&g)
		_, _ = set_source(&w, ab_feed[:])
		_, _ = search(&w, "c")
		gen := generation(&w)
		g.calls = 0
		g.budget = k
		e := refresh_entries(&w, more[:], 1)
		testing.expect(t, g.failed)
		testing.expect(t, e != .None)
		testing.expect_value(t, generation(&w), gen)
		testing.expect_value(t, version(&w), u64(0))
		body, _ := text(&w)
		testing.expect_value(t, body, "ab\n😀c\n猫")
		q, _ := query(&w)
		testing.expect_value(t, q, "c")
		g.budget = max(int)
		testing.expect_value(t, refresh_entries(&w, more[:], 1), Error.None)
		destroy(&w)
	}
	for k in 0 ..< search_total {
		g := Fault {
			backing = context.allocator,
		}
		w := fault_view(&g)
		_, _ = set_source(&w, more[:])
		gen := generation(&w)
		g.calls = 0
		g.budget = k
		_, e := search(&w, "猫")
		testing.expect(t, g.failed)
		testing.expect(t, e != .None)
		testing.expect_value(t, generation(&w), gen)
		q, _ := query(&w)
		testing.expect_value(t, q, "")
		destroy(&w)
	}
}

@(test)
fault_sweep_publish_leaves_no_frame_and_retries :: proc(t: ^testing.T) {
	f := Fault {
		backing = context.allocator,
	}
	v := fault_view(&f)
	_, _ = set_source(&v, ab_feed[:])
	fx: Ab_Fixture
	ab_fixture(&fx)
	l := live_of(&v, 1, 1)
	f.calls = 0
	_, err := publish(&v, l, pass_of(l, &fx))
	testing.expect_value(t, err, Error.None)
	total := f.calls
	destroy(&v)
	testing.expect(t, total > 0)
	for k in 0 ..< total {
		g := Fault {
			backing = context.allocator,
		}
		w := fault_view(&g)
		_, _ = set_source(&w, ab_feed[:])
		lw := live_of(&w, 1, 1)
		g.calls = 0
		g.budget = k
		_, e := publish(&w, lw, pass_of(lw, &fx))
		testing.expect(t, g.failed)
		testing.expect_value(t, e, Error.Out_Of_Memory)
		_, has := frame(&w, lw)
		testing.expect(t, !has)
		g.budget = max(int)
		rev, e2 := publish(&w, lw, pass_of(lw, &fx))
		testing.expect_value(t, e2, Error.None)
		testing.expect_value(t, rev, u64(1))
		destroy(&w)
	}
}

@(test)
revision_exhaustion_and_generation_exhaustion :: proc(t: ^testing.T) {
	v := open_entries(t, ab_feed[:])
	defer destroy(&v)
	fx: Ab_Fixture
	ab_fixture(&fx)
	v.s.revision = max(u64)
	l := live_of(&v, 1, 1)
	_, err := publish(&v, l, pass_of(l, &fx))
	testing.expect_value(t, err, Error.Overflow)
	_, has := frame(&v, l)
	testing.expect(t, !has)
	testing.expect_value(t, invalidate(&v), Error.None) // always works at exhaustion
	v.s.generation = max(u64)
	g := generation(&v)
	_, serr := set_source(&v, Text_Source{text = "x"})
	testing.expect_value(t, serr, Error.Overflow)
	testing.expect_value(t, set_selection(&v, {anchor = 0, head = 2}), Error.Overflow)
	_, serr = search(&v, "a")
	testing.expect_value(t, serr, Error.Overflow)
	testing.expect_value(t, generation(&v), g)
	_, _, merr := measure(&v, g, nil, true)
	testing.expect_value(t, merr, Error.Overflow)
	body, _ := text(&v)
	testing.expect_value(t, body, "ab\n😀c\n猫")
}
