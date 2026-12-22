#+build darwin
#+test
package rich_layout

// Deterministic ranking tests and native checks of numeric weight matching on
// the system UI font, the variable font every macOS install provides.

import "base:runtime"
import "core:math"
import "core:testing"
import CF "core:sys/darwin/CoreFoundation"
import CG "core:sys/darwin/CoreGraphics"
import CT "core:sys/darwin/CoreText"
import NS "core:sys/darwin/Foundation"
import t "../typography"

@(test)
weight_tables_traits_and_axes_reject_adversarial_values :: proc(tt: ^testing.T) {
	_, short := os2_weight([]u8{0, 0, 0, 0, 1})
	testing.expect(tt, !short)
	value, ok := os2_weight([]u8{0, 0, 0, 0, 0x02, 0xBC})
	testing.expect(tt, ok && value == 700)
	for bad in ([][2]u8{{0, 0}, {0x03, 0xE9}, {0xFF, 0xFF}}) {
		table := [6]u8{0, 0, 0, 0, bad[0], bad[1]}
		_, accepted := os2_weight(table[:])
		testing.expect(tt, !accepted)
	}
	for item in ([][2]f64{{-1, 100}, {-0.8, 100}, {0, 400}, {0.23, 500}, {0.4, 700}, {0.62, 900}, {1, 900}}) {
		got, known := trait_weight(item[0])
		testing.expect(tt, known)
		testing.expect(tt, abs(got - item[1]) < 1e-9)
	}
	between, _ := trait_weight(-0.2)
	testing.expect(tt, between > 300 && between < 400)
	nan := f64(math.nan_f32())
	_, nan_trait := trait_weight(nan)
	testing.expect(tt, !nan_trait)

	testing.expect(tt, valid_wght_axis(100, 400, 900))
	testing.expect(tt, valid_wght_axis(300, 300, 700))
	for bad in ([][3]f64{{900, 400, 100}, {0.48, 1, 3.2}, {100, 950, 900}, {100, 400, 1001}, {nan, 400, 900}, {100, nan, 900}, {100, 400, nan}}) {
		testing.expect(tt, !valid_wght_axis(bad[0], bad[1], bad[2]))
	}
}

// ranked builds a static candidate as rank_of would.
ranked :: proc(wanted, supported: f64, name: string, slant_miss := false, weighted := true, width: f64 = 0) -> (rank: Font_Rank) {
	rank.slant_miss, rank.weighted, rank.width = slant_miss, weighted, width
	if weighted {
		rank.supported, rank.distance = supported, abs(supported - wanted)
	}
	rank.name_len = copy(rank.name[:], name)
	return
}

winner :: proc(candidates: []Font_Rank) -> string {
	best := 0
	for index in 1 ..< len(candidates) {
		if rank_better(&candidates[index], &candidates[best]) {
			best = index
		}
	}
	return string(candidates[best].name[:candidates[best].name_len])
}

@(test)
ranking_orders_slant_distance_lower_weight_width_and_name :: proc(tt: ^testing.T) {
	// Every rotation of an unordered candidate set picks the same face.
	set := [?]Font_Rank {
		ranked(550, 700, "bold"),
		ranked(550, 400, "b-regular"),
		ranked(550, 400, "a-condensed", width = 0.2),
		ranked(550, 400, "a-regular"),
		ranked(550, 550, "italic", slant_miss = true),
		ranked(550, 0, "unknown", weighted = false),
	}
	for _ in 0 ..< len(set) {
		testing.expect_value(tt, winner(set[:]), "a-regular")
		first := set[0]
		copy(set[:], set[1:])
		set[len(set) - 1] = first
	}
	above := [?]Font_Rank{ranked(550.5, 400, "r"), ranked(550.5, 700, "b")}
	testing.expect_value(tt, winner(above[:]), "b")
	single := [?]Font_Rank{ranked(900, 100, "only")}
	testing.expect_value(tt, winner(single[:]), "only")
	// Without italic faces the available slant is still ranked by weight.
	missing := [?]Font_Rank{ranked(700, 400, "r", slant_miss = true), ranked(700, 700, "b", slant_miss = true)}
	testing.expect_value(tt, winner(missing[:]), "b")
	// Unknown weights never replace the base.
	unknown := [?]Font_Rank{ranked(700, 0, "z-base", weighted = false), ranked(700, 0, "a", weighted = false)}
	testing.expect_value(tt, winner(unknown[:]), "z-base")
}

// wght_key is an owned CFNumber holding the axis tag.
wght_key :: proc() -> rawptr {
	tag := i64(0x77676874)
	return cf_number_create(nil, NUMBER_SINT64, &tag)
}

// test_coordinate reads the wght coordinate without the production helpers.
// The system font omits it only at its default of 400.
test_coordinate :: proc(font: rawptr) -> f64 {
	value: f64 = 400
	variation := ct_font_variation(font)
	if variation == nil {
		return value
	}
	defer CF.Release(auto_cast variation)
	key := wght_key()
	defer CF.Release(auto_cast key)
	if number := cf_dictionary_value(variation, key); number != nil {
		cf_number_value(number, NUMBER_DOUBLE, &value)
	}
	return value
}

