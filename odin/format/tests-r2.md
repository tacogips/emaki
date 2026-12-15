# Round 2 tests

The coordinator ran the native suite and Raven checks. Both builds passed
50 tests and 285 Rust reference cases. The external importer check passed.
Raven audited 196 Lean theorems and replayed the named traces, the diagnostic
regression and 100 generated traces. Quint reported no violation in 1,000
samples of up to 60 steps each.

## New tests in `format_test.odin` (22 -> 24 tests)

| Test | Asserts |
| --- | --- |
| `validator_temporary_allocation_is_one_exact_bit_store` | A recording allocator (`Size_Allocator`) sees **0** allocations for `1`, `"s"`, `null`, ` true `, empty, `bad`, `[]`, `{ }`, `[ \n\t\r]`, `[]x`. For `[1]`, `[[],[]]`, `{"a":{}}`, a mixed nested document (5), 8 and 9 nested arrays, a 17-element array, quoted openers and sibling arrays (peak depth, see below) it sees exactly **one** allocation of `ceil(frames/8)` bytes and zero resizes, and `frames_bytes_for` agrees. 100,000 `[` (invalid, deep) allocates once, 12,500 bytes, and fails at the right input. Leaks are caught by the runner's memory tracking. |
| `frames_stack_mixes_objects_and_arrays_across_byte_boundaries` | 20 alternating `{"k":` / `[` containers (crossing two bit-store byte boundaries) validate; then each of the 20 closers in turn is swapped for the wrong kind and must fail at exactly that byte offset. Covers `frames_push` bit set and clear and `frames_top_is_object`. |

## Changed existing tests

* `json_stack_growth_failures_are_reported`: comment fixed, and `failures >= 2` tightened
  to `== 2` (frame store, then output; there is no growth resize any more).
* `indep_nonempty_success_uses_one_buffer`, `indep_error_result_is_a_zero_owner`: comments only
  (counts unchanged: `{}`/`[ ]` one call, `[1]` two, `[1,]` one).
* `indep_differential_line_modes`, `indep_differential_json_generated`,
  `indep_differential_json_on_arbitrary_text`: `free_all(context.temp_allocator)` at the start
  of every round (review Low 3).

## Package-boundary check

`oracle/visibility_check.sh` (see `implementation-r2.md`). It is a script, not an
`odin test`, because the property is about a different package failing to compile.
Expected: `visibility_check: ok`, exit 0.

## Hand-derived counts to double-check if a test fails

`max_frames` is the peak number of simultaneously open nonempty containers (the
coordinator's string-aware version, which supersedes my first opener count; the test
file on disk now also asserts `max_frames` directly and has extra cases).

* `{"a":[1,{"b":[[],[[]]]}],"c":"x"}`: peak 5 (`{ [ { [ [`), the `[]` pairs push nothing.
* `[1,2,...,17]` and `[[1],[2],...,[9]]`: 1 and 2 (siblings do not add up).
* `["[[[["]` is 1: brackets inside strings are skipped.
* 100,000 `[`: peak 100,000 (the last is followed by end of text), 12,500 bytes.

## Assumptions that could make a correct implementation fail

1. `make([]u8, n, allocator)` issues exactly one `Alloc`/`Alloc_Non_Zeroed` request of `n` bytes
   to the allocator and `delete` issues only a free. If the toolchain rounds sizes, adjust the
   `sizes[0]` expectations.
2. The first `d` result in the scalar loop is intentionally unused beyond `_ = d`.
3. `Size_Allocator` records at most 16 requests; the tests expect at most one.
4. `visibility_check.sh` assumes `odin check` prints the offending source line (so the name
   appears in stderr) and that a relative import `../../../odin/format` resolves from
   `.raven/format-visibility.XXXXXXXX/<probe>/`. The passing control probe protects against a
   wrong path: if the control fails, the script reports it and the negative results are moot.

## Not covered

Everything listed in `tests.md` "Not covered" still applies. In addition, Markdown
whole-document idempotence is deliberately not tested (it is false in general; see
`implementation-r2.md`).
