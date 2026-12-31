#+test
package rich

import "base:runtime"
import "core:slice"
import "core:testing"
import document "../document"

// ---------------------------------------------------------------------------
// Helpers

Fail_State :: struct {
	backing: runtime.Allocator,
	count:   int,
	fail_at: int, // 0 = never fail; else the allocation ordinal that fails
}

fail_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	runtime.Allocator_Error,
) {
	fs := (^Fail_State)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		fs.count += 1
		if fs.fail_at < 0 || fs.fail_at != 0 && fs.count == fs.fail_at {
			return nil, .Out_Of_Memory
		}
	}
	return fs.backing.procedure(fs.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

fail_allocator :: proc(fs: ^Fail_State) -> runtime.Allocator {
	return runtime.Allocator{fail_proc, fs}
}

arm :: proc(fs: ^Fail_State, ordinal: int) {
	fs.fail_at = fs.count + ordinal
}

disarm :: proc(fs: ^Fail_State) {
	fs.fail_at = 0
}

some :: proc(v: $T) -> Opt(T) {
	return Opt(T){true, v}
}

M1 :: Element_Metrics{10, 10, 5}

vid :: proc(duration: u64 = 100) -> Media_Kind {
	return Video{src = "v", duration_ms = duration}
}

anchor :: proc(id: u64, pos: uint, media: Media_Kind = Image{}) -> Rich_Element {
	return Rich_Element{id = id, pos = pos, media = media}
}

bold_span :: proc(from, to: uint, inclusive := false) -> Rich_Span {
	return Rich_Span{from = from, to = to, inclusive = inclusive, bold = some(true)}
}

new_doc :: proc(t: ^testing.T, text: string, a := context.allocator) -> (d: document.Document) {
	testing.expect_value(t, document.document_init(&d, text, a), document.Error.None)
	return
}

store_equal :: proc(a, b: ^Rich_Store) -> bool {
	if a.fixed_prefix != b.fixed_prefix || a.next_id != b.next_id {
		return false
	}
	if !slice.equal(a.spans[:], b.spans[:]) || !slice.equal(a.blocks[:], b.blocks[:]) || !slice.equal(a.elements[:], b.elements[:]) {
		return false
	}
	if len(a.playbacks) != len(b.playbacks) {
		return false
	}
	for entry, i in a.playbacks {
		other := b.playbacks[i]
		pa := entry.playback
		pb := other.playback
		if entry.id != other.id || playback_view(&pa) != playback_view(&pb) {
			return false
		}
	}
	return true
}

// A store and its paired document and buffer.
Fixture :: struct {
	s: Rich_Store,
	d: document.Document,
	b: Text_Buffer,
}

fixture_init :: proc(t: ^testing.T, f: ^Fixture, a: runtime.Allocator) {
	store_init(&f.s, a)
	f.d = new_doc(t, "ab\ncd", a)
	_, _ = add_span(&f.s, bold_span(0, 2, true), 5)
	_, _ = add_span(&f.s, bold_span(1, 4), 5)
	_ = set_block(&f.s, 1, Block_Layout{align = .Center, indent = 5})
	_, e1 := insert_element(&f.s, &f.d, 1, .Inline, Image{"i", "alt"}, M1)
	_, e2 := insert_element(&f.s, &f.d, 100, .Block, vid(), M1)
	testing.expect_value(t, e1, Error.None)
	testing.expect_value(t, e2, Error.None)
	pb := playback_mut(&f.s, 2)
	loaded(pb, 100, 10)
	_ = failed(pb, "boom")
	_ = begin_loading(pb) // Loading, resume = Unavailable("boom")
	testing.expect_value(t, buffer_init(&f.b, document.document_text(&f.d), a), Error.None)
}

fixture_destroy :: proc(f: ^Fixture) {
	store_destroy(&f.s)
	document.document_destroy(&f.d)
	buffer_destroy(&f.b)
}

// ---------------------------------------------------------------------------
// Baseline tests (Rust rich.rs and playback.rs)

@(test)
test_rich_elements_anchor_at_ufffc_and_map_through_edits :: proc(t: ^testing.T) {
	s: Rich_Store
	store_init(&s)
	defer store_destroy(&s)
	d := new_doc(t, "Hello world\n")
	defer document.document_destroy(&d)
	id, err := insert_element(&s, &d, 6, .Block, Image{"diagram.png", "Architecture"}, clamp_metrics(320, 200, 200))
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, id, 1)
	el := elements(&s)[0]
	testing.expect_value(t, el.pos, 6)
	testing.expect_value(t, document.document_text(&d)[el.pos:el.pos + 3], PLACEHOLDER)
	applied, aerr := apply_edit(&s, &d, document.Edit{0, 0, "Prefix: "})
	testing.expect(t, applied && aerr == .None)
	el = elements(&s)[0]
	testing.expect_value(t, el.pos, 14)
	testing.expect_value(t, document.document_text(&d)[el.pos:el.pos + 3], PLACEHOLDER)
	testing.expect_value(t, document.document_line_count(&d), 2)
}

@(test)
test_rich_video_playback_side_table_tracks_removal :: proc(t: ^testing.T) {
	s: Rich_Store
	store_init(&s)
	defer store_destroy(&s)
	d := new_doc(t, "")
	defer document.document_destroy(&d)
	id, err := insert_element(&s, &d, 0, .Inline, vid(), clamp_metrics(10, 10, 5))
	testing.expect_value(t, err, Error.None)
	view, found := playback(&s, id)
	testing.expect(t, found && view.state == .Unloaded)
	loaded(playback_mut(&s, id), 100, 10)
	testing.expect_value(t, map_through_edit(&s, document.Edit{0, 3, ""}), Error.None)
	_, found = playback(&s, id)
	testing.expect(t, !found)
	testing.expect(t, playback_mut(&s, id) == nil)
	testing.expect_value(t, len(s.playbacks), 0)
}

