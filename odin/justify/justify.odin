// Paragraph fitting: measured paragraphs, option presets and checked storage.
//
// Reviewed via `git show` at Emaki 6937479572a8e8fa83aecd514469fa73a44d409d
// under crates/emaki-core/src/: justify.rs (interface and measurement),
// justify/solve.rs (total fit), justify/pretty.rs (ragged wrapping) and
// justify/tests.rs (acceptance cases). See design.md in this directory,
// AGENTS.md, ODIN-MIGRATION.md, ODIN-PARITY.md and THIRD_PARTY_NOTICES.md.
//
// Adapted from Anomaly's Rune (https://github.com/anomalyco/rune, MIT,
// Copyright Anomaly), rune-justify (Knuth-Plass style total fit) and
// rune-text/src/layout/pretty.rs (CSS text-wrap: pretty, inspired by
// Chromium's ScoreLineBreaker), via Emaki emaki-core::justify.
//
// Odin base/core only. Binary64 arithmetic is kept in the exact left
// associative order of the Rust source: no reassociation or algebraic
// simplification. The package performs no shaping, rendering or IO.
package justify

import "base:runtime"
import "core:unicode/utf8"

#assert(size_of(int) == 8, "justify assumes 64-bit int")

Status :: enum u8 {
	Ok,
	Measure,
	Line_Count,
	Policy,
	Space,
	Invalid_Input,
	Overflow,
	Allocation_Failed,
}

Mode :: enum u8 {
	Balanced,
	Strict,
}

Ending :: enum u8 {
	Soft,
	Fit,
}

Line_Count_Kind :: enum u8 {
	None,
	Exactly,
	Ragged,
}

// `count` is ignored unless `kind` is `.Exactly`.
Line_Count :: struct {
	kind:  Line_Count_Kind,
	count: u64,
}

Options :: struct {
	stretch, shrink:                                                  f64,
	mode:                                                             Mode,
	tracking, compression_penalty, emergency_stretch:                 f64,
	hanging, opening, protrusion, adjacent_penalty, last_line:        f64,
	ending:                                                           Ending,
	widow_penalty:                                                    f64,
	lines:                                                            Line_Count,
}

Pretty_Options :: struct {
	max_tail_lines:                                         u64,
	orphan_penalty, last_line_multiplier, short_last_fraction: f64,
}

Measure :: #type proc(text: string, data: rawptr) -> f64

// A measured paragraph. Only this package manages the fields.
// `storage[i]` is row i (i < n), holding in order:
//   0 W[i+1], 1 C[i+1], 2 I[i+1], 3 G[i], 4 O[i],
//   5 end hang, 6 start hang, 7 start protrusion, 8 end protrusion.
// W, C and I are prefix sums of width, characters and inner spaces with an
// implicit +0 at prefix zero. G and O are the sums of gap widths and gap
// opportunities that precede word i. len(storage) is the capacity.
Paragraph :: struct {
	allocator:                    runtime.Allocator,
	space:                        f64,
	n:                            int,
	pending_gap, has_protrusions: bool,
	gap_sum, opportunity_sum:     f64,
	storage:                      [][9]f64,
}

Line :: struct {
	start, end:                                                          int,
	width, natural, word_spacing, tracking, hanging, opening, residual:  f64,
	relaxed:                                                             bool,
	cost:                                                                f64,
	last:                                                                bool,
	fitness:                                                             u8,
}

Layout :: struct {
	lines:      []Line,
	cost:       f64,
	candidates: u64,
}

Break :: struct {
	start, end: int,
}

// Row column indices.
@(private)
COL_W :: 0
@(private)
COL_C :: 1
@(private)
COL_I :: 2
@(private)
COL_G :: 3
@(private)
COL_O :: 4
@(private)
COL_END_HANG :: 5
@(private)
COL_START_HANG :: 6
@(private)
COL_START_PROT :: 7
@(private)
COL_END_PROT :: 8

@(private)
ROW_SIZE :: size_of([9]f64)

default_options :: proc() -> Options {
	return Options{0.6, 0.25, .Balanced, 0.3, 2, 0.15, 1, 0.3, 1, 100, 0.33, .Fit, 300, {.None, 0}}
}

