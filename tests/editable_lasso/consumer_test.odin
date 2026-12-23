#+build darwin
package editable_lasso_consumer

// Public-API consumer of emaki:editable_lasso with real Gekko shaped caret
// stops. It imports only the exported attachment API, headless lasso types and
// the Gekko text shaper. Expected byte boundaries are literal UTF-8 offsets
// written by hand, never read back from the adapter.
//
// This consumer does not exercise a workspace pane, an offscreen Gekko
// surface or pixels. See odin/editable_lasso/implementation.md for the gap.

import "core:math"
import "core:testing"
import el "emaki:editable_lasso"
import "emaki:lasso"
import gtext "../../vendor/gekko/text"

SIZE :: 16.0
LINE :: "Aé猫. Next." // bytes A0 é1..3 猫3..6 .6..7 space7 N8 e9 x10 t11 .12 end13

Seen :: struct {
	count:  int,
	kind:   lasso.Event_Kind,
	reason: lasso.Cancel_Reason,
	text:   [64]u8,
	n:      int,
	ranges: [4]lasso.Text_Range,
	nr:     int,
	media:  [4]u64,
	nm:     int,
}

collect :: proc(user: rawptr, ev: ^lasso.Event) {
	s := (^Seen)(user)
	s.count += 1
	s.kind, s.reason = ev.kind, ev.reason
	s.n = copy(s.text[:], ev.selection.text)
	s.nr = copy(s.ranges[:], ev.selection.ranges)
	s.nm = copy(s.media[:], ev.selection.media)
}

seen_text :: proc(s: ^Seen) -> string {
	return string(s.text[:s.n])
}

inputs :: proc(source: u64) -> el.Inputs {
	return el.Inputs{source = source, heights = 1, font = 16, gutter = 34, bounds = {0, 0, 400, 200}, clip = {0, 0, 400, 200}, extent = {400, 200}, pixels = {400, 200}, scale = 1}
}

// shape_targets makes one cluster box per shaped stop interval. y and h are the
// visual row, base the byte offset of the slice inside the block.
shape_targets :: proc(out: ^[dynamic]lasso.Target, id: u64, base: int, text: string, x0, y, h: f64) -> (stops: [dynamic]int) {
	line: gtext.Line
	if gtext.line_init(&line, text, "", SIZE) != .None {
		return nil
	}
	defer gtext.line_destroy(&line)
	for st in line.stops {
		append(&stops, st.byte_offset)
	}
	for i in 0 ..< len(line.stops) - 1 {
		a, e := line.stops[i], line.stops[i + 1]
		append(out, lasso.Target{
			box = {i32(math.floor(x0 + a.primary)), i32(y), i32(math.ceil(x0 + e.primary)), i32(y + h)},
			kind = .Text,
			id = id,
			from = uint(base + a.byte_offset),
			to = uint(base + e.byte_offset),
		})
	}
	return stops
}

box_of :: proc(ts: []lasso.Target, from: uint) -> lasso.Box {
	for t in ts {
		if t.from == from {
			return t.box
		}
	}
	return {}
}

around :: proc(t: ^testing.T, a: ^el.Attachment, now: el.Inputs, b: lasso.Box) {
	testing.expect_value(t, el.down(a, now, {b.x0 - 1, b.y0 - 1}), el.Error.None)
	testing.expect_value(t, el.move(a, {b.x1 + 1, b.y0 - 1}), el.Error.None)
	testing.expect_value(t, el.move(a, {b.x1 + 1, b.y1 + 1}), el.Error.None)
	testing.expect_value(t, el.up(a, now, {b.x0 - 1, b.y1 + 1}), el.Error.None)
}

@(test)
shaped_clusters_match_literal_utf8_boundaries :: proc(t: ^testing.T) {
	ts: [dynamic]lasso.Target
	defer delete(ts)
	stops := shape_targets(&ts, 1, 0, LINE, 34, 20, 20)
	defer delete(stops)
	want := [11]int{0, 1, 3, 6, 7, 8, 9, 10, 11, 12, 13}
	testing.expect_value(t, len(stops), len(want))
	for i in 0 ..< min(len(stops), len(want)) {
		testing.expect_value(t, stops[i], want[i])
	}
	// Combining mark and emoji stay one cluster each.
	c1: [dynamic]lasso.Target
	defer delete(c1)
	s1 := shape_targets(&c1, 2, 0, "éx", 0, 0, 20)
	defer delete(s1)
	testing.expect_value(t, len(s1), 3)
	testing.expect_value(t, s1[0], 0)
	testing.expect_value(t, s1[1], 3)
	testing.expect_value(t, s1[2], 4)
	c2: [dynamic]lasso.Target
	defer delete(c2)
	s2 := shape_targets(&c2, 3, 0, "a😀b", 0, 0, 20)
	defer delete(s2)
	testing.expect_value(t, len(s2), 4)
	testing.expect_value(t, s2[1], 1)
	testing.expect_value(t, s2[2], 5)
	testing.expect_value(t, s2[3], 6)
}

