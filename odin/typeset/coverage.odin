#+private
package typeset

// Which listed system fonts a document needs, and which of its characters no
// font has. The compiler itself draws an unknown character as a crossed box
// without a word, so the answer is computed here from the `cmap` tables.

import "base:runtime"
import "core:os"
import "core:unicode/utf8"

FONT_COUNT :: 3
CMAP_LIMIT :: 1 << 20
MAX_FACES :: 64
MAX_TABLES :: 256

// Order of preference. The first is the one file that the Rust version added to
// the fonts embedded in Typst; it is linked whenever present. The others are
// linked only for a character that the earlier fonts lack.
DEFAULT_FONTS := [FONT_COUNT]string {
	"/System/Library/Fonts/ヒラギノ角ゴシック W3.ttc",
	"/System/Library/Fonts/Hiragino Sans GB.ttc",
	"/System/Library/Fonts/AppleSDGothicNeo.ttc",
}

// The character maps of one font file, each the bytes of one `cmap` table.
Font_Map :: struct {
	present: bool,
	tables:  [dynamic][]u8,
}

font_map_destroy :: proc(f: ^Font_Map, a: runtime.Allocator) {
	for t in f.tables {
		delete(t, a)
	}
	delete(f.tables)
	f^ = {}
}

be16 :: proc "contextless" (b: []u8, at: int) -> (u32, bool) {
	if at < 0 || at > len(b) - 2 {
		return 0, false
	}
	return u32(b[at]) << 8 | u32(b[at + 1]), true
}

be32 :: proc "contextless" (b: []u8, at: int) -> (u32, bool) {
	if at < 0 || at > len(b) - 4 {
		return 0, false
	}
	return u32(b[at]) << 24 | u32(b[at + 1]) << 16 | u32(b[at + 2]) << 8 | u32(b[at + 3]), true
}

@(private = "file")
read_exact :: proc(file: ^os.File, buf: []u8, offset: i64) -> bool {
	done := 0
	for done < len(buf) {
		n, err := os.read_at(file, buf[done:], offset + i64(done))
		if n <= 0 || err != nil {
			return false
		}
		done += n
	}
	return true
}

// Reads the character maps of every face. A file that is absent or damaged is
// not present. oom reports a refused allocation. The result owns its tables and
// is released with font_map_destroy.
font_map_load :: proc(path: string, a: runtime.Allocator) -> (Font_Map, bool) {
	if path == "" {
		return {}, false
	}
	file, err := os.open(path)
	if err != nil {
		return {}, false
	}
	defer os.close(file)
	loading: Font_Map
	tables, merr := make([dynamic][]u8, 0, 4, a)
	if merr != nil {
		return {}, true
	}
	loading.tables = tables
	switch read_cmaps(file, &loading, a) {
	case .Read:
		loading.present = true
		return loading, false
	case .Damaged:
		font_map_destroy(&loading, a)
		return {}, false
	case .Oom:
		font_map_destroy(&loading, a)
		return {}, true
	}
	return {}, false
}

@(private = "file")
Read_Cmaps :: enum u8 {
	Read,
	Damaged,
	Oom,
}

// Appends the tables of every face of file to f, which the caller releases.
@(private = "file")
read_cmaps :: proc(file: ^os.File, f: ^Font_Map, a: runtime.Allocator) -> Read_Cmaps {
	head: [12 + 4 * MAX_FACES]u8
	if !read_exact(file, head[:12], 0) {
		return .Damaged
	}
	offsets: [MAX_FACES]u32
	faces := 1
	if string(head[:4]) == "ttcf" {
		count, _ := be32(head[:], 8)
		if count < 1 || count > MAX_FACES || !read_exact(file, head[12:12 + 4 * int(count)], 12) {
			return .Damaged
		}
		faces = int(count)
		for i in 0 ..< faces {
			offsets[i], _ = be32(head[:], 12 + 4 * i)
		}
	}
	seen: [MAX_FACES]u32
	seen_count := 0
	for face in 0 ..< faces {
		base := i64(offsets[face])
		dir: [12]u8
		if !read_exact(file, dir[:], base) {
			return .Damaged
		}
		count, _ := be16(dir[:], 4)
		if count > MAX_TABLES {
			return .Damaged
		}
		for i in 0 ..< int(count) {
			record: [16]u8
			if !read_exact(file, record[:], base + 12 + i64(i) * 16) {
				return .Damaged
			}
			if string(record[:4]) != "cmap" {
				continue
			}
			off, _ := be32(record[:], 8)
			length, _ := be32(record[:], 12)
			shared := false
			for s in seen[:seen_count] {
				shared = shared || s == off
			}
			if shared {
				continue
			}
			if length < 4 || length > CMAP_LIMIT || seen_count >= MAX_FACES {
				return .Damaged
			}
			table, terr := make([]u8, int(length), a)
			if terr != nil {
				return .Oom
			}
			if !read_exact(file, table, i64(off)) {
				delete(table, a)
				return .Damaged
			}
			if _, aerr := append(&f.tables, table); aerr != nil {
				delete(table, a)
				return .Oom
			}
			seen[seen_count] = off
			seen_count += 1
		}
	}
	return .Read if len(f.tables) > 0 else .Damaged
}

