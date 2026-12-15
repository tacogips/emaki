#+test
package rich

// Independent tests: a reference model written from design.md alone (it shares
// no code with rich.odin's mapping), boundary cases, an integration session and
// extra allocation-injection operations. See tests.md.

import "base:runtime"
import "core:slice"
import "core:testing"
import document "../document"

// ---------------------------------------------------------------------------
// Deterministic generator

Ind_Rng :: struct {
	state: u64,
}

ind_next :: proc(r: ^Ind_Rng) -> u64 {
	x := r.state
	x ~= x << 13
	x ~= x >> 7
	x ~= x << 17
	r.state = x
	return x
}

ind_below :: proc(r: ^Ind_Rng, n: uint) -> uint {
	return uint(ind_next(r) % u64(n))
}

// ---------------------------------------------------------------------------
// Reference model: byte text, (from, to, inclusive) spans, (id, pos) anchors.

IND_MAX_IDS :: 256

Ind_Span :: struct {
	from, to:  uint,
	inclusive: bool,
}

Ind_El :: struct {
	id:    u64,
	pos:   uint,
	video: bool,
}

Ind_Model :: struct {
	text:  [dynamic]u8,
	spans: [dynamic]Ind_Span,
	els:   [dynamic]Ind_El,
	next:  u64,
	dur:   [IND_MAX_IDS]u64,
}

// Position mapping through [f, to) -> k bytes, by explicit case analysis that
// differs in shape from the implementation's branch order.
ind_map :: proc(p, f, to, k: uint, after: bool) -> uint {
	if f == to {
		if p < f {
			return p
		}
		if p > f {
			return p + k
		}
		return f + k if after else f
	}
	if p <= f {
		return p
	}
	if p < to {
		return f + k if after else f
	}
	if p == to {
		return f + k
	}
	return p - (to - f) + k
}

ind_edit :: proc(m: ^Ind_Model, f, to: uint, ins: string) {
	k := uint(len(ins))
	kept := 0
	for sp in m.spans {
		nf := ind_map(sp.from, f, to, k, true)
		nt := ind_map(sp.to, f, to, k, sp.inclusive)
		if nf < nt {
			m.spans[kept] = Ind_Span{nf, nt, sp.inclusive}
			kept += 1
		}
	}
	resize(&m.spans, kept)
	kept = 0
	for el in m.els {
		if f <= el.pos && el.pos < to {
			continue
		}
		moved := el
		moved.pos = ind_map(el.pos, f, to, k, true)
		m.els[kept] = moved
		kept += 1
	}
	resize(&m.els, kept)
	next_text: [dynamic]u8
	append(&next_text, ..m.text[:f])
	append(&next_text, ..transmute([]u8)ins)
	append(&next_text, ..m.text[to:])
	delete(m.text)
	m.text = next_text
}

ind_boundary :: proc(text: []u8, off: uint) -> bool {
	n := uint(len(text))
	if off == 0 || off == n {
		return true
	}
	if off > n {
		return false
	}
	return (text[off] & 0xC0) != 0x80
}

ind_media :: proc(r: ^Ind_Rng) -> (Media_Kind, bool) {
	switch ind_below(r, 4) {
	case 0:
		return Image{"i", "alt"}, false
	case 1:
		return Video{src = "v", poster = some("p"), duration_ms = 50}, true
	case 2:
		return Canvas{7, "c"}, false
	}
	return Custom{"k", "payload"}, false
}