@(test)
cat_cluster_selects_its_sentence_and_empty_hit_is_empty :: proc(t: ^testing.T) {
	ts: [dynamic]lasso.Target
	defer delete(ts)
	stops := shape_targets(&ts, 1, 0, LINE, 34, 20, 20)
	defer delete(stops)
	bl := [2]lasso.Block{{0, "前"}, {1, LINE}}
	a: el.Attachment
	s: Seen
	testing.expect_value(t, el.attach(&a, context.allocator, el.Sink{&s, collect}), el.Error.None)
	defer el.detach(&a)
	now := inputs(0)
	testing.expect_value(t, el.publish(&a, now, now, ts[:], bl[:]), el.Error.None)
	around(t, &a, now, box_of(ts[:], 3))
	testing.expect_value(t, s.count, 1)
	testing.expect_value(t, s.kind, lasso.Event_Kind.Emitted)
	testing.expect_value(t, seen_text(&s), "Aé猫.")
	testing.expect_value(t, s.nr, 1)
	testing.expect_value(t, s.ranges[0], lasso.Text_Range{1, 0, 7})
	// A stroke over empty space emits an empty selection once.
	around(t, &a, now, lasso.Box{300, 150, 340, 190})
	testing.expect_value(t, s.count, 2)
	testing.expect_value(t, s.kind, lasso.Event_Kind.Emitted)
	testing.expect_value(t, s.n, 0)
	testing.expect_value(t, s.nr, 0)
}

@(test)
wrapped_continuation_keeps_line_id_and_visual_order :: proc(t: ^testing.T) {
	// Visual row 0 holds bytes [0,8) including the wrap space, visual row 1
	// holds [8,13) of the same logical line id 1. The second visual index
	// differs from the line id.
	ts: [dynamic]lasso.Target
	defer delete(ts)
	first := shape_targets(&ts, 1, 0, LINE[:8], 34, 0, 20)
	defer delete(first)
	second := shape_targets(&ts, 1, 8, LINE[8:], 34, 20, 20)
	defer delete(second)
	bl := [1]lasso.Block{{1, LINE}}
	a: el.Attachment
	s: Seen
	testing.expect_value(t, el.attach(&a, context.allocator, el.Sink{&s, collect}), el.Error.None)
	defer el.detach(&a)
	now := inputs(0)
	testing.expect_value(t, el.publish(&a, now, now, ts[:], bl[:]), el.Error.None)
	// Rows touch at y 20, and overlap is closed, so the stroke stays strictly
	// inside the N cluster to hit only the continuation row.
	b := box_of(ts[:], 8)
	testing.expect_value(t, b.y0, i32(20))
	testing.expect(t, b.x1 - b.x0 > 4)
	testing.expect_value(t, el.down(&a, now, {b.x0 + 2, b.y0 + 4}), el.Error.None)
	testing.expect_value(t, el.move(&a, {b.x1 - 2, b.y0 + 4}), el.Error.None)
	testing.expect_value(t, el.move(&a, {b.x1 - 2, b.y1 - 4}), el.Error.None)
	testing.expect_value(t, el.up(&a, now, {b.x0 + 2, b.y1 - 4}), el.Error.None)
	testing.expect_value(t, s.count, 1)
	testing.expect_value(t, seen_text(&s), " Next.")
	testing.expect_value(t, s.ranges[0], lasso.Text_Range{1, 7, 13})
}

@(test)
media_and_text_ids_use_independent_namespaces :: proc(t: ^testing.T) {
	ts := [2]lasso.Target {
		{box = {10, 10, 30, 30}, kind = .Text, id = 1, from = 0, to = 1},
		{box = {40, 10, 80, 50}, kind = .Media, id = 1},
	}
	bl := [1]lasso.Block{{1, "Hi."}}
	a: el.Attachment
	s: Seen
	testing.expect_value(t, el.attach(&a, context.allocator, el.Sink{&s, collect}), el.Error.None)
	defer el.detach(&a)
	now := inputs(0)
	testing.expect_value(t, el.publish(&a, now, now, ts[:], bl[:]), el.Error.None)
	around(t, &a, now, lasso.Box{5, 5, 90, 60})
	testing.expect_value(t, s.count, 1)
	testing.expect_value(t, s.nm, 1)
	testing.expect_value(t, s.media[0], u64(1))
	testing.expect_value(t, s.nr, 1)
	testing.expect_value(t, seen_text(&s), "Hi.")
}

