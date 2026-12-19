#+build darwin
package main

// Public consumer: two overlapping editable documents rendered through
// the production composer into real Gekko targets, read back after
// completion and probed at independent coordinates. Prints
// SPACE_PAINT_CONSUMER_OK only after every effect checks.

import "core:fmt"
import "core:math"
import "core:os"
import "core:strings"
import sp ".."
import space "../../space"
import se "../../space_editor"
import re "../../rich_editor"
import rc "../../rich_commands"
import typography "../../typography"
import gt "../../../vendor/gekko/gputest"
import gpu "../../../vendor/gekko/gpu"
import proj "../../../vendor/gekko/projected"

Provider :: struct {
	fx:            ^gt.Fixture,
	colors:        [2][32]gt.Color,
	live:          [2][32]bool,
	cookies:       [2][32]u64,
	next_cookie:   u64,
	makes:         int,
	releases:      int,
	fail_next:     bool,
	close_host:    ^se.Host,
	probed_close:  bool,
	probe_status:  se.Status,
}

provider_make :: proc(user: rawptr, bank: int, cell: int, pixels: [2]int) -> (sp.Lease, bool) {
	p := (^Provider)(user)
	if p.probed_close && p.close_host != nil {
		p.probe_status = se.close(p.close_host)
		p.probed_close = false
	}
	if p.fail_next {
		p.fail_next = false
		return {}, false
	}
	color := &p.colors[bank][cell]
	if st := gt.make_color(p.fx, color, pixels, .Private, sampled = true); st != .Ok {
		return {}, false
	}
	cookie := p.next_cookie
	p.next_cookie += 1
	p.live[bank][cell] = true
	p.cookies[bank][cell] = cookie
	p.makes += 1
	return sp.Lease{cookie = cookie, texture = gt.target(color)}, true
}

provider_release :: proc(user: rawptr, lease: sp.Lease) {
	p := (^Provider)(user)
	for bi in 0 ..< 2 {
		for ci in 0 ..< 32 {
			if p.live[bi][ci] && p.cookies[bi][ci] == lease.cookie {
				_ = gt.release_color(&p.colors[bi][ci])
				p.live[bi][ci] = false
				p.releases += 1
				return
			}
		}
	}
}

Held :: struct {
	ticket: sp.Ticket,
	k:      gt.Command,
	dst:    gt.Color,
	active: bool,
}

Ctx :: struct {
	ok:       bool,
	checks:   int,
	fx:       gt.Fixture,
	comp:     sp.Composer,
	host:     se.Host,
	prov:     Provider,
	dst:      gt.Color,
	dst_size: [2]int,
	held:     [2]Held,
	back:     se.Key,
	front:    se.Key,
	epoch:    u64,
}

check :: proc(c: ^Ctx, cond: bool, format: string, args: ..any) {
	c.checks += 1
	if !cond {
		c.ok = false
		fmt.eprintfln("FAIL: %s", fmt.tprintf(format, ..args))
	}
}

check_sp :: proc(c: ^Ctx, res: sp.Result, msg: string) {
	check(c, res.status == .Ok, "%s: %v domain %v original %d", msg, res.status, res.domain, res.original)
}

check_se :: proc(c: ^Ctx, st: se.Status, msg: string) {
	check(c, st == .Ok, "%s: %v", msg, st)
}

ensure_dst :: proc(c: ^Ctx, size: [2]int) -> bool {
	if c.dst_size == size && gt.target(&c.dst) != nil {
		return true
	}
	if c.dst_size != {} {
		_ = gt.release_color(&c.dst)
		c.dst_size = {}
	}
	st := gt.make_color(&c.fx, &c.dst, size, .Private, sampled = false)
	check(c, st == .Ok, "make destination %v: %v", size, st)
	if st == .Ok {
		c.dst_size = size
	}
	return st == .Ok
}

// finish_committed runs after stage_bgra and gt.commit: register the
// submission, wait, poll to terminal evidence, then read back.
finish_committed :: proc(c: ^Ctx, k: ^gt.Command, ticket: sp.Ticket) -> []u8 {
	check_sp(c, sp.submitted(&c.comp, ticket), "submitted")
	for {
		wst := gt.wait(k)
		if wst == .Pending {
			continue
		}
		check(c, wst == .Ok, "wait: %v", wst)
		break
	}
	res := sp.complete(&c.comp, ticket)
	check(c, res.status == .Ok, "complete: %v", res.status)
	px, tst := gt.take_bgra(k)
	check(c, tst == .Ok, "take_bgra: %v", tst)
	check(c, gt.close(k) == .Ok, "close command")
	return px
}

BLUE_CLEAR :: gpu.Clear_Color{0, 0, 1, 1}

begin_clear_ended :: proc(c: ^Ctx, k: ^gt.Command, dst: ^gt.Color, size: [2]int) -> bool {
	if st := gt.begin(&c.fx, k, dst, size); st != .Ok {
		check(c, false, "gt begin %v: %v", size, st)
		return false
	}
	enc, st := gt.open(k, .Clear, BLUE_CLEAR)
	check(c, st == .Ok, "gt open clear: %v", st)
	if st != .Ok {
		return false
	}
	_ = enc
	check(c, gt.end(k) == .Ok, "gt end clear")
	return true
}

encode_on :: proc(c: ^Ctx, k: ^gt.Command, dst: ^gt.Color, ticket: sp.Ticket, size: [2]int, dpi: f64, clip: gpu.Pixel_Box, moving: bool) -> (sp.Report, sp.Result) {
	frame := proj.Frame{renderer = gt.renderer(&c.fx), command = gt.handle(k), target = gt.target(dst), pixels = size}
	return sp.encode(&c.comp, ticket, frame, dpi, clip, moving)
}

full_clip :: proc(size: [2]int) -> gpu.Pixel_Box {
	return gpu.Pixel_Box{0, 0, size.x, size.y}
}

// render_full runs one complete frame on the shared destination
// and returns owned BGRA bytes plus the encode report (delete the
// bytes with delete(px)).
render_full :: proc(c: ^Ctx, size: [2]int, dpi: f64, clip: gpu.Pixel_Box, moving: bool, slot: int) -> ([]u8, sp.Report) {
	ticket, ares := sp.acquire(&c.comp, slot, size)
	check_sp(c, ares, "acquire")
	if ares.status != .Ok {
		return nil, {}
	}
	if !ensure_dst(c, size) {
		check_sp(c, sp.abort(&c.comp, ticket), "abort after dst failure")
		return nil, {}
	}
	k: gt.Command
	if !begin_clear_ended(c, &k, &c.dst, size) {
		check_sp(c, sp.abort(&c.comp, ticket), "abort after begin failure")
		gt.discard(&k)
		return nil, {}
	}
	rep, eres := encode_on(c, &k, &c.dst, ticket, size, dpi, clip, moving)
	if eres.status != .Ok {
		check(c, false, "encode: %v discard=%v", eres.status, eres.discard_required)
		check_sp(c, sp.abort(&c.comp, ticket), "abort after encode failure")
		gt.discard(&k)
		return nil, {}
	}
	check(c, gt.stage_bgra(&k, size) == .Ok, "stage_bgra")
	check(c, gt.commit(&k) == .Ok, "commit")
	return finish_committed(c, &k, ticket), rep
}

