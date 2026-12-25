#+build darwin
package scan_reader

// scan_darwin.odin: open an explicitly supplied directory of page images as one ordered
// page.Page_Source with optional OCR text layers.
//
// Contract (see design.md). The eligible children are the regular files directly inside the
// directory whose final extension is png, jpg, jpeg or webp with ASCII case folding. They
// are ordered by raw path bytes, then opened once by page_images.deck_open, which owns image
// reading, limits and format checks. For each page the sibling <stem>.ocr.json is read with
// a bounded nonblocking regular-file read and attached. Only a missing sidecar is silent.
// Any other sidecar problem is reported once per sidecar path through the warning sink and
// the page keeps no text layer. Allocation failure is fatal and unwinds everything.
//
// Ownership. The caller borrows dir and the sink for the call. The returned Source owns the
// deck. Error owns its path copy. Warning strings are borrowed for the callback only.

import "base:runtime"
import "core:c"
import "core:fmt"
import "core:slice"
import "../page"
import pi "../page_images"

Status :: enum u8 {
	None,
	Invalid_Directory, // empty or contains NUL
	Missing, // the directory does not exist
	Not_Directory, // exists but is not a directory
	Unreadable, // cannot stat or open the directory
	Enumeration, // reading entries failed, so the order would be uncertain
	Empty, // no eligible image
	Path_Too_Long, // a joined path exceeds the page_images bound
	Overflow, // page count or total path bytes exceeded
	Image, // page_images rejected image `index`
	Out_Of_Memory,
}

Error :: struct {
	status:    Status,
	index:     int, // sorted page index for Image, otherwise -1
	path:      string, // offending path, owned; may be empty
	image:     pi.Error, // detail when status == .Image
	allocator: runtime.Allocator,
}

error_ok :: proc() -> Error {
	return Error{index = -1}
}

error_destroy :: proc(e: ^Error) {
	if e.allocator.procedure != nil && len(e.path) > 0 {
		delete(e.path, e.allocator)
	}
	e^ = Error{index = -1}
}

Warning_Kind :: enum u8 {
	Ocr_Unreadable, // present but cannot be read as a bounded regular file
	Ocr_Oversized, // longer than MAX_JSON_BYTES
	Ocr_Malformed, // not valid recognition JSON
	Ocr_Rejected, // valid JSON the page refused, for example a size mismatch
}

// All strings are borrowed for the duration of the call.
Warning :: struct {
	kind:   Warning_Kind,
	path:   string, // sidecar path
	page:   int, // first page whose attachment reported it
	reason: string,
}

Sink :: struct {
	user: rawptr,
	emit: proc(user: rawptr, w: Warning),
}

Source :: struct {
	deck:  pi.Deck,
	count: u32,
}

// The borrowed page source. A closed or zero Source yields a zero page source.
source :: proc(s: Source) -> page.Page_Source {
	return pi.deck_source(s.deck)
}

// Release the deck exactly once. The caller stops all use of the borrowed source first.
close :: proc(s: ^Source) {
	pi.deck_destroy(&s.deck)
	s^ = {}
}

@(private)
Sidecar_State :: enum u8 {
	Bad_Read, // unreadable, oversized or malformed: skip later pages that share it
	Rejected, // attachment refused for some page: keep trying other pages
}

@(private)
Read_Status :: enum u8 {
	Ok,
	Missing,
	Unreadable,
	Not_Regular,
	Oversized,
	Out_Of_Memory,
}

@(private)
fail :: proc(allocator: runtime.Allocator, status: Status, path: string, index := -1, image := pi.Error{}) -> Error {
	e := Error{status = status, index = index, image = image, allocator = allocator}
	if len(path) > 0 {
		if buf, err := make([]u8, len(path), allocator); err == .None {
			copy(buf, path)
			e.path = string(buf)
		}
	}
	return e
}

@(private)
valid_path :: proc(p: string) -> bool {
	if len(p) == 0 {
		return false
	}
	for i in 0 ..< len(p) {
		if p[i] == 0 {
			return false
		}
	}
	return true
}

@(private)
join :: proc(dir, name: string, allocator: runtime.Allocator) -> (out: string, ok: bool) {
	ends := dir[len(dir) - 1] == '/'
	n, fits := joined_len(len(dir), ends, len(name))
	if !fits {
		return "", false
	}
	buf, err := make([]u8, n, allocator)
	if err != .None {
		return "", false
	}
	copy(buf, dir)
	at := len(dir)
	if !ends {
		buf[at] = '/'
		at += 1
	}
	copy(buf[at:], name)
	return string(buf), true
}

