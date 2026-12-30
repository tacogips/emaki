#+build darwin
package rich_media

// Pictures decoded beside the main loop. One worker opens, reads and decodes one file at a
// time. The main thread only queues, takes finished bitmaps and drops requests.

import "base:runtime"
import "core:strings"
import "core:sync"
import "core:thread"
import NS "core:sys/darwin/Foundation"
import p "core:sys/posix"
import page "../page"
import pimg "../page_images"
import ri "../rich_images"

MAX_REQUESTS :: 64
MAX_ENCODED :: 16 << 20 // equals page_images.MAX_INLINE_ENCODED
EDGE :: 800
MAX_PICTURE :: EDGE * EDGE * 4
MAX_READY :: 4 * MAX_PICTURE
CHUNK :: 1 << 20

@(private)
Entry_State :: enum u8 {Queued, Loading, Ready, Failed}

// All fields are guarded by the loader mutex, except src, which never changes and is
// borrowed by the worker while the entry is Loading.
@(private)
Entry :: struct {
	id:        u64,
	src:       string, // owned
	state:     Entry_State,
	cancelled: bool,
	reason:    ri.Reason,
	bitmap:    page.Rgba_Bitmap, // Ready only
}

// Zero initialize. Stable address from open to close. The allocator must be thread safe.
Loader :: struct {
	allocator:   runtime.Allocator,
	mutex:       sync.Mutex,
	cond:        sync.Cond,
	entries:     [MAX_REQUESTS]^Entry,
	worker:      ^thread.Thread,
	next_id:     u64,
	ready_bytes: int,
	max_ready:   int,
	created:     u64,
	taken:       u64,
	freed:       u64,
	stopping:    bool, // no job starts after it
	open:        bool,
}

// false leaves l zero.
open :: proc(l: ^Loader, allocator: runtime.Allocator) -> bool {
	if !open_manual(l, allocator, MAX_READY) {return false}
	// lifetime: the owner joins in close before it frees the Loader
	l.worker = thread.create_and_start_with_poly_data(l, worker_main)
	if l.worker == nil {
		l^ = {}
		return false
	}
	return true
}

source :: proc(l: ^Loader) -> ri.Picture_Source {
	return {user = l, poll = source_poll, drop = source_drop}
}

pending :: proc(l: ^Loader) -> bool {
	if l == nil || !l.open {return false}
	sync.mutex_lock(&l.mutex)
	defer sync.mutex_unlock(&l.mutex)
	for e in l.entries {
		if e != nil && !e.cancelled {return true}
	}
	return false
}

// Stop, join the worker, free. Repeatable and accepts a zero Loader. A driver that used
// open_manual finishes its job first, as the thread does before it is joined.
close :: proc(l: ^Loader) {
	if l == nil || !l.open {return}
	stop(l)
	if l.worker != nil {
		thread.destroy(l.worker) // joins
		l.worker = nil
	}
	for i in 0 ..< MAX_REQUESTS {
		if l.entries[i] != nil {free_entry(l, i)}
	}
	l^ = {}
}

// The caller holds the mutex or has joined the worker.
@(private)
free_entry :: proc(l: ^Loader, i: int) {
	e := l.entries[i]
	if e.state == .Ready {
		l.ready_bytes -= len(e.bitmap.pixels)
		page.bitmap_destroy(&e.bitmap)
		l.freed += 1
	}
	delete(e.src, l.allocator)
	free(e, l.allocator)
	l.entries[i] = nil
}

@(private)
find :: proc(l: ^Loader, src: string) -> int {
	for e, i in l.entries {
		if e != nil && !e.cancelled && e.src == src {return i}
	}
	return -1
}

@(private)
source_poll :: proc(user: rawptr, src: string) -> (out: ri.Picture) {
	l := (^Loader)(user)
	if l == nil || !l.open {return {state = .Failed, reason = .Unreadable}}
	sync.mutex_lock(&l.mutex)
	defer sync.mutex_unlock(&l.mutex)
	if at := find(l, src); at >= 0 {
		e := l.entries[at]
		#partial switch e.state {
		case .Ready:
			out = {state = .Ready, bitmap = e.bitmap}
			l.ready_bytes -= len(e.bitmap.pixels)
			e.bitmap = {}
			e.state = .Failed // free_entry must not release the transferred bitmap
			l.taken += 1
			free_entry(l, at)
			sync.cond_signal(&l.cond) // room for the next result
		case .Failed:
			out = {state = .Failed, reason = e.reason}
			free_entry(l, at)
		}
		return
	}
	// A full table returns Loading and stores nothing: the caller asks again.
	for i in 0 ..< MAX_REQUESTS {
		if l.entries[i] != nil {continue}
		if l.stopping || l.next_id == max(u64) {return}
		e, err := new(Entry, l.allocator)
		if err != nil {return {state = .Failed, reason = .Unreadable}}
		text, terr := strings.clone(src, l.allocator)
		if terr != nil {
			free(e, l.allocator)
			return {state = .Failed, reason = .Unreadable}
		}
		l.next_id += 1
		e^ = {id = l.next_id, src = text}
		l.entries[i] = e
		sync.cond_signal(&l.cond)
		return
	}
	return
}

