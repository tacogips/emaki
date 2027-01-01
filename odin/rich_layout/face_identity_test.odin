#+build darwin
#+test
package rich_layout

import "core:testing"
import CF "core:sys/darwin/CoreFoundation"
import CG "core:sys/darwin/CoreGraphics"
import CT "core:sys/darwin/CoreText"
import gt "../../vendor/gekko/text"
import NS "core:sys/darwin/Foundation"
import c "../rich_commands"
import t "../typography"

@(test)
resolved_faces_are_exact_balanced_and_survive_the_cache :: proc(tt: ^testing.T) {
	NS.scoped_autoreleasepool()
	start := cf_ledger_snapshot()
	{
		w, oracle: Workspace
		testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None)
		defer workspace_destroy(&w)
		testing.expect_value(tt, workspace_init(&oracle, context.allocator), Error.None)
		defer workspace_destroy(&oracle)
		cached, plain: Plan
		defer plan_destroy(&cached)
		defer plan_destroy(&plain)
		editor: c.Rich_Commands
		body := "Hamburgefonstiv 日本語 😀 wraps over several rows of text"
		testing.expect_value(tt, c.init(&editor, body), c.Error.None)
		defer c.destroy(&editor)
		options := Options {
			inputs = {viewport = {0, 0, 400, 400}, wrap = true},
			font = t.Text_Style_Spec{size = 16, weight = 500, line_height = 20},
			foreground = {0, 0, 0, 1},
		}
		// Cold, warm, a new width on a cached shape and the first width again.
		for width in ([]i32{120, 120, 200, 120}) {
			options.inputs.wrap_width = width
			testing.expect_value(tt, build_commands(&cached, &w, &editor, options), Error.None)
			testing.expect_value(tt, build(&plain, &oracle, content(&editor), options), Error.None)
			got, want := view(&cached), view(&plain)
			testing.expect_value(tt, len(got.details), len(got.faces))
			if !testing.expect_value(tt, len(got.details), len(want.details)) {return}
			for detail, i in got.details {
				testing.expect(tt, detail == want.details[i], "cached detail differs from the uncached build")
				testing.expect(tt, got.faces[i] == want.faces[i])
			}
		}
		got := view(&cached)
		testing.expect(tt, len(got.faces) >= 3)
		for row in got.rows {
			for piece in row.pieces {
				for glyph in piece.glyphs {
					face, detail := got.faces[glyph.face], got.details[glyph.face]
					sample := got.text[glyph.bytes.from:glyph.bytes.to]
					font, status := resolve_face(face, detail, sample)
					if !testing.expectf(tt, status == .Ok, "%s: %v", face.postscript_name, status) {return}
					identity, ok := face_identity(rawptr(font))
					testing.expect(tt, ok && identity == detail.identity)
					CF.Release(CF.TypeRef(font))
					wrong := detail
					wrong.identity.italic = !wrong.identity.italic
					other, other_status := resolve_face(face, wrong, sample)
					testing.expect(tt, other == nil)
					testing.expect_value(tt, other_status, Face_Status.Substituted)
				}
			}
		}
	}
	acquired, released := cf_ledger_balance(start, cf_ledger_snapshot())
	testing.expect_value(tt, released, acquired)
}

