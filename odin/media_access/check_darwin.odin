#+build darwin
package media_access

// The file system part: every component is opened relative to the one above it without
// following links, and the last one must be a regular file.

import "base:runtime"
import "core:strings"
import px "core:sys/posix"

@(private)
resolved :: proc(path: string, allocator: runtime.Allocator) -> (out: string, why: Refusal) {
	name, nerr := strings.clone_to_cstring(path, allocator)
	if nerr != nil {return "", .Out_Of_Memory}
	defer delete(name, allocator)
	buffer: [MAX_PATH]u8
	if px.realpath(name, raw_data(buffer[:])) == nil {
		return "", .Not_Found if px.errno() == .ENOENT else .Unreadable
	}
	real := string(cstring(raw_data(buffer[:])))
	st: px.stat_t
	cname := cstring(raw_data(buffer[:]))
	if px.stat(cname, &st) != .OK {return "", .Unreadable}
	if !px.S_ISDIR(st.st_mode) {return "", .Invalid}
	if real == "/" {real = ""}
	copied, cerr := strings.clone(real, allocator)
	if cerr != nil {return "", .Out_Of_Memory}
	return copied, .None
}

// Every path must be an absolute directory. A failure leaves r zero.
roots_init :: proc(r: ^Roots, paths: []string, allocator: runtime.Allocator) -> Refusal {
	if r == nil || r.count != 0 || len(paths) > MAX_ROOTS || allocator.procedure == nil {return .Invalid}
	r.allocator = allocator
	why := Refusal.None
	for path in paths {
		if len(path) == 0 || path[0] != '/' || len(path) > MAX_PATH || strings.index_byte(path, 0) >= 0 {
			why = .Invalid
			break
		}
		joined, cerr := clean(path, allocator)
		if cerr != .None {
			why = cerr
			break
		}
		given: string
		gerr: runtime.Allocator_Error
		if joined == "" {
			given, gerr = strings.clone("", allocator)
		} else {
			given, gerr = strings.concatenate({"/", joined}, allocator)
		}
		delete(joined, allocator)
		if gerr != nil {
			why = .Out_Of_Memory
			break
		}
		real, rerr := resolved(path, allocator)
		if rerr != .None {
			delete(given, allocator)
			why = rerr
			break
		}
		r.items[r.count] = {given, real}
		r.count += 1
	}
	if why != .None {roots_destroy(r)}
	return why
}

@(private)
failure :: proc(dir: px.FD, name: cstring) -> Refusal {
	#partial switch px.errno() {
	case .ELOOP:
		return .Link
	case .ENOENT:
		return .Not_Found
	case .ENOTDIR:
		st: px.stat_t
		if px.fstatat(dir, name, &st, {.SYMLINK_NOFOLLOW}) == .OK && px.S_ISLNK(st.st_mode) {return .Link}
		return .Not_Found
	}
	return .Unreadable
}

// place, then walk the file system. Returns real + "/" + rest, which the caller frees.
// Any thread; r is read only.
check :: proc(r: ^Roots, src: string, allocator: runtime.Allocator) -> (path: string, why: Refusal) {
	root, rest, refused := place(r, src, allocator)
	if refused != .None {return "", refused}
	defer delete(rest, allocator)
	real := r.items[root].real
	top, terr := strings.clone_to_cstring(real if real != "" else "/", allocator)
	if terr != nil {return "", .Out_Of_Memory}
	defer delete(top, allocator)
	fd := px.open(top, {.DIRECTORY, .CLOEXEC})
	if fd < 0 {
		return "", .Not_Found if px.errno() == .ENOENT else .Unreadable
	}
	start := 0
	for i := 0; i <= len(rest); i += 1 {
		if i < len(rest) && rest[i] != '/' {continue}
		last := i == len(rest)
		name, nerr := strings.clone_to_cstring(rest[start:i], allocator)
		start = i + 1
		if nerr != nil {
			_ = px.close(fd)
			return "", .Out_Of_Memory
		}
		flags := px.O_Flags{.NOFOLLOW, .CLOEXEC, .NONBLOCK}
		if !last {flags += {.DIRECTORY}}
		next := px.openat(fd, name, flags)
		if next < 0 {
			why = failure(fd, name)
			delete(name, allocator)
			_ = px.close(fd)
			return "", why
		}
		delete(name, allocator)
		_ = px.close(fd)
		fd = next
	}
	st: px.stat_t
	regular := px.fstat(fd, &st) == .OK && px.S_ISREG(st.st_mode)
	_ = px.close(fd)
	if !regular {return "", .Not_A_File}
	out, oerr := strings.concatenate({real, "/", rest}, allocator)
	if oerr != nil {return "", .Out_Of_Memory}
	return out, .None
}
