#+build darwin
#+test
package font_catalog_tests

// Headless CoreText observations of the catalog-aware build entry. No window,
// painter or GPU exists. The tests observe resolved face PostScript names, glyph
// ids, sizes, advances and the style colors carried by glyph-bearing pieces.
// They do not observe final pixels or arbitrary numeric native weight axes.

import "base:runtime"
import "core:math"
import "core:strings"
import "core:testing"
import CF "core:sys/darwin/CoreFoundation"
import CG "core:sys/darwin/CoreGraphics"
import CT "core:sys/darwin/CoreText"
import NS "core:sys/darwin/Foundation"
import fc "../../odin/font_catalog"
import l "../../odin/rich_layout"
import r "../../odin/rich"
import t "../../odin/typography"

foreign import coretext_reference "system:CoreText.framework"

// Same symbol and types as the rich_layout declaration.
@(default_calling_convention = "c")
foreign coretext_reference {
	@(link_name = "CTFontCopyPostScriptName")
	reference_ps :: proc(font: rawptr) -> rawptr ---
}

UTF8 :: CF.StringEncoding(0x08000100)

cf_text :: proc(ref: rawptr) -> string {
	count := CF.StringGetLength(CF.StringRef(ref))
	needed: CF.Index
	CF.StringGetBytes(CF.StringRef(ref), {0, count}, UTF8, 0, false, nil, 0, &needed)
	buffer := make([]u8, int(needed), context.temp_allocator)
	used: CF.Index
	if needed > 0 {
		CF.StringGetBytes(CF.StringRef(ref), {0, count}, UTF8, 0, false, raw_data(buffer), needed, &used)
	}
	return string(buffer)
}

// reference_postscript creates a CoreText face independently of the production
// path. An empty family is the system UI font.
reference_postscript :: proc(family: string, size: f64) -> (name: string, ok: bool) {
	font: rawptr
	if len(family) == 0 {
		font = rawptr(CT.FontCreateUIFontForLanguage(.System, CG.Float(size), nil))
	} else {
		text := CF.StringCreateWithBytes(nil, raw_data(family), CF.Index(len(family)), UTF8, false)
		if rawptr(text) == nil {
			return "", false
		}
		defer CF.Release(rawptr(text))
		keys := [1]rawptr{rawptr(CT.kFontFamilyNameAttribute)}
		values := [1]rawptr{rawptr(text)}
		dict := CF.DictionaryCreate(nil, &keys[0], &values[0], 1, &CF.kTypeDictionaryKeyCallBacks, &CF.kTypeDictionaryValueCallBacks)
		if rawptr(dict) == nil {
			return "", false
		}
		defer CF.Release(rawptr(dict))
		descriptor := CT.FontDescriptorCreateWithAttributes(dict)
		if rawptr(descriptor) == nil {
			return "", false
		}
		defer CF.Release(rawptr(descriptor))
		font = rawptr(CT.FontCreateWithFontDescriptor(descriptor, CG.Float(size), nil))
	}
	if font == nil {
		return "", false
	}
	defer CF.Release(font)
	ps := reference_ps(font)
	if ps == nil {
		return "", false
	}
	defer CF.Release(ps)
	return cf_text(ps), true
}

Shape :: struct {
	face:     string,
	size:     f32,
	last_size: f32, // face size of the last glyph
	glyph:    u16,
	advance:  f32,
	origin_x: f32,
	weight:   f32,
	italic:   bool,
	first:    [4]f32, // style color of the piece holding the first glyph
	last:     [4]f32, // style color of the piece holding the last glyph
	glyphs:   int,
	ok:       bool,
}

Fixture :: struct {
	text:       string,
	family:     string,
	weight:     f32,
	italic:     bool,
	foreground: [4]f32,
	spans:      []r.Rich_Span,
	overrides:  l.Slot_Overrides,
	sans_slot:  bool,
}

