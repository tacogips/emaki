# gpui-port-15-demo-integration

- **planId**: `gpui-port-15-demo-integration` · **planPath**: `impl-plans/active/gpui-port-15-demo-integration.md`
- **Wave (continuation run 2, session-996)**: 4, serial finalization (plans 05 and 10 are accepted at 3871ea2). Previous header: **Wave**: 4 (continuation session-995; serial finalization) · **dependsOn**: `gpui-port-05-core-protocol`, `gpui-port-06-lean-oracle`, `gpui-port-10-lasso-overlay`, `gpui-port-14-stream-composer`. Transitively this covers all of 01–14.
- **Design**: §3.10 (remove `gpui-component`), §3.7 (public API shape; demo uses only public exports; two independent `CodeEditorPart` instances = spike d native half), §4, §5 (`THIRD_PARTY_NOTICES.md`), §6 (gates V1, V3, V4).

## Intent & Context
This is the serial reconciliation plan. It:
- adds the public re-exports,
- rewrites the demo binary to compose only the public kit parts,
- deletes the legacy `gpui_component`-based views,
- removes `gpui-component` from the workspace,
- records attributions,
- runs the full gates,
- updates the overview plan's completion criteria truthfully.

## Non-goals
- No new part features. No WASM. No TypeScript changes. Do not touch `term.rs`; keep `term_view.rs` and `color.rs` unless they import `gpui_component` (they do not today).

## File-level changes
1. `crates/emaki-gpui/src/kit/mod.rs`: add `pub use` for `DocumentViewPart, DocumentSource, DocumentViewEvent, CodeEditorPart, CodeEditorConfig, CodeEditorEvent, RichEditorPart, RichEditorEvent, DrawCanvasPart, DrawCanvasEvent, LassoOverlay, LassoEvent, StreamComposer, ComposerKind, StreamComposerEvent, LassoSurface, LassoFrame, CustomElementRenderer, CustomElementRegistry, VideoFrameSource, FfmpegFrameSource`.
2. `crates/emaki-gpui/src/lib.rs`: remove `pub mod app; pub mod draw_canvas; pub mod rich_view;` and their re-exports. Keep `pub mod color; pub mod kit; pub mod term_view;`. Add `pub use kit::*;` only if it causes no name clashes; otherwise re-export the part types explicitly.
3. `crates/emaki-gpui/src/app.rs`: rewrite it as a thin demo workspace that uses only `emaki_gpui::kit` public items:
   - a mode switcher (`Cmd+1..5`) between Code (**two independent `CodeEditorPart`s side by side**), Document view (with `LassoOverlay` attached), Rich editor (with `LassoOverlay`), Draw canvas, and a Stream composer whose echo host demonstrates `start_stream`/`append_stream`/`finish_stream` on a timer;
   - keep `language_for_path`.
   - Delete `crates/emaki-gpui/src/rich_view.rs` and `crates/emaki-gpui/src/draw_canvas.rs` (legacy).
4. `crates/emaki-gpui/src/main.rs`: drop `gpui_component::{Root, init}`. Open the window with the workspace entity directly. Add an optional `--video <path>` argument for the manual playback demo.
5. Root `Cargo.toml`: remove the `gpui-component` workspace dependency and its comment.
   `crates/emaki-gpui/Cargo.toml`: remove `gpui-component.workspace = true`.
   `Cargo.lock`: updated by the next `mise run check-gpui` (do not run `cargo update`). Confirm `grep -c 'name = "gpui-component"' Cargo.lock` → 0.
6. `THIRD_PARTY_NOTICES.md`: add a section "GPUI kit references". List the files consulted per part (from plans 07–14 progress logs) and record every adapted snippet with source, license (Apache-2.0 for gpui-pre, gpui-component and gpui-base) and target file. If nothing was adapted, state "studied, not copied". Never adapt Zed GPL code.
7. **Do not edit `impl-plans/active/gpui-port-00-overview.md`.** In this plan's own `## Progress Log`, add a section "Overview criteria evidence". For each overview Completion Criterion, record the command, exit status and complete log path (or "not met" with the reason). The workflow finalization step transfers these ticks into the overview, keeping the WASM items deferred (overview Execution Protocol item 9).

