#+test
package emaki_terminal

// Shared support for the independent differential, boundary, allocation and
// integration tests. Everything here is written against the public contract in
// design.md and does not reuse the production boundary, guard or decoder code, so
// a defect shared by the implementation and its helper cannot hide itself.

import "core:mem"
import "core:strings"
import "core:testing"
import "core:unicode/utf8"
import "../vim"

// ---------------------------------------------------------------------------
// Deterministic pseudo random numbers (PCG-style LCG; wraps on purpose).

Rng :: struct {
	state: u64,
}

rng_next :: proc(r: ^Rng) -> u64 {
	r.state = r.state * 6364136223846793005 + 1442695040888963407
	return r.state >> 33
}

rng_below :: proc(r: ^Rng, n: u64) -> u64 {
	return rng_next(r) % n
}

// ---------------------------------------------------------------------------
// Independent UTF-8 boundary reference

is_cont :: proc(b: u8) -> bool {
	return (b & 0xC0) == 0x80
}

// Largest scalar boundary <= off, with off first clamped to the text length.
ref_floor :: proc(text: string, off: uint) -> uint {
	pos := min(off, uint(len(text)))
	for pos > 0 && pos < uint(len(text)) && is_cont(text[pos]) {
		pos -= 1
	}
	return pos
}

// Shell input forbids CR, LF and NUL anywhere and must be valid UTF-8.
ref_valid_input :: proc(ins: string) -> bool {
	if !utf8.valid_string(ins) {
		return false
	}
	for i in 0 ..< len(ins) {
		if ins[i] == 0 || ins[i] == '\r' || ins[i] == '\n' {
			return false
		}
	}
	return true
}

// A string of n copies of byte b, owned by `a`.
fill_bytes :: proc(n: int, b: u8, a: mem.Allocator) -> string {
	buf := make([]u8, n, a)
	for i in 0 ..< n {
		buf[i] = b
	}
	return string(buf)
}

// ---------------------------------------------------------------------------
// Session invariants (design.md "Reviewed invariants")

check_invariants :: proc(t: ^testing.T, s: ^Session, loc := #caller_location) {
	text := session_text(s)
	n := uint(len(text))
	p := session_prompt_start(s)
	testing.expect(t, utf8.valid_string(text), "document is valid UTF-8", loc = loc)
	testing.expect(t, p <= n, "P is inside the document", loc = loc)
	testing.expect(t, ref_floor(text, p) == p, "P is a scalar boundary", loc = loc)
	sel := session_selection(s)
	testing.expect(t, sel.anchor <= n && sel.head <= n, "selection is inside the document", loc = loc)
	testing.expect(
		t,
		ref_floor(text, sel.anchor) == sel.anchor && ref_floor(text, sel.head) == sel.head,
		"selection endpoints are scalar boundaries",
		loc = loc,
	)

	last := uint(0)
	for sp in session_spans(s) {
		ok := sp.from < sp.to && sp.from >= last && sp.to <= p
		ok = ok && ref_floor(text, sp.from) == sp.from && ref_floor(text, sp.to) == sp.to
		testing.expect(t, ok, "span is nonempty, ordered, aligned and committed", loc = loc)
		last = sp.to
	}

	for i in 0 ..< session_history_len(s) {
		entry, _ := session_history_at(s, i)
		testing.expect(t, len(entry) > 0 && entry == strings.trim_space(entry), "history holds trimmed nonempty commands", loc = loc)
	}
	browsing, index := session_history_browse(s)
	if browsing {
		testing.expect(t, index < session_history_len(s), "browse index is in range", loc = loc)
	}

	phase := session_phase(s)
	kind, _ := session_live(s)
	switch phase {
	case .Ready, .Closed:
		testing.expect_value(t, kind, Request_Kind.None, loc = loc)
	case .Running, .Cancelling:
		testing.expect(t, kind != .None, "busy session has a live request", loc = loc)
		testing.expect_value(t, p, n, loc = loc) // busy: P is EOF
	}
	testing.expect(t, session_issued(s) - session_accepted(s) <= 1, "at most one live identity", loc = loc)
}

// ---------------------------------------------------------------------------
// Extended snapshot used for rollback comparison

Snap2 :: struct {
	base:          Snap,
	browsing:      bool,
	index:         uint,
	draft:         string,
	mode:          vim.Mode,
	owner:         Owner,
	next_serial:   u64,
	last_delivery: u64,
	epoch:         u64,
	focused:       bool,
}

take_snap2 :: proc(s: ^Session, a: mem.Allocator) -> Snap2 {
	browsing, index := session_history_browse(s)
	draft := session_draft(s)
	cp := make([]u8, len(draft), a)
	copy(cp, transmute([]u8)draft)
	return Snap2 {
		base = take_snap(s, a),
		browsing = browsing,
		index = index,
		draft = string(cp),
		mode = session_mode(s),
		owner = session_owner(s),
		next_serial = session_next_serial(s),
		last_delivery = session_last_delivery(s),
		epoch = session_epoch(s),
		focused = session_focused(s),
	}
}

free_snap2 :: proc(sn: ^Snap2, a: mem.Allocator) {
	free_snap(&sn.base, a)
	delete(sn.draft, a)
	sn^ = {}
}

snap2_equal :: proc(x, y: Snap2) -> bool {
	if !snap_equal(x.base, y.base) {
		return false
	}
	if x.browsing != y.browsing || x.index != y.index || x.draft != y.draft || x.mode != y.mode {
		return false
	}
	return x.owner == y.owner && x.next_serial == y.next_serial && x.last_delivery == y.last_delivery && x.epoch == y.epoch && x.focused == y.focused
}

// Feed `input` to the decoder in chunks of `chunk` bytes as one stream.
feed_chunks :: proc(d: ^Decoder, pen: Pen, input: string, chunk: int) {
	decoder_begin(d, pen)
	i := 0
	for i < len(input) {
		j := min(i + chunk, len(input))
		decoder_feed(d, transmute([]u8)input[i:j])
		i = j
	}
	decoder_finish(d)
}
