// Typography core: style values, CSS font-family list parsing, UAX #9
// first-strong direction and single-line whitespace normalization.
//
// Reviewed via `git show` at Emaki 6937479572a8e8fa83aecd514469fa73a44d409d,
// crates/emaki-core/src/typography.rs (all four original tests included) and
// the same revision's crates/emaki-gpui/src/fonts.rs slot match. See design.md
// in this directory, AGENTS.md, ODIN-MIGRATION.md, ODIN-PARITY.md and
// THIRD_PARTY_NOTICES.md.
//
// Adapted from Anomaly's Rune (https://github.com/anomalyco/rune, MIT,
// Copyright Anomaly), rune-text (whitespace, direction, families) and
// rune-core::tok, via Emaki emaki-core::typography.
//
// Pure and stateless: no IO, UI, shaping, font queries or mutable globals.
// Odin base/core only. All style arithmetic is binary32 with one rounding per
// multiply, in the Rust operation order; no fast math, no weight clamp.
//
// Ownership. Every string argument must be readable for its length and is
// only borrowed. Family_List and Collapsed_Text own storage allocated from
// the supplied allocator, which must be live and free-capable until the
// matching destroy call; owners are move-only. Canonical text is returned
// borrowed (same pointer and length, owned = false, zero allocator, zero
// allocations). Invalid UTF-8 anywhere in a consumed string yields
// Invalid_UTF8 with zero values and no allocation.
package typography

import "base:runtime"

#assert(size_of(int) == 8, "typography assumes 64-bit int")

Status :: enum u8 {
	Ok,
	Invalid_UTF8,
	Overflow,
	Allocation_Failed,
}

Font_Kind :: enum u8 {
	System,
	Sans,
	Serif,
	Mono,
	Named,
}

Font_Slot :: struct {
	kind: Font_Kind,
	name: string,
}

Text_Style_Spec :: struct {
	size, weight:            f32,
	family:                  Font_Slot,
	line_height, tracking:   f32,
	italic:                  bool,
}

Typography_Scale :: struct {
	caption, xs, sm, body, label, section, title: Text_Style_Spec,
	heading_1, heading_2, heading_3:              Text_Style_Spec,
	mono_body, mono_caption:                      Text_Style_Spec,
}

Role :: enum u8 {
	Caption,
	Xs,
	Sm,
	Body,
	Label,
	Section,
	Title,
	Heading_1,
	Heading_2,
	Heading_3,
	Mono_Body,
	Mono_Caption,
}

Text_Direction :: enum u8 {
	Ltr,
	Rtl,
	Auto,
}

Family_List :: struct {
	names:     []string,
	allocator: runtime.Allocator,
}

Collapsed_Text :: struct {
	text:      string,
	owned:     bool,
	allocator: runtime.Allocator,
}

// ---------------------------------------------------------------------------
// Style values.

// Validates an external family name (UTF-8) and returns a Named slot that
// borrows `name`.
named_font :: proc(name: string) -> (slot: Font_Slot, status: Status) {
	if !valid_utf8(name) {
		return {}, .Invalid_UTF8
	}
	return Font_Slot{kind = .Named, name = name}, .Ok
}

// System family, +0 line height and tracking, upright.
text_style :: proc(size, weight: f32) -> Text_Style_Spec {
	return Text_Style_Spec{size = size, weight = weight}
}

with_family :: proc(style: Text_Style_Spec, family: Font_Slot) -> Text_Style_Spec {
	s := style
	s.family = family
	return s
}

mono :: proc(style: Text_Style_Spec) -> Text_Style_Spec {
	s := style
	s.family = Font_Slot{kind = .Mono}
	return s
}

serif :: proc(style: Text_Style_Spec) -> Text_Style_Spec {
	s := style
	s.family = Font_Slot{kind = .Serif}
	return s
}

italic :: proc(style: Text_Style_Spec) -> Text_Style_Spec {
	s := style
	s.italic = true
	return s
}

with_line_height :: proc(style: Text_Style_Spec, height: f32) -> Text_Style_Spec {
	s := style
	s.line_height = height
	return s
}

