#+build darwin
package recovery

import "base:runtime"
import "core:strings"
import "core:sync"
import "core:thread"
import "core:time"

INTERVAL_NS :: 750 * 1_000_000
TICK_NS :: 200 * 1_000_000
OWNERS_MAX :: 8

Snapshot :: struct {
	generation: u64,
	committed, marked: string,
	mark_from, mark_to: int,
	data: rawptr, // lifetime: owned by this snapshot and destroyed by release
	encode: proc(data: rawptr, allocator: runtime.Allocator) -> (string, bool),
	release: proc(data: rawptr, allocator: runtime.Allocator),
}

Capture :: enum u8 {Ready, Later, Failed}
Owner :: struct {
	user: rawptr, // lifetime: borrowed until owner_unbind or keeper_close
	generation: proc(user: rawptr) -> u64,
	capture: proc(user: rawptr, out: ^Snapshot, allocator: runtime.Allocator) -> Capture,
}
Owner_Id :: distinct int
Status :: enum u8 {Off, Clean, Pending, Kept, Failed}

@(private)
Kind :: enum u8 {Bind, Keep, Save, Discard, Adopt, Unbind}

@(private)
Job :: struct {
	kind: Kind,
	index: int,
	ticket: u64,
	snapshot: Snapshot,
	key: Key,
	key_kind: [16]u8,
	key_len: int,
	file: string,
	ref: Ref,
	base: Digest,
	fault: Fault,
}

@(private)
Owner_State :: struct {
	owner: Owner,
	ticket, generation: u64,
	last_ns: i64,
	tried: bool,
	status: Status,
	err: Error,
	setup_failed, discarded: bool,
	discarded_generation: u64,
}

@(private)
Body_Stamp :: struct {
	body, marked: Digest,
	from, to: int,
}

@(private)
Worker_State :: struct {
	document, base, stored: Digest,
	kind: [16]u8,
	kind_len: int,
	untitled, has_stored, has_kept, drop_pending: bool,
	ref: Ref,
	kept: Body_Stamp,
}

Keeper :: struct {
	allocator: runtime.Allocator,
	base, below: string,
	thread: ^thread.Thread,
	setup: Error,
	sealed, stopping: bool,
	cursor: int,
	mutex: sync.Mutex,
	wake: sync.Cond,
	queue: [2 * OWNERS_MAX]Job,
	count: int,
	owners: [OWNERS_MAX]Owner_State,
	store_mutex: sync.Mutex,
	store: Store,
	fault: Fault, // used only by test builds
	single_capture: bool, // exercises one capture per turn without depending on wall time
}

snapshot_destroy :: proc(s: ^Snapshot, allocator: runtime.Allocator) {
	if s.release != nil do s.release(s.data, allocator)
	if s.committed != "" do delete(s.committed, allocator)
	if s.marked != "" do delete(s.marked, allocator)
	s^ = {}
}

keeper_open :: proc(k: ^Keeper, base, below: string, allocator := context.allocator) -> Error {
	k.allocator = allocator
	base_copy, base_err := strings.clone(base, allocator)
	if base_err != nil {
		k.setup = .Memory
		return k.setup
	}
	below_copy, below_err := strings.clone(below, allocator)
	if below_err != nil {
		delete(base_copy, allocator)
		k.setup = .Memory
		return k.setup
	}
	k.base, k.below = base_copy, below_copy
	// lifetime: k is pinned by the host until keeper_close joins the worker.
	k.thread = thread.create_and_start_with_poly_data(k, keeper_worker)
	if k.thread == nil {
		k.setup = .Memory
		return k.setup
	}
	k.setup = .None
	return .None
}

keeper_close :: proc(k: ^Keeper) {
	if k.thread != nil {
		sync.mutex_lock(&k.mutex)
		k.stopping = true
		sync.cond_broadcast(&k.wake)
		sync.mutex_unlock(&k.mutex)
		thread.destroy(k.thread)
	}
	close(&k.store)
	if k.base != "" do delete(k.base, k.allocator)
	if k.below != "" do delete(k.below, k.allocator)
	k^ = {}
}

@(private)
ensure_store :: proc(k: ^Keeper) -> Error {
	if k.store.opened do return .None
	if k.setup != .None do return k.setup
	return open(&k.store, k.base, k.below, k.allocator)
}

