#+test
#+build darwin
package main

// Key names against the virtual key codes of HIToolbox Events.h, written out as numbers.

import "core:testing"

@(test)
test_key_names_match_the_physical_keys :: proc(t: ^testing.T) {
	Case :: struct {
		code: u16,
		name: string,
	}
	cases := [11]Case {
		{36, "enter"}, {76, "enter"}, {48, "tab"}, {51, "backspace"}, {117, "delete"}, {53, "escape"},
		{123, "left"}, {124, "right"}, {125, "down"}, {126, "up"}, {0, ""},
	}
	for c in cases {
		testing.expectf(t, key_name(Key_Input{key_code = c.code}) == c.name, "key %d: got %q want %q", c.code, key_name(Key_Input{key_code = c.code}), c.name)
	}
}
