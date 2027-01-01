#+build darwin
#+test
package rich_layout

// Cache integration tests against real CoreText and Gekko shaping (headless).
// The oracle is the public uncached build on a second workspace: every frame
// of the cached editor path is compared with it field by field by walking the
// published View directly. Native call counts come from the private per
// workspace probe; allocator counts from forwarding allocators.

import "base:runtime"
import "core:fmt"
import "core:math"
import "core:testing"
import c "../rich_commands"
import r "../rich"
import tc "../text_cache"

// ---------------------------------------------------------------------------
// Forwarding allocator with counts, a live ledger and fault injection

Tally :: struct {
	backing:    A,
	live:       map[rawptr]int,
	live_bytes: int,
	calls:      int, // allocations and resizes
	frees:      int,
	fail_at:    int, // fail the nth call (1-based) counted from `calls = 0`
}

tally_proc :: proc(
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
	tally := (^Tally)(data)
	switch mode {
	case .Alloc, .Alloc_Non_Zeroed:
		tally.calls += 1
		if tally.fail_at != 0 && tally.calls == tally.fail_at {
			return nil, .Out_Of_Memory
		}
		out, err := tally.backing.procedure(tally.backing.data, mode, size, alignment, old_memory, old_size, loc)
		if err == nil && size > 0 {
			tally.live[raw_data(out)] = size
			tally.live_bytes += size
		}
		return out, err
	case .Free:
		if old_memory != nil {
			tally.frees += 1
			tally.live_bytes -= tally.live[old_memory]
			delete_key(&tally.live, old_memory)
		}
		return tally.backing.procedure(tally.backing.data, mode, size, alignment, old_memory, old_size, loc)
	case .Resize, .Resize_Non_Zeroed:
		tally.calls += 1
		if tally.fail_at != 0 && tally.calls == tally.fail_at {
			return nil, .Out_Of_Memory
		}
		before := tally.live[old_memory]
		out, err := tally.backing.procedure(tally.backing.data, mode, size, alignment, old_memory, old_size, loc)
		if err == nil {
			delete_key(&tally.live, old_memory)
			tally.live[raw_data(out)] = size
			tally.live_bytes += size - before
		}
		return out, err
	case .Free_All, .Query_Features, .Query_Info:
		return tally.backing.procedure(tally.backing.data, mode, size, alignment, old_memory, old_size, loc)
	}
	return nil, .Mode_Not_Implemented
}

tally_init :: proc(tally: ^Tally) -> A {
	tally.backing = context.allocator
	tally.live = make(map[rawptr]int, 64, context.allocator)
	return A{tally_proc, tally}
}

tally_destroy :: proc(tally: ^Tally) {
	delete(tally.live)
}

// Rig owns a cached workspace and an uncached oracle workspace.
Rig :: struct {
	store, scratch:         Tally,
	oracle_scratch:         Tally,
	cached, oracle:         Workspace,
	cached_plan, oracle_plan: Plan,
}

rig_init :: proc(tt: ^testing.T, rig: ^Rig, budget: u64 = 16 << 20) -> bool {
	store := tally_init(&rig.store)
	scratch := tally_init(&rig.scratch)
	oracle_scratch := tally_init(&rig.oracle_scratch)
	if !testing.expect_value(tt, workspace_init_with_cache(&rig.cached, scratch, store, budget), Error.None) {
		return false
	}
	return testing.expect_value(tt, workspace_init_with_cache(&rig.oracle, oracle_scratch, oracle_scratch, 0), Error.None)
}

rig_destroy :: proc(rig: ^Rig) {
	plan_destroy(&rig.cached_plan)
	plan_destroy(&rig.oracle_plan)
	workspace_destroy(&rig.cached)
	workspace_destroy(&rig.oracle)
	tally_destroy(&rig.store)
	tally_destroy(&rig.scratch)
	tally_destroy(&rig.oracle_scratch)
}

build_cached :: proc(p: ^Plan, w: ^Workspace, data: Content, options: Options) -> Error {
	cache: ^Text_Store
	if w.cache.ready {
		cache = &w.cache
	}
	return build_with(p, w, data, options, cache)
}

// ---------------------------------------------------------------------------
// Oracle: walk two Views directly

same :: proc(a, b: []$T) -> bool {
	if len(a) != len(b) {
		return false
	}
	for index in 0 ..< len(a) {
		if a[index] != b[index] {
			return false
		}
	}
	return true
}

