# rich_layout implementation notes

## Status (round 2)

Round 1 was compiled, proven and tested by the reviewer on the tree of
2026-12-15 05:24 (`review.md`: Lean axiom audit ok, 38/38 tests under `-vet`
and memory tracking in default and `-o:speed` builds). Round 2 changed that
tree to address the ten findings of `review.md`.

The coordinator ran `mise run test:rich-layout` as part of the paint suite.
Round 2 passed 67 native tests and six integration tests in both builds,
1,024 Rust comparisons and the Raven audit of 154 Lean theorems.
See [Neon review](review-r2.md) for limitations.

Run the gate commands at the end first and fix what they report; the places
most likely to need a compile-time fix are listed per finding.

## Files

| File | Role |
|---|---|
| `types.odin` | Public pure types (design.md API). Portable. |
| `util.odin` | Saturating casts, checked arithmetic, slice helpers, ordered `Active_Set`, `Event`. Package private except `free_slice`. |
| `source.odin` | Stack, anchor validation and segmentation, caret ownership, marker IME rows, tab expansion and floors. |
| `runs.odin` | Style resolution, colored runs (sweep with split-only events), size ranges and fragments, row height, alignment. |
| `rows.odin` | Greedy wrap, total-fit planning via `../justify`, row maps, byte/x inversion, run splitting. |
| `geometry.odin` | `build_row_geometry`, the allocation-free `geometry_emit`, and the plain native row data (`Row_Glyph`, `Row_Stop`, `Row_Run`, `Native_Row`) with per-CTRun extent queries. Portable. |
| `clip.odin` | Rectangle clipping, visible rows, targets, `ime_bounds`. |
| `native.odin` | Darwin CoreText/Gekko shaping: fonts and family fallback, segments, rows, logical stops, line breaks. Private. |
| `plan_types.odin` | `Plan`, `Workspace`, `View`, `Sweep` (darwin). |
| `build.odin` | `content`, `build`, `build_commands`: staged planner and atomic commit (darwin). |
| `query.odin` | `is_current`, `wrap_metrics_changed`, `hit_test`, window IME/character queries (darwin). |
| `pure_test.odin`, `independent_test.odin`, `regression_test.odin` | Pure tests: Rust parity, boundaries, allocation, round 2 regressions and coverage. |
| `native_test.odin`, `regression_native_test.odin` | Headless real-font tests (darwin). |
| `proofs/Layout.lean` | Discrete obligations 1-5 and the round 2 additions. |
| `../../tests/rich_layout_integration/regression_test.odin` | Public-API-only focused integration (real `rich_commands`, CoreText). |

## Round 2 changes by finding

1. **Bidi geometry** (`geometry.odin`, `build.odin`, `native.odin`).
   `native_row` now also records one `Row_Run` per CTRun (glyph range, display
   union, extent, direction, monotone flag) and a logical-order key array.
   For rows with an RTL run, `geometry_emit` boxes each logical run part by its
   CTRun's glyph extent (`emit_bidi_runs`) and each IME glyph by the extent of
   its own run (`bidi_glyph_extent`); `range_rects` gives one rectangle per
   CTRun for selection, marked ranges and highlight backgrounds. The selection
   background is built from `row.selection`'s rectangles. `trimmed_row_width`
   replaces `primary(visible_end)` by the summed advances for rows with RTL
   runs. RTL justification is a **contract amendment** (design.md): such rows
   are never justified.
2. **Cluster IME bounds** (`geometry.odin`). Only with a measured row (non-nil
   `Geometry_Out.native`) the glyph end uses `x_hinted` with `ceil = true`; the pure
   procedure keeps the Rust mapping.
3. **Hit positions** (`build.odin`). `layout_block` lists both block edges
   sorted by `position_less`; `emit_pieces` no longer strips marker edges.
4. **Empty/reversed splits** (`runs.odin`). `push_interval_events` emits
   split-only events (`SPLIT_ONLY` ordinal) for intervals that are not
   active; `colored_runs` and `size_fragments` skip them when updating the
   active sets.
5. **Anchor scan** (`build.odin`). `Builder.window_cursor` advances once per
   paragraph.
