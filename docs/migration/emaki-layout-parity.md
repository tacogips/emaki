# Editable Layout Publication Parity Design

This design specifies wiring `odin/rich_layout` `plan_frame` and `line_text` into `odin/rich_editor` and the editable Rich and Code panes of `odin/workspace_host`. It waits for independent Neon approval before any source edit begins.

## Rust Baseline and Parity Scope

The pinned Rust baseline in `ODIN-PARITY.md` is `6937479572a8e8fa83aecd514469fa73a44d409d`. Relevant reference files read via `git show` are `crates/emaki-gpui/src/kit/layout.rs`, `crates/emaki-gpui/src/kit/lasso_surface.rs`, `crates/emaki-gpui/src/kit/rich_editor/view.rs`, and `crates/emaki-gpui/src/kit/code_editor.rs`.

In the Rust baseline, both `RichEditorPart` and `CodeEditorPart` own a `SurfaceState`, invalidate it on edits, scrolls, and layout-affecting actions, and implement `LassoSurface`. Their `lasso_frame` delegates to `SurfaceState::frame(&live_inputs, line_to_block)` with a non-zero monotonic revision, and their `block_text` checks `SurfaceState::is_current(revision, &live_inputs)` before returning logical line text without its trailing LF.

In the current Odin codebase, `odin/rich_layout/surface.odin` already implements `invalidate`, `current_revision`, `is_revision_current`, `plan_frame`, `frame_destroy`, and `line_text` under `odin/rich_layout/frame-design.md`. However, three integration gaps remain.

1. `rich_editor.Panel` does not call `rl.invalidate(&p.plan)` on `bump`, invalid `configure`, or failed `build_locked`, and does not expose `plan_frame` or `line_text`.
2. `odin/workspace_host/lasso.odin` (`lasso_project_rich`) duplicates line splitting, calls `rl.clip_rows` and `rl.snapshot_to_targets` manually, passes a zero revision (`ll.Frame_Source{0, src}`) to `ll.convert`, and slices `view.text` directly instead of calling `rich_editor.plan_frame` and `rich_editor.line_text`.
3. The Code pane in `odin/workspace_host` has no `rl.Plan` or `rl.Workspace`. Instead `code.odin` re-shapes every painted syntax slice a second time through `lasso_slice` in `lasso.odin`, and `lasso_current` unconditionally returns `true` for Code panes.

Intentional differences preserved from `odin/rich_layout/frame-design.md` are checked `u64` revision exhaustion returning `.Overflow` instead of Rust saturation, and `rl.Plan` clipping visible rows and media during `build` rather than projecting unclipped media verbatim.

## Core Invariant

`plan_frame` and `line_text` succeed if and only if the owning `rl.Plan` is live and not invalidated, its recorded `Inputs` equal the pane's live `Inputs`, and for `line_text` the requested revision equals the plan's latest published revision. Any edit, invalidating scroll, resize, IME mark or projection switch, explicit invalidation, or failed layout build immediately rejects every prior revision stamp. No zero-revision frame is ever passed to `ll.convert`.

## Package Boundaries and Ownership

All existing package boundaries and public APIs remain intact.

- `odin/editable_lasso` stays portable with zero Darwin, `vendor/gekko`, or `odin/rich_layout` imports.
- `odin/rich_layout` keeps `Plan`, `Workspace`, `Frame`, `invalidate`, `plan_frame`, `frame_destroy`, and `line_text` with no new imports. `odin/rich_layout/surface.odin` guards `a.procedure == nil` in `plan_frame` by returning `.Invalid_Data` before allocating.
- `odin/rich_editor` owns `Panel.plan` and `Panel.work` and exposes revision-checked surface publication over them.
- `odin/workspace_host` composes `rich_editor`, `rich_layout`, `lasso/layout`, and `editable_lasso` for both Rich and Code panes.

## Rich Editor Panel Integration

Changes stay within `odin/rich_editor/panel.odin` and `odin/rich_editor/layout.odin`.

### Explicit Plan Invalidation

1. In `bump` (`odin/rich_editor/panel.odin`), call `rl.invalidate(&p.plan)` alongside `p.built = false`. Because `bump` runs on document edits, `load_document`, scroll updates, selection or style changes, composition transitions, `Event{kind = .Invalidate}`, and `configure` changes, `p.plan` is revoked synchronously whenever panel state changes.
2. In `configure` (`odin/rich_editor/layout.odin`), keep the early `.Invalid` rejection completely non-mutating. When validated inputs yield `!p.vp_valid` (empty text area or empty text clip), call `rl.invalidate(&p.plan)` together with `p.built = false`.
3. In `build_locked` (`odin/rich_editor/layout.odin`), call `rl.invalidate(&p.plan)` in the `defer` block whenever `!completed`. Any validation, shaping, allocation, overflow, or two-pass scroll failure therefore leaves `p.plan` invalidated and prevents prior slabs from answering `plan_frame` or `line_text`.

