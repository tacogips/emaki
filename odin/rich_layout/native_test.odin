#+build darwin
#+test
package rich_layout

// Headless real-font checks: CoreText shaping, hit testing, IME queries,
// lifetime and failure atomicity. No window, painter or GPU is created.

import "base:runtime"
import "core:testing"
import "core:fmt"
import d "../document"
import c "../rich_commands"
import r "../rich"
import t "../typography"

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
	state := (^Fail_State)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		state.count += 1
		if state.fail_at != 0 && state.count == state.fail_at {
			return nil, .Out_Of_Memory
		}
	}
	return state.backing.procedure(state.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

fail_allocator :: proc(state: ^Fail_State) -> runtime.Allocator {
	return runtime.Allocator{fail_proc, state}
}

test_options :: proc(width: i32 = 200, wrap := true) -> Options {
	return Options {
		inputs = Inputs{viewport = IRect{0, 0, 400, 300}, wrap_width = width, wrap = wrap},
		font = t.Text_Style_Spec{size = 16, weight = 400, line_height = 20},
		foreground = Color{0, 0, 0, 1},
	}
}

build_text :: proc(tt: ^testing.T, p: ^Plan, w: ^Workspace, text: string, options: Options) -> bool {
	err := build(p, w, Content{text = text}, options)
	return testing.expect_value(tt, err, Error.None)
}

// Every legal position must be a scalar start of the text.
all_on_scalars :: proc(text: string, p: ^Plan) -> bool {
	for row in view(p).rows {
		for position in row.positions {
			if position.offset > uint(len(text)) {
				return false
			}
			if position.offset < uint(len(text)) && (text[position.offset] & 0xC0) == 0x80 {
				return false
			}
		}
	}
	return true
}

has_offset :: proc(p: ^Plan, offset: uint) -> bool {
	for row in view(p).rows {
		for position in row.positions {
			if position.offset == offset {
				return true
			}
		}
	}
	return false
}

@(test)
latin_plan_has_rows_faces_and_sorted_positions :: proc(tt: ^testing.T) {
	w: Workspace
	p: Plan
	testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None)
	defer workspace_destroy(&w)
	defer plan_destroy(&p)
	text := "The quick brown fox jumps over the lazy dog and keeps running far away"
	if !build_text(tt, &p, &w, text, test_options(150)) {
		return
	}
	frozen := view(&p)
	testing.expect(tt, len(frozen.rows) > 1)
	testing.expect(tt, len(frozen.faces) > 0)
	testing.expect(tt, all_on_scalars(text, &p))
	for row in frozen.rows {
		for index in 1 ..< len(row.positions) {
			testing.expect(tt, row.positions[index - 1].x <= row.positions[index].x)
		}
		testing.expect(tt, row.height > 0)
		for piece in row.pieces {
			for glyph in piece.glyphs {
				testing.expect(tt, glyph.advance.x >= 0)
			}
		}
	}
	testing.expect(tt, has_offset(&p, 0))
	testing.expect(tt, has_offset(&p, uint(len(text))))
}

@(test)
wrap_changes_with_width :: proc(tt: ^testing.T) {
	w: Workspace
	p: Plan
	testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None)
	defer workspace_destroy(&w)
	defer plan_destroy(&p)
	text := "alpha beta gamma delta epsilon zeta eta theta iota kappa"
	if !build_text(tt, &p, &w, text, test_options(120)) {
		return
	}
	narrow := len(view(&p).rows)
	if !build_text(tt, &p, &w, text, test_options(380)) {
		return
	}
	wide := len(view(&p).rows)
	testing.expect(tt, narrow > wide)
	testing.expect(tt, wrap_metrics_changed(&p, 120, 0))
	testing.expect(tt, !wrap_metrics_changed(&p, 380, 0))
}

