# Independent Design Review: `odin/video_host`

## Verdict

**REJECTED (`approved: false`).**

Independently reviewed `odin/video_host/design.md`, `odin/video_host/proofs/VideoHost.lean`, `odin/video_host/host.qnt`, and `odin/video_host/dependency.md` against:
- `.riela/workflows/video-host/README.md` and `verify.py`
- `odin/rich_editor/{window,panel,draw,frame,lifecycle,layout,dispatch,reading_session,reading,native}.odin` and all `rich_editor.Client` / `run_window` call sites across `odin/` and `tests/`
- `odin/editor_video/{design.md,bindings,paint,region,capture,visual,placement,press,poster}.odin`
- `odin/media_playback/session.odin` (`apply_probe`, `apply_show`, `apply_finish`)
- `odin/video_pass/{design.md,implementation.md,composer,walk,decisions/disposition}.odin`, `odin/video_pass/editor/{binding,movie,movie_test}.odin`, `odin/rich_paint/{types,ordered,ownership}.odin`, and `odin/video_source/pass.odin`
- `vendor/gekko/window/{design.md,session,appkit,types}.odin` and `vendor/gekko/window/retirement/design.md` (pinned `vendor/gekko` commit `f176a3d`)
- Pinned toolchain: Odin `dev-2026-12-nightly:709b1cf`, Quint `0.35.0`, `.raven/raven` (`raven-cli 1`), Raven Lean axiom audit (`.raven/video-host-prove.log`: 178 declarations, 76 theorems, only `propext`/`Classical.choice`/`Quot.sound`), `quint test odin/video_host/host.qnt` (8/8 passing), and `quint run --backend rust --init init --step step --invariant safe --seed 12345 --max-samples 100 --n-traces 100 --max-steps 60` (0 violations; 98/100 traces `begin`, 97 `authorize`, 90 `submit`, 93 `success`, 58 `failure`, 92 `discard`, 95 `drained`, 80 `publication`, 91 `multi_release`, 46 `fault`, 18 `quarantine`/`pinned`, 40 `close`, 40 `edit`, 38 `seek`, 38 `resize`, plus rejections on every op).

---

## Status of Prior Review Findings and Proof Artifacts

- **`proofs/VideoHost.lean` (verified clean, non-blocking):** Imports `Std.Tactic` only, zero `sorry` or extra axioms, and proves `stale_ignored`, `release_contract`, `publication_contract`, `no_publication`, `exclusive`, `once`, `recording_excludes_submission`, `drain_contract`, and `publish_once`. Matches `design.md:82,88-90`.
- **`host.qnt` (verified clean, non-blocking):** Reachability starvation is resolved, mid-flight `fault` preserves `s.veto`, permanent `quarantine` (`pinned`) is modeled, all 8 directed `run` tests pass, and 100-trace × 60-step seed-12345 simulation exercises every phase (0–7), every transition, and rejections on every op with 0 invariant violations.
- **Prior `editor_video` loan scope, `walk.odin` empty-content/unsupported-poster handling, `binding.odin` error mapping, `Host_Slot` ordered phase tracking, `Up_Item` delegate tracking, `display_wake` preservation, `surface_epoch` ticket fields, and `run_window_impl` quarantine adapter-pin preservation:** All verified consistent against the real source files.

Three blocking findings remain in `design.md`.

---

## Blocking Findings

### 1. Supervised native-window smoke (`design.md:11,18,20,99`) and offscreen consumer (`design.md:14,98`) cannot start playback or pump `editor_video` under the specified public API

