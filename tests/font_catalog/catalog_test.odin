#+test
package font_catalog_tests

// External fixtures for odin/font_catalog. Every expected value is a literal
// written from the pinned GPUI fonts.rs behavior or derived by hand. None is
// computed from production tables, the parser or any host font inventory.

import "core:math"
import "core:strings"
import "core:testing"
import fc "../../odin/font_catalog"
import t "../../odin/typography"

// pick resolves `raw` against a catalog of `names` and compares the decision.
// A nil `names` pointer means no catalog at all.
pick :: proc(tt: ^testing.T, names: []string, raw: string, want_system: bool, want_family: string, with_catalog := true, loc := #caller_location) {
	catalog, status := fc.from_names(names)
	if !testing.expect_value(tt, status, fc.Status.Ok, loc) {
		return
	}
	defer fc.destroy(&catalog)
	chosen: ^fc.Catalog
	if with_catalog {
		chosen = &catalog
	}
	choice, st := fc.resolve_list(chosen, raw)
	if !testing.expect_value(tt, st, fc.Status.Ok, loc) {
		return
	}
	defer fc.choice_destroy(&choice)
	testing.expect_value(tt, choice.system, want_system, loc)
	testing.expect_value(tt, choice.family, want_family, loc)
}

with_menlo :: proc(head: string) -> string {
	return strings.concatenate({head, ", Menlo"}, context.temp_allocator)
}

@(test)
pinned_gpui_catalog ::proc(tt: ^testing.T) {
	installed := []string{"Helvetica Neue", "Menlo", "Hiragino Sans"}
	pick(tt, installed, "\"Missing Font\", 'hiragino sans', Menlo", false, "Hiragino Sans")
	pick(tt, installed, "monospace", false, "Menlo")
	pick(tt, installed, "system-ui, Menlo", true, "")
	pick(tt, installed, "NonExistentOnly", true, "")
}

@(test)
pinned_style_bridge :: proc(tt: ^testing.T) {
	catalog, status := fc.from_names([]string{"Menlo", "Georgia"})
	testing.expect_value(tt, status, fc.Status.Ok)
	defer fc.destroy(&catalog)
	spec := t.italic(t.mono(t.text_style(13, 600)))
	style, st := fc.resolve_style(&catalog, spec)
	testing.expect_value(tt, st, fc.Status.Ok)
	defer fc.style_destroy(&style)
	testing.expect_value(tt, style.system, false)
	testing.expect_value(tt, style.family, "Menlo")
	testing.expect_value(tt, style.weight, f32(600))
	testing.expect_value(tt, style.italic, true)
	testing.expect_value(tt, style.size, f32(13))
}

@(test)
every_alias_in_mixed_case :: proc(tt: ^testing.T) {
	for alias in ([]string{"System-UI", "-Apple-System", "BlinkMacSystemFont", ".AppleSystemUIFont"}) {
		// An alias stops at system even when a family of that name is installed.
		pick(tt, []string{"Menlo", alias}, alias, true, "")
		pick(tt, []string{"Menlo"}, with_menlo(alias), true, "")
	}
	for alias in ([]string{"Sans-Serif", "UI-SANS-SERIF"}) {
		pick(tt, []string{"Arial", "Menlo"}, alias, false, "Arial")
	}
	for alias in ([]string{"SERIF", "Ui-Serif"}) {
		pick(tt, []string{"Palatino"}, alias, false, "Palatino")
	}
	for alias in ([]string{"Monospace", "UI-Monospace", "SF Mono"}) {
		pick(tt, []string{"Consolas", "Courier New"}, alias, false, "Consolas")
	}
	for alias in ([]string{"SF PRO", "sf pro text", "SF Pro Display", "San Francisco"}) {
		pick(tt, []string{"Menlo"}, with_menlo(alias), true, "")
		pick(tt, []string{"Menlo", alias}, alias, false, alias)
	}
}

