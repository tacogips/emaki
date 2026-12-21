package font_catalog

// Pure font family catalog and list resolution ported from the pinned GPUI
// fonts.rs (see design.md). A catalog is an immutable, move-only snapshot of
// installed family names indexed by Rust lowercase. Nothing here touches
// CoreText, windows or global state. Callers own every returned string.

import "base:runtime"
import "core:slice"
import t "../typography"

Status :: enum u8 {
	Ok,
	Invalid_UTF8,
	Overflow,
	Allocation_Failed,
	Invalid_Color,
}

// Catalog owns `keys` (unique lowercase, sorted bytewise) and `names` (the
// first trimmed spelling of each key). The zero value is an empty catalog.
Catalog :: struct {
	keys:      []string,
	names:     []string,
	allocator: runtime.Allocator,
}

// Choice is one list decision. When `system` is set `family` is empty and the
// platform system face applies. `family` is owned by `allocator`.
Choice :: struct {
	system:    bool,
	family:    string,
	allocator: runtime.Allocator,
}

// Style is the font part of a text style after resolution. `weight` is clamped
// to [100, 900] (NaN preserved). Size, tracking, line height and italic are
// copied unchanged.
Style :: struct {
	system:      bool,
	family:      string,
	weight:      f32,
	italic:      bool,
	size:        f32,
	tracking:    f32,
	line_height: f32,
	allocator:   runtime.Allocator,
}

@(private = "file")
Entry :: struct {
	key, name: string,
	ordinal:   int,
}

@(private = "file")
entry_less :: proc(a, b: Entry) -> bool {
	if a.key != b.key {
		return a.key < b.key
	}
	return a.ordinal < b.ordinal
}

@(private = "file")
from_t :: proc(status: t.Status) -> Status {
	switch status {
	case .Ok:
		return .Ok
	case .Invalid_UTF8:
		return .Invalid_UTF8
	case .Overflow:
		return .Overflow
	case .Allocation_Failed:
		return .Allocation_Failed
	}
	return .Allocation_Failed
}

@(private = "file")
clone_text :: proc(text: string, allocator: runtime.Allocator) -> (string, bool) {
	if len(text) == 0 {
		return "", true
	}
	if allocator.procedure == nil {
		return "", false
	}
	buf, err := make([]u8, len(text), allocator)
	if err != nil || len(buf) != len(text) {
		return "", false
	}
	copy(buf, text)
	return string(buf), true
}

@(private = "file")
free_text :: proc(text: string, allocator: runtime.Allocator) {
	if len(text) > 0 {
		_ = delete(text, allocator)
	}
}

// from_names builds a catalog from installed family names in provider order.
// Every name is borrowed only during the call. On failure nothing is retained.
from_names :: proc(names: []string, allocator := context.allocator) -> (catalog: Catalog, status: Status) {
	if len(names) == 0 {
		return Catalog{allocator = allocator}, .Ok
	}
	if allocator.procedure == nil {
		return {}, .Allocation_Failed
	}
	if len(names) > max(int) / size_of(Entry) {
		return {}, .Overflow
	}
	entries, entries_err := make([]Entry, len(names), allocator)
	if entries_err != nil {
		return {}, .Allocation_Failed
	}
	used := 0
	// Entry names borrow the caller's input, so only keys are owned here.
	release_entries :: proc(table: []Entry, owned_count: int, owner: runtime.Allocator) {
		for i in 0 ..< owned_count {
			free_text(table[i].key, owner)
		}
		_ = delete(table, owner)
	}
	for name, ordinal in names {
		trimmed, key, st := t.lower_key(name, allocator)
		if st != .Ok {
			release_entries(entries, used, allocator)
			return {}, from_t(st)
		}
		if len(trimmed) == 0 {
			continue
		}
		entries[used] = Entry{key = key, name = trimmed, ordinal = ordinal}
		used += 1
	}
	slice.sort_by(entries[:used], entry_less)
	// Compact: the first entry of each key group wins. Duplicate keys are freed.
	kept := 0
	for i in 0 ..< used {
		if kept > 0 && entries[kept - 1].key == entries[i].key {
			free_text(entries[i].key, allocator)
			continue
		}
		entries[kept] = entries[i]
		kept += 1
	}
	// Entry names still borrow the input, so clone only the survivors.
	keys, keys_err := make([]string, kept, allocator)
	if keys_err != nil {
		release_entries(entries, kept, allocator)
		return {}, .Allocation_Failed
	}
	owned, owned_err := make([]string, kept, allocator)
	if owned_err != nil {
		_ = delete(keys, allocator)
		release_entries(entries, kept, allocator)
		return {}, .Allocation_Failed
	}
	for i in 0 ..< kept {
		cloned, ok := clone_text(entries[i].name, allocator)
		if !ok {
			for j in 0 ..< i {
				free_text(owned[j], allocator)
			}
			_ = delete(owned, allocator)
			_ = delete(keys, allocator)
			release_entries(entries, kept, allocator)
			return {}, .Allocation_Failed
		}
		owned[i] = cloned
		keys[i] = entries[i].key
	}
	// The scratch table gives its keys to the catalog and keeps no name copies.
	_ = delete(entries, allocator)
	return Catalog{keys = keys, names = owned, allocator = allocator}, .Ok
}

