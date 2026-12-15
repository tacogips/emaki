# Native Terminal Independent Review — Round 3

**Verdict: APPROVED (Conditional on Coordinator `smoke:terminal-native` & `mise run test`; Non-Blocking Follow-Ups Tracked)**

Independent source audit and foreground verification of Round 3 against the parent contract ([odin/terminal/design.md](../../../odin/terminal/design.md)), the native design ([odin/terminal/native_notes/design.md](../../../odin/terminal/native_notes/design.md)), prior reviews ([review.md](../../../odin/terminal/native_notes/review.md), [review-r2.md](../../../odin/terminal/native_notes/review-r2.md)), the public `emaki_terminal` core, macOS SDK headers (`<sys/stat.h>`, `<sys/cdefs.h>`), and reference sources ([term.rs](../../../.raven/terminal-reference/crates/emaki-core/src/term.rs), [term_view.rs](../../../.raven/terminal-reference/crates/emaki-gpui/src/term_view.rs)).

No code, proof, model, `review.md`, `review-r2.md`, `mise.toml`, or core file was edited by this review; no git write, GUI window (`--smoke`), or real user shell was launched. This report replaces the unverified `"NOT RUN"` resolution draft that Round 3's implementer placed at `review-r3.md` with independent foreground execution results and source verification.

---

## Executive Summary

Every blocking and high-severity defect from Round 2 (**R2-1**, **R2-2**, **R2-3**, **R2-4**, **R2-5**) and the safety-relevant medium items (**R2-6a**, **R2-6b**) are **verified fixed**. All formal verification gates, dependency checks, core regressions, package tests, fixture tests, and brand-new offscreen Metal 1×/2× GPU tests pass in the foreground in both `-o:none` and `-o:speed` with `-vet`, `MTL_DEBUG_LAYER=1`, and `ODIN_TEST_FAIL_ON_BAD_MEMORY=true` — with **zero compiler warnings, zero Metal API validation errors, zero memory leaks, and zero optimization regressions**.

