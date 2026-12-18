# Independent Design Review: `odin/video_host`

## Verdict

**REJECTED (`approved: false`).**

Independently reviewed `odin/video_host/design.md` (`de61958703964659055ca18cb74b08aaadabe70120a01ec5e2fbeff3770a57c9`), `odin/video_host/proofs/VideoHost.lean` (`39cf393bd18be4aa46f83c5a9e6d186317af93265d386048a89f63a0b18d5d0c`), `odin/video_host/host.qnt` (`4ea068169f2754636b1d177e1a7fe254e4edd9b954a14b14f2d13ecd55e8331e`), and `odin/video_host/dependency.md` against:
- `.riela/workflows/video-host/README.md`, `verify.py`, and `.raven/video-host-contract.json` (all three SHA-256 digests match)
- `odin/rich_editor/{window,panel,draw,frame,lifecycle,layout,dispatch,reading_session,reading,native}.odin` and all `rich_editor.Client` / `run_window` call sites across `odin/` and `tests/`
- `odin/editor_video/{bindings,paint,region,capture,visual,placement,press}.odin`
- `odin/video_pass/{composer,walk}.odin`, `odin/video_pass/editor/{binding,movie}.odin`, and `odin/video_source/bridge.odin`
- `vendor/gekko/ime/appkit.odin`, `vendor/gekko/window/{session,appkit,backend,types}.odin`, and `vendor/gekko/window/retirement/design.md` (pinned `vendor/gekko` commit `f176a3d`)
- Pinned toolchain verification (foreground, exit 0):
  - Odin `dev-2026-12-nightly:709b1cf`, Quint `0.35.0`, `.raven/raven` (`raven-cli 1`)
  - `.raven/raven lean prove odin/video_host/proofs/VideoHost.lean` -> `axiom audit ok: odin/video_host/proofs/VideoHost.lean (178 declarations, 76 theorems, only propext/Classical.choice/Quot.sound)` (matches `.raven/video-host-prove.log`)
  - `.raven/raven quint check odin/video_host/host.qnt` -> exit 0
  - `quint test odin/video_host/host.qnt` -> 8/8 passing (`earlyTest`, `reuseTest`, `staleTest`, `lostTokenTest`, `delayedTest`, `stickyTest`, `quarantineTest`, `discardDebtTest`)
  - `quint run host.qnt --backend rust --init init --step step --invariant safe --seed 12345 --max-samples 100 --n-traces 100 --max-steps 60` -> 0 violations; accepted trace counts: `begin=98`, `authorize=97`, `submit=90`, `success=93`, `failure=58`, `discard=92`, `drained=95`, `publication=80`, `fault=46`, `quarantine=18`, `close=40`, `edit=40`, `seek=38`, `resize=38`; rejections exercised on every op (`authorize=71`, `begin=35`, `close=10`, `discard=72`, `drained=87`, `edit=9`, `failure=19`, `fault=53`, `pending=91`, `quarantine=13`, `resize=10`, `seek=12`, `submit=42`, `success=56`).

---

## Status of Prior Review Findings and Proof Artifacts

- **`proofs/VideoHost.lean` and `host.qnt` (verified clean, non-blocking):** Lean proof imports `Std.Tactic` only with zero `sorry`/extra axioms and proves all safety contracts matching `design.md:97,103-105`. Quint model satisfies `safe` across all 8 directed tests and 100×60 seed-12345 traces with full phase/transition/rejection coverage.
- **Prior Finding 1 (offscreen `service`/`reconcile_demand` + supervised playback/service ordering):** Substantially addressed in `design.md:14,18-26` (`video_host.service`, `video_host.reconcile_demand`, optional `on_service`/`service_user`, `Service_View`, `Service_Action`, `p.busy` gating with read-only `last_frame`, pre-`service_media` callback ordering). One narrow trampoline error-reporting gap remains (Finding 2 below).
- **Prior Finding 2 (`key_equivalent`/`run_action` guards and `read_key`/`sess` exclusion):** Addressed in `design.md:13,30`. Independent audit of `vendor/gekko/ime/appkit.odin` and `odin/rich_editor/native.odin` found two additional unguarded `NSTextInputClient` layout-mutating callbacks (`bridge_caret` and `bridge_hit`) during `h.busy || w.in_draw` (Finding 3 below).
- **Prior Finding 3 (`dependency.md` and `vendor/gekko/window/retirement/design.md` reconciliation):** `design.md:5,77-92` now explicitly reconciles with `dependency.md`, reviews `run_retained`, `disposition`, `reconcile`, `release`, and `retirement_progress`, and properly resolves `void release` vs fallible renderer-bound teardown (`vp.close`, ordered `editor_video` unbind + `vs.destroy` — verified in `odin/video_source/bridge.odin:73-82` that `vs.destroy` only requires `b.used == 0`, not worker join — `rp.painter_destroy`, `gtext.painter_destroy`, `timer_release`) in zero-debt `reconcile`. The pinned Gekko `f176a3d` framework gate itself remains blocked (Finding 1 below), and `re.progress_window`/`video_host.progress` drop `Retirement_Status` and `timed_out` (Finding 4 below).

