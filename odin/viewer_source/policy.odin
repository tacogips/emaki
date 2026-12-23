package viewer_source

// Value-only decisions for replacing the source of a running read-only viewer.
// Nothing here owns storage or imports a Host, Gekko, Darwin or a test package.
// The native adapter holds a State value, samples scalar facts and applies the
// returned effect. The replay under tests/viewer_source calls these procedures.
//
// A producer version is independent of any Host epoch, DV generation or draw
// sequence. Zero is a valid first version. Equal is a duplicate, lower is stale
// and only a strict increase may commit. A refusal never consumes a version.

import "core:math"

// ---- logical scroll anchor ----------------------------------------------------

// One retained correction in DV units: either the bottom or a logical line
// with a nonnegative point offset below that line's start. A line that belongs
// to an entry also keeps the entry's identity and its line within that entry.
Anchor :: struct {
	bottom:    bool,
	line:      uint,
	offset:    f32,
	has_entry: bool,
	id:        u64,
	rel:       uint,
}

// The placement rule of the model that owns the lines. It is passed in so the
// policy stays free of model and renderer imports.
Line_Rule :: proc(found: bool, first, count, rel, abs_line, doc_lines: uint) -> (line: uint, ok: bool)

// Measured logical line starts without allocation. start returns false when the
// ordinal is unavailable. entry_at and extent are nil for lines without entries.
Lines :: struct {
	user:     rawptr,
	count:    uint,
	start:    proc(user: rawptr, ordinal: uint) -> (f32, bool),
	entry_at: proc(user: rawptr, ordinal: uint) -> (id: u64, rel: uint, ok: bool),
	extent:   proc(user: rawptr, id: u64) -> (first, count: uint, ok: bool),
}

Geometry :: struct {
	lines:    Lines,
	viewport: f32, // positive visible height
	total:    f32, // final measured extent including trailing media
}

Geometry_Error :: enum u8 {
	None,
	Bad_Viewport,
	Bad_Total,
	Bad_Top,
	Bad_Lines,
	Unordered,
	Overflow,
}

@(private)
finite :: proc(x: f32) -> bool {
	return !math.is_nan(x) && !math.is_inf(x)
}

@(private)
validate :: proc(g: Geometry) -> Geometry_Error {
	if !finite(g.viewport) || g.viewport <= 0 {return .Bad_Viewport}
	if !finite(g.total) || g.total < 0 {return .Bad_Total}
	if g.lines.count > 0 && g.lines.start == nil {return .Bad_Lines}
	return .None
}

max_scroll :: proc(g: Geometry) -> f32 {
	return max(g.total - g.viewport, 0)
}

// Slice-backed lines for producers and replay. The slice pointer must outlive use.
slice_lines :: proc(starts: ^[]f32) -> Lines {
	return Lines{user = starts, count = uint(len(starts^)), start = proc(user: rawptr, i: uint) -> (f32, bool) {
		s := (^[]f32)(user)^
		if i >= uint(len(s)) {return 0, false}
		return s[i], true
	}}
}

// capture records the logical position of top before a clamping change. Bottom holds
// when top + viewport >= total - 0.5. Otherwise take the greatest line start at or
// below top. Equal starts select the last of them.
capture :: proc(g: Geometry, top: f32) -> (a: Anchor, err: Geometry_Error) {
	if err = validate(g); err != .None {return}
	if !finite(top) || top < 0 {return {}, .Bad_Top}
	prev := f32(0)
	line := uint(0)
	start0 := f32(0)
	for i in 0 ..< g.lines.count {
		s, ok := g.lines.start(g.lines.user, i)
		if !ok || !finite(s) || s < 0 {return {}, .Bad_Lines}
		if i > 0 && s < prev {return {}, .Unordered}
		if i == 0 {start0 = s}
		if s <= top {line, start0 = i, s}
		prev = s
	}
	if g.lines.count > 0 && prev > g.total {return {}, .Unordered}
	if f64(top) + f64(g.viewport) >= f64(g.total) - 0.5 {
		return Anchor{bottom = true}, .None
	}
	if g.lines.count == 0 {return Anchor{offset = top}, .None}
	a = Anchor{line = line, offset = max(top - start0, 0)}
	if g.lines.entry_at != nil {
		if id, rel, found := g.lines.entry_at(g.lines.user, line); found {
			a.has_entry, a.id, a.rel = true, id, rel
		}
	}
	return a, .None
}

Target_Kind :: enum u8 {
	Bottom,
	No_Lines,
	Line,
	Clamped_Line, // the saved line no longer exists
}

