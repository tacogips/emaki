#+build darwin
package rich_layout

// Native shaping on macOS: Gekko text supplies the legal caret lattice for a
// segment (uniform font), and one attributed CTTypesetter per segment supplies
// logical advances, line-break suggestions and per-row CTLines whose CTRuns
// are extracted in bulk. Every CF object created here is released by
// native_segment_release / native_fonts_destroy on every exit. Scratch arrays
// belong to the Native_Segment and are reused by clearing, never shrinking.
//
// Units: native f64 points converted to f32 with a finite check, signed 64-bit
// CFIndex, u16 glyph IDs, UTF-16 offsets mapped to display bytes by prefix
// tables built once per segment.

import "core:slice"
import "core:strings"
import "core:unicode/utf8"
import CF "core:sys/darwin/CoreFoundation"
import CG "core:sys/darwin/CoreGraphics"
import CT "core:sys/darwin/CoreText"
import gt "../../vendor/gekko/text"
import fc "../font_catalog"
import t "../typography"

foreign import coretext "system:CoreText.framework"
foreign import corefoundation "system:CoreFoundation.framework"

// Everything Odin's core bindings (and therefore the vendored Gekko text
// package linked into the same binary) already declare is called through
// core:sys/darwin/CoreFoundation, CoreText and CoreGraphics. Only symbols that
// have no core binding are declared here, typed with the same CF.Index,
// CG.Float, CG.Point and CF.Range as the bindings so no symbol is ever
// declared twice with different types (the -o:speed LLVM collision).
CF_Range :: CF.Range
CG_Point :: CG.Point

@(private)
CG_Size :: struct {
	width, height: CG.Float,
}

@(private = "file")
UTF8_ENCODING :: CF.StringEncoding(0x08000100)
@(private = "file")
NUMBER_FLOAT64 :: CF.Index(6)
@(private = "file")
STATUS_RTL :: u32(1)

@(default_calling_convention = "c")
foreign coretext {
	@(link_name = "CTFontCreateCopyWithAttributes")
	ct_font_copy_attributes :: proc(font: rawptr, size: CG.Float, transform: rawptr, attributes: rawptr) -> rawptr ---
	@(link_name = "CTFontCreateCopyWithSymbolicTraits")
	ct_font_copy_traits :: proc(font: rawptr, size: CG.Float, transform: rawptr, value, mask: u32) -> rawptr ---
	@(link_name = "CTFontCopyPostScriptName")
	ct_font_postscript :: proc(font: rawptr) -> rawptr ---
	@(link_name = "CTFontGetSize")
	ct_font_size :: proc(font: rawptr) -> CG.Float ---
	@(link_name = "CTTypesetterCreateWithAttributedStringAndOptions")
	ct_typesetter_create :: proc(text: rawptr, options: rawptr) -> rawptr ---
	@(link_name = "CTTypesetterCreateLine")
	ct_typesetter_line :: proc(typesetter: rawptr, range: CF_Range) -> rawptr ---
	@(link_name = "CTTypesetterSuggestLineBreak")
	ct_typesetter_suggest :: proc(typesetter: rawptr, start: CF.Index, width: CG.Float) -> CF.Index ---
	@(link_name = "CTRunGetGlyphs")
	ct_run_glyphs :: proc(run: rawptr, range: CF_Range, buffer: ^u16) ---
	@(link_name = "CTRunGetPositions")
	ct_run_positions :: proc(run: rawptr, range: CF_Range, buffer: ^CG_Point) ---
	@(link_name = "CTRunGetAdvances")
	ct_run_advances :: proc(run: rawptr, range: CF_Range, buffer: ^CG_Size) ---
	@(link_name = "CTRunGetStringRange")
	ct_run_string_range :: proc(run: rawptr) -> CF_Range ---
	@(link_name = "CTRunGetStatus")
	ct_run_status :: proc(run: rawptr) -> u32 ---
	@(link_name = "CTRunGetAttributes")
	ct_run_attributes :: proc(run: rawptr) -> rawptr ---
}

@(default_calling_convention = "c")
foreign corefoundation {
	@(link_name = "CFRetain")
	cf_retain_raw :: proc(object: rawptr) -> rawptr ---
	@(link_name = "CFEqual")
	cf_equal :: proc(lhs, rhs: rawptr) -> u8 ---
	@(link_name = "CFDictionaryGetValue")
	cf_dictionary_value :: proc(dict: rawptr, key: rawptr) -> rawptr ---
	@(link_name = "CFNumberCreate")
	cf_number_create :: proc(allocator: rawptr, kind: CF.Index, value: rawptr) -> rawptr ---
}

// Cf_Ledger counts every CoreFoundation ownership operation made by this
// package (Create/Copy results, CFRetain, CFRelease). Objects Gekko creates
// and destroys inside its own line are outside the ledger. Counters only
// increase and are kept per thread, so concurrent test threads cannot disturb
// each other; a test compares two snapshots taken on the thread that did the
// work, and a balanced window has creates + retains == releases.
@(private)
Cf_Ledger :: struct {
	creates, retains, releases: u64,
}

@(private, thread_local)
cf_ledger: Cf_Ledger

@(private)
cf_ledger_snapshot :: proc() -> Cf_Ledger {
	return cf_ledger
}

@(private)
cf_ledger_balance :: proc(from, to: Cf_Ledger) -> (acquired, released: u64) {
	return (to.creates - from.creates) + (to.retains - from.retains), to.releases - from.releases
}

