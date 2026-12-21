# diagram_catalog tests

## Status

**Round 1 (reviewer, executed):** `odin check -vet` clean; 33/33 native tests in the
default, `-o:speed` and `-disable-assert` builds with zero leaks and bad frees;
`Catalog.lean` proved (412 declarations, 159 theorems, standard axioms only); 35/35 geometry
evaluations identical to compiled Rust `eval::evaluate_shape`. Logs:
`.raven/diagram-catalog/review-*.log`.

**Round 2 (this change): NOT RUN.** Every `mise`/`odin` call in this session was refused
("requires approval"), so the edits below are uncompiled and unrun. Expect 33 + 2 = 35 tests.

Round-2 changes and their regression tests (`catalog_test.odin`):

| Finding | Fix | Test |
| --- | --- | --- |
| 1 integer tags accepted | `dec_tag` takes strings only; integers give `expected variant identifier` | `integer_tags_and_unit_payload_rejected` (`op` 0/5/6, `kind` 0) |
| 2 float and message spellings | `write_f64` emits `e+`; `display_f64` reuses it; `expected fewer elements in array`; `expected unit` | same test (`{"fill":{"norm":1}}`), `opaque_float_exponent_spelling` (1e16, 1e21, 1e308), `u32` float messages (`100.0`, `-0.0`, `1e+21`, `1.8446744073709552e+19`), too-long arrays |
| 3 weak tests, stale docs | escaped keys built with a `bs` backslash variable: `name` in both orders, `k`, `😀`, `\ud800A` | `duplicate_keys_escapes_and_surrogates` |

Documented difference (kept deliberately): `0.00009999999999999999` parses to the exact
nearest f64 here, while `serde_json` without `float_roundtrip` may land 1 ULP away.
Low findings 4 and 5 (rare syntax columns, overflow-guard nits) are not addressed.

## Commands for the coordinator

Run from the repository root, in the foreground. Keep the exit status and the full
output under `.raven/diagram-catalog/`.

```
mise exec -- odin check odin/diagram_catalog -vet -no-entry-point
mise exec -- odin test odin/diagram_catalog -vet -out:.raven/diagram-catalog-tests
.raven/raven lean prove odin/diagram_catalog/Catalog.lean
```

Expect the first compile to need small fixes. Treat any compile error as a bug in
this package.

## Coverage by file (by reading; unrun)

| File | Design row | Content |
| --- | --- | --- |
| `flowchart_contract_test.odin` | Rust `flowchart_library.rs` | every coordinate resolves to an adjustment, guide or built-in name, at least three unique ports per shape, handles on the six adjustable shapes, positive text rectangles at the default, 40x40 and 300x120 sizes, rounded-rect port endpoints at pos 0 and 1 resolved through `dg.resolve_endpoint` and compared with an independently computed corner radius, cylinder filled and unfilled stroked paths, and a renamed rectangle row merged over the built-in catalog |
| `catalog_test.odin` | Embedded library, Merge and list, Baseline errors, JSON and schema, Formulas (tokens), Lifetimes | embedded asset against a direct load of the same bytes; empty, header-only and interleaved loads; override merge; atomic failure after a valid override; source and base lifetimes; list filters and byte order; the three Rust baseline tests; CRLF, BOM, NUL, UTF-8, surrogates, escaped duplicate keys; numeric limits; depth 127/128 |
| `eval_test.odin` | Evaluation, Formulas | `dg.evaluate_shape` over every built-in at three transforms; overrides; synthetic arcs, curves and both handle kinds; shadowing; hand-computed guide arithmetic |
| `fault_test.odin` | Resource faults | fail the Nth and every later allocation over built-in, override, late-diagnostic, syntax-diagnostic and evaluation paths |
| `client_test.odin` | Lifetimes and clients | `diagram_edit` session across failed and successful catalog replacement, undo/redo, empty catalog |
| `Catalog.lean` | Proof obligations | token round-trip, guide validation, load fold, merge, filters; no `sorry`, `admit` or axioms by inspection |

## Known gaps

- **No Rust differential.** The offline oracle under `.raven` was never built, so no
  Rust-versus-Odin comparison ran. Evaluation tests check success, finiteness, counts,
  IDs and hand-computed arithmetic, not parity with `eval::evaluate_shape`.
- **Unconfirmed message spellings** (need the oracle): `-0` read as a float, ryu-style
  float text in opaque values, syntax-error columns, some `serde_json` texts
  (`expected ident`, escape errors).
- **Assumptions read from source, not run:** default element size, `generation == 2/3`
  and the single stale-endpoint warning in `client_test.odin`.
- **Own JSON reader** (`json.odin`) instead of `core:encoding/json`, because core JSON
  compatibility could not be checked without a compiler. Isolated; see
  `implementation.md`.
- **Not covered by design:** `diagram_view` sidecar projection (host step, no Metal
  import), GPU work, file discovery.

## Next steps

1. Run the three commands above and fix compile and tactic errors locally.
2. Record exit status and log paths next to each command here.
3. Build the Rust oracle and add the differential cases.
4. Add the test and proof lines to `mise.toml` (coordinator).
