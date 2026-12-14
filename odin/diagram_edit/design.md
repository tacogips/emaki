# Typed diagram editing

## Scope and sources

Design for `emaki_diagram_edit` on Odin dev-2026-12, macOS. The package owns edits and history. It imports `../diagram` as `dg` for borrowed geometry, with no dependency on Metal, a window or a transport. A host can feed the same revision to the Metal painter and gesture code.

The review below uses `.raven/emaki-baseline/crates/emaki-diagram-core/` as the Rust root. Authority for field presence, defaults and overlay is `src/model.rs`. Operation order, lookup, validation, errors and counts follow `src/reducer.rs`. Session responses, catalog replacement, queries and adapter boundaries follow `src/command.rs`. Regression sources are the inline Rust tests, `tests/command_api.rs` and `tests/lean_oracle.rs`. The integration contract comes from `../diagram/{model,shape,routing,hit_test,spatial}.odin` and `../diagram_view/design.md`.

Deliver the ten typed edits, document and history operations, typed lookup and geometry handoff. Camera, shape listing, outline formatting, command dispatch, JSON/JSONL decoding and encoding, SVG, file I/O, gestures, painting and GUI remain client work. No new dependencies or changes to sibling packages or task definitions. This document specifies future implementation and checks.

## Reviewed invariants

| Invariant | Source check and consequence |
| --- | --- |
| Identity | Rust resolves against the current working elements **and** connectors across all scenes. A kind check follows resolution. Filtering by kind first would hide ambiguity. Persistent identity is the full UTF-8 ID. |
| Atomicity | After processing a prefix of a batch, only private work reflects that prefix. On any failure the published document, both complete history stacks, generation, catalog and outstanding valid borrows are unchanged. No partial successes escape. |
| History | Each successful nonempty batch creates exactly one undo entry, including equal-value edits and empty ID lists. The empty batch preserves redo. Undo and redo restore whole documents without consulting the current catalog. |
| Validation locality | Newly supplied attachments and actual shape changes require checks. The Rust stale-port tests permit unrelated edits and resubmission of the same shape even after catalog removal. Global revalidation on publication would break this contract. |
| Projection | For every revision, each geometry record corresponds by index and ID to the full record of the same kind. All shared fields, presence bits and collection order agree. A projection plus its full view retains every field. Geometry alone cannot reconstruct a document. |
| Ownership | Each committed document has one owner among current, undo and redo. Scratch, input, results and other revisions own no storage needed by it. A failed operation cannot mutate or free any published bytes. |
| Order | Append on creation, replace in place, preserve survivor order. Store z as supplied. The spatial index orders by ascending bytewise (z, id) across kinds, and hit testing walks backward. Outline order in command.rs is a separate query. |

## Proposed API and lifetime decisions

The following choices specify Odin behavior where Rust ownership or the host interface leaves it implicit. Calls on a session are serialized. Treat owning handles as move-only and borrowed views as read-only, including slices reached through them.

| Entry point | Contract |
| --- | --- |
| `doc_new(id, title, allocator)`, `doc_clone(full, allocator)`, `doc_destroy` | Return an independent owned document or failure. New documents have v=1, one main/Main scene and otherwise empty collections. Cloning imported documents preserves even an empty scene list. |
| `session_init(full, catalog, allocator)`, `session_destroy` | Deep-copy the supplied typed view. Start with empty history and generation 1. Keep a stable session address. On failed construction release partial ownership and leave a destroyable zero value. |
| `snapshot(session)`, `generation(session)` | Return a nonallocating borrow of full document, `^dg.Diagram_Doc`, catalog and generation. Compare the token within the same live session before using cached work. Destruction ends all borrows. |
| `apply_batch(session, ops, result_allocator)` | Return ordered created pairs of optional ref and full ID, touched count, post-state can_undo/can_redo and generation, or one error. Copy even IDs created then deleted. |
| `undo`, `redo`, `clear_history`, `history_info` | Expose changed, both depths, both availability flags and generation. Clear disposes both stacks, retaining the current document. Its changed flag reflects whether either stack was populated. |
| `resolve_id`, `short_ids`, `known_op_fields` | Queries use the same resolver without batch refs. Return owned lookup results and sorted ID-to-prefix pairs with a result allocator. Field tables are static. A detail client can look up either kind, evaluate ports, resolve endpoints and overlay style from the snapshot. |
| `replace_catalog(session, catalog, result_allocator)` | Stage routing against the replacement and return owned stale warnings in connector order. Publish only on success. Keep both stacks and the current full document. |

