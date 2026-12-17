#+test
#+build darwin
package terminal_view

import "core:testing"

// The reviewed prompt ink must remain legible under the opaque block caret.
// Use the independent WCAG calculation from parity_contrast_test.odin.
@(test)
parity_prompt_ink_and_block_contrast :: proc(t: ^testing.T) {
	testing.expect_value(t, PROMPT_FG, Rgba{160.0 / 255, 192.0 / 255, 208.0 / 255, 1})
	ratio := (parity_luminance(PROMPT_FG) + 0.05) / (parity_luminance(BLOCK_CARET) + 0.05)
	testing.expect(t, ratio >= 3.0, "prompt ink must meet the reviewed 3:1 block-caret contrast")
}
