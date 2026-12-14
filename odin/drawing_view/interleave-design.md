# Drawing view Metal optimization review

## Decision and invariants

Keep the indexed implementation until a candidate passes the gates below. Try rectangle fills first. A fully clipped fill can split two path spans even though Gekko issues no quad draw. Text has a separate opportunity after rasterization. Neither observation establishes a speedup.

The reference is the coordinator index from session 79. The build.odin blob is `310b7f3b0325f131b6c17023611ad7052420d9b8`, frame.odin is `545de83f8b491b9244ed3219d90a799e144504cf` and Gekko is `4d090b43ff21464c8ff892d182c49d59803980af`. The baseline log lists the other indexed blobs. No API, window, dependency, shader, CPU geometry or lifecycle transition changes are proposed.

1. Validate geometry and the entire document and preview before any empty-scene shortcut. Preserve error categories, validation order, checked arithmetic and inclusive ceilings. A miss cannot hide invalid UTF-8, nonfinite values, excessive widths, commands, line positions, raster dimensions or an exhausted budget. Failure releases the candidate and leaves the prior slot and serial intact.
2. Paint the grid, then shapes in document order with fill before stroke and selection immediately after its owner. Later shapes can cover selection. Preview is last. Remove only operations whose contribution is empty. Never sort by kind, texture or opacity. Every surviving draw retains its original coordinates, clip, color and relative position.
3. Each range has positive count and starts at the next unused index of its kind. Together they cover each typed array exactly once. Preserve aggregate path validation across all ranges and preflight the entire frozen payload before the first setter, including invisible entries and overflow tails.
4. Preserve ticket behavior independently of pixel visibility. Today a retained but invisible fill or sprite can make an otherwise empty frame issue a ticket. A genuinely empty frame leaves the encoder untouched and returns zero. Keep that distinction, including at serial exhaustion. Post-setter failure restores full scissor and returns the live ticket.

## Field ownership and lifetime

| Owner | Fields and obligations |
| --- | --- |
| Window | Owns painters, renderer, device lifetime, attachment, command buffer and active encoder. Supplies the matching target, full viewport and default raster state. Keeps resources valid through completion. Only the host opens and ends passes, submits or discards. |
| Builder | Borrows input during prepare. Owns command scratch and the unpublished candidate. Line and bitmap die on every exit from build_line. Counters belong to this preparation only. |
| Payload | Stores allocator, borrowed painters/device and target by value or reference as today. Owns quads, ranges, draw arrays and stable prepared path and sprite allocations. Draws borrow only those stable objects. No borrowed document, preview, encoder or bitmap escapes. Release all acquired resources exactly once, including on append failure. |
| Storage.slot | Reducer owns phase and serial. Successful prepare moves the candidate into storage. Held forbids replacement, another encode and destruction. Only matching frame_done after terminal completion, including GPU failure, or irrevocable unsubmitted discard permits reuse. Stale, zero and duplicate tickets do nothing. |

Keep `Payload.bytes` as retained accounting. If work is dropped, track its would-be charge separately in private builder scratch and check the cumulative sum at every original charge site, including later paths. Preserve the 256 MiB ceiling and test overrides. Count skipped nonempty sprites against the original sprite limit. Use a private payload flag for omitted formerly retained work if necessary. Compute reducer emptiness from ranges and that flag, preserving the original full-scissor handoff for a ticket with no surviving draws. Do not manufacture a zero-length range. Keep the flag immutable through re-encode and clear it on release.

## Candidates in isolation

**A. Rectangle fills.** Restrict the check to the Rect fill branch of build_kind. Leave grid generation and push_quad's other callers alone. Apply the existing positive area and alpha rules. Compare the same projected bounds and reconstructed clip used by metal.quad_pixel_box, including the target intersection. For a cheap first version reject only disjoint half-open logical intervals using the actual stored origin plus extent on each axis. Retain fractional overlaps unchanged even if they later snap empty. Differentially require every rejection to be invisible under quad_pixel_box. Never interpret a validation failure as clipping. Skip only the append and range insertion after accounting. Still execute path construction, command counting, width checks, padded stroke culling and selection. A thick edge can reach the clip when its fill cannot.

