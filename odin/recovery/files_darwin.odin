#+build darwin
package recovery

import "base:runtime"
import "core:c"
import "core:strings"
import "core:sys/posix"
import "core:time"

foreign import libsystem "system:System"

@(default_calling_convention = "c")
foreign libsystem {
	@(private) arc4random_buf :: proc(buf: rawptr, size: uint) ---
	@(private) renameatx_np :: proc(dir: posix.FD, src: cstring, to: posix.FD, name: cstring, flags: c.uint) -> c.int ---
	@(private) flock :: proc(fd: posix.FD, operation: c.int) -> c.int ---
}

@(private) LOCK_SH :: 1
@(private) LOCK_EX :: 2
@(private) LOCK_NB :: 4
@(private) LOCK_UN :: 8
@(private) RENAME_EXCL :: 4
@(private) FILE_MODE :: posix.mode_t{.IRUSR, .IWUSR}
@(private) DIR_MODE :: posix.mode_t{.IRUSR, .IWUSR, .IXUSR}

Fault :: enum u8 {None, Open, Write, No_Space, Sync, Rename, Dir_Sync, Remove}
when ODIN_TEST {
	@(thread_local) test_fault: Fault
}

@(private)
injected :: proc(fault: Fault) -> bool {
	when ODIN_TEST do return test_fault == fault
	return false
}

Store :: struct {
	dir, lock, live: posix.FD,
	lease: [8]u8,
	allocator: runtime.Allocator,
	opened, publishing: bool,
}

Publication :: struct {
	tmp: [40]u8,
	target: Ref,
	document: Digest,
	lease: [8]u8,
	replace, active: bool,
}

document_of_path :: proc(path: string) -> (Digest, bool) {
	input, resolved: [posix.PATH_MAX]u8
	if path == "" || len(path) >= len(input) || strings.index_byte(path, 0) >= 0 do return {}, false
	copy(input[:], path)
	result := posix.realpath(cstring(raw_data(input[:])), raw_data(resolved[:]))
	if result == nil do return {}, false
	return digest(string(result)), true
}

document_random :: proc() -> Digest {
	seed: Digest
	arc4random_buf(&seed, size_of(seed))
	return digest(string(seed[:]))
}

@(private)
random_id :: proc() -> [8]u8 {
	id: [8]u8
	arc4random_buf(&id, size_of(id))
	return id
}

@(private)
random_name :: proc(prefix: string, first: []u8) -> [40]u8 {
	name: [40]u8
	copy(name[:], prefix)
	offset := len(prefix)
	if len(first) != 0 {
		hex_into(name[offset:offset + 16], first[:8])
		name[offset + 16] = '-'
		offset += 17
	}
	random := random_id()
	hex_into(name[offset:offset + 16], random[:])
	return name
}

@(private)
lease_name :: proc(lease: [8]u8) -> [40]u8 {
	name: [40]u8
	copy(name[:], "live-")
	bytes := lease
	hex_into(name[5:21], bytes[:])
	return name
}

@(private)
valid_name :: proc(name, prefix: string) -> bool {
	if !strings.has_prefix(name, prefix) do return false
	suffix := name[len(prefix):]
	first, second: [8]u8
	if prefix == "live-" do return read_hex(first[:], suffix)
	return len(suffix) == 33 && suffix[16] == '-' &&
		read_hex(first[:], suffix[:16]) && read_hex(second[:], suffix[17:])
}

@(private)
valid_ref :: proc(ref: Ref) -> bool {
	name := ref.name
	return ref.len == 37 && name[37] == 0 && valid_name(string(name[:37]), "rec-")
}

@(private)
private_file :: proc(st: ^posix.stat_t) -> bool {
	return posix.S_ISREG(st.st_mode) && st.st_nlink == 1 && st.st_uid == posix.geteuid() &&
		transmute(u16)st.st_mode & 0o7777 == 0o600
}

@(private)
open_file :: proc(dir: posix.FD, name: cstring) -> (posix.FD, int, Error) {
	fd := posix.openat(dir, name, {.NOFOLLOW, .CLOEXEC, .NONBLOCK})
	if fd < 0 do return -1, 0, .Absent if posix.errno() == .ENOENT else .Unsafe
	st: posix.stat_t
	if posix.fstat(fd, &st) != .OK || !private_file(&st) || st.st_size < 0 || st.st_size > FILE_MAX {
		_ = posix.close(fd)
		return -1, 0, .Unsafe
	}
	return fd, int(st.st_size), .None
}

