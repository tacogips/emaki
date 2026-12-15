# Drawing fixture migration design

Review basis is Emaki HEAD `9fc54aac04eec5a92f7012e312b318d1ae329e87` and its Gekko pin `ab064e4927a968d9ba694eedcd3b489e3da6556c`, macOS with Odin dev-2026-12. The six harness sources and Gekko fixture and GPU APIs are unchanged from the first review at `48e9d42` and `8640cd8` respectively. Only this document changes in the design step.

## Invariant and boundary

For every original input preserve the independent expected picture, paint order, errors, allocation limits and ticket history. A real completed render supplies every actual pixel. Rejection leaves the good frame reusable and the real clear pass untouched. Work that acquired a ticket keeps its payload alive until terminal completion or irrevocable discard, even when encoding reports an error. The original software compositing loop, direct text draws, visible-only scenes, toolbar facts, saved document and frozen pre-culling renderer remain independent of the candidate.

Use `gt` for `../../vendor/gekko/gputest` and `gpu` for `../../vendor/gekko/gpu` in drawing_view, drawing_window and drawing_roundtrip. Use one additional `../` in bench_interleave. Keep paths, text and application consumers on their existing packages. Preserve Darwin constraints. No new GPU abstraction, native GPU imports, native casts, selectors, proxy classes, Objective-C dispatch or model changes. Keep all six files. If observer removal empties a file, retain its package declaration and a comment explaining the move.

**Build boundary.** Add `#+test` before the package declaration only in drawing_view's `acceptance_test.odin` and `interleave_test.odin` and drawing_window's `gpu_test.odin`. Leave `harness_test.odin` untagged in this change. Odin dev-2026-12 includes untagged tests in ordinary builds. Siblings still use Rig, pass helpers and oracle symbols, so hiding the harness alone breaks the window app, roundtrip and benchmark.

**Coordinator prerequisite for production exclusion.** Tag `odin/drawing_view/{cpu,differential,gpu,native}_test.odin` first or together with `harness_test.odin`, then ensure the harness itself is tagged. Until then the app's source list includes gputest via the harness. Tag remaining unguarded drawing_window tests for `--forbid-tests-under odin`. Check both production dependencies and test discovery after that coordinated change.

**Pool lifetime.** Remove all manual pool allocation, initialization and drain dispatch in bench_interleave, drawing_window and roundtrip, including outer main, loop and test pools. Use separate lexical `{ NS.scoped_autoreleasepool() … }` blocks strictly around external painter work such as `frame_prepare` or `compose_prepare`, and around encoding such as the harness's `frame_encode`, window `compose_encode` or a borrowed encoder's open through end. Apply the same rule on worker threads. Keep results needed later in outer storage. Exit the block before staging, submission, wait, discard or close. No caller pool spans `gt.begin` through `gt.close` or `gt.init` through `gt.destroy`.

## Operations and ownership

The contract follows Gekko's `gputest/design.md` and approved review, `types.odin`, `fixture.odin`, `command.odin`, `sample.odin`, `upload.odin`, `observe.odin` and `gpu/{pass,resources}.odin`.