## Pitfalls
- The demo must compile without any `gpui_component` symbol. `grep -rn gpui_component crates/` must be empty, including comments.
- Removing `gpui-component` may drop transitive features that gpui relied on (e.g. `font-kit`). If the build breaks, re-add only the specific `gpui`/`gpui_platform` features needed, in the existing per-target sections of `crates/emaki-gpui/Cargo.toml`, and log the reason.
- Format your own files with `mise x -- rustfmt --edition 2024 <files>`, then run `mise run fmt-check`. If it reports files outside this plan's paths, do not reformat them. Record them as a reconciliation blocker naming the file and its owning plan.
- Do not claim V3 from a plain `mise run verify`. V3 needs the required-oracle command and 12 COMPARED lines.

## Verification (each must exit 0 unless noted; save complete log paths in the progress log)
1. V1 (design §6): `mise run formal:verify > <v1-log> 2>&1; echo $? > <v1-log>.exit` → 0. Then
   `rg -n '(^[[:space:]]*(private[[:space:]]+)?axiom\b|\b(sorry|admit|native_decide)\b)' proofs/Main.lean proofs/Emaki.lean proofs/Emaki`
   must exit **1** (no matches). This covers `proofs/Main.lean`, which plan 06 edits and which the `formal:verify` scan does not cover. Exit 0 (a match) or exit 2 (a scan error) fails V1.
2. V3 (design §3.8, §6): `EMAKI_REQUIRE_ORACLE=1 mise run test-verbose > <v3-log> 2>&1; echo $? > <v3-log>.exit`. Use direct redirection, not a `| tee` pipe, so the recorded status is the test command's own status, which must be 0. Only after that, check the log: for **each** family in `doc history heightmap decor diff vim hop format rich canvas stream lasso`, `grep -c "lean_oracle: COMPARED family=<f> cases=[0-9]* mismatches=0" <v3-log>` → exactly 1, and `grep -c SKIPPED <v3-log>` → 0. A nonzero status, a missing or duplicated family, or any SKIPPED line fails V3. Record the command, the status file and the complete log path.
3. `mise run verify` (V4: fmt-check, workspace clippy `-D warnings`, all nextest)
4. `mise run build` (V4: links the `emaki-gpui` binary on macOS)
5. `EMAKI_FFMPEG_TESTS=1 mise x -- cargo nextest run -p emaki-gpui -E 'test(/kit::media/)' --no-capture` if ffmpeg is installed. Otherwise record "not run: ffmpeg missing".
6. `grep -rn gpui_component crates/ Cargo.toml` → no output; `grep -c 'name = "gpui-component"' Cargo.lock` → 0
7. `find crates -name '*.rs' -exec wc -l {} + | awk '$1>=1000 && $2!="total"'` → no output
8. Manual demo (record observations, not pass/fail claims): `mise run run`, or run the built binary. Check that the two code editors edit independently, that a lasso in the document view emits a selection, and that `--video <path>` plays, pauses and seeks.

## Done criteria
- Commands 1–4, 6 and 7 pass. 5 passes or is recorded as not run. The Progress Log contains the "Overview criteria evidence" section, hashes and complete log paths.

## Amendment 2026-11-30 (blocked-wave-scope-or-contract, round 2)
- Preventive, for the same root cause as the plan 12/13 blocker. This plan runs alone in its wave and owns the shared, gitignored Cargo directory `target`, listed in both writePaths and artifactRoots. It may write there only through the mise tasks in its verification (verify, test-verbose, build), and must not set CARGO_TARGET_DIR. Its V1/V3/V4 gates are unchanged. No other change.

