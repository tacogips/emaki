#+build darwin
package rich_layout_integration

import "core:math"
import "core:testing"
import NS "core:sys/darwin/Foundation"
import c "../../odin/rich_commands"
import fc "../../odin/font_catalog"
import l "../../odin/rich_layout"
import r "../../odin/rich"
import t "../../odin/typography"

// Numeric weights observed through the real rich layout consumer. Faces come
// from the published plan, never from request fields.

WEIGHT_SAMPLE :: "Hamburgefonstiv"

weight_options :: proc(family: string, weight: f32, italic := false) -> l.Options {
	slot: t.Font_Slot
	if len(family) > 0 {
		slot = t.Font_Slot{kind = .Named, name = family}
	}
	return l.Options {
		inputs = {viewport = {0, 0, 2000, 100}},
		font = t.Text_Style_Spec{size = 16, weight = weight, line_height = 20, italic = italic, family = slot},
		foreground = {0, 0, 0, 1},
	}
}

first_face :: proc(p: ^l.Plan) -> (name: string, advance: f32) {
	view := l.view(p)
	for row in view.rows {
		for piece in row.pieces {
			for glyph in piece.glyphs {
				if len(name) == 0 {
					name = view.faces[glyph.face].postscript_name
				}
				advance += glyph.advance.x
			}
		}
	}
	return
}

@(test)
numeric_weights_select_static_faces :: proc(test: ^testing.T) {
	NS.scoped_autoreleasepool()
	w: l.Workspace
	testing.expect_value(test, l.workspace_init(&w, context.allocator), l.Error.None)
	defer l.workspace_destroy(&w)
	p: l.Plan
	defer l.plan_destroy(&p)
	catalog, status := fc.from_names([]string{"Helvetica Neue"})
	testing.expect_value(test, status, fc.Status.Ok)
	defer fc.destroy(&catalog)

	Case :: struct {
		weight:         f32,
		upright, slant: string,
	}
	// 450 is a midpoint (lower wins). 599.5 and 600 sit on the old switch.
	// Weight distance ranks before width, so 900 upright reaches the condensed
	// black face. The italic request stays on the bold italic face.
	cases := [?]Case {
		{300, "HelveticaNeue-Light", "HelveticaNeue-LightItalic"},
		{400, "HelveticaNeue", "HelveticaNeue-Italic"},
		{450, "HelveticaNeue", "HelveticaNeue-Italic"},
		{450.25, "HelveticaNeue-Medium", "HelveticaNeue-MediumItalic"},
		{500, "HelveticaNeue-Medium", "HelveticaNeue-MediumItalic"},
		{599.5, "HelveticaNeue-Medium", "HelveticaNeue-MediumItalic"},
		{600, "HelveticaNeue-Medium", "HelveticaNeue-MediumItalic"},
		{700, "HelveticaNeue-Bold", "HelveticaNeue-BoldItalic"},
		{900, "HelveticaNeue-CondensedBlack", "HelveticaNeue-BoldItalic"},
	}
	for item in cases {
		for italic in ([]bool{false, true}) {
			options := weight_options("\"Missing Family\", 'helvetica NEUE'", item.weight, italic)
			if !testing.expect_value(test, l.build_catalog(&p, &w, {text = WEIGHT_SAMPLE}, options, &catalog), l.Error.None) {
				return
			}
			name, _ := first_face(&p)
			testing.expectf(test, name == (item.slant if italic else item.upright), "weight %v italic %v selected %s", item.weight, italic, name)
		}
	}
	// Each configured slot and the absent catalog reach the same matching.
	for kind in 0 ..< 3 {
		options := weight_options("", 500)
		switch kind {
		case 0:
			options.font.family = t.Font_Slot{kind = .Sans}
		case 1:
			options.font.family = t.Font_Slot{kind = .Serif}
		case 2:
			options.font.family = t.Font_Slot{kind = .Mono}
		}
		// Only the requested slot names Helvetica Neue, so reading another slot fails.
		overrides := l.Slot_Overrides{sans = "Menlo", serif = "Menlo", mono = "Menlo"}
		switch kind {
		case 0:
			overrides.sans = "Helvetica Neue"
		case 1:
			overrides.serif = "Helvetica Neue"
		case 2:
			overrides.mono = "Helvetica Neue"
		}
		testing.expect_value(test, l.build_catalog(&p, &w, {text = WEIGHT_SAMPLE}, options, &catalog, overrides), l.Error.None)
		name, _ := first_face(&p)
		testing.expect_value(test, name, "HelveticaNeue-Medium")
	}
	testing.expect_value(test, l.build_catalog(&p, &w, {text = WEIGHT_SAMPLE}, weight_options("Helvetica Neue", 300)), l.Error.None)
	absent, _ := first_face(&p)
	testing.expect_value(test, absent, "HelveticaNeue-Light")

	// An overlapping bold span over a sized fragment, with glyph fallback.
	text := "ab cd 日本"
	spans := []r.Rich_Span{{from = 0, to = 2, bold = {true, true}, font_size = {true, 20}}}
	testing.expect_value(test, l.build_catalog(&p, &w, {text = text, spans = spans}, weight_options("Helvetica Neue", 500), &catalog), l.Error.None)
	bold, medium, fallback := false, false, false
	view := l.view(&p)
	for row in view.rows {
		for piece in row.pieces {
			for glyph in piece.glyphs {
				face := view.faces[glyph.face]
				bold = bold || (face.postscript_name == "HelveticaNeue-Bold" && face.size == 20)
				medium = medium || (face.postscript_name == "HelveticaNeue-Medium" && face.size == 16)
				fallback = fallback || (glyph.bytes.from >= 6 && glyph.id != 0 && face.postscript_name != "HelveticaNeue-Medium")
			}
		}
	}
	testing.expect(test, bold && medium && fallback)

	// Rejected requests keep the committed plan.
	before := raw_data(l.view(&p).rows)
	for bad in ([]f32{math.nan_f32(), math.inf_f32(1), math.inf_f32(-1)}) {
		testing.expect_value(test, l.build(&p, &w, {text = text}, weight_options("Helvetica Neue", bad)), l.Error.Invalid_Data)
	}
	testing.expect_value(test, l.build(&p, &w, {text = "\xff"}, weight_options("Helvetica Neue", 500)), l.Error.Invalid_Utf8)
	testing.expect(test, raw_data(l.view(&p).rows) == before)
}