@(test)
generic_ranks_pick_first_available :: proc(tt: ^testing.T) {
	sans := []string{"Helvetica Neue", "Inter", "Arial", "Segoe UI"}
	serif := []string{"Georgia", "New York", "Times New Roman", "Palatino"}
	mono := []string{"SF Mono", "Menlo", "JetBrains Mono", "Monaco", "Cascadia Mono", "Consolas", "Courier New"}
	chains := [3][]string{sans, serif, mono}
	generics := [3]string{"sans-serif", "serif", "monospace"}
	for chain, kind in chains {
		for rank in 0 ..< len(chain) {
			// Names before `rank` are absent. Later ones are installed in reverse.
			installed := make([dynamic]string, context.temp_allocator)
			for i := len(chain) - 1; i >= rank; i -= 1 {
				append(&installed, chain[i])
			}
			pick(tt, installed[:], generics[kind], false, chain[rank])
		}
		// Every chain empty, then a later token hits.
		if kind == 2 {
			pick(tt, []string{"Menlo"}, generics[kind], false, "Menlo")
		} else {
			pick(tt, []string{"Menlo"}, with_menlo(generics[kind]), false, "Menlo")
		}
		pick(tt, []string{"Unrelated"}, generics[kind], true, "")
	}
}

@(test)
literal_generic_does_not_replace_the_table :: proc(tt: ^testing.T) {
	// An installed family literally named serif is not consulted for the alias.
	pick(tt, []string{"serif", "Menlo"}, "serif, Menlo", false, "Menlo")
	pick(tt, []string{"serif"}, "serif", true, "")
	// Near misses of system aliases are ordinary names.
	pick(tt, []string{"Menlo"}, "system, Menlo", false, "Menlo")
	pick(tt, []string{"SF Pro"}, "sf pro", false, "SF Pro")
	pick(tt, []string{}, "sf pro", true, "")
	// SF Mono absent with Menlo present.
	pick(tt, []string{"Menlo"}, "sf mono", false, "Menlo")
	// SF Mono literal installed resolves like the table head.
	pick(tt, []string{"SF Mono", "Menlo"}, "ui-monospace", false, "SF Mono")
}

@(test)
direct_lookup_trims_and_folds :: proc(tt: ^testing.T) {
	catalog, status := fc.from_names([]string{"  ", " ", "Inter", "INTER", " Menlo  ", ""})
	testing.expect_value(tt, status, fc.Status.Ok)
	defer fc.destroy(&catalog)
	testing.expect_value(tt, fc.count(&catalog), 2)
	for query in ([]string{"", "  ", " ", "\t"}) {
		_, found, st := fc.lookup(&catalog, query)
		testing.expect_value(tt, found, false)
		testing.expect_value(tt, st, fc.Status.Ok)
	}
	name, found, _ := fc.lookup(&catalog, "  inTER ")
	testing.expect_value(tt, found, true)
	testing.expect_value(tt, name, "Inter")
	name, found, _ = fc.lookup(&catalog, "menlo")
	testing.expect_value(tt, name, "Menlo")
	// Lookup does nothing syntactic: quotes and commas stay.
	_, found, _ = fc.lookup(&catalog, "\"Inter\"")
	testing.expect_value(tt, found, false)
	// A nil catalog is a miss.
	_, found, _ = fc.lookup(nil, "Inter")
	testing.expect_value(tt, found, false)
}

@(test)
first_spelling_wins_in_both_orders :: proc(tt: ^testing.T) {
	pick(tt, []string{"Inter", "INTER"}, "inter", false, "Inter")
	pick(tt, []string{"INTER", "Inter"}, "inter", false, "INTER")
}

lookup_is :: proc(tt: ^testing.T, installed: string, query: string, want_found: bool, loc := #caller_location) {
	catalog, status := fc.from_names([]string{installed})
	testing.expect_value(tt, status, fc.Status.Ok, loc)
	defer fc.destroy(&catalog)
	name, found, _ := fc.lookup(&catalog, query)
	testing.expect_value(tt, found, want_found, loc)
	if want_found {
		testing.expect_value(tt, name, installed, loc)
	}
}