// cf_made records a +1 object returned by a Create or Copy call.
@(private)
cf_made :: proc(object: rawptr) -> rawptr {
	if object != nil {
		cf_ledger.creates += 1
	}
	return object
}

@(private)
cf_retain :: proc(object: rawptr) -> rawptr {
	if object == nil {
		return nil
	}
	cf_ledger.retains += 1
	return cf_retain_raw(object)
}

@(private)
cf_release :: proc(object: rawptr) {
	if object != nil {
		cf_ledger.releases += 1
		CF.Release(object)
	}
}

@(private)
cf_string_length :: proc(text: rawptr) -> int {
	return int(CF.StringGetLength(CF.StringRef(text)))
}

// ---------------------------------------------------------------------------
// Fonts

@(private)
Font_Entry :: struct {
	size:   f32,
	weight: f32, // clamped request, exact
	italic: bool,
	font:   rawptr,
}

// The clamped request of one attributed interval.
@(private)
Face_Request :: struct {
	size:   f32,
	weight: f32,
	italic: bool,
}

// A retained resolved face with the request that first produced it.
@(private)
Native_Face :: struct {
	font:    rawptr,
	request: Face_Request,
	ascent: f64,
}

// A request applying to the UTF-16 units from the previous span up to `to`.
@(private)
Request_Span :: struct {
	to:      int,
	request: Face_Request,
}

// Native_Fonts owns the base CTFont, the (size, weight, italic) variants and
// the resolved faces seen in any shaped run. Face indices are stable for the
// life of one build.
@(private)
Native_Fonts :: struct {
	allocator: A,
	family:    string,
	base:      rawptr,
	base_size: f32,
	tracking:  f32,
	fonts:     [dynamic]Font_Entry,
	faces:     [dynamic]Native_Face,
	ready:     bool,
	ambiguous_origin: bool,
}

@(private)
cf_utf8 :: proc(text: string) -> rawptr {
	dummy: [1]u8
	pointer: ^u8 = &dummy[0]
	if len(text) > 0 {
		pointer = raw_data(text)
	}
	return cf_made(rawptr(CF.StringCreateWithBytes(nil, pointer, CF.Index(len(text)), UTF8_ENCODING, false)))
}

// Same resolution as Gekko's line_init: empty family is the system UI font.
@(private)
create_base_font :: proc(family: string, size: f64) -> rawptr {
	if len(family) == 0 {
		return cf_made(rawptr(CT.FontCreateUIFontForLanguage(.System, CG.Float(size), nil)))
	}
	name := cf_utf8(family)
	if name == nil {
		return nil
	}
	defer cf_release(name)
	keys := [1]rawptr{rawptr(CT.kFontFamilyNameAttribute)}
	values := [1]rawptr{name}
	dict := CF.DictionaryCreate(nil, &keys[0], &values[0], 1, &CF.kTypeDictionaryKeyCallBacks, &CF.kTypeDictionaryValueCallBacks)
	if cf_made(rawptr(dict)) == nil {
		return nil
	}
	defer cf_release(rawptr(dict))
	descriptor := CT.FontDescriptorCreateWithAttributes(dict)
	if cf_made(rawptr(descriptor)) == nil {
		return nil
	}
	defer cf_release(rawptr(descriptor))
	return cf_made(rawptr(CT.FontCreateWithFontDescriptor(descriptor, CG.Float(size), nil)))
}

// cf_to_owned copies a CFString into an owned UTF-8 string. A missing or
// inconsistent string is Native; only the allocator failing is Out_Of_Memory.
@(private)
cf_to_owned :: proc(text: rawptr, a: A) -> (string, Error) {
	if text == nil {
		return "", .Native
	}
	count := CF.StringGetLength(CF.StringRef(text))
	needed: CF.Index
	if CF.StringGetBytes(CF.StringRef(text), {0, count}, UTF8_ENCODING, 0, false, nil, 0, &needed) != count || needed < 0 {
		return "", .Native
	}
	if needed == 0 {
		return "", .None
	}
	buffer, buffer_ok := alloc_slice(u8, int(needed), a)
	if !buffer_ok {
		return "", .Out_Of_Memory
	}
	used: CF.Index
	if CF.StringGetBytes(CF.StringRef(text), {0, count}, UTF8_ENCODING, 0, false, raw_data(buffer), needed, &used) != count || used != needed {
		free_slice(buffer, a)
		return "", .Native
	}
	return string(buffer), .None
}

@(private)
native_fonts_destroy :: proc(nf: ^Native_Fonts) {
	for entry in nf.fonts {
		cf_release(entry.font)
	}
	for face in nf.faces {
		cf_release(face.font)
	}
	if nf.base != nil {
		cf_release(nf.base)
	}
	delete(nf.fonts)
	delete(nf.faces)
	if len(nf.family) > 0 {
		delete(nf.family, nf.allocator)
	}
	nf^ = {}
}

// pick_family implements the CSS-style fallback of a family list: the first
// name that CoreText resolves to a face of that very family wins; when none
// does (generic names, absent families) the first name is used and CoreText's
// own fallback applies. Only the allocator can fail.
@(private)
pick_family :: proc(names: []string, a: A) -> (int, Error) {
	if len(names) < 2 {
		return 0, .None
	}
	for name, index in names {
		font := create_base_font(name, 12)
		if font == nil {
			continue
		}
		reference := cf_made(rawptr(CT.FontCopyFamilyName(CT.FontRef(font))))
		cf_release(font)
		resolved, err := cf_to_owned(reference, a)
		cf_release(reference)
		if err == .Out_Of_Memory {
			return 0, err
		}
		if err != .None {
			continue
		}
		matched := strings.equal_fold(resolved, name)
		if len(resolved) > 0 {
			delete(resolved, a)
		}
		if matched {
			return index, .None
		}
	}
	return 0, .None
}

