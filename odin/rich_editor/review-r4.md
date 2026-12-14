# Independent Review (Round 4): `odin/rich_editor`

## Verdict

**CHANGES REQUESTED** — do not integrate or mark complete yet.

Progress in Round 4:
- **Live workspace tree compiles cleanly with `-vet`** (`0` errors, `0` warnings). The external Round 3 compile blocker in `odin/rich_paint/round5_test.odin:198` is gone, so every command ran directly against the live repository tree with no mirror.
- **All production fixes for R3-1, R3-2, R3-3, and R3-4 are sound:** `multiline_insert_validates_explicit_ranges` (`round2_test.odin:291-293`) now passes, empty cross-line implicit marks delete without `repair(b)` (`native.odin:312`), `Bridge.cross_serial` + `refresh_cross` (`native.odin:68, 138-142, 154, 162, 207, 316-317, 327`) properly bounds `cross_comp` to the reseeded composition, `native_begin` (`window.odin:800-804`) reports `.Allocation` through `settle`, multiline `wrap_insert` (`window.odin:896-898`) unconditionally updates `session.last`, and `start_mark` (`compose.odin:123`) clears `p.has_pref`.
- **Lean, Quint, and Replay gates all pass on the live tree:** Lean `axiom audit ok` (245 declarations, 157 theorems, standard axioms only), `quint check`, 8/8 `_run` witnesses, 1000×60 `safe` simulation, 2/2 replay self-tests (`0` leaks/bad frees), 8/8 `_run` replays, `tests/ime-copy.json` (preserved 3-state ITF trace), and 100×60 Raven traces (`leaks=0 bad_frees=0`).

However, three issues block approval:
1. **Failing test in `round4_test.odin:82-85` (`R4-1`):** `odin test` exits `1` in both default and `-o:speed` (77/78 passed, `0` leaks/bad frees) because `cross_comp_follows_replacement_composition` swaps the `selected` and `repl` arguments of `bridge_mark`, sending an implicit mark instead of an explicit replacement outside the interval.
2. **Tautological / missing tests for R3-3 (`R4-2`):** `multiline_insert_resets_session_last` (`round4_test.odin:111-125`) assigns `b.session.last = e` manually inside the test body instead of calling `wrap_insert`, and `begin_native_allocation_failure_leaves_no_delivery` (`round4_test.odin:91-107`) never calls `native_begin`, leaving both R3-3 fixes in `window.odin` unverified at runtime.
3. **R3-5 / R2-8 acceptance-matrix and windowless AppKit coverage remains open (`R4-3`):** Windowless AppKit wrapper tests (`window.odin`), `gpu_test.odin` additions, and the remaining `design.md:133-140` matrix cases are still unwritten, and `tests.md` / `implementation.md` remain stale (`NOT COMPILED, NOT RUN`).

---

## Verification Evidence (Foreground Live-Tree Runs)

All commands ran in the foreground against the live workspace `/Users/taco/gits/tacogips/emaki` (no mirror, no edits to `mise.toml`), with complete logs under `.raven/rich-editor-review-r4.cnoXQua7/`:

