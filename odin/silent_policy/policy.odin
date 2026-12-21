package silent_policy

// Value-only decisions for delivering synthetic input to an already configured
// Gekko unattended run. Nothing here owns storage or imports an editor, AppKit or
// Gekko. Adapters (document_host/native and rich_editor) sample scalar facts, hold a
// Life value and apply the returned decision; the replay under tests/silent_editor
// calls exactly these procedures.
//
// Delivery drives a window that is already inert. It never implies that the
// application was activated, that a window became key, or that a person acted.

// ---- admission ----------------------------------------------------------------

Admission_Input :: struct {
	driver:     bool, // a callback was supplied
	unattended: bool, // Config.unattended
	activate:   bool, // Config.activate
	excluded:   bool, // Gekko's unattended_config_failure is not None
	reading:    bool, // a reading handler or a finite session owns the run
}

Admission :: enum u8 {
	Plain,             // no driver: existing behavior unchanged
	Driven,            // driver admitted
	Reject_Mixed,      // unattended together with activation
	Reject_Unattended, // driver without unattended
	Reject_Activation, // driver with activation
	Reject_Config,     // incompatible Gekko configuration
	Reject_Reading,    // reading handler or finite session
}

admit :: proc(i: Admission_Input) -> Admission {
	if i.unattended && i.activate {return .Reject_Mixed}
	if !i.driver {return .Plain}
	if i.activate {return .Reject_Activation}
	if !i.unattended {return .Reject_Unattended}
	if i.excluded {return .Reject_Config}
	if i.reading {return .Reject_Reading}
	return .Driven
}

admitted :: proc(a: Admission) -> bool {
	return a == .Plain || a == .Driven
}

// ---- lifecycle ----------------------------------------------------------------

Phase :: enum u8 {
	Live,
	Stopping, // stop requested, failure recorded or closing
	Quiesced, // the event loop has unwound
}

// Everything the policy remembers. Owned by the adapter, copied by value.
Life :: struct {
	phase:      Phase,
	failed:     bool,
	in_turn:    bool, // one service turn is on the stack
	in_driver:  bool, // the callback is on the stack (the grant is open)
	served:     bool, // a delivery already happened in this turn
	retry:      bool, // exactly one pending busy retry
	deliveries: u32,
	wakes:      u32, // display requests made for retries
}

terminal :: proc(l: Life) -> bool {
	return l.phase != .Live || l.failed
}

// Observations sampled by the adapter. Each is a positive fact: false means not
// established, so an unknown observation can never authorize delivery.
Facts :: struct {
	driver:     bool, // admitted driver with a callback
	right:      bool, // the call is for the host's current window
	live:       bool, // initialized, matching window, attached view
	service:    bool, // Gekko's service hook is on the stack
	depth_zero: bool, // draw and dispatch depths are zero
	idle:       bool, // host, panel and bridge are idle
	inert:      bool, // process inert: accessory, inactive, no loop, no key or visible window
	hidden:     bool, // this window is invisible, not key and not main
	unfocused:  bool, // no effective native focus
	gpu_ok:     bool, // no exposure or GPU error
	settled:    bool, // the outstanding submission sequence has settled
}

Denial :: enum u8 {
	None, // deliver
	Terminal,
	No_Driver,
	Reentry,
	Duplicate,
	Wrong_Window,
	Not_Live,
	Not_Service,
	Depth,
	Busy,
	Process,
	Exposed,
	Focused,
	Gpu,
}

// Whether the callback may run now. Terminal conditions outrank everything.
decide :: proc(l: Life, f: Facts) -> Denial {
	if terminal(l) {return .Terminal}
	if !f.driver {return .No_Driver}
	if l.in_driver {return .Reentry}
	if l.served {return .Duplicate}
	if !f.right {return .Wrong_Window}
	if !f.live {return .Not_Live}
	if !f.service {return .Not_Service}
	if !f.depth_zero {return .Depth}
	if !f.idle {return .Busy}
	if !f.inert {return .Process}
	if !f.hidden {return .Exposed}
	if !f.unfocused {return .Focused}
	if !f.gpu_ok {return .Gpu}
	return .None
}

Event :: enum u8 {
	Turn_Begin, // a Gekko service turn starts (guarded separately from editor busy flags)
	Deliver,    // the adapter asks to run the callback
	Driver_Return,
	Turn_End,
	Stop,       // request_close or any stop
	Fail,       // failure recorded
	Quiesce,
	Busy_Draw,  // an unattended viewer draw returned Busy
	Settle,     // the service observed completion of the outstanding sequence
	Gpu_Error,  // a GPU failure was observed
}

Effect :: enum u8 {
	None,
	Run_Driver,      // call the callback now
	Request_Display, // request one display
	Refused,         // the event was refused
}

// One pure transition. The denial explains a refusal of Turn_Begin, Deliver or
// a Settle that found a GPU failure.
step :: proc(l: Life, e: Event, f: Facts) -> (n: Life, fx: Effect, d: Denial) {
	n = l
	switch e {
	case .Turn_Begin:
		if terminal(l) {return n, .Refused, .Terminal}
		if !f.right {return n, .Refused, .Wrong_Window}
		if l.in_turn || !f.service {return n, .Refused, .Reentry}
		n.in_turn = true
		n.served = false
	case .Deliver:
		if terminal(l) {return n, .Refused, .Terminal}
		if !l.in_turn {return n, .Refused, .Not_Service}
		d = decide(l, f)
		if d != .None {return n, .Refused, d}
		n.in_driver = true
		n.served = true
		n.deliveries += 1
		fx = .Run_Driver
	case .Driver_Return:
		n.in_driver = false
	case .Turn_End:
		n.in_turn = false
		n.in_driver = false
	case .Stop:
		if n.phase == .Live {n.phase = .Stopping}
		n.retry = false
	case .Fail:
		n.failed = true
		if n.phase == .Live {n.phase = .Stopping}
		n.retry = false
	case .Quiesce:
		n.phase = .Quiesced
		n.retry = false
	case .Busy_Draw:
		// One pending retry; another Busy re-arms the same single flag.
		if !terminal(l) {n.retry = true}
	case .Settle:
		if l.retry && !terminal(l) && f.settled {
			if !f.gpu_ok {
				n.failed = true
				n.phase = .Stopping
				n.retry = false
				return n, .Refused, .Gpu
			}
			n.retry = false
			n.wakes += 1
			fx = .Request_Display
		}
	case .Gpu_Error:
		n.failed = true
		if n.phase == .Live {n.phase = .Stopping}
		n.retry = false
	}
	return
}

// The grant that lets synthetic input pass the editor's focus guards exists only
// while the callback is on the stack and the run is not terminal.
grant_open :: proc(l: Life) -> bool {
	return l.in_driver && !terminal(l)
}