word_spacing_only :: proc() -> Options {
	o := default_options()
	o.tracking = 0
	o.hanging = 0.5
	o.opening = 0
	o.protrusion = 0
	o.ending = .Soft
	return o
}

default_pretty_options :: proc() -> Pretty_Options {
	return Pretty_Options{4, 10000, 4, 1.0 / 3.0}
}

is_hanging_punctuation :: proc(c: rune) -> bool {
	switch c {
	case '.', ',', ';', ':', '!', '?', '…', '’', '”', '\'', '"', '、', '。':
		return true
	}
	return false
}

is_opening_quote :: proc(c: rune) -> bool {
	switch c {
	case '“', '‘', '"', '\'', '«', '‹', '「', '『':
		return true
	}
	return false
}

// ---------------------------------------------------------------------------
// Rust f64 semantics and checked arithmetic.

// f64::min: a lone NaN yields the other operand; -0 is smaller than +0
// (the aarch64 fminnm behavior Rust lowers to).
@(private)
sign_bit :: #force_inline proc "contextless" (x: f64) -> bool {
	return (transmute(u64)x) >> 63 != 0
}

@(private)
rust_min :: proc "contextless" (a, b: f64) -> f64 {
	if a != a {
		return b
	}
	if b != b {
		return a
	}
	if a == b {
		if sign_bit(a) {
			return a
		}
		return b
	}
	return a if a < b else b
}

// f64::max: a lone NaN yields the other operand; +0 is larger than -0.
@(private)
rust_max :: proc "contextless" (a, b: f64) -> f64 {
	if a != a {
		return b
	}
	if b != b {
		return a
	}
	if a == b {
		if sign_bit(a) {
			return b
		}
		return a
	}
	return a if a > b else b
}

@(private)
is_finite :: proc "contextless" (x: f64) -> bool {
	return x == x && x - x == 0
}

@(private)
cube :: #force_inline proc "contextless" (x: f64) -> f64 {
	return (x * x) * x
}

@(private)
checked_add :: proc "contextless" (a, b: int) -> (int, bool) {
	if a < 0 || b < 0 || a > max(int) - b {
		return 0, false
	}
	return a + b, true
}

@(private)
checked_mul :: proc "contextless" (a, b: int) -> (int, bool) {
	if a < 0 || b < 0 {
		return 0, false
	}
	if a != 0 && b > max(int) / a {
		return 0, false
	}
	return a * b, true
}

// Counter increment that refuses to wrap.
@(private)
checked_inc :: proc "contextless" (v: u64) -> (u64, bool) {
	if v == max(u64) {
		return 0, false
	}
	return v + 1, true
}

// Next row capacity for at least `need` rows of `elem` bytes: doubling, at
// least 4, clamped so the byte count stays within max(int).
@(private)
next_capacity :: proc "contextless" (cur, need, elem: int) -> (int, bool) {
	if cur < 0 || need < 0 || elem <= 0 {
		return 0, false
	}
	max_rows := max(int) / elem
	if need > max_rows {
		return 0, false
	}
	c := max_rows if cur > max_rows / 2 else cur * 2
	if c < 4 {
		c = 4
	}
	if c < need {
		c = need
	}
	if c > max_rows {
		c = max_rows
	}
	return c, true
}

// Allocates `count` zeroed elements; nil for zero. Overflow before the
// allocator is consulted, Allocation_Failed for allocator errors.
@(private)
alloc_slice :: proc($T: typeid, count: int, allocator: runtime.Allocator) -> ([]T, Status) {
	if count == 0 {
		return nil, .Ok
	}
	if _, ok := checked_mul(count, size_of(T)); !ok {
		return nil, .Overflow
	}
	s, err := make([]T, count, allocator)
	if err != nil {
		return nil, .Allocation_Failed
	}
	return s, .Ok
}

// ---------------------------------------------------------------------------
// Paragraph ownership.

// Starts an empty paragraph. Needs no allocation; releases any old storage.
init :: proc(p: ^Paragraph, space: f64, allocator: runtime.Allocator) {
	destroy(p)
	p^ = Paragraph {
		allocator = allocator,
		space     = space,
	}
}