@(test)
cjk_emoji_and_combining_positions_stay_on_clusters :: proc(tt: ^testing.T) {
	w: Workspace
	p: Plan
	testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None)
	defer workspace_destroy(&w)
	defer plan_destroy(&p)

	if !build_text(tt, &p, &w, "日本語", test_options(400)) {
		return
	}
	testing.expect(tt, all_on_scalars("日本語", &p))
	testing.expect(tt, has_offset(&p, 3))
	testing.expect(tt, has_offset(&p, 6))
	testing.expect(tt, has_offset(&p, 9))
	testing.expect(tt, !has_offset(&p, 1))

	if !build_text(tt, &p, &w, "a😀b", test_options(400)) {
		return
	}
	testing.expect(tt, has_offset(&p, 1))
	testing.expect(tt, has_offset(&p, 5))
	testing.expect(tt, !has_offset(&p, 3))

	family := "👨‍👩‍👧"
	if !build_text(tt, &p, &w, family, test_options(400)) {
		return
	}
	testing.expect(tt, has_offset(&p, 0))
	testing.expect(tt, has_offset(&p, uint(len(family))))
	testing.expect(tt, !has_offset(&p, 4))

	if !build_text(tt, &p, &w, "éx", test_options(400)) {
		return
	}
	testing.expect(tt, has_offset(&p, 0))
	testing.expect(tt, has_offset(&p, 3))
	testing.expect(tt, !has_offset(&p, 1))
}

@(test)
bidi_row_has_rtl_piece_and_secondary_positions :: proc(tt: ^testing.T) {
	w: Workspace
	p: Plan
	testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None)
	defer workspace_destroy(&w)
	defer plan_destroy(&p)
	text := "abc שלום مرحبا def"
	if !build_text(tt, &p, &w, text, test_options(400)) {
		return
	}
	found_rtl := false
	found_secondary := false
	for row in view(&p).rows {
		for pos in row.positions {
			found_secondary = found_secondary || pos.secondary
		}
		for piece in row.pieces {
			if piece.rtl {
				found_rtl = true
			}
		}
	}
	testing.expect(tt, found_rtl)
	testing.expect(tt, found_secondary)
	testing.expect(tt, all_on_scalars(text, &p))
}

@(test)
hit_test_inverts_every_position :: proc(tt: ^testing.T) {
	w: Workspace
	p: Plan
	testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None)
	defer workspace_destroy(&w)
	defer plan_destroy(&p)
	text := "alpha beta gamma 日本語 delta"
	if !build_text(tt, &p, &w, text, test_options(160)) {
		return
	}
	live := view(&p).inputs
	for row, i in view(&p).rows {
		for position in row.positions {
			hit, ok := hit_test(&p, live, Point{position.x, row_top(view(&p), i) + row.height / 2})
			testing.expect(tt, ok)
			testing.expect_value(tt, hit.position.x, position.x)
		}
	}
	_, outside := hit_test(&p, live, Point{-5, 1})
	testing.expect(tt, !outside)
	stale := live
	stale.scroll_y += 1
	_, rejected := hit_test(&p, stale, Point{1, 1})
	testing.expect(tt, !rejected)
	testing.expect(tt, is_current(&p, live))
	testing.expect(tt, !is_current(&p, stale))
}

@(test)
ime_bounds_add_fractional_origin_once :: proc(tt: ^testing.T) {
	w: Workspace
	p: Plan
	testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None)
	defer workspace_destroy(&w)
	defer plan_destroy(&p)
	if !build_text(tt, &p, &w, "hello world", test_options(400)) {
		return
	}
	live := view(&p).inputs
	base, base_ok := ime_bounds_window(&p, live, {1, 3}, Point{0, 0})
	moved, moved_ok := ime_bounds_window(&p, live, {1, 3}, Point{0.5, 0.25})
	testing.expect(tt, base_ok && moved_ok)
	testing.expect(tt, abs(moved.x - base.x - 0.5) < 1e-4)
	testing.expect(tt, abs(moved.y - base.y - 0.25) < 1e-4)
	testing.expect(tt, base.w > 0)
	_, reversed := ime_bounds_window(&p, live, {3, 1}, Point{})
	testing.expect(tt, !reversed)
	index, found := character_index_window(&p, live, Point{base.x + 0.5, base.y + 1}, Point{})
	testing.expect(tt, found)
	testing.expect(tt, index <= 2)
}

