# odin/vim implementation notes

> Historical migration record. Test results and paths describe the checkout used for this review cycle.

Port of the Rust Vim controller (baseline 6937479: `crates/emaki-core/src/vim.rs`,
`vim/motions.rs`, `proofs/Emaki/Vim.lean`) to Odin. Contract: `design.md`.
Scope: `odin/vim` only. `mise.toml`, git state, dependencies, `odin/editor` and
`tests/vim_oracle` are untouched.

## Status after round 2

Round 1 was independently executed by the reviewer (see `review.md`: Odin tests 40/40
with and without strict memory, Lean `axiom audit ok`, Quint typecheck/check/simulation,
100-trace ITF replay, Rust Unicode parity over 1,112,064 scalars, 16,306 Rust
controller differential events; logs under `.raven/vim-*.log`).

**Round 2 edits were NOT executed by this stage.** Every `odin`, `quint`, `lean` and
`python` command in this stage's shell returned "This command requires approval" and was
never granted, so no round-2 log, exit status or pass claim exists. Everything below
marked "unverified" must be run by the coordinator. Expected first-run risks are listed
after the commands.

### Commands to run (foreground, repo root; redirect to `.raven/` logs and record `$?`)

1. `odin test odin/vim -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/vim-tests > .raven/vim-test-r2.log 2>&1`
2. `odin build odin/vim/replay -vet -vet-packages:main,vim -out:.raven/vim-replay > .raven/vim-replay-build-r2.log 2>&1`
   (unscoped `-vet` also flags the vendored `vendor/raven/quint-odin`, which is
   pre-existing and not an `odin/vim` diagnostic.)
3. `.raven/raven lean prove odin/vim/proofs/Vim.lean > .raven/vim-lean-r2.log 2>&1`
4. `quint typecheck odin/vim/vim.qnt > .raven/vim-quint-tc-r2.log 2>&1`
   and `.raven/raven quint check odin/vim/vim.qnt > .raven/vim-quint-check-r2.log 2>&1`
5. Random replay: `RAVEN_RUNNER=odin/vim/replay .raven/raven quint test odin/vim/vim.qnt safe 100 60 12345 > .raven/vim-replay-r2.log 2>&1`
6. Deterministic witnesses with real replay (writes one ITF per `run`):
   `quint test odin/vim/vim.qnt --backend typescript --out-itf '.raven/vim-{test}.itf.json' > .raven/vim-runs-r2.log 2>&1`
   then
   `.raven/vim-replay .raven/vim-yankMessageTest.itf.json .raven/vim-exLineTest.itf.json .raven/vim-searchHitAndNohTest.itf.json .raven/vim-searchMissTest.itf.json .raven/vim-exCommandTest.itf.json .raven/vim-countCapTest.itf.json .raven/vim-staleAnchorTest.itf.json .raven/vim-hostEditFloorTest.itf.json .raven/vim-lineDeleteTest.itf.json .raven/vim-visualDeleteTest.itf.json .raven/vim-pasteMidScalarTest.itf.json .raven/vim-insertEscapeTest.itf.json > .raven/vim-runs-replay-r2.log 2>&1`
7. Pinned oracle (read-only, unchanged): `python -B tests/vim_oracle/unicode/check.py` and
   `python -B tests/vim_oracle/check.py`. Neither depends on this round's edits
   (they drive `vim.odin` through `tests/vim_oracle/main.odin`); the only `vim.odin`
   edits are behavior-neutral (below), so both must still report 0 differences and
   `Matched 16306 Rust controller responses`.
8. Negative controls: corrupt a field of one `.raven/vim-*Test.itf.json` (for example
   `st.vanc` of `staleAnchorTest`) and confirm the replay exits 1 with `STATE_MISMATCH`.
9. `mise run test` (coordinator).

Likely first-run failures: `-vet` unused names in the new tests; a Lean tactic in
`tapMode_inv` (`simp [tapMode, hpr, hmode, VimState.initial]` may need `split`);
Quint typecheck of the record-spread comparison in `inv_host_edit` or of `List()`
unification in a `run` expectation; a hand-computed expectation in a `run` (each was
derived by hand from the model; a disagreement is a finding to triage, not to paper over).

