#+private
package typeset

// Full PNG validation with a private bounded inflate. A page is accepted only
// when the signature, chunk lengths and order, CRCs, IHDR, color format,
// zlib framing, deflate stream, Adler-32, row filters and the terminal IEND
// all check out and nothing follows IEND. The decode output size is fixed by
// the header, so a stream that is shorter or longer than the image is invalid.
// Non-interlaced gray, RGB and their alpha forms at 8 or 16 bits and indexed
// color at 1, 2, 4 or 8 bits are accepted, with PLTE and tRNS checked.

import "base:runtime"

Png_Error :: enum {
	None,
	Truncated,
	Bad_Signature,
	Bad_Chunk,
	Bad_CRC,
	Bad_Header,
	Unsupported,
	Bad_Stream,
	Bad_Checksum,
	Bad_Filter,
	Trailing,
	Bad_Palette, // an indexed pixel names no PLTE entry
	Limit,
	Oom,
}

Png_Info :: struct {
	width, height: u32,
	channels:      int, // samples per pixel
	depth:         u8, // bits per sample
	ctype:         u8,
	colors:        int, // PLTE entries, zero without one
	palette:       [256][4]u8, // RGBA with tRNS alpha applied
	keyed:         bool, // gray or RGB tRNS names one transparent color
	key:           [3]u16,
}

@(private = "file")
SIGNATURE := [8]u8{0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A}

crc_table :: proc "contextless" () -> (t: [256]u32) {
	for n in 0 ..< 256 {
		c := u32(n)
		for _ in 0 ..< 8 {
			if c & 1 != 0 {
				c = 0xEDB88320 ~ (c >> 1)
			} else {
				c >>= 1
			}
		}
		t[n] = c
	}
	return
}

crc32 :: proc "contextless" (t: ^[256]u32, data: []u8, seed: u32 = 0) -> u32 {
	c := seed ~ 0xFFFFFFFF
	for b in data {
		c = t[(c ~ u32(b)) & 0xFF] ~ (c >> 8)
	}
	return c ~ 0xFFFFFFFF
}

adler32 :: proc "contextless" (data: []u8) -> u32 {
	a, b := u32(1), u32(0)
	for x in data {
		a = (a + u32(x)) % 65521
		b = (b + a) % 65521
	}
	return b << 16 | a
}

@(private = "file")
be32 :: proc "contextless" (b: []u8) -> u32 {
	return u32(b[0]) << 24 | u32(b[1]) << 16 | u32(b[2]) << 8 | u32(b[3])
}

// ---------------------------------------------------------------------------
// Inflate (RFC 1951) writing into a buffer of exact expected size.

@(private = "file")
Huff :: struct {
	count:  [16]u16,
	symbol: [288]u16,
}

@(private = "file")
Inf :: struct {
	in_:    []u8,
	pos:    int,
	bitbuf: u32,
	bitcnt: u32,
	out:    []u8,
	outpos: int,
}

@(private = "file")
get_bits :: proc "contextless" (s: ^Inf, need: u32) -> (v: u32, ok: bool) {
	val := s.bitbuf
	for s.bitcnt < need {
		if s.pos >= len(s.in_) {
			return 0, false
		}
		val |= u32(s.in_[s.pos]) << s.bitcnt
		s.pos += 1
		s.bitcnt += 8
	}
	s.bitbuf = val >> need
	s.bitcnt -= need
	return val & ((u32(1) << need) - 1), true
}

@(private = "file")
build :: proc "contextless" (h: ^Huff, lengths: []u16) -> bool {
	h.count = {}
	for l in lengths {
		h.count[l] += 1
	}
	if int(h.count[0]) == len(lengths) {
		return true
	}
	left := 1
	for l in 1 ..= 15 {
		left <<= 1
		left -= int(h.count[l])
		if left < 0 {
			return false
		}
	}
	offs: [16]u16
	for l in 1 ..< 15 {
		offs[l + 1] = offs[l] + h.count[l]
	}
	for l, sym in lengths {
		if l != 0 {
			h.symbol[offs[l]] = u16(sym)
			offs[l] += 1
		}
	}
	used := len(lengths) - int(h.count[0])
	return left == 0 || used == 1
}

@(private = "file")
decode_sym :: proc "contextless" (s: ^Inf, h: ^Huff) -> (sym: int, ok: bool) {
	code, first, index := 0, 0, 0
	for l in 1 ..= 15 {
		b, bok := get_bits(s, 1)
		if !bok {
			return 0, false
		}
		code |= int(b)
		count := int(h.count[l])
		if code - count < first {
			return int(h.symbol[index + (code - first)]), true
		}
		index += count
		first += count
		first <<= 1
		code <<= 1
	}
	return 0, false
}

