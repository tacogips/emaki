# gpui-port-08-gpui-media

- **planId**: `gpui-port-08-gpui-media` · **planPath**: `impl-plans/active/gpui-port-08-gpui-media.md`
- **Wave**: 1 (continuation session-995) · **dependsOn**: none pending (accepted: `gpui-port-04-gpui-kit-skeleton`). Builds on the frozen `MediaPlayback` API from `gpui-port-03-core-rich-media` as landed at 3b54ea2; plan 03 is review-only this run.
- **Design**: §3.5 Video in full: provider contract, resample-then-trim decode, `-map 0:v:0 -an`, video-stream duration, `last_slot` estimate, final-frame recovery, error/empty paths, end state, presentation clock, fallback, tests (i)–(vi). User-QA Q1 (ffmpeg runtime; default applied).

## Intent & Context
Implement `crates/emaki-gpui/src/kit/media.rs`. It contains:
- the `VideoFrameSource` provider trait,
- the default `FfmpegFrameSource`, which uses `std::process::Command` only (no unsafe, no FFI crate),
- `VideoBlockView`, a gpui entity that renders the poster and frames with controls and is reused by `DocumentViewPart` (plan 12) and `RichEditorPart` (plan 13).

The state model is `emaki_core::rich::MediaPlayback` (plan 03).

## Non-goals
- No audio. No AVFoundation/FFI. No input-side `-ss` (it would drop the frame that covers a variable-rate gap). No core edits. No new crates (`image` is already pinned by plan 04).

## Pinned contracts
- `pub struct VideoInfo { pub w: u32, pub h: u32, pub rate: u32, pub duration_ms: u64 }`
- `pub struct RgbaFrame { pub w: u32, pub h: u32, pub bytes: Vec<u8>, pub slot: u64, pub pts_ms: u64 }`
- `pub trait FrameStream: Send { fn next_frame(&mut self) -> Option<Result<RgbaFrame, MediaError>>; }`
- `pub trait VideoFrameSource: Send + Sync { fn probe(&self, src: &str) -> Result<VideoInfo, MediaError>; fn open(&self, src: &str, start_slot: u64, rate: u32, out: (u32, u32)) -> Result<Box<dyn FrameStream>, MediaError>; }`
- `pub enum MediaError { BinaryMissing(String), ProbeFailed(String), DecodeFailed { status: Option<i32>, stderr: String }, Truncated }`
- `pub struct FfmpegFrameSource { pub ffmpeg: PathBuf, pub ffprobe: PathBuf, pub output_rate: Option<u32> }`. `Default` looks the binaries up on PATH.
  - Rate: `R = output_rate.unwrap_or(clamp(round(avg_frame_rate), 1, 30))`, or 30 if unknown.
  - Probe: `ffprobe -v error -select_streams v:0 -show_entries stream=width,height,avg_frame_rate,duration:format=duration -of json <src>`, parsed by a small hand-written reader. The stream duration is preferred; the format duration is used only if the stream has none.
  - Open: `ffmpeg -nostdin -v error -i <src> -map 0:v:0 -an -vf "fps=<R>:round=up,trim=start_frame=<k>,setpts=PTS-STARTPTS,scale=<w>:<h>" -fps_mode cfr -f rawvideo -pix_fmt rgba pipe:1`.
  - `round=up` is mandatory and is used identically for playback, seek and `recover_final_frame` (design §3.5, review S3-P08-VFR-GRID). The default `near` rounding shows a later source frame in an earlier slot.
  - Frames are fixed `w*h*4` reads with `slot = k + i` and `pts_ms = slot*1000/R`.
  - A short final read → `Truncated`. A non-zero exit → `DecodeFailed`.
- `pub fn recover_final_frame(src: &dyn VideoFrameSource, path, rate, out) -> Result<Option<RgbaFrame>, MediaError>`: `open(…, 0, …)` and keep only the last complete frame.
- `pub struct VideoBlockView` (a gpui entity) with:
  - `new(element_id: u64, src: String, poster: Option<String>, source: Arc<dyn VideoFrameSource>, cx)`
  - `play`, `pause`, `seek(t_ms)`, `playback(&self) -> &MediaPlayback`
- A pure helper for the presentation clock: `pub fn present_decision(elapsed_ms: u64, frame_pts_ms: u64, origin_ms: u64, resolution_ms: u64, is_newest: bool) -> Present` with `enum Present { Show, Wait, Drop }`.

## Behaviour (must match design §3.5 exactly)
- Load: probe → `MediaPlayback::loaded(duration_ms, R)`. A probe error → `failed(reason)`, and the poster stays.
- Play, resume and seek kill the child and reopen at the slot: `position_slot` on resume; `slot_for_ms(t)` on seek. Resume is never reconstructed from milliseconds.
- During decode the state is `begin_loading()`: the previous frame or poster stays visible.
- The background task (`cx.background_spawn`) reads frames and sends them to the entity via `entity.update`. The frame is wrapped as `Arc<RenderImage>` (`RenderImage::new(vec![image::Frame::new(buf)])`) and painted with `img(ImageSource::Render(..))`.
- `presented(slot)` is called for each frame shown.
- **Clean immediate EOF** (exit 0, zero frames, k > 0) → `recover_final_frame` → present it → `stream_ended(Some(s))`. The exact `last_slot` is cached per source, so recovery runs at most once.
- Recovery finding no frame → `stream_ended(None)` (`Unavailable("no video frames")`).
- A decode error or truncation → `failed(..)`, poster shown, controls disabled.
- EOF after normal playback → `stream_ended(Some(last presented slot))`.
- Missing binaries → `Unavailable` with a reason label. Never panic.

