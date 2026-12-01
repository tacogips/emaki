# diagram-03-core-math-ports

- **planId**: `diagram-03-core-math-ports` · **planPath**: `impl-plans/active/diagram-03-core-math-ports.md` · **Wave** 2 · **dependsOn**: `diagram-01-workspace-scaffold`, `diagram-02-lean-diagram-specs`
- **Design**: `design-docs/specs/design-diagram-shapes.md` §5.1–§5.3, §5.5 (incl. resolved finding `IR-W1-cat2-zero-radius-contract` and flip-involution/rotation proof boundary). Common protocol: `impl-plans/active/diagram-00-index.md`.

## Intent & Context
Port the three Lean math specifications (`DiagramFormula.lean`, `DiagramCamera.lean`, `DiagramPort.lean`) into `crates/emaki-diagram-core/src/{formula,camera,port}.rs` with bit-identical integer fixed-point semantics, and immediately verify parity against the Wave 1 `proofs/.lake/build/bin/oracle` binary via `crates/emaki-diagram-core/tests/lean_oracle_math.rs` under `EMAKI_REQUIRE_ORACLE=1`. Runs in Wave 2 in parallel with `diagram-02b-lean-reducer`.

## Non-goals
- Do not modify `proofs/` or run `mise run formal:verify` (reuse Wave 1's compiled oracle binary).
- Do not edit `shape.rs`, `model.rs`, `jsonl.rs`, or `Cargo.toml`.

## File-level changes
1. `crates/emaki-diagram-core/src/formula.rs`:
   - Constants: `ANGLE_UNIT: i64 = 60_000`, `FULL_CIRCLE: i64 = 21_600_000`, `TRIG_SCALE: i64 = 1_000_000`, `COORD_SCALE: i64 = 100`.
   - Exact copy of the 91-entry `SIN_QUARTER` and 65-entry `ATAN_TABLE` from `proofs/Emaki/DiagramFormula.lean`.
   - `pub fn isqrt(n: u128) -> i64`, `pub fn sin_fixed(angle60k: i64) -> i64`, `pub fn cos_fixed(angle60k: i64) -> i64`, `pub fn atan2_fixed(x: i64, y: i64) -> i64`.
   - `pub enum GuideOp` (17 variants, with `from_str`/`as_str` for `"*/"`, `"+-"`, `"+/"`, `"?:"`, `"abs"`, `"at2"`, `"cat2"`, `"cos"`, `"max"`, `"min"`, `"mod"`, `"pin"`, `"sat2"`, `"sin"`, `"sqrt"`, `"tan"`, `"val"`), `pub enum GuideArg { Lit(i64), Var(String) }`, `pub struct Guide { pub name: String, pub op: GuideOp, pub args: Vec<GuideArg> }`.
   - `pub fn eval_op(op: GuideOp, x: i64, y: i64, z: i64) -> i64` (using `i128` intermediates and truncation-toward-zero `/` matching Lean `Int.tdiv`; follow design §5.1 / `IR-W1-cat2-zero-radius-contract` strictly: when `r = isqrt(y*y + z*z) == 0`, `cat2` returns `x` and `sat2` returns `0`).
   - `pub fn builtin_var(name: &str, w: i64, h: i64) -> Option<i64>` and `pub fn builtin_var_by_id(id: u32, w: i64, h: i64) -> Option<i64>` covering all 41 built-ins (`l..7cd8`).
   - `pub fn eval_guides(w: i64, h: i64, av_lst: &[(String, i64)], adj_overrides: &BTreeMap<String, i64>, gd_lst: &[Guide]) -> BTreeMap<String, i64>` (sequential left-to-right fold).
   - `pub fn eval_guides_by_id(...) -> BTreeMap<u32, i64>` matching `DiagramFormula.lean`'s numeric-ID oracle entry point.
2. `crates/emaki-diagram-core/src/camera.rs`:
   - Constants: `ZOOM_SCALE: u32 = 10_000`, `MIN_ZOOM: u32 = 500`, `MAX_ZOOM: u32 = 160_000`.
   - `pub struct FpPt { pub x: i64, pub y: i64 }`, `pub struct FpRect { pub min_x: i64, pub min_y: i64, pub max_x: i64, pub max_y: i64 }`.
   - `pub struct DiagramCamera { pub pan_x: i64, pub pan_y: i64, pub zoom: u32 }` (`Default`: `pan_x=0, pan_y=0, zoom=10_000`).
   - Exact Lean-matching methods: `clamp_zoom(u32) -> u32`, `new(pan_x, pan_y, zoom)`, `world_to_screen(FpPt) -> FpPt`, `screen_to_world(FpPt) -> FpPt`, `zoom_at(FpPt, u32) -> Self`, `fit_to_bounds(FpRect, i64, i64, i64) -> Self`.
   - Convenience f64 helpers for GPUI/SVG: `world_to_screen_f64(x, y) -> (f64, f64)`, `screen_to_world_f64(x, y) -> (f64, f64)`, `visible_world_rect(vw: f64, vh: f64) -> (f64, f64, f64, f64)`, `zoom_f64(&self) -> f64`, `from_f64(pan_x: f64, pan_y: f64, zoom: f64) -> Self`.
3. `crates/emaki-diagram-core/src/port.rs`:
   - `pub const POS_SCALE: u32 = 10_000;`
   - Exact Lean-matching functions: `pub fn lerp_span(x1: i64, y1: i64, x2: i64, y2: i64, pos_fp: u32) -> FpPt`, `pub fn flip_local(w: i64, h: i64, flip_x: bool, flip_y: bool, lx: i64, ly: i64) -> FpPt` (mirroring about `(w / 2, h / 2)` before rotation, matching `DiagramPort.flipLocal`), `pub fn transform_port(ex: i64, ey: i64, w: i64, h: i64, rot60k: i64, flip_x: bool, flip_y: bool, lx: i64, ly: i64) -> FpPt`, `pub fn transform_dir(dir60k: i64, rot60k: i64, flip_x: bool, flip_y: bool) -> i64`.
   - Convenience f64 inverse transform for hit testing & adjust handles: `pub fn inverse_transform_f64(ex: f64, ey: f64, w: f64, h: f64, rot_deg: f64, flip_x: bool, flip_y: bool, wx: f64, wy: f64) -> (f64, f64)`.
4. `crates/emaki-diagram-core/tests/lean_oracle_math.rs`:
   - Imitate `crates/emaki-page-core/tests/lean_oracle.rs:compare`.
   - Three tests (`diagram_formula`, `diagram_camera`, `diagram_port`), each generating `>= 250` deterministic seeded cases (including ALL 91 sine table degrees, ALL 65 atan2 octant table entries, negative angles, division-by-zero, odd `w`/`h`, extreme zooms, reversed spans, and `posFp = 0 / 5000 / 10000`).

## Existing code to imitate
- `crates/emaki-page-core/tests/lean_oracle.rs` (oracle subprocess runner, `EMAKI_REQUIRE_ORACLE=1` guard, `COMPARED family=... cases=... mismatches=0` output).

## Pitfalls
- Intermediate products `x * y` in `mulDiv`, `sin`, `cos`, `tan`, `cat2`, `sat2`, `mod`, and `camera` must use `i128` to match Lean's arbitrary-precision `Int` without `i64` overflow.
- Check signed remainder/modulo carefully: `sinFixed` folds `angle` with Euclidean modulo `rem_euclid(FULL_CIRCLE)` matching Lean's `Int.emod`.
- In `tests/lean_oracle_math.rs`, support `EMAKI_ORACLE_PATH` (imitating `crates/emaki-page-core/tests/lean_oracle.rs`) and retry spawning `proofs/.lake/build/bin/oracle` up to 3 times with a brief 200ms sleep if `spawn` returns a transient busy/not-found error during Wave 2 sibling `diagram-02b`'s final oracle link.
- Keep every file well under 1000 lines.

## Test cases
- All 17 DrawingML operators including edge cases (`z=0`, `sqrt(-5)=0`, `cat2(7, 0, 0)=7`, `sat2(7, 0, 0)=0`, `pin` with `lo > hi`, multi-guide dependency chains).
- Camera `zoom_at` preserves `screen_to_world` anchor with 0 error across zooms `500..=160_000`.
- `lerp_span` at `0`, `5000`, `10000`, negative & reversed spans; `flip_local` exact involution; `transform_port` identity, center invariance, exact 90°-multiple rotations, and arbitrary-angle oracle parity.
- Oracle tests: `diagram_formula`, `diagram_camera`, `diagram_port` each `>= 250` cases, 0 mismatches.

## Acceptance Criteria
1. `mise run check-pkg emaki-diagram-core` exits 0.
2. `EMAKI_REQUIRE_ORACLE=1 mise x -- cargo nextest run -p emaki-diagram-core --test lean_oracle_math --no-capture` exits 0 and prints `COMPARED family=diagram_formula`, `family=diagram_camera`, `family=diagram_port` with `mismatches=0`.
3. `mise x -- cargo nextest run -p emaki-diagram-core formula` / `camera` / `port` pass.
4. `mise x -- cargo clippy -p emaki-diagram-core --all-targets -- -D warnings` exits 0.

## Verification
- `mise run check-pkg emaki-diagram-core` → exit 0.
- `EMAKI_REQUIRE_ORACLE=1 mise x -- cargo nextest run -p emaki-diagram-core --test lean_oracle_math --no-capture` → exit 0, 3 families `COMPARED`, `mismatches=0`.
- `mise x -- cargo clippy -p emaki-diagram-core --all-targets -- -D warnings` → exit 0.

## Progress log
`impl-plans/progress/diagram-03-core-math-ports.md`

## Implementation progress (partial)
Camera transforms and local span/flip geometry are implemented. Formula evaluation, rotated port transforms, and the required three-family differential oracle test remain outstanding; acceptance criteria are not yet met. See the plan-local progress log.
