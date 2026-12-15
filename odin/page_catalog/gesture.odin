package page_catalog

// Catalog pointer gesture: Browse (press, release activates) and Select
// (captured page, clamped lasso samples, completion on release).
//
// Ownership and lifetime
//   * One serialized, non-reentrant owner at a STABLE address. Never move or
//     copy a bound Gesture; a copy is detected (self != its address) and every
//     entry then fails closed. There is no deallocator: the sample storage is
//     caller owned, fixed capacity and is never grown, freed or reallocated.
//   * gesture_init binds the storage for the life of the binding. The loan ends
//     at the next successful gesture_init or when the owner is retired.
//   * Slices in an Outcome (Lasso_Done.points) and in State (points) alias the
//     caller storage. They are read-only and valid until the next mutating
//     call on the owner (any entry except gesture_state) or retirement. Copy
//     before retaining. Slices passed in (aspects) are borrowed for the call.
//   * Reinitialize only after draining events and borrows: serials restart.
//
// Error atomicity
//   * Entries are all-or-nothing: an invalid setter, init or owner changes no
//     state, borrow or storage byte. A storage-exhausted append writes nothing
//     (capacity is checked before every write, including release), clears the
//     capture and reports Overflow with no partial result. Bytes written by
//     earlier successful appends may remain in the storage but are never
//     published. There is no silent truncation, growth or recycling.
//   * Serials are never reused or wrapped within a binding; exhaustion leaves
//     down disarmed.

import page_core "../page"

Mode :: enum u8 {
	Browse,
	Select,
}

Outcome_Kind :: enum u8 {
	None,
	Activate,
	Lasso_Done,
	Cancelled,
	Overflow,
	Invalid,
}

Reason :: enum u8 {
	None,
	Escape,
	Document_Changed,
	Mode_Changed,
	Stale_Frame,
	Serial_Exhausted,
	Storage_Full,
	Uninitialized,
	Bad_Document,
	Bad_Mode,
	Bad_Layout,
	Document_Mismatch,
	Bad_Aspect_Count,
	Bad_Point,
}

// Outcome is the single result of one call. points is non-nil only for
// Lasso_Done and borrows the owner storage (see the lifetime rules above).
Outcome :: struct {
	kind:   Outcome_Kind,
	page:   u32,
	points: []page_core.Norm_Pt,
	serial: u64,
	reason: Reason,
}

// Capture is the immutable identity and rectangle saved at press time.
Capture :: struct {
	serial: u64,
	page:   u32,
	rect:   Rect,
	frame:  u64,
}

// Gesture fields are opaque by contract: start from Gesture{} and use only the
// procedures below.
Gesture :: struct {
	self:        ^Gesture,
	mode:        Mode,
	doc:         Document,
	storage:     []page_core.Norm_Pt,
	length:      int,
	last_serial: u64,
	active:      bool,
	capture:     Capture,
}

State :: struct {
	mode:        Mode,
	doc:         Document,
	last_serial: u64,
	capacity:    int,
	active:      bool,
	capture:     Capture,
	points:      []page_core.Norm_Pt,
}

@(private)
mode_valid :: proc(m: Mode) -> bool {
	return m == .Browse || m == .Select
}

@(private)
owned :: proc(g: ^Gesture) -> bool {
	return g != nil && g.self == g
}

@(private)
uninitialized :: proc() -> Outcome {
	return Outcome{kind = .Invalid, reason = .Uninitialized}
}

@(private)
invalid :: proc(why: Reason, serial: u64 = 0) -> Outcome {
	return Outcome{kind = .Invalid, reason = why, serial = serial}
}

// retire clears the capture and the logical length (not the bytes) and returns
// the retired serial and whether a capture was active.
@(private)
retire :: proc(g: ^Gesture) -> (serial: u64, was_active: bool) {
	serial = g.capture.serial
	was_active = g.active
	g.active = false
	g.length = 0
	g.capture = {}
	return
}

// gesture_init binds g (zero state or already bound to itself) to a mode,
// document and exclusive fixed storage. It fails with no change for a nil or
// copied owner, an invalid mode or a malformed document. Success resets the
// capture, logical length and serial counter without writing any sample.
gesture_init :: proc(g: ^Gesture, mode: Mode, doc: Document, storage: []page_core.Norm_Pt) -> bool {
	if g == nil || (g.self != nil && g.self != g) {
		return false
	}
	if !mode_valid(mode) || !document_valid(doc) {
		return false
	}
	g^ = Gesture {
		self    = g,
		mode    = mode,
		doc     = doc,
		storage = storage,
	}
	return true
}

