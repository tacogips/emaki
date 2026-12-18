// Adapted from Anomaly's Rune (https://github.com/anomalyco/rune, MIT,
// Copyright Anomaly); see THIRD_PARTY_NOTICES.md.
// Installed-family catalog: one immutable publication per generation, with
// owned first-spelling entries indexed by a caseless key. A Selection is a
// copyable ticket (owner, generation, one-based entry index); read checks
// the live owner before borrowing entry bytes. Portable lookup only:
// platform enumeration lives in catalog_darwin.odin. See design.md.
package font_catalog

import "base:runtime"
import "core:unicode"
import "core:unicode/utf8"
import t "../typography"

A :: runtime.Allocator

Error :: enum u8 {
	None,
	Invalid_Data,
	Invalid_Utf8,
	Overflow,
	Out_Of_Memory,
	Native,
	Stale,
}

Selection_Kind :: enum u8 {
	System,
	Installed,
}

Overrides :: struct {
	sans, serif, mono: ^string,
}

Selection :: struct {
	owner:       rawptr,
	generation:  u64,
	index:       int, // one-based entry index; zero for System
	kind:        Selection_Kind,
	size:        f32,
	weight:      f32, // clamped to [100, 900]
	italic:      bool,
	tracking:    f32,
	line_height: f32, // raw spec value
}

Snapshot :: struct {
	ready:      bool,
	generation: u64,
	count:      int,
}

@(private)
Entry :: struct {
	name: []u8, // owned first spelling (trimmed)
	key:  []u8, // owned caseless key
}

// Catalog is a move-forbidden owner at a stable address, used from one
// thread. The zero value is dead with generation zero.
Catalog :: struct {
	generation: u64,
	ready:      bool,
	allocator:  A,
	entries:    []Entry,
	table:      []i32, // entry position plus one; zero is empty
}

@(private)
MAX_ENTRIES :: 65536
@(private)
MAX_TOTAL_BYTES :: 16 * 1024 * 1024
@(private)
MAX_NAME_BYTES :: 1024
@(private)
MAX_LIST_BYTES :: 64 * 1024
@(private)
KEY_BUF :: 8192

@(private)
finite32 :: proc "contextless" (x: f32) -> bool {
	return (transmute(u32)x & 0x7F800000) != 0x7F800000
}

@(private)
has_nul :: proc(s: string) -> bool {
	for i in 0 ..< len(s) {
		if s[i] == 0 {
			return true
		}
	}
	return false
}

@(private)
is_white_space_rune :: proc "contextless" (r: rune) -> bool {
	switch r {
	case 0x09 ..= 0x0D, 0x20, 0x85, 0xA0, 0x1680, 0x2000 ..= 0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000:
		return true
	}
	return false
}

@(private)
is_control_rune :: proc "contextless" (r: rune) -> bool {
	return r <= 0x1F || (r >= 0x7F && r <= 0x9F)
}

@(private)
trim_ws :: proc(s: string) -> string {
	lo := 0
	hi := len(s)
	for lo < hi {
		r, w := utf8.decode_rune_in_string(s[lo:hi])
		if w <= 0 || !is_white_space_rune(r) {
			break
		}
		lo += w
	}
	for hi > lo {
		r, w := utf8.decode_last_rune_in_string(s[lo:hi])
		if w <= 0 || !is_white_space_rune(r) {
			break
		}
		hi -= w
	}
	return s[lo:hi]
}

@(private)
all_control :: proc(s: string) -> bool {
	i := 0
	for i < len(s) {
		r, w := utf8.decode_rune_in_string(s[i:])
		if w <= 0 || !is_control_rune(r) {
			return false
		}
		i += w
	}
	return true
}

// Caseless key: locale-independent Unicode lowercase per scalar, with
// U+0130 expanded to i + U+0307 and both Greek sigma forms mapped to U+03C3.
// No normalization. dst may be nil to count only.
@(private)
lower_emit :: proc(s: string, dst: []u8) -> int {
	emit :: proc(dst: []u8, n: int, r: rune) -> int {
		buf, w := utf8.encode_rune(r)
		if dst != nil && n + w <= len(dst) {
			copy(dst[n:n + w], buf[:w])
		}
		return n + w
	}
	n := 0
	i := 0
	for i < len(s) {
		r, w := utf8.decode_rune_in_string(s[i:])
		if w <= 0 {
			return n
		}
		switch r {
		case 0x0130:
			n = emit(dst, n, 'i')
			n = emit(dst, n, 0x0307)
		case 0x03A3, 0x03C2:
			n = emit(dst, n, 0x03C3)
		case:
			n = emit(dst, n, unicode.to_lower(r))
		}
		i += w
	}
	return n
}

@(private)
key_equal :: proc(a, b: []u8) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

