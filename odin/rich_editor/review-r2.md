# Independent Review (Round 2): `odin/rich_editor`

## Verdict

**CHANGES REQUESTED** — do not integrate or mark complete yet.

The package **does not compile** in its current state: `odin/rich_editor/round2_test.odin:206` redeclares `err`, which blocks `odin check`, `odin test` (default and `-o:speed`), `odin test odin/rich_editor/replay`, `odin build odin/rich_editor/replay`, and all Raven ITF replay runs. Because compilation stops during type-checking before `-vet` runs, **none of the round 2 Odin edits have been compiled, vetted, or executed**.

Lean (`proofs/Editor.lean`) and Quint (`editor.qnt`: `quint check`, 8/8 `_run` witnesses, 1000×60 `quint run`) pass in the foreground.

Beyond the compile break, independent line-by-line verification of the round 2 diff against `design.md`, `vendor/gekko/{ime,window}`, `odin/rich_layout`, and `odin/rich_paint` found:
- Two **runtime failures baked into `round2_test.odin` / `native.odin`** (cross-line cancel always triggers `repair(b)` and fails `agree`; `explicit_mark_inside_tracks_new_text_only` asserts `"abY"` instead of `"abかY"`),
- Concrete **residual bugs** in `compose.odin` (empty mark with empty target caret mismatch; unchecked temp-allocator `splice_payload`), `panel.odin` (`covered_hi` wrong when row 0 is scrolled off), `window.odin` (`ns_to_utf8` error path drops notification and OOM, `install_class` clobbers `saved`, `readline_key` case sensitivity, `key_equivalent` fires `resample`/`notify` on unhandled shortcuts), and `layout.odin` (`cancel_preview` overrides endpoint check on composing blur),
- **Finding 9 (Lean, replay, non-ITF `tests/ime-copy.json`)** left untouched,
- **Finding 10 acceptance-matrix gaps** still largely open (including `gpu_test.odin`, `derive_classes`, clipped/scrolled caret bounds, rich undo/redo, media hits, and windowless AppKit wrapper tests).

---

## Verification Evidence (Foreground Runs)

All commands were executed in the foreground from `/Users/taco/gits/tacogips/emaki` with complete logs under `.raven/rich-editor-review-r2.KFz9X07L/`.

| Check | Command | Exit | Log | Result |
| --- | --- | ---: | --- | --- |
| Odin check (`-vet`) | `odin check odin/rich_editor -vet` | `1` | `.raven/rich-editor-review-r2.KFz9X07L/check.log` | Missing `main` (library package) + `round2_test.odin(206:2)` `Redeclaration of 'err'` |
| Odin check (`-no-entry-point -vet`) | `odin check odin/rich_editor -no-entry-point -vet` | `1` | `.raven/rich-editor-review-r2.KFz9X07L/check-lib.log` | `round2_test.odin(206:2)` `Redeclaration of 'err'`; `-vet` did not run |
| Odin tests (default, `-vet`, tracked) | `odin test odin/rich_editor -vet -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-editor-review-r2.KFz9X07L/default` | `1` | `.raven/rich-editor-review-r2.KFz9X07L/default.log` | Compile error at `round2_test.odin(206:2)`; 0 tests run |
| Odin tests (`-o:speed`, `-vet`, tracked) | `odin test odin/rich_editor -vet -o:speed -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-editor-review-r2.KFz9X07L/speed` | `1` | `.raven/rich-editor-review-r2.KFz9X07L/speed.log` | Compile error at `round2_test.odin(206:2)`; 0 tests run |
| Lean proof + axiom audit | `.raven/raven lean prove odin/rich_editor/proofs/Editor.lean` | `0` | `.raven/rich-editor-review-r2.KFz9X07L/lean.log` | `axiom audit ok` (197 declarations, 123 theorems, standard axioms only) |
| Quint check | `.raven/raven quint check odin/rich_editor/editor.qnt` | `0` | `.raven/rich-editor-review-r2.KFz9X07L/quint-check.log` | Clean (includes round 2 clipboard-failure bump fix) |
| Quint named witnesses (`_run$`) | `quint test odin/rich_editor/editor.qnt --match '_run$' --backend typescript --seed=12345 --out-itf .raven/rich-editor-review-r2.KFz9X07L/{test}.itf.json` | `0` | `.raven/rich-editor-review-r2.KFz9X07L/quint-test.log` | 8/8 passed (70ms) |
| Quint invariant simulation | `quint run odin/rich_editor/editor.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend typescript` | `0` | `.raven/rich-editor-review-r2.KFz9X07L/quint-run.log` | 1000 samples × 60 steps, no violation (12420ms) |
| Replay tests (`-vet -vet-packages:main`) | `odin test odin/rich_editor/replay -vet -vet-packages:main -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-editor-review-r2.KFz9X07L/replay-tests` | `1` | `.raven/rich-editor-review-r2.KFz9X07L/replay-tests.log` | Blocked by `odin/rich_editor/round2_test.odin(206:2)` (imported package) |
| Replay build (`-vet -vet-packages:main`) | `odin build odin/rich_editor/replay -vet -vet-packages:main -out:.raven/rich-editor-review-r2.KFz9X07L/replay` | `1` | `.raven/rich-editor-review-r2.KFz9X07L/replay-build.log` | Blocked by `odin/rich_editor/round2_test.odin(206:2)` |
| Witness ITF replay & Raven 100×60 replay | `"$d/replay" "$d"/*_run.itf.json` and `RAVEN_RUNNER=odin/rich_editor/replay .raven/raven quint test odin/rich_editor/editor.qnt safe 100 60 12345` | — | *(blocked by replay build)* | Not run because `replay` failed to compile |