render :: proc(c: ^Ctx, size: [2]int, dpi: f64, clip: gpu.Pixel_Box, moving: bool, slot: int) -> []u8 {
	px, _ := render_full(c, size, dpi, clip, moving, slot)
	return px
}

render_default :: proc(c: ^Ctx, moving := false) -> []u8 {
	return render(c, {320, 240}, 1, full_clip({320, 240}), moving, 0)
}

pixel_at :: proc(px: []u8, size: [2]int, x, y: int) -> [4]u8 {
	o := (y * size.x + x) * 4
	return {px[o], px[o + 1], px[o + 2], px[o + 3]}
}

expect_px :: proc(c: ^Ctx, px: []u8, size: [2]int, x, y: int, want: [4]u8, tol: int, label: string) {
	if px == nil {
		check(c, false, "%s: no pixels at (%d,%d)", label, x, y)
		return
	}
	got := pixel_at(px, size, x, y)
	fmt.printfln("probe %s at (%d,%d) expected %v tol %d actual %v", label, x, y, want, tol, got)
	ok := true
	for i in 0 ..< 4 {
		d := int(got[i]) - int(want[i])
		if d < 0 {
			d = -d
		}
		if d > tol {
			ok = false
		}
	}
	check(c, ok, "%s pixel (%d,%d): got %v want %v", label, x, y, got, want)
}

PAPER :: [4]u8{250, 247, 247, 255}
BLUE :: [4]u8{255, 0, 0, 255}
RED :: [4]u8{0, 0, 255, 255}

dark_px :: proc(p: [4]u8) -> bool {
	return p[0] < 90 && p[1] < 90 && p[2] < 90
}

count_dark :: proc(c: ^Ctx, px: []u8, size: [2]int, x0, x1, y0, y1: int, label: string) -> int {
	n := 0
	if px != nil {
		for y in y0 ..< y1 {
			for x in x0 ..< x1 {
				if dark_px(pixel_at(px, size, x, y)) {
					n += 1
				}
			}
		}
	}
	fmt.printfln("probe %s dark count x=%d..%d y=%d..%d actual %d", label, x0, x1, y0, y1, n)
	return n
}

// count_diff counts pixels that differ in any channel between
// two frames over a rectangle.
count_diff :: proc(a, b: []u8, size: [2]int, x0, x1, y0, y1: int, label: string) -> int {
	n := 0
	if a != nil && b != nil {
		for y in y0 ..< y1 {
			for x in x0 ..< x1 {
				if pixel_at(a, size, x, y) != pixel_at(b, size, x, y) {
					n += 1
				}
			}
		}
	}
	fmt.printfln("probe %s diff count x=%d..%d y=%d..%d actual %d", label, x0, x1, y0, y1, n)
	return n
}

best_ink_row :: proc(px: []u8, size: [2]int, x0, x1, y0, y1: int) -> (int, int) {
	best_y := y0
	best_n := -1
	for y in y0 ..< y1 {
		n := 0
		for x in x0 ..< x1 {
			if dark_px(pixel_at(px, size, x, y)) {
				n += 1
			}
		}
		if n > best_n {
			best_n = n
			best_y = y
		}
	}
	return best_y, best_n
}

stats_of :: proc(c: ^Ctx) -> sp.Stats {
	s, res := sp.stats(&c.comp)
	if res.status != .Ok {
		check(c, false, "stats: %v", res.status)
	}
	return s
}

committed_of :: proc(c: ^Ctx, key: se.Key) -> string {
	t, st := se.committed_text(&c.host, key)
	check_se(c, st, "committed_text")
	return t
}

key_for_serial :: proc(c: ^Ctx, serial: u64) -> se.Key {
	buf: [16]se.Key
	n, st := se.enumerate(&c.host, buf[:])
	check_se(c, st, "enumerate")
	for i in 0 ..< n {
		if buf[i].serial == serial {
			return buf[i]
		}
	}
	check(c, false, "serial %d not enumerated", serial)
	return {}
}

// Tilted fixed plane fixture: centre (0,90,-40), 160x100, rotated 40
// degrees about Y. Camera for the probe is perspective, yaw and pitch
// zero, distance 120, focal 120, eye (0,0,120).
tilt_axes :: proc() -> (space.Vec3, space.Vec3) {
	return tilt_axes_s(1)
}

// tilt_axes_s: sign +1 is the +40 degree yaw plane, sign -1 its
// mirror. The mirror flips the sign of (perspective - affine)
// panel abscissa, so the reverse probe side exists only there.
tilt_axes_s :: proc(sign: f64) -> (space.Vec3, space.Vec3) {
	rad := 40 * math.PI / 180
	return space.Vec3{math.cos(rad), 0, -sign * math.sin(rad)}, space.Vec3{0, 1, 0}
}

tilt_world :: proc(lx, ly: f64) -> space.Vec3 {
	return tilt_world_s(1, lx, ly)
}

tilt_world_s :: proc(sign: f64, lx, ly: f64) -> space.Vec3 {
	a, cc := tilt_axes_s(sign)
	c := space.Vec3{0, 90, -40}
	return space.Vec3{
		c.x + a.x * (lx - 80) + cc.x * (50 - ly),
		c.y + a.y * (lx - 80) + cc.y * (50 - ly),
		c.z + a.z * (lx - 80) + cc.z * (50 - ly),
	}
}

tilt_project :: proc(w: space.Vec3) -> space.Vec2 {
	d := 120 - w.z
	return space.Vec2{180 + 120 * w.x / d, 130 - 120 * w.y / d}
}

tilt_ray_panel :: proc(px, py: int) -> (f64, f64) {
	return tilt_ray_panel_s(1, px, py)
}

tilt_ray_panel_s :: proc(sign: f64, px, py: int) -> (f64, f64) {
	a, cc := tilt_axes_s(sign)
	centre := space.Vec3{0, 90, -40}
	eye := space.Vec3{0, 0, 120}
	dx := (20 + f64(px) + 0.5) - 180
	dy := (10 + f64(py) + 0.5) - 130
	dir := space.Vec3{dx / 120, -dy / 120, -1}
	n := math.sqrt(dir.x * dir.x + dir.y * dir.y + dir.z * dir.z)
	dir = space.Vec3{dir.x / n, dir.y / n, dir.z / n}
	normal := space.Vec3{a.y * cc.z - a.z * cc.y, a.z * cc.x - a.x * cc.z, a.x * cc.y - a.y * cc.x}
	num := (centre.x - eye.x) * normal.x + (centre.y - eye.y) * normal.y + (centre.z - eye.z) * normal.z
	den := dir.x * normal.x + dir.y * normal.y + dir.z * normal.z
	t := num / den
	hit := space.Vec3{eye.x + dir.x * t, eye.y + dir.y * t, eye.z + dir.z * t}
	lx := (hit.x - centre.x) * a.x + (hit.y - centre.y) * a.y + (hit.z - centre.z) * a.z + 80
	ly := 50 - ((hit.x - centre.x) * cc.x + (hit.y - centre.y) * cc.y + (hit.z - centre.z) * cc.z)
	return lx - 10, ly - 10
}

