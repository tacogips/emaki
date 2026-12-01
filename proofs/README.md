# Proofs for emaki

Lean 4 models with machine-checked proofs, for the terminal in `src/term` and for the renderer's GPU
bookkeeping in `src/render`. For the terminal the models are the source of truth: the TypeScript is a
port of them, takes its tables from them, and is compared with them on every test run. For the
renderer the models describe code that already existed and are compared with it the same way.

## What is proved

| Theorem | File | Statement |
| --- | --- | --- |
| `DiagramFormula.isqrt_bounds`, `DiagramFormula.cat2_zero_radius`, `DiagramFormula.sat2_zero_radius`, `DiagramFormula.pin_clamped`, `DiagramFormula.sinFixed_bounds` | `Emaki/DiagramFormula.lean` | Integer square root, zero-radius formula behavior, clamping, and fixed-point sine bounds. |
| `DiagramCamera.zoomAt_wf`, `DiagramCamera.zoomAt_fixes_anchor`, `DiagramCamera.fitToBounds_wf`, `DiagramCamera.worldToScreen_screenToWorld_bound` | `Emaki/DiagramCamera.lean` | Camera bounds, zoom anchor preservation, fit validity, and a bounded coordinate round trip. |
| `DiagramPort.lerpSpan_bounds`, `DiagramPort.flipLocal_flipX_involutive`, `DiagramPort.flipLocal_flipY_involutive`, `DiagramPort.transformPort_cardinal_isometry`, `DiagramPort.transformPort_rot_trunc_bound` | `Emaki/DiagramPort.lean` | Span interpolation bounds and local flip involution before rotation; rotation is exact at cardinal angles and bounded under arbitrary-angle truncation. |
| `DiagramReducer.applyOp_valid_touched_ports`, `DiagramReducer.applyBatch_atomic_on_error`, `DiagramReducer.applyBatch_one_undo_step`, `DiagramReducer.undo_preserves_wf`, `DiagramReducer.redo_preserves_wf`, `DiagramReducer.redo_undo_inverse`, `DiagramReducer.undo_redo_inverse` | `Emaki/DiagramReducer.lean` | Touched connector ports are validated on successful operations; batch error and history effects and undo/redo preservation and inverses are proved. General operation and batch well-formedness preservation remain in progress. |
| `Doc.applyEdit_length`, `Doc.mapPos_le_newLen`, `Doc.mapPos_mono` | `Emaki/Doc.lean` | Applying a valid edit produces the exact expected document length; position mapping stays in bounds and is monotonic. |
| `Doc.Selection.clamp_wf`, `Doc.Selection.range_wf`, `Doc.readonly_rejects_user_edit`, `Doc.Range.mapThrough_wf` | `Emaki/Doc.lean` | Clamped selections stay in bounds; read-only mode rejects user edits while allowing selections and programmatic edits; mapped composition ranges remain valid. |
| `History.trim_le_budget`, `History.push_le_budget`, `History.undo_redo_roundtrip`, `History.reset_empty` | `Emaki/History.lean` | Bounded undo/redo trimming never exceeds the byte budget; undo/redo round-trips any entry within budget; reset clears both stacks. |
| `Heightmap.lineStart_strict_mono`, `Heightmap.lineTop_strict_mono`, `Heightmap.lineAtHeight_lineTop`, `Heightmap.lineAtHeight_lt`, `Heightmap.visibleRange_wf` | `Emaki/Heightmap.lean` | `lineStart` and `lineTop` are strictly increasing; `lineAtHeight` is the exact inverse of `lineTop` on every valid line and stays in bounds; visible ranges are well-formed. |
| `Decor.mapMark_wf`, `Decor.resolvePlainColor_mark_wins`, `Decor.resolveRichColor_mark_wins`, `Decor.combineOpacity_le` | `Emaki/Decor.lean` | Mapped marks preserve range validity; plain and rich color precedence obey `mark > line > inline > block > syntax > default`; fixed-point opacity multiplication stays in `[0, 1000]`. |
| `Highlight.invalidateFrom_valid`, `Highlight.advanceFrom_eq_full`, `Highlight.incremental_tokens_eq_full`, `Highlight.converge_checkpoint` | `Emaki/Highlight.lean` | Preserved checkpoints remain valid after edits; incremental tokenization from a valid checkpoint matches full from-scratch tokenization. |
| `Diff.applyDiff_sound`, `Diff.alignHunk_balanced` | `Emaki/Diff.lean` | Applying any valid edit script to its source reconstructs its target; split-pane fillers keep both sides balanced. |
| `Vim.escape_returns_normal`, `Vim.docBoundary_returns_normal`, `Vim.blur_clears_operator_pending`, `Vim.clampNormalCol_wf` | `Emaki/Vim.lean` | Escape and document boundaries always return to normal mode with cleared state; blur exits operator-pending; normal-mode columns stay within line bounds. |
| `Rich.clampMetrics_wf`, `Rich.mapRichSpan_wf`, `Rich.clampBlockLayout_wf`, `Rich.mapRichElement_wf`, `Rich.RichDocWf` | `Emaki/Rich.lean` | Embedded image/video/canvas metrics stay within `1..4000 × 1..10000`; rich inline spans and U+FFFC element anchors preserve validity through edits. |
| `Canvas.BBox.fromCorners_wf`, `Canvas.ShapeKind.bbox_wf`, `Canvas.Camera.clamp_wf`, `Canvas.hitTest_mem`, `Canvas.CanvasDoc.addShape_undo_roundtrip`, `Canvas.CanvasDoc.deleteShape_undo_roundtrip` | `Emaki/Canvas.lean` | Nodetto-style drawing shapes have valid bounding boxes; camera zoom stays in `20%..400%`; hit-testing returns an existing topmost shape; add/delete undo/redo round-trips cleanly. |
| `Hop.feedChar_jump_in_bounds`, `Hop.feedChar_pending_wf`, `Hop.feedKeys_jump_in_bounds` | `Emaki/Hop.lean` | Single-key and multi-key Hop label narrowing preserves well-formedness and every jump lands on a valid in-bounds offset. |
| `Format.trimTrailingWs_length_le`, `Format.trimTrailingWs_idempotent`, `Format.trimTrailingWs_preserves_nonWs`, `Format.Formatter.PreservesSemantics` | `Emaki/Format.lean` | Trailing-whitespace formatting is idempotent and preserves all non-whitespace characters; syntax formatters preserve parsed semantics and leave invalid input unchanged. |
| `Chat.editComposer_preserves_history`, `Chat.submitComposer_wf`, `Chat.appendStreamById_preserves_composer_and_finalized`, `Chat.appendStreamById_wf`, `Chat.navigateHistory_readOnly` | `Emaki/Chat.lean` | Chat composer edits never mutate history; submitting appends a strictly increasing unique ID; ID-addressed streaming chunks never touch the composer or finalized/other messages even across interleaved submits; Vim/Hop history navigation is read-only. |
| `Protocol.wire_eq_direct`, `Protocol.wire_snapshot_eq_direct`, `Protocol.runDirect_append` | `Emaki/Protocol.lean` | Dispatching commands over a lossless wire codec (Canvas/WASM) produces the exact same backend state and render snapshot as direct in-process GPUI dispatch, independent of frame batching. |
| `PageView.NormRect.toPx_in_bounds`, `PageView.expandToSentence_contains`, `PageView.scanned_with_ocr_enables_text_selection` | `Emaki/PageView.lean` | Normalized page highlights project in-bounds at any card or zoomed page size; freehand lasso sentence expansion encloses the raw hit within document bounds; companion OCR enables text selection on scanned page images. |
| `Lasso.filterHits_degenerate_empty`, `Lasso.extractMediaIds_mem`, `Lasso.expandBlockHit_sound` | `Emaki/Lasso.lean` | Shared freehand lasso across Text/Markdown/Rich/PDF surfaces: degenerate polygons produce no hits, selected media IDs belong to existing targets, and block-scoped sentence expansion encloses raw hits within bounds. |
| `CarouselStrip.colLeft_strict_mono`, `CarouselStrip.targetCameraX_never_visible`, `CarouselStrip.targetCameraX_always_visible`, `CarouselStrip.insertColumnAfter_wf`, `CarouselStrip.consumeRightIntoFocused_wf`, `CarouselStrip.expelActiveFromFocused_wf`, `CarouselStrip.visibleColumns_sound` | `Emaki/CarouselStrip.lean` | Niri-style horizontal scrollable-tiling carousel strip: non-overlapping column layout, guaranteed focused-column visibility under `never`/`always`/`onOverflow`, structural invariant preservation across insert/focus/swap/consume/expel, and sound viewport culling. |
| `Session.write_wf`, `Session.resize_wf` | `Emaki/Term.lean` | Whatever input arrives and however the terminal is resized, the grid stays `rows × cols`, the cursor and the scroll region stay inside it, and the scrollback stays within its limit. |
| `Session.write_append` | `Emaki/Term.lean` | Splitting the input into chunks anywhere does not change the result. |
| `Parser.step_bounded` | `Emaki/Parser.lean` | Parameters, collected bytes and the OSC string never exceed their fixed sizes. |
| `Parser.ground_fast_path`, `Parser.step_print_printable` | `Emaki/Parser.lean` | The interpreter's printable-run fast path agrees with the table, and a printed character is never a control. |
| `Parser.Clean.ground` | `Emaki/Parser.lean` | Between sequences the parser equals its initial value. |
| `Snapshot.decode_encode` | `Emaki/Snapshot.lean` | Decoding an encoded terminal returns that terminal. |
| `Snapshot.check_iff`, `Snapshot.load_wf` | `Emaki/Snapshot.lean` | A snapshot that passes the check satisfies the invariant, wherever the bytes came from. |
| `Snapshot.resume` | `Emaki/Snapshot.lean` | Loading a checkpoint taken between sequences and feeding the later output gives the state the original session reaches. |
| `Render.apply_diff` | `Emaki/Render.lean` | Applying a frame's edit to the previous frame gives the new frame. |
| `Render.runs_total`, `Render.merge_distinct` | `Emaki/Render.lean` | Style runs cover a row's text exactly, and neighbouring runs differ. |
| `Render.offsetOfCol_mono` | `Emaki/Render.lean` | Columns map to text offsets monotonically. |
| `Flow.send_inv`, `Flow.ack_inv`, `Flow.ack_all_resumes` | `Emaki/Flow.lean` | Unacknowledged output stays below `high + chunk`, and the reader resumes once everything is acknowledged. |
| `Width.zeroRanges_sorted`, `Width.wideRanges_sorted` | `Emaki/Width.lean` | The width tables are ascending and disjoint. |
| `Gpu.Atlas.place_inv`, `Gpu.Frames.cell_inv`, `Gpu.Frames.beginFrame_inv` | `Emaki/Gpu.lean` | A glyph cell placed in the atlas lies inside the texture and overlaps no other cell of its generation, nor the white texels; this survives growth and reset. |
| `Gpu.Blocks.alloc_inv`, `Gpu.Blocks.release_inv` | `Emaki/Gpu.lean` | A geometry block handed to a text segment is below the limit and owned by no other segment; free and owned blocks account for every block below the high-water mark exactly once. |
| `Gpu.Blocks.alloc_isSome` | `Emaki/Gpu.lean` | Once the up-front count check passes, block allocation cannot fail half way. |
| `Gpu.blocks_disjoint`, `Gpu.instance_in_buffer` | `Emaki/Gpu.lean` | Instances of different blocks occupy disjoint bytes, inside a buffer sized for the block limit. |
| `Gpu.padToBlock_ge`, `_lt`, `_aligned` | `Emaki/Gpu.lean` | Padding rounds the instance count up to the next whole block. |
| `Shader.decode_encode`, `Shader.encode_bytes` | `Emaki/Shader.lean` | The 32 instance bytes decode to the values written: the attribute fields do not overlap and every value is a byte. |
| `Shader.window_clip`, `Shader.clip_visible`, `Shader.vertex_corners` | `Emaki/Shader.lean` | The vertex shader puts a quad's corners exactly on the layout pixels of its rectangle plus slot, and a position is in the clip volume exactly when it is in the view. |
| `Shader.triangles_partition` | `Emaki/Shader.lean` | A covered pixel centre belongs to exactly one of the quad's two triangles, so nothing is blended twice. |
| `Shader.draw_gutter`, `Shader.draw_outside`, `Shader.pixel_untouched` | `Emaki/Shader.lean` | Gutter-clipped text leaves gutter pixels alone; an instance changes only pixels its rectangle covers. |
| `Shader.blendChannel_opaque`, `_transparent`, `_le`, `_between`, `Shader.premultiplied` | `Emaki/Shader.lean` | Blending: an opaque source replaces, a transparent one changes nothing, results stay 8-bit and between source and destination, and the written colour is validly premultiplied. |
| `Gpu.no_growth_to_full_size` | `Emaki/Gpu.lean` | With the ledger's 16 MiB atlas limit a 2048×1024 atlas cannot grow to 2048×2048 (see below). |

