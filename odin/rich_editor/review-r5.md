# Independent Review (Round 5): `odin/rich_editor`

## Verdict

**CHANGES REQUESTED** — zero production defects and zero High-severity blockers remain, and all 83 native tests plus Lean, Quint, Replay, and the 4096-case Rust parity oracle pass when run inline on the main thread (`-define:ODIN_TEST_INLINE=true`), but the remaining `R4-3` acceptance-matrix tests (`R5-1`, `R5-2`) and doc/command updates (`R5-3`) are still incomplete.

Progress in Round 5:
- **Zero production defects; clean `-vet` compile and full pass under `-define:ODIN_TEST_INLINE=true`:** `window.odin:275-294` cleanly factors `host_bind(h, screen, clip, view)` out of `host_init` with no behavioral change to the production window path. `odin check -no-entry-point -vet` exits `0`, and all **83/83** tests pass with `0` tracked leaks and `0` bad frees in default, `-o:speed`, `-debug` + `MTL_DEBUG_LAYER=1`, and `-o:speed` + `MTL_DEBUG_LAYER=1` when invoked with `-define:ODIN_TEST_INLINE=true` (matching `mise.toml:805-806`).
- **`R4-1` preserved and `R4-2` resolved:** `round4_test.odin:84` passes in all modes; the two tautological R3-3 tests were removed from `round4_test.odin` and replaced in `window_test.odin` by genuine Objective-C message tests (`run_win_insert_paths` and `run_win_native_begin_allocation_failure`) exercising `wrap_insert`, `wrap_mark`, and `native_begin` on a real `Host` bound via `host_bind` to an `install_class`-installed `NSView` subclass.
- **Most of `R4-3` resolved:** `window_test.odin` covers the windowless AppKit adapter (`run_win_ime` at 1×/2×, `run_win_insert_paths`, `run_win_native_begin_allocation_failure`, `run_win_keys_and_actions`, `run_win_install_and_close`, `run_win_clipboard_reentrancy`) plus headless regressions (`cut_deletion_failure_after_clipboard_write`, `repair_failure_kills_input`, `undo_redo_restore_spans_and_markers`, `shift_click_and_drag_across_wrapped_rows`, `stale_geometry_after_unmark_and_failed_reflow`). `gpu_test.odin:396-432` adds `gpu_poisoned_media_frame_aborts` (1× and 2×, passing under `MTL_DEBUG_LAYER=1` with `0` live pins at `rp.painter_destroy`).
- **Formal, replay, and parity gates all pass:** Lean `axiom audit ok` (245 declarations, 157 theorems, standard axioms only), `quint check`, 8/8 `_run$` witnesses, 1000×60 `safe` simulation, 2/2 replay self-tests, 8/8 `_run` replays, `tests/ime-copy.json` (preserved 3-state ITF trace), 100×60 Raven traces (`leaks=0 bad_frees=0`), and the 4096-case Rust parity oracle (`tests/rich_editor_oracle/check.py`) in both `none` and `speed` with `MTL_DEBUG_LAYER=1`.

Remaining items blocking final sign-off on "all R4-3":
1. **Missing `gpu_test.odin` coverage for `derive_classes` and gutter + scroll (`R5-1`):** `Paint_Meta.classes` / `derive_classes` (`frame.odin:65-95`) for justified blocks and overlapping `font_size` spans, and `style.gutter.enabled = true` + `scroll_y > 0` inverse hits (`character_index` / `bounds_for_range`) with Metal readback at 1× and 2× still have zero test coverage.
2. **Remaining `design.md:133-140` acceptance-matrix gaps (`R5-2`):** Marker ID identity across undo/redo, clicking a visible media marker (`media_hit`, `panel.odin:486-502`), identical-revision preview replacement invalidating geometry, failed acceptance aborting cut and pointer (`.Down`), and a mid-install `class_addMethod` failure test for `install_class` atomicity are still missing.
3. **Stale docs and undocumented `-define:ODIN_TEST_INLINE=true` requirement (`R5-3`):** `tests.md` and `implementation.md` still carry `NOT COMPILED, NOT RUN` banners, and the documented `odin test` commands in `design.md:148-149`, `tests.md:60-63`, and `implementation.md:138-139` omit `-define:ODIN_TEST_INLINE=true` (without which `windowless_adapter_scenarios` fails at `window_test.odin:122`).