bary :: proc(p: space.Vec2, a: space.Vec2, b: space.Vec2, cc: space.Vec2) -> (f64, f64, f64, bool) {
	den := (b.y - cc.y) * (a.x - cc.x) + (cc.x - b.x) * (a.y - cc.y)
	if den == 0 {
		return 0, 0, 0, false
	}
	w0 := ((b.y - cc.y) * (p.x - cc.x) + (cc.x - b.x) * (p.y - cc.y)) / den
	w1 := ((cc.y - a.y) * (p.x - cc.x) + (a.x - cc.x) * (p.y - cc.y)) / den
	w2 := 1 - w0 - w1
	return w0, w1, w2, w0 >= 0 && w1 >= 0 && w2 >= 0
}

// tilt_affine_panel: screen-space affine interpolation inside whichever
// projected triangle holds the pixel centre.
tilt_affine_panel :: proc(px, py: int) -> (f64, f64, bool) {
	return tilt_affine_panel_s(1, px, py)
}

tilt_affine_panel_s :: proc(sign: f64, px, py: int) -> (f64, f64, bool) {
	p := space.Vec2{20 + f64(px) + 0.5, 10 + f64(py) + 0.5}
	c0 := tilt_project(tilt_world_s(sign, 0, 0))
	c1 := tilt_project(tilt_world_s(sign, 160, 0))
	c2 := tilt_project(tilt_world_s(sign, 160, 100))
	c3 := tilt_project(tilt_world_s(sign, 0, 100))
	w0, w1, w2, inside0 := bary(p, c0, c1, c2)
	if inside0 {
		lx := w0 * 0 + w1 * 160 + w2 * 160
		ly := w0 * 0 + w1 * 0 + w2 * 100
		return lx - 10, ly - 10, true
	}
	v0, v1, v2, inside1 := bary(p, c0, c2, c3)
	if inside1 {
		lx := v0 * 0 + v1 * 160 + v2 * 0
		ly := v0 * 0 + v1 * 100 + v2 * 100
		return lx - 10, ly - 10, true
	}
	return 0, 0, false
}

// tilt_probe_counts selects probe pixels purely from geometry:
// perspective panel coordinates inside the four-block ink band
// while screen-affine coordinates lie well past the ink (blank
// paper), and the reverse side where affine predicts ink but
// perspective predicts paper. No rendered pixel influences
// selection; the frame is only read at the preselected
// coordinates. Correct perspective predicts ink on the first
// side and paper on the second; affine UV predicts the opposite.
tilt_probe_counts :: proc(px: []u8, size: [2]int) -> (n: int, dark: int, first_x: int, first_y: int, n2: int, dark2: int) {
	return tilt_probe_counts_s(1, px, size)
}

tilt_probe_counts_s :: proc(sign: f64, px: []u8, size: [2]int) -> (n: int, dark: int, first_x: int, first_y: int, n2: int, dark2: int) {
	if px == nil {
		return 0, 0, 0, 0, 0, 0
	}
	for y in 0 ..< 80 {
		for x in 30 ..< 290 {
			ppx, ppy := tilt_ray_panel_s(sign, x, y)
			apx, apy, inside := tilt_affine_panel_s(sign, x, y)
			if !inside || apy < 2 || apy > 18 || ppy < 2 || ppy > 18 {
				continue
			}
			if ppx >= 0 && ppx <= 60 && apx >= ppx + 12 && apx > 76 {
				if n == 0 {
					first_x = x
					first_y = y
				}
				n += 1
				if dark_px(pixel_at(px, size, x, y)) {
					dark += 1
				}
			} else if apx >= 2 && apx <= 60 && ppx >= apx + 12 && ppx > 76 {
				n2 += 1
				if dark_px(pixel_at(px, size, x, y)) {
					dark2 += 1
				}
			}
		}
	}
	return n, dark, first_x, first_y, n2, dark2
}

fatal :: proc(c: ^Ctx, msg: string) -> ! {
	fmt.eprintfln("consumer failure: %s", msg)
	os.exit(1)
}