The session allocator must support checked allocation and reclamation and remain alive through destruction. Each document uses its own reclaimable region backed by that allocator. Keep headers at stable addresses. Deep-copy every reachable string, array, map entry, optional payload, endpoint and opaque byte slice. Use separate, short-lived staging storage for refs, scratch and temporary replacements. Freeze final live values into the new revision so overwritten data does not accumulate. Free regions on rollback, branch disposal, clear and destroy. Inputs may borrow the old snapshot through the call. Never retain op or replay buffers.

The host lends an immutable `dg.Shape_Catalog` including all nested storage until successful replacement or session destruction. On replacement keep the old catalog alive through cleanup of old consumers. Failed replacement retains the original borrow. Result owners remember their allocator and have one destroy procedure valid for success, error and empty results. They survive subsequent edits and session destruction while that allocator lives. A resource failure can always be reported inline without allocating a diagnostic.

### Persistence and rendering

Define a complete typed full view matching the Rust record graph. Keep v as u32, adjustments as i64, geometry as f64, strings as UTF-8 bytes and optionals as `Maybe(T)`. Preserve absent versus present false, zero, empty string, empty array and explicit None arrowhead. Require valid typed inputs with unique map keys, canonical byte-sorted map entries and unique item IDs across kinds for rendering. Check import structure before publication. Avoid silently normalizing duplicate records. Missing shapes, ports, classes and cyclic imported styles can still be represented. An endpoint is exactly one of attached or free. Reject a nil tag at the typed boundary.

* Keep document ID, title, libraries, styles, scenes, elements, connectors, ordered unknown records (kind and data) and document extras. Preserve scene name, kind, order and optional routing with optional avoid. Keep class extras separately from visual style extras.
* Preserve all element fields including labels, name, label bounds, text resize and padding, and connector label text. Carry extras on each element, connector, visual style and both endpoint variants. Represent unknown values and arbitrary dash and font-weight values by length-delimited opaque owned bytes supplied by persistence. Preserve bytes including nested payloads without interpreting them.
* Mirror all visual options including fill, stroke, width, cap, join, miter limit, dash array/offset and dash, radius, opacity, color, font size/family/weight/style, line height, letter spacing, alignment, decoration and vertical alignment. For effective style, start from supplied shape defaults, walk classes until missing or repeated, overlay ancestors through child then inline, replacing present properties and merging extras by key. Use document-sized traversal, independent of the geometry helper's 256-class limit. The host supplies richer shape defaults separately where available.
* Build projection arrays before publication. Copy scene IDs, class IDs and parents, optional stroke widths and **every** field of dg.Element and dg.Connector, including sorted adjustments, raw span position, heads, waypoints, label placement and z. Borrow immutable backing bytes from the full revision. Pair by index for label and paint metadata. Keep full class relationships even where the geometry resolver truncates long chains. Save or clone from the full view only. Unchanged extras survive all history transitions. Replacing a whole nested value takes its new extras. Detach creates a fresh free endpoint with empty extras as in Rust.

A loader constructs a typed view and can release its buffers after initialization. A deferred save takes an owned clone before mutation. A gesture captures generation and copied full IDs, keeps previews external and submits one batch at release after checking generation in the serialized session. Discard stale gestures. End dependent scene and route borrows before invalidation, or prepare from an independent clone and separately retained catalog. A client builds `dg.scene_build` for its scene on demand, owns scratch and calls `dg.scene_destroy`. Rebuild on generation change. This replaces the eager command spatial cache while keeping history restoration independent of geometry failures. Catalog replacement uses the command rebuild rules for warnings, routing against all zero-stroke element bounds and taking the first endpoint warning per connector. A stale warning is a successful fallback.

