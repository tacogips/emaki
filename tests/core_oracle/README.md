# Core and diagram Lean oracle rows

This note maps seven Rust test files from the pinned baseline to the Odin tests that stand in for them. It records no review verdict. Reviews live next to each package. The large `crates/emaki-core/tests/lean_oracle.rs` parent is mapped in the section after the family map.

The Rust files compared a Rust function with a Lean executable over seeded rows. Odin has no Rust build, so each family is checked by one of three routes. The first is a Lean executable fed with rows printed by the Odin package. The second is a compiled Rust reference built from the pinned source. The third is a native Odin test with expectations that do not call the code under test.

## Family map

| Rust family | Odin production | Executable gate | Route |
| --- | --- | --- | --- |
| `history_heightmap.rs` heightmap | [heightmap](../../odin/heightmap/heightmap.odin) | [check.sh](../heightmap_oracle/check.sh) through `mise run test:heightmap` | Lean rows, 220 |
| `history_heightmap.rs` history | [document history](../../odin/document/) | [check.sh](../history_oracle/check.sh) through `mise run test:document` | Lean rows, 220 |
| `hop_decor.rs` decor | [decor](../../odin/decor/decor.odin) | [lean_family_test.odin](../../odin/decor/lean_family_test.odin) through `mise run test:decor` | independent model, every case of the Rust space |
| `hop_decor.rs` hop | [hop](../../odin/hop/session.odin) | [lean_family_test.odin](../../odin/hop/lean_family_test.odin) through `mise run verify:hop` | independent model of the 240 seeded cases for both policies, plus [hop_oracle](../hop_oracle/) rows of the pinned `HopSession` compared with Rust policy sessions |
| `stream_lasso.rs` stream | [stream](../../odin/stream/stream.odin) | [check.py](../stream_oracle/check.py) through `mise run test:stream` | compiled Rust rows |
| `stream_lasso.rs` lasso | [lasso](../../odin/lasso/extract.odin) | [reference.sh](../lasso_oracle/reference.sh) and [lean_family_test.odin](../../odin/lasso/lean_family_test.odin) through `mise run test:lasso` | compiled Rust rows and hand derived spans |
| `strip.rs` | [strip](../../odin/strip/strip.odin) | [check.sh](../strip_oracle/check.sh) and [lean_family_test.odin](../../odin/strip/lean_family_test.odin) through `mise run test:strip` | compiled Rust rows and fixed cases |
| `command_api.rs` | [diagram_command](../../odin/diagram_command/execute.odin) | [command_test.odin](../../odin/diagram_command/command_test.odin) through `mise run test:diagram-command` | native tests ported one to one |
| `lean_oracle.rs` diagram | [diagram_edit](../../odin/diagram_edit/reducer.odin) | [reducer_test.odin](../../odin/diagram_edit/reducer_test.odin) and [lean_oracle_test.odin](../../odin/diagram_edit/lean_oracle_test.odin) through `mise run test:diagram-edit` | native tests and Lean proofs |
| `lean_oracle_math.rs` camera and port | [diagram](../../odin/diagram/camera.odin) | [oracle_test.odin](../../odin/diagram/oracle_test.odin) through `mise run test:diagram` | sign magnitude oracle, 300 rows each |
| `lean_oracle_math.rs` formula | [diagram](../../odin/diagram/fixed.odin) | [math_oracle_test.odin](../../odin/diagram_command/math_oracle_test.odin) through `mise run test:diagram-command` | independent square root and sine, 966 rows |

## Current proof files

- [Heightmap.lean](../../odin/heightmap/proofs/Heightmap.lean)
- [Cursor.lean](../../odin/history_cursor/Cursor.lean) covers the cursor ring and not the byte budget history of the Rust file
- [Decor.lean](../../odin/decor/proofs/Decor.lean)
- [Verified.lean](../../odin/hop/proofs/Verified.lean)
- [Stream.lean](../../odin/stream/proofs/Stream.lean)
- [Lasso.lean](../../odin/lasso/proofs/Lasso.lean)
- [Reducer.lean](../../odin/diagram_edit/Reducer.lean)
- [Command.lean](../../odin/diagram_command/Command.lean)
- [Geometry.lean](../../odin/diagram/proofs/Geometry.lean)

## Added in this pass

- `odin/hop/lean_family_test.odin` replays the 240 seeded hop cases over the Japanese prefix text. It checks scalar offsets, the label codes of the Odin scheme and the pending, narrowed, jump and miss outcomes. A second test replays the same seeds through the explicit `.Rust` label policy against an independent port of `assign_labels`.
- `tests/hop_oracle` also compares real Odin sessions with the pinned Rust `HopSession::start` and `feed_char` for the 240 seeds and the boundary counts 0, 1, 2, 25 to 27, 37, 50 to 52 and 4095 to 4097. Pending steps up to 130 targets are compared in full and larger ones by a digest of the same stream.

- `odin/decor/lean_family_test.odin` runs all 4050 mark and edit combinations of the Rust text and the 25 opacity pairs.
- `odin/lasso/lean_family_test.odin` runs all 28 boundary pairs of the Rust sentence text against hand derived scalar spans.
- `odin/strip/lean_family_test.odin` holds the overview round trip and the close on an empty strip that the Rust test asserts directly.
- `odin/diagram_edit/lean_oracle_test.odin` holds the third operation failure with two applied adds, the five byte prefix miss, and the missing shape catalog case.
- `odin/diagram_command/math_oracle_test.odin` runs the 510, 91, 65 and 300 row formula generators against a bisection square root, a separate sine fold and f64 arc tangent.

## Parent file families

