#+test
package rich_commands

// Round 2 regression tests closing the Low #1 and Low #2 gaps of review.md:
// failing-allocator sweeps over init, Text undo and redo, branching over a
// non-empty redo and every to_json failure with a live destination, each checked
// for exact pre-state (including borrowed pointers) and for the complete
// future undo and redo walk against a pristine twin; self-aliased and
// store-aliased inputs; duplicate and exhausted IDs; the revision ceiling;
// unreferenced canvases on load; inclusive span growth; and field preservation
// by toggle_style and set_block_align. Expected Rust outcomes were read from
// the baseline sources (see tests.md), not inferred from this implementation.

import "core:fmt"
import "core:mem"
import "core:strings"
import "core:testing"
import codec "../rich_codec"
import document "../document"
import drawing "../drawing"
import rich "../rich"

// ---------------------------------------------------------------------------
// Fixture, digest and walk helpers

// text_top: the newest undo entry is a Text entry (else a Format entry).
// redo: one entry was undone, so both rich redo and core redo are non-empty
// (a Text redo when text_top, else a Format redo).
Cfg :: struct {
	text_top, redo: bool,
}

own_make :: proc(t: ^testing.T, f: ^Fixture, cfg: Cfg) -> bool {
	f.fs = Fail_State {
		backing = context.allocator,
	}
	a := fail_allocator(&f.fs)
	if !testing.expect_value(t, init(&f.c, "Hello\nWorld", nil, a), Error.None) {return false}
	cursor(&f.c, 5)
	if !testing.expect(t, done(insert_element(&f.c, rich.Video{src = "v", poster = some("p"), duration_ms = 5}))) {return false}
	set_selection(&f.c, document.Selection{0, 3})
	if !testing.expect(t, done(toggle_style(&f.c, .Bold))) {return false}
	if !testing.expect(t, done(set_block_align(&f.c, .Center))) {return false}
	cv: drawing.Canvas_Doc
	if !testing.expect(t, drawing.canvas_init(&cv, 1, "c") == .None) {return false}
	defer drawing.canvas_destroy(&cv)
	_, serr := drawing.add_shape(&cv, drawing.Line{{0, 0}, {1, 1}}, {})
	if !testing.expect(t, serr == .None) {return false}
	if !testing.expect(t, append_canvas(&f.c, &cv) == .None) {return false}
	if cfg.text_top {
		cursor(&f.c, 0)
		if !testing.expect(t, done(insert(&f.c, "Q"))) {return false}
		if cfg.redo {
			if !testing.expect(t, done(insert(&f.c, "R"))) {return false}
		}
	}
	if cfg.redo {
		if !testing.expect(t, done(undo(&f.c))) {return false}
	}
	// The preceding undo normally leaves a free slot. Move the entries
	// into an exact-capacity array to exercise redo's reserve failure.
	if cfg.redo && !cfg.text_top {
		count := len(f.c.undos)
		tight, err := make([dynamic]Rich_Entry, count, count, a)
		if !testing.expect(t, err == nil) {return false}
		copy(tight[:], f.c.undos[:])
		delete(f.c.undos)
		f.c.undos = tight
	}
	set_selection(&f.c, document.Selection{1, 4})
	return true
}

// Everything observable through the public API plus the saved JSON.
own_digest :: proc(c: ^Rich_Commands) -> string {
	enc: codec.Encoded
	defer codec.encoded_destroy(&enc)
	pe := to_json(c, &enc)
	b := strings.builder_make()
	defer strings.builder_destroy(&b)
	fmt.sbprintf(
		&b,
		"%q|%v|%v|%v|%v|%v|%v|%v|%v|%v|",
		text(c),
		selection(c),
		c.mark,
		revision(c),
		history(c),
		spans(c),
		blocks(c),
		elements(c),
		next_id(c),
		pe.code,
	)
	for &item in canvases(c) {
		fmt.sbprintf(&b, "[%d %q %v %d]", item.id, item.title, item.camera, len(drawing.shapes(&item)))
	}
	strings.write_string(&b, codec.json(&enc))
	return strings.clone(strings.to_string(b))
}

// Digest now, then after each undo until none, then after each redo until none.
own_walk :: proc(c: ^Rich_Commands) -> [dynamic]string {
	out := make([dynamic]string)
	append(&out, own_digest(c))
	for _ in 0 ..< 64 {
		a, e := undo(c)
		if !a || e != .None {break}
		append(&out, own_digest(c))
	}
	for _ in 0 ..< 64 {
		a, e := redo(c)
		if !a || e != .None {break}
		append(&out, own_digest(c))
	}
	return out
}

own_walk_free :: proc(w: [dynamic]string) {
	for item in w {
		delete(item)
	}
	delete(w)
}

own_walks_equal :: proc(a, b: [dynamic]string) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

// Pristine twin comparison: both controllers must walk identically.
// `deep` demands a nonvacuous walk (at least one undo step); ops that reset
// history, like load_json, compare their single digest instead.
own_same_future :: proc(t: ^testing.T, name: string, ordinal: int, what: string, a, b: ^Rich_Commands, deep: bool) {
	wa := own_walk(a)
	wb := own_walk(b)
	testing.expectf(t, !deep || len(wa) > 1, "%s ordinal %d: %s: walk is vacuous", name, ordinal, what)
	testing.expectf(t, own_walks_equal(wa, wb), "%s ordinal %d: %s: undo/redo futures differ", name, ordinal, what)
	own_walk_free(wa)
	own_walk_free(wb)
}

