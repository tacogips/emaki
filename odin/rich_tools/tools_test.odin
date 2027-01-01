#+build darwin
#+test
package rich_tools

// The toolbar on a real panel. Expected labels, geometry and history growth are stated here
// from the Rust view (view.rs 487-518) and from arithmetic, never from printed output.

import "core:testing"
import ax "../../vendor/gekko/accessibility"
import re "../rich_editor"
import typography "../typography"
import widgets "../widgets"
import window "../../vendor/gekko/window"

@(private = "file")
Fake :: struct {
	begins, cancels: int,
	next:            Choice,
	path:            string,
}

@(private = "file")
fake_begin :: proc(user: rawptr, media: Media) -> (u64, bool) {
	f := (^Fake)(user)
	f.begins += 1
	return u64(f.begins), true
}

@(private = "file")
fake_poll :: proc(user: rawptr, request: u64, out: []u8) -> (Choice, int) {
	f := (^Fake)(user)
	if f.next != .Chosen {return f.next, 0}
	return .Chosen, copy(out, f.path)
}

@(private = "file")
fake_cancel :: proc(user: rawptr, request: u64) {
	(^Fake)(user).cancels += 1
}

@(private = "file")
measure_40 :: proc(user: rawptr, label: string) -> widgets.Metric {
	return {40, 20}
}

@(private = "file")
Rig :: struct {
	p:    re.Panel,
	t:    Tools,
	fake: Fake,
}

@(private = "file")
start :: proc(tt: ^testing.T, r: ^Rig, text: string) -> bool {
	font, status := typography.named_font("Helvetica")
	if !testing.expect_value(tt, status, typography.Status.Ok) {return false}
	style := re.Style{
		font       = {family = font, size = 16, weight = 400, line_height = 20},
		font_key   = 1,
		wrap       = true,
		cursor     = .Bar,
		foreground = {0, 0, 0, 1},
		caret      = {0, 0, 0, 1},
	}
	if !testing.expect_value(tt, re.init(&r.p, text, nil, style), re.Error.None) {return false}
	viewport := re.Viewport{
		bounds  = {0, 0, 400, 300},
		clip    = {0, 0, 400, 300},
		metrics = window.Metrics{width = 400, height = 300, scale = 1, pixel_w = 400, pixel_h = 300, revision = 1},
		focused = true,
	}
	testing.expect_value(tt, re.configure(&r.p, viewport, style).err, re.Error.None)
	chooser := Chooser{&r.fake, fake_begin, fake_poll, fake_cancel}
	if !testing.expect(tt, open(&r.t, &r.p, chooser, measure_40, nil, context.allocator)) {
		testing.expect_value(tt, re.destroy(&r.p), re.Error.None)
		return false
	}
	return testing.expect(tt, layout(&r.t, {400, 300}, 1, {0, 0, 400, 100}, {0, 0, 400, 100}))
}

@(private = "file")
stop :: proc(tt: ^testing.T, r: ^Rig) {
	close(&r.t)
	close(&r.t) // repeatable
	testing.expect_value(tt, re.destroy(&r.p), re.Error.None)
}

@(private = "file")
history :: proc(r: ^Rig) -> int {
	return re.state(&r.p).history.undo
}

@(private = "file")
text :: proc(r: ^Rig) -> string {
	return re.state(&r.p).content.text
}

@(private = "file")
center :: proc(t: ^testing.T, r: ^Rig, a: Action) -> (point: widgets.Event) {
	box, ok := widgets.box(&r.t.state, int(a))
	testing.expect(t, ok)
	return {.Down, {box.rect.left + box.rect.width / 2, box.rect.top + box.rect.height / 2}}
}

@(private = "file")
chord :: proc(r: ^Rig) -> bool {
	owned, _ := key(&r.t, "t", {.Command, .Option}, false)
	return owned
}

@(private = "file")
press_and_hold :: proc(t: ^testing.T, r: ^Rig, name_: string) {
	owned, _ := key(&r.t, name_, {}, false)
	testing.expect(t, owned)
	for _ in 0 ..< 3 {
		owned, _ = key(&r.t, name_, {}, true)
		testing.expect(t, owned)
	}
}

@(test)
labels_follow_rust :: proc(t: ^testing.T) {
	want := [10]string{"B", "I", "U", "S", "Left", "Center", "Right", "+ Image", "+ Video", "+ Drawing Canvas"}
	names := [10]string{"Bold", "Italic", "Underline", "Strikethrough", "Align left", "Align center", "Align right", "Insert image", "Insert video", "Insert drawing"}
	testing.expect_value(t, len(Action), 10)
	for a in Action {
		testing.expect_value(t, label(a), want[int(a)])
		testing.expect_value(t, name(a), names[int(a)])
	}
}

