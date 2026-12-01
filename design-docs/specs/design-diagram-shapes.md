# Design Specification: Data-Driven Diagram & Shape Drawing (`emaki-diagram-core` / `DiagramCanvasPart`)

> **Status.** Draft for implementation (HEAD baseline `a095a928`).
> **Scope.** Native GPUI only (`WASM`/`emaki-wasm` and legacy TypeScript `src/`, `test/`, `examples/` are out of scope and untouched).
> **Non-goals.** No MCP server or network transport (only the internal MCP-ready command API + host-app wiring docs); no Vello/wgpu/Skia renderer; no nodetto JSONL converter binary; no bundling of ECMA-376 copyrighted preset XML files.

---

## 1. Existing Design Baseline & Scope Boundary

Checked against `design-docs/specs/` at HEAD `a095a928`:

- `design-gpui-port.md` defines `DrawCanvasPart` (`emaki-core::canvas::CanvasDoc`) for simple inline sketches (freehand/rect/ellipse/line/arrow) inside rich documents. It is preserved unchanged and **not** overloaded.
- `design-board.md` and `design-space.md` cover legacy TypeScript web boards; out of scope.
- `design-pdf-viewer.md` and `design-carousel-strip.md` establish the workspace's multi-crate pure-core pattern (`emaki-page-core`, `emaki-pdf-gpui`, `CarouselStripView` + `PaneKind`).
- No existing design covers external shape libraries, DrawingML formula evaluation, port-attached connectors, or an MCP-ready diagram command API; therefore this dedicated spec is created as `design-docs/specs/design-diagram-shapes.md`.

---

## 2. Format Decisions & Existing-Spec Evaluation

### 2.1 Shape Definitions: DrawingML Custom-Geometry Model in External JSONL

| Candidate | Decision | Rationale |
| --- | --- | --- |
| Raw SVG `<path>` | Rejected | No parametric guides, adjust handles, connection sites, or text rectangles; non-uniform scaling distorts rounded corners and arrowheads. |
| Hardcoded enum (`nodetto` 41 `shape.geo` kinds) | Rejected | Requires recompilation to add shapes; AI cannot author new shape types externally. |
| Verbatim OOXML XML (`presetShapeDefinitions.xml`) | Rejected as native format | Verbose XML, poor AI authoring/diff ergonomics, and Ecma copyright restrictions on redistributing the XML insert. |
| **DrawingML custom-geometry model encoded as JSONL (`.shapes.jsonl`)** | **Adopted** | Full PowerPoint/LibreOffice preset semantics (`avLst`, `gdLst`, `ahLst`, `cxnLst`, `rect`, `pathLst`) in compact, AI-authorable JSONL; simple shapes may omit guides and use literal coordinates; enables a future external importer for `presetShapeDefinitions.xml`. |

**Emaki extensions added beyond DrawingML**: `id` (namespaced, e.g. `flowchart/rounded-rect`), `version`, `name`, `category`, `defaultSize` (`[w, h]`), `labelSlots` (named text rects, defaulting to `main`), stable string `ports[].id`, `styleDefaults`, and forward-compatible unknown-field preservation.

**ECMA-376 / ISO/IEC 29500 Preset Licensing Position**:
- The ECMA-376 Part 1 electronic insert `presetShapeDefinitions.xml` is copyrighted by Ecma International under the Ecma Copyright Notice and License, which forbids modifying standard files and requires carrying Ecma's non-OSI copyright notice/disclaimer. Microsoft's Open Specification Promise (OSP) grants patent non-assertion for conforming implementations of the specification, not MIT copyright relicensing of Ecma's XML attachments.
- **Policy**: emaki implements the DrawingML custom-geometry data model and formula semantics cleanly from the specification, and bundles **only original, emaki-authored MIT-licensed shape definitions** (`crates/emaki-gpui/assets/shapes/flowchart.shapes.jsonl`). No ECMA XML or converted ECMA preset data is committed to this repository. Host applications may load user-supplied `.shapes.jsonl` files at runtime.

### 2.2 Diagram Documents: Emaki JSONL Scene Notation (Not Nodetto JSONL As-Is)

`nodetto` JSONL repeats full `VisualStyle` on every element, repeats `page` and `"kind":"element"` per line, hardcodes 41 `shape.geo` kinds, and restricts ports to 4 cardinal sides + fraction. Emaki defines its own deterministic, forward-compatible JSONL notation:

- Record discriminator: `"k"` (`"doc"`, `"style"`, `"scene"`, `"el"`, `"conn"`). Unknown `"k"` values are preserved verbatim.
- Reusable `"style"` classes eliminate per-element style repetition; elements and connectors reference `"class"` plus optional sparse `"style"` overrides.
- Elements reference external shape definition IDs (`"shape": "flowchart/diamond"`) plus sparse `"adj"` integer overrides.
- Connectors reference element + definition port IDs (`{"el": "...", "port": "e"}`) or free world points (`{"pt": [x, y]}`), plus an optional normalized fraction `"pos"` (`0..=1`) interpolated along the port's optional `"span"` segment (§4, §5.3) for nodetto-compatible side-fraction pinning.
- **SVG is export-only** (`export_svg` query), never the internal model.

### 2.3 Lossless Mapping Table from Nodetto Fields

A nodetto converter is out of scope, but every rendering-relevant nodetto field maps losslessly to emaki's notation:

| Nodetto source (`@nodetto/ir`) | Emaki JSONL representation | Notes |
| --- | --- | --- |
| `Document.{schemaVersion,id,title}` | `doc.{v,id,title}` | `v: 1`; `libraries` lists referenced shape library namespaces. |
| `Page.{id,name,kind,order,connectorRouting}` | `scene.{id,name,kind,order,routing}` | Single-scene docs default to `id: "main"` and omit `"s"` on records targeting `"main"`. |
| `Element.id`, `Element.page`, `Element.index` | `el.id` / `conn.id`, optional `s` (scene id), `z` (fractional index) | `z` is a lexicographic string; paint order sorts by `(z, id)` ascending, hit test reverse. |
| `shape.geo` (all 41 `GEO_KINDS`: `rect`, `ellipse`, `diamond`, `triangle`, `hexagon`, `parallelogram`, `cylinder`, `star`, `trapezoid`, `pentagon`, `octagon`, `cross`, `arrow`, `chevron`, `cloud`, `callout`, `note`, `cube`, `document`, `manual-input`, `delay`, `predefined-process`, `internal-storage`, `off-page`, `card`, `tape`, `stored-data`, `display`, `loop-limit`, `collate`, `sort`, `summing-junction`, `or`, `multi-document`, `direct-data`, `sequential-data`, `double-arrow`, `right-triangle`, `person`, `package`, `actor`) | `el.shape` (`"flowchart/<kind>"` or `"nodetto/<kind>"`) | 11 core flowchart shapes ship in bundled `flowchart.shapes.jsonl`; all remaining kinds are representable via external `.shapes.jsonl` definitions without engine changes. |
| `shape.geo.semantic.label` / `node.generic.semantic.label` | `el.labels.main` (`node.generic` uses `shape: "flowchart/rect"`) | Named multi-slot labels supported via `el.labels.<slot>`. |
| `Visual.{x,y,width,height}` | `el.{x,y,w,h}` | World units (rounded to `0.01` on save). |
| `Visual.rotation` (clockwise degrees about center) | `el.rot` (degrees; omitted when `0`) | Internal math converts to 60000ths of a degree (`rot * 60000`). |
| `Visual.{flipX,flipY}` | `el.{flipX,flipY}` (omitted when `false`) | Mirrors outline and ports about center **before** rotation; labels are never mirrored. |
| `Visual.{hidden,locked,layerName,labelBounds,textResize,textPadding}` | `el.{hidden,locked,name,labelBounds,textResize,textPadding}` | Optional fields; `hidden` omits from render/hit-test; `locked` prevents UI drag. |
| `edge.generic.semantic.{from,to}` | `conn.from.el`, `conn.to.el` | Attached endpoints; validated against existing element IDs. |
| `edge.generic.semantic.{fromPoint,toPoint}` | `conn.from.pt: [x,y]`, `conn.to.pt: [x,y]` | Free world-space endpoints (mutually exclusive with `el`/`port`). |
| `edge.generic.semantic.{fromPort,toPort}` (`top\|right\|bottom\|left`) | `conn.from.port`, `conn.to.port` | Maps to definition port IDs (`n`/`e`/`s`/`w` or literal `top`/`right`/`bottom`/`left`). |
| `edge.generic.semantic.{fromPortPosition,toPortPosition}` (`0..1`) | `conn.from.pos`, `conn.to.pos` (`0..=1`) | Fixed-point interpolation (`POS_SCALE = 10_000`) along the port's optional `span: {x1,y1,x2,y2}` segment (§4, §5.3) before `transformPort`; omitted uses exact `cxnLst` `(x, y)` point. Setting `pos` on a port without `span` is an op-level validation error. |
| `edge.generic.semantic.{routing,routingAxis,routingBend,routingLane,routingAvoidObstacles,routingWaypoints}` | `conn.{routing,axis,bend,lane,avoid,waypoints}` | `routing`: `straight\|orthogonal\|manual`; `waypoints`: `[[u, v], ...]` in endpoint-centre basis. |
| `edge.generic.semantic.arrowheads.{start,end}` (all 10 kinds) | `conn.heads.{start,end}` | `none\|arrow\|triangle\|dot\|open\|diamond\|diamond-open\|circle\|bar\|crow-foot`. |
| `edge.generic.semantic.{label,labelPosition,labelOffsetX,labelOffsetY}` | `conn.{label,labelPos,labelOffset:[dx,dy]}` | `labelPos` in `0..=1` along routed polyline. |
| `VisualStyle` (fill, stroke, strokeWidth, strokeCap, strokeJoin, strokeMiterLimit, strokeDashArray, strokeDashOffset, dash, cornerRadius, opacity, color, fontSize, fontFamily, fontWeight, fontStyle, lineHeight, letterSpacing, textAlign, textDecoration, verticalAlign) | `style` class + `el.style` / `conn.style` overrides | Rendered directly in GPUI and SVG export. |
| Advanced `VisualStyle` (`fillGradient`, `strokeGradient`, `strokeAlign`, `strokeSides`, `cornerRadii`, `lineJumps`, `blendMode`, `effects`/`shadow`, `fontVariations`, `fontFeatures`) | Typed optional fields or preserved `extra` map on `style` | Losslessly round-tripped in JSONL (v1 GPUI paints solid `fill`/`stroke` fallbacks). |
| `unknownRecords` & `extensions` on any record | `doc.unknown_records` & `extra: BTreeMap<String, Value>` on every struct | Lossless forward-compatible round-trip with deterministic key ordering. |

---

## 3. Crate Architecture & Dependency Boundaries

Following the `emaki-page-core` precedent in `design-pdf-viewer.md`:

```text
proofs/Emaki/
├── DiagramFormula.lean   # DrawingML 17-op integer guide evaluator + proofs
├── DiagramCamera.lean    # World<->screen, zoom-about-point, fitToBounds + proofs
├── DiagramPort.lean      # Port transform under flip-before-rotate + proofs
└── DiagramReducer.lean   # Doc invariants, cascade/detach delete, atomic batch, undo/redo + proofs
proofs/Main.lean          # New oracle subcommands: diagram_formula, diagram_camera, diagram_port, diagram_reducer

crates/
├── emaki-core/           # UNCHANGED; stays zero third-party deps (`mise run check` < 1s)
├── emaki-diagram-core/   # Pure headless diagram engine (depends ONLY on emaki-core + existing workspace serde/serde_json)
│   ├── src/
│   │   ├── lib.rs
│   │   ├── formula.rs    # Port of DiagramFormula.lean (17 ops, built-ins, fixed-point trig)
│   │   ├── camera.rs     # Port of DiagramCamera.lean (zoom_at, fit_to_bounds, transforms)
│   │   ├── port.rs       # Port of DiagramPort.lean (flip + rotate port pos & dir)
│   │   ├── shape.rs      # ShapeDef, ShapeCatalog, JSONL shape-library loader/validator
│   │   ├── eval.rs       # Path evaluation, curve flattening, adjust-handle forward/inverse
│   │   ├── model.rs      # DiagramDoc, Scene, StyleClass, Element, Connector, VisualStyle, extra preservation
│   │   ├── jsonl.rs      # Deterministic JSONL reader & canonical serializer (stable keys, rounding)
│   │   ├── spatial.rs    # Uniform-grid spatial index (256 world-unit cells) & AABB culling
│   │   ├── hit_test.rs   # Real-outline polygon/stroke hit testing + connector hit testing
│   │   ├── routing.rs    # Straight, orthogonal (axis/bend/lane/obstacle-avoid), manual routing + arrowheads
│   │   ├── reducer.rs    # Port of DiagramReducer.lean (atomic batch, cascade/detach, undo/redo, id prefix)
│   │   ├── command.rs    # Typed DiagramCommand / CommandResponse / CommandError + JSON wire & scene outline
│   │   └── svg.rs        # Deterministic standalone SVG export
│   └── tests/
│       └── lean_oracle.rs # 4 new oracle families (diagram_formula, diagram_camera, diagram_port, diagram_reducer)
└── emaki-gpui/
    ├── assets/shapes/flowchart.shapes.jsonl  # Bundled external-format MIT shape library (11 shapes)
    └── src/kit/diagram_canvas/               # New GPUI kit part (DrawCanvasPart untouched)
        ├── mod.rs        # DiagramCanvasPart entity, DiagramCanvasEvent, public API
        ├── render.rs     # GPUI canvas painting (paths, grid, connectors, labels, handles, marquee)
        ├── input.rs      # Pure gesture state machine + GPUI mouse/wheel/pinch/key handlers
        └── watcher.rs    # Std-only timer-polled external .shapes.jsonl hot-reload watcher
```

