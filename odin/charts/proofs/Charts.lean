/-
  Emaki/Charts.lean: Formal specification of discrete/fixed-point invariants for
  `odin/charts`: threshold classification (in basis points 0..=10000),
  bounds-fitting tooltip placement, and width-aware X-axis label selection.

  Definitions, helper lemmas and all seven public theorems are the original
  `proofs/Emaki/Charts.lean` at 6937479 (the Rust implementation baseline).

  Correspondence with the executable Odin decisions (odin/charts):

    normalizeStops / classifyThreshold  <->  classify_threshold (arc.odin)
    effectiveHealth                     <->  effective_health_percent (arc.odin)
    placeTooltip                        <->  place_floating_tooltip (tooltip.odin)
    placeOne / canPlace /
      selectVisibleLabels               <->  compute_x_axis_labels (scale.odin)

  These are mathematical proofs of the integer/exact-domain models. They are
  conditional on the mapping documented in odin/charts/design.md: IEEE rounding,
  NaN/infinity handling, allocation, transcendentals, formatting and routing are
  covered by native and oracle tests, not by this file. No compiled Odin
  equivalence is asserted.
-/

namespace Emaki.Charts

-- ============================================================================
-- 1. Threshold model (basis points: 0..=10000 representing 0.00%..=100.00%)
-- ============================================================================

inductive ThresholdLevel where
  | critical
  | warning
  | caution
  | healthy
  deriving Repr, DecidableEq

def ThresholdLevel.rank : ThresholdLevel → Nat
  | .critical => 0
  | .warning  => 1
  | .caution  => 2
  | .healthy  => 3

instance : LE ThresholdLevel where
  le a b := a.rank ≤ b.rank

structure ThresholdStops where
  criticalMax : Nat
  warningMax  : Nat
  cautionMax  : Nat
  deriving Repr, DecidableEq

def clampPct (p : Nat) : Nat :=
  min p 10000

def normalizeStops (s : ThresholdStops) : ThresholdStops :=
  let c := min s.criticalMax 10000
  let w := max c (min s.warningMax 10000)
  let m := max w (min s.cautionMax 10000)
  { criticalMax := c, warningMax := w, cautionMax := m }

def ThresholdStops.Wf (s : ThresholdStops) : Prop :=
  s.criticalMax ≤ s.warningMax ∧ s.warningMax ≤ s.cautionMax ∧ s.cautionMax ≤ 10000

def classifyThreshold (p : Nat) (s : ThresholdStops) : ThresholdLevel :=
  let q := clampPct p
  let ns := normalizeStops s
  if q ≤ ns.criticalMax then
    .critical
  else if q ≤ ns.warningMax then
    .warning
  else if q ≤ ns.cautionMax then
    .caution
  else
    .healthy

def effectiveHealth (p : Nat) (invertForUsed : Bool) : Nat :=
  if invertForUsed then 10000 - clampPct p else clampPct p

-- Odin link: classify_threshold. `c = sanitize_stop(critical)`,
-- `w = max(sanitize_stop(warning), c)`, `m = max(sanitize_stop(caution), w)`
-- (running maxima, each at most 100%, i.e. 10000 basis points). Exact domain:
-- integer percentages * 100 as f32 values.
theorem normalizeStops_wf (s : ThresholdStops) : (normalizeStops s).Wf := by
  unfold normalizeStops ThresholdStops.Wf
  dsimp only
  omega

