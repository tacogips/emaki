# Editor Engine Review (`odin/editor`)

Baseline: `6937479572a8e8fa83aecd514469fa73a44d409d`, `crates/emaki-core/src/editor.rs`.
Reviewed files: `editor.odin`, `scene.odin`, `editor_test.odin`, `scene_test.odin`, `editor.qnt`, `replay/main.odin`, `proofs/Editor.lean`, `design.md`, `implementation.md`, `tests.md`.

## Verdict: APPROVED WITH MINOR FINDINGS

All independent verification gates pass cleanly in the foreground with zero leaks, zero bad frees, and zero custom Lean axioms, including the full repository `mise run test` suite. No blocking Rust parity, memory safety, or formal-contract defects were found. Two medium-severity hardening gaps (`engine_init` missing a double-init guard and `adapter_needs_redraw` ignoring `heightmap.revision`) and several low-severity items are recorded below for follow-up.

---

## Independent Verification Evidence

All commands were executed independently in the foreground from the repository root. Complete logs are stored under `.raven/editor/review/`.

| Check | Command | Exit | Summary | Log |
| --- | --- | --- | --- | --- |
| Package unit & scene tests | `mise exec -- odin test odin/editor -out:.raven/editor/review/editor-test` | `0` | 45/45 tests passed (12.9ms), memory tracking clean | `.raven/editor/review/odin-test.log` |
| Package tests with `-vet` | `mise exec -- odin test odin/editor -vet -out:.raven/editor/review/editor-test-vet` | `0` | 45/45 tests passed, zero `-vet` issues | `.raven/editor/review/odin-test-vet.log` |
| Replay compile check | `mise exec -- odin check odin/editor/replay` | `0` | Clean typecheck (`-vet` reports 0 issues in `replay/main.odin`, 4 preexisting in `vendor/raven/quint-odin/`) | `.raven/editor/review/odin-check-replay.log` (`.raven/editor/review/odin-check-replay-vet.log`) |
| Quint model check | `mise exec -- .raven/raven quint check odin/editor/editor.qnt` | `0` | Clean type/syntax check | `.raven/editor/review/quint-check.log` |
| Independent ITF replay | `RAVEN_RUNNER=odin/editor/replay mise exec -- .raven/raven quint test odin/editor/editor.qnt safe 100 60 12345` | `0` | `No violation found`, `Replayed 100 traces (editor) leaks=0 bad_frees=0` (ITF dir `.raven/traces.5113760419`) | `.raven/editor/review/quint-test-safe.log` |
| Negative replay check (tampered trace) | Built `.raven/editor/review/replay-bin`, mutated `st.rev` at step 3 in a copy of `0.itf.json`, ran `.raven/editor/review/replay-bin .raven/editor/review/tampered.itf.json` | `1` | Failed at exact mutated step: `step 3 action replace kind STATE_MISMATCH`, `field st.rev: expected 1 actual 0` | `.raven/editor/review/replay-tampered.log` |
| Quint reachability witnesses (`never_*`) | `mise exec -- quint run --max-samples=200 --max-steps=60 --seed=12345 --invariant=<inv> odin/editor/editor.qnt` | `1` (expected) | All 6 witnesses violated (reached): `never_ro_reject`, `never_empty_edit`, `never_multiline_replace`, `never_undo_then_branch`, `never_undo_makes_dirty`, `never_load_with_history` | `.raven/editor/review/witness-*.log` |
| Lean proof & axiom audit | `mise exec -- .raven/raven lean prove odin/editor/proofs/Editor.lean` | `0` | `axiom audit ok: odin/editor/proofs/Editor.lean (45 declarations, 24 theorems, only propext/Classical.choice/Quot.sound)` | `.raven/editor/review/lean-prove.log` |
| Repository suite | `mise run test` | `0` | Passed `test:heightmap`, `test:document`, `test:editor-integration` (45 editor + 2 integration tests), and Raven verification suite | `.raven/editor/review/mise-run-test.log` |

**Explicitly excluded from passing claims (unchanged):**
- Rust test `highlight_status_and_catch_up_converge_after_offscreen_edit` remains blocked on the unported highlighter; `highlight_fixture_only_blocked_on_highlighter` exercises only the 7,000-line fixture and does not claim highlight parity.
- Vim/language assertions of `editor_engine_edit_undo_redo_and_vim` remain deferred to their real modules.

---

## Review Against Requirements