@(private = "file")
LBASE := [29]u16{3, 4, 5, 6, 7, 8, 9, 10, 11, 13, 15, 17, 19, 23, 27, 31, 35, 43, 51, 59, 67, 83, 99, 115, 131, 163, 195, 227, 258}
@(private = "file")
LEXT := [29]u8{0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, 5, 5, 5, 0}
@(private = "file")
DBASE := [30]u16{1, 2, 3, 4, 5, 7, 9, 13, 17, 25, 33, 49, 65, 97, 129, 193, 257, 385, 513, 769, 1025, 1537, 2049, 3073, 4097, 6145, 8193, 12289, 16385, 24577}
@(private = "file")
DEXT := [30]u8{0, 0, 0, 0, 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6, 7, 7, 8, 8, 9, 9, 10, 10, 11, 11, 12, 12, 13, 13}
@(private = "file")
ORDER := [19]u8{16, 17, 18, 0, 8, 7, 9, 6, 10, 5, 11, 4, 12, 3, 13, 2, 14, 1, 15}

@(private = "file")
inflate_codes :: proc "contextless" (s: ^Inf, lit, dist: ^Huff) -> bool {
	for {
		sym := decode_sym(s, lit) or_return
		if sym < 256 {
			if s.outpos >= len(s.out) {
				return false
			}
			s.out[s.outpos] = u8(sym)
			s.outpos += 1
		} else if sym == 256 {
			return true
		} else {
			sym -= 257
			if sym >= 29 {
				return false
			}
			eb := get_bits(s, u32(LEXT[sym])) or_return
			length := int(LBASE[sym]) + int(eb)
			ds := decode_sym(s, dist) or_return
			if ds >= 30 {
				return false
			}
			db := get_bits(s, u32(DEXT[ds])) or_return
			d := int(DBASE[ds]) + int(db)
			if d > s.outpos || length > len(s.out) - s.outpos {
				return false
			}
			for _ in 0 ..< length {
				s.out[s.outpos] = s.out[s.outpos - d]
				s.outpos += 1
			}
		}
	}
	return false
}

@(private = "file")
inflate_raw :: proc "contextless" (s: ^Inf) -> bool {
	for {
		last := get_bits(s, 1) or_return
		typ := get_bits(s, 2) or_return
		switch typ {
		case 0:
			s.bitbuf, s.bitcnt = 0, 0
			if s.pos + 4 > len(s.in_) {
				return false
			}
			ln := int(s.in_[s.pos]) | int(s.in_[s.pos + 1]) << 8
			nl := int(s.in_[s.pos + 2]) | int(s.in_[s.pos + 3]) << 8
			s.pos += 4
			if ln != (~nl & 0xFFFF) || ln > len(s.in_) - s.pos || ln > len(s.out) - s.outpos {
				return false
			}
			copy(s.out[s.outpos:], s.in_[s.pos:s.pos + ln])
			s.pos += ln
			s.outpos += ln
		case 1:
			lens: [288]u16
			for i in 0 ..< 144 {
				lens[i] = 8
			}
			for i in 144 ..< 256 {
				lens[i] = 9
			}
			for i in 256 ..< 280 {
				lens[i] = 7
			}
			for i in 280 ..< 288 {
				lens[i] = 8
			}
			lit, dist: Huff
			if !build(&lit, lens[:]) {
				return false
			}
			dl: [32]u16 // the fixed distance code has 32 codes, 30 and 31 are rejected on use
			for i in 0 ..< 32 {
				dl[i] = 5
			}
			if !build(&dist, dl[:]) {
				return false
			}
			inflate_codes(s, &lit, &dist) or_return
		case 2:
			nl := int(get_bits(s, 5) or_return) + 257
			nd := int(get_bits(s, 5) or_return) + 1
			nc := int(get_bits(s, 4) or_return) + 4
			if nl > 286 || nd > 30 {
				return false
			}
			lens: [320]u16
			for i in 0 ..< nc {
				lens[ORDER[i]] = u16(get_bits(s, 3) or_return)
			}
			lc: Huff
			if !build(&lc, lens[:19]) || int(lc.count[0]) == 19 {
				return false
			}
			// a code length code must be complete
			left := 1
			for l in 1 ..= 15 {
				left = (left << 1) - int(lc.count[l])
			}
			if left != 0 {
				return false
			}
			cl: [320]u16
			idx := 0
			for idx < nl + nd {
				sym := decode_sym(s, &lc) or_return
				if sym < 16 {
					cl[idx] = u16(sym)
					idx += 1
				} else {
					prev: u16
					rep: int
					switch sym {
					case 16:
						if idx == 0 {
							return false
						}
						prev = cl[idx - 1]
						rep = 3 + int(get_bits(s, 2) or_return)
					case 17:
						rep = 3 + int(get_bits(s, 3) or_return)
					case:
						rep = 11 + int(get_bits(s, 7) or_return)
					}
					if idx + rep > nl + nd {
						return false
					}
					for _ in 0 ..< rep {
						cl[idx] = prev
						idx += 1
					}
				}
			}
			if cl[256] == 0 {
				return false
			}
			lit, dist: Huff
			if !build(&lit, cl[:nl]) || !build(&dist, cl[nl:nl + nd]) {
				return false
			}
			inflate_codes(s, &lit, &dist) or_return
		case:
			return false
		}
		if last == 1 {
			return true
		}
	}
	return false
}

