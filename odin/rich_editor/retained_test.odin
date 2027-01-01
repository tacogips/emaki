#+build darwin
#+test
package rich_editor

// Search and lookup costs of retained selection and scroll events.

import "core:fmt"
import "core:slice"
import "core:strings"
import "core:unicode/utf8"
import "core:testing"
import rich "../rich"
import rc "../rich_commands"
import rl "../rich_layout"

// Probes of a binary search over n entries.
audit_probe_bound :: proc(n: int) -> int {
	bits := 0
	for left := n; left > 0; left >>= 1 {bits += 1}
	return bits
}

audit_alloc_report :: proc(label: string, s: ^Fail_State) {
	fmt.printf(
		"  %s alloc=%d/%dB nonzeroed=%d/%dB resize=%d/%dB resize-nonzeroed=%d/%dB\n",
		label,
		s.calls[.Alloc], s.bytes[.Alloc],
		s.calls[.Alloc_Non_Zeroed], s.bytes[.Alloc_Non_Zeroed],
		s.calls[.Resize], s.bytes[.Resize],
		s.calls[.Resize_Non_Zeroed], s.bytes[.Resize_Non_Zeroed],
	)
}

// Every row search of an event is logarithmic plus the rows that really touch
// the head or the viewport, and frame and line queries do not rescan the body.
@(test)
audit_retained_search_bounds :: proc(tt: ^testing.T) {
	names := [?]string{"select-all", "wheel", "right-after-select-all", "shift-left", "left"}
	for count in ([2]int{32, 2048}) {
		b := strings.builder_make()
		defer strings.builder_destroy(&b)
		for i in 0 ..< count {
			if i > 0 && !audit_write(tt, &b, "\n") {return}
			if !audit_write(tt, &b, "line") {return}
		}
		// lifetime: fs owns the allocator state until the fixture is destroyed.
		fs := Fail_State{backing = context.allocator}
		f: Fixture
		if !fixture_init(tt, &f, strings.to_string(b), allocator = fail_allocator(&fs)) {return}
		defer fixture_destroy(tt, &f)
		for action in ([?]int{1, 0, 2, 3, 4}) {
			// The collapse of the reversed selection is setup.
			if action == 4 {
				dispatch(&f.p, key("left"))
				if !testing.expect_value(tt, layout(&f.p), Error.None) {return}
			}
			f.p.work.audit = {}
			f.p.work.audit_passes = 0
			fs.calls, fs.bytes = {}, {}
			r: Result
			switch action {
			case 0: r = dispatch(&f.p, key("a", {.Command}))
			case 1: r = dispatch(&f.p, Event{kind = .Scroll, x = PANEL_X + 20, y = PANEL_Y + 20, dy = -2.5, precise = true})
			case 2: r = dispatch(&f.p, key("right"))
			case 3: r = dispatch(&f.p, key("left", {.Shift}))
			case 4: r = dispatch(&f.p, key("left"))
			}
			testing.expect(tt, r.handled)
			if !testing.expect_value(tt, layout(&f.p), Error.None) {return}
			a := f.p.work.audit
			passes := f.p.work.audit_passes
			v, current := view(&f.p)
			if !testing.expect(tt, current) {return}
			fmt.printf("search lines=%d action=%s passes=%d %v\n", count, names[action], passes, a)
			audit_alloc_report("event", &fs)
			bound := audit_probe_bound(len(v.rows))
			// Reveal searches once; no text here lets more than two rows touch the head.
			testing.expectf(tt, a.head_probes <= bound && a.head_rows <= 2, "%s %d: head search visited %d+%d", names[action], count, a.head_probes, a.head_rows)
			if action != 0 && action != 1 {testing.expectf(tt, a.head_probes > 0 && a.head_rows > 0, "%s %d: reveal did not search", names[action], count)}
			testing.expectf(tt, a.clip_probes <= passes * bound, "%s %d: clip probes %d", names[action], count, a.clip_probes)
			testing.expectf(tt, a.clip_end_probes <= passes * bound, "%s %d: clip end probes %d", names[action], count, a.clip_end_probes)
			testing.expectf(tt, a.clip_scanned <= 3 * passes, "%s %d: clip scanned %d rows", names[action], count, a.clip_scanned)
			testing.expectf(tt, a.paint_probes <= 2 * passes * bound, "%s %d: paint probes %d", names[action], count, a.paint_probes)
			// At most one hidden candidate on each side of the visible rows per pass.
			testing.expectf(tt, a.clip_candidates <= a.clip_visible + 2 * passes && a.clip_visible > 0, "%s %d: clipped %d candidates for %d visible", names[action], count, a.clip_candidates, a.clip_visible)

			// Frame and line lookups, measured apart from the event.
			// lifetime: frame_state owns the counter until the frame is destroyed.
			frame_state := Fail_State{backing = context.allocator}
			f.p.plan.audit_scanned = 0
			frame, present, ferr := plan_frame(&f.p, fail_allocator(&frame_state))
			testing.expect(tt, present && ferr == .None)
			last, found := line_text(&f.p, f.p.plan.revision, u64(count - 1))
			testing.expect(tt, found && last == "line")
			_, past := line_text(&f.p, f.p.plan.revision, u64(count))
			testing.expect(tt, !past)
			frame_calls := 0
			for calls in frame_state.calls {frame_calls += calls}
			fmt.printf("  lookup scanned=%d frame-allocations=%d\n", f.p.plan.audit_scanned, frame_calls)
			testing.expect_value(tt, f.p.plan.audit_scanned, 0)
			testing.expect_value(tt, frame_calls, 1)
			rl.frame_destroy(&frame)
		}
	}
}