@(private)
put_job :: proc(k: ^Keeper, job: ^Job, cancel_keep := false) {
	cancelled: Snapshot
	sync.mutex_lock(&k.mutex)
	if cancel_keep {
		for i in 0..<k.count {
			if k.queue[i].index != job.index || k.queue[i].kind != .Keep do continue
			cancelled = k.queue[i].snapshot
			copy(k.queue[i:k.count - 1], k.queue[i + 1:k.count])
			k.count -= 1
			k.queue[k.count] = {}
			break
		}
	}
	for k.count == len(k.queue) do sync.cond_wait(&k.wake, &k.mutex)
	o := &k.owners[job.index]
	o.ticket += 1
	o.generation = job.snapshot.generation
	o.status, o.err = .Pending, .None
	job.ticket = o.ticket
	when ODIN_TEST { job.fault = k.fault }
	k.queue[k.count] = job^
	k.count += 1
	job^ = {}
	sync.cond_broadcast(&k.wake)
	sync.mutex_unlock(&k.mutex)
	snapshot_destroy(&cancelled, k.allocator)
}

@(private)
key_job :: proc(k: ^Keeper, index: int, kind: Kind, key: Key, file: string, stored: Snapshot) -> bool {
	job := Job{index = index, kind = kind, snapshot = stored, key = key}
	job.key.kind = ""
	err: runtime.Allocator_Error
	if k.thread != nil && valid_kind(key.kind) {
		job.file, err = strings.clone(file, k.allocator)
		if err == nil {
			copy(job.key_kind[:], key.kind)
			job.key_len = len(key.kind)
			put_job(k, &job, kind == .Save)
			return true
		}
	}
	snapshot_destroy(&job.snapshot, k.allocator)
	sync.mutex_lock(&k.mutex)
	o := &k.owners[index]
	o.ticket += 1
	o.setup_failed = true
	o.status, o.err = .Failed, .Memory
	sync.mutex_unlock(&k.mutex)
	return false
}

owner_bind :: proc(k: ^Keeper, o: Owner, key: Key, file: string, stored: Snapshot) -> Owner_Id {
	if k.allocator.procedure != nil && o.generation != nil && o.capture != nil {
		for &slot, i in k.owners {
			if slot.owner.capture != nil do continue
			slot.owner = o
			slot.tried = false
			slot.setup_failed, slot.discarded = false, false
			_ = key_job(k, i, .Bind, key, file, stored)
			return Owner_Id(i + 1)
		}
	}
	copy := stored
	snapshot_destroy(&copy, k.allocator)
	return 0
}

@(private)
index_of :: proc(k: ^Keeper, id: Owner_Id) -> (int, bool) {
	i := int(id) - 1
	return i, i >= 0 && i < OWNERS_MAX && k.owners[i].owner.capture != nil
}

owner_unbind :: proc(k: ^Keeper, id: Owner_Id) {
	i, ok := index_of(k, id)
	if !ok do return
	if k.thread != nil {
		job := Job{index = i, kind = .Unbind}
		put_job(k, &job)
	}
	k.owners[i].owner = {}
}

owner_saved :: proc(k: ^Keeper, id: Owner_Id, key: Key, file: string, stored: Snapshot) {
	i, ok := index_of(k, id)
	if ok {
		k.owners[i].setup_failed, k.owners[i].discarded = false, false
		_ = key_job(k, i, .Save, key, file, stored)
		return
	}
	copy := stored
	snapshot_destroy(&copy, k.allocator)
}

owner_discard :: proc(k: ^Keeper, id: Owner_Id) {
	i, ok := index_of(k, id)
	if !ok || k.thread == nil do return
	o := &k.owners[i].owner
	job := Job{index = i, kind = .Discard}
	job.snapshot.generation = o.generation(o.user)
	k.owners[i].discarded, k.owners[i].discarded_generation = true, job.snapshot.generation
	put_job(k, &job, true)
}

owner_adopt :: proc(k: ^Keeper, id: Owner_Id, r: ^Record) {
	i, ok := index_of(k, id)
	if !ok || k.thread == nil do return
	o := &k.owners[i].owner
	k.owners[i].discarded = false
	job := Job{index = i, kind = .Adopt, ref = r.ref, base = r.base}
	job.snapshot.generation = o.generation(o.user)
	put_job(k, &job, true)
}

@(private)
state :: proc(k: ^Keeper, i: int) -> (Status, Error, u64) {
	sync.mutex_lock(&k.mutex)
	defer sync.mutex_unlock(&k.mutex)
	o := &k.owners[i]
	return o.status, o.err, o.generation
}

// Replacement is safe only when the current generation is stored or in a record.
may_replace :: proc "contextless" (status: Status, captured, current: u64) -> bool {
	return captured == current && (status == .Clean || status == .Kept)
}