@(test)
selection_and_marked_rectangles_are_separate :: proc(tt: ^testing.T) {
	w: Workspace
	p: Plan
	testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None)
	defer workspace_destroy(&w)
	defer plan_destroy(&p)
	content_value := Content {
		text      = "hello world",
		selection = d.Selection{0, 5},
		marked    = Opt_Range{true, R{6, 9}},
	}
	testing.expect_value(tt, build(&p, &w, content_value, test_options(400)), Error.None)
	v := view(&p)
	row := v.rows[0]
	testing.expect_value(tt, row_selection_count(v, 0), 1)
	testing.expect_value(tt, len(row.marked_local), 1)
	if row_selection_count(v, 0) == 1 && len(row.marked_local) == 1 {
		testing.expect(tt, row_selection_rect(v, 0, 0).x + row_selection_rect(v, 0, 0).w <= row.marked_local[0].x + 1e-3)
	}
}

@(test)
embedded_block_yields_media_and_block_row :: proc(tt: ^testing.T) {
	w: Workspace
	p: Plan
	testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None)
	defer workspace_destroy(&w)
	defer plan_destroy(&p)
	elements := []r.Rich_Element {
		{id = 9, pos = 2, display = .Block, media = r.Image{"a", "b"}, metrics = {width = 100, height = 40}},
	}
	content_value := Content {
		text     = "ab￼cd",
		elements = elements,
	}
	testing.expect_value(tt, build(&p, &w, content_value, test_options(400)), Error.None)
	frozen := view(&p)
	testing.expect_value(tt, len(frozen.media), 1)
	found := false
	for row, i in frozen.rows {
		if row.block.present && row.block.value == 9 {
			found = true
			testing.expect_value(tt, row_rect(frozen, i).h, i32(40))
		}
	}
	testing.expect(tt, found)
}

@(test)
plan_is_independent_of_caller_text :: proc(tt: ^testing.T) {
	w: Workspace
	p: Plan
	testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None)
	defer workspace_destroy(&w)
	defer plan_destroy(&p)
	buffer := make([]u8, 11)
	copy(buffer, "hello world")
	testing.expect_value(tt, build(&p, &w, Content{text = string(buffer)}, test_options(400)), Error.None)
	before := view(&p).text
	for index in 0 ..< len(buffer) {
		buffer[index] = 'z'
	}
	delete(buffer)
	testing.expect_value(tt, view(&p).text, "hello world")
	testing.expect_value(tt, before, "hello world")
}