fixture_options :: proc(f: Fixture) -> l.Options {
	slot: t.Font_Slot
	if f.sans_slot {
		slot = t.Font_Slot {
			kind = .Sans,
		}
	} else if len(f.family) > 0 {
		// Built directly so an invalid name reaches validation in the planner.
		slot = t.Font_Slot {
			kind = .Named,
			name = f.family,
		}
	}
	return l.Options {
		inputs = l.Inputs{viewport = {0, 0, 2000, 100}, wrap = false},
		font = t.Text_Style_Spec{size = 16, weight = f.weight, line_height = 20, italic = f.italic, family = slot},
		foreground = f.foreground,
	}
}

observe :: proc(p: ^l.Plan) -> (shape: Shape) {
	view := l.view(p)
	count := 0
	for row in view.rows {
		for piece in row.pieces {
			for glyph in piece.glyphs {
				if count == 0 {
					face := view.faces[glyph.face]
					shape.face = strings.clone(face.postscript_name, context.temp_allocator)
					shape.size = face.size
					shape.glyph = glyph.id
					shape.advance = glyph.advance.x
					shape.origin_x = glyph.origin.x
					shape.weight = piece.style.weight
					shape.italic = piece.style.italic
					shape.first = piece.style.color
				}
				shape.last = piece.style.color
				shape.last_size = view.faces[glyph.face].size
				count += 1
			}
		}
	}
	shape.glyphs = count
	shape.ok = count > 0
	return
}

shape_of :: proc(tt: ^testing.T, w: ^l.Workspace, catalog: ^fc.Catalog, f: Fixture) -> Shape {
	p: l.Plan
	defer l.plan_destroy(&p)
	data := l.Content {
		text  = f.text,
		spans = f.spans,
	}
	if !testing.expect_value(tt, l.build_catalog(&p, w, data, fixture_options(f), catalog, f.overrides), l.Error.None) {
		return {}
	}
	return observe(&p)
}

SAMPLE :: "Hamburg"

// Explicit span sizes reach the glyph faces through the catalog entry with the
// pinned font_rules.rs clamp. The unspanned tail keeps the base size 16. The
// system face is used so no installed family is required.
@(test)
explicit_span_sizes_clamp_in_the_catalog_build :: proc(tt: ^testing.T) {
	NS.scoped_autoreleasepool()
	w: l.Workspace
	if !testing.expect_value(tt, l.workspace_init(&w, context.allocator), l.Error.None) {
		return
	}
	defer l.workspace_destroy(&w)
	catalog, cst := fc.from_names([]string{"Menlo"})
	testing.expect_value(tt, cst, fc.Status.Ok)
	defer fc.destroy(&catalog)
	black := [4]f32{0, 0, 0, 1}
	cases := [?][2]f32{{0, 1}, {800, 400}, {14.5, 14.5}, {1, 1}, {400, 400}, {24, 24}}
	for item in cases {
		spans := []r.Rich_Span{{from = 0, to = 1, font_size = {true, item[0]}}}
		s := shape_of(tt, &w, &catalog, {text = SAMPLE, weight = 400, foreground = black, spans = spans})
		testing.expect(tt, s.ok)
		testing.expect_value(tt, s.size, item[1])
		testing.expect_value(tt, s.last_size, f32(16))
	}
	absent := shape_of(tt, &w, &catalog, {text = SAMPLE, weight = 400, foreground = black})
	testing.expect_value(tt, absent.size, f32(16))
	testing.expect_value(tt, absent.last_size, f32(16))
}

