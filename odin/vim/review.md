# odin/vim Independent Review (Round 2)

## Verdict: PASS

All Round 1 Medium and Low findings are resolved, and every Round 2 verification gate passes on independent foreground execution. Functional parity against baseline `6937479`, Lean proof & axiom audit, Quint safety/witness/replay checks (including real external `host_edit` and stale visual anchors), Odin unit tests under `-vet` and strict memory tracking (`45/45`, 0 leaks, 0 bad frees), and the pinned Rust Unicode and differential controller oracles (`1,112,064` scalars, `16,306` responses) all pass with zero regressions and zero open findings.

> Note on prior stage status: `implementation.md` and `tests.md` record Round 2 checks as unverified because command execution was blocked by approval gates in the implement and test stages. All Round 2 checks were executed directly in the foreground during this review stage with complete logs and exit statuses captured under `.raven/`. Aggregate `mise run test` remains for the coordinator.

---

## Round 2 Verification Evidence

All commands were executed in the foreground from the repository root with complete stdout/stderr logs saved under `.raven/`.

| # | Check | Command | Exit | Log Path | Result |
|---|-------|---------|------|----------|--------|
| 1 | Odin unit tests (`-vet` + strict memory) | `odin test odin/vim -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/vim-tests-r2` | `0` | `.raven/vim-test-r2.log` | 45/45 tests passed in 15.071ms, 0 leaks, 0 bad frees |
| 2 | Replay build (scoped `-vet`) | `odin build odin/vim/replay -vet -vet-packages:main,vim -out:.raven/vim-replay-r2` | `0` | `.raven/vim-replay-build-r2.log` | Clean build (0 diagnostics) |
| 3 | Lean proof & axiom audit | `.raven/raven lean prove odin/vim/proofs/Vim.lean` | `0` | `.raven/vim-lean-r2.log` | `axiom audit ok` (254 declarations, 123 theorems, only `propext`/`Classical.choice`/`Quot.sound`) |
| 4 | Quint typecheck | `quint typecheck odin/vim/vim.qnt` | `0` | `.raven/vim-quint-tc-r2.log` | Clean |
| 5 | Raven Quint check | `.raven/raven quint check odin/vim/vim.qnt` | `0` | `.raven/vim-quint-check-r2.log` | Clean |
| 6 | Quint simulation (1,000 traces) | `quint run odin/vim/vim.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345` | `0` | `.raven/vim-quint-run-r2.log` | `[ok] No violation found` (1,000 traces, avg length 61.00) |
| 7 | Quint random ITF replay (100 traces) | `RAVEN_RUNNER=odin/vim/replay .raven/raven quint test odin/vim/vim.qnt safe 100 60 12345` | `0` | `.raven/vim-replay-r2.log` | `Replayed 100 traces (vim) leaks=0 bad_frees=0` (traces in `.raven/traces.9614378572`) |
| 8 | Deterministic Quint witnesses (`quint test`) | `quint test odin/vim/vim.qnt --backend typescript --out-itf '.raven/vim-{test}.itf.json'` | `0` | `.raven/vim-runs-r2.log` | `12 passing (91ms)`, 12 ITF files written under `.raven/vim-*Test.itf.json` |
| 9 | Deterministic witnesses real replay | `.raven/vim-replay-r2 .raven/vim-yankMessageTest.itf.json ... .raven/vim-insertEscapeTest.itf.json` (all 12 files) | `0` | `.raven/vim-runs-replay-r2.log` | `Replayed 12 traces (vim) leaks=0 bad_frees=0` |
| 10 | Random reachability (`never_stale_anchor`) | `quint run odin/vim/vim.qnt --invariant=never_stale_anchor --max-samples=2000 --max-steps=60 --seed=12345` | `1` | `.raven/vim-witness-never_stale_anchor-r2.log` | Violated as expected (reachable via `host_edit` under live visual anchor) |
| 11 | Random reachability (`never_host_edit`) | `quint run odin/vim/vim.qnt --invariant=never_host_edit --max-samples=2000 --max-steps=60 --seed=12345` | `1` | `.raven/vim-witness-never_host_edit-r2.log` | Violated as expected |
| 12 | Pinned Rust Unicode parity (all scalars) | `python -B tests/vim_oracle/unicode/check.py` | `0` | `.raven/vim-parity-unicode-r2.log` | `1112064 scalar values, 0 classification differences` |
| 13 | Pinned Rust controller differential oracle | `python -B tests/vim_oracle/check.py` | `0` | `.raven/vim-parity-r2.log` | `Matched 16306 Rust controller responses` from `6937479572a8e8fa83aecd514469fa73a44d409d` (`-o:none` and `-o:speed`) |
| 14 | Negative replay: corrupted `st.vanc` | `.raven/vim-replay-r2 .raven/vim-staleAnchor-corrupt-vanc.itf.json` | `1` | `.raven/vim-corrupt-vanc-r2.log` | Rejected (`step 5 action host_edit kind STATE_MISMATCH`, `field st.vanc: expected 99 actual 3`) |
| 15 | Negative replay: unknown op | `.raven/vim-replay-r2 .raven/vim-staleAnchor-corrupt-op.itf.json` | `1` | `.raven/vim-corrupt-op-r2.log` | Rejected (`step 5 action bogus_op kind ACTION_REJECTED`) |
| 16 | Negative replay: malformed `host_edit` | `.raven/vim-replay-r2 .raven/vim-staleAnchor-bad-host-edit.itf.json` | `1` | `.raven/vim-bad-host-edit-r2.log` | Rejected (`step 5 action host_edit kind ACTION_REJECTED` when `key = "a"`) |