### 1. Rust Parity & Deferred Inventory
- **Core engine (`editor.odin`)** faithfully preserves Rust `EditorEngine` semantics (with Vim disabled): defaults (`config_default`, viewport `600.0`), transactional `engine_apply_edit` (read-only filter via `document.allow_transaction`, scalar-boundary validation, independent endpoint boundary snapping for `next_sel`, `range_map_through` composition mapping, `Before`/`After` bias, conditional history push clearing redo, `set_line_count`, single revision bump, no auto-scroll), `insert_text` / `delete_backward` / `delete_forward` with reveal-on-success, snapshot-based `undo`/`redo` bypassing read-only and preserving composition/preferred column/baseline, `set_doc` bypassing read-only and preserving history stacks while resetting cursor/composition/preferred column/scroll and bumping revision even on equal text, `mark_clean`, `set_selection`, `select_all`, `selected_text`, all six movement operations with `preferred_col` preservation across short rows, `set_viewport_height`, `scroll_to`, `scroll_by`, `scroll_to_caret`, `visible_lines`, `visible_rows`, and deep `engine_clone`.
- **Intentional Odin safety extensions** are documented and clean: `.Invalid_Config` on nonfinite/nonpositive `line_height` in `engine_init`, `.Overflow` on `u64` revision exhaustion and `uint` addition/composition mapping overflow, and explicit `.Invalid_Utf8` error propagation.
- **Layering** is clean: `editor.odin` imports only `base:runtime`, `core:math`, `../document`, and `../heightmap`. Only `scene.odin` imports `../../vendor/gekko/ui`.
- **Deferred Rust surface** (`EditorConfig.{language,vim_enabled,palette}`, `DecorationStore`, `IncrementalHighlighter`, `Palette`, `VimController` and their methods/hooks) is accurately inventoried in `design.md`, `implementation.md`, and `editor.odin` with zero fake stubs or placeholder passes.

### 2. Formal Contract, Model, Replay, and Lean Proof
- **`editor.qnt`** models UTF-8 scalar widths (`a`=1, `LF`=1, `é`=2) within the specified bounds (`MAX_TEXT=6`, offsets `0..13`, inserts `<=2`, `MAX_STACK=3`), disables capacity-exceeding transitions via `cap`, models raw edit vs helper reveal separately, and reaches all 6 required witness scenarios.
- **`replay/main.odin`** is genuinely independent: constructs a fresh `editor.Engine` from constants, decodes typed action inputs separately from expected states via `require_exact_fields`, captures actual pre-state witnesses from engine queries before dispatch, invokes only public engine procedures, compares every state and pre-state field including both history stacks, and fails at the exact mutated step on the tampered-trace check.
- **`proofs/Editor.lean`** proves `snap_isB`, `snap_le`, `snap_le_bytes`, `snap_greatest`, `snap_of_isB`, `insertion_end_isB`, `insertion_end_fixed`, `clamp_of_isB`, and `replace_selection_safe` with zero `sorry` and no custom axioms. (Note: the proofs hold for arbitrary `w : α → Nat`, strictly stronger than restricting to positive widths.)

### 3. Memory Ownership & Error Boundaries
- Partial initialization in `engine_init` and `engine_clone` unwinds cleanly without leaks.
- `engine_apply_edit`, `engine_set_doc`, `engine_mark_clean`, and `restore` stage all fallible allocations before committing, keep the original document alive through borrowed/aliased `edit.insert` (e.g., inserting `engine_selected_text`) and `set_doc` text reads, consume/destroy `History_Entry` owners cleanly, and pass deterministic allocation-failure sweeps (`Fail_Alloc`) with zero leaks.
- `engine_destroy` releases all four owners once and is idempotent on zeroed structs.

### 4. Gekko Scene Adapter (`scene.odin`)
- Follows `vendor/gekko/ui/scene_test.odin` frame/effect ordering (`begin_frame` -> `push_clip` -> `add_target` -> non-pickable decorations -> `pop_clip` -> `commit_frame` -> `deliver`).
- Keeps prior committed geometry and viewport height on failed frames/commits, respects independent `window_focus` and `window_capture` (including `Cancel` without `Blur` and target disappearance), routes wheel via `window_pick`, clamps outside drags to visible content (using `f32_prev` at the bottom edge so the last visible row wins), bounds hit-test offsets to line length before scalar-boundary clamping, skips failed/nonfinite measurements without aborting frames, clips decorations to text bands (excluding block space), and renders a narrow LF marker on selected newlines including empty rows.

---

## Actionable Findings

### Medium

1. **`engine_init` does not guard against re-initializing a live `Engine`** (`odin/editor/editor.odin:96-103`)
   - **Issue:** `engine_init` immediately executes `e^ = {}` without checking `!e.ready`. Calling `engine_init` on an already-initialized `Engine` silently wipes live pointers and leaks `doc`, `history`, `hm`, and `clean_baseline`. By contrast, `document_init`, `history_init`, and `heightmap.init` all trap via `ensure(!x.ready, ...)`, and `engine_clone` checks `assert(!dst.ready, ...)`.
   - **Action:** Add `ensure(!e.ready, "Engine already initialized; call engine_destroy first")` before `e^ = {}` in `engine_init`, and switch `engine_clone`'s `!dst.ready` (and `dst != src`) check from `assert` to `ensure` for consistency with `document` and `heightmap` under `-disable-assert`.