@(test)
native_catalog_enumerates_once_and_retries_after_failure :: proc(tt: ^testing.T) {
	NS.scoped_autoreleasepool()
	failing :: proc(a: runtime.Allocator) -> (names: []string, err: l.Error) {
		return nil, .Native
	}
	fixed :: proc(a: runtime.Allocator) -> (names: []string, err: l.Error) {
		out, _ := make([]string, 3, a)
		out[0] = strings.clone("Zeta", a)
		out[1] = strings.clone("alpha", a)
		out[2] = strings.clone("Alpha", a)
		return out, .None
	}
	owner: l.Native_Catalog
	defer l.native_catalog_destroy(&owner)
	_, err := l.native_catalog_get(&owner, context.allocator, failing)
	testing.expect_value(tt, err, l.Error.Native)
	testing.expect_value(tt, owner.ready, false)
	catalog, err2 := l.native_catalog_get(&owner, context.allocator, fixed)
	testing.expect_value(tt, err2, l.Error.None)
	testing.expect_value(tt, owner.attempts, 2)
	testing.expect_value(tt, owner.successes, 1)
	// Repeated access never enumerates again, even with a failing source.
	again, err3 := l.native_catalog_get(&owner, context.allocator, failing)
	testing.expect_value(tt, err3, l.Error.None)
	testing.expect(tt, again == catalog)
	testing.expect_value(tt, owner.attempts, 2)
	name, found, _ := fc.lookup(catalog, "ALPHA")
	testing.expect_value(tt, found, true)
	testing.expect_value(tt, name, "alpha")
	l.native_catalog_destroy(&owner)
	l.native_catalog_destroy(&owner)
	testing.expect_value(tt, owner.ready, false)
}

@(test)
real_enumeration_is_nonempty :: proc(tt: ^testing.T) {
	NS.scoped_autoreleasepool()
	names, err := l.enumerate_families(context.allocator)
	if !testing.expect_value(tt, err, l.Error.None) {
		return
	}
	testing.expect(tt, len(names) >= 2)
	for name in names {
		testing.expect(tt, len(name) > 0)
	}
	owner: l.Native_Catalog
	defer l.native_catalog_destroy(&owner)
	for name in names {
		delete(name)
	}
	delete(names)
	catalog, err2 := l.native_catalog_get(&owner, context.allocator)
	testing.expect_value(tt, err2, l.Error.None)
	testing.expect(tt, fc.count(catalog) >= 2)
}

