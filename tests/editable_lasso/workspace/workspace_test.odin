#+build darwin
package editable_lasso_workspace

// Public-API consumer of emaki:workspace_host and emaki:editable_lasso on real
// offscreen Gekko surfaces at 1x and 2x with texture readback. It attaches a
// Code pane and a Rich pane, drives pointer and key input through the
// workspace route and reads pixels back. No window is shown, no system
// clipboard is used and no event reaches another application.
//
// Unicode expectations are literal UTF-8 text written by hand. Pixel probes
// compare a frame with and without the overlay, so they depend on no theme
// constant. What this does not exercise is listed in
// odin/editable_lasso/implementation.md.

import "core:math"
import "core:strings"
import "core:testing"
import "emaki:editor"
import el "emaki:editable_lasso"
import "emaki:lasso"
import "emaki:rich_editor"
import rl "emaki:rich_layout"
import sc "emaki:sprite_cache"
import strip "emaki:strip"
import sw "emaki:strip_window"
import host "emaki:workspace_host"
import NS "core:sys/darwin/Foundation"
import gt "../../../vendor/gekko/gputest"
import text "../../../vendor/gekko/text"
import win "../../../vendor/gekko/window"

FIRST :: "Aé猫. Next."

Seen :: struct {
	count:  int,
	kind:   lasso.Event_Kind,
	reason: lasso.Cancel_Reason,
	text:   [128]u8,
	n:      int,
	id:     u64,
}

collect :: proc(user: rawptr, ev: ^lasso.Event) {
	s := (^Seen)(user)
	s.count += 1
	s.kind, s.reason = ev.kind, ev.reason
	s.n = copy(s.text[:], ev.selection.text)
	if len(ev.selection.ranges) > 0 {
		s.id = ev.selection.ranges[0].id
	}
}

seen_text :: proc(s: ^Seen) -> string {
	return string(s.text[:s.n])
}

Scene :: struct {
	ws:    host.Workspace,
	f:     gt.Fixture,
	app:   ^sw.App,
	m:     win.Metrics,
	seq:   u32,
	now:   u64,
	ready: bool,
}

scene_open :: proc(s: ^Scene, specs: []host.Pane_Spec, scale: int) -> bool {
	NS.scoped_autoreleasepool()
	if host.init(&s.ws, {}, specs) != .None {return false}
	if gt.init(&s.f) != .Ok {return false}
	s.app = new(sw.App)
	s.app.renderer = gt.renderer(&s.f)
	if text.painter_init(&s.app.tp, s.app.renderer) != .None {return false}
	s.app.sprites = sc.Native{painter = &s.app.tp, allocator = context.allocator}
	h := &s.app.host
	if sw.host_init(h, {text = sc.native_backend(&s.app.sprites)}, host.strip_config()) != .Ok {return false}
	s.ready = true
	s.now = 1
	if host.attach(&s.ws, s.app, s.now) != .None {return false}
	sw.host_focus(h, true, s.now)
	width := 980
	s.m = win.Metrics{width = f64(width), height = 640, pixel_w = width * scale, pixel_h = 640 * scale, scale = f64(scale), revision = u64(scale)}
	sw.host_resize(h, sw.metrics_in(s.m), s.now)
	return true
}

scene_close :: proc(s: ^Scene) -> bool {
	NS.scoped_autoreleasepool()
	ok := true
	if s.ready {
		h := &s.app.host
		sw.host_close(h)
		if !sw.host_destroy(h) || s.ws.destroys != s.ws.nboxes {ok = false}
		if !host.book_close(&s.ws.book) {ok = false}
		s.ws.attached, s.ws.app = false, nil
	}
	if s.app != nil {
		text.painter_destroy(&s.app.tp)
		free(s.app)
	}
	if gt.destroy(&s.f) != .Ok {ok = false}
	if host.destroy(&s.ws) != .None {ok = false}
	return ok
}