main :: proc() {
	c: Ctx
	c.ok = true
	if st := gt.init(&c.fx); st != .Ok {
		fmt.eprintfln("consumer failure: fixture init %v", st)
		os.exit(1)
	}
	font, fst := typography.named_font("Helvetica")
	check(&c, fst == .Ok, "named_font: %v", fst)
	style := re.Style {
		font = typography.Text_Style_Spec{size = 16, weight = 400, line_height = 20, family = font},
		font_key = 1,
		wrap = true,
		cursor = .Bar,
		foreground = {0, 0, 0, 1},
		caret = {0, 0, 0, 1},
		composition = {0.2, 0.2, 0.9, 1},
	}
	cam := space.Camera{projection = .Orthographic, target = {}, distance = 120, fov_deg = 90, near = 1, far = 500}
	vp := space.Viewport{origin = {20, 10}, width = 320, height = 240}
	check_se(&c, se.init(&c.host, context.allocator, se.Capacities{planes = 8, links = 4, spans = 64}, cam, vp, style), "host init")
	c.prov.fx = &c.fx
	c.prov.next_cookie = 1
	pool := sp.Pool{user = &c.prov, make = provider_make, release = provider_release}
	check_sp(&c, sp.init(&c.comp, context.allocator, gt.renderer(&c.fx), &c.host, pool), "composer init")
	if !c.ok {
		fatal(&c, "setup failed")
	}
	body := se.Body{left = 10, top = 10, right = 10, bottom = 10, units = 1}
	blocks8 := "█ █ █ █ █ █ █ █"
	back_plane := space.Plane{centre = {-40, 0, 0}, orientation = {0, 0, 0, 1}, width = 160, height = 100, scale = 1, visible = true, billboard = true}
	front_plane := space.Plane{centre = {40, 0, 20}, orientation = {0, 0, 0, 1}, width = 160, height = 100, scale = 1, visible = true, billboard = true}
	back_key, bst1 := se.add(&c.host, back_plane, body, blocks8, false)
	check_se(&c, bst1, "add back")
	front_key, bst2 := se.add(&c.host, front_plane, body, "", false)
	check_se(&c, bst2, "add front")
	c.back = back_key
	c.front = front_key
	ep, epst := se.current_epoch(&c.host)
	check_se(&c, epst, "current epoch")
	c.epoch = ep
	size320 := [2]int{320, 240}
	s0 := stats_of(&c)
	px := render_default(&c)
	s1 := stats_of(&c)
	check(&c, s1.raster_encodes - s0.raster_encodes == 2, "cold raster encodes=%d want 2", s1.raster_encodes - s0.raster_encodes)
	expect_px(&c, px, size320, 45, 120, BLUE, 0, "outside bodies")
	expect_px(&c, px, size320, 80, 145, PAPER, 1, "back paper")
	expect_px(&c, px, size320, 250, 145, PAPER, 1, "front paper")
	ink_y, ink_n := best_ink_row(px, size320, 120, 130, 82, 100)
	check(&c, ink_n >= 5, "back ink row count=%d at y=%d", ink_n, ink_y)
	ink_margin := count_dark(&c, px, size320, 120, 130, 82, 100, "back ink in front margin")
	check(&c, ink_margin >= 20, "margin ink count=%d", ink_margin)
	if px != nil {
		expect_px(&c, px, size320, 150, ink_y, PAPER, 1, "front blank over ink")
		expect_px(&c, px, size320, 175, ink_y, PAPER, 1, "front blank over ink right")
	}
	delete(px)
	// Covered ink verified with the front hidden.
	check_se(&c, se.set_visible(&c.host, c.front, false), "hide front")
	px = render_default(&c)
	covered := count_dark(&c, px, size320, 140, 176, ink_y, ink_y + 1, "covered ink revealed")
	check(&c, covered >= 10, "revealed covered ink=%d", covered)
	delete(px)
	check_se(&c, se.set_visible(&c.host, c.front, true), "show front")
	px = render_default(&c)
	if px != nil {
		expect_px(&c, px, size320, 150, ink_y, PAPER, 1, "front blank again")
	}
	delete(px)
	// Focus front, insert blocks, check text and selection.
	check_se(&c, se.focus(&c.host, c.front), "focus front")
	check_se(&c, se.input(&c.host, c.front, re.Event{kind = .Insert, text = "████"}), "insert blocks front")
	check(&c, committed_of(&c, c.front) == "████", "front text is blocks: %q", committed_of(&c, c.front))
	docf, dfst := se.document(&c.host, c.front)
	check_se(&c, dfst, "front document")
	check(&c, docf.selection.from == docf.selection.to, "caret selection collapsed from=%d to=%d", docf.selection.from, docf.selection.to)
	before_warm := stats_of(&c)
	px = render_default(&c)
	after_edit := stats_of(&c)
	check(&c, after_edit.raster_encodes - before_warm.raster_encodes == 1, "edit raster delta=%d want 1", after_edit.raster_encodes - before_warm.raster_encodes)
	front_ink := count_dark(&c, px, size320, 140, 176, 82, 100, "front ink after insert")
	check(&c, front_ink >= 20, "front ink=%d", front_ink)
	check(&c, committed_of(&c, c.back) == blocks8, "back text unchanged")
	delete(px)
	// Warm cache: unchanged frame rerasters nothing.
	s0 = stats_of(&c)
	px = render_default(&c)
	s1 = stats_of(&c)
	delete(px)
	check(&c, s1.raster_encodes == s0.raster_encodes, "warm raster delta=%d want 0", s1.raster_encodes - s0.raster_encodes)
	check(&c, s1.cache_hits > s0.cache_hits, "warm hits %d -> %d", s0.cache_hits, s1.cache_hits)
	// Pure translation during motion reuses same-content entries.
	cam2 := cam
	cam2.target = {15, 0, 0}
	check_se(&c, se.set_camera(&c.host, cam2), "translate camera")
	s0 = stats_of(&c)
	px = render(&c, size320, 1, full_clip(size320), true, 0)
	s1 = stats_of(&c)
	delete(px)
	check(&c, s1.raster_encodes == s0.raster_encodes, "motion raster delta=%d want 0", s1.raster_encodes - s0.raster_encodes)
	check_se(&c, se.set_camera(&c.host, cam), "restore camera")
	px = render(&c, size320, 1, full_clip(size320), true, 0)
	delete(px)
	// Focused edit rerasters exactly the edited panel.
	s0 = stats_of(&c)
	check_se(&c, se.input(&c.host, c.front, re.Event{kind = .Insert, text = "Z"}), "insert Z")
	px = render_default(&c)
	s1 = stats_of(&c)
	delete(px)
	check(&c, s1.raster_encodes - s0.raster_encodes == 1, "Z edit raster delta=%d want 1", s1.raster_encodes - s0.raster_encodes)
	check(&c, strings.has_suffix(committed_of(&c, c.front), "Z"), "front ends with Z")
	// Selection: exactly one reraster and a real highlight change
	// over the selected glyphs.
	px_before_sel := render_default(&c)
	check_se(&c, se.input(&c.host, c.front, re.Event{kind = .Select, target = rc.Optional_Range{true, rc.UTF16_Range{0, 2}}}), "select front")
	docf, _ = se.document(&c.host, c.front)
	sel_lo := min(docf.selection.from, docf.selection.to)
	sel_hi := max(docf.selection.from, docf.selection.to)
	check(&c, sel_lo == 0 && sel_hi == 2, "selection %d..%d", sel_lo, sel_hi)
	s0 = stats_of(&c)
	px_sel := render_default(&c)
	s1 = stats_of(&c)
	check(&c, s1.raster_encodes - s0.raster_encodes == 1, "selection raster delta=%d want 1", s1.raster_encodes - s0.raster_encodes)
	sel_diff := count_diff(px_before_sel, px_sel, size320, 140, 190, 82, 100, "selection highlight")
	check(&c, sel_diff > 0, "selection changed %d pixels want >0", sel_diff)
	delete(px_before_sel)
	// Marked preview: one reraster and visible pixels change;
	// cancel restores the pre-mark pixels exactly.
	committed_before_mark := strings.clone(committed_of(&c, c.front), context.allocator)
	defer delete(committed_before_mark)
	check_se(&c, se.input(&c.host, c.front, re.Event{kind = .Mark, text = "m", target = rc.Optional_Range{true, rc.UTF16_Range{0, 1}}}), "mark m")
	active_now, ast2 := se.active_text(&c.host, c.front)
	check_se(&c, ast2, "active text")
	check(&c, len(active_now) > 0 && active_now[0] == 'm', "marked preview active")
	s0 = stats_of(&c)
	px_mark := render_default(&c)
	s1 = stats_of(&c)
	check(&c, s1.raster_encodes - s0.raster_encodes == 1, "preview raster delta=%d want 1", s1.raster_encodes - s0.raster_encodes)
	mark_diff := count_diff(px_sel, px_mark, size320, 140, 262, 82, 158, "mark preview")
	check(&c, mark_diff > 0, "preview changed %d pixels want >0", mark_diff)
	delete(px_mark)
	check_se(&c, se.input(&c.host, c.front, re.Event{kind = .Cancel}), "cancel preview")
	check(&c, committed_of(&c, c.front) == committed_before_mark, "committed unchanged after cancel")
	s0 = stats_of(&c)
	px_cancel := render_default(&c)
	s1 = stats_of(&c)
	check(&c, s1.raster_encodes - s0.raster_encodes == 1, "cancel raster delta=%d want 1", s1.raster_encodes - s0.raster_encodes)
	cancel_diff := count_diff(px_sel, px_cancel, size320, 140, 262, 82, 158, "cancel restores")
	// Cancel returns to the committed rendering; only a resting
	// caret may differ, so the residual is far below the preview.
	check(&c, cancel_diff < mark_diff, "cancel restored diff=%d preview diff=%d", cancel_diff, mark_diff)
	delete(px_sel)
	// Caret on focus change. Cancel restored the selection range,
	// which paints no caret bar, so first collapse the selection
	// to an end-of-text caret: the focused frame then shows the
	// bar on paper after the last glyph, and blur (which hides
	// the caret) must remove exactly those pixels.
	caret_end := 0
	for _ in committed_before_mark {
		caret_end += 1
	}
	check(&c, caret_end > 0, "caret end=%d want >0", caret_end)
	check_se(&c, se.input(&c.host, c.front, re.Event{kind = .Select, target = rc.Optional_Range{true, rc.UTF16_Range{uint(caret_end), uint(caret_end)}}}), "collapse to caret")
	docf, _ = se.document(&c.host, c.front)
	check(&c, docf.selection.from == docf.selection.to && docf.selection.to == uint(caret_end), "caret selection %d..%d want %d", docf.selection.from, docf.selection.to, caret_end)
	s0 = stats_of(&c)
	px_caret := render_default(&c)
	s1 = stats_of(&c)
	check(&c, s1.raster_encodes - s0.raster_encodes == 1, "caret raster delta=%d want 1", s1.raster_encodes - s0.raster_encodes)
	delete(px_cancel)
	check_se(&c, se.blur(&c.host), "blur")
	s0 = stats_of(&c)
	px_blur := render_default(&c)
	s1 = stats_of(&c)
	check(&c, s1.raster_encodes - s0.raster_encodes == 1, "blur raster delta=%d want 1", s1.raster_encodes - s0.raster_encodes)
	blur_diff := count_diff(px_caret, px_blur, size320, 140, 262, 82, 158, "blur caret")
	check(&c, blur_diff > 0, "blur changed %d pixels want >0", blur_diff)
	expect_px(&c, px_blur, size320, 80, 145, PAPER, 1, "back paper after blur")
	delete(px_caret)
	check_se(&c, se.focus(&c.host, c.back), "focus back")
	s0 = stats_of(&c)
	px = render_default(&c)
	s1 = stats_of(&c)
	check(&c, s1.raster_encodes - s0.raster_encodes == 1, "focus back raster delta=%d want 1", s1.raster_encodes - s0.raster_encodes)
	focus_diff := count_diff(px_blur, px, size320, 50, 190, 82, 158, "focus caret")
	check(&c, focus_diff > 0, "focus changed %d pixels want >0", focus_diff)
	delete(px_blur)
	delete(px)
	stage_scroll(&c)
	_ = size320
	if !c.ok {
		fatal(&c, "first half failed")
	}
	stage_links(&c)
	stage_camera(&c)
	stage_settle(&c)
	stage_load(&c)
	stage_rejection(&c)
	stage_teardown(&c)
	if !c.ok {
		fmt.eprintfln("consumer failed after %d checks", c.checks)
		os.exit(1)
	}
	fmt.println("SPACE_PAINT_CONSUMER_OK")
}

