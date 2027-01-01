# odin/rich_paint implementation

Status (round 5): rounds 3 and 4 compiled and ran under the coordinator (`-vet` check, 67
Odin/Metal tests in debug, `-o:speed` and `MTL_DEBUG_LAYER=1`, Quint checks, replay, mutation
runs). **Round 5 additions (Lean lifting lemmas, `round5_test.odin`, fixture telemetry) were
written without shell access and have not been compiled or run by the implementer**; see
"Round 5" below for the exact commands. The records `review.md`, `review-r2.md`,
`review-r3.md` and `review-r4.md` are untouched; the coordinator's fixes in
`independent_test.odin`, `proofs/Paint.lean` (`reset_implies_writable`), `raster.odin`
(core `CT.FontCreateCopyWithSymbolicTraits`, no local `foreign` block), `atlas_write` bounds
and `round4_test.odin` (inkless text test) are preserved.

Scope: only `odin/rich_paint/**`. No vendor file, sibling package, `mise.toml`, dependency
or git state was changed. No generated file was written.

## How panels use Gekko

The painter allocates stable texture slots once at initialization. A page
borrows a slot until eviction. Each panel passes its contiguous slice of
sprite draws to Gekko for validation before any drawing begins. The host
then interleaves sprite spans with quads and media callbacks in paint order.
Prepared draws remain local to the encode call. Gekko restores the full
clip after each sprite span and Emaki restores it after each media callback.

## What exists

| File | Role |
| --- | --- |
| `types.odin` | Public types: `Error`, `Limits` (now with atlas limits), `Stats` (atlas, batching and cold/warm counters), `Panel_Params`, `Paint_Meta`, media types, handles |
| `ledger.odin` | Pure ownership ledger: frame/panel phases, handle generations, **page** pins, residency, and per-page **epochs** (`ledger_reset`) |
| `shelf.odin` | Pure shelf allocator of one atlas page (`shelf_alloc`, `shelf_reset`, `shelf_ok`) |
| `atlas.odin` | Owns the page budget, shelf allocation, pinning and eviction. Gekko owns texture creation, upload and drawing. |
| `cache.odin` | Region cache: key to (page, region); glyph and label rasters; LRU by page |
| `geometry.odin` | Pure helpers: half-open rectangles, pixel boxes, pen quantization, operation spans |
| `raster.odin` | CoreText: exact `CTFont` resolution (system UI faces included), `CTFontDrawGlyphs` bitmaps |
| `plan.odin` | `prepare_panel`: View to ordered operation slabs and spans |
| `encode.odin` | `encode_panel`: ordered replay on the parent's encoder, page-contiguous sprite batching |
| `painter.odin` | `painter_init/destroy/trim`, `begin_frame`, `submit`, `abort`, `complete` |
| `proofs/Paint.lean` | Ordering, intervals, pixel mapping, quantization, strips, span capacity, **atlas bounds**, page lifetimes |
| `paint.qnt`, `replay/main.odin` | Ledger model incl. **page epochs and reset**, replayed on the production ledger |
| `atlas_test.odin` + earlier tests | Tests (see below) |

## Parent-facing API (compatible with round 1 and 2)

```odin
painter_init(p, renderer, text_painter, allocator, limits := DEFAULT_LIMITS) -> Error
painter_destroy(p) -> Error                       // .Pinned while any frame is pending
begin_frame(p, cmd, rpd, target, logical_size, clear_pass := false, clear := ...) -> (Frame_Handle, Error)
prepare_panel(p, frame, view, &params) -> (Panel_Handle, Error)
encode_panel(p, panel, enc) -> Error
submit(p, frame) -> (Token, Error)                // parent commits afterwards
abort(p, frame) -> Error
complete(p, token) -> Error
painter_stats(p), painter_cache_bytes(p)
painter_trim(p) -> int                            // new: release unpinned page textures
painter_atlas_info(p) -> Atlas_Info               // new: pages, regions, texel accounting
```