// native_fonts_init resolves the family list of the style (first name, else the
// system UI face) and creates the base font. `a` must outlive nf.
@(private)
native_fonts_init :: proc(nf: ^Native_Fonts, spec: t.Text_Style_Spec, a: A, resolved: Maybe(string) = nil) -> Error {
	nf^ = {}
	nf.allocator = a
	nf.base_size = spec.size
	nf.tracking = spec.tracking
	nf.fonts = make([dynamic]Font_Entry, 0, 0, a)
	nf.faces = make([dynamic]Native_Face, 0, 0, a)
	if name, has := resolved.?; has {
		// A catalog decision is cloned directly: no reparsing, no probing. An
		// empty name requests the system UI face.
		if len(name) > 0 {
			cloned, clone_err := strings.clone(name, a)
			if clone_err != nil {
				native_fonts_destroy(nf)
				return .Out_Of_Memory
			}
			nf.family = cloned
		}
		nf.base = create_base_font(nf.family, f64(spec.size))
		if nf.base == nil {
			native_fonts_destroy(nf)
			return .Native
		}
		nf.ready = true
		return .None
	}
	raw, present, status := t.family_list_for_slot(spec.family)
	if status != .Ok {
		native_fonts_destroy(nf)
		return .Invalid_Utf8
	}
	if present {
		list, list_status := t.parse_font_family_list(raw, a)
		if list_status != .Ok {
			native_fonts_destroy(nf)
			if list_status == .Allocation_Failed {
				return .Out_Of_Memory
			}
			return .Invalid_Data
		}
		if len(list.names) > 0 {
			chosen, pick_err := pick_family(list.names, a)
			if pick_err != .None {
				t.destroy_family_list(&list)
				native_fonts_destroy(nf)
				return pick_err
			}
			cloned, clone_err := strings.clone(list.names[chosen], a)
			if clone_err != nil {
				t.destroy_family_list(&list)
				native_fonts_destroy(nf)
				return .Out_Of_Memory
			}
			nf.family = cloned
		}
		t.destroy_family_list(&list)
	}
	nf.base = create_base_font(nf.family, f64(spec.size))
	if nf.base == nil {
		native_fonts_destroy(nf)
		return .Native
	}
	nf.ready = true
	return .None
}

// font_for returns the (borrowed) CTFont of a size, weight and slant. The key
// is the exact clamped request, even when two requests select the same face.
@(private)
font_for :: proc(nf: ^Native_Fonts, size, weight: f32, italic: bool) -> (rawptr, Error) {
	if !finite32(weight) {
		return nil, .Invalid_Data
	}
	wanted := fc.clamp_weight(weight)
	for entry in nf.fonts {
		if entry.size == size && entry.weight == wanted && entry.italic == italic {
			return entry.font, .None
		}
	}
	font, err := match_font(nf.base, size, wanted, italic)
	if err != .None {
		return nil, err
	}
	if !push(&nf.fonts, Font_Entry{size, wanted, italic, font}) {
		cf_release(font)
		return nil, .Out_Of_Memory
	}
	return font, .None
}

// Two fonts share a face only when CoreFoundation and their identities (slant,
// trait and coordinates) both say they are equal.
@(private)
face_of :: proc(nf: ^Native_Fonts, font: rawptr, request: Face_Request) -> (u32, Error) {
	for face, i in nf.faces {
		if face.font == font {
			nf.ambiguous_origin |= face.request != request
			return u32(i), .None
		}
		if cf_equal(face.font, font) != 0 {
			known, known_ok := face_identity(face.font)
			identity, identity_ok := face_identity(font)
			if !known_ok || !identity_ok {
				return 0, .Native
			}
			if known == identity {
				nf.ambiguous_origin |= face.request != request
				return u32(i), .None
			}
		}
	}
	retained := cf_retain(font)
	if !push(&nf.faces, Native_Face{retained, request, f64(CT.FontGetAscent(CT.FontRef(font)))}) {
		cf_release(retained)
		return 0, .Out_Of_Memory
	}
	return u32(len(nf.faces) - 1), .None
}

// native_faces copies the resolved faces (names owned by `a`) and, aligned with
// them, the exact identity and origin of each.
@(private)
native_faces :: proc(nf: ^Native_Fonts, out: ^[dynamic]Face, details: ^[dynamic]Face_Detail, ascents: ^[dynamic]f64, a: A) -> Error {
	if len(nf.faces) == 0 {
		return .None
	}
	base := Face_Origin{system = len(nf.family) == 0, base_size = nf.base_size}
	if !base.system {
		name_ref := cf_made(ct_font_postscript(nf.base))
		name, name_err := cf_to_owned(name_ref, a)
		cf_release(name_ref)
		if name_err != .None {
			return name_err
		}
		defer if len(name) > 0 {delete(name, a)}
		if len(name) == 0 || len(name) > MAX_FACE_NAME {
			return .Native
		}
		base.name_len = u8(copy(base.name[:], name))
	}
	for face in nf.faces {
		font := face.font
		identity, identity_ok := face_identity(font)
		if !identity_ok {
			return .Native
		}
		origin := base
		origin.size, origin.weight, origin.italic = face.request.size, face.request.weight, face.request.italic
		if !push(details, Face_Detail{identity, origin}) || !push(ascents, face.ascent) {
			return .Out_Of_Memory
		}
		name_ref := cf_made(ct_font_postscript(font))
		name, name_err := cf_to_owned(name_ref, a)
		cf_release(name_ref)
		if name_err != .None {
			return name_err
		}
		if !push(out, Face{name, f32(ct_font_size(font))}) {
			if len(name) > 0 {
				delete(name, a)
			}
			return .Out_Of_Memory
		}
	}
	return .None
}

