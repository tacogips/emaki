#+build darwin
// cache.odin: asynchronous page bitmap cache for macOS (owner thread plus one render worker).
//
// The wrapper owns one private Cache_Core and never lets another thread touch it. Policy
// decisions, image admission, drops and leases all run on the owner thread; the worker only
// calls Page_Source metadata and render and parks the result in a slot that the owner
// preallocated when the job was dispatched.
//
// Synchronization: one mutex guards the task queue, the done list, the running record and the
// per-source user counts. Two condition variables carry "work or stop" and "a task finished".
// The mutex is never held across a backend call, a join or an allocation made by the backend.
// The allocator given to cache_init must be thread-safe: the worker allocates bitmaps with it.
//
// Source contract: the Page_Source state and table are borrowed. A source stays alive until
// the last consumer of its id is released (the release barrier returns only after every
// physical user, queued or running, has finished) or cache_shutdown returns.
package pdf_cache

import "base:intrinsics"
import "base:runtime"
import "core:math"
import "core:sync"
import "core:thread"
import NS "core:sys/darwin/Foundation"
import gfx "../../vendor/gekko/gpu"
import page "../page"

// The worker pauses before starting another render while this many results are unconsumed.
MAX_OUTSTANDING :: 4

Drop_Proc :: #type proc(state: rawptr, event: Drop)

@(private)
Source_Rec :: struct {
	id:        u64,
	source:    page.Page_Source,
	consumers: int, // owner only
	users:     int, // queued plus running tasks, guarded by the mutex
}

@(private)
Consumer_Rec :: struct {
	id:  Consumer_Id,
	rec: ^Source_Rec,
}

@(private)
Slot_State :: enum u8 {
	Empty,
	Ready,
	Failed,
}

// Preallocated per job. Written by the worker before it appears in the done list.
@(private)
Result_Slot :: struct {
	key:        Cache_Key,
	generation: u64,
	state:      Slot_State,
	res:        page.Resource_Error,
	bitmap:     page.Rgba_Bitmap,
}

@(private)
Task :: struct {
	key:        Cache_Key,
	generation: u64,
	token:      page.Cancel_Token, // retained owner of the task
	source:     page.Page_Source, // by value; borrowed state and table
	rec:        ^Source_Rec,
	slot:       ^Result_Slot,
}

@(private)
Image_Slot :: struct {
	generation: u64,
	image:      ^Image,
}

@(private)
Life :: enum u8 {
	Off,
	On,
}

// Stable address from cache_init until cache_shutdown. All procedures except the worker run on
// the owner thread.
Page_Bitmap_Cache :: struct {
	allocator:        runtime.Allocator,
	core:             Cache_Core,
	device:           ^gfx.Device, // retained, nil for headless
	sources:          [dynamic]^Source_Rec,
	consumers:        [dynamic]Consumer_Rec,
	images:           [dynamic]Image_Slot,
	// shared with the worker, guarded by mu
	mu:               sync.Mutex,
	work_cv:          sync.Cond,
	idle_cv:          sync.Cond,
	queue:            [dynamic]Task,
	done:             [dynamic]^Result_Slot,
	thread:           ^thread.Thread,
	running:          bool,
	running_token:    page.Cancel_Token, // borrowed handle, valid only while running
	running_rec:      ^Source_Rec, // owner of the running task, valid only while running
	stop:             bool,
	// atomic, counted by test builds only: entries into the two waits that end a borrow.
	drain_waits:      int,
	join_waits:       int,
	// owner only
	life:             Life,
	flushing:         bool,
	uploads:          int, // successful texture uploads
	upload_attempts:  int,
	fail_upload_at:   int, // test hook: fail the Nth upload attempt (1-based), 0 = never
}

// device nil selects headless residency (bitmaps stay on the CPU, for source tests). A device
// is retained until shutdown. Starts the worker. Stable storage is required.
cache_init :: proc(c: ^Page_Bitmap_Cache, config: Cache_Config, device: ^gfx.Device, allocator := context.allocator) -> page.Resource_Error {
	c^ = {}
	if res := core_init(&c.core, config, allocator); res != .None {
		return res
	}
	c.allocator = allocator
	c.sources = make([dynamic]^Source_Rec, 0, 0, allocator)
	c.consumers = make([dynamic]Consumer_Rec, 0, 0, allocator)
	c.images = make([dynamic]Image_Slot, 0, 0, allocator)
	c.queue = make([dynamic]Task, 0, 0, allocator)
	c.done = make([dynamic]^Result_Slot, 0, 0, allocator)
	c.device = gfx.retain_device(device)
	c.life = .On
	// The Thread record comes from the cache allocator. A nil init_context makes core:thread
	// give the worker its own default temp allocator and destroy it when the worker exits.
	{
		context.allocator = allocator
		c.thread = thread.create_and_start_with_data(c, worker_main)
	}
	if c.thread == nil {
		cache_shutdown(c)
		return .Out_Of_Memory
	}
	return .None
}

