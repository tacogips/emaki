#+build darwin
#+test
package document_host_native

// Offscreen rendering of a Host's text through rich_layout and rich_paint on Gekko test
// targets at 1x and 2x. Expected pixel regions come from fixed geometry written by hand
// (row bands of the 20 point line height, the known width of a three character Japanese
// highlight), not from the layout under test. A missing device fails; it never skips.

import "core:fmt"
import "core:testing"
import NS "core:sys/darwin/Foundation"

import host ".."
import dv "../../document_view"
import gpu "../../../vendor/gekko/gpu"
import gt "../../../vendor/gekko/gputest"
import text "../../../vendor/gekko/text"
import rf "../../../tests/render_frame"
import rl "../../rich_layout"
import rp "../../rich_paint"

CLEAR :: [4]f32{0.9, 0.85, 0.7, 1}
LOGICAL :: [2]f64{200, 100}

Image :: struct {
	w, h: int,
	px:   []u8, // RGBA
}

clear_byte :: proc(k: int) -> int {
	c := CLEAR
	return int(f64(c[k]) * 255 + 0.5)
}

is_clear :: proc(img: Image, x, y: int) -> bool {
	o := 4 * (y * img.w + x)
	return int(img.px[o]) == clear_byte(0) && int(img.px[o + 1]) == clear_byte(1) && int(img.px[o + 2]) == clear_byte(2)
}

// ink counts pixels differing from the clear color in the half-open box.
ink :: proc(img: Image, x0, y0, x1, y1: int) -> int {
	n := 0
	for y in max(y0, 0) ..< min(y1, img.h) {
		for x in max(x0, 0) ..< min(x1, img.w) {
			if !is_clear(img, x, y) {
				n += 1
			}
		}
	}
	return n
}

// red counts pixels that are pure highlight red.
red :: proc(img: Image, x0, y0, x1, y1: int) -> int {
	n := 0
	for y in max(y0, 0) ..< min(y1, img.h) {
		for x in max(x0, 0) ..< min(x1, img.w) {
			o := 4 * (y * img.w + x)
			if img.px[o] == 255 && img.px[o + 1] == 0 && img.px[o + 2] == 0 {
				n += 1
			}
		}
	}
	return n
}

render :: proc(t: ^testing.T, fixture: ^gt.Fixture, painter: ^rp.Painter, view: rl.View, scale: f64) -> (img: Image, ok: bool) {
	pool := NS.AutoreleasePool.alloc()->init()
	defer pool->drain()
	pixels := [2]int{int(LOGICAL.x * scale), int(LOGICAL.y * scale)}
	tr := new(rf.Frame, context.temp_allocator)
	if !testing.expect_value(t, rf.begin(tr, fixture, pixels), gt.Status.Ok) {
		return
	}
	defer rf.release(tr)
	clear := gpu.Clear_Color{f64(CLEAR[0]), f64(CLEAR[1]), f64(CLEAR[2]), f64(CLEAR[3])}
	frame, err := rp.begin_frame(painter, tr.cmd, tr.pass, tr.target, LOGICAL, true, clear)
	if !testing.expectf(t, err == .None, "begin_frame: %v", err) {
		return
	}
	params := rp.Panel_Params {
		bounds      = gpu.Rect{0, 0, LOGICAL.x, LOGICAL.y},
		clip        = gpu.Rect{0, 0, LOGICAL.x, LOGICAL.y},
		composition = rp.Color{0.2, 0.2, 0.9, 1},
		cursor      = rp.Color{0, 0, 0, 1},
		content_key = view.inputs.content_key,
		font_key    = view.inputs.font_key,
	}
	handle, perr := rp.prepare_panel(painter, frame, view, &params)
	if !testing.expectf(t, perr == .None, "prepare_panel: %v", perr) {
		rp.abort(painter, frame)
		return
	}
	enc, st := gt.open(&tr.work, .Clear, clear)
	if !testing.expect_value(t, st, gt.Status.Ok) {
		rp.abort(painter, frame)
		return
	}
	eerr := rp.encode_panel(painter, handle, enc)
	testing.expectf(t, eerr == .None, "encode_panel: %v", eerr)
	testing.expect_value(t, gt.end(&tr.work), gt.Status.Ok)
	token, serr := rp.submit(painter, frame)
	if !testing.expectf(t, serr == .None, "submit: %v", serr) {
		return
	}
	if !testing.expect_value(t, gt.stage_bgra(&tr.work, tr.size), gt.Status.Ok) {
		return
	}
	testing.expect_value(t, gt.commit(&tr.work), gt.Status.Ok)
	tr.submitted = true
	status_ok := testing.expect_value(t, gt.wait(&tr.work), gt.Status.Ok)
	testing.expect_value(t, rp.complete(painter, token), rp.Error.None)
	if !status_ok {
		return
	}
	bytes, tst := gt.take_bgra(&tr.work, context.temp_allocator)
	if !testing.expect_value(t, tst, gt.Status.Ok) {
		return
	}
	// Validate dimensions and byte length before trusting any pixel, then swap BGRA to RGBA.
	if !testing.expect_value(t, len(bytes), pixels.x * pixels.y * 4) {
		return
	}
	for i := 0; i < len(bytes); i += 4 {
		bytes[i], bytes[i + 2] = bytes[i + 2], bytes[i]
	}
	return Image{w = pixels.x, h = pixels.y, px = bytes}, true
}