// resolve maps the original anchor onto new geometry. The result is a document
// scroll in [0, max_scroll]. The offset is not clamped to the new line height.
// With a rule, a saved entry is followed by identity. The anchor is a value, so
// an absent or shortened entry never changes the retained correction.
resolve :: proc(g: Geometry, a: Anchor, rule: Line_Rule = nil) -> (target: f32, index: uint, kind: Target_Kind, err: Geometry_Error) {
	if err = validate(g); err != .None {return}
	hi := max_scroll(g)
	if a.bottom {return hi, 0, .Bottom, .None}
	if !finite(a.offset) || a.offset < 0 {return 0, 0, .Bottom, .Bad_Top}
	if g.lines.count == 0 {return 0, 0, .No_Lines, .None}
	index, kind = a.line, .Line
	if a.has_entry && rule != nil && g.lines.extent != nil {
		first, count, found := g.lines.extent(g.lines.user, a.id)
		if line, ok := rule(found, first, count, a.rel, a.line, g.lines.count); ok {index = line}
	}
	if index >= g.lines.count {index, kind = g.lines.count - 1, .Clamped_Line}
	s, ok := g.lines.start(g.lines.user, index)
	if !ok || !finite(s) || s < 0 {return 0, 0, kind, .Bad_Lines}
	sum := f64(s) + f64(a.offset)
	if sum > f64(max(f32)) {return 0, 0, kind, .Overflow}
	target = clamp(f32(sum), 0, hi)
	return
}

// ---- version and correction state machine --------------------------------------

Phase :: enum u8 {
	Init, // control bound before the native run attaches
	Live,
	Stopping, // stop or failure
	Quiesced,
	Closed,
}

State :: struct {
	phase:       Phase,
	failed:      bool,
	in_call:     bool, // a replacement transaction is on the stack
	work:        u32, // input, draw, provider, sink or teardown work on the stack
	has_version: bool,
	version:     u64,
	pending:     bool,
	anchor:      Anchor, // the original correction
	serial:      u64, // identifies the latest delivery that carries the correction
	commits:     u32,
	refusals:    u32,
	redraws:     u32,
}

terminal :: proc(s: State) -> bool {
	return s.phase == .Stopping || s.phase == .Quiesced || s.phase == .Closed || s.failed
}

Denial :: enum u8 {
	None,
	Not_Live,
	Nested,
	Blocked,
	Duplicate,
	Stale,
	No_Metrics,
	No_Transaction,
	Exhausted, // the correction serial cannot advance
}

Event :: enum u8 {
	Attach,
	Begin,
	Commit,
	Abort,
	Work_Begin,
	Work_End,
	Resize,
	Scroll,
	Publish,
	Stop,
	Fail,
	Quiesce,
	Close,
}

Input :: struct {
	version:    u64,
	metrics_ok: bool, // positive metrics and a measured origin
	busy:       bool, // draw or dispatch work observed outside this policy
	anchor:     Anchor, // captured for Commit
	serial:     u64, // correction serial presented by Publish
	current:    bool, // Publish: the frame is stable and current
}

Effect :: enum u8 {
	None,
	Proceed, // Begin admitted: stage the candidate
	Request_Display, // Commit made one display request
	Refused,
}

// start returns the state of a run whose initial update carries version.
start :: proc(version: u64) -> State {
	return State{has_version = true, version = version}
}

// admit decides Begin without changing state.
admit :: proc(s: State, in_: Input) -> Denial {
	if s.phase != .Live || terminal(s) {return .Not_Live}
	if s.in_call {return .Nested}
	if s.work > 0 || in_.busy {return .Blocked}
	if s.has_version {
		if in_.version == s.version {return .Duplicate}
		if in_.version < s.version {return .Stale}
	}
	if !in_.metrics_ok {return .No_Metrics}
	return .None
}

step :: proc(s: State, e: Event, in_: Input = {}) -> (n: State, fx: Effect, d: Denial) {
	n = s
	switch e {
	case .Attach:
		if s.phase == .Init {n.phase = .Live}
	case .Begin:
		d = admit(s, in_)
		if d != .None {
			n.refusals = sat_inc(n.refusals)
			return n, .Refused, d
		}
		n.in_call = true
		fx = .Proceed
	case .Commit:
		if !s.in_call {return n, .Refused, .No_Transaction}
		n.in_call = false
		if s.phase != .Live || terminal(s) {return n, .Refused, .Not_Live}
		if s.has_version {
			if in_.version == s.version {return n, .Refused, .Duplicate}
			if in_.version < s.version {return n, .Refused, .Stale}
		}
		if s.serial == max(u64) {return n, .Refused, .Exhausted}
		n.has_version, n.version = true, in_.version
		n.serial += 1
		if !s.pending {
			n.pending, n.anchor = true, in_.anchor
		}
		n.commits = sat_inc(n.commits)
		n.redraws = sat_inc(n.redraws)
		fx = .Request_Display
	case .Abort:
		n.in_call = false
	case .Work_Begin:
		n.work = sat_inc(n.work)
	case .Work_End:
		if n.work > 0 {n.work -= 1}
	case .Resize:
	// A pending correction is retained through resize, collapse and remeasure.
	case .Scroll:
		n.pending = false
	case .Publish:
		// Only the latest correction presented by a stable current draw clears.
		if in_.current && s.pending && in_.serial == s.serial {n.pending = false}
	case .Stop:
		if n.phase == .Live || n.phase == .Init {n.phase = .Stopping}
	case .Fail:
		n.failed = true
		if n.phase == .Live || n.phase == .Init {n.phase = .Stopping}
	case .Quiesce:
		// Replacement is revoked first, before any timer, cancellation or sink call.
		if n.phase != .Closed {n.phase = .Quiesced}
	case .Close:
		n.phase = .Closed
		n.pending = false
	}
	return
}

@(private)
sat_inc :: proc(x: u32) -> u32 {
	return x + 1 if x < max(u32) else x
}
