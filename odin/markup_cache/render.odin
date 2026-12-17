package markup_cache

// The stack adapter between markup.render and the cache index. markup still
// owns validation, routing and fallbacks; this file only decides whether the
// host is invoked, joined or bypassed. Locked state transitions live in
// index.odin; this file adds the waiting, the host call and the copying.

import "core:sync"
import m "../markup"

@(private)
Ctx :: struct {
	st:           ^State,
	prev:         ^Ctx,
	p:            Provider,
	d:            ^m.Document,
	index:        int,
	epoch:        u64,
	failure:      Failure,
	leader:       ^Flight,
	cand:         ^Entry, // prepared before the host call: owned key, no payload yet
	outcome:      Outcome,
	pin:          ^Entry,
	inline_route: bool,
	key:          Key,
}

@(private)
Replay :: struct {
	reply: m.Reply,
}

// Live render frames of this thread, for same-cache recursion detection.
@(private, thread_local)
top_ctx: ^Ctx

@(private)
entry_reply :: proc(e: ^Entry) -> m.Reply {
	if e.res.storage != nil {
		return m.view(&e.res)
	}
	return m.Reply{status = e.status}
}

@(private)
replay_proc :: proc(data: rawptr, req: m.Request, body: string) -> m.Reply {
	return (^Replay)(data).reply
}

@(private)
wrap_inline :: proc(data: rawptr, req: m.Request, body: string) -> m.Reply {
	return lookup((^Ctx)(data), req, body, true)
}

@(private)
wrap_typeset :: proc(data: rawptr, req: m.Request, body: string) -> m.Reply {
	return lookup((^Ctx)(data), req, body, false)
}

// Records a transport error and unwinds the surrounding markup.render with a
// disposable Unsupported result (locked on entry, unlocked here).
@(private)
unwind :: proc(ctx: ^Ctx, f: Failure) -> m.Reply {
	ctx.failure = f
	sync.mutex_unlock(&ctx.st.mu)
	return m.Reply{status = .Unsupported}
}

// Prepares the candidate entry (owned copy of the key) outside the lock.
@(private)
prepare_candidate :: proc(st: ^State, key: Key) -> ^Entry {
	a := st.allocator
	cand, err := new(Entry, a)
	if err != nil || cand == nil {
		return nil
	}
	cand.key = key
	cand.key.text = ""
	if len(key.text) > 0 {
		buf, kerr := make([]u8, len(key.text), a)
		if kerr != nil {
			free(cand, a)
			return nil
		}
		copy(buf, key.text)
		cand.key.text = string(buf)
	}
	return cand
}

