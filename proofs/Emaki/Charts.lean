/-
  Emaki/Charts.lean: Formal specification of discrete/fixed-point invariants for
  emaki_core::charts: threshold classification (in basis points 0..=10000),
  bounds-fitting tooltip placement, and width-aware X-axis label selection.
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

theorem normalizeStops_wf (s : ThresholdStops) : (normalizeStops s).Wf := by
  unfold normalizeStops ThresholdStops.Wf
  dsimp only
  omega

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

theorem selectVisibleLabels_in_bounds (plotLeft plotWidth minGap : Int)
    (inputs : List LabelInput) :
    ∀ p ∈ selectVisibleLabels plotLeft plotWidth minGap inputs,
      plotLeft ≤ p.left ∧ 0 < p.width ∧ p.left + p.width ≤ plotLeft + plotWidth := by
  intro p hp
  rcases selectVisibleLabelsAux_mem_source plotLeft plotWidth minGap none inputs p hp with
    ⟨inp, _, hplace⟩
  have hspec := placeOne_spec plotLeft plotWidth inp p hplace
  exact ⟨hspec.2.1, hspec.2.2.1, hspec.2.2.2⟩

end Emaki.Charts
