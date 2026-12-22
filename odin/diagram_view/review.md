# Diagram Metal View Review (`odin/diagram_view`) — R3

## Verdict: **APPROVED** *(with non-blocking follow-ups)*

All Round 3 follow-ups from R2 `review.md` have been implemented in production code, preserved every R2-approved invariant and all 49 R1/R2 tests untouched, and independently verified in the foreground from `/Users/taco/gits/tacogips/emaki`:

- `mise run test:diagram-view` exits `0` (**55/55** Odin tests + Raven Lean proof & axiom audit).
- `odin test odin/diagram_view -vet -out:.raven/diagram-view` exits `0` (**55/55** tests: `cpu_test.odin` 17, `extra_test.odin` 14, `gpu_test.odin` 8, `regression_test.odin` 10, `followup_test.odin` 6), with zero memory leaks, zero bad frees, and zero `-vet` warnings across default, `-o:speed`, and `-disable-assert` builds.
- `odin check odin/diagram_view -vet -no-entry-point` exits `0` (0 errors, 0 warnings).
- `.raven/raven lean prove odin/diagram_view/Paint.lean` exits `0` (`axiom audit ok: 243 declarations, 95 theorems`, standard axioms `propext`/`Classical.choice`/`Quot.sound` only; zero `sorry`, zero new axioms).
- Zero edits to any R1/R2 test file (`git diff --stat odin/diagram_view/*_test.odin` is empty); all 39 original R1 tests and 10 R2 regressions remain intact without weakening.
- Production sources contain zero `waitUntilCompleted`, `commandBuffer`, `blitCommandEncoder`, `renderCommandEncoder`, `endEncoding`, `->commit(`, GPUI, or Swift references; no code or files outside `odin/diagram_view/review.md` were edited by this review.

No High/blocking correctness, ownership, Metal-state, or proof-soundness defects remain. Actionable non-blocking follow-ups remain around a premature break in one Round 3 one-shot OOM test, refreshing the stale "not run" Round 3 banners in `implementation.md` and `tests.md`, and the carried-over `design.md` acceptance-matrix breadth.

---

## Verification Evidence

All commands ran in the foreground to terminal exit from `/Users/taco/gits/tacogips/emaki`, with complete combined logs saved under `.raven/`:

| Check | Command | Exit | Result | Log |
| --- | --- | --- | --- | --- |
| Full Mise gate | `mise run test:diagram-view` | `0` | 55/55 Odin tests (`434.201ms`) + `Paint.lean` axiom audit ok (`8.14s`) | `.raven/diagram-view-r3-mise.log` |
| Required Odin test gate (`-vet`) | `odin test odin/diagram_view -vet -out:.raven/diagram-view` | `0` | 55/55 passed (`274.163ms`), 0 leaks, 0 bad frees | `.raven/diagram-view-r3-test.log` |
| Required Raven Lean proof & audit | `.raven/raven lean prove odin/diagram_view/Paint.lean` | `0` | `axiom audit ok` (`243 declarations, 95 theorems`, standard axioms only) | `.raven/diagram-view-r3-proof.log` |
| Non-test static check (`-vet`) | `odin check odin/diagram_view -vet -no-entry-point` | `0` | Clean (0 errors, 0 warnings) | `.raven/diagram-view-r3-check.log` |
| Odin tests (`-o:speed`, `-vet`) | `odin test odin/diagram_view -vet -o:speed -out:.raven/diagram-view-speed` | `0` | 55/55 passed (`300.63ms`), 0 leaks, 0 bad frees | `.raven/diagram-view-r3-test-speed.log` |
| Odin tests (`-disable-assert`, `-vet`) | `odin test odin/diagram_view -vet -disable-assert -out:.raven/diagram-view-noassert` | `0` | 55/55 passed (`398.477ms`), 0 leaks, 0 bad frees | `.raven/diagram-view-r3-test-noassert.log` |

> **Note on `labels.odin:32-33`**: An initial `odin check` / `odin test` run at `23:09:15` failed with `Redeclaration of 'n' in this scope` at `labels.odin(33:2)` (`n, nok2 := checked_add(n, ...)`). `labels.odin:32-33` was updated on disk at `23:09:34` to `prefix_len, nok := ...` / `n, nok2 := ...`. Every check in the table above was executed **after** `23:09:34` (`23:09:40`–`23:10:11`) and exited `0` cleanly.

---

## Round 3 Change-by-Change Independent Audit

