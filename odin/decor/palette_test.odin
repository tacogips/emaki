#+test
package decor

import "core:math"
import "core:mem"
import "core:testing"
import hl "../highlight"

// approx_bytes checks a color against byte channels (value / 255) within 1e-6.
approx_bytes :: proc(c: Rgba, r, g, b, a: u8) -> bool {
	want := [4]u8{r, g, b, a}
	for i in 0 ..< 4 {
		if abs(f64(c[i]) - f64(want[i]) / 255.0) > 1e-6 {
			return false
		}
	}
	return true
}

approx :: proc(a, b: f32, eps: f32) -> bool {
	return abs(a - b) <= eps
}

@(test)
test_parse_hex_valid_forms :: proc(t: ^testing.T) {
	c, ok := rgba_parse_hex("#aBc")
	testing.expect(t, ok && approx_bytes(c, 0xAA, 0xBB, 0xCC, 255), "shorthand multiplies each nibble by 17")
	c, ok = rgba_parse_hex("#11223380")
	testing.expect(t, ok && approx_bytes(c, 0x11, 0x22, 0x33, 0x80), "RRGGBBAA")
	c, ok = rgba_parse_hex("#112233")
	testing.expect(t, ok && approx_bytes(c, 0x11, 0x22, 0x33, 255), "default alpha is 255")
	c, ok = rgba_parse_hex(" \t\n#FDE047　 ")
	testing.expect(t, ok && approx_bytes(c, 0xFD, 0xE0, 0x47, 255), "outer Unicode whitespace is trimmed")
	c, ok = rgba_parse_hex("#+f+f+f")
	testing.expect(t, ok && approx_bytes(c, 15, 15, 15, 255), "Rust radix parsing accepts a plus before one digit")
	c, ok = rgba_parse_hex("#+1000000")
	testing.expect(t, ok && approx_bytes(c, 1, 0, 0, 0), "plus pair in an 8-digit form")
}

@(test)
test_parse_hex_rejections :: proc(t: ^testing.T) {
	bad := [?]string {
		"",
		"#",
		"abc",
		"#ab",
		"#abcd",
		"#abcde",
		"#abcdefg",
		"#abcdef012",
		"#ggg",
		"#12345g",
		"#-1-1-1", // minus is invalid for unsigned radix parsing
		"#+f+f", // wrong width
		"#+++++\x2b",
		"# abc",
		"#é1234", // two-byte scalar inside six bytes: Rust could panic on the slice
		"#12é345", // multibyte straddling a pair
		"#猫猫", // 6 bytes of non-ASCII
		"#🙂ab", // 6 bytes
		"#1234567é", // 9 bytes
		"\xff#abc", // invalid UTF-8 prefix
		"#ab\xffcde",
		"##abcd",
	}
	for s in bad {
		_, ok := rgba_parse_hex(s)
		testing.expectf(t, !ok, "%q must be rejected", s)
	}
}

@(test)
test_alpha_helpers :: proc(t: ^testing.T) {
	c := rgba_make(2, -1, 0.5, 0.25) // construction does not clamp
	testing.expect_value(t, c, Rgba{2, -1, 0.5, 0.25})
	testing.expect_value(t, rgba_with_alpha(c, 2)[3], f32(1))
	testing.expect_value(t, rgba_with_alpha(c, -3)[3], f32(0))
	testing.expect_value(t, rgba_with_alpha(c, 0.4)[3], f32(0.4))
	testing.expect_value(t, rgba_mul_alpha(c, 8)[3], f32(1))
	testing.expect_value(t, rgba_mul_alpha(c, 2)[3], f32(0.5))
	testing.expect_value(t, rgba_mul_alpha(c, -1)[3], f32(0))
	testing.expect_value(t, rgba_with_alpha(c, 0.4)[0], f32(2)) // other channels untouched
	testing.expect(t, approx_bytes(rgba_from_u8(0, 128, 255, 51), 0, 128, 255, 51), "u8 division by 255")
	nan := math.nan_f32()
	testing.expect(t, rgba_with_alpha(c, nan)[3] != rgba_with_alpha(c, nan)[3], "NaN propagates like Rust clamp")
}