`Limits` gained `atlas_page_dim` (default 1024) and `max_atlas_pages` (default 16); the
existing fields keep their meaning (`max_cache_bytes` is now the budget of all page
textures; `max_cache_entries` bounds live regions and is capped at `MAX_CACHE_ENTRIES`,
1 << 20). Existing callers that copy `DEFAULT_LIMITS` need no change.

## Finding 4: the atlas

* **Pages.** Up to `max_atlas_pages` square BGRA8 textures of `atlas_page_dim`, created on
  the borrowed renderer's `MTLDevice` (shared storage on unified memory, managed
  otherwise). A page is created only when no page has room and
  `(live + 1) <= max_cache_bytes / page_bytes` (division form, no overflow).
* **Regions.** Every glyph or label raster is one region from `shelf_alloc`: tightest
  existing shelf at most twice as tall as the rounded request, else a new shelf (heights
  rounded to 8), else any tall-enough shelf. A region is written once with
  `ga.upload`, only into a page no **submitted** frame references (`ledger_writable`);
  see Round 4 R3-1.
* **Sampling.** Gekko’s atlas shader fetches `page.read(pixel - origin + region_origin)` inside the
  region only (integer fetch, no filtering, discard outside), blended premultiplied
  source-over exactly like Gekko sprites. Placement (baseline snap, clip box, sprite and
  target intersection) is Gekko's own `text.plan_draw`, evaluated at prepare time with a
  stand-in sprite; the result is stored as a compact `Sprite_Draw` (page, region, origin,
  scissor).
* **Ordered contiguous batching.** `encode_panel` walks the spans in order. Inside a sprite
  span a batch grows while consecutive draws sample the same page, up to 85 records
  (85 x 48 B = 4080 B, below the 4096-byte `setVertexBytes` limit). A page change flushes
  the batch and rebinds the texture; draws are never reordered, so A, B, A stays three
  batches. Scissor is set only on change and restored after the span. No heap allocation.
* **Lifetime.** Ledger pages are atlas pages. `prepare_panel` pins every page it draws from
  until the frame is retired (`complete` or `abort`). A page is *reset* (all its regions
  forgotten, texture kept) only with zero pins and while not used by the panel under
  construction; it is *released* only by `painter_trim` / `painter_destroy`, again with zero
  pins. Allocation order: existing page with room, new page, reset of the least recently
  used unpinned page, else `.Limit`. A failed prepare keeps already written regions (valid,
  unpinned) and publishes nothing.
* **Whole-sprite caching is gone**; no per-glyph `MTLTexture` exists.
* Fault injection (`Painter.faults`, used only by tests) fails the n-th page creation or
  region write with `.Metal`.

## The 11 findings of review.md

| # | Resolution |
| --- | --- |
| 1 | `build_gutter` skips `row.block.present`; test `leading_block_row_gets_no_label_and_classes_skip_blocks` |
| 2 | `build_text` skips block rows before `class_sized`; `validate_meta` rejects `bytes.from > bytes.to`; same test |
| 3 | `Cache_Key` stores full `f64` scale bits (size 48), `-0.0` canonicalized in scale and color; test rewritten (1e-8 apart never aliases) |
| 4 | Real atlas, above |
| 5 | `build_media` always validates ids, duplicates (sorted copy, O(M log M)) and containment, requires a non-empty published rect, and only gates emission on `provider.draw`; test `media_pairing_is_validated_without_a_provider` |
| 6 | `CG.RectIsNull` means inkless glyph; faces whose PostScript name starts with `.` are recreated with `CTFontCreateUIFontForLanguage(.System)` and still verified by name and size; test `default_system_ui_face_resolves_and_paints` |
| 7 | Non-finite `row.y/height/baseline` are `.Bad_Input` before `min`/culling; gutter size and family are validated whenever the gutter is enabled, even when clipped away; test `non_finite_row_geometry_and_gutter_fonts_are_rejected` |
| 8 | Decoration merge uses a relative join of 4 f32 ULPs (`DECO_JOIN`); real gaps (a whitespace advance) are never bridged; test `decorations_join_contiguous_f32_glyphs_but_not_real_gaps` |
| 9 | Overflow-free budget check; `free_ids` reserves the full `max_cache_entries` (capped at 1 << 20) and a failed append is counted, never silent; owner ids come from a monotonic atomic counter; test `fresh_painters_never_reuse_an_owner_and_invalid_limits_are_rejected` |
| 10 | New tests below; weak assertions strengthened (gutter labels must leave blue ink; outstanding frames are committed together, read back and compared) |
| 11 | Lean span-capacity theorem added; docs refreshed; `-vet-packages:main,rich_paint` documented for the replay build; signed zero and O(M log M) done |

