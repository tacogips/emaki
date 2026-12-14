# Editor Scene Adapter Review (`odin/editor_scene`)

Reviewed against: `ODIN-PACKAGES.md`, `.agents/skills/odin-package-design/SKILL.md`, `odin/editor/review.md`, `odin/editor_scene/design.md`, `odin/editor_scene/implementation.md`, `odin/editor_scene/tests.md`, `odin/editor_scene/scene.odin`, `odin/editor_scene/scene_test.odin`, `odin/editor/editor.odin`, `odin/editor/proofs/Editor.lean`, `odin/editor/editor.qnt`, `odin/editor/replay/main.odin`, and caller updates in `odin/metalview/{frame,input,view}.odin`, `odin/mac/{geometry,host}.odin`, and `tests/editor_integration/{scene_test,native_test}.odin`.

## Verdict: APPROVED WITH MINOR FINDINGS

Every functional parity, dependency-boundary, memory-safety, consumer-build, and formal-verification gate passed cleanly on independent foreground execution with Odin `dev-2026-12-nightly:709b1cf` on macOS Metal (`ODIN_TEST_FAIL_ON_BAD_MEMORY=true` and `-vet` enabled throughout). No blocking functional, ownership, invariant, or package-boundary defects were found. Only low-severity documentation and test-hardening items remain for optional follow-up.

---

## Independent Verification Evidence

All commands were executed independently from the repository root in the foreground with complete combined logs stored under `.raven/editor-scene-review/`. No GUI windows were launched and `mise.toml` was not modified.

| Check | Command | Exit | Summary | Log |
| --- | --- | --- | --- | --- |
| Boundary & adapter tests | `mise run verify:editor-boundary` | `0` | `odin/document`, `odin/editor`, `odin/rich_commands` exclude `vendor/gekko`; `odin/editor_scene` requires `odin/editor` + `vendor/gekko/ui` and excludes `vendor/gekko/{metal,window}`; `odin/editor_scene` passed 15/15 tests (`-vet`, memory tracking clean) | `.raven/editor-scene-review/verify-editor-boundary.log` |
| Editor package tests | `mise exec -- odin test odin/editor -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/editor-scene-review/editor-test` | `0` | 102/102 tests passed (48.974ms), memory tracking clean | `.raven/editor-scene-review/editor.log` |
| Rich commands tests | `mise exec -- odin test odin/rich_commands -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/editor-scene-review/rich-commands-test` | `0` | 72/72 tests passed (180.085ms), memory tracking clean | `.raven/editor-scene-review/rich-commands.log` |
| Editor integration tests | `mise exec -- odin test tests/editor_integration -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/editor-scene-review/editor-integration-test` | `0` | 6/6 tests passed (19.156ms), including `drag_projects_selection`, Darwin `shaped_drag_second_line`, and new `reverse_drag_layout_change_redraws_and_repositions_selection` | `.raven/editor-scene-review/editor-integration.log` |
| Metalview tests | `mise exec -- odin test odin/metalview -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/editor-scene-review/metalview-test` | `0` | 108/108 tests passed (4.949s), memory tracking clean | `.raven/editor-scene-review/metalview.log` |
| Mac host unit tests | `mise exec -- odin test odin/mac -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/editor-scene-review/mac-test` | `0` | 31/31 tests passed (100.993ms), headless, memory tracking clean | `.raven/editor-scene-review/mac.log` |
| Mac host release link | `mise exec -- odin build odin/mac -vet -o:speed -out:.raven/editor-scene-review/emaki` | `0` | Linked cleanly without launching (only macOS `ld` duplicate `-lobjc` warning) | `.raven/editor-scene-review/mac-build.log` |
| Headless physical absence (`editor`) | Isolated copy under `.raven/editor-scene-review/headless/odin` (confirmed `! -e .../headless/vendor/gekko`): `odin build ... -build-mode:obj -no-entry-point` and `odin test ... -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` | `0` / `0` | Obj build succeeded cleanly; 102/102 tests passed (92.589ms) | `.raven/editor-scene-review/editor-absent-obj.log`, `.raven/editor-scene-review/editor-absent-test.log` |
| Headless physical absence (`rich_commands`) | Same isolated tree without `vendor/gekko`: `odin build ... -build-mode:obj -no-entry-point` and `odin test ... -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` | `0` / `0` | Obj build succeeded cleanly; 72/72 tests passed (390.558ms) | `.raven/editor-scene-review/rich_commands-absent-obj.log`, `.raven/editor-scene-review/rich_commands-absent-test.log` |
| Absent-vendor negative control (`editor_scene`) | `mise exec -- odin build .raven/editor-scene-review/headless/odin/editor_scene -build-mode:obj -no-entry-point -out:.raven/editor-scene-review/editor-scene-absent.o` | `1` (expected) | Failed with `Path does not exist: ../../vendor/gekko/ui`, confirming the isolated tree cannot reach repository `vendor/gekko` | `.raven/editor-scene-review/editor-scene-absent-negative.log` |
| Formal & integration task | `mise run test:editor-integration` | `0` | Passed `verify:editor-boundary`, `odin/editor` (102/102), `tests/editor_integration` (6/6), Lean axiom audit (`45 declarations, 24 theorems, only propext/Classical.choice/Quot.sound`), Quint check, and 100-trace ITF replay (`No violation found`, `leaks=0 bad_frees=0`) | `.raven/editor-scene-review/test-editor-integration.log` |

