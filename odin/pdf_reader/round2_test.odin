#+test
#+build darwin
package pdf_reader

// Round 2 regressions (review.md findings 3, 6 and 7), headless: no Metal device is needed.
//   * reader_scroll never leaves [lo, hi) with absent, zero or sub-ULP bounds (finding 3);
//   * build_map rejects an overflowing prefix sum and a zoom that would overflow it (finding 6.1);
//   * reader_prepare rejects a negative or overflowing clip before anything is requested (6.3);
//   * both lasso windings, repeated points and UTF-8 text select identically (finding 7.1);
//   * source errors from text_layer / image_regions emit nothing and balance leases (7.2).

import "base:runtime"
import "core:strings"
import "core:testing"
import "core:unicode/utf8"
import page "../page"
import pc "../pdf_cache"
import gpu "../../vendor/gekko/gpu"

// ---------------------------------------------------------------------------
// Finding 3: wheel scroll keeps the current page inside the range

@(test)
test_scroll_keeps_current_page_in_range :: proc(t: ^testing.T) {
	e: Env
	ok := env_init(t, &e, 3)
	defer env_destroy(t, &e)
	if !ok {
		return
	}
	his := [2]u32{1, 3}
	for layout in Layout {
		// 0: no bounds at all, 1: zero height, 2: a height below one ULP of every slot start.
		for mode in 0 ..< 3 {
			for hi in his {
				r: Reader
				if err := reader_init(&r, &e.cache, &e.reg, fixture_source(&e.fx), e.rd_alloc); !testing.expect_value(t, err, Error.None) {
					return
				}
				reader_set_layout(&r, layout)
				reader_set_range(&r, 0, hi)
				switch mode {
				case 1:
					reader_set_bounds(&r, true, Rect{0, 0, 1000, 0})
				case 2:
					reader_set_bounds(&r, true, Rect{0, 0, 1000, 1e-30})
				}
				for dir in 0 ..< 2 {
					delta := f32(-5000) if dir == 0 else f32(5000)
					for step in 0 ..< 4 {
						res := reader_scroll(&r, delta, .Pixels)
						s := reader_snapshot(&r)
						testing.expect_value(t, res.err, Error.None)
						testing.expectf(
							t,
							in_range(s.cur, s.lo, s.hi),
							"layout %v mode %d hi %d dir %d step %d: cur %d outside [%d, %d)",
							layout,
							mode,
							hi,
							dir,
							step,
							s.cur,
							s.lo,
							s.hi,
						)
						if layout == .Single {
							testing.expectf(t, s.cur == 0, "Single wheel moved the current page to %d (mode %d hi %d)", s.cur, mode, hi)
						}
						if res.event.kind == .Page_Changed {
							testing.expect(t, in_range(res.event.pageno, s.lo, s.hi), "PageChanged names a page outside the range")
						}
					}
				}
				reader_release(&r)
			}
		}
	}
}

// ---------------------------------------------------------------------------
// Finding 6.1: nonfinite derived geometry is rejected before publication

@(private = "file")
huge_id :: proc(state: rawptr) -> u64 {
	return 0xB16
}

@(private = "file")
huge_count :: proc(state: rawptr) -> u32 {
	return 200
}

// Base height 3e36 per page: every slot is finite, but 200 of them overflow the prefix sum.
@(private = "file")
huge_meta :: proc(state: rawptr, pg: u32) -> (page.Page_Meta, bool) {
	return page.Page_Meta{width = 1, height = 5e33, kind = page.source_kind_pdf()}, true
}

// Base height 1e36: the total is finite at 100 percent and overflows at 200 percent.
@(private = "file")
edge_meta :: proc(state: rawptr, pg: u32) -> (page.Page_Meta, bool) {
	return page.Page_Meta{width = 1, height = 1.6667e33, kind = page.source_kind_pdf()}, true
}

@(private = "file")
stub_text :: proc(state: rawptr, pg: u32, allocator: runtime.Allocator) -> (page.Text_Layer_Lease, bool, page.Resource_Error) {
	return {}, false, .None
}

