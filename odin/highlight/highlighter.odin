package emaki_highlight

// Checkpoint-based incremental highlighter (Highlight.lean, highlight.qnt,
// design.md "Reviewed incremental invariants"). One mutable Highlighter per
// document and language, serialized by its owner.
//
// Invariants (N = document_line_count, K = checkpoint_every, F(D,i) the exact
// state after folding rows [0,i)):
//   * cps is sorted by line, contains line 0, and every live (i, s) has
//     i % K == 0 and s == F(D, i) for the current document (entries beyond N
//     may exist only if a caller reported a wrong delta; they are never used).
//   * the cursor (line, state) is exact: state == F(D, line). While
//     cursor_loaded is false the cursor state is the live entry at `cursor`
//     (invalidation restarts lazily so it never allocates).
//   * stale holds candidates only; they are never used directly.
//   * the bookmark (mark_line, mark_state), when valid, is an exact state
//     F(D, mark_line) at the last requested row, captured by catch_up while the
//     exact cursor crosses that row with B < K. It is owned separately from the
//     cursor and the tables, restored by a matching request and cleared by
//     every edit, reset, other request and destroy.
//   * cap(stale) >= cap(cps) whenever the live table grows, so invalidation
//     can transfer the old suffix without allocating.

import "base:runtime"
import document "../document"

Options :: struct {
	checkpoint_every:    uint,
	max_lines_per_frame: uint,
	cache_capacity:      uint,
}

DEFAULT_OPTIONS :: Options{32, 2000, 4096}

// Batch owns the tokens of rows [first, first + rows). offsets has rows + 1
// entries (a sentinel even for an empty request); row i occupies
// tokens[offsets[i]:offsets[i+1]] with line-relative byte offsets.
Batch :: struct {
	first:       uint,
	approximate: bool,
	offsets:     [dynamic]uint,
	tokens:      [dynamic]Line_Token,
}

Checkpoint :: struct {
	line:  uint,
	state: Tokenizer_State,
}

@(private)
Cache_Entry :: struct {
	hash:      u64,
	line:      string, // owned (h.allocator)
	state_in:  Tokenizer_State,
	tokens:    [dynamic]Line_Token,
	state_out: Tokenizer_State,
	next:      int, // next entry in the bucket chain or -1
}

Highlighter :: struct {
	ready:           bool,
	allocator:       runtime.Allocator,
	lang:            Language_Id,
	options:         Options,
	cps:             [dynamic]Checkpoint, // live, sorted
	stale:           [dynamic]Checkpoint, // candidates, sorted
	entries:         [dynamic]Cache_Entry,
	buckets:         []int, // lazily allocated, power-of-two length
	cursor:          uint,
	cursor_state:    Tokenizer_State,
	cursor_loaded:   bool,
	changed_through: uint,
	furthest:        uint,
	requested:       uint, // first row of the last published batch
	approximate:     bool,
	mark_valid:      bool,
	mark_line:       uint, // == requested while valid
	mark_state:      Tokenizer_State, // owned exact bookmark F(D, mark_line)
	lines_tokenized: u64, // lexer runs (cache misses), cumulative
	cache_hits:      u64, // cache hits, cumulative
}

// ---------------------------------------------------------------------------
// Lifecycle

highlighter_init :: proc(
	h: ^Highlighter,
	lang: Language_Id,
	options := DEFAULT_OPTIONS,
	allocator := context.allocator,
) -> Error {
	ensure(!h.ready, "highlighter already initialized; call highlighter_destroy first")
	h^ = {}
	if options.checkpoint_every == 0 || options.max_lines_per_frame == 0 {
		return .Invalid_Config
	}
	if options.checkpoint_every > uint(max(int)) {
		return .Invalid_Config
	}
	cps, e1 := make([dynamic]Checkpoint, 0, 8, allocator)
	if e1 != nil {
		return .Out_Of_Memory
	}
	stale, e2 := make([dynamic]Checkpoint, 0, 8, allocator)
	if e2 != nil {
		delete(cps)
		return .Out_Of_Memory
	}
	h.ready = true
	h.allocator = allocator
	h.lang = lang
	h.options = options
	h.cps = cps
	h.stale = stale
	reset(h)
	return .None
}

