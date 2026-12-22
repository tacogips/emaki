#+build darwin
#+test
package document_pdf

// Shared rig of the native panel tests: private PDF files on disk behind a restricted
// provider that opens them through pdf_source.open_bytes, a real offscreen Gekko device,
// the production Panel and a frame driver that reads the composited host target back.
// A missing device fails the test, it never skips.

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"
import NS "core:sys/darwin/Foundation"

import dn "../document_host/native"
import eh "../element_host"
import page "../page"
import pc "../pdf_cache"
import rd "../pdf_reader"
import ps "../pdf_source"
import gpu "../../vendor/gekko/gpu"
import gt "../../vendor/gekko/gputest"
import paths "../../vendor/gekko/paths"
import text "../../vendor/gekko/text"
import rf "../../tests/render_frame"

CLEAR_RGBA :: [4]f32{0.97, 0.97, 0.96, 1}
CLEAR_PX :: [3]int{247, 247, 245}
PLACEHOLDER_PX :: [3]int{255, 0, 255}
RED_PX :: [3]int{255, 0, 0}
GREEN_PX :: [3]int{0, 255, 0}
BLUE_PX :: [3]int{0, 0, 255}
YELLOW_PX :: [3]int{255, 255, 0}

Image :: struct {
	w, h: int,
	px:   []u8, // RGBA
}

// ---------------------------------------------------------------------------
// Real PDF files

Pdf_Page :: struct {
	rgb:   [3]int, // full page fill in 0..255
	label: string, // black text near the top
}

// pdf_build writes a valid multipage PDF. Offsets, lengths and the xref table are computed.
pdf_build :: proc(pages: []Pdf_Page, allocator := context.allocator) -> []u8 {
	b := strings.builder_make(allocator)
	defer strings.builder_destroy(&b)
	offsets := make([dynamic]int, 0, 4 + 2 * len(pages), allocator)
	defer delete(offsets)
	kids := strings.builder_make(allocator)
	defer strings.builder_destroy(&kids)
	font_obj := 3 + 2 * len(pages)
	strings.write_string(&b, "%PDF-1.4\n")
	append(&offsets, strings.builder_len(b))
	strings.write_string(&b, "1 0 obj\n<< /Type /Catalog /Pages 2 0 R >>\nendobj\n")
	for i in 0 ..< len(pages) {
		fmt.sbprintf(&kids, "%d 0 R ", 3 + 2 * i)
	}
	append(&offsets, strings.builder_len(b))
	fmt.sbprintf(&b, "2 0 obj\n<< /Type /Pages /Kids [%s] /Count %d >>\nendobj\n", strings.to_string(kids), len(pages))
	for p, i in pages {
		append(&offsets, strings.builder_len(b))
		fmt.sbprintf(&b, "%d 0 obj\n<< /Type /Page /Parent 2 0 R /MediaBox [0 0 200 300] /Resources << /Font << /F1 %d 0 R >> >> /Contents %d 0 R >>\nendobj\n", 3 + 2 * i, font_obj, 4 + 2 * i)
		content := fmt.aprintf("%.3f %.3f %.3f rg 0 0 200 300 re f 0 0 0 rg BT /F1 28 Tf 20 250 Td (%s) Tj ET", f64(p.rgb[0]) / 255, f64(p.rgb[1]) / 255, f64(p.rgb[2]) / 255, p.label, allocator = allocator)
		defer delete(content, allocator)
		append(&offsets, strings.builder_len(b))
		fmt.sbprintf(&b, "%d 0 obj\n<< /Length %d >>\nstream\n%s\nendstream\nendobj\n", 4 + 2 * i, len(content), content)
	}
	append(&offsets, strings.builder_len(b))
	fmt.sbprintf(&b, "%d 0 obj\n<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>\nendobj\n", font_obj)
	xref := strings.builder_len(b)
	fmt.sbprintf(&b, "xref\n0 %d\n0000000000 65535 f \n", len(offsets) + 1)
	for off in offsets {
		fmt.sbprintf(&b, "%010d 00000 n \n", off)
	}
	fmt.sbprintf(&b, "trailer\n<< /Size %d /Root 1 0 R >>\nstartxref\n%d\n%%%%EOF\n", len(offsets) + 1, xref)
	s := strings.to_string(b)
	out := make([]u8, len(s), allocator)
	copy(out, s)
	return out
}

// ---------------------------------------------------------------------------
// Restricted provider: relative names under the private directory only

Lease_State :: struct {
	allocator: runtime.Allocator,
	source:    ps.Source,
}