@(private = "file")
stub_regions :: proc(state: rawptr, pg: u32, allocator: runtime.Allocator) -> (page.Image_Region_Lease, page.Resource_Error) {
	return {}, .None
}

@(private = "file")
stub_render :: proc(state: rawptr, pg, width_px, height_px: u32, cancel: ^page.Cancel_Token, allocator: runtime.Allocator) -> (page.Rgba_Bitmap, page.Render_Error, page.Resource_Error) {
	return {}, page.Render_Error{kind = .Page_Out_Of_Range}, .None
}

@(private = "file")
huge_table := page.Page_Source_Table {
	source_id     = huge_id,
	page_count    = huge_count,
	page_meta     = huge_meta,
	text_layer    = stub_text,
	image_regions = stub_regions,
	render        = stub_render,
}

@(private = "file")
edge_table := page.Page_Source_Table {
	source_id     = huge_id,
	page_count    = huge_count,
	page_meta     = edge_meta,
	text_layer    = stub_text,
	image_regions = stub_regions,
	render        = stub_render,
}

@(test)
test_build_map_rejects_overflowing_total :: proc(t: ^testing.T) {
	e: Env
	ok := env_init(t, &e, 3)
	defer env_destroy(t, &e)
	if !ok {
		return
	}
	src := page.Page_Source {
		table = &huge_table,
	}
	m, err := build_map(src, 200, 100, e.alloc)
	testing.expect_value(t, err, Error.Bad_Geometry)
	testing.expect(t, m.lines == 0 && !m.ready, "a rejected map is not published")

	// reader_init reports it and leaves no consumer, subscription or storage behind.
	r: Reader
	ierr := reader_init(&r, &e.cache, &e.reg, src, e.rd_alloc)
	testing.expect_value(t, ierr, Error.Bad_Geometry)
	testing.expect_value(t, pc.consumer_count(pc.cache_core(&e.cache)), 0)
	subs, _, _ := registry_pending(&e.reg)
	testing.expect_value(t, subs, 0)
}

@(test)
test_zoom_overflow_keeps_previous_map :: proc(t: ^testing.T) {
	e: Env
	ok := env_init(t, &e, 3)
	defer env_destroy(t, &e)
	if !ok {
		return
	}
	src := page.Page_Source {
		table = &edge_table,
	}
	r: Reader
	if err := reader_init(&r, &e.cache, &e.reg, src, e.rd_alloc); !testing.expect_value(t, err, Error.None) {
		return
	}
	defer reader_release(&r)
	before := reader_snapshot(&r)
	testing.expect(t, before.total_height - before.total_height == 0, "the map at 100 percent is finite")
	err := reader_set_zoom(&r, 200)
	testing.expect_value(t, err, Error.Bad_Geometry)
	after := reader_snapshot(&r)
	testing.expect_value(t, after.zoom, before.zoom)
	testing.expect_value(t, after.scroll_y, before.scroll_y)
	testing.expect_value(t, after.total_height, before.total_height)
	testing.expect(t, !after.released && after.subscribed && after.has_consumer)
}

// ---------------------------------------------------------------------------
// Finding 6.3: frame parameters are validated before the cache is touched

