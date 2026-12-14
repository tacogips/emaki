# Document-surface lasso

Design for Odin dev-2026-12 on macOS. This review defines the implementation and acceptance criteria. No implementation or proof is claimed here.

## Scope and dependencies

The host supplies local input, current frames and scheduled events. The headless package `odin/lasso` owns geometry, byte expansion, extraction and the synchronous controller. Use only Odin base/core there. Keep helpers private. No page/PDF conversions, rendering, subscriptions, timers, live app, Metal or AppKit in the core. Only `odin/lasso/layout` imports both the parent and `../../rich_layout`. The separate `replay` consumer imports the parent and `../../../vendor/raven/quint-odin`. No changes to host packages, dependencies, tasks or coordinator-owned `tests/lasso_oracle`.

Public oracle contract in the parent package

```odin
Point :: struct {x, y: i32}
Box :: struct {x0,y0,x1,y1: i32}
overlaps :: proc(poly: []Point, box: Box) -> bool
expand_sentence :: proc(text: string, from, to: uint) -> (lo, hi: uint)
```

## Reviewed invariants

Reviewed against `.raven/reference/lasso/{lasso,lasso_overlay,lasso_surface}.rs`, including their tests, the baseline RichEditorPart surface and Emaki.Lasso specification, and `../rich_layout/{types,clip,build,regression_test}.odin`. Follow the document buffer lifetime in `ODIN-PACKAGES.md`.

### Closed geometry

* A polygon has at least three samples. Close last to first implicitly. Repeated points, zero area, self-intersections and either winding are allowed. A shorter slice always misses. Filtering is stable and never mutates its inputs.
* Test each raw box corner and integer center against the polygon, each polygon vertex against the closed box, and polygon edges against all four box edges. Any witness suffices. Preserve raw endpoint order as in Rust, including for reversed oracle boxes. Ordered boxes are the extraction contract. Zero width or height still permits touch.
* Test collinearity **and** inclusive bounds before parity. Toggle on `(a.y > p.y) != (b.y > p.y)` when the orientation of (a,b,p) has the sign of b.y minus a.y. This counts a shared vertex only according to the half-open crossing rule. Proper crossings require strictly opposite nonzero orientations in both directions. Also accept each endpoint on the other segment, including collinear overlap and point segments.
* Widen operands to i128 before subtracting and multiplying. For i32 endpoints, D = 4294967295 bounds absolute differences. Each product is at most D² = 18446744065119617025 in magnitude. The independent-term bound 2D² = 36893488130239234050 fits i128. The tighter determinant maximum D² is attained at three square corners (an affine function in each coordinate has extrema at endpoints). Compare signs directly, never multiply determinants. Center sums in i64 lie in [-4294967296,4294967294], then divide by two toward zero. No float geometry, absolute value of i32 minimum, or narrowing to page coordinates. O(vertices) time per target and O(1) scratch.

### UTF-8 and selection

* For valid UTF-8 let B be scalar byte starts plus byte length n. Floor each uint to the greatest boundary at or below it, including for values above n. Clamp before signed indexing. Set f = floor(from), t = max(f, floor(to)). Reversal collapses at f, never swaps. Terminators are exactly `.`, `!`, `?`, `。`, `！`, `？`, LF.
* Walk left from f over preceding nonterminators. Walk right from the scalar immediately before t when f < t, otherwise from t. Consume through the first terminator encountered or stop at EOF. Thus an exclusive end just after punctuation stays there. An empty position after punctuation starts the next sentence. At EOF with no final terminator the left scan still finds the last sentence. Both results belong to B and satisfy 0 ≤ lo ≤ f ≤ t ≤ hi ≤ n. Use bounded forward/backward UTF-8 decoding, O(n) time and O(1) scratch. Preserve every whitespace byte, including CR and full-width spaces. No normalization. Validate selected block bytes before slicing, reject malformed UTF-8 atomically. The standalone pair API assumes valid UTF-8 and must still avoid trapping or looping on bad bytes (return zero pair on decoding failure).
* A target holds a Box and a text span (u64 block ID and half-open uint byte offsets) or media ID (u64). Crop is absent exactly for no hits. Otherwise take componentwise minima of lower edges and maxima of upper edges over **all** hit boxes, even for media-only selections. Preserve media order and duplicates. Text and media IDs have independent namespaces.
* Group text by first hit of each block. Within a block cover gaps and overlaps by one envelope, then expand once. Collapse each reversed span at its own start before merging (min starts, max corrected ends). This repairs the raw Rust aggregation where a later reversed hit could disappear from the envelope. Flooring is monotone so the envelope can be floored at expansion. Resolve each distinct hit block once per attempt. Output one block-local expanded range per group and copy exact slices joined by a single LF between groups, including empty slices. No sorting or trimming. No hits, including direct extraction on a short polygon, yields a successful empty selection. A missing hit block invalidates the whole attempt. Ignore missing unhit blocks.