---

## Verification Evidence (Foreground Live-Tree Runs)

All commands ran in the foreground against the live workspace `/Users/taco/gits/tacogips/emaki`, with complete logs under `.raven/rich-editor-review-r5.e4idVRio/`:

| Check | Command | Exit | Log | Result |
| --- | --- | ---: | --- | --- |
| Odin check (`-no-entry-point -vet`) | `odin check odin/rich_editor -no-entry-point -vet` | `0` | `.raven/rich-editor-review-r5.e4idVRio/check.log` | Clean (`0` errors, `0` vet warnings) |
| Odin tests (default, `-vet`, inline, tracked) | `odin test odin/rich_editor -vet -define:ODIN_TEST_INLINE=true -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-editor-review-r5.e4idVRio/default-inline` | `0` | `.raven/rich-editor-review-r5.e4idVRio/default-inline.log` | **83/83 passed** (1.231s), `0` leaks/bad frees |
| Odin tests (`-o:speed`, `-vet`, inline, tracked) | `odin test odin/rich_editor -vet -o:speed -define:ODIN_TEST_INLINE=true -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-editor-review-r5.e4idVRio/speed-inline` | `0` | `.raven/rich-editor-review-r5.e4idVRio/speed-inline.log` | **83/83 passed** (317.0ms), `0` leaks/bad frees |
| Odin tests (`-debug`, inline, `MTL_DEBUG_LAYER=1`) | `MTL_DEBUG_LAYER=1 odin test odin/rich_editor -vet -define:ODIN_TEST_INLINE=true -debug -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-editor-review-r5.e4idVRio/debug-mtl` | `0` | `.raven/rich-editor-review-r5.e4idVRio/debug-mtl.log` | **83/83 passed** (1.575s), Metal API Validation Enabled, `0` leaks/bad frees |
| Odin tests (`-o:speed`, inline, `MTL_DEBUG_LAYER=1`) | `MTL_DEBUG_LAYER=1 odin test odin/rich_editor -vet -define:ODIN_TEST_INLINE=true -o:speed -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-editor-review-r5.e4idVRio/speed-mtl` | `0` | `.raven/rich-editor-review-r5.e4idVRio/speed-mtl.log` | **83/83 passed** (487.5ms), Metal API Validation Enabled, `0` leaks/bad frees |
| Odin tests (default, non-inline — diagnostic) | `odin test odin/rich_editor -vet -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-editor-review-r5.e4idVRio/default` | `1` | `.raven/rich-editor-review-r5.e4idVRio/default.log` | 82/83 passed (216.5ms); `windowless_adapter_scenarios` fails at `window_test.odin:122`: `AppKit requires -define:ODIN_TEST_INLINE=true` |
| Odin tests (`-o:speed`, non-inline — diagnostic) | `odin test odin/rich_editor -vet -o:speed -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-editor-review-r5.e4idVRio/speed` | `1` | `.raven/rich-editor-review-r5.e4idVRio/speed.log` | 82/83 passed (174.1ms); same `ODIN_TEST_INLINE=true` guard failure |
| Lean proof + axiom audit | `.raven/raven lean prove odin/rich_editor/proofs/Editor.lean` | `0` | `.raven/rich-editor-review-r5.e4idVRio/lean.log` | `axiom audit ok` (245 declarations, 157 theorems, `propext`/`Classical.choice`/`Quot.sound` only) |
| Quint check | `.raven/raven quint check odin/rich_editor/editor.qnt` | `0` | `.raven/rich-editor-review-r5.e4idVRio/quint-check.log` | Clean |
| Quint named witnesses (`_run$`) | `quint test odin/rich_editor/editor.qnt --match '_run$' --backend typescript --seed=12345 --out-itf .raven/rich-editor-review-r5.e4idVRio/{test}.itf.json` | `0` | `.raven/rich-editor-review-r5.e4idVRio/quint-test.log` | 8/8 passed (70ms) |
| Quint invariant simulation | `quint run odin/rich_editor/editor.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend typescript` | `0` | `.raven/rich-editor-review-r5.e4idVRio/quint-run.log` | 1000 samples × 60 steps, `safe` held with `0` violations (25202ms) |
| Replay tests (`-vet -vet-packages:main`) | `odin test odin/rich_editor/replay -vet -vet-packages:main -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-editor-review-r5.e4idVRio/replay-tests` | `0` | `.raven/rich-editor-review-r5.e4idVRio/replay-tests.log` | 2/2 passed (16.2ms), `0` leaks/bad frees |
| Replay build (`-vet -vet-packages:main`) | `odin build odin/rich_editor/replay -vet -vet-packages:main -out:.raven/rich-editor-review-r5.e4idVRio/replay` | `0` | `.raven/rich-editor-review-r5.e4idVRio/replay-build.log` | Clean |
| Replay 8 named `_run` witnesses | `.raven/rich-editor-review-r5.e4idVRio/replay .raven/rich-editor-review-r5.e4idVRio/*_run.itf.json` | `0` | `.raven/rich-editor-review-r5.e4idVRio/replay-runs.log` | `Replayed 8 traces (rich_editor) leaks=0 bad_frees=0` |
| Replay IME regression trace | `.raven/rich-editor-review-r5.e4idVRio/replay odin/rich_editor/tests/ime-copy.json` | `0` | `.raven/rich-editor-review-r5.e4idVRio/replay-reg.log` | `Replayed 1 traces (rich_editor) leaks=0 bad_frees=0` |
| Raven 100×60 generated traces | `RAVEN_RUNNER=odin/rich_editor/replay .raven/raven quint test odin/rich_editor/editor.qnt safe 100 60 12345` | `0` | `.raven/rich-editor-review-r5.e4idVRio/raven-quint-test.log` | `Replayed 100 traces (rich_editor) leaks=0 bad_frees=0` (4029ms) |
| External Rust parity oracle | `MTL_DEBUG_LAYER=1 python -B tests/rich_editor_oracle/check.py` | `0` | `.raven/rich-editor-review-r5.e4idVRio/oracle.log` | Matched 4096 Rust key dispatch, text and directed selection outcomes (`none` and `speed`, Metal API Validation Enabled) |