// Scroll: many lines inserted into the front panel, then a wheel
// scroll down one notch re-rasters exactly the front panel,
// moves the document scroll offset, and visibly shifts content.
// Scrolling back restores the top view.
stage_scroll :: proc(c: ^Ctx) {
	size320 := [2]int{320, 240}
	check_se(c, se.focus(&c.host, c.front), "focus front for scroll")
	many := "WWWW\nMMMM\nMMMM\nMMMM\nMMMM\nMMMM\nMMMM\nMMMM"
	check_se(c, se.input(&c.host, c.front, re.Event{kind = .Insert, text = many}), "insert many lines")
	// Wheel scroll over the front body (client point inside its
	// projected body): plain wheel routes a Scroll dispatch to
	// the focused panel picked at that point.
	check_se(c, se.wheel(&c.host, {200, 140}, 10000, true, {}), "scroll to top")
	px_top := render_default(c)
	check_se(c, se.wheel(&c.host, {200, 140}, -60, true, {}), "scroll down")
	doc, dstt := se.document(&c.host, c.front)
	check_se(c, dstt, "document after scroll")
	check(c, doc.scroll_y > 0, "scroll_y=%v want >0", doc.scroll_y)
	s0 := stats_of(c)
	px_scrolled := render_default(c)
	s1 := stats_of(c)
	check(c, s1.raster_encodes - s0.raster_encodes == 1, "scroll raster delta=%d want 1", s1.raster_encodes - s0.raster_encodes)
	scroll_diff := count_diff(px_top, px_scrolled, size320, 140, 262, 82, 158, "scrolled content")
	check(c, scroll_diff > 0, "scroll changed %d pixels want >0", scroll_diff)
	delete(px_scrolled)
	check_se(c, se.wheel(&c.host, {200, 140}, 10000, true, {}), "scroll back")
	doc2, _ := se.document(&c.host, c.front)
	check(c, doc2.scroll_y == 0, "scroll_y restored=%v want 0", doc2.scroll_y)
	px_back := render_default(c)
	back_diff := count_diff(px_top, px_back, size320, 140, 262, 82, 158, "scroll restored")
	check(c, back_diff < scroll_diff, "scroll restore diff=%d scrolled diff=%d", back_diff, scroll_diff)
	delete(px_top)
	delete(px_back)
}

set_link :: proc(c: ^Ctx, z: f64) {
	link := se.Connector {
		id = 1,
		from = se.host_world_anchor(space.Vec3{-150, -20.5, z}),
		to = se.host_world_anchor(space.Vec3{150, -20.5, z}),
		kind = .Straight,
		stroke_width = 1,
		color = {1, 0, 0, 1},
	}
	check_se(c, se.set_connectors(&c.host, []se.Connector{link}), "set link")
}

stage_links :: proc(c: ^Ctx) {
	size320 := [2]int{320, 240}
	set_link(c, -10)
	px := render_default(c)
	expect_px(c, px, size320, 15, 140, RED, 1, "link in margin")
	expect_px(c, px, size320, 160, 140, PAPER, 1, "link occluded by front body")
	delete(px)
	set_link(c, 40)
	px = render_default(c)
	expect_px(c, px, size320, 160, 140, RED, 1, "link in front at z40")
	delete(px)
	set_link(c, -10)
	px = render(c, size320, 1, gpu.Pixel_Box{0, 120, 320, 170}, false, 0)
	expect_px(c, px, size320, 80, 90, BLUE, 0, "outside scissor clear")
	expect_px(c, px, size320, 80, 145, PAPER, 1, "inside scissor paper")
	delete(px)
}

