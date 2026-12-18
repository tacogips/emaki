#+build darwin
package rich_layout_integration

import "core:strings"
import "core:testing"
import NS "core:sys/darwin/Foundation"
import c "../../odin/rich_commands"
import l "../../odin/rich_layout"
import t "../../odin/typography"

// Follow actual edits through a reusable CoreText workspace. The plan must
// remain readable when the editor, source string and workspace are gone.
@(test)
published_ime_geometry_outlives_controller :: proc(test: ^testing.T) {
	NS.scoped_autoreleasepool()
	plan: l.Plan
	defer l.plan_destroy(&plan)
	body :: "日本語\t👨‍💻 café e\u0301\nאבג 123\n"
	{
		w: l.Workspace
		testing.expect_value(test, l.workspace_init(&w,context.allocator), l.Error.None)
		defer l.workspace_destroy(&w)
		editor: c.Rich_Commands
		testing.expect_value(test,c.init(&editor,body),c.Error.None)
		defer c.destroy(&editor)
		opt := l.Options{
			inputs={viewport={0,0,320,640},wrap=true,wrap_width=280},
			font=t.default_scale().heading_2,
			foreground={0,0,0,1},
		}
		changed, err := c.replace_ime(&editor, {}, "変換", .Mark)
		testing.expect(test, changed && err == .None)
		for width in ([3]i32{280,80,124}) {
			opt.inputs.wrap_width = width
			result := l.build_commands(&plan,&w,&editor,opt)
			if !testing.expect_value(test,result,l.Error.None) {return}
			frozen := l.view(&plan)
			testing.expect_value(test, frozen.text, "変換"+body)
			testing.expect_value(test, len(frozen.heights),3)
			testing.expect(test, len(frozen.faces) > 0 && len(frozen.rows) >= 3)
			marked, glyphs := 0,0
			for row in frozen.rows {
				marked += len(row.marked)
				for piece in row.pieces {
					for glyph in piece.glyphs {
						testing.expect(test, int(glyph.face) < len(frozen.faces))
						glyphs += 1
					}
				}
			}
			testing.expect(test, marked > 0 && glyphs > 0)
		}
		before := l.view(&plan)
		opt.font.size = 0
		testing.expect_value(test,l.build_commands(&plan,&w,&editor,opt),l.Error.Invalid_Data)
		testing.expect(test, raw_data(l.view(&plan).rows) == raw_data(before.rows))
		changed, err = c.replace_ime(&editor, {}, "確定", .Commit)
		testing.expect(test, changed && err == .None)
	}
	final_view := l.view(&plan)
	testing.expect_value(test,final_view.text,"変換"+body)
	testing.expect(test,len(final_view.faces) > 0 && len(final_view.faces[0].postscript_name) > 0)
	testing.expect(test,len(final_view.rows) > 0 && len(final_view.rows[0].ime.stops) > 0)
}

@(test)
ime_window_offsets_and_stale_snapshots :: proc(test: ^testing.T) {
	NS.scoped_autoreleasepool()
	w: l.Workspace
	testing.expect_value(test, l.workspace_init(&w, context.allocator), l.Error.None)
	defer l.workspace_destroy(&w)
	p: l.Plan
	defer l.plan_destroy(&p)
	options := l.Options{
		inputs={viewport={0,0,600,100}, wrap_width=600, font_key=1, content_key=9},
		font=t.default_scale().body, foreground={0,0,0,1},
	}
	if !testing.expect_value(test,l.build(&p,&w,{text="日😀本語"},options),l.Error.None) {return}
	live := l.view(&p).inputs
	origin := l.Point{40.5,17.25}
	for units in ([5]uint{0,1,3,4,5}) {
		caret, ok := l.ime_bounds_window(&p,live,{units,units},origin)
		if !testing.expect(test,ok) {continue}
		testing.expect_value(test,caret.w,f32(0))
		index, hit := l.character_index_window(&p,live,{caret.x,caret.y+caret.h/2},origin)
		testing.expect(test, hit)
		testing.expect_value(test,index,units)
	}
	// UTF-16 offset 2 falls inside the surrogate pair and floors to 1.
	start, ok := l.ime_bounds_window(&p,live,{1,1},origin)
	inside, found := l.ime_bounds_window(&p,live,{2,2},origin)
	testing.expect(test,ok && found && start == inside)
	emoji, span := l.ime_bounds_window(&p,live,{1,3},origin)
	testing.expect(test,span && emoji.w > 0 && emoji.x == start.x)
	stale := live
	stale.content_key += 1
	_, has_bounds := l.ime_bounds_window(&p,stale,{1,3},origin)
	_, has_index := l.character_index_window(&p,stale,{start.x,start.y+1},origin)
	testing.expect(test,!has_bounds && !has_index)
}

// The catalog resolver reaches shaped lines through the public API:
// system-ui stops before Menlo, a missing name precedes Menlo, and a
// workspace font refresh keeps building with the same faces.
@(test)
catalog_resolution_and_refresh_through_public_api :: proc(test: ^testing.T) {
	NS.scoped_autoreleasepool()
	w: l.Workspace
	testing.expect_value(test, l.workspace_init(&w, context.allocator), l.Error.None)
	defer l.workspace_destroy(&w)
	p: l.Plan
	defer l.plan_destroy(&p)
	font := t.default_scale().body
	font.size = 13
	font.family = t.Font_Slot{kind = .Named, name = "system-ui, Menlo"}
	options := l.Options{
		inputs = {viewport = {0, 0, 600, 100}, wrap_width = 600, font_key = 1},
		font = font, foreground = {0, 0, 0, 1},
	}
	testing.expect_value(test, l.build(&p, &w, {text = "Public abc"}, options), l.Error.None)
	for face in l.view(&p).faces {
		testing.expect(test, !strings.has_prefix(face.postscript_name, "Menlo"))
		testing.expect_value(test, face.size, f32(13))
	}
	font.family = t.Font_Slot{kind = .Named, name = "DefinitelyMissingFontXYZ, Menlo"}
	options.font = font
	testing.expect_value(test, l.build(&p, &w, {text = "Public abc"}, options), l.Error.None)
	saw_menlo := false
	for face in l.view(&p).faces {
		saw_menlo = saw_menlo || strings.has_prefix(face.postscript_name, "Menlo")
	}
	testing.expect(test, saw_menlo)
	testing.expect_value(test, l.workspace_refresh_fonts(&w), l.Error.None)
	testing.expect_value(test, l.build(&p, &w, {text = "Public abc"}, options), l.Error.None)
	saw_menlo = false
	for face in l.view(&p).faces {
		saw_menlo = saw_menlo || strings.has_prefix(face.postscript_name, "Menlo")
	}
	testing.expect(test, saw_menlo)
}
