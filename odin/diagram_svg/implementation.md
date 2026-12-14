# diagram_svg implementation (round 2)

Package `emaki_diagram_svg` ports `.raven/emaki-baseline/crates/emaki-diagram-core/src/svg.rs` per `design.md`. Only `odin/diagram_svg` changed. No other package, no `mise.toml`, no git write. Scratch and logs stay under `.raven`.

## Verification status of this round

**Nothing from round 2 was compiled or run.** Every command that executes a toolchain (`odin`, `mise exec/x/run`, `.raven/raven`, `rustc`, `cargo`) was refused in this session with "This command requires approval", including a bare `odin version`. Only file reads, listing and `cp` worked. Round 1's passing results (15/15 Odin tests, Lean audit, 2/2 Rust tests, 6,800-byte document parity) describe the previous code, not this tree. See `tests.md` for the exact commands the coordinator must run and what each is expected to show.

## Round 1 findings and what changed

| Finding | Change | Where |
| --- | --- | --- |
| 1 [High] halfway ties differ from Rust `f64` Display | `strconv.write_float` removed. New exact formatter: `format_f64` (xml.odin) plus `number.odin`. Values below 2^53 that are integral print as integers. Everything else expands the float, its lower and upper round-trip midpoints into exact decimals (`Dec`, 800 digits, fixed stack arrays), then takes the first digit count `n` where the truncation or the truncation plus one unit lies in the interval (bounds included only for an even mantissa). If both lie in it the nearer wins and an **exact tie rounds up**, which is Rust's `flt2dec` rule. | `number.odin`, `xml.odin` |
| 2 [High] no fixture parity, matrix gaps, stale docs | `testdata/rust_cases.txt` holds Rust's own bytes for the two `svg::tests` scenes plus the rich scene (6,800 bytes from the round-1 oracle, driver in `testdata/rust_cases_driver.rs`). `parity_test.odin` adds the whole matrix (below). `tests.md`, this file and `design.md` references are current. | `parity_test.odin`, `testdata/` |
| 3 [Medium] `validate` skipped styles and scenes IDs, `-0` vs `+0` | `validate` now also compares `styles[i].id` and `scenes[i].id`, and `Shape_Style.stroke_width` is compared by presence and exact bits (`same_f64`). | `svg.odin` |
| 4 [Low] proof polish and defensive checks | `Svg.lean` gains the escape case split, rectangle ordering through the fold and padding, and the halfway rule. `path_data` refuses a non-finite arc sweep. `emit_connector` returns the latched status before computing arrowheads. | `Svg.lean`, `svg.odin` |

## The exact halfway numbers

Rust rounds an exact decimal tie up; Go-style Ryū (Odin `strconv`) rounds it to even. All 17 bit patterns found by round 1's 68,436-pattern oracle are fixed in `RUST_TIES` in `parity_test.odin` with Rust's text, for example:

| bits | value | Rust `{}` | half-even (old Odin) |
| --- | --- | --- | --- |
| `0x3e60000000000000` | 2^-25 | `0.000000029802322387695313` | `...312` |
| `0x4300000000000002` | 562949953421312.25 | `562949953421312.3` | `...312.2` |
| `0x4310000000000001` | 1125899906842624.25 | `1125899906842624.3` | `...624.2` |
| `0xc310000000000001` | -1125899906842624.25 | `-1125899906842624.3` | `...624.2` |
| `0x42ee771782290d54` | 267974754781290.625 | `267974754781290.63` | `...290.62` |

The coordinator's `parity:diagram-svg` gate uses the same four values (`2**-25`, `562949953421312.25`, `-1125899906842624.25`, `267974754781290.625`) as element `x`. `number_matches_shortest_digits_except_exact_ties` additionally proves, over about 29,000 seeded and exponent-sweep patterns, that the formatter has the same length as the half-even digits and differs only on a tie, one unit of the last digit up. The oracle script `.raven/diagram-svg-oracle/check_numbers.odin` regenerates the full 68,436-line comparison against `numbers.rs` using the package formatter.

## API (unchanged except where noted)

`export_svg(snapshot, Options, allocator) -> (Owned_Svg, Status)`; `svg_destroy` is idempotent. A nil `snapshot.catalog` behaves as an empty catalog (every shape is missing, as with an empty Rust `ShapeCatalog`), and `Options.shape_styles` is then rejected as unknown. `validate` rejects: nil doc or geo; any count mismatch of elements, connectors, styles, scenes; any ID mismatch in those four lists; non-finite padding; unknown, duplicate or width-mismatched (bitwise, so `-0` vs `+0`) `shape_styles`. A nil allocator procedure gives `Invalid_Input`.

