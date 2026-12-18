# Styles tests

> Historical migration record. Test results and paths describe the checkout used for this review cycle.

**No command in this file has been run.** `odin`, `mise exec`, `raven` and Lean invocations required an approval this session did not receive. There are no exit statuses and no log paths. The commands below are the exact ones to run from the repository root; record each exit status and complete log path under `.raven` when they are run.

## Planned foreground commands

```sh
mkdir -p .raven/style-logs
mise exec -- odin test odin/editor -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -vet -out:.raven/editor-styles-test 2>&1 | tee .raven/style-logs/editor-test.log
mise exec -- odin test odin/editor/style_replay -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -vet -vet-packages:main -out:.raven/style-replay-test 2>&1 | tee .raven/style-logs/replay-test.log
mise exec -- odin check odin/editor/style_replay -vet -vet-packages:main 2>&1 | tee .raven/style-logs/replay-check.log
mise exec -- .raven/raven lean prove odin/editor/proofs/Styles.lean 2>&1 | tee .raven/style-logs/lean.log
mise exec -- .raven/raven quint check odin/editor/styles.qnt 2>&1 | tee .raven/style-logs/quint-check.log
RAVEN_RUNNER=odin/editor/style_replay mise exec -- .raven/raven quint test odin/editor/styles.qnt safe 100 60 12345 2>&1 | tee .raven/style-logs/quint-replay.log
```

Use `${PIPESTATUS[0]}` (or `set -o pipefail`) so the recorded status is the tool's, not `tee`'s. The `raven` entry points above come from the design; the repository's `bin/raven-lean` and `bin/raven-quint` wrappers are the likely real names, so confirm them before running. The legacy suites (`test:editor-integration`, `test:metalview`, `test:mac`, `test:decor`, `test:highlight`) must still pass unchanged, and `mise run test` is owned by the coordinator.

If a deterministic replay failure appears, keep the seed, the first differing field and the trace under `.raven`, shrink against the real runner, and only then copy a minimized regression into a style-prefixed test file.

## Native tests (`styles_test.odin`, all written, none run)

| Test | Covers |
| --- | --- |
| `style_defaults_are_dormant` | PlainText, revision 0, empty initialized store, dormant palette and lexer, catch up done without allocating, passive queries stay dormant |
| `style_palette_fallback_matches_decor` | fallback fields and all 30 token colors against a reference `palette_init_fallback`, stable address on repeat |
| `style_config_palette_is_copied` | custom token, removed key and changed text color survive caller mutation and destruction |
| `style_config_rejects_bad_inputs` | unready palette and unknown language at init; unknown language at set (revision unchanged) |
| `style_rust_engine_and_vim` | the Rust fixture with Vim: Block, `i` consumed, Bar, text input allowed, insert, undo, redo, 5/4/5 rows, dirty/clean/dirty, revisions 1/2/3, exact tokens against a sequential scan |
| `style_rust_offscreen_convergence` | 7,000 rows, `/*` prepend, far request approximate, first catch up not done, bounded drain (at most five calls), still approximate, exact re-request equals sequential scan through row 6500, then an edit during refinement and re-convergence |
| `style_ranges_and_unicode` | five languages across empty text, lone LF, CRLF and tabs, 漢, emoji and combining mark, JSON nesting, Markdown fences; EOF, reversed, oversized and backward ranges, sentinel offsets, absolute ranges |
| `style_language_switch_and_reset` | same-ID reset, bump once, Transition kept, PlainText release, plaintext request path, revision exhaustion |
| `style_owner_mapping_semantics` | reverse-order owners, empty owner and list, duplicates, `min_width` collapse, strict-interior drops, touching endpoints, marker ownership, resolved rows independent of the store, ownerless store untouched, store UID and address stable, single mapping |
| `style_edit_shapes_across_checkpoints` | six edit shapes on 100 rows with positive, negative and zero LF deltas across 32-row checkpoints, changed-through equals the transition's last row, exact tokens afterwards |
| `style_vim_routes_map_once` | real Vim `l` (no style work), `x` (one mapping), `u` and Ctrl-r (no remapping) |
| `style_edit_routes_and_denials` | read-only denial, programmatic bypass, unrecorded edit, equal-text replacement, accepted empty edit, malformed bytes, interior-byte rejection, raw owners kept across load |
| `style_reset_load_undo_parity` | load (shorter and equal), undo and redo reset the lexer, raw owners and store revision retained, owners beyond the new EOF, empty stack and failed load |
| `style_clone_mid_refinement` | clone while approximate: same cursor, furthest, checkpoint count and done sequence, equal batches, independent mutation, destruction in both orders |
| `style_dormant_clone_stays_dormant`, `style_json_clone_owns_nested_state` | cold clone, nested JSON stacks not shared |
| `style_aliased_inputs_are_safe` | stored key, list and marker text reused as input, clear with the stored key, insertion borrowed from the engine's own text, undo and redo with borrowed bytes, self-load from document and baseline |
| `style_failure_*` (11 sweeps) | allocator failure sweep for init with a palette, palette materialization, edit with owners and a warm lexer, Vim replacement, full clone, cold, warm and output-allocator requests, catch up, load and undo. Each checks `Out_Of_Memory`, a zero failed clone or batch, unchanged `snap_of`, unchanged decoration dump (UID and revision included), text and decoration borrow addresses, dormant lexer after a failed first request, then a retry |
| `style_store_revision_overflow_is_atomic` | maximum store revision refuses an edit before anything is published |

