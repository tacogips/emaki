# Diagram JSONL persistence

## Scope and review basis

Design only for `emaki_diagram_io` in `odin/diagram_io`, Odin dev-2026-12 on macOS. Parse an in-memory UTF-8 string into an owned full document and serialize a borrowed full document to owned UTF-8 JSONL. The Metal host needs no window or GPU for these calls. Exclude files, commands, rendering, catalog validation, history implementation, sibling changes and build integration.

Reviewed against `.raven/emaki-baseline/crates/emaki-diagram-core/src/` (`jsonl.rs` for phases and bytes, `model.rs` for Serde and endpoints, `shape.rs` for ExtraMap, `command.rs` for import/export), the inline round-trip and endpoint tests, and `../diagram_edit/{design.md,model.odin,session.odin,region.odin,fault_test.odin}` plus `../diagram/model.odin`. The invariants below are source review findings and proposed verification obligations. No implementation or proof is claimed.

## Public boundary and ownership

Import `../diagram_edit` as `edit`. Proposed calls take a fresh zeroed result by pointer and an explicit reclaiming allocator.

| Call | Exclusive result |
| --- | --- |
| `parse_doc_jsonl(text, out: ^Parse_Result, allocator)` | Success holds an `edit.Owned_Doc`. Failure holds a Jsonl_Error and a zero document. |
| `serialize_doc_jsonl(doc: ^edit.Doc, out: ^Serialize_Result, allocator)` | Success holds the complete string. Failure holds a Jsonl_Error and no bytes. |
| `parse_result_destroy`, `serialize_result_destroy` | Release the active payload with its original allocator and zero the result. Safe on zero and after failure. |

Use a status tag with distinct syntax, record, schema, invalid typed input, depth, capacity and allocation failures. Preserve Rust's one-based physical line, optional field and message. Use line zero for missing header or no source location. Own dynamic diagnostic text including offending keys, with an inline allocation-free fallback on diagnostic allocation failure. Never retain input slices. Results are move-only, and their allocator must outlive destruction.

Stage decoded values and a temporary `edit.Doc` in call-local reclaimable scratch. Commit once via `edit.doc_clone`, release via `edit.doc_destroy`. Defer scratch cleanup on every exit. For saves use immutable sort indices and a checked writer, transferring only completed output. Never retain a snapshot or change its order. A synchronous save borrows `edit.snapshot(session).doc` until return, before mutation. Clone first for deferred saves. Use the full model throughout, including `Maybe` presence, endpoint union and signed i64 adjustments.

**Coordinator boundary.** All Rust model fields fit. Two records with ID "a" (even an element and a connector) can parse, clone and serialize. `edit.session_init` calls `doc_validate` and returns `.Invalid_Input` for that document. Keep this an import error. Do not deduplicate IDs or impose session validation in the codec. A host requiring editable ambiguous IDs would need an editor policy change. Editor Opaque accepts arbitrary bytes. For persistence each block must encode exactly one JSON value. Reject invalid blocks on save, including empty or binary test placeholders.

## Reviewed parse invariants

1. Enumerate Rust `str::lines` (LF or CRLF, final terminator adds no phantom line). Advance the physical index even for Unicode-whitespace-only lines. Use trimming only for the skip decision. Parse the original nonblank line as exactly one strict JSON value. Preserve syntax location in diagnostics. Reject invalid UTF-8 at the Odin boundary.
2. Decode into a Value-equivalent representation **before** typing. Every occurrence must have valid syntax. At every object depth the last occurrence of a decoded key wins, including escaped equivalents, `k` and known fields. Earlier wrong types can be superseded. Traverse surviving map keys in UTF-8 byte order. Distinct wire names stay distinct unless Serde explicitly aliases them.
3. Require an object ("record must be an object", no field). Remove a required string `k` ("missing or invalid record kind", field `k`). Empty string is a valid unknown kind. Type the first `doc` immediately. A second fails at its line before typing its body ("duplicate document record", field `k`). Queue all other objects with line and kind. After any successful scan prefix each nonblank row belongs to exactly one header or queue entry, in encounter order.
4. At EOF without a header return "missing document record" at line 0, field `k`. Otherwise type queued rows in source order, reporting the first schema failure at its original line. Syntax, nonobject, kind and header errors during scanning thus precede even earlier queued schema errors. JSON and Serde failures have no field. Preserve custom endpoint messages.
5. Initialize vectors from inline header collections, then append separate records by kind without sorting. If scenes remain empty insert only `main` / `Main`. Fill missing or null element and connector `s` from the first resulting scene ID before sorting. Preserve explicit empty and dangling IDs. No default version, shape resolution, position clamping or style overlay.

### Wire contract