with_tracking :: proc(style: Text_Style_Spec, tracking: f32) -> Text_Style_Spec {
	s := style
	s.tracking = tracking
	return s
}

// The binary32 nearest to 1.35, spelled by bits so no decimal-to-f64-to-f32
// double rounding can occur.
@(private = "package")
line_ratio :: #force_inline proc "contextless" () -> f32 {
	return transmute(f32)u32(0x3FACCCCD)
}

// height if strictly positive, else size * 1.35f32.
resolved_line_height :: proc(style: Text_Style_Spec) -> f32 {
	if style.line_height > 0 {
		return style.line_height
	}
	return style.size * line_ratio()
}

// Finite factors clamp to [0.5, 4]; infinities and NaN become 1.
@(private = "package")
clamp_factor :: proc "contextless" (factor: f32) -> f32 {
	if (transmute(u32)factor & 0x7F800000) == 0x7F800000 {
		return 1
	}
	if factor < 0.5 {
		return 0.5
	}
	if factor > 4 {
		return 4
	}
	return factor
}

scaled_style :: proc(style: Text_Style_Spec, factor: f32) -> Text_Style_Spec {
	f := clamp_factor(factor)
	s := style
	s.size = style.size * f
	if style.line_height > 0 {
		s.line_height = style.line_height * f
	} else {
		s.line_height = 0
	}
	s.tracking = style.tracking * f
	return s
}

@(private = "package")
default_style :: proc "contextless" (size, weight, height: f32, kind: Font_Kind) -> Text_Style_Spec {
	return Text_Style_Spec{size = size, weight = weight, family = Font_Slot{kind = kind}, line_height = height}
}

default_scale :: proc() -> Typography_Scale {
	return Typography_Scale {
		caption = default_style(11, 400, 15, .System),
		xs = default_style(11.5, 400, 16, .System),
		sm = default_style(12, 400, 17, .System),
		body = default_style(12.5, 400, 18.5, .System),
		label = default_style(12, 500, 16, .System),
		section = default_style(11.5, 600, 16, .System),
		title = default_style(14, 600, 20, .System),
		heading_1 = default_style(22, 700, 28, .System),
		heading_2 = default_style(18, 600, 24, .System),
		heading_3 = default_style(15, 600, 21, .System),
		mono_body = default_style(12.5, 400, 18.5, .Mono),
		mono_caption = default_style(11.5, 500, 16, .Mono),
	}
}

scaled_scale :: proc(scale: Typography_Scale, factor: f32) -> Typography_Scale {
	return Typography_Scale {
		caption = scaled_style(scale.caption, factor),
		xs = scaled_style(scale.xs, factor),
		sm = scaled_style(scale.sm, factor),
		body = scaled_style(scale.body, factor),
		label = scaled_style(scale.label, factor),
		section = scaled_style(scale.section, factor),
		title = scaled_style(scale.title, factor),
		heading_1 = scaled_style(scale.heading_1, factor),
		heading_2 = scaled_style(scale.heading_2, factor),
		heading_3 = scaled_style(scale.heading_3, factor),
		mono_body = scaled_style(scale.mono_body, factor),
		mono_caption = scaled_style(scale.mono_caption, factor),
	}
}

// The family of the style for `role`. An out-of-range role yields the zero
// (System) slot.
family_for_role :: proc(scale: Typography_Scale, role: Role) -> Font_Slot {
	switch role {
	case .Caption:
		return scale.caption.family
	case .Xs:
		return scale.xs.family
	case .Sm:
		return scale.sm.family
	case .Body:
		return scale.body.family
	case .Label:
		return scale.label.family
	case .Section:
		return scale.section.family
	case .Title:
		return scale.title.family
	case .Heading_1:
		return scale.heading_1.family
	case .Heading_2:
		return scale.heading_2.family
	case .Heading_3:
		return scale.heading_3.family
	case .Mono_Body:
		return scale.mono_body.family
	case .Mono_Caption:
		return scale.mono_caption.family
	}
	return Font_Slot{}
}

