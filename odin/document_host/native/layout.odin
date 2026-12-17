#+build darwin
package document_host_native

// Presentation of a document_host.Host through rich_layout. The Host stays the single owner of
// the document; this file only borrows its committed text for one build call and keeps the
// shaped plan. Shaping covers the whole text with one wrap width. Per-line plans, publication
// stamps and media slots are not implemented here (see implementation.md).

import host ".."
import dec "../../decor"
import rl "../../rich_layout"
import t_ "../../typography"

Error :: enum u8 {
	None,
	Host,
	Font,
	Layout,
}

Layout :: struct {
	plan:  rl.Plan,
	work:  rl.Workspace,
	ready: bool,
}

layout_init :: proc(l: ^Layout) -> Error {
	if rl.workspace_init(&l.work, context.allocator) != .None {
		return .Layout
	}
	l.ready = true
	return .None
}

layout_destroy :: proc(l: ^Layout) {
	if !l.ready {
		return
	}
	rl.plan_destroy(&l.plan)
	rl.workspace_destroy(&l.work)
	l^ = {}
}

FONT_SIZE :: 16
LINE_HEIGHT :: 20

// layout_host shapes the Host's committed text for a pane of the given logical size. The
// returned View borrows the plan and is valid until the next call or layout_destroy.
layout_host :: proc(l: ^Layout, h: ^host.Host, width, height: i32, selection_color := rl.DEFAULT_SELECTION) -> (rl.View, Error) {
	body, ok := host.text(h)
	if !ok {
		return {}, .Host
	}
	selection, selected := host.selection_bytes(h)
	if !selected {
		return {}, .Host
	}
	palette := dec.Palette{selection = selection_color}
	font, status := t_.named_font("Helvetica")
	if status != .Ok {
		return {}, .Font
	}
	options := rl.Options {
		palette    = &palette,
		inputs     = rl.Inputs{viewport = rl.IRect{0, 0, width, height}, wrap_width = width, wrap = true},
		font       = t_.Text_Style_Spec{size = FONT_SIZE, weight = 400, line_height = LINE_HEIGHT, family = font},
		foreground = rl.Color{0, 0, 0, 1},
	}
	if rl.build(&l.plan, &l.work, rl.Content{text = body, selection = selection}, options) != .None {
		return {}, .Layout
	}
	return rl.view(&l.plan), .None
}

// The caller must use the layout corresponding to the displayed document.
index_at_point :: proc(l: ^Layout, x, y: f64) -> (int, bool) {
	if l == nil || !l.ready {
		return 0, false
	}
	view := rl.view(&l.plan)
	units, ok := rl.character_index_window(&l.plan, view.inputs, {f32(x), f32(y)}, {})
	return int(units), ok
}
