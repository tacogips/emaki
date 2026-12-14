# rich_codec test report

Scope: `odin/rich_codec` only. Contract: `design.md`. Implementation notes:
`implementation.md`.

## Status: nothing was executed

The shell in this stage refuses `odin`, `lean`, `quint`, `mise`, `.raven/raven`
and every compound command ("requires approval"). Only Read, Write, Edit and
simple read-only commands (`grep`, `wc`, `ls`) ran. **No Odin compile, test
run, Lean proof, Quint check or replay has been executed, and no pass is
claimed.** Neither `codec_test.odin` (implementer) nor `independent_test.odin`
(this stage) has ever been compiled. Both are the same package as production,
so one compile error in either blocks every test. Run the compile first.

Everything below marked "checked by hand" is a static argument, not a result.

## What was done

1. Read `design.md`, all production files, both test files, `proofs/Codec.lean`,
   `codec.qnt` and `replay/main.odin`. Checked the production code against the
   frozen `../rich` and `../drawing` signatures (the drawing implementation now
   exists): `store_restore`, `canvas_restore` (returns `err, duplicate_id`),
   `canvas_destroy`, `shapes`, `next_shape_id`, `Canvas_Doc`, `Shape_Kind`,
   `Rich_Span`, `Block_Entry`, `Rich_Element` and the Quint driver struct.
   All match.
2. Re-derived by hand, and found correct, the expectations that the
   implementer flagged as most likely wrong:
   * the 39-digit `340282350000000000000000000000000000000` and the 44- and
     37-zero subnormal spellings (verified with `grep -E` patterns such as
     `"0\.0{44}1"`, all matched);
   * every syntax offset in `json_syntax_errors_have_exact_messages_and_offsets`,
     the depth offset `11 + 127`, the value-budget offset `1_999_999`, and the
     `ALL_DOC` metric values;
   * binary32 extremes: ties to even at 2^24, the half-subnormal boundary
     (`7.006492321624085e-46` vs `…854e-46`), max finite and the overflow
     midpoint.
3. Traced the algorithms for defects: scanner progress and first-failure
   order, `unescape` two-pass sizing, bignum capacity (about 3,540 + 25 + 150
   bits against the 4,096 limit), the Burger-Dybvig interval setup (including
   the power-of-two asymmetric case and the minimum normal), identity ordering
   against pending row errors, and every cleanup path of decode and encode.
   **No production defect was found, so no production file was changed.**
4. Two small in-scope fixes to unverified artefacts:
   * `codec.qnt`: removed the trailing comma in the `SOURCES` `Set(...)`
     literal, which Quint's argument grammar may reject.
   * `proofs/Codec.lean`: `lookup_append_last` and `lookup_append_other` now
     destructure the pair (`cases p with | mk k1 v1`) before `simp [lookup]`,
     because the equation lemma has a pair pattern.
5. Added `independent_test.odin` (below).

## New tests (`independent_test.odin`, prefix `ind_`)

| Test | Independent evidence |
|---|---|
| `ind_parse_agrees_with_core_strconv` | 20,000 random 9-digit decimals, exponents -45..28, both signs: `parse_f32_bits` vs `f32(strconv.parse_f64)`. Differential against a separate implementation. Nine digits keep the f64 intermediate from double rounding |
| `ind_print_round_trips_through_core_strconv` | 20,000 random finite bit patterns: printed text reads back through `strconv` to the same bits, has no exponent, and no trailing fractional zero |
| `ind_known_shortest_spellings` | Hand-derived spellings including 2^25 (asymmetric interval), exact ties, 123456789 → 123456790, 1e21, max finite |
| `ind_generated_documents_round_trip_bit_exactly` | 150 generated documents: all four media, all six shape tags, optional fields, random f32 bits, full-range u64. Encode → decode → structural comparison by float bits → re-encode byte stable |
| `ind_syntax_boundaries_and_byte_offsets` | `+1`, `.5`, `NaN`, `Infinity`, `-Infinity`, comments, case, concatenated literals, malformed numbers, form feed and NBSP as whitespace, byte (not character) offsets after multibyte text, surrogate and hex failures |
| `ind_every_truncated_prefix_is_rejected_within_bounds` | Every proper prefix of two fixtures is `.Syntax` or `.Invalid_Utf8` with an offset ≤ the prefix length and a zero destination |
| `ind_escaped_spellings_select_keys_and_tags` | `"format"` is the key `format`; last occurrence wins in either spelling; near-miss keys; escaped tag values |
| `ind_surrogate_pairs_decode_to_the_exact_scalar` | U+10000, U+1F600 (both hex cases), U+10FFFF, U+D7FF, U+E000 |
| `ind_unsigned_conversion_failures_use_the_flavor_of_their_record` | Canvas flavor `expected unsigned integer` vs rich flavor `invalid number` for 2^64, `-0`, `1e2`, fractions |
| `ind_whitespace_between_tokens_is_insignificant` | All four whitespace bytes inserted around every structural token of the large fixtures |
| `ind_many_block_rows_keep_the_last_row_per_line` | 300 rows over 5 lines, expected computed independently |
| `ind_many_elements_keep_order_and_find_the_earliest_identity_error` | 1,000 unsorted IDs; duplicate before a later bad row; M before a later duplicate |
| `ind_object_keys_count_toward_the_value_budget` | 499,999 members accepted (999,999 tokens), 500,000 refused at the last value offset 2,999,999 |
| `ind_large_escaped_text_round_trips` | 1 MiB of quotes, newlines and letters |
| `ind_failed_decode_and_encode_leak_nothing` | Allocation sweep over a tracking allocator: after every failure and success the tracked heap is empty and no bad free occurred |
| `ind_replacement_releases_old_storage_with_its_own_allocator` | Two tracking allocators: replacement frees through the owner's allocator, failures leave both heaps alone, encode leaves exactly one block |
| `ind_live_store_export_reproduces_the_document` | decode → `restore_store` → export `rich.spans/blocks/elements` → byte equal to the original; store exports after the envelope is destroyed |
| `ind_single_byte_mutations_never_break_invariants` | Each byte of two fixtures replaced by 9 hostile values: reject with in-bounds offset and zero destination, or accept and re-encode stably |

