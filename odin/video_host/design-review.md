# Independent Design Review: `odin/video_host`

## Verdict

**APPROVED (`approved: true`)** with 5 non-blocking implementation notes.

Independently reviewed:
- `odin/video_host/design.md` (SHA-256 `16c2d9af99a2902ecdb17af5a49583ac501c559fdca2f8350a66cdea8830c9df`)
- `odin/video_host/proofs/VideoHost.lean` (SHA-256 `39cf393bd18be4aa46f83c5a9e6d186317af93265d386048a89f63a0b18d5d0c`)
- `odin/video_host/host.qnt` (SHA-256 `4ea068169f2754636b1d177e1a7fe254e4edd9b954a14b14f2d13ecd55e8331e`)
- `odin/video_host/dependency.md` (SHA-256 `ca59920823dae18e4b38a1b51c41aa536fb40df83dd40b90123a9db47ae92f34`)

Checked against:
- `.riela/workflows/video-host/README.md`, `.riela/workflows/video-host/verify.py`, and `.raven/video-host-contract.json` (all three contract SHA-256 digests match)
- Repository commit `c3fb5eb1333979101cab5ef694605b047e1b45fc` and pinned `vendor/gekko` commit `dc548df4ebe9291b72203d8dd9ba973d4a2ccc9f`
- `vendor/gekko/window/{retained,session,types,backend,appkit}.odin`, `vendor/gekko/window/retirement/{retirement.odin,design.md,design-review.md,implementation.md,tests.md,consumer/main.odin}`, and `vendor/gekko/ime/appkit.odin`
- `odin/rich_editor/{window,panel,draw,frame,lifecycle,layout,dispatch,native,reading,reading_session}.odin` and all `rich_editor.Client` / `run_window` call sites across `odin/` and `tests/`
- `odin/editor_video/{design.md,bindings.odin,paint.odin,region.odin,press.odin,visual.odin,capture.odin}`
- `odin/video_pass/{design.md,implementation.md,composer.odin,walk.odin}`, `odin/video_pass/editor/{binding.odin,binding_test.odin,movie.odin}`
- `odin/rich_paint/{ordered.odin,ownership.odin}` and `odin/video_source/bridge.odin`

## Independent Toolchain & Proof Verification

Executed in the foreground through terminal exit (all exit `0`):
- Pinned Odin: `dev-2026-12-nightly:709b1cf`; pinned Quint: `0.35.0`
- `.raven/raven lean prove odin/video_host/proofs/VideoHost.lean`:
  - `axiom audit ok: odin/video_host/proofs/VideoHost.lean (178 declarations, 76 theorems, only propext/Classical.choice/Quot.sound)` (matches `/Volumes/Samsung SSD/builds/raven/video-host-5f9d5816fc518d56/video-host-prove.log`)
- `.raven/raven quint check odin/video_host/host.qnt`: exit `0`
- `mise exec -- quint test odin/video_host/host.qnt`: 8/8 passing (`earlyTest`, `reuseTest`, `staleTest`, `lostTokenTest`, `delayedTest`, `stickyTest`, `quarantineTest`, `discardDebtTest`)
- `quint run host.qnt --backend rust --init init --step step --invariant safe --seed 12345 --max-samples 100 --n-traces 100 --max-steps 60` in a private temporary directory under `.raven/raven home`:
  - 0 invariant violations across 100 traces × 60 steps
  - Accepted trace counts: `authorize=97`, `begin=98`, `close=40`, `discard=92`, `drained=95`, `edit=40`, `failure=58`, `fault=46`, `publication=80`, `quarantine=18`, `resize=38`, `seek=38`, `submit=90`, `success=93`
  - Rejected trace counts: `authorize=71`, `begin=35`, `close=10`, `discard=72`, `drained=87`, `edit=9`, `failure=19`, `fault=53`, `pending=91`, `quarantine=13`, `resize=10`, `seek=12`, `submit=42`, `success=56`

## Resolution of Prior Blocking Findings

