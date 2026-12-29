#+build darwin
#+test
package document_blocks

// Blocks on a real Surface with headless Gekko targets. Expected pixels come from fixtures
// written here (PNG colours, clip quadrants, a red rectangle) and the Host's media slots.

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:sync"
import "core:testing"
import "core:time"
import NS "core:sys/darwin/Foundation"
import "../media_playback/platform"
import native "../document_host/native"
import dh "../document_host"
import d "../drawing"
import dv "../document_view"
import eh "../element_host"
import fb "../ffmpeg_source/fallback"
import mp "../media_playback"
import fg "../media_playback/fixture_gen"
import f "../page_images/fixtures"
import page "../page"
import rich "../rich"
import rp "../rich_paint"
import rf "../../vendor/gekko/gputest/frame"
import gt "../../vendor/gekko/gputest"
import gtext "../../vendor/gekko/text"

@(private = "file")
WIDTH :: 200
@(private = "file")
HEIGHT :: 460

// A source that can stay in probe until released, then refuses the movie.
@(private = "file")
Stub :: struct {
	hold:          b32,
	probes, opens: int, // atomic
}

@(private = "file")
stub_probe :: proc(ctx: rawptr, path: string, out: mp.Output, c: ^mp.Cancel) -> (mp.Info, mp.Error) {
	g := (^Stub)(ctx)
	intrinsics.atomic_add(&g.probes, 1)
	for bool(intrinsics.atomic_load(&g.hold)) && !mp.cancelled(c) {time.sleep(time.Millisecond)}
	return {}, .Unsupported
}

@(private = "file")
stub_open :: proc(ctx: rawptr, path: string, info: mp.Info, start_slot: u64, c: ^mp.Cancel) -> (mp.Stream, mp.Error) {
	g := (^Stub)(ctx)
	intrinsics.atomic_add(&g.opens, 1)
	return {}, .Open
}

@(private = "file")
stub_source :: proc(g: ^Stub) -> mp.Source {
	return {ctx = g, probe = stub_probe, open = stub_open}
}

// Blocks' allocator: tracks what stays alive and fails the n-th allocation of one thread.
@(private = "file")
Memory :: struct {
	track:        mem.Tracking_Allocator,
	thread:       int,
	count, fail:  int,
	faulted:      bool,
}

@(private = "file")
memory_proc :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int,
                    loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
	m := (^Memory)(data)
	allocates := mode == .Alloc || mode == .Alloc_Non_Zeroed || mode == .Resize || mode == .Resize_Non_Zeroed
	if allocates && size > 0 && m.fail > 0 && sync.current_thread_id() == m.thread {
		m.count += 1
		if m.count == m.fail {
			m.faulted = true
			return nil, .Out_Of_Memory
		}
	}
	return mem.tracking_allocator_proc(&m.track, mode, size, alignment, old, old_size, loc)
}

@(private = "file")
Line :: struct {
	id:   u64,
	text: string,
}

@(private = "file")
Fix :: struct {
	gpu:    gt.Fixture,
	tp:     gtext.Painter,
	h:      dh.Host,
	s:      native.Surface,
	b:      Blocks,
	memory: Memory,
	lines:  [dynamic]Line, // what was drawn since the last clear
	dir:    string, // the only root
	other:  string, // outside every root
	stub:   Stub,
}

@(private = "file")
labeled :: proc(user: rawptr, id: u64, text: string) {
	x := (^Fix)(user)
	append(&x.lines, Line{id, strings.clone(text, context.temp_allocator)})
}

@(private = "file")
Image :: struct {
	w, h: int,
	px:   []u8,
}

@(private = "file")
pixel :: proc(img: Image, x, y: int) -> [3]int {
	if x < 0 || y < 0 || x >= img.w || y >= img.h {return {-1, -1, -1}}
	at := 4 * (y * img.w + x)
	return {int(img.px[at]), int(img.px[at + 1]), int(img.px[at + 2])}
}

@(private = "file")
near :: proc(p: [3]int, r, g, b: int, tolerance := 8) -> bool {
	return abs(p.r - r) <= tolerance && abs(p.g - g) <= tolerance && abs(p.b - b) <= tolerance
}

// Pixels darker than the panel and label backgrounds, in a box.
@(private = "file")
dark :: proc(img: Image, x0, y0, x1, y1: int) -> (n: int) {
	for y in y0 ..< y1 {
		for x in x0 ..< x1 {
			if p := pixel(img, x, y); p.r >= 0 && p.r < 170 && p.g < 170 && p.b < 190 {n += 1}
		}
	}
	return
}

@(private = "file")
count_colour :: proc(img: Image, r, g, b: int) -> (n: int) {
	for y in 0 ..< img.h {
		for x in 0 ..< img.w {
			if near(pixel(img, x, y), r, g, b, 12) {n += 1}
		}
	}
	return
}

@(private = "file")
open_dirs :: proc(t: ^testing.T, x: ^Fix, name: string) -> bool {
	exe, err := os.get_executable_path(context.temp_allocator)
	if !testing.expect(t, err == nil) {return false}
	root := fmt.tprintf("%s.%d.%s", exe, os.get_pid(), name)
	x.dir = fmt.tprintf("%s/allowed", root)
	x.other = fmt.tprintf("%s/other", root)
	for dir in ([3]string{root, x.dir, x.other}) {
		if !os.is_dir(dir) && !testing.expectf(t, f.make_dir(dir), "folder %s", dir) {return false}
	}
	return true
}

