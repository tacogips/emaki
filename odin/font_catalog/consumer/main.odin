#+build darwin
package main

// Public consumer for emaki:font_catalog integrated with emaki:rich_layout.
// Exercises supplied and native catalogs, ownership and failure rollback,
// the differential vectors, and real CoreText shaping at configured sizes,
// then prints FONT_RESOLUTION_CONSUMER_OK exactly once.

import "base:runtime"
import "core:fmt"
import "core:os"
import "core:strings"
import CF "core:sys/darwin/CoreFoundation"
import CG "core:sys/darwin/CoreGraphics"
import CT "core:sys/darwin/CoreText"
import fc "emaki:font_catalog"
import rr "emaki:rich"
import rc "emaki:rich_commands"
import rl "emaki:rich_layout"
import t "emaki:typography"

foreign import coretext "system:CoreText.framework"

@(default_calling_convention = "c")
foreign coretext {
	@(link_name = "CTFontCopyPostScriptName")
	ct_postscript :: proc(font: rawptr) -> rawptr ---
	@(link_name = "CTFontGetSize")
	ct_font_size :: proc(font: rawptr) -> CG.Float ---
}

check :: proc(cond: bool, label: string) {
	if !cond {
		fmt.eprintf("FONT_RESOLUTION_CONSUMER_FAIL %s\n", label)
		os.exit(1)
	}
}

A :: runtime.Allocator

Fail_State :: struct {
	backing: A,
	count:   int,
	fail_at: int,
}

fail_proc :: proc(
	data: rawptr,
	mode: runtime.Allocator_Mode,
	size, alignment: int,
	old_memory: rawptr,
	old_size: int,
	loc := #caller_location,
) -> ([]byte, runtime.Allocator_Error) {
	state := (^Fail_State)(data)
	#partial switch mode {
	case .Alloc, .Alloc_Non_Zeroed, .Resize, .Resize_Non_Zeroed:
		state.count += 1
		if state.fail_at != 0 && state.count == state.fail_at {
			return nil, .Out_Of_Memory
		}
	}
	return state.backing.procedure(state.backing.data, mode, size, alignment, old_memory, old_size, loc)
}

// ---------------------------------------------------------------------------
// Independent CoreText reference helpers (no catalog involvement).

cf_owned :: proc(object: rawptr, label: string) -> string {
	check(object != nil, label)
	sref := CF.StringRef(object)
	count := CF.StringGetLength(sref)
	needed: CF.Index
	enc := CF.StringEncoding(0x08000100)
	ok := CF.StringGetBytes(sref, {0, count}, enc, 0, false, nil, 0, &needed)
	check(ok == count && needed >= 0, label)
	if needed == 0 {
		return ""
	}
	buffer, err := make([]u8, int(needed), context.allocator)
	check(err == nil, label)
	used: CF.Index
	ok = CF.StringGetBytes(sref, {0, count}, enc, 0, false, raw_data(buffer), needed, &used)
	if ok != count || used != needed {
		_ = delete(buffer, context.allocator)
		check(false, label)
	}
	return string(buffer)
}

family_of :: proc(font: rawptr, label: string) -> string {
	ref := CT.FontCopyFamilyName(CT.FontRef(font))
	name := cf_owned(rawptr(ref), label)
	CF.Release(rawptr(ref))
	return name
}

postscript_of :: proc(font: rawptr, label: string) -> string {
	ref := ct_postscript(font)
	name := cf_owned(ref, label)
	CF.Release(ref)
	return name
}

create_family_font :: proc(family: string, size: f32) -> rawptr {
	dummy: [1]u8
	ptr: ^u8 = &dummy[0]
	if len(family) > 0 {
		ptr = raw_data(family)
	}
	name := CF.StringCreateWithBytes(nil, ptr, CF.Index(len(family)), CF.StringEncoding(0x08000100), false)
	if name == nil {
		return nil
	}
	defer CF.Release(rawptr(name))
	keys := [1]rawptr{rawptr(CT.kFontFamilyNameAttribute)}
	values := [1]rawptr{rawptr(name)}
	dict := CF.DictionaryCreate(nil, &keys[0], &values[0], 1, &CF.kTypeDictionaryKeyCallBacks, &CF.kTypeDictionaryValueCallBacks)
	if dict == nil {
		return nil
	}
	defer CF.Release(rawptr(dict))
	descriptor := CT.FontDescriptorCreateWithAttributes(dict)
	if descriptor == nil {
		return nil
	}
	defer CF.Release(rawptr(descriptor))
	return rawptr(CT.FontCreateWithFontDescriptor(descriptor, CG.Float(size), nil))
}

