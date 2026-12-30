#+test
package emaki_protocol

import "core:testing"
import lasso "../lasso"
import rich "../rich"

// Matrix gaps closed in review round 2: identity exhaustion in every domain,
// scroll patches through the direct-vs-coded harness, media edge cases, live
// aliasing of media and lasso views, lasso crop identity and allocation-free
// rejection of malformed frames. Expectations are written by hand; the harness
// independently derives the changed groups and compares both paths.

@(test)
test_stream_and_canvas_exhaustion_report_id_exhausted :: proc(t: ^testing.T) {
	g: Fault
	alloc := begin_guard(&g)
	h: Harness
	harness_init(&h, t, "", alloc)
	h.direct.chat.next_id = max(u64)
	h.coded.chat.next_id = max(u64)
	// An empty draft is a legal miss even with an exhausted counter.
	r, err := step(&h, Submit{})
	testing.expect_value(t, err, Error.None)
	testing.expect_value(t, r.patch.groups, Groups{})
	testing.expect(t, !r.issued.present, "an empty submit issues nothing")
	// Starting and submitting a nonempty draft are refused with the identity class.
	_, err = step(&h, Start_Stream{})
	testing.expect_value(t, err, Error.Id_Exhausted)
	expect_ok(&h, Composer_Insert{"draft"})
	_, err = step(&h, Submit{})
	testing.expect_value(t, err, Error.Id_Exhausted)
	testing.expect_value(t, snapshot(&h.direct).composer, "draft") // draft kept
	testing.expect_value(t, snapshot(&h.direct).entry_count, uint(0))
	// Canvas counter.
	h.direct.canvas.store.next_id = max(u64)
	h.coded.canvas.store.next_id = max(u64)
	_, err = step(&h, Canvas_Add_Rect{0, 0, 1, 1})
	testing.expect_value(t, err, Error.Id_Exhausted)
	testing.expect_value(t, len(snapshot(&h.direct).shapes), 0)
	harness_destroy(&h)
	end_guard(t, &g)
	free_all(context.temp_allocator)
}

@(test)
test_stream_entry_cap_is_overflow_not_exhaustion :: proc(t: ^testing.T) {
	g: Fault
	alloc := begin_guard(&g)
	e: Engine
	testing.expect_value(t, engine_init(&e, "", alloc), Error.None)
	e.chat.max_entries = 2
	_, err := dispatch(&e, Start_Stream{})
	testing.expect_value(t, err, Error.None)
	_, err = dispatch(&e, Start_Stream{})
	testing.expect_value(t, err, Error.None)
	_, err = dispatch(&e, Start_Stream{})
	testing.expect_value(t, err, Error.Overflow) // a full table is not an exhausted identity
	testing.expect_value(t, snapshot(&e).entries_next_id, u64(2))
	engine_destroy(&e)
	end_guard(t, &g)
}

