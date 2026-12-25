# Editor engine port

The reference is `crates/emaki-core/src/editor.rs` at `6937479572a8e8fa83aecd514469fa73a44d409d` (Rust lines 12–539, tests below). This design covers the engine with Vim disabled. The Gekko interaction policy is an addition. No renderer, platform event loop, tokenizer or IO belongs in the engine.

## Contract for review

For every completed engine transition from a valid state, the live document is valid UTF-8, both directed selection endpoints are scalar boundaries in it, and the heightmap line count equals the document line count. Every saved selection satisfies the same condition **in its own snapshot**. Dirty means byte inequality with the last clean snapshot. A rejected edit or recoverable failure preserves all observable state, including redo, preferred column, scroll, composition and revision. A successful replacement, document load or history restore advances revision exactly once.

These claims assume engine-controlled document, history and line count. They deliberately exclude three stronger claims contradicted by Rust.

* Composition is optional metadata. A caller can supply arbitrary offsets and history restoration can leave old offsets in place. Never slice with them unchecked.
* Scroll need not be within the new maximum immediately after a raw edit. Only explicit clamping paths provide that bound for finite inputs.
* The live document need not equal the latest undo entry's after-image. Both unrecorded edits and whole-document loads can break that relationship.

## Package and state

Use Odin dev-2026-12. Keep `editor.odin` in package `editor` with imports `../document` and `../heightmap`. Put the adapter in a separate file in that directory so it alone imports `../../vendor/gekko/ui`. Pass an engine pointer into the adapter. No UI types in core signatures. Tests can drive a scene in memory.

Provide an explicit default config constructor. Zero-initializing a config loses Rust's defaults. Start with read-only false, line numbers true, line height 20, font size 13.5, viewport height 600, scroll 0, revision 0, cursor (0,0), absent composition and preferred column, empty default history and an independent clean copy of the initial text. Initialize the map with the configured height and set its count from the document, including the one empty row for empty input.

Expose Rust's `doc`, `selection`, `heightmap`, `history`, `is_read_only`, `line_numbers`, `font_size`, `scroll_top`, `viewport_height`, `revision`, `composition` and `is_dirty` as borrowed queries or values. Limit `heightmap_mut` use to layout updates such as text heights and blocks. Reserve count changes for engine synchronization. Map revision and editor revision are independent. Use explicit presence flags for ranges and preferred scalar columns since zero is meaningful. Use uint byte offsets and row indices, f32 layout and u64 revision. Check revision capacity before committing a bump and return overflow on exhaustion as an Odin safety choice.

## Transitions

### Replacement and history

1. Compute `changed = from != to || len(insert) != 0` before validation. Call `document.allow_transaction`. Read-only rejects exactly changing Input_Type, Input_Paste, Delete_Backward and Delete_Forward transactions. Selection and Programmatic events pass even for changing edits. Return false without mutation on denial.
2. Build a fresh candidate directly from the source and insertion with `document_build_edit`, constructing its line index once. Require ordered half-open byte bounds, both on scalar boundaries. Propagate invalid UTF-8, size and allocation errors separately from a false result for bad bounds. Keep the original alive through all uses of the borrowed edit, even if insertion aliases selected text.
3. Clamp next anchor and head independently to the candidate length then retreat to scalar boundaries. Clear preferred column on commit. Map present composition through `range_map_through` with Before at start and After at end. Reject mapping overflow. At a pure insertion a collapsed range at the insertion point expands over the inserted bytes.
4. Only when `record_history && changed`, check the charge. If `history_push_would_evict` reports that the entry would be evicted at once, copy nothing and apply `history_push_evicted` at commit. Otherwise call `entry_init` with original and candidate texts and their directed selections. Make `history_push` the last recoverably fallible operation. It clears redo and trims to budget even if the newest entry is itself evicted. Otherwise leave both stacks intact.
5. Move the candidate into place, retire the old document, publish selection and composition, call `set_line_count` and bump once. No automatic scroll in `apply_edit`. An accepted empty edit still applies next selection and bumps without pushing. Replacing bytes with identical bytes can push and bump while remaining clean.

`insert_text` replaces the ordered selection with Input_Type, records history and collapses at start plus inserted **byte** length. Guard addition before use. `delete_backward` and `delete_forward` remove the selection or one adjacent Unicode scalar using document prev/next boundary and the corresponding event, collapsing at the low endpoint. Empty deletion at an edge returns false. All three helpers reveal the caret only on success.

