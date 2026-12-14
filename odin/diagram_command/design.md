# Headless diagram commands

## Scope and review basis

Design only for `emaki_diagram_command` in `odin/diagram_command`, Odin dev-2026-12 on macOS. A Metal host can call it synchronously. No UI, Metal, transport, file access, new dependencies or sibling changes. The package will provide a typed session, eleven commands, bidirectional request and reducer wire codecs, owned responses and structured errors. The coordinator owns task integration and the full suite.

Reviewed against `.raven/emaki-baseline/crates/emaki-diagram-core/src/command.rs` (dispatch, validation, rebuild and rendering of replies), `reducer.rs` (operation schema and history), `model.rs`, `shape.rs` and `tests/command_api.rs`. The contracts below account for the existing Odin implementations in `../diagram_edit` (edit), `../diagram` (dg), `../diagram_io` (io), `../diagram_catalog` (cat) and `../diagram_svg` (svg). These are source review conclusions and implementation acceptance criteria. Only the Rust reference has been tested here.

## Reviewed invariants

Write the state as (D,U,R,K,C,I,g) for full current revision including projection, undo and redo stacks with top first, catalog, camera, spatial index and edit generation.

| Event | Required postcondition |
| --- | --- |
| Construction | Independent D, empty stacks, supplied K, default C, g = 1. |
| Successful nonempty apply yielding W | D becomes W, U becomes old D followed by old U, R empties. One step even for equal values or an empty ID list. |
| Available undo or redo | Pop the source into D, push old D onto the opposite stack. Keep K and C even if restored attachments are stale. |
| Catalog replacement | Change K, retain D, U, R and C. Return the first stale endpoint warning per affected connector in document order. |
| Each of those three mutations | Rebuild I against the resulting D and K and increment g once. Never wrap g. History restoration never restores an old token. |
| Camera success | Only C can change. Fit reads I. No history entry or redo loss. |
| Queries, zero ops, unavailable history, any failure | Preserve every component, both complete stack orders and all live borrows. Empty apply reports zero touches and creations. Unavailable history reports changed=false. |

**Index coherence.** `dg.scene_build` in hit_test.odin builds its index from all zero-stroke element bounds and every connector routed against all those obstacles, across scenes and including hidden items. This matches Rust rebuild. Use the index of a prepared default scene, independent of its separate visible hit routes. Always derive it from the same revision and catalog as the getters. Use `dg.index_content_bounds` for fit. Stale fallback is success.

**Publication.** A call returns exactly one complete success, command error or native failure. For `execute_json`, producing the final owned bytes is part of the transaction. In particular, failure encoding the last created ID must leave a preexisting redo chain usable. A separate later encode of an already delivered typed result is an independent call.

## Ownership and transaction boundary

* Serialize calls without reentrancy. Keep session and owner addresses stable. `session_init` uses `edit.session_init` to validate and copy a borrowed `edit.Doc`. `from_jsonl` uses `io.parse_doc_jsonl`, preserves its line/field diagnostic separately from command errors, then initializes and destroys the parse result. A parsed document can still fail edit validation, for example duplicate item IDs. Stage the initial scene before exposing the session. Failed construction leaves a destroyable zero.
* Borrow one immutable `cat.Catalog` and its nested storage through successful replacement or destruction. Pass `cat.view` to edit and geometry. The caller retains both catalogs through replacement and retains the old one on failure. Destroy dependent prepared scenes before releasing revisions or ending catalog borrows. The session allocator supports reclamation and outlives all session objects.
* Provide read-only `doc`, `catalog`, `spatial` borrows, a camera value, and `can_undo` / `can_redo` via `edit.history_info`. Expose the full snapshot for geometry consumers without permitting direct mutations. Borrows expire at the next generation change or destruction. Camera-only calls preserve them.
* `execute` borrows a tagged command using `[]edit.Reducer_Op` directly. `execute_json` borrows UTF-8 text. Use separate checked call scratch and result storage. A standalone decoded command owns its input copy and decoded tree. Scratch for immediate dispatch can borrow request bytes, even from the prior snapshot. Never retain scratch, replay rows or caller buffers.
* Use move-only result owners with explicit allocator and zero-safe destroy for typed responses, decoded commands, wire bytes, warnings and errors. Keep variant-specific typed scalars and arrays, `edit.Created` pairs, shape definitions projected to summary fields, and an `io.Value` object for detail. Deep-copy all reachable data, including map keys, handles, candidate IDs, diagnostic text and strings borrowed by JSON values. Final wire bytes alone suffice for JSON success. Results survive edits, reload, destruction and input reuse while their allocator lives. Defer cleanup of every intermediate sibling result on all exits.

