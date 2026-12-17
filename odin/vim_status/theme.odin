package vim_status

import "core:math"

// Theme colors are straight, opaque RGBA components in the range [0, 1].
Theme :: struct {
 background, border, text, badge_bg, badge_text, message_text, pending_text: [4]f32,
}

default_theme :: proc() -> Theme {
 return Theme {
  background = {0.12, 0.12, 0.12, 1}, border = {0.28, 0.28, 0.28, 1},
  text = {0.90, 0.90, 0.90, 1}, badge_bg = {0.25, 0.25, 0.25, 1},
  badge_text = {0.95, 0.95, 0.95, 1}, message_text = {0.80, 0.80, 0.80, 1},
  pending_text = {0.90, 0.90, 0.90, 1},
 }
}

@(private)
theme_valid :: proc(t: Theme) -> bool {
 colors := [7][4]f32{t.background, t.border, t.text, t.badge_bg, t.badge_text, t.message_text, t.pending_text}
 for color in colors {
  for c in color {
   if math.is_nan(c) || math.is_inf(c) || c < 0 || c > 1 { return false }
  }
  if color[3] != 1 { return false }
 }
 return true
}
