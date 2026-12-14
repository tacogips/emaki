# Independent Review (Round 3): `odin/rich_editor`

## Verdict

**CHANGES REQUESTED** — do not integrate or mark complete yet.

Round 3 made strong progress:
- **Lean (`proofs/Editor.lean`)** now proves all symmetric UTF-16 floor theorems, monotonicity, and explicit width preconditions, passing `.raven/raven lean prove` with `axiom audit ok` (245 declarations, 157 theorems, standard axioms only).
- **Quint (`editor.qnt`)** passes `quint check`, 8/8 named `_run` witnesses, and 1000×60 `safe` simulation.
- **`odin/rich_editor` itself compiles cleanly with `-vet`** (`0` errors, `0` warnings) when isolated from an unrelated external syntax error, **71/72 unit/IME/GPU tests pass** in both default and `-o:speed` with memory tracking (`0` leaks/bad frees), and **every replay gate passes** with the new public UTF-16 API and `frame_finished` `.Stale`/`.None`/`.Invalid` assertions: 2/2 replay self-tests, 8/8 `_run` witnesses, `tests/ime-copy.json`, and 100×60 Raven traces (`leaks=0 bad_frees=0`).

However, four issues block approval:
1. **External live-tree compile blocker (outside `odin/rich_editor`):** Every live-workspace `odin` invocation exits `1` because an untracked sibling file from a concurrent workflow, `odin/rich_paint/round5_test.odin:198`, uses the Odin keyword `distinct` as a variable name. Live-tree `odin` and `replay` gates must be re-run once `odin/rich_paint` compiles.
2. **Runtime test failure in `round2_test.odin:291-293` (R3-1):** `multiline_insert_validates_explicit_ranges` fails in both default and `-o:speed` because the test passes `ime.Range{1, 2}` against `"qa😀b"` (cutting the surrogate pair `'😀'` at units `[2, 4)`), which `checked_native_range` rightly rejects with `.Invalid_Range`.
3. **Production edge-case bugs in `native.odin` and `window.odin` (R3-2, R3-3, R3-4):** empty cross-line implicit marks trigger spurious `repair(b)`, `Bridge.cross_comp` can stay stale across non-native composition endings or composition replacement, `native_begin` drops `.Allocation` without failing/notifying the host, multiline `wrap_insert` leaves `session.last` stale on success, and `start_mark`'s empty explicit target does not reset `p.has_pref`.
4. **R2-8 acceptance-matrix & windowless AppKit test coverage remains largely open (R3-5):** Windowless AppKit wrapper tests (`window.odin`), `gpu_test.odin` additions (`derive_classes`, gutter + scroll inverse hits, poisoned frame), and several `design.md` acceptance-matrix regressions are still missing; `tests.md` and `implementation.md` still state `NOT RUN` / uncompiled.

---

## Verification Evidence (Foreground Runs)

All commands were executed in the foreground from `/Users/taco/gits/tacogips/emaki` with complete logs under `.raven/rich-editor-review-r3.L0CLciQQ/`.

### Live Workspace Tree (Authoritative)

