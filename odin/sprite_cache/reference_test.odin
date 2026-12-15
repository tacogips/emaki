#+test
#+build darwin
package emaki_sprite_cache

// Independent reference model. The reference is a plain array in recency order with linear
// scans and none of the production indexing (no buckets, cells, marker or dense slice). A
// seeded operation stream drives both the cache and the reference; after every step the
// statuses, resident order, pins, stable addresses and the structural audit must agree. The
// reference only encodes the reviewed contract: exact keys, shortest oldest-first unprotected
// prefix, Busy when protected residents block admission, and protection by pin or frame.

import "core:testing"

REF_CAP :: 8
REF_MAX :: 600
REF_BASE :: 100
REF_PER_BYTE :: 10
REF_STEPS :: 3000

Ref_Entry :: struct {
	name:  int,
	bytes: int,
	pins:  [2]int,
	held:  bool,
}

Ref_Pin :: struct {
	name: int,
	slot: int,
}

xorshift :: proc(s: ^u64) -> u64 {
	x := s^
	x ~= x << 13
	x ~= x >> 7
	x ~= x << 17
	s^ = x
	return x
}

ref_protected :: proc(e: Ref_Entry, frame: bool) -> bool {
	if frame {
		return e.held
	}
	return e.pins[0] + e.pins[1] != 0
}

ref_mark :: proc(e: ^Ref_Entry, frame: bool, slot: int) {
	if frame {
		e.held = true
	} else {
		e.pins[slot] += 1
	}
}

random_against_reference :: proc(t: ^testing.T, policy: Policy, seed: u64) {
	frame := policy.mode == .Frame
	r := new(Rig)
	defer free(r)
	if !testing.expect_value(t, rig_open(r, REF_CAP, REF_MAX, policy, REF_BASE), Status.Ok) {
		return
	}
	r.f.per_byte = REF_PER_BYTE
	names := [12]string{"a", "bb", "ccc", "d", "ee", "fff", "g", "hh", "iii", "j", "kk", "lll"}
	ptrs: [12]^Entry
	ref: [REF_CAP]Ref_Entry
	n := 0
	outs: [64]Ref_Pin
	nout := 0
	rng := seed
	fid: Frame_Id
	open := false
	listed: [REF_CAP]^Entry
	ref_hits, ref_evictions: u64

	for step in 0 ..< REF_STEPS {
		v := xorshift(&rng)
		name := int((v >> 8) % 12)
		slot := int((v >> 16) % 2)
		do_acquire := v % 10 < 7
		if !frame {
			if nout == 0 {
				do_acquire = true
			}
			if nout == len(outs) {
				do_acquire = false
			}
		}
		stop := false

		if frame && !open {
			started, bst := begin_frame(&r.c)
			stop = !testing.expectf(t, bst == .Ok, "step %d: begin_frame %v", step, bst)
			fid = started
			open = true
			for i in 0 ..< n {
				ref[i].held = false
			}
		} else if do_acquire {
			key := K(names[name])
			got: ^Entry
			status: Status
			if frame {
				got, status = acquire_frame(&r.c, fid, key)
			} else {
				got, status = acquire_slot(&r.c, key, slot)
			}
			at := -1
			for i in 0 ..< n {
				if ref[i].name == name {
					at = i
				}
			}
			if at >= 0 {
				stop = !testing.expectf(t, status == .Ok && got == ptrs[name], "step %d: hit %v address stable %v", step, status, got == ptrs[name])
				item := ref[at]
				for i in at ..< n - 1 {
					ref[i] = ref[i + 1]
				}
				ref_mark(&item, frame, slot)
				ref[n - 1] = item
				ref_hits += 1
			} else {
				bytes := REF_BASE + REF_PER_BYTE * len(names[name])
				retained := 0
				for i in 0 ..< n {
					retained += ref[i].bytes
				}
				victim: [REF_CAP]bool
				count, kept := n, retained
				victims := 0
				for i in 0 ..< n {
					if count < REF_CAP && kept + bytes <= REF_MAX {
						break
					}
					if !ref_protected(ref[i], frame) {
						victim[i] = true
						victims += 1
						count -= 1
						kept -= ref[i].bytes
					}
				}
				if count < REF_CAP && kept + bytes <= REF_MAX {
					stop = !testing.expectf(t, status == .Ok && got != nil, "step %d: miss %v", step, status)
					w := 0
					for i in 0 ..< n {
						if victim[i] {
							ptrs[ref[i].name] = nil
							continue
						}
						ref[w] = ref[i]
						w += 1
					}
					n = w
					item := Ref_Entry {
						name  = name,
						bytes = bytes,
					}
					ref_mark(&item, frame, slot)
					ref[n] = item
					n += 1
					ptrs[name] = got
					ref_evictions += u64(victims)
				} else {
					stop = !testing.expectf(t, status == .Busy && got == nil, "step %d: expected Busy, got %v", step, status)
				}
			}
			if status == .Ok && !frame && nout < len(outs) {
				outs[nout] = Ref_Pin{name, slot}
				nout += 1
			}
		} else if frame {
			// End the open frame by one of the three legal routes.
			route := (v >> 24) % 3
			ended: Status
			switch route {
			case 0:
				ended = abort_frame(&r.c, fid)
			case 1:
				ended = seal_frame(&r.c, fid)
				if ended == .Ok {
					ended = discard_frame(&r.c, fid)
				}
			case:
				ended = seal_frame(&r.c, fid)
				if ended == .Ok {
					ended = submit_frame(&r.c, fid)
				}
				if ended == .Ok {
					ended = complete_frame(&r.c, fid)
				}
			}
			stop = !testing.expectf(t, ended == .Ok && phase(&r.c) == .Idle && active_frame(&r.c) == 0, "step %d: frame end %v", step, ended)
			open = false
		} else {
			j := int((v >> 24) % u64(nout))
			p := outs[j]
			released := release_slot(&r.c, ptrs[p.name], p.slot)
			stop = !testing.expectf(t, released, "step %d: release of a recorded pin", step)
			outs[j] = outs[nout - 1]
			nout -= 1
			for i in 0 ..< n {
				if ref[i].name == p.name {
					ref[i].pins[p.slot] -= 1
				}
			}
		}

		// The cache and the reference must now be the same sequence.
		listed_n, listed_ok := ordered_entries(&r.c, listed[:])
		agree := listed_ok && listed_n == n
		if agree {
			for i in 0 ..< n {
				e := listed[i]
				if e.text != names[ref[i].name] || e != ptrs[ref[i].name] || e.bytes != ref[i].bytes {
					agree = false
				}
				if !frame && (int(e.pins[0]) != ref[i].pins[0] || int(e.pins[1]) != ref[i].pins[1]) {
					agree = false
				}
				if frame && is_protected(&r.c, e) != (open && ref[i].held) {
					agree = false
				}
			}
		}
		stop = !testing.expectf(t, agree, "step %d: resident order or pins diverged from the reference", step) || stop
		ok, why := verify_invariants(&r.c)
		stop = !testing.expectf(t, ok, "step %d: invariants: %s", step, why) || stop
		if stop {
			break
		}
	}

	st := stats(&r.c)
	testing.expect_value(t, st.hits, ref_hits)
	testing.expect_value(t, st.evictions, ref_evictions)
	testing.expect_value(t, st.live, n)
	if frame {
		if open {
			testing.expect_value(t, abort_frame(&r.c, fid), Status.Ok)
		}
	} else {
		for i in 0 ..< nout {
			testing.expect(t, release_slot(&r.c, ptrs[outs[i].name], outs[i].slot))
		}
		testing.expect_value(t, stats(&r.c).total_pins, u32(0))
	}
	rig_close(t, r)
}