// ---------------------------------------------------------------------------
// Segments and rows

// Row_Glyph, Row_Stop, Row_Run and Native_Row live in geometry.odin: they are
// plain data that the portable row geometry reads.

@(private)
Cluster_Key :: struct {
	from:    uint,
	advance: f32,
}

@(private)
Native_Segment :: struct {
	typesetter, attributed, cf_text: rawptr,
	total16:                         int,
	text_bytes:                      [dynamic]u8,
	scalar_bytes, scalar_units:      [dynamic]uint,
	lattice_bytes, lattice_units:    [dynamic]uint,
	row:                             Native_Row,
	requests:                        [dynamic]Request_Span,
	glyph_buf:                       [dynamic]u16,
	point_buf:                       [dynamic]CG_Point,
	size_buf:                        [dynamic]CG_Size,
	index_buf:                       [dynamic]CF.Index,
	starts_buf:                      [dynamic]uint,
	keys:                            [dynamic]Cluster_Key,
	probe:                           Native_Probe,
	ready:                           bool,
}

@(private)
native_segment_init :: proc(ns: ^Native_Segment, a: A) {
	ns^ = {}
	ns.text_bytes = make([dynamic]u8, 0, 0, a)
	ns.scalar_bytes = make([dynamic]uint, 0, 0, a)
	ns.scalar_units = make([dynamic]uint, 0, 0, a)
	ns.lattice_bytes = make([dynamic]uint, 0, 0, a)
	ns.lattice_units = make([dynamic]uint, 0, 0, a)
	ns.row.glyphs = make([dynamic]Row_Glyph, 0, 0, a)
	ns.row.stops = make([dynamic]Row_Stop, 0, 0, a)
	ns.row.runs = make([dynamic]Row_Run, 0, 0, a)
	ns.row.order = make([dynamic]Run_Key, 0, 0, a)
	ns.requests = make([dynamic]Request_Span, 0, 0, a)
	ns.glyph_buf = make([dynamic]u16, 0, 0, a)
	ns.point_buf = make([dynamic]CG_Point, 0, 0, a)
	ns.size_buf = make([dynamic]CG_Size, 0, 0, a)
	ns.index_buf = make([dynamic]CF.Index, 0, 0, a)
	ns.starts_buf = make([dynamic]uint, 0, 0, a)
	ns.keys = make([dynamic]Cluster_Key, 0, 0, a)
	ns.ready = true
}

// Releases every native reference but keeps scratch capacity.
@(private)
native_segment_release :: proc(ns: ^Native_Segment) {
	if ns.typesetter != nil {
		cf_release(ns.typesetter)
		ns.probe.cf_releases += 1
	}
	if ns.attributed != nil {
		cf_release(ns.attributed)
		ns.probe.cf_releases += 1
	}
	if ns.cf_text != nil {
		cf_release(ns.cf_text)
		ns.probe.cf_releases += 1
	}
	ns.typesetter, ns.attributed, ns.cf_text = nil, nil, nil
	ns.total16 = 0
}

@(private)
native_segment_destroy :: proc(ns: ^Native_Segment) {
	if !ns.ready {
		return
	}
	native_segment_release(ns)
	delete(ns.text_bytes)
	delete(ns.scalar_bytes)
	delete(ns.scalar_units)
	delete(ns.lattice_bytes)
	delete(ns.lattice_units)
	delete(ns.row.glyphs)
	delete(ns.row.stops)
	delete(ns.row.runs)
	delete(ns.row.order)
	delete(ns.requests)
	delete(ns.glyph_buf)
	delete(ns.point_buf)
	delete(ns.size_buf)
	delete(ns.index_buf)
	delete(ns.starts_buf)
	delete(ns.keys)
	ns^ = {}
}

@(private)
is_hard_control :: proc(ch: rune) -> bool {
	switch ch {
	case 0x0A, 0x0B, 0x0C, 0x0D, 0x85, 0x2028, 0x2029:
		return true
	}
	return false
}

@(private)
gekko_error :: proc(err: gt.Error) -> Error {
	#partial switch err {
	case .None:
		return .None
	case .Invalid_UTF8:
		return .Invalid_Utf8
	case .Allocation:
		return .Out_Of_Memory
	case .Too_Large:
		return .Overflow
	case .Bad_Size, .Bad_Input, .Hard_Break:
		return .Invalid_Data
	}
	return .Native
}

// UTF-16 offset to display byte, flooring inside a scalar.
@(private)
unit_to_byte :: proc(ns: ^Native_Segment, unit: uint) -> uint {
	count := count_le(ns.scalar_units[:], unit)
	return ns.scalar_bytes[max(count - 1, 0)]
}

