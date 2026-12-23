// Package editable_lasso certifies lasso surfaces for live, user-editable
// views. It owns attachment identity, published projection storage and the
// single settlement owner around lasso.Controller. It imports only the
// headless lasso package and core libraries. Projection (Code shaped stops,
// Rich clipped targets) stays with each painter in workspace_host.
//
// Ownership. Published targets and block text are copied into storage owned
// by the Attachment allocator. Every borrow returned by a query is valid only
// until the next publish, revoke, detach or edit. The owner is serialized and
// non-reentrant: the host calls it from one thread and never from a sink.
package editable_lasso

import "base:runtime"
import "core:sync"
import "../lasso"

Allocator :: runtime.Allocator

MAX_POINTS :: 65_536
MAX_TARGETS :: 65_536
MAX_STORAGE :: 16 * 1024 * 1024

Error :: enum u8 {
	None,
	Detached, // no live attachment
	Busy, // reentrant call from inside a sink
	Too_Large, // a published bound was exceeded
	Overflow, // a checked counter would wrap
	Out_Of_Memory,
	Invalid_Data,
	Lasso, // hard error from the lasso core, see last_lasso
}

// Inputs is the exact set of live layout inputs a publication was built for.
// Values are compared field by field, never by a hash.
Inputs :: struct {
	source:     u64, // editor revision (zero is meaningful)
	layout:     u64, // layout generation
	pass:       u64, // draw pass serial
	scroll:     f64,
	heights:    u64, // heightmap revision
	font:       u64, // font, shaper and style identity
	gutter:     f64,
	wrap:       bool,
	bounds:     [4]f64,
	clip:       [4]f64,
	extent:     [2]f64, // logical extents
	pixels:     [2]u32, // pixel extents
	scale:      f64,
}

// Stamp identifies one publication of one attachment lifetime.
Stamp :: struct {
	lifetime: u64,
	epoch:    u64,
	surface:  u64,
}

Sink :: struct {
	user:    rawptr,
	deliver: proc(user: rawptr, ev: ^lasso.Event), // borrows ev during the call
}

Attachment :: struct {
	allocator:   Allocator,
	sink:        Sink,
	lifetime:    u64, // nonreused, zero while detached
	epoch:       u64, // advances on every revocation
	surface:     u64, // checked monotone publication revision
	published:   bool,
	inputs:      Inputs,
	targets:     []lasso.Target,
	blocks:      []lasso.Block,
	storage:     []u8,
	controller:  lasso.Controller,
	in_call:     bool,
	// settlement
	armed:       u64, // sequence of the one pending next-frame request, 0 = none
	seq:         u64, // last issued request sequence
	wakes:       u64, // cumulative arm count
	deliveries:  u64, // cumulative terminal events
	stamp_tried: Stamp, // publication already tried for the pending token
	tried_valid: bool,
	last_lasso:  lasso.Error,
	// instrumentation read by tests through public counters only
	publishes:   u64,
}

@(private)
lifetimes: u64

attach :: proc(a: ^Attachment, allocator: Allocator, sink: Sink) -> Error {
	if a.lifetime != 0 {
		return .Busy // preserve the old ownership on a failed replacement
	}
	id: u64
	for {
		cur := sync.atomic_load(&lifetimes)
		if cur == max(u64) {
			return .Overflow
		}
		if _, ok := sync.atomic_compare_exchange_strong(&lifetimes, cur, cur + 1); ok {
			id = cur + 1
			break
		}
	}
	a^ = Attachment {
		allocator = allocator,
		sink      = sink,
		lifetime  = id,
	}
	lasso.controller_init(&a.controller, allocator)
	return .None
}

attached :: proc(a: ^Attachment) -> bool {
	return a.lifetime != 0
}

// detach cancels active work once, frees storage and retires the lifetime.
detach :: proc(a: ^Attachment) {
	if a.lifetime == 0 {
		return
	}
	cancel_active(a, .Stale_Layout)
	free_publication(a)
	lasso.controller_destroy(&a.controller)
	a.lifetime = 0
	a.armed = 0
	a.sink = {}
}