Scope and boundary check:
- `git diff --stat -- odin/rich_paint odin/rich_editor/tests/ime-copy.json` is empty (`rich_paint` untouched; 3-state ITF trace intact).
- `python .agents/skills/odin-package-design/scripts/deps.py odin/rich_editor` shows only expected dependencies (no new external dependencies).
- `mise.toml` carries the coordinator's existing `test:rich-editor` task (which already passes `-define:ODIN_TEST_INLINE=true`); no agent edits to `mise.toml` are needed.

---

## Round 4 Findings Status (`R4-1` – `R4-3`)

| R4 # | Summary | R5 Status | Notes |
| --- | --- | --- | --- |
| R4-1 | Swapped `selected`/`repl` args in `round4_test.odin:82` (`cross_comp_follows_replacement_composition`) | **Resolved** | Coordinator fix preserved (`round4_test.odin:84`); passes in all inline modes. (Note: adding the follow-up `bridge_cancel` divergence check suggested in `review-r4.md` remains optional.) |
| R4-2 | Tautological/missing R3-3 tests in `round4_test.odin` | **Resolved** | Tautological tests removed; `window.odin:275-294` (`host_bind`) + `window_test.odin` (`run_win_insert_paths`, `run_win_native_begin_allocation_failure`) test real `wrap_insert`, `wrap_mark`, and `native_begin` through registered ObjC selectors on a real `Host`. All pass with `0` leaks. |
| R4-3.1 | Windowless AppKit wrappers (`window.odin`) | **Resolved** (1 minor gap) | `window_test.odin:191-536` covers `run_win_ime` (1×/2×), `wrap_insert`, `wrap_mark`, `wrap_unmark`, `wrap_cancel`, `wrap_do_command`, `wrap_key_down`/`readline_key`, `key_equivalent`, `act_*`, `host_close` after failed attach, and `Clipboard.write` reentrancy. Only mid-install `install_class` `addMethod` collision atomicity is uncovered (see `R5-2`). |
| R4-3.2 | `gpu_test.odin` additions | **Partially resolved** | `gpu_poisoned_media_frame_aborts` (`gpu_test.odin:396-432`) added and passes at 1×/2× with `MTL_DEBUG_LAYER=1`. `derive_classes` and gutter + scroll Metal readback/inverse hits remain open (see `R5-1`). |
| R4-3.3 | Remaining `design.md:133-140` matrix cases | **Partially resolved** | Cut OOM after clipboard write, repair failure killing input, Shift-drag across wraps, and stale geometry after unmark/failed reflow are added and pass. Marker IDs across undo/redo, `media_hit`, identical-revision preview replacement, and failed acceptance aborting cut/down remain open (see `R5-2`). |
| R4-3.4 | Stale docs (`tests.md`, `implementation.md`) | **Open** | Still carry `NOT COMPILED, NOT RUN` banners and omit `-define:ODIN_TEST_INLINE=true` (see `R5-3`). |

