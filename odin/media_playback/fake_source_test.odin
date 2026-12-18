#+test
package media_playback

// Scripted frame source, deterministic barriers and a synchronous manual
// executor shared by the session tests.

import "base:intrinsics"
import "base:runtime"
import "core:sync"
import "core:testing"
import "core:time"
import "../rich"

Fake :: struct {
	info:       Info,
	probe_err:  Error,
	open_err:   Error,
	last:       u64, // inclusive last slot
	empty:      bool,
	end_err:    Error, // fail instead of EOF after the last frame
	block_slot: i64, // reads of this slot block until cancelled or unblocked; -1 none
	unblock:    bool,
	block_probe: int, // number of upcoming probes that park until cancelled or unblocked
	block_open:  int, // number of upcoming opens that park until cancelled or unblocked
	malformed:   int, // 1 wrong width, 2 wrong stride, 3 short bytes, 4 nil release (slot 3 only)
	reached:    sync.Sema,
	proceed:    sync.Sema,
	mu:         sync.Mutex,
	opens:      [64]u64,
	n_opens:    int,
	made:       int,
	released:   int,
	closes:     int,
	open_fails: int, // opens whose stream allocation failed (nothing to close)
	reads:      int,
	isignals:   int,
	ireleases:  int,
	backing:    [4]u8,
}

Fake_Stream :: struct {
	f:        ^Fake,
	next:     u64,
	finished: bool,
}

bump :: proc(p: ^int) {
	intrinsics.atomic_add(p, 1)
}

ld :: proc(p: ^int) -> int {
	return intrinsics.atomic_load(p)
}

fake_init :: proc(f: ^Fake, rate: u32, duration_ms: u64, nframes: u64) {
	f^ = {}
	f.info = Info {
		w           = 1,
		h           = 1,
		rate        = rate,
		duration_ms = duration_ms,
	}
	f.block_slot = -1
	if nframes == 0 {
		f.empty = true
	} else {
		f.last = nframes - 1
	}
}

fake_source :: proc(f: ^Fake) -> Source {
	return Source{ctx = f, probe = fake_probe, open = fake_open}
}

fake_probe :: proc(ctx: rawptr, path: string, out: Output, c: ^Cancel) -> (Info, Error) {
	f := cast(^Fake)ctx
	if fake_take_block(&f.block_probe) && fake_block(f, c) {
		return {}, .Cancelled
	}
	if f.probe_err != .None {
		return {}, f.probe_err
	}
	return f.info, .None
}

// fake_take_block consumes one pending parking request, atomically.
fake_take_block :: proc(n: ^int) -> bool {
	for {
		v := intrinsics.atomic_load(n)
		if v <= 0 {
			return false
		}
		if _, ok := intrinsics.atomic_compare_exchange_strong(n, v, v - 1); ok {
			return true
		}
	}
}

// fake_block parks the calling provider call behind a registered interrupt until it is
// cancelled or unblocked. It posts `reached` once parked and returns whether it was cancelled.
fake_block :: proc(f: ^Fake, c: ^Cancel) -> bool {
	ih := Interrupt {
		ctx     = f,
		signal  = fake_signal,
		release = fake_irelease,
	}
	rc := register_interrupt(c, ih)
	sync.sema_post(&f.reached)
	if rc == .None {
		for !cancelled(c) && !intrinsics.atomic_load(&f.unblock) {
			sync.sema_wait_with_timeout(&f.proceed, 20 * time.Millisecond)
		}
	}
	unregister_interrupt(c, ih)
	return cancelled(c)
}

