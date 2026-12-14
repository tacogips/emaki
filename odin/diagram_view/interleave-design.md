# Batching prepared diagram labels

Design for macOS Metal, Odin dev-2026-12 and Gekko 4d090b4. The decision to ship remains open. Both routes already use one host render encoder. The potential saving is fewer inline vertex uploads within an existing sprite span.

## Invariants and field ownership

For every frame accepted by the current preflight, expanding the batches must yield the original sequence of operations. At each sprite draw the shader must see the same constant bits, texture, four corners and pixel scissor. Even an invisible path span is a boundary. Translucent overlap makes reordering observable.

| Owner | Fields and obligations |
|---|---|
| Builder and label preparation | Keep `frame_build`, `push_sprite`, cache keys, visibility and charging unchanged. Use the actual per-axis f64 pixel/logical ratios from `text.scale_for_target`. Keep the original `floor(baseline * scale + 0.5)` plus bearing, including negative coordinates. |
| Frame | Owns ordered spans and typed arrays. Each stored `Sprite_Op` holds one record reference. Its `consts` describes the full sprite and its half-open `scissor` is authoritative, including a narrower valid prepared override. Copy the NDC rectangle, integer origin and size verbatim. Convert only right and bottom to extents by subtraction. |
| View and cache | The cache holds its own record references. Preserve build rollback, eviction, publication, retained byte limits and retirement. No extra reference, persistent staging array, GPU buffer or change to public fields. |
| Host | Supplies a live exclusive encoder with full viewport, default raster state and matching single-sample BGRA8Unorm attachment independent of sprite storage. Owns the pass, command buffer and completion. Keep renderer and painters alive through view teardown. |
| Encode call | Borrows frozen frame data, textures and pipeline. Owns only bounded stack scratch. Metal copies inline bytes during the setter. No heap allocation, shaping, upload of textures, waiting or ending the encoder. |

Keep `view_encode` checks in order before any setter. Preserve readiness, nil encoder, target and device errors, then whole-frame validation of typed tiling, all records, dimensions and scissors, including the last tail. Empty work returns success with nil submission and no setters. Validate the entire path array once before emitting any work so split spans cannot reset its budget. Preserve path error mapping and full-scissor restoration on unexpected emission failure. No new fallible operation after preflight.

Restore full scissor after **each** sprite span and on normal nonempty exit. A following invisible path may set nothing and quads inherit scissor. Leave other bindings dirty as today. Only successful nonempty encoding increments `in_flight` and `stats.encodes` once. The host calls `view_submission_done` exactly once per submission after completion, including terminal GPU failure. Balance abandoned unsubmitted work only once it cannot execute. Reap retired frames at zero outstanding submissions. Drain all submissions before `view_destroy`, which never waits. Keep per-op releases in `frame_destroy` and final texture destruction in `rec_release`.

## Decision criteria before implementation

Use paired percentage change `100 * (B - A) / A` per sample. Predeclare these proposed thresholds for each scale in each of two independent runs.

- Dense labels must reduce median paired CPU encode time by at least 5%, with improvement in both order strata. Require fewer actual sprite uploads.
- Singleton, mixed and no-label controls must stay within 3% median CPU slowdown. Every case must stay within 5% median GPU slowdown and 10% CPU and GPU p95 slowdown, comparing route p95s. Report improvements and regressions separately by case and scale.
- Require exact pixels, one render pass, identical draw counts and constant byte totals, zero encode heap allocations, unchanged retained payload and no new persistent Metal resources. Reject leaks, invalid frees, validation diagnostics, missing samples or skipped checks.
- If evidence is incomplete, noisy enough to reverse the decision, or any gate fails, keep the scalar production path. Upload counts alone cannot justify adoption.

## Smallest candidate

Gekko's `text/interleave.odin` exposes `emit_draws` for logical draws with an actual target texture. Diagram view receives a `paths.Target` and already planned ops. Reconstructing logical clips would discard prepared overrides and risk another rounding step. The private emitter in `text/painter.odin` and `text/sprite.metal` show how to batch directly with the existing public constants and pipeline.

Change only the sprite emission branch and a package-private helper in `interleave*.odin`. Keep the pipeline bind once per span. For a singleton upload directly from its constants and draw at vertex zero. Put multi-record scratch in the multi-sprite helper so singleton spans need no packing.

1. Start at the validated span's first op with its count remaining. Take `k = min(remaining, 127)` while positive. Gather only the k constants into a local aligned array of `text.Sprite_Constants`. Adjacent ops have other fields between their constants. Never upload a raw range of ops.
2. Issue one slot-zero `setVertexBytes` for the initialized prefix. Assert at compile time the 32-byte stride, 16-byte alignment, offsets 0/16/24 and 4064-byte maximum below 4096. The cap mirrors a private vendor constant. Recheck the ABI on pin changes.
3. For each local index j in order, bind the original op's fragment texture at zero and its exact scissor. Draw a four-vertex triangle strip at `NS.UInteger(4*j)`. The shader uses `vid >> 2` and `vid & 3`. Restart j at zero on every upload, including a one-record tail. Keep texture and scissor setters per draw to isolate the upload change.
4. Advance by k and subtract k from remaining. The validated end bounds every addition by the array length. The largest vertex ID is 507. Restore full scissor at the span boundary.

