#+build darwin
#+test
package editor_video

// What a movie slot shows when there is no frame: the reason, the title and a poster read
// from disk. Every case runs a real panel through encode_capture and reads the pixels back.

import "base:intrinsics"
import "base:runtime"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:testing"
import "core:time"
import NS "core:sys/darwin/Foundation"
import media "../media_layout"
import mp "../media_playback"
import r "../rich"
import codec "../rich_codec"
import re "../rich_editor"
import rp "../rich_paint"
import typography "../typography"
import f "../page_images/fixtures"
import rf "../../vendor/gekko/gputest/frame"
import gt "../../vendor/gekko/gputest"
import gtext "../../vendor/gekko/text"

// A source that stays in probe until released or cancelled, then refuses the movie.
@(private = "file")
Gate :: struct {
	release: b32,
}

@(private = "file")
gate_probe :: proc(ctx: rawptr, path: string, out: mp.Output, c: ^mp.Cancel) -> (mp.Info, mp.Error) {
	g := (^Gate)(ctx)
	for !bool(intrinsics.atomic_load(&g.release)) && !mp.cancelled(c) {time.sleep(time.Millisecond)}
	return {}, .Unsupported
}

@(private = "file")
gate_open :: proc(ctx: rawptr, path: string, info: mp.Info, start_slot: u64, c: ^mp.Cancel) -> (mp.Stream, mp.Error) {
	return {}, .Open
}

// The host's allocator: counts what stays alive and can be told to fail.
@(private = "file")
Memory :: struct {
	track: mem.Tracking_Allocator,
	fail:  b32,
}

@(private = "file")
memory_proc :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old: rawptr, old_size: int,
                    loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
	m := (^Memory)(data)
	if bool(intrinsics.atomic_load(&m.fail)) && (mode == .Alloc || mode == .Alloc_Non_Zeroed || mode == .Resize || mode == .Resize_Non_Zeroed) {
		return nil, .Out_Of_Memory
	}
	return mem.tracking_allocator_proc(&m.track, mode, size, alignment, old, old_size, loc)
}

@(private = "file")
Screen :: struct {
	fixture: gt.Fixture,
	text:    gtext.Painter,
	painter: rp.Painter,
}

@(private = "file")
screen_init :: proc(t: ^testing.T, s: ^Screen) -> bool {
	if !testing.expect_value(t, gt.init(&s.fixture), gt.Status.Ok) {return false}
	renderer := gt.renderer(&s.fixture)
	if !testing.expect_value(t, gtext.painter_init(&s.text, renderer), gtext.Error.None) {return false}
	return testing.expect_value(t, rp.painter_init(&s.painter, renderer, &s.text, context.allocator), rp.Error.None)
}

@(private = "file")
screen_destroy :: proc(t: ^testing.T, s: ^Screen) {
	testing.expect_value(t, rp.painter_destroy(&s.painter), rp.Error.None)
	gtext.painter_destroy(&s.text)
	testing.expect_value(t, gt.destroy(&s.fixture), gt.Status.Ok)
}

@(private = "file")
Rig :: struct {
	screen:  Screen,
	panel:   re.Panel,
	host:    Host,
	gate:    Gate,
	memory:  Memory,
	logical: [2]f64,
	pixels:  [2]int,
}

@(private = "file")
Options :: struct {
	scale:   f64,
	poster:  string,
	roots:   []string,
	posters: []Preloaded_Poster,
}

