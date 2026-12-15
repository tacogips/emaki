// Package terminal_process is the production process adapter for the terminal core.
//
// It owns one joinable worker per adapter, a one-slot job ledger and mailbox, the child
// process group, the pipe descriptors and the result envelope. It imports the public
// terminal package and system APIs only: no UI, no document pointer, no clipboard and no
// callback into the host. The worker has no reference to live session state; it sees
// immutable copies of one Request.
//
// Authority. Nothing here decides to run a command. The host calls Runner.start only
// with the owned Request that `session_submit` returned for one fresh, explicit Return
// delivery. Tests and smoke runs use `Fake_Runner` (no process) or the opt-in fixture
// executables listed in design notes; neither ever starts a user shell.
//
// This file is the portable part: the ledger is the single lock-protected state that
// says which request identity K = (generation, serial, kind) is outstanding and in which
// stage. Its transitions are the ones verified in ../native_notes/Lifetime.lean and
// modeled in ../native_notes/native.qnt.
package terminal_process

import term ".."

// Key is the identity of one outstanding job. A serial may repeat across generations.
Key :: struct {
	generation: u64,
	serial:     u64,
	kind:       term.Request_Kind,
}

key_of_request :: proc(r: ^term.Request) -> Key {
	return Key{r.generation, r.serial, r.kind}
}

// Stage of the single job slot. At most one key is outstanding across all stages.
Stage :: enum u8 {
	Idle,
	Queued, // copied, published under the lock, not yet taken by the worker
	Working, // owned by the worker
	Published, // the worker published one envelope (mailbox full)
	Held, // the UI took the envelope and owns it until release
}

Start_Status :: enum u8 {
	Accepted,
	Busy, // a key is already outstanding
	Shutdown,
	Invalid, // kind None or an incomplete request
	Out_Of_Memory,
	Unavailable, // the worker could not be started
}

Stop_Status :: enum u8 {
	Recorded, // the outstanding key matched and stop is now set
	Late, // the key already published or is held: the envelope itself certifies it
	Stale, // no such key
}

Ledger :: struct {
	stage:    Stage,
	key:      Key,
	stop:     bool, // recorded for the outstanding key; cleared when the slot goes idle
	shutdown: bool, // absorbing
	started:  u64, // accepted starts
	released: u64, // keys returned to Idle through release
}

// ledger_live is the number of outstanding keys: zero or one by construction.
ledger_live :: proc(l: ^Ledger) -> u64 {
	return 0 if l.stage == .Idle else 1
}

// ledger_balanced is the conservation law: started = released + live.
ledger_balanced :: proc(l: ^Ledger) -> bool {
	return l.started == l.released + ledger_live(l)
}

ledger_start :: proc(l: ^Ledger, k: Key) -> Start_Status {
	if k.kind == .None {
		return .Invalid
	}
	if l.shutdown {
		return .Shutdown
	}
	if l.stage != .Idle {
		return .Busy
	}
	if l.started == max(u64) {
		return .Invalid
	}
	l.stage = .Queued
	l.key = k
	l.stop = false
	l.started += 1
	return .Accepted
}

// The worker takes the queued key exactly once.
ledger_take :: proc(l: ^Ledger) -> (k: Key, ok: bool) {
	if l.stage != .Queued {
		return {}, false
	}
	l.stage = .Working
	return l.key, true
}

// Record a stop. It applies only to the exact key while queued or working.
ledger_stop :: proc(l: ^Ledger, s: term.Stop) -> Stop_Status {
	if !s.active || l.stage == .Idle || l.key.generation != s.generation || l.key.serial != s.serial {
		return .Stale
	}
	if l.stage == .Queued || l.stage == .Working {
		l.stop = true
		return .Recorded
	}
	return .Late
}

// The worker publishes exactly one envelope per working key.
ledger_publish :: proc(l: ^Ledger) -> bool {
	if l.stage != .Working {
		return false
	}
	l.stage = .Published
	return true
}

// The UI takes the published envelope. The key stays outstanding until release.
ledger_poll :: proc(l: ^Ledger) -> (k: Key, stopped: bool, ok: bool) {
	if l.stage != .Published {
		return {}, false, false
	}
	l.stage = .Held
	return l.key, l.stop, true
}

// The UI returns a held envelope. Only the exact key frees the slot.
ledger_release :: proc(l: ^Ledger, k: Key) -> bool {
	if l.stage != .Held || l.key != k {
		return false
	}
	l.stage = .Idle
	l.key = {}
	l.stop = false
	l.released += 1
	return true
}

// Shutdown records the absorbing flag and a stop for any queued or working key.
ledger_shutdown :: proc(l: ^Ledger) {
	l.shutdown = true
	if l.stage == .Queued || l.stage == .Working {
		l.stop = true
	}
}

// ledger_discard_published drops a published but never polled envelope at shutdown.
ledger_discard_published :: proc(l: ^Ledger) -> bool {
	if l.stage != .Published {
		return false
	}
	l.stage = .Idle
	l.key = {}
	l.stop = false
	l.released += 1
	return true
}