@(test)
test_rich_playback_transitions :: proc(t: ^testing.T) {
	p: Media_Playback
	playback_init(&p)
	defer playback_destroy(&p)
	loaded(&p, 1000, 10)
	testing.expect_value(t, p.last_slot, 9)
	testing.expect_value(t, seek(&p, 1000), 9)
	testing.expect_value(t, seek(&p, 550), 5)
	loaded(&p, 1001, 10)
	testing.expect_value(t, p.last_slot, 10)
	testing.expect(t, !p.last_slot_exact)
	loaded(&p, 1000, 3)
	play(&p)
	testing.expect_value(t, presented(&p, 1), Error.None)
	pause(&p)
	play(&p)
	testing.expect_value(t, position_ms(&p), 333)
	testing.expect_value(t, p.position_slot, 1)
	testing.expect_value(t, begin_loading(&p), Error.None)
	testing.expect(t, !controls_enabled(&p))
	testing.expect_value(t, presented(&p, 1), Error.None)
	testing.expect_value(t, p.state, Playback_State.Playing)
	testing.expect_value(t, stream_ended(&p, some(u64(9))), Error.None)
	testing.expect_value(t, p.state, Playback_State.Ended)
	testing.expect_value(t, p.position_slot, 9)
	testing.expect_value(t, p.last_slot, 9)
	testing.expect(t, p.last_slot_exact)
	play(&p)
	testing.expect_value(t, p.position_slot, 0)
	testing.expect_value(t, p.state, Playback_State.Playing)
	testing.expect_value(t, stream_ended(&p, {}), Error.None)
	testing.expect_value(t, p.state, Playback_State.Unavailable)
	testing.expect_value(t, p.reason, "no video frames")
	testing.expect(t, !controls_enabled(&p))
}

@(test)
test_append_matches_general_insertion_at_utf8_end :: proc(t: ^testing.T) {
	buf: Text_Buffer
	testing.expect_value(t, buffer_init(&buf, "日本語"), Error.None)
	defer buffer_destroy(&buf)
	fast: Rich_Store
	store_init(&fast)
	defer store_destroy(&fast)
	for sp in ([4]Rich_Span{bold_span(0, 9, true), bold_span(0, 3, true), bold_span(0, 9), bold_span(0, 9, true)}) {
		added, err := add_span(&fast, sp, 9)
		testing.expect(t, added && err == .None)
	}
	d := new_doc(t, "日本語")
	defer document.document_destroy(&d)
	ref: Rich_Store
	testing.expect_value(t, store_clone(&ref, &fast), Error.None)
	defer store_destroy(&ref)
	for i in 0 ..< 5 {
		at := document.document_len(&d)
		media: Media_Kind
		if i == 0 {
			media = Video{src = "clip", duration_ms = 10}
		} else {
			titles := [5]string{"0", "1", "2", "3", "4"}; media = Custom{"page", titles[i]}
		}
		m := clamp_metrics(64, 48, 48)
		id1, e1 := append_element(&fast, &buf, .Block, media, m)
		id2, e2 := insert_element(&ref, &d, at, .Block, media, m)
		testing.expect(t, e1 == .None && e2 == .None && id1 == id2)
		testing.expect_value(t, buffer_text(&buf), document.document_text(&d))
		testing.expect(t, slice.equal(spans(&fast), spans(&ref)))
		testing.expect(t, slice.equal(elements(&fast), elements(&ref)))
		va, fa := playback(&fast, 1)
		vb, fb := playback(&ref, 1)
		testing.expect(t, fa == fb && va == vb)
		if i == 1 {
			testing.expect_value(t, buffer_append(&buf, "a"), Error.None)
			n := document.document_len(&d)
			ok, derr := document.document_apply_edit(&d, document.Edit{n, n, "a"})
			testing.expect(t, ok && derr == .None)
		}
		if i == 2 {
			testing.expect_value(t, fixed_prefix(&fast), uint(len(spans(&fast))))
			edit := document.Edit{3, document.document_len(&d), ""}
			ok, derr := document.document_apply_edit(&d, edit)
			testing.expect(t, ok && derr == .None)
			buffer_destroy(&buf)
			testing.expect_value(t, buffer_init(&buf, document.document_text(&d)), Error.None)
			testing.expect_value(t, map_through_edit(&ref, edit), Error.None)
			testing.expect_value(t, map_through_edit(&fast, edit), Error.None)
			testing.expect_value(t, fixed_prefix(&fast), 0)
		}
	}
}

@(test)
test_append_leaves_prior_payload_allocations_and_closed_spans_in_place :: proc(t: ^testing.T) {
	s: Rich_Store
	store_init(&s)
	defer store_destroy(&s)
	buf: Text_Buffer
	testing.expect_value(t, buffer_init(&buf, "a"), Error.None)
	defer buffer_destroy(&buf)
	payload := make([]u8, 16 * 1024)
	defer delete(payload)
	for &b in payload {
		b = 'x'
	}
	addrs: [256][^]u8
	for i in 0 ..< 256 {
		n := uint(len(buffer_text(&buf)))
		_, err := add_span(&s, bold_span(0, n), n)
		testing.expect_value(t, err, Error.None)
		_, err = append_element(&s, &buf, .Block, Custom{"page", string(payload)}, clamp_metrics(1, 1, 1))
		testing.expect_value(t, err, Error.None)
		c := elements(&s)[i].media.(Custom)
		addrs[i] = raw_data(c.payload)
		testing.expect(t, addrs[i] != raw_data(payload))
		testing.expect_value(t, fixed_prefix(&s), uint(len(spans(&s))))
	}
	for el, i in elements(&s) {
		testing.expect(t, raw_data(el.media.(Custom).payload) == addrs[i])
	}
}

// ---------------------------------------------------------------------------
// Mapping

@(test)
test_local_mapping_equals_document_mapping :: proc(t: ^testing.T) {
	inserts := [?]string{"", "a", "ab", "abc"}
	for f in uint(0) ..< 5 {
		for to in f ..< 5 {
			for ins in inserts {
				e := document.Edit{f, to, ins}
				for pos in ([?]uint{0, 1, 2, 3, 4, 5, 6, 9, max(uint) - 2, max(uint) - 1, max(uint)}) {
					for assoc in ([2]document.Assoc{.Before, .After}) {
						want, wok := document.edit_map_pos(e, assoc, pos)
						got, gok := map_pos_k(map_spec_of(e), assoc, pos)
						testing.expect(t, want == got && wok == gok)
					}
				}
			}
		}
	}
}