@(test)
unicode_case_is_rust_lowercase_only :: proc(tt: ^testing.T) {
	// U+0130 lowercases to i + U+0307.
	lookup_is(tt, "İstanbul", "i̇stanbul", true)
	lookup_is(tt, "İstanbul", "istanbul", false)
	lookup_is(tt, "istanbul", "İstanbul", false)
	// Final sigma depends on context.
	lookup_is(tt, "ος", "ΟΣ", true)
	lookup_is(tt, "οσ", "ΟΣ", false)
	lookup_is(tt, "ΟΣ", "ος", true)
	lookup_is(tt, "οσ", "ος", false)
	// No case folding or normalization.
	lookup_is(tt, "ß", "ss", false)
	lookup_is(tt, "SS", "ß", false)
	lookup_is(tt, "ß", "ß", true)
	lookup_is(tt, "é", "é", false)
	lookup_is(tt, "é", "É", true)
	lookup_is(tt, "É", "é", true)
}

@(test)
list_parsing_edges :: proc(tt: ^testing.T) {
	pick(tt, []string{"A, B", "Menlo"}, "\"A, B\", Menlo", false, "A, B")
	pick(tt, []string{"Menlo"}, "\"Menlo", false, "Menlo")
	pick(tt, []string{"Men'lo"}, "\"Men'lo\"", false, "Men'lo")
	pick(tt, []string{"a\\b"}, "a\\b", false, "a\\b")
	pick(tt, []string{"Menlo"}, "\x01\x02, Menlo", false, "Menlo")
	pick(tt, []string{"Menlo"}, "Missing, missing, MISSING, Menlo", false, "Menlo")
	pick(tt, []string{"Menlo"}, "", true, "")
	pick(tt, []string{"Menlo"}, " , ,\"\", ''", true, "")
	// An embedded control character is not discarded from a name.
	pick(tt, []string{"Me\x01nlo"}, "Me\x01nlo", false, "Me\x01nlo")
}

@(test)
nil_versus_empty_catalog :: proc(tt: ^testing.T) {
	// No catalog takes the first literal, aliases included.
	pick(tt, nil, "system-ui, Menlo", false, "system-ui", false)
	pick(tt, nil, "\"Missing Font\", Menlo", false, "Missing Font", false)
	pick(tt, nil, "", true, "", false)
	// An empty catalog still runs the table.
	pick(tt, nil, "system-ui, Menlo", true, "")
	pick(tt, nil, "Menlo", true, "")
	pick(tt, nil, "serif", true, "")
	pick(tt, nil, "sf pro", true, "")
}

expect_style :: proc(tt: ^testing.T, cat: ^fc.Catalog, spec: t.Text_Style_Spec, sans, serif_name, mono: ^string, want_system: bool, want: string, loc := #caller_location) {
	style, st := fc.resolve_style(cat, spec, sans, serif_name, mono)
	defer fc.style_destroy(&style)
	testing.expect_value(tt, st, fc.Status.Ok, loc)
	testing.expect_value(tt, style.system, want_system, loc)
	testing.expect_value(tt, style.family, want, loc)
}

