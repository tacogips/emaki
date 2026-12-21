# Diagram Catalog Port Review (`odin/diagram_catalog`) — Round 2

## Verdict: **APPROVED**

All three Round 1 blocking findings (integer variant tags, opaque/diagnostic float formatting & Serde message parity, and escaped duplicate key / surrogate-pair regression tests) are fixed and independently verified in Round 2. Because the Round 2 test step was blocked by command-approval refusal, this review independently compiled, tested, proved, and differentially checked the final working tree from scratch in the foreground.

The package compiles cleanly with `-vet`, passes all **35/35** native tests with zero tracked leaks and zero bad frees across default, `-o:speed`, and `-disable-assert` builds, proves `Catalog.lean` cleanly (`412 declarations, 159 theorems`, standard axioms only), preserves byte-identical `assets/flowchart.shapes.jsonl`, matches compiled Rust `eval::evaluate_shape` on **35/35** full geometry evaluations (`1,596 / 1,596` lines identical), and eliminates all **13** Round 1 blocking JSON/Serde differential mismatches against `.raven/emaki-baseline` (`serde 1.0.230` + `serde_json 1.0.157` default features / `zmij`).

Only non-blocking Low follow-up nits remain (see below). No source, test, proof, doc, or build files were edited during this review (only `odin/diagram_catalog/review.md` and `.raven/diagram-catalog/review2-*` logs/binaries were written).

---

## Round 2 Verification Evidence

All commands were executed in the foreground from the repository root (`Odin dev-2026-12-nightly:709b1cf`, `Rust 1.100.1 --offline`, `serde 1.0.230`, `serde_json 1.0.157` default features / `zmij`), with complete logs under `.raven/diagram-catalog/`:

| Check | Command | Exit | Result | Log |
| --- | --- | --- | --- | --- |
| Static check / vet | `mise exec -- odin check odin/diagram_catalog -vet -no-entry-point` | `0` | Clean (0 errors, 0 warnings) | `.raven/diagram-catalog/review2-odin-check.log` |
| Odin tests (default, `-vet`) | `mise exec -- odin test odin/diagram_catalog -vet -out:.raven/diagram-catalog/review2-tests` | `0` | 35/35 passed (`51.515ms`), 0 leaks, 0 bad frees | `.raven/diagram-catalog/review2-odin-test.log` |
| Odin tests (`-o:speed`, `-vet`) | `mise exec -- odin test odin/diagram_catalog -vet -o:speed -out:.raven/diagram-catalog/review2-tests-speed` | `0` | 35/35 passed (`23.507ms`), 0 leaks, 0 bad frees | `.raven/diagram-catalog/review2-odin-test-speed.log` |
| Odin tests (`-disable-assert`, `-vet`) | `mise exec -- odin test odin/diagram_catalog -vet -disable-assert -out:.raven/diagram-catalog/review2-tests-noassert` | `0` | 35/35 passed (`99.822ms`), 0 leaks, 0 bad frees | `.raven/diagram-catalog/review2-odin-test-noassert.log` |
| Raven Lean proof & axiom audit | `.raven/raven lean prove odin/diagram_catalog/Catalog.lean` | `0` | `axiom audit ok: odin/diagram_catalog/Catalog.lean (412 declarations, 159 theorems, only propext/Classical.choice/Quot.sound)` | `.raven/diagram-catalog/review2-lean-prove.log` |
| Asset byte equality | `cmp -s .raven/emaki-baseline/crates/emaki-gpui/assets/shapes/flowchart.shapes.jsonl odin/diagram_catalog/assets/flowchart.shapes.jsonl` | `0` | Byte-for-byte identical (`11,687` bytes) | — |
| Offline Rust oracle (`emaki-diagram-core`) | `mise x rust@1.100.1 -- cargo run --offline --manifest-path .raven/diagram-catalog/review-oracle/rust/Cargo.toml --quiet` | `0` | 35 full geometry evals + 69 JSON/Serde/schema edge cases (`1,668` lines) | `.raven/diagram-catalog/review2-rust-oracle.log` |
| Odin differential driver | `mise exec -- odin run .raven/diagram-catalog/review-oracle/odin -out:.raven/diagram-catalog/review2-odin-oracle` | `0` | 35 full geometry evals + 69 JSON/Serde/schema edge cases (`1,668` lines) | `.raven/diagram-catalog/review2-odin-oracle.log` |
| Differential comparison | `diff -u .raven/diagram-catalog/review2-rust-oracle.log .raven/diagram-catalog/review2-odin-oracle.log` | `1` | Eval: **1,596 / 1,596 lines identical (0 diffs)**; JSON/Serde: **0 blocking diffs** (only 4 pre-existing Low-Finding-4 syntax column/escape diffs + 1 documented `f28` 1-ULP exact IEEE-754 parse difference) | `.raven/diagram-catalog/review2-oracle-diff.log` |