stage_camera :: proc(c: ^Ctx) {
	size320 := [2]int{320, 240}
	cam, _ := se.camera(&c.host)
	moved := cam
	moved.target = {30, 0, 0}
	check_se(c, se.set_camera(&c.host, moved), "move target x30")
	px := render_default(c)
	expect_px(c, px, size320, 250, 145, BLUE, 0, "panned front moved away")
	expect_px(c, px, size320, 215, 145, PAPER, 1, "panned front body")
	delete(px)
	moved.target = {}
	check_se(c, se.set_camera(&c.host, moved), "restore target")
	check_se(c, se.resize(&c.host, space.Viewport{origin = {20, 10}, width = 400, height = 240}), "resize 400")
	px = render(c, {400, 240}, 1, full_clip({400, 240}), false, 0)
	expect_px(c, px, {400, 240}, 250, 145, PAPER, 1, "resized front body")
	delete(px)
	check_se(c, se.resize(&c.host, space.Viewport{origin = {20, 10}, width = 320, height = 240}), "resize back")
	px = render(c, {640, 480}, 2, full_clip({640, 480}), false, 0)
	expect_px(c, px, {640, 480}, 90, 240, BLUE, 0, "dpi2 outside")
	expect_px(c, px, {640, 480}, 160, 290, PAPER, 1, "dpi2 back paper")
	expect_px(c, px, {640, 480}, 500, 290, PAPER, 1, "dpi2 front paper")
	delete(px)
	// Re-warm slot 0 at dpi 1: the dpi-2 frame published dpi-2
	// tags, which motion reuse (same-content, same-DPI) cannot
	// reuse, so the tilted moving frame below would count the
	// back and front as cold misses instead of only the tilt.
	px = render_default(c)
	delete(px)
	// Tilted perspective plane on the same host.
	body := se.Body{left = 10, top = 10, right = 10, bottom = 10, units = 1}
	half := 20 * math.PI / 180
	tilt_plane := space.Plane{
		centre = {0, 90, -40},
		orientation = {0, math.sin(half), 0, math.cos(half)},
		width = 160, height = 100, scale = 1, visible = true, billboard = false,
	}
	tilt_key, tst := se.add(&c.host, tilt_plane, body, "████", false)
	check_se(c, tst, "add tilted plane")
	persp := moved
	persp.projection = .Perspective
	check_se(c, se.set_camera(&c.host, persp), "perspective camera")
	s0 := stats_of(c)
	px = render(c, size320, 1, full_clip(size320), true, 0)
	s1 := stats_of(c)
	check(c, s1.raster_encodes - s0.raster_encodes == 1, "persp moving raster delta=%d want 1 cold tilt", s1.raster_encodes - s0.raster_encodes)
	probe_n, probe_dark, probe_x, probe_y, probe_n2, probe_dark2 := tilt_probe_counts(px, size320)
	found := probe_n >= 8
	fmt.printfln("probe tilt perspective distinct candidates=%d dark=%d first=(%d,%d) reverse=%d dark=%d", probe_n, probe_dark, probe_x, probe_y, probe_n2, probe_dark2)
	check(c, found, "tilt probe candidates=%d want >=8", probe_n)
	check(c, probe_dark * 100 >= probe_n * 60, "tilt perspective ink dark=%d of %d want >=60%%", probe_dark, probe_n)
	if probe_n2 >= 8 {
		check(c, probe_dark2 * 100 <= probe_n2 * 40, "tilt perspective paper dark=%d of %d want <=40%%", probe_dark2, probe_n2)
	}
	if px != nil && probe_n > 0 {
		got := pixel_at(px, size320, probe_x, probe_y)
		fmt.printfln("probe tilt first candidate at (%d,%d) expected dark-ish actual %v", probe_x, probe_y, got)
	}
	delete(px)
	s0 = stats_of(c)
	px = render(c, size320, 1, full_clip(size320), false, 0)
	s1 = stats_of(c)
	delete(px)
	check(c, s1.raster_encodes - s0.raster_encodes == 1, "persp settled raster delta=%d want 1 front upgrade", s1.raster_encodes - s0.raster_encodes)
	// Mirror the plane (-40 degree yaw): (perspective - affine)
	// flips sign, so now the reverse side exists -- affine puts
	// these pixels on ink while perspective puts them on paper.
	// Asserting paper there (unconditionally, with a candidate
	// floor) distinguishes perspective from affine in both
	// directions. The panel texture is unchanged, so this is a
	// pure projection probe with no raster delta assertion.
	mirrored := tilt_plane
	mirrored.orientation = {0, -math.sin(half), 0, math.cos(half)}
	check_se(c, se.update(&c.host, tilt_key, mirrored), "mirror tilted plane")
	px = render(c, size320, 1, full_clip(size320), true, 0)
	mprobe_n, mprobe_dark, _, _, mprobe_n2, mprobe_dark2 := tilt_probe_counts_s(-1, px, size320)
	fmt.printfln("probe tilt mirrored candidates=%d dark=%d reverse=%d dark=%d", mprobe_n, mprobe_dark, mprobe_n2, mprobe_dark2)
	check(c, mprobe_n2 >= 8, "tilt mirrored reverse candidates=%d want >=8", mprobe_n2)
	check(c, mprobe_dark2 * 100 <= mprobe_n2 * 40, "tilt mirrored perspective paper dark=%d of %d want <=40%%", mprobe_dark2, mprobe_n2)
	delete(px)
	check_se(c, se.remove(&c.host, tilt_key), "remove tilted plane")
	ortho := persp
	ortho.projection = .Orthographic
	check_se(c, se.set_camera(&c.host, ortho), "restore ortho camera")
	s0 = stats_of(c)
	px = render_default(c)
	s1 = stats_of(c)
	check(c, s1.raster_encodes - s0.raster_encodes == 1, "ortho settled raster delta=%d want 1 front downgrade", s1.raster_encodes - s0.raster_encodes)
	if found && px != nil {
		expect_px(c, px, size320, probe_x, probe_y, BLUE, 0, "tilt pixels gone after remove")
	}
	delete(px)
	// Hide and remove coverage: hidden back reveals only front and clear.
	check_se(c, se.set_visible(&c.host, c.back, false), "hide back")
	px = render_default(c)
	expect_px(c, px, size320, 80, 145, BLUE, 0, "hidden back clear")
	expect_px(c, px, size320, 250, 145, PAPER, 1, "front still paper")
	delete(px)
	check_se(c, se.set_visible(&c.host, c.back, true), "show back")
	px = render_default(c)
	expect_px(c, px, size320, 80, 145, PAPER, 1, "back paper restored")
	delete(px)
}

