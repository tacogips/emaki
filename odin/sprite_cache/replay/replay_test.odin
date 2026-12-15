#+test
#+build darwin
package main

// The replay driver itself: its action mapping, its refusal of unknown or malformed input and
// its independent comparison. Traces are replayed by check.py through the compiled driver.

import "core:testing"
import sc ".."
import q "../../../vendor/raven/quint-odin"

fresh_state :: proc(t: ^testing.T, mode: int) -> ^State {
	s := new(State)
	testing.expect(t, apply_init(s, Action{op = "init", a1 = mode}))
	return s
}

expected_of :: proc(s: ^State, st: string, ord: []Ent, gone: []int) -> Expected {
	stats := sc.stats(&s.c)
	return Expected {
		op = "x",
		st = st,
		ready = s.c.ready,
		mode = int(sc.mode_of(&s.c)),
		phase = int(sc.phase(&s.c)),
		last_id = int(sc.last_frame(&s.c)),
		active = int(sc.active_frame(&s.c)),
		bytes = stats.bytes,
		hits = int(stats.hits),
		adm = int(stats.admissions),
		evi = int(stats.evictions),
		att = int(stats.make_attempts),
		suc = int(stats.make_successes),
		made = s.f.next,
		gone = gone,
		ord = ord,
	}
}

@(test)
unknown_malformed_and_out_of_range_actions_are_rejected :: proc(t: ^testing.T) {
	s := fresh_state(t, 0)
	defer {
		cleanup(s)
		free(s)
	}
	testing.expect(t, !apply_step(s, Action{op = "bogus"}))
	testing.expect(t, !apply_step(s, Action{op = "acq_slot", a1 = 6}))
	testing.expect(t, !apply_step(s, Action{op = "acq_slot", a1 = 0, fl = 4}))
	testing.expect(t, !apply_step(s, Action{op = "acq_frame", a1 = 0, a3 = 3}))
	testing.expect(t, !apply_step(s, Action{op = "rel_slot", a1 = -1}))
	testing.expect(t, !apply_step(s, Action{op = "init", a1 = 2}))
	testing.expect(t, !apply_step(s, Action{op = "assert", a1 = 1}))
	testing.expect(t, apply_step(s, Action{op = "assert"}))
	testing.expect(t, !apply_init(s, Action{op = "acq_slot"}))
}

@(test)
the_comparison_reads_production_and_detects_divergence :: proc(t: ^testing.T) {
	s := fresh_state(t, 0)
	defer {
		cleanup(s)
		free(s)
	}
	testing.expect(t, apply_step(s, Action{op = "acq_slot", a1 = 0, a2 = 1}))
	testing.expect_value(t, s.st, "ok")
	want := []Ent{{k = 0, h = 1, p0 = 0, p1 = 1}}
	diffs: [dynamic]q.Field_Diff
	defer delete(diffs)
	testing.expect(t, compare(s, expected_of(s, "ok", want, nil), &diffs))
	testing.expect_value(t, len(diffs), 0)
	// A wrong pin, a wrong identity and a wrong status are each reported.
	for bad in ([?]Ent{{k = 0, h = 1, p0 = 1, p1 = 1}, {k = 0, h = 2, p0 = 0, p1 = 1}, {k = 1, h = 1, p0 = 0, p1 = 1}}) {
		clear(&diffs)
		w := []Ent{bad}
		testing.expect(t, !compare(s, expected_of(s, "ok", w, nil), &diffs))
		testing.expect(t, len(diffs) > 0)
	}
	clear(&diffs)
	testing.expect(t, !compare(s, expected_of(s, "busy", want, nil), &diffs))
	// Failure injection reaches the right stage and is disarmed afterwards.
	testing.expect(t, apply_step(s, Action{op = "acq_slot", a1 = 1, fl = 1}))
	testing.expect_value(t, s.st, "failed")
	testing.expect(t, apply_step(s, Action{op = "acq_slot", a1 = 1, fl = 2}))
	testing.expect_value(t, s.st, "allocation")
	testing.expect(t, apply_step(s, Action{op = "acq_slot", a1 = 1, fl = 3}))
	testing.expect_value(t, s.st, "allocation")
	testing.expect(t, apply_step(s, Action{op = "acq_slot", a1 = 1}))
	testing.expect_value(t, s.st, "ok")
	testing.expect(t, apply_step(s, Action{op = "acq_slot", a1 = 4}))
	testing.expect_value(t, s.st, "limit")
	testing.expect(t, apply_step(s, Action{op = "rel_slot", a1 = 3}))
	testing.expect_value(t, s.st, "none") // a key that is not resident passes nil
	testing.expect(t, apply_step(s, Action{op = "destroy"}))
	testing.expect_value(t, s.st, "refused")
}

