# Independent Review (Round 6): `odin/rich_editor`

## Verdict

**CHANGES REQUESTED** — zero production defects, clean `odin check -vet`, all formal/replay/Rust-oracle gates pass, all four new `R5-1` GPU/geometry tests and four of the five `R5-2` items pass in both `-debug` and `-o:speed` under `MTL_DEBUG_LAYER=1` with `-define:ODIN_TEST_INLINE=true` (`0` leaks, `0` bad frees), **but** `failed_acceptance_aborts_pointer_down` fails in both modes (`R6-1`) and `failed_acceptance_aborts_cut` is vacuous because it starts on a collapsed selection (`R6-2`).

Progress in Round 6:
- **Zero production changes and zero regressions:** Production `.odin` files under `odin/rich_editor` are unchanged since Round 5 (`git status` shows Round 6 edits only in `round6_test.odin`, `round2_test.odin`, `window_test.odin`, `tests.md`, and `implementation.md`). Coordinator invariants (`window_test.odin:122` main-thread gate, `window_test.odin:216-220` `firstRectForCharacterRange` refresh-before-read order, `tests/ime-copy.json` 3-state ITF trace, `round4_test.odin:84`) are all preserved.
- **`R5-1` fully resolved and verified on Metal (`MTL_DEBUG_LAYER=1`):** `round6_test.odin` adds `gpu_derive_classes_1x`, `gpu_derive_classes_2x`, `gpu_gutter_scroll_1x`, and `gpu_gutter_scroll_2x`. All four compile cleanly with `-vet` and pass in both `-debug` and `-o:speed` with Metal API Validation and tracked memory (`0` leaks, `0` bad frees).
- **Most of `R5-2` resolved and verified:** `marker_ids_survive_undo_redo`, `media_marker_click_hits_the_marker`, `identical_revision_preview_replacement_invalidates` (`round6_test.odin`), and the mid-install `install_class` `copy:` collision atomicity test (`window_test.odin:482-492`, confirmed to pass `ime.install` and all six `swap_imp` calls before failing in `add(cls, "copy:", ...)` at `window.odin:1145`) all pass in both modes.
- **All formal, replay, and parity gates continue to pass:** Lean (`245` declarations, `157` theorems, standard axioms only), Quint check, `8/8` `_run$` witnesses, `1000×60` `safe` simulation, `2/2` replay self-tests, `8/8` `_run` replays, `tests/ime-copy.json`, `100×60` Raven generated traces (`leaks=0 bad_frees=0`), and the `4096`-case Rust parity oracle (`none` and `speed` with `MTL_DEBUG_LAYER=1`).

Remaining items blocking approval:
1. **`R6-1` (High):** `failed_acceptance_aborts_pointer_down` fails on `n = 1` at `round2_test.odin:135` (`glyph rectangle`) in both `-debug` and `-o:speed` because `point_of_units` is called after `set_sel(&f, 3, 3)` invalidated the layout without calling `layout(&f.p)`.
2. **`R6-2` (Medium):** `failed_acceptance_aborts_cut` (`round2_test.odin:131, 178-185`) runs on a collapsed selection `{3, 3}`, so `copy_selection` (`dispatch.odin:489-492`) would return early with `0` writes and unchanged text even if `.Cut` failed to abort after a failed acceptance.
3. **`R6-3` (Low):** Update `tests.md` (`## Still not covered` still lists the now-added `R5-1`/`R5-2` items) and append the final passing Round 6 exit codes and `.raven` log paths to `tests.md` and `implementation.md` after `R6-1` and `R6-2` pass.

---

## Verification Evidence (Foreground Live-Tree Runs)

All commands ran in the foreground from `/Users/taco/gits/tacogips/emaki` to terminal exit, with complete logs under `.raven/rich-editor-review-r6.QCymVKY4/`:

| Check | Command | Exit | Log | Result |
| --- | --- | ---: | --- | --- |
| Odin check (`-no-entry-point -vet`) | `odin check odin/rich_editor -no-entry-point -vet` | `0` | `.raven/rich-editor-review-r6.QCymVKY4/check.log` | Clean (`0` errors, `0` vet warnings) |
| Odin tests (`-debug`, inline, `MTL_DEBUG_LAYER=1`) | `MTL_DEBUG_LAYER=1 odin test odin/rich_editor -vet -define:ODIN_TEST_INLINE=true -debug -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-editor-review-r6.QCymVKY4/debug-mtl` | `1` | `.raven/rich-editor-review-r6.QCymVKY4/debug-mtl.log` | **91/92 passed** (6.706s), Metal API Validation Enabled, `0` leaks/bad frees; **1 failed:** `rich_editor.failed_acceptance_aborts_pointer_down` (`round2_test.odin:135: glyph rectangle`) |
| Odin tests (`-o:speed`, inline, `MTL_DEBUG_LAYER=1`) | `MTL_DEBUG_LAYER=1 odin test odin/rich_editor -vet -define:ODIN_TEST_INLINE=true -o:speed -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-editor-review-r6.QCymVKY4/speed-mtl` | `1` | `.raven/rich-editor-review-r6.QCymVKY4/speed-mtl.log` | **91/92 passed** (1.936s), Metal API Validation Enabled, `0` leaks/bad frees; **1 failed:** `rich_editor.failed_acceptance_aborts_pointer_down` (`round2_test.odin:135: glyph rectangle`) |
| Lean proof + axiom audit | `.raven/raven lean prove odin/rich_editor/proofs/Editor.lean` | `0` | `.raven/rich-editor-review-r6.QCymVKY4/lean.log` | `axiom audit ok` (245 declarations, 157 theorems, `propext`/`Classical.choice`/`Quot.sound` only) |
| Quint check | `.raven/raven quint check odin/rich_editor/editor.qnt` | `0` | `.raven/rich-editor-review-r6.QCymVKY4/quint-check.log` | Clean |
| Quint named witnesses (`_run$`) | `quint test odin/rich_editor/editor.qnt --match '_run$' --backend typescript --seed=12345 --out-itf .raven/rich-editor-review-r6.QCymVKY4/{test}.itf.json` | `0` | `.raven/rich-editor-review-r6.QCymVKY4/quint-test.log` | 8/8 passed (205ms) |
| Quint invariant simulation | `quint run odin/rich_editor/editor.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend typescript` | `0` | `.raven/rich-editor-review-r6.QCymVKY4/quint-run.log` | 1000 samples × 60 steps, `safe` held with `0` violations (74300ms) |
| Replay tests (`-vet -vet-packages:main`) | `odin test odin/rich_editor/replay -vet -vet-packages:main -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-editor-review-r6.QCymVKY4/replay-tests` | `0` | `.raven/rich-editor-review-r6.QCymVKY4/replay-tests.log` | 2/2 passed (112.17ms), `0` leaks/bad frees |
| Replay build (`-vet -vet-packages:main`) | `odin build odin/rich_editor/replay -vet -vet-packages:main -out:.raven/rich-editor-review-r6.QCymVKY4/replay` | `0` | `.raven/rich-editor-review-r6.QCymVKY4/replay-build.log` | Clean |
| Replay 8 named `_run` witnesses | `.raven/rich-editor-review-r6.QCymVKY4/replay .raven/rich-editor-review-r6.QCymVKY4/*_run.itf.json` | `0` | `.raven/rich-editor-review-r6.QCymVKY4/replay-runs.log` | `Replayed 8 traces (rich_editor) leaks=0 bad_frees=0` |
| Replay IME regression trace | `.raven/rich-editor-review-r6.QCymVKY4/replay odin/rich_editor/tests/ime-copy.json` | `0` | `.raven/rich-editor-review-r6.QCymVKY4/replay-reg.log` | `Replayed 1 traces (rich_editor) leaks=0 bad_frees=0` |
| Raven 100×60 generated traces | `RAVEN_RUNNER=odin/rich_editor/replay .raven/raven quint test odin/rich_editor/editor.qnt safe 100 60 12345` | `0` | `.raven/rich-editor-review-r6.QCymVKY4/raven-quint-test.log` | `Replayed 100 traces (rich_editor) leaks=0 bad_frees=0` (11094ms) |
| External Rust parity oracle | `MTL_DEBUG_LAYER=1 python -B tests/rich_editor_oracle/check.py` | `0` | `.raven/rich-editor-review-r6.QCymVKY4/oracle.log` | Matched 4096 Rust key dispatch, text and directed selection outcomes (`none` and `speed`, Metal API Validation Enabled) |

Scope and boundary check:
- `python3 .agents/skills/odin-package-design/scripts/deps.py odin/rich_editor` shows only the expected dependencies (no new external dependencies).
- `odin/rich_editor/tests/ime-copy.json` (mtime Dec 15 07:04, 2409 bytes) is unchanged and replays cleanly.
- No production `.odin` files under `odin/rich_editor` were modified in Round 6.

---

## Round 5 Findings Status (`R5-1` – `R5-3`)