Design acceptance rows covered by the combined suites: `lifecycle_run`,
`invalid_run`, `restore_run` and `failure_run` equivalents (in
`codec_test.odin`), the Rust `persist_round_trip_rich_and_canvas` fixture,
all-record variants, both JSON baseline tests, parser and schema diagnostics,
identity and width boundaries, binary32 boundaries, resource and ownership
rows. Seeds are fixed (`ind_next` xorshift constants), so runs are
reproducible.

## Not covered or not independent

* **Rust byte parity.** `core:strconv` is the only independent decimal oracle
  here. Printing is checked for round trip and plain notation, but the
  shortest-digit choice on ties and all Rust `Display` spellings are only
  checked against hand-derived fixtures. The coordinator's differential run
  against the baseline Rust files is the real check. Record any spelling
  discrepancy as a fixture.
* The 60 MiB export test, the 1,000,000-token tests (two of them build about
  40 MiB of tokens) and the 64 MiB input test are slow in debug builds and
  memory heavy. Use `-define:ODIN_TEST_THREADS=1` if parallel memory is a
  problem.
* Allocation failure is injected only through `Fail_State`. Sweeps cover decode
  of `CANON` and `ALL_DOC` and encode of `ALL_DOC`, but not the late nested
  canvas label or the poster allocation individually: those are reached by
  index inside `ALL_DOC`.
* The Lean file proves only what its header lists. Bignum arithmetic, shortest
  printing, string escaping, scanner progress and sort-based detection are
  unproved. `Codec.lean` and `codec.qnt` were read, never parsed.
* `replay/main.odin` matches the `Driver` signatures of `vendor/raven/quint-odin`
  by inspection only.

## What will most likely fail first (check in this order)

1. Compile errors in either test file or production (never compiled). The
   likeliest spots are `core:mem` tracking-allocator field names, the
   `fmt.sbprintf` `{{`/`}}` escapes in format strings, `defer for` in
   `ind_generated_documents_round_trip_bit_exactly`, and `-vet` shadowing.
2. A float oracle mismatch in `ind_parse_agrees_with_core_strconv`. If it
   fails, compare the printed lexeme with a known-correct third source before
   touching `number.odin`: the oracle goes through an f64.
3. `-vet` complaints about unused names in the new file.
4. `Codec.lean` tactic failures (`omega` on the iff in `parseStep_guard`; the
   `simp [valueFrom, List.foldl, ha.1]` step in `parseDigits_sound`) and Quint
   syntax in `transOk`.

## Commands (from the repository root, foreground, logs under `.raven`)

```sh
.raven/raven lean prove odin/rich_codec/proofs/Codec.lean
.raven/raven quint check odin/rich_codec/codec.qnt
odin test odin/rich_codec -debug -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-codec-debug
odin test odin/rich_codec -o:speed -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-codec-speed
traces=$(mktemp -d .raven/rich-codec.XXXXXXXX)
quint test odin/rich_codec/codec.qnt --match '_run$' --backend typescript --seed=12345 --out-itf "$traces/{test}.itf.json"
odin build odin/rich_codec/replay -debug -vet -out:.raven/rich-codec-replay-debug
.raven/rich-codec-replay-debug "$traces"/*_run.itf.json
RAVEN_RUNNER=odin/rich_codec/replay .raven/raven quint test odin/rich_codec/codec.qnt safe 100 60 12345
```

Run a single test with `-define:ODIN_TEST_NAMES=rich_codec.ind_known_shortest_spellings`.
Record each command, seed, full log path and terminal exit status. A missing
log or nonzero status is not a pass.
