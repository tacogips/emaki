package element_host

// host.odin: host-scoped admission, revisions, mounts and bounded retirement.
//
// A host owns the latest reported rows of one revision plus a FIFO of at most TOMBSTONES
// hidden mounts of deleted keys (same revision only). A mount is attached to exactly one
// current row or one FIFO entry. Every acquired mount is retired exactly once.

import "base:runtime"
import "core:unicode/utf8"

Mount :: struct {
	handle: rawptr,
	serial: u64, // per-host mount number, zero means cold
}

@(private)
Row :: struct {
	key:   Key, // kind and payload are individually owned
	mount: Mount,
}

Host_State :: struct {
	next:       ^Host_State,
	serial:     u64,
	has_rev:    bool,
	rev:        u64,
	visible:    bool,
	rows:       []Row,
	fifo:       [TOMBSTONES]Row,
	fifo_len:   int,
	last_mount: u64, // last assigned per-host mount number
}

@(private)
Plan_Kind :: enum u8 {
	Cold,
	Keep,
	Restore,
}

@(private)
Plan :: struct {
	kind: Plan_Kind,
	idx:  int,
}

// ---------------------------------------------------------------------------
// Key storage

@(private)
clone_key :: proc(k: Key, allocator: runtime.Allocator) -> (out: Key, ok: bool) {
	kind, kok := clone_string(k.kind, allocator)
	if !kok {
		return {}, false
	}
	payload, pok := clone_string(k.payload, allocator)
	if !pok {
		free_string(kind, allocator)
		return {}, false
	}
	return Key{k.id, kind, payload}, true
}

@(private)
free_key :: proc(allocator: runtime.Allocator, k: Key) {
	free_string(k.kind, allocator)
	free_string(k.payload, allocator)
}

@(private)
find_host :: proc(r: ^Registry, h: Host) -> ^Host_State {
	if h.incarnation != r.incarnation || h.serial == 0 {
		return nil
	}
	for hs := r.head; hs != nil; hs = hs.next {
		if hs.serial == h.serial {
			return hs
		}
	}
	return nil
}

@(private)
retire_row :: proc(r: ^Registry, row: Row) {
	if row.mount.serial == 0 {
		return
	}
	rt := route_for(r, row.key.kind)
	if rt != nil && rt.retire != nil {
		rt.retire(rt.user, row.mount.handle)
	}
}

// ---------------------------------------------------------------------------
// Open, visibility, release

// open starts a visible, unreported host. Routing freezes while any host is open.
open :: proc(r: ^Registry) -> (Host, Error) {
	if err := enter_live(r); err != .None {
		return {}, err
	}
	defer leave(r)
	if r.last_serial == max(u64) {
		return {}, .Overflow
	}
	hs, merr := new(Host_State, r.allocator)
	if merr != nil {
		return {}, .Out_Of_Memory
	}
	r.last_serial += 1
	hs.serial = r.last_serial
	hs.visible = true
	if r.tail == nil {
		r.head = hs
	} else {
		r.tail.next = hs
	}
	r.tail = hs
	r.open_hosts += 1
	return Host{r.incarnation, hs.serial}, .None
}

// close_host retires mounts in report order then FIFO front to back, invalidates the host
// and notifies renderers last. It needs no allocation.
@(private)
close_host :: proc(r: ^Registry, hs: ^Host_State) {
	for row in hs.rows {
		retire_row(r, row)
		free_key(r.allocator, row.key)
	}
	delete(hs.rows, r.allocator)
	for f in 0 ..< hs.fifo_len {
		retire_row(r, hs.fifo[f])
		free_key(r.allocator, hs.fifo[f].key)
	}
	if r.head == hs {
		r.head = hs.next
		if r.tail == hs {
			r.tail = nil
		}
	} else {
		prev := r.head
		for prev.next != hs {
			prev = prev.next
		}
		prev.next = hs.next
		if r.tail == hs {
			r.tail = prev
		}
	}
	h := Host{r.incarnation, hs.serial}
	free(hs, r.allocator)
	r.open_hosts -= 1
	notify_release(r, h)
}

// release is terminal. A second release returns Stale without effects.
release :: proc(r: ^Registry, h: Host) -> Error {
	if err := enter_live(r); err != .None {
		return err
	}
	defer leave(r)
	hs := find_host(r, h)
	if hs == nil {
		return .Stale
	}
	close_host(r, hs)
	return .None
}