// Independent Rust fixtures: the baseline literal triples written as hex.
BASELINE_TOKENS := [30][2]string {
	{"keyword", "#81A1C1"},
	{"string", "#A3BE8C"},
	{"number", "#B48EAD"},
	{"comment", "#616E88"},
	{"operator", "#81A1C1"},
	{"punctuation", "#88C0D0"},
	{"type", "#8FBCBB"},
	{"function", "#88C0D0"},
	{"variable", "#D8DEE9"},
	{"property", "#8FBCBB"},
	{"constant", "#D08770"},
	{"tag", "#81A1C1"},
	{"attribute", "#8FBCBB"},
	{"heading", "#88C0D0"},
	{"emphasis", "#EBCB8B"},
	{"strong", "#D08770"},
	{"link", "#88C0D0"},
	{"regexp", "#EBCB8B"},
	{"escape", "#EBCB8B"},
	{"meta", "#D08770"},
	{"inserted", "#A3BE8C"},
	{"deleted", "#BF616A"},
	{"invalid", "#BF616A"},
	{"json-key", "#8FBCBB"},
	{"json-string", "#A3BE8C"},
	{"json-number", "#B48EAD"},
	{"json-bool", "#81A1C1"},
	{"json-null", "#D08770"},
	{"json-punct", "#88C0D0"},
	{"json-invalid", "#BF616A"},
}

@(test)
test_palette_fallback_and_token_defaults :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	p: Palette
	testing.expect_value(t, palette_init_fallback(&p, a), Error.None)
	defer palette_destroy(&p)
	d: Palette
	testing.expect_value(t, palette_init_default(&d, a), Error.None)
	defer palette_destroy(&d)

	testing.expect_value(t, palette_token_count(&p), 30)
	for e in BASELINE_TOKENS {
		want, wok := rgba_parse_hex(e[1])
		got, ok := palette_token_color(&p, e[0])
		testing.expectf(t, wok && ok && got == want, "%s: got %v want %v", e[0], got, want)
		sgot, sok := default_token_color(e[0])
		testing.expectf(t, sok && sgot == want, "static default %s", e[0])
	}
	_, unknown := palette_token_color(&p, "no-such-tag")
	testing.expect(t, !unknown, "unknown tag has no color")
	_, prefix := palette_token_color(&p, "keywor")
	testing.expect(t, !prefix, "lookup is exact")

	// Baseline fallback fields.
	testing.expect(t, approx_bytes(p.text, 216, 222, 233, 255), "text")
	testing.expect(t, approx_bytes(p.gutter, 122, 127, 135, 255), "gutter")
	testing.expect_value(t, p.gutter_bg, Rgba{0.039, 0.049, 0.068, 1.0})
	testing.expect_value(t, p.cursor, Rgba{0.9, 0.92, 0.94, 1.0})
	testing.expect_value(t, p.composition, Rgba{0.53, 0.75, 0.82, 1.0})
	testing.expect_value(t, p.label_fill, Rgba{0.15, 0.19, 0.25, 0.95})
	testing.expect(t, approx_bytes(p.label_text, 235, 203, 139, 255), "label_text")
	testing.expect_value(t, p.handle, Rgba{0.53, 0.75, 0.82, 1.0})
	testing.expect_value(t, p.selection, Rgba{0.218, 0.4, 0.582, 0.55})
	testing.expect_value(t, p.background, Rgba{0.047, 0.059, 0.082, 1.0})
	testing.expect_value(t, p.active_line, Rgba{0.10, 0.125, 0.17, 0.65})
	testing.expect_value(t, p.status_bg, Rgba{0.075, 0.095, 0.135, 1.0})
	testing.expect(t, approx_bytes(p.status_text, 216, 222, 233, 255), "status_text")

	// Default and fallback agree on every field.
	testing.expect(t, p.text == d.text && p.gutter == d.gutter && p.gutter_bg == d.gutter_bg, "default == fallback")
	testing.expect(t, p.cursor == d.cursor && p.composition == d.composition && p.label_fill == d.label_fill, "default == fallback")
	testing.expect(t, p.label_text == d.label_text && p.handle == d.handle && p.selection == d.selection, "default == fallback")
	testing.expect(t, p.background == d.background && p.active_line == d.active_line, "default == fallback")
	testing.expect(t, p.status_bg == d.status_bg && p.status_text == d.status_text, "default == fallback")
}