### 1. Checked one-shot allocation handling (`style.odin`, `labels.odin`, `frame.odin`) — **RESOLVED (production)**

- **`style.odin:143-231` (`labels_fill`, `element_labels_fill`, `sidecar_build`)**: Removed `key_scratch` (`make([dynamic]u8, 0, 64, a)`); all maps start at 0 capacity; every `strings.clone` and `map_insert` checks its error return and frees transient clones on failure, leaving any partially inserted entries owned by `Sidecar` so `sidecar_destroy` frees everything cleanly.
- **`labels.odin:17-45` (`label_key`)**: Formats the 7 numeric hex fields + separators into a stack `[192]u8` buffer (worst case `3*16 + 4*8 + 7 = 87 <= 192` bytes, cannot truncate or allocate), computes the exact total length with `checked_add` (`prefix_len`, `n <= max(int)`), and allocates once via checked `make([]u8, int(n), b.allocator)`, returning `ok = false` (`.Allocation` in `sprite_acquire` and `wrap_hard_line`) instead of a truncated key.
- **`style.odin:308-339` (`resolve_dash`) & `frame.odin:380, 516`**: Calls checked `reserve(out, len(base))` before appending, returning `(0, false)` (`#optional_ok`, keeping `len(out) == 0`) on allocation failure; both production callers check `dok` and return `.Allocation`.
- **`frame.odin:129`**: Removed the write-only `Builder.new_bytes` field.
- **Full allocation grep**: Audited every `make`/`append`/`resize`/`reserve`/`strings.clone`/`new`/`map_insert` across all 8 production `.odin` files. Every non-presizing allocation is checked; the only unchecked `make` calls with non-zero initial capacity are scratch pre-sizing hints (`scene.odin:136` `route_buf`, `frame.odin:676, 679-683` scratch arrays, `view.odin:53` `v.retired` which is later checked by `reserve` in `view_prepare:161`), and post-publish best-effort `evict_cache` (`view.odin:220`).
- **Tests**: `sidecar_build_reports_every_one_shot_allocation_failure` (`followup_test.odin:54-82`) and `resolve_dash_reports_a_failed_pattern_allocation` (`followup_test.odin:85-102`) cleanly exercise every allocation site with zero leaks. `prepare_is_atomic_under_every_one_shot_view_allocation_failure` (`followup_test.odin:109-143`) has a premature loop break — see **Finding #1** below.

### 2. NUL-safe sidecar keys (`style.odin`) — **RESOLVED**

- **`style.odin:17, 100-108, 170-203, 234-239`**: Replaced the NUL-delimited `map[string]string` + `key_scratch` with a two-level `map[string]map[string]string` (`id -> slot -> text`). `sidecar_element_label` allocates nothing on lookup, and `sidecar_destroy` frees every inner key/value, inner map, and outer key with zero leaks.
- **Note on struct keys vs nested maps in Odin**: Although R2 Follow-Up #4 suggested `Label_Key :: struct { id, slot: string }`, Odin's default `map` hashing only hashes string contents for top-level `string`/`cstring` keys; structs with `string` fields hash raw `{ptr, len}` bytes, which would cause false misses whenever lookup strings have distinct backing pointers from cloned sidecar keys. The nested `map[string]map[string]string` is the correct, idiomatic Odin choice.
- **Test**: `element_labels_with_nul_bytes_never_collide` (`followup_test.odin:150-180`) verifies `("a\x00b", "c")`, `("a", "b\x00c")`, `("a\x00b\x00c", "")`, negative lookups, and duplicate rejection (`.Bad_Input`). Passes.

### 3. Enforce candidate memory budget for empty / zero-op scenes (`frame.odin`, `Paint.lean`) — **RESOLVED**

- **`frame.odin:723-733`**: `frame_fill` checks `total, tok := candidate_total(b, 0); if !tok || total > b.v.limits.retained_bytes {return .Limit}` unconditionally on entry, before `rect_empty(b.eff)` and before drawing anything.
- **Proof (`Paint.lean:599-602`)**: `empty_candidate_within_budget` proves `chargeStep U cap acc 0 = some r → acc ≤ cap` directly from `chargeStep_sound`. Passes axiom audit.
- **Test**: `candidate_budget_is_enforced_when_the_clip_draws_nothing` (`followup_test.odin:187-214`) verifies `.Limit` + unchanged published frame/scene when `retained_bytes = retained_total + sb - 1` under an empty clip, followed by `.None` empty-frame publication when budget is restored. Passes.