@(private = "file")
rig_open :: proc(t: ^testing.T, rig: ^Rig, o: Options) -> bool {
	font, status := typography.named_font("Helvetica")
	if !testing.expect_value(t, status, typography.Status.Ok) {return false}
	style := re.Style{
		font = {size = 16, weight = 400, line_height = 20, family = font},
		font_key = 1, wrap = true, cursor = .Bar, foreground = {0, 0, 0, 1}, caret = {0, 0, 0, 1},
	}
	scale := o.scale if o.scale > 0 else 1
	rig.logical = {640, 480}
	rig.pixels = {int(640 * scale), int(480 * scale)}
	mem.tracking_allocator_init(&rig.memory.track, runtime.heap_allocator())
	if !screen_init(t, &rig.screen) {return false}
	if !testing.expect_value(t, re.init(&rig.panel, "neighbouring text", nil, style), re.Error.None) {return false}
	vp := re.Viewport{
		bounds = {10, 20, 300, 440}, clip = {10, 20, 300, 440}, focused = true,
		metrics = {width = 640, height = 480, pixel_w = rig.pixels.x, pixel_h = rig.pixels.y, scale = scale, revision = 1},
	}
	if !testing.expect_value(t, re.configure(&rig.panel, vp, style).err, re.Error.None) {return false}
	source := mp.Source{ctx = &rig.gate, probe = gate_probe, open = gate_open}
	allocator := runtime.Allocator{memory_proc, &rig.memory}
	if !testing.expect_value(t, attach(&rig.host, &rig.panel, allocator, source, posters = o.posters, poster_roots = o.roots), re.Error.None) {
		return false
	}
	res := re.dispatch(&rig.panel, {kind = .Insert_Element, media = r.Video{src = "/nowhere/movie.mov", poster = {present = o.poster != "", value = o.poster}}})
	if !testing.expect(t, res.changed) {return false}
	if !testing.expect_value(t, re.layout(&rig.panel), re.Error.None) {return false}
	return testing.expect(t, rig.host.residents[0].key.state == .Live && rig.host.residents[0].layout != 0, "one movie resident")
}

// close, the memory it must have returned, then the rest.
@(private = "file")
rig_close :: proc(t: ^testing.T, rig: ^Rig) {
	err := re.Error.Busy
	for _ in 0 ..< 5000 {
		err = close(&rig.host)
		if err != .Busy {break}
		time.sleep(time.Millisecond)
	}
	testing.expect_value(t, err, re.Error.None)
	testing.expectf(t, len(rig.memory.track.allocation_map) == 0, "%d allocations left", len(rig.memory.track.allocation_map))
	for _, entry in rig.memory.track.allocation_map {testing.expectf(t, false, "leaked at %v", entry.location)}
	testing.expect_value(t, len(rig.memory.track.bad_free_array), 0)
	testing.expect_value(t, re.destroy(&rig.panel), re.Error.None)
	screen_destroy(t, &rig.screen)
	mem.tracking_allocator_destroy(&rig.memory.track)
}

// One captured, completed and published frame as RGBA.
@(private = "file")
draw :: proc(t: ^testing.T, rig: ^Rig, screen: ^Screen = nil, loc := #caller_location) -> []u8 {
	s := screen if screen != nil else &rig.screen
	frame: rf.Frame
	if !testing.expect_value(t, rf.begin(&frame, &s.fixture, rig.pixels), gt.Status.Ok, loc) {return nil}
	defer rf.release(&frame)
	painted, generation, serial, err := encode_capture(&rig.host, &s.painter, frame.cmd, frame.pass, rig.logical)
	if !testing.expect_value(t, err, re.Error.None, loc) {return nil}
	token, submitted := rp.submit(&s.painter, painted)
	if !testing.expect_value(t, submitted, rp.Error.None, loc) {return nil}
	done := rf.finish(&frame, true)
	testing.expect_value(t, rp.complete(&s.painter, token), rp.Error.None, loc)
	testing.expect_value(t, finish_capture(&rig.host, serial, painted, true), re.Error.None, loc)
	_ = re.frame_finished(&rig.panel, generation, true)
	if !testing.expect_value(t, done, gt.Status.Ok, loc) {return nil}
	bytes, read := rf.take_rgba(&frame.work, context.temp_allocator)
	testing.expect_value(t, read, gt.Status.Ok, loc)
	return bytes
}

@(private = "file")
pixel :: proc(rig: ^Rig, px: []u8, x, y: f64) -> [3]int {
	scale := f64(rig.pixels.x) / rig.logical.x
	at := 4 * (int(y * scale) * rig.pixels.x + int(x * scale))
	if at < 0 || at + 3 >= len(px) {return {-1, -1, -1}}
	return {int(px[at]), int(px[at + 1]), int(px[at + 2])}
}

