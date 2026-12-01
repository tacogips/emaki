# diagram-08-bundled-flowchart-lib

- **planId**: `diagram-08-bundled-flowchart-lib` · **planPath**: `impl-plans/active/diagram-08-bundled-flowchart-lib.md` · **Wave** 3 · **dependsOn**: `diagram-01-workspace-scaffold`, `diagram-03-core-math-ports`, `diagram-04-shape-model-jsonl`
- **Design**: `design-docs/specs/design-diagram-shapes.md` §2.1, §4, §8.4. Common protocol: `impl-plans/active/diagram-00-index.md`.

## Intent & Context
Author the original, MIT-licensed external-format basic flowchart shape library (`crates/emaki-gpui/assets/shapes/flowchart.shapes.jsonl`) using the exact DrawingML-model `.shapes.jsonl` format (§4), and add a headless validation test suite (`crates/emaki-gpui/tests/flowchart_library.rs`) that parses, validates, and evaluates guides for all 11 shapes without requiring a display.

## Non-goals
- Do NOT copy or convert any data from ECMA-376 `presetShapeDefinitions.xml` or from `nodetto-cloud`. Every definition must be originally authored for emaki under MIT.
- Do not modify `emaki-diagram-core` or `emaki-gpui/src/`.

## File-level changes
1. `crates/emaki-gpui/assets/shapes/flowchart.shapes.jsonl`:
   - Line 1: `{"k":"lib","v":1,"namespace":"flowchart","name":"Basic Flowchart","license":"MIT"}`
   - 11 original emaki-authored `"k": "shape"` records (all with `defaultSize`, `ports` with `id`, `x`, `y`, `dir`, and `span` where appropriate, `textRect`, `styleDefaults`, and `pathLst`):
     1. `flowchart/rect` (rectangle, 4 spanned cardinal ports `n`/`e`/`s`/`w`)
     2. `flowchart/rounded-rect` (`avLst` `adj=16667`, `gdLst` computing `r`, `ir`, `ib`, `tx`, `tr`, `tb`, `ahXY` adjust handle on `r`, `arcTo` corners; note DR-05: set `n`/`s` spans to `r..ir` and `e`/`w` spans to `r..ib` so `pos` stays on the straight outline!)
     3. `flowchart/ellipse` (`arcTo` full oval, 4 ports `n`/`e`/`s`/`w`, inscribed `textRect`)
     4. `flowchart/diamond` (rhombus decision shape, 4 ports at vertices `n`/`e`/`s`/`w`, inset `textRect`)
     5. `flowchart/parallelogram` (`avLst` `adj=20000`, `gdLst` skew offset, `ahXY` adjust handle, 4 ports)
     6. `flowchart/cylinder` (`avLst` `adj=15000` cap height, `ahXY` handle, 2 paths: filled body + unfilled stroked top cap arc (`fill: "none", stroke: true`), 4 ports)
     7. `flowchart/document` (wavy bottom edge via `cubicBezTo`, 4 ports)
     8. `flowchart/hexagon` (`avLst` `adj=20000` bevel, `ahXY` handle, 4 ports)
     9. `flowchart/triangle` (`avLst` `adj=50000` apex X, `ahXY` handle, 3–4 ports)
     10. `flowchart/arrow` (`avLst` `adj1=30000` head width + `adj2=50000` shaft height, 2 `ahXY` handles, 4 ports)
     11. `flowchart/cloud` (multi-lobe cloud outline via `cubicBezTo`, 4 ports, inset `textRect`)
2. `crates/emaki-gpui/tests/flowchart_library.rs`:
   - Loads `include_str!("../assets/shapes/flowchart.shapes.jsonl")` via `emaki_diagram_core::shape::ShapeCatalog::from_jsonl_str`.
   - Verifies all 11 shape IDs exist, every shape has `>= 3` ports with unique IDs, every shape has a `textRect` with `l < r` and `t < b` when evaluated at `defaultSize` (via `emaki_diagram_core::formula::eval_guides`), adjust handles exist on parametric shapes (`rounded-rect`, `parallelogram`, `cylinder`, `hexagon`, `triangle`, `arrow`), and `flowchart/cylinder` exercises multi-path `fill: "norm"` + `fill: "none"`.
   - Tests that modifying a temp copy of the JSONL file (e.g. adding a custom `custom/badge` shape) loads cleanly with the exact same `ShapeCatalog::load_jsonl_str` API.

## Pitfalls
- Every line in `flowchart.shapes.jsonl` must be valid single-line JSON (valid JSONL, no multi-line pretty printing).
- Double-check all guide references in `gdLst`, `ahLst`, `ports`, `textRect`, and `pathLst` only reference built-ins, `avLst`, or earlier `gdLst` names!
- Keep `flowchart/rounded-rect` spans inset by `r` (`r..ir`, `r..ib`) to cleanly satisfy DR-05.

## Acceptance Criteria
1. `mise x -- cargo nextest run -p emaki-gpui --test flowchart_library` exits 0 (no display required).
2. All 11 required shape IDs load without error and evaluate cleanly at `defaultSize` and resized dimensions (e.g. `40x40`, `300x120`).
3. `mise x -- cargo clippy -p emaki-gpui --test flowchart_library -- -D warnings` exits 0.

## Verification
- `mise x -- cargo nextest run -p emaki-gpui --test flowchart_library` → exit 0.
- `mise x -- cargo clippy -p emaki-gpui --test flowchart_library -- -D warnings` → exit 0.

## Progress log
`impl-plans/progress/diagram-08-bundled-flowchart-lib.md`

## Implementation status (2026-12-01)

The original 11-shape library and headless validation tests are implemented. The scoped nextest gate passed on the shared moving tree; the scoped Clippy gate is pending resolution of a lint in sibling-owned `crates/emaki-diagram-core/src/eval.rs`. Review and serial integration remain downstream.

## Amendment 2026-12-01 (blocked-wave-scope-or-contract, round 1)

- **Blocker resolved**: `crates/emaki-diagram-core/src/eval.rs:33` (`clippy::possible_missing_else` from concurrent Wave 2 sibling `diagram-06-eval-hit-routing-svg`).
- **Wave ordering**: `dependsOn` adds `diagram-06-eval-hit-routing-svg` so `shape.rs` and `eval.rs` are complete and verified in Wave 1 before `diagram-08-bundled-flowchart-lib` reruns its verification in Wave 2.
- **Scoped Clippy verification**: scope Clippy to this plan's test target via `--no-deps` so concurrent edits in sibling Wave 2 plan `diagram-07-reducer-oracle` (`crates/emaki-diagram-core/src/reducer.rs`) cannot trigger cross-crate Clippy failures:
  - `mise x -- cargo clippy -p emaki-gpui --test flowchart_library --no-deps -- -D warnings`
  Full workspace Clippy (`mise run verify`) continues to run serially after Wave 2.