@(test)
system_font_advances_follow_numeric_weights :: proc(test: ^testing.T) {
	NS.scoped_autoreleasepool()
	w: l.Workspace
	testing.expect_value(test, l.workspace_init(&w, context.allocator), l.Error.None)
	defer l.workspace_destroy(&w)
	p: l.Plan
	defer l.plan_destroy(&p)
	catalog, _ := fc.from_names([]string{"Menlo"})
	defer fc.destroy(&catalog)
	advances: [4]f32
	// Three of these are below the old 600 switch.
	weights := [4]f32{100, 400, 500, 900}
	for weight, index in weights {
		options := weight_options("system-ui, Menlo", weight)
		if !testing.expect_value(test, l.build_catalog(&p, &w, {text = WEIGHT_SAMPLE}, options, &catalog), l.Error.None) {
			return
		}
		_, advances[index] = first_face(&p)
	}
	for index in 1 ..< len(advances) {
		testing.expectf(test, advances[index] > advances[index - 1], "advances must grow with weight: %v", advances)
	}
}

@(test)
cached_builds_keep_weights_apart :: proc(test: ^testing.T) {
	NS.scoped_autoreleasepool()
	w, oracle: l.Workspace
	testing.expect_value(test, l.workspace_init(&w, context.allocator), l.Error.None)
	defer l.workspace_destroy(&w)
	testing.expect_value(test, l.workspace_init(&oracle, context.allocator), l.Error.None)
	defer l.workspace_destroy(&oracle)
	cached, plain: l.Plan
	defer l.plan_destroy(&cached)
	defer l.plan_destroy(&plain)
	editor: c.Rich_Commands
	testing.expect_value(test, c.init(&editor, WEIGHT_SAMPLE), c.Error.None)
	defer c.destroy(&editor)
	Case :: struct {
		weight: f32,
		italic: bool,
		face:   string,
	}
	cases := [?]Case {
		{300, false, "HelveticaNeue-Light"},
		{500, false, "HelveticaNeue-Medium"},
		{500, true, "HelveticaNeue-MediumItalic"},
		{300, false, "HelveticaNeue-Light"},
		{500, false, "HelveticaNeue-Medium"},
	}
	for item in cases {
		options := weight_options("Helvetica Neue", item.weight, item.italic)
		testing.expect_value(test, l.build_commands(&cached, &w, &editor, options), l.Error.None)
		testing.expect_value(test, l.build(&plain, &oracle, l.content(&editor), options), l.Error.None)
		warm, warm_advance := first_face(&cached)
		cold, cold_advance := first_face(&plain)
		testing.expect_value(test, warm, item.face)
		testing.expect_value(test, cold, item.face)
		testing.expect_value(test, warm_advance, cold_advance)
	}
}

// Monaco ships one static face. No weight axis or italic member may be assumed
// and no face from another family may stand in.
@(test)
single_face_family_serves_every_weight_and_slant :: proc(test: ^testing.T) {
	NS.scoped_autoreleasepool()
	w: l.Workspace
	testing.expect_value(test, l.workspace_init(&w, context.allocator), l.Error.None)
	defer l.workspace_destroy(&w)
	p: l.Plan
	defer l.plan_destroy(&p)
	catalog, status := fc.from_names([]string{"Monaco"})
	testing.expect_value(test, status, fc.Status.Ok)
	defer fc.destroy(&catalog)
	for weight in ([]f32{100, 400, 599.5, 900}) {
		for italic in ([]bool{false, true}) {
			options := weight_options("Monaco", weight, italic)
			if !testing.expect_value(test, l.build_catalog(&p, &w, {text = WEIGHT_SAMPLE}, options, &catalog), l.Error.None) {
				return
			}
			name, _ := first_face(&p)
			testing.expectf(test, name == "Monaco", "weight %v italic %v selected %s", weight, italic, name)
		}
	}
}
