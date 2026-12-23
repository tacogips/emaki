#+build darwin
#+test
package rich_editor_canvas_consumer

// Revision checked surface publication through the public panel. Japanese text
// wraps at two full width scalars per row. Byte spans are stated from the
// fixture. Stale stamps must be absent after scroll, edit, invalidation, an
// empty viewport, IME transitions and revision exhaustion.

import "core:strings"
import "core:testing"
import NS "core:sys/darwin/Foundation"
import "../../odin/lasso"
import ll "../../odin/lasso/layout"
import re "../../odin/rich_editor"
import rl "../../odin/rich_layout"
import window "../../vendor/gekko/window"

@(private = "file")
BODY :: "\u00e9猫\n猫鳥魚。犬。牛羊"
@(private = "file")
SURFACE_LINE :: "猫鳥魚。犬。牛羊"
@(private = "file")
SIDE :: 40
// Shows the wrapped rows of line 1 from its second row on.
@(private = "file")
SCROLL :: 50

@(private = "file")
surface_style :: proc() -> re.Style {
	return {
		font = {size = 16, weight = 400, line_height = 20}, font_key = 1, wrap = true,
		cursor = .Bar, foreground = {0, 0, 0, 1}, caret = {0, 0, 0, 1}, composition = {0.2, 0.2, 0.9, 1},
	}
}

@(private = "file")
surface_viewport :: proc(width: f64) -> re.Viewport {
	metrics := window.Metrics{width = 200, height = 200, scale = 1, pixel_w = 200, pixel_h = 200, revision = 1}
	return {bounds = {0, 0, width, SIDE}, clip = {0, 0, SIDE, SIDE}, metrics = metrics, focused = true}
}

// published lays the panel out and returns the current stamp after checking
// that the plan answers for it.
@(private = "file")
published :: proc(t: ^testing.T, p: ^re.Panel) -> u64 {
	if !testing.expect_value(t, re.layout(p), re.Error.None) {return 0}
	frame, present, err := re.plan_frame(p)
	defer rl.frame_destroy(&frame)
	testing.expect(t, present && err == .None)
	testing.expect(t, frame.revision != 0)
	_, found := re.line_text(p, frame.revision, 0)
	testing.expect(t, found)
	return frame.revision
}

// rejected requires both queries to be absent and the plan itself to be
// revoked, so a direct rich_layout consumer is refused as well.
@(private = "file")
rejected :: proc(t: ^testing.T, p: ^re.Panel, stamp: u64, what: string) {
	frame, present, err := re.plan_frame(p)
	defer rl.frame_destroy(&frame)
	testing.expectf(t, !present && err == .None && len(frame.targets) == 0, "%s frame", what)
	_, found := re.line_text(p, stamp, 0)
	testing.expectf(t, !found, "%s line", what)
	testing.expectf(t, !rl.is_current(&p.plan, rl.view(&p.plan).inputs), "%s plan revoked", what)
}

@(private = "file")
superseded :: proc(t: ^testing.T, p: ^re.Panel, old: u64, what: string) -> u64 {
	next := published(t, p)
	testing.expectf(t, next > old, "%s revision %d after %d", what, next, old)
	_, found := re.line_text(p, old, 0)
	testing.expectf(t, !found, "%s old stamp", what)
	return next
}

@(private = "file")
surface_send :: proc(t: ^testing.T, p: ^re.Panel, event: re.Event) {
	testing.expect_value(t, re.dispatch(p, event).err, re.Error.None)
}

