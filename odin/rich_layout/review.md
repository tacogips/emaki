# rich_layout independent review

## Verdict

**CHANGES REQUESTED** — do not integrate or mark complete yet.

The three automated gates now pass on the settled tree (`Layout.lean` proves cleanly through Raven, and all 38 tests pass under `-vet` with `ODIN_TEST_FAIL_ON_BAD_MEMORY=true` in both default and `-o:speed` builds with zero memory leaks). However, independent verification against the Rust reference sources (`6937479572a8e8fa83aecd514469fa73a44d409d`) and `design.md` uncovered **reproduced functional bugs** in bidi/RTL geometry, combining-cluster IME bounds, block/marker hit testing, and empty-range splitting parity, plus a quadratic anchor scan, OOM misclassification in `native.odin`, proof-correspondence gaps, stale status docs, and **zero test coverage** for 8 public API procedures (including `build_row_geometry`, `clip_rows`, `snapshot_to_targets`, `size_ranges_for_segment`, `size_fragments`, `justify_row_with_spacing`, `display_range_for_row`, and `content`/`build_commands`).

---

## Verification evidence

All commands were run in the foreground from the repository root against the settled tree (latest mtime `2026-12-15 05:24:12`).

| Check | Command | Exit | Log | Result |
|---|---|---:|---|---|
| Lean proof + axiom audit | `.raven/raven lean prove odin/rich_layout/proofs/Layout.lean` | `0` | `.raven/rich-layout-review-final-lean.log` | `axiom audit ok` (173 declarations, 100 theorems, only `propext`/`Classical.choice`/`Quot.sound`) |
| Default `-vet` + memory tracking | `mise exec -- odin test odin/rich_layout -vet -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-layout-review-final-default` | `0` | `.raven/rich-layout-review-final-default.log` | 38/38 tests passed, 0 bad frees/leaks |
| Speed `-vet` + memory tracking | `mise exec -- odin test odin/rich_layout -vet -o:speed -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-layout-review-speed2` | `0` | `.raven/rich-layout-review-speed2.log` | 38/38 tests passed, 0 bad frees/leaks |
| Independent empirical audit | `mise exec -- odin run .raven/rich-layout-review-audit.odin -file -out:.raven/rich-layout-review-audit` | `0` | `.raven/rich-layout-review-audit.log` | Reproduced Findings 1–4 below on live CoreText/Odin |

> Note: No Quint model is required because the package keeps scratch capacity only (`Workspace`) and has no semantic cache (`design.md:189-195`).

---

## Blocking findings (must fix)

### 1. Bidi / RTL row geometry, backgrounds, IME glyphs, and sized alignment are broken

**Locations:** `odin/rich_layout/build.odin:848-862, 895, 907-921`, `odin/rich_layout/geometry.odin:86-127`
**Contract violated:** `design.md:273-274, 283, 316-317, 336-337`

`layout_row` feeds `w.row_stops` (CoreText primary offsets, which are non-monotone across bidi runs) directly into `geometry_emit` and into `stage.backgrounds`, causing four distinct defects empirically reproduced in `.raven/rich-layout-review-audit.log`:

1. **Mispositioned and 1px-wide RTL `Geom_Run` boxes** (`geometry.odin:86-101`): For `"abc שלום مرحبا def"`, `visual.runs[1]` (`4..12`, `"שלום"`) gets `IRect{30, 0, 38, 20}` (covering the Arabic word because `primary(4)=30.86` is on the LTR side of the bidi boundary while `primary(12)=69.68`, even though Hebrew glyphs sit at `x=69.68..104.66`), and `visual.runs[2]` (`13..23`, `"مرحبا"`) gets `IRect{65, 0, 1, 20}` (width clamped to `1` because `right - left < 0`). `design.md:336-337` requires splitting visual runs at direction changes and using positive run extents.
2. **Wrong and non-disjoint bidi `view.backgrounds`** (`build.odin:907-921`): Span highlights, mark backgrounds, and selection backgrounds in `stage.backgrounds` compute `Rect{origin_x + left, row_y, right - left, plan.height}` directly from `xmap.stops` instead of per-run extents (`push_extent`). On `"abc שלום مرحبا def"` with a highlight on `4..12` (`"שלום"`) and selection `2..15`:
   - Highlight background draws over `"مرحبا"` (`x=30.86, w=38.82`) instead of `"שלום"`.
   - Selection background emits one rect (`x=18.03, w=39.67`), contradicting `row.selection` which emits 4 disjoint positive-width rects (`18.03..30.86`, `57.43..65.49`, `65.49..69.68`, `69.68..104.66`).
   - Pure RTL highlights/selections emit negative `w`.