@(test)
test_scroll_patches_direct_and_coded :: proc(t: ^testing.T) {
	g: Fault
	alloc := begin_guard(&g)
	h: Harness
	text_b := make([dynamic]u8, context.temp_allocator)
	for _ in 0 ..< 40 {
		append(&text_b, "line\n")
	}
	harness_init(&h, t, string(text_b[:]), alloc) // 41 lines at 20 points minus 600 visible points
	r := expect_ok(&h, Scroll_To{100})
	testing.expect_value(t, r.patch.groups, Groups{.Scroll})
	testing.expect_value(t, snapshot(&h.direct).scroll, f32(100))
	r = expect_ok(&h, Scroll_To{100}) // repeat
	testing.expect_value(t, r.patch.groups, Groups{})
	r = expect_ok(&h, Scroll_To{max(i64)}) // clamped to the maximum
	testing.expect_value(t, r.patch.groups, Groups{.Scroll})
	testing.expect_value(t, snapshot(&h.direct).scroll, f32(220))
	r = expect_ok(&h, Scroll_To{100000}) // clamped repeat
	testing.expect_value(t, r.patch.groups, Groups{})
	r = expect_ok(&h, Scroll_To{min(i64)})
	testing.expect_value(t, r.patch.groups, Groups{.Scroll})
	testing.expect_value(t, snapshot(&h.direct).scroll, f32(0))
	r = expect_ok(&h, Scroll_To{-1})
	testing.expect_value(t, r.patch.groups, Groups{})

	// Shrink re-clamp: scroll at the bottom, then delete lines 30.. keeping the
	// caret visible. The new maximum is 31*20-600 = 20.
	expect_ok(&h, Scroll_To{200})
	expect_ok(&h, Set_Selection{150, 200})
	r = expect_ok(&h, Insert_Text{""})
	testing.expect(t, .Scroll in r.patch.groups, "shrink must report the re-clamp")
	testing.expect(t, .Document in r.patch.groups, "the edit changes the document")
	testing.expect_value(t, snapshot(&h.direct).scroll, f32(20))
	testing.expect_value(t, snapshot(&h.coded).scroll, f32(20))

	// A short document pins the scroll at zero; scrolling is then a miss.
	expect_ok(&h, Set_Selection{0, 1000})
	expect_ok(&h, Insert_Text{"x"})
	testing.expect_value(t, snapshot(&h.direct).scroll, f32(0))
	r = expect_ok(&h, Scroll_To{5000})
	testing.expect_value(t, r.patch.groups, Groups{})
	harness_destroy(&h)
	end_guard(t, &g)
	free_all(context.temp_allocator)
}