| Check | Command | Exit | Log | Result |
| --- | --- | ---: | --- | --- |
| Odin check (`-no-entry-point -vet`) | `odin check odin/rich_editor -no-entry-point -vet` | `1` | `.raven/rich-editor-review-r3.L0CLciQQ/check.log` | Blocked externally by `odin/rich_paint/round5_test.odin(198:18)` (`distinct` keyword syntax error) |
| Odin check recheck | `odin check odin/rich_editor -no-entry-point -vet` | `1` | `.raven/rich-editor-review-r3.L0CLciQQ/check-recheck.log` | Same external blocker in `odin/rich_paint/round5_test.odin(198:18)` |
| Odin tests (default, `-vet`, tracked) | `odin test odin/rich_editor -vet -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-editor-review-r3.L0CLciQQ/default` | `1` | `.raven/rich-editor-review-r3.L0CLciQQ/default.log` | Blocked externally by `odin/rich_paint/round5_test.odin(198:18)` |
| Odin tests (`-o:speed`, `-vet`, tracked) | `odin test odin/rich_editor -vet -o:speed -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-editor-review-r3.L0CLciQQ/speed` | `1` | `.raven/rich-editor-review-r3.L0CLciQQ/speed.log` | Blocked externally by `odin/rich_paint/round5_test.odin(198:18)` |
| Lean proof + axiom audit | `.raven/raven lean prove odin/rich_editor/proofs/Editor.lean` | `0` | `.raven/rich-editor-review-r3.L0CLciQQ/lean.log` | `axiom audit ok` (245 declarations, 157 theorems, `propext`/`Classical.choice`/`Quot.sound` only) |
| Quint check | `.raven/raven quint check odin/rich_editor/editor.qnt` | `0` | `.raven/rich-editor-review-r3.L0CLciQQ/quint-check.log` | Clean |
| Quint named witnesses (`_run$`) | `quint test odin/rich_editor/editor.qnt --match '_run$' --backend typescript --seed=12345 --out-itf .raven/rich-editor-review-r3.L0CLciQQ/{test}.itf.json` | `0` | `.raven/rich-editor-review-r3.L0CLciQQ/quint-test.log` | 8/8 passed (111ms) |
| Quint invariant simulation | `quint run odin/rich_editor/editor.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend typescript` | `0` | `.raven/rich-editor-review-r3.L0CLciQQ/quint-run.log` | 1000 samples × 60 steps, `safe` held with 0 violations |
| Replay tests (`-vet -vet-packages:main`) | `odin test odin/rich_editor/replay -vet -vet-packages:main -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-editor-review-r3.L0CLciQQ/replay-tests` | `1` | `.raven/rich-editor-review-r3.L0CLciQQ/replay-tests.log` | Blocked externally by `odin/rich_paint/round5_test.odin(198:18)` |
| Replay build (`-vet -vet-packages:main`) | `odin build odin/rich_editor/replay -vet -vet-packages:main -out:.raven/rich-editor-review-r3.L0CLciQQ/replay` | `1` | `.raven/rich-editor-review-r3.L0CLciQQ/replay-build.log` | Blocked externally by `odin/rich_paint/round5_test.odin(198:18)` |

### Isolated `odin/rich_editor` Verification (Read-Only Mirror Under `.raven/`)

To inspect `odin/rich_editor` itself without editing any repository file, we symlinked `vendor` and all `odin/*` packages under `.raven/rich-editor-review-r3.L0CLciQQ/iso/` while omitting `odin/rich_paint/*_test.odin` (retaining all production `odin/rich_paint` files verbatim):

| Check (Isolated Mirror) | Exit | Log | Result |
| --- | ---: | --- | --- |
| `odin check "$iso/odin/rich_editor" -no-entry-point -vet` | `0` | `.raven/rich-editor-review-r3.L0CLciQQ/iso-check.log` | Clean (`0` errors, `0` vet warnings) |
| `odin test "$iso/odin/rich_editor" -vet` (tracked memory, default) | `1` | `.raven/rich-editor-review-r3.L0CLciQQ/iso-default.log` | 71/72 passed, `0` leaks/bad frees; 1 failure: `round2_test.odin:292` (`multiline_insert_validates_explicit_ranges`) |
| `odin test "$iso/odin/rich_editor" -vet -o:speed` (tracked memory) | `1` | `.raven/rich-editor-review-r3.L0CLciQQ/iso-speed.log` | 71/72 passed, `0` leaks/bad frees; 1 failure: `round2_test.odin:292` (`multiline_insert_validates_explicit_ranges`) |
| `odin test "$iso/odin/rich_editor/replay" -vet -vet-packages:main` (tracked) | `0` | `.raven/rich-editor-review-r3.L0CLciQQ/iso-replay-tests.log` | 2/2 passed (24.7ms), `0` leaks/bad frees |
| `odin build "$iso/odin/rich_editor/replay" -vet -vet-packages:main` | `0` | `.raven/rich-editor-review-r3.L0CLciQQ/iso-replay-build.log` | Clean |
| `"$d/iso-replay" "$d"/*_run.itf.json` | `0` | `.raven/rich-editor-review-r3.L0CLciQQ/iso-replay-runs.log` | `Replayed 8 traces (rich_editor) leaks=0 bad_frees=0` |
| `"$d/iso-replay" odin/rich_editor/tests/ime-copy.json` | `0` | `.raven/rich-editor-review-r3.L0CLciQQ/iso-replay-reg.log` | `Replayed 1 traces (rich_editor) leaks=0 bad_frees=0` |
| `RAVEN_RUNNER="$iso/odin/rich_editor/replay" .raven/raven quint test odin/rich_editor/editor.qnt safe 100 60 12345` | `0` | `.raven/rich-editor-review-r3.L0CLciQQ/iso-raven-quint-test.log` | `Replayed 100 traces (rich_editor) leaks=0 bad_frees=0` (4439ms) |