@(test)
test_map_span_and_element :: proc(t: ^testing.T) {
	// Insertion tie at the end: inclusive grows, exclusive does not.
	ins := document.Edit{4, 4, "xy"}
	out, keep, err := map_span(bold_span(1, 4, true), ins)
	testing.expect(t, keep && err == .None && out.from == 1 && out.to == 6)
	out, keep, err = map_span(bold_span(1, 4), ins)
	testing.expect(t, keep && err == .None && out.to == 4)
	// Insertion at the start moves the start right.
	out, keep, _ = map_span(bold_span(4, 8), ins)
	testing.expect(t, keep && out.from == 6 && out.to == 10)
	// Deleting the whole span collapses it, and empty standalone input is dropped.
	_, keep, err = map_span(bold_span(2, 4), document.Edit{1, 5, ""})
	testing.expect(t, !keep && err == .None)
	_, keep, _ = map_span(Rich_Span{from = 3, to = 3}, document.Edit{9, 9, ""})
	testing.expect(t, !keep)
	// Errors.
	_, _, err = map_span(bold_span(0, 1), document.Edit{5, 2, ""})
	testing.expect_value(t, err, Error.Invalid_Edit)
	_, _, err = map_span(bold_span(0, 1), document.Edit{0, 0, "\xff"})
	testing.expect_value(t, err, Error.Invalid_Utf8)
	_, _, err = map_span(bold_span(0, 1), document.Edit{0, 0, "ab"})
	testing.expect_value(t, err, Error.None)
	_, _, err = map_span(bold_span(0, max(uint)), document.Edit{0, 0, "a"})
	testing.expect_value(t, err, Error.Overflow)
	// Elements: dropped iff from <= pos < to; the end bound maps After.
	el := Rich_Element{id = 7, pos = 3, media = Image{"s", "a"}}
	_, kept, _ := map_element(el, document.Edit{3, 6, ""})
	testing.expect(t, !kept)
	_, kept, _ = map_element(el, document.Edit{0, 3, ""})
	testing.expect(t, kept)
	moved, kept2, _ := map_element(el, document.Edit{3, 3, "abc"})
	testing.expect(t, kept2 && moved.pos == 6 && moved.id == 7 && moved.media.(Image).src == "s")
	_, _, err = map_element(Rich_Element{pos = max(uint), media = Image{}}, document.Edit{0, 0, "a"})
	testing.expect_value(t, err, Error.Overflow)
}

@(test)
test_replacing_anchor_with_identical_bytes_removes_it_and_ties_move :: proc(t: ^testing.T) {
	s: Rich_Store
	store_init(&s)
	defer store_destroy(&s)
	d := new_doc(t, "ab")
	defer document.document_destroy(&d)
	_, _ = insert_element(&s, &d, 1, .Inline, Image{"i", ""}, M1) // a [i] b
	id2, err := insert_element(&s, &d, 1, .Inline, Canvas{9, "c"}, M1) // tie: first anchor moves
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, id2, 2)
	els := elements(&s)
	testing.expect(t, els[0].pos == 4 && els[1].pos == 1)
	// Replace anchor 2 by identical bytes: removed, neighbours keep distinct anchors.
	applied, aerr := apply_edit(&s, &d, document.Edit{1, 4, PLACEHOLDER})
	testing.expect(t, applied && aerr == .None)
	testing.expect_value(t, len(elements(&s)), 1)
	testing.expect_value(t, elements(&s)[0].id, 1)
	testing.expect_value(t, elements(&s)[0].pos, 4)
	testing.expect_value(t, document.document_text(&d), "a￼￼b")
}

@(test)
test_apply_edit_rejections_and_literal_placeholder :: proc(t: ^testing.T) {
	s: Rich_Store
	store_init(&s)
	defer store_destroy(&s)
	d := new_doc(t, "日a￼\r\nb")
	defer document.document_destroy(&d)
	_, _ = add_span(&s, bold_span(1, 2), 5) // interior bytes accepted
	before := document.document_text(&d)
	for e in ([?]document.Edit{{2, 1, ""}, {0, 99, ""}, {1, 2, "x"}, {0, 1, "x"}}) {
		applied, err := apply_edit(&s, &d, e)
		testing.expect(t, !applied && err == .None)
	}
	applied, err := apply_edit(&s, &d, document.Edit{0, 0, "\xc3"})
	testing.expect(t, !applied && err == .Invalid_Utf8)
	testing.expect_value(t, document.document_text(&d), before)
	testing.expect_value(t, len(spans(&s)), 1)
	// A valid empty edit succeeds; the literal U+FFFC is ordinary text.
	applied, err = apply_edit(&s, &d, document.Edit{3, 3, ""})
	testing.expect(t, applied && err == .None)
	testing.expect_value(t, len(elements(&s)), 0)
	// Past EOF insert clamps to a boundary (continuation byte floors).
	id, ierr := insert_element(&s, &d, 2, .Inline, Image{"", ""}, M1)
	testing.expect_value(t, ierr, Error.None)
	testing.expect_value(t, elements(&s)[0].pos, 0)
	testing.expect_value(t, id, 1)
	_, ierr = insert_element(&s, &d, 1000, .Inline, Image{"", ""}, M1)
	testing.expect_value(t, ierr, Error.None)
	testing.expect_value(t, elements(&s)[1].pos, document.document_len(&d) - 3)
}

// ---------------------------------------------------------------------------
// Styles, blocks, clamps

@(test)
test_clamps :: proc(t: ^testing.T) {
	one := f32(1)
	zero := f32(0)
	inf := one / zero
	nan := inf - inf
	m := clamp_metrics(-5, 20000, 30000)
	testing.expect(t, m.width == 1 && m.height == 10000 && m.ascent == 10000)
	m = clamp_metrics(5000, 0.5, -1)
	testing.expect(t, m.width == 4000 && m.height == 1 && m.ascent == 0)
	m = clamp_metrics(12.25, 7.5, 3.125)
	testing.expect(t, m.width == 12.25 && m.height == 7.5 && m.ascent == 3.125)
	m = clamp_metrics(inf, -inf, inf)
	testing.expect(t, m.width == 4000 && m.height == 1 && m.ascent == 1)
	m = clamp_metrics(nan, 5, 2)
	testing.expect(t, m.width != m.width && m.height == 5)
	m = clamp_metrics(5, nan, 2)
	testing.expect(t, m.height != m.height && m.ascent == 2)
	m = clamp_metrics(5, nan, -2)
	testing.expect(t, m.ascent == 0)
	testing.expect(t, clamp_font_size(0) == 1 && clamp_font_size(400) == 400 && clamp_font_size(401) == 400)
	neg_zero := -zero
	testing.expect(t, transmute(u32)clamp_font_size(neg_zero) == transmute(u32)f32(1))
	bl := clamp_block(Block_Layout{align = .Justify, indent = -1, space_before = 5000, space_after = 7, heading_level = 9, background = some(Rgba{1, 0, 0, 1})})
	testing.expect(t, bl.align == .Justify && bl.indent == 0 && bl.space_before == 4000 && bl.space_after == 7)
	testing.expect(t, bl.heading_level == 6 && bl.background == some(Rgba{1, 0, 0, 1}))
	testing.expect(t, transmute(u32)clamp_block(Block_Layout{indent = neg_zero}).indent == transmute(u32)neg_zero)
	// An explicit false overrides an inherited true; absence inherits.
	r := resolve_opt_bool(some(true), some(false))
	testing.expect(t, r.present && !r.value)
	r = resolve_opt_bool(some(true), {})
	testing.expect(t, r.present && r.value)
	r = resolve_opt_bool({}, {})
	testing.expect(t, !r.present)
}