// Light pixels, which inside a slot only words make, in a logical box.
@(private = "file")
light :: proc(rig: ^Rig, px: []u8, x, y, w, h: f64) -> (n: int) {
	step := rig.logical.x / f64(rig.pixels.x)
	for yy := y; yy < y + h; yy += step {
		for xx := x; xx < x + w; xx += step {
			p := pixel(rig, px, xx, yy)
			if p.r > 150 && p.g > 150 && p.b > 150 {n += 1}
		}
	}
	return
}

// Words in row k of the caption rows, counted up from the control strip.
@(private = "file")
words :: proc(rig: ^Rig, px: []u8, k: int) -> int {
	b := rig.host.residents[0].request.slot
	return light(rig, px, b.x, b.y + b.height - 20 - 18 * f64(k + 1), min(b.width, 220), 18)
}

@(private = "file")
red_mark :: proc(rig: ^Rig, px: []u8) -> bool {
	b := rig.host.residents[0].request.slot
	p := pixel(rig, px, b.x + 12, b.y + b.height - 20 + 7)
	return p.r > 220 && p.g > 60 && p.g < 120 && p.b > 30 && p.b < 90
}

// Pump the movie alone, so the poster request stays exactly as it is, then let it drain.
@(private = "file")
fail_movie :: proc(t: ^testing.T, rig: ^Rig) -> bool {
	s := &rig.host.residents[0]
	intrinsics.atomic_store(&rig.gate.release, true)
	for _ in 0 ..< 5000 {
		if s.key.state != .Live {break}
		refresh(s, mp.pump(&s.session))
		time.sleep(time.Millisecond)
	}
	for _ in 0 ..< 5000 {
		if !s.initialized && !s.projected {break}
		_, _, _ = turn(&rig.host, false)
		time.sleep(time.Millisecond)
	}
	return testing.expect(t, s.key.state == .Failed && !s.initialized && s.failure == .Unsupported, "the movie fails and drains")
}

@(private = "file")
serve_until_loaded :: proc(t: ^testing.T, rig: ^Rig, loc := #caller_location) -> bool {
	for _ in 0 ..< 5000 {
		if rig.host.residents[0].poster_picture.state != .Loading {break}
		e := service(&rig.host)
		if !testing.expect(t, e == .None || e == .Busy, "service", loc = loc) {return false}
		time.sleep(time.Millisecond)
	}
	return testing.expect(t, rig.host.residents[0].poster_picture.state == .Ready, "the poster loads", loc = loc)
}

// The 2x1 picture: red left and blue right of the centre, matte above and below.
@(private = "file")
poster_shown :: proc(t: ^testing.T, rig: ^Rig, px: []u8, loc := #caller_location) {
	content := content_rect(rig.host.residents[0].request.slot)
	fitted, ok := media.contain({content.x, content.y, content.width, content.height}, 2, 1)
	if !testing.expect(t, ok && fitted.y > content.y + 3, "the fixture leaves a matte above and below", loc = loc) {return}
	middle := fitted.y + fitted.height / 2
	left := pixel(rig, px, fitted.x + fitted.width * 0.25, middle)
	right := pixel(rig, px, fitted.x + fitted.width * 0.75, middle)
	testing.expectf(t, left.r > 200 && left.b < 60, "left of the poster %v", left, loc = loc)
	testing.expectf(t, right.b > 200 && right.r < 60, "right of the poster %v", right, loc = loc)
	for y in ([2]f64{content.y + 1, content.y + content.height - 1}) {
		matte := pixel(rig, px, content.x + content.width - 3, y)
		testing.expectf(t, matte.r < 40 && matte.b < 50, "matte %v", matte, loc = loc)
	}
}

// A private folder beside the test binary: allowed/poster.png, other/poster.png and a link.
@(private = "file")
Folders :: struct {
	root, allowed, poster, outside, link, climbing: string,
}

