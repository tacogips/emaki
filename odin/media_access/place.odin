// Package media_access decides which local file a document string may open. place is the
// pure decision, modelled and proved in proofs/Access.lean. check (darwin) walks the file
// system below an allowed folder without following links. No root means no reads.
//
// Known limit: the caller opens the returned path by name, so a local process that swaps a
// component between check and open can defeat the walk. A document cannot.
package media_access

import "base:runtime"
import "core:strings"
import "core:unicode/utf8"

MAX_ROOTS :: 8
MAX_PATH :: 4096

Refusal :: enum u8 {
	None,
	Empty,
	Too_Long,
	Invalid,
	Parent,
	Outside,
	No_Root,
	Not_Found,
	Link,
	Not_A_File,
	Unreadable,
	Out_Of_Memory,
}

// Static text for a placeholder.
text :: proc(r: Refusal) -> string {
	switch r {
	case .None:
	case .Empty:
		return "no path"
	case .Too_Long:
		return "path too long"
	case .Invalid:
		return "invalid path"
	case .Parent:
		return "parent folder in path"
	case .Outside, .No_Root:
		return "outside the allowed folders"
	case .Not_Found:
		return "file not found"
	case .Link:
		return "symbolic link in path"
	case .Not_A_File:
		return "not a regular file"
	case .Unreadable:
		return "cannot be read"
	case .Out_Of_Memory:
		return "out of memory"
	}
	return ""
}

// Both owned, absolute, without a trailing slash. The file system root is "".
Root :: struct {
	given, real: string,
}

// Zero value: no roots. roots_destroy releases what roots_init took.
Roots :: struct {
	items:     [MAX_ROOTS]Root,
	count:     int,
	allocator: runtime.Allocator,
}

roots_destroy :: proc(r: ^Roots) {
	if r == nil {return}
	for i in 0 ..< r.count {
		delete(r.items[i].given, r.allocator)
		delete(r.items[i].real, r.allocator)
	}
	r^ = {}
}

// Components below "/" joined by '/', with empty and "." dropped. Allocated.
@(private)
clean :: proc(src: string, allocator: runtime.Allocator) -> (out: string, why: Refusal) {
	buffer, err := make([]u8, len(src) + 1, allocator)
	if err != nil {return "", .Out_Of_Memory}
	n := 0
	start := 0
	for i := 0; i <= len(src); i += 1 {
		if i < len(src) && src[i] != '/' {continue}
		part := src[start:i]
		start = i + 1
		if part == "" || part == "." {continue}
		if part == ".." {
			delete(buffer, allocator)
			return "", .Parent
		}
		if n > 0 {
			buffer[n] = '/'
			n += 1
		}
		n += copy(buffer[n:], part)
	}
	result, cerr := strings.clone(string(buffer[:n]), allocator)
	delete(buffer, allocator)
	if cerr != nil {return "", .Out_Of_Memory}
	return result, .None
}

// The part of path below root on component boundaries.
@(private)
below :: proc(path, root: string) -> (rest: string, ok: bool) {
	if root == "" {return path, true}
	r := root[1:]
	if path == r {return "", true}
	if len(path) > len(r) && path[len(r)] == '/' && path[:len(r)] == r {return path[len(r) + 1:], true}
	return "", false
}

// Pure. Which root, and the components below it joined by '/'. The caller frees rest,
// which is empty for every refusal.
place :: proc(r: ^Roots, src: string, allocator: runtime.Allocator) -> (root: int, rest: string, why: Refusal) {
	if r == nil || r.count == 0 {return 0, "", .No_Root}
	if len(src) > MAX_PATH {return 0, "", .Too_Long}
	if strings.index_byte(src, 0) >= 0 || !utf8.valid_string(src) {return 0, "", .Invalid}
	if len(src) == 0 {return 0, "", .Empty}
	joined, cerr := clean(src, allocator)
	if cerr != .None {return 0, "", cerr}
	defer delete(joined, allocator)
	found := joined
	if src[0] == '/' {
		matched := false
		for i in 0 ..< r.count {
			below_given, ok := below(joined, r.items[i].given)
			if !ok {below_given, ok = below(joined, r.items[i].real)}
			if ok {
				root, found, matched = i, below_given, true
				break
			}
		}
		if !matched {return 0, "", .Outside}
	}
	if found == "" {return 0, "", .Not_A_File}
	out, oerr := strings.clone(found, allocator)
	if oerr != nil {return 0, "", .Out_Of_Memory}
	return root, out, .None
}