// capture encodes one complete workspace frame and returns the readback, or
// nil pixels while the host still animates.
capture :: proc(s: ^Scene) -> (pixels: []u8, ok: bool) {
	NS.scoped_autoreleasepool()
	ws := &s.ws
	app := ws.app
	h := &app.host
	m := s.m
	s.seq += 1
	s.now += 100
	target := sw.target_of(sw.metrics_in(m))
	size := target.pixels
	color: gt.Color
	if gt.make_color(&s.f, &color, size, .Private) != .Ok {return nil, false}
	defer gt.release_color(&color)
	k: gt.Command
	if gt.begin(&s.f, &k, &color, size) != .Ok {return nil, false}
	committed := false
	defer {
		if committed {gt.close(&k)} else {gt.discard(&k)}
	}
	pass, status := gt.pass(&k, .Clear)
	if status != .Ok || !host.workspace_metrics(ws, m) {return nil, false}
	cmd := gt.handle(&k)
	if !host.frame_begin(ws, cmd, pass, app.renderer, &app.tp, target, m, -1, s.seq) {return nil, false}
	defer host.frame_end(ws)
	attempt, idx := sw.host_begin_attempt(h, s.now, s.seq, sw.metrics_in(m))
	if attempt != .Go {return nil, false}
	ws.frame.slot = idx
	sample := !h.anim
	if !sw.host_encode_slot(h, idx, app.renderer, &app.tp, cmd, pass, target) ||
	   (sample && gt.stage_bgra(&k, size) != .Ok) || !sw.host_encoded(h, idx) {
		sw.host_encode_failed(h, idx, s.now)
		sw.host_end_attempt(h, s.now)
		return nil, false
	}
	inc := h.slots[idx].inc
	sw.host_end_attempt(h, s.now)
	if gt.commit(&k) != .Ok {sw.host_reconcile(h, s.seq - 1); return nil, false}
	committed = true
	// Block on the submitted command. A poll count would not bound time.
	if gt.wait(&k) != .Ok {return nil, false}
	sw.host_reconcile(h, s.seq)
	if sw.host_complete(h, idx, inc, true) != .Done {return nil, false}
	if !sample {return nil, true}
	px, result := gt.take_bgra(&k)
	if result != .Ok {return nil, false}
	return px, true
}

// settled returns the first non-animated frame.
settled :: proc(s: ^Scene) -> (px: []u8, ok: bool) {
	for _ in 0 ..< 90 {
		frame, good := capture(s)
		if !good {return nil, false}
		if frame != nil {return frame, true}
	}
	return nil, false
}

pointer :: proc(s: ^Scene, b: ^host.Pane_Box, phase: sw.Pointer_Phase, lx, ly: i32) {
	h := &s.app.host
	at := [2]f64{b.body.x + f64(lx), b.body.y + f64(ly)}
	switch phase {
	case .Down:
		_ = host.route_pointer(&s.ws, {phase = .Down, button = .Left, pos = at, token = h.next_token, click_count = 1}, s.now)
		h.next_token += 1
	case .Move:
		_ = host.route_pointer(&s.ws, {phase = .Move, button = .Left, pos = at, any_button = true}, s.now)
	case .Up:
		_ = host.route_pointer(&s.ws, {phase = .Up, button = .Left, pos = at}, s.now)
	}
}

// px_at maps a pane-local point in points to a pixel offset in the readback.
px_at :: proc(s: ^Scene, b: ^host.Pane_Box, lx, ly: f64) -> (x, y: int) {
	scale := s.m.scale
	return int(math.floor((b.body.x + lx) * scale)), int(math.floor((b.body.y + ly) * scale))
}

same_pixel :: proc(s: ^Scene, a, b: []u8, x, y: int) -> bool {
	o := (y * s.m.pixel_w + x) * 4
	return a[o] == b[o] && a[o + 1] == b[o + 1] && a[o + 2] == b[o + 2]
}

// differing counts pixels that differ between two frames in a pixel rectangle.
differing :: proc(s: ^Scene, a, b: []u8, x0, y0, x1, y1: int) -> int {
	n := 0
	for y in y0 ..< y1 {
		for x in x0 ..< x1 {
			if !same_pixel(s, a, b, x, y) {n += 1}
		}
	}
	return n
}

