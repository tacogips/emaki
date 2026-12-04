# diagram-02b-lean-reducer

- **planId**: `diagram-02b-lean-reducer` · **planPath**: `impl-plans/active/diagram-02b-lean-reducer.md` · **Wave** 2 · **dependsOn**: `diagram-02-lean-diagram-specs`
- **Design**: `design-docs/specs/design-diagram-shapes.md` §5.4, §5.5. Common protocol: `impl-plans/active/diagram-00-index.md`.

## Intent & Context
Lean-first rule (AGENTS.md): split out from `diagram-02-lean-diagram-specs` to keep Lean proof verification bounded and serialized. Implement `proofs/Emaki/DiagramReducer.lean` with all command reducer invariant proofs (Catalog-independent `DocState.Wf`, op-level `Catalog` port/span preconditions, `DeleteMode.cascade` and `DeleteMode.detach` with element-center fallback, atomic batch execution, and undo/redo inverse), import it in `proofs/Emaki.lean`, add the `diagram_reducer` oracle subcommand to `proofs/Main.lean`, and finalize the 4 diagram rows in `proofs/README.md` so Wave 3 plan `diagram-07-reducer-oracle` can run `EMAKI_REQUIRE_ORACLE=1` differential tests against `proofs/.lake/build/bin/oracle`.

## Non-goals
- Do NOT modify `proofs/Emaki/DiagramFormula.lean`, `proofs/Emaki/DiagramCamera.lean`, `proofs/Emaki/DiagramPort.lean`, or any existing non-diagram Lean module.
- Do NOT modify any Rust code or Cargo manifests.
- No `sorry`, `admit`, `native_decide`, or custom `axiom` anywhere in `proofs/`.