### Publication and invalidation

Write state as (D,U,R,g), stacks with top first. Use revision nodes with a link reserved for stack membership. No allocation is needed to transfer a node.

| Event | Next state |
| --- | --- |
| Nonempty success producing W | (W, D :: U, [], g+1) |
| Undo with U = P :: rest | (P, rest, D :: R, g+1) |
| Redo with R = N :: rest | (N, D :: U, rest, g+1) |
| Clear history | (D, [], [], g) |
| Successful catalog replacement | (D, U, R, g+1) with new catalog |
| Failure, empty batch, unavailable undo or redo | Original state |

Generation is a session-local u64 document/catalog revision. Clear changes history availability only. Undo never restores an old token. Reject a required increment at maximum before publication. Check size arithmetic, counts, ID search and integer conversions before overflow. Distinguish allocation, capacity/exhaustion and geometry execution failures from reducer errors.

1. Return immediately for zero ops. Otherwise clone into isolated work, start fresh refs and outcome, and process in input order. At index i, all lookups see exactly the successful prefix. Stop at the first error.
2. Build any required detach projection from current work. Check every allocation, append, copy, formatting step and geometry status. Stage the final revision node, projection and independent response before touching history. Copy error details before discarding work. If that copy fails return inline allocation failure.
3. Commit with infallible pointer transfers and the checked generation update. Dispose detached redo nodes only after success. On every earlier exit destroy staging only. Undo and redo transfer existing projected revisions. No catalog checks, callbacks or fallible rebuilds occur in the commit.

## Typed behavior

`Reducer_Op` is a tagged union. Expose the exact `known_op_fields` lists in reducer.rs including `op`, snake_case tags and spellings `ref`, `flipX`, `flipY`, `labelPos`, `labelOffset`. Unknown tags have no table. Future command preflight owns unknown command/op, invalid JSON, unknown and missing fields and type errors. Preserve the distinction between operation scene and the document item's wire key `s`. A present update replaces the entire supplied field, including maps, heads and styles. Absent fields leave prior values intact except where specified below.

### IDs and diagnostics

1. Exact batch ref wins, even over a literal ID. Successful adds bind after creation, later bindings overwrite and deletion leaves refs in place. Resolve the binding directly, then require the requested kind to exist. Never retry as a prefix after a wrong-kind or stale binding.
2. Otherwise prefer exact ID at any length. Only at six or more **bytes** collect prefix matches over both kinds, sorted and deduplicated by bytes. Zero gives NotFound, one resolves, more give AmbiguousId with the complete candidate list. Then enforce kind. For display choose the first UTF-8 character boundary at or beyond six bytes with no distinct ID sharing the prefix, falling back to the full ID. Include end of string. Use all scenes even for a filtered outline.
3. Requested IDs must be unused across both kinds. When omitted, scan positive u64 values from one for the first free `diagram-{n:08}` using at least eight decimal digits. Reuse gaps, including within a batch. Style and scene IDs use exact separate namespaces.

Carry code, optional zero-based op_index, optional field, Rust message and owned candidates through the command boundary. Standalone queries have no index. Preserve UnknownField, MissingField, InvalidValue, NotFound, AmbiguousId, DuplicateId, InvalidShape, InvalidPort, InvalidGeometry and CycleDetected. Use `id` for singular edits, `ids` for lists and `from.el`, `to.port` etc. for attachments. Resolver failures say `could not resolve ID: {query}`. Wrong-kind errors say `element not found` or `connector not found` with empty candidates. Match other messages to reducer.rs failure sites. Never return partial candidates.

### Operation review

