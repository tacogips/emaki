# rich_layout test status

## Status

Round 1 (reviewer, tree of 2026-12-15 05:24, see `review.md`): Lean proof with
axiom audit OK, 38/38 tests under `-vet` and `ODIN_TEST_FAIL_ON_BAD_MEMORY=true`
in the default and `-o:speed` builds, no leaks. Logs:
`.raven/rich-layout-review-final-lean.log`,
`.raven/rich-layout-review-final-default.log`,
`.raven/rich-layout-review-speed2.log`.



The coordinator ran `mise run test:rich-layout` as part of the paint suite.
Round 2 passed 67 native tests and six integration tests in both builds,
1,024 Rust comparisons and the Raven audit of 154 Lean theorems.
See [Neon review](review-r2.md) for limitations.

## Test files

- `pure_test.odin`, `independent_test.odin` (unchanged from round 1): Rust
  parity, boundaries, differential properties, allocation.
- `regression_test.odin` (round 2, pure):
  - Finding 4: `size_fragments` with an empty range (2 fragments), empty ends,
    reversed and mid-scalar ranges; last covering size; `colored_runs` with
    empty, reversed, token and out-of-text ranges.
  - `size_ranges_for_segment`: interior skip, clamp 1/400, no size, empty span,
    tab mapping to 4..5, rebased segment, invalid segment/base.
  - `justify_row` remainder (7 over 3 gives 13, 25, 37), overflow and gapless
    identity; `justify_row_with_spacing` (-2 gives 18/38), zero clamp, tiny and
    gapless identity, independent copy; `plan_total_fit_rows` ineligible cases
    (width, single word, empty, few stops, zero gap, first strong RTL, invalid
    UTF-8).
  - `display_range_for_row`; `build_row_geometry` for `"ab cd"` justified (50)
    and natural (30) across piece, run, glyph, IME stop, selection and caret;
    marker endpoint suppression; the `"猫😀\t。犬。"` cuts 3 and 11 with
    composition; `clip_rows`; `snapshot_to_targets`.
  - Cost: allocation count does not grow with the span count.
- `native_test.odin` (round 1; the OOM injection test now requires exactly
  `Out_Of_Memory`).
- `regression_native_test.odin` (round 2, darwin, headless CoreText):
  - Finding 3: adjacent block edges as hit positions and right-half click,
    narrow block ordering, lone scalar between markers, 300 blocks out of order.
  - Finding 2: combining and ZWJ interior IME queries equal the cluster; empty
    range stays zero width.
  - Finding 1: bidi runs positive and disjoint, selection backgrounds equal
    `row.selection`, highlight stays on its run, IME glyph of a Hebrew letter
    stays in the Hebrew run, RTL sized alignment from logical width.
  - Finding 6/10: build failures are only `Out_Of_Memory`; family fallback;
    nil guards; real `rich_commands` content, edit, mark and stale-plan behavior.
- `../../tests/rich_layout_integration/regression_test.odin` (round 2): the same
  defects through the exported API only (bidi boxes and selection, combining
  cluster bounds via `build_commands`, block and lone-scalar hit testing, the
  published plan after failed rebuild, edit and destruction of editor and
  workspace).

## Review finding 7 coverage map

| design.md case | Covered by |
|---|---|
| `build_row_geometry`, `clip_rows`, `snapshot_to_targets`, `size_ranges_for_segment`, `size_fragments`, `justify_row_with_spacing`, `display_range_for_row` | `regression_test.odin` |
| `content`, `build_commands` with real `rich_commands` | `regression_native_test.odin`, integration |
| Tab, ZWJ, combining, bidi, narrow blocks | `regression_native_test.odin` |
| Rows 400-411 not listed above (UTF-16 4..5 to bytes 8..11, JSON save/load clamping, explicit false on tab, precedence/opacity, ligatures, CRLF/zero viewport, doubling-size native counts) | Not added in round 2; the coordinator differential and a later round own them |

## Not covered

- No Rust differential (owned by the coordinator).
- No Quint model: the package has no cache (design.md permits this).
- Non-monotone CTRun indices and RTL justification (amended away).

## Commands to run (repo root)

```sh
.raven/raven lean prove odin/rich_layout/proofs/Layout.lean
mise exec -- odin test odin/rich_layout -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-layout-default
mise exec -- odin test odin/rich_layout -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-layout-speed
mise exec -- odin test tests/rich_layout_integration -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-layout-integration
```

Expected first-run risks: exact `Out_Of_Memory` in the injection loops (any
remaining non-allocation `Native` path would show), the Menlo family lookup in
`family_fallback_picks_the_first_resolvable_name`, bidi run disjointness for
sub-pixel runs, and the ZWJ/combining expectations that rely on Gekko's
lattice having no interior stop.

## layout.rs contract tests

`layout_contract_test.odin` is pure and adds nine tests. They cover `split_runs` with a partial offset, unsorted boundaries, empty, blank and multibyte text, `clip_rows` and `clipped_media` edges, text and media targets and plan freshness for every compared input field. The tests have not been recorded as run here. Run `mise run test:rich-layout`.


## Pipe tables and editor geometry

`columns_test.odin` checks wrapped Latin and Japanese, cell hits, right-aligned edges, bad ranges, and width-only refresh against a cold publication.