// own_sweep injects one allocation failure at each ordinal of `op`. At every
// failing ordinal it checks (1) the complete pre-state and borrowed pointers,
// (2) that the future undo and redo walk equals a pristine twin's, and on a
// second fixture (3) that the retried op succeeds and its walk equals a twin
// that applied the op without injection.
own_sweep :: proc(t: ^testing.T, name: string, cfg: Cfg, op: proc(f: ^Fixture) -> bool, expect_walk := true) {
	finished := false
	failures := 0
	for ordinal in 1 ..= 300 {
		f, p: Fixture
		if !own_make(t, &f, cfg) || !own_make(t, &p, cfg) {
			fixture_destroy(&f)
			fixture_destroy(&p)
			return
		}
		snap := snap_of(&f.c)
		f.fs.fail_at = f.fs.count + ordinal
		ok := op(&f)
		f.fs.fail_at = 0
		if ok {
			finished = true
			testing.expectf(t, op(&p), "%s: twin op failed", name)
			own_same_future(t, name, ordinal, "success", &f.c, &p.c, expect_walk)
		} else {
			failures += 1
			testing.expectf(t, snap_same(snap, &f.c), "%s ordinal %d: state or borrowed pointers changed", name, ordinal)
			own_same_future(t, name, ordinal, "failure", &f.c, &p.c, expect_walk)
		}
		delete(snap.body)
		fixture_destroy(&f)
		fixture_destroy(&p)
		if ok {
			break
		}
		// Failure followed by a successful retry on a fresh pair.
		g, q: Fixture
		if !own_make(t, &g, cfg) || !own_make(t, &q, cfg) {
			fixture_destroy(&g)
			fixture_destroy(&q)
			return
		}
		g.fs.fail_at = g.fs.count + ordinal
		first := op(&g)
		g.fs.fail_at = 0
		testing.expectf(t, !first, "%s ordinal %d: injected failure is not deterministic", name, ordinal)
		testing.expectf(t, op(&g), "%s ordinal %d: retry failed", name, ordinal)
		testing.expectf(t, op(&q), "%s ordinal %d: twin op failed", name, ordinal)
		own_same_future(t, name, ordinal, "retry", &g.c, &q.c, expect_walk)
		fixture_destroy(&g)
		fixture_destroy(&q)
	}
	testing.expectf(t, finished, "%s never succeeded", name)
	testing.expectf(t, failures > 0, "%s injected no failure", name)
}

// ---------------------------------------------------------------------------
// Operations under sweep

own_op_insert :: proc(f: ^Fixture) -> bool {
	a, e := insert(&f.c, "X\nY日")
	return a && e == .None
}

own_op_edit :: proc(f: ^Fixture) -> bool {
	a, e := edit(&f.c, document.Edit{1, 4, "zz"}, document.selection_cursor(2), .Input_Paste)
	return a && e == .None
}

own_op_element :: proc(f: ^Fixture) -> bool {
	a, e := insert_element(&f.c, rich.Canvas{9, "新"})
	return a && e == .None
}

own_op_toggle :: proc(f: ^Fixture) -> bool {
	a, e := toggle_style(&f.c, .Italic)
	return a && e == .None
}

own_op_align :: proc(f: ^Fixture) -> bool {
	a, e := set_block_align(&f.c, .Justify)
	return a && e == .None
}

own_op_ime_mark :: proc(f: ^Fixture) -> bool {
	a, e := replace_ime(&f.c, Optional_Range{true, {1, 2}}, "猫😀", .Mark, Optional_Range{true, {1, 3}})
	return a && e == .None
}

own_op_ime_commit :: proc(f: ^Fixture) -> bool {
	a, e := replace_ime(&f.c, {}, "犬😀", .Commit)
	return a && e == .None
}

own_op_undo :: proc(f: ^Fixture) -> bool {
	a, e := undo(&f.c)
	return a && e == .None
}

own_op_redo :: proc(f: ^Fixture) -> bool {
	a, e := redo(&f.c)
	return a && e == .None
}

own_op_append_self :: proc(f: ^Fixture) -> bool {
	return append_canvas(&f.c, &canvases(&f.c)[0]) == .None
}

own_op_load :: proc(f: ^Fixture) -> bool {
	return load_json(&f.c, MIN_LOAD_DOC).code == .None
}

@(test)
test_own_text_and_format_undo_redo_sweeps :: proc(t: ^testing.T) {
	// Format top: only the store image swaps. Text top: document_init,
	// reserve and the core history transfer are all injected.
	own_sweep(t, "undo(format)", Cfg{}, own_op_undo)
	own_sweep(t, "undo(text)", Cfg{text_top = true}, own_op_undo)
	own_sweep(t, "redo(format)", Cfg{redo = true}, own_op_redo)
	own_sweep(t, "redo(text)", Cfg{text_top = true, redo = true}, own_op_redo)
}

@(test)
test_own_branch_sweeps_over_nonempty_redo :: proc(t: ^testing.T) {
	branch := Cfg{text_top = true, redo = true}
	own_sweep(t, "branch insert", branch, own_op_insert)
	own_sweep(t, "branch edit", branch, own_op_edit)
	own_sweep(t, "branch insert_element", branch, own_op_element)
	own_sweep(t, "branch ime mark", branch, own_op_ime_mark)
	own_sweep(t, "branch ime commit", branch, own_op_ime_commit)
	// Formatting also clears the (here Format-only) rich redo.
	own_sweep(t, "branch toggle", branch, own_op_toggle)
	own_sweep(t, "branch align", branch, own_op_align)
	own_sweep(t, "format-branch toggle", Cfg{redo = true}, own_op_toggle)
	own_sweep(t, "format-branch align", Cfg{redo = true}, own_op_align)
}