- **Coordinator fixes preserved intact**:
  - **R2-1**: [Lifetime.lean](../../../odin/terminal/native_notes/Lifetime.lean#L200-L288) uses core Lean `Classical.byContradiction` and proves cleanly (`200 declarations, 98 theorems, only propext/Classical.choice/Quot.sound`).
  - **R2-2**: [native.qnt](../../../odin/terminal/native_notes/native.qnt#L295-L298) and [Lifetime.lean](../../../odin/terminal/native_notes/Lifetime.lean#L140-L142) clear `cancelling := false` in `close`, `close_cancelling_Test` passes and replays, and `.raven/raven quint test` replays **100/100** traces (`leaks=0 bad_frees=0`).
- **Round 3 fixes verified**:
  - **R2-3**: `refused_cut_never_touches_the_clipboard` now selects across the protected transcript (`prompt_start > 0`) and `editable_tail_cut_writes_the_clipboard_once` acts as the positive control. All 16/16 `app` tests pass in `-o:none` and `-o:speed`.
  - **R2-4**: `c_stat` links `stat$INODE64` on `amd64` and `stat` on `arm64` via `STAT_SYMBOL`, matching macOS SDK `__DARWIN_STRUCT_STAT64` (`st_dev` @0, `st_mode` @4). Both `arm64` runtime (`resolve_dir_accepts_execute_only_directories_and_rejects_files` creating a `0111` directory + testing `/etc/hosts`) and `darwin_amd64` cross-check (`odin check -target:darwin_amd64 -vet`) pass.
  - **R2-5**: `view_proj_cancel` guards `p.in_hook > 0`, `text_done` skips `view_proj_flush` when `h.closing || h.closed`, and `host_detach_text` preserves `.Proj`/`detach_pending` when `view_proj_destroy` returns `false`. All 3 new tests pass.
  - **R2-6a & R2-6b**: `view_retire_sprites` clears `l.ok` only when `retire_sprite` succeeds, and `fake_release` consults `ledger_release` before freeing/counting (tested by `fake_release_ignores_stale_and_duplicate_copies`).
  - **Offscreen Metal GPU verification**: [view/gpu_test.odin](../../../odin/terminal/view/gpu_test.odin) adds 13 real Metal readback tests (1× and 2×) driving the actual `View` (`view_resize`, `view_encode`, `view_collect`) with genuine pixel, color, clip-sentinel, and row-shaping assertions — all 24/24 `view` tests pass under `MTL_DEBUG_LAYER=1` in both `-o:none` and `-o:speed`.

Remaining open items are non-blocking polish and test-breadth follow-ups (**R2-6c** visual/timeout remainder, minor callback hardening **R3-1**, and remaining acceptance-matrix test breadth **R3-2**), plus coordinator-only GUI `--smoke` and full `mise run test`.

---

## Verification Evidence

All commands were executed in the foreground from `the repository root` with private `TMPDIR`/`TMP`/`TEMP` resolved via `python3 -B scripts/odin_paths.py` (cleaned on exit) and complete logs preserved under `.raven/terminal-review-r3.1CgsEAbf/`.

| Gate | Command | Exit | Result | Complete Log |
| --- | --- | ---: | --- | --- |
| Deps: core | `mise exec -- python .agents/skills/odin-package-design/scripts/deps.py odin/terminal --forbid vendor/gekko --forbid odin/terminal/process --forbid odin/terminal/view` | 0 | PASS | [deps-core.log](../../../.raven/terminal-review-r3.1CgsEAbf/deps-core.log) |
| Deps: process | `mise exec -- python .agents/skills/odin-package-design/scripts/deps.py odin/terminal/process --forbid vendor/gekko` | 0 | PASS | [deps-process.log](../../../.raven/terminal-review-r3.1CgsEAbf/deps-process.log) |
| Deps: view | `mise exec -- python .agents/skills/odin-package-design/scripts/deps.py odin/terminal/view --forbid odin/terminal/process` | 0 | PASS | [deps-view.log](../../../.raven/terminal-review-r3.1CgsEAbf/deps-view.log) |
| Deps: app | `mise exec -- python .agents/skills/odin-package-design/scripts/deps.py odin/terminal/app --require odin/terminal/view --require odin/terminal/process` | 0 | PASS | [deps-app.log](../../../.raven/terminal-review-r3.1CgsEAbf/deps-app.log) |
| Core regression | `mise exec -- odin test odin/terminal -vet -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$work/core-none"` | 0 | PASS (53/53) | [odin-test-core.log](../../../.raven/terminal-review-r3.1CgsEAbf/odin-test-core.log) |
| `process` (`-o:none`) | `env MTL_DEBUG_LAYER=1 mise exec -- odin test odin/terminal/process -vet -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$work/process-none"` | 0 | PASS (28/28) | [odin-test-process-none.log](../../../.raven/terminal-review-r3.1CgsEAbf/odin-test-process-none.log) |
| `process` (`-o:speed`) | `env MTL_DEBUG_LAYER=1 mise exec -- odin test odin/terminal/process -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$work/process-speed"` | 0 | PASS (28/28) | [odin-test-process-speed.log](../../../.raven/terminal-review-r3.1CgsEAbf/odin-test-process-speed.log) |
| `process` fixtures | `mise exec -- odin test odin/terminal/process -vet -define:TERMINAL_FIXTURES=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$work/process-fixtures"` | 0 | PASS (30/30, arm64) | [odin-test-process-fixtures.log](../../../.raven/terminal-review-r3.1CgsEAbf/odin-test-process-fixtures.log) |
| `process` `amd64` check | `mise exec -- odin check odin/terminal/process -target:darwin_amd64 -vet -no-entry-point` | 0 | PASS (`stat$INODE64` branch) | [check-process-amd64.log](../../../.raven/terminal-review-r3.1CgsEAbf/check-process-amd64.log) |
| `view` + GPU (`-o:none`) | `env MTL_DEBUG_LAYER=1 mise exec -- odin test odin/terminal/view -vet -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$work/view-none"` | 0 | PASS (24/24, Metal validation enabled) | [odin-test-view-none.log](../../../.raven/terminal-review-r3.1CgsEAbf/odin-test-view-none.log) |
| `view` + GPU (`-o:speed`) | `env MTL_DEBUG_LAYER=1 mise exec -- odin test odin/terminal/view -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$work/view-speed"` | 0 | PASS (24/24, Metal validation enabled) | [odin-test-view-speed.log](../../../.raven/terminal-review-r3.1CgsEAbf/odin-test-view-speed.log) |
| `app` (`-o:none`) | `env MTL_DEBUG_LAYER=1 mise exec -- odin test odin/terminal/app -vet -o:none -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$work/app-none"` | 0 | PASS (16/16) | [odin-test-app-none.log](../../../.raven/terminal-review-r3.1CgsEAbf/odin-test-app-none.log) |
| `app` (`-o:speed`) | `env MTL_DEBUG_LAYER=1 mise exec -- odin test odin/terminal/app -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:"$work/app-speed"` | 0 | PASS (16/16) | [odin-test-app-speed.log](../../../.raven/terminal-review-r3.1CgsEAbf/odin-test-app-speed.log) |
| `app` binary (`-o:speed`) | `mise exec -- odin build odin/terminal/app -vet -o:speed -out:"$work/terminal"` | 0 | PASS | [odin-build-app.log](../../../.raven/terminal-review-r3.1CgsEAbf/odin-build-app.log) |
| `app --bogus` CLI check | `"$work/terminal" --bogus` | 2 | PASS (`usage: terminal [--smoke]`, before native init) | [app-bogus.log](../../../.raven/terminal-review-r3.1CgsEAbf/app-bogus.log) |
| Lean proof | `mise exec -- .raven/raven lean prove odin/terminal/native_notes/Lifetime.lean` | 0 | PASS (200 decls, 98 theorems, clean axioms) | [lean-prove.log](../../../.raven/terminal-review-r3.1CgsEAbf/lean-prove.log) |
| Quint check | `mise exec -- .raven/raven quint check odin/terminal/native_notes/native.qnt` | 0 | PASS | [quint-check.log](../../../.raven/terminal-review-r3.1CgsEAbf/quint-check.log) |
| Replay driver build | `mise exec -- odin build odin/terminal/native_notes/replay -vet -vet-packages:main -out:"$work/native-replay"` | 0 | PASS | [odin-build-replay.log](../../../.raven/terminal-review-r3.1CgsEAbf/odin-build-replay.log) |
| Quint named tests | `mise exec -- quint test odin/terminal/native_notes/native.qnt --match 'Test$' --backend rust --seed=12345 --out-itf "$work/{test}.itf.json"` | 0 | PASS (14/14) | [quint-test.log](../../../.raven/terminal-review-r3.1CgsEAbf/quint-test.log) |
| Replay named ITFs | `"$work/native-replay" "$work"/*Test.itf.json` | 0 | PASS (14/14, `leaks=0 bad_frees=0`) | [replay-all.log](../../../.raven/terminal-review-r3.1CgsEAbf/replay-all.log) |
| Replay tamper check | `"$work/native-replay" "$work/bad.json"` (tampered `started`) | 1 | PASS (detects step 5 `field started: expected 2 actual 1`) | [replay-mutated.log](../../../.raven/terminal-review-r3.1CgsEAbf/replay-mutated.log) |
| Quint invariant run | `mise exec -- quint run odin/terminal/native_notes/native.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345 --backend rust --verbosity=1` | 0 | PASS (0 violations) | [quint-run.log](../../../.raven/terminal-review-r3.1CgsEAbf/quint-run.log) |
| Raven Quint test | `env RAVEN_RUNNER=odin/terminal/native_notes/replay mise exec -- .raven/raven quint test odin/terminal/native_notes/native.qnt safe 100 60 12345` | 0 | PASS (100/100 traces, `leaks=0 bad_frees=0`) | [raven-quint-test.log](../../../.raven/terminal-review-r3.1CgsEAbf/raven-quint-test.log) |
| Mise verify task | `mise run verify:terminal-native` | 0 | PASS | [mise-verify-terminal-native.log](../../../.raven/terminal-review-r3.1CgsEAbf/mise-verify-terminal-native.log) |
| Mise test task | `mise run test:terminal-native` | 0 | PASS | [mise-test-terminal-native.log](../../../.raven/terminal-review-r3.1CgsEAbf/mise-test-terminal-native.log) |
| Coordinator `--smoke` | `mise run smoke:terminal-native` (GUI prohibited in review) | N/A | **COORDINATOR ONLY** | — |

Scope verification via read-only `git status --short -- odin/terminal mise.toml`: zero edits to core `odin/terminal/*.odin` files; `review.md` and `review-r2.md` are untouched; `mise.toml` contains only the coordinator-integrated tasks.

---

## Round 2 Finding Disposition (R2-1 – R2-6)

| ID | Round 3 Verdict | Independent Verification Notes |
| --- | --- | --- |
| **R2-1** | **VERIFIED FIXED** | Coordinator fix preserved in [Lifetime.lean](../../../odin/terminal/native_notes/Lifetime.lean#L200-L288) (`Classical.byContradiction`). `.raven/raven lean prove` passes with clean standard axioms only. |
| **R2-2** | **VERIFIED FIXED** | Coordinator fix preserved in [native.qnt](../../../odin/terminal/native_notes/native.qnt#L295-L298), [native.qnt](../../../odin/terminal/native_notes/native.qnt#L447-L452) (`close_cancelling_Test`), and [Lifetime.lean](../../../odin/terminal/native_notes/Lifetime.lean#L140-L142). 14/14 named replays and 100/100 `.raven/raven quint test` traces pass (`leaks=0 bad_frees=0`). |
| **R2-3** | **VERIFIED FIXED** | [host_r2_test.odin](../../../odin/terminal/app/host_r2_test.odin#L75-L108) builds an explicit crossing selection (`session_select(0, len)` with `prompt_start > 0` asserted) and adds `editable_tail_cut_writes_the_clipboard_once` as positive control. Both pass in `-o:none` and `-o:speed`. |
| **R2-4** | **VERIFIED FIXED** | [darwin.odin](../../../odin/terminal/process/darwin.odin#L89-L95), [darwin.odin](../../../odin/terminal/process/darwin.odin#L121-L124), and [darwin.odin](../../../odin/terminal/process/darwin.odin#L618-L639) select `stat$INODE64` on `amd64` and `stat` on `arm64`, matching macOS SDK `<sys/stat.h>` (`__DARWIN_STRUCT_STAT64`: `st_dev` @0, `st_mode` @4) and `<sys/cdefs.h>` (`__DARWIN_INODE64`). Cross-check for `darwin_amd64` exits 0; [adapter_test.odin](../../../odin/terminal/process/adapter_test.odin#L224-L246) `resolve_dir_accepts_execute_only_directories_and_rejects_files` (`0111` dir + `/etc/hosts`) passes on `arm64`. |
| **R2-5** | **VERIFIED FIXED** | `view_proj_cancel` ([ime_view.odin](../../../odin/terminal/view/ime_view.odin#L183-L190)) returns early when `p.in_hook > 0`; `text_done` ([native.odin](../../../odin/terminal/app/native.odin#L139-L147)) skips `view_proj_flush` when `h.closing || h.closed`; `host_detach_text` ([hooks.odin](../../../odin/terminal/app/hooks.odin#L198-L219)) retains `.Proj` and `detach_pending` when `view_proj_destroy` returns `false`. All 3 tests ([host_r2_test.odin](../../../odin/terminal/app/host_r2_test.odin#L161-L212)) pass. Minor hardening noted in **R3-1**. |
| **R2-6a** | **VERIFIED FIXED** | [rowcache.odin](../../../odin/terminal/view/rowcache.odin#L283-L288) clears `l.ok = false` only when `retire_sprite` returns `true` (`view_trim_labels` at L294-L302 also preserves `l.ok` on refused labels via `view_drop_labels`). No dedicated unit test yet. |
| **R2-6b** | **VERIFIED FIXED** | [fake.odin](../../../odin/terminal/process/fake.odin#L210-L222) checks `ledger_release` before calling `envelope_free` or incrementing `f.releases`; tested by `fake_release_ignores_stale_and_duplicate_copies` ([process_test.odin](../../../odin/terminal/process/process_test.odin#L409-L440)). |
| **R2-6c** | **OPEN (Non-Blocking)** | F14 visual parity remainder (italic slant, `"TERM: "` badge, Hop-active hint text, `#ebcb8b` Hop button fill, `ACCENT` prompt ink) and `adapter_stop_worker` join timeout remain unchanged. |

---

## Offscreen Metal GPU Test Audit ([view/gpu_test.odin](../../../odin/terminal/view/gpu_test.odin))

Independently audited lines 1–572 and executed all 13 new tests under `MTL_DEBUG_LAYER=1` in both `-o:none` and `-o:speed`:

- **Genuine end-to-end rendering**: `rig_open` creates a real `gm.Renderer` (fails if Metal device is missing — never skips), drives `term.Session` with a fixed `Completion` (`"\x1b[31mred\x1b[0m 日本語 plain\nsecond\n"` plus 3000 extra lines for scrollback), attaches the real `View` painter, encodes via `view_encode` into a `.Private` BGRA `.RenderTarget` texture, blits to a readback buffer, waits for `.Completed`, settles retirement via `view_collect`, and inspects RGBA pixels.
- **Non-tautological assertions**:
  - `gpu_scene_{1x,2x}`: exact `HEADER_BG`/`BG` samples, header ink count, zero non-BG pixels in left/right/bottom clip sentinel strips (`outside_content == 0`), reddish ink in `"red"`'s `span_box`, bright ink in `"日本語"`'s `span_box`, and non-BG prompt-row right edge.
  - `gpu_selection_and_caret_{1x,2x}`: 0 bluish pixels before selection -> >30 after selection; >3 cyan pixels in caret box when focused -> 0 on blur.
  - `gpu_long_row_stays_inside_the_clip_{1x,2x}`: 60× `"W日"` (`widest > LW`) produces 0 sentinel leaks and leaves `HEADER_BG` intact.
  - `gpu_long_scrollback_shapes_visible_rows_only`: >3000 rows, shapes `<= visible + 2*EVICT_MARGIN + 4`, bottom tail has ink and follows bottom.
  - `gpu_scale_change_rebuilds_ink`: 1× -> 2× -> 1× verifies retirement, rebuild, Japanese ink at each scale, clip sentinels, and `len(v.retired) == 0` once settled.
  - `gpu_zero_size_frame_clears_and_recovers`: 20pt width clears entirely to `BG` (`zero_size_frames == 1`) and full width recovers ink and header.
  - `gpu_hop_badges_{1x,2x}` & `gpu_preedit_underline_{1x,2x}`: 0 yellow -> >20 / >8 yellow with 0 sentinel leaks -> 0 yellow after cancel.

---

## Remaining Non-Blocking Follow-Ups

### Low / Hardening

#### R3-1. Minor Callback Depth & Hook Guard Polish
- **Locations:** [native.odin](../../../odin/terminal/app/native.odin#L139-L147), [ime_view.odin](../../../odin/terminal/view/ime_view.odin#L283-L359)
- **Observation:**
  1. `text_done` decrements `h.in_native`, then runs `tv.view_proj_flush` (when `!h.closing && !h.closed`) and `host_unwind` (when `!h.in_key`) without checking `h.in_native == 0`. `text_gate` currently prevents `h.in_native > 1`, so this is unreachable on normal AppKit paths, and when `h.closing` is true `host_detach_text` already checks `h.in_native > 0`. Gating `if h.in_native == 0` in `text_done` would align the implementation strictly with its contract even under nested invocations.
  2. `proj_changed` tracks `p.in_hook`, while `proj_command`, `proj_caret`, and `proj_hit` do not. `proj_caret`/`proj_hit` call ObjC coordinate converters (`v.to_screen`/`v.from_screen`) during IME queries; low risk because `ime.Session` is not mid-mutation there, but tracking `p.in_hook` uniformly across all four hooks is cleaner.

### Medium / Low (Deferred Polish & Acceptance-Matrix Breadth)

#### R2-6c (Carry-Over). F14 Visual Parity & Worker Join Timeout
- **Locations:** [style.odin](../../../odin/terminal/view/style.odin#L38), [paint.odin](../../../odin/terminal/view/paint.odin#L126-L309), [adapter.odin](../../../odin/terminal/process/adapter.odin#L136)
- **Open items:** Italic slant (currently upright), `"TERM: "` filled mode badge, Hop-active hint replacement (`"HOP ACTIVE (N targets) — type label to jump, Esc to cancel"`), `#ebcb8b` Hop button fill, `ACCENT` prompt-row ink, and bounded join timeout in `adapter_stop_worker`.

#### R3-2. Remaining Acceptance-Matrix Test Breadth & Stale `tests.md`
- **Offscreen Metal (`view/gpu_test.odin`):** Add pixel coverage for ANSI bold/dim/inverse/background fills, block/underline caret shapes, Hop narrowing/jump update, and 4096-image retire-cap backpressure.
- **View / IME / Hop integration:** Add live-session tests for emoji surrogate cuts, combining marks, stale-revision IME rejection, `proj_caret`/`proj_hit` bounds, Hop singleton/narrowing/jump/scroll-invalidation, `view_pointer` drag/Shift/button, `view_sync`/`view_scroll`, and a dedicated R2-6a refused-label-retirement test.
- **App host callback matrix:** Add tests for paste (valid, CR/LF, NUL, invalid UTF-8, reentrant), failed-write & reentrant cut, history recall, Ex non-dispatch, Hop Return, stale K, host-level apply-first/cancel-first, held-envelope OOM retry, and acquisition-failure injection.
- **Process fixtures:** Add an explicit assertion that the parent process cwd is unchanged across child runs.
- **Docs:** [tests.md](../../../odin/terminal/native_notes/tests.md) still reflects the Round 2 `"nothing was run"` status and can be updated once the coordinator records `smoke:terminal-native` and `mise run test`.

---

## Acceptance Matrix Summary (Round 3)

| Acceptance Gate | Status | Independent Assessment |
| --- | --- | --- |
| Imports & CLI boundary | **PASS** | All 4 `deps.py` checks pass; core untouched (53/53); `app` builds in `-o:speed` and `--bogus` exits 2 before native init. |
| Authority (no auto-exec) | **PASS** | Default `/bin/sh -c` reachable only from interactive fresh `host_return`; nonfinite timestamps, Vim prompt, Normal Return, and crossing-selection cut all verified passing. |
| Process adapter & fixtures | **PASS** | 28/28 unit + 11⁵ differential + stale/duplicate release tests pass (`-o:none` & `-o:speed`, 0 leaks); 30/30 fixtures pass on `arm64` (incl. `0111` `resolve_dir`); `darwin_amd64` `stat$INODE64` branch cross-checks cleanly. |
| Lifetime proofs & Quint replay | **PASS** | `Lifetime.lean` proves (98 theorems, clean axioms), `quint check` passes, 14/14 named ITFs replay (`leaks=0`), tamper check fails with exit 1, 1000×60 `quint run` passes, 100/100 `.raven/raven quint test` traces pass, `mise run verify:terminal-native` passes. |
| Offscreen Metal (1× & 2×) | **PASS (core coverage)** | 13 new real Metal BGRA readback tests pass (24/24 `view` tests) under `MTL_DEBUG_LAYER=1` in both `-o:none` and `-o:speed` with 0 leaks. Minor style/Hop-narrowing pixel cases tracked in **R3-2**. |
| View/IME/Hop & App host matrix | **PARTIAL PASS** | All 16/16 `app` tests and 24/24 `view` tests pass in `-o:none` & `-o:speed`, including R2-3 and R2-5 callback-unwind tests. Additional edge-case matrix breadth tracked in **R3-2**. |
| Coordinator `--smoke` & full suite | **PENDING COORDINATOR** | Run `mise run smoke:terminal-native` (GUI window) and `mise run test` in an authorized coordinator session. |
