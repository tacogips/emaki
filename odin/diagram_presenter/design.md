# Diagram presenter

Design for `emaki_diagram_presenter` on macOS Metal, Odin dev-2026-12. This review covers the host boundary and cache. The implementation, proofs, model and tests below are planned work.

## Host contract

One serialized presenter serves one live view across document switches. The host supplies a live `^edit.Session`, its matching `^catalog.Catalog`, source identities, scene selector, UI font family and frame inputs. A synchronous assembly call returns a status and, on success, a borrowed bundle containing one `edit.Snapshot`, a `view.Prepare_Input` and `svg.Options`. It needs no device or encoder. The host can call either or both consumers immediately.

1. Check session and current revision before calling `edit.snapshot` once. Require a non-nil catalog, `snap.catalog == catalog.view(c)` and equal shape and metadata lengths, even on hits. An empty loaded catalog is valid. A nil geometry catalog cannot satisfy the view. Accept only immutable loader results and live session revisions.
2. Set `doc = snap.geo`, `catalog = snap.catalog` and `sidecar` to a stable presenter-owned descriptor. Supply the selected scene and presenter revision. Forward camera, origin, size, clip, target, overlay and overlay revision freshly on every call. The host advances the overlay revision whenever its contents change.
3. Set `shape_styles` from the same metadata and pass through SVG padding and background. Use one scene selector for both consumers. Empty selects the document default, represented by absent SVG scene. The view cannot explicitly select a nondefault empty ID. Pass the exact returned snapshot to `svg.export_svg`.
4. On assembly failure return no usable bundle. Surface view and SVG failures separately. A successful assembly guarantees coherent inputs, not successful rendering. A rejected view candidate leaves its old frame published. Retry preparation before encoding the requested scene.

No command decoding, event loop, GPU submission, geometry projection, shape evaluation, routing, paint ordering, text shaping, XML generation or style resolution belongs here. No changes to sibling packages or task configuration.

## Reviewed invariants

### Projection preserves presence and identity

Reviewed against `../diagram_edit/{model,project,session}.odin`, `../diagram_catalog/{types,catalog}.odin`, `../diagram_view/{types,style,view}.odin` and `../diagram_svg/svg.odin`. The reference under `.raven/emaki-baseline/crates/emaki-diagram-core/src` supplies optional fields and first-match class lookup in `model.rs`, shape defaults and slots in `shape.rs`, and element versus connector defaults and label consumption in `svg.rs`.

Emit these rows in source order across all scenes, including hidden items and unused shapes. Keep each namespace separate. No filtering by visibility, known slots, referenced classes or shape existence.

| Source | View destination | Cardinality and key |
| --- | --- | --- |
| `c.meta[i].style_defaults` | `shapes` | One per present default, keyed by `c.dg_catalog.shapes[i].id` |
| `snap.doc.styles` | `classes` | One per distinct ID, first occurrence wins as in geometry and view lookup. Duplicate class IDs can pass `doc_validate`, while the sidecar rejects duplicates |
| Element and connector `style` | `elements`, `connectors` | One per present inline style under the item ID, including empty styles |
| Element `labels` | `element_labels` | One per entry with separate item ID, slot key and value |
| Connector `label` | `connector_labels` | One per present label, including empty text, with item ID and empty slot |
| Host font | `font_family` | Empty selects the system UI font |

Use length-aware string equality throughout. Preserve empty strings, Unicode and embedded NUL. The pairs `("a", "b\0c")` and `("a\0b", "c")` must remain distinguishable. Never join fields with a delimiter, convert IDs to C strings or rely on hash equality alone. The view already indexes element labels by ID then slot. XML restrictions apply only at export to emitted strings.

Use one field converter for all four style tables. Copy fill, stroke, opacity and font size. Map stroke miter limit, dash array and dash offset to miter limit, dash array and dash phase. Keep units, signed offsets, explicit zero, empty paint strings and present empty arrays. Leave absent fields absent. For present values follow the canvas reference in `emaki-gpui/src/kit/diagram_canvas/render.rs` and the view enums.

