# PDF Viewer + Carousel Strip — Plan Index (`pdfstrip-*`, run 2026-11-30)

- **Design (source of truth)**: `design-docs/specs/design-pdf-viewer.md` (Revision 2, §7–§16) and `design-docs/specs/design-carousel-strip.md` (Revision 2, §4–§10). Non-blocking defaults are in `design-docs/user-qa/pdf-strip-qa.md`.
- **Issue**: TASK-PDF-002..009 (`pdf-viewer-00-overview.md`) and TASK-STRIP-001..003 (`carousel-strip-00-overview.md`). There is no external issue.
- **Implementer**: GPT-6.1 Terra, one plan per native fanout branch. All dependency-ready plans in a wave start together on the same branch and working directory.
- **Out of scope**: `emaki-wasm`, the web frontend, legacy TypeScript (`src/`, `test/`, `examples/`), terminal emulation, wasm32 gates, and a serde feature on the strip.

- **Completion (2026-11-30, session-999)**: integration-review accepted all 15 plans (comm-026299, 0 blocking findings). Plan files moved to `impl-plans/completed/pdfstrip-NN-*.md`, and progress logs stay in `impl-plans/progress/`. This index and `pdfstrip-20261130-dispatch.json` stay in `active/` as the run record that the dispatch manifest and the two overviews reference.

## Waves (DAG)

| Wave | Plan | dependsOn |
| --- | --- | --- |
| 1 | `pdfstrip-01-workspace-scaffold` | — |
| 1 | `pdfstrip-02-lean-strip-oracle` | — |
| 2 | `pdfstrip-03-page-core` | 01 |
| 2 | `pdfstrip-04-strip-core` | 02 |
| 2 | `pdfstrip-05-hayro-spike` | 01 |
| 2 | `pdfstrip-06-kit-hooks` | 01 |
| 3 | `pdfstrip-07-page-images` | 03 |
| 3 | `pdfstrip-08-pdf-hayro` | 03, 05 |
| 3 | `pdfstrip-09-pdf-cache-overlay` | 03, 05 |
| 3 | `pdfstrip-10-strip-helpers` | 01, 04 |
| 4 | `pdfstrip-11-strip-view` | 04, 10 |
| 4 | `pdfstrip-12-catalog-view` | 09 |
| 4 | `pdfstrip-13-reader-view` | 09 |
| 5 | `pdfstrip-14-pdf-embeds` | 06, 12, 13 |
| 6 | `pdfstrip-15-demo-integration` | 07, 08, 11, 14 |

After each wave, serial reconciliation runs `mise run verify` on the combined tree before the next wave starts. The workflow's reconcile node owns that step.

## Crate dependency summary (fixed by plan 01; no later plan edits a manifest)
- `emaki-page-core` → `emaki-core`.
- `emaki-page-images` → `emaki-core`, `emaki-page-core`, `image`, `serde`, `serde_json`.
- `emaki-pdf-hayro` → `emaki-core`, `emaki-page-core`, `hayro`, `hayro-interpret`.
- `emaki-pdf-gpui` → `emaki-core`, `emaki-page-core`, `gpui`, `image`. `image` is needed to build `image::Frame` for `gpui::RenderImage`.
- `emaki-gpui` adds `emaki-page-core`, `emaki-page-images`, `emaki-pdf-hayro` and `emaki-pdf-gpui`.

## Common execution protocol (every plan)

1. **Fresh reads**: before each edit, re-read the target file and record its SHA-256 (`shasum -a 256 <file>`) in your progress log. After the edit, record the new hash. If the pre-edit hash differs from the last hash you recorded, a sibling or a reconcile step changed the file. Stop editing that file, record `DRIFT <path>` in the log, and continue only on files you own.
2. **Ownership**: write only your plan's `writePaths`. If a file outside them needs a change, record the need in your progress log under `## Needs reconciliation` with the exact diff intent. Do not make the change.
3. **Intent snapshot**: the first entry in your progress log quotes this plan's Acceptance Criteria verbatim. Do not change it later.
4. **Progress log**: `impl-plans/progress/<planId>.md`, written only by you. It holds: a timestamped step list, the hashes, each verification command with its exit code and the last 20 lines of output, and a final `STATUS: done|blocked` line with the reason.
5. **Commands**: only `mise run …` tasks (AGENTS.md). Never bare `cargo`. No git commits, branches or worktrees. The workflow commits.
6. **Lints**: `clippy::all` and `unsafe_code` are deny. A narrow `#[allow]` needs a one-line reason. Every `*.rs` file stays under 1000 lines.
7. **Per-plan verification is scoped to your files**: use `mise run check-pkg <crate>` / `mise run check-gpui` / `mise run verify:fast`, plus the filtered tests named in your plan. Workspace-wide `mise run verify`, `mise run fmt` and `mise run build` belong to reconciliation. You may run `mise run verify` read-only. Report sibling-owned failures under `## Needs reconciliation` and do not fix them.
8. **Lean builds are serialized**: only plans 02 (wave 1) and 15 (wave 6) run `mise run formal:verify`. Both declare the gitignored `proofs/.lake/build` as an artifact root. Plans 03 and 04 reuse the wave-1 oracle binary with `EMAKI_REQUIRE_ORACLE=1 mise x -- cargo nextest run -p <crate> --no-capture`.
9. **Formatting**: format only your own files with `mise x -- rustfmt --edition 2024 <your files>`. Never run `mise run fmt`, because it rewrites every file.