@(private)
create_file :: proc(dir: posix.FD, name: cstring) -> (posix.FD, Error) {
	fd := posix.openat(dir, name, {.CREAT, .EXCL, .RDWR, .NOFOLLOW, .CLOEXEC}, FILE_MODE)
	if fd < 0 do return -1, .Changed if posix.errno() == .EEXIST else .Io
	if posix.fchmod(fd, FILE_MODE) != .OK {
		_ = posix.close(fd)
		_ = posix.unlinkat(dir, name, {})
		return -1, .Io
	}
	return fd, .None
}

@(private)
take_lock :: proc(fd: posix.FD) -> Error {
	start := time.tick_now()
	for {
		if flock(fd, LOCK_EX | LOCK_NB) == 0 do return .None
		err := posix.errno()
		if err != .EINTR && err != .EAGAIN do return .Io
		if time.tick_since(start) >= 500 * time.Millisecond do return .Busy
		time.sleep(5 * time.Millisecond)
	}
}

@(private)
unlock :: proc(fd: posix.FD) -> Error {
	for {
		if flock(fd, LOCK_UN) == 0 do return .None
		if posix.errno() != .EINTR do return .Io
	}
}

@(private)
directory :: proc(base, below: string) -> (posix.FD, Error) {
	path: [posix.PATH_MAX]u8
	if base == "" || len(base) >= len(path) || strings.index_byte(base, 0) >= 0 do return -1, .Root
	copy(path[:], base)
	fd := posix.open(cstring(raw_data(path[:])), {.DIRECTORY, .NOFOLLOW, .CLOEXEC})
	if fd < 0 do return -1, .Root
	keep_fd := false
	defer if !keep_fd { _ = posix.close(fd) }

	left := below
	for {
		component, separator, rest := strings.partition(left, "/")
		more := separator != ""
		if component == "" || component == "." || component == ".." || len(component) > 255 ||
		   strings.index_byte(component, 0) >= 0 {
			return -1, .Invalid
		}
		name: [256]u8
		copy(name[:], component)
		cname := cstring(raw_data(name[:]))
		if posix.mkdirat(fd, cname, DIR_MODE) == .OK {
			if posix.fchmodat(fd, cname, DIR_MODE, {.SYMLINK_NOFOLLOW}) != .OK do return -1, .Io
		} else if posix.errno() != .EEXIST {
			return -1, .Io
		}
		next := posix.openat(fd, cname, {.DIRECTORY, .NOFOLLOW, .CLOEXEC})
		if next < 0 do return -1, .Unsafe
		closed := posix.close(fd)
		fd = next
		if closed != .OK do return -1, .Io
		st: posix.stat_t
		if posix.fstat(fd, &st) != .OK || st.st_uid != posix.geteuid() do return -1, .Unsafe
		mode := transmute(u16)st.st_mode & 0o7777
		if (mode & 0o022) != 0 || (!more && mode != 0o700) do return -1, .Unsafe
		if !more do break
		left = rest
	}
	keep_fd = true
	return fd, .None
}

open :: proc(s: ^Store, base, below: string, allocator := context.allocator) -> Error {
	if s.opened do return .Invalid
	if injected(.Open) do return .Io
	dir, err := directory(base, below)
	if err != .None do return err
	opening := Store{dir = dir, lock = -1, live = -1, allocator = allocator, opened = true}
	ready := false
	defer if !ready { abandon(&opening) }

	lock, lock_err := create_file(dir, "lock")
	if lock_err == .Changed {
		size: int
		lock, size, lock_err = open_file(dir, "lock")
		if lock_err == .None && size != 0 {
			_ = posix.close(lock)
			return .Unsafe
		}
	}
	if lock_err != .None do return lock_err
	opening.lock = lock
	err = take_lock(lock)
	if err != .None do return err

	for _ in 0..<8 {
		opening.lease = random_id()
		name := lease_name(opening.lease)
		live, live_err := create_file(dir, cstring(raw_data(name[:])))
		if live_err == .Changed do continue
		if live_err != .None do return live_err
		opening.live = live
		if flock(live, LOCK_EX | LOCK_NB) != 0 do return .Io
		break
	}
	if opening.live < 0 do return .Busy

	sweep(&opening)
	err = unlock(lock)
	if err != .None do return err
	s^ = opening
	ready = true
	return .None
}

abandon :: proc(s: ^Store) {
	if !s.opened do return
	if s.live >= 0 do _ = posix.close(s.live)
	if s.lock >= 0 do _ = posix.close(s.lock)
	_ = posix.close(s.dir)
	s^ = {}
}

