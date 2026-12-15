# Native Terminal Independent Review — Round 2

**Verdict: REJECTED (Changes Required)**

Independent source audit and foreground verification of Round 2 against the parent contract ([odin/terminal/design.md](../../../odin/terminal/design.md)), the native design ([odin/terminal/native_notes/design.md](../../../odin/terminal/native_notes/design.md)), Round 1 review ([review.md](../../../odin/terminal/native_notes/review.md)), the public `emaki_terminal` core, Darwin SDK headers, and reference sources ([term.rs](../../../.raven/terminal-reference/crates/emaki-core/src/term.rs), [term_view.rs](../../../.raven/terminal-reference/crates/emaki-gpui/src/term_view.rs)).

No code, proof, model, `review.md`, `mise.toml`, or core file was edited by this review; no GUI window (`--smoke`) or real user shell was launched.

---

## Executive Summary

Round 2 made substantial progress: **F1** (coordinator fix), **F2** (sprite UAF), **F4** (`quint run --invariant=safe`), **F5** (13/13 named ITF replays with production `Ledger` + `term.Session`), **F7**, **F9**, **F10**, **F12** (`adapter_release`), **F13**, and the **F14** header-overlap fix all landed cleanly. `process` (27/27 + 28/28 fixtures) and `view` (11/11) pass `-vet` in both `-o:none` and `-o:speed` with zero memory leaks.

However, Round 2 **cannot be accepted** because independent foreground verification found:

1. **Three hard verification gate failures**:
   - `Lifetime.lean` fails to prove (exit 1): three theorems use Mathlib's `by_contra` tactic, which does not exist in core Lean 4 (while `inv_step` itself proved cleanly).
   - `.raven/raven quint test` fails (exit 1): trace `16.itf.json` step 29 action `close` hits `STATE_MISMATCH` (`field cancelling: expected true actual false`) because `t_close` in `native.qnt` (and `.close` in `Lifetime.lean`) does not clear `cancelling := false`, diverging from `term.session_close`.
   - `odin test odin/terminal/app` fails in both `-o:none` and `-o:speed` (exit 1, 11/12 pass): `refused_cut_never_touches_the_clipboard` calls `Select_All` in Insert mode (which selects only the editable tail `[P, N)`), so `.Cut` succeeds instead of exercising the protected-selection guard.
2. **New Darwin x86_64 ABI bug in F11 (`resolve_dir`)**: `c_stat` links bare `"stat"` and reads `st_mode` at byte 4, which matches `__DARWIN_STRUCT_STAT64` on `arm64`, but on `amd64` bare `"stat"` is the legacy 32-bit-inode `struct stat` where offset 4 is `st_ino` and `st_mode` is at byte **8**.
3. **Remaining F3 close-in-callback reentrancy edges**: `host_close` calls `view_proj_cancel` (`ime.cancel`) even when `h.view.proj.in_hook > 0`, `text_done` calls `view_proj_flush` before checking `h.closing`, and `host_detach_text` ignores the `bool` result of `view_proj_destroy`.
4. **Major acceptance-matrix test gaps still unwritten**: offscreen Metal 1×/2× tests (`view/gpu_test.odin`), live-session View/IME/Hop tests beyond `retire_test.odin`/`ime_commit_test.odin`, most App host/callback/OOM matrix tests, and the F14 visual/timeout remainder.

---

## Verification Evidence

All commands were executed in the foreground from `/Users/taco/gits/tacogips/emaki` with scratch `TMPDIR`/`TMP`/`TEMP` resolved via `scripts/odin_paths.py` and complete logs preserved under `.raven/terminal-review-r2.Z7BKSeac/`.