-- Odin link: classify_threshold first-inclusive-match chain
-- (p <= c, p <= w, p <= m) yields a nondecreasing enum ordinal
-- (Critical=0 .. Healthy=3) for nondecreasing sanitized percentages.
theorem classifyThreshold_monotone (p1 p2 : Nat) (s : ThresholdStops) (h : p1 ≤ p2) :
    (classifyThreshold p1 s).rank ≤ (classifyThreshold p2 s).rank := by
  have hwf := normalizeStops_wf s
  unfold ThresholdStops.Wf at hwf
  unfold classifyThreshold clampPct
  dsimp only
  by_cases h1c : min p1 10000 ≤ (normalizeStops s).criticalMax
  · simp [h1c, ThresholdLevel.rank]
  · by_cases h1w : min p1 10000 ≤ (normalizeStops s).warningMax
    · have h2c : ¬ min p2 10000 ≤ (normalizeStops s).criticalMax := by omega
      simp [h1c, h1w, h2c]
      split
      · simp [ThresholdLevel.rank]
      · split <;> simp [ThresholdLevel.rank]
    · by_cases h1m : min p1 10000 ≤ (normalizeStops s).cautionMax
      · have h2c : ¬ min p2 10000 ≤ (normalizeStops s).criticalMax := by omega
        have h2w : ¬ min p2 10000 ≤ (normalizeStops s).warningMax := by omega
        simp [h1c, h1w, h1m, h2c, h2w]
        split <;> simp [ThresholdLevel.rank]
      · have h2c : ¬ min p2 10000 ≤ (normalizeStops s).criticalMax := by omega
        have h2w : ¬ min p2 10000 ≤ (normalizeStops s).warningMax := by omega
        have h2m : ¬ min p2 10000 ≤ (normalizeStops s).cautionMax := by omega
        simp [h1c, h1w, h1m, h2c, h2w, h2m, ThresholdLevel.rank]

-- Odin link: effective_health_percent selects sanitize_percent(p) or
-- clamp(100 - p, 0, 100); both are at most 10000 basis points here.
theorem effectiveHealth_bounds (p : Nat) (inv : Bool) :
    effectiveHealth p inv ≤ 10000 := by
  cases inv <;> simp [effectiveHealth, clampPct] <;> omega

-- ============================================================================
-- 2. Fitting tooltip placement model (integer coordinates)
-- ============================================================================

structure Rect where
  x : Int
  y : Int
  w : Int
  h : Int
  deriving Repr, DecidableEq

structure Pt where
  x : Int
  y : Int
  deriving Repr, DecidableEq

def clampInt (v lo hi : Int) : Int :=
  max lo (min v hi)

def placeTooltip (anchor bounds : Rect) (tw th margin gap : Int) : Pt :=
  let rightX := anchor.x + anchor.w + gap
  let rawX :=
    if rightX + tw > bounds.x + bounds.w - margin then
      anchor.x - gap - tw
    else
      rightX
  let minX := bounds.x + margin
  let maxX := max minX (bounds.x + bounds.w - margin - tw)
  let minY := bounds.y + margin
  let maxY := max minY (bounds.y + bounds.h - margin - th)
  { x := clampInt rawX minX maxX
  , y := clampInt anchor.y minY maxY }

-- Odin link: place_floating_tooltip. right_x / flip branch, then the two clamps
-- `clamp(raw_x, min_x, max_x)` and `clamp(anchor.y, min_y, max_y)`. Exact domain:
-- sanitized integer pixels, nonnegative margin, extent + 2*margin <= bound extent.
theorem placeTooltip_in_bounds (anchor bounds : Rect) (tw th margin gap : Int)
    (_hm : 0 ≤ margin)
    (hw : tw + 2 * margin ≤ bounds.w)
    (hh : th + 2 * margin ≤ bounds.h) :
    let pt := placeTooltip anchor bounds tw th margin gap
    bounds.x + margin ≤ pt.x ∧
    pt.x + tw ≤ bounds.x + bounds.w - margin ∧
    bounds.y + margin ≤ pt.y ∧
    pt.y + th ≤ bounds.y + bounds.h - margin := by
  dsimp only [placeTooltip, clampInt]
  split <;> omega

-- ============================================================================
-- 3. Width-aware X-axis label selection model (integer coordinates)
-- ============================================================================