@(test)
test_add_span_and_blocks :: proc(t: ^testing.T) {
	s: Rich_Store
	store_init(&s)
	defer store_destroy(&s)
	for sp in ([?]Rich_Span{{from = 2, to = 2}, {from = 3, to = 2}, {from = 0, to = 6}}) {
		added, err := add_span(&s, sp, 5)
		testing.expect(t, !added && err == .None)
	}
	big := Rich_Span{from = 0, to = 5, font_size = some(f32(900)), bold = Opt(bool){false, true}}
	added, _ := add_span(&s, big, 5)
	testing.expect(t, added)
	added, _ = add_span(&s, big, 5) // duplicates and overlaps are kept in order
	testing.expect(t, added && len(spans(&s)) == 2)
	testing.expect(t, spans(&s)[0].font_size.value == 400 && !spans(&s)[0].bold.present && !spans(&s)[0].bold.value)
	small := Rich_Span{from = 0, to = 1, font_size = some(f32(0.5))}
	_, _ = add_span(&s, small, 5)
	testing.expect_value(t, spans(&s)[2].font_size.value, 1)
	// Sparse, ordered, last write wins, explicit zero remains enumerable.
	for line in ([?]uint{9, 2, max(uint), 0, 2}) {
		testing.expect_value(t, set_block(&s, line, Block_Layout{indent = f32(line % 7)}), Error.None)
	}
	testing.expect_value(t, len(blocks(&s)), 4)
	prev := uint(0)
	for b, i in blocks(&s) {
		testing.expect(t, i == 0 || b.line > prev)
		prev = b.line
	}
	testing.expect_value(t, blocks(&s)[0].line, 0)
	testing.expect_value(t, blocks(&s)[3].line, max(uint))
	testing.expect_value(t, block(&s, 7), Block_Layout{})
	testing.expect_value(t, block(&s, 2).indent, 2)
	d := new_doc(t, "x\ny")
	defer document.document_destroy(&d)
	_, ierr := insert_element(&s, &d, 0, .Inline, Image{}, M1)
	testing.expect_value(t, ierr, Error.None)
	testing.expect_value(t, len(blocks(&s)), 4) // edits never shift or prune keys
}

// ---------------------------------------------------------------------------
// Videos, IDs and media

@(test)
test_ids_exhaustion_and_default_store :: proc(t: ^testing.T) {
	s: Rich_Store
	store_init_default(&s)
	defer store_destroy(&s)
	d := new_doc(t, "")
	defer document.document_destroy(&d)
	id, err := insert_element(&s, &d, 0, .Block, Image{}, M1)
	testing.expect(t, err == .None && id == 0 && next_id(&s) == 1)
	s.next_id = max(u64) - 1
	id, err = insert_element(&s, &d, 0, .Block, vid(), M1)
	testing.expect(t, err == .None && id == max(u64) - 1 && next_id(&s) == max(u64))
	text_before := document.document_text(&d)
	n := len(elements(&s))
	id, err = insert_element(&s, &d, 0, .Block, vid(), M1)
	testing.expect(t, err == .Id_Exhausted && id == 0)
	testing.expect_value(t, document.document_text(&d), text_before)
	testing.expect_value(t, len(elements(&s)), n)
	_, found := playback(&s, max(u64))
	testing.expect(t, !found)
	buf: Text_Buffer
	testing.expect_value(t, buffer_init(&buf, "x"), Error.None)
	defer buffer_destroy(&buf)
	_, err = append_element(&s, &buf, .Block, Image{}, M1)
	testing.expect_value(t, err, Error.Id_Exhausted)
	testing.expect_value(t, buffer_text(&buf), "x")
}

@(test)
test_video_variants_and_legacy_controls :: proc(t: ^testing.T) {
	s: Rich_Store
	store_init(&s)
	defer store_destroy(&s)
	d := new_doc(t, "")
	defer document.document_destroy(&d)
	v := Video{src = "v", poster = some(""), duration_ms = 10, playing = true, position_ms = 99}
	id, _ := insert_element(&s, &d, 0, .Inline, v, M1)
	got := elements(&s)[0].media.(Video)
	testing.expect(t, got.playing && got.position_ms == 99 && got.poster.present && got.poster.value == "")
	other, _ := insert_element(&s, &d, 0, .Inline, Video{src = "w"}, M1)
	testing.expect(t, elements(&s)[1].media.(Video).poster == Opt(string){})
	testing.expect(t, !toggle_video_playback(&s, id))
	testing.expect(t, toggle_video_playback(&s, id))
	seek_video(&s, id, 1000)
	testing.expect_value(t, elements(&s)[0].media.(Video).position_ms, 10)
	seek_video(&s, id, 4)
	testing.expect_value(t, elements(&s)[0].media.(Video).position_ms, 4)
	canvas, _ := insert_element(&s, &d, 0, .Block, Canvas{u64(max(u64)), "t"}, M1)
	testing.expect(t, !toggle_video_playback(&s, canvas) && !toggle_video_playback(&s, 12345))
	seek_video(&s, canvas, 5) // no-op on a non-video
	view, _ := playback(&s, id)
	testing.expect_value(t, view.state, Playback_State.Unloaded) // independent of the slot machine
	_, found := playback(&s, canvas)
	testing.expect(t, !found)
	testing.expect_value(t, len(s.playbacks), 2)
	testing.expect(t, s.playbacks[0].id < s.playbacks[1].id)
	_ = other
	// Invalid payloads are rejected before any mutation.
	text := document.document_text(&d)
	_, err := insert_element(&s, &d, 0, .Inline, Image{"\xff", ""}, M1)
	testing.expect_value(t, err, Error.Invalid_Utf8)
	_, err = insert_element(&s, &d, 0, .Inline, Video{src = "x", poster = some("\xc0")}, M1)
	testing.expect_value(t, err, Error.Invalid_Utf8)
	_, err = insert_element(&s, &d, 0, .Inline, nil, M1)
	testing.expect_value(t, err, Error.Invalid_Data)
	testing.expect_value(t, document.document_text(&d), text)
	_, err = insert_element(&s, &d, 0, .Inline, Custom{"a\x00b", "�"}, M1)
	testing.expect_value(t, err, Error.None)
}

