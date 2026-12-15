#+build darwin
#+test
package emaki_diagram_watch

// Adapter-level fault injection through the Fs_Hook seam, over real generated files under the
// private TMPDIR: pre-read identity replacement, early EOF, EINTR, hard read errors, short
// chunks, growth, truncation, same-size in-place mutation and read-call budget exhaustion.

import "core:c"
import "core:mem"
import "core:testing"

Fault :: struct {
	path:  string,
	other: string,
	data:  string,
}

fault_of :: proc(counters: ^Fs_Counters) -> ^Fault {return (^Fault)(counters.user)}

// Reads `path` through darwin_read with `hook`; checks descriptor balance and zero leaks.
fault_read_all :: proc(
	t: ^testing.T,
	path: string,
	hook: Fs_Hook,
	f: ^Fault,
) -> (
	st: Read_Status,
	n: int,
	counters: Fs_Counters,
) {
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	a := mem.tracking_allocator(&track)
	counters = Fs_Counters {
		hook = hook,
		user = f,
	}
	bytes: []byte
	bytes, _, st = darwin_read(&counters, path, MAX_FILE_BYTES, a)
	n = len(bytes)
	if bytes != nil {delete(bytes, a)}
	testing.expect_value(t, counters.opens, counters.closes)
	testing.expect_value(t, len(track.allocation_map), 0)
	return
}

hook_replace_before_open :: proc(counters: ^Fs_Counters, op: Fs_Op, fd: c.int, buf: rawptr, n: int) -> (bool, int, c.int) {
	if op == .Pre_Open {
		f := fault_of(counters)
		_ = put_file(f.other, f.data)
		_ = t_rename(cs(f.other), cs(f.path))
	}
	return false, 0, 0
}

@(test)
fault_pre_read_replacement_is_a_changed_identity :: proc(t: ^testing.T) {
	d := dir_make("fault-pre")
	defer dir_destroy(&d)
	path := dir_file(&d, "a.jsonl")
	tmp := dir_file(&d, "a.tmp")
	testing.expect(t, put_file(path, "original"))
	f := Fault {
		path  = path,
		other = tmp,
		data  = "replaced!",
	}
	st, _, counters := fault_read_all(t, path, hook_replace_before_open, &f)
	// The descriptor names the new inode; the lstat before open named the old one.
	testing.expect_value(t, st, Read_Status.Changed)
	testing.expect_value(t, counters.reads, 0)
}

hook_eof :: proc(counters: ^Fs_Counters, op: Fs_Op, fd: c.int, buf: rawptr, n: int) -> (bool, int, c.int) {
	if op == .Read {return true, 0, 0}
	return false, 0, 0
}

hook_intr3 :: proc(counters: ^Fs_Counters, op: Fs_Op, fd: c.int, buf: rawptr, n: int) -> (bool, int, c.int) {
	if op == .Read && counters.calls < 3 {
		counters.calls += 1
		return true, -1, E_INTR
	}
	return false, 0, 0
}

hook_hard_error :: proc(counters: ^Fs_Counters, op: Fs_Op, fd: c.int, buf: rawptr, n: int) -> (bool, int, c.int) {
	if op == .Read {return true, -1, c.int(5)}
	return false, 0, 0
}

hook_three_bytes :: proc(counters: ^Fs_Counters, op: Fs_Op, fd: c.int, buf: rawptr, n: int) -> (bool, int, c.int) {
	if op == .Read && n > 3 {return true, int(sys_read(fd, buf, 3)), 0}
	return false, 0, 0
}

@(test)
fault_short_read_eintr_hard_error_and_chunked_reads :: proc(t: ^testing.T) {
	d := dir_make("fault-short")
	defer dir_destroy(&d)
	path := dir_file(&d, "a.jsonl")
	testing.expect(t, put_file(path, "0123456789"))
	f := Fault {
		path = path,
	}

	st, _, _ := fault_read_all(t, path, hook_eof, &f)
	testing.expect_value(t, st, Read_Status.Short)

	// EINTR is retried and counted against the read budget; the bytes are exact.
	st2, n2, c2 := fault_read_all(t, path, hook_intr3, &f)
	testing.expect_value(t, st2, Read_Status.Ok)
	testing.expect_value(t, n2, 10)
	testing.expect_value(t, c2.reads, 3 + 1 + 1) // three interrupted, the data, the EOF probe

	// A hard read error is not retried.
	st3, _, c3 := fault_read_all(t, path, hook_hard_error, &f)
	testing.expect_value(t, st3, Read_Status.Read)
	testing.expect_value(t, c3.reads, 1)

	// Three-byte short reads still deliver the exact file.
	st4, n4, _ := fault_read_all(t, path, hook_three_bytes, &f)
	testing.expect_value(t, st4, Read_Status.Ok)
	testing.expect_value(t, n4, 10)
}

