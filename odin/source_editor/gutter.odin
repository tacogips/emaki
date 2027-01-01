#+build darwin
package emaki_source_editor

import ed "../rich_editor"
import rl "../rich_layout"
import gpu "../../vendor/gekko/gpu"
import gt "../../vendor/gekko/text"

// Open and close on the renderer's owner thread, with no frame outstanding.
open_paint :: proc(s: ^Source, r: ^gpu.Renderer) -> bool {
	if !alive(s) || s.renderer != nil || r == nil {return false}
	if gt.painter_init(&s.painter, r) != .None {return false}
	s.renderer = r
	scale := s.panel.vp.metrics.scale
	if scale <= 0 {scale = 1}
	if s.config.line_numbers && !build_digits(s, {scale, scale}) {
		close_paint(s)
		return false
	}
	return true
}

close_paint :: proc(s: ^Source) {
	if s == nil {return}
	clear_digits(s)
	gt.painter_destroy(&s.painter)
	s.renderer = nil
}

@(private)
clear_digits :: proc(s: ^Source) {
	for &digit in s.digits {gt.sprite_destroy(&digit.sprite)}
	s.digits_current = false
}

@(private)
build_digit :: proc(d: ^Digit, p: ^gt.Painter, font: ^gt.Font, glyph: string, ink: [4]f32, scale: [2]f64) -> bool {
	// lifetime: the local line and bitmap own their storage until cleanup.
	line: gt.Line
	defer gt.line_destroy(&line)
	if gt.line_init_font(&line, glyph, font) != .None {return false}
	bitmap: gt.Bitmap
	defer gt.bitmap_destroy(&bitmap)
	if gt.rasterize(&bitmap, &line, ink, scale) != .None {return false}
	if !gt.bitmap_empty(&bitmap) && gt.upload(&d.sprite, p, &bitmap) != .None {return false}
	d.metrics = line.metrics
	return true
}

@(private)
build_digits :: proc(s: ^Source, scale: [2]f64) -> bool {
	if s.digits_current && scale == s.digit_scale {return true}
	clear_digits(s)
	font: gt.Font
	defer gt.font_destroy(&font)
	if gt.font_init(&font, s.config.family, s.config.size) != .None {return false}
	glyphs := DIGITS
	for &d, i in s.digits {
		if !build_digit(&d, &s.painter, &font, glyphs[i:i+1], s.config.foreground, scale) {
			clear_digits(s)
			return false
		}
	}
	s.digit_scale, s.digits_current = scale, true
	return true
}

// Draw after the panel's pass. Call only when previous commands using the
// digits are finished or abandoned. The caller owns cmd and target.
paint_gutter :: proc(s: ^Source, cmd: ^gpu.Command, target: ^gpu.Target, logical: [2]f64) -> bool {
	if !alive(s) {return false}
	gutter := s.last.gutter
	if gutter.width <= 0 || gutter.height <= 0 {return true}
	if s.renderer == nil {return false}
	pixels := gpu.target_size(target)
	if gpu.check_overlay(s.renderer, cmd, target, pixels) != .None {return false}
	scale, valid := gt.scale_for_target(logical.x, logical.y, pixels.x, pixels.y)
	if !valid || !build_digits(s, scale) {return false}

	gpu.scoped_pool()
	pass := gpu.overlay_pass(target)
	if pass == nil {return false}
	enc := gpu.begin_overlay(cmd, pass)
	if enc == nil {return false}
	defer gpu.end_overlay(enc)
	background := [1]gpu.Quad{{bounds = gutter, clip = gutter, rgba = s.config.background}}
	gpu.emit_quads(s.renderer, enc, logical, pixels, background[:], nil)
	if s.config.foreground.a == 0 {return true}

	v, current := ed.view(s.panel)
	if !current {return !s.panel.vp_valid}
	// lifetime: draws borrow digit sprites owned by s through command retirement.
	draws: [64]gt.Draw
	count := 0
	for i in first_visible_row(v) ..< len(v.rows) {
		row := v.rows[i]
		top := s.last.bounds.y + f64(rl.row_top(v, i))
		if top >= gutter.y + gutter.height {break}
		if row.block.present || row.visual.wrap_index != 0 {continue}
		n := row.visual.line + 1
		right := gutter.x + gutter.width - 6
		for n > 0 {
			d := &s.digits[n % 10]
			right -= d.metrics.advance
			if d.sprite.ready {
				draws[count] = {
					sprite = &d.sprite,
					baseline = {right, gt.baseline_y(d.metrics, top, f64(s.panel.style.font.line_height))},
					clip = gutter,
				}
				count += 1
				if count == len(draws) {
					if gt.emit_draws(&s.painter, enc, target, logical, draws[:]) != .None {return false}
					count = 0
				}
			}
			n /= 10
		}
	}
	return gt.emit_draws(&s.painter, enc, target, logical, draws[:count]) == .None
}
