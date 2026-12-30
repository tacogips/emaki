#+build darwin
package rich_paint

// Face admission and glyph rasters. Glyph IDs and pens come from the layout View; nothing
// here maps text to glyphs, so no system font reshaping can change a positioned glyph.
// Use the same Darwin framework types throughout layout and paint.

import "core:strings"
import CF "core:sys/darwin/CoreFoundation"
import CG "core:sys/darwin/CoreGraphics"
import CT "core:sys/darwin/CoreText"
import rl "../rich_layout"
import text "../../vendor/gekko/text"

// A resolved, verified CTFont. Owned by the painter.
Font_Rec :: struct {
	name:   string, // owned copy of the PostScript name
	size:   f32,
	ref:    rawptr, // owned CTFontRef
	ascent: f64,
	// Set when the View carried details. `identity` is then part of the key.
	enriched: bool,
	identity: rl.Face_Identity,
}

// Outcome of looking a face up among a painter's resident fonts.
Font_Admission :: enum u8 {
	Hit,
	Create,
	Bad_Face,
	Limit,
}

// font_admit validates a request and finds its resident id. A hit needs equal
// name, size and, for a request with a detail, identity. Records made with and
// without a detail never serve each other.
font_admit :: proc(fonts: []Font_Rec, max_fonts: int, name: string, size: f32, detail: ^rl.Face_Detail) -> (id: int, admission: Font_Admission) {
	if len(name) == 0 || len(name) > 255 || !finite32(size) || !(size > 0) || size > 4096 {
		return 0, .Bad_Face
	}
	if detail != nil && !rl.face_valid(rl.Face{name, size}, detail^) {
		return 0, .Bad_Face
	}
	for f, i in fonts {
		if f.size == size && f.name == name && f.enriched == (detail != nil) && (detail == nil || f.identity == detail.identity) {
			return i, .Hit
		}
	}
	if len(fonts) >= max_fonts {
		return 0, .Limit
	}
	return len(fonts), .Create
}

@(private = "file")
utf8_encoding :: proc() -> CF.StringEncoding {
	return CF.StringEncoding(CF.StringBuiltInEncodings.UTF8)
}

@(private = "file")
cf_string_new :: proc(s: string) -> rawptr {
	dummy: [1]u8
	ptr: ^CF.UInt8 = (^CF.UInt8)(&dummy[0])
	if len(s) > 0 {
		ptr = (^CF.UInt8)(raw_data(s))
	}
	return rawptr(CF.StringCreateWithBytes(nil, ptr, CF.Index(len(s)), utf8_encoding(), false))
}

// cf_string_equals compares a CFString with an Odin string without allocating.
@(private = "file")
cf_string_equals :: proc(s: rawptr, want: string) -> (equal: bool, ok: bool) {
	if s == nil {
		return false, false
	}
	n := CF.StringGetLength(CF.StringRef(s))
	needed: CF.Index
	if CF.StringGetBytes(CF.StringRef(s), CF.Range{0, n}, utf8_encoding(), 0, false, nil, 0, &needed) != n || needed < 0 {
		return false, false
	}
	if int(needed) != len(want) {
		return false, true
	}
	if needed == 0 {
		return true, true
	}
	buffer: [256]u8
	if int(needed) > len(buffer) {
		return false, true // longer than any name we would have accepted
	}
	used: CF.Index
	if CF.StringGetBytes(CF.StringRef(s), CF.Range{0, n}, utf8_encoding(), 0, false, &buffer[0], needed, &used) != n || used != needed {
		return false, false
	}
	return string(buffer[:int(needed)]) == want, true
}

// font_is reports whether `font` has exactly this PostScript name and size.
@(private = "file")
font_is :: proc(font: CT.FontRef, name: string, size: f32) -> (same: bool, ok: bool) {
	psn := rawptr(CT.FontCopyPostScriptName(font))
	same, ok = cf_string_equals(psn, name)
	if psn != nil {
		CF.Release(CF.TypeRef(psn))
	}
	return same && CT.FontGetSize(font) == f64(size), ok
}