// Format 12: sorted groups of consecutive scalars.
@(private = "file")
format12_has :: proc "contextless" (t: []u8, at: int, r: u32) -> bool {
	count, ok := be32(t, at + 12)
	if !ok || u64(count) * 12 > u64(len(t)) {
		return false
	}
	lo, hi := 0, int(count)
	for lo < hi {
		mid := (lo + hi) / 2
		first, a := be32(t, at + 16 + 12 * mid)
		last, b := be32(t, at + 20 + 12 * mid)
		glyph, c := be32(t, at + 24 + 12 * mid)
		if !a || !b || !c {
			return false
		}
		switch {
		case r < first:
			hi = mid
		case r > last:
			lo = mid + 1
		case:
			return u64(glyph) + u64(r - first) != 0
		}
	}
	return false
}

// Format 4: segments of the basic plane.
@(private = "file")
format4_has :: proc "contextless" (t: []u8, at: int, r: u32) -> bool {
	if r >= 0xFFFF {
		return false
	}
	doubled, ok := be16(t, at + 6)
	if !ok {
		return false
	}
	n := int(doubled / 2)
	for k in 0 ..< n {
		end, a := be16(t, at + 14 + 2 * k)
		start, b := be16(t, at + 16 + 2 * n + 2 * k)
		if !a || !b {
			return false
		}
		if r < start || r > end {
			continue
		}
		delta, c := be16(t, at + 16 + 4 * n + 2 * k)
		range_at := at + 16 + 6 * n + 2 * k
		offset, d := be16(t, range_at)
		if !c || !d {
			return false
		}
		if offset == 0 {
			return (r + delta) & 0xFFFF != 0
		}
		glyph, e := be16(t, range_at + int(offset) + 2 * int(r - start))
		return e && glyph != 0
	}
	return false
}

// Whether one `cmap` table maps r to a glyph. Every offset is checked.
cmap_has :: proc "contextless" (t: []u8, r: rune) -> bool {
	count, ok := be16(t, 2)
	if !ok {
		return false
	}
	for j in 0 ..< int(count) {
		platform, a := be16(t, 4 + 8 * j)
		encoding, b := be16(t, 6 + 8 * j)
		offset, c := be32(t, 8 + 8 * j)
		if !a || !b || !c {
			return false
		}
		if u64(offset) >= u64(len(t)) {
			continue
		}
		at := int(offset)
		format, d := be16(t, at)
		if !d {
			continue
		}
		unicode_bmp := (platform == 3 && encoding == 1) || (platform == 0 && (encoding == 0 || encoding == 1 || encoding == 3))
		if format == 12 && format12_has(t, at, u32(r)) {
			return true
		}
		if format == 4 && unicode_bmp && format4_has(t, at, u32(r)) {
			return true
		}
	}
	return false
}

font_has :: proc "contextless" (f: ^Font_Map, r: rune) -> bool {
	for t in f.tables {
		if cmap_has(t, r) {
			return true
		}
	}
	return false
}

embedded_has :: proc "contextless" (r: rune) -> bool {
	lo, hi := 0, len(EMBEDDED_RANGES)
	for lo < hi {
		mid := (lo + hi) / 2
		switch {
		case r < EMBEDDED_RANGES[mid][0]:
			hi = mid
		case r > EMBEDDED_RANGES[mid][1]:
			lo = mid + 1
		case:
			return true
		}
	}
	return false
}

// Characters that draw nothing of their own: controls, spaces and the default
// ignorable ones.
invisible :: proc "contextless" (r: rune) -> bool {
	switch {
	case r <= 0x20, r >= 0x7F && r <= 0xA0:
		return true
	case r == 0xAD, r == 0x034F, r == 0x061C, r >= 0x115F && r <= 0x1160, r >= 0x17B4 && r <= 0x17B5:
		return true
	case r >= 0x180B && r <= 0x180F, r >= 0x200B && r <= 0x200F, r >= 0x2028 && r <= 0x202E:
		return true
	case r >= 0x2060 && r <= 0x206F, r == 0x3164, r >= 0xFE00 && r <= 0xFE0F, r == 0xFEFF, r == 0xFFA0:
		return true
	case r >= 0xFFF0 && r <= 0xFFF8, r >= 0x1BCA0 && r <= 0x1BCA3, r >= 0x1D173 && r <= 0x1D17A:
		return true
	case r >= 0xE0000 && r <= 0xE0FFF:
		return true
	}
	return false
}