The proofs use Lean's standard axioms only (`propext`, `Quot.sound`, `Classical.choice`); there is no
`sorry` and no `native_decide`.

## How the TypeScript is tied to the model

1. **Generated data.** `lake exe oracle gen ../src/term/generated` writes the parser transition table,
   the width ranges and the DEC graphics table. A test fails when the checked-in files differ.
2. **Ported functions.** Each definition has a counterpart of the same name:

   | Lean | TypeScript |
   | --- | --- |
   | `Emaki.Parser.step` | `VtParser.feed` in `src/term/parser.ts` |
   | `Emaki.Screen.*` | `Screen` and `Row` in `src/term/screen.ts` |
   | `Emaki.Sgr.apply` | `applySgr` in `src/term/sgr.ts` |
   | `Emaki.Width.width` | `charWidth` in `src/term/width.ts` |
   | `Emaki.Term.*` | `Terminal` in `src/term/terminal.ts` |
   | `Emaki.Snapshot.encode`, `decode`, `check` | `encodeModel`, `decodeModel`, `check` in `src/term/snapshot.ts` |
   | `Emaki.Render.*` | `src/term/render.ts` |
   | `Emaki.Flow.*` | `examples/wails-terminal/flow.go` |
   | `Emaki.Gpu.Atlas`, `Frames` | placement, frame budget, growth and reset in `GlyphAtlas` (`src/render/atlas.ts`) |
   | `Emaki.Gpu.Blocks` | `SegmentCache` block allocation (`src/render/segments.ts`) |
   | `Emaki.Gpu.padToBlock`, `instanceOffset` | `InstanceWriter` and the block layout (`src/render/geometry.ts`) |