@(test)
host_text_renders_at_1x_and_2x_with_independent_probes :: proc(t: ^testing.T) {
	h: host.Host
	testing.expect_value(t, host.host_init(&h), host.Error.None)
	defer host.host_destroy(&h)
	// First hard line is five Japanese characters (80 points wide). The second wraps.
	body := "こんにちは\nHello wide text to wrap around the pane"
	testing.expect_value(t, host.bind(&h, dv.Text_Source{text = body}).err, host.Error.None)
	testing.expect_value(t, host.set_selection16(&h, {0, 3}, false).err, host.Error.None)

	layout: Layout
	testing.expect_value(t, layout_init(&layout), Error.None)
	defer layout_destroy(&layout)
	view, lerr := layout_host(&layout, &h, i32(LOGICAL.x), i32(LOGICAL.y))
	if !testing.expect_value(t, lerr, Error.None) {
		return
	}
	testing.expect(t, len(view.rows) >= 3, "text shaped into at least three rows")

	// Highlight over the selected three characters: 48 x 20 at the origin, from the known
	// 16 point advance of a Japanese character, not from the shaped geometry.
	view.backgrounds = []rl.Background{{rl.Rect{0, 0, 48, 20}, rp.Color{1, 0, 0, 1}}}

	fixture: gt.Fixture
	if !testing.expect_value(t, gt.init(&fixture), gt.Status.Ok) {
		return
	}
	defer testing.expect_value(t, gt.destroy(&fixture), gt.Status.Ok)
	renderer := gt.renderer(&fixture)
	tp: text.Painter
	if e := text.painter_init(&tp, renderer); !testing.expectf(t, e == .None, "text.painter_init: %v", e) {
		return
	}
	defer text.painter_destroy(&tp)
	painter: rp.Painter
	if e := rp.painter_init(&painter, renderer, &tp, context.allocator); !testing.expectf(t, e == .None, "painter_init: %v", e) {
		return
	}
	defer testing.expect_value(t, rp.painter_destroy(&painter), rp.Error.None)

	ink_1x := 0
	for scale in ([2]f64{1, 2}) {
		img, ok := render(t, &fixture, &painter, view, scale)
		if !ok {
			return
		}
		s := int(scale)
		testing.expect_value(t, img.w, 200 * s)
		testing.expect_value(t, img.h, 100 * s)
		// Rows 1..3 hold text (60 points). Everything from y=80 down stays clear.
		testing.expectf(t, ink(img, 0, 0, 200 * s, 60 * s) > 200 * s, "scale %d: text ink in the first three rows", s)
		testing.expect_value(t, ink(img, 0, 80 * s, 200 * s, 100 * s), 0)
		// The first row holds only five Japanese characters: nothing right of x = 100.
		testing.expect_value(t, ink(img, 100 * s, 0, 200 * s, 20 * s), 0)
		// Highlight: most of the 48 x 20 box is pure red; no red anywhere else (no spill).
		box := 48 * 20 * s * s
		got := red(img, 0, 0, 48 * s, 20 * s)
		testing.expectf(t, got * 10 >= box * 6, "scale %d: highlight covers %d of %d pixels", s, got, box)
		testing.expect_value(t, red(img, 0, 0, 200 * s, 100 * s) - got, 0)
		// Negative displaced probe: the same box moved down by 40 points sees no highlight.
		testing.expect_value(t, red(img, 0, 40 * s, 48 * s, 60 * s), 0)
		total := ink(img, 0, 0, img.w, img.h)
		if s == 1 {
			ink_1x = total
		} else {
			testing.expectf(t, total > ink_1x * 2, "2x ink %d should exceed twice the 1x ink %d", total, ink_1x)
		}
		fmt.printfln("document_host native_render: scale=%d size=%dx%d ink=%d highlight=%d/%d", s, img.w, img.h, total, got, box)
	}
}
