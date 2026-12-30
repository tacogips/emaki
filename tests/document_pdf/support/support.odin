#+build darwin
package support

// Shared rig of the document_pdf consumer and replay executables. It uses only public
// names: the emaki collection packages, the Gekko test fixture and the render frame helper.
// A private directory holds generated PDF files behind a restricted provider that opens them
// through pdf_source.open_bytes. No GUI, no network, no user data.

import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:time"
import NS "core:sys/darwin/Foundation"
import dn "emaki:document_host/native"
import dp "emaki:document_pdf"
import eh "emaki:element_host"
import pc "emaki:pdf_cache"
import rd "emaki:pdf_reader"
import ps "emaki:pdf_source"
import gpu "../../../vendor/gekko/gpu"
import gt "../../../vendor/gekko/gputest"
import paths "../../../vendor/gekko/paths"
import text "../../../vendor/gekko/text"
import rf "../../../vendor/gekko/gputest/frame"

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

Pdf_Page :: struct {
	rgb:   [3]int,
	label: string,
}

// pdf_build writes a valid multipage PDF with a full page fill and a black label.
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
	panel:      dp.Panel,
}

fault :: proc(what: string, args: ..any) {
	fmt.eprint("document_pdf support: ")
	fmt.eprintfln(what, ..args)
}

