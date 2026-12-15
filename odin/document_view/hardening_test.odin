#+test
package document_view

import "core:math"
import "core:strings"
import "core:testing"
import "../decor"
import "../document"
import "../editor"
import "../heightmap"
import "../lasso"
import "../rich"
import "../stream"

// ---------------------------------------------------------------------------
// measure preflight

@(test)
measure_preflight_rejects_revision_exhaustion_and_unrepresentable_totals :: proc(t: ^testing.T) {
	v := open_entries(t, ab_feed[:])
	defer destroy(&v)
	g := generation(&v)
	hm := editor.engine_heightmap_mut(&v.s.gen.engine)
	saved := hm.rev
	hm.rev = max(u64)
	_, cur, err := measure(&v, g, nil, true)
	testing.expect_value(t, err, Error.Overflow)
	testing.expect_value(t, cur, g)
	hm.rev = saved
	before, _ := total_height(&v)
	big := [2]heightmap.Text_Update{{line = 0, height = max(f32)}, {line = 1, height = max(f32)}}
	_, cur, err = measure(&v, g, big[:], true)
	testing.expect_value(t, err, Error.Overflow)
	testing.expect_value(t, cur, g)
	after, _ := total_height(&v)
	testing.expect_value(t, after, before)
	testing.expect(t, !math.is_inf(after))
	testing.expect_value(t, generation(&v), g)
	// a representable batch still works after both rejections
	ok := [1]heightmap.Text_Update{{line = 0, height = 80}}
	needs, g2, err2 := measure(&v, g, ok[:], true)
	testing.expect_value(t, err2, Error.None)
	testing.expect(t, needs)
	testing.expect_value(t, g2, g + 1)
}

// ---------------------------------------------------------------------------
// anchors (Rust model.rs scroll tests and the design's extra cases)

@(test)
bottom_anchor_reapplied_after_wrapped_height_changes :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	a := [1]stream.Entry_View{{id = 0, content = numbered(5)}}
	v := open_entries(t, a[:])
	defer destroy(&v)
	testing.expect_value(t, set_viewport_height(&v, 20), Error.None)
	testing.expect_value(t, scroll_to(&v, math.inf_f32(1)), Error.None)
	g := generation(&v)
	up := [1]heightmap.Text_Update{{line = 2, height = 80}}
	needs, g2, err := measure(&v, g, up[:], true)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, needs)
	testing.expect_value(t, g2, g + 1)
	top, _ := scroll_top(&v)
	vh, _ := viewport_height(&v)
	total, _ := total_height(&v)
	testing.expect_value(t, top + vh, total)
	// the same complete set is stable and keeps the bottom pinned
	g3: u64
	needs, g3, err = measure(&v, g2, up[:], true)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, !needs)
	testing.expect_value(t, g3, g2)
	top, _ = scroll_top(&v)
	testing.expect_value(t, top + vh, total)
}

@(test)
non_bottom_viewport_resize_captures_before_clamp_and_shrinks_back :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	a := [1]stream.Entry_View{{id = 0, content = numbered(20)}}
	v := open_entries(t, a[:])
	defer destroy(&v)
	testing.expect_value(t, set_viewport_height(&v, 40), Error.None)
	l4, _ := line_start(&v, 4)
	testing.expect_value(t, scroll_to(&v, l4 + 2), Error.None)
	g := generation(&v)
	testing.expect_value(t, set_viewport_height(&v, 100), Error.None)
	top, _ := scroll_top(&v)
	testing.expect_value(t, top, l4 + 2)
	testing.expect_value(t, generation(&v), g + 1)
	testing.expect_value(t, set_viewport_height(&v, 40), Error.None)
	top, _ = scroll_top(&v)
	testing.expect_value(t, top, l4 + 2)
	testing.expect_value(t, generation(&v), g + 2)
}