## Patterns to imitate
- `gpui-pre-0.3.14/examples/image.rs` / `image_loading.rs` (`img`, `ImageSource`), `gif_viewer.rs` (frame updates); `std::process` usage, with `kill()` on drop of the stream handle.

## Pitfalls
- Kill and **wait** the child on seek, pause or drop. Never leave zombie processes; implement `Drop` for the stream.
- Read stderr concurrently, or redirect it to a bounded buffer, to avoid a pipe-full deadlock.
- Use integer math for slots; never floats.
- Do not hold an entity borrow inside the background task.
- `rate == 0` guard.

## Tests (input → expected)
Pure unit tests (always run):
- Argument vector construction for `k = 5`, `R = 10`.
- Choice of `R` (`25/1` → 25; `60000/1001` → 30 by the clamp; missing → 30).
- ffprobe JSON parsing: the stream duration is preferred, the format duration is the fallback.
- Slot/pts derivation; `present_decision` table cases.
- A fake `FrameStream` drives the decision tree: clean immediate EOF → recovery called; recovery finds none → Unavailable; non-zero exit → failed; truncated → failed.

Gated integration test (runs only when `EMAKI_FFMPEG_TESTS=1`; otherwise prints a diagnostic and passes). Fixtures are generated with ffmpeg from lavfi into `std::env::temp_dir()/emaki-media-<pid>`, which is removed afterwards:
- (i) VFR ffv1 `.mkv` (source frames 0, 1 and 9 of `testsrc=size=2x2:rate=10:duration=1`), with `R` forced to 10 → 10 frames, pts 0..900; frames 2–8 equal frame 1's pixels; frame 9 differs.
- (ii) `seek(500)` → slot 5, pts 500, pixels equal continuous frame 5; then 600..900, and 900 equals source frame 9. `seek(550)` → slot 5. Run through both the paused-seek path and the playing-seek path.
- (iii) CFR `seek(500)` → pts 500, then 600.
- (iv) `seek(1000)` on 1 s fixtures → slot 9, pts 900, then Ended with `position_slot == 9`.
- (v) CFR at rate 3 (2 s) with `R = 3`: present slot 1, pause, resume → first frame slot 1 (pts 333), then slot 2.
- (vi) ffv1 video 1 s + `pcm_s16le` sine 2.2 s `.mkv`, `R = 10`:
  - (a) `seek(2200)` → slot 9, Ended, `last_slot == 9` exact;
  - (b) an injected probe reporting only the container duration (estimate slot 21) → recovery reaches slot 9;
  - (c) a second `seek(2200)` → no recovery decode (count `open` calls through a wrapping source).
- (vii) Off-grid VFR (design §3.5 (vii)): ffv1 `.mkv` keeping source frames 0, 14 and 90 of `testsrc=size=16x16:rate=100:duration=1` (pts 0, 140 and 900 ms), with `R = 10`. Generate reference pixels for the 0 ms and 140 ms source frames separately (single-frame decodes). Continuous playback: slot 1 (pts 100) pixels == the 0 ms source frame, slot 2 (pts 200) pixels == the 140 ms source frame. `seek(100)` → the first frame is slot 1 with pixels equal to continuous slot 1, and the next frame equals continuous slot 2. All existing assertions (i)–(vi) stay unchanged.
- Unit test: the argument-vector test for `k = 5`, `R = 10` asserts that the filter string contains `fps=10:round=up`, for both `open` and `recover_final_frame`.

## Verification (each must exit 0)
- `mise run check-gpui`
- `mise x -- cargo nextest run -p emaki-gpui -E 'test(/kit::media/)'`
- `EMAKI_FFMPEG_TESTS=1 mise x -- cargo nextest run -p emaki-gpui -E 'test(/kit::media/)' --no-capture` (if ffmpeg is installed; log the outcome and the log path. If ffmpeg is absent, record "gated tests not run: ffmpeg missing" — do not claim them as passed).
- `mise x -- rustfmt --edition 2024 --check crates/emaki-gpui/src/kit/media.rs` → no diff (blocking).
- `mise x -- cargo clippy -p emaki-gpui --all-targets -- -D warnings` → **advisory**. It blocks only on diagnostics in `kit/media.rs`. Diagnostics in other files are recorded as sibling drift in the Progress Log and are not edited. The serial post-wave gate (overview Execution Protocol item 8) enforces the crate-wide result.

## Done criteria
- Pinned API present. Pure tests pass. Gated tests pass where ffmpeg is available, or are explicitly recorded as not run. The progress log has hashes.

## Progress Log
(worker appends here)