// The linear rule head_row must keep: the first row containing the head, an
// empty row included, else the last row ending at it.
audit_linear_head_row :: proc(v: rl.View, head: uint) -> (int, bool) {
	fallback := -1
	for row, i in v.rows {
		b := row.visual.bytes
		if b.from <= head && (head < b.to || (b.from == b.to && head == b.from)) {return i, true}
		if head == b.to {fallback = i}
	}
	return fallback, fallback >= 0
}

// The visible rows and runs must equal an intersection of every row.
audit_linear_clipping :: proc(tt: ^testing.T, v: rl.View, loc := #caller_location) -> bool {
	next := 0
	for row, i in v.rows {
		rect := rl.intersect(rl.row_rect(v, i), v.inputs.viewport)
		if rl.is_empty(rect) {continue}
		if !testing.expect(tt, next < len(v.visible), "a visible row is missing", loc = loc) {return false}
		got := v.visible[next]
		next += 1
		same := got.line == row.visual.line && got.wrap_index == row.visual.wrap_index && got.bytes == row.visual.bytes && got.rect == rect
		run_next := 0
		for run, j in row.visual.runs {
			clipped := rl.intersect(rl.row_run_rect(v, i, j), v.inputs.viewport)
			if rl.is_empty(clipped) {continue}
			same = same && run_next < len(got.runs) && got.runs[run_next] == rl.Geom_Run{run.bytes, clipped, run.composing}
			run_next += 1
		}
		if !testing.expect(tt, same && run_next == len(got.runs), "a clipped row differs", loc = loc) {return false}
	}
	return testing.expect_value(tt, len(v.visible), next, loc = loc)
}

