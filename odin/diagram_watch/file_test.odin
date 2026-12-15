#+build darwin
#+test
package emaki_diagram_watch

// The real Darwin adapter over generated fixtures in a private directory under TMPDIR: ordinary
// edits, atomic replacement, deletion, symlinks, FIFOs, directories, size limits and descriptor
// accounting. The fixture directory is created and removed by each test.

import catalog "../diagram_catalog"
import "core:c"
import "core:fmt"
import "core:mem"
import "core:os"
import "core:strings"
import "core:testing"

foreign import libc_t "system:System"

@(default_calling_convention = "c")
foreign libc_t {
	@(link_name = "write")
	t_write :: proc(fd: c.int, buf: rawptr, n: c.size_t) -> c.ssize_t ---
	@(link_name = "unlink")
	t_unlink :: proc(path: cstring) -> c.int ---
	@(link_name = "rmdir")
	t_rmdir :: proc(path: cstring) -> c.int ---
	@(link_name = "mkdir")
	t_mkdir :: proc(path: cstring, mode: u16) -> c.int ---
	@(link_name = "rename")
	t_rename :: proc(from: cstring, to: cstring) -> c.int ---
	@(link_name = "symlink")
	t_symlink :: proc(target: cstring, linkpath: cstring) -> c.int ---
	@(link_name = "mkfifo")
	t_mkfifo :: proc(path: cstring, mode: u16) -> c.int ---
	@(link_name = "getpid")
	t_getpid :: proc() -> c.int ---
}

T_O_WRONLY :: c.int(0x0001)
T_O_CREAT :: c.int(0x0200)
T_O_TRUNC :: c.int(0x0400)

Dir :: struct {
	path:  string,
	names: [dynamic]string, // everything created, removed on destroy
}

dir_make :: proc(name: string) -> Dir {
	// AGENTS.md: fixtures live under the private run directory named by TMPDIR.
	base := strings.trim_right(os.get_env("TMPDIR", context.temp_allocator), "/")
	if len(base) == 0 {base = "/tmp"}
	path := fmt.tprintf("%s/diagram-watch-%s-%d", base, name, int(t_getpid()))
	d := Dir {
		path  = path,
		names = make([dynamic]string, 0, 8, context.temp_allocator),
	}
	_ = t_mkdir(cs(path), 0o755)
	return d
}

cs :: proc(s: string) -> cstring {
	c2, _ := strings.clone_to_cstring(s, context.temp_allocator)
	return c2
}

dir_file :: proc(d: ^Dir, name: string) -> string {
	append(&d.names, name)
	return fmt.tprintf("%s/%s", d.path, name)
}

dir_destroy :: proc(d: ^Dir) {
	for name in d.names {
		_ = t_unlink(cs(fmt.tprintf("%s/%s", d.path, name)))
	}
	_ = t_rmdir(cs(d.path))
}

put_file :: proc(path: string, data: string) -> bool {
	fd := sys_open(cs(path), T_O_WRONLY | T_O_CREAT | T_O_TRUNC | O_CLOEXEC, c.int(0o644))
	if fd < 0 {return false}
	off := 0
	ok := true
	for off < len(data) {
		n := t_write(fd, raw_data(data[off:]), c.size_t(int(len(data)) - off))
		if n <= 0 {
			ok = false
			break
		}
		off += int(n)
	}
	return sys_close(fd) == 0 && ok
}

@(test)
real_reader_reads_exact_bytes_and_balances_descriptors :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	a := mem.tracking_allocator(&track)
	d := dir_make("reader")
	defer dir_destroy(&d)
	counters: Fs_Counters

	good := dir_file(&d, "good.jsonl")
	testing.expect(t, put_file(good, "hello\nworld"))
	bytes, id, st := darwin_read(&counters, good, MAX_FILE_BYTES, a)
	testing.expect_value(t, st, Read_Status.Ok)
	testing.expect_value(t, string(bytes), "hello\nworld")
	testing.expect_value(t, id.size, i64(11))
	delete(bytes, a)

	empty := dir_file(&d, "empty.jsonl")
	testing.expect(t, put_file(empty, ""))
	bytes, id, st = darwin_read(&counters, empty, MAX_FILE_BYTES, a)
	testing.expect_value(t, st, Read_Status.Ok)
	testing.expect(t, bytes == nil)

	// Exactly at the limit is fine, one byte over is refused before any allocation.
	limit := dir_file(&d, "limit.jsonl")
	testing.expect(t, put_file(limit, "12345678"))
	bytes, _, st = darwin_read(&counters, limit, 8, a)
	testing.expect_value(t, st, Read_Status.Ok)
	delete(bytes, a)
	allocs := len(track.allocation_map)
	bytes, _, st = darwin_read(&counters, limit, 7, a)
	testing.expect_value(t, st, Read_Status.Too_Large)
	testing.expect(t, bytes == nil)
	testing.expect_value(t, len(track.allocation_map), allocs)

	_, _, st = darwin_read(&counters, dir_file(&d, "absent.jsonl"), MAX_FILE_BYTES, a)
	testing.expect_value(t, st, Read_Status.Missing)

	link := dir_file(&d, "link.jsonl")
	testing.expect_value(t, t_symlink(cs("good.jsonl"), cs(link)), 0)
	_, _, st = darwin_read(&counters, link, MAX_FILE_BYTES, a)
	testing.expect_value(t, st, Read_Status.Symlink)

	fifo := dir_file(&d, "fifo.jsonl")
	testing.expect_value(t, t_mkfifo(cs(fifo), 0o644), 0)
	_, _, st = darwin_read(&counters, fifo, MAX_FILE_BYTES, a)
	testing.expect_value(t, st, Read_Status.Not_Regular)

	_, _, st = darwin_read(&counters, d.path, MAX_FILE_BYTES, a) // a directory
	testing.expect_value(t, st, Read_Status.Not_Regular)

	_, _, st = darwin_read(&counters, "", MAX_FILE_BYTES, a)
	testing.expect_value(t, st, Read_Status.Invalid_Path)
	_, _, st = darwin_read(&counters, "a\x00b", MAX_FILE_BYTES, a)
	testing.expect_value(t, st, Read_Status.Invalid_Path)

	// Every opened descriptor was closed exactly once and every read call stayed inside budget.
	testing.expect_value(t, counters.opens, counters.closes)
	testing.expect(t, counters.opens >= 4)
	testing.expect_value(t, len(track.allocation_map), 0)
}