close :: proc(s: ^Store) {
	if s.opened && !s.publishing && take_lock(s.lock) == .None {
		name := lease_name(s.lease)
		_ = posix.unlinkat(s.dir, cstring(raw_data(name[:])), {})
		// Closing the lock descriptor releases the directory lock.
	}
	abandon(s)
}

// A lease that cannot be checked is conservatively treated as running.
@(private)
lease_running :: proc(s: ^Store, lease: [8]u8) -> bool {
	name := lease_name(lease)
	fd, size, err := open_file(s.dir, cstring(raw_data(name[:])))
	if err != .None do return err != .Absent
	defer posix.close(fd)
	if size != 0 do return true
	return flock(fd, LOCK_SH | LOCK_NB) != 0
}

@(private)
Names :: struct {
	items: [SCAN_MAX][40]u8,
	count: int,
}

@(private)
scan :: proc(s: ^Store, names: ^Names) -> Error {
	// A fresh file description gives each scan a fresh directory offset.
	fd := posix.openat(s.dir, ".", {.DIRECTORY, .CLOEXEC, .NOFOLLOW})
	if fd < 0 do return .Io
	dir := posix.fdopendir(fd)
	if dir == nil {
		_ = posix.close(fd)
		return .Io
	}
	result := Error.None
	seen := 0
	for {
		posix.set_errno(.NONE)
		entry := posix.readdir(dir)
		if entry == nil {
			if posix.errno() != .NONE do result = .Io
			break
		}
		name := string(cstring(raw_data(entry.d_name[:])))
		if name == "." || name == ".." do continue
		seen += 1
		if seen > SCAN_MAX {
			result = .Full
			break
		}
		if !(valid_name(name, "rec-") || valid_name(name, "tmp-") || valid_name(name, "live-")) do continue
		copy(names.items[names.count][:], name)
		names.count += 1
	}
	if posix.closedir(dir) != .OK do return .Io
	return result
}

@(private)
sweep :: proc(s: ^Store) {
	names: Names
	if scan(s, &names) != .None do return
	for &item in names.items[:names.count] {
		cname := cstring(raw_data(item[:]))
		name := string(cname)
		prefix := 0
		if strings.has_prefix(name, "tmp-") do prefix = 4
		if strings.has_prefix(name, "live-") do prefix = 5
		if prefix == 0 do continue
		lease: [8]u8
		if !read_hex(lease[:], name[prefix:prefix + 16]) || lease_running(s, lease) do continue
		st: posix.stat_t
		if posix.fstatat(s.dir, cname, &st, {.SYMLINK_NOFOLLOW}) == .OK && private_file(&st) {
			_ = posix.unlinkat(s.dir, cname, {})
		}
	}
}

@(private)
read_exact :: proc(fd: posix.FD, bytes: []u8) -> bool {
	for rest := bytes; len(rest) > 0; {
		n := posix.read(fd, raw_data(rest), uint(len(rest)))
		if n < 0 && posix.errno() == .EINTR do continue
		if n <= 0 do return false
		rest = rest[int(n):]
	}
	return true
}

@(private)
read_file :: proc(s: ^Store, name: cstring, allocator: runtime.Allocator) -> ([]u8, Error) {
	fd, size, err := open_file(s.dir, name)
	if err != .None do return nil, err
	if size <= LINE_SIZE {
		_ = posix.close(fd)
		return nil, .Corrupt
	}
	bytes, alloc_err := make([]u8, size, allocator)
	if alloc_err != nil {
		_ = posix.close(fd)
		return nil, .Memory
	}
	ok := read_exact(fd, bytes)
	extra: u8
	n := -1
	if ok {
		for {
			n = posix.read(fd, &extra, 1)
			if n >= 0 || posix.errno() != .EINTR do break
		}
	}
	closed := posix.close(fd)
	if !ok || n != 0 || closed != .OK {
		delete(bytes, allocator)
		return nil, .Io
	}
	return bytes, .None
}

@(private)
current_stamp :: proc(s: ^Store, ref: Ref) -> (Digest, Error) {
	if !valid_ref(ref) do return {}, .Invalid
	name := ref.name
	fd, size, err := open_file(s.dir, cstring(raw_data(name[:])))
	if err != .None do return {}, err
	line: [LINE_SIZE]u8
	ok := size > LINE_SIZE && read_exact(fd, line[:])
	closed := posix.close(fd)
	if closed != .OK do return {}, .Io
	if !ok do return {}, .Corrupt
	stamp, valid := read_stamp(line[:])
	return stamp, .None if valid else .Corrupt
}