---

## Actionable Findings (Round 5)

### Medium Severity (Blocking for Acceptance Matrix)

#### R5-1. `derive_classes` and gutter + scroll GPU/inverse-hit coverage still missing (`R4-3.2`)
- **Locations:** `odin/rich_editor/gpu_test.odin`, `odin/rich_editor/frame.odin:65-95`, `odin/rich_editor/panel.odin:356-364, 471-482`, `odin/rich_editor/layout.odin:62-69`
- **Contract violated:** `design.md:138` ("Compare independent point/pixel edges and inverse hits with scroll and gutter"), `review-r4.md` `R4-3.2`.
- **Problem:** A search across all `odin/rich_editor/*_test.odin` confirms zero occurrences of `derive_classes`, `.Justify`, `font_size`, or `gutter.enabled` (also acknowledged in `tests.md:46-48`).
  1. `derive_classes` (`frame.odin:65-95`) has never been tested with a justified block (`Event{kind = .Align, align = .Justify}`) or an overlapping `font_size` span (`rich.Rich_Span{from = ..., to = ..., font_size = {true, 28}}` in an initial `rich.Rich_Store`), nor verified through `encode_frame` / `rp.prepare_panel` (`validate_meta` in `odin/rich_paint/plan.odin:178-189`).
  2. `style.gutter.enabled = true` (requiring `rp.Gutter{enabled = true, family = "Helvetica", size = 16, line_height = 20, background = ..., foreground = ...}` per `odin/rich_paint/types.odin:128-135` and `odin/rich_paint/round5_test.odin:295`) combined with `scroll_y > 0` has never been tested for:
     - `bounds_for_range` x-offset including `rp.GUTTER_WIDTH` (`40.0`),
     - `character_index` rejecting points inside the gutter band `[bounds.x, bounds.x + rp.GUTTER_WIDTH)` and inverting visible scrolled glyph centers accurately,
     - offscreen Metal readback at 1× and 2× verifying gutter ink inside the gutter strip, text ink strictly to the right of the gutter seam, and `0` stray ink outside the clip.