@(test)
real_reader_allocation_failure_closes_the_descriptor :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	q: Quota
	quota_init(&q, mem.tracking_allocator(&track), 64) // too small for the file
	d := dir_make("quota")
	defer dir_destroy(&d)
	counters: Fs_Counters
	path := dir_file(&d, "a.jsonl")
	testing.expect(t, put_file(path, rep("x", 100)))
	bytes, _, st := darwin_read(&counters, path, MAX_FILE_BYTES, quota_allocator(&q))
	testing.expect_value(t, st, Read_Status.Allocation)
	testing.expect(t, bytes == nil)
	testing.expect_value(t, counters.opens, 1)
	testing.expect_value(t, counters.closes, 1)
	testing.expect_value(t, q.used, u64(0))
}

@(test)
real_files_edit_replace_delete_and_restore_through_the_watcher :: proc(t: ^testing.T) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	a := mem.tracking_allocator(&track)
	base: catalog.Load_Result
	testing.expect(t, catalog.load_builtin(&base, a))
	d := dir_make("watch")
	defer dir_destroy(&d)
	counters: Fs_Counters
	path := dir_file(&d, "lib.jsonl")
	tmp := dir_file(&d, "lib.tmp")
	original := shape_line("custom/rect")
	testing.expect(t, put_file(path, original))

	w: Watcher
	paths := []string{path}
	testing.expect_value(t, watcher_init(&w, a, darwin_reader(&counters), paths, &base.catalog), Init_Status.Ok)
	testing.expect_value(t, step(&w, 0), Poll.Proposal)
	testing.expect_value(t, catalog.catalog_len(active_catalog(&w)), 12)
	testing.expect_value(t, step(&w, 0), Poll.Unchanged)

	// Ordinary in-place edit.
	testing.expect(t, put_file(path, shape_line("custom/updated")))
	testing.expect_value(t, step(&w, 0), Poll.Proposal)
	testing.expect(t, has_id(active_catalog(&w), "custom/updated"))

	// Atomic replacement by rename with different bytes.
	testing.expect(t, put_file(tmp, shape_line("custom/swapped")))
	testing.expect_value(t, t_rename(cs(tmp), cs(path)), 0)
	testing.expect_value(t, step(&w, 0), Poll.Proposal)
	testing.expect(t, has_id(active_catalog(&w), "custom/swapped"))

	// Atomic replacement with identical bytes publishes nothing.
	testing.expect(t, put_file(tmp, shape_line("custom/swapped")))
	testing.expect_value(t, t_rename(cs(tmp), cs(path)), 0)
	parses := w.stats.parses
	testing.expect_value(t, step(&w, 0), Poll.Unchanged)
	testing.expect_value(t, w.stats.parses, parses)

	// Deletion keeps the catalog, then a symlink is refused, then restoration works.
	testing.expect_value(t, t_unlink(cs(path)), 0)
	testing.expect_value(t, step(&w, 0), Poll.Failed)
	testing.expect(t, has_id(active_catalog(&w), "custom/swapped"))
	testing.expect(t, strings.contains(diag_string(&w.diag), "file not found"))
	testing.expect(t, put_file(tmp, original))
	testing.expect_value(t, t_symlink(cs("lib.tmp"), cs(path)), 0)
	testing.expect_value(t, step(&w, 0), Poll.Failed)
	testing.expect(t, strings.contains(diag_string(&w.diag), "symbolic link refused"))
	testing.expect_value(t, t_unlink(cs(path)), 0)
	testing.expect(t, put_file(path, original))
	testing.expect_value(t, step(&w, 0), Poll.Proposal)
	testing.expect(t, has_id(active_catalog(&w), "custom/rect"))

	// Two real passes per proposal; every descriptor balanced.
	testing.expect_value(t, counters.opens, counters.closes)
	watcher_destroy(&w)
	testing.expect_value(t, w.q.live, 0)
	catalog.load_result_destroy(&base)
	testing.expect_value(t, len(track.allocation_map), 0)
	_ = t_unlink(cs(tmp))
}

step :: proc(w: ^Watcher, gen: u64) -> Poll {
	res := observe(w, gen)
	if res == .Proposal {
		if verify(w) && accept(w) {
			retire(w)
		} else {
			reject(w, .Transient, .None, 0, 0, "", gen)
		}
	}
	return res
}
