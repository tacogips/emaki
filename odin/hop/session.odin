package hop

// The IO-free typed session reducer.
//
//   Idle --start Word/Line--> Choosing | Idle (zero: Cancel, one: Jump)
//   Idle --start Char-------> Await_Query
//   Await_Query --scalar----> Choosing | Idle (zero: Cancel, one: Jump)
//   Choosing --scalar-------> Choosing | Idle (miss: Cancel, complete code: Jump)
//   any --cancel/stale/invalid input--> Idle
//
// Labels are fixed-width, prefix-free base-k codes of d digits in rank order, so
// every typed prefix selects a contiguous rank interval [lo, hi). Narrowing moves
// two bounds and a consumed depth and allocates nothing.
//
// With Label_Policy.Rust (DEFAULT_KEYS only, see rust_compatibility.md) labels are the
// historical variable-length codes stored back to back with an offset table. Typed
// prefixes are z^used for the last key z, the live ranks are [lo, n) and narrowing is
// again two integers and no allocation.

import "base:runtime"
import "../document"

Phase :: enum u8 {
	Idle,
	Await_Query,
	Choosing,
}

Result_Kind :: enum u8 {
	Pending,
	Jump,
	Cancel,
}

Cancel_Reason :: enum u8 {
	None,
	Empty, // no target
	Miss, // typed key matched no label
	Requested, // Escape, explicit cancel, blur
	Stale, // generation or snapshot changed
	Invalid_Input, // not a Unicode scalar
	Idle, // fed while idle
}

Result :: struct {
	kind:   Result_Kind,
	byte:   uint, // the jump target (Jump only)
	reason: Cancel_Reason, // Cancel only
}

Session :: struct {
	allocator:  runtime.Allocator,
	keys:       [dynamic]rune, // radix digits, copied, at most MAX_KEYS
	targets:    [dynamic]Target, // ranked, nearest first
	runes:      [dynamic]rune, // label digits, rank-major (n*depth, or Rust codes back to back)
	offsets:    [dynamic]uint, // Rust only: n+1 rune offsets into runes
	policy:     Label_Policy,
	lead:       uint, // Rust only: L, the first rank with a full-depth code
	phase:      Phase,
	kind:       Kind,
	generation: u64,
	scan:       Scan, // retained for the Await_Query phase
	depth:      uint, // d: digits per label
	used:       uint, // consumed digits
	prefix:     uint, // numeric value of the consumed digits
	lo:         uint, // active rank interval [lo, hi)
	hi:         uint,
	ready:      bool,
}

// Binds a zero Session to a validated key alphabet. On error the session stays zero.
session_init :: proc(
	s: ^Session,
	keys: string = DEFAULT_KEYS,
	allocator := context.allocator,
	policy: Label_Policy = .Bounded,
) -> Error {
	if s == nil {
		return .Bad_Input
	}
	s^ = {}
	if policy == .Rust && keys != DEFAULT_KEYS {
		return .Bad_Config
	}
	count, verr := keys_validate(keys, allocator)
	if verr != .None {
		return verr
	}
	radix := min(count, MAX_KEYS)
	list, lerr := make([dynamic]rune, 0, radix, allocator)
	if lerr != nil {
		return .Allocation
	}
	for r in keys {
		if len(list) >= radix {
			break
		}
		append(&list, r)
	}
	s.allocator = allocator
	s.keys = list
	s.targets = make([dynamic]Target, 0, 0, allocator)
	s.runes = make([dynamic]rune, 0, 0, allocator)
	s.offsets = make([dynamic]uint, 0, 0, allocator)
	s.policy = policy
	s.ready = true
	return .None
}

// Releases every owned buffer once. Safe on a zero or destroyed session.
session_destroy :: proc(s: ^Session) {
	if s == nil || !s.ready {
		return
	}
	delete(s.keys)
	delete(s.targets)
	delete(s.runes)
	delete(s.offsets)
	s^ = {}
}

// Returns to Idle, keeping capacity. Repeated calls are harmless.
session_cancel :: proc(s: ^Session) {
	if s == nil || !s.ready {
		return
	}
	clear(&s.targets)
	clear(&s.runes)
	clear(&s.offsets)
	s.lead = 0
	s.phase = .Idle
	s.scan = {}
	s.depth = 0
	s.used = 0
	s.prefix = 0
	s.lo = 0
	s.hi = 0
}