@(test)
test_media_edge_cases_and_field_inventory :: proc(t: ^testing.T) {
	g: Fault
	alloc := begin_guard(&g)
	h: Harness
	harness_init(&h, t, "", alloc)

	// Field inventory: Image alt, Video poster/playing, Custom kind/payload.
	expect_ok(&h, Insert_Element{0, rich.Image{"", "alt\n\x00|"}})
	expect_ok(&h, Insert_Element{0, rich.Video{src = "v", poster = {true, ""}, duration_ms = 10, playing = true, position_ms = 3}})
	expect_ok(&h, Insert_Element{0, rich.Video{src = "w", duration_ms = 10}})
	expect_ok(&h, Insert_Element{0, rich.Custom{"k|d", "p\r\n\x00"}})
	s := snapshot(&h.direct)
	testing.expect_value(t, len(s.elements), 4)
	by_id :: proc(s: Snapshot, id: u64) -> (el: rich.Rich_Element, ok: bool) {
		for e in s.elements {
			if e.id == id {
				return e, true
			}
		}
		return {}, false
	}
	if el, ok := by_id(s, 1); ok {
		img, is_img := el.media.(rich.Image)
		testing.expect(t, is_img, "id 1 is an image")
		testing.expect_value(t, img.src, "")
		testing.expect_value(t, img.alt, "alt\n\x00|")
	}
	if el, ok := by_id(s, 2); ok {
		v, is_v := el.media.(rich.Video)
		testing.expect(t, is_v, "id 2 is a video")
		testing.expect_value(t, v.poster.present, true)
		testing.expect_value(t, v.poster.value, "")
		testing.expect_value(t, v.playing, true)
		testing.expect_value(t, v.position_ms, u64(3))
		testing.expect_value(t, v.duration_ms, u64(10))
	}
	if el, ok := by_id(s, 3); ok {
		v, _ := el.media.(rich.Video)
		testing.expect_value(t, v.poster.present, false) // absent differs from Some("")
		testing.expect_value(t, v.playing, false)
	}
	if el, ok := by_id(s, 4); ok {
		c, is_c := el.media.(rich.Custom)
		testing.expect(t, is_c, "id 4 is custom")
		testing.expect_value(t, c.kind, "k|d")
		testing.expect_value(t, c.payload, "p\r\n\x00")
	}

	// Seek on an image or a custom element is a miss; so is a missing ID.
	for id in ([]u64{1, 4, 5, max(u64)}) {
		r := expect_ok(&h, Seek_Video{id, 5})
		testing.expect_value(t, r.patch.groups, Groups{})
	}
	// Seek never touches the document revision; playing is preserved.
	rev := snapshot(&h.direct).revision
	r := expect_ok(&h, Seek_Video{2, 7})
	testing.expect_value(t, r.patch.groups, Groups{.Rich})
	testing.expect_value(t, r.patch.revision, rev)
	if el, ok := by_id(snapshot(&h.direct), 2); ok {
		v, _ := el.media.(rich.Video)
		testing.expect_value(t, v.position_ms, u64(7))
		testing.expect_value(t, v.playing, true)
	}
	// Clamp to the duration; repeated clamped seek is a miss.
	r = expect_ok(&h, Seek_Video{2, 1 << 40})
	testing.expect_value(t, r.patch.groups, Groups{.Rich})
	r = expect_ok(&h, Seek_Video{2, max(u64)})
	testing.expect_value(t, r.patch.groups, Groups{})
	harness_destroy(&h)

	// Zero duration: every seek clamps to the current zero position.
	harness_init(&h, t, "", alloc)
	expect_ok(&h, Insert_Element{0, video("z", 0)})
	r = expect_ok(&h, Seek_Video{1, 5})
	testing.expect_value(t, r.patch.groups, Groups{})
	testing.expect_value(t, r.patch.revision, u64(1))
	harness_destroy(&h)

	// Maximum duration and position.
	harness_init(&h, t, "", alloc)
	expect_ok(&h, Insert_Element{0, video("m", max(u64))})
	r = expect_ok(&h, Seek_Video{1, max(u64)})
	testing.expect_value(t, r.patch.groups, Groups{.Rich})
	if el, ok := by_id(snapshot(&h.direct), 1); ok {
		v, _ := el.media.(rich.Video)
		testing.expect_value(t, v.position_ms, max(u64))
	}
	r = expect_ok(&h, Seek_Video{1, max(u64)})
	testing.expect_value(t, r.patch.groups, Groups{})
	harness_destroy(&h)

	// An oversized initial position is preserved on insert and clamped by seek.
	harness_init(&h, t, "", alloc)
	_, ierr := step(&h, Insert_Element{0, rich.Video{src = "o", duration_ms = 10, position_ms = 50}})
	testing.expect_value(t, ierr, Error.None)
	if el, ok := by_id(snapshot(&h.direct), 1); ok {
		v, _ := el.media.(rich.Video)
		testing.expect_value(t, v.position_ms, u64(50))
	}
	r = expect_ok(&h, Seek_Video{1, 50})
	testing.expect_value(t, r.patch.groups, Groups{.Rich})
	if el, ok := by_id(snapshot(&h.direct), 1); ok {
		v, _ := el.media.(rich.Video)
		testing.expect_value(t, v.position_ms, u64(10))
	}
	harness_destroy(&h)
	end_guard(t, &g)
	free_all(context.temp_allocator)
}

