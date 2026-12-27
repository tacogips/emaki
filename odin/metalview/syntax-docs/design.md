# Incremental syntax color in the Emaki window

Design handoff for Odin dev-2026-12 on macOS Metal. The deliverable at this stage is this document alone. The invariants below were checked against the current call sites and the proposed interfaces in `odin/highlight/design.md` and `.raven/styled-contract/design.md`. They are implementation and test obligations. No native execution or completed proof is claimed.

## Scope and owners

| Owner | Responsibility |
| --- | --- |
| `odin/editor/editor.odin` | Publish one value describing the most recent committed document transition. Keep language, rendering and scheduling out of the engine. |
| `odin/metalview` | Bind language to the borrowed engine, own one serialized highlighter when enabled, map and cache colors during prepare, expose whether the committed viewport still needs refinement. Keep shaping, input and compositing shared with plaintext. |
| `odin/mac` | Supply the opened path, drive real window draws and coalesce follow-up damage on the host thread. Keep file identity, save, IME, focus, submission and smoke protocols intact. |
| Concurrent dependencies | Highlight owns detection, lexers, checkpoints, cache, token batches and advancement. Gekko text owns Color_Run, glyph attribution, rasterization, upload and painting. Use their public contracts directly. The coordinator supplies the vendor revision, build tasks and full suite. |

Only the three Emaki packages above are implementation targets. No dependency copies, new file watcher, CLI mode, GUI test launch, build configuration changes or extra rendering passes for tokens. Keep generated artifacts under `.raven`.

## Document and language transitions

**Invariant 1.** Each engine revision has either a certified transition from its immediate predecessor or a reset marker. The descriptor is read-only to observers and never consumed globally.

Add a small by-value record with kind (initial, edit or reset), old and new u64 revision, first old line f, last affected new line g (both inclusive, zero based) and signed int line delta d. Zero irrelevant fields. Initialize with the engine, copy in engine_clone and clear on destruction. Use the same transaction for direct changes, typing, delete and composition replacements, regardless of history recording.

1. In engine_apply_edit, after successful document_apply_edit on the clone and while both documents exist, use document_line_at_offset(old, edit.from) for f and document_line_at_offset(staged, edit.from + byte_length(edit.insert)) for g. Compute d as new line count minus old line count in signed arithmetic. Check the endpoint, conversions, difference and revision before any history mutation. Keep only numbers, even for insertion borrowed from the old document.
2. Publish alongside the document and revision after composition mapping and the last fallible history operation. Include accepted empty edits that bump revision. Rejection, allocation failure, overflow, empty undo/redo and non-document actions preserve the preceding descriptor. Never derive the interval from selection, viewport, caret or a render-time text diff.
3. Successful engine_set_doc (even identical bytes) and restore in either history direction publish reset. History stores snapshots without reliable edit spans. Undo and redo keep the active language and restart exact state as required by the highlight contract.

The unchanged prefix through the start of f preserves the lexer state entering f. After the replacement endpoint, the remaining bytes are identical. Each new row i strictly beyond g starts after a shared LF and equals old row i − d. The row containing the endpoint may include a joined suffix. For example deleting the LF between rows 4 and 5 gives (4,4,−1), inserting two LFs within row 4 gives (4,6,+2). This also handles trailing empty lines and a CR gaining or losing a following LF.

**Invariant 2.** Before any token request the highlighter describes the current engine and language. Maintain a private synchronized revision distinct from the committed frame stamp. If equal, do nothing. For an edit whose old revision equals the synchronized revision and whose new revision equals the engine's immediate successor of that old revision, call invalidate_from(f,g,d) exactly once. Check successor without wrap and validate the interval against the new document. In every other changed case reset, including skipped revisions, missing metadata and replacement. Advance the synchronized revision immediately after invalidation or reset. A later failed prepare must never apply a shift twice. Each view tracks its own progress. Never carry a cursor across engine lifetimes.

In mac/main.odin the load buffer expires after engine_init and Host owns the cloned path. In host_init immediately after successful metalview.init and registering .View for cleanup, bind h.path through highlight.language_from_filename before session setup or first prepare. Use the empty path for scratch and smoke. No path parsing in draw. Default metalview.init remains plaintext. Unknown extensions and explicit empty paths disable highlighting without initializing a lexer, allocating runs or scheduling syntax work.

