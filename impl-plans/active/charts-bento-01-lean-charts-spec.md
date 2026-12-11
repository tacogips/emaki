# charts-bento-01-lean-charts-spec

- **planId**: `charts-bento-01-lean-charts-spec`. **planPath**: `impl-plans/active/charts-bento-01-lean-charts-spec.md`.
- **Wave**: 1. **dependsOn**: none.
- **Design**: `design-docs/specs/design-charts-and-bento.md` §2, §3.4, §3.5, §3.7, §3.8, §6.1.
- **Progress log**: `impl-plans/progress/charts-bento-01-lean-charts-spec.md`.
- **Evidence dir**: `tmp/charts-bento-20261211/charts-bento-01-lean-charts-spec/`.

## Intent & Context
Per `AGENTS.md` (Lean-first rule), discrete/fixed-point stated invariants of `emaki_core::charts` must be modeled and proved in Lean 4 before porting to Rust (`charts-bento-03-core-charts-math`). This plan creates `proofs/Emaki/Charts.lean`, imports it from `proofs/Emaki.lean`, and proves the exact stated invariants enumerated in design §3.8 with zero placeholders (`sorry`, `admit`, `native_decide`, or custom `axiom`).

## Non-goals (Do Not Do These)
- Do **not** model IEEE-754 floating-point or trigonometric operations (`log10`, `powf`, `sin`, `cos`, `tan`, `nice_y_ticks`, `donut_arc_cubics`) in Lean; those are explicitly tested-only in Rust (`emaki-core`).
- Do **not** modify any existing `proofs/Emaki/*.lean` files, `proofs/Main.lean`, `crates/`, `Cargo.toml`, or `design-docs/`.
- Do **not** add `sorry`, `admit`, `native_decide`, or custom `axiom`.

