#+test
package document_view

import "core:strings"
import "core:testing"
import "../document"
import "../lasso"
import "../stream"

Ab_Fixture :: struct {
	rows:  [3]Layout_Row,
	r0:    [1]Run,
	r1:    [2]Run,
	r2:    [1]Run,
	media: [1]Media,
}

// ab_fixture lays out "ab\n😀c\n猫"; the slices point into f.
ab_fixture :: proc(f: ^Ab_Fixture) {
	f.r0 = {{0, 2, {0, 0, 20, 20}, false}}
	f.r1 = {{3, 7, {0, 20, 20, 40}, false}, {7, 8, {20, 20, 40, 40}, false}}
	f.r2 = {{9, 12, {0, 40, 20, 60}, false}}
	f.rows = ab_rows()
	f.rows[0].runs = f.r0[:]
	f.rows[1].runs = f.r1[:]
	f.rows[2].runs = f.r2[:]
	f.media = {{id = 9, box = {50, 0, 90, 25}}}
}

pass_of :: proc(l: Live, f: ^Ab_Fixture) -> Pass {
	return Pass{live = l, rows = f.rows[:], media = f.media[:]}
}

@(test)
clipped_frame_publishes_text_and_media_from_one_pass :: proc(t: ^testing.T) {
	v := open_entries(t, ab_feed[:])
	defer destroy(&v)
	f: Ab_Fixture
	ab_fixture(&f)
	f.media = {{id = 9, box = {50, 0, 90, 25}}}
	l := live_of(&v, 1, 1, lasso.Box{0, 0, 100, 30})
	rev, err := publish(&v, l, pass_of(l, &f))
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, rev, u64(1))
	fr, ok := frame(&v, l)
	testing.expect(t, ok)
	testing.expect_value(t, fr.revision, u64(1))
	testing.expect_value(t, len(fr.targets), 4)
	testing.expect_value(t, fr.targets[0], lasso.Target{box = {0, 0, 20, 20}, kind = .Text, id = 1, from = 0, to = 2})
	testing.expect_value(t, fr.targets[1], lasso.Target{box = {0, 20, 20, 30}, kind = .Text, id = 2, from = 0, to = 4})
	testing.expect_value(t, fr.targets[2], lasso.Target{box = {20, 20, 40, 30}, kind = .Text, id = 2, from = 4, to = 5})
	testing.expect_value(t, fr.targets[3], lasso.Target{box = {50, 0, 90, 25}, kind = .Media, id = 9})
	// complete block strings, including a valid offscreen id
	b2, bok := block_text(&v, l, 1, 2)
	testing.expect(t, bok)
	testing.expect_value(t, b2, "😀c\n猫")
	b1, _ := block_text(&v, l, 1, 1)
	testing.expect_value(t, b1, "ab")
	_, miss := block_text(&v, l, 1, 3)
	testing.expect(t, !miss)
	_, stale := block_text(&v, l, 2, 2)
	testing.expect(t, !stale)
	testing.expect(t, is_current(&v, l, u64(1)))
	testing.expect(t, is_current(&v, l, nil))
	testing.expect(t, !is_current(&v, l, u64(2)))
}

@(test)
composing_empty_and_clipped_out_runs_are_skipped :: proc(t: ^testing.T) {
	v := open_entries(t, ab_feed[:])
	defer destroy(&v)
	f: Ab_Fixture
	ab_fixture(&f)
	f.r1[1].composing = true
	f.rows[2].runs = nil
	l := live_of(&v, 1, 1)
	_, err := publish(&v, l, pass_of(l, &f))
	testing.expect_value(t, err, Error.None)
	fr, _ := frame(&v, l)
	// ab, one visible run of the emoji line and the media box
	testing.expect_value(t, len(fr.targets), 3)
	testing.expect_value(t, fr.targets[1].to, uint(4))
}