// Frees storage with the stored allocator and zeroes the owner. Safe twice.
destroy :: proc(p: ^Paragraph) {
	if p.storage != nil {
		delete(p.storage, p.allocator)
	}
	p^ = {}
}

// Ensures capacity for `cap` rows by allocate, copy, commit, free.
@(private)
reserve_rows :: proc(p: ^Paragraph, rows: int) -> Status {
	if rows <= len(p.storage) {
		return .Ok
	}
	if p.allocator.procedure == nil {
		return .Invalid_Input
	}
	fresh, st := alloc_slice([9]f64, rows, p.allocator)
	if st != .Ok {
		return st
	}
	copy(fresh, p.storage[:p.n])
	old := p.storage
	p.storage = fresh
	if old != nil {
		delete(old, p.allocator)
	}
	return .Ok
}

push_word :: proc(p: ^Paragraph, width, characters: f64, inner: u64) -> Status {
	if p.has_protrusions {
		return .Invalid_Input
	}
	n := p.n
	if n > 0 && !p.pending_gap {
		return .Invalid_Input
	}
	if n == max(int) {
		return .Overflow
	}
	if n == len(p.storage) {
		need, _ := checked_add(n, 1)
		rows, ok := next_capacity(len(p.storage), need, ROW_SIZE)
		if !ok {
			return .Overflow
		}
		if st := reserve_rows(p, rows); st != .Ok {
			return st
		}
	}
	prev_w, prev_c, prev_i: f64 = 0, 0, 0
	if n > 0 {
		prev_w = p.storage[n - 1][COL_W]
		prev_c = p.storage[n - 1][COL_C]
		prev_i = p.storage[n - 1][COL_I]
	}
	// Column order is fixed by the COL_ constants above.
	p.storage[n] = {prev_w + width, prev_c + characters, prev_i + f64(inner), p.gap_sum, p.opportunity_sum, 0, 0, 0, 0}
	p.n = n + 1
	p.pending_gap = false
	return .Ok
}

push_gap :: proc(p: ^Paragraph, width: f64, opportunities: u64) -> Status {
	if p.has_protrusions || p.n == 0 || p.pending_gap {
		return .Invalid_Input
	}
	p.gap_sum = p.gap_sum + width
	p.opportunity_sum = p.opportunity_sum + f64(opportunities)
	p.pending_gap = true
	return .Ok
}

set_start_hang :: proc(p: ^Paragraph, i: int, opening: f64) -> Status {
	if i < 0 || i >= p.n {
		return .Invalid_Input
	}
	p.storage[i][COL_START_HANG] = opening
	return .Ok
}

set_end_hang :: proc(p: ^Paragraph, i: int, hang: f64) -> Status {
	if i < 0 || i >= p.n {
		return .Invalid_Input
	}
	p.storage[i][COL_END_HANG] = hang
	return .Ok
}

// Copies both optical margin arrays (one entry per word). A complete
// paragraph is required; later appends are rejected.
set_protrusions :: proc(p: ^Paragraph, start, end: []f64) -> Status {
	if p.pending_gap || len(start) != p.n || len(end) != p.n {
		return .Invalid_Input
	}
	for i in 0 ..< p.n {
		p.storage[i][COL_START_PROT] = start[i]
		p.storage[i][COL_END_PROT] = end[i]
	}
	p.has_protrusions = true
	return .Ok
}

set_space :: proc(p: ^Paragraph, space: f64) {
	p.space = space
}

space :: proc(p: ^Paragraph) -> f64 {
	return p.space
}

word_count :: proc(p: ^Paragraph) -> int {
	return p.n
}

is_empty :: proc(p: ^Paragraph) -> bool {
	return p.n == 0
}

// ---------------------------------------------------------------------------
// Prefix queries. Ranges require 0 <= a < b <= n.

@(private)
prefix_w :: #force_inline proc(p: ^Paragraph, i: int) -> f64 {
	return 0 if i == 0 else p.storage[i - 1][COL_W]
}

@(private)
prefix_c :: #force_inline proc(p: ^Paragraph, i: int) -> f64 {
	return 0 if i == 0 else p.storage[i - 1][COL_C]
}