@(test)
failed_build_preserves_previous_plan :: proc(tt: ^testing.T) {
	state := Fail_State {
		backing = context.allocator,
	}
	allocator := fail_allocator(&state)
	w: Workspace
	p: Plan
	testing.expect_value(tt, workspace_init(&w, allocator), Error.None)
	defer workspace_destroy(&w)
	defer plan_destroy(&p)
	refresh_failures_keep_the_owner(tt, &w, &state)
	if !build_text(tt, &p, &w, "first plan text", test_options(400)) {
		return
	}
	before := view(&p)
	count_before := state.count
	succeeded := false
	for fail_at in 1 ..= 4000 {
		state.count = 0
		state.fail_at = fail_at
		err := build(&p, &w, Content{text = "second, longer plan text for failure"}, test_options(400))
		state.fail_at = 0
		if err == .None {
			succeeded = true
			break
		}
		testing.expect_value(tt, err, Error.Out_Of_Memory)
		testing.expect_value(tt, view(&p).text, "first plan text")
		testing.expect_value(tt, len(view(&p).rows), len(before.rows))
	}
	testing.expect(tt, succeeded)
	testing.expect(tt, count_before > 0)
	testing.expect_value(tt, view(&p).text, "second, longer plan text for failure")
	// The corrective stage must leave the frozen non-BMP text and both index
	// owners intact for every failed allocation, and transfer them on retry.
	editor: c.Rich_Commands
	body := "first 😀 second\nthird"
	if !testing.expect_value(tt, c.init(&editor, body), c.Error.None) {return}
	defer c.destroy(&editor)
	w.audit_bytes, w.audit_decodes, w.audit_tables = 0, 0, 0
	if !testing.expect_value(tt, build_commands(&p, &w, &editor, test_options(400)), Error.None) {return}
	testing.expect(tt, w.audit_bytes > 0 && w.audit_decodes > 0 && w.audit_tables == 2)
	text_ptr := raw_data(p.data.text)
	bytes_ptr := raw_data(p.data.scalar_bytes[:])
	units_ptr := raw_data(p.data.scalar_units[:])
	stamp := p.revision
	// The existing correction path cannot stage a revoked owner without publishing.
	invalidate(&p)
	testing.expect_value(tt, build_commands_correction(&p, &w, &editor, test_options(400)), Error.Invalid_Data)
	testing.expect_value(tt, p.revision, stamp)
	p.invalidated = false
	old_bounds, old_bounds_ok := ime_bounds_window(&p, view(&p).inputs, {6, 8}, {})
	testing.expect(tt, old_bounds_ok)
	options := test_options(400)
	options.inputs.scroll_y = 2.5
	succeeded = false
	for fail_at in 1 ..= 4000 {
		state.count = 0
		state.fail_at = fail_at
		err := build_commands_correction(&p, &w, &editor, options)
		state.fail_at = 0
		if err == .None {succeeded = true; break}
		testing.expect_value(tt, err, Error.Out_Of_Memory)
		testing.expect_value(tt, p.revision, stamp)
		testing.expect(tt, raw_data(p.data.text) == text_ptr)
		testing.expect(tt, raw_data(p.data.scalar_bytes[:]) == bytes_ptr)
		testing.expect(tt, raw_data(p.data.scalar_units[:]) == units_ptr)
		testing.expect_value(tt, view(&p).text, body)
	}
	testing.expect(tt, succeeded)
	testing.expect_value(tt, p.revision, stamp + 1)
	testing.expect(tt, raw_data(p.data.text) == text_ptr)
	testing.expect(tt, raw_data(p.data.scalar_bytes[:]) == bytes_ptr)
	testing.expect(tt, raw_data(p.data.scalar_units[:]) == units_ptr)
	testing.expect_value(tt, view(&p).text, body)
	testing.expect_value(tt, p.data.scalar_bytes[7], uint(10))
	testing.expect_value(tt, p.data.scalar_units[7], uint(8))
	new_bounds, new_bounds_ok := ime_bounds_window(&p, view(&p).inputs, {6, 8}, {})
	testing.expect(tt, new_bounds_ok)
	testing.expect_value(tt, new_bounds.x, old_bounds.x)
	testing.expect_value(tt, new_bounds.w, old_bounds.w)

 // A retained stage borrows the original slabs across discard and retry.
 stamp = p.revision
 live := view(&p).inputs
 // lifetime: p owns the slabs behind rows_ptr, text_ptr, bytes_ptr and units_ptr until the
 // final commit, which moves the text and both indexes on and releases the rows.
 rows_ptr := raw_data(view(&p).rows)
 bytes_len, bytes_cap := len(p.data.scalar_bytes), cap(p.data.scalar_bytes)
 units_len, units_cap := len(p.data.scalar_units), cap(p.data.scalar_units)
 rows_len, rows_cap := len(p.data.rows), cap(p.data.rows)
 if !testing.expect_value(tt, rows_len, 2) {return}
 row_segments := [2]R{p.data.rows[0].segment, p.data.rows[1].segment}
 row_y := [2]f32{row_top(p.data.view, 0), row_top(p.data.view, 1)}
 row_height := [2]f32{p.data.rows[0].height, p.data.rows[1].height}
 expected_bytes := [21]uint{0,1,2,3,4,5,6,10,11,12,13,14,15,16,17,18,19,20,21,22,23}
 expected_units := [21]uint{0,1,2,3,4,5,6,8,9,10,11,12,13,14,15,16,17,18,19,20,21}
 invalidate(&p)
 for pass in 0 ..< 2 {
  stage_options := test_options(400)
  if pass == 1 {stage_options = options}
  // The staged view carries this pass's scroll: the first row starts at the viewport top
  // (0) less the scroll, and it is not the retained view.
  scroll := f32(0) if pass == 0 else f32(2.5)
  // First calibrate the allocation range with a successful discarded stage.
  pending: Pending_Build
  if pass == 1 {
   if !testing.expect_value(tt, stage_retained_commands(&pending, &p, stamp, &w, &editor, test_options(400)), Error.None) {return}
   pending_discard(&pending)
  }
  state.count = 0
  w.audit_bytes, w.audit_decodes, w.audit_tables = 0, 0, 0
  if !testing.expect_value(tt, stage_retained_commands(&pending, &p, stamp, &w, &editor, stage_options), Error.None) {return}
  reached := state.count
  testing.expect(tt, reached > 0)
  expect_staged(tt, &pending, scroll, rows_ptr)
  testing.expect_value(tt, w.audit_bytes, 0)
  testing.expect_value(tt, w.audit_decodes, 0)
  testing.expect_value(tt, w.audit_tables, 0)
  pending_discard(&pending)
  failures := 0
  for ordinal in 1 ..= reached {
   if pass == 1 {
    testing.expect_value(tt, stage_retained_commands(&pending, &p, stamp, &w, &editor, test_options(400)), Error.None)
    pending_discard(&pending)
   }
   state.count, state.fail_at = 0, ordinal
   err := stage_retained_commands(&pending, &p, stamp, &w, &editor, stage_options)
   state.fail_at = 0
   // Every ordinal inside the measured range is required: none may be skipped.
   testing.expectf(tt, err == .Out_Of_Memory, "pass %d: allocation %d of %d was not refused: %v", pass + 1, ordinal, reached, err)
   if err == .Out_Of_Memory {failures += 1}
   pending_discard(&pending)
   testing.expect(tt, p.invalidated && p.revision == stamp && !is_current(&p, live))
   testing.expect(tt, raw_data(view(&p).rows) == rows_ptr && raw_data(p.data.text) == text_ptr)
   testing.expect(tt, raw_data(p.data.scalar_bytes[:]) == bytes_ptr && raw_data(p.data.scalar_units[:]) == units_ptr)
   testing.expect(tt, len(p.data.scalar_bytes) == bytes_len && cap(p.data.scalar_bytes) == bytes_cap)
   testing.expect(tt, len(p.data.scalar_units) == units_len && cap(p.data.scalar_units) == units_cap)
   testing.expect(tt, len(p.data.rows) == rows_len && cap(p.data.rows) == rows_cap && inputs_equal(view(&p).inputs, live))
   for i in 0 ..< rows_len {
    testing.expect(tt, p.data.rows[i].segment == row_segments[i] && row_top(p.data.view, i) == row_y[i] && p.data.rows[i].height == row_height[i])
   }
   for value, i in expected_bytes {testing.expect_value(tt, p.data.scalar_bytes[i], value)}
   for value, i in expected_units {testing.expect_value(tt, p.data.scalar_units[i], value)}
   _, stale_bounds := ime_bounds_window(&p, live, {6, 8}, {})
   testing.expect(tt, !stale_bounds)
   testing.expect_value(tt, view(&p).text, body)
   // Retry on the same retained owner after each injected failure.
   if err == .Out_Of_Memory {
    if !testing.expect_value(tt, stage_retained_commands(&pending, &p, stamp, &w, &editor, stage_options), Error.None) {return}
    expect_staged(tt, &pending, scroll, rows_ptr)
    pending_discard(&pending)
   }
  }
  testing.expect_value(tt, failures, reached)
  fmt.printf("retained pass %d: reached=%d required failures=%d\n", pass + 1, reached, failures)
 }
 pending: Pending_Build
 w.audit_bytes, w.audit_decodes, w.audit_tables = 0, 0, 0
 if !testing.expect_value(tt, stage_retained_commands(&pending, &p, stamp, &w, &editor, options), Error.None) {return}
 testing.expect_value(tt, w.audit_bytes, 0)
 testing.expect_value(tt, w.audit_decodes, 0)
 testing.expect_value(tt, w.audit_tables, 0)
 testing.expect_value(tt, pending_commit(&pending, &p), Error.None)
 pending_discard(&pending)
 testing.expect_value(tt, p.revision, stamp + 1)
 testing.expect(tt, raw_data(p.data.text) == text_ptr && raw_data(p.data.scalar_bytes[:]) == bytes_ptr && raw_data(p.data.scalar_units[:]) == units_ptr)
 testing.expect(tt, p.data.scalar_bytes[7] == 10 && p.data.scalar_units[7] == 8)
 committed_bounds, bounds_ok := ime_bounds_window(&p, view(&p).inputs, {6, 8}, {})
 testing.expect(tt, bounds_ok)
 testing.expect_value(tt, committed_bounds.x, old_bounds.x)
 testing.expect_value(tt, committed_bounds.w, old_bounds.w)
}

