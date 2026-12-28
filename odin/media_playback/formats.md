# AVFoundation provider: formats and driver mapping

Package `odin/media_playback/avfoundation` exposes `source() -> media_playback.Source`.
It reads local files only, through the macOS AVFoundation, CoreMedia and CoreVideo
frameworks. It uses no FFmpeg, no shell command, no network and no third-party codec.

The [native checks](native_smoke/main.odin) exercise fractional frame timing,
variable frame rate seeks, orientation and cancellation. The [end seek test](native_smoke/tail.odin)
overrides only the reported duration of a one-second H.264 clip. At 10 Hz a
2.2-second estimate places the first seek at slot 21. The decoder returns EOF,
the session scans from zero to recover slot 9, and the next end seek opens
slot 9 directly. This covers an inaccurate duration without requiring an
audio track. Run `mise run verify:media-playback` for the provider suite.

The [audio tail test](native_smoke/audio_tail.odin) covers the same seek
against a real two-track movie: ten H.264 frames over one second plus 2.2
seconds of linear PCM audio. The provider must report the 1000 ms video
duration (never the asset duration), a seek to 2200 ms must end on slot 9
with no recovery, and a repeated seek must reuse the cached exact end. An
independent `AVAssetReader` pass checks both track durations, sample counts
and the decoded PCM waveform. `audio_tail/controls.py` additionally proves
the probe check fails when the provider is mutated to substitute the asset
duration, in an isolated copy, for both build modes.

Rational timestamps are bounded: inputs, reduced differences and sums, and every value compared by the
selector must satisfy `|num|, den < 2^62`, otherwise the provider returns `Overflow`.

## Choosing a decoder

The rich editor calls [attach](../editor_video/bindings.odin) once per host.
Pass a `media_playback.Source` to inject a decoder, or omit it to use
[platform.source](platform/source.odin). On macOS the [Darwin selector](platform/source_darwin.odin)
chooses AVFoundation. The default mode prefers native frames and permits an
RGBA fallback. Use `platform.source(.Software)` to require RGBA frames.

To enable other local containers, initialize the [FFmpeg fallback](../ffmpeg_source/fallback/README.md)
with the allowed media roots and inject its `mp.Source`. Use its default
software mode with `document_blocks.Config.source` or `.Prefer_Native` at
`editor_video.attach`. The source asks AVFoundation first and reports
whether `ffmpeg` or `ffprobe` is missing if it needs the second decoder.
Keep the fallback alive through all session closes.

To add an OS, provide its target-specific selector and implement the
[Source contract](source.odin), including cancellation and frame release.
Start with RGBA and a matching Gekko rendering backend. Enable native frames
only when that backend can import them and retain their backing through GPU
completion. Keep OS handles out of document data and editor commands.

`mise run verify:packages` type-checks the shared session, frame decisions and
editor decisions for Windows and Linux. Playback and rendering are currently
implemented and tested on macOS only.

## Supported input

* Self-contained, unprotected QuickTime MOV or MP4 with an AVFoundation-readable
  H.264 first video track, square pixels and an orthogonal rotation.
  Other codecs are outside the tested guarantee.
* Audio and other tracks are ignored. The first video track's duration is preferred;
  the asset duration is used only when the track duration is missing or invalid.
* The path must be absolute UTF-8, at most 4096 bytes, without NUL. Relative paths,
  URL schemes (`http://`, `file://`), `//host` network paths and `.m3u`/`.m3u8`
  playlists are rejected (`Path` or `Unsupported`). The file must exist and not be a
  directory. The asset is created with all reference restrictions
  (`AVURLAssetReferenceRestrictionsKey = 0xFFFF`) so external references are not followed.
* Protected content (`hasProtectedContent`) is `Unsupported`.

## Mapping to the driver

| Concern | Rule |
| --- | --- |
| PTS | Every sample time is a rational `value/timescale`, normalized by subtracting the track start. Flags must be valid, finite and definite; scale positive. Comparisons use exact cross multiplication. The first decoded normalized time must be exactly zero (either sign of an offset, even below 1 ms, is `Discontinuity`) on every open, including seek. Backward time is `Discontinuity`. |
| Grid | Slot `s` is the latest sample with time `<= s / rate`, held through gaps until the next sample. Equal times keep the last sample. Frame `pts_ms` is `grid_ms(slot, rate)`, so the driver's slot/PTS check always holds. |
| Rate | Nominal frame rate rounded to nearest, clamped to 1..30, 30 when absent; an explicit `Output.rate` wins. Zero or non-finite is `Metadata`. |
| Duration | Truncated to milliseconds. Estimates never manufacture decoded samples. |
| Output size | Absent: oriented natural size. Present: nearest-neighbour scale of the oriented image (`x * oriented_w / out_w`). Both or neither dimension; zero is rejected; the packed size must fit 64 MiB. |
| Rotation | `preferredTransform` (a,b,c,d) must be within 1e-5 per coefficient of identity, (0,1,-1,0), (-1,0,0,-1) or (0,-1,1,0) and is snapped; translation must be finite and is otherwise ignored (the pixel mapping is computed from the dimensions). Shear, mirroring and other scales are `Unsupported`. 90 and 270 swap width and height. |
| Channel order | The reader requests packed 32BGRA. Conversion writes opaque RGBA once per decoded sample (alpha 255). Consumers do no red/blue swap. |
| Row stride | Native rows may be padded. The adapter checks `stride >= 4w` and `(h-1)*stride + 4w <= accessible` before pointer arithmetic. Output frames are tightly packed (`stride = 4 * w`). |
| Seek | A fresh reader starts at the beginning on every open and scans linearly to the requested slot with constant storage and a cancellation check per sample, discarding earlier samples without converting them. Cost is linear in the seek position. The pixels equal sequential decode. |
| EOF | When the reader reports `completed` the final sample ends at its positive sample duration. If missing, use the exact video track end relative to its start when later than the final sample. Otherwise use one grid interval. It never extends to an audio tail. Past-the-end seek is an immediate sticky `EOF`; the driver's recovery handles it. |
| Errors | A nil sample consults reader status: completed drains covered slots, failed is `Decode`, cancelled follows the token (`Cancelled` if latched, otherwise `Decode`), unexplained nil is `Decode`. Provider text is never borrowed. |
| Cancellation | Cooperative only. A separate non-native interrupt cell (owner reference plus transferred callback reference, sticky atomic stop) is registered before the first read; `signal` publishes stop and never calls `cancelReading`, so a local read can finish after a signal and is then discarded. Only the opening thread operates on or releases the reader: close first drains the interrupt, then issues one `cancelReading` on the owner only if status is still Reading, then releases once. |
| Memory | At most four live converted buffers per stream; one held and one incoming native sample; no full-frame scratch. Frames from one sample share an immutable refcounted backing, released by the nonblocking `Frame.release`. Each probe, open, read, close and interrupt callback runs in its own autorelease pool. The interrupt cell holds no reader or stream pointer and is freed by its final reference drop. |

## Deviations

* Typed Objective-C sends cast `objc_msgSend` directly (`objc.odin`) and pools use
  `objc_autoreleasePoolPush/Pop` instead of `NS.scoped_autoreleasepool`, because the
  vendor wrappers could not be inspected from the authoring sandbox. Behaviour is the same.
  Apple Silicon only (large struct returns rely on the arm64 indirect-result ABI).
* The writer completion block is a global block literal polled through `status`.