// attached_pane drives one pane through the full acceptance sequence.
attached_pane :: proc(t: ^testing.T, s: ^Scene, index: int, exact: bool, label: string) -> bool {
	ws := &s.ws
	b := ws.boxes[index]
	key := ws.dec_keys[index]
	scale := int(s.m.scale)
	if !testing.expect_value(t, host.focus(ws, key, s.now), host.Error.None) {return false}
	seen, other: Seen
	h, aerr := host.attach_lasso(ws, key, el.Sink{&seen, collect})
	if !testing.expect_value(t, aerr, host.Error.None) {return false}
	// A refused second attach keeps the first handle, lifetime and sink.
	refused, rerr := host.attach_lasso(ws, key, el.Sink{&other, collect})
	if !testing.expect_value(t, rerr, host.Error.Busy) {return false}
	if !testing.expect_value(t, refused, host.Lasso_Handle{}) {return false}
	if !testing.expect_value(t, b.lasso.att.lifetime, h.lifetime) {return false}
	// Mount, place and focus the pane, then move the caret off the blank margin
	// row onto the target line. The next frame settles both before any stroke.
	mounted, drawn0 := settled(s)
	delete(mounted)
	if !testing.expectf(t, drawn0, "%s mount frame", label) {return false}
	if !testing.expect(t, sw.host_key(&s.app.host, {code = 125}, s.now)) {return false}
	px0, ok := settled(s)
	defer delete(px0)
	if !testing.expectf(t, ok, "%s first frame", label) {return false}

	// A real publication exists with clipped, pane-local targets.
	fr, stamp, live := host.lasso_frame(ws, h)
	if !testing.expectf(t, live && len(fr.targets) > 0, "%s publication", label) {return false}
	for tg in fr.targets {
		testing.expect(t, tg.box.x0 >= 0 && tg.box.y0 >= 0 && f64(tg.box.x1) <= b.body.w && f64(tg.box.y1) <= b.body.h)
	}
	pick: lasso.Target
	found := false
	for tg in fr.targets {
		if tg.kind != .Text {continue}
		// The word run "Aé猫." of line 1.
		if exact && !(tg.id == 1 && tg.from == 0 && tg.to == 7) {continue}
		pick, found = tg, true
		break
	}
	if !testing.expectf(t, found, "%s text target", label) {return false}
	block, has_block := host.lasso_block_text(ws, h, stamp, pick.id)
	testing.expect(t, has_block && strings.contains(block, "Aé猫."))
	box := pick.box
	testing.expect(t, box.x1 - box.x0 > 4 && box.y1 - box.y0 > 8)
	// The margins used by the stroke and the probes below lie inside the body.
	if !testing.expectf(t, box.y0 >= 8 && f64(box.y1 + 9) <= b.body.h, "%s margin rows", label) {return false}
	// Admission rejects negative body-local points.
	left := max(box.x0 - 1, 0)

	// Overlay drawing. Four samples and no release keep the stroke open.
	testing.expect_value(t, host.set_lasso_overlay(ws, h, true), host.Error.None)
	// A Down outside the body is refused even with the overlay on.
	pointer(s, b, .Down, -1, -1)
	testing.expect_value(t, el.phase(&b.lasso.att), lasso.Phase.Idle)
	pointer(s, b, .Up, -1, -1)
	testing.expect_value(t, seen.count, 0)
	pointer(s, b, .Down, left, box.y0 - 1)
	pointer(s, b, .Move, box.x1 + 1, box.y0 - 1)
	pointer(s, b, .Move, box.x1 + 1, box.y1 + 1)
	pointer(s, b, .Move, left, box.y1 + 9)
	testing.expect_value(t, el.phase(&b.lasso.att), lasso.Phase.Drawing)
	px1, ok1 := settled(s)
	defer delete(px1)
	if !testing.expectf(t, ok1 && len(px1) == len(px0), "%s drawing frame", label) {return false}
	// Hit fill inside the box and stroke along the top edge differ from the
	// frame without the stroke. The stroke is about 2 points wide above the box.
	cx0, cy0 := px_at(s, b, f64(box.x0 + 1), f64(box.y0 + 1))
	cx1, cy1 := px_at(s, b, f64(box.x1 - 1), f64(box.y1 - 1))
	testing.expectf(t, differing(s, px0, px1, cx0, cy0, cx1, cy1) > 0, "%s hit fill at %dx", label, scale)
	mid := f64(box.x0 + box.x1) / 2
	tx, ty0 := px_at(s, b, mid, f64(box.y0 - 8))
	_, ty1 := px_at(s, b, mid, f64(box.y0 - 1))
	width := differing(s, px0, px1, tx, ty0, tx + 1, ty1)
	testing.expectf(t, width >= 1 && width <= 3 * scale, "%s stroke width %d at %dx", label, width, scale)
	// The closing edge from the last sample back to the first stays unpainted.
	// The probe is on that edge, in the blank row below every hit box.
	ex, ey := px_at(s, b, f64(left) + 0.5, f64(box.y1 + 5))
	testing.expectf(t, same_pixel(s, px0, px1, ex, ey), "%s closing edge at %dx", label, scale)
	// Release settles once against the live publication.
	pointer(s, b, .Up, left, box.y1 + 1)
	testing.expect_value(t, seen.count, 1)
	testing.expect_value(t, seen.kind, lasso.Event_Kind.Emitted)
	if exact {
		testing.expect_value(t, seen_text(&seen), "Aé猫.")
	} else {
		testing.expect(t, strings.contains(seen_text(&seen), "Aé猫."))
	}
	testing.expect_value(t, seen.id, pick.id)
	testing.expect_value(t, el.phase(&b.lasso.att), lasso.Phase.Idle)

	// Edit between press and release. The frame becomes unavailable at once,
	// the release stays pending and the next painted frame settles it once.
	before := b.lasso.att.publishes
	pointer(s, b, .Down, left, box.y0 - 1)
	pointer(s, b, .Move, box.x1 + 1, box.y0 - 1)
	pointer(s, b, .Move, box.x1 + 1, box.y1 + 1)
	if !testing.expect(t, sw.host_key(&s.app.host, {code = 7, text = "x"}, s.now)) {return false}
	_, _, still := host.lasso_frame(ws, h)
	testing.expect(t, !still)
	pointer(s, b, .Up, left, box.y1 + 1)
	testing.expect_value(t, seen.count, 1)
	testing.expect_value(t, el.phase(&b.lasso.att), lasso.Phase.Pending)
	for _ in 0 ..< 6 {
		if seen.count > 1 {break}
		px, drawn := settled(s)
		delete(px)
		if !testing.expect(t, drawn) {return false}
	}
	testing.expect_value(t, seen.count, 2)
	testing.expect_value(t, seen.kind, lasso.Event_Kind.Emitted)
	testing.expect(t, strings.contains(seen_text(&seen), "é猫."))
	testing.expect(t, b.lasso.att.publishes > before)
	testing.expect_value(t, el.phase(&b.lasso.att), lasso.Phase.Idle)
	_, armed := host.lasso_wake(ws, h)
	testing.expect(t, !armed)

	// Revocation hides the frame until a matching layout is painted again.
	testing.expect_value(t, host.lasso_revoke(ws, h), host.Error.None)
	_, _, hidden := host.lasso_frame(ws, h)
	testing.expect(t, !hidden)
	px2, ok2 := settled(s)
	defer delete(px2)
	testing.expect(t, ok2)
	_, new_stamp, back := host.lasso_frame(ws, h)
	testing.expect(t, back && new_stamp != stamp)
	_, stale := host.lasso_block_text(ws, h, stamp, pick.id)
	testing.expect(t, !stale)

	// Teardown cancels nothing active and retires the lifetime.
	testing.expect_value(t, host.detach_lasso(ws, h), host.Error.None)
	testing.expect_value(t, host.detach_lasso(ws, h), host.Error.Stale)
	_, _, after := host.lasso_frame(ws, h)
	testing.expect(t, !after)
	testing.expect_value(t, seen.count, 2)
	testing.expect_value(t, other.count, 0)
	return true
}

