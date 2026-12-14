package rich

// Slot-authoritative video playback state (port of rich/playback.rs).
//
// A Media_Playback owns its reason strings. `reason` is non-empty-capable only
// while `state == .Unavailable`; `resume_reason` only while
// `resume_state == .Unavailable`. Both are "" otherwise, and an Unavailable
// tag with an empty reason allocates nothing. Operations that allocate (failed,
// stream_ended(None), presented) prepare every copy before changing any field,
// so an error leaves the playback untouched.

import "base:runtime"
import "core:unicode/utf8"

Playback_State :: enum u8 {
	Unloaded,
	Loading,
	Ready,
	Playing,
	Paused,
	Ended,
	Unavailable,
}

// Read-only snapshot. `reason` and `resume_reason` borrow from the playback
// until its next mutation or destruction.
Playback_View :: struct {
	state:           Playback_State,
	reason:          string,
	position_slot:   u64,
	rate:            u32,
	last_slot:       u64,
	last_slot_exact: bool,
	duration_ms:     u64,
	resume_state:    Playback_State,
	resume_reason:   string,
}

Media_Playback :: struct {
	state:           Playback_State,
	reason:          string, // owned; only for .Unavailable
	position_slot:   u64,
	rate:            u32,
	last_slot:       u64,
	last_slot_exact: bool,
	duration_ms:     u64,
	resume_state:    Playback_State,
	resume_reason:   string, // owned; only for resume_state == .Unavailable
	allocator:       runtime.Allocator,
	ready:           bool,
}

@(private)
NO_FRAMES_REASON :: "no video frames"

// playback_init makes a default (Unloaded) playback. It allocates nothing.
playback_init :: proc(p: ^Media_Playback, allocator := context.allocator) {
	ensure(!p.ready, "playback already initialized; call playback_destroy first")
	p^ = {}
	p.allocator = allocator
	p.ready = true
}

// playback_destroy releases both reasons and zeroes the owner. Safe on zero.
playback_destroy :: proc(p: ^Media_Playback) {
	free_reason(&p.reason, p.allocator)
	free_reason(&p.resume_reason, p.allocator)
	p^ = {}
}

// playback_clone deep-copies src into a fresh, zero destination. On failure dst
// stays zeroed.
playback_clone :: proc(dst, src: ^Media_Playback, allocator := context.allocator) -> Error {
	ensure(dst != src, "cannot clone playback onto itself")
	check_playback(src)
	ensure(!dst.ready, "destination playback already initialized; call playback_destroy first")
	return clone_playback_into(dst, src, allocator)
}

playback_view :: proc(p: ^Media_Playback) -> Playback_View {
	check_playback(p)
	return Playback_View {
		state = p.state,
		reason = p.reason,
		position_slot = p.position_slot,
		rate = p.rate,
		last_slot = p.last_slot,
		last_slot_exact = p.last_slot_exact,
		duration_ms = p.duration_ms,
		resume_state = p.resume_state,
		resume_reason = p.resume_reason,
	}
}

// position_ms is zero at rate zero, else min(u64 max, floor(slot * 1000 / rate)).
position_ms :: proc(p: ^Media_Playback) -> u64 {
	check_playback(p)
	if p.rate == 0 {
		return 0
	}
	v := u128(p.position_slot) * 1000 / u128(p.rate)
	return u64(min(v, u128(max(u64))))
}

// slot_for_ms is min(last_slot, floor(t_ms * rate / 1000)).
slot_for_ms :: proc(p: ^Media_Playback, t_ms: u64) -> u64 {
	check_playback(p)
	v := u128(t_ms) * u128(p.rate) / 1000
	return u64(min(v, u128(p.last_slot)))
}

// loaded stores duration and rate, estimates the last slot as
// min(u64 max, max(0, ceil(d * r / 1000) - 1)), clears exactness and enters
// Ready. Position and resume are preserved. It never allocates.
loaded :: proc(p: ^Media_Playback, duration_ms: u64, rate: u32) {
	check_playback(p)
	p.duration_ms = duration_ms
	p.rate = rate
	slots := (u128(duration_ms) * u128(rate) + 999) / 1000
	last := slots - 1 if slots > 0 else 0
	p.last_slot = u64(min(last, u128(max(u64))))
	p.last_slot_exact = false
	set_state(p, .Ready)
}

play :: proc(p: ^Media_Playback) {
	check_playback(p)
	#partial switch p.state {
	case .Ready, .Paused:
		set_state(p, .Playing)
	case .Ended:
		p.position_slot = 0
		set_state(p, .Playing)
	}
}

