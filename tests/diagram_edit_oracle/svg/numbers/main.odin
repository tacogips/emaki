package main

import "core:fmt"
import svg "../../../../odin/diagram_svg"

main :: proc() {
	emit :: proc(bits: u64) {
		v := transmute(f64)bits
		if v - v != 0 {return}
		tmp: [400]byte
		n, ok := svg.format_f64(tmp[:], v)
		assert(ok)
		s := string(tmp[:n])
		fmt.printf("0x%016x %s\n", bits, s)
	}

	specials := []u64{
		0x0000000000000000, // +0
		0x8000000000000000, // -0
		0x0000000000000001, // min subnormal
		0x8000000000000001, // -min subnormal
		0x0000000000000002,
		0x0000000000000003,
		0x0000000000000004,
		0x0000000000000005,
		0x0000000000000007,
		0x000000000000000f,
		0x000fffffffffffff, // max subnormal
		0x800fffffffffffff, // -max subnormal
		0x0010000000000000, // min normal
		0x8010000000000000, // -min normal
		0x3ff0000000000000, // 1.0
		0xbff0000000000000, // -1.0
		0x3fe0000000000000, // 0.5
		0x3fd0000000000000, // 0.25
		0x3fb999999999999a, // 0.1
		0x3fc999999999999a, // 0.2
		0x3fd3333333333334, // 0.1+0.2
		0x4340000000000000, // 2^53
		0x433fffffffffffff, // 2^53 - 1
		0x4330000000000001, // 2^52 + 1
		0x444b1ae4d6e2ef50, // 1e21
		0x44b52d02c7e14af6, // 1e23
		0x44b52d02c7e14af7, // nextafter(1e23)
		0x44b52d02c7e14af5, // prev(1e23)
		0x7fefffffffffffff, // max f64
		0xffefffffffffffff, // -max f64
		0x7fe0000000000000, // 2^1023
		0x7fe0000000000001, // 2^1023 + ulp
	}
	for b in specials {
		emit(b)
	}
	// Exact powers of 2 and neighbors across entire exponent range
	for exp in u64(0) ..< 2047 {
		base := exp << 52
		emit(base)
		emit(base | 1)
		emit(base | 2)
		emit(base | 3)
		emit(base | 0x000fffffffffffff)
		emit(base | 0x000ffffffffffffe)
		emit(base | 0x0008000000000000)
		emit(base | 0x0008000000000001)
		emit(base | 0x8000000000000001)
	}
	// Seeded splitmix64 random finite patterns
	state: u64 = 0x123456789abcdef0
	for _ in 0 ..< 50000 {
		state += 0x9e3779b97f4a7c15
		z := state
		z = (z ~ (z >> 30)) * 0xbf58476d1ce4e5b9
		z = (z ~ (z >> 27)) * 0x94d049bb133111eb
		z = z ~ (z >> 31)
		if ((z >> 52) & 0x7ff) == 0x7ff {continue}
		emit(z)
	}
}