fake_open :: proc(ctx: rawptr, path: string, info: Info, start: u64, c: ^Cancel) -> (Stream, Error) {
	f := cast(^Fake)ctx
	sync.mutex_lock(&f.mu)
	if f.n_opens < len(f.opens) {
		f.opens[f.n_opens] = start
	}
	f.n_opens += 1
	sync.mutex_unlock(&f.mu)
	if fake_take_block(&f.block_open) && fake_block(f, c) {
		return {}, .Cancelled
	}
	if f.open_err != .None {
		return {}, f.open_err
	}
	fs, err := new(Fake_Stream)
	if err != nil {
		bump(&f.open_fails)
		return {}, .Allocation
	}
	fs.f = f
	fs.next = start
	return Stream{ctx = fs, next = fake_next, close = fake_close}, .None
}

fake_close :: proc(ctx: rawptr) {
	fs := cast(^Fake_Stream)ctx
	bump(&fs.f.closes)
	free(fs)
}

fake_signal :: proc(ctx: rawptr) {
	f := cast(^Fake)ctx
	bump(&f.isignals)
	sync.sema_post(&f.proceed)
}

fake_irelease :: proc(ctx: rawptr) {
	f := cast(^Fake)ctx
	bump(&f.ireleases)
}

fake_frame_release :: proc(token: rawptr) {
	f := cast(^Fake)token
	bump(&f.released)
}

fake_next :: proc(ctx: rawptr, c: ^Cancel) -> Item {
	fs := cast(^Fake_Stream)ctx
	f := fs.f
	bump(&f.reads)
	if cancelled(c) {
		return Item{kind = .Cancelled}
	}
	if f.empty || fs.finished || fs.next > f.last {
		if f.end_err != .None {
			return Item{kind = .Failure, err = f.end_err}
		}
		return Item{kind = .EOF}
	}
	slot := fs.next
	if f.block_slot >= 0 && u64(f.block_slot) == slot && !intrinsics.atomic_load(&f.unblock) {
		ih := Interrupt {
			ctx     = f,
			signal  = fake_signal,
			release = fake_irelease,
		}
		rc := register_interrupt(c, ih)
		sync.sema_post(&f.reached)
		if rc == .None {
			for !cancelled(c) && !intrinsics.atomic_load(&f.unblock) {
				sync.sema_wait_with_timeout(&f.proceed, 20 * time.Millisecond)
			}
		}
		unregister_interrupt(c, ih)
		if cancelled(c) {
			return Item{kind = .Cancelled}
		}
	}
	if slot == max(u64) {
		fs.finished = true
	} else {
		fs.next += 1
	}
	pts, _ := grid_ms(slot, f.info.rate)
	fr := Frame {
		slot    = slot,
		pts_ms  = pts,
		w       = f.info.w,
		h       = f.info.h,
		stride  = int(f.info.w) * 4,
		bytes   = f.backing[:],
		token   = f,
		release = fake_frame_release,
	}
	if f.malformed != 0 && slot == 3 {
		switch f.malformed {
		case 1:
			fr.w += 1
		case 2:
			fr.stride += 4
		case 3:
			fr.bytes = f.backing[:2]
		case 4:
			fr.release = nil
			fr.token = nil
		}
	}
	if fr.release != nil {
		bump(&f.made)
	}
	return Item{kind = .Frame, frame = fr}
}

// ---------------------------------------------------------------------------
// Rich store fixture

Fixture :: struct {
	store: rich.Rich_Store,
	buf:   rich.Text_Buffer,
	a, b:  u64, // two videos with the same path
	img:   u64,
}

fixture_init :: proc(t: ^testing.T, fx: ^Fixture, path: string) {
	fixture_init_with(t, fx, path, context.allocator)
}

