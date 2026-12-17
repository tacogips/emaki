# Design Review: Embedded Images in Finite Darwin Reading Sessions

## Verdict

**Approved (`true`)**.

`tests/reading_media/design.md` and `tests/reading_media/Provider.lean` satisfy every requirement in `.riela/workflows/reading-media/README.md`, align accurately with `odin/rich_editor`, `odin/rich_paint`, `odin/rich_images`, `odin/rich`, and `vendor/gekko`, preserve the approved `tests/reading_session` contract untouched, fail closed on unsafe or incomplete evidence, and specify a concrete, testable verification plan.

## Independent Verification Evidence

| Check | Command | Exit | Complete Log | Result |
| --- | --- | ---: | --- | --- |
| Root Raven Lean proof + axiom audit (`Session.lean` and `Provider.lean`) | `.raven/raven lean prove tests/reading_session/Session.lean && .raven/raven lean prove tests/reading_media/Provider.lean` | 0 | `local-review/task-39.log` | `Session.lean`: 144 declarations, 47 theorems; `Provider.lean`: 42 declarations, 21 theorems; only `propext/Classical.choice/Quot.sound` |

The design agent's isolated proof logs (`tests/reading_media/.raven/session-local.log` and `tests/reading_media/.raven/provider.log`, exit 0) matched the exact declaration and theorem counts reproduced directly from the repository root with `.raven/raven`. `git status` confirms no tracked files, vendor files, workflow files, or `tests/reading_session` files were modified.

## Review of `tests/reading_media/Provider.lean`

- **Scope and relevance**: Imports the unchanged `tests.reading_session.Session` module without copying or altering its definitions, and instruments owner traces with synchronous provider draw callback outcomes (`Input.owner e` and `Input.draw accepted`). Contains no `sorry`, `admit`, or custom axioms.
- **Proof strength**: Five non-trivial theorems directly establish the provider-extended session safety properties:
  - `projection`: proves fold equivalence `xs.foldl (advance n) s = (xs.flatMap erase).foldl (step n) s` over arbitrary initial states and mixed traces, showing accepted draws are observationally silent to owner accounting while rejected draws map to `.stop`.
  - `accounting`: proves `ReadingSession.Inv n` holds from the reset state over arbitrary mixed owner/draw traces.
  - `rejection_freezes`: proves `(Input.draw false :: xs).foldl (advance n) s = {s with failed := true}` over any subsequent suffix `xs` (including accepted draws, resizes, eligible retirements, or provisional `closed = true`), showing a rejected draw is permanently absorbing.
  - `credit_source`: proves any credit increase after an arbitrary mixed prefix must come from a real `.owner (.observe x ok)` with `x.fatal = false`, `eligible t x = true`, matching `latest = retired` and `liveGen`, settled `submitted = finished = completed`, `errors = 0`, and strictly newer `retired.seq` than the prefix fence `s.lastSeq`.
  - `after_key`: proves consuming the initial presentation credit via an eligible `Next` observation (`cursor < n`) advances `cursor` and `credits` by 1 and renders every sequence at or below `x.retired.seq` permanently ineligible across arbitrary subsequent mixed traces.
- **Honest proof boundary**: `design.md` clearly distinguishes these conditional `Nat` safety results (assuming honest adapter classification and checked native arithmetic) from native obligations (forwarding, callback truth, clipping, allocation, Metal settlement, timing, teardown release, and liveness).

## Independent Audit of `design.md` Against Source and Requirements

- **Smallest production change & package boundaries**:
  - Limits production edits strictly to `odin/rich_editor/reading_session.odin`: imports `rp "../rich_paint"` (already imported by `panel.odin`, `reading.odin`, `window.odin`, `frame.odin`, `draw.odin`, and `layout.odin`, introducing no new package dependency), appends trailing optional `media := rp.Media_Provider{}` to `run_reading_session` matching `run_reader` (`odin/rich_editor/reading.odin:86`), and passes `media = media` in the `Client` literal to `run_window_impl`.
  - Verified in `odin/rich_editor/window.odin:127,615`, `odin/rich_editor/draw.odin:62,74,91`, `odin/rich_editor/frame.odin:56`, and `odin/rich_paint/plan.odin:685` that `Host` copies `Client` once and forwards `h.client.media` through `encode_frame -> prepare_locked -> rp.prepare_panel` (captured by value in `Panel_Rec.provider`) to `rp.encode_panel`, without per-frame allocation, new event loops, GPU API exposure, or book-specific code.