@(private)
hash_key :: proc(k: []u8) -> u64 {
	h := u64(1469598103934665603)
	for b in k {
		h ~= u64(b)
		h *= u64(1099511628211)
	}
	return h
}

// One-based position of key in the live table.
@(private)
find_by_key :: proc(c: ^Catalog, key: []u8) -> (int, bool) {
	if c == nil || len(c.table) == 0 {
		return 0, false
	}
	mask := u64(len(c.table) - 1)
	slot := int(hash_key(key) & mask)
	for _ in 0 ..< len(c.table) {
		idx := c.table[slot]
		if idx == 0 {
			return 0, false
		}
		if key_equal(c.entries[idx - 1].key, key) {
			return int(idx), true
		}
		slot = int((u64(slot) + 1) & mask)
	}
	return 0, false
}

@(private)
find_by_name :: proc(c: ^Catalog, name: string) -> (int, bool) {
	buf: [KEY_BUF]u8
	n := lower_emit(name, buf[:])
	if n > KEY_BUF {
		return 0, false
	}
	return find_by_key(c, buf[:n])
}

@(private)
release_entries :: proc(entries: []Entry, table: []i32, a: A) {
	for e in entries {
		if len(e.name) > 0 {
			_ = delete(e.name, a)
		}
		if len(e.key) > 0 {
			_ = delete(e.key, a)
		}
	}
	if len(entries) > 0 {
		_ = delete(entries, a)
	}
	if len(table) > 0 {
		_ = delete(table, a)
	}
}

// snapshot reports the live publication without borrowing any entry bytes.
snapshot :: proc(c: ^Catalog) -> Snapshot {
	if c == nil {
		return {}
	}
	if !c.ready {
		return Snapshot{generation = c.generation}
	}
	return Snapshot{ready = true, generation = c.generation, count = len(c.entries)}
}

// destroy frees the current publication, marks the catalog dead and keeps
// the generation counter. Safe on nil and repeatable.
destroy :: proc(c: ^Catalog) {
	if c == nil {
		return
	}
	generation := c.generation
	if c.ready {
		release_entries(c.entries, c.table, c.allocator)
	}
	c^ = Catalog{generation = generation}
}