Rig :: struct {
	stage:      int,
	tr:         mem.Tracking_Allocator,
	alloc:      runtime.Allocator,
	fixture:    gt.Fixture,
	pp:         paths.Painter,
	tp_reader:  text.Painter,
	tp_surface: text.Painter,
	gpu:        rd.Gpu,
	cache:      pc.Page_Bitmap_Cache,
	reg:        rd.Registry,
	dir:        string,
	names:      [dynamic]string,
	acquired:   int,
	dropped:    int,
	panel:      Panel,
}

rig_acquire :: proc(user: rawptr, src: string, allocator: runtime.Allocator) -> (eh.Lease, eh.Error) {
	r := (^Rig)(user)
	if len(src) == 0 || src[0] == '/' || strings.contains(src, "..") || strings.contains_rune(src, 0) || strings.contains_rune(src, '/') {
		return {}, .Invalid_Source
	}
	path := fmt.tprintf("%s/%s", r.dir, src)
	bytes, err := os.read_entire_file_from_path(path, context.temp_allocator)
	if err != nil {
		return {}, .Unavailable
	}
	source, oerr, res := ps.open_bytes(bytes, allocator)
	if oerr != .None || res != .None {
		return {}, .Invalid_Source
	}
	state, merr := new(Lease_State, allocator)
	if merr != nil {
		ps.close(&source)
		return {}, .Out_Of_Memory
	}
	state.allocator, state.source = allocator, source
	r.acquired += 1
	return eh.Lease{handle = state, source = ps.page_source(state.source)}, .None
}

rig_drop :: proc(user: rawptr, handle: rawptr) {
	r := (^Rig)(user)
	r.dropped += 1
	state := (^Lease_State)(handle)
	ps.close(&state.source)
	free(state, state.allocator)
}

rig_sink :: proc(state: rawptr, ev: pc.Drop) {}

// rig_write stores a file in the private directory and remembers it for removal.
rig_write :: proc(r: ^Rig, name: string, data: []u8) -> bool {
	path := fmt.tprintf("%s/%s", r.dir, name)
	known := false
	for n in r.names {
		known ||= n == name
	}
	if !known {
		append(&r.names, strings.clone(name))
	}
	return os.write_entire_file(path, data) == nil
}

rig_init :: proc(t: ^testing.T, r: ^Rig, l: Layout) -> bool {
	r^ = {}
	mem.tracking_allocator_init(&r.tr, context.allocator)
	r.alloc = mem.tracking_allocator(&r.tr)
	r.stage = 1
	base := strings.trim_right(os.get_env("TMPDIR", context.temp_allocator), "/")
	if len(base) == 0 {
		base = "/tmp"
	}
	r.dir = fmt.aprintf("%s/document-pdf-%d-%d", base, os.get_pid(), time.tick_now()._nsec)
	if err := os.make_directory(r.dir); !testing.expectf(t, err == nil, "make_directory %v", err) {
		return false
	}
	r.stage = 2
	if !testing.expect_value(t, gt.init(&r.fixture), gt.Status.Ok) {
		return false
	}
	r.stage = 3
	renderer := gt.renderer(&r.fixture)
	if e := paths.painter_init(&r.pp, renderer); !testing.expectf(t, e == .None, "paths.painter_init %v", e) {
		return false
	}
	r.stage = 4
	if e := text.painter_init(&r.tp_reader, renderer); !testing.expectf(t, e == .None, "text.painter_init %v", e) {
		return false
	}
	r.stage = 5
	if e := text.painter_init(&r.tp_surface, renderer); !testing.expectf(t, e == .None, "text.painter_init %v", e) {
		return false
	}
	r.stage = 6
	if e := rd.gpu_init(&r.gpu, renderer, &r.pp, &r.tp_reader); !testing.expectf(t, e == .None, "gpu_init %v", e) {
		return false
	}
	r.stage = 7
	device := gpu.borrow_device(renderer)
	if res := pc.cache_init(&r.cache, pc.Cache_Config{max_entries = 64, max_bytes = 64 * 1024 * 1024}, device, r.alloc); !testing.expectf(t, res == .None, "cache_init %v", res) {
		return false
	}
	r.stage = 8
	if err := rd.registry_init(&r.reg, &r.cache, rd.Drop_Sink{state = r, drop = rig_sink}, r.alloc); !testing.expectf(t, err == .None, "registry_init %v", err) {
		return false
	}
	r.stage = 9
	cfg := Config {
		renderer     = renderer,
		text_painter = &r.tp_surface,
		gpu          = &r.gpu,
		provider     = eh.Provider{user = r, acquire = rig_acquire, drop = rig_drop},
		cache        = &r.cache,
		registry     = &r.reg,
		allocator    = r.alloc,
	}
	if err := open(&r.panel, cfg); !testing.expect_value(t, err, Error.None) {
		return false
	}
	r.stage = 10
	return testing.expect_value(t, configure(&r.panel, l), Error.None)
}

