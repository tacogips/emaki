#+build darwin
// Package media_label draws one line of text in a media slot with Gekko. It is the only
// new copy of these five calls; Gekko gap G2 asks for them in one procedure.
package media_label

import "base:runtime"
import rp "../rich_paint"
import gpu "../../vendor/gekko/gpu"
import gtext "../../vendor/gekko/text"

SIZE :: 14.0
LINE :: 18.0

// One line at the top of row, 4 points in, clipped to row and draw.clip. Restores the
// scissor to draw.clip_px. painter must be bound to draw.renderer. false: nothing was
// drawn and enc is usable. An empty or clipped away line is drawn by definition.
line :: proc(painter: ^gtext.Painter, enc: ^gpu.Encoder, draw: ^rp.Media_Draw, str: string,
             row: gpu.Rect, color: [4]f32, allocator: runtime.Allocator) -> bool {
	if painter == nil || enc == nil || draw == nil || draw.target == nil {return false}
	clip := rp.rect_intersect(draw.clip, row)
	if len(str) == 0 || rp.rect_empty(clip) {return true}
	shaped: gtext.Line
	if gtext.line_init(&shaped, str, "", SIZE, allocator) != .None {return false}
	defer gtext.line_destroy(&shaped)
	scale, ok := gtext.scale_for_target(draw.logical.x, draw.logical.y, draw.pixels.x, draw.pixels.y)
	if !ok {return false}
	bitmap: gtext.Bitmap
	if gtext.rasterize(&bitmap, &shaped, color, scale, allocator) != .None {return false}
	defer gtext.bitmap_destroy(&bitmap)
	if gtext.bitmap_empty(&bitmap) {return true}
	sprite: gtext.Sprite
	if gtext.upload(&sprite, painter, &bitmap) != .None {return false}
	defer gtext.sprite_destroy(&sprite) // the command buffer retains the texture
	baseline := gtext.baseline_y(gtext.line_metrics(&shaped), row.y, LINE)
	draws := [1]gtext.Draw{{sprite = &sprite, baseline = {row.x + 4, baseline}, clip = clip}}
	drawn := gtext.emit_draws(painter, enc, draw.target, draw.logical, draws[:]) == .None
	gpu.set_clip(enc, draw.pixels, draw.clip_px)
	return drawn
}
