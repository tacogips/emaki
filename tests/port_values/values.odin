package port_values

import "core:fmt"

// One little-endian u64 per scalar, including raw bits of binary32 values.
// Strings can precede a scalar so the address need not be aligned.
Stream :: struct {
	data: []u8,
	index: int,
}

take :: proc(s: ^Stream) -> u64 {
	b := s.data[:8]
	s.data = s.data[8:]
	v: u64
	for i in 0..<8 {v |= u64(b[i]) << uint(8*i)}
	return v
}

check :: proc(s: ^Stream, value: $T, loc := #caller_location) {
	got: u64
	when T == f32 {
		got = u64(transmute(u32)value)
	} else when T == f64 {
		got = transmute(u64)value
	} else {
		got = u64(value)
	}
	want := take(s)
	if got != want {
		fmt.eprintfln("case %d at %v got %v (0x%x), expected 0x%x", s.index, loc, value, got, want)
		panic("value differs from Rust")
	}
}