Independent verification against `odin/media_playback/session.odin` and `odin/editor_video/` shows:
1. **Probe produces zero decoded frames:** `odin/media_playback/session.odin:1012-1047` (`apply_probe`) transitions playback to `.Ready` at slot 0 (`rich.loaded` + `rich.seek(p, 0)`, `phase = .Idle`) without calling `set_display` or setting `display_changed`. Decoded display frames are produced **only** by `apply_show` (`session.odin:1062-1071`) after `mp.play` or `mp.seek_ms`.
2. **Only `press.odin` triggers `mp.play`/`mp.seek_ms` in `editor_video`:** In `odin/editor_video/`, `mp.play` and `mp.seek_ms` are invoked exclusively from `odin/editor_video/press.odin:45,49` via `re.dispatch(panel, Event{kind=.Down, ...})` when `panel.focused` is true and the resident is `.Ready`/`.Paused`/`.Ended`.
3. **Supervised `run_window` smoke is deadlocked at zero decoded stamps (`design.md:11,18,20,99`):**
   - `video_host.run_window` blocks the main thread until close.
   - `editor_video.Host` is private inside `video_host.Host` (`design.md:11`), and no `video_host.service(h)` exists before `run_window`, so Probe cannot even be pumped before `run_window`.
   - During `run_window`, the only caller hook on `service_tick` is `service(user) -> bool`, which `design.md:20` explicitly **forbids** from calling panel dispatch, window controls, or mutation ("The user may read last_frame (copy, revalidated) and return a close decision. Forbid panel dispatch, direct window controls, recursive service, run, shutdown or mutation from this callback"). Global input injection is likewise banned (`vendor/gekko/window/design.md:86`).
   - Consequently, the supervised smoke has no legal path to invoke play or seek and will never observe even one decoded frame, making `design.md:99` ("two distinct successful decoded stamps and a bounded close request") unreachable.
4. **Same-tick publication invalidation and unguarded `re.dispatch` in `service_tick` (`design.md:20`):**
   - `design.md:20` orders `service_tick` as `disposition -> pending resample -> media service -> service callback -> display wake`. When `media service` (`editor_video.turn` -> `mp.pump`) delivers a new `Show` and calls `visual_damage(p)` in the same tick that `disposition` retired and published the previous frame, `panel.generation` advances (and `mp.display_current` for the prior stamp becomes false) before the `service` callback runs, so `last_frame(h)` live revalidation immediately vetoes the just-published stamp.
   - `design.md:20` holds `rich_editor.Host.busy` across `service` and states "Forbid panel dispatch", but `odin/rich_editor/dispatch.odin:46` (`dispatch`), `layout.odin:44,125`, `frame.odin:20`, and `panel.odin:238,257,268` check `p.busy != 0`, not `Host.busy`. Without `p.busy += 1` around the callback (while letting read-only `last_frame` revalidate safely), `re.dispatch` is not mechanically rejected during `service`.
5. **Offscreen consumer missing `service` and `reconcile_demand` (`design.md:11,14,98`):**
   - Because `video_host.Host` keeps `editor_video.Host` private (`design.md:11`), an external `consumer/main.odin` cannot call `re.service_media(panel, &ev_host)` or `re.reconcile_media(panel, &ev_host)` directly.
   - `design.md:14` exposes only `(bind painter/renderer, encode, authorize, observe, shutdown)` on the offscreen driver API, omitting both `service(h)` (required to pump Probe, Play, Seek, Show, and resident drain) and `reconcile_demand(h)`.

**Required resolution:**
- Expose `service(h) -> re.Error` (delegating to `re.service_media` on the private `editor_video.Host`, refused while a window run is active or closing) and `reconcile_demand(h) -> re.Error` on the offscreen/public boundary so external `consumer/main.odin` can drive playback and draining without exposing `editor_video.Host`.
- Specify a safe, non-reentrant mechanism for the supervised `run_window` smoke to trigger normal playback/seek through the production `dispatch`/`settle` path (for example, returning a narrow value action from `service` — continue, request close, or one bounded panel `re.Event` / control action executed by the adapter *after* the callback returns and `p.busy` drops, with liveness/stop/failure rechecked), specify `p.busy` gating during the `service` callback itself, and prevent same-tick `mp.pump` advancement from erasing a freshly published stamp before the `service` callback can observe it (e.g., invoke `service` after disposition and pending resample, before `service_media` pumps the next `Show`, or document exact tick-boundary observation).