@(private)
prefix_i :: #force_inline proc(p: ^Paragraph, i: int) -> f64 {
	return 0 if i == 0 else p.storage[i - 1][COL_I]
}

@(private)
check_range :: #force_inline proc(p: ^Paragraph, a, b: int) {
	ensure(0 <= a && a < b && b <= p.n, "justify: range out of bounds")
}

natural :: proc(p: ^Paragraph, start, end: int) -> f64 {
	check_range(p, start, end)
	return ((prefix_w(p, end) - prefix_w(p, start)) + p.storage[end - 1][COL_G]) - p.storage[start][COL_G]
}

opportunities :: proc(p: ^Paragraph, start, end: int) -> f64 {
	check_range(p, start, end)
	return ((p.storage[end - 1][COL_O] - p.storage[start][COL_O]) + prefix_i(p, end)) - prefix_i(p, start)
}

@(private)
characters :: proc(p: ^Paragraph, start, end: int) -> f64 {
	check_range(p, start, end)
	return (prefix_c(p, end) - prefix_c(p, start)) + f64(end - start - 1)
}

// Drawn width: natural, plus word spacing per opportunity, plus tracking.
set_width :: proc(line: Line, p: ^Paragraph) -> f64 {
	spaced := line.natural + line.word_spacing * opportunities(p, line.start, line.end)
	return spaced + line.tracking * characters(p, line.start, line.end)
}

// ---------------------------------------------------------------------------
// Text construction.

@(private)
is_ascii_space :: #force_inline proc "contextless" (b: u8) -> bool {
	return b == 0x09 || b == 0x0A || b == 0x0C || b == 0x0D || b == 0x20
}

// Next maximal run of non-ASCII-whitespace bytes at or after pos.
@(private)
next_word :: proc "contextless" (text: string, pos: ^int) -> (word: string, ok: bool) {
	i := pos^
	for i < len(text) && is_ascii_space(text[i]) {
		i += 1
	}
	if i >= len(text) {
		pos^ = i
		return "", false
	}
	j := i
	for j < len(text) && !is_ascii_space(text[j]) {
		j += 1
	}
	pos^ = j
	return text[i:j], true
}

// Builds a paragraph from text in a temporary owner and replaces `p` only on
// success (releasing its old storage). Errors leave `p` untouched.
from_text :: proc(
	p: ^Paragraph,
	text: string,
	measure: Measure,
	data: rawptr,
	allocator: runtime.Allocator,
) -> Status {
	if p == nil || measure == nil || !utf8.valid_string(text) {
		return .Invalid_Input
	}
	words := 0
	count_pos := 0
	for {
		_, counted := next_word(text, &count_pos)
		if !counted {
			break
		}
		words += 1
	}

	tmp: Paragraph
	init(&tmp, measure(" ", data), allocator)
	if words > 0 {
		if st := reserve_rows(&tmp, words); st != .Ok {
			return st
		}
	}

	pos := 0
	index := 0
	for {
		word, ok := next_word(text, &pos)
		if !ok {
			break
		}
		if index > 0 {
			if st := push_gap(&tmp, tmp.space, 1); st != .Ok {
				destroy(&tmp)
				return st
			}
		}
		width := measure(word, data)

		trimmed := len(word)
		for trimmed > 0 {
			r, size := utf8.decode_last_rune_in_string(word[:trimmed])
			if !is_hanging_punctuation(r) {
				break
			}
			trimmed -= size
		}
		quote_size := 0
		if r, size := utf8.decode_rune_in_string(word); is_opening_quote(r) {
			quote_size = size
		}
		char_count := utf8.rune_count_in_string(word)

		if st := push_word(&tmp, width, f64(char_count), 0); st != .Ok {
			destroy(&tmp)
			return st
		}
		row := tmp.n - 1
		if trimmed < len(word) {
			tmp.storage[row][COL_END_HANG] = rust_min(measure(word[trimmed:], data), width)
		}
		if quote_size > 0 {
			tmp.storage[row][COL_START_HANG] = rust_min(measure(word[:quote_size], data), width)
		}
		index += 1
	}

	destroy(p)
	p^ = tmp
	return .Ok
}
