package fixtures

// Deterministic native image fixtures built from synthetic bytes: PNG (stored deflate),
// TIFF (uncompressed, with an orientation tag), baseline JPEG (flat color) and lossless
// WebP (flat color, prefix-coded with single-symbol codes). No encoder library is used.
// This package is only imported by tests, the fixture generator and the replay runner.

import "base:runtime"
import "core:c"

foreign import libc "system:System"

@(default_calling_convention = "c")
foreign libc {
	open :: proc(path: cstring, flags: c.int, #c_vararg args: ..any) -> c.int ---
	close :: proc(fd: c.int) -> c.int ---
	write :: proc(fd: c.int, buf: rawptr, n: c.size_t) -> c.ssize_t ---
	mkfifo :: proc(path: cstring, mode: c.uint16_t) -> c.int ---
	symlink :: proc(target: cstring, linkpath: cstring) -> c.int ---
	unlink :: proc(path: cstring) -> c.int ---
	mkdir :: proc(path: cstring, mode: c.uint16_t) -> c.int ---
	rmdir :: proc(path: cstring) -> c.int ---
	getenv :: proc(name: cstring) -> cstring ---
}

// ---------------------------------------------------------------------------
// Files

write_file :: proc(path: string, data: []u8) -> bool {
	cpath := make_cstring(path)
	defer delete(cpath)
	fd := open(cstring(raw_data(cpath)), 0x1 | 0x200 | 0x400, c.int(0o644)) // O_WRONLY | O_CREAT | O_TRUNC
	if fd < 0 {
		return false
	}
	off := 0
	ok := true
	for off < len(data) {
		n := write(fd, rawptr(&data[off]), c.size_t(len(data[off:])))
		if n <= 0 {
			ok = false
			break
		}
		off += int(n)
	}
	close(fd)
	return ok
}

@(private)
make_cstring :: proc(s: string) -> []u8 {
	b := make([]u8, len(s) + 1)
	copy(b, s)
	return b
}

make_fifo :: proc(path: string) -> bool {
	cpath := make_cstring(path)
	defer delete(cpath)
	return mkfifo(cstring(raw_data(cpath)), 0o644) == 0
}

make_symlink :: proc(target, link: string) -> bool {
	a := make_cstring(target)
	b := make_cstring(link)
	defer delete(a)
	defer delete(b)
	return symlink(cstring(raw_data(a)), cstring(raw_data(b))) == 0
}

remove_file :: proc(path: string) -> bool {
	cpath := make_cstring(path)
	defer delete(cpath)
	return unlink(cstring(raw_data(cpath))) == 0
}

make_dir :: proc(path: string) -> bool {
	cpath := make_cstring(path)
	defer delete(cpath)
	return mkdir(cstring(raw_data(cpath)), 0o755) == 0
}

remove_dir :: proc(path: string) -> bool {
	cpath := make_cstring(path)
	defer delete(cpath)
	return rmdir(cstring(raw_data(cpath))) == 0
}

// Environment lookup returning a borrowed string, or "" when unset.
env :: proc(name: string) -> string {
	cname := make_cstring(name)
	defer delete(cname)
	v := getenv(cstring(raw_data(cname)))
	if v == nil {
		return ""
	}
	return string(v)
}

// ---------------------------------------------------------------------------
// Byte builders

@(private)
put_be32 :: proc(d: ^[dynamic]u8, v: u32) {
	append(d, u8(v >> 24), u8(v >> 16), u8(v >> 8), u8(v))
}

@(private)
put_le16 :: proc(d: ^[dynamic]u8, v: u32) {
	append(d, u8(v), u8(v >> 8))
}

@(private)
put_le32 :: proc(d: ^[dynamic]u8, v: u32) {
	append(d, u8(v), u8(v >> 8), u8(v >> 16), u8(v >> 24))
}

@(private)
finish :: proc(d: ^[dynamic]u8, a: runtime.Allocator) -> []u8 {
	out := make([]u8, len(d), a)
	copy(out, d[:])
	delete(d^)
	return out
}

// ---------------------------------------------------------------------------
// PNG

@(private)
crc_table :: proc() -> [256]u32 {
	t: [256]u32
	for n in 0 ..< 256 {
		c := u32(n)
		for _ in 0 ..< 8 {
			if c & 1 != 0 {
				c = 0xEDB88320 ~ (c >> 1)
			} else {
				c = c >> 1
			}
		}
		t[n] = c
	}
	return t
}

@(private)
crc32 :: proc(chunks: ..[]u8) -> u32 {
	t := crc_table()
	c := u32(0xFFFFFFFF)
	for ch in chunks {
		for b in ch {
			c = t[(c ~ u32(b)) & 0xFF] ~ (c >> 8)
		}
	}
	return c ~ 0xFFFFFFFF
}

@(private)
png_chunk :: proc(d: ^[dynamic]u8, kind: string, data: []u8) {
	put_be32(d, u32(len(data)))
	k := transmute([]u8)kind
	append(d, ..k)
	append(d, ..data)
	put_be32(d, crc32(k, data))
}

@(private)
zlib_stored :: proc(raw: []u8) -> []u8 {
	z: [dynamic]u8
	append(&z, 0x78, 0x01)
	off := 0
	for {
		n := min(len(raw) - off, 65535)
		final := off + n >= len(raw)
		append(&z, 1 if final else 0)
		put_le16(&z, u32(n))
		put_le16(&z, u32(~u16(n)))
		append(&z, ..raw[off:off + n])
		off += n
		if final {
			break
		}
	}
	a, b := u32(1), u32(0)
	for x in raw {
		a = (a + u32(x)) % 65521
		b = (b + a) % 65521
	}
	put_be32(&z, (b << 16) | a)
	return z[:]
}

// PNG with the given color type (6 = RGBA8, 2 = RGB8, 0 = gray8) and tightly packed rows.
// With srgb, an sRGB chunk (perceptual intent) precedes IDAT.
png :: proc(w, h: int, color_type: u8, pixels: []u8, srgb := false, allocator := context.allocator) -> []u8 {
	channels := 4
	switch color_type {
	case 2:
		channels = 3
	case 0:
		channels = 1
	}
	raw: [dynamic]u8
	defer delete(raw)
	for y in 0 ..< h {
		append(&raw, 0)
		append(&raw, ..pixels[y * w * channels:(y + 1) * w * channels])
	}
	z := zlib_stored(raw[:])
	defer delete(z)
	d: [dynamic]u8
	append(&d, 0x89, 'P', 'N', 'G', 0x0D, 0x0A, 0x1A, 0x0A)
	ihdr: [dynamic]u8
	defer delete(ihdr)
	put_be32(&ihdr, u32(w))
	put_be32(&ihdr, u32(h))
	append(&ihdr, 8, color_type, 0, 0, 0)
	png_chunk(&d, "IHDR", ihdr[:])
	if srgb {
		one := [1]u8{0}
		png_chunk(&d, "sRGB", one[:])
	}
	png_chunk(&d, "IDAT", z)
	png_chunk(&d, "IEND", nil)
	return finish(&d, allocator)
}

// Solid RGBA PNG.
png_solid :: proc(w, h: int, r, g, b, a: u8, allocator := context.allocator) -> []u8 {
	px := make([]u8, w * h * 4)
	defer delete(px)
	for i in 0 ..< w * h {
		px[i * 4], px[i * 4 + 1], px[i * 4 + 2], px[i * 4 + 3] = r, g, b, a
	}
	return png(w, h, 6, px, false, allocator)
}

// ---------------------------------------------------------------------------
// TIFF

// Uncompressed RGB8 little-endian TIFF with an EXIF-style orientation tag (1..8).
tiff_rgb :: proc(w, h: int, rgb: []u8, orientation: u16, allocator := context.allocator) -> []u8 {
	d: [dynamic]u8
	entries :: 10
	ifd_off := u32(8)
	data_off := ifd_off + 2 + entries * 12 + 4
	bits_off := data_off // 6 bytes of BitsPerSample
	strip_off := bits_off + 6
	strip_len := u32(w * h * 3)
	append(&d, 'I', 'I', 42, 0)
	put_le32(&d, ifd_off)
	put_le16(&d, entries)
	tag :: proc(d: ^[dynamic]u8, id, kind, count, value: u32) {
		put_le16(d, id)
		put_le16(d, kind)
		put_le32(d, count)
		if kind == 3 && count == 1 {
			put_le16(d, value)
			put_le16(d, 0)
		} else {
			put_le32(d, value)
		}
	}
	tag(&d, 256, 4, 1, u32(w))
	tag(&d, 257, 4, 1, u32(h))
	tag(&d, 258, 3, 3, bits_off)
	tag(&d, 259, 3, 1, 1)
	tag(&d, 262, 3, 1, 2)
	tag(&d, 273, 4, 1, strip_off)
	tag(&d, 274, 3, 1, u32(orientation))
	tag(&d, 277, 3, 1, 3)
	tag(&d, 278, 4, 1, u32(h))
	tag(&d, 279, 4, 1, strip_len)
	put_le32(&d, 0)
	put_le16(&d, 8)
	put_le16(&d, 8)
	put_le16(&d, 8)
	append(&d, ..rgb[:w * h * 3])
	return finish(&d, allocator)
}

// ---------------------------------------------------------------------------
// JPEG (baseline, 4:4:4, flat color)

@(private)
Bit_Writer :: struct {
	out:  [dynamic]u8,
	acc:  u32,
	nbit: u32,
}

@(private)
bits_put :: proc(bw: ^Bit_Writer, value: u32, count: u32) {
	for i := i32(count) - 1; i >= 0; i -= 1 {
		bw.acc = (bw.acc << 1) | ((value >> u32(i)) & 1)
		bw.nbit += 1
		if bw.nbit == 8 {
			append(&bw.out, u8(bw.acc))
			if u8(bw.acc) == 0xFF {
				append(&bw.out, 0)
			}
			bw.acc = 0
			bw.nbit = 0
		}
	}
}

@(private)
bits_flush :: proc(bw: ^Bit_Writer) {
	for bw.nbit != 0 {
		bits_put(bw, 1, 1)
	}
}

// JPEG of a single flat color. The image is encoded with quantizer 1 and DC-only blocks.
jpeg_solid :: proc(w, h: int, r, g, b: u8, allocator := context.allocator) -> []u8 {
	fr, fg, fb := f64(r), f64(g), f64(b)
	round :: proc(x: f64) -> int {
		return int(x + 0.5)
	}
	yv := clamp(round(0.299 * fr + 0.587 * fg + 0.114 * fb), 0, 255)
	cb := clamp(round(128 - 0.168736 * fr - 0.331264 * fg + 0.5 * fb), 0, 255)
	cr := clamp(round(128 + 0.5 * fr - 0.418688 * fg - 0.081312 * fb), 0, 255)
	dc := [3]int{8 * (yv - 128), 8 * (cb - 128), 8 * (cr - 128)}

	dc_counts := [16]u8{0, 1, 5, 1, 1, 1, 1, 1, 1, 0, 0, 0, 0, 0, 0, 0}
	// canonical codes for symbols 0..11 in value order
	codes: [12]u32
	lens: [12]u32
	code := u32(0)
	sym := 0
	for l in 1 ..= 16 {
		for _ in 0 ..< int(dc_counts[l - 1]) {
			codes[sym] = code
			lens[sym] = u32(l)
			code += 1
			sym += 1
		}
		code <<= 1
	}

	d: [dynamic]u8
	append(&d, 0xFF, 0xD8)
	append(&d, 0xFF, 0xDB, 0x00, 0x43, 0x00)
	for _ in 0 ..< 64 {
		append(&d, 1)
	}
	append(&d, 0xFF, 0xC0, 0x00, 0x11, 8, u8(h >> 8), u8(h), u8(w >> 8), u8(w), 3)
	append(&d, 1, 0x11, 0, 2, 0x11, 0, 3, 0x11, 0)
	append(&d, 0xFF, 0xC4, 0x00, 0x1F, 0x00)
	append(&d, ..dc_counts[:])
	for v in 0 ..< 12 {
		append(&d, u8(v))
	}
	ac_counts := [16]u8{1, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0}
	append(&d, 0xFF, 0xC4, 0x00, 0x14, 0x10)
	append(&d, ..ac_counts[:])
	append(&d, 0x00)
	append(&d, 0xFF, 0xDA, 0x00, 0x0C, 3, 1, 0x00, 2, 0x00, 3, 0x00, 0, 63, 0)

	bw: Bit_Writer
	mcus := ((w + 7) / 8) * ((h + 7) / 8)
	for m in 0 ..< mcus {
		for comp in 0 ..< 3 {
			diff := dc[comp] if m == 0 else 0
			mag := diff if diff >= 0 else -diff
			cat := u32(0)
			for mag >> cat != 0 {
				cat += 1
			}
			bits_put(&bw, codes[cat], lens[cat])
			if cat > 0 {
				value := u32(diff) if diff >= 0 else u32(diff - 1)
				bits_put(&bw, value & ((1 << cat) - 1), cat)
			}
			bits_put(&bw, 0, 1) // AC end-of-block, the single AC code
		}
	}
	bits_flush(&bw)
	append(&d, ..bw.out[:])
	delete(bw.out)
	append(&d, 0xFF, 0xD9)
	return finish(&d, allocator)
}

// ---------------------------------------------------------------------------
// WebP (VP8L, flat color)

@(private)
Lsb_Bits :: struct {
	out:  [dynamic]u8,
	acc:  u32,
	nbit: u32,
}

@(private)
lsb_put :: proc(lb: ^Lsb_Bits, value: u32, count: u32) {
	for i in 0 ..< count {
		lb.acc |= ((value >> i) & 1) << lb.nbit
		lb.nbit += 1
		if lb.nbit == 8 {
			append(&lb.out, u8(lb.acc))
			lb.acc = 0
			lb.nbit = 0
		}
	}
}

// Lossless WebP of one flat color. All five prefix codes have a single symbol, so pixel
// data occupies no bits.
webp_solid :: proc(w, h: int, r, g, b: u8, allocator := context.allocator) -> []u8 {
	lb: Lsb_Bits
	lsb_put(&lb, 0x2F, 8)
	lsb_put(&lb, u32(w - 1), 14)
	lsb_put(&lb, u32(h - 1), 14)
	lsb_put(&lb, 0, 1) // alpha_is_used
	lsb_put(&lb, 0, 3) // version
	lsb_put(&lb, 0, 1) // no transform
	lsb_put(&lb, 0, 1) // no color cache
	lsb_put(&lb, 0, 1) // no meta prefix image
	symbols := [5]u32{u32(g), u32(r), u32(b), 255, 0}
	for s in symbols {
		lsb_put(&lb, 1, 1) // simple code
		lsb_put(&lb, 0, 1) // one symbol
		lsb_put(&lb, 1, 1) // eight-bit symbol
		lsb_put(&lb, s, 8)
	}
	for lb.nbit != 0 {
		lsb_put(&lb, 0, 1)
	}
	payload := lb.out[:]
	d: [dynamic]u8
	append(&d, 'R', 'I', 'F', 'F')
	padded := len(payload) + (len(payload) & 1)
	put_le32(&d, u32(4 + 8 + padded))
	append(&d, 'W', 'E', 'B', 'P', 'V', 'P', '8', 'L')
	put_le32(&d, u32(len(payload)))
	append(&d, ..payload)
	if len(payload) & 1 == 1 {
		append(&d, 0)
	}
	delete(lb.out)
	return finish(&d, allocator)
}

// A PNG with valid checksums that declares w x h gray pixels but holds one empty row: enough
// to test size limits without the pixels.
png_header :: proc(w, h: u32, allocator := context.allocator) -> []u8 {
	ihdr: [dynamic]u8
	defer delete(ihdr)
	put_be32(&ihdr, w)
	put_be32(&ihdr, h)
	append(&ihdr, 8, 0, 0, 0, 0)
	d: [dynamic]u8
	append(&d, 0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n')
	png_chunk(&d, "IHDR", ihdr[:])
	z := zlib_stored({0})
	defer delete(z)
	png_chunk(&d, "IDAT", z)
	png_chunk(&d, "IEND", nil)
	return finish(&d, allocator)
}
