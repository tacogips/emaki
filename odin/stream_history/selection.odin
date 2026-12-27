package emaki_stream_history

import "base:runtime"
import "../stream"

// What keeps the view from following. At most one is live.
Hold :: enum u8 {
	None,
	Drag,
	Lasso,
	Hop,
}

State :: struct {
	anchor, head: Pos,
	active:       bool, // movement keys and Command-C belong to the history
	follow:       bool,
	held:         Hold,
}

selected :: proc(s: State) -> (lo, hi: Pos, any: bool) {
	lo, hi = s.anchor, s.head
	if pos_less(hi, lo) {lo, hi = hi, lo}
	return lo, hi, lo != hi
}

following :: proc(s: State) -> bool {
	return s.follow && s.held == .None
}

// Starts a drag at at. extend keeps the anchor of an existing selection.
press :: proc(s: ^State, at: Pos, extend: bool) {
	if !extend || !s.active && s.anchor == s.head {s.anchor = at}
	s.head = at
	s.held = .Drag
	s.active = true
}

drag :: proc(s: ^State, at: Pos) {
	if s.held == .Drag {s.head = at}
}

// A lasso stroke or hop labels; it replaces another hold.
hold_begin :: proc(s: ^State, kind: Hold) {
	s.held = kind
}

hold_end :: proc(s: ^State, at_end: bool) {
	if s.held == .None {return}
	s.held = .None
	s.follow = at_end
}

// The user scrolled. A live hold decides at its end instead.
scrolled :: proc(s: ^State, at_end: bool) {
	if s.held == .None {s.follow = at_end}
}

// Key movement.
place :: proc(s: ^State, at: Pos, extend: bool) {
	s.head = at
	if !extend {s.anchor = at}
	s.active = true
}

// The input owns the keys again. The selection stays.
leave :: proc(s: ^State) {
	s.active = false
}

collapse :: proc(s: ^State) {
	s.anchor = s.head
}

// Where the selected part of an entry that was still streaming ends. An entry
// inside a range is selected to its end, and its end must not move with output
// that arrives later.
Cut :: struct {
	entry, end: int,
}

// The selected end of entry, whose content now has length bytes.
cut_end :: proc(cuts: []Cut, entry, length: int) -> int {
	for c in cuts {
		if c.entry == entry {return min(c.end, length)}
	}
	return length
}

// Call after the endpoints changed. Entries that stay inside [lo, hi) keep their
// cut, unless an endpoint now lies beyond it; a streaming entry that entered is
// cut at its present length. A refusal changes nothing.
freeze :: proc(cuts: ^[dynamic]Cut, h: ^stream.Stream, lo, hi: Pos) -> Error {
	if cuts == nil || h == nil {return .Invalid}
	added := 0
	for i in lo.entry ..< hi.entry {
		v := stream.stream_entry_at(h, uint(i)) or_else {}
		if v.streaming && !has_cut(cuts[:], i) {added += 1}
	}
	if added > 0 && reserve(cuts, len(cuts) + added) != nil {return .Out_Of_Memory}
	// Nothing below can fail.
	kept := 0
	for c in cuts {
		if c.entry < lo.entry || c.entry >= hi.entry {continue}
		keep := c
		if c.entry == lo.entry && lo.byte > c.end {
			v := stream.stream_entry_at(h, uint(c.entry)) or_else {}
			keep.end = len(v.content)
		}
		cuts[kept] = keep
		kept += 1
	}
	resize(cuts, kept)
	for i in lo.entry ..< hi.entry {
		v := stream.stream_entry_at(h, uint(i)) or_else {}
		if v.streaming && !has_cut(cuts[:], i) {append(cuts, Cut{i, len(v.content)})}
	}
	return .None
}

@(private)
has_cut :: proc(cuts: []Cut, entry: int) -> bool {
	for c in cuts {
		if c.entry == entry {return true}
	}
	return false
}

@(private)
content_of :: proc(h: ^stream.Stream, entry: int) -> (content: string, ok: bool) {
	if entry < 0 {return "", false}
	v := stream.stream_entry_at(h, uint(entry)) or_return
	return v.content, true
}

// The exact source bytes of [lo, hi), entries joined by one LF and ended at
// their cuts. The caller owns text. any is false for an empty range.
copy_range :: proc(h: ^stream.Stream, lo, hi: Pos, cuts: []Cut, allocator: runtime.Allocator) -> (text: string, any: bool, err: Error) {
	if h == nil || pos_less(hi, lo) {return "", false, .Invalid}
	first, first_ok := content_of(h, lo.entry)
	last, last_ok := content_of(h, hi.entry)
	if !first_ok || !last_ok || lo.byte < 0 || lo.byte > len(first) || hi.byte < 0 || hi.byte > len(last) {
		return "", false, .Invalid
	}
	size := 0
	for i in lo.entry ..= hi.entry {
		content := content_of(h, i) or_else ""
		from := lo.byte if i == lo.entry else 0
		to := hi.byte if i == hi.entry else cut_end(cuts, i, len(content))
		n := max(0, to - from)
		if i < hi.entry {
			if n == max(int) {return "", false, .Out_Of_Memory}
			n += 1
		}
		if n > max(int) - size {return "", false, .Out_Of_Memory}
		size += n
	}
	if size == 0 {return "", false, .None}
	buf, merr := make([]u8, size, allocator)
	if merr != nil {return "", false, .Out_Of_Memory}
	at := 0
	for i in lo.entry ..= hi.entry {
		content := content_of(h, i) or_else ""
		from := lo.byte if i == lo.entry else 0
		to := hi.byte if i == hi.entry else cut_end(cuts, i, len(content))
		at += copy(buf[at:], content[from:max(from, to)])
		if i < hi.entry {
			buf[at] = '\n'
			at += 1
		}
	}
	// lifetime: the caller frees the returned string with allocator.
	return string(buf), true, .None
}