---

### 2. Missing `h.busy || w.in_draw` reentrancy guards on `key_equivalent` and `run_action` (`act_*`) and missing `read_key`/ordered-client exclusion in `odin/rich_editor/window.odin` (`design.md:11,13,24,51`)

1. **`key_equivalent` and `run_action` omitted from `design.md:24`:**
   - In `odin/rich_editor/window.odin:1365-1371`, `install_class` installs `performKeyEquivalent:` (`key_equivalent`, lines `1242-1274`) and `copy:`/`cut:`/`paste:`/`selectAll:`/`undo:`/`redo:` (`act_*` -> `run_action`, lines `1278-1326`) on the `Text_Client` view class alongside `wrap_*`.
   - Both `key_equivalent` (`window.odin:1248`) and `run_action` (`window.odin:1284`) check only `h.failed` and `h.bridge.in_delivery`, then call `resample(h)`, `dispatch(h.panel, ...)`, and `settle(h, r)`.
   - `design.md:24` lists `host_pointer`, `host_scroll`, and `wrap_key_down`, `wrap_do_command`, `wrap_cancel`, `wrap_insert`, `wrap_mark`, `wrap_unmark`, omitting `key_equivalent` and `run_action`. During the `window_frame_cycle` post-`host_draw` handoff (`w.in_draw == true`, `h.busy == false`, `vendor/gekko/window/session.odin:505-543`) or during `h.busy == true`, Command shortcuts (such as Cmd+Z undo or Cmd+V paste) or Edit menu actions would mutate the panel, advance generations, revoke `editor_video` residents, and call `settle`/`request_display` mid-handoff—violating `design.md:51`.
2. **Direct `rich_editor.run_window` with ordered `Client` + non-nil `read_key` (`window.odin:110-154`):**
   - `design.md:11` exposes `video_host.client(h, base)` returning an ordered `rich_editor.Client`, and notes that `run_reading_session` rejects `p.media_attached`. However, `rich_editor.run_window(p, config, client, read_key)` also accepts an optional `read_key != nil` (switching to `.Normal` key mode and `host_read_key`). `run_window_impl` should explicitly reject an ordered delegate combined with `read_key != nil || sess != nil` before allocation or pinning.

**Required resolution:**
- Add `key_equivalent` and `run_action` (`act_copy`, `act_cut`, `act_paste`, `act_select_all`, `act_undo`, `act_redo`) to the ordered `h.busy || (h.win != nil && h.win.in_draw)` suppression rule in `design.md:24` (returning `false` / suppressing without touching `panel`, `resample`, `dispatch`, `settle`, or superclass dispatch for owned views while busy or in draw).
- Specify in `design.md:13` that `rich_editor.run_window_impl` rejects any ordered `Client` delegate combined with `read_key != nil` or `sess != nil`.

---

### 3. Unreconciled `odin/video_host/dependency.md` and pinned `vendor/gekko/window/retirement/design.md` (`f176a3d`) contract (`design.md:5,76` vs `README.md:35-37` and `dependency.md:1-13`)

Commit `505e4fe` updated `vendor/gekko` to `f176a3d` (which adds `vendor/gekko/window/retirement/design.md`) and committed `odin/video_host/dependency.md`, which explicitly states:
- *"The Gekko integration pin includes the proposed retained window contract (`vendor/gekko/window/retirement/design.md`). Review candidate signatures, including `disposition`, `reconcile`, `release` and `retirement_progress` against the Emaki owner. Record any additional missing capability before the framework API is finalized."*
- *"At `f176a3d` the retirement layer is a specification with Lean and Quint models. The native entry points are still pending. Keep the live-window acceptance gate closed until a reviewed implementation is pinned and verified through an actual editor session."*

