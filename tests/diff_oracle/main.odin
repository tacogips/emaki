package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import "../../odin/diff"

number :: proc(s: string) -> u64 {
	n, ok := strconv.parse_uint(s)
	assert(ok)
	return u64(n)
}

script :: proc(f: []string) {
	assert(len(f) == 5)
	a, b := transmute([]u8)f[1], transmute([]u8)f[2]
	cost := number(f[3])
	if cost != 0 {
		too_short, err := diff.myers_diff(a, b, cost-1)
		assert(err == .Limit_Exceeded && too_short == nil)
	}
	for limit in ([2]u64{cost, max(u64)}) {
		ops, status := diff.myers_diff(a, b, limit)
		assert(status == .Ok)
		defer delete(ops)
		assert(2 * len(ops) == len(f[4]))
		for op, i in ops {
			tag: u8
			switch op.kind {
			case .Equal: tag = '='
			case .Insert: tag = '+'
			case .Delete: tag = '-'
			}
			assert(tag == f[4][2*i] && op.value == f[4][2*i+1])
		}
		result, applied := diff.apply_diff(u8, ops, a)
		assert(applied == .Ok && string(result) == f[2])
		delete(result)
		for &op in ops {
			if op.kind == .Insert {continue}
			op.value = 0 // never in the alphabet
			bad, rejected := diff.apply_diff(u8, ops, a)
			assert(rejected == .Invalid_Script && bad == nil)
			break
		}
	}
}

main :: proc() {
	assert(len(os.args) == 2)
	data, err := os.read_entire_file(os.args[1], context.allocator)
	assert(err == nil)
	defer delete(data)
	lines := strings.split(string(data), "\n")
	defer delete(lines)
	scripts, hunks := 0, 0
	for line in lines {
		if line == "" {continue}
		f := strings.split(line, ",", context.temp_allocator)
		switch f[0] {
		case "D":
			script(f)
			scripts += 1
		case "H":
			assert(len(f) == 10)
			h := diff.Hunk{number(f[1]), number(f[2]), number(f[3]), number(f[4])}
			want := diff.Split_Hunk_Alignment{number(f[5]), number(f[6]), number(f[7]), number(f[8]), number(f[9])}
			assert(diff.align_hunk(h) == want)
			hunks += 1
		case:
			panic("unrecognized oracle row")
		}
		free_all(context.temp_allocator)
	}
	assert(scripts == 133*133 && hunks == 6*6*6*6)
	fmt.printfln("Matched %d Rust Myers scripts and %d hunk alignments", scripts, hunks)
}
