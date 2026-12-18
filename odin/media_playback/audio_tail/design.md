# The video ends at one second

For a zero-origin movie with ten consecutive 100 ms video samples and
2.2 seconds of continuous PCM, a paused seek to 2200 ms must present only
video slot 9 at 900 ms, acknowledge it and end. A second seek must use the
exact endpoint learned from EOF. Both opens start at 9. Neither recovers.
This tests local software-frame playback through avfoundation.source().
It makes no claim about playing sound, synchronization to an audio device,
other codecs or arbitrary edit lists.

At 6937479, ffmpeg_audio_tail_exact_final_slot_and_cached_seek in
crates/emaki-gpui/src/kit/media/ffmpeg_extra_tests.rs creates real tracks
but explicitly loads 2200 ms. Preserve that separate error scenario in
native_smoke/tail.odin on a.mov, including its forced estimate, empty
open at 21, scan from 0, exact end and cached reopen at 9. Keep all existing
fixtures, timing, cancellation, rotation and recovery assertions. Never
override the real two-track probe or change production for this test.

## Arithmetic contract

Tail.lean uses natural counts and exact cross products on positive scales.
Slot s is before end n/d iff s*d < 10*n. Equality is EOF. These are
conditional facts about the measured inputs. Lean cannot establish what a
writer stored, what a decoder returned or whether a worker released a lease.

| Theorem | Production correspondence and observable consequence |
| --- | --- |
| media_times, track_ms | 22 blocks of 4800 frames give 105600/48000 = 11/5 seconds, strictly longer than 1000/1000. For any positive equivalent scales, avfoundation/pure.odin rat_to_ms truncates to 2200 and 1000 respectively. load_asset in provider.odin selects the first video timeRange, saves its positive duration as video_end and uses asset duration for metadata only on conversion error. probe_proc must return 1000. |
| sample_grid, video_slots | sel_push, sel_range and sel_finish use half-open intervals. Only grid point i belongs to sample i for i = 0 through 9. At reader completion end_time and sample_end use 900 + 100 ms, or the exact video end if duration is absent, then one tick if neither is usable. All give one second here. |
| audio_only | Slots 10 through 21 are inside the sound interval and outside video. Demand EOF immediately after 9 and on a fresh open at 10. No held last image may fill this interval. |
| endpoint | rich.loaded computes (duration_ms * 10 + 999) / 1000 minus one for these positive counts. rich.slot_for_ms floors 2200 * 10 / 1000 to 22 and clamps to 9 both before and after rich.stream_ended records 9. grid_ms and rich.position_ms give 900. |
| asset_estimate | Using 2200 for video produces last slot 21 and seek 21 outside video. This predicts both the old recovery case and the new negative control. Correct final pixels alone could hide the error. |

Validate finite valid epoch-zero CMTimes with positive scales before comparing
by widened integer products. Reject negative times and unexpected rounding.
The concrete counts fit the provider's strict 2^62 rational limit and the
products fit i128. Keep the provider's existing range checks. The model
omits saturation because these positive estimates fit u64.

## Construct a test-only movie

Use a separate fixture_gen entry for audio-tail.mov in the caller's fresh
directory. Reuse A's frame_spec and paint, 100 by 60, identity orientation,
opaque BGRA, H.264 without reordering. Leave write_clip and its session
ends alone. Use AVAssetWriter QuickTime, start at zero, and give video its
own explicit sample durations. Create ready image sample buffers from
painted CVPixelBuffers with matching CMVideoFormatDescription, PTS i*100/1000,
duration 100/1000 and invalid DTS. Append to the video input. Do not rely
on a pixel adaptor inferring the last duration from the movie end.

Use mono signed packed little-endian 16-bit linear PCM at 48000 Hz,
one frame per packet, two bytes per frame and packet. Create a matching
CMAudioFormatDescription from the ASBD and use a pass-through audio input
with this source format hint. Fill owned CMBlockBuffer storage with a
deterministic nonzero waveform throughout, for example alternating +4096
and -4096 every 24 frames. Use ready samples with 4800 frames per block,
one constant sample size of two bytes and one per-frame duration 1/48000,
PTS blockIndex*4800/48000. No borrowed stack storage after append.
Interleave by next PTS, servicing either ready input while preserving
per-track order. Mark each finished exactly once after its last append.
Finish the movie at 11/5 seconds without stretching video. Reject any
output whose measured end differs.

Check settings where applicable, input creation and canAddInput before
starting. Check startWriting, writer status/error around session calls,
every OSStatus, allocation, pointer, lock, stride, accessible extent,
unlock and append. Bound stalls by a monotonic deadline and check status
while polling. Bound finish completion too. Use a lifetime-safe completion
block with no borrowed local captures and require Completed without error.
Fail on stalled, failed, cancelled or unexpected states. Cancel active work
on failure, unwind resources and remove only this attempt's partial file.
Refuse existing paths. Leave a successful regular file for external inspection.

Audit typed arm64 C calls against SDK declarations, including void sends,
BOOL, NSInteger, CMItemCount, size_t, pointer outputs, CMTime by value
(24 bytes), CMTimeRange (48), CMSampleTimingInfo (duration, PTS, DTS,
72) and AudioStreamBasicDescription (40, reserved zero). Verify offsets
and alignment. Avoid duplicate foreign globals across packages. Use
bounded autorelease pools, balance retained objects and dynamic library
handles, keep block code and descriptors live through completion. Release
each Create/Copy reference once on every path, including format descriptions,
block buffers, images and samples after downstream retention. Get references
are borrowed only while their owner lives. Pair every successful lock with
one unlock. Neither fixture_gen nor the independent reader imports provider
internals. Keep framework bindings private and package dependencies unchanged.

