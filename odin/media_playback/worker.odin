package media_playback

// Decode worker and cancellation executor. Both threads bind the session
// allocator first. The worker interprets scheduler actions; it never touches
// the store, the playback row or any UI object.

import "core:sync"
import "core:thread"
import "core:time"

worker_main :: proc(t: ^thread.Thread) {
	impl := cast(^Session_Impl)t.data
	context.allocator = impl.allocator
	for {
		sync.mutex_lock(&impl.mu)
		for !impl.shutdown && !(impl.has_pending && !impl.active) {
			sync.cond_wait(&impl.cv, &impl.mu)
		}
		if impl.shutdown {
			sync.mutex_unlock(&impl.mu)
			break
		}
		sync.mutex_unlock(&impl.mu)
		job, status := take_work_impl(impl)
		if status.kind != .OK {
			continue
		}
		run_job(impl, &job)
	}
}

canceller_main :: proc(t: ^thread.Thread) {
	impl := cast(^Session_Impl)t.data
	context.allocator = impl.allocator
	for {
		sync.mutex_lock(&impl.mu)
		for !impl.shutdown && !impl.cancel_req {
			sync.cond_wait(&impl.cv, &impl.mu)
		}
		req := impl.cancel_req
		impl.cancel_req = false
		tok := impl.active_token
		down := impl.shutdown
		if req && tok != nil {
			impl.svc_busy += 1
		}
		sync.mutex_unlock(&impl.mu)
		if req && tok != nil {
			for service_claim(tok) {}
			sync.mutex_lock(&impl.mu)
			impl.svc_busy -= 1
			sync.cond_broadcast(&impl.cv)
			sync.mutex_unlock(&impl.mu)
		}
		if down {
			break
		}
	}
}

@(private)
elapsed_of :: proc(j: ^Job) -> u64 {
	n := now_ms()
	return n - j.epoch_ms if n > j.epoch_ms else 0
}

@(private)
publish_event :: proc(impl: ^Session_Impl, j: ^Job, ev: ^Event) -> bool {
	sync.mutex_lock(&impl.mu)
	if impl.disposed || impl.current != j.id || impl.has_event {
		sync.mutex_unlock(&impl.mu)
		release_frame(&ev.frame)
		return false
	}
	impl.event = ev^
	ev.frame = {}
	impl.has_event = true
	sync.cond_broadcast(&impl.cv)
	sync.mutex_unlock(&impl.mu)
	return true
}

// wait_ack blocks until the owner acknowledged sequence, or the job is retired.
@(private)
wait_ack :: proc(impl: ^Session_Impl, j: ^Job, seq: u64) -> (accepted, retired: bool) {
	sync.mutex_lock(&impl.mu)
	defer sync.mutex_unlock(&impl.mu)
	for {
		if impl.has_ack && impl.ack.id == j.id && impl.ack.sequence == seq {
			a := impl.ack
			impl.has_ack = false
			return a.accepted, false
		}
		if impl.shutdown || impl.current != j.id || cancelled(j.token) {
			return false, true
		}
		sync.cond_wait(&impl.cv, &impl.mu)
	}
}

@(private)
retired :: proc(impl: ^Session_Impl, j: ^Job) -> bool {
	sync.mutex_lock(&impl.mu)
	r := impl.shutdown || impl.current != j.id
	sync.mutex_unlock(&impl.mu)
	return r || cancelled(j.token)
}

@(private)
wait_slice :: proc(impl: ^Session_Impl, j: ^Job, ms: u64) {
	sync.mutex_lock(&impl.mu)
	if !impl.shutdown && impl.current == j.id && !cancelled(j.token) {
		sync.cond_wait_with_timeout(&impl.cv, &impl.mu, time.Duration(ms) * time.Millisecond)
	}
	sync.mutex_unlock(&impl.mu)
}

