# rich_paint test results

The coordinator ran `MTL_DEBUG_LAYER=1 mise run test:rich-paint`
on macOS. Both builds passed 42 tests with memory tracking. The initial
independent test used a reserved name and left submitted frames pinned
at teardown. It now completes submitted frames, aborts pending work and
checks that destroying the ledger succeeds.

Raven audited 88 Lean theorems and replayed two fixed and 100 sampled
traces without leaks. The runner rejected nine altered traces. Quint
found no invariant violation in 1,000 samples of up to 60 steps each.
The log for this run is `.raven/co-rich-paint-mise3.log`.

## What was added

`independent_test.odin` is new. It was written from `design.md` and the contracts of the pure
procedures, not by copying `pure_test.odin` or `gpu_test.odin`. It re-derives its oracles from the
half-open interval rule and the pixel-center rule.

| Test | Kind | What it checks |
| --- | --- | --- |
| `span_expansion_matches_unmerged_model_for_random_panel_splits` | differential | Spans, with random panel floors and run lengths, expand to a model that never merges. Run for limits 1, 2, 5 and 64. |
| `span_append_at_a_panel_floor_never_extends_the_previous_panel` | boundary | A new panel starts a span even when the index is adjacent and the kind is equal. |
| `rect_pixel_box_rejects_every_degenerate_input` | boundary | NaN, infinity, negative and zero sizes, zero or negative logical size, zero pixels, and rectangles fully outside the target. All are rejected, one valid case is accepted. |
| `rect_pixel_box_half_pixel_ties_follow_the_center_rule_at_both_scales` | boundary | Exact dyadic ties at 1× and 2×: start tie included, end tie excluded. |
| `pixel_boxes_of_a_partition_tile_the_target_exactly` | property | Three adjacent rectangles cover each pixel exactly once at 1×, 2× and 4×, with cuts that often sit on ties. |
| `pen_quantization_error_is_at_most_one_eighth_and_phase_is_in_range` | property | `whole + phase/4` is within 1/8 of the pen for 5000 pens, including negative ones. The tie at x.875 rolls into the next pixel. |
| `glyph_box_contains_the_ink_for_every_phase_and_scale` | property | The padded device box contains the shifted ink on all four sides for all 16 phases at scales 1, 2 and 3. |
| `glyph_box_limits_and_invalid_ink_are_explicit_errors` | boundary | Over 16384 pixels → `.Limit`. A bad font id, phase or scale → `.Bad_Input`. A space is an empty bitmap with no error. Gekko owns the box arithmetic, so a non-finite ink rectangle cannot be injected from here. |
| `colors_accept_only_normalized_straight_rgba` | boundary | Range edges and NaN. |
| `cache_keys_distinguish_every_raster_input` | boundary | Kind, font, glyph, both phases, both scales and every color channel each change the key. Round 3: the key holds the full f64 scale bits, so scales 1e-8 apart differ and `-0.0` equals `0.0`. |
| `ledger_rejections_leave_every_counter_unchanged` | boundary | Foreign owner, bad slot, stale generation, out-of-range and duplicate pages, and a nil page set. No pins or panels are created by rejected calls. |
| `ledger_random_walk_keeps_safe_and_matches_a_pin_model` | differential | 3000 random load, evict, begin, prepare, encode, submit, abort and complete steps. `ledger_safe` holds at every step, pins equal an independently kept reference count, and evicting a pinned page returns `.Pinned`. |
| `tiled_panels_reproduce_the_single_panel_exactly_including_the_seam` | integration, Metal | Two panels whose clips partition the target (seams 60.25, 61.5, 77.1) reproduce the single panel pixel for pixel at 1× and 2×. The fixture has Japanese, Arabic, Hebrew and translucent overlapping fills. This is stricter than the seam-tolerant check in `gpu_test.odin`. |
| `overlapping_translucent_fills_depend_on_order_and_match_source_over` | integration, Metal | Both orders match the independent source-over fold, and the two orders differ. |
| `whole_device_pixel_origin_shift_translates_the_image_exactly` | integration, Metal | A whole-pixel panel-origin shift moves the image by exactly that many pixels, so the pen phase and sprite sampling origin do not change. |
| `panels_outside_the_target_or_with_empty_masks_write_nothing` | boundary, Metal | Far right, far above, negative origin, zero clip and a clip outside the target all leave every pixel at the clear color without failing. |
| `warm_frames_perform_no_painter_allocations_and_teardown_leaks_nothing` | allocation, Metal | The painter runs on a tracking allocator. After two settling frames, a third identical frame makes zero new allocations and zero new uploads or misses, with hits increasing. After teardown no allocation is live and there are no bad frees. |

