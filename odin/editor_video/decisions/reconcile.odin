package editor_video_decisions

// Reconciliation is a plan only: callers revoke before admitting and must
// copy keys before returning from the guarded document snapshot. Draining
// slots remain occupied, including slots revoked by this plan.
MAX_RESIDENTS :: 4

Resident_Key :: struct {
	state: Slot_State,
	id: u64,
	src: string,
	poster_present: bool,
	poster: string,
}
Demand_Key :: struct {
	id: u64,
	src: string,
	poster_present: bool,
	poster: string,
}
Reconcile_Plan :: struct {
	revoke: [MAX_RESIDENTS]bool,
	// -1 means no admission. Values index the selected demand slice.
	admit: [MAX_RESIDENTS]int,
	blocked: bool,
}

// selected contains at most MAX_RESIDENTS distinct, supported visible candidates in
// provider order. A Starting slot is invalid outside synchronous setup.
plan_reconcile :: proc(slots: [MAX_RESIDENTS]Resident_Key, selected: []Demand_Key) -> (plan: Reconcile_Plan, ok: bool) {
	for &index in plan.admit {index = -1}
	if len(selected) > MAX_RESIDENTS {return {}, false}
	for d, i in selected {
		if !supported_key(d.src, d.poster_present, d.poster) {return {}, false}
		for prev in selected[:i] {
			if prev.id == d.id {return {}, false}
		}
	}
	for s, i in slots {
		// Only stable states can be observed at this boundary. Reject invalid
		// enum values too, instead of silently treating them as occupied slots.
		#partial switch s.state {
		case .Free, .Live, .Failed, .Draining:
		case:
			return {}, false
		}
		if s.state == .Live || s.state == .Failed {
			for j in 0 ..< i {
				prior := slots[j]
				if (prior.state == .Live || prior.state == .Failed) && prior.id == s.id {return {}, false}
			}
		}
	}
	matched: [MAX_RESIDENTS]bool
	for s, i in slots {
		if s.state != .Live && s.state != .Failed {continue}
		found := false
		for d, j in selected {
			if s.id == d.id && same_key(s.src, s.poster_present, s.poster, d.src, d.poster_present, d.poster) {
				matched[j] = true
				found = true
				break
			}
		}
		plan.revoke[i] = !found
	}
	for _, j in selected {
		if matched[j] {continue}
		placed := false
		for s, i in slots {
			if s.state == .Free && plan.admit[i] == -1 {
				plan.admit[i] = j
				placed = true
				break
			}
		}
		if !placed {plan.blocked = true}
	}
	return plan, true
}