@(test)
test_own_branch_success_discards_redo_and_core_redo_stays_stale_for_format :: proc(t: ^testing.T) {
	// Text branch: rich redo and core redo are both gone after the push.
	f: Fixture
	if !own_make(t, &f, Cfg{text_top = true, redo = true}) {
		fixture_destroy(&f)
		return
	}
	defer fixture_destroy(&f)
	before := history(&f.c)
	testing.expect(t, before.redo == 1 && before.redo_text == 1 && before.core_redo == 1)
	testing.expect(t, own_op_insert(&f))
	after := history(&f.c)
	testing.expect(t, after.redo == 0 && after.core_redo == 0 && after.undo == before.undo + 1)
	testing.expect(t, !done(redo(&f.c)))
	// Format branch: rich redo is gone but the stale core redo stays inaccessible.
	g: Fixture
	if !own_make(t, &g, Cfg{text_top = true, redo = true}) {
		fixture_destroy(&g)
		return
	}
	defer fixture_destroy(&g)
	testing.expect(t, own_op_toggle(&g))
	h := history(&g.c)
	testing.expect(t, h.redo == 0 && h.redo_text == 0 && h.core_redo == 1)
	testing.expect(t, !done(redo(&g.c)))
}

@(test)
test_own_canvas_append_and_load_sweeps_recover_fully :: proc(t: ^testing.T) {
	branch := Cfg{text_top = true, redo = true}
	own_sweep(t, "append_canvas(self-aliased)", branch, own_op_append_self)
	own_sweep(t, "load_json", branch, own_op_load, expect_walk = false)
}

// ---------------------------------------------------------------------------
// init sweeps (nil store and supplied store)

@(test)
test_own_init_sweeps_leave_zero_destination_and_recover :: proc(t: ^testing.T) {
	donor: Rich_Commands
	if !setup(t, &donor, "ab日") {return}
	defer destroy(&donor)
	cursor(&donor, 1)
	testing.expect(t, done(insert_element(&donor, rich.Video{src = "v", poster = some("p"), duration_ms = 5})))
	cursor(&donor, 0)
	testing.expect(t, done(insert_element(&donor, rich.Image{"絵.png", "図"})))
	set_selection(&donor, document.Selection{0, 4})
	testing.expect(t, done(toggle_style(&donor, .Bold)))
	testing.expect(t, done(set_block_align(&donor, .Right)))
	donor_spans := len(spans(&donor))
	donor_elements := len(elements(&donor))
	donor_next := next_id(&donor)
	testing.expect(t, donor_spans == 1 && donor_elements == 2 && donor_next == 3)

	for variant in 0 ..< 2 {
		supplied: ^rich.Rich_Store = nil if variant == 0 else &donor.store
		body := "plain\ntext" if variant == 0 else text(&donor) // borrowed from the donor
		finished := false
		failures := 0
		for ordinal in 1 ..= 100 {
			fs := Fail_State {
				backing = context.allocator,
				fail_at = ordinal,
			}
			c: Rich_Commands
			err := init(&c, body, supplied, fail_allocator(&fs))
			fs.fail_at = 0
			if err != .None {
				failures += 1
				testing.expectf(t, err == .Out_Of_Memory, "variant %d ordinal %d: %v", variant, ordinal, err)
				testing.expectf(t, mem.check_zero_ptr(&c, size_of(c)), "variant %d ordinal %d: destination not zero", variant, ordinal)
				testing.expect(t, len(spans(&donor)) == donor_spans && next_id(&donor) == donor_next)
				// destroy of the untouched zero destination is a no-op
				destroy(&c)
				// the same call now succeeds
				testing.expect_value(t, init(&c, body, supplied, fail_allocator(&fs)), Error.None)
			} else {
				finished = true
			}
			testing.expect(t, c.ready && text(&c) == body)
			if variant == 1 {
				testing.expect(t, len(spans(&c)) == donor_spans && len(elements(&c)) == donor_elements)
				testing.expect(t, next_id(&c) == donor_next && blocks(&c)[0] == blocks(&donor)[0])
				testing.expect(t, spans(&c)[0] == spans(&donor)[0])
				// deep clone: distinct media storage, nested strings included
				mine, mine_ok := elements(&c)[1].media.(rich.Image)
				theirs, theirs_ok := elements(&donor)[1].media.(rich.Image)
				testing.expect(t, mine_ok && theirs_ok && mine == theirs && raw_data(mine.src) != raw_data(theirs.src))
				mine_video, mv_ok := elements(&c)[0].media.(rich.Video)
				theirs_video, tv_ok := elements(&donor)[0].media.(rich.Video)
				testing.expect(t, mv_ok && tv_ok && mine_video.src == theirs_video.src)
				testing.expect(t, mine_video.poster.present && raw_data(mine_video.poster.value) != raw_data(theirs_video.poster.value))
				testing.expect(t, history(&c) == History_State{})
				// mutating the clone leaves the donor alone
				cursor(&c, 0)
				testing.expect(t, done(insert(&c, "Z")))
				testing.expect(t, len(elements(&donor)) == donor_elements && spans(&donor)[0].from == 0)
				testing.expect(t, history(&c).undo == 1 && done(undo(&c)) && text(&c) == body)
			} else {
				testing.expect(t, next_id(&c) == 1 && len(spans(&c)) == 0 && len(elements(&c)) == 0)
				testing.expect(t, history(&c) == History_State{})
			}
			destroy(&c)
			destroy(&c)
			if finished {
				break
			}
		}
		testing.expectf(t, finished, "variant %d never succeeded", variant)
		testing.expectf(t, failures > 0, "variant %d injected no failure", variant)
	}

	// An incompatible store is rejected without touching the destination.
	bad: Rich_Commands
	testing.expect_value(t, init(&bad, "shorter", &donor.store), Error.Invalid_Data)
	testing.expect(t, mem.check_zero_ptr(&bad, size_of(bad)))
}

// ---------------------------------------------------------------------------
// to_json over a live and a zero destination