Not done from finding 10: `Paint_Meta.classes` sized/justified ordering with real shaped
rows, mixed point sizes, strike and Block/Underline caret readback, patterned cropped
media, and `begin_frame` descriptor rejection still lack dedicated tests; the loose
CoreText tolerance (`mean < 24`) in `gpu_test.odin` was not re-measured.

## Ordering and clipping as implemented

Per panel, in this fixed order (empty or fully clipped operations are removed, nothing is
moved): gutter fill, then one label per **text** row with `wrap_index == 0` (number
`line + 1`); backgrounds literally or with edits; ordinary rows then sized rows (ink, then
underline, then strike per row); composition strips over `Row.marked`, then every
`Row.caret`; media slots through the callback in `raw_media` order. Glyph pens are used as
given; the pen is split into a whole device pixel and a quarter-pixel phase baked into the
raster. Masks are intersected in logical space and mapped with `metal.edge_to_pixel`.

## Proof and model scope

* `proofs/Paint.lean` (exact `Nat`/`Int`, no float): sections 1-5 as before; **1b** every
  span built by `span_append` holds 1..limit operations (`appendOp_ok`); **6** shelf regions
  stay inside the page (`take_inside`, `new_shelf_inside`), never overlap earlier regions
  (`inshelf_sound`, `newshelf_sound`), shelf bands tile the page (`Stacked`, `stacked_end`,
  `stacked_bands_disjoint`, `alloc_new_shelf_stacked`), the page budget guard cannot
  overflow (`pages_within_budget`); **7** a pinned page is never reset
  (`reset_refused_when_pinned`). The correspondence between `shelf_alloc` and these
  statements is by inspection plus `shelf_allocator_regions_stay_inside_the_page_and_never_overlap`
  (randomized, production code); it is not extracted by raven-ir.
* `paint.qnt` models pages as ledger pages with `epochs`; `reset` and `evict` raise the
  epoch only for an unpinned resident page, and `inv_epoch` states that a page pinned
  before a step has the same epoch after it. `replay/main.odin` replays traces on
  `ledger_reset` and the other production ledger procedures and compares epochs too. It
  does not model Metal, the shelf contents or the cache index.

## Tests

* `atlas_test.odin`: shelf allocator properties and rejection; fragmentation bound;
  `ledger_reset` and epochs; **A/B/A page batching and overdraw order with real readback**
  (3 flushes, 2 page switches, then 200 same-page draws in 3 flushes); small pages
  (256 x 2) under 12 words (Latin, Japanese) at 1x and 2x, pixel-identical to a roomy
  painter, with resets, bounded page count, `painter_trim`; pinned pages refuse reset and
  a new region (`.Limit`), unpinned pages reset whole; injected page-create and write
  failures leave the painter, ledger and frame consistent; the regression tests of the
  table above; the warm/cold fixture.
