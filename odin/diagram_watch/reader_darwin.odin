#+build darwin
package emaki_diagram_watch

// The Darwin file adapter. Descriptors never outlive one read call. Each call: lstat the path,
// open it anew (read-only, nonblocking, close-on-exec, never following the final symlink),
// fstat the descriptor, require a regular file whose full identity (device, inode, size, mtime, ctime) matches the path, read
// exactly the checked length in chunks of at most READ_CHUNK with at most MAX_READS_PER_FILE
// read calls (short reads, EINTR and the EOF probe included), probe for growth, compare the
// descriptor and path identity again, and close exactly once on every exit.

import "core:c"
import "core:mem"

foreign import libc "system:System"

O_RDONLY :: c.int(0x0000)
O_NONBLOCK :: c.int(0x0004)
O_NOFOLLOW :: c.int(0x0100)
O_CLOEXEC :: c.int(0x1000000)
E_NOENT :: c.int(2)
E_INTR :: c.int(4)
E_LOOP :: c.int(62)
S_IFMT :: u16(0o170000)
S_IFREG :: u16(0o100000)
S_IFLNK :: u16(0o120000)

Timespec :: struct {
	sec:  c.long,
	nsec: c.long,
}

// Darwin `struct stat` with 64-bit inodes.
Stat :: struct {
	dev:     i32,
	mode:    u16,
	nlink:   u16,
	ino:     u64,
	uid:     u32,
	gid:     u32,
	rdev:    i32,
	atim:    Timespec,
	mtim:    Timespec,
	ctim:    Timespec,
	btim:    Timespec,
	size:    i64,
	blocks:  i64,
	blksize: i32,
	flags:   u32,
	gen:     u32,
	lspare:  i32,
	qspare:  [2]i64,
}
#assert(size_of(Stat) == 144)

when ODIN_ARCH == .amd64 {
	FSTAT_SYMBOL :: "fstat$INODE64"
	LSTAT_SYMBOL :: "lstat$INODE64"
} else {
	FSTAT_SYMBOL :: "fstat"
	LSTAT_SYMBOL :: "lstat"
}

@(default_calling_convention = "c")
foreign libc {
	@(link_name = "open")
	sys_open :: proc(path: cstring, flags: c.int, #c_vararg args: ..any) -> c.int ---
	@(link_name = "close")
	sys_close :: proc(fd: c.int) -> c.int ---
	@(link_name = "read")
	sys_read :: proc(fd: c.int, buf: rawptr, n: c.size_t) -> c.ssize_t ---
	@(link_name = FSTAT_SYMBOL)
	sys_fstat :: proc(fd: c.int, st: ^Stat) -> c.int ---
	@(link_name = LSTAT_SYMBOL)
	sys_lstat :: proc(path: cstring, st: ^Stat) -> c.int ---
	@(link_name = "__error")
	sys_errno :: proc() -> ^c.int ---
}

// The test seam: a hook sees each adapter step before its syscall. For .Read it may take over
// the call (handled = true) and return the byte count, or -1 with `err` as errno. For the other
// operations the return value is ignored, so a test can mutate the real file at exactly that point.
Fs_Op :: enum u8 {
	Pre_Open, // after the path lstat, before open
	Read, // before each read call of the data or the EOF probe
	Pre_Fstat_After, // after the reads, before the closing identity comparison
}

Fs_Hook :: #type proc(
	counters: ^Fs_Counters,
	op: Fs_Op,
	fd: c.int,
	buf: rawptr,
	n: int,
) -> (
	handled: bool,
	ret: int,
	err: c.int,
)

// Counters the tests inspect. Pass a pointer as the Reader data, or nil.
Fs_Counters :: struct {
	opens:  int,
	closes: int,
	reads:  int,
	hook:   Fs_Hook, // nil in production
	calls:  int, // per-test hook state
	user:   rawptr,
}

@(private = "file")
sys_read_hooked :: proc(counters: ^Fs_Counters, fd: c.int, buf: rawptr, n: c.size_t) -> c.ssize_t {
	if counters != nil && counters.hook != nil {
		handled, ret, err := counters.hook(counters, .Read, fd, buf, int(n))
		if handled {
			if ret < 0 {sys_errno()^ = err}
			return c.ssize_t(ret)
		}
	}
	return sys_read(fd, buf, n)
}

@(private = "file")
ident_of :: proc(s: ^Stat) -> Ident {
	return Ident {
		dev = i64(s.dev),
		ino = s.ino,
		size = s.size,
		mtime_s = i64(s.mtim.sec),
		mtime_ns = i64(s.mtim.nsec),
		ctime_s = i64(s.ctim.sec),
		ctime_ns = i64(s.ctim.nsec),
	}
}

@(private = "file")
classify :: proc(s: ^Stat) -> Read_Status {
	switch s.mode & S_IFMT {
	case S_IFREG:
		return .Ok
	case S_IFLNK:
		return .Symlink
	}
	return .Not_Regular
}