@(test)
surface_frame_reaches_the_lasso_and_rejects_stale_stamps :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	a := context.allocator
	p: re.Panel
	if !testing.expect_value(t, re.init(&p, BODY, nil, surface_style()), re.Error.None) {return}
	defer testing.expect_value(t, re.destroy(&p), re.Error.None)

	// Nothing is published before the first layout.
	_, early, early_err := re.plan_frame(&p)
	testing.expect(t, !early && early_err == .None)
	testing.expect_value(t, re.configure(&p, surface_viewport(SIDE), surface_style()).err, re.Error.None)
	first := published(t, &p)

	_, refused, refused_err := re.plan_frame(&p, {})
	testing.expect(t, !refused)
	testing.expect_value(t, refused_err, re.Error.Invalid)

	testing.expect_value(t, re.scroll_to_offset(&p, SCROLL), re.Error.None)
	rejected(t, &p, first, "scroll")
	scrolled := superseded(t, &p, first, "scroll")

	frame, present, ferr := re.plan_frame(&p)
	defer rl.frame_destroy(&frame)
	if !testing.expect(t, present && ferr == .None) {return}
	converted, cerr := ll.convert(ll.Frame_Source{frame.revision, frame.targets}, a)
	defer ll.converted_destroy(&converted)
	testing.expect_value(t, cerr, lasso.Error.None)
	line, found := re.line_text(&p, frame.revision, 1)
	testing.expect(t, found)
	testing.expect_value(t, line, SURFACE_LINE)
	_, unknown := re.line_text(&p, frame.revision, 2)
	testing.expect(t, !unknown)

	// 犬。 starts at byte 12 of its line. A stroke inside its box selects it.
	hit := false
	for target in converted.frame.targets {
		if target.kind != .Text || target.id != 1 || target.from != 12 {continue}
		hit = true
		testing.expect_value(t, target.to, uint(18))
		b := target.box
		stroke := []lasso.Point{{b.x0 + 1, b.y0 + 1}, {b.x1 - 1, b.y0 + 1}, {b.x1 - 1, b.y1 - 1}, {b.x0 + 1, b.y1 - 1}}
		blocks := []lasso.Block{{1, line}}
		selected, select_err := lasso.extract(stroke, converted.frame.targets, blocks, a)
		defer lasso.selection_destroy(&selected)
		testing.expect_value(t, select_err, lasso.Error.None)
		testing.expect_value(t, selected.text, "犬。")
	}
	testing.expect(t, hit)

	surface_send(t, &p, {kind = .Invalidate})
	rejected(t, &p, scrolled, "invalidate")
	invalidated := superseded(t, &p, scrolled, "invalidate")

	surface_send(t, &p, {kind = .Insert, text = "新"})
	rejected(t, &p, invalidated, "edit")
	edited := superseded(t, &p, invalidated, "edit")
	{
		text, ok := re.line_text(&p, edited, 0)
		testing.expect(t, ok && strings.contains(text, "新"))
	}

	surface_send(t, &p, {kind = .Mark, text = "にほ"})
	rejected(t, &p, edited, "mark")
	marked := superseded(t, &p, edited, "mark")
	{
		text, ok := re.line_text(&p, marked, 0)
		testing.expect(t, ok && strings.contains(text, "にほ"))
	}
	surface_send(t, &p, {kind = .Commit, text = "日本"})
	rejected(t, &p, marked, "commit")
	committed := superseded(t, &p, marked, "commit")

	surface_send(t, &p, {kind = .Mark, text = "ご"})
	composing := superseded(t, &p, committed, "second mark")
	surface_send(t, &p, {kind = .Cancel})
	rejected(t, &p, composing, "cancel")
	cancelled := superseded(t, &p, composing, "cancel")
	{
		text, ok := re.line_text(&p, cancelled, 0)
		testing.expect(t, ok && strings.contains(text, "日本") && !strings.contains(text, "ご"))
	}

	// An empty viewport is admitted by configure but publishes nothing.
	testing.expect_value(t, re.configure(&p, surface_viewport(0), surface_style()).err, re.Error.None)
	rejected(t, &p, cancelled, "empty viewport")
	testing.expect_value(t, re.configure(&p, surface_viewport(SIDE), surface_style()).err, re.Error.None)
	restored := superseded(t, &p, cancelled, "restored viewport")

	// A resize between two nonempty viewports revokes before the next layout.
	testing.expect_value(t, re.configure(&p, surface_viewport(SIDE * 2), surface_style()).err, re.Error.None)
	rejected(t, &p, restored, "resize")
	resized := superseded(t, &p, restored, "resize")

	// A build that fails with no preceding bump must revoke the plan itself. An
	// exhausted counter returns before rich_layout touches the plan, so only the
	// panel can revoke it. Forcing the rebuild leaves the live inputs unchanged.
	latest := p.plan.revision
	p.plan.revision = max(u64)
	p.built = false
	testing.expect(t, rl.is_current(&p.plan, rl.view(&p.plan).inputs))
	testing.expect_value(t, re.layout(&p), re.Error.Overflow)
	rejected(t, &p, max(u64), "failed build")
	p.plan.revision = latest
	recovered := superseded(t, &p, resized, "failed build")

	// An exhausted counter fails the build and keeps its stamp unusable.
	p.plan.revision = max(u64)
	surface_send(t, &p, {kind = .Invalidate})
	testing.expect_value(t, re.layout(&p), re.Error.Overflow)
	rejected(t, &p, recovered, "exhausted")
	rejected(t, &p, max(u64), "exhausted latest")
	testing.expect_value(t, p.plan.revision, max(u64))
}