The parent file runs six more families against Lean. Doc has its own Lean executable. The other five share [check.sh](check.sh) through `mise run test:core-oracle`, which is part of `mise run test`. [main.odin](main.odin) prints the rows of the Rust generators with the seed `0x0123456789abcdef`, the same xorshift64 steps and the same order. It calls the production packages and computes no expectation. [Oracle.lean](Oracle.lean) imports the reviewed proofs and answers the same rows with the grammar of `proofs/Main.lean` at the pin. The script builds the driver in debug and in speed and diffs every row of both against Lean. Traces and binaries stay in `.raven/core-oracle`.

| Rust family | Odin production | Lean definitions | Rows |
| --- | --- | --- | --- |
| format | [format](../../odin/format/) plain text | `trimTrailingWs` in [Format.lean](../../odin/format/proofs/Format.lean) | 202, two fixed texts and 200 seeded texts over the Rust alphabet with the object replacement scalar |
| vim | [vim](../../odin/vim/) controller keys, escape, blur and `clamp_normal_col` | `cursorShapeOf`, `handleEscape`, `handleBlur` and `clampNormalCol` in [Vim.lean](../../odin/vim/proofs/Vim.lean) | 206 |
| diff | [diff](../../odin/diff/) `align_hunk` and `apply_diff` | `alignHunk` and `applyDiff` in [Diff.lean](../../odin/diff/proofs/Diff.lean) | 204 |
| rich | [rich](../../odin/rich/) `clamp_metrics`, `clamp_block` and `map_span` | `clampW`, `clampH`, `clampAscent`, `clampBlock` and `mapSpan` in [Rich.lean](../../odin/rich/proofs/Rich.lean) | 204 |
| doc | [document](../../odin/document/) | [check.sh](../document_oracle/check.sh) diffs all 300 rows of the Rust doc fixture against [Oracle.lean](../document_oracle/Oracle.lean) through `mise run test:document` | 300 |
| canvas | [drawing](../../odin/drawing/) hit test, bounds, camera and zoom | `BBox.fromCorners`, `hitTest` and the camera functions in [Canvas.lean](../../odin/drawing/proofs/Canvas.lean) | 240 |

The script also pins the fixed first row of each generator so a changed seed order fails. The earlier compiled Rust comparisons in `tests/format_oracle`, `tests/vim_oracle`, `tests/diff_oracle`, `tests/rich_oracle` and `tests/drawing_oracle` stay.

The Rust vim case enters replace mode from normal, and the Lean case does the same. The driver therefore compares replace as the shape of the mode and a normal controller. The Rust format case trims the whole text, and its alphabet has no line feed, so the Lean trim of the whole sequence equals the per line trim of production.

## Hop and decor rows

[check.sh](check.sh) also replays the 240 hop and 240 decor cases of `hop_decor.rs`, described in [hop-decor.md](hop-decor.md). [hop_decor.odin](hop_decor.odin) runs `.Rust` sessions, real document edits, `mark_map_through` and `combine_opacity`. [HopDecorOracle.lean](HopDecorOracle.lean) builds inputs and answers on its own, using [Decor.lean](../../odin/decor/proofs/Decor.lean) for marks and opacity. Its hop model is written in that file. [compare.awk](compare.awk) compares complete rows. [mutate.awk](mutate.awk) supplies the alphabet swap, byte offset, rounding and omitted row faults that the comparator must reject. These two streams have no pinned first row. The comparator instead checks every input against the separately built Lean stream.

## Known limitations

- The Rust hop test builds labels with `assign_labels`. That function gives the first `k - 1` targets a one key label and expands only the last key. The default Odin policy `.Bounded` keeps the fixed depth `label_layout`, so for 30 targets it gives 30 two key labels. The explicit `.Rust` policy of `session_init` and `controller_init` reproduces the Rust labels and narrowing for the default alphabet only, see [rust_compatibility.md](../../odin/hop/rust_compatibility.md). The Mac editor host and replay driver now pass `.Rust` explicitly, see [rust_policy.md](../../odin/mac/hop_docs/rust_policy.md). The native test `test_native_rust_labels_28_words` and the non-activating smoke exercise short jump, narrowing, completion and miss on the real view, and the public defaults stay bounded. The directed run `rustNarrowTest` of [hop_route.qnt](../../odin/mac/hop_route.qnt) covers the 28-word fixture with literal labels and is replayed through `mise run verify:mac-hop`. [hop_raster_test.odin](../../odin/mac/hop_raster_test.odin) compares offscreen readback of the narrowed suffixes at 1x and 2x under `mise run test:mac`, see [narrowing.md](../../odin/mac/hop_docs/narrowing.md). The random Mac domain stays at 1 to 3 words, and narrowed-state restart, stale revision, resize, focus loss and IME paths are not exercised under `.Rust`. The row stays open until those gaps and the coordinator gate results are reviewed.
- The Rust decor case combines an edit, the mapped scalar offsets and the opacity in one row. The Odin package tests check marks and opacity separately. The seeded core oracle checks each combined row against Lean.
- The history family compares the byte budget `History` of `crates/emaki-core/src/history.rs`. The gate lives in `test:document` and prints `All 220 history rows agree with Lean`.
- The Rust files drive Lean with a text line protocol and treat an unknown opcode or a malformed line as an empty result. Odin commands are typed, so those inputs have no Odin counterpart.
- The Rust lasso test injected a predicate into `filter_hits_with`. Odin has no such hook. Polygon overlap is compared with compiled Rust in `tests/lasso_oracle` and with a clipping reference in `odin/lasso/differential_test.odin`.
- The Odin formula oracle shares the sine quarter table with the code under test. That table is compared with f64 sine in `odin/diagram/diagram_test.odin`.
- The new tests in this pass were written without a local run. The verification commands decide whether they pass.