// Pure selection that precedes font resolution: System is absent and empty;
// Named returns its list verbatim; Sans/Serif/Mono return the matching
// override (present even when empty) or "sans-serif", "serif", "monospace".
// Only the selected string is validated. `raw` borrows the selected bytes.
family_list_for_slot :: proc(
	slot: Font_Slot,
	sans: ^string = nil,
	serif_name: ^string = nil,
	mono_name: ^string = nil,
) -> (
	raw: string,
	present: bool,
	status: Status,
) {
	selected: string
	switch slot.kind {
	case .System:
		return "", false, .Ok
	case .Named:
		selected = slot.name
	case .Sans:
		selected = sans^ if sans != nil else "sans-serif"
	case .Serif:
		selected = serif_name^ if serif_name != nil else "serif"
	case .Mono:
		selected = mono_name^ if mono_name != nil else "monospace"
	case:
		return "", false, .Ok
	}
	if !valid_utf8(selected) {
		return "", false, .Invalid_UTF8
	}
	return selected, true, .Ok
}

// ---------------------------------------------------------------------------
// Font-family list parsing.

@(private = "package")
Parser :: struct {
	allocator: runtime.Allocator,
	cur:       []u8, // scratch fragment, capacity len(raw)
	cur_len:   int,
	keys:      []string, // lowercase keys of surviving names
	names:     []string, // surviving names (owned), same length as keys
	count:     int,
}

// Frees scratch, keys, and optionally the names; zeroes the parser.
@(private = "package")
parser_release :: proc(p: ^Parser, with_names: bool) {
	if p.cur != nil {
		_ = delete(p.cur, p.allocator)
	}
	for k in 0 ..< p.count {
		if len(p.keys[k]) > 0 {
			_ = delete(p.keys[k], p.allocator)
		}
		if with_names && len(p.names[k]) > 0 {
			_ = delete(p.names[k], p.allocator)
		}
	}
	if p.keys != nil {
		_ = delete(p.keys, p.allocator)
	}
	if p.names != nil {
		_ = delete(p.names, p.allocator)
	}
	p^ = {}
}

@(private = "package")
alloc_bytes :: proc(n: int, allocator: runtime.Allocator) -> ([]u8, Status) {
	if n < 0 {
		return nil, .Overflow
	}
	if n == 0 {
		return nil, .Ok
	}
	// A zero allocator would hand back (nil, nil); treat it as a failure.
	if allocator.procedure == nil {
		return nil, .Allocation_Failed
	}
	b, err := make([]u8, n, allocator)
	if err != nil || len(b) != n {
		return nil, .Allocation_Failed
	}
	return b, .Ok
}

// Capacity for one more row: doubling from at least 4, checked against
// max(int) bytes of strings.
@(private = "package")
grow_capacity :: proc "contextless" (cur: int) -> (int, bool) {
	max_rows := max(int) / size_of(string)
	if cur < 0 || cur >= max_rows {
		return 0, false
	}
	c := max_rows if cur > max_rows / 2 else cur * 2
	if c < 4 {
		c = 4
	}
	return c, true
}

@(private = "package")
parser_grow :: proc(p: ^Parser) -> Status {
	cap_new, ok := grow_capacity(len(p.keys))
	if !ok {
		return .Overflow
	}
	if p.allocator.procedure == nil {
		return .Allocation_Failed
	}
	keys, err1 := make([]string, cap_new, p.allocator)
	if err1 != nil || len(keys) != cap_new {
		return .Allocation_Failed
	}
	names, err2 := make([]string, cap_new, p.allocator)
	if err2 != nil || len(names) != cap_new {
		_ = delete(keys, p.allocator)
		return .Allocation_Failed
	}
	copy(keys, p.keys[:p.count])
	copy(names, p.names[:p.count])
	if p.keys != nil {
		_ = delete(p.keys, p.allocator)
	}
	if p.names != nil {
		_ = delete(p.names, p.allocator)
	}
	p.keys = keys
	p.names = names
	return .Ok
}

