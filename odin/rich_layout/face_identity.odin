#+build darwin
package rich_layout

// Exact identity of a shaped face and the checked operation that recreates it
// (see ../rich_paint/weight-identity.md). A PostScript name and size do not
// identify a variable or hidden system face, so View.details carries the slant,
// the native weight trait and every advertised variation coordinate, plus the
// request that produced the run. Values are plain data: copying a detail copies
// all of it and nothing borrows native or layout storage.

import "core:unicode/utf8"
import CF "core:sys/darwin/CoreFoundation"
import CG "core:sys/darwin/CoreGraphics"
import CT "core:sys/darwin/CoreText"

MAX_FACE_AXES :: 32
MAX_FACE_NAME :: 255
MAX_FACE_SIZE :: 4096

Face_Axis :: struct {
	id:    i64, // OpenType axis tag
	value: f64,
}

// Compared exactly. `axes` holds every advertised axis in ascending id order,
// an omitted coordinate normalized to its default. Unused slots are zero.
Face_Identity :: struct {
	italic:     bool,
	has_trait:  bool,
	trait:      f64, // native weight trait
	axis_count: u8,
	axes:       [MAX_FACE_AXES]Face_Axis,
}

// Reconstruction hint only, never part of the identity: the base font and the
// clamped request of the attributed interval that produced the run.
Face_Origin :: struct {
	system:    bool, // the base is the system UI font
	italic:    bool,
	name_len:  u8,
	name:      [MAX_FACE_NAME]u8, // PostScript name of a named base, else zero
	base_size: f32,
	size:      f32,
	weight:    f32,
}

Face_Detail :: struct {
	identity: Face_Identity,
	origin:   Face_Origin,
}

Face_Status :: enum u8 {
	Ok,
	Bad_Face, // the request is structurally invalid
	Substituted, // no candidate has exactly the requested identity
	Native, // CoreText failed or reported malformed values
}

@(private)
finite_value :: proc "contextless" (v: f64) -> bool {
	return v - v == 0
}

@(private)
positive_size :: proc "contextless" (v: f32) -> bool {
	return v > 0 && v <= MAX_FACE_SIZE
}

@(private)
valid_name :: proc(name: string) -> bool {
	if len(name) == 0 || len(name) > MAX_FACE_NAME || !utf8.valid_string(name) {
		return false
	}
	for b in transmute([]u8)name {
		if b == 0 {
			return false
		}
	}
	return true
}

// face_valid is the structural admission of a face and its detail. It asks
// CoreText nothing, so it also guards painter cache hits.
face_valid :: proc(face: Face, detail: Face_Detail) -> bool {
	d := detail
	if !valid_name(face.postscript_name) || !positive_size(face.size) {
		return false
	}
	id := &d.identity
	if int(id.axis_count) > MAX_FACE_AXES || !finite_value(id.trait) || (!id.has_trait && id.trait != 0) {
		return false
	}
	for axis, i in id.axes {
		if i >= int(id.axis_count) {
			if axis != (Face_Axis{}) {
				return false
			}
		} else if !finite_value(axis.value) || (i > 0 && id.axes[i - 1].id >= axis.id) {
			return false
		}
	}
	o := &d.origin
	if !positive_size(o.base_size) || !positive_size(o.size) || !(o.weight >= 100 && o.weight <= 900) {
		return false
	}
	if o.system {
		return o.name_len == 0
	}
	return valid_name(string(o.name[:o.name_len]))
}

@(private)
Axis_Info :: struct {
	id:          i64,
	lo, def, hi: f64,
}

@(private)
Axis_Set :: struct {
	count: int,
	items: [MAX_FACE_AXES]Axis_Info, // ascending id
}

@(private)
integer_i64 :: proc(number: rawptr) -> (i64, bool) {
	value: i64
	if number == nil || cf_number_value(number, NUMBER_SINT64, &value) == 0 {
		return 0, false
	}
	return value, true
}

// advertised_axes reads the variation axes. A font without axes yields an empty
// set. Missing, non-finite, unordered or repeated entries are rejected.
@(private)
advertised_axes :: proc(font: rawptr) -> (Axis_Set, bool) {
	if set, ok := font_table_axes(font); ok {
		return set, true
	}
	return coretext_axes(font)
}