## Static review: what I checked and found

I read `types`, `geometry`, `ledger`, `plan`, `cache`, `painter`, `encode`, `raster`, `pure_test`,
`gpu_test` and `harness_test`, and checked the Gekko and `rich_layout` signatures they call.

Checked against the sources and consistent:

- `metal.emit_quads` has no default for `stats`. Callers pass it explicitly.
- `text.plan_draw`, `text.upload`, `text.validate_draws`, `text.emit_draws`, `text.baseline_y`,
  `text.scale_for_target` and the `text.Sprite` and `text.Bitmap` fields match their use.
- `rl.Row`, `Piece`, `Glyph`, `Face`, `Decoration` and `Style` fields match `plan.odin`. `Opt` is
  `{present, value}`.
- The readback pattern in `harness_test.odin` matches the other Gekko GPU tests.
- Other packages (`rich_layout/native.odin`, `vendor/gekko/text/raster.odin`) use `core:sys/darwin/CoreText`,
  so the package exists. `raster.odin` in `rich_paint` uses only the `CT.` and `CF.` bindings. The
  hand-written foreign declarations that `implementation.md` warned about are no longer in it.
- Logic traced by hand for `quantize_pen`, the ledger transitions, generation retirement, the
  expected `.Stale` and `.Foreign` results, and the existing ordering tests. I found no logic error.

Not verifiable without a compiler. Treat each as a likely first-compile failure:

1. The exact `CT.FontDrawGlyphs`, `CT.FontGetBoundingRectsForGlyphs` (`.Default` orientation constant
   and pointer argument types), `CT.FontCopyPostScriptName` and `CG.ContextSetShouldSmoothFonts`
   signatures in this Odin build.
2. `-vet` rules: shadowing and unused values in the new and old tests. I removed unused loop
   variables from the new file but could not confirm.
3. `NS.scoped_autoreleasepool()` used as a bare statement in `encode.odin`.
4. `Tracking_Allocator` field types (`total_allocation_count`, `total_memory_allocated` as `i64`,
   `allocation_map`, `bad_free_array`).

## Weaknesses and open points found in review

- **Cache free list.** `painter_init` reserves `min(max_cache_entries, 1<<20)` free-list slots and
  `cache_evict` has a comment that eviction never allocates. With `max_cache_entries` above `1<<20`
  the `append` in `cache_evict` can allocate. The default of `1<<15` is safe. Not tested.
- **`quantize_pen` has no finiteness guard.** `build_glyph` rejects values at or beyond 1e9 device
  pixels first, so production use is safe. A direct caller passing NaN or a huge pen gets an
  unspecified integer.
- **Glyph culling.** `build_glyph` skips glyphs whose pen is farther than 3 font sizes from the
  mask. This is the documented heuristic. A glyph with ink reaching farther would be dropped. No
  test builds one.
- **Gutter label culling.** `build_gutter` skips a row when its top is more than 2 label sizes
  outside the gutter mask. This is a heuristic and is untested at the edge.
- **Existing seam test.** `text_stays_inside_fractional_clips_and_adjacent_panels_share_edges`
  excludes pixels within one of the seam. Since each pixel is written by one panel the result
  should be exact everywhere, which the new tiling test asserts. If the new test fails where the
  old one passes, the seam handling is the defect.
- **Tolerances.** The CoreText comparison (mean difference below 24) and the blend tolerance of 2
  in `gpu_test.odin` are estimates, not measurements. The new tests use only exact comparisons or
  the same ±2 blend tolerance.

