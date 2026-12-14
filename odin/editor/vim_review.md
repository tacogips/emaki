# Vim Binding Review (`odin/editor`)

Baseline: `6937479572a8e8fa83aecd514469fa73a44d409d`, `.raven/emaki-baseline/crates/emaki-core/src/editor.rs` (lines 174–205, 255–270, 494–539, 579–608).
Reviewed sources: `odin/editor/editor.odin`, `odin/editor/vim_binding_test.odin`, `odin/editor/proofs/VimBinding.lean`, `odin/editor/vim_binding.qnt`, `odin/editor/vim_replay/main.odin`, `odin/editor/vim_replay/replay_test.odin`, `odin/editor/vim_design.md`, `odin/editor/vim_implementation.md`, `odin/editor/vim_tests.md`, `odin/vim/vim.odin`, `odin/vim/design.md`, `odin/document/document.odin`, `odin/mac/sync/sync.odin`, `tests/editor_integration/vim_test.odin`.

## Verdict: APPROVED WITH MINOR FINDINGS

**Approved for host routing in `odin/mac`.** Every independent compile, unit-test, memory-safety, `-o:speed`, differential-parity, macOS-build, Lean-proof, Quint-model, reachability-witness, and 100-trace + witness ITF replay check passed cleanly in the foreground with zero leaks, zero bad frees, and zero custom Lean axioms. No blocking Rust parity, ownership, OOM-atomicity, or formal-contract defects were found.

**Open question from prior phases is already resolved in the working tree:** `odin/editor/editor.odin` does **not** use the `reserve_doc`/`commit_doc` extra-copy workaround described in `vim_implementation.md` and `vim_tests.md`. It already uses `document.document_swap_contents(&e.doc, &staged)` (O(1) swap, no extra copy, capacity shrinks normally, `Engine.doc` never relocated, borrowed text pointers preserved across failed transactions).

---

## Independent Verification Evidence

All commands ran in the foreground from `/Users/taco/gits/tacogips/emaki`. Complete logs are saved under `.raven/vim-review-logs/`.

