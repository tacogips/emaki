# Opt-in Vim for the macOS Metal Editor: Independent Review (Round 2)

> Historical migration record. Test results and paths describe the checkout used for this review cycle.

Reviewed against:
- `odin/mac/vim_docs/design.md`, `implementation.md`, `tests.md`
- Round-2 target sources: `odin/mac/{vim_native.odin,vim_native_test.odin,native.odin,host.odin,commands.odin}`, `odin/mac/vim_route/{route.odin,route_test.odin,route_extra_test.odin}`, `odin/mac/proofs/VimRoute.lean`, `odin/mac/vim_route.qnt`, `odin/mac/vim_replay/main.odin`, `odin/mac/vim_smoke.odin`, `odin/metalview/{caret_shape.odin,viewport_caret_test.odin}`
- Concurrent & upstream contracts verified (untouched by this workflow): `odin/metalview/{frame.odin,view.odin}`, `odin/editor/{editor.odin,scene.odin}`, `odin/vim/vim.odin`, `odin/heightmap/heightmap.odin`, `vendor/gekko/ime/appkit.odin`, `odin/mac/sync/sync.odin`

## Verdict: APPROVED WITH MINOR FINDINGS

All **High and Medium defects from Round 1 (Findings 1–6)** and **Finding 8** have been resolved cleanly with regression tests, and every headless check — compilation (`-vet`), strict memory-tracked Odin tests (`-o:none` and `-o:speed`, single- and multi-threaded), native app build, Lean 4 proof & axiom audit (`78` theorems), Quint model check & test, and 102 real-engine ITF replays — now compiles and passes independently with **0 leaks and 0 bad frees** (the Round-2 test worker was blocked by shell approval, so this review executed and logged the full headless suite directly).

Scope and ownership were strictly respected: only `odin/mac`, `odin/metalview/{caret_shape.odin,viewport_caret_test.odin}`, and `odin/mac/vim_docs` were touched for Round 2; concurrent viewport-styles files in `odin/metalview`, `odin/editor`, `odin/vim`, `vendor/gekko`, `mise.toml`, and `vim_smoke.odin` were preserved intact.

No blocking (High or Medium) issues remain. Two non-blocking **Low** items remain for follow-up (residual headless acceptance-matrix rows from Finding 7, plus minor defensive edge cases in the Round-2 fixes), alongside the coordinator-only window smoke and aggregate suite gates.

---

## Round 1 Finding Disposition

