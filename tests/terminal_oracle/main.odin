package main

import "core:fmt"
import "core:os"
import "core:strconv"
import "core:strings"
import term "../../odin/terminal"

check :: proc(row: string) -> int {
	fields := strings.split(row, "\t")
	defer delete(fields)
	raw := transmute([]u8)fields[0]
	expected := fields[1]
	assert(len(fields) == len(expected)+2)
	style: [64]u64
	assert(len(expected) <= len(style))
	for f, i in fields[2:] {
		n, ok := strconv.parse_uint(f, 10)
		assert(ok)
		style[i] = u64(n)
	}
	for split in 0 ..= len(raw) {
		d: term.Decoder
		term.decoder_init(&d, 256, 64, context.allocator)
		defer term.decoder_destroy(&d)
		term.decoder_begin(&d, {})
		term.decoder_feed(&d, raw[:split])
		term.decoder_feed(&d, raw[split:])
		term.decoder_finish(&d)
		assert(!d.failed && string(d.out[:]) == expected)
		got: [64]u64
		last: uint
		for span in d.runs {
			assert(last <= span.from && span.from < span.to && span.to <= uint(len(expected)))
			last = span.to
			value: u64
			if span.pen.fg.kind != .Default {
				rgb := term.color_resolve(span.pen.fg, {})
				value = u64(rgb[0])<<24 | u64(rgb[1])<<16 | u64(rgb[2])<<8 | 255
			}
			if .Bold in span.pen.attrs {value |= 1<<32}
			for i in span.from ..< span.to {got[i] = value}
		}
		if got != style {
			fmt.eprintln("SGR divergence at byte split", split, fields[0])
			panic("style mismatch")
		}
	}
	return len(raw)+1
}

main :: proc() {
	data, err := os.read_entire_file(os.args[1], context.allocator)
	assert(err == nil)
	defer delete(data)
	rows := strings.split(string(data), "\n")
	defer delete(rows)
	assert(len(rows) == 1332 && rows[len(rows)-1] == "")
	splits := 0
	for row in rows[:len(rows)-1] {splits += check(row)}
	fmt.println("Matched Rust SGR text and byte styles for", len(rows)-1, "streams across", splits, "splits")
}
