package media_playback

// Four refcounted lease slots wrap provider frames without copying pixels.
// References: the drive table (reducer-owned candidate), the mailbox event,
// the display, and at most one consumer. The original provider release runs
// exactly once, outside the session lock, when the last reference drops.
// A slot stays `used` until that release finished, so reservation cannot
// recycle it early.

import "core:sync"

LEASE_SLOTS :: 4

Lease_Slot :: struct {
	owner:     ^Session_Impl,
	orig:      Frame,
	refs:      int,
	used:      bool,
	releasing: bool,
	drive:     bool,
}

// lease_reserve_locked requires impl.mu. It waits only for a release in flight.
lease_reserve_locked :: proc(impl: ^Session_Impl) -> ^Lease_Slot {
	for {
		busy := false
		for i in 0 ..< LEASE_SLOTS {
			sl := &impl.leases[i]
			if !sl.used {
				sl.used = true
				sl.refs = 0
				sl.drive = false
				sl.releasing = false
				sl.owner = impl
				return sl
			}
			if sl.releasing {
				busy = true
			}
		}
		if !busy {
			return nil
		}
		sync.cond_wait(&impl.cv, &impl.mu)
	}
}

// lease_adopt_locked moves the frame into the slot as the drive reference.
lease_adopt_locked :: proc(sl: ^Lease_Slot, f: ^Frame) {
	sl.orig = f^
	sl.orig.stamp = {} // never trust a producer's claim of display acceptance
	if sl.orig.kind == .RGBA && sl.orig.size_bytes == 0 {
		sl.orig.size_bytes = u64(len(sl.orig.bytes))
	}
	f^ = {}
	sl.refs = 1
	sl.drive = true
}

lease_find_drive_locked :: proc(impl: ^Session_Impl, slot: u64) -> ^Lease_Slot {
	for i in 0 ..< LEASE_SLOTS {
		sl := &impl.leases[i]
		if sl.used && sl.drive && !sl.releasing && sl.refs > 0 && sl.orig.slot == slot {
			return sl
		}
	}
	return nil
}

// lease_wrap builds a Frame whose release drops one reference of the slot.
lease_wrap :: proc(sl: ^Lease_Slot, consumer: bool) -> Frame {
	f := sl.orig
	f.token = sl
	f.release = consumer_release_cb if consumer else lease_release_cb
	return f
}

lease_release_cb :: proc(token: rawptr) {
	lease_unref(cast(^Lease_Slot)token, false)
}

consumer_release_cb :: proc(token: rawptr) {
	lease_unref(cast(^Lease_Slot)token, true)
}

// lease_unref drops one reference. The provider release runs unlocked.
lease_unref :: proc(sl: ^Lease_Slot, consumer: bool) {
	if sl == nil {
		return
	}
	impl := sl.owner
	sync.mutex_lock(&impl.mu)
	sl.refs -= 1
	if sl.refs > 0 {
		if consumer {
			impl.consumer_held = false
			impl.consumer = nil
		}
		sync.cond_broadcast(&impl.cv)
		sync.mutex_unlock(&impl.mu)
		return
	}
	orig := sl.orig
	sl.orig = {}
	sl.drive = false
	sl.releasing = true
	sync.mutex_unlock(&impl.mu)

	release_frame(&orig)

	sync.mutex_lock(&impl.mu)
	sl.releasing = false
	sl.used = false
	if consumer {
		impl.consumer_held = false
		impl.consumer = nil
	}
	sync.cond_broadcast(&impl.cv)
	sync.mutex_unlock(&impl.mu)
}

lease_counts_locked :: proc(impl: ^Session_Impl) -> (occupied, balance: int) {
	for i in 0 ..< LEASE_SLOTS {
		sl := &impl.leases[i]
		if sl.used {
			occupied += 1
			balance += sl.refs
		}
	}
	return
}
