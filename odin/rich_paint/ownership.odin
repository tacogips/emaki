#+build darwin
package rich_paint

// A scoped owner retains this identity until the exact frame is retired.
// Command cookies are compared as values and never dereferenced on retirement.
Frame_Binding :: struct {
	frame: Frame_Handle,
	owner, serial: u64,
	command: uintptr,
}

@(private)
owned_record :: proc(p: ^Painter, key: Frame_Binding) -> (^Frame_Rec, Error) {
	if p == nil || !p.ready {return nil,.Not_Ready}
	if p.traversing {return nil,.Busy}
	if _,err := ledger_frame(&p.ledger,key.frame); err != .None {return nil,err}
	fr := frame_rec(p,key.frame.slot)
	if key.owner == 0 || key.serial == 0 || fr.binding != key {return nil,.Stale}
	if p.hold.kind != .None && (p.hold.owner != key.owner || p.hold.serial != key.serial || p.hold.frame != key.frame) {
		return nil,.Busy
	}
	return fr,.None
}

freeze_frame :: proc(p: ^Painter,key: Frame_Binding) -> Error {
	if _,err := owned_record(p,key); err != .None {return err}
	if p.hold.kind != .None {return .Busy}
	f,err := ledger_check_open(&p.ledger,key.frame)
	if err != .None {return err}
	if len(f.panels) != 1 || f.panels[0].phase != .Encoded {return .Wrong_Phase}
	p.hold = {.Uncertain,key.frame,key.owner,key.serial}
	return .None
}

// Actual submission must have been confirmed by the parent. A failed
// transfer leaves atlas writes blocked until terminal proof.
transfer_frozen :: proc(p: ^Painter,key: Frame_Binding) -> Error {
	fr,e := owned_record(p,key)
	if e != .None {return e}
	if p.hold.kind != .Uncertain {return .Wrong_Phase}
	token,err := ledger_submit(&p.ledger,key.frame)
	if err != .None {
		p.hold.kind = .Quarantine
		return err
	}
	fr.submitted = token
	p.hold = {}
	return .None
}

@(private)
release_open :: proc(p: ^Painter,key: Frame_Binding,terminal: bool) -> Error {
	if _,e := owned_record(p,key); e != .None {return e}
	if (p.hold.kind == .Quarantine) != terminal {return .Wrong_Phase}
	e := abort_locked(p,key.frame)
	if e == .None {p.hold = {}}
	return e
}

// Requires a discarded command that can no longer execute.
release_discarded :: proc(p: ^Painter,key: Frame_Binding) -> Error {
	return release_open(p,key,false)
}

// Requires a terminal command after failed transfer.
release_terminal :: proc(p: ^Painter,key: Frame_Binding) -> Error {
	return release_open(p,key,true)
}

complete_owned :: proc(p: ^Painter,key: Frame_Binding) -> Error {
	fr,e := owned_record(p,key)
	if e != .None {return e}
	if p.hold.kind != .None || fr.submitted == {} {return .Wrong_Phase}
	return complete_locked(p,fr.submitted)
}