// gesture_state returns a snapshot of the owner. points borrows the active
// prefix of the storage; idle has no samples. (State{}, false) for a nil,
// uninitialized or copied owner.
gesture_state :: proc(g: ^Gesture) -> (s: State, ok: bool) {
	if !owned(g) {
		return {}, false
	}
	s = State {
		mode        = g.mode,
		doc         = g.doc,
		last_serial = g.last_serial,
		capacity    = len(g.storage),
		active      = g.active,
		capture     = g.capture,
	}
	if g.active && g.length > 0 {
		s.points = g.storage[:g.length]
	}
	return s, true
}

// set_document installs a new document and disarms any capture, even for an
// equal value. Malformed documents are rejected with no change. The serial
// counter is preserved.
set_document :: proc(g: ^Gesture, doc: Document) -> Outcome {
	if !owned(g) {
		return uninitialized()
	}
	if !document_valid(doc) {
		return invalid(.Bad_Document)
	}
	serial, was := retire(g)
	g.doc = doc
	if was {
		return Outcome{kind = .Cancelled, serial = serial, reason = .Document_Changed}
	}
	return Outcome{}
}

// set_mode installs a new mode and disarms any capture, even for an equal
// value. An unknown mode is rejected with no change.
set_mode :: proc(g: ^Gesture, mode: Mode) -> Outcome {
	if !owned(g) {
		return uninitialized()
	}
	if !mode_valid(mode) {
		return invalid(.Bad_Mode)
	}
	serial, was := retire(g)
	g.mode = mode
	if was {
		return Outcome{kind = .Cancelled, serial = serial, reason = .Mode_Changed}
	}
	return Outcome{}
}

// on_escape clears an active capture once with Cancelled. Also use it for lost
// capture or a hidden view.
on_escape :: proc(g: ^Gesture) -> Outcome {
	if !owned(g) {
		return uninitialized()
	}
	serial, was := retire(g)
	if was {
		return Outcome{kind = .Cancelled, serial = serial, reason = .Escape}
	}
	return Outcome{}
}

// on_down presses with a host aspect array indexed by LOCAL index (length must
// equal the range length). The previous capture is always retired first with
// no separate cancellation event. Order of rejection: layout, document, array
// length, point. An ordinary miss returns None and stays idle.
on_down :: proc(g: ^Gesture, l: Layout, aspects: []f64, p: Point) -> Outcome {
	if !owned(g) {
		return uninitialized()
	}
	retire(g)
	if !layout_valid(l) {
		return invalid(.Bad_Layout)
	}
	if l.doc != g.doc {
		return invalid(.Document_Mismatch)
	}
	if u64(len(aspects)) != document_len(l.doc) {
		return invalid(.Bad_Aspect_Count)
	}
	if !finite_point(p) {
		return invalid(.Bad_Point)
	}
	cand, cok := hit_candidate(l, p)
	if !cok {
		return Outcome{}
	}
	idx, iok := local_page(l.doc, cand)
	if !iok {
		return Outcome{}
	}
	h, hok := page_hit(l, cand, aspects[idx], p)
	if !hok {
		return Outcome{}
	}
	return begin(g, l, h)
}

// on_down_aspect is the O(1) lazy form: supply the aspect of hit_candidate
// (pass 0, ignored, when there is no candidate) under the same layout and point.
on_down_aspect :: proc(g: ^Gesture, l: Layout, p: Point, aspect: f64) -> Outcome {
	if !owned(g) {
		return uninitialized()
	}
	retire(g)
	if !layout_valid(l) {
		return invalid(.Bad_Layout)
	}
	if l.doc != g.doc {
		return invalid(.Document_Mismatch)
	}
	if !finite_point(p) {
		return invalid(.Bad_Point)
	}
	cand, cok := hit_candidate(l, p)
	if !cok {
		return Outcome{}
	}
	h, hok := page_hit(l, cand, aspect, p)
	if !hok {
		return Outcome{}
	}
	return begin(g, l, h)
}