| Gate | Command | Exit | Result | Complete Log |
| --- | --- | ---: | --- | --- |
| Deps: core | `mise exec -- python .agents/skills/odin-package-design/scripts/deps.py odin/terminal --forbid vendor/gekko --forbid odin/terminal/process --forbid odin/terminal/view` | 0 | PASS | [deps-core.log](../../../.raven/terminal-review-r2.Z7BKSeac/deps-core.log) |
| Deps: process | `mise exec -- python .agents/skills/odin-package-design/scripts/deps.py odin/terminal/process --forbid vendor/gekko` | 0 | PASS | [deps-process.log](../../../.raven/terminal-review-r2.Z7BKSeac/deps-process.log) |
| Deps: view | `mise exec -- python .agents/skills/odin-package-design/scripts/deps.py odin/terminal/view --forbid odin/terminal/process` | 0 | PASS | [deps-view.log](../../../.raven/terminal-review-r2.Z7BKSeac/deps-view.log) |
| Deps: app | `mise exec -- python .agents/skills/odin-package-design/scripts/deps.py odin/terminal/app --require odin/terminal/view --require odin/terminal/process` | 0 | PASS | [deps-app.log](../../../.raven/terminal-review-r2.Z7BKSeac/deps-app.log) |
| Core regression | `mise exec -- odin test odin/terminal -vet -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$work/core-none"` | 0 | PASS (53/53) | [odin-test-core.log](../../../.raven/terminal-review-r2.Z7BKSeac/odin-test-core.log) |
| `process` tests (`-o:none`) | `env MTL_DEBUG_LAYER=1 mise exec -- odin test odin/terminal/process -vet -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$work/process-none"` | 0 | PASS (27/27) | [odin-test-process-none.log](../../../.raven/terminal-review-r2.Z7BKSeac/odin-test-process-none.log) |
| `process` tests (`-o:speed`) | `env MTL_DEBUG_LAYER=1 mise exec -- odin test odin/terminal/process -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$work/process-speed"` | 0 | PASS (27/27) | [odin-test-process-speed.log](../../../.raven/terminal-review-r2.Z7BKSeac/odin-test-process-speed.log) |
| `process` fixtures | `mise exec -- odin test odin/terminal/process -vet -define:TERMINAL_FIXTURES=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$work/process-fixtures"` | 0 | PASS (28/28, arm64) | [odin-test-process-fixtures.log](../../../.raven/terminal-review-r2.Z7BKSeac/odin-test-process-fixtures.log) |
| `view` tests (`-o:none`) | `env MTL_DEBUG_LAYER=1 mise exec -- odin test odin/terminal/view -vet -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$work/view-none"` | 0 | PASS (11/11) | [odin-test-view-none.log](../../../.raven/terminal-review-r2.Z7BKSeac/odin-test-view-none.log) |
| `view` tests (`-o:speed`) | `env MTL_DEBUG_LAYER=1 mise exec -- odin test odin/terminal/view -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$work/view-speed"` | 0 | PASS (11/11) | [odin-test-view-speed.log](../../../.raven/terminal-review-r2.Z7BKSeac/odin-test-view-speed.log) |
| `app` tests (`-o:none`) | `env MTL_DEBUG_LAYER=1 mise exec -- odin test odin/terminal/app -vet -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$work/app-none"` | **1** | **FAIL** (11/12; `refused_cut_never_touches_the_clipboard`) | [odin-test-app-none.log](../../../.raven/terminal-review-r2.Z7BKSeac/odin-test-app-none.log) |
| `app` tests (`-o:speed`) | `env MTL_DEBUG_LAYER=1 mise exec -- odin test odin/terminal/app -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$work/app-speed"` | **1** | **FAIL** (11/12; `refused_cut_never_touches_the_clipboard`) | [odin-test-app-speed.log](../../../.raven/terminal-review-r2.Z7BKSeac/odin-test-app-speed.log) |
| `app` binary build | `mise exec -- odin build odin/terminal/app -vet -out:"$work/terminal"` | 0 | PASS | [odin-build-app.log](../../../.raven/terminal-review-r2.Z7BKSeac/odin-build-app.log) |
| `app --bogus` CLI check | `"$work/terminal" --bogus` | 2 | PASS (exit 2 before native init) | [app-bogus.log](../../../.raven/terminal-review-r2.Z7BKSeac/app-bogus.log) |
| Lean proof | `mise exec -- .raven/raven lean prove odin/terminal/native_notes/Lifetime.lean` | **1** | **FAIL** (`by_contra` unknown tactic at L201/L210/L282) | [lean-prove.log](../../../.raven/terminal-review-r2.Z7BKSeac/lean-prove.log) |
| Quint check | `mise exec -- .raven/raven quint check odin/terminal/native_notes/native.qnt` | 0 | PASS | [quint-check.log](../../../.raven/terminal-review-r2.Z7BKSeac/quint-check.log) |
| Replay driver build | `mise exec -- odin build odin/terminal/native_notes/replay -vet -vet-packages:main -out:"$work/native-replay"` | 0 | PASS | [odin-build-replay.log](../../../.raven/terminal-review-r2.Z7BKSeac/odin-build-replay.log) |
| Quint named tests | `mise exec -- quint test odin/terminal/native_notes/native.qnt --match 'Test$' --backend rust --seed=12345 --out-itf "$work/{test}.itf.json"` | 0 | PASS (13/13) | [quint-test.log](../../../.raven/terminal-review-r2.Z7BKSeac/quint-test.log) |
| Replay named ITFs | `"$work/native-replay" "$work"/*Test.itf.json` | 0 | PASS (13/13, `leaks=0 bad_frees=0`) | [replay-all.log](../../../.raven/terminal-review-r2.Z7BKSeac/replay-all.log) |
| Replay mutation check | `"$work/native-replay" "$work/bad.json"` (tampered `started`) | 1 | PASS (detects step 5 `field started: expected 2 actual 1`) | [replay-mutated.log](../../../.raven/terminal-review-r2.Z7BKSeac/replay-mutated.log) |
| Quint invariant run | `mise exec -- quint run odin/terminal/native_notes/native.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend rust --verbosity=1` | 0 | PASS (0 violations) | [quint-run.log](../../../.raven/terminal-review-r2.Z7BKSeac/quint-run.log) |
| Raven Quint test | `env RAVEN_RUNNER=odin/terminal/native_notes/replay mise exec -- .raven/raven quint test odin/terminal/native_notes/native.qnt safe 100 60 12345` | **1** | **FAIL** (`16.itf.json` step 29 `close`: `cancelling` mismatch) | [raven-quint-test.log](../../../.raven/terminal-review-r2.Z7BKSeac/raven-quint-test.log) |
| Coordinator `--smoke` | Not run (GUI launch prohibited in review; coordinator only) | N/A | **NOT RUN** | — |

