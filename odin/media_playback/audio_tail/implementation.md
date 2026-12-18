# Audio-tail implementation

Implements the approved `design.md` and `proofs/Tail.lean` unchanged
(contract hashes verified against `.raven/audio-tail-contract.json`).
Production provider (`avfoundation/provider.odin`), timing policy and the
historical recovery case in `native_smoke/tail.odin` are untouched. No new
dependencies, no FFmpeg, no checked-in movies.

## Files

| File | Change |
| --- | --- |
| `fixture_gen/objc.odin` | SDK-checked arm64 bindings: `ASBD` (40 B), `CMSampleTimingInfo` (72 B), `CMVideoFormatDescriptionCreate{,ForImageBuffer}`, `CMAudioFormatDescriptionCreate`, `CMSampleBufferCreateReady{WithImageBuffer}`, `CMBlockBufferCreateWithMemoryBlock`, `CMBlockBufferReplaceDataBytes`, `CFRelease`. No duplicate foreign data globals. `init_finish_block` now balances its `dynlib.load_library` with `unload_library`. |
| `fixture_gen/writer.odin` | New `write_audio_tail`: refuses existing paths, writes video samples (explicit 100/1000 durations, invalid DTS) interleaved by PTS with 22 pass-through PCM blocks (mono signed packed LE 16-bit, 48 kHz, 4800 frames/block, 1 frame/packet, owned `CMBlockBuffer` storage filled from the deterministic ±4096-every-24-frames waveform), marks each input finished once, ends the session at 11/5 without stretching video. Every OSStatus/send is checked, stalls and finish are monotonic-deadline bounded with writer status/error polling, and failure cancels the writer and removes only this attempt's partial file. `write_clip` and its timing are unchanged. |
| `native_smoke/audio_tail.odin` | New stage called from `main` after `tail_smoke`. Independent `AVAssetReader` evidence plus the four named checks (below). |
| `native_smoke/main.odin` | One-line call to `audio_tail_smoke(dir)` before the native-balance check. |
| `check.py` | The four labels added to the native `check_named` required set. |
| `formats.md` | Paragraph describing the real two-track test next to the forced-estimate recovery test. |
| `audio_tail/controls.py` | Negative controls (below). |

## The four checks

Exactly one `check()` label each; results are collected before reporting and
a failed prerequisite suppresses dependent labels (in particular a failed
probe stops the stage after teardown, so the mutant run reports one failure).

1. `audio tail: track durations` - reopens the finished movie with a private
   `AVAssetReader` reader that shares no code with the writer or provider:
   exactly two tracks (one `vide`, one `soun`), H.264 and `lpcm` format
   descriptions, zero starts, video 1 s and audio/asset 11/5 s by exact
   rational comparison. Fresh readers decode both tracks: ten image samples
   at i/10 s with the A-pattern pixels (explicit 32BGRA output settings), and
   the full PCM stream (48000-frame PTS progression, supplied-duration
   checks, 211200 bytes, bit-exact waveform through frame 105599).
   Reader chunking is arbitrary (observed 96000- then 9600-frame buffers):
   `CMSampleTimingInfo.duration` is checked as the per-sample 1/48000,
   while `CMSampleBufferGetDuration` is the buffer duration; trailing
   zero-sample buffers (invalid PTS, no format, no data block) are
   tolerated only because they carry no payload and advance nothing —
   cumulative PTS plus the exact frame/byte totals still reject gaps,
   silence and missing payload. Both
   readers must complete with status Completed and nil error; every copied
   sample is released and unfinished readers are cancelled.
2. `audio tail: video probe` - the real provider with default output must
   report 100x60 at 10 Hz and `duration_ms == 1000` (the observed value is
   printed as `audio_tail_probe duration_ms=...` either way). A threaded
   session bound to a real `rich.Video` row behind a counting probe/open
   wrapper must reach Idle/Ready with duration 1000, position 0, estimated
   last slot 9 and `last_slot_exact == false`.
3. `audio tail: final pixels` - outside the wrapper, a direct provider
   stream from zero must yield slots 0..9 with correct pixels and sticky
   EOF, and an open at slot 10 must be immediate sticky EOF. In the session,
   `seek_ms(2200)` must enter with start/estimated end 9 and `exact_end`
   false, settle to Idle, and display slot 9 at 900 ms passing
   `frame_ok(PERM_R0, 9)`; acknowledgment and Ended outcome last are both 9,
   recovery count is zero, and the rich row is Ended at position 9 with an
   exact last slot.
4. `audio tail: cached seek` - the same seek repeated enters with
   `exact_end == true` and repeats the endpoint/pixel/zero-recovery checks.
   The session is disposed and joined before the wrapper's open log is read:
   exactly `[9, 9]`, with overflow counting as failure. Buffer and store are
   destroyed only after a successful join.

## Controls (`audio_tail/controls.py`)