// begin arms a capture for a hit: serial exhaustion, then Select capacity,
// then the serial is issued and the down sample written.
@(private)
begin :: proc(g: ^Gesture, l: Layout, h: Hit) -> Outcome {
	if g.last_serial == max(u64) {
		return Outcome{kind = .Overflow, reason = .Serial_Exhausted}
	}
	if g.mode == .Select && len(g.storage) < 1 {
		return Outcome{kind = .Overflow, reason = .Storage_Full}
	}
	sample: page_core.Norm_Pt
	if g.mode == .Select {
		n, nok := to_norm(h.local)
		if !nok {
			return invalid(.Bad_Point)
		}
		sample = n
	}
	serial := g.last_serial + 1
	g.last_serial = serial
	g.active = true
	g.capture = Capture{serial = serial, page = h.page, rect = h.rect, frame = l.frame}
	if g.mode == .Select {
		g.storage[0] = sample
		g.length = 1
	}
	return Outcome{serial = serial}
}

// sample_of clamps p against the saved rectangle (comparing before subtracting
// so extreme finite points cannot overflow) and normalizes it.
@(private)
sample_of :: proc(r: Rect, p: Point) -> page_core.Norm_Pt {
	pt, _ := to_norm(Point{fraction(p.x, r.left, r.right), fraction(p.y, r.top, r.bottom)})
	return pt
}

@(private)
inside_closed :: proc(r: Rect, p: Point) -> bool {
	return p.x >= r.left && p.x <= r.right && p.y >= r.top && p.y <= r.bottom
}

// on_move appends one clamped sample in Select. An idle owner or a serial that
// is not the active capture's returns None unchanged before p is inspected. A
// matching nonfinite point ends the capture with Invalid, a full buffer with
// Overflow.
on_move :: proc(g: ^Gesture, serial: u64, p: Point) -> Outcome {
	if !owned(g) {
		return uninitialized()
	}
	if !g.active || serial != g.capture.serial {
		return Outcome{}
	}
	if !finite_point(p) {
		retired, _ := retire(g)
		return invalid(.Bad_Point, retired)
	}
	if g.mode != .Select {
		return Outcome{}
	}
	if g.length >= len(g.storage) {
		retired, _ := retire(g)
		return Outcome{kind = .Overflow, serial = retired, reason = .Storage_Full}
	}
	g.storage[g.length] = sample_of(g.capture.rect, p)
	g.length += 1
	return Outcome{}
}

// on_up releases. Browse: a changed frame cancels (Stale_Frame), otherwise it
// activates the captured page iff p lies in the saved closed rectangle (no new
// cell lookup). Select: appends the release sample then yields Lasso_Done with
// all points; a full buffer yields Overflow and publishes nothing.
on_up :: proc(g: ^Gesture, serial: u64, p: Point, current_frame: u64) -> Outcome {
	if !owned(g) {
		return uninitialized()
	}
	if !g.active || serial != g.capture.serial {
		return Outcome{}
	}
	if !finite_point(p) {
		retired, _ := retire(g)
		return invalid(.Bad_Point, retired)
	}
	c := g.capture
	if g.mode == .Browse {
		retire(g)
		if c.frame != current_frame {
			return Outcome{kind = .Cancelled, serial = c.serial, reason = .Stale_Frame}
		}
		if inside_closed(c.rect, p) {
			return Outcome{kind = .Activate, page = c.page, serial = c.serial}
		}
		return Outcome{}
	}
	if g.length >= len(g.storage) {
		retire(g)
		return Outcome{kind = .Overflow, serial = c.serial, reason = .Storage_Full}
	}
	g.storage[g.length] = sample_of(c.rect, p)
	n := g.length + 1
	retire(g)
	return Outcome{kind = .Lasso_Done, page = c.page, points = g.storage[:n], serial = c.serial}
}

// on_key_enter activates the focused absolute page once in Browse, retiring
// any press so a later up cannot activate again. A mismatched (or malformed)
// document, an out-of-range focus or Select mode returns None unchanged.
on_key_enter :: proc(g: ^Gesture, doc: Document, focused_page: u32) -> Outcome {
	if !owned(g) {
		return uninitialized()
	}
	if !document_valid(doc) || doc != g.doc || g.mode != .Browse {
		return Outcome{}
	}
	if _, ok := local_page(doc, focused_page); !ok {
		return Outcome{}
	}
	retire(g)
	return Outcome{kind = .Activate, page = focused_page}
}