## Review follow-up (round 2, `review.md`)

| # | Finding | Resolution | Evidence |
|---|---------|------------|----------|
| 1 | `never_stale_anchor` unreachable; sparse coverage | New op `host_edit` in `vim.qnt` (floors `ia`/`ih`, replaces the span with `ins`, collapses the selection after it, leaves the controller untouched) and in `replay/main.odin` (a real `document_apply_edit`). Invariant `inv_host_edit`; `never_stale_anchor` no longer needs a key op. Twelve deterministic `run` tests drive `yy`, `:2`, search hit, `:noh`, search miss + `n`, Ex command, count cap 10000, stale anchor, mid-scalar host edit, `dd`, visual `d`, mid-scalar paste, Insert Escape, each asserting `safe`, the exact result and `not(never_*)`; their ITF files are replayed against the real controller (command 6). | Unverified this round. `staleAnchorTest` also covers Move forwarding the raw anchor (`eff.a == 3`) with host flooring to 0 and a visual `d` that ignores the anchor. Odin counterpart: `test_stale_visual_anchor_after_external_edit`. |
| 2 | `State.op` aliased the step arena; `snapshot()` unchecked | Every accepted branch of `apply_step` assigns a string literal (`"key"`, `"escape_state"`, `"boundary"`, `"blur"`, `"tap"`, `"select"`, `"host_edit"`); `op` is cleared to `""` at step start. `observe` now calls `api_consistent`, which cross-checks `vim.mode`, `vim.snapshot`, `vim.cursor_shape` and `vim.allows_text_input` against the raw fields and literal shape/typing tables, and `compare` requires `api_ok` for `st` and `pre`. | Unverified. |
| 3 | Missing acceptance tests | `ops_test.odin`: `test_stale_visual_anchor_after_external_edit` (real external edit; raw anchor kept, Move forwards it, host floors, visual `d` uses the selection), `test_transient_key_buffers_are_copied` (poisoned+freed key buffers; search, register, Ex args), `test_register_survives_document_replacement` (`dw`, `yy`, `x` then paste into new documents), `test_embedded_nul_in_search_register_and_ex`, `test_allocation_failure_is_atomic_for_operators_paste_and_search_miss` (`oom_probe` over `yy dd cc dw yw cw`, visual `d`, `V y`, linewise `p`, `n`/`N` miss: every failing budget is Out_Of_Memory, not consumed, no effect, controller equal to a pre-call clone; at least one failure and one success). | Unverified (never compiled). |
| 4a | Stale comment `vim_test.odin:529` | Reworded to "A fresh gg after the escape goes to the first row". | Trivial. |
| 4b | Missing `tapMode_inv` | Added to `proofs/Vim.lean` next to the other `VisualInv` theorems. | Unverified (command 3). |
| 4c | Unscoped `-vet` replay command in docs | Replaced here and in `tests.md` by `-vet -vet-packages:main,vim`. | Review run 3/4 showed the unscoped form fails only in `vendor/raven/quint-odin`. |
| 4d | `uint(1 + len(trimmed))` | `uint(len(trimmed)) + 1` in linewise `paste`. | Behavior-neutral. |
| 4e | `N` fallback arm | `N` now tests `c.search_kind == .Search_Forward` like Rust (`SearchForward -> SearchBackward`, else `SearchForward`); identical on every reachable state. | Behavior-neutral; the pinned oracle and `test_search_*` cover `n`/`N`. |

Parity protection: `editor`, `tests/vim_oracle`, `document`, `mise.toml` and the public API
were not touched; the only controller edits are 4d/4e, which cannot change any reachable
result.

## Files

- `vim.odin`: types, public API, key dispatch, prompts, search, edits.
- `motions.odin`: boundary, word and number helpers; `growth_fits` size check.
- `unicode.odin`, `unicode_ranges.odin`: word classes. The range tables were
  generated by another actor from the Rust oracle (Unicode 18, regex-syntax
  tables). If the Odin or Rust Unicode version differs, results differ for
  newly assigned scalars: a documented caveat, not covered by tests.