3. **Differential test.** `test/term/oracle.test.ts` generates thousands of random inputs (text, controls,
   valid and malformed sequences, resizes), runs them through the compiled model and through the
   TypeScript, split at random byte offsets, and compares the complete state: grid, cursor, modes,
   scrollback, both buffers, the snapshot encoding and each row's render runs.
   `test/render/gpu-oracle.test.ts` does the same for the renderer: it drives the real `GlyphAtlas`,
   `SegmentCache` and `InstanceWriter` and compares cell positions, texture generations and sizes, and
   block numbers with the model.
4. **GPU conformance.** GLSL has no semantics in Lean, so `Emaki/Shader.lean` transcribes the vertex and
   fragment shaders by hand. `npm run conformance` (`scripts/gpu-conformance.mjs`) then draws random
   scenes with the renderer's real shader sources and instance writer on a real WebGL2 context, in
   Chromium and in WebKit, reads the framebuffer back and compares every pixel with the model. On the
   machine this was written on, all 230,400 pixels of 300 scenes were identical in both engines.

## What is not proved

- The TypeScript itself. Lean does not verify TypeScript; the port is checked by the differential test,
  which is testing, not proof. A divergence on an input the test never generates would go unnoticed.
- That a double-width character always keeps both halves. The operations repair split characters
  (`severAt`, `fixTail`), and the differential test compares the result, but the pairing invariant has
  no proof yet.