* Warm/cold fixture (`warm_and_cold_frames_match_pixels_and_the_warm_path_allocates_nothing`):
  the same View at 1x and 2x, cold (trimmed atlas), warm 1, warm 2; pixels equal, no raster
  or upload when warm, equal draw and flush counts, **zero painter allocations on the
  second warm frame** (tracking allocator), no leaks at destroy. It logs
  `rich_paint fixture scale=... draws flushes scissor_sets page_switches regions
  upload_bytes cold/warm1/warm2 ns cold_allocs hash` through `core:log` for the later Neon
  optimization to compare against; the full-target clip fixture asserts `scissor_sets == 0`
  (the clipped counterpart is `every_glyph_shares_the_panel_clip_scissor...`).
* Earlier tests were adapted to pages (`two_outstanding_frames...`, gutter label count,
  cache pressure).

## Deviations and open items

* "Line" unit for decorations is the visual row (unchanged, unsettled).
* Glyph pre-cull of `GLYPH_REACH` (3) font sizes is unchanged.
* Regions are never freed individually; a page reset is whole-page, so a hot glyph on a
  reset page is rastered again.
* Resets and region writes are both refused while a **submitted** frame pins the page
  (`ledger_writable`, `Stats.write_refusals`); pages of a still-open frame stay writable
  because nothing is committed yet. A miss while another frame is in flight therefore lands
  on another page. No GPU-side synchronization argument is needed for writes.
* Variable-font weights beyond the PostScript name are not reconstructed; only the system
  UI font is special-cased.
* No ITF regression was promoted; `.raven` holds no output from me.
* `mise.toml` was not edited.

## Risks that only a compiler or Lean will settle

* Settled by the coordinator's runs of rounds 3 and 4: the Odin spellings (`#load`,
  `StorageMode.Managed`, `replaceRegion`, `sync.atomic_add`, `-vet`), the Quint `inv_epoch`
  blocks and the Lean core-only tactics. Only the Round 5 additions below are unsettled.
* Lean (Round 5): `foldl_ok`, `accOk_empty`, `build_ok`, `inshelf_preserves` and
  `newshelf_preserves` use only core tactics (`induction`, `split`, `omega`, `simp`,
  `List.mem_map`, `List.mem_append`); `show` unfolds `advance` definitionally.
* Tolerances in the Round 5 readbacks (ink extents within 6 points of the layout extent,
  caret and media colors) are estimates until the first run.

## Verification (nothing here has been run by me)

From the repository root, each separately with complete logs under `.raven`:

```sh
.raven/raven lean prove odin/rich_paint/proofs/Paint.lean
.raven/raven quint check odin/rich_paint/paint.qnt
quint run odin/rich_paint/paint.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345
quint test odin/rich_paint/paint.qnt --match='.*_run$'
odin build odin/rich_paint/replay -vet-packages:main,rich_paint -out:.raven/rich-paint-replay
RAVEN_RUNNER=odin/rich_paint/replay .raven/raven quint test odin/rich_paint/paint.qnt safe 100 60 12345
odin test odin/rich_paint -vet -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-paint-default
odin test odin/rich_paint -vet -o:speed -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-paint-speed
```

A missing Metal device fails the GPU tests; it is not a skip. Report the proof scope (exact
arithmetic) separately from model coverage (ledger transitions and epochs) and from the GPU
tests (the only place CoreText and Metal behavior is observed).

## Round 4 (R3-1 .. R3-5)

Compiled and run by the coordinator after the implementer turn (67 tests passing once
R4-1 .. R4-3 were fixed); the entries below describe the code as it stands.

