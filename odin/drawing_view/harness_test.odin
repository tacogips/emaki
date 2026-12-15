#+test
#+build darwin
package drawing_view

// Shared fixtures and the offscreen GPU harness. Rendering, staging, submission, waiting and
// readback go through vendor/gekko/gputest and vendor/gekko/gpu only: this package holds no
// native handle, selector or blit of its own. Production code never reads back. Adapted from
// odin/diagram_view/harness_test.odin.

import "base:runtime"
import "core:math"
import "core:testing"
import d "../drawing"
import gpu "../../vendor/gekko/gpu"
import gt "../../vendor/gekko/gputest"
import paths "../../vendor/gekko/paths"
import text "../../vendor/gekko/text"
import NS "core:sys/darwin/Foundation"

// One in-place color and command pair. Slots live inside the Rig, never move and are never
// copied or re-zeroed while bound. `used` tracks occupancy separately from the owners.
Slot :: struct {
	color: gt.Color,
	cmd:   gt.Command,
	used:  bool,
}

// The fixture is embedded so existing callers keep using `&r.renderer`: the promoted field
// is the fixture's borrowed renderer. A Rig lives at one stable address on its creating
// thread and is never copied. Three slots serve A, B and the simultaneous Busy probe.
Rig :: struct {
	using fixture: gt.Fixture,
	pp:            paths.Painter,
	tp:            text.Painter,
	t:             ^testing.T,
	slots:         [3]Slot,
}

rig_painters :: proc(r: ^Rig) -> Painters {
	return Painters{renderer = &r.renderer, paths_painter = &r.pp, text_painter = &r.tp}
}

rig_init :: proc(t: ^testing.T, r: ^Rig) -> bool {
	r.t = t
	if st := gt.init(&r.fixture); !testing.expectf(t, st == .Ok, "gputest.init: %v", st) {
		return false
	}
	rend := gt.renderer(&r.fixture)
	if !testing.expect(t, rend != nil && rend == &r.renderer && gpu.ready(rend), "borrowed renderer is the ready embedded renderer") {
		testing.expect_value(t, gt.destroy(&r.fixture), gt.Status.Ok)
		return false
	}
	if e := paths.painter_init(&r.pp, rend); !testing.expectf(t, e == .None, "paths.painter_init: %v %s", e, paths.painter_detail(&r.pp)) {
		testing.expect_value(t, gt.destroy(&r.fixture), gt.Status.Ok)
		return false
	}
	if e := text.painter_init(&r.tp, rend); !testing.expectf(t, e == .None, "text.painter_init: %v", e) {
		paths.painter_destroy(&r.pp)
		testing.expect_value(t, gt.destroy(&r.fixture), gt.Status.Ok)
		return false
	}
	return true
}

// Outstanding unsubmitted slots are discarded and released first, then the painters, and the
// fixture (and with it the renderer) last.
rig_destroy :: proc(r: ^Rig) {
	for &s in r.slots {
		if s.used {
			testing.expect_value(r.t, gt.discard(&s.cmd), gt.Status.Ok)
			testing.expect_value(r.t, gt.release_color(&s.color), gt.Status.Ok)
			s.used = false
		}
	}
	text.painter_destroy(&r.tp)
	paths.painter_destroy(&r.pp)
	testing.expect_value(r.t, gt.destroy(&r.fixture), gt.Status.Ok)
}

// ---------------------------------------------------------------------------------------
// Failing allocator (copied in spirit from odin/drawing_input tests).
// ---------------------------------------------------------------------------------------

Fail_Alloc :: struct {
	inner:   runtime.Allocator,
	count:   int,
	fail_at: int, // fail the n-th allocating call (1-based), 0 = never
	live:    int, // currently outstanding allocations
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
	f := (^Fail_Alloc)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed:
		f.count += 1
		if f.count == f.fail_at {
			return nil, .Out_Of_Memory
		}
		f.live += 1
	case .Resize, .Resize_Non_Zeroed:
		f.count += 1
		if f.count == f.fail_at {
			return nil, .Out_Of_Memory
		}
		if old_memory == nil {f.live += 1}
	case .Free:
		if old_memory != nil {f.live -= 1}
	}
	return f.inner.procedure(f.inner.data, mode, size, alignment, old_memory, old_size, loc)
}