| Check | Command | Exit | Log | Result |
| --- | --- | ---: | --- | --- |
| Odin check (`-no-entry-point -vet`) | `odin check odin/rich_editor -no-entry-point -vet` | `0` | `.raven/rich-editor-review-r4.cnoXQua7/check.log` | Clean (`0` errors, `0` vet warnings) |
| Odin tests (default, `-vet`, tracked) | `odin test odin/rich_editor -vet -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-editor-review-r4.cnoXQua7/default` | `1` | `.raven/rich-editor-review-r4.cnoXQua7/default.log` | 77/78 passed (604.9ms), `0` leaks/bad frees; 1 failure: `round4_test.odin:85` (`cross_comp_follows_replacement_composition`) |
| Odin tests (`-o:speed`, `-vet`, tracked) | `odin test odin/rich_editor -vet -o:speed -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-editor-review-r4.cnoXQua7/speed` | `1` | `.raven/rich-editor-review-r4.cnoXQua7/speed.log` | 77/78 passed (505.9ms), `0` leaks/bad frees; 1 failure: `round4_test.odin:85` (`cross_comp_follows_replacement_composition`) |
| Lean proof + axiom audit | `.raven/raven lean prove odin/rich_editor/proofs/Editor.lean` | `0` | `.raven/rich-editor-review-r4.cnoXQua7/lean.log` | `axiom audit ok` (245 declarations, 157 theorems, `propext`/`Classical.choice`/`Quot.sound` only) |
| Quint check | `.raven/raven quint check odin/rich_editor/editor.qnt` | `0` | `.raven/rich-editor-review-r4.cnoXQua7/quint-check.log` | Clean |
| Quint named witnesses (`_run$`) | `quint test odin/rich_editor/editor.qnt --match '_run$' --backend typescript --seed=12345 --out-itf .raven/rich-editor-review-r4.cnoXQua7/{test}.itf.json` | `0` | `.raven/rich-editor-review-r4.cnoXQua7/quint-test.log` | 8/8 passed (352ms) |
| Quint invariant simulation | `quint run odin/rich_editor/editor.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend typescript` | `0` | `.raven/rich-editor-review-r4.cnoXQua7/quint-run.log` | 1000 samples × 60 steps, `safe` held with `0` violations |
| Replay tests (`-vet -vet-packages:main`) | `odin test odin/rich_editor/replay -vet -vet-packages:main -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-editor-review-r4.cnoXQua7/replay-tests` | `0` | `.raven/rich-editor-review-r4.cnoXQua7/replay-tests.log` | 2/2 passed (108.1ms), `0` leaks/bad frees |
| Replay build (`-vet -vet-packages:main`) | `odin build odin/rich_editor/replay -vet -vet-packages:main -out:.raven/rich-editor-review-r4.cnoXQua7/replay` | `0` | `.raven/rich-editor-review-r4.cnoXQua7/replay-build.log` | Clean |
| Replay 8 named `_run` witnesses | `.raven/rich-editor-review-r4.cnoXQua7/replay .raven/rich-editor-review-r4.cnoXQua7/*_run.itf.json` | `0` | `.raven/rich-editor-review-r4.cnoXQua7/replay-runs.log` | `Replayed 8 traces (rich_editor) leaks=0 bad_frees=0` |
| Replay IME regression trace | `.raven/rich-editor-review-r4.cnoXQua7/replay odin/rich_editor/tests/ime-copy.json` | `0` | `.raven/rich-editor-review-r4.cnoXQua7/replay-reg.log` | `Replayed 1 traces (rich_editor) leaks=0 bad_frees=0` |
| Raven 100×60 generated traces | `RAVEN_RUNNER=odin/rich_editor/replay .raven/raven quint test odin/rich_editor/editor.qnt safe 100 60 12345` | `0` | `.raven/rich-editor-review-r4.cnoXQua7/raven-quint-test.log` | `Replayed 100 traces (rich_editor) leaks=0 bad_frees=0` (23588ms) |

Scope check: `git diff -- mise.toml` is empty; `odin/rich_editor/tests/ime-copy.json` (3-state ITF trace) is intact; all Round 4 edits stay within `odin/rich_editor/`.

---

## Round 3 Findings Status (R3-1 – R3-5)

| R3 # | Summary | R4 Status | Notes |
| --- | --- | --- | --- |
| R3-1 | Failing test in `round2_test.odin:291-293` (`multiline_insert_validates_explicit_ranges`) | **Resolved** | Updated to `ime.Range{2, 2}` (`line units 2..4` of `"qa😀b"`); passes in default and `-o:speed`. |
| R3-2 | `cross_comp` stale lifetime and empty cross-line implicit mark spurious `repair(b)` | **Production fix resolved; test broken** | `native.odin:312` handles empty cross-line implicit marks cleanly (verified by `empty_cross_line_implicit_mark_deletes_without_repair`). `Bridge.cross_serial` + `refresh_cross` (`native.odin:68, 138-142, 154, 162, 207, 316-317, 327`) correctly drops `cross_comp` on composition exit or replacement, but `round4_test.odin:82` has swapped `selected`/`repl` arguments and fails (see `R4-1`). |
| R3-3 | `native_begin` drops `.Allocation`; multiline `wrap_insert` leaves `session.last` stale | **Production fix resolved; tests inadequate** | `window.odin:800-804` calls `settle(h, Result{handled = true, err = .Allocation})` and `window.odin:896-898` sets `h.bridge.session.last = e` unconditionally. Neither wrapper path is tested; `round4_test.odin:111-125` is tautological (see `R4-2`). |
| R3-4 | `start_mark` empty explicit target does not clear `p.has_pref` | **Resolved** | `compose.odin:123` sets `p.has_pref = false`; verified by `empty_explicit_mark_resets_preferred_column`. |
| R3-5 | R2-8 acceptance-matrix, windowless AppKit tests, `gpu_test.odin` additions, stale docs | **OPEN** | None of the R3-5 items (windowless AppKit wrappers, `gpu_test.odin` cases, remaining matrix cases, doc updates) were completed (see `R4-3`). |