@(private = "file")
folders_make :: proc(t: ^testing.T, name: string) -> (d: Folders, ok: bool) {
	exe, err := os.get_executable_path(context.temp_allocator)
	if !testing.expect(t, err == nil) {return}
	d.root = fmt.tprintf("%s.%d.%s", exe, os.get_pid(), name)
	d.allowed = fmt.tprintf("%s/allowed", d.root)
	d.poster = fmt.tprintf("%s/poster.png", d.allowed)
	d.outside = fmt.tprintf("%s/other/poster.png", d.root)
	d.link = fmt.tprintf("%s/link.png", d.allowed)
	d.climbing = fmt.tprintf("%s/../other/poster.png", d.allowed)
	bytes := f.png(2, 1, 6, {255, 0, 0, 255, 0, 0, 255, 255}, allocator = context.temp_allocator)
	ok = f.make_dir(d.root) && f.make_dir(d.allowed) && f.make_dir(fmt.tprintf("%s/other", d.root)) &&
	     f.write_file(d.poster, bytes) && f.write_file(d.outside, bytes) && f.make_symlink(d.outside, d.link)
	testing.expect(t, ok, "poster folders")
	return
}

@(private = "file")
folders_remove :: proc(d: Folders) {
	f.remove_file(d.link)
	f.remove_file(d.poster)
	f.remove_file(d.outside)
	f.remove_dir(d.allowed)
	f.remove_dir(fmt.tprintf("%s/other", d.root))
	f.remove_dir(d.root)
}

@(test)
failed_movie_shows_its_reason :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	for scale in ([2]f64{1, 2}) {
		// Probing, with a preloaded picture so no title is due either.
		image := new(Thumbnail, context.temp_allocator)
		image.width, image.height = 1, 1
		image.cells[0] = {0, 80, 0, 255}
		entries := []Preloaded_Poster{{path = "/preloaded", image = image}}
		for posterless in ([2]bool{false, true}) {
			rig: Rig
			if !rig_open(t, &rig, {scale = scale, poster = "" if posterless else "/preloaded", posters = entries}) {return}
			defer rig_close(t, &rig)
			probing := draw(t, &rig)
			if probing == nil {return}
			testing.expect(t, !red_mark(&rig, probing), "no mark while probing")
			if posterless {
				testing.expect(t, words(&rig, probing, 0) > 0, "title while probing")
				testing.expect_value(t, words(&rig, probing, 1), 0)
			} else {
				testing.expect_value(t, words(&rig, probing, 0), 0)
			}
			if !fail_movie(t, &rig) {return}
			testing.expect_value(t, mp.error_text(rig.host.residents[0].failure), "unsupported video")
			prefix, name, reason := caption_words(&rig.host.residents[0], !posterless, true)
			testing.expect_value(t, prefix, "Video unavailable: ")
			testing.expect_value(t, name, "movie.mov")
			testing.expect_value(t, reason, "unsupported video")
			failed := draw(t, &rig)
			if failed == nil {return}
			testing.expectf(t, words(&rig, failed, 0) > 20, "reason at scale %v: %d", scale, words(&rig, failed, 0))
			testing.expect(t, red_mark(&rig, failed), "red mark")
			testing.expectf(t, words(&rig, failed, 1) > 20, "name above the reason: %d", words(&rig, failed, 1))
			testing.expect_value(t, words(&rig, failed, 2), 0)
		}
	}
}

@(test)
poster_loaded_from_path :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	d, made := folders_make(t, "load")
	defer folders_remove(d)
	if !made {return}
	for failing in ([2]bool{false, true}) {
		rig: Rig
		if !rig_open(t, &rig, {poster = d.poster, roots = {d.allowed}}) {return}
		defer rig_close(t, &rig)
		testing.expect(t, needs_turn(&rig.host))
		first := draw(t, &rig)
		if first == nil {return}
		testing.expect(t, words(&rig, first, 0) > 0, "the title until the poster arrives")
		if failing && !fail_movie(t, &rig) {return}
		if !serve_until_loaded(t, &rig) {return}
		loaded := draw(t, &rig)
		if loaded == nil {return}
		poster_shown(t, &rig, loaded)
		if failing {
			testing.expect(t, words(&rig, loaded, 0) > 20 && red_mark(&rig, loaded), "reason with the poster")
		} else {
			testing.expect_value(t, words(&rig, loaded, 0), 0)
		}
	}
	// A preloaded entry for the same path wins and nothing is read.
	image := new(Thumbnail, context.temp_allocator)
	image.width, image.height = 1, 1
	image.cells[0] = {0, 255, 0, 255}
	entries := []Preloaded_Poster{{path = d.poster, image = image}}
	rig: Rig
	if !rig_open(t, &rig, {poster = d.poster, roots = {d.allowed}, posters = entries}) {return}
	defer rig_close(t, &rig)
	testing.expect(t, rig.host.residents[0].thumbnail == image)
	testing.expect(t, rig.host.residents[0].poster_picture.state == .None && !rig.host.loader.open)
}

