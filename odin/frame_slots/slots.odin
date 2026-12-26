package emaki_frame_slots

// The two completion slots of a window host: reconciliation after a draw unwound and
// completion on the main thread. It owns values only. Each host keeps its counters, its
// deferred damage, its sticky failure, wake and close rules and the actual releases, and
// applies what these transitions report.

SLOT_COUNT :: 2

Slot_State :: enum u8 {
	Free,
	Reserved, // claimed by a draw before encoding; no obligation yet
	Encoded, // encoded in a draw; whether Gekko committed it is not yet known
	Submitted, // reconciled as committed; its completion is outstanding
}

Slot :: struct {
	state:   Slot_State,
	inc:     u64, // unique incarnation while occupied
	seq:     u32, // window submission sequence
	serial:  u64, // damage serial the frame covers
	has_sub: bool, // one release obligation: a view submission or retained payloads
}

Complete_Result :: enum u8 {
	Ignored, // stale or duplicate report
	Done,
}

// `submitted` is the count of sequences Gekko committed, inclusive. An Encoded slot beyond
// it never reached the GPU: it is freed and counted as abandoned, and its obligation, if
// any, is counted as released.
reconcile :: proc(slots: ^[SLOT_COUNT]Slot, submitted: u32) -> (abandoned, released: int) {
	for &s in slots {
		if s.state != .Encoded {
			continue
		}
		if s.seq <= submitted {
			s.state = .Submitted
			continue
		}
		if s.has_sub {
			released += 1
		}
		s = Slot{}
		abandoned += 1
	}
	return
}

// A report for a free or reserved slot, another incarnation or an index out of range is
// Ignored and changes nothing. Otherwise the slot is freed, also when the report precedes
// reconciliation. acked is the serial the frame covered, or zero after an error.
complete :: proc(
	slots: ^[SLOT_COUNT]Slot,
	idx: int,
	inc: u64,
	ok: bool,
) -> (
	result: Complete_Result,
	released: int,
	acked: u64,
) {
	if idx < 0 || idx >= SLOT_COUNT {
		return .Ignored, 0, 0
	}
	s := &slots[idx]
	if (s.state != .Encoded && s.state != .Submitted) || s.inc != inc {
		return .Ignored, 0, 0
	}
	if s.has_sub {
		released = 1
	}
	if ok {
		acked = s.serial
	}
	s^ = Slot{}
	return .Done, released, acked
}
