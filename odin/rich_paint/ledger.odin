#+build darwin
package rich_paint

import "base:runtime"

// The ownership ledger: handle identity, frame and panel phases and the pin count of
// every cache page. It touches no Metal, CoreText or View object, so the same
// transitions are driven by the painter and by the Quint replay (replay/main.odin).
//
// Rules, mirrored by paint.qnt:
//   * A frame slot cycles Free -> Open -> (Poisoned) -> Submitted -> Free. Abort is
//     legal only from Open or Poisoned, complete only from Submitted.
//   * Handles carry the slot generation. Retiring a slot raises it; at gen_ceiling the
//     slot becomes Dead instead, so an identity is never reused and never wraps.
//   * A panel pins every page it references from prepare until its frame is retired.
//     pins[p] always equals the number of live panels referencing p.
//   * A page can be evicted only while resident with zero pins.
//   * sub_pins[p] counts the pins held by Submitted frames. The CPU writes texels into a
//     page only while sub_pins[p] == 0 (ledger_writable): Metal may be executing the
//     submitted command buffer. Pages of Open frames stay writable, nothing runs yet.
//   * A rejected operation changes nothing observable (scratch marks aside).

Frame_Phase :: enum u8 {
	Free,
	Open,
	Poisoned,
	Submitted,
	Dead,
}

Panel_Phase :: enum u8 {
	Prepared,
	Encoded,
}

Ledger_Panel :: struct {
	phase:        Panel_Phase,
	first, count: int, // into Ledger_Frame.pages
}

Ledger_Frame :: struct {
	phase:  Frame_Phase,
	gen:    u64,
	panels: [dynamic]Ledger_Panel,
	pages:  [dynamic]u32,
}

Ledger :: struct {
	allocator:      A,
	owner:          u64,
	gen_ceiling:    u64,
	max_panels:     int,
	frames:         []Ledger_Frame,
	pins:           []u32,
	sub_pins:       []u32, // the part of `pins` held by Submitted frames: the GPU may be reading
	resident:       []bool,
	marks:          []u64, // scratch: duplicate detection only
	epochs:         []u64, // content lifetime of each page: raised by reset and by evict
	stamp:          u64,
	resident_count: int,
	resident_cap:   int,
	submitted:      u64,
	retired:        u64,
	aborted:        u64,
	ready:          bool,
}

ledger_init :: proc(l: ^Ledger, a: A, owner: u64, frames, max_panels, pages, resident_cap: int, gen_ceiling: u64) -> Error {
	if l == nil || a.procedure == nil || frames <= 0 || max_panels <= 0 || pages <= 0 || resident_cap < 0 || gen_ceiling < 1 {
		return .Bad_Input
	}
	l^ = {}
	l.allocator = a
	l.owner = owner
	l.gen_ceiling = gen_ceiling
	l.max_panels = max_panels
	l.resident_cap = resident_cap
	err: runtime.Allocator_Error
	if l.frames, err = make([]Ledger_Frame, frames, a); err != nil {
		l^ = {}
		return .Out_Of_Memory
	}
	if l.pins, err = make([]u32, pages, a); err != nil {
		delete(l.frames, a)
		l^ = {}
		return .Out_Of_Memory
	}
	if l.resident, err = make([]bool, pages, a); err != nil {
		delete(l.pins, a)
		delete(l.frames, a)
		l^ = {}
		return .Out_Of_Memory
	}
	if l.sub_pins, err = make([]u32, pages, a); err != nil {
		delete(l.resident, a)
		delete(l.pins, a)
		delete(l.frames, a)
		l^ = {}
		return .Out_Of_Memory
	}
	if l.marks, err = make([]u64, pages, a); err != nil {
		delete(l.sub_pins, a)
		delete(l.resident, a)
		delete(l.pins, a)
		delete(l.frames, a)
		l^ = {}
		return .Out_Of_Memory
	}
	if l.epochs, err = make([]u64, pages, a); err != nil {
		delete(l.marks, a)
		delete(l.sub_pins, a)
		delete(l.resident, a)
		delete(l.pins, a)
		delete(l.frames, a)
		l^ = {}
		return .Out_Of_Memory
	}
	for &f in l.frames {
		f.gen = 1
		f.panels = make([dynamic]Ledger_Panel, 0, 0, a)
		f.pages = make([dynamic]u32, 0, 0, a)
	}
	l.ready = true
	return .None
}

// ledger_idle is true when no frame is open, poisoned or submitted.
ledger_idle :: proc(l: ^Ledger) -> bool {
	for f in l.frames {
		if f.phase == .Open || f.phase == .Poisoned || f.phase == .Submitted {
			return false
		}
	}
	return true
}

// ledger_destroy fails with .Pinned (changing nothing) while any frame is pending.
ledger_destroy :: proc(l: ^Ledger) -> Error {
	if l == nil || !l.ready {
		return .None
	}
	if !ledger_idle(l) {
		return .Pinned
	}
	a := l.allocator
	for &f in l.frames {
		delete(f.panels)
		delete(f.pages)
	}
	delete(l.frames, a)
	delete(l.pins, a)
	delete(l.sub_pins, a)
	delete(l.resident, a)
	delete(l.marks, a)
	delete(l.epochs, a)
	l^ = {}
	return .None
}

