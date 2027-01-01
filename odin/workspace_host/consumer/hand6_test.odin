#+test
#+build darwin
package main

import "core:fmt"
import "core:strings"
import "core:testing"
import NS "core:sys/darwin/Foundation"
import ce "emaki:code_editor"
import cn "emaki:composer/native"
import ed "emaki:editor"
import strip "emaki:strip"
import host "emaki:workspace_host"
import sw "emaki:strip_window"

HAND6_LINE :: "0001 The quick brown fox jumps over the lazy dog. 日本語の行です。\n"

hand6_resize :: proc(s: ^Stage, width, height: int) {
	scale := int(s.m.scale)
	s.m.width, s.m.height = f64(width), f64(height)
	s.m.pixel_w, s.m.pixel_h = width * scale, height * scale
	s.m.revision += 1
	sw.host_resize(&s.app.host, sw.metrics_in(s.m), s.now)
}

// lifetime: the running test owns this capture through stage_frame.
@(thread_local)
hand6_badge_rects: ^[dynamic]sw.Rect

hand6_record_badges :: proc(id: sw.Pane_Id, user: rawptr, pl: sw.Placement, c: ^sw.Canvas) -> sw.Draw_Status {
	start := len(c.list.quads)
	result := host.pane_draw(id, user, pl, c)
	if result != .Ok {return result}
	for quad in c.list.quads[start:] {
		if quad.rgba == ce.hop_style_default().fill {
			if _, err := append(hand6_badge_rects, quad.bounds); err != nil {return .Failed}
		}
	}
	return result
}

hop_long_file :: proc(t: ^testing.T, scale: int) {
	NS.scoped_autoreleasepool()
	body := strings.repeat(HAND6_LINE, 200, context.temp_allocator)
	for size in ([3][2]int{{400, 300}, {980, 640}, {1600, 1300}}) {
		s, b, ok := ink_stage(t, scale, .PlainText)
		if !ok {return}
		defer stage_close(t, s)
		hand6_resize(s, size.x, size.y)
		set_code(t, b, body, {})
		stage_refresh(t, s)
		h := &s.app.host
		entries, refusals := len(h.cache.entries), h.cnt.refusals
		_ = host.code_hop_start(b)
		rects: [dynamic]sw.Rect
		defer delete(rects)
		hand6_badge_rects = &rects
		h.recs[INK_PANE].ops.draw = hand6_record_badges
		px := stage_frame(t, s)
		h.recs[INK_PANE].ops.draw = host.pane_draw
		hand6_badge_rects = nil
		defer delete(px)
		testing.expect(t, host.code_hop_active(b) && h.recs[INK_PANE].drawn)
		testing.expect_value(t, h.cnt.refusals, refusals)
		testing.expectf(t, len(h.cache.entries) <= entries + 42, "%v: %d extra sprites", size, len(h.cache.entries) - entries)
		font := f64(ed.engine_font_size(&b.eng))
		lo, hi := body_pixels(s, b)
		no_quad, no_ink, sampled := 0, 0, 0
		for row in b.rows {
			for at in ([10]int{0, 5, 9, 15, 21, 25, 31, 36, 40, 45}) {
				if at >= len(row.text) || (at == 0 && row.range.from == 0) {continue}
				x0 := b.body.x + host.CODE_GUTTER + shaped_x(t, row.text, at, font)
				top := b.body.y + f64(row.top)
				bottom := top + f64(row.height)
				x := int((x0 + 1) * f64(scale))
				y := int((top + bottom) * f64(scale) / 2)
				if x < lo.x || x >= hi.x || y < lo.y || y >= hi.y {continue}
				sampled += 1
				has_quad := false
				for rect in rects {
					if abs(rect.x - x0) < 0.5 && rect.y <= f64(y) / f64(scale) &&
					   f64(y) / f64(scale) < rect.y + rect.height {
						has_quad = true
						break
					}
				}
				if !has_quad {no_quad += 1}
				// Overlapping labels retain nearest-first priority. A nearer
				// glyph can cover this center pixel; also sample the fill margin.
				has_ink := false
				for line in ([3]int{y, int((top + 1) * f64(scale)), int((bottom - 2) * f64(scale))}) {
					if line < lo.y || line >= hi.y {continue}
					i := (line * s.m.pixel_w + x) * 4
					if i + 3 < len(px) && badge_colored(px, i) {has_ink = true}
				}
				if !has_ink {no_ink += 1}
			}
		}
		testing.expectf(t, sampled > 0 && no_quad == 0 && no_ink == 0,
			"%v: %d missing badge quads and %d missing amber samples at %d word starts", size, no_quad, no_ink, sampled)
	}
}

dense_code_draws :: proc(t: ^testing.T, scale: int) {
	NS.scoped_autoreleasepool()
	body := strings.builder_make(context.temp_allocator)
	for i in 0 ..< 200 {
		fmt.sbprintfln(&body, "let v%d = call%d(\"s%d\", %d) + if x%d { fn%d } else { %d }; // c%d", i, i, i, i, i, i, i + 1000, i)
	}
	for size in ([2][2]int{{1200, 760}, {1600, 1300}}) {
		s, b, ok := ink_stage(t, scale, .Rust)
		if !ok {return}
		defer stage_close(t, s)
		hand6_resize(s, size.x, size.y)
		set_code(t, b, strings.to_string(body), {})
		h := &s.app.host
		refusals := h.cnt.refusals
		stage_refresh(t, s)
		testing.expect(t, h.recs[INK_PANE].drawn)
		testing.expect_value(t, h.cnt.refusals, refusals)
	}
}