## Decisions

- One checked `Writer`; failure latches a `Status` and later appends are no-ops, so a failed export returns no bytes.
- Scratch (items, obstacles, class chain, route storage, flatten arrays, evaluator scratch) uses the caller's allocator and is released before return. `scratch_is_bounded_across_many_items` measures peak live allocations for 8 versus 400 elements and requires them not to grow.
- The number formatter allocates nothing: three `Dec` values and small buffers live on the stack (about 2.5 KB). A shift that would exceed 800 digits sets `overflow` and `put_num` reports `Geometry`; this cannot happen for any finite f64 (at most 770 digits).
- Parity exceptions are unchanged and documented in `svg.odin` and `design.md`: non-finite numbers, malformed UTF-8 and characters outside XML 1.0 are rejected (`Invalid_Input`, `Geometry`, `Invalid_XML`) where Rust would print `NaN`/`inf` or copy the bytes through and produce malformed XML. Tests: `every_string_sink_rejects_invalid_xml`, `unsafe_xml_is_a_documented_parity_exception`.
- `testdata/` holds two checked-in inputs, not build output: Rust's bytes for the three fixtures and the Rust driver that produced them. They are copies of `.raven/diagram-svg-oracle/doc_parity/{rust_out.txt,main.rs}`. Delete them with `parity_test.odin`'s `RUST_CASES` use if the coordinator prefers `.raven`-only data.

## Test matrix (all in `parity_test.odin` unless noted)

| Matrix row | Tests |
| --- | --- |
| Rust unit tests | `rust_unit_test_scenes_match_rust_bytes` (CASE1, 2A, 2B), plus `svg_test.odin` originals |
| Rich scene vs Rust bytes | `rich_scene_matches_rust_bytes`: rotation, flip, quad/cubic/arc/close, lighten and darken-less, class cycle, attached orthogonal avoidance, manual waypoints, missing shape, hidden, skipped label slots (`clip-1-0`, `clip-2-1`), all five metacharacters |
| Numbers | `number_exact_halfway_ties_round_up_like_rust`, `number_extremes_and_specials_match_rust`, `number_matches_shortest_digits_except_exact_ties`, `number_buffer_is_bounded` |
| XML | `every_string_sink_is_escaped_and_well_formed` (fill, stroke, cap, join, color, font family, element label, class fill, connector stroke and label, background), `every_string_sink_rejects_invalid_xml`, `valid_boundary_text_is_accepted_in_every_sink`, `unsafe_xml_is_a_documented_parity_exception`, `wellformed_checker_accepts_and_rejects` |
| Consistency | `inconsistent_snapshots_are_rejected`, `shape_style_width_must_match_catalog_bits`, `nil_catalog_is_an_empty_catalog` |
| Geometry | `path_data_commands_and_arc_flags` (flags at ±π, just above and below, ±0, negative radii), `flips_and_multiple_contours`, `every_arrowhead_kind_at_both_ends` (121 start/end combinations plus width 3), `route_shapes_and_degenerate_routes`, `attached_endpoints_and_fallbacks` |
| Order and scenes | `paint_order_is_z_then_id_bytes_then_kind`, `scene_selection_is_explicit_and_exact`, `obstacles_follow_storage_order_and_items_follow_paint_order` |
| Styles | `class_chains_longer_than_256_missing_ids_and_cycles`, `all_path_fill_modes_in_full_export`, `missing_shape_dash_rules`, `signed_zero_and_special_numbers_survive_styles` |
| Ownership | `output_outlives_session_and_catalog`, `allocation_failure_sweep_covers_attached_routes` (every allocation of the rich scene), `scratch_is_bounded_across_many_items`, plus the round-1 sweep, `writer_checks_sizes` and idempotent destroy |
| Svg.lean | escape distribution, case split and safety; rect fold enclosure and ordering; the halfway rule |

Hand-derived expectations that were never run (fix the test or code only after running): the flip path strings in `flips_and_multiple_contours`, the contour string `M0 0 L100 0 Z M0 100 L100 100 Z `, the `-0.5 -0.5 511 11` view box, the `fill=` colours of the six fill modes (`#999999`, `#4d4d4d`, `#666666`, `#b3b3b3`), the `peak < 64` bound, and the all-allocation-failures-are-`Out_Of_Memory` assumption through `route_connector`.

## Known limits

- Byte parity with a richer Rust catalog needs `shape_styles` (the projection keeps only the width).
- Peak memory is about twice the output size (growable buffer plus final copy).
- Formatting cost: non-integral values use exact big-decimal arithmetic (microseconds each). Integral values below 2^53, the common case for coordinates, skip it.