## Not covered

- Allocation-failure and upload-failure injection (no failing allocator is wired into the painter
  tests).
- Cache pressure with a genuine A/B/A page switch. There is no atlas, so there are no pages. See
  `implementation.md`.
- Concurrent use. The API is single-threaded by contract.
- Wrapped-line decoration parity with the Rust element, and Rust segment classes beyond the
  synthetic cases.
- Retina scales other than 1× and 2× in the GPU tests. The pure tests also use 3× and 4×.
- Allocation count on warm `prepare_panel` for gutter labels and media paths. The new test uses
  body text only.

## Commands to run, from the repo root

Run each separately and keep a full log with its exit status under `.raven`:

```sh
odin check odin/rich_paint -vet -no-entry-point
.raven/raven lean prove odin/rich_paint/proofs/Paint.lean
.raven/raven quint check odin/rich_paint/paint.qnt
quint run odin/rich_paint/paint.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345
odin build odin/rich_paint/replay -vet -vet-packages:main,rich_paint -out:.raven/rich-paint-replay
RAVEN_RUNNER=odin/rich_paint/replay .raven/raven quint test odin/rich_paint/paint.qnt safe 100 60 12345
odin test odin/rich_paint -vet -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-paint-default
odin test odin/rich_paint -vet -o:speed -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-paint-speed
```

To run only the new file's tests, add `-define:ODIN_TEST_NAMES=` with a comma-separated list of
`rich_paint.<test name>` values. A missing Metal device fails the Metal tests rather than skipping
them.

If a test fails, decide which side is wrong before touching either:

- A `tiled_panels…` or `whole_device_pixel_origin_shift…` failure points at the painter (clip or
  sampling origin), not the test.
- A `warm_frames_perform_no_painter_allocations…` failure with a nonzero count means a slab or the
  scratch list is allocating on the warm path. Print `track.allocation_map` entries added since
  the third frame to find it.
- A `glyph_box_contains…` failure on one phase would mean the raster box and the pen phase disagree,
  which would visibly shift glyphs.

## Round 3 (atlas): test status

*Historical note.* The implementer of round 3 could not run anything; the coordinator compiled and
ran that tree afterwards, and round 4 passed 67 tests in debug, `-o:speed` and `MTL_DEBUG_LAYER=1`
once R4-1 .. R4-3 were fixed. The statements below were written from reading the code and are kept
as the design record; where they speak of "unverified" behaviour, the round 4 and round 5 sections
at the end supersede them.

### Tests present for round 3

`atlas_test.odin` (written by the implementer, reviewed line by line here):

