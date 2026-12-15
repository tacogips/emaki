# Protocol tests

## Verification record

The native suite passed 42 tests in each of the debug and optimized builds.
The Rust comparison matched 130 snapshots and 120 independently encoded
EMP/1 frames and rejected every truncated prefix.

`mise run verify:protocol` ran the headless consumer, audited 164 Lean
theorems and replayed ten directed traces and 100 generated traces with no
leaks or bad frees. The directed runs observed effects for all 20 tags.
The generated replay observed effects for 19 tags and missed scroll
changes. The directed scroll test covers that case. The separate Rust
Quint simulation found no violation in 1,000 samples.

After the clean replay passes, each negative control must exit 1 with a
state mismatch. The ID and group checks require both engine paths to differ.
The scroll and lasso controls require exactly one differing input field on
the matching action. Reproduce with `mise run test:protocol` followed by
`mise run verify:protocol`.

## What the suites check

| File | Layer | Independence from the code under test |
|---|---|---|
| `codec_test.odin` | Literal canonical bytes for all 20 tags, every strict prefix, trailing byte, header flips, nested-tag and flag refusals, invalid UTF-8, exact bounds, oversize before scan, codec allocation failures | Bytes are written by hand from the design table, not from `encode`. |
| `engine_test.odin` | Six reference scenarios, identity, history, selection, canvas, lasso, aliasing, scroll against `editor.Engine`, 500-step seeded direct-vs-coded corpus, allocation sweeps against a control engine | Expected groups are recomputed by `helpers_test.odin` from field-by-field projection diffs. |
| `oracle_test.odin` | Oracles, boundaries, allocation, integration | Oracles use plain arrays and strings and never call protocol logic. |
| `matrix_test.odin` (round 2) | Identity exhaustion in all domains, scroll patches, media edge cases, live aliasing, lasso crop, allocation-free refusal | Hand-written expectations plus the harness (direct and coded engines, independently derived patch). |

### `oracle_test.odin`

* `test_ascii_text_oracle_agrees_with_both_paths`: 400 random ASCII commands
  against a hand-written model of text, directed selection and revision.
* `test_canvas_and_stream_oracle`: 300 random canvas and stream steps against a
  model of live shape IDs, next IDs, row order, content and streaming flags.
  Round 2 fixed a dead branch: empty `Append_Stream` chunks are now actually
  sent (expected result: empty patch, no change).
* `test_binary_delimiters_and_unicode_through_every_text_command`: frame magic,
  CR/LF, NUL, backslashes, U+FFFC, ZWJ, combining mark, non-BMP and U+10FFFF
  through document, composer, stream and image, custom **and video** media
  (`src` and `poster`).
* `test_extreme_scalars_agree`, `test_maximum_lasso_and_string_round_trip`,
  `test_bit_flip_strictness`, `test_allocation_failure_sweep_media_and_lasso`,
  `test_session_run_encoded_equals_run_direct` as before. The comment on the
  oversized-string case now states the real value (high length byte 5 =
  327,680; the exact boundary 262,145 is in `codec_test.odin`).

### `matrix_test.odin` (round 2)

* `test_stream_and_canvas_exhaustion_report_id_exhausted`: an exhausted stream
  counter makes `Start_Stream` and a nonempty `Submit` fail with `Id_Exhausted`
  (not `Overflow`); an empty submit remains a legal miss; the canvas counter is
  checked the same way. State is unchanged on both paths.
* `test_stream_entry_cap_is_overflow_not_exhaustion`: a full entry table still
  reports `Overflow`, so the two classes stay distinct.
* `test_scroll_patches_direct_and_coded`: through the harness, `Scroll_To`
  reports `{.Scroll}`, a clamped repeat reports `{}`, `max(i64)`/`min(i64)`
  clamp, a shrink that keeps the caret visible reports `Scroll` and re-clamps to
  20, and a one-line document makes scrolling a miss.
* `test_media_edge_cases_and_field_inventory`: Image alt, Video poster (`Some("")`
  versus absent), playing, position, Custom kind/payload; seek on image, custom
  and missing IDs; seek leaves the revision alone and preserves `playing`;
  duration 0, `max(u64)` duration and position; an oversized initial position
  is preserved on insert and clamped by the first seek.
* `test_live_media_and_lasso_aliasing`: `Insert_Element` borrowing the strings
  of a live element, `Insert_Text` borrowing the live lasso text, and replacing
  the lasso result while borrowing the old text.
* `test_lasso_same_text_different_crop`: equal ranges and text with a different
  crop is a change; an equal repeat is a miss.
* `test_rejected_frames_allocate_nothing`: every strict prefix of every fixture
  and one trailing byte are refused with zero allocator calls.

## Quint and replay (round 2)

All 20 tags are modeled. Scroll (tag 7) is modeled with the editor's uniform
rows (20) and viewport (600) and the reveal rule. Lasso (tag 20) uses a table of
seven fixtures whose outcomes are derived by hand in `protocol.qnt` and built as
real commands in `replay/main.odin`. Named runs: the previous seven
(`identical_run`, `branch_run`, `reversed_run`, `stacked_run`, `stream_run`,
`canvas_run`, `selection_run`) are unchanged; new are `scroll_run`, `lasso_run`
and `all_tags_run` (every tag with a real effect). The replay compares, after
every step and for both engines, the modeled fields, the result and the complete
public snapshot (`direct == coded`), and keeps `PROTOCOL_TAMPER=id|patch|top|fx`.

## Limitations

* The ASCII oracle does not model undo/redo, rich elements or Unicode clamping;
  those rest on the scenarios in `engine_test.odin` and the Lean/Quint models.
* Not covered: maximum-value offsets for commands other than those listed
  above, byte-budget history eviction (only the 1,000-entry cap is exercised),
  and a regression trace under `tests/` (no failing trace exists).
* No legal command reaches the 1 MiB frame bound; it is exercised only with
  oversized garbage.
* The Quint random simulation reaches a document of 31 or more lines (the only
  way scroll can change) very rarely; `scroll_run` and `all_tags_run` build one
  explicitly and the native scroll tests cover the rest.

## If a check fails

Fix in scope (`odin/protocol` only). Any new failing Quint trace should be
minimized and checked in under `tests/` as a regression.
