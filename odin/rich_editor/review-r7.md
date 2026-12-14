# Independent Review (Round 7): `odin/rich_editor`

## Verdict

**APPROVED** — all Round 6 blocking and housekeeping findings (`R6-1`, `R6-2`, `R6-3`) are independently verified resolved on the live tree. `odin check -vet` is clean, all **92/92** native tests pass in both `-debug` and `-o:speed` under `MTL_DEBUG_LAYER=1` with `-define:ODIN_TEST_INLINE=true` and strict memory tracking (`0` leaks, `0` bad frees), package dependencies are unchanged, all prior reviews (`review.md`–`review-r6.md`) are preserved, and every production `.odin`, Lean proof, Quint model, replay, regression trace, and Rust parity oracle file is verified unchanged by SHA-256 hash and mtime since the passing Round 6 full verification run.

---

## Round 6 Findings Verification (`R6-1` – `R6-3`)

| R6 # | Summary | R7 Status | Live-Source Verification |
| --- | --- | --- | --- |
| R6-1 | `failed_acceptance_aborts_pointer_down` failed before `.Down` (`round2_test.odin:135`) | **Resolved** | `run_abort_sweep` (`round2_test.odin:135-147`) now calls `layout(&f.p)` (asserting `Error.None`) after `set_sel(&f, 3, 3)` before measuring `click` via `point_of_units(&f, 0, 1)`. The sweep now starts at `n = 0` (`for n in 0 ..= SWEEP_LIMIT`, `if n > 0 {fs.fail_at = fs.count + n}` at `round2_test.odin:127, 154`) to include a no-failure control, asserts both `saw_failure` and `saw_success` (`round2_test.odin:209-210`), and passes in both `-debug` and `-o:speed` with `0` leaks/bad frees. |
| R6-2 | `failed_acceptance_aborts_cut` vacuous on collapsed `{3, 3}` selection (`round2_test.odin:131, 178-185`) | **Resolved** | `round2_test.odin:133` now selects the non-empty range `{0, 3}` (`"abc"`) when `which == .Cut`. On `r.err != .None`, lines `189-191` assert `clip.writes == 0`, `text == "abc"`, and restored non-empty endpoints `a == 0 && hd == 3`; on `r.err == .None` (including the `n = 0` control), lines `189, 193` assert `clip.writes == 0`, `text == "かな"`, and caret `a == 6 && hd == 6`. Both `saw_failure` and `saw_success` are required. Coordinator mutant evidence (`.raven/co-cut-mutant.log`) confirms that removing the abort guard in `dispatch.odin` fails immediately at `n = 1` (`cut wrote the clipboard` and `selection not restored "" [0,0]`). |
| R6-3 | Stale `tests.md` (`Still not covered`) and Round 6 status in `tests.md` / `implementation.md` | **Resolved** | `tests.md:44-47` replaces the stale `Still not covered` list with `Remaining integration coverage` (only the real-window GUI / external input method check). `tests.md:62-85` and `implementation.md:205-224` record the passing 92/92 debug and speed Metal validation runs, `.raven/co-cut2-debug.log`, `.raven/co-cut2-o:speed.log`, the non-empty `0..3` cut selection, no-failure control, and `.raven/co-cut-mutant.log`, while preserving all Round 1–5 evidence. |

### Non-Blocking Note on `R6-1` (`round2_test.odin:195-204`)

- In `case .Down:` (`round2_test.odin:197-200`), when `r.err != .None`, the test asserts `!f.p.dragging` and `!(a == 0 && hd == 0)`. Because `pointer_down` (`dispatch.odin:574-586`) executes `rc.set_selection` and `p.dragging = true` together in the hit block after `resolve_composition` and `ensure_layout`, and `fail_proc` fails only the single exact ordinal `state.count == state.fail_at`, `!f.p.dragging` reliably rejects any fall-through past a failed `resolve_composition`; at `n = 1`, `commit_payload`'s `strings.clone` (`compose.odin:70`) is the first allocation inside `resolve_composition`. Tightening `!(a == 0 && hd == 0)` to exact restored endpoints (`(text == "abc" && a == 3 && hd == 3) || (text == "abcかな" && a == 9 && hd == 9)`) would be marginally stricter against glyph-center rounding to `1`, but this is non-blocking given the `!f.p.dragging` gate and `n = 0` control.

---

## Verification Evidence (Foreground Live-Tree Runs)

