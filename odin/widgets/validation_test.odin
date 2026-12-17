#+test
package widgets

import "core:testing"
import "core:math"

@(test)
validation_label_too_long :: proc(t: ^testing.T) {
	// The length check must reject before scanning the label contents.
	label := make([]byte, (1 << 24) + 1)
	defer delete(label)
	label[0] = 0xff
	items := [?]Item{button(1, string(label), 0)}
	rows := [?]Row{toolbar({0, 0}, {0, 0, 1, 1}, items[:])}
	testing.expect_value(t, validate({1, 1}, 1, rows[:]), Error.Too_Long)
}

@(test)
validation_rounded_clip_extent :: proc(t: ^testing.T) {
	lo := f64(-65536.0 - 0.5/64.0 - 1.0/68719476736.0)
	hi := f64(65536.0 - 0.5/64.0)
	rows := [?]Row{toolbar({0, 0}, {lo, 0, hi, 1}, nil)}
	testing.expect_value(t, validate({1, 1}, 1, rows[:]), Error.Invalid_Clip)
	rows[0].clip = {0, lo, 1, hi}
	testing.expect_value(t, validate({1, 1}, 1, rows[:]), Error.Invalid_Clip)
}

@(test)
validation_every_two_bytes :: proc(t: ^testing.T) {
	// Classify two bytes independently: either two ASCII scalars, or one
	// shortest-form two-byte scalar. Error precedence follows byte order.
	bytes: [2]u8
	items := [?]Item{button(1, "", 0)}
	rows := [?]Row{toolbar({0, 0}, {0, 0, 1, 1}, items[:])}
	for a in 0 ..< 256 {
		for b in 0 ..< 256 {
			bytes = {u8(a), u8(b)}
			items[0].label = string(bytes[:])
			expected := Error.Invalid_UTF8
			if a < 128 {
				if a >= 10 && a <= 13 {
					expected = .Hard_Break
				} else if b < 128 {
					expected = .None
					if b >= 10 && b <= 13 { expected = .Hard_Break }
				}
			} else if a >= 0xc2 && a <= 0xdf && b >= 0x80 && b <= 0xbf {
				expected = .None
				if a == 0xc2 && b == 0x85 { expected = .Hard_Break }
			}
			testing.expect_value(t, validate({1, 1}, 1, rows[:]), expected)
		}
	}
}

@(test)
validation_every_single_byte :: proc(t: ^testing.T) {
	// A one-byte UTF-8 string is valid exactly for ASCII. Four ASCII
	// control characters are hard breaks under the widget contract.
	bytes: [1]u8
	items := [?]Item{button(1, "", 0)}
	rows := [?]Row{toolbar({0, 0}, {0, 0, 1, 1}, items[:])}
	for value in 0 ..< 256 {
		bytes[0] = u8(value)
		items[0].label = string(bytes[:])
		expected := Error.None
		if value >= 128 {
			expected = .Invalid_UTF8
		} else if value == 10 || value == 11 || value == 12 || value == 13 {
			expected = .Hard_Break
		}
		testing.expect_value(t, validate({1, 1}, 1, rows[:]), expected)
	}
}

@(test)
validation_order_and_labels :: proc(t: ^testing.T) {
	items := [?]Item{button(1, "日本語", 0), button(2, "日本語", 0)}
	rows := [?]Row{toolbar({0, 0}, {0, 0, 64, 64}, items[:])}
	testing.expect_value(t, validate({64, 64}, 1, rows[:]), Error.None)
	testing.expect_value(t, validate({0, 64}, 3, rows[:]), Error.Invalid_Scale)
	testing.expect_value(t, validate({64.5, 64}, 1, rows[:]), Error.Invalid_Viewport)
	testing.expect_value(t, validate({64.5, 64}, 2, rows[:]), Error.None)
	items[1].id = 1
	items[1].label = "\n"
	testing.expect_value(t, validate({64, 64}, 1, rows[:]), Error.Duplicate_ID)
	items[1].id = 2
	testing.expect_value(t, validate({64, 64}, 1, rows[:]), Error.Hard_Break)
	items[1].label = "\xff"
	testing.expect_value(t, validate({64, 64}, 1, rows[:]), Error.Invalid_UTF8)
	items[1].label = "\xef\xbf\xbd\x00"
	testing.expect_value(t, validate({64, 64}, 1, rows[:]), Error.None)
	rows[0].clip = {2, 0, 1, 0}
	testing.expect_value(t, validate({64, 64}, 1, rows[:]), Error.Invalid_Clip)
}

@(test)
validation_boundaries :: proc(t: ^testing.T) {
	items := [?]Item{button(11, "", 0)}
	rows := [?]Row{toolbar({-131072, 131072}, {-131072, 0, 0, 131072}, items[:])}
	testing.expect_value(t, validate({1, 16384}, 1, rows[:]), Error.None)
	testing.expect_value(t, validate({0.5, 8192}, 2, rows[:]), Error.None)
	testing.expect_value(t, validate({0.5, 1}, 1, rows[:]), Error.Invalid_Viewport)
	testing.expect_value(t, validate({16385, 1}, 1, rows[:]), Error.Invalid_Viewport)
	rows[0].origin[0] = -131073
	testing.expect_value(t, validate({1, 1}, 1, rows[:]), Error.Invalid_Origin)
	rows[0].origin[0] = 0
	rows[0].clip = {-131072, 0, 1, 1}
	testing.expect_value(t, validate({1, 1}, 1, rows[:]), Error.Invalid_Clip)
	rows[0].clip = {0, 0, 0, 0}
	testing.expect_value(t, validate({1, 1}, 1, rows[:]), Error.None)
}