ind_check :: proc(t: ^testing.T, s: ^Rich_Store, d: ^document.Document, m: ^Ind_Model, h, step: int) -> bool {
	text := document.document_text(d)
	if !testing.expectf(t, string(m.text[:]) == text, "history %d step %d: text %q want %q", h, step, text, string(m.text[:])) {
		return false
	}
	got := spans(s)
	if !testing.expectf(t, len(got) == len(m.spans), "history %d step %d: %d spans want %d", h, step, len(got), len(m.spans)) {
		return false
	}
	for sp, i in got {
		w := m.spans[i]
		if !testing.expectf(t, sp.from == w.from && sp.to == w.to && sp.inclusive == w.inclusive, "history %d step %d: span %d is [%d,%d) incl=%v want [%d,%d) incl=%v", h, step, i, sp.from, sp.to, sp.inclusive, w.from, w.to, w.inclusive) {
			return false
		}
		if sp.font_size.present {
			if !testing.expect(t, sp.font_size.value >= 1 && sp.font_size.value <= 400) {
				return false
			}
		}
	}
	els := elements(s)
	if !testing.expectf(t, len(els) == len(m.els), "history %d step %d: %d elements want %d", h, step, len(els), len(m.els)) {
		return false
	}
	n := uint(len(text))
	videos := 0
	for el, i in els {
		w := m.els[i]
		if !testing.expectf(t, el.id == w.id && el.pos == w.pos, "history %d step %d: element %d is (%d,%d) want (%d,%d)", h, step, i, el.id, el.pos, w.id, w.pos) {
			return false
		}
		if !testing.expectf(t, el.pos <= n && n - el.pos >= 3 && text[el.pos:el.pos + 3] == PLACEHOLDER, "history %d step %d: no placeholder under element %d", h, step, el.id) {
			return false
		}
		_, is_vid := el.media.(Video)
		view, found := playback(s, el.id)
		if !testing.expectf(t, is_vid == w.video && found == w.video, "history %d step %d: element %d video=%v playback=%v want %v", h, step, el.id, is_vid, found, w.video) {
			return false
		}
		if is_vid {
			videos += 1
			if !testing.expectf(t, view.duration_ms == m.dur[el.id], "history %d step %d: element %d lost its playback", h, step, el.id) {
				return false
			}
		}
	}
	if !testing.expectf(t, len(s.playbacks) == videos, "history %d step %d: %d playbacks for %d videos", h, step, len(s.playbacks), videos) {
		return false
	}
	if !testing.expectf(t, next_id(s) == m.next, "history %d step %d: next id %d want %d", h, step, next_id(s), m.next) {
		return false
	}
	if !testing.expect(t, fixed_prefix(s) <= uint(len(got))) {
		return false
	}
	lines := uint(1)
	for i in 0 ..< len(text) {
		if text[i] == '\n' {
			lines += 1
		}
	}
	return testing.expectf(t, document.document_line_count(d) == lines, "history %d step %d: %d lines want %d", h, step, document.document_line_count(d), lines)
}