## Not covered natively (known gaps)

- A stale decoration offset that overflows during mapping (only maximum store revision overflow is tested).
- History reserve or transfer failure with a populated store specifically (the shared `Edit_Owners` sweep covers the combined path, and the legacy sweeps cover history).
- Warm-cache repeat of the convergence fixture beyond the edit-during-refinement step.
- Vim host-error preservation of the live controller is exercised by the `Vim_Replace` sweep, but no assertion compares controller snapshots directly (shape and text only through `snap_of`).
- Quint approximation and pending progress (outside the model's domain by design).

## Proof and model evidence

Lean theorems and the Quint invariant have not been checked. Expected checks: `lean` accepts `Styles.lean` with no `sorry`; `quint check` typechecks `styles.qnt`; the replay agrees with the model across 100 traces of 60 steps. The `never_*` invariants should produce counterexamples (reachability witnesses), not pass.

## Verification attempt (test step, second session)

**Still not run.** In this session `odin check`, `odin test` and `mise run test:editor-integration` were each refused for lack of approval. There are no exit statuses, logs or pass/fail results. `.raven/style-logs/` was created but is empty. Nothing here is a passing check.

Done instead (read-only, static):

- Compared `editor.odin` lines 1130-1459 (`engine_decor*`, `engine_set_*`, `engine_palette`, `engine_language`, `engine_set_language`, `engine_tokens_for_lines`, `engine_catch_up_highlight`, `engine_line_token_range`, `clone_styles`, `lexer_clone`, `publish_reset`) with design.md. No deviation found in ownership order, staging or error mapping.
- Checked `lexer_clone` against `hl.Highlighter` (`highlight/highlighter.odin:60`). Owned fields `cps`, `stale`, `cursor_state` and `mark_state` are covered, and `entries`/`buckets` stay cold by design. It still depends on that struct layout, so a `highlighter_clone` in `odin/highlight` would be cleaner (coordinator decision, out of scope).
- Cross-checked every `decor.*`, `hl.*` and `document.*` identifier used by `editor.odin`, `styles_test.odin` and `style_replay/main.odin` against the package sources. All exist. `decor.DEFAULT_TOKENS` is a variable, which is fine for the `for d in` use.
- Added no tests. Unverified tests could break compilation of the whole `odin/editor` package and block the coordinator suite. The existing matrix covers every design row except the gaps listed above.

Compile risk is unchanged: expect vet or type errors in `styles_test.odin` and `style_replay/main.odin`, and syntax issues in `styles.qnt` and `Styles.lean`. Fix the first failure in place, then rerun everything.

### Commands for whoever has approval

Run from the repository root with `set -o pipefail`, recording each exit status and log path:

1. `mise exec -- odin check odin/editor -vet -no-entry-point`
2. The six commands under "Planned foreground commands".
3. Legacy suites, unchanged: `mise run test:editor-integration test:metalview test:mac test:decor test:highlight`.

## Round 2 additions (review F1 to F5)

**Status: written, not executed.** In this session every `odin`, `mise exec`, `lean` and `quint` invocation was refused for lack of approval, so nothing below has a compile, vet, proof or test result. The round-1 results recorded in `review.md` do not cover these additions. Expect to fix the first compile or proof error in place.

New and changed tests (all production sources untouched):

| Where | What |
| --- | --- |
| `styles_review_test.odin` `style_clone_with_stale_and_unloaded_cursor` (F3) | warm 7,000-row Rust lexer, far request, bounded drain, then a row-0 edit that keeps the row count so later checkpoints become stale candidates and the cursor is unloaded. Asserts `stale_count > 0` and `!cursor_loaded` on the source, then in the clone: own checkpoint storage, same stale rows, unloaded cursor, same cursor row, checkpoint count, `changed_through`, `furthest`. Both engines then drain identically, produce equal exact batches for row 6500, and survive destruction of the other (original then clone, and a second clone then original) |
| `style_batch_outlives_mutation_and_destroy` (F4) | a batch held across an edit, a language change and `engine_destroy` keeps its rows |
| `style_borrowed_marker_text_and_redo_bytes_as_insert` (F4) | insertion text borrowed from a gutter marker stored in the live store, and from the redo entry whose stack the edit then clears |
| `style_decor_index_is_stale_after_edit_and_load` (F4) | `Decor_Index` is current, becomes stale after an edit, is rebuilt, becomes stale after a load that leaves the raw store revision unchanged |
| `style_min_width_zero_mark_survives_deletion` (F4) | `min_width = 0` counts as present: the collapsed mark survives, a plain one is dropped, the owner key stays |
| `style_vim_paste_maps_once` (F4) | Vim `x` then `p`: one store revision step for the paste, raw offsets shifted exactly once |
| `style_clone_preserves_every_palette_field` (F4) | three modified non-default palette colors survive a clone and the destruction of the source |
| `styles_test.odin` `style_run_scenario` (F4) | now also asserts `engine_transition` and a Vim snapshot digest unchanged after every failure, `!done` after a failed catch up, and retries every scenario (init, Vim `x`, clone, catch up to done plus exact row, undo). Two new sweeps, `style_failure_set_marks` and `style_failure_set_formats` |

Still not covered natively, with reasons:

- Stale-offset overflow while mapping. Stored offsets never exceed the old document length (setters filter, and load keeps older offsets below the previous length), so `pos - (to - from) + len(insert)` cannot reach `max(uint)` without a multi-exabyte allocation. Only the maximum store revision overflow is reachable and is tested.
- The remaining ten palette fields beyond the three exercised here are copied by the same struct assignment as `text` and `background`.

### Proof, model and replay (F1, F2, F5)

- `proofs/Styles.lean` gained an LF-separated byte model: `lfc`, `rowAt`, `lineAt`, `rowAt_prefix`, `rowAt_suffix`, `edit_first`, `edit_last`, `edit_delta`, `edit_rows_certificate` and `edit_states_certificate`. The last two prove, for `old = L ++ removed ++ R` and `new = L ++ ins ++ R`, that `first = lineAt old |L|`, `last = lineAt new (|L| + |ins|)` and `m, m'` derived from them satisfy the splice premise, and that states up to `first` agree and later states are shifted by delta once they re-converge. UTF-8 is not modeled: byte lists suffice because LF never occurs inside a multi-byte scalar. **Not run through Lean.**
- `styles.qnt`: `never_comment_token` now requires a tag-0 token. `replace_any`, `set_marks_any` and `set_fmts_any` draw in-bounds offsets three times in four so mark and format drops are reachable quickly, keeping an out-of-bounds branch for rejections. New deterministic runs `markDropTest`, `formatDropTest`, `rustLineCommentTest`, `rustBlockCommentTest` and `rustMultiRowBlockCommentTest`. `mise.toml` only replays `rustSlashTest`; the coordinator may add more ITF replays. **Not run through Quint.**
- `style_replay/main.odin`: `request` and `catch_up` now also require `!engine_highlight_is_approximate`, and `State.op` is a static literal (`op_literal`) rather than a pointer into the step arena. Stdin traces are unchanged.

### Commands to run (repository root, `set -o pipefail`)

1. `mise exec -- odin check odin/editor -vet -no-entry-point`
2. `mise exec -- odin test odin/editor -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -vet -out:.raven/editor-styles-test`
3. `mise exec -- odin check odin/editor/style_replay -vet -vet-packages:main` and the matching `odin test`
4. `mise exec -- .raven/raven lean prove odin/editor/proofs/Styles.lean`
5. `mise exec -- .raven/raven quint check odin/editor/styles.qnt` and `quint test odin/editor/styles.qnt --backend typescript --seed=12345`
6. `RAVEN_RUNNER=odin/editor/style_replay mise exec -- .raven/raven quint test odin/editor/styles.qnt safe 100 60 12345`
7. Witnesses: `quint run odin/editor/styles.qnt --invariant=never_comment_token` (and `never_mark_dropped`, `never_format_dropped`, `never_stale_after_load`) with `--max-samples=100 --max-steps=60 --seed=12345`; all four should now be violated.
8. `mise run test:editor-styles` and the legacy suites.

### Round 2 verification attempt (test stage)

The test stage tried `mise exec -- odin check odin/editor -vet -no-entry-point` and the sandbox answered "This command requires approval". No approval was given, so no Odin, Lean or Quint command ran. Round 2 remains **written, not executed**. The coordinator should run the commands listed above, starting with command 1, and fix the first compile or proof error in `proofs/Styles.lean`, `styles_review_test.odin` or the sweep in `styles_test.odin`. The Vim `p` assumption (`x` then `p` on `"abc\ndef"` gives `"bac\ndef"`) is still unconfirmed.
