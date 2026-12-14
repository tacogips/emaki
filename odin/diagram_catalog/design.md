# Shape catalog loading and formula parsing

## Scope and review basis

Design for `emaki_diagram_catalog` on Odin dev-2026-12, macOS Metal. Load UTF-8 library JSONL in memory, validate it, merge successive loads, and expose ordered metadata and a real borrowed `dg.Shape_Catalog` from `dg "../diagram"`. The built-in entry point feeds `#load("assets/flowchart.shapes.jsonl", string)` unchanged through the same loader. No generated definitions, fallback library, file discovery, serialization, application startup or GPU work.

Reviewed against `.raven/emaki-baseline/crates/emaki-diagram-core/src/` (`shape.rs` and its tests, `formula.rs`, `eval.rs`, and `model.rs::VisualStyle`), `../diagram/{shape,fixed,model,eval}.odin`, the editor session and reducer, and the view input and style contracts. Follow `../diagram_io/design.md` for JSON values, diagnostics and allocation conventions independently of its implementation. The invariants below are source review findings. Proofs and native checks are future acceptance requirements.

## Public boundary and ownership

| Proposed operation | Contract |
| --- | --- |
| `load_jsonl(base, text, out, allocator)` | Borrow an optional immutable catalog owner and input bytes for the call. A nil base starts empty. Write to a distinct fresh zeroed Load_Result. |
| `load_builtin(out, allocator)` | Start empty with the embedded bytes. Report a bad asset like any other load. Apply each user library in a separate subsequent call. |
| `view(owner)`, `get(owner, id)`, `len`, `is_empty` | Return the address of the embedded dg catalog, exact ID lookup or nil, and counts based on shapes alone. Use dg.catalog_get for geometry lookup. |
| `list(owner, namespace, category)` | Return a nonallocating iterator of paired shape and metadata borrows. Optional filters distinguish absent from present empty strings. |
| `load_result_destroy(out)` | Release the active payload using its recorded allocator and zero the result. Safe on zero, failure and repeated cleanup. |

Success owns a complete independent snapshot and the incoming shape count. Failure owns only a diagnostic, with zero count and no candidate. Keep each result at a stable address while borrowed. Never shallow-copy ownership. The explicit reclaiming allocator must outlive its result.

Store one contiguous ID-sorted slice of dg.Shape_Def. Keep an index-aligned metadata slice for version, name, category, shape extras, full style defaults and extras aligned to each port and path. Keep library headers separately in encounter order. Use the existing editor Visual_Style and Extra_Entry value types for full fidelity, with catalog-owned storage. Expose full defaults keyed by the corresponding shape ID for the host to project into `diagram_view.Sidecar_Input.shapes`. Only optional stroke width fits dg.Visual_Style. Preserve the presence of an empty style even there. No import of the view, persistence codec or Metal host is needed.

Stage parsed rows and diagnostics in private scratch. After validation, sort incoming shape/metadata pairs by ID and merge with the sorted base. Select the incoming pair on equal keys. Deep-copy all surviving data into a separate owned region, including unchanged base entries, headers, nested arrays, names, opaque bytes and optional values. Release scratch on every exit. Publish only after every allocation succeeds. No input, prior owner, temporary parser buffer or global scratch backs a result. This costs a copy of surviving entries per load and lets callers discard candidates independently.

* `edit.session_init` borrows the catalog through successful `edit.replace_catalog` or destruction. Build the candidate alongside the live owner. On failed load or replacement retain the old owner, session generation and borrows. On successful replacement retain the new owner and retire the old one only after all old readers finish. Stale endpoint warnings can accompany success.
* Keep the owner alive through iteration, geometry and scene use, including borrowed port and slot IDs in dg.Evaluated_Shape. Destroy evaluations and release dependent scratch and scenes before retiring storage. Give `view_prepare` a nonnil catalog even when empty, with matching sidecar data valid through the call. Advance scene_revision on catalog or sidecar change. Reacquire editor snapshots after replacement.

## Reviewed load invariants

1. Enumerate physical lines as Rust str::lines, accepting LF, CRLF and an unterminated last row. Skip Unicode-whitespace-only lines without renumbering. Parse the original nonblank line as exactly one strict JSON value. Reject invalid UTF-8. Decode the entire value before typing. Every occurrence must be valid JSON. At each object depth the last decoded key wins, including escaped equivalents and k. Traverse surviving keys by UTF-8 bytes.
2. Require an object (`expected object`, no field). Remove string k (`missing record kind`, field k for missing or wrong type). Accept only lib and shape, otherwise report `unknown record kind {kind}` on k. Type each row immediately. There is no required header, version gate, namespace constraint or deferred document phase.
3. After each accepted prefix, staged headers are exactly its lib rows in order. Staged shapes contain one validated pair per distinct incoming ID. Fully type a shape, validate in the order below, then reject a repeated ID **within this load** on id with `duplicate shape id {id}`. An invalid duplicate reports its earlier validation error. Stop at the first failing row. Never modify the base, even on late failure.
4. Success appends all incoming headers, including duplicates. For each ID the result is the entire incoming entry if present, otherwise the base entry. Missing optional fields on an override clear old values. The returned count includes replacements. Total length is the cardinality of the union. Empty and header-only loads succeed with count zero.
5. IDs are unique and strictly increasing by UTF-8 bytes without normalization. List preserves this order. A supplied namespace requires a slash and an exact match before the first slash. A supplied category requires a present equal category. Combine filters with AND. Headers do not participate.