### 4. Reject non-finite previews (`frame.odin`, `Paint.lean`) — **RESOLVED**

- **`frame.odin:562-576`**: `build_previews` validates `dg.is_finite` on every preview element's `x/y/w/h/rot`, `marquee_world.{min_x,min_y,max_x,max_y}`, and `preview_connector.{from,to}` before evaluating any preview, closing the pathless-shape bypass.
- **Proof (`Paint.lean:607-615`)**: `previewsFinite` and `previewsFinite_reject` prove any single `false` flag rejects the candidate. Passes axiom audit (`List.all_eq_true` works as written).
- **Test**: `nonfinite_previews_are_rejected_atomically` (`followup_test.odin:221-297`) verifies all 5 coordinate fields on a pathless (`"no-such-shape"`) preview element, NaN marquee, and Inf preview connector all return `.Bad_Input` without mutating `current` or `generation`, while a finite `"no-such-shape"` preview succeeds. Passes.

### 5. R2 Regression & Core Invariants Recheck — **PRESERVED**

- All 7 R1/R2 resolutions remain intact: unconditional full scissor restoration after `.Sprites` (`view.odin:283-318`), `Sprite_Rec.alloc` ownership (`frame.odin`, `labels.odin`, `view.odin`), read-only cache probe + single-shape wrapping in `wrap_hard_line` (`labels.odin:212-278`), conservative paint bounds for offset connector labels and rotated missing shapes (`scene.odin:105-108, 197-198`), `checked_add`/`checked_mul`, `Builder.touched` stamp rollback, pre-reserved `v.retired`, and 95 Lean theorems.

---

## Actionable Non-Blocking Follow-Ups

### 1. [Medium] `prepare_is_atomic_under_every_one_shot_view_allocation_failure` breaks early before `frame_build` (`followup_test.odin:109-143`)

- **Cause**: `scene_build` (`scene.odin:136`) pre-sizes `route_buf := make([dynamic][2]f64, 0, 8, a)` as an unchecked capacity hint. Because `pixel_fixture` has 0 connectors, failing that single call (`oa.failed == true`) is non-fatal, so `view_prepare` succeeds (`err == .None`). Line 132 then exits the sweep on `if err == .None { succeeded = true; break }`, never reaching `dg.index_upsert`, `frame_build` (which also has 6 non-fatal scratch pre-sizing `make(..., 0, cap, a)` calls at `frame.odin:676-683`), `label_key`, `sprite_acquire`, `push_sprite`, `finish_path`, or `builder_rollback`. In addition, `"Hi"` is already warm in `rig.view.cache` from line 116, so `sprite_acquire`'s cache-miss/rollback path is not exercised either.
- **Fix**: Terminate the loop on `if !oa.failed { succeeded = true; break }` instead of `err == .None`; when `oa.failed && err == .None` (a non-fatal capacity-hint miss that legitimately published), update the baseline snapshot (`cur`, `scene`, `cache_len`, `cache_bytes`) and continue. Vary the label text (or test a fresh uncached label) and include a connector + dash so the sweep actually hits `frame_build`, `resolve_dash`, `label_key`, `sprite_acquire` (miss + hit), and `builder_rollback`.

### 2. [Low] Refresh Round 3 verification status and stale notes in `implementation.md` and `tests.md`

- `implementation.md:18-60` and `tests.md:10-13` still state Round 3 was "not compiled, run or proved". Update both to reflect the verified Round 3 pass (55/55 tests, 95 Lean theorems).
- `implementation.md:73-74` and `tests.md:28-35` omit `followup_test.odin` from the Files listings; `implementation.md:124-126` still lists the now-resolved NUL-byte key collision and nonfinite preview validation as "Open"; `tests.md:73` still lists `Fail_Alloc` as uncovered.

### 3. [Low] Minor edge-case & residual hygiene items