| Test | Kind | What it checks |
| --- | --- | --- |
| `shelf_allocator_regions_stay_inside_the_page_and_never_overlap` | property | 1500 random sizes on four page sizes: regions are inside the page, pairwise disjoint, `shelf_ok` holds, a refused request changes nothing, a reset page behaves as new. |
| `shelf_allocator_rejects_invalid_sizes_and_bounds_fragmentation` | boundary | Zero, negative and oversize requests → `.Bad_Input`. Mixed glyph heights keep at least 45% shelf use. |
| `ledger_reset_respects_pins_and_raises_epochs` | pure | Reset refuses pinned and non-resident pages, raises only unpinned epochs, and `evict` raises it again. |
| `page_changes_flush_batches_in_order_and_preserve_overdraw` | integration, Metal | Hand-built A/B/A draws on two pages: three flushes, two page switches, overdraw colours read back; 200 same-page draws flush as 85 + 85 + 30. |
| `small_atlas_pages_reset_and_reuse_but_match_a_roomy_painter_pixel_for_pixel` | integration, Metal | Two 256² pages against a roomy painter, 19 Japanese/Latin words at 1× and 2×: identical pixels, exactly two page creations, resets happen, no failed placement, trim releases both pages. |
| `pinned_pages_refuse_reset_and_unpinned_pages_reset_whole` | lifetime, Metal | One 64² page: pinned page refuses reset and trim, placement fails with `.Limit`; after abort the page resets whole and entries drop. |
| `page_create_and_upload_failures_leave_the_painter_consistent` | failure injection, Metal | A failed page create and a failed third region write publish nothing, leave no pins or holds, and the same frame then succeeds. |
| `fresh_painters_never_reuse_an_owner_and_invalid_limits_are_rejected` | boundary | Handles of a destroyed painter are `.Foreign` for the next one; six invalid limit sets → `.Bad_Input`; `max(u64)` budget does not overflow. |
| `leading_block_row_gets_no_label_and_classes_skip_blocks` | regression (findings 1, 2) | A block row carries no label and no class; reversed class bytes → `.Bad_Meta`. |
| `media_pairing_is_validated_without_a_provider` | regression (finding 5) | Wrong id, negative or escaping published rectangle and duplicate raw ids → `.Mismatch` with no provider. |
| `non_finite_row_geometry_and_gutter_fonts_are_rejected` | regression (finding 7) | NaN baseline under a composition strip, NaN row top under a gutter and an oversize gutter font → `.Bad_Input`. |
| `decorations_join_contiguous_f32_glyphs_but_not_real_gaps` | regression (finding 8) | Five start/advance pairs: two touching glyphs join despite f32 slack, a whitespace gap stays separate (2 quads). |
| `default_system_ui_face_resolves_and_paints` | regression (finding 6) | An empty family resolves the hidden system UI face and leaves ink at 1× and 2×. |
| `warm_and_cold_frames_match_pixels_and_the_warm_path_allocates_nothing` | allocation + fixture | Cold, warm 1, warm 2 at both scales: identical pixels, no raster or upload on warm frames, equal draw and flush counts, zero allocations on warm 2, no leak after teardown. It logs counts, bytes, timings and an FNV hash for later Neon work. |

`extra_test.odin` (added by the test implementer to close the gaps the implementer listed):

| Test | Kind | What it checks |
| --- | --- | --- |
| `begin_frame_rejects_bad_arguments_and_busy_slots_without_leaking` | boundary | nil command buffer, descriptor and target → `.Bad_Input`; zero logical width is rejected; none of this takes the single frame slot; a second open frame → `.Busy`; abort retires exactly once. |
| `sized_rows_draw_after_ordinary_rows_keeping_order_inside_each_class` | ordering | "AAAA\nBBBB": the natural order draws line 0 first. Marking line 0 as sized draws line 1's sprites first, glyph order inside a row is unchanged, and a class list that misses a row is `.Bad_Meta`. |
| `mixed_point_sizes_resolve_one_font_per_face_and_scale_the_raster` | integration, Metal | One glyph id at 12 pt and 24 pt in one row: two fonts, the larger raster is taller and wider, the larger glyph leaves more ink at 1× and 2×, nothing is drawn above the glyphs. |
| `caret_composition_and_decorations_land_on_their_exact_pixels` | integration, Metal | Caret column, composition strip over `Row.marked`, underline and strike strips from an invisible glyph read back at 1× and 2×: exact colour, exact side clearance, no strip outside its advance interval. |

### Changes made in production code (found by reading, not by failure)

- `raster.odin`: `CT.FontCreateForString` is not known to exist in this Odin build's core binding
  (the rest of the repository never uses it). It is now a local `foreign` declaration of
  `CTFontCreateForString` that uses the core `CT.FontRef`, `CF.StringRef` and `CF.Range` types, so a
  core declaration of the same symbol would be identical (the `-o:speed` collision `rich_layout`
  warns about cannot occur).
- `atlas.odin`: the nested `undo` procedure took a parameter named `p`, and `atlas_place` declared
  `pg`, `reg`, `ok`, `aerr` in three nested scopes. Both are legal only if `-vet-shadowing` ignores
  them, which I could not check. `undo` is now the file-level `page_undo_append` and the later
  declarations have distinct names.

### Static findings that remain open

