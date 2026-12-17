# Editor Video Design Review

## Verdict

**APPROVED** (`approved: true`).

Independent verification of the revised [design.md](design.md) against `.riela/workflows/editor-video/README.md`, `.riela/workflows/editor-video/verify.py`, Rust commit `6937479` (`crates/emaki-gpui/src/kit/rich_editor/blocks.rs`, `crates/emaki-gpui/src/kit/media/view.rs`), and the production Odin sources (`odin/rich_editor`, `odin/rich_paint`, `odin/media_playback`, `odin/video_source`, `odin/rich`, `odin/rich_commands`, `vendor/gekko`) confirms that all five prior blocking findings and all five high-priority clarifications are resolved cleanly, with no unsafe, incomplete, contradictory, or untestable specifications remaining.

---

## Verification of Prior Blocking Findings

1. **Separate layout invalidation vs. visual-only media damage (`design.md:46-48`):**
   - Verified against `odin/rich_editor/panel.odin:274-283, 345-382`, `odin/rich_editor/layout.odin:120-169`, `odin/rich_editor/dispatch.odin:143-168`, and `odin/rich_editor/editor.qnt:95, 326-387`.
   - Splitting `layout_gen` (`live_inputs.content_key`, `built_gen`, `is_current`) from `p.generation` (damage, `encode_frame`, `frame_finished`) eliminates both the headless pump deadlock and per-frame CoreText re-layout while preserving `generation_ok` coverage (`layout_gen <= generation`) and `editor.qnt` / `frame_finished` invariants.
   - Carrying a separate `media_changed` bit out of `pointer_down` (applying normal `bump` for ordinary editor edits or visual-only damage once for `media_changed`, then setting `r.redraw`), continuing to pump retained sessions against synchronously rechecked document identity between invalidation and rebuild, running pending reconcile on `is_current` fast paths (`layout`, `ensure_layout`, pre-`prepare_locked`, and drain completion), and dropping demand on unsuccessful `build_locked` / invalid viewport / empty clip close all prior liveness and consistency gaps.

2. **Window timer and display-request gating (`design.md:50-51`):**
   - Verified against `odin/rich_editor/window.odin:193-219, 295-304, 454-529, 582-610` and `vendor/gekko/window/backend.odin:467-471` (`ak_display` asynchronously calls `setNeedsDisplay:YES`, so holding `h.busy` across `service_tick` cannot trigger a synchronous nested draw).
   - Clearing obsolete `frames.deferred` when `!vp_valid`, gating display requests on `vp_valid` and spare capacity (`occupied < SLOT_COUNT`), guarding `service_tick` on `h.panel.busy != 0 || h.bridge.in_delivery`, coalescing `settle` / `after_native` / `host_resize` through the same gate, and invoking `timer_ensure` at exit from `settle`, `after_native`, and all `host_draw` paths (without arming on failure or closing) eliminates the clipped display-request loop and backpressure starvation.

3. **Complete five-state slot lifecycle and retry semantics (`design.md:26-38, 93`):**
   - Verified against `odin/media_playback/session.odin:295-379, 615-703, 989-1115` and `odin/video_source/bridge.odin:55-81`.
   - The state table over `{Free, Starting, Live, Failed, Draining}` explicitly specifies `Starting` as strictly synchronous guarded setup (entering `Live` in `.Probing` on `mp.bind` success or `Failed` on setup failure), transitions runtime `.Unavailable` (`Probe` error, `Finish(.Failed)`, empty stream) from `Live` to `Failed` with immediate `mp.dispose` and resource draining, rejects explicit slot retry with `Busy` while cleanup debt exists (moving `Failed -> Draining -> Free` once clean, treating a retained poster as non-debt until cancelled), and separates `Live`-only bridge retry (`vs.init`) from `Failed`-only slot retry.

4. **Ordered encode hook, `Placement_Token` capture lifecycle, single fallback provider, and `Media_Request` mismatch handling (`design.md:55, 67-73`):**
   - Verified against `odin/rich_editor/draw.odin:17-59`, `odin/rich_editor/frame.odin:13-58`, `odin/rich_paint/plan.odin:533-620`, `odin/rich_paint/encode.odin:66-92`, and `odin/rich_editor/window.odin:502-512`.
   - `media: rp.Media_Provider` passed to `rich_editor.encode_frame` (`Client.media` in `host_draw`) is the sole fallback provider; public `prepare` keeps its raw contract while `encode_frame` holds `p.busy` continuously across `prepare_locked` and `rp.encode_panel` using a guarded encode context in stable panel storage cleared on every exit.
   - Transient `Media_Request` / target-dimension mismatches suppress that video draw and token, clear its staged placement, and return `true` without poisoning the frame, while structural planner errors and real callback failures stay fatal.
   - Offscreen `encode_capture` / `finish_capture(host, serial, frame, success)` / `placement(host, id)` cleanly specifies single-batch pending staging (only for confirmed `Live` with nonempty content coverage and valid current decoded stamp), sibling-failure rollback, exact `rp.Frame_Handle` binding, uncertain-execution pinning, promotion only on confirmed success, revalidation on retrieval, and immutable per-receipt placement tracking.