// ---------------------------------------------------------------------------
// Worker

@(private)
worker_main :: proc(data: rawptr) {
	c := (^Page_Bitmap_Cache)(data)
	context.allocator = c.allocator
	for {
		sync.mutex_lock(&c.mu)
		for !c.stop && (len(c.queue) == 0 || len(c.done) >= MAX_OUTSTANDING) {
			sync.cond_wait(&c.work_cv, &c.mu)
		}
		if c.stop {
			sync.mutex_unlock(&c.mu)
			return
		}
		task := c.queue[0]
		ordered_remove(&c.queue, 0)
		c.running = true
		c.running_token = task.token
		c.running_rec = task.rec
		sync.mutex_unlock(&c.mu)

		execute(c, &task)
		// Backend scratch from context.temp_allocator never outlives one render.
		free_all(context.temp_allocator)

		sync.mutex_lock(&c.mu)
		c.running = false
		c.running_token = {}
		c.running_rec = nil
		// Capacity was reserved when the task was dispatched.
		append(&c.done, task.slot)
		task.rec.users -= 1
		sync.cond_broadcast(&c.idle_cv)
		sync.mutex_unlock(&c.mu)
		page.cancel_token_release(&task.token)
	}
}

// Height for a requested width: f32 multiply then divide, round half up, saturate to u32,
// at least one. Metadata must be finite and positive.
@(private)
derive_height :: proc(width_px: u32, w, h: f32) -> (u32, bool) {
	if !(w > 0) || !(h > 0) || math.is_inf(w) || math.is_inf(h) {
		return 0, false
	}
	q := f32(width_px) * h / w
	r := math.round(q)
	if r >= 4294967296 {
		return max(u32), true
	}
	v := u32(r)
	if v < 1 {
		v = 1
	}
	return v, true
}

@(private)
discard_bitmap :: proc(bm: ^page.Rgba_Bitmap) {
	if bm.pixels != nil {
		page.bitmap_destroy(bm)
	}
	bm^ = {}
}

// Runs without the lock. Fills the slot; never allocates anything the owner cannot free.
@(private)
execute :: proc(c: ^Page_Bitmap_Cache, t: ^Task) {
	NS.scoped_autoreleasepool()
	slot := t.slot
	slot.key = t.key
	slot.generation = t.generation
	slot.state = .Failed
	if page.cancel_token_is_cancelled(t.token) {
		return
	}
	meta, present := page.page_source_page_meta(t.source, t.key.page)
	if !present {
		return
	}
	height, ok := derive_height(t.key.width_px, meta.width, meta.height)
	if !ok {
		return
	}
	bm, rerr, res := page.page_source_render(t.source, t.key.page, t.key.width_px, height, &t.token, c.allocator)
	if res != .None {
		discard_bitmap(&bm)
		page.render_error_destroy(&rerr)
		slot.res = res
		return
	}
	if rerr.kind != .None {
		page.render_error_destroy(&rerr)
		discard_bitmap(&bm)
		return
	}
	page.render_error_destroy(&rerr)
	cells := u64(bm.width) * u64(bm.height)
	if bm.width == 0 || bm.height == 0 || cells > u64(max(int)) / 4 || u64(len(bm.pixels)) != cells * 4 {
		discard_bitmap(&bm)
		return
	}
	slot.bitmap = bm
	slot.state = .Ready
}

// ---------------------------------------------------------------------------
// Registration

@(private)
find_source :: proc(c: ^Page_Bitmap_Cache, id: u64) -> ^Source_Rec {
	for r in c.sources {
		if r.id == id {
			return r
		}
	}
	return nil
}

@(private)
find_consumer_rec :: proc(c: ^Page_Bitmap_Cache, id: Consumer_Id) -> int {
	for i in 0 ..< len(c.consumers) {
		if c.consumers[i].id == id {
			return i
		}
	}
	return -1
}

