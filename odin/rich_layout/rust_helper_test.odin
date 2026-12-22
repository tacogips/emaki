#+test
package rich_layout

// The three alignment pairs of Rust rich_text_tests alignment_and_media_clipping
// at 6937479572a8e8fa83aecd514469fa73a44d409d, with the original argument order
// (width, natural width).

import "core:testing"

@(test)
rust_alignment_offset_pairs :: proc(t: ^testing.T) {
	testing.expect_value(t, alignment_offset(.Center, 100, 40), f32(30))
	testing.expect_value(t, alignment_offset(.Right, 100, 40), f32(60))
	testing.expect_value(t, alignment_offset(.Right, 10, 40), f32(0))
}