---

## Actionable Findings (Round 4)

### High Severity (Blocking)

#### R4-1. Failing test in `round4_test.odin:82-85` (`cross_comp_follows_replacement_composition`)
- **Location:** `odin/rich_editor/round4_test.odin:71-87`
- **Problem:** `bridge_mark` has signature `bridge_mark(b: ^Bridge, payload: string, selected, repl: ime.Range)` (`native.odin:637`). Line 82 calls:
  ```odin
  _, _ = bridge_mark(&b, "x", ime.Range{0, 1}, ime.MISSING) // outside the interval
  ```
  swapping `selected` and `repl`. Because `repl` is `ime.MISSING`, this sends an **implicit** mark that updates the existing cross-line composition (`"に"` -> `"x"`) in place without starting a replacement composition. `f.p.serial` therefore remains equal to `b.cross_serial`, `b.cross_comp` rightly stays `true`, and line 85 fails in both default and `-o:speed`.
- **Fix:** Pass `selected = ime.Range{1, 0}` and `repl = ime.Range{0, 1}`:
  ```odin
  err, _ := bridge_mark(&b, "x", ime.Range{1, 0}, ime.Range{0, 1})
  ```
  Assert `err == .None`, `panel_text(&f) == "xにd"`, `f.p.comp.active`, and `!b.cross_comp`. Then send `bridge_cancel(&b)` and verify that the mismatch between Gekko's earlier `s.saved` (`"ad"`) and the panel's committed `"aにd"` is caught by `consistent(b)` and repaired cleanly (`panel_text(&f) == "aにd"`, `session_text(&b) == "aにd"`, `b.repairs == 1`, `!b.dead`), proving that a cleared `cross_comp` does not suppress divergence detection on cancel.

#### R4-2. R3-3 tests in `round4_test.odin` are tautological / do not exercise `window.odin`
- **Locations:** `odin/rich_editor/round4_test.odin:91-125`, `odin/rich_editor/window.odin:795-808, 892-901`, `odin/rich_editor/native.odin:647-686`
- **Problem:**
  1. `multiline_insert_resets_session_last` (`round4_test.odin:111-125`) sets `b.session.last = .Invalid_Range`, calls `bridge_insert(&b, "p\nq", ime.MISSING)` (which does not touch `b.session.last`), and then **manually assigns `b.session.last = e`** on line 123 before asserting `b.session.last == .None`. This tests Odin assignment rather than `wrap_insert` (`window.odin:896-898`).
  2. `begin_native_allocation_failure_leaves_no_delivery` (`round4_test.odin:91-107`) calls `begin_native` directly (duplicating `round2_test.odin:87-112`) and never calls `native_begin` or `wrap_insert`/`wrap_mark`. The R3-3 fix in `window.odin:800-804` (`settle(h, Result{handled = true, err = .Allocation})`, setting `h.failed = true`, `h.err = .Allocation`, and notifying `client.notify` once) has zero test coverage.
- **Fix:**
  1. Test `native_begin` (via `wrap_insert` / `wrap_mark` or directly on a constructed `Host` with a failing bridge allocator) and assert `h.bridge.session.last == .Allocation`, `h.failed`, `h.err == .Allocation`, `client.notify` called once with `err == .Allocation`, and `!h.bridge.in_delivery`.
  2. Test multiline `wrap_insert` through a real windowless `NSView` + `Host` (see `R4-3.1`) starting from `h.bridge.session.last = .Invalid_Range` and assert `wrap_insert` clears `h.bridge.session.last` to `.None` without manual assignment. Also consider recording `b.session.last = err` inside `bridge_insert`'s multiline branch (`native.odin:648-686`) so headless `bridge_insert` and `wrap_insert` keep `session.last` consistent.

### Medium Severity (Blocking for Acceptance Matrix)

