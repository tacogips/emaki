# Rich package: independent tests and results

> Historical migration record. Test results and paths describe the checkout used for this review cycle.

## Status: nothing was compiled or run

**No test, compile, proof, model or replay gate has executed.** In this session
every command that runs a tool was refused with "This command requires
approval" (`odin check odin/rich -no-entry-point -vet`, and the same through
`mise exec --`). Only read-only `ls` was allowed. I did not try to get around
that. So there is **no passing evidence** for any item below, and no
implementation fix was made on the strength of a failing test. Everything in
this file is hand review.

Scope respected: only `odin/rich/` changed (new `independent_test.odin`, new
`tests.md`). No git writes, network, dependency changes, GUI launches,
`mise.toml` edits or generated files.

## What was added

`independent_test.odin` (package `rich`, reuses `Fail_State`, `Fixture`,
`inject`, `new_doc`, `bold_span`, `anchor`, `vid`, `M1`, `some` from
`rich_test.odin`).

| Test | Kind | Observes |
|---|---|---|
| `test_independent_random_history_differential` | differential | 100 deterministic histories of 40 operations (insert, valid and rejected edits, add_span, buffer-based append) against a reference model that shares no code with `rich.odin`: `ind_map` is a different case analysis of the association table, and the model keeps plain byte text, `(from,to,inclusive)` spans and `(id,pos)` anchors. After every step it compares text, line count, every span, every element ID and position, the U+FFFC bytes under each anchor, playback membership equal to the video set (and the playback's `duration_ms` surviving edits), `next_id`, and `fixed_prefix <= len(spans)`. It also checks a clamped font size. Edits are sometimes aligned to anchors, which covers identical-byte replacement, deletion and interior or past-EOF rejection. Appends check the prefix-skipping scan against the model's full scan. |
| `test_independent_playback_arithmetic_oracle` | differential, boundary | 5000 random `(duration, rate, slot, ms)` against a divide-and-round-up oracle (and the identity `(P-1)/1000`), then `max(u64)` and `max(u32)` saturation, exact `max(u64)-1`, `18446744073709551`, `floor(M/2)`, zero rate and duration, and `seek <= last_slot`. |
| `test_independent_extreme_offsets` | boundary | `.Overflow` at `max(uint)`, no overflow at a zero-length edit at `max(uint)`, drop when both ends collapse, `.Invalid_Edit`, `.Invalid_Utf8`, spans past EOF. |
| `test_independent_id_limits` | boundary | Restore with ID `max(u64)-2`, issue `max(u64)-1`, then `.Id_Exhausted` from insert and append with the document, buffer and store unchanged; restore of `max(u64)` rejected; lookups at `max(u64)`; `canvas_id = max(u64)` preserved. |
| `test_integration_edit_session_snapshot_and_restore` | integration | Document-paired session: clamped block, inclusive-end and start tie behaviour, anchor removal pruning playback, `store_clone` plus `document_clone` independence, `store_restore` from borrowed views (playback reset, prefix zero, next ID rebuilt), `replace_elements` reorder keeping a playing playback by ID. |
| `test_independent_inject_more_operations` | allocation | Six more operations through the existing `inject` sweep (each allocation ordinal until first success, snapshot, borrowed addresses, retry): canvas insert at start, custom insert past EOF, image append, delete-all edit, growing edit, restore of a subset that drops the video. |

The existing `rich_test.odin` already covers the Rust baseline tests, local
versus `document.edit_map_pos` mapping, clamps and the injection sweep for the
other operations; they are not repeated.

## Review notes from reading the implementation

I read `rich.odin` and `playback.odin` against `design.md` and found no
behavioural defect, so no production file was edited. Specific points checked:

* `commit_map` compacts spans and elements in place and destroys a dropped
  element's media at its own, not-yet-overwritten, slot; playback is removed by
  ID in a sorted array.
* `append_element` and `buffer_append` stage the new backing array before any
  mutation and copy the suffix while its source is still live.
* `begin_loading` moves the reason, `presented`, `failed` and
  `stream_ended(None)` copy before changing any field.
* `store_restore` and `replace_elements` do every allocation before the commit,
  and `replace_elements` moves playback by ID.

Compile risk I could not rule out, so the first gate run may fail on these
rather than on logic: the ternary `convert_error(derr) if derr != .None else
.Invalid_Edit` in `insert_element`, `or_return` assigned into a field of a
named result in `prepare_registration`, `-vet` shadowing or unused diagnostics,
and the new test file's use of `defer` inside a `switch` case and implicit
selector expressions in ternaries.

## Not covered (so still open)

* The 204-case `runRich` oracle with seed `0x0123456789abcdef` and the Rust
  differential fixtures belong to the coordinator and were not reproduced here.
* No minimized regression traces exist under `odin/rich/tests`; nothing has been
  run, so no failure was observed.
* f32 bit-exactness for signed zero is exercised by the existing clamp tests
  only, not by the new ones.
* The Lean, Quint and replay gates were not run.

## Commands to run (repository root, foreground, keep exit status and log)

```sh
mkdir -p .raven
odin check odin/rich -no-entry-point -vet 2>&1 | tee .raven/rich-check.log
odin test odin/rich -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-tests 2>&1 | tee .raven/rich-test.log
odin test odin/rich -vet -define:ODIN_TEST_NAMES=rich.test_independent_random_history_differential -out:.raven/rich-tests-diff 2>&1 | tee .raven/rich-test-diff.log
.raven/raven lean prove odin/rich/proofs/Rich.lean 2>&1 | tee .raven/rich-lean.log
.raven/raven quint check odin/rich/rich.qnt 2>&1 | tee .raven/rich-quint.log
odin build odin/rich/replay -vet -vet-packages:main -out:.raven/rich-replay 2>&1 | tee .raven/rich-replay-build.log
```

(Use `mise exec --` as a prefix where the tool environment needs it; the
`tee` pipes hide the exit status, so check `${pipestatus}` or rerun without
`tee`.) The Quint trace and random-history replay commands are in
`implementation.md`.

If `test_independent_random_history_differential` fails, the message names the
history number, step and first differing field. Rerun that history alone by
changing the loop bound in the test, minimize it, and check in the trace under
`odin/rich/tests` only after the cause is confirmed.

## Round 2 test status (not executed)

Every `odin`, `python3` and `raven` invocation in the Round 2 test turn was
refused pending approval (`This command requires approval`), so **no Round 2
gate has been compiled or run and nothing here is a passing result.** No sandbox
override was attempted. The "not compiled" wording above remains accurate.

Round 2 tests added by the implementer (read, not run):

* `round2_test.odin`
  * `test_absent_options_canonicalize_to_zero`: `resolve_opt_bool`, `add_span`,
    `store_restore` (spans, block backgrounds, video posters, last-row-wins),
    `set_block` and `clamp_block` with ghost payloads behind `present = false`.
  * `test_stage_room_bounds`: `.Overflow` for `max_elems + 1` and negative
    `add`; a normal request grows to capacity >= 4.
  * `test_lean_oracle_run_rich_204`: 204 xorshift rows (seed
    `0x0123456789abcdef`, row 0 all zero) against an independent integer
    reference for `clamp_metrics`, `clamp_block` and `map_span`.
* `rich_test.odin`: `inject` can pre-fill `blocks`, `elements` and `playbacks`
  to capacity and now fails when no allocation failure was injected; new grown
  cases for insert, append video, append image and `set_block` with full
  `blocks`.

Static read-through found no compile error, but this is not a substitute for a
run. Known risk: any operation in `inject` that performs zero allocations (for
example `presented restore`) trips the new "no failure injected" assertion and
needs a pre-fill.

Not done (still open): self-borrow and reverse-destroy tests, the Quint
`Paused` reachability item (Low 3), and the Low 1 doc wording until a run.

### Commands (repository root, foreground; check each exit status directly)

```sh
mkdir -p .raven
odin check odin/rich -no-entry-point -vet
odin test odin/rich -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-r2-tests
odin test odin/rich -vet -o:speed -disable-assert -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-r2-tests-speed
RAVEN_LEAN_SRC=odin/rich/proofs .raven/raven lean prove odin/rich/proofs/Rich.lean
.raven/raven quint check odin/rich/rich.qnt   # plus the test/run/replay commands in implementation.md
python3 -B tests/rich_oracle/check.py
```