// Register a consumer of the source. The id is page_source_id(source). A live id must always
// be presented with the same state and table (a caller contract; a conflict traps).
cache_register :: proc(c: ^Page_Bitmap_Cache, source: page.Page_Source) -> (Consumer_Id, page.Resource_Error) {
	ensure(c.life == .On, "cache is not initialized")
	sid := page.page_source_id(source)
	if reserve(&c.consumers, len(c.consumers) + 1) != .None {
		return 0, .Out_Of_Memory
	}
	rec := find_source(c, sid)
	fresh := false
	if rec != nil {
		ensure(rec.source.state == source.state && rec.source.table == source.table, "conflicting sources for one live source id")
	} else {
		if reserve(&c.sources, len(c.sources) + 1) != .None {
			return 0, .Out_Of_Memory
		}
		node, e := new(Source_Rec, c.allocator)
		if e != .None {
			return 0, page.resource_from_alloc(e)
		}
		node.id = sid
		node.source = source
		rec = node
		fresh = true
	}
	id, res := register_consumer(&c.core, sid)
	if res != .None {
		if fresh {
			free(rec, c.allocator)
		}
		return 0, res
	}
	if fresh {
		append(&c.sources, rec)
	}
	rec.consumers += 1
	append(&c.consumers, Consumer_Rec{id = id, rec = rec})
	return id, .None
}

cache_set_visible :: proc(c: ^Page_Bitmap_Cache, id: Consumer_Id, visible: bool) {
	ensure(c.life == .On, "cache is not initialized")
	set_visible(&c.core, id, visible)
}

cache_mark_painted :: proc(c: ^Page_Bitmap_Cache, key: Cache_Key) {
	ensure(c.life == .On, "cache is not initialized")
	mark_painted(&c.core, key)
}

// ---------------------------------------------------------------------------
// Requests

@(private)
fail_jobs :: proc(c: ^Page_Bitmap_Cache, jobs: []Job) {
	for j in jobs {
		fail(&c.core, j.key, j.generation)
	}
}

@(private)
free_slot :: proc(c: ^Page_Bitmap_Cache, slot: ^Result_Slot) {
	discard_bitmap(&slot.bitmap)
	free(slot, c.allocator)
}

// Replace the demand and dispatch every eligible job. A failure after the jobs started defers
// them (they never stay Pending without a task) and reports the resource error. A failed start
// leaves the demand in place for a later request.
cache_request :: proc(c: ^Page_Bitmap_Cache, id: Consumer_Id, keys: []Cache_Key) -> page.Resource_Error {
	ensure(c.life == .On, "cache is not initialized")
	if res := set_demand(&c.core, id, keys); res != .None {
		return res
	}
	jobs, res := jobs_to_start(&c.core)
	if res != .None {
		return res
	}
	defer jobs_destroy(&c.core, &jobs)
	n := len(jobs)
	if n == 0 {
		return .None
	}
	// Image table capacity for every job that may still complete.
	image_total, image_ok := page.checked_add(len(c.images), job_count(&c.core))
	if !image_ok || reserve(&c.images, image_total) != .None {
		fail_jobs(c, jobs)
		return .Out_Of_Memory
	}
	slots, e := make([]^Result_Slot, n, c.allocator)
	if e != .None {
		fail_jobs(c, jobs)
		return page.resource_from_alloc(e)
	}
	defer delete(slots, c.allocator)
	for i in 0 ..< n {
		slot, se := new(Result_Slot, c.allocator)
		if se != .None {
			for j in 0 ..< i {
				free_slot(c, slots[j])
			}
			fail_jobs(c, jobs)
			return page.resource_from_alloc(se)
		}
		slots[i] = slot
	}
	sync.mutex_lock(&c.mu)
	running := 1 if c.running else 0
	total, ok := page.checked_add(len(c.queue), n)
	done_total := 0
	if ok {
		inflight, ok2 := page.checked_add(len(c.done), total)
		if ok2 {
			done_total, ok = page.checked_add(inflight, running)
		} else {
			ok = false
		}
	}
	if !ok || reserve(&c.queue, total) != .None || reserve(&c.done, done_total) != .None {
		sync.mutex_unlock(&c.mu)
		for i in 0 ..< n {
			free_slot(c, slots[i])
		}
		fail_jobs(c, jobs)
		return .Out_Of_Memory
	}
	for i in 0 ..< n {
		rec := find_source(c, jobs[i].key.source_id)
		if rec == nil {
			// No live source for the key: the job cannot run.
			fail(&c.core, jobs[i].key, jobs[i].generation)
			free_slot(c, slots[i])
			continue
		}
		rec.users += 1
		append(
			&c.queue,
			Task {
				key = jobs[i].key,
				generation = jobs[i].generation,
				token = page.cancel_token_retain(jobs[i].cancel),
				source = rec.source,
				rec = rec,
				slot = slots[i],
			},
		)
	}
	sync.cond_signal(&c.work_cv)
	sync.mutex_unlock(&c.mu)
	return .None
}