@(test)
test_live_media_and_lasso_aliasing :: proc(t: ^testing.T) {
	g: Fault
	alloc := begin_guard(&g)
	h: Harness
	harness_init(&h, t, "hello world", alloc)
	expect_ok(&h, Insert_Element{0, rich.Video{src = "source-url", poster = {true, "poster-url"}, duration_ms = 10}})
	// The new element borrows every string of a live element.
	live := snapshot(&h.direct).elements[0].media.(rich.Video)
	expect_ok(&h, Insert_Element{3, live})
	live = snapshot(&h.direct).elements[0].media.(rich.Video)
	r := expect_ok(&h, Insert_Element{0, rich.Image{live.src, live.poster.value}})
	testing.expect_value(t, r.issued, Issued{true, .Rich, 3})
	elems := snapshot(&h.direct).elements
	testing.expect_value(t, len(elems), 3)
	for el in elems {
		switch m in el.media {
		case rich.Video:
			testing.expect_value(t, m.src, "source-url")
		case rich.Image:
			testing.expect_value(t, m.src, "source-url")
			testing.expect_value(t, m.alt, "poster-url")
		case rich.Canvas, rich.Custom:
			testing.expect(t, false, "unexpected media kind")
		}
	}

	// Insert_Text borrowing the live lasso text.
	square := []lasso.Point{{0, 0}, {10, 0}, {10, 10}, {0, 10}}
	hit := Lasso_Target{lasso.Box{1, 1, 2, 2}, Text_Span{0, 0, 5}}
	expect_ok(&h, Lasso_Select{square, []Lasso_Target{hit}})
	text := snapshot(&h.direct).lasso.text
	testing.expect(t, len(text) > 0, "the lasso carries text")
	expect_ok(&h, Set_Selection{0, 0})
	r = expect_ok(&h, Insert_Text{snapshot(&h.direct).lasso.text})
	testing.expect(t, .Document in r.patch.groups, "the lasso text was inserted")
	// Replacing the lasso with a different result while borrowing the old text.
	other := Lasso_Target{lasso.Box{1, 1, 2, 2}, Text_Span{0, 0, 3}}
	expect_ok(&h, Lasso_Select{square, []Lasso_Target{other}})
	harness_destroy(&h)
	end_guard(t, &g)
	free_all(context.temp_allocator)
}

@(test)
test_lasso_same_text_different_crop :: proc(t: ^testing.T) {
	g: Fault
	alloc := begin_guard(&g)
	h: Harness
	harness_init(&h, t, "hello world", alloc)
	// The crop is the union of the hit boxes, so two different boxes over the
	// same text span give equal ranges and text with a different crop.
	square := []lasso.Point{{0, 0}, {40, 0}, {40, 40}, {0, 40}}
	small := square
	large := square
	hit := Lasso_Target{lasso.Box{1, 1, 2, 2}, Text_Span{0, 0, 5}}
	wide := Lasso_Target{lasso.Box{1, 1, 30, 30}, Text_Span{0, 0, 5}}
	r := expect_ok(&h, Lasso_Select{small, []Lasso_Target{hit}})
	testing.expect_value(t, r.patch.groups, Groups{.Lasso})
	first := snapshot(&h.direct).lasso
	first_text, first_crop := first.text, first.crop
	// Same ranges and text, different crop: observable change.
	r = expect_ok(&h, Lasso_Select{large, []Lasso_Target{wide}})
	testing.expect_value(t, r.patch.groups, Groups{.Lasso})
	second := snapshot(&h.direct).lasso
	testing.expect_value(t, second.text, first_text)
	testing.expect(t, second.crop != first_crop, "the crop must differ")
	// Equal repeat is a miss.
	r = expect_ok(&h, Lasso_Select{large, []Lasso_Target{wide}})
	testing.expect_value(t, r.patch.groups, Groups{})
	harness_destroy(&h)
	end_guard(t, &g)
	free_all(context.temp_allocator)
}

// A rejected frame is refused by the allocation-free scan: no allocator call.
@(test)
test_rejected_frames_allocate_nothing :: proc(t: ^testing.T) {
	g: Fault
	alloc := begin_guard(&g)
	checked := 0
	for f in fixtures() {
		for n in 0 ..< len(f.bytes) {
			d: Decoded
			fault_reset(&g, -1)
			err := decode(f.bytes[:n], &d, alloc)
			testing.expect(t, err != .None, "a strict prefix must be refused")
			testing.expect_value(t, g.calls, 0)
			decoded_destroy(&d)
			checked += 1
		}
		longer := make([]u8, len(f.bytes) + 1, context.temp_allocator)
		copy(longer, f.bytes)
		d: Decoded
		fault_reset(&g, -1)
		err := decode(longer, &d, alloc)
		testing.expect_value(t, err, Error.Malformed_Frame)
		testing.expect_value(t, g.calls, 0)
		decoded_destroy(&d)
	}
	testing.expect(t, checked > 100, "the fixture inventory must be large")
	end_guard(t, &g)
	free_all(context.temp_allocator)
}