@(test)
test_own_to_json_destination_survives_every_failure :: proc(t: ^testing.T) {
	for live in ([?]bool{false, true}) {
		finished := false
		failures := 0
		for ordinal in 1 ..= 200 {
			f: Fixture
			if !own_make(t, &f, Cfg{text_top = true, redo = true}) {
				fixture_destroy(&f)
				return
			}
			old_bytes: string
			old_ptr: [^]u8
			if live {
				// An earlier, different save held by the caller.
				testing.expect(t, to_json(&f.c, &f.enc).code == .None)
				old_bytes = strings.clone(codec.json(&f.enc))
				old_ptr = raw_data(codec.json(&f.enc))
			}
			cursor(&f.c, 0)
			testing.expect(t, done(insert(&f.c, "Z")))
			expected: codec.Encoded
			testing.expect(t, to_json(&f.c, &expected).code == .None)
			snap := snap_of(&f.c)
			f.fs.fail_at = f.fs.count + ordinal
			pe := to_json(&f.c, &f.enc, fail_allocator(&f.fs))
			f.fs.fail_at = 0
			if pe.code != .None {
				failures += 1
				testing.expectf(t, pe.code != .None, "live=%v ordinal %d: %v", live, ordinal, pe.code)
				testing.expectf(t, snap_same(snap, &f.c), "live=%v ordinal %d: controller changed", live, ordinal)
				if live {
					testing.expectf(t, f.enc.ready && raw_data(codec.json(&f.enc)) == old_ptr, "live ordinal %d: destination pointer changed", ordinal)
					testing.expectf(t, codec.json(&f.enc) == old_bytes, "live ordinal %d: destination bytes changed", ordinal)
				} else {
					testing.expectf(t, !f.enc.ready && len(f.enc.bytes) == 0, "zero ordinal %d: destination not zero", ordinal)
				}
				retry := to_json(&f.c, &f.enc, fail_allocator(&f.fs))
				testing.expectf(t, retry.code == .None, "live=%v ordinal %d: retry %v", live, ordinal, retry.code)
				testing.expect(t, codec.json(&f.enc) == codec.json(&expected))
				testing.expect(t, !live || codec.json(&f.enc) != old_bytes)
			} else {
				finished = true
				testing.expect(t, codec.json(&f.enc) == codec.json(&expected))
				testing.expect(t, !live || codec.json(&f.enc) != old_bytes)
			}
			// The saved bytes outlive controller mutation and destruction.
			destroy(&f.c)
			testing.expect(t, codec.json(&f.enc) == codec.json(&expected))
			delete(snap.body)
			delete(old_bytes)
			codec.encoded_destroy(&expected)
			fixture_destroy(&f)
			if finished {
				break
			}
		}
		testing.expectf(t, finished, "live=%v never succeeded", live)
		testing.expectf(t, failures > 0, "live=%v injected no failure", live)
	}
}

// ---------------------------------------------------------------------------
// Aliased and borrowed inputs

@(test)
test_own_append_canvas_self_alias_and_growth :: proc(t: ^testing.T) {
	c: Rich_Commands
	if !setup(t, &c, "z") {return}
	defer destroy(&c)
	cv: drawing.Canvas_Doc
	testing.expect(t, drawing.canvas_init(&cv, 3, "日😀") == .None)
	defer drawing.canvas_destroy(&cv)
	cv.camera = drawing.Canvas_Camera{2, -3, 4}
	_, serr := drawing.add_shape(&cv, drawing.Line{{0, 0}, {5, 5}}, {})
	testing.expect(t, serr == .None)
	testing.expect(t, append_canvas(&c, &cv) == .None)
	// Append the live pool row to itself until the pool must reallocate; the
	// source row moves while the copy is being made from it.
	for i in 1 ..= 9 {
		src := &canvases(&c)[len(canvases(&c)) - 1]
		testing.expect(t, append_canvas(&c, src) == .None)
		pool := canvases(&c)
		testing.expect_value(t, len(pool), i + 1)
		last, prev := &pool[len(pool) - 1], &pool[len(pool) - 2]
		testing.expect(t, last.id == 3 && last.title == "日😀" && last.camera == drawing.Canvas_Camera{2, -3, 4})
		testing.expect(t, raw_data(last.title) != raw_data(prev.title))
		shapes := drawing.shapes(last)
		testing.expect(t, len(shapes) == 1)
		if len(shapes) == 1 {
			line, is_line := shapes[0].kind.(drawing.Line)
			testing.expect(t, is_line && line == drawing.Line{{0, 0}, {5, 5}})
			testing.expect(t, raw_data(shapes) != raw_data(drawing.shapes(prev)))
		}
	}
	// Repeated IDs stay in the pool but are not saved while unreferenced.
	n, _ := saved_canvases(t, &c)
	testing.expect_value(t, n, 0)
	testing.expect_value(t, len(canvases(&c)), 10)
}

@(test)
test_own_load_json_aliases_live_text_and_media :: proc(t: ^testing.T) {
	// The input is the controller's own text.
	c: Rich_Commands
	if !setup(t, &c, MIN_LOAD_DOC) {return}
	testing.expect(t, load_json(&c, text(&c)).code == .None)
	testing.expect(t, text(&c) == "日本\n" && len(canvases(&c)) == 1 && canvases(&c)[0].id == 4)
	testing.expect(t, revision(&c) == 0 && history(&c) == History_State{})
	destroy(&c)

	// A failing aliased load leaves the live text, its pointer and the state.
	if !setup(t, &c, BAD_SPAN_DOC) {return}
	set_selection(&c, document.Selection{2, 5})
	snap := snap_of(&c)
	testing.expect(t, load_json(&c, text(&c)).code == .Invalid_Data)
	testing.expect(t, snap_same(snap, &c) && text(&c) == BAD_SPAN_DOC)
	delete(snap.body)
	destroy(&c)

	// The input is a string owned by a live store row that the load retires.
	if !setup(t, &c, "x") {return}
	defer destroy(&c)
	testing.expect(t, done(insert_element(&c, rich.Custom{"k", MIN_LOAD_DOC})))
	custom, is_custom := elements(&c)[0].media.(rich.Custom)
	testing.expect(t, is_custom && custom.payload == MIN_LOAD_DOC)
	testing.expect(t, load_json(&c, custom.payload).code == .None)
	testing.expect(t, text(&c) == "日本\n" && len(elements(&c)) == 0 && len(canvases(&c)) == 1)
}