@(private)
free_publication :: proc(a: ^Attachment) {
	if a.targets != nil {
		delete(a.targets, a.allocator)
	}
	if a.blocks != nil {
		delete(a.blocks, a.allocator)
	}
	if a.storage != nil {
		delete(a.storage, a.allocator)
	}
	a.targets, a.blocks, a.storage = nil, nil, nil
	a.published = false
}

// revoke retires the publication. Source replacement, layout invalidation,
// metrics change and suspension call this. A stamp from before can never
// return because the epoch only advances.
revoke :: proc(a: ^Attachment) -> Error {
	if a.lifetime == 0 {
		return .Detached
	}
	if a.epoch == max(u64) {
		return .Overflow
	}
	a.epoch += 1
	free_publication(a)
	a.tried_valid = false
	return .None
}

// stamp is the identity of the current publication, if any.
stamp :: proc(a: ^Attachment) -> (s: Stamp, ok: bool) {
	if a.lifetime == 0 || !a.published {
		return {}, false
	}
	return Stamp{a.lifetime, a.epoch, a.surface}, true
}

@(private)
live :: proc(a: ^Attachment, now: Inputs) -> bool {
	return a.lifetime != 0 && a.published && a.inputs == now
}

// frame returns the borrowed frame only while the live inputs equal the
// published inputs. An edit without resize changes `source` and makes it
// absent before any redraw.
frame :: proc(a: ^Attachment, now: Inputs) -> (f: lasso.Frame, s: Stamp, ok: bool) {
	if !live(a, now) {
		return {}, {}, false
	}
	return lasso.Frame{revision = a.surface, targets = a.targets}, Stamp{a.lifetime, a.epoch, a.surface}, true
}

// block_text rechecks the same owner for the stamp it was issued with.
block_text :: proc(a: ^Attachment, now: Inputs, s: Stamp, id: u64) -> (text: string, ok: bool) {
	if !live(a, now) || s != (Stamp{a.lifetime, a.epoch, a.surface}) {
		return "", false
	}
	for b in a.blocks {
		if b.id == id {
			return b.text, true
		}
	}
	return "", false
}

@(private)
surface :: proc(a: ^Attachment, now: Inputs) -> lasso.Surface {
	if !live(a, now) {
		return {}
	}
	return lasso.Surface {
		frame = lasso.Frame{revision = a.surface, targets = a.targets},
		snapshot = lasso.Snapshot{revision = a.surface, blocks = a.blocks},
	}
}

// publish stages the complete projection and swaps it in only on success.
// Targets and blocks are copied. An identical republication of the same
// inputs reuses the published storage and does not advance the revision.
// A call is rejected when `now` differs from the inputs the projection was
// built for. The caller passes the same live inputs it measured the targets
// against.
publish :: proc(a: ^Attachment, inputs: Inputs, now: Inputs, targets: []lasso.Target, blocks: []lasso.Block) -> Error {
	if a.lifetime == 0 {
		return .Detached
	}
	if a.in_call {
		return .Busy
	}
	if inputs != now {
		return .Invalid_Data // late draw: layout moved during preparation
	}
	if len(targets) > MAX_TARGETS || len(blocks) > MAX_TARGETS {
		return .Too_Large
	}
	if a.published && a.inputs == inputs && same_projection(a, targets, blocks) {
		return .None
	}
	total: uint
	for b in blocks {
		n, ok := add(total, uint(len(b.text)))
		if !ok {
			return .Overflow
		}
		total = n
	}
	if total > MAX_STORAGE {
		return .Too_Large
	}
	if uint(len(targets)) * size_of(lasso.Target) + uint(len(blocks)) * size_of(lasso.Block) + total > MAX_STORAGE {
		return .Too_Large
	}
	if a.surface == max(u64) {
		return .Overflow
	}
	nt, et := make([]lasso.Target, len(targets), a.allocator)
	if et != nil {
		return .Out_Of_Memory
	}
	nb, eb := make([]lasso.Block, len(blocks), a.allocator)
	if eb != nil {
		delete(nt, a.allocator)
		return .Out_Of_Memory
	}
	ns, es := make([]u8, int(total), a.allocator)
	if es != nil {
		delete(nt, a.allocator)
		delete(nb, a.allocator)
		return .Out_Of_Memory
	}
	copy(nt, targets)
	at := 0
	for b, i in blocks {
		copy(ns[at:], b.text)
		nb[i] = lasso.Block{b.id, string(ns[at:at + len(b.text)])}
		at += len(b.text)
	}
	free_publication(a)
	a.targets, a.blocks, a.storage = nt, nb, ns
	a.inputs = inputs
	a.surface += 1
	a.published = true
	a.publishes += 1
	a.tried_valid = false
	return .None
}