1. **Pinned Gekko retained lifecycle (Resolved):** `vendor/gekko` is now pinned at `dc548df4ebe9291b72203d8dd9ba973d4a2ccc9f`, implementing `Retirement`, `Retirement_Status`, `Retirement_Report`, `Retained_Hooks`, `run_retained`, `retirement_progress`, `retained_backend` (`ak_retained_detach`), and `window_disposition` in `vendor/gekko/window/{retained,session,types,backend}.odin` with an approved independent design review (`vendor/gekko/window/retirement/design-review.md`). Inspection of `retained.odin:400-466` and `retirement.odin:56-76` confirms that returning `false` from `reconcile` at zero GPU debt feeds `.Hold`, preserving `Retained_Owner`, `user`, and the valid `^gm.Renderer` across `Pending` returns without rolling back completed host teardown stages, and only `true` at zero debt invokes `release` followed by `Returned -> Destroy -> ret_final_cleanup`. Performing fallible host teardown (`vp.close`, ordered `editor_video` unbind + `vs.destroy`, `rp.painter_destroy`, `gtext.painter_destroy`, `timer_release`) in zero-debt `reconcile` and leaving `release` infallible matches the pinned driver exactly.
2. **`on_service` trampoline error return and control hit validation (Resolved):** `design.md:13,20,22-25` specifies `on_service(user) -> (Service_Action, re.Error)` on the ordered `Client` delegate. Under `video_host` and `panel.busy` guards, the trampoline validates `kind`, finiteness of both coordinates, and for `.Down` shares `editor_video/press.odin`'s read-only reverse-order sibling walk, `control_hit`, and non-empty clipped `rect_pixel_box` check without falling through occluders, returning `.Invalid` on malformed actions/misses and propagating reader errors. `rich_editor.service_tick` immediately calls `fail(h, err)` on any error before dispatch/pump, while dropping only previously valid `.Down` actions whose live focus/layout/generation/surface state went stale.
3. **IME geometry query reentrancy guard in `bridge_caret` and `bridge_hit` (Resolved):** `design.md:33` adds a private optional geometry guard on `Bridge` (installed only by the ordered window adapter before `ime.attach`, kept valid through `detach`, never casting arbitrary `Bridge.user`), checked in `odin/rich_editor/native.odin` (`bridge_caret`, `bridge_hit`) before screen conversion, `layout(p)`, or projection access (including when `p.busy == 0`) and rechecked after screen callouts. While `h.busy || (h.win != nil && h.win.in_draw)` or admission is closed, both return `({}, 0, false)` / `(0, false)` without mutating `Panel` or `editor_video`, preserving standalone and plain bridge behavior when unset.
4. **`Window_Outcome` report surface and main-thread preflight (Resolved):** `design.md:90,98-113` defines `re.Window_Outcome{status, timed_out, result, host_err}`, exposes `re.run_ordered_window`, `re.progress_window`, `re.window_outcome`, `video_host.run_window`, `video_host.progress`, and `video_host.outcome`, keeps the pending `window.Retirement` token private in `re.Window_Continuation`, preserves `re.run_window`'s legacy `(window.Result, Error)` ABI (projecting `Pending` to `.Busy` on the legacy surface only), and requires `NS.Thread.isMainThreadStatic()` preflight before any `Panel` or `Window_Continuation` read or mutation on ordered entry, progress, and outcome reads.

## Gate-by-Gate Audit

### 1. Public Boundary, Acyclicity, and Real Callers — Pass
- Package graph is strictly acyclic and satisfies `odin-package-design` and `verify.py`: `rich_editor` imports none of `video_host`, `editor_video`, or `video_pass`; `video_host/decisions` is platform/device-free; `video_host` composes `video_host/decisions`, `rich_editor`, `editor_video`, `video_pass/editor`, and `video_pass`. No raw Metal handles, new platform bindings, duplicate renderer, or production readback enter the public boundary.
- Audited all `rich_editor.Client` literals across `odin/` and `tests/`: every existing call site uses named fields (`reading.odin`, `reading_session.odin`, `reading_session_test.odin`, `round2_test.odin`, `window_test.odin`), so appending a zero-disabled ordered delegate field preserves source and ABI compatibility.
- Finite reading exclusion is preserved at both `run_reading_session` (`panel.media_attached` -> `.Busy`) and `run_window_impl` (ordered `Client` with `read_key != nil || sess != nil` rejected as `Bad_Config`/`.Invalid` before allocation, pinning, or mode changes).

### 2. Draw Path, Resident Loans, and `video_pass` / `editor_video` Integration — Pass
- Single-slot ordered capacity gate (`frames_occupied >= 1` or active composer defers before reservation, keeping `lifecycle.odin` `SLOT_COUNT`, `display_wake`, and `editor.qnt` unchanged) matches `video_pass.Composer`'s single-batch ownership.
- `video_pass/editor/binding.odin` `re.prepare` error mapping (`Busy`/`Allocation`/`Overflow`/`GPU`/`Stale`/`Closed`/`Invalid` -> `rp.*`, remaining -> `.Callback`) preserves standalone signatures, `0 < layout <= damage`, and existing `binding_test.odin`/`movie_test.odin` expectations.
- `editor_video` loan pins protect participating residents (including fallback/poster visuals not checked by `Composer.matches`) in `bindings.drain`, `visual.needs_turn`, `bindings.retry`, and `region.release_renderer` without holding `h.busy` across turns, while `vs.destroy` (verified in `odin/video_source/bridge.odin:73-82` to require only `b.used == 0`, not worker join) cleanly releases renderer-bound bridges inside zero-debt `reconcile` before `video_host.close` drains `mp.join_ready`/`mp.join_destroy`.
- Empty clipped content reporting `video=true, selected=false, decoded=false, has_poster=false` matches `walk.odin:96,109,244-253` so controls still paint without bridge setup, and present-empty posters stay distinct from missing thumbnails.

