# Carousel Strip Drag-Pan — Plan Index (`strippan-*`, run 2026-11-30)

- **Design (source of truth)**: `design-docs/specs/design-carousel-strip.md` Revision 3–3.4. The plans follow §6.1 (config), §6.4 (wheel direction, lasso), §6.5 (`overview_pos`), §6.6 (drag-pan) and §7 (demo and isolated fixture). Step 3 accepted the design in comm-026342.
- **Resolved QA**: `design-docs/user-qa/carousel-strip-drag-pan-qa.md`. Q1 = A (the fields go directly on `StripConfig`). Q2 = A (the strip claims the press at press time and replays a valid sub-threshold click on release). Do not re-ask either question.
- **Issue**: `workflowInput:carousel-strip-drag-pan` (user request 2026-11-30; no GitHub issue).
- **Base**: `feat/gpui-migration` @ `5dbd45e`. No push.
- **Implementer**: GPT-6.1 Terra, one plan per native fanout branch. All dependency-ready plans in a wave start together on the same branch and working directory.
- **Out of scope**:
  - the `emaki-core::strip` reducer, `proofs/` (no Lean or oracle change);
  - `crates/emaki-gpui/src/app.rs` (the demo already uses `StripConfig::default()` at `app.rs:235` and must stay byte-identical to `5dbd45e`);
  - WASM, the legacy TypeScript tree (`src/`, `test/`, `examples/`);
  - new dependencies;
  - `spring.rs`, `tiers.rs`, `overview.rs` and `stack.rs`, which are reused read-only.
- **Completion (2026-11-30, session-1001)**: the integration review accepted all 5 plans (comm-026389). The final gate in `tmp/strippan-20261130/reconcile-wave-003/` passed: `EMAKI_REQUIRE_ORACLE=1 mise run verify` 238/238 with 14/14 oracle families COMPARED, 0 mismatches and 0 SKIPPED; `mise run formal:verify` exit 0; `mise run build` exit 0. Plan files move to `impl-plans/completed/strippan-NN-*.md`, and progress logs stay in `impl-plans/progress/`. This index and `strippan-20261130-dispatch.json` stay in `active/` as the run record. Manual GPUI observation (sentinel over occluding panes, click and context-menu replay, activation cancel, glide, Overview pan, wheel direction) has no automated coverage and is still open (AGENTS.md rule 6).

## Waves (DAG)

| Wave | Plan | dependsOn | Owns |
| --- | --- | --- | --- |
| 1 | `strippan-01-config-contract` | — | `carousel_strip.rs` (public types and config), `gesture.rs` module root, placeholder `gesture/machine.rs` and `gesture/placement.rs` |
| 2 | `strippan-02-gesture-machine` | 01 | `gesture/machine.rs`, `gesture/machine/tests.rs` |
| 2 | `strippan-03-gesture-placement` | 01 | `gesture/placement.rs`, `gesture/placement/tests.rs` |
| 2 | `strippan-04-readme` | 01 | `README.md` (GPUI kit section only) |
| 3 | `strippan-05-view-integration` | 02, 03 | `view.rs`, new `view/pan.rs`, `input.rs` |

All paths are under `crates/emaki-gpui/src/kit/carousel_strip/` unless stated otherwise. After each wave, serial reconciliation runs `mise run verify` on the combined tree. The workflow's reconcile node owns that step.

## Pinned cross-plan contracts

