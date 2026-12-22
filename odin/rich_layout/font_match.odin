#+build darwin
package rich_layout

// Numeric weight matching inside one native family (see native-weight-design.md).
// Candidates are the sized base, its slant and bold trait copies and the family
// descriptors. They are ranked one at a time and only the winner is retained.
// Every Create and Copy result goes through the CF ledger.

import CF "core:sys/darwin/CoreFoundation"
import CG "core:sys/darwin/CoreGraphics"
import CT "core:sys/darwin/CoreText"
import fc "../font_catalog"

foreign import coretext_match "system:CoreText.framework"
foreign import corefoundation_match "system:CoreFoundation.framework"

@(default_calling_convention = "c")
foreign coretext_match {
	@(link_name = "CTFontCopyFontDescriptor")
	ct_font_descriptor :: proc(font: rawptr) -> rawptr ---
	@(link_name = "CTFontDescriptorCreateMatchingFontDescriptors")
	ct_descriptor_matching :: proc(descriptor: rawptr, mandatory: rawptr) -> rawptr ---
	@(link_name = "CTFontDescriptorCreateCopyWithVariation")
	ct_descriptor_variation :: proc(original: rawptr, identifier: rawptr, value: CG.Float) -> rawptr ---
	@(link_name = "CTFontCopyVariationAxes")
	ct_font_axes :: proc(font: rawptr) -> rawptr ---
	@(link_name = "CTFontCopyVariation")
	ct_font_variation :: proc(font: rawptr) -> rawptr ---
	@(link_name = "CTFontCopyTraits")
	ct_font_trait_values :: proc(font: rawptr) -> rawptr ---
	@(link_name = "CTFontGetSymbolicTraits")
	ct_font_symbolic :: proc(font: rawptr) -> u32 ---
	@(link_name = "CTFontCopyTable")
	ct_font_table :: proc(font: rawptr, tag: u32, options: u32) -> rawptr ---
	@(link_name = "kCTFontVariationAxisIdentifierKey")
	k_axis_identifier: rawptr
	@(link_name = "kCTFontVariationAxisMinimumValueKey")
	k_axis_minimum: rawptr
	@(link_name = "kCTFontVariationAxisMaximumValueKey")
	k_axis_maximum: rawptr
	@(link_name = "kCTFontVariationAxisDefaultValueKey")
	k_axis_default: rawptr
	@(link_name = "kCTFontWeightTrait")
	k_weight_trait: rawptr
	@(link_name = "kCTFontWidthTrait")
	k_width_trait: rawptr
}

@(default_calling_convention = "c")
foreign corefoundation_match {
	@(link_name = "CFDataGetLength")
	cf_data_length :: proc(data: rawptr) -> CF.Index ---
	@(link_name = "CFDataGetBytePtr")
	cf_data_bytes :: proc(data: rawptr) -> [^]u8 ---
	@(link_name = "CFNumberGetValue")
	cf_number_value :: proc(number: rawptr, kind: CF.Index, value: rawptr) -> u8 ---
}

@(private)
WGHT_TAG :: i64(0x77676874)
@(private)
OS2_TAG :: u32(0x4F532F32)
@(private)
NUMBER_DOUBLE :: CF.Index(6)
@(private)
NUMBER_SINT64 :: CF.Index(4)
@(private)
SLANT_BIT :: u32(1)
@(private)
BOLD_BIT :: u32(2)

// ---------------------------------------------------------------------------
// Pure decisions

// os2_weight reads usWeightClass (big-endian at byte 4). Only 1 through 1000
// is accepted.
@(private)
os2_weight :: proc(table: []u8) -> (f64, bool) {
	if len(table) < 6 {
		return 0, false
	}
	value := int(table[4]) << 8 | int(table[5])
	if value < 1 || value > 1000 {
		return 0, false
	}
	return f64(value), true
}

// trait_weight estimates a weight from the CoreText weight trait by linear
// interpolation between the platform anchors. It is an approximation.
@(private)
trait_weight :: proc(trait: f64) -> (f64, bool) {
	if trait != trait {
		return 0, false
	}
	anchors := [9]f64{-0.8, -0.6, -0.4, 0, 0.23, 0.3, 0.4, 0.56, 0.62}
	if trait <= anchors[0] {
		return 100, true
	}
	for index in 1 ..< len(anchors) {
		if trait <= anchors[index] {
			part := (trait - anchors[index - 1]) / (anchors[index] - anchors[index - 1])
			return f64(index) * 100 + part * 100, true
		}
	}
	return 900, true
}

// valid_wght_axis accepts only an interval in OpenType weight units. NaN fails
// every comparison.
@(private)
valid_wght_axis :: proc(lo, def, hi: f64) -> bool {
	return lo >= 1 && hi <= 1000 && lo <= def && def <= hi
}

@(private)
Font_Rank :: struct {
	slant_miss, weighted: bool,
	distance, supported:  f64,
	width:                f64, // absolute width trait, zero is normal
	offset:               f64, // distance of the present coordinate from the supported one
	name:                 [256]u8,
	name_len:             int,
}