ind_history :: proc(t: ^testing.T, h, steps: int, inserts: []string) -> bool {
	rng := Ind_Rng{0x9E3779B97F4A7C15 ~ (u64(h + 1) * 0xD1B54A32D192ED03)}
	if rng.state == 0 {
		rng.state = 1
	}
	init_text := "aé日\n"
	s: Rich_Store
	store_init(&s)
	defer store_destroy(&s)
	d: document.Document
	if !testing.expect_value(t, document.document_init(&d, init_text), document.Error.None) {
		return false
	}
	defer document.document_destroy(&d)
	m: Ind_Model
	m.next = 1
	defer {
		delete(m.text)
		delete(m.spans)
		delete(m.els)
	}
	append(&m.text, ..transmute([]u8)init_text)

	for step in 0 ..< steps {
		n := uint(len(m.text))
		switch ind_below(&rng, 8) {
		case 0, 1:
			pos := ind_below(&rng, n + 4)
			at := min(pos, n)
			for at > 0 && at < n && (m.text[at] & 0xC0) == 0x80 {
				at -= 1
			}
			media, is_vid := ind_media(&rng)
			display := Element_Display.Block if ind_below(&rng, 2) == 0 else .Inline
			id, err := insert_element(&s, &d, pos, display, media, M1)
			if !testing.expectf(t, err == .None && id == m.next, "history %d step %d: insert gave id %d err %v want id %d", h, step, id, err, m.next) {
				return false
			}
			ind_edit(&m, at, at, PLACEHOLDER)
			append(&m.els, Ind_El{id, at, is_vid})
			m.dur[id] = 1000 + id
			m.next += 1
			if is_vid {
				loaded(playback_mut(&s, id), 1000 + id, 1000)
			}
		case 2, 3, 4:
			f := ind_below(&rng, n + 3)
			to := ind_below(&rng, n + 3)
			if len(m.els) > 0 && ind_below(&rng, 3) == 0 {
				el := m.els[ind_below(&rng, uint(len(m.els)))]
				f = el.pos
				to = el.pos + 3 * ind_below(&rng, 3)
			} else if ind_below(&rng, 4) != 0 && f > to {
				f, to = to, f
			}
			ins := inserts[ind_below(&rng, uint(len(inserts)))]
			valid := f <= to && to <= n && ind_boundary(m.text[:], f) && ind_boundary(m.text[:], to)
			applied, err := apply_edit(&s, &d, document.Edit{f, to, ins})
			if !testing.expectf(t, err == .None && applied == valid, "history %d step %d: edit [%d,%d) %q applied=%v err=%v want applied=%v", h, step, f, to, ins, applied, err, valid) {
				return false
			}
			if valid {
				ind_edit(&m, f, to, ins)
			}
		case 5, 6:
			from := ind_below(&rng, n + 2)
			to := ind_below(&rng, n + 3)
			incl := ind_below(&rng, 2) == 0
			size := f32(ind_below(&rng, 600))
			added, err := add_span(&s, Rich_Span{from = from, to = to, inclusive = incl, font_size = some(size)}, n)
			valid := from < to && to <= n
			if !testing.expectf(t, err == .None && added == valid, "history %d step %d: add_span [%d,%d) of %d added=%v err=%v", h, step, from, to, n, added, err) {
				return false
			}
			if valid {
				append(&m.spans, Ind_Span{from, to, incl})
				got := spans(&s)
				if !testing.expect_value(t, got[len(got) - 1].font_size.value, min(max(size, 1), 400)) {
					return false
				}
			}
		case 7:
			buf: Text_Buffer
			if !testing.expect_value(t, buffer_init(&buf, document.document_text(&d)), Error.None) {
				return false
			}
			defer buffer_destroy(&buf)
			media, is_vid := ind_media(&rng)
			id, err := append_element(&s, &buf, .Block, media, M1)
			if !testing.expectf(t, err == .None && id == m.next, "history %d step %d: append gave id %d err %v", h, step, id, err) {
				return false
			}
			next_doc: document.Document
			if !testing.expect_value(t, document.document_init(&next_doc, buffer_text(&buf)), document.Error.None) {
				return false
			}
			document.document_destroy(&d)
			d = next_doc
			for &sp in m.spans {
				if sp.inclusive && sp.to == n {
					sp.to = n + 3
				}
			}
			placeholder := PLACEHOLDER
			append(&m.text, ..transmute([]u8)placeholder)
			append(&m.els, Ind_El{id, n, is_vid})
			m.dur[id] = 1000 + id
			m.next += 1
			if is_vid {
				loaded(playback_mut(&s, id), 1000 + id, 1000)
			}
		}
		if !ind_check(t, &s, &d, &m, h, step) {
			return false
		}
	}
	return true
}

// 100 histories of 40 operations each against the reference model: insert,
// valid and rejected edits (including edits aligned to anchors and identical-
// byte replacement), add_span and buffer-based append.
@(test)
test_independent_random_history_differential :: proc(t: ^testing.T) {
	inserts := [?]string{"", "a", "日", PLACEHOLDER, "xy\n", "é"}
	for h in 0 ..< 100 {
		if !ind_history(t, h, 40, inserts[:]) {
			return
		}
	}
}

// ---------------------------------------------------------------------------
// Playback arithmetic against an oracle that uses a different formulation