// ui_variant_for is the hidden-face lookup. rich_layout resolves an empty family to the
// system UI font and derives bold and italic faces with symbolic traits, and its script
// fallbacks with CTFontCreateForString on that derived face. Probe the same four trait
// variants of the UI font in a fixed order: the variant itself first, then (when a
// cluster is known) the fallback CoreText picks for the cluster on that variant. Only an
// exact PostScript name and size match is returned (+1 owned); nothing is guessed.
// `created` reports whether any candidate existed, to tell a substitution from no font.
@(private = "file")
ui_variant_for :: proc(name: string, size: f32, cluster: string) -> (font: CT.FontRef, created: bool, err: Error) {
	sample: rawptr
	if len(cluster) > 0 {
		sample = cf_string_new(cluster) // nil (not UTF-8): the cluster is simply not probed
	}
	defer if sample != nil {CF.Release(CF.TypeRef(sample))}
	variants := [4]CT.FontSymbolicTraits{{}, {.Bold}, {.Italic}, {.Bold, .Italic}}
	for traits in variants {
		// Every candidate is a fresh +1 reference: the UI font itself or a trait copy of it.
		variant := CT.FontCreateUIFontForLanguage(.System, CG.Float(size), nil)
		if variant == nil {
			return nil, created, .Bad_Face
		}
		if traits != {} {
			traited := CT.FontCreateCopyWithSymbolicTraits(variant, CG.Float(size), nil, traits, {.Bold, .Italic})
			CF.Release(CF.TypeRef(variant))
			if traited == nil {
				continue
			}
			variant = traited
		}
		created = true
		if same, ok := font_is(variant, name, size); ok && same {
			return variant, true, .None
		}
		if sample != nil {
			units := CF.StringGetLength(CF.StringRef(sample))
			sub := CT.FontCreateForString(variant, CF.StringRef(sample), CF.Range{0, units})
			if sub != nil {
				if same, ok := font_is(sub, name, size); ok && same {
					CF.Release(CF.TypeRef(variant))
					return sub, true, .None
				}
				CF.Release(CF.TypeRef(sub))
			}
		}
		CF.Release(CF.TypeRef(variant))
	}
	return nil, created, .None
}

// font_resolve returns the painter-local id of the exact face, creating and
// verifying it on first use. With a detail rich_layout checks the complete
// identity. Without one only name and size are known. A CoreText substitute is
// an explicit error, never a silent fallback.
font_resolve :: proc(p: ^Painter, name: string, size: f32, cluster: string, detail: ^rl.Face_Detail = nil) -> (id: u32, err: Error) {
	found, admission := font_admit(p.fonts[:], p.limits.max_fonts, name, size, detail)
	switch admission {
	case .Hit:
		return u32(found), .None
	case .Bad_Face:
		return 0, .Bad_Face
	case .Limit:
		return 0, .Limit
	case .Create:
	}
	font: rawptr
	if detail == nil {
		legacy, lerr := legacy_font(name, size, cluster)
		if lerr != .None {
			return 0, lerr
		}
		font = legacy
	} else {
		exact, status := rl.resolve_face(rl.Face{name, size}, detail^, cluster)
		switch status {
		case .Ok:
			font = rawptr(exact)
		case .Bad_Face:
			return 0, .Bad_Face
		case .Substituted:
			return 0, .Face_Substituted
		case .Native:
			return 0, .Native
		}
	}
	owned, clone_err := strings.clone(name, p.allocator)
	if clone_err != nil {
		CF.Release(CF.TypeRef(font))
		return 0, .Out_Of_Memory
	}
	rec := Font_Rec {
		name     = owned,
		size     = size,
		ref      = font,
		ascent   = CT.FontGetAscent(CT.FontRef(font)),
		enriched = detail != nil,
	}
	if detail != nil {
		rec.identity = detail.identity
	}
	if _, aerr := append(&p.fonts, rec); aerr != nil {
		delete(owned, p.allocator)
		CF.Release(CF.TypeRef(font))
		return 0, .Out_Of_Memory
	}
	return u32(len(p.fonts) - 1), .None
}

