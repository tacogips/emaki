# Stream test evidence

Design: [design.md](design.md). Record: [implementation.md](implementation.md).
Target: package `emaki_stream`, Odin dev-2026-12, macOS.

## Status: nothing has been compiled or run

The shell refused every `odin`, `quint`, `lean` and `raven` command in this
stage ("This command requires approval", including `odin version`). No log
exists under `.raven/stream-*.log` for this package, and no check below has a
terminal exit status. **Treat every test as unverified until the commands at
the end have been run.** The review below is by reading only.

## What the test files contain

| File | Evidence |
| --- | --- |
| `stream_test.odin` | Rust units (empty submit, streams 0/1, late `b`, id 99, `猫` as id 2); 200-step xorshift from 0x12345678 against the scan model with the well-formed check after each step; the 240-case oracle from 0x0123456789abcdef in `runStream` row order; a byte matrix over every `from`/`to` pair from 0 to EOF+1 on four mixed texts (including combining marks and CRLF), six insertions and varied selections (interior, EOF, past EOF, `max(uint)`); the design `a漢😀b` example; 11 malformed byte strings, checked atomic, including the stale-target and rejected-edit order; interleaved streams, navigation, a 1,500-step random differential, predicate fixtures, injected overflow limits, `grow_capacity`, aliasing, address stability and append cost, clone and equality, document conversion, and allocation-failure sweeps for edit, edit-alias, submit, start, growing append and clone. |
| `stream_extra_test.odin` (added in this stage) | `test_differential_with_random_faults`: 1,200 steps, an armed random allocation failure on about a third of them. A failure must be `Out_Of_Memory` and leave the state equal to an unadvanced model; a success advances both. `test_submit_text_fault_commit_points`: fails each allocation of the consumer submit and checks that the two commit points leave the draft as old text (replacement failed) or new text (submit failed), with no history change, then succeeds on the third allocation. `test_id_edges`: the last representable successor via submit, `max(u64)` as append/finish/lookup target, `max(uint)` index, exhausted `next_id` rejecting submit/start/submit_text with the replaced draft kept. `test_snapshot_both_directions_independent`: mutate original then clone and the reverse, with separate streaming flags. |
| `helpers_test.odin` | The fault-injecting allocator (passes through to the runner's tracking allocator, so leaks and bad frees are reported there) and the model. The model restates Rust with linear scans and shares no code with the package. |

Everything is in the package, so tests reach private fields (`s.table`, `s.max_bytes`).

## Defects found by reading and fixed

1. `stream_test.odin` `test_aliasing_inputs` expected
   `"漢ba漢b"[0:0] + "漢b" + "漢b"`. That is runtime string concatenation, which Odin rejects at
   compile time. It also encoded the wrong intent. It is now the literal `"漢b漢b"`.
2. `test_stream_oracle_240` had a dead `asst` expression
   (`string([]string{...}[0])`). It is removed. The expected content is
   `chunk` if finished, else `chunk + scalar`.
3. `push_raw` in `helpers_test.odin` put fallible calls inside `assert`. They now run
   unconditionally and only the result is asserted.

No defect was found in `stream.odin` by hand-tracing the expectations above
through it. Traced paths:

- Allocation order and counts for submit and start: entry first, then table.
- `grow_capacity` limits, using the table in the `grow_capacity` test.
- Edit staging before release of the old composer.
- Self-append when the buffer is full.
- Clone unwinding on failure.

## Limitations

- The tests compare the package with a reference written by the same author
  from the same Rust reading. The Lean oracle in `stream_lasso.rs` was not
  executed, so the 240-case expected rows are an independent restatement.
- UTF-8 validity relies on `core:unicode/utf8` and is not proved.
- Allocation atomicity is covered by the sweeps above. Fault points are counted
  per allocation call, so a failure of a free is not simulated.
- `max_bytes` and `max_entries` limits are exercised only through injected
  small values. A real 2^63-byte overflow is not reached.
- Lookup uses dense indexing, so hand-built non-dense histories (such as the
  predicate fixtures and the `max(u64) - 1` entry in `test_id_edges`) are not
  reachable by id. This is the documented design choice.
- The Lean proofs, `stream.qnt`, the replay and the example are outside this
  stage's test changes and are also unrun. The replay count of 100 x 60 steps
  is sampled evidence, not proof.
- The implementer noted `ite_eq_left`/`ite_eq_right` in `Stream.lean`.
  If Lean rejects them, `if_pos`/`if_neg` are the intended names.

## Commands to run (from the repository root)

Capture each complete combined log with its exit status under
`.raven/stream-<check>.log`. The coordinator owns `mise run test`.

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

Likeliest first-run failures: mixed `uint`/`u64`/`int` expressions in the
tests, `expect_value` type inference on untyped constants, and the `fault_proc`
mode switch. After a green run, replace the status section above with the log
paths and exit codes.