@(private = "file")
put :: proc(t: ^testing.T, dir, name: string, bytes: []u8) -> string {
	path := fmt.tprintf("%s/%s", dir, name)
	testing.expectf(t, f.write_file(path, bytes), "write %s", path)
	return path
}

@(private = "file")
cat_png :: proc() -> []u8 {
	return f.png(2, 1, 6, {255, 0, 0, 255, 0, 0, 255, 255}, allocator = context.temp_allocator)
}

// Every element on its own line, then the given text.
@(private = "file")
bind :: proc(t: ^testing.T, x: ^Fix, items: []rich.Rich_Element, tail := "end") -> bool {
	body := strings.builder_make(context.temp_allocator)
	for &item in items {
		item.pos = uint(strings.builder_len(body))
		item.display = .Block
		strings.write_string(&body, rich.PLACEHOLDER)
		strings.write_byte(&body, '\n')
	}
	strings.write_string(&body, tail)
	text := strings.to_string(body)
	store: rich.Rich_Store
	rich.store_init(&store)
	defer rich.store_destroy(&store)
	if !testing.expect_value(t, rich.store_restore(&store, text, nil, nil, items), rich.Error.None) {return false}
	return testing.expect_value(t, dh.bind(&x.h, dv.Rich_Source{text = text, store = &store}).err, dh.Error.None)
}

@(private = "file")
element :: proc(id: u64, media: rich.Media_Kind, w, h: f32) -> rich.Rich_Element {
	return {id = id, media = media, metrics = {width = w, height = h}}
}

@(private = "file")
Setup :: struct {
	items:    []rich.Rich_Element,
	canvases: []d.Canvas_Doc,
	source:   mp.Source,
	default_source: bool,
	registry: ^eh.Registry,
	tokens:   Token_Painter,
	tail:     string,
}

@(private = "file")
device_open :: proc(t: ^testing.T, x: ^Fix) -> bool {
	mem.tracking_allocator_init(&x.memory.track, runtime.heap_allocator())
	x.memory.thread = sync.current_thread_id()
	if !testing.expect_value(t, gt.init(&x.gpu), gt.Status.Ok) {return false}
	return testing.expect_value(t, gtext.painter_init(&x.tp, gt.renderer(&x.gpu)), gtext.Error.None)
}

@(private = "file")
device_close :: proc(t: ^testing.T, x: ^Fix) {
	gtext.painter_destroy(&x.tp)
	testing.expect_value(t, gt.destroy(&x.gpu), gt.Status.Ok)
	mem.tracking_allocator_destroy(&x.memory.track)
	delete(x.lines)
}

@(private = "file")
surface_open :: proc(t: ^testing.T, x: ^Fix, attach_blocks: bool, canvases: []d.Canvas_Doc = nil) -> bool {
	if !testing.expect_value(t, native.surface_init(&x.s, &x.h), native.Error.None) {return false}
	if attach_blocks && !testing.expect_value(t, attach(&x.b, &x.s, canvases), Error.None) {return false}
	if !testing.expect_value(t, native.surface_attach(&x.s, gt.renderer(&x.gpu), &x.tp), native.Error.None) {return false}
	if !testing.expect_value(t, native.surface_resize(&x.s, WIDTH, HEIGHT, 1), native.Error.None) {return false}
	native.surface_set_fit(&x.s, true)
	return true
}

@(private = "file")
blocks_open :: proc(t: ^testing.T, x: ^Fix, o: Setup) -> bool {
	source := o.source
	if source == {} && !o.default_source {source = stub_source(&x.stub)}
	config := Config {
		roots = {x.dir}, registry = o.registry, tokens = o.tokens, source = source,
		labeled = labeled, label_user = x, allocator = {memory_proc, &x.memory},
	}
	return testing.expect_value(t, open(&x.b, config), Error.None)
}

@(private = "file")
fix_open :: proc(t: ^testing.T, x: ^Fix, o: Setup) -> bool {
	if !device_open(t, x) {return false}
	if !testing.expect_value(t, dh.host_init(&x.h), dh.Error.None) {return false}
	if !bind(t, x, o.items, o.tail if o.tail != "" else "end") {return false}
	return blocks_open(t, x, o) && surface_open(t, x, true, o.canvases)
}

// Detach, close and require that Blocks returned every byte.
@(private = "file")
blocks_close :: proc(t: ^testing.T, x: ^Fix, loc := #caller_location) {
	testing.expect_value(t, native.surface_destroy(&x.s), native.Error.None, loc)
	err := Error.Busy
	for _ in 0 ..< 5000 {
		err = close(&x.b)
		if err != .Busy {break}
		time.sleep(time.Millisecond)
	}
	testing.expect_value(t, err, Error.None, loc)
	testing.expectf(t, len(x.memory.track.allocation_map) == 0, "%d allocations left", len(x.memory.track.allocation_map), loc = loc)
	for _, entry in x.memory.track.allocation_map {testing.expectf(t, false, "leaked at %v", entry.location, loc = loc)}
	testing.expect_value(t, len(x.memory.track.bad_free_array), 0, loc)
}

@(private = "file")
fix_close :: proc(t: ^testing.T, x: ^Fix) {
	blocks_close(t, x)
	dh.host_destroy(&x.h)
	device_close(t, x)
}