structure LabelInput where
  idx    : Nat
  center : Int
  width  : Int
  deriving Repr, DecidableEq

structure LabelPlaced where
  idx   : Nat
  left  : Int
  width : Int
  deriving Repr, DecidableEq

/-- Predicate asserting `R` holds for every consecutive pair in a list. -/
def Adjacent {α : Type} (R : α → α → Prop) : List α → Prop
  | [] => True
  | [_] => True
  | a :: b :: rest => R a b ∧ Adjacent R (b :: rest)

-- Odin link: the per-center body of compute_x_axis_labels (skip nonpositive
-- width, cap by plot width, raw_left = center - w/2, clamp to
-- [plot_left, max(plot_right - w, plot_left)]). Exact domain: doubled integral
-- coordinates and lengths so the half-width division is exact.
def placeOne (plotLeft plotWidth : Int) (inp : LabelInput) : Option LabelPlaced :=
  if inp.width ≤ 0 ∨ plotWidth ≤ 0 then
    none
  else
    let effW := min inp.width plotWidth
    let rawLeft := inp.center - effW / 2
    let left := clampInt rawLeft plotLeft (plotLeft + plotWidth - effW)
    some { idx := inp.idx, left := left, width := effW }

private theorem placeOne_spec (plotLeft plotWidth : Int) (inp : LabelInput) (p : LabelPlaced)
    (h : placeOne plotLeft plotWidth inp = some p) :
    p.idx = inp.idx ∧
    plotLeft ≤ p.left ∧
    0 < p.width ∧
    p.left + p.width ≤ plotLeft + plotWidth := by
  unfold placeOne at h
  split at h
  · cases h
  · simp only [Option.some.injEq] at h
    subst h
    dsimp only [clampInt]
    omega

-- Odin link: the `left_x < prev_right + gap` rejection test in
-- compute_x_axis_labels (equality is accepted; prev_right only advances on accept).
def canPlace (minGap : Int) (prevRight : Option Int) (c : LabelPlaced) : Bool :=
  match prevRight with
  | none => true
  | some r => decide (r + minGap ≤ c.left)

def selectVisibleLabelsAux (plotLeft plotWidth minGap : Int)
    (prevRight : Option Int) : List LabelInput → List LabelPlaced
  | [] => []
  | inp :: rest =>
    match placeOne plotLeft plotWidth inp with
    | none => selectVisibleLabelsAux plotLeft plotWidth minGap prevRight rest
    | some c =>
      if canPlace minGap prevRight c then
        c :: selectVisibleLabelsAux plotLeft plotWidth minGap (some (c.left + c.width)) rest
      else
        selectVisibleLabelsAux plotLeft plotWidth minGap prevRight rest

def selectVisibleLabels (plotLeft plotWidth minGap : Int)
    (inputs : List LabelInput) : List LabelPlaced :=
  selectVisibleLabelsAux plotLeft plotWidth minGap none inputs

private theorem selectVisibleLabelsAux_head_ge (plotLeft plotWidth minGap r : Int)
    (inputs : List LabelInput) (b : LabelPlaced) (bs : List LabelPlaced)
    (h : selectVisibleLabelsAux plotLeft plotWidth minGap (some r) inputs = b :: bs) :
    r + minGap ≤ b.left := by
  induction inputs with
  | nil => simp [selectVisibleLabelsAux] at h
  | cons inp rest ih =>
    unfold selectVisibleLabelsAux at h
    cases hp : placeOne plotLeft plotWidth inp with
    | none =>
      rw [hp] at h
      exact ih h
    | some c =>
      rw [hp] at h
      dsimp only [canPlace] at h
      by_cases hle : r + minGap ≤ c.left
      · simp [hle] at h
        rcases h with ⟨rfl, _⟩
        exact hle
      · simp [hle] at h
        exact ih h