Scope check via read-only `git status --short -- odin/terminal mise.toml`: zero edits to core `odin/terminal/*.odin` files; `mise.toml` changes are coordinator-owned task/backend registrations (`verify:terminal-native`, `test:terminal-native`, `smoke:terminal-native`); `review.md` is untouched.

---

## Round 1 Finding Disposition (F1–F14)

| ID | Round 2 Verdict | Independent Verification Notes |
| --- | --- | --- |
| **F1** | **VERIFIED FIXED** | Coordinator fix preserved in [ime_view.odin](../../../odin/terminal/view/ime_view.odin#L240-L263); `ime_commits_against_the_editable_tail` passes in `-o:none` and `-o:speed`. |
| **F2** | **FIXED (minor non-UAF edge)** | `retire_sprite` returns `bool`; refused sprites are never freed by `entry_destroy`, `entry_ensure_sprites`, `view_evict`, `view_release_rows`, `view_drop_labels`, or `view_label`. All 4 tests in [retire_test.odin](../../../odin/terminal/view/retire_test.odin) pass. Minor edge noted in **R2-6a** (`l.ok = false` on refused scale-change label). |
| **F3** | **PARTIALLY FIXED** | Deferred view release via `host_release_view` + `host_unwind` works for `in_key` (tested and passing), and `view_destroy` no longer zeroes a bound projection. Remaining reentrancy/unwind bugs in **R2-5**. |
| **F4** | **VERIFIED FIXED** | `withdrawn` credit accounting added; `quint run --invariant=safe` passes 1000×60 with 0 violations and `close_withdraws_credit_Test` passes & replays. |
| **F5** | **VERIFIED FIXED** | `step_hold` replaced with `.expect(...)`; all 13/13 named ITF traces pass replay (`leaks=0 bad_frees=0`). |
| **F6** | **MOSTLY FIXED (2 blocking failures)** | Semantics aligned to Apply XOR Retire, `cancelling`, `rejectStart`/`completeRej`/`retireRej`, `applyFail`, `signal_recorded`, `transition_safe` in `safe`, and replay now drives production `term.Session` + `tp.Ledger`. Blocked by **R2-1** (`Lifetime.lean` `by_contra` compile error) and **R2-2** (`close` fails to clear `cancelling` in Lean & Quint, failing `.raven/raven quint test`). |
| **F7** | **VERIFIED FIXED** | [host.odin](../../../odin/terminal/app/host.odin#L574-L585) forwards non-Insert/prompt Return to `host_core_key(h, "enter", false)`; both tests pass. |
| **F8** | **CODE FIXED / TEST BROKEN** | Production guard in [host.odin](../../../odin/terminal/app/host.odin#L662-L678) is correct, but its new test fails (**R2-3**). Failed-write and reentrant-mutation cut tests still missing. |
| **F9** | **VERIFIED FIXED** | [host.odin](../../../odin/terminal/app/host.odin#L364-L379) retires a pending rejected start via `session_retire` when `.Cancelling`; `cancelled_refused_start_retires_from_the_rejection` passes. |
| **F10** | **VERIFIED FIXED (code only)** | [paint.odin](../../../odin/terminal/view/paint.odin#L101-L105) and [paint.odin](../../../odin/terminal/view/paint.odin#L172-L187) use `prompt_row` and decode `e.src[local:]` cleanly with bounds check (`head < row_end`). Still lacks Metal pixel test. |
| **F11** | **PARTIALLY FIXED (x86_64 ABI bug)** | Works on `arm64`, but bare `"stat"` breaks on Darwin `amd64` (**R2-4**). Still lacks an execute-only (`0111`) directory test. |
| **F12** | **FIXED IN ADAPTER** | [adapter.odin](../../../odin/terminal/process/adapter.odin#L230-L246) checks `ledger_release` before freeing/counting. Note `fake_release` mismatch (**R2-6b**) and missing stale-copy release test. |
| **F13** | **VERIFIED FIXED** | [host.odin](../../../odin/terminal/app/host.odin#L269-L278) rejects non-finite timestamps before recording; `nonfinite_timestamps_are_never_fresh` passes. |
| **F14** | **PARTIALLY FIXED** | Header hint/status overlap fixed in [paint.odin](../../../odin/terminal/view/paint.odin#L279-L303). Italic slant, `"TERM: "` badge, Hop-active hint text, Hop button `#ebcb8b` color, prompt accent color, and worker-join timeout remain open (**R2-6c**). |

---

## Actionable Findings (Round 2)

### Critical Findings (Blocking Gate Failures)

#### R2-1. `Lifetime.lean` Fails to Prove: `by_contra` Is Not a Core Lean 4 Tactic
- **Location:** [Lifetime.lean](../../../odin/terminal/native_notes/Lifetime.lean#L200-L216), [Lifetime.lean](../../../odin/terminal/native_notes/Lifetime.lean#L280-L286)
- **Evidence:** `.raven/raven lean prove odin/terminal/native_notes/Lifetime.lean` exits **1** ([lean-prove.log](../../../.raven/terminal-review-r2.Z7BKSeac/lean-prove.log)): `error: unknown tactic` at lines 201, 210, and 282. (Notably, `inv_step` at lines 186–189 proved cleanly.)
- **Cause:** `by_contra` comes from Mathlib (`Mathlib.Tactic.ByContra`); `Lifetime.lean` uses core Lean only.
- **Fix:** Replace `by_contra` in `start_needs_credit`, `reject_needs_credit`, and `release_needs_resolution` with core Lean tactics (e.g., `simp only [step] at h; split at h; · rename_i hg; exact ...; · exact absurd rfl h`).

#### R2-2. `.raven/raven quint test` Fails: `close` Leaves `cancelling = true` in `native.qnt` and `Lifetime.lean`
- **Location:** [native.qnt](../../../odin/terminal/native_notes/native.qnt#L295-L298), [Lifetime.lean](../../../odin/terminal/native_notes/Lifetime.lean#L140-L142), vs [submit.odin](../../../odin/terminal/submit.odin#L440-L455) and [replay/main.odin](../../../odin/terminal/native_notes/replay/main.odin#L529)
- **Evidence:** `.raven/raven quint test` exits **1** ([raven-quint-test.log](../../../.raven/terminal-review-r2.Z7BKSeac/raven-quint-test.log)) on `.raven/traces.1981016276/16.itf.json` step 29 action `close`: `STATE_MISMATCH — field cancelling: expected true actual false`.
- **Cause:** Production `term.session_close` transitions `s.phase` from `.Cancelling` to `.Closed`, so `term.session_phase(sess) == .Cancelling` becomes `false`. Both `t_close` (`native.qnt`) and `.close` (`Lifetime.lean`) set `closed := true` without clearing `cancelling := false`.
- **Fix:** Set `cancelling: false` in `t_close` (`native.qnt`) and `cancelling := false` in `.close` (`Lifetime.lean`). Notice `stop_cause` (`stopped → cancelling ∨ keyRetired ∨ closed`) still holds because `closed` becomes `true`. Add a named `close_while_cancelling_Test` in `native.qnt` and re-run `lean prove`, `quint test`, `quint run`, `native-replay`, and `.raven/raven quint test`.

#### R2-3. `odin test odin/terminal/app` Fails: `refused_cut_never_touches_the_clipboard` Runs `Select_All` in Insert Mode
- **Location:** [host_r2_test.odin](../../../odin/terminal/app/host_r2_test.odin#L72-L86)
- **Evidence:** `odin test odin/terminal/app` exits **1** in both `-o:none` ([odin-test-app-none.log](../../../.raven/terminal-review-r2.Z7BKSeac/odin-test-app-none.log)) and `-o:speed` ([odin-test-app-speed.log](../../../.raven/terminal-review-r2.Z7BKSeac/odin-test-app-speed.log)): `expected !host_command(&h, .Cut) to be true`, clipboard became `"echo hi"`, input became `""`, `cuts == 1`.
- **Cause:** `setup` leaves the session in **Insert** mode. Per [odin/terminal/design.md](../../../odin/terminal/design.md#L100), `Cmd+A` in Insert mode selects only the editable tail `[P, N)` (`"echo hi"`), NOT the protected transcript. Thus `.Cut` legitimately succeeded and the F8 guard in `host.odin:665` was never exercised.
- **Fix:** Enter Normal mode (`KEY_ESCAPE`) before `host_command(&h, .Select_All)` so the selection spans the protected transcript, AND add a second test case with a crossing selection (`term.session_select(&h.sess, 0, term.session_len(&h.sess))`) in Insert mode plus failed-write and reentrant-mutation cut tests.

---

### High Findings (ABI / Callback Lifetime Safety)

#### R2-4. `resolve_dir` Links Bare `"stat"` With Hardcoded Offset 4 (Breaks on Darwin `amd64`)
- **Location:** [darwin.odin](../../../odin/terminal/process/darwin.odin#L113-L114) and [darwin.odin](../../../odin/terminal/process/darwin.odin#L608-L625)
- **Cause:** Verified directly against macOS SDK `<sys/stat.h>` (`__DARWIN_STRUCT_STAT64` vs legacy `struct stat`). On `arm64`, the symbol `stat` uses `__DARWIN_STRUCT_STAT64` (`st_dev` at 0, `st_mode` at **4**), so tests pass on Apple Silicon. However, on Darwin `amd64`, bare `"stat"` resolves to the legacy 32-bit-inode `struct stat` where offset 4 is `st_ino` (`u32`) and `st_mode` is at offset **8**! The comment *"struct stat keeps st_mode (u16) at byte 4 on both Darwin architectures"* is incorrect.
- **Impact:** On Intel macOS (`amd64`), `resolve_dir` reads the low 16 bits of the inode number as `st_mode`, falsely rejecting valid directories as `.Not_Directory` (or accepting non-directories).
- **Fix:** Use `when ODIN_ARCH == .amd64 { @(link_name = "stat$INODE64") } else { @(link_name = "stat") }` (or use Odin's `core:sys/posix` `posix.stat`), and add an execute-only (`0111`) directory test in `adapter_test.odin`.

#### R2-5. Remaining F3 Close-in-Callback Reentrancy & Unwind Defects
- **Location:** [hooks.odin](../../../odin/terminal/app/hooks.odin#L210-L233) and [native.odin](../../../odin/terminal/app/native.odin#L139-L145)
- **Issues:**
  1. **Reentrant `ime.cancel` in `host_close`** (`hooks.odin:230-232`): `host_close` calls `tv.view_proj_cancel(&h.view)` -> `ime.cancel(&p.sess)` unconditionally, even when `h.view.proj.in_hook > 0` (i.e. inside a `proj_changed` callback from `ime.Session`), mutating `ime.Session` reentrantly mid-notification.
  2. **Post-close `view_proj_flush` in `text_done`** (`native.odin:139-145`): When `host_close` fires while `h.in_native > 0`, `text_done` unconditionally runs `tv.view_proj_flush(&h.view)` (which calls `ime.session_reset` against a `.Closed` session) *before* `host_unwind` checks `h.closing` and detaches/destroys the view.
  3. **Ignored return value in `host_detach_text`** (`hooks.odin:210-215`): `tv.view_proj_destroy(&h.view)` returns `bool`, but `host_detach_text` ignores it and unconditionally clears `.Proj`, clears `h.detach_pending`, and returns `true`.
- **Fix:**
  - Skip `tv.view_proj_cancel` in `host_close` when `h.view.proj.in_hook > 0` (mark `p.dirty = true` / let `host_detach_text` on unwind cancel and destroy safely).
  - In `text_done`, guard `if !h.closing { tv.view_proj_flush(&h.view) }` (and run `host_unwind` when `!h.in_key && h.in_native == 0`).
  - In `host_detach_text`, check `if !tv.view_proj_destroy(&h.view) { h.detach_pending = true; return false }` before clearing `.Proj`.

---

### Medium / Low Findings (Edge Cases & Presentation Remainder)

#### R2-6. Minor Edge Cases and Unfinished F14 Remainder
- **R2-6a. `view_retire_sprites` clears `l.ok` on refused label retirement** ([rowcache.odin](../../../odin/terminal/view/rowcache.odin#L283-L286)): If `retire_sprite(v, &l.sprite)` returns `false`, `l` stays in `v.labels` with `l.ok = false`. If `v.scale` later returns to `l.scale`, `view_label` hits the cache and returns `l` with `l.ok == false` permanently (label stays invisible until evicted). Only clear `l.ok = false` when `retire_sprite` returns `true` (or rebuild when `!l.ok`).
- **R2-6b. `fake_release` frees before checking `ledger_release`** ([fake.odin](../../../odin/terminal/process/fake.odin#L210-L219)): Unlike `adapter_release` (fixed for F12), `fake_release` still calls `envelope_free` and increments `f.releases` unconditionally before `ledger_release`. Align `fake_release` with `adapter_release` and add a stale-copy release test.
- **R2-6c. F14 visual & runtime parity remainder**:
  - Italic rendering is still upright ([style.odin](../../../odin/terminal/view/style.odin#L38)); parent contract ([odin/terminal/design.md](../../../odin/terminal/design.md#L204-L205)) requires weight and slant.
  - Header/prompt parity with [term_view.rs](../../../.raven/terminal-reference/crates/emaki-gpui/src/term_view.rs#L120-L157) still missing: `"TERM: "` filled mode badge, Hop-active hint replacement (`"HOP ACTIVE (N targets) — type label to jump, Esc to cancel"`), `#ebcb8b` (`HOP_BG`) Hop button fill, and `ACCENT` ink for the prompt row.
  - `adapter_stop_worker` ([adapter.odin](../../../odin/terminal/process/adapter.odin#L136)) still has no join timeout.

---

## Acceptance Matrix Coverage Assessment (Round 2)

| Acceptance Gate | Status | Independent Assessment |
| --- | --- | --- |
| Imports & CLI boundary | **PASS** | All 4 `deps.py` checks pass (exit 0); `app --bogus` exits 2 before native init; core untouched and 53/53 core tests pass. |
| Authority (no auto-exec) | **PASS** | Default `/bin/sh -c <cmd>` is reachable only via interactive `host_use_real` -> `host_return` -> `session_submit` -> `host_dispatch`. F7 and F13 fixed and tested. |
| Process adapter & fixtures | **PARTIAL PASS** | 27/27 unit + 11⁵ differential tests pass (`-o:none` & `-o:speed`, 0 leaks); 28/28 fixture tests pass on `arm64`. Blocked on **R2-4** (`amd64` `stat$INODE64`), plus missing `0111` `resolve_dir` test, stale-copy release test, and parent-cwd-unchanged assertion. |
| Lifetime proofs & Quint replay | **FAIL** | `quint check`, `quint test` (13/13), `native-replay` (13/13 + tamper check), and `quint run --invariant=safe` (1000×60) all PASS! Blocked by **R2-1** (`Lifetime.lean` `by_contra`) and **R2-2** (`.raven/raven quint test` `close`/`cancelling` mismatch). |
| View, IME & Hop integration | **INCOMPLETE** | 11/11 view tests pass (including 4 new F2 `retire_test.odin` tests) plus `ime_commit_test.odin`. Still missing live-session IME surrogate-cut/stale-revision/caret/hit tests, Hop start/singleton/narrowing/jump/scroll-invalidation tests, `view_pointer` drag/Shift/button tests, and `view_sync`/`view_scroll` tests. |
| Offscreen Metal (1× & 2×) | **MISSING** | `view/gpu_test.odin` is **still not written**. Zero BGRA readback, clip sentinel, ink mask, Japanese/preedit/ANSI/selection/caret/blur/Hop pixel, shaped-row count, scale-rebuild, or zero-size recovery verification exists. |
| App host / callback matrix | **FAIL / INCOMPLETE** | 11/12 tests pass; `refused_cut_never_touches_the_clipboard` fails (**R2-3**). Still missing paste (valid, CR/LF, NUL, invalid UTF-8, reentrant), failed-write/reentrant cut, history recall, Ex non-dispatch, Hop Return, stale K, apply-first/cancel-first, held-envelope OOM retry, and acquisition-failure injection. |
| Coordinator `--smoke` | **NOT RUN** | Prohibited in review (GUI launch); coordinator runs `mise run smoke:terminal-native` after fixing R2-1..R2-5. |

---

## Recommended Fix Order (Round 3)

1. **Unblock the 3 failing gates immediately**:
   - Fix **R2-1** (`Lifetime.lean`: replace `by_contra` at lines 201, 210, 282 with core Lean `split at h`).
   - Fix **R2-2** (`native.qnt:295` and `Lifetime.lean:140`: clear `cancelling := false` in `close`, add `close_while_cancelling_Test`).
   - Fix **R2-3** (`host_r2_test.odin:78`: switch to Normal mode before `Select_All`, plus add crossing-selection, failed-write, and reentrant cut tests).
2. **Fix ABI & callback lifetime bugs**:
   - Fix **R2-4** (`darwin.odin`: `stat$INODE64` on `amd64` / `core:sys/posix`, plus `0111` `resolve_dir` test).
   - Fix **R2-5** (`hooks.odin`/`native.odin`: guard `view_proj_cancel` on `in_hook > 0`, guard `view_proj_flush` on `!h.closing`, check `view_proj_destroy` return in `host_detach_text`).
   - Fix **R2-6** (`rowcache.odin` `l.ok`, `fake.odin` `fake_release`, and F14 visual/timeout remainder as scoped).
3. **Close the acceptance-matrix test gaps**:
   - Write `view/gpu_test.odin` (1× and 2× offscreen Metal BGRA readback, clip sentinels, ink masks, shaped-row count, scale change, zero-size recovery).
   - Add live-session View/IME/Hop tests and the remaining App host callback/interleaving/OOM matrix tests.
4. **Re-run all verification gates in foreground** (`mise run verify:terminal-native test:terminal-native`, core regression, and `deps.py`) with complete logs under `.raven/`, then coordinator runs `mise run smoke:terminal-native` and `mise run test`.