| Variant | Ordered behavior |
| --- | --- |
| AddElement | Require shape, x, y. Use dg.catalog_get, default w and h independently from default_size, check finite positive w then h, then allocate ID. Copy optional scene, rot, flipX/Y, adj, class, style, labels and z. Default rotation to zero, flags false, maps and z empty, other optional metadata absent. |
| UpdateElement | Resolve id. Only a different shape requires catalog lookup. Patch shape, x/y, w/h, rot, flips, adj, labels, z, hidden and locked. Check resulting size, then apply class, style and name. On shape change validate every existing attachment to this ID in connector order, from before to, using the same endpoint resolver including refs. Keep stored endpoints unchanged. |
| MoveElements | Resolve the full ids list first, then add dx/dy per occurrence including duplicates. Hidden and locked are metadata. Do not introduce extra coordinate, scene or class validation beyond Rust. |
| DeleteElements | Resolve all ids first. Default Cascade removes each connector touching either deleted end. Detach stages all affected replacements via dg.resolve_endpoint with Eval_Scratch against the same pre-removal work, including earlier edits. Keep actual world points, including stale center fallback. Apply replacements then remove elements. |
| AddConnector | Validate required from then to before checking ID. Copy optional scene, routing, axis, bend, lane, avoid, waypoints, heads, label, labelPos, labelOffset, class, style and z. Defaults are Straight, Auto, empty waypoints, absent head options, empty z and absent optional values. |
| UpdateConnector | Resolve id before validating supplied from then to. Replace only supplied endpoints and the same nonidentity fields as add except scene. Leave stale unsupplied endpoints alone. |
| DeleteConnectors | Resolve all ids as connectors before stable removal. |
| UpsertStyle | Exact id replaces style and extends, clearing parent when omitted and keeping class extras. Otherwise append. Check every chain immediately, even unrelated ones. Missing parents terminate. Repeated ID fails CycleDetected on extends, including self-links. |
| DeleteStyle | Require exact id or NotFound on id. Remove the class only, retaining dangling child and item references. |
| SetSceneMeta | Select exact scene when supplied, else first scene. Missing selection fails NotFound on scene even though default_scene_id falls back to main. Replace supplied name and entire routing only. |

Free endpoints pass through. For attached endpoints resolve and store the full element ID, use dg.catalog_get on its shape (InvalidShape on el), then find the named Port_Def (InvalidPort on port). A present pos requires a span and successful dg.quantize_pos, finite in [0,1] (InvalidPort on pos). Keep the original f64. Routing fallback is insufficient for validation. Count one touch per successful single-target op and input list length for moves and deletes, even with duplicate IDs. Count no implicit connector or endpoint changes.

## Acceptance matrix for implementation

| Area | Required checks and observable results |
| --- | --- |
| Rust fixtures | Translate command_api's eleven-op sequence covering all ten tags into typed inputs. Expect three ordered creations, eleven touches, one surviving element, Changed scene and one undo. Exercise all fields, partial updates and defaults. Check field tables against Rust including unknown tag. Leave wire and camera tests to their adapters. |
| Identity | Reproduce abcdef-one/two, abcde miss, abcdef ambiguity, abcdef-o success and unique-id → unique. Include exact short and prefix-of-another IDs, multibyte boundaries, duplicate candidate inputs, cross-kind collisions, ref shadow/rebind/expiry, wrong kind, stale ref, generated gaps and exhaustion. |
| Failure order | In batches with prior successful moves or adds, assert InvalidPort at indices 1 and 2 on to.port per Rust fixtures. Check simultaneous invalid shape, w/h, duplicate ID, bad from/to, missing scene and wrong kind for first code, field, message and candidates. Compare full state including redo. |
| Model fidelity | Poison source buffers after import and apply. Compare full snapshots fieldwise through edit, undo, redo and owned export after destroy. Include unknown records and nested extras, false/empty/absent, arbitrary style bytes, both endpoints and sorted maps. Verify each projected field against the same revision. |
| Styles and scenes | Test self, indirect and over-256 cycles, dangling parent later closed, inherited fill/stroke with inline override, deletion, scene selection and routing replacement. Verify imported cyclic style resolution terminates. |
| Geometry | Use real shape paths, guides, adjustments, flipped and rotated span ports. Check quantization of 0.12345 to 1235, boundaries, NaN, infinity, out-of-range and point-only rejection. Change shape to invalidate an existing end. Compare both detached ends with independently expected coordinates after a move. Check cascade, self-loop and unaffected endpoint extras. |
| Integrated clients | Build dg.Prepared_Scene from snapshots. Inspect routed points, warning, index bounds, z ties across kinds, scene filtering, hidden/locked behavior, scene_hit_point and marquee before and after edits and history. Replace catalog without ports, verify stale warning, same-shape and move success, detach at (60,70) for (10,20,100,100), undo and redo without a catalog lookup. |
| Oracle scenarios | Recreate tests/lean_oracle.rs's 260 seeded ten-step cases, alternating delete modes, including connector delete/recreate and second-op rollback. Compare each step against independent expected records and depths. Include fractional coordinates beyond the Rust integer dump. Record actual comparison count separately from any external oracle run. |
| History and generation | Test empty stack actions, empty batch versus empty list op, equal edits, multiple undo/redo, failed branch preserving redo, successful branch freeing it, clear with both stacks populated, generation exhaustion and stale gesture rejection. |
| Allocation faults | Sweep fail-at-N through init, import, work clone, nested replacements, refs, diagnostics, detach scratch, projection, result, catalog reload and export until a clean run. Track live allocations, poison frees, verify no leaks or double frees, unchanged borrows and stack contents after failure, successful retry and cleanup. Test zero allocations during history transfers. |