private theorem selectVisibleLabelsAux_non_overlapping (plotLeft plotWidth minGap : Int)
    (prevRight : Option Int) (inputs : List LabelInput) :
    Adjacent (fun a b => a.left + a.width + minGap ≤ b.left)
      (selectVisibleLabelsAux plotLeft plotWidth minGap prevRight inputs) := by
  induction inputs generalizing prevRight with
  | nil =>
    simp [selectVisibleLabelsAux, Adjacent]
  | cons inp rest ih =>
    unfold selectVisibleLabelsAux
    cases hp : placeOne plotLeft plotWidth inp with
    | none =>
      exact ih prevRight
    | some c =>
      dsimp only
      split
      · cases htail : selectVisibleLabelsAux plotLeft plotWidth minGap (some (c.left + c.width)) rest with
        | nil =>
          simp [Adjacent]
        | cons b bs =>
          constructor
          · exact selectVisibleLabelsAux_head_ge plotLeft plotWidth minGap (c.left + c.width) rest b bs htail
          · have hrest := ih (some (c.left + c.width))
            rw [htail] at hrest
            exact hrest
      · exact ih prevRight

-- Odin link: consecutive accepted placements in compute_x_axis_labels satisfy
-- left + max_width + gap <= next left.
theorem selectVisibleLabels_non_overlapping (plotLeft plotWidth minGap : Int)
    (inputs : List LabelInput) :
    Adjacent (fun a b => a.left + a.width + minGap ≤ b.left)
      (selectVisibleLabels plotLeft plotWidth minGap inputs) :=
  selectVisibleLabelsAux_non_overlapping plotLeft plotWidth minGap none inputs

private theorem selectVisibleLabelsAux_mem_source (plotLeft plotWidth minGap : Int)
    (prevRight : Option Int) (inputs : List LabelInput) (p : LabelPlaced)
    (hmem : p ∈ selectVisibleLabelsAux plotLeft plotWidth minGap prevRight inputs) :
    ∃ inp ∈ inputs, placeOne plotLeft plotWidth inp = some p := by
  induction inputs generalizing prevRight with
  | nil =>
    simp [selectVisibleLabelsAux] at hmem
  | cons inp rest ih =>
    unfold selectVisibleLabelsAux at hmem
    cases hp : placeOne plotLeft plotWidth inp with
    | none =>
      rw [hp] at hmem
      rcases ih prevRight hmem with ⟨x, hx, hpx⟩
      exact ⟨x, List.mem_cons_of_mem _ hx, hpx⟩
    | some c =>
      rw [hp] at hmem
      dsimp only at hmem
      split at hmem
      · simp only [List.mem_cons] at hmem
        rcases hmem with rfl | htail
        · exact ⟨inp, List.mem_cons_self, hp⟩
        · rcases ih (some (c.left + c.width)) htail with ⟨x, hx, hpx⟩
          exact ⟨x, List.mem_cons_of_mem _ hx, hpx⟩
      · rcases ih prevRight hmem with ⟨x, hx, hpx⟩
        exact ⟨x, List.mem_cons_of_mem _ hx, hpx⟩

private theorem pairwise_to_adjacent {α : Type} {R : α → α → Prop} :
    ∀ {xs : List α}, List.Pairwise R xs → Adjacent R xs
  | [], _ => trivial
  | [_], _ => trivial
  | _ :: b :: rest, h => by
    rw [List.pairwise_cons] at h
    exact ⟨h.1 b List.mem_cons_self, pairwise_to_adjacent h.2⟩

