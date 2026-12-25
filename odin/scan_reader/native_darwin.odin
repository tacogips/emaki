#+build darwin
package scan_reader

// native_darwin.odin: the private libc surface of the scans directory reader. Fixed-width
// types follow the 64-bit Darwin ABI. Nothing here is exported.
//
// Descriptor and directory handle counters exist only under ODIN_TEST so that tests can
// prove that every acquisition is released on every path.

import "core:c"

foreign import libc "system:System"

@(private)
O_RDONLY :: c.int(0x0000)
@(private)
O_NONBLOCK :: c.int(0x0004)
@(private)
O_CLOEXEC :: c.int(0x1000000)
@(private)
E_INTR :: c.int(4)
@(private)
E_NOENT :: c.int(2)
@(private)
S_IFMT :: u16(0o170000)
@(private)
S_IFREG :: u16(0o100000)
@(private)
S_IFDIR :: u16(0o040000)
@(private)
DT_UNKNOWN :: u8(0)
@(private)
DT_DIR :: u8(4)
@(private)
DT_REG :: u8(8)
@(private)
DT_LNK :: u8(10)

@(private)
Timespec :: struct {
	sec:  c.long,
	nsec: c.long,
}

// Darwin `struct stat` with 64-bit inodes.
@(private)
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

// Darwin `struct dirent` with 64-bit inodes. d_name holds up to 1,024 bytes.
@(private)
Dirent :: struct {
	ino:    u64,
	seekoff: u64,
	reclen: u16,
	namlen: u16,
	kind:   u8,
	name:   [1024]u8,
}
#assert(size_of(Dirent) == 1048)

when ODIN_ARCH == .amd64 {
	@(private)
	STAT_SYMBOL :: "stat$INODE64"
	@(private)
	LSTAT_SYMBOL :: "lstat$INODE64"
	@(private)
	FSTAT_SYMBOL :: "fstat$INODE64"
	@(private)
	OPENDIR_SYMBOL :: "opendir$INODE64"
	@(private)
	READDIR_SYMBOL :: "readdir$INODE64"
} else {
	@(private)
	STAT_SYMBOL :: "stat"
	@(private)
	LSTAT_SYMBOL :: "lstat"
	@(private)
	FSTAT_SYMBOL :: "fstat"
	@(private)
	OPENDIR_SYMBOL :: "opendir"
	@(private)
	READDIR_SYMBOL :: "readdir"
}

@(default_calling_convention = "c", private)
foreign libc {
	@(link_name = "open")
	sys_open :: proc(path: cstring, flags: c.int, #c_vararg args: ..any) -> c.int ---
	@(link_name = "close")
	sys_close :: proc(fd: c.int) -> c.int ---
	@(link_name = "read")
	sys_read :: proc(fd: c.int, buf: rawptr, n: c.size_t) -> c.ssize_t ---
	@(link_name = STAT_SYMBOL)
	sys_stat :: proc(path: cstring, st: ^Stat) -> c.int ---
	@(link_name = LSTAT_SYMBOL)
	sys_lstat :: proc(path: cstring, st: ^Stat) -> c.int ---
	@(link_name = FSTAT_SYMBOL)
	sys_fstat :: proc(fd: c.int, st: ^Stat) -> c.int ---
	@(link_name = OPENDIR_SYMBOL)
	sys_opendir :: proc(path: cstring) -> rawptr ---
	@(link_name = READDIR_SYMBOL)
	sys_readdir :: proc(dir: rawptr) -> ^Dirent ---
	@(link_name = "closedir")
	sys_closedir :: proc(dir: rawptr) -> c.int ---
	@(link_name = "__error")
	sys_errno :: proc() -> ^c.int ---
}

// Test-only counters. Zero cost in production builds.
when ODIN_TEST {
	// Exported for tests through accessor procedures only.
	@(private)
	fd_opened, fd_closed, dir_opened, dir_closed: int
	@(private)
	fault_enumeration_after: int // 0 = off, N = fail the Nth readdir call
	@(private)
	readdir_calls: int
	@(private)
	after_sidecar_stat: proc(path: string) // runs between the size probe and the first read
	@(private)
	read_interrupts: int // the next N sidecar reads fail with EINTR
}

@(private)
count_fd_open :: #force_inline proc "contextless" () {
	when ODIN_TEST {
		fd_opened += 1
	}
}

@(private)
count_fd_close :: #force_inline proc "contextless" () {
	when ODIN_TEST {
		fd_closed += 1
	}
}

@(private)
count_dir_open :: #force_inline proc "contextless" () {
	when ODIN_TEST {
		dir_opened += 1
	}
}

@(private)
count_dir_close :: #force_inline proc "contextless" () {
	when ODIN_TEST {
		dir_closed += 1
	}
}

// Copy a bounded path into a NUL terminated stack buffer. The caller has validated the
// length against MAX_PATH_BYTES and the absence of NUL bytes.
@(private)
Cpath :: struct {
	buf: [MAX_PATH_BYTES + 1]u8,
}

@(private)
cpath_set :: proc "contextless" (c: ^Cpath, path: string) -> cstring {
	copy(c.buf[:], path)
	c.buf[len(path)] = 0
	return cstring(&c.buf[0])
}
