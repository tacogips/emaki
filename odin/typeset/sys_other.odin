#+build !darwin
#+private
package typeset

// Targets without a process layer. Every operation reports failure, so a
// request ends as a temporary Unsupported result and never as fake output.

import "base:runtime"

PATH_CAP :: 1024
LIST_CAP :: 64
NAME_CAP :: 48

Read_Error :: enum {
	None,
	Missing,
	Not_Regular,
	Linked,
	Oversized,
	Short,
	Long,
	Oom,
	Transient,
}

Dir_List :: struct {
	count:    int,
	names:    [LIST_CAP][NAME_CAP]u8,
	lens:     [LIST_CAP]int,
	overflow: bool,
	failed:   bool,
}

Entry_Kind :: enum {
	Missing,
	Regular,
	Directory,
	Other,
}

Child :: struct {
	pid:   i32,
	life:  i32, // parent-owned write end, -1 when absent
	owned:     bool,
	reaped:    bool,
	wait:      Wait_Proc,
	wait_data: rawptr,
}

Poll :: enum {
	Running,
	Exited,
	Signaled,
	Failed,
}

pid_for_names :: proc() -> u32 {
	return 0
}

fs_mkdir :: proc(path: string) -> (ok: bool, exists: bool) {
	return false, false
}

fs_write_new :: proc(path: string, data: []u8) -> bool {
	return false
}

fs_read_regular :: proc(path: string, limit: u64, a: runtime.Allocator, faults := Io_Faults{}) -> (data: []u8, err: Read_Error) {
	return nil, .Missing
}

list_name :: proc(l: ^Dir_List, i: int) -> string {
	return string(l.names[i][:l.lens[i]])
}

fs_list :: proc(path: string, l: ^Dir_List, faults := Io_Faults{}) {
	l^ = {}
	l.failed = true
}

fs_kind :: proc(path: string) -> (kind: Entry_Kind, nlink: int, size: u64) {
	return .Missing, 0, 0
}

fs_remove_tree :: proc(path: string, depth := 0, faults := Io_Faults{}) -> bool {
	return false
}

join_into :: proc(buf: ^[PATH_CAP]u8, dir, name: string) -> string {
	return ""
}

proc_spawn :: proc(exe: string, argv, env: []string, cwd: string, a: runtime.Allocator, err_path := "", lifeline := false) -> (child: Child = Child{life = -1}, ok: bool) {
	return Child{life = -1}, false
}

proc_poll :: proc(c: ^Child) -> (state: Poll, code: int) {
	return .Failed, 0
}

proc_kill_reap :: proc(c: ^Child) -> bool {
	return c.reaped
}

fs_real :: proc(path: string, buf: ^[PATH_CAP]u8) -> (real: string, ok: bool) {
	return "", false
}

fs_link :: proc(target, path: string) -> bool {
	return false
}

child_footprint :: proc(pid: i32) -> (bytes: u64, ok: bool) {
	return 0, false
}

unresolved_sweep :: proc() -> int { return 0 }

compiler_admit :: proc(cfg: ^Config, buf: ^[PATH_CAP]u8, a: runtime.Allocator) -> (string, Compiler_Identity, Reason) {
	return "", {}, .Cancelled if cancelled(cfg) else .No_Compiler
}

stop_key :: proc(cfg: ^Config, file: Compiler_Identity, job: Job) -> (Stop_Key, bool) {
	return {}, false
}