// One frame: prepare, encode, commit, wait, settle unless told not to, read back.
@(private = "file")
frame :: proc(t: ^testing.T, x: ^Fix, settle := true, loc := #caller_location) -> (img: Image, seq: u64, ok: bool) {
	NS.scoped_autoreleasepool()
	_, perr := native.surface_prepare_published(&x.s)
	if !testing.expect_value(t, perr, native.Error.None, loc) {return}
	pixels := [2]int{WIDTH, HEIGHT}
	tr: rf.Frame
	if !testing.expect_value(t, rf.begin(&tr, &x.gpu, pixels), gt.Status.Ok, loc) {return}
	defer rf.release(&tr)
	clear(&x.lines)
	target := native.Target{gt.renderer(&x.gpu), tr.cmd, tr.pass, pixels, {WIDTH, HEIGHT}}
	encoded, err := native.surface_encode_published(&x.s, target, {1, 1, 1, 1})
	if !testing.expectf(t, err == .None && encoded != 0, "encode %v seq %d", err, encoded, loc = loc) {return}
	seq = encoded
	if !testing.expect_value(t, gt.stage_bgra(&tr.work, tr.size), gt.Status.Ok, loc) ||
	   !testing.expect_value(t, gt.commit(&tr.work), gt.Status.Ok, loc) {
		_ = native.surface_abandoned(&x.s, seq)
		return
	}
	tr.submitted = true
	testing.expect_value(t, native.surface_submitted(&x.s, seq), rp.Error.None, loc)
	if !testing.expect_value(t, gt.wait(&tr.work), gt.Status.Ok, loc) {return}
	bytes, st := rf.take_rgba(&tr.work, context.temp_allocator)
	if !testing.expect_value(t, st, gt.Status.Ok, loc) {return}
	if settle {testing.expect_value(t, native.surface_settle(&x.s, seq, .Completed), rp.Error.None, loc)}
	return {WIDTH, HEIGHT, bytes}, seq, true
}

@(private = "file")
turn :: proc(x: ^Fix) -> (redraw, again: bool) {
	h := hooks(&x.b)
	return h.turn(h.user)
}

// Draw and pump until nothing is pending, as the viewer does. The last frame.
@(private = "file")
settled :: proc(t: ^testing.T, x: ^Fix, loc := #caller_location) -> (img: Image, ok: bool) {
	img, _, ok = frame(t, x, loc = loc)
	if !ok {return}
	for _ in 0 ..< 5000 {
		redraw, again := turn(x)
		if redraw {
			img, _, ok = frame(t, x, loc = loc)
			if !ok {return}
		} else if !again {
			return
		}
		time.sleep(time.Millisecond)
	}
	testing.expect(t, false, "never settled", loc = loc)
	return img, false
}

@(private = "file")
slot_of :: proc(t: ^testing.T, x: ^Fix, id: u64, loc := #caller_location) -> (x0, y0, w, h: int) {
	slots, ok := dh.media_slots(&x.h)
	top, _ := dh.scroll_top(&x.h)
	if ok {
		for s in slots {
			if s.id == id {return 0, int(s.y - f64(top) + 0.5), int(s.w), int(s.h)}
		}
	}
	testing.expectf(t, false, "no slot for %d", id, loc = loc)
	return
}

@(private = "file")
said :: proc(x: ^Fix, id: u64, text: string) -> bool {
	for l in x.lines {
		if l.id == id && l.text == text {return true}
	}
	return false
}

@(private = "file")
press :: proc(x: ^Fix, px, py: int) -> dh.Result {
	return native.surface_pointer(&x.s, .Down, f64(px), f64(py))
}

@(private = "file")
QUADS :: [4][3]u8{{150, 110, 110}, {110, 150, 110}, {110, 110, 150}, {170, 170, 170}}

@(private = "file")
write_clip :: proc(t: ^testing.T, path: string) -> bool {
	frames: [10]fg.Frame_Spec
	for &spec, i in frames {
		spec.pts_value = 100 * i64(i)
		spec.marker = {128, 128, 128}
		spec.quad = QUADS
	}
	f.remove_file(path) // the writer refuses an existing file
	ok, why := fg.write_clip(path, {w = 100, h = 60, timescale = 1000, frames = frames[:], end_value = 1000})
	return testing.expectf(t, ok, "clip: %s", why)
}

@(test)
image_pixels :: proc(t: ^testing.T) {
	x := new(Fix)
	defer free(x)
	if !open_dirs(t, x, "pixels") {return}
	put(t, x.dir, "cat.png", cat_png())
	if !fix_open(t, x, {items = {element(7, rich.Image{src = "cat.png", alt = "Cat"}, 40, 40)}}) {return}
	defer fix_close(t, x)
	img, ok := settled(t, x)
	if !ok {return}
	_, y, w, h := slot_of(t, x, 7)
	testing.expect(t, w == 40 && h == 40)
	testing.expectf(t, near(pixel(img, 10, y + 20), 255, 0, 0), "red %v", pixel(img, 10, y + 20))
	testing.expectf(t, near(pixel(img, 30, y + 20), 0, 0, 255), "blue %v", pixel(img, 30, y + 20))
	testing.expectf(t, near(pixel(img, 20, y + 4), 255, 255, 255), "background %v", pixel(img, 20, y + 4))
	testing.expectf(t, near(pixel(img, 20, y + 36), 255, 255, 255), "background %v", pixel(img, 20, y + 36))
}

