# Standalone Diagram SVG Export Review (`odin/diagram_svg`) — Round 2

## Verdict: **APPROVED**

All four findings from Round 1 are resolved and independently verified in the foreground against the Rust baseline, Lean 4 axiom audit, Odin test suite (three build modes with memory tracking), and the coordinator's `parity:diagram-svg` gate. Every check exited `0` with zero errors, zero warnings, zero leaks, zero bad frees, zero `sorry`/new axioms, and **zero byte differences** across all 53 coordinator Rust SVG exports, all 4 package golden Rust scenes (6,800 bytes), and **110,232** finite IEEE-754 `f64` bit patterns (including all exact halfway ties, subnormals, binade boundaries, and powers of 2 and 10).

No source, test, proof, or build files were modified during this review (only `odin/diagram_svg/review.md` and verification artifacts/logs under `.raven/` were written).

---

## Independent Verification Evidence

Because the `implement` and `test` steps were sandbox-blocked from invoking toolchains (`tests.md` and `implementation.md` therefore remained `NOT VERIFIED`), every Round 2 check was executed independently in the foreground from the repository root to terminal exit, with complete stdout/stderr saved under `.raven/`:

| Check | Command | Exit | Result | Log |
| --- | --- | --- | --- | --- |
| Static check / vet | `mise exec -- odin check odin/diagram_svg -no-entry-point -vet` | `0` | Clean (0 errors, 0 warnings) | `.raven/diagram-svg-session-33-review-odin-check.log` |
| Odin tests (default, `-vet`) | `mise exec -- odin test odin/diagram_svg -vet -out:.raven/diagram-svg-tests` | `0` | 44/44 passed (`2.047s`), 0 leaks, 0 bad frees | `.raven/diagram-svg-session-33-review-odin.log` |
| Odin tests (`-o:speed`, `-vet`) | `mise exec -- odin test odin/diagram_svg -vet -o:speed -out:.raven/diagram-svg-tests-speed` | `0` | 44/44 passed (`1.055s`), 0 leaks, 0 bad frees | `.raven/diagram-svg-session-33-review-odin-speed.log` |
| Odin tests (`-disable-assert`, `-vet`) | `mise exec -- odin test odin/diagram_svg -vet -disable-assert -out:.raven/diagram-svg-tests-noassert` | `0` | 44/44 passed (`3.649s`), 0 leaks, 0 bad frees | `.raven/diagram-svg-session-33-review-odin-noassert.log` |
| Raven Lean proof & axiom audit | `.raven/raven lean prove odin/diagram_svg/Svg.lean` | `0` | `axiom audit ok: odin/diagram_svg/Svg.lean (96 declarations, 63 theorems, only propext/Classical.choice/Quot.sound)` | `.raven/diagram-svg-session-33-review-lean.log` |
| Rust baseline `svg::tests::` | `MISE_OFFLINE=1 mise x rust@1.100.1 -- cargo --config "build.build-dir='$PWD/.raven/diagram-rust/target'" test --offline --locked --manifest-path .raven/diagram-rust/Cargo.toml --target-dir .raven/diagram-rust/target -p emaki-diagram-core --lib svg::tests::` | `0` | 2 passed, 0 failed, 28 filtered out | `.raven/diagram-svg-session-33-review-rust.log` |
| Coordinator parity gate | `mise run parity:diagram-svg` | `0` | `Matched 53 Rust SVG exports, including all built-in shapes and exact halfway values` + `Matched Rust Display for 68436 finite binary64 values` | `.raven/diagram-svg-session-33-review-parity-gate.log` |
| Differential `f64` Display oracle (68,436 patterns) | `.raven/diagram-svg-oracle/check_numbers` vs `.raven/diagram-svg-oracle/numbers` (Rust 1.100.1) | `0` | **0 diffs (`identical`)** across 68,436 finite binary64 bit patterns (was 17 mismatches in Round 1) | `.raven/diagram-svg-session-33-review-numbers-diff.log` |
| Extended tie & boundary `f64` stress oracle (41,796 patterns) | `.raven/diagram-svg-oracle/check_ties_extra` vs `.raven/diagram-svg-oracle/numbers` (all `±2^e ±3 ULP` for `e ∈ [-1074,1023]`, quarter/eighth multiples near `2^40..2^53`, all `10^p ±3 ULP` for `p ∈ [-323,308]`) | `0` | **0 diffs (`identical`)** across 41,796 finite patterns | `.raven/diagram-svg-session-33-review-ties-stress.log` |