// fixture_init_with owns the rich store (and so every playback reason string) through
// `store_alloc`, so tests can inject rich.Out_Of_Memory.
fixture_init_with :: proc(t: ^testing.T, fx: ^Fixture, path: string, store_alloc: runtime.Allocator) {
	rich.store_init(&fx.store, store_alloc)
	testing.expect_value(t, rich.buffer_init(&fx.buf, "a"), rich.Error.None)
	err: rich.Error
	m := rich.clamp_metrics(320, 200, 200)
	fx.a, err = rich.append_element(&fx.store, &fx.buf, .Block, rich.Video{src = path}, m)
	testing.expect_value(t, err, rich.Error.None)
	fx.b, err = rich.append_element(&fx.store, &fx.buf, .Block, rich.Video{src = path}, m)
	testing.expect_value(t, err, rich.Error.None)
	fx.img, err = rich.append_element(&fx.store, &fx.buf, .Block, rich.Image{src = "a.png", alt = ""}, m)
	testing.expect_value(t, err, rich.Error.None)
}

fixture_destroy :: proc(fx: ^Fixture) {
	rich.buffer_destroy(&fx.buf)
	rich.store_destroy(&fx.store)
}

row :: proc(fx: ^Fixture, id: u64) -> rich.Playback_View {
	v, ok := rich.playback(&fx.store, id)
	assert(ok, "playback row missing")
	return v
}

// ---------------------------------------------------------------------------
// Synchronous manual executor

Stage :: enum u8 {
	Before_Open,
	Before_Read,
	Before_Show,
	Before_Finish,
}

Run :: struct {
	clock:       u64,
	hook:        proc(data: rawptr, stage: Stage),
	hook_data:   rawptr,
	last_finish: Event,
	shows:       int,
	stale:       int,
	accepted:    int,
}

run_hook :: proc(run: ^Run, stage: Stage) {
	if run.hook != nil {
		run.hook(run.hook_data, stage)
	}
}

// manual_run takes the pending job and executes it on the calling thread,
// delivering events inline. It follows the same action interpretation as
// run_job, with the worker allocator binding.
manual_run :: proc(s: ^Session, run: ^Run) -> Status {
	impl := impl_of(s)
	context.allocator = impl.allocator
	job, status := take_work(s)
	if status.kind != .OK {
		return status
	}
	base := run.clock
	if job.kind == .Probe {
		info, err := job.source.probe(job.source.ctx, job.path, job.output, job.token)
		ev := job_event(&job, info, err)
		_ = deliver(s, &ev)
		job_release(&job)
		return Status{kind = .OK}
	}
	stream: Stream
	have := false
	incoming: Frame
	inc: ^Frame
	input := Input {
		kind = .Start,
	}
	loop: for _ in 0 ..< 100000 {
		act := job_advance(&job, input, inc)
		incoming = {}
		inc = nil
		input = {}
		el := run.clock - base
		switch act.kind {
		case .None, .Release:
			input = Input {
				kind = .Cancel,
			}
		case .Open:
			run_hook(run, .Before_Open)
			if cancelled(job.token) {
				input = Input {
					kind = .Cancel,
				}
				continue loop
			}
			ns, e := job.source.open(job.source.ctx, job.path, job.request.info, act.slot, job.token)
			if e != .None {
				input = Input {
					kind       = .Opened,
					err        = e,
					elapsed_ms = el,
				}
			} else {
				stream = ns
				have = true
				input = Input {
					kind       = .Opened,
					elapsed_ms = el,
				}
			}
		case .Read:
			run_hook(run, .Before_Read)
			if cancelled(job.token) {
				input = Input {
					kind = .Cancel,
				}
				continue loop
			}
			item := stream.next(stream.ctx, job.token)
			input = Input {
				kind       = .Item,
				item       = item.kind,
				err        = item.err,
				elapsed_ms = run.clock - base,
			}
			if item.kind == .Frame {
				incoming = item.frame
				inc = &incoming
			}
			if item.kind == .Cancelled && !cancelled(job.token) {
				input.item = .Failure
				input.err = .Protocol
			}
			if item.kind == .Failure && item.err == .None {
				input.err = .Protocol
			}
		case .Wait:
			run.clock += act.wait_ms
			input = Input {
				kind       = .Wake,
				elapsed_ms = run.clock - base,
			}
		case .Show:
			run.shows += 1
			run_hook(run, .Before_Show)
			ev := job_event(&job, {}, .None)
			ack := deliver(s, &ev)
			if ack.accepted {
				run.accepted += 1
			}
			if ack.status.kind == .Stale {
				run.stale += 1
			}
			input = Input {
				kind       = .Ack,
				accepted   = ack.accepted,
				elapsed_ms = run.clock - base,
			}
		case .Close:
			for service_claim(job.token) {}
			if have {
				stream.close(stream.ctx)
				have = false
			}
			input = Input {
				kind       = .Done,
				elapsed_ms = el,
			}
		case .Finish:
			run_hook(run, .Before_Finish)
			ev := job_event(&job, {}, .None)
			run.last_finish = ev
			ack := deliver(s, &ev)
			if ack.accepted {
				run.accepted += 1
			}
			if ack.status.kind == .Stale {
				run.stale += 1
			}
			break loop
		}
	}
	if have {
		for service_claim(job.token) {}
		stream.close(stream.ctx)
	}
	job_release(&job)
	return Status{kind = .OK}
}