@(test)
image_fallback_text :: proc(t: ^testing.T) {
	x := new(Fix)
	defer free(x)
	if !open_dirs(t, x, "fallback") {return}
	put(t, x.dir, "cat.png", cat_png())
	outside := put(t, x.other, "out.png", cat_png())
	link := fmt.tprintf("%s/link.png", x.dir)
	f.remove_file(link)
	testing.expect(t, f.make_symlink(outside, link))
	put(t, x.dir, "notes.txt", transmute([]u8)string("plain words, no picture"))
	items := []rich.Rich_Element {
		element(1, rich.Image{src = "gone.png", alt = "Cat"}, 180, 40),
		element(2, rich.Image{src = "link.png", alt = "Cat"}, 180, 40),
		element(3, rich.Image{src = outside, alt = "Cat"}, 180, 40),
		element(4, rich.Image{src = "notes.txt", alt = "Cat"}, 180, 40),
		element(5, rich.Image{src = "cat.png", alt = "Cat"}, 40, 40),
	}
	if !fix_open(t, x, {items = items}) {return}
	defer fix_close(t, x)
	img, ok := settled(t, x)
	if !ok {return}
	reasons := [4]string{"file not found", "symbolic link in path", "outside the allowed folders", "not a supported image"}
	for reason, i in reasons {
		id := u64(i + 1)
		testing.expectf(t, said(x, id, "Image unavailable: Cat"), "element %d title: %v", id, x.lines[:])
		testing.expectf(t, said(x, id, reason), "element %d reason %s: %v", id, reason, x.lines[:])
		_, y, _, _ := slot_of(t, x, id)
		testing.expectf(t, dark(img, 0, y, 180, y + 18) > 20 && dark(img, 0, y + 18, 180, y + 36) > 20, "element %d has no text", id)
	}
	_, y, _, _ := slot_of(t, x, 5)
	testing.expect(t, near(pixel(img, 10, y + 20), 255, 0, 0) && near(pixel(img, 30, y + 20), 0, 0, 255), "good image beside")
}

@(test)
video_plays_and_stops :: proc(t: ^testing.T) {
	x := new(Fix)
	defer free(x)
	if !open_dirs(t, x, "plays") {return}
	if !write_clip(t, fmt.tprintf("%s/clip.mov", x.dir)) {return}
	tail := strings.repeat("line\n", 60, context.temp_allocator)
	source := platform_source()
	if !fix_open(t, x, {items = {element(3, rich.Video{src = "clip.mov"}, 100, 80)}, source = source, tail = tail}) {return}
	defer fix_close(t, x)
	img, ok := settled(t, x)
	if !ok {return}
	_, y, w, h := slot_of(t, x, 3)
	testing.expect(t, w == 100 && h == 80)
	testing.expect_value(t, stats(&x.b).live, 1)
	testing.expect_value(t, stats(&x.b).textures, 0) // no frame before Play or a seek
	// Seek to the middle of the track.
	testing.expect(t, press(x, 24 + 38, y + h - 10).consumed)
	img, ok = settled(t, x)
	if !ok {return}
	if !testing.expect_value(t, stats(&x.b).textures, 1) {return}
	for c, i in QUADS {
		px, py := 25 + 50 * (i % 2), y + 15 + 30 * (i / 2)
		testing.expectf(t, near(pixel(img, px, py), int(c.r), int(c.g), int(c.b), 12), "quadrant %d is %v", i, pixel(img, px, py))
	}
	shown := record_of(&x.b, 3).position
	p, _ := player_of(&x.b, 3)
	if !testing.expect(t, p != nil) {return}
	stored, found := rich.playback(&p.store, 3)
	if !testing.expect(t, found && stored.position_slot > 0) {return}
	// Out of view: the player is disposed, then joined.
	testing.expect_value(t, native.surface_scroll(&x.s, 2000), dh.Error.None)
	img, ok = settled(t, x)
	if !ok {return}
	s := stats(&x.b)
	testing.expectf(t, s.live == 0 && s.draining == 0 && s.textures == 0, "offscreen %v", s)
	testing.expect_value(t, s.starts, s.joins)
	testing.expect(t, record_of(&x.b, 3).position != shown || shown == stored.position_slot)
	// Back in view: paused at the stored slot.
	testing.expect_value(t, native.surface_scroll(&x.s, -2000), dh.Error.None)
	img, ok = settled(t, x)
	if !ok {return}
	p, _ = player_of(&x.b, 3)
	if !testing.expect(t, p != nil) {return}
	back, _ := rich.playback(&p.store, 3)
	testing.expectf(t, back.state == stored.state && back.state != .Playing, "paused as left: %v", back.state)
	testing.expect_value(t, back.position_slot, stored.position_slot)
	_, y, _, _ = slot_of(t, x, 3)
	testing.expectf(t, near(pixel(img, 25, y + 15), 150, 110, 110, 12), "frame again %v", pixel(img, 25, y + 15))
}

@(test)
video_failure_reason :: proc(t: ^testing.T) {
	x := new(Fix)
	defer free(x)
	if !open_dirs(t, x, "failure") {return}
	put(t, x.dir, "poster.png", f.png_solid(100, 80, 0, 200, 0, 255, allocator = context.temp_allocator))
	// Accepted files that the source then refuses.
	put(t, x.dir, "a.mov", {1})
	put(t, x.dir, "b.mov", {1})
	items := []rich.Rich_Element {
		element(1, rich.Video{src = "a.mov", poster = {present = true, value = "poster.png"}}, 100, 80),
		element(2, rich.Video{src = "b.mov"}, 100, 80),
	}
	if !fix_open(t, x, {items = items}) {return}
	defer fix_close(t, x)
	img, ok := settled(t, x)
	if !ok {return}
	testing.expectf(t, said(x, 1, "unsupported video") && said(x, 2, "unsupported video"), "%v", x.lines[:])
	testing.expect(t, !said(x, 1, "Video") && said(x, 2, "Video"), "title only without a poster")
	_, y1, _, h1 := slot_of(t, x, 1)
	// The reason band sits at the very bottom and the poster above it: there is no strip.
	testing.expectf(t, near(pixel(img, 90, y1 + h1 - 2), 23, 28, 38), "band %v", pixel(img, 90, y1 + h1 - 2))
	testing.expectf(t, near(pixel(img, 50, y1 + h1 - 28), 0, 200, 0), "poster %v", pixel(img, 50, y1 + h1 - 28))
	_, y2, _, h2 := slot_of(t, x, 2)
	testing.expectf(t, near(pixel(img, 90, y2 + h2 - 2), 23, 28, 38), "band %v", pixel(img, 90, y2 + h2 - 2))
	testing.expect(t, dark(img, 0, y2 + h2 - 36, 60, y2 + h2 - 18) > 10, "title above the reason")
	testing.expect_value(t, stats(&x.b).live, 0)
}