// replace atomically publishes the supplied names. The first trimmed
// spelling per caseless key wins; blanks and control-only names are
// ignored. Any failure leaves the previous publication untouched.
replace :: proc(c: ^Catalog, names: []string, a: A) -> Error {
	if c == nil || a.procedure == nil {
		return .Invalid_Data
	}
	if c.generation == max(u64) {
		return .Overflow
	}
	if len(names) > MAX_ENTRIES {
		return .Overflow
	}
	total: u64
	for raw in names {
		total += u64(len(raw))
		if total > MAX_TOTAL_BYTES {
			return .Overflow
		}
	}
	survivor_names: []string
	survivor_keys: [][]u8
	if len(names) > 0 {
		var_names, err1 := make([]string, len(names), a)
		if err1 != nil {
			return .Out_Of_Memory
		}
		survivor_names = var_names
		var_keys, err2 := make([][]u8, len(names), a)
		if err2 != nil {
			_ = delete(survivor_names, a)
			return .Out_Of_Memory
		}
		survivor_keys = var_keys
	}
	cleanup_temp :: proc(survivor_keys: [][]u8, survivor_names: []string, count: int, a: A) {
		for i in 0 ..< count {
			if len(survivor_keys[i]) > 0 {
				_ = delete(survivor_keys[i], a)
			}
		}
		if len(survivor_keys) > 0 {
			_ = delete(survivor_keys, a)
		}
		if len(survivor_names) > 0 {
			_ = delete(survivor_names, a)
		}
	}
	// Index staged keys while retaining first spelling and transactional ownership.
	staged_capacity := 8
	for staged_capacity < len(names) * 2 { staged_capacity *= 2 }
	staged_table: []i32
	if len(names) > 0 {
		built, table_err := make([]i32, staged_capacity, a)
		if table_err != nil {
			cleanup_temp(survivor_keys, survivor_names, 0, a)
			return .Out_Of_Memory
		}
		staged_table = built
	}
	defer {
		if len(staged_table) > 0 { delete(staged_table, a) }
	}
	staged_mask := u64(staged_capacity - 1)
	count := 0
	for raw in names {
		if has_nul(raw) {
			cleanup_temp(survivor_keys, survivor_names, count, a)
			return .Invalid_Data
		}
		if !utf8.valid_string(raw) {
			cleanup_temp(survivor_keys, survivor_names, count, a)
			return .Invalid_Utf8
		}
		trimmed := trim_ws(raw)
		if len(trimmed) == 0 || all_control(trimmed) {
			continue
		}
		if len(trimmed) > MAX_NAME_BYTES {
			cleanup_temp(survivor_keys, survivor_names, count, a)
			return .Overflow
		}
		buf: [KEY_BUF]u8
		klen := lower_emit(trimmed, buf[:])
		if klen > KEY_BUF {
			cleanup_temp(survivor_keys, survivor_names, count, a)
			return .Overflow
		}
		slot := int(hash_key(buf[:klen]) & staged_mask)
		duplicate := false
		for staged_table[slot] != 0 {
			if key_equal(survivor_keys[int(staged_table[slot]) - 1], buf[:klen]) {
				duplicate = true
				break
			}
			slot = int((u64(slot) + 1) & staged_mask)
		}
		if duplicate {
			continue
		}
		key_buf, kerr := make([]u8, klen, a)
		if kerr != nil || len(key_buf) != klen {
			cleanup_temp(survivor_keys, survivor_names, count, a)
			return .Out_Of_Memory
		}
		copy(key_buf, buf[:klen])
		survivor_names[count] = trimmed
		survivor_keys[count] = key_buf
		staged_table[slot] = i32(count + 1)
		count += 1
	}
	// Build the exact publication; every partial allocation rolls back.
	entries: []Entry
	table: []i32
	if count > 0 {
		built, berr := make([]Entry, count, a)
		if berr != nil {
			cleanup_temp(survivor_keys, survivor_names, count, a)
			return .Out_Of_Memory
		}
		entries = built
		capacity := 8
		for capacity < count * 2 {
			capacity *= 2
		}
		built_table, terr := make([]i32, capacity, a)
		if terr != nil {
			release_entries(entries, nil, a)
			cleanup_temp(survivor_keys, survivor_names, count, a)
			return .Out_Of_Memory
		}
		table = built_table
		for i in 0 ..< count {
			spelling, serr := make([]u8, len(survivor_names[i]), a)
			if serr != nil || len(spelling) != len(survivor_names[i]) {
				release_entries(entries, table, a)
				cleanup_temp(survivor_keys, survivor_names, count, a)
				return .Out_Of_Memory
			}
			copy(spelling, survivor_names[i])
			entries[i] = Entry{name = spelling, key = survivor_keys[i]}
			survivor_keys[i] = nil
		}
		mask := u64(len(table) - 1)
		for i in 0 ..< count {
			slot := int(hash_key(entries[i].key) & mask)
			for table[slot] != 0 {
				slot = int((u64(slot) + 1) & mask)
			}
			table[slot] = i32(i + 1)
		}
	}
	cleanup_temp(survivor_keys, survivor_names, count, a)
	old_entries, old_table, old_allocator, was_ready := c.entries, c.table, c.allocator, c.ready
	c.entries, c.table, c.allocator = entries, table, a
	c.ready = true
	c.generation += 1
	if was_ready {
		release_entries(old_entries, old_table, old_allocator)
	}
	return .None
}

// lookup finds a direct (never alias-expanded) installed name. A miss is
// found=false with a zero selection and Error.None.
lookup :: proc(c: ^Catalog, name: string) -> (Selection, bool, Error) {
	if c == nil || !c.ready {
		return {}, false, .Invalid_Data
	}
	if len(name) > MAX_LIST_BYTES {
		return {}, false, .Overflow
	}
	if has_nul(name) {
		return {}, false, .Invalid_Data
	}
	if !utf8.valid_string(name) {
		return {}, false, .Invalid_Utf8
	}
	trimmed := trim_ws(name)
	if len(trimmed) == 0 || len(trimmed) > MAX_NAME_BYTES || all_control(trimmed) {
		return {}, false, .None
	}
	buf: [KEY_BUF]u8
	n := lower_emit(trimmed, buf[:])
	if n > KEY_BUF {
		return {}, false, .None
	}
	pos, found := find_by_key(c, buf[:n])
	if !found {
		return {}, false, .None
	}
	return Selection{owner = rawptr(c), generation = c.generation, index = pos, kind = .Installed}, true, .None
}

// read borrows the canonical spelling of a live ticket. System yields an
// empty string on success. Any zero, foreign or expired ticket is Stale.
read :: proc(c: ^Catalog, s: Selection) -> (string, Error) {
	if c == nil || !c.ready || s.owner != rawptr(c) || s.generation != c.generation {
		return "", .Stale
	}
	switch s.kind {
	case .System:
		if s.index != 0 {
			return "", .Stale
		}
		return "", .None
	case .Installed:
		if s.index < 1 || s.index > len(c.entries) {
			return "", .Stale
		}
		return string(c.entries[s.index - 1].name), .None
	case:
		return "", .Stale
	}
}

