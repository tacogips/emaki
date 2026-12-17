package vim_status

import "core:math"
import gpu "../../vendor/gekko/gpu"
import text "../../vendor/gekko/text"

Split_Error :: enum u8 { None, Suspended, Bad_Input, Limit }
Split_Result :: struct {
 logical: [2]f64,
 pixels: [2]int,
 present: bool,
 scale: [2]f64,
 editor, bar: gpu.Rect,
 seam: int,
}

// The narrowed editor edge is shared by both panes and projected only once.
split :: proc(logical: [2]f64, pixels: [2]int, present: bool) -> (Split_Result, Split_Error) {
 for x in logical {
  if math.is_nan(x) || math.is_inf(x) || x < 0 { return {}, .Bad_Input }
 }
 if pixels.x < 0 || pixels.y < 0 { return {}, .Bad_Input }
 if logical.x == 0 || logical.y == 0 || pixels.x == 0 || pixels.y == 0 { return {}, .Suspended }
 w, h := f32(logical.x), f32(logical.y)
 if math.is_inf(w) || math.is_inf(h) || !(w > 0) || !(h > 0) { return {}, .Bad_Input }
 scale, ok := text.scale_for_target(logical.x, logical.y, pixels.x, pixels.y)
 if !ok || scale.x > 64 || scale.y > 64 { return {}, .Bad_Input }
 if present && (pixels.x > 16384 || pixels.y > 16384) { return {}, .Limit }
 edge := h
 if present {
  e := logical.y / 4
  if pixels.y >= 2 {
   e = min(max(logical.y - 25, e), logical.y * (f64(pixels.y - 1) / f64(pixels.y)))
  }
  edge = f32(e)
  if !(edge > 0) || !(f64(edge) < logical.y) { return {}, .Bad_Input }
 }
 seam := pixels.y
 if present {
  seam = gpu.edge_to_pixel(f64(edge), logical.y, pixels.y)
  if seam >= pixels.y { return {}, .Bad_Input }
 }
 result := Split_Result{logical = logical, pixels = pixels, present = present, scale = scale,
  editor = {0, 0, f64(w), f64(edge)}, seam = seam}
 if present { result.bar = {0, f64(edge), logical.x, logical.y - f64(edge)} }
 return result, .None
}