@(test)
test_palette_highlight_tags_overrides_and_removal :: proc(t: ^testing.T) {
	tr: mem.Tracking_Allocator
	a := begin_track(&tr)
	defer end_track(t, &tr)
	p: Palette
	_ = palette_init(&p, a)
	defer palette_destroy(&p)

	tags := [?]string {
		hl.TAG_COMMENT,
		hl.TAG_STRING,
		hl.TAG_NUMBER,
		hl.TAG_KEYWORD,
		hl.TAG_TYPE,
		hl.TAG_FUNCTION,
		hl.TAG_VARIABLE,
		hl.TAG_META,
		hl.TAG_PUNCTUATION,
		hl.TAG_OPERATOR,
		hl.TAG_HEADING,
		hl.TAG_JSON_PUNCT,
		hl.TAG_JSON_KEY,
		hl.TAG_JSON_STRING,
		hl.TAG_JSON_BOOL,
		hl.TAG_JSON_NULL,
		hl.TAG_JSON_NUMBER,
		hl.TAG_JSON_INVALID,
	}
	base := Rgba{0.2, 0.3, 0.4, 1}
	for tag in tags {
		_, ok := palette_token_color(&p, tag)
		testing.expectf(t, ok, "every highlight tag has a color: %s", tag)
		// Syntax consumers want a straight ([4]f32, bool).
		arr: [4]f32
		arr, ok = palette_token_color(&p, tag)
		testing.expect(t, ok && arr[3] == 1, "opaque")
	}
	testing.expect_value(t, palette_syntax_ink(&p, "unknown-tag", base), base)
	testing.expect(t, palette_syntax_ink(&p, hl.TAG_KEYWORD, base) != base, "known tag replaces base ink")

	// The Metal view's white-background palette differs (keyword #7131A1); a caller
	// supplies those colors as overrides and the fallback stays intact elsewhere.
	metal_keyword := Rgba{f32(0x71) / 255, f32(0x31) / 255, f32(0xA1) / 255, 1}
	fallback_keyword, _ := palette_token_color(&p, hl.TAG_KEYWORD)
	testing.expect(t, fallback_keyword != metal_keyword, "fallback keyword is #81A1C1, not #7131A1")
	testing.expect_value(t, palette_set_token(&p, hl.TAG_KEYWORD, metal_keyword), Error.None)
	got, _ := palette_token_color(&p, hl.TAG_KEYWORD)
	testing.expect_value(t, got, metal_keyword)
	testing.expect_value(t, palette_token_count(&p), 30)

	// Arbitrary keys, independently customizable tables, explicit removal.
	custom := Rgba{1, 0, 1, 1}
	testing.expect_value(t, palette_set_token(&p, "my-tag", custom), Error.None)
	testing.expect_value(t, palette_token_count(&p), 31)
	c2, ok2 := palette_token_color(&p, "my-tag")
	testing.expect(t, ok2 && c2 == custom, "custom key")
	q: Palette
	testing.expect_value(t, palette_clone(&q, &p, a), Error.None)
	defer palette_destroy(&q)
	testing.expect(t, palette_remove_token(&p, "my-tag"), "removed")
	testing.expect(t, !palette_remove_token(&p, "my-tag"), "second removal reports absence")
	_, still := palette_token_color(&p, "my-tag")
	testing.expect(t, !still, "removed")
	_, inClone := palette_token_color(&q, "my-tag")
	testing.expect(t, inClone, "clone is independent of later removal")
	testing.expect(t, palette_remove_token(&p, hl.TAG_COMMENT), "defaults can be removed")
	testing.expect_value(t, palette_syntax_ink(&p, hl.TAG_COMMENT, base), base)

	// A fresh palette is unaffected by customizing another one.
	fresh: Palette
	_ = palette_init(&fresh, a)
	defer palette_destroy(&fresh)
	fk, _ := palette_token_color(&fresh, hl.TAG_KEYWORD)
	testing.expect_value(t, fk, fallback_keyword)

	// A key that aliases a stored key's substring.
	stored_key := "alias-source"
	testing.expect_value(t, palette_set_token(&p, stored_key, custom), Error.None)
	testing.expect_value(t, palette_set_token(&p, stored_key[6:], BLUE), Error.None)
	_, a1 := palette_token_color(&p, "alias-source")
	_, a2 := palette_token_color(&p, "source")
	testing.expect(t, a1 && a2, "both keys intact")
}