- Cap maps round and square by name, otherwise Butt. Join maps round and bevel by name, otherwise Miter.
- Interpret opaque dash as a JSON value. Recognize the exact decoded strings `dashed` and `dotted`, including escaped spellings. Other present values map to Solid so they override inherited presets. Never match substrings in objects. Keep preset and explicit array independently. Leave precedence and missing-shape fallback to `view.resolve_dash`.
- Stroke width, class references and ancestry already travel in geometry. Per-style font family, text color, opaque extras and other unsupported fields have no view slot. Never promote an item's font to the global family.

For each present shape default also emit one `svg.Shape_Style` with the same ID and complete original `edit.Visual_Style`, including width, font fields, opaque values and extras. Check default presence and optional width against the aligned geometry definition on rebuild. A mismatch fails assembly. SVG reads classes, inline styles and labels from the snapshot. Let each consumer apply its own inheritance, validation and fallback rules.

### Cache hits imply the same source

`session_init` starts at generation 1. Undo and redo can revisit an old revision at a fresh generation. A successful `replace_catalog` increments generation even when the document stays put. Document ID, counts, addresses and generation alone cannot distinguish a destroyed and reinitialized session.

Use the exact tuple `K = (session_epoch, snap.generation, catalog_epoch)`. The host assigns fresh nonzero u64 epochs on session creation or replacement and catalog publication, including reuse of storage. Keep epochs stable while the owners are unchanged. Install a new catalog through `edit.replace_catalog` before presenting it. Failed replacement keeps the old binding. Epochs must never wrap or be recycled for different owners. This explicit host obligation covers address reuse that pointer comparisons cannot detect.

Keep one metadata entry and one presentation descriptor. Compare the requested scene and family by bytes against owned copies. The scene revision identifies `(K, scene, family)` because the view can reuse a frame without inspecting sidecar contents. Start with no entry and revision zero.

| Transition | Metadata | Scene revision |
| --- | --- | --- |
| First success or changed K | Build both projections together | Advance once |
| Same K, different scene or family | Reuse row storage, replace descriptor | Advance once |
| Same K, scene and family | Reuse with no presenter allocation or source traversal | Unchanged |
| Camera, target, clip, overlay or SVG options alone change | Refresh call inputs only | Unchanged |
| Validation, capacity, exhaustion or allocation failure | Preserve published state, expose no result | Unchanged |

Use checked u64 successor. At maximum permit exact hits and reject required advances. Keep this revision namespace alive for the view's lifetime. Recreating the presenter requires a fresh view or continuation above every previously issued revision. Never reset the counter on document replacement. Presenter publication is independent of view publication, so a failed view preparation can retry the same assembled revision.

### Ownership and failure atomicity

- The host keeps session and catalog owners at stable addresses. The session borrows its catalog through successful replacement or session destruction. Keep old catalog storage alive through all outstanding uses. Destroy parse results after `session_init` has copied the document. Serialize mutation, assembly, consumption and teardown.
- The presenter owns all retained metadata. Use a stable candidate owner with a region backed by the supplied persistent allocator. Deep-copy IDs, slots, label text, paint strings, dash slices and full SVG styles including nested opaque bytes and extras. Reuse `edit.cl_style` for full copies. View fields may share these owned copies. Keep descriptor strings independently replaceable. Never retain a snapshot, source pointer, overlay or frame input in the cache. Never point into a returned temporary or move a region while its allocator references it.
- Check count sums, byte products and alignment before allocation or narrowing to int. Check every allocation including scratch and class deduplication. Build privately, release partial storage on any error and distinguish invalid binding, capacity, exhaustion and allocation failures. Commit by infallible owner swaps only after all work succeeds. Free displaced owners once. An old cache surviving failure is safe to destroy even after the source has died. It cannot authorize use of expired geometry.
- The bundle expires at the earliest of the next presenter call, presenter destruction, successful session mutation, source destruction or expiration of host borrows. Consume it synchronously. The view copies retained sidecar data during `view_prepare`. The host owns successful SVG bytes until `svg_destroy`. GPU completion and view retirement stay with the view and host. Presenter destruction releases its own storage only, zeroes state and tolerates repetition.