@(private)
entry_name :: proc(d: ^Dirent) -> string {
	n := min(int(d.namlen), len(d.name))
	for i in 0 ..< n {
		if d.name[i] == 0 {
			n = i
			break
		}
	}
	return string(d.name[:n])
}

@(private)
next_entry :: proc(dir: rawptr) -> (d: ^Dirent, failed: bool) {
	sys_errno()^ = 0
	when ODIN_TEST {
		readdir_calls += 1
		if fault_enumeration_after > 0 && readdir_calls == fault_enumeration_after {
			sys_errno()^ = 5 // EIO
			return nil, true
		}
	}
	d = sys_readdir(dir)
	if d == nil && sys_errno()^ != 0 {
		return nil, true
	}
	return d, false
}

@(private)
free_paths :: proc(paths: ^[dynamic]string, allocator: runtime.Allocator) {
	for p in paths^ {
		delete(p, allocator)
	}
	delete(paths^)
}

// Open the directory. See the file comment for the contract.
open :: proc(dir: string, sink: Sink, allocator := context.allocator) -> (src: Source, err: Error) {
	if !valid_path(dir) {
		return {}, fail(allocator, .Invalid_Directory, "")
	}
	if len(dir) > MAX_PATH_BYTES {
		return {}, fail(allocator, .Path_Too_Long, dir)
	}
	cp: Cpath
	st: Stat
	if sys_stat(cpath_set(&cp, dir), &st) != 0 {
		switch sys_errno()^ {
		case E_NOENT:
			return {}, fail(allocator, .Missing, dir)
		case 20: // ENOTDIR
			return {}, fail(allocator, .Not_Directory, dir)
		}
		return {}, fail(allocator, .Unreadable, dir)
	}
	if st.mode & S_IFMT != S_IFDIR {
		return {}, fail(allocator, .Not_Directory, dir)
	}

	paths := make([dynamic]string, 0, 16, runtime.heap_allocator())
	defer free_paths(&paths, allocator)
	// Paths live on the caller allocator so that failure injection covers them. The array
	// header itself is bookkeeping and uses the heap.
	if e := enumerate(dir, &paths, allocator); e.status != .None {
		return {}, e
	}
	if len(paths) == 0 {
		return {}, fail(allocator, .Empty, dir)
	}
	slice.sort_by(paths[:], path_less)

	deck, derr := pi.deck_open(paths[:], allocator)
	if !pi.error_is_ok(derr) {
		status := Status.Image
		if derr.res == .Out_Of_Memory {
			status = .Out_Of_Memory
		} else if derr.res == .Overflow && derr.index < 0 {
			status = .Overflow
		}
		bad := dir
		if derr.index >= 0 && derr.index < len(paths) {
			bad = paths[derr.index]
		}
		return {}, fail(allocator, status, bad, derr.index, derr)
	}
	if e := attach_layers(deck, paths[:], sink, allocator); e.status != .None {
		d := deck
		pi.deck_destroy(&d)
		return {}, e
	}
	return Source{deck = deck, count = u32(len(paths))}, error_ok()
}

@(private)
enumerate :: proc(dir: string, paths: ^[dynamic]string, allocator: runtime.Allocator) -> Error {
	cp: Cpath
	handle := sys_opendir(cpath_set(&cp, dir))
	if handle == nil {
		return fail(allocator, .Unreadable, dir)
	}
	count_dir_open()
	defer {
		sys_closedir(handle)
		count_dir_close()
	}
	total := u64(0)
	for {
		d, failed := next_entry(handle)
		if failed {
			return fail(allocator, .Enumeration, dir)
		}
		if d == nil {
			break
		}
		name := entry_name(d)
		if name == "." || name == ".." || !is_image_name(name) {
			continue
		}
		if _, fits := joined_len(len(dir), dir[len(dir) - 1] == '/', len(name)); !fits {
			return fail(allocator, .Path_Too_Long, dir)
		}
		full, ok := join(dir, name, allocator)
		if !ok {
			return fail(allocator, .Out_Of_Memory, dir)
		}
		eligible := false
		switch d.kind {
		case DT_REG:
			eligible = true
		case DT_UNKNOWN:
			ls: Stat
			cq: Cpath
			if sys_lstat(cpath_set(&cq, full), &ls) != 0 {
				if sys_errno()^ != E_NOENT {
					delete(full, allocator)
					return fail(allocator, .Enumeration, dir)
				}
			} else {
				eligible = ls.mode & S_IFMT == S_IFREG
			}
		}
		if !eligible {
			delete(full, allocator)
			continue
		}
		if !admit(len(paths), total, len(full)) {
			delete(full, allocator)
			return fail(allocator, .Overflow, dir)
		}
		if _, aerr := append(paths, full); aerr != .None {
			delete(full, allocator)
			return fail(allocator, .Out_Of_Memory, dir)
		}
		total += u64(len(full))
	}
	return error_ok()
}