---

## Blocking Findings

### 1. Pinned Gekko `f176a3d` does not implement the required retained window lifecycle (`design.md:5,77-92` vs `.riela/workflows/video-host/README.md:35-37` and `odin/video_host/dependency.md:9-12`)

Independent inspection confirms:
- `vendor/gekko` is pinned at `f176a3d`, where `vendor/gekko/window/retirement/` contains only specification and model files (`design.md`, `lifetime.qnt`, `proofs/`). No Odin implementation of `run_retained`, `retirement_progress`, `Retained_Hooks`, `Retirement`, `Retirement_Status`, or `Retirement_Report` exists in `vendor/gekko/window/`.
- The only implemented native entry point (`vendor/gekko/window/appkit.odin:120-152`, `session.odin:505-543,582-614,671-679`) still has no `disposition` callback, sleeps unboundedly past `DRAIN_DEADLINE_NS` in `window_drain_blocking`, and unconditionally runs `void host_close`, `release_slot(w, .Renderer)` (`renderer_destroy`), and `free(w)`.
- As required by `.riela/workflows/video-host/README.md:35-37`, `odin/video_host/dependency.md:9-12`, and `design.md:5` itself, live-window design approval MUST remain rejected (`approved: false`) until a reviewed Gekko implementation of the retained lifecycle is pinned (explicitly guaranteeing either that destroying renderer-dependent objects inside zero-debt `reconcile` with `false` deferral on partial failure preserves `renderer` and `user` across later `reconcile` turns, or providing a fallible/deferrable `release` hook).

---

### 2. `on_service` delegate trampoline lacks an error/failure return to enforce visible control hit-box validation (`design.md:13,20,24`)

- `design.md:20` defines `Service_Action` in `rich_editor` with `kind` in `{Continue, Close, Down}` plus two `f64` coordinates, and gives the ordered `Client` delegate trampoline signature `on_service(user) -> Service_Action` (no `re.Error` return and no failure variant).
- `design.md:24` requires `service_tick` to enforce for `.Down`: *"require finite coordinates inside a visible control hit box, effective focus, current layout, idle panel and bridge, unchanged generations and surface epoch, no pending resample or stale metrics. Drop stale actions without replay, fail invalid kinds or coordinates."*
- Because `rich_editor` does not import `editor_video` or `video_host` (`design.md:13`), `rich_editor` has no visibility into video control hit-box geometry (`odin/editor_video/press.odin:77-81`: bottom 20pt strip when `width >= 48 && height >= 32` with non-empty clipped pixel box). Only `video_host`'s `on_service` trampoline has the confirmed visible control snapshot needed to distinguish a valid control hit from an invalid coordinate outside any visible control box (or a snapshot/owner error).
- With `on_service(user) -> Service_Action`, the trampoline cannot report a validation failure to `rich_editor.service_tick` so `rich_editor` immediately calls `fail(h, .Invalid)` and requests close.

**Required resolution:**
- Change the ordered `Client` delegate trampoline signature in `design.md:20` to return `(Service_Action, re.Error)` (or an equivalent explicit error channel). Validate `kind`, finite coordinates, and visible control hit-box containment against the snapshotted control records in `video_host`'s trampoline; have `rich_editor.service_tick` fail closed immediately on any non-`.None` error, invalid `kind`, or non-finite coordinates, while dropping only previously valid `.Down` actions whose focus/layout/damage/surface state went stale.

---

### 3. Unguarded AppKit `NSTextInputClient` layout mutation in `bridge_caret` and `bridge_hit` during `h.busy || w.in_draw` (`design.md:30` vs `odin/rich_editor/native.odin:569-631` and `vendor/gekko/ime/appkit.odin:73-74`)