named_spec :: proc(raw: string, size: f32 = 16, weight: f32 = 400) -> t.Text_Style_Spec {
	return t.Text_Style_Spec{
		size = size, weight = weight, line_height = 20,
		family = t.Font_Slot{kind = .Named, name = raw},
	}
}

resolve_read :: proc(c: ^fc.Catalog, spec: t.Text_Style_Spec, label: string) -> (string, fc.Selection) {
	sel, err := fc.resolve(c, spec, {}, context.allocator)
	check(err == .None, label)
	name, rerr := fc.read(c, sel)
	check(rerr == .None, label)
	return name, sel
}

// ---------------------------------------------------------------------------
// Shaped-plan capture through the public rich_layout view.

Row_Geometry :: struct { y, height, baseline, origin_x: f32 }

Capture :: struct {
	names:    [dynamic]string,
	sizes:    [dynamic]f32,
	advances: [dynamic]f32,
	ids: [dynamic]u16,
	face_indices: [dynamic]uint,
	byte_starts: [dynamic]uint,
	rows: [dynamic]Row_Geometry,
	heights: [dynamic]f32,
	glyphs:   int,
}

capture_destroy :: proc(cap: ^Capture) {
	for name in cap.names {
		if len(name) > 0 {
			_ = delete(name, context.allocator)
		}
	}
	delete(cap.names)
	delete(cap.sizes)
	delete(cap.advances)
	delete(cap.ids)
	delete(cap.face_indices)
	delete(cap.byte_starts)
	delete(cap.rows)
	delete(cap.heights)
	cap^ = {}
}

capture_build :: proc(p: ^rl.Plan, w: ^rl.Workspace, data: rl.Content, options: rl.Options, label: string) -> Capture {
	err := rl.build(p, w, data, options)
	check(err == .None, label)
	frozen := rl.view(p)
	check(len(frozen.rows) > 0 && len(frozen.heights) > 0 && frozen.heights[0] > 0, label)
	cap: Capture
	cap.names = make([dynamic]string, 0, 4, context.allocator)
	cap.sizes = make([dynamic]f32, 0, 4, context.allocator)
	cap.advances = make([dynamic]f32, 0, 16, context.allocator)
	cap.ids = make([dynamic]u16, 0, 16, context.allocator)
	cap.face_indices = make([dynamic]uint, 0, 16, context.allocator)
	cap.byte_starts = make([dynamic]uint, 0, 16, context.allocator)
	cap.rows = make([dynamic]Row_Geometry, 0, 4, context.allocator)
	cap.heights = make([dynamic]f32, 0, 4, context.allocator)
	for height in frozen.heights {
		_, e := append(&cap.heights, height)
		check(e == nil, label)
	}
	for face in frozen.faces {
		cloned, cerr := strings.clone(face.postscript_name, context.allocator)
		check(cerr == nil, label)
		_, aerr := append(&cap.names, cloned)
		check(aerr == nil, label)
		_, serr := append(&cap.sizes, face.size)
		check(serr == nil, label)
	}
	for row in frozen.rows {
		_, row_err := append(&cap.rows, Row_Geometry{row.y, row.height, row.baseline, row.origin_x})
		check(row_err == nil, label)
		for piece in row.pieces {
			for glyph in piece.glyphs {
				check(int(glyph.face) < len(frozen.faces), label)
				check(glyph.advance.x >= 0, label)
				_, aerr := append(&cap.advances, glyph.advance.x)
				check(aerr == nil, label)
				_, id_err := append(&cap.ids, glyph.id)
				_, face_err := append(&cap.face_indices, glyph.face)
				_, byte_err := append(&cap.byte_starts, glyph.bytes.from)
				check(id_err == nil && face_err == nil && byte_err == nil, label)
				cap.glyphs += 1
			}
		}
	}
	check(cap.glyphs > 0, label)
	return cap
}

