# Video Source Design Review

## Verdict

**APPROVED** (`approved: true`).

The revised [design.md](design.md) resolves all six blocking findings from the prior review and satisfies every architectural, safety, formal-verification, testing, performance, and manifest requirement in [.riela/workflows/video-source/README.md](../../.riela/workflows/video-source/README.md).

---

## Resolution of Prior Blocking Findings

1. **Software fallback `CVPixelBufferCreateWithBytes` callback & scratch accounting (`design.md:94-96`):**
   - Resolved via a two-reference atomic C-heap control block (`{base, size_bytes, released, refs = 2}`) allocated via `libc.malloc` before the pixel buffer, with a context-free `finish_once` shared between the `proc "c"` release callback and creator nil-out cleanup.
   - Handles normal ownership transfer (`out != nil`), failure with owned `out` (`CFRelease(out)` delegates `finish_once` to the callback), inline callback before nil-out return, nil-out return without callback, and anomalous `rc == 0 && out == nil`, keeping the control block alive across inline callbacks and freeing each allocation exactly once. The required CoreVideo callback lifetime assumption is explicitly documented and scheduled for direct testing.
2. **Package boundaries & external visibility (`design.md:15-19, 170`):**
   - Pure bridge transitions and receipt gates are placed in an import-free `odin/video_source/decisions` subpackage imported directly by production `odin/video_source`, `odin/video_source/replay`, and `odin/video_source/vectors`, matching `vendor/gekko/pixel_buffer/decisions` and `.agents/skills/odin-package-design/SKILL.md`.
   - `odin/media_playback` remains strictly platform-neutral (`Frame`/`Native_Image`/`Display_Stamp`/`Fallback_Reason`/`validate_payload`/`session_id`/`display_current`, compatible with `media_playback/check.py` `static_audit` and exact `deps.py` directory sets).
   - AVFoundation-specific routing (`Output_Mode`, `classify(Route_Input) -> Route_Plan`, FourCC, extended margins, opacity evidence, IOSurface) stays in `odin/media_playback/avfoundation/pure.odin`. `avfoundation` and `video_source` do not import each other; `gputest` and `fixture_gen` are restricted to test executables.
3. **`Bridge` / `pb.Pool` synchronization, diagnostics, and error contracts (`design.md:23-58, 102-111`):**
   - `Bridge` uses exactly `{Vacant, Ready, Bound}`, keeping `Bound` across `.Pending` polls and delegating `NotEnqueued` vs `Submitted` enforcement on `discarded` to `pb.cancel` (preserving debt on `.Phase`), matching `vendor/gekko/pixel_buffer/decisions/decisions.odin:433-469`.
   - `Frame_Info`, `Fallback_Reason`, `backing_serial`, `emission_id`, `Result.phase`, `Result.cleanup`, and process-wide `COUNTERS` / `counters()` / `reset_counters()` / `event_at()` APIs in both `avfoundation` and `video_source` cleanly support zero-copy verification, repeated-sample tracking, and combined CV peak storage accounting without hidden hooks.
   - Preflight precedence in `encode` (steps 1–4), `Ready` cleanup-retry reporting (`phase == .Ready` + `cleanup != .Ok`), receipt validation precedence and exact `pb.Status` codes (`.Owner`, `.Stale`, `.Duplicate`, `.Phase`, checking `stamp`/`route` before calling the pool), and `current` eligibility (`Bound` + `mp.display_current`) are unambiguous.
4. **Session identity, read-only freshness queries, and `verify:media-playback` compatibility (`design.md:45, 52, 56, 62-70`):**
   - Process-wide atomic monotonic `session_id: u64` (0 reserved, `.Overflow` at exhaustion) prevents address-reuse ABA across destroy/reinit and is verified on every bridge operation without blocking `discarded`, `poll` retirement, or `destroy`.
   - `mp.display_current` is strictly read-only (returns `false` on `!row_valid` without detaching or mutating session state), while `acquire_frame` validates `row_valid` when bound and detaches on mismatch.
   - `sl.orig.stamp` is cleared in `lease_adopt_locked`; `sl.orig.stamp`, `impl.display_stamp`, `impl.display_valid`, `impl.display`, and `shown_slot` update atomically under `impl.mu` in `apply_show`; `commit_job` synchronously invalidates `display_valid` and zeroes `display_stamp` while preserving historical `display`/`shown_slot` for pause, step, snapshot, and existing `media_playback` Quint lease invariants.
   - The exact `STALE_OLD` substring in `odin/media_playback/session.odin:886` is preserved verbatim and new freshness tests are placed in `odin/video_source`, keeping `media_playback/check.py` `stale_control` intact.