Scope check: `mise.toml` has no round 2 edits; all changes stay under `odin/rich_editor/` and `.raven/`.

---

## Round 1 Findings Status (1–11)

| R1 # | Summary | R2 Status | Notes |
| ---: | --- | --- | --- |
| 1 | Silent OOM data corruption (`strings.clone`) | **Partially fixed (unverified)** | Primary 4 `strings.clone` sites fixed; `splice_payload` (`compose.odin:128-138`) and `bridge_command` (`native.odin:466`) still ignore allocator errors. |
| 2 | AppKit wrappers (`cancelOperation:`, saved IMPs, double notify/invalidate) | **Partially fixed (unverified)** | `cancelOperation:`, saved IMPs, and `after_native` fixed; `ns_to_utf8` error path, `install_class` `saved = {}`, `readline_key` casing, and `key_equivalent` `resample` still buggy (see R2-4). |
| 3 | Explicit mark inside active composition | **Partially fixed (unverified)** | `mark_inside` + `consistent` track `preview.mark`; empty mark with empty target mismatches caret (`compose.odin:169-171`, `98-100`) and `round2_test.odin:250` has a wrong assertion (see R2-3). |
| 4 | Native range validation & multiline `bridge_insert` | **Implemented (unverified)** | `checked_native_range`, overflow checks in `target_of`, `change_matches` prefix/suffix verification, and `b.proj.to` refresh added. Minor: multiline `bridge_insert:637` maps `.Allocation` to `.Invalid_Range`. |
| 5 | Adapter ownership, attach leak, unchecked `resolve_composition`/`lose_focus` | **Implemented (unverified)** | `Panel.adapters`, `Up_Item.Bridge` vs `.Session`, `free(h)`, 17 `resolve_composition` guards, and `lose_focus` error propagation implemented. |
| 6 | Menu actions, Readline selectors, cross-line IME cancel | **Broken (blocking)** | Menu actions, 6 Shift selectors, and `wrap_key_down` added; **cross-line implicit mark cancel always fails `consistent(b)` and triggers `repair(b)`** (see R2-2). |
| 7 | `Paint_Meta.classes`, `bridge_caret` `actual_hi`, `style_ok`/`rect_ok`, clipped fragment | **Partially fixed (unverified)** | `derive_classes`, `style_ok`, `rect_ok`, and row-by-row fallback added; **`covered_hi` returns wrong `actual_hi` when row 0 is scrolled off** (see R2-5), and `derive_classes`/clipped paths are untested. |
| 8 | Spurious invalidation, blur `selection_changed`, `.Insert_Element` `has_pref` | **Partially fixed (unverified)** | `dispatch.odin:163`, `editor.qnt`, and `.Insert_Element` fixed; composing blur still sets `r.selection_changed = true` via `cancel_preview` even when endpoints did not change (see R2-6). |
| 9 | Proof, Quint, Replay correspondence | **OPEN** | Only `design.md:154-155` `-vet-packages:main` updated; `proofs/Editor.lean`, `replay/main.odin`, and `tests/ime-copy.json` untouched. |
| 10 | Acceptance-matrix test gaps | **OPEN** | `round2_test.odin` does not compile; `gpu_test.odin`, rich undo/redo, media hits, stale geometry variants, repair failure, and windowless AppKit wrapper tests remain missing. |
| 11 | Docs, dead helpers, `vim` dep, `rp.submit` pin leak | **Resolved** | `floor_to_i32` and redundant clipboard assignment removed; `rp.submit` abort/pin handling fixed; `design.md` lists `vim`; `fmt` note removed. |