- `design.md:30` suppresses `host_pointer`, `host_scroll`, `wrap_key_down`, `wrap_do_command`, `wrap_cancel`, `wrap_insert`, `wrap_mark`, `wrap_unmark`, `key_equivalent`, and `run_action` (`act_*`) when `h.busy || (h.win != nil && h.win.in_draw)`.
- However, `ime.install(cls)` (`vendor/gekko/ime/appkit.odin:73-74`) also installs `firstRectForCharacterRange:actualRange:` (`imp_first_rect` -> `bridge_caret`, `odin/rich_editor/native.odin:569-604`) and `characterIndexForPoint:` (`imp_character_index` -> `bridge_hit`, `odin/rich_editor/native.odin:608-631`), neither of which is wrapped by `window.odin:1340-1378` (`install_class`).
- Both `bridge_caret` (`native.odin:575-579`) and `bridge_hit` (`native.odin:618-620`) check only `p.busy == 0` and synchronously call `layout(p)` — which runs `build_locked(p)`, can clamp scroll (`bump(p)`), and invokes `p.media_observer.layout` -> `editor_video.observe(...)`, mutating `Panel` generations and revoking/admitting `editor_video` residents.
- During the `window_frame_cycle` post-`host_draw` commit handoff (`w.in_draw == true`, `h.busy == false`, `p.busy == 0`) or during `host_draw`/`service_tick` whenever `h.busy == true` and `p.busy == 0`, an AppKit/TSM call to either selector can therefore mutate `Panel` and `editor_video` mid-handoff, violating `design.md:57`.

**Required resolution:**
- Extend the ordered `h.busy || (h.win != nil && h.win.in_draw)` suppression rule in `design.md:30` to `bridge_caret` and `bridge_hit` (returning `false` before `layout(p)` for owned ordered hosts while busy or in draw).

---

### 4. `re.progress_window` and `video_host.progress`/`run_window` drop `Retirement_Status` and `timed_out` (`design.md:11,83,91` vs `vendor/gekko/window/types.odin:178-184` and `vendor/gekko/window/retirement/design.md:16-22,224-230`)

- `vendor/gekko/window/types.odin:178-184` defines `window.Result` with only `{failure, reason, gpu, diag, diag_len}` — it has no `timed_out` or `Retirement_Status` field.
- Under `vendor/gekko/window/retirement/design.md:16-22,224-230`, a prior failure (e.g., `.Gpu` or `.Draw_Rejected`) stays in `Result.failure` and is not overwritten by `.Drain_Timeout` when drain later expires; `timed_out: bool` and `status: Retirement_Status` (`Pending`, `Done`, `Wrong_Thread`, `Busy`, `Stale`, `Invalid`) are carried separately on `window.Retirement_Report`.
- `design.md:91` requires *"Pending returns Busy with sticky failure and timed_out separately inspectable"* and *"Require Done, result_ok, no timeout or host failure and successful close for acceptance. Expose cached final outcome even after close."*
- Yet `design.md:83` specifies `re.progress_window(&continuation) -> (window.Result, Error)` and `design.md:91` specifies `video_host.progress(h) -> (window.Result, re.Error)`, without defining any public report type or accessor exposing `Retirement_Status` or `timed_out`. As specified, neither `video_host` (consuming `re.progress_window`) nor callers (consuming `video_host.run_window`/`progress`) can observe `timed_out` when an earlier failure occupies `Result.failure`, or unambiguously distinguish `.Pending` from a recursive `.Busy` call error or a `.Done` run with a sticky `.Busy` host error.
- Additionally, `design.md:83` should specify checking main-thread affinity before mutating `p.adapters` or writing `continuation^` in `run_window_impl` so an off-thread call (which `run_retained` rejects with `.Wrong_Thread`) never races with main-thread `Panel` or `Window_Continuation` state.

**Required resolution:**
- Specify a value report/return shape for `re.progress_window` and `video_host` (e.g., returning `(window.Retirement_Report, Error)` or exposing a value status/outcome struct with `status: window.Retirement_Status`, `timed_out: bool`, `result: window.Result`, and `host_err: re.Error` cached through and after `close`) so `Done`/`Pending`/call-error status and `timed_out` are unambiguously inspectable without overloading `re.Error.Busy`.
- Require main-thread validation in `run_window_impl` before mutating `p.adapters` or reserving `continuation^` on the ordered branch.

---

## Summary of Required Changes Before Re-review

1. **Framework gate (hard blocker):** Pin a reviewed Gekko implementation of the retained window lifecycle (`run_retained`, `retirement_progress`, `Retained_Hooks`, `disposition`, `reconcile`, `release`, explicitly confirming zero-debt `reconcile` dependent teardown or fallible `release`) before approving live-window implementation.
2. **Service trampoline error path:** Return `(Service_Action, re.Error)` from the ordered delegate's `on_service` trampoline so `video_host` can validate visible control hit-box containment and signal invalid kinds/coordinates to `rich_editor.service_tick` for immediate fail-closed shutdown.
3. **IME geometry query guard:** Gate `bridge_caret` and `bridge_hit` (`odin/rich_editor/native.odin:569-631`) on `h.busy || (h.win != nil && h.win.in_draw)` for owned ordered hosts before `layout(p)`.
4. **Retirement report surface & thread preflight:** Expose `window.Retirement_Status` and `timed_out` explicitly across `re.progress_window` and `video_host.progress`/cached outcome instead of collapsing them into `(window.Result, re.Error)`, and check main-thread affinity in `run_window_impl` before mutating `p.adapters` or `continuation^`.