| R5 # | Summary | R6 Status | Notes |
| --- | --- | --- | --- |
| R5-1 | `derive_classes` and gutter + scroll GPU/inverse-hit coverage (`gpu_test.odin` / `round6_test.odin`) | **Resolved** | `gpu_derive_classes_1x`, `gpu_derive_classes_2x`, `gpu_gutter_scroll_1x`, and `gpu_gutter_scroll_2x` in `round6_test.odin:56-210` cover justified blocks, full and partial `font_size` spans, strict `(line, segment)` ordering, `rp.prepare_panel` / `validate_meta`, `style.gutter.enabled = true` + `scroll_y = 40`, gutter-band rejection in `character_index` and `.Down`, and Metal pixel readback (gutter background, numerals, text ink right of seam, `0` stray ink outside clip) at 1× and 2×. All 4 pass under `MTL_DEBUG_LAYER=1` in both `-debug` and `-o:speed`. |
| R5-2.1 | Marker IDs and span attributes across undo/redo | **Resolved** | `marker_ids_survive_undo_redo` (`round6_test.odin:215-256`) verifies distinct element IDs, exact ID/position restoration and bold span preservation across two undos and two redos, plus monotonic `next_id`. Passes in both modes. |
| R5-2.2 | Clicking a visible media marker (`media_hit`) | **Resolved** | `media_marker_click_hits_the_marker` (`round6_test.odin:261-286`) verifies `character_index` and `.Down` resolve the visible `v.media[0]` slot center to the U+FFFC marker offset (`1`) with `dragging == true`, and rejects a point just outside the slot. Passes in both modes. |
| R5-2.3 | Identical-revision preview replacement invalidating geometry | **Resolved** | `identical_revision_preview_replacement_invalidates` (`round6_test.odin:291-319`) verifies `Cancel` + identical `Mark` preserves `rc.revision(&f.p.preview)` while advancing `p.serial`, causing both `bounds_for_range` and `view` to miss until `layout` rebuilds. Passes in both modes. |
| R5-2.4 | Failed acceptance aborting `.Cut` and `.Down` | **Blocked** | `.Down` fails in both modes (`R6-1`); `.Cut` starts from collapsed `{3, 3}` and is vacuous (`R6-2`). |
| R5-2.5 | Mid-install `install_class` failure atomicity | **Resolved** | `window_test.odin:482-492` allocates an unregistered `NSView` subclass, pre-adds `copy:`, verifies `install_class(coll)` returns `false` after `ime.install` and all six `swap_imp` calls, and confirms `saved` stays untouched and `ready`. Passes in both modes. |
| R5-3 | Stale docs and `-define:ODIN_TEST_INLINE=true` | **Partially resolved** | Coordinator updated `-define:ODIN_TEST_INLINE=true` in `design.md:148-149`, `tests.md:62-63`, `implementation.md:130-131` and recorded Round 5 results. `tests.md:44-51` still lists superseded `Still not covered` items and Round 6 passing results/logs must be appended once `R6-1`/`R6-2` pass (`R6-3`). |

---

## Actionable Findings (Round 6)

### High Severity (Blocking — Failing Test)

#### R6-1. `failed_acceptance_aborts_pointer_down` fails before dispatching `.Down` (`round2_test.odin:131-140, 186-195`)
- **Locations:** `odin/rich_editor/round2_test.odin:131-140, 186-195`, `odin/rich_editor/support_test.odin:89-92`
- **Observed failure:** Both `-debug` and `-o:speed` runs exit `1` with:
  ```
  [ERROR] [round2_test.odin:135:run_abort_sweep()] glyph rectangle
   - rich_editor.failed_acceptance_aborts_pointer_down 	glyph rectangle
  ```
- **Root cause:** `run_abort_sweep` calls `set_sel(&f, 3, 3)` at line `131`, which calls `bump(&f.p)` (`support_test.odin:91`) and invalidates the panel's current layout (`is_current(&f.p) == false`). Line `134` immediately calls `point_of_units(&f, 0, 1)` (`bounds_for_range`), which returns `false` whenever `!is_current(&f.p)`. The test therefore aborts on `n = 1` before ever running `.Mark` or `.Down`.
- **Secondary assertion precision issue (`round2_test.odin:188-194`):**
  - `point_of_units(&f, 0, 1)` returns the horizontal center of `'a'`, so a hit can resolve to offset `0` or `1` (depending on glyph center rounding). Checking only `!(a == 0 && hd == 0)` misses a jump to `{1, 1}`.
  - Furthermore, inside `pointer_down` (`dispatch.odin:574-578`), OOM at a later `n` can occur either inside `resolve_composition` (leaving `text == "abc"` and restored selection `{3, 3}`) or inside `ensure_layout` after acceptance already succeeded (leaving `text == "abcかな"` and selection `{9, 9}`).