---

## Round 1 Findings Follow-Up

| # | Round 1 Finding | Verification Status | Independent Evidence |
|---|-----------------|---------------------|----------------------|
| 1 (Medium) | Unreachable `never_stale_anchor` witness and sparse multi-step coverage in `vim.qnt` | **Resolved** | `vim.qnt` adds `host_edit` (`host_edited`, `host_edit_do`, `host_edit_a`, `inv_host_edit` in `safe`, `inv_text_stable` exclusion, `never_stale_anchor` & `never_host_edit`) and 12 deterministic `run` witnesses covering all 13 `never_*` predicates (`yankMessageTest`, `exLineTest`, `searchHitAndNohTest`, `searchMissTest`, `exCommandTest`, `countCapTest`, `staleAnchorTest`, `hostEditFloorTest`, `lineDeleteTest`, `visualDeleteTest`, `pasteMidScalarTest`, `insertEscapeTest`). `replay/main.odin` executes real `document.document_apply_edit` for `host_edit` without notifying the controller. All 12 deterministic ITF traces replay cleanly (`Replayed 12 traces (vim) leaks=0 bad_frees=0`); random `quint run` also violates both `never_stale_anchor` and `never_host_edit` (`EXIT=1`), and the 100 random replayed traces include 606 `host_edit` steps (503 text-modifying), 3 stale-anchor states, and 1 `yy` yank message. |
| 2 (Low) | `replay/main.odin` retained per-step arena slice in `State.op` and skipped `snapshot()` cross-checks | **Resolved** | `apply_step` (`odin/vim/replay/main.odin:491-570`) clears `s.op = ""` before dispatch and assigns static string literals (`"key"`, `"escape_state"`, `"boundary"`, `"blur"`, `"tap"`, `"select"`, `"host_edit"`) in each accepted branch. `observe()` computes `api_ok = api_consistent(c)` cross-checking `vim.mode`, `vim.snapshot`, `vim.cursor_shape`, and `vim.allows_text_input` against raw fields and independent tables; `compare()` enforces `st.api_ok == true` and `pre.api_ok == true` on every step. |
| 3 (Low) | Targeted acceptance-matrix unit test gaps in `ops_test.odin` | **Resolved** | Added 5 tests in `odin/vim/ops_test.odin:1122-1383`: `test_stale_visual_anchor_after_external_edit` (full and partial external shrinks via `document_apply_edit`), `test_transient_key_buffers_are_copied` (poisoned + freed heap key buffers), `test_register_survives_document_replacement` (`dw`/`yy`/`x` pasted after source `Document` destruction), `test_embedded_nul_in_search_register_and_ex`, and `test_allocation_failure_is_atomic_for_operators_paste_and_search_miss` (`oom_probe` over `yy`, `dd`, `cc`, `dw`, `yw`, `cw`, visual `d`, `V y`, linewise `p`, `n`/`N` miss). All pass under `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` (45/45, 0 leaks, 0 bad frees). |
| 4a (Low) | Stale comment at `vim_test.odin:529` | **Resolved** | Reworded to `// A fresh gg after the escape goes to the first row.` (`odin/vim/vim_test.odin:529`). |
| 4b (Low) | Missing `tapMode_inv` theorem in `proofs/Vim.lean` | **Resolved** | Added `theorem tapMode_inv (s : VimState) (hs : VisualInv s) : VisualInv (tapMode s)` (`odin/vim/proofs/Vim.lean:274-289`), completing `VisualInv` preservation across all state-only transitions; audited cleanly (`254 declarations, 123 theorems`). |
| 4c (Low) | Unscoped `-vet` replay command in docs | **Resolved** | `odin/vim/implementation.md:24` and `odin/vim/tests.md:17` now specify `-vet -vet-packages:main,vim`. |
| 4d (Low) | Signed-addition cast order in linewise paste (`vim.odin:1031`) | **Resolved** | Updated to `uint(len(trimmed)) + 1` (`odin/vim/vim.odin:1032`). |
| 4e (Low) | `N` fallback arm branch condition (`vim.odin:988-992`) | **Resolved** | Updated to `if c.search_kind == .Search_Forward { kind = .Search_Backward } else { kind = .Search_Forward }` (`odin/vim/vim.odin:989-993`), matching baseline `vim.rs:525-528` verbatim. |