- **Fix:** Add two focused GPU/geometry tests in `gpu_test.odin`:
  1. `gpu_derive_classes_justified_and_font_size`: construct a panel with a justified line, a plain line, and a line containing an overlapping `font_size` span; verify `derive_classes(&f.p, v)` marks exactly the justified and `font_size` segments `sized = true` and the plain segment `sized = false` in strictly increasing `(line, bytes.from)` order, then render at 1× and 2× via `render_panel` and verify non-empty ink and `!state(&f.p).dirty`.
  2. `gpu_gutter_and_scroll_inverse_hits`: configure `style.gutter = rp.Gutter{enabled = true, family = "Helvetica", size = 16, line_height = 20, background = {0.85, 0.85, 0.85, 1}, foreground = {0, 0, 0.6, 1}}` on a multi-line document, scroll so `state(&f.p).scroll_y > 0`, verify `bounds_for_range` lies at `x >= FRAC_X + rp.GUTTER_WIDTH`, `character_index` misses inside the gutter band and hits a scrolled visible glyph accurately, and read back Metal pixels at 1× and 2× checking gutter background/ink, text ink past the gutter seam, and `0` ink outside the clip.

#### R5-2. Remaining `design.md:133-140` acceptance-matrix cases and `install_class` atomicity (`R4-3.3`, `R4-3.1`)
- **Locations:** `odin/rich_editor/window_test.odin:466-479, 619-643`, `odin/rich_editor/round2_test.odin:117-178`, `odin/rich_editor/panel.odin:486-502`, `odin/rich_editor/window.odin:1119-1157`
- **Contract violated:** `design.md:112, 135, 139`, `review-r4.md` `R4-3.1, R4-3.3`.
- **Problem:** Four explicit matrix requirements (also listed in `tests.md:49-51`) and one `install_class` branch remain untested:
  1. **Marker IDs and span attributes across undo/redo (`window_test.odin:619-643`):** `undo_redo_restore_spans_and_markers` only checks `len(panel_text(&f))` and `len(rc.spans(&f.p.cmds))`. It never captures and asserts the inserted element's `id` (`rc.elements(&f.p.cmds)[0].id`) before undo and after redo, nor that the bold span's range/attribute matches before/after.
  2. **Clicking a visible media marker (`panel.odin:486-502`):** `media_hit` has zero test coverage. Insert a media element (`Event{kind = .Insert_Element, media = rich.Custom{"k", "p"}}`), run `layout(&f.p)`, obtain the visible slot center from `v, _ := view(&f.p); v.media[0].rect` shifted by `window_origin(&f.p)`, and verify both `character_index` and `dispatch(&f.p, Event{kind = .Down, ...})` resolve to the U+FFFC marker's offset (with `dragging == true`).
  3. **Identical-revision preview replacement invalidating geometry:** Start a composition (`Mark` `"a"`), run `layout(&f.p)`, then end and start a fresh composition with the same preview revision (e.g., `Event{kind = .Mark, text = "b", target = rc.Optional_Range{true, rc.UTF16_Range{0, 1}}}` outside the first interval or `Cancel` + `Mark` `"a"` where `rc.revision(&f.p.preview)` resets to `1`, matching the prior preview revision while `p.serial` advances), and verify `view(&f.p)` and `bounds_for_range` miss before `layout(&f.p)` and answer after.
  4. **Failed acceptance aborting cut and pointer (`.Down`):** Extend `Abort_Case` in `round2_test.odin:117-178` (or add a companion test) with `.Cut` (verify clipboard is never written / document unchanged when acceptance fails) and `.Down` (verify `dragging == false` and caret does not jump to the click point when acceptance fails).
  5. **Mid-install `install_class` failure atomicity (`window_test.odin:474-478`):** `install_class(nil)` and `install_class(win_class)` both fail early inside `ime.install(cls)` (`window.odin:1120`) before reaching lines `1127-1155`. Allocate a disposable unregistered `NSView` subclass (`objc_allocateClassPair` + `objc_disposeClassPair`), pre-add `copy:` via `class_addMethod`, call `install_class(coll)` -> assert `false` and `saved_equal(before, saved)` to cover the actual publish-at-end atomicity guard.

