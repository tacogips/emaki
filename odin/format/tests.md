# Format tests: coverage, results and limitations

## Verification

The second round passed 50 native tests with memory tracking and `-vet`
in both builds. The CLI checks and package visibility checks passed. See
[implementation.md](implementation.md) for the Rust comparison and model
results and [tests-r2.md](tests-r2.md) for the new allocation checks.

## Commands (from the checkout root)

Run in this order and keep each complete log and exit status under `.raven`.

```sh
mise exec -- odin test odin/format -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/format-tests
mise exec -- odin test odin/format -o:speed -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/format-speed
mise exec -- odin build odin/format/oracle -vet -out:.raven/format-oracle
sh odin/format/oracle/check.sh
mise exec -- python .agents/skills/odin-package-design/scripts/deps.py odin/format/oracle --require odin/format --forbid vendor/gekko
```

The proof, model and replay commands are unchanged from `design.md` and `implementation.md`. The
coordinator's Rust differential is `tests/format_oracle/check.py` (modes `reference`, `none`, `speed`)
and is not duplicated here.

To run a single new test while iterating:
`odin test odin/format -vet -define:ODIN_TEST_NAMES=emaki_format.indep_differential_json_generated -out:.raven/format-one`.

## New files

| File | Role |
| --- | --- |
| `format_independent_test.odin` | independent reference model, generators, differential, boundary, allocation and integration tests |
| `oracle/check.sh` | CLI integration checks (exit status, raw stdout and stderr compared separately) |

`format_test.odin` was unchanged in round 1 (round 2 edits it, see `tests-r2.md`). All new test procs
are prefixed `indep_`, and helper names do not collide with it (the new file reuses `Fail_Allocator`,
`run_format`, `expect_fmt` and `ALL_LANGS`). Both test files carry `#+private` from round 2.

## Independence

The production code is byte-oriented, runs two passes into a sink and uses an explicit bit stack for
strict JSON (a growing byte stack in round 1). The reference model in the test file shares none of that:

* `strings.Builder` output, `strings.split` / `strings.trim_right` for lines and trimming.
* Unicode `White_Space` as an explicit range table, with rune-wise trimming.
* Rune-wise string copying in JSON layout, as Rust does (production copies bytes).
* A **recursive-descent** strict validator mirroring the Rust `JsonValidator` (production is an
  iterative state machine). It only runs on small generated inputs, so its recursion is bounded.
* UTF-8 validity and offsets from `core:unicode/utf8` (`valid_string`, `decode_rune_in_string`).

The reference is itself checked against a table of 55 hand-derived JSON error offsets
(`indep_reference_validator_matches_hand_derived_offsets`), and the same table is run against
production, so a shared misreading of Rust would show up as a disagreement with a hand-derived number.

## Coverage

**Differential** (fixed seeds, reproducible, failing input printed with `%q`):

* `indep_differential_line_modes`: 2500 random texts × plain, Rust, Markdown and TypeScript, both entry
  points. CR, CRLF, bare CR, blank runs, Unicode edge spaces, NUL, quotes, comments and brackets are
  in the fragment pool. Also checks output is valid UTF-8, non-whitespace content is preserved in order,
  and plain text is idempotent.
* `indep_differential_json_generated`: 1200 generated JSON texts (some with form feeds), each plus three
  random byte mutations (delete, replace, truncate, insert, append, which can also produce malformed
  UTF-8). For each: UTF-8 verdict and offset, strict accept or reject with offset, checked and
  unchecked output against the reference. For accepted documents also: the output revalidates, a
  second pass is identical, and erasing layout whitespace gives the same token bytes as the input.
* `indep_differential_json_on_arbitrary_text`: 2500 non-JSON texts through the JSON paths. This hits
  unchecked layout, the fallback and rejection.

**Boundary:**

* `indep_white_space_set_matches_property_table_for_every_rune`: all 1,114,112 code points.
* `indep_utf8_matches_stdlib_on_boundary_bytes`: every sequence of 1 to 4 bytes over 26 boundary bytes
  (about 480k strings) against `utf8.valid_string` and the stdlib decoder's first error offset.
* `indep_trim_unicode_matches_reference_on_edges`: U+0085, U+200B, U+FEFF, U+180E, VT, FF and others.
* `indep_code_indent_crosses_space_chunk_boundaries`: indentation of 0 to 400 spaces around the 64-byte
  writer chunk. `indep_code_very_deep_level_is_exact`: 100,000 open brackets, exact output length.
