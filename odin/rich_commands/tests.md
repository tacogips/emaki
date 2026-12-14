# rich_commands test status

## Verification

All 72 tests passed with allocation tracking in debug, speed and speed
with assertions disabled. See the local logs under `.raven/co-rc-{debug,speed,release}.log`.
The earlier integration run also checked the Rust differential, Lean and Quint
for the production code before adding the 17 ownership tests.

## Added in this stage

`independent_test.odin` has five tests whose expectations are all hand-computed constants.
They share no oracle with the implementation:

| Test | Witness |
| --- | --- |
| `test_independent_offset_table` | `a😀日`: unit-to-byte and byte-to-unit tables (interior units and bytes floor, EOF and `max(uint)` clamp, reversed range keeps direction) |
| `test_independent_interior_cut_is_rejected_without_change` | edit cutting inside `日` returns `(false, .None)`, leaving text, revision and history untouched |
| `test_independent_insert_undo_redo_counts` | insert, undo and redo with exact revision (1, 2, 3), core depths, selection after a supplementary insert, and a redo with nothing left |
| `test_independent_ime_commit_then_mark` | `a😀b` commit over units 1..3, then mark over `犬`; mark range, selection, and that unmark changes no revision or history |
| `test_independent_stack_rows` | origin 5, text 12, block (10,80,19) gives rect y 17 and next y 36; sub-pixel and zero heights give h 1 |

The file is new, uncompiled and unrun. If it fails to compile it breaks the whole
package's test build, so compile it first.

## Existing coverage (commands_test.odin, 50 tests)

Rust parity, an `editor.Engine` differential, offset sweeps over `日😀本𐐷`,
formatting, IME, persistence, borrowed-input and aliasing checks, failing-allocator
sweeps, an allocation-cost check and a mixed random history.

## Desk-review notes (no code was changed)

* `commands.odin` `edit` clones the whole live document on every edit
  (`document_clone`), not just a text delta. This is the documented
  transactional design and does not scale with the drawing payload. It scales
  with text size.
* `edit` stages `store_clone` only when a history push is needed. An accepted empty edit
  skips it, as the design requires.
* `transition` for a Text entry calls `history_undo`/`history_redo` after `reserve`
  succeeds, and `append` to `dst` cannot fail afterward. The ordering looks right.
* Open points inherited from implementation.md are unchanged:
  1. the NaN rule (the code follows Rust, so `ceil(NaN).max(1)` is 1, contradicting the design sentence);
  2. repeated canvas IDs through the codec;
  3. unobservable raw mark bytes in replay;
  4. duplicate shape IDs reachable only via `load_json`.

## Commands to run, from the repository root, in order

```sh
odin test odin/rich_commands -debug -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-commands-debug
odin test odin/rich_commands -o:speed -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-commands-speed
odin test odin/rich_commands/replay -vet -vet-packages:main -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-commands-replay-tests
.raven/raven lean prove odin/rich_commands/proofs/Commands.lean
.raven/raven quint check odin/rich_commands/commands.qnt
mise run test:rich-commands
```

`mise.toml` already defines `test:rich-commands` with these gates plus the replay
and random `safe` runs. Capture each exit status and log under `.raven`.

---

# Round 2: closing review.md Low #1 and Low #2

The status above predates the independent review. The approved `review.md` ran
every gate (55/55 Odin tests, parity, Lean, Quint, replay); its results stand and
are not repeated here.

## Rust comparison for ownership tests

The coordinator compiled and ran the probe against the pinned Rust modules,
removing a duplicate RichStore import and reading both blocks with block(i).
The debug Rust probe caught an overflow panic on insertion after loading
the penultimate element ID. Odin reports Id_Exhausted and preserves state.
The maximum element and shape IDs each cause a Schema error at load.
The local log is `.raven/co-ownprobe.log`.

| Scenario | Rust source | Expectation asserted |
| --- | --- | --- |
| inclusive span | `rich.rs` `RichSpan::map_through` (start After, end After iff inclusive else Before) | insert at old end grows only inclusive spans; insert at start moves start After |
| toggle preserves | `commands.rs` `toggle_style` | old rows untouched; one appended noninclusive span carrying only the negated flag |
| align preserves | `commands.rs` `set_block_align`, `rich.rs` `set_block` | only `align` changes, other fields clamped (test values are in range); repeat still records |
| unreferenced canvas | `commands.rs` `load_json` (`self.canvases = env.canvases`), `to_json` filter | load keeps every canvas, save writes only referenced ones |
| duplicate and max IDs | `canvas.rs` `restore` (`DuplicateId`, `IdSpaceExhausted`), `persist.rs` `from_json` ("duplicate element id", "element id space exhausted") | rejected; Odin additionally returns `.Id_Exhausted` from `insert_element` at `next_id == max(u64)`, where Rust would overflow `next_id += 1` |