// ---------------------------------------------------------------------------
// Results

@(private)
image_table_find :: proc(c: ^Page_Bitmap_Cache, generation: u64) -> int {
	for i in 0 ..< len(c.images) {
		if c.images[i].generation == generation {
			return i
		}
	}
	return -1
}

// Release the cache's reference of the image with this generation.
@(private)
image_table_release :: proc(c: ^Page_Bitmap_Cache, generation: u64) {
	i := image_table_find(c, generation)
	if i < 0 {
		return
	}
	lease := Image_Lease {
		image = c.images[i].image,
	}
	ordered_remove(&c.images, i)
	image_release(&lease)
}

// Release the payload of every image that left residency without a delivery obligation.
@(private)
sync_retired :: proc(c: ^Page_Bitmap_Cache) {
	for {
		generation, ok := pop_retired(&c.core)
		if !ok {
			return
		}
		image_table_release(c, generation)
	}
}

@(private)
apply_slot :: proc(c: ^Page_Bitmap_Cache, slot: ^Result_Slot) -> page.Resource_Error {
	defer free_slot(c, slot)
	key := slot.key
	generation := slot.generation
	obs := inspect(&c.core, key)
	if obs.lookup != .Pending || obs.generation != generation {
		return .None // stale: rejected before upload
	}
	if slot.state != .Ready {
		fail(&c.core, key, generation)
		return slot.res
	}
	bytes := u64(len(slot.bitmap.pixels))
	c.upload_attempts += 1
	if c.fail_upload_at > 0 && c.upload_attempts == c.fail_upload_at {
		fail(&c.core, key, generation)
		return .Out_Of_Memory
	}
	img, ires := image_create(c, &slot.bitmap, generation)
	if ires != .None {
		fail(&c.core, key, generation)
		return ires
	}
	adm, cres := complete(&c.core, key, generation, bytes)
	if adm == .Inserted {
		// Capacity was reserved when the job was dispatched.
		append(&c.images, Image_Slot{generation = generation, image = img})
	} else {
		lease := Image_Lease {
			image = img,
		}
		image_release(&lease)
	}
	sync_retired(c)
	return cres
}

// Apply the results that are available now and report how many were consumed. The first
// resource error is returned after all of them were applied. Never retries deferred work.
cache_poll :: proc(c: ^Page_Bitmap_Cache) -> (processed: int, res: page.Resource_Error) {
	ensure(c.life == .On, "cache is not initialized")
	sync.mutex_lock(&c.mu)
	budget := len(c.done)
	sync.mutex_unlock(&c.mu)
	for _ in 0 ..< budget {
		sync.mutex_lock(&c.mu)
		if len(c.done) == 0 {
			sync.mutex_unlock(&c.mu)
			break
		}
		slot := c.done[0]
		ordered_remove(&c.done, 0)
		sync.cond_signal(&c.work_cv)
		sync.mutex_unlock(&c.mu)
		processed += 1
		r := apply_slot(c, slot)
		if res == .None {
			res = r
		}
	}
	return
}

// Ready returns an owned lease (release it exactly once); other lookups return an empty one.
// Every call advances the clock, also on a miss.
cache_get :: proc(c: ^Page_Bitmap_Cache, key: Cache_Key) -> (Lookup, Image_Lease, page.Resource_Error) {
	ensure(c.life == .On, "cache is not initialized")
	look, res := get(&c.core, key)
	if res != .None || look != .Ready {
		return look, {}, res
	}
	obs := inspect(&c.core, key)
	i := image_table_find(c, obs.generation)
	ensure(i >= 0, "resident image without payload")
	return .Ready, image_acquire(c.images[i].image), .None
}

// Maintain, deliver every pending drop through the callback (synchronous, not reentrant), then
// release the cache's reference of each delivered image.
cache_flush :: proc(c: ^Page_Bitmap_Cache, state: rawptr, drop: Drop_Proc) {
	ensure(c.life == .On, "cache is not initialized")
	ensure(!c.flushing, "reentrant flush")
	c.flushing = true
	defer c.flushing = false
	maintain(&c.core)
	sync_retired(c)
	for {
		event, ok := pop_drop(&c.core)
		if !ok {
			break
		}
		if drop != nil {
			drop(state, event)
		}
		image_table_release(c, event.generation)
	}
}

// The window is gone: dispose pending events without callbacks.
cache_discard_pending_as_window_closed :: proc(c: ^Page_Bitmap_Cache) {
	ensure(c.life == .On, "cache is not initialized")
	discard_pending_as_window_closed(&c.core)
	sync_retired(c)
}

