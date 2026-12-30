#+test
package chart_interaction

import draw_color "../../../vendor/gekko/color"
import "core:testing"

// Hand-computed expectations; none of them call the code under test to derive values.

@(test)
test_content_and_max_scroll :: proc(t: ^testing.T) {
	testing.expect_value(t, content_width(10, 200, 40), 400)
	testing.expect_value(t, content_width(2, 200, 40), 200)
	testing.expect_value(t, max_scroll_of(10, 200, 40), 200)
	testing.expect_value(t, max_scroll_of(2, 200, 40), 0)
	testing.expect_value(t, max_scroll_of(10, 200, 0), 0)
	testing.expect_value(t, max_scroll_of(10, -5, 40), 400) // Invalid width clamps to zero, leaving all ten slots scrollable.
}

@(test)
test_resolve_offset :: proc(t: ^testing.T) {
	testing.expect_value(t, resolve_offset(true, 3, 200), 200)
	testing.expect_value(t, resolve_offset(false, 500, 200), 200)
	testing.expect_value(t, resolve_offset(false, -4, 200), 0)
	testing.expect_value(t, resolve_offset(false, 120, 200), 120)
	zero: f64
	nan := zero / zero
	testing.expect_value(t, resolve_offset(false, nan, 200), 0)
}

@(test)
test_visible_range_cases :: proc(t: ^testing.T) {
	// slots of 40: offset 500 and width 200 covers slots 12..17 (480..680 touches 12..16).
	f, l := visible_range(100, 40, 500, 200)
	testing.expect_value(t, f, 12)
	testing.expect_value(t, l, 18)
	// exact boundaries: [80,120) is slot 2 only; touching slots excluded.
	f, l = visible_range(100, 40, 80, 40)
	testing.expect_value(t, f, 2)
	testing.expect_value(t, l, 3)
	// clamped to the bucket count.
	f, l = visible_range(5, 40, 1000, 200)
	testing.expect_value(t, f, 5)
	testing.expect_value(t, l, 5)
	// empty and invalid input.
	f, l = visible_range(0, 40, 0, 200)
	testing.expect_value(t, l - f, 0)
	f, l = visible_range(10, 0, 0, 200)
	testing.expect_value(t, l - f, 0)
}

@(test)
test_visible_range_count_is_bounded :: proc(t: ^testing.T) {
	// Visible slot count never exceeds ceil(w/s)+1 for any offset, however many buckets.
	for off := 0.0; off < 4000; off += 7.5 {
		f, l := visible_range(1_000_000, 40, off, 200)
		testing.expect(t, l - f <= 6, "too many visible buckets")
		testing.expect(t, l >= f)
	}
}

@(test)
test_wheel_and_repin :: proc(t: ^testing.T) {
	testing.expect_value(t, wheel_target(500, -60, 540), 540)
	testing.expect_value(t, wheel_target(500, 60, 540), 440)
	testing.expect_value(t, wheel_target(10, 60, 540), 0)
	testing.expect(t, repin(539.5, 540))
	testing.expect(t, !repin(538, 540))
	testing.expect_value(t, wheel_units(3, true), 120)
	testing.expect_value(t, wheel_units(3, false), 3)
}

@(test)
test_fnv_vectors :: proc(t: ^testing.T) {
	// Published FNV-1a 64-bit vectors.
	testing.expect_value(t, fnv64(""), 0xcbf29ce484222325)
	testing.expect_value(t, fnv64("a"), 0xaf63dc4c8601ec8c)
	testing.expect_value(t, fnv64("foobar"), 0x85944171f73967e8)
}

@(test)
test_palette_is_deterministic_and_distinct :: proc(t: ^testing.T) {
	a := deterministic_key_color("gpt-5", true)
	b := deterministic_key_color("gpt-5", true)
	testing.expect_value(t, a, b)
	c := deterministic_key_color("claude-opus", true)
	testing.expect(t, a != c, "different keys should differ")
	rgba := draw_color.hsla_to_rgba(a)
	for v in rgba {
		testing.expect(t, v >= 0 && v <= 1)
	}
}

@(test)
test_hex_parse :: proc(t: ^testing.T) {
	_, ok := hex_to_hsla("#ff0000")
	testing.expect(t, ok)
	_, ok = hex_to_hsla("#ff00")
	testing.expect(t, !ok)
	_, ok = hex_to_hsla("#gg0000")
	testing.expect(t, !ok)
}