@(test)
test_prepare_rejects_bad_clip :: proc(t: ^testing.T) {
	e: Env
	ok := env_init(t, &e, 5)
	defer env_destroy(t, &e)
	if !ok {
		return
	}
	r: Reader
	if !new_reader(t, &e, &r, 500) {
		return
	}
	defer reader_release(&r)
	bad := [?]gpu.Rect {
		{0, 0, -1, 1000}, // negative width
		{0, 0, 1000, -0.5}, // negative height
		{1.7e308, 0, 1.7e308, 10}, // the far x edge overflows
		{0, 1.7e308, 10, 1.7e308}, // the far y edge overflows
	}
	for clip, i in bad {
		p := std_params()
		p.clip = clip
		tk, err := reader_prepare(&r, nil, p, e.alloc)
		testing.expectf(t, err == .Bad_Input && tk == nil, "clip %d: got %v", i, err)
		testing.expect_value(t, e.reg.live_tickets, 0)
		testing.expect_value(t, e.reg.live_leases, 0)
		testing.expect_value(t, e.reg.tickets_prepared, 0)
	}
	// Nothing was requested by the rejected frames.
	testing.expect_value(t, len(reader_snapshot(&r).demand), 0)
	// A well-formed clip still prepares.
	tk, err := reader_prepare(&r, nil, std_params(), e.alloc)
	testing.expect_value(t, err, Error.None)
	if tk != nil {
		ticket_abort(tk)
	}
}

// ---------------------------------------------------------------------------
// Finding 7.1: selection parity

@(private = "file")
p0 :: proc(nx, ny: f32) -> [2]f32 {
	return {200 + 600 * nx, 800 * ny}
}

// Page 1 after go_to_page(1): 600 x 300 at (200, 0).
@(private = "file")
p1 :: proc(nx, ny: f32) -> [2]f32 {
	return {200 + 600 * nx, 300 * ny}
}

// Runs one lasso over the corner list (the first corner is the press) and returns the extracted
// text. The caller owns nothing: the event is destroyed here.
@(private = "file")
lasso_text :: proc(t: ^testing.T, r: ^Reader, corners: [][2]f32, repeat_last: bool, out: ^[dynamic]u8) -> bool {
	down := reader_mouse_down(r, corners[0])
	if !testing.expect(t, down.consumed, "lasso press") {
		return false
	}
	for c in corners[1:] {
		reader_mouse_move(r, c)
	}
	if repeat_last {
		reader_mouse_move(r, corners[len(corners) - 1])
		reader_mouse_move(r, corners[len(corners) - 1])
	}
	up := reader_mouse_up(r)
	defer event_destroy(&up.event)
	if !testing.expect_value(t, up.event.kind, Event_Kind.Selection_Extracted) {
		return false
	}
	clear(out)
	append(out, up.event.selection.text)
	return true
}

@(test)
test_lasso_windings_repeats_and_utf8 :: proc(t: ^testing.T) {
	e: Env
	ok := env_init(t, &e, 5)
	defer env_destroy(t, &e)
	if !ok {
		return
	}
	r: Reader
	if !new_reader(t, &e, &r, 1000) {
		return
	}
	defer reader_release(&r)
	reader_set_tool(&r, .Lasso)

	cw := [][2]f32{p0(0.05, 0.05), p0(0.95, 0.05), p0(0.95, 0.95), p0(0.05, 0.95)}
	ccw := [][2]f32{p0(0.05, 0.05), p0(0.05, 0.95), p0(0.95, 0.95), p0(0.95, 0.05)}
	a, b, c: [dynamic]u8
	defer delete(a)
	defer delete(b)
	defer delete(c)
	if !lasso_text(t, &r, cw, false, &a) || !lasso_text(t, &r, ccw, false, &b) || !lasso_text(t, &r, cw, true, &c) {
		return
	}
	testing.expect(t, strings.contains(string(a[:]), "Alpha"), string(a[:]))
	testing.expect_value(t, string(b[:]), string(a[:]))
	testing.expect_value(t, string(c[:]), string(a[:]))

	// UTF-8 text on page 1 is extracted intact in both windings.
	testing.expect(t, reader_go_to_page(&r, 1))
	cw1 := [][2]f32{p1(0.05, 0.05), p1(0.95, 0.05), p1(0.95, 0.95), p1(0.05, 0.95)}
	ccw1 := [][2]f32{p1(0.05, 0.05), p1(0.05, 0.95), p1(0.95, 0.95), p1(0.95, 0.05)}
	u, v: [dynamic]u8
	defer delete(u)
	defer delete(v)
	if !lasso_text(t, &r, cw1, false, &u) || !lasso_text(t, &r, ccw1, true, &v) {
		return
	}
	testing.expect(t, utf8.valid_string(string(u[:])), "the extracted text is valid UTF-8")
	testing.expect(t, strings.contains(string(u[:]), "Ünï"), string(u[:]))
	testing.expect_value(t, string(v[:]), string(u[:]))
	testing.expect_value(t, e.fx.text_acq, e.fx.text_rel)
	testing.expect_value(t, e.fx.reg_acq, e.fx.reg_rel)
}