@(test)
edit_between_down_and_up_publishes_fresh_text_once :: proc(t: ^testing.T) {
	ts: [dynamic]lasso.Target
	defer delete(ts)
	stops := shape_targets(&ts, 1, 0, LINE, 34, 20, 20)
	defer delete(stops)
	bl := [1]lasso.Block{{1, LINE}}
	a: el.Attachment
	s: Seen
	testing.expect_value(t, el.attach(&a, context.allocator, el.Sink{&s, collect}), el.Error.None)
	defer el.detach(&a)
	v0 := inputs(0)
	testing.expect_value(t, el.publish(&a, v0, v0, ts[:], bl[:]), el.Error.None)
	box := box_of(ts[:], 3)
	testing.expect_value(t, el.down(&a, v0, {box.x0 - 1, box.y0 - 1}), el.Error.None)
	testing.expect_value(t, el.move(&a, {box.x1 + 1, box.y0 - 1}), el.Error.None)
	testing.expect_value(t, el.move(&a, {box.x1 + 1, box.y1 + 1}), el.Error.None)
	// The owner is edited by ordinary input. Bounds are unchanged.
	v1 := inputs(1)
	_, _, live := el.frame(&a, v1)
	testing.expect(t, !live)
	testing.expect_value(t, el.up(&a, v1, {box.x0 - 1, box.y1 + 1}), el.Error.None)
	testing.expect_value(t, el.phase(&a), lasso.Phase.Pending)
	testing.expect_value(t, s.count, 0)
	// Fresh layout of the edited text arrives and settles without a tick.
	edited := "Aé猫! Next."
	ts2: [dynamic]lasso.Target
	defer delete(ts2)
	stops2 := shape_targets(&ts2, 1, 0, edited, 34, 20, 20)
	defer delete(stops2)
	bl2 := [1]lasso.Block{{1, edited}}
	testing.expect_value(t, el.publish(&a, v1, v1, ts2[:], bl2[:]), el.Error.None)
	testing.expect_value(t, el.publication_changed(&a, v1), el.Error.None)
	testing.expect_value(t, s.count, 1)
	testing.expect_value(t, seen_text(&s), "Aé猫!")
	testing.expect_value(t, el.ticks(&a), u8(0))
}

@(test)
fully_hidden_text_has_no_targets_and_is_not_selectable :: proc(t: ^testing.T) {
	// A clipped-away row publishes no target. A stroke over its place emits an
	// empty selection and never reads the hidden block.
	bl := [1]lasso.Block{{1, LINE}}
	a: el.Attachment
	s: Seen
	testing.expect_value(t, el.attach(&a, context.allocator, el.Sink{&s, collect}), el.Error.None)
	defer el.detach(&a)
	now := inputs(0)
	testing.expect_value(t, el.publish(&a, now, now, nil, bl[:]), el.Error.None)
	around(t, &a, now, lasso.Box{0, 0, 100, 100})
	testing.expect_value(t, s.count, 1)
	testing.expect_value(t, s.n, 0)
}

// pending_stroke leaves one finished stroke around the cat cluster waiting
// for a matching publication under `now`.
pending_stroke :: proc(t: ^testing.T, a: ^el.Attachment, pub: el.Inputs, now: el.Inputs, ts: []lasso.Target) {
	b := box_of(ts, 3)
	testing.expect_value(t, el.down(a, pub, {b.x0 - 1, b.y0 - 1}), el.Error.None)
	testing.expect_value(t, el.move(a, {b.x1 + 1, b.y0 - 1}), el.Error.None)
	testing.expect_value(t, el.move(a, {b.x1 + 1, b.y1 + 1}), el.Error.None)
	testing.expect_value(t, el.up(a, now, {b.x0 - 1, b.y1 + 1}), el.Error.None)
}

@(test)
scale_change_rejects_until_matching_layout_then_settles_on_retry :: proc(t: ^testing.T) {
	ts: [dynamic]lasso.Target
	defer delete(ts)
	stops := shape_targets(&ts, 1, 0, LINE, 34, 20, 20)
	defer delete(stops)
	bl := [1]lasso.Block{{1, LINE}}
	a: el.Attachment
	s: Seen
	testing.expect_value(t, el.attach(&a, context.allocator, el.Sink{&s, collect}), el.Error.None)
	defer el.detach(&a)
	v1 := inputs(0)
	testing.expect_value(t, el.publish(&a, v1, v1, ts[:], bl[:]), el.Error.None)
	v2 := v1
	v2.scale, v2.pixels = 2, {800, 400}
	_, _, live := el.frame(&a, v2)
	testing.expect(t, !live)
	pending_stroke(t, &a, v1, v2, ts[:])
	testing.expect_value(t, el.phase(&a), lasso.Phase.Pending)
	testing.expect_value(t, s.count, 0)
	r1, armed := el.wake_pending(&a)
	testing.expect(t, armed)
	// The first tick still sees only the old scale and spends one tick.
	testing.expect_value(t, el.prepared_frame(&a, v2, r1), el.Error.None)
	testing.expect_value(t, el.ticks(&a), u8(1))
	testing.expect_value(t, s.count, 0)
	// A layout for the new scale arrives and the final tick settles once.
	testing.expect_value(t, el.publish(&a, v2, v2, ts[:], bl[:]), el.Error.None)
	r2, armed2 := el.wake_pending(&a)
	testing.expect(t, armed2)
	testing.expect_value(t, el.prepared_frame(&a, v2, r2), el.Error.None)
	testing.expect_value(t, s.count, 1)
	testing.expect_value(t, s.kind, lasso.Event_Kind.Emitted)
	testing.expect_value(t, seen_text(&s), "Aé猫.")
	testing.expect_value(t, el.prepared_frame(&a, v2, r2), el.Error.None)
	testing.expect_value(t, s.count, 1)
}