- **Hold set can starve a panel.** A page used by the panel under construction is held and cannot be
  reset. A panel that touches every page and still needs room fails with `.Limit` (cache pressure
  test and `alloc_failures`). With two 256² pages the word-by-word test cannot reach this: a miss
  only fails when both pages are full and both held, and a page that lost a glyph was reset whole.
  A single panel with more distinct glyphs than the pages hold is a real `.Limit`.
- **Region leak on a failed write.** A region granted by `shelf_alloc` whose upload then fails stays
  allocated until its page resets. This is bounded and correct but wastes page space.
- **Fresh page `last_used`.** A newly created page starts at `last_used == 0`, so it is the first LRU
  victim when every page is unpinned. Harmless for correctness.
- **Concurrent writes (resolved in round 4).** Regions are no longer written into a page a submitted
  frame references: `ledger_writable` gates `atlas_place` and `atlas_write` (`.Pinned`,
  `write_refusals`), and `submitted_frames_pin_their_pages_against_cpu_writes` and
  `second_frame_misses_while_the_first_is_in_flight...` exercise it on the device.
- **Compile-level guesses** that no review can settle: `#load("atlas.metal", string)`, the Metal
  `[[flat]]` attribute on `int2` stage-in members, `MTL.StorageMode.Managed` on a managed texture
  (Gekko does the same), the Lean `omega` calls in `stacked_end` and `stacked_bands_disjoint` that
  see a conjunction containing a non-arithmetic `Stacked` fact, and the Quint `reset` action.
- **Measured thresholds are estimates:** the `blue > 6 * eligible` label ink bound, the 45% shelf
  utilisation bound and the CoreText `mean < 24` bound were not measured.
- **Dedicated tests (round 5):** patterned cropped media is in `round5_test.odin`. Gekko's validator
  does not compare `clear_pass` with the load action, so a "mismatch" test can only assert what it
  does check. The `begin_frame` descriptor matrix and allocation-failure injection into
  `prepare_panel` belong to the tester turn of round 5.

### Commands to run, from the repo root (logs under `.raven`)

```sh
odin check odin/rich_paint -vet -no-entry-point
.raven/raven lean prove odin/rich_paint/proofs/Paint.lean
.raven/raven quint check odin/rich_paint/paint.qnt
quint run odin/rich_paint/paint.qnt --invariant=safe --max-samples=1000 --max-steps=60 --seed=12345
quint test odin/rich_paint/paint.qnt --match='.*_run$'
odin build odin/rich_paint/replay -vet -vet-packages:main,rich_paint -out:.raven/rich-paint-replay
RAVEN_RUNNER=odin/rich_paint/replay .raven/raven quint test odin/rich_paint/paint.qnt safe 100 60 12345
odin test odin/rich_paint -vet -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-paint-default
odin test odin/rich_paint -vet -o:speed -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-paint-speed
```

If a Metal test fails, decide which side is wrong first:

- `page_changes_flush…` flush or switch counts off by one: `emit_sprites` batching, not the test.
- `small_atlas_pages…` pixel mismatch: a region was overwritten while referenced, or sampling bled
  across regions. Check `atlas.metal` bounds first. A prepare failure with `.Limit` is the hold-set
  case above.
- `warm_and_cold…` nonzero `allocs[2]`: a slab, index or `face_fonts` is growing on the warm path.
- `caret_composition…` colour mismatch only at 2×: pixel-box rounding differs from the half-open
  centre rule in `design.md`.

## Round 4

New file `round4_test.odin` (run by the coordinator, 67 passing): `ledger_writable_tracks_submitted_pins_only`,
`submitted_frames_pin_their_pages_against_cpu_writes`,
`second_frame_misses_while_the_first_is_in_flight_and_both_readbacks_match`,
`system_ui_bold_and_italic_faces_resolve_and_paint_at_both_scales`,
`whitespace_only_text_is_inkless_not_a_native_failure`,
`every_glyph_shares_the_panel_clip_scissor_and_it_is_set_once_per_run`,
`atlas_write_rejects_empty_and_mismatched_regions`. Quint: `write_run`, `inv_write`; replay
compares `writes`. Lean: section 8. Run the same commands as above; failures to read first:
a `write_refusals` increase in frame 2 means placement no longer skips submitted pages.