fail_allocator :: proc(f: ^Fail_Alloc) -> runtime.Allocator {
	return runtime.Allocator{procedure = fail_proc, data = f}
}

// ---------------------------------------------------------------------------------------
// Targets and documents.
// ---------------------------------------------------------------------------------------

LOGICAL :: [2]f64{100, 70}

target_at :: proc(scale: f64, logical := LOGICAL) -> paths.Target {
	return paths.Target{logical = logical, pixels = {int(math.round(logical.x * scale)), int(math.round(logical.y * scale))}}
}

full_clip :: proc(logical := LOGICAL) -> gpu.Rect {
	return gpu.Rect{0, 0, logical.x, logical.y}
}

// Fills `doc` with `items` (borrowed; deep-copied by the document).
make_doc :: proc(t: ^testing.T, doc: ^d.Canvas_Doc, items: []d.Shape, camera := d.Canvas_Camera{0, 0, 1}) -> bool {
	err, _ := d.canvas_restore(doc, 1, "t", camera, items)
	return testing.expectf(t, err == .None, "canvas_restore: %v", err)
}

RED :: d.Rgba{1, 0, 0, 1}
GREEN :: d.Rgba{0, 1, 0, 1}
BLUE :: d.Rgba{0, 0, 1, 1}
WHITE :: d.Rgba{1, 1, 1, 1}

// ---------------------------------------------------------------------------------------
// Offscreen pass with real GPU readback through gputest.
// ---------------------------------------------------------------------------------------

Image :: struct {
	w, h: int,
	px:   []u8, // RGBA, tightly packed, temp allocated
}

CLEAR :: [4]f32{0.2, 0.4, 0.6, 1}

// The f32 clear widened exactly as the original native clear color was.
clear_color :: proc(c: [4]f32) -> gpu.Clear_Color {
	return gpu.Clear_Color{f64(c[0]), f64(c[1]), f64(c[2]), f64(c[3])}
}

// A borrow of one in-place Rig slot plus the open encoder and its attachment. Returned by
// value: only borrows and geometry, never an owner.
Pass :: struct {
	r:      ^Rig,
	target: paths.Target,
	tex:    ^gpu.Target,
	enc:    ^gpu.Encoder,
	slot:   ^Slot,
}

// Discards the slot's unsubmitted command and releases its color, checking both.
slot_abandon :: proc(r: ^Rig, s: ^Slot) {
	testing.expect_value(r.t, gt.discard(&s.cmd), gt.Status.Ok)
	if st := gt.release_color(&s.color); testing.expectf(r.t, st == .Ok, "gputest.release_color: %v", st) {
		s.used = false
	}
}

// A private BGRA8Unorm color cleared to CLEAR with an open fixture encoder in a free slot.
pass_begin :: proc(t: ^testing.T, r: ^Rig, target: paths.Target) -> (p: Pass, ok: bool) {
	size := [2]int{target.pixels.x, target.pixels.y}
	slot: ^Slot
	for &s in r.slots {
		if !s.used {
			slot = &s
			break
		}
	}
	if !testing.expect(t, slot != nil, "no free pass slot") {return}
	if st := gt.make_color(&r.fixture, &slot.color, size, .Private); !testing.expectf(t, st == .Ok, "gputest.make_color: %v", st) {return}
	slot.used = true
	tex := gt.target(&slot.color)
	if !testing.expect(t, tex != nil, "color target") {
		slot_abandon(r, slot)
		return
	}
	if st := gt.begin(&r.fixture, &slot.cmd, &slot.color, size); !testing.expectf(t, st == .Ok, "gputest.begin: %v", st) {
		testing.expect_value(t, gt.release_color(&slot.color), gt.Status.Ok)
		slot.used = false
		return
	}
	enc, ost := gt.open(&slot.cmd, .Clear, clear_color(CLEAR))
	if !testing.expectf(t, ost == .Ok && enc != nil, "gputest.open: %v", ost) {
		slot_abandon(r, slot)
		return
	}
	return Pass{r = r, target = target, tex = tex, enc = enc, slot = slot}, true
}