The host currently opens at startup and has no separate disk reload command. Provide a path-aware replacement alongside input.odin's load(v,s). Use the same binding helper on every path-bearing load or reload, including same-language and same-byte replacements. Retain the detected ID for existing pathless same-document load calls. For a changed path pass the new path explicitly, including empty for scratch. Borrow the path only during detection. Stage any needed highlighter initialization before engine_set_doc, destroy staged owners if it fails, then install or reset without allocation before input refresh. A failed replacement preserves the previous language and document pairing. A language-only switch invalidates the frame stamp via a syntax configuration generation, even at unchanged revision. Clear obsolete refinement demand. Save and mark-clean leave syntax alone.

## Bounded work and redraw

**Invariant 3.** A committed batch belongs to one revision, language and candidate window. Exact rows match a fold from row zero. Approximate rows may differ in color only.

Use frame.odin's validated heightmap window [F,T), including partial bands and gutter-only measurement. Reject excess count before syntax work. Skip requests for suspended or empty windows. For enabled syntax synchronize once, then call tokens_for_lines on that window once per prepare with contract defaults K=32, B=2000, capacity=4096. Check batch.first, count and sentinel bounds. Slot i uses batch_line(&batch,i), with source bytes relative to row F+i. Defer batch_destroy on every exit. Never keep a batch view, borrowed token array or document slice in an entry. A matching exact committed window at the same revision and language may reuse its stored runs for pure geometry or presentation changes if palette and display policy also match.

Per request at most B prefix transitions plus T−F visible transitions, counting hits. No document-wide text comparison, token array or prefix scan in render. Line bytes, state depth, checkpoint maintenance and batch storage have separate costs. Row limits do not bound those bytes. The existing initial focus retry in ensure_prepared may prepare twice. Reuse the first batch's committed colors on a focus-only second pass and defer further syntax advancement to the next draw. Geometry queries use geometry_fresh independently of syntax progress.

**Invariant 4.** A stable visible approximate window with available drawables and successful prepares receives another bounded advance until exact. An exact window requests no more syntax frames.

- Publish a refinement bit from batch.approximate only on successful frame commit. Preserve it on a same-window focus-only reuse. Include it in needs_redraw independently of present_dirty and geometry_fresh. A completion may clear presentation damage but cannot clear refinement. A changed viewport or revision supersedes the old target on the next prepare.
- In frames.odin's host_draw after successful encoding and slot registration, if refinement remains, use retain_damage once. Existing host_tick drains slots, clears coalesced deferred_damage when capacity returns and calls request_damage outside the draw callback. Carry ordinary damage for edits, scrolling and prepares triggered by input. Preserve skipped drawable, abandoned buffer and backpressure handling. No work on the GPU callback thread.
- Each follow-up reissues tokens_for_lines. Its own advance reduces the remaining exact prefix distance D by at least min(B,D) and the same request returns exact when it reaches F. Thus at most ceil(D/B) additional requests for positive D under stable conditions. No second catch_up budget, polling of historical furthest or dependence on the highlighter's sticky approximate flag. A backward seek may immediately be exact.
- Clear refinement on exact commit, empty content or disabling syntax. Suppress scheduling during suspension, failure and close. Resume on normal resize damage. Preserve unrelated pending damage and smoke timer phases. Allow the existing non-smoke timer to invalidate when slots and deferred damage drain. Never spin on allocation errors or a missing drawable.

## Display coordinates and proof obligation

**Invariant 5.** Color is applied to the same display bytes as the retained text.Line. Syntax cannot change logical indices, advances, stops, affinities, row placement or clipping.

Use display.odin's existing Display_Map.pairs. The source excludes LF and includes CR. A tab emits 4 − column mod 4 ASCII spaces, a final CR with has_lf emits nothing, every other hard break emits U+FFFD, and ordinary scalars retain their UTF-8 bytes. Advance columns by spaces emitted for tabs, zero for omission and one otherwise. Validate ordered disjoint source intervals including bounds and exact scalar boundaries before narrowing uint to int or using a flooring lookup. Reject malformed endpoints even on unknown tags. Map both endpoints through the same pairs, using display_of_source or a monotone traversal equivalent at boundaries. Drop [x,x) including fenced empty tokens and omitted CR. Preserve gaps, discard default-colored spans and optionally merge touching identical colors. Pass sorted nonempty half-open display intervals to Gekko. Leave grapheme projection, ligatures, fallback and bidi glyph ownership to rasterize_styled.

