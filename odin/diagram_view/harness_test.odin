#+build darwin
#+test
package emaki_diagram_view

// Shared fixtures and the offscreen GPU harness. Rendering, staging, submission, waiting and
// readback go through vendor/gekko/gputest and vendor/gekko/gpu only: this package holds no
// native handle, selector or blit of its own. Production code never reads back.

import "core:math"
import "core:testing"
import NS "core:sys/darwin/Foundation"
import dg "../diagram"
import gpu "../../vendor/gekko/gpu"
import gputest "../../vendor/gekko/gputest"
import paths "../../vendor/gekko/paths"
import text "../../vendor/gekko/text"

// The fixture is embedded so existing callers keep using `&rig.renderer`: the promoted field
// is the fixture's borrowed renderer. A Rig lives at one stable address on its creating
// thread and is never copied.
Rig :: struct {
	using fixture: gputest.Fixture,
	pp:            paths.Painter,
	tp:            text.Painter,
	view:          View,
	t:             ^testing.T,
}

rig_init :: proc(t: ^testing.T, r: ^Rig) -> bool {
	r.t = t
	if st := gputest.init(&r.fixture); !testing.expectf(t, st == .Ok, "gputest.init: %v", st) {
		return false
	}
	rend := gputest.renderer(&r.fixture)
	if !testing.expect(t, rend != nil && rend == &r.renderer && gpu.ready(rend), "borrowed renderer is the ready embedded renderer") {
		testing.expect_value(t, gputest.destroy(&r.fixture), gputest.Status.Ok)
		return false
	}
	if e := paths.painter_init(&r.pp, rend); !testing.expectf(t, e == .None, "paths.painter_init: %v %s", e, paths.painter_detail(&r.pp)) {
		testing.expect_value(t, gputest.destroy(&r.fixture), gputest.Status.Ok)
		return false
	}
	if e := text.painter_init(&r.tp, rend); !testing.expectf(t, e == .None, "text.painter_init: %v", e) {
		paths.painter_destroy(&r.pp)
		testing.expect_value(t, gputest.destroy(&r.fixture), gputest.Status.Ok)
		return false
	}
	if e := view_init(&r.view, rend, &r.pp, &r.tp); !testing.expectf(t, e == .None, "view_init: %v", e) {
		text.painter_destroy(&r.tp)
		paths.painter_destroy(&r.pp)
		testing.expect_value(t, gputest.destroy(&r.fixture), gputest.Status.Ok)
		return false
	}
	return true
}

// Children first, the fixture (and with it the renderer) last.
rig_destroy :: proc(r: ^Rig) {
	view_destroy(&r.view)
	text.painter_destroy(&r.tp)
	paths.painter_destroy(&r.pp)
	testing.expect_value(r.t, gputest.destroy(&r.fixture), gputest.Status.Ok)
}

// ---------------------------------------------------------------------------------------
// Fixtures. All slices are static so documents can be built without ownership concerns.
// ---------------------------------------------------------------------------------------

@(private = "file")
LIT0 :: dg.Coord{lit = 0}
@(private = "file")
LIT100 :: dg.Coord{lit = 100}

// A 100 x 100 rectangle path (scaled to the element box), fill only (no stroke).
@(private = "file")
rect_cmds := [5]dg.Path_Cmd {
	{kind = .Move_To, c = {LIT0, LIT0, {}, {}, {}, {}}},
	{kind = .Ln_To, c = {LIT100, LIT0, {}, {}, {}, {}}},
	{kind = .Ln_To, c = {LIT100, LIT100, {}, {}, {}, {}}},
	{kind = .Ln_To, c = {LIT0, LIT100, {}, {}, {}, {}}},
	{kind = .Close},
}

@(private = "file")
rect_paths := [1]dg.Path_Def{{w = i64(100), h = i64(100), fill = .Norm, no_stroke = true, cmds = rect_cmds[:]}}

@(private = "file")
rect_ports := [2]dg.Port_Def {
	{id = "n", x = {is_var = true, name = "hc"}, y = {lit = 0}},
	{id = "s", x = {is_var = true, name = "hc"}, y = {is_var = true, name = "b"}},
}

@(private = "file")
rect_shapes := [1]dg.Shape_Def {
	{
		id = "rect",
		default_size = {100, 60},
		text_rect = dg.Text_Rect_Def{l = {lit = 0}, t = {lit = 0}, r = {is_var = true, name = "r"}, b = {is_var = true, name = "b"}},
		ports = rect_ports[:],
		path_lst = rect_paths[:],
	},
}

fixture_catalog :: proc() -> dg.Shape_Catalog {
	return dg.Shape_Catalog{shapes = rect_shapes[:]}
}

