package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import lasso "../../odin/lasso"

read :: proc(name: string) -> []u8 {
	data, err := os.read_entire_file(fmt.tprintf("%s/%s", os.args[1], name), context.allocator)
	assert(err == nil)
	return data
}

coord :: proc(s: string) -> i32 {
	v, ok := strconv.parse_int(s, 10)
	assert(ok && v >= int(min(i32)) && v <= int(max(i32)))
	return i32(v)
}

offset :: proc(s: string) -> uint {
	v, ok := strconv.parse_uint(s, 10)
	assert(ok)
	return v
}

geometry :: proc() {
	data := read("geometry")
	defer delete(data)
	rows := strings.split(string(data), "\n")
	defer delete(rows)
	assert(len(rows) == 8193 && rows[8192] == "")
	for row, i in rows[:8192] {
		f := strings.split(row, " ", context.temp_allocator)
		assert(len(f) >= 5 && (len(f)-5)%2 == 0)
		box := lasso.Box{coord(f[0]), coord(f[1]), coord(f[2]), coord(f[3])}
		poly: [16]lasso.Point
		n := (len(f)-5)/2
		for j in 0 ..< n {
			poly[j] = {coord(f[5+2*j]), coord(f[6+2*j])}
		}
		want := offset(f[4]) == 1
		if lasso.overlaps(poly[:n], box) != want {
			fmt.panicf("geometry %d polygon %v box %v expected %v", i, poly[:n], box, want)
		}
		free_all(context.temp_allocator)
	}
}

sentences :: proc() {
	variants: [7][]u8
	for &text, i in variants {
		text = read(fmt.tprintf("text-%d", i))
	}
	defer {
		for text in variants {delete(text)}
	}
	data := read("ranges")
	defer delete(data)
	rows := strings.split(string(data), "\n")
	defer delete(rows)
	assert(len(rows) == 4521 && rows[4520] == "")
	for row, i in rows[:4520] {
		f := strings.split(row, " ", context.temp_allocator)
		assert(len(f) == 5)
		text := string(variants[offset(f[0])])
		lo, hi := lasso.expand_sentence(text, offset(f[1]), offset(f[2]))
		if lo != offset(f[3]) || hi != offset(f[4]) {
			fmt.panicf("sentence %d input and reference %s got %d %d", i, row, lo, hi)
		}
		free_all(context.temp_allocator)
	}
}

main :: proc() {
	assert(len(os.args) == 2)
	geometry()
	sentences()
	fmt.println("Matched Rust on 8192 polygons and 4520 UTF-8 sentence ranges")
}