views_equal :: proc(tt: ^testing.T, lhs, rhs: View, label: string, loc := #caller_location) -> bool {
	ok := true
	check :: proc(tt: ^testing.T, ok: ^bool, condition: bool, label, what: string, index: int, loc: runtime.Source_Code_Location) {
		if !condition {
			ok^ = false
			testing.expectf(tt, false, "%s: %s differs at %d", label, what, index, loc = loc)
		}
	}
	check(tt, &ok, lhs.text == rhs.text, label, "text", 0, loc)
	check(tt, &ok, lhs.paint_reach == rhs.paint_reach, label, "paint reach", 0, loc)
	check(tt, &ok, lhs.caret == rhs.caret && lhs.caret_hidden == rhs.caret_hidden, label, "local caret", 0, loc)
	check(tt, &ok, inputs_equal(lhs.inputs, rhs.inputs), label, "inputs", 0, loc)
	check(tt, &ok, same(lhs.face_ascents, rhs.face_ascents), label, "face ascents", 0, loc)
	check(tt, &ok, len(lhs.faces) == len(rhs.faces), label, "face count", 0, loc)
	check(tt, &ok, len(lhs.details) == len(rhs.details), label, "detail count", 0, loc)
	if len(lhs.details) == len(rhs.details) {
		for index in 0 ..< len(lhs.details) {
			check(tt, &ok, lhs.details[index] == rhs.details[index], label, "detail", index, loc)
		}
	}
	if len(lhs.faces) == len(rhs.faces) {
		for index in 0 ..< len(lhs.faces) {
			check(tt, &ok, lhs.faces[index] == rhs.faces[index], label, "face", index, loc)
		}
	}
	check(tt, &ok, same(lhs.heights, rhs.heights), label, "heights", 0, loc)
	check(tt, &ok, same(lhs.line_offsets, rhs.line_offsets) && lhs.total_height == rhs.total_height, label, "line offsets and total height", 0, loc)
	check(tt, &ok, len(lhs.visible) == len(rhs.visible), label, "visible count", 0, loc)
	if len(lhs.visible) == len(rhs.visible) {
		for index in 0 ..< len(lhs.visible) {
			a, b := lhs.visible[index], rhs.visible[index]
			check(tt, &ok, a.line == b.line && a.wrap_index == b.wrap_index && a.bytes == b.bytes && a.rect == b.rect && same(a.runs, b.runs), label, "visible row", index, loc)
		}
	}
	check(tt, &ok, same(lhs.media, rhs.media) && same(lhs.raw_media, rhs.raw_media), label, "media", 0, loc)
	check(tt, &ok, same(lhs.backgrounds, rhs.backgrounds), label, "backgrounds", 0, loc)
	check(tt, &ok, len(lhs.rows) == len(rhs.rows), label, "row count", 0, loc)
	if len(lhs.rows) != len(rhs.rows) {
		return false
	}
	for index in 0 ..< len(lhs.rows) {
		a, b := lhs.rows[index], rhs.rows[index]
		scalar := a.segment == b.segment && a.display == b.display && a.content_top == b.content_top && row_top(lhs, index) == row_top(rhs, index) && a.height == b.height && a.baseline_offset == b.baseline_offset && a.origin_x == b.origin_x
		check(tt, &ok, scalar, label, "row metrics", index, loc)
		check(tt, &ok, a.visual.line == b.visual.line && a.visual.wrap_index == b.visual.wrap_index && a.visual.bytes == b.visual.bytes && row_rect(lhs, index) == row_rect(rhs, index) && same(a.visual.runs, b.visual.runs), label, "row visual", index, loc)
		check(tt, &ok, row_ime_rect(lhs, index) == row_ime_rect(rhs, index) && same(a.ime.stops, b.ime.stops) && same(a.ime.glyphs, b.ime.glyphs), label, "row ime", index, loc)
		check(tt, &ok, same(a.positions, b.positions), label, "row positions", index, loc)
		check(tt, &ok, same(selection_rects_for_row(lhs, index), selection_rects_for_row(rhs, index)) && same(a.marked_local, b.marked_local), label, "row selection", index, loc)
		check(tt, &ok, row_caret(lhs, index) == row_caret(rhs, index) && a.block == b.block, label, "row caret", index, loc)
		check(tt, &ok, len(a.pieces) == len(b.pieces), label, "piece count", index, loc)
		if len(a.pieces) == len(b.pieces) {
			for piece in 0 ..< len(a.pieces) {
				p, q := a.pieces[piece], b.pieces[piece]
				check(tt, &ok, p.display == q.display && p.pen == q.pen && p.style == q.style && p.rtl == q.rtl && p.rise == q.rise && same(p.glyphs, q.glyphs), label, "piece", index * 1000 + piece, loc)
			}
		}
	}
	return ok
}

// frame builds both ways and compares. Both plans stay alive until the next
// frame replaces them.
frame :: proc(tt: ^testing.T, rig: ^Rig, data: Content, options: Options, label: string) -> bool {
	if !testing.expect_value(tt, build_cached(&rig.cached_plan, &rig.cached, data, options), Error.None) {
		return false
	}
	if !testing.expect_value(tt, build(&rig.oracle_plan, &rig.oracle, data, options), Error.None) {
		return false
	}
	return views_equal(tt, view(&rig.cached_plan), view(&rig.oracle_plan), label)
}

// ---------------------------------------------------------------------------
// Corpus