- **Fix:**
  1. Measure `click` **before** `set_sel(&f, 3, 3)` (while `fixture_init`'s layout is still current), or call `layout(&f.p)` after `set_sel` and before `point_of_units(&f, 0, 1)`.
  2. In `case .Down:` when `r.err != .None`, assert `!f.p.dragging`, assert the caret remained at `{3, 3}` when `text == "abc"` (acceptance failed) or `{uint(len("abcかな")), uint(len("abcかな"))}` when `text == "abcかな"` (acceptance succeeded, `ensure_layout` failed), and track that at least one iteration failed inside acceptance (`text == "abc"`).

### Medium Severity (Blocking — Vacuous Acceptance-Matrix Test)

#### R6-2. `failed_acceptance_aborts_cut` is vacuous because the composition starts on a collapsed selection (`round2_test.odin:131, 178-185`)
- **Locations:** `odin/rich_editor/round2_test.odin:131, 178-185`, `odin/rich_editor/dispatch.odin:376-379, 488-500`
- **Contract violated:** `design.md:135, 140`, `review-r5.md` `R5-2.4` ("Failed acceptance aborting cut").
- **Problem:** Line `131` sets a collapsed selection `set_sel(&f, 3, 3)` before `Event{kind = .Mark, text = "かな"}`. When `accept_composition` fails during `dispatch(.Key "x" + Command)`, `cancel_preview` restores `comp.orig = {3, 3}` (empty). Because `copy_selection` (`dispatch.odin:489-492`) exits early whenever `len(rc.selected_text(&p.cmds)) == 0`, deleting the abort guard `if !resolve_composition(p, r) {return}` from `case "x":` (`dispatch.odin:378`) would **still** produce `clip.writes == 0` and `text == "abc"`, so `failed_acceptance_aborts_cut` does not actually verify that failed acceptance aborts the cut.
- **Fix:** For `which == .Cut`, start the composition over a **non-empty** selection (e.g., `set_sel(&f, 0, 3)` so `"abc"` is selected before `.Mark`). Then:
  - When acceptance fails (`r.err != .None`), `cancel_preview` restores the non-empty selection `{0, 3}` (`"abc"`). If `.Cut` failed to abort, `copy_selection` would write `"abc"` to `clip` (`clip.writes == 1`) and delete it (`text == ""`). Assert `clip.writes == 0`, `text == "abc"`, and `a == 0 && hd == 3`, and verify `saw_failure` is true.
  - When acceptance succeeds (`r.err == .None`), `"かな"` replaces `{0, 3}` and collapses the caret to `{6, 6}`, so assert `text == "かな"` and `clip.writes == 0`.

### Low Severity (Documentation Housekeeping)

#### R6-3. Clean up `tests.md` and record final Round 6 pass logs
- **Locations:** `odin/rich_editor/tests.md:1, 44-53, 68-87`, `odin/rich_editor/implementation.md:205-215`
- **Problem:** Once `R6-1` and `R6-2` are fixed and verified, `tests.md:44-51` (`## Still not covered`) will be stale (those `R5-1`/`R5-2` items are now covered by `round6_test.odin`, `round2_test.odin`, and `window_test.odin`), and `tests.md:70-73` / `implementation.md:213-215` still state Round 6 is "not compiled and not run".
- **Fix:** After fixing `R6-1` and `R6-2` and running the foreground verification commands below, update `tests.md` (`## Still not covered` -> only the real-window GUI limit) and append the passing Round 6 test count (`92/92`), exit codes (`0`), and `.raven` log paths to `tests.md` and `implementation.md` (preserving all prior Round 5 evidence).

---

## Verification Commands for Round 7

Run from `/Users/taco/gits/tacogips/emaki` in the foreground after fixing `R6-1` – `R6-3`; every command must exit `0`:

```sh
d=$(mktemp -d .raven/rich-editor-r7.XXXXXXXX)
odin check odin/rich_editor -no-entry-point -vet > "$d/check.log" 2>&1
MTL_DEBUG_LAYER=1 odin test odin/rich_editor -vet -define:ODIN_TEST_INLINE=true -debug -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/debug" > "$d/debug.log" 2>&1
MTL_DEBUG_LAYER=1 odin test odin/rich_editor -vet -define:ODIN_TEST_INLINE=true -o:speed -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/speed" > "$d/speed.log" 2>&1
```
