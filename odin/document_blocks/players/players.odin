// Package document_blocks_players decides which visible videos of a document own a
// decoder. It is pure: the owner applies every Effect to a real player in the order
// Dispose before Start. players.qnt is the model; replay/ runs these procedures.
package document_blocks_players

MAX_PLAYERS :: 2

Phase :: enum u8 {Free, Live, Draining}

Player :: struct {
	phase:          Phase,
	epoch, element: u64,
}

// Zero value: no players, nothing wanted. An element id may be zero, so demand has a flag.
Pool :: struct {
	players:       [MAX_PLAYERS]Player,
	epoch, wanted: u64,
	has_wanted:    bool,
	closing:       bool,
}

Effect :: enum u8 {None, Start, Dispose}

@(private)
contains :: proc(list: []u64, element: u64) -> bool {
	for e in list {
		if e == element {return true}
	}
	return false
}

@(private)
live_for :: proc(p: ^Pool, element: u64) -> bool {
	for x in p.players {
		if x.phase == .Live && x.element == element {return true}
	}
	return false
}

@(private)
dispose :: proc(p: ^Pool, i: int, out: ^[MAX_PLAYERS]Effect) {
	p.players[i].phase = .Draining
	out[i] = .Dispose
}

// A new epoch: every Live player is disposed and demand is forgotten.
replace :: proc(p: ^Pool, epoch: u64) -> (out: [MAX_PLAYERS]Effect) {
	for x, i in p.players {
		if x.phase == .Live {dispose(p, i, &out)}
	}
	p.epoch = epoch
	p.wanted, p.has_wanted = 0, false
	return
}

// playable: visible videos that have not failed, in document order.
reconcile :: proc(p: ^Pool, playable: []u64) -> (out: [MAX_PLAYERS]Effect) {
	if p.has_wanted && !contains(playable, p.wanted) {p.wanted, p.has_wanted = 0, false}
	for x, i in p.players {
		if x.phase == .Live && !contains(playable, x.element) {dispose(p, i, &out)}
	}
	if p.closing {return}
	if p.has_wanted && !live_for(p, p.wanted) {
		free, draining := false, false
		for x in p.players {
			free ||= x.phase == .Free
			draining ||= x.phase == .Draining
		}
		if !free && !draining {
			for x, i in p.players {
				if x.phase == .Live {
					dispose(p, i, &out)
					break
				}
			}
		}
	}
	for &x, i in p.players {
		if x.phase != .Free {continue}
		element: u64
		found := false
		if p.has_wanted && !live_for(p, p.wanted) {
			element, found = p.wanted, true
		} else {
			for e in playable {
				if !live_for(p, e) {
					element, found = e, true
					break
				}
			}
		}
		if !found {continue}
		x = {phase = .Live, epoch = p.epoch, element = element}
		out[i] = .Start
	}
	if p.has_wanted && live_for(p, p.wanted) {p.wanted, p.has_wanted = 0, false}
	return
}

// The user pressed a video that has no player.
want :: proc(p: ^Pool, element: u64) {
	if p.closing {return}
	p.wanted, p.has_wanted = element, true
}

// A failed player is retired; the caller then leaves its element out of playable.
fail :: proc(p: ^Pool, i: int) -> Effect {
	if i < 0 || i >= MAX_PLAYERS || p.players[i].phase != .Live {return .None}
	p.players[i].phase = .Draining
	return .Dispose
}

// The player's threads are joined. False in any other phase.
drained :: proc(p: ^Pool, i: int) -> bool {
	if i < 0 || i >= MAX_PLAYERS || p.players[i].phase != .Draining {return false}
	p.players[i] = {}
	return true
}

// No start after this.
shut :: proc(p: ^Pool) -> (out: [MAX_PLAYERS]Effect) {
	for x, i in p.players {
		if x.phase == .Live {dispose(p, i, &out)}
	}
	p.closing = true
	p.wanted, p.has_wanted = 0, false
	return
}