Takes one fresh output directory. For `-o:none` (`-vet -debug`) and
`-o:speed` (`-vet`) it copies the required Odin sources into the output
directory (resolving the pinned odin binary absolutely, since the mise shim
does not resolve outside the checkout), then per mode: pristine build/run,
mutant build/run, byte-for-byte restore and build/run. The mutant replaces
exactly the `\tms, merr := rat_to_ms(dur)` line in `load_asset` so metadata
duration comes from the asset while `meta.video_end` and decoding are
preserved; diffs and SHA-256 hashes of pristine/mutant sources and binaries
are recorded in `controls-facts.json` and per-mode `mutant.patch` files.
The mutant must compile cleanly, still pass the independent track check and
`inspect_movie`, print `audio_tail_probe duration_ms=2200`, produce exactly
one anchored failure line `^FAIL: audio tail: video probe (line N)$`,
`failures=1`, the native-balance PASS, and exit 1. It also requires
`inspect_movie` to reject `a.mov` (timing), a copy truncated inside `moov`
(truncation) and a copy with the video `mdhd` duration decremented one tick,
located by atom walking (timing), with originals hash-preserved and the good
file re-accepted. `AUDIO_TAIL_CONTROLS_OK` is printed alone only at the end.

## Verification performed in this sandbox

- `odin build native_smoke` with `-vet` in both modes: clean. The mutant
  (isolated copy, both modes, `-vet`): clean; pristine isolated builds: clean.
- Parent Odin tests with the Lean oracle vectors: 59 tests pass in both
  modes, `VECTORS OK rows=2020 unique=2020`.
- Adapter Odin tests: 25 of 26 pass in both modes. The remaining
  `test_decoder_failure_recovery` generates its fixture through the existing
  H.264 writer, which this sandbox denies (see below); it fails identically
  on the unmodified baseline.
- Atom-walk/rejection helpers exercised against a synthetic two-track movie
  built in Python: good file accepted with vide 1 s/10 and soun 11/5/105600,
  one-tick-shortened video `mdhd` rejected as timing, video-only rejected as
  timing, `moov`-truncated copy rejected as truncation.
- Audio API semantics probed with an equivalent Swift pass-through writer in
  the sandbox: ASBD 40 B/align 8, `lpcm` flags 0xc, owned nil-memory
  `CMBlockBuffer` allocation, 4800-sample ready buffers with one timing and
  one size entry, and an 11/5 s / 105600-sample audio track all behave as
  the Odin writer assumes.
- `controls.py` was run end-to-end here and fails closed at the pristine
  baseline for the sandbox reason below, without printing the OK line.
- Retry after the first verifier run (`audio tail: track durations`
  failed on `audio timing duration` and `audio marker or empty sample`):
  an independent Swift `AVAssetReader` probe of the verifier-generated
  movie showed buffers of 96000 and 9600 samples whose timing-info
  duration is the per-sample 1/48000, followed by zero-sample buffers
  with invalid PTS, no format description and no data block. The audio
  checks now assert exactly that semantics (above). Re-running the fixed
  Odin decode stages against that same movie in an isolated copy (both
  modes, `-vet`) passes the audio decoding with no audio diagnostics;
  the only remaining sandbox failures are the VideoToolbox ones below
  (`video reader start`, final pixels), which passed in the verifier run.

Sandbox limitation: seatbelt denies the VideoToolbox encoder XPC/IOSurface
bridged-keys path (`kIOSurfaceMethodSetCoreVideoBridgedKeys failed`,
underlying OSStatus -12903, AVFoundation -11800). This affects the
pre-existing `write_clip` baseline exactly as much as the new writer
(verified with Swift and with the unmodified tree), so the full native
smoke, `controls.py` and `check.py` gates - which generate H.264 fixtures -
must be (and by workflow design are) run by the unsandboxed verifier. No
passing native result is claimed from this sandbox.

## Review fixes (second implement pass)

Addressing `review.md` findings without touching `design.md` or proofs:
`tests.md` machine-specific and scratch-script paths removed;
`audio_tail.odin` folds `init_ok` into `probe_ok`, returns early after a
failed track-durations check, uses `i128` cross-products with
`t.value >= 0` in `at_time_eq`, treats only invalid/absent times as
unsupplied in `at_time_supplied` (valid zero/negative durations fail;
timing PTS is checked by exact equality including 0), asserts the cached
seek's request generation strictly advances, and frees `at_path` on paths
where the session is not live or has been joined; `writer.odin` sets
`started` only after `startWriting` succeeds, checks writer failure after
`endSessionAtSourceTime:`, and fails finish immediately on any status
other than Writing/Completed; void selectors (`addInput:`,
`cancelWriting`, `markAsFinished`, `finishWritingWithCompletionHandler:`,
`setObject:forKey:`, `addOutput:`, `cancelReading`) now dispatch through
dedicated void `objc_msgSend` casts in both `fixture_gen/objc.odin` and
`native_smoke/audio_tail.odin`.

## Limitations

Per the design: local software-frame playback of one zero-origin QuickTime
movie only. No claim about playing sound, synchronizing to an audio device,
other codecs, or arbitrary edit lists. PCM validation is exact for this
fixture (mono signed 16-bit 48 kHz); the workflow `inspect_movie` alone
proves only timing/sample-table lower bounds.
