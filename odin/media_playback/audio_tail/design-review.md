# Audio-tail design review

Verdict: **APPROVED**

Reviewed `odin/media_playback/audio_tail/design.md`, `odin/media_playback/audio_tail/proofs/Tail.lean`, `.raven/audio-tail-prove.log`, `.raven/audio-tail-contract.json`, production code (`avfoundation/{provider,pure,objc}.odin`, `scheduler.odin`, `session.odin`, `arithmetic.odin`, `../rich/playback.odin`), existing smoke/writer/gate files (`fixture_gen/{writer,objc}.odin`, `native_smoke/{main,tail}.odin`, `check.py`, `formats.md`), workflow verifier (`.riela/workflows/audio-tail/{README.md,native.py,verify.py}`), and the historical reference test at `6937479:crates/emaki-gpui/src/kit/media/ffmpeg_extra_tests.rs`.

## Audit findings by review axis

1. **Proof transcript and production timing**
   - `.raven/audio-tail-prove.log` completed with exit 0 for `.raven/raven lean prove odin/media_playback/audio_tail/proofs/Tail.lean` (18 declarations, 14 theorems, standard axioms `propext`/`Classical.choice`/`Quot.sound` only, no `sorry`/custom axioms) and `.raven/raven quint check odin/media_playback/lifecycle.qnt`. `.raven/audio-tail-contract.json` SHA-256 hashes match the exact files on disk.
   - `Tail.lean` accurately models production timing across `avfoundation/pure.odin`, `avfoundation/provider.odin`, `arithmetic.odin`, `scheduler.odin`, and `rich/playback.odin`:
     - `beforeEnd s n d` (`s * d < n * 10`) matches `s < ceil_slots(n/d, 10)` in `sel_range`; `sample_grid`, `video_slots`, and `audio_only` match the 10-slot `[0, 9]` video range and `[10, 21]` audio-only tail.
     - `track_ms` holds for all positive equivalent scales (including the 600 Hz timescale produced by `AVAssetWriter`: `600/600 -> 1000` and `1320/600 -> 2200`), matching `load_asset` (`video_end` vs `asset.duration`) and `rat_to_ms`.
     - `endpoint` and `asset_estimate` match `rich.loaded`, `rich.slot_for_ms`, `grid_ms`, `rich.position_ms`, and `scheduler.on_ack` (`start_slot == estimated_end == 9` entering `Paused_Check`, reaching `EOF` -> `Ended(9)` with `recovery_count == 0`, then second seek with `exact_end == true`).
     - Concrete bounds fit `RAT_LIMIT = 1 << 62` and `i128` intermediates. Production provider and timing policy remain unmodified.

2. **Native API ownership and arm64 ABI**
   - Checked against macOS SDK headers (`CoreMedia`, `CoreAudioTypes`, `AVFoundation`): `CMTime` (24 B, offsets 0/8/12/16), `CMTimeRange` (48 B), `CMSampleTimingInfo` (72 B, offsets 0/24/48), and `AudioStreamBasicDescription` (40 B, align 8, offsets 0/8/12/16/20/24/28/32/36) match the design. Note that CoreMedia uses `#pragma pack(4)` so C `_Alignof` is 4 while Odin natural alignment is 8; all sizes and internal offsets are identical on arm64 provided these structs are not embedded after a 4-byte field.
   - Ownership rules are sound: owned `CMBlockBuffer` memory (no borrowed stack buffers), explicit `CFRelease`/`CVPixelBufferRelease` on Create/Copy results across all paths, borrowed Get references only while owners stay alive, paired lock/unlock, bounded autorelease pools, balanced `dynlib` handles, global non-capturing finish block, no duplicate foreign data globals across packages, and bounded waits with timeout failure that avoids destroying live worker dependencies.
   - `design.md` correctly notes that `avfoundation.native_balance()` covers provider handles only and writer/independent-reader ownership must be verified separately.

3. **Real media and independent duration validation**
   - Verified empirically on this macOS host that the specified `AVAssetWriter` recipe (QuickTime `.mov`, H.264 `avc1` 100x60 `AllowFrameReordering=0` appended via `CMSampleBufferCreateReadyWithImageBuffer` with explicit 100/1000 durations, pass-through mono signed packed LE 16-bit 48 kHz LPCM via `CMAudioFormatDescriptionCreate` + `CMSampleBufferCreateReady` across 22 x 4800-frame blocks, interleaved by PTS, `endSessionAtSourceTime: 11/5`) produces a valid QuickTime movie with `vide` (`avc1`, 10 samples, `600/600` = 1 s, `nominalFrameRate = 10.0`), `soun` (`lpcm`, 105,600 samples, `1320/600` = 11/5 s), and `asset.duration` = `1320/600` = 11/5 s, accepted by `.riela/workflows/audio-tail/native.py inspect_movie`.
   - Independent `AVAssetReader` validation handles real macOS decoder behavior: decoded H.264 sample buffers have invalid/absent `CMSampleBufferGetDuration` (checked when supplied plus contiguous coverage through 1 s) and decoded LPCM buffers arrive in arbitrary chunk sizes (e.g. 8192 frames totaling 105,600 frames / 211,200 bytes) with bit-exact waveform verification through frame 105,599.

4. **Risk of false positives and failure controls**
   - Pixel-only checks cannot mask an asset-duration regression because the design pairs `audio tail: video probe` (direct + session `rich.Video` checks), direct stream drain `0..9` + open-at-`10` immediate sticky EOF, `exact_end` transition (`false` -> `true`), `recovery_count == 0`, and post-join open log `[9, 9]` with overflow detection.
   - `controls.py` requires pristine pass, an isolated `load_asset` mutation substituting asset duration for video metadata duration (clean compile, `audio tail: track durations` pass, observed 2200 instead of 1000, exact single failure line `^FAIL: audio tail: video probe \(line [0-9]+\)$`, `failures=1`, balanced native handles, exit 1), byte-for-byte restored pass in both modes, and independent `native.inspect_movie` rejection of `a.mov` (video-only), a truncated atom copy, and a 1-tick shortened video `mdhd` copy while preserving originals and rechecking the good file.

5. **Existing checks and package boundaries**
   - Preserves `native_smoke/tail.odin` forced-estimate recovery on `a.mov` (`[21, 0, 9]`), all existing fixtures/checks, exact `deps.py` package sets, `check.py` provider suite and directed/random Quint lifecycle replay, and adds exactly the four required `check()` labels matching `native.py` and `check.py`.

## Non-blocking implementation notes

- In `audio_tail/controls.py`, build debug mode with `-vet -debug -o:none` (matching `check.py`) and optimized mode with `-vet -o:speed`, keeping the isolated source copy strictly inside the caller's fresh output directory.
- In `audio tail: track durations`, verify `asset.tracks.count == 2` alongside 1 `vide` and 1 `soun` track, and pass explicit `32BGRA` output settings to the independent video `AVAssetReaderTrackOutput` (passing `nil` yields compressed sample buffers rather than `CVPixelBuffer`s).
- Ensure the isolated `load_asset` mutation in `controls.py` compiles cleanly under `-vet` without unused-variable warnings while preserving `meta.video_end`.
- Balance every `dynlib.load_library` with `dynlib.unload_library` (including in finish-block initialization) and require `error == nil` on completed writer and reader states.