@(private)
lookup :: proc(ctx: ^Ctx, req: m.Request, body: string, inline_route: bool) -> m.Reply {
	st := ctx.st
	ctx.inline_route = inline_route
	key := Key {
		identity     = ctx.p.identity,
		generation   = ctx.p.generation,
		syntax       = req.syntax,
		placement    = req.placement,
		inline_route = inline_route,
		text         = body,
	}
	ctx.key = key
	sync.mutex_lock(&st.mu)
	for {
		if st.closed {
			return unwind(ctx, .Closed)
		}
		if ctx.epoch != st.epoch {
			return unwind(ctx, .Cancelled)
		}
		if e := find_ready(st, key); e != nil {
			if !pin(st, e) {
				return unwind(ctx, .Busy)
			}
			ctx.pin = e
			sync.mutex_unlock(&st.mu)
			return entry_reply(e)
		}
		if f := st.active; f != nil {
			if f.decision == .Pending && f.epoch == st.epoch && key_equal(f.key, key) {
				f.refs += 1
				sync.cond_broadcast(&st.cond) // attachment is an observable predicate change
				for f.decision == .Pending {
					sync.cond_wait(&st.cond, &st.mu)
				}
				reply: m.Reply
				failure := Failure.None
				switch f.decision {
				case .Done:
					if f.entry != nil {
						ctx.pin = f.entry // pin preloaded by the leader
						reply = entry_reply(f.entry)
					} else {
						reply = m.Reply {
							status = f.status,
						}
					}
				case .Failed:
					failure = f.failure
				case .Pending:
				}
				f.refs -= 1
				if f.refs == 0 {
					f.used = false
				}
				if failure != .None {
					return unwind(ctx, failure)
				}
				sync.mutex_unlock(&st.mu)
				return reply
			}
			// A different key or a retired flight: wait for the reservation, then retry.
			sync.cond_wait(&st.cond, &st.mu)
			continue
		}
		// Elect this caller as the single leader.
		f: ^Flight
		for i in 0 ..< MAX_OPERATIONS {
			if !st.flights[i].used {
				f = &st.flights[i]
				break
			}
		}
		if f == nil { 	// unreachable: live flights never exceed registered operations
			return unwind(ctx, .Busy)
		}
		f^ = Flight {
			used  = true,
			refs  = 1,
			key   = key, // borrowed from the leader's document until the owned copy exists
			epoch = st.epoch,
		}
		st.active = f
		ctx.leader = f
		sync.mutex_unlock(&st.mu)

		// Allocation and copying happen outside the lock and before host work.
		cand := prepare_candidate(st, key)
		sync.mutex_lock(&st.mu)
		terminal := f.decision != .Pending
		tf := f.failure
		if cand != nil && !terminal {
			f.key = cand.key
		}
		sync.mutex_unlock(&st.mu)
		ctx.cand = cand
		if terminal { 	// cancelled or closed during preparation: no host work
			ctx.failure = tf
			return m.Reply{status = .Unsupported}
		}
		if cand == nil {
			ctx.failure = .Out_Of_Memory
			return m.Reply{status = .Unsupported}
		}

		invoke := ctx.p.typeset
		if inline_route {
			invoke = ctx.p.inline_math
		}
		reply, outcome := invoke(ctx.p.data, req, body)
		ctx.outcome = outcome

		sync.mutex_lock(&st.mu)
		terminal = f.decision != .Pending
		tf = f.failure
		sync.mutex_unlock(&st.mu)
		if terminal { 	// cancelled or closed while the host ran: ignore any payload
			ctx.failure = tf
			return m.Reply{status = .Unsupported}
		}
		switch outcome {
		case .Reply:
			return reply
		case .Worker_Failed:
			return m.Reply{status = .Rejected}
		case .Temporary:
			return m.Reply{status = .Unsupported}
		case .Cancelled:
			ctx.failure = .Cancelled
			return m.Reply{status = .Unsupported}
		}
		return m.Reply{status = .Unsupported}
	}
}

@(private)
release_pin :: proc(ctx: ^Ctx) {
	if ctx.pin == nil {
		return
	}
	a := ctx.st.allocator
	g: Garbage
	sync.mutex_lock(&ctx.st.mu)
	unpin(ctx.st, &g, ctx.pin)
	sync.mutex_unlock(&ctx.st.mu)
	ctx.pin = nil
	dispose(a, &g)
}

// The checked charge of a validated reply, folded by the Lean-verified
// charge_of. Anything over the entry limit reports max(int), which the planner
// rejects without eviction.
@(private)
reply_charge :: proc(st: ^State, pages: []m.Page) -> int {
	lens: [m.MAX_RENDER_PAGES]int
	n := min(len(pages), len(lens))
	for i in 0 ..< n {
		lens[i] = len(pages[i].png)
	}
	sum, ok := charge_of(lens[:n], st.limits.entry)
	if !ok || n < len(pages) {
		return max(int)
	}
	return sum
}