For source `a\t界\r` followed by LF the pairs are (0,0), (1,1), (2,4), (5,7), (6,7). The tab colors three spaces, the CJK scalar colors bytes [4,7), and the CR contributes no ink. A hit at display byte 7 still selects source byte 5. Keep source_of_display's earliest tie, caret flooring, LF marker, selection direction, IME projection base, marked underline and scroll anchoring unchanged.

In the future `odin/metalview/proofs/Syntax.lean`, model valid scalar sequences with positive source byte widths and a column-threaded display emission function including final-CR context. Define S(i) and D(i) as byte lengths of the first i source and emitted scalars in that fixed row. Prove by induction that the pair construction produces exactly (S(i),D(i)) from zero through the two ends. Prove strict increase of S, monotonicity of D, exact forward lookup at S(i), and that [D(i),D(j)) is precisely the concatenation of emissions for [i,j) with its incoming column and original row context. Derive in-bounds scalar endpoints, order and disjointness for mapped token lists and coverage preservation under empty removal. Characterize equal adjacent D only at omission and prove earliest inverse tie there. Never assume a bijection. Audit axioms with no sorry, admits or new axioms. UTF-8 decoding, machine arithmetic, native shaping and Odin lookup equivalence require differential tests.

## Raster identity, palette and failure

Use straight opaque RGB bytes divided by 255 on the default white background. Preserve Style.text for gaps, unknown tags and all plaintext. Keep gutter and decorations independent.

| Tags | RGB |
| --- | --- |
| keyword, json-bool, json-null | #7131A1 |
| type, heading | #005A91 |
| function, json-key | #1746A2 |
| variable | #243449 |
| string, json-string | #126334 |
| number, json-number | #944000 |
| comment | #506650 |
| meta | #85426D |
| punctuation, json-punct | #465366 |
| operator | #803049 |
| json-invalid | #AE142B |

**Invariant 6.** Reusing a body sprite implies identical shape and raster inputs. Preserve entry_reusable's row, exact source, LF context, font generation, size and display policy checks; the engine revision is not part of the shape key, and stored colors are reused only at the revision they were resolved at. Incremental invalidation applies to the lexer. At unchanged revision a corrected distant row can have identical bytes and different colors.

Extend the body raster key with plain/styled mode and the exact ordered resolved (from,to,rgba) sequence alongside default RGBA, both scales and device. Compare contents explicitly, never slice addresses or hash alone. Resolved values capture palette changes. Approximation is frame metadata, so equal output can reuse the sprite on convergence. Use ordinary rasterize for empty runs and labels, otherwise text.rasterize_styled(&bm,&e.line,base,runs,v.scale,v.allocator). One synchronous bitmap and upload per body miss, at most one body draw per visible row with ink. Keep build_draws, encode_composite, separate gutter labels and marked-text overlay order. No token shapes, textures or draw calls.

**Invariant 7.** The committed scene, rows, run keys, sprites, usage and refinement status change together or remain usable as a unit.

- Use exact-size owned run slices for committed and next body keys. Count checked length times size_of(text.Color_Run) for both in entry_usage under max_display_bytes alongside text and pairs. Include fresh rows and staged replacements in stage_extra, charging shared entries once. Preflight before allocation. A two-pass traversal can compare and count before allocating only on a miss. Keep temporary batch and dependency allocations separate, release them promptly and measure peak and live allocations in tests.
- Register fresh and restaged entries before fallible work. Guard partial run ownership even before has_next is set. Keep prior keys and sprites intact through upload, label preparation, scene measurement and adapter_commit. Destroy temporary bitmaps on all paths. Fail visibly on dependency, size, allocation, upload or scene errors. Never publish a partial or falsely exact row.
- On failure abort the scene as appropriate, discard adapter staging, destroy fresh entries and every next owner, restore scale and budgets and keep previous draw borrows valid. Reject stale input by the existing stamp. Valid private lexer progress may survive. On successful adapter_commit clear old draw borrows, promote keys with sprites by move and zero, evict unclaimed entries, publish the new table, draws, stamp and refinement without fallible work. Destroy all owners on teardown. Keep immutable textures alive through retained-reference command buffers and drain submissions before destroying the view and painter.

