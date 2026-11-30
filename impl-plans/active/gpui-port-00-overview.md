# Implementation Plan: Emaki GPUI Port (`gpui-port-00-overview`)

- **Design Reference**: `design-docs/specs/design-gpui-port.md` (Revision 2, accepted). Open non-blocking question: `design-docs/user-qa/gpui-port-qa.md` Q1 (runtime ffmpeg).
- **Scope**: the native GPUI Editor & Document View kit. That covers Phase 1 (TASK-003 spikes re-targeted to elements we implement ourselves, plus TASK-003b oracle), Phase 2 (TASK-004..006 `emaki-core`) and Phase 3 (TASK-007, TASK-008 and the StreamComposer half of TASK-009). Gates are V1, V3 and V4.
- **Deferred (out of scope for this run)**: `crates/emaki-wasm`, the wasm half of TASK-009, the V2 wasm32 check, and the browser/WASM dispatch trace in TASK-003 spike (d). V5 (TS boundary) is not re-run because no TypeScript changes.
- **Status**: Native scope complete (session-998, 2026-11-30). Sub-plans `gpui-port-01` … `gpui-port-15` are accepted and archived under `impl-plans/completed/`. The Completion Criteria below are ticked from the evidence in gpui-port-15's Progress Log. This overview stays in `active/` because the WASM items are still deferred.

### Continuation waves (session-995; manifest `gpui-port-20261130-dispatch.json` `continuation`)
| Wave | Plans | Post-wave serial gate |
| --- | --- | --- |
| 1 | 03 (review-only), 05, 07 (resume, A1), 08, 09 (review-only) | `mise run verify` |
| 2 | 06 (after 03; shares rich/canvas), 10, 11, 12, 13 | `mise run verify` |
| 3 | 14 | `mise run verify` |
| 4 | 15 (serial finalization; V1/V3/V4) | plan 15 gates |

Plans 05 and 08 build on plan 03's public API as landed; it is frozen while 03 is reviewed. The original 5-wave table below records the first dispatch.

## Sub-Plan Index (dependency DAG, 5 waves)

| Wave | Plan | Covers | Depends on |
| --- | --- | --- | --- |
| 1 | [gpui-port-01-core-file-splits](../completed/gpui-port-01-core-file-splits.md) | §3.11 file splits; §3.2 highlight convergence test (TASK-004) | — |
| 1 | [gpui-port-02-core-lasso-stream](../completed/gpui-port-02-core-lasso-stream.md) | `lasso`, `stream`, `lib.rs` registration (TASK-005/006) | — |
| 1 | [gpui-port-03-core-rich-media](../completed/gpui-port-03-core-rich-media.md) | `MediaPlayback` slot model, `emaki-doc-v1` persistence (TASK-006) | — |
| 1 | [gpui-port-04-gpui-kit-skeleton](../completed/gpui-port-04-gpui-kit-skeleton.md) | `kit/` module skeleton, `widgets`, `image` pin | — |
| 2 | [gpui-port-05-core-protocol](../completed/gpui-port-05-core-protocol.md) | `protocol` command/frame/wire codec (TASK-006) | 02, 03 |
| 2 | [gpui-port-06-lean-oracle](../completed/gpui-port-06-lean-oracle.md) | TASK-003b oracle (V3) and parity fixes (TASK-004/005) | 01, 02, 03 |
| 2 | [gpui-port-07-gpui-text-foundation](../completed/gpui-port-07-gpui-text-foundation.md) | `LayoutSnapshot`, `TextElement`, IME input, `LassoSurface` (spikes a, b) | 02, 04 |
| 2 | [gpui-port-08-gpui-media](../completed/gpui-port-08-gpui-media.md) | `VideoFrameSource`, `FfmpegFrameSource`, `VideoBlockView` (spike c, video) | 03, 04 |
| 2 | [gpui-port-09-draw-canvas-part](../completed/gpui-port-09-draw-canvas-part.md) | `DrawCanvasPart` (TASK-008) | 04 |
| 3 | [gpui-port-10-lasso-overlay](../completed/gpui-port-10-lasso-overlay.md) | `LassoOverlay` (TASK-007) | 07 |
| 3 | [gpui-port-11-code-editor-part](../completed/gpui-port-11-code-editor-part.md) | `CodeEditorPart` (TASK-007) | 01, 07 |
| 3 | [gpui-port-12-document-view-part](../completed/gpui-port-12-document-view-part.md) | `DocumentViewPart` (TASK-007) | 03, 07, 08, 09 |
| 3 | [gpui-port-13-rich-editor-part](../completed/gpui-port-13-rich-editor-part.md) | `RichEditorPart` (TASK-008, spike c) | 03, 07, 08, 09 |
| 4 | [gpui-port-14-stream-composer](../completed/gpui-port-14-stream-composer.md) | `StreamComposer` (TASK-009 native half) | 02, 11, 12, 13 |
| 5 | [gpui-port-15-demo-integration](../completed/gpui-port-15-demo-integration.md) | demo, re-exports, `gpui-component` removal, notices, gates V1/V3/V4, spike d (native) | all of 01–14 |