@(test)
slot_overrides_and_defaults ::proc(tt: ^testing.T) {
	catalog, _ := fc.from_names([]string{"Arial", "Georgia", "Menlo", "Hiragino Sans"})
	defer fc.destroy(&catalog)
	override_menlo := "Menlo"
	override_empty := ""
	invalid := "\xff"
	check :: expect_style
	sans_spec := t.text_style(14, 400)
	sans_spec.family = t.Font_Slot{kind = .Sans}
	serif_spec := t.serif(t.text_style(14, 400))
	mono_spec := t.mono(t.text_style(14, 400))
	check(tt, &catalog, sans_spec, nil, nil, nil, false, "Arial")
	check(tt, &catalog, serif_spec, nil, nil, nil, false, "Georgia")
	check(tt, &catalog, mono_spec, nil, nil, nil, false, "Menlo")
	// A present override replaces only its own slot.
	check(tt, &catalog, sans_spec, &override_menlo, nil, nil, false, "Menlo")
	check(tt, &catalog, serif_spec, &override_menlo, nil, nil, false, "Georgia")
	check(tt, &catalog, mono_spec, nil, nil, &override_empty, true, "")
	check(tt, &catalog, sans_spec, &override_empty, nil, nil, true, "")
	// Invalid defaults of unused slots do not matter.
	check(tt, &catalog, mono_spec, &invalid, &invalid, nil, false, "Menlo")
	// System bypasses parsing entirely.
	check(tt, &catalog, t.text_style(14, 400), &invalid, &invalid, &invalid, true, "")
	// A named list uses its own list.
	named, nst := t.named_font("\"Missing\", hiragino sans")
	testing.expect_value(tt, nst, t.Status.Ok)
	check(tt, &catalog, t.with_family(t.text_style(14, 400), named), &override_menlo, nil, nil, false, "Hiragino Sans")
	// An invalid selected override is an error and not a miss.
	_, st := fc.resolve_style(&catalog, sans_spec, &invalid)
	testing.expect_value(tt, st, fc.Status.Invalid_UTF8)
	// No catalog: first literal of the selected slot.
	check(tt, nil, mono_spec, nil, nil, nil, false, "monospace")
	check(tt, nil, sans_spec, &override_empty, nil, nil, true, "")
}

@(test)
weights_clamp_without_rounding :: proc(tt: ^testing.T) {
	inf := math.inf_f32(1)
	nan := math.nan_f32()
	cases := [?][2]f32{{0, 100}, {100, 100}, {599.5, 599.5}, {600, 600}, {900, 900}, {901, 900}, {inf, 900}, {-inf, 100}, {-5, 100}}
	for item in cases {
		for italic in ([2]bool{false, true}) {
			spec := t.text_style(13.5, item[0])
			spec.italic = italic
			spec.tracking = 0.25
			spec.line_height = 21
			style, st := fc.resolve_style(nil, spec)
			defer fc.style_destroy(&style)
			testing.expect_value(tt, st, fc.Status.Ok)
			testing.expect_value(tt, style.weight, item[1])
			testing.expect_value(tt, style.italic, italic)
			testing.expect_value(tt, style.size, f32(13.5))
			testing.expect_value(tt, style.tracking, f32(0.25))
			testing.expect_value(tt, style.line_height, f32(21))
		}
	}
	testing.expect(tt, math.is_nan(fc.clamp_weight(nan)))
}

near :: proc(a, b: f32) -> bool {
	return abs(a - b) <= 1e-6
}

hue_near :: proc(a, b: f32) -> bool {
	d := abs(a - b)
	return min(d, 1 - d) <= 1e-6
}

expect_hsla :: proc(tt: ^testing.T, rgba: fc.Rgba, want: fc.Hsla, loc := #caller_location) {
	got, st := fc.to_hsla(rgba)
	testing.expect_value(tt, st, fc.Status.Ok, loc)
	testing.expectf(tt, hue_near(got[0], want[0]) && near(got[1], want[1]) && near(got[2], want[2]), "rgba %v gave %v, want %v", rgba, got, want, loc = loc)
	testing.expect_value(tt, got[3], want[3], loc)
}

@(test)
color_projection_fixtures :: proc(tt: ^testing.T) {
	third := f32(1.0) / 3
	expect_hsla(tt, {0, 0, 0, 1}, {0, 0, 0, 1})
	expect_hsla(tt, {1, 1, 1, 1}, {0, 0, 1, 1})
	expect_hsla(tt, {0.5, 0.5, 0.5, 1}, {0, 0, 0.5, 1})
	expect_hsla(tt, {1, 0, 0, 1}, {0, 1, 0.5, 1})
	expect_hsla(tt, {0, 1, 0, 1}, {third, 1, 0.5, 1})
	expect_hsla(tt, {0, 0, 1, 1}, {2 * third, 1, 0.5, 1})
	// Tied maxima take the first in red, green, blue order.
	expect_hsla(tt, {1, 1, 0, 1}, {1.0 / 6, 1, 0.5, 1})
	expect_hsla(tt, {0, 1, 1, 1}, {0.5, 1, 0.5, 1})
	expect_hsla(tt, {1, 0, 1, 1}, {5.0 / 6, 1, 0.5, 1})
	expect_hsla(tt, {0.75, 0.25, 0.5, 0.375}, {11.0 / 12, 0.5, 0.5, 0.375})
	// Alpha zero keeps its channels in the source color and projects hue.
	expect_hsla(tt, {1, 0, 0, 0}, {0, 1, 0.5, 0})
	got, _ := fc.to_hsla({0.25, 0.5, 0.75, 1})
	testing.expect_value(tt, got[3], f32(1))
}