*Coordinator handoff:* Full repository suite (`mise run test`) remains coordinator-owned per task instructions.

---

## Independent Audit Against Sources

### 1. Package Boundary, Removal & Caller Scope
- **Original files removed:** `odin/editor/scene.odin` and `odin/editor/scene_test.odin` are gone from `odin/editor/`; no coordinator deletion note is required.
- **Dependency closure:**
  - `odin/editor` closes over `odin/{decor,document,editor,heightmap,highlight,vim}` (zero Gekko imports).
  - `odin/rich_commands` retains its `odin/editor` test comparison in `odin/rich_commands/commands_test.odin` and closes without any `vendor/gekko` dependency.
  - `odin/editor_scene` imports only `core:math`, `../document`, `../editor`, `../heightmap`, and `../../vendor/gekko/ui` (plus `core:testing`, `core:unicode/utf8` in `scene_test.odin`), with no `vendor/gekko/metal` or `vendor/gekko/window` imports, no reverse imports, no compatibility aliases, and no duplicated code.
- **Callers:** Only the listed callers (`odin/metalview/{frame,input,view}.odin`, `odin/mac/{geometry,host}.odin`, `tests/editor_integration/{scene_test,native_test}.odin`) were updated to import `editor_scene` while preserving `editor.Engine` calls, `metalview.Style.editor` field naming, and call ordering. No stale `editor.Adapter` / `editor.Shaper` / `editor.Style` / `editor.adapter_*` code references remain in `odin/` or `tests/`.

### 2. Functional Parity & Reviewed Invariants
Line-by-line comparison of original `odin/editor/scene.odin` against `odin/editor_scene/scene.odin` confirms exact semantic preservation:
- **Public engine access & readiness checks:** Direct field accesses (`eng.doc`, `eng.hm`, `eng.selection`, `eng.revision`, `eng.scroll_top`, `eng.viewport_height`) were replaced cleanly with existing public getters (`editor.engine_doc`, `editor.engine_heightmap`, `editor.engine_selection`, `editor.engine_revision`, `editor.engine_scroll_top`, `editor.engine_viewport_height`) and setters (`editor.engine_set_selection`, `editor.engine_set_viewport_height`, `editor.engine_scroll_by`). Private `check(eng)` at the entry of `adapter_add` (line 142) and before `ui.commit_frame` in `adapter_commit` (line 286) is preserved via `_ = editor.engine_revision(eng)`, which invokes `check(e)`. Calling checked getters in `adapter_needs_redraw` is strictly safer on unready engines and identical on initialized engines.
- **Frame transaction (Invariant 1):** `adapter_build` -> `adapter_add` (`push_clip` -> focusable `.Ordinary` target -> non-pickable decorations -> `pop_clip` -> stage) -> `adapter_commit` (`ui.commit_frame`, discard on error, publish then deliver on success) is unchanged. `adapter_publish` applies positive `st.vh` only after commit, updates `Drawn`, and clears `redraw` prior to delivery.
- **Invalidation & `editor/review.md` fixes (Invariant 2):** `Drawn.hm_rev` tracking via `heightmap.revision(editor.engine_heightmap(eng))` is preserved in both `adapter_publish` (line 318) and `adapter_needs_redraw` (line 104).
- **Geometry & `editor/review.md` fixes (Invariant 3):** `selection_rect`, `caret_rect`, `adapter_hit` (including `f32_prev(scroll + c.height)`, block-space hit mapping, line-length bounding before line-start addition, UTF-8 scalar clamping, LF end marker on empty rows), and `clip_rect` (including the final `if !ui.rect_valid(out) {return {}, false}` overflow guard at line 278) are unchanged.
- **Delivery (Invariant 4):** `adapter_deliver`, `adapter_pointer_{down,move,up,cancel}`, `adapter_effect` (focus/blur/down/move/up/cancel, read-only selection, foreign/NO_ID filtering), and `adapter_wheel` (window pick, finite checks, handled even at scroll limit, redraw on movement) are unchanged.

### 3. Ownership & Allocation Behavior
- `Adapter` owns only plain value fields (`Staged`, `Drawn`, `Style`, `ui.Rect`, booleans, `ui.ID`, `uint`); it holds no `^editor.Engine`, no owned text copies, and no heap buffers.
- Every public `editor.engine_*` getter used by `editor_scene` returns a borrowed pointer into engine-owned fields or a scalar/struct value with zero allocations.
- `Delivery` remains stack-allocated within synchronous `ui.deliver`.
- All 334 executed tests across `editor_scene`, `editor`, `rich_commands`, `editor_integration`, `metalview`, and `mac` passed under `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` with zero leaks and zero bad frees.