CORPUS :: []string {
	"",
	"trailing space ",
	"repeated line of text that is long enough to wrap",
	"repeated line of text that is long enough to wrap",
	"tab\tseparated\tcolumns versus    four spaces",
	"tab    separated    columns versus    four spaces",
	"é decomposed acute and é precomposed",
	"supplementary 𝒳𝒴𝒵 scalars",
	"emoji 👍🏽 modifier 🇯🇵 flag 👨‍👩‍👧 family",
	"שלום עולם 123 and مرحبا بالعالم mixed with Latin 456",
	"日本語の文章、テストです。「括弧」も含みます。",
	"controls \x01 inside \x7f text",
	"mixed weights italics and sizes in one single long line to wrap",
}

corpus_text :: proc(allocator := context.allocator) -> string {
	total := 0
	for line in CORPUS {
		total += len(line) + 1
	}
	buffer := make([]u8, total - 1, allocator)
	at := 0
	for line, index in CORPUS {
		copy(buffer[at:], line)
		at += len(line)
		if index + 1 < len(CORPUS) {
			buffer[at] = '\n'
			at += 1
		}
	}
	return string(buffer)
}

// corpus_data: bold, italic and sized spans on the last line, justify on
// lines 2 and 12, a selection and marked range.
Corpus_Storage :: struct {
	spans: [3]r.Rich_Span,
	blocks: [2]r.Block_Entry,
}

corpus_data :: proc(store: ^Corpus_Storage, text: string, selection_head: uint = 0) -> Content {
	lines := CORPUS
	last_start := uint(len(text)) - uint(len(lines[len(lines) - 1]))
	spans := store.spans[:]
	spans[0] = r.Rich_Span{from = last_start, to = last_start + 5, bold = {true, true}}
	spans[1] = r.Rich_Span{from = last_start + 6, to = last_start + 14, italic = {true, true}}
	spans[2] = r.Rich_Span{from = last_start + 15, to = last_start + 20, font_size = {true, 24}}
	blocks := store.blocks[:]
	blocks[0] = r.Block_Entry{2, r.Block_Layout{align = .Justify}}
	blocks[1] = r.Block_Entry{12, r.Block_Layout{align = .Justify}}
	return Content {
		text = text,
		spans = spans[:],
		blocks = blocks[:],
		selection = {anchor = selection_head, head = selection_head},
	}
}

@(test)
corpus_every_frame_matches_the_uncached_oracle :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {
		return
	}
	defer rig_destroy(&rig)
	store: Corpus_Storage
	text := corpus_text()
	defer delete(text)
	schedule := [?]i32{240, 88, 240, 240, 1, 600, 240, 1000, 88, 240}
	for width, index in schedule {
		label := fmt.tprintf("frame %d width %d", index, width)
		if !frame(tt, &rig, corpus_data(&store, text, uint(index)), test_options(width), label) {
			return
		}
	}
	stats := workspace_cache_stats(&rig.cached)
	testing.expect(tt, stats.layout_hits > 0, "warm frames must hit")
	testing.expect(tt, stats.shape_hits > 0)
	// The editor oracle never populated a cache.
	testing.expect_value(tt, workspace_cache_stats(&rig.oracle).visible, u64(0))
	// No-wrap ignores the viewport width for native rows.
	options := test_options(240, false)
	testing.expect(tt, frame(tt, &rig, corpus_data(&store, text), options, "no wrap"))
}

@(test)
resize_aba_changes_breaks_and_returns_without_row_work :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {
		return
	}
	defer rig_destroy(&rig)
	text := "alpha beta gamma delta epsilon zeta eta theta iota kappa lambda mu nu xi omicron pi rho sigma"
	data := Content{text = text}
	rows_a, rows_b: int
	probe := &rig.cached.seg.probe
	testing.expect(tt, frame(tt, &rig, data, test_options(240), "A cold"))
	rows_a = len(view(&rig.cached_plan).rows)
	testing.expect(tt, frame(tt, &rig, data, test_options(88), "B"))
	rows_b = len(view(&rig.cached_plan).rows)
	testing.expect(tt, rows_b > rows_a, "narrow width wraps into more rows")
	before := probe^
	testing.expect(tt, frame(tt, &rig, data, test_options(240), "A again"))
	testing.expect_value(tt, probe.caret_boundaries, before.caret_boundaries)
	testing.expect_value(tt, probe.typesetter_create, before.typesetter_create)
	testing.expect_value(tt, probe.line_range, before.line_range)
	testing.expect_value(tt, probe.suggest, before.suggest)
	testing.expect_value(tt, len(view(&rig.cached_plan).rows), rows_a)
}