`undo` and `redo` bypass read-only. Empty source returns false. Peek via `history_undo_at` or `history_redo_at` at depth minus one after checking depth. Stage a fresh document from the before or after text and copy the matching selection by value. Then call `history_undo` or `history_redo` into a zeroed entry. On success install the staged document, length-clamp the saved selection, sync count, reveal the caret and bump. Preserve clean baseline, composition and preferred column. The saved endpoints are already valid. Restoring never replays an inverse edit against potentially unrelated live text.

`set_doc` stages a new document and clean copy, resets cursor, composition, preferred column and scroll to zero/absent, synchronizes the existing map and bumps even on equal text. Preserve both stacks, viewport and config. This is allowed in read-only mode. `mark_clean` replaces only the owned baseline. `set_read_only` and `set_composition` assign directly. None of these last three operations increments revision.

### Selection and layout

`set_selection` clamps as above without sorting. `select_all` sets (0,len). Both clear preferred column without scrolling. `selected_text` borrows the ordered slice. `move_left` and `move_right` collapse a nonextended range toward its low/high edge, otherwise step one scalar from head. `move_line_start` and `move_line_end` use the head row's range excluding LF. `move_head` preserves anchor only when extending, clears preferred column and reveals the caret. `move_up` and `move_down` use document scalar column conversion, saving the original preferred column again after moving, even across short rows. Beyond first/last row go to byte 0/EOF. Selection, movement and layout never bump editor revision.

* `set_viewport_height` accepts finite positive values only and reclamps current scroll. `scroll_to` delegates to `clamp_scroll`, `scroll_by` adds then delegates. Core retains heightmap NaN semantics. Reject nonfinite scene inputs before submitting geometry.
* `scroll_to_caret` uses the head row's text top and bottom, excluding block spacing. If top is above the viewport scroll to top, else if bottom exceeds the viewport scroll to bottom minus viewport height. Otherwise leave scroll unchanged.
* `visible_lines` delegates to `visible_range`. Iterate [from,to), including the candidate row at an exact bottom boundary, then clip. A visible row exposes index, document byte range, borrowed line text, text top minus scroll and text height. Use the sparse map for all y conversions. Retain surviving overrides by index when counts change.

## Ownership and error boundaries

The caller owns one initialized engine and supplies an allocator that outlives it. Initialize fresh storage, unwind partial initialization and destroy the document, map, history and baseline exactly once before zeroing. Never shallow-copy live owners. For Rust Clone parity compose document_clone, history_clone, heightmap.clone and a fresh baseline copy. Projection staging instead retains immutable history snapshot payloads in independent stacks; their original allocator must outlive the last reference. Borrowed views expire on mutation or destruction. Stage copies before freeing even on self-assignment. Use a fallible byte copy for the baseline and free nonempty storage with the same allocator. No retained scratch or callback strings.

Use (applied, document.Error) for fallible Boolean operations. Defer destruction of staged owners, clearing moved sources. Push consumes and zeroes the entry only on success. Destroy an unconsumed entry on failure. A successful history move leaves a deep clone on the opposite stack and returns a separate owner requiring `entry_destroy`. Never retain a peek across a stack mutation. Default history budget is 32 MiB with charge 128 plus both text lengths. Full snapshots and a staged document cost linear time and transient space per replacement. The existing heightmap traps on allocation failure or size overflow. Recoverable rollback covers returned errors only.

## Gekko scene adapter

Follow `vendor/gekko/ui/scene_test.odin` frame and effect ordering. The host owns the Window, allocates one stable nonzero ID per editor and closes the window. During begin_frame, push the content clip, add a focusable Ordinary target, add non-pickable decorations, then pop. Propagate frame errors and abort failed builds. Stage the new content rectangle and proposed clamped view for drawing. Publish geometry and apply viewport height only on successful commit_frame. Deliver commit effects too, including target disappearance. A failed frame keeps prior input geometry.

Route input_down/move/up/cancel through the window once and consume ordered effects for this ID. Focus enables the caret. Down fixes a hit-tested anchor and collapses selection. Captured Move and final Up extend from that anchor even outside the target, clamping to visible content edges. Up and Cancel end dragging. Blur hides the caret and clears drag state. Respect independent window_focus and window_capture, including cancellation without blur. Allow read-only selection. Gekko has no wheel effect here. Route a host wheel point through window_pick and call scroll_by for the winning ID with positive pixels downward. Redraw after scrolling or selection changes even if revision is unchanged.

