#+build darwin
package file_editor

import df "../document_file"

// Whether two entry names would be one entry of a directory, decided from the names alone. It is
// used only when neither entry exists. Names are compared after canonical decomposition, and after
// full case folding on a volume that ignores case.

// A name is at most MAX_NAME_BYTES, so its folded and decomposed form fits with room to spare.
@(private = "file")
NAME_KEY_RUNES :: 4 * df.MAX_NAME_BYTES

@(private = "file")
Key :: struct {
	runes:    [NAME_KEY_RUNES]rune,
	count:    int,
	overflow: bool,
}

// Too long to compare counts as equivalent: the caller refuses what it cannot tell apart.
@(private)
names_equivalent :: proc(a, b: string, fold_case: bool) -> bool {
	ka, kb: Key
	name_key(&ka, a, fold_case)
	name_key(&kb, b, fold_case)
	if ka.overflow || kb.overflow {
		return true
	}
	if ka.count != kb.count {
		return false
	}
	for i in 0 ..< ka.count {
		if ka.runes[i] != kb.runes[i] {
			return false
		}
	}
	return true
}

@(private = "file")
name_key :: proc(key: ^Key, name: string, fold_case: bool) {
	plain: Key
	for r in name {
		key_decompose(&plain, r)
	}
	key_order(&plain)
	if !fold_case {
		key^ = plain
		return
	}
	for r in plain.runes[:plain.count] {
		if to, ok := name_lookup(name_folds[:], r); ok {
			for f in to {
				if f == 0 {break}
				key_decompose(key, f)
			}
		} else {
			key_decompose(key, r)
		}
	}
	key.overflow |= plain.overflow
	key_order(key)
}

@(private = "file")
key_push :: proc(key: ^Key, r: rune) {
	if key.count == len(key.runes) {
		key.overflow = true
		return
	}
	key.runes[key.count] = r
	key.count += 1
}

@(private = "file")
key_decompose :: proc(key: ^Key, r: rune) {
	// Hangul syllables split into their jamo by arithmetic.
	if r >= 0xAC00 && r <= 0xD7A3 {
		s := r - 0xAC00
		key_push(key, 0x1100 + s / 588)
		key_push(key, 0x1161 + (s % 588) / 28)
		if s % 28 != 0 {
			key_push(key, 0x11A7 + s % 28)
		}
		return
	}
	if to, ok := name_lookup(name_decompositions[:], r); ok {
		for d in to {
			if d == 0 {break}
			key_push(key, d)
		}
		return
	}
	key_push(key, r)
}

// Canonical ordering: combining marks sort by class, stably, and never pass a starter.
@(private = "file")
key_order :: proc(key: ^Key) {
	for i in 1 ..< key.count {
		r := key.runes[i]
		class := combining_class(r)
		if class == 0 {continue}
		j := i
		for j > 0 && combining_class(key.runes[j - 1]) > class {
			key.runes[j] = key.runes[j - 1]
			j -= 1
		}
		key.runes[j] = r
	}
}

@(private = "file")
name_lookup :: proc(table: []Name_Map, r: rune) -> (to: [4]rune, ok: bool) {
	lo, hi := 0, len(table)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		switch {
		case table[mid].from < r:
			lo = mid + 1
		case table[mid].from > r:
			hi = mid
		case:
			return table[mid].to, true
		}
	}
	return {}, false
}

@(private = "file")
combining_class :: proc(r: rune) -> u8 {
	lo, hi := 0, len(name_classes)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		switch {
		case name_classes[mid].hi < r:
			lo = mid + 1
		case name_classes[mid].lo > r:
			hi = mid
		case:
			return name_classes[mid].class
		}
	}
	return 0
}