@(private)
write_temp :: proc(s: ^Store, name: cstring, bytes: []u8) -> Error {
	fd, err := create_file(s.dir, name)
	if err != .None do return err
	ok := !injected(.Write) && !injected(.No_Space)
	if ok {
		for rest := bytes; len(rest) > 0; {
			n := posix.write(fd, raw_data(rest), uint(len(rest)))
			if n < 0 && posix.errno() == .EINTR do continue
			if n <= 0 {
				ok = false
				break
			}
			rest = rest[int(n):]
		}
	}
	ok = ok && !injected(.Sync) && posix.fsync(fd) == .OK
	closed := posix.close(fd)
	if !ok || closed != .OK {
		_ = posix.unlinkat(s.dir, name, {})
		return .Full if injected(.No_Space) else .Io
	}
	return .None
}

@(private)
room :: proc(s: ^Store, replacing: Ref, size: int) -> Error {
	names: Names
	err := scan(s, &names)
	if err != .None do return err
	count, total := 1, size
	for &item in names.items[:names.count] {
		cname := cstring(raw_data(item[:]))
		if !strings.has_prefix(string(cname), "rec-") || item == replacing.name do continue
		count += 1
		st: posix.stat_t
		if posix.fstatat(s.dir, cname, &st, {.SYMLINK_NOFOLLOW}) != .OK do return .Io
		if st.st_size < 0 || st.st_size > posix.off_t(TOTAL_MAX - total) do return .Full
		total += int(st.st_size)
		if count > RECORDS_MAX do return .Full
	}
	return .None
}

publish_begin :: proc(s: ^Store, key: Key, content: Content, ref: Ref) -> (Publication, Error) {
	if !s.opened do return {}, .Absent
	if s.publishing do return {}, .Busy
	if ref.len != 0 && !valid_ref(ref) do return {}, .Invalid
	bytes, stamp, err := encode(key, content, s.lease, random_id(), time.time_to_unix(time.now()), s.allocator)
	if err != .None do return {}, err
	defer delete(bytes, s.allocator)

	p := Publication{document = key.document, lease = s.lease}
	for _ in 0..<8 {
		p.tmp = random_name("tmp-", s.lease[:])
		err = write_temp(s, cstring(raw_data(p.tmp[:])), bytes)
		if err != .Changed do break
	}
	if err != .None do return {}, err
	keep_temp, locked := false, false
	defer if !keep_temp {
		_ = posix.unlinkat(s.dir, cstring(raw_data(p.tmp[:])), {})
		if locked do _ = unlock(s.lock)
	}

	err = take_lock(s.lock)
	if err != .None do return {}, err
	locked = true
	document_prefix: [16]u8
	hex_into(document_prefix[:], p.document[:8])
	ref_name := ref.name
	if ref.len != 0 && string(ref_name[4:20]) == string(document_prefix[:]) {
		actual, stamp_err := current_stamp(s, ref)
		if stamp_err == .None && actual == ref.stamp {
			p.target = ref
			p.replace = true
		}
	}
	err = room(s, p.target, len(bytes))
	if err != .None do return {}, err
	if !p.replace do p.target = {name = random_name("rec-", p.document[:]), len = 37}
	p.target.stamp = stamp
	p.active = true
	s.publishing = true
	keep_temp = true
	return p, .None
}

publish_end :: proc(s: ^Store, p: ^Publication, ref: ^Ref, commit := true) -> Error {
	if !s.opened || !s.publishing || !p.active || p.lease != s.lease do return .Invalid
	tmp := cstring(raw_data(p.tmp[:]))
	published := false
	if commit && !injected(.Rename) {
		if p.replace {
			published = posix.renameat(s.dir, tmp, s.dir, cstring(raw_data(p.target.name[:]))) == .OK
		} else {
			for _ in 0..<8 {
				published = renameatx_np(s.dir, tmp, s.dir, cstring(raw_data(p.target.name[:])), RENAME_EXCL) == 0
				if published || posix.errno() != .EEXIST do break
				p.target.name = random_name("rec-", p.document[:])
			}
		}
	}
	result := Error.None
	if published {
		if injected(.Dir_Sync) || posix.fsync(s.dir) != .OK do result = .Io
	} else {
		if posix.unlinkat(s.dir, tmp, {}) != .OK || commit do result = .Io
	}
	if unlock(s.lock) != .None do result = .Io
	if published do ref^ = p.target
	s.publishing = false
	p^ = {}
	return result
}