@(test)
validation_rows_and_text :: proc(t: ^testing.T) {
	first := [?]Item{button(1, "same", 0)}
	second := [?]Item{button(2, "same", 0)}
	rows := [?]Row{toolbar({0, 0}, {0, 0, 1, 1}, first[:]), toolbar({0, 0}, {0, 0, 1, 1}, second[:])}
	testing.expect_value(t, validate({1, 1}, 1, rows[:]), Error.None)
	second[0].id = 1
	testing.expect_value(t, validate({1, 1}, 1, rows[:]), Error.Duplicate_ID)
	second[0].id = 0
	testing.expect_value(t, validate({1, 1}, 1, rows[:]), Error.Zero_ID)
	second[0].id = 2
	invalid := [?]string{"\xc0\x80", "\xed\xa0\x80", "\xf4\x90\x80\x80", "\xe3\x81"}
	for label in invalid {
		second[0].label = label
		testing.expect_value(t, validate({1, 1}, 1, rows[:]), Error.Invalid_UTF8)
	}
	breaks := [?]string{"\n", "\v", "\f", "\r", "\xc2\x85", "\xe2\x80\xa8", "\xe2\x80\xa9"}
	for label in breaks {
		second[0].label = label
		testing.expect_value(t, validate({1, 1}, 1, rows[:]), Error.Hard_Break)
	}
	testing.expect_value(t, validate({1, 1}, 1, nil), Error.None)
}

@(test)
validation_nonfinite_and_precedence :: proc(t: ^testing.T) {
	items := [?]Item{button(1, "ok", 0)}
	rows := [?]Row{toolbar({0, 0}, {0, 0, 1, 1}, items[:])}
	bad_values := [?]f64{math.nan_f64(), math.inf_f64(1), math.inf_f64(-1)}
	for bad in bad_values {
		testing.expect_value(t, validate({bad, 1}, 1, rows[:]), Error.Invalid_Viewport)
		rows[0].origin[0] = bad
		testing.expect_value(t, validate({1, 1}, 1, rows[:]), Error.Invalid_Origin)
		rows[0].origin[0] = 0
		rows[0].clip.right = bad
		testing.expect_value(t, validate({1, 1}, 1, rows[:]), Error.Invalid_Clip)
		rows[0].clip.right = 1
	}
	items[0].id = 0
	items[0].label = "\xff"
	testing.expect_value(t, validate({1, 1}, 1, rows[:]), Error.Zero_ID)
	rows[0].clip.right = -1
	testing.expect_value(t, validate({1, 1}, 1, rows[:]), Error.Invalid_Clip)
	rows[0].origin[0] = 131073
	testing.expect_value(t, validate({1, 1}, 1, rows[:]), Error.Invalid_Origin)
}

@(test)
constructors_preserve_caller_values :: proc(t: ^testing.T) {
	original := toggle_button(7, "同じ", 9, true)
	copy := disabled(original)
	testing.expect(t, !original.disabled && original.selected)
	testing.expect(t, copy.disabled && copy.selected)
	testing.expect_value(t, copy.id, original.id)
	testing.expect_value(t, copy.action, original.action)
	testing.expect_value(t, copy.label, original.label)
	plain := button(8, "同じ", 0)
	testing.expect(t, !plain.selected && !plain.disabled)
}

@(test)
validation_scan_order_and_disabled_ids :: proc(t: ^testing.T) {
	items := [?]Item{button(1, "ok", 1), disabled(button(2, "ok", 2))}
	rows := [?]Row{toolbar({0, 0}, {0, 0, 0, 0}, items[:])}
	// An empty clip and disabled state do not exempt IDs from uniqueness.
	items[1].id = 1
	testing.expect_value(t, validate({1, 1}, 1, rows[:]), Error.Duplicate_ID)
	items[1].id = 2
	items[0].label = "\n\xff"
	testing.expect_value(t, validate({1, 1}, 1, rows[:]), Error.Hard_Break)
	items[0].label = "\xff\n"
	testing.expect_value(t, validate({1, 1}, 1, rows[:]), Error.Invalid_UTF8)
	// An earlier item's label error wins over a later duplicate ID.
	items[1].id = 1
	testing.expect_value(t, validate({1, 1}, 1, rows[:]), Error.Invalid_UTF8)
}