// Display byte to UTF-16 offset, flooring inside a scalar.
@(private)
byte_to_unit :: proc(ns: ^Native_Segment, offset: uint) -> uint {
	count := count_le(ns.scalar_bytes[:], offset)
	return ns.scalar_units[max(count - 1, 0)]
}

// Fills the prefix tables for `text` and returns whether hard controls need
// replacement in the native string.
@(private)
build_prefix :: proc(ns: ^Native_Segment, text: string) -> (has_controls: bool, ok: bool) {
	clear(&ns.scalar_bytes)
	clear(&ns.scalar_units)
	units: uint
	index := 0
	for index < len(text) {
		ch, size := utf8.decode_rune_in_string(text[index:])
		if !push(&ns.scalar_bytes, uint(index)) || !push(&ns.scalar_units, units) {
			return false, false
		}
		if is_hard_control(ch) {
			has_controls = true
		}
		units += 2 if ch >= 0x10000 else 1
		index += size
	}
	ok = push(&ns.scalar_bytes, uint(len(text))) && push(&ns.scalar_units, units)
	return has_controls, ok
}

// The legal caret lattice of one display text, from Gekko's boundary query: no font and no
// line. Gekko's line_init, which this stands for, would also refuse a size and a family that
// the boundary query never sees, so those two refusals are kept here. Its native font and
// line failures cannot be lost: nf.base was created from the same family and size, and the
// typesetter line that follows reports its own.
@(private)
caret_lattice :: proc(ns: ^Native_Segment, nf: ^Native_Fonts, native_text: string) -> Error {
	if f64(nf.base_size) > gt.MAX_FONT_SIZE {
		return gekko_error(.Bad_Size)
	}
	if len(nf.family) > gt.MAX_FAMILY_BYTES {
		return gekko_error(.Too_Large)
	}
	if !utf8.valid_string(nf.family) {
		return gekko_error(.Invalid_UTF8)
	}
	ns.probe.caret_boundaries += 1
	units, boundary_err := gt.caret_boundaries(native_text, nf.allocator)
	if boundary_err != .None {
		return gekko_error(boundary_err)
	}
	defer delete(units, nf.allocator)
	for stop in units {
		if stop < 0 {
			return .Native
		}
		unit := uint(stop)
		offset := unit_to_byte(ns, unit)
		if byte_to_unit(ns, offset) != unit {
			return .Native
		}
		if !push(&ns.lattice_units, unit) || !push(&ns.lattice_bytes, offset) {
			return .Out_Of_Memory
		}
	}
	if len(ns.lattice_units) == 0 || ns.lattice_units[0] != 0 || ns.lattice_units[len(ns.lattice_units) - 1] != uint(ns.total16) {
		return .Native
	}
	return .None
}

// native_segment_begin shapes one display text. `runs` must cover the text and
// `fragments` (when present) must partition it. Hard controls become
// zero-advance U+200B so UTF-16 offsets and scalar boundaries are unchanged.
@(private)
native_segment_begin :: proc(
	ns: ^Native_Segment,
	nf: ^Native_Fonts,
	text: string,
	runs: []Text_Run,
	fragments: []Size_Range,
) -> Error {
	native_segment_release(ns)
	clear(&ns.requests)
	has_controls, prefix_ok := build_prefix(ns, text)
	if !prefix_ok {
		return .Out_Of_Memory
	}
	total := uint(len(text))
	covered: uint
	for run in runs {
		sum, fits := add_checked(covered, run.len)
		if !fits {
			return .Overflow
		}
		covered = sum
	}
	if covered != total {
		return .Invalid_Data
	}
	cursor: uint
	for fragment in fragments {
		if fragment.bytes.from != cursor || fragment.bytes.to < fragment.bytes.from {
			return .Invalid_Data
		}
		cursor = fragment.bytes.to
	}
	if len(fragments) > 0 && cursor != total {
		return .Invalid_Data
	}
	ns.total16 = int(ns.scalar_units[len(ns.scalar_units) - 1])
	clear(&ns.lattice_bytes)
	clear(&ns.lattice_units)
	if ns.total16 == 0 {
		if !push(&ns.lattice_bytes, 0) || !push(&ns.lattice_units, 0) {
			return .Out_Of_Memory
		}
		return .None
	}

	native_text := text
	if has_controls {
		clear(&ns.text_bytes)
		index := 0
		for index < len(text) {
			ch, size := utf8.decode_rune_in_string(text[index:])
			if is_hard_control(ch) {
				if !push(&ns.text_bytes, 0xE2) || !push(&ns.text_bytes, 0x80) || !push(&ns.text_bytes, 0x8B) {
					return .Out_Of_Memory
				}
			} else {
				for k in 0 ..< size {
					if !push(&ns.text_bytes, text[index + k]) {
						return .Out_Of_Memory
					}
				}
			}
			index += size
		}
		native_text = string(ns.text_bytes[:])
	}

	if err := caret_lattice(ns, nf, native_text); err != .None {
		return err
	}

	ns.cf_text = cf_utf8(native_text)
	if ns.cf_text == nil || cf_string_length(ns.cf_text) != ns.total16 {
		native_segment_release(ns)
		return .Native
	}
	mutable := CF.AttributedStringCreateMutable(nil, 0)
	if cf_made(rawptr(mutable)) == nil {
		native_segment_release(ns)
		return .Native
	}
	defer cf_release(rawptr(mutable))
	CF.AttributedStringReplaceString(mutable, CF_Range{0, 0}, CF.StringRef(ns.cf_text))
	if int(CF.AttributedStringGetLength(mutable)) != ns.total16 {
		native_segment_release(ns)
		return .Native
	}
	if ferr := apply_fonts(ns, nf, mutable, runs, fragments); ferr != .None {
		native_segment_release(ns)
		return ferr
	}
	if nf.tracking != 0 {
		value := f64(nf.tracking)
		number := cf_made(cf_number_create(nil, NUMBER_FLOAT64, &value))
		if number == nil {
			native_segment_release(ns)
			return .Native
		}
		CF.AttributedStringSetAttribute(mutable, CF_Range{0, CF.Index(ns.total16)}, CT.kKernAttributeName, number)
		cf_release(number)
	}
	ns.attributed = cf_made(rawptr(CF.AttributedStringCreateCopy(nil, mutable)))
	if ns.attributed == nil {
		native_segment_release(ns)
		return .Native
	}
	// Let CoreText resolve each run. Forcing a single embedding level
	// loses secondary caret positions in mixed Hebrew/Arabic and Latin.
	ns.probe.typesetter_create += 1
	ns.typesetter = cf_made(ct_typesetter_create(ns.attributed, nil))
	if ns.typesetter == nil {
		native_segment_release(ns)
		return .Native
	}
	return .None
}