// ---------------------------------------------------------------------------
// Clone, restore, replace

@(test)
test_clone_is_deep_and_independent :: proc(t: ^testing.T) {
	f: Fixture
	fixture_init(t, &f, context.allocator)
	defer fixture_destroy(&f)
	c: Rich_Store
	testing.expect_value(t, store_clone(&c, &f.s), Error.None)
	testing.expect(t, store_equal(&c, &f.s))
	testing.expect(t, raw_data(c.elements[0].media.(Image).src) != raw_data(f.s.elements[0].media.(Image).src))
	pbv, _ := playback(&c, 2)
	testing.expect_value(t, pbv.resume_reason, "boom")
	store_destroy(&f.s)
	testing.expect_value(t, pbv.resume_reason, "boom") // clone still valid after source is gone
	testing.expect_value(t, len(c.playbacks), 1)
	store_destroy(&c)
	testing.expect(t, !c.ready)
	store_destroy(&c) // safe on zero
	store_init(&f.s) // re-arm for the deferred destroy
}

@(test)
test_restore :: proc(t: ^testing.T) {
	s: Rich_Store
	store_init(&s)
	defer store_destroy(&s)
	text := "￼x￼￼"
	items := []Rich_Element {
		{id = 9, pos = 7, media = vid(), metrics = {0, 99999, -1}},
		{id = 3, pos = 0, media = Image{"s", "a"}},
		{id = 5, pos = 4, media = vid()},
	}
	rows := []Rich_Span{{from = 1, to = 4, font_size = some(f32(5000))}, {from = 0, to = 2}}
	layouts := []Block_Entry{{4, {indent = 9999}}, {1, {}}, {4, {indent = 1}}}
	testing.expect_value(t, store_restore(&s, text, rows, layouts, items), Error.None)
	testing.expect_value(t, next_id(&s), 10)
	testing.expect_value(t, fixed_prefix(&s), 0)
	testing.expect_value(t, spans(&s)[0].font_size.value, 5000) // raw
	testing.expect_value(t, elements(&s)[0].id, 9)
	testing.expect_value(t, elements(&s)[0].metrics.height, 99999)
	testing.expect_value(t, len(blocks(&s)), 2)
	testing.expect_value(t, block(&s, 4).indent, 1)
	testing.expect_value(t, s.playbacks[0].id, 5)
	testing.expect_value(t, s.playbacks[1].id, 9)
	// Empty restore resets to next ID 1.
	testing.expect_value(t, store_restore(&s, "", nil, nil, nil), Error.None)
	testing.expect(t, next_id(&s) == 1 && len(elements(&s)) == 0 && len(s.playbacks) == 0)
	// Rejections keep the previous store.
	good := []Rich_Element{{id = 1, pos = 0, media = Image{}}}
	testing.expect_value(t, store_restore(&s, "￼", nil, nil, good), Error.None)
	Bad :: struct {
		text:  string,
		rows:  []Rich_Span,
		items: []Rich_Element,
		err:   Error,
	}
	bad_cases := [?]Bad {
		{PLACEHOLDER + PLACEHOLDER, nil, []Rich_Element{anchor(1, 0), anchor(1, 3)}, .Invalid_Data},
		{PLACEHOLDER + PLACEHOLDER, nil, []Rich_Element{anchor(1, 0), anchor(2, 0)}, .Invalid_Data},
		{"ab", nil, []Rich_Element{anchor(1, 0)}, .Invalid_Data},
		{PLACEHOLDER, nil, []Rich_Element{anchor(1, 1)}, .Invalid_Data},
		{PLACEHOLDER, nil, []Rich_Element{anchor(1, 0, nil)}, .Invalid_Data},
		{PLACEHOLDER, nil, []Rich_Element{anchor(max(u64), 0)}, .Id_Exhausted},
		{PLACEHOLDER, nil, []Rich_Element{anchor(1, 0, Image{"\xff", ""})}, .Invalid_Utf8},
		{"\xff", nil, nil, .Invalid_Utf8},
		{"ab", []Rich_Span{{from = 1, to = 1}}, nil, .Invalid_Data},
		{"ab", []Rich_Span{{from = 0, to = 3}}, nil, .Invalid_Data},
	}
	for c in bad_cases {
		testing.expect_value(t, store_restore(&s, c.text, c.rows, nil, c.items), c.err)
		testing.expect(t, len(elements(&s)) == 1 && elements(&s)[0].id == 1 && next_id(&s) == 2)
	}
}

