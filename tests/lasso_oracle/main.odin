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
	filtering(rows[:8192])
}

parse_row :: proc(row: string, poly: ^[16]lasso.Point) -> (n: int, box: lasso.Box, want: bool) {
	f := strings.split(row, " ", context.temp_allocator)
	box = {coord(f[0]), coord(f[1]), coord(f[2]), coord(f[3])}
	n = (len(f) - 5) / 2
	for j in 0 ..< n {
		poly[j] = {coord(f[5 + 2 * j]), coord(f[6 + 2 * j])}
	}
	return n, box, offset(f[4]) == 1
}

Calls :: struct {
	count: int,
}

even_boxes :: proc(_: []lasso.Point, box: lasso.Box, user: rawptr) -> bool {
	calls := (^Calls)(user)
	calls.count += 1
	return box.x0 % 2 == 0
}

// Each Rust polygon filters its own box and the next BATCH - 1 boxes. Only the
// own box has a Rust verdict, so its membership is compared with that row and the
// hits must stay an ordered subsequence of the targets.
BATCH :: 4

filtering :: proc(rows: []string) {
	for row, i in rows {
		poly, other: [16]lasso.Point
		n, box, want := parse_row(row, &poly)
		targets: [BATCH]lasso.Target
		targets[0] = {box = box, kind = .Media, id = 0}
		for k in 1 ..< BATCH {
			_, next, _ := parse_row(rows[(i + k) % len(rows)], &other)
			targets[k] = {box = next, kind = .Media, id = u64(k)}
		}
		hits, err := lasso.filter_hits(poly[:n], targets[:], context.allocator)
		assert(err == .None)
		assert((len(hits) > 0 && hits[0].id == 0) == want, "filter_hits differs from the Rust geometry row")
		for hit, rank in hits {
			assert(hit == targets[hit.id])
			assert(rank == 0 || hits[rank - 1].id < hit.id, "filter_hits reordered targets")
		}
		delete(hits)

		calls: Calls
		hits, err = lasso.filter_hits_with(poly[:n], targets[:], even_boxes, &calls, context.allocator)
		assert(err == .None)
		assert(calls.count == (0 if n < 3 else BATCH), "predicate calls")
		at := 0
		for target in targets {
			if n < 3 || target.box.x0 % 2 != 0 {continue}
			assert(at < len(hits) && hits[at] == target, "filter_hits_with order")
			at += 1
		}
		assert(at == len(hits))
		delete(hits)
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