### 4. Unit & Integration Test Coverage
- **Retained unit tests (`odin/editor_scene/scene_test.odin`):** All 15 original test procedures and their assertions are retained verbatim (`frame_publishes_target_geometry_and_viewport`, `focus_down_drag_outside_and_up`, `selection_rectangles_clip_to_text_bands`, `caret_follows_focus_and_blur`, `cancel_ends_drag_without_blur`, `target_removal_delivers_cancel_and_blur`, `failed_frame_keeps_prior_geometry`, `wheel_routes_through_pick_and_scrolls_downward`, `overlapping_targets_pick_the_top_editor`, `failed_and_interior_hits`, `read_only_editor_still_selects`, `wide_selection_is_clipped_to_content_and_lf_marker_on_empty_rows`, `document_not_dependent_on_ui_types`, `layout_revision_and_block_hits`, `overflowing_clip_is_rejected`). Only package qualification, local `sel`/`nan32` helpers, and explicit `err == .None` / `applied` assertions changed.
- **Independent integration test (`tests/editor_integration/scene_test.odin:61-110`):** `reverse_drag_layout_change_redraws_and_repositions_selection` satisfies every requirement in `design.md`: uses only public `editor`, `editor_scene`, `heightmap`, `document`, and `ui` APIs; exercises reverse drag `(34,25) -> (26,25)` to directed `Selection{4, 3}` (`"B"`), capture release, redraw/clean transitions, `heightmap.set_blocks` with `above = 4` leaving engine revision unchanged while renewing redraw, expected selection command rect `ui.Rect{26, 24, 8, 20}` derived independently from fixture constants, and deterministic `defer` cleanup.

### 5. Formal Model & Proof Correspondence
- `odin/editor/editor.odin`, `odin/editor/editor.qnt`, `odin/editor/proofs/Editor.lean`, and `odin/editor/replay/main.odin` are untouched.
- Independent execution of `mise run test:editor-integration` verified `Editor.lean` (24 theorems, zero `sorry`, standard axioms only), `editor.qnt` typecheck, and 100-trace ITF replay against the real `editor.Engine` with `leaks=0 bad_frees=0`.
- **Proof boundary:** Lean covers unbounded `Nat` scalar-boundary snapping and replacement-selection safety; Quint + replay covers bounded `editor.Engine` transitions. Neither models `editor_scene` pixel geometry, UI effect delivery, or native CoreText/Metal resource lifetimes, which are verified by the unit, integration, `metalview`, and `mac` test suites above.

---

## Actionable Findings

### Low

1. **Outdated "unverified / not run" status in `odin/editor_scene/implementation.md` and `odin/editor_scene/tests.md`**
   - **Location:** `odin/editor_scene/implementation.md:3,17-30`, `odin/editor_scene/tests.md:3-18,32`.
   - **Issue:** Both documents still report that no builds or tests were run due to tool restrictions in earlier turns, and `tests.md` flags `(26,24,8,20)` in `reverse_drag_layout_change_redraws_and_repositions_selection` as an unverified "likeliest first failure" (independent execution confirmed it compiles under `-vet` and passes cleanly).
   - **Action:** Refresh `implementation.md` and `tests.md` with the verified results and `.raven/editor-scene-review/` evidence if workflow docs are finalized before merge.

2. **No explicit zero-allocation assertion test for `editor_scene` steady-state hot paths**
   - **Location:** `odin/editor_scene/scene_test.odin`, noted in `odin/editor_scene/tests.md:13-17`.
   - **Issue:** While source audit confirms zero allocations in the adapter itself and `ODIN_TEST_FAIL_ON_BAD_MEMORY=true` confirms zero leaks/bad frees, no unit test wraps steady-state `adapter_build` / `adapter_commit` / `adapter_pointer_*` / `adapter_wheel` calls with a `mem.Tracking_Allocator` to assert zero unexpected heap allocations once `ui.Window` capacities are warm.
   - **Action:** Add a small steady-state allocation-count test in `odin/editor_scene/scene_test.odin` in a follow-up test pass to lock in the zero-allocation adapter contract.

### Informational

3. **Stale documentation references to `scene.odin` / `editor.Adapter` in out-of-scope files**
   - **Location:** `odin/editor/editor.odin:7` (`scene.odin holds the Gekko adapter`), `odin/metalview/design.md:20,26,68,75`, `odin/metalview/implementation.md:29,60`, `odin/mac/design.md:29`.
   - **Note:** Correctly left untouched in this task because edits outside `odin/editor_scene` and listed compile call sites were out of scope; worth updating when those docs are next revised.