Use exact case-sensitive Serde names. Optional missing or null becomes absent and is omitted on output. Preserve explicit false, zero, empty values and head "none" where optional. Defaults for nonoptional fields apply only on absence. Check integer domains, array sizes and every member type. Follow Serde's actual accepted representations, including sequence forms where supported by derived nested structs. Compare edge cases with the oracle.

| Kind | Required and defaulted fields |
| --- | --- |
| doc | Require u32 v, string id and title. Default libraries (strings), styles, scenes, elements, connectors and unknown_records to empty. Inline unknown entries require kind and data. `unknownRecords` is a flattened extra on read. Both spellings are stripped on write. |
| style | Require id and visual style object. Optional extends. All VisualStyle fields in model.rs use camelCase and are optional, including numeric strokeDashArray and arbitrary JSON dash and fontWeight. Class and visual extras are separate. |
| scene | Require id and name. Optional kind, order and routing. A routing object requires routing and optionally avoid. |
| el | Require id, shape, x, y, w, h, z. Default rot to zero, flipX, flipY, hidden, locked to false, adj and labels to empty string-keyed maps of i64 and string respectively. Optional labelBounds has four numbers. |
| conn | Require id, from, to, z. Default routing straight, axis auto, waypoints empty and heads empty. Each waypoint and optional labelOffset has two numbers. Use exact kebab-case enum names including diamond-open and crow-foot, mapping to the shared diagram enums. |
| endpoint | Presence of pt requires exactly two numbers and forbids even null el, port or pos ("free endpoint cannot contain attachment fields"). Otherwise require string el then port and allow optional numeric pos. Retain other members. |
| other | Preserve kind and every remaining member in Unknown_Record.data. Keep repeated records. |

For el and conn the scene wire name is `s`. A literal `scene` is extra. Remaining fields in the output lists below are optional. Snake-case lookalikes of camelCase fields are extras where flattened. Only retain extras at flatten sites and endpoints. Ignore unrecognized members of heads and scene routing as Rust does. Store maps as unique, strictly byte-sorted slices. Store each extra value, dash and fontWeight as compact JSON bytes with sorted nested objects and ordered arrays. Preserve JSON null in extras. Keep integer and floating token classes separate through conversion, including signed zero and exact u64 values beyond 2^53. Match the oracle's float parsing and printing without repeated decimal conversions of parsed opaque numbers.

## Reviewed serialization invariants

Emit compact records with `k` first, then present keys in the listed order, then remaining keys sorted by bytes. Remove any competing top-level k. Nested objects use sorted keys. Preserve array order. Join with LF and terminate the last record with one LF. Use stable sorting, absent before present and bytewise string order. Sort on typed values before omission.

| Group in output order | Sort key | Preferred keys after k |
| --- | --- | --- |
| doc | once | v id title libraries |
| style | id | id extends style |
| scene | (order, id) | id name kind order routing |
| el | (scene, z, id) | id s shape x y w h rot flipX flipY z adj class style labels hidden locked name labelBounds textResize textPadding |
| conn | (scene, z, id) | id s from to routing axis bend lane avoid waypoints heads label labelPos labelOffset z class style |
| unknown | (kind, complete emitted line) | none |

Mirror Serde flattening before `normalize_known`. Strip the five inline collection keys and unknownRecords from the header. Omit s only for el/conn with absent or main scene when exactly one scene exists and its ID is main. Drop false element flags, rounded zero rot, empty adj/labels and empty connector waypoints. Keep default routing, axis, heads and libraries. For **every** kind remove an empty object under style and normalize style.opacity, even on an unknown record. Apply kind-specific rules by emitted kind even for inline unknown records.

* Scale 100 for el x/y/w/h/rot/labelBounds/textPadding and conn lane/waypoints/labelOffset/from.pt/to.pt. Scale 10000 for conn bend/labelPos/from.pos/to.pos and style.opacity. Recurse through arrays at these paths only. Leave unrelated nested numbers untouched.
* Compute binary64 multiply, round ties away from zero, divide. Emit either zero sign as integer 0 on these paths. Emit integral results within the Rust absolute bound as saturating i64 (test the f64 representation of i64::MAX). Otherwise use the finite JSON float, retaining the original when scaling overflows. Match Serde's null for nonfinite typed floats on save. Reject overflowing JSON numbers on read.
* Escape quote, backslash and controls using Serde short forms and lowercase four-digit Unicode escapes for remaining controls. Emit slash and other valid UTF-8 directly. Decode all JSON escapes, combining only adjacent valid high/low UTF-16 escape pairs. Reject lone, reversed, truncated or malformed surrogates, bad hex, raw controls and invalid escapes.

