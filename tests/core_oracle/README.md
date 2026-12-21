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

The parent file runs six more families against Lean. Only doc has a Lean executable in Odin. The other five are checked as listed and none is claimed as an exact replay of the seeded rows.

| Rust family | Odin production | Check | Gap |
| --- | --- | --- | --- |
| format | [format](../../odin/format/) | [check.py](../format_oracle/check.py) against compiled Rust | the Rust alphabet with the object replacement scalar is not a named case |
| vim | [vim](../../odin/vim/motions.odin) | [check.py](../vim_oracle/check.py) for escape, blur and cursor shape, and `clamp_normal_col` in [vim_test.odin](../../odin/vim/vim_test.odin) | the clamp is native only |
| diff | [diff](../../odin/diff/) | [check.py](../diff_oracle/check.py) for `align_hunk` and `apply_diff` | none known |
| rich | [rich](../../odin/rich/) | [check.py](../rich_oracle/check.py) for metrics and span mapping, and the block clamp in [rich_test.odin](../../odin/rich/rich_test.odin) | the block clamp is native only |
| doc | [document](../../odin/document/) | [check.sh](../document_oracle/check.sh) diffs all 300 rows of the Rust doc fixture against [Oracle.lean](../document_oracle/Oracle.lean) through `mise run test:document`, plus the native `edit_map_pos`, `selection_clamp` and `range_map_through` tests | none known |
| canvas | [drawing](../../odin/drawing/) | [check.py](../drawing_oracle/check.py) for hit test, camera and zoom | none known |

## Known limitations

- The Rust hop test builds labels with `assign_labels`. That function gives the first `k - 1` targets a one key label and expands only the last key. The default Odin policy `.Bounded` keeps the fixed depth `label_layout`, so for 30 targets it gives 30 two key labels. The explicit `.Rust` policy of `session_init` and `controller_init` reproduces the Rust labels and narrowing for the default alphabet only, see [rust_compatibility.md](../../odin/hop/rust_compatibility.md). The Mac host still passes the bounded policy, so it has not switched. The row stays open until the host choice and the gate results are reviewed.
- The history family compares the byte budget `History` of `crates/emaki-core/src/history.rs`. The gate lives in `test:document`, which the focused command list does not run.
- The Rust files drive Lean with a text line protocol and treat an unknown opcode or a malformed line as an empty result. Odin commands are typed, so those inputs have no Odin counterpart.
- The Rust lasso test injected a predicate into `filter_hits_with`. Odin has no such hook. Polygon overlap is compared with compiled Rust in `tests/lasso_oracle` and with a clipping reference in `odin/lasso/differential_test.odin`.
- The Odin formula oracle shares the sine quarter table with the code under test. That table is compared with f64 sine in `odin/diagram/diagram_test.odin`.
- The new tests in this pass were written without a local run. The verification commands decide whether they pass.