@(test)
slot_cache_matches_a_naive_reference_under_random_pins :: proc(t: ^testing.T) {
	for seed in ([?]u64{1, 0x9e3779b97f4a7c15, 12345, 0xdeadbeefcafe}) {
		random_against_reference(t, SLOTS, seed)
	}
}

@(test)
frame_cache_matches_a_naive_reference_under_random_frames :: proc(t: ^testing.T) {
	for seed in ([?]u64{2, 0x2545f4914f6cdd1d, 777, 0xfeedfacefeed}) {
		random_against_reference(t, FRAME, seed)
	}
}

// A hit inside a frame must move the entry behind the frame marker: the oldest unprotected
// resident is then the victim, never a resident this frame already uses.
@(test)
frame_hits_are_protected_and_older_residents_are_evicted_first :: proc(t: ^testing.T) {
	r := new(Rig)
	defer free(r)
	testing.expect_value(t, rig_open(r, 3, 300, FRAME), Status.Ok)
	id, st := begin_frame(&r.c)
	testing.expect_value(t, st, Status.Ok)
	handles: [3]int
	for name, i in ([3]string{"a", "b", "c"}) {
		first, fst0 := acquire_frame(&r.c, id, K(name))
		testing.expect_value(t, fst0, Status.Ok)
		handles[i] = first.sprite.left
	}
	testing.expect_value(t, seal_frame(&r.c, id), Status.Ok)
	testing.expect_value(t, submit_frame(&r.c, id), Status.Ok)
	testing.expect_value(t, complete_frame(&r.c, id), Status.Ok)

	id, st = begin_frame(&r.c)
	testing.expect_value(t, st, Status.Ok)
	hit, hst := acquire_frame(&r.c, id, K("c"))
	testing.expect_value(t, hst, Status.Ok)
	testing.expect(t, hit != nil && hit.sprite.left == handles[2], "the hit is the resident sprite")
	testing.expect(t, is_protected(&r.c, hit))
	d, dst := acquire_frame(&r.c, id, K("d"))
	testing.expect_value(t, dst, Status.Ok)
	testing.expect(t, !r.f.alive[handles[0]] && r.f.alive[handles[1]] && r.f.alive[handles[2]], "a is the oldest unprotected victim")
	e, est := acquire_frame(&r.c, id, K("e"))
	testing.expect_value(t, est, Status.Ok)
	testing.expect(t, !r.f.alive[handles[1]] && r.f.alive[handles[2]], "b follows; the frame's own c survives")
	testing.expect(t, d != nil && e != nil && is_protected(&r.c, d) && is_protected(&r.c, e))

	// Every resident now belongs to the frame: a fourth key cannot be admitted and nothing moves.
	before := take(&r.c)
	f, fst := acquire_frame(&r.c, id, K("f"))
	testing.expect(t, f == nil && fst == .Busy)
	after := take(&r.c)
	after.stats.make_attempts, after.stats.make_successes = before.stats.make_attempts, before.stats.make_successes
	expect_same(t, before, after)
	testing.expect_value(t, abort_frame(&r.c, id), Status.Ok)
	testing.expect(t, !is_protected(&r.c, hit), "protection ends with the frame")
	rig_close(t, r)
}