## File-level changes
1. `proofs/Emaki/DiagramReducer.lean` (`namespace Emaki.DiagramReducer`, imports `Emaki.DiagramPort`):
   - **Data model**:
     - `structure PortSpec { id : Nat, x : Int, y : Int, span : Option (Int × Int × Int × Int) }`
     - `structure ShapeSpec { id : Nat, ports : List PortSpec }`
     - `abbrev Catalog := List ShapeSpec` (with `lookupShape` / `lookupPort` helpers)
     - `inductive Endpoint | free (x y : Int) | attached (elId portId : Nat) (posFp : Option Nat)`
     - `structure Element { id : Nat, shapeId : Nat, x y w h rot : Int, flipX flipY : Bool }`
     - `structure Connector { id : Nat, fromEp toEp : Endpoint }`
     - `structure StyleSpec { id : Nat }` (or `styles : List Nat`)
     - `structure Snapshot { elements : List Element, connectors : List Connector, styles : List Nat }`
     - `structure DocState { current : Snapshot, undo : List Snapshot, redo : List Snapshot }`
     - `inductive DeleteMode | cascade | detach`
     - `inductive Op`: `addElement`, `updateElement` (including optional shape change), `moveElement`, `deleteElement (elId : Nat) (mode : DeleteMode)`, `addConnector`, `updateConnector`, `deleteConnector`, `upsertStyle`, `deleteStyle`
     - `inductive Err`: structured error cases (`duplicateId`, `notFound`, `invalidShape`, `invalidPort`, `invalidGeometry`)
   - **Global Well-Formedness (`Snapshot.Wf` and `DocState.Wf` — strictly Catalog-independent)**:
     1. Unique element IDs (`(s.elements.map (·.id)).Nodup`).
     2. Unique connector IDs (`(s.connectors.map (·.id)).Nodup`).
     3. Disjoint element and connector ID namespaces (`∀ e ∈ s.elements, ∀ c ∈ s.connectors, e.id ≠ c.id`).
     4. Every attached connector endpoint references an existing element ID (`∃ e ∈ s.elements, e.id = elId`).
     5. `DocState.Wf`: `current.Wf`, `∀ s ∈ undo, s.Wf`, `∀ s ∈ redo, s.Wf`.
   - **Op-level Catalog preconditions** (checked against supplied `Catalog` only for touched records):
     - `addElement`: target `shapeId` exists in `Catalog`; `w > 0 ∧ h > 0`; `id` unused across elements and connectors.
     - `addConnector` / `updateConnector`: every touched attached endpoint `(elId, portId, posFp?)` references an existing element whose `shapeId` exists in `Catalog`, whose `portId` exists on that shape, and (if `posFp = some p`) `p ≤ DiagramPort.POS_SCALE` and that port has `span.isSome`.
     - `updateElement` when changing `shapeId`: new `shapeId` exists in `Catalog`, and every existing connector endpoint attached to that element has a valid `portId` (and `span.isSome` if `posFp.isSome`) on the new shape.
     - Unrelated ops (`moveElement`, `updateElement` without shape change, `deleteElement`, `deleteConnector`, `upsertStyle`, `deleteStyle`, `undo`, `redo`) do NOT re-check untouched connectors against `Catalog`.
   - **`DeleteMode.detach` fallback semantics** (identical to design §5.4 and Rust plan 07):
     - On `deleteElement elId .detach`, each connector endpoint attached to `elId` becomes `Endpoint.free wx wy`:
       - If the deleted element's `shapeId` and endpoint's `portId` exist in `Catalog`, compute `(lx, ly)` via `DiagramPort.lerpSpan` (if `posFp = some p` and `port.span = some (x1, y1, x2, y2)`) else `(port.x, port.y)`, and apply `DiagramPort.transformPort el.x el.y el.w el.h el.rot el.flipX el.flipY lx ly`.
       - If `shapeId` or `portId` is missing from `Catalog`, fall back to `DiagramPort.transformPort el.x el.y el.w el.h el.rot el.flipX el.flipY (Int.tdiv el.w 2) (Int.tdiv el.h 2)` (which equals `(el.x + Int.tdiv el.w 2, el.y + Int.tdiv el.h 2)` by `DiagramPort.transformPort_center_fixed`).
   - **Operations**:
     - `applyOp (cat : Catalog) (s : Snapshot) (op : Op) : Except Err Snapshot`
     - `applyOps (cat : Catalog) (s : Snapshot) (ops : List Op) : Except Err Snapshot`
     - `applyBatch (cat : Catalog) (doc : DocState) (ops : List Op) : Except Err DocState` (empty `ops` returns `Except.ok doc` without pushing undo; non-empty `ops` applies all-or-nothing, pushing `doc.current` as 1 undo entry and clearing `redo`; on error returns `Except.error e`).
     - `undo (doc : DocState) : DocState` and `redo (doc : DocState) : DocState` (Catalog-independent).
   - **Required proved theorems** (all `DocState.Wf` theorems hold for ANY `Catalog`):
     - `applyOp_preserves_wf`
     - `applyOp_valid_touched_ports` (when `addConnector` or `updateConnector` succeeds under `cat`, its touched attached endpoints satisfy the `Catalog` port/span precondition)
     - `applyBatch_preserves_wf`
     - `applyBatch_atomic_on_error` (failing op in `ops` yields `Except.error` without partially mutating `doc`)
     - `applyBatch_one_undo_step` (non-empty successful batch produces `undo = doc.current :: doc.undo` and `redo = []`)
     - `undo_preserves_wf`
     - `redo_preserves_wf`
     - `redo_undo_inverse` (`doc.undo ≠ [] → redo (undo doc) = doc`)
     - `undo_redo_inverse` (`doc.redo ≠ [] → undo (redo doc) = doc`)
2. `proofs/Emaki.lean`:
   - Append `import Emaki.DiagramReducer`.
3. `proofs/Main.lean`:
   - Add `runDiagramReducer` and `"diagram_reducer"` dispatch via `runProjectionLines`.
   - Document the exact space-separated integer grammar in a doc comment directly above `runDiagramReducer` so plan `diagram-07-reducer-oracle` matches identically:
     - Input: `nShapes [shapeId nPorts [portId px py hasSpan x1 y1 x2 y2]*nPorts]*nShapes nSteps [step...]*nSteps` where step is `8 k [subOp...]*k` (batch), `9` (undo), `10` (redo), and subOps `0..7` encode `addElement`, `updateElement`, `moveElement`, `deleteElement`, `addConnector`, `updateConnector`, `deleteConnector`, `upsertStyle`/`deleteStyle` (document exact field counts for each subOp tag `0..7`).
     - Output: per step `ok(1|0) nEl [elId shapeId x y]*nEl nConn [connId fKind fA fB tKind tA tB]*nConn undoLen redoLen` joined by ` ; ` (where `fKind`/`tKind`: `0` = free `(wx, wy)`, `1` = attached `(elId, portId)`).
   - Update the `usage:` error message on the fallback branch of `main` to include `oracle diagram_formula | oracle diagram_camera | oracle diagram_port | oracle diagram_reducer`.