// rank_better is a strict order: slant, usable weight, distance, lower
// supported weight, normal width, nearest present instance, PostScript name.
@(private)
rank_better :: proc(a, b: ^Font_Rank) -> bool {
	if a.slant_miss != b.slant_miss {
		return !a.slant_miss
	}
	if a.weighted != b.weighted {
		return a.weighted
	}
	if !a.weighted {
		return false
	}
	if a.distance != b.distance {
		return a.distance < b.distance
	}
	if a.supported != b.supported {
		return a.supported < b.supported
	}
	if a.width != b.width {
		return a.width < b.width
	}
	if a.offset != b.offset {
		return a.offset < b.offset
	}
	return string(a.name[:a.name_len]) < string(b.name[:b.name_len])
}

// ---------------------------------------------------------------------------
// Native observations

@(private)
number_f64 :: proc(number: rawptr) -> (f64, bool) {
	if number == nil {
		return 0, false
	}
	value: f64
	if cf_number_value(number, NUMBER_DOUBLE, &value) == 0 {
		return 0, false
	}
	return value, true
}

@(private)
Wght_Axis :: struct {
	axes:        rawptr, // owned, keeps `id` alive
	id:          rawptr, // borrowed CFNumber
	lo, def, hi: f64,
	ok:          bool,
}

@(private)
wght_axis :: proc(font: rawptr) -> (axis: Wght_Axis) {
	axis.axes = cf_made(ct_font_axes(font))
	if axis.axes == nil {
		return
	}
	count := int(CF.ArrayGetCount(CF.ArrayRef(axis.axes)))
	for index in 0 ..< max(count, 0) {
		entry := rawptr(CF.ArrayGetValueAtIndex(CF.ArrayRef(axis.axes), CF.Index(index)))
		if entry == nil {
			continue
		}
		id := cf_dictionary_value(entry, k_axis_identifier)
		tag: i64
		if id == nil || cf_number_value(id, NUMBER_SINT64, &tag) == 0 || tag != WGHT_TAG {
			continue
		}
		lo, lo_ok := number_f64(cf_dictionary_value(entry, k_axis_minimum))
		def, def_ok := number_f64(cf_dictionary_value(entry, k_axis_default))
		hi, hi_ok := number_f64(cf_dictionary_value(entry, k_axis_maximum))
		if lo_ok && def_ok && hi_ok && valid_wght_axis(lo, def, hi) {
			axis.id, axis.lo, axis.def, axis.hi, axis.ok = id, lo, def, hi, true
		}
		return
	}
	return
}

// The present coordinate. CoreText may omit a coordinate at its default.
@(private)
wght_current :: proc(font: rawptr, axis: Wght_Axis) -> f64 {
	variation := cf_made(ct_font_variation(font))
	if variation == nil {
		return axis.def
	}
	defer cf_release(variation)
	value, ok := number_f64(cf_dictionary_value(variation, axis.id))
	return value if ok else axis.def
}

@(private)
static_weight :: proc(font: rawptr, traits: rawptr) -> (f64, bool) {
	if data := cf_made(ct_font_table(font, OS2_TAG, 0)); data != nil {
		defer cf_release(data)
		length := int(cf_data_length(data))
		bytes := cf_data_bytes(data)
		if length > 0 && bytes != nil {
			if value, ok := os2_weight(bytes[:length]); ok {
				return value, true
			}
		}
	}
	if traits != nil {
		if trait, ok := number_f64(cf_dictionary_value(traits, k_weight_trait)); ok {
			return trait_weight(trait)
		}
	}
	return 0, false
}

@(private)
in_family :: proc(font, family: rawptr) -> bool {
	name := cf_made(rawptr(CT.FontCopyFamilyName(CT.FontRef(font))))
	if name == nil {
		return false
	}
	defer cf_release(name)
	return cf_equal(name, family) != 0
}

@(private)
font_slant :: proc(font: rawptr) -> bool {
	return ct_font_symbolic(font) & SLANT_BIT != 0
}

@(private)
rank_of :: proc(font: rawptr, weight: f64, italic: bool) -> (rank: Font_Rank) {
	rank.slant_miss = font_slant(font) != italic
	traits := cf_made(ct_font_trait_values(font))
	defer cf_release(traits)
	if traits != nil {
		if width, ok := number_f64(cf_dictionary_value(traits, k_width_trait)); ok && width == width {
			rank.width = abs(width)
		}
	}
	axis := wght_axis(font)
	defer cf_release(axis.axes)
	if axis.ok {
		rank.weighted = true
		rank.supported = clamp(weight, axis.lo, axis.hi)
		rank.offset = abs(wght_current(font, axis) - rank.supported)
	} else {
		rank.supported, rank.weighted = static_weight(font, traits)
	}
	if rank.weighted {
		rank.distance = abs(rank.supported - weight)
	}
	if name := cf_made(ct_font_postscript(font)); name != nil {
		defer cf_release(name)
		used: CF.Index
		count := CF.StringGetLength(CF.StringRef(name))
		CF.StringGetBytes(CF.StringRef(name), {0, count}, CF.StringEncoding(0x08000100), 0, false, &rank.name[0], CF.Index(len(rank.name)), &used)
		rank.name_len = clamp(int(used), 0, len(rank.name))
	}
	return
}