highlighter_destroy :: proc(h: ^Highlighter) {
	if !h.ready {
		return
	}
	cache_clear(h)
	delete(h.buckets, h.allocator)
	delete(h.entries)
	for &c in h.cps {
		state_destroy(&c.state)
	}
	for &c in h.stale {
		state_destroy(&c.state)
	}
	delete(h.cps)
	delete(h.stale)
	state_destroy(&h.cursor_state)
	mark_clear(h)
	h^ = {}
}

// reset restores the initial conditions (cumulative counters are kept). It
// never allocates: the zero slot is reused.
reset :: proc(h: ^Highlighter) {
	ensure(h.ready, "highlighter used before highlighter_init")
	for &c in h.cps {
		state_destroy(&c.state)
	}
	for &c in h.stale {
		state_destroy(&c.state)
	}
	clear(&h.cps)
	clear(&h.stale)
	cache_clear(h)
	state_destroy(&h.cursor_state)
	mark_clear(h)
	_, err := append(&h.cps, Checkpoint{0, start_state(h.lang)})
	ensure(err == nil, "zero checkpoint slot must be reserved")
	h.cursor = 0
	h.cursor_state = start_state(h.lang)
	h.cursor_loaded = true
	h.changed_through = 0
	h.furthest = 0
	h.requested = 0
	h.approximate = false
}

// set_language always resets, even for the same id.
set_language :: proc(h: ^Highlighter, lang: Language_Id) {
	ensure(h.ready, "highlighter used before highlighter_init")
	h.lang = lang
	reset(h)
}

highlighter_language :: proc(h: ^Highlighter) -> Language_Id {
	return h.lang
}

batch_destroy :: proc(batch: ^Batch) {
	delete(batch.offsets)
	delete(batch.tokens)
	batch^ = {}
}

// batch_line returns the tokens of row first+index, or an empty view.
batch_line :: proc(batch: ^Batch, index: uint) -> []Line_Token {
	if len(batch.offsets) < 2 || index >= uint(len(batch.offsets) - 1) {
		return nil
	}
	lo := batch.offsets[index]
	hi := batch.offsets[index + 1]
	if lo > hi || hi > uint(len(batch.tokens)) {
		return nil
	}
	return batch.tokens[lo:hi]
}

// token_absolute maps a line-relative token of row `line` to document bytes.
token_absolute :: proc(doc: ^document.Document, line: uint, token: Line_Token) -> (from, to: uint) {
	start := document.document_line_range(doc, line).from
	return start + token.from, start + token.to
}

// Drops the bookmark and frees its owned stack. Never allocates.
@(private)
mark_clear :: proc(h: ^Highlighter) {
	state_destroy(&h.mark_state)
	h.mark_valid = false
	h.mark_line = 0
}

// ---------------------------------------------------------------------------
// Observation. The returned Tokenizer_State values are BORROWED views of the
// highlighter's own storage: they expire at the next mutating call and must
// never be passed to state_destroy (a JSON stack would be freed twice). Use
// state_clone to keep one.

highlighter_checkpoint_count :: proc(h: ^Highlighter) -> uint {
	return uint(len(h.cps))
}

highlighter_checkpoint_at :: proc(h: ^Highlighter, index: uint) -> (line: uint, state: Tokenizer_State, ok: bool) {
	if index >= uint(len(h.cps)) {
		return 0, {}, false
	}
	return h.cps[index].line, h.cps[index].state, true
}

highlighter_stale_count :: proc(h: ^Highlighter) -> uint {
	return uint(len(h.stale))
}

highlighter_stale_at :: proc(h: ^Highlighter, index: uint) -> (line: uint, state: Tokenizer_State, ok: bool) {
	if index >= uint(len(h.stale)) {
		return 0, {}, false
	}
	return h.stale[index].line, h.stale[index].state, true
}