@(test)
selection_scroll_and_origin_changes_do_not_reshape :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {
		return
	}
	defer rig_destroy(&rig)
	refresh_matches_uncached_build(tt, &rig)
	commands: c.Rich_Commands
	if !testing.expect_value(tt, c.init(&commands, "command text"), c.Error.None) {return}
	defer c.destroy(&commands)
	if !testing.expect_value(tt, build_commands(&rig.cached_plan, &rig.cached, &commands, test_options(180)), Error.None) {return}
	if !testing.expect(tt, len(rig.cached_plan.data.measures.rows) > 0) {return}
	stop_range := rig.cached_plan.data.measures.rows[0].stops
	testing.expect(tt, stop_range[1] > stop_range[0], "command text row retains its final stops")
	text := "first line of the document\nsecond line of the document wraps around"
	options := test_options(180)
	testing.expect(tt, frame(tt, &rig, Content{text = text}, options, "cold"))
	probe := &rig.cached.seg.probe
	before := probe^
	for head in ([?]uint{3, 10, 30}) {
		options.inputs.scroll_y = f32(head)
		data := Content {
			text      = text,
			selection = {anchor = 0, head = head},
			marked    = Opt_Range{true, R{1, 4}},
		}
		testing.expect(tt, frame(tt, &rig, data, options, "selection moved"))
	}
	testing.expect_value(tt, probe.typesetter_create, before.typesetter_create)
	testing.expect_value(tt, probe.caret_boundaries, before.caret_boundaries)
	testing.expect_value(tt, probe.line_range, before.line_range)
}

@(test)
legal_stops_are_graphemes_and_utf16_boundaries :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {
		return
	}
	defer rig_destroy(&rig)
	// e + combining acute (3 bytes, 2 units), x, then a supplementary scalar.
	text := "éx😀"
	expected_units := make(map[uint]uint)
	defer delete(expected_units)
	expected_units[0], expected_units[3] = 0, 2
	expected_units[4], expected_units[8] = 3, 5
	for round in 0 ..< 2 { // cold then hit
		testing.expect(tt, frame(tt, &rig, Content{text = text}, test_options(400), "graphemes"))
		for row in view(&rig.cached_plan).rows {
			for position in row.positions {
				units, legal := expected_units[position.offset]
				testing.expectf(tt, legal, "round %d: byte %d is inside a grapheme", round, position.offset)
				if legal {
					testing.expect_value(tt, position.units, units)
				}
			}
		}
	}
}

@(test)
total_fit_proposals_off_the_lattice_fall_back_to_greedy_breaks :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {
		return
	}
	defer rig_destroy(&rig)
	text := "a ́b a ́b a ́b a ́b a ́b"
	blocks := []r.Block_Entry{{0, r.Block_Layout{align = .Justify}}}
	for width in ([?]i32{20, 30, 45, 60, 90}) {
		data := Content{text = text, blocks = blocks}
		testing.expect(tt, frame(tt, &rig, data, test_options(width), "justify"))
		for row in view(&rig.cached_plan).rows {
			// Group k occupies bytes [6k, 6k+6); byte 6k+2 lies between the
			// space and its combining mark and is never a boundary.
			testing.expect(tt, !(row.display.from >= 2 && (row.display.from - 2) % 6 == 0))
			testing.expect(tt, !(row.display.to >= 2 && (row.display.to - 2) % 6 == 0))
		}
	}
}

// Direct control for the lattice gate: the end-to-end test above cannot tell
// whether a proposal was accepted, so this pins the predicate itself with a
// hand-built lattice (0, 1, 3, 4, 6; bytes 2 and 5 are inside graphemes).
@(test)
lattice_gate_accepts_only_legal_progressing_covering_rows :: proc(tt: ^testing.T) {
	ns: Native_Segment
	ns.lattice_bytes = make([dynamic]uint)
	defer delete(ns.lattice_bytes)
	for stop in ([?]uint{0, 1, 3, 4, 6}) {
		append(&ns.lattice_bytes, stop)
	}
	legal := []Total_Fit_Row{{bytes = {0, 3}}, {bytes = {3, 6}}}
	testing.expect(tt, fit_rows_on_lattice(&ns, legal, 6), "legal rows are accepted")
	// 5 lies inside a grapheme: past the last stop below it (4) but not a stop.
	off := []Total_Fit_Row{{bytes = {0, 3}}, {bytes = {3, 5}}, {bytes = {5, 6}}}
	testing.expect(tt, !fit_rows_on_lattice(&ns, off, 6), "an end inside a grapheme is rejected")
	off_first := []Total_Fit_Row{{bytes = {0, 2}}, {bytes = {2, 6}}}
	testing.expect(tt, !fit_rows_on_lattice(&ns, off_first, 6), "an off-lattice first end is rejected")
	stalled := []Total_Fit_Row{{bytes = {0, 3}}, {bytes = {3, 3}}, {bytes = {3, 6}}}
	testing.expect(tt, !fit_rows_on_lattice(&ns, stalled, 6), "non-progressing rows are rejected")
	short := []Total_Fit_Row{{bytes = {0, 3}}}
	testing.expect(tt, !fit_rows_on_lattice(&ns, short, 6), "rows that do not cover the segment are rejected")
	testing.expect(tt, fit_rows_on_lattice(&ns, nil, 0), "an empty segment needs no rows")
}