### Proof and replay obligations

In `Reducer.lean` define executable resolution over finite byte strings with valid UTF-8 boundaries, literal refs and a distinct ID set. Prove ref and exact priority, the six-byte condition for nonexact matches, completeness and uniqueness of candidates, and shortest eligible boundary or full fallback. Prove resolving each displayed ID returns that ID with empty refs, including when it prefixes another ID. Derive these properties from the search, without assuming its result.

Model batch execution as an indexed fallible fold over work, refs and outcome followed by fallible preparation and one publication. Prove by induction that a failing step after any successful prefix returns its first index and leaves published state unchanged, including preparation failure rollback without a fabricated op index. Prove empty identity, nonempty single push and redo clearing, then undo restoration of prior document and undo tail and redo restoration of the committed state modulo generation. State overflow preconditions explicitly. No sorry, admits, new axioms or assumed conclusions. This proves the mathematical functions. Native ownership, allocator behavior, geometry and correspondence require separate tests.

In `reducer.qnt` use a bounded independent document and two stacks of values. Start with op = "init". Record each action and all inputs in the post-state. Include successful multi-op batches, late failure, empty, undo, redo, clear and branching. Check `safe` for stack bounds, flags, generation changes, restoration and atomicity using pre/post observations. Bound exploration via action guards without silently dropping history. Add deterministic traces for each branch. In `replay/main.odin` dispatch decoded inputs into the production session. Compare actual document values, stack depths and contents, flags, generation, changed, created/touched and diagnostics wherever modeled at init and every step. Copy retained ITF inputs. Never seed actual state from expected outputs. Record bounds, seed, steps and coverage. Shrink divergences under .raven and replay before and after repair. Only a minimized regression belongs in target tests during implementation.

## Verification evidence and status

Design review only. The invariants above were checked against source and fixtures. No production package, theorem, model or replay was built or run in this step. No passing runtime evidence is claimed. The following are planned foreground checks from the repository root once the artifacts exist, using the local toolchain and Raven binary.

```sh
odin test odin/diagram_edit -vet -out:.raven/diagram-edit-tests
.raven/raven lean prove odin/diagram_edit/Reducer.lean
.raven/raven quint check odin/diagram_edit/reducer.qnt
RAVEN_RUNNER=odin/diagram_edit/replay .raven/raven quint test odin/diagram_edit/reducer.qnt safe 100 60 12345
```

For each run retain complete stdout and stderr under .raven, report the exact command, final exit status and complete log path, and distinguish proof, model checking, sampled replay and native results. An incomplete log or skipped comparison cannot establish success. The coordinator owns task integration and `mise run test`.