drop :: proc(s: ^Store, ref: ^Ref) -> Error {
	if ref.len == 0 do return .None
	if !s.opened do return .Absent
	if s.publishing do return .Busy
	err := take_lock(s.lock)
	if err != .None do return err
	result := drop_locked(s, ref^)
	if unlock(s.lock) != .None do result = .Io
	if result != .Busy && result != .Io && result != .Memory do ref^ = {}
	return result
}

@(private)
drop_locked :: proc(s: ^Store, ref: Ref) -> Error {
	if !valid_ref(ref) do return .Invalid
	name := ref.name
	cname := cstring(raw_data(name[:]))
	bytes, err := read_file(s, cname, s.allocator)
	if err != .None do return err
	row, lease, decode_err := decode(bytes, ref, s.allocator)
	if decode_err != .None {
		delete(bytes, s.allocator)
		return decode_err
	}
	defer record_destroy(&row)
	if row.ref.stamp != ref.stamp || (lease != s.lease && lease_running(s, lease)) do return .Changed
	if injected(.Remove) || posix.unlinkat(s.dir, cname, {}) != .OK || posix.fsync(s.dir) != .OK do return .Io
	return .None
}

@(private)
newer :: proc(a, b: ^Record) -> bool {
	if a.saved_at != b.saved_at do return a.saved_at > b.saved_at
	return string(a.ref.name[:a.ref.len]) > string(b.ref.name[:b.ref.len])
}

@(private)
find_locked :: proc(s: ^Store, kind: string, document: Maybe(Digest), limit: int, allocator: runtime.Allocator) -> (Found, Error) {
	names: Names
	err := scan(s, &names)
	if err != .None do return {}, err
	selected: [RECORDS_MAX]Record
	count, total, damaged, scanned, size := 0, 0, 0, 0, 0
	defer for &r in selected[:count] do record_destroy(&r)
	prefix: [16]u8
	expected, named := document.?
	if named do hex_into(prefix[:], expected[:8])
	for &item in names.items[:names.count] {
		cname := cstring(raw_data(item[:]))
		name := string(cname)
		if !strings.has_prefix(name, "rec-") || (named && name[4:20] != string(prefix[:])) do continue
		scanned += 1
		if scanned > RECORDS_MAX do return {}, .Full
		bytes, read_err := read_file(s, cname, allocator)
		if read_err == .Memory do return {}, .Memory
		if read_err != .None {
			damaged += 1
			continue
		}
		if len(bytes) > TOTAL_MAX - size {
			delete(bytes, allocator)
			return {}, .Full
		}
		size += len(bytes)
		r, lease, decode_err := decode(bytes, Ref{name = item, len = len(name)}, allocator)
		if decode_err != .None {
			delete(bytes, allocator)
			damaged += 1
			continue
		}
		encoded_prefix: [16]u8
		hex_into(encoded_prefix[:], r.document[:8])
		if name[4:20] != string(encoded_prefix[:]) {
			record_destroy(&r)
			damaged += 1
			continue
		}
		if r.kind != kind || r.untitled == named || (named && r.document != expected) || lease_running(s, lease) {
			record_destroy(&r)
			continue
		}
		total += 1
		i := count
		for i > 0 && newer(&r, &selected[i - 1]) do i -= 1
		if i >= limit {
			record_destroy(&r)
			continue
		}
		if count == limit {
			record_destroy(&selected[count - 1])
		} else {
			count += 1
		}
		for j := count - 1; j > i; j -= 1 do selected[j] = selected[j - 1]
		selected[i] = r
	}
	records, alloc_err := make([]Record, count, allocator)
	if alloc_err != nil do return {}, .Memory
	copy(records, selected[:count])
	count = 0
	return {records, total, damaged, allocator}, .None
}

find :: proc(s: ^Store, kind: string, document: Maybe(Digest), limit: int, allocator := context.allocator) -> (Found, Error) {
	if !s.opened do return {}, .Absent
	if !valid_kind(kind) || limit < 0 || limit > RECORDS_MAX do return {}, .Invalid
	if s.publishing do return {}, .Busy
	err := take_lock(s.lock)
	if err != .None do return {}, err
	found, result := find_locked(s, kind, document, limit, allocator)
	if unlock(s.lock) != .None {
		found_destroy(&found)
		return {}, .Io
	}
	return found, result
}
