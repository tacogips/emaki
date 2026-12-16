# Video source verification

Build the pinned CLI with `mise run build:port-raven`. From the checkout root
run the gate with a new, empty evidence directory.

```sh
export RIELA_VIDEO_EVIDENCE="$(mktemp -d "$PWD/.raven/video-source.XXXXXXXX")"
mise exec -- python3 -B odin/video_source/check.py
```

The gate publishes a manifest after all ten stages succeed. Keep the logs,
generated clips and executables under `.raven`. Use a new directory on retry.

* Check the Lean version, proof and axiom audit records against the commands,
  working directory and exit status. Compare the independent oracle against
  both Odin builds and reject corrupted vectors.
* Replay the directed and randomized Quint traces and check the isolated
  mutations against clean executions. Verify compiler closures and linkage.
* Run both debug and speed tests serially within each package. Inject decoder
  and bridge failures and check that resources drain before retry. Exercise
  disabled counters, the public consumer, host discard and submit paths.
* Under Metal validation require all 12 AVC cases, 96 readbacks, active pause,
  held-frame readback, disposed encode refusal and normal retirement in each
  build. Missing or duplicated lifecycle markers fail the run.
* Keep the benchmark measurements alongside the paired timing report. Check
  invalid reports with negative controls. Wall times depend on host load.

Run `mise run test` separately for repository-wide regressions. Review the
fresh evidence and source changes together before accepting the feature.

## Clipped video composition

The bridge smoke executable runs five cases in each build. These cover
synthetic opaque Direct and Copy, synthetic straight alpha Copy, and a
decoded 64 × 64 AVC frame on both routes. The synthetic source uses known
BGRA values. For decoded input the legacy natural-size readback supplies
the reference texels. The explicit full-size region must match it exactly.

Each case checks all eight orientations on a 37 × 29 target. A separate
clear pass supplies the untouched background. The CPU reference checks
every channel using unclipped destination coordinates, clamped bilinear
sampling and source-over blending. The tolerance is zero outside the
layers and two channel levels per covered layer. Both orders of two
overlapping layers must differ. Disjoint layers must agree in both orders.
A touching clip between the two layers must not retain a command or open
an encoder. When a second draw has an invalid destination, the host
discards the command before returning the first receipt.

These cases validate shared command composition. They do not cover all
geometry limits, provider rotations or the separate region benchmark.

## Region boundaries

Each input also runs 20 invisible or invalid cases, including representable
extreme endpoints, endpoint overflow, invalid orientations and combined
invalidities. Empty clips still require a usable command. The completed
command probe requires a phase error. After discarding all unused commands,
a separate load and readback must preserve the initialized texture exactly.
Counter-enabled runs measure import and encoding deltas for each call.

The playback-only review at [bff7612](https://github.com/tacogips/emaki/blob/bff7612/odin/video_source/review.md)
covers the earlier Gekko version. Region composition and the updated Gekko
pin require independent verification.