// Irrevocably discards the unsubmitted command: the fixture ends its encoder once.
pass_discard :: proc(p: ^Pass) {
	slot_abandon(p.r, p.slot)
	p^ = {}
}

// Waits to a terminal status. `.Pending` keeps the pin and permits another wait.
wait_terminal :: proc(k: ^gt.Command) -> gt.Status {
	st := gt.wait(k)
	for st == .Pending {
		st = gt.wait(k)
	}
	return st
}

// Ends the fixture encoder, stages the final copy, submits, waits to a terminal status,
// takes tightly packed BGRA (4 * w * h bytes) and decodes it to RGBA. Every path settles the
// slot: unsubmitted work is discarded, submitted work is waited and closed.
pass_finish :: proc(t: ^testing.T, p: ^Pass) -> (img: Image, ok: bool) {
	r, s := p.r, p.slot
	w, h := p.target.pixels.x, p.target.pixels.y
	size := [2]int{w, h}
	k := &s.cmd
	defer p^ = {}
	if st := gt.end(k); !testing.expectf(t, st == .Ok, "gputest.end: %v", st) {
		slot_abandon(r, s)
		return
	}
	if st := gt.stage_bgra(k, size); !testing.expectf(t, st == .Ok, "gputest.stage_bgra: %v", st) {
		slot_abandon(r, s)
		return
	}
	if st := gt.commit(k); !testing.expectf(t, st == .Ok, "gputest.commit: %v", st) {
		slot_abandon(r, s)
		return
	}
	st := wait_terminal(k)
	waited := testing.expectf(t, st == .Ok, "command did not complete: %v", st)
	bgra: []u8
	if waited {
		got, tst := gt.take_bgra(k)
		if testing.expectf(t, tst == .Ok, "gputest.take_bgra: %v", tst) &&
		   testing.expectf(t, len(got) == 4 * w * h, "readback length %d want %d", len(got), 4 * w * h) {
			bgra = got
		} else if got != nil {
			delete(got)
		}
	}
	cst := gt.close(k)
	closed := testing.expectf(t, cst == .Ok, "gputest.close: %v", cst)
	if closed {
		if rst := gt.release_color(&s.color); testing.expectf(t, rst == .Ok, "gputest.release_color: %v", rst) {
			s.used = false
		}
	}
	defer if bgra != nil {delete(bgra)}
	if !waited || bgra == nil || !closed {return}
	img = Image {
		w  = w,
		h  = h,
		px = make([]u8, w * h * 4, context.temp_allocator),
	}
	for i in 0 ..< w * h {
		img.px[4 * i + 0] = bgra[4 * i + 2]
		img.px[4 * i + 1] = bgra[4 * i + 1]
		img.px[4 * i + 2] = bgra[4 * i + 0]
		img.px[4 * i + 3] = bgra[4 * i + 3]
	}
	return img, true
}

// Encodes `f` into a fresh pass, completes it and retires the ticket. The encode error is
// returned without being asserted so failure tests can inspect it.
render_frame :: proc(t: ^testing.T, r: ^Rig, f: ^Frame, target: paths.Target) -> (img: Image, enc_err: Error, ok: bool) {
	p, pok := pass_begin(t, r, target)
	if !pok {return}
	sub: Submission
	{
		NS.scoped_autoreleasepool()
		sub, enc_err = frame_encode(f, p.enc, p.tex, target)
	}
	img, ok = pass_finish(t, &p)
	// One token per live ticket, after the terminal wait or the discard, even when finishing failed.
	if sub.frame != nil {
		testing.expect_value(t, frame_done(sub), Error.None)
	}
	if !ok {return}
	return img, enc_err, true
}

