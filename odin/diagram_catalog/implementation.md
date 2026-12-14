# diagram_catalog implementation

Package `emaki_diagram_catalog` (Odin dev-2026-12, macOS Metal). Implements `design.md`:
load, validate, merge, list and formula-token parsing of shape libraries onto the real
`dg.Shape_Catalog`. Geometry is **not** reimplemented: every evaluation goes through
`dg.evaluate_shape`.

## Verification status (read first)

Round 1 was compiled, tested, proved and compared with compiled Rust by the reviewer (see
`tests.md`, logs `.raven/diagram-catalog/review-*.log`). **Round 2 edits (review findings 1-3)
were not compiled or run**: `mise`/`odin` calls were refused for approval in that session.
Round 2 changed `decode.odin` (`dec_tag`, `display_f64`, two serde strings), `jsonout.odin`
(`e+`) and `catalog_test.odin` only; `Catalog.lean` is untouched. Re-run from the repository
root (foreground, keep exit status and full output under `.raven/diagram-catalog/`):

```
mise exec -- odin check odin/diagram_catalog -vet -no-entry-point
mise exec -- odin test odin/diagram_catalog -vet -out:.raven/diagram-catalog/diagram-catalog-tests
.raven/raven lean prove odin/diagram_catalog/Catalog.lean
```

`mise.toml` was not edited. A task line matching the design would be the two test and proof
commands above next to the other `odin test` entries.

Not done at all: the offline Rust oracle under `.raven` (serde spelling, float printing, column
numbers, depth 127/128) and every "compare with Rust eval::evaluate_shape" row of the design's
acceptance matrix. Evaluation tests check success, finiteness, counts, borrowed IDs and the
guide arithmetic computed by hand, not Rust parity.

## Files