@(test)
video_refused_path :: proc(t: ^testing.T) {
	x := new(Fix)
	defer free(x)
	if !open_dirs(t, x, "refused") {return}
	outside := put(t, x.other, "out.mov", {1, 2, 3})
	if !fix_open(t, x, {items = {element(1, rich.Video{src = outside}, 180, 80)}}) {return}
	defer fix_close(t, x)
	_, ok := settled(t, x)
	if !ok {return}
	testing.expectf(t, said(x, 1, "outside the allowed folders"), "%v", x.lines[:])
	testing.expect_value(t, intrinsics.atomic_load(&x.stub.probes), 0)
	testing.expect_value(t, intrinsics.atomic_load(&x.stub.opens), 0)
	testing.expect_value(t, stats(&x.b).starts, u64(0))
}

@(test)
third_video_waits :: proc(t: ^testing.T) {
	x := new(Fix)
	defer free(x)
	if !open_dirs(t, x, "third") {return}
	if !write_clip(t, fmt.tprintf("%s/clip.mov", x.dir)) {return}
	items := []rich.Rich_Element {
		element(1, rich.Video{src = "clip.mov"}, 100, 80),
		element(2, rich.Video{src = "clip.mov"}, 100, 80),
		element(3, rich.Video{src = "clip.mov"}, 100, 80),
	}
	if !fix_open(t, x, {items = items, source = platform_source()}) {return}
	defer fix_close(t, x)
	_, ok := settled(t, x)
	if !ok {return}
	testing.expect_value(t, stats(&x.b).starts, u64(2))
	testing.expect_value(t, stats(&x.b).live, 2)
	third, _ := player_of(&x.b, 3)
	testing.expect(t, third == nil)
	_, y, _, h := slot_of(t, x, 3)
	testing.expect(t, press(x, 12, y + h - 10).consumed)
	_, ok = settled(t, x)
	if !ok {return}
	testing.expect_value(t, stats(&x.b).starts, u64(3))
	testing.expect_value(t, stats(&x.b).joins, u64(1))
	first, _ := player_of(&x.b, 1)
	third, _ = player_of(&x.b, 3)
	testing.expect(t, first == nil && third != nil, "the third replaced the first")
}

@(private = "file")
platform_source :: proc() -> mp.Source {
	return platform.source(.Software)
}

@(private = "file")
red_canvas :: proc(t: ^testing.T, c: ^d.Canvas_Doc, id: u64) -> bool {
	if !testing.expect_value(t, d.canvas_init(c, id, "Sketch"), d.Error.None) {return false}
	c.active_color = {1, 0, 0, 1}
	_, err := d.add_shape(c, d.Rect{{10, 10}, {30, 30}}, {present = true, value = {1, 0, 0, 1}})
	return testing.expect_value(t, err, d.Error.None)
}

@(test)
canvas_document :: proc(t: ^testing.T) {
	x := new(Fix)
	defer free(x)
	if !open_dirs(t, x, "canvas") {return}
	doc: [1]d.Canvas_Doc
	if !red_canvas(t, &doc[0], 5) {return}
	defer d.canvas_destroy(&doc[0])
	zoom := doc[0].camera.zoom
	testing.expect_value(t, zoom, f32(1))
	if !fix_open(t, x, {items = {element(1, rich.Canvas{canvas_id = 5, title = "Sketch"}, 180, 120)}, canvases = doc[:]}) {return}
	defer fix_close(t, x)
	img, ok := settled(t, x)
	if !ok {return}
	_, y, w, h := slot_of(t, x, 1)
	body := y + 24
	testing.expectf(t, near(pixel(img, 20, body + 20), 255, 0, 0), "red at the centre %v", pixel(img, 20, body + 20))
	testing.expect(t, !near(pixel(img, 20, y + h - 20), 255, 0, 0), "not mirrored")
	testing.expect(t, near(pixel(img, 11, body + 11), 255, 0, 0) && !near(pixel(img, 34, body + 34), 255, 0, 0))
	// The bar's plus: zoom 1.2 moves the centre from 20 to 24.
	testing.expect(t, press(x, w - 12, y + 12).consumed)
	img, ok = settled(t, x)
	if !ok {return}
	testing.expectf(t, near(pixel(img, 34, body + 34), 255, 0, 0), "zoomed %v", pixel(img, 34, body + 34))
	testing.expect(t, !near(pixel(img, 10, body + 10), 255, 0, 0), "zoomed away from the old corner")
	testing.expect_value(t, doc[0].camera.zoom, zoom)
}