// Settle continuation: eight displayed panels warmed at plane
// scale 2, then returned to scale 1. Every panel is a scale-only
// mismatch on the settled frame, so at most six upgrade at once:
// the first settled report must carry need_more, and repeated
// settled frames converge with no remainder.
stage_settle :: proc(c: ^Ctx) {
	body := se.Body{left = 10, top = 10, right = 10, bottom = 10, units = 1}
	keys: [8]se.Key
	keys[0] = c.back
	keys[1] = c.front
	set_scale := proc(c: ^Ctx, key: se.Key, scale: f64) {
		plane, pst := se.get_plane(&c.host, key)
		check_se(c, pst, "get plane for scale")
		plane.scale = scale
		check_se(c, se.update(&c.host, key, plane), "update plane scale")
	}
	for i in 0 ..< 6 {
		plane := space.Plane {
			centre       = {f64(-100 + 40 * i), 40 + f64(10 * i), -30 + f64(8 * i)},
			orientation  = {0, 0, 0, 1},
			width        = 120,
			height       = 80,
			scale        = 2,
			visible      = true,
			billboard    = true,
		}
		ek, est := se.add(&c.host, plane, body, "", false)
		check_se(c, est, "add settle extra")
		keys[2 + i] = ek
	}
	set_scale(c, keys[0], 2)
	set_scale(c, keys[1], 2)
	// Warm every panel at scale 2, converging settle upgrades.
	for warm_round in 0 ..< 4 {
		pxw, repw := render_full(c, {320, 240}, 1, full_clip({320, 240}), false, 0)
		delete(pxw)
		if !repw.need_more {
			break
		}
		check(c, warm_round < 3, "scale-2 warm settle converged on round %d", warm_round)
	}
	// Back to scale 1: eight scale-only mismatches at once.
	for k in keys {
		set_scale(c, k, 1)
	}
	px1, rep1 := render_full(c, {320, 240}, 1, full_clip({320, 240}), false, 0)
	delete(px1)
	fmt.printfln("probe settle first need_more=%v rasterized=%d hits=%d", rep1.need_more, len(rep1.rasterized), rep1.hits)
	check(c, rep1.need_more, "settle continuation need_more want true with 8 mismatches")
	check(c, len(rep1.rasterized) <= 6, "settle first rasterized=%d want <=6", len(rep1.rasterized))
	check(c, len(rep1.rasterized) > 0, "settle first rasterized=%d want >0", len(rep1.rasterized))
	px2, rep2 := render_full(c, {320, 240}, 1, full_clip({320, 240}), false, 0)
	delete(px2)
	fmt.printfln("probe settle second need_more=%v rasterized=%d", rep2.need_more, len(rep2.rasterized))
	check(c, !rep2.need_more, "settle converged on second frame")
	check(c, len(rep1.rasterized) + len(rep2.rasterized) == 8, "settle upgrades total=%d want 8", len(rep1.rasterized) + len(rep2.rasterized))
	// Cleanup: remove extras and settle the two originals.
	for i in 2 ..< 8 {
		check_se(c, se.remove(&c.host, keys[i]), "remove settle extra")
	}
	px3 := render_default(c)
	delete(px3)
}

stage_load :: proc(c: ^Ctx) {
	size320 := [2]int{320, 240}
	saved_front := strings.clone(committed_of(c, c.front), context.allocator)
	defer delete(saved_front)
	oa, ost := se.current_epoch(&c.host)
	check_se(c, ost, "epoch before load")
	check_se(c, se.focus(&c.host, c.front), "focus front for load edit")
	// Collapse any carried-over selection to the start so Q
	// prepends on the first visible line instead of replacing
	// the selected range or landing past the scrolled view.
	check_se(c, se.input(&c.host, c.front, re.Event{kind = .Select, target = rc.Optional_Range{true, rc.UTF16_Range{0, 0}}}), "collapse selection to start")
	px_saved := render_default(c)
	// The snapshot is taken in exactly the state px_saved shows
	// (text, caret-at-start selection, focus, top scroll), so
	// the post-load frame should match px_saved almost exactly
	// while the with-Q frame differs from it everywhere it shifts.
	snap, sst := se.save(&c.host, context.allocator)
	check_se(c, sst, "save snapshot")
	defer se.snapshot_destroy(&snap)
	check_se(c, se.input(&c.host, c.front, re.Event{kind = .Insert, text = "Q"}), "insert Q")
	px_q := render_default(c)
	q_dark := count_dark(c, px_q, size320, 140, 262, 82, 158, "front ink with Q")
	saved_dark := count_dark(c, px_saved, size320, 140, 262, 82, 158, "front ink saved")
	q_diff := count_diff(px_saved, px_q, size320, 140, 262, 82, 158, "Q edit")
	check(c, q_diff > 0, "Q changed %d pixels want >0 (dark=%d saved=%d)", q_diff, q_dark, saved_dark)
	delete(px_q)
	check(c, strings.has_prefix(committed_of(c, c.front), "Q"), "front starts with Q before load")
	old_front := c.front
	old_back := c.back
	check_se(c, se.load(&c.host, &snap), "load snapshot")
	_, stale_st := se.get_plane(&c.host, old_front)
	check(c, stale_st == .Stale, "old front key stale after load: %v", stale_st)
	_, stale_b := se.get_plane(&c.host, old_back)
	check(c, stale_b == .Stale, "old back key stale after load: %v", stale_b)
	new_front := key_for_serial(c, old_front.serial)
	new_back := key_for_serial(c, old_back.serial)
	c.front = new_front
	c.back = new_back
	check(c, committed_of(c, new_front) == saved_front, "front text restored: %q want %q", committed_of(c, new_front), saved_front)
	nb, _ := se.current_epoch(&c.host)
	check(c, nb == oa + 1, "epoch advanced %d -> %d", oa, nb)
	s0 := stats_of(c)
	px := render_default(c)
	s1 := stats_of(c)
	check(c, s1.raster_encodes > s0.raster_encodes, "load raster delta=%d want positive", s1.raster_encodes - s0.raster_encodes)
	expect_px(c, px, size320, 80, 145, PAPER, 1, "back paper after load")
	ink := count_dark(c, px, size320, 120, 130, 82, 100, "back ink after load")
	check(c, ink >= 20, "ink after load=%d", ink)
	// Old pixels never return: the Q added before load is absent
	// after it, so the loaded frame matches the saved frame
	// (within a caret's width) and differs from it far less than
	// the with-Q frame did.
	loaded_dark := count_dark(c, px, size320, 140, 262, 82, 158, "front ink after load")
	loaded_diff := count_diff(px_saved, px, size320, 140, 262, 82, 158, "load restored")
	fmt.printfln("probe load old pixels loaded_dark=%d saved_dark=%d q_dark=%d loaded_diff=%d q_diff=%d", loaded_dark, saved_dark, q_dark, loaded_diff, q_diff)
	check(c, loaded_diff <= 64, "loaded pixels drift from saved diff=%d want <=64 (caret)", loaded_diff)
	check(c, loaded_diff < q_diff, "loaded diff=%d want < Q diff=%d (Q pixels returned)", loaded_diff, q_diff)
	delete(px_saved)
	delete(px)
}

held_begin :: proc(c: ^Ctx, idx: int, size: [2]int) {
	h := &c.held[idx]
	ticket, ares := sp.acquire(&c.comp, idx, size)
	check_sp(c, ares, "held acquire")
	if ares.status != .Ok {
		return
	}
	h.ticket = ticket
	st := gt.make_color(&c.fx, &h.dst, size, .Private, sampled = false)
	check(c, st == .Ok, "held make dst: %v", st)
	if st != .Ok {
		check_sp(c, sp.abort(&c.comp, ticket), "held abort after dst fail")
		return
	}
	if !begin_clear_ended(c, &h.k, &h.dst, size) {
		check_sp(c, sp.abort(&c.comp, ticket), "held abort after begin fail")
		gt.discard(&h.k)
		_ = gt.release_color(&h.dst)
		return
	}
	_, eres := encode_on(c, &h.k, &h.dst, ticket, size, 1, full_clip(size), false)
	check_sp(c, eres, "held encode")
	if eres.status != .Ok {
		check_sp(c, sp.abort(&c.comp, ticket), "held abort after encode fail")
		gt.discard(&h.k)
		_ = gt.release_color(&h.dst)
		return
	}
	check(c, gt.stage_bgra(&h.k, size) == .Ok, "held stage")
	check(c, gt.commit(&h.k) == .Ok, "held commit")
	check_sp(c, sp.submitted(&c.comp, ticket), "held submitted")
	h.active = true
}