### Public Surface Queries

Expose two public procedures in `odin/rich_editor/layout.odin` matching `odin/rich_layout/surface.odin` ownership rules.

- `plan_frame :: proc(p: ^Panel, allocator := context.allocator) -> (out: rl.Frame, present: bool, err: Error)`
  Returns `{}, false, .Invalid` when `allocator.procedure == nil`. Returns `{}, false, .None` when `p == nil || !p.ready || !is_current(p)`. Otherwise delegates to `rl.plan_frame(&p.plan, live_inputs(p), allocator)` and maps any `rl.Error` through `layout_error`. Callers release a present frame with `rl.frame_destroy(&out)`.
- `line_text :: proc(p: ^Panel, revision: u64, id: u64) -> (string, bool)`
  Returns `"", false` when `p == nil || !p.ready || !is_current(p)`. Otherwise delegates to `rl.line_text(&p.plan, live_inputs(p), revision, id)`. The returned string borrows `p.plan` until the next rebuild or panel destruction.

## Workspace Host Rich Pane Projection

In `odin/workspace_host/lasso.odin`, replace the body of `lasso_project_rich` so it uses the `rich_editor` surface API without duplicating layout logic.

The Rich attachment key uses the current plan revision and the published scroll position, `viewport.y - translation`. A precise wheel step that the editor adopts at the same painted translation keeps the live stamp while all other projection inputs match. The editor still checks the exact raw scroll. An unavailable view samples source and scroll as zero, and the Rich projector refuses source zero before considering an empty clip.

1. Compute the body-local effective text clip rectangle from `b.panel.text_clip` and `b.body` using `ceil_i32` and `floor_i32`. If conversion overflows, mark `p.failed = true` and return. If the clip rectangle is empty, return cleanly with zero targets.
2. Call `frame, present, ferr := rich_editor.plan_frame(&b.panel, a)` and `defer rl.frame_destroy(&frame)`. If `ferr != .None || !present`, mark `p.failed = true` and return.
3. Pass the real published revision to `ll.convert(ll.Frame_Source{frame.revision, frame.targets}, a)` and `defer ll.converted_destroy(&conv)`. If conversion fails, mark `p.failed = true` and return.
4. Intersect each converted `lasso.Target.box` with the body-local effective text clip rectangle, dropping targets whose clipped box is empty. Enforce `el.MAX_TARGETS` and append surviving targets to `p.targets`.
5. Track unique text block IDs present in the surviving targets. For each unique `t.id`, call `text, ok := rich_editor.line_text(&b.panel, frame.revision, t.id)`. If `!ok`, mark `p.failed = true` and return. Otherwise record `lasso_row(p, uint(t.id), text)`.

This removes manual `Block_Ref` building, `rl.clip_rows`, `rl.clipped_media`, `rl.snapshot_to_targets`, zero-revision `Frame_Source`, and raw `view.text` slicing from `lasso_project_rich`.

## Workspace Host Code Pane Plan and Projection

Changes stay within `odin/workspace_host/pane.odin`, `odin/workspace_host/code.odin`, `odin/workspace_host/code_text.odin`, and `odin/workspace_host/lasso.odin`.

### Ownership and Teardown

Add three fields to `Pane_Box` in `odin/workspace_host/pane.odin` under the Code section.

- `code_plan: rl.Plan`
- `code_work: rl.Workspace`
- `code_work_ready: bool`

Initialize `b.code_work` lazily via `rl.workspace_init(&b.code_work, b.allocator)` on the first Code lasso projection so Code panes without a lasso pay zero workspace allocation cost. In `box_destroy_local` (`.Code` branch in `pane.odin`), always call `rl.plan_destroy(&b.code_plan)` and, when `b.code_work_ready` is true, `rl.workspace_destroy(&b.code_work)` and clear `b.code_work_ready = false`.

### Live Inputs and Invalidation

Define `code_layout_inputs(b: ^Pane_Box) -> rl.Inputs` in `odin/workspace_host/lasso.odin` from `eng := code_engine(b)`.

