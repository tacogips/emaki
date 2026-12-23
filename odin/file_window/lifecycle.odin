// Package file_window hosts one file_editor.Session in a native macOS window. The design
// and its limits are in design.md. This file is the pure lifecycle decision, mirrored by
// tests/file_window/proofs/Verified.lean.
package file_window

import fe "../file_editor"

Phase :: enum u8 {
	Live,
	Closing,
	Released,
}

Request :: enum u8 {
	Close,
	Complete, // the approved close has finished and resources may be released
	Other,
}

// Values only. The host reads them from the control and the session.
Facts :: struct {
	busy:      bool, // a command or dialog is already running
	marked:    bool, // the control holds unresolved composition
	live:      string,
	baseline:  string,
	answer:    fe.Choice, // the discard answer given for this request
	permitted: bool, // the session approved the close
}

Step :: struct {
	phase:   Phase,
	close:   bool,
	release: bool,
}

// lifecycle_step advances Live to Closing only for an idle, unmarked, approved close of a
// byte-clean or explicitly discarded document. Release happens once, from Closing.
lifecycle_step :: proc(phase: Phase, request: Request, f: Facts) -> Step {
	switch phase {
	case .Live:
		if request == .Close &&
		   !f.busy &&
		   !f.marked &&
		   f.permitted &&
		   (f.live == f.baseline || f.answer == .Accept) {
			return Step{phase = .Closing, close = true}
		}
	case .Closing:
		if request == .Complete {
			return Step{phase = .Released, release = true}
		}
	case .Released:
	}
	return Step{phase = phase}
}