@(test)
poster_outside_is_not_read :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	d, made := folders_make(t, "outside")
	defer folders_remove(d)
	if !made {return}
	Case :: struct {
		path:  string,
		roots: []string,
	}
	allowed := []string{d.allowed}
	for c in ([4]Case{{d.outside, allowed}, {d.link, allowed}, {d.climbing, allowed}, {d.poster, nil}}) {
		rig: Rig
		if !rig_open(t, &rig, {poster = c.path, roots = c.roots}) {return}
		defer rig_close(t, &rig)
		testing.expectf(t, rig.host.residents[0].poster_picture.state == .None, "%s was accepted", c.path)
		testing.expectf(t, !rig.host.loader.open, "the loader opened for %s", c.path)
		px := draw(t, &rig)
		if px == nil {return}
		testing.expect(t, words(&rig, px, 0) > 0, "title")
	}
}

@(test)
poster_release_orders :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	d, made := folders_make(t, "release")
	defer folders_remove(d)
	if !made {return}
	Order :: enum {Undo, Reload, Retry, Release_Renderer, Close}
	for order in Order {
		for drawn in ([2]bool{false, true}) {
			rig: Rig
			if !rig_open(t, &rig, {poster = d.poster, roots = {d.allowed}}) {return}
			defer rig_close(t, &rig)
			s := &rig.host.residents[0]
			incarnation := s.incarnation
			if order == .Retry && !fail_movie(t, &rig) {return}
			if drawn {
				if !serve_until_loaded(t, &rig) {return}
				px := draw(t, &rig)
				if px == nil {return}
				poster_shown(t, &rig, px)
				testing.expect(t, s.poster_picture.texture != nil)
			} else {
				testing.expect(t, s.poster_picture.state == .Loading)
			}
			switch order {
			case .Undo:
				testing.expect(t, re.dispatch(&rig.panel, {kind = .Key, key = "z", mods = {.Command}}).changed)
				for _ in 0 ..< 5000 {
					if s.key.state == .Free {break}
					_ = service(&rig.host)
					time.sleep(time.Millisecond)
				}
				testing.expect(t, s.key.state == .Free && s.poster_picture.path == "", "drained after undo")
			case .Reload:
				saved: codec.Encoded
				if !testing.expect_value(t, re.save_document(&rig.panel, &saved), re.Error.None) {return}
				defer codec.encoded_destroy(&saved)
				testing.expect_value(t, re.load_document(&rig.panel, codec.json(&saved)), re.Error.None)
				testing.expect_value(t, re.layout(&rig.panel), re.Error.None)
				for _ in 0 ..< 5000 {
					if s.key.state == .Live && s.incarnation != incarnation {break}
					_ = service(&rig.host)
					time.sleep(time.Millisecond)
				}
				testing.expect(t, s.incarnation != incarnation, "a new resident after reload")
			case .Retry:
				b, present := binding(&rig.host, s.key.id)
				if !testing.expect(t, present) {return}
				testing.expect_value(t, retry(&rig.host, b), re.Error.None)
				intrinsics.atomic_store(&rig.gate.release, false)
				for _ in 0 ..< 5000 {
					if s.key.state == .Live && s.incarnation != incarnation {break}
					_ = service(&rig.host)
					time.sleep(time.Millisecond)
				}
				testing.expect(t, s.incarnation != incarnation, "a new resident after retry")
			case .Release_Renderer:
				testing.expect(t, release_renderer(&rig.host, gt.renderer(&rig.screen.fixture)) == .Ok)
				testing.expect(t, s.poster_picture.texture == nil && !rig.host.paint.has_images && !rig.host.paint.has_text)
				second: Screen
				if !screen_init(t, &second) {return}
				defer screen_destroy(t, &second)
				if !serve_until_loaded(t, &rig) {return}
				px := draw(t, &rig, &second)
				if px == nil {return}
				poster_shown(t, &rig, px)
				testing.expect(t, release_renderer(&rig.host, gt.renderer(&second.fixture)) == .Ok)
			case .Close:
			}
		}
	}
}