#### R4-3. Remaining R3-5 / R2-8 acceptance-matrix, windowless AppKit, and GPU test coverage (plus stale docs)
- **Locations:** `odin/rich_editor/window.odin`, `odin/rich_editor/gpu_test.odin`, `odin/rich_editor/headless_test.odin`, `odin/rich_editor/tests.md`, `odin/rich_editor/implementation.md`
- **Contract violated:** `design.md:133-140`
- **Problem:** Every R3-5 item remains open:
  1. **Windowless AppKit wrappers (`window.odin`):** Follow the unregistered `NSView` subclass pattern in `vendor/gekko/ime/appkit_test.odin` to cover:
     - `install_class` (including failure atomicity preserving `saved`),
     - `wrap_insert` (single-line, multiline clearing `session.last`, `ns_to_utf8` error via `conversion_failed`, unfocused refusal before conversion, `native_begin` `.Allocation`),
     - `wrap_mark`, `wrap_unmark`, `wrap_cancel`, `wrap_do_command` (`cancelOperation:` vs movement selector),
     - `wrap_key_down` / `readline_key` (`Ctrl+W` and `Ctrl+U` lower & upper case; suppressed while composing),
     - `key_equivalent` (handled Cmd shortcuts vs silent pass-through on unhandled shortcuts, verifying `resample` does not notify when viewport is unchanged),
     - `act_copy`, `act_cut`, `act_paste`, `act_select_all`, `act_undo`, `act_redo`,
     - `host_close` cleanup after failed `ime.attach` (`.Bridge in h.up`, `.Session not_in h.up`).
  2. **`gpu_test.odin` additions:**
     - `Paint_Meta.classes` / `derive_classes` for justified blocks and overlapping `font_size` spans,
     - `style.gutter.enabled = true` + `scroll_y > 0` inverse hits (`character_index` / `bounds_for_range`) and Metal readback at 1× and 2×,
     - Poisoned frame (`Media_Log.failed = true` -> `encode_frame` returns error and aborts frame, `0` live pins at `rp.painter_destroy`, `state(&f.p).dirty` retained).
  3. **Remaining `design.md:133-140` matrix cases:**
     - Undo/redo restoring rich spans and marker IDs,
     - Cut deletion failure after clipboard write succeeded (inject OOM after `clip.write` succeeds; verify `r.err == .Allocation` and `m.writes == 1`),
     - Clicking a visible media marker (`media_hit` via `.Down` and `character_index`),
     - Shift-drag across soft-wrapped rows,
     - `stale_geometry_misses` after `unmark`, failed reflow (e.g., OOM in `layout`), and identical-revision preview change (e.g., preview replacement with same revision),
     - Failed acceptance aborting cut and pointer (`.Down`) actions,
     - Session repair failure (`b.dead = true`, `panel.input_dead = true`, subsequent `dispatch` returns `.Native`),
     - Real callback reentrancy from inside `Clipboard` and `Client` callbacks (rather than manually poking `f.p.busy = 1` / `f.p.adapters = 1`).
  4. **Docs stale:** Update `tests.md` and `implementation.md` to remove stale Round 2/3/4 `NOT COMPILED, NOT RUN` banners and record the final passing foreground exit codes and `.raven` log paths.

---

## Verification Commands for Round 5

Run from `/Users/taco/gits/tacogips/emaki` in the foreground after fixing `R4-1` through `R4-3`; every command must exit `0`:

```sh
d=$(mktemp -d .raven/rich-editor-r5.XXXXXXXX)
odin check odin/rich_editor -no-entry-point -vet > "$d/check.log" 2>&1
odin test odin/rich_editor -vet -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/default" > "$d/default.log" 2>&1
odin test odin/rich_editor -vet -o:speed -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/speed" > "$d/speed.log" 2>&1
.raven/raven lean prove odin/rich_editor/proofs/Editor.lean > "$d/lean.log" 2>&1
.raven/raven quint check odin/rich_editor/editor.qnt > "$d/quint-check.log" 2>&1
quint test odin/rich_editor/editor.qnt --match '_run$' --backend typescript --seed=12345 --out-itf "$d/{test}.itf.json" > "$d/quint-test.log" 2>&1
quint run odin/rich_editor/editor.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend typescript > "$d/quint-run.log" 2>&1
odin test odin/rich_editor/replay -vet -vet-packages:main -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$d/replay-tests" > "$d/replay-tests.log" 2>&1
odin build odin/rich_editor/replay -vet -vet-packages:main -out:"$d/replay" > "$d/replay-build.log" 2>&1
"$d/replay" "$d"/*_run.itf.json > "$d/replay-runs.log" 2>&1
"$d/replay" odin/rich_editor/tests/ime-copy.json > "$d/replay-reg.log" 2>&1
RAVEN_RUNNER=odin/rich_editor/replay .raven/raven quint test odin/rich_editor/editor.qnt safe 100 60 12345 > "$d/raven-quint-test.log" 2>&1
```