**Dependency & Hygiene Rules**:
- **Zero new third-party crates**: `emaki-diagram-core` reuses `serde = { version = "=1.0.229", features = ["derive"] }` and `serde_json = "=1.0.154"` already pinned in root `[workspace.dependencies]` and listed in `THIRD_PARTY_NOTICES.md` (update notice section title to note diagram engine use).
- `emaki-diagram-core` joins `[workspace] members` (not `default-members`, keeping `mise run check` sub-second) and inherits `version/edition/rust-version/license/repository` and `[lints] workspace = true` (`clippy::all = deny`, `unsafe_code = deny`).
- Every `*.rs` file stays strictly under 1000 lines.
- `emaki-gpui` adds `emaki-diagram-core.workspace = true`, exports `DiagramCanvasPart` and `DiagramCanvasEvent` from `emaki_gpui::kit`, adds `PaneKind::DiagramCanvas` to `carousel_strip.rs`, and adds the `"Diagram"` pane to `crates/emaki-gpui/src/app.rs`.

---

## 4. External Shape-Library JSONL Format (`.shapes.jsonl`)

Each non-empty line in a `.shapes.jsonl` file is one JSON record:

1. **Optional library header** (`"k": "lib"`):
   ```json
   {"k":"lib","v":1,"namespace":"flowchart","name":"Basic Flowchart","license":"MIT"}
   ```
2. **Shape definition** (`"k": "shape"`):
   ```json
   {
     "k": "shape",
     "v": 1,
     "id": "flowchart/rounded-rect",
     "name": "Rounded Rectangle",
     "category": "flowchart",
     "defaultSize": [160, 80],
     "avLst": [{"name": "adj", "val": 16667}],
     "gdLst": [
       {"name": "a", "op": "pin", "args": [0, "adj", 50000]},
       {"name": "r", "op": "*/", "args": ["ss", "a", 100000]},
       {"name": "ir", "op": "+-", "args": ["w", 0, "r"]},
       {"name": "ib", "op": "+-", "args": ["h", 0, "r"]},
       {"name": "tx", "op": "+/", "args": ["r", 0, 2]},
       {"name": "tr", "op": "+-", "args": ["w", 0, "tx"]},
       {"name": "tb", "op": "+-", "args": ["h", 0, "tx"]}
     ],
     "ahLst": [{"kind": "xy", "gdRefX": "adj", "x": "r", "y": 0, "minX": 0, "maxX": 50000}],
     "ports": [
       {"id": "n", "x": "hc", "y": 0, "dir": 16200000, "span": {"x1": 0, "y1": 0, "x2": "w", "y2": 0}},
       {"id": "e", "x": "w", "y": "vc", "dir": 0, "span": {"x1": "w", "y1": 0, "x2": "w", "y2": "h"}},
       {"id": "s", "x": "hc", "y": "h", "dir": 5400000, "span": {"x1": 0, "y1": "h", "x2": "w", "y2": "h"}},
       {"id": "w", "x": 0, "y": "vc", "dir": 10800000, "span": {"x1": 0, "y1": 0, "x2": 0, "y2": "h"}}
     ],
     "textRect": {"l": "tx", "t": "tx", "r": "tr", "b": "tb"},
     "labelSlots": [{"id": "main", "rect": {"l": "tx", "t": "tx", "r": "tr", "b": "tb"}}],
     "styleDefaults": {"fill": "#2e3440", "stroke": "#88c0d0", "strokeWidth": 1.5, "color": "#eceff4"},
     "pathLst": [
       {
         "fill": "norm",
         "stroke": true,
         "cmds": [
           {"op": "moveTo", "x": "r", "y": 0},
           {"op": "lnTo", "x": "ir", "y": 0},
           {"op": "arcTo", "wR": "r", "hR": "r", "stAng": 16200000, "swAng": 5400000},
           {"op": "lnTo", "x": "w", "y": "ib"},
           {"op": "arcTo", "wR": "r", "hR": "r", "stAng": 0, "swAng": 5400000},
           {"op": "lnTo", "x": "r", "y": "h"},
           {"op": "arcTo", "wR": "r", "hR": "r", "stAng": 5400000, "swAng": 5400000},
           {"op": "lnTo", "x": 0, "y": "r"},
           {"op": "arcTo", "wR": "r", "hR": "r", "stAng": 10800000, "swAng": 5400000},
           {"op": "close"}
         ]
       }
     ]
   }
   ```

