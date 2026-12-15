// reader.odin: the injected file reader contract.
//
// The watcher decides what to read and what the bytes mean. A Reader performs one complete,
// guarded read of one path (open, identity checks, bounded read, close) and hands back the exact
// bytes, so tests can script faults and races without touching the decision code. The Darwin
// adapter in reader_darwin.odin implements the real syscall protocol.
package emaki_diagram_watch

import "core:mem"

Read_Status :: enum u8 {
	Ok,
	Missing, // the path does not exist
	Not_Regular, // directory, FIFO, socket, device
	Symlink, // the final component is a symbolic link
	Too_Large, // over the per-file or the remaining aggregate limit
	Open,
	Stat,
	Read,
	Short, // early end of file
	Grew, // data beyond the stat size
	Changed, // device, inode, size, mtime or ctime changed during the read
	Close,
	Budget, // read-call budget exhausted
	Allocation,
	Invalid_Path,
}

// Identity and time stamps compared before and after a read and between the two passes.
Ident :: struct {
	dev:      i64,
	ino:      u64,
	size:     i64,
	mtime_s:  i64,
	mtime_ns: i64,
	ctime_s:  i64,
	ctime_ns: i64,
}

// Reads at most `limit` bytes. Bytes are allocated from `a` only on Ok and only when the file is
// nonempty (an empty file yields a nil slice). Nothing is retained on any failure.
Read_Proc :: #type proc(data: rawptr, path: string, limit: u64, a: mem.Allocator) -> (bytes: []byte, id: Ident, st: Read_Status)

// A path-only identity probe for the final verification sweep. May be nil.
Stat_Proc :: #type proc(data: rawptr, path: string) -> (id: Ident, st: Read_Status)

Reader :: struct {
	data: rawptr,
	read: Read_Proc,
	stat: Stat_Proc,
}

read_status_text :: proc "contextless" (st: Read_Status) -> string {
	switch st {
	case .Ok:
		return "ok"
	case .Missing:
		return "file not found"
	case .Not_Regular:
		return "not a regular file"
	case .Symlink:
		return "symbolic link refused"
	case .Too_Large:
		return "file too large"
	case .Open:
		return "cannot open"
	case .Stat:
		return "cannot stat"
	case .Read:
		return "read failed"
	case .Short:
		return "file shrank while reading"
	case .Grew:
		return "file grew while reading"
	case .Changed:
		return "file changed while reading"
	case .Close:
		return "close failed"
	case .Budget:
		return "read budget exhausted"
	case .Allocation:
		return "out of memory"
	case .Invalid_Path:
		return "invalid path"
	}
	return "unknown"
}

// Transient statuses are never cached: the next due tick retries even with identical bytes.
read_status_transient :: proc "contextless" (st: Read_Status) -> bool {
	switch st {
	case .Ok:
		return false
	case .Missing, .Not_Regular, .Symlink, .Too_Large, .Invalid_Path:
		return false
	case .Open, .Stat, .Read, .Short, .Grew, .Changed, .Close, .Budget, .Allocation:
		return true
	}
	return true
}