| R1 # | Severity | Status | Independent Verification |
| --- | --- | --- | --- |
| 1 | High | **Resolved** | `odin/metalview/caret_shape.odin:24, 85-87` caps `.Block` alpha at `VIM_BLOCK_ALPHA` (`0.35`) while keeping `.Bar` and `.Underline` opaque; glyphs painted in `v.draws` over `v.quads` remain legible. Covered by `block_caret_stays_translucent` (`viewport_caret_test.odin:38-53`). |
| 2 | Medium | **Resolved** | `odin/mac/vim_native.odin:108-124` adds `vim_end_mark`, finishing a live mark once and invoking `discardMarkedText` for non-smoke Vim hosts under `h.sync.in_native = true` (which causes `msync.begin_native` to return `.Busy` cleanly on any synchronous callback). Used by `focus_lost` (`host.odin:458-467`), `host_pointer(.Down)` (`host.odin:512`), and `vim_blur` (`vim_native.odin:228`). `host_focus(false)` defers deactivation via `focus_deferred`/`blur_deferred` while `h.in_key` is active (`host.odin:444-450`) and unwinds in `vim_key_down` (`vim_native.odin:94-102`). Covered in `vim_native_test.odin:244-252`. |
| 3 | Medium | **Resolved** | `odin/mac/vim_native.odin:140-146` includes `f.has_event` in `live` (so nil `NSEvent` mutates nothing) and clears non-empty `h.status_len` via `set_status(h, "")`, forcing `update_title(h)` even when `h.vim_seg` is unchanged. Covered in `vim_native_test.odin:220-228`. |
| 4 | Medium | **Resolved** | `odin/mac/vim_native.odin:37-58, 127-128` decodes `charactersIgnoringModifiers` via explicit-length strict `ime.ns_to_utf8` with `defer delete(owned)` (0 leaks/bad frees; fails closed to empty/unmapped on conversion error). `odin/mac/vim_route/route.odin:108-125` requires `!ev.option && !ev.command && !ev.control` on `KEY_RETURN`, `KEY_KEYPAD_ENTER`, and `KEY_BACKSPACE`, and `!ev.command` on `KEY_ESCAPE`. Covered by `test_decode_modal_modified_keycodes` and `test_decode_modal_boundaries` (`route_extra_test.odin:59-75`). |
| 5 | Medium | **Resolved** | `odin/mac/native.odin:221-242` adds `key_equivalent_allowed` guarding on `!h.failed && !s.dead && !h.in_key && !h.in_command && !s.in_native && !s.in_hook` (and `h.active && h.view.adapter.focused` when Vim is enabled), falling through to `super` otherwise. Covered in `vim_native_test.odin:229-243`. |
| 6 | Medium | **Resolved** | `odin/metalview/caret_shape.odin:1, 29, 38-55, 83` adds `#+build darwin`, matches `0 < q.bounds.width <= f64(v.style.editor.caret_width)`, and detects bottom-clipped rows in `shaped_caret` so `.Underline` clips away below the viewport instead of shifting upward. Covered by `caret_found_when_clipped_at_right_edge` and `underline_is_clipped_on_bottom_cut_row` (`viewport_caret_test.odin:20-34, 57-64`). Minor residual edge cases noted in Low Finding 2. |
| 7 | Low | **Partially resolved** | Both `odin check` flags in `odin/mac/vim_docs/tests.md:8, 11` (`-no-entry-point` and `-vet-packages:main`) are fixed, and targeted regressions for Findings 1–6 were added. Remaining headless acceptance-matrix rows are tracked in Low Finding 1 below. |
| 8 | Low | **Resolved** | `odin/mac/commands.odin:399` calls `vim_refresh_status(h)` in `do_paste`; `odin/mac/proofs/VimRoute.lean:171-173` adds and proves `read_only_replace_closed`; `VimRoute.lean:200-202` documents `needsDamage` as an under-approximation of `vim_key_down`'s unconditional damage; `vim_smoke.odin` preserved intact per Round-2 constraints. |

---

## Independent Verification Evidence (Round 2)

All headless checks ran in the foreground from `.` (offline, no git writes, no GUI launches, no code or `mise.toml` edits), after all Round-2 source edits (latest source mtime `01:54:19`; verification completed `01:56:28–01:57:55`). Complete stdout/stderr logs are preserved under `./.raven/mac-vim-review-r2/`.