@(test)
test_independent_playback_arithmetic_oracle :: proc(t: ^testing.T) {
	rng := Ind_Rng{0x2545F4914F6CDD1D}
	for _ in 0 ..< 5000 {
		duration := ind_next(&rng) % 4_000_000_000
		rate := u32(ind_next(&rng) % 2_000_000)
		slot := ind_next(&rng) % 4_000_000_000
		ms := ind_next(&rng) % 4_000_000_000
		p: Media_Playback
		playback_init(&p)
		defer playback_destroy(&p)
		loaded(&p, duration, rate)
		prod := duration * u64(rate)
		slots := prod / 1000
		if prod % 1000 != 0 {
			slots += 1
		}
		want_last := u64(0)
		if slots > 0 {
			want_last = slots - 1
		}
		if prod > 0 {
			testing.expect_value(t, want_last, (prod - 1) / 1000)
		}
		testing.expect_value(t, p.last_slot, want_last)
		testing.expect_value(t, p.state, Playback_State.Ready)
		testing.expect(t, !p.last_slot_exact)
		testing.expect_value(t, slot_for_ms(&p, ms), min(want_last, ms * u64(rate) / 1000))
		p.position_slot = slot
		want_pos := u64(0)
		if rate != 0 {
			want_pos = slot * 1000 / u64(rate)
		}
		testing.expect_value(t, position_ms(&p), want_pos)
		got := seek(&p, ms)
		testing.expect(t, got <= want_last && p.position_slot == got)
	}

	// Saturation and u128 intermediates.
	p: Media_Playback
	playback_init(&p)
	defer playback_destroy(&p)
	loaded(&p, max(u64), max(u32))
	testing.expect_value(t, p.last_slot, max(u64))
	loaded(&p, max(u64), 1000)
	testing.expect_value(t, p.last_slot, max(u64) - 1)
	loaded(&p, max(u64), 1)
	testing.expect_value(t, p.last_slot, u64(18446744073709551))
	loaded(&p, max(u64), 0)
	testing.expect_value(t, p.last_slot, u64(0))
	p.last_slot = max(u64)
	p.rate = max(u32)
	testing.expect_value(t, slot_for_ms(&p, max(u64)), max(u64))
	p.last_slot = 5
	testing.expect_value(t, slot_for_ms(&p, max(u64)), u64(5))
	p.position_slot = max(u64)
	p.rate = 1
	testing.expect_value(t, position_ms(&p), max(u64))
	p.rate = 1000
	testing.expect_value(t, position_ms(&p), max(u64))
	p.rate = 2000
	testing.expect_value(t, position_ms(&p), u64(9223372036854775807))
	p.rate = 0
	testing.expect_value(t, position_ms(&p), u64(0))
}

// ---------------------------------------------------------------------------
// Boundaries: extreme offsets and IDs

@(test)
test_independent_extreme_offsets :: proc(t: ^testing.T) {
	big := max(uint)
	_, _, err := map_element(Rich_Element{pos = big}, document.Edit{0, 0, "abc"})
	testing.expect_value(t, err, Error.Overflow)
	out, keep, err2 := map_element(Rich_Element{pos = big}, document.Edit{big, big, ""})
	testing.expect(t, keep && err2 == .None && out.pos == big)
	_, keep2, err3 := map_span(Rich_Span{from = big - 1, to = big}, document.Edit{0, big, ""})
	testing.expect(t, !keep2 && err3 == .None)
	_, _, err4 := map_span(Rich_Span{from = 0, to = 1}, document.Edit{2, 1, ""})
	testing.expect_value(t, err4, Error.Invalid_Edit)
	_, _, err5 := map_span(Rich_Span{from = 0, to = 1}, document.Edit{0, 0, "\xff"})
	testing.expect_value(t, err5, Error.Invalid_Utf8)
	// A span beyond EOF still maps numerically.
	sp, keep3, err6 := map_span(Rich_Span{from = 100, to = 200, inclusive = true}, document.Edit{0, 10, "ab"})
	testing.expect(t, keep3 && err6 == .None && sp.from == 92 && sp.to == 192)
}