| Check | Command | Exit | Observed Result | Complete Log |
| --- | --- | --- | --- | --- |
| Package type/vet check | `odin check odin/editor -no-entry-point -vet` | `0` | Clean | `.raven/vim-review-logs/01-odin-check.log` |
| Editor unit/Vim tests (`-o:none`, `-vet`, bad-memory) | `odin test odin/editor -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -vet -out:.raven/vim-review-logs/editor-test` | `0` | 76/76 tests passed (9.42ms), zero leaks/bad frees | `.raven/vim-review-logs/02-odin-test-editor.log` |
| Editor unit/Vim tests (`-o:speed`, `-vet`, bad-memory) | `odin test odin/editor -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -vet -o:speed -out:.raven/vim-review-logs/editor-test-speed` | `0` | 76/76 tests passed (1.6ms), zero leaks/bad frees | `.raven/vim-review-logs/02b-odin-test-editor-speed.log` |
| Replay unit tests (unscoped `-vet`) | `odin test odin/editor/vim_replay -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -vet -out:.raven/vim-review-logs/vim-replay-test` | `1` | Fails solely on 4 preexisting issues in `vendor/raven/quint-odin/` (`os`/`mem` unused, `is_obj` shadow); 0 issues in `vim_replay` | `.raven/vim-review-logs/03-odin-test-vim-replay.log` |
| Replay unit tests (`-vet -vet-packages:main`) | `odin test odin/editor/vim_replay -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -vet -vet-packages:main -out:.raven/vim-review-logs/vim-replay-test-vetmain` | `0` | 2/2 tests passed (387µs), zero leaks/bad frees | `.raven/vim-review-logs/03c-odin-test-vim-replay-vetmain.log` |
| Replay binary build (`-vet -vet-packages:main`) | `odin build odin/editor/vim_replay -vet -vet-packages:main -out:.raven/vim-review-logs/vim-replay-bin` | `0` | Clean build | `.raven/vim-review-logs/13-build-vim-replay.log` |
| Existing editor integration suite | `mise run test:editor-integration` | `0` | 76 editor tests, 5 integration tests (incl. 2 Vim integration tests), 24 `Editor.lean` theorems, 100 `editor.qnt` traces (`leaks=0 bad_frees=0`) | `.raven/vim-review-logs/05-test-editor-integration.log` |
| External Vim controller differential suite | `mise run parity:vim` | `0` | 1,112,064 scalar values (0 diffs); 16,306 Rust responses matched in `-o:none` and `-o:speed` | `.raven/vim-review-logs/06-parity-vim.log` |
| Lean proof & axiom audit | `mise exec -- .raven/raven lean prove odin/editor/proofs/VimBinding.lean` | `0` | `axiom audit ok: odin/editor/proofs/VimBinding.lean (215 declarations, 91 theorems, only propext/Classical.choice/Quot.sound)` | `.raven/vim-review-logs/07-lean-prove.log` |
| Quint syntax/type check | `mise exec -- .raven/raven quint check odin/editor/vim_binding.qnt` | `0` | Clean | `.raven/vim-review-logs/08-quint-check.log` |
| Quint invariant run (1000 samples) | `quint run odin/editor/vim_binding.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345` | `0` | No violation found; min=61, max=61, avg=61.00 (no deadlocks) | `.raven/vim-review-logs/10-quint-safe-1000.log` |
| Quint 100-trace ITF replay on real engine | `RAVEN_RUNNER=odin/editor/vim_replay mise exec -- .raven/raven quint test odin/editor/vim_binding.qnt safe 100 60 12345` | `0` | `Replayed 100 traces (vim_binding) leaks=0 bad_frees=0` (ITF dir `.raven/traces.7951400852`) | `.raven/vim-review-logs/09-quint-replay.log` |
| Quint reachability witnesses (`never_*`, all 10) | `quint run odin/editor/vim_binding.qnt --invariant=<w> --max-samples=2000 --max-steps=60 --seed=12345` | `1` each (expected) | All 10 witnesses violated (reached): `never_ro_denied`, `never_unicode_paste`, `never_insert_escape`, `never_ex`, `never_prompt_blur`, `never_restore_ro`, `never_toggle_keep`, `never_load_boundary`, `never_counted_move`, `never_op_cancel` | `.raven/vim-review-logs/11-quint-witnesses.log` |
| Witness ITF replay (`unicode_paste`, `counted_move`) | `.raven/vim-review-logs/vim-replay-bin .raven/vim-review-logs/witness-unicode-paste.itf.json .raven/vim-review-logs/witness-counted-move.itf.json` | `0` | `Replayed 2 traces (vim_binding) leaks=0 bad_frees=0` | `.raven/vim-review-logs/15-replay-witnesses.log` |
| Negative tampered-trace check | Mutated `st.rev` at step 3 of `.raven/traces.7951400852/0.itf.json`, ran `vim-replay-bin` | `1` (expected) | Failed at exact step: `step 3 action load kind STATE_MISMATCH`, `field st.rev: expected 102 actual 3` | `.raven/vim-review-logs/16-tampered-replay.log` |
| macOS build compatibility | `odin build odin/mac -vet -o:speed -out:.raven/vim-review-logs/emaki` | `0` | Clean build against updated `odin/editor` | `.raven/vim-review-logs/04-odin-build-mac.log` |
| macOS sync tests | `odin test odin/mac/sync -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -vet -out:.raven/vim-review-logs/mac-sync-tests` | `0` | 24/24 tests passed (23.1ms), zero leaks/bad frees | `.raven/vim-review-logs/14-odin-test-mac-sync.log` |

### Actual Replay Case Coverage (separate from sample count)