1. Initialize zeroed `gt.Fixture` in the final caller's storage with `gt.init`. Require `.Ok`, a nonnil `gt.renderer` and `gpu.ready`. Bind both painters or the window host to this borrowed renderer. Unwind partial acquisition in reverse. Retire frames, toolbar sprites, hosts and painters before `gt.destroy`. Never separately destroy the renderer. Check cleanup results even on failure.
2. Keep fixture, color, diagnostic and command owners on the creating thread at stable addresses. Never copy or re-zero bound owners, including after release. In `harness_test.odin` follow diagram_view's `using fixture: gt.Fixture` and verify `gt.renderer(&r.fixture) == &r.renderer` for the unchanged native_test text oracle. Use the accessor for all new borrows. Keep the existing value-returning `pass_begin` interface by returning only a borrow of stable storage plus `enc`, `tex` and geometry. Use three in-place color/command slots in the existing Rig for A, B and the simultaneous Busy probe. Track occupancy separately, release each slot independently, and unwind any outstanding unsubmitted sibling on setup failure or rig teardown. Never move owners into the returned Pass. Keep fixture setup and readback outside failing-allocator encode regions.
3. Use `gt.make_color(..., pixels, .Private)` for each actual single-sample BGRA render target. Check `gt.target`, then `gt.begin` at that exact size. One command pins one color. Borrow `gt.handle` only for the permitted operation. For ordinary fixture-managed passes in the view harness and roundtrip use `gt.open(.Clear, clear)` with full viewport and scissor, then `gt.end` once. Observed and timed paths instead use the descriptor procedures below. For ordinary descriptor consumers use `gt.pass(.Clear, clear)` while recording. Validate interleave with `text.validate_pass_descriptor` before opening. Window `compose_encode` owns the single clear, canvas, toolbar and end sequence. Never pre-open a second encoder. Use `gpu.Rect`, `gpu.Quad`, `gpu.Clear_Color`, `gpu.quad_pixel_box`, `gpu.set_clip` and `gpu.emit_quads` for the corresponding existing operations. Keep the independent oracle's own edge math.
4. After the final end, `gt.stage_bgra` once for captures, then `gt.commit` and `gt.wait` through any `.Pending`. Require terminal success before `gt.take_bgra` or `gt.gpu_interval`. Close both Completed and Failed with `gt.close`, then `gt.release_color`. Before successful commit, use `gt.discard` on abandonment, including an open fixture encoder or sealed work. Never discard Submitted. Preserve the window's commit and terminal wait on partial compose or recoverable staging failure, then report failure. Keep toolbar resources through retirement. Always settle a returned live submission once after terminal wait or discard, including readback errors and partial failures. Transfer that obligation only for an explicitly held successful result. Preserve deliberate stale calls. Do cleanup before fatal assertions or process exit.
5. `take_bgra` returns owned top-down bytes of length `4*w*h` with no padding. Delete with the supplied allocator on all paths or transfer ownership explicitly. Decode B,G,R,A to R,G,B,A once for view and window temporary Images, keeping alpha. Interleave can use the test temporary allocator for packed BGRA until reset. Benchmark deletes both independent slices after comparison. Roundtrip transfers the owned slice to `check` for deferred deletion. Never delete borrowed targets, descriptors, handles, encoders, document views or callback context. `gt.read_upload_rgba8` is restricted to leased immutable CPU uploads. It cannot read these render targets. Preserve actual text rasterization and upload.
6. Store `t: ^testing.T` in Rig before acquisition. Keep `rig_destroy(&r)` callable with one argument. Use `r.t` to assert `.Ok` for each outstanding unsubmitted slot's `gt.discard`, each `gt.release_color` and finally `gt.destroy(&r.fixture)`. In `render_frame`, let `pass_finish` reach terminal wait or discard, then check `frame_done(sub)` whenever `sub.frame != nil`, even when finish returned `!ok`. Only then propagate failure.
7. Use direct fixture operations for `render_offscreen` to handle repeated Pending waits and submission without capture after a recoverable staging error. Keep this path unobserved so partial compose still submits and waits as in HEAD. Retire any live `enc_sub` on every failure including `gt.take_bgra` failure with `hold == true`. Transfer the ticket only after successful image construction and requested hold. In the saved-file test register the checked `defer gt.destroy(&fixture)` before all three `defer host_free` calls (ha, hc, hb) so every host releases before its renderer.

### Diagnostics and negative attachments

For each observed render start with `gt.begin`. In `.Recording` obtain `rpd` from `gt.pass(&cmd, .Clear, clear)`, then the real `gt.handle(&cmd)` and `gt.target(color)`. Check all statuses and borrows. Require `text.validate_pass_descriptor(tp, real_cmd, rpd, tex, target.logical, true, clear) == .None` before entering `gt.observe` for interleave and each benchmark route. Window rejection uses the different descriptor procedure in the table.

Pass a synchronous context containing only the needed application inputs, descriptor, target and output slots for the route's error and submission. Inside the callback use only the supplied `obs_cmd` for encoding. For view and benchmark open the configured pass with `gpu.begin_overlay(obs_cmd, rpd)`, fail on nil, call the matching `frame_encode`, always call `gpu.end_overlay` once on a successful open and return whether encoding succeeded. Never access the command owner in `.Observing` or retain callback borrows.

