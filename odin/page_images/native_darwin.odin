#+build darwin
package page_images

// native_darwin.odin: bounded local file reads through libc, and the probe that maps
// Gekko's image_codec errors to this package's statuses. Fixed-width types follow the
// 64-bit Darwin ABI.

import "core:c"
import codec "../../vendor/gekko/image_codec"
import "../../vendor/gekko/image_codec/container"
import "../page"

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
S_IFMT :: u16(0o170000)
@(private)
S_IFREG :: u16(0o100000)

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

when ODIN_ARCH == .amd64 {
	@(private)
	FSTAT_SYMBOL :: "fstat$INODE64"
} else {
	@(private)
	FSTAT_SYMBOL :: "fstat"
}

@(default_calling_convention = "c", private)
foreign libc {
	@(link_name = "open")
	sys_open :: proc(path: cstring, flags: c.int, #c_vararg args: ..any) -> c.int ---
	@(link_name = "close")
	sys_close :: proc(fd: c.int) -> c.int ---
	@(link_name = "read")
	sys_read :: proc(fd: c.int, buf: rawptr, n: c.size_t) -> c.ssize_t ---
	@(link_name = FSTAT_SYMBOL)
	sys_fstat :: proc(fd: c.int, st: ^Stat) -> c.int ---
	@(link_name = "__error")
	sys_errno :: proc() -> ^c.int ---
}

// ---------------------------------------------------------------------------
// Test seams (zero / nil in production)

@(private, thread_local)
fd_opened: int
@(private, thread_local)
fd_closed: int
// Called after the data reads, before the closing identity check. Tests mutate the file here.
@(private, thread_local)
fs_after_read_hook: proc(fd: c.int)

// ---------------------------------------------------------------------------
// File reading

// Read a local regular file into an owned buffer of at most `remaining` bytes. The data
// buffer is allocated only after the size passed every check. Descriptors are closed on
// every exit.
@(private)
read_file :: proc(path: string, remaining: u64, allocator := context.allocator) -> (data: []u8, err: Error) {
	if len(path) == 0 {
		return nil, error_status(.Invalid_Path)
	}
	for i in 0 ..< len(path) {
		if path[i] == 0 {
			return nil, error_status(.Invalid_Path)
		}
	}
	if len(path) > MAX_PATH_BYTES {
		return nil, error_res(.Overflow)
	}
	scratch: [MAX_PATH_BYTES + 1]u8
	copy(scratch[:], path)
	fd := sys_open(cstring(&scratch[0]), O_RDONLY | O_NONBLOCK | O_CLOEXEC)
	if fd < 0 {
		return nil, error_status(.IO)
	}
	when ODIN_TEST {
		fd_opened += 1
	}
	defer {
		sys_close(fd)
		when ODIN_TEST {
			fd_closed += 1
		}
	}
	before: Stat
	if sys_fstat(fd, &before) != 0 {
		return nil, error_status(.IO)
	}
	if before.mode & S_IFMT != S_IFREG {
		return nil, error_status(.Not_Regular)
	}
	if before.size < 0 {
		return nil, error_status(.IO)
	}
	if before.size == 0 {
		return nil, error_status(.Invalid_Image)
	}
	size := u64(before.size)
	if size > MAX_ENCODED_PAGE || size > remaining {
		return nil, error_res(.Overflow)
	}
	buf, me := make([]u8, int(size), allocator)
	if me != .None {
		return nil, error_res(page.resource_from_alloc(me))
	}
	off := 0
	for off < len(buf) {
		n := sys_read(fd, rawptr(&buf[off]), c.size_t(len(buf[off:])))
		if n < 0 {
			if sys_errno()^ == E_INTR {
				continue
			}
			delete(buf, allocator)
			return nil, error_status(.IO)
		}
		if n == 0 {
			delete(buf, allocator)
			return nil, error_status(.File_Changed)
		}
		off += int(n)
	}
	extra: [1]u8
	for {
		n := sys_read(fd, rawptr(&extra[0]), 1)
		if n < 0 && sys_errno()^ == E_INTR {
			continue
		}
		if n != 0 {
			delete(buf, allocator)
			if n < 0 {
				return nil, error_status(.IO)
			}
			return nil, error_status(.File_Changed)
		}
		break
	}
	when ODIN_TEST {
		if hook := fs_after_read_hook; hook != nil {
			hook(fd)
		}
	}
	after: Stat
	if sys_fstat(fd, &after) != 0 {
		delete(buf, allocator)
		return nil, error_status(.IO)
	}
	if after.dev != before.dev || after.ino != before.ino || after.size != before.size || after.mtim != before.mtim {
		delete(buf, allocator)
		return nil, error_status(.File_Changed)
	}
	return buf, error_ok()
}

// ---------------------------------------------------------------------------
// Probing

// Type, framing, limits and properties of the first frame, decided by Gekko. Returns the
// displayed dimensions (width and height swapped for EXIF orientations 5 through 8).
@(private)
probe_image :: proc(bytes: []u8) -> (w, h: u32, err: Error) {
	info, failure := codec.probe(bytes, {formats = DECK_FORMATS})
	switch failure {
	case .None:
		return info.displayed.x, info.displayed.y, error_ok()
	case .Too_Large:
		return 0, 0, error_res(.Overflow)
	case .Unsupported:
		// A complete image of a type decks refuse, as opposed to data of no known type.
		if _, unknown := container.scan(bytes); unknown == .None {
			return 0, 0, error_status(.Unsupported_Type)
		}
	case .Invalid_Argument, .Malformed, .Truncated, .Out_Of_Memory, .Cancelled, .Native:
	}
	return 0, 0, error_status(.Invalid_Image)
}