Scope check: `mise.toml` has no `rich_editor` changes (the unstaged addition is an unrelated `verify:hop` task); all Round 3 edits stay within `odin/rich_editor/`.

---

## Round 2 Findings Status (R2-1 – R2-8)

| R2 # | Summary | R3 Status | Notes |
| --- | --- | --- | --- |
| R2-1 | Compile failure in `round2_test.odin:206` | **Resolved (isolated); live tree externally blocked** | Redeclaration fixed by coordinator; `odin/rich_editor` passes `-vet`. Now exposes latent runtime bug in `round2_test.odin:291` (see R3-1). Live workspace currently blocked by external `odin/rich_paint/round5_test.odin:198`. |
| R2-2 | Cross-line implicit mark cancel triggers `repair(b)` | **Partially fixed** | Normal cross-line mark -> cancel now passes `cross_line_implicit_mark_commit_and_cancel` with `0` repairs. Two residual `cross_comp`/empty-mark edge cases remain (see R3-2). |
| R2-3 | Empty-target mark caret mismatch & wrong `"abY"` assertion | **Resolved (1 minor gap)** | `finish_at`, `start_mark` empty explicit target, `"abかY"` assertion, and `empty_explicit_mark_places_caret_without_composing` all pass. Minor: `start_mark` does not clear `p.has_pref` when moving the caret (see R3-4). |
| R2-4 | Production AppKit wrapper defects | **Partially fixed (untested)** | `delivery_gate`, `conversion_failed`, `install_class` atomic `saved` publish, `readline_key` `"w"/"W"/"u"/"U"`, and silent unchanged `resample` are implemented. Residual issues in `native_begin` `.Allocation` handling and multiline `session.last` reset (see R3-3), and AppKit wrappers remain untested (see R3-5). |
| R2-5 | `covered_hi` wrong `actual_hi` when row 0 scrolled off | **Resolved** | `covered_hi` removed; row-by-row `bounds_for_range_ex` verified by `scrolled_wrapped_caret_skips_hidden_rows` and `clipped_first_row_falls_through_to_the_next_visible_row` at 1× and 2×. |
| R2-6 | `splice_payload`, `bridge_command`, blur `selection_changed`, multiline OOM | **Resolved** | Checked `strings.concatenate` in `p.allocator` with `take = true`, `bridge_command` reports `.Allocation` (tested), `cancel_preview` leaves `selection_changed` to endpoint comparison, and multiline `bridge_insert` maps `.Allocation`. |
| R2-7 | Lean symmetric UTF-16 proofs, replay public-API/Stale checks, ITF `tests/ime-copy.json` | **Resolved (isolated)** | Lean `axiom audit ok` (245 decls, 157 theorems); replay checks `length_utf16`, `selected_range`, `marked_range`, and `frame_finished` `.Stale`/`.None`/`.Invalid`; `tests/ime-copy.json` replays cleanly (`leaks=0 bad_frees=0`); 8/8 witnesses and 100×60 Raven traces pass. |
| R2-8 | Acceptance-matrix and windowless AppKit test coverage | **OPEN (partially addressed)** | 5 new tests in `round3_test.odin` pass, but AppKit wrapper tests, `gpu_test.odin` additions, and remaining acceptance-matrix cases are still missing (see R3-5). |

---

## Actionable Findings (Round 3)

### High Severity (Blocking)

#### R3-1. Failing test in `round2_test.odin:291-293` (`multiline_insert_validates_explicit_ranges`)
- **Location:** `odin/rich_editor/round2_test.odin:284-294`
- **Problem:** After line 284 inserts `"p\nq"` at `{0, 0}` on line 1 (`"a😀b"`), the document is `"x\np\nqa😀b"`. On line 290, `bridge_sync(&b)` projects the last line `"qa😀b"`, where `'q'` is UTF-16 unit `0`, `'a'` is unit `1`, `'😀'` is units `[2, 4)`, and `'b'` is unit `4`. Line 291 then passes `ime.Range{1, 2}` (units `[1, 3)`), which cuts the middle of the surrogate pair `'😀'`. `checked_native_range` rightly rejects it with `Range_Error.Cut` -> `ime.Error.Invalid_Range`, failing assertions at lines 292–293 in both default and `-o:speed`.
- **Fix:** Replace `ime.Range{1, 2}` with `ime.Range{2, 2}` (and update the comment to `line units 2..4`), which replaces `'😀'` with `"m\nn"` to produce `"x\np\nqam\nnb"`.