@(test) hop_long_file_at_1x :: proc(t: ^testing.T) {hop_long_file(t, 1)}
@(test) hop_long_file_at_2x :: proc(t: ^testing.T) {hop_long_file(t, 2)}
@(test) dense_code_draws_at_1x :: proc(t: ^testing.T) {dense_code_draws(t, 1)}
@(test) dense_code_draws_at_2x :: proc(t: ^testing.T) {dense_code_draws(t, 2)}

@(test)
refused_labels_keep_the_document :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	body := strings.repeat(HAND6_LINE, 40, context.temp_allocator)
	for kind in ([3]host.Kind{.Code, .Document, .Stream}) {
		specs := [?]host.Pane_Spec{{kind = kind, title = "Pane", width = strip.proportion(1, 1),
			code_text = body, language = .PlainText, doc_text = body}}
		s, ok := stage_open(t, specs[:], 1)
		if !ok {return}
		defer stage_close(t, s)
		b := stage_focus(t, s, 0)
		if kind == .Stream {history_reply(t, s, 0, body)}
		before := stage_frame(t, s)
		defer delete(before)
		h := &s.app.host
		h.cache.limits.max_bytes = h.cache.bytes
		refusals := h.cnt.refusals
		testing.expect(t, sw.host_key(h, {code = 38, shortcut = 'j', mods = {.Command}}, s.now))
		testing.expect(t, hand6_hop_active(b))
		px := stage_frame(t, s)
		defer delete(px)
		testing.expectf(t, h.recs[0].drawn && h.cnt.refusals == refusals, "%v pane refused", kind)
		testing.expectf(t, len(px) > 0 && badge_pixels(px) == 0, "%v left partial labels", kind)
		testing.expectf(t, hand6_same_body(s, b, before, px), "%v body changed", kind)
		testing.expect_value(t, s.ws.hop_note, s.ws.dec_keys[0])
		// The Document custom operation is already prepared. The next damaged
		// frame ends its session and must still draw the underlying body.
		next := stage_frame(t, s)
		defer delete(next)
		testing.expectf(t, !hand6_hop_active(b), "%v session remains live", kind)
		testing.expectf(t, hand6_same_body(s, b, before, next), "%v next body changed", kind)
		testing.expect_value(t, h.cnt.refusals, refusals)
		testing.expect_value(t, sw.tc_pin_count(&h.cache), 0)
		// The native workspace key route clears chrome notes before dispatch.
		s.app.cfg.user = &s.ws
		_ = host.workspace_key(nil, s.app, {kind = .Down, key_code = 53})
		testing.expect_value(t, s.ws.hop_note, u64(0))
	}
}

@(test)
contended_labels_retry :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	s, b, ok := ink_stage(t, 1, .PlainText)
	if !ok {return}
	defer stage_close(t, s)
	set_code(t, b, "alpha beta gamma delta", {})
	stage_refresh(t, s)
	h := &s.app.host
	sw.host_damage(h)
	s.now += 100
	s.seq += 1
	held := -1
	_, captured := capture(&s.ws, &s.f, s.m, s.seq, s.now, &held)
	if !testing.expect(t, captured && held >= 0) {return}
	inc := h.lc.slots[held].inc
	defer if h.lc.slots[held].state == .Submitted {
		_ = sw.host_complete(h, held, inc, true)
	}
	// A distinct sprite belongs to the earlier submitted slot. Its release
	// makes room for the labels without raising the budget.
	extra := strings.repeat("W", 80, context.temp_allocator)
	entry, st := sw.tc_get(&h.cache, extra, 16, {1, 1, 1, 1}, {1, 1}, held)
	if !testing.expect_value(t, st, sw.Text_Status.Ok) {return}
	if _, err := append(&h.slots[held].list.pins, entry); err != nil {
		sw.tc_unpin(&h.cache, entry, held)
		testing.expect(t, false, "could not retain earlier frame's pin")
		return
	}
	h.cache.limits.max_bytes = h.cache.bytes
	_ = host.code_hop_start(b)
	if !testing.expect(t, host.code_hop_active(b)) {return}

	s.now += 100
	s.seq += 1
	m := sw.metrics_in(s.m)
	if !testing.expect(t, host.frame_begin(&s.ws, nil, nil, s.app.renderer, &s.app.tp, sw.target_of(m), s.m, -1, s.seq)) {return}
	a, slot := sw.host_begin_attempt(h, s.now, s.seq, m)
	if a == .Go {
		sw.host_encode_failed(h, slot, s.now)
		sw.host_end_attempt(h, s.now)
	}
	host.frame_end(&s.ws)
	testing.expect_value(t, a, sw.Attempt.Defer)
	testing.expect(t, host.code_hop_active(b) && s.ws.hop_note == 0 && h.lc.deferred)
	testing.expect_value(t, sw.host_complete(h, held, inc, true), sw.Complete_Result.Done)
	px := stage_frame(t, s)
	defer delete(px)
	testing.expect(t, host.code_hop_active(b) && badge_pixels(px) > 0)
	testing.expect_value(t, sw.tc_pin_count(&h.cache), 0)
}

hand6_hop_active :: proc(b: ^host.Pane_Box) -> bool {
	#partial switch b.kind {
	case .Code: return host.code_hop_active(b)
	case .Document: return host.document_hop_count(b) > 0
	case .Stream: return cn.history_hop_active(&b.stream.adapter)
	case: return false
	}
}

hand6_same_body :: proc(s: ^Stage, b: ^host.Pane_Box, before, after: []u8) -> bool {
	if len(before) == 0 || len(before) != len(after) {return false}
	lo, hi := body_pixels(s, b)
	for y in lo.y ..< hi.y {
		a, z := (y * s.m.pixel_w + lo.x) * 4, (y * s.m.pixel_w + hi.x) * 4
		if string(before[a:z]) != string(after[a:z]) {return false}
	}
	return true
}
