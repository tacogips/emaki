#+test
#+build darwin
package pdf_reader

// Shared fixtures for the tests (compiled only by `odin test`): a deterministic real
// Page_Source with synchronized render gates, a tracking allocator, a thread-safe failure
// injector and the Env that wires cache, registry, source and readers together.

import "base:intrinsics"
import "base:runtime"
import "core:mem"
import "core:testing"
import "core:time"
import page "../page"
import pc "../pdf_cache"
import gm "../../vendor/gekko/gpu"

// ---------------------------------------------------------------------------
// Allocation tracking and failure injection

begin_track :: proc(tr: ^mem.Tracking_Allocator) -> mem.Allocator {
	mem.tracking_allocator_init(tr, context.allocator)
	return mem.tracking_allocator(tr)
}

// Declare `defer end_track` FIRST so owners destroyed by later defers are released before the
// leak check runs.
end_track :: proc(t: ^testing.T, tr: ^mem.Tracking_Allocator) {
	testing.expectf(t, len(tr.allocation_map) == 0, "%d leaked allocations", len(tr.allocation_map))
	testing.expectf(t, len(tr.bad_free_array) == 0, "%d bad frees", len(tr.bad_free_array))
	mem.tracking_allocator_destroy(tr)
}

// Thread-safe failure injector: fails the fail_at-th (1-based) allocating call after `arm`, or
// every allocating call while `deny` is set. Frees always pass through.
Fail_Alloc :: struct {
	backing: mem.Allocator,
	calls:   int,
	fail_at: int, // 0 = never
	deny:    bool,
	failed:  bool,
}