@(private = "file")
read_open_fd :: proc(
	fd: c.int,
	cpath: cstring,
	before: ^Stat,
	limit: u64,
	a: mem.Allocator,
	counters: ^Fs_Counters,
) -> (
	bytes: []byte,
	id: Ident,
	st: Read_Status,
) {
	fs: Stat
	if sys_fstat(fd, &fs) != 0 {return nil, {}, .Stat}
	if cls := classify(&fs); cls != .Ok {return nil, {}, cls}
	if ident_of(&fs) != ident_of(before) {return nil, {}, .Changed}
	if !size_admit(fs.size, 0, limit, limit) {return nil, {}, .Too_Large}
	size := int(fs.size)
	buf: []byte
	if size > 0 {
		made, err := make([]byte, size, a)
		if err != nil {return nil, {}, .Allocation}
		buf = made
	}
	reads := 0
	got := 0
	result := Read_Status.Ok
	for got < size && result == .Ok {
		if reads >= MAX_READS_PER_FILE {
			result = .Budget
			break
		}
		want := min(size - got, READ_CHUNK)
		n := sys_read_hooked(counters, fd, &buf[got], c.size_t(want))
		reads += 1
		if counters != nil {counters.reads += 1}
		switch {
		case n < 0:
			if sys_errno()^ != E_INTR {result = .Read}
		case n == 0:
			result = .Short
		case:
			got += int(n)
		}
	}
	if result == .Ok {
		// EOF probe: any further byte means the file grew past its stat size.
		probe: [1]u8
		probing := true
		for probing {
			if reads >= MAX_READS_PER_FILE {
				result = .Budget
				break
			}
			n := sys_read_hooked(counters, fd, &probe[0], 1)
			reads += 1
			if counters != nil {counters.reads += 1}
			switch {
			case n < 0:
				if sys_errno()^ != E_INTR {
					result = .Read
					probing = false
				}
			case n == 0:
				probing = false
			case:
				result = .Grew
				probing = false
			}
		}
	}
	if result == .Ok {
		if counters != nil && counters.hook != nil {_, _, _ = counters.hook(counters, .Pre_Fstat_After, fd, nil, 0)}
		after: Stat
		path_after: Stat
		if sys_fstat(fd, &after) != 0 || sys_lstat(cpath, &path_after) != 0 {
			result = .Stat
		} else if ident_of(&after) != ident_of(&fs) || ident_of(&path_after) != ident_of(&fs) {
			result = .Changed
		}
	}
	if result != .Ok {
		if buf != nil {delete(buf, a)}
		return nil, {}, result
	}
	return buf, ident_of(&fs), .Ok
}

// The Read_Proc of the real file system. `data` is nil or a ^Fs_Counters.
darwin_read :: proc(data: rawptr, path: string, limit: u64, a: mem.Allocator) -> (bytes: []byte, id: Ident, st: Read_Status) {
	counters := (^Fs_Counters)(data)
	if len(path) == 0 || len(path) > MAX_PATH_BYTES {return nil, {}, .Invalid_Path}
	name: [MAX_PATH_BYTES + 1]u8
	for i in 0 ..< len(path) {
		if path[i] == 0 {return nil, {}, .Invalid_Path}
		name[i] = path[i]
	}
	cpath := cstring(&name[0])

	before: Stat
	if sys_lstat(cpath, &before) != 0 {
		if sys_errno()^ == E_NOENT {return nil, {}, .Missing}
		return nil, {}, .Stat
	}
	if cls := classify(&before); cls != .Ok {return nil, {}, cls}

	if counters != nil && counters.hook != nil {_, _, _ = counters.hook(counters, .Pre_Open, -1, nil, 0)}
	fd := sys_open(cpath, O_RDONLY | O_NONBLOCK | O_NOFOLLOW | O_CLOEXEC)
	if fd < 0 {
		switch sys_errno()^ {
		case E_NOENT:
			return nil, {}, .Missing
		case E_LOOP:
			return nil, {}, .Symlink
		}
		return nil, {}, .Open
	}
	if counters != nil {counters.opens += 1}
	bytes, id, st = read_open_fd(fd, cpath, &before, limit, a, counters)
	closed := sys_close(fd)
	if counters != nil {counters.closes += 1}
	if closed != 0 && st == .Ok {
		delete(bytes, a)
		return nil, {}, .Close
	}
	return bytes, id, st
}

darwin_reader :: proc(counters: ^Fs_Counters) -> Reader {
	return Reader{data = counters, read = darwin_read, stat = darwin_stat}
}

// A path-only identity probe (lstat), used by the final verification sweep.
darwin_stat :: proc(data: rawptr, path: string) -> (id: Ident, st: Read_Status) {
	if len(path) == 0 || len(path) > MAX_PATH_BYTES {return {}, .Invalid_Path}
	name: [MAX_PATH_BYTES + 1]u8
	for i in 0 ..< len(path) {
		if path[i] == 0 {return {}, .Invalid_Path}
		name[i] = path[i]
	}
	cpath := cstring(&name[0])
	s: Stat
	if sys_lstat(cpath, &s) != 0 {
		if sys_errno()^ == E_NOENT {return {}, .Missing}
		return {}, .Stat
	}
	if cls := classify(&s); cls != .Ok {return {}, cls}
	return ident_of(&s), .Ok
}