### Preparing a mutation

`edit.apply_batch` in session.odin frees redo on success. Calling it on the live session before building the scene and reply would lose redo on late failure. Undo also advances generation. Use the following narrow integration with the exposed revision nodes.

1. Validate and decode the entire request. For nonempty apply, initialize a private stable edit session from the current full doc and catalog using the same backing allocator. Carry over g and chunk configuration. Run `edit.apply_batch` once there. It owns ref lookup, defaults, geometry validation, prefix handling, style cycles, count semantics and revision construction. The extra current-document copy isolates the commit without cloning either history chain. For empty apply use the live no-op path and actual flags.
2. On staged success prepare a fresh scene from the candidate revision and finish the response with the post-apply flags (true, false). Check depth arithmetic before linking. At commit detach only the candidate current node from the private session, push the live current onto live undo, install the candidate and its checked generation, detach live redo and swap scenes. Destroy the old scene, free discarded redo with `edit.free_chain` and destroy the private session including its redundant undo copy. Keep this ownership transfer in one helper tested against edit's actual node layout. Never shallow-copy an owning session or share mutable links.
3. For history, inspect the target top without unlinking. Prepare its scene with current K and compute changed and post-depth flags. Finish the result before calling `edit.undo` or `edit.redo`, which only transfer existing nodes after checking generation. On success install the prepared scene. No target needs no rebuild. For reload prepare the new scene first, then use `edit.replace_catalog` directly with the final owned `edit.Catalog_Result` for warnings. Only infallible catalog and scene swaps and cleanup remain after it succeeds.
4. Compute camera changes in a local value and publish after output succeeds. For every path, discard candidate scene before candidate revision on failure. Check each allocation, resize, conversion, count, scratch capacity, geometry status, sticky buffer failure and final copy. No fallible work or callbacks in publication. Reject exhausted increments even if a temporary session starts at one.

## Wire contract

Use `io.first_invalid_utf8`, `parser_make` in ordinary serde mode, `parse_document`, sorted `Value` members and `find_member` for a single command, including multiline input. Reject trailing tokens and the 128th open container. Duplicate keys take the last value after syntax checking. Use `io.Dec`, scalar and collection decoders, `dec_adj`, `dec_labels`, `dec_style`, `dec_endpoint`, `dec_heads`, `dec_scene_routing`, enum and tuple helpers. Preserve nested flattening, untagged endpoint precedence, extras and opaque values. Build with `io.Writer`, member helpers, `enc_style`, `enc_endpoint`, `enc_adj`, `enc_labels`, existing enum tables and checked `Buf` / `print_value`. Only assemble command-specific fields and missing nested wrappers locally. Validate typed union tags and enum ranges before indexing. Never concatenate raw JSON fragments.

Use exact snake_case tags, camelCase command fields, and untagged success objects. Below, ? indicates optional. Absent or null Option inputs mean none. Keep present false, zero and empty values. Emit absent command and op Options as null as in Rust, respecting nested model skip rules. Compare JSON structurally and embedded text bytewise.