run_scale :: proc(t: ^testing.T, scale: int) {
	width := strip.proportion(1, 3)
	specs := [3]host.Pane_Spec {
		{kind = .Code, title = "Code", width = width, code_text = "\nAé猫. Next.\n\nsecond line here\n"},
		{kind = .Rich, title = "Rich", width = width, rich_text = "\nAé猫. Next.\n\nSecond paragraph."},
		{kind = .Document, title = "Document", width = width, doc_text = "Aé猫. Next.\n\nSecond paragraph.\n"},
	}
	s: Scene
	defer testing.expect(t, scene_close(&s))
	if !testing.expect(t, scene_open(&s, specs[:], scale)) {return}
	// An immutable Document pane keeps its own route and is not attachable.
	_, derr := host.attach_lasso(&s.ws, s.ws.dec_keys[2], el.Sink{})
	testing.expect_value(t, derr, host.Error.Invalid)
	_ = attached_pane(t, &s, 0, true, "code")
	_ = attached_pane(t, &s, 1, false, "rich")
}

@(test)
attached_panes_at_1x :: proc(t: ^testing.T) {
	run_scale(t, 1)
}

@(test)
attached_panes_at_2x :: proc(t: ^testing.T) {
	run_scale(t, 2)
}

open_stroke :: proc(t: ^testing.T, s: ^Scene, b: ^host.Pane_Box) {
	pointer(s, b, .Down, 2, 2)
	pointer(s, b, .Move, 60, 2)
	pointer(s, b, .Move, 60, 20)
	testing.expect_value(t, el.phase(&b.lasso.att), lasso.Phase.Drawing)
}