## Acceptance matrix

All rows are pending. Keep existing assertions and smoke behavior. Run without a window.

| Case | Required observation |
| --- | --- |
| Host binding | Exercise the helper used by host_init with mixed-case .rs, .jsonc, .md, .tsx, unknown, scratch and smoke. Reload identical bytes under another suffix, reload the same path, fail a replacement and switch to plaintext. Check actual selected language, reset, colors and zero plain syntax work. |
| Engine transitions | Independently count LF bytes before each endpoint in old and new test strings. Compare descriptors for multiline paste, join, split, EOF, CRLF, Unicode, accepted empty edit, IME replacement without history, clone, read-only rejection, invalid UTF-8, failed history allocation, overflow, set_doc, undo and redo. |
| Incremental differential | Compare exact visible tokens and resolved runs with uncached tokenize_line from zero and an independent prefix expansion oracle. Exercise all languages, nested comments, JSON stack changes, fences, aligned and unaligned shifts, same-count multiline edits, two skipped revisions, intervening restore and failed prepare retry. Check invalidation arguments and counts, including one reset for a gap. |
| Progress and idle | Use 7,000 Rust rows with an offscreen opener and row 6500 visible. Force a small budget as well as defaults. Verify approximate then exact recoloring without an edit or reshape, remove opener and repeat. Count hits plus misses, follow-up damage, focus retry, late completion, saturation, scroll back, suspension, close and timer shutdown with deterministic host state and no GUI. |
| Mapping and geometry | Enumerate boundaries and invalid interior bytes on blank, tab, CRLF, isolated break, combining, CJK, emoji, ZWJ and bidi rows. Compare colored and plain line metrics, caret and hit positions, backward selection, LF markers, IME caret and underline, clipped partial rows and scrolling at offset origins. |
| Cache and failure | Check identical runs in different storage, changed runs at fixed revision, style and scale changes, selection-only redraw, overlapping scroll, disjoint jump and many tokens on one row. Assert shape/upload counters and draw counts. Sweep allocation failures, run budget, upload, label and scene failures after staging. Verify old frame readback, no double invalidation on retry, bounded residency and zero leaked owners. |
| Real Metal differential | Reuse gpu_test.odin's private BGRA8Unorm target, aligned blit and Completed check at 1×, 2× and fractional independent scales. Compare active channels within two byte values against independently placed premultiplied CPU references. For separated ASCII ink use ordinary uniform whole-line rasters in known palette colors as independent witnesses for multiple tags and gaps. Check nonempty ink, unchanged background, selection, caret, clip and gutter. Read back before and after convergence and reload. Report first mismatch and maximum delta. Missing GPU access leaves this open. |

## Verification handoff

At source review the visible highlighter implementation and vendor styled API were incomplete. Use the contracts above until the coordinator supplies them. No implementation, proof file, test binary or suite run in this design stage. Each command below is **not run**, with no exit status or completed log. Planned logs are under `.raven/` at the checkout root.

| Foreground command after integration | Planned log |
| --- | --- |
| `mise exec -- odin test odin/editor -vet -out:.raven/editor-test` | `.raven/syntax-editor.log` |
| `mise exec -- odin test odin/metalview -vet -out:.raven/metalview-tests` | `.raven/syntax-metalview.log` |
| `mise exec -- odin test odin/mac/sync -vet -out:.raven/mac-sync-tests` | `.raven/syntax-sync.log` |
| `mise exec -- odin test odin/mac -vet -out:.raven/mac-tests` | `.raven/syntax-mac.log` |
| `mise exec -- odin build odin/mac -vet -o:speed -out:.raven/emaki` | `.raven/syntax-build.log` |
| `mise exec -- .raven/raven lean prove odin/metalview/proofs/Syntax.lean` | `.raven/syntax-lean.log` |
| `mise run test` (coordinator only) | `.raven/syntax-suite.log` |

Capture complete stdout and stderr for each command, wait through terminal exit and record final status and absolute log path. Incomplete logs, missing dependencies and unavailable Metal cannot pass. Keep proof scope separate from native, model and GPU coverage.