ledger_begin :: proc(l: ^Ledger) -> (Frame_Handle, Error) {
	if l == nil || !l.ready {
		return {}, .Not_Ready
	}
	dead := 0
	for &f, i in l.frames {
		if f.phase == .Free {
			f.phase = .Open
			clear(&f.panels)
			clear(&f.pages)
			return Frame_Handle{l.owner, u32(i), f.gen}, .None
		}
		if f.phase == .Dead {
			dead += 1
		}
	}
	if dead == len(l.frames) {
		return {}, .Exhausted
	}
	return {}, .Busy
}

ledger_frame :: proc(l: ^Ledger, h: Frame_Handle) -> (^Ledger_Frame, Error) {
	if l == nil || !l.ready {
		return nil, .Not_Ready
	}
	if h.owner != l.owner {
		return nil, .Foreign
	}
	if int(h.slot) >= len(l.frames) {
		return nil, .Foreign
	}
	f := &l.frames[h.slot]
	if f.gen != h.gen || f.phase == .Free || f.phase == .Dead {
		return nil, .Stale
	}
	return f, .None
}

// ledger_check_open validates a handle that must refer to an open (not poisoned) frame.
ledger_check_open :: proc(l: ^Ledger, h: Frame_Handle) -> (^Ledger_Frame, Error) {
	f, err := ledger_frame(l, h)
	if err != .None {
		return nil, err
	}
	switch f.phase {
	case .Open:
		return f, .None
	case .Poisoned:
		return nil, .Poisoned
	case .Submitted, .Free, .Dead:
		return nil, .Wrong_Phase
	}
	return nil, .Wrong_Phase
}

ledger_load :: proc(l: ^Ledger, page: u32) -> Error {
	if l == nil || !l.ready {
		return .Not_Ready
	}
	if int(page) >= len(l.resident) {
		return .Bad_Input
	}
	if l.resident[page] {
		return .None
	}
	if l.resident_count >= l.resident_cap {
		return .Limit
	}
	l.resident[page] = true
	l.resident_count += 1
	return .None
}

ledger_evict :: proc(l: ^Ledger, page: u32) -> Error {
	if l == nil || !l.ready {
		return .Not_Ready
	}
	if int(page) >= len(l.resident) {
		return .Bad_Input
	}
	if !l.resident[page] {
		return .Stale
	}
	if l.pins[page] != 0 {
		return .Pinned
	}
	l.resident[page] = false
	l.resident_count -= 1
	l.epochs[page] += 1 // the page texture is gone: its old contents never come back
	return .None
}

// ledger_reset ends the content lifetime of a resident page (the atlas empties it for
// reuse) and starts the next one. Refused while any pending panel pins it: a pinned page
// keeps its epoch, so the texels a pending draw reads are never overwritten.
ledger_reset :: proc(l: ^Ledger, page: u32) -> Error {
	if l == nil || !l.ready {
		return .Not_Ready
	}
	if int(page) >= len(l.resident) {
		return .Bad_Input
	}
	if !l.resident[page] {
		return .Stale
	}
	if l.pins[page] != 0 {
		return .Pinned
	}
	l.epochs[page] += 1
	return .None
}

ledger_epoch :: proc(l: ^Ledger, page: u32) -> u64 {
	if l == nil || int(page) >= len(l.epochs) {
		return 0
	}
	return l.epochs[page]
}

// ledger_prepare registers one panel and pins `pages` (distinct, resident) for it.
// Atomic: on any error nothing but scratch marks changed.
ledger_prepare :: proc(l: ^Ledger, h: Frame_Handle, pages: []u32) -> (Panel_Handle, Error) {
	f, err := ledger_check_open(l, h)
	if err != .None {
		return {}, err
	}
	if len(f.panels) >= l.max_panels {
		return {}, .Limit
	}
	if l.stamp == max(u64) {
		return {}, .Overflow
	}
	l.stamp += 1
	for page in pages {
		if int(page) >= len(l.pins) {
			return {}, .Bad_Input
		}
		if !l.resident[page] {
			return {}, .Stale
		}
		if l.marks[page] == l.stamp {
			return {}, .Bad_Input
		}
		l.marks[page] = l.stamp
		if l.pins[page] == max(u32) {
			return {}, .Overflow
		}
	}
	if reserve(&f.panels, len(f.panels) + 1) != nil || reserve(&f.pages, len(f.pages) + len(pages)) != nil {
		return {}, .Out_Of_Memory
	}
	first := len(f.pages)
	for page in pages {
		append(&f.pages, page)
		l.pins[page] += 1
	}
	index := len(f.panels)
	append(&f.panels, Ledger_Panel{phase = .Prepared, first = first, count = len(pages)})
	return Panel_Handle{frame = h, index = u32(index)}, .None
}