// Split tabs, shared wraps, adjacent markers, empty rows, a final line with and
// without LF and rows taller than the viewport, scrolled by fractions both ways.
@(test)
audit_retained_searches_match_linear_reference :: proc(tt: ^testing.T) {
	texts := [?]string{
		"",
		"no final newline",
		"a\n\nbb\n",
		"x\ty\tz\t\t\tw wrapped words that go on and on\n\n猫😀 שלום abc\nlast",
		"before after\nsecond paragraph wraps here\n",
	}
	for text, index in texts {
		for size in ([?][2]f64{{300, 100}, {40, 100}, {60, 9}}) {
			f: Fixture
			if !fixture_init(tt, &f, text) {return}
			defer fixture_destroy(tt, &f)
			testing.expect_value(tt, configure(&f.p, test_viewport(1, width = size.x, height = size.y), f.style).err, Error.None)
			if index == len(texts) - 1 {
				// Two adjacent boxes inside a line and one at the document end.
				for at in ([?]uint{6, 9, max(uint)}) {
					set_sel(&f, min(at, uint(len(panel_text(&f)))), min(at, uint(len(panel_text(&f)))))
					testing.expect(tt, dispatch(&f.p, Event{kind = .Insert_Element, media = rich.Image{"a", "b"}}).changed)
				}
			}
			set_sel(&f, 0, 0)
			if !testing.expect_value(tt, layout(&f.p), Error.None) {return}
			for scroll in ([?]f32{0, 0.1, 2.5, 33.3, 147.7, 100000, 147.6, 19.75, 0.5, 0}) {
				testing.expect_value(tt, scroll_to_offset(&f.p, scroll), Error.None)
				if !testing.expect_value(tt, layout(&f.p), Error.None) {return}
				v, current := view(&f.p)
				if !testing.expect(tt, current) {return}
				if !audit_linear_clipping(tt, v) {return}
				predicted := clamp(scroll, 0, max(0, v.total_height - f32(v.inputs.viewport.h)))
				audit_matches_cold(tt, &f, 0, 0, predicted, false)
			}
			if len(panel_text(&f)) > 0 {
				length := uint(len(panel_text(&f)))
				_, last := utf8.decode_last_rune_in_string(panel_text(&f))
				before := length - uint(last)
				_, previous := utf8.decode_last_rune_in_string(panel_text(&f)[:before])
				names := [?]string{"select-all", "right", "shift-left", "left", "left"}
				anchors := [?]uint{0, length, length, before, before - uint(previous)}
				heads := [?]uint{length, length, before, before, before - uint(previous)}
				offset: f32
				for name, step in names {
					if step == 0 {
						dispatch(&f.p, key("a", {.Command}))
					} else {
						dispatch(&f.p, key("right" if name == "right" else "left", {.Shift} if name == "shift-left" else {}))
					}
					if !testing.expect_value(tt, layout(&f.p), Error.None) {return}
					offset = audit_matches_cold(tt, &f, anchors[step], heads[step], offset, step > 0)
				}
			}
			v, current := view(&f.p)
			if !testing.expect(tt, current) {return}
			for row, i in v.rows[min(1, len(v.rows)):] {
				testing.expect(tt, v.rows[i].visual.bytes.from <= row.visual.bytes.from && v.rows[i].visual.bytes.to <= row.visual.bytes.to)
			}
			// Every byte offset, box edges included, and two misses past the end.
			for head in uint(0) ..= uint(len(v.text)) + 2 {
				audit: rl.Work_Audit
				got, found := head_row(v, head, &audit)
				want, wanted := audit_linear_head_row(v, head)
				testing.expectf(tt, got == want && found == wanted, "text %d width %v head %d: row %d,%v want %d,%v", index, size.x, head, got, found, want, wanted)
				testing.expect(tt, audit.head_probes <= audit_probe_bound(len(v.rows)) && audit.head_rows <= 4)
			}
		}
	}
}

