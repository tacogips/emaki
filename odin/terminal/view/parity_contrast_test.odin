#+test
#+build darwin
package terminal_view

import "core:math"
import "core:testing"

// Compute WCAG relative luminance independently of the paint implementation.
parity_luminance :: proc(c: Rgba) -> f64 {
	linear :: proc(x: f32) -> f64 {
		v := f64(x)
		if v <= 0.04045 { return v / 12.92 }
		return math.pow((v + 0.055) / 1.055, 2.4)
	}
	return 0.2126 * linear(c.r) + 0.7152 * linear(c.g) + 0.0722 * linear(c.b)
}

@(test)
parity_reviewed_palette_contrast :: proc(t: ^testing.T) {
	ink, button, _, _ := slot_style(.Button)
	testing.expect_value(t, ink, Rgba{20.0 / 255, 24.0 / 255, 32.0 / 255, 1})
	testing.expect_value(t, button, Rgba{235.0 / 255, 203.0 / 255, 139.0 / 255, 1})
	testing.expect_value(t, BLOCK_CARET, Rgba{86.0 / 255, 68.0 / 255, 107.0 / 255, 1})
	ratio := (parity_luminance(FG) + 0.05) / (parity_luminance(BLOCK_CARET) + 0.05)
	testing.expect(t, ratio >= 3.0)
	// Both row backgrounds must differ visibly from the opaque caret.
	rows := [2]Rgba{BG, SHELL_BG}
	for row in rows {
		delta := max(abs(BLOCK_CARET.r - row.r), abs(BLOCK_CARET.g - row.g), abs(BLOCK_CARET.b - row.b))
		testing.expect(t, delta >= 20.0 / 255)
	}
}