// Sets one CTFont per elementary interval of (style run, size fragment).
@(private)
apply_fonts :: proc(ns: ^Native_Segment, nf: ^Native_Fonts, mutable: $M, runs: []Text_Run, fragments: []Size_Range) -> Error {
	total := uint(ns.scalar_bytes[len(ns.scalar_bytes) - 1])
	position: uint
	run_index, fragment_index := 0, 0
	run_end: uint
	if len(runs) > 0 {
		run_end = runs[0].len
	}
	fragment_end := total
	if len(fragments) > 0 {
		fragment_end = fragments[0].bytes.to
	}
	for position < total {
		for run_end <= position && run_index + 1 < len(runs) {
			run_index += 1
			run_end += runs[run_index].len
		}
		for fragment_end <= position && fragment_index + 1 < len(fragments) {
			fragment_index += 1
			fragment_end = fragments[fragment_index].bytes.to
		}
		stop := min(run_end, fragment_end, total)
		if stop <= position {
			return .Invalid_Data
		}
		size := nf.base_size
		if len(fragments) > 0 {
			size = fragments[fragment_index].size
		}
		style := runs[run_index].style
		font, font_err := font_for(nf, size, style.weight, style.italic)
		if font_err != .None {
			return font_err
		}
		from16, to16 := byte_to_unit(ns, position), byte_to_unit(ns, stop)
		if to16 > from16 {
			CF.AttributedStringSetAttribute(mutable, CF_Range{CF.Index(from16), CF.Index(to16 - from16)}, CT.kFontAttributeName, font)
			request := Face_Request{size, fc.clamp_weight(style.weight), style.italic}
			if !push(&ns.requests, Request_Span{int(to16), request}) {
				return .Out_Of_Memory
			}
		}
		position = stop
	}
	return .None
}

// Index of the greatest lattice stop at or before a UTF-16 offset.
@(private)
lattice_floor :: proc(ns: ^Native_Segment, unit: uint) -> int {
	return max(count_le(ns.lattice_units[:], unit) - 1, 0)
}

@(private)
finite_f32 :: proc(value: f64) -> (f32, bool) {
	narrowed := f32(value)
	return narrowed, finite32(narrowed)
}