**Coordinate & authoring rules**:
- **Guide-space coordinates**: When a `pathLst` entry omits `w`/`h`, all numeric/guide coordinates are in fixed-point shape units (`COORD_SCALE = 100`, i.e., `100` = `1.0` world unit; `w` and `h` equal `round(el.w * 100)` and `round(el.h * 100)`).
- **Simple literal shapes**: When a `pathLst` entry specifies integer `w` and `h` (e.g. `"w": 100, "h": 100`), coordinates are scaled by `(el.w / path.w, el.h / path.h)`, so AI/authors can write simple shapes with literal numbers and omit `avLst`/`gdLst`/`ahLst` entirely.
- **Path commands**: `moveTo {x, y}`, `lnTo {x, y}`, `arcTo {wR, hR, stAng, swAng}` (DrawingML semantics: angles in 60000ths of a degree clockwise from +X, arc begins at current point on the ellipse), `quadBezTo {cx, cy, x, y}`, `cubicBezTo {c1x, c1y, c2x, c2y, x, y}`, `close`.
- **Per-path fill/stroke**: `fill`: `"norm"` (default) | `"none"` | `"lighten"` | `"lightenLess"` | `"darken"` | `"darkenLess"`; `stroke`: `bool` (default `true`).
- **Ports & optional `span` segment**: Each entry in `ports` has `{id, x, y, dir?}` (DrawingML `cxnLst` point-port semantics) plus an optional `"span": {"x1", "y1", "x2", "y2"}` segment (guide refs or numeric literals in the same coordinate space as `x, y`). When a connector omits `pos`, attachment resolves at `(x, y)`; when `pos` (`0.0..=1.0`, quantized to `posFp ∈ 0..=10_000`) is provided, attachment resolves via `lerpSpan(x1, y1, x2, y2, posFp)` before `transformPort` (§5.3). Supplying `pos` for a port without `span` is rejected by op-level validation (`code: "invalid_port"`).
- **Validation on load**: rejects duplicate shape IDs within a file, duplicate port IDs within a shape, empty `pathLst`, invalid formula op names, or forward/unknown guide references (with file line number and field name). On hot-reload error, the catalog retains the previous valid library and emits a structured reload-error event.
- **Missing shape / port fallback on open or hot-reload**: because global `DocState.Wf` is independent of the mutable `Catalog` (§5.4), opening a document with an unloaded shape ID or hot-reloading a shape that removes a referenced port **never** invalidates `DocState.Wf` or undo/redo history, and unrelated edits (`move_elements`, `undo`, `redo`, etc.) continue normally. Missing shapes render as a dashed fallback rectangle (`w × h`) with the shape ID label while preserving all element fields verbatim on save; connectors whose port disappeared render anchored to the element center `(ex + w/2, ey + h/2)` with a non-fatal warning, and `delete_elements` in `detach` mode falls back to that same element center via `transformPort_center_fixed` (§5.4). Op-level validation strictly enforces catalog shape/port/span validity for `add_element`, `add_connector`, `update_connector`, and shape-changing `update_element`.

**Bundled basic flowchart library (`crates/emaki-gpui/assets/shapes/flowchart.shapes.jsonl`)**:
Original MIT-licensed definitions for 11 shapes: `flowchart/rect`, `flowchart/rounded-rect`, `flowchart/ellipse`, `flowchart/diamond`, `flowchart/parallelogram`, `flowchart/cylinder`, `flowchart/document`, `flowchart/hexagon`, `flowchart/triangle`, `flowchart/arrow`, `flowchart/cloud`.

---

## 5. Lean 4 Specifications & Formal Verification Boundary

All four Lean modules live under `proofs/Emaki/`, are imported by `proofs/Emaki.lean`, and must pass `mise run formal:verify` with **zero `sorry`, `admit`, `native_decide`, or custom `axiom`**.

### 5.1 `Emaki.DiagramFormula` (Oracle family: `diagram_formula`)

- **Fixed-point conventions**: `ANGLE_UNIT = 60_000` (1° = 60,000; 90° = `5_400_000`; 360° = `21_600_000`); `TRIG_SCALE = 1_000_000`.
- **All 17 DrawingML operators** (total integer arithmetic, truncation toward zero via `Int.tdiv` / Rust `i128` `/`, div-by-zero returns `0`):
  - `mulDiv (*/)` = `tdiv (x * y) z`
  - `addSub (+-)` = `(x + y) - z`
  - `addDiv (+/)` = `tdiv (x + y) z`
  - `ifElse (?:)` = `if x > 0 then y else z`
  - `abs` = `|x|`
  - `min`, `max`, `val`
  - `pin x y z` = `if y < x then x else if y > z then z else y`
  - `sqrt x` = `if x ≤ 0 then 0 else isqrt x.toNat` (exact integer floor square root)
  - `mod x y z` = `isqrt (x*x + y*y + z*z).toNat`
  - `sin x y` = `tdiv (x * sinFixed y) 1_000_000`, `cos x y` = `tdiv (x * cosFixed y) 1_000_000`, `tan x y` = `let c := cosFixed y; if c = 0 then 0 else tdiv (x * sinFixed y) c`
  - `at2 x y` = integer octant-reduced 65-entry interpolated `atan2` table in `[-10_800_000, 10_800_000]`
  - `cat2 x y z` = `let r := isqrt (y*y + z*z).toNat; if r = 0 then x else tdiv (x * y) r`
  - `sat2 x y z` = `let r := isqrt (y*y + z*z).toNat; if r = 0 then 0 else tdiv (x * z) r`
  - `sinFixed`: 91-entry integer sine table (`0°..90°` scaled by `1_000_000`) with exact integer linear interpolation and quadrant folding; `cosFixed a = sinFixed (a + 5_400_000)`.
- **Built-in variables**: `l, t, r, b, w, h, hc, vc, ss, ls, ssd2..ssd32, wd2..wd32, hd2..hd32, cd2, cd4, cd8, 3cd4, 3cd8, 5cd8, 7cd8`.
- **Sequential dependency order**: environment starts with built-ins, then `avLst` (with instance `adj` overrides), then folds `gdLst` strictly left-to-right so each guide sees only prior names (acyclic by construction).
- **Proved theorems** (using kernel `decide` / `omega` on the 91-entry table, never `native_decide`):
  - `cat2_zero_radius`, `sat2_zero_radius`: when `isqrt (y*y + z*z).toNat = 0`, `cat2 x y z = x` and `sat2 x y z = 0` (authoritative zero-radius contract for both Lean and Rust).
  - `sinFixed_bounds`: `-1_000_000 ≤ sinFixed a ∧ sinFixed a ≤ 1_000_000`
  - `sinFixed_period`: `sinFixed (a + 21_600_000) = sinFixed a`
  - `sinFixed_cardinals`: exact values at `0°, 90°, 180°, 270°`
  - `pin_clamped`: `lo ≤ hi → lo ≤ evalPin lo v hi ∧ evalPin lo v hi ≤ hi`
  - `evalGuides_dep_order`, `evalGuides_lookup_preserved`: evaluating `gdLst` is deterministic, total, and independent of any later guide definitions (`evalGuides (gs1 ++ gs2)` composes sequentially and preserves earlier bindings when later guide names are distinct).

### 5.2 `Emaki.DiagramCamera` (Oracle family: `diagram_camera`)

- **Model**: `Camera { panX : Int, panY : Int, zoom : Nat }` with `COORD_SCALE = 100`, `ZOOM_SCALE = 10_000`, `MIN_ZOOM = 500` (`0.05x`), `MAX_ZOOM = 160_000` (`16.0x`), `Wf := MIN_ZOOM ≤ zoom ∧ zoom ≤ MAX_ZOOM`.
- **Operations**:
  - `worldToScreen c p = (tdiv ((p.x - c.panX) * c.zoom) 10_000, tdiv ((p.y - c.panY) * c.zoom) 10_000)`
  - `screenToWorld c s = (tdiv (s.x * 10_000) c.zoom + c.panX, tdiv (s.y * 10_000) c.zoom + c.panY)`
  - `zoomAt c s z = let z' := clampZoom z; let w := screenToWorld c s; { panX := w.x - tdiv (s.x * 10_000) z', panY := w.y - tdiv (s.y * 10_000) z', zoom := z' }`
  - `fitToBounds bbox vw vh margin` -> clamped `Camera` centering `bbox` inside `(vw, vh)`.