Deliberate Odin-only hardening, with no Rust counterpart: the revision ceiling
(`.Overflow` before any mutation when `revision == max(u64)`) and `.Id_Exhausted`
on `insert_element`. The tests assert the design.md contract for these.

To run the Rust probe, from the repository root:

```sh
mise x rust@1.100.1 -- rustc --edition=2024 -Adead_code .raven/rich-commands-ownership/main.rs \
  --extern emaki_core=.raven/rich-commands-ownership/libemaki_core.rlib -o .raven/rich-commands-ownership/probe
.raven/rich-commands-ownership/probe
```

## What ownership_test.odin covers

Every case uses a failing allocator wrapped around the tracking allocator, so a
leak or bad free fails under `ODIN_TEST_FAIL_ON_BAD_MEMORY`.

| Review gap | Test |
| --- | --- |
| `to_json` over a live destination: pointer and bytes survive every failure, replaced only on retry; zero destination stays zero; bytes outlive `destroy` | `test_own_to_json_destination_survives_every_failure` |
| init sweep, nil and supplied store: destination stays zero, donor untouched, deep clone, retry succeeds, double destroy; incompatible store rejected | `test_own_init_sweeps_leave_zero_destination_and_recover` |
| Text undo and redo, Format undo and redo sweeps | `test_own_text_and_format_undo_redo_sweeps` |
| branching over a non-empty redo: insert, edit, insert_element, IME mark and commit, toggle, align | `test_own_branch_sweeps_over_nonempty_redo` |
| branch discards rich redo; format branch leaves core redo stale | `test_own_branch_success_discards_redo_and_core_redo_stays_stale_for_format` |
| actual undo and redo recovery after each failure | `own_sweep`: after every injected failure the full undo-all then redo-all digest walk (text, selection, mark, revision, history, rows, anchors, pool, saved JSON) must equal a pristine twin's, then a retry on a second fixture must equal a twin that never failed |
| self-aliased `append_canvas` (pool growth moves the source row) and its OOM sweep, `load_json` OOM sweep | `test_own_append_canvas_self_alias_and_growth`, `test_own_canvas_append_and_load_sweeps_recover_fully` |
| `load_json` input aliasing the controller text, a failing aliased load, and a live store row (`Custom.payload`), plus an aliased OOM sweep | `test_own_load_json_aliases_live_text_and_media`, `test_own_load_json_aliased_input_survives_every_failure` |
| media and IME values that are slices of the text the edit retires, mixed Japanese and supplementary scalars | `test_own_insert_element_and_ime_alias_live_text` |
| duplicate shape ID (`duplicate_id == 3`), duplicate element ID, max element and shape IDs, atomic | `test_own_load_rejects_duplicate_and_exhausted_ids_atomically` |
| exhausted element IDs: `.Id_Exhausted` unchanged state, store from `load_json` and from `init` | `test_own_exhausted_element_ids_reject_insert_element_without_change` |
| revision ceiling for insert, empty edit, insert_element, IME, Text undo and redo; Format undo and redo still work; exact last increment | `test_own_revision_ceiling_rejects_text_commands_and_keeps_state` |
| unreferenced canvas present after `load_json`, filtered by `to_json`, never purged | `test_own_load_keeps_unreferenced_canvases_and_save_filters_them` |
| inclusive span growth at end, undo and redo, via insert and IME | `test_own_inclusive_span_grows_at_end_only` |
| toggle keeps color, highlight and font size spans; align keeps indent, spacing, heading and background | `test_own_toggle_style_preserves_other_spans_and_attributes`, `test_own_set_block_align_preserves_other_block_fields` |

## Reproducing allocation failure

The format redo fixture transfers the undo stack into an exact-capacity
array. Otherwise the preceding undo leaves spare space and redo succeeds
without triggering the allocator. Load resets history, so the comparison
after a successful load checks the resulting state without requiring undo.

## Commands to run (repository root, foreground, keep logs under `.raven`)

```sh
mkdir -p .raven/rich-commands-ownership
odin check odin/rich_commands -no-entry-point -vet
odin test odin/rich_commands -debug -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-commands-ownership/debug-test
odin test odin/rich_commands -o:speed -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-commands-ownership/speed-test
odin test odin/rich_commands -o:speed -vet -disable-assert -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-commands-ownership/speed-noassert
```