@(test)
zero_area_and_reversed_viewports :: proc(t: ^testing.T) {
	v := open_entries(t, ab_feed[:])
	defer destroy(&v)
	f: Ab_Fixture
	ab_fixture(&f)
	l := live_of(&v, 1, 1, lasso.Box{0, 0, 0, 0})
	_, err := publish(&v, l, pass_of(l, &f))
	testing.expect_value(t, err, Error.None)
	fr, ok := frame(&v, l)
	testing.expect(t, ok)
	testing.expect_value(t, len(fr.targets), 0)
	rev := live_of(&v, 2, 2, lasso.Box{10, 10, 0, 0})
	_, err = publish(&v, rev, pass_of(rev, &f))
	testing.expect_value(t, err, Error.Invalid_Data)
	_, ok = frame(&v, rev)
	testing.expect(t, !ok)
	_, ok = frame(&v, l)
	testing.expect(t, !ok) // a new identity retired the old pair
}

@(test)
invalid_geometry_is_rejected_and_retry_is_equivalent :: proc(t: ^testing.T) {
	v := open_entries(t, ab_feed[:])
	defer destroy(&v)
	f: Ab_Fixture
	ab_fixture(&f)
	l := live_of(&v, 1, 1)
	good := f.rows[1].from
	f.rows[1].from = 4 // inside the emoji scalar
	_, err := publish(&v, l, pass_of(l, &f))
	testing.expect_value(t, err, Error.Invalid_Data)
	f.rows[1].from = good
	f.rows[0].line = 9
	_, err = publish(&v, l, pass_of(l, &f))
	testing.expect_value(t, err, Error.Invalid_Data)
	f.rows[0].line = 0
	f.r1[0].to = 99 // run beyond its row
	_, err = publish(&v, l, pass_of(l, &f))
	testing.expect_value(t, err, Error.Invalid_Data)
	_, ok := frame(&v, l)
	testing.expect(t, !ok)
	f.r1[0].to = 7
	// the identical key may retry after a failed build and issues revision 1
	rev, err2 := publish(&v, l, pass_of(l, &f))
	testing.expect_value(t, err2, Error.None)
	testing.expect_value(t, rev, u64(1))
	// duplicate committed identity is obsolete and preserves the pair
	_, err = publish(&v, l, pass_of(l, &f))
	testing.expect_value(t, err, Error.Obsolete)
	_, ok = frame(&v, l)
	testing.expect(t, ok)
}

@(test)
pass_identity_is_monotone :: proc(t: ^testing.T) {
	v := open_entries(t, ab_feed[:])
	defer destroy(&v)
	f: Ab_Fixture
	ab_fixture(&f)
	l1 := live_of(&v, 1, 1)
	_, err := publish(&v, l1, pass_of(l1, &f))
	testing.expect_value(t, err, Error.None)
	// identical inputs republished with a stronger identity: new revision
	l2 := live_of(&v, 2, 2)
	rev, err2 := publish(&v, l2, pass_of(l2, &f))
	testing.expect_value(t, err2, Error.None)
	testing.expect_value(t, rev, u64(2))
	testing.expect(t, !is_current(&v, l1, u64(1)))
	testing.expect(t, is_current(&v, l2, u64(2)))
	// a media-only change: new serial, same text revision
	l3 := live_of(&v, 2, 3)
	rev, err2 = publish(&v, l3, pass_of(l3, &f))
	testing.expect_value(t, err2, Error.None)
	testing.expect_value(t, rev, u64(3))
	// decreasing text revision with an increasing serial is obsolete
	bad := live_of(&v, 1, 9)
	_, err = publish(&v, bad, pass_of(bad, &f))
	testing.expect_value(t, err, Error.Obsolete)
	// equal text revision with changed fields conflicts
	conflict := live_of(&v, 2, 4)
	conflict.font_key = 77
	_, err = publish(&v, conflict, pass_of(conflict, &f))
	testing.expect_value(t, err, Error.Invalid_Data)
	// equal serial with changed fields conflicts
	same := live_of(&v, 2, 3)
	same.font_key = 5
	_, err = publish(&v, same, pass_of(same, &f))
	testing.expect_value(t, err, Error.Invalid_Data)
	// zero identity fields are invalid
	zero := live_of(&v, 0, 5)
	_, err = publish(&v, zero, pass_of(zero, &f))
	testing.expect_value(t, err, Error.Invalid_Data)
	// a recreated surface advances the lifetime and may restart counters
	fresh := live_of(&v, 1, 1)
	fresh.lifetime_id = 2
	rev, err2 = publish(&v, fresh, pass_of(fresh, &f))
	testing.expect_value(t, err2, Error.None)
	testing.expect_value(t, rev, u64(4))
	old := live_of(&v, 5, 5)
	_, err = publish(&v, old, pass_of(old, &f))
	testing.expect_value(t, err, Error.Obsolete)
}