## Execution Protocol (applies to every sub-plan)

1. **Intent snapshot**: before editing, copy the plan's "File-level changes" list verbatim into the plan's own `## Progress Log` as the immutable intent snapshot.
2. **Fresh read and hashes**: before each edit, re-read the target file and record `shasum -a 256 <file>` (pre). After the edit, record the post hash. Log both.
3. **Drift detection**: if a file's pre-hash differs from the last post-hash you recorded, another worker changed it. Stop editing that file, re-read it, and re-apply only your own intent. Never revert or reformat changes you did not make. A conflict in a file you do not own is logged as a blocker for serial repair, never "fixed".
4. **Ownership**: edit only your plan's `writePaths`/`sharedPaths`, plus your own plan file's `## Progress Log` section. Workspace-wide `cargo fmt`, lockfile regeneration beyond what your plan states, and plan archiving belong to reconciliation and finalization (`gpui-port-15` and the workflow), not to wave workers. Format only your own files: `mise x -- rustfmt --edition 2024 <your files>`.
5. **No git operations by workers**: no commits, branches or worktrees. One branch (`feat/gpui-migration`) and one working directory.
6. **Commands**: only `mise run <task>` or `mise x -- <tool>`; never bare `cargo`.
7. **Line cap**: every `*.rs` file stays under 1000 lines. Split by feature submodule before crossing it.
8. **Owner-scoped per-plan gates, plus a serial post-wave gate**:
   - Per-plan blocking gates are owner-scoped: `rustfmt --check` on the plan's own files, `mise run check` / `mise run check-gpui`, and filtered `nextest` for the plan's modules.
   - Workspace `fmt-check`/`taplo`, `clippy-core` and crate-wide `clippy -p emaki-gpui` are **advisory** per plan. A worker blocks only on diagnostics in its own paths, logs everything else as sibling drift, and never edits non-owned files.
   - After **all** plans of a wave finish, reconciliation runs one serial gate before the next wave starts: `mise run verify:fast` after wave 1, and `mise run verify` after waves 2, 3 and 4.
   - A failure is routed back to the plan that owns the failing file.
   - Plan 15 (wave 5) runs the final V1/V3/V4 gates.
9. **Overview ownership**: no sub-plan writes this overview file. Plan 15 records the evidence for each Completion Criterion (command, exit status, complete log path) in its own Progress Log. The workflow's finalization step transfers those ticks into this file and keeps the WASM items deferred.

## Phase 0: Lean 4 Formal Specifications & Review (Completed)

### TASK-001 / TASK-002 (Completed)
- [x] Core, format, rich, canvas, hop, chat, protocol and lasso specs compile under `mise run formal:verify` with no placeholders.

## Phase 1–3 Task → Sub-Plan Mapping

