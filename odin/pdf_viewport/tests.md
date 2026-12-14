# PDF viewport tests

## Status

Run `mise run test:pdf-viewport` to repeat the verification. The second
round passed 32 tests in both builds, 8,192 bitwise Rust comparisons per
build and the 89-theorem Lean audit. It covers the adjacent binary32
values around 635, the height map at page ten and the scrollbar inverse
at the top, middle and bottom of its range.

## Files

- `pdf_viewport_test.odin`: ports of the seven Rust tests, the
  `reader_lod_and_quad` assertion, Bukko pruning and `page_bounds_for` cases,
  plus pathological-number cases (written by the implementer).
- `pdf_viewport_differential_test.odin`: independent tests added in this step.

## Independent coverage added

| Test | Oracle or property |
| --- | --- |
| `rounding_helpers_match_f64_oracle` | `fceil` and `fround` against exact f64 floor/ceil, bit-exact including the sign of a zero result. Every 4099th f32 bit pattern (about 1M values), halfway neighbourhoods for 0.5…4095.5 in both signs, and the 2^23 boundary. |
| `sat_u32_matches_f64_oracle` | The Rust `as u32` cast against an f64 model, same sweep, plus exact 2^32 edges. |
| `min_max_follow_rust_nan_and_zero_rules` | Single-NaN, infinity and signed-zero tie policy. |
| `keep_window_matches_set_model` | 20,000 random cases checked against a covered-set model, including coverage and `last < n`. |
| `keep_window_extremes_and_prefix_invariant` | Prefix monotonicity, count 1 and M, input not modified. |
| `retention_and_pruning_match_i64_model` | 50,000 edge-biased cases for retention saturation and pruning, with absent keep. |
| `stable_filtering_partitions_keys` | Keep and prune partition the keys and keep ascending order. |
| `key_page_matches_i64_model` | All pairs of 15 edge pages and counts, with non-matching key strings. |
| `fit_width_zoom_is_monotone_and_close_to_f64_model` | Range, monotonicity and within ±1 of an f64 model on 26,000 widths. |
| `retina_width_stays_in_bounds_over_grid` | 14×14×11 grid including NaN, infinities, negatives and signed zero: result in [1,4096] and within ±1 of an f64 model. |
| `dpi_sweep_is_bounded_by_documented_formula` | Bounds [18, 864] and bit-exact order of evaluation. |
| `page_lod_width_matches_f64_model_on_exact_inputs` | 80,000 exact inputs. |
| `scrolled_matches_model_over_grid` | Model plus range-preservation and downward-monotonicity properties, infinite deltas. |
| `scrollbar_geometry_is_inside_padded_track` | Thumb inside the padded track, monotone in scroll, absence boundaries. |
| `clamp_scroll_x_properties` | Limit, idempotence, identity inside the limit, +0 for fitting pages. |
| `key_scroll_delta_step_is_at_least_floor` | Bit-exact step over about 520k viewport heights including NaN and infinities. |
| `integration_viewport_pipeline_over_real_heightmap` | Visible pages from `page_bounds_for`, then `keep_window`, retention, pruning, scroll limits, scrollbar ends and keys against a real heightmap. |
| `page_bounds_for_zoom_and_horizontal_sweep` | Width and horizontal centring bounds across zooms and scroll values, slot-start semantics, extrapolated pages. |
| `all_queries_are_allocation_free` | Tracking allocator over every public procedure, including a sparse 4-billion-line map. Requires zero allocations, unchanged inputs, revision and line starts. |
| `sparse_large_map_queries_use_overrides` | Override heights, the height floor of 1 and the exact override delta in `scroll_limits` on a 4-billion-line map. |

## Change made while reviewing

`fround` returned +0 for inputs in (-0.5, 0), where Rust returns -0. This was
not observable through `fit_width_zoom`, but it broke bit-exactness of the
private helper, so it now keeps the sign of the input. The new oracle test
checks it.

## Numeric scope

The signed-zero tests use the arm64 Darwin tie policy. The separate f64
model allows a one-unit difference for rounding in the zoom and Retina
tests. The Rust comparison uses exact bits.