@(private)
coretext_axes :: proc(font: rawptr) -> (set: Axis_Set, ok: bool) {
	axes := cf_made(ct_font_axes(font))
	if axes == nil {
		return set, true
	}
	defer cf_release(axes)
	count := int(CF.ArrayGetCount(CF.ArrayRef(axes)))
	if count < 0 || count > MAX_FACE_AXES {
		return set, false
	}
	for index in 0 ..< count {
		entry := rawptr(CF.ArrayGetValueAtIndex(CF.ArrayRef(axes), CF.Index(index)))
		if entry == nil {
			return set, false
		}
		id, id_ok := integer_i64(cf_dictionary_value(entry, rawptr(CT.kFontVariationAxisIdentifierKey)))
		lo, lo_ok := number_f64(cf_dictionary_value(entry, rawptr(CT.kFontVariationAxisMinimumValueKey)))
		def, def_ok := number_f64(cf_dictionary_value(entry, rawptr(CT.kFontVariationAxisDefaultValueKey)))
		hi, hi_ok := number_f64(cf_dictionary_value(entry, rawptr(CT.kFontVariationAxisMaximumValueKey)))
		if !id_ok || !lo_ok || !def_ok || !hi_ok || !finite_value(lo) || !finite_value(hi) || !(lo <= def && def <= hi) {
			return set, false
		}
		at := set.count
		for at > 0 && set.items[at - 1].id > id {
			set.items[at] = set.items[at - 1]
			at -= 1
		}
		if at > 0 && set.items[at - 1].id == id {
			return set, false
		}
		set.items[at] = Axis_Info{id, lo, def, hi}
		set.count += 1
	}
	return set, true
}

@(private)
face_identity :: proc(font: rawptr) -> (identity: Face_Identity, ok: bool) {
	identity.italic = font_slant(font)
	traits := cf_made(ct_font_trait_values(font))
	defer cf_release(traits)
	if traits != nil {
		if number := cf_dictionary_value(traits, rawptr(CT.kFontWeightTrait)); number != nil {
			value, value_ok := number_f64(number)
			if !value_ok || !finite_value(value) {
				return {}, false
			}
			identity.has_trait = true
			identity.trait = value if value != 0 else 0
		}
	}
	set, set_ok := advertised_axes(font)
	if !set_ok {
		return {}, false
	}
	variation := cf_made(ct_font_variation(font))
	defer cf_release(variation)
	for i in 0 ..< set.count {
		axis := set.items[i]
		value := axis.def
		if variation != nil {
			key_id := axis.id
			key := cf_made(cf_number_create(nil, NUMBER_SINT64, &key_id))
			if key == nil {
				return {}, false
			}
			number := cf_dictionary_value(variation, key)
			cf_release(key)
			if number != nil {
				read, read_ok := number_f64(number)
				if !read_ok || !finite_value(read) || !(read >= axis.lo && read <= axis.hi) {
					return {}, false
				}
				value = read
			}
		}
		identity.axes[i] = Face_Axis{axis.id, value if value != 0 else 0}
	}
	identity.axis_count = u8(set.count)
	return identity, true
}

@(private)
face_matches :: proc(font, name: rawptr, size: f32, want: Face_Identity) -> (same: bool, status: Face_Status) {
	got_name := cf_made(ct_font_postscript(font))
	if got_name == nil {
		return false, .Native
	}
	defer cf_release(got_name)
	if cf_equal(got_name, name) == 0 || ct_font_size(font) != CG.Float(size) {
		return false, .Ok
	}
	identity, ok := face_identity(font)
	if !ok {
		return false, .Native
	}
	return identity == want, .Ok
}