- `vim_test.odin`, `ops_test.odin`: deterministic tests (below).
- `proofs/Vim.lean`: baseline model and theorems.
- `vim.qnt`: bounded model with invariant `safe`, `never_*` witnesses and the
  deterministic `*Test` runs.
- `replay/main.odin`: ITF replay against the real controller.

## Public API

See the package comment in `vim.odin` (it is the Rust differential-driver
reference): `controller_init/clone/destroy`, `mode`, `cursor_shape`,
`allows_text_input`, `snapshot`, `handle_escape`, `on_document_boundary`, `blur`,
`tap_mode`, `handle_key(c, key, ctrl, doc, sel) -> (consumed, effect, err)`,
`search_find`, and the pure helpers. The controller never imports the editor; it
reads the supplied `document.Document` through its public queries, uses byte
offsets, and never clones the document. On error all persistent state, including
the message, is unchanged.

Host contract: apply Move by setting the selection, Replace by one edit with
`next_sel` as the explicit selection, then floor both endpoints independently with
`document_clamp_char_boundary` (a charwise paste cursor is the last inserted byte).
Never infer typing from an unconsumed key. A host edit made outside the controller
needs no notification: the raw visual anchor may go stale and is never used to slice
the document; Move forwards it and the host floors it.

## Baseline behaviours preserved on purpose

- Starting `g` or an operator drops the count: `2gg` goes to line 0, `2dd` deletes one line.
- Pending is a byte string and the operator is its last byte: `d2d` cancels;
  `c2w`/`y2w` act as deletes without Insert or register change.
- The message is cleared at command dispatch, not by Escape.
- Replace mode has no entry key (reachable only by a test fixture).

## Test inventory

`vim_test.odin`: mode tables, initial state, Rust baseline traces, escape forms,
blur/tap/boundary, message lifetime, Ctrl keys and undo, invalid input, counts,
`g`/operator prefixes, row motions, empty documents, CRLF, limit helpers, Unicode
word motions (`é_中！🙂\nβ`), word classes, text helpers.

`ops_test.odin`: insert entries, open lines, `dd/cc/yy`, `dw/cw/yw`, `d$/c$/y$`,
visual operators in both modes, `x`, `p` (char and linewise), Ex prompt editing and
commands, search (forward, backward, wrap, literal, overlap, empty), clone
independence, no-allocation motions on a 20,000-row document, allocation-failure
atomicity with a failing allocator, `growth_fits` limits, and the round-2 tests
listed in the follow-up table (stale anchor, transient keys, document replacement,
embedded NUL, operator/paste/search-miss allocation atomicity).

## Model scope (`vim.qnt`)

Scalar alphabet `a LF é space . 中` (1,1,2,1,1,3 bytes), text at most 8 scalars,
pending at most 5, prompt/search at most 4 keys, counts reach the 10000 cap through
digit sequences. Ops: `init`, `key`, `escape_state`, `boundary`, `blur`, `tap`,
`select`, `host_edit`. Not modeled: allocation failure, `Overflow`, invalid UTF-8 or
mid-scalar input selections (Odin tests cover them), and Unicode classes beyond
word / punctuation / white space. Word-motion repetition is capped at
`length(text)+1` applications; this is equivalent because each application
advances or is at a fixed point. The model was written from the Rust semantics,
independently of the Odin code.

`never_*` invariants are reachability witnesses and are expected to be violated by
random simulation or by the deterministic runs; they are not part of `safe`. The
random sampler weights all keys uniformly, so the `*Test` runs, not the sampler,
are the guaranteed coverage of the rare cases.

## Lean (`proofs/Vim.lean`)

Reset, blur and tap laws, mode tables, visual-anchor invariant (now preserved by
enter, escape, blur and tap), digit saturation, column clamping, range and paste
bounds, size-limit checks. Elementary tactics, no imports, in the style of
`odin/editor/proofs/Editor.lean`. Run through `raven lean prove`, not `lake` or `brew`.