@(test)
rows_wrap :: proc(t: ^testing.T) {
	r: Rig
	if !start(t, &r, "x") {return}
	defer stop(t, &r)
	// Eight points on each side leaves exactly 56 + 60 + 60 for three buttons.
	testing.expect(t, layout(&r.t, {400, 300}, 1, {0, 0, 192, 200}, {0, 0, 192, 200}))
	got := rows(&r.t)
	testing.expect_value(t, len(got), 4)
	if len(got) == 4 {
		counts := [4]int{len(got[0].items), len(got[1].items), len(got[2].items), len(got[3].items)}
		testing.expect_value(t, counts, [4]int{3, 3, 3, 1})
	}
	first, _ := widgets.box(&r.t.state, 0)
	second, _ := widgets.box(&r.t.state, 1)
	testing.expect_value(t, first.rect.width, f32(56))
	testing.expect_value(t, second.rect.left - first.rect.left, f32(60))
	testing.expect_value(t, first.rect.left, f32(8))
	testing.expect_value(t, first.rect.top, f32(4))
	// Each 24-point row has a four-point gap, plus the top inset.
	testing.expect_value(t, height(&r.t, 192), f64(4 + 4 * 28))
	testing.expect(t, layout(&r.t, {400, 300}, 1, {0, 0, 191, 200}, {0, 0, 191, 200}))
	narrow := rows(&r.t)
	testing.expect_value(t, len(narrow), 5)
	for row in narrow {
		testing.expect_value(t, len(row.items), 2)
	}
	testing.expect_value(t, height(&r.t, 191), f64(4 + 5 * 28))
}

@(test)
release_elsewhere :: proc(t: ^testing.T) {
	r: Rig
	if !start(t, &r, "one") {return}
	defer stop(t, &r)
	before := history(&r)
	down := center(t, &r, .Left)
	owned, _ := pointer(&r.t, down)
	testing.expect(t, owned)
	up := center(t, &r, .Center)
	up.kind = .Up
	owned, _ = pointer(&r.t, up)
	testing.expect(t, owned)
	testing.expect_value(t, history(&r), before)
	// The same press released on its own button is applied once.
	_, _ = pointer(&r.t, center(t, &r, .Center))
	up = center(t, &r, .Center)
	up.kind = .Up
	_, _ = pointer(&r.t, up)
	testing.expect_value(t, history(&r), before + 1)
}

@(test)
keyboard :: proc(t: ^testing.T) {
	r: Rig
	if !start(t, &r, "one") {return}
	defer stop(t, &r)
	r.fake.next = .Pending
	testing.expect(t, chord(&r))
	a, on := focused(&r.t)
	testing.expect(t, on && a == .Bold)
	_, _ = key(&r.t, "tab", {.Shift}, false)
	a, _ = focused(&r.t)
	testing.expect_value(t, a, Action.Drawing)
	_, _ = key(&r.t, "left", {}, false)
	_, _ = key(&r.t, "left", {}, false)
	a, _ = focused(&r.t)
	testing.expect_value(t, a, Action.Image)
	press_and_hold(t, &r, "enter")
	testing.expect_value(t, r.fake.begins, 1)
	_, on = focused(&r.t)
	testing.expect(t, !on) // the text has the keyboard again
	r.fake.next = .Cancelled
	_ = service(&r.t)
	testing.expect(t, chord(&r))
	_, _ = key(&r.t, "left", {}, false)
	_, _ = key(&r.t, "left", {}, false)
	a, _ = focused(&r.t)
	testing.expect_value(t, a, Action.Center)
	before, was := history(&r), text(&r)
	press_and_hold(t, &r, "enter")
	testing.expect_value(t, history(&r), before + 1)
	testing.expect_value(t, text(&r), was)
	// A fresh Return is typed by the text again.
	owned, _ := key(&r.t, "enter", {}, false)
	testing.expect(t, !owned)
	// A style button toggles once and keeps keyboard mode.
	_ = re.dispatch(&r.p, {kind = .Key, key = "a", mods = {.Command}})
	testing.expect(t, chord(&r))
	for _ in 0 ..< 5 {_, _ = key(&r.t, "left", {}, false)}
	a, _ = focused(&r.t)
	testing.expect_value(t, a, Action.Bold)
	before = history(&r)
	press_and_hold(t, &r, "space")
	testing.expect_value(t, history(&r), before + 1)
	_, on = focused(&r.t)
	testing.expect(t, on)
	// Escape leaves, and a letter leaves and is not owned.
	owned, _ = key(&r.t, "escape", {}, false)
	testing.expect(t, owned)
	owned, _ = key(&r.t, "escape", {}, true)
	testing.expect(t, owned)
	testing.expect(t, chord(&r))
	owned, _ = key(&r.t, "q", {}, false)
	testing.expect(t, !owned)
	_, on = focused(&r.t)
	testing.expect(t, !on)
}

