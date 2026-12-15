# Protocol tests

The coordinator ran `mise run test:protocol` with all 35 tests passing
in debug and optimized builds. The fault sweep retains caller-owned
command buffers through both passes. The independent Rust comparison
covers 130 snapshots including ten engine resets.

`mise run verify:protocol` checks the headless consumer and rejects
mutations of the issued ID and patch groups on both paths. The dependency
check excludes Gekko. On macOS `otool -L` showed only libSystem for the
consumer.

## Commands to run (from the checkout root)

```sh
mkdir -p .raven
odin test odin/protocol -debug -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/protocol-debug
odin test odin/protocol -o:speed -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/protocol-speed
```

The remaining consumer, Lean, Quint and replay commands are in
`implementation.md` under "Checks to run". Scratch space for a run is
`$HOME/.builds/odin/emaki/tmp` (never the home root); outputs belong in
`.raven`.

## What the suites check

| File | Layer | Independence from the code under test |
|---|---|---|
| `codec_test.odin` | Literal canonical bytes for all 20 tags, every strict prefix, trailing byte, header flips, nested-tag and flag refusals, invalid UTF-8, exact bounds, oversize before scan, codec allocation failures | Bytes are written by hand from the design table, not from `encode`. |
| `engine_test.odin` | Six reference scenarios, identity, history, selection, canvas, lasso, aliasing, 500-step seeded direct-vs-coded corpus, allocation sweeps against a control engine | Expected groups are recomputed by `helpers_test.odin` from field-by-field projection diffs. |
| `oracle_test.odin` (new) | Oracles, boundaries, allocation, integration (below) | Oracles use plain arrays and strings and never call protocol logic. |

### New in `oracle_test.odin`

* `test_ascii_text_oracle_agrees_with_both_paths`: 400 random ASCII commands
  (insert including NUL, backslash, newline and `EMP`; set-selection with
  clamping; delete in both directions). A hand-written model of text,
  directed selection and revision predicts text, selection, revision and
  whether the Document group is in the patch. Empty cuts must not advance the
  revision. Each step also goes through the direct/coded harness.
* `test_canvas_and_stream_oracle`: 300 random canvas add/delete and stream
  start/append/finish steps against a model of live shape IDs, next IDs, row
  order, content and streaming flags. Checks issued IDs, empty patches for
  stale IDs, absent deletes and appends to finished rows.
* `test_binary_delimiters_and_unicode_through_every_text_command`: frame
  magic, CR/LF, NUL, backslashes, U+FFFC, ZWJ, combining mark, non-BMP and
  U+10FFFF through document, composer, stream and image/custom media. Then
  `Set_Selection` at every byte offset including inside multibyte scalars.
* `test_extreme_scalars_agree`: `i64`, `u64`, `uint` and `i32` extremes for
  scroll, selection, element anchor, video seek, canvas coordinates and IDs,
  and navigation. All must succeed identically on both paths (a miss is not an
  error).
* `test_maximum_lasso_and_string_round_trip`: 4,096 points and 4,096 mixed
  targets (exact byte count, `decode(encode(c)) = c`, `encode(decode(b)) = b`),
  a 262,144-byte string, and the same frame with a larger length refused as
  `Limit_Exceeded`.
* `test_bit_flip_strictness`: every single-bit flip of every fixture is
  refused, or decodes to a command whose canonical encoding equals the mutated
  bytes (no alternate spellings).
* `test_allocation_failure_sweep_media_and_lasso`: the existing `sweep` over a
  new 22-command list covering all three media kinds, `max(uint)` anchor,
  seek, lasso hit/miss/missing-block, undo/redo, canvas, stream and composer.
  Each allocation site is failed in turn on the direct and the coded path;
  failure must preserve F and a retry must match a control engine. The
  fault allocator also checks that nothing leaks.
* `test_session_run_encoded_equals_run_direct`: integration through the public
  sequence runners. 200 random commands, the successful subset is encoded and
  run by `run_encoded` on one engine and by `run_direct` on another. Per-step
  results and the final projection must be equal.

## Limitations

* The ASCII oracle does not model undo/redo, rich elements or Unicode
  clamping; those rest on the hand-written scenarios in `engine_test.odin`
  and the Lean/Quint models. The canvas oracle does not predict canvas
  undo/redo contents.
* Lasso results are compared direct vs coded and against the control engine,
  but no independent geometric oracle is written. The Quint model does not
  cover lasso.
* Not covered: maximum-value offsets for commands other than those listed
  above, byte-budget history eviction (only the 1,000-entry cap is
  exercised), and a regression trace under `tests/` (no failing trace exists).
* No legal command reaches the 1 MiB frame bound; it is exercised only with
  oversized garbage.

## If a check fails

Fix in scope (`odin/protocol` only). Likely first touch-ups are listed in
`implementation.md`. Any new failing Quint trace should be minimized and
checked in under `tests/` as a regression.