For sprite span lengths n, A uploads Σn times and B uploads Σ⌈n/127⌉ times. Both draw Σn sprites and transfer 32Σn constant bytes. A 255-op span needs three uploads. 255 singleton spans still need 255.

## Proof and regression plan

Before changing production emission, model the same take/drop recursion in `Interleave.lean`. Prove termination, empty input, positive bounded chunks, exact flattening with original indices and payloads, and the ceiling upload count. Lift flattening over tagged spans with non-sprite operations fixed. Prove for j below k and corner c below four that `(4*j+c)/4 = j`, the remainder is c, and the record and byte accesses fit. Relate natural-number offsets to the preflight bounds above. Preserve the existing `Paint.lean` tiling and scissor arguments. No placeholders or new axioms. Run `.raven/raven lean prove odin/diagram_view/Interleave.lean` explicitly since the existing task names only Paint. This is a proof model without a runtime Lean dependency. Native tests cover ABI, floating point, lifetimes and Metal.

Add separate `interleave*_test.odin` files. Exercise 0, 1, 2, 126, 127, 128, 254 and 255, nonzero starts, repeated and changing textures, different clips across chunk boundaries and alternating paths, sprites and quads. Check source order and actual upload sizes and starts against an independent scalar oracle. Corrupt the final record, scissor and span range separately and exercise stale target, bad encoder and path budget failure. Check original errors, untouched encoder on preflight failure, nil submission and unchanged counters. Cover multiple outstanding submissions, replacement, cache eviction, reverse completion and teardown with allocator tracking.

With `MTL_DEBUG_LAYER=1` compare A and B offscreen after identical clears and successful completion. Blit to aligned buffers outside timing and compare all four bytes of every active pixel, excluding row padding, at 1x and 2x. Report first differing coordinate, BGRA values and mismatch count. Require visible label coverage and a sentinel quad after a narrow sprite and invisible path. Include overlapping translucent paths, multiline Unicode, one-pixel prepared overrides, negative origins and half-pixel ties on both sides. Add fractional scale 1.37 with independently rounded dimensions to expose axis drift. Keep all existing tests and tolerances unchanged. A/B parity allows zero differing bytes.

## Measurement and evidence

Follow `vendor/gekko/text/bench_interleave/main.odin` for timing and readback. Replace its split/shared comparison with scalar/batched on the same prepared generation. Use a same-package benchmark test or a thin `bench_interleave/` driver. Keep the original scalar loop as a benchmark-only reference. Select the route once per encode in a benchmark build with common preflight, span traversal, state restoration and submission accounting. Exercise the production candidate directly. Avoid public switches and per-draw timing hooks.

- Prepare deterministic visible scenes at both scales. Include a dense multiline run of at least 255 visible sprites, the same sprite count in singleton spans separated by real geometry, mixed short and long spans, and geometry alone. Record actual span histograms and reject fixtures that miss their intended distribution. Freeze inputs, viewport, clear, target, device, queue, textures and path resources within each pair.
- Build with `-vet -o:speed`. After validation, time with `MTL_DEBUG_LAYER=0`. Warm 30 pairs then measure 120 alternating AB/BA pairs per case and scale per run. Use fresh command buffers and autorelease pools. Time real CPU encoding with monotonic ticks around the same pass creation, view encode and endEncoding sequence. Exclude preparation, commit, wait, readback and cleanup. Submit one at a time. Require Completed and finite positive increasing GPUStartTime and GPUEndTime. Use their difference for GPU time. No blits in timed command buffers.
- Retain raw pairs, order, per-route median and p95, paired deltas and failure counts. In matched instrumented runs count actual pass opens, draws by kind, sprite constant calls and bytes at issue sites. Separate preparation texture uploads. Measure allocator calls and peak live bytes, frame/cache/retired charges and device currentAllocatedSize before and after warmed runs and after draining. Report stack payload separately and distinguish driver pool fluctuations from owned memory.
- Run the existing diagram-view suite under validation, both Raven proofs and the new benchmark. Run `mise run test` for implementation integration where its wider writes are authorized. It builds outside this design scope. Use foreground commands only. Store binaries, raw data and complete stdout/stderr logs under `.raven/`. Record command, device, OS, compiler, flags, validation mode, final exit status and complete log path per check. A truncated log or missing Metal device is inconclusive.

This design records no runtime results. No optimization is accepted yet.
