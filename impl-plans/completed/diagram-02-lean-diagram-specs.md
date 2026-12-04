# diagram-02-lean-diagram-specs

- **planId**: `diagram-02-lean-diagram-specs` · **planPath**: `impl-plans/active/diagram-02-lean-diagram-specs.md` · **Wave** 1 · **dependsOn**: none
- **Design**: `design-docs/specs/design-diagram-shapes.md` §5.1–§5.3, §5.5 (amended in session-1003 to record flip-involution and rotation proof boundaries). Common protocol: `impl-plans/active/diagram-00-index.md`.

## Intent & Context
Lean-first rule (AGENTS.md): finish the three math/geometry Lean 4 specifications (`DiagramFormula.lean`, `DiagramCamera.lean`, `DiagramPort.lean`) started in session-1002 so `diagram-03-core-math-ports` and `diagram-02b-lean-reducer` can proceed cleanly in Wave 2.

**Current state at continuation HEAD `670a28f`**:
- `proofs/Emaki/DiagramFormula.lean`, `proofs/Emaki/DiagramCamera.lean`, and `proofs/Emaki/DiagramPort.lean` already exist, are imported in `proofs/Emaki.lean`, and already have working oracle subcommands (`diagram_formula`, `diagram_camera`, `diagram_port`) in `proofs/Main.lean`.
- `DiagramReducer.lean`, its `Emaki.lean` import, and the `diagram_reducer` oracle handler have been split into the successor plan `diagram-02b-lean-reducer` (Wave 2, depends on this plan).

## Non-goals
- Do NOT create `proofs/Emaki/DiagramReducer.lean` or edit `proofs/Emaki.lean` or `proofs/Main.lean` (owned by Wave 2 plan `diagram-02b-lean-reducer`).
- Do NOT modify any existing non-diagram Lean module (`Canvas.lean`, `CarouselStrip.lean`, `PageView.lean`, etc.).
- No Rust code.
- No `sorry`, `admit`, `native_decide`, or custom `axiom` anywhere in `proofs/`.
- Do NOT state or attempt an unrestricted flip-involution theorem on the full fixed-point `transformPort` (which includes truncating rotation and is mathematically false at non-cardinal angles; see design §5.3).

## File-level changes
1. `proofs/Emaki/DiagramFormula.lean` (`namespace Emaki.DiagramFormula`):
   - **Already present & must be preserved**: constants (`ANGLE_UNIT`, `FULL_CIRCLE`, `TRIG_SCALE`, `COORD_SCALE`), `isqrt`, `isqrt_bounds`, `radius`, `cat2`, `sat2`, `cat2_zero_radius`, `sat2_zero_radius` (resolved finding `IR-W1-cat2-zero-radius-contract`: `r = 0 => cat2 = x, sat2 = 0`), `evalPin`, `pin_clamped`, 91-entry `sinValues`/`sinQuarter`, 65-entry `atanValues`/`atanTable`, `quarterInterpolated`, `sinFixed`, `cosFixed`, `sinFixed_cardinals`, `sinFixed_period`, `atanOctant`, `atan2Fixed`, `GuideOp`, `GuideArg`, `Guide`, `evalOp`, `builtinVal`, `lookupArg`, `evalGuides`, `evalGuides_dep_order`, `evalGuides_lookup_preserved`.
   - **Add**:
     - `sinFixed_bounds (a : Int) : -1000000 ≤ sinFixed a ∧ sinFixed a ≤ 1000000` (prove via kernel `decide` on `∀ d : Fin 91, sinQuarter d.val ≤ 1000000` and `quarterInterpolated_le : ∀ p ≤ 5400000, quarterInterpolated p ≤ 1000000` — NEVER `native_decide`!).