@(test)
pass_must_match_the_sampled_live :: proc(t: ^testing.T) {
	v := open_entries(t, ab_feed[:])
	defer destroy(&v)
	f: Ab_Fixture
	ab_fixture(&f)
	l := live_of(&v, 1, 1)
	other := l
	other.font_key = 3
	_, err := publish(&v, l, pass_of(other, &f))
	testing.expect_value(t, err, Error.Obsolete)
	_, err = publish(&v, l, nil)
	testing.expect_value(t, err, Error.Unavailable)
	// the missing pass closed the retry window for this identity
	_, err = publish(&v, l, pass_of(l, &f))
	testing.expect_value(t, err, Error.Obsolete)
	_, err = publish(&v, nil, nil)
	testing.expect_value(t, err, Error.Unavailable)
}

@(test)
model_changes_retire_the_pair :: proc(t: ^testing.T) {
	v := open_entries(t, ab_feed[:])
	defer destroy(&v)
	f: Ab_Fixture
	ab_fixture(&f)
	l := live_of(&v, 1, 1)
	_, err := publish(&v, l, pass_of(l, &f))
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, set_selection(&v, document.Selection{anchor = 0, head = 2}), Error.None)
	_, ok := frame(&v, l)
	testing.expect(t, !ok)
	// the old generation is obsolete
	_, err = publish(&v, l, pass_of(l, &f))
	testing.expect_value(t, err, Error.Obsolete)
	// a live that does not match the engine selection is unavailable
	stale := live_of(&v, 2, 2)
	stale.selection = document.Selection{anchor = 0, head = 1}
	_, err = publish(&v, stale, pass_of(stale, &f))
	testing.expect_value(t, err, Error.Unavailable)
	// a pending correction refuses publication until a final measure
	more := [2]stream.Entry_View{{id = 1, content = "ab"}, {id = 2, content = "😀c\n猫猫"}}
	testing.expect_value(t, refresh_entries(&v, more[:], 1), Error.None)
	pending := live_of(&v, 3, 3)
	_, err = publish(&v, pending, pass_of(pending, &f))
	testing.expect_value(t, err, Error.Unavailable)
	_, _, merr := measure(&v, generation(&v), nil, true)
	testing.expect_value(t, merr, Error.None)
	next := live_of(&v, 4, 4)
	_, err = publish(&v, next, pass_of(next, &f))
	testing.expect_value(t, err, Error.None)
	// invalidate retires and closes
	testing.expect_value(t, invalidate(&v), Error.None)
	_, ok = frame(&v, next)
	testing.expect(t, !ok)
	_, err = publish(&v, next, pass_of(next, &f))
	testing.expect_value(t, err, Error.Obsolete)
}