## File-level Changes
- `proofs/Emaki/Charts.lean` (new, namespace `Emaki.Charts`)
  - **Threshold model (basis points, `0..=10000` representing `0.00%..=100.00%`)**:
    - `inductive ThresholdLevel | critical | warning | caution | healthy` with integer rank `ThresholdLevel.rank : ThresholdLevel → Nat` (`0, 1, 2, 3`) and `LE` instance derived from rank.
    - `structure ThresholdStops where criticalMax : Nat; warningMax : Nat; cautionMax : Nat`.
    - `def clampPct (p : Nat) : Nat := min p 10000`
    - `def normalizeStops (s : ThresholdStops) : ThresholdStops` clamping `c = min s.criticalMax 10000`, `w = max c (min s.warningMax 10000)`, `m = max w (min s.cautionMax 10000)`.
    - `def ThresholdStops.Wf (s : ThresholdStops) : Prop := s.criticalMax ≤ s.warningMax ∧ s.warningMax ≤ s.cautionMax ∧ s.cautionMax ≤ 10000`
    - `def classifyThreshold (p : Nat) (s : ThresholdStops) : ThresholdLevel` classifying `clampPct p` against `normalizeStops s` (`≤ c => critical`, `≤ w => warning`, `≤ m => caution`, `else => healthy`).
    - `def effectiveHealth (p : Nat) (invertForUsed : Bool) : Nat := if invertForUsed then 10000 - clampPct p else clampPct p`.
    - **Theorems to prove**:
      1. `normalizeStops_wf (s : ThresholdStops) : (normalizeStops s).Wf`
      2. `classifyThreshold_monotone (p1 p2 : Nat) (s : ThresholdStops) (h : p1 ≤ p2) : (classifyThreshold p1 s).rank ≤ (classifyThreshold p2 s).rank`
      3. `effectiveHealth_bounds (p : Nat) (inv : Bool) : effectiveHealth p inv ≤ 10000`
  - **Fitting tooltip placement model (integer coordinates)**:
    - `structure Rect where x : Int; y : Int; w : Int; h : Int`
    - `structure Pt where x : Int; y : Int`
    - `def clampInt (v lo hi : Int) : Int := max lo (min v hi)`
    - `def placeTooltip (anchor bounds : Rect) (tw th margin gap : Int) : Pt`:
      - Preferred right `anchor.x + anchor.w + gap`; flip left `anchor.x - gap - tw` if right exceeds `bounds.x + bounds.w - margin`; clamp `x` into `[bounds.x + margin, max (bounds.x + margin) (bounds.x + bounds.w - margin - tw)]`; clamp `y` (`anchor.y`) into `[bounds.y + margin, max (bounds.y + margin) (bounds.y + bounds.h - margin - th)]`.
    - **Theorem to prove**:
      4. `placeTooltip_in_bounds`: assuming `0 ≤ margin`, `tw + 2 * margin ≤ bounds.w`, `th + 2 * margin ≤ bounds.h`, the resulting `pt = placeTooltip anchor bounds tw th margin gap` satisfies `bounds.x + margin ≤ pt.x ∧ pt.x + tw ≤ bounds.x + bounds.w - margin ∧ bounds.y + margin ≤ pt.y ∧ pt.y + th ≤ bounds.y + bounds.h - margin`.
  - **Width-aware X-axis label selection model (integer coordinates)**:
    - `structure LabelInput where idx : Nat; center : Int; width : Int`
    - `structure LabelPlaced where idx : Nat; left : Int; width : Int`
    - `def placeOne (plotLeft plotWidth : Int) (inp : LabelInput) : Option LabelPlaced`: returns `none` if `inp.width ≤ 0` or `plotWidth ≤ 0`; else `effW = min inp.width plotWidth`, `rawLeft = inp.center - effW / 2`, `left = clampInt rawLeft plotLeft (plotLeft + plotWidth - effW)`, returning `some { idx := inp.idx, left := left, width := effW }`.
    - `def selectVisibleLabels (plotLeft plotWidth minGap : Int) (inputs : List LabelInput) : List LabelPlaced`: greedy left-to-right pass accepting candidate `c` iff no previous label was placed or `prevRight + minGap ≤ c.left`, updating `prevRight := c.left + c.width`.
    - **Theorems to prove** (for `0 ≤ minGap`, `0 < plotWidth`, and inputs with strictly increasing `idx` bounded `< n`):
      5. `selectVisibleLabels_non_overlapping`: every consecutive pair `(a, b)` in the output satisfies `a.left + a.width + minGap ≤ b.left`.
      6. `selectVisibleLabels_sorted`: every consecutive pair `(a, b)` in the output satisfies `a.idx < b.idx` (and every element's `idx < n` when all input `idx < n`).
      7. `selectVisibleLabels_in_bounds`: every placed label `p` in the output satisfies `plotLeft ≤ p.left ∧ 0 < p.width ∧ p.left + p.width ≤ plotLeft + plotWidth`.
- `proofs/Emaki.lean`
  - Append a single line `import Emaki.Charts` preserving all existing imports untouched.

## Patterns to Imitate
- `proofs/Emaki/Canvas.lean:BBox.fromCorners_wf` and `foldl_bbox_wf` — integer coordinate structures, `Wf` predicates, structural list induction, `omega` proofs.
- `proofs/Emaki/DiagramCamera.lean:clampZoom_wf` — `max`/`min` clamping proofs with `omega`.

## Pitfalls
- Keep helper induction lemmas for `selectVisibleLabels` generalized over `prevRight : Option Int` (e.g., an auxiliary tail-recursive or structural-recursive `go (prev : Option LabelPlaced) (rest : List LabelInput)`) so proving pairwise adjacency (`List.Pairwise` or an explicit `Adjacent` predicate) closes cleanly by induction + `omega`.
- Never use `Float` in Lean proofs (Lean `Float` is opaque to `omega`); use `Nat`/`Int` scaled units matching `Canvas.lean` and `DiagramCamera.lean`.
- Run Lean strictly via `mise run formal:verify` (never bare `lake`).

## Verification (each exit 0; full logs under evidence dir)
1. `mise run formal:verify` exits 0 (builds `Emaki` including `Emaki.Charts` + `oracle`, and its built-in placeholder scan passes).
2. `rg -n '(^[[:space:]]*(private[[:space:]]+)?axiom\b|\b(sorry|admit|native_decide)\b)' proofs/Emaki/Charts.lean proofs/Emaki.lean` exits 1 (zero matches).
3. `rg -n '^theorem (normalizeStops_wf|classifyThreshold_monotone|effectiveHealth_bounds|placeTooltip_in_bounds|selectVisibleLabels_non_overlapping|selectVisibleLabels_sorted|selectVisibleLabels_in_bounds)\b' proofs/Emaki/Charts.lean` prints all 7 theorems (7 lines).
4. `git status --short -- proofs/` lists only `proofs/Emaki.lean` and `proofs/Emaki/Charts.lean` (no other `proofs/` file touched).

## Done Criteria (Mechanical)
- All 7 named theorems exist in `proofs/Emaki/Charts.lean`, `proofs/Emaki.lean` imports `Emaki.Charts`, `mise run formal:verify` exits 0, and zero placeholders exist.
- Only owned `writePaths` were modified; progress log contains mode check, intent snapshot, SHA-256 hashes, and complete command/exit/log evidence.