names_equal :: proc(a, b: []string) -> bool {
	if len(a) != len(b) {
		return false
	}
	for i in 0 ..< len(a) {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

captures_equal :: proc(a, b: ^Capture) -> bool {
	if a.glyphs != b.glyphs || !names_equal(a.names[:], b.names[:]) {
		return false
	}
	if len(a.sizes) != len(b.sizes) || len(a.advances) != len(b.advances) {
		return false
	}
	for i in 0 ..< len(a.sizes) {
		if a.sizes[i] != b.sizes[i] {
		return false
		}
	}
	if len(a.rows) != len(b.rows) || len(a.heights) != len(b.heights) { return false }
	for i in 0 ..< len(a.rows) { if a.rows[i] != b.rows[i] { return false } }
	for i in 0 ..< len(a.heights) { if a.heights[i] != b.heights[i] { return false } }
	for i in 0 ..< len(a.advances) {
		if a.advances[i] != b.advances[i] || a.ids[i] != b.ids[i] || a.face_indices[i] != b.face_indices[i] || a.byte_starts[i] != b.byte_starts[i] {
			return false
		}
	}
	return true
}

captures_differ :: proc(a, b: ^Capture) -> bool {
	if len(a.advances) != len(b.advances) {
		return true
	}
	for i in 0 ..< len(a.advances) {
		if a.advances[i] != b.advances[i] {
			return true
		}
	}
	return !names_equal(a.names[:], b.names[:])
}

rich_options :: proc(spec: t.Text_Style_Spec, font_key: u64 = 1) -> rl.Options {
	return rl.Options{
		inputs = rl.Inputs{viewport = {0, 0, 800, 200}, wrap_width = 800, font_key = font_key},
		font = spec,
		foreground = {0, 0, 0, 1},
	}
}

faces_contain :: proc(cap: ^Capture, needle: string) -> bool {
	for name in cap.names {
		if strings.contains(name, needle) {
			return true
		}
	}
	return false
}

all_faces_prefix :: proc(cap: ^Capture, prefix: string) -> bool {
	if len(cap.names) == 0 {
		return false
	}
	for name in cap.names {
		if !strings.has_prefix(name, prefix) {
			return false
		}
	}
	return true
}

all_sizes :: proc(cap: ^Capture, want: f32) -> bool {
	if len(cap.sizes) == 0 {
		return false
	}
	for size in cap.sizes {
		if size != want {
			return false
		}
	}
	return true
}

// ---------------------------------------------------------------------------

main :: proc() {
	// Numeric policy through the public resolver.
	{
		c: fc.Catalog
		defer fc.destroy(&c)
		check(fc.replace(&c, []string{"Menlo"}, context.allocator) == .None, "numeric policy: replace")
		sel, err := fc.resolve(&c, named_spec("Menlo", 16, 50), {}, context.allocator)
		check(err == .None && sel.weight == 100, "numeric policy: weight clamps low")
		sel, err = fc.resolve(&c, named_spec("Menlo", 16, 950), {}, context.allocator)
		check(err == .None && sel.weight == 900, "numeric policy: weight clamps high")
		sel, err = fc.resolve(&c, named_spec("Menlo", 16, 450.5), {}, context.allocator)
		check(err == .None && sel.weight == 450.5, "numeric policy: fractional weight kept")
		_, err = fc.resolve(&c, named_spec("Menlo", 4097), {}, context.allocator)
		check(err == .Invalid_Data, "numeric policy: size above 4096 rejected")
		_, err = fc.resolve(&c, named_spec("Menlo", 0), {}, context.allocator)
		check(err == .Invalid_Data, "numeric policy: zero size rejected")
	}

	// Native catalog + independent CoreText references.
	dcat: fc.Catalog
	defer fc.destroy(&dcat)
	check(fc.refresh(&dcat, context.allocator) == .None, "native enumeration: refresh")
	check(fc.snapshot(&dcat).count > 0, "native enumeration: nonempty")
	_, menlo_found, merr := fc.lookup(&dcat, "Menlo")
	check(merr == .None && menlo_found, "native enumeration: Menlo installed")

	expected_mono := ""
	for candidate in ([?]string{"SF Mono", "Menlo", "JetBrains Mono", "Monaco", "Cascadia Mono", "Consolas", "Courier New"}) {
		font := create_family_font(candidate, 13)
		check(font != nil, "native enumeration: candidate font")
		fam := family_of(font, "native enumeration: candidate family")
		matched := strings.equal_fold(fam, candidate)
		ps := postscript_of(font, "native enumeration: candidate postscript")
		check(f32(ct_font_size(font)) == 13, "native enumeration: candidate size")
		CF.Release(font)
		if len(ps) > 0 {
			_ = delete(ps, context.allocator)
		}
		if matched {
			expected_mono = fam
			break
		}
		_ = delete(fam, context.allocator)
	}
	check(len(expected_mono) > 0, "native enumeration: a mono candidate is installed")
	defer if len(expected_mono) > 0 {
		_ = delete(expected_mono, context.allocator)
	}

	sys_font := rawptr(CT.FontCreateUIFontForLanguage(.System, CG.Float(13), nil))
	check(sys_font != nil, "alias precedence: independent system font")
	sys_ps := postscript_of(sys_font, "alias precedence: independent system postscript")
	CF.Release(sys_font)
	check(len(sys_ps) > 0, "alias precedence: independent system postscript nonempty")
	defer _ = delete(sys_ps, context.allocator)

	// Precise labeled catalog decisions (controls mutations target these).
	_, alias_sel := resolve_read(&dcat, named_spec("system-ui, Menlo", 13), "alias precedence: resolve")
	check(alias_sel.kind == .System, "alias precedence: system-ui stops before Menlo")
	missing_name, _ := resolve_read(&dcat, named_spec("DefinitelyMissingFontXYZ, Menlo", 13), "missing-family fallback: resolve")
	check(missing_name == "Menlo", "missing-family fallback: Missing, Menlo resolves Menlo")
	mono_spec := t.Text_Style_Spec{size = 13, weight = 400, line_height = 20}
	mono_spec.family = t.Font_Slot{kind = .Mono}
	mono_name, mono_sel := resolve_read(&dcat, mono_spec, "monospace: resolve")
	check(mono_sel.kind == .Installed && mono_name == expected_mono, "monospace: resolves first installed candidate")

	// Ownership, failure rollback and staleness on a supplied catalog.
	{
		oc: fc.Catalog
		defer fc.destroy(&oc)
		state := Fail_State{backing = context.allocator}
		fa := A{fail_proc, &state}
		check(fc.replace(&oc, []string{"Menlo"}, fa) == .None, "ownership: initial replace")
		ticket, found, _ := fc.lookup(&oc, "Menlo")
		check(found, "ownership: lookup")
		gen := fc.snapshot(&oc).generation
		state.count = 0
		state.fail_at = 1
		ferr := fc.replace(&oc, []string{"Georgia"}, fa)
		state.fail_at = 0
		check(ferr == .Out_Of_Memory, "ownership: failed replace reports Out_Of_Memory")
		check(fc.snapshot(&oc).generation == gen, "ownership: failed replace keeps generation")
		kept, rerr := fc.read(&oc, ticket)
		check(rerr == .None && kept == "Menlo", "ownership: failed replace keeps reads")
		check(fc.replace(&oc, []string{"Menlo"}, fa) == .None, "ownership: identical replace")
		_, rerr = fc.read(&oc, ticket)
		check(rerr == .Stale, "ownership: identical replace expires ticket")
		_, rerr = fc.read(&oc, {})
		check(rerr == .Stale, "ownership: zero ticket is stale")
		fc.destroy(&oc)
		_, rerr = fc.read(&oc, ticket)
		check(rerr == .Stale, "ownership: destroy expires ticket")
		_, _, derr := fc.lookup(&oc, "Menlo")
		check(derr == .Invalid_Data, "ownership: dead lookup is Invalid_Data")
	}

	// Differential vectors (design.md table) with a machine-readable line.
	{
		positions: [14]int
		rows := [?]struct {
			supplied: []string,
			raw:      string,
		}{
			{[]string{"Menlo"}, "system-ui, Menlo"},
			{[]string{"Menlo"}, "\"Missing\", 'menlo'"},
			{[]string{"Menlo"}, "monospace"},
			{[]string{"Menlo", "SF Mono"}, "ui-monospace"},
			{[]string{"Arial", "Inter"}, "sans-serif"},
			{[]string{"Times New Roman", "Georgia"}, "ui-serif"},
			{[]string{"日本語"}, "monospace, '日本語'"},
			{[]string{"Menlo", "MENLO"}, "mEnLo"},
			{[]string{"Menlo"}, "SF Pro Text, Menlo"},
			{[]string{"Menlo", "SF Pro Text"}, "sf pro text, Menlo"},
			{[]string{"Menlo"}, "Missing"},
			{[]string{"Menlo"}, "Menlo, system-ui"},
			{nil, ""},
			{[]string{"Menlo"}, "Missing, system-ui, Menlo"},
		}
		for row, i in rows {
			vc: fc.Catalog
			defer fc.destroy(&vc)
			check(fc.replace(&vc, row.supplied, context.allocator) == .None, "differential vectors: replace")
			canon, sel := resolve_read(&vc, named_spec(row.raw), "differential vectors: resolve")
			pos := sel.index
			if sel.kind == .Installed {
				check(pos >= 1 && pos <= len(row.supplied), "differential vectors: position in supplied")
				check(canon == row.supplied[pos - 1], "differential vectors: canonical spelling")
			} else {
				check(sel.kind == .System && pos == 0 && canon == "", "differential vectors: system selection")
			}
			positions[i] = pos
			if i == 7 {
				check(fc.snapshot(&vc).count == 1, "differential vectors: duplicate unique count")
			}
		}
		fmt.printfln("FONT_VECTOR=%v", positions[:])
		expected := [14]int{0, 1, 1, 2, 2, 2, 1, 1, 0, 2, 0, 1, 0, 0}
		for i in 0 ..< 14 {
			check(positions[i] == expected[i], "differential vectors: exact positions")
		}
	}

	// Real shaping through rich_layout at configured sizes.
	{
		w: rl.Workspace
		check(rl.workspace_init(&w, context.allocator) == .None, "shaped Menlo: workspace init")
		defer rl.workspace_destroy(&w)
		p: rl.Plan
		defer rl.plan_destroy(&p)
		text := "The quick brown fox jumps 123"
		data := rl.Content{text = text}

		// Independent Menlo reference at 13pt.
		ref_font := create_family_font("Menlo", 13)
		check(ref_font != nil, "shaped Menlo: independent font")
		ref_ps := postscript_of(ref_font, "shaped Menlo: independent postscript")
		check(strings.has_prefix(ref_ps, "Menlo"), "shaped Menlo: independent reference is Menlo")
		check(f32(ct_font_size(ref_font)) == 13, "shaped Menlo: independent size 13")
		CF.Release(ref_font)
		_ = delete(ref_ps, context.allocator)

		menlo13 := capture_build(&p, &w, data, rich_options(named_spec("Menlo", 13)), "shaped Menlo: build at 13")
		defer capture_destroy(&menlo13)
		check(all_faces_prefix(&menlo13, "Menlo"), "shaped Menlo: faces at 13 are Menlo")
		check(all_sizes(&menlo13, 13), "shaped Menlo: face sizes are 13")

		missing13 := capture_build(&p, &w, data, rich_options(named_spec("DefinitelyMissingFontXYZ, Menlo", 13)), "missing-family fallback: shaped build")
		defer capture_destroy(&missing13)
		check(captures_equal(&menlo13, &missing13), "missing-family fallback: shaped Missing, Menlo matches Menlo")

		sys_spec := t.Text_Style_Spec{size = 13, weight = 400, line_height = 20}
		system13 := capture_build(&p, &w, data, rich_options(sys_spec), "alias precedence: shaped system build")
		defer capture_destroy(&system13)
		check(faces_contain(&system13, sys_ps), "alias precedence: shaped system matches independent system reference")
		check(!all_faces_prefix(&system13, "Menlo"), "alias precedence: shaped system is not Menlo")
		sui13 := capture_build(&p, &w, data, rich_options(named_spec("system-ui, Menlo", 13)), "alias precedence: shaped system-ui build")
		defer capture_destroy(&sui13)
		check(captures_equal(&system13, &sui13), "alias precedence: shaped system-ui, Menlo matches system")

		// Distinguishable controls at 13pt.
		distinguish_text := "iiiiWWWWmmmm1111"
		ddata := rl.Content{text = distinguish_text}
		dmenlo := capture_build(&p, &w, ddata, rich_options(named_spec("Menlo", 13)), "controls distinguishable: Menlo build")
		defer capture_destroy(&dmenlo)
		dsystem := capture_build(&p, &w, ddata, rich_options(sys_spec), "controls distinguishable: system build")
		defer capture_destroy(&dsystem)
		check(captures_differ(&dmenlo, &dsystem), "controls distinguishable: system and Menlo advances differ")

		// Monospace at 13 and 23.5 against the independent candidate.
		for size in ([?]f32{13, 23.5}) {
			mspec := t.Text_Style_Spec{size = size, weight = 400, line_height = 20}
			mspec.family = t.Font_Slot{kind = .Mono}
			mono_cap := capture_build(&p, &w, data, rich_options(mspec), "monospace: shaped build")
			defer capture_destroy(&mono_cap)
			named_cap := capture_build(&p, &w, data, rich_options(named_spec(expected_mono, size)), "monospace: named candidate build")
			defer capture_destroy(&named_cap)
			check(captures_equal(&mono_cap, &named_cap), "monospace: shaped matches first mono candidate")
			check(all_sizes(&mono_cap, size), "monospace: face sizes match configured size")
		}

		// Italic, tracking, bold span and explicit span size reach faces.
		italic_spec := named_spec("Menlo", 13)
		italic_spec.italic = true
		italic_cap := capture_build(&p, &w, data, rich_options(italic_spec), "traits: italic build")
		defer capture_destroy(&italic_cap)
		check(faces_contain(&italic_cap, "Italic"), "traits: italic face reaches shaped lines")
		tracked_spec := named_spec("Menlo", 13)
		tracked_spec.tracking = 1.5
		tracked_cap := capture_build(&p, &w, data, rich_options(tracked_spec), "traits: tracking build")
		defer capture_destroy(&tracked_cap)
		check(captures_differ(&menlo13, &tracked_cap), "traits: tracking changes advances")

		spans := []rr.Rich_Span{{from = 0, to = 4, bold = {true, true}, font_size = {true, 23.5}}}
		styled_data := rl.Content{text = text, spans = spans}
		styled_cap := capture_build(&p, &w, styled_data, rich_options(named_spec("Menlo", 13)), "traits: bold span build")
		defer capture_destroy(&styled_cap)
		check(faces_contain(&styled_cap, "Bold"), "traits: bold span face reaches shaped lines")
		saw_13, saw_235 := false, false
		for size in styled_cap.sizes {
			saw_13 = saw_13 || size == 13
			saw_235 = saw_235 || size == 23.5
		}
		check(saw_13 && saw_235, "traits: explicit span size reaches faces")

		// Mixed Japanese: per-glyph fallback is legal; the Latin base stays Menlo.
		jp_data := rl.Content{text = "ABC日本語XYZ"}
		jp_cap := capture_build(&p, &w, jp_data, rich_options(named_spec("Menlo", 13)), "japanese: mixed build")
		defer capture_destroy(&jp_cap)
		check(jp_cap.glyphs >= 9, "japanese: glyph coverage")
		latin, japanese := 0, 0
		for start, i in jp_cap.byte_starts {
			check(jp_cap.ids[i] != 0, "japanese: mapped glyph")
			if start < 3 || start >= 12 {
				check(strings.has_prefix(jp_cap.names[jp_cap.face_indices[i]], "Menlo"), "japanese: Latin glyph uses Menlo")
				latin += 1
			} else {
				check(len(jp_cap.names[jp_cap.face_indices[i]]) > 0, "japanese: fallback face recorded")
				japanese += 1
			}
		}
		check(latin > 0 && japanese > 0, "japanese: both scripts covered")

		// Cached editor path, successful refresh, and failed refresh ownership.
		editor: rc.Rich_Commands
		check(rc.init(&editor, "Cache refresh text 123") == rc.Error.None, "cache: editor init")
		defer rc.destroy(&editor)
		cache_options := rich_options(named_spec("Menlo", 13), 7)
		err := rl.build_commands(&p, &w, &editor, cache_options)
		check(err == .None, "cache: build_commands")
		cold := rl.workspace_cache_stats(&w)
		check(cold.visible > 0, "cache: cold fill")
		err = rl.build_commands(&p, &w, &editor, cache_options)
		check(err == .None, "cache: warm build")
		warm := rl.workspace_cache_stats(&w)
		check(warm.shape_hits > cold.shape_hits && warm.layout_hits > cold.layout_hits, "cache: warm hits")
		first_names := make([dynamic]string, 0, 4, context.allocator)
		defer {
			for n in first_names {
				if len(n) > 0 {
					_ = delete(n, context.allocator)
				}
			}
			delete(first_names)
		}
		for face in rl.view(&p).faces {
			cloned, cerr := strings.clone(face.postscript_name, context.allocator)
			check(cerr == nil, "cache: clone face")
			_, aerr := append(&first_names, cloned)
			check(aerr == nil, "cache: record face")
		}
		menlo_before := len(first_names) > 0
		for n in first_names {
			menlo_before = menlo_before && strings.has_prefix(n, "Menlo")
		}
		check(menlo_before, "cache: Menlo faces before refresh")
		check(rl.workspace_refresh_fonts(&w) == .None, "cache: refresh succeeds")
		check(rl.workspace_cache_stats(&w).visible == 0, "cache: refresh clears entries")
		err = rl.build_commands(&p, &w, &editor, cache_options)
		check(err == .None, "cache: build after refresh")
		check(rl.workspace_cache_stats(&w).shape_misses > warm.shape_misses, "cache: same-key refresh misses")
		after_names_ok := len(rl.view(&p).faces) == len(first_names)
		if after_names_ok {
			for face, i in rl.view(&p).faces {
				after_names_ok = after_names_ok && face.postscript_name == first_names[i]
			}
		}
		check(after_names_ok, "cache: faces stable across refresh")

		stats_before := rl.workspace_cache_stats(&w)
		saved_allocator := w.allocator
		fstate := Fail_State{backing = context.allocator, fail_at = 1}
		w.allocator = A{fail_proc, &fstate}
		refresh_err := rl.workspace_refresh_fonts(&w)
		w.allocator = saved_allocator
		check(refresh_err == .Out_Of_Memory && stats_before.visible > 0, "refresh failure: failing refresh is rejected")
		check(rl.workspace_cache_stats(&w) == stats_before, "refresh failure: cache preserved")
		err = rl.build_commands(&p, &w, &editor, cache_options)
		check(err == .None, "refresh failure: old catalog still builds")
		check(rl.workspace_cache_stats(&w).shape_hits > stats_before.shape_hits, "refresh failure: warm hit preserved")
		old_ok := len(rl.view(&p).faces) == len(first_names)
		if old_ok {
			for face, i in rl.view(&p).faces {
				old_ok = old_ok && face.postscript_name == first_names[i]
			}
		}
		check(old_ok, "refresh failure: old catalog still shapes Menlo")
	}

	fmt.printfln("FONT_RESOLUTION_CONSUMER_OK")
}