All Round 7 checks ran in the foreground from `/Users/taco/gits/tacogips/emaki` to terminal exit, with complete logs under `.raven/rich-editor-review-r7.lXlKPtUk/`:

| Check | Command | Exit | Log | Result |
| --- | --- | ---: | --- | --- |
| Odin check (`-no-entry-point -vet`) | `odin check odin/rich_editor -no-entry-point -vet` | `0` | `.raven/rich-editor-review-r7.lXlKPtUk/check.log` | Clean (`0` errors, `0` vet warnings) |
| Odin tests (`-debug`, inline, `MTL_DEBUG_LAYER=1`) | `MTL_DEBUG_LAYER=1 odin test odin/rich_editor -vet -define:ODIN_TEST_INLINE=true -debug -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-editor-review-r7.lXlKPtUk/debug-mtl` | `0` | `.raven/rich-editor-review-r7.lXlKPtUk/debug-mtl.log` | **92/92 passed** (`1.672909s`), Metal API Validation Enabled, `0` leaks/bad frees |
| Odin tests (`-o:speed`, inline, `MTL_DEBUG_LAYER=1`) | `MTL_DEBUG_LAYER=1 odin test odin/rich_editor -vet -define:ODIN_TEST_INLINE=true -o:speed -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-editor-review-r7.lXlKPtUk/speed-mtl` | `0` | `.raven/rich-editor-review-r7.lXlKPtUk/speed-mtl.log` | **92/92 passed** (`415.713ms`), Metal API Validation Enabled, `0` leaks/bad frees |
| Package dependency boundary | `python3 .agents/skills/odin-package-design/scripts/deps.py odin/rich_editor` | `0` | `.raven/rich-editor-review-r7.lXlKPtUk/deps.log` | Exact expected package set (`0` new dependencies) |

Coordinator mutant log verified on disk:
- `.raven/co-cut-mutant.log`: `failed_acceptance_aborts_cut` failed at `n = 1..9` with `cut wrote the clipboard` and `selection not restored "" [0,0]`, confirming the test rejects a missing abort guard in `case "x":` (`dispatch.odin:378`).

---

## Unchanged Production, Formal, Replay, and Oracle Hashes (Carried Forward from Round 6)

Only three files under `odin/rich_editor` have mtimes after `review-r6.md` (`2026-12-15 07:59:48`):
- `odin/rich_editor/round2_test.odin` (`2026-12-15 08:01:09`)
- `odin/rich_editor/tests.md` (`2026-12-15 08:03:01`)
- `odin/rich_editor/implementation.md` (`2026-12-15 08:03:01`)

Every production `.odin`, formal proof, Quint model, replay runner, regression trace, and Rust parity oracle file has an mtime strictly prior to the Round 6 full verification run (`2026-12-15 07:51`–`07:59`, logs under `.raven/rich-editor-review-r6.QCymVKY4/`):