- `doc_version = editor.engine_revision(eng)`
- `fold_version = editor.engine_heightmap(eng).rev`
- `font_key = u64(transmute(u32)editor.engine_font_size(eng))`
- `content_key = b.ime.projection`
- `viewport = rl.IRect{i32(CODE_GUTTER), 0, max(i32(math.floor(b.body.w)) - i32(CODE_GUTTER), 0), max(i32(math.floor(b.body.h)), 0)}`
- `scroll_y = editor.engine_scroll_top(eng)`
- `wrap = false` and `wrap_width = 0`
- `marked = rl.Opt_Range{present = marked, value = {mark.from, mark.to}}` from `editor.engine_composition(eng)`
- `selection = editor.engine_selection(eng)`

Keeping `viewport` as the unclipped body-local text band starting at `CODE_GUTTER` ensures `rl.build` always places text at the same horizontal origin as `code_draw` even when the pane is partially panned offscreen. Clipping against `b.body_clip` is then applied uniformly to the converted `lasso.Target.box` entries, matching `lasso_project_rich`.

Explicitly call `rl.invalidate(&b.code_plan)` at every assigned invalidation boundary.

1. On resize in `pane_layout_cb` (`odin/workspace_host/pane.odin`, `.Code` branch).
2. On IME projection switch in `code_projected`, on IME newline or tab edit in `code_command`, and on idle resync updates in `code_resync` (`odin/workspace_host/code_text.odin`).
3. On explicit revocation in `lasso_revoke` (`odin/workspace_host/lasso.odin`, calling `rl.invalidate(&b.code_plan)` for `.Code` and `rl.invalidate(&b.panel.plan)` for `.Rich`).
4. In `code_draw` (`odin/workspace_host/code.odin`) whenever `!rl.is_current(&b.code_plan, code_layout_inputs(b))` before projecting, and whenever `rl.build` returns an error.

Because `code_layout_inputs(b)` includes `doc_version`, `scroll_y`, `fold_version`, `content_key`, `viewport`, `marked`, and `selection`, edits or scrolls dispatched outside the assigned files (such as `events.odin` and `code_input.odin`) immediately make `rl.is_current(&b.code_plan, live)` return `false` before the next draw.

### Projection and Duplicate Shaping Removal

1. Remove `lasso_slice` from `odin/workspace_host/lasso.odin`.
2. Remove `proj` and `collect` from `Code_Row` and remove the `lasso_slice` call from `code_run` and `lasso_row` from the row loop in `odin/workspace_host/code.odin`. Painting of syntax tokens, selection, gutter, caret, Hop badges, and IME mark underlines remains unchanged.
3. Add `lasso_project_code(p: ^Lasso_Projection, b: ^Pane_Box)` in `odin/workspace_host/lasso.odin`, invoked from `code_draw` only when `b.lasso.up && lasso_wants_projection(b)`.
   - Compute `live := code_layout_inputs(b)`. If `live.viewport.w <= 0 || live.viewport.h <= 0`, return cleanly with zero targets.
   - If `!b.code_work_ready`, call `rl.workspace_init(&b.code_work, b.allocator)`. On failure set `p.failed = true` and return.
   - If `!rl.is_current(&b.code_plan, live)`, build `data := rl.Content{text = editor.engine_text(eng), selection = live.selection, revision = live.doc_version, marked = live.marked}` and `opts := rl.Options{inputs = live, font = typography.Text_Style_Spec{size = editor.engine_font_size(eng), weight = 400, line_height = heightmap.line_height(editor.engine_heightmap(eng))}, foreground = CODE_TEXT}` and call `rl.build(&b.code_plan, &b.code_work, data, opts)`. On any error call `rl.invalidate(&b.code_plan)`, set `p.failed = true`, and return.
   - Call `rl.plan_frame(&b.code_plan, live, a)` (defer `rl.frame_destroy`), convert via `ll.convert(ll.Frame_Source{frame.revision, frame.targets}, a)` (defer `ll.converted_destroy`), intersect each converted target box with the body-local clip `p.clip` (dropping empty boxes, enforcing `el.MAX_TARGETS`), and look up each unique text target's line text via `rl.line_text(&b.code_plan, live, frame.revision, t.id)`.
4. Update `lasso_current(b)` in `odin/workspace_host/lasso.odin` so `.Code` checks `rl.is_current(&b.code_plan, code_layout_inputs(b))` just as `.Rich` checks `rich_editor.view(&b.panel)`.
5. Update `lasso_wants_projection(b)` so it returns `true` whenever `b.lasso.up` is true and either `!lasso_current(b)` or `!live` from `el.frame`.

## Proof, Replay, Tests, and Negative Controls

### Formal Proof Scope