// ---------------------------------------------------------------------------
// Preflight

@(test)
non_finite_inputs_are_rejected_before_any_mutation :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {
		return
	}
	defer rig_destroy(&rig)
	data := Content{text = "stable text"}
	options := test_options(240)
	testing.expect(tt, frame(tt, &rig, data, options, "populate"))
	before_stats := workspace_cache_stats(&rig.cached)
	before_view := view(&rig.cached_plan)
	before_rows := len(before_view.rows)
	probe_before := rig.cached.seg.probe
	calls_before := rig.scratch.calls
	store_before := rig.store.calls

	nan := math.nan_f32()
	inf := math.inf_f32(1)
	ninf := math.inf_f32(-1)
	for bad in ([?]f32{nan, inf, ninf}) {
		// Every case must retain its own span until both build paths run.
		holders: [3][1]r.Rich_Span
		mutations := [?]struct {
			name:    string,
			options: Options,
			data:    Content,
		} {
			{"size", with_font(options, bad, 400, 20, 0), data},
			{"weight", with_font(options, 16, bad, 20, 0), data},
			{"line height", with_font(options, 16, 400, bad, 0), data},
			{"tracking", with_font(options, 16, 400, 20, bad), data},
			{"scroll", with_scroll(options, bad), data},
			{"foreground", with_foreground(options, bad), data},
			{"span size", options, with_span(&holders[0], data, r.Rich_Span{from = 0, to = 4, font_size = {true, bad}})},
			{"span color", options, with_span(&holders[1], data, r.Rich_Span{from = 0, to = 4, color = {true, {bad, 0, 0, 1}}})},
			{"span highlight", options, with_span(&holders[2], data, r.Rich_Span{from = 0, to = 4, highlight = {true, {0, 0, bad, 1}}})},
		}
		for mutation in mutations {
			for cached in 0 ..< 2 {
				err: Error
				if cached == 1 {
					err = build_cached(&rig.cached_plan, &rig.cached, mutation.data, mutation.options)
				} else {
					err = build(&rig.cached_plan, &rig.cached, mutation.data, mutation.options)
				}
				testing.expectf(tt, err == .Invalid_Data, "%s: got %v", mutation.name, err)
			}
		}
	}
	// Nothing moved: not the epoch, the counters, the plan or any allocator.
	testing.expect_value(tt, workspace_cache_stats(&rig.cached), before_stats)
	testing.expect_value(tt, len(view(&rig.cached_plan).rows), before_rows)
	testing.expect_value(tt, rig.cached.seg.probe, probe_before)
	testing.expect_value(tt, rig.scratch.calls, calls_before)
	testing.expect_value(tt, rig.store.calls, store_before)
}

with_font :: proc(options: Options, size, weight, line_height, tracking: f32) -> Options {
	out := options
	out.font.size, out.font.weight, out.font.line_height, out.font.tracking = size, weight, line_height, tracking
	return out
}

with_scroll :: proc(options: Options, scroll: f32) -> Options {
	out := options
	out.inputs.scroll_y = scroll
	return out
}

with_foreground :: proc(options: Options, channel: f32) -> Options {
	out := options
	out.foreground = Color{0, channel, 0, 1}
	return out
}

with_span :: proc(holder: ^[1]r.Rich_Span, data: Content, span: r.Rich_Span) -> Content {
	holder[0] = span
	out := data
	out.spans = holder[:]
	return out
}

@(test)
invalid_family_utf8_is_rejected_for_named_slots_only :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {
		return
	}
	defer rig_destroy(&rig)
	options := test_options(240)
	options.font.family.kind = .Named
	options.font.family.name = "\xff\xfe"
	before := workspace_cache_stats(&rig.cached)
	testing.expect_value(tt, build_cached(&rig.cached_plan, &rig.cached, Content{text = "x"}, options), Error.Invalid_Utf8)
	testing.expect_value(tt, workspace_cache_stats(&rig.cached), before)
	// An inactive name on a System slot is ignored.
	options.font.family.kind = .System
	testing.expect_value(tt, build_cached(&rig.cached_plan, &rig.cached, Content{text = "x"}, options), Error.None)
}

// ---------------------------------------------------------------------------
// Lifetime, pressure and failure

@(test)
caller_storage_may_be_replaced_after_publication :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {
		return
	}
	defer rig_destroy(&rig)
	first := make([]u8, 20)
	copy(first, "borrowed caller text")
	options := test_options(120)
	testing.expect(tt, frame(tt, &rig, Content{text = string(first)}, options, "cold"))
	for index in 0 ..< len(first) { // overwrite, then free
		first[index] = 'Z'
	}
	delete(first)
	second := make([]u8, 20)
	defer delete(second)
	copy(second, "borrowed caller text")
	creates := rig.cached.seg.probe.typesetter_create
	testing.expect(tt, frame(tt, &rig, Content{text = string(second)}, options, "equal value, new allocation"))
	testing.expect_value(tt, rig.cached.seg.probe.typesetter_create, creates)
}

