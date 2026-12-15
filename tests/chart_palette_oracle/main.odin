package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import chart "../../odin/chart_view/interaction"

number :: proc(s: string) -> u64 {
	v, ok := strconv.parse_uint(s, 10)
	assert(ok)
	return u64(v)
}

close :: proc(v: f32, s: string) -> bool {
	expected := transmute(f32)u32(number(s))
	return abs(v-expected) <= 0.000001
}

check :: proc(c: chart.Hsla, fields: []string) -> bool {
	return close(c.h, fields[0]) && close(c.s, fields[1]) &&
	       close(c.l, fields[2]) && close(c.a, fields[3])
}

match_row :: proc(row: string) -> bool {
	f := strings.split(row, "\t")
	defer delete(f)
	if len(f) != 44 && len(f) != 48 {return false}
	key := f[0]
	buf: [256]u8
	family, ok := chart.infer_vendor_family(key, buf[:])
	if !ok || family != f[2] || !close(chart.vendor_family_base_hue(family), f[3]) ||
	   chart.splitmix_hash64(key) != number(f[1]) {return false}
	i := 4
	for dark in ([?]bool{false, true}) {
		if !check(chart.deterministic_key_color(key, dark), f[i:]) {return false}
		i += 4
		for shift in ([?]f32{-0.4, 0, 0.17, 0.6}) {
			if !check(chart.deterministic_vendor_model_color(key, shift, dark), f[i:]) {return false}
			i += 4
		}
	}
	color, parsed := chart.hex_to_hsla(key)
	return parsed == (len(f) == 48) && (!parsed || check(color, f[i:]))
}

main :: proc() {
	data, err := os.read_entire_file(os.args[1], context.allocator)
	assert(err == nil)
	defer delete(data)
	rows := strings.split(string(data), "\n")
	defer delete(rows)
	assert(len(rows) > 2000 && rows[len(rows)-1] == "")
	for row, i in rows[:len(rows)-1] {
		if !match_row(row) {
			fmt.eprintfln("Divergence at %d: %s", i, row)
			panic("palette mismatch")
		}
	}
	fmt.println("Matched Rust hashes, families and HSLA for", len(rows)-1, "keys")
}