// trim_ws trims Unicode White_Space at both ends of valid UTF-8.
@(private = "package")
trim_ws :: proc "contextless" (s: string) -> string {
	lo := 0
	hi := len(s)
	for lo < hi {
		r, w := decode(s, lo)
		if w == 0 || !is_white_space(r) {
			break
		}
		lo += w
	}
	for hi > lo {
		start := rune_start(s, hi)
		r, _ := decode(s, start)
		if !is_white_space(r) {
			break
		}
		hi = start
	}
	return s[lo:hi]
}

// trim_quotes strips every contiguous ASCII single or double quote at both ends.
@(private = "package")
trim_quotes :: proc "contextless" (s: string) -> string {
	lo := 0
	hi := len(s)
	for lo < hi && (s[lo] == '"' || s[lo] == '\'') {
		lo += 1
	}
	for hi > lo && (s[hi - 1] == '"' || s[hi - 1] == '\'') {
		hi -= 1
	}
	return s[lo:hi]
}

@(private = "package")
all_control :: proc "contextless" (s: string) -> bool {
	i := 0
	for i < len(s) {
		r, w := decode(s, i)
		if w == 0 || !is_control(r) {
			return false
		}
		i += w
	}
	return true
}

// Flushes the current fragment: trim, unquote, trim, drop empty/all-control,
// dedup by lowercase key keeping the first spelling. Clears the fragment.
@(private = "package")
parser_flush :: proc(p: ^Parser) -> Status {
	defer p.cur_len = 0
	frag := string(p.cur[:p.cur_len])
	trimmed := trim_ws(trim_quotes(trim_ws(frag)))
	if len(trimmed) == 0 || all_control(trimmed) {
		return .Ok
	}
	// Lowercasing can grow a name by at most 3/2 (U+0130, U+023A, U+023E), so
	// halving max(int) keeps every count representable.
	if len(trimmed) > max(int) / 2 {
		return .Overflow
	}
	key_len := lower_emit(trimmed, nil)
	key_buf, st := alloc_bytes(key_len, p.allocator)
	if st != .Ok {
		return st
	}
	_ = lower_emit(trimmed, key_buf)
	key := string(key_buf)
	for k in 0 ..< p.count {
		if p.keys[k] == key {
			_ = delete(key_buf, p.allocator)
			return .Ok
		}
	}
	if p.count == len(p.keys) {
		if gst := parser_grow(p); gst != .Ok {
			_ = delete(key_buf, p.allocator)
			return gst
		}
	}
	name_buf, nst := alloc_bytes(len(trimmed), p.allocator)
	if nst != .Ok {
		_ = delete(key_buf, p.allocator)
		return nst
	}
	copy(name_buf, trimmed)
	p.keys[p.count] = key
	p.names[p.count] = string(name_buf)
	p.count += 1
	return .Ok
}

// Parses a CSS font-family list into ordered, trimmed, unquoted names,
// deduplicated by Rust lowercase. The result owns every string and the slice
// independently of `raw`; release it with destroy_family_list.
parse_font_family_list :: proc(raw: string, allocator := context.allocator) -> (list: Family_List, status: Status) {
	if !valid_utf8(raw) {
		return {}, .Invalid_UTF8
	}
	p := Parser {
		allocator = allocator,
	}
	if len(raw) > 0 {
		scratch, st := alloc_bytes(len(raw), allocator)
		if st != .Ok {
			return {}, st
		}
		p.cur = scratch
	}
	quote: rune = 0
	i := 0
	for i < len(raw) {
		r, w := decode(raw, i)
		if w == 0 {
			parser_release(&p, true)
			return {}, .Invalid_UTF8
		}
		keep := true
		if quote != 0 {
			if r == quote {
				quote = 0
				keep = false
			}
		} else if r == '"' || r == '\'' {
			quote = r
			keep = false
		} else if r == ',' {
			keep = false
			if st := parser_flush(&p); st != .Ok {
				parser_release(&p, true)
				return {}, st
			}
		}
		if keep {
			copy(p.cur[p.cur_len:p.cur_len + w], raw[i:i + w])
			p.cur_len += w
		}
		i += w
	}
	if st := parser_flush(&p); st != .Ok {
		parser_release(&p, true)
		return {}, st
	}
	result: []string
	if p.count > 0 {
		out, err := make([]string, p.count, allocator)
		if err != nil {
			parser_release(&p, true)
			return {}, .Allocation_Failed
		}
		copy(out, p.names[:p.count])
		result = out
	}
	parser_release(&p, false)
	return Family_List{names = result, allocator = allocator}, .Ok
}