@(test)
canvas_missing_is_empty :: proc(t: ^testing.T) {
	x := new(Fix)
	defer free(x)
	if !open_dirs(t, x, "empty") {return}
	if !fix_open(t, x, {items = {element(1, rich.Canvas{canvas_id = 9, title = "Nothing"}, 180, 120)}}) {return}
	defer fix_close(t, x)
	img, ok := settled(t, x)
	if !ok {return}
	_, y, w, h := slot_of(t, x, 1)
	testing.expect_value(t, count_colour(img, 255, 0, 0), 0)
	testing.expect_value(t, dark(img, 0, y + 24, w, y + h), 0)
	testing.expect_value(t, len(x.lines), 0)
}

@(private = "file")
Custom :: struct {
	renderer:       eh.Renderer,
	draws, tokens:  int,
	last_token:     u64,
}

// The payload picks the outcome.
@(private = "file")
custom_draw :: proc(user: rawptr, kind, payload: string, request: eh.Request) -> (eh.Result, eh.Error) {
	c := (^Custom)(user)
	switch payload {
	case "token":
		return {tag = .Token, token = 42}, .None
	case "raster":
		c.draws += 1
		pixels, err := make([]u8, int(request.width) * int(request.height) * 4, request.allocator)
		if err != nil {return {}, .Out_Of_Memory}
		for i := 0; i < len(pixels); i += 4 {pixels[i], pixels[i + 1], pixels[i + 2], pixels[i + 3] = 10, 120, 240, 255}
		bitmap := page.Rgba_Bitmap{request.allocator, request.width, request.height, pixels}
		return {tag = .Pdf, pdf = {bitmap = bitmap, hi = 1, meta = {width = 100, height = 100}, crop = {0, 0, request.width, request.height}}}, .None
	case "context":
		return {}, .Needs_Context
	case "spec":
		return {}, .Invalid_Spec
	case "source":
		return {}, .Invalid_Source
	case "unavailable":
		return {}, .Unavailable
	case "range":
		return {}, .Out_Of_Range
	case "backend":
		return {}, .Backend
	}
	return {}, .Callback
}

@(private = "file")
token_draw :: proc(user: rawptr, request: ^native.Block_Request, token: u64) -> bool {
	c := (^Custom)(user)
	c.tokens += 1
	c.last_token = token
	return native.emit_block_quad(request, request.media.slot, {1, 0, 1, 1})
}

@(private = "file")
registry_open :: proc(t: ^testing.T, r: ^eh.Registry, c: ^Custom) -> bool {
	c.renderer = {user = c, draw = custom_draw}
	return testing.expect_value(t, eh.init(r, context.allocator), eh.Error.None) &&
	       testing.expect_value(t, eh.register(r, "test", &c.renderer), eh.Error.None)
}

@(test)
custom_results :: proc(t: ^testing.T) {
	x := new(Fix)
	defer free(x)
	if !open_dirs(t, x, "custom") {return}
	registry: eh.Registry
	custom: Custom
	if !registry_open(t, &registry, &custom) {return}
	defer testing.expect_value(t, eh.destroy(&registry), eh.Error.None)
	payloads := [?]string{"raster", "token", "context", "spec", "source", "unavailable", "range", "backend", "callback"}
	items: [len(payloads) + 1]rich.Rich_Element
	for p, i in payloads {items[i] = element(u64(i + 1), rich.Custom{kind = "test", payload = p}, 180, 24)}
	items[len(payloads)] = element(20, rich.Custom{kind = "chart"}, 180, 24)
	if !fix_open(t, x, {items = items[:], registry = &registry, tokens = {&custom, token_draw}}) {return}
	defer fix_close(t, x)
	img, ok := settled(t, x)
	if !ok {return}
	_, y, _, _ := slot_of(t, x, 1)
	testing.expectf(t, near(pixel(img, 90, y + 12), 10, 120, 240), "raster %v", pixel(img, 90, y + 12))
	_, y, _, _ = slot_of(t, x, 2)
	testing.expectf(t, near(pixel(img, 90, y + 12), 255, 0, 255), "token %v", pixel(img, 90, y + 12))
	testing.expect_value(t, custom.last_token, u64(42))
	labels := [?]string{"PDF embed needs a host context", "Invalid PDF embed", "Invalid PDF source", "PDF source unavailable",
		"PDF page out of range", "PDF rendering failed", "Element renderer failed"}
	for label, i in labels {
		testing.expectf(t, said(x, u64(i + 3), label), "%s: %v", label, x.lines[:])
	}
	testing.expectf(t, said(x, 20, "Unsupported element: chart"), "%v", x.lines[:])
	// One render for two frames, a second one after refresh.
	_, _, ok = frame(t, x)
	if !ok {return}
	testing.expect_value(t, custom.draws, 1)
	refresh(&x.b, 1)
	_, _, ok = frame(t, x)
	testing.expect_value(t, custom.draws, 2)
}

