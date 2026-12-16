# Paused video region cost

Run from the Emaki checkout on macOS with Metal available.

```sh
python3 -B odin/video_source/region/benchmark/run_test.py
mise exec -- python3 -B odin/video_source/region/benchmark/run.py
```

The runner prints an evidence directory under .raven. Each log contains
six rounds of 120 measured frames per arm after 12 warmups per arm per
round. The first arm rotates. The true build measures resource counts and
Odin allocation requests with Metal API validation enabled. The false build
supplies timings with validation disabled. Each build and run has separate
stdout, stderr and JSON termination records. report.json includes nearest-rank percentiles,
population standard deviations and ratios against Legacy in the same round.
The report also gives nearest-rank median and p95 of per-sample ratios,
paired with Legacy by round and sample index, and their population standard
deviation. Arms run in separate blocks, so these pairs are not simultaneous.
The accounting transcript records each round and arm only after its measured
block passes the counter and transient-allocation checks; the parser requires
all 18 records in execution order. Each block reports consumer acquisition
and drop counts, mapping attempts, wrapper, input and command lifetimes,
primitive and encoder counts, observed submissions, polls, peak tickets and
upload bytes. The parser checks each count against 120 measured frames.
The peak is cumulative across the session and must stay at one. The bridge
and provider also reject CPU conversions, copies and pixel buffer locks.
A ratio above one means the arm took longer. No speed threshold is applied.

One paused native 1280×720 AVC display supplies every sample. A cycle spans
command setup, clear, encoding, commit, wait, close and terminal poll at
depth one. Commit through wait measures wall time including driver work and
scheduling. It cannot isolate GPU execution. Encode includes acquiring the
frame and wrapping its surface. CPU allocation counters exclude native
framework allocations. Readbacks, decode, memory sampling and output are
outside measured cycles. The central clip covers 960×540 pixels, or 56.25%
of the full target. Each covered pixel must match Legacy, and all exterior
pixels must remain clear.

## M4 observation from another branch

These historical measurements are from integration/video-composition, not
evidence for the current checkout. Run the benchmark here for current results.

macOS 26.5.2, SDK 26.5, Odin dev-2026-12-nightly 709b1cf, speed build,
5120-byte pitch, Gekko b4fcf71. Times in milliseconds for 720 samples per arm.

| Arm | Encode median | Commit through wait median | Cycle median | Cycle p95 |
| --- | ---: | ---: | ---: | ---: |
| Legacy | 0.127 | 0.564 | 0.847 | 1.557 |
| Full | 0.136 | 0.582 | 0.890 | 3.848 |
| Clip | 0.110 | 0.495 | 0.744 | 1.742 |

Full was slower at the median in five rounds. Clip had a lower median in
all six but a higher pooled p95 than Legacy. An earlier run yielded cycle
medians of 0.847, 0.803 and 0.697 ms respectively. The machine was running
other workloads. Repeat on an idle machine before drawing conclusions about
the full-frame path or tail latency. The accounting run balanced 2379 native
wrappers including warmups and readbacks, observed zero bridge allocation
requests, and sampled 8912896 device bytes before and at peak, falling to
1212416 after teardown with the renderer still alive.

## Verifying a measurement

The region gate calls `benchmark_stage` in `../check.py`. Its log records
the benchmark output directory, the start time in nanoseconds and the
SHA-256 digest of the accepted report. The runner exports compiler
dependencies for both builds, records the source and shader digests, and
checks them again after measurement. The audit reopens the command records,
binary, generated movie and raw samples. It checks freshness, command exit
status, compiler flags, validation mode, matching devices and pitch, and
reconstructs the entire report from the raw records. Rechecking requires
the same checkout and toolchain because the report binds the inputs.

A passing benchmark accounts for all direct mappings and frames. It does
not set a performance threshold or establish correctness of the other
region stages.
