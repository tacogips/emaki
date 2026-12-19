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