// One failure of each kind, a good picture and a last line of text.
@(test)
nothing_blanks :: proc(t: ^testing.T) {
	x := new(Fix)
	defer free(x)
	if !open_dirs(t, x, "blanks") {return}
	put(t, x.dir, "cat.png", cat_png())
	put(t, x.dir, "bad.mov", {1})
	outside := put(t, x.other, "out.mov", {1})
	registry: eh.Registry
	custom: Custom
	if !registry_open(t, &registry, &custom) {return}
	defer testing.expect_value(t, eh.destroy(&registry), eh.Error.None)
	items := []rich.Rich_Element {
		element(1, rich.Image{src = "gone.png", alt = "Cat"}, 180, 36),
		element(2, rich.Video{src = "bad.mov"}, 100, 40),
		element(3, rich.Video{src = outside}, 100, 40),
		element(4, rich.Canvas{canvas_id = 9, title = "Nothing"}, 180, 40),
		element(5, rich.Custom{kind = "chart"}, 180, 36),
		element(6, rich.Custom{kind = "test", payload = "backend"}, 180, 36),
		element(7, rich.Image{src = "cat.png", alt = "Cat"}, 40, 40),
	}
	if !fix_open(t, x, {items = items, registry = &registry, tail = "sentinel text"}) {return}
	defer fix_close(t, x)
	img, ok := settled(t, x)
	if !ok {return}
	_, y, _, h := slot_of(t, x, 7)
	testing.expectf(t, near(pixel(img, 10, y + 20), 255, 0, 0), "the good picture %v", pixel(img, 10, y + 20))
	testing.expect(t, dark(img, 0, y + h, WIDTH, min(y + h + 40, HEIGHT)) > 20, "the sentinel line")
	testing.expect(t, said(x, 1, "file not found") && said(x, 2, "unsupported video") && said(x, 6, "PDF rendering failed"))
}

@(test)
allocation_failures :: proc(t: ^testing.T) {
	x := new(Fix)
	defer free(x)
	if !open_dirs(t, x, "faults") {return}
	put(t, x.dir, "cat.png", cat_png())
	put(t, x.dir, "bad.mov", {1})
	registry: eh.Registry
	custom: Custom
	if !registry_open(t, &registry, &custom) {return}
	defer testing.expect_value(t, eh.destroy(&registry), eh.Error.None)
	doc: [1]d.Canvas_Doc
	if !red_canvas(t, &doc[0], 5) {return}
	defer d.canvas_destroy(&doc[0])
	items := []rich.Rich_Element {
		element(1, rich.Image{src = "cat.png", alt = "Cat"}, 40, 40),
		element(2, rich.Image{src = "gone.png", alt = "Cat"}, 180, 36),
		element(3, rich.Video{src = "bad.mov", poster = {present = true, value = "cat.png"}}, 100, 60),
		element(4, rich.Canvas{canvas_id = 5, title = "Sketch"}, 180, 60),
		element(5, rich.Custom{kind = "test", payload = "raster"}, 180, 36),
		element(6, rich.Custom{kind = "chart"}, 180, 36),
	}
	setup := Setup{items = items, registry = &registry}
	if !device_open(t, x) {return}
	defer device_close(t, x)
	if !testing.expect_value(t, dh.host_init(&x.h), dh.Error.None) {return}
	defer dh.host_destroy(&x.h)
	if !bind(t, x, items) {return}
	completed := false
	for n in 1 ..= 2000 {
		x.memory.fail = 0
		if !blocks_open(t, x, setup) || !surface_open(t, x, true, doc[:]) {return}
		x.memory.count, x.memory.fail, x.memory.faulted = 0, n, false
		_, ok := settled(t, x)
		x.memory.fail = 0
		blocks_close(t, x)
		if !ok || testing.failed(t) {
			testing.expectf(t, false, "failed with allocation %d refused", n)
			return
		}
		if !x.memory.faulted {
			completed = true
			break
		}
	}
	testing.expect(t, completed, "a frame without a fault")
}

@(test)
release_orders :: proc(t: ^testing.T) {
	Order :: enum {Replace, Detach, Close}
	Moment :: enum {Image_Load, Probe, Decode, Drain, Unsettled_Drawing}
	for order in Order {
		for moment in Moment {
			release_one(t, order, moment)
			if testing.failed(t) {
				testing.expectf(t, false, "release order %v at %v", order, moment)
				return
			}
		}
	}
	release_one :: proc(t: ^testing.T, order: Order, moment: Moment) {
		x := new(Fix)
		defer free(x)
		if !open_dirs(t, x, "release") {return}
		put(t, x.dir, "cat.png", cat_png())
		if !write_clip(t, fmt.tprintf("%s/clip.mov", x.dir)) {return}
		doc: [1]d.Canvas_Doc
		if !red_canvas(t, &doc[0], 5) {return}
		defer d.canvas_destroy(&doc[0])
		items := []rich.Rich_Element {
			element(1, rich.Image{src = "cat.png", alt = "Cat"}, 40, 40),
			element(2, rich.Video{src = "clip.mov"}, 100, 80),
			element(3, rich.Canvas{canvas_id = 5, title = "Sketch"}, 180, 60),
		}
		source := platform_source() if moment == .Decode || moment == .Drain else mp.Source{}
		x.stub.hold = b32(moment == .Probe)
		tail := strings.repeat("line\n", 60, context.temp_allocator)
		if !fix_open(t, x, {items = items, canvases = doc[:], source = source, tail = tail}) {return}
		closed := false
		defer {
			intrinsics.atomic_store(&x.stub.hold, false)
			if !closed {blocks_close(t, x)}
			dh.host_destroy(&x.h)
			device_close(t, x)
		}
		ok: bool
		seq: u64
		switch moment {
		case .Image_Load:
			_, _, ok = frame(t, x)
			testing.expect(t, stats(&x.b).requests > 0, "a picture is in flight")
		case .Probe:
			_, _, ok = frame(t, x)
			testing.expect_value(t, stats(&x.b).live, 1)
		case .Decode:
			_, ok = settled(t, x)
			_, y, _, h := slot_of(t, x, 2)
			testing.expect(t, press(x, 62, y + h - 10).consumed, "seek")
			p, _ := player_of(&x.b, 2)
			testing.expect(t, p != nil && mp.snapshot(&p.session).phase == .Decoding, "decoding")
		case .Drain:
			// A player that holds a frame texture.
			_, ok = settled(t, x)
			_, y, _, h := slot_of(t, x, 2)
			testing.expect(t, press(x, 62, y + h - 10).consumed, "seek")
			_, ok = settled(t, x)
			testing.expect(t, frame_held(x), "a frame texture")
			testing.expect_value(t, native.surface_scroll(&x.s, 2000), dh.Error.None)
			_, _, ok = frame(t, x)
			testing.expect_value(t, stats(&x.b).draining, 1)
			for &player in x.b.players {testing.expect(t, player.texture == nil, "a disposed player keeps no frame texture")}
		case .Unsettled_Drawing:
			_, ok = settled(t, x)
			_, seq, ok = frame(t, x, settle = false)
			testing.expect(t, stats(&x.b).drawings > 0)
			testing.expect_value(t, native.surface_detach(&x.s), native.Error.Busy)
			testing.expect_value(t, close(&x.b), Error.Busy)
			testing.expect_value(t, native.surface_settle(&x.s, seq, .Completed), rp.Error.None)
		}
		if !ok {return}
		intrinsics.atomic_store(&x.stub.hold, false)
		switch order {
		case .Replace:
			if !bind(t, x, nil, "nothing left") {return}
			_, _, ok = frame(t, x)
			if !ok {return}
		case .Detach:
			testing.expect_value(t, native.surface_detach(&x.s), native.Error.None)
		case .Close:
			blocks_close(t, x)
			closed = true
			return
		}
		for _ in 0 ..< 5000 {
			s := stats(&x.b)
			if s.draining == 0 && s.requests == 0 {break}
			_, _ = turn(x)
			time.sleep(time.Millisecond)
		}
		s := stats(&x.b)
		testing.expectf(t, s.live == 0 && s.draining == 0 && s.textures == 0 && s.drawings == 0 && s.requests == 0, "left over %v", s)
		testing.expect_value(t, s.starts, s.joins)
		testing.expect_value(t, s.uploads, s.released)
	}
}