**Round-trip limits.** Compare to Rust at each pass. A required style class with `style:{}` serializes without style and then fails to reload. An unknown record's empty style also disappears. Rounding and sorting can change the typed document. Avoid a universal losslessness or idempotence claim. For normal reloadable fixtures require stable canonical bytes and preservation of unaffected extension values.

## Implementation and proof plan

Prefer Odin core UTF-8, numeric, sorting and JSON routines only after testing strict grammar, duplicate handling, precision, escaping, depth and allocator behavior. Isolate any incompatible behavior behind small package-local routines. No dependencies. Bound active containers including the record root and embedded opaque values. Test the default serde_json recursion boundary (127 open containers accepted, 128 rejected) against the pinned oracle. Check before descent. Check every size addition, count increment, capacity growth, alignment, count times stride, escape expansion, numeric accumulation and final LF before allocation or indexing. Respect region request limits. Route all scratch, sort, output and error allocations through the supplied allocator. Fail atomically on exhaustion.

In `odin/diagram_io/Jsonl.lean` prove with Raven, without sorry, admits or new axioms, the following properties of executable definitions.

* Enumerating physical lines then skipping blanks yields strictly increasing one-based indices equal to original positions. Induct over the scan to prove prefix accounting, header uniqueness on success, duplicate location and the missing-header sentinel. Prove per-kind append equals the inline prefix followed by the stable source filter.
* Define a scalar escape encoder and independent decoder. Prove decoding an encoded scalar followed by a suffix consumes exactly the encoding and returns that scalar and suffix. Lift to lists and prove no raw LF or CR in encoded contents. For supplementary input prove the high/low split lies in the two legal ranges and recombines to the original scalar. Derive one LF per framed record given newline-free bodies.

These are model proofs. Check correspondence with Odin using shared boundary vectors. Serde compatibility, floating point, memory safety and the runtime remain differential and native test obligations. No new FFI or application initialization.

## Acceptance matrix

| Check | Cases and required evidence |
| --- | --- |
| Rust regressions | Port `jsonl_round_trip_is_stable_and_preserves_extensions` and `model_endpoint_rejects_mixed_and_preserves_extra`. Compare typed fields, exact bytes, second pass and nested extensions. |
| Lines and precedence | Empty, blank, Unicode whitespace, CRLF, lone CR, no final LF, late header, invalid earlier el followed by missing/duplicate header or later bad syntax. Match status, line, field and message. |
| Duplicate and malformed input | Repeated k, escaped key collisions, map and nested duplicate values in both type orders, malformed overwritten value, trailing junk, comments, BOM, nonobjects, null defaults, missing required fields, enum spellings, mixed endpoints, wrong tuple lengths. Compare success as well as rejection. |
| Model and ordering | Inline plus streamed collections, both unknown spellings, s versus scene, non-main first scene, absent versus empty order, repeated IDs and sort ties, same-kind unknown lines, nested extras, style omissions, all optional values and explicit none. Check parse order separately from bytes. |
| Numbers and strings | u32/i64/u64 limits and neighbors, 2^53+1, -0, exponents, subnormals, overflow, halfway values of both signs, scaling overflow, float spelling, all controls including NUL, quoted keys, multilingual text, supplementary extremes, bad UTF-8 and surrogate failures. Compare bits where equality hides signed zero. |
| Editing | Parse, overwrite input, initialize session, destroy parse result, apply Move_Elements to an existing ID, undo and redo. Reacquire snapshot each time. Serialize and reload each revision, compare expected coordinates, original/undo and edited/redo bytes, unknown records, visual and endpoint extras. Destroy batch results and session before rechecking owned outputs. Separately assert duplicate-ID clone success and session rejection. |
| Resources | Depth just below/at/above limit, huge counts via checked helper tests, invalid opaque blocks, late parse and save failures. Following fault_test.odin, fail allocation/resize N and all later calls for each N through a clean run on success and diagnostic paths. Require no partial output, unchanged source, durable errors after input destruction and zero tracked leaks after cleanup. |

Use a foreground offline Rust harness under `.raven` against the unchanged baseline. The baseline lacks a workspace root. Follow the existing route parity harness with cached serde 1.0.230 and serde_json 1.0.157 default features, recording versions and features. Compare the typed Rust model before normalization, errors and emitted bytes on small reviewed fixtures and deterministic generated cases. Keep only small regression fixtures under package tests. Keep baseline, harness, large corpora, traces, binaries and logs in `.raven`.

Future package checks from repository root, after implementation, are `mise exec -- odin test odin/diagram_io -vet -out:.raven/diagram-io-tests` and `.raven/raven lean prove odin/diagram_io/Jsonl.lean`. Record each foreground exit status and complete log path, including differential runs. Incomplete logs do not pass. The coordinator owns task integration and `mise run test`. No checks are claimed for this design-only step.