Existing push_range merges adjacent survivors of like kind. A path, missed fill, path can therefore become one path span without a new scheduler. Measure extra comparisons on visible fills and savings in array capacity, preflight visits and span calls. Fewer retained quads need not reduce GPU draws or uploaded constants.

**B. Text.** The index already skips disjoint label boxes and distant lines. Preserve the exact splitting, blank-line count, size, origin, top and bottom checks before the existing vertical shortcut. In particular, a distant lower line can still return Limit. The review's suggestion to move baseline rejection earlier requires care because the current test follows bitmap emptiness, raster limits, charging and upload. Do not change error precedence for a performance shortcut.

Gekko's private raster_geometry unions Core Text image bounds with typographic bounds, rounds outward and adds a pixel on each side. Advance alone cannot exclude overhang, fallback or combining marks. Even a pixel-empty clip does not establish that an oversized line would pass raster limits. Keep rasterize for intersecting candidates unless a public equivalent can establish both invisibility and all skipped validation outcomes. Do not duplicate private font measurement or fabricate a ready texture.

A narrower trial can skip upload for a valid, nonempty raster whose padded bitmap misses. Match plan_draw_with_clip by snapping each baseline component with floor(value × scale + 0.5), adding bitmap left/top, and intersecting the integer extent with the target and clip rounded by metal.edge_to_pixel. Compare against real uploaded sprites via text.plan_draw in tests. Check bitmap and upload constraints, baseline and original budgets before omitting work. Fall back to the original path on uncertainty. Measure raster calls and bytes separately from texture transfers. This variant still pays shaping and raster CPU costs.

**C. Encoder state.** frame_encode already borrows one pass. Gekko text/interleave.odin validates each span, leaves an invisible span untouched, and for visible work sets full viewport and scissor, binds the pipeline and emits batches. It restores full scissor but leaves pipeline, vertex slot zero and fragment texture zero dirty. Treat painter calls as state boundaries. Do not infer a reusable binding from a previous kind, cache across encoders, bypass validated emitters or remove error cleanup. First count calls eliminated by natural span merging. Reject extra binding logic without measured redundant setters and a separate encoding win.

For any new batching logic, first prove in Interleave.lean via `.raven/raven lean prove odin/drawing_view/Interleave.lean` that expanding the ranges equals the stable filtered input, per-kind cursors tile exactly, and splitting at capacity preserves concatenation, including empty, exact-capacity and overflow cases. Audit axioms. This theorem assumes the visibility predicate and says nothing about Metal pixels or lifetime. Keep Paint.lean and frame.qnt checks and replay.

## Correctness gates

Add independent interleave*.odin tests without weakening existing assertions. Compare indexed and candidate errors, phase, serial, ticket presence, retained objects and final pixels. Expected storage differences must correspond exactly to documented omissions.

- Exercise reversed and touching rectangles on all sides, subpixel slivers around half-pixel boundaries, fractional viewport and clip, anisotropic scale, a missed fill with visible stroke, and a selected clipped object. Check grid counts and CPU path geometry unchanged.
- Alternate translucent fills, crossing paths and text. Cover part of a selected outline with a later shape and cross both with preview. Remove preview and verify the underlying colors return. Include a distant final quad to expose leaked scissors. Check repeated kinds across omitted spans and sprite capacity minus one, exactly full and plus one.
- Include disjoint boxes, intersecting wide boxes with short text entirely to the left, partially visible negative bearings, Japanese, combining marks, CRLF, blank lines, embedded NUL and oversized invisible lines. Test exact and one-over limits with omitted work preceding visible work. Include invalid hidden tails, bad attachments, corrupt ranges and failed preparation over a Ready frame.
- Verify zero work versus only omitted work, allocation failure unwind, no encode allocations, late error after a surviving span, busy and stale calls, source destruction after prepare, two slots completing in reverse, discard, re-encode and balanced teardown. Keep drawing_window's existing completion protocol.
- With MTL_DEBUG_LAYER=1 use independent single-sample BGRA8Unorm targets, identical clear and host state, one render pass each. Validate descriptor before opening, blit to aligned buffers, wait for Completed and compare every active BGRA byte row by row excluding padding at 1× and 2×. Include scroll positions and untouched margins. Record first differing pixel and channels. Any mismatch, validation diagnostic, unexpected ticket, leak or missing completion fails.