@(private = "file")
expect_staged :: proc(tt: ^testing.T, pending: ^Pending_Build, scroll: f32, retained: [^]Row, loc := #caller_location) {
	staged := pending_view(pending)
	if !testing.expect(tt, len(staged.rows) > 0, "no staged rows", loc = loc) {return}
	testing.expect(tt, raw_data(staged.rows) != retained, "the retained rows stood in for the staged ones", loc = loc)
	testing.expect_value(tt, staged.inputs.scroll_y, scroll, loc = loc)
	testing.expect_value(tt, row_top(staged, 0), -scroll, loc = loc)
}

@(test)
invalid_inputs_are_rejected_without_change :: proc(tt: ^testing.T) {
	w: Workspace
	p: Plan
	testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None)
	defer workspace_destroy(&w)
	defer plan_destroy(&p)
	bad := Content {
		text = "a\xffb",
	}
	testing.expect_value(tt, build(&p, &w, bad, test_options()), Error.Invalid_Utf8)
	zero_size := test_options()
	zero_size.font.size = 0
	testing.expect_value(tt, build(&p, &w, Content{text = "x"}, zero_size), Error.Invalid_Data)
	testing.expect(tt, !is_current(&p, Inputs{}))
	testing.expect_value(tt, len(view(&p).rows), 0)
	plan_destroy(&p)
	plan_destroy(&p)
}