@(test)
test_independent_id_limits :: proc(t: ^testing.T) {
	s: Rich_Store
	store_init(&s)
	defer store_destroy(&s)
	text := "￼x"
	items := []Rich_Element{anchor(max(u64) - 2, 0)}
	testing.expect_value(t, store_restore(&s, text, nil, nil, items), Error.None)
	testing.expect_value(t, next_id(&s), max(u64) - 1)
	d := new_doc(t, text)
	defer document.document_destroy(&d)

	id, err := insert_element(&s, &d, 4, .Inline, vid(), M1)
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, id, max(u64) - 1)
	testing.expect_value(t, next_id(&s), max(u64))
	_, found := playback(&s, max(u64) - 1)
	testing.expect(t, found)

	// Exhausted: nothing may change, in the document, buffer or store.
	before := document.document_text(&d)
	len_before := len(before)
	id, err = insert_element(&s, &d, 0, .Inline, Image{}, M1)
	testing.expect_value(t, err, Error.Id_Exhausted)
	testing.expect_value(t, id, 0)
	testing.expect_value(t, len(document.document_text(&d)), len_before)
	testing.expect_value(t, len(elements(&s)), 2)
	buf: Text_Buffer
	testing.expect_value(t, buffer_init(&buf, document.document_text(&d)), Error.None)
	defer buffer_destroy(&buf)
	id, err = append_element(&s, &buf, .Block, Image{}, M1)
	testing.expect_value(t, err, Error.Id_Exhausted)
	testing.expect_value(t, len(buffer_text(&buf)), len_before)
	testing.expect_value(t, len(elements(&s)), 2)

	// Restore rejects the unissuable ID and keeps the old store.
	bad := []Rich_Element{anchor(max(u64), 0)}
	testing.expect_value(t, store_restore(&s, text, nil, nil, bad), Error.Id_Exhausted)
	testing.expect_value(t, len(elements(&s)), 2)

	// Lookups and legacy controls accept the maximum ID.
	_, found = playback(&s, max(u64))
	testing.expect(t, !found)
	testing.expect(t, playback_mut(&s, max(u64)) == nil)
	testing.expect(t, !toggle_video_playback(&s, max(u64)))
	seek_video(&s, max(u64), 5)

	// Canvas IDs are opaque 64-bit values.
	canvas := []Rich_Element{anchor(1, 0, Canvas{max(u64), "t"})}
	testing.expect_value(t, store_restore(&s, text, nil, nil, canvas), Error.None)
	testing.expect_value(t, elements(&s)[0].media.(Canvas).canvas_id, max(u64))
	testing.expect_value(t, next_id(&s), 2)
}

// ---------------------------------------------------------------------------
// Integration: a document-paired editing session, snapshot and handoff

