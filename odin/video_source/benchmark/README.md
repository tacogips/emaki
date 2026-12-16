# AVC to Metal on Apple silicon

The speed build drives the real AVFoundation reader through Emaki's manual
session executor. Both modes use the same 1280×720 movie, 35 samples at 5 Hz,
a 10 Hz output grid, a shared target and a two-ticket pool with one outstanding
command. The controlled clock removes playback sleeps. Throughput describes
synchronous offscreen work. It does not predict the display refresh rate.

The first pass checks 70 readbacks per mode against authored quadrant and
marker colours, over alternating black and white backgrounds. Each subsequent
pass excludes its first ten frames, then records 60 timings without readback.
Five pairs alternate which mode runs first. Decode includes stream.next,
advance and delivery. Encode includes acquiring, importing, drawing and
releasing the consumer. Completion includes submit, wait, close and poll.
Total also includes command setup, validation of the receipt and scheduler
acknowledgment. The pool and decoder counters include warmup frames.

From the checkout root, after the pinned Odin toolchain is active, run the
following commands inside the checkout's private build environment.

```sh
set -eu
mkdir -p .raven
work=$(mktemp -d "$PWD/.raven/video-bench.XXXXXXXX")
odin build odin/video_source/benchmark -o:speed -vet -strict-style -warnings-as-errors \
  -define:VIDEO_SOURCE_COUNTERS=true -define:PIXEL_BUFFER_COUNTERS=true -out:"$work/bench"
env -u MTL_DEBUG_LAYER "$work/bench" "$work/sample.mov" > "$work/run.log"
python3 -B odin/video_source/benchmark/report.py "$work/run.log"
```

## Initial observation on 2026-12-16

Apple M4, Odin dev-2026-12-nightly 709b1cf. The host was heavily loaded with
parallel builds. The median paired ratio of summed software time to summed
direct time was 3.25, ranging from 1.95 to 18.50. Decode alone regressed in
one pair. Repeat on an idle host before using these numbers for planning.

| Stage | Software median / p95 (ms) | Direct median / p95 (ms) |
|---|---:|---:|
| Decode and prepare | 1.649 / 81.684 | 0.104 / 64.320 |
| Acquire and encode | 3.531 / 61.464 | 0.067 / 0.179 |
| Completion | 1.056 / 15.983 | 0.782 / 1.170 |
| End to end | 8.492 / 139.776 | 1.095 / 65.668 |

The 300 measured frames per mode yielded 35.40 software and 115.74 direct
frames per second. The direct path reported zero CPU locks and upload bytes.
Software uploaded 3,686,400 bytes per frame. Logical software peak bytes were
7,372,800 RGBA, 3,686,400 scratch and 3,686,400 upload. Direct retained up to
7,372,928 CoreVideo bytes. All tracked live balances reached zero after drain.

Gekko sampled device allocation separately. Mid-pass observations were
5,210,112 bytes for software and 27,426,816–38,535,168 bytes for direct. These
point samples include device allocations outside Emaki's logical counts. Both
modes returned to 1,212,416 device bytes after every measured pass.

The separate threaded 320×192 validation showed all eight grid slots in debug
and five in speed under load. Both reached slot seven. The deterministic
manual checks covered every slot in both builds, including repeated samples.

## Observe lifetime separately from timing

Use the same private build environment as above. The memory profile records
the four stages of every frame, including warmup, plus seven setup and
teardown observations per mode and round. It suppresses timing output because
sampling and printing change wall times.

```sh
set -eu
mkdir -p .raven
work=$(mktemp -d "$PWD/.raven/video-memory.XXXXXXXX")
odin build odin/video_source/benchmark -o:speed -vet -strict-style -warnings-as-errors \
  -define:VIDEO_SOURCE_COUNTERS=true -define:PIXEL_BUFFER_COUNTERS=true -define:VIDEO_SOURCE_MEMORY_PROFILE=true -out:"$work/profile"
env -u MTL_DEBUG_LAYER "$work/profile" "$work/input.mov" > "$work/profile.log"
python3 -B odin/video_source/benchmark/memory.py "$work/profile.log"
python3 -B odin/video_source/benchmark/memory_test.py "$work/profile.log"
```

On Apple M4, the five native runs on 2026-12-16 sampled 34,832,384 to
38,535,168 device bytes after decoder close. At that point no Gekko ticket,
texture wrapper or command remained live. Destroying the bridge reduced
the device count to 5,210,112 bytes in all five runs. Releasing the target
returned it to 1,212,416 bytes, the pre-run value. The session still held a
display frame until disposal. Isolating the cache from other pool resources
requires a separate experiment. These snapshots do not establish a leak or
a device allocation high-water mark. Process residency includes shared
pages and must not be added to device or logical backing counts.

## Count shared decoder storage once

The initial 7,372,928-byte Direct figure above covered native backings only.
On the same 720p fixture, including samples held for lookahead raised the
observed CoreVideo peak to 11,059,392 bytes for Direct and 7,372,928 bytes
for Software. A sample occupied 3,686,464 bytes, including layout overhead.
Software still holds a sample while it prepares the next output slot.

With counters enabled, AVFoundation serializes numeric image references
and event reservation. Its fixed table holds 256 distinct live images.
A sample and a native backing can share a single storage charge. The last
release removes the identity before CoreVideo may recycle that address.
Inconsistent sizes, unmatched releases and table or byte overflow invalidate
the run. Disabled builds omit this tracking.

The serial host records both event cursors across encode and checks that
the producer stays idle. After timing it merges provider transitions and
Direct pool leases by image identity. The display spans each draw through
poll in this fixture, so the combined peak must equal the provider peak.
Closing the stream drops lookahead. After join all tracked counts must be
zero. Per-category peaks can occur at different instants and cannot be
summed to infer physical memory usage.
