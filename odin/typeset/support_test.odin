#+test
package typeset

// Shared helpers for the tests that run the real pinned compiler. The path of
// the compiler and a private scratch root are read from a file that check.py
// writes inside its isolated run directory. Nothing is searched for on PATH.

import "base:runtime"
import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"
import m "../markup"

TYPESET_CONFIG :: #config(TYPESET_CONFIG, "")
TYPESET_FIXTURES :: #config(TYPESET_FIXTURES, "tests/typeset/fixtures")

@(private = "file")
g_comp_buf, g_root_buf: [PATH_CAP]u8
@(private = "file")
g_comp, g_root: string

// Loads the compiler and scratch root. A missing configuration fails the test,
// it is never skipped.
real_config :: proc(t: ^testing.T) -> (cfg: Config, ok: bool) {
	if g_comp == "" {
		data, err := os.read_entire_file_from_path(TYPESET_CONFIG, context.allocator)
		if err != nil {
			testing.expectf(t, false, "cannot read the compiler configuration %q", TYPESET_CONFIG)
			return {}, false
		}
		defer delete(data)
		lines := strings.split_lines(string(data))
		defer delete(lines)
		if len(lines) < 2 || len(lines[0]) >= PATH_CAP || len(lines[1]) >= PATH_CAP {
			testing.expect(t, false, "malformed compiler configuration")
			return {}, false
		}
		copy(g_comp_buf[:], lines[0])
		copy(g_root_buf[:], lines[1])
		g_comp = string(g_comp_buf[:len(lines[0])])
		g_root = string(g_root_buf[:len(lines[1])])
	}
	return Config{compiler = g_comp, scratch_root = g_root, identity = 7, generation = 1}, true
}

read_fixture :: proc(name: string) -> string {
	path := strings.concatenate({TYPESET_FIXTURES, "/", name})
	defer delete(path)
	data, err := os.read_entire_file_from_path(path, context.allocator)
	if err != nil {
		return ""
	}
	return string(data)
}

parse_fixture :: proc(t: ^testing.T, name: string, format := m.Format.Djot) -> (doc: m.Document, text: string, ok: bool) {
	text = read_fixture(name)
	if text == "" {
		testing.expectf(t, false, "missing fixture %s", name)
		return {}, "", false
	}
	d, err := m.parse(text, context.allocator, format)
	if err != .None {
		testing.expectf(t, false, "fixture %s: %v", name, err)
		delete(text)
		return {}, "", false
	}
	return d, text, true
}

parse_text :: proc(t: ^testing.T, text: string, format := m.Format.Djot) -> (doc: m.Document, ok: bool) {
	d, err := m.parse(text, context.allocator, format)
	if err != .None {
		testing.expectf(t, false, "%v", err)
		return {}, false
	}
	return d, true
}

Render :: struct {
	res:  m.Result,
	err:  m.Error,
	info: Run_Info,
}

direct :: proc(cfg: ^Config, doc: ^m.Document, idx: int, hooks := Hooks{}) -> Render {
	r: Render
	r.res, r.err = render_with(cfg, hooks, doc, idx, context.allocator, context.allocator, &r.info)
	return r
}

// A rendering must leave no scratch directory, no child and no descriptor.
expect_clean :: proc(t: ^testing.T, cfg: ^Config, before: Stats, loc := #caller_location) {
	l: Dir_List
	fs_list(cfg.scratch_root, &l)
	testing.expectf(t, !l.failed && l.count == 0 && !l.overflow, "scratch residue: %d entries", l.count, loc = loc)
	now := stats_snapshot()
	testing.expect(t, stats_balanced(now), "child, descriptor or directory leaked", loc = loc)
	_ = before
}

// Pixel helpers for the drawing oracle.
Box :: struct {
	x0, y0, x1, y1: int,
	found:          bool,
}

near :: proc(img: Image, x, y, r, g, b, tol: int) -> bool {
	i := (y * img.width + x) * 4
	return abs(int(img.rgba[i]) - r) <= tol && abs(int(img.rgba[i + 1]) - g) <= tol && abs(int(img.rgba[i + 2]) - b) <= tol
}

bbox :: proc(img: Image, r, g, b, tol: int) -> Box {
	box: Box
	for y in 0 ..< img.height {
		for x in 0 ..< img.width {
			if near(img, x, y, r, g, b, tol) {
				if !box.found {
					box = Box{x, y, x, y, true}
				}
				box.x0, box.y0 = min(box.x0, x), min(box.y0, y)
				box.x1, box.y1 = max(box.x1, x), max(box.y1, y)
			}
		}
	}
	return box
}

ink_pixels :: proc(img: Image) -> int {
	n := 0
	for i in 0 ..< img.width * img.height {
		if img.rgba[i * 4] < 128 {
			n += 1
		}
	}
	return n
}

// A scratch allocator that overwrites everything it frees, to expose any
// result that still points into scratch.
poison_proc :: proc(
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
	h := runtime.heap_allocator()
	if mode == .Free && old_memory != nil && old_size > 0 {
		mem.set(old_memory, 0xDD, old_size)
	}
	return h.procedure(h.data, mode, size, alignment, old_memory, old_size, loc)
}

poison_allocator :: proc() -> runtime.Allocator {
	return runtime.Allocator{procedure = poison_proc}
}

stats_delta :: proc(before, after: Stats) -> Stats {
	return Stats {
		launches = after.launches - before.launches,
		launch_fails = after.launch_fails - before.launch_fails,
		reaped = after.reaped - before.reaped,
		killed = after.killed - before.killed,
		fds_opened = after.fds_opened - before.fds_opened,
		fds_closed = after.fds_closed - before.fds_closed,
		dirs_made = after.dirs_made - before.dirs_made,
		dirs_removed = after.dirs_removed - before.dirs_removed,
		published = after.published - before.published,
		injected = after.injected - before.injected,
	}
}

// The provider reads the cancel flag, the deadline and a failed wait only while
// its child runs, and a signal reaches only a child that has not exited. A loaded
// machine can poll after the real compiler has finished a small page, so those
// cases run this child, which cannot finish first. `name` keeps tests apart. The
// file is a sibling of the scratch root, which must stay empty.
stall_compiler :: proc(t: ^testing.T, cfg: Config, name: string) -> (path: string, ok: bool) {
	path = strings.concatenate({cfg.scratch_root, "-stall-", name})
	script := "#!/bin/sh\nexec /bin/sleep 30\n"
	perm := os.Permissions_Read_All + {.Write_User, .Execute_User}
	if err := os.write_entire_file(path, script, perm); err != nil {
		testing.expectf(t, false, "cannot write %q: %v", path, err)
		delete(path)
		return "", false
	}
	return path, true
}

remove_stall :: proc(path: string) {
	os.remove(path)
	delete(path)
}

page_png :: proc(res: ^m.Result, i: int) -> []u8 {
	v := m.view(res)
	return v.pages[i].png
}
