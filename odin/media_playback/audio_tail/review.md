# Audio-tail implementation review

Verdict: **APPROVED** (`approved: true`)

Independently inspected all modified and added files (`odin/media_playback/fixture_gen/{objc,writer}.odin`, `odin/media_playback/native_smoke/{main,audio_tail}.odin`, `odin/media_playback/audio_tail/{controls.py,implementation.md,tests.md}`, `odin/media_playback/formats.md`, `odin/media_playback/check.py`), confirmed untouched production, baseline, contract, and workflow files, audited raw verification logs (`.raven/audio-tail-verify.log`, `.raven/audio-tail-prove.log`, `.raven/audio-tail-contract.json`, `.raven/media-playback-check.log`, `.raven/audio-tail.5e9zl398/controls/controls-facts.json`, mutant patches, and `.raven/media-playback-check-20261218-151152-dc519a89/{manifest.json,logs/*}`), and parsed the generated movies directly at the QuickTime box and raw `mdat` PCM level.

## Resolution of prior review findings

All seven items from the previous review pass were verified fixed in the current tree and re-verified by `.raven/audio-tail-verify.log` (all file mtimes precede `.raven/audio-tail.5e9zl398` and `verify.py`'s post-run input snapshot matched):

1. **No machine-specific or `/tmp` paths**: scanned all modified and added files; no `/Volumes/`, `/Users/`, `/tmp/`, or checkout-specific scratch paths remain (only the pre-existing `file:///tmp/a.mov` URL-rejection test literal in `native_smoke/main.odin`).
2. **Probe gate integrity (`native_smoke/audio_tail.odin`)**: `init_ok` is folded into `probe_ok` before pumping and checking the `rich.Video` row, with `session_live` tracked from `session_init` so `bind` failures still dispose and join before destroying `buf`/`store`.
3. **Prerequisite failure suppression (`native_smoke/audio_tail.odin`)**: failing `audio tail: track durations`, `audio tail: video probe`, or `audio tail: final pixels` tears down and returns early without emitting dependent `NATIVE PASS` lines.
4. **Exact widened rational time checks (`native_smoke/audio_tail.odin`)**: `at_time_valid` requires finite, valid, epoch-zero, positive-scale, non-negative `CMTime`s; `at_time_eq` compares via `i128` cross-products; `at_time_supplied` treats only invalid/absent times as unsupplied (rejecting valid negative or wrong zero durations), and supplied PTS uses `at_time_eq`.
5. **Generation advancement & cleanup (`native_smoke/audio_tail.odin`)**: `at_seek_ended` returns entry `request_gen`, `audio tail: cached seek` asserts `second_gen > first_gen`, and `at_path` is freed on every exit path where the session is not live or has been joined.
6. **Writer state-machine hygiene (`fixture_gen/writer.odin`)**: `started` is set only after `startWriting` returns `true`, `at_writer_failed(writer)` is checked after `endSessionAtSourceTime:`, and the finish poll fails immediately on any status other than Writing (`1`) or Completed (`2`).
7. **Void Objective-C dispatch (`fixture_gen/objc.odin`, `native_smoke/audio_tail.odin`)**: `addInput:`, `cancelWriting`, `markAsFinished`, `finishWritingWithCompletionHandler:`, `setObject:forKey:`, `addOutput:`, and `cancelReading` all dispatch through dedicated void `objc_msgSend` casts.

## Independent verification summary

- **Scope, immutability, and no substitution**:
  - `git diff` is empty for `odin/media_playback/avfoundation/`, `odin/media_playback/native_smoke/tail.odin`, `odin/media_playback/audio_tail/{design.md,proofs/Tail.lean}`, and `.riela/workflows/audio-tail/`. No commits were made.
  - SHA-256 digests of `design.md` (`f042053e228c52d53834497cb6b411cd2cef89fa1ea0a23a2f38dd9712eec250`) and `proofs/Tail.lean` (`d1774d095eca99a76342a9b09ced9ca6a9130268fa8c67e1e52be8c6e0009218`) match `.raven/audio-tail-contract.json`.
  - `avfoundation/provider.odin` (`0d12ccdbc164d5750aea0b3b99fb6cfafc45146f56c234c0895e7d43a23b35e0`) matches `controls-facts.json` `pristine_sha256` in both modes; `fixture_gen/writer.odin:write_clip` and video-only timings are unchanged.
- **Safe ABI, ownership, and cleanup**:
  - Checked arm64 struct layouts (`CMTime` 24 B, `CMTimeRange` 48 B, `CGSize` 16 B, `CGAffineTransform` 48 B, `CMSampleTimingInfo` 72 B, `ASBD` 40 B), all CoreMedia/CoreVideo/CoreFoundation foreign signatures, and every Objective-C selector return/argument type.
  - Verified balanced `CVPixelBuffer` lock/unlock and release, owned `CMBlockBuffer` storage (no borrowed stack memory after append), single `CFRelease` on every created/copied reference across normal and error paths, balanced `dynlib.load_library`/`unload_library`, static global finish block without local captures, bounded monotonic wait/finish deadlines, and failure cancellation with removal of only the attempt's partial file.
- **Generated movies (both `-o:none` and `-o:speed`)**:
  - Independently parsed `.raven/audio-tail.5e9zl398/{none,speed}/audio-tail.mov` and `.raven/media-playback-check-20261218-151152-dc519a89/native-{none,speed}/audio-tail.mov`.
  - All four are regular non-symlink files (217,499 B) with `mvhd` `1320/600` (`11/5` s), `vide` (`avc1`, `mdhd` `600/600` = `1` s, `tkhd` `600`, `100x60`, `elst` `[(600, 0, 65536)]`, `stsz` `(0, 10)`, `stts` `[(10, 60)]`), and `soun` (`lpcm`, `mdhd` `105600/48000` = `11/5` s, `tkhd` `1320`, `elst` `[(1320, 0, 65536)]`, `stsz` `(2, 105600)`, `stts` `[(105600, 1)]`).
  - Reconstructed all 211,200 bytes of raw 16-bit LE PCM directly from the `stsc`/`stco`/`stsz` chunk table in `mdat` across all four movies: all 105,600 samples match the deterministic alternating `±4096`/24-frame waveform with 0 mismatches.
- **Gates, controls, and intact baseline tests**:
  - `.raven/audio-tail-verify.log` exited 0 across every gate:
    - Lean proof audit of `odin/media_playback/audio_tail/proofs/Tail.lean` (18 declarations, 14 theorems, standard axioms only) and Quint check of `odin/media_playback/lifecycle.qnt`.
    - Workflow `native.py` (`AUDIO_TAIL_NATIVE_OK`): 129 checks passing in both `-o:none` and `-o:speed`, including all four required `audio tail:` labels, all pre-existing `tail:` recovery checks (`opens 21 then 0 then 9`), cancellation barrier/latched checks, rotation (`90`/`180`/`270`), VFR, scaling, padded rows, URL/corrupt rejection, and balanced native handles.
    - `audio_tail/controls.py` (`AUDIO_TAIL_CONTROLS_OK`): clean `-vet` pristine/mutant/restored builds in both modes, isolated diff modifying only the metadata duration conversion in `load_asset` while keeping `video_end` intact, distinct mutant binaries, `audio_tail_probe duration_ms=2200`, exact single anchored `FAIL: audio tail: video probe (line 746)` with `failures=1` and exit 1, native balance pass, byte-for-byte restore passing 129 checks, and all 20 metadata/truncation/timing rejection controls with originals hash-preserved.
    - `odin/media_playback/check.py` (`.raven/media-playback-check.log`, `GATE COMPLETE status=PASS exit=0`): 52/52 manifest steps at expected exit with `complete_log=true`, `failures=0`, 41 Lean theorems + 2,020 oracle vectors, 59 parent + 26 adapter Odin tests in both modes with bad-memory checks, exact `deps.py` package sets, system-only linkage (`otool -L`), 2 regression + 17 directed + 100 random Quint traces replayed in both modes with `leaks=0 bad_frees=0`, and both pre-existing negative controls (`lateEofTest` and `stale-control`) catching their mutants in both modes.

## Non-blocking note

- In `odin/media_playback/audio_tail/controls.py`, the extra exact-metadata helpers `track_timescale_field` and `mvhd_timescale_duration` assume `timescale` widens to 8 bytes on header version 1 (in ISO BMFF/QuickTime v1 `mvhd`/`mdhd`, `timescale` remains 4 bytes while `duration` widens to 8 bytes). `_versioned_duration_field` handles v0/v1 correctly, and all generated fixtures are v0 with exact timescale checks passing, so this does not affect current verification.
