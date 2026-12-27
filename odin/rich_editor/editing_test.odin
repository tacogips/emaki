#+build darwin
#+test
package rich_editor

// Host-owned edits: no focus, one history entry each, and what the saved document holds.

import "core:strings"
import "core:testing"
import codec "../rich_codec"
import rc "../rich_commands"
import rich "../rich"
import d "../drawing"

@(private = "file")
json_of :: proc(t: ^testing.T, p: ^Panel) -> string {
	out: codec.Encoded
	defer codec.encoded_destroy(&out)
	testing.expect_value(t, save_document(p, &out), Error.None)
	return strings.clone(codec.json(&out), context.temp_allocator)
}

@(private = "file")
history :: proc(p: ^Panel) -> int {
	return state(p).history.undo
}

@(test)
edit_without_focus :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t, &f, "line", 1, false) {return}
	defer fixture_destroy(t, &f)
	before := history(&f.p)
	r := edit(&f.p, {kind = .Align, align = .Center})
	testing.expect(t, r.err == .None && r.changed)
	testing.expect(t, !f.p.focused)
	testing.expect_value(t, history(&f.p), before + 1)
	_ = dispatch(&f.p, {kind = .Align, align = .Right})
	testing.expect_value(t, history(&f.p), before + 1)
	testing.expect_value(t, edit(&f.p, {kind = .Key, key = "a"}).err, Error.Invalid)
}

@(test)
one_step_each :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t, &f, "first line", 1, false) {return}
	defer fixture_destroy(t, &f)
	first := json_of(t, &f.p)
	steps := [?]proc(p: ^Panel) -> Result {
		proc(p: ^Panel) -> Result {return edit(p, {kind = .Align, align = .Right})},
		proc(p: ^Panel) -> Result {return edit(p, {kind = .Insert_Element, media = rich.Image{src = "/m/a.png", alt = "a.png"}})},
		proc(p: ^Panel) -> Result {return edit(p, {kind = .Insert_Element, media = rich.Video{src = "/m/b.mov"}})},
		proc(p: ^Panel) -> Result {return insert_drawing(p, "Drawing")},
		proc(p: ^Panel) -> Result {return edit(p, {kind = .Insert, text = "> quoted\n"})},
	}
	for step, i in steps {
		before := history(&f.p)
		r := step(&f.p)
		testing.expectf(t, r.err == .None && r.changed, "step %d: %v", i, r.err)
		testing.expectf(t, history(&f.p) == before + 1, "step %d: history %d to %d", i, before, history(&f.p))
	}
	testing.expect(t, json_of(t, &f.p) != first)
	for _ in steps {
		applied, err := rc.undo(&f.p.cmds)
		testing.expect(t, applied && err == .None)
	}
	testing.expect_value(t, json_of(t, &f.p), first)
}

@(test)
empty_drawing_saved :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t, &f, "", 1, false) {return}
	defer fixture_destroy(t, &f)
	testing.expect_value(t, insert_drawing(&f.p, "Drawing").err, Error.None)
	saved := json_of(t, &f.p)
	other: Fixture
	if !fixture_init(t, &other, "", 1, false) {return}
	defer fixture_destroy(t, &other)
	if !testing.expect_value(t, load_document(&other.p, saved), Error.None) {return}
	pool := rc.canvases(&other.p.cmds)
	anchors := 0
	for el in rc.elements(&other.p.cmds) {
		anchor, ok := el.media.(rich.Canvas)
		if !ok {continue}
		anchors += 1
		testing.expect(t, len(pool) == 1 && pool[0].id == anchor.canvas_id)
	}
	testing.expect_value(t, anchors, 1)
	testing.expect_value(t, len(pool), 1)
}

@(test)
drawing_id_skips_anchor :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t, &f, "", 1, false) {return}
	defer fixture_destroy(t, &f)
	doc: d.Canvas_Doc
	testing.expect_value(t, d.canvas_init(&doc, 3, "old"), d.Error.None)
	testing.expect_value(t, rc.append_canvas(&f.p.cmds, &doc), rc.Error.None)
	d.canvas_destroy(&doc)
	testing.expect_value(t, edit(&f.p, {kind = .Insert_Element, media = rich.Canvas{canvas_id = 9, title = "anchor"}}).err, Error.None)
	testing.expect_value(t, insert_drawing(&f.p, "Drawing").err, Error.None)
	got: u64
	for el in rc.elements(&f.p.cmds) {
		if anchor, ok := el.media.(rich.Canvas); ok {got = max(got, anchor.canvas_id)}
	}
	testing.expect_value(t, got, u64(10))
}

@(private = "file")
Board :: struct {
	value: [64]u8,
	n:     int,
}

@(test)
copy_paste_is_text :: proc(t: ^testing.T) {
	f: Fixture
	if !fixture_init(t, &f, "ab") {return}
	defer fixture_destroy(t, &f)
	_ = dispatch(&f.p, {kind = .Select, target = {present = true, value = {1, 1}}})
	testing.expect_value(t, edit(&f.p, {kind = .Insert_Element, media = rich.Image{src = "/m/a.png", alt = "a.png"}}).err, Error.None)
	board: Board
	clip := Clipboard{
		user = &board,
		write = proc(user: rawptr, value: string) -> bool {
			b := (^Board)(user)
			b.n = copy(b.value[:], value)
			return true
		},
		read = proc(user: rawptr) -> (string, bool, bool) {
			b := (^Board)(user)
			return string(b.value[:b.n]), true, true
		},
	}
	_ = dispatch(&f.p, key("a", {.Command}), clip)
	_ = dispatch(&f.p, key("c", {.Command}), clip)
	want := [?]u8{0x61, 0xEF, 0xBF, 0xBC, 0x62}
	testing.expect_value(t, string(board.value[:board.n]), string(want[:]))
	_ = dispatch(&f.p, key("right"), clip)
	_ = dispatch(&f.p, key("v", {.Command}), clip)
	testing.expect_value(t, len(rc.elements(&f.p.cmds)), 1)
	testing.expect_value(t, state(&f.p).content.text, "a\uFFFCba\uFFFCb")
}