Preserve one-based line, optional field and Rust message, including offending names. Syntax and Serde errors have no field. Preserve syntax location within the line. Use line zero when no row applies. Distinguish syntax, record, schema, validation, depth, capacity and allocation failures. Own diagnostic bytes independently of scratch and input. Keep an inline allocation-free resource error if diagnostic construction fails.

### Wire to typed data

Use the precise Serde spelling, type and presence rules. Missing or null options are absent. Default nonoptional fields only on omission. Preserve empty strings, false, zero and array order. Check accepted nested sequence forms against Serde. Keep unknown fields only at flatten sites (header, shape, port, path and visual style). Store extras as unique byte-sorted keys with compact JSON values, recursively sorted objects, ordered arrays and explicit nulls. Preserve integer precision and floating token class.

| Record | Required data and conversions |
| --- | --- |
| lib | u32 v and string namespace. Optional name and license. |
| shape | u32 v, string id and name, exactly two f64 defaultSize values and pathLst. Optional category, textRect and styleDefaults. Default avLst, gdLst, ahLst, ports and labelSlots to empty. |
| Adjustments and guides | Require name and i64 val for adjustments. Require name, string op and args array for guides. A coordinate is an i64 integer or a variable string, including numeric-looking strings. Never parse a string as a number. |
| Handles | Tag kind selects xy with x,y or polar with cx,cy,r,ang. Retain optional gdRefX/Y or gdRefR/Ang and corresponding min/max coordinates using exact camelCase names. |
| Ports and text | Require port id,x,y. Optional dir and span with x1,y1,x2,y2. Rectangles require l,t,r,b. Slots require id and rect. |
| Paths | Optional i64 w,h. Default fill norm, also accept none, lighten, lightenLess, darken, darkenLess. Default stroke true and store its inverse in no_stroke. Require cmds. |
| Commands | Tag op selects moveTo or lnTo (x,y), arcTo (wR,hR,stAng,swAng), quadBezTo (cx,cy,x,y), cubicBezTo (c1x,c1y,c2x,c2y,x,y) or close (no operands). Fill dg.Path_Cmd.c in that order, zero unused slots. |
| styleDefaults | Decode all optional camelCase VisualStyle fields per model.rs, including numeric strokeDashArray, arbitrary JSON dash and fontWeight, and flattened extras. Keep dash and fontWeight as compact opaque JSON when present. |

Prefer Odin core JSON where verified compatible with strict grammar, duplicate keys, surrogate pairs, exact i64/u64 handling, nesting and recoverable allocator errors. Isolate incompatible operations locally. Do not route integer coordinates through f64. Reject comments, trailing junk, nonfinite JSON numbers, raw controls and malformed escapes. Bound recursion before descent including opaque values. Check all size sums, alignment, growth, count times stride, numeric conversions and combined adjustment/guide counts before allocation or indexing. Charge parser, scratch, sorting, result and error storage to the supplied allocator.

### Validation and formula boundary

Preserve shape.rs error order after schema decoding.

1. Check both dimensions finite and positive (defaultSize), then require at least one path (pathLst), then reject the first repeated port ID (ports).
2. Start with the 41 dg.BUILTIN_NAMES and every declared adjustment name. For each guide in source order check op first, then **every** variable argument left to right against that set plus earlier guide names. Only then add its name. Report `unknown guide op {op}` or `unknown or forward guide reference {name}` on gdLst. Retain raw op until validation so a semantic error cannot preempt schema or size errors.
3. Against the final set check present handle coordinates in order x,y,minX,maxX,minY,maxY or cx,cy,r,ang,minR,maxR,minAng,maxAng. Report `unknown guide reference {name}` on ahLst. Do not extend this check to gdRef strings, ports, spans, rectangles or path commands. Empty cmds, repeated slot IDs, adjustment and guide shadowing and references to an earlier binding of the same name are permitted.

Parse exact tokens `*/`, `+-`, `+/`, `?:` into dg.Guide_Op Mul_Div, Add_Sub, Add_Div, If_Else respectively. Map `abs at2 cat2 cos max min mod pin sat2 sin sqrt tan val` individually to the matching enum variants. No trimming, case folding, infix grammar or arity restriction. Retain all typed operands. The existing dg evaluator reads three, supplies zero for missing arguments, applies element overrides to declared adjustments and resolves newest bindings before built-ins then zero. Delegate fixed-point math, path scaling, transforms, flattening, handles, ports and bounds to dg.evaluate_shape and related diagram routines. No parallel evaluator.