- **Proved theorems**:
  - `clampZoom_wf`, `zoomAt_wf`, `fitToBounds_wf`
  - `zoomAt_fixes_anchor`: `screenToWorld (zoomAt c s z) s = screenToWorld c s` (**exact equality in fixed-point integer arithmetic**).
  - `worldToScreen_screenToWorld_bound`: for `c.Wf`, `|worldToScreen c (screenToWorld c s) - s| ≤ (c.zoom + 9_999) / 10_000` on each axis (`≤ 1` fixed-point unit for `zoom ≤ 1.0x`, `≤ 16` = `0.16 px` at max zoom `16.0x`).

### 5.3 `Emaki.DiagramPort` (Oracle family: `diagram_port`)

- **Model**:
  - **Optional span interpolation (`POS_SCALE = 10_000`)**: when a connector specifies `posFp : Nat` (`0 ≤ posFp ≤ 10_000`) on a port with `span = (x1, y1, x2, y2)`, the local port point before transform is:
    `lerpSpan x1 y1 x2 y2 posFp = (x1 + tdiv ((x2 - x1) * Int.ofNat posFp) 10_000, y1 + tdiv ((y2 - y1) * Int.ofNat posFp) 10_000)`.
    When `pos` is omitted, the local port point is the port's `(x, y)` directly.
  - **Local flip step (`flipLocal`, before rotation)**: given `(w, h, flipX, flipY)` and local port `(lx, ly)` with `cx = tdiv w 2`, `cy = tdiv h 2`:
    `flipLocal w h flipX flipY lx ly = (if flipX then 2 * cx - lx else lx, if flipY then 2 * cy - ly else ly)` (equivalently center-relative `dx1 = if flipX then -(lx - cx) else lx - cx`, `dy1 = if flipY then -(ly - cy) else ly - cy`).
  - **World transform (`transformPort`)**: given element `(ex, ey, w, h, rot, flipX, flipY)` and local port `(lx, ly, dir)` (all fixed-point, `rot` and `dir` in 60000ths of a degree):
    1. Apply `flipLocal w h flipX flipY lx ly` to obtain `(lx1, ly1)`, then center-relative `(dx1, dy1) = (lx1 - cx, ly1 - cy)` (flip before rotate).
    2. Clockwise rotate (+Y down): `dx2 = tdiv (dx1 * cosFixed rot - dy1 * sinFixed rot) 1_000_000`, `dy2 = tdiv (dx1 * sinFixed rot + dy1 * cosFixed rot) 1_000_000`
    3. World position: `(ex + cx + dx2, ey + cy + dy2)`
    4. Outgoing normal `transformDir dir rot flipX flipY` normalized to `[0, 21_600_000)`.
- **Flip-involution & rotation proof boundary**:
  - **Flip involution is stated and proved on `flipLocal` alone (local coordinates before rotation)**, not on the full fixed-point `transformPort`. Applying the full flip-then-rotate `transformPort` twice is **not** involutive at non-cardinal angles because fixed-point rotation truncates via `Int.tdiv _ 1_000_000` (e.g., at `rot = 45°` = `2_700_000`, center-relative `(1, 0)` rotates to `(0, 0)`).
  - **Rotation properties are stated only at exact multiples of 90° (`0°, 90°, 180°, 270°`, plus `360°` periodicity) or with explicit fixed-point rounding-error bounds**: at exact 90° multiples, `sinFixed`/`cosFixed ∈ {-1_000_000, 0, 1_000_000}` so `Int.tdiv _ 1_000_000` introduces zero truncation error; at arbitrary angles, each rotated axis `dx2, dy2` truncates strictly less than `1` fixed-point unit (`|dx2 * 1_000_000 - (dx1 * cosFixed rot - dy1 * sinFixed rot)| < 1_000_000`, and analogously for `dy2`). Arbitrary-angle Rust parity is verified by the `diagram_port` oracle suite.
- **Proved theorems**:
  - `lerpSpan_zero`: `lerpSpan x1 y1 x2 y2 0 = (x1, y1)`
  - `lerpSpan_one`: `lerpSpan x1 y1 x2 y2 10_000 = (x2, y2)`
  - `lerpSpan_bounds`: for `posFp ≤ 10_000`, `min x1 x2 ≤ (lerpSpan x1 y1 x2 y2 posFp).1 ≤ max x1 x2` and `min y1 y2 ≤ (lerpSpan x1 y1 x2 y2 posFp).2 ≤ max y1 y2`.
  - `flipLocal_flipX_involutive`, `flipLocal_flipY_involutive`: applying `flipLocal` twice along X (or Y) returns `(lx, ly)` exactly (local flip step before rotation).
  - `transformPort_identity`: at `(rot=0, flipX=false, flipY=false)`, result equals `(ex + lx, ey + ly)` (exact).
  - `transformPort_center_fixed`: `(tdiv w 2, tdiv h 2)` maps to `(ex + tdiv w 2, ey + tdiv h 2)` for all `rot, flipX, flipY`.
  - `transformPort_rot360`: `rot + 21_600_000` gives identical position to `rot`.
  - `transformPort_cardinal_isometry`: rotations by exact multiples of `90°` (`0°, 90°, 180°, 270°`, and via `transformPort_rot360` all `k * 90°`) preserve squared distance from center `(ex + tdiv w 2, ey + tdiv h 2)` exactly.
  - `transformPort_rot_trunc_bound`: for any `rot`, each rotated axis stays within strictly `< 1_000_000` (`< 1` fixed-point unit = `0.01` world unit) of the exact unrounded scaled rotation product.
  - `transformDir_in_range`: `0 ≤ transformDir ... < 21_600_000`.

### 5.4 `Emaki.DiagramReducer` (Oracle family: `diagram_reducer`)

- **Model**: `Snapshot` (`elements`, `connectors`, `styles`), `DocState` (`current`, `undo`, `redo`), `DeleteMode` (`cascade | detach`), external `Catalog` (maps `ShapeId` to port definitions `{ id, x, y, span? }`), `Op` (add/update/delete element, add/update/delete connector, upsert/delete style), `applyBatch`, `undo`, `redo`.
- **Global Well-Formedness (`DocState.Wf` — strictly Catalog-independent)**:
  1. Unique element IDs (`Nodup`).
  2. Unique connector IDs (`Nodup`).
  3. Disjoint element and connector ID namespaces.
  4. Every attached connector endpoint references an existing element ID (`∃ el ∈ elements, el.id = elId`).
  5. Every snapshot in `undo` and `redo` satisfies 1–4.