| File | Content |
| --- | --- |
| `types.odin` | `Catalog`, `Load_Result`, `Load_Error`, `Library_Header`, `Shape_Meta`, destroy procs |
| `ctx.odin` | per-load context, diagnostics (owned by the caller's allocator), checked region helpers |
| `json.odin` | strict single-line JSON reader into a scratch tree |
| `jsonout.odin` | compact canonical JSON text (opaque extras, dash, fontWeight) |
| `decode.odin` | Serde-compatible typing of lib and shape rows |
| `formula.odin` | the 17 operator tokens, name-set guide and handle validation |
| `clone.odin` | deep copies into the result region |
| `load.odin` | line loop, record dispatch, `validate_shape`, merge commit, `load_jsonl` |
| `catalog.odin` | `load_builtin` (`#load` of the unchanged asset), `view`, `get`, `list` |
| `Catalog.lean` | model proofs |
| `*_test.odin` | native tests (`catalog`, `eval`, `fault`, `client`) |

## Public API

`load_jsonl(base, text, out, allocator) -> bool`, `load_builtin(out, allocator) -> bool`,
`load_result_destroy(out)`, `view(c) -> ^dg.Shape_Catalog`, `get`, `get_meta`, `find_index`,
`catalog_len`, `catalog_is_empty`, `list` / `list_next`, `parse_op`, `op_token`.

Deviations from the design table, all deliberate:

* `len` and `is_empty` are `catalog_len` and `catalog_is_empty`; a package-level `len` would
  shadow the builtin inside the package.
* The owner type is `Catalog`, embedded in `Load_Result.catalog`; `base` is `^Catalog`
  (`&result.catalog`), `view(&result.catalog)` is what sessions borrow.
* `list(c, namespace, category)` takes `Maybe(string)` filters and `list_next(&it)` returns
  `(def, meta, ok)`.
* Added `status = .Invalid_Argument` for `base == &out.catalog`.

Ownership as designed: success owns one `edit.Region` charged to `allocator` holding the whole
merged snapshot (base entries are deep-copied, nothing aliases input, scratch or the base);
failure owns only a diagnostic (`Load_Error.text`, freed by `load_result_destroy`; if even that
allocation fails the error is the static `"out of memory"`). The result must stay at a stable
address and `allocator` must outlive it.

Data layout: `catalog.dg_catalog.shapes` is one ID-sorted contiguous `[]dg.Shape_Def`;
`catalog.meta` is index-aligned (`version`, `name`, `category`, full `edit.Visual_Style`
defaults, extras, `ports[i].extra`, `paths[i].extra`); `catalog.headers` keeps encounter order.
`dg.Shape_Def.style_defaults` carries only `stroke_width`, with presence kept even for an empty
style. The view sidecar projection (`Style_Entry` keyed by shape ID) is a host step reading
`meta.style_defaults`; the package does not import `diagram_view` (that would pull Metal).

## Decisions worth reviewing

* **Own JSON reader, not `core:encoding/json`.** The design prefers core JSON "where verified
  compatible". It could not be verified here (no compiler), and the needs are specific: exact
  i64/u64, `-0` as a float, serde's recursion bound checked before descent, recoverable
  allocation failure and last-key-wins ordering. The reader is isolated in `json.odin`; typing
  and validation do not depend on it, so swapping it later is local.
* **Whole-tree-then-type.** Each line is fully parsed (so every occurrence is syntax-checked and
  last keys win) and then typed from the tree. Scratch holds all trees until the load ends, so
  peak scratch is a small multiple of the input size.
* **Serde messages follow the buffered-Content path** (every row has a flatten member): sequence
  forms are accepted only for the five non-flatten structs, too-long arrays report
  `expected N elements in sequence`, tagged enums are map only, null prints as `null`.
  Fields are decoded in key byte order; missing fields are reported afterwards in declaration
  order.
* **Guide operators stay strings until validation** (`Raw_Guide`), so a bad operator cannot
  preempt a schema error; validation then lowers them to `dg.Guide_Op`.
* **Staging.** One validated shape per distinct ID, kept in encounter order with an ID-sorted
  index (binary insertion). Duplicate detection is per load, at the duplicate row's line, after
  that row's own validation.
* **Merge** walks the sorted base and sorted incoming indices once, cloning the incoming entry
  on equal IDs. All sizes go through `take_slice` (negative count, count times stride and the
  region cap are rejected before any allocation).
* Every growable array has its allocator bound to the scratch region before first use, so a
  failed reservation can never fall back to `context.allocator`.

## Unverified spellings to confirm with the oracle

1. `-0` is read as the float `-0.0` (serde_json behaviour, recalled from its source) and
   therefore is not a valid coordinate or u32.
2. Float text (opaque values and serde float messages) follows serde_json 1.0.157 / zmij:
   fixed notation for decimal exponent position in (-5, 16], otherwise `d[.ddd]e+<exp>` or
   `e-<exp>`; integral values end in `.0`. Confirmed against the oracle in round 1.
   Internally tagged enums (`op`, `kind`) accept string tags only.
3. Syntax message columns: one-based byte index of the offending byte, line length at EOF;
   the exact serde text for rarer errors (`expected ident`, escape errors) is approximate.
4. `Add_Element` default dimensions, `Batch_Result.generation == 2` and the single stale
   warning in `client_test.odin` were read from `diagram_edit` source, not run.

## Lean

`Catalog.lean` (Lean 4.36.0 per `mise.toml`) proves, without `sorry`/`admit`/axioms:

* token decode after encode for all 17 operators, injectivity, completeness of `allOps`;
* guide validation: `validate` succeeds iff `Valid` (operator recognized and every variable
  operand in the initial set or a strictly earlier guide name), the resulting set equals the
  initial set followed by all guide names, forward/self references and bad operators are
  rejected;
* the load fold: accepted shape keys stay distinct, count equals accepted shapes, headers keep
  encounter order, failure keeps the base (`loadKeep`), result sorted when the base is;
* merge of strictly sorted lists stays strictly sorted, lookup selects incoming over base
  including absent keys, keys of the merge are the union;
* filters preserve order and combine with AND; namespace extraction (`nsOf`) characterised by
  "first slash".

Scope limits are in the file header: decoded rows only, abstract sorting, `Nat` keys for the
byte order. JSON compatibility, allocator behaviour, lifetimes and geometry are native tests.
The file was not run through Lean; proofs are written in the explicit style of
`../diagram_edit/Reducer.lean`, so failures should be local tactic fixes.

## Tests (native)

* `catalog_test.odin`: embedded library contents (1 header, 11 IDs, metadata, style), equality
  with a direct load of the same bytes, empty/header-only/interleaved loads, override merge with
  cleared optional fields and an untouched old snapshot, atomic failure after a valid override,
  source and base lifetimes, list filters and byte ordering, the three Rust baseline tests,
  check ordering, CRLF/blank/BOM/NUL/UTF-8/surrogates/escaped duplicate keys, u32/i64/2^53+1
  limits, float spellings, depth 127/128, positional struct forms, all command and handle
  shapes, full `styleDefaults`, overflow guards.
* `eval_test.odin`: `dg.evaluate_shape` for every built-in at three transforms, user overrides,
  synthetic arcs/curves/both handle kinds, guide arithmetic and element adjustment overrides,
  shadowing, token table (17 tokens, near misses), all 41 built-ins as operands.
* `fault_test.odin`: allocation fault sweeps (fail the N-th and every later request) over the
  built-in, an override on a live base, a late diagnostic and a syntax diagnostic, plus
  evaluation, checking leaks, partial results, repeated cleanup and base stability.
* `client_test.odin`: `diagram_edit` session over the catalog: default dimensions, stroke width
  and sidecar defaults, failed and successful replacement with a stale warning, old owner
  retirement, undo/redo, and an empty catalog as a valid borrow.