// A line break at the end of the text, or two in a row, leaves an empty line.
// That line must still own a row whose hit test lands on the byte after the
// break, so a click below the last text places the caret on it.
@(test)
empty_lines_own_rows_and_hits :: proc(tt: ^testing.T) {
	Case :: struct {
		text:    string,
		rows:    int,
		offsets: [3]uint, // expected hit offset per row, in row order
	}
	cases := [?]Case{{"ab\n", 2, {0, 3, 0}}, {"ab\n\ncd", 3, {0, 3, 4}}, {"\n", 2, {0, 1, 0}}}
	for c in cases {
		w: Workspace
		p: Plan
		testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None)
		defer workspace_destroy(&w)
		defer plan_destroy(&p)
		if !build_text(tt, &p, &w, c.text, test_options(300)) {
			return
		}
		live := view(&p).inputs
		rows := view(&p).rows
		testing.expect_value(tt, len(rows), c.rows)
		if len(rows) != c.rows {
			continue
		}
		for row, index in rows {
			hit, ok := hit_test(&p, live, Point{0, row_top(view(&p), index) + row.height / 2})
			testing.expect(tt, ok)
			testing.expect_value(tt, hit.row, uint(index))
			testing.expect_value(tt, hit.position.offset, c.offsets[index])
		}
	}
}