---

## Independent Audit Summary

### 1. Functional Parity (`vim.odin`, `motions.odin`, `unicode.odin` vs baseline `6937479`)

- Only two behavior-neutral cleanups (4d and 4e) touched `odin/vim/vim.odin`; `motions.odin`, `unicode.odin`, `unicode_ranges.odin`, `tests/vim_oracle`, and the public API are unchanged.
- Verified against the pinned Rust oracle: `1,112,064` Unicode scalars with `0` classification differences and `16,306` differential controller responses matched under both `-o:none` and `-o:speed`.
- All baseline `6937479` quirks, mode transitions, effect variants, and error atomicity semantics remain intact.

### 2. Invariants, Quint Model & Real Replay (`vim.qnt`, `replay/main.odin`)

- `safe` now enforces 20 state and transition invariants (including `inv_host_edit`, verifying `host_edit` leaves every controller field — including a stale raw `visual_anchor` — untouched while collapsing the selection after the floored edit).
- **Random replay coverage** (`.raven/traces.9614378572`, 100 traces, 6,100 states, seed `12345`):
  - Ops: `init` (100), `key` (2,355), `tap` (647), `boundary` (619), `escape_state` (609), `host_edit` (606; 503 modifying text), `select` (582), `blur` (582).
  - Modes: `Normal` (4,065), `Insert` (1,775), `Operator_Pending` (128), `Visual` (67), `Visual_Line` (65).
  - Effects: `None` (5,312), `Move` (668), `Replace` (74), `Undo` (23), `Redo` (22), `Ex_Command` (1).
  - Messages: `None` (6,089), `Pattern not found` (10), `Yank` (1).
  - Stale-anchor states (`st.va && st.vanc > bytes(st.text)`): **3**.
- **Deterministic witness replay coverage** (`.raven/vim-*Test.itf.json`, 12 traces, 59 states):
  - Ops: `init` (12), `key` (45), `host_edit` (2; both modifying text).
  - Stale-anchor states: **2** (`staleAnchorTest`, covering external shrink to empty text, `Move` forwarding raw `eff.a == 3` with host flooring to `0`, and visual `d` ignoring the stale anchor).
  - Count cap `10000` states: **1** (`countCapTest`).
  - All 13 `never_*` reachability witnesses are deterministically violated and replayed through `.raven/vim-replay-r2` with `0` leaks and `0` bad frees.
- Negative replay controls confirm the driver rejects corrupted state (`st.vanc` mismatch -> `STATE_MISMATCH`), unknown ops (`ACTION_REJECTED`), and invalid `host_edit` inputs (`ACTION_REJECTED`).

### 3. Lean Proof Correspondence (`proofs/Vim.lean` vs baseline `proofs/Emaki/Vim.lean`)

- Preserves all baseline definitions and theorems verbatim and adds `tapMode_inv`, so `VisualInv` preservation is proved for all five state-only operations (`enterVisual`, `enterVisualLine`, `handleEscape`, `handleBlur`, `tapMode`).
- Audited by `.raven/raven lean prove odin/vim/proofs/Vim.lean`: `254 declarations, 123 theorems`, no `sorry`/admits, only standard Lean axioms (`propext`, `Classical.choice`, `Quot.sound`).

### 4. Ownership, Isolation, Memory Safety & Differential-Driver API

- **Isolation**: `odin/vim` imports only `../document`, `base:runtime`, `core:strings`, and `core:unicode/utf8`. No imports of `../editor`, Metal, GUI, or IO.
- **No whole-document clones**: `document_clone` is never called anywhere in `odin/vim`.
- **Memory & error atomicity**: Verified across 45 unit tests under `-define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true` (including `oom_probe` over 11 allocating command paths and poisoned/freed transient key buffers) and across 112 replayed ITF traces (`100` random + `12` deterministic) with `leaks=0 bad_frees=0`.
- **Differential-driver API**: Documented in `odin/vim/vim.odin:15-49` and exercised unchanged by `tests/vim_oracle/main.odin`.

---

## Actionable Findings

None. All Round 1 findings are resolved and independently verified.

*(Non-blocking note: `odin/vim/replay/main.odin` checks `len(a.ins) > MAX_INS` in `apply_init` but not in `host_edit`; this is harmless because `vim.qnt`'s `within(s2)` bounds valid model traces and `document_apply_edit` enforces `document.MAX_TEXT_LEN`. Also, `implementation.md` and `tests.md` still note Round 2 checks as unverified from prior stages; the coordinator may leave them as historical stage records or update them when integrating aggregate `mise run test`.)*