owner_settled :: proc(k: ^Keeper, id: Owner_Id) -> bool {
	i, ok := index_of(k, id)
	if !ok do return false
	o := &k.owners[i]
	status, _, captured := state(k, i)
	return may_replace(status, captured, o.owner.generation(o.owner.user))
}

owner_retry :: proc(k: ^Keeper, id: Owner_Id) {
	i, ok := index_of(k, id)
	if ok { k.owners[i].tried = false }
}

owner_status :: proc(k: ^Keeper, id: Owner_Id) -> (Status, Error) {
	i, ok := index_of(k, id)
	if !ok do return .Off, .None
	s, err, _ := state(k, i)
	return s, err
}

@(private)
snapshot_owner :: proc(k: ^Keeper, i: int, generation: u64, now_ns: i64) -> Error {
	o := &k.owners[i]
	if o.setup_failed do return .Memory
	o.tried, o.last_ns = true, now_ns
	if o.discarded && o.discarded_generation == generation {
		owner_discard(k, Owner_Id(i + 1))
		return .None
	}
	o.discarded = false
	job := Job{index = i, kind = .Keep}
	result := o.owner.capture(o.owner.user, &job.snapshot, k.allocator)
	if result != .Ready {
		snapshot_destroy(&job.snapshot, k.allocator)
		err := Error.Memory if result == .Failed else Error.Busy
		sync.mutex_lock(&k.mutex)
		o.status, o.err = .Failed, err
		sync.mutex_unlock(&k.mutex)
		return err
	}
	job.snapshot.generation = generation
	put_job(k, &job)
	return .None
}

tick :: proc(k: ^Keeper, now_ns: i64) {
	if k.thread == nil || k.sealed do return
	start := time.tick_now()
	for _ in 0..<OWNERS_MAX {
		i := k.cursor
		k.cursor = (k.cursor + 1) % OWNERS_MAX
		o := &k.owners[i]
		if o.owner.capture == nil || o.setup_failed ||
		   (o.tried && now_ns >= o.last_ns && now_ns - o.last_ns < INTERVAL_NS) {
			continue
		}
		s, _, captured := state(k, i)
		if s == .Pending do continue
		gen := o.owner.generation(o.owner.user)
		if gen == captured && s != .Failed do continue
		_ = snapshot_owner(k, i, gen, now_ns)
		when ODIN_TEST {if k.single_capture {break}}
		if time.tick_since(start) >= time.Millisecond do break
	}
}

@(private)
pending :: proc(k: ^Keeper) -> bool {
	for &o in k.owners {
		if o.owner.capture != nil && o.status == .Pending do return true
	}
	return false
}

@(private)
wait_pending :: proc(k: ^Keeper, start: time.Tick, wait_ns: i64) -> bool {
	sync.mutex_lock(&k.mutex)
	defer sync.mutex_unlock(&k.mutex)
	for pending(k) {
		left := time.Duration(wait_ns) - time.tick_since(start)
		if left <= 0 do return false
		if !sync.cond_wait_with_timeout(&k.wake, &k.mutex, left) do return !pending(k)
	}
	return true
}

flush :: proc(k: ^Keeper, wait_ns: i64) -> Error {
	start := time.tick_now()
	if !wait_pending(k, start, wait_ns) do return .Busy
	failure := Error.None
	for &o, i in k.owners {
		if o.owner.capture == nil do continue
		status, _, captured := state(k, i)
		gen := o.owner.generation(o.owner.user)
		if gen == captured && (status == .Clean || status == .Kept) do continue
		err := snapshot_owner(k, i, gen, o.last_ns)
		if failure == .None do failure = err
	}
	if !wait_pending(k, start, wait_ns) && failure == .None do failure = .Busy
	if failure != .None do return failure
	for &o, i in k.owners {
		if o.owner.capture == nil do continue
		s, err, _ := state(k, i)
		if s == .Failed do return err
	}
	return .None
}

seal :: proc(k: ^Keeper) {
	k.sealed = true
}

offer :: proc(k: ^Keeper, kind: string, document: Maybe(Digest), limit: int, allocator := context.allocator) -> (Found, Error) {
	sync.mutex_lock(&k.store_mutex)
	defer sync.mutex_unlock(&k.store_mutex)
	err := ensure_store(k)
	if err != .None do return {}, err
	return find(&k.store, kind, document, limit, allocator)
}

drop_record :: proc(k: ^Keeper, r: ^Record) -> Error {
	sync.mutex_lock(&k.store_mutex)
	defer sync.mutex_unlock(&k.store_mutex)
	err := ensure_store(k)
	if err != .None do return err
	ref := r.ref
	return drop(&k.store, &ref)
}