held_wait_complete :: proc(c: ^Ctx, idx: int) {
	h := &c.held[idx]
	for {
		wst := gt.wait(&h.k)
		if wst == .Pending {
			continue
		}
		check(c, wst == .Ok, "held wait: %v", wst)
		break
	}
}

stage_rejection :: proc(c: ^Ctx) {
	size320 := [2]int{320, 240}
	// Invalid dpi: admitted failure, abort recovers, slot reusable.
	ticket, ares := sp.acquire(&c.comp, 0, size320)
	check_sp(c, ares, "acquire for invalid dpi")
	if ares.status == .Ok && ensure_dst(c, size320) {
		k: gt.Command
		if begin_clear_ended(c, &k, &c.dst, size320) {
			_, eres := encode_on(c, &k, &c.dst, ticket, size320, 0, full_clip(size320), false)
			check(c, eres.status == .Invalid && eres.discard_required, "invalid dpi: %v discard=%v", eres.status, eres.discard_required)
			check_sp(c, sp.abort(&c.comp, ticket), "abort invalid dpi")
			check(c, gt.discard(&k) == .Ok, "discard invalid dpi command")
		} else {
			check_sp(c, sp.abort(&c.comp, ticket), "abort begin fail")
			gt.discard(&k)
		}
	} else if ares.status == .Ok {
		check_sp(c, sp.abort(&c.comp, ticket), "abort dst fail")
	}
	px := render_default(c)
	check(c, px != nil, "render recovered after invalid dpi")
	delete(px)
	// Invalid extents refuse acquire without reserving.
	_, bad1 := sp.acquire(&c.comp, 0, {0, 240})
	check(c, bad1.status == .Invalid, "zero width acquire: %v", bad1.status)
	_, bad2 := sp.acquire(&c.comp, 0, {8193, 240})
	check(c, bad2.status == .Capacity, "over width acquire: %v", bad2.status)
	// Provider failure on a fresh raster: Discard, abort, recover.
	check_se(c, se.focus(&c.host, c.front), "focus front provider fail")
	check_se(c, se.input(&c.host, c.front, re.Event{kind = .Insert, text = "W"}), "insert W")
	c.prov.fail_next = true
	ticket2, ares2 := sp.acquire(&c.comp, 0, size320)
	check_sp(c, ares2, "acquire provider fail")
	if ares2.status == .Ok && ensure_dst(c, size320) {
		k2: gt.Command
		if begin_clear_ended(c, &k2, &c.dst, size320) {
			_, eres2 := encode_on(c, &k2, &c.dst, ticket2, size320, 1, full_clip(size320), false)
			check(c, eres2.status == .Allocation && eres2.discard_required, "provider fail encode: %v discard=%v", eres2.status, eres2.discard_required)
			check_sp(c, sp.abort(&c.comp, ticket2), "abort provider fail")
			check(c, gt.discard(&k2) == .Ok, "discard provider fail command")
		} else {
			check_sp(c, sp.abort(&c.comp, ticket2), "abort provider begin fail")
			gt.discard(&k2)
		}
	}
	px = render_default(c)
	check(c, px != nil, "render recovered after provider fail")
	delete(px)
	// Two held submissions, third refused, reverse completion.
	held_begin(c, 0, size320)
	held_begin(c, 1, size320)
	_, third := sp.acquire(&c.comp, 0, size320)
	check(c, third.status == .Busy, "third acquire slot0: %v", third.status)
	_, third_b := sp.acquire(&c.comp, 1, size320)
	check(c, third_b.status == .Busy, "third acquire slot1: %v", third_b.status)
	s_held := stats_of(c)
	check(c, s_held.submitted_current == 2, "submitted current=%d want 2", s_held.submitted_current)
	check(c, s_held.submitted_peak >= 2, "submitted peak=%d", s_held.submitted_peak)
	drain_held := sp.drain(&c.comp)
	check(c, drain_held.status == .Busy, "drain while held: %v want Busy", drain_held.status)
	held_wait_complete(c, 0)
	held_wait_complete(c, 1)
	old_ticket := c.held[0].ticket
	res_b := sp.complete(&c.comp, c.held[1].ticket)
	check_sp(c, res_b, "complete second first")
	res_a := sp.complete(&c.comp, c.held[0].ticket)
	check_sp(c, res_a, "complete first second")
	for i in 0 ..< 2 {
		h := &c.held[i]
		px2, tst := gt.take_bgra(&h.k)
		check(c, tst == .Ok, "held take: %v", tst)
		if px2 != nil {
			expect_px(c, px2, size320, 45, 120, BLUE, 0, "held outside")
			expect_px(c, px2, size320, 80, 145, PAPER, 1, "held back paper")
			delete(px2)
		}
		check(c, gt.close(&h.k) == .Ok, "held close")
		check(c, gt.release_color(&h.dst) == .Ok, "held release dst")
		h.active = false
	}
	// Late callback: same generation is Busy, after reuse it is Stale.
	late := sp.complete(&c.comp, old_ticket)
	check(c, late.status == .Busy, "repeat complete: %v want Busy", late.status)
	new_ticket, nres := sp.acquire(&c.comp, 0, size320)
	check_sp(c, nres, "acquire after reuse")
	if nres.status == .Ok {
		late2 := sp.complete(&c.comp, old_ticket)
		check(c, late2.status == .Stale, "stale complete after reuse: %v want Stale", late2.status)
		check_sp(c, sp.abort(&c.comp, new_ticket), "abort reused reservation")
	}
	px = render_default(c)
	check(c, px != nil, "render after stale checks")
	delete(px)
}

stage_teardown :: proc(c: ^Ctx) {
	before := stats_of(c)
	check(c, before.live_leases[0] + before.live_leases[1] > 0, "leases live before drain")
	check_sp(c, sp.drain(&c.comp), "drain")
	final, fres := sp.stats(&c.comp)
	check(c, fres.status == .Closed, "stats after drain: %v", fres.status)
	check(c, final.live_leases[0] == 0 && final.live_leases[1] == 0, "final leases zero: %v", final.live_leases)
	check(c, final.lease_bytes[0] == 0 && final.lease_bytes[1] == 0, "final bytes zero")
	live_now := 0
	for bi in 0 ..< 2 {
		for ci in 0 ..< 32 {
			if c.prov.live[bi][ci] {
				live_now += 1
			}
		}
	}
	check(c, live_now == 0, "provider live cells=%d want 0", live_now)
	check(c, c.prov.releases == c.prov.makes, "provider releases=%d makes=%d", c.prov.releases, c.prov.makes)
	check_sp(c, sp.drain(&c.comp), "repeat drain")
	if c.dst_size != {} {
		check(c, gt.release_color(&c.dst) == .Ok, "release main dst")
		c.dst_size = {}
	}
	check_se(c, se.close(&c.host), "close host")
	check(c, gt.destroy(&c.fx) == .Ok, "destroy fixture")
}