// zlib wrapper: header, deflate, Adler-32, exact fill of out and no trailing byte.
inflate_zlib :: proc "contextless" (input, out: []u8) -> Png_Error {
	if len(input) < 6 {
		return .Truncated
	}
	cmf, flg := u32(input[0]), u32(input[1])
	if cmf & 0x0F != 8 || cmf >> 4 > 7 || (cmf << 8 | flg) % 31 != 0 || flg & 0x20 != 0 {
		return .Bad_Stream
	}
	s := Inf {
		in_ = input,
		pos = 2,
		out = out,
	}
	if !inflate_raw(&s) {
		return .Bad_Stream
	}
	if s.outpos != len(out) {
		return .Bad_Stream
	}
	if s.pos + 4 != len(input) {
		return .Trailing if s.pos + 4 < len(input) else .Truncated
	}
	if be32(input[s.pos:]) != adler32(out) {
		return .Bad_Checksum
	}
	return .None
}

// ---------------------------------------------------------------------------

@(private = "file")
paeth :: proc "contextless" (a, b, c: int) -> int {
	p := a + b - c
	pa, pb, pc := abs(p - a), abs(p - b), abs(p - c)
	if pa <= pb && pa <= pc {
		return a
	}
	if pb <= pc {
		return b
	}
	return c
}

// Reverses the row filters in place. raw holds h rows of one filter byte
// followed by stride sample bytes.
@(private = "file")
unfilter :: proc "contextless" (raw: []u8, stride, h, bpp: int) -> bool {
	row_len := stride + 1
	for y in 0 ..< h {
		base := y * row_len
		ft := raw[base]
		cur := raw[base + 1:base + row_len]
		prior: []u8
		if y > 0 {
			prior = raw[base - row_len + 1:base]
		}
		switch ft {
		case 0:
		case 1:
			for x in bpp ..< stride {
				cur[x] += cur[x - bpp]
			}
		case 2:
			if y > 0 {
				for x in 0 ..< stride {
					cur[x] += prior[x]
				}
			}
		case 3:
			for x in 0 ..< stride {
				left, up := 0, 0
				if x >= bpp {
					left = int(cur[x - bpp])
				}
				if y > 0 {
					up = int(prior[x])
				}
				cur[x] += u8((left + up) / 2)
			}
		case 4:
			for x in 0 ..< stride {
				left, up, ul := 0, 0, 0
				if x >= bpp {
					left = int(cur[x - bpp])
				}
				if y > 0 {
					up = int(prior[x])
					if x >= bpp {
						ul = int(prior[x - bpp])
					}
				}
				cur[x] += u8(paeth(left, up, ul))
			}
		case:
			return false
		}
	}
	return true
}

// Sample i of one unfiltered row. Samples below 8 bits are packed from the
// high bit down and 16 bit samples are big endian.
@(private = "file")
sample :: proc "contextless" (row: []u8, i: int, depth: u8) -> u16 {
	switch depth {
	case 16:
		return u16(row[2 * i]) << 8 | u16(row[2 * i + 1])
	case 8:
		return u16(row[i])
	}
	bit := i * int(depth)
	return u16(row[bit / 8] >> (8 - depth - u8(bit % 8))) & ((u16(1) << depth) - 1)
}

// Bytes of one row without its filter byte.
@(private = "file")
row_stride :: proc "contextless" (info: Png_Info) -> int {
	return (int(info.width) * info.channels * int(info.depth) + 7) / 8
}