### Frame and revision contract

A frame borrows an ordered target slice and carries a u64 surface revision. A separate immutable text snapshot carries its actual surface revision and unique block IDs with complete block strings. Keep absence separate from zero. The host certifies the frame is current for its layout inputs and pairs it with the corresponding document snapshot. A document revision alone cannot certify viewport freshness. Never relabel stale bytes using the requested revision.

The layout adapter accepts real `rich_layout.Target` slices. Map `.Text` to text with the original id and bytes and `.Block` to media. Use `rich_layout.to_hit_box` for signed saturating x+w and y+h, including the far edge. Do not subtract block starts again. `snapshot_to_targets` already skips composing runs, indexes Block_Ref by row.line, saturates subtraction and appends media. Use line IDs and line-start byte positions for the rich editor convention, with matching line text. The adapter must also preserve arbitrary supplied u64 IDs. Supply snapshot revisions independently in tests.

**Emission requires a current frame and matching snapshot revision for the entire attempt**, including media-only and empty results. Every lookup uses that frame revision. Missing frame, absent snapshot, revision mismatch or missing required block means unavailable. Retry from scratch, including hit testing. The optional start revision records provenance only. The Rust tests `pending_publish_uses_new_revision` and `missing_text_retries_with_one_revision` explicitly allow a newer coherent frame. The Rust machine delegates freshness to a callback and exposes unconditional completion. Keep completion private and enforce equality before any reads or commit. No partial result or cached hits survive an unavailable attempt.

### Controller

One serialized, non-reentrant owner. States are Idle, Drawing and Pending. Keep a monotonically increasing stroke token across terminal resets. Reject exhaustion atomically instead of wrapping. Tag delayed events with their originating token. Ignore obsolete tokens before touching inputs or counting ticks. One call returns at most one terminal event tagged with its stroke. A pending status carries no selection.

| Input | Guard and effect |
| --- | --- |
| Start | Stage the first local point, new token and optional start revision. Enter Drawing with zero ticks. Replace Drawing silently as in Rust. Replacing Pending returns one StaleLayout cancellation for the old token while retaining the new drawing. |
| Move | Append one available local sample only while Drawing. |
| Release | Only from Drawing. Include the optional last local point once. Fewer than three samples cancels InvalidPolygon. Otherwise freeze points and try immediately with zero ticks. Duplicate releases do nothing. |
| Publish | Only while Pending. Retry immediately without advancing or resetting the deadline. |
| Tick | Only while Pending. Count one delivered frame tick and try even on tick two. An unavailable first tick stays Pending. An unavailable second tick cancels StaleLayout. |
| Escape | Cancel Drawing or Pending once with Escape. Idle ignores it. |

Start requires a local sample. Missing bounds skip start/move and omit the release sample without suppressing release. Accept signed local Points directly. For window pixels subtract the current bounds origin before rounding nearest with ties away from zero, saturate to i32, reject nonfinite inputs and never clip to the viewport. Widen integral coordinates before subtraction. Keep exact Point inputs out of floating-point conversions.

A complete attempt emits once, even on tick two or with no hits. Unavailability on release or publish leaves Pending. Only Pending retains frozen points with 0 or 1 ticks. Terminal transitions retire the old stroke before returning the event. Clear its points, revision and deadline. Subsequent callbacks cannot revive it. This avoids relying on the Rust overlay's separate drawing flag, unguarded repeated release and subscription disposal for correctness.

## Ownership and failure