// ---------------------------------------------------------------------------
// Finding 7.2: source resource errors

@(private = "file")
Err_Src :: struct {
	mode:     int, // 0 ok, 1 text layer fails, 2 image regions fail
	text_acq: int,
	text_rel: int,
}

@(private = "file")
err_id :: proc(state: rawptr) -> u64 {
	return 0xE44
}

@(private = "file")
err_count :: proc(state: rawptr) -> u32 {
	return 3
}

@(private = "file")
err_meta :: proc(state: rawptr, pg: u32) -> (page.Page_Meta, bool) {
	return page.Page_Meta{width = 600, height = 800, kind = page.source_kind_pdf()}, true
}

@(private = "file")
err_release_text :: proc(owner: rawptr) {
	(^Err_Src)(owner).text_rel += 1
}

@(private = "file")
err_text :: proc(state: rawptr, pg: u32, allocator: runtime.Allocator) -> (page.Text_Layer_Lease, bool, page.Resource_Error) {
	s := (^Err_Src)(state)
	if s.mode == 1 {
		return {}, false, .Out_Of_Memory
	}
	s.text_acq += 1
	return page.Text_Layer_Lease{layer = page.Text_Layer{}, owner = s, release = err_release_text}, true, .None
}

@(private = "file")
err_regions :: proc(state: rawptr, pg: u32, allocator: runtime.Allocator) -> (page.Image_Region_Lease, page.Resource_Error) {
	s := (^Err_Src)(state)
	if s.mode == 2 {
		return {}, .Out_Of_Memory
	}
	return {}, .None
}

@(private = "file")
err_table := page.Page_Source_Table {
	source_id     = err_id,
	page_count    = err_count,
	page_meta     = err_meta,
	text_layer    = err_text,
	image_regions = err_regions,
	render        = stub_render,
}

@(test)
test_source_resource_errors_emit_nothing :: proc(t: ^testing.T) {
	e: Env
	ok := env_init(t, &e, 3)
	defer env_destroy(t, &e)
	if !ok {
		return
	}
	es: Err_Src
	src := page.Page_Source {
		state = &es,
		table = &err_table,
	}
	r: Reader
	if err := reader_init(&r, &e.cache, &e.reg, src, e.rd_alloc); !testing.expect_value(t, err, Error.None) {
		return
	}
	defer reader_release(&r)
	reader_set_bounds(&r, true, Rect{0, 0, 1000, 1000})
	reader_set_tool(&r, .Text_Drag)
	for mode in 0 ..< 3 {
		es.mode = mode
		testing.expect(t, reader_mouse_down(&r, p0(0.125, 0.125)).consumed)
		reader_mouse_move(&r, p0(0.25, 0.25))
		up := reader_mouse_up(&r)
		testing.expect(t, up.consumed && up.invalidate, "up always consumes an active drag")
		testing.expect(t, !reader_snapshot(&r).drag_active, "up always ends the capture")
		if mode == 0 {
			testing.expect_value(t, up.err, Error.None)
			testing.expect_value(t, up.event.kind, Event_Kind.Selection_Extracted)
		} else {
			testing.expect_value(t, up.err, Error.Allocation)
			testing.expect_value(t, up.event.kind, Event_Kind.None)
		}
		event_destroy(&up.event)
		// Every acquired text layer lease is released on every path.
		testing.expect_value(t, es.text_acq, es.text_rel)
	}
	testing.expect(t, es.text_acq >= 2, "the region error path acquired and released the text layer first")
}