---

## Round 1 Finding Resolution Audit

### 1. [High — Resolved] Exact halfway tie parity in `put_num` (`number.odin`, `xml.odin`)

- Replaced `strconv.write_float` with bounded stack-only exact decimal arithmetic (`number.odin`, `DEC_CAP :: 800`, 3 `Dec` structs on stack, zero heap allocations) plus an exact integer fast path for `|v| < 2^53` in `xml.odin:122-134`.
- Independently verified arithmetic bounds:
  - `dec_left_shift` (`k <= 60`): carry stays strictly below `2^60`, so `u64(d[i]) << k + carry < 10 * 2^60 < 2^64` (no `u64` overflow).
  - `dec_right_shift` (`k <= 60`): `n <= 2^k - 1` before `* 10 + 9`, so `n < 10 * 2^60 < 2^64` and `n >> k <= 9` (no `u64` overflow, single-digit output).
  - Maximum significant decimal digits for any finite `f64` and its doubled-mantissa midpoints is 768 (`<= DEC_CAP = 800`).
  - Integer fast path (`absv < 2^53`) is sound because float spacing is `<= 1.0` below `2^53`, making every integer its own unique shortest decimal representation; `2^53` and above go through `shortest_digits`.
  - Halfway tie-breaking (`choose_up = tail >= 5` on magnitude) matches Rust `flt2dec` (round away from zero on exact ties, preserving `-0`).
- Verified 0 diffs against Rust 1.100.1 across 68,436 + 41,796 = **110,232** finite bit patterns, all 17 Round 1 regression bit patterns in `RUST_TIES`, and the coordinator's 4 halfway-value SVG cases (`2^-25`, `562949953421312.25`, `-1125899906842624.25`, `267974754781290.625`).

### 2. [High — Resolved] Fixture-based Rust parity and Acceptance Matrix coverage (`parity_test.odin`, `testdata/`, `parity:diagram-svg`)

- **Rust byte parity**: Verified both through `mise run parity:diagram-svg` (53 full SVG exports using the built-in flowchart catalog, JSONL parsing, `edit.Session`, and `diagram_presenter`, all parsed by `xml.etree.ElementTree` and byte-matched against Rust) and through `parity_test.odin` (`rust_unit_test_scenes_match_rust_bytes`, `rich_scene_matches_rust_bytes`, whose `testdata/rust_cases.txt` and `testdata/rust_cases_driver.rs` were diff-verified identical to `.raven/diagram-svg-oracle/doc_parity/{rust_out.txt,main.rs}`).
- **Acceptance Matrix coverage** (29 new tests in `parity_test.odin` + 15 in `svg_test.odin` = 44 passing tests):
  - Geometry: `path_data_commands_and_arc_flags` (`±π`, `±(π ± 1 ULP)`, `±0`, negative radii, non-finite sweep), `flips_and_multiple_contours`, `every_arrowhead_kind_at_both_ends` (all 11×11 = 121 start/end combinations + width 3), `route_shapes_and_degenerate_routes` (orthogonal, manual, vertical, leftward, coincident), `attached_endpoints_and_fallbacks` (orthogonal avoidance, missing element/port fallbacks).
  - Scene & paint order: `paint_order_is_z_then_id_bytes_then_kind` (mixed element/connector equal `z`, UTF-8 bytewise IDs), `scene_selection_is_explicit_and_exact` (default/explicit/absent scenes, hidden/locked, negative padding), `obstacles_follow_storage_order_and_items_follow_paint_order`, skipped label slots (`clip-1-0`, `clip-2-1` in `rich_scene_matches_rust_bytes`).
  - Styles & numbers: `class_chains_longer_than_256_missing_ids_and_cycles` (300-deep chain, missing class, orphan extends; plus 270-deep chain in `parity:diagram-svg`), `all_path_fill_modes_in_full_export`, `missing_shape_dash_rules` (including explicit empty `stroke_dash_array`), `signed_zero_and_special_numbers_survive_styles`, plus 4 numeric test suites.
  - XML & parity boundary: `every_string_sink_is_escaped_and_well_formed`, `every_string_sink_rejects_invalid_xml`, `valid_boundary_text_is_accepted_in_every_sink`, `unsafe_xml_is_a_documented_parity_exception`, `wellformed_checker_accepts_and_rejects` covering all 11 string sinks (`Fill`, `Stroke`, `Cap`, `Join`, `Color`, `Font`, `Label`, `Class_Fill`, `Conn_Stroke`, `Conn_Label`, `Background`).
  - Ownership & consistency: `nil_catalog_is_an_empty_catalog`, `inconsistent_snapshots_are_rejected` (including nil allocator procedure), `allocation_failure_sweep_covers_attached_routes` (rich scene with attached orthogonal avoidance routes; every single allocation failure surfaces as `Out_Of_Memory` with 0 leaks and 0 bad frees), `scratch_is_bounded_across_many_items` (8 vs 400 elements, constant peak live allocations), `output_outlives_session_and_catalog`.