| cmd | Inputs besides cmd | Success keys |
| --- | --- | --- |
| apply_ops | ops | created (ordered [ref or null, full ID] pairs), touched, canUndo, canRedo |
| undo, redo | none | changed, canUndo, canRedo |
| set_camera | panX, panY, zoom | panX, panY, zoom |
| zoom_at | screenX, screenY, zoom | panX, panY, zoom |
| fit_to_content | viewportW, viewportH, margin? | panX, panY, zoom |
| list_shapes | namespace?, category? | shapes |
| scene_outline | scene?, ids? (short by default or full) | text, elementCount, connectorCount |
| get_element | id | enriched item object directly |
| export_svg | scene?, padding?, background? | svg |
| export_jsonl | none | jsonl |

Use `edit.known_op_fields` as the sole op key allowlist. Encode and decode every field of the corresponding union variant in ops.odin. The table groups shared fields for review.

| op | Required | Other fields |
| --- | --- | --- |
| add_element | shape, x, y | id, ref, scene, w, h, rot, flipX, flipY, adj, class, style, labels, z |
| update_element | id | shape, x, y, w, h, rot, flipX, flipY, adj, class, style, labels, z, hidden, locked, name |
| move_elements | ids, dx, dy | none |
| delete_elements | ids | mode defaults to cascade only when omitted, also accepts detach |
| add_connector | from, to | id, ref, scene and connector options below |
| update_connector | id | from, to and connector options below |
| delete_connectors | ids | none |
| upsert_style | id, style | extends |
| delete_style | id | none |
| set_scene_meta | none | scene, name, routing |

Connector options are routing, axis, bend, lane, avoid, waypoints, heads, label, labelPos, labelOffset, class, style and z. Operation scene differs from persisted item key `s`. Preserve signed i64 adjustments, f64 numbers, two-coordinate arrays, explicitly empty heads and explicit arrowhead none. Reject null mode, malformed required values and out-of-range integers. No extra scene or port checks in the adapter.

### Error precedence

1. Syntax, invalid UTF-8 or non-object gives `invalid_json`. Missing or non-string cmd gives `missing_field` on cmd. Resolve `unknown_command` on cmd before `unknown_field` on the first unexpected command key in byte order.
2. For an ops array visit in order. Require an object (`invalid_value`, no field), string op (`missing_field` on op), known tag (`unknown_op` on op), then allowed keys (`unknown_field`), then decode that op fully before the next one. Attach its zero-based index. A later schema error wins over an earlier semantic reducer failure. Missing or non-array ops is a command-level decoding error.
3. Decode present values in sorted key order, then required omissions in declaration order. Only a missing-field diagnostic supplies a field for schema decoding. Other type, tuple and enum errors give `invalid_value` with null field. Match command.rs messages and io diagnostics, deriving multiline syntax locations from the original input. Preserve edit's code via `error_code_name`, index, field, message and ordered candidates unchanged.
4. Serialize errors separately as `{code, op_index, field, message, candidates}` with snake_case codes, explicit nulls and empty arrays. Preserve empty field names. No success envelope. Keep allocation, capacity, generation exhaustion and internal geometry failures distinct as inline native statuses outside the 13 wire codes. If copying diagnostics fails, return allocation failure without partial output. Report malformed typed input or invalid export data such as XML-forbidden characters as invalid_value. Validate UTF-8 before returning text. Never emit unquoted nonfinite numbers.

## Observable behavior