// On .Ok data is the whole buffer, owned by the caller and released unsliced; the file's
// bytes are data[:read].
@(private)
read_sidecar :: proc(path: string, allocator: runtime.Allocator) -> (data: []u8, read: int, status: Read_Status) {
	cp: Cpath
	fd := sys_open(cpath_set(&cp, path), O_RDONLY | O_NONBLOCK | O_CLOEXEC)
	if fd < 0 {
		if sys_errno()^ == E_NOENT {
			return nil, 0, .Missing
		}
		return nil, 0, .Unreadable
	}
	count_fd_open()
	defer {
		sys_close(fd)
		count_fd_close()
	}
	st: Stat
	if sys_fstat(fd, &st) != 0 {
		return nil, 0, .Unreadable
	}
	if st.mode & S_IFMT != S_IFREG {
		return nil, 0, .Not_Regular
	}
	if st.size < 0 {
		return nil, 0, .Unreadable
	}
	when ODIN_TEST {
		if after_sidecar_stat != nil {
			after_sidecar_stat(path)
		}
	}
	// Read through EOF or the first byte over budget. The size only picks the first buffer:
	// a file that grew since then is followed by growing the buffer.
	limit := MAX_JSON_BYTES + 1
	capacity := int(min(u64(st.size), u64(MAX_JSON_BYTES))) + 1
	buf, merr := make([]u8, capacity, allocator)
	if merr != .None {
		return nil, 0, .Out_Of_Memory
	}
	n: int = 0
	for n < limit {
		if n == len(buf) {
			grown, gerr := make([]u8, min(limit, max(len(buf), 4096) * 2), allocator)
			if gerr != .None {
				delete(buf, allocator)
				return nil, 0, .Out_Of_Memory
			}
			copy(grown, buf)
			delete(buf, allocator)
			buf = grown
		}
		remaining: int = len(buf) - n
		got := read_chunk(fd, rawptr(&buf[n]), c.size_t(remaining))
		if got < 0 {
			if sys_errno()^ == E_INTR {
				continue
			}
			delete(buf, allocator)
			return nil, 0, .Unreadable
		}
		if got == 0 {
			break
		}
		n += int(got)
	}
	if n > MAX_JSON_BYTES {
		delete(buf, allocator)
		return nil, 0, .Oversized
	}
	return buf, n, .Ok
}

@(private)
read_chunk :: proc(fd: c.int, buf: rawptr, n: c.size_t) -> c.ssize_t {
	when ODIN_TEST {
		if read_interrupts > 0 {
			read_interrupts -= 1
			sys_errno()^ = E_INTR
			return -1
		}
	}
	return sys_read(fd, buf, n)
}

@(private)
warn :: proc(sink: Sink, kind: Warning_Kind, path: string, index: int, format: string, args: ..any) {
	if sink.emit == nil {
		return
	}
	buf: [160]u8
	reason := fmt.bprintf(buf[:], format, ..args)
	sink.emit(sink.user, Warning{kind = kind, path = path, page = index, reason = reason})
}