@(test)
test_replace_elements :: proc(t: ^testing.T) {
	s: Rich_Store
	store_init(&s)
	defer store_destroy(&s)
	d := new_doc(t, "")
	defer document.document_destroy(&d)
	a, _ := insert_element(&s, &d, 0, .Inline, vid(), M1) // id 1 at 0
	b, _ := insert_element(&s, &d, 3, .Inline, vid(), M1) // id 2 at 3
	c, _ := insert_element(&s, &d, 6, .Inline, Image{"i", ""}, M1) // id 3 at 6
	testing.expect(t, a == 1 && b == 2 && c == 3)
	loaded(playback_mut(&s, 2), 100, 10)
	text := document.document_text(&d)
	_ = failed(playback_mut(&s, 1), "why")
	// Reorder, video -> image, image -> video, new ID >= next ID.
	// Duplicate anchor position and duplicate ID are rejected without change.
	dup_pos := []Rich_Element{{id = 1, pos = 0, media = Image{}}, {id = 40, pos = 0, media = Image{}}}
	testing.expect_value(t, replace_elements(&s, text, dup_pos), Error.Invalid_Data)
	dup_id := []Rich_Element{{id = 1, pos = 0, media = Image{}}, {id = 1, pos = 3, media = Image{}}}
	testing.expect_value(t, replace_elements(&s, text, dup_id), Error.Invalid_Data)
	testing.expect(t, len(elements(&s)) == 3 && elements(&s)[0].id == 1 && len(s.playbacks) == 2)
	v1, _ := playback(&s, 1)
	testing.expect_value(t, v1.reason, "why")
	items := []Rich_Element {
		{id = 3, pos = 6, media = vid(), metrics = M1},
		{id = 2, pos = 3, media = vid(), metrics = {1, 2, 3}},
		{id = 1, pos = 0, media = Image{"now", "img"}, metrics = M1},
	}
	testing.expect_value(t, replace_elements(&s, text, items), Error.None)
	testing.expect_value(t, len(elements(&s)), 3)
	testing.expect_value(t, elements(&s)[0].id, 3)
	testing.expect_value(t, elements(&s)[2].media.(Image).src, "now")
	testing.expect_value(t, len(s.playbacks), 2)
	v2, _ := playback(&s, 2)
	testing.expect_value(t, v2.state, Playback_State.Ready) // preserved by ID
	v3, _ := playback(&s, 3)
	testing.expect_value(t, v3.state, Playback_State.Unloaded) // fresh on entry
	_, f1 := playback(&s, 1)
	testing.expect(t, !f1) // freed on exit
	testing.expect_value(t, next_id(&s), 4)
	// An unseen ID below next ID (here 0) is never reused.
	fresh := []Rich_Element{{id = 2, pos = 3, media = vid()}, {id = 3, pos = 6, media = vid()}, {id = 0, pos = 0, media = vid()}}
	testing.expect_value(t, replace_elements(&s, text, fresh), Error.Invalid_Data)
	testing.expect(t, len(elements(&s)) == 3 && next_id(&s) == 4 && len(s.playbacks) == 2)
	grown := []Rich_Element{{id = 50, pos = 0, media = vid()}}
	testing.expect_value(t, replace_elements(&s, text, grown), Error.None)
	testing.expect_value(t, next_id(&s), 51)
	testing.expect_value(t, len(s.playbacks), 1)
	testing.expect_value(t, replace_elements(&s, text, nil), Error.None)
	testing.expect(t, len(elements(&s)) == 0 && len(s.playbacks) == 0 && next_id(&s) == 51)
}

// ---------------------------------------------------------------------------
// Text buffer

@(test)
test_buffer :: proc(t: ^testing.T) {
	b: Text_Buffer
	testing.expect_value(t, buffer_init(&b, "\xff"), Error.Invalid_Utf8)
	testing.expect(t, !b.ready)
	testing.expect_value(t, buffer_init(&b, "é"), Error.None)
	defer buffer_destroy(&b)
	testing.expect_value(t, buffer_append(&b, "\xe3\x81"), Error.Invalid_Utf8)
	for _ in 0 ..< 6 {
		testing.expect_value(t, buffer_append(&b, buffer_text(&b)), Error.None) // self-borrow, forces growth
	}
	testing.expect_value(t, len(buffer_text(&b)), 2 * 64)
	testing.expect_value(t, buffer_append(&b, ""), Error.None)
	e: Text_Buffer
	testing.expect_value(t, buffer_init(&e, ""), Error.None)
	buffer_destroy(&e)
	buffer_destroy(&e) // zero
}

// ---------------------------------------------------------------------------
// Playback

@(test)
test_playback_arithmetic_and_lifecycle :: proc(t: ^testing.T) {
	p: Media_Playback
	playback_init(&p)
	defer playback_destroy(&p)
	testing.expect_value(t, playback_view(&p), Playback_View{})
	testing.expect(t, !controls_enabled(&p))
	// Zero duration and rate.
	loaded(&p, 0, 0)
	testing.expect(t, p.last_slot == 0 && p.state == .Ready && position_ms(&p) == 0)
	loaded(&p, 5, 0)
	testing.expect_value(t, p.last_slot, 0)
	loaded(&p, 1000, 1)
	testing.expect_value(t, p.last_slot, 0)
	// Saturation with arbitrary u64 and u32 operands.
	loaded(&p, max(u64), max(u32))
	testing.expect_value(t, p.last_slot, max(u64))
	testing.expect_value(t, slot_for_ms(&p, max(u64)), max(u64))
	loaded(&p, max(u64), 1)
	testing.expect_value(t, p.last_slot, max(u64) / 1000)
	testing.expect_value(t, presented(&p, max(u64)), Error.None)
	testing.expect_value(t, position_ms(&p), max(u64))
	loaded(&p, 1, 3)
	testing.expect_value(t, p.last_slot, 0)
	p.position_slot = max(u64) // stale position persists across reload
	p.rate = 1
	testing.expect_value(t, position_ms(&p), max(u64))
	p.rate = 3
	testing.expect_value(t, seek(&p, 1000), 0) // never exceeds last slot right after seek
	testing.expect(t, p.position_slot <= p.last_slot)
	// Disabled seek, loading, repeated loading after failure.
	testing.expect_value(t, failed(&p, "net"), Error.None)
	testing.expect(t, !controls_enabled(&p))
	testing.expect_value(t, seek(&p, 5), 0)
	testing.expect_value(t, begin_loading(&p), Error.None)
	testing.expect_value(t, p.reason, "")
	testing.expect(t, p.resume_state == .Unavailable && p.resume_reason == "net")
	testing.expect_value(t, begin_loading(&p), Error.None)
	testing.expect_value(t, p.resume_reason, "net")
	testing.expect_value(t, presented(&p, 7), Error.None)
	testing.expect(t, p.state == .Unavailable && p.reason == "net" && p.position_slot == 7)
	testing.expect(t, p.resume_state == .Unavailable && p.resume_reason == "net" && raw_data(p.resume_reason) != raw_data(p.reason))
	// Leaving Unavailable clears the reason; empty reason is legal.
	testing.expect_value(t, failed(&p, ""), Error.None)
	testing.expect(t, p.state == .Unavailable && p.reason == "")
	testing.expect_value(t, failed(&p, "\xff"), Error.Invalid_Utf8)
	testing.expect_value(t, failed(&p, p.reason), Error.None)
	loaded(&p, 100, 10)
	testing.expect(t, p.state == .Ready && p.reason == "" && p.resume_reason == "net")
	// Pause and play are no-ops outside their states; Ended seeks to Paused.
	pause(&p)
	testing.expect_value(t, p.state, Playback_State.Ready)
	testing.expect_value(t, stream_ended(&p, some(u64(0))), Error.None)
	testing.expect(t, p.state == .Ended && p.last_slot_exact && controls_enabled(&p))
	testing.expect_value(t, seek(&p, 20), 0)
	testing.expect_value(t, p.state, Playback_State.Paused)
	testing.expect_value(t, stream_ended(&p, {}), Error.None)
	play(&p)
	testing.expect(t, p.state == .Unavailable && p.last_slot_exact && p.reason == "no video frames")
	testing.expect_value(t, stream_ended(&p, some(u64(4))), Error.None)
	testing.expect(t, p.reason == "" && p.position_slot == 4 && p.last_slot == 4)
	// Rates and exact times.
	loaded(&p, 550, 10)
	testing.expect_value(t, seek(&p, 550), 5)
	loaded(&p, 1000, 3)
	testing.expect_value(t, presented(&p, 1), Error.None)
	testing.expect_value(t, position_ms(&p), 333)
	// Clone is deep.
	q: Media_Playback
	testing.expect_value(t, failed(&p, "x"), Error.None)
	testing.expect_value(t, playback_clone(&q, &p), Error.None)
	testing.expect(t, playback_view(&q) == playback_view(&p) && raw_data(q.reason) != raw_data(p.reason))
	playback_destroy(&q)
}