// The exact cursor. Until the next query loads it, the state is the live entry.
highlighter_cursor :: proc(h: ^Highlighter) -> (line: uint, state: Tokenizer_State) {
	if h.cursor_loaded {
		return h.cursor, h.cursor_state
	}
	if i, found := cp_find(h.cps[:], h.cursor); found {
		return h.cursor, h.cps[i].state
	}
	return h.cursor, {}
}

// The exact bookmark at the last requested row, if any (borrowed view).
highlighter_bookmark :: proc(h: ^Highlighter) -> (line: uint, state: Tokenizer_State, ok: bool) {
	if !h.mark_valid {
		return 0, {}, false
	}
	return h.mark_line, h.mark_state, true
}

highlighter_changed_through :: proc(h: ^Highlighter) -> uint {
	return h.changed_through
}

highlighter_furthest :: proc(h: ^Highlighter) -> uint {
	return h.furthest
}

highlighter_cache_len :: proc(h: ^Highlighter) -> uint {
	return uint(len(h.entries))
}

// ---------------------------------------------------------------------------
// Edit protocol

// Edit_Info is captured before an edit is applied.
Edit_Info :: struct {
	old_line_count: uint,
	first_line:     uint, // old row containing edit.from
	from:           uint,
	inserted_len:   uint,
}

edit_prepare :: proc(doc: ^document.Document, edit: document.Edit) -> Edit_Info {
	return Edit_Info {
		old_line_count = document.document_line_count(doc),
		first_line = document.document_line_at_offset(doc, edit.from),
		from = edit.from,
		inserted_len = uint(len(edit.insert)),
	}
}

// invalidate_after_edit derives (f, g, d) after a successful
// document_apply_edit and notifies the highlighter once. A rejected edit must
// not be reported.
invalidate_after_edit :: proc(h: ^Highlighter, doc: ^document.Document, info: Edit_Info) -> Error {
	if info.inserted_len > max(uint) - info.from {
		return .Overflow
	}
	g := document.document_line_at_offset(doc, info.from + info.inserted_len)
	new_count := document.document_line_count(doc)
	if new_count > uint(max(int)) || info.old_line_count > uint(max(int)) {
		return .Overflow
	}
	d := int(new_count) - int(info.old_line_count)
	invalidate_from(h, info.first_line, g, d)
	return .None
}

// invalidate_from: rows before first_changed_line are unchanged, rows after
// last_new_line equal the old rows shifted by line_delta. It never allocates.
invalidate_from :: proc(h: ^Highlighter, first_changed_line, last_new_line: uint, line_delta: int) {
	ensure(h.ready, "highlighter used before highlighter_init")
	K := h.options.checkpoint_every
	for &c in h.stale {
		state_destroy(&c.state)
	}
	clear(&h.stale)
	split := cp_upper_bound(h.cps[:], first_changed_line)
	for i in split ..< len(h.cps) {
		e := &h.cps[i]
		key, keep := stale_key(e.line, last_new_line, line_delta, K)
		if keep && len(h.stale) < cap(h.stale) {
			append(&h.stale, Checkpoint{key, state_take(&e.state)})
		} else {
			state_destroy(&e.state)
		}
	}
	_ = resize(&h.cps, split) // shrinking never allocates
	h.changed_through = last_new_line

	start := first_changed_line / K * K
	if _, found := cp_find(h.cps[:], start); found {
		h.cursor = start
	} else {
		h.cursor = 0
	}
	state_destroy(&h.cursor_state)
	h.cursor_loaded = false
	mark_clear(h)
}

@(private)
stale_key :: proc(line, last_new_line: uint, delta: int, K: uint) -> (key: uint, keep: bool) {
	if delta == 0 {
		return line, true
	}
	if delta % int(K) != 0 {
		return 0, false
	}
	if delta > 0 {
		mag := uint(delta)
		if line > max(uint) - mag {
			return 0, false
		}
		key = line + mag
	} else {
		mag := uint(-(delta + 1)) + 1
		if line < mag {
			return 0, false
		}
		key = line - mag
	}
	return key, key > last_new_line
}