@(test)
catalog_decisions_reach_native_faces_and_run_colors :: proc(tt: ^testing.T) {
	NS.scoped_autoreleasepool()
	owner: l.Native_Catalog
	defer l.native_catalog_destroy(&owner)
	catalog, err := l.native_catalog_get(&owner, context.allocator)
	if !testing.expect_value(tt, err, l.Error.None) {
		return
	}
	w: l.Workspace
	if !testing.expect_value(tt, l.workspace_init(&w, context.allocator), l.Error.None) {
		return
	}
	defer l.workspace_destroy(&w)

	// Two distinct usable installed families from a literal candidate list.
	candidates := []string{"Menlo", "Helvetica Neue", "Georgia", "Times New Roman", "Courier New", "Arial", "Monaco", "Palatino"}
	found_names: [2]string
	found := 0
	expected: [2]string
	for candidate in candidates {
		canonical, hit, _ := fc.lookup(catalog, candidate)
		if !hit {
			continue
		}
		ps, ok := reference_postscript(canonical, 16)
		if !ok {
			continue
		}
		if found == 1 && ps == expected[0] {
			continue
		}
		found_names[found] = canonical
		expected[found] = ps
		found += 1
		if found == 2 {
			break
		}
	}
	if !testing.expect_value(tt, found, 2) {
		return
	}
	testing.expect(tt, expected[0] != expected[1])
	system_ps, system_ok := reference_postscript("", 16)
	testing.expect(tt, system_ok)

	black := [4]f32{0, 0, 0, 1}
	observed: [2]Shape
	for index in 0 ..< 2 {
		// A mixed-case, quoted list reaches the catalog decision.
		lower := strings.to_lower(found_names[index], context.temp_allocator)
		list := strings.concatenate({"\"Missing Family\", '", lower, "'"}, context.temp_allocator)
		s := shape_of(tt, &w, catalog, {text = SAMPLE, family = list, weight = 400, foreground = black})
		observed[index] = s
		testing.expect(tt, s.ok)
		testing.expect_value(tt, s.face, expected[index])
		testing.expect_value(tt, s.size, f32(16))
		testing.expect(tt, s.glyph != 0)
		testing.expect(tt, s.advance > 0)
		testing.expect_value(tt, s.glyphs, len(SAMPLE))
		testing.expect_value(tt, s.weight, f32(400))
		testing.expect_value(tt, s.first, black)
	}
	testing.expect(tt, observed[0].face != observed[1].face)

	// Reversed preference order changes the face.
	both := strings.concatenate({found_names[1], ", ", found_names[0]}, context.temp_allocator)
	reversed := shape_of(tt, &w, catalog, {text = SAMPLE, family = both, weight = 400, foreground = black})
	testing.expect_value(tt, reversed.face, expected[1])
	testing.expect(tt, reversed.face != observed[0].face)

	// system-ui stops at the system face even when a later family is installed.
	stop := strings.concatenate({"system-ui, ", found_names[0]}, context.temp_allocator)
	system_shape := shape_of(tt, &w, catalog, {text = SAMPLE, family = stop, weight = 400, foreground = black})
	testing.expect_value(tt, system_shape.face, system_ps)

	// A present empty override requests the system face for a slot.
	slot_system := shape_of(tt, &w, catalog, {text = SAMPLE, weight = 400, foreground = black, sans_slot = true, overrides = {sans = ""}})
	testing.expect_value(tt, slot_system.face, system_ps)
	slot_default := shape_of(tt, &w, catalog, {text = SAMPLE, weight = 400, foreground = black, sans_slot = true})
	testing.expect(tt, slot_default.ok)

	// Bold and italic controls on a family that supports both.
	control := ""
	for candidate in ([]string{"Menlo", "Helvetica Neue", "Arial", "Georgia"}) {
		if canonical, hit, _ := fc.lookup(catalog, candidate); hit {
			control = canonical
			break
		}
	}
	if !testing.expect(tt, len(control) > 0) {
		return
	}
	regular := shape_of(tt, &w, catalog, {text = SAMPLE, family = control, weight = 400, foreground = black})
	edge := shape_of(tt, &w, catalog, {text = SAMPLE, family = control, weight = 599.5, foreground = black})
	bold := shape_of(tt, &w, catalog, {text = SAMPLE, family = control, weight = 600, foreground = black})
	heavy := shape_of(tt, &w, catalog, {text = SAMPLE, family = control, weight = 901, foreground = black})
	light := shape_of(tt, &w, catalog, {text = SAMPLE, family = control, weight = 0, foreground = black})
	italic := shape_of(tt, &w, catalog, {text = SAMPLE, family = control, weight = 400, italic = true, foreground = black})
	testing.expect_value(tt, edge.face, regular.face)
	testing.expect(tt, bold.face != regular.face)
	testing.expect_value(tt, heavy.face, bold.face)
	testing.expect_value(tt, light.face, regular.face)
	testing.expect(tt, italic.face != regular.face)
	// Known gap against GPUI FontWeight(f32). Only the bold switch at 600 reaches
	// the native request, so intermediate numeric weights share one of two faces.
	// This pins the loss. It must change if numeric weight axes are requested.
	for mid in ([]f32{100, 300, 500, 599}) {
		s := shape_of(tt, &w, catalog, {text = SAMPLE, family = control, weight = mid, foreground = black})
		testing.expect_value(tt, s.face, regular.face)
		testing.expect_value(tt, s.weight, mid)
	}
	for mid in ([]f32{700, 800}) {
		s := shape_of(tt, &w, catalog, {text = SAMPLE, family = control, weight = mid, foreground = black})
		testing.expect_value(tt, s.face, bold.face)
		testing.expect_value(tt, s.weight, mid)
	}
	// The clamped numeric weights are what the planner carries.
	testing.expect_value(tt, edge.weight, f32(599.5))
	testing.expect_value(tt, heavy.weight, f32(900))
	testing.expect_value(tt, light.weight, f32(100))
	testing.expect_value(tt, italic.italic, true)
	testing.expect_value(tt, regular.italic, false)

	// Colors: translucent span override and transparent foreground keep their
	// straight channels, and geometry matches a changed-color build.
	red := [4]f32{1, 0, 0, 0.5}
	spans := []r.Rich_Span{{from = 0, to = 1, color = {true, red}}}
	painted := shape_of(tt, &w, catalog, {text = SAMPLE, family = control, weight = 400, foreground = black, spans = spans})
	testing.expect_value(tt, painted.first, red)
	testing.expect_value(tt, painted.last, black)
	hidden := [4]f32{0.2, 0.4, 0.6, 0}
	transparent := shape_of(tt, &w, catalog, {text = SAMPLE, family = control, weight = 400, foreground = hidden})
	testing.expect_value(tt, transparent.first, hidden)
	testing.expect_value(tt, transparent.last, hidden)
	testing.expect_value(tt, transparent.glyph, regular.glyph)
	testing.expect_value(tt, transparent.advance, regular.advance)
	testing.expect_value(tt, transparent.origin_x, regular.origin_x)
	testing.expect_value(tt, transparent.face, regular.face)
	testing.expect_value(tt, painted.advance, regular.advance)
	testing.expect_value(tt, painted.glyph, regular.glyph)

	// Recorded for the review log. Provider names need not equal GPUI's.
	testing.expectf(tt, true, "faces %v, %v, system %v, control %v", expected[0], expected[1], system_ps, control)
}