@(test)
composition_is_kept :: proc(t: ^testing.T) {
	r: Rig
	if !start(t, &r, "base ") {return}
	defer stop(t, &r)
	// A path chosen before the composition waits for its end.
	r.fake.next, r.fake.path = .Chosen, "/tmp/before.png"
	_ = press(&r.t, .Image)
	_ = re.dispatch(&r.p, {kind = .Mark, text = "にほん"})
	testing.expect(t, re.composing(&r.p))
	before, was := history(&r), text(&r)
	mark := re.marked_range(&r.p)
	_ = service(&r.t)
	for a in Action {
		_ = press(&r.t, a)
	}
	_ = service(&r.t)
	testing.expect(t, re.composing(&r.p))
	testing.expect_value(t, text(&r), was)
	testing.expect_value(t, re.marked_range(&r.p), mark)
	testing.expect_value(t, history(&r), before)
	testing.expect_value(t, r.fake.begins, 1)
	testing.expect(t, pending(&r.t))
	_ = re.dispatch(&r.p, {kind = .Commit, text = "にほん"})
	testing.expect(t, !re.composing(&r.p))
	committed := history(&r)
	_ = service(&r.t)
	_ = service(&r.t)
	testing.expect_value(t, history(&r), committed + 1)
	testing.expect(t, !pending(&r.t))
}

@(test)
choice_once :: proc(t: ^testing.T) {
	r: Rig
	if !start(t, &r, "") {return}
	r.fake.next, r.fake.path = .Chosen, "/tmp/pictures/photo.png"
	_ = press(&r.t, .Image)
	_ = service(&r.t)
	_ = service(&r.t)
	testing.expect_value(t, len(re.state(&r.p).content.elements), 1)
	// A second request while one is live is refused, and close cancels the live one.
	r.fake.next = .Pending
	_ = press(&r.t, .Video)
	_ = press(&r.t, .Image)
	testing.expect_value(t, r.fake.begins, 2)
	close(&r.t)
	testing.expect_value(t, r.fake.cancels, 1)
	testing.expect_value(t, re.destroy(&r.p), re.Error.None)
}

@(test)
nodes_follow_rows :: proc(t: ^testing.T) {
	r: Rig
	if !start(t, &r, "one") {return}
	defer stop(t, &r)
	out: [ACTIONS]ax.Canvas_Node
	if !testing.expect_value(t, nodes(&r.t, &out), 10) {return}
	want := [10]string{"Bold", "Italic", "Underline", "Strikethrough", "Align left", "Align center", "Align right", "Insert image", "Insert video", "Insert drawing"}
	for node, i in out {
		testing.expect_value(t, node.name, want[i])
		testing.expect(t, node.id == u64(i + 1) && node.order == i64(i) && node.role == .Button)
		testing.expect_value(t, node.selected, Action(i) == .Left)
	}
	testing.expect_value(t, out[0].frame, ax.Canvas_Rect{8, 4, 56, 24})
	testing.expect_value(t, out[6].frame, ax.Canvas_Rect{8, 32, 56, 24})
	testing.expect(t, press_node(&r.t, out[5].id).handled)
	testing.expect(t, layout(&r.t, {400, 300}, 1, {0, 0, 400, 100}, {0, 0, 400, 32}))
	testing.expect_value(t, nodes(&r.t, &out), 6)
	for node, i in out[:6] {
		testing.expect_value(t, node.selected, Action(i) == .Center)
	}
	testing.expect(t, !press_node(&r.t, 7).handled)
}

@(test)
node_press_is_a_click :: proc(t: ^testing.T) {
	r: Rig
	if !start(t, &r, "one") {return}
	defer stop(t, &r)
	_ = re.dispatch(&r.p, {kind = .Key, key = "a", mods = {.Command}})
	testing.expect(t, chord(&r))
	out: [ACTIONS]ax.Canvas_Node
	if !testing.expect_value(t, nodes(&r.t, &out), ACTIONS) {return}
	id := out[0].id
	before := history(&r)
	result := press_node(&r.t, id)
	testing.expect(t, result.handled && result.redraw && result.changed)
	_, keyboard := focused(&r.t)
	testing.expect(t, !keyboard)
	testing.expect_value(t, history(&r), before + 1)
	_ = nodes(&r.t, &out)
	testing.expect(t, out[0].selected)
	testing.expect(t, press_node(&r.t, id).changed)
	testing.expect_value(t, history(&r), before + 2)
	_ = nodes(&r.t, &out)
	testing.expect(t, !out[0].selected)
	testing.expect(t, !press_node(&r.t, 999).handled)

	_ = re.dispatch(&r.p, {kind = .Mark, text = "かな"})
	testing.expect(t, layout(&r.t, {400, 300}, 1, {0, 0, 400, 100}, {0, 0, 400, 100}))
	testing.expect_value(t, nodes(&r.t, &out), ACTIONS)
	for node in out {testing.expect(t, node.disabled)}
	testing.expect(t, !press_node(&r.t, id).handled, "a disabled accessibility button handled a press")
	testing.expect_value(t, history(&r), before + 2)
	testing.expect(t, re.composing(&r.p))
}