## Continuation run 4 (2026-11-30, session-998)
- Wave 3, alone. It starts only after plan 14 is accepted and the serial post-wave-2 `mise run verify` exits 0. Plans 01–12 are accepted (12 at 4741f82). Plans 13 and 14 are accepted before this wave.
- No scope, path or gate change. Design §3.10 still removes `gpui-component` entirely, so no piece needs a justification. Current `gpui_component` users to remove: `crates/emaki-gpui/src/{app,main,rich_view,draw_canvas}.rs`, the root `Cargo.toml:30–35` (dependency and its comment) and `crates/emaki-gpui/Cargo.toml:15`.
- The demo must compose all six public parts: two `CodeEditorPart`s, `DocumentViewPart` + `LassoOverlay`, `RichEditorPart` + `LassoOverlay`, `DrawCanvasPart` and `StreamComposer`.
- Log every gate by direct redirection to `tmp/gpui-port-20261130/gpui-port-15-demo-integration/run4-<name>.log`, with the status in `run4-<name>.exit`.

## Amendment 2026-11-30 (blocked-wave-scope-or-contract, round 1, session-998)
- **Blocker** (implementation-wave-outcome wave-003, previousCheckpointCommit ed793d6): the required V1 gate `mise run formal:verify` runs `lake build Emaki oracle` in `proofs/` (mise.toml:59-63). That writes the generated Lean build output under `proofs/.lake/build`, which was outside this plan's writePaths and artifactRoots. Evidence: `tmp/gpui-port-20261130/gpui-port-15-demo-integration/run4-readiness.log`.
- **Decision**: add `proofs/.lake/build` to this plan's writePaths **and** artifactRoots. It is the canonical, gitignored lake output (`proofs/.gitignore`: `/.lake/`) and holds `proofs/.lake/build/bin/oracle`, which V3 needs. This follows the accepted plan 06 round-1 precedent. Plan 06 is accepted and no other pending plan owns this path, so plan 15 is its single owner.
- Write `proofs/.lake/build` **only** indirectly, through `mise run formal:verify` (or `mise run formal:build`). Never edit or delete files there by hand. Do not edit any `proofs/**/*.lean`, `proofs/lakefile.toml` or `proofs/lake-manifest.json`. If the gate would modify a tracked file under `proofs/`, stop and report it as a blocker.
- Scope, contract, tests, gates (V1/V3/V4) and done criteria are unchanged. Plans 13 and 14 are accepted by integration review in session-998 (wave-001 and wave-002). They are dependencies, not edit targets.

## Amendment 2026-11-30 (blocked-wave-scope-or-contract, round 2, session-998)
- **Blocker** (implementation-wave-outcome wave-004, previousCheckpointCommit 6f3b7d1): "An accessible native demo window". The worker ran `target/debug/emaki-gpui --video …` in the foreground. Computer-use inventory did not list the process, and selection by name or binary path returned "Invalid app", so editor independence, lasso extraction and video play/pause/seek could not be observed. Evidence: `tmp/gpui-port-20261130/gpui-port-15-demo-integration/continuation-manual-observations.log`.
- **Decision (contract clarification, no scope change)**: Verification item 8 (manual demo) has always been *observation-only*: "record observations, not pass/fail claims". It is **not** in the Done criteria, which are "Commands 1–4, 6 and 7 pass. 5 passes or is recorded as not run." When no accessible native UI session exists, the worker records item 8 as **"not observed: no accessible native window"**, cites the evidence log and the attempted command, and **does not report a blocker**. It also must not claim the interactions passed. The interactive behaviours stay covered by the display-free tests of plans 07–14 and remain listed as an unverified residual for the operator's own manual run.
- **Remaining work for the rerun**: do not change source. First check that the source still matches the recorded hashes (`shasum -a 256 -c tmp/gpui-port-20261130/gpui-port-15-demo-integration/final-sha256.txt` → exit 0). If any hash drifted, rerun the full gates 1–7. Otherwise reuse the final gate logs (`final-v1`, `final-placeholder`, `final-v3` and `final-v3-counts`, `final-verify`, `final-build`, `final-ffmpeg`, `final-dependency`, `final-size`). Then complete the Progress Log "Overview criteria evidence" section, with command, exit status and full log path for each overview criterion. Mark item 8 "not observed" as above. Finally report `implementation_blocked: false`.
- Paths, gates, the design and done criteria are unchanged. The overview file is still not edited by this plan. **This is the final amendment round (maxAmendmentRounds 2).**

## Progress Log
(worker appends here)

