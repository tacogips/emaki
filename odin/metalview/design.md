# Native multiline editor viewport

Design for review · macOS · Odin dev-2026-12

The view presents one borrowed editor engine in an offset rectangle of a Metal target. A successful frame has **one source of row geometry**. For every candidate document row, its selection endpoints, caret, pointer hits and ink use the same retained `text.Line` and the same source-to-display mapping. No query may use a row whose source bytes are not those the engine passes, or a prior placement. An empty line has a real entry with a zero stop and no ink.

## Port boundary

Use package `metalview` with `../editor`, `../document`, `../heightmap` and `../../vendor/gekko/{ui,bridge,metal,text}` as separate relative imports. The text API below comes from the read-only sibling checkout `../gekko/text` relative to the repository root. Check it against the coordinator's pin before compiling. No alternate import, substitute shaper or vendor patch. The host owns the native window, event translation, IME, timers, drawable and submission. The view can run headlessly.

References under `../emaki-legacy/crates/emaki-gpui/src/kit/`

| Rust source | Contract carried into the view |
| --- | --- |
| `code_editor.rs` · `CodeEditorConfig`, `live_inputs`, `byte_for_point`, `mouse_down/move`, `scroll` | Default plain text, unwrapped. Reject stale geometry. Focus on press, preserve the directed anchor on Shift, extend on drag. Convert wheel units once. A revision change denotes a document transition. |
| `text_element.rs` · `prepaint`, `ExpandedTabs`, `paint` | Determine available width and viewport height before finding rows. Offset by bounds and scroll, measure display bytes, clip gutter separately, and paint selection under ink. Preserve UTF-8 source offsets through tab expansion. |
| `text_cache.rs` · `shape_key`, `layout_key`, `evict_stale` | Distinguish shaping inputs from placement, reuse unchanged lines and bound residency. Verify exact keys even on hash hits. |
| `input.rs` · byte and UTF-16 conversions | Engine ranges are half-open UTF-8 bytes. Keep platform conversions at the host boundary. Expanded row UTF-16 indices cannot address the document. |

The current `editor_scene.Shaper` accepts one local x per logical row and no fragment y. This design targets the default unwrapped path. Wrapped fragments, syntax runs and rich-editor blocks as interactive widgets would need additional adapter contracts. Preserve heightmap block spacing. The adapter paints a single span between measured endpoints and stores no bidi affinity. Mixed-direction hits use native stops, but disjoint visual selections and secondary caret persistence are outside this contract. Rust paints some foregrounds last. Here the adapter caret joins the ordered quad pass before ink as required by the ordered composite interface.

## Public boundary and ownership

Proposed operations on a stable, caller-allocated `View`

- `init` binds one initialized `^editor.Engine`, a dedicated open `^ui.Window` for the in-memory scene, a unique nonzero `ui.ID`, a ready `^metal.Renderer`, style and a persistent allocator. These borrows outlive the view. The view owns its `editor_scene.Adapter`, `text.Painter`, copied family, cache, frame stamps and reusable arrays. Serialize calls on the host thread. Never copy a live owner or retain a pointer into a growing array.
- `prepare` accepts full logical target size, actual pixel extent, viewport clip and editor bounds in target points. It establishes the committed scene, measured rows and draw list. `encode` borrows a fresh command buffer, pass descriptor and target for this frame. Validate the stamp again before encoding. `needs_redraw` includes host exposure, explicit invalidation and failed or pending presentation. A new drawable always needs painting even on a cache hit.
- The view owns one `text.Font`; rows, line numbers and markers are shaped with `line_init_font`.
- `set_font` validates and copies family and positive finite size and resolves the new font before swapping. Default size comes from `engine_font_size`. There is no engine font setter. Keep the override in the view and take an explicit positive line height when changing spacing via `heightmap.set_line_height`. Preserve caller-owned per-row heights and blocks. Recompute scroll and placement even if the engine revision is unchanged.
- Input operations take logical points or editor commands and return handled, selection change, revision change and errors separately. The host can notify its text client without treating a selection change as a text edit. `destroy` releases view resources only. Cancel active capture before detaching while the scene and engine are live.

## Candidate rows and proof obligation

Use the same f32 arithmetic as `editor_scene/scene.odin`. Intersect viewport with the full target for the root clip. Keep editor bounds intact. If line numbers are enabled reserve up to 40 points at the left, then pass the remaining rectangle C to `adapter_build`. The visible part of C is a clip, never a replacement origin or a new scroll height. Require finite coordinates, sums, positive target extents and representable dimensions. Suspend a zero-size target, invalidate input and retry on resize. For zero content height use no candidates and preserve the engine's last usable height as the adapter does. Suppress text hits for zero area.

For positive height, derive the following before building. Compare with the adapter's staged values before publishing.

```text
N       = document_line_count(doc) = heightmap.line_count(hm) ≥ 1
S       = heightmap.clamp_scroll(hm, engine_scroll_top, C.height)
[F,T)   = heightmap.visible_range(hm, S, C.height)
count   = T - F
row(i)  = F + i
top(r)  = C.top + (heightmap.line_top(hm,r) - S)
H(r)    = heightmap.text_height(hm,r)
pen(r)  = (C.left, text.baseline_y(text.line_metrics(line), top(r), H(r)))
```