2. **`adapter_needs_redraw` does not track `heightmap.revision`** (`odin/editor/scene.odin:61-67, 92-100, 300`)
   - **Issue:** `Drawn` records `(revision, scroll, sel, caret)` but omits `heightmap.revision(&eng.hm)`. `design.md` explicitly allows callers to mutate block spacing and custom line heights via `engine_heightmap_mut` and states that heightmap revision and editor revision are independent. After such a layout update, vertical positions of caret and selection rectangles change while `adapter_needs_redraw` still returns `false`.
   - **Action:** Store `hm_rev: u64` in `Drawn` (populated with `heightmap.revision(&eng.hm)` in `adapter_publish`) and compare `d.hm_rev != heightmap.revision(&eng.hm)` in `adapter_needs_redraw`.

### Low

3. **`clip_rect` does not verify finiteness of the clipped width/height** (`odin/editor/scene.odin:253-265`)
   - **Issue:** `clip_rect` checks `ui.rect_valid(r) && ui.rect_valid(bounds)`, but if `r.left + r.width` and `bounds.left + bounds.width` both overflow to `+Inf`, or `x1 - x0` overflows for opposite-sign extreme coordinates, `clip_rect` can return a nonfinite `width`/`height`. Passing that rect to `ui.add_decoration` would fail with `.Invalid_Rect` and abort the entire frame instead of skipping the decoration.
   - **Action:** Validate `out := ui.Rect{x0, y0, x1 - x0, y1 - y0}` with `if !ui.rect_valid(out) { return {}, false }` before returning `true`.

4. **`inv_read_only` in `editor.qnt` omits `replace` transitions** (`odin/editor/editor.qnt:507-508`)
   - **Issue:** `inv_read_only` currently only checks `op == "insert" or op == "delete_backward" or op == "delete_forward"`, omitting `op == "replace"` with `pre.ro and ev <= 3 and (f != t or length(ins) > 0)`. Although `repl` enforces the filter, `never_ro_reject` witnesses it, and replay verifies the real engine, strengthening `inv_read_only` makes the standalone Quint contract tighter.
   - **Action:** Extend `inv_read_only` to assert `(op == "replace" and pre.ro and ev <= 3 and (f != t or length(ins) > 0)) implies not(ok)`.

5. **Static literal `"<missing>"` in `replay/main.odin:112` would cause a bad free if ever reached** (`odin/editor/replay/main.odin:111-114, 161-166`)
   - **Issue:** `stack_keys` appends string literal `"<missing>"` to `out`, whereas `snap_destroy` calls `delete(k)` on every entry of `s.done` and `s.undone`. This branch is unreachable for valid `history_*_at` indices `< depth`, but would trigger a bad free if ever hit.
   - **Action:** Use `fmt.aprintf("<missing>", allocator = allocator)` or handle `!ok` by failing the step.

6. **Outdated verification status in `implementation.md` and `tests.md`** (`odin/editor/implementation.md:7-36`, `odin/editor/tests.md:5-36`)
   - **Issue:** Both documents still report `"NOTHING WAS RUN"` / `"NOT VERIFIED"` from the earlier tool-restricted sessions, and `implementation.md:30` states no `mise.toml` task exists for the editor, whereas `mise.toml:139-147` now runs `[tasks."test:editor-integration"]` as part of `mise run test`.
   - **Action:** Update `implementation.md` and `tests.md` with the verified results and log paths once any follow-up fixes are applied.

7. **Minor test coverage additions** (`odin/editor/scene_test.odin`, `odin/editor/editor_test.odin`)
   - Add a `scene_test.odin` test combining sparse heightmap blocks (`set_blocks`/`set_text_heights`) with `adapter_hit` (clicking in above/below block spacing maps to the owning row), decoration band exclusion of block space, and `adapter_needs_redraw` after a `heightmap_mut` update.
   - In `editor_test.odin`, assert `failures > 0 && succeeded` in `failure_injection_init` (matching `run_scenario`), and add a self-aliasing `engine_set_doc(&e, engine_text(&e))` / `engine_clean_baseline(&e)` check to `caller_buffers_and_borrowed_insertions_are_safe`.
   - Note on `adapter_commit` (`scene.odin:270-280`): if a host ever calls `adapter_commit` reentrantly during `ui.deliver` and receives `.Deferred`, `adapter_discard` clears `a.staged` even though `ui.Window` will publish the deferred frame when delivery unwinds. Documenting that `adapter_commit` must not be called reentrantly (or deferring publication cleanly) avoids stale geometry if reentrant commits are introduced later.