@(test)
test_integration_edit_session_snapshot_and_restore :: proc(t: ^testing.T) {
	s: Rich_Store
	store_init(&s)
	defer store_destroy(&s)
	d := new_doc(t, "Hello\nWorld\n")
	defer document.document_destroy(&d)
	added, err := add_span(&s, bold_span(0, 5, true), 12)
	testing.expect(t, added && err == .None)
	testing.expect_value(t, set_block(&s, 1, Block_Layout{align = .Right, indent = -5, heading_level = 9}), Error.None)
	testing.expect_value(t, block(&s, 1).heading_level, 6)
	testing.expect_value(t, block(&s, 1).indent, f32(0))
	testing.expect(t, block(&s, 0) == Block_Layout{})

	img, e1 := insert_element(&s, &d, 5, .Inline, Image{"a.png", "alt"}, M1)
	vidid, e2 := insert_element(&s, &d, 0, .Block, Video{src = "v.mp4", duration_ms = 100}, M1)
	testing.expect(t, e1 == .None && e2 == .None && img == 1 && vidid == 2)
	// The inclusive end followed the anchor inserted at it; the start moved past
	// the anchor inserted at zero.
	testing.expect_value(t, spans(&s)[0].from, 3)
	testing.expect_value(t, spans(&s)[0].to, 11)
	testing.expect_value(t, elements(&s)[0].pos, 8)
	testing.expect_value(t, elements(&s)[1].pos, 0)
	testing.expect_value(t, document.document_line_count(&d), 3)

	snap: Rich_Store
	testing.expect_value(t, store_clone(&snap, &s), Error.None)
	defer store_destroy(&snap)
	snap_doc: document.Document
	testing.expect_value(t, document.document_clone(&snap_doc, &d), document.Error.None)
	defer document.document_destroy(&snap_doc)
	pb := playback_mut(&snap, vidid)
	testing.expect(t, pb != nil)
	loaded(pb, 100, 10)
	play(pb)

	// Remove the video anchor from the live pair; the snapshot is unaffected.
	applied, aerr := apply_edit(&s, &d, document.Edit{0, 3, ""})
	testing.expect(t, applied && aerr == .None)
	testing.expect_value(t, len(elements(&s)), 1)
	_, found := playback(&s, vidid)
	testing.expect(t, !found)
	testing.expect_value(t, spans(&s)[0].from, 0)
	testing.expect_value(t, spans(&s)[0].to, 8)
	view, snap_found := playback(&snap, vidid)
	testing.expect(t, snap_found && view.state == .Playing)
	testing.expect_value(t, len(elements(&snap)), 2)
	snap_text := document.document_text(&snap_doc)
	testing.expect_value(t, snap_text[0:3], PLACEHOLDER)

	// A decoded handoff: restore from the borrowed views. Transient playback,
	// the prefix and the next ID are rebuilt, not copied.
	restored: Rich_Store
	store_init(&restored)
	defer store_destroy(&restored)
	testing.expect_value(t, store_restore(&restored, snap_text, spans(&snap), blocks(&snap), elements(&snap)), Error.None)
	testing.expect(t, slice.equal(spans(&restored), spans(&snap)))
	testing.expect(t, slice.equal(blocks(&restored), blocks(&snap)))
	testing.expect(t, slice.equal(elements(&restored), elements(&snap)))
	testing.expect_value(t, next_id(&restored), 3)
	testing.expect_value(t, fixed_prefix(&restored), 0)
	rview, rfound := playback(&restored, vidid)
	testing.expect(t, rfound && rview.state == .Unloaded && rview.duration_ms == 0)

	// The GUI edits a copy of the element list and hands it back.
	items := []Rich_Element{elements(&snap)[1], elements(&snap)[0]}
	testing.expect_value(t, replace_elements(&snap, snap_text, items), Error.None)
	testing.expect_value(t, elements(&snap)[0].id, vidid)
	testing.expect_value(t, next_id(&snap), 3)
	view, snap_found = playback(&snap, vidid)
	testing.expect(t, snap_found && view.state == .Playing && view.duration_ms == 100)
}

// ---------------------------------------------------------------------------
// More allocation injection (every ordinal until the first success)

@(test)
test_independent_inject_more_operations :: proc(t: ^testing.T) {
	inject(t, "insert canvas at start", proc(f: ^Fixture, a: runtime.Allocator) -> Error {
		_, err := insert_element(&f.s, &f.d, 0, .Block, Canvas{9, "title"}, M1)
		return err
	})
	inject(t, "insert custom past eof", proc(f: ^Fixture, a: runtime.Allocator) -> Error {
		_, err := insert_element(&f.s, &f.d, 1000, .Inline, Custom{"kind", "a longer payload string"}, M1)
		return err
	})
	inject(t, "append image", proc(f: ^Fixture, a: runtime.Allocator) -> Error {
		_, err := append_element(&f.s, &f.b, .Inline, Image{"src", "alt"}, M1)
		return err
	})
	inject(t, "delete all text", proc(f: ^Fixture, a: runtime.Allocator) -> Error {
		_, err := apply_edit(&f.s, &f.d, document.Edit{0, 11, ""})
		return err
	})
	inject(t, "grow text", proc(f: ^Fixture, a: runtime.Allocator) -> Error {
		// Offsets 2 and 3 are inside the first U+FFFC. Insert after it.
		applied, err := apply_edit(&f.s, &f.d, document.Edit{4, 4, "a line\nand another line\n"})
		assert(err != .None || applied)
		return err
	})
	inject(t, "restore subset", proc(f: ^Fixture, a: runtime.Allocator) -> Error {
		text := document.document_text(&f.d)
		return store_restore(&f.s, text, f.s.spans[:1], nil, f.s.elements[:1])
	})
}
