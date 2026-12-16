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