`odin/rich_layout/proofs/Layout.lean` proves bounded successor strictness (`successor_strict`), revision advancement (`publish_advances`), state preservation on exhaustion (`publish_exhausted`), exclusion of all earlier stamps after publication (`earlier_excluded`), and revocation freshness rejection without counter reset (`revoked_never_fresh`, `revoke_keeps_stamp`). `odin/editable_lasso/proofs/Verified.lean` proves editable lasso settlement and fencing guards. These proofs cover discrete revision arithmetic and freshness decisions only. Native CoreText shaping, viewport clipping, and Metal rendering are verified separately by native tests.

### Deterministic Replay

1. `odin/editable_lasso/editable.qnt` deterministic witness scenarios (`_run$`) replayed through the headless `odin/editable_lasso/replay` driver with no GUI framework linkage.
2. `tests/rich_layout_integration/surface_test.odin` deterministic action-table replay (`publication_lifecycle_replays_the_action_table`) and Rich/Code surface integration (`rich_and_code_selections_reach_the_lasso`).

### Real Native Tests

All native tests run in both checked (`-o:none`) and optimized (`-o:speed`) modes with `-vet` and `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`.

1. Add `tests/rich_editor/surface_frame_test.odin` in `package rich_editor_canvas_consumer` (`#+build darwin`, `#+test`) driving a real `rich_editor.Panel` through configure, layout, `plan_frame`, `ll.convert`, `line_text`, and `lasso.extract` on Japanese wrapped text (`"é猫\n猫鳥魚。犬。牛羊"`), scroll, document edits, `Event{kind = .Invalidate}`, invalid empty viewport `configure`, and IME mark, commit, and cancel transitions. Assert non-zero strictly increasing revisions, exact extracted Japanese text, and absent responses for stale stamps after edit, scroll, invalidate, and IME mark switch.
2. Extend `tests/editable_lasso/workspace/workspace_test.odin` driving real Rich and Code panes through edits, scroll, Japanese wrapped text, resize, IME mark switch, revocation, and lasso extraction at 1x and 2x with bad-memory checks enabled. Because Code now projects word runs via `rl.plan_frame` (`rl.split_runs`) instead of per-cluster `lasso_slice`, update the Code target selector in `attached_pane` from the retired per-cluster byte offset `tg.from == 3` to the exact word-run span `tg.id == 1 && tg.from == 0 && tg.to == 7` (`"Aé猫."`), keeping exact `"Aé猫."` extraction assertions intact.

### Negative Controls

1. `odin/editable_lasso/replay/mutate.py` injects faults into the editable lasso decision and verifies every mutant fails replay.
2. Both `tests/rich_editor/surface_frame_test.odin` and `tests/editable_lasso/workspace/workspace_test.odin` assert negative controls where a stale revision stamp after edit, scroll, invalidate, resize, or IME mark switch returns absent from `plan_frame` and `line_text`.

## Verification Gate and Ledger Plan

Add one task `verify:editable-layout` to `mise.toml` and add `"verify:editable-layout"` to `[tasks.test].depends` without altering any other task. The `verify:editable-layout` task runs under `.raven/raven builds run -- sh -e -c` using isolated temporary directories under `$RAVEN_RUN_DIR` per `AGENTS.md` and executes these steps.

1. Package boundary checks (`darwin_imports.py` and `deps.py`) verifying `odin/editable_lasso` portability and `odin/rich_editor` and `odin/workspace_host` dependency closures.
2. Lean proof verification of `odin/rich_layout/proofs/Layout.lean` and `odin/editable_lasso/proofs/Verified.lean`.
3. Quint type check, headless replay binary link check, deterministic witness replay of `odin/editable_lasso/editable.qnt`, and mutation negative control via `odin/editable_lasso/replay/mutate.py`.
4. Native checked (`-o:none`) and optimized (`-o:speed`) test runs with `-vet` and `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true`. The gate selects the four publication tests of `tests/rich_layout_integration/surface_test.odin`, the one test of `tests/rich_editor/surface_frame_test.odin`, and all of `tests/editable_lasso/workspace`. Each run requires its exact test count.

The other tests in those two directories are outside this gate. The first gate run included them and found that `clamped_sizes_preserve_weight_and_style` in `tests/rich_layout_integration/clamp_test.odin` expects Menlo Regular at weight 599.5. The nearest weight policy in `odin/rich_layout/native-weight-design.md` selects Menlo Bold. This stale expectation predates this design and stays an open gap for the `font_rules.rs` ledger row. This change of gate scope needs independent Neon review.

During implementation, update `ODIN-PARITY.md` truthfully on `crates/emaki-gpui/src/kit/layout.rs` and `crates/emaki-gpui/src/kit/lasso_surface.rs` with actual paths and evidence while keeping both rows open pending passing coordinator verification logs, independent Neon review, and remaining UI gaps (Document pane lasso toggle, live window pointer run, and native IME candidate placement parity).