## Round 5 (implementer part: R4-4 groups 1-3, R4-5)

**Written without a shell: not compiled, not run.** New file `round5_test.odin`, every test
rendering offscreen at 1x and 2x with real `rl.build` views unless noted:

| Test | What it pins |
| --- | --- |
| `aligned_rows_paint_at_the_layout_origin_at_both_scales` | Left/Center/Right ink starts and ends within 6 points of `Row.origin_x` and the advance extent; left < center < right |
| `justified_rows_stretch_to_the_wrap_width_inside_their_row_bands` | per-row ink inside the layout extent; at least one non-last row reaches the wrap width |
| `sized_span_paints_a_larger_face_on_the_shared_baseline` | `Rich_Span.font_size` gives a second face; taller ink; both words on their glyph baseline; two CoreText fonts |
| `overlapping_rows_follow_the_ordinary_then_sized_draw_order` | rows overlap (baseline gap < 20); natural == second-row-sized; first-row-sized changes the overlap and increases red |
| `leading_block_row_is_unlabelled_and_numbers_follow_logical_lines` | block row has zero label ink, text rows have label ink, label draws == eligible rows |
| `four_digit_width_line_numbers_clamp_to_the_gutter_edge` | "100" at 24 pt is 40 pt wide: `x` clamps to 0, first gutter column keeps the fill, nothing in the text column |
| `caret_shapes_paint_over_ink_in_their_exact_boxes` | Bar/Block/Underline: solid cursor color in the `Row.caret` box, none just outside, Block covers ink, Underline hugs the row bottom |
| `marker_edge_carets_fill_the_block_row_height_at_both_edges` | selection 0 and 3 on a lone block marker: one caret, full row height, solid, nothing else inked |
| `patterned_media_cropped_above_the_viewport_keeps_its_source_phase` (synthetic view) | stripes anchored at the full slot: the clip shows the third source band first; request slot/clip/clip_px exact; nothing outside the clip |
| `media_callback_state_never_leaks_into_the_next_panel_on_the_same_encoder` | media and text panels in both orders: each half equals its isolated render |

Also: the `rich_paint fixture` log line gained `scissor_sets` and `page_switches` (and asserts
`scissor_sets == 0` for the warm full-clip frame); `proofs/Paint.lean` gained `foldl_ok`,
`accOk_empty`, `build_ok`, `advance`, `inshelf_preserves`, `newshelf_preserves`.

Commands, from the repo root, each in the foreground with its log under `.raven`:

```sh
odin check odin/rich_paint -vet -no-entry-point
.raven/raven lean prove odin/rich_paint/proofs/Paint.lean
odin test odin/rich_paint -vet -debug -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-paint-r5-debug
odin test odin/rich_paint -vet -o:speed -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-paint-r5-speed
MTL_DEBUG_LAYER=1 odin test odin/rich_paint -vet -debug -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -out:.raven/rich-paint-r5-mtl-debug
```

Where to look first if a new test fails (the tolerances are estimates):

- `justified…` with `stretched == 0`: the fixture did not make `plan_total_fit_rows` eligible
  (layout, not painter); change the text before touching the painter.
- `overlapping…` precondition failure: `rl.build` enforced a minimum row height; raise the font
  size or lower the line height. A pixel-identical A and B means `Paint_Meta.classes` did not
  reorder.
- `four_digit…` with changed first-column pixels: the label `x` clamp is missing in `build_gutter`
  or the "1" glyph has a smaller left bearing than assumed; check `fr.draws[99].origin.x`.
- `caret_shapes…` Bar width off by one at fractional carets: compare `rect_pixel_box` of the
  published caret rather than the nominal width.
- `marker_edge…` carets != 1: `rich_layout` assigns the shared edge to another row; read
  `Row.caret` of each row.
- `media_callback_state…` differences confined to the media half: the callback's scissor leaked;
  the encoder must `bind_full` after every callback.

## Round 5 (tester part: R4-4 groups 4 and 5)