---

## Recheck of Round 1 Blocking Findings

### Finding 1 (`dec_tag` integer variant indices) — **RESOLVED**
- **Code (`odin/diagram_catalog/decode.odin:419-432`)**: Removed the `.Int` and `.Uint` arms from `dec_tag`; non-string tags fall through to `type_error(c, v, "variant identifier")`.
- **Tests (`odin/diagram_catalog/catalog_test.odin:743-764`)**: Added `integer_tags_and_unit_payload_rejected`, covering `{"op":0,"x":1,"y":2}`, `{"op":5}`, `{"op":6}`, and `{"kind":0,"x":0,"y":0}`.
- **Oracle**: `cmd_int_tag_move`, `cmd_int_tag_close`, `cmd_int_tag_oob`, and `handle_int_tag` all match Rust `serde 1.0.230` + `serde_json 1.0.157` identically.

### Finding 2 (Opaque JSON float spelling & Serde diagnostic strings) — **RESOLVED**
- **Code**:
  - `odin/diagram_catalog/jsonout.odin:95-96, 148`: `write_f64` emits `e+` for non-negative scientific exponents (`kk - 1 >= 0 ? "e+" : "e"`), matching `serde_json 1.0.157` (`zmij`).
  - `odin/diagram_catalog/decode.odin:78-83`: `display_f64` delegates to `write_f64`, so float type errors print `-0.0`, `100.0`, `1e+21`, `1.8446744073709552e+19`, `-9.223372036854776e+18`.
  - `odin/diagram_catalog/decode.odin:336, 452, 1063`: updated too-long sequence diagnostics to `", expected fewer elements in array"` and unit-variant map payload diagnostic to `"unit"`.
- **Tests (`odin/diagram_catalog/catalog_test.odin:673-677, 723, 756-779, 837, 840`)**: Updated existing assertions and added `opaque_float_exponent_spelling` (`1e+16`, `1e+21`, `1e+308`, `1e-7`, `123456789012345.0`) plus the `{"fill":{"norm":1}}` unit-payload assertion. `tests.md:22-23` documents the intentional 1-ULP exact IEEE-754 parsing of `0.00009999999999999999` vs default-feature `serde_json`.
- **Oracle**: All 9 Round 1 float/message diffs (`u32_neg_zero`, `u32_1e2`, `u32_u64overflow`, `i64_neg_zero_av`, `i64_under_av`, `fill_map_val`, `seq_av_long`, `size_long`, and `float_extras` `f01..f27`) now match Rust byte-for-byte. Only `f28` (`0.00009999999999999999` vs `0.0001`, explicitly accepted and documented) differs.

### Finding 3 (Broken escape/surrogate tests & stale docs) — **RESOLVED (code/tests); minor doc cleanup left as Low**
- **Tests (`odin/diagram_catalog/catalog_test.odin:605-656`)**: `duplicate_keys_escapes_and_surrogates` now constructs real JSON escapes via `bs := `\` ` and tests:
  - escaped duplicate `"name"` in both orders (`"n\u0061me":1,"name":"Z"` and `"name":1,"n\u0061me":"Z"`),
  - escaped duplicate `"k"` (`"k":"bad","\u006b":"lib"`),
  - valid escaped surrogate pair (`\ud83d\ude00` -> `U+1F600`, genuinely exercising `json.odin:396-426`),
  - leading surrogate followed by non-trailing hex escape (`\ud800\u0041`).
- **Docs (`odin/diagram_catalog/tests.md`, `odin/diagram_catalog/implementation.md`)**: The top status sections accurately separated Round 1 results from the unrun Round 2 test turn and recorded the `0.00009999999999999999` note. Lower sections still retain some stale Round 0 prose (tracked below as Low Finding 2).

---

## Independent Audit Summary (Preserved Guarantees)