## Acceptance matrix

| Case | Required evidence |
| --- | --- |
| Native end to end | `catalog.load_builtin` with `flowchart/rect`, `diagram_io.parse_doc_jsonl` with styled elements and a labeled connector, real session init, release parse result, assemble, call offscreen Metal `view_prepare` and `svg.export_svg`. Check view item count, sidecar lookups, inherited paint, escaped text and deterministic SVG bytes. No window. Missing Metal is an unverified integration case |
| Fidelity | Load additional JSONL defaults with width, font and extras. Check absent versus empty styles, every field and enum, escaped and non-string dash, explicit empty array, zero opacity, negative phase, duplicate classes, cycles, unknown shapes, hidden and off-scene rows. Compare direct consumer results to independent expected values |
| Arbitrary keys | Exercise both NUL pairs above through actual sidecar build and lookup, empty slot and text, Unicode and shared IDs across style namespaces. Check XML-invalid emitted text yields `Invalid_XML` without damaging the cache |
| Reuse | Repeat with allocation disabled. Check stable row pointers, revision and view reuse statistics. Change camera and overlay independently, then scene and family. Check fresh frame arguments, scene rebuilds and unchanged metadata storage |
| Edit history | Apply real label, style and geometry edits. Compare sidecar and SVG before, after, undo and redo. Restored content has a newer revision. Failed edits and unchanged generation retain reuse |
| Replacement | Reinitialize at the same address with identical document ID, generation and counts but different text. Replace catalog with same shape IDs and widths but changed paint. Check both outputs change. Reject stale catalog pairing even on a hit. Check failed replacement and retry |
| Faults and lifetime | Sweep one-shot failures through cold build, replacement and descriptor change with a tracking allocator. Verify zero output, unchanged key, revision and owned bytes, successful retry, no leaks or invalid frees. Release old sources before retry. Cover empty input, synthetic count overflow, max revision, downstream rejection and double destruction |
| Lean | In `Presenter.lean` prove structural key and label-pair equality imply component equality, exact reuse preserves revision, successful changed publication strictly advances without wrap, and failed publication preserves the old state. Use bounded u64 arithmetic and explicit epoch freshness assumptions. No admits or new axioms. Native allocation and host lifetime remain test obligations |
| Quint and actual replay | In `presenter.qnt` model empty, hit, edit, undo, redo, replacement, catalog swap, selector change, failure and retry. Record op and inputs in each post-state including init. Check coherent keys, freshness and rollback with `safe`. Replay ITF against a fresh real session, catalog and presenter per trace. Drive only decoded inputs, inject real allocation failures, compare status, source generation, cached identities, revision, reuse and selected label and default paint after init and every step. Never copy expected state into actual outputs |

## Planned verification

Run from the repository root in the foreground after implementation. Use the existing toolchain and the editor replay convention. Keep binaries, traces and complete logs under `.raven`. Record exit status and log path per command, plus replay seed and failing trace when applicable. An incomplete log cannot establish a pass.

```sh
mise exec -- odin test odin/diagram_presenter -vet -out:.raven/diagram-presenter-tests
.raven/raven lean prove odin/diagram_presenter/Presenter.lean
.raven/raven quint check odin/diagram_presenter/presenter.qnt
RAVEN_RUNNER=odin/diagram_presenter/replay .raven/raven quint test odin/diagram_presenter/presenter.qnt safe 100 60 12345
```

The coordinator integrates tasks and runs `mise run test`. This design step provides no native, proof or replay result.