// Moving focus to the Draw pane, or detaching, ends an open stroke exactly once.
// The late release delivers nothing and the retired handle stays stale.
@(test)
open_stroke_settles_once_on_blur_and_detach :: proc(t: ^testing.T) {
	width := strip.proportion(1, 3)
	specs := [3]host.Pane_Spec {
		{kind = .Code, title = "Code", width = width, code_text = "first line\nsecond line\n"},
		{kind = .Rich, title = "Rich", width = width, rich_text = "First paragraph."},
		{kind = .Draw, title = "Draw", width = width},
	}
	s: Scene
	defer testing.expect(t, scene_close(&s))
	if !testing.expect(t, scene_open(&s, specs[:], 1)) {return}
	ws := &s.ws
	for index in 0 ..< 2 {
		b := ws.boxes[index]
		key := ws.dec_keys[index]
		seen: Seen
		if !testing.expect_value(t, host.focus(ws, key, s.now), host.Error.None) {return}
		h, err := host.attach_lasso(ws, key, el.Sink{&seen, collect})
		if !testing.expect_value(t, err, host.Error.None) {return}
		first, drawn := settled(&s)
		delete(first)
		if !testing.expect(t, drawn) {return}
		testing.expect_value(t, host.set_lasso_overlay(ws, h, true), host.Error.None)

		open_stroke(t, &s, b)
		testing.expect_value(t, host.focus(ws, ws.dec_keys[2], s.now), host.Error.None)
		away, moved := settled(&s)
		delete(away)
		if !testing.expect(t, moved) {return}
		testing.expect_value(t, seen.count, 1)
		testing.expect_value(t, seen.kind, lasso.Event_Kind.Cancelled)
		testing.expect_value(t, seen.reason, lasso.Cancel_Reason.Escape)
		testing.expect_value(t, el.phase(&b.lasso.att), lasso.Phase.Idle)
		pointer(&s, b, .Up, 2, 20)
		testing.expect_value(t, seen.count, 1)

		testing.expect_value(t, host.focus(ws, key, s.now), host.Error.None)
		back, returned := settled(&s)
		delete(back)
		if !testing.expect(t, returned) {return}
		open_stroke(t, &s, b)
		testing.expect_value(t, host.detach_lasso(ws, h), host.Error.None)
		testing.expect_value(t, seen.count, 2)
		testing.expect_value(t, seen.kind, lasso.Event_Kind.Cancelled)
		testing.expect_value(t, seen.reason, lasso.Cancel_Reason.Stale_Layout)
		pointer(&s, b, .Up, 2, 20)
		testing.expect_value(t, seen.count, 2)

		next, again := host.attach_lasso(ws, key, el.Sink{&seen, collect})
		if !testing.expect_value(t, again, host.Error.None) {return}
		testing.expect(t, next.lifetime != h.lifetime)
		testing.expect_value(t, host.set_lasso_overlay(ws, h, true), host.Error.Stale)
		testing.expect_value(t, host.detach_lasso(ws, next), host.Error.None)
		testing.expect_value(t, seen.count, 2)
	}
}