- **No duplicated geometry evaluator**: `formula.odin` handles only operator token mapping, guide validation, and handle-reference checks; all geometry evaluation goes through `dg.evaluate_shape` on the real `dg.Shape_Catalog`. `eval_test.odin`, `fault_test.odin`, `client_test.odin`, and `Catalog.lean` are preserved unchanged and all pass.
- **Ownership, lifetimes, and allocator faults**: `clone.odin` deep-copies every field into `cat.region` with zero aliasing; `fault_test.odin` sweeps built-in, live-base override, late diagnostic, syntax diagnostic, and evaluation paths with zero tracked leaks and zero bad frees across all three build modes.
- **Proof correspondence**: `Catalog.lean` covers all obligations in `design.md:65-72` with 0 `sorry`/`admit`/extra axioms.
- **Repo hygiene**: `mise.toml` is untouched; generated artifacts stay under `.raven`.

---

## Rust `flowchart_library.rs` mapping (recorded evidence, not a reviewer verdict)

- `bundled_shapes_load_and_evaluate` in `flowchart_contract_test.odin` checks 11 shapes, at least three unique ports, handles on the six adjustable shapes, positive text rectangle extents through `dg.evaluate_shape` at the default, 40x40 and 300x120 sizes, and the cylinder filled and unfilled stroked paths.
- The rounded-rect inset spans are compared through `dg.resolve_endpoint` at pos 0 and 1 for the four ports at all three sizes against an independently computed radius.
- `bundled_shape_expressions_all_resolve` replaces the Rust unknown-variable panic. The evaluator maps unknown names to zero, so the test walks every guide argument, port, span, direction, handle bound, text rectangle, label slot and path command coordinate and requires an adjustment, guide or built-in name. It also checks that the walker rejects an unknown name.
- `custom_file_can_be_reloaded` merges a renamed rectangle row over the built-in catalog and keeps the base unchanged. Rust writes and reads a temporary file and Odin uses the embedded row bytes because file reads belong to `diagram_watch`.
- The coordinator log shows 42 catalog tests passing including `bundled_shape_expressions_all_resolve`.

---

## Non-Blocking Follow-up Items (Low)

1. **[Low] `display_f64` ignores `write_f64` OOM return (`odin/diagram_catalog/decode.odin:78-83`) & stale header comment (`odin/diagram_catalog/jsonout.odin:3`)**
   - `display_f64` does `_ = write_f64(&buf, f)` rather than checking `!write_f64(&buf, f)` and calling `fail_alloc(c)` like `debug_quote` (`decode.odin:67-71`). Benign under monotonic OOM (since `fail()`'s `mem.alloc_bytes` fails immediately after and overrides to `.Allocation`), but checking the return and calling `fail_alloc(c)` keeps it consistent under non-monotonic/size-limited allocators.
   - `jsonout.odin:3` still says `serde_json (ryu)` while line 95 was updated to `serde_json 1.0.157 (zmij)`.

2. **[Low] Stale lower sections in `odin/diagram_catalog/tests.md` and `odin/diagram_catalog/implementation.md`**
   - When the coordinator updates `tests.md` and `implementation.md` with final verified status, clean up the leftover Round 0 paragraphs that contradict the executed Round 1/2 checks and Round 2 edits:
     - `implementation.md:87-88` still states `too-long arrays report expected N elements in sequence` (now `expected fewer elements in array`).
     - `implementation.md:26-29, 112-113, 133-134` and `tests.md:33, 37-71` still describe the Rust oracle, `client_test.odin`, and `Catalog.lean` as unrun / unbuilt and refer to `ryu-style` floats.

3. **[Low — Carried over from Round 1] Minor syntax-error column/escape wording differences (`odin/diagram_catalog/json.odin:230, 271, 382-413`)**
   - Verified in `.raven/diagram-catalog/review2-oracle-diff.log` (all still reject with `.Syntax`, line 1, no field): `{"k":"x\u12"}`, `{"k":"x\u123g"}`, `{"k":"x\ud800\u0041"}`, and `1e999` column 43 vs 42.

4. **[Low — Carried over from Round 1] Overflow-guard consistency nits (`odin/diagram_catalog/load.odin:343`, `odin/diagram_catalog/ctx.odin:108-110`)**
   - `nh := len(base_headers) + len(headers)` in `load.odin:343` relies on downstream `take_slice` (`.Allocation`) rather than an explicit `.Capacity` pre-check; `scratch_join` in `ctx.odin:108-110` does not call `p_len_overflow`.