## Independent evidence and four checks

Add exactly these check() labels once each to native_smoke and require
them in check.py check_named alongside all existing passes. Collect results
before reporting so failures still run teardown. A prerequisite failure
must never produce a dependent pass.

1. **audio tail: track durations** — Reopen the finished URL independently
   of writer state, provider and rich. Require exactly one video and one
   audio track, H.264 and PCM format descriptions, zero starts, video
   duration 1, audio and asset duration 11/5 in exact seconds. Use fresh
   AVAssetReader track outputs to decode both tracks separately. Require
   successful add/start and Completed at nil with no error. Check ten
   ready, nonempty image samples at i/10 with expected dimensions and
   accessible pixels. Verify contiguous coverage through one second,
   checking sample durations when supplied. Request signed 16-bit mono
   PCM, validate returned format and count actual frames across arbitrary
   buffer splits. Check PTS against cumulative frames, duration, byte
   length and copied PCM values including after frame 48000 through
   frame 105599. Require exactly 211200 bytes. Reject gaps, silence,
   missing payload, extra samples and early EOF. Bound loops, release
   each copied sample, cancel unfinished readers and drain pools.
   Separately, workflow native.py inspects a regular non-symlink file
   up to 32 MiB, nonempty mdat, unique vide/soun handlers, stsz counts
   (10 and positive), mdhd durations (1 and at least 11/5) and mvhd
   at least 11/5 using Fraction. Its lower bounds and sample tables
   alone cannot prove exact PCM length, content or decodability.
2. **audio tail: video probe** — Call the real source with default Output
   and require success, 100 by 60 at 10 Hz, duration_ms exactly 1000.
   Bind a fresh threaded Session to a real rich.Video row with this path.
   Pump with a deadline to Idle, require Ready at 10 Hz, duration 1000,
   position 0, estimated last 9 and last_slot_exact false. Forward probe
   and open unchanged through a counting wrapper with stable context.
   Diagnose the actual probe value on failure. Stop this case after a
   failed probe check, tear down and let main report the failure count.
3. **audio tail: final pixels** — Outside the counting wrapper, drain a
   direct provider stream from zero against A's identity table. Require
   slots 0…9, PTS 100*i, correct pixels then sticky EOF. Open at 10 and
   require immediate sticky EOF. Close both and free tokens. In the
   session require seek_ms(2200) OK, pump through Idle and acquire the
   displayed frame. Check 100 by 60 packed RGBA, slot 9, PTS 900 and
   frame_ok(PERM_R0, 9) with palette indices 9,0,3,6 and marker 2,
   tolerance 48 per RGB channel and alpha 255. Require request start and
   estimated end 9, exact_end false, last acknowledgment and Ended
   outcome last both 9, recovery_count zero and rich Ended with position
   and exact last 9. scheduler.on_ack enters Paused_Check at the estimate,
   so the next read must reach EOF. Release the acquired lease.
4. **audio tail: cached seek** — Repeat the same seek with a new request
   generation. Require exact_end true on entry to this request and repeat
   all endpoint, pixel, acknowledgment and zero-recovery checks. Cache
   refers to the exact slot, not retained decoder state. Dispose and
   join_destroy successfully before reading the worker's complete open
   log. Require exactly [9,9], counting overflow as failure. Release all
   frames even on mismatch, destroy buffer and store after join, free
   paths and specifications, and retain the global native_balance check.
   This counter covers provider handles only. Review writer and independent
   reader ownership separately. Bound pump and join waits and fail on
   timeout without destroying live worker dependencies.

## Failure controls and gates

controls.py takes one fresh output directory. For both -o:none and -o:speed
build with -vet in an isolated copy of the required Odin sources, using
fresh binaries and fixture directories for pristine, mutant and restored
runs. Require baseline exit 0, complete smoke summary, unique required
passes and acceptance of the actual file by workflow native.py inspect_movie.
Change exactly the unique duration conversion feeding metadata in load_asset
to use asset duration, preserving video_end and decode logic. Record the
diff and hashes. Require successful compilation, independent track pass,
observed 2200 instead of 1000, exactly one anchored failure line matching
`^FAIL: audio tail: video probe \(line [0-9]+\)$`, failure summary with
one failure, native balance pass and normal exit 1. No other failure,
crash, timeout, skipped prerequisite or missing output qualifies. Restore
byte-for-byte, rebuild and require the complete baseline again.

Call that same independent inspect_movie on a.mov, a truncated copy
cut inside a required atom and a structurally valid copy with just the
video mdhd duration shortened by one tick. Locate fields by atom sizes,
handler and header version. Confirm each intended rejection (timing,
truncation, timing respectively), preserve originals and recheck the good
file. Print AUDIO_TAIL_CONTROLS_OK alone only after all controls pass.

Use the workflow proof gate for Raven Lean audit and existing lifecycle
Quint check before review. After implementation require the unchanged
contract stamp, native.py in both modes, controls and the full provider
check.py including directed and random lifecycle replay and existing
negative controls. Retain complete logs, paths, modes and terminal statuses
under Raven home. A missing or incomplete run supplies no passing evidence.
Report any reproduced production defect with its fixture and observations.
No implementation or native result is claimed by this design.