Supply borrowed shaping context and two synchronous procedures over the same shaped line, font and layout. Hit takes row, LF-free text and local x and returns a row-relative byte offset. Measure takes row, text and a boundary byte offset and returns local caret x. Both return success flags. Convert y via line_at_height(point.y − content.top + scroll), using the owning row for above/below blocks. Bound hit bytes to line length before adding line start and clamping to a scalar boundary. Invalid hits leave selection unchanged. Skip failed or nonfinite geometry. Never estimate x from byte or scalar counts.

Draw a narrow focused collapsed caret at measured head x. For selection intersect ordered bytes with each visible row, measure both local endpoints and clip the span between their x positions to the text band and viewport. Give a selected LF a narrow end marker even on an empty row. Never paint block space. This two-endpoint policy assumes a contiguous visual span per row. Discontiguous bidirectional selections would require a shaped span iterator. Gekko rectangles carry no syntax or Vim semantics.

## Deferred Rust dependencies

| Dependency | Rust surface and missing behavior |
|---|---|
| Construction and cloning | EditorConfig::default uses PlainText, Vim disabled and Palette::fallback. EditorEngine::new initializes DecorationStore, IncrementalHighlighter, palette and optional VimController. Derived Clone includes these fields. Omit unsupported fields until their types exist. |
| Decorations | decor, decor_mut and apply_edit's map_through_edit. Rust has no explicit decoration reset in set_doc, undo or redo. |
| Language and highlighting | language, set_language (bumps), tokens_for_lines, highlight_is_approximate, catch_up_highlight (negates catch_up). apply_edit invalidates from old first row through new insertion-end row with signed line delta. set_doc, undo and redo reset highlighting. |
| Palette | palette and config construction/storage. Adapter colors are host inputs. |
| Vim | vim_enabled, set_vim_enabled (always bumps), vim_snapshot, cursor_shape, allows_text_input, handle_vim_key, on_blur and set_doc's on_document_boundary. Input permission combines writable state with controller permission. Key dispatch returns consumption and optional Ex name/args, routing Move through selection and reveal, Replace through recorded InputType and reveal, Undo/Redo through history, None through no action. |

The edit helpers inherit deferred apply_edit hooks. Keep the implemented core paths usable without placeholder controllers, token results, palettes or successful stub tests.

## Acceptance and verification plan

Port the following tests into Odin under the target. Keep the original Rust names and commit as provenance. These are planned checks.

* `editor_engine_edit_undo_redo_and_vim` uses `"fn main() {\n    println!(\"hi\");\n}\n"`. Start clean with four rows. Insert `"// hello\n"` at zero, expect dirty and five rows, undo to clean/four, redo to dirty/five. Check exact bytes, selections 9 → 0 → 9 and revisions 1 → 2 → 3. Defer Rust language config, Block → consumed i → Bar and allows_text_input assertions to their real modules.
* `highlight_status_and_catch_up_converge_after_offscreen_edit` remains blocked by the highlighter. Preserve the fixture of 7,000 copies of `let value = 1;` joined by LF, prepend `/*`, request [6500,6501), expect approximate and first catch-up false. Catch up to completion, still approximate until re-request, then exact tokens matching a sequential Rust lexer through line 6500. Do not count the fixture alone as passing.
* Replace reversed (9,1) in `"a漢\n🙂z"` with `"é\nQ\n"`. Expect `"aé\nQ\nz"`, three rows, cursor 6, composition [1,9) mapped to [1,6), undo restoring direction and redo restoring the replacement. Exercise interior-byte rejection versus selection retreat, isolated LF, trailing LF, combining scalars, vertical preferred column across a short row and boundary deletes.
* Cross all six events with both read-only values, changed/empty, recorded/unrecorded and invalid ranges. Assert full state on rejection. Test identical replacement, redo after unrecorded change, redo invalidation on push, undo through set_doc, mark_clean then undo/redo, stale composition after restore and mapping overflow. Mutate caller buffers after initialization and insertion, insert a borrowed selection, restore repeatedly, evict oversized entries and destroy independent clones in either order. Track leaks and inject failures at document staging, baseline copy, entry creation, push reserve and restore clone/reserve.
* Exercise zero, negative, NaN and infinite viewport updates, exact row edges, oversized text rows, sparse blocks and raw shrink with stale scroll. In a headless Window test overlapping targets, outside drag, Up, Cancel, Blur, removal, failed frame, clipped rectangles and wheel routing. Use a nonuniform shaped fixture with byte stops 0,1,4,8 for `a漢🙂`, distinct x stops and an invalid interior hit. Assert actual commands and focus/capture, including nonzero content origin and scroll.