---

## Actionable Findings (Round 2)

### High Severity (Blocking)

#### R2-1. Compile failure in `round2_test.odin:206` blocks the entire package and replay
- **Location:** `odin/rich_editor/round2_test.odin:206` (redeclares `err` from line `194`)
- **Problem:** `err, r := bridge_insert(&b, "日", ime.MISSING)` fails Odin compilation (`Redeclaration of 'err' in this scope`). Because `round2_test.odin` has no `#+test` file tag, this also breaks `odin build` and `odin test` for `odin/rich_editor/replay`, preventing both `-vet` and every runtime test/replay check from running.
- **Fix:** Declare `r: Result` before line 206 and assign `err, r = bridge_insert(&b, "日", ime.MISSING)` (or rename the second binding). Then compile and run all default, `-o:speed`, and replay test gates with `-vet` and memory tracking.

#### R2-2. Cross-line implicit mark cancel always fails `consistent(b)` and triggers `repair(b)`
- **Locations:** `odin/rich_editor/native.odin:66, 282-295, 322-353`; `odin/rich_editor/round2_test.odin:340-367`
- **Contract violated:** `design.md:110` (*"A native cross-line implicit mark replaces the whole document selection through the preview and the session is rebuilt around it"*; *"Escape or Cancel discards the preview with no history or redo loss"*)
- **Problem:** When a cross-line selection (`"b\nc"` in `"ab\ncd"`) is marked with `"に"`, `reseed(b)` (`native.odin:336-352`) resets `b.session` to single-line `rest = "ad"` (saving `"ad"` in `session.saved`) and marks `"に"` (`"aにd"`). When the user subsequently cancels (Escape / `cancelOperation:` / `bridge_cancel`):
  1. `ime.cancel(&b.session)` restores `session.live` to `"ad"`.
  2. `bridge_changed` dispatches `Event{kind = .Cancel}`, restoring `Panel` to `"ab\ncd"` with directed selection `{1, 4}`.
  3. `end_native` (`native.odin:292`) has `b.cross == false` and runs `consistent(b)`: `full[0:2]` (`"ab"`) != `v.text` (`"ad"`).
  4. `end_native` treats this expected cross-line cancel as divergence and calls `repair(b)`, incrementing `b.repairs` to `1` (failing `agree(tt, &b, ...)` at `round2_test.odin:346, 357, 367`).
- **Fix:** Track on `Bridge` whether the active composition originated from a cross-line selection (e.g., `cross_comp: bool`, set in `reseed` and cleared when the composition ends). On `.Cancel` while `cross_comp` is set (and `!b.diverged`), set `b.reproject = true` so `end_native` skips `consistent(b)` and lets `bridge_sync(b)` cleanly reproject the session from the restored multiline document without triggering `repair(b)`.

#### R2-3. Empty-target mark caret mismatch in `compose.odin` and wrong test expectation in `round2_test.odin:250`
- **Locations:** `odin/rich_editor/compose.odin:98-100, 169-171`; `odin/rich_editor/round2_test.odin:249-250`
- **Contract violated:** `design.md:110`; `vendor/gekko/ime/session.odin:433-458, 496`
- **Problem:**
  1. In `mark_inside` (`compose.odin:169-171`), when `len(ev.text) == 0 && ta == te`, `accept_composition(p, r, true)` preserves the old preview selection instead of moving the caret to `ta`. In `gekko/ime/session.odin:433-441`, an empty mark sets `sel_lo = a, sel_hi = a` and ends composition. `consistent(b)` will disagree on selection and trigger `repair(b)`.
  2. Similarly, in `start_mark` (`compose.odin:98-100`), an empty mark with an explicit empty target `a == e` returns `.None` without moving `p.cmds`'s selection to `a`, disagreeing with `gekko/ime`.
  3. In `round2_test.odin:249-250` (`explicit_mark_inside_tracks_new_text_only`), after marking `"かな"` at offset 2 of `"ab"` (`"abかな"`) and replacing `{3, 4}` (`"な"`) with `"X"` (`"abかX"`, preview mark `{3, 4}`), an implicit `.Commit` of `"Y"` replaces the active preview mark `"X"` with `"Y"`, yielding `"abかY"` (matching `gekko/ime/session.odin:496`). The test asserts `"abY"` and will fail at runtime.
- **Fix:** In `mark_inside` (`n == 0 && ta == te`), set the committed caret to `p.comp.orig.from + (ta - p.comp.ins.from)` (matching `gekko/ime`). In `start_mark` (`a == e && len(ev.text) == 0`), update selection to `document.selection_cursor(a)` when `ev.target.present`. Update `round2_test.odin:250` to expect `"abかY"`, and add a `bridge_mark(&b, "", {0,0}, {4,0})` regression.