- The GPU itself. The shader model is a transcription, and its agreement with a real GPU is measured by
  the conformance run for the scenes it generates (whole-pixel rectangles at device scale 1, nearest
  sampling, up to five overlapping instances), not proved. Fractional positions, glyph snapping
  (`glyphPhase`, `glyphQuad`, the `SNAP_GLYPH` path), other device scales and the scissor are not
  modelled, and another driver could differ in rounding.
- UTF-8 decoding, key encoding, host-only modes (cursor visibility, mouse, paste bracketing), the title,
  and the WebSocket framing. They are covered by ordinary tests.
- Combining characters: the model drops zero-width characters; the TypeScript attaches them to a cell.

## A finding from the atlas model

`GlyphAtlas.grow` allows textures up to 16 MiB (2048×2048), but it reserves the new texture in the
resource ledger before releasing the old one, and the ledger limits atlas textures to 16 MiB in total.
Growing from 2048×1024 (8 MiB) therefore always fails and the atlas resets instead. The model states
this (`no_growth_to_full_size`) and the differential test observes it in the real code. Whether the
intended ceiling is 2048×1024 or 2048×2048 is a decision for the renderer; nothing was changed.

## Building

Lean is installed through mise (`mise.toml` pins the version):

```sh
cd proofs
mise install
mise x -- lake build Emaki oracle     # checks every proof and builds the oracle
mise x -- lake exe oracle gen ../src/term/generated
```

The repository's own build and tests do not need Lean: the generated tables are checked in, and the
differential test is skipped when `proofs/.lake/build/bin/oracle` does not exist.

### Diagram specifications (in progress)

`Emaki/DiagramFormula.lean` proves integer square-root and sine bounds, zero-radius
`cat2`/`sat2` behavior, pin clamping, sine cardinal values and periodicity, and
guide dependency properties. `Emaki/DiagramCamera.lean` proves zoom and fit
well-formedness, zoom-anchor preservation, and the bounded world/screen round trip.
`Emaki/DiagramPort.lean` proves span bounds, local flip involution before rotation,
exact cardinal rotation isometry, and per-axis truncation bounds for arbitrary
rotation, along with center preservation, periodicity and direction range. These
three modules and their oracle families are complete. The reducer model is in progress;
general operation and batch well-formedness preservation and its oracle family remain
outstanding. Oracle smoke probes are examples, not Rust differential testing.