// "ねこ。" is the first word run of line 0 in both panes.
CAT :: "ねこ。"
WORDS :: CAT + " いぬ。\n"
WRAPPED :: "猫鳥魚。犬。牛羊猫鳥魚。犬。牛羊猫鳥魚。犬。牛羊猫鳥魚。犬。牛羊猫鳥魚。犬。牛羊\n"
SCROLL_OFFSET :: 60

// publication reads the pane's own layout publication through the public
// surface queries.
publication :: proc(b: ^host.Pane_Box) -> (revision: u64, ok: bool) {
	if b.kind == .Code {
		frame, present, err := rl.plan_frame(&b.code_plan, host.code_layout_inputs(b), context.allocator)
		revision, ok = frame.revision, present && err == .None
		rl.frame_destroy(&frame)
		return
	}
	frame, present, err := rich_editor.plan_frame(&b.panel)
	revision, ok = frame.revision, present && err == .None
	rl.frame_destroy(&frame)
	return
}

line_of :: proc(b: ^host.Pane_Box, revision: u64) -> (string, bool) {
	if b.kind == .Code {
		return rl.line_text(&b.code_plan, host.code_layout_inputs(b), revision, 0)
	}
	return rich_editor.line_text(&b.panel, revision, 0)
}

expect_stale :: proc(t: ^testing.T, b: ^host.Pane_Box, old: u64, what: string) {
	_, present := publication(b)
	testing.expectf(t, !present, "%v %s frame", b.kind, what)
	_, found := line_of(b, old)
	testing.expectf(t, !found, "%v %s line", b.kind, what)
}

repaint :: proc(t: ^testing.T, s: ^Scene) -> bool {
	sw.host_damage(&s.app.host)
	px, drawn := settled(s)
	delete(px)
	return testing.expect(t, drawn)
}

republished :: proc(t: ^testing.T, s: ^Scene, b: ^host.Pane_Box, old: u64, what: string) -> u64 {
	if !repaint(t, s) {return old}
	next, present := publication(b)
	testing.expectf(t, present && next > old, "%v %s revision %d after %d", b.kind, what, next, old)
	_, current := line_of(b, next)
	testing.expectf(t, current, "%v %s current line", b.kind, what)
	_, found := line_of(b, old)
	testing.expectf(t, !found, "%v %s old stamp", b.kind, what)
	return next
}

// extract_first strokes inside the box of the first run of line 0.
extract_first :: proc(t: ^testing.T, s: ^Scene, b: ^host.Pane_Box, h: host.Lasso_Handle, seen: ^Seen) {
	frame, _, live := host.lasso_frame(&s.ws, h)
	if !testing.expectf(t, live, "%v extraction frame", b.kind) {return}
	for tg in frame.targets {
		if tg.kind != .Text || tg.id != 0 || tg.from != 0 {continue}
		testing.expect_value(t, tg.to, uint(len(CAT)))
		box := tg.box
		before := seen.count
		testing.expect_value(t, host.set_lasso_overlay(&s.ws, h, true), host.Error.None)
		pointer(s, b, .Down, box.x0 + 1, box.y0 + 1)
		pointer(s, b, .Move, box.x1 - 1, box.y0 + 1)
		pointer(s, b, .Move, box.x1 - 1, box.y1 - 1)
		pointer(s, b, .Move, box.x0 + 1, box.y1 - 1)
		pointer(s, b, .Up, box.x0 + 1, box.y1 - 1)
		testing.expect_value(t, seen.count, before + 1)
		testing.expect_value(t, seen.kind, lasso.Event_Kind.Emitted)
		testing.expect_value(t, seen_text(seen), CAT)
		testing.expect_value(t, host.set_lasso_overlay(&s.ws, h, false), host.Error.None)
		return
	}
	testing.expectf(t, false, "%v first run", b.kind)
}