#### R3-2. `cross_comp` stale lifetime and empty cross-line implicit mark spurious `repair(b)`
- **Locations:** `odin/rich_editor/native.odin:144-163, 297-315`
- **Contract violated:** `design.md:112` (*"empty mark accepts deletion"*; *"A native cross-line implicit mark replaces the whole document selection through the preview and the session is rebuilt around it"*)
- **Problem:**
  1. **Empty cross-line implicit mark triggers `repair(b)`:** Suppose `"ab\ncd"` has cross-line selection `{1, 4}` (`"b\nc"`), and the client sends an empty implicit mark `bridge_mark(&b, "", {0, 0}, ime.MISSING)`. `begin_native` sets `b.cross = true`. `start_mark` creates the preview and immediately finishes via `finish_at`, committing the deletion cleanly (`p.cmds` becomes `"ad"`, `p.comp.active == false`). In `end_native:301`, the guard `case cross && op == .Mark && !b.diverged && b.panel.comp.active:` does not match because `comp.active` is `false`, so execution falls through to `consistent(b)` (`"ad"` != session `"cd"`) and triggers a spurious `repair(b)` (incrementing `b.repairs`).
  2. **Stale `b.cross_comp` after non-native composition exit or composition replacement:** `bridge_sync` (`native.odin:151-162`) clears a session mark when `!b.panel.comp.active` (e.g., after blur, pointer click, or headless undo/edit), but never resets `b.cross_comp = false`. Likewise, if an explicit `bridge_mark` targets outside `[ins.from, ins.to]` while `b.cross_comp == true`, `ime_mark` commits the cross-line composition and immediately starts a new single-line composition, keeping `b.panel.comp.active == true` so `end_native:313` leaves `b.cross_comp = true` for the new composition. On a subsequent `.Cancel`, `end_native:307` would skip `consistent(b)` even on a real single-line divergence.
- **Fix:**
  1. In `end_native:299`, handle empty cross-line marks alongside cross-line commits: `case cross && (op == .Commit || (op == .Mark && !b.panel.comp.active)) && !b.diverged:` (reproject via idle `bridge_sync` without repairing).
  2. Clear `b.cross_comp = false` whenever `bridge_sync` takes the `!b.panel.comp.active` path, and track the `p.serial` of the reseeded cross-line composition (or clear `b.cross_comp` in `end_native` whenever `p.serial` advanced from a different composition start). Add tests for both cases.

#### R3-3. `native_begin` drops `.Allocation` silently and multiline `wrap_insert` leaves `session.last` stale
- **Locations:** `odin/rich_editor/window.odin:795-803, 887-899, 925-927`
- **Contract violated:** `design.md:98, 112` (*"an allocation failure returns Allocation with the committed document unchanged"*; *"Notify after consistency is restored"*)
- **Problem:**
  1. In `wrap_insert:897` and `wrap_mark:925`, `native_begin` calls `begin_native`, which performs a second `strings.clone(payload, b.allocator)` (`native.odin:195`). If that clone fails with `ime.Error.Allocation`, `native_begin` writes `h.bridge.session.last = .Allocation` and returns `false`, and the wrapper returns immediately **without** calling `fail(h, .Allocation)` or `client.notify`. This contradicts `conversion_failed(h, .Allocation)` just above (lines 822–825), which calls `settle(h, Result{handled = true, err = .Allocation})` to fail the host and notify the client once.
  2. In `wrap_insert:890-893`, `if e != .None { h.bridge.session.last = e }` does not reset `session.last = .None` when a multiline insert succeeds (`e == .None`), leaving any earlier error code stale in `session.last` (unlike `ime.insert_text`, which unconditionally records `s.last = err`).