- **Public types** (plan 01, `carousel_strip.rs`): `PanButton { Left, Right, Middle }`, `PanModifiers { alt, shift, control, platform: bool }` (Default = all false), `PanTrigger { button, modifiers }`, `PanRelease { Free (default), SnapToColumn }`, `WheelDirection { System (default), Inverted }`.
- **`StripConfig`** gains `pan_triggers: Vec<PanTrigger>` (default `[Right + none, Left + alt]`), `pan_threshold: f32` (default `4.0`), `pan_release: PanRelease` (default `Free`) and `wheel_direction: WheelDirection` (default `System`).
- **`pub mod gesture`** (display-free). It contains `pub mod machine` (plan 02: state machine, triggers, velocity, glide, release ownership, claim gate) and `pub mod placement` (plan 03: display placement, basis conversion, hit-testing helpers, replay validity). Items are `pub`. The module is public like the existing `pub mod spring/tiers/overview/stack`, so wave-2 items are never `dead_code` before plan 05 wires them.
- **Module paths.** The design writes helpers as `gesture::<fn>`. They live at `gesture::machine::<fn>` and `gesture::placement::<fn>`. This is an internal path split only; names and signatures follow the design.
- Plans 02 and 03 do not depend on each other. Plan 05 composes them: `placement::click_still_valid(..) -> bool` feeds `machine::DragPan::release(.., click_valid)`, and `placement::hits_chrome(..) -> bool` feeds `machine::press_eligible` and `machine::claim_gate`.

## Common execution protocol (every plan)

1. **Fresh reads**: before each edit, re-read the target file and record `shasum -a 256 <file>` in your progress log. Record the hash again after the edit. If the pre-edit hash differs from the last hash you recorded, write `DRIFT <path>`, stop editing that file, and continue only on files you own.
2. **Ownership**: write only your plan's `writePaths`. If a file outside them needs a change, write the exact diff intent under `## Needs reconciliation` in your progress log. Do not make the change.
3. **Intent snapshot**: the first entry in the progress log quotes this plan's Acceptance Criteria verbatim. Never edit it afterwards.
4. **Progress log**: `impl-plans/progress/<planId>.md`, written only by you. It holds timestamped steps, hashes, every verification command with its exit code and the last 20 lines of output, and a final `STATUS: done|blocked` line with the reason.
5. **Commands**: only `mise run …` tasks or `mise x -- …` (AGENTS.md). Never bare `cargo`. No git commits, branches or worktrees; the workflow commits.
6. **Lints**: `clippy::all` and `unsafe_code` are deny. A narrow `#[allow]` needs a one-line reason. Every `*.rs` file stays under 1000 lines.
7. **Formatting**: format only your own files, with `mise x -- rustfmt --edition 2024 <files>`. Never run `mise run fmt`.
8. **Per-plan verification stays scoped to your files.** Sibling-owned failures go under `## Needs reconciliation`; do not fix them.

## Final integration gate (reconcile / integration review, after wave 3)

Run each command from the repository root, in the foreground, as `<cmd> > <abs log> 2>&1; echo "exit=$?"`. Record the exit code and the absolute log path for each.

1. `mise run formal:verify`, which must exit 0;
2. `EMAKI_REQUIRE_ORACLE=1 NEXTEST_SUCCESS_OUTPUT=immediate mise run verify`, which must exit 0. Its log must have a `lean_oracle: COMPARED family=<f> … mismatches=0` line for every registered family, including `strip`, and no `SKIPPED` oracle line;
3. `mise run build`, which must exit 0;
4. `git diff --exit-code 5dbd45e -- crates/emaki-gpui/src/app.rs proofs crates/emaki-core`, which must exit 0;
5. `wc -l` on every `crates/emaki-gpui/src/kit/carousel_strip/**/*.rs`, each under 1000 lines.

**Manual observations** (design §7) are recorded in the integration log as observed, or as "not observed (no native window)". This includes the first debug frame.

**Isolated occlusion fixture** (design §7, Revision 3.4): a throwaway patch in a scratch worktree, removed with `mise run worktree-clean <path>`. It is never committed and is never part of a plan's write set.

## Proved vs tested (unchanged by this run)

Drag-pan is tested only, through display-free tests in `gesture/*` and `input.rs`. It is not Lean-modelled. Its only reducer effects are the existing `SetCameraX`/`FocusColumn`, which are already proved and oracle-covered.