// native_row lays out display bytes [from, to) as one typesetter line and
// extracts its glyphs, legal stops and metrics into ns.row. Glyph runs are
// copied in bulk and emitted in visual order. A glyph's logical cluster ends at
// the next larger distinct string index of its CTRun (or the run end), found by
// binary search in the sorted distinct starts, so runs whose string indices are
// not monotone along the glyphs (kCTRunStatusNonMonotonic) shape like any other.
@(private)
native_row :: proc(ns: ^Native_Segment, nf: ^Native_Fonts, from, to: uint) -> Error {
	row := &ns.row
	clear(&row.glyphs)
	clear(&row.stops)
	clear(&row.runs)
	clear(&row.order)
	row.ascent, row.descent, row.leading, row.width, row.has_rtl = 0, 0, 0, 0, false
	if from > to || to > ns.scalar_bytes[len(ns.scalar_bytes) - 1] {
		return .Invalid_Data
	}
	if ns.total16 == 0 || from == to {
		ascent, ascent_ok := finite_f32(f64(CT.FontGetAscent(CT.FontRef(nf.base))))
		descent, descent_ok := finite_f32(f64(CT.FontGetDescent(CT.FontRef(nf.base))))
		if !ascent_ok || !descent_ok {
			return .Native
		}
		row.ascent, row.descent = ascent, descent
		if !push(&row.stops, Row_Stop{from, 0, 0, false}) {
			return .Out_Of_Memory
		}
		return .None
	}
	from16, to16 := int(byte_to_unit(ns, from)), int(byte_to_unit(ns, to))
	if from == 0 && to == ns.scalar_bytes[len(ns.scalar_bytes) - 1] {
		ns.probe.line_full += 1
	} else {
		ns.probe.line_range += 1
	}
	line := cf_made(ct_typesetter_line(ns.typesetter, CF_Range{CF.Index(from16), CF.Index(to16 - from16)}))
	if line == nil {
		return .Native
	}
	defer cf_release(line)
	ascent, descent, leading: CG.Float
	width := CT.LineGetTypographicBounds(CT.LineRef(line), &ascent, &descent, &leading)
	row_ok: bool
	row.width, row_ok = finite_f32(f64(width))
	asc32, asc_ok := finite_f32(f64(ascent))
	desc32, desc_ok := finite_f32(f64(descent))
	lead32, lead_ok := finite_f32(f64(leading))
	if !row_ok || !asc_ok || !desc_ok || !lead_ok || row.width < 0 || asc32 < 0 || desc32 < 0 {
		return .Native
	}
	row.ascent, row.descent, row.leading = asc32, desc32, max(lead32, 0)

	runs := CT.LineGetGlyphRuns(CT.LineRef(line))
	run_count := 0
	if runs != nil {
		run_count = int(CF.ArrayGetCount(runs))
	}
	for run_index in 0 ..< run_count {
		run := CF.ArrayGetValueAtIndex(runs, CF.Index(run_index))
		if run == nil {
			return .Native
		}
		count := int(CT.RunGetGlyphCount(CT.RunRef(run)))
		if count < 0 {
			return .Native
		}
		if count == 0 {
			continue
		}
		if resize(&ns.glyph_buf, count) != nil ||
		   resize(&ns.point_buf, count) != nil ||
		   resize(&ns.size_buf, count) != nil ||
		   resize(&ns.index_buf, count) != nil {
			return .Out_Of_Memory
		}
		everything := CF_Range{0, 0}
		ct_run_glyphs(run, everything, raw_data(ns.glyph_buf))
		ct_run_positions(run, everything, raw_data(ns.point_buf))
		ct_run_advances(run, everything, raw_data(ns.size_buf))
		CT.RunGetStringIndices(CT.RunRef(run), everything, raw_data(ns.index_buf))
		span := ct_run_string_range(run)
		rtl := ct_run_status(run) & STATUS_RTL != 0
		if rtl {
			row.has_rtl = true
		}
		attributes := ct_run_attributes(run)
		font: rawptr
		if attributes != nil {
			font = cf_dictionary_value(attributes, rawptr(CT.kFontAttributeName))
		}
		if font == nil || span.location < CF.Index(from16) || span.length < 0 || span.location + span.length > CF.Index(to16) {
			return .Native
		}
		interval := 0
		for interval < len(ns.requests) && ns.requests[interval].to <= int(span.location) {
			interval += 1
		}
		if interval == len(ns.requests) {
			return .Native
		}
		face, face_err := face_of(nf, font, ns.requests[interval].request)
		if face_err != .None {
			return face_err
		}
		run_end := uint(span.location + span.length)

		// Distinct logical cluster starts of the run, ascending. The end of a
		// cluster is the next distinct start, or the end of the run.
		clear(&ns.starts_buf)
		for index in ns.index_buf[:count] {
			if index < span.location || uint(index) >= run_end {
				return .Native
			}
			if !push(&ns.starts_buf, uint(index)) {
				return .Out_Of_Memory
			}
		}
		slice.sort(ns.starts_buf[:])
		unique_count := 0
		for k in 0 ..< len(ns.starts_buf) {
			if unique_count > 0 && ns.starts_buf[unique_count - 1] == ns.starts_buf[k] {
				continue
			}
			ns.starts_buf[unique_count] = ns.starts_buf[k]
			unique_count += 1
		}
		starts := ns.starts_buf[:unique_count]

		first_glyph := len(row.glyphs)
		run_from, run_to := max(uint), uint(0)
		left, right := max(f32), -max(f32)
		monotone := true
		for g in 0 ..< count {
			cluster_start := uint(ns.index_buf[g])
			cluster_end := run_end
			if at := count_le(starts, cluster_start); at < len(starts) {
				cluster_end = starts[at]
			}
			display_from := unit_to_byte(ns, cluster_start)
			display_to := unit_to_byte(ns, cluster_end)
			if display_to <= display_from {
				return .Native
			}
			point := ns.point_buf[g]
			advance := ns.size_buf[g]
			px, px_ok := finite_f32(f64(point.x))
			py, py_ok := finite_f32(f64(point.y))
			ax, ax_ok := finite_f32(f64(advance.width))
			ay, ay_ok := finite_f32(f64(advance.height))
			if !px_ok || !py_ok || !ax_ok || !ay_ok {
				return .Native
			}
			if g > 0 {
				before := row.glyphs[len(row.glyphs) - 1]
				if rtl {
					monotone = monotone && display_from <= before.from && display_to <= before.to
				} else {
					monotone = monotone && display_from >= before.from && display_to >= before.to
				}
			}
			glyph := Row_Glyph{ns.glyph_buf[g], face, display_from, display_to, px, py, ax, ay, rtl, u32(run_index)}
			if !push(&row.glyphs, glyph) {
				return .Out_Of_Memory
			}
			run_from, run_to = min(run_from, display_from), max(run_to, display_to)
			left, right = min(left, min(px, px + ax)), max(right, max(px, px + ax))
		}
		if !push(&row.runs, Row_Run{first_glyph, len(row.glyphs), run_from, run_to, left, right, rtl, monotone}) {
			return .Out_Of_Memory
		}
	}
	for run, index in row.runs {
		if !push(&row.order, Run_Key{run.from, index}) {
			return .Out_Of_Memory
		}
	}
	slice.sort_by(row.order[:], run_key_less)

	first := count_less(ns.lattice_bytes[:], from)
	for k := first; k < len(ns.lattice_bytes) && ns.lattice_bytes[k] <= to; k += 1 {
		secondary: CG.Float
		primary := CT.LineGetOffsetForStringIndex(CT.LineRef(line), CF.Index(ns.lattice_units[k]), &secondary)
		primary32, primary_ok := finite_f32(f64(primary))
		secondary32, secondary_ok := finite_f32(f64(secondary))
		if !primary_ok || !secondary_ok {
			return .Native
		}
		stop := Row_Stop{ns.lattice_bytes[k], primary32, secondary32, abs(secondary32 - primary32) > 1e-4}
		if !push(&row.stops, stop) {
			return .Out_Of_Memory
		}
	}
	// A logical predecessor need not be the visual left neighbour with RTL runs.
	if !row.has_rtl {
		return place_zero_width_stops(ns)
	}
	return .None
}

