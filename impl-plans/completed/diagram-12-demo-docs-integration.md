# diagram-12-demo-docs-integration

- **planId**: `diagram-12-demo-docs-integration` · **planPath**: `impl-plans/active/diagram-12-demo-docs-integration.md` · **Wave** 6 · **dependsOn**: `diagram-11-gpui-part-input`
- **Design**: `design-docs/specs/design-diagram-shapes.md` §7.3, §8.4, §9. Common protocol: `impl-plans/active/diagram-00-index.md`.

## Intent & Context
Complete public kit re-exports, wire the new `"Diagram"` pane onto the demo `CarouselStripView` in `crates/emaki-gpui/src/app.rs`, document `emaki-diagram-core`, `DiagramCanvasPart`, external `.shapes.jsonl` hot reload, and the host-app 1:1 MCP wiring example in `README.md`, and run all final verification gates (`formal:verify`, `verify`, `EMAKI_REQUIRE_ORACLE=1`, `build`) to confirm zero regressions across the entire workspace.

## Non-goals
- Do NOT implement an MCP server or network protocol (documentation snippet only).
- Do NOT touch `crates/emaki-core/`, `crates/emaki-gpui/src/kit/draw_canvas.rs`, legacy TS (`src/`, `test/`, `examples/`), or any `impl-plans/active/` file.
- Do not push or create git commits.

## File-level changes
1. `crates/emaki-gpui/src/kit/mod.rs`:
   - Add `pub use diagram_canvas::{DiagramCanvasEvent, DiagramCanvasPart, input::DiagramTool};` in alphabetical position.
2. `crates/emaki-gpui/src/app.rs`:
   - Import `DiagramCanvasPart` and `emaki_diagram_core::{command::DiagramCommand, model::DiagramDoc, ...}`.
   - Build a helper `seed_demo_diagram(part: &mut DiagramCanvasPart, cx: &mut Context<DiagramCanvasPart>)` (or build a `DiagramDoc` and call `part.execute_json(...)` / `execute_command(...)`) that populates a small sample flowchart using the internal command API (`apply_ops`): e.g. `flowchart/rounded-rect` ("Start"), `flowchart/parallelogram` ("Read Input"), `flowchart/diamond` ("Valid?"), `flowchart/rect` ("Process"), `flowchart/cylinder` ("Save DB"), `flowchart/ellipse` ("Done"), connected by port-attached orthogonal and straight connectors with labels ("Yes"/"No") and an adjust-handle override (`adj`).
   - Pass repo-relative `PathBuf::from("crates/emaki-gpui/assets/shapes/flowchart.shapes.jsonl")` to `DiagramCanvasPart::with_library_paths` when present on disk (falling back cleanly to the bundled library when run outside repo root) so editing the file hot-reloads live in the demo!
   - Add the pane to `CarouselStripView` with `PaneKind::DiagramCanvas` and `title: "Diagram".into()` without modifying or removing any existing panes (`Code`, `Document`, `Rich`, `Reader`, `Catalog`, `Scans`, `Canvas`, `Stream`).
3. `README.md`:
   - Under `## Native GPUI kit (Rust)`, add `DiagramCanvasPart` to the kit list and add a concise `### Data-driven diagram shapes (emaki-diagram-core)` subsection documenting:
     - External `.shapes.jsonl` shape libraries (DrawingML custom-geometry model, bundled MIT `flowchart.shapes.jsonl`, hot reload).
     - Emaki JSONL scene notation and optional SVG export.
     - Internal command API (`DiagramSession::execute` / `execute_json`) with a short host-app 1:1 MCP wiring example (explicitly stating that emaki does not implement an MCP server itself).
     - Updated oracle family count (18 families including `diagram_formula`, `diagram_camera`, `diagram_port`, `diagram_reducer`) and reference to `design-docs/specs/design-diagram-shapes.md`.

## Existing code to imitate
- `crates/emaki-gpui/src/app.rs:398-408` (adding a canvas pane to `CarouselStripView`).
- `README.md:539-581` (concise Native GPUI kit documentation tone).

## Pitfalls
- Ensure `crates/emaki-gpui/src/app.rs` stays well under 1000 lines.
- Check `EMAKI_REQUIRE_ORACLE=1 mise run test-verbose` output explicitly for ZERO `SKIPPED` lines and `COMPARED ... mismatches=0` on all 4 new families (`diagram_formula`, `diagram_camera`, `diagram_port`, `diagram_reducer`) plus all existing families!
- `proofs/.lake/build` is declared in `artifactRoots` because this final plan runs `mise run formal:verify`.

## Acceptance Criteria
1. `mise run check` and `mise run verify:fast` exit 0.
2. `mise run formal:verify` exits 0 with zero `sorry`/`admit`/`native_decide`/custom `axiom`.
3. `mise run verify` exits 0 (fmt-check, workspace clippy `-D warnings`, all workspace nextest tests).
4. `EMAKI_REQUIRE_ORACLE=1 mise run test-verbose` exits 0 with `COMPARED` and `mismatches=0` for `diagram_formula`, `diagram_camera`, `diagram_port`, `diagram_reducer`, and all existing families, with zero `SKIPPED`.
5. `mise run build` exits 0 (demo binary links with the `"Diagram"` pane on the carousel strip).
6. Every `*.rs` file in `crates/emaki-diagram-core` and `crates/emaki-gpui/src/kit/diagram_canvas` is under 1000 lines.

## Verification
- `mise run check` → exit 0.
- `mise run verify:fast` → exit 0.
- `mise run formal:verify` → exit 0.
- `mise run verify` → exit 0.
- `EMAKI_REQUIRE_ORACLE=1 mise run test-verbose` → exit 0; record the `lean_oracle: COMPARED` lines in the progress log.
- `mise run build` → exit 0.
- `wc -l crates/emaki-diagram-core/src/*.rs crates/emaki-gpui/src/kit/diagram_canvas/*.rs crates/emaki-gpui/src/app.rs` → every file `< 1000`.

## Progress log
`impl-plans/progress/diagram-12-demo-docs-integration.md`