@(private)
keeper_worker :: proc(k: ^Keeper) {
	owners: [OWNERS_MAX]Worker_State
	for {
		sync.mutex_lock(&k.mutex)
		for k.count == 0 && !k.stopping do sync.cond_wait(&k.wake, &k.mutex)
		if k.count == 0 {
			sync.mutex_unlock(&k.mutex)
			return
		}
		job := k.queue[0]
		copy(k.queue[:k.count - 1], k.queue[1:k.count])
		k.count -= 1
		k.queue[k.count] = {}
		sync.cond_broadcast(&k.wake)
		sync.mutex_unlock(&k.mutex)

		when ODIN_TEST { test_fault = job.fault }
		status, err := perform(k, &owners[job.index], &job)
		snapshot_destroy(&job.snapshot, k.allocator)
		if job.file != "" do delete(job.file, k.allocator)
		free_all(context.temp_allocator)

		sync.mutex_lock(&k.mutex)
		o := &k.owners[job.index]
		if o.ticket == job.ticket { o.status, o.err = status, err }
		sync.cond_broadcast(&k.wake)
		sync.mutex_unlock(&k.mutex)
	}
}

@(private)
worker_drop :: proc(k: ^Keeper, w: ^Worker_State) -> Error {
	if w.ref.len == 0 {
		w.drop_pending = false
		return .None
	}
	w.drop_pending = true
	sync.mutex_lock(&k.store_mutex)
	defer sync.mutex_unlock(&k.store_mutex)
	err := ensure_store(k)
	if err != .None do return err
	err = drop(&k.store, &w.ref)
	if err == .Changed || err == .Absent do err = .None
	if err == .None {w.has_kept, w.drop_pending = false, false}
	return err
}

@(private)
perform :: proc(k: ^Keeper, w: ^Worker_State, job: ^Job) -> (Status, Error) {
	s := &job.snapshot
	switch job.kind {
	case .Unbind:
		w^ = {}
		return .Off, .None
	case .Adopt:
		w.ref, w.base, w.has_kept, w.drop_pending = job.ref, job.base, false, false
		return .Kept, .None
	case .Discard:
		err := worker_drop(k, w)
		return (.Clean if err == .None else .Failed), err
	case .Bind, .Save, .Keep:
		// These jobs may have a structured body to encode.
	}
	body := s.committed
	is_encoded := false
	defer if is_encoded && body != "" { delete(body, k.allocator) }
	if s.encode != nil {
		ok: bool
		body, ok = s.encode(s.data, k.allocator)
		if !ok do return .Failed, .Memory
		is_encoded = true
	}
	body_digest := digest(body)
	if job.kind == .Bind || job.kind == .Save {
		if job.kind == .Bind do w^ = {}
		w.document, w.untitled = job.key.document, job.key.untitled
		w.kind, w.kind_len = job.key_kind, job.key_len
		w.stored, w.has_stored = body_digest, true
		w.base = {} if job.key.untitled else digest(job.file)
		err := worker_drop(k, w)
		return (.Clean if err == .None else .Failed), err
	}
	if w.kind_len == 0 do return .Failed, .Invalid
	if w.drop_pending {
		err := worker_drop(k, w)
		if err != .None do return .Failed, err
	}
	if w.has_stored && s.marked == "" && s.mark_from == s.mark_to && body_digest == w.stored {
		err := worker_drop(k, w)
		return (.Clean if err == .None else .Failed), err
	}

	stamp := Body_Stamp{body_digest, digest(s.marked), s.mark_from, s.mark_to}
	if w.has_kept && stamp == w.kept do return .Kept, .None
	key := Key{string(w.kind[:w.kind_len]), w.document, w.untitled}
	content := Content{body, s.marked, s.mark_from, s.mark_to, s.generation, w.base}
	sync.mutex_lock(&k.store_mutex)
	defer sync.mutex_unlock(&k.store_mutex)
	err := ensure_store(k)
	if err == .None do err = keep(&k.store, key, content, &w.ref)
	if err != .None {
		w.has_kept = false
		return .Failed, err
	}
	w.kept, w.has_kept = stamp, true
	return .Kept, .None
}

// Makes an owned copy that the keeper can hand to its worker.
text_snapshot :: proc(text, marked: string, from, to: int, generation: u64, allocator: runtime.Allocator) -> (Snapshot, bool) {
	committed, text_err := strings.clone(text, allocator)
	if text_err != nil do return {}, false
	mark, mark_err := strings.clone(marked, allocator)
	if mark_err != nil {
		delete(committed, allocator)
		return {}, false
	}
	return {generation = generation, committed = committed, marked = mark, mark_from = from, mark_to = to}, true
}