// A measured size span must grow the row it sits in and wrap earlier. The
// expected relation is relative, so no font metric is hard coded.
@(test)
measured_size_span_grows_the_row_and_wraps_earlier :: proc(tt: ^testing.T) {
	text := "alpha beta gamma delta epsilon zeta eta theta"
	base_w, big_w: Workspace
	base, big: Plan
	testing.expect_value(tt, workspace_init(&base_w, context.allocator), Error.None)
	defer workspace_destroy(&base_w)
	testing.expect_value(tt, workspace_init(&big_w, context.allocator), Error.None)
	defer workspace_destroy(&big_w)
	defer plan_destroy(&base)
	defer plan_destroy(&big)
	if !build_text(tt, &base, &base_w, text, test_options(160)) {
		return
	}
	spans := []r.Rich_Span{{from = 0, to = uint(len(text)), font_size = r.Opt(f32){true, 32}}}
	err := build(&big, &big_w, Content{text = text, spans = spans}, test_options(160))
	testing.expect_value(tt, err, Error.None)
	small_rows := view(&base).rows
	large_rows := view(&big).rows
	testing.expect(tt, len(small_rows) >= 1 && len(large_rows) >= 1)
	if len(small_rows) == 0 || len(large_rows) == 0 {
		return
	}
	testing.expect(tt, len(large_rows) > len(small_rows))
	testing.expect(tt, large_rows[0].height >= small_rows[0].height)
	testing.expect(tt, all_on_scalars(text, &big))
}

// Ligature candidates and CRLF must keep every position on a scalar start and
// start the next row after the LF.
@(test)
ligature_and_crlf_rows_keep_legal_positions :: proc(tt: ^testing.T) {
	w: Workspace
	p: Plan
	testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None)
	defer workspace_destroy(&w)
	defer plan_destroy(&p)
	text := "fi fl ffi\r\nfi"
	if !build_text(tt, &p, &w, text, test_options(300)) {
		return
	}
	testing.expect(tt, len(view(&p).rows) >= 2)
	testing.expect(tt, all_on_scalars(text, &p))
	testing.expect(tt, has_offset(&p, 0))
	testing.expect(tt, has_offset(&p, uint(len(text))))
	// Lines split at LF only, so the CR stays in the first row and the second
	// row starts after the LF at byte 11. Byte 10 is the first row end.
	testing.expect(tt, has_offset(&p, 11))
	testing.expect(tt, has_offset(&p, 9))
}

// A zero sized viewport clips every visible run but must still build the same
// rows. Every point is outside an empty viewport, so a hit test answers false.
@(test)
zero_viewport_clips_visible_runs_and_rejects_hits :: proc(tt: ^testing.T) {
	text := "one\ntwo"
	ref_w, zero_w: Workspace
	ref, zero: Plan
	testing.expect_value(tt, workspace_init(&ref_w, context.allocator), Error.None)
	defer workspace_destroy(&ref_w)
	testing.expect_value(tt, workspace_init(&zero_w, context.allocator), Error.None)
	defer workspace_destroy(&zero_w)
	defer plan_destroy(&ref)
	defer plan_destroy(&zero)
	if !build_text(tt, &ref, &ref_w, text, test_options(200)) {
		return
	}
	options := test_options(200)
	options.inputs.viewport = IRect{0, 0, 0, 0}
	if !build_text(tt, &zero, &zero_w, text, options) {
		return
	}
	testing.expect_value(tt, len(view(&zero).rows), len(view(&ref).rows))
	testing.expect_value(tt, len(view(&zero).visible), 0)
	_, hit := hit_test(&zero, view(&zero).inputs, Point{0, 0})
	testing.expect(tt, !hit)
}