// ---------------------------------------------------------------------------
// Sorted tables

@(private)
cp_lower_bound :: proc(t: []Checkpoint, key: uint) -> int {
	lo, hi := 0, len(t)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if t[mid].line < key {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return lo
}

// First index whose line is > key.
@(private)
cp_upper_bound :: proc(t: []Checkpoint, key: uint) -> int {
	lo, hi := 0, len(t)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if t[mid].line <= key {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return lo
}

@(private)
cp_find :: proc(t: []Checkpoint, key: uint) -> (index: int, found: bool) {
	i := cp_lower_bound(t, key)
	return i, i < len(t) && t[i].line == key
}

// Inserts or replaces; capacity must have been reserved. Takes ownership.
@(private)
cp_put :: proc(t: ^[dynamic]Checkpoint, line: uint, incoming: Tokenizer_State) {
	owned := incoming
	i, found := cp_find(t[:], line)
	if found {
		state_destroy(&t[i].state)
		t[i].state = owned
		return
	}
	ok, err := inject_at(t, i, Checkpoint{line, owned})
	if !ok || err != nil {
		state_destroy(&owned)
	}
}

@(private)
grow_table :: proc(t: ^[dynamic]Checkpoint, need: int) -> Error {
	if cap(t^) >= need {
		return .None
	}
	if need < 0 {
		return .Overflow
	}
	doubled := need
	if cap(t^) <= max(int) / 2 {
		doubled = cap(t^) * 2
	}
	if reserve(t, max(need, doubled, 8)) != nil {
		return .Out_Of_Memory
	}
	return .None
}

// Reserve so that the live table can hold `need` entries and the stale table
// can always take a whole live generation.
@(private)
ensure_capacity :: proc(h: ^Highlighter, need: int) -> Error {
	grow_table(&h.cps, need) or_return
	grow_table(&h.stale, cap(h.cps)) or_return
	return .None
}

// Records an aligned exact boundary (Highlight.lean: record_checkpoint).
// On error nothing is changed.
@(private)
record_checkpoint :: proc(h: ^Highlighter, line: uint, state: Tokenizer_State) -> Error {
	K := h.options.checkpoint_every
	if line % K != 0 {
		return .None
	}
	si, sfound := cp_find(h.stale[:], line)
	promote := sfound && line > h.changed_through && state_equal(h.stale[si].state, state)
	extra := 0
	if promote {
		extra = len(h.stale) - (si + 1)
	}
	cloned := state_clone(state, h.allocator) or_return
	if err := ensure_capacity(h, len(h.cps) + 1 + extra); err != .None {
		state_destroy(&cloned)
		return err
	}
	cp_put(&h.cps, line, cloned)
	if promote {
		// Equality at a common suffix start implies equality after every common
		// prefix: promote all later candidates and drop the generation.
		for idx in si + 1 ..< len(h.stale) {
			e := &h.stale[idx]
			cp_put(&h.cps, e.line, state_take(&e.state))
		}
		for &e in h.stale {
			state_destroy(&e.state)
		}
		clear(&h.stale)
	} else if sfound {
		state_destroy(&h.stale[si].state)
		ordered_remove(&h.stale, si)
	}
	return .None
}

// ---------------------------------------------------------------------------
// Cursor

// Loads the lazily restarted cursor from the live table.
@(private)
ensure_cursor :: proc(h: ^Highlighter) -> Error {
	if h.cursor_loaded {
		return .None
	}
	if i, found := cp_find(h.cps[:], h.cursor); found {
		h.cursor_state = state_clone(h.cps[i].state, h.allocator) or_return
		h.cursor_loaded = true
		return .None
	}
	// Cannot happen while the zero slot exists; fall back to the start state.
	h.cursor = 0
	h.cursor_state = start_state(h.lang)
	h.cursor_loaded = true
	return .None
}

@(private)
sat_inc :: proc(x: ^u64) {
	if x^ < max(u64) {
		x^ += 1
	}
}

// Captures the exact bookmark when the cursor sits on `row`. Clones the
// cursor state (one allocation for a JSON stack); no tokenizer step.
@(private)
mark_capture :: proc(h: ^Highlighter, row: uint) -> Error {
	if h.mark_valid || h.cursor != row {
		return .None
	}
	cloned := state_clone(h.cursor_state, h.allocator) or_return
	h.mark_state = cloned
	h.mark_line = row
	h.mark_valid = true
	return .None
}

// Advance the exact cursor toward `target` (clamped to N) by at most
// max_lines_per_frame sequential transitions (cache hits included), recording
// aligned boundaries and jumping over converged suffixes. When `holding`, the
// bookmark for row `hold` is captured as soon as the cursor sits on it, and a
// forward jump may not skip over `hold` before that (a jump landing exactly on
// `hold` is allowed). Holding never adds transitions: progress is still at
// least min(B, target - cursor) sequential rows.
@(private)
advance :: proc(
	h: ^Highlighter,
	doc: ^document.Document,
	target_in: uint,
	hold: uint,
	holding: bool,
) -> (
	reached: bool,
	err: Error,
) {
	n := document.document_line_count(doc)
	target := min(target_in, n)
	ensure_cursor(h) or_return
	K := h.options.checkpoint_every
	count: uint
	if holding {
		mark_capture(h, hold) or_return
	}
	for h.cursor < target && count < h.options.max_lines_per_frame {
		text := document.document_line_text(doc, h.cursor)
		next := cached_step(h, text, h.cursor_state, nil) or_return
		if rerr := record_checkpoint(h, h.cursor + 1, next); rerr != .None {
			state_destroy(&next)
			return false, rerr
		}
		state_destroy(&h.cursor_state)
		h.cursor_state = next
		h.cursor += 1
		count += 1
		if holding {
			mark_capture(h, hold) or_return
		}
		aligned := target / K * K
		if aligned > h.cursor && (!holding || aligned <= hold || h.cursor >= hold) {
			if idx, found := cp_find(h.cps[:], aligned); found {
				cloned := state_clone(h.cps[idx].state, h.allocator) or_return
				state_destroy(&h.cursor_state)
				h.cursor_state = cloned
				h.cursor = aligned
				if holding {
					mark_capture(h, hold) or_return
				}
			}
		}
	}
	return h.cursor >= target, .None
}

// ---------------------------------------------------------------------------
// Queries

// tokens_for_lines returns tokens for rows [from, to) (clamped). The batch is
// exact unless the cursor could not reach `from` within the frame budget, in
// which case batch.approximate is set and no checkpoint is published.
tokens_for_lines :: proc(
	h: ^Highlighter,
	doc: ^document.Document,
	from_line, to_line: uint,
	allocator := context.allocator,
) -> (
	batch: Batch,
	err: Error,
) {
	ensure(h.ready, "highlighter used before highlighter_init")
	total := document.document_line_count(doc)
	from := min(from_line, total)
	to := clamp(to_line, from, total)
	h.furthest = max(h.furthest, from)

	// A bookmark only serves a request for the very row it was taken at: it
	// is moved into the cursor (no allocation, no tokenizer step) and any
	// other request drops it.
	if h.mark_valid {
		if h.mark_line == from && !(h.cursor_loaded && h.cursor == from) {
			state_destroy(&h.cursor_state)
			h.cursor_state = state_take(&h.mark_state)
			h.cursor = from
			h.cursor_loaded = true
		}
		mark_clear(h)
	}

	ci := cp_upper_bound(h.cps[:], from) - 1
	if ci < 0 {
		return {}, .Invalid_Config
	}
	c := h.cps[ci].line
	if h.cursor > from || c > h.cursor {
		cloned := state_clone(h.cps[ci].state, h.allocator) or_return
		state_destroy(&h.cursor_state)
		h.cursor_state = cloned
		h.cursor = c
		h.cursor_loaded = true
	} else {
		ensure_cursor(h) or_return
	}

	reached := advance(h, doc, from, 0, false) or_return
	approx := !reached

	rows := to - from
	if rows >= uint(max(int)) {
		return {}, .Overflow
	}
	offsets, oerr := make([dynamic]uint, 0, int(rows) + 1, allocator)
	if oerr != nil {
		return {}, .Out_Of_Memory
	}
	tokens, terr := make([dynamic]Line_Token, 0, 0, allocator)
	if terr != nil {
		delete(offsets)
		return {}, .Out_Of_Memory
	}
	staged := Batch {
		first   = from,
		offsets = offsets,
		tokens  = tokens,
	}
	defer if err != .None {batch_destroy(&staged)}
	append(&staged.offsets, 0)

	// Local copy: speculative rows never move the exact cursor.
	state := state_clone(h.cursor_state, h.allocator) or_return
	defer state_destroy(&state)
	for line in from ..< to {
		text := document.document_line_text(doc, line)
		next := cached_step(h, text, state, &staged.tokens) or_return
		state_destroy(&state)
		state = next
		append(&staged.offsets, uint(len(staged.tokens)))
		if !approx {
			record_checkpoint(h, line + 1, state) or_return
		}
	}
	if !approx {
		state_destroy(&h.cursor_state)
		h.cursor_state = state_take(&state)
		h.cursor = to
		h.cursor_loaded = true
	}
	h.requested = from
	h.approximate = approx
	staged.approximate = approx
	return staged, .None
}

// catch_up advances the exact cursor once toward min(furthest, N). It returns
// true while work remains and leaves `approximate` unchanged: re-request the
// viewport to publish exact tokens. Progress is exactly the budgeted advance
// (at least min(B, target - cursor) rows) relative to the historical furthest
// row. With B < K and an approximate request, the cursor sits below the
// requested row; the call that reaches that row keeps its exact state as the
// bookmark, so a drained catch_up followed by the same request resumes there
// instead of restarting at the checkpoint behind it.
catch_up :: proc(h: ^Highlighter, doc: ^document.Document) -> (pending: bool, err: Error) {
	ensure(h.ready, "highlighter used before highlighter_init")
	target := min(h.furthest, document.document_line_count(doc))
	holding := (h.approximate &&
		h.options.max_lines_per_frame < h.options.checkpoint_every &&
		!h.mark_valid &&
		h.requested < target &&
		h.cursor <= h.requested)
	advance(h, doc, target, h.requested, holding) or_return
	return h.cursor < target, .None
}

// ---------------------------------------------------------------------------
// Line cache: exact (line bytes, entry state) -> (tokens, exit state)

@(private)
hash_key :: proc(line: string, state: Tokenizer_State) -> u64 {
	acc := u64(14695981039346656037)
	acc = fnv_mix(acc, u8(state.kind))
	acc = fnv_mix(acc, u8(state.expect_key))
	acc = fnv_mix(acc, u8(state.in_fence))
	for k in 0 ..< 4 {
		acc = fnv_mix(acc, u8(state.depth >> (uint(k) * 8)))
	}
	for b in state.stack {
		acc = fnv_mix(acc, b)
	}
	acc = fnv_mix(acc, 0xFF)
	for i in 0 ..< len(line) {
		acc = fnv_mix(acc, line[i])
	}
	return acc
}

@(private)
fnv_mix :: #force_inline proc "contextless" (acc: u64, b: u8) -> u64 {
	return (acc ~ u64(b)) * 1099511628211
}

@(private)
cache_clear :: proc(h: ^Highlighter) {
	for &e in h.entries {
		delete(e.line, h.allocator)
		state_destroy(&e.state_in)
		delete(e.tokens)
		state_destroy(&e.state_out)
	}
	clear(&h.entries)
	for i in 0 ..< len(h.buckets) {
		h.buckets[i] = -1
	}
}

@(private)
cache_find :: proc(h: ^Highlighter, hash: u64, line: string, state: Tokenizer_State) -> (index: int, found: bool) {
	if len(h.buckets) == 0 {
		return 0, false
	}
	idx := h.buckets[hash & u64(len(h.buckets) - 1)]
	for idx >= 0 {
		e := &h.entries[idx]
		if e.hash == hash && e.line == line && state_equal(e.state_in, state) {
			return idx, true
		}
		idx = e.next
	}
	return 0, false
}

@(private)
cache_ensure_buckets :: proc(h: ^Highlighter) -> bool {
	if len(h.buckets) > 0 {
		return true
	}
	want := 16
	for want < 65536 && uint(want) < h.options.cache_capacity {
		want *= 2
	}
	b, err := make([]int, want, h.allocator)
	if err != nil {
		return false
	}
	for i in 0 ..< len(b) {
		b[i] = -1
	}
	h.buckets = b
	return true
}

// Best-effort insertion; takes ownership of `tokens` and `state_out` only on
// success. Returns false (caller frees) if the cache is bypassed or a resource
// failed. A failed insertion never affects results.
@(private)
cache_insert :: proc(
	h: ^Highlighter,
	hash: u64,
	line: string,
	state_in: Tokenizer_State,
	tokens: [dynamic]Line_Token,
	state_out: Tokenizer_State,
) -> bool {
	if h.options.cache_capacity == 0 {
		return false
	}
	if uint(len(h.entries)) >= h.options.cache_capacity {
		cache_clear(h) // as in Rust: free everything at capacity
	}
	if !cache_ensure_buckets(h) {
		return false
	}
	kbuf, kerr := make([]u8, len(line), h.allocator)
	if kerr != nil {
		return false
	}
	copy(kbuf, transmute([]u8)line)
	sin, serr := state_clone(state_in, h.allocator)
	if serr != .None {
		delete(kbuf, h.allocator)
		return false
	}
	slot := hash & u64(len(h.buckets) - 1)
	entry := Cache_Entry {
		hash      = hash,
		line      = string(kbuf),
		state_in  = sin,
		tokens    = tokens,
		state_out = state_out,
		next      = h.buckets[slot],
	}
	if _, aerr := append(&h.entries, entry); aerr != nil {
		delete(kbuf, h.allocator)
		state_destroy(&sin)
		return false
	}
	h.buckets[slot] = len(h.entries) - 1
	return true
}

// One transition through the cache. The returned next state is an owner on
// h.allocator. If tokens_out is non-nil the row's tokens are appended to it.
// Outputs are produced before any eviction.
@(private)
cached_step :: proc(
	h: ^Highlighter,
	text: string,
	state: Tokenizer_State,
	tokens_out: ^[dynamic]Line_Token,
) -> (
	next: Tokenizer_State,
	err: Error,
) {
	hash := hash_key(text, state)
	if idx, found := cache_find(h, hash, text, state); found {
		e := &h.entries[idx]
		next = state_clone(e.state_out, h.allocator) or_return
		if tokens_out != nil {
			if _, aerr := append(tokens_out, ..e.tokens[:]); aerr != nil {
				state_destroy(&next)
				return {}, .Out_Of_Memory
			}
		}
		sat_inc(&h.cache_hits)
		return next, .None
	}
	toks, exit, lerr := tokenize_line(h.lang, text, state, h.allocator)
	if lerr != .None {
		return {}, lerr
	}
	sat_inc(&h.lines_tokenized)
	out, cerr := state_clone(exit, h.allocator)
	if cerr != .None {
		tokens_destroy(&toks)
		state_destroy(&exit)
		return {}, cerr
	}
	if tokens_out != nil {
		if _, aerr := append(tokens_out, ..toks[:]); aerr != nil {
			tokens_destroy(&toks)
			state_destroy(&exit)
			state_destroy(&out)
			return {}, .Out_Of_Memory
		}
	}
	if !cache_insert(h, hash, text, state, toks, exit) {
		tokens_destroy(&toks)
		state_destroy(&exit)
	}
	return out, .None
}