Independent verification confirms:
1. `vendor/gekko/window/retirement/` currently contains only `design.md`, `lifetime.qnt`, and `proofs/`—no native Odin implementation of `run_retained`, `retirement_progress`, or `Retained_Hooks` exists yet in `vendor/gekko/window/`.
2. On the implemented `window.run` path (`vendor/gekko/window/session.odin:582-614,671-679`, `appkit.odin:137-145`), `window_drain_blocking` still sleeps unboundedly after `DRAIN_DEADLINE_NS` until `finished == submitted`, and `window_cleanup` still runs `void host_close` and immediately executes `release_slot(w, .Renderer)` -> `renderer_destroy` and `free(w)` even when `video_host` enters quarantine.
3. `design.md:5,76` neither references `dependency.md` nor reviews the candidate `vendor/gekko/window/retirement/design.md` signatures against the Emaki `video_host` owner. Reviewing those candidate signatures against `video_host` exposes two Emaki-specific gaps that must be recorded before Gekko finalizes the API:
   - **`void release(user, renderer)` vs fallible Emaki teardown (`retirement/design.md:27,91`):** `retirement/design.md` specifies `release: proc(user: rawptr, renderer: ^gm.Renderer)` returning `void` (requiring infallible synchronous teardown once `reconcile` returns `true`), whereas `vp.close`, `editor_video` `unbind` (`vs.destroy`), and `rp.painter_destroy` are all fallible (`pb.Status` / `rp.Error`). `design.md` must explicitly record whether Emaki performs fallible renderer-bound destruction at the end of a zero-debt `reconcile(user, renderer, snapshot) -> bool` turn (deferring with `false` on any `.Busy`/error, leaving only infallible pointer-clearing for `release`) or requires a fallible `release` / deferral hook in Gekko.
   - **Owner-turn scheduling for `retirement_progress` (`retirement/design.md:29-30`):** When `run_retained` returns `.Pending` with a `Retirement` token, `video_host` needs an explicit main-thread progress seam (e.g., driving `window.retirement_progress` before `editor_video.close` in `video_host.close` / `progress`) and must keep `Host`, `Panel`, and allocator pinned until `.Done`.

**Required resolution:**
- Explicitly reconcile `design.md` § Shutdown and framework limit with `odin/video_host/dependency.md` and `vendor/gekko/window/retirement/design.md`: review `disposition`, `reconcile`, `release`, `run_retained`, and `retirement_progress` against the Emaki owner, record the `void release` vs fallible renderer-teardown constraint and owner-turn progress seam, and clearly state the exact gating status of the live-window acceptance gate relative to `f176a3d` and `.riela/workflows/video-host/README.md:35-37`.

---

## Summary of Required Changes Before Re-review

1. Close the playback/service API gap: add `service(h)` and `reconcile_demand(h)` for offscreen consumers, give the supervised `run_window` smoke a safe non-reentrant path to trigger playback/seek through the production `dispatch`/`settle` path so two distinct decoded stamps are reachable, guard `p.busy` during the `service` callback, and prevent same-tick `mp.pump` advancement from invalidating a freshly published stamp before `service` observes `last_frame`.
2. Add ordered `h.busy || (h.win != nil && h.win.in_draw)` suppression to `key_equivalent` and `run_action` (`act_copy`/`act_cut`/`act_paste`/`act_select_all`/`act_undo`/`act_redo`) in `odin/rich_editor/window.odin`, and specify rejecting an ordered `Client` combined with `read_key != nil` or `sess != nil` in `run_window_impl`.
3. Reconcile `design.md` § Shutdown and framework limit with `odin/video_host/dependency.md` and review the candidate `vendor/gekko/window/retirement/design.md` (`f176a3d`) signatures (`disposition`, `reconcile`, `release`, `run_retained`, `retirement_progress`) against the Emaki owner, recording the `void release` vs fallible teardown constraint and exact live-window gate status.