@(test)
test_palette_oom_sweep :: proc(t: ^testing.T) {
	for step in 0 ..< 3 {
		for n in 1 ..< 80 {
			tr: mem.Tracking_Allocator
			base := begin_track(&tr)
			fa: Fail_Alloc
			a := fail_alloc_make(&fa, base)
			p: Palette
			arm(&fa, n)
			err: Error
			failed: bool
			q: Palette
			switch step {
			case 0:
				err = palette_init(&p, a)
			case 1:
				arm(&fa, 0)
				_ = palette_init(&p, a)
				arm(&fa, n)
				err = palette_set_token(&p, "brand-new", RED)
			case 2:
				arm(&fa, 0)
				_ = palette_init(&p, a)
				arm(&fa, n)
				err = palette_clone(&q, &p, a)
			}
			failed = fa.failed
			arm(&fa, 0)
			if failed {
				testing.expect_value(t, err, Error.Out_Of_Memory)
				switch step {
				case 0:
					testing.expect(t, !p.ready, "failed init leaves the palette zeroed")
				case 1:
					testing.expect_value(t, palette_token_count(&p), 30)
					_, has := palette_token_color(&p, "brand-new")
					testing.expect(t, !has, "unchanged on failure")
					testing.expect_value(t, palette_set_token(&p, "brand-new", RED), Error.None) // retry
				case 2:
					testing.expect(t, !q.ready, "failed clone leaves the destination zeroed")
				}
			} else {
				testing.expect_value(t, err, Error.None)
			}
			palette_destroy(&q)
			palette_destroy(&p)
			palette_destroy(&p) // safe again on zero
			end_track(t, &tr)
			if !failed {
				break
			}
		}
	}
}

@(test)
test_line_token_range_checked_addition :: proc(t: ^testing.T) {
	f, to, ok := line_token_range(100, 3, 8)
	testing.expect(t, ok && f == 103 && to == 108, "line-relative to absolute")
	_, _, ok2 := line_token_range(max(uint) - 2, 1, 3)
	testing.expect(t, !ok2, "overflow rejected")
	_, _, ok3 := line_token_range(max(uint) - 2, 1, 2)
	testing.expect(t, ok3, "exact fit accepted")
}

// ---------------------------------------------------------------------------
// Numerics