// Reports whether the native string holds U+200B at `unit`: a replaced hard
// control or a literal one. cf_text survives a shape cache restore.
@(private)
is_zero_width_unit :: proc(ns: ^Native_Segment, unit: uint) -> bool {
	if unit >= uint(ns.total16) {
		return false
	}
	buffer: [3]u8
	used: CF.Index
	CF.StringGetBytes(CF.StringRef(ns.cf_text), CF_Range{CF.Index(unit), 1}, UTF8_ENCODING, 0, false, &buffer[0], CF.Index(len(buffer)), &used)
	return used == 3 && buffer == [3]u8{0xE2, 0x80, 0x8B}
}

// Puts each stop that precedes a zero-width unit at the right edge of the
// content before it in an all-LTR row, or at 0 without any. CoreText's string
// offset is not relied on there. Consecutive zero-width units share that edge.
@(private)
place_zero_width_stops :: proc(ns: ^Native_Segment) -> Error {
	row := &ns.row
	keyed := false
	cursor := 0
	edge: f32
	for &stop in row.stops {
		if !is_zero_width_unit(ns, byte_to_unit(ns, stop.offset)) {
			continue
		}
		if !keyed {
			// Here a key's advance holds the glyph's right edge.
			clear(&ns.keys)
			for glyph in row.glyphs {
				if is_zero_width_unit(ns, byte_to_unit(ns, glyph.from)) {
					continue
				}
				if !push(&ns.keys, Cluster_Key{glyph.from, glyph.x + glyph.adv_x}) {
					return .Out_Of_Memory
				}
			}
			slice.sort_by(ns.keys[:], proc(lhs, rhs: Cluster_Key) -> bool {
					return lhs.from < rhs.from
				})
			keyed = true
		}
		for cursor < len(ns.keys) && ns.keys[cursor].from < stop.offset {
			edge = max(edge, ns.keys[cursor].advance)
			cursor += 1
		}
		stop = Row_Stop{stop.offset, edge, edge, false}
	}
	return .None
}

// native_logical_stops measures the whole segment as one line and returns the
// logical cumulative x of every lattice stop. Pure LTR text uses the native
// primary offsets; text with RTL runs sums cluster advances in logical order,
// so wrapping never depends on visual order.
@(private)
native_logical_stops :: proc(ns: ^Native_Segment, nf: ^Native_Fonts, out: ^[dynamic]Stop) -> Error {
	clear(out)
	total := ns.scalar_bytes[len(ns.scalar_bytes) - 1]
	if err := native_row(ns, nf, 0, total); err != .None {
		return err
	}
	row := &ns.row
	if !row.has_rtl {
		for stop in row.stops {
			if !push(out, Stop{stop.offset, stop.primary}) {
				return .Out_Of_Memory
			}
		}
		return .None
	}
	clear(&ns.keys)
	for glyph in row.glyphs {
		if !push(&ns.keys, Cluster_Key{glyph.from, glyph.adv_x}) {
			return .Out_Of_Memory
		}
	}
	slice.sort_by(ns.keys[:], proc(lhs, rhs: Cluster_Key) -> bool {
			return lhs.from < rhs.from
		})
	cursor := 0
	sum: f32
	for k in 0 ..< len(ns.lattice_bytes) {
		offset := ns.lattice_bytes[k]
		for cursor < len(ns.keys) && ns.keys[cursor].from < offset {
			sum += ns.keys[cursor].advance
			cursor += 1
		}
		if !push(out, Stop{offset, sum}) {
			return .Out_Of_Memory
		}
	}
	return .None
}

// native_suggest_breaks asks the typesetter for greedy break counts at `width`
// and snaps each to the lattice, advancing by at least one stop. The result is
// display bytes from 0 to the segment length.
@(private)
native_suggest_breaks :: proc(ns: ^Native_Segment, width: f32, out: ^[dynamic]uint) -> Error {
	clear(out)
	if !push(out, 0) {
		return .Out_Of_Memory
	}
	start := 0
	for start < ns.total16 {
		ns.probe.suggest += 1
		count := int(ct_typesetter_suggest(ns.typesetter, CF.Index(start), CG.Float(width)))
		if count < 1 {
			count = 1
		}
		finish := min(start + count, ns.total16)
		k := lattice_floor(ns, uint(finish))
		if int(ns.lattice_units[k]) <= start {
			k = lattice_floor(ns, uint(start)) + 1
			if k >= len(ns.lattice_units) {
				return .Native
			}
		}
		finish = int(ns.lattice_units[k])
		if !push(out, ns.lattice_bytes[k]) {
			return .Out_Of_Memory
		}
		start = finish
	}
	return .None
}
