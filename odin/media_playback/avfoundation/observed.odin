#+build darwin
package avfoundation

// Opt-in observed source for the reader-guard consumer. Diagnostics are
// caller-owned and thread-safe (atomic counters), retained by the caller
// through join, and independent of the compile-time VIDEO_SOURCE_COUNTERS
// build. The hook parks the owner inside an admitted read interval, before
// the native copy, so a test can force replacement and wait for the
// cooperative signal before resuming.

import "base:intrinsics"
import "core:sync"
import mp ".."

foreign import system_lib "system:System"
foreign system_lib {
	pthread_self :: proc "c" () -> rawptr ---
	pthread_get_stacksize_np :: proc "c" (rawptr) -> uintptr ---
	pthread_get_stackaddr_np :: proc "c" (rawptr) -> rawptr ---
}

Observed :: struct {
	mode:               Output_Mode,
	hook_armed:         int,
	hook_entered:       sync.Sema,
	hook_resume:        sync.Sema,
	copy_entries:       int,
	copy_exits:         int,
	reads:              int,
	cancels:            int,
	cancels_in_read:    int,
	cancels_reading:    int,
	overlap:            int,
	wrong_thread:       int,
	callbacks:          int,
	stop_published:     int,
	handle_drops:       int,
	starts:             int,
	closes:             int,
	live_samples:       int,
	retains:            int,
	img_releases:       int,
	emissions:          int,
	emission_drops:     int,
	cancelled_returns:  int,
	cancelled_samples:  int,
	stack_size:         int,
	stack_remaining:    int,
	in_read:            int,
}

@(private)
diag_add :: proc(p: ^int, n: int = 1) {
	intrinsics.atomic_add(p, n)
}

// observed_source returns an AVFoundation source instrumenting copy entry and
// exit, every native cancelReading site, callback entries and ownership
// balances through diag. Existing source() and source_with_mode() are unchanged.
observed_source :: proc(diag: ^Observed, mode: Output_Mode) -> mp.Source {
	if diag == nil {
		return {}
	}
	diag.mode = mode
	return mp.Source{ctx = diag, probe = probe_proc, open = observed_open}
}

@(private)
observed_open :: proc(ctx: rawptr, path: string, info: mp.Info, start_slot: u64, c: ^mp.Cancel) -> (mp.Stream, mp.Error) {
	d := cast(^Observed)ctx
	return open_impl(d.mode, path, info, start_slot, c, d)
}

// Called on the reader owner immediately before the framework copy.
@(private)
observe_stack :: proc(d: ^Observed) {
	thread := pthread_self()
	size := uintptr(pthread_get_stacksize_np(thread))
	top := uintptr(pthread_get_stackaddr_np(thread))
	marker: u8
	sp := uintptr(&marker)
	if size == 0 || top < sp || top - sp > size {return}
	remaining := int(size - (top - sp))
	intrinsics.atomic_store(&d.stack_size, int(size))
	for {
		old := intrinsics.atomic_load(&d.stack_remaining)
		if old != 0 && old <= remaining {break}
		if _, ok := intrinsics.atomic_compare_exchange_strong(&d.stack_remaining, old, remaining); ok {break}
	}
}