@(test)
plans_outlive_clear_and_workspace_destruction :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {
		return
	}
	defer rig_destroy(&rig)
	store: Corpus_Storage
	text := corpus_text()
	defer delete(text)
	testing.expect(tt, frame(tt, &rig, corpus_data(&store, text), test_options(200), "cold"))
	testing.expect_value(tt, workspace_cache_clear(&rig.cached), Error.None)
	testing.expect_value(tt, workspace_cache_stats(&rig.cached).visible, u64(0))
	testing.expect_value(tt, workspace_cache_stats(&rig.cached).index_bytes, u64(0))
	testing.expect(tt, views_equal(tt, view(&rig.cached_plan), view(&rig.oracle_plan), "after clear"))
	// A plan stays readable after its workspace is destroyed.
	workspace_destroy(&rig.cached)
	testing.expect(tt, views_equal(tt, view(&rig.cached_plan), view(&rig.oracle_plan), "after destroy"))
	testing.expect_value(tt, rig.store.live_bytes, 0)
}

@(test)
every_store_allocation_failure_recovers_with_identical_output :: proc(tt: ^testing.T) {
	text := "failure injection text that wraps at this width to produce several rows"
	data := Content{text = text}
	options := test_options(110)
	ordinal := 1
	for ; ordinal <= 400; ordinal += 1 {
		rig: Rig
		if !rig_init(tt, &rig) {
			return
		}
		rig.store.calls = 0
		rig.store.fail_at = ordinal
		reached := rig.store.fail_at // a cold frame with the nth store allocation failing
		ok := frame(tt, &rig, data, options, fmt.tprintf("ordinal %d", ordinal))
		injected := rig.store.calls >= reached
		rig.store.fail_at = 0
		// The identical request succeeds and agrees with the oracle after recovery.
		ok = ok && frame(tt, &rig, data, options, "retry")
		ok = ok && frame(tt, &rig, data, options, "retry warm")
		// Every live store allocation is charged, except the workspace's
		// reusable candidate scratch capacity.
		scratch_bytes := cap(rig.cached.sc.cand_rows) * size_of(Layout_Row) + cap(rig.cached.sc.cand_faces) * size_of(Native_Face)
		charged := int(workspace_cache_stats(&rig.cached).odin_bytes + workspace_cache_stats(&rig.cached).index_bytes)
		testing.expect_value(tt, rig.store.live_bytes, charged + scratch_bytes)
		rig_destroy(&rig)
		testing.expect_value(tt, rig.store.live_bytes, 0)
		if !ok || !injected {
			break // either a failure was reported, or the sweep passed the last allocation
		}
	}
	testing.expect(tt, ordinal > 5, "the sweep must reach several allocation sites")
}

@(test)
zero_budget_and_exhausted_epoch_fall_back_to_the_uncached_path :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig, 0) {
		return
	}
	text := "text for the bypass paths that is long enough to wrap twice"
	testing.expect(tt, frame(tt, &rig, Content{text = text}, test_options(100), "zero budget"))
	stats := workspace_cache_stats(&rig.cached)
	testing.expect_value(tt, stats.retained, u64(0))
	testing.expect(tt, stats.bypasses > 0)
	rig_destroy(&rig)

	rig2: Rig
	if !rig_init(tt, &rig2) {
		return
	}
	defer rig_destroy(&rig2)
	rig2.cached.cache.epoch = rig2.cached.cache.limits.epoch // clock at its ceiling
	testing.expect(tt, frame(tt, &rig2, Content{text = text}, test_options(100), "exhausted epoch"))
	testing.expect_value(tt, workspace_cache_stats(&rig2.cached).epoch, rig2.cached.cache.limits.epoch)
	testing.expect(tt, workspace_cache_stats(&rig2.cached).bypasses > 0)
}

@(test)
editor_commands_path_uses_the_cache_and_public_build_does_not :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {
		return
	}
	defer rig_destroy(&rig)
	editor: c.Rich_Commands
	testing.expect_value(tt, c.init(&editor, "alpha beta gamma delta epsilon zeta eta theta"), c.Error.None)
	defer c.destroy(&editor)
	options := test_options(120)
	testing.expect_value(tt, build_commands(&rig.cached_plan, &rig.cached, &editor, options), Error.None)
	testing.expect_value(tt, build_commands(&rig.cached_plan, &rig.cached, &editor, options), Error.None)
	stats := workspace_cache_stats(&rig.cached)
	testing.expect(tt, stats.shape_hits >= 1 && stats.layout_hits >= 1)
	// build() on the warm workspace neither probes nor changes the cache.
	before := stats
	testing.expect_value(tt, build(&rig.oracle_plan, &rig.cached, content(&editor), options), Error.None)
	testing.expect_value(tt, workspace_cache_stats(&rig.cached), before)
	testing.expect(tt, views_equal(tt, view(&rig.cached_plan), view(&rig.oracle_plan), "commands vs build"))
}