5. **CPU-only poster rendering and teardown ordering (`design.md:42, 69, 95`):**
   - Verified against `vendor/gekko/metal/renderer.odin:284-319` (`gpu.emit_quads` copies inline `Quad_Constants` vertex bytes per batch; no caller GPU resource or renderer pin survives the call) and `odin/rich_editor/window.odin:531-576`.
   - Restricting editor-pass poster rendering to bounded CPU-side precomputed cells (`<= 1024x1024` RGBA8 source, `<= 32x32` cells) emitted via `gpu.emit_quads` guarantees safe CPU release even while editor frames remain in flight.
   - Notifying the delegate at `host_close` entry before `frames_close` and timer shutdown, preserving `h.leaked` and `.GPU` on `CLOSE_WAIT_NS` timeout, and keeping the independent region renderer outside the window lifetime are sound.

---

## Verification of High-Priority Clarifications & Core Requirements

- **Controls, disabled clicks, and modifier predicate (`design.md:57-63`):** Reverse paint order stopping at the first covering sibling, consumption of all recognized control clicks (including disabled, unsupported, excess, and rejected commands) with `p.dragging = false` and untouched selection/composition/history, Caps_Lock ignored (`ev.mods & {.Shift, .Control, .Option, .Command} == {}`), Rust `6937479` parity for pause-during-loading (`resume_state == .Playing`) and `u128` seek quantization (`1_000_000` divisor).
- **Strict local-path policy (`design.md:20`):** Matches `odin/media_playback/avfoundation/pure.odin:278-305` (`1..4096` UTF-8 bytes, no NUL, single leading `/`, no `//`, no `://`, ASCII case-insensitive `.m3u`/`.m3u8` excluded on `src`), applied to present nonempty `poster` with strict element disablement; distinct absent vs. present-empty poster keys matching `odin/rich/rich.odin:377-380`.
- **Guarded `load_json` panel entry (`design.md:15`):** Verified against `odin/rich_commands/persist.odin:92-140`; rejects composition, active adapters, busy, closed, `p.input_dead`, and counter exhaustion; revokes all old identities even on byte-identical reload; resets `p.reveal`, `p.dragging`, `p.has_pref`, `p.scroll_y`, and advances both `layout_gen` and `generation` so `rc.revision` resetting to `0` cannot alias an earlier layout.
- **`mp.join_ready` and regression preservation (`design.md:93`):** Verified against `odin/media_playback/session.odin:322-379`, `odin/media_playback/worker.odin:11-59`, and `odin/media_playback/check.py:305-330, 441-463, 633-709`. Non-blocking, non-mutating owner check (`disposed && !consumer_held`, manual `svc_busy == 0 && !active`, threaded `thread.is_done` for non-nil worker and canceller) uses only existing imports and preserves `static_audit`, exact `deps.py` directory sets, `STALE_OLD`, and `OLD`.
- **Independent region handoff, `pb.Region` math, and retirement (`design.md:77-91`):** Verified against `vendor/gekko/metal/geometry.odin:54-64`, `vendor/gekko/pixel_buffer/decisions/region.odin:13-39`, `odin/video_source/bridge.odin:180-292`, `odin/video_source/decisions/decisions.odin:22-83`, and `vendor/gekko/gputest/{command,fixture}.odin`. Unclamped content-edge conversion, separate content/clip clipping, value handoff handles, vacant tombstone `.Duplicate` vs. `.Stale` ordering, and full failure/retirement matrix are exact.
- **Scope, deferred work, and acceptance gates (`design.md:7, 11, 99-106`):** Clearly states that decoded video pixels inside the editor's active pass remain deferred, respects package boundaries and pinned Gekko APIs with no raw Metal or app-specific logic, expands Lean theorems to discharge all four `pb.plan_region` `.Overflow` guards, and matches `.riela/workflows/editor-video/README.md` and `.riela/workflows/editor-video/verify.py` (`.raven/raven`, Quint Rust backend seeds `17/83/211`, isolated mutants with restored controls, `EMAKI_EDITOR_VIDEO_EVIDENCE`, atomic `manifest.json` with exact 10 stage keys, and unchanged `mise run verify:video-region ::: test:rich-editor`).

---

## Implementation Notes (Non-Blocking)

- When `service_tick` observes `fresh_media_damage && vp_valid && occupied >= SLOT_COUNT`, set `h.frames.deferred = true` so capacity return wakes on the first freed slot (`occupied` dropping from `2` to `1`) rather than waiting for `occupied == 0`.
- Keep `#+test` directives on any new `*_test.odin` files under `odin/media_playback`, `odin/rich_editor`, `odin/rich_paint`, or `odin/editor_video` so `deps.py --forbid-tests-under odin` remains clean, and preserve existing `rich_editor.encode_frame` invalid-argument return precedence for existing `rich_editor` tests.