private theorem selectVisibleLabelsAux_pairwise_idx (plotLeft plotWidth minGap : Int)
    (prevRight : Option Int) (inputs : List LabelInput)
    (hSorted : List.Pairwise (fun a b => a.idx < b.idx) inputs) :
    List.Pairwise (fun a b => a.idx < b.idx)
      (selectVisibleLabelsAux plotLeft plotWidth minGap prevRight inputs) := by
  induction inputs generalizing prevRight with
  | nil =>
    simp [selectVisibleLabelsAux]
  | cons inp rest ih =>
    rw [List.pairwise_cons] at hSorted
    rcases hSorted with ⟨hHead, hRest⟩
    unfold selectVisibleLabelsAux
    cases hp : placeOne plotLeft plotWidth inp with
    | none =>
      exact ih prevRight hRest
    | some c =>
      dsimp only
      split
      · rw [List.pairwise_cons]
        constructor
        · intro q hq
          rcases selectVisibleLabelsAux_mem_source plotLeft plotWidth minGap
            (some (c.left + c.width)) rest q hq with ⟨y, hy, hpy⟩
          have hc := (placeOne_spec plotLeft plotWidth inp c hp).1
          have hqidx := (placeOne_spec plotLeft plotWidth y q hpy).1
          rw [hc, hqidx]
          exact hHead y hy
        · exact ih (some (c.left + c.width)) hRest
      · exact ih prevRight hRest

-- Odin link: compute_x_axis_labels walks centers in input order, retaining the
-- original bucket_index, so output indices are strictly increasing and below
-- len(bucket_centers).
theorem selectVisibleLabels_sorted (plotLeft plotWidth minGap : Int) (n : Nat)
    (inputs : List LabelInput)
    (hSorted : List.Pairwise (fun a b => a.idx < b.idx) inputs)
    (hBound : ∀ inp ∈ inputs, inp.idx < n) :
    Adjacent (fun a b => a.idx < b.idx) (selectVisibleLabels plotLeft plotWidth minGap inputs) ∧
    (∀ p ∈ selectVisibleLabels plotLeft plotWidth minGap inputs, p.idx < n) := by
  constructor
  · exact pairwise_to_adjacent
      (selectVisibleLabelsAux_pairwise_idx plotLeft plotWidth minGap none inputs hSorted)
  · intro p hp
    rcases selectVisibleLabelsAux_mem_source plotLeft plotWidth minGap none inputs p hp with
      ⟨inp, hinp, hplace⟩
    have hidx := (placeOne_spec plotLeft plotWidth inp p hplace).1
    rw [hidx]
    exact hBound inp hinp

-- Odin link: every accepted placement has left_x >= plot_left, max_width > 0
-- and left_x + max_width <= plot_left + plot_width.
theorem selectVisibleLabels_in_bounds (plotLeft plotWidth minGap : Int)
    (inputs : List LabelInput) :
    ∀ p ∈ selectVisibleLabels plotLeft plotWidth minGap inputs,
      plotLeft ≤ p.left ∧ 0 < p.width ∧ p.left + p.width ≤ plotLeft + plotWidth := by
  intro p hp
  rcases selectVisibleLabelsAux_mem_source plotLeft plotWidth minGap none inputs p hp with
    ⟨inp, _, hplace⟩
  have hspec := placeOne_spec plotLeft plotWidth inp p hplace
  exact ⟨hspec.2.1, hspec.2.2.1, hspec.2.2.2⟩

-- ============================================================================
-- 4. Exact-domain witnesses shared with the Odin tests
-- ============================================================================
-- Each `example` is a closed `rfl` check on the Lean model with the same
-- fixture the Odin test uses (charts_test.odin), so both sides execute the
-- same decision. Odin percentages are scaled by 100 into basis points; label
-- coordinates and lengths are doubled so half widths stay integral.

-- Odin: test_classify_threshold_* with default_threshold_stops (15/35/65).
def defaultStops : ThresholdStops := { criticalMax := 1500, warningMax := 3500, cautionMax := 6500 }

