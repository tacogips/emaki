#+build darwin
package avfoundation

import "base:intrinsics"
import "base:runtime"
import "core:sync"
import mp ".."

COUNTERS :: #config(VIDEO_SOURCE_COUNTERS, false)
Counters :: struct {
	retained, released, backings_made, backings_freed, emissions, emission_drops: u64,
	locks, unlocks, base_reads, conversions, swizzles, row_copies: u64,
	rgba_allocs, rgba_frees, rgba_live_bytes, rgba_peak_bytes, cv_live_bytes, cv_peak_bytes: u64,
	event_count, event_overflow, storage_errors: u64,
	live_readers: u64,
}

Event_Kind :: enum { SampleIn, SampleOut, Retain, Release, Emit, Drop, Convert, Evidence }
Event :: struct {
	kind: Event_Kind,
	stream_id, backing_serial, emission_id, index, count: u64,
	sample, image: uintptr,
	data_size, pitch, left, right, top, bottom: u64,
	w, h, fourcc: u32,
	surface: bool,
	reason: mp.Fallback_Reason,
	evidence: Opacity_Evidence,
}

// All three identities share a monotone namespace independent of counter resets.
@(private)
last_id: u64

@(private)
reserve_id :: proc() -> (u64, bool) {
	when COUNTERS {
		for {
			old := intrinsics.atomic_load(&last_id)
			if old == max(u64) {return 0, false}
			if _, ok := intrinsics.atomic_compare_exchange_strong(&last_id, old, old+1); ok {return old+1, true}
		}
	} else {
		return 0, true
	}
}

@(private)
counts: Counters
@(private)
image_lock: sync.Mutex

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

// Call only when all callbacks, producers and streams are drained.
reset_counters :: proc() {
	when COUNTERS {
		counts = {}
		images = {}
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
record :: proc(e: Event, kind: Event_Kind, emission_id: u64 = 0) {
	when COUNTERS {
		// Preserve the same transition order in the table and the event log.
		sync.mutex_lock(&image_lock)
		defer sync.mutex_unlock(&image_lock)
		if kind == .SampleIn || kind == .SampleOut || kind == .Retain || kind == .Release {
			up, down, ok := track_image(&images, e, kind, intrinsics.atomic_load(&counts.cv_live_bytes))
			if !ok {
				add(&counts.storage_errors)
			} else if up != 0 {
				charge(&counts.cv_live_bytes, &counts.cv_peak_bytes, up)
			} else if down != 0 {
				sub(&counts.cv_live_bytes, down)
			}
		}
		i := intrinsics.atomic_add(&counts.event_count, 1)
		if i >= N {
			add(&counts.event_overflow)
			return
		}
		v := e
		v.kind = kind
		v.emission_id = emission_id
		events[i] = v
		intrinsics.atomic_store_explicit(&published[i], 1, .Release)
	}
}

@(private)
drop_sample :: proc(st: ^Stream_State, sample: rawptr) {
	if sample == nil {return}
	when COUNTERS {sample_event(st, sample, .SampleOut)}
	if st.diag != nil {diag_add(&st.diag.live_samples, -1)}
	release_obj(sample)
}

@(private)
free_pixels :: proc(bytes: []u8, a: runtime.Allocator) {
	delete(bytes, a)
	add(&counts.rgba_frees)
	sub(&counts.rgba_live_bytes, u64(len(bytes)))
}