@(private = "file")
frame_held :: proc(x: ^Fix) -> bool {
	p, _ := player_of(&x.b, 2)
	return p != nil && p.texture != nil
}

@(test)
attach_without_draw :: proc(t: ^testing.T) {
	x := new(Fix)
	defer free(x)
	if !open_dirs(t, x, "attach") {return}
	if !device_open(t, x) {return}
	defer device_close(t, x)
	if !testing.expect_value(t, dh.host_init(&x.h), dh.Error.None) {return}
	defer dh.host_destroy(&x.h)
	if !bind(t, x, {element(1, rich.Canvas{canvas_id = 5, title = "Sketch"}, 180, 60)}) {return}
	if !blocks_open(t, x, {}) {return}
	other: native.Surface
	if !testing.expect_value(t, native.surface_init(&other, &x.h), native.Error.None) {return}
	if !testing.expect_value(t, native.surface_init(&x.s, &x.h), native.Error.None) {return}
	if !testing.expect_value(t, attach(&x.b, &x.s, nil), Error.None) {return}
	testing.expect_value(t, attach(&x.b, &other, nil), Error.Busy)
	testing.expect_value(t, close(&x.b), Error.Busy)
	testing.expect_value(t, native.surface_destroy(&other), native.Error.None)
	testing.expect(t, x.b.attached == &x.s && x.s.blocks.begin != nil, "an unrelated surface changes nothing")
	testing.expect_value(t, native.surface_detach(&x.s), native.Error.None)
	testing.expect(t, x.s.blocks.begin == nil && x.b.attached == nil, "no hooks after detach")
	testing.expect_value(t, attach(&x.b, &x.s, nil), Error.None)
	testing.expect_value(t, close(&x.b), Error.Busy)
	blocks_close(t, x)
}

@(test)
default_source_names_missing_or_plays :: proc(t: ^testing.T) {
	path := os.get_env("EMAKI_REST_MEDIA_MKV", context.temp_allocator)
	if path == "" {return} // Fixture supplied by verify:emaki-rest-media.
	bytes, err := os.read_entire_file_from_path(path, context.temp_allocator)
	if !testing.expect(t, err == nil && len(bytes) > 0) {return}
	x, alloc := new(Fix)
	if !testing.expect(t, alloc == nil && x != nil) {return}
	defer free(x)
	if !open_dirs(t, x, "fallback") {return}
	put(t, x.dir, "clip.mkv", bytes)
	if !fix_open(t, x, {items = {element(3, rich.Video{src = "clip.mkv"}, 100, 80)}, default_source = true}) {return}
	defer fix_close(t, x)
	_, ok := settled(t, x)
	if !ok {return}
	if missing := fb.missing(&x.b.movies); missing != .None {
		testing.expect(t, said(x, 3, mp.error_text(missing)))
		testing.expect_value(t, stats(&x.b).textures, 0)
		return
	}
	if !testing.expect_value(t, stats(&x.b).live, 1) {return}
	_, y, w, h := slot_of(t, x, 3)
	testing.expect(t, press(x, 24 + (w-24)/2, y+h-10).consumed)
	img, ready := settled(t, x)
	if !ready || !testing.expect_value(t, stats(&x.b).textures, 1) {return}
	testing.expectf(t, near(pixel(img, w/2, y+20), 140, 140, 140, 16), "MKV midpoint: %v", pixel(img, w/2, y+20))
}