6. **Native shaping** (`native.odin`). Cluster ends are derived per CTRun from
   sorted distinct starts (`starts_buf`, binary search); glyphs are emitted in
   visual order and `restore_visual_order` is gone; an empty display cluster is
   `Native`; `cf_to_owned` returns `Error`; the lattice consistency check and
   its allocation are separate (`Out_Of_Memory`); `native_test.odin` expects
   exactly `Out_Of_Memory`.
7. **Tests and docs.** See `tests.md`; this file and `tests.md` no longer claim
   "not compiled" for round 1.
8. **Lean** (`proofs/Layout.lean`): `dd_*`, `edge_owner_unique`,
   `caret_unique_owner`, `isect_*` (obligations 1, 4, 5).
9. **Foreign declarations** (`native.odin`). `CF.Release`, string length,
   attributed string, array, `CT.LineGetTypographicBounds`,
   `CT.LineGetOffsetForStringIndex`, `CT.LineGetGlyphRuns`, `CT.FontGetAscent`,
   `CT.FontGetDescent`, `CT.RunGetGlyphCount`, `CT.RunGetStringIndices` are the
   core bindings, in the exact forms the vendored Gekko package already
   compiles. What has no verified binding stays declared, typed with `CF.Index`,
   `CG.Float`, `CG.Point`, `CF.Range`: `CFRetain`, `CFEqual`,
   `CFDictionaryGetValue`, `CFNumberCreate`, the CTTypesetter calls, the CTRun
   glyph/position/advance/status/attribute calls and the CTFont copy calls.
   Most likely compile-time fixes: the attributed-string ref type names (the
   polymorphic `apply_fonts` avoids naming them), `CG.Size` (kept as a local
   `CG_Size` of `CG.Float`) and whether the `CF.Index` buffer type matches
   `CT.RunGetStringIndices`.
10. **Hygiene.** Nil guards on `build`, `build_commands`, `content`,
    `workspace_init`, `workspace_destroy`, `plan_destroy`, `view`; family list
    fallback (`pick_family`); `util.odin` and `native.odin` are package private.

## Semantics decisions

* Rust `as` casts map to `sat_i32` / `sat_uint`; rectangle arithmetic
  saturates in `i32`.
* Plan storage: every slab is a `[dynamic]` array on the workspace allocator.
  Slices are formed in `finalize`, after the last growth. `build` stages a
  whole `Plan_Data` and commits by struct swap, so a failed call leaves the old
  plan, its borrows and the caller's inputs intact. Source text is cloned.
* Spans, marks and tokens are applied with sorted-event sweeps; backgrounds
  are bucketed once per segment. Hit testing is a binary search on row y then
  on position x.
* No semantic cache exists (scratch capacity only), so no Quint model is
  required by design.md.
* `Inputs` revision, marked range and selection are overwritten from the
  `Content` so `view().inputs` is the exact comparison key for `is_current`.

## Known limitations and deviations

1. Rows containing RTL runs are not justified (amended contract).
2. Caret stops come from the CoreText/Gekko cluster lattice; interior stops of
   ligatures and clusters are absent by design (IME boxes span the cluster).
3. Native bold means weight >= 600; other weights share a face.
4. Unsized natural width is the widest trimmed logical row width; fractional
   differences against CoreText line widths of up to 1/64 pt are possible.
5. Hard control characters become U+200B in the native string only.
6. `Face.postscript_name` is allocated with the workspace allocator.
7. A logical run in a bidi row is boxed per CTRun, so a same-direction font
   fallback inside one word yields several touching `Geom_Run`s.
8. Family fallback only matches names CoreText resolves to that family;
   generic CSS names use the first name.
9. Non-monotone CTRun string indices cannot be forced by a fixture; that path
   is covered by construction, not by a test.

## Gate commands (run from the repository root)

```sh
.raven/raven lean prove odin/rich_layout/proofs/Layout.lean
mise exec -- odin test odin/rich_layout -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-layout-default
mise exec -- odin test odin/rich_layout -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-layout-speed
mise exec -- odin test tests/rich_layout_integration -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-layout-integration
```

Capture each log and exit status under `.raven`. The coordinator runs the Rust
differential (`tests/rich_layout_oracle`, extended for empty and reversed
spans) and `mise run test`.


## Pipe tables and editor geometry

`columns.odin` validates the byte partition and lays each cell out from an empty paragraph stack. The hit query chooses a column by x before choosing a visual line by y. `row_extent` measures glyph advances and uses caret stops in a glyphless row.