| Probe | Event storage and checks |
|---|---|
| Interleave `render_bgra` for coalescing with and without preview and before/after invalid tails | Pass `events = nil`. Require positive draws and instances and equal measured Counts for each equivalent pair, including vertex and fragment calls and bytes. Keep exact byte comparisons. |
| Interleave `render_bgra` for empty and omitted-only retries and off-ink text | Pass `nil`. Expect zero draws, instances, upload calls and bytes even though the clear pass opens and ends once. Check ticket differences separately. Keep allocation, exhaustion, handoff and injected-error probes on ordinary passes. |
| Interleave sprite capacity, both streams and both scales | Give each observation a fresh `[256]gt.Event` slice. Check the exact prefix described below and equal measured Counts and pixels across the pair. |
| Benchmark `run_parity_one`, base and candidate separately, every camera | Pass `nil` even for dense-misses and scroll. Require positive draws and instances per route. Preserve each route's actual counts. Batching and culling can change totals across routes. Never observe timed samples. |
| Window wrong width and RGBA | Begin on a valid full-size color. Create the corresponding diagnostic child and borrow `d_pass` via `gt.diagnostic_pass(&diag, &cmd)` in Recording before observation. Pass it through context instead of an ordinary pass. Use `nil` events. Call `compose_encode(h, 0, obs_cmd, d_pass, target)` for validation and return `eerr == .None`. Require `invoked && !callback_ok && status == .Ok`, rejection, nil submission and all Counts zero including opens, ends and draws. Discard, release color, release diagnostic, then check frame destruction and reset toolbar and preparation between cases. |

For every positive observation require `invoked && callback_ok && status == .Ok`, no application error and exactly one open and one end. With nil events require `event_count == 0`. Keep structural payload checks independent of real observed counts. Never substitute emitter statistics or expected values for observations.

At zoom one the 100×70 logical viewport has 5×3 grid dots at spacing 24, fitting one 127-quad batch. For n visible sprites let b be 1 for 126 or 127 and 2 for 128. Check `events[:event_count]` on encoder 1 in order, starting with Open, grid Vertex and Draw_Instanced (15 instances), then one Vertex per sprite batch followed by that batch's Draw events, then End. Each upload is 32 bytes per record, each sprite draw uses four vertices starting at four times its batch-local index. Require `event_count == 2 + 2 + b + n <= 134`, draws n+1, instances n+15, vertex calls b+1, vertex bytes 32×(15+n) and no fragment uploads.

Only successful render observations proceed to staging. Setup failure, missing invocation, overflow, imbalance, unexpected results or failed rendering fail the probe. A fault or imbalance returns `.Observation` and a false callback after opening can return `.Ok` while still requiring discard. In either case `.Discard_Required` forbids staging and commit. After callback unwind call `gt.discard(&cmd)` before the matching live ticket's `frame_done`, then clean up and return failure (false for parity). Also discard abandoned Recording commands, including clean diagnostic rejection. Never retry with truncated events.

For invalid view attachments open a valid clear pass. On a separate recording command and color of the same fixture borrow `gt.diagnostic_pass` from a live `gt.make_diagnostic_pass` child and use `gpu.color_target` for the bad argument only. Keep the diagnostic borrow unchanged through validation, discard its unused command and release the child with `gt.release_diagnostic_pass`. Keep the deliberately submitted partial-paint test on the ordinary encoder path.

**Required Gekko addition.** HEAD acceptance_test lines 261–322 require a private, single-sample BGRA8Unorm render-target **2D array texture of length two** at the correct extent. Add a diagnostic kind producing that texture in Gekko, accessible via the existing diagnostic descriptor and gpu.color_target. At this pin `.Array_Length` only sets descriptor renderTargetArrayLength on an ordinary 2D texture. `.Slice` also changes only the descriptor. `.MSAA4` fails the earlier sample-count guard in gpu.encoder_extent and cannot isolate the type guard. Only the array rejection depends on this publication. Complete nil, RGBA, sample-only and all other rows independently. Do not skip the array case or claim full acceptance before it runs.

### Reviewed bounds and transitions

`Readback.lean` covers signed input rejection, checked rounded addition, minimal 256-byte stride, packed and staged row ends, channel offsets, last byte and compaction. At the production signed 64-bit limit M, positive w,h require `4*w+255 <= M` and `h <= M/stride` with `stride = ((4*w+255)/256)*256` using integer division. The native axis guard is 1 through 16384 inclusive. For width 201 the active row is 804 bytes and staging pitch 1024. Let Gekko validate the buffer and compact it. Compare all active channels.

`lifecycle.qnt` models identity, generations, live children, exclusive reciprocal pins, effect balance and independent completion in bounded slots. Recording can enter Encoding and return via end, or Observing and unwind to Recording or Discard_Required. Staging seals rendering. Commit accepts Recording or Sealed, Pending preserves the pin, terminal wait permits close, and only a successful take consumes output. Empty cleanup is idempotent. The model and arithmetic proofs do not establish driver completion, pixel values, observed draws, timing or Emaki ticket retirement. Those require the following real tests.