// set_visible changes host visibility at the current revision. Repeated values are silent.
set_visible :: proc(r: ^Registry, h: Host, rev: u64, visible: bool) -> Error {
	if err := enter_live(r); err != .None {
		return err
	}
	defer leave(r)
	hs := find_host(r, h)
	if hs == nil || !hs.has_rev || hs.rev != rev {
		return .Stale
	}
	if hs.visible == visible {
		return .None
	}
	hs.visible = visible
	for row in hs.rows {
		if row.mount.serial == 0 {
			continue
		}
		rt := route_for(r, row.key.kind)
		if rt != nil && rt.visibility != nil {
			rt.visibility(rt.user, row.mount.handle, visible)
		}
	}
	return .None
}

// ---------------------------------------------------------------------------
// Report

// report replaces the ordered set of reported keys. Staging allocates first; the commit
// publishes state, delivers effects from still-valid old storage, frees displaced storage
// and notifies renderers last.
report :: proc(r: ^Registry, h: Host, rev: u64, keys: []Key) -> Error {
	if err := enter_live(r); err != .None {
		return err
	}
	defer leave(r)
	hs := find_host(r, h)
	if hs == nil {
		return .Stale
	}
	if hs.has_rev && rev < hs.rev {
		return .Stale
	}
	for k in keys {
		if !valid_kind(k.kind) || !utf8.valid_string(k.payload) {
			return .Invalid
		}
	}
	for i in 1 ..< len(keys) {
		for j in 0 ..< i {
			if keys[i].id == keys[j].id {
				return .Duplicate_Id
			}
		}
	}
	n := len(keys)
	if n > max(int) / size_of(Row) {
		return .Overflow
	}
	same := hs.has_rev && rev == hs.rev
	old := hs.rows

	plan: []Plan
	kept: []bool
	new_rows: []Row
	q: []Row
	taken: [TOMBSTONES]bool
	cloned := 0
	committed := false
	defer {
		delete(plan, r.allocator)
		delete(kept, r.allocator)
		if !committed {
			for i in 0 ..< cloned {
				if plan[i].kind == .Cold {
					free_key(r.allocator, new_rows[i].key)
				}
			}
			delete(new_rows, r.allocator)
			delete(q, r.allocator)
		}
	}
	merr: runtime.Allocator_Error
	if plan, merr = make([]Plan, n, r.allocator); merr != nil {
		return .Out_Of_Memory
	}
	if kept, merr = make([]bool, len(old), r.allocator); merr != nil {
		return .Out_Of_Memory
	}
	if new_rows, merr = make([]Row, n, r.allocator); merr != nil {
		return .Out_Of_Memory
	}
	restored := 0
	for i in 0 ..< n {
		key := keys[i]
		found := false
		if same {
			for j in 0 ..< len(old) {
				if keys_equal(old[j].key, key) {
					plan[i] = Plan{.Keep, j}
					kept[j] = true
					found = true
					break
				}
			}
			if !found {
				for f in 0 ..< hs.fifo_len {
					if keys_equal(hs.fifo[f].key, key) {
						plan[i] = Plan{.Restore, f}
						taken[f] = true
						restored += 1
						found = true
						break
					}
				}
			}
		}
		if !found {
			plan[i] = Plan{.Cold, 0}
			copy_key, ok := clone_key(key, r.allocator)
			if !ok {
				return .Out_Of_Memory
			}
			new_rows[i].key = copy_key
		}
		cloned = i + 1
	}
	if same {
		deleted_mounted := 0
		for j in 0 ..< len(old) {
			if !kept[j] && old[j].mount.serial != 0 {
				deleted_mounted += 1
			}
		}
		if qlen := (hs.fifo_len - restored) + deleted_mounted; qlen > 0 {
			if q, merr = make([]Row, qlen, r.allocator); merr != nil {
				return .Out_Of_Memory
			}
		}
	}

	// Commit: nothing below can fail.
	committed = true
	if same {
		qi := 0
		for f in 0 ..< hs.fifo_len {
			if !taken[f] {
				q[qi] = hs.fifo[f]
				qi += 1
			}
		}
		hide_from := qi
		for j in 0 ..< len(old) {
			if kept[j] {
				continue
			}
			if old[j].mount.serial != 0 {
				q[qi] = old[j]
				qi += 1
			} else {
				free_key(r.allocator, old[j].key)
			}
		}
		for i in 0 ..< n {
			switch plan[i].kind {
			case .Cold:
			case .Keep:
				new_rows[i] = old[plan[i].idx]
			case .Restore:
				new_rows[i] = hs.fifo[plan[i].idx]
			}
		}
		retained := min(TOMBSTONES, len(q))
		excess := len(q) - retained
		hs.rows = new_rows
		hs.fifo = {}
		copy(hs.fifo[:], q[excess:])
		hs.fifo_len = retained
		hs.rev = rev
		delete(old, r.allocator)
		if hs.visible {
			for hi in hide_from ..< len(q) {
				rt := route_for(r, q[hi].key.kind)
				if rt != nil && rt.visibility != nil {
					rt.visibility(rt.user, q[hi].mount.handle, false)
				}
			}
			for i in 0 ..< n {
				if plan[i].kind == .Restore {
					rt := route_for(r, new_rows[i].key.kind)
					if rt != nil && rt.visibility != nil {
						rt.visibility(rt.user, new_rows[i].mount.handle, true)
					}
				}
			}
		}
		for ei in 0 ..< excess {
			retire_row(r, q[ei])
			free_key(r.allocator, q[ei].key)
		}
		delete(q, r.allocator)
	} else {
		old_fifo := hs.fifo
		old_fifo_len := hs.fifo_len
		hs.rows = new_rows
		hs.fifo = {}
		hs.fifo_len = 0
		hs.rev = rev
		hs.has_rev = true
		for row in old {
			retire_row(r, row)
			free_key(r.allocator, row.key)
		}
		delete(old, r.allocator)
		for f in 0 ..< old_fifo_len {
			retire_row(r, old_fifo[f])
			free_key(r.allocator, old_fifo[f].key)
		}
	}
	hs.has_rev = true
	notify_document(r, h, rev, keys)
	return .None
}