Use `line_top` after above-block spacing. Never reconstruct y by multiplying a local index by default height. `visible_range` includes the owner at the exact bottom boundary. Keep that candidate for adapter consistency. Intersect each text band with C, root and target before drawing. Skip zero-area intersections, retain the original baseline, and use a separate gutter clip. Right-align one-based labels by measured advance with a five-point inset, clamping x to the gutter left. Add the gutter fill as a non-pickable decoration outside the adapter's content clip before commit.

### Lean statement for review

Model rows and indices as Nat. Given N > 0 and top and bottom owners a,b < N, set F = a and T = min N (max a (b + 1)), exactly as in `visible_range`. Prove F ≤ T ≤ N. For ordered owners a ≤ b also prove T = b + 1. Define lookup to return none unless F ≤ r < T, otherwise some (r − F).

1. For every i < T − F, F ≤ F + i < T ≤ N and lookup (F + i) = some i.
2. For every r, lookup r = some i iff i < T − F and F + i = r. Thus every candidate occurs once, the order is strict and there are no aliases. Both directions hold for the empty interval too, with no successful lookup.
3. For a window shift to [G,U), a reused slot j for new index i is valid exactly when r = G + i lies in both intervals and j = r − F, assuming i < U − G. Prove F + j = G + i. Require source and style equality independently in Odin.
4. For an in-range row with source interval [p,q) and local hit k ≤ q − p, prove p ≤ p + k ≤ q and (p + k) − p = k. Include p = q. Scalar validity comes from the display map and document, separately from arithmetic.

Use definitions and arithmetic lemmas in a future `odin/metalview/proofs/Verified.lean` and run `.raven/raven lean prove odin/metalview/proofs/Verified.lean` without extra axioms, admits or sorry. This is a proposed proof, not a checked theorem. The model assumes valid heightmap owners. It does not prove f32 inversion, native shaping, allocator behavior or GPU output. Check F ≤ T ≤ N and capacity before subtraction, conversion to int or allocation. These bounds imply F + i < N without unsigned overflow. Compare production lookups against an enumerated interval oracle at runtime in tests.

## Cache and shaping

Use a dense slice of pointers indexed by row − F. Give the view explicit limits for candidate count, owned source/display bytes, stop tables and sprite pixel bytes. Bound label storage too. Reject over-budget frames with a recoverable capacity error before iterating an excessive range. Never truncate the interval silently. Budget staging and old entries together, counting shared entries once. Preflight expansion and allocation products, then check actual bitmap stride, height and device limits before upload. A full-line raster can exceed texture limits even for a narrow clip. Return a specific oversized-line error and release the temporary bitmap. Row count alone cannot bound one pathological line or Core Text's internal memory.

1. Stage a new pointer table. Reuse overlapping rows in O(1) per lookup after checking engine identity, row, exact source bytes, requested family, size and display policy. The engine revision is not part of the key. Use a separate raster key for foreground RGBA, both scale axes and device. On pure scroll reuse the intersection, reshape only entering rows and retire departing rows. After an edit only the rows whose key changed are reshaped; an edit that changes the line count rebuilds the rows that moved. Selection and blink reuse both shape and sprite. A scale or color change replaces only affected sprites.
2. Read `document_line_range` and `document_line_text` only for valid rows. Borrowed slices expire on mutation. Own the source key, or compare with the line's owned text when the mapping is identity. LF is excluded. Empty input, consecutive LFs and a final LF each retain their logical empty rows. Use `text.line_init` even for empty text. Spaces can have advance without ink.
3. Reproduce `ExpandedTabs` with ordered (source byte, display byte) pairs from (0,0) through both ends. Append 4 − column mod 4 spaces per tab. Other scalars advance one column. Floor in the queried column of the table. In `猫😀\t犬\tX`, source 8 maps to display 9 and display 8 maps to source 7. The document retains CR in CRLF. As a view policy, display that CR as a zero-width omission and choose the earliest source boundary at the coincident end. Map other single-line API hard breaks (isolated CR, VT, FF, NEL, LS, PS) to one visible replacement scalar each. Preserve source bytes and all engine ranges. Test these policies explicitly.
4. Supply `editor_scene.Shaper{user, hit, measure}` with a stable context for the exact table in use. Check row membership, stamp and callback source equality. Measure maps source offset to display byte, calls `text.caret_at` with primary affinity and narrows finite representable x to f32. Hit widens local x to f64, calls `text.hit_test`, maps its byte back and validates a source scalar boundary. The adapter adds the row start and clamps. No count-based widths. Combining sequences may floor to a safe visual stop while the engine retains a scalar position. Never write a snapped caret back during layout.
5. Use that very line for `text.rasterize` and `text.upload`. Free the temporary bitmap immediately after upload on success or failure. Retain only the immutable sprite and line for reuse. Empty rows still participate in hits and LF selection. No synthetic CTLine is needed when the library represents empty text with a nil native handle.

## Frame, input and recovery

