package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import j "../../odin/justify"

Expected :: struct {
	fields: []string,
	seed, at: int,
}

match :: proc(e: ^Expected, actual: u64) {
	want, ok := strconv.parse_uint(e.fields[e.at], 10)
	assert(ok)
	if u64(want) != actual {
		fmt.eprintfln("paragraph %d field %d expected %d got %d", e.seed, e.at, want, actual)
		panic("Rust paragraph mismatch")
	}
	e.at += 1
}

check :: proc(seed: int, row: string) {
	fields := strings.split(row, " ")
	defer delete(fields)
	e := Expected{fields, seed, 0}
	match(&e, u64(seed))

	p: j.Paragraph
	j.init(&p, 3.5, context.allocator)
	defer j.destroy(&p)
	n := seed % 23
	for i in 0 ..< n {
		v := (i*31 + seed*7 + i*i) % 67
		if i > 0 {assert(j.push_gap(&p, f64(v%7), u64(v%3)) == .Ok)}
		assert(j.push_word(&p, f64(v)*0.5, f64(v%9+1), u64(v%2)) == .Ok)
		if v%3 == 0 {assert(j.set_end_hang(&p, i, 2) == .Ok)}
		if v%5 == 0 {assert(j.set_start_hang(&p, i, 1.5) == .Ok)}
	}
	o := j.default_options() if seed%2 == 0 else j.word_spacing_only()
	if seed%4 >= 2 {o.mode = .Strict}
	if seed%5 == 0 {
		o.protrusion = 0.75
		a, b: [22]f64
		for i in 0 ..< n {a[i], b[i] = 1, 2}
		assert(j.set_protrusions(&p, a[:n], b[:n]) == .Ok)
	}
	switch seed%3 {
	case 1: o.lines = {.Exactly, u64(1 + seed%6)}
	case 2: o.lines = {.Ragged, 0}
	}
	w := 1 + f64(seed*13%140)
	widths := [?]f64{w, w*0.75, w*1.5}
	layout, status := j.solve(&p, widths[:1+seed%2*2], o, context.allocator)
	assert(status == .Ok)
	defer delete(layout.lines)
	match(&e, u64(len(layout.lines)))
	match(&e, transmute(u64)layout.cost)
	match(&e, layout.candidates)
	for l in layout.lines {
		match(&e, u64(l.start))
		match(&e, u64(l.end))
		match(&e, u64(l.relaxed))
		match(&e, u64(l.last))
		match(&e, u64(l.fitness))
		for v in ([?]f64{l.width, l.natural, l.word_spacing, l.tracking, l.hanging,
		                 l.opening, l.residual, l.cost, j.set_width(l, &p)}) {
			match(&e, transmute(u64)v)
		}
	}
	ranges, result := j.pretty_breaks(&p, w, j.default_pretty_options(), context.allocator)
	assert(result == .Ok)
	defer delete(ranges)
	match(&e, u64(len(ranges)))
	for r in ranges {
		match(&e, u64(r.start))
		match(&e, u64(r.end))
	}
	assert(e.at == len(fields))
}

main :: proc() {
	assert(len(os.args) == 2)
	data, err := os.read_entire_file(os.args[1], context.allocator)
	assert(err == nil)
	defer delete(data)
	rows := strings.split(string(data), "\n")
	defer delete(rows)
	assert(len(rows) == 1025 && rows[1024] == "")
	for row, i in rows[:1024] {check(i, row)}
	fmt.println("Matched Rust line breaks, metrics, costs, candidates and pretty wrapping for 1024 paragraphs")
}