// replace stages a new catalog and swaps it in. The old catalog is released
// only after the new one exists, so a failure leaves `catalog` untouched.
replace :: proc(catalog: ^Catalog, names: []string, allocator := context.allocator) -> Status {
	if catalog == nil {
		return .Allocation_Failed
	}
	staged, status := from_names(names, allocator)
	if status != .Ok {
		return status
	}
	old := catalog^
	catalog^ = staged
	destroy(&old)
	return .Ok
}

// destroy releases every owned byte. It is safe on zero and destroyed values.
destroy :: proc(catalog: ^Catalog) {
	if catalog == nil {
		return
	}
	for key in catalog.keys {
		free_text(key, catalog.allocator)
	}
	for name in catalog.names {
		free_text(name, catalog.allocator)
	}
	if len(catalog.keys) > 0 {
		_ = delete(catalog.keys, catalog.allocator)
	}
	if len(catalog.names) > 0 {
		_ = delete(catalog.names, catalog.allocator)
	}
	catalog^ = {}
}

// count is the number of distinct lowercase keys.
count :: proc(catalog: ^Catalog) -> int {
	if catalog == nil {
		return 0
	}
	return len(catalog.keys)
}

@(private = "file")
find_key :: proc(catalog: ^Catalog, key: string) -> (int, bool) {
	lo, hi := 0, len(catalog.keys)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if catalog.keys[mid] < key {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	if lo < len(catalog.keys) && catalog.keys[lo] == key {
		return lo, true
	}
	return 0, false
}

// lookup finds an installed family case-insensitively after trimming Unicode
// White_Space. A hit borrows the catalog until destroy. A blank name or a nil
// catalog is a miss. Generic and system aliases get no special treatment.
lookup :: proc(catalog: ^Catalog, name: string, scratch := context.allocator) -> (canonical: string, found: bool, status: Status) {
	trimmed, key, st := t.lower_key(name, scratch)
	if st != .Ok {
		return "", false, from_t(st)
	}
	defer free_text(key, scratch)
	if len(trimmed) == 0 || catalog == nil {
		return "", false, .Ok
	}
	index, hit := find_key(catalog, key)
	if !hit {
		return "", false, .Ok
	}
	return catalog.names[index], true, .Ok
}

@(private = "file")
SANS_CHAIN := [?]string{"helvetica neue", "inter", "arial", "segoe ui"}
@(private = "file")
SERIF_CHAIN := [?]string{"georgia", "new york", "times new roman", "palatino"}
@(private = "file")
MONO_CHAIN := [?]string{"sf mono", "menlo", "jetbrains mono", "monaco", "cascadia mono", "consolas", "courier new"}

@(private = "file")
first_installed :: proc(catalog: ^Catalog, chain: []string) -> (string, bool) {
	for key in chain {
		if index, hit := find_key(catalog, key); hit {
			return catalog.names[index], true
		}
	}
	return "", false
}

@(private = "file")
Verdict :: enum u8 {
	Continue,
	System,
	Installed,
}

// decide applies the ordered rows of the design table to one lowercase key.
@(private = "file")
decide :: proc(catalog: ^Catalog, key: string) -> (verdict: Verdict, family: string) {
	switch key {
	case "system-ui", "-apple-system", "blinkmacsystemfont", ".applesystemuifont":
		return .System, ""
	case "sans-serif", "ui-sans-serif":
		if name, ok := first_installed(catalog, SANS_CHAIN[:]); ok {
			return .Installed, name
		}
		return .Continue, ""
	case "serif", "ui-serif":
		if name, ok := first_installed(catalog, SERIF_CHAIN[:]); ok {
			return .Installed, name
		}
		return .Continue, ""
	case "monospace", "ui-monospace", "sf mono":
		if name, ok := first_installed(catalog, MONO_CHAIN[:]); ok {
			return .Installed, name
		}
		return .Continue, ""
	}
	if index, hit := find_key(catalog, key); hit {
		return .Installed, catalog.names[index]
	}
	switch key {
	case "sf pro", "sf pro text", "sf pro display", "san francisco":
		return .System, ""
	}
	return .Continue, ""
}

// resolve_list resolves a CSS family list. The first decisive token wins and a
// later token never overrides it. With a nil catalog the first parsed literal
// is taken without any alias treatment. No tokens or exhaustion select the
// system face. The returned family is owned by `allocator`.
resolve_list :: proc(catalog: ^Catalog, raw: string, allocator := context.allocator) -> (choice: Choice, status: Status) {
	list, pst := t.parse_font_family_list(raw, allocator)
	if pst != .Ok {
		return {}, from_t(pst)
	}
	defer t.destroy_family_list(&list)
	choice.allocator = allocator
	if catalog == nil {
		if len(list.names) == 0 {
			choice.system = true
			return choice, .Ok
		}
		cloned, ok := clone_text(list.names[0], allocator)
		if !ok {
			return {}, .Allocation_Failed
		}
		choice.family = cloned
		return choice, .Ok
	}
	for name in list.names {
		_, key, kst := t.lower_key(name, allocator)
		if kst != .Ok {
			return {}, from_t(kst)
		}
		verdict, family := decide(catalog, key)
		free_text(key, allocator)
		switch verdict {
		case .System:
			choice.system = true
			return choice, .Ok
		case .Installed:
			cloned, ok := clone_text(family, allocator)
			if !ok {
				return {}, .Allocation_Failed
			}
			choice.family = cloned
			return choice, .Ok
		case .Continue:
		}
	}
	choice.system = true
	return choice, .Ok
}

choice_destroy :: proc(choice: ^Choice) {
	if choice == nil {
		return
	}
	free_text(choice.family, choice.allocator)
	choice^ = {}
}

// clamp_weight saturates infinities into [100, 900] and preserves NaN.
clamp_weight :: proc "contextless" (weight: f32) -> f32 {
	if weight != weight {
		return weight
	}
	if weight < 100 {
		return 100
	}
	if weight > 900 {
		return 900
	}
	return weight
}

// resolve_style is the Odin form of to_gpui_font. Only the selected slot list
// is validated, so an invalid unused default cannot affect a valid choice.
resolve_style :: proc(
	catalog: ^Catalog,
	spec: t.Text_Style_Spec,
	sans: ^string = nil,
	serif_name: ^string = nil,
	mono_name: ^string = nil,
	allocator := context.allocator,
) -> (
	style: Style,
	status: Status,
) {
	raw, present, tst := t.family_list_for_slot(spec.family, sans, serif_name, mono_name)
	if tst != .Ok {
		return {}, from_t(tst)
	}
	style = Style {
		weight      = clamp_weight(spec.weight),
		italic      = spec.italic,
		size        = spec.size,
		tracking    = spec.tracking,
		line_height = spec.line_height,
		allocator   = allocator,
	}
	if !present {
		style.system = true
		return style, .Ok
	}
	choice, st := resolve_list(catalog, raw, allocator)
	if st != .Ok {
		return {}, st
	}
	style.system = choice.system
	style.family = choice.family
	return style, .Ok
}

style_destroy :: proc(style: ^Style) {
	if style == nil {
		return
	}
	free_text(style.family, style.allocator)
	style^ = {}
}