4. `proofs/README.md`:
   - Add table rows under `## What is proved` for `Emaki/DiagramFormula.lean`, `Emaki/DiagramCamera.lean`, `Emaki/DiagramPort.lean` (explicitly noting local flip involution before rotation and exact 90°-multiple / bounded rotation), and `Emaki/DiagramReducer.lean`.
   - Remove the temporary `### Diagram specifications (in progress)` footnote once all 4 modules are proved and imported.

## Existing code to imitate
- `proofs/Emaki/CarouselStrip.lean` (structural list/Nodup preservation proofs).
- `proofs/Emaki/Canvas.lean` (undo/redo stack inverse proofs).
- `proofs/Main.lean:runStrip` and `runDiagramFormula` (line-oriented multi-step oracle handler pattern).

## Pitfalls
- **Wave 2 concurrency hygiene**: `diagram-03-core-math-ports` runs in Wave 2 alongside this plan and executes `proofs/.lake/build/bin/oracle`. Iterate on `DiagramReducer.lean` using `MISE_AUTO_INSTALL=0 mise x -- lake build Emaki.DiagramReducer` inside `proofs/` first; only edit `Emaki.lean`/`Main.lean` and run `MISE_AUTO_INSTALL=0 mise run formal:verify` once `DiagramReducer.lean` compiles cleanly, minimizing the relink window on `bin/oracle`.
- Use `Int.tdiv` (NOT `/`) for `Int.tdiv el.w 2` and `Int.tdiv el.h 2` so `DeleteMode.detach` center fallback matches `DiagramPort.transformPort_center_fixed` and Rust identically.
- Keep `Snapshot.Wf` strictly Catalog-independent (`DR-01`): never require stored connectors' ports to exist in `Catalog` inside `Wf`, or `undo_preserves_wf` / `moveElement` after hot reload would break!
- `proofs/.lake/build` is declared in `artifactRoots` (gitignored build output). Do not commit or snapshot its contents as source.

## Acceptance Criteria
1. `mise run formal:verify` exits 0 with zero `sorry`, `admit`, `native_decide`, or custom `axiom`.
2. All 9 required theorems exist and are machine-checked in `proofs/Emaki/DiagramReducer.lean`: `applyOp_preserves_wf`, `applyOp_valid_touched_ports`, `applyBatch_preserves_wf`, `applyBatch_atomic_on_error`, `applyBatch_one_undo_step`, `undo_preserves_wf`, `redo_preserves_wf`, `redo_undo_inverse`, `undo_redo_inverse`.
3. `proofs/Emaki.lean` imports `Emaki.DiagramReducer` and `proofs/README.md` documents all 4 diagram Lean modules cleanly.
4. Smoke probes against `proofs/.lake/build/bin/oracle` exit 0 with expected outputs for `diagram_reducer` (batch ok, batch rollback on invalid port, detach delete with missing-port center fallback, undo/redo) as well as `diagram_formula`, `diagram_camera`, `diagram_port`, `pageview`, and `strip`.

## Verification
- `mise run formal:verify` → exit 0.
- `test -x proofs/.lake/build/bin/oracle` → exit 0.
- Smoke `printf ... | proofs/.lake/build/bin/oracle diagram_reducer` (covering batch ok, batch rollback, detach fallback, undo/redo) → exit 0, output recorded.
- Smoke `printf ... | proofs/.lake/build/bin/oracle diagram_formula`, `diagram_camera`, `diagram_port`, `pageview`, `strip` → exit 0, non-empty outputs recorded.

## Progress log
`impl-plans/progress/diagram-02b-lean-reducer.md`