## Acceptance matrix

Preserve all HEAD inputs, loops, tolerances, negative controls and assertion locations relative to rendering. Fixture unavailability is a failure. The shared harness has no standalone test. Its unchanged gpu_test, native_test, differential and CPU consumers must still run, including direct text placement, simultaneous passes, stale target, nil attachment, allocation failure, repeated destroy, limits and untouched pixels.

### odin/drawing_view/acceptance_test.odin

| Test | Required evidence |
|---|---|
| path_text_path_overlap_keeps_submission_order | At 1× and 2× retain Quads/Paths/Sprites/Paths and Quads/Sprites/Paths. Check complete blue and red coverage and white glyph ink over the early line. |
| preview_overlaps_shape_and_selection_outline_last | Preserve coalescing, outline crossing and blue preview over outline and fill, with unchanged distant samples after preview removal. |
| glyph_ink_is_clipped_on_left_top_and_below_the_baseline | Both scales, all three Japanese/mixed clips. Zero outside ink and inside mismatches, positive glyph ink, cut differs from whole. |
| payload_survives_pen_controller_mutation_and_destruction | Real Freehand preview, mutation and destruction, two repeat renders identical to first, controller released. |
| encode_rejects_nil_encoder_and_bad_attachments_before_any_setter | Nil encoder gives Bad_Input. RGBA, sample-only and true array give Metal. Zero ticket, clear pixels, Ready, unchanged serial and identical good re-encode. |
| late_emit_error_returns_live_ticket_that_frame_done_retires | Inject Metal after first range. Held, prepare/destroy/encode Busy, submit and see ink, wrong and duplicate Stale, matching done restores Ready and original pixels. |
| fractional_anisotropic_target_quads_match_the_oracle | 100.4×70.2 points on 201×141 pixels. Independent grid and two translucent fills, per-draw byte rounding, tolerance 2 and nonzero ink. |
| fractional_anisotropic_target_paints_quads_paths_and_text_together | Quads/Paths/Sprites, all green interior probes, coverage error below 0.4 from 3 times vertical scale, positive text difference only inside label. |
| grid_dot_on_far_viewport_edge_is_excluded | Both scales, x, y, both and fractional phase. Full independent loop comparison tolerance 2 and exact clear probes. |
| command_ceilings_are_inclusive | Per-path and aggregate exact limits render. One over returns Limit with no installed payload. |
| text_line_ceiling_is_inclusive | Single and split labels exact versus one over. Render accepted single case and preserve rejection state. |
| grid_candidate_ceiling_is_inclusive_through_prepare | 4088 square retains 511² quads. Width 4096 fails Limit preserving Ready, serial and count. |
| retained_byte_ceiling_is_inclusive_and_failure_is_atomic | Measure real need, reject need−1 with unchanged serial, Ready and picture. Accept exact need and check retained bytes. |

### odin/drawing_view/interleave_test.odin

| Test | Required evidence |
|---|---|
| interleave_rect_fill_disjoint_sound_against_quad_pixel_box | Keep full target, clip and sliver sweep against gpu.quad_pixel_box, both outcomes, no false rejection, conservative NaN, infinity and negative dimensions. |
| interleave_bitmap_draw_invisible_matches_plan_draw | Rasterize and upload all four labels. Compare every pen and clip on three targets to inverse text.plan_draw visibility, both outcomes. |
| interleave_rect_cull_preserves_thick_stroke_selection_and_fractional_clip | Seven shapes on three targets, omitted flag, six path draws, left/top/bottom strokes, right selection and clear outside probe. |
| interleave_coalescing_order_preview_and_bgra_parity | Compare visible-only and interspersed misses at both scales, retained quad/draw/sprite/range counts, omitted flag and every BGRA byte with and without preview. |
| interleave_sprite_batch_capacity_boundaries_across_omitted_fills | 126/127/128 at both scales. Two ranges including one Sprites range of n, n retained sprites, exact reference pixels and real dispatches. |
| interleave_text_cull_preserves_limits_invalid_tails_and_special_lines | Embedded NUL, CRLF and blank lines, sprite limit 1 versus 2, omitted text with zero uploads, charge three quads but retain one, oversized invisible line Limit, hidden invalid color Bad_Input preserves serial, Ready and BGRA. |
| interleave_omitted_only_work_preserves_ticket_serial_and_lifecycle | Empty has zero ticket. Omitted rect has no ranges, zero encode allocations, ticket 1, Held/Busy, discard, stale 999 then valid retirement. Serial ceiling 1 rejects, retry issues 2, destroy clears omission. Off-ink sprite alone issues 1. |
| interleave_oom_unwind_and_reverse_slot_completion | Sweep fail_at 1 through 249 until success, Allocation and zero live on failures, zero after destroy. Destroy source, encode two slots, finish and retire second first, compare images. |
| interleave_omitted_only_scissor_handoff_text_bytes_and_late_error | Set 4×4 clip, encode omitted work then emit distant green quad without resetting, inspect (78,53). Charge raster texels plus Sprite, Draw and Quad at need−1 and need. Late Metal after surviving work holds ticket 1, Busy destroy, discard then done to Ready. |