- **Entry checks, observer exclusion, and reentry guards**:
  - Verified entry check order in `odin/rich_editor/reading_session.odin:391-425`: ready panel, key readability/enum scan before length gate, `session_args_check` (`Overflow` for `N > 256`, `Invalid` for nil handler / bad title / bad timeout / bad keys), main-thread check, `.Busy` for `busy`, `adapters`, `comp.active`, `dragging`, or `media_attached`, then `generation_ok`.
  - Verified `odin/rich_editor/panel.odin:218-220`: `attach_media_observer` does not check `p.adapters`, so forbidding observer attachment during a finite run (including inside handlers) is accurately documented as a caller obligation alongside the entry-time `media_attached` rejection test.
  - Verified reentry guards during `media.draw`: `encode_frame` increments `p.busy` (`draw.odin:60`) while `host_draw` holds `h.busy` (`window.odin:570`) and `run_window_impl` holds `p.adapters = 1` (`window.odin:122`), so nested `run_reading_session`, `replace_reading` (`reading.odin:65`), and `destroy` (`panel.odin:206`) all return `.Busy` without reentering handlers or draws.
- **Lifetime, failure ordering, and unsafe teardown**:
  - Accurately reflects `odin/rich_images/images.odin`: 64 slots, 64 MiB budget, 1120 thumbnail edge, zero ID on failure, lazy `images.painter_create` and `images.upload_rgba8` (releasing decoded bitmap on upload), and single `rich_images.destroy` only on safe return after outer-lease checks.
  - Verified forced draw rejection path: `media.draw` returning `false` causes `rp.encode_panel` (`encode.odin:88-103`) to poison the frame and return `.Callback`; `encode_frame` (`draw.odin:92-95`) ends the overlay, calls `rp.abort`, and maps `.Callback` to `.Paint` (`frame.odin:116`); `host_draw` (`window.odin:616-633`) releases the block, cancels the slot reservation, calls `fail(h, .Paint)` (setting `h.err = .Paint`, `h.failed = true`, requesting close), and returns `false` without committing or publishing a ticket. `session_finish` (`reading_session.odin:303-381`) yields `.Host_Error`, `.Paint`, `safe = true`, `ok = false` with `(0, 0)` on first-draw rejection and `(1, 1)` on post-replacement rejection, while an abort failure or undrained teardown is caught by `rp.painter_destroy` (`.Pinned`) / `frames_drained` and overrides status to `.Unsafe` with quarantined `Host`, pinned `p.adapters`, `p.reading = false`, and cleared `h.session`.
- **External consumer, geometry, mutation, and evidence acceptance plan**:
  - Verified `base:intrinsics.type_proc_parameter_type(rp.Media_Proc, 1)` exists in pinned Odin `dev-2026-12` (`base/intrinsics/intrinsics.odin:241`), allowing the external consumer to declare a matching `Media_Proc` wrapper without importing `vendor/gekko/gpu`.
  - Verified `rich.store_init` + `rich.store_restore` (`odin/rich/rich.odin:542,1127`) accepts explicit element IDs 1 and 2 on separate stores with `rich.PLACEHOLDER`, `.Block`, `rich.Image`, and `rich.clamp_metrics` for strict partial clipping.
  - Verified `gpu.edge_to_pixel` (`vendor/gekko/metal/geometry.odin:54-64`) implements `ceil((e / length) * pixels - 0.5)` clamped to `[0, pixels]`, matching the independent `clip_px` verification rule in `design.md`.
  - Covers every required scenario and artifact: both Lean audits, external consumer using public Emaki collections only, debug `-o:none` and `-o:speed` with tracked allocation and inline execution, real macOS Metal windows with `MTL_DEBUG_LAYER=1` and bounded session/process timeouts, two distinct deterministic PNGs across `Next` + `replace_reading` with clipped geometry and settlement verification, default nil-provider arity, forced draw failure before and after replacement, attached observer rejection, guarded reentry inside draw, live tombstone post-release verification, staged single-edit mutant removing `media = media` with clean and restored baselines, skip/timeout negative controls, `READING_MEDIA_EVIDENCE/manifest.json` with exact seven stage keys (`lean`, `consumer`, `debug`, `speed`, `native`, `failures`, `mutations`), and the coordinator regression command (`mise run test:rich-images ::: test:rich-editor ::: verify:packages`).

## Non-Blocking Carry-Forward Notes for Implementation

1. **Staged mutation tree & collection imports**: Build the external consumer with `-collection:emaki=odin` (and `-collection:emaki=<staged>/odin` during mutation testing) with `vendor` symlinked as a sibling of `<staged>/odin` so `odin/rich_editor`'s relative `../../vendor/gekko/...` imports resolve cleanly inside the private scratch staging directory while leaving the checkout untouched.
2. **Memory tracking & closure checks**: Pass explicit memory-tracking flags (`-define:ODIN_TEST_INLINE=true -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` for `odin test`, or explicit `mem.Tracking_Allocator` checks if built as an executable) in both debug and speed modes, and verify the consumer's imports contain no `vendor/`, internal, fixture, or test-helper packages.
3. **Workspace hygiene**: Remove the design-time scratch directory `tests/reading_media/.raven/` during implementation so only tracked files remain under `tests/reading_media/`, and ensure `tests/reading_media/check.py` routes all temporary scratch through `scripts/odin_paths.py`, `.raven/raven home`, and fresh `READING_MEDIA_EVIDENCE`.
