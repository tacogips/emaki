# Metal viewport styles and engine highlighting

Design review for Odin dev-2026-12 on macOS Metal. This step changes only this document. The implementation, proofs, replay and tests below are acceptance obligations. No build, proof, model or GPU result is claimed.

## Scope and ownership

The migration boundary is [the engine handoff](../../editor/style_docs/design.md#coordinator-handoff), lines 48–64. The current [editor implementation](../../editor/editor.odin) supersedes the lexer ownership and synchronization rules in the older Metal syntax design. Behavioral references under `.raven/emaki-baseline/crates` are `emaki-core/src/editor.rs` (language, status and offscreen edit test) and `emaki-gpui/src/kit/text_element.rs` (colored_runs, row geometry, backgrounds and paint masks). Use the plain editor path.

| Owner | Contract after the switch |
| --- | --- |
| Editor | Own the document, language, one lazy lexer, checkpoints, demand, decorations and palette. All edit routes already map and invalidate at publication. Load and history restore reset highlighting and retain raw owner data. |
| Metal view | Borrow a live engine on the serialized host thread. Detect filename IDs, stage bindings, schedule work, own the index, bounded row storage, style scratch, raster keys and committed draw data. Retire `Syntax.engine`, mirrored language authority, synced revisions, `syntax_sync` and view invalidation/reset counters together with the old fetch path. Never consume Transition to drive highlighting. |
| Mac | Keep `host.odin` startup through `syntax_bind` and `frames.odin` focus retry, damage, coalescing, submission and completion contracts. No new callback, thread, file IO or event loop. |
| Gekko and adapter | Keep CoreText shaping and Metal compositing, editor scene targets, selection, scrolling, hit testing and caret source. No changes outside `odin/metalview`. |

Integrate into existing syntax, input, cache, view and frame paths in one buildable change. Preserve current edits in frame.odin and view.odin, including shape and Vim stamp fields and projected caret handling. Leave caret_shape.odin, viewport_caret_test.odin, other workflows' documents, dependencies and mise.toml untouched. Later reports belong only in this directory as implementation.md, tests.md and review.md. The coordinator owns task registration and the full suite.

## Reviewed invariants

### 1. A path load publishes the document and language together

Keep the signatures of `syntax_stage`, `syntax_discard`, `syntax_install`, `syntax_bind`, `syntax_language`, `load` and `load_path`. A stage contains a detected, valid ID from `hl.language_from_filename` and enough identity and revision information to check its use. Never retain the path, allocate a highlighter or change visible state during staging. Empty and unknown paths select PlainText. Read the actual language through `editor.engine_language` even before a bind and after external engine changes.

Let M = max(u64) and r be the current engine revision. Check by subtraction before mutation.

* Direct bind requires r ≤ M − 1. Reserve one increment even for the current ID. Plain load also needs only one increment and retains the language.
* In `input.odin:load_path` require r ≤ M − 2 **before** load. Stage first, call the existing load path once, discard on error or no publication. Insert no intervening engine mutation. Install only on the same engine at r + 1. Preserve the existing Input_Result and capture cancellation behavior.
* Direct install consumes a stage at r. Both installs call `engine_set_language` exactly once. Its only errors are invalid ID and exhausted revision, excluded above. Treat stale or reused stages as caller errors before mutation. No fallible work remains after load. The load transition ends at r + 1 and survives the language bump to r + 2. Never synthesize another document transition.
* On success clear hold, refinement and reusable syntax commit, update binding generation without wrapping and invalidate presentation. The engine revision itself can identify the new binding. On preflight failure return .Engine with last_engine = .Overflow. Invalid text and failed load preserve prior document and language, history, selection, composition, decoration borrows, lexer progress, frame, demand and capture. Diagnostics may change. Lazy first-request OOM is a prepare failure after a successful binding.

This argument relies on serialized use and the current allocation-free setter. If installation becomes fallible after preflight, require an editor transaction `engine_set_doc_and_language(e: ^Engine, text: string, lang: hl.Language_Id) -> editor.Error` with both increments reserved and no partial publication. A compensating load cannot restore borrows or history.

### 2. Each scheduled pass spends at most one engine advance

Use the existing heightmap-derived Window [first,to) and row limits. Keep a committed phase of exact, catching up or requery, scoped to the engine revision, language and window. A pending phase describes the displayed frame. Engine status alone cannot authorize displaying an older result.

| Prepare condition | Work and successful publication |
| --- | --- |
| Suspended, empty or PlainText | No highlight call. Clear obsolete demand. Still resolve visible plaintext decorations. Suspension invalidates reuse for resume. |
| New demand or unusable stored rows | One `engine_tokens_for_lines(eng, first, to, v.allocator)`. Validate first, monotone offsets starting at zero, count + 1 sentinel and token count. Use `hl.batch_line` with relative slots. Require batch.approximate to agree with `engine_highlight_is_approximate`. Publish catching up if approximate, otherwise exact. |
| Same approximate demand with reusable colors | One `engine_catch_up_highlight`. Reuse the whole displayed batch. Pending stays catching up. Done moves to requery and keeps refinement scheduled. Catch-up leaves the last batch flag unchanged. |
| Requery | Request the window once on the next pass. Only a successful exact frame ends refinement for this demand. |
| Exact reuse or matching focus-only retry | Zero advances. Consume `syntax_hold_progress` once, retaining phase and colors even at requery. A changed demand must never borrow stale colors. |

Check hold before advancing. Keep `refinement_pending` gated by usable, committed and unsuspended state, and `needs_redraw` true through requery. Preserve one coalesced mac follow-up. Geometry refresh and encode retries must not drain demand synchronously. Never combine catch-up and fetch in one pass. Default budget is 2,000 advance rows plus requested rows on fetch. With fixed demand and successful scheduled passes the engine decreases remaining distance to its bounded target, then the next fetch can use the exact state. Edit, language change or scroll may start a different request. Release every owned batch once with `hl.batch_destroy`. An active engine may retain valid progress on error. Retry from the committed phase without undoing progress or invalidating twice.

### 3. Only visible decorations enter the frame

Initialize one `decor.Decor_Index` with the view allocator and destroy it with the view. Borrow `engine_decor` and `engine_doc` afresh. Use `index_prepare` with engine revision as doc_gen. Currentness includes store identity, store revision, document identity and generation. Store-only changes must invalidate both frame freshness and resolved color reuse even when the editor revision is unchanged. Never read an old index after a failed rebuild.

The available index builds over all stored entries once per changed key. Viewport-only means only window queries, row resolution, geometry and painting. No whole-document row table, per-row owner scan or `store_resolve_line_formats` in prepare. Query spans over visible byte coverage, points over [first row start, next excluded row start) with include_eof only for the final window, and formats over visible lines. Handle trailing empty rows and empty documents. Use `index_mark_at`, `index_format_at` and `index_row_boundaries` on current hits. Keep canonical ordinal order even when merging point and span hits. Use `index_line_format` or the lowest ordinal hit per row. Never fill gaps from a second format. Format anchors may clamp after restore. Clip spans to real LF-free row bytes and ignore points beyond EOF. Width-bearing points contribute geometry only, once on their owning row. Never retain owner or marker string borrows in a frame.

### 4. Paint changes preserve source bytes and metrics

Obtain the read-only `engine_palette` on demand and propagate materialization failure. Use `decor.palette_token_color` for every known tag, including overrides. Missing or removed tags contribute no ink override. Delete the Metal token color table. Keep the existing host Style for base text, target clear, surface, selection, caret and gutter so the default light window and explicit set_style remain coherent. Use palette.composition for marked input. This compatibility choice differs from GPUI's palette.text default. The engine exposes a cloned Config.palette and no mutable palette generation. Test overrides through configuration. Live theme replacement would need `engine_set_palette(e: ^Engine, p: ^decor.Palette) -> editor.Error` with atomic clone and an observable revision bump or palette generation, plus host redraw notification. Never mutate a borrowed palette.

1. Validate every line-relative token for ordered, half-open, scalar-aligned endpoints within LF-free source, including unknown tags and zero-length tokens. Check absolute conversion with `engine_line_token_range` against that same revision. Clip numeric mark endpoints before subtracting the row start or converting to int. Interior mark bytes are legal metadata. Map through `display_of_source` using its floor rule, never slice at an interior byte. Preserve four-column tabs, omitted CR before LF, replacement of isolated hard breaks and the existing inverse stop policy.
2. Partition by row, token and clipped mark boundaries. For each nonempty interval start with base, syntax then first line color. Visit overlapping marks in ascending owner bytes and stable list order. Each present color replaces the current RGBA, then that mark's opacity multiplies alpha through `rgba_mul_alpha`. Apply line opacity last. A later color replaces earlier attenuation. Preserve explicit zero, transparent and normal values. Resolve each other property independently, last present wins. Ordered mark backgrounds blend in order. Drop collapsed display spans and base ink only after resolution. Merge touching equal runs. Require sorted disjoint nonempty display-byte ranges and finite valid straight RGBA.
3. Reuse the same mapped string, shaped line, advances, caret stops, hit tests and IME geometry. Measure endpoints from that line. Never estimate x from byte count or shape substrings. Build clipped line backgrounds, selection, mark fills, underline and strike strips and composition indication without changing layout. Use `engine_composition` including changes without text revision. Keep selection and marked input distinguishable. Apply positive min_width to visible background geometry only. Isolate gutter fills, bars and marker labels within existing gutter bounds, with separate label storage and limits. These point and gutter treatments extend the plain GPUI path.
4. Intersect every rectangle and sprite with the row band, content or gutter, viewport root and target. Drop empty intersections. Preserve surface → line background → selection → mark backgrounds → text ordering and the current single caret. Project the existing adapter scene separately, run `apply_caret_shape` on its original projected slice before merging style quads, and keep the caret above background fills. Never let a decoration matching caret color and width become the Vim bar. Preserve the expanded content clip and shape-only redraw for --smoke-vim.
5. Gekko `text.Color_Run` carries only from, to and rgba. Keep the base face and record unresolved bold/italic fidelity. True face variants require a styled raster API accepting weight and slant per display interval while preserving the original line's advances and stops. `text.encode_composite` emits quads before sprites. Use available clipped strips behind glyphs and preserve the existing caret path. Exact post-glyph foreground ordering would require a composite entry accepting an additional foreground quad slice after draws. Do not claim these unsupported effects or change dependencies.

### 5. Publication, reuse and retirement are independent

Extend Frame_Stamp and syntax reuse checks with store UID/revision and relevant style inputs. Include composition range and presence in freshness. Retain params, heightmap, scroll, line numbers, font, size, scale, base ink, binding, Vim enablement and cursor shape checks at their appropriate layers. Reuse stored colors only as a complete matching window. Preserve `entry_reusable` revision and source checks. Decoration-only changes and refinement reuse shaped rows. Raster identity compares exact resolved run contents, base, device and scale. Background-only changes keep sprites. Label changes must not invalidate body metrics.

Stage independent runs, overlays, labels, sprites and draw capacity before adapter_commit. Check count conversions, byte products, peak live plus staged usage and limits. Release temporary buffers and trim oversized scratch. On failure abort the scene, discard adapter staging, unwind fresh and restaged owners and restore geometry. Keep old draws, stamps, phase and published rows usable for their original frame. Index caches and lazy palette may warm independently. No allocation after publication. Drop draw borrows before eviction and promote each owner once. Encode uses committed values only. An encode error produces no token and retains damage. Retire every successful token exactly once, including discarded buffers. Respect max_pending and pending destruction rules. Only latest matching damage can become clean. Failure or late completion must never erase newer work.

## Acceptance matrix

| Fixture | Required evidence |
| --- | --- |
| Binding and load | Startup, configured engine, direct language change, same ID, unknown path, Rust → JSON → PlainText, same-byte reload and plain load. At M−2 path load succeeds to M. At M−1 path load fails unchanged and direct bind succeeds. At M both fail. Check transition, Input_Result, invalid UTF-8, path alias and stage discard. |
| Edits and history | Direct, Vim, paste, IME replacement, positive and negative LF deltas, equal text, multiple edits before draw, undo/redo and shorter load. Compare actual store positions and exact tokens to independent sequential results. Check stale offsets and one engine mapping per edit. Replace legacy tests inspecting view lexer internals with public behavior and call counts. |
| Refinement | Prepend /* to 7,000 Rust rows and request row 6500. Observe approximate, pending, done still approximate, then exact comment ink. Count fetch plus catch-up ≤ 1 per pass. Hold each pending phase, change window, edit mid-flight, suspend/resume and retry failures. Exact presentation retries do zero work. |
| Index and precedence | Reverse owner insertion, duplicates, first sparse format, overlapping colors and opacities, transparent reset, store-only clear, EOF points, empty and stale rows, many offscreen owners. Compare visible hits with a test-only linear oracle and unchanged-key index reuse. |
| Mapping and metrics | Tabs, CRLF, lone CR, combining text, emoji, CJK, ligatures, interior marks and malformed tokens. Compare styled and plain display bytes, advances, stops, hit tests, caret and candidate rectangles. Confirm composition movement and clearing without edits repaint. |
| Real Metal | Use the existing offscreen harness, BGRA target, completed command buffer and readback at 1× and 2×. Sample custom and removed token colors, line/mark overlap, selection, composition, gutter, clipped edges, partial scroll and outside clear pixels. Verify all Vim shapes, right-edge expansion and a caret-colored decoration. No GUI launch. Missing device or skipped readback remains unverified. |
| Cache and OOM | Count shapes, uploads and reuse for stationary, scroll, recolor, overlay-only, scale and focus frames. Sweep failing allocators through load, lazy palette, cold/warm fetch, catch-up, index, runs, overlays, labels, raster staging and encode reserve. Compare prior borrows and committed pixels, retry and check leaks. Separate optional cache misses from required allocation failures. |
| Retirement | Encode to pending limit, replace or evict rows before completion, retire out of order, fail and discard buffers, retry present and destroy after drain. Check outstanding count, newer damage and no repeated edit. |

## Proof, model and verification plan

In `proofs/Styles.lean` prove the two-increment bound, monotone boundary projection with collapsed spans removed, preservation of pointwise ink under equal-run merging and the one-call phase bound including hold and done. Assume valid finite inputs, monotone maps and the engine progress contract. Keep allocator, shaping, floating-point blending and GPU claims in native tests. No admits, sorry or new axioms.

In `styles.qnt` define independent `safe` over a small document, two owners, overlapping styles, language, committed window, phase, hold, damage and pending tokens. Record op = "init" and all action inputs in each post-state. Cover bind/load success and overflow, edit, set/clear, prepare, hold, suspend, failure and retirement. Check atomic rejection, precedence, freshness, one-call bound and late completion. Exercise real approximate behavior with a fixed far-row fixture or confine that branch to native tests. Small documents cannot exhaust the engine budget.

In `style_replay/main.odin` use typed Raven callbacks, fresh real engine and production Metal transitions per trace. Drive only decoded inputs through public operations or shared production helpers. Compare init and each post-state from actual revisions, language, rows, colors, scheduling, errors and damage. Never copy expected fields into actual state or implement a second view machine. Copy borrowed inputs before arena expiry, reject unknown operations and detect one corrupted expectation. Retain seed, first difference and failing ITF under .raven and shrink deterministic failures against the runner.

Planned foreground commands from the repository root, **not run in this design-only step**, follow.

```sh
mise exec -- odin test odin/metalview -define:ODIN_TEST_FAIL_ON_BAD_MEMORY=true -vet -out:.raven/metalview-styles-tests
mise exec -- odin build odin/mac -vet -o:speed -out:.raven/emaki-styles-check
mise exec -- .raven/raven lean prove odin/metalview/proofs/Styles.lean
mise exec -- .raven/raven quint check odin/metalview/styles.qnt
mise exec -- odin build odin/metalview/style_replay -vet -vet-packages:main -out:.raven/metalview-style-replay
RAVEN_RUNNER=odin/metalview/style_replay mise exec -- .raven/raven quint test odin/metalview/styles.qnt safe 100 60 12345
```

Keep generated files and complete logs under .raven. Record each command, final terminal exit status and complete log path in later verification evidence. Poll any yielded foreground session through exit. Incomplete logs cannot pass. The coordinator runs `mise run test`.