fail_alloc_proc :: proc(
	data: rawptr,
	mode: mem.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	mem.Allocator_Error,
) {
	f := (^Fail_Alloc)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		n := intrinsics.atomic_add(&f.calls, 1) + 1
		if intrinsics.atomic_load(&f.deny) || n == f.fail_at {
			intrinsics.atomic_store(&f.failed, true)
			return nil, .Out_Of_Memory
		}
	}
	return f.backing.procedure(f.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

fail_alloc_make :: proc(f: ^Fail_Alloc, backing: mem.Allocator) -> mem.Allocator {
	f^ = Fail_Alloc {
		backing = backing,
	}
	return mem.Allocator{procedure = fail_alloc_proc, data = f}
}

arm :: proc(f: ^Fail_Alloc, n: int) {
	intrinsics.atomic_store(&f.calls, 0)
	f.fail_at = n
	intrinsics.atomic_store(&f.failed, false)
}

disarm :: proc(f: ^Fail_Alloc) {
	f.fail_at = 0
	intrinsics.atomic_store(&f.deny, false)
}

did_fail :: proc(f: ^Fail_Alloc) -> bool {
	return intrinsics.atomic_load(&f.failed)
}

// ---------------------------------------------------------------------------
// Deterministic Page_Source

FIXTURE_MAX_PAGES :: 8
FIXTURE_ID :: u64(0x5EED)

Render_Rec :: struct {
	pageno: u32,
	width:  u32,
	height: u32,
}

// Pages (aspect, text, regions):
//   0: 600 x 800 portrait, text          1: 800 x 400 landscape, UTF-8 text
//   2: 600 x 600 square, text + image region
//   3: no metadata (fallback height), no text layer
//   4: width 0 (fallback height), text   5..7: 300 x 600, text
Fixture :: struct {
	count:     u32,
	gate:      [FIXTURE_MAX_PAGES]bool, // atomic: a closed page blocks its render
	gate_wide: u32, // atomic: when nonzero, every render wider than this blocks (thumbnail alone)
	fail:      [FIXTURE_MAX_PAGES]bool, // atomic: the render reports an error
	renders:   int, // atomic: render calls started
	finished:  int, // atomic: render calls returned
	cancelled: int, // atomic: renders that observed cancellation
	log:       [32]Render_Rec,
	log_n:     int, // atomic
	text_acq:  int,
	text_rel:  int,
	reg_acq:   int,
	reg_rel:   int,
	blocks:    [FIXTURE_MAX_PAGES][1]page.Text_Block,
	words:     [FIXTURE_MAX_PAGES][4]page.Word_Box,
	regions:   [1]page.Image_Region,
}

FIXTURE_TEXTS := [FIXTURE_MAX_PAGES]string {
	"Alpha beta. Gamma delta.",
	"Ünï cödé. Ωmega ßeta.",
	"One two. Three four.",
	"",
	"Four words here now.",
	"Page five text. More.",
	"Page six text. More.",
	"Page seven text. More.",
}

fixture_init :: proc(f: ^Fixture, count: u32) {
	f^ = {}
	f.count = count
	f.regions[0] = page.Image_Region {
		id   = 7,
		rect = page.Norm_Rect{6000, 6000, 9000, 9000},
	}
	for pg in 0 ..< FIXTURE_MAX_PAGES {
		txt := FIXTURE_TEXTS[pg]
		n := 0
		start := -1
		for i in 0 ..= len(txt) {
			is_space := i == len(txt) || txt[i] == ' '
			if !is_space && start < 0 {
				start = i
			}
			if is_space && start >= 0 {
				if n < 4 {
					x0 := u16(1000 + (n % 2) * 2500)
					y0 := u16(1000 + (n / 2) * 2000)
					f.words[pg][n] = page.Word_Box {
						start = uint(start),
						end   = uint(i),
						rect  = page.Norm_Rect{x0, y0, x0 + 2000, y0 + 500},
					}
					n += 1
				}
				start = -1
			}
		}
		f.blocks[pg][0] = page.Text_Block {
			id    = u32(pg + 1),
			text  = txt,
			words = f.words[pg][:n],
		}
	}
}

fixture_id :: proc(state: rawptr) -> u64 {
	return FIXTURE_ID
}

fixture_count :: proc(state: rawptr) -> u32 {
	return (^Fixture)(state).count
}

fixture_meta :: proc(state: rawptr, pg: u32) -> (page.Page_Meta, bool) {
	f := (^Fixture)(state)
	if pg >= f.count {
		return {}, false
	}
	switch pg {
	case 0:
		return page.Page_Meta{width = 600, height = 800, kind = page.source_kind_pdf()}, true
	case 1:
		return page.Page_Meta{width = 800, height = 400, kind = page.source_kind_pdf()}, true
	case 2:
		return page.Page_Meta{width = 600, height = 600, kind = page.source_kind_pdf()}, true
	case 3:
		return {}, false
	case 4:
		return page.Page_Meta{width = 0, height = 500, kind = page.source_kind_pdf()}, true
	}
	return page.Page_Meta{width = 300, height = 600, kind = page.source_kind_pdf()}, true
}

fixture_release_text :: proc(owner: rawptr) {
	intrinsics.atomic_add(&(^Fixture)(owner).text_rel, 1)
}

fixture_release_regions :: proc(owner: rawptr) {
	intrinsics.atomic_add(&(^Fixture)(owner).reg_rel, 1)
}

fixture_text :: proc(state: rawptr, pg: u32, allocator: runtime.Allocator) -> (page.Text_Layer_Lease, bool, page.Resource_Error) {
	f := (^Fixture)(state)
	if pg >= f.count || pg == 3 || pg >= FIXTURE_MAX_PAGES {
		return {}, false, .None
	}
	intrinsics.atomic_add(&f.text_acq, 1)
	return page.Text_Layer_Lease{layer = page.Text_Layer{blocks = f.blocks[pg][:]}, owner = f, release = fixture_release_text}, true, .None
}

fixture_regions :: proc(state: rawptr, pg: u32, allocator: runtime.Allocator) -> (page.Image_Region_Lease, page.Resource_Error) {
	f := (^Fixture)(state)
	intrinsics.atomic_add(&f.reg_acq, 1)
	lease := page.Image_Region_Lease {
		owner   = f,
		release = fixture_release_regions,
	}
	if pg == 2 {
		lease.regions = f.regions[:]
	}
	return lease, .None
}

// Four colored quadrants (the palette rotates with the page), a 5 x 5 center marker whose
// red channel depends on the requested width.
fixture_pixel :: proc(pg, width, height: u32, x, y: int) -> [4]u8 {
	palette := [4][4]u8{{230, 30, 30, 255}, {30, 230, 30, 255}, {30, 30, 230, 255}, {230, 230, 30, 255}}
	qx := x * 2 / int(width)
	qy := y * 2 / int(height)
	cx, cy := int(width) / 2, int(height) / 2
	if abs(x - cx) <= 2 && abs(y - cy) <= 2 && width >= 9 && height >= 9 {
		return {u8(30 + width % 200), 128, 128, 255}
	}
	return palette[(qy * 2 + qx + int(pg)) % 4]
}

fixture_wide_blocked :: proc(f: ^Fixture, width_px: u32) -> bool {
	limit := intrinsics.atomic_load(&f.gate_wide)
	return limit > 0 && width_px > limit
}

fixture_render :: proc(state: rawptr, pg, width_px, height_px: u32, cancel: ^page.Cancel_Token, allocator: runtime.Allocator) -> (page.Rgba_Bitmap, page.Render_Error, page.Resource_Error) {
	f := (^Fixture)(state)
	intrinsics.atomic_add(&f.renders, 1)
	defer intrinsics.atomic_add(&f.finished, 1)
	n := intrinsics.atomic_add(&f.log_n, 1)
	if n < len(f.log) {
		f.log[n] = Render_Rec {
			pageno = pg,
			width  = width_px,
			height = height_px,
		}
	}
	if pg < FIXTURE_MAX_PAGES {
		for intrinsics.atomic_load(&f.gate[pg]) || fixture_wide_blocked(f, width_px) {
			if cancel != nil && page.cancel_token_is_cancelled(cancel^) {
				intrinsics.atomic_add(&f.cancelled, 1)
				return {}, page.Render_Error{kind = .Cancelled}, .None
			}
			time.sleep(200 * time.Microsecond)
		}
		if intrinsics.atomic_load(&f.fail[pg]) {
			return {}, page.Render_Error{kind = .Page_Out_Of_Range}, .None
		}
	}
	bm, res := page.bitmap_init(width_px, height_px, allocator)
	if res != .None {
		return {}, {}, res
	}
	// Apart from the center marker, all rows of a vertical half are identical, so build
	// the first row of each half and copy it. fixture_pixel stays the independent oracle.
	colors := QUADRANT_COLORS
	w, h := int(width_px), int(height_px)
	stride := w * 4
	mid_x, mid_y := (w + 1) / 2, (h + 1) / 2
	for y in 0 ..< h {
		if cancel != nil && page.cancel_token_is_cancelled(cancel^) {
			page.bitmap_destroy(&bm)
			intrinsics.atomic_add(&f.cancelled, 1)
			return {}, page.Render_Error{kind = .Cancelled}, .None
		}
		row := bm.pixels[y * stride:][:stride]
		qy, first := 0, 0
		if y >= mid_y {
			qy, first = 1, mid_y
		}
		if y != first {
			copy(row, bm.pixels[first * stride:][:stride])
			continue
		}
		for x in 0 ..< w {
			qx := 0 if x < mid_x else 1
			copy(row[x * 4:][:4], colors[(qy * 2 + qx + int(pg)) % 4][:])
		}
	}
	// Stamped after the row copies, so the marker is never repeated into other rows.
	if w >= 9 && h >= 9 {
		marker := [4]u8{u8(30 + width_px % 200), 128, 128, 255}
		for y in h / 2 - 2 ..= h / 2 + 2 {
			for x in w / 2 - 2 ..= w / 2 + 2 {
				copy(bm.pixels[y * stride + x * 4:][:4], marker[:])
			}
		}
	}
	return bm, {}, .None
}

fixture_table := page.Page_Source_Table {
	source_id     = fixture_id,
	page_count    = fixture_count,
	page_meta     = fixture_meta,
	text_layer    = fixture_text,
	image_regions = fixture_regions,
	render        = fixture_render,
}

fixture_source :: proc(f: ^Fixture) -> page.Page_Source {
	return page.Page_Source{state = f, table = &fixture_table}
}

fixture_open_gates :: proc(f: ^Fixture) {
	intrinsics.atomic_store(&f.gate_wide, 0)
	for i in 0 ..< FIXTURE_MAX_PAGES {
		intrinsics.atomic_store(&f.gate[i], false)
	}
}

fixture_close_gates :: proc(f: ^Fixture, pages: ..u32) {
	for p in pages {
		intrinsics.atomic_store(&f.gate[p], true)
	}
}

fixture_logged :: proc(f: ^Fixture, pg: u32, width: u32) -> bool {
	n := min(intrinsics.atomic_load(&f.log_n), len(f.log))
	for i in 0 ..< n {
		if f.log[i].pageno == pg && f.log[i].width == width {
			return true
		}
	}
	return false
}

// ---------------------------------------------------------------------------
// Environment

// Three failure injectors sit on one tracking allocator: one for the cache (also used by its
// worker thread), one for the registry and one for the readers and their tickets.
Env :: struct {
	tr:       mem.Tracking_Allocator,
	alloc:    mem.Allocator, // tracking, unconditional
	cache_fa: Fail_Alloc,
	reg_fa:   Fail_Alloc,
	rd_fa:    Fail_Alloc,
	rd_alloc: mem.Allocator, // the reader allocator (injectable)
	cache:    pc.Page_Bitmap_Cache,
	reg:      Registry,
	fx:       Fixture,
	drops:    int,
	cache_ok: bool,
	reg_ok:   bool,
}

env_sink :: proc(state: rawptr, ev: pc.Drop) {
	(^Env)(state).drops += 1
}

// A headless cache (device nil) unless `device` is given. The big limits keep eviction out
// of the way unless a test passes its own config.
env_init :: proc(t: ^testing.T, e: ^Env, count: u32, device: ^gm.Device = nil, config := pc.Cache_Config{max_entries = 256, max_bytes = 512 * 1024 * 1024}) -> bool {
	e^ = {}
	e.alloc = begin_track(&e.tr)
	fixture_init(&e.fx, count)
	e.rd_alloc = fail_alloc_make(&e.rd_fa, e.alloc)
	if res := pc.cache_init(&e.cache, config, device, fail_alloc_make(&e.cache_fa, e.alloc)); !testing.expectf(t, res == .None, "cache_init: %v", res) {
		return false
	}
	e.cache_ok = true
	if err := registry_init(&e.reg, &e.cache, Drop_Sink{state = e, drop = env_sink}, fail_alloc_make(&e.reg_fa, e.alloc)); !testing.expectf(t, err == .None, "registry_init: %v", err) {
		return false
	}
	e.reg_ok = true
	return true
}

// Opens every gate (so a cancelled or still-gated render can finish), shuts the cache down,
// frees the registry and checks the allocator.
env_destroy :: proc(t: ^testing.T, e: ^Env) {
	// Shutdown first: a render parked on a closed gate observes the cancellation and returns,
	// so no oversized bitmap is produced for work that nobody wants any more.
	if e.cache_ok {
		pc.cache_shutdown(&e.cache)
	}
	fixture_open_gates(&e.fx)
	if e.reg_ok {
		subs, inflight, live := registry_pending(&e.reg)
		testing.expectf(t, subs == 0, "%d live subscriptions at teardown", subs)
		testing.expectf(t, inflight == 0, "%d submitted tickets at teardown", inflight)
		testing.expectf(t, live == 0, "%d live tickets at teardown", live)
		testing.expectf(t, e.reg.live_leases == 0, "%d live leases at teardown", e.reg.live_leases)
		registry_destroy(&e.reg)
	}
	testing.expectf(t, intrinsics.atomic_load(&e.fx.text_acq) == intrinsics.atomic_load(&e.fx.text_rel), "text leases acquired %d released %d", e.fx.text_acq, e.fx.text_rel)
	testing.expectf(t, intrinsics.atomic_load(&e.fx.reg_acq) == intrinsics.atomic_load(&e.fx.reg_rel), "region leases acquired %d released %d", e.fx.reg_acq, e.fx.reg_rel)
	end_track(t, &e.tr)
}

// Poll with a bounded deadline until the cache has no job left (every result applied).
settle :: proc(t: ^testing.T, e: ^Env) -> bool {
	deadline := time.tick_now()
	for {
		_, res := registry_poll(&e.reg)
		if res != .None {
			testing.expectf(t, false, "registry_poll: %v", res)
			return false
		}
		if pc.job_count(pc.cache_core(&e.cache)) == 0 {
			return true
		}
		if time.duration_seconds(time.tick_since(deadline)) > 10 {
			testing.expect(t, false, "settle: timed out waiting for the render worker")
			return false
		}
		time.sleep(500 * time.Microsecond)
	}
}

// Standard rectangle and target for headless frames: logical 1000 x 1000 at scale 1.
std_params :: proc(scale: f64 = 1) -> Frame_Params {
	return Frame_Params {
		logical = {1000, 1000},
		pixels = {int(1000 * scale), int(1000 * scale)},
		clip = {0, 0, 1000, 1000},
	}
}

// Reader with the fixture source, bounds (0, 0, 1000, vh).
new_reader :: proc(t: ^testing.T, e: ^Env, r: ^Reader, vh: f32, allocator: runtime.Allocator = {}) -> bool {
	alloc := allocator
	if alloc.procedure == nil {
		alloc = e.rd_alloc
	}
	if err := reader_init(r, &e.cache, &e.reg, fixture_source(&e.fx), alloc); !testing.expectf(t, err == .None, "reader_init: %v", err) {
		return false
	}
	return testing.expectf(t, reader_set_bounds(r, true, Rect{0, 0, 1000, vh}) == .None, "set_bounds")
}