@(test)
invalid_inputs_fail_before_native_use_and_keep_the_plan :: proc(tt: ^testing.T) {
	NS.scoped_autoreleasepool()
	catalog, _ := fc.from_names([]string{"Menlo"})
	defer fc.destroy(&catalog)
	w: l.Workspace
	if !testing.expect_value(tt, l.workspace_init(&w, context.allocator), l.Error.None) {
		return
	}
	defer l.workspace_destroy(&w)
	p: l.Plan
	defer l.plan_destroy(&p)
	good := Fixture{text = SAMPLE, family = "Menlo", weight = 400, foreground = {0, 0, 0, 1}}
	data := l.Content{text = SAMPLE}
	if !testing.expect_value(tt, l.build_catalog(&p, &w, data, fixture_options(good), &catalog), l.Error.None) {
		return
	}
	// The view of the committed plan is an observer that must survive failures.
	before := l.view(&p)
	face_before := strings.clone(before.faces[0].postscript_name, context.temp_allocator)
	nan := math.nan_f32()
	for bad in ([]Fixture {
			{text = SAMPLE, family = "Menlo", weight = nan, foreground = {0, 0, 0, 1}},
			{text = SAMPLE, family = "Menlo", weight = 400, foreground = {nan, 0, 0, 1}},
			{text = SAMPLE, family = "Menlo", weight = 400, foreground = {0, 0, 2, 1}},
			{text = SAMPLE, family = "\xff", weight = 400, foreground = {0, 0, 0, 1}},
		}) {
		err := l.build_catalog(&p, &w, data, fixture_options(bad), &catalog)
		testing.expect(tt, err != .None)
		after := l.view(&p)
		testing.expect_value(tt, len(after.faces), len(before.faces))
		testing.expect_value(tt, after.faces[0].postscript_name, face_before)
	}
	// A nil workspace or plan is rejected.
	testing.expect_value(tt, l.build_catalog(nil, &w, data, fixture_options(good), &catalog), l.Error.Invalid_Data)
	testing.expect_value(tt, l.build_catalog(&p, nil, data, fixture_options(good), &catalog), l.Error.Invalid_Data)
}