@(test)
anchor_follows_local_shrink_earlier_shrink_and_reorder :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	// local shrink: the relative line clamps to the last line of its entry
	a := [2]stream.Entry_View{{id = 1, content = numbered(5)}, {id = 2, content = numbered(10)}}
	v := open_entries(t, a[:])
	defer destroy(&v)
	testing.expect_value(t, set_viewport_height(&v, 20), Error.None)
	l13, _ := line_start(&v, 13)
	testing.expect_value(t, scroll_to(&v, l13), Error.None)
	b := [2]stream.Entry_View{a[0], {id = 2, content = numbered(3)}}
	testing.expect_value(t, refresh_entries(&v, b[:], 1), Error.None)
	l7, _ := line_start(&v, 7)
	top, _ := scroll_top(&v)
	testing.expect_value(t, top, l7)

	// earlier entry shrinks: the surviving entry keeps its local offset
	c := [3]stream.Entry_View{{id = 1, content = numbered(5)}, {id = 2, content = numbered(5)}, {id = 3, content = numbered(5)}}
	w := open_entries(t, c[:])
	defer destroy(&w)
	testing.expect_value(t, set_viewport_height(&w, 20), Error.None)
	w7, _ := line_start(&w, 7)
	testing.expect_value(t, scroll_to(&w, w7), Error.None)
	d := [3]stream.Entry_View{{id = 1, content = numbered(2)}, c[1], c[2]}
	testing.expect_value(t, refresh_entries(&w, d[:], 1), Error.None)
	w4, _ := line_start(&w, 4)
	top, _ = scroll_top(&w)
	testing.expect_value(t, top, w4)

	// reorder: entry 3 moves to the front and its line moves with it
	x := open_entries(t, c[:])
	defer destroy(&x)
	testing.expect_value(t, set_viewport_height(&x, 20), Error.None)
	x12, _ := line_start(&x, 12)
	testing.expect_value(t, scroll_to(&x, x12), Error.None)
	e := [3]stream.Entry_View{c[2], c[0], c[1]}
	testing.expect_value(t, refresh_entries(&x, e[:], 1), Error.None)
	x2, _ := line_start(&x, 2)
	top, _ = scroll_top(&x)
	testing.expect_value(t, top, x2)
}

@(test)
nonfinal_measure_blocks_publish_and_scroll_to_cancels_the_anchor :: proc(t: ^testing.T) {
	v := open_entries(t, ab_feed[:])
	defer destroy(&v)
	fx: Ab_Fixture
	ab_fixture(&fx)
	more := [2]stream.Entry_View{{id = 1, content = "ab"}, {id = 2, content = "😀c\n猫猫"}}
	testing.expect_value(t, refresh_entries(&v, more[:], 1), Error.None)
	l1 := live_of(&v, 1, 1)
	_, err := publish(&v, l1, pass_of(l1, &fx))
	testing.expect_value(t, err, Error.Unavailable)
	// a non-final measure keeps the anchor, so publication stays blocked
	needs, _, merr := measure(&v, generation(&v), nil, false)
	testing.expect_value(t, merr, Error.None)
	testing.expect(t, !needs)
	l2 := live_of(&v, 2, 2)
	_, err = publish(&v, l2, pass_of(l2, &fx))
	testing.expect_value(t, err, Error.Unavailable)
	// an explicit scroll to the same position still cancels the correction
	top, _ := scroll_top(&v)
	g := generation(&v)
	testing.expect_value(t, scroll_to(&v, top), Error.None)
	testing.expect_value(t, generation(&v), g)
	l3 := live_of(&v, 3, 3)
	_, err = publish(&v, l3, pass_of(l3, &fx))
	testing.expect_value(t, err, Error.None)
}

// ---------------------------------------------------------------------------
// styles

@(test)
rich_and_search_layers_coexist_in_owner_order :: proc(t: ^testing.T) {
	store: rich.Rich_Store
	rich.store_init(&store)
	defer rich.store_destroy(&store)
	_, _ = rich.add_span(&store, rich.Rich_Span{from = 0, to = 1, bold = {true, true}}, 2)
	v := open(t)
	defer destroy(&v)
	_, err := set_source(&v, Rich_Source{text = "ab", store = &store})
	testing.expect_value(t, err, Error.None)
	n, _ := search(&v, "a")
	testing.expect_value(t, n, uint(1))
	rc, _ := mark_count(&v, .Rich)
	sc, _ := mark_count(&v, .Search)
	testing.expect_value(t, rc, uint(1))
	testing.expect_value(t, sc, uint(1))
	testing.expect(t, layer_owner(.Rich) < layer_owner(.Search))
	d := editor.engine_decor(&v.s.gen.engine)
	rm, rok := decor.store_owner_marks(d, OWNER_RICH)
	sm, sok := decor.store_owner_marks(d, OWNER_SEARCH)
	testing.expect(t, rok && sok)
	testing.expect_value(t, len(rm), 1)
	testing.expect_value(t, len(sm), 1)
	// the overlapping search mark does not disturb the rich style
	w, wok := rm[0].style.weight.?
	testing.expect(t, wok)
	testing.expect_value(t, w, decor.Font_Weight.Bold)
	testing.expect(t, sm[0].style.weight == nil)
	testing.expect_value(t, rm[0].from, sm[0].from)
	testing.expect_value(t, rm[0].to, sm[0].to)
}

