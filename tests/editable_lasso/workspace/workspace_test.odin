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

import "core:fmt"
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
import ctl "emaki:strip_controller"
import gest "emaki:strip_gesture"
import sw "emaki:strip_window"
import host "emaki:workspace_host"
import NS "core:sys/darwin/Foundation"
import gt "../../../vendor/gekko/gputest"
import text "../../../vendor/gekko/text"
import win "../../../vendor/gekko/window"

FIRST :: "Aé猫. Next."
ORIGIN_REFERENCE :: "Aé猫. Next "

Seen :: struct {
	count:       int,
	kind:        lasso.Event_Kind,
	reason:      lasso.Cancel_Reason,
	text:        [128]u8,
	n:           int,
	id:          u64,
	range_count: int,
	first_range: lasso.Text_Range,
}

collect :: proc(user: rawptr, ev: ^lasso.Event) {
	s := (^Seen)(user)
	s.count += 1
	s.kind, s.reason = ev.kind, ev.reason
	s.n = copy(s.text[:], ev.selection.text)
	s.range_count = len(ev.selection.ranges)
	s.first_range = {}
	if s.range_count > 0 {
		s.id = ev.selection.ranges[0].id
		s.first_range = ev.selection.ranges[0]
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
	app, app_err := new(sw.App)
	if app_err != nil {return false}
	s.app = app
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
	pointer_at(s, phase, {b.body.x + f64(lx), b.body.y + f64(ly)})
}

pointer_at :: proc(s: ^Scene, phase: sw.Pointer_Phase, at: [2]f64) {
	h := &s.app.host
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

// Find the full stop in BGRA readback. The UTF-16 bounds are only the
// search window, and a clear pixel to the right of the line gives the background.
full_stop_ink :: proc(t: ^testing.T, s: ^Scene, b: ^host.Pane_Box, px: []u8, unit: uint) -> (ink: [4]f64, ok: bool) {
	r, found := rich_editor.bounds_for_range(&b.panel, {unit, unit + 1})
	scale := s.m.scale
	x0, y0 := int(math.floor(f64(r.x) * scale)), int(math.floor(f64(r.y) * scale))
	x1, y1 := int(math.ceil(f64(r.x + r.w) * scale)), int(math.ceil(f64(r.y + r.h) * scale))
	tc := b.panel.text_clip
	bg_x := int(math.floor((f64(tc.x) + 0.75 * f64(tc.width)) * scale))
	if !testing.expectf(t, found && len(px) == s.m.pixel_w * s.m.pixel_h * 4 &&
	   0 <= x0 && x0 < x1 && x1 < bg_x && bg_x < s.m.pixel_w &&
	   0 <= y0 && y0 < y1 && y1 <= s.m.pixel_h, "O1 %gx search bounds for UTF-16 %d: %v", scale, unit, r) {
		return {}, false
	}
	bg := (y0 * s.m.pixel_w + bg_x) * 4
	left, top, right, bottom := x1, y1, x0, y0
	for y in y0 ..< y1 {
		for x in x0 ..< x1 {
			i := (y * s.m.pixel_w + x) * 4
			if string(px[i:i+3]) == string(px[bg:bg+3]) {continue}
			left, top = min(left, x), min(top, y)
			right, bottom = max(right, x + 1), max(bottom, y + 1)
		}
	}
	if !testing.expectf(t, left < right && top < bottom && x0 < left && right < x1 &&
	   f64(bottom - top) < f64(r.h) * scale / 4,
	   "O1 %gx full stop at UTF-16 %d: ink %v in search %v", scale, unit,
	   [4]int{left, top, right, bottom}, [4]int{x0, y0, x1, y1}) {
		return {}, false
	}
	fmt.printfln("O1 %gx full stop at UTF-16 %d: ink %v (%d px) in search %v (%d px)", scale, unit,
		[4]int{left, top, right, bottom}, right - left, [4]int{x0, y0, x1, y1}, x1 - x0)
	return {f64(left) / scale, f64(top) / scale, f64(right) / scale, f64(bottom) / scale}, true
}

Origin_Placement :: struct {
	metrics:     win.Metrics,
	body, clip:  [4]f64,
	scroll:      f64,
	translation: f64,
	caret:       uint,
	first:       [4]f64,
}

Origin_Reference_Frame :: struct {
	placement: Origin_Placement,
	pixels:    []u8, // owned by the caller until this pair is compared
}

origin_reference_release :: proc(ref: ^Origin_Reference_Frame) {
	delete(ref.pixels)
	ref.pixels = nil
}

origin_placement :: proc(t: ^testing.T, s: ^Scene, b: ^host.Pane_Box, h: host.Lasso_Handle, pixels: []u8, line: string, scroll: f64) -> (Origin_Placement, bool) {
	frame, stamp, live := host.lasso_frame(&s.ws, h)
	if !testing.expect(t, live && frame.revision != 0 && len(frame.targets) > 0) {return {}, false}
	block, found := host.lasso_block_text(&s.ws, h, stamp, 1)
	view, current := rich_editor.view(&b.panel)
	selection := rich_editor.selected_range(&b.panel)
	if !testing.expectf(t, found && block == line, "O1 %gx block at scroll %g: got %q, want %q", s.m.scale, scroll, block, line) ||
	   !testing.expect_value(t, f64(b.panel.scroll_y), scroll) ||
	   !testing.expect_value(t, b.panel.vp.metrics.scale, s.m.scale) ||
	   !testing.expect(t, current && !s.app.host.failed && selection.from == selection.to && selection.to < 4) {
		return {}, false
	}
	first, first_ok := full_stop_ink(t, s, b, pixels, 4)
	if !first_ok {return {}, false}
	tc := b.panel.text_clip
	return {
		metrics = s.m,
		body = {b.body.x, b.body.y, b.body.w, b.body.h},
		clip = {f64(tc.x), f64(tc.y), f64(tc.x) + f64(tc.width), f64(tc.y) + f64(tc.height)},
		scroll = f64(b.panel.scroll_y), translation = view.translation, caret = selection.to, first = first,
	}, true
}

ink_centre :: proc(ink: [4]f64) -> [2]f64 {
	return {(ink[0] + ink[2]) / 2, (ink[1] + ink[3]) / 2}
}

// Pixel rectangles have exclusive right and bottom edges.
origin_pixel_rect :: proc(r: rl.Rect, scale: f64) -> [4]int {
	return {
		int(math.floor(f64(r.x) * scale)), int(math.floor(f64(r.y) * scale)),
		int(math.ceil(f64(r.x + r.w) * scale)), int(math.ceil(f64(r.y + r.h) * scale)),
	}
}

origin_pixel :: proc(px: []u8, stride, x, y: int) -> [4]u8 {
	i := (y * stride + x) * 4
	return {px[i], px[i + 1], px[i + 2], px[i + 3]}
}

// Compare the full clipped row, including any neighboring glyphs. The search
// rectangle limits the acceptable difference, so it cannot hide a moved glyph.
paired_stop_ink :: proc(sample, ref: []u8, p: Origin_Placement, row: [4]int, search, letter: rl.Rect) -> (ink: [4]int, ok: bool) {
	scale, stride := p.metrics.scale, p.metrics.pixel_w
	x0, y0, x1, y1 := row[0], row[1], row[2], row[3]
	if len(sample) != stride * p.metrics.pixel_h * 4 || len(ref) != len(sample) ||
	   x0 < 0 || x0 >= x1 || x1 > stride || y0 < 0 || y0 >= y1 || y1 > p.metrics.pixel_h {
		return {}, false
	}
	left, right := f64(search.x) - 1, f64(search.x + search.w) + 1
	if left < p.clip[0] || right > p.clip[2] {return {}, false}
	wide_left, wide_right := int(math.floor(left * scale)), int(math.ceil(right * scale))
	narrow := origin_pixel_rect(search, scale)
	tee := origin_pixel_rect(letter, scale)
	bg_x := int(math.floor((p.clip[0] + 0.75 * (p.clip[2] - p.clip[0])) * scale))
	if !(x0 <= wide_left && wide_left < wide_right && wide_right < bg_x && bg_x < x1 &&
	     x0 <= tee[0] && tee[0] < tee[2] && tee[2] <= x1 &&
	     narrow[1] == y0 && narrow[3] == y1 && tee[1] == y0 && tee[3] == y1) {
		return {}, false
	}
	bg := origin_pixel(ref, stride, bg_x, y0)
	ink = {x1, y1, x0, y0}
	painted, tee_ink := true, false
	for y in y0 ..< y1 {
		for x in x0 ..< x1 {
			a, b := origin_pixel(sample, stride, x, y), origin_pixel(ref, stride, x, y)
			if a == b {
				tee_ink = tee_ink || (tee[0] <= x && x < tee[2] && a != bg)
				continue
			}
			painted = painted && a != bg
			ink[0], ink[1] = min(ink[0], x), min(ink[1], y)
			ink[2], ink[3] = max(ink[2], x + 1), max(ink[3], y + 1)
		}
	}
	if !(painted && tee_ink && wide_left < ink[0] && ink[0] < ink[2] && ink[2] < wide_right &&
	     ink[2] - ink[0] <= narrow[2] - narrow[0] &&
	     f64(ink[3] - ink[1]) < f64(search.h) * scale / 4) {
		return ink, false
	}
	for y in y0 ..< y1 {
		if origin_pixel(sample, stride, ink[0] - 1, y) != origin_pixel(ref, stride, ink[0] - 1, y) ||
		   origin_pixel(sample, stride, ink[2], y) != bg || origin_pixel(ref, stride, ink[2], y) != bg {
			return ink, false
		}
	}
	for x in ink[0] ..< ink[2] {
		blank := true
		for y in y0 ..< y1 {
			blank = blank && origin_pixel(ref, stride, x, y) == bg
		}
		if blank {return ink, true}
	}
	return ink, false
}

log_origin_row :: proc(label: string, pixels: []u8, m: win.Metrics, row: [4]int) {
	x0, y0, x1, y1 := row[0], row[1], row[2], row[3]
	if len(pixels) != m.pixel_w * m.pixel_h * 4 ||
	   x0 < 0 || x0 >= x1 || x1 > m.pixel_w || y0 < 0 || y0 >= y1 || y1 > m.pixel_h {return}
	for y in y0 ..< y1 {
		start, end := (y * m.pixel_w + x0) * 4, (y * m.pixel_w + x1) * 4
		fmt.printfln("O1 %gx %s y=%d x=%d..%d BGRA=%02x", m.scale, label, y, x0, x1, string(pixels[start:end]))
	}
}

origin_pair :: proc(t: ^testing.T, s: ^Scene, b: ^host.Pane_Box, h: host.Lasso_Handle, ref: ^Origin_Reference_Frame, scroll: f64) -> (first, last: [4]f64, ok: bool) {
	defer origin_reference_release(ref)
	px, drawn := settled(s)
	defer delete(px)
	if !testing.expectf(t, drawn, "O1 %gx settled frame at scroll %g", s.m.scale, scroll) {return {}, {}, false}
	p, placed := origin_placement(t, s, b, h, px, FIRST, scroll)
	if !placed {return {}, {}, false}
	stop, stop_found := rich_editor.bounds_for_range(&b.panel, {10, 11})
	letter, letter_found := rich_editor.bounds_for_range(&b.panel, {9, 10})
	if !testing.expectf(t, stop_found && letter_found, "O1 %gx paired search ranges at scroll %g", s.m.scale, scroll) {
		return {}, {}, false
	}
	scale := s.m.scale
	search := origin_pixel_rect(stop, scale)
	row := [4]int{
		int(math.floor(p.clip[0] * scale)), search[1], int(math.ceil(p.clip[2] * scale)), search[3],
	}
	fmt.printfln("O1 %gx scroll=%g first stop reference=%v sample=%v", scale, scroll, ref.placement.first, p.first)
	matched := testing.expect_value(t, p, ref.placement)
	ink, found := paired_stop_ink(px, ref.pixels, p, row, stop, letter)
	_, identical := paired_stop_ink(px, px, p, row, stop, letter)
	_, swapped := paired_stop_ink(ref.pixels, px, p, row, stop, letter)
	_, wrong_search := paired_stop_ink(px, ref.pixels, p, row, letter, letter)
	measured := testing.expectf(t, found && !identical && !swapped && !wrong_search,
		"O1 %gx paired stop at scroll %g: found=%v identical=%v swapped=%v wrong search=%v",
		scale, scroll, found, identical, swapped, wrong_search)
	fmt.printfln("O1 %gx scroll=%g last stop ink=%v (%d px) search=%v (%d px) row=%v",
		scale, scroll, ink, max(0, ink[2] - ink[0]), search, search[2] - search[0], row)
	if !matched || !measured {
		log_origin_row("sample", px, s.m, row)
		log_origin_row("reference", ref.pixels, ref.placement.metrics, row)
		return {}, {}, false
	}
	return p.first, {f64(ink[0]) / scale, f64(ink[1]) / scale, f64(ink[2]) / scale, f64(ink[3]) / scale}, true
}

// The published boxes only enter the assertions. The stroke uses window
// points taken from the ink and goes through normal workspace pointer routing.
stroke_ink :: proc(t: ^testing.T, s: ^Scene, seen: ^Seen, ink: [4]f64, want_text: string, want_range: lasso.Text_Range) {
	seen^ = {}
	trace_ink(s, ink)
	got := seen_text(seen)
	fmt.printfln("O1 %gx ink=%v events=%d kind=%v text=%q range_count=%d range=%v",
		s.m.scale, ink, seen.count, seen.kind, got, seen.range_count, seen.first_range)
	testing.expect_value(t, seen.count, 1)
	testing.expect_value(t, seen.kind, lasso.Event_Kind.Emitted)
	testing.expectf(t, got == want_text, "O1 %gx painted stroke: got %q, want %q", s.m.scale, got, want_text)
	testing.expect_value(t, seen.range_count, 1)
	testing.expect_value(t, seen.first_range, want_range)
}

trace_ink :: proc(s: ^Scene, ink: [4]f64) {
	x0, y0, x1, y1 := ink[0] - 1, ink[1] - 1, ink[2] + 1, ink[3] + 1
	pointer_at(s, .Down, {x0, y0})
	pointer_at(s, .Move, {x1, y0})
	pointer_at(s, .Move, {x1, y1})
	pointer_at(s, .Move, {x0, y1})
	pointer_at(s, .Up, {x0, y1})
}

// Compare the settled projection and strokes with paint at this scroll
// position. Copy only the ink coordinates out of the readback.
rich_origin_frame :: proc(t: ^testing.T, s: ^Scene, b: ^host.Pane_Box, h: host.Lasso_Handle, seen: ^Seen, ref: ^Origin_Reference_Frame, scroll: f64) -> (wheel_at: [2]f64, ok: bool) {
	first, last, paired := origin_pair(t, s, b, h, ref, scroll)
	if !paired {return {}, false}
	frame, stamp, live := host.lasso_frame(&s.ws, h)
	if !testing.expect(t, live && frame.revision != 0 && len(frame.targets) > 0) {return {}, false}
	centres := [2][2]f64{ink_centre(first), ink_centre(last)}
	covered: [2]bool
	tc := b.panel.text_clip
	clip := [4]f64{f64(tc.x), f64(tc.y), f64(tc.x) + f64(tc.width), f64(tc.y) + f64(tc.height)}
	fmt.printfln("O1 %gx scroll=%g revision=%d stamp=%v body=%v clip=%v",
		s.m.scale, scroll, frame.revision, stamp, b.body, clip)
	for tg in frame.targets {
		box := [4]f64{
			b.body.x + f64(tg.box.x0), b.body.y + f64(tg.box.y0),
			b.body.x + f64(tg.box.x1), b.body.y + f64(tg.box.y1),
		}
		testing.expectf(t, box[0] >= clip[0] && box[1] >= clip[1] &&
			box[2] <= clip[2] && box[3] <= clip[3], "O1 target %v outside clip %v", box, clip)
		if tg.kind != .Text || tg.id != 1 {continue}
		fmt.printfln("O1 line 1 target %d–%d window box=%v", tg.from, tg.to, box)
		for offset, i in ([2]uint{6, 12}) {
			at := centres[i]
			covered[i] = covered[i] || (tg.from <= offset && offset < tg.to &&
				box[0] <= at[0] && at[0] <= box[2] && box[1] <= at[1] && at[1] <= box[3])
		}
	}

	stroke_ink(t, s, seen, first, "Aé猫.", {1, 0, 7})
	stroke_ink(t, s, seen, last, " Next.", {1, 7, 13})
	stroke_ink(t, s, seen, {first[0], min(first[1], last[1]), last[2], max(first[3], last[3])}, FIRST, {1, 0, 13})
	testing.expectf(t, covered[0] && covered[1], "O1 %gx full-stop centres %v covered by matching byte targets: %v",
		s.m.scale, centres, covered)
	return centres[0], true
}

open_origin_scene :: proc(t: ^testing.T, s: ^Scene, seen: ^Seen, scale: int, line, filler: string, camera_room := false) -> (host.Lasso_Handle, bool) {
	body, berr := strings.concatenate({"\n", line, "\n\n", filler})
	if !testing.expect_value(t, berr, nil) {return {}, false}
	defer delete(body)
	specs := [3]host.Pane_Spec{
		{kind = .Code, title = "Left", width = strip.fixed_width(400)},
		{kind = .Rich, title = "Rich", width = strip.proportion(1, 3), rich_text = body},
		{kind = .Document, title = "Right", width = strip.fixed_width(400), doc_text = "Right."},
	}
	fixture := specs[:] if camera_room else specs[1:2]
	if !testing.expect(t, scene_open(s, fixture, scale)) {return {}, false}
	key := s.ws.dec_keys[1 if camera_room else 0]
	if !testing.expect_value(t, host.focus(&s.ws, key, s.now), host.Error.None) {return {}, false}
	h, err := host.attach_lasso(&s.ws, key, el.Sink{seen, collect})
	if !testing.expect_value(t, err, host.Error.None) {return {}, false}
	return h, true
}

origin_wheel :: proc(t: ^testing.T, s: ^Scene, at: [2]f64, step: f64) -> bool {
	s.now += 100
	return testing.expect(t, sw.host_wheel(&s.app.host, {pos = at, dy = -step, precise = true}, s.now))
}

// Only copied placement and the two owned readbacks survive the reference scene.
read_origin_reference :: proc(t: ^testing.T, scale: int, filler: string, frames: ^[2]Origin_Reference_Frame) -> bool {
	s: Scene
	seen: Seen // lifetime: the sink is detached before this local goes out of scope
	defer testing.expect(t, scene_close(&s))
	h, opened := open_origin_scene(t, &s, &seen, scale, ORIGIN_REFERENCE, filler)
	if !opened {return false}
	defer testing.expect_value(t, host.detach_lasso(&s.ws, h), host.Error.None)
	if !testing.expect_value(t, host.set_lasso_overlay(&s.ws, h, true), host.Error.None) {return false}
	b := s.ws.boxes[0]
	step := 0.5 / s.m.scale
	for scroll, i in ([2]f64{0, step}) {
		px, drawn := settled(&s)
		if !testing.expectf(t, drawn, "O1 %gx settled reference at scroll %g", s.m.scale, scroll) {
			delete(px)
			return false
		}
		p, placed := origin_placement(t, &s, b, h, px, ORIGIN_REFERENCE, scroll)
		if !placed {
			delete(px)
			return false
		}
		frames[i] = {placement = p, pixels = px}
		if i == 0 && !origin_wheel(t, &s, ink_centre(p.first), step) {return false}
	}
	return true
}

rich_painted_origin :: proc(t: ^testing.T, scale: int) {
	filler, ferr := strings.repeat("filler line\n", 80)
	if !testing.expect_value(t, ferr, nil) {return}
	defer delete(filler)
	refs: [2]Origin_Reference_Frame
	defer {
		for &ref in refs {origin_reference_release(&ref)}
	}
	if !read_origin_reference(t, scale, filler, &refs) {return}

	s: Scene
	seen: Seen // lifetime: the sink is detached before this local goes out of scope
	defer testing.expect(t, scene_close(&s))
	h, opened := open_origin_scene(t, &s, &seen, scale, FIRST, filler)
	if !opened {return}
	defer testing.expect_value(t, host.detach_lasso(&s.ws, h), host.Error.None)
	if !testing.expect_value(t, host.set_lasso_overlay(&s.ws, h, true), host.Error.None) {return}
	b := s.ws.boxes[0]
	at, ready := rich_origin_frame(t, &s, b, h, &seen, &refs[0], 0)
	if !ready {return}

	// Cross the first device-pixel boundary. The raw position is half a point
	// at 1x and a quarter at 2x, and the painted translation moves by one pixel.
	translation: f64
	{
		view, current := rich_editor.view(&b.panel)
		if !testing.expect(t, current) {return}
		translation = view.translation
	}
	revision := b.panel.plan.revision
	step := 0.5 / s.m.scale
	if !origin_wheel(t, &s, at, step) {return}
	_, drawn := rich_origin_frame(t, &s, b, h, &seen, &refs[1], step)
	if !drawn {return}
	next, next_current := rich_editor.view(&b.panel)
	testing.expect(t, next_current && b.panel.plan.revision > revision)
	testing.expect_value(t, next.translation, translation - 1 / s.m.scale)
	fmt.printfln("O1 %dx pixel step: translation %g to %g", scale, translation, next.translation)
}

FRACTIONAL_STEP :: 1.0 / 16

fractional_run :: proc(frame: lasso.Frame) -> (lasso.Target, bool) {
	for tg in frame.targets {
		if tg.kind == .Text && tg.id == 1 && tg.from == 0 && tg.to == 7 {return tg, true}
	}
	return {}, false
}

// Only scalar values and the copied target survive these queries.
Fractional_Publication :: struct {
	stamp:              el.Stamp,
	run:                lasso.Target,
	target_count:       int,
	revision, plan_rev: u64,
	layout_gen:         u64,
	publishes:          u64,
	translation:       f64,
}

fractional_setup :: proc(t: ^testing.T, s: ^Scene, b: ^host.Pane_Box, h: host.Lasso_Handle, p: Origin_Placement) -> (Fractional_Publication, bool) {
	app_host := &s.app.host
	snap, normal := ctl.snapshot(&app_host.ctl)
	view, current := rich_editor.view(&b.panel)
	frame, stamp, live := host.lasso_frame(&s.ws, h)
	run, found := fractional_run(frame)
	block, text_ok := host.lasso_block_text(&s.ws, h, stamp, run.id)
	at := ink_centre(p.first)
	hit, hit_ok := sw.host_hit_at(app_host, at)
	in_content := p.clip[0] <= at[0] && at[0] < p.clip[2] && p.clip[1] <= at[1] && at[1] < p.clip[3] &&
		p.body[0] <= at[0] && at[0] < p.body[0] + p.body[2] && p.body[1] <= at[1] && at[1] < p.body[1] + p.body[3]
	inside_run := b.body.x + f64(run.box.x0) <= at[0] && at[0] <= b.body.x + f64(run.box.x1) &&
		b.body.y + f64(run.box.y0) <= at[1] && at[1] <= b.body.y + f64(run.box.y1)
	run_clipped := b.body.x + f64(run.box.x0) >= p.clip[0] && b.body.x + f64(run.box.x1) <= p.clip[2] &&
		b.body.y + f64(run.box.y0) >= p.clip[1] && b.body.y + f64(run.box.y1) <= p.clip[3]
	if !testing.expectf(t, current && live && found && text_ok && block == FIRST && in_content && inside_run && run_clipped &&
	   hit_ok && hit.id == b.host_id && b.panel.plan.revision != 0 && frame.revision != 0 &&
	   stamp.lifetime == h.lifetime && stamp.surface == frame.revision &&
	   p.scroll == 0 && view.inputs.scroll_y == 0 && view.translation == f64(view.inputs.viewport.y) &&
	   view.inputs.pixel_scale == f32(s.m.scale) && view.total_height - f32(view.inputs.viewport.h) > 1 &&
	   normal && snap.mode.kind == .Normal && app_host.active && b.focused && b.panel.focused && !app_host.anim &&
	   ctl.pan_phase(&app_host.ctl) == .Idle && !app_host.ctl.wheel_pending &&
	   !app_host.child_cap.active && !app_host.win_capture &&
	   app_host.pend_up == nil && !app_host.replay_has &&
	   s.ws.st.held == 0 && !s.ws.pointer.driving && !s.ws.pointer.draining && !b.panel.comp.active &&
	   !b.panel.dragging && b.video == nil && el.phase(&b.lasso.att) == .Idle && !s.ws.failed && !app_host.failed,
	   "F1 %gx setup: live=%v text=%q actual wheel hit=%v content=%v run=%v clip=%v scroll=%g headroom=%g",
	   s.m.scale, live, block, hit_ok, in_content, run, p.clip, p.scroll, view.total_height - f32(view.inputs.viewport.h)) {
		return {}, false
	}
	fmt.printfln("F1 %gx setup passed: plan=%d layout=%d translation=%g stamp=%v run=%v body=%v clip=%v ink=%v",
		s.m.scale, b.panel.plan.revision, b.panel.layout_gen, view.translation, stamp, run, p.body, p.clip, p.first)
	return {
		stamp = stamp, run = run, target_count = len(frame.targets), revision = frame.revision,
		plan_rev = b.panel.plan.revision, layout_gen = b.panel.layout_gen,
		publishes = b.lasso.att.publishes, translation = view.translation,
	}, true
}

fractional_same_pixel :: proc(t: ^testing.T, s: ^Scene, b: ^host.Pane_Box, h: host.Lasso_Handle, at: [2]f64, old: Fractional_Publication, step: int) -> bool {
	app_host := &s.app.host
	gen, demand, seq := app_host.lc.gen, app_host.lc.demand, s.seq
	raw := f32(step) * FRACTIONAL_STEP
	if !origin_wheel(t, s, at, FRACTIONAL_STEP) {return false}
	{
		view, current := rich_editor.view(&b.panel)
		if !testing.expectf(t, current && !app_host.failed && !s.ws.failed && b.panel.scroll_y == raw &&
		   view.inputs.scroll_y == raw && view.translation == old.translation && b.panel.plan.revision == old.plan_rev &&
		   b.panel.layout_gen == old.layout_gen && app_host.lc.gen == gen && app_host.lc.demand == demand &&
		   s.seq == seq && b.lasso.att.publishes == old.publishes,
		   "F1 %gx step %d adoption: current=%v raw=%g view_raw=%g translation=%g plan=%d layout=%d gen=%d demand=%d seq=%d publishes=%d",
		   s.m.scale, step, current, b.panel.scroll_y, view.inputs.scroll_y, view.translation,
		   b.panel.plan.revision, b.panel.layout_gen, app_host.lc.gen, app_host.lc.demand, s.seq, b.lasso.att.publishes) {
			return false
		}
		fmt.printfln("F1 %gx step %d adoption passed: raw=%g view_raw=%g translation=%g plan=%d layout=%d gen=%d demand=%d seq=%d publishes=%d",
			s.m.scale, step, raw, view.inputs.scroll_y, view.translation, old.plan_rev, old.layout_gen, gen, demand, seq, old.publishes)
	}

	// Both queries use the attached workspace before any pointer or repaint.
	// The text query deliberately uses the saved stamp even when frame fails.
	frame, stamp, live := host.lasso_frame(&s.ws, h)
	block, text_ok := host.lasso_block_text(&s.ws, h, old.stamp, old.run.id)
	live_ok := testing.expectf(t, live, "F1 %gx step %d immediate lasso_frame liveness", s.m.scale, step)
	same_text := testing.expectf(t, text_ok && block == FIRST,
		"F1 %gx step %d immediate lasso_block_text original stamp: found=%v text=%q, want %q",
		s.m.scale, step, text_ok, block, FIRST)
	foreign_stamp := old.stamp
	foreign_stamp.lifetime = 0
	_, foreign_ok := host.lasso_block_text(&s.ws, h, foreign_stamp, old.run.id)
	testing.expect(t, !foreign_ok, "F1 foreign stamp rejected")
	if !live_ok || !same_text {return false}
	run, found := fractional_run(frame)
	fmt.printfln("F1 %gx step %d immediate queries: stamp=%v revision=%d run=%v block=%q",
		s.m.scale, step, stamp, frame.revision, run, block)
	return testing.expectf(t, found && run == old.run && stamp == old.stamp &&
		frame.revision == old.revision && len(frame.targets) == old.target_count,
		"F1 %gx step %d immediate geometry: stamp=%v revision=%d run=%v", s.m.scale, step, stamp, frame.revision, run)
}

fractional_stale :: proc(t: ^testing.T, s: ^Scene, h: host.Lasso_Handle, stamp: el.Stamp, why: string) {
	_, _, live := host.lasso_frame(&s.ws, h)
	_, text_ok := host.lasso_block_text(&s.ws, h, stamp, 1)
	testing.expectf(t, !live, "F1 %gx %s old frame rejected", s.m.scale, why)
	testing.expectf(t, !text_ok, "F1 %gx %s old stamp rejected", s.m.scale, why)
}

fractional_sentence :: proc(t: ^testing.T, s: ^Scene, seen: ^Seen, count: int) {
	testing.expect_value(t, seen.count, count)
	testing.expect_value(t, seen.kind, lasso.Event_Kind.Emitted)
	testing.expectf(t, seen_text(seen) == "Aé猫.", "F1 %gx painted first stop: %q", s.m.scale, seen_text(seen))
	testing.expect_value(t, seen.range_count, 1)
	testing.expect_value(t, seen.first_range, lasso.Text_Range{1, 0, 7})
}

fractional_wheel_sequence :: proc(t: ^testing.T, s: ^Scene, b: ^host.Pane_Box, h: host.Lasso_Handle, seen: ^Seen, reference: Origin_Placement) -> (f64, bool) {
	p: Origin_Placement
	{
		px, drawn := settled(s)
		defer delete(px)
		if !testing.expect(t, drawn, "F1 initial offscreen frame") {return 0, false}
		placed: bool
		p, placed = origin_placement(t, s, b, h, px, FIRST, 0)
		if !placed || !testing.expect_value(t, p, reference) {return 0, false}
	}
	old, ready := fractional_setup(t, s, b, h, p)
	if !ready {return 0, false}
	at := ink_centre(p.first)
	if !fractional_same_pixel(t, s, b, h, at, old, 1) {return 0, false}

	seq := s.seq
	trace_ink(s, p.first)
	fractional_sentence(t, s, seen, 1)
	{
		_, stamp, live := host.lasso_frame(&s.ws, h)
		testing.expect(t, live && stamp == old.stamp && s.seq == seq && b.lasso.att.publishes == old.publishes,
			"F1 same-pixel stroke emits against the original publication before paint")
	}
	if !repaint(t, s) {return 0, false}
	tie := 8 / int(s.m.scale)
	for step in 2 ..< tie {
		if !fractional_same_pixel(t, s, b, h, at, old, step) {return 0, false}
	}

	app_host := &s.app.host
	gen, demand := app_host.lc.gen, app_host.lc.demand
	seq = s.seq
	if !origin_wheel(t, s, at, FRACTIONAL_STEP) {return 0, false}
	scroll := f64(tie) * FRACTIONAL_STEP
	if !testing.expectf(t, f64(b.panel.scroll_y) == scroll && !app_host.failed && !s.ws.failed &&
	   app_host.lc.gen > gen && app_host.lc.demand > demand && s.seq == seq && b.lasso.att.publishes == old.publishes,
	   "F1 %gx tie at step %d: raw=%g gen=%d→%d demand=%d→%d seq=%d",
	   s.m.scale, tie, b.panel.scroll_y, gen, app_host.lc.gen, demand, app_host.lc.demand, s.seq) {
		return 0, false
	}
	fractional_stale(t, s, h, old.stamp, "pixel boundary")
	// Saved ink translated by the expected device pixel. No readback occurs
	// between the boundary wheel and the release.
	ink := p.first
	ink[1] -= 1 / s.m.scale
	ink[3] -= 1 / s.m.scale
	trace_ink(s, ink)
	_, armed := host.lasso_wake(&s.ws, h)
	testing.expect(t, armed && el.phase(&b.lasso.att) == .Pending && seen.count == 1 &&
		s.seq == seq && b.lasso.att.publishes == old.publishes, "F1 tie release waits for a frame")
	{
		px, drawn := settled(s)
		defer delete(px)
		if !testing.expect(t, drawn && s.seq == seq + 1, "F1 first frame after tie release") {return 0, false}
		placed, ok := origin_placement(t, s, b, h, px, FIRST, scroll)
		if !ok {return 0, false}
		testing.expect_value(t, placed.first, ink)
		testing.expect_value(t, placed.translation, old.translation - 1 / s.m.scale)
		frame, stamp, live := host.lasso_frame(&s.ws, h)
		run, found := fractional_run(frame)
		_, stale_text := host.lasso_block_text(&s.ws, h, old.stamp, old.run.id)
		testing.expect(t, live && found && stamp != old.stamp && frame.revision > old.revision &&
			b.panel.plan.revision > old.plan_rev && b.lasso.att.publishes == old.publishes + 1 && !stale_text,
			"F1 tie publishes a fresh plan, frame and stamp and rejects the original stamp")
		for tg in frame.targets {
			box := tg.box
			testing.expect(t, placed.clip[0] <= b.body.x + f64(box.x0) && b.body.x + f64(box.x1) <= placed.clip[2] &&
				placed.clip[1] <= b.body.y + f64(box.y0) && b.body.y + f64(box.y1) <= placed.clip[3],
				"F1 tie targets are clipped to the effective text clip")
		}
		fmt.printfln("F1 %gx tie settled: step=%d translation=%g plan=%d stamp=%v run=%v events=%d",
			s.m.scale, tie, placed.translation, b.panel.plan.revision, stamp, run, seen.count)
	}
	fractional_sentence(t, s, seen, 2)
	_, armed = host.lasso_wake(&s.ws, h)
	testing.expect(t, !armed && el.phase(&b.lasso.att) == .Idle)
	if !repaint(t, s) {return 0, false}
	testing.expect_value(t, seen.count, 2)
	return scroll, true
}

Fractional_Geometry :: enum {Body_Origin, Text_Clip, Cut_Line}

fractional_geometry :: proc(t: ^testing.T, s: ^Scene, b: ^host.Pane_Box, change: Fractional_Geometry) -> bool {
	h := &s.app.host
	switch change {
	case .Body_Origin:
		s.now += 100
		return testing.expect_value(t, sw.host_command(h, strip.cmd_set_camera_x(16), s.now), sw.Host_Status.Ok)
	case .Text_Clip, .Cut_Line:
		width := 140 if change == .Text_Clip else 75
		// Limit the host's effective clip without changing drawable metrics.
		h.cfg.clip = gest.Rect{0, 0, f32(b.body.x) + f32(width), f32(s.m.height)}
		sw.host_damage(h)
		return true
	}
	return false
}

fractional_reference :: proc(t: ^testing.T, scale: int, filler: string, start: ^Origin_Placement,
                             refs: ^[2]Origin_Reference_Frame, cut: ^Origin_Placement) -> bool {
	s: Scene
	seen: Seen // lifetime: detached before scene close and before this local expires
	defer testing.expect(t, scene_close(&s))
	h, opened := open_origin_scene(t, &s, &seen, scale, ORIGIN_REFERENCE, filler, true)
	if !opened {return false}
	defer testing.expect_value(t, host.detach_lasso(&s.ws, h), host.Error.None)
	if !testing.expect_value(t, host.set_lasso_overlay(&s.ws, h, true), host.Error.None) {return false}
	b := s.ws.boxes[1]
	{
		px, drawn := settled(&s)
		defer delete(px)
		if !testing.expect(t, drawn, "F1 reference initial frame") {return false}
		p, placed := origin_placement(t, &s, b, h, px, ORIGIN_REFERENCE, 0)
		if !placed {return false}
		start^ = p
	}
	tie := 8 / scale
	for _ in 0 ..< tie {
		if !origin_wheel(t, &s, ink_centre(start.first), FRACTIONAL_STEP) {return false}
	}
	scroll := f64(tie) * FRACTIONAL_STEP
	if !repaint(t, &s) {return false}
	for change in Fractional_Geometry {
		if !fractional_geometry(t, &s, b, change) {return false}
		px, drawn := settled(&s)
		retained := false
		defer if !retained {delete(px)}
		if !testing.expectf(t, drawn, "F1 %gx reference geometry %v", s.m.scale, change) {return false}
		p, placed := origin_placement(t, &s, b, h, px, ORIGIN_REFERENCE, scroll)
		if !placed {return false}
		if change == .Cut_Line {
			cut^ = p
		} else {
			refs[int(change)] = {placement = p, pixels = px}
			retained = true
		}
	}
	return testing.expect_value(t, seen.count, 0)
}

// Isolate each live-key field while keeping the editor view current. Restore
// the test fixture before exercising the real camera or clip change and draw.
fractional_geometry_fence :: proc(t: ^testing.T, s: ^Scene, b: ^host.Pane_Box, h: host.Lasso_Handle,
                                  stamp: el.Stamp, change: Fractional_Geometry, translation: f64) {
	switch change {
	case .Body_Origin:
		saved := b.body.x
		b.body.x += 1
		defer b.body.x = saved
		view, current := rich_editor.view(&b.panel)
		testing.expect(t, current && view.translation == translation, "F1 origin only keeps the editor view current")
		fractional_stale(t, s, h, stamp, "origin only")
	case .Text_Clip:
		saved := b.panel.text_clip.width
		b.panel.text_clip.width -= 1
		defer b.panel.text_clip.width = saved
		view, current := rich_editor.view(&b.panel)
		testing.expect(t, current && view.translation == translation, "F1 clip only keeps the editor view current")
		fractional_stale(t, s, h, stamp, "clip only")
	case .Cut_Line:
		return
	}
}

fractional_check_geometry :: proc(t: ^testing.T, s: ^Scene, b: ^host.Pane_Box, h: host.Lasso_Handle, seen: ^Seen,
                                 scroll: f64, refs: ^[2]Origin_Reference_Frame, cut_ref: Origin_Placement) -> bool {
	for change in Fractional_Geometry {
		old: el.Stamp
		body, clip: [4]f64
		translation: f64
		last_end: f64
		{
			frame, stamp, live := host.lasso_frame(&s.ws, h)
			view, current := rich_editor.view(&b.panel)
			if !testing.expect(t, current && live) {return false}
			old, translation = stamp, view.translation
			body = {b.body.x, b.body.y, b.body.w, b.body.h}
			tc := b.panel.text_clip
			clip = {tc.x, tc.y, tc.width, tc.height}
			for tg in frame.targets {
				if tg.kind == .Text && tg.id == 1 && tg.from == 8 && tg.to == 13 {
					last_end = b.body.x + f64(tg.box.x1)
				}
			}
		}
		fractional_geometry_fence(t, s, b, h, old, change, translation)
		if !fractional_geometry(t, s, b, change) {return false}
		if change == .Cut_Line {
			px, drawn := settled(s)
			defer delete(px)
			if !testing.expect(t, drawn, "F1 cut line frame") {return false}
			p, placed := origin_placement(t, s, b, h, px, FIRST, scroll)
			if !placed || !testing.expect_value(t, p, cut_ref) {return false}
		} else {
			_, painted := rich_origin_frame(t, s, b, h, seen, &refs[int(change)], scroll)
			if !painted {return false}
		}
		view, current := rich_editor.view(&b.panel)
		frame, stamp, live := host.lasso_frame(&s.ws, h)
		_, stale_text := host.lasso_block_text(&s.ws, h, old, 1)
		testing.expectf(t, current && view.translation == translation && live && stamp != old && !stale_text,
			"F1 %gx %v translated=%g prior=%g stamp=%v old=%v old text=%v",
			s.m.scale, change, view.translation, translation, stamp, old, stale_text)
		tc := b.panel.text_clip
		if change == .Body_Origin {
			testing.expect(t, b.body.x != body[0] && b.body.y == body[1] && b.body.w == body[2] && b.body.h == body[3])
		} else {
			testing.expect_value(t, [4]f64{b.body.x, b.body.y, b.body.w, b.body.h}, body)
			testing.expect(t, tc.x == clip[0] && tc.y == clip[1] && tc.width < clip[2] && tc.height == clip[3])
		}
		if change == .Cut_Line {
			right := tc.x + tc.width
			clipped_run := false
			for tg in frame.targets {
				end := b.body.x + f64(tg.box.x1)
				testing.expect(t, end <= right, "F1 target stays inside the cut line's clip")
				if tg.kind == .Text && tg.id == 1 && tg.from == 8 && tg.to == 13 {
					clipped_run = end == right && end < last_end
				}
			}
			testing.expectf(t, clipped_run, "F1 %gx second run ends at the cut edge %g (prior %g)", s.m.scale, right, last_end)
		}
	}
	return true
}

fractional_final_fences :: proc(t: ^testing.T, s: ^Scene, b: ^host.Pane_Box, h: host.Lasso_Handle) -> bool {
	_, stamp, live := host.lasso_frame(&s.ws, h)
	if !testing.expect(t, live) || !testing.expect(t, sw.host_key(&s.app.host, {code = 7, text = "x"}, s.now)) {return false}
	fractional_stale(t, s, h, stamp, "edit")
	if !repaint(t, s) {return false}

	_, stamp, live = host.lasso_frame(&s.ws, h)
	if !testing.expect(t, live) ||
	   !testing.expect_value(t, rich_editor.dispatch(&b.panel, {kind = .Mark, text = "に"}).err, rich_editor.Error.None) {
		return false
	}
	fractional_stale(t, s, h, stamp, "IME mark")
	if !repaint(t, s) {return false}
	_, stamp, live = host.lasso_frame(&s.ws, h)
	if !testing.expect(t, live) ||
	   !testing.expect_value(t, rich_editor.dispatch(&b.panel, {kind = .Cancel}).err, rich_editor.Error.None) {
		return false
	}
	fractional_stale(t, s, h, stamp, "IME cancel")
	if !repaint(t, s) {return false}

	_, stamp, live = host.lasso_frame(&s.ws, h)
	if !testing.expect(t, live) {return false}
	s.m.height -= 20
	s.m.pixel_h = int(s.m.height * s.m.scale)
	s.m.revision += 1
	sw.host_resize(&s.app.host, sw.metrics_in(s.m), s.now)
	if !repaint(t, s) {return false}
	_, resized, resized_live := host.lasso_frame(&s.ws, h)
	_, old_text := host.lasso_block_text(&s.ws, h, stamp, 1)
	if !testing.expect(t, resized_live && resized != stamp && !old_text, "F1 resized frame rejects the old stamp") {return false}
	if !testing.expect_value(t, host.lasso_revoke(&s.ws, h), host.Error.None) {return false}
	fractional_stale(t, s, h, resized, "revoke")
	return repaint(t, s)
}

rich_fractional_scroll :: proc(t: ^testing.T, scale: int) {
	filler, ferr := strings.repeat("filler line\n", 80)
	if !testing.expect_value(t, ferr, nil) {return}
	defer delete(filler)
	refs: [2]Origin_Reference_Frame
	defer {
		for &ref in refs {origin_reference_release(&ref)}
	}
	start, cut: Origin_Placement
	if !fractional_reference(t, scale, filler, &start, &refs, &cut) {return}

	s: Scene
	seen: Seen // lifetime: detached before scene close and before this local expires
	defer testing.expect(t, scene_close(&s))
	h, opened := open_origin_scene(t, &s, &seen, scale, FIRST, filler, true)
	if !opened {return}
	detached := false
	defer if !detached {testing.expect_value(t, host.detach_lasso(&s.ws, h), host.Error.None)}
	if !testing.expect_value(t, host.set_lasso_overlay(&s.ws, h, true), host.Error.None) {return}
	b := s.ws.boxes[1]
	scroll, ok := fractional_wheel_sequence(t, &s, b, h, &seen, start)
	if !ok {return}
	if !fractional_check_geometry(t, &s, b, h, &seen, scroll, &refs, cut) ||
	   !fractional_final_fences(t, &s, b, h) {return}
	_, stamp, live := host.lasso_frame(&s.ws, h)
	if !testing.expect(t, live) {return}
	detached = testing.expect_value(t, host.detach_lasso(&s.ws, h), host.Error.None)
	fractional_stale(t, &s, h, stamp, "detach")
}

run_scale :: proc(t: ^testing.T, scale: int) {
	rich_painted_origin(t, scale)
	rich_fractional_scroll(t, scale)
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
