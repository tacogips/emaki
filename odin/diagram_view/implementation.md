# emaki_diagram_view implementation notes

Package `emaki_diagram_view` (darwin only, every file begins `#+build darwin`).
Scope: only `odin/diagram_view/`. No other file, `mise.toml`, dependency, vendor
source or generated artifact outside `.raven` was touched.

## Status (read first)

Round 1 was reviewed independently (`review.md`): `odin test odin/diagram_view -vet
-out:.raven/diagram-view` passed 39/39, `odin check ... -vet -no-entry-point` was clean and
`.raven/raven lean prove odin/diagram_view/Paint.lean` passed (54 theorems, standard axioms
only). The coordinator confirmed the 39 original tests.

Round 2 was independently verified (`review.md` R2): `mise run test:diagram-view` passed with
49/49 Odin tests and the `Paint.lean` axiom audit (92 theorems), also under `-o:speed` and
`-disable-assert`.

### Round 3 (this session): follow-ups of `review.md` R2

**Round 3 edits were written without being compiled, run or proved.** The shell refused
approval for `odin`, `mise` and `.raven/raven` (and for python and heredocs), so the edits
were written and cross-checked by eye only. R2's 49 tests were not edited. Changes:

- **Checked one-shot allocation** (`style.odin`, `labels.odin`, `frame.odin`):
  `labels_fill` and the new `element_labels_fill` clone with checked results and return
  `.Allocation` with everything copied so far owned by the sidecar; `label_key` formats its
  numeric header into a stack buffer and does one checked exact-size `make`, returning
  `ok = false` (callers return `.Allocation`) instead of a truncated key;
  `resolve_dash` reserves its output first and returns `ok = false` (`#optional_ok`, so
  existing single-value callers compile unchanged) and both `frame.odin` callers return
  `.Allocation`. The write-only `Builder.new_bytes` was removed.
- **NUL-safe sidecar keys**: element labels are `map[id]map[slot]text`; no encoded key and no
  `key_scratch`, so `("a\0b","c")` and `("a","b\0c")` cannot collide and lookup allocates
  nothing. (A struct key was avoided on purpose: Odin's default hashing of string fields in a
  struct key was not verified in this session.)
- **Candidate budget for empty scenes**: `frame_fill` checks `candidate_total(b, 0)` against
  `limits.retained_bytes` before the empty-clip early return.
- **Nonfinite previews**: `build_previews` validates `x y w h rot` of every preview element,
  the marquee and the preview connector before any evaluation (`.Bad_Input`).
- **Paint.lean**: `empty_candidate_within_budget` (from `chargeStep_sound` with zero extra
  bytes) and `previewsFinite_reject`. Not yet checked by Lean.
- **Tests** (`followup_test.odin`, 6): one-shot sidecar failure at every allocation point,
  `resolve_dash` pattern allocation failure, atomic `view_prepare` under a one-shot failure at
  every view allocation, NUL-colliding labels, empty-clip candidate budget, nonfinite
  previews.

Unverified, run from the repository root in the foreground:

```
mise run test:diagram-view
# equivalent to
odin test odin/diagram_view -vet -out:.raven/diagram-view
.raven/raven lean prove odin/diagram_view/Paint.lean
```

Expected first-run risks: `&dst[e.id]` / `inner^[...]` map-pointer syntax in `style.odin`,
`-vet` findings in `followup_test.odin`, the `List.all_eq_true` step in
`previewsFinite_reject`, and that a failure inside Metal or Gekko under the one-shot allocator
maps to an error other than `.Allocation` (the prepare-atomicity test accepts any error).
Keep the original tests unchanged; none was weakened.

## Files

- `types.odin` public types, `Limits`/`DEFAULT_LIMITS`, `Error`, constants.
- `color.odin` hex parsing (opacity applied once), HSL and fill shades.
- `style.odin` sidecar (copied maps keyed by id), style resolution, dashes.
- `convert.odin` world projection (camera scale applied exactly once), path conversion.
- `scene.odin` paint-bounds spatial index over the `Diagram_Doc`.
- `frame.odin` frame builders, checked u64 helpers, span sequence, whole-array validation.
- `labels.odin` Gekko text sprites, refcounted bounded cache, wrapping.
- `view.odin` `View`, `view_prepare`, `view_encode`, completion, picking.
- `Paint.lean` proofs: ordering, spans, limits, scissor, handle inverse.
- `harness_test.odin`, `cpu_test.odin`, `extra_test.odin`, `gpu_test.odin`,
  `regression_test.odin` tests and oracle.

## Round 2: the seven review findings

1. **Scissor leak (High).** `view_encode` no longer tracks a `narrow` flag. Every sprite
   span ends with `setScissorRect(full)`, so an all-invisible path span (which issues no
   setter) or a quad span never inherits a sprite scissor. Test:
   `sprite_scissor_never_leaks_into_quads_after_sprites_or_invisible_paths` (Metal readback
   at 1x, 2x, 1.37x with the crafted order Sprites, invisible Paths, Quads, Sprites, Quads).
   Proof: `afterSpan`, `seen_full`.