@(test)
test_own_load_json_aliased_input_survives_every_failure :: proc(t: ^testing.T) {
	finished := false
	failures := 0
	for ordinal in 1 ..= 200 {
		fs := Fail_State {
			backing = context.allocator,
		}
		c: Rich_Commands
		if !setup(t, &c, MIN_LOAD_DOC, fail_allocator(&fs)) {return}
		set_selection(&c, document.Selection{1, 3})
		snap := snap_of(&c)
		fs.fail_at = fs.count + ordinal
		pe := load_json(&c, text(&c))
		fs.fail_at = 0
		if pe.code != .None {
			failures += 1
			testing.expectf(t, snap_same(snap, &c) && text(&c) == MIN_LOAD_DOC, "ordinal %d: changed", ordinal)
			testing.expect(t, load_json(&c, text(&c)).code == .None)
		} else {
			finished = true
		}
		testing.expect(t, text(&c) == "日本\n" && len(canvases(&c)) == 1)
		delete(snap.body)
		destroy(&c)
		if finished {
			break
		}
	}
	testing.expect(t, finished && failures > 0)
}

@(test)
test_own_insert_element_and_ime_alias_live_text :: proc(t: ^testing.T) {
	c: Rich_Commands
	if !setup(t, &c, "abcdef") {return}
	defer destroy(&c)
	// Media strings are views of the document text that the edit retires.
	set_selection(&c, document.Selection{0, 6})
	body := text(&c)
	testing.expect(t, done(insert_element(&c, rich.Image{src = body[0:3], alt = body[3:6]})))
	img, is_img := elements(&c)[0].media.(rich.Image)
	testing.expect(t, is_img && img.src == "abc" && img.alt == "def" && text(&c) == rich.PLACEHOLDER)
	testing.expect(t, raw_data(img.src) != raw_data(text(&c)))
	testing.expect(t, done(undo(&c)) && text(&c) == "abcdef" && len(elements(&c)) == 0)
	testing.expect(t, done(redo(&c)) && elements(&c)[0].media == rich.Media_Kind(rich.Image{"abc", "def"}))

	// replace_ime with a value that is a borrowed slice of the text it replaces.
	d: Rich_Commands
	if !setup(t, &d, "abc日😀") {return}
	defer destroy(&d)
	value, actual := text_for_range(&d, UTF16_Range{1, 4})
	testing.expect(t, value == "bc日" && actual == UTF16_Range{1, 4})
	testing.expect(t, done(replace_ime(&d, Optional_Range{true, {0, 2}}, value, .Mark, Optional_Range{true, {1, 2}})))
	testing.expect_value(t, text(&d), "bc日c日😀")
	testing.expect(t, marked_text_range(&d) == Optional_Range{true, {0, 3}})
	testing.expect(t, selection(&d) == document.Selection{1, 2})
	testing.expect(t, done(undo(&d)) && text(&d) == "abc日😀")
	// The raw mark (bytes 0..5) now cuts inside 日 and floors to unit 3.
	testing.expect(t, marked_text_range(&d) == Optional_Range{true, {0, 3}})
}

// ---------------------------------------------------------------------------
// Duplicate and exhausted IDs

DUP_SHAPES_DOC :: `{"format":"emaki-doc-v1","docFormat":"rich","language":null,"text":"ab","spans":[],"blocks":[],"elements":[],"canvases":[{"camera":{"panX":0,"panY":0,"zoom":1},"id":1,"shapes":[{"fill":null,"id":3,"kind":{"a":{"x":0,"y":0},"b":{"x":1,"y":1},"kind":"rect"},"stroke":{"a":1,"b":0,"g":0,"r":0},"strokeWidth":1},{"fill":null,"id":3,"kind":{"a":{"x":0,"y":0},"b":{"x":2,"y":2},"kind":"line"},"stroke":{"a":1,"b":0,"g":0,"r":0},"strokeWidth":1}],"title":"t"}]}`
MAX_SHAPE_DOC :: `{"format":"emaki-doc-v1","docFormat":"rich","language":null,"text":"ab","spans":[],"blocks":[],"elements":[],"canvases":[{"camera":{"panX":0,"panY":0,"zoom":1},"id":1,"shapes":[{"fill":null,"id":18446744073709551615,"kind":{"a":{"x":0,"y":0},"b":{"x":1,"y":1},"kind":"rect"},"stroke":{"a":1,"b":0,"g":0,"r":0},"strokeWidth":1}],"title":"t"}]}`
DUP_ELEMENTS_DOC :: `{"format":"emaki-doc-v1","docFormat":"rich","language":null,"text":"￼￼","spans":[],"blocks":[],"elements":[{"anchor":0,"display":"inline","id":1,"media":{"alt":"","kind":"image","src":""},"metrics":{"ascent":0,"height":1,"width":1}},{"anchor":3,"display":"inline","id":1,"media":{"alt":"","kind":"image","src":""},"metrics":{"ascent":0,"height":1,"width":1}}],"canvases":[]}`
NEAR_MAX_ELEMENT_DOC :: `{"format":"emaki-doc-v1","docFormat":"rich","language":null,"text":"￼","spans":[],"blocks":[],"elements":[{"anchor":0,"display":"inline","id":18446744073709551614,"media":{"alt":"","kind":"image","src":""},"metrics":{"ascent":0,"height":1,"width":1}}],"canvases":[]}`
MAX_ELEMENT_DOC :: `{"format":"emaki-doc-v1","docFormat":"rich","language":null,"text":"￼","spans":[],"blocks":[],"elements":[{"anchor":0,"display":"inline","id":18446744073709551615,"media":{"alt":"","kind":"image","src":""},"metrics":{"ascent":0,"height":1,"width":1}}],"canvases":[]}`

