# diagram_io test status

## Status: NOT RUN

In this session the shell refused to run `odin`, `mise exec` and `cargo` without approval,
and approval was not given. **No test, proof or differential check was executed.** Nothing
below is a pass claim. The previous implement step also never compiled the package.

## Existing coverage (jsonl_test.odin, oracle_*_test.odin, Jsonl.lean)

Rust regressions, line and error precedence, duplicate keys, number and float spelling,
escapes, defaults and scene fill, unknown records, the 127/128 depth limit, unwritable
documents, edit/undo/redo/save/reload, duplicate-ID clone versus session rejection, and
allocation fault sweeps on the parse, serialize and error paths. The Rust oracle table is
hand-derived until regenerated (see commands).

## Added in this step: boundary_test.odin (uncompiled)

- Empty and blank-only input: Record error, line 0.
- BOM, trailing junk, comments: Syntax at line 1. Non-object: Record at line 1.
- Invalid UTF-8 and an encoded surrogate are rejected.
- Lone, reversed, truncated and mismatched surrogate escapes and bad escapes are rejected.
  A valid pair is written back as raw UTF-8, and `\/` becomes `/`.
- CRLF input gives the same bytes as LF input.
- A raw TAB in a string is rejected. Controls re-escape to `\u0000`, `\u001f`, `\n`, `\r`, `\t`.
  The output ends in LF.
- Input is overwritten after parse and the result is unaffected. Destroy is idempotent.
- A tracking allocator shows zero live allocations and bad frees after success and failure.

Assumptions to check at first compile: `contains` and `cat` come from `jsonl_test.odin`
(same package). `Tracking_Allocator.allocation_map` and `bad_free_array` are core:mem names
for this Odin version. The Status values for rejected strings are asserted only where
design.md fixes them.

## Not covered

- No new differential cases beyond the existing table. Regeneration is pending.
- Huge-count overflow paths are tested only through the existing checked-helper test.
- Exponent spelling (`e+N` or `eN`) is unresolved until the oracle is regenerated.

## Commands (repo root, foreground, keep logs)

```
mise exec -- odin test odin/diagram_io -vet -out:.raven/diagram-io-tests 2>&1 | tee .raven/diagram-io-test1.log
.raven/raven lean prove odin/diagram_io/Jsonl.lean 2>&1 | tee .raven/diagram-io-lean.log
cd .raven/diagram-io-oracle && cargo run --offline -- corpus > ../../odin/diagram_io/oracle_cases_test.odin
mise exec -- odin test odin/diagram_io -vet -out:.raven/diagram-io-tests 2>&1 | tee .raven/diagram-io-test2.log
mise run test
```

The `cargo` step overwrites `oracle_cases_test.odin`. Expected first-run fixes are compile
errors, `-vet` complaints and Lean tactic errors in the unverified port.

## Round 2 (test node) — status: NOT COMPILED, NOT RUN

`mise exec -- odin ...` needs approval, and none was available in this session. No check, test, Lean or parity command ran. No pass is claimed.

Static checks done by reading the source:
- Exponent-error columns in `jsonl_test.odin` (`1e` 7, `0e-` 8, `1e}` 8, `1e+}` 9, `0e-}` 9) match `parse_exponent` and `p_peek_err` in `value.odin`. EOF clamps the column to `len(src)`. A non-digit byte gives `idx + 1`. They are not yet confirmed against the Rust oracle.
- Round 2 tests added: `serialize_member_presize_fault_sweep` (`regression_test.odin`), invalid-UTF-8 duplicate key, float-format cases, exponent cases.

Still open:
- The oracle diff (`.raven/diagram-io-oracle`) and a regenerated `oracle_cases_test.odin`.
- The `Capacity` mapping, enum-index bounds checks and the stale `oracle_cases_test.odin` header remain non-blocking and untouched.

Run from the repo root, in order, and keep the logs:
```
mise exec -- odin check odin/diagram_io -no-entry-point -vet
mise exec -- odin test odin/diagram_io -vet -out:.raven/diagram-io-tests
mise run test:diagram-io
mise run parity:diagram-jsonl
```
