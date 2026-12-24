#+build darwin
package metalview

// Vim caret shape.
//
// The scene adapter paints exactly one collapsed caret as a fixed-width bar. With Vim on,
// that single quad (the only one of the caret colour with the caret width) is reshaped in
// place after projection, so there is one paint source and never a second caret. Block is
// 0.6 of the font size wide, Underline is a 2 point strip at the bottom of the row band
// (same width as Block) and Bar is 2 points. The content viewport clips the expanded caret.
// Disabled Vim leaves the scene bar untouched. A shape change alters the frame stamp, so
// it forces a prepare even when the document revision is unchanged.

import "../editor"
import "../heightmap"
import "../vim"
import gpu "../../vendor/gekko/gpu"
import ui "../../vendor/gekko/ui"

VIM_BAR_WIDTH :: f64(2)
VIM_BLOCK_FACTOR :: f64(0.6)
VIM_UNDERLINE_HEIGHT :: f64(2)
// A Block caret is painted behind the glyph (quads precede draws), so it stays translucent;
// otherwise the character under the Normal-mode caret vanishes into the same solid colour.
VIM_BLOCK_ALPHA :: f32(0.35)

caret_quad_index :: proc(v: ^View, quads: []gpu.Quad) -> int {
	want := v.style.editor.caret
	for q, i in quads {
		if q.rgba == want && q.bounds.width <= f64(v.style.editor.caret_width) && q.bounds.width > 0 && q.bounds.height > 0 {
			return i
		}
	}
	return -1
}

// `row_h` is the unclipped row band height (0 when unknown). The scene clips the caret to the
// content rect, so a row cut off at the bottom must not slide its underline up onto the cut.
shaped_caret :: proc(b, clip: gpu.Rect, shape: vim.Cursor_Shape, font_size: f64, row_h: f64 = 0) -> gpu.Rect {
	r := b
	switch shape {
	case .Bar:
		r.width = VIM_BAR_WIDTH
	case .Block:
		r.width = VIM_BLOCK_FACTOR * font_size
	case .Underline:
		h := min(VIM_UNDERLINE_HEIGHT, b.height)
		bottom_clipped := row_h > b.height + 1e-6 && b.y > clip.y + 1e-6 && b.y + b.height >= clip.y + clip.height - 1e-6
		if bottom_clipped {
			r.y = b.y + row_h - h // true row bottom is below the viewport: clipped away below
		} else {
			r.y = b.y + b.height - h
		}
		r.height = h
		r.width = VIM_BLOCK_FACTOR * font_size
	}
	right := min(r.x + r.width, clip.x + clip.width)
	bottom := min(r.y + r.height, clip.y + clip.height)
	r.x = max(r.x, clip.x)
	r.y = max(r.y, clip.y)
	r.width = max(right - r.x, 0)
	r.height = max(bottom - r.y, 0)
	return r
}

apply_caret_shape :: proc(v: ^View, quads: []gpu.Quad) {
	v.caret_set = false
	sel := editor.engine_selection(v.eng)
	if !editor.engine_vim_enabled(v.eng) || !v.adapter.caret_visible || sel.anchor != sel.head {
		return
	}
	i := caret_quad_index(v, quads)
	if i < 0 {
		return
	}
	// The bridge tightens each clip to the projected ink. Reusing that clip
	// would truncate every shape to the original one-point scene bar.
	content, visible := ui.area_intersect(v.content, v.root)
	if !visible {
		return
	}
	clip := gpu.Rect{f64(content.left), f64(content.top), f64(content.width), f64(content.height)}
	shape := editor.engine_cursor_shape(v.eng)
	row_h := f64(heightmap.line_height(&v.eng.hm))
	quads[i].bounds = shaped_caret(quads[i].bounds, clip, shape, v.size, row_h)
	if shape == .Block {
		quads[i].rgba[3] = min(quads[i].rgba[3], VIM_BLOCK_ALPHA)
	}
	quads[i].clip = quads[i].bounds
	v.caret_quad = quads[i].bounds
	v.caret_set = true
}
