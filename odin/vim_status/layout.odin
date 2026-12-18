package vim_status

import "core:math"

// Pixel intervals are half-open. Inputs are bounded before conversion so layout
// can be reused by the presenter without overflowing or changing the target.
@(private)
Interval :: struct { lo, hi: int }
@(private)
Bar_Bands :: struct { border, text: Interval }

@(private)
bar_bands :: proc(seam, height: int, sy: f64) -> (Bar_Bands, bool) {
 if seam < 0 || height < seam || height > 16384 || math.is_nan(sy) || math.is_inf(sy) || sy <= 0 || sy > 64 { return {}, false }
 border := min(height - seam, int(math.floor(sy + 0.5)))
 below := height - seam - border
 pad := 0
 if below > 0 { pad = min(int(math.floor(3 * sy + 0.5)), (below - 1) / 2) }
 return Bar_Bands{border = {seam, seam + border}, text = {seam + border + pad, height - pad}}, true
}

@(private)
Bar_Cells :: struct { left, message, pending: Interval }

// Demands are nonnegative pixel advances, saturated to the target width.
@(private)
bar_cells :: proc(width: int, sx: f64, left_demand, pending_demand: int) -> (Bar_Cells, bool) {
 if width < 0 || width > 16384 || math.is_nan(sx) || math.is_inf(sx) || sx <= 0 || sx > 64 || left_demand < 0 || pending_demand < 0 { return {}, false }
 outer := min(int(math.floor(8 * sx + 0.5)), width / 4)
 available := width - 2 * outer
 ld := min(left_demand, width)
 pd := min(pending_demand, width)
 left := min(available, ld, int(math.floor(24 * sx + 0.5)))
 pending := min(available - left, pd)
 slack := available - left - pending
 gap := min(slack / 2, int(math.floor(8 * sx + 0.5)))
 slack -= 2 * gap
 extra := min(slack, ld - left)
 left += extra
 start_pending := width - outer - pending
 return Bar_Cells{left = {outer, outer + left}, message = {outer + left + gap, start_pending - gap}, pending = {start_pending, width - outer}}, true
}