example : classifyThreshold 0 defaultStops = .critical := rfl
example : classifyThreshold 1500 defaultStops = .critical := rfl
example : classifyThreshold 1501 defaultStops = .warning := rfl
example : classifyThreshold 3500 defaultStops = .warning := rfl
example : classifyThreshold 3501 defaultStops = .caution := rfl
example : classifyThreshold 6500 defaultStops = .caution := rfl
example : classifyThreshold 6501 defaultStops = .healthy := rfl
example : classifyThreshold 20000 defaultStops = .healthy := rfl
-- Running-maximum normalization and the 100% cap.
example : normalizeStops { criticalMax := 5000, warningMax := 2000, cautionMax := 99999 } =
    { criticalMax := 5000, warningMax := 5000, cautionMax := 10000 } := rfl
-- effective_health_percent: used inverts, both sides are clamped to 100%.
example : effectiveHealth 2500 true = 7500 := rfl
example : effectiveHealth 2500 false = 2500 := rfl
example : effectiveHealth 20000 false = 10000 := rfl
example : effectiveHealth 20000 true = 0 := rfl

-- Odin: test_place_floating_tooltip_right_flip_and_clamp (bounds 0,0,300,200,
-- tooltip 80x60, margin 8, gap 6).
example : placeTooltip ⟨40, 50, 20, 40⟩ ⟨0, 0, 300, 200⟩ 80 60 8 6 = ⟨66, 50⟩ := rfl
example : placeTooltip ⟨240, 50, 20, 40⟩ ⟨0, 0, 300, 200⟩ 80 60 8 6 = ⟨154, 50⟩ := rfl
example : placeTooltip ⟨40, 180, 20, 10⟩ ⟨0, 0, 300, 200⟩ 80 60 8 6 = ⟨66, 132⟩ := rfl
-- Exact fit stays right, one pixel more flips.
example : placeTooltip ⟨186, 50, 20, 40⟩ ⟨0, 0, 300, 200⟩ 80 60 8 6 = ⟨212, 50⟩ := rfl
example : placeTooltip ⟨187, 50, 20, 40⟩ ⟨0, 0, 300, 200⟩ 80 60 8 6 = ⟨101, 50⟩ := rfl

-- Odin: test_x_axis_labels_compact_and_roomy_regressions (doubled units: plot
-- 0..200, centers 20,60,100,140,180).
-- Wide labels (112, gap 12): only label 0 survives, clamped to the left edge.
example : selectVisibleLabels 0 200 12
    [⟨0, 20, 112⟩, ⟨1, 60, 112⟩, ⟨2, 100, 112⟩, ⟨3, 140, 112⟩, ⟨4, 180, 112⟩] =
    [⟨0, 0, 112⟩] := rfl
-- Narrow labels (28, gap 8): all five, centered.
example : selectVisibleLabels 0 200 8
    [⟨0, 20, 28⟩, ⟨1, 60, 28⟩, ⟨2, 100, 28⟩, ⟨3, 140, 28⟩, ⟨4, 180, 28⟩] =
    [⟨0, 6, 28⟩, ⟨1, 46, 28⟩, ⟨2, 86, 28⟩, ⟨3, 126, 28⟩, ⟨4, 166, 28⟩] := rfl
-- Equality is accepted: prevRight 34 + gap 8 = left 42.
example : selectVisibleLabels 0 200 8 [⟨0, 20, 28⟩, ⟨1, 56, 28⟩] = [⟨0, 6, 28⟩, ⟨1, 42, 28⟩] := rfl
-- One unit closer is rejected (left 41 < 42).
example : selectVisibleLabels 0 200 8 [⟨0, 20, 28⟩, ⟨1, 55, 28⟩] = [⟨0, 6, 28⟩] := rfl
-- Skipped inputs keep their source index; a nonpositive width is dropped and a
-- too-close label is rejected without moving prevRight.
example : selectVisibleLabels 0 200 8
    [⟨0, 20, 28⟩, ⟨1, 60, 0⟩, ⟨2, 50, 28⟩, ⟨3, 100, 28⟩] =
    [⟨0, 6, 28⟩, ⟨3, 86, 28⟩] := rfl

end Emaki.Charts