@(test)
test_own_load_rejects_duplicate_and_exhausted_ids_atomically :: proc(t: ^testing.T) {
	c: Rich_Commands
	if !setup(t, &c, "keep") {return}
	defer destroy(&c)
	testing.expect(t, done(insert(&c, "!")))
	snap := snap_of(&c)
	defer delete(snap.body)

	// Rust: CanvasDoc::restore -> DuplicateId(3); from_json "duplicate element
	// id"; "element id space exhausted"; RestoreError::IdSpaceExhausted.
	pe := load_json(&c, DUP_SHAPES_DOC)
	testing.expect(t, pe.code == .Schema && pe.duplicate_id == 3)
	testing.expect(t, snap_same(snap, &c))
	pe = load_json(&c, DUP_ELEMENTS_DOC)
	testing.expect(t, pe.code == .Schema)
	testing.expect(t, snap_same(snap, &c))
	pe = load_json(&c, MAX_ELEMENT_DOC)
	testing.expect(t, pe.code == .Schema)
	testing.expect(t, snap_same(snap, &c))
	pe = load_json(&c, MAX_SHAPE_DOC)
	testing.expect(t, pe.code == .Schema)
	testing.expect(t, snap_same(snap, &c))
	testing.expect(t, done(undo(&c)) && text(&c) == "keep")
}

@(test)
test_own_exhausted_element_ids_reject_insert_element_without_change :: proc(t: ^testing.T) {
	c: Rich_Commands
	if !setup(t, &c, "x") {return}
	defer destroy(&c)
	// The largest loadable ID leaves next_id == max(u64): no ID remains. Rust
	// would overflow `next_id += 1` here; Odin rejects before mutating.
	testing.expect(t, load_json(&c, NEAR_MAX_ELEMENT_DOC).code == .None)
	testing.expect(t, next_id(&c) == max(u64) && len(elements(&c)) == 1 && anchors_ok(&c))
	testing.expect(t, done(insert(&c, "ab")))
	cursor(&c, 0)
	snap := snap_of(&c)
	defer delete(snap.body)
	a, e := insert_element(&c, rich.Image{"s", "a"})
	testing.expect(t, !a && e == .Id_Exhausted)
	testing.expect(t, snap_same(snap, &c))
	// Selection deletion is also not applied by the failed command.
	set_selection(&c, document.Selection{0, 2})
	snap2 := snap_of(&c)
	defer delete(snap2.body)
	a, e = insert_element(&c, rich.Image{"s", "a"})
	testing.expect(t, !a && e == .Id_Exhausted && snap_same(snap2, &c))
	// Everything else still works, including undo of the earlier insert.
	testing.expect(t, done(toggle_style(&c, .Bold)))
	testing.expect(t, done(set_block_align(&c, .Center)))
	testing.expect(t, done(undo(&c)) && done(undo(&c)) && done(undo(&c)))
	testing.expect(t, text(&c) == rich.PLACEHOLDER && next_id(&c) == max(u64))

	// A supplied store with the same exhausted counter behaves identically.
	d: Rich_Commands
	testing.expect_value(t, init(&d, text(&c), &c.store), Error.None)
	defer destroy(&d)
	testing.expect(t, next_id(&d) == max(u64))
	a, e = insert_element(&d, rich.Image{"s", "a"})
	testing.expect(t, !a && e == .Id_Exhausted && history(&d) == History_State{})
	testing.expect(t, done(insert(&d, "k")))
}

// ---------------------------------------------------------------------------
// Revision ceiling (Rust has none: an exhausted u64 revision is unreachable)

@(test)
test_own_revision_ceiling_rejects_text_commands_and_keeps_state :: proc(t: ^testing.T) {
	c: Rich_Commands
	if !setup(t, &c, "abc日") {return}
	defer destroy(&c)
	testing.expect(t, done(insert(&c, "x")))
	testing.expect(t, done(insert(&c, "y")))
	testing.expect(t, done(replace_ime(&c, {}, "m", .Mark)))
	set_selection(&c, document.Selection{0, 3})
	testing.expect(t, done(toggle_style(&c, .Bold)))
	c.revision = max(u64)
	snap := snap_of(&c)
	defer delete(snap.body)

	a, e := insert(&c, "z")
	testing.expect(t, !a && e == .Overflow && snap_same(snap, &c))
	// Even a valid empty edit would advance the revision.
	a, e = edit(&c, document.Edit{0, 0, ""}, document.selection_cursor(1), .Input_Type)
	testing.expect(t, !a && e == .Overflow && snap_same(snap, &c))
	a, e = insert_element(&c, rich.Image{"s", "a"})
	testing.expect(t, !a && e == .Overflow && snap_same(snap, &c))
	a, e = replace_ime(&c, {}, "q", .Commit)
	testing.expect(t, !a && e == .Overflow && snap_same(snap, &c))
	// Commands that never touch the revision remain available. The newest
	// entry is a Format, so undo of it does not need a revision.
	testing.expect(t, done(undo(&c)))
	testing.expect(t, revision(&c) == max(u64))
	// The next entry is Text: undo would need revision + 1.
	hist := history(&c)
	body := strings.clone(text(&c))
	defer delete(body)
	a, e = undo(&c)
	testing.expect(t, !a && e == .Overflow)
	testing.expect(t, history(&c) == hist && text(&c) == body && revision(&c) == max(u64))
	// Redo of the Format entry still works; the stacks were not disturbed.
	testing.expect(t, done(redo(&c)))
	testing.expect(t, done(undo(&c)))
	// One step below the ceiling the last increment succeeds exactly once.
	c.revision = max(u64) - 1
	testing.expect(t, done(undo(&c)))
	testing.expect(t, revision(&c) == max(u64) && text(&c) == "xyabc日" && history(&c).redo == 2)
	a, e = redo(&c)
	testing.expect(t, !a && e == .Overflow && revision(&c) == max(u64))
	c.revision = 7
	testing.expect(t, done(redo(&c)) && revision(&c) == 8 && text(&c) == "xymabc日")
}

