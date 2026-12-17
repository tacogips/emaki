package document_host

import "base:runtime"
import "core:unicode/utf8"

// Scalar prefix index over the committed document text. Both arrays have one entry per scalar
// boundary including 0 and the terminal sentinel, so they are strictly increasing pairs
// (byte offset, UTF-16 units). LF is one unit. A scalar above U+FFFF is two units.
Index16 :: struct {
	bytes:     []uint,
	units:     []u64,
	allocator: runtime.Allocator,
}

// Unsigned platform range. NSNotFound and overflowing ends are rejected by normalize16.
Range16 :: struct {
	location: u64,
	length:   u64,
}

// NS_NOT_FOUND is NSIntegerMax on 64-bit Darwin.
NS_NOT_FOUND :: u64(max(i64))

index16_build :: proc(text: string, allocator := context.allocator) -> (idx: Index16, err: Error) {
	if !utf8.valid_string(text) {
		return {}, .Invalid_Utf8
	}
	n := 1
	for _ in text {
		n += 1
	}
	bytes, e1 := make([]uint, n, allocator)
	if e1 != nil {
		return {}, .Out_Of_Memory
	}
	units, e2 := make([]u64, n, allocator)
	if e2 != nil {
		delete(bytes, allocator)
		return {}, .Out_Of_Memory
	}
	at, u := 0, u64(0)
	for r, off in text {
		bytes[at] = uint(off)
		units[at] = u
		at += 1
		u += 2 if r >= 0x10000 else 1
	}
	bytes[at] = uint(len(text))
	units[at] = u
	return Index16{bytes = bytes, units = units, allocator = allocator}, .None
}

index16_destroy :: proc(idx: ^Index16) {
	if idx.bytes != nil {
		delete(idx.bytes, idx.allocator)
	}
	if idx.units != nil {
		delete(idx.units, idx.allocator)
	}
	idx^ = {}
}

// checked_end is start+length when start <= limit and length <= limit-start.
checked_end :: proc(start, length, limit: u64) -> (end: u64, ok: bool) {
	if start > limit || length > limit - start {
		return 0, false
	}
	return start + length, true
}

// floor_prefix returns the greatest prefix position whose unit count is at most the request
// clamped to the terminal unit count.
floor_prefix :: proc(idx: Index16, request: u64) -> int {
	n := len(idx.units)
	if n == 0 {
		return 0
	}
	want := min(request, idx.units[n - 1])
	lo, hi := 0, n // first position with units > want is the answer plus one
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if idx.units[mid] <= want {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return lo - 1
}

Normalized16 :: struct {
	actual: Range16,
	from:   uint, // byte offsets, from <= to
	to:     uint,
}

// normalize16 validates an unsigned range and floors both ends to scalar boundaries.
normalize16 :: proc(idx: Index16, r: Range16) -> (n: Normalized16, err: Error) {
	if len(idx.units) == 0 || len(idx.bytes) != len(idx.units) {
		return {}, .Unavailable
	}
	if r.location == NS_NOT_FOUND {
		return {}, .Invalid_Data
	}
	end, ok := checked_end(r.location, r.length, max(u64))
	if !ok {
		return {}, .Overflow
	}
	a := floor_prefix(idx, r.location)
	b := floor_prefix(idx, end)
	return Normalized16 {
			actual = Range16{idx.units[a], idx.units[b] - idx.units[a]},
			from = idx.bytes[a],
			to = idx.bytes[b],
		}, .None
}

// units_at is the UTF-16 offset of a byte offset floored to its scalar boundary.
units_at :: proc(idx: Index16, byte: uint) -> u64 {
	if len(idx.bytes) == 0 || len(idx.units) != len(idx.bytes) {
		return 0
	}
	lo, hi := 0, len(idx.bytes)
	for lo < hi {
		mid := lo + (hi - lo) / 2
		if idx.bytes[mid] <= byte {
			lo = mid + 1
		} else {
			hi = mid
		}
	}
	return idx.units[max(lo - 1, 0)]
}