// legacy_font recreates a face known only by name and size, +1 owned.
@(private = "file")
legacy_font :: proc(name: string, size: f32, cluster: string) -> (result: rawptr, err: Error) {
	cf_name := cf_string_new(name)
	if cf_name == nil {
		return nil, .Native
	}
	defer CF.Release(CF.TypeRef(cf_name))
	font: rawptr
	if name[0] == '.' {
		// Hidden system UI faces (".SFNS-Regular", ".SFNS-Bold", ...) cannot be recreated by
		// PostScript name: CoreText would substitute. Recreate them the way rich_layout
		// derived them (UI font, symbolic traits, fallback for the original cluster); only
		// an exact name and size match is accepted, nothing is shaped or guessed.
		ui, created, uerr := ui_variant_for(name, size, cluster)
		if uerr != .None {
			return nil, uerr
		}
		if ui == nil {
			if created {
				return nil, Error.Face_Substituted
			}
			return nil, Error.Bad_Face
		}
		font = rawptr(ui)
	} else {
		font = rawptr(CT.FontCreateWithName(CF.StringRef(cf_name), f64(size), nil))
	}
	if font == nil {
		return nil, .Bad_Face
	}
	psn := rawptr(CT.FontCopyPostScriptName(CT.FontRef(font)))
	same, ok := cf_string_equals(psn, name)
	if psn != nil {
		CF.Release(CF.TypeRef(psn))
	}
	if !ok {
		CF.Release(CF.TypeRef(font))
		return nil, .Native
	}
	if !same || CT.FontGetSize(CT.FontRef(font)) != f64(size) {
		CF.Release(CF.TypeRef(font))
		return nil, .Face_Substituted
	}
	return font, .None
}

fonts_destroy :: proc(p: ^Painter) {
	for f in p.fonts {
		CF.Release(CF.TypeRef(f.ref))
		delete(f.name, p.allocator)
	}
	delete(p.fonts)
	p.fonts = nil
}

// raster_error keeps the painter's meaning of each way Gekko can refuse a glyph.
@(private = "file")
raster_error :: proc(e: text.Error) -> Error {
	#partial switch e {
	case .None:
		return .None
	case .Bad_Input:
		return .Bad_Input
	case .Allocation:
		return .Out_Of_Memory
	case .Too_Large:
		return .Limit
	}
	return .Native
}

// raster_glyph draws exactly the supplied glyph ID of a resident face through Gekko into a
// premultiplied BGRA8 bitmap. The caller owns the bitmap (text.bitmap_destroy), which uses
// the painter allocator. `color` is straight RGBA; alpha is applied once to all four
// channels. Gekko's `context_defaults` gives the pixels of a fresh bitmap context, which the
// cached phases were drawn with.
raster_glyph :: proc(
	p: ^Painter,
	font_id: u32,
	glyph: u16,
	phase: [2]int,
	scale: [2]f64,
	color: Color,
) -> (
	bm: text.Bitmap,
	err: Error,
) {
	if int(font_id) >= len(p.fonts) {
		return {}, .Bad_Input
	}
	// lifetime: the painter owns the CTFont in p.fonts; Gekko borrows it for this call only.
	face := CT.FontRef(p.fonts[font_id].ref)
	phase_px := [2]f64{f64(phase.x) / PHASES, f64(phase.y) / PHASES}
	got, gerr := text.raster_glyph(face, glyph, phase_px, scale, color, p.allocator, true)
	if gerr != .None {
		return {}, raster_error(gerr)
	}
	return got, .None
}