### odin/drawing_window/gpu_test.odin and tests/drawing_roundtrip/main.odin

| Test | Required evidence |
|---|---|
| test_gpu_toolbar_and_canvas_readback_at_1x | Check bar, every visible cell state and swatch within 4, at least 15 label pixels at threshold 40 and 50 status pixels at 12. Reject blank and stale/early highlights. Demo blue >10, blank zero. Pen to Rect/Red leaves canvas identical. Preview and commit each change >40 pixels only in region. Undo/redo restore exact canvases and toolbar facts. |
| test_gpu_toolbar_and_canvas_readback_at_2x | Repeat the entire scene and all controls on doubled backing pixels. |
| test_gpu_canvas_is_clipped_to_its_viewport_at_1x | Dirty state, initial blue >10, Space-pan y strictly between 16.5 and 17.5, remaining blue below half, no blue or differences above canvas. |
| test_gpu_canvas_is_clipped_to_its_viewport_at_2x | Repeat the full pan and pixel checks at 2×. |
| test_gpu_zero_canvas_encodes_the_toolbar_without_a_debt | Valid toolbar only, no submission, Stale done, bar sample within 4, >200 differing cell/label pixels, destroy succeeds. |
| test_gpu_wrong_attachments_are_rejected_before_any_debt | Diagnostic BGRA width−1 then full-size RGBA. Both rejected with nil submission and successful destroy. Release toolbar and prepare again between cases. |
| test_gpu_held_frame_cannot_be_destroyed_and_completes_once | Return live debt after wait, Busy destroy, done succeeds once then Stale, destroy succeeds. |
| test_gpu_saved_file_reopens_to_the_same_canvas_pixels | Visible edit >40, Command-S baseline 2 and clean, new file host matches edited canvas exactly and differs from original by >40 in region. |
| roundtrip main → check → render | Both scales, 256×128 logical, opaque black outside 8-point inset at every pixel. Busy before submit, done then Stale after wait. Japanese label differs from background, drag preview differs from base, commit differs from preview, undo equals base. Redo, rich encode/decode with one canvas, reopened BGRA equals committed bytes. Preserve Changed events and output. |

## odin/drawing_view/bench_interleave/main.odin

Keep the distinct base and cand imports, public prepare/encode/done/destroy calls, shared renderer, queue, painters, fonts, scene and allocator policy. Keep two independent private colors per scale, seed 79, original PRNG, FNV hashes, selection, previews, CLI, filters, errors, reports and CSV. Both modes run parity for every camera at 960×640 logical and 1×/2× backing, clear RGBA (0.12,0.14,0.18,1). Require equal successful prepares, successful encodes and completion, matching ticket presence, exact active BGRA including alpha with first differing coordinate/channel/camera, and nonzero candidate non-clear count. Run observed diagnostics outside timing. Keep first-camera allocation audit on both routes with tracking allocator live, peak, allocations and zero post-destroy bytes. Sample gt.memory before prepare, after prepare and after destroy, preserving signed device deltas and checking validity. Free the gt.device_name clone with its allocator.

| Case | Workload and timing |
|---|---|
| visible-control | 128 visible groups with selection and preview, full frame. |
| visible-rects | 256 translucent stroked rectangles, full frame. |
| dense-misses | 128 groups plus 8192 missed rectangles, 512 disjoint and 256 wide off-ink labels, full frame. |
| dense-fills-only | Original groups with 64 missed rectangles per group, full frame. |
| dense-labels-only | Original groups with four disjoint and two wide off-ink labels per group, full frame. |
| scroll | 1024 groups, every fractional camera on both 16-position tracks, one complete warmup cycle then configured measured cycles. |
| ready-reencode-dense | Dense scene, prepare each side once before timing, retire after every encode, destroy after loop. |
| ready-reencode-visible | Visible scene, same ready-frame reuse and retirement. |