hook_grow :: proc(counters: ^Fs_Counters, op: Fs_Op, fd: c.int, buf: rawptr, n: int) -> (bool, int, c.int) {
	if op == .Read && counters.calls == 0 {
		counters.calls = 1
		f := fault_of(counters)
		fd2 := sys_open(cs(f.path), T_O_WRONLY | O_CLOEXEC | c.int(0x0008)) // O_APPEND
		if fd2 >= 0 {
			extra := "Z"
			_ = t_write(fd2, raw_data(extra), 1)
			_ = sys_close(fd2)
		}
	}
	return false, 0, 0
}

hook_truncate :: proc(counters: ^Fs_Counters, op: Fs_Op, fd: c.int, buf: rawptr, n: int) -> (bool, int, c.int) {
	if op == .Read && counters.calls == 0 {
		counters.calls = 1
		_ = put_file(fault_of(counters).path, "ab")
	}
	return false, 0, 0
}

hook_mutate_after_read :: proc(counters: ^Fs_Counters, op: Fs_Op, fd: c.int, buf: rawptr, n: int) -> (bool, int, c.int) {
	if op == .Pre_Fstat_After {
		_ = put_file(fault_of(counters).path, "ABCDEFGH")
	}
	return false, 0, 0
}

@(test)
fault_growth_truncation_and_in_place_mutation_during_read :: proc(t: ^testing.T) {
	d := dir_make("fault-grow")
	defer dir_destroy(&d)
	path := dir_file(&d, "a.jsonl")
	f := Fault {
		path = path,
	}

	// Growth after the stat: the EOF probe finds an extra byte.
	testing.expect(t, put_file(path, "abcd"))
	st, _, _ := fault_read_all(t, path, hook_grow, &f)
	testing.expect_value(t, st, Read_Status.Grew)

	// Truncation before the first read: the read hits end of file early.
	testing.expect(t, put_file(path, "abcdefgh"))
	st2, _, _ := fault_read_all(t, path, hook_truncate, &f)
	testing.expect_value(t, st2, Read_Status.Short)

	// Same-size in-place rewrite after the read: the closing identity comparison refuses.
	testing.expect(t, put_file(path, "abcdefgh"))
	st3, _, _ := fault_read_all(t, path, hook_mutate_after_read, &f)
	testing.expect_value(t, st3, Read_Status.Changed)
}

hook_one_byte :: proc(counters: ^Fs_Counters, op: Fs_Op, fd: c.int, buf: rawptr, n: int) -> (bool, int, c.int) {
	if op == .Read {return true, int(sys_read(fd, buf, 1)), 0}
	return false, 0, 0
}

hook_endless_intr :: proc(counters: ^Fs_Counters, op: Fs_Op, fd: c.int, buf: rawptr, n: int) -> (bool, int, c.int) {
	if op == .Read {return true, -1, E_INTR}
	return false, 0, 0
}

@(test)
fault_read_call_budget_is_enforced :: proc(t: ^testing.T) {
	d := dir_make("fault-budget")
	defer dir_destroy(&d)
	path := dir_file(&d, "a.jsonl")
	testing.expect(t, put_file(path, rep("x", MAX_READS_PER_FILE + 20)))
	f := Fault {
		path = path,
	}
	st, _, c1 := fault_read_all(t, path, hook_one_byte, &f)
	testing.expect_value(t, st, Read_Status.Budget)
	testing.expect_value(t, c1.reads, MAX_READS_PER_FILE)

	// An endless stream of EINTR stops at the budget instead of looping.
	st2, _, c2 := fault_read_all(t, path, hook_endless_intr, &f)
	testing.expect_value(t, st2, Read_Status.Budget)
	testing.expect_value(t, c2.reads, MAX_READS_PER_FILE)
}