- **R3-1 pinned page writes.** `Ledger.sub_pins` counts the pins of Submitted frames
  (`ledger_submit` adds, `ledger_retire` of a Submitted frame subtracts; abort of an Open or
  Poisoned frame never touches it). `ledger_writable(page)` is true only at zero.
  `atlas_place` skips pages that are not writable; `atlas_write` refuses with `.Pinned`
  (counter `Stats.write_refusals`) as a defence in depth. Pages of an Open frame stay
  writable (nothing is committed), so panels of one frame still pack into one page. A miss
  while another frame is in flight opens a new page (or resets an unpinned one); with the
  budget exhausted and every page pinned the prepare fails cleanly with `.Limit`.
  `ledger_safe` checks `sub_pins` against the frames. `paint.qnt` gains `writes`, `tx_write`,
  `sub_refs`, `inv_write` and `write_run`; `replay/main.odin` gates its write counter with
  `ledger_writable` and compares `writes`. `Paint.lean` section 8 proves the gate.
- **R3-2 system UI variants.** `font_resolve` for hidden names probes the four symbolic
  trait variants of the system UI font (regular, bold, italic, bold italic) exactly as
  `rich_layout` derives them, first the variant itself, then CoreText's fallback for the
  glyph's cluster on that variant; only an exact PostScript name and size is accepted.
  A non-UTF-8 cluster is skipped instead of failing. The local `CTFontCreateForString`
  declaration is gone (core `CT.FontCreateForString`, `CF.Range`). The coordinator then
  replaced the last local declaration with core `CT.FontCreateCopyWithSymbolicTraits`
  (R4-3): `odin/rich_paint` has no `foreign` block.
- **R3-3 clip scissor.** `Sprite_Draw.scissor` is the panel clip pixel box
  (`rect_pixel_box(mask)`), identical for every glyph of a panel, so the encoder sets it once
  per sprite span. Sprite extents stay enforced by the quad and the fragment bounds test.
- **R3-4/R3-5 tests and cleanup.** New `round4_test.odin`: ledger write gate, submitted page
  refusal with placement and reset behaviour, two frames in flight where frame 2 misses and
  both readbacks match warm references (1x and 2x), system UI bold/italic at both scales,
  whitespace-only text (inkless, `CGRectNull`), shared scissor with `scissor_sets` equal to
  the sprite span count, and `atlas_write` bounds. The CoreText tolerance test now logs the
  measured mean. The remaining R3-4 matrix is Round 5.
- Not changed: `review*.md`, `mise.toml`, vendor and sibling packages. Performance tuning is
  left to Neon.

## Round 5 (R4-4, R4-5)

The implementer had no shell for `odin`, `raven` or `quint` in this turn: **nothing below has
been compiled or run.** No production code changed; only proofs, tests, the fixture log and
docs. Commands are in `tests.md`.