Fail_State :: struct {
	backing: runtime.Allocator,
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
) -> (
	[]byte,
	runtime.Allocator_Error,
) {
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

@(test)
every_allocation_failure_rolls_back :: proc(tt: ^testing.T) {
	NS.scoped_autoreleasepool()
	state := Fail_State {
		backing = context.allocator,
	}
	alloc := runtime.Allocator{fail_proc, &state}
	catalog, _ := fc.from_names([]string{"Menlo", "Georgia"}, alloc)
	defer fc.destroy(&catalog)
	w: l.Workspace
	if !testing.expect_value(tt, l.workspace_init(&w, alloc), l.Error.None) {
		return
	}
	defer l.workspace_destroy(&w)
	p: l.Plan
	defer l.plan_destroy(&p)
	data := l.Content{text = SAMPLE}
	fx := Fixture{text = SAMPLE, family = "Georgia, Menlo", weight = 400, foreground = {0, 0, 0, 1}}
	// Seed a committed plan so rollback has something to preserve.
	if !testing.expect_value(tt, l.build_catalog(&p, &w, data, fixture_options(fx), &catalog), l.Error.None) {
		return
	}
	committed := strings.clone(l.view(&p).faces[0].postscript_name, context.temp_allocator)
	failures := 0
	for ordinal in 1 ..= 400 {
		state.count = 0
		state.fail_at = ordinal
		err := l.build_catalog(&p, &w, data, fixture_options(fx), &catalog)
		state.fail_at = 0
		if err == .None {
			// Past the last allocation of one build the same plan is rebuilt.
			break
		}
		failures += 1
		testing.expect(tt, err != .None)
		testing.expect_value(tt, l.view(&p).faces[0].postscript_name, committed)
	}
	testing.expect(tt, failures > 0)
	// The catalog constructor and replacement fail atomically too.
	for ordinal in 1 ..= 64 {
		state.count = 0
		state.fail_at = ordinal
		status := fc.replace(&catalog, []string{"Monaco", "Consolas", "monaco"}, alloc)
		state.fail_at = 0
		if status == .Ok {
			break
		}
		testing.expect_value(tt, status, fc.Status.Allocation_Failed)
		_, hit, _ := fc.lookup(&catalog, "georgia")
		testing.expect_value(tt, hit, true)
	}
}

// Failing the Nth allocation inside enumerate_families covers every error path
// after the first copied name. The test allocator reports leaks and bad frees,
// so a double free of the result slice or an unreleased copy fails the run.
@(test)
enumerate_families_frees_partial_copies_on_allocation_failure :: proc(tt: ^testing.T) {
	NS.scoped_autoreleasepool()
	state := Fail_State {
		backing = context.allocator,
	}
	alloc := runtime.Allocator{fail_proc, &state}
	failures := 0
	completed := false
	for ordinal in 1 ..= 100000 {
		state.count = 0
		state.fail_at = ordinal
		names, err := l.enumerate_families(alloc)
		state.fail_at = 0
		if err == .None {
			// Past the last allocation the call completes and owns its result.
			testing.expect(tt, len(names) >= 2)
			for name in names {
				delete(name, alloc)
			}
			delete(names, alloc)
			completed = true
			break
		}
		failures += 1
		testing.expect_value(tt, err, l.Error.Out_Of_Memory)
		testing.expect(tt, names == nil)
	}
	testing.expect(tt, completed)
	// The first copy plus the result slice give at least two allocation points.
	testing.expect(tt, failures >= 2)
}

@(test)
committed_plan_outlives_catalog_and_workspace :: proc(tt: ^testing.T) {
	NS.scoped_autoreleasepool()
	p: l.Plan
	defer l.plan_destroy(&p)
	face := ""
	{
		catalog, _ := fc.from_names([]string{"Menlo", "Arial"})
		defer fc.destroy(&catalog)
		w: l.Workspace
		if !testing.expect_value(tt, l.workspace_init(&w, context.allocator), l.Error.None) {
			return
		}
		defer l.workspace_destroy(&w)
		fx := Fixture{text = SAMPLE, family = "monospace", weight = 400, foreground = {0, 0, 0, 1}}
		if !testing.expect_value(tt, l.build_catalog(&p, &w, l.Content{text = SAMPLE}, fixture_options(fx), &catalog), l.Error.None) {
			return
		}
		face = strings.clone(l.view(&p).faces[0].postscript_name, context.temp_allocator)
	}
	// Catalog, workspace and the source text are gone. The plan is still readable.
	view := l.view(&p)
	testing.expect_value(tt, view.faces[0].postscript_name, face)
	testing.expect_value(tt, view.text, SAMPLE)
}