follow_live_inputs :: proc(t: ^testing.T, s: ^Scene, index: int) {
	ws := &s.ws
	b := ws.boxes[index]
	key := ws.dec_keys[index]
	if !testing.expect_value(t, host.focus(ws, key, s.now), host.Error.None) {return}
	seen: Seen
	h, aerr := host.attach_lasso(ws, key, el.Sink{&seen, collect})
	if !testing.expect_value(t, aerr, host.Error.None) {return}
	defer testing.expect_value(t, host.detach_lasso(ws, h), host.Error.None)
	if !repaint(t, s) {return}
	rev, present := publication(b)
	if !testing.expectf(t, present && rev != 0, "%v first publication", b.kind) {return}
	extract_first(t, s, b, h, &seen)
	if b.kind == .Rich {
		// The long Japanese line wraps onto several rows of one block.
		frame, _, live := host.lasso_frame(ws, h)
		rows := 0
		top := min(i32)
		for tg in frame.targets {
			if tg.kind == .Text && tg.id == 1 && tg.box.y0 != top {
				top = tg.box.y0
				rows += 1
			}
		}
		testing.expectf(t, live && rows > 1, "wrapped rows %d", rows)
	}

	rev, _ = publication(b)
	if !testing.expect(t, sw.host_key(&s.app.host, {code = 7, text = "x"}, s.now)) {return}
	expect_stale(t, b, rev, "edit")
	rev = republished(t, s, b, rev, "edit")

	if b.kind == .Code {
		editor.engine_scroll_to(&b.eng, SCROLL_OFFSET)
		testing.expect(t, editor.engine_scroll_top(&b.eng) > 0)
	} else {
		testing.expect_value(t, rich_editor.scroll_to_offset(&b.panel, SCROLL_OFFSET), rich_editor.Error.None)
	}
	expect_stale(t, b, rev, "scroll")
	rev = republished(t, s, b, rev, "scroll")

	// The IME mark switches on and then off again.
	if b.kind == .Code {
		// The typed "x" is the one byte mark at the start of the document.
		editor.engine_set_composition(&b.eng, {0, 1}, true)
	} else {
		testing.expect_value(t, rich_editor.dispatch(&b.panel, {kind = .Mark, text = "に"}).err, rich_editor.Error.None)
	}
	expect_stale(t, b, rev, "mark")
	rev = republished(t, s, b, rev, "mark")
	if b.kind == .Code {
		editor.engine_set_composition(&b.eng, {}, false)
	} else {
		testing.expect_value(t, rich_editor.dispatch(&b.panel, {kind = .Cancel}).err, rich_editor.Error.None)
	}
	expect_stale(t, b, rev, "unmark")
	rev = republished(t, s, b, rev, "unmark")

	testing.expect_value(t, host.lasso_revoke(ws, h), host.Error.None)
	expect_stale(t, b, rev, "revoke")
	rev = republished(t, s, b, rev, "revoke")

	height := b.body.h
	s.m.height -= 100
	s.m.pixel_h = int(s.m.height * s.m.scale)
	s.m.revision += 1
	sw.host_resize(&s.app.host, sw.metrics_in(s.m), s.now)
	_ = republished(t, s, b, rev, "resize")
	testing.expect(t, b.body.h < height)
	s.m.height += 100
	s.m.pixel_h = int(s.m.height * s.m.scale)
	s.m.revision += 1
	sw.host_resize(&s.app.host, sw.metrics_in(s.m), s.now)
	_ = repaint(t, s)
}

@(test)
pane_publications_follow_live_inputs :: proc(t: ^testing.T) {
	width := strip.proportion(1, 3)
	filler := strings.repeat("行\n", 80)
	defer delete(filler)
	code_text := strings.concatenate({WORDS, filler})
	defer delete(code_text)
	rich_text := strings.concatenate({WORDS, WRAPPED, filler})
	defer delete(rich_text)
	specs := [2]host.Pane_Spec {
		{kind = .Code, title = "Code", width = width, code_text = code_text},
		{kind = .Rich, title = "Rich", width = width, rich_text = rich_text},
	}
	s: Scene
	defer testing.expect(t, scene_close(&s))
	if !testing.expect(t, scene_open(&s, specs[:], 1)) {return}
	follow_live_inputs(t, &s, 0)
	follow_live_inputs(t, &s, 1)
}
