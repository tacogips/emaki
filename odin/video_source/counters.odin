#+build darwin
package video_source

import "base:intrinsics"
import mp "../media_playback"
import pb "../../vendor/gekko/pixel_buffer"

COUNTERS :: #config(VIDEO_SOURCE_COUNTERS, false)
Counters :: struct {
	consumer_acquires, consumer_drops, scratch_allocs, scratch_frees: u64,
	scratch_live, scratch_live_bytes, scratch_peak_bytes: u64,
	controls_made, controls_freed, swizzles, row_copies: u64,
	acquire_calls, draw_calls, cancels, polls, tickets_live, tickets_peak: u64,
	upload_live_bytes, upload_peak_bytes, event_count, event_overflow: u64,
}

Event_Kind :: enum { BeforeAcquire, AfterAcquire, ConsumerDrop, Draw, Cancel, Poll }
Event :: struct {
	kind: Event_Kind,
	info: Frame_Info,
	stamp: mp.Display_Stamp,
	image: uintptr,
	ticket: pb.Ticket,
	path: pb.Path,
	status: pb.Status,
	phase: Phase,
	input_retained, input_released: u64,
}

@(private)
counts: Counters

@(private)
N :: 16384 when COUNTERS else 0
@(private)
events: [N]Event
@(private)
published: [N]u32

@(private)
add :: proc "contextless" (p: ^u64, n: u64 = 1) {
	when COUNTERS {intrinsics.atomic_add(p, n)}
}

@(private)
sub :: proc "contextless" (p: ^u64, n: u64 = 1) {
	when COUNTERS {intrinsics.atomic_sub(p, n)}
}

@(private)
charge :: proc "contextless" (live, peak: ^u64, n: u64) {
	when COUNTERS {
		now := intrinsics.atomic_add(live, n) + n
		for {
			prev := intrinsics.atomic_load(peak)
			if prev >= now {break}
			if _, ok := intrinsics.atomic_compare_exchange_strong(peak, prev, now); ok {break}
		}
	}
}

counters :: proc() -> (out: Counters) {
	when COUNTERS {
		Fields :: size_of(Counters)/size_of(u64)
		src, dst := (^[Fields]u64)(&counts), (^[Fields]u64)(&out)
		for i in 0 ..< Fields {dst[i] = intrinsics.atomic_load(&src[i])}
	}
	return
}

// Call only when all callbacks, producers and bridges are drained.
reset_counters :: proc() {
	when COUNTERS {
		counts = {}
		for &flag in published {flag = 0}
	}
}

event_at :: proc(i: u64) -> (Event, bool) {
	when COUNTERS {
		if i < N && intrinsics.atomic_load_explicit(&published[i], .Acquire) != 0 {
			return events[i], true
		}
	}
	return {}, false
}

@(private)
record :: proc(e: Event, kind: Event_Kind, phase: Phase, status: pb.Status) {
	when COUNTERS {
		i := intrinsics.atomic_add(&counts.event_count, 1)
		if i >= N {
			add(&counts.event_overflow)
			return
		}
		snap := pb.counters()
		v := e
		v.kind, v.phase, v.status = kind, phase, status
		v.input_retained, v.input_released = snap.input_retained, snap.input_released
		events[i] = v
		intrinsics.atomic_store_explicit(&published[i], 1, .Release)
	}
}