// vary_font returns an owned copy of `font` at the wanted coordinates, or nil
// when the candidate does not advertise exactly those axes and ranges.
@(private)
vary_font :: proc(font: rawptr, size: f32, want: Face_Identity) -> (varied: rawptr, status: Face_Status) {
	want := want
	set, ok := advertised_axes(font)
	if !ok {
		return nil, .Native
	}
	if set.count != int(want.axis_count) || set.count == 0 {
		return nil, .Ok
	}
	for i in 0 ..< set.count {
		axis, value := set.items[i], want.axes[i]
		if axis.id != value.id || !(value.value >= axis.lo && value.value <= axis.hi) {
			return nil, .Ok
		}
	}
	current := cf_retain(font)
	for i in 0 ..< set.count {
		key := cf_made(cf_number_create(nil, NUMBER_SINT64, &want.axes[i].id))
		descriptor := cf_made(ct_font_descriptor(current))
		changed, next: rawptr
		if key != nil && descriptor != nil {
			changed = cf_made(ct_descriptor_variation(descriptor, key, CG.Float(want.axes[i].value)))
		}
		if changed != nil {
			next = cf_made(ct_font_copy_attributes(current, CG.Float(size), nil, changed))
		}
		cf_release(changed)
		cf_release(descriptor)
		cf_release(key)
		cf_release(current)
		if next == nil {
			return nil, .Native
		}
		current = next
	}
	return current, .Ok
}

// offer_face consumes one owned candidate and returns it, or a retuned copy of
// it, only when the complete identity is equal.
@(private)
offer_face :: proc(candidate, name: rawptr, size: f32, want: Face_Identity) -> (font: rawptr, status: Face_Status) {
	if candidate == nil {
		return nil, .Ok
	}
	same, same_status := face_matches(candidate, name, size, want)
	if same {
		return candidate, .Ok
	}
	defer cf_release(candidate)
	if same_status != .Ok {
		return nil, same_status
	}
	varied, vary_status := vary_font(candidate, size, want)
	if varied == nil {
		return nil, vary_status
	}
	same, same_status = face_matches(varied, name, size, want)
	if same {
		return varied, .Ok
	}
	cf_release(varied)
	return nil, same_status
}

// resolve_face recreates exactly the face of a View. Named faces are tried by
// name, then the recorded base goes through the same numeric matching as the
// build, then CoreText fallback for the original cluster. Every result is
// verified. On .Ok the caller owns one reference to `font`.
resolve_face :: proc(face: Face, detail: Face_Detail, cluster: string) -> (font: CT.FontRef, status: Face_Status) {
	if !face_valid(face, detail) {
		return nil, .Bad_Face
	}
	want, origin := detail.identity, detail.origin
	name := cf_utf8(face.postscript_name)
	if name == nil {
		return nil, .Native
	}
	defer cf_release(name)
	found: rawptr
	if face.postscript_name[0] != '.' {
		named := cf_made(rawptr(CT.FontCreateWithName(CF.StringRef(name), CG.Float(face.size), nil)))
		found, status = offer_face(named, name, face.size, want)
	}
	if found == nil && status == .Ok {
		found, status = face_from_origin(origin, name, face.size, want, cluster)
	}
	if status != .Ok {
		return nil, status
	}
	if found == nil {
		return nil, .Substituted
	}
	// The reference leaves this package, so the ledger counts it as handed over.
	cf_ledger.releases += 1
	return CT.FontRef(found), .Ok
}

@(private)
face_from_origin :: proc(origin: Face_Origin, name: rawptr, size: f32, want: Face_Identity, cluster: string) -> (font: rawptr, status: Face_Status) {
	origin := origin
	base: rawptr
	if origin.system {
		base = create_base_font("", f64(origin.base_size))
	} else {
		base_name := cf_utf8(string(origin.name[:origin.name_len]))
		if base_name == nil {
			return nil, .Native
		}
		base = cf_made(rawptr(CT.FontCreateWithName(CF.StringRef(base_name), CG.Float(origin.base_size), nil)))
		cf_release(base_name)
	}
	if base == nil {
		return nil, .Native
	}
	defer cf_release(base)
	matched, err := match_font(base, origin.size, origin.weight, origin.italic)
	if err != .None {
		return nil, .Native
	}
	// offer_face consumes its candidate, so it gets a reference of its own.
	font, status = offer_face(cf_retain(matched), name, size, want)
	defer cf_release(matched)
	if font != nil || status != .Ok || len(cluster) == 0 || !utf8.valid_string(cluster) {
		return font, status
	}
	sample := cf_utf8(cluster)
	if sample == nil {
		return nil, .Native
	}
	defer cf_release(sample)
	range := CF.Range{0, CF.Index(cf_string_length(sample))}
	fallback := cf_made(rawptr(CT.FontCreateForString(CT.FontRef(matched), CF.StringRef(sample), range)))
	return offer_face(fallback, name, size, want)
}