### Implementation and Overview criteria evidence (session-998 resumed)

- Integrated public kit re-exports and a native demo with two independent code editors, document and rich lasso overlays, editable canvas, timed stream echo, and optional `--video`. Removed the legacy views and the dependency. Source hashes: `tmp/gpui-port-20261130/gpui-port-15-demo-integration/{pre-edit.sha256,final-sha256.txt}`; intended hunks and fresh reads: `edit-intent-*.txt`, `edit-*-before.txt` and `pre-edit-content.txt` in that directory. Preexisting plan 13/14 changes were preserved.
- V1: `mise run formal:verify` exit 0, `final-v1.log`; placeholder `rg -n '(^[[:space:]]*(private[[:space:]]+)?axiom\b|\b(sorry|admit|native_decide)\b)' proofs/Main.lean proofs/Emaki.lean proofs/Emaki` exit 1 (no matches), `final-placeholder.log`.
- V3: `EMAKI_REQUIRE_ORACLE=1 mise run test-verbose` exit 0, 154 passed, `final-v3.log`; per-family grep and SKIPPED check exit 0, `final-v3-counts.log` (12 distinct families once each, zero SKIPPED).
- V4: `mise run verify` exit 0, 154 passed, `final-verify.log`; `mise run build` exit 0, `final-build.log`. An earlier clippy failure in `run5-verify.log` was fixed and all final gates rerun.
- `EMAKI_FFMPEG_TESTS=1 mise x -- cargo nextest run -p emaki-gpui -E 'test(/kit::media/)' --no-capture` exit 0, 19 passed, `final-ffmpeg.log`.
- `! grep -rn gpui_component crates/ Cargo.toml && test "$(grep -c 'name = "gpui-component"' Cargo.lock)" = 0` exit 0, `final-dependency.log`. Rust source size check `find crates -name '*.rs' -exec wc -l {} + | awk '$1>=1000 && $2!="total"'` produced no matches, `final-size.log`, exit 0 via empty-output assertion.
- Manual demo observation: not run; interactive editor, lasso and video playback remain unobserved in this session. Build and automated tests do not establish those visual interactions.

#### Overview criteria evidence

All log names below are under `tmp/gpui-port-20261130/gpui-port-15-demo-integration/`; each has a corresponding `.exit` file.

- Sub-plans 01–14 report done: **not established** by progress logs; `for f in impl-plans/active/gpui-port-{01,02,03,04,05,06,07,08,09,10,11,12,13,14}-*.md; do rg -n 'Progress Log|accepted|done' "$f"; done` exit 0, `final-predecessors.log`. The dispatch records predecessors accepted; finalization owns their status reconciliation.
- V1: `mise run formal:verify` exit 0, `final-v1.log`, plus placeholder scan exit 1, `final-placeholder.log`.
- V3: `EMAKI_REQUIRE_ORACLE=1 mise run test-verbose` exit 0, `final-v3.log`; 12-family count check exit 0, `final-v3-counts.log`.
- V4: `mise run verify` and `mise run build` exit 0, `final-verify.log` and `final-build.log`.
- Dependency removal: `! grep -rn gpui_component crates/ Cargo.toml && test "$(grep -c 'name = "gpui-component"' Cargo.lock)" = 0` exit 0, `final-dependency.log`.
- Public exports and demo composition: `rg -n` for kit re-exports and constructors, exit 0, `final-criteria.log`.
- Third-party notices: `rg -n 'GPUI kit references|studied, not copied|no snippets were adapted' THIRD_PARTY_NOTICES.md` exit 0, `final-criteria.log`.
- WASM deferred: `rg -n 'WASM|wasm' impl-plans/active/gpui-port-00-overview.md` exit 0, `final-criteria.log`; overview not edited.

Formal review and overview finalization are downstream. Lean proves the modeled invariants; GPUI interactions and concrete codecs are tested, not proved.

### Continuation: manual demo attempt