#### R2-4. Production AppKit wrapper defects (`ns_to_utf8` error handling, `install_class` `saved` reset, `readline_key` casing, `key_equivalent` `resample`)
- **Locations:** `odin/rich_editor/window.odin:851-856, 888-893, 955, 983, 1073`
- **Contract violated:** `design.md:99, 108, 110`
- **Problem:**
  1. `wrap_insert:851-856` and `wrap_mark:888-893` call `ime.ns_to_utf8` before checking focus/delivery/failed readiness, and on error call `after_native(h, Result{err = .Invalid})`. Because `end_native` did not run, `client.notify` is never called; and because `fail_on` (`window.odin:186`) ignores `.Invalid`, an `ime.Error.Allocation` from `ns_to_utf8` is silently dropped instead of reported as `.Allocation`.
  2. `install_class:1073` zeroes the process-global `saved = {}` before the swaps complete; if `install_class` is ever invoked on a second disposable class and fails, it clobbers the live class's saved IMP table.
  3. `readline_key:955` checks `name != "w" && name != "u"` case-sensitively, missing `Ctrl+W`/`Ctrl+U` when Caps Lock or Shift is active (`dispatch.odin:335` lowercases `ev.key`).
  4. `key_equivalent:983` calls `resample(h)` (which calls `configure` and `settle` -> `client.notify`) *before* checking whether `dispatch` handled the shortcut, firing client notifications on unhandled shortcuts (`Cmd+Q`, `Shift+Cmd+F`, etc.).
