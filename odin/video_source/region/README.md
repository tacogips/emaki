# Drawing video in a document

Use [encode_region](../bridge.odin) to place the current playback frame on
an initialized target. Keep the bridge and session at stable addresses and
perform playback and drawing on the same owner thread.

The destination and clip use physical pixels measured from the top left.
The right and bottom bounds are exclusive. To draw a video scrolled 40 pixels
past the left edge of a 600 by 400 viewport, use this Gekko pixel_buffer region.

```odin
region := pb.Region{{-40, 20, 640, 360}, {0, 0, 600, 400}, .Identity}
result, encoded := vs.encode_region(&bridge, renderer, command, target, region)
```

Clipping preserves the scale of the original destination. Use the same
renderer passed to `vs.init` and end any open encoder before appending a layer.

## Finishing the frame

1. Check playback, GPU and cleanup statuses. A successful invisible layer
   returns `encoded == false` with a vacant slot. It leaves earlier layers
   alone. A failed cleanup can leave a Ready receipt to retire separately.
2. Keep every Bound receipt. Immediately before the single commit, check
   `vs.current` for each one. If a layer failed or is stale, discard the
   unsubmitted command first, then return each Bound receipt with
   `vs.discarded`. Never discard submitted work.
3. Poll every submitted receipt until terminal, including after a seek or
   disposal. Pending work still owns its resources. Show the composite only
   when all receipts succeeded and permit publication. If playback advanced
   between polls, recheck the saved stamps with `mp.display_current`.
4. Drain every ticket before destroying the bridge. Keep a separate target
   for each outstanding frame.

The [public consumer](consumer/render.odin) demonstrates the command lifetime.
[Moving frames](consumer/region_video.odin) covers repeated samples, clipping,
rotation, two layers and drawing before and after a video. See the
[transaction contract](design.md) for error order and the verification matrix.

## Verification

Run `mise run verify:video-region` on a Mac with Metal validation available.
Inspect `.raven/video-region-workflow.log` and `.raven/video-source-workflow.log`
for the current evidence directories. A region manifest covers the feature
checks. The task also requires video source and playback regressions to pass.