5. **CoreVideo active-rectangle safety, AVC opacity evidence, Darwin globals, and padded-width acceptance (`design.md:74-86, 120, 154`):**
   - Checked `u128` extended-pixel arithmetic (`W`, `H`, `4W`, `pitch`, `data_size` <= signed `int`, `pitch >= 4W`, `offset <= data_size`, `mp.native_layout(w, h, pitch, data_size - offset)`) eliminates the OOB slice hazard in `avfoundation/provider.odin:367` by slicing strictly `base[:int(span)]`, and is covered by both `Verified.lean` and `Oracle.lean`.
   - All six framework symbols (`kCVPixelBufferIOSurfacePropertiesKey`, `kCVPixelBufferMetalCompatibilityKey`, `AVMediaCharacteristicContainsAlphaChannel`, `kCMFormatDescriptionExtension_Depth`, `kCMFormatDescriptionExtension_AlphaChannelMode`, `kCMFormatDescriptionExtension_ContainsAlphaChannel`) and CoreMedia functions (`CMFormatDescriptionGetMediaType`, `CMFormatDescriptionGetMediaSubType`, `CMFormatDescriptionGetExtensions`) were independently verified against the macOS SDK headers. Using `nsbool(true)` and `dynlib` symbol resolution avoids Odin's `.1` duplicate foreign-global bug, and `CVPixelBufferGetExtendedPixels(buf, &left, &right, &top, &bottom)` matches `CVPixelBuffer.h:618-623`.
   - The `318×192` padded-width clip (plus `318×192 -> 160×96` transform fallback) is concretely specified separately from the mandatory `320×192` upright `.Direct` acceptance run.
6. **Fault-injection seams and Mutation 4 (`design.md:135-150`):**
   - Fault seams are cleanly partitioned between `avfoundation`, `video_source`, real public `pb` error triggers (including `gt.make_diagnostic_pass`/`gt.diagnostic_target` for `.Target` and a second fixture for `.Device`), and host `gt` harness cases, without touching private `gputest`/`pb` fault plans.
   - Mutation 4 targets the real production helper `avfoundation.backing_emit_add(refs: ^int)` (`intrinsics.atomic_add(refs, 1)` -> `intrinsics.atomic_add(refs, 0)`), verifying `refs: expected 2, actual 1` on emission 1 safely without crashing or leaking.

---

## Independent Assessment of Proof Plan, Feasibility, and Performance

- **Lean & vectors (`design.md:114-120`):** `Verified.lean` and `Oracle.lean` cover classification equivalence, extended-pixel `u128` bounds, slice-relative and full-buffer indexing safety, packed scratch limits, direct CPU-work exclusion, reference-balance transitions, and bridge retirement/publication safety, with `.raven/raven lean prove`, pinned Lean 4.36.0 `.olean` elaboration, strict axiom allowlisting (`propext`, `Classical.choice`, `Quot.sound`), and keyed cross-process comparison against separately compiled Odin production helpers in debug and speed builds.
- **Quint & replay (`design.md:122-131`):** `lifecycle.qnt` models `Vacant`/`Ready`/`Bound` with separate external command submission state, repeated emissions, stale delivery, `Ready` cleanup retry, forged stamps/routes, session reuse, and disposal with `Busy` join; pinned Quint 0.35.0 with the cached Rust evaluator and recorded seeds (`69374795`, `69374796`) replays through real `mp.session_init_manual` calls, production backing ref helpers, and `video_source/decisions` without feeding expected outputs back into production.
- **Native hardware acceptance, performance, and manifest (`design.md:152-172`):** Real AVFoundation fixtures (`320×192` upright Direct, `318×192` padded, rotations 90°/180°/270°, nonuniform resize, repeated samples, pause/play, seek, rapid rebind A→B→A, held frame across disposal, `MTL_DEBUG_LAYER=1` debug device/command class check, call-site zero-copy counter verification, and paired 1280×720 warmed speed benchmarks reporting latency distributions, logical/CV/scratch peaks, and `gt.memory` observations) match every requirement of `README.md`, including the exact `RIELA_VIDEO_EVIDENCE` `manifest.json` schema and ten required stage keys.

---

## Non-Blocking Implementation Notes

- **Gekko import paths:** Prefer `../../vendor/gekko/gpu` and `../../vendor/gekko/pixel_buffer` (matching `odin/sprite_cache` and `odin/drawing_view`) over `../gekko/...` so isolated mutation copies under `.raven` do not depend on recreating the `odin/gekko` symlink.
- **Default `VIDEO_SOURCE_COUNTERS=false` in `verify:media-playback`:** Because `odin/media_playback/check.py` runs `odin test odin/media_playback/avfoundation` with `-vet` and default `VIDEO_SOURCE_COUNTERS=false`, keep counter-enabled assertions in `odin/video_source` tests (or gated under `when COUNTERS`) so `verify:media-playback` stays green in both `-o:none` and `-o:speed`.
