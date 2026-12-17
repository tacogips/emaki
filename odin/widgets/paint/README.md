# Widget rendering

Use a stable View on the renderer thread. Call update with borrowed rows,
a ready palette, and a 1x or 2x viewport. It measures all labels and stages
the scene, fills and cropped label atlas in the inactive slot. Publication
swaps the live slot after the final upload succeeds. A failed update leaves
the previous scene usable. The last_update_work counters describe the latest
attempt, including preparation that was discarded.

Call encode on an open Gekko encoder. When a nonzero ticket is returned,
retire it exactly once after terminal GPU completion or command abandonment,
including on error. During this interval events may update input state but
the view rejects publication, close and further encoding. A changed hover
or press refreshes fills on the next frame without rebuilding labels.

From the repository root, run the consumer and independent pixel checks
with an output directory under the configured Raven home.

```sh
set -eu
d=$(mktemp -d "$(.raven/raven home)/widgets.XXXXXXXX")
export MTL_DEBUG_LAYER=1
for mode in none speed; do
  odin run odin/widgets/example -collection:emaki=odin -vet -o:"$mode" -out:"$d/example-$mode"
  odin test odin/widgets/example -collection:emaki=odin -vet -o:"$mode" -define:ODIN_TEST_INLINE=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/test-$mode"
done
```

### Repeated labels

During one update, adjacent labels with equal UTF-8 bytes share a shaped
line. The font family, size and scale stay fixed for the update. Each item
still has its own metrics, placement, clip, ID, action and draw. A matching
line and disabled state may reuse a previously uploaded region if the new
crop lies entirely inside it. A larger crop or a different text opacity
requires another raster. These references expire before update returns.
The lines counter counts actual shapes. The rasters and atlas_uploads
counters count work performed, while encode reports all visible instances.