| File | Mtime | SHA-256 |
| --- | --- | --- |
| `odin/rich_editor/compose.odin` | `2026-12-15 07:20:52` | `30b9cfd4bb70d59fbac67ce919d2967d4bf6f2712cff76865a45c2ef5e1e41a3` |
| `odin/rich_editor/dispatch.odin` | `2026-12-15 06:47:49` | `fac33deb46aecc845c365c2775f72a231cecdb55f03e65ec2725ec0d79f1f8f6` |
| `odin/rich_editor/draw.odin` | `2026-12-15 06:13:11` | `c6602325a6872a2ea68ce9e7df0ce1bb7786ca76ef1cee41f1bbaa677473510c` |
| `odin/rich_editor/frame.odin` | `2026-12-15 06:48:52` | `9bcff335a87f349ddcae7b30e8781e8204995158cb9d96cb970a5600b0b7eaf6` |
| `odin/rich_editor/layout.odin` | `2026-12-15 06:48:10` | `18b6cad56f41f3dd01042df604b88a2b203d74fc30613dbea3396cf941caa363` |
| `odin/rich_editor/lifecycle.odin` | `2026-12-15 06:12:36` | `4c8978e7ff43ca745a9269c4dc08581402ba0949f41c3a93e2a3841c30c717a2` |
| `odin/rich_editor/native.odin` | `2026-12-15 07:20:51` | `be261aedf025c372ab41d67a11e99807386bbd39ed41eeda7e3249b2900524c9` |
| `odin/rich_editor/offsets.odin` | `2026-12-15 06:05:28` | `1d345a20ea28c164125c71fb54909079709cb0d8e2520b5e99b5f3b8f45a7fe1` |
| `odin/rich_editor/panel.odin` | `2026-12-15 07:06:04` | `6f9a34ac6f485e08ec75ee68ec6b59b1806f44439f3d1bed630441778e3f3fa0` |
| `odin/rich_editor/window.odin` | `2026-12-15 07:32:21` | `90dcc7434c60767fb48d1f8673fac20de806dce5c32fd0e3110262101fab980b` |
| `odin/rich_editor/proofs/Editor.lean` | `2026-12-15 07:08:13` | `7bc33dacf15a4e46f9f0d0a00a1097ff5b230a58fc9a4e08a8d735921bb74049` |
| `odin/rich_editor/editor.qnt` | `2026-12-15 06:53:02` | `625a8a1cbebf3d990d6b3c2f872d2963622e5ee05604835bb4c081a1b807a7ee` |
| `odin/rich_editor/replay/main.odin` | `2026-12-15 07:07:59` | `01be2d5f1a2739b9d57f23c76242fd93842e05ffe40008e680ac96923aaad2c4` |
| `odin/rich_editor/replay/replay_test.odin` | `2026-12-15 06:32:29` | `225b2322125608c2523b5c484168022b6d9bd8003ce8f0322877266cb71efd8e` |
| `odin/rich_editor/tests/ime-copy.json` | `2026-12-15 07:04:07` | `dd81fcbe06072b39a9c9165c4cb0b0a1a1e8241497027e0174442694bf143994` |
| `tests/rich_editor_oracle/check.py` | `2026-12-15 06:11:37` | `3ca8116f3ef082545b5a92becee3589433d48d101772a547892ecbfc8fec3e1f` |
| `tests/rich_editor_oracle/main.odin` | `2026-12-15 06:14:34` | `f1de1143da4fc46418fd4177cab8ec00013beb77763b6ac0325b97591a44a662` |
| `tests/rich_editor_oracle/pixels.odin` | `2026-12-15 06:14:34` | `4b7985a433b2734e46eefb6635a48d8eedae3f52a31e47ec30079da8354bd07e` |
| `tests/rich_editor_oracle/reference.rs` | `2026-12-15 06:03:39` | `4cbb52fecd877e043d90f91b506331c4b8221b10f251576bddb5978995fb7921` |

Accordingly, all Round 6 formal, replay, and parity results under `.raven/rich-editor-review-r6.QCymVKY4/` remain valid for this exact code:
- Lean proof + axiom audit (`lean.log`, exit `0`): `245` declarations, `157` theorems, standard axioms only (`propext`, `Classical.choice`, `Quot.sound`).
- Quint check (`quint-check.log`, exit `0`), `8/8` `_run$` witnesses (`quint-test.log`, exit `0`), `1000×60` `safe` invariant simulation (`quint-run.log`, exit `0`, `0` violations).
- Replay self-tests (`replay-tests.log`, exit `0`, `2/2` passed), `8/8` `_run` replays (`replay-runs.log`, exit `0`), `tests/ime-copy.json` (`replay-reg.log`, exit `0`), and `100×60` Raven generated traces (`raven-quint-test.log`, exit `0`, `leaks=0 bad_frees=0`).
- External Rust parity oracle (`oracle.log`, exit `0`): `4096` key dispatch, text, and directed selection outcomes matched in `none` and `speed` with Metal API Validation.

---

## Preservation & Invariant Checks

- **Prior reviews preserved:** `review.md`, `review-r2.md`, `review-r3.md`, `review-r4.md`, `review-r5.md`, `review-r6.md` are all intact.
- **Coordinator invariants preserved:** `window_test.odin:122` main-thread gate (`NS.Thread.isMainThreadStatic()`), `window_test.odin:216-220` `firstRectForCharacterRange:` refresh-before-read order, `window_test.odin:482-492` mid-install `install_class` `copy:` collision atomicity, `round6_test.odin` (`gpu_derive_classes_{1x,2x}`, `gpu_gutter_scroll_{1x,2x}`, `marker_ids_survive_undo_redo`, `media_marker_click_hits_the_marker`, `identical_revision_preview_replacement_invalidates`), and `tests/ime-copy.json` 3-state ITF trace.
- **No out-of-scope edits:** Only `odin/rich_editor/review-r7.md` was written by this review; no production, test, or `mise.toml` changes were made.
