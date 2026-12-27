#+build darwin
package rich_media

// Worker steps. The worker thread runs exactly these procedures. They are public because
// odin/rich_media/replay is another package. Hosts never call them.

import "base:runtime"
import "core:sync"
import page "../page"
import ri "../rich_images"

Step :: enum u8 {Idle, Job, Stopped}

// src is borrowed from the entry until work_finish.
Job :: struct {
	id:  u64,
	src: string,
}

// queued, loading and ready count entries. created, taken and freed count bitmaps.
Counts :: struct {
	queued, loading, ready:  int,
	created, taken, freed:   u64,
}

// open_manual opens without a thread. max_ready is the room for finished bitmaps.
open_manual :: proc(l: ^Loader, allocator: runtime.Allocator, max_ready: int) -> bool {
	if l == nil || l.open || max_ready < 0 || allocator.procedure == nil {return false}
	l^ = {allocator = allocator, max_ready = max_ready, open = true}
	return true
}

// work_begin never waits. Idle: no job, or no room for a result.
work_begin :: proc(l: ^Loader) -> (job: Job, step: Step) {
	if l == nil || !l.open {return {}, .Stopped}
	sync.mutex_lock(&l.mutex)
	defer sync.mutex_unlock(&l.mutex)
	return begin_locked(l)
}

// work_finish always takes the bitmap.
work_finish :: proc(l: ^Loader, job: Job, reason: ri.Reason, bitmap: ^page.Rgba_Bitmap) {
	if l == nil || !l.open {
		if bitmap != nil {page.bitmap_destroy(bitmap)}
		return
	}
	sync.mutex_lock(&l.mutex)
	defer sync.mutex_unlock(&l.mutex)
	produced := bitmap != nil && bitmap.pixels != nil
	if produced {l.created += 1}
	for i in 0 ..< MAX_REQUESTS {
		e := l.entries[i]
		if e == nil || e.id != job.id {continue}
		if e.cancelled || l.stopping {
			if produced {page.bitmap_destroy(bitmap); l.freed += 1}
			free_entry(l, i)
			return
		}
		if reason != .None || !produced {
			if produced {page.bitmap_destroy(bitmap); l.freed += 1}
			e.state, e.reason = .Failed, reason if reason != .None else .Unreadable
			return
		}
		e.state = .Ready
		e.bitmap = bitmap^
		bitmap^ = {}
		l.ready_bytes += len(e.bitmap.pixels)
		return
	}
	if produced {page.bitmap_destroy(bitmap); l.freed += 1}
}

// stop: no job starts after it and a late result is freed.
stop :: proc(l: ^Loader) {
	if l == nil || !l.open {return}
	sync.mutex_lock(&l.mutex)
	defer sync.mutex_unlock(&l.mutex)
	l.stopping = true
	sync.cond_broadcast(&l.cond)
}

counts :: proc(l: ^Loader) -> (c: Counts) {
	if l == nil || !l.open {return}
	sync.mutex_lock(&l.mutex)
	defer sync.mutex_unlock(&l.mutex)
	for e in l.entries {
		if e == nil {continue}
		#partial switch e.state {
		case .Queued:
			c.queued += 1
		case .Loading:
			c.loading += 1
		case .Ready:
			c.ready += 1
		}
	}
	c.created, c.taken, c.freed = l.created, l.taken, l.freed
	return
}