* Require finite camera arguments and SVG padding. Zoom must be positive (field zoom), viewport dimensions positive and margin nonnegative (no field). Default margin and padding to 16. Pass finite negative padding through. Use `dg.camera_from_f64`, `camera_zoom_at`, `camera_fit_to_bounds` and `camera_default` for empty fit. Round scaled screen, bounds, viewport and margin to i64 hundredths and zoom to u32 ten-thousandths with ties away from zero and saturating conversion. Return actual pan divided by 100 and `camera_zoom_f64` after clamping.
* Use `cat.list` / `list_next` in catalog order with both exact filters. Pair definition and metadata for id, name, nullable category, defaultSize, avLst (name, val), ahLst (xy or polar kind, camelCase refs, coordinates and nullable limits), ports (only id and hasSpan), labelSlots (id and rect with l,t,r,b). Preserve literal versus named coordinates and declaration order.
* Resolve detail through `edit.resolve_id` across both kinds without refs. Map miss and ambiguity to not_found and ambiguous_id with field id, no index, message `could not resolve ID: {query}` and complete sorted candidates. Start from `io.enc_element` or `enc_connector` before JSONL normalization. Overwrite colliding extras with computed members. Use `edit.doc_resolve_style` and `io.enc_style` for effectiveStyle, with full metadata defaults for elements only, then classes and inline. Use the aligned projection and `dg.evaluate_shape` for ports (id, world x/y as x/y, dir in degrees, hasSpan), empty for missing definitions. Connectors get resolvedFrom and resolvedTo pairs via `dg.resolve_endpoint`, including stale fallback.
* Outline uses `edit.doc_default_scene_id` for omitted request and item scenes. Use `edit.short_ids` globally before filtering, full for unknown targets or full mode. Include hidden items. Sort elements by Rust total order y, x (including signed zero), then bytewise full ID. Keep connector order. Use first label by key or empty, `io.debug_str` for quoted labels and `io.buf_f64_display` for numbers. Keep raw title, exact indentation, newline after every row and counts of filtered rows. Append rot only when nonzero and flip only for enabled axes in xy order. Attached ends use displayed ID.port, free ends x,y.

```text
document {id} "{title}"
  scene {scene}
    {shape} {id} {quotedLabel} @{x},{y} {w}x{h} rot={rot} flip={axes}
    conn {id} {from} -> {to} {quotedLabel}
```

* Export from the current snapshot. Supply `svg.export_svg` with `Options.shape_styles` from full metadata and the requested scene, padding and background. Use `io.serialize_doc_jsonl` on the full document. Escape each entire result as one JSON string and release the sibling owner. Preserve JSONL normalization only on this export path.

## Acceptance matrix

| Test or risk | Evidence required from implementation |
| --- | --- |
| wire_ops_round_trip_and_execute | Reproduce the Rust eleven-op array through typed decode, encode, decode and execute. Three ordered creations, eleven touches, one remaining element, Changed scene and one undo. Round-trip every optional field of all ten tags plus each command. |
| batch_ref_history_and_atomic_error | Two elements and attached connector via refs, undo to empty, redo, move then invalid_port at 1 on to.port. Compare full doc, history, generation, spatial and next undo. Repeat with redo populated. |
| structured_errors_prefixes_and_queries | Both unknown-field levels, unknown op, missing dy at 1, ordered abcdef-one/two ambiguity, abcdef-o detail/update/delete. Assert complete summaries, outline, SVG and JSONL payloads. |
| catalog_reload_keeps_history_and_reports_stale_port | Remove p, check ordered warning, center fallback and index change, move, undo and redo. Check metadata changes in summaries, detail and SVG. Reload with redo pending. |
| empty_fit_resets_camera_without_history | Set (20,30,2), fit empty 800×600 to (0,0,1). Also test anchor preservation, clamping, half units, extreme casts, nonfinite typed inputs, invalid zoom/viewport/margin and fit over multiple scenes, hidden items and connector extents. |
| Malformed wire | Invalid bytes, escapes, depth, trailing values, duplicate tags, missing/wrong tags, nulls, key order, competing errors, endpoint mixtures, wrong tuples, overflow, bad styles and enums. Assert every error key and all 13 codes, including duplicate_id, invalid_shape, invalid_geometry and cycle_detected. |
| Query fidelity | Compare full unrounded detail with extras, inherited styles and transformed span ports. Exercise both handle kinds, filters, empty collections, multilingual prefixes across scenes, signed-zero ties, escaped labels, full and short modes, absent scenes, stale ends, negative padding, XML rejection and JSONL reload. |
| Transaction and lifetime | Compare with direct edit sessions over branching histories, zero ops versus empty ids, unavailable steps and maximum generation. Poison request and import storage, retain all success/error variants through reload and destroy, free old catalogs as soon as allowed, verify unchanged prior bytes and zero leaks. |
| Fault injection | Count allocations and resizes per path then fail each in fresh runs, including separate session, scratch and result allocators. Cover init/import, nested decode/encode, diagnostics and candidates, apply with redo, scene build, history, camera, reload warnings, every query/export and final byte copy. Check inline status, empty partial results, unchanged borrowed addresses and contents, whole stacks, g, K, C, I, successful retry and balanced destruction. |