// Canvas 96 x 64 logical at the given backing scale; origin is fractional on purpose.
fixture_input :: proc(doc: ^dg.Diagram_Doc, cat: ^dg.Shape_Catalog, sc: ^Sidecar_Input, zoom: u32, scale: f64, revision: u64) -> Prepare_Input {
	logical := [2]f64{100, 70}
	return Prepare_Input {
		doc = doc,
		catalog = cat,
		sidecar = sc,
		scene_revision = revision,
		camera = dg.camera_make(0, 0, zoom),
		origin = {3.25, 2.5},
		size = {96, 64},
		clip = gpu.Rect{0, 0, logical.x, logical.y},
		target = paths.Target{logical = logical, pixels = {int(math.round(logical.x * scale)), int(math.round(logical.y * scale))}},
	}
}

// ---------------------------------------------------------------------------------------
// Offscreen readback.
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

// Discards unsubmitted work and checks the status. Safe on an already empty command.
command_discard :: proc(t: ^testing.T, k: ^gputest.Command) {
	testing.expect_value(t, gputest.discard(k), gputest.Status.Ok)
}

// Ends the fixture encoder, stages the final copy, submits, waits to a terminal status and
// takes tightly packed top-down BGRA (4 * w * h bytes, freed by the caller with
// `delete(bytes, allocator)`). Every path leaves `k` empty: unsubmitted work is discarded and
// submitted work is waited to a terminal status and closed. The caller balances its view token
// exactly once afterwards, whether or not the work was submitted.
readback_bgra :: proc(t: ^testing.T, k: ^gputest.Command, size: [2]int, allocator := context.allocator) -> (bytes: []u8, ok: bool) {
	if st := gputest.end(k); !testing.expectf(t, st == .Ok, "gputest.end: %v", st) {
		command_discard(t, k)
		return
	}
	if st := gputest.stage_bgra(k, size); !testing.expectf(t, st == .Ok, "gputest.stage_bgra: %v", st) {
		command_discard(t, k)
		return
	}
	if st := gputest.commit(k); !testing.expectf(t, st == .Ok, "gputest.commit: %v", st) {
		command_discard(t, k)
		return
	}
	st := gputest.wait(k)
	for st == .Pending {
		st = gputest.wait(k)
	}
	waited := testing.expectf(t, st == .Ok, "command did not complete: %v", st)
	if waited {
		got, tst := gputest.take_bgra(k, allocator)
		if testing.expectf(t, tst == .Ok, "gputest.take_bgra: %v", tst) &&
		   testing.expectf(t, len(got) == 4 * size.x * size.y, "readback length %d want %d", len(got), 4 * size.x * size.y) {
			bytes = got
		} else if got != nil {
			delete(got, allocator)
		}
	}
	cst := gputest.close(k)
	testing.expectf(t, cst == .Ok, "gputest.close: %v", cst)
	ok = waited && bytes != nil && cst == .Ok
	if !ok && bytes != nil {
		delete(bytes, allocator)
		bytes = nil
	}
	return
}