- Ran `target/debug/emaki-gpui --video '/System/Library/Desktop Pictures/.wallpapers/Tahoe Day/Tahoe Day.mov'` in a foreground terminal session. The process stayed running, but the computer-use inventory did not expose its window; selecting the app by binary path and name both returned `Invalid app`. The process was interrupted and the terminal session ended; its exit status was not captured. Complete observations: `tmp/gpui-port-20261130/gpui-port-15-demo-integration/continuation-manual-observations.log`; process output: `tmp/gpui-port-20261130/gpui-port-15-demo-integration/manual-demo.log`.
- The editor independence, lasso extraction, and video play/pause/seek checks remain unobserved. They require an accessible native demo window. No source changed during this continuation; the prior final source hashes still match.

### Overview criteria evidence: final amendment

Source identity: `shasum -a 256 -c tmp/gpui-port-20261130/gpui-port-15-demo-integration/final-sha256.txt` exit 0; complete log `tmp/gpui-port-20261130/gpui-port-15-demo-integration/round2-source-check.log`. The source-matched final logs are reused as authorized by the amendment.

- Sub-plans 01–14 report done in progress logs: **not established**; `for f in impl-plans/active/gpui-port-{01,02,03,04,05,06,07,08,09,10,11,12,13,14}-*.md; do rg -n 'Progress Log|accepted|done' "$f"; done` exit 0; complete log `tmp/gpui-port-20261130/gpui-port-15-demo-integration/final-predecessors.log`. Dispatch records the predecessors accepted; workflow finalization reconciles the overview.
- V1: `mise run formal:verify` exit 0; complete log `tmp/gpui-port-20261130/gpui-port-15-demo-integration/final-v1.log`. `rg -n '(^[[:space:]]*(private[[:space:]]+)?axiom\b|\b(sorry|admit|native_decide)\b)' proofs/Main.lean proofs/Emaki.lean proofs/Emaki` exit 1 (expected, no matches); complete log `tmp/gpui-port-20261130/gpui-port-15-demo-integration/final-placeholder.log`.
- V3: `EMAKI_REQUIRE_ORACLE=1 mise run test-verbose` exit 0; complete log `tmp/gpui-port-20261130/gpui-port-15-demo-integration/final-v3.log`. Per-family count and SKIPPED checks exit 0, 12 compared and zero skipped; complete log `tmp/gpui-port-20261130/gpui-port-15-demo-integration/final-v3-counts.log`.
- V4: `mise run verify` exit 0, complete log `tmp/gpui-port-20261130/gpui-port-15-demo-integration/final-verify.log`; `mise run build` exit 0, complete log `tmp/gpui-port-20261130/gpui-port-15-demo-integration/final-build.log`.
- Dependency removal: `! grep -rn gpui_component crates/ Cargo.toml && test "$(grep -c 'name = "gpui-component"' Cargo.lock)" = 0` exit 0; complete log `tmp/gpui-port-20261130/gpui-port-15-demo-integration/final-dependency.log`.
- Public exports and demo: `rg -n 'pub use|CodeEditorPart::new|DocumentViewPart::new|RichEditorPart::new|DrawCanvasPart::new|LassoOverlay::new|StreamComposer::new' crates/emaki-gpui/src/kit/mod.rs crates/emaki-gpui/src/app.rs` exit 0; complete log `tmp/gpui-port-20261130/gpui-port-15-demo-integration/round2-exports.log`.
- Notices: `rg -n 'GPUI kit references|studied, not copied|no snippets were adapted' THIRD_PARTY_NOTICES.md` exit 0; complete log `tmp/gpui-port-20261130/gpui-port-15-demo-integration/round2-notices.log`.
- WASM deferred: `rg -n 'WASM|wasm' impl-plans/active/gpui-port-00-overview.md` exit 0; complete log `tmp/gpui-port-20261130/gpui-port-15-demo-integration/round2-wasm.log`. The overview was not edited by this plan.

Manual demo: **not observed: no accessible native window**. The attempted `target/debug/emaki-gpui --video '/System/Library/Desktop Pictures/.wallpapers/Tahoe Day/Tahoe Day.mov'` and inaccessible-window observations are recorded in `tmp/gpui-port-20261130/gpui-port-15-demo-integration/continuation-manual-observations.log`; no interactive pass is claimed. Formal integrity and integration reviews and overview finalization remain downstream.