Inspected all 100 replayed ITF traces in `.raven/traces.7951400852` (6,000 steps; log `.raven/vim-review-logs/12-trace-coverage.log`):
- **Operations:** `init` 100, `insert` 687, `enable` 711, `load` 779, `key` 768, `blur` 772, `set_read_only` 759, `scroll_to` 770, `set_selection` 754.
- **Keys:** `2` (67), `escape` (69), `enter` (74), `z` (62), `i` (44), `x` (54), `u` (68), `ctrl-r` (63), `p` (59), `h` (46), `:` (62), `l` (55), `d` (45).
- **Witness cases hit in the 100-trace run:** `ro_denied` 27, `insert_escape` 1, `ex` 2, `prompt_blur` 21, `restore_ro` 9, `toggle_keep` 9, `load_boundary` 33, `op_cancel` 1, `disabled_key` 277, `passthrough` 7.
- **Witness cases at 0 in the 100-trace run:** `unicode_paste` (0) and `counted_move` (0). Both were separately verified reachable via `never_unicode_paste` (seed `0x7d37c`) and `never_counted_move` (seed `0x22c7a`) and replayed cleanly against the real engine (`leaks=0 bad_frees=0`).
- **Out of model scope (covered by Odin tests and `parity:vim`):** visual modes, search (`/`, `?`, `n`, `N`, `:noh`), yank, linewise paste, `j`/`k`/`w`/`b`/`e`/`$`/`G`/`gg`, numeric Ex, allocation failures.

---

## Independent Audit Against Sources

### 1. Functional Parity (`editor.odin` vs Rust `editor.rs` and `odin/vim/vim.odin`)
- **Public API & defaults:** `Config.vim_enabled` is appended and defaults to `false`; all existing signatures and disabled behavior are preserved. `engine_vim_enabled`, `engine_set_vim_enabled`, `engine_vim_snapshot`, `engine_cursor_shape`, `engine_allows_text_input`, `engine_on_blur`, and `engine_handle_vim_key` match Rust `editor.rs:174–205, 494–538` and `vim_design.md`.
- **Revision & transition laws:** `engine_set_vim_enabled` checks `e.revision == max(u64)` first, keeps the session on `true -> true`, starts fresh Normal on `false -> true`, drops on `-> false`, bumps `e.revision` by 1 on every success (including `false -> false`), and leaves `e.transition` intact by value so subsequent document commits use the then-current revision as `old_revision`.
- **Key dispatch & effects:** Disabled returns `(false, {}, false, .None)` without validating UTF-8. Enabled validates key UTF-8 (`.Invalid_Utf8`), independently asserts that `e.selection` lies on scalar boundaries, reduces once via `vim.handle_key`, and applies: `None` -> no host mutation; `Move` -> `engine_set_selection` + `engine_scroll_to_caret`; `Replace` -> `engine_apply_edit(..., .Input_Type, record_history = true)` followed by `engine_scroll_to_caret` after any non-error result (applied or read-only denied); `Undo`/`Redo` -> `engine_undo`/`engine_redo` (revealing only when a restore happens); `Ex_Command` -> returned verbatim borrowing controller storage.
- **Document boundary vs history restore:** `engine_set_doc` invokes `vim.on_document_boundary` on a present controller after commit (preserving register, search, and both stacks; resetting mode/pending/prompt/anchor/message). `restore` (`engine_undo`/`engine_redo`) never invokes it.
- **Direct vs candidate storage classifier (`vim_needs_host_txn`, `editor.odin:989–1025`):** Independently audited branch-by-branch against `vim.odin`'s `handle_key`, `handle_prompt_key`, `dispatch_command`, `dispatch_ordinary`, `apply_line_operator`, and `range_commit`. Every path that can emit `Replace`, `Undo`, or `Redo` — including Normal `Ctrl-r`, `u`/`x`/`p`/`o`/`O` (in Normal and Visual fallthrough), Visual `d`/`x`/`c`, and Operator-Pending doubled-op/`$`/`w` (including unusual trailing digits like `d3w`/`y3w`, while excluding pure `y` yanks) — routes through the candidate controller. Direct dispatch asserts via `panic` that no text/history effect escapes, and `vim_classifier_covers_every_host_effect` checks 19 modal setups × 41 keys against the real reducer. Motion paths allocate zero bytes (`vim_motions_never_allocate`: `fa.count == 0`).

