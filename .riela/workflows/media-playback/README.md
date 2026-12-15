# Play local rich-document video in Odin

Port the Rust media driver and provider at 6937479572a8e8fa83aecd514469fa73a44d409d. Read .raven/media-reference/kit/media/{driver,mod,view,tests,ffmpeg_extra_tests}.rs and rich/playback.rs. Use odin/rich/playback.odin and the actual odin/rich store API as the state owner. Work only under odin/media_playback/. Keep UI-independent state, a reusable frame-source contract and deterministic scheduler independent of the macOS provider. The eventual video widget consumes frames through Gekko. No GPU implementation, Metal imports, AppKit UI or changes to vendor in this task.

Deliver an Odin-native replacement with a runnable external consumer. Preserve play, pause, seek, step, exact first frame, clock drift, discontinuities, delayed drop only with a newer frame, natural end, seek past EOF recovery, and error vs cancellation precedence. Cover replacement and disposal during blocked reads, stale callbacks, duplicate completion, bounded memory, checked slot/time and byte arithmetic, zero-duration and invalid metadata. A stale worker cannot publish a frame, touch a destroyed store or terminate a later request. Keep I/O and waiting off the UI thread. Give the consumer explicit release and cancellation obligations. Exercise real rich.Video element identity and playback updates. Avoid copying frames per tick.

Provide a macOS AVFoundation local-file provider in a separate package, using the pinned Odin toolchain and OS frameworks. No FFmpeg, shell commands, Rust runtime, LGPL dependencies, remote URLs or external installs. Document the supported formats and how PTS, output sizing, rotation, channel order, row stride, seek and EOF map to the driver. Exercise it on a generated synthetic clip with distinguishable timed frames and an independent pixel/timestamp oracle, including seek and failure. Do not read user files. Test cancellation and lifetime races with deterministic barriers and a fake source as well as a real provider smoke.

Create odin/media_playback/check.py. Run real debug and speed Odin tests with vet, memory checks, consumer, package dependency checks, native smoke and deterministic regression cases from the original tests. Use .raven/raven for Lean proof and axiom audit on arithmetic and presentation decisions, compare Lean vectors with production code, use Quint with Rust evaluator for lifecycle, directed traces and seeded random traces through production replay. Require meaningful operation and state coverage. Test that an isolated stale-publication or dropped-final-frame defect yields the predicted divergence after the same pristine baseline passes. No skipped or missing check may pass. Log the actual commands, statuses, seed, counts and replay paths. Use private .raven runs and hashed build roots as in scripts/odin_paths.py. Never write scratch under HOME. The coordinator runs mise run test after integration.

## Running the workflow

From a full checkout containing the pinned Rust commit, run these commands before starting design. When using a clean Odin snapshot, copy the verified .raven/media-reference directory into the snapshot first.

```sh
python3 -B .riela/workflows/media-playback/reference.py
python3 -B .riela/workflows/media-playback/routes.py
riela workflow run media-playback --workflow-definition-dir .riela/workflows --max-steps 90 --output jsonl
```