- **Empty clip bypasses `build_previews` finiteness check (`frame.odin:732`)**: Because `if rect_empty(b.eff) {return .None}` precedes `build_previews`, a non-finite preview paired with an empty clip returns `.None` rather than `.Bad_Input`. Moving the preview finiteness check into `validate_input` (or before `rect_empty(b.eff)`) makes rejection independent of clip visibility.
- **`label_key` delimiter (`labels.odin:39-43`)**: `b.family` and `str` are joined with `'|'` without recording `len(b.family)`, so two scenes sharing a `View` whose font families contain `'|'` (`"a|b"` + `"c"` vs `"a"` + `"b|c"`) could theoretically collide in `v.cache`. Including `len(b.family)` in the numeric header closes this.
- **Carried-over R2 #2 low items**: `retained_total` (`frame.odin:160-166`), `check_scratch` (`frame.odin:208`), and `finish_path` edge bytes (`frame.odin:261-263`) still use raw `+`/`*`; `v.stats.evaluations` (`frame.odin:332`) and `v.stats.scene_builds` (`view.odin:174`) increment before publication.
- **Carried-over R2 #1 acceptance-matrix breadth (`tests.md:62-75`)**: Metal readbacks for `Even_Odd` vs `Nonzero` holes, curved/flipped/rotated shapes, selection/ports/marquee/previews, editing draft, missing-shape/connector labels, and full 3-scale x 2-zoom dash/head matrices; CPU contract tests for `Cubic_To`, `flip_y`, full ellipses, multi-contour paths, `Orthogonal`/`Manual` routing, all 9 non-`None` arrowheads, `stroke_width = 0`, negative world cells, explicit `scene_id`, locked elements; plus remaining fault-injection ceilings (`pp.inject.fail_buffer_at`, stale device, bad last sprite, aggregate path limit across text spans, explicit `spans`/`sprites`/`shaped_bytes`/`scratch_bytes`/`retained_bytes` ceilings).

---

## Rust render.rs mapping

This section maps `crates/emaki-gpui/src/kit/diagram_canvas/render.rs` to the Odin view. It records evidence only and asserts no new reviewer verdict.

- `parse_hex_color` and `shade_fill_color` map to `color.odin`, `cpu_test.odin` (`#f008` at opacity 0.5 gives alpha 0.26666668) and `extra_test.odin` (`short_hex_equals_expanded_hex_exhaustively` and `shade_boundaries`).
- `shape_fill_options` is even-odd and `overlay_fill_options` is non-zero. `frame.odin` fills shapes with `.Even_Odd` and the selection, adjust and arrowhead overlays with `.Nonzero`. No test reads the fill rule back and the readbacks in `gpu_test.odin` have no hole case, so this mapping rests on production code only.
- `selection_handles_world` comes from `odin/diagram`. `cpu_test.odin` `handle_centers_invert_exactly` checks the screen inversion and the 24 point rotate offset. `render_contract_test.odin` checks the literal Rust values (rotate handle at 50, -12 at zoom 2 and at 82, 20 after a 90 degree rotation).
- The viewport transform maps to `camera_scale_is_applied_exactly_once`. Dot grid, z and id ordering, connectors, ports, previews and labels map to `cpu_test.odin`, `interleave_test.odin` and the offscreen Metal readbacks in `gpu_test.odin`.
- Arcs map to chorded conversion in `convert.odin` (`arc_chord_count_is_monotone_and_limit_exact`) instead of GPUI `arc_to`.

Documented platform replacements. Direct RGBA replaces GPUI HSLA, Core Graphics text sprites replace `shape_text`, and a retained Metal frame replaces immediate `paint_diagram`.

Open gaps, so the parity row stays unchecked.
- The even-odd hole, curved, flipped and rotated shapes have hand-derived readbacks in `geometry_gpu_test.odin`. A frame with two same-direction contours must be clear at its center and red in the ring. A four-cubic circle must be red at 16.8 points on the diagonal and clear at the bounding box corner. A triangle must swap red and clear samples under `flip_x` and a wedge under `flip_y`. A bar must be red at both ends with `rot` 90. A start triangle head and an open end head have sampled footprints, and the open head is clear between its strokes. Each render on one rig takes a revision from its test because the revision keys the cached scene, and no package global is shared between the parallel tests.
- All nine non-None arrowhead kinds now have hand-tabulated start-alone and end-alone readbacks in `geometry_gpu_test.odin` (`each_arrowhead_kind_has_its_footprint_at_the_start_and_at_the_end_alone`). Offsets come from the Rust `arrowhead_geometry` at stroke width 4 (size 16, half width 8 at the triangle base) and mirror across both sides of the shaft. Each case checks ink on the head, clear beyond the tip and beyond the base, clear at the opposite tip, hollow interiors for Open, Diamond_Open and Circle against filled Diamond and Dot, the diamond taper and the transverse Bar. `absent_and_none_arrowheads_paint_nothing_beside_the_shaft` covers absent and None controls. `crow_foot_stem_shows_in_a_shaft_gap_where_open_has_none` uses a dash gap from back 2 to 16 so the stem is ink for Crow_Foot and clear for Open at both tips. Arrow and Triangle share one table because Rust draws them identically. The coordinator has not yet run these tests, so the sample positions are unconfirmed on Metal.
- The non-zero overlay rule for adjust handle diamonds has no independent expected pixels. It needs a test that selects one adjustable element and samples inside and outside the five point diamond, plus a hook that exercises the nonzero rule with two nested same-direction contours. Dash phase readbacks also remain open. The acceptance matrix breadth follow-up above remains open.
- The Rust paint order has not been compared command by command with the Odin frame order.

