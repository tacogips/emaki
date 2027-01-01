// Package modal_focus gives typing back to a window after a modal question. A question
// takes the key window, and AppKit does not always return it when the program pumps events
// itself. plan is the whole decision. focus_darwin.odin reads the facts and carries it out.
package emaki_modal_focus

Key_Window :: enum u8 {
	None, // no window, or one that is no longer visible
	Ours,
	Other,
}

Facts :: struct {
	active:    bool, // the application is active
	visible:   bool, // our window is on screen
	key:       Key_Window,
	responder: bool, // our view is the first responder of our window
	input:     bool, // the input method serves our view
}

Outcome :: enum u8 {
	Ready,
	Waiting, // the application is inactive: ask again when it is active
	Elsewhere, // another visible window has the keyboard and keeps it
	Failed,
}

Plan :: struct {
	make_key: bool,
	seat:     bool, // take the responder away and give it back, which renews the input context
	outcome:  Outcome,
}

plan :: proc(f: Facts) -> Plan {
	p := Plan{seat = !f.responder}
	switch {
	case !f.visible:
		p.outcome = .Ready // nothing is shown, so the responder is all there is
	case !f.active:
		p.outcome = .Waiting
	case f.key == .Other:
		p.outcome = .Elsewhere
	case:
		p.make_key = f.key == .None
		p.seat ||= f.key == .None || !f.input
	}
	return p
}
