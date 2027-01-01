#+build darwin
package rich_layout

// Exact identity of a shaped face and the checked operation that recreates it
// (see ../rich_paint/weight-identity.md). A PostScript name and size do not
// identify a variable or hidden system face, so View.details carries the slant,
// the native weight trait and every advertised variation coordinate, plus the
// request that produced the run. Values are plain data: copying a detail copies
// all of it and nothing borrows native or layout storage.

import "core:unicode/utf8"
import gt "../../vendor/gekko/text"
import CF "core:sys/darwin/CoreFoundation"
import CG "core:sys/darwin/CoreGraphics"
import CT "core:sys/darwin/CoreText"

MAX_FACE_AXES :: 32
#assert(MAX_FACE_AXES == gt.MAX_FONT_AXES)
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
face_identity :: proc(font: rawptr) -> (identity: Face_Identity, ok: bool) {
	identity.italic = transmute(u32)(CT.FontGetSymbolicTraits(CT.FontRef(font))) & (1 << u32(CT.FontSymbolicTrait.Italic)) != 0
	traits := cf_made(rawptr(CT.FontCopyTraits(CT.FontRef(font))))
	defer cf_release(traits)
	if traits != nil {
		if number := CF.DictionaryGetValue(CF.DictionaryRef(traits), rawptr(CT.kFontWeightTrait)); number != nil {
			value: f64
			if !CF.NumberGetValue(CF.NumberRef(number), .Float64Type, &value) || !finite_value(value) {
				return {}, false
			}
			identity.has_trait = true
			identity.trait = value if value != 0 else 0
		}
	}
	set, set_ok := gt.font_axes(CT.FontRef(font))
	if !set_ok {
		return {}, false
	}
	variation := cf_made(rawptr(CT.FontCopyVariation(CT.FontRef(font))))
	defer cf_release(variation)
	for i in 0 ..< set.count {
		axis := set.items[i]
		value := axis.def
		if variation != nil {
			key_id := axis.id
			key := cf_made(rawptr(CF.NumberCreate(nil, .SInt64Type, &key_id)))
			if key == nil {
				return {}, false
			}
			number := CF.DictionaryGetValue(CF.DictionaryRef(variation), key)
			cf_release(key)
			if number != nil {
				read: f64
				if !CF.NumberGetValue(CF.NumberRef(number), .Float64Type, &read) || !finite_value(read) || !(read >= axis.lo && read <= axis.hi) {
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
	got_name := cf_made(rawptr(CT.FontCopyPostScriptName(CT.FontRef(font))))
	if got_name == nil {
		return false, .Native
	}
	defer cf_release(got_name)
	if !CF.Equal(CF.TypeRef(got_name), CF.TypeRef(name)) || CT.FontGetSize(CT.FontRef(font)) != CG.Float(size) {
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
	set, ok := gt.font_axes(CT.FontRef(font))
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
		key := cf_made(rawptr(CF.NumberCreate(nil, .SInt64Type, &want.axes[i].id)))
		descriptor := cf_made(rawptr(CT.FontCopyFontDescriptor(CT.FontRef(current))))
		changed, next: rawptr
		if key != nil && descriptor != nil {
			changed = cf_made(rawptr(CT.FontDescriptorCreateCopyWithVariation(CT.FontDescriptorRef(descriptor), CF.NumberRef(key), CG.Float(want.axes[i].value))))
		}
		if changed != nil {
			next = cf_made(rawptr(CT.FontCreateCopyWithAttributes(CT.FontRef(current), CG.Float(size), nil, CT.FontDescriptorRef(changed))))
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
	matched, err := native_font_match(base, origin.size, origin.weight, origin.italic)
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