// rgb_from_hsl is the textbook sector inverse, written independently of to_hsla.
rgb_from_hsl :: proc(h, s, l: f64) -> [3]f64 {
	c := (1 - abs(2 * l - 1)) * s
	sector := h * 6
	x := c * (1 - abs(sector - 2 * math.floor(sector / 2) - 1))
	m := l - c / 2
	rgb: [3]f64
	switch int(math.floor(sector)) {
	case 0:
		rgb = {c, x, 0}
	case 1:
		rgb = {x, c, 0}
	case 2:
		rgb = {0, c, x}
	case 3:
		rgb = {0, x, c}
	case 4:
		rgb = {x, 0, c}
	case:
		rgb = {c, 0, x}
	}
	return {rgb[0] + m, rgb[1] + m, rgb[2] + m}
}

@(test)
color_projection_round_trips_on_a_grid :: proc(tt: ^testing.T) {
	levels := [?]f32{0, 0.125, 0.25, 0.5, 0.75, 1}
	alphas := [?]f32{0, 0.375, 1}
	for r in levels {
		for g in levels {
			for b in levels {
				for a in alphas {
					got, st := fc.to_hsla({r, g, b, a})
					testing.expect_value(tt, st, fc.Status.Ok)
					testing.expect_value(tt, got[3], a)
					testing.expectf(tt, got[0] >= 0 && got[0] < 1 && got[1] >= 0 && got[1] <= 1 && got[2] >= 0 && got[2] <= 1, "out of range %v for %v", got, [3]f32{r, g, b})
					back := rgb_from_hsl(f64(got[0]), f64(got[1]), f64(got[2]))
					want := [3]f32{r, g, b}
					for i in 0 ..< 3 {
						testing.expectf(tt, abs(f32(back[i]) - want[i]) <= 1e-5, "rgb %v round trip gave %v", want, back)
					}
				}
			}
		}
	}
}

@(test)
color_boundaries_are_inclusive_and_neighbors_reject :: proc(tt: ^testing.T) {
	below := transmute(f32)u32(0x80000001) // smallest negative subnormal
	above := transmute(f32)(transmute(u32)f32(1) + 1) // next float above one
	negative_zero := transmute(f32)u32(0x80000000)
	testing.expect_value(tt, fc.validate_color({negative_zero, 0, 1, 1}), fc.Status.Ok)
	for slot in 0 ..< 4 {
		for bad in ([2]f32{below, above}) {
			color := fc.Rgba{0.5, 0.5, 0.5, 0.5}
			color[slot] = bad
			testing.expect_value(tt, fc.validate_color(color), fc.Status.Invalid_Color)
			_, st := fc.to_hsla(color)
			testing.expect_value(tt, st, fc.Status.Invalid_Color)
		}
	}
	// A rejected input yields a zero projection, never partial channels.
	out, _ := fc.to_hsla({above, 0, 0, 1})
	testing.expect_value(tt, out, fc.Hsla{})
}

@(test)
color_rejects_invalid_input :: proc(tt: ^testing.T) {
	nan := math.nan_f32()
	inf := math.inf_f32(1)
	for bad in ([]fc.Rgba{{nan, 0, 0, 1}, {0, inf, 0, 1}, {0, 0, -0.01, 1}, {0, 0, 0, 1.01}, {0, 0, 0, nan}}) {
		_, st := fc.to_hsla(bad)
		testing.expect_value(tt, st, fc.Status.Invalid_Color)
		testing.expect_value(tt, fc.validate_color(bad), fc.Status.Invalid_Color)
	}
	testing.expect_value(tt, fc.validate_color({0, 0, 0, 0}), fc.Status.Ok)
	testing.expect_value(tt, fc.validate_color({1, 1, 1, 1}), fc.Status.Ok)
}