## Proof, model and replay plan

In `Command.lean` parameterize over documents, catalogs, cameras and a pure index function. Prove failed preparation is identity, successful publication preserves I = index(D,K), history flags reflect resulting stack nonemptiness, camera actions preserve document/history, reload preserves history and undo followed by redo restores the document and stacks modulo generation. Prove indexed preflight returns the least invalid position or all rows pass. No admits, placeholders or added axioms. These claims assume correct reducer and geometry results. Native tests must establish codec, arithmetic, memory and implementation correspondence.

In `command.qnt` model a bounded document with a movable rectangle and optional attached connector, two catalogs, fixed camera choices, both stacks, generation, spatial bounds and last result including warnings/errors. Include empty fit, anchored zoom, valid and invalid batches, malformed input, branch, undo/redo, reads and replacement. Record op and all inputs in each post-state with op = "init" initially. Check coherence and failure preservation independently. Add deterministic witnesses for rollback with redo, reload then undo, and camera changes across history.

Build a native ITF driver following diagram_edit/replay. Decode inputs separately from expectations. Construct real catalogs and dispatch actual commands through execute_json and replacement through the session API. Compare initialization and each step using returned bytes/errors, snapshots, actual stacks, flags, camera, catalog and index. Copy retained trace data. Require nonzero traces and compared steps, report counts, seed and first divergence. Shrink reproducible failures with the actual runner and replay before and after repair. Keep generated artifacts under .raven and retain minimized regressions in native tests.

## Verification evidence

Foreground reference check completed with exit 0, five passed and zero failed. Both source-tree and command_api fixture diffs exited 0. Complete combined log including terminal status is `.raven/diagram-command-session-31-design.log`.

```sh
diff -qr .raven/emaki-baseline/crates/emaki-diagram-core/src .raven/diagram-rust/crates/emaki-diagram-core/src
diff -q .raven/emaki-baseline/crates/emaki-diagram-core/tests/command_api.rs .raven/diagram-rust/crates/emaki-diagram-core/tests/command_api.rs
MISE_OFFLINE=1 mise x rust@1.100.1 -- cargo --config "build.build-dir='$PWD/.raven/diagram-rust/target'" test --offline --locked --manifest-path .raven/diagram-rust/Cargo.toml --target-dir .raven/diagram-rust/target -p emaki-diagram-core --test command_api
```

Pending implementation, the following checks have no exit status or log yet. Run from repository root in the foreground, recording each final status and complete combined log under .raven. Use a fresh trace directory. Incomplete logs cannot pass.

```sh
mise exec -- odin test odin/diagram_command -vet -out:.raven/diagram-command-tests
.raven/raven lean prove odin/diagram_command/Command.lean
.raven/raven quint check odin/diagram_command/command.qnt
mise exec -- quint test odin/diagram_command/command.qnt --main command --match '_run$'
mkdir .raven/diagram-command-traces-31
mise exec -- quint run odin/diagram_command/command.qnt --main command --invariant safe --backend typescript --max-samples 200 --n-traces 50 --max-steps 12 --seed 0x0123456789abcdef --out-itf '.raven/diagram-command-traces-31/{seq}.itf.json'
mise exec -- odin build odin/diagram_command/replay -vet -vet-packages:main,emaki_diagram_command -out:.raven/diagram-command-replay
.raven/diagram-command-replay .raven/diagram-command-traces-31/*.itf.json
```

The coordinator runs `mise run test` after integration.