Verify mode stops after parity and memory. Bench mode alternates AB/BA including warmups and honors starting order. Apply the following protocol to both routes in `run_timed_full` and `run_timed_reencode`.

1. Before any clocks select the persistent scale color and call `gt.begin(&h.fixture, &cmd, color, size)`, `gt.pass(&cmd, .Clear, clear)`, `gt.handle(&cmd)` and `gt.target(color)` in order. Check success and retain the borrowed rpd, hcmd and tex locally. No staging, observation, sampling or fixture pass setup inside CPU intervals.
2. Time only full-mode `frame_prepare` inside its own scoped pool. Ready mode reports zero prepare. In a separate narrow `NS.scoped_autoreleasepool()` block measure `gpu.begin_overlay(hcmd, rpd)` from tp0 to tp1 (including viewport and scissor), only the route's `frame_encode` from te0 to te1, then `gpu.end_overlay(enc)` from tp2 to tp3 even if encode failed. Sum the two pass intervals for `pass_ms`. Do not use `gt.open` or `gt.end` here. Leave the pool before handling submission or abandonment.
3. On any failure after begin and before successful submission, including descriptor failure, `perr != .None`, nil encoder, `eerr != .None` or rejected commit, end any external encoder first. Check `gt.discard(&cmd)` before `frame_done(sub)` for a live ticket and before full-mode `frame_destroy(&f)`. This releases the persistent color pin. Ready frames remain owned by the loop for cleanup. Reject the sample.
4. Outside clocks commit and wait through Pending. On terminal success read `gt.gpu_interval` before close and convert the difference in seconds to milliseconds. Time live ticket retirement and full-mode destruction only in `teardown_ms`. Check `gt.close(&cmd)` outside teardown. Terminal failure or invalid timing still requires settlement and close. Reject invalid samples, incomplete pairs and empty series. Preserve paired candidate-minus-base deltas, medians, p95s, percentages and CSV order.

**Coordinator staging requirement.** The root checkout lacks `odin/drawing_view_base`. The existing `tests/drawing_bench/check.py` stages this sibling and checks four frozen blobs before package rename. Its patch references older metal spellings where HEAD production uses gpu. Confirm reconstruction against the original hashes before building. All four expected blobs are present in the local Git object store. The coordinator can materialize them unchanged in isolated staging with the existing package rename if the patch no longer applies. Keep the frozen source and gate scripts untouched. A direct build needs that sibling available at the import path. Never substitute the candidate or relax hash checks.

## Verification handoff

Design only. No build, proof replay, GPU run or passing result is claimed. The coordinator runs the following foreground checks with published dependencies and the frozen baseline available.

- `mise run test:drawing-view` including roundtrip and `mise run test:drawing-window`, retaining debug/default, speed, bad-memory, proof and replay coverage.
- `odin build odin/drawing_view/bench_interleave -vet -o:speed -out:.raven/drawing-fixture-bench` then `.raven/drawing-fixture-bench --mode verify --warmup 1 --pairs 2 --scroll-cycles 1`. Also exercise bench mode across both scales, both full and ready paths, scroll, AB/BA and CSV. Verify alone never enters timing.
- Run the strict boundary check on all six consumers and, after the coordinator's test guards land, confirm the window app excludes fixture imports and test sources. Retain complete log path and terminal exit status for every command. Missing output, unfinished processes and partial logs cannot pass. Inspect `.raven/drawing-fixtures-check.log` after failures and local review documents on retries. Keep scratch under unique `.raven` directories and leave shared gate outputs to the coordinator.

### Design coverage check

Complete static check log in `tests/drawing-fixtures/design.md#design-coverage-check`, exit 0. Compared HEAD test declarations, benchmark case names and the roundtrip entry to unique matrix rows. This checks names only.

```text
odin/drawing_view/acceptance_test.odin  13 rows  0 missing or duplicated
odin/drawing_view/bench_interleave/main.odin  8 rows  0 missing or duplicated
odin/drawing_view/harness_test.odin  0 rows  0 missing or duplicated
odin/drawing_view/interleave_test.odin  9 rows  0 missing or duplicated
odin/drawing_window/gpu_test.odin  8 rows  0 missing or duplicated
tests/drawing_roundtrip/main.odin  1 rows  0 missing or duplicated
```