@(test)
frame_ids_come_from_the_driver_not_the_model :: proc(t: ^testing.T) {
	s := fresh_state(t, 1)
	defer {
		cleanup(s)
		free(s)
	}
	testing.expect(t, apply_step(s, Action{op = "begin"}))
	testing.expect_value(t, s.frame, sc.Frame_Id(1))
	testing.expect(t, apply_step(s, Action{op = "acq_frame", a1 = 0, a3 = 2})) // wrong id
	testing.expect_value(t, s.st, "state")
	testing.expect(t, apply_step(s, Action{op = "acq_frame", a1 = 0, a3 = 1})) // zero id
	testing.expect_value(t, s.st, "state")
	testing.expect(t, apply_step(s, Action{op = "acq_frame", a1 = 0, a3 = 0}))
	testing.expect_value(t, s.st, "ok")
	for op in ([?]string{"seal", "submit", "complete"}) {
		testing.expect(t, apply_step(s, Action{op = op}))
		testing.expect_value(t, s.st, "ok")
	}
	testing.expect_value(t, sc.phase(&s.c), sc.Phase.Idle)
}

@(test)
returned_identity_and_per_resident_charge_divergence_is_detected :: proc(t: ^testing.T) {
	s := fresh_state(t, 0)
	defer {
		cleanup(s)
		free(s)
	}
	testing.expect(t, apply_step(s, Action{op = "acq_slot", a1 = 0, a2 = 1}))
	testing.expect(t, apply_step(s, Action{op = "acq_slot", a1 = 1, a2 = 1}))
	want := []Ent{{k = 0, h = 1, p0 = 0, p1 = 1}, {k = 1, h = 2, p0 = 0, p1 = 1}}
	diffs: [dynamic]q.Field_Diff
	defer delete(diffs)
	testing.expect(t, s.acquired && s.last_entry != nil)
	testing.expect(t, compare(s, expected_of(s, "ok", want, nil), &diffs))
	testing.expect_value(t, len(diffs), 0)
	has :: proc(diffs: [dynamic]q.Field_Diff, field: string) -> bool {
		for d in diffs {
			if d.field == field {
				return true
			}
		}
		return false
	}
	// The returned pointer is an older resident, not the newest one.
	good := s.last_entry
	buf: [8]^sc.Entry
	_, _ = sc.ordered_entries(&s.c, buf[:])
	s.last_entry = buf[0]
	clear(&diffs)
	testing.expect(t, !compare(s, expected_of(s, "ok", want, nil), &diffs))
	testing.expect(t, has(diffs, "returned identity"))
	// A nil identity on success is a divergence.
	s.last_entry = nil
	clear(&diffs)
	testing.expect(t, !compare(s, expected_of(s, "ok", want, nil), &diffs))
	testing.expect(t, has(diffs, "returned identity"))
	// A non-nil identity on a reported failure is a divergence (status agrees with the model).
	s.last_entry = good
	s.st = "limit"
	clear(&diffs)
	testing.expect(t, !compare(s, expected_of(s, "limit", want, nil), &diffs))
	testing.expect(t, has(diffs, "returned identity on failure"))
	s.st = "ok"
	// A resident whose charge differs from the backend's report is detected by its own field.
	good.bytes += 1
	clear(&diffs)
	testing.expect(t, !compare(s, expected_of(s, "ok", want, nil), &diffs))
	testing.expect(t, has(diffs, "ord[1] bytes"))
	good.bytes -= 1
	// A real failed acquire returns nil and compares clean.
	testing.expect(t, apply_step(s, Action{op = "acq_slot", a1 = 4}))
	testing.expect_value(t, s.st, "limit")
	testing.expect(t, s.acquired && s.last_entry == nil)
	clear(&diffs)
	// The backend made handle 3 before the charge was known to exceed the limit and the cache
	// destroyed it, so the destroy history is [3].
	testing.expect(t, compare(s, expected_of(s, "limit", want, []int{3}), &diffs))
	testing.expect_value(t, len(diffs), 0)
	// Non-acquire actions clear the recorded identity.
	testing.expect(t, apply_step(s, Action{op = "assert"}))
	testing.expect(t, !s.acquired)
}