## Amendment 2026-12-01 (blocked-wave-scope-or-contract, round 1)

- **Blocker resolved**: `Oracle grammar resolution` — a single static initial catalog with an empty initial document cannot construct a stale-port attached connector through validated operations, preventing the required missing-port `DeleteMode.detach` center-fallback smoke probe from executing through `diagram_reducer`.
- **Additive contract — `diagram_reducer` oracle grammar in `proofs/Main.lean`** (consumed identically by `diagram-07-reducer-oracle`):
  - Input line: `nShapes [shapeId nPorts [portId px py hasSpan x1 y1 x2 y2]*nPorts]*nShapes nSteps [step...]*nSteps` (starts with `doc := ⟨⟨[], [], []⟩, [], []⟩` and `activeCatalog := initialCatalog`).
  - Endpoint encoding (5 signed integers): `epKind epA epB hasPos posFp` where `epKind = 0` is `Endpoint.free epA epB` (`hasPos`/`posFp` ignored) and `epKind = 1` is `Endpoint.attached epA.toNat epB.toNat (if hasPos != 0 then some posFp.toNat else none)`.
  - SubOp tags `0..8` (matching `Emaki.DiagramReducer.Op`'s 9 constructors):
    - `0 id shapeId x y w h rot flipX flipY` → `Op.addElement` (10 tokens; `flipX`/`flipY`: `0` = `false`, non-zero = `true`)
    - `1 id shapeId x y w h rot flipX flipY` → `Op.updateElement` (10 tokens)
    - `2 id x y` → `Op.moveElement` (4 tokens)
    - `3 id mode` → `Op.deleteElement` (`mode`: `0` = `.cascade`, `1` = `.detach`) (3 tokens)
    - `4 id fKind fA fB fHasPos fPos tKind tA tB tHasPos tPos` → `Op.addConnector` (12 tokens)
    - `5 id fKind fA fB fHasPos fPos tKind tA tB tHasPos tPos` → `Op.updateConnector` (12 tokens)
    - `6 id` → `Op.deleteConnector` (2 tokens)
    - `7 id` → `Op.upsertStyle` (2 tokens)
    - `8 id` → `Op.deleteStyle` (2 tokens)
  - Step tags in `nSteps [step...]*nSteps`:
    - `8 k [subOp...]*k` → `applyBatch activeCatalog doc ops` (`ok = 1` and `doc := next` on `.ok next`; `ok = 0` and `doc` unchanged on `.error _`)
    - `9` → `undo` (`ok = 1`, `doc := undo doc`, Catalog-independent)
    - `10` → `redo` (`ok = 1`, `doc := redo doc`, Catalog-independent)
    - `11 nShapes [shapeId nPorts [portId px py hasSpan x1 y1 x2 y2]*nPorts]*nShapes` → **`replaceCatalog`**: replaces `activeCatalog` with the new catalog (modeling external `.shapes.jsonl` hot reload removing or changing shapes/ports), leaves `doc` untouched, and emits `ok = 1` with the current `doc` dump.
  - Output per step (joined by ` ; `): `ok(1|0) nEl [elId shapeId x y]*nEl nConn [connId fKind fA fB tKind tA tB]*nConn undoLen redoLen` where `fKind`/`tKind` is `0` for `free (wx, wy)` and `1` for `attached (elId, portId)`.
- **Smoke probe for missing-port detach fallback**: add element + attached connector under initial catalog (step `8`), replace catalog via step `11` omitting the attached port, delete element with `mode = 1` (`detach`) via step `8`, verify the detached endpoint becomes `free (ex + Int.tdiv w 2, ey + Int.tdiv h 2)`, then exercise `undo` (step `9`) and `redo` (step `10`) under the reduced catalog.
- **No extra `writePaths` required**; existing `proofs/Emaki/DiagramReducer.lean` (253 lines, already defines types, operations, undo/redo + 4 undo/redo + 2 batch theorems) needs only the remaining 3 theorems (`applyOp_preserves_wf`, `applyOp_valid_touched_ports`, `applyBatch_preserves_wf`), `Emaki.lean` import, `Main.lean` handler, `README.md` update, and full `formal:verify` + smoke probes.