### 3. [Medium — Resolved] `validate` consistency checks (`svg.odin:230-271`)

- `validate` now checks `d.styles[i].id != g.styles[i].id` and `d.scenes[i].id != g.scenes[i].id` in addition to `elements` and `connectors`, preventing silent default-scene mismatch.
- `same_f64` compares both presence and exact `transmute(u64)` bits for `Shape_Style.stroke_width`, rejecting `-0.0` vs `+0.0`.
- Covered by negative tests in `inconsistent_snapshots_are_rejected` and `shape_style_width_must_match_catalog_bits`.

### 4. [Low — Resolved] Proof coverage and defensive checks (`Svg.lean`, `svg.odin`)

- `Svg.lean` adds `escapeCp_cases` (explicit disjunction theorem matching `design.md:58`), `Rect.Ordered` + `union_ordered`/`expand_ordered`/`encloses_ordered`/`view_ordered`, and the halfway-tie specification (`rustUp`, `evenUp`, `rust_vs_even`, `rust_eq_even_off_tie`, `rust_tie_up`). All 96 declarations / 63 theorems pass `.raven/raven lean prove` with zero `sorry` and standard axioms only.
- `path_data` (`svg.odin:481-485`) rejects non-finite `Arc_To.sweep_rad` with `.Geometry` for direct callers, covered by `path_data_commands_and_arc_flags`.
- `emit_connector` (`svg.odin:614`) returns early on latched `w.status != .Ok` before arrowhead generation.

---

## Architecture, Ownership, and Scope Verification

- **Functional parity & documented exceptions**: Line-by-line audit of `svg.odin` against `.raven/emaki-baseline/crates/emaki-diagram-core/src/svg.rs` confirms exact alignment on selection, obstacle order, paint order, bounds folding (clamped width for connector bounds vs resolved width for arrowhead painting), path syntax, `shade`, style attribute order, clip ID numbering, and XML escaping. Documented parity exceptions (rejecting non-finite numbers, malformed UTF-8, and non-XML-1.0 scalars instead of emitting malformed SVG) are consistently enforced and tested.
- **Ownership & scratch lifetime**: All scratch allocations use the caller's allocator and unwind via `defer`; `Evaluated_Shape` is destroyed per element; integer overflow is guarded in `w_reserve` and `alloc_slice`; `Owned_Svg` is an exact-size copy surviving session/catalog destruction with idempotent `svg_destroy`; both fail-at-`k` sweeps (simple and rich attached-route scenes) pass with 0 leaks and 0 bad frees.
- **Scope hygiene**: Only `odin/diagram_svg` (and `.raven/` artifacts) were modified for this task; `mise.toml` and sibling packages were untouched by `diagram_svg` work, and the coordinator's `tests/diagram_edit_oracle/svg` gate runs cleanly against the exported API.

---

## Non-Blocking Notes

1. **Stale `NOT VERIFIED` text in `tests.md` and `implementation.md`**: Both files honestly reflect that the `implement` and `test` steps were sandbox-refused from invoking toolchains. All checks listed in `tests.md` have now been run to exit `0` in this review step with complete logs under `.raven/diagram-svg-session-33-review-*.log`; the coordinator may sync `tests.md` if a passing summary is desired there.
2. **Comment nit in `xml.odin:102`**: The comment notes "the longest f64 text is 326 bytes"; for negative smallest subnormal (`-5e-324`, `0x8000000000000001`), the signed output is 327 bytes (`-0.` + 323 zeros + `5`). `NUM_MAX :: 330` still has 3 bytes of headroom and is already tested against `0x8000000000000001` in `number_buffer_is_bounded`.
3. **Checked-in golden fixture in `odin/diagram_svg/testdata/`**: Contains `rust_cases.txt` (6,800 bytes) and `rust_cases_driver.rs` (4,614 bytes), verified byte-identical to `.raven/diagram-svg-oracle/doc_parity/{rust_out.txt,main.rs}`. These are static test inputs loaded via `#load`, not generated binaries/traces.