// Every field of two published views.
audit_view_equal :: proc(tt: ^testing.T, got, want: rl.View, loc := #caller_location, faces_by_value := false) -> bool {
	if !testing.expect(tt, got.text == want.text && got.inputs == want.inputs, "text or inputs differ", loc = loc) {return false}
	same := rl.line_count(got) == rl.line_count(want) && got.total_height == want.total_height &&
		slice.equal(got.media, want.media) && slice.equal(got.raw_media, want.raw_media) && rl.background_count(got) == rl.background_count(want)
	for i in 0 ..< rl.line_count(got) {
		same = same && rl.line_height(got, i) == rl.line_height(want, i) && rl.line_top(got, i) == rl.line_top(want, i)
	}
	for i in 0 ..< rl.background_count(got) {same = same && rl.background(got, i) == rl.background(want, i)}
	if !faces_by_value {
		same = same && slice.equal(got.faces, want.faces) && slice.equal(got.details, want.details) &&
			slice.equal(got.face_ascents, want.face_ascents)
	}
	if !testing.expect(tt, same, "document geometry differs", loc = loc) {return false}
	if !testing.expect(tt, len(got.visible) == len(want.visible) && len(got.rows) == len(want.rows), "row counts differ", loc = loc) {return false}
	for a, i in got.visible {
		b := want.visible[i]
		if !testing.expect(tt, a.line == b.line && a.wrap_index == b.wrap_index && a.bytes == b.bytes && a.rect == b.rect && slice.equal(a.runs, b.runs), "visible row differs", loc = loc) {return false}
	}
	for a, i in got.rows {
		b := want.rows[i]
		same = a.segment == b.segment && a.display == b.display && rl.row_top(got, i) == rl.row_top(want, i) && a.height == b.height && rl.row_baseline(got, i) == rl.row_baseline(want, i) && a.origin_x == b.origin_x &&
			a.visual.line == b.visual.line && a.visual.wrap_index == b.visual.wrap_index && a.visual.bytes == b.visual.bytes && rl.row_rect(got, i) == rl.row_rect(want, i) &&
			len(a.visual.runs) == len(b.visual.runs) && rl.row_ime_rect(got, i) == rl.row_ime_rect(want, i) && slice.equal(a.ime.stops, b.ime.stops) && slice.equal(a.ime.glyphs, b.ime.glyphs) &&
			slice.equal(a.positions, b.positions) && rl.row_selection_count(got, i) == rl.row_selection_count(want, i) && len(a.marked_local) == len(b.marked_local) &&
			rl.row_caret(got, i) == rl.row_caret(want, i) && a.block == b.block && len(a.pieces) == len(b.pieces)
		if same {
			for run, j in a.visual.runs {
				other := b.visual.runs[j]
				same = same && run.bytes == other.bytes && run.composing == other.composing &&
					rl.row_run_rect(got, i, j) == rl.row_run_rect(want, i, j)
			}
			for j in 0 ..< rl.row_selection_count(got, i) {same = same && rl.row_selection_rect(got, i, j) == rl.row_selection_rect(want, i, j)}
			for j in 0 ..< len(a.marked_local) {same = same && rl.row_marked_rect(got, i, j) == rl.row_marked_rect(want, i, j)}
			for p, at in a.pieces {
				q := b.pieces[at]
				same = same && p.display == q.display && rl.piece_origin(got, i, at) == rl.piece_origin(want, i, at) && p.style == q.style && p.rtl == q.rtl && p.rise == q.rise
				if !same {break}
				same = audit_glyphs_equal(p.glyphs, q.glyphs, got, want, i, at, faces_by_value)
			}
		}
		if !testing.expectf(tt, same, "row %d differs", i, loc = loc) {return false}
	}
	return true
}

// An edited plan keeps the old face IDs, so compare the faces that each glyph uses.
audit_glyphs_equal :: proc(left, right: []rl.Glyph, got, want: rl.View, row, piece: int, faces_by_value: bool) -> bool {
	if len(left) != len(right) {return false}
	for a, i in left {
		b := right[i]
		if faces_by_value {
			if a.face >= uint(len(got.faces)) || b.face >= uint(len(want.faces)) ||
			   got.faces[a.face] != want.faces[b.face] || got.details[a.face] != want.details[b.face] ||
			   got.face_ascents[a.face] != want.face_ascents[b.face] {return false}
		} else if a.face != b.face {return false}
		if a.id != b.id || a.bytes != b.bytes || a.display != b.display || a.advance != b.advance ||
		   rl.glyph_origin(got, row, piece, i) != rl.glyph_origin(want, row, piece, i) {return false}
	}
	return true
}

