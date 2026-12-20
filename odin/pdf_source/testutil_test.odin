#+build darwin
#+test
package pdf_source

import "base:runtime"
import "core:sync"
import "core:testing"
import page "../page"

// ---------------------------------------------------------------------------------------
// Allocator that counts, tracks live blocks and refuses the Nth request.

Counting :: struct {
	backing: runtime.Allocator,
	fail_at: int, // 1-based request number to refuse, 0 never
	count:   int,
	live:    int,
	largest: int, // biggest single request seen, refused or not
	requests: [8]int,
	mu:      sync.Mutex,
}

counting_make :: proc(c: ^Counting, fail_at: int) -> runtime.Allocator {
	c.backing = runtime.heap_allocator()
	c.fail_at = fail_at
	c.count = 0
	c.live = 0
	c.largest = 0
	return runtime.Allocator{procedure = counting_proc, data = c}
}

counting_proc :: proc(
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
	c := cast(^Counting)data
	sync.mutex_lock(&c.mu)
	defer sync.mutex_unlock(&c.mu)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		c.count += 1
		if c.count <= len(c.requests) {
			c.requests[c.count - 1] = size
		}
		c.largest = max(c.largest, size)
		if c.fail_at != 0 && c.count == c.fail_at {
			return nil, .Out_Of_Memory
		}
		out, err := c.backing.procedure(c.backing.data, mode, size, alignment, old_memory, old_size, loc)
		if err == nil && old_memory == nil {
			c.live += 1
		}
		return out, err
	case .Free:
		if old_memory != nil {
			c.live -= 1
		}
	}
	return c.backing.procedure(c.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

lock_cg :: proc(st: ^State) {
	sync.mutex_lock(&st.cg_mu)
}

unlock_cg :: proc(st: ^State) {
	sync.mutex_unlock(&st.cg_mu)
}

// ---------------------------------------------------------------------------------------
// Opening and sampling helpers

open_ok :: proc(t: ^testing.T, data: []u8, allocator := context.allocator) -> Source {
	s, err, res := open_bytes(data, allocator)
	testing.expect_value(t, err, Open_Error.None)
	testing.expect_value(t, res, page.Resource_Error.None)
	return s
}

NORM_FULL :: page.Norm_Rect{0, 0, 10000, 10000}

// Classification of a single-refusal sweep step: once the call reached the refused request
// ordinal it must report Out_Of_Memory (never a swallowed refusal, absence or Overflow);
// below that ordinal it must have succeeded.
expect_sweep_class :: proc(t: ^testing.T, res: page.Resource_Error, counting: Counting, fail_at: int, loc := #caller_location) {
	if counting.count >= fail_at {
		testing.expect_value(t, res, page.Resource_Error.Out_Of_Memory, loc)
	} else {
		testing.expect_value(t, res, page.Resource_Error.None, loc)
	}
}

pixel :: proc(bm: page.Rgba_Bitmap, x, y: int) -> [4]u8 {
	i := (y * int(bm.width) + x) * 4
	return {bm.pixels[i], bm.pixels[i + 1], bm.pixels[i + 2], bm.pixels[i + 3]}
}

is_red :: proc(p: [4]u8) -> bool {
	return p[0] > 200 && p[1] < 60 && p[2] < 60 && p[3] == 255
}

is_blue :: proc(p: [4]u8) -> bool {
	return p[2] > 200 && p[0] < 60 && p[1] < 60 && p[3] == 255
}

is_green :: proc(p: [4]u8) -> bool {
	return p[1] > 100 && p[0] < 60 && p[2] < 60 && p[3] == 255
}

is_white :: proc(p: [4]u8) -> bool {
	return p[0] > 250 && p[1] > 250 && p[2] > 250 && p[3] == 255
}

// Render with a default context allocator; the caller destroys the bitmap.
render_view :: proc(t: ^testing.T, s: Source, index, w, h: u32) -> page.Rgba_Bitmap {
	view := page_source(s)
	bm, rerr, res := page.page_source_render(view, index, w, h, nil)
	testing.expect_value(t, res, page.Resource_Error.None)
	testing.expect_value(t, rerr.kind, page.Render_Error_Kind.None)
	return bm
}

// Bounding box of dark pixels in normalized units, as in the Rust regression test.
ink_bounds :: proc(t: ^testing.T, s: Source) -> (box: page.Norm_Rect, ok: bool) {
	meta, present := page.page_source_page_meta(page_source(s), 0)
	testing.expect(t, present)
	w, h := u32(meta.width) * 4, u32(meta.height) * 4
	bm := render_view(t, s, 0, w, h)
	defer page.bitmap_destroy(&bm)
	x0, y0, x1, y1 := w, h, u32(0), u32(0)
	for y in 0 ..< h {
		for x in 0 ..< w {
			if pixel(bm, int(x), int(y))[0] < 128 {
				x0, y0 = min(x0, x), min(y0, y)
				x1, y1 = max(x1, x + 1), max(y1, y + 1)
			}
		}
	}
	if !(x0 < x1 && y0 < y1) {
		return {}, false
	}
	unit :: proc(v, extent: u32) -> u16 {
		return u16(u64(v) * 10_000 / u64(extent))
	}
	return page.Norm_Rect{unit(x0, w), unit(y0, h), unit(x1, w), unit(y1, h)}, true
}