@(test)
test_playback_state_event_matrix :: proc(t: ^testing.T) {
	// Every starting tag against every event; outcomes from the transition table.
	for start in Playback_State {
		for ev in 0 ..< 9 {
			p: Media_Playback
			playback_init(&p)
			defer playback_destroy(&p)
			loaded(&p, 1000, 10)
			#partial switch start {
			case .Unloaded:
				playback_destroy(&p)
				playback_init(&p)
			case .Loading:
				_ = begin_loading(&p)
			case .Playing:
				play(&p)
			case .Paused:
				play(&p)
				pause(&p)
			case .Ended:
				_ = stream_ended(&p, some(u64(3)))
			case .Unavailable:
				_ = failed(&p, "r")
			}
			testing.expect_value(t, p.state, start)
			want := start
			switch ev {
			case 0:
				loaded(&p, 1000, 10)
				want = .Ready
			case 1:
				play(&p)
				if start == .Ready || start == .Paused || start == .Ended {
					want = .Playing
				}
			case 2:
				pause(&p)
				if start == .Playing {
					want = .Paused
				}
			case 3:
				_ = seek(&p, 100)
				if start == .Ended {
					want = .Paused
				}
			case 4:
				_ = begin_loading(&p)
				want = .Loading
			case 5:
				_ = presented(&p, 2)
				if start == .Loading {
					want = p.resume_state
				}
			case 6:
				_ = stream_ended(&p, some(u64(2)))
				want = .Ended
			case 7:
				_ = stream_ended(&p, {})
				want = .Unavailable
			case 8:
				_ = failed(&p, "e")
				want = .Unavailable
			}
			testing.expect_value(t, p.state, want)
			// A reason exists only with its tag.
			testing.expect(t, p.state == .Unavailable || p.reason == "")
			testing.expect(t, p.resume_state == .Unavailable || p.resume_reason == "")
			testing.expect(t, p.resume_state != .Loading)
			expected_controls := want == .Ready || want == .Playing || want == .Paused || want == .Ended
			testing.expect_value(t, controls_enabled(&p), expected_controls)
		}
	}
}

// ---------------------------------------------------------------------------
// Allocation-failure injection

Op :: proc(f: ^Fixture, a: runtime.Allocator) -> Error

Grow_Kind :: enum {
	Blocks,
	Elements, // fills elements and playbacks to capacity
}
Grow_Set :: bit_set[Grow_Kind]

// Fill the named backing arrays to capacity so the next insertion must stage
// a grown array. Fills use committed, successful operations.
grow_fill :: proc(t: ^testing.T, f: ^Fixture, grow: Grow_Set) -> bool {
	if .Blocks in grow {
		line: uint = 10
		for len(f.s.blocks) < cap(f.s.blocks) {
			if !testing.expect_value(t, set_block(&f.s, line, Block_Layout{indent = 1}), Error.None) {return false}
			line += 1
		}
	}
	if .Elements in grow {
		for len(f.s.playbacks) < cap(f.s.playbacks) {
			_, err := insert_element(&f.s, &f.d, 0, .Inline, vid(), M1)
			if !testing.expect_value(t, err, Error.None) {return false}
		}
		for len(f.s.elements) < cap(f.s.elements) {
			_, err := insert_element(&f.s, &f.d, 0, .Inline, Image{"i", "a"}, M1)
			if !testing.expect_value(t, err, Error.None) {return false}
		}
		buffer_destroy(&f.b)
		if !testing.expect_value(t, buffer_init(&f.b, document.document_text(&f.d), f.s.allocator), Error.None) {return false}
	}
	return true
}