// Prepares `f` then renders it. Asserts both succeed.
prepare_render :: proc(t: ^testing.T, r: ^Rig, f: ^Frame, in_: Prepare_Input) -> (img: Image, ok: bool) {
	e: Error
	{
		NS.scoped_autoreleasepool()
		e = frame_prepare(f, rig_painters(r), in_)
	}
	if !testing.expectf(t, e == .None, "frame_prepare: %v", e) {return}
	img, ok = render_expect(t, r, f, in_.target)
	return
}

render_expect :: proc(t: ^testing.T, r: ^Rig, f: ^Frame, target: paths.Target) -> (img: Image, ok: bool) {
	e: Error
	img, e, ok = render_frame(t, r, f, target)
	if ok {testing.expectf(t, e == .None, "frame_encode: %v", e)}
	return img, ok && e == .None
}

// ---------------------------------------------------------------------------------------
// Pixel helpers and the independent source-over oracle (f64, rounded to a byte per draw).
// ---------------------------------------------------------------------------------------

pixel :: proc(img: Image, x, y: int) -> [4]u8 {
	o := 4 * (y * img.w + x)
	return {img.px[o], img.px[o + 1], img.px[o + 2], img.px[o + 3]}
}

// The pixel containing logical point (lx, ly) at `scale`.
sample :: proc(img: Image, scale: f64, lx, ly: f64) -> [4]u8 {
	return pixel(img, int(math.floor(lx * scale)), int(math.floor(ly * scale)))
}

clear_bytes :: proc() -> [4]u8 {
	return {u8(math.round(f64(CLEAR[0]) * 255)), u8(math.round(f64(CLEAR[1]) * 255)), u8(math.round(f64(CLEAR[2]) * 255)), u8(math.round(f64(CLEAR[3]) * 255))}
}

// Source-over of straight `src` onto an opaque destination, byte rounded.
over :: proc(dst: [3]f64, src: [4]f32) -> [3]f64 {
	a := f64(src[3])
	out: [3]f64
	for k in 0 ..< 3 {
		out[k] = math.round((f64(src[k]) * a + dst[k] * (1 - a)) * 255) / 255
	}
	return out
}

clear_rgb :: proc() -> [3]f64 {
	return {math.round(f64(CLEAR[0]) * 255) / 255, math.round(f64(CLEAR[1]) * 255) / 255, math.round(f64(CLEAR[2]) * 255) / 255}
}

// Source-over sequence in submission order over the clear color.
seq :: proc(layers: ..[4]f32) -> [3]f64 {
	c := clear_rgb()
	for l in layers {
		c = over(c, l)
	}
	return c
}

near :: proc(got: [4]u8, want: [3]f64, tol: int) -> bool {
	for k in 0 ..< 3 {
		if abs(int(got[k]) - int(math.round(want[k] * 255))) > tol {return false}
	}
	return true
}

expect_near :: proc(t: ^testing.T, img: Image, scale: f64, lx, ly: f64, want: [3]f64, what: string, tol := 2, loc := #caller_location) {
	got := sample(img, scale, lx, ly)
	testing.expectf(t, near(got, want, tol), "%s at (%.2f, %.2f) scale %.0f: got %v want %v", what, lx, ly, scale, got, want, loc = loc)
}

expect_clear :: proc(t: ^testing.T, img: Image, scale: f64, lx, ly: f64, what: string, loc := #caller_location) {
	got := sample(img, scale, lx, ly)
	testing.expectf(t, got == clear_bytes(), "%s: pixel at (%.2f, %.2f) scale %.0f is %v, want untouched %v", what, lx, ly, scale, got, clear_bytes(), loc = loc)
}

images_equal :: proc(a, b: Image) -> bool {
	if a.w != b.w || a.h != b.h {return false}
	for i in 0 ..< len(a.px) {
		if a.px[i] != b.px[i] {return false}
	}
	return true
}