- **Op-Level Catalog Preconditions** (checked against the supplied `Catalog` only for touched records, never part of global `DocState.Wf`):
  - `add_element`: target `shape` must exist in `Catalog`.
  - `add_connector` / `update_connector`: every newly created or modified attached endpoint `(elId, portId, posFp?)` must reference an existing element whose `shape` exists in `Catalog`, whose `portId` exists on that shape, and (if `posFp` is present) where `posFp ≤ 10_000` and that port declares a `span`.
  - `update_element` when changing `shape`: the new `shape` must exist in `Catalog`, and every existing connector attached to that element must have a valid `portId` (and `span`, if `posFp` is set) on the new shape; otherwise the op fails (`code: "invalid_port"`).
  - Unrelated ops (`move_elements`, `update_element` without shape change, `delete_elements`, `undo`, `redo`, etc.) do **not** re-check untouched ports against `Catalog`, so hot-reloading a shape library outside the reducer never invalidates `DocState.Wf` or blocks subsequent edits or history traversal.
- **`DeleteMode.detach` Fallback Semantics** (identical in Lean and Rust):
  - When `deleteElement` runs in `detach` mode, each connector endpoint attached to the deleted element becomes `free (wx, wy)`:
    - If the element's `shape` and endpoint's `portId` exist in `Catalog`, compute local `(lx, ly)` (via `lerpSpan` if `posFp` is set and `span` exists, else `(port.x, port.y)`) and apply `DiagramPort.transformPort`.
    - If the element's `shape` or `portId` is missing from `Catalog` (e.g. after a hot-reload removal or loading a doc with an unloaded library), fall back to `DiagramPort.transformPort` of the local center `(w / 2, h / 2)` — which equals `(ex + w / 2, ey + h / 2)` by `transformPort_center_fixed`.
- **Proved theorems** (all `DocState.Wf` theorems hold for **any** `Catalog` without assuming existing stored ports exist in `Catalog`):
  - `applyOp_preserves_wf` (covers all ops including `deleteElement` under both `cascade` and `detach` with center fallback).
  - `applyOp_valid_touched_ports`: when `add_connector` or `update_connector` succeeds under `catalog`, its attached endpoints satisfy the `Catalog` port/span precondition.
  - `applyBatch_preserves_wf` and `applyBatch_atomic_on_error` (failing op yields `Except.error` with original state untouched).
  - `applyBatch_one_undo_step` (non-empty batch pushes exactly one undo snapshot and clears `redo`).
  - `undo_preserves_wf`, `redo_preserves_wf` (Catalog-independent).
  - `redo_undo_inverse`: `doc.undo ≠ [] → redo (undo doc) = doc`.
  - `undo_redo_inverse`: `doc.redo ≠ [] → undo (redo doc) = doc`.

### 5.5 Proved vs Oracle-Compared vs Tested-Only Matrix

| Behavior | Proved in Lean 4 | Oracle-Compared (`EMAKI_REQUIRE_ORACLE=1`) | Tested-Only (Rust unit/integration) |
| --- | --- | --- | --- |
| DrawingML 17 guide operators (incl. zero-radius `cat2 = x, sat2 = 0`), dep order, `pin` clamp, fixed-point trig bounds/period | Yes (`DiagramFormula.lean`) | Yes (`diagram_formula`, ≥200 cases) | — |
| Camera transforms, zoom clamp, exact `zoomAt` anchor invariance, `fitToBounds` wf, round-trip bound | Yes (`DiagramCamera.lean`) | Yes (`diagram_camera`, ≥200 cases) | — |
| Port `lerpSpan`, local `flipLocal` involution (before rotation), exact 90°-multiple rotation isometry & general `Int.tdiv` rounding bound, direction range | Yes (`DiagramPort.lean`; flip involution on local flip step only, rotation exact at 90° multiples or bounded) | Yes (`diagram_port`, ≥200 cases incl. non-cardinal angles) | — |
| Command reducer invariants (Catalog-independent `DocState.Wf`: unique/disjoint IDs, existing element refs; op-level port/span validation; cascade & detach with center fallback; batch atomicity; undo/redo inverse) | Yes (`DiagramReducer.lean`) | Yes (`diagram_reducer`, ≥200 cases) | — |
| Curve flattening (`arcTo`/`quadBezTo`/`cubicBezTo`) & real-outline hit testing | No | No | Yes (`emaki-diagram-core`) |
| Spatial hash index culling & marquee equivalence vs brute force | No | No | Yes (`emaki-diagram-core`) |
| Straight/orthogonal/manual connector routing & arrowheads | No | No | Yes (`emaki-diagram-core`) |
| Adjust-handle inverse drag mapping | No | No | Yes (`emaki-diagram-core`) |
| JSONL parse, deterministic serialization, rounding, unknown-field/record round-trip, ID prefix lookup | No | No | Yes (`emaki-diagram-core`) |
| SVG export formatting & determinism | No | No | Yes (`emaki-diagram-core`) |
| File hot-reload watcher, malformed-file retention, stale-port/missing-shape fallback rendering & warning events | No | No | Yes (`emaki-gpui`, headless) |
| GPUI gesture state machine & command dispatch | No | No | Yes (`emaki-gpui`, headless, no display) |
| Metal/Linux/Windows visual rendering | No | No | Manual demo check (`mise run run`) |

---

## 6. Pure Engine Algorithms (`emaki-diagram-core`)

### 6.1 Deterministic JSONL Serialization (`jsonl.rs`)
- Line 1: `doc` record.
- Following lines in stable order: `style` (by `id`), `scene` (by `(order, id)`), `el` (by `(scene, z, id)`), `conn` (by `(scene, z, id)`), preserved unknown records (by `(k, canonical_json)`).
- Key order: canonical field order per record type, followed by unknown `extra` keys in UTF-8 lexicographical order (`BTreeMap`).
- Numeric rounding: coordinates/sizes/angles/offsets rounded to `0.01` (`-0.0 -> 0`, strip trailing `.0`/`.00`); normalized fractions (`pos`, `bend`, `labelPos`, `opacity`) rounded to `0.0001`. Default values omitted (`rot == 0`, `flipX/flipY == false`, empty `adj`/`labels`/`style`).