## Paint order, fill rule, dash and label evidence

This section records evidence only and asserts no new reviewer verdict. It supersedes the earlier open gaps about the diamond fill rule, dash phase and paint order. The tests are in `paint_order_gpu_test.odin` and are awaiting a coordinator run.

| Rust `paint_diagram` behaviour | Odin evidence |
| --- | --- |
| Grid, then items by (z, id), then previews, marquee and preview connector. Within an element each path fills then strokes, followed by slot labels, missing-shape name, outline, diamonds, eight squares, rotate square and ports. Within a connector the order is shaft, label, start head, end head | `frame_operations_follow_the_rust_paint_pass_one_by_one` expands the spans and compares every operation with a hand-written list of kind, color, fill rule and place |
| `shape_fill` is even-odd and `nonzero_fill` paints diamonds and filled heads | The same test reads the rule of each prepared path, which `paths.prepare` received from `frame.odin`. This covers the convex diamond that pixels cannot tell apart |
| Crossing and overlapping items, and a later item over an earlier selection | `crossing_connectors_and_an_element_paint_by_z_then_id`, `a_later_item_covers_an_earlier_selection_handle` and `grid_lies_under_items_and_previews_lie_over_them` |
| Dash lengths scale with zoom. Marquee and preview connector dashes stay [4, 3] | `dash_phase_shifts_the_pattern_and_scales_with_zoom` and `marquee_and_preview_connector_dashes_stay_four_three_at_any_zoom` compare every pixel of a dash row with a hand-written table |
| Selection squares rotate with the element and the outline joins them | `selection_squares_follow_rotation_and_outline_joins_them` |
| Connector label over the shaft and under the heads, editing draft including an empty one, missing-shape name at 12 world points | `connector_label_paints_over_the_shaft_and_under_both_heads`, `editing_draft_replaces_the_stored_label_including_an_empty_draft` and `missing_shape_name_is_painted_at_twelve_world_points` |
| A stroke miter limit below one draws | Rust hands the value to lyon unchecked. Odin used to reject the whole frame with `Bad_Input`. `stroke_style_of` now raises it to one and `a_miter_limit_below_one_bevels_the_corner_and_still_draws` reads back the bevelled corner |

Accepted platform differences.

- Text uses Core Graphics sprites in the system UI font or the sidecar family. Rust used the window text style font and GPUI line breaking, so glyph shapes and wrap points can differ. Odin wraps at whitespace and then at grapheme stops.
- Arcs are chords of the local ellipse with at most 1/16 pixel error and follow element rotation and flips. Rust passed axis-aligned radii to `arc_to`, so a rotated elliptical arc can look different.
- Visibility uses an index of conservative paint bounds instead of the hit-test index, so overhanging strokes, heads and labels of items just outside the view are still painted.
- Colors are computed as straight RGBA and filled with a 4 by 4 sample lattice, so edge antialiasing differs from GPUI.

Intended extensions from `design.md`, which change pixels compared with Rust. Odin connectors honor dash, cap and join, while Rust drew them solid with default stroke options. Open arrowheads use the connector cap and join. Elements and connectors honor `stroke_dash_offset` as the dash phase, which Rust ignored.

## Adjust diamond readback evidence

This section records evidence only and asserts no new reviewer verdict. `single_selection_paints_the_diamond_handle_and_other_selections_do_not` in `geometry_gpu_test.odin` renders two adjustable elements through the production overlay. It reads back orange at the center and arm of the diamond for a single selection, red at the corner of the 5 point square, red when nothing or two elements are selected, and the diamond moving to a newly selected element. The diamond is convex, so no readback distinguishes `.Nonzero` from `.Even_Odd` and the rule passed in `build_selection` is not proven by pixels. The row stays unchecked.