// Compare the publication with cold builds in a separate workspace. The
// caller predicts the endpoints, the offset the event started from and whether
// it reveals the head; nothing is read from the panel's selection or scroll.
// Returns the predicted final offset.
audit_matches_cold :: proc(tt: ^testing.T, f: ^Fixture, anchor, head: uint, start: f32, reveal: bool, loc := #caller_location) -> f32 {
	w: rl.Workspace
	at_start, oracle: rl.Plan
	if !testing.expect_value(tt, rl.workspace_init(&w, context.allocator), rl.Error.None, loc = loc) {return start}
	defer rl.workspace_destroy(&w)
	defer rl.plan_destroy(&at_start)
	defer rl.plan_destroy(&oracle)
	options := build_options(&f.p)
	options.inputs.scroll_y = start
	data := rl.content(owner(&f.p))
	data.selection = {anchor = anchor, head = head}
	// Predict the reveal target in unsnapped coordinates before comparing the snapped frames.
	unsnapped := options
	unsnapped.inputs.pixel_scale = 0
	if !testing.expect_value(tt, rl.build(&at_start, &w, data, unsnapped), rl.Error.None, loc = loc) {return start}
	cold := rl.view(&at_start)
	area := options.inputs.viewport
	height := f32(area.h)
	offset := start
	if reveal {
		// Minimal travel to show the owning row; an oversized row is top aligned.
		if index, found := audit_linear_head_row(cold, head); found {
			row := cold.rows[index]
			top := rl.row_top(cold, index) - f32(area.y) + start
			bottom := top + row.height
			if row.height > height || top < start {
				offset = top
			} else if bottom > start + height {
				offset = bottom - height
			}
		}
	}
	offset = clamp(offset, 0, max(0, cold.total_height - height))
	options.inputs.scroll_y = offset
	if !testing.expect_value(tt, rl.build(&oracle, &w, data, options), rl.Error.None, loc = loc) {return offset}
	want := rl.view(&oracle)

	got, current := view(&f.p)
	got_anchor, got_head := endpoints(f)
	if !testing.expectf(tt, current && state(&f.p).scroll_y == offset && got_anchor == anchor && got_head == head, "scroll %v selection %d,%d want %v %d,%d", state(&f.p).scroll_y, got_anchor, got_head, offset, anchor, head, loc = loc) {return offset}
	if !audit_view_equal(tt, got, want, loc) {return offset}

	live := live_inputs(&f.p)
	viewport := want.inputs.viewport
	origin := rl.Point{3, 5}
	for row in -1 ..= 6 {
		for column in -1 ..= 5 {
			point := rl.Point{f32(viewport.x) + f32(column) * f32(viewport.w) / 4.5, f32(viewport.y) + f32(row) * f32(viewport.h) / 5.5}
			a, a_ok := rl.hit_test(&f.p.plan, live, point)
			b, b_ok := rl.hit_test(&oracle, want.inputs, point)
			i, i_ok := rl.character_index_window(&f.p.plan, live, point, origin)
			j, j_ok := rl.character_index_window(&oracle, want.inputs, point, origin)
			if !testing.expect(tt, a == b && a_ok == b_ok && i == j && i_ok == j_ok, "hit or character index differs", loc = loc) {return offset}
		}
	}
	units := utf16_length(want.text)
	for from: uint = 0; from <= units; from += max(units / 24, 1) {
		for count in ([?]uint{0, 1, 7}) {
			range := rc.UTF16_Range{from, from + count}
			a, a_ok := rl.ime_bounds_window(&f.p.plan, live, range, origin)
			b, b_ok := rl.ime_bounds_window(&oracle, want.inputs, range, origin)
			if !testing.expect(tt, a == b && a_ok == b_ok, "UTF-16 bounds differ", loc = loc) {return offset}
		}
	}
	frame, present, ferr := plan_frame(&f.p)
	defer rl.frame_destroy(&frame)
	other, other_present, other_err := rl.plan_frame(&oracle, want.inputs, context.allocator)
	defer rl.frame_destroy(&other)
	testing.expect(tt, ferr == .None && other_err == .None && present == other_present && slice.equal(frame.targets, other.targets), "frame targets differ", loc = loc)
	lines := u64(rl.line_count(want))
	for id in 0 ..= lines {
		a, a_ok := line_text(&f.p, f.p.plan.revision, id)
		b, b_ok := rl.line_text(&oracle, want.inputs, oracle.revision, id)
		if !testing.expect(tt, a == b && a_ok == b_ok && a_ok == (id < lines), "line text differs", loc = loc) {return offset}
	}
	return offset
}