### 6.2 Real-Outline Hit Testing (`eval.rs`, `hit_test.rs`)
- Transform query `world_pt` by inverse element transform (unrotate around center, then unflip).
- Fast-reject against element's local bbox padded by `max(stroke_width / 2, HIT_SLOP / zoom)` (`HIT_SLOP = 6.0` screen px).
- Flatten curves (`quadBezTo`, `cubicBezTo`, `arcTo`) into polylines with deterministic step counts (e.g. 16 segments per bezier / per 90° arc).
- Filled paths (`fill != none`): even-odd point-in-polygon test on flattened closed contours.
- Stroked paths and connectors: minimum point-to-segment distance ≤ `max(stroke_width / 2, HIT_SLOP / zoom)`.
- Scans spatial-index candidates in reverse `(z, id)` order; skips `hidden` elements.

### 6.3 Spatial Index (`spatial.rs`)
- Uniform grid hash (`CELL_SIZE = 256.0` world units) mapping `(cx: i32, cy: i32) -> SmallBucket / Vec<Id>`.
- Each element inserts its conservative world AABB (bounding box of the 4 transformed corners + stroke half-width); each connector inserts the AABB of its routed polyline.
- `query_rect(world_rect)` collects deduplicated IDs from overlapped cells, filtered by exact AABB intersection and returned in paint `(z, id)` order. Used for both viewport culling and marquee selection.

### 6.4 Connector Routing (`routing.rs`)
- **Endpoint resolution**: Attached endpoints resolve their local point via `lerpSpan` (when `pos` is present and the port defines `span`) or `(port.x, port.y)` (when `pos` is omitted), then map to world coordinates and outgoing normal via `DiagramPort.transformPort` (§5.3); if a hot reload removed the shape or port, falls back to the element center `(ex + w/2, ey + h/2)`. Free endpoints use `[x, y]` directly.
- **Straight**: `[start, end]`.
- **Orthogonal**: exits each attached port along its transformed normal by `PORT_STUB = 20.0`, connects via 1–3 orthogonal bends controlled by `axis` (`auto|horizontal|vertical`), `bend` (`0..=1`, default `0.5`), and `lane` (`0..=8`, offset `lane * 12.0`). When `avoid == true`, shifts the middle segment outside any intersected scene element AABBs using a bounded deterministic offset search.
- **Manual**: resolves `waypoints: Vec<[f64; 2]>` in nodetto's endpoint-centre `(u, v)` basis (`u` normalized along `start -> end`, `v` perpendicular in world units) so waypoints translate/scale coherently when endpoints move.
- **Arrowheads**: generates filled/stroked local-aligned paths at `start`/`end` for all 10 arrowhead kinds.

### 6.5 Adjust Handles (`eval.rs`)
- Forward evaluation places each `ahXY` handle at `(eval(ah.x), eval(ah.y))` and each `ahPolar` handle at polar `(eval(ah.r), eval(ah.ang))` about `(eval(ah.cx), eval(ah.cy))`, transformed to world space.
- Inverse drag mapping is generic across any externally authored shape (no per-shape hardcoding):
  1. Transform the dragged `world_pt` into unrotated/unflipped local guide coordinates `(lx, ly)` (and polar `(r, ang)` around `(cx, cy)` for `ahPolar`).
  2. For each referenced adjust variable (`gdRefX`/`gdRefY` or `gdRefR`/`gdRefAng`) with evaluated bounds `[lo, hi]`, sample the forward handle coordinate at `lo` (`p0`) and `hi` (`p1`) via the pure guide evaluator.
  3. Solve for the integer adjust value in `[lo, hi]` using monotone binary search (16–20 iterations, respecting `sign(p1 - p0)` so reversed handles like `w - r` work identically to forward handles), and commit via `update_element` with the updated `adj` entry.

### 6.6 SVG Export (`svg.rs`)
- Computes tight scene bounding box across visible elements and routed connectors, adds `padding` (default `16.0`), and emits deterministic standalone `<svg xmlns="http://www.w3.org/2000/svg" viewBox="...">`.
- Emits optional background `<rect>`, elements and connectors in `(z, id)` paint order, `<path>` elements with DrawingML fill-shade modulation (`lighten`/`darken`) and stroke dash/cap/join attributes, arrowhead shapes, and `<text>` labels centered in each element's text rectangle (never mirrored) and connector label position.

---

## 7. Internal Command API (MCP-Ready, No MCP Server)

Exposed by `emaki_diagram_core::command` via `DiagramSession`:

```rust
pub struct DiagramSession { /* doc, catalog, spatial index, camera */ }
impl DiagramSession {
    pub fn execute(&mut self, cmd: DiagramCommand) -> Result<CommandResponse, CommandError>;
    pub fn execute_json(&mut self, request_json: &str) -> Result<String, CommandError>;
}
```

### 7.1 Commands & Wire Schema

| Command (`"cmd"`) | Kind | Summary |
| --- | --- | --- |
| `apply_ops` | Mutation (atomic, 1 undo step) | Executes `"ops": [...]` (`add_element`, `update_element`, `move_elements`, `delete_elements`, `add_connector`, `update_connector`, `delete_connectors`, `upsert_style`, `delete_style`, `set_scene_meta`) all-or-nothing. Earlier ops with `"ref"` can be referenced by later ops in the same batch. |
| `undo` / `redo` | Mutation | Steps document undo/redo history; returns `{ "changed": bool, "canUndo": bool, "canRedo": bool }`. |
| `set_camera` / `zoom_at` / `fit_to_content` | Viewport (no undo entry) | Updates camera state via Lean-verified camera operations. |
| `list_shapes` | Query | Returns loaded shape definitions (`id`, `name`, `category`, `defaultSize`, `avLst` defaults, `ahLst` bounds, `ports`, `labelSlots`), optionally filtered by `namespace`/`category`. |
| `scene_outline` | Query | Compact nodetto-inspect-style indented text outline with shortest unique ≥6-char short IDs, shape IDs, labels, `@x,y WxH`, non-zero `rot`/`flip`, and connectors `from.port -> to.port`. |
| `get_element` | Query | Full JSON details for one element or connector (by full ID or unique ≥6-char prefix), including resolved world port positions and effective merged style. |
| `export_svg` | Query | Deterministic standalone SVG string (`scene?`, `padding?`, `background?`) for AI visual checking. |
| `export_jsonl` | Query | Deterministic emaki JSONL serialization of the document. |

### 7.2 ID Prefix Lookup & Structured Errors
- Any ID argument resolves: (1) exact batch `ref` (inside `apply_ops`), (2) exact full ID, (3) unique prefix of length ≥ 6 characters (`MIN_PREFIX = 6`).
- Every failure returns `CommandError { code, op_index, field, message, candidates }` (JSON-serializable), leaving `DiagramSession` state byte-for-byte unchanged on failed `apply_ops`. Unknown top-level command/op fields are rejected (`code: "unknown_field"`).