## Production measurement and retention rule

Use a headless bench_interleave/ driver following Gekko text/bench_interleave/main.odin's parity and timing separation. Its split-pass comparison is irrelevant here. Build the indexed package from git show with the original relative import layout under .raven and the candidate from production sources. Use identical pinned imports, Darwin arm64 Odin dev-2026-12, -o:speed, allocator, device, queue, fonts, targets and input bytes. Call actual frame_prepare, frame_encode, frame_done and frame_destroy on both sides. No replacement emitter or synthetic draw loop. Keep counters outside timed runs when instrumentation changes costs.

Use seed 79 and a 960 × 640 logical canvas at 960 × 640 and 1920 × 1280 pixels. Record serialized scene hashes and camera values. Use these paired workloads at each scale.

| Workload | Construction |
| --- | --- |
| Visible control | 128 fully visible groups of translucent rectangle, short polyline and label, with grid, selection and overlapping preview. Include a second control of visible rectangles alone to expose per-fill cost. |
| Dense misses | Add 8,192 offscreen filled rectangles distributed on four sides, 512 disjoint labels and 256 short labels in wide intersecting boxes with ink outside. Intermix misses between visible operations. Include isolated fill and label variants. |
| Scroll | Tile 1,024 mixed groups over a larger document. Replay 32 identical fractional pans in both directions with crossing strokes and labels entering and leaving the clip. Pair by camera position. |

Warm both routes for at least ten frames per case and a full scroll cycle. Alternate AB and BA within each case for at least 30 pairs per position across three independent runs, balancing the starting order. Time with validation off after validation parity succeeds. Use fresh equivalent targets or reset both identically. Drain autorelease pools consistently. Separate prepare, encode including preflight, host pass setup/end, and completion/teardown CPU timings. Exclude commit, waits and readback from encode. Also measure repeated Ready encodes after retirement. Report completed command buffer GPU end minus start in milliseconds, excluding parity blits. Flag missing, nonfinite or unordered timestamps and rerun incomplete pairs.

Record render and upload/blit passes, draws, spans, actual pipeline/buffer/texture/scissor setters, constant uploads and bytes, raster and texture upload counts and bytes, path buffer lengths, live and peak allocator bytes, Metal allocation deltas and post-destroy balance. Distinguish actual allocation from budget charges. Report raw pairs, medians, p95, paired percentage changes and 95% bootstrap intervals clustered by scroll cycle. Keep complete logs, exit codes, hardware, flags and validation settings under .raven, including rejected variants.

Proposed gate fixed before timing: require at least 5% median paired reduction in prepare plus encode on dense or scrolling mixed scenes at both scales, with the interval excluding zero and the same direction in all runs. A binding change also needs at least 5% lower encode time. Reject a repeatable regression above 3% in visible or other mixed median CPU or GPU time, above 5% in p95 or peak memory, any extra render pass or unexplained upload increase. Repeat noisy cases before deciding. Inconclusive results keep the index. Recheck the combined winner against the original and each component removed.

## Session 79 evidence

Design only. The working package matched the index before this document. No candidate, new batching theorem or performance result exists for this step.

| Foreground check | Exit | Complete log |
| --- | --- | --- |
| Darwin arm64, Odin dev-2026-12-nightly:709b1cf, index inventory and diff, optimized package tests with Metal validation and bad-memory failure enabled | 1, 37 of 48 failed at device initialization | `.raven/drawing-design-79/baseline.log` |
| Debug package tests filtered to all ten cpu_test.odin tests, vet and bad-memory failure enabled | 0, 10 passed | `.raven/drawing-design-79/cpu.log` |

The renderer reported no Metal device. No readback, GPU timing or measured benefit can be inferred. The repository-wide mise run test depends on build:cli, which writes cli/raven-boot and installs into bin outside the allowed artifact directory. It was not run in this scoped design step.