@(private)
source_drop :: proc(user: rawptr, src: string) {
	l := (^Loader)(user)
	if l == nil || !l.open {return}
	sync.mutex_lock(&l.mutex)
	defer sync.mutex_unlock(&l.mutex)
	at := find(l, src)
	if at < 0 {return}
	e := l.entries[at]
	if e.state == .Loading {
		e.cancelled = true // the worker frees it
		return
	}
	free_entry(l, at)
	sync.cond_signal(&l.cond) // a dropped Ready result makes room
}

// The caller holds the mutex. The oldest queued request goes first.
@(private)
begin_locked :: proc(l: ^Loader) -> (job: Job, step: Step) {
	if l.stopping {return {}, .Stopped}
	if l.ready_bytes > l.max_ready - MAX_PICTURE {return {}, .Idle}
	best: ^Entry
	for e in l.entries {
		if e != nil && e.state == .Queued && (best == nil || e.id < best.id) {best = e}
	}
	if best == nil {return {}, .Idle}
	best.state = .Loading
	return {id = best.id, src = best.src}, .Job
}

@(private)
worker_main :: proc(l: ^Loader) {
	for {
		sync.mutex_lock(&l.mutex)
		job, step := begin_locked(l)
		// The mutex is held from the decision to the wait, so no wake is lost.
		for step == .Idle {
			sync.cond_wait(&l.cond, &l.mutex)
			job, step = begin_locked(l)
		}
		sync.mutex_unlock(&l.mutex)
		if step == .Stopped {break}
		reason, bitmap := load(l, job)
		work_finish(l, job, reason, &bitmap)
		free_all(context.temp_allocator)
	}
}

@(private)
abandoned :: proc(l: ^Loader, id: u64) -> bool {
	sync.mutex_lock(&l.mutex)
	defer sync.mutex_unlock(&l.mutex)
	if l.stopping {return true}
	for e in l.entries {
		if e != nil && e.id == id {return e.cancelled}
	}
	return true
}

// Open, read in chunks and decode, without the lock. The result bitmap uses the loader
// allocator, because the main thread releases it.
@(private)
load :: proc(l: ^Loader, job: Job) -> (reason: ri.Reason, bitmap: page.Rgba_Bitmap) {
	NS.scoped_autoreleasepool()
	if len(job.src) == 0 {return .Not_Found, {}}
	if strings.index_byte(job.src, 0) >= 0 {return .Not_Found, {}}
	name, nerr := strings.clone_to_cstring(job.src, l.allocator)
	if nerr != nil {return .Unreadable, {}}
	defer delete(name, l.allocator)
	fd := p.open(name, {.CLOEXEC, .NONBLOCK})
	if fd < 0 {
		e := p.errno()
		return .Not_Found if e == .ENOENT || e == .ENOTDIR else .Unreadable, {}
	}
	defer _ = p.close(fd)
	st: p.stat_t
	if p.fstat(fd, &st) != .OK {return .Unreadable, {}}
	if transmute(u16)st.st_mode & 0o170000 != 0o100000 {return .Not_A_File, {}}
	if st.st_size > MAX_ENCODED {return .Too_Large, {}}
	if abandoned(l, job.id) {return .Unreadable, {}}
	data, derr := make([]u8, MAX_ENCODED + 1, l.allocator)
	if derr != nil {return .Unreadable, {}}
	defer delete(data, l.allocator)
	n := 0
	for n < len(data) {
		got := p.read(fd, raw_data(data[n:]), uint(min(CHUNK, len(data) - n)))
		if got < 0 {
			if p.errno() == .EINTR {continue}
			return .Unreadable, {}
		}
		if got == 0 {break}
		n += int(got)
		if abandoned(l, job.id) {return .Unreadable, {}}
	}
	if n > MAX_ENCODED {return .Too_Large, {}}
	if n == 0 {return .Not_An_Image, {}}
	bm, ok := pimg.thumbnail(data[:n], EDGE, u64(MAX_PICTURE), l.allocator)
	if !ok {return .Not_An_Image, {}}
	return .None, bm
}