* Borrow polygons, rows, targets, text and snapshot views only for the synchronous call. No mutation, re-entry, edits or plan rebuild during it. Rebuild borrowed views after edits. The producer frees the layout target slice with its generating allocator. The adapter owns and frees any converted array after dispatch. Never retain a trace row.
* Initialize the controller with an explicit checked allocator. It owns point storage through reset/replacement or destruction. Caller owns each emitted selection independently, including ranges, joined bytes and media IDs. Store its allocator and provide a destroy operation that releases exactly those allocations and zeros the owner. Destroy a live controller without emitting. Allocators outlive all their owners. No implicit temporary allocator.
* Check count additions, capacity growth, element-size products, separator totals and conversions before allocation or indexing. Stage all fallible work, defer cleanup and commit by transfer only after success. Treat overflow, invalid data and allocator failure as distinct hard errors, never as missing text or successful emptiness. Return zero output and no event. Preserve the entire prior logical state, including points, token and tick budget. Retrying a failed release must append its endpoint exactly once. Failed replacement must leave the old stroke usable. Do not keep pointers into growing arrays.

## Acceptance matrix

| Area | Required fixtures and observations |
| --- | --- |
| Geometry | Exhaust a small signed rectangle grid against inclusive interval intersection. Exercise both containments, edge-only crossing, vertex and collinear touch, disjoint collinear edges, closing edge, concavity, bow tie, duplicates, 0–2 samples, point/line boxes, reversed raw boxes, negative odd centers and i32 extrema producing D². Compare with coordinator oracle. |
| Expansion | Empty input, EOF, uint maximum, reversed and interior offsets, successive terminators, CRLF, tabs, combining marks, emoji and embedded NUL. Sweep all byte pairs against an independent boundary list on valid UTF-8. `今日は。晴れ！😀?` at [12,15) gives [12,21), [21,25) gives [21,26). `One. Two.` at [6,7) gives [4,9) including the space. Verify no allocation on long adversarial scans. |
| Extraction | Interleave block IDs 9,2,9 with duplicate media and misses. Assert exact order, crop, gaps, overlapping/nested and reversed spans, empty group separators, media-only, no-hit, late missing and invalid UTF-8 rollback. Mutate and free inputs after success, then reuse and destroy controller before inspecting output. |
| Controller | Missing bounds, negative half ties, outside release, invalid polygon, immediate emit, no frame, duplicate release, publish storms, first and last tick success, second miss, missing second block then changed ranges, mismatched snapshots including media-only, coherent newer publish, Escape in each phase, replacement in both active phases, late old tick during new Pending and duplicate terminal deliveries. Assert event count, token, reason, phase, revision, points and ticks after each step. |
| Layout integration | Generate actual Visual_Row runs, Block_Ref and Media via `snapshot_to_targets` at two revisions. Include a nonzero line start, underflow, composition, wrapped Japanese text, negative origin, saturated far edge, media last and invalid line. Dispatch generated targets with matching, missing and crossed text snapshots. Verify changed bytes and geometry on retry, release all sources and check owned output. |
| Failure and mutation | Fail every allocation index through first success for adapter, start/replacement, point growth, grouping, joining, release and retry. Check no leaks, no partial event, unchanged prior state and successful resubmission. Require tests to detect strict-edge, narrow-product, trim, reordered-group, omitted-revision, publish-count and double-emit mutants. |
| Boundaries | External consumer compiles the fixed API. Check transitive imports with the package dependency helper for parent and replay excluding rich_layout and Gekko, and layout requiring rich_layout. Check linked headless consumer for Metal/AppKit. Run native tests with vet and bad-memory checks in default and speed builds. |

## Proof and replay obligations

In `proofs/Lasso.lean` prove the numeric limits above over signed endpoints, inclusive segment boundary cases, short polygon exclusion and hit/media provenance. Model scalar boundaries with strictly increasing byte positions from zero through n. Prove floor, reversed normalization and both scans preserve membership, enclosure and bounds, including EOF. Prove emission implies revision agreement for all reads and consumes pending authority once per token, and publication preserves the tick budget on a miss. No admits or extra axioms. These are mathematical obligations. Native decoding, allocator behavior and adapter fidelity need independent tests.

In `session.qnt` define `safe` over reachable phases, frozen points, deadline, revision coherence, token isolation and terminal-event uniqueness. Record op (initially `init`) and every input in the post-state. Include named `immediate_run`, `publish_retry_run`, `missing_block_run`, `mismatch_run`, `last_tick_run`, `deadline_run`, `escape_run`, `replacement_run`, `invalid_run` and `duplicate_run`. Replay ITF in `replay` through public production calls with concrete point, target and block fixtures. Derive actual outcomes from inputs only. Compare initial and every subsequent observable, including selection content and per-token terminal history. Preserve failing seed and trace, minimize and replay deterministic failures. Keep generated artifacts and logs under `.raven`. The coordinator owns task integration, independent oracle and full suite.