rig_wait_idle :: proc(t: ^testing.T, r: ^Rig) -> bool {
	start := time.tick_now()
	for {
		left, err := poll(&r.panel)
		if !testing.expect_value(t, err, Error.None) {
			return false
		}
		if left == 0 {
			return true
		}
		if time.duration_seconds(time.tick_since(start)) > 10 {
			testing.expectf(t, false, "%d leases still pending after 10 s", left)
			return false
		}
		time.sleep(500 * time.Microsecond)
	}
}

rig_destroy :: proc(t: ^testing.T, r: ^Rig) {
	if r.stage >= 10 && r.panel.self != nil {
		rig_wait_idle(t, r)
		testing.expect_value(t, close(&r.panel), Error.None)
	}
	if r.stage >= 9 {
		rd.registry_destroy(&r.reg)
	}
	if r.stage >= 8 {
		pc.cache_shutdown(&r.cache)
	}
	if r.stage >= 7 {
		rd.gpu_destroy(&r.gpu)
	}
	if r.stage >= 6 {
		text.painter_destroy(&r.tp_surface)
	}
	if r.stage >= 5 {
		text.painter_destroy(&r.tp_reader)
	}
	if r.stage >= 4 {
		paths.painter_destroy(&r.pp)
	}
	if r.stage >= 3 {
		testing.expect_value(t, gt.destroy(&r.fixture), gt.Status.Ok)
	}
	for n in r.names {
		_ = os.remove(fmt.tprintf("%s/%s", r.dir, n))
		delete(n)
	}
	delete(r.names)
	if r.stage >= 2 {
		_ = os.remove(r.dir)
	}
	delete(r.dir)
	if r.stage >= 10 {
		testing.expect_value(t, r.acquired, r.dropped)
		testing.expectf(t, len(r.tr.allocation_map) == 0, "%d leaked allocations", len(r.tr.allocation_map))
		testing.expectf(t, len(r.tr.bad_free_array) == 0, "%d bad frees", len(r.tr.bad_free_array))
	}
	mem.tracking_allocator_destroy(&r.tr)
}

// ---------------------------------------------------------------------------
// Frame driver

Run :: struct {
	tr:     ^rf.Frame,
	tok:    Draw_Token,
	pixels: [2]int,
	pool:   ^NS.AutoreleasePool,
}

// run_begin opens a private target and draws the panel into it. On a draw error it
// discards command and token and reports the error.
run_begin :: proc(t: ^testing.T, r: ^Rig, logical: [2]int, scale: int) -> (run: Run, err: Error) {
	run.pool = NS.AutoreleasePool.alloc()->init()
	run.pixels = {logical.x * scale, logical.y * scale}
	run.tr = new(rf.Frame, context.temp_allocator)
	if !testing.expect_value(t, rf.begin(run.tr, &r.fixture, run.pixels), gt.Status.Ok) {
		run.pool->drain()
		return {}, .Invalid
	}
	dst := dn.Target{gt.renderer(&r.fixture), run.tr.cmd, run.tr.pass, run.pixels, {f64(logical.x), f64(logical.y)}}
	clear := gpu.Clear_Color{f64(CLEAR_RGBA[0]), f64(CLEAR_RGBA[1]), f64(CLEAR_RGBA[2]), f64(CLEAR_RGBA[3])}
	run.tok, err = draw(&r.panel, dst, clear)
	if err != .None {
		rf.release(run.tr) // discards the uncommitted command first
		if run.tok != (Draw_Token{}) {
			testing.expect_value(t, discard(&r.panel, run.tok), Error.None)
		}
		run.pool->drain()
		return {}, err
	}
	return run, .None
}

// run_abandon drops a drawn frame that is never committed.
run_abandon :: proc(t: ^testing.T, r: ^Rig, run: Run) {
	rf.release(run.tr)
	testing.expect_value(t, discard(&r.panel, run.tok), Error.None)
	run.pool->drain()
}