// ---------------------------------------------------------------------------
// Common session setup

some32 :: proc(v: u32) -> rich.Opt(u32) {
	return rich.Opt(u32){true, v}
}

// ready_session builds a manual session bound to fx.a with a completed probe.
ready_session :: proc(t: ^testing.T, s: ^Session, f: ^Fake, fx: ^Fixture, run: ^Run) {
	testing.expect_value(t, session_init_manual(s, fake_source(f), {}, context.allocator), Error.None)
	testing.expect_value(t, bind(s, &fx.store, fx.a), Error.None)
	testing.expect_value(t, manual_run(s, run).kind, Status_Kind.OK)
}

finish_session :: proc(t: ^testing.T, s: ^Session) {
	dispose(s)
	testing.expect_value(t, join_destroy(s).kind, Status_Kind.OK)
}

// Counting allocator with an armed failure ordinal, as in rich_test.odin.
Fail_State :: struct {
	backing: runtime.Allocator,
	count:   int,
	fail_at: int,
}

fail_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> (
	[]byte,
	runtime.Allocator_Error,
) {
	fs := (^Fail_State)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		n := intrinsics.atomic_add(&fs.count, 1) + 1
		if fs.fail_at != 0 && n == fs.fail_at {
			return nil, .Out_Of_Memory
		}
	}
	return fs.backing.procedure(fs.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

fail_allocator :: proc(fs: ^Fail_State) -> runtime.Allocator {
	return runtime.Allocator{fail_proc, fs}
}

arm :: proc(fs: ^Fail_State, ordinal: int) {
	fs.fail_at = fs.count + ordinal
}

disarm :: proc(fs: ^Fail_State) {
	fs.fail_at = 0
}

// wait_until pumps a threaded session until pred holds or five seconds pass.
wait_until :: proc(s: ^Session, pred: proc(sn: Snapshot) -> bool) -> bool {
	for _ in 0 ..< 5000 {
		_ = pump(s)
		if pred(snapshot(s)) {
			return true
		}
		time.sleep(time.Millisecond)
	}
	return false
}

// wait_event waits until a threaded worker has parked an event in the mailbox and is
// waiting for its acknowledgment: the queued-Show barrier. Nothing pumps meanwhile.
wait_event :: proc(s: ^Session) -> bool {
	impl := impl_of(s)
	for _ in 0 ..< 5000 {
		sync.mutex_lock(&impl.mu)
		has := impl.has_event
		sync.mutex_unlock(&impl.mu)
		if has {
			return true
		}
		time.sleep(time.Millisecond)
	}
	return false
}

is_settled :: proc(sn: Snapshot) -> bool {
	return sn.phase == .Idle || sn.phase == .Unavailable
}

is_idle :: proc(sn: Snapshot) -> bool {
	return sn.phase == .Idle
}