// ---------------------------------------------------------------------------
// Unreferenced canvases on load (Rust load_json keeps every decoded canvas)

UNREF_DOC :: `{"format":"emaki-doc-v1","docFormat":"rich","language":null,"text":"a￼b","spans":[],"blocks":[],"elements":[{"anchor":1,"display":"block","id":1,"media":{"canvasId":5,"kind":"canvas","title":"T"},"metrics":{"ascent":0,"height":1,"width":1}}],"canvases":[{"camera":{"panX":0,"panY":0,"zoom":1},"id":99,"shapes":[],"title":"unreferenced"},{"camera":{"panX":1,"panY":2,"zoom":3},"id":5,"shapes":[],"title":"T"}]}`
ONLY_UNREF_DOC :: `{"format":"emaki-doc-v1","docFormat":"rich","language":null,"text":"ab","spans":[],"blocks":[],"elements":[],"canvases":[{"camera":{"panX":0,"panY":0,"zoom":1},"id":99,"shapes":[],"title":"unreferenced"}]}`

@(test)
test_own_load_keeps_unreferenced_canvases_and_save_filters_them :: proc(t: ^testing.T) {
	c: Rich_Commands
	if !setup(t, &c, "old") {return}
	defer destroy(&c)
	testing.expect(t, load_json(&c, ONLY_UNREF_DOC).code == .None)
	testing.expect(t, len(canvases(&c)) == 1 && canvases(&c)[0].id == 99 && canvases(&c)[0].title == "unreferenced")
	n, first := saved_canvases(t, &c)
	testing.expect_value(t, n, 0)
	testing.expect_value(t, len(canvases(&c)), 1)

	// Referenced and unreferenced rows load in document order; save keeps one.
	testing.expect(t, load_json(&c, UNREF_DOC).code == .None)
	testing.expect(t, anchors_ok(&c) && len(elements(&c)) == 1)
	pool := canvases(&c)
	testing.expect(t, len(pool) == 2 && pool[0].id == 99 && pool[1].id == 5)
	testing.expect(t, pool[1].camera == drawing.Canvas_Camera{1, 2, 3})
	n, first = saved_canvases(t, &c)
	testing.expect(t, n == 1 && first == 5)
	// Deleting the anchor drops the saved row but never purges the pool;
	// undo brings the row back to the output.
	select_all(&c)
	testing.expect(t, done(insert(&c, "")))
	n, _ = saved_canvases(t, &c)
	testing.expect_value(t, n, 0)
	testing.expect_value(t, len(canvases(&c)), 2)
	testing.expect(t, done(undo(&c)))
	n, first = saved_canvases(t, &c)
	testing.expect(t, n == 1 && first == 5 && len(canvases(&c)) == 2)

	// The saved output of an unreferenced-only document drops that row on reload.
	d: Rich_Commands
	if !setup(t, &d, "") {return}
	defer destroy(&d)
	enc: codec.Encoded
	defer codec.encoded_destroy(&enc)
	testing.expect(t, load_json(&d, ONLY_UNREF_DOC).code == .None)
	testing.expect(t, to_json(&d, &enc).code == .None)
	testing.expect(t, load_json(&d, codec.json(&enc)).code == .None)
	testing.expect(t, len(canvases(&d)) == 0 && text(&d) == "ab")
}

// ---------------------------------------------------------------------------
// Inclusive spans and field preservation

INCL_DOC :: `{"format":"emaki-doc-v1","docFormat":"rich","language":null,"text":"abcd","spans":[{"bold":true,"color":null,"fontSize":null,"from":1,"highlight":null,"inclusive":true,"italic":null,"strike":null,"to":3,"underline":null}],"blocks":[],"elements":[],"canvases":[]}`
EXCL_DOC :: `{"format":"emaki-doc-v1","docFormat":"rich","language":null,"text":"abcd","spans":[{"bold":true,"color":null,"fontSize":null,"from":1,"highlight":null,"inclusive":false,"italic":null,"strike":null,"to":3,"underline":null}],"blocks":[],"elements":[],"canvases":[]}`