3. **Bidi `Ime_Glyph` spans across unrelated runs** (`geometry.odin:119-127`): For `'ש'` (`4..6`), `geometry_emit` subtracts `primary(4)` (`30`) and `primary(6)` (`92`), emitting `Ime_Glyph{4..6, x0=30, x1=92}` (62px spanning both Arabic and Hebrew words for a single letter), directly violating `design.md:273-274` (*"Never ... subtract unrelated visual carets at a bidi boundary"*).
4. **Pure RTL sized alignment computes `row_width = 0`** (`build.odin:847-852`): `row_width := x_for_stops(w.row_stops[:], visible_end)` reads `primary(visible_end)`, which is `0.0` at the logical end of an RTL row. On `"שלום"` (24pt, `align=.Center`, width 400), `origin_x` becomes `200.0` (starting at the horizontal midpoint instead of centering).
5. **RTL justification unimplemented** (`build.odin:855-862`, noted as a limitation in `implementation.md:47`): `design.md:316-317` specifies applying spacing in visual gap order to whole runs and their stops consistently for bidi.

**Action:** On rows where `native.has_rtl` is true (or uniformly via measured CTRun extents):
- Compute `Geom_Run` rects, `stage.backgrounds` (highlights, mark backgrounds, and selection), and `Ime_Glyph` boxes from per-CTRun glyph extents (`min(x)`..`max(x + adv_x)`) split at direction changes, never by subtracting `primary` offsets across bidi boundaries.
- Reuse the rects emitted by `emit_rects` for `stage.backgrounds` selection quads so `row.selection` and `view.backgrounds` cannot diverge.
- Compute trimmed `row_width` from logical advance / `native.width` minus trailing whitespace advance rather than `primary(visible_end)`.
- Either implement visual-gap-order bidi justification per `design.md:316-317` or get an explicit contract amendment.

---

### 2. Combining-cluster and ZWJ interior IME queries return zero width

**Locations:** `odin/rich_layout/build.odin:895`, `odin/rich_layout/geometry.odin:119-127`
**Contract violated:** `design.md:278-280` (*"Where a cluster has no interior caret, use its leading position for interior scalar IME stops and its full extent for overlapping queries."*)

In `"e\u0301x"`, the Gekko/CoreText lattice has stops at display bytes `0, 3, 4` (no stop at `1`). Because `geometry_emit` iterates scalar boundaries `(0, 1)` and `(1, 3)` and evaluates `x_for_stops` (which floors `1` down to `0`), it emits `Ime_Glyph{0..1, x0=0, x1=0}` and `Ime_Glyph{1..3, x0=0, x1=8}`. Querying `ime_bounds_window(units={0, 1})` returns `Rect{0, 0, 0, 20}` (zero width) instead of the cluster's full extent (`w=8`). The same happens for any interior scalar of `"👨‍👩‍👧"` or other multi-scalar clusters.