### 3. Precommit, Disposition, Early Terminal, and Quarantine — Pass
- Removing late deferred `timer_ensure` on the post-authorize ordered draw path (`design.md:59`) eliminates post-`freeze_frame` callbacks/allocations before Gekko commit.
- `accepted == false` with `out.stage == .Cleanup` (failed `rp.abort` in `composer.odin:175-177`) is explicitly recognized as a retained untagged painter quarantine fault (`design.md:58`).
- `accepted == true` with pass error keeps `Frames` slot `.Reserved` in `Recording`, awaits `disposition(false)` -> `report_discard`, and retries via `vp.drain` until retired before cancelling `.Reserved`. Abandoned `.Encoded` slots delay `frames_reconcile` until discard retirement (safe because at most one ordered slot is occupied and `s.seq > submitted` holds after abandon).
- Early terminal (`disposition(true)` + atomic `SLOT_OK`/`SLOT_ERR` already visible) delivers `vp.report_terminal` directly from `Uncertain` (which calls `transfer(c)` internally); detecting failed internal transfer via `Report.stage == .Transfer` is verified exact against `composer.odin:104,229,255,311`.
- Unresolved painter quarantine (`release_terminal` failure) continues independent `Bound` ticket polling via `vp.drain` (`composer.odin:277-293`) before entering permanent model quarantine (`pinned = true`).

### 4. Reentrancy Suppression — Pass
- Every AppKit/Gekko/IME entry point into `rich_editor.Host` (`host_resize`, `host_focus`, `host_pointer`, `host_scroll`, `wrap_key_down`, `wrap_do_command`, `wrap_cancel`, `wrap_insert`, `wrap_mark`, `wrap_unmark`, `key_equivalent`, `run_action`/`act_*`, `bridge_caret`, `bridge_hit`, `service_tick`, and `host_draw`) is accounted for under `h.busy || (h.win != nil && h.win.in_draw)` with deferred resample and checked `surface_epoch` invalidation.

### 5. Lean Proof, Quint Model, and Verification Plan — Pass
- `proofs/VideoHost.lean` imports `Std.Tactic` only, has zero `sorry`/extra axioms, and proves `stale_ignored`, `release_contract`, `publication_contract`, `no_publication`, `exclusive`, `once`, `recording_excludes_submission`, `drain_contract`, and `publish_once` (with independently varying live keys and flags across arbitrary observation lists).
- `host.qnt` models one outstanding attempt with `creates`/`releases`, monotone `submitted`, sticky `veto`, permanent `pinned` quarantine, stale serial/component mismatches, and live invalidations (`edit`, `seek`, `resize`, `close`); `safe` holds across all 8 directed tests and 100×60 seed-12345 traces with strong reachability and rejection coverage.
- Executable correspondence (`design.md:125-127`) cleanly maps production `video_host/decisions` phases and facts to Lean vectors and Quint replay, and the verification plan aligns with `.riela/workflows/video-host/verify.py`.

## Non-Blocking Implementation Notes

1. **Open the `disposition` pairing record before any early return in `host_draw`:** `window_frame_cycle` (`vendor/gekko/window/session.odin:509-553`) invokes `window_disposition` for every `call_draw`, including early `false` returns (`h.failed`, missing `.Painter`, invalid frame) and nested `h.busy` deferrals. Open the pairing record at entry to `host_draw` (with `has_ticket = false`, `seq = f.sequence`) so `disposition` always consumes the exact call pair without touching any earlier occupied slot.
2. **Preserve the copied final `Window_Outcome` across idempotent `video_host.close(h)`:** Because `design.md:112` requires `video_host.outcome(h)` to remain readable after `close(h)` and `close(h)` is idempotent after success (`design.md:12`), do not wipe the cached outcome or closed sentinel with a full `h^ = {}` reset on close.
3. **Retain a private `retained_renderer` pointer on `rich_editor.Host`:** Because `live.close` clears `h.win`, `h.native`, and `h.renderer` (`design.md:92`), store a private `retained_renderer: ^gm.Renderer` at `host_init` so `reconcile(user, renderer, snapshot)` can verify renderer identity (`design.md:93`) across zero-debt and partial-startup turns.
4. **Keep `Service_View` non-failing when `!is_current(panel)`:** When `service_tick` fires before initial layout or after an edit invalidation (`!is_current(p)`), snapshot zero visible control records (without raising a reader error) so `.Continue` and `.Close` (e.g., deadline expiry before focus arrives) work normally while `.Down` fails as `.Invalid`.
5. **Do not touch contract-stamped inputs during implementation:** `design.md`, `proofs/VideoHost.lean`, and `host.qnt` are hash-stamped in `.raven/video-host-contract.json` and checked by `verify.py`. Any change to those files requires a fresh proof and design-review pass.
