# diagram-02-lean-diagram-specs

- **planId**: `diagram-02-lean-diagram-specs` · **planPath**: `impl-plans/active/diagram-02-lean-diagram-specs.md` · **Wave** 1 · **dependsOn**: none
- **Design**: `design-docs/specs/design-diagram-shapes.md` §5 (5.1–5.5). Common protocol: `impl-plans/active/diagram-00-index.md`.

## Intent & Context
Lean-first rule (AGENTS.md): formally specify and prove all four diagram engine invariants in Lean 4 **before** Rust porting, and add the four oracle subcommands (`diagram_formula`, `diagram_camera`, `diagram_port`, `diagram_reducer`) to `proofs/Main.lean` so plans 03 and 07 can run `EMAKI_REQUIRE_ORACLE=1` differential tests against the compiled `proofs/.lake/build/bin/oracle` binary.

## Non-goals
- Do not modify any existing Lean module (`Canvas.lean`, `CarouselStrip.lean`, `PageView.lean`, etc.) or existing oracle subcommand.
- No Rust code.
- No `sorry`, `admit`, `native_decide`, or custom `axiom` anywhere in `proofs/`.

## File-level changes
1. `proofs/Emaki/DiagramFormula.lean` (`namespace Emaki.DiagramFormula`):
   - Constants: `ANGLE_UNIT := 60000`, `FULL_CIRCLE := 21600000`, `TRIG_SCALE := 1000000`, `COORD_SCALE := 100`.
   - Exact integer `isqrt (n : Nat) : Nat` (binary search or fuel-bounded Newton proving `isqrt n * isqrt n ≤ n < (isqrt n + 1) * (isqrt n + 1)`).
   - 91-entry quarter-wave sine table `sinQuarter (deg : Nat) : Nat` for `0..=90` scaled by `1_000_000` (`round(sin(deg * π / 180) * 1_000_000)`), with `sinFixed (a : Int) : Int` using Euclidean mod `21_600_000`, quadrant folding into `[0, 5_400_000]`, and exact linear interpolation `(v0 * (60000 - rem) + v1 * rem) / 60000` (exact integer division `tdiv` or `/`). `cosFixed (a : Int) : Int := sinFixed (a + 5400000)`.
   - 65-entry octant `atanTable (k : Nat) : Nat` for `0..=64` (`round(atan(k / 64) * 180 / π * 60000)`, `0..=2700000`) and `atan2Fixed (x y : Int) : Int` in `[-10_800_000, 10_800_000]`.
   - `inductive GuideOp` (17 constructors: `mulDiv`, `addSub`, `addDiv`, `ifElse`, `abs`, `at2`, `cat2`, `cos`, `max`, `min`, `mod`, `pin`, `sat2`, `sin`, `sqrt`, `tan`, `val`), `inductive GuideArg | lit (v : Int) | var (id : Nat)`, `structure Guide { name : Nat, op : GuideOp, a0 a1 a2 : GuideArg }`.
   - `builtinVal (id : Nat) (w h : Int) : Option Int` for built-in IDs `0..=40` (`0=l, 1=t, 2=r, 3=b, 4=w, 5=h, 6=hc, 7=vc, 8=ss, 9=ls, 10..15=ssd{2,4,6,8,16,32}, 16..24=wd{2,3,4,5,6,8,10,12,32}, 25..33=hd{2,3,4,5,6,8,10,12,32}, 34=cd2, 35=cd4, 36=cd8, 37=3cd4, 38=3cd8, 39=5cd8, 40=7cd8`).
   - `evalOp (op : GuideOp) (x y z : Int) : Int` using `Int.tdiv` (truncation toward zero; div-by-zero returns `0`; `sqrt` on `≤ 0` returns `0`; `cat2`/`sat2` use `r := isqrt (y*y + z*z).toNat`, when `r = 0`, `cat2` returns `x` and `sat2` returns `0` (design §5.1); otherwise use `Int.tdiv (x*y) r` and `Int.tdiv (x*z) r`).
   - `evalGuides (w h : Int) (avLst : List (Nat × Int)) (gdLst : List Guide) : List (Nat × Int)` folding left-to-right.
   - Required proved theorems: `sinFixed_bounds`, `sinFixed_period`, `sinFixed_cardinals`, `pin_clamped`, `evalGuides_dep_order`.