| Check | Command | Exit | Observed Result | Complete Log |
| --- | --- | --- | --- | --- |
| `odin/metalview` check | `mise exec -- odin check odin/metalview -vet -no-entry-point` | `0` | Clean | `./.raven/mac-vim-review-r2/check-metalview.log` |
| `odin/mac/vim_route` check | `mise exec -- odin check odin/mac/vim_route -vet -no-entry-point` | `0` | Clean | `./.raven/mac-vim-review-r2/check-vim-route.log` |
| `odin/mac` check | `mise exec -- odin check odin/mac -vet` | `0` | Clean | `./.raven/mac-vim-review-r2/check-mac.log` |
| `odin/mac/vim_replay` check | `mise exec -- odin check odin/mac/vim_replay -vet -vet-packages:main` | `0` | Clean | `./.raven/mac-vim-review-r2/check-vim-replay.log` |
| `odin/metalview` tests (`-o:none`) | `mise exec -- odin test odin/metalview -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -vet -out:.raven/mac-vim-review-r2/metalview-tests` | `0` | 84/84 passed (1.395s), 0 leaks/bad frees | `./.raven/mac-vim-review-r2/test-metalview.log` |
| `odin/metalview` tests (`-o:speed`) | `mise exec -- odin test odin/metalview -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -vet -o:speed -out:.raven/mac-vim-review-r2/metalview-tests-speed` | `0` | 84/84 passed (566.4ms), 0 leaks/bad frees | `./.raven/mac-vim-review-r2/test-metalview-speed.log` |
| `odin/mac/vim_route` tests (`-o:none`) | `mise exec -- odin test odin/mac/vim_route -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -vet -out:.raven/mac-vim-review-r2/mac-vim-route-tests` | `0` | 19/19 passed (27.3ms), 0 leaks/bad frees | `./.raven/mac-vim-review-r2/test-vim-route.log` |
| `odin/mac/vim_route` tests (`-o:speed`) | `mise exec -- odin test odin/mac/vim_route -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -vet -o:speed -out:.raven/mac-vim-review-r2/mac-vim-route-tests-speed` | `0` | 19/19 passed (4.7ms), 0 leaks/bad frees | `./.raven/mac-vim-review-r2/test-vim-route-speed.log` |
| `odin/mac/sync` tests | `mise exec -- odin test odin/mac/sync -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -vet -out:.raven/mac-vim-review-r2/mac-sync-tests` | `0` | 24/24 passed (35.3ms), 0 leaks/bad frees | `./.raven/mac-vim-review-r2/test-mac-sync.log` |
| `odin/mac` tests (1 thread, `-o:none`) | `mise exec -- odin test odin/mac -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -define:ODIN_TEST_THREADS=1 -vet -out:.raven/mac-vim-review-r2/mac-tests-1t` | `0` | 31/31 passed (182.5ms), 0 leaks/bad frees | `./.raven/mac-vim-review-r2/test-mac-1t.log` |
| `odin/mac` tests (10 threads, `-o:none`) | `mise exec -- odin test odin/mac -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -vet -out:.raven/mac-vim-review-r2/mac-tests-mt` | `0` | 31/31 passed (124.8ms), 0 leaks/bad frees | `./.raven/mac-vim-review-r2/test-mac-mt.log` |
| `odin/mac` tests (1 thread, `-o:speed`) | `mise exec -- odin test odin/mac -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -define:ODIN_TEST_THREADS=1 -vet -o:speed -out:.raven/mac-vim-review-r2/mac-tests-speed` | `0` | 31/31 passed (176.0ms), 0 leaks/bad frees | `./.raven/mac-vim-review-r2/test-mac-speed.log` |
| Native app build (`-o:speed`) | `mise exec -- odin build odin/mac -vet -o:speed -out:.raven/mac-vim-review-r2/emaki` | `0` | Clean build (only duplicate `-lobjc` linker warning) | `./.raven/mac-vim-review-r2/build-mac.log` |
| Lean proof & axiom audit | `mise exec -- .raven/raven lean prove odin/mac/proofs/VimRoute.lean` | `0` | `axiom audit ok` (229 declarations, 78 theorems, only `propext`/`Classical.choice`/`Quot.sound`) | `./.raven/mac-vim-review-r2/lean-prove.log` |
| Quint check | `mise exec -- .raven/raven quint check odin/mac/vim_route.qnt` | `0` | Clean | `./.raven/mac-vim-review-r2/quint-check.log` |
| Quint deterministic `run` test | `mise exec -- quint test odin/mac/vim_route.qnt --backend typescript --seed=12345 --out-itf '.raven/mac-vim-review-r2/vim-route-{test}.itf.json'` | `0` | `finishMarkOnceTest` passed (1 passing) | `./.raven/mac-vim-review-r2/quint-run-tests.log` |
| Replay binary build | `mise exec -- odin build odin/mac/vim_replay -vet -vet-packages:main -out:.raven/mac-vim-review-r2/vim-route-replay` | `0` | Clean build | `./.raven/mac-vim-review-r2/build-vim-replay.log` |
| Regression & deterministic ITF replay | `.raven/mac-vim-review-r2/vim-route-replay tests/regression/mac-vim-mark-blur.itf.json .raven/mac-vim-review-r2/vim-route-finishMarkOnceTest.itf.json` | `0` | `Replayed 2 traces (vim_route) leaks=0 bad_frees=0` | `./.raven/mac-vim-review-r2/replay-regression.log` |
| 100-trace random ITF replay on real engine | `RAVEN_RUNNER=odin/mac/vim_replay mise exec -- .raven/raven quint test odin/mac/vim_route.qnt safe 100 60 12345` | `0` | `Replayed 100 traces (vim_route) leaks=0 bad_frees=0` (ITF dir `.raven/traces.8987555445`) | `./.raven/mac-vim-review-r2/quint-replay-100.log` |