### Low Severity (Documentation / Command Drift)

#### R5-3. Stale `NOT COMPILED, NOT RUN` status and missing `-define:ODIN_TEST_INLINE=true` in docs (`R4-3.4`)
- **Locations:** `odin/rich_editor/tests.md:11-15, 44-66`, `odin/rich_editor/implementation.md:9-13, 134-148, 173-209`, `odin/rich_editor/design.md:146-150`
- **Problem:**
  1. `tests.md` and `implementation.md` still claim Round 2/5 are `NOT COMPILED, NOT RUN` (stale now that Round 5 has been verified, and will need final Round 6 pass logs).
  2. `window_test.odin:122` enforces `NS.Thread.isMainThreadStatic()` (`AppKit requires -define:ODIN_TEST_INLINE=true`) because `window.odin:160-163` (`-[NSTextInputContext invalidateCharacterCoordinates]`) instantiates `TUINSWindow` inside AppKit and aborts with `NSInternalInconsistencyException` on Odin's background test worker threads. `mise.toml:805-806` already passes `-define:ODIN_TEST_INLINE=true`, but `design.md:148-149`, `tests.md:61-62`, and `implementation.md:138-139` still list non-inline `odin test` commands that fail `windowless_adapter_scenarios`.
- **Fix:** Update `tests.md`, `implementation.md`, and `design.md` to include `-define:ODIN_TEST_INLINE=true` on the `odin test odin/rich_editor` commands, remove stale `NOT COMPILED, NOT RUN` banners once Round 6 passes, and record the final passing foreground exit codes and `.raven` log paths.

---

## Verification Commands for Round 6

Run from `/Users/taco/gits/tacogips/emaki` in the foreground after fixing `R5-1` through `R5-3`; every command must exit `0`:

```sh
d=$(mktemp -d .raven/rich-editor-r6.XXXXXXXX)
odin check odin/rich_editor -no-entry-point -vet > "$d/check.log" 2>&1
MTL_DEBUG_LAYER=1 odin test odin/rich_editor -vet -define:ODIN_TEST_INLINE=true -debug -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/debug" > "$d/debug.log" 2>&1
MTL_DEBUG_LAYER=1 odin test odin/rich_editor -vet -define:ODIN_TEST_INLINE=true -o:speed -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/speed" > "$d/speed.log" 2>&1
.raven/raven lean prove odin/rich_editor/proofs/Editor.lean > "$d/lean.log" 2>&1
.raven/raven quint check odin/rich_editor/editor.qnt > "$d/quint-check.log" 2>&1
quint test odin/rich_editor/editor.qnt --match '_run$' --backend typescript --seed=12345 --out-itf "$d/{test}.itf.json" > "$d/quint-test.log" 2>&1
quint run odin/rich_editor/editor.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend typescript > "$d/quint-run.log" 2>&1
odin test odin/rich_editor/replay -vet -vet-packages:main -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/replay-tests" > "$d/replay-tests.log" 2>&1
odin build odin/rich_editor/replay -vet -vet-packages:main -out:"$d/replay" > "$d/replay-build.log" 2>&1
"$d/replay" "$d"/*_run.itf.json > "$d/replay-runs.log" 2>&1
"$d/replay" odin/rich_editor/tests/ime-copy.json > "$d/replay-reg.log" 2>&1
RAVEN_RUNNER=odin/rich_editor/replay .raven/raven quint test odin/rich_editor/editor.qnt safe 100 60 12345 > "$d/raven-quint-test.log" 2>&1
MTL_DEBUG_LAYER=1 python -B tests/rich_editor_oracle/check.py > "$d/oracle.log" 2>&1
```
