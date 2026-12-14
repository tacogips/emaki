package main

import "core:fmt"
import "core:os"
import vim "../../../odin/vim"

main :: proc() {
	expected, err := os.read_entire_file(os.args[1], context.allocator)
	if err != nil || len(expected) != 0x110000 {os.exit(2)}
	defer delete(expected)
	mismatches := 0
	checked := 0
	for want, code in expected {
		if want == 255 {continue}
		r := rune(code)
		got := u8(vim.is_white_space(r)) | (u8(vim.is_alphanumeric(r)) << 1) | (u8(vim.is_word_char(r)) << 2)
		checked += 1
		if got != want {
			if mismatches < 5 {fmt.eprintf("U+%04X got %d want %d\n", code, got, want)}
			mismatches += 1
		}
	}
	fmt.printf("%d scalar values, %d classification differences\n", checked, mismatches)
	if mismatches != 0 || checked != 1112064 {os.exit(1)}
}