2. **Allocator ownership (High).** `Sprite_Rec.alloc` records the creating allocator;
   `new(Sprite_Rec, a)`, `free(rec, rec.alloc)` everywhere (`rec_release`, failure paths).
   Test: `sprite_records_are_allocated_and_freed_with_the_view_allocator` (dedicated
   tracking allocator for the view, prepare under one `context.allocator`, destroy under
   another).
3. **Long-line wrapping (High).** `wrap_hard_line` probes the cache read-only, shapes the
   hard line once and either hands the shaped line to `sprite_acquire` (it fits) or wraps
   directly from the shaper's stops. The unwrapped line is never rasterized, uploaded or
   cached unless it fits, so a paragraph wider than `text.MAX_BITMAP_DIM` at 2x wraps into
   valid small sprites. Test: `long_hard_lines_wrap_without_materializing_the_unwrapped_line`.
4. **Paint bounds (High).** `scene_build` unions the routed `label_pos` (with
   `label_offset`) into the connector box and rejects a nonfinite anchor;
   `shape_paint_bounds` unions the unrotated box of a missing shape. Tests:
   `paint_index_covers_the_offset_connector_label_anchor` (index query and a real
   prepare), `paint_index_covers_the_unrotated_box_of_a_rotated_missing_shape`.
5. **Budget and rollback hygiene (Medium).**
   - `checked_add`/`checked_mul` guard `charge`, payload sizes, scene bytes and the grid
     product; `candidate_total` counts the candidate scene while both scenes are live;
     `scene_build` rejects a scene above `retained_bytes`.
   - Cache hits that raise `used` record the old stamp in `Builder.touched` and
     `builder_rollback` restores it. Telemetry counters (`sprite_hits`, `sprites_made`,
     `paths_built`) are held in the builder and added only on success.
   - `view_prepare` reserves `v.retired` to `limits.generations + 1` before building, so
     the publish step cannot allocate.
   - `resize(&route_buf, ..)` is checked; label bytes are checked against the limit before
     each copy (`labels_fill`, `draw_label`); an open arrowhead without a stroke is skipped
     before `conv_world`.
   - Not changed: `strings.builder_init`/`make` inside `style.odin` helpers still follow
     the existing copy-then-fail pattern (the sidecar is destroyed on any error).
6. **Proof correspondence (Medium).** `Paint.lean` section 4 adds `pushSp`/`flatSp`/
   `spansOf` (coalescing reproduces the flat sequence, non-empty spans, span count at most
   operation count, per-kind totals), `addOk`/`chargeStep` (the guard used in Odin),
   `afterSpan`/`seen` (scissor) and the end-to-end `handle_inverse`, `rotate_displacement`
   and `rotate_screen_distance_sq` (rotation included).
7. **Acceptance gaps (Medium).** New Metal readbacks: path, text, path order
   (`labels_interleave_with_later_translucent_paths_at_every_scale_and_zoom`, all 3 scales
   x 2 zooms) and multi-line Unicode (`multiline_unicode_labels_match_independent_placement`,
   `oracle_label` gained `idx`/`count` for independent line placement). See `tests.md` for
   what remains open.

Low findings: `miter_limit < 1` was rejected in `fields_valid`. It is now accepted and
`stroke_style_of` raises it to one, so every corner bevels. Docs refreshed. Open: the NUL-byte key collision of `element_labels`, nonfinite
preview element validation, and the label tolerance (kept at 3, see `tests.md`).

## Behaviour and ownership

- `view_prepare` builds a candidate frame, validates it, then publishes by one owner swap.
  Any failure rolls back; the published frame, the cache and its stamps are untouched.
- Unchanged key and matching scene reuse the generation with no work.
- At most `limits.generations` generations; `in_flight` counters give `.Busy`, never a wait.
- `view_encode` validates everything before emitting, uses one borrowed encoder, restores
  the full scissor, never waits or reads back, and materializes nothing new.
- Painter order is preserved: spans are coalesced only when adjacent and alike.

## Deviations and assumptions

- Screen-fixed overhang (handles, ports, labels) is covered by padding the index query by
  `SCREEN_PAD_PT / zoom`; connector text and element labels use fixed boxes (`LABEL_BOX_PT`).
- Pixel oracle: 4x4 lattice, per-draw rounding, tolerance 2 (3 for labels); untouched pixels
  must match exactly.
- Lean proofs use core only (`omega`), no Mathlib, `sorry` or axioms.


## Pipe tables and editor geometry

`label_lines` prepares text before the connector stroke. Segment clipping supplies only the portions outside the label box. Each disconnected path resumes with the dash phase at its original route distance. Arrowheads are drawn after the label.