@(test)
rich_rejects_nonfinite_span_color_and_highlight :: proc(t: ^testing.T) {
	inf := rich.Rgba{transmute(f32)u32(0x7f800000), 0, 0, 1}
	for kind in 0 ..< 2 {
		store: rich.Rich_Store
		rich.store_init(&store)
		span := rich.Rich_Span{from = 0, to = 1}
		if kind == 0 {
			span.color = {true, inf}
		} else {
			span.highlight = {true, inf}
		}
		added, _ := rich.add_span(&store, span, 1)
		// the store accepts the span, so the rejection below is the view's
		testing.expect(t, added, "rich.add_span stores the nonfinite span (the view must reject it)")
		if added {
			v := open(t)
			_, err := set_source(&v, Rich_Source{text = "x", store = &store})
			testing.expect_value(t, err, Error.Invalid_Data)
			testing.expect_value(t, source_kind(&v), Kind.None)
			destroy(&v)
		}
		rich.store_destroy(&store)
	}
}

// ---------------------------------------------------------------------------
// snapshot identity, borrows, block text, owner destruction

mutants :: proc(l: Live) -> [16]Live {
	m: [16]Live
	for i in 0 ..< 16 {
		m[i] = l
	}
	m[0].lifetime_id += 1
	m[1].text_revision += 1
	m[2].pass_serial += 1
	m[3].generation += 1
	m[4].doc_version += 1
	m[5].fold_version += 1
	m[6].font_key += 1
	m[7].content_key += 1
	m[8].scroll_y += 1
	m[9].viewport.x1 += 1
	m[10].wrap_width += 1
	m[11].wrap = !m[11].wrap
	m[12].has_marked = true
	m[13].selection = document.Selection {
		anchor = 0,
		head   = 1,
	}
	m[14].origin_x += 1
	m[15].origin_y += 1
	return m
}

@(test)
every_live_field_mismatch_is_unavailable_while_borrows_stay_valid :: proc(t: ^testing.T) {
	v := open_entries(t, ab_feed[:])
	defer destroy(&v)
	fx: Ab_Fixture
	ab_fixture(&fx)
	l := live_of(&v, 1, 1)
	_, err := publish(&v, l, pass_of(l, &fx))
	testing.expect_value(t, err, Error.None)
	fr, ok := frame(&v, l)
	testing.expect(t, ok)
	blk, bok := block_text(&v, l, 1, 2)
	testing.expect(t, bok)
	first := fr.targets[0]
	bad := 0
	for m in mutants(l) {
		if _, fok := frame(&v, m); fok {
			bad += 1
		}
		if is_current(&v, m, nil) {
			bad += 1
		}
		if _, tok := block_text(&v, m, 1, 2); tok {
			bad += 1
		}
	}
	testing.expect_value(t, bad, 0)
	// the borrows are untouched by the read-only probes
	testing.expect_value(t, fr.targets[0], first)
	testing.expect_value(t, blk, "😀c\n猫")
	testing.expect(t, is_current(&v, l, u64(1)))
}

@(test)
marked_range_is_ignored_when_absent_and_validated_when_present :: proc(t: ^testing.T) {
	v := open_entries(t, ab_feed[:])
	defer destroy(&v)
	fx: Ab_Fixture
	ab_fixture(&fx)
	l := live_of(&v, 1, 1)
	l.marked_from, l.marked_to = 99, 1 // garbage, has_marked is false
	_, err := publish(&v, l, pass_of(l, &fx))
	testing.expect_value(t, err, Error.None)
	_, ok := frame(&v, l)
	testing.expect(t, ok)
	reversed := live_of(&v, 2, 2)
	reversed.has_marked, reversed.marked_from, reversed.marked_to = true, 2, 1
	_, err = publish(&v, reversed, pass_of(reversed, &fx))
	testing.expect_value(t, err, Error.Invalid_Data)
	inside := live_of(&v, 3, 3)
	inside.has_marked, inside.marked_from, inside.marked_to = true, 4, 5 // inside the emoji scalar
	_, err = publish(&v, inside, pass_of(inside, &fx))
	testing.expect_value(t, err, Error.Invalid_Data)
	good := live_of(&v, 4, 4)
	good.has_marked, good.marked_from, good.marked_to = true, 3, 7
	_, err = publish(&v, good, pass_of(good, &fx))
	testing.expect_value(t, err, Error.None)
}