**Action:** In `build.odin`, emit `Ime_Glyph` boxes for native text rows from cluster extents (so every scalar inside an indivisible cluster maps to the cluster's `[x0, x1]`, or one cluster `Ime_Glyph` covers `[cluster_source_from, cluster_source_to)` with its full `[x0, x1]`), while keeping interior scalar `Ime_Stop`s at the cluster's leading position.

---

### 3. Block and marker-adjacent hit-testing bugs (wrong edge, unsorted positions, unclickable text)

**Locations:** `odin/rich_layout/build.odin:423-444, 1034-1060`, `odin/rich_layout/query.odin:68-85`
**Contract violated:** `design.md:356-359`

Reproduced in `.raven/rich-layout-review-audit.log`:
1. **Adjacent block right-half click returns left edge** (`build.odin:431-435`): `layout_block` copies `ime.stops` directly into `row.positions`. For `"\u{fffc}\u{fffc}"`, block 0's `ime.stops` omits its end stop (`3`) because block 1 owns `3` for IME/caret rendering. Consequently `block 0` has `positions = [{offset=0, x=0}]` only, and clicking `(395, 20)` on a 400px-wide block returns `offset=0` instead of choosing the nearest edge (`offset=3`, `design.md:358-359`).
2. **Narrow block produces unsorted `row.positions`** (`build.odin:431-443`): When `viewport.w < stroke` (e.g., `viewport.w=1, stroke=2`), `marker_caret_rect` puts the end stop at `rect.x + rect.w - stroke = -1 < 0`, so `row.positions` is `[{offset=0, x=0}, {offset=3, x=-1}]` — unsorted, violating `nearest_position`'s binary-search precondition (`query.odin:65-80`).
3. **Single-scalar text segment between two markers is unclickable** (`build.odin:1042-1046`): `emit_pieces` strips `w.marker_edges` from `row.positions` (not only from `ime.stops`). For `"\u{fffc}A\u{fffc}"`, row 1 (`"A"`) has `positions = []`, so `hit_test(&p, live, {2, 25})` returns `ok = false`.

**Action:**
- For block rows, populate `row.positions` with both block edges (`{marker.from, units, f32(rect.x), false}` and `{marker.to, units, f32(add_i32(rect.x, rect.w)), false}`) and sort by `position_less` (keep `ime.stops` driven by `marker_ime_row` ownership rules).
- For text rows, keep `w.marker_edges` filtered from `ime.stops` (matching `row_geometry.rs:108`), but do **not** drop valid segment endpoints from `row.positions` so text between markers remains hit-testable (the caller resolves caret ownership via `caret_owner`).

---

### 4. Rust differential parity mismatch on empty/reversed ranges in `colored_runs` and `size_fragments`

**Locations:** `odin/rich_layout/runs.odin:132-158, 300-305`
**Reference:** `text_rows.rs:69-86`, `sized_shape.rs:133-154`, `design.md:235-237, 250`

Rust pushes every endpoint of every token, mark, span (`text_rows.rs:70-84`), and size range (`sized_shape.rs:134-139`) into `boundaries` and splits at every distinct boundary, preserving equal adjacent runs/fragments. Odin's `if from < to` guards skip empty (`from == to`) and reversed ranges, omitting those split points. Reproduced:
- `size_fragments("ab", [{bytes={1,1}, size=20}], 16)` returns 1 fragment (`0..2`) vs Rust's 2 (`0..1`, `1..2`).
- `colored_runs(expand("ab"), 0, Styles{spans=[{from=1, to=1}]})` returns 1 run (`len=2`) vs Rust's 2 (`len=1`, `len=1`).

> Also note for the coordinator's differential: when `palette != nil`, `line.color` is absent, and no token matches, Rust `text_rows.rs:99-102` falls back to `palette.text`, whereas Odin `runs.odin:48-56` falls back to `styles.base.color` (matching `design.md:238-239`). Ensure the differential passes `base.color = palette.text` or aligns this explicitly.

**Action:** Emit zero-effect split markers (or record all clamped in-range endpoints in the event list) for empty ranges in `size_fragments` and empty/reversed ranges in `colored_runs` so the coordinator's Rust differential matches exact run/fragment boundaries.

---

### 5. Quadratic `O(M^2)` anchor scan in `layout_block`

**Location:** `odin/rich_layout/build.odin:407-414`
**Contract violated:** Prompt (*"avoid ... quadratic rescans"*), `design.md:370-372`

`layout_block` searches the already-sorted `window` linearly starting at `first := 0` on every block segment of a paragraph (`0 + 1 + ... + M-1 = O(M^2)`).

**Action:** Track an advancing cursor in `layout_line` (or binary search `window` by `pos`) so block lookup is `O(1)` amortized / `O(log M)` per block.

---

### 6. Native shaping: non-monotonic CTRuns, `item.to - 1` underflow guard, and OOM misclassified as `.Native`

**Locations:** `odin/rich_layout/native.odin:197-200, 327-329, 585-588, 787-816`, `odin/rich_layout/build.odin:1004`
**Contract violated:** `design.md:201, 270-272`

1. **Non-monotonic CTRun failure** (`native.odin:787-814`): `native_row` assumes `ns.index_buf` is monotonic in visual (LTR) or reverse-visual (RTL) order and returns `.Native` if `cluster_end <= uint(cluster_start)`. `design.md:270-272` explicitly requires deriving logical cluster ends from **sorted distinct starts and run ends** so non-monotonic CTRuns (`kCTRunStatusNonMonotonic`) succeed.
2. **Missing `display_from < display_to` check** (`native.odin:811-812`, `build.odin:1004`): If CoreText ever returns a UTF-16 index mid-surrogate so `unit_to_byte(cluster_end) == 0`, `build.odin:1004` evaluates `item.to - 1` and underflows `uint` to `max(uint)`. Validate `display_from < display_to` (or `display_to > 0`) in `native_row`.
3. **Allocator OOM misclassified as `.Native`** (`native.odin:197-199, 327-329, 585-588`):
   - `cf_to_owned` collapses `alloc_slice` OOM into `ok = false`, so `native_faces` returns `.Native` instead of `.Out_Of_Memory`.
   - `native_segment_begin` (`native.odin:585-588`) combines `byte_to_unit != unit` and `push(&ns.lattice_units/bytes)` into one `if` that returns `.Native`.
   - This violates `design.md:201` (*"allocator failure (including dependencies) → Out_Of_Memory"*) and caused `native_test.odin:344` to accept `.Native` in the OOM injection test.

**Action:** Sort distinct cluster starts per CTRun to derive `cluster_end`; check `display_from < display_to`; return `Error` from `cf_to_owned` and separate the `push` OOM check from the `.Native` consistency check in `native_segment_begin`, then tighten `native_test.odin:344` to expect `Error.Out_Of_Memory` exclusively.

---

### 7. Major acceptance-matrix test gaps and stale status documentation

**Locations:** `odin/rich_layout/pure_test.odin`, `odin/rich_layout/native_test.odin`, `odin/rich_layout/independent_test.odin`, `odin/rich_layout/implementation.md`, `odin/rich_layout/tests.md`
**Contract violated:** `design.md:398-411`

1. **8 public API procedures have 0 tests anywhere in the package:** `build_row_geometry`, `clip_rows`, `snapshot_to_targets`, `size_ranges_for_segment`, `size_fragments`, `justify_row_with_spacing`, `display_range_for_row`, and `content` / `build_commands` (the required real `../rich_commands` integration).
2. **Missing required acceptance-matrix cases (`design.md:400-411`):**
   - `caret_rules` + `layout`: `"😀😀\u{fffc}B"` UTF-16 `4..5` → bytes `8..11` → clipped `(0,20,250,60)`, and adjacent-marker `marker_ime_row` (`first.stops=[(1,0)]`, `second.stops=[(4,0),(7,298)]`).
   - `font_rules` + `sized_shape`: real `Rich_Commands` JSON save/load clamping (`0, 800, 14.5` preserved on disk, resolved as `1, 400, 14.5`); `"A猫B"` interior size skipped; invalid direct fragment rejected; `"\tX"` mapped to `4..5`; overlapping store order.
   - `rich_text_tests` + `text_rows`: explicit `bold=false, underline=false` override on tab (`"猫\tX"`), full line/token/mark/span precedence and opacity (`dec.rgba_mul_alpha`), highlights.
   - `row_map`: remainder `7 over 3 → 13, 25, 37`; `justify_row_with_spacing` (`-2 → 50, 58`); `plan_total_fit_rows` RTL, single-word, invalid-width, zero-gap, and hanging-punctuation cases.
   - `row_geometry` + `layout`: `"ab cd"` byte `3` at `50` justified / `30` natural across piece/run/glyph/selection/caret; marker-endpoint suppression; `"猫😀\t。犬。"` cuts `[3, 11]`; `clip_rows` + `snapshot_to_targets` (composing skipped, block-relative offsets, media appended).
   - `Headless native`: uniform Gekko vs CoreText metric comparison within `1/64 pt`; ligatures; font-size change affecting wrap; disjoint bidi selection & highlight; CRLF, LF, trailing LF, empty text, narrow and zero viewport; OS and resolved font reporting.
   - `Lifetime and cost`: `Rich_Commands` edit/undo/destroy and `Workspace` reuse/destroy while prior `Plan` remains live and queried; doubling-size fixtures (long tabbed, dense spans, many blocks, narrow wrap) asserting near-linear allocations, scans, and native calls.
   - Regression tests for Findings 1–4 above.
3. **Stale documentation:** `implementation.md:3-8` and `tests.md:3-9` still claim *"written, not compiled, not tested, not proven"* / *"NOT RUN"* despite subsequent edits that resolved `-vet` and `-o:speed` and passed all 38 tests. Update both after fixes and record exact commands, exit codes, and `.raven` log paths.

---

## Should-fix / non-blocking findings

### 8. `proofs/Layout.lean` correspondence gaps

**Location:** `odin/rich_layout/proofs/Layout.lean:80-155, 367-462`

`Layout.lean` is clean, self-contained, and passes Raven's axiom audit (`0` sorry, standard axioms only). Obligations 2 (`psum_strict`, `fl_psum`, `psum_fl_le`, `lt_psum_fl_succ`, `floor_idem`) and 3 (`covered_parts`, `clipped_sum`, `apply_absent`, `apply_last_wins`) correspond closely to Odin. Three obligations remain under-modeled compared to `design.md:380-392`:

- **Obligation 1:** Does not model stable first-wins deduplication of `(pos, ordinal)` candidates, nor define `caret_owner` / `marker_ime_row` stop supply to prove that at every marker edge exactly one owner supplies a stop (`valid_pairwise` only proves `a + 3 ≤ b` assuming `Valid`).
- **Obligation 4:** `chain_starts_pairwise` proves row starts are strictly increasing, but does not model `caret_in_row` (half-open on non-last rows, closed on the last row) to prove unique row ownership of every point in `[0, total]` including the final endpoint.
- **Obligation 5:** `clipLo_idem`/`clipHi_idem`/`clip_contained_valid` prove 1D `max`/`min` laws only, not 2D `IRect` `intersect` with `(x, w)` non-negative width clamping.

**Action:** Add explicit theorems for `caret_owner` edge-stop uniqueness, `caret_in_row` unique row ownership over a `Chain`, and `IRect` intersection containment/idempotence, then re-verify with `.raven/raven lean prove`.

---

### 9. Duplicate foreign declarations in `native.odin`

**Location:** `odin/rich_layout/native.odin:27-122`

`native.odin` fixed `CF_Range :: CF.Range`, eliminating the `-o:speed` LLVM compiler panic in `gekko_text::make_ct_line`. However, lines 49–122 still re-declare ~15 CoreFoundation and CoreText symbols that already exist in `core:sys/darwin/CoreFoundation` and `core:sys/darwin/CoreText` (`CFRelease`, `CFRetain`, `CFEqual`, `CFStringGetLength`, `CFAttributedString*`, `CFArrayGet*`, `CFDictionaryGetValue`, `CTLineGetTypographicBounds`, `CTLineGetOffsetForStringIndex`, etc.) with `rawptr`/`int` signatures instead of `CF.Index`/`CG.Float`/`CT.*Ref`.

**Action:** Call `CF.*` and `CT.*` bindings directly wherever provided by `core:sys/darwin`, and use `CF.Index`, `CG.Float`, `CG.Point`, `CG.Size` in the remaining `CTTypesetter`/`CTRun` foreign declarations so `-o:speed` can never suffer another symbol-type collision.

---

### 10. Defensive API hygiene (`nil` guards, multi-family fallback, private visibility)

- **Null pointer guards:** `build`, `build_commands`, `content`, `workspace_init`, `workspace_destroy`, `plan_destroy`, and `view` (`build.odin:21, 38, 82`, `plan_types.odin:323, 330, 364, 396`) dereference `p`/`w`/`commands` without checking `nil`, unlike `is_current` and `wrap_metrics_changed` (`query.odin:35, 44`).
- **Multi-family font fallback:** `native_fonts_init` (`native.odin:250-258`) only uses `list.names[0]` from `t.parse_font_family_list`, ignoring secondary families in CSS fallback lists returned by `t.family_list_for_slot` for `.Sans`/`.Serif`/`.Mono`.
- **Internal symbol leakage:** Helpers in `util.odin` (`sat_i32`, `push`, `Active_Set`, `Event`, etc.) and `native.odin` (`Native_Fonts`, `Native_Segment`, `native_row`, etc.) are exported publicly rather than marked `@(private)` (keeping only the `design.md` public API exported).

---

## Summary of verified strengths

- **API surface (`design.md`):** Every public type and procedure in `design.md` is present with matching signatures.
- **Pure core parity (except Finding 4):** `stack_rules`, `layout_rules`, `caret_rules`, `font_rules`, `expand_tabs`/`display`/`source`/`caret_in_row`/`display_range_for_row`, `wrap_breaks`, `plan_total_fit_rows`, `justify_row`, `justify_row_with_spacing`, `x_for_byte`, `byte_for_x`, `split_runs`, `intersect`, `clipped_media`, `clip_rows`, `snapshot_to_targets`, and `ime_bounds` closely match the Rust reference implementations, including saturating `i32` arithmetic and Rust-compatible float-to-int conversions.
- **Ownership and failure atomicity:** `build` stages all storage into a fresh `Plan_Data`, clones caller text and PostScript face names, finalizes slab slices after all growth finishes, releases native CF/CT handles on every exit, and commits via atomic swap before destroying the previous plan. Memory tracking (`ODIN_TEST_FAIL_ON_BAD_MEMORY=true`) is clean across both default and `-o:speed` runs, including the exhaustive OOM injection loop in `native_test.odin`.