### 2. Ownership, Non-Relocation, and OOM Atomicity
- **Document commit (`document.document_swap_contents`):** `engine_set_doc`, `engine_apply_edit`, and `restore` stage into a local `staged: document.Document` with `defer document.document_destroy(&staged)`, perform all fallible steps (including `history_push` / `history_undo` / `history_redo`) first, and swap `text`/`line_starts` dynamic arrays in O(1) via `document.document_swap_contents(&e.doc, &staged)`. On failure, `e.doc` and its existing backing pointer are untouched (verified by `editor_test.odin:833`); on success, `defer` frees the retired buffers. No extra copy, no sticky high-water-mark capacity, no relocation of `Engine.doc`.
- **Two-slot controller staging:** `Engine.vims: [2]vim.Controller` + `vim_idx: u8`. When `vim_needs_host_txn` is true, `vim.controller_clone` copies into `e.vims[1 - e.vim_idx]`. Any reducer or host error destroys only `cand` and leaves `live` (including hidden register/search/count/anchor/message) untouched. On commit (including read-only denial and empty history), `vim.controller_destroy(live)` + `e.vim_idx = other` publishes without allocating. `engine_clone` copies `cur_vim(src)` into `dst.vims[0]` (`dst.vim_idx == 0`) and unwinds all acquired owners on failure; `engine_destroy` destroys any ready slot once.

### 3. Proof, Model, and Replay Correspondence
- **`proofs/VimBinding.lean`:** Cleanly proves disabled identity, Ex/consumption forwarding, `None`/`Move`/`Replace`/`Undo`/`Redo` transitions, read-only replacement protection with reveal allowed, history authority independent of writability, revision deltas (`≤ 1`, text-authority gating), toggle/setDoc/blur laws, `allowsText` equivalences, and scalar-snapping endpoint safety (`endpoints_safe`, `stored_pair_survives_clamp`, `snap_greatest`, `snap_fixed_on_boundaries`). No `sorry`, no `admit`, no custom axioms.
- **`vim_binding.qnt` & `vim_replay/main.odin`:** Independent bounded model over scalar IDs (`a`, `LF`, `é`), 8 interleaved actions, 13 real keys, and 21 sub-invariants under `safe`. The driver constructs a fresh `Engine` from constants, decodes only action inputs via `require_exact_fields`, captures real pre-state witnesses before dispatch, copies borrowed `Ex_Command` bytes immediately, compares all 26 modeled fields for both `st` and `pre` plus `msg == false` and return flags, rejects malformed/unknown inputs, and catches tampered expectations at the exact step.

---

## Actionable Findings

### Medium

1. **Stale implementation/test reports and inaccurate `sync.odin` rationale** (`odin/editor/vim_implementation.md`, `odin/editor/vim_tests.md`, `odin/editor/vim_replay/replay_test.odin:5`)
   - **Issue:**
     - `vim_implementation.md` (lines 6–10, 16, 60–77) and `vim_tests.md` (lines 5–23) still report that nothing has been compiled or run and describe `reserve_doc`/`commit_doc` (extra memcpy and non-shrinking capacity), whereas `editor.odin` already uses `document.document_swap_contents(&e.doc, &staged)`.
     - `vim_implementation.md:63` incorrectly states `odin/mac/sync/sync.odin:138-139` reads `&eng.doc` directly; `sync.odin:138-139` actually calls `editor.engine_doc(eng)`.
     - `vim_tests.md:29` and `vim_replay/replay_test.odin:5` list `odin test odin/editor/vim_replay ... -vet`, which fails on preexisting warnings in `vendor/raven/quint-odin/`.
   - **Action:** Update `vim_implementation.md` and `vim_tests.md` to document `document_swap_contents`, record verified execution evidence, and change the `vim_replay` test command (and `replay_test.odin:5` comment) to `-vet -vet-packages:main` (matching `mise.toml:345`).