@(test)
color_refuses_nonfinite_values_on_every_channel :: proc(tt: ^testing.T) {
	nonfinite := [3]f32{math.nan_f32(), math.inf_f32(1), math.inf_f32(-1)}
	for slot in 0 ..< 4 {
		for bad in nonfinite {
			color := fc.Rgba{0.25, 0.5, 0.75, 0.5}
			color[slot] = bad
			testing.expect_value(tt, fc.validate_color(color), fc.Status.Invalid_Color)
			out, st := fc.to_hsla(color)
			testing.expectf(tt, st == fc.Status.Invalid_Color, "channel %d value %v gave %v", slot, bad, st)
			testing.expectf(tt, out == fc.Hsla{}, "channel %d value %v projected %v", slot, bad, out)
		}
	}
}

// bits_f32 builds literal f32 values from IEEE 754 bit patterns so that the
// expectations below never depend on production arithmetic.
bits_f32 :: proc(bits: u32) -> f32 {
	return transmute(f32)bits
}

// expect_exact_hsla compares status, strict ranges, exact bits of S, L, alpha
// and hue within 1e-6 turns, or exactly when exact_hue is set.
expect_exact_hsla :: proc(tt: ^testing.T, rgba: fc.Rgba, hue: f32, sat, light: f32, exact_hue := false, loc := #caller_location) {
	got, st := fc.to_hsla(rgba)
	if !testing.expect_value(tt, st, fc.Status.Ok, loc) {
		return
	}
	testing.expectf(tt, got[0] >= 0 && got[0] < 1 && got[1] >= 0 && got[1] <= 1 && got[2] >= 0 && got[2] <= 1, "out of range %v for %v", got, rgba, loc = loc)
	testing.expect_value(tt, transmute(u32)got[3], transmute(u32)rgba[3], loc)
	testing.expectf(tt, transmute(u32)got[1] == transmute(u32)sat, "rgba %v saturation %v, want %v", rgba, got[1], sat, loc = loc)
	testing.expectf(tt, transmute(u32)got[2] == transmute(u32)light, "rgba %v lightness %v, want %v", rgba, got[2], light, loc = loc)
	if exact_hue {
		testing.expectf(tt, transmute(u32)got[0] == transmute(u32)hue, "rgba %v hue %v, want %v", rgba, got[0], hue, loc = loc)
	} else {
		testing.expectf(tt, hue_near(got[0], hue), "rgba %v hue %v, want %v", rgba, got[0], hue, loc = loc)
	}
}

@(test)
color_dark_and_light_extrema_keep_mathematical_saturation :: proc(tt: ^testing.T) {
	t_min := bits_f32(0x00000001) // 2^-149
	one_minus_u := bits_f32(0x3F7FFFFF)
	half_plus_u := bits_f32(0x3F000001)
	tiny_one := bits_f32(0x33000000) // 2^-25
	// Dark extrema. Lightness rounds to black but saturation stays one.
	expect_exact_hsla(tt, {t_min, 0, 0, 1}, 0, 1, 0, true)
	expect_exact_hsla(tt, {t_min, t_min, 0, 1}, 1.0 / 6, 1, 0)
	// Hue just below one narrows to one and must map to exactly zero.
	expect_exact_hsla(tt, {1, 0, t_min, 1}, 0, 1, 0.5, true)
	expect_exact_hsla(tt, {1, 0, tiny_one, 1}, 0, 1, 0.5, true)
	// Light extreme next to white keeps full saturation at rounded L = 1.
	expect_exact_hsla(tt, {one_minus_u, 1, 1, 1}, 0.5, 1, 1)
	// Near tie with spread u = 2^-24 has saturation u / (1 - u). Its excess over u
	// is more than half an f32 step, so it rounds to the next value above u.
	expect_exact_hsla(tt, {0.5, half_plus_u, 0.5, 1}, 1.0 / 3, bits_f32(0x33800001), 0.5)
	// Greys stay at zero hue and saturation.
	expect_exact_hsla(tt, {t_min, t_min, t_min, 1}, 0, 0, t_min, true)
	expect_exact_hsla(tt, {one_minus_u, one_minus_u, one_minus_u, 1}, 0, 0, one_minus_u, true)
}