// ---------------------------------------------------------------------------
// Inspection

// inspect returns a read-only view borrowed until the next operation on the registry.
inspect :: proc(r: ^Registry, h: Host) -> (Snapshot, Error) {
	if err := enter_live(r); err != .None {
		return {}, err
	}
	defer leave(r)
	hs := find_host(r, h)
	if hs == nil {
		return {}, .Stale
	}
	return Snapshot{hs.has_rev, hs.rev, hs.visible, len(hs.rows), hs.fifo_len, hs}, .None
}

// snapshot_row is the current row i with its attached mount serial (zero when cold).
snapshot_row :: proc(s: Snapshot, i: int) -> (key: Key, serial: u64) {
	row := s.host.rows[i]
	return row.key, row.mount.serial
}

// snapshot_fifo is the hidden tombstone i, oldest first.
snapshot_fifo :: proc(s: Snapshot, i: int) -> (key: Key, serial: u64) {
	row := s.host.fifo[i]
	return row.key, row.mount.serial
}

// ---------------------------------------------------------------------------
// Contextual dispatch

// render_element draws one reported key of the current revision of a visible host. The first
// eligible draw mounts provisionally; the mount attaches only after a validated success.
render_element :: proc(r: ^Registry, ctx: Context, req: Request) -> (Result, Error) {
	if err := enter_live(r); err != .None {
		return {}, err
	}
	defer leave(r)
	hs := find_host(r, ctx.host)
	if hs == nil || !hs.has_rev || hs.rev != ctx.rev {
		return {}, .Stale
	}
	if !valid_kind(ctx.key.kind) || !utf8.valid_string(ctx.key.payload) {
		return {}, .Invalid
	}
	idx := -1
	for j in 0 ..< len(hs.rows) {
		if keys_equal(hs.rows[j].key, ctx.key) {
			idx = j
			break
		}
	}
	if idx < 0 {
		return {}, .Stale
	}
	if !hs.visible {
		return {}, .Hidden
	}
	rt := route_for(r, ctx.key.kind)
	if rt == nil {
		return missing_result(ctx.key.kind), .Missing
	}
	if err := check_request(req); err != .None {
		return {}, err
	}
	row := &hs.rows[idx]
	if rt.mount == nil {
		res, err := rt.draw(rt.user, ctx.key.kind, ctx.key.payload, req)
		return settle(res, err, req)
	}
	if row.mount.serial != 0 {
		res, err := rt.draw_element(rt.user, ctx, row.mount.handle, req)
		return settle(res, err, req)
	}
	if hs.last_mount == max(u64) {
		return {}, .Overflow
	}
	handle, merr := rt.mount(rt.user, ctx, r.allocator)
	if merr != .None {
		if handle != nil {
			rt.retire(rt.user, handle)
		}
		e := normalize(merr)
		return failure_result(e), e
	}
	if handle == nil {
		return failure_result(.Callback), .Callback
	}
	res, err := rt.draw_element(rt.user, ctx, handle, req)
	out, serr := settle(res, err, req)
	if serr != .None {
		rt.retire(rt.user, handle)
		return out, serr
	}
	hs.last_mount += 1
	row.mount = Mount{handle, hs.last_mount}
	return out, .None
}