// Validates and decodes one PNG. On success raw holds the unfiltered scanlines
// (each row preceded by its filter byte) and is owned by the caller, who must
// delete it with the same allocator.
png_decode :: proc(data: []u8, a: runtime.Allocator) -> (info: Png_Info, raw: []u8, err: Png_Error) {
	if len(data) < len(SIGNATURE) + 12 {
		return {}, nil, .Truncated
	}
	for k in 0 ..< len(SIGNATURE) {
		if data[k] != SIGNATURE[k] {
			return {}, nil, .Bad_Signature
		}
	}
	table := crc_table()
	pos := len(SIGNATURE)
	seen_ihdr, seen_idat, idat_done, seen_iend := false, false, false, false
	seen_trns := false
	idat_len := 0
	// First pass: structure, CRCs and the IDAT size.
	for pos < len(data) && !seen_iend {
		if len(data) - pos < 12 {
			return {}, nil, .Truncated
		}
		length := int(be32(data[pos:]))
		if length < 0 || length > len(data) - pos - 12 {
			return {}, nil, .Truncated
		}
		typ := data[pos + 4:pos + 8]
		for t in typ {
			if !((t >= 'a' && t <= 'z') || (t >= 'A' && t <= 'Z')) {
				return {}, nil, .Bad_Chunk
			}
		}
		body := data[pos + 8:pos + 8 + length]
		stored := be32(data[pos + 8 + length:])
		if crc32(&table, data[pos + 4:pos + 8 + length]) != stored {
			return {}, nil, .Bad_CRC
		}
		name := string(typ)
		switch name {
		case "IHDR":
			if seen_ihdr || pos != len(SIGNATURE) || length != 13 {
				return {}, nil, .Bad_Header
			}
			seen_ihdr = true
			info.width = be32(body)
			info.height = be32(body[4:])
			depth, ctype, comp, filt, lace := body[8], body[9], body[10], body[11], body[12]
			if !dims_ok(u64(info.width), u64(info.height)) {
				return {}, nil, .Limit
			}
			if comp != 0 || filt != 0 || lace != 0 {
				return {}, nil, .Unsupported
			}
			depth_ok := depth == 8 || depth == 16
			if ctype == 3 {
				depth_ok = depth == 1 || depth == 2 || depth == 4 || depth == 8
			}
			if !depth_ok {
				return {}, nil, .Unsupported
			}
			info.depth, info.ctype = depth, ctype
			switch ctype {
			case 0, 3:
				info.channels = 1
			case 2:
				info.channels = 3
			case 4:
				info.channels = 2
			case 6:
				info.channels = 4
			case:
				return {}, nil, .Unsupported
			}
		case "IDAT":
			if !seen_ihdr || idat_done || (info.ctype == 3 && info.colors == 0) {
				return {}, nil, .Bad_Chunk
			}
			seen_idat = true
			idat_len += length
		case "PLTE":
			if !seen_ihdr || seen_idat || seen_trns || info.colors != 0 || info.ctype == 0 || info.ctype == 4 {
				return {}, nil, .Bad_Chunk
			}
			if length == 0 || length % 3 != 0 || length > 3 * len(info.palette) {
				return {}, nil, .Bad_Chunk
			}
			if info.ctype == 3 && length / 3 > int(1) << info.depth {
				return {}, nil, .Bad_Chunk
			}
			info.colors = length / 3
			for i in 0 ..< info.colors {
				info.palette[i] = {body[3 * i], body[3 * i + 1], body[3 * i + 2], 255}
			}
		case "tRNS":
			if !seen_ihdr || seen_idat || seen_trns {
				return {}, nil, .Bad_Chunk
			}
			seen_trns = true
			switch {
			case info.ctype == 3 && info.colors > 0 && length <= info.colors:
				for i in 0 ..< length {
					info.palette[i][3] = body[i]
				}
			case (info.ctype == 0 && length == 2) || (info.ctype == 2 && length == 6):
				info.keyed = true
				for i in 0 ..< length / 2 {
					info.key[i] = u16(body[2 * i]) << 8 | u16(body[2 * i + 1])
				}
			case:
				return {}, nil, .Bad_Chunk
			}
		case "IEND":
			if !seen_ihdr || !seen_idat || length != 0 {
				return {}, nil, .Bad_Chunk
			}
			seen_iend = true
		case:
			if !seen_ihdr || typ[0] & 0x20 == 0 {
				return {}, nil, .Bad_Chunk // unknown critical chunk or one before the header
			}
			if seen_idat {
				idat_done = true
			}
		}
		if name != "IDAT" && seen_idat {
			idat_done = true
		}
		pos += 12 + length
	}
	if !seen_iend {
		return {}, nil, .Truncated
	}
	if pos != len(data) {
		return {}, nil, .Trailing
	}
	stride := row_stride(info)
	size: u64
	if info.depth == 8 {
		sok: bool
		size, sok = raw_size(u64(info.width), u64(info.height), u64(info.channels))
		if !sok {
			return {}, nil, .Limit
		}
	} else {
		// dims_ok already bounds both factors, so the product cannot wrap
		body := u64(stride) * u64(info.height)
		if body > MAX_DECODE_RGBA || u64(info.height) > MAX_FILTER_BYTES {
			return {}, nil, .Limit
		}
		size = body + u64(info.height)
	}
	// Second pass: gather the IDAT payloads into one stream.
	stream, serr := make([]u8, idat_len, a)
	if serr != nil {
		return {}, nil, .Oom
	}
	defer delete(stream, a)
	fill := 0
	pos = len(SIGNATURE)
	for pos < len(data) {
		length := int(be32(data[pos:]))
		if string(data[pos + 4:pos + 8]) == "IDAT" {
			copy(stream[fill:], data[pos + 8:pos + 8 + length])
			fill += length
		}
		pos += 12 + length
	}
	buf, merr := make([]u8, int(size), a)
	if merr != nil {
		return {}, nil, .Oom
	}
	if e := inflate_zlib(stream, buf); e != .None {
		delete(buf, a)
		return {}, nil, e
	}
	bpp := max(1, info.channels * int(info.depth) / 8)
	if !unfilter(buf, stride, int(info.height), bpp) {
		delete(buf, a)
		return {}, nil, .Bad_Filter
	}
	if info.ctype == 3 {
		for y in 0 ..< int(info.height) {
			row := buf[y * (stride + 1) + 1:]
			for x in 0 ..< int(info.width) {
				if int(sample(row, x, info.depth)) >= info.colors {
					delete(buf, a)
					return {}, nil, .Bad_Palette
				}
			}
		}
	}
	return info, buf, .None
}

