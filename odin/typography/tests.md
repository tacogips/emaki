# Typography test status

Scope: `odin/typography` only. Baseline Rust: `6937479572a8e8fa83aecd514469fa73a44d409d:crates/emaki-core/src/typography.rs`.

## Round 2 note

Round 2 added `zero_allocator_is_an_allocation_failure`, an invalid-UTF-8 case
after a paragraph break (variant 4), a corrected "one closer short" isolate
assertion and the Rune attribution header (23 tests expected), plus guards in
`alloc_bytes`/`parser_grow`/`parser_flush` and the extended
`proofs/Typography.lean`. None of it was executed: the shell refused every
toolchain command. Round 1 results are in review.md. Run
`mise run test:typography`.

## Round 1 result: NOT VERIFIED at that time. No check had been run.

The test step's shell refused `odin version`, `mise exec -- odin test ...` and
every compound command that invokes them ("requires approval"). No test, vet
build, speed build, proof check or oracle run has executed, and no log exists
for them. Anything below that sounds like a pass is a static reading only.
A missing log is not a pass.

| Gate | Status | Log |
|---|---|---|
| `odin test -vet` (default opt) | not run | `.raven/typography-vet.log` (not produced) |
| `odin test -vet -o:speed` | not run | `.raven/typography-speed.log` (not produced) |
| Lean proof `Typography.lean` | not run | `.raven/typography-proof.log` (not produced) |
| `tests/typography_oracle/check.py` | not run (coordinator) | none |
| `mise run test` | not run (coordinator) | `.raven/typography-suite.log` (not produced) |

## Commands to run, from the repo root

```sh
mkdir -p .raven
mise exec -- odin test odin/typography -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/typography-tests > .raven/typography-vet.log 2>&1; echo "exit=$?"
mise exec -- odin test odin/typography -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/typography-speed > .raven/typography-speed.log 2>&1; echo "exit=$?"
mise exec -- .raven/raven lean prove odin/typography/proofs/Typography.lean > .raven/typography-proof.log 2>&1; echo "exit=$?"
python3 tests/typography_oracle/check.py
mise run test > .raven/typography-suite.log 2>&1
```

Judge each by exit status and a complete log. Fix failures in `odin/typography`
(or the test file) only.

## Test inventory (`typography_test.odin`, unchanged by this step)

- Four original Rust tests, ported by name.
- Values: default scale table, zero defaults, builders do not mutate inputs.
- Roles and slots: `family_for_role` per role, `family_list_for_slot` with nil, empty and populated overrides.
- Float: clamp edges, ±0, NaN, infinities, subnormals, bit-exact comparison.
- Families: quote rules, edge trimming, Rust lowercase dedup, ownership independent of the source.
- Direction: interval endpoints, isolates, separators.
- Collapse: range boundaries, mark blocks, owned entry point, exhaustive short alphabet.
- Invalid UTF-8: every raw API.
- Allocation injection: every ordinal for parser and collapse, `grow_capacity` guard near `max(int)`.
- Progress: deterministic sweeps, nested isolates.

I added no new Odin tests in this step. Tests I could not execute are not worth
growing, since a compile error in new code would be undetectable here.

## Static review findings (no execution)

- Implementation matches the `design.md` rules I checked: strict decoder ranges (E0/ED/F0/F4 bounds), the direction rule order, the collapse pending/last-base logic, and the canonical predicate's leading-space-plus-mark case.
- Exit paths in `parse_font_family_list` release scratch, keys and names. The success path frees scratch and keys and keeps the names. `collapse_whitespace_owned` allocates the replacement before freeing the old string.
- I found no concrete compile error by reading. Remaining risks are those the implementer listed: `-vet` complaints in tests, implicit literals passed as `[]string`, and Lean `simp` steps in `go_filter`, `go_enc` and `scan_skip`.
- `tables.odin` is compared byte for byte with generated Rust output by `check.py`. Unicode version and the Cased/Case_Ignorable tables are therefore checked only when that runs.

## Limitations

- No Rust differential result exists. Seed, case counts and mismatches are unrecorded.
- The proof file is unchecked. The canonical-predicate iff, full idempotence and independent-projection equivalence are not proved and rely on tests and the oracle.
- Allocation tests use a custom allocator and do not cover real OOM.