// lower_key trims Unicode White_Space from one family name and returns the
// trimmed view (borrowing `name`) with its Rust str::to_lowercase key. The key
// is owned by `allocator` and empty when the trimmed name is empty. Nothing is
// split, unquoted or filtered.
lower_key :: proc(name: string, allocator := context.allocator) -> (trimmed: string, key: string, status: Status) {
	if !valid_utf8(name) {
		return "", "", .Invalid_UTF8
	}
	trimmed = trim_ws(name)
	if len(trimmed) == 0 {
		return trimmed, "", .Ok
	}
	// Lowercasing grows a name by at most 3/2, so halving max(int) is safe.
	if len(trimmed) > max(int) / 2 {
		return "", "", .Overflow
	}
	count := lower_emit(trimmed, nil)
	buf, st := alloc_bytes(count, allocator)
	if st != .Ok {
		return "", "", st
	}
	_ = lower_emit(trimmed, buf)
	return trimmed, string(buf), .Ok
}

// Frees the names and the slice with the recorded allocator, then zeroes the
// record. Safe on zero or already destroyed records.
destroy_family_list :: proc(list: ^Family_List) {
	if list == nil {
		return
	}
	for name in list.names {
		if len(name) > 0 {
			_ = delete(name, list.allocator)
		}
	}
	if len(list.names) > 0 {
		_ = delete(list.names, list.allocator)
	}
	list^ = {}
}

// ---------------------------------------------------------------------------
// First-strong direction.

// UAX #9 P2/P3 first strong scalar outside isolates in the first paragraph.
// The whole string is validated before any answer. `found` is false for none
// (direction is then Ltr).
first_strong_direction :: proc(text: string) -> (direction: Text_Direction, found: bool, status: Status) {
	if !valid_utf8(text) {
		return .Ltr, false, .Invalid_UTF8
	}
	depth := 0 // unmatched openers in the consumed prefix, <= consumed bytes
	i := 0
	for i < len(text) {
		r, w := decode(text, i)
		if w == 0 {
			return .Ltr, false, .Invalid_UTF8
		}
		i += w
		switch r {
		case 0x2066, 0x2067, 0x2068:
			depth += 1
		case 0x2069:
			if depth > 0 {
				depth -= 1
			}
		case:
			if depth > 0 {
				continue
			}
			switch r {
			case 0x0A, 0x0D, 0x85, 0x2029:
				return .Ltr, false, .Ok
			}
			if is_strong_rtl(r) {
				return .Rtl, true, .Ok
			}
			if is_alphabetic(r) {
				return .Ltr, true, .Ok
			}
		}
	}
	return .Ltr, false, .Ok
}

// Same as first_strong_direction (Ltr with found = false when none).
direction_of :: proc(text: string) -> (direction: Text_Direction, found: bool, status: Status) {
	return first_strong_direction(text)
}

is_rtl :: proc(direction: Text_Direction) -> bool {
	return direction == .Rtl
}

// ---------------------------------------------------------------------------
// Whitespace normalization.

@(private = "package")
is_ascii_ws :: #force_inline proc "contextless" (b: u8) -> bool {
	return b == ' ' || (b >= 0x09 && b <= 0x0D)
}