@(private)
same_projection :: proc(a: ^Attachment, targets: []lasso.Target, blocks: []lasso.Block) -> bool {
	if len(targets) != len(a.targets) || len(blocks) != len(a.blocks) {
		return false
	}
	for t, i in targets {
		if t != a.targets[i] {
			return false
		}
	}
	for b, i in blocks {
		if b.id != a.blocks[i].id || b.text != a.blocks[i].text {
			return false
		}
	}
	return true
}

@(private)
add :: proc(a, b: uint) -> (uint, bool) {
	if a > max(uint) - b {
		return 0, false
	}
	return a + b, true
}

// --- settlement ---------------------------------------------------------

phase :: proc(a: ^Attachment) -> lasso.Phase {
	return lasso.controller_phase(&a.controller)
}

token :: proc(a: ^Attachment) -> u64 {
	return lasso.controller_token(&a.controller)
}

ticks :: proc(a: ^Attachment) -> u8 {
	return lasso.controller_ticks(&a.controller)
}

// Request names one armed next-frame request. A request from a retired
// lifetime or an already consumed sequence is ignored.
Request :: struct {
	lifetime, seq: u64,
}

// wake_pending returns the single pending next-frame request. The host
// schedules exactly one frame per armed request.
wake_pending :: proc(a: ^Attachment) -> (r: Request, ok: bool) {
	if a.lifetime == 0 || a.armed == 0 {
		return {}, false
	}
	return Request{a.lifetime, a.armed}, true
}

@(private)
enter :: proc(a: ^Attachment) -> Error {
	if a.lifetime == 0 {
		return .Detached
	}
	if a.in_call {
		return .Busy
	}
	a.in_call = true
	return .None
}

@(private)
deliver :: proc(a: ^Attachment, ev: ^lasso.Event) {
	if ev.kind == .None {
		return
	}
	a.armed = 0
	a.deliveries += 1
	if a.sink.deliver != nil {
		a.sink.deliver(a.sink.user, ev)
	}
	lasso.selection_destroy(&ev.selection)
}

@(private)
cancel_active :: proc(a: ^Attachment, reason: lasso.Cancel_Reason) {
	if a.controller.phase == .Idle {
		return
	}
	ev := lasso.controller_escape(&a.controller)
	ev.reason = reason
	was := a.in_call
	a.in_call = true
	deliver(a, &ev)
	a.in_call = was
}

@(private)
fail :: proc(a: ^Attachment, e: lasso.Error) -> Error {
	a.last_lasso = e
	if e == .Out_Of_Memory {
		return .Out_Of_Memory
	}
	if e == .Overflow {
		return .Overflow
	}
	return .Lasso
}

// down starts a stroke. A duplicate down during capture is rejected so the
// core's silent replacement of Drawing never loses a terminal event.
down :: proc(a: ^Attachment, now: Inputs, p: lasso.Point) -> Error {
	enter(a) or_return
	defer a.in_call = false
	if a.controller.phase == .Drawing {
		return .Busy
	}
	start: Maybe(u64)
	if a.published && a.inputs == now {
		start = a.surface
	}
	ev, err := lasso.controller_start(&a.controller, p, start)
	if err != .None {
		return fail(a, err)
	}
	if ev.kind != .None {
		old := ev
		deliver(a, &old)
	}
	return .None
}