@(private)
Font_Choice :: struct {
	font: rawptr, // owned
	rank: Font_Rank,
}

// offer_font consumes one owned candidate. It is kept only when it belongs to
// the family and strictly improves on the winner.
@(private)
offer_font :: proc(choice: ^Font_Choice, font, family: rawptr, weight: f64, italic: bool) {
	if font == nil {
		return
	}
	if !in_family(font, family) {
		cf_release(font)
		return
	}
	rank := rank_of(font, weight, italic)
	if choice.font == nil || rank_better(&rank, &choice.rank) {
		cf_release(choice.font)
		choice.font, choice.rank = font, rank
		return
	}
	cf_release(font)
}

@(private)
offer_family :: proc(choice: ^Font_Choice, family: rawptr, size: CG.Float, weight: f64, italic: bool) -> Error {
	keys := [1]rawptr{rawptr(CT.kFontFamilyNameAttribute)}
	values := [1]rawptr{family}
	dict := rawptr(CF.DictionaryCreate(nil, &keys[0], &values[0], 1, &CF.kTypeDictionaryKeyCallBacks, &CF.kTypeDictionaryValueCallBacks))
	if cf_made(dict) == nil {
		return .Native
	}
	defer cf_release(dict)
	descriptor := rawptr(CT.FontDescriptorCreateWithAttributes(auto_cast dict))
	if cf_made(descriptor) == nil {
		return .Native
	}
	defer cf_release(descriptor)
	// No match is a missing capability, not an error.
	matches := cf_made(ct_descriptor_matching(descriptor, nil))
	if matches == nil {
		return .None
	}
	defer cf_release(matches)
	count := int(CF.ArrayGetCount(CF.ArrayRef(matches)))
	for index in 0 ..< max(count, 0) {
		member := rawptr(CF.ArrayGetValueAtIndex(CF.ArrayRef(matches), CF.Index(index)))
		if member == nil {
			continue
		}
		font := cf_made(rawptr(CT.FontCreateWithFontDescriptor(auto_cast member, size, nil)))
		offer_font(choice, font, family, weight, italic)
	}
	return .None
}

// apply_weight retunes the winner along its wght axis, preserving other axes.
// A result outside the family, with another slant or farther from the request
// than the winner is discarded.
@(private)
apply_weight :: proc(choice: ^Font_Choice, family: rawptr, size: CG.Float, weight: f64) -> Error {
	axis := wght_axis(choice.font)
	defer cf_release(axis.axes)
	if !axis.ok {
		return .None
	}
	target := clamp(weight, axis.lo, axis.hi)
	current := wght_current(choice.font, axis)
	if current == target {
		return .None
	}
	descriptor := cf_made(ct_font_descriptor(choice.font))
	if descriptor == nil {
		return .Native
	}
	defer cf_release(descriptor)
	varied := cf_made(ct_descriptor_variation(descriptor, axis.id, CG.Float(target)))
	if varied == nil {
		return .Native
	}
	defer cf_release(varied)
	font := cf_made(ct_font_copy_attributes(choice.font, size, nil, varied))
	if font == nil {
		return .Native
	}
	if in_family(font, family) && font_slant(font) == font_slant(choice.font) && abs(wght_current(font, axis) - target) < abs(current - target) {
		cf_release(choice.font)
		choice.font = font
		return .None
	}
	cf_release(font)
	return .None
}

// match_font returns one owned font for a size, finite weight and slant.
@(private)
match_font :: proc(base: rawptr, size, weight: f32, italic: bool) -> (rawptr, Error) {
	if !finite32(weight) {
		return nil, .Invalid_Data
	}
	wanted := f64(fc.clamp_weight(weight))
	points := CG.Float(size)
	sized := cf_made(ct_font_copy_attributes(base, points, nil, nil))
	if sized == nil {
		return nil, .Native
	}
	family := cf_made(rawptr(CT.FontCopyFamilyName(CT.FontRef(sized))))
	if family == nil {
		cf_release(sized)
		return nil, .Native
	}
	defer cf_release(family)
	slant := SLANT_BIT if italic else 0
	// Derived before the base is offered, which may release it.
	slanted := cf_made(ct_font_copy_traits(sized, points, nil, slant, SLANT_BIT))
	bolded := cf_made(ct_font_copy_traits(sized, points, nil, slant | BOLD_BIT, SLANT_BIT | BOLD_BIT))
	choice: Font_Choice
	offer_font(&choice, sized, family, wanted, italic)
	offer_font(&choice, slanted, family, wanted, italic)
	offer_font(&choice, bolded, family, wanted, italic)
	err := offer_family(&choice, family, points, wanted, italic)
	if err == .None && choice.font != nil {
		err = apply_weight(&choice, family, points, wanted)
	}
	if err == .None && choice.font == nil {
		err = .Native
	}
	if err != .None {
		cf_release(choice.font)
		return nil, err
	}
	return choice.font, .None
}