// run_finish submits, commits, waits, settles and reads the target back.
run_finish :: proc(t: ^testing.T, r: ^Rig, run: Run, hook: proc(user: rawptr) = nil, user: rawptr = nil) -> (img: Image, displayed: bool, ok: bool) {
	defer run.pool->drain()
	if serr := submit(&r.panel, run.tok, run.tr.cmd); serr != .None {
		rf.release(run.tr)
		testing.expect_value(t, discard(&r.panel, run.tok), Error.None)
		return {}, false, false
	}
	if !testing.expect_value(t, gt.stage_bgra(&run.tr.work, run.tr.size), gt.Status.Ok) ||
	   !testing.expect_value(t, gt.commit(&run.tr.work), gt.Status.Ok) {
		rf.release(run.tr)
		testing.expect_value(t, discard(&r.panel, run.tok), Error.None)
		return
	}
	run.tr.submitted = true
	testing.expect_value(t, committed(&r.panel, run.tok), Error.None)
	if hook != nil {
		hook(user)
	}
	waited := testing.expect_value(t, gt.wait(&run.tr.work), gt.Status.Ok)
	display, serr := settle(&r.panel, run.tok, .Completed if waited else .Failed)
	testing.expect_value(t, serr, Error.None)
	bytes, tst := gt.take_bgra(&run.tr.work, context.temp_allocator)
	if waited && testing.expect_value(t, tst, gt.Status.Ok) && testing.expect_value(t, len(bytes), run.pixels.x * run.pixels.y * 4) {
		for i := 0; i < len(bytes); i += 4 {
			bytes[i], bytes[i + 2] = bytes[i + 2], bytes[i]
		}
		img = Image{w = run.pixels.x, h = run.pixels.y, px = bytes}
		ok = true
	}
	rf.release(run.tr)
	return img, display, ok
}

// shoot draws, finishes and reads one frame.
shoot :: proc(t: ^testing.T, r: ^Rig, logical: [2]int, scale: int) -> (img: Image, displayed: bool, ok: bool) {
	run, err := run_begin(t, r, logical, scale)
	if !testing.expect_value(t, err, Error.None) {
		return
	}
	img, displayed, ok = run_finish(t, r, run)
	rig_wait_idle(t, r)
	return
}

// ---------------------------------------------------------------------------
// Pixel oracle

px_at :: proc(img: Image, x, y: int) -> [3]int {
	o := 4 * (y * img.w + x)
	return {int(img.px[o]), int(img.px[o + 1]), int(img.px[o + 2])}
}

px_near :: proc(a, b: [3]int, tol := 4) -> bool {
	for i in 0 ..< 3 {
		if abs(a[i] - b[i]) > tol {
			return false
		}
	}
	return true
}

// count_color counts pixels near a color in the half open box of device pixels.
count_color :: proc(img: Image, rgb: [3]int, x0, y0, x1, y1: int) -> (n: int) {
	for y in max(y0, 0) ..< min(y1, img.h) {
		for x in max(x0, 0) ..< min(x1, img.w) {
			if px_near(px_at(img, x, y), rgb) {
				n += 1
			}
		}
	}
	return
}

// ink counts pixels that differ from the clear color.
ink_count :: proc(img: Image, x0, y0, x1, y1: int) -> (n: int) {
	for y in max(y0, 0) ..< min(y1, img.h) {
		for x in max(x0, 0) ..< min(x1, img.w) {
			if !px_near(px_at(img, x, y), CLEAR_PX, 2) {
				n += 1
			}
		}
	}
	return
}

// center of the first displayed PDF slot in device pixels.
shown_center :: proc(r: ^Rig, scale: int) -> (cx, cy: int, ok: bool) {
	for e in r.panel.entries {
		if e.shown.ready {
			v := e.shown.visible
			return int((v.x0 + v.x1) / 2) * scale, int((v.y0 + v.y1) / 2) * scale, true
		}
	}
	return 0, 0, false
}

PAGE_MD :: "intro line\n\n![[a.pdf#page=1]]\n\noutro line\n"
WIDE :: [2]int{240, 640}

three_pages :: proc(rgb: [3][3]int, labels: [3]string, allocator := context.allocator) -> []u8 {
	pages := [3]Pdf_Page{{rgb[0], labels[0]}, {rgb[1], labels[1]}, {rgb[2], labels[2]}}
	return pdf_build(pages[:], allocator)
}

// write_pdf writes a three page document with the given fill of its first page.
write_pdf :: proc(r: ^Rig, name: string, first: [3]int, label := "ALPHA") -> bool {
	data := three_pages({first, GREEN_PX, YELLOW_PX}, {label, "BETA", "GAMMA"})
	defer delete(data)
	return rig_write(r, name, data)
}

// keep the page import referenced for selection checks.
selection_text :: proc(sel: ^page.Selection_Extracted) -> string {
	return sel.text
}