@(test)
text_and_rich_sources_expose_line_blocks :: proc(t: ^testing.T) {
	v := open(t)
	defer destroy(&v)
	_, err := set_source(&v, Text_Source{text = "ab\n猫\n"})
	testing.expect_value(t, err, Error.None)
	l := live_of(&v, 1, 1)
	_, err = publish(&v, l, Pass{live = l})
	testing.expect_value(t, err, Error.None)
	b0, ok0 := block_text(&v, l, 1, 0)
	testing.expect(t, ok0)
	testing.expect_value(t, b0, "ab")
	b1, ok1 := block_text(&v, l, 1, 1)
	testing.expect(t, ok1)
	testing.expect_value(t, b1, "猫")
	b2, ok2 := block_text(&v, l, 1, 2)
	testing.expect(t, ok2)
	testing.expect_value(t, b2, "")
	_, ok3 := block_text(&v, l, 1, 3)
	testing.expect(t, !ok3)

	store: rich.Rich_Store
	rich.store_init(&store)
	defer rich.store_destroy(&store)
	_, err = set_source(&v, Rich_Source{text = "x\ny", store = &store})
	testing.expect_value(t, err, Error.None)
	l2 := live_of(&v, 2, 2)
	_, err = publish(&v, l2, Pass{live = l2})
	testing.expect_value(t, err, Error.None)
	r1, rok := block_text(&v, l2, 2, 1)
	testing.expect(t, rok)
	testing.expect_value(t, r1, "y")
	_, rbad := block_text(&v, l2, 2, 2)
	testing.expect(t, !rbad)
}

@(test)
emitted_selection_survives_view_destruction :: proc(t: ^testing.T) {
	v := open_entries(t, ab_feed[:])
	fx: Ab_Fixture
	ab_fixture(&fx)
	l := live_of(&v, 1, 1)
	_, err := publish(&v, l, pass_of(l, &fx))
	testing.expect_value(t, err, Error.None)
	_, serr := start(&v, lasso.Point{-10, -10}, l)
	testing.expect_value(t, serr, Error.None)
	testing.expect_value(t, move(&v, lasso.Point{500, -10}), Error.None)
	testing.expect_value(t, move(&v, lasso.Point{500, 500}), Error.None)
	ev, rerr := release(&v, lasso.Point{-10, 500}, l)
	testing.expect_value(t, rerr, Error.None)
	testing.expect_value(t, ev.kind, lasso.Event_Kind.Emitted)
	destroy(&v)
	testing.expect(t, strings.contains(ev.selection.text, "猫"))
	lasso.selection_destroy(&ev.selection)
}

@(test)
identity_conflicts_retire_the_pair :: proc(t: ^testing.T) {
	v := open_entries(t, ab_feed[:])
	defer destroy(&v)
	fx: Ab_Fixture
	ab_fixture(&fx)
	l := live_of(&v, 2, 3)
	_, err := publish(&v, l, pass_of(l, &fx))
	testing.expect_value(t, err, Error.None)
	_, ok := frame(&v, l)
	testing.expect(t, ok)
	conflict := live_of(&v, 2, 4)
	conflict.font_key = 77 // same text revision, other fields
	_, err = publish(&v, conflict, pass_of(conflict, &fx))
	testing.expect_value(t, err, Error.Invalid_Data)
	_, ok = frame(&v, l)
	testing.expect(t, !ok)
	// the same serial with other fields conflicts as well, and the retry
	// window is closed
	again := live_of(&v, 2, 3)
	_, err = publish(&v, again, pass_of(again, &fx))
	testing.expect_value(t, err, Error.Obsolete)
	_, ok = frame(&v, again)
	testing.expect(t, !ok)
}

// ---------------------------------------------------------------------------
// guards