move :: proc(a: ^Attachment, p: lasso.Point) -> Error {
	enter(a) or_return
	defer a.in_call = false
	if a.controller.phase == .Drawing && len(lasso.controller_points(&a.controller)) >= MAX_POINTS {
		return .Too_Large // reject without truncating or mutating the stroke
	}
	if err := lasso.controller_move(&a.controller, p); err != .None {
		return fail(a, err)
	}
	return .None
}

// up releases the stroke. It tries immediately against the live publication.
// When unavailable it stays Pending and arms one next-frame request.
up :: proc(a: ^Attachment, now: Inputs, p: lasso.Point) -> Error {
	enter(a) or_return
	defer a.in_call = false
	if a.controller.phase == .Drawing && len(lasso.controller_points(&a.controller)) >= MAX_POINTS {
		return .Too_Large // the host escapes the stroke, nothing is truncated
	}
	ev, err := lasso.controller_release(&a.controller, p, surface(a, now))
	if err != .None {
		return fail(a, err)
	}
	if ev.kind != .None {
		deliver(a, &ev)
		return .None
	}
	if a.controller.phase == .Pending {
		a.stamp_tried, a.tried_valid = stamp(a)
		arm(a)
	}
	return .None
}

@(private)
arm :: proc(a: ^Attachment) {
	if a.armed != 0 || a.seq == max(u64) {
		return
	}
	a.seq += 1
	a.armed = a.seq
	a.wakes += 1
}

// publication_changed is called by the host after publish. A pending stroke
// retries at most once per stamp, without spending a tick.
publication_changed :: proc(a: ^Attachment, now: Inputs) -> Error {
	enter(a) or_return
	defer a.in_call = false
	if a.controller.phase != .Pending {
		return .None
	}
	s, ok := stamp(a)
	if !ok || (a.tried_valid && a.stamp_tried == s) {
		return .None
	}
	a.stamp_tried, a.tried_valid = s, true
	ev, err := lasso.controller_publish(&a.controller, a.controller.token, surface(a, now))
	if err != .None {
		return fail(a, err)
	}
	deliver(a, &ev)
	return .None
}

// prepared_frame consumes the armed request `seq` once after a successfully
// prepared frame. A retired or reused sequence is ignored before any read.
// It tries fresh publication first, spends one tick on a miss and cancels
// Stale_Layout on the second.
prepared_frame :: proc(a: ^Attachment, now: Inputs, req: Request) -> Error {
	seq := req.seq
	if a.lifetime == 0 || req.lifetime != a.lifetime {
		return .None
	}
	if seq == 0 || seq != a.armed || a.in_call {
		return .None
	}
	a.in_call = true
	defer a.in_call = false
	if a.controller.phase != .Pending {
		a.armed = 0
		return .None
	}
	a.armed = 0 // consume
	ev, err := lasso.controller_tick(&a.controller, a.controller.token, surface(a, now))
	if err != .None {
		a.armed = seq // failed preparation spends no tick
		return fail(a, err)
	}
	if ev.kind == .None && a.controller.phase == .Pending {
		arm(a)
	}
	deliver(a, &ev)
	return .None
}

// escape cancels an active stroke once.
escape :: proc(a: ^Attachment) -> Error {
	enter(a) or_return
	defer a.in_call = false
	ev := lasso.controller_escape(&a.controller)
	deliver(a, &ev)
	return .None
}

// blur cancels any stroke when focus or capture is lost.
blur :: proc(a: ^Attachment) -> Error {
	enter(a) or_return
	defer a.in_call = false
	cancel_active(a, .Escape)
	return .None
}

// guard is the scalar form of the publication check proved in
// proofs/Verified.lean. All identities are exact u64 values.
guard :: proc "contextless" (fp, tp, fl, tl, f_life, f_epoch, f_surf, t_life, t_epoch, t_surf: u64) -> u64 {
	if fp != 0 && tp != 0 && fl != 0 && tl != 0 && f_life == t_life && f_epoch == t_epoch && f_surf == t_surf {
		return 1
	}
	return 0
}