@(test)
caption_failure_keeps_frame :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	d, made := folders_make(t, "caption")
	defer folders_remove(d)
	if !made {return}
	rig: Rig
	if !rig_open(t, &rig, {poster = d.poster, roots = {d.allowed}}) {return}
	defer rig_close(t, &rig)
	if !fail_movie(t, &rig) {return}
	intrinsics.atomic_store(&rig.memory.fail, true)
	defer intrinsics.atomic_store(&rig.memory.fail, false)
	for _ in 0 ..< 5000 {
		if rig.host.residents[0].poster_picture.state != .Loading {break}
		_ = service(&rig.host)
		time.sleep(time.Millisecond)
	}
	px := draw(t, &rig)
	if px == nil {return}
	testing.expect_value(t, words(&rig, px, 0), 0)
	testing.expect(t, red_mark(&rig, px), "the strip is still drawn")
	// The body text outside the movie slot is still painted.
	b := rig.host.residents[0].request.slot
	dark := 0
	for y := 20.0; y < 460; y += 1 {
		if y >= b.y && y < b.y + b.height {continue}
		for x := 10.0; x < 300; x += 1 {
			if p := pixel(&rig, px, x, y); p.r < 100 && p.g < 100 && p.b < 100 {dark += 1}
		}
	}
	testing.expectf(t, dark > 20, "neighbouring text: %d dark pixels", dark)
}

@(test)
movie_without_a_player_says_why :: proc(t: ^testing.T) {
	NS.scoped_autoreleasepool()
	rig: Rig
	if !rig_open(t, &rig, {}) {return}
	defer rig_close(t, &rig)
	rig.logical, rig.pixels = {640, 1440}, {640, 1440}
	vp := rig.panel.vp
	vp.bounds.height, vp.clip.height = 1400, 1400
	vp.metrics.height, vp.metrics.pixel_h = 1440, 1440
	vp.metrics.revision += 1
	if !testing.expect_value(t, re.configure(&rig.panel, vp, rig.panel.style).err, re.Error.None) {return}
	for src in ([]string{"/two.mov", "/three.mov", "/four.mov", "/five.mov", "relative.mov"}) {
		if !testing.expect(t, re.dispatch(&rig.panel, {kind = .Insert_Element, media = r.Video{src = src}}).changed) {return}
	}
	if !testing.expect_value(t, re.layout(&rig.panel), re.Error.None) {return}
	if !testing.expect_value(t, re.scroll_to_offset(&rig.panel, 0), re.Error.None) {return}
	if !testing.expect_value(t, re.layout(&rig.panel), re.Error.None) {return}
	pixels := draw(t, &rig)
	view, ok := re.view(&rig.panel)
	if !testing.expect(t, ok && len(view.raw_media) == 6 && len(pixels) > 0) {return}
	state := re.state(&rig.panel)
	for i in 4 ..< 6 {
		id := state.content.elements[i].id
		_, has_player := binding(&rig.host, id)
		testing.expect(t, !has_player)
		name, reason, invalid := unbound_words(&rig.host, id, rig.panel.layout_gen)
		if i == 4 {
			testing.expect(t, name == "" && reason == "Video: plays when another leaves the view" && !invalid)
		} else {
			testing.expect(t, name == "relative.mov" && reason == "invalid video path" && invalid)
		}
		for row in view.raw_media {
			if row.id != id {continue}
			box := rp.irect_to_rect(row.rect, {vp.bounds.x, vp.bounds.y})
			y := box.y + box.height - 38
			testing.expectf(t, light(&rig, pixels, box.x, y, box.width, 18) > 20, "movie %d has no words", id)
		}
	}
}