- **Fix:** Check delivery/focus readiness before `ns_to_utf8`; map `ime.Error.Allocation` to `Error.Allocation` and notify `client.notify` via `settle` or explicit notify on conversion error; remove the early `saved = {}` in `install_class` (publish `saved = loc` only after all swaps and `class_addMethod` calls succeed); match `"w"/"W"/"u"/"U"` in `readline_key`; only call `resample(h)` / `settle` in `key_equivalent` when the shortcut is one the panel handles (or guard `settle` inside `resample` so unchanged viewports don't spam `client.notify`).

---

### Medium Severity

#### R2-5. `covered_hi` returns wrong `actual_hi` when wrapped row 0 is scrolled above the viewport
- **Locations:** `odin/rich_editor/panel.odin:408-445`; `odin/rich_editor/native.odin:547-563`
- **Contract violated:** `design.md:118` (*"`firstRectForCharacterRange` returns the first visible fragment and reports the actual range covered"*)
- **Problem:** When a wrapped range spans row 0 (`[0..30]`, scrolled off the top) and row 1 (`[30..60]`, visible), `rl.ime_bounds_window` skips row 0 (`intersect(row0.rect, viewport)` is empty in `odin/rich_layout/clip.odin:144-147`) and returns row 1's rect. `bounds_for_range_ex` then calls `covered_hi(view, text, units, lo=0, hi=60)`, which scans `view.rows` for `rb.from <= lo && lo < rb.to`:
  - If row 0 is in `view.rows`, `covered_hi` matches row 0 and reports `30` (the scrolled-off row's end) instead of `60`.
  - If row 0 was culled from `view.rows`, no row satisfies `rb.from <= 0`, so `covered_hi` falls through and returns the full `units.to` even if row 2 (`[60..90]`) was also requested.
- **Fix:** Drop the separate `covered_hi` guess and resolve the first visible overlapping row directly (either by returning the matched row's `sub.to` from the row-by-row `ime_bounds_window` + `clip_to_text` loop, or by matching only rows whose `ime_bounds_window` rect intersects `p.text_clip`). Add a test with `scroll_y > row0.height` and a test with `viewport.clip` hiding row 0.

#### R2-6. Remaining OOM/invalidation edge cases (`splice_payload`, `bridge_command`, composing blur `selection_changed`, multiline OOM mapping)
- **Locations:** `odin/rich_editor/compose.odin:36, 128-138`; `odin/rich_editor/layout.odin:73-79`; `odin/rich_editor/native.odin:466, 637`
- **Problem:**
  1. `splice_payload` (`compose.odin:128-138`) uses `strings.builder_make(context.temp_allocator)` and ignores allocator errors on `write_string`, risking silent payload truncation on temp-allocator OOM before `commit_payload` clones it into `p.allocator`.
  2. `bridge_command` (`native.odin:466`) ignores the allocator error from `append(&b.queue, ev)` while returning `true` (command silently dropped).
  3. On composing blur (`layout.odin:73-79`), `accept_composition` calls `cancel_preview`, which unconditionally sets `r.selection_changed = true` (`compose.odin:36`) even when the committed directed selection equals `sel_before` (bypassing the check at `layout.odin:76`).
  4. Multiline `bridge_insert:637` maps any non-`.None` dispatch error (including `.Allocation`) to `ime.Error.Invalid_Range`.
- **Fix:** Allocate the spliced payload directly in `p.allocator` with checked `make([]u8, ...)` / `strings.concatenate` (eliminating the double copy and unchecked temp allocation); return `false` (or mark diverged/allocation) if `append(&b.queue, ev)` fails; let `configure:76` (and `dispatch:144`) determine `r.selection_changed` from actual directed endpoint comparison rather than unconditionally setting it in `cancel_preview`; map `Error.Allocation` to `ime.Error.Allocation` in multiline `bridge_insert`.

#### R2-7. Finding 9 remains open: Lean proof, replay public-API assertions, and non-ITF `tests/ime-copy.json`
- **Locations:** `odin/rich_editor/proofs/Editor.lean`, `odin/rich_editor/replay/main.odin:254-256, 492, 510-555`, `odin/rich_editor/tests/ime-copy.json`
- **Contract violated:** `design.md:125, 129`
- **Problem:** As noted in `implementation.md:75-78`, none of the Lean or replay items from Round 1 Finding 9 were implemented:
  1. `proofs/Editor.lean` still omits the symmetric UTF-16 unit-floor theorems (`IsPrefU`, `uFloor_isPref`, `uFloor_greatest`, `uFloor_unique`), `bFloor_mono`/`uFloor_mono`, and explicit 64-bit width preconditions.
  2. `replay/main.odin` still reads internal `Panel` fields instead of asserting `re.selected_range`, `re.marked_range`, `re.length_utf16`, and `frame_finished` `.Stale` vs `.None`.
  3. `odin/rich_editor/tests/ime-copy.json` is still a bare JSON array rejected by `replay` with `PARSE / Bad_Trace`.
- **Fix:** Complete the Lean theorems, replay public UTF-16 / `.Stale` checks, and replace `tests/ime-copy.json` with a valid ITF trace that `replay` passes with 0 leaks/bad frees.

#### R2-8. Finding 10 remains open: acceptance-matrix and windowless AppKit test coverage
- **Locations:** `odin/rich_editor/round2_test.odin`, `odin/rich_editor/gpu_test.odin`, `odin/rich_editor/headless_test.odin`, `odin/rich_editor/ime_test.odin`
- **Contract violated:** `design.md:133-140`
- **Problem:** Even once `round2_test.odin` compiles, the following required areas remain untested:
  1. **`gpu_test.odin` untouched:** no test for `Paint_Meta.classes` / `derive_classes` (justified and font-sized text), no test with `style.gutter.enabled = true` + `scroll_y > 0` inverse hits, and no poisoned-frame test (`Media_Log.failed = true`).
  2. **Clipped and scrolled `bounds_for_range_ex`:** no test where row 0 is outside `viewport.clip` (row-by-row fallback) or scrolled off top (`scroll_y > row0.height`).
  3. **Windowless AppKit adapter tests (`window.odin`):** `tests.md:42` incorrectly states that testing `install_class`, `wrap_*`, `wrap_key_down`, `key_equivalent`, `act_*`, and `ime.attach` cleanup requires launching a GUI. `vendor/gekko/ime/appkit_test.odin` and `vendor/gekko/window/window_test.odin` already demonstrate testing unregistered/private windowless `NSView` subclasses with typed Objective-C message dispatch on macOS without opening any window or app event loop.
  4. **Other Round 1 gaps still missing:** rich undo/redo restoring spans & marker IDs, cut deletion failure after clipboard write succeeded, clicking a visible media marker (`media_hit`), Shift-drag across soft-wrapped rows, `stale_geometry_misses` after `unmark` / failed reflow / identical-revision preview change, failed acceptance aborting cut and pointer actions, session repair failure (`b.dead = true`, `panel.input_dead = true`), and real callback reentrancy (from `Clipboard`/`Client` callbacks rather than setting `f.p.busy = 1` / `f.p.adapters = 1` manually).
- **Fix:** Add focused tests for each gap above and update `tests.md` and `implementation.md` with verified pass results once all foreground commands exit `0`.

---

## Commands to Verify After Round 3 Fixes

Run all commands in the foreground from the repository root with logs under `.raven`:

```sh
d=$(mktemp -d .raven/rich-editor-r3.XXXXXXXX)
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