@(test)
controller_guards_on_zero_and_sourceless_views :: proc(t: ^testing.T) {
	z: View
	_, e := start(&z, nil, nil)
	testing.expect_value(t, e, Error.Uninitialized)
	testing.expect_value(t, move(&z, nil), Error.Uninitialized)
	_, e = release(&z, nil, nil)
	testing.expect_value(t, e, Error.Uninitialized)
	_, e = retry(&z, 1, nil)
	testing.expect_value(t, e, Error.Uninitialized)
	_, e = tick(&z, 1, nil)
	testing.expect_value(t, e, Error.Uninitialized)
	_, e = escape(&z)
	testing.expect_value(t, e, Error.Uninitialized)

	v := open(t)
	defer destroy(&v)
	_, e = start(&v, nil, nil)
	testing.expect_value(t, e, Error.Missing_Source)
	testing.expect_value(t, move(&v, nil), Error.Missing_Source)
	_, e = release(&v, nil, nil)
	testing.expect_value(t, e, Error.Missing_Source)
	_, e = retry(&v, 1, nil)
	testing.expect_value(t, e, Error.Missing_Source)
	_, e = tick(&v, 1, nil)
	testing.expect_value(t, e, Error.Missing_Source)
	_, e = escape(&v)
	testing.expect_value(t, e, Error.Missing_Source)
	_, e = search(&v, "a")
	testing.expect_value(t, e, Error.Missing_Source)
}

@(test)
i32_limit_viewports_clip_without_overflow :: proc(t: ^testing.T) {
	v := open_entries(t, ab_feed[:])
	defer destroy(&v)
	vp := lasso.Box{min(i32), min(i32), max(i32), max(i32)}
	l := live_of(&v, 1, 1, vp)
	media := [2]Media{{id = 5, box = {max(i32) - 5, 0, max(i32), 10}}, {id = 6, box = {min(i32), min(i32), min(i32) + 3, min(i32) + 3}}}
	_, err := publish(&v, l, Pass{live = l, media = media[:]})
	testing.expect_value(t, err, Error.None)
	fr, ok := frame(&v, l)
	testing.expect(t, ok)
	testing.expect_value(t, len(fr.targets), 2)
	if len(fr.targets) == 2 {
		testing.expect_value(t, fr.targets[0].box, media[0].box)
		testing.expect_value(t, fr.targets[1].box, media[1].box)
	}
}

// ---------------------------------------------------------------------------
// bounded work

@(test)
unchanged_frames_allocate_nothing_and_do_not_advance :: proc(t: ^testing.T) {
	f := Fault {
		backing = context.allocator,
	}
	v := fault_view(&f)
	defer destroy(&v)
	_, serr := set_source(&v, ab_feed[:])
	testing.expect_value(t, serr, Error.None)
	_, _ = search(&v, "c")
	fx: Ab_Fixture
	ab_fixture(&fx)
	l := live_of(&v, 1, 1)
	_, perr := publish(&v, l, pass_of(l, &fx))
	testing.expect_value(t, perr, Error.None)
	ver := version(&v)
	g := generation(&v)
	f.calls = 0
	bad := 0
	for _ in 0 ..< 5000 {
		if refresh_entries(&v, nil, ver) != .None {
			bad += 1
		}
		if _, ok := frame(&v, l); !ok {
			bad += 1
		}
		if !is_current(&v, l, u64(1)) {
			bad += 1
		}
		if _, ok := block_text(&v, l, 1, 2); !ok {
			bad += 1
		}
		if n, e := search(&v, "c"); e != .None || n != 1 {
			bad += 1
		}
		if _, ok := line_start(&v, 1); !ok {
			bad += 1
		}
		if _, ok := scroll_top(&v); !ok {
			bad += 1
		}
		if _, ok := entry(&v, 2); !ok {
			bad += 1
		}
	}
	testing.expect_value(t, bad, 0)
	testing.expect_value(t, f.calls, 0)
	testing.expect_value(t, generation(&v), g)
	testing.expect_value(t, version(&v), ver)
}

@(test)
large_dense_and_sparse_feeds_keep_stable_lookup_and_ids :: proc(t: ^testing.T) {
	defer free_all(context.temp_allocator)
	N :: 3000
	for pass in 0 ..< 2 {
		feed := make([]stream.Entry_View, N, context.temp_allocator)
		for i in 0 ..< N {
			id := u64(i)
			if pass == 1 {
				id = (u64(i) + 1) * 1_000_003
			}
			feed[i] = stream.Entry_View {
				id      = id,
				content = "猫\nb",
			}
		}
		v := open_entries(t, feed)
		bad := 0
		for i in 0 ..< N {
			e, ok := entry(&v, feed[i].id)
			if !ok || e.first_line != uint(2 * i) || e.line_count != 2 {
				bad += 1
			}
			id, _, bok := block_of(&v, uint(2 * i + 1))
			if !bok || id != feed[i].id {
				bad += 1
			}
		}
		testing.expect_value(t, bad, 0)
		// growth of the tail keeps every earlier id and first line
		g := generation(&v)
		feed[N - 1].content = "猫\nb\nc"
		testing.expect_value(t, refresh_entries(&v, feed, 1), Error.None)
		testing.expect_value(t, generation(&v), g + 1)
		for i in 0 ..< N {
			e, ok := entry(&v, feed[i].id)
			want := uint(2) if i < N - 1 else uint(3)
			if !ok || e.first_line != uint(2 * i) || e.line_count != want {
				bad += 1
			}
		}
		testing.expect_value(t, bad, 0)
		testing.expect_value(t, refresh_entries(&v, feed, 1), Error.None)
		testing.expect_value(t, generation(&v), g + 1)
		destroy(&v)
	}
}