@(test)
color_partial_saturation_covers_every_hue_sector :: proc(tt: ^testing.T) {
	t_min := bits_f32(0x00000001)
	triplets := [2][3]f32{
		{3 * t_min, 2 * t_min, t_min},
		{bits_f32(0x3F7FFFFF), bits_f32(0x3F7FFFFE), bits_f32(0x3F7FFFFD)},
	}
	// Orders abc, bac, cab, cba, bca, acb sit at 1, 3, 5, 7, 9, 11 twelfths.
	orders := [6][3]int{{0, 1, 2}, {1, 0, 2}, {2, 0, 1}, {2, 1, 0}, {1, 2, 0}, {0, 2, 1}}
	for triplet in triplets {
		for order, i in orders {
			rgba := fc.Rgba{triplet[order[0]], triplet[order[1]], triplet[order[2]], 1}
			expect_exact_hsla(tt, rgba, f32(2 * i + 1) / 12, 0.5, triplet[1])
		}
	}
}

@(test)
color_projection_preserves_alpha_bits_for_extrema :: proc(tt: ^testing.T) {
	negative_zero := bits_f32(0x80000000)
	t_min := bits_f32(0x00000001)
	for alpha in ([]f32{0, negative_zero, t_min, 0.375, bits_f32(0x3F7FFFFF), 1}) {
		expect_exact_hsla(tt, {t_min, 0, 0, alpha}, 0, 1, 0, true)
		expect_exact_hsla(tt, {1, 0, t_min, alpha}, 0, 1, 0.5, true)
		expect_exact_hsla(tt, {0.75, 0.25, 0.5, alpha}, 11.0 / 12, 0.5, 0.5)
	}
	// Negative zero alpha on black keeps its sign bit.
	expect_exact_hsla(tt, {0, 0, 0, negative_zero}, 0, 0, 0, true)
}

@(test)
invalid_utf8_is_an_error_not_a_miss :: proc(tt: ^testing.T) {
	_, status := fc.from_names([]string{"Menlo", "\xff"})
	testing.expect_value(tt, status, fc.Status.Invalid_UTF8)
	catalog, _ := fc.from_names([]string{"Menlo"})
	defer fc.destroy(&catalog)
	_, found, st := fc.lookup(&catalog, "\xc3")
	testing.expect_value(tt, found, false)
	testing.expect_value(tt, st, fc.Status.Invalid_UTF8)
	_, rst := fc.resolve_list(&catalog, "Menlo, \xff")
	testing.expect_value(tt, rst, fc.Status.Invalid_UTF8)
}

@(test)
replacement_keeps_old_catalog_on_failure :: proc(tt: ^testing.T) {
	catalog, _ := fc.from_names([]string{"Menlo"})
	defer fc.destroy(&catalog)
	testing.expect_value(tt, fc.replace(&catalog, []string{"Georgia", "\xff"}), fc.Status.Invalid_UTF8)
	name, found, _ := fc.lookup(&catalog, "menlo")
	testing.expect_value(tt, found, true)
	testing.expect_value(tt, name, "Menlo")
	testing.expect_value(tt, fc.replace(&catalog, []string{"Georgia"}), fc.Status.Ok)
	_, found, _ = fc.lookup(&catalog, "menlo")
	testing.expect_value(tt, found, false)
	name, found, _ = fc.lookup(&catalog, "GEORGIA")
	testing.expect_value(tt, name, "Georgia")
	// Repeated destroy and the zero value are safe.
	fc.destroy(&catalog)
	fc.destroy(&catalog)
	testing.expect_value(tt, fc.count(&catalog), 0)
}