ledger_panel :: proc(l: ^Ledger, h: Panel_Handle) -> (^Ledger_Panel, ^Ledger_Frame, Error) {
	f, err := ledger_check_open(l, h.frame)
	if err != .None {
		return nil, nil, err
	}
	if int(h.index) >= len(f.panels) {
		return nil, nil, .Stale
	}
	return &f.panels[h.index], f, .None
}

// ledger_encode_check performs the read-only validation of an encode request.
ledger_encode_check :: proc(l: ^Ledger, h: Panel_Handle) -> Error {
	p, _, err := ledger_panel(l, h)
	if err != .None {
		return err
	}
	if p.phase != .Prepared {
		return .Wrong_Phase
	}
	return .None
}

// ledger_encode_finish records the outcome of real encoding. A failure poisons the
// frame (the encoder state is unknown) and returns .Callback; the panel stays Prepared.
ledger_encode_finish :: proc(l: ^Ledger, h: Panel_Handle, failed: bool) -> Error {
	p, f, err := ledger_panel(l, h)
	if err != .None {
		return err
	}
	if p.phase != .Prepared {
		return .Wrong_Phase
	}
	if failed {
		f.phase = .Poisoned
		return .Callback
	}
	p.phase = .Encoded
	return .None
}

// ledger_encode is the check and finish pair used by the replay.
ledger_encode :: proc(l: ^Ledger, h: Panel_Handle, failed: bool) -> Error {
	if err := ledger_encode_check(l, h); err != .None {
		return err
	}
	return ledger_encode_finish(l, h, failed)
}

@(private)
ledger_retire :: proc(l: ^Ledger, f: ^Ledger_Frame) {
	submitted := f.phase == .Submitted
	for page in f.pages {
		l.pins[page] -= 1
		if submitted {
			l.sub_pins[page] -= 1
		}
	}
	clear(&f.pages)
	clear(&f.panels)
	if f.gen >= l.gen_ceiling {
		f.phase = .Dead
	} else {
		f.gen += 1
		f.phase = .Free
	}
}

ledger_submit :: proc(l: ^Ledger, h: Frame_Handle) -> (Token, Error) {
	f, err := ledger_check_open(l, h)
	if err != .None {
		return {}, err
	}
	f.phase = .Submitted
	for page in f.pages {
		l.sub_pins[page] += 1 // never above pins, which prepare keeps below max(u32)
	}
	l.submitted += 1
	return Token{h.owner, h.slot, h.gen}, .None
}

ledger_abort :: proc(l: ^Ledger, h: Frame_Handle) -> Error {
	f, err := ledger_frame(l, h)
	if err != .None {
		return err
	}
	if f.phase != .Open && f.phase != .Poisoned {
		return .Wrong_Phase
	}
	ledger_retire(l, f)
	l.aborted += 1
	return .None
}

ledger_complete :: proc(l: ^Ledger, t: Token) -> Error {
	f, err := ledger_frame(l, Frame_Handle{t.owner, t.slot, t.gen})
	if err != .None {
		return err
	}
	if f.phase != .Submitted {
		return .Wrong_Phase
	}
	ledger_retire(l, f)
	l.retired += 1
	return .None
}

// ledger_writable is true when no submitted frame references the page: only then may the
// CPU write texels into its texture (Metal may be executing the submitted command buffer).
ledger_writable :: proc(l: ^Ledger, page: u32) -> bool {
	if l == nil || int(page) >= len(l.sub_pins) {
		return false
	}
	return l.sub_pins[page] == 0
}

ledger_pins :: proc(l: ^Ledger, page: u32) -> u32 {
	if l == nil || int(page) >= len(l.pins) {
		return 0
	}
	return l.pins[page]
}

// ledger_safe checks the invariants of paint.qnt on the live state.
ledger_safe :: proc(l: ^Ledger) -> bool {
	counts := make([]u32, len(l.pins), context.temp_allocator)
	sub_counts := make([]u32, len(l.pins), context.temp_allocator)
	for f in l.frames {
		live := f.phase == .Open || f.phase == .Poisoned || f.phase == .Submitted
		if !live && (len(f.pages) != 0 || len(f.panels) != 0) {
			return false
		}
		covered := 0
		for p in f.panels {
			if p.first != covered || p.count < 0 || p.first + p.count > len(f.pages) {
				return false
			}
			covered += p.count
		}
		if covered != len(f.pages) {
			return false
		}
		for page in f.pages {
			if int(page) >= len(counts) {
				return false
			}
			counts[page] += 1
			if f.phase == .Submitted {
				sub_counts[page] += 1
			}
		}
	}
	resident := 0
	for i in 0 ..< len(l.pins) {
		if l.pins[i] != counts[i] || l.sub_pins[i] != sub_counts[i] {
			return false
		}
		if l.pins[i] > 0 && !l.resident[i] {
			return false
		}
		if l.resident[i] {
			resident += 1
		}
	}
	return resident == l.resident_count && resident <= l.resident_cap && l.retired <= l.submitted
}