reference_coordinate :: proc(tt: ^testing.T, weight: f64) -> f64 {
	base := rawptr(CT.FontCreateUIFontForLanguage(.System, 16, nil))
	defer CF.Release(auto_cast base)
	descriptor := ct_font_descriptor(base)
	defer CF.Release(auto_cast descriptor)
	key := wght_key()
	defer CF.Release(auto_cast key)
	varied := ct_descriptor_variation(descriptor, key, CG.Float(weight))
	defer CF.Release(auto_cast varied)
	font := ct_font_copy_attributes(base, 16, nil, varied)
	if !testing.expect(tt, font != nil) {
		return 0
	}
	defer CF.Release(auto_cast font)
	return test_coordinate(font)
}

@(test)
system_font_receives_numeric_coordinates :: proc(tt: ^testing.T) {
	NS.scoped_autoreleasepool()
	start := cf_ledger_snapshot()
	nf: Native_Fonts
	spec := t.Text_Style_Spec{size = 16, weight = 400, line_height = 20}
	if !testing.expect_value(tt, native_fonts_init(&nf, spec, context.allocator, ""), Error.None) {
		return
	}
	weights := [?]f32{100, 250, 450.25, 450.75, 650, 900}
	seen: [len(weights)]f64
	for weight, index in weights {
		for italic in ([]bool{false, true}) {
			font, err := font_for(&nf, 16, weight, italic)
			if !testing.expect_value(tt, err, Error.None) {
				continue
			}
			got := test_coordinate(font)
			want := reference_coordinate(tt, f64(weight))
			testing.expectf(tt, abs(got - want) < 0.01, "weight %v italic %v: coordinate %v, reference %v", weight, italic, got, want)
			testing.expect_value(tt, ct_font_symbolic(font) & 1 != 0, italic)
			if !italic {
				seen[index] = got
			}
		}
	}
	for index in 1 ..< len(seen) {
		testing.expectf(tt, seen[index] > seen[index - 1], "coordinates must stay distinct and ordered: %v", seen)
	}

	// Repeats hit, adjacent f32 requests and clamped endpoints keep exact keys.
	count := len(nf.fonts)
	first, _ := font_for(&nf, 16, 650, false)
	again, _ := font_for(&nf, 16, 650, false)
	testing.expect(tt, first == again)
	testing.expect_value(tt, len(nf.fonts), count)
	font_for(&nf, 16, transmute(f32)(transmute(u32)f32(650) + 1), false)
	testing.expect_value(tt, len(nf.fonts), count + 1)
	font_for(&nf, 16, max(f32), false)
	testing.expect_value(tt, len(nf.fonts), count + 1)
	for bad in ([]f32{math.nan_f32(), math.inf_f32(1), math.inf_f32(-1)}) {
		font, err := font_for(&nf, 16, bad, false)
		testing.expect(tt, font == nil)
		testing.expect_value(tt, err, Error.Invalid_Data)
	}
	testing.expect_value(tt, len(nf.fonts), count + 1)

	// Regular and bold keep the trait-derived names that painters can recreate.
	for italic in ([]bool{false, true}) {
		for bold in ([]bool{false, true}) {
			traits: u32 = (1 if italic else 0) | (2 if bold else 0)
			base := rawptr(CT.FontCreateUIFontForLanguage(.System, 16, nil))
			defer CF.Release(auto_cast base)
			reference := ct_font_copy_traits(base, 16, nil, traits, 3)
			if !testing.expect(tt, reference != nil) {
				continue
			}
			defer CF.Release(auto_cast reference)
			font, err := font_for(&nf, 16, 700 if bold else 400, italic)
			testing.expect_value(tt, err, Error.None)
			want := ct_font_postscript(reference)
			got := ct_font_postscript(font)
			testing.expectf(tt, cf_equal(want, got) != 0, "bold %v italic %v selected another face", bold, italic)
			CF.Release(auto_cast want)
			CF.Release(auto_cast got)
		}
	}
	native_fonts_destroy(&nf)
	acquired, released := cf_ledger_balance(start, cf_ledger_snapshot())
	testing.expect_value(tt, released, acquired)
}

failing_font_allocator :: proc(data: rawptr, mode: runtime.Allocator_Mode, size, alignment: int, old_memory: rawptr, old_size: int, loc := #caller_location) -> ([]byte, runtime.Allocator_Error) {
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		return nil, .Out_Of_Memory
	}
	return nil, nil
}

@(test)
font_insertion_failure_releases_the_match :: proc(tt: ^testing.T) {
	NS.scoped_autoreleasepool()
	start := cf_ledger_snapshot()
	nf: Native_Fonts
	spec := t.Text_Style_Spec{size = 16, weight = 400, line_height = 20}
	if !testing.expect_value(tt, native_fonts_init(&nf, spec, runtime.Allocator{failing_font_allocator, nil}, ""), Error.None) {
		return
	}
	font, err := font_for(&nf, 16, 500, false)
	testing.expect(tt, font == nil)
	testing.expect_value(tt, err, Error.Out_Of_Memory)
	native_fonts_destroy(&nf)
	acquired, released := cf_ledger_balance(start, cf_ledger_snapshot())
	testing.expect_value(tt, released, acquired)
}