session_phase :: proc(s: ^Session) -> Phase {
	if s == nil || !s.ready {
		return .Idle
	}
	return s.phase
}

session_active :: proc(s: ^Session) -> bool {
	return session_phase(s) != .Idle
}

session_kind :: proc(s: ^Session) -> Kind {
	if s == nil {
		return .Word
	}
	return s.kind
}

// Radix (number of label digits available).
session_radix :: proc(s: ^Session) -> int {
	if s == nil || !s.ready {
		return 0
	}
	return len(s.keys)
}

// Label depth, consumed depth and the number of live labels. Labels are exposed
// only in Choosing.
session_depth :: proc(s: ^Session) -> (depth, used: uint) {
	if session_phase(s) != .Choosing {
		return 0, 0
	}
	return s.depth, s.used
}

session_count :: proc(s: ^Session) -> uint {
	if session_phase(s) != .Choosing {
		return 0
	}
	return s.hi - s.lo
}

// The i-th live target (0 <= i < session_count) and its untyped suffix. Both are
// borrowed until the next mutation.
session_target :: proc(s: ^Session, i: uint) -> (t: Target, ok: bool) {
	if i >= session_count(s) {
		return {}, false
	}
	return s.targets[int(s.lo + i)], true
}

session_suffix :: proc(s: ^Session, i: uint) -> []rune {
	if i >= session_count(s) {
		return nil
	}
	rank := s.lo + i
	if s.policy == .Rust {
		return s.runes[int(s.offsets[int(rank)] + s.used):int(s.offsets[int(rank) + 1])]
	}
	base := rank * s.depth
	return s.runes[int(base + s.used):int(base + s.depth)]
}

// The whole code of the i-th live target.
session_code :: proc(s: ^Session, i: uint) -> []rune {
	if i >= session_count(s) {
		return nil
	}
	if s.policy == .Rust {
		rank := int(s.lo + i)
		return s.runes[int(s.offsets[rank]):int(s.offsets[rank + 1])]
	}
	base := (s.lo + i) * s.depth
	return s.runes[int(base):int(base + s.depth)]
}

@(private)
cancel_with :: proc(s: ^Session, reason: Cancel_Reason) -> Result {
	session_cancel(s)
	return Result{kind = .Cancel, reason = reason}
}

// Starts a session, replacing any prior state. Word and Line collect now; Char
// waits for its query. `generation` must change on every document mutation or swap.
// A Char start retains `sc` (including `sc.filter.user`) until the query scalar is
// fed or the session ends, so a standalone caller must keep that pointer alive
// until then. Word and Line drop it after collection.
session_start :: proc(
	s: ^Session,
	doc: ^document.Document,
	kind: Kind,
	sc: Scan,
	generation: u64,
) -> (
	res: Result,
	err: Error,
) {
	if s == nil || !s.ready {
		return {}, .Not_Ready
	}
	session_cancel(s)
	if doc == nil || !doc.ready {
		return {}, .Bad_Input
	}
	s.kind = kind
	s.generation = generation
	s.scan = sc
	if kind == .Char {
		s.phase = .Await_Query
		return Result{kind = .Pending}, .None
	}
	return collect(s, doc, 0)
}

// Feeds one typed scalar.
session_feed :: proc(
	s: ^Session,
	doc: ^document.Document,
	r: rune,
	generation: u64,
) -> (
	res: Result,
	err: Error,
) {
	if s == nil || !s.ready {
		return {}, .Not_Ready
	}
	if s.phase == .Idle {
		return Result{kind = .Cancel, reason = .Idle}, .None
	}
	if generation != s.generation || doc == nil || !doc.ready {
		return cancel_with(s, .Stale), .None
	}
	if !valid_scalar(r) {
		return cancel_with(s, .Invalid_Input), .None
	}
	if s.phase == .Await_Query {
		return collect(s, doc, r)
	}
	return narrow(s, r), .None
}