// Swaps red and blue once into temp storage, keeping alpha.
bgra_to_image :: proc(bgra: []u8, w, h: int) -> Image {
	img := Image {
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
	return img
}

// Prepares `in_`, encodes into a production-borrowed encoder over a private color, then
// stages, waits and decodes. The pass clears to CLEAR.
render_input :: proc(t: ^testing.T, r: ^Rig, in_: ^Prepare_Input) -> (img: Image, ok: bool) {
	if e := view_prepare(&r.view, in_); !testing.expectf(t, e == .None, "view_prepare: %v", e) {return}
	return render_published(t, r, in_.target)
}

render_published :: proc(t: ^testing.T, r: ^Rig, target: paths.Target) -> (img: Image, ok: bool) {
	e: Error
	img, e, ok = render_raw(t, r, target, target, false)
	if ok {testing.expectf(t, e == .None, "view_encode: %v", e)}
	return img, ok && e == .None
}

// Like `render_published` but encodes with `encode_target` (which may mismatch) and may
// leave a narrow scissor from "earlier work". Returns the encode error without asserting.
render_raw :: proc(t: ^testing.T, r: ^Rig, target, encode_target: paths.Target, narrow_first: bool) -> (img: Image, enc_err: Error, ok: bool) {
	size := [2]int{target.pixels.x, target.pixels.y}
	color: gputest.Color
	if st := gputest.make_color(&r.fixture, &color, size, .Private); !testing.expectf(t, st == .Ok, "gputest.make_color: %v", st) {return}
	defer testing.expect_value(t, gputest.release_color(&color), gputest.Status.Ok)
	cmd: gputest.Command
	if st := gputest.begin(&r.fixture, &cmd, &color, size); !testing.expectf(t, st == .Ok, "gputest.begin: %v", st) {return}
	defer command_discard(t, &cmd)
	enc, ost := gputest.open(&cmd, .Clear, clear_color(CLEAR))
	if !testing.expectf(t, ost == .Ok && enc != nil, "gputest.open: %v", ost) {return}
	if narrow_first {
		testing.expect(t, gpu.set_clip(enc, size, gpu.Pixel_Box{5, 5, 12, 12}), "narrow clip")
	}
	sub: Submission
	{
		NS.scoped_autoreleasepool()
		sub, enc_err = view_encode(&r.view, enc, encode_target)
	}
	bgra, rok := readback_bgra(t, &cmd, size)
	// One token per nonnil submission, after the terminal wait or the discard.
	view_submission_done(&r.view, sub)
	if !rok {return}
	defer delete(bgra)
	return bgra_to_image(bgra, size.x, size.y), enc_err, true
}

// ---------------------------------------------------------------------------------------
// Independent compositor oracle (f64, source-over, rounded to a byte after every draw).
// ---------------------------------------------------------------------------------------

Oracle :: struct {
	w, h: int,
	px:   [][4]f64, // straight values in [0, 1]; alpha of the opaque clear stays one
}

oracle_init :: proc(w, h: int) -> Oracle {
	o := Oracle {
		w  = w,
		h  = h,
		px = make([][4]f64, w * h, context.temp_allocator),
	}
	for i in 0 ..< w * h {
		o.px[i] = {f64(CLEAR[0]), f64(CLEAR[1]), f64(CLEAR[2]), f64(CLEAR[3])}
		for k in 0 ..< 4 {
			o.px[i][k] = math.round(o.px[i][k] * 255) / 255
		}
	}
	return o
}

oracle_blend :: proc(o: ^Oracle, x, y: int, rgb: [3]f64, a: f64) {
	if x < 0 || y < 0 || x >= o.w || y >= o.h || !(a > 0) {return}
	d := &o.px[y * o.w + x]
	for k in 0 ..< 3 {
		d[k] = math.round((rgb[k] * a + d[k] * (1 - a)) * 255) / 255
	}
	d[3] = math.round((a + d[3] * (1 - a)) * 255) / 255
}

// A quad over the physical pixel box with `gpu.edge_to_pixel` style rounding written
// out independently: first pixel whose center is not left of the edge.
oracle_quad :: proc(o: ^Oracle, lx, ly, lw, lh: f64, logical: [2]f64, color: [4]f32, clip: gpu.Rect) {
	l := max(lx, clip.x, 0)
	t := max(ly, clip.y, 0)
	r := min(lx + lw, clip.x + clip.width, logical.x)
	b := min(ly + lh, clip.y + clip.height, logical.y)
	if !(l < r) || !(t < b) {return}
	// Same operation order as the production pixel rule so exact ties agree.
	px0 := int(math.ceil(l / logical.x * f64(o.w) - 0.5))
	py0 := int(math.ceil(t / logical.y * f64(o.h) - 0.5))
	px1 := int(math.ceil(r / logical.x * f64(o.w) - 0.5))
	py1 := int(math.ceil(b / logical.y * f64(o.h) - 0.5))
	for y in max(py0, 0) ..< min(py1, o.h) {
		for x in max(px0, 0) ..< min(px1, o.w) {
			oracle_blend(o, x, y, {f64(color[0]), f64(color[1]), f64(color[2])}, f64(color[3]))
		}
	}
}

// An axis-aligned polygon fill by the 4 x 4 lattice at offsets (2i + 1) / 8, in physical
// pixels, clipped by the half-open logical clip.
oracle_rect_fill :: proc(o: ^Oracle, px0, py0, px1, py1: f64, color: [4]f32, logical: [2]f64, clip: gpu.Rect) {
	sx := f64(o.w) / logical.x
	sy := f64(o.h) / logical.y
	cx0, cy0 := clip.x * sx, clip.y * sy
	cx1, cy1 := (clip.x + clip.width) * sx, (clip.y + clip.height) * sy
	for y in 0 ..< o.h {
		for x in 0 ..< o.w {
			n := 0
			for j in 0 ..< 4 {
				for i in 0 ..< 4 {
					sxp := f64(x) + f64(2 * i + 1) * 0.125
					syp := f64(y) + f64(2 * j + 1) * 0.125
					if sxp >= px0 && sxp < px1 && syp >= py0 && syp < py1 && sxp >= cx0 && sxp < cx1 && syp >= cy0 && syp < cy1 {
						n += 1
					}
				}
			}
			if n > 0 {
				oracle_blend(o, x, y, {f64(color[0]), f64(color[1]), f64(color[2])}, f64(color[3]) * f64(n) / 16.0)
			}
		}
	}
}

// Compares every pixel. Pixels the oracle leaves exactly at the clear color must match
// exactly; others may differ by `tol` byte levels per channel. Reports the worst pixel.
compare_image :: proc(t: ^testing.T, img: Image, o: Oracle, tol: int, what: string) -> bool {
	worst := 0
	wx, wy, wc := -1, -1, 0
	for y in 0 ..< img.h {
		for x in 0 ..< img.w {
			p := o.px[y * o.w + x]
			untouched := true
			clear := CLEAR
			for k in 0 ..< 4 {
				if p[k] != math.round(f64(clear[k]) * 255) / 255 {untouched = false}
			}
			for k in 0 ..< 4 {
				want := int(math.round(p[k] * 255))
				got := int(img.px[4 * (y * img.w + x) + k])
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
		got := int(img.px[4 * (wy * img.w + wx) + wc])
		testing.expectf(t, false, "%s: worst pixel (%d,%d) channel %d want %d got %d", what, wx, wy, wc, want, got)
		return false
	}
	return true
}