@(private)
SYSTEM_ALIASES :: [4]string{"system-ui", "-apple-system", "blinkmacsystemfont", ".applesystemuifont"}
@(private)
SF_ALIASES :: [4]string{"sf pro", "sf pro text", "sf pro display", "san francisco"}
@(private)
MONO_CANDIDATES :: [7]string{"SF Mono", "Menlo", "JetBrains Mono", "Monaco", "Cascadia Mono", "Consolas", "Courier New"}
@(private)
SANS_CANDIDATES :: [4]string{"Helvetica Neue", "Inter", "Arial", "Segoe UI"}
@(private)
SERIF_CANDIDATES :: [4]string{"Georgia", "New York", "Times New Roman", "Palatino"}

@(private)
selection_style :: proc(spec: t.Text_Style_Spec, clamped_weight: f32) -> Selection {
	return Selection{
		kind = .System, size = spec.size, weight = clamped_weight,
		italic = spec.italic, tracking = spec.tracking, line_height = spec.line_height,
	}
}

// resolve selects the first installed hit, generic expansion or explicit
// system stop in the active slot's family list. Only a miss advances.
resolve :: proc(c: ^Catalog, spec: t.Text_Style_Spec, overrides: Overrides, scratch: A) -> (Selection, Error) {
	if c == nil {
		return {}, .Invalid_Data
	}
	switch spec.family.kind {
	case .System, .Sans, .Serif, .Mono, .Named:
	case:
		return {}, .Invalid_Data
	}
	if !finite32(spec.size) || !(spec.size > 0) || spec.size > 4096 {
		return {}, .Invalid_Data
	}
	if !finite32(spec.weight) || !finite32(spec.tracking) || !finite32(spec.line_height) {
		return {}, .Invalid_Data
	}
	resolved_height := t.resolved_line_height(spec)
	if !finite32(resolved_height) || !(resolved_height > 0) {
		return {}, .Invalid_Data
	}
	if !c.ready {
		return {}, .Invalid_Data
	}
	clamped := min(max(spec.weight, f32(100)), f32(900))
	styled := selection_style(spec, clamped)
	styled.owner = rawptr(c)
	styled.generation = c.generation
	raw, present, status := t.family_list_for_slot(spec.family, overrides.sans, overrides.serif, overrides.mono)
	switch status {
	case .Ok:
	case .Invalid_UTF8:
		return {}, .Invalid_Utf8
	case .Overflow:
		return {}, .Overflow
	case .Allocation_Failed:
		return {}, .Out_Of_Memory
	}
	if !present {
		return styled, .None
	}
	if len(raw) > MAX_LIST_BYTES {
		return {}, .Overflow
	}
	if has_nul(raw) {
		return {}, .Invalid_Data
	}
	if scratch.procedure == nil {
		return {}, .Invalid_Data
	}
	list, list_status := t.parse_font_family_list(raw, scratch)
	switch list_status {
	case .Ok:
	case .Invalid_UTF8:
		return {}, .Invalid_Utf8
	case .Overflow:
		return {}, .Overflow
	case .Allocation_Failed:
		return {}, .Out_Of_Memory
	}
	defer t.destroy_family_list(&list)
	for token in list.names {
		trimmed := trim_ws(token)
		if len(trimmed) > MAX_NAME_BYTES {
			continue
		}
		buf: [KEY_BUF]u8
		n := lower_emit(trimmed, buf[:])
		if n > KEY_BUF {
			continue
		}
		key := string(buf[:n])
		is_system := false
		for alias in SYSTEM_ALIASES {
			if key == alias {
				is_system = true
			}
		}
		if is_system {
			return styled, .None
		}
		is_sf := false
		for alias in SF_ALIASES {
			if key == alias {
				is_sf = true
			}
		}
		if is_sf {
			if pos, found := find_by_key(c, buf[:n]); found {
				hit := styled
				hit.kind = .Installed
				hit.index = pos
				return hit, .None
			}
			return styled, .None
		}
		sans := SANS_CANDIDATES
		serif := SERIF_CANDIDATES
		mono := MONO_CANDIDATES
		candidates: []string
		if key == "sans-serif" || key == "ui-sans-serif" {
			candidates = sans[:]
		} else if key == "serif" || key == "ui-serif" {
			candidates = serif[:]
		} else if key == "monospace" || key == "ui-monospace" || key == "sf mono" {
			candidates = mono[:]
		}
		if candidates != nil {
			for candidate in candidates {
				if pos, found := find_by_name(c, candidate); found {
					hit := styled
					hit.kind = .Installed
					hit.index = pos
					return hit, .None
				}
			}
			continue
		}
		if pos, found := find_by_key(c, buf[:n]); found {
			hit := styled
			hit.kind = .Installed
			hit.index = pos
			return hit, .None
		}
	}
	return styled, .None
}
