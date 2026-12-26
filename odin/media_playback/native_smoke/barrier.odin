package main

// Cancellation with a barrier after reader registration. Every acquisition is checked before
// anything waits on it: a missing token or worker ends the case instead of parking main.

import mp ".."
import "../avfoundation"
import "base:runtime"
import "core:mem"
import "core:sync"
import "core:thread"

Cancel_Case :: struct {
	src:        mp.Source,
	path:       string,
	info:       mp.Info,
	token:      ^mp.Cancel,
	registered: sync.Sema,
	go:         sync.Sema,
	open_err:   mp.Error,
	result:     mp.Item_Kind,
	closed:     bool,
}

// The acquisitions of the barrier. The doubles below deny one of them.
Barrier_Acquire :: struct {
	token: proc(a: runtime.Allocator) -> (^mp.Cancel, mp.Error),
	start: proc(cc: ^Cancel_Case) -> ^thread.Thread,
}

BARRIER_ACQUIRE := Barrier_Acquire{mp.cancel_new, start_cancel_worker}

Barrier_Status :: enum {
	Done,
	No_Token,
	No_Worker,
}

start_cancel_worker :: proc(cc: ^Cancel_Case) -> ^thread.Thread {
	// lifetime: cc is in the frame of test_cancel_registered, which joins before it returns
	return thread.create_and_start_with_poly_data(cc, cancel_worker, context)
}

cancel_worker :: proc(cc: ^Cancel_Case) {
	stream, e := cc.src.open(cc.src.ctx, cc.path, cc.info, 0, cc.token)
	cc.open_err = e
	sync.sema_post(&cc.registered)
	if e != .None {
		return
	}
	sync.sema_wait(&cc.go)
	it := stream.next(stream.ctx, cc.token)
	cc.result = it.kind
	if it.kind == .Frame {
		mp.release_frame(&it.frame)
	}
	stream.close(stream.ctx)
	cc.closed = true
}

// Registration, then cancellation by this thread, then the read.
test_cancel_registered :: proc(src: mp.Source, path: string, info: mp.Info, acquire: Barrier_Acquire, a: runtime.Allocator) -> Barrier_Status {
	token, e := acquire.token(a)
	if e != .None || token == nil {
		return .No_Token
	}
	defer mp.cancel_free(token) // after the join
	cc := Cancel_Case {
		src   = src,
		path  = path,
		info  = info,
		token = token,
	}
	th := acquire.start(&cc)
	if th == nil {
		return .No_Worker
	}
	sync.sema_wait(&cc.registered) // the reader is registered once open returned
	claimed := mp.cancel_latch(token)
	check(claimed, "cancel: registered interrupt claimed")
	check(mp.service_claim(token), "cancel: interrupt serviced once")
	sync.sema_post(&cc.go)
	thread.destroy(th) // joins
	check(cc.open_err == .None, "cancel: open succeeded")
	check(cc.result == .Cancelled, "cancel: next reports cancellation")
	check(cc.closed, "cancel: stream closed")
	signals, releases := mp.cancel_counts(token)
	check(signals == 1 && releases == 1, "cancel: interrupt signalled and released exactly once")
	return .Done
}

// Cancellation latched before open still opens, then signals and closes.
test_cancel_latched :: proc(src: mp.Source, path: string, info: mp.Info, acquire: Barrier_Acquire, a: runtime.Allocator) -> Barrier_Status {
	token, te := acquire.token(a)
	if te != .None || token == nil {
		return .No_Token
	}
	defer mp.cancel_free(token)
	mp.cancel_latch(token)
	stream, e := src.open(src.ctx, path, info, 0, token)
	check(e == .None, "cancel: open racing cancellation succeeds")
	if e == .None {
		it := stream.next(stream.ctx, token)
		check(it.kind == .Cancelled, "cancel: latched token cancels the first read")
		stream.close(stream.ctx)
		s, r := mp.cancel_counts(token)
		check(s == 1 && r == 1, "cancel: latched registration signalled and released once")
	}
	return .Done
}

// The URL fixture. It reports what open answered, so the caller judges the rejection.
test_url_open :: proc(src: mp.Source, info: mp.Info, acquire: Barrier_Acquire, a: runtime.Allocator) -> (Barrier_Status, mp.Error) {
	token, te := acquire.token(a)
	if te != .None || token == nil {
		return .No_Token, te
	}
	defer mp.cancel_free(token)
	stream, e := src.open(src.ctx, "http://example.invalid/a.mov", info, 0, token)
	if e == .None {
		stream.close(stream.ctx)
	}
	return .Done, e
}

// Counts how often open is asked and passes the request on.
Open_Count :: struct {
	inner: mp.Source,
	opens: int,
}

counted_source :: proc(c: ^Open_Count) -> mp.Source {
	// lifetime: c is in the frame of the test, which outlives every use of the returned source
	return mp.Source {
		ctx = c,
		open = proc(ctx: rawptr, path: string, info: mp.Info, start_slot: u64, cancel: ^mp.Cancel) -> (mp.Stream, mp.Error) {
			c := (^Open_Count)(ctx)
			c.opens += 1
			return c.inner.open(c.inner.ctx, path, info, start_slot, cancel)
		},
	}
}

test_cancel_barrier :: proc(src: mp.Source, path: string, info: mp.Info) {
	check(test_cancel_registered(src, path, info, BARRIER_ACQUIRE, context.allocator) == .Done, "cancel: registered case ran")
	check(test_cancel_latched(src, path, info, BARRIER_ACQUIRE, context.allocator) == .Done, "cancel: latched case ran")
}

// Each acquisition denied on its own: the case returns at once and releases what it took.
test_cancel_denials :: proc(src: mp.Source, path: string, info: mp.Info) {
	deny_token := Barrier_Acquire {
		token = proc(a: runtime.Allocator) -> (^mp.Cancel, mp.Error) {return nil, .Allocation},
		start = start_cancel_worker,
	}
	deny_start := Barrier_Acquire {
		token = mp.cancel_new,
		start = proc(cc: ^Cancel_Case) -> ^thread.Thread {return nil},
	}
	track: mem.Tracking_Allocator
	mem.tracking_allocator_init(&track, context.allocator)
	defer mem.tracking_allocator_destroy(&track)
	a := mem.tracking_allocator(&track)
	handles := avfoundation.native_balance()
	check(test_cancel_registered(src, path, info, deny_token, a) == .No_Token, "cancel: a denied token fails the registered case")
	check(test_cancel_latched(src, path, info, deny_token, a) == .No_Token, "cancel: a denied token fails the latched case")
	check(test_cancel_registered(src, path, info, deny_start, a) == .No_Worker, "cancel: a denied worker fails without waiting")
	counter := Open_Count{inner = src}
	counted := counted_source(&counter)
	denied, _ := test_url_open(counted, info, deny_token, a)
	check(denied == .No_Token && counter.opens == 0, "cancel: a denied URL token opens nothing")
	opened, url_err := test_url_open(counted, info, BARRIER_ACQUIRE, a)
	check(opened == .Done && url_err == .Path && counter.opens == 1, "cancel: a URL token reaches open once")
	check(len(track.allocation_map) == 0 && len(track.bad_free_array) == 0 && avfoundation.native_balance() == handles,
		"cancel: denied cases release what they took")
}
