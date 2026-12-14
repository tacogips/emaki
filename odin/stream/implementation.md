# Stream implementation record

Package `emaki_stream` in `odin/stream`. Baseline: `.raven/emaki-baseline`
(`crates/emaki-core/src/stream.rs`, consumer `crates/emaki-gpui/src/kit/stream_composer.rs`).
Design: [design.md](design.md).

## Verification status: NOT RUN

Nothing below has been compiled, tested, proved or replayed. The shell denied every
`odin`, `quint`, `lean` and `raven` invocation (approval required, not granted in
this workflow), so only Read/Write/Edit were used. Every file was desk-checked
against the Odin, Quint and Lean APIs in this checkout, but the first real run
will probably surface compile errors. Treat all of it as unverified until the
commands in the last section pass. No logs exist under `.raven/stream-*.log`.

## Files (all under `odin/stream`)

| File | Contents |
| --- | --- |
| `stream.odin` | package `emaki_stream`: `Stream`, `Role`, `Mode`, `Entry_View`, `Error` (= `document.Error`), lifetime, queries, six transitions, consumer `stream_submit_text`, `stream_snapshot`, `stream_composer_to_document`. |
| `stream_test.odin`, `helpers_test.odin` | Rust units, 240-case oracle, byte matrix, malformed bytes, interleaving, navigation, 1500-step differential against a scan-based model, predicate fixtures, overflow via injected limits, aliasing, stable addresses and amortized cost, clone/equality, allocation-fault sweeps. |
| `proofs/Stream.lean` | model and theorems (below). |
| `stream.qnt` | bounded model, invariant `safe`, five `*_run` witnesses. |
| `replay/main.odin` | typed `Driver` replay of ITF traces against a real `Stream`. |
| `example/main.odin` | public-API walk-through matching the Rust consumer test. |

No edits outside `odin/stream`; `mise.toml` is untouched (the coordinator wires `test:stream`).

## Decisions

- **Types.** `usize` is `uint` (`#assert` on 64 bits), ids are `u64`. Edits and selections are
  `document.Edit` / `document.Selection`; `edit_is_wf` and `selection_clamp` are called directly.
  `Error` is `document.Error`.
- **Storage.** `table: []^Entry` (geometric growth, pointers only) of separately allocated
  entries, each with its own byte buffer (`data` slice = capacity, `n` = length). Entry addresses
  survive table growth. The composer is one buffer. Submit moves the composer buffer into the new
  entry and leaves the composer empty (no copy). Growth: double, at least 16 bytes / 8 slots,
  exact need if doubling would exceed the limit (`grow_capacity`).
- **Lookup.** Reachable histories are dense (`entries[i].id == i`), so append and finish compare the
  id with `count` and index directly, double-checking the stored id. `stream_is_well_formed` is Rust's
  predicate exactly (O(n) fast path when dense, otherwise the full pairwise scan).
- **Results.** Absence and ignored operations are `(false, .None)`; errors are `.Invalid_Utf8`
  (checked first, even for stale targets and rejected edits), `.Overflow`, `.Out_Of_Memory`. Every
  error leaves the state unchanged.
- **Atomicity.** Edit stages the new buffer before freeing the old one. Submit and start allocate the
  entry first, then grow the table, then commit with no fallible step left, so a failure leaves
  count, table, borrows and live allocations unchanged. Append copies old bytes and chunk into the
  new buffer before swapping; with spare capacity it uses `copy` (memmove).
- **Limits.** `max_bytes` and `max_entries` are `Stream` fields set to `max(int)` and
  `max(int)/8` by `stream_init`; tests lower them. `next_id == max(u64)` gives `.Overflow` before
  the increment.
- **Consumer semantics.** `stream_submit_text` skips empty text, replaces the whole draft with the
  text (cursor at its byte length), then submits; the two calls are separate commit points.
- **Mode.** `stream_set_mode` exists because Rust's `vim_mode` is a public field; transitions only
  set Normal (navigation).

## Proof scope (`proofs/Stream.lean`, unverified)

Model: lists of messages and bytes, `Nat` indices, scalar boundaries abstracted as a predicate
`bnd`. Rejected steps are the identity. Theorems: exact splice and clamped selection (`edit_comp`,
`edit_sel`), conservation (`edit_total`, `submit_total`, `start_total`, `finish_total`,
`nav_total`, `append_total` with the matching count), identity on ignored steps, dense indexing and
id bounds (`dense_snoc`, `dense_ids_lt`, `match_iff_index`, `no_match_beyond`, `lookup_beyond`,
`snoc_old`, `snoc_new`, `next_id_checked`), the reachable invariant over every operation list
(`run_inv`, `run_wf` giving Rust well-formedness), and role isolation (`append_user_isolated`,
`append_finalized`, `append_other`, `finish_idempotent`, `late_chunk_ignored`). Not in the proofs
and covered only by tests and review: UTF-8 validation, machine-integer conversions and overflow
checks, allocation failure atomicity, aliasing and lifetimes. Raven axiom audit has not been run.

**Concurrent edits.** While I worked, something else rewrote parts of `Stream.lean` (for example
`if_pos`/`if_neg` became `ite_eq_left`/`ite_eq_right`, and some of my edits were lost). I left those
changes in place. I do not believe `ite_eq_left`/`ite_eq_right` exist in core Lean; if
`lean prove` rejects them, `if_pos`/`if_neg` are the intended names. Similarly some of my own
`stream_test.odin` and `stream.odin` changes were reapplied by hand after that.

## Replay coverage

`stream.qnt` records `op`, the inputs `inp`, the post-state `st`, the pre-state witness `pre` and the
result `res` for each step. `replay/main.odin` dispatches only decoded inputs, takes its own deep-copy
of the pre-state from the implementation, and compares inputs, result and both full states (every
entry's id, role, flag and bytes, count, next_id, composer, directed selection, navigation option,
mode, well-formedness). Sampling coverage is 100 traces of 60 steps at seed 12345 once run (100
initial and 6,000 transition comparisons); that is sampled evidence, not a proof.

## Checks to run (from the repository root, foreground, log each under `.raven/stream-<check>.log`)

```sh
odin check odin/stream -no-entry-point
odin test odin/stream -out:.raven/stream-test
odin run odin/stream/example -out:.raven/stream-example
RAVEN_LEAN_SRC=odin/stream/proofs .raven/raven lean prove odin/stream/proofs/Stream.lean
quint typecheck odin/stream/stream.qnt
quint test odin/stream/stream.qnt --main stream --match '_run$'
odin check odin/stream/replay
RAVEN_RUNNER=odin/stream/replay .raven/raven quint test odin/stream/stream.qnt safe 100 60 12345
```

Expected example output: `(0, User, "hi", false)`, `(1, Assistant, "a", false)`,
`next_id=2 composer=""`.

## Known risks to check first

1. Compile errors in the Odin sources (never compiled), notably the test helper allocator and
   mixed `uint`/`u64`/`int` expressions in tests.
2. Lean lemma names (`List.getElem?_eq_some_iff`, `List.getElem?_range`, `List.nodup_range`,
   `ite_eq_left`) and `simp`/`omega` closing behavior.
3. Quint syntax in `stream.qnt` (record spreads, `.expect`, nested `if` in `transOk`), and that the
   `*_run` witnesses stay inside the model bounds.
4. `odin test` runs tests in parallel; the fault allocator keeps all state per test, so this should
   be safe.