@(test)
test_luminance_contrast_and_ink :: proc(t: ^testing.T) {
	black := Rgba{0, 0, 0, 1}
	white := Rgba{1, 1, 1, 1}
	testing.expect(t, approx(relative_luminance(black), 0, 1e-6), "black luminance")
	testing.expect(t, approx(relative_luminance(white), 1, 1e-6), "white luminance")
	testing.expect(t, approx(contrast_ratio(black, white), 21, 1e-3), "contrast 21")
	testing.expect(t, approx(contrast_ratio(white, black), 21, 1e-3), "contrast is symmetric")
	testing.expect(t, approx(contrast_ratio(RED, RED), 1, 1e-6), "identical colors contrast 1")
	yellow, _ := rgba_parse_hex("#FDE047")
	indigo, _ := rgba_parse_hex("#1E1B4B")
	testing.expect_value(t, contrasting_ink(yellow, black, white), black)
	testing.expect_value(t, contrasting_ink(indigo, black, white), white)
	// Ties: dark ink wins. Alpha is ignored by luminance.
	faint_black := Rgba{0, 0, 0, 0.25}
	testing.expect_value(t, contrasting_ink(white, black, faint_black), black)
	testing.expect_value(t, contrasting_ink(white, faint_black, black), faint_black)
	// Transfer thresholds are inclusive on the linear branch.
	testing.expect(t, approx(srgb_decode(0.04045), 0.04045 / 12.92, 1e-7), "decode threshold")
	testing.expect(t, approx(srgb_encode(0.0031308), 0.0031308 * 12.92, 1e-7), "encode threshold")
	testing.expect_value(t, srgb_decode(-2), f32(0))
	testing.expect(t, approx(srgb_decode(3), 1, 1e-6), "decode clamps its input")
	testing.expect(t, approx(srgb_encode(9), 1, 1e-6), "encode clamps its input")
	testing.expect(t, approx(srgb_encode(srgb_decode(0.5)), 0.5, 1e-5), "transfer round trip")
}

@(test)
test_oklab_round_trip_mix_and_gamut :: proc(t: ^testing.T) {
	accent, _ := rgba_parse_hex("#2B8AEF")
	round := from_oklab(to_oklab(accent), accent[3])
	for i in 0 ..< 3 {
		testing.expectf(t, approx(round[i], accent[i], 1e-3), "round trip channel %d: %v vs %v", i, round[i], accent[i])
	}
	white, _ := rgba_parse_hex("#FFFFFF")
	at0 := mix_oklab(white, accent, 0)
	at1 := mix_oklab(white, accent, 1)
	for i in 0 ..< 3 {
		testing.expect(t, approx(at0[i], white[i], 1e-3), "t=0 is the first color")
		testing.expect(t, approx(at1[i], accent[i], 1e-3), "t=1 is the second color")
	}
	// t is clamped.
	over := mix_oklab(white, accent, 7)
	under := mix_oklab(white, accent, -7)
	testing.expect(t, approx(over[2], at1[2], 1e-6) && approx(under[2], at0[2], 1e-6), "t clamps to [0,1]")
	// The midpoint is the average in Oklab space (the baseline interpolates there).
	mid := mix_oklab(white, accent, 0.5)
	lw, la, lm := to_oklab(white), to_oklab(accent), to_oklab(mid)
	for i in 0 ..< 3 {
		testing.expectf(t, approx(lm[i], (lw[i] + la[i]) / 2, 5e-3), "midpoint lab[%d]", i)
	}
	// Alpha interpolates separately and is clamped on reconstruction.
	transparent := Rgba{1, 1, 1, 0}
	testing.expect(t, approx(mix_oklab(transparent, Rgba{0, 0, 0, 1}, 0.25)[3], 0.25, 1e-6), "alpha mix")
	testing.expect_value(t, from_oklab([3]f32{0.5, 0, 0}, 4)[3], f32(1))
	testing.expect_value(t, from_oklab([3]f32{0.5, 0, 0}, -4)[3], f32(0))
	// Out-of-gamut Oklab is clipped into [0, 1].
	clipped := from_oklab([3]f32{0.9, 0.35, -0.35}, 0.5)
	for i in 0 ..< 3 {
		testing.expectf(t, clipped[i] >= 0 && clipped[i] <= 1, "channel %d in gamut: %v", i, clipped[i])
	}
	testing.expect_value(t, clipped[3], f32(0.5))
	// Gray axis stays gray and black stays black.
	gray := to_oklab(Rgba{0.5, 0.5, 0.5, 1})
	testing.expect(t, approx(gray[1], 0, 1e-3) && approx(gray[2], 0, 1e-3), "achromatic")
	testing.expect(t, approx(to_oklab(Rgba{0, 0, 0, 1})[0], 0, 1e-6), "black L = 0")
}