is_clear :: proc(img: Image) -> bool {
	c := clear_bytes()
	for i in 0 ..< img.w * img.h {
		if pixel(img, i % img.w, i / img.w) != c {return false}
	}
	return true
}

// Number of pixels that differ from the clear color.
ink_count :: proc(img: Image) -> int {
	c := clear_bytes()
	n := 0
	for i in 0 ..< img.w * img.h {
		if pixel(img, i % img.w, i / img.w) != c {n += 1}
	}
	return n
}

// Pixels differing from the clear color outside the logical box [x0, x1) x [y0, y1).
ink_outside :: proc(img: Image, scale: f64, x0, y0, x1, y1: f64) -> int {
	c := clear_bytes()
	n := 0
	for y in 0 ..< img.h {
		for x in 0 ..< img.w {
			// Pixel footprint [x, x + 1) / scale; allow a boundary pixel only if it overlaps.
			px0, px1 := f64(x) / scale, f64(x + 1) / scale
			py0, py1 := f64(y) / scale, f64(y + 1) / scale
			inside := px0 >= x0 - 1e-9 && px1 <= x1 + 1e-9 && py0 >= y0 - 1e-9 && py1 <= y1 + 1e-9
			if !inside && pixel(img, x, y) != c {n += 1}
		}
	}
	return n
}

// Oracle compositor over the full image, byte rounded after every draw.
Oracle :: struct {
	w, h: int,
	px:   [][3]f64,
}

oracle_init :: proc(w, h: int) -> Oracle {
	o := Oracle {
		w  = w,
		h  = h,
		px = make([][3]f64, w * h, context.temp_allocator),
	}
	for i in 0 ..< w * h {
		o.px[i] = clear_rgb()
	}
	return o
}

// A quad over the physical pixel box using the rule "first pixel whose center is not left
// of the edge", written out independently of gpu.edge_to_pixel.
oracle_quad :: proc(o: ^Oracle, lx, ly, lw, lh: f64, logical: [2]f64, color: [4]f32, clip: gpu.Rect) {
	l := max(lx, clip.x, 0)
	tp := max(ly, clip.y, 0)
	r := min(lx + lw, clip.x + clip.width, logical.x)
	b := min(ly + lh, clip.y + clip.height, logical.y)
	if !(l < r) || !(tp < b) {return}
	px0 := int(math.ceil(l / logical.x * f64(o.w) - 0.5))
	py0 := int(math.ceil(tp / logical.y * f64(o.h) - 0.5))
	px1 := int(math.ceil(r / logical.x * f64(o.w) - 0.5))
	py1 := int(math.ceil(b / logical.y * f64(o.h) - 0.5))
	for y in max(py0, 0) ..< min(py1, o.h) {
		for x in max(px0, 0) ..< min(px1, o.w) {
			o.px[y * o.w + x] = over(o.px[y * o.w + x], color)
		}
	}
}

// Every pixel within `tol` byte levels; pixels the oracle left at the clear color exactly.
compare_oracle :: proc(t: ^testing.T, img: Image, o: Oracle, tol: int, what: string, loc := #caller_location) -> bool {
	worst := 0
	wx, wy, wc := -1, -1, 0
	for y in 0 ..< img.h {
		for x in 0 ..< img.w {
			p := o.px[y * o.w + x]
			untouched := p == clear_rgb()
			for k in 0 ..< 3 {
				want := int(math.round(p[k] * 255))
				got := int(pixel(img, x, y)[k])
				diff := abs(want - got)
				limit := 0 if untouched else tol
				if diff > limit && diff > worst {
					worst = diff
					wx, wy, wc = x, y, k
				}
			}
		}
	}
	if worst > 0 {
		want := int(math.round(o.px[wy * o.w + wx][wc] * 255))
		testing.expectf(t, false, "%s: worst pixel (%d,%d) channel %d want %d got %d", what, wx, wy, wc, want, pixel(img, wx, wy)[wc], loc = loc)
		return false
	}
	return true
}
