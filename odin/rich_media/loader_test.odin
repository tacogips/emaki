#+build darwin
#+test
package rich_media

// The real loader thread on real files. Waits are for loader states, with a generous bound.

import "core:fmt"
import "core:os"
import "core:strings"
import "core:testing"
import "core:time"
import p "core:sys/posix"
import page "../page"
import pf "../page_images/fixtures"
import ri "../rich_images"

@(private = "file")
DEADLINE :: 60 * time.Second

@(private = "file")
scratch :: proc(t: ^testing.T, name: string) -> (string, bool) {
	root := pf.env("TMPDIR")
	if root == "" {root = "/tmp"}
	dir := fmt.aprintf("%s/rich-media-%s-%d", root, name, p.getpid())
	return dir, testing.expect(t, pf.make_dir(dir))
}

@(private = "file")
wait_result :: proc(t: ^testing.T, l: ^Loader, path: string, limit := DEADLINE) -> (picture: ri.Picture) {
	s := source(l)
	start := time.tick_now()
	for {
		picture = s.poll(s.user, path)
		if picture.state != .Loading {return}
		if time.tick_since(start) > limit {
			testing.expectf(t, false, "no result for %s", path)
			return
		}
		time.sleep(time.Millisecond)
	}
}

@(private = "file")
expect_reason :: proc(t: ^testing.T, l: ^Loader, path: string, want: ri.Reason) {
	picture := wait_result(t, l, path)
	testing.expectf(t, picture.state == .Failed && picture.reason == want, "%s: %v %v, want %v", path, picture.state, picture.reason, want)
	page.bitmap_destroy(&picture.bitmap)
}

@(test)
reasons :: proc(t: ^testing.T) {
	if p.getuid() == 0 {
		testing.fail_now(t, "rich_media.reasons cannot run as root: root can read a mode 0 file")
	}
	dir, ok := scratch(t, "reasons")
	defer delete(dir)
	if !ok {return}
	defer pf.remove_dir(dir)
	l: Loader
	if !testing.expect(t, open(&l, context.allocator)) {return}
	defer close(&l)
	missing := fmt.tprintf("%s/missing.png", dir)
	fifo := fmt.tprintf("%s/fifo", dir)
	sparse := fmt.tprintf("%s/sparse.png", dir)
	locked := fmt.tprintf("%s/locked.png", dir)
	words := fmt.tprintf("%s/notes.txt", dir)
	sub := fmt.tprintf("%s/sub", dir)
	testing.expect(t, pf.make_fifo(fifo))
	testing.expect(t, pf.make_dir(sub))
	testing.expect(t, pf.write_file(words, transmute([]u8)string("not a picture")))
	testing.expect(t, pf.write_file(locked, transmute([]u8)string("secret")))
	testing.expect(t, pf.write_file(sparse, nil))
	csparse, serr := strings.clone_to_cstring(sparse, context.temp_allocator)
	clocked, lerr := strings.clone_to_cstring(locked, context.temp_allocator)
	if !testing.expect(t, serr == nil && lerr == nil) {return}
	testing.expect(t, p.truncate(csparse, MAX_ENCODED + 1) == .OK)
	testing.expect(t, p.chmod(clocked, {}) == .OK)
	defer {
		_ = os.remove(fifo)
		_ = os.remove(sparse)
		_ = os.remove(locked)
		_ = os.remove(words)
		_ = os.remove(sub)
	}
	expect_reason(t, &l, missing, .Not_Found)
	expect_reason(t, &l, sub, .Not_A_File)
	expect_reason(t, &l, fifo, .Not_A_File)
	expect_reason(t, &l, sparse, .Too_Large)
	expect_reason(t, &l, locked, .Unreadable)
	expect_reason(t, &l, words, .Not_An_Image)
}

@(test)
picture_is_bounded :: proc(t: ^testing.T) {
	dir, ok := scratch(t, "bounded")
	defer delete(dir)
	if !ok {return}
	defer pf.remove_dir(dir)
	l: Loader
	if !testing.expect(t, open(&l, context.allocator)) {return}
	defer close(&l)
	path := fmt.tprintf("%s/wide.png", dir)
	data := pf.png_solid(1600, 400, 200, 10, 10, 255)
	defer delete(data)
	testing.expect(t, pf.write_file(path, data))
	defer os.remove(path)
	picture := wait_result(t, &l, path)
	defer page.bitmap_destroy(&picture.bitmap)
	testing.expect_value(t, picture.state, ri.Picture_State.Ready)
	testing.expect_value(t, picture.bitmap.width, u32(800))
	testing.expect_value(t, picture.bitmap.height, u32(200))
}

@(private = "file")
large_pictures :: proc(t: ^testing.T, dir: string, count: int) -> []string {
	data := pf.png_solid(EDGE, EDGE, 10, 200, 10, 255)
	defer delete(data)
	paths := make([]string, count)
	for &path, i in paths {
		path = fmt.aprintf("%s/p%d.png", dir, i)
		testing.expect(t, pf.write_file(path, data))
	}
	return paths
}

@(private = "file")
remove_all :: proc(paths: []string) {
	for path in paths {
		_ = os.remove(path)
		delete(path)
	}
	delete(paths)
}

@(test)
unwanted_results_do_not_stall :: proc(t: ^testing.T) {
	dir, ok := scratch(t, "unwanted")
	defer delete(dir)
	if !ok {return}
	defer pf.remove_dir(dir)
	paths := large_pictures(t, dir, 7)
	defer remove_all(paths)
	l: Loader
	if !testing.expect(t, open(&l, context.allocator)) {return}
	defer close(&l)
	s := source(&l)
	for path in paths[:6] {_ = s.poll(s.user, path)}
	// Four full pictures fill the ready budget.
	start := time.tick_now()
	for counts(&l).ready < 4 && time.tick_since(start) < DEADLINE {time.sleep(time.Millisecond)}
	testing.expect_value(t, counts(&l).ready, 4)
	for path in paths[:6] {s.drop(s.user, path)}
	seventh := wait_result(t, &l, paths[6], 20 * time.Second)
	testing.expectf(t, seventh.state == .Ready, "the seventh picture never became Ready")
	page.bitmap_destroy(&seventh.bitmap)
}

@(test)
close_while_loading :: proc(t: ^testing.T) {
	dir, ok := scratch(t, "closing")
	defer delete(dir)
	if !ok {return}
	defer pf.remove_dir(dir)
	paths := large_pictures(t, dir, 3)
	defer remove_all(paths)
	for _ in 0 ..< 4 {
		l: Loader
		if !testing.expect(t, open(&l, context.allocator)) {return}
		s := source(&l)
		for path in paths {_ = s.poll(s.user, path)}
		close(&l)
		close(&l) // repeatable
		testing.expect(t, !pending(&l))
	}
}