@(test)
stale_stroke_goes_pending_and_retry_emits_once :: proc(t: ^testing.T) {
	v := open_entries(t, ab_feed[:])
	defer destroy(&v)
	f: Ab_Fixture
	ab_fixture(&f)
	l1 := live_of(&v, 1, 1)
	_, err := publish(&v, l1, pass_of(l1, &f))
	testing.expect_value(t, err, Error.None)
	ev, serr := start(&v, lasso.Point{-10, -10}, l1)
	testing.expect_value(t, serr, Error.None)
	testing.expect_value(t, ev.kind, lasso.Event_Kind.None)
	testing.expect_value(t, move(&v, lasso.Point{500, -10}), Error.None)
	testing.expect_value(t, move(&v, lasso.Point{500, 500}), Error.None)
	// the text surface now samples a different text revision: stale geometry
	l2 := live_of(&v, 2, 2)
	ev, serr = release(&v, lasso.Point{-10, 500}, l2)
	testing.expect_value(t, serr, Error.None)
	testing.expect_value(t, ev.kind, lasso.Event_Kind.None)
	st := stroke(&v)
	testing.expect_value(t, st.phase, lasso.Phase.Pending)
	// an obsolete token does nothing
	ev, serr = retry(&v, st.token + 7, l2)
	testing.expect_value(t, ev.kind, lasso.Event_Kind.None)
	// retry without a fresh publication does not emit and spends no tick
	ev, _ = retry(&v, st.token, l2)
	testing.expect_value(t, ev.kind, lasso.Event_Kind.None)
	testing.expect_value(t, stroke(&v).ticks, u8(0))
	// a fresh pass under a stronger identity, then one retry emits once
	_, err = publish(&v, l2, pass_of(l2, &f))
	testing.expect_value(t, err, Error.None)
	ev, serr = retry(&v, st.token, l2)
	testing.expect_value(t, serr, Error.None)
	testing.expect_value(t, ev.kind, lasso.Event_Kind.Emitted)
	testing.expect_value(t, ev.token, st.token)
	testing.expect(t, strings.contains(ev.selection.text, "猫"))
	testing.expect(t, len(ev.selection.media) == 1 && ev.selection.media[0] == 9)
	lasso.selection_destroy(&ev.selection)
	again, _ := retry(&v, st.token, l2)
	testing.expect_value(t, again.kind, lasso.Event_Kind.None)
	testing.expect_value(t, stroke(&v).phase, lasso.Phase.Idle)
}

@(test)
second_missed_tick_cancels_once_and_escape_replacement :: proc(t: ^testing.T) {
	v := open_entries(t, ab_feed[:])
	defer destroy(&v)
	l := live_of(&v, 1, 1)
	_, _ = start(&v, lasso.Point{0, 0}, l)
	_ = move(&v, lasso.Point{10, 0})
	ev, _ := release(&v, lasso.Point{10, 10}, nil)
	testing.expect_value(t, ev.kind, lasso.Event_Kind.None)
	tok := stroke(&v).token
	ev, _ = tick(&v, tok, nil)
	testing.expect_value(t, ev.kind, lasso.Event_Kind.None)
	ev, _ = tick(&v, tok, nil)
	testing.expect_value(t, ev.kind, lasso.Event_Kind.Cancelled)
	testing.expect_value(t, ev.reason, lasso.Cancel_Reason.Stale_Layout)
	ev, _ = tick(&v, tok, nil)
	testing.expect_value(t, ev.kind, lasso.Event_Kind.None)
	// source replacement cancels an active stroke once
	_, _ = start(&v, lasso.Point{0, 0}, nil)
	tok2 := stroke(&v).token
	cev, err := set_source(&v, Text_Source{text = "new"})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, cev.kind, lasso.Event_Kind.Cancelled)
	testing.expect_value(t, cev.reason, lasso.Cancel_Reason.Escape)
	testing.expect_value(t, cev.token, tok2)
	late, _ := tick(&v, tok2, nil)
	testing.expect_value(t, late.kind, lasso.Event_Kind.None)
	esc, _ := escape(&v)
	testing.expect_value(t, esc.kind, lasso.Event_Kind.None)
}

@(test)
empty_stream_publishes_no_text :: proc(t: ^testing.T) {
	v := open_entries(t, nil)
	defer destroy(&v)
	runs := [1]Run{{0, 0, {0, 0, 10, 10}, false}}
	rows := [1]Layout_Row{{line = 0, from = 0, to = 0, box = {0, 0, 50, 20}, runs = runs[:]}}
	l := live_of(&v, 1, 1)
	_, err := publish(&v, l, Pass{live = l, rows = rows[:]})
	testing.expect_value(t, err, Error.None)
	fr, ok := frame(&v, l)
	testing.expect(t, ok)
	testing.expect_value(t, len(fr.targets), 0)
	rows[0].line = 1
	l2 := live_of(&v, 2, 2)
	_, err = publish(&v, l2, Pass{live = l2, rows = rows[:]})
	testing.expect_value(t, err, Error.Invalid_Data)
}