@(test)
second_stale_tick_cancels_once_and_retired_lifetime_request_is_ignored :: proc(t: ^testing.T) {
	ts: [dynamic]lasso.Target
	defer delete(ts)
	stops := shape_targets(&ts, 1, 0, LINE, 34, 20, 20)
	defer delete(stops)
	bl := [1]lasso.Block{{1, LINE}}
	a: el.Attachment
	s: Seen
	testing.expect_value(t, el.attach(&a, context.allocator, el.Sink{&s, collect}), el.Error.None)
	defer el.detach(&a)
	v0 := inputs(0)
	testing.expect_value(t, el.publish(&a, v0, v0, ts[:], bl[:]), el.Error.None)
	v1 := inputs(1) // edited, never republished
	pending_stroke(t, &a, v0, v1, ts[:])
	r1, _ := el.wake_pending(&a)
	testing.expect_value(t, el.prepared_frame(&a, v1, r1), el.Error.None)
	testing.expect_value(t, el.ticks(&a), u8(1))
	testing.expect_value(t, el.prepared_frame(&a, v1, r1), el.Error.None) // consumed
	testing.expect_value(t, el.ticks(&a), u8(1))
	r2, _ := el.wake_pending(&a)
	testing.expect_value(t, el.prepared_frame(&a, v1, r2), el.Error.None)
	testing.expect_value(t, s.count, 1)
	testing.expect_value(t, s.kind, lasso.Event_Kind.Cancelled)
	testing.expect_value(t, s.reason, lasso.Cancel_Reason.Stale_Layout)
	testing.expect_value(t, el.prepared_frame(&a, v1, r2), el.Error.None)
	testing.expect_value(t, s.count, 1)
	// A request from a retired lifetime cannot spend a tick on a new stroke.
	el.detach(&a)
	testing.expect_value(t, el.attach(&a, context.allocator, el.Sink{&s, collect}), el.Error.None)
	pending_stroke(t, &a, v0, v1, ts[:])
	testing.expect_value(t, el.prepared_frame(&a, v1, r2), el.Error.None)
	testing.expect_value(t, el.ticks(&a), u8(0))
	testing.expect_value(t, s.count, 1)
}

@(test)
replacement_revokes_publication_and_pending_stroke_waits_for_new_one :: proc(t: ^testing.T) {
	ts: [dynamic]lasso.Target
	defer delete(ts)
	stops := shape_targets(&ts, 1, 0, LINE, 34, 20, 20)
	defer delete(stops)
	bl := [1]lasso.Block{{1, LINE}}
	a: el.Attachment
	s: Seen
	testing.expect_value(t, el.attach(&a, context.allocator, el.Sink{&s, collect}), el.Error.None)
	defer el.detach(&a)
	now := inputs(0)
	testing.expect_value(t, el.publish(&a, now, now, ts[:], bl[:]), el.Error.None)
	old, ok := el.stamp(&a)
	testing.expect(t, ok)
	testing.expect_value(t, el.revoke(&a), el.Error.None)
	_, _, live := el.frame(&a, now)
	testing.expect(t, !live)
	pending_stroke(t, &a, now, now, ts[:])
	testing.expect_value(t, el.phase(&a), lasso.Phase.Pending)
	testing.expect_value(t, s.count, 0)
	testing.expect_value(t, el.publish(&a, now, now, ts[:], bl[:]), el.Error.None)
	testing.expect_value(t, el.publication_changed(&a, now), el.Error.None)
	testing.expect_value(t, s.count, 1)
	testing.expect_value(t, seen_text(&s), "Aé猫.")
	// The pre-revocation stamp never reads the new publication.
	_, readable := el.block_text(&a, now, old, 1)
	testing.expect(t, !readable)
}