// ---------------------------------------------------------------------------
// Deterministic measurement. Counts only; no timing.

MEASURE_TEXT :: "The quick brown fox jumps over the lazy dog and keeps running through the quiet green fields beyond the old stone bridge near the river bank."

Snapshot :: struct {
	probe:         Native_Probe,
	stats:         tc.Stats,
	store_calls:   int,
	scratch_calls: int,
}

take :: proc(w: ^Workspace, store, scratch: ^Tally) -> Snapshot {
	return Snapshot{w.seg.probe, workspace_cache_stats(w), store.calls, scratch.calls}
}

report :: proc(label: string, before, after: Snapshot, store, scratch: ^Tally) {
	fmt.printfln(
		"MEASURE %-22s caret_boundaries=%d typesetter=%d line_full=%d line_range=%d suggest=%d shape_hit=%d shape_miss=%d layout_hit=%d layout_miss=%d evict=%d bypass=%d store_calls=%d build_calls=%d retained=%d peak=%d native_est=%d live_store=%d",
		label,
		after.probe.caret_boundaries - before.probe.caret_boundaries,
		after.probe.typesetter_create - before.probe.typesetter_create,
		after.probe.line_full - before.probe.line_full,
		after.probe.line_range - before.probe.line_range,
		after.probe.suggest - before.probe.suggest,
		after.stats.shape_hits - before.stats.shape_hits,
		after.stats.shape_misses - before.stats.shape_misses,
		after.stats.layout_hits - before.stats.layout_hits,
		after.stats.layout_misses - before.stats.layout_misses,
		after.stats.evictions - before.stats.evictions,
		after.stats.bypasses - before.stats.bypasses,
		after.store_calls - before.store_calls,
		after.scratch_calls - before.scratch_calls,
		after.stats.retained,
		after.stats.peak,
		after.stats.native_bytes,
		store.live_bytes,
	)
}

@(test)
measured_warm_frames_do_no_shaping_and_changing_widths_do :: proc(tt: ^testing.T) {
	rig: Rig
	if !rig_init(tt, &rig) {
		return
	}
	defer rig_destroy(&rig)
	data := Content{text = MEASURE_TEXT}
	w := &rig.cached
	step :: proc(tt: ^testing.T, rig: ^Rig, data: Content, width: i32, label: string) -> Snapshot {
		options := test_options(width)
		options.inputs.viewport = IRect{0, 0, 1000, 300}
		before := take(&rig.cached, &rig.store, &rig.scratch)
		testing.expect_value(tt, build_cached(&rig.cached_plan, &rig.cached, data, options), Error.None)
		after := take(&rig.cached, &rig.store, &rig.scratch)
		report(label, before, after, &rig.store, &rig.scratch)
		return after
	}
	before := take(w, &rig.store, &rig.scratch)
	cold := step(tt, &rig, data, 240, "cold A")
	testing.expect_value(tt, cold.stats.shape_misses - before.stats.shape_misses, u64(1))
	testing.expect_value(tt, cold.stats.layout_misses - before.stats.layout_misses, u64(1))
	testing.expect(tt, cold.probe.typesetter_create > before.probe.typesetter_create)
	testing.expect(tt, cold.store_calls > before.store_calls)

	warm_before := take(w, &rig.store, &rig.scratch)
	for _ in 0 ..< 100 {
		step(tt, &rig, data, 240, "warm A")
	}
	warm := take(w, &rig.store, &rig.scratch)
	testing.expect_value(tt, warm.stats.layout_hits - warm_before.stats.layout_hits, u64(100))
	testing.expect_value(tt, warm.stats.shape_hits - warm_before.stats.shape_hits, u64(100))
	testing.expect_value(tt, warm.stats.layout_misses, warm_before.stats.layout_misses)
	testing.expect_value(tt, warm.probe.caret_boundaries, warm_before.probe.caret_boundaries)
	testing.expect_value(tt, warm.probe.typesetter_create, warm_before.probe.typesetter_create)
	testing.expect_value(tt, warm.probe.line_full, warm_before.probe.line_full)
	testing.expect_value(tt, warm.probe.line_range, warm_before.probe.line_range)
	testing.expect_value(tt, warm.probe.suggest, warm_before.probe.suggest)
	testing.expect_value(tt, warm.store_calls, warm_before.store_calls)
	testing.expect_value(tt, warm.stats.retained, warm_before.stats.retained)
	testing.expect_value(tt, warm.stats.evictions, warm_before.stats.evictions)

	b_before := take(w, &rig.store, &rig.scratch)
	step(tt, &rig, data, 88, "B")
	b_after := take(w, &rig.store, &rig.scratch)
	testing.expect_value(tt, b_after.stats.shape_hits - b_before.stats.shape_hits, u64(1))
	testing.expect_value(tt, b_after.stats.layout_misses - b_before.stats.layout_misses, u64(1))
	testing.expect_value(tt, b_after.probe.typesetter_create, b_before.probe.typesetter_create) // shape reused
	testing.expect(tt, b_after.probe.line_range > b_before.probe.line_range, "new rows were measured")

	a2_before := take(w, &rig.store, &rig.scratch)
	step(tt, &rig, data, 240, "A again")
	a2_after := take(w, &rig.store, &rig.scratch)
	testing.expect_value(tt, a2_after.stats.layout_hits - a2_before.stats.layout_hits, u64(1))
	testing.expect_value(tt, a2_after.probe.line_range, a2_before.probe.line_range)

	// A changing-width control on a fresh warmed shape.
	rig2: Rig
	if !rig_init(tt, &rig2) {
		return
	}
	defer rig_destroy(&rig2)
	step(tt, &rig2, data, 1000, "control warm shape")
	control_before := take(&rig2.cached, &rig2.store, &rig2.scratch)
	for width in 90 ..< 190 {
		step(tt, &rig2, data, i32(width), "control width")
	}
	control := take(&rig2.cached, &rig2.store, &rig2.scratch)
	testing.expect_value(tt, control.stats.layout_misses - control_before.stats.layout_misses, u64(100))
	testing.expect_value(tt, control.stats.shape_hits - control_before.stats.shape_hits, u64(100))
	testing.expect_value(tt, control.probe.typesetter_create, control_before.probe.typesetter_create)
	testing.expect(tt, control.probe.line_range > control_before.probe.line_range)

	// The same schedule uncached shapes every frame.
	rig3: Rig
	if !rig_init(tt, &rig3) {
		return
	}
	defer rig_destroy(&rig3)
	uncached_before := take(&rig3.cached, &rig3.store, &rig3.scratch)
	for width in ([?]i32{240, 240, 88, 240}) {
		options := test_options(width)
		options.inputs.viewport = IRect{0, 0, 1000, 300}
		testing.expect_value(tt, build(&rig3.cached_plan, &rig3.cached, data, options), Error.None)
	}
	uncached := take(&rig3.cached, &rig3.store, &rig3.scratch)
	report("uncached 240,240,88,240", uncached_before, uncached, &rig3.store, &rig3.scratch)
	testing.expect_value(tt, uncached.probe.typesetter_create - uncached_before.probe.typesetter_create, u64(4))
	testing.expect_value(tt, uncached.store_calls, 0)
}