@(test)
inputs_may_be_poisoned_after_build :: proc(tt: ^testing.T) {
	buffer := []u8{'M', 'e', 'n', 'l', 'o', ',', ' ', 'I', 'n', 't', 'e', 'r'}
	names := []string{string(buffer[0:5]), string(buffer[7:12])}
	catalog, _ := fc.from_names(names)
	defer fc.destroy(&catalog)
	choice, _ := fc.resolve_list(&catalog, "inter")
	defer fc.choice_destroy(&choice)
	for i in 0 ..< len(buffer) {
		buffer[i] = 0xAA
	}
	// The catalog and the choice own their bytes.
	name, found, _ := fc.lookup(&catalog, "menlo")
	testing.expect_value(tt, found, true)
	testing.expect_value(tt, name, "Menlo")
	testing.expect_value(tt, choice.family, "Inter")
}

@(test)
large_duplicate_heavy_input :: proc(tt: ^testing.T) {
	names := make([]string, 4096, context.temp_allocator)
	for i in 0 ..< len(names) {
		names[i] = "Repeat" if i % 2 == 0 else "REPEAT"
	}
	catalog, status := fc.from_names(names)
	testing.expect_value(tt, status, fc.Status.Ok)
	defer fc.destroy(&catalog)
	testing.expect_value(tt, fc.count(&catalog), 1)
	name, _, _ := fc.lookup(&catalog, "repeat")
	testing.expect_value(tt, name, "Repeat")
}

// Exhaustive short vectors over {miss, system, installed A, installed B}. The
// expected result is the first non-miss of the Lean model (odin/font_catalog/
// proofs/Verified.lean), re-stated here without the production code.
@(test)
exhaustive_vectors_follow_the_lean_selection :: proc(tt: ^testing.T) {
	tokens := [4]string{"Absent One", "System-UI", "menlo", "GEORGIA"}
	canonical := [4]string{"", "", "Menlo", "Georgia"}
	catalog, _ := fc.from_names([]string{"Menlo", "Georgia"})
	defer fc.destroy(&catalog)
	checked := 0
	for length in 0 ..= 5 {
		total := 1
		for _ in 0 ..< length {
			total *= 4
		}
		for code in 0 ..< total {
			digits: [5]int
			rest := code
			for i in 0 ..< length {
				digits[i] = rest % 4
				rest /= 4
			}
			raw := strings.builder_make(context.temp_allocator)
			want := 1 // every token missed selects the system face
			decided := false
			for i in 0 ..< length {
				if i > 0 {
					strings.write_byte(&raw, ',')
				}
				strings.write_string(&raw, tokens[digits[i]])
				if !decided && digits[i] != 0 {
					want = digits[i]
					decided = true
				}
			}
			choice, st := fc.resolve_list(&catalog, strings.to_string(raw))
			testing.expect_value(tt, st, fc.Status.Ok)
			testing.expect_value(tt, choice.system, want < 2)
			testing.expect_value(tt, choice.family, canonical[want])
			fc.choice_destroy(&choice)
			checked += 1
		}
	}
	testing.expect_value(tt, checked, 1365)
}

// A valid color just below red has an f64 hue of 1 - 1e-8/6, which rounds to f32 1.0 when
// narrowed. The hue must stay in [0, 1).
@(test)
to_hsla_hue_never_reaches_one_after_narrowing :: proc(tt: ^testing.T) {
	blues := [?]f32{1e-8, 1e-10, 1e-12, 1e-30}
	for blue in blues {
		got, st := fc.to_hsla(fc.Rgba{1, 0, blue, 1})
		testing.expect_value(tt, st, fc.Status.Ok)
		testing.expectf(tt, got[0] >= 0 && got[0] < 1, "hue %v for blue %v", got[0], blue)
		testing.expectf(tt, got[1] >= 0 && got[1] <= 1, "saturation %v", got[1])
	}
}