pause :: proc(p: ^Media_Playback) {
	check_playback(p)
	if p.state == .Playing {
		set_state(p, .Paused)
	}
}

// seek assigns and returns slot_for_ms(t_ms) even while controls are disabled.
// Only Ended becomes Paused.
seek :: proc(p: ^Media_Playback, t_ms: u64) -> u64 {
	check_playback(p)
	p.position_slot = slot_for_ms(p, t_ms)
	if p.state == .Ended {
		set_state(p, .Paused)
	}
	return p.position_slot
}

// begin_loading saves the current tag and reason for presented unless already
// Loading. The reason string is moved, so this never allocates and always
// returns .None. Repeated calls keep the first saved state.
begin_loading :: proc(p: ^Media_Playback) -> Error {
	check_playback(p)
	if p.state != .Loading {
		free_reason(&p.resume_reason, p.allocator)
		p.resume_state = p.state
		p.resume_reason = p.reason
		p.reason = ""
		p.state = .Loading
	}
	return .None
}

// presented stores the slot verbatim. Only from Loading it restores a copy of
// the saved tag and reason (resume is retained). The copy is prepared first, so
// .Out_Of_Memory leaves the playback unchanged.
presented :: proc(p: ^Media_Playback, slot: u64) -> Error {
	check_playback(p)
	if p.state == .Loading {
		copy_reason, err := clone_string(p.resume_reason, p.allocator)
		if err != .None {
			return err
		}
		// state is Loading, so p.reason is empty and nothing needs releasing.
		p.state = p.resume_state
		p.reason = copy_reason
	}
	p.position_slot = slot
	return .None
}

// stream_ended(Some(x)) is exact and Ended. stream_ended(None) becomes
// Unavailable("no video frames") and retains position, last slot and exactness.
stream_ended :: proc(p: ^Media_Playback, last_presented: Opt(u64)) -> Error {
	check_playback(p)
	if last_presented.present {
		p.position_slot = last_presented.value
		p.last_slot = last_presented.value
		p.last_slot_exact = true
		set_state(p, .Ended)
		return .None
	}
	return set_unavailable(p, NO_FRAMES_REASON)
}

// failed enters Unavailable with exactly the supplied UTF-8 bytes (which may
// borrow from this playback). Invalid UTF-8 or an allocation failure leaves
// the playback unchanged.
failed :: proc(p: ^Media_Playback, reason: string) -> Error {
	check_playback(p)
	if !utf8.valid_string(reason) {
		return .Invalid_Utf8
	}
	return set_unavailable(p, reason)
}

// controls_enabled is true exactly for Ready, Playing, Paused and Ended.
controls_enabled :: proc(p: ^Media_Playback) -> bool {
	check_playback(p)
	#partial switch p.state {
	case .Ready, .Playing, .Paused, .Ended:
		return true
	}
	return false
}

// ---------------------------------------------------------------------------
// Private helpers

@(private)
check_playback :: proc(p: ^Media_Playback) {
	assert(p.ready, "Media_Playback used before playback_init")
}

@(private)
free_reason :: proc(r: ^string, allocator: runtime.Allocator) {
	if len(r^) > 0 {
		delete(r^, allocator)
	}
	r^ = ""
}

// Sets the tag without allocating; a leaving Unavailable reason is released.
@(private)
set_state :: proc(p: ^Media_Playback, state: Playback_State) {
	if state != .Unavailable {
		free_reason(&p.reason, p.allocator)
	}
	p.state = state
}

@(private)
set_unavailable :: proc(p: ^Media_Playback, reason: string) -> Error {
	copy_reason, err := clone_string(reason, p.allocator)
	if err != .None {
		return err
	}
	free_reason(&p.reason, p.allocator) // after the copy: reason may borrow it
	p.reason = copy_reason
	p.state = .Unavailable
	return .None
}

// Deep copy into a zero destination using `allocator` for ownership.
@(private)
clone_playback_into :: proc(dst, src: ^Media_Playback, allocator: runtime.Allocator) -> Error {
	reason, err := clone_string(src.reason, allocator)
	if err != .None {
		dst^ = {}
		return err
	}
	resume, rerr := clone_string(src.resume_reason, allocator)
	if rerr != .None {
		free_reason(&reason, allocator)
		dst^ = {}
		return rerr
	}
	dst^ = src^
	dst.reason = reason
	dst.resume_reason = resume
	dst.allocator = allocator
	dst.ready = true
	return .None
}
