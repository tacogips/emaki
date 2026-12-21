package emaki_workspace_decision

Wake_Ticket :: struct {deadline, lifetime, serial: u64}
Wake :: struct {
	ticket: Wake_Ticket,
	armed, due: bool,
}

// An early wake is valid. The controller decides whether to rearm.
// The timer adapter rejects superseded native objects before calling here.
wake_claim :: proc(w: ^Wake, current: Wake_Ticket, live, fired, busy: bool) -> bool {
	if !live || !w.armed || w.ticket != current {
		w^ = {}
		return false
	}
	if !fired && !w.due {return false}
	if busy {
		w.due = true
		return false
	}
	w^ = {}
	return true
}

// The unattended scheduler has no native timer. It polls the armed deadline on
// its own clock. Before the deadline nothing is claimed and nothing is cleared.
wake_due :: proc(w: Wake, now: u64) -> bool {
	return w.armed && now >= w.ticket.deadline
}

// A poll at or after the deadline is one fire. Identity, busy latching and
// single consumption stay with wake_claim, so a stale or stopped ticket is
// cleared exactly as it would be for a native timer.
wake_sweep :: proc(w: ^Wake, current: Wake_Ticket, live: bool, now: u64, busy: bool) -> bool {
	return wake_claim(w, current, live, wake_due(w^, now), busy)
}