// Validation only: the decoded scanlines are released before returning.
png_validate :: proc(data: []u8, a: runtime.Allocator) -> (info: Png_Info, err: Png_Error) {
	i, raw, e := png_decode(data, a)
	if e != .None {
		return {}, e
	}
	delete(raw, a)
	return i, .None
}

// Decodes to tightly packed RGBA8 for consumers and tests. A 16 bit sample
// keeps its high byte and a tRNS key compares the full sample. The result is owned
// by the caller and released with delete(rgba, a).
png_rgba :: proc(data: []u8, a: runtime.Allocator) -> (info: Png_Info, rgba: []u8, err: Png_Error) {
	i, raw, e := png_decode(data, a)
	if e != .None {
		return {}, nil, e
	}
	defer delete(raw, a)
	w, h, ch := int(i.width), int(i.height), i.channels
	out, merr := make([]u8, w * h * 4, a)
	if merr != nil {
		return {}, nil, .Oom
	}
	stride := row_stride(i)
	shift := u16(8) if i.depth == 16 else u16(0)
	for y in 0 ..< h {
		row := raw[y * (stride + 1) + 1:]
		for x in 0 ..< w {
			o := out[(y * w + x) * 4:]
			if i.ctype == 3 {
				c := i.palette[sample(row, x, i.depth)]
				o[0], o[1], o[2], o[3] = c[0], c[1], c[2], c[3]
				continue
			}
			v: [4]u16
			px: [4]u8
			for k in 0 ..< ch {
				v[k] = sample(row, x * ch + k, i.depth)
				px[k] = u8(v[k] >> shift)
			}
			switch ch {
			case 1:
				o[0], o[1], o[2] = px[0], px[0], px[0]
				o[3] = 0 if i.keyed && v[0] == i.key[0] else 255
			case 2:
				o[0], o[1], o[2], o[3] = px[0], px[0], px[0], px[1]
			case 3:
				o[0], o[1], o[2] = px[0], px[1], px[2]
				o[3] = 0 if i.keyed && v[0] == i.key[0] && v[1] == i.key[1] && v[2] == i.key[2] else 255
			case:
				o[0], o[1], o[2], o[3] = px[0], px[1], px[2], px[3]
			}
		}
	}
	return i, out, .None
}