**Written without a shell: not compiled, not run.** The sandbox denied every `odin`, `raven`
and `quint` call, so nothing below has been executed. New file `round5b_test.odin`.

| Test | What it pins |
| --- | --- |
| `begin_frame_validates_the_pass_descriptor_matrix_without_reserving_a_slot` | `max_frames = 1`; every rejection must leave the slot free (`ledger_idle`). Rejected: wrong pixel format (`.Metal`), 4-sample target (`.Metal`, skipped if the device cannot create it), missing `.RenderTarget` usage (`.Metal`), attachment bound to another texture or none (`.Bad_Input`), resolve texture, color 1, level, slice, depth plane, render-target width, height, array length, depth and stencil attachments (all `.Metal`), already committed command buffer (`.Metal`), NaN, zero, negative or scale-inconsistent logical size (`.Bad_Input`), NaN and Inf clear color with `clear_pass` (`.Bad_Input`). Afterwards the single slot still begins and aborts. |
| `prepare_panel_rolls_back_atomically_for_every_failing_allocation` | A wrapping allocator fails allocation number k (Alloc, Resize and their non-zeroed forms) while one cold panel (Japanese + Latin, gutter label, bar caret) is prepared, for k = 1, 2, … until nothing fails, at 1x and 2x, each on a fresh rig. Every failure must return `.Out_Of_Memory`, leave the frame slabs and the ledger frame empty, leave no pins or holds, no leaked entry ids and `live entries == len(index)`, keep `ledger_safe`, let the same frame prepare again, and then a fresh frame must render ink identical to the first fault-free render. Memory tracking (`ODIN_TEST_TRACK_MEMORY`) detects leaks. |

### What `clear_pass` validation actually does

Gekko's `validate_pass_descriptor` does not compare `clear_pass` with the load action. The test
therefore asserts the real behavior, not a mismatch error: a `.Load` descriptor with
`clear_pass = true`, a `.Clear` descriptor with `clear_pass = false`, and a NaN clear color on a
non-clearing pass are all accepted. Only a non-finite clear color with `clear_pass = true` is
rejected. If the painter should reject the load-action mismatch, that is a production change in
`begin_frame` (it can read `rpd->colorAttachments()->object(0)->loadAction()`), not a test change.

### If these fail

- Rejection with an unexpected code: `begin_frame` maps Gekko `.Metal`/`.Not_Ready` to `Error.Metal`
  and everything else to `.Bad_Input`; check the table in `vendor/gekko/text/interleave.odin`
  (`validate_pass_descriptor`, `validate_interleave_target`). A zero-size or inconsistent logical
  size may be reported by `scale_for_target` first.
- The sweep reports an error other than `.Out_Of_Memory` for some k: an allocation failure is being
  mapped to another code (look at `cache_touch`, `cache_insert`, `span_append` and the map insert
  in `cache_insert`; map inserts that fail silently would leave `live entries != len(index)`).
- Slabs not rolled back for some k: `prepare_panel` resizes back to `nq/nd/nm/ns`; a failure inside
  `ledger_prepare` after `append(&fr.panels)` is the place to look.
- `retry on the same frame` fails with `.Limit` or pinned pages: an earlier failed prepare left a
  `held` page or an unreleased pin.
- The sweep not finishing in 400 points: raise `MAX_SWEEP`; the allocation count of the cold panel
  is larger than estimated.

Commands (foreground, logs under `.raven`) are the ones listed under Round 5 above; the new tests
run with them. Focused run: `odin test odin/rich_paint -vet -debug -define:ODIN_TEST_TRACK_MEMORY=true -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -define:ODIN_TEST_NAMES=rich_paint.begin_frame_validates_the_pass_descriptor_matrix_without_reserving_a_slot,rich_paint.prepare_panel_rolls_back_atomically_for_every_failing_allocation -out:.raven/rich-paint-r5b`.


## Pipe tables and editor geometry

`caret_room_test.odin` compares renders with and without the caret at 1× and 2×. The comparison covers the reserved area, glyph pixels and the one-point edge fallback.