Track engine revision, directed selection, scroll, heightmap revision, focus and caret, editor bounds, viewport, logical and pixel dimensions, style and font generations. Include `adapter_needs_redraw`. Measure scale with `text.scale_for_target` from full target extents independently per axis. Preserve fractional logical coordinates until the painter snaps the baseline. A 1x to 2x transition at identical logical size invalidates presentation immediately.

- Prepare rows with the proposed clamped scroll even after raw edits or a shrink. Build with `editor_scene.adapter_build`. Its decoration code may silently omit a failed measurement, so latch the first callback error and abort the started builder, clear staged data and discard new allocations before commit. Respect adapter-owned aborts. On failed or deferred `adapter_commit` keep prior committed geometry and disallow stale hits. On success publish the new table and account for effects delivered by commit. If effects changed the drawn state, schedule a rebuild.
- For pointer input require current committed geometry and matching rows. Refresh after wheel, edits or resize before hit testing. Use `adapter_pointer_down/move/up/cancel` so focus, capture, final Up, outside clamping and blur follow the scene. For Shift-down save the old anchor, then after a successful new Down restore it to both adapter drag anchor and directed engine selection with the hit head. Cancel capture on document replacement or revision change before further drag delivery. Allow read-only selection. Route wheel via `adapter_wheel` with positive points downward, negating GPUI-style y once and multiplying line deltas by line height once. The adapter subtracts C.left and C.top, adds scroll and maps block regions to their owner. Never offset callback x twice.
- Delegate movement, insert, delete, raw edits, load, undo and redo to the engine. Propagate refusal and errors. Re-read the restored selection and line count from the live engine. Never reuse saved pointers or infer freshness from length, dirty flag or identical text. Honor engine reveal behavior. The adapter intersects ordered selection with each row, adds a marker for selected LF and draws a caret only for a collapsed visible head.
- Project committed commands with `bridge.project` into reusable quad storage sized from `ui.window_commands`. Preserve order and use only the returned count. Assemble a contiguous slice of `text.Draw` records borrowing stable sprites. Validate ready device, single-sample BGRA8Unorm render target, matching extent and descriptor attachment zero. Call `text.encode_composite` once for the entire target. The pass clears the attachment, draws ordered background instances and then draws the text. The host dedicates this target to the frame.

- Separate scene commit from GPU success. On projection or encoding failure keep the committed scene, mark presentation dirty and have the host discard the unsubmitted buffer. Tie submission results to a frame generation so late completions cannot clear newer damage. On GPU failure request redraw. A presentation retry never replays an edit.
- Use scoped autorelease pools and reverse-order cleanup guards starting with zeroed owners, including failed painter initialization with diagnostics. Destroy only newly allocated objects on rollback. Transfer reused pointers once on commit, then destroy unclaimed sprites, lines, maps and source copies. Drop draw borrows before eviction. Use retained-reference command buffers for in-flight textures, never overwrite them, bound outstanding submissions and drain before teardown. Free arrays and strings with their creating allocator, destroy the painter and reset the view. The host closes the scene and destroys engine and renderer afterward. Existing heightmap allocation traps are outside recoverable error handling.

## Acceptance evidence for implementation

| Check | Observable result |
| --- | --- |
| Row mapping | Exhaust small intervals and transitions including disjoint jumps, bottom equality, one row, zero area and near-limit arithmetic. Compare visible rows with heightmap under fractional scroll, variable heights and above/below spacing. Check overlap identity, shape/upload counts and bounded residency across a large document. |
| Native shaping and input | Test ASCII with unequal advances, trailing spaces, CJK, emoji, combining and ZWJ sequences, tabs, CRLF, blank lines and EOF. Compare both callbacks with direct queries on the retained line. Use visual equality at coincident stops. Press at a measured x in offset content, drag backward across rows and outside, release, Shift-extend, cancel and blur. Assert exact directed byte endpoints and LF marker geometry. |
| Mutations | Insert multiline text over a selection, delete through a newline, undo, redo, load equal-length different bytes, reject a read-only edit and shrink near maximum scroll. Assert live rows, restored endpoints, scroll, redraw and stale-hit rejection. Change font without editing and verify new metrics and cache misses. |
| Offscreen Metal | At 1x and 2x run the same view on a private render target. Append a blit to a shared buffer with checked 256-byte aligned row pitch. Commit, wait, require Completed and inspect top-down BGRA ignoring padding. Compare against known clear, surface and blended selection pixels plus CPU raster ink at the snapped baseline. Check sentinel pixels outside each clip, partial first and last rows, gutter and caret. Repeat after scroll, drag, edit, history restore, scale switch and unchanged redraw. Compare deterministic repeated frames at each scale. Missing GPU is an unverified check. |
| Failure paths | Exercise undersized budgets, invalid extents, stale scale, closed scene, allocation failures, callback error and mismatched attachments. Check ownership counters, no partial submission, retry and teardown. Run package tests with binaries under `.raven`, the Lean command above and `mise run test`. Record each foreground exit status and complete log path separately. |

This design defines the review and test criteria. Implementation, proof sources and executable tests belong to subsequent steps.