// ---------------------------------------------------------------------------
// Release and shutdown

@(private)
cancel_and_drop_queued :: proc(c: ^Page_Bitmap_Cache, only: ^Source_Rec) {
	i := len(c.queue)
	for i > 0 {
		i -= 1
		t := &c.queue[i]
		if only != nil && t.rec != only {
			continue
		}
		page.cancel_token_cancel(t.token)
		page.cancel_token_release(&t.token)
		t.rec.users -= 1
		free_slot(c, t.slot)
		ordered_remove(&c.queue, i)
	}
}

// Unknown and repeated ids are no-ops. Releasing the last consumer of a source cancels its
// queued and running work, removes queued borrows and waits until even a detached running
// call has returned, so the caller may close the source afterwards. Events are queued for the
// next flush.
cache_release_consumer :: proc(c: ^Page_Bitmap_Cache, id: Consumer_Id) {
	ensure(c.life == .On, "cache is not initialized")
	ci := find_consumer_rec(c, id)
	if ci < 0 {
		return
	}
	rec := c.consumers[ci].rec
	release_consumer(&c.core, id)
	ordered_remove(&c.consumers, ci)
	rec.consumers -= 1
	if rec.consumers == 0 {
		sync.mutex_lock(&c.mu)
		cancel_and_drop_queued(c, rec)
		// Only the released source's own running job is cancelled; another live source's
		// worker call must stay untouched.
		if c.running && c.running_rec == rec && c.running_token.cell != nil {
			// The core already cancelled it; this covers a job it no longer tracks.
			page.cancel_token_cancel(c.running_token)
		}
		for rec.users > 0 {
			when ODIN_TEST {intrinsics.atomic_add(&c.drain_waits, 1)}
			sync.cond_wait(&c.idle_cv, &c.mu)
		}
		// Discard the finished results of this source (and only this source).
		removed := false
		di := len(c.done)
		for di > 0 {
			di -= 1
			if c.done[di].key.source_id == rec.id {
				free_slot(c, c.done[di])
				ordered_remove(&c.done, di)
				removed = true
			}
		}
		if removed {
			sync.cond_signal(&c.work_cv)
		}
		sync.mutex_unlock(&c.mu)
		for i in 0 ..< len(c.sources) {
			if c.sources[i] == rec {
				ordered_remove(&c.sources, i)
				break
			}
		}
		free(rec, c.allocator)
	}
	sync_retired(c)
}

// Closes intake, cancels, joins the worker, discards every undelivered event and result and
// releases the device. Safe to call twice or after a failed cache_init. Returns only after
// the worker, and so every backend call, has finished.
cache_shutdown :: proc(c: ^Page_Bitmap_Cache) {
	if c.life == .Off {
		return
	}
	sync.mutex_lock(&c.mu)
	cancel_and_drop_queued(c, nil)
	if c.running && c.running_token.cell != nil {
		page.cancel_token_cancel(c.running_token)
	}
	c.stop = true
	sync.cond_broadcast(&c.work_cv)
	sync.mutex_unlock(&c.mu)
	if c.thread != nil {
		when ODIN_TEST {intrinsics.atomic_add(&c.join_waits, 1)}
		thread.join(c.thread)
		thread.destroy(c.thread)
		c.thread = nil
	}
	for slot in c.done {
		free_slot(c, slot)
	}
	for &s in c.images {
		lease := Image_Lease {
			image = s.image,
		}
		image_release(&lease)
	}
	for rec in c.sources {
		free(rec, c.allocator)
	}
	delete(c.sources)
	delete(c.consumers)
	delete(c.images)
	delete(c.queue)
	delete(c.done)
	core_destroy(&c.core)
	gfx.release_device(&c.device)
	c^ = {}
}

// ---------------------------------------------------------------------------
// Observation for tests and coordinators (owner thread only)

cache_core :: proc(c: ^Page_Bitmap_Cache) -> ^Cache_Core {
	return &c.core
}

cache_uploads :: proc(c: ^Page_Bitmap_Cache) -> int {
	return c.uploads
}

// Count of image payloads the cache still holds (residents plus undelivered drops).
cache_payloads :: proc(c: ^Page_Bitmap_Cache) -> int {
	return len(c.images)
}

// Keep the native service timer alive until the last worker result is polled.
// A worker handing off a result updates all three fields under this mutex.
cache_needs_poll :: proc(c: ^Page_Bitmap_Cache) -> bool {
	if c == nil || c.life != .On {return false}
	sync.mutex_lock(&c.mu)
	defer sync.mutex_unlock(&c.mu)
	return c.running || len(c.queue) > 0 || len(c.done) > 0
}