## Proof obligations

In a later implementation add `odin/diagram_catalog/Catalog.lean` with executable definitions and proofs without sorry, admits or new axioms.

* Model a load as a fold over decoded rows with a private batch and a single commit. Prove by prefix induction that accepted shape keys are distinct, the count equals the number of accepted shapes and headers preserve encounter order. Prove that failure returns the original state. For sorted unique inputs prove the merge preserves strict order and lookup selects incoming over base, including absent keys. Derive the ordered filtered list property.
* Prove guide validation succeeds exactly when each operation is recognized and every variable operand belongs to the initial set or a strictly earlier binding. Prove the resulting set is the initial set union all guide names, sufficient for the handle check. Cover repeated names and arbitrary argument lengths. Prove token decode after encode for all 17 operations.

Use shared boundary examples to compare Odin and Lean. These model proofs assume decoded rows and consistent key ordering. JSON compatibility, allocator behavior, pointer lifetime and numerical geometry remain native or differential checks. No new runtime bindings.

## Acceptance matrix

| Check | Cases and evidence required |
| --- | --- |
| Embedded library | Load the unchanged asset and compare to loading the same bytes directly. Expect one flowchart header (Basic Flowchart, MIT) and 11 IDs under flowchart in sorted suffix order arrow, cloud, cylinder, diamond, document, ellipse, hexagon, parallelogram, rect, rounded-rect, triangle. Verify lookup, list, defaults, metadata and count. |
| Evaluation | For **every** built-in call dg.evaluate_shape in Full mode at default size and at a non-square transformed size with translation, rotation and flips. Compare with Rust eval::evaluate_shape for local/world commands and operands, fill/stroke, ports and spans, handles, text slots and AABBs. Require success, finite output and no missing-shape fallback. Compare discrete fields exactly and floating values within a documented tolerance. Destroy each output and scratch. Include synthetic curves, arcs, reversed bounds and both handle kinds. |
| Merge and list | Empty input, header-only, interleaved repeated headers, unsorted IDs, replacement of flowchart/rect plus one new ID (count 2, total 12), then another override. Verify changed dimensions, cleared style, ports and geometry, unchanged siblings and old snapshot. Exercise absent/empty filters, slashless IDs, leading and multiple slashes, non-ASCII ordering, category mismatch and combined filters. |
| Baseline errors | Port shape_load_and_atomic_error, shape_polar_handle_serde_and_guide_validation and shape_rejects_invalid_fields. Check exact first line, field and message for multiple defects, invalid duplicate before ID check, valid duplicate after a header, late malformed row after an override, nonobject, missing, invalid and unknown k. Assert no staged data escapes. |
| JSON and schema | CRLF, blank Unicode lines, lone CR, missing final LF, BOM, escaped duplicate names in both type orders, bad overwritten syntax, nested extras, NUL, invalid UTF-8 and surrogates. Test required/null/default fields, wrong lengths, tags and command operands, style types, u32/i64 limits and neighbors, 2^53+1, -0, fractional and exponent tokens, overflow and opaque u64. Compare depth 127/128 with the pinned oracle. |
| Formulas | Table-test all 17 tokens and 41 built-ins, case and whitespace near misses, literal versus string, absent operands, fourth valid and invalid arguments, forward/self references, shadowing, duplicate adjustments, element overrides and unknown unchecked references. Compare evaluated guide-driven coordinates with Rust. |
| Lifetimes and clients | Overwrite and free source bytes, release base, then list and evaluate the candidate and read nested extras. Recheck errors after input destruction. Exercise editor add with default dimensions, attachment, failed and successful replacement, stale warnings, undo and redo. Verify matching geometry stroke width and sidecar fill/stroke for rect across replacement using CPU data only. |
| Resource faults | Follow ../diagram_edit/fault_test.odin. Fail allocation or resize N and every later request for each N through a clean run on built-in, override, late diagnostic and evaluation paths. Require unchanged live base and borrows, no partial result, retry success, safe repeated result cleanup and zero tracked leaks or double frees. Test overflow guards independently of huge allocations. |

Use an offline Rust oracle under `.raven` against the unchanged baseline following the diagram_io harness conventions. Record cached Serde versions and features. Compare successes, failures and typed output before evaluation. Keep generated corpora, binaries, traces and complete logs under `.raven`.

Future foreground checks from repository root are `.raven/raven lean prove odin/diagram_catalog/Catalog.lean` and `mise exec -- odin test odin/diagram_catalog -vet -out:.raven/diagram-catalog-tests`. Record final exit status and complete log path for each check and oracle run. An incomplete log cannot pass. The coordinator integrates tasks and runs `mise run test`. No proof or native test run is claimed by this design-only change.