### 7.3 Host-App 1:1 MCP Wiring Example (Documentation Only)
`README.md` (and rustdoc on `DiagramSession`) documents how a host application maps MCP `tools/call` 1:1 onto `DiagramSession::execute_json` (e.g., forwarding tool name as `"cmd"` and arguments as the JSON payload, returning `Ok(json)` as tool text content or `Err(err)` as structured MCP `isError: true` JSON). Emaki itself implements **no** MCP server, stdio JSON-RPC loop, HTTP server, or socket.

---

## 8. GPUI `DiagramCanvasPart` & Demo Integration

### 8.1 Rendering (`crates/emaki-gpui/src/kit/diagram_canvas/render.rs`)
Built directly on `gpui` (`gpui-pre 0.3.14`) with no external graphics backend:
- **Infinite background grid**: dot/line grid spaced in world coordinates, adaptive step when zoomed out.
- **Viewport culling**: queries `SpatialIndex::query_rect(camera.visible_world_rect(bounds))` before painting.
- **Paths**: converts evaluated DrawingML commands directly to `gpui::PathBuilder::fill()` (`FillRule::EvenOdd` / `NonZero`) and `gpui::PathBuilder::stroke(px(w))` (supporting `move_to`, `line_to`, `curve_to`, `cubic_bezier_to`, `arc_to`, `dash_array`, `LineCap`, `LineJoin`, `close`), painted with `window.paint_path`.
- **Labels**: laid out inside the shape's definition `textRect` using `window.text_system().shape_text(...)` with horizontal/vertical alignment, painted upright centered at the transformed `textRect` center and clipped to the axis-aligned bounding box (AABB) of the transformed `textRect` via `window.with_content_mask(...)` (matching SVG export). Labels are never mirrored by `flipX`/`flipY`.
- **Selection & Handles**: draws selection bounds, 8 corner/edge resize handles, 1 rotation handle above top-center, amber diamond adjust handles from `ahLst` (for single selected element), port snap rings during connector creation/reconnection, and marquee drag rectangle.

### 8.2 Gestures & Command-API Dispatch (`input.rs`)
- **Single source of mutations**: every mutating UI gesture builds a typed `DiagramCommand` and calls `session.execute(...)`, emitting `DiagramCanvasEvent::Changed`. Live drags update a lightweight transient preview and commit one atomic `apply_ops` on pointer-up (1 gesture = 1 undo step).
- **Camera controls**:
  - Pan: middle-button drag, Space+left-drag, or wheel/trackpad scroll without Cmd/Ctrl.
  - Zoom: Cmd/Ctrl+wheel and trackpad `on_pinch` (both via `zoom_at` anchored at cursor position); toolbar `+`/`-`/`Fit` buttons (`fit_to_content`).
  - Calls `cx.stop_propagation()` on handled scroll, pinch, and drag events so `CarouselStripView` does not hijack canvas navigation.
- **Tools & Interactions**:
  - `Select`: click (real-outline hit test), Shift+click (toggle multi-select), empty-space drag (marquee), drag selection (move), drag resize/rotate/adjust handles, double-click (inline label edit), toolbar Flip H / Flip V, Delete/Backspace, Cmd/Ctrl+Z / Cmd/Ctrl+Shift+Z.
  - `Insert(shape_id)`: click or drag-place any shape loaded in the `ShapeCatalog` (toolbar shape picker populated dynamically from catalog).
  - `Connect(straight | orthogonal)`: drag from a source element's port (with nearest-port snap highlight) to a target element's port or free point.
- **Headless testability**: pure gesture state transitions live in `input.rs` free of GPUI `Window` requirements and are tested headless via `mise run verify`.

### 8.3 Hot Reload (`watcher.rs`)
- `DiagramCanvasPart` accepts external `.shapes.jsonl` file paths (`with_library_paths`).
- A std-only task on `cx.background_executor().timer(Duration::from_millis(250))` checks `(mtime, len, fnv1a_64)` of watched files (zero new crates).
- On change, parses and validates the updated file into `ShapeCatalog`, refreshes evaluated geometry and spatial index, emits `DiagramCanvasEvent::LibrariesReloaded` (or `DiagramCanvasEvent::LibraryError(msg)` while preserving the last valid catalog), and calls `cx.notify()`.
- Exposes synchronous `reload_libraries()` for deterministic unit/integration tests without wall-clock sleeps.

### 8.4 Carousel Strip Demo Pane (`crates/emaki-gpui/src/app.rs`)
- Adds `PaneKind::DiagramCanvas` to `crates/emaki-gpui/src/kit/carousel_strip.rs`.
- Adds a `"Diagram"` pane to `EmakiWorkspace` in `app.rs`, loading `crates/emaki-gpui/assets/shapes/flowchart.shapes.jsonl` (watching the repo-relative path if present on disk, with `include_str!` fallback) and seeding a sample flowchart via `DiagramSession::execute(ApplyOps)` demonstrating parametric shapes, adjust overrides, port-attached orthogonal/straight connectors, and text-rect labels.

---

## 9. Verification & Rollout Constraints

- **Lean-first wave order**:
  1. Write Lean 4 specs (`DiagramFormula`, `DiagramCamera`, `DiagramPort`, `DiagramReducer`) and oracle subcommands in `proofs/Main.lean`; pass `mise run formal:verify`.
  2. Implement `crates/emaki-diagram-core` (model, formula, camera, port, shape catalog, eval, hit_test, spatial, routing, reducer, jsonl, command, svg) and `tests/lean_oracle.rs`; pass `EMAKI_REQUIRE_ORACLE=1` with 0 mismatches across all existing + 4 new oracle families.
  3. Implement `crates/emaki-gpui/src/kit/diagram_canvas/`, bundled `flowchart.shapes.jsonl`, hot reload, `PaneKind::DiagramCanvas`, demo pane, and `README.md` / `THIRD_PARTY_NOTICES.md` docs.
- **Required gates** (all via `mise`, never bare `cargo`):
  - Inner loop: `mise run check`, `mise run check-pkg emaki-diagram-core`, `mise run verify:fast`, `mise run check-gpui`
  - Full gate: `mise run formal:verify && mise run verify && EMAKI_REQUIRE_ORACLE=1 mise run test-verbose && mise run build`
- **Branch note**: Base commit is `a095a928` (currently checked out on symbolic branch `main`, while local `feat/gpui-migration` points to stale `bc7b2620`). Implementation must build directly on `a095a928` and never check out stale `bc7b2620`; no push (`gitPush: false`).