2. `proofs/Emaki/DiagramCamera.lean` (`namespace Emaki.DiagramCamera`):
   - Constants: `ZOOM_SCALE := 10000`, `MIN_ZOOM := 500`, `MAX_ZOOM := 160000`.
   - `structure Pt { x y : Int }`, `structure BBox { minX minY maxX maxY : Int }`, `structure Camera { panX panY : Int, zoom : Nat }`.
   - `def Camera.Wf (c : Camera) : Prop := MIN_ZOOM ≤ c.zoom ∧ c.zoom ≤ MAX_ZOOM`.
   - `clampZoom`, `worldToScreen`, `screenToWorld`, `zoomAt`, `fitToBounds` (per design §5.2, using `Int.tdiv`).
   - Required proved theorems: `clampZoom_wf`, `zoomAt_wf`, `fitToBounds_wf`, `zoomAt_fixes_anchor` (`screenToWorld (zoomAt c s z) s = screenToWorld c s`), `worldToScreen_screenToWorld_bound` (`|worldToScreen c (screenToWorld c s) - s| ≤ (c.zoom + 9999) / 10000` on each axis when `c.Wf`).
3. `proofs/Emaki/DiagramPort.lean` (`namespace Emaki.DiagramPort`, imports `Emaki.DiagramFormula`):
   - `POS_SCALE := 10000`.
   - `lerpSpan (x1 y1 x2 y2 : Int) (posFp : Nat) : Int × Int` using `Int.tdiv ((x2 - x1) * Int.ofNat posFp) 10000`.
   - `transformPort (ex ey w h rot : Int) (flipX flipY : Bool) (lx ly : Int) : Int × Int` (center-relative -> flip before rotate -> clockwise rotate using `cosFixed`/`sinFixed` -> translate back).
   - `transformDir (dir rot : Int) (flipX flipY : Bool) : Int` normalized into `[0, 21_600_000)`.
   - Required proved theorems: `lerpSpan_zero`, `lerpSpan_one`, `lerpSpan_bounds`, `transformPort_identity`, `transformPort_center_fixed`, `transformPort_flipX_involutive`, `transformPort_flipY_involutive`, `transformPort_rot360`, `transformPort_cardinal_isometry`, `transformDir_in_range`.
4. `proofs/Emaki/DiagramReducer.lean` (`namespace Emaki.DiagramReducer`, imports `Emaki.DiagramPort`):
   - Models `PortSpec { id : Nat, x y : Int, span : Option (Int × Int × Int × Int) }`, `ShapeSpec { id : Nat, ports : List PortSpec }`, `Catalog := List ShapeSpec`.
   - `inductive Endpoint | free (x y : Int) | attached (elId portId : Nat) (posFp : Option Nat)`.
   - `structure Element`, `structure Connector`, `structure Snapshot { elements, connectors, styles }`, `structure DocState { current, undo, redo }`, `inductive DeleteMode | cascade | detach`, `inductive Op`.
   - **Global `DocState.Wf` (strictly Catalog-independent)**: unique element IDs, unique connector IDs, disjoint element/connector IDs, every attached connector endpoint references an existing element ID (`∃ el ∈ elements, el.id = elId`), and every snapshot in `undo`/`redo` satisfies the same invariants.
   - **Op-level Catalog preconditions**: `addElement` checks shape in `Catalog`; `addConnector`/`updateConnector` check touched attached endpoints have valid shape, port, and (if `posFp` is `some p`) `p ≤ 10000` and port has `span`; shape-changing `updateElement` checks new shape exists and all connectors currently attached to that element remain valid (port + span if `posFp` set) on the new shape.
   - **`DeleteMode.detach` fallback**: if shape and port exist in `Catalog`, compute local point (`lerpSpan` if `posFp` is `some p` and `span` exists, else `(port.x, port.y)`) and apply `transformPort`; if shape or port is missing from `Catalog`, fall back to `transformPort` of `(el.w / 2, el.h / 2)` (`= (el.x + el.w / 2, el.y + el.h / 2)` by `transformPort_center_fixed`).
   - `applyOp`, `applyBatch` (all-or-nothing `Except Err DocState`, pushing 1 undo snapshot and clearing `redo` for non-empty batch), `undo`, `redo`.
   - Required proved theorems: `applyOp_preserves_wf`, `applyOp_valid_touched_ports`, `applyBatch_preserves_wf`, `applyBatch_atomic_on_error`, `applyBatch_one_undo_step`, `undo_preserves_wf`, `redo_preserves_wf`, `redo_undo_inverse`, `undo_redo_inverse`.