// Canonical test on text already validated; `ascii` selects the byte path.
@(private = "package")
canonical_valid :: proc "contextless" (text: string, ascii: bool) -> bool {
	n := len(text)
	if n == 0 {
		return true
	}
	if ascii {
		if is_ascii_ws(text[0]) || is_ascii_ws(text[n - 1]) {
			return false
		}
		prev_space := false
		for k in 0 ..< n {
			b := text[k]
			if b == ' ' {
				if prev_space {
					return false
				}
				prev_space = true
			} else if is_ascii_ws(b) {
				return false
			} else {
				prev_space = false
			}
		}
		return true
	}
	first, w := decode(text, 0)
	i := w
	prev_space := false
	if is_collapsible(first) {
		if first != ' ' || i >= n {
			return false
		}
		second, w2 := decode(text, i)
		if is_collapsible(second) || !is_combining_mark(second) {
			return false
		}
		i += w2
	}
	for i < n {
		c, cw := decode(text, i)
		if is_collapsible(c) {
			if c != ' ' || prev_space {
				return false
			}
			prev_space = true
		} else {
			prev_space = false
		}
		i += cw
	}
	return !prev_space
}

// True when `text` is already canonical (a fixed point of collapse), so
// callers can borrow it. Invalid UTF-8 gives (false, Invalid_UTF8).
is_whitespace_collapsed :: proc(text: string) -> (collapsed: bool, status: Status) {
	valid, ascii := scan_utf8(text)
	if !valid {
		return false, .Invalid_UTF8
	}
	return canonical_valid(text, ascii), .Ok
}

// Writes (or, for nil `dst`, counts) the normalized form of valid UTF-8
// `text` and returns its byte length, which never exceeds len(text).
@(private = "package")
collapse_emit :: proc "contextless" (text: string, dst: []u8) -> int {
	out := 0
	pending := false
	last_base := false
	i := 0
	for i < len(text) {
		c, w := decode(text, i)
		if w == 0 {
			return out
		}
		if is_collapsible(c) {
			pending = true
			last_base = is_space_base(c)
		} else {
			if pending && (out > 0 || (last_base && is_combining_mark(c))) {
				if dst != nil {
					dst[out] = ' '
				}
				out += 1
			}
			pending = false
			if dst != nil {
				copy(dst[out:out + w], text[i:i + w])
			}
			out += w
		}
		i += w
	}
	return out
}

// Collapses runs of collapsible whitespace to one ASCII space and trims,
// borrowing `text` unchanged (owned = false) when already canonical.
// Changed text (even empty) is owned with `allocator`; destroy it with
// destroy_collapsed_text.
collapse_whitespace :: proc(text: string, allocator := context.allocator) -> (result: Collapsed_Text, status: Status) {
	valid, ascii := scan_utf8(text)
	if !valid {
		return {}, .Invalid_UTF8
	}
	if canonical_valid(text, ascii) {
		return Collapsed_Text{text = text}, .Ok
	}
	n := collapse_emit(text, nil)
	buf, st := alloc_bytes(n, allocator)
	if st != .Ok {
		return {}, st
	}
	_ = collapse_emit(text, buf)
	return Collapsed_Text{text = string(buf), owned = true, allocator = allocator}, .Ok
}

// Frees owned text with its recorded allocator and zeroes the record.
destroy_collapsed_text :: proc(result: ^Collapsed_Text) {
	if result == nil {
		return
	}
	if result.owned && len(result.text) > 0 {
		_ = delete(result.text, result.allocator)
	}
	result^ = {}
}

// Move-style counterpart: `text` must be an exclusive exact-length allocation
// from `allocator` (or empty). Canonical input is untouched. Otherwise the
// replacement is built first, then the old allocation is freed and `text`
// updated; on error `text` is unchanged. The caller frees the final nonempty
// string once.
collapse_whitespace_owned :: proc(text: ^string, allocator := context.allocator) -> Status {
	if text == nil {
		return .Ok
	}
	valid, ascii := scan_utf8(text^)
	if !valid {
		return .Invalid_UTF8
	}
	if canonical_valid(text^, ascii) {
		return .Ok
	}
	n := collapse_emit(text^, nil)
	buf, st := alloc_bytes(n, allocator)
	if st != .Ok {
		return st
	}
	_ = collapse_emit(text^, buf)
	if len(text^) > 0 {
		_ = delete(text^, allocator)
	}
	text^ = string(buf)
	return .Ok
}