// run_job executes one taken job to completion on the calling (non-owner)
// thread and releases it. The threaded worker and manual hosts share it.
run_job :: proc(impl: ^Session_Impl, j: ^Job) {
	if j.kind == .Probe {
		info, err := Info{}, Error.None
		if retired(impl, j) {
			err = .Cancelled
		} else {
			info, err = j.source.probe(j.source.ctx, j.path, j.output, j.token)
		}
		ev := job_event(j, info, err)
		if publish_event(impl, j, &ev) {
			wait_ack(impl, j, ev.sequence)
		}
		job_release(j)
		return
	}
	stream: Stream
	have := false
	incoming: Frame
	inc: ^Frame
	input := Input {
		kind = .Start,
	}
	loop: for {
		act := job_advance(j, input, inc)
		incoming = {}
		inc = nil
		input = {}
		switch act.kind {
		case .None, .Release:
			input = Input {
				kind = .Cancel,
			}
		case .Open:
			if retired(impl, j) {
				input = Input {
					kind = .Cancel,
				}
				continue loop
			}
			s, e := j.source.open(j.source.ctx, j.path, j.request.info, act.slot, j.token)
			if e == .None && (s.next == nil || s.close == nil) {
				if s.close != nil {
					s.close(s.ctx)
				}
				e = .Protocol
			}
			if e != .None {
				input = Input {
					kind       = .Opened,
					err        = e,
					elapsed_ms = elapsed_of(j),
				}
			} else {
				stream = s
				have = true
				input = Input {
					kind       = .Opened,
					elapsed_ms = elapsed_of(j),
				}
			}
		case .Read:
			if retired(impl, j) {
				input = Input {
					kind = .Cancel,
				}
				continue loop
			}
			item := stream.next(stream.ctx, j.token)
			input = Input {
				kind       = .Item,
				item       = item.kind,
				err        = item.err,
				elapsed_ms = elapsed_of(j),
			}
			if item.kind == .Frame {
				incoming = item.frame
				inc = &incoming
			} else if item.frame.release != nil {
				release_frame(&item.frame)
			}
			if item.kind == .Cancelled && !cancelled(j.token) {
				input.item = .Failure
				input.err = .Protocol
			}
			if item.kind == .Failure && item.err == .None {
				input.err = .Protocol
			}
		case .Wait:
			wait_slice(impl, j, act.wait_ms)
			if retired(impl, j) {
				input = Input {
					kind = .Cancel,
				}
			} else {
				input = Input {
					kind       = .Wake,
					elapsed_ms = elapsed_of(j),
				}
			}
		case .Show:
			ev := job_event(j, {}, .None)
			if !publish_event(impl, j, &ev) {
				input = Input {
					kind     = .Cancel,
					accepted = true,
				}
				continue loop
			}
			ok, gone := wait_ack(impl, j, ev.sequence)
			if gone {
				input = Input {
					kind     = .Cancel,
					accepted = true,
				}
			} else {
				input = Input {
					kind       = .Ack,
					accepted   = ok,
					elapsed_ms = elapsed_of(j),
				}
			}
		case .Close:
			for service_claim(j.token) {}
			if have {
				stream.close(stream.ctx)
				have = false
				stream = {}
			}
			input = Input {
				kind       = .Done,
				elapsed_ms = elapsed_of(j),
			}
		case .Finish:
			ev := job_event(j, {}, .None)
			if publish_event(impl, j, &ev) {
				wait_ack(impl, j, ev.sequence)
			}
			break loop
		}
	}
	if have {
		for service_claim(j.token) {}
		stream.close(stream.ctx)
	}
	job_release(j)
}

// run_next takes and runs the pending job, if any. For manual hosts.
run_next :: proc(s: ^Session) -> Status {
	impl := impl_of(s)
	if impl == nil {
		return st(.Disposed)
	}
	job, status := take_work_impl(impl)
	if status.kind != .OK {
		return status
	}
	run_job(impl, &job)
	return st(.OK)
}