rig_acquire :: proc(user: rawptr, src: string, allocator: runtime.Allocator) -> (eh.Lease, eh.Error) {
	r := (^Rig)(user)
	if len(src) == 0 || src[0] == '/' || strings.contains(src, "..") || strings.contains_rune(src, 0) || strings.contains_rune(src, '/') {
		return {}, .Invalid_Source
	}
	bytes, err := os.read_entire_file_from_path(fmt.tprintf("%s/%s", r.dir, src), context.temp_allocator)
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

rig_write :: proc(r: ^Rig, name: string, data: []u8) -> bool {
	known := false
	for n in r.names {
		known ||= n == name
	}
	if !known {
		append(&r.names, strings.clone(name))
	}
	return os.write_entire_file(fmt.tprintf("%s/%s", r.dir, name), data) == nil
}

// write_pdf writes a three page document whose first page has the given fill.
write_pdf :: proc(r: ^Rig, name: string, first: [3]int, label := "ALPHA") -> bool {
	pages := [3]Pdf_Page{{first, label}, {GREEN_PX, "BETA"}, {YELLOW_PX, "GAMMA"}}
	data := pdf_build(pages[:])
	defer delete(data)
	return rig_write(r, name, data)
}

// rig_init builds every owner and opens the panel. A partial failure is torn down by
// rig_destroy, which the caller always runs.
rig_init :: proc(r: ^Rig, l: Maybe(dp.Layout) = nil) -> bool {
	r^ = {}
	mem.tracking_allocator_init(&r.tr, context.allocator)
	r.alloc = mem.tracking_allocator(&r.tr)
	r.stage = 1
	base := strings.trim_right(os.get_env("TMPDIR", context.temp_allocator), "/")
	if len(base) == 0 {
		base = "/tmp"
	}
	r.dir = fmt.aprintf("%s/document-pdf-support-%d-%d", base, os.get_pid(), time.tick_now()._nsec)
	if err := os.make_directory(r.dir); err != nil {
		fault("make_directory %v", err)
		return false
	}
	r.stage = 2
	if st := gt.init(&r.fixture); st != .Ok {
		fault("gputest init %v", st)
		return false
	}
	r.stage = 3
	renderer := gt.renderer(&r.fixture)
	if e := paths.painter_init(&r.pp, renderer); e != .None {
		fault("paths.painter_init %v", e)
		return false
	}
	r.stage = 4
	if e := text.painter_init(&r.tp_reader, renderer); e != .None {
		fault("text.painter_init %v", e)
		return false
	}
	r.stage = 5
	if e := text.painter_init(&r.tp_surface, renderer); e != .None {
		fault("text.painter_init %v", e)
		return false
	}
	r.stage = 6
	if e := rd.gpu_init(&r.gpu, renderer, &r.pp, &r.tp_reader); e != .None {
		fault("gpu_init %v", e)
		return false
	}
	r.stage = 7
	if res := pc.cache_init(&r.cache, pc.Cache_Config{max_entries = 64, max_bytes = 64 * 1024 * 1024}, gpu.borrow_device(renderer), r.alloc); res != .None {
		fault("cache_init %v", res)
		return false
	}
	r.stage = 8
	if err := rd.registry_init(&r.reg, &r.cache, rd.Drop_Sink{state = r, drop = rig_sink}, r.alloc); err != .None {
		fault("registry_init %v", err)
		return false
	}
	r.stage = 9
	cfg := dp.Config {
		renderer     = renderer,
		text_painter = &r.tp_surface,
		gpu          = &r.gpu,
		provider     = eh.Provider{user = r, acquire = rig_acquire, drop = rig_drop},
		cache        = &r.cache,
		registry     = &r.reg,
		allocator    = r.alloc,
	}
	if err := dp.open(&r.panel, cfg); err != .None {
		fault("open %v", err)
		return false
	}
	r.stage = 10
	if layout, has := l.?; has {
		if err := dp.configure(&r.panel, layout); err != .None {
			fault("configure %v", err)
			return false
		}
	}
	return true
}

// idle polls until no lease is pending, bounded to ten seconds.
idle :: proc(r: ^Rig) -> bool {
	start := time.tick_now()
	for {
		left, err := dp.poll(&r.panel)
		if err != .None {
			fault("poll %v", err)
			return false
		}
		if left == 0 {
			return true
		}
		if time.duration_seconds(time.tick_since(start)) > 10 {
			fault("%d leases still pending after 10 s", left)
			return false
		}
		time.sleep(500 * time.Microsecond)
	}
}

// rig_destroy closes the panel and every owner. It reports whether every acquisition was
// dropped and no allocation leaked or freed twice.
rig_destroy :: proc(r: ^Rig) -> (clean: bool) {
	clean = true
	if r.stage >= 10 && r.panel.self != nil {
		clean = idle(r) && clean
		if err := dp.close(&r.panel); err != .None {
			fault("close %v", err)
			clean = false
		}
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
		if st := gt.destroy(&r.fixture); st != .Ok {
			fault("gputest destroy %v", st)
			clean = false
		}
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
		if r.acquired != r.dropped {
			fault("%d acquired, %d dropped", r.acquired, r.dropped)
			clean = false
		}
		if len(r.tr.allocation_map) != 0 || len(r.tr.bad_free_array) != 0 {
			fault("%d leaked allocations, %d bad frees", len(r.tr.allocation_map), len(r.tr.bad_free_array))
			clean = false
		}
	}
	mem.tracking_allocator_destroy(&r.tr)
	return
}

// ---------------------------------------------------------------------------
// Frame driver

Run :: struct {
	tr:     ^rf.Frame,
	tok:    dp.Draw_Token,
	pixels: [2]int,
	pool:   ^NS.AutoreleasePool,
	live:   bool,
}

// run_begin opens a private target and draws the panel into it. A failed draw is cleaned
// up here and reported.
run_begin :: proc(r: ^Rig, logical: [2]int, scale: int) -> (run: Run, err: dp.Error) {
	run.pool = NS.AutoreleasePool.alloc()->init()
	run.pixels = {logical.x * scale, logical.y * scale}
	// A replay holds the frame across steps, so it cannot live in the temp allocator.
	run.tr = new(rf.Frame)
	if st := rf.begin(run.tr, &r.fixture, run.pixels); st != .Ok {
		fault("render frame begin %v", st)
		free(run.tr)
		run.pool->drain()
		return {}, .Invalid
	}
	dst := dn.Target{gt.renderer(&r.fixture), run.tr.cmd, run.tr.pass, run.pixels, {f64(logical.x), f64(logical.y)}}
	clear := gpu.Clear_Color{f64(CLEAR_RGBA[0]), f64(CLEAR_RGBA[1]), f64(CLEAR_RGBA[2]), f64(CLEAR_RGBA[3])}
	run.tok, err = dp.draw(&r.panel, dst, clear)
	if err != .None {
		rf.release(run.tr)
		free(run.tr)
		if run.tok != (dp.Draw_Token{}) {
			dp.discard(&r.panel, run.tok)
		}
		run.pool->drain()
		return {}, err
	}
	run.live = true
	return run, .None
}

// run_discard drops a drawn frame that is never committed.
run_discard :: proc(r: ^Rig, run: ^Run) {
	if !run.live {
		return
	}
	rf.release(run.tr)
	free(run.tr)
	run.tr = nil
	dp.discard(&r.panel, run.tok)
	run.pool->drain()
	run.live = false
}

// run_submit registers the PDF handles and stages the readback and commits. A refusal
// discards the frame.
run_submit :: proc(r: ^Rig, run: ^Run) -> dp.Error {
	if err := dp.submit(&r.panel, run.tok, run.tr.cmd); err != .None {
		run_discard(r, run)
		return err
	}
	return .None
}

// run_commit stages the target readback, commits the command and tells the panel.
run_commit :: proc(r: ^Rig, run: ^Run) -> dp.Error {
	if st := gt.stage_bgra(&run.tr.work, run.tr.size); st != .Ok {
		run_discard(r, run)
		return .Draw
	}
	if st := gt.commit(&run.tr.work); st != .Ok {
		run_discard(r, run)
		return .Draw
	}
	run.tr.submitted = true
	return dp.committed(&r.panel, run.tok)
}

// run_settle waits for the command, settles it and reads the target back.
run_settle :: proc(r: ^Rig, run: ^Run) -> (img: Image, displayed: bool, ok: bool) {
	defer run.pool->drain()
	defer run.live = false
	waited := gt.wait(&run.tr.work) == .Ok
	displayed, _ = dp.settle(&r.panel, run.tok, .Completed if waited else .Failed)
	if waited {
		bytes, st := gt.take_bgra(&run.tr.work, context.temp_allocator)
		if st == .Ok && len(bytes) == run.pixels.x * run.pixels.y * 4 {
			for i := 0; i < len(bytes); i += 4 {
				bytes[i], bytes[i + 2] = bytes[i + 2], bytes[i]
			}
			img, ok = Image{w = run.pixels.x, h = run.pixels.y, px = bytes}, true
		}
	}
	rf.release(run.tr)
	free(run.tr)
	run.tr = nil
	return
}

// shoot draws, submits, commits, settles and reads one frame.
shoot :: proc(r: ^Rig, logical: [2]int, scale: int) -> (img: Image, displayed: bool, ok: bool) {
	run, err := run_begin(r, logical, scale)
	if err != .None {
		return
	}
	if run_submit(r, &run) != .None || run_commit(r, &run) != .None {
		return
	}
	img, displayed, ok = run_settle(r, &run)
	idle(r)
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

count_whole :: proc(img: Image, rgb: [3]int) -> int {
	return count_color(img, rgb, 0, 0, img.w, img.h)
}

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