2. `proofs/Emaki/DiagramCamera.lean` (`namespace Emaki.DiagramCamera`):
   - **Already present & must be preserved**: `ZOOM_SCALE`, `MIN_ZOOM`, `MAX_ZOOM`, `Pt`, `BBox`, `Camera`, `Camera.Wf`, `clampZoom`, `worldToScreen`, `screenToWorld`, `zoomAt`, `fitToBounds`, `clampZoom_wf`, `zoomAt_wf`, `fitToBounds_wf`, `zoomAt_fixes_anchor`.
   - **Add**:
     - `worldToScreen_screenToWorld_bound (c : Camera) (s : Pt) (h : c.Wf) : ((worldToScreen c (screenToWorld c s)).x - s.x).natAbs ≤ (c.zoom + 9999) / 10000 ∧ ((worldToScreen c (screenToWorld c s)).y - s.y).natAbs ≤ (c.zoom + 9999) / 10000` (using `Int.tdiv`/`Int.tmod` identity `s * 10000 = q * zoom + r` with `|r| < zoom` and sign preservation `q * zoom ≥ 0` when `s ≥ 0`).
3. `proofs/Emaki/DiagramPort.lean` (`namespace Emaki.DiagramPort`, imports `Emaki.DiagramFormula`):
   - **Already present & must be preserved**: `POS_SCALE`, `lerpSpan`, `transformPort`, `transformDir`, `lerpSpan_zero`, `lerpSpan_one`, `transformPort_center_fixed`, `transformDir_in_range`, `transformPort_rot360`.
   - **Add / refactor (preserving `transformPort` outputs bit-for-bit identically)**:
     - Extract the pre-rotation local flip step:
       `def flipLocal (w h : Int) (flipX flipY : Bool) (lx ly : Int) : Int × Int := let cx := Int.tdiv w 2; let cy := Int.tdiv h 2; (if flipX then 2 * cx - lx else lx, if flipY then 2 * cy - ly else ly)`
       and express `transformPort` using `let (lx1, ly1) := flipLocal w h flipX flipY lx ly; let dx := lx1 - cx; let dy := ly1 - cy` (note `(2 * cx - lx) - cx = -(lx - cx)`, so `transformPort` is extensionally identical to the existing implementation and existing `diagram_port` oracle outputs do not change).
     - `lerpSpan_bounds (x1 y1 x2 y2 : Int) (posFp : Nat) (h : posFp ≤ POS_SCALE)` proving `min x1 x2 ≤ (lerpSpan x1 y1 x2 y2 posFp).1 ∧ (lerpSpan x1 y1 x2 y2 posFp).1 ≤ max x1 x2` and the matching Y bounds.
     - `flipLocal_flipX_involutive (w h lx ly : Int) : let p := flipLocal w h true false lx ly; flipLocal w h true false p.1 p.2 = (lx, ly)` (involution on the local flip step BEFORE rotation).
     - `flipLocal_flipY_involutive (w h lx ly : Int) : let p := flipLocal w h false true lx ly; flipLocal w h false true p.1 p.2 = (lx, ly)` (involution on the local flip step BEFORE rotation).
     - `transformPort_identity (ex ey w h lx ly : Int) : transformPort ex ey w h 0 false false lx ly = (ex + lx, ey + ly)`.
     - `transformPort_cardinal_isometry` for exact multiples of `90°` (`rot ∈ {0, 5400000, 10800000, 16200000}`, or `∀ k : Int, rot = k * 5400000`): let `(wx, wy) := transformPort ex ey w h rot fx fy lx ly`, `cx := Int.tdiv w 2`, `cy := Int.tdiv h 2`; prove `(wx - (ex + cx)) * (wx - (ex + cx)) + (wy - (ey + cy)) * (wy - (ey + cy)) = (lx - cx) * (lx - cx) + (ly - cy) * (ly - cy)` exactly.
     - `transformPort_rot_trunc_bound`: for any `ex ey w h rot lx ly : Int` and `fx fy : Bool`, letting `(lx1, ly1) := flipLocal w h fx fy lx ly`, `dx1 := lx1 - Int.tdiv w 2`, `dy1 := ly1 - Int.tdiv h 2`, `dx2 := (transformPort ex ey w h rot fx fy lx ly).1 - (ex + Int.tdiv w 2)`, `dy2 := (transformPort ex ey w h rot fx fy lx ly).2 - (ey + Int.tdiv h 2)`, prove:
       `(dx2 * TRIG_SCALE - (dx1 * cosFixed rot - dy1 * sinFixed rot)).natAbs < TRIG_SCALE ∧ (dy2 * TRIG_SCALE - (dx1 * sinFixed rot + dy1 * cosFixed rot)).natAbs < TRIG_SCALE` (exact fixed-point integer truncation bound per axis; addresses Step 3 review note).