- **Fix:** When `begin_native` returns `.Allocation` inside `native_begin`, route through `settle(h, Result{handled = true, err = .Allocation})` (or pass ownership of the already-cloned `payload` from `wrap_insert`/`wrap_mark` into `begin_native` to avoid the redundant second clone altogether). In `wrap_insert:891`, set `h.bridge.session.last = e` unconditionally when `h.bridge.inited`.

### Medium Severity (Blocking for Acceptance Matrix)

#### R3-5. R2-8 acceptance-matrix and windowless AppKit test coverage still open (and docs stale)
- **Locations:** `odin/rich_editor/round3_test.odin`, `odin/rich_editor/gpu_test.odin`, `odin/rich_editor/headless_test.odin`, `odin/rich_editor/tests.md`, `odin/rich_editor/implementation.md`
- **Contract violated:** `design.md:133-140`
- **Problem:** Five good regressions were added in `round3_test.odin`, but all remaining R2-8 items (acknowledged in `tests.md:32-45`) are still untested:
  1. **Windowless AppKit wrappers (`window.odin`):** `install_class` (including failure atomicity preserving `saved`), `wrap_insert` (normal, multiline, `ns_to_utf8` error, unfocused refusal), `wrap_mark`, `wrap_unmark`, `wrap_cancel`, `wrap_do_command` (`cancelOperation:` vs movement selector), `wrap_key_down` / `readline_key` (`Ctrl+W`/`Ctrl+U` lower & upper case, suppressed while composing), `key_equivalent` (handled Cmd shortcuts vs silent pass-through on unhandled shortcuts), `act_*` menu actions, and `host_close` cleanup after failed `ime.attach`. Use the unregistered windowless `NSView` subclass pattern from `vendor/gekko/ime/appkit_test.odin`.
  2. **`gpu_test.odin` untouched:** no test for `Paint_Meta.classes` / `derive_classes` (justified block and `font_size` span), no test with `style.gutter.enabled = true` + `scroll_y > 0` inverse hits at 1× and 2×, and no poisoned-frame test (`Media_Log.failed = true` -> aborts frame, 0 live pins, damage retained).
  3. **Remaining `design.md:133-140` matrix cases:** undo/redo restoring rich spans and marker IDs; cut deletion failure after clipboard write succeeded; clicking a visible media marker (`media_hit` via `.Down` and `character_index`); Shift-drag across soft-wrapped rows; `stale_geometry_misses` after `unmark`, failed reflow, and identical-revision preview change; failed acceptance aborting cut and pointer (`.Down`) actions; session repair failure (`b.dead = true`, `panel.input_dead = true`, subsequent `dispatch` returns `.Native`); and real callback reentrancy from inside `Clipboard`/`Client` callbacks (rather than manual `f.p.busy = 1` / `f.p.adapters = 1`).
  4. **Docs stale:** `tests.md` and `implementation.md` still state `NOT RUN` / uncompiled and must be updated with real foreground exit codes and log paths once verified.
- **Fix:** Add focused tests covering items 1–3 above, fix R3-1 through R3-4, confirm the external `odin/rich_paint/round5_test.odin` syntax error is cleared, run the full foreground verification suite on the live workspace tree, and update `tests.md` and `implementation.md`.

### Low Severity

#### R3-4. `start_mark` empty explicit target does not clear `p.has_pref`
- **Location:** `odin/rich_editor/compose.odin:116-129`
- **Contract:** `design.md:100` (*"Reset preference on other selection changes."*)
- **Problem:** When `ev.target.present` moves the caret via `rc.set_selection(&p.cmds, want)` in `start_mark:122`, `p.has_pref` is not cleared, so a subsequent `Up`/`Down` key retains the pre-mark preferred column.
- **Fix:** Set `p.has_pref = false` alongside `rc.set_selection(&p.cmds, want)` at `compose.odin:122`.

---

## Note on External Workspace Blocker

`odin/rich_paint/round5_test.odin:198` (untracked file outside `odin/rich_editor`) currently breaks compilation of any package importing `odin/rich_paint`:
```text
odin/rich_paint/round5_test.odin(198:18) Syntax Error: Expected a type, got ':'
	has32, distinct := false, false
```
This file is outside `odin/rich_editor` scope and was not modified during review. Before final sign-off, once `odin/rich_paint` builds cleanly, run all commands below on the live repository tree (no mirror) and confirm every command exits `0`:

```sh
d=$(mktemp -d .raven/rich-editor-r4.XXXXXXXX)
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