// Resolves the leader's flight under one critical section and returns the
// caller's result.
@(private)
finish_leader :: proc(ctx: ^Ctx, r_in: m.Result, merr: m.Error) -> (m.Result, Failure) {
	st := ctx.st
	f := ctx.leader
	a := st.allocator
	r := r_in
	failure := ctx.failure
	if failure == .None && merr != .None {
		failure = .Out_Of_Memory
	}
	v := m.view(&r)
	positive := v.status == .Text || v.status == .Pages
	transient := ctx.outcome == .Temporary
	cand := ctx.cand
	use_cand := cand != nil && failure == .None && !transient && v.status != .Limited
	if use_cand {
		cand.status = v.status
		if positive {
			cand.charge = reply_charge(st, v.pages)
		}
	}

	g: Garbage
	need_copy := false
	sync.mutex_lock(&st.mu)
	can_commit := !st.closed && f.epoch == st.epoch && f.decision == .Pending
	if !can_commit {
		if f.decision == .Pending {
			f.decision = .Failed
			f.failure = st.closed ? .Closed : .Cancelled
		}
		failure = f.failure
		garbage_add(&g, cand)
	} else if failure != .None {
		f.decision = .Failed
		f.failure = failure
		garbage_add(&g, cand)
	} else if !use_cand {
		f.decision = .Done
		f.status = v.status
		if v.status == .Limited || transient {
			f.status = .Unsupported
		}
		garbage_add(&g, cand)
	} else if !positive {
		f.decision = .Done
		f.status = v.status
		if !admit(st, &g, cand) {
			garbage_add(&g, cand)
		}
	} else {
		cand.res = r
		r = {}
		followers := f.refs - 1
		admitted := admit(st, &g, cand)
		cand.refs += followers // pins preloaded for the joined readers
		st.pins += followers
		if admitted || followers > 0 {
			cand.refs += 1 // the leader's pin for its own copy
			st.pins += 1
			ctx.pin = cand
			need_copy = true
			if followers > 0 {
				f.entry = cand
			}
		} else {
			r = cand.res // lone oversized leader: no copy at all
			cand.res = {}
			garbage_add(&g, cand)
		}
		f.decision = .Done
		f.status = v.status
	}
	f.key = {} // never leave a borrowed or soon-freed key in a retired flight
	if st.active == f {
		st.active = nil
	}
	f.refs -= 1
	if f.refs == 0 {
		f.used = false
	}
	sync.cond_broadcast(&st.cond)
	sync.mutex_unlock(&st.mu)
	dispose(a, &g)

	if failure != .None {
		m.result_destroy(&r)
		release_pin(ctx)
		return {}, failure
	}
	if !need_copy {
		return r, .None
	}
	rp := Replay {
		reply = entry_reply(ctx.pin),
	}
	prov := m.Provider {
		data = &rp,
	}
	if ctx.inline_route {
		prov.inline_math = replay_proc
	} else {
		prov.typeset = replay_proc
	}
	res, cerr := m.render(ctx.d, ctx.index, prov, a)
	release_pin(ctx)
	if cerr != .None {
		return {}, .Out_Of_Memory
	}
	return res, .None
}

// Renders request index of d through the cache. The returned Result is owned by
// the caller (m.result_destroy) and allocated from the cache allocator.
render :: proc(c: ^Cache, d: ^m.Document, index: int, p: Provider) -> (m.Result, Failure) {
	if index < 0 || index >= len(m.requests(d)) {
		return {}, .Bad_Index
	}
	if c == nil || c.state == nil {
		return {}, .Closed
	}
	st := c.state
	recursive := false
	for f := top_ctx; f != nil; f = f.prev {
		if f.st == st {
			recursive = true
			break
		}
	}
	sync.mutex_lock(&st.mu)
	epoch, rf := register(st, recursive)
	sync.mutex_unlock(&st.mu)
	if rf != .None {
		return {}, rf
	}
	a := st.allocator
	ctx := Ctx {
		st    = st,
		prev  = top_ctx,
		p     = p,
		d     = d,
		index = index,
		epoch = epoch,
	}
	top_ctx = &ctx

	prov := m.Provider {
		data = &ctx,
	}
	if p.inline_math != nil {
		prov.inline_math = wrap_inline
	}
	if p.typeset != nil {
		prov.typeset = wrap_typeset
	}
	r, merr := m.render(d, index, prov, a)

	res: m.Result
	failure := Failure.None
	if ctx.leader != nil {
		res, failure = finish_leader(&ctx, r, merr)
	} else if ctx.failure != .None {
		m.result_destroy(&r)
		failure = ctx.failure
	} else if merr != .None {
		failure = .Out_Of_Memory
	} else {
		res = r
	}
	release_pin(&ctx)

	top_ctx = ctx.prev
	sync.mutex_lock(&st.mu)
	deregister(st)
	sync.cond_broadcast(&st.cond)
	sync.mutex_unlock(&st.mu)
	return res, failure
}