4. `proofs/README.md`:
   - Update the `### Diagram specifications (in progress)` summary to state that `DiagramFormula.lean`, `DiagramCamera.lean`, and `DiagramPort.lean` proofs are complete (explicitly noting local flip involution and exact 90°-multiple / bounded rotation), and that `DiagramReducer.lean` is next in `diagram-02b-lean-reducer`.

## Existing code to imitate
- `proofs/Emaki/DiagramFormula.lean` (existing kernel `decide` and `omega` proofs).
- `proofs/Emaki/Canvas.lean` (fixed-point integer `Pt`, `Camera`, `Wf` proofs).

## Pitfalls
- Use `Int.tdiv` (NOT `/`, which is Euclidean floor division on negative ints in Lean 4) so Lean matches Rust `i128` `/` identically.
- Use `MISE_AUTO_INSTALL=0` if invoking `mise x --` / `mise run formal:verify` so mise never attempts implicit tool registration.
- For `sinFixed_bounds`, prove `∀ d : Fin 91, sinQuarter d.val ≤ 1000000` with kernel `decide` (fast and legal; NEVER `native_decide`).
- Do NOT touch `proofs/Emaki.lean` or `proofs/Main.lean` (they already import the 3 modules and dispatch `diagram_formula`, `diagram_camera`, `diagram_port`).
- `proofs/.lake/build` is declared in `artifactRoots` (gitignored build output). Do not commit or snapshot its contents as source.

## Acceptance Criteria
1. `mise run formal:verify` exits 0 with zero `sorry`, `admit`, `native_decide`, or custom `axiom`.
2. All required theorems exist and are machine-checked:
   - `DiagramFormula.lean`: `isqrt_bounds`, `cat2_zero_radius`, `sat2_zero_radius`, `pin_clamped`, `sinFixed_cardinals`, `sinFixed_period`, `sinFixed_bounds`, `evalGuides_dep_order`, `evalGuides_lookup_preserved`.
   - `DiagramCamera.lean`: `clampZoom_wf`, `zoomAt_wf`, `fitToBounds_wf`, `zoomAt_fixes_anchor`, `worldToScreen_screenToWorld_bound`.
   - `DiagramPort.lean`: `lerpSpan_zero`, `lerpSpan_one`, `lerpSpan_bounds`, `flipLocal_flipX_involutive`, `flipLocal_flipY_involutive`, `transformPort_identity`, `transformPort_center_fixed`, `transformPort_rot360`, `transformPort_cardinal_isometry`, `transformPort_rot_trunc_bound`, `transformDir_in_range`.
3. `proofs/.lake/build/bin/oracle` exists and smoke probes succeed (exit 0) for `diagram_formula` (including `cat2 7 0 0` -> `7` and `sat2 7 0 0` -> `0`), `diagram_camera`, `diagram_port`, `pageview`, and `strip`.

## Verification
- `mise run formal:verify` → exit 0.
- `test -x proofs/.lake/build/bin/oracle` → exit 0.
- Smoke `printf ... | proofs/.lake/build/bin/oracle diagram_formula` (covering `cat2 7 0 0` → `7`, `sat2 7 0 0` → `0`, `sin 1000 5400000` → `1000`, `pin`) → exit 0, output recorded.
- Smoke `printf ... | proofs/.lake/build/bin/oracle diagram_camera` → exit 0, output recorded.
- Smoke `printf ... | proofs/.lake/build/bin/oracle diagram_port` (`rot=0`, `rot=5400000`, `hasSpan=1 posFp=2500`) → exit 0, output recorded.
- Smoke `printf ... | proofs/.lake/build/bin/oracle pageview` and `strip` → exit 0, non-empty output recorded.

## Progress log
`impl-plans/progress/diagram-02-lean-diagram-specs.md`

## Step 6 implementation status

The assigned formula, camera and port theorems and README proof boundary are implemented. Formal verification, oracle executable check, and five-family smoke probes passed; see the progress log for evidence. The workspace-wide `mise run verify` encountered a sibling-owned `crates/emaki-diagram-core/src/model.rs` formatting failure and requires a serial rerun. Independent review and finalization remain downstream.

The subsequent moving-tree workspace verification passed with 246 tests; the earlier formatting failure is superseded. Serial integration verification remains downstream.