- **R4-5 Lean lifting** (`proofs/Paint.lean`, core tactics only). `foldl_ok`, `accOk_empty`
  and `build_ok`: every span built from a whole operation sequence holds `1..limit`
  operations (lifts `appendOp_ok` over `foldl`, the same shape as `build_expand`).
  `advance`, `inshelf_preserves` and `newshelf_preserves`: the containment invariant `hA`
  of `inshelf_sound`/`newshelf_sound` (every earlier region lies in a shelf band left of that
  shelf's cursor) holds again after an in-shelf grant (`l.map (advance s w)`) or after a new
  shelf is appended with its cursor at `w`, so the soundness lemmas now compose over any
  sequence of grants. `stacked_map_x` already covers that the in-shelf update keeps the bands.
- **R4-5 fixture telemetry.** The `rich_paint fixture` line carries `scissor_sets` and
  `page_switches`; the full-target fixture asserts `scissor_sets == 0` on the warm frame.
- **R4-5 docs.** This file and `tests.md` no longer describe pinned-page writes, a local
  `foreign` block, the removed `undo` or an un-scoped replay `-vet` build.
- **R4-4 group 1, real `rl.build` readbacks** (`round5_test.odin`, 1x and 2x):
  `aligned_rows_paint_at_the_layout_origin...` (left < center < right, ink within 6 points of
  `Row.origin_x` and the glyph advance extent), `justified_rows_stretch_to_the_wrap_width...`
  (per-row ink bands inside the layout extent, at least one non-last row reaching the wrap
  width), `sized_span_paints_a_larger_face_on_the_shared_baseline` (`Rich_Span.font_size`
  yields a second face; 32 pt ink taller, both words on their glyph baselines, two CoreText
  fonts), `overlapping_rows_follow_the_ordinary_then_sized_draw_order` (line height 12 under
  32 pt capitals; natural and "second row sized" are identical, "first row sized" moves its
  red over the blue overlap), `leading_block_row_is_unlabelled...` (block row has no blue in
  the gutter, the two text rows do, label draws equal the eligible rows) and
  `four_digit_width_line_numbers_clamp_to_the_gutter_edge` (120 lines, 24 pt gutter: "100" is
  40 pt wide, `x = max(0, 40 - advance - 5) = 0`, first gutter column keeps the fill, no label
  ink in the text column).
- **R4-4 group 2, carets and z-order.** `caret_shapes_paint_over_ink_in_their_exact_boxes`
  (Bar/Block/Underline: the box from `Row.caret` is solid cursor color, one pixel ring is not,
  Block removes black ink the bare render has, Underline is 2 points high at the row bottom)
  and `marker_edge_carets_fill_the_block_row_height_at_both_edges` (selection 0 and 3 on a
  lone block marker: exactly one caret on the block row, full row height, solid, nothing else
  inked).
- **R4-4 group 3, media.** `patterned_media_cropped_above_the_viewport_keeps_its_source_phase`
  (slot starts 20 points above the viewport; stripes anchored at the full slot top show the
  third source band first, so a squashed slot would fail; request slot/clip/clip_px exact) and
  `media_callback_state_never_leaks_into_the_next_panel_on_the_same_encoder` (media panel
  and text panel in both orders on one encoder: each half equals its isolated render).
- **Validator note for group 4.** Gekko's `validate_pass_descriptor` does not compare
  `clear_pass` with the attachment load action; only the clear color's finiteness (when
  `clear_pass` is true), target format/usage/sample count/size and attachment layout are
  checked. A test of "mismatch" must assert what the validator actually does.
- Groups 4 (descriptor matrix) and 5 (allocation-failure injection into `prepare_panel`) are
  owned by the tester turn of this round.

## Round 6 (R5 findings)

- **R5-2 `cache.odin`.** `cache_reserve` now reserves index buckets past Odin's 75 % map
  load factor (`((len + 1) * 100 + 74) / 75 + 1`), because `reserve` compares raw bucket
  capacity while a map grows at `len >= cap * 75 / 100`. `cache_insert` makes success
  explicit: after `p.index[key] = id` the key must read back with the same id, otherwise
  `entries`/`free_ids` are restored and `.Out_Of_Memory` is returned; `cache_store` frees the
  record and propagates it. A failed insert leaves its atlas region as an unreferenced hole
  until the page resets (regions are never freed individually); no pin, `regions` count or
  entry changes.
- **R5-3.** The block marker end caret is compared with the slot's actual right edge
  (`raw_media[0].rect`, viewport width), not the 100 pt media width.
- **R5-4.** `reject` aborts an unexpectedly accepted frame. Gekko accepts non-uniform finite
  scales, so `{37, 40}` moved to `accepts`; rejections use an infinite size and an
  overflowing scale (`{1e-308, 40}`).
- **R5-1** was already fixed by the coordinator. Doc nits (`-vet` in the replay command, the
  allocation-sweep comment) corrected.
- Status: written without a shell; nothing compiled or run this round. The coordinator should
  run `odin check`, the three `odin test` modes (79 tests), Lean, Quint and replay.


## Pipe tables and editor geometry

`Row_Caret.bar` distinguishes the text bar from block-edge carets. The overlay widens its paint mask toward the text clip and target edge and excludes the gutter. Layout and input method queries retain the logical caret rectangle.