@(test)
constrained_budget_evicts_the_previous_layout_and_keeps_the_shape :: proc(tt: ^testing.T) {
	data := Content{text = MEASURE_TEXT}
	options_for :: proc(width: i32) -> Options {
		options := test_options(width)
		options.inputs.viewport = IRect{0, 0, 1000, 300}
		return options
	}
	// Calibration with room for everything: entry charges from the live nodes.
	shape_charge, layout_a, layout_b, index_bytes: u64
	{
		rig: Rig
		if !rig_init(tt, &rig) {
			return
		}
		defer rig_destroy(&rig)
		testing.expect_value(tt, build_cached(&rig.cached_plan, &rig.cached, data, options_for(240)), Error.None)
		for node := rig.cached.cache.head; node != nil; node = node.all_next {
			if node.kind == .Shape {
				shape_charge = node.charge
			} else {
				layout_a = node.charge
			}
		}
		index_bytes = workspace_cache_stats(&rig.cached).index_bytes
		testing.expect_value(tt, build_cached(&rig.cached_plan, &rig.cached, data, options_for(88)), Error.None)
		for node := rig.cached.cache.head; node != nil; node = node.all_next {
			if node.kind == .Layout && node.charge != layout_a {
				layout_b = node.charge
			}
		}
		if layout_b == 0 {
			layout_b = layout_a // equal charge: pick it from the second layout
		}
	}
	testing.expect(tt, shape_charge > 0 && layout_a > 0)
	budget := shape_charge + index_bytes + max(layout_a, layout_b)

	rig: Rig
	if !rig_init(tt, &rig, budget) {
		return
	}
	defer rig_destroy(&rig)
	for width in ([?]i32{240, 88, 240}) {
		testing.expect(tt, frame(tt, &rig, data, options_for(width), "constrained"))
		testing.expect(tt, workspace_cache_stats(&rig.cached).retained <= budget)
	}
	stats := workspace_cache_stats(&rig.cached)
	testing.expect_value(tt, stats.evictions, u64(2)) // A evicted for B, B evicted for A
	testing.expect_value(tt, stats.shapes, u64(1)) // the parent is retained
	testing.expect_value(tt, stats.layouts, u64(1))
	testing.expect_value(tt, stats.shape_misses, u64(1))
	fmt.printfln("MEASURE constrained budget=%d shape=%d layout_a=%d layout_b=%d index=%d evictions=%d retained=%d peak=%d", budget, shape_charge, layout_a, layout_b, index_bytes, stats.evictions, stats.retained, stats.peak)
}