**Not executed here (coordinator-only / GUI policy):**
- `mise run smoke:mac`, `mise run smoke:mac-vim` (GUI window runs), and aggregate `mise run test`.

---

## Remaining Actionable Findings (Non-Blocking)

### Low

1. **Remaining headless acceptance-matrix test gaps (residual from R1 Finding 7)** (`odin/mac/vim_native_test.odin`, `odin/metalview/viewport_caret_test.odin`, `odin/mac/vim_docs/tests.md`)
   - **Issue:** While the Round-2 regression tests cover Findings 1–6 and `--smoke-vim` covers real window IME/shape/scroll paths, several acceptance-matrix rows in `design.md:68-78` still lack headless unit coverage:
     - `vim_native_test.odin`: IME mark/commit/cancel/unmark on `a😀b`, marked Escape vs idle Escape, `setMarkedText:` refusal and direct text selectors (`insertNewline:`, `insertTab:`, `deleteBackward:`) refused while text is forbidden, read-only responder actions (`cut:`, `paste:`, `undo:`, `redo:`, `save:`), end-to-end ObjC `performKeyEquivalent:` delivery, gutter-click blur, isolated filesystem `:w`/`:write` under `.raven`, OOM/sync-failure recovery, and two-host isolation.
     - `viewport_caret_test.odin`: `Frame_Stamp` shape staleness (`needs_redraw` at equal revision), full `prepare`+`encode` single-caret output, unfocused/nonempty-selection suppression, 2x scale, `G`/`gg` over a one-row viewport, and delayed `frame_complete` preserving newer shape damage.
     - `tests.md:3, 45` still notes "Nothing below has been executed" from the approval-blocked test worker; the executed Round-2 verification results are recorded in this review.
   - **Action:** Add headless tests for the remaining acceptance-matrix rows in a follow-up test pass if desired before release hardening.

2. **Minor defensive edge cases in Round-2 fixes** (`odin/metalview/caret_shape.odin:47, 83`, `odin/mac/host.odin:438-442`, `odin/mac/vim_native.odin:81-84`, `odin/mac/vim_route/route.odin:144, 147`)
   - **Issue:**
     - `caret_shape.odin:83` queries `heightmap.line_height(&v.eng.hm)` rather than `heightmap.text_height(&v.eng.hm, head_row)` (matching today's uniform line heights in `odin/mac`, but diverging if per-row custom text heights are introduced), and line 47's `b.y > clip.y + 1e-6` heuristic misses a bottom-clipped row starting exactly at `clip.y` when the viewport height is smaller than one row height.
     - `host.odin:438-442`: if `host_focus(false)` and `host_focus(true)` both fire synchronously while `h.in_key` is true, `h.focus_deferred` and `h.blur_deferred` are not cleared on `active == true`.
     - `vim_native.odin:81-84`: `vim_finish_mark` (called on the permission-lost `.Engine` path in `deliver`) calls `finish_mark` instead of `vim_end_mark` (skipping `discardMarkedText`).
     - `route.odin:144, 147`: for synthetic events with `key_code == 0`, `r == '\r'` and `r == 0x7f` match without checking `!ev.control` (real macOS `NSEvent`s use `KEY_RETURN`/`KEY_BACKSPACE` and are gated by `!plain` at lines 115–124).
   - **Action:** Optional cleanup: compute the unclipped row bottom from `heightmap.line_top`/`text_height` (or clear `focus_deferred`/`blur_deferred` on `host_focus(true)`, route `vim_finish_mark` through `vim_end_mark`, and gate `\r`/`0x7f` on `!ev.control`).

---

## Coordinator Gates

Before final integration, the coordinator should run:
1. `mise run smoke:mac-vim` (re-verifies real Metal window rendering with translucent `.Block` caret, IME, and modal status)
2. `mise run smoke:mac`
3. `mise run test`
4. Optional: add `-define:ODIN_TEST_THREADS=1` to `mise.toml:185` (`odin test odin/mac`) if additional native ObjC tests are added later while `saved` remains process-global.
