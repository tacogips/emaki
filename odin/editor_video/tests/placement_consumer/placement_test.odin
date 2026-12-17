#+build darwin
#+test
package placement_consumer

import "core:testing"
import paint "../../../rich_paint"
import rl "../../../rich_layout"
import gpu "../../../../vendor/gekko/gpu"

@(test)
placement_clips_and_rejects_invalid_publication :: proc(t: ^testing.T) {
 raw := rl.IRect{-4, 2, 12, 8}
 pub := rl.IRect{-2, 3, 8, 6}
 slot, clip, box, valid, visible := paint.media_placement(raw, pub, {5, 1}, gpu.Rect{4, 5, 3, 3}, {20, 20}, {40, 40})
 testing.expect(t, valid && visible)
 testing.expect_value(t, slot, gpu.Rect{1, 3, 12, 8})
 testing.expect_value(t, clip, gpu.Rect{4, 5, 3, 3})
 testing.expect_value(t, box, gpu.Pixel_Box{8, 10, 14, 16})
 _, _, _, valid, visible = paint.media_placement(raw, pub, {5, 1}, gpu.Rect{15, 15, 2, 2}, {20, 20}, {40, 40})
 testing.expect(t, valid && !visible)
 _, _, _, valid, _ = paint.media_placement(raw, rl.IRect{-5, 2, 12, 8}, {5, 1}, gpu.Rect{0, 0, 20, 20}, {20, 20}, {40, 40})
 testing.expect(t, !valid)
}
