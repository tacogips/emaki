package typeset

// The publication state machine. The production flight driver in run.odin
// applies every real event through flight_step and publishes only when the
// transition function reaches Published. typeset.qnt models the same
// machine and replay/ drives this procedure from model traces.
//
// Phase order of a flight
//   Idle -Prepare-> Prepared -Launch-> Running -Exit-> Exited -Page*-> -Validate-> Validated
//   Running -Abort-> Aborting -Reap-> Reaped (counted only when the wait confirmed it)
//   Validated or Reaped -Cleanup-> Cleaned -Publish-> Published
//   Cleaned or Published -Retry-> Idle
//
// A flight publishes only a validated page set after the child is reaped and
// the scratch tree is gone. Every other path ends in Cleaned without pages.

// One page's admission against the running totals. Page count, area and
// encoded length are all checked before the totals advance, so a refusal
// leaves them unchanged.
Totals :: struct {
	pages:  u64,
	pixels: u64,
	bytes:  u64,
}

admit_page :: proc "contextless" (t: Totals, w, h, encoded: u64) -> (next: Totals, ok: bool) {
	if !dims_ok(w, h) || encoded == 0 || t.pages >= MAX_PAGES {
		return t, false
	}
	area, aok := mul_capped(w, h, MAX_PIXELS)
	if !aok || !fits(t.pixels, MAX_PIXELS, area) || !fits(t.bytes, MAX_PNG_TOTAL, encoded) {
		return t, false
	}
	return Totals{pages = t.pages + 1, pixels = t.pixels + area, bytes = t.bytes + encoded}, true
}

Phase :: enum u8 {
	Idle,
	Prepared,
	Running,
	Aborting,
	Exited,
	Reaped,
	Validated,
	Cleaned,
	Published,
}

Verdict :: enum u8 {
	None,
	Pages,
	Worker_Failed,
	Temporary,
	Invalid,
	Cancelled,
}

Op :: enum u8 {
	Prepare,
	Launch,
	Exit,
	Abort,
	Reap,
	Page,
	Validate,
	Cleanup,
	Publish,
	Retry,
}

// Abort causes. They map to Temporary except explicit cancellation.
ABORT_TIMEOUT :: 0
ABORT_WAIT_FAILED :: 1
ABORT_CANCEL :: 2

// Reap outcomes. A lost wait does not prove that the child is alive or gone.
REAP_CONFIRMED :: 0
REAP_LOST :: 1

Action :: struct {
	op:      Op,
	ok:      bool,
	kind:    u8,
	w, h, n: u64,
}

Flight :: struct {
	phase:     Phase,
	verdict:   Verdict,
	owned:     bool, // the child is alive and unreaped
	scratch:   bool, // the private directory exists
	bad:       bool, // some page was refused
	published: bool,
	launches:  int,
	reaps:     int,
	lost:      int, // children whose wait could not be confirmed
	attempts:  int,
	totals:    Totals,
	total:     u64,
}

flight_step :: proc "contextless" (s: Flight, a: Action) -> (n: Flight, enabled: bool) {
	n = s
	switch a.op {
	case .Prepare:
		if s.phase != .Idle {
			return s, false
		}
		if a.ok {
			n.phase, n.scratch = .Prepared, true
		} else {
			n.phase, n.verdict = .Cleaned, .Temporary
		}
	case .Launch:
		if s.phase != .Prepared {
			return s, false
		}
		if a.ok {
			n.phase, n.owned = .Running, true
			n.launches += 1
		} else {
			n.phase, n.verdict = .Reaped, .Temporary
		}
	case .Exit:
		if s.phase != .Running || !s.owned {
			return s, false
		}
		n.owned = false
		n.reaps += 1
		if a.ok {
			n.phase = .Exited
		} else {
			// kind 1 is a signal death, anything else a definitive nonzero exit
			n.phase = .Reaped
			n.verdict = Verdict.Temporary if a.kind == 1 else Verdict.Worker_Failed
		}
	case .Abort:
		if s.phase != .Running || a.kind > ABORT_CANCEL {
			return s, false
		}
		n.phase = .Aborting
		n.verdict = Verdict.Cancelled if a.kind == ABORT_CANCEL else Verdict.Temporary
	case .Reap:
		if s.phase != .Aborting || !s.owned || a.kind > REAP_LOST {
			return s, false
		}
		n.phase, n.owned = .Reaped, false
		if a.kind == REAP_CONFIRMED {
			n.reaps += 1
		} else {
			n.lost += 1
		}
	case .Page:
		if s.phase != .Exited || s.bad {
			return s, false
		}
		next, admitted := admit_page(s.totals, a.w, a.h, a.n)
		if a.ok && admitted {
			n.totals = next
		} else {
			// kind 1 is a provider allocation failure, anything else invalid output
			n.bad = true
			n.verdict = Verdict.Temporary if a.kind == 1 else Verdict.Invalid
			n.totals = {}
		}
	case .Validate:
		if s.phase != .Exited {
			return s, false
		}
		n.phase = .Validated
		if !s.bad && a.ok && s.totals.pages >= 1 && a.n == s.totals.pages {
			n.total = a.n
			n.verdict = .Pages
		} else {
			if !s.bad {
				n.verdict = .Invalid
			}
			n.totals = {}
		}
	case .Cleanup:
		if (s.phase != .Reaped && s.phase != .Validated) || s.owned || !s.scratch {
			return s, false
		}
		n.phase = .Cleaned
		if a.ok {
			n.scratch = false
		} else {
			n.verdict, n.totals, n.total = .Temporary, {}, 0
		}
	case .Publish:
		if s.phase != .Cleaned || s.verdict != .Pages || s.owned || s.scratch || s.totals.pages < 1 {
			return s, false
		}
		n.phase, n.published = .Published, true
	case .Retry:
		if (s.phase != .Cleaned && s.phase != .Published) || (s.phase == .Cleaned && s.verdict == .Pages) {
			return s, false
		}
		n = Flight {
			launches = s.launches,
			reaps    = s.reaps,
			lost     = s.lost,
			attempts = s.attempts + 1,
		}
	}
	return n, true
}