@(test)
test_own_inclusive_span_grows_at_end_only :: proc(t: ^testing.T) {
	// Rust RichSpan::map_through: start After, end After when inclusive else
	// Before. An insertion at the old end therefore grows only inclusive spans.
	for inclusive in ([?]bool{true, false}) {
		c: Rich_Commands
		if !setup(t, &c, "") {return}
		doc := INCL_DOC if inclusive else EXCL_DOC
		testing.expect(t, load_json(&c, doc).code == .None)
		original := spans(&c)[0]
		testing.expect(t, original.inclusive == inclusive && original.from == 1 && original.to == 3)
		end := uint(4) if inclusive else uint(3)
		cursor(&c, 3)
		testing.expect(t, done(insert(&c, "X")))
		testing.expect(t, text(&c) == "abcXd" && len(spans(&c)) == 1)
		testing.expectf(t, spans(&c)[0].from == 1 && spans(&c)[0].to == end, "inclusive=%v %v", inclusive, spans(&c)[0])
		// An insertion at the start moves the start After and shifts the end.
		cursor(&c, 1)
		testing.expect(t, done(insert(&c, "Y")))
		testing.expect(t, spans(&c)[0].from == 2 && spans(&c)[0].to == end + 1)
		// The same mapping through an IME replacement at the old end.
		testing.expect(t, done(replace_ime(&c, Optional_Range{true, {end + 1, end + 1}}, "日", .Commit)))
		grown := end + 1 + 3 if inclusive else end + 1
		testing.expectf(t, spans(&c)[0].to == grown, "inclusive=%v ime end %v", inclusive, spans(&c)[0])
		// Undo restores the original row exactly, flag included.
		testing.expect(t, done(undo(&c)) && done(undo(&c)) && done(undo(&c)))
		testing.expect(t, spans(&c)[0] == original && text(&c) == "abcd")
		testing.expect(t, done(redo(&c)) && done(redo(&c)) && done(redo(&c)))
		testing.expect(t, spans(&c)[0].to == grown && spans(&c)[0].inclusive == inclusive)
		destroy(&c)
	}
}

COLOR_DOC :: `{"format":"emaki-doc-v1","docFormat":"rich","language":null,"text":"abcdef","spans":[{"bold":null,"color":{"a":1,"b":0,"g":0,"r":1},"fontSize":20,"from":0,"highlight":{"a":1,"b":1,"g":0,"r":0},"inclusive":false,"italic":null,"strike":null,"to":6,"underline":null}],"blocks":[],"elements":[],"canvases":[]}`
BLOCK_DOC :: `{"format":"emaki-doc-v1","docFormat":"rich","language":null,"text":"ab\ncd","spans":[],"blocks":[{"align":"left","background":{"a":1,"b":1,"g":0,"r":0},"headingLevel":2,"indent":4,"line":1,"spaceAfter":3,"spaceBefore":2}],"elements":[],"canvases":[]}`

@(test)
test_own_toggle_style_preserves_other_spans_and_attributes :: proc(t: ^testing.T) {
	// Rust toggle_style only pushes a new span carrying the negated flag.
	c: Rich_Commands
	if !setup(t, &c, "") {return}
	defer destroy(&c)
	testing.expect(t, load_json(&c, COLOR_DOC).code == .None)
	base := spans(&c)[0]
	testing.expect(t, base.color == some(rich.Rgba{1, 0, 0, 1}) && base.highlight == some(rich.Rgba{0, 0, 1, 1}))
	testing.expect(t, base.font_size == some(f32(20)) && !base.bold.present)
	set_selection(&c, document.Selection{3, 1}) // backward: ordered 1..3
	testing.expect(t, done(toggle_style(&c, .Bold)))
	rows := spans(&c)
	testing.expect(t, len(rows) == 2 && rows[0] == base)
	testing.expect(t, rows[1] == rich.Rich_Span{from = 1, to = 3, bold = some(true)})
	testing.expect(t, selection(&c) == document.Selection{3, 1} && revision(&c) == 0)
	// The color span has no bold flag, so the newest bold row decides.
	testing.expect(t, done(toggle_style(&c, .Bold)))
	testing.expect(t, spans(&c)[2] == rich.Rich_Span{from = 1, to = 3, bold = some(false)})
	// A different flag over the whole text starts from false again.
	select_all(&c)
	testing.expect(t, done(toggle_style(&c, .Underline)))
	testing.expect(t, spans(&c)[3] == rich.Rich_Span{from = 0, to = 6, underline = some(true)})
	testing.expect(t, spans(&c)[0] == base && len(spans(&c)) == 4)
	// Each toggle is one Format entry and undo peels them in reverse.
	testing.expect(t, history(&c).undo == 3 && history(&c).undo_text == 0)
	testing.expect(t, done(undo(&c)) && done(undo(&c)) && done(undo(&c)))
	testing.expect(t, len(spans(&c)) == 1 && spans(&c)[0] == base)
}

@(test)
test_own_set_block_align_preserves_other_block_fields :: proc(t: ^testing.T) {
	// Rust set_block: block(line) with only align changed, then clamped.
	c: Rich_Commands
	if !setup(t, &c, "") {return}
	defer destroy(&c)
	testing.expect(t, load_json(&c, BLOCK_DOC).code == .None)
	original := block(&c, 1)
	testing.expect(t, original.align == .Left && original.indent == 4 && original.space_before == 2)
	testing.expect(t, original.space_after == 3 && original.heading_level == 2)
	testing.expect(t, original.background == some(rich.Rgba{0, 0, 1, 1}))
	cursor(&c, 4) // line 1
	testing.expect(t, done(set_block_align(&c, .Right)))
	want := original
	want.align = .Right
	testing.expect(t, block(&c, 1) == want && len(blocks(&c)) == 1)
	testing.expect(t, block(&c, 0) == rich.Block_Layout{})
	// Repeating the same alignment still records a Format entry.
	testing.expect(t, done(set_block_align(&c, .Right)) && history(&c).undo == 2)
	// A default line gains an entry whose other fields stay default.
	cursor(&c, 0)
	testing.expect(t, done(set_block_align(&c, .Justify)))
	testing.expect(t, len(blocks(&c)) == 2 && block(&c, 0) == rich.Block_Layout{align = .Justify})
	testing.expect(t, block(&c, 1) == want)
	testing.expect(t, done(undo(&c)) && done(undo(&c)) && done(undo(&c)))
	testing.expect(t, block(&c, 1) == original && len(blocks(&c)) == 1)
	testing.expect(t, selection(&c) == document.selection_cursor(0) && revision(&c) == 0)
}