@(private)
attach_layers :: proc(deck: pi.Deck, paths: []string, sink: Sink, allocator: runtime.Allocator) -> Error {
	seen := make(map[string]Sidecar_State, 0, runtime.heap_allocator())
	defer {
		for k in seen {
			delete(k, allocator)
		}
		delete(seen)
	}
	for p, i in paths {
		slash := len(p) - 1
		for slash > 0 && p[slash] != '/' {
			slash -= 1
		}
		name := p[slash + 1:]
		stem := stem_len(name)
		side_len, fits := sidecar_len(len(p), len(name), stem)
		if !fits {
			// Too long to name a sidecar: the page simply has none.
			continue
		}
		scratch := path_allocator()
		side_buf, side_err := make([]u8, side_len, scratch)
		if side_err != .None {
			return fail(allocator, .Out_Of_Memory, p, i)
		}
		defer delete(side_buf, scratch)
		copy(side_buf, p[:slash + 1 + stem])
		copy(side_buf[slash + 1 + stem:], SIDECAR_SUFFIX)
		side := string(side_buf)
		if state, known := seen[side]; known && state == .Bad_Read {
			continue
		}
		data, read, rs := read_sidecar(side, allocator)
		switch rs {
		case .Ok:
		case .Missing:
			continue
		case .Out_Of_Memory:
			return fail(allocator, .Out_Of_Memory, side, i)
		case .Unreadable, .Not_Regular, .Oversized:
			if !remember(&seen, side, .Bad_Read, allocator) {
				return fail(allocator, .Out_Of_Memory, side, i)
			}
			switch rs {
			case .Unreadable:
				warn(sink, .Ocr_Unreadable, side, i, "cannot read the sidecar")
			case .Not_Regular:
				warn(sink, .Ocr_Unreadable, side, i, "the sidecar is not a regular file")
			case .Oversized:
				warn(sink, .Ocr_Oversized, side, i, "the sidecar exceeds %d bytes", MAX_JSON_BYTES)
			case .Ok, .Missing, .Out_Of_Memory:
			}
			continue
		}
		doc, perr := pi.parse_ocr_sidecar(string(data[:read]), allocator)
		delete(data, allocator)
		if perr.res == .Out_Of_Memory {
			return fail(allocator, .Out_Of_Memory, side, i)
		}
		if !pi.error_is_ok(perr) {
			if !remember(&seen, side, .Bad_Read, allocator) {
				return fail(allocator, .Out_Of_Memory, side, i)
			}
			warn(sink, .Ocr_Malformed, side, i, "invalid recognition data: %v", perr)
			continue
		}
		aerr := pi.deck_attach_ocr(deck, u32(i), doc.view)
		pi.ocr_destroy(&doc)
		if aerr.res == .Out_Of_Memory {
			return fail(allocator, .Out_Of_Memory, side, i)
		}
		if !pi.error_is_ok(aerr) {
			if _, known := seen[side]; !known {
				if !remember(&seen, side, .Rejected, allocator) {
					return fail(allocator, .Out_Of_Memory, side, i)
				}
				warn(sink, .Ocr_Rejected, side, i, "the page refused the layer: %v", aerr.status)
			}
		}
	}
	return error_ok()
}

// The allocator of the sidecar path that attach_layers builds for one page.
@(private)
path_allocator :: proc() -> runtime.Allocator {
	when ODIN_TEST {
		if path_allocator_override.procedure != nil {
			return path_allocator_override
		}
	}
	return runtime.heap_allocator()
}

@(private)
remember :: proc(seen: ^map[string]Sidecar_State, side: string, state: Sidecar_State, allocator: runtime.Allocator) -> bool {
	key, err := make([]u8, len(side), allocator)
	if err != .None {
		return false
	}
	copy(key, side)
	seen[string(key)] = state
	return true
}

when ODIN_TEST {
	@(private)
	path_allocator_override: runtime.Allocator
}

when ODIN_TEST {
	Counters :: struct {
		fd_opened, fd_closed, dir_opened, dir_closed: int,
	}

	test_counters :: proc() -> Counters {
		return Counters{fd_opened, fd_closed, dir_opened, dir_closed}
	}

	// Allocate the sidecar paths with this allocator. The zero value restores the heap.
	test_path_allocator :: proc(allocator: runtime.Allocator) {
		path_allocator_override = allocator
	}

	// Run hook after each sidecar's size was taken and before it is read. Nil disables it.
	test_after_sidecar_stat :: proc(hook: proc(path: string)) {
		after_sidecar_stat = hook
	}

	// Make the next n sidecar reads fail with EINTR.
	test_interrupt_reads :: proc(n: int) {
		read_interrupts = n
	}

	test_pending_interrupts :: proc() -> int {
		return read_interrupts
	}

	// Make the nth readdir call from now report an I/O failure. Zero disables the fault.
	test_fail_readdir_at :: proc(n: int) {
		readdir_calls = 0
		fault_enumeration_after = n
	}
}