2. **Acceptance-matrix test gaps and loose `G`-row assertions in `vim_binding_test.odin`** (`odin/editor/vim_binding_test.odin:435, 442–462, 467–540, 619–648`)
   - **Issue:**
     - `vim_linewise_yank_paste_and_trailing_lf:435` asserts `>= 2` and `vim_reveal_with_one_row_viewport:453` asserts `>= 4` rather than the exact trailing-LF last row (`3` and `5`, i.e., `document_line_count - 1`).
     - Four items from `vim_design.md`'s acceptance matrix (lines 65–67) are not directly asserted in `vim_binding_test.odin`: (a) combining marks (e.g., `e\u0301`) under Vim motion/cut/paste, (b) caret reveal over sparse custom heights/blocks via `engine_heightmap_mut` with a one-row viewport, (c) multibyte Insert `escape` (stepping one scalar left on the same row and col-0 floor), and (d) Vim `u` restoring across `engine_set_doc`, branching history after Vim `u`, `preferred_col` clearing on read-only empty `cc`, and denied direct `engine_insert_text` after denied `o`.
   - **Action:** Tighten lines 435 and 453 to exact row expectations (`3` and `5`) and add focused assertions/tests for those four acceptance-matrix scenarios.

### Low

3. **Coordinator `mise.toml` task registration** (`mise.toml:139–147`, outside `odin/editor`)
   - **Issue:** `mise run test:editor-integration` does not yet run the new Vim binding verification gates.
   - **Action:** Register in `mise.toml` (coordinator step):
     ```sh
     odin test odin/editor/vim_replay -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -vet -vet-packages:main -out:.raven/vim-replay-test
     .raven/raven lean prove odin/editor/proofs/VimBinding.lean
     .raven/raven quint check odin/editor/vim_binding.qnt
     RAVEN_RUNNER=odin/editor/vim_replay .raven/raven quint test odin/editor/vim_binding.qnt safe 100 60 12345
     ```

4. **Quint invariant strengthening and 100-trace witness frequency** (`odin/editor/vim_binding.qnt:513–522, 589–608`)
   - **Issue:**
     - Uniform 1-of-8 action selection in `step` produced 0 occurrences of `unicode_paste` and `counted_move` within 100 random traces at seed 12345 (though both are reachable via `never_*` and replay cleanly).
     - `inv_reveal` (`vim_binding.qnt:608`) checks `head_visible(st)` only for `moved_key`, not for `x`/`p` (including read-only denied reveal) or performed `u`/`ctrl-r`.
     - `inv_restore_keys` (`vim_binding.qnt:590`) guards on `st.text != pre.text` rather than `st.rev == pre.rev + 1`, skipping restores of equal-text recorded edits.
   - **Action:** Strengthen `inv_reveal` to cover `x`/`p` (enabled, Normal, not prompt) and performed `u`/`ctrl-r`, and change `inv_restore_keys` to guard on `st.rev == pre.rev + 1`. Optionally check in minimized traces for `unicode_paste` and `counted_move` or weight `act_key` higher if broader 100-trace hit rates are desired.

5. **Minor doc-comment clarifications** (`odin/editor/proofs/VimBinding.lean:232–236`, `odin/editor/editor.odin:42–43`)
   - **Issue:**
     - `VimBinding.lean:232` (`denied_edit_is_not_an_error`) states "a denied changing edit never reports an error"; in Odin, that holds for host-primitive (`engine_apply_edit`) failures after reduction succeeds, whereas pre-reduction controller staging/register OOM (`controller_clone` / `vim.handle_key`) still returns `.Out_Of_Memory` with rollback even when read-only. Also `setDoc` in `VimBinding.lean:366` does not model revision-cap overflow (unlike `toggle`).
     - `editor.odin:42` comment still says `Config mirrors Rust EditorConfig without the language, Vim and palette fields` even though `vim_enabled` is now present.
   - **Action:** Clarify the theorem scope comment in `VimBinding.lean:232` and remove "Vim" from the `Config` comment in `editor.odin:42`.