### Bounded model and independent replay

In `editor.qnt` represent text as a list of scalar IDs for a, LF and é with widths 1,1,2. Derive boundaries by prefix sums and rows by LF counting. Start empty with default engine settings. Bound text to six scalars, action offsets to 0…13, inserted lists to length two, combined stack depth to three and trace steps to 60. Disable transitions exceeding model capacity before sampling. Do not simulate artificial engine rejection or eviction. Use 20-pixel rows, viewport choices 600, 20, 40 and invalid 0, and bounded signed scroll deltas. Keep exact integer geometry, including the bottom edge row.

Record `op = "init"` initially and store op and all arguments in each post-state, including event, record flag, range, inserted IDs, directed next selection, optional composition and numeric controls where relevant. Reset unused arguments deterministically. Model selection, composition, read-only, replacement, insert/delete, load, mark clean, undo/redo, viewport, scroll and reveal. Compute replacement by splitting lists at valid prefix sums. Derive expected history as before/after pairs with directed selections, filter decisions, return status, revision and dirty by value. Model raw edit and helper reveal separately.

Check `safe` after initialization and each action against the review contract. Include pre-state witnesses for rejection identity and revision delta, valid retained snapshots, count agreement, ordered visible range within row count and scroll bounds immediately after explicit clamp. Exercise traces reaching rejected read-only change, accepted empty edit, multiline replacement, undo then branch and load then undo. Report reached cases separately from randomized sample count.

In `replay/main.odin` import editor `".."`, document `"../../document"` and q `"../../../vendor/raven/quint-odin"`. Follow the document replay's q.Driver and q.run_cli structure. Decode typed actions separately from expected fields. Construct a fresh real engine from constants per trace. Apply only action inputs through public operations. Reject malformed inputs and unknown operations. Copy retained data out of per-step arenas. Capture actual pre-state witnesses before dispatch. Compare init and every step, including status, exact UTF-8, baseline, dirty, directed selection, composition presence and endpoints, flags, revision, both stacks in order with complete snapshots, counts, viewport, scroll and visible range. Derive actual bytes and geometry from engine queries. Never initialize or repair actual state from model outputs. Clean up on every exit. A deliberately changed expected field must fail at its own step.

### Lean scope

In `proofs/Editor.lean` prove selection safety for replacement over lists of Unicode scalars with positive UTF-8 widths and unbounded Nat offsets. Define B(xs) as all prefix byte sums including zero. Define snap(xs,p) as the largest member of B(xs) ≤ min(p,bytes(xs)). Prove existence, membership, greatestness and identity on boundaries by prefix induction. For old = L ++ removed ++ R and new = L ++ inserted ++ R prove that snapping each requested endpoint gives a valid directed pair in new and that bytes(L) + bytes(inserted) is already fixed. Deduce that storing the valid old pair and snapped new pair permits either restore by length clamp alone. No sorry, admits or new axioms. This is a mathematical proof. Odin UTF-8 validation, finite arithmetic, allocation, history lifetimes and scene behavior require separate tests.

### Execution evidence for implementation

From the repository root with installed tools and the pinned CLI, run in the foreground.

```sh
mise exec -- odin test odin/editor -out:.raven/editor-test
mise exec -- odin check odin/editor/replay
mise exec -- .raven/raven quint check odin/editor/editor.qnt
RAVEN_RUNNER=odin/editor/replay mise exec -- .raven/raven quint test odin/editor/editor.qnt safe 100 60 12345
mise exec -- .raven/raven lean prove odin/editor/proofs/Editor.lean
mise run test
```

Run the repository suite in a checkout authorized for its build outputs. Its current dependencies build outside this target and do not exercise editor automatically. Record command, final exit status and complete log path under `.raven/` for each run. Keep seed and failing ITF there, shrink deterministic failures against the real runner and confirm the minimized case before and after correction. Only a promoted regression belongs under target tests. Separate Odin acceptance, bounded replay coverage and Lean proof scope in reports.