* `indep_code_scanner_heuristics_hand_derived`: escaped quote in single quotes, unmatched quote, `//`
  in quotes, lone slash, comment rows, Rust lifetimes (kept as the Rust heuristic), leading-closer
  accounting, saturation.
* `indep_markdown_and_plain_line_shapes`, `indep_json_string_contents_and_nesting`,
  `indep_json_unchecked_layout_hand_derived` (including strict rejection of each unchecked case),
  `indep_utf8_is_checked_before_syntax_in_every_mode`,
  `indep_out_of_range_language_behaves_as_plain_text`,
  `indep_scale_many_rows_stay_linear_and_exact` (50,000 rows).

**Allocation and ownership:**

* `indep_allocation_sweep_is_leak_free_for_every_mode`: fails the n-th allocation for every language ×
  both entry points × six inputs over a tracking allocator. Every failure must give
  `Out_Of_Memory`, offset 0, an empty output and an **empty allocation map** (rollback leaves no leak or
  bad free). The first attempt that passes every allocation must equal the unfailed result.
* `indep_nonempty_success_uses_one_buffer`: exact allocation counts. Non-JSON and unchecked JSON
  (including fallback) make exactly one allocation. Checked JSON makes one with no container frames and
  two for `[1]`. Empty output makes none.
* `indep_sink_append_failure_commits_nothing`: a refused append leaves `total` and `buf` unchanged and the
  failure is sticky.
* `indep_borrowed_previous_output_survives_every_failure`: the previous output is the borrowed input
  while allocation `0..5` fails, for every language. It is byte-identical afterward and retry succeeds.
* `indep_output_is_released_through_its_own_allocator`, `indep_error_result_is_a_zero_owner`.

**Integration:**

* `indep_filename_dispatch_drives_formatting`: `highlight.language_from_filename` into the formatter.
* `indep_every_language_id_is_dispatched`: iterates the whole `Language_Id` enum against the model.
* `oracle/check.sh`: all five modes, NUL and non-ASCII bytes, empty input, byte (not character) offsets,
  malformed UTF-8 offset protocol in JSON mode and exit 1 elsewhere, bad argv, chunked stdin
  (`sleep` between writes), 300 KB single line (larger than the 64 KiB read chunk), 20,000 rows,
  100,000 nested `[` without recursion, closed stdout and closed stdin. Exact stderr bytes are
  compared with `cmp`.

## Assumptions that could make a correct implementation fail a test

1. `indep_nonempty_success_uses_one_buffer` assumes `make([dynamic]u8, 0, 0, a)` does not call the
   allocator and `make([dynamic]u8, 0, n, a)` and `make([]u8, n, a)` each make exactly one allocator
   call (round 2 replaced the frame stack's first `append` with the sized `make`). If the
   toolchain differs, adjust the counts. The leak sweep does not depend on this.
2. `indep_error_result_is_a_zero_owner` asserts exactly one allocator call for `[1,]` checked (the
   validator's frame bit store), from the same assumption.
3. `indep_trim_unicode_matches_reference_on_edges` and the full-range whitespace test treat U+180E and
   U+200B as non-whitespace, following the current Unicode `White_Space` property and Rust.
4. `oracle/check.sh` is POSIX `sh`, uses `printf` octal escapes, `head -c`, `tr`, `awk` and `sleep 0.2`,
   and assumes macOS. Closing stdout (`>&-`) must make the oracle's `write` fail with `EBADF`.
5. Allocation sweeps rely on `fail_proc` in `format_test.odin` counting `Alloc`, `Alloc_Non_Zeroed`,
   `Resize` and `Resize_Non_Zeroed`.

## Not covered

* Rust differential comparison (coordinator, `tests/format_oracle`). The Lean proofs, Quint model and
  ITF replay are covered by `implementation.md`, not here.
* Real `Overflow` through the public API, which needs more than 8 EiB of output. It is covered only
  through `Sink` (`sink_overflow_is_checked` in `format_test.odin`).
* Failure of the final `write` after a partial prefix, and `EINTR` retries in the oracle.
* No performance bounds are asserted. `-o:speed` only re-runs the same tests. The quadratic output of
  deeply nested valid JSON is exercised at depth 1500 (`format_test.odin`), not at scale.
* Concurrent callers sharing an allocator.