@(test)
validation_utf8_scalar_boundaries :: proc(t: ^testing.T) {
	items := [?]Item{button(1, "", 0)}
	rows := [?]Row{toolbar({0, 0}, {0, 0, 1, 1}, items[:])}
	// Adjacent scalar boundaries distinguish valid encodings from overlong,
	// surrogate, out-of-range, stray-continuation, and truncated sequences.
	valid := [?]string{"\x7f", "\xc2\x80", "\xdf\xbf", "\xe0\xa0\x80", "\xed\x9f\xbf", "\xee\x80\x80", "\xef\xbf\xbf", "\xf0\x90\x80\x80", "\xf4\x8f\xbf\xbf"}
	for label in valid {
		items[0].label = label
		testing.expect_value(t, validate({1, 1}, 1, rows[:]), Error.None)
	}
	invalid := [?]string{"\x80", "\xbf", "\xc1\xbf", "\xe0\x9f\xbf", "\xed\xbf\xbf", "\xf0\x8f\xbf\xbf", "\xf4\x90\x80\x80", "\xf5\x80\x80\x80", "\xf0\x90\x80", "\xe1\x80A"}
	for label in invalid {
		items[0].label = label
		testing.expect_value(t, validate({1, 1}, 1, rows[:]), Error.Invalid_UTF8)
	}
}

@(test)
validation_cross_row_failure_precedence :: proc(t: ^testing.T) {
	first := [?]Item{button(1, "\xff", 0)}
	second := [?]Item{button(1, "ok", 0)}
	rows := [?]Row{toolbar({0, 0}, {0, 0, 1, 1}, first[:]), toolbar({0, 0}, {0, 0, 1, 1}, second[:])}
	// Later row geometry is scanned only after earlier items.
	rows[1].origin[0] = 131073
	rows[1].clip.right = -1
	testing.expect_value(t, validate({1, 1}, 1, rows[:]), Error.Invalid_UTF8)
	first[0].label = "ok"
	testing.expect_value(t, validate({1, 1}, 1, rows[:]), Error.Invalid_Origin)
	rows[1].origin[0] = 0
	testing.expect_value(t, validate({1, 1}, 1, rows[:]), Error.Invalid_Clip)
	rows[1].clip.right = 1
	testing.expect_value(t, validate({1, 1}, 1, rows[:]), Error.Duplicate_ID)
}

@(test)
validation_clip_extent_and_viewport_limits :: proc(t: ^testing.T) {
	rows := [?]Row{toolbar({0, 0}, {-65536, -65536, 65536, 65536}, nil)}
	// Both clip extent and the scaled viewport limit are inclusive.
	testing.expect_value(t, validate({8192, 8192}, 2, rows[:]), Error.None)
	testing.expect_value(t, validate({8192.5, 8192}, 2, rows[:]), Error.Invalid_Viewport)
	rows[0].clip.right = 65536.5
	testing.expect_value(t, validate({1, 1}, 1, rows[:]), Error.Invalid_Clip)
	rows[0].clip.right = 65536
	rows[0].clip.bottom = 65536.5
	testing.expect_value(t, validate({1, 1}, 1, rows[:]), Error.Invalid_Clip)
	rows[0].clip = {1, 1, 1, 1}
	testing.expect_value(t, validate({1, 1}, 1, rows[:]), Error.None)
}

@(test)
validation_zero_id_precedes_duplicate_and_text :: proc(t: ^testing.T) {
	items := [?]Item{button(1, "ok", 0), button(0, "\xff", 0)}
	rows := [?]Row{toolbar({0, 0}, {0, 0, 1, 1}, items[:])}
	testing.expect_value(t, validate({1, 1}, 1, rows[:]), Error.Zero_ID)
	items[1].id = 1
	testing.expect_value(t, validate({1, 1}, 1, rows[:]), Error.Duplicate_ID)
	items[1].id = 2
	testing.expect_value(t, validate({1, 1}, 1, rows[:]), Error.Invalid_UTF8)
}

@(test)
validation_preserves_inputs_and_checks_all_prior_rows :: proc(t: ^testing.T) {
	first := [?]Item{toggle_button(17, "再生", 41, true)}
	last := [?]Item{disabled(button(18, "再生", 42))}
	rows := [?]Row{
		toolbar({0.5, -0.5}, {-2, -2, 20, 20}, first[:]),
		toolbar({3, 4}, {0, 0, 0, 0}, nil),
		toolbar({5, 6}, {0, 0, 10, 10}, last[:]),
	}
	testing.expect_value(t, validate({64, 64}, 2, rows[:]), Error.None)
	testing.expect_value(t, first[0].id, 17)
	testing.expect_value(t, first[0].action, Action(41))
	testing.expect_value(t, first[0].label, "再生")
	testing.expect(t, first[0].selected && !first[0].disabled)
	testing.expect_value(t, last[0].id, 18)
	testing.expect_value(t, last[0].action, Action(42))
	testing.expect(t, last[0].disabled && !last[0].selected)
	testing.expect_value(t, rows[0].origin[0], 0.5)
	testing.expect_value(t, rows[1].clip.right, 0)
	// The empty intervening row must not reset the uniqueness scope.
	last[0].id = 17
	testing.expect_value(t, validate({64, 64}, 2, rows[:]), Error.Duplicate_ID)
	testing.expect_value(t, last[0].id, 17)
	testing.expect_value(t, last[0].label, "再生")
}