@(private)
collect :: proc(s: ^Session, doc: ^document.Document, query: rune) -> (res: Result, err: Error) {
	sc := s.scan
	kind := s.kind
	if serr := scan_targets(&s.targets, doc, sc, kind, query); serr != .None {
		session_cancel(s)
		return {}, serr
	}
	n := uint(len(s.targets))
	switch n {
	case 0:
		return cancel_with(s, .Empty), .None
	case 1:
		jump := s.targets[0].byte
		session_cancel(s)
		return Result{kind = .Jump, byte = jump}, .None
	}
	if s.policy == .Rust {
		return collect_rust(s, n)
	}
	depth, total, lerr := label_layout(n, uint(len(s.keys)))
	if lerr != .None {
		session_cancel(s)
		return {}, lerr
	}
	if rerr := resize(&s.runes, int(total)); rerr != nil {
		session_cancel(s)
		return {}, .Allocation
	}
	for rank in 0 ..< n {
		label_encode(s.runes[int(rank * depth):int((rank + 1) * depth)], s.keys[:], rank)
	}
	s.phase = .Choosing
	s.scan = {} // no longer needed: drops the borrowed filter.user pointer
	s.depth = depth
	s.used = 0
	s.prefix = 0
	s.lo = 0
	s.hi = n
	return Result{kind = .Pending}, .None
}

// Builds the historical labels into one reusable rune buffer plus n+1 offsets.
// Nothing is published (phase stays Idle) unless every step succeeds.
@(private)
collect_rust :: proc(s: ^Session, n: uint) -> (res: Result, err: Error) {
	k := uint(len(s.keys))
	depth, lead, total, lerr := rust_layout(n, k)
	if lerr != .None {
		session_cancel(s)
		return {}, lerr
	}
	if resize(&s.runes, int(total)) != nil || resize(&s.offsets, int(n) + 1) != nil {
		session_cancel(s)
		return {}, .Allocation
	}
	b := k - 1
	at := uint(0)
	for rank in 0 ..< n {
		w := rust_code_len(rank, depth, lead, b)
		s.offsets[int(rank)] = at
		rust_encode(s.runes[int(at):int(at + w)], s.keys[:], rank, lead)
		at += w
	}
	s.offsets[int(n)] = at
	if at != total {
		session_cancel(s)
		return {}, .Overflow
	}
	s.phase = .Choosing
	s.scan = {} // drops the borrowed filter.user pointer
	s.depth = depth
	s.lead = lead
	s.used = 0
	s.prefix = 0
	s.lo = 0
	s.hi = n
	return Result{kind = .Pending}, .None
}

// Narrows by one typed key. The live prefix is z^used and live ranks are
// [lo, n). A nonfinal z advances. Any other key jumps to rank used*b + index.
@(private)
narrow_rust :: proc(s: ^Session, r: rune) -> Result {
	j, found := key_index(s, r)
	if !found {
		return cancel_with(s, .Miss)
	}
	n := uint(len(s.targets))
	b := uint(len(s.keys)) - 1
	if j == b && s.used + 1 < s.depth {
		s.used += 1
		s.lo = s.used * b
		return Result{kind = .Pending}
	}
	rank := s.used * b + j
	if rank >= n {
		return cancel_with(s, .Miss)
	}
	jump := s.targets[int(rank)].byte
	session_cancel(s)
	return Result{kind = .Jump, byte = jump}
}

@(private)
key_index :: proc(s: ^Session, r: rune) -> (idx: uint, ok: bool) {
	for k, i in s.keys {
		if k == r {
			return uint(i), true
		}
	}
	return 0, false
}

@(private)
narrow :: proc(s: ^Session, r: rune) -> Result {
	if s.policy == .Rust {
		return narrow_rust(s, r)
	}
	j, found := key_index(s, r)
	if !found {
		return cancel_with(s, .Miss)
	}
	k := uint(len(s.keys))
	n := uint(len(s.targets))
	span := label_pow(k, s.depth - s.used - 1)
	next := s.prefix * k + j
	lo := next * span
	if lo >= n {
		return cancel_with(s, .Miss)
	}
	s.prefix = next
	s.used += 1
	s.lo = lo
	s.hi = min(n, lo + span)
	if s.used == s.depth {
		jump := s.targets[int(lo)].byte
		session_cancel(s)
		return Result{kind = .Jump, byte = jump}
	}
	return Result{kind = .Pending}
}