inject :: proc(t: ^testing.T, name: string, op: Op, grow: Grow_Set = {}) {
	finished := false
	failures := 0
	for ordinal in 1 ..= 80 {
		fs := Fail_State {
			backing = context.allocator,
		}
		a := fail_allocator(&fs)
		f: Fixture
		fixture_init(t, &f, a)
		// Force the next add to grow, then snapshot before a single mutation.
		// Successful earlier calls are separate committed operations.
		if name == "add_span" {
			for len(f.s.spans) < cap(f.s.spans) {
				added, err := add_span(&f.s, bold_span(0, 1), 5)
				if !testing.expect(t, added && err == .None) {return}
			}
		}
		if grow != {} && !grow_fill(t, &f, grow) {
			fixture_destroy(&f)
			return
		}
		snap: Rich_Store
		testing.expect_value(t, store_clone(&snap, &f.s), Error.None)
		text_before := string(slice.clone(transmute([]u8)document.document_text(&f.d)))
		buf_before := string(slice.clone(transmute([]u8)buffer_text(&f.b)))
		lines := document.document_line_count(&f.d)
		els := raw_data(f.s.elements[:])
		buf_ptr := raw_data(buffer_text(&f.b))
		doc_ptr := raw_data(document.document_text(&f.d))
		src_ptr := raw_data(f.s.elements[0].media.(Image).src)
		arm(&fs, ordinal)
		err := op(&f, a)
		disarm(&fs)
		if err == .None {
			finished = true
		} else {
			failures += 1
			testing.expectf(t, err == .Out_Of_Memory, "%s ordinal %d: %v", name, ordinal, err)
			testing.expectf(t, store_equal(&f.s, &snap), "%s ordinal %d: store changed", name, ordinal)
			testing.expect(t, document.document_text(&f.d) == text_before && buffer_text(&f.b) == buf_before)
			testing.expect(t, document.document_line_count(&f.d) == lines)
			testing.expect(t, raw_data(f.s.elements[:]) == els && raw_data(buffer_text(&f.b)) == buf_ptr)
			testing.expect(t, raw_data(document.document_text(&f.d)) == doc_ptr && raw_data(f.s.elements[0].media.(Image).src) == src_ptr)
			testing.expectf(t, op(&f, a) == .None, "%s ordinal %d: retry", name, ordinal)
		}
		store_destroy(&snap)
		delete(text_before)
		delete(buf_before)
		fixture_destroy(&f)
		if finished {
			break
		}
	}
	testing.expectf(t, finished, "%s never succeeded", name)
	// A zero-allocation operation must not pass an injection test silently.
	testing.expectf(t, failures > 0, "%s: no allocation failure was injected", name)
}

@(test)
test_inject_insert_element :: proc(t: ^testing.T) {
	inject(t, "insert", proc(f: ^Fixture, a: runtime.Allocator) -> Error {
		_, err := insert_element(&f.s, &f.d, 1, .Inline, Video{src = "vv", poster = some("p")}, M1)
		return err
	})
	// Elements and playbacks both full: staged growth and grown-stage rollback.
	inject(t, "insert grown", proc(f: ^Fixture, a: runtime.Allocator) -> Error {
		_, err := insert_element(&f.s, &f.d, 1, .Inline, Video{src = "vv", poster = some("p")}, M1)
		return err
	}, {.Elements})
}

@(test)
test_inject_append_element :: proc(t: ^testing.T) {
	inject(t, "append", proc(f: ^Fixture, a: runtime.Allocator) -> Error {
		_, err := append_element(&f.s, &f.b, .Block, Custom{"k", "payload"}, M1)
		return err
	})
	inject(t, "append video", proc(f: ^Fixture, a: runtime.Allocator) -> Error {
		_, err := append_element(&f.s, &f.b, .Block, vid(), M1)
		return err
	})
	inject(t, "append video grown", proc(f: ^Fixture, a: runtime.Allocator) -> Error {
		_, err := append_element(&f.s, &f.b, .Block, vid(), M1)
		return err
	}, {.Elements})
	inject(t, "append image grown", proc(f: ^Fixture, a: runtime.Allocator) -> Error {
		_, err := append_element(&f.s, &f.b, .Inline, Image{"q", "r"}, M1)
		return err
	}, {.Elements})
}

// A shrinking splice fits the text and line tables and maps the store in place.
expect_shrink_without_allocating :: proc(t: ^testing.T, edit: document.Edit, expected: string, remaining: int) {
	fail := Fail_State{backing = context.allocator}
	f: Fixture
	fixture_init(t, &f, fail_allocator(&fail))
	defer fixture_destroy(&f)
	calls := fail.count
	fail.fail_at = -1
	applied, err := apply_edit(&f.s, &f.d, edit)
	disarm(&fail)
	testing.expect_value(t, err, Error.None)
	testing.expect(t, applied)
	testing.expect_value(t, fail.count, calls)
	testing.expect_value(t, document.document_text(&f.d), expected)
	testing.expect_value(t, len(elements(&f.s)), remaining)
	if remaining == 1 {
		testing.expect_value(t, elements(&f.s)[0].id, u64(2))
	}
}

@(test)
test_inject_apply_edit :: proc(t: ^testing.T) {
	expect_shrink_without_allocating(t, {0, 4, "xyz"}, "xyzb\ncd\uFFFC", 1)
}

@(test)
test_inject_small_mutations :: proc(t: ^testing.T) {
	inject(t, "add_span", proc(f: ^Fixture, a: runtime.Allocator) -> Error {
		_, err := add_span(&f.s, bold_span(0, 2), 5)
		return err
	})
	inject(t, "set_block", proc(f: ^Fixture, a: runtime.Allocator) -> Error {
		return set_block(&f.s, 0, Block_Layout{indent = 2})
	}, {.Blocks})
	inject(t, "buffer_append", proc(f: ^Fixture, a: runtime.Allocator) -> Error {
		return buffer_append(&f.b, buffer_text(&f.b))
	})
}

@(test)
test_inject_clone_restore_replace :: proc(t: ^testing.T) {
	inject(t, "clone", proc(f: ^Fixture, a: runtime.Allocator) -> Error {
		c: Rich_Store
		err := store_clone(&c, &f.s, a)
		if err == .None {
			store_destroy(&c)
		}
		return err
	})
	inject(t, "restore", proc(f: ^Fixture, a: runtime.Allocator) -> Error {
		text := document.document_text(&f.d)
		return store_restore(&f.s, text, f.s.spans[:], f.s.blocks[:], f.s.elements[:])
	})
	inject(t, "replace", proc(f: ^Fixture, a: runtime.Allocator) -> Error {
		text := document.document_text(&f.d)
		items := []Rich_Element{f.s.elements[1], f.s.elements[0]}
		return replace_elements(&f.s, text, items)
	})
}

@(test)
test_inject_playback_reasons :: proc(t: ^testing.T) {
	inject(t, "failed", proc(f: ^Fixture, a: runtime.Allocator) -> Error {
		return failed(playback_mut(&f.s, 2), "a longer failure reason")
	})
	inject(t, "stream_ended none", proc(f: ^Fixture, a: runtime.Allocator) -> Error {
		return stream_ended(playback_mut(&f.s, 2), {})
	})
	inject(t, "presented restore", proc(f: ^Fixture, a: runtime.Allocator) -> Error {
		p := playback_mut(&f.s, 2)
		if p.state == .Unavailable {
			_ = begin_loading(p)
		}
		return presented(p, 3)
	})
}