5. `proofs/Emaki.lean`: import `Emaki.DiagramFormula`, `Emaki.DiagramCamera`, `Emaki.DiagramPort`, `Emaki.DiagramReducer`.
6. `proofs/Main.lean`: add `diagram_formula`, `diagram_camera`, `diagram_port`, `diagram_reducer` subcommands using `runProjectionLines` and exact space-separated integer grammars (document each grammar in a comment above its handler so plans 03 and 07 match identically):
   - `diagram_formula`: input `w h nAdj [id val]*nAdj nGuides [outId op k0 v0 k1 v1 k2 v2]*nGuides queryId` → output `<val>`.
   - `diagram_camera`: input `panX panY zoom sx sy wx wy newZoom bMinX bMinY bMaxX bMaxY vw vh margin` → output `w2sX w2sY s2wX s2wY zaPanX zaPanY zaZoom fitPanX fitPanY fitZoom`.
   - `diagram_port`: input `ex ey w h rot flipX flipY lx ly dir hasSpan x1 y1 x2 y2 posFp` → output `wx wy outDir`.
   - `diagram_reducer`: input `nShapes [shapeId nPorts [portId px py hasSpan x1 y1 x2 y2]*nPorts]*nShapes nSteps [step...]*nSteps` (where step is `8 k [subOp...]*k` batch, `9` undo, `10` redo; subOps `0..7`) → output per step `ok(1|0) nEl [elId shapeId x y]*nEl nConn [connId fKind fA fB tKind tA tB]*nConn undoLen redoLen` joined by ` ; `.
7. `proofs/README.md`: append table rows documenting the 4 new Lean modules and their proved theorems.

## Existing code to imitate
- `proofs/Emaki/Canvas.lean` (fixed-point integer `Pt`, `Camera`, `Wf` style).
- `proofs/Emaki/CarouselStrip.lean` (structural list preservation proofs).
- `proofs/Main.lean:runStrip` and `runProjectionLines` (line-oriented oracle handler pattern).

## Pitfalls
- Use `Int.tdiv` (NOT `/` which is Euclidean floor division on negative ints in Lean 4!) so Lean matches Rust `i128` `/` (truncation toward zero) identically for negative coordinates and angles!
- For `sinFixed_bounds`, use kernel `decide` on `∀ d : Fin 91, sinQuarter d.val ≤ 1000000` (fast and legal; NEVER `native_decide`).
- Document the exact 91-entry `sinQuarter` and 65-entry `atanTable` integer arrays cleanly in `DiagramFormula.lean` so plan 03 copies the exact values.
- `proofs/.lake/build` is declared in `artifactRoots` (gitignored build output). Do not commit or snapshot its contents as source.

## Acceptance Criteria
1. `mise run formal:verify` exits 0 with zero `sorry`, `admit`, `native_decide`, or custom `axiom`.
2. All required theorem names exist across `DiagramFormula.lean`, `DiagramCamera.lean`, `DiagramPort.lean`, and `DiagramReducer.lean`.
3. Smoke probes against `proofs/.lake/build/bin/oracle` succeed for all 4 new subcommands (`diagram_formula`, `diagram_camera`, `diagram_port`, `diagram_reducer`) and existing subcommands (`pageview`, `strip`) still exit 0.

## Verification
- `mise run formal:verify` → exit 0.
- Smoke `printf ... | proofs/.lake/build/bin/oracle diagram_formula` (e.g., `pin` and `sin 1000 5400000` → `1000`) → exit 0, output recorded.
- Smoke `printf ... | proofs/.lake/build/bin/oracle diagram_camera` → exit 0, output recorded.
- Smoke `printf ... | proofs/.lake/build/bin/oracle diagram_port` (e.g., `rot=0`, `rot=5400000`, `hasSpan=1 posFp=2500`) → exit 0, output recorded.
- Smoke `printf ... | proofs/.lake/build/bin/oracle diagram_reducer` (batch ok, batch rollback, detach fallback, undo/redo) → exit 0, output recorded.

## Progress log
`impl-plans/progress/diagram-02-lean-diagram-specs.md`

## Implementation status (partial)

Formula, camera, and port modules are imported and compile with partial proofs. Their oracle projections and the existing pageview and strip families have smoke evidence. Formula sine bounds, camera round-trip bound, remaining port proofs, reducer and its import and oracle handler, and full acceptance verification remain outstanding. Acceptance criteria are not yet met.

The zero-radius contract has been corrected to match design §5.1; the remaining implementation and acceptance criteria are outstanding.