// The installed system wght axis at both endpoints, its default and two nearby
// fractions. Candidates are varied here, not by resolve_face.
@(test)
variation_endpoints_and_fractions_are_recreated_exactly :: proc(tt: ^testing.T) {
	NS.scoped_autoreleasepool()
	start := cf_ledger_snapshot()
	{
		base := native_base_font("", 16)
		if !testing.expect(tt, base != nil) {return}
		defer cf_release(base)
		axes, axes_ok := gt.font_axes(CT.FontRef(base))
		if !testing.expect(tt, axes_ok) {return}
		weight_tag :: i64(0x77676874)
		axis: gt.Font_Axis
		for candidate in axes.items[:axes.count] {
			if candidate.id == weight_tag {
				axis = candidate
				break
			}
		}
		if !testing.expect(tt, axis.id == weight_tag, "the system UI font advertises no usable wght axis") {return}
		values := [5]f64{axis.lo, axis.def, axis.hi, 450.25, 450.5}
		seen: [5]Face_Identity
		for value, index in values {
			tag := weight_tag
			key := CF.NumberCreate(nil, .SInt64Type, &tag)
			if !testing.expect(tt, key != nil) {return}
			defer CF.Release(CF.TypeRef(key))
			descriptor := CT.FontCopyFontDescriptor(CT.FontRef(base))
			if !testing.expect(tt, descriptor != nil) {return}
			defer CF.Release(CF.TypeRef(descriptor))
			changed := CT.FontDescriptorCreateCopyWithVariation(descriptor, key, CG.Float(value))
			if !testing.expect(tt, changed != nil) {return}
			defer CF.Release(CF.TypeRef(changed))
			font := rawptr(CT.FontCreateCopyWithAttributes(CT.FontRef(base), 16, nil, changed))
			if !testing.expect(tt, font != nil) {return}
			defer CF.Release(font)
			name_ref := rawptr(CT.FontCopyPostScriptName(CT.FontRef(font)))
			defer CF.Release(name_ref)
			name, name_err := cf_to_owned(name_ref, context.temp_allocator)
			if !testing.expect_value(tt, name_err, Error.None) {return}

			identity, ok := face_identity(font)
			if !testing.expect(tt, ok) {return}
			found := false
			for i in 0 ..< int(identity.axis_count) {
				if identity.axes[i].id == weight_tag {
					found = true
					testing.expectf(tt, identity.axes[i].value == value, "wght %v read back as %v", value, identity.axes[i].value)
				}
			}
			testing.expect(tt, found, "wght axis missing from the identity")
			seen[index] = identity

			detail := Face_Detail{identity = identity, origin = {system = true, base_size = 16, size = 16, weight = 400}}
			resolved, status := resolve_face(Face{name, 16}, detail, "")
			if !testing.expectf(tt, status == .Ok, "wght %v (%s): %v", value, name, status) {continue}
			got, got_ok := face_identity(rawptr(resolved))
			testing.expectf(tt, got_ok && got == identity, "wght %v was not recreated exactly", value)
			CF.Release(CF.TypeRef(resolved))
		}
		for i in 0 ..< len(seen) {
			for j in i + 1 ..< len(seen) {
				testing.expectf(tt, seen[i] != seen[j], "wght %v and %v share an identity", values[i], values[j])
			}
		}
	}
	acquired, released := cf_ledger_balance(start, cf_ledger_snapshot())
	testing.expect_value(tt, released, acquired)
}

// A hidden fallback face cannot be recreated from its name or base alone. A
// missing, unrelated or malformed cluster must not yield some other face.
@(test)
hidden_fallback_needs_its_original_cluster :: proc(tt: ^testing.T) {
	NS.scoped_autoreleasepool()
	start := cf_ledger_snapshot()
	{
		w: Workspace
		testing.expect_value(tt, workspace_init(&w, context.allocator), Error.None)
		defer workspace_destroy(&w)
		p: Plan
		defer plan_destroy(&p)
		options := Options {
			inputs = {viewport = {0, 0, 400, 40}},
			font = t.Text_Style_Spec{size = 16, weight = 500, line_height = 20},
			foreground = {0, 0, 0, 1},
		}
		if !testing.expect_value(tt, build(&p, &w, Content{text = "日本"}, options), Error.None) {return}
		got := view(&p)
		if !testing.expect(tt, len(got.faces) == 1 && len(got.details) == 1) {return}
		face, detail := got.faces[0], got.details[0]
		if !testing.expectf(tt, len(face.postscript_name) > 0 && face.postscript_name[0] == '.', "no hidden fallback control, got %s", face.postscript_name) {return}
		for cluster in ([]string{"", "A", "\xff"}) {
			font, status := resolve_face(face, detail, cluster)
			testing.expectf(tt, font == nil, "cluster %q produced a face", cluster)
			testing.expect_value(tt, status, Face_Status.Substituted)
		}
		font, status := resolve_face(face, detail, "日")
		if testing.expect_value(tt, status, Face_Status.Ok) {
			CF.Release(CF.TypeRef(font))
		}
	}
	acquired, released := cf_ledger_balance(start, cf_ledger_snapshot())
	testing.expect_value(tt, released, acquired)
}