- **TASK-003 (spikes, re-targeted)**: (a) undo-preserving Format/Vim edits through `EditorEngine` → 11; (b) lasso geometry from our own `LayoutSnapshot` → 07 + 10; (c) rich cross-block selection, delete + undo, image load and video play/pause/seek → 08 + 13; (d) two independent part instances in the native demo → 15 (the WASM trace is deferred).
- **TASK-003b (oracle)** → 06.
- **TASK-004** → 01 (splits, highlight convergence), 06 (parity fixes).
- **TASK-005** → 02 (lasso), 06 (vim/hop/format parity).
- **TASK-006** → 02 (stream), 03 (rich media/persist), 05 (protocol).
- **TASK-007** → 07, 10, 11, 12. **TASK-008** → 09, 13. **TASK-009 (native)** → 14. **WASM half: deferred.**

## Phase 4: Verification Gates

- **V1 (Lean)**: `mise run formal:verify` exits 0.
- **V3 (Oracle parity)**: `mise run formal:verify && EMAKI_REQUIRE_ORACLE=1 mise run test-verbose` exits 0. The log has a `lean_oracle: COMPARED family=<f> cases=<n> mismatches=0` line for each of the 12 families and no `SKIPPED` line.
- **V4 (Lint, test & build)**: `mise run verify` and `mise run build` exit 0.
- **V2 (wasm32)**: deferred. **V5 (TS boundary)**: not re-run (no TS changes).

## Completion Criteria (ticked by workflow finalization only from evidence in gpui-port-15's Progress Log)

Evidence logs are under `tmp/gpui-port-20261130/gpui-port-15-demo-integration/` and each has a matching `.exit` file.

- [x] Sub-plans 01–14 report done in their progress logs. All are accepted dependencies of plan 15 (session-998).
- [x] V1 passes: `mise run formal:verify` exits 0 (`final-v1.log`). The placeholder scan finds no matches and exits 1 (`final-placeholder.log`).
- [x] V3 passes with affirmative `COMPARED` evidence for all 12 families: `EMAKI_REQUIRE_ORACLE=1 mise run test-verbose` exits 0 with 154/154 passing (`final-v3.log`), and `final-v3-counts.log` shows 12 COMPARED and 0 SKIPPED.
- [x] V4 passes: `mise run verify` exits 0 with 154/154 passing (`final-verify.log`), and `mise run build` exits 0 (`final-build.log`).
- [x] `gpui-component` is removed from `Cargo.toml`, `crates/emaki-gpui/Cargo.toml` and `Cargo.lock`, and `grep -rn gpui_component crates/` is empty (`final-dependency.log`, exit 0).
- [x] `emaki_gpui::kit` exports `DocumentViewPart`, `CodeEditorPart`, `RichEditorPart`, `DrawCanvasPart`, `LassoOverlay` and `StreamComposer`, and the demo composes them (`crates/emaki-gpui/src/kit/mod.rs`, `crates/emaki-gpui/src/app.rs`).
- [x] `THIRD_PARTY_NOTICES.md` records every adapted snippet, or states that none were adapted (section "GPUI kit references").
- [x] WASM items remain marked deferred.

Residual (observation only, not a criterion): the interactive demo has not been observed in a native window. That covers editor independence, lasso extraction and video play, pause and seek (`continuation-manual-observations.log`). Run `mise run run` manually in a GUI session to check these.

### Companion Plans (out of scope; `LassoOverlay` stays attachable through `LassoSurface`)
- [pdf-viewer-00-overview.md](./pdf-viewer-00-overview.md), [carousel-strip-00-overview.md](./carousel-strip-00-overview.md).

## Progress Log
- 2026-11-30: Overview revised for the GPUI-only, self-implemented scope (Revision 2 design). Sub-plans 01–15 created. No implementation yet.
- 2026-11-30 (session-998, Step 8): plans 13, 14 and 15 accepted, so all of sub-plans 01–15 are now accepted. Sub-plans are archived to `impl-plans/completed/` and the links above are repointed. Completion Criteria are ticked from gpui-port-15's evidence. WASM stays deferred.