// A letter of a Chinese, Japanese or Korean script.
cjk_letter :: proc "contextless" (r: rune) -> bool {
	switch {
	case r >= 0x1100 && r <= 0x11FF, r >= 0x3005 && r <= 0x3007, r >= 0x3040 && r <= 0x31FF:
		return true
	case r >= 0x3400 && r <= 0x4DBF, r >= 0x4E00 && r <= 0x9FFF, r >= 0xAC00 && r <= 0xD7AF:
		return true
	case r >= 0xF900 && r <= 0xFAFF, r >= 0xFF10 && r <= 0xFF5A, r >= 0xFF66 && r <= 0xFF9F:
		return true
	case r >= 0x20000 && r <= 0x3FFFF:
		return true
	}
	return false
}

// The next character of a source to check: a literal one or, in Typst, a
// `\u{…}` escape. at is the byte offset where it is written.
Char_Scan :: struct {
	s:       string,
	i:       int,
	escapes: bool,
}

scan_next :: proc "contextless" (sc: ^Char_Scan) -> (r: rune, at: int, ok: bool) {
	if sc.i >= len(sc.s) {
		return 0, 0, false
	}
	at = sc.i
	if sc.escapes && sc.s[at] == '\\' && at + 1 < len(sc.s) {
		if sc.s[at + 1] == 'u' && at + 2 < len(sc.s) && sc.s[at + 2] == '{' {
			value: u32
			k := at + 3
			digits: for k < len(sc.s) && k < at + 9 {
				c := sc.s[k]
				switch {
				case c >= '0' && c <= '9':
					value = value * 16 + u32(c - '0')
				case c >= 'a' && c <= 'f':
					value = value * 16 + u32(c - 'a' + 10)
				case c >= 'A' && c <= 'F':
					value = value * 16 + u32(c - 'A' + 10)
				case:
					break digits
				}
				k += 1
			}
			if k < len(sc.s) && sc.s[k] == '}' && k > at + 3 && value <= 0x10FFFF {
				sc.i = k + 1
				return rune(value), at, true
			}
		}
		// any other escape is two characters, and `\\u{…}` is not an escape
		sc.i = at + 1 + (1 if sc.s[at + 1] == '\\' else 0)
		return '\\', at, true
	}
	c, size := utf8.decode_rune_in_string(sc.s[at:])
	sc.i = at + max(size, 1)
	return c, at, true
}

Font_Choice :: struct {
	link: [FONT_COUNT]bool,
}

// Chooses the fonts to link and records the characters that none of them has.
// A letter of a CJK script that cannot be drawn because a listed file is absent
// refuses the request: it would be drawn as a box although it normally is text.
choose_fonts :: proc(
	body: string,
	escapes: bool,
	paths: [FONT_COUNT]string,
	a: runtime.Allocator,
	detail: ^Detail,
) -> (
	choice: Font_Choice,
	fail: Fail,
) {
	maps: [FONT_COUNT]Font_Map
	defer for &m in maps {
		font_map_destroy(&m, a)
	}
	missing := false
	for p, i in paths {
		oom: bool
		maps[i], oom = font_map_load(p, a)
		if oom {
			return {}, .Oom
		}
		missing = missing || !maps[i].present
	}
	choice.link[0] = maps[0].present
	sc := Char_Scan{s = body, escapes = escapes}
	for {
		r, _, ok := scan_next(&sc)
		if !ok {
			break
		}
		if r < 0x80 || invisible(r) || embedded_has(r) || font_has(&maps[0], r) {
			continue
		}
		for i in 1 ..< FONT_COUNT {
			if font_has(&maps[i], r) {
				choice.link[i] = true
				break
			}
		}
	}
	// Refusals and notices, with the fonts that will be linked.
	sc = Char_Scan{s = body, escapes = escapes}
	for {
		r, at, ok := scan_next(&sc)
		if !ok {
			break
		}
		if r < 0x80 || invisible(r) || embedded_has(r) {
			continue
		}
		covered := false
		for i in 0 ..< FONT_COUNT {
			covered = covered || (choice.link[i] && font_has(&maps[i], r))
		}
		if covered {
			continue
		}
		line, column := body_place(body, at)
		if missing && cjk_letter(r) {
			encoded, size := utf8.encode_rune(r)
			detail_refuse(detail, .Missing_Font, line, column, string(encoded[:size]))
			return choice, .Reject
		}
		detail_notice(detail, line, column, r)
	}
	return choice, .None
}