// ---------------------------------------------------------------------------
// allocation fault sweeps

@(test)
fault_sweep_init :: proc(t: ^testing.T) {
	f := Fault {
		backing = context.allocator,
		budget  = max(int),
	}
	v: View
	testing.expect_value(t, init(&v, fault_allocator(&f), f.backing), Error.None)
	total := f.calls
	destroy(&v)
	testing.expect(t, total > 0)
	for k in 0 ..< total {
		g := Fault {
			backing = context.allocator,
			budget  = k,
		}
		w: View
		e := init(&w, fault_allocator(&g), g.backing)
		testing.expect(t, g.failed)
		testing.expect_value(t, e, Error.Out_Of_Memory)
		testing.expect(t, w.s == nil)
		g.budget = max(int)
		testing.expect_value(t, init(&w, fault_allocator(&g), g.backing), Error.None)
		destroy(&w)
	}
}

@(test)
fault_sweep_rich_source :: proc(t: ^testing.T) {
	store: rich.Rich_Store
	rich.store_init(&store)
	defer rich.store_destroy(&store)
	_, _ = rich.add_span(&store, rich.Rich_Span{from = 0, to = 2, bold = {true, true}}, 5)
	src := Rich_Source {
		text  = "ab猫",
		store = &store,
	}
	f := Fault {
		backing = context.allocator,
	}
	v := fault_view(&f)
	f.calls = 0
	_, err := set_source(&v, src)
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
		_, e := set_source(&w, src)
		testing.expect(t, g.failed)
		testing.expect(t, e != .None)
		testing.expect_value(t, source_kind(&w), Kind.None)
		testing.expect_value(t, generation(&w), u64(0))
		g.budget = max(int)
		_, e = set_source(&w, src)
		testing.expect_value(t, e, Error.None)
		c, _ := mark_count(&w, .Rich)
		testing.expect_value(t, c, uint(1))
		destroy(&w)
	}
}

@(test)
fault_sweep_refresh_preserves_committed_state :: proc(t: ^testing.T) {
	more := [2]stream.Entry_View{{id = 1, content = "ab"}, {id = 2, content = "😀c\n猫猫猫"}}
	fx: Ab_Fixture
	ab_fixture(&fx)
	f := Fault {
		backing = context.allocator,
	}
	setup :: proc(f: ^Fault, fx: ^Ab_Fixture) -> (View, Live) {
		w := fault_view(f)
		_, _ = set_source(&w, ab_feed[:])
		_, _ = search(&w, "c")
		_ = set_selection(&w, document.Selection{anchor = 0, head = 2})
		lw := live_of(&w, 1, 1)
		_, _ = publish(&w, lw, pass_of(lw, fx))
		return w, lw
	}
	v, _ := setup(&f, &fx)
	f.calls = 0
	testing.expect_value(t, refresh_entries(&v, more[:], 1), Error.None)
	total := f.calls
	destroy(&v)
	testing.expect(t, total > 0)
	for k in 0 ..< total {
		g := Fault {
			backing = context.allocator,
		}
		w, lw := setup(&g, &fx)
		gen := generation(&w)
		top, _ := scroll_top(&w)
		g.calls = 0
		g.budget = k
		e := refresh_entries(&w, more[:], 1)
		testing.expect(t, g.failed)
		testing.expect(t, e != .None)
		testing.expect_value(t, generation(&w), gen)
		testing.expect_value(t, version(&w), u64(0))
		top2, _ := scroll_top(&w)
		testing.expect_value(t, top2, top)
		sel, _ := selection(&w)
		testing.expect_value(t, sel, document.Selection{anchor = 0, head = 2})
		sc, _ := mark_count(&w, .Search)
		testing.expect_value(t, sc, uint(1))
		_, still := frame(&w, lw)
		testing.expect(t, still)
		g.budget = max(int)
		testing.expect_value(t, refresh_entries(&w, more[:], 1), Error.None)
		destroy(&w)
	}
}
